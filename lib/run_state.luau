--!strict
-- lib/run_state.luau : the runner's shared state (EN §5-§7). `S` holds every run in flight (`S.runs`), its
-- non-persisted tracking record (`S.rt`, an RT) and the pump's bookkeeping; every lib/run_*.luau module and
-- lib/runner.luau read and write this one table. Also the small helpers they share: clock, logging, the sorted run
-- list, dirty marks, windows of requests and panes, and closing a run's pane.
local jobs = require("./jobs")
local ledger = require("./ledger")
local store = require("./store")
local bins = require("./bins")
local tern_state = require("./tern_state")
local session_tail = require("./session_tail")

export type Run = { [string]: any }
export type RT = {
	stage: string?, -- nil -> "checking" -> "ready" -> "queued"
	bins: any?,
	prompt: string?,
	obs: { state: string, since: number, gen: number }?, -- the pane's state from the daemon's event stream (`gen`: which child said it)
	vanished: number?, -- wall time its pane was missing from `tern inspect` with no `pane_closed` heard (decided next pump)
	finishing: boolean?,
	exiting: boolean?,
	deadline: boolean?,
	tail_busy: boolean?,
	tail_sig: string?,
	tail_since: number?,
	exit_status: number?,
	reported_failed: boolean?, -- agent_finished said "failed"
	cap_marked: boolean?,
	restarted: boolean?, -- Tern restarted under it (its pane came back asleep or relaunched); the tail was checked once
	live_tail: { cost: number?, tools: number, requests: number, last_message: string? }?,
	live_tool: { id: string?, name: string, detail: string?, since: number }?,
	live_at: number?,
	live_sig: string?,
	live_updated: number?,
	cond_done: boolean?,
	held: boolean?, -- a one-shot's claimed run, held while Pause all is on (not skipped)
	cap_since: number?, -- when its wait for a free slot (re)started; nil: when the run was created
	job_rev: number?, -- jobs.revision of its job when the run last read it
	checked_at: number?, -- wall time its preflight (or its full condition check) last passed
	cond_context: { any }?,
}

local S = {
	loaded = false,
	ready = false,
	runs = {} :: { [string]: Run },
	rt = {} :: { [string]: RT },
	by_block = {} :: { [string]: string },
	ended_blocks = {} :: { [string]: number }, -- panes of runs that ended, and until when their events are still ours
	subs = {} :: { [number]: () -> () },
	next_token = 1,
	managers = {} :: { string },
	events = {} :: { any }, -- queued pane_exited payloads
	gaps = {} :: { { from: number, to: number } },
	last_wall = 0,
	last_mono = 0,
	last_slow = 0,
	last_house = 0,
	first_pump = true,
	last_hb = 0,
	last_hb_mono = 0, -- tern.now() at the last tick
	loaded_mono = 0, -- tern.now() at load
	health_seen = nil :: string?, -- the setup rows a manager last drew (rows_sig), until a tick sees them change
	ls_busy = false,
	ls_failed = false, -- the last read of Tern's state failed: the next one waits for the slow tick
	ls_waiters = {} :: { (any?) -> () },
	tstate = nil :: tern_state.State?,
	cap_check_due = false,
	cap_busy = false, -- a pane-cap pass is checking and closing panes (one at a time)
	cap_recheck = nil :: number?, -- wall time of the next pane-cap look while panes over the limit are held back
	purge_clear = {} :: { [string]: number }, -- deleted job id -> wall time a listing first showed none of its panes
	pub_dirty = true,
	hb_dirty = false, -- only the heartbeat is due: publish sets kv "hot" alone (slow_tick)
	min_next = math.huge, -- the earliest next_run due_scan would act on (next_due), while min_dirty is false
	min_dirty = true,
	sub_dirty = false,
	failed_unseen = nil :: number?, -- the published failed count managers last heard about
	dirty_runs = {} :: { [string]: boolean },
	last_catchup_launch = 0,
	welcome_until = nil :: number?,
	welcome_done = false,
	login = nil :: string?, -- Start at login (Availability): "on" | "off" | "unknown"; nil until first checked
	login_busy = false,
	data_probe = nil :: boolean?,
	roles_probe = nil :: boolean?,
	last_window = nil :: string?, -- the window key the user last acted from (manager, palette, Carly); kv "last_window"
	notice_armed = false, -- a timer waits to post, from the host, a notification no window answered (lib/notify.luau)
	refresh_due = false, -- re-read tern state on the next pump (a launch finished after a reload)
	last_inspect = 0, -- wall time of the last `tern inspect` read (refresh_state)
}

-- ---------- small helpers ----------

local function T(): any
	return tern
end

local function wall(): number
	return os.time()
end

local function log_warn(...: any)
	local args = table.pack(...)
	pcall(function()
		T().log.warn(table.unpack(args, 1, args.n))
	end)
end

local function log_error(...: any)
	local args = table.pack(...)
	pcall(function()
		T().log.error(table.unpack(args, 1, args.n))
	end)
end

local function clip(s: string, n: number): string
	return session_tail.clip(s, n)
end

local function home(): string
	return (T().getenv("HOME") :: string?) or ""
end

local function sorted_runs(): { Run }
	local list: { Run } = {}
	for _, r in pairs(S.runs) do
		table.insert(list, r)
	end
	table.sort(list, function(a, b)
		local sa, sb = tonumber(a.slot) or 0, tonumber(b.slot) or 0
		if sa ~= sb then
			return sa < sb
		end
		return tostring(a.run_id) < tostring(b.run_id)
	end)
	return list
end

local function mark(run: Run?)
	S.pub_dirty = true
	S.sub_dirty = true
	if run ~= nil then
		S.dirty_runs[tostring(run.run_id)] = true
	end
end

local function rt_of(run: Run): RT
	local id = tostring(run.run_id)
	local r = S.rt[id]
	if r == nil then
		local fresh: RT = {}
		S.rt[id] = fresh
		return fresh
	end
	return r
end

local function append_event(ev: { [string]: any })
	pcall(function()
		local text = store.read_text("events.jsonl", 262144) or ""
		local lines: { string } = {}
		for line in text:gmatch("[^\n]+") do
			table.insert(lines, line)
		end
		table.insert(lines, (T().json.encode(ev)))
		while #lines > 200 do
			table.remove(lines, 1)
		end
		store.write_text("events.jsonl", table.concat(lines, "\n") .. "\n")
	end)
end

-- Seconds a run has been going with the computer awake. Time asleep (`slept_s`, added on wake by detect_gap) never
-- counts toward its time limit.
local function awake_s(run: Run, now: number): number
	return now - (tonumber(run.started) or now) - (tonumber(run.slept_s) or 0)
end

local function proc(argv: { string }, opts: { [string]: any }, cb: (any) -> ())
	local ok, err = pcall(function()
		T().process.run(argv, opts, cb)
	end)
	if not ok then
		cb({ status = -1, stdout = "", stderr = tostring(err), timed_out = false, raised = true })
	end
end

local function tern_bin(): string?
	return bins.found().tern
end

-- Where a request came from: the window key Tern reported, else the requesting block (a manager pane) whose
-- window the tern state knows.
export type Origin = { window: string?, block: string? }

-- The window key a block lives in, from the latest tern state; nil when unknown (then the first window).
local function block_window(block: any, st: tern_state.State?): string?
	local s = st or S.tstate
	local b = if s ~= nil and block ~= nil then s.blocks[tostring(block)] else nil
	return if b ~= nil then b.window else nil
end

-- The window holding a run's pane: as last seen (keys can change when Tern restarts), else where it launched.
local function run_window(run: Run): string?
	return block_window(run.block, nil) or (if type(run.window) == "string" then run.window else nil)
end

local function origin_window(o: Origin?, st: tern_state.State?): string?
	if o == nil then
		return nil
	end
	if type(o.window) == "string" then
		return o.window
	end
	return block_window(o.block, st)
end

-- Remembers the window the user last acted from: runs nobody started from a window (schedules) open there.
local function note_window(window: string?)
	if type(window) ~= "string" or window == S.last_window then
		return
	end
	S.last_window = window
	pcall(function()
		T().kv.set("last_window", window)
	end)
end

-- `tern close` for one pane; cb(closed). A `--window` key that is gone is retried without it (the first window), and
-- a close that timed out is tried once more: "no block" on that second try means the first one closed it. A close
-- that fails is logged. cb(false) when the tern binary is unknown.
local function close_pane(block: string, window: string?, cb: ((boolean) -> ())?)
	local b = tern_bin()
	if b == nil then
		if cb then
			cb(false)
		end
		return
	end
	local bin: string = b
	local timed_out = false
	local function attempt(win: string?)
		proc(tern_state.with_window({ bin, "close", block }, win), { timeout_ms = 8000 }, function(r)
			local closed = r.status == 0
			if not closed and win ~= nil and tern_state.window_gone(r) then
				return attempt(nil)
			elseif not closed and r.timed_out and not timed_out then
				timed_out = true
				return attempt(win)
			elseif not closed and timed_out then
				closed = tostring(r.stderr):find("no block is called", 1, true) ~= nil
			end
			if not closed then
				log_warn("runner: couldn't close pane", block, clip(tostring(r.stderr), 200))
			end
			if cb then
				cb(closed)
			end
		end)
	end
	attempt(window)
end

-- Closes a run's pane: `at` when given (a block the latest tern state lists for it), else its recorded block. Notes
-- that the close was asked for, and pane_closed_at only once Tern closed it. cb(closed) is optional; cb(false) when
-- the run has no block.
local function close_block(run: Run, at: string?, cb: ((boolean) -> ())?)
	local block = at or run.block
	if block == nil then
		if cb then
			cb(false)
		end
		return
	end
	run.close_requested = true
	pcall(ledger.save, run)
	close_pane(tostring(block), block_window(block, nil) or run_window(run), function(closed)
		if closed then
			run.pane_closed_at = wall()
			pcall(ledger.save, run)
		end
		if cb then
			cb(closed)
		end
	end)
end

-- Takes a run off the in-flight list (state.json).
local function remove_inflight(id: string)
	local list = jobs.inflight()
	for i = #list, 1, -1 do
		if list[i] == id then
			table.remove(list, i)
		end
	end
end

return {
	S = S,
	T = T,
	wall = wall,
	log_warn = log_warn,
	log_error = log_error,
	clip = clip,
	home = home,
	sorted_runs = sorted_runs,
	mark = mark,
	rt_of = rt_of,
	append_event = append_event,
	awake_s = awake_s,
	proc = proc,
	tern_bin = tern_bin,
	block_window = block_window,
	run_window = run_window,
	origin_window = origin_window,
	note_window = note_window,
	close_pane = close_pane,
	close_block = close_block,
	remove_inflight = remove_inflight,
}
