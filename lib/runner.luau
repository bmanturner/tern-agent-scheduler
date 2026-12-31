--!strict
local timefmt = require("./timefmt")
-- lib/runner.luau : the clock (EN §5-§7, LA §8-§10). Host only; outlives every manager block.
--   pump (PUMP_MS, armed first): intents -> events -> [slow tick: due scan, liveness, housekeeping,
--   heartbeat] -> advance runs (admission, timeouts, debounce) -> flush dirty state.
-- Every transition goes through ledger.transition (EN §7.2); facts (tail: summary, cost, session file) are
-- read BEFORE a run turns terminal. Window samples are raw; this module owns every interpretation (R9).
local const = require("./const")
local ids = require("./ids")
local jobs = require("./jobs")
local ledger = require("./ledger")
local store = require("./store")
local policy = require("./policy")
local snapshot = require("./snapshot")
local bins = require("./bins")
local roles = require("./roles")
local tern_state = require("./tern_state")
local daemon_events = require("./daemon_events")
local launcher = require("./launcher")
local images = require("./images")
local session_tail = require("./session_tail")
local notify = require("./notify")
local platform = require("./platform")
local intents = require("./intents")
local cond_eval = require("./cond_eval")
local reopen = require("./reopen")
local host_widget = require("./host_widget")
local keepawake = require("./keepawake")
local triggers = require("./triggers")

type Run = { [string]: any }
type RT = {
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
	cond_context: { any }?,
}

local runner = {}

local CONFIG_BLOCKS: { [string]: boolean } = {
	cwd_missing = true,
	cwd_home = true,
	cwd_unsafe = true,
	prompt_missing = true,
	prompt_empty = true,
	prompt_too_large = true,
	role_missing = true,
	invalid_job = true,
	omp_missing = true,
	omp_too_old = true,
}
local CLOSE_DELAY_S = 5
local OWN_PANE_GRACE_S = 3600 -- a finished run's pane stays open; its late agent events are still the run's
local ROLE_FIRE_CACHE_S = 60 -- LA §6: at fire time a role list older than this is re-read
local WELCOME_HOLD_MS = 60000
local HOUSEKEEPING_S = 3600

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
	ls_waiters = {} :: { (any?) -> () },
	tstate = nil :: tern_state.State?,
	cap_check_due = false,
	cap_over = false,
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

-- ---------- outcome bookkeeping ----------

-- Posts, from the host, the notifications no window answered in time; re-arms while any still waits for one.
local function arm_notices()
	if S.notice_armed then
		return
	end
	local wait = notify.next_due(wall())
	if wait == nil then
		return
	end
	S.notice_armed = pcall(function()
		T().timer(math.max(wait, 1) * 1000, function()
			S.notice_armed = false
			notify.fallback_due(wall())
			arm_notices()
		end)
	end)
end

notify.set_changed(function()
	S.pub_dirty = true
end)

local NOTICE_TITLE: { [string]: string } = {
	needs_input = "%s needs you",
	needs_input_reminder = "%s still needs you",
	failed = "%s failed",
	timed_out = "%s timed out",
	blocked = "%s is blocked",
	cond_error = "%s is blocked",
	paused = "%s paused",
	result = "%s has something to report",
}

-- A run's notification, once per (run, `key`): `key` is the transition, `text` the line under the title. Its window
-- (the run's, else the last one used) posts it under Tern's name; lib/notify.luau falls back to posting it here.
local function alert(run: Run, key: string, text: string)
	if (key == "needs_input" or key == "needs_input_reminder") and type(run.wait) == "table" then
		local ok, w = pcall(function(): any
			return (session_tail :: any).wait_text(run.wait)
		end)
		if ok and type(w) == "string" and w ~= "" then
			text = w
		end
	end
	local fmt = if key == "failed" and run.reason_code == "cost_cap" then "%s hit its spend cap" else NOTICE_TITLE[key]
	local title = string.format(fmt or "%s", tostring(run.job_name))
	if notify.send(run, key, title, text, run_window(run) or S.last_window) then
		arm_notices()
	end
end

-- Updates last_run / streak / incident / auto-pause for a terminal run (EN §6.5) and sends the
-- failure notification (once per incident). Success notifies only for a job with notify_results, and not when quiet.
local function record_outcome(run: Run)
	local state = tostring(run.state)
	local code = tostring(run.reason_code or "")
	local job = jobs.get(tostring(run.job_id))
	if job == nil then
		return
	end
	require("./mgr_history").record(run)
	local st = jobs.state(job.id)
	local test = run.trigger == "test"
	local launched_like = state == "finished" or state == "failed" or state == "timed_out" or state == "cancelled" or state == "blocked"
	if launched_like and not test then
		st.last_run = {
			run_id = run.run_id,
			slot = run.slot,
			started = run.started,
			ended = run.ended,
			state = state,
			reason_code = run.reason_code,
			summary = run.summary,
			reason = run.reason,
			quiet = if run.outcome_flag == "quiet" then true else nil,
		}
		if run.started ~= nil then
			st.runs_total = (tonumber(st.runs_total) or 0) + 1
		end
	end
	if test then
		return
	end
	-- a spend cap reached is the cap doing its job, not a failure to fix: notified, never counted toward the pause
	local counted = (state == "failed" and code ~= "interrupted" and code ~= "data_unwritable" and code ~= "cost_cap")
		or state == "timed_out"
		or (state == "blocked" and CONFIG_BLOCKS[code] == true)
	if state == "finished" then
		st.failure_streak = 0
		st.incident = nil
		if job.notify_results == true and run.outcome_flag ~= "quiet" then
			local summary = tostring(run.summary or "")
			alert(run, "result", clip(if summary ~= "" then summary else "It finished without a summary.", 120))
		end
	elseif counted then
		st.failure_streak = (tonumber(st.failure_streak) or 0) + 1
		if st.incident == nil then
			st.incident = { since = run.ended or wall(), run_id = run.run_id, notified = true }
			alert(run, state, clip(tostring(run.reason ~= "" and run.reason or state), 120))
		end
		local limit = tonumber(job.pause_after_failures) or 3
		if limit ~= 0 and (tonumber(st.failure_streak) or 0) >= limit and job.enabled ~= false then
			jobs.pause(job.id, state == "blocked" and "blocked" or "failures")
			alert(run, "paused", string.format("Paused after %d failures in a row. Fix the problem, then resume it.", limit))
		end
	elseif state == "failed" or (state == "blocked" and not CONFIG_BLOCKS[code] and code ~= "cond_error") then
		-- not counted (interrupted, data_unwritable, tern_missing): still host-visible
		alert(run, state, clip(tostring(run.reason ~= "" and run.reason or state), 120))
	end
	if run.trigger == "event" and run.started == nil then
		local why = triggers.why(state, code)
		if why ~= nil then
			triggers.run_skipped(run, why, wall())
			S.pub_dirty = true
		end
	end
	-- "After a job" triggers: a failed or timed-out run failed, a finished one finished (quiet) or reported something;
	-- a run started by a job event passes its chain depth on (lib/triggers.luau stops chains at MAX_DEPTH)
	local outcome = if state == "failed" or state == "timed_out"
		then "failed"
		elseif state == "finished" then (if run.outcome_flag == "quiet" then "finished" else "reported")
		else nil
	if outcome ~= nil then
		triggers.event({
			kind = "job",
			job_id = job.id,
			run_id = run.run_id,
			outcome = outcome,
			summary = run.summary,
			depth = tonumber(run.chain_depth) or 0,
			at = wall(),
		})
	end
	jobs.save_state()
end

local close_block: (Run, (() -> ())?) -> ()

local function maybe_close_after(run: Run)
	local job = jobs.get(tostring(run.job_id))
	if job == nil or run.block == nil or run.trigger == "test" then
		return
	end
	local after = job.after
	local state = tostring(run.state)
	local do_close = false
	if after == "close" and run.reason_code ~= "no_response" then
		do_close = true
	elseif after == "close_ok" and state == "finished" then
		do_close = true
	end
	if not do_close then
		return
	end
	pcall(function()
		T().timer(CLOSE_DELAY_S * 1000, function()
			local b = tern_bin()
			if b == nil then
				return
			end
			tern_state.snapshot_all(b, function(st)
				if st == nil then
					return
				end
				local blk = st.blocks[tostring(run.block)]
				if blk ~= nil and not tern_state.user_focus(st, blk) and blk.run_key == tostring(run.job_id) .. "/" .. tostring(run.run_id) then
					close_block(run)
				end
			end)
		end)
	end)
end

local function on_terminal(run: Run)
	local id = tostring(run.run_id)
	if run.wait ~= nil then
		run.wait = nil -- an ended run waits for nothing
		mark(run)
	end
	S.runs[id] = nil
	S.rt[id] = nil
	if run.block ~= nil then
		S.by_block[tostring(run.block)] = nil
		local now = wall()
		for b, untl in pairs(S.ended_blocks) do
			if untl <= now then
				S.ended_blocks[b] = nil
			end
		end
		S.ended_blocks[tostring(run.block)] = now + OWN_PANE_GRACE_S
	end
	local list = jobs.inflight()
	for i = #list, 1, -1 do
		if list[i] == id then
			table.remove(list, i)
		end
	end
	pcall(record_outcome, run)
	if run.state == "finished" then
		local job = jobs.get(tostring(run.job_id))
		if job ~= nil and type(job.conditions) == "table" and #job.conditions > 0 then
			pcall(cond_eval.commit, job, run)
		end
	end
	jobs.save_state()
	if run.block ~= nil then
		S.cap_check_due = true
		maybe_close_after(run)
	end
	mark(nil)
	pcall(keepawake.sync) -- Availability: keep awake while runs are in progress (a run ended)
end

local function transition(run: Run, state: string, code: string?, fields: { [string]: any }?): boolean
	if state == "finished" and run.quiet == true then
		fields = fields or {}
		fields.outcome_flag = "quiet"
	end
	local ok, err = ledger.transition(run, state, code, fields, wall())
	if not ok then
		log_warn("runner: transition refused", tostring(run.run_id), tostring(run.state), state, tostring(err))
		return false
	end
	if err == "not_persisted" then
		log_warn("runner: run record not persisted", tostring(run.run_id))
	end
	mark(run)
	if const.TERMINAL[state] == true then
		on_terminal(run)
	end
	return true
end

-- ---------- facts ----------

-- One session reader per run in flight. It keeps each session file's read offset, so a read takes only what omp
-- wrote since the last one; after a reload each file is read once from the start. A run that has ended reads
-- afresh and keeps nothing (refresh_live drops the readers of runs that ended).
local readers: { [string]: session_tail.Reader } = {}

local function read_facts(run: Run, cb: (session_tail.Facts?) -> ())
	local id = tostring(run.run_id)
	local r = readers[id]
	if r == nil then
		-- a run launched with `--session-id` reads exactly that session's file
		local pinned = if run.session_pinned == true and type(run.session_id) == "string" then run.session_id else nil
		r = session_tail.reader(store.path(tostring(run.run_dir)), pinned)
		if S.runs[id] ~= nil then
			readers[id] = r
		end
	end
	session_tail.read(r, if type(run.session_file) == "string" then run.session_file else nil, function(facts)
		cb(facts)
	end)
end

local function same_wait(a: any, b: session_tail.Wait): boolean
	return type(a) == "table" and a.kind == b.kind and a.tool == b.tool and a.detail == b.detail
end

-- What omp waits for (run.wait: kind "approval" | "question", tool, detail, since; nil once answered), the model of
-- its last reply (run.model) and how it last exited (run.exit_reason, run.exit_kind; nil while the session goes on
-- after it). True when any of them changed.
local function apply_run_facts(run: Run, facts: session_tail.Facts): boolean
	local changed = false
	local w = facts.wait
	if w == nil then
		if run.wait ~= nil then
			run.wait, changed = nil, true
		end
	elseif not same_wait(run.wait, w) then
		run.wait = { kind = w.kind, tool = w.tool, detail = w.detail, since = w.since or wall() }
		changed = true
	elseif w.since ~= nil and run.wait.since ~= w.since then
		run.wait.since, changed = w.since, true
	end
	if facts.model ~= nil and run.model ~= facts.model then
		run.model, changed = facts.model, true
	end
	local reason = if facts.exit ~= nil then facts.exit.reason else nil
	local kind = if facts.exit ~= nil then facts.exit.kind else nil
	if run.exit_reason ~= reason or run.exit_kind ~= kind then
		run.exit_reason, run.exit_kind, changed = reason, kind, true
	end
	return changed
end

local function apply_facts(run: Run, facts: session_tail.Facts?)
	if facts == nil then
		return
	end
	if apply_run_facts(run, facts) then
		mark(run)
	end
	run.session_file = facts.session_file
	if run.session_pinned ~= true then
		run.session_id = facts.session_id -- a pinned id is the file's by construction
	end
	if facts.cost ~= nil then
		run.cost = facts.cost
		run.cost_approx = facts.cost_approx
		run.cost_scope = facts.cost_scope -- "all": side requests and subagents counted; older rows have none
	end
	if facts.last_message ~= nil then
		run.last_message = facts.last_message
	end
	if facts.summary ~= nil and facts.summary ~= "" then
		run.summary = facts.summary
	end
	if facts.failed_reason ~= nil then
		run.detail = facts.failed_reason
	end
	if facts.quiet == true then
		run.quiet = true
	end
end

-- Lines omp prints around its own exit that say nothing about why it failed.
local TAIL_CHROME = { "^Closing session", "^Update Available", "^New version .+ is available", "Run: omp update" }

-- `--surfaces` because plain capture is empty for omp panes even after omp exits; with it omp's text comes
-- through and ordinary grid text is still included.
local function capture_tail(run: Run, cb: (string?) -> ())
	local b, block = tern_bin(), run.block
	if b == nil or block == nil then
		return cb(nil)
	end
	proc(tern_state.with_window({ b, "capture", tostring(block), "--surfaces" }, run_window(run)), { timeout_ms = 5000 }, function(r)
		if r.status ~= 0 then
			return cb(nil)
		end
		local text = tostring(r.stdout):gsub("\27%[[%d;?]*[%a]", ""):gsub("%c", "\n")
		local last: string? = nil
		local last_error: string? = nil
		for line in text:gmatch("[^\n]+") do
			local t = line:gsub("^%s+", ""):gsub("%s+$", "")
			local chrome = t == ""
			for _, pat in TAIL_CHROME do
				chrome = chrome or t:find(pat) ~= nil
			end
			if not chrome then
				last = t
				if t:find("^Error") or t:find("error:", 1, true) or t:find("Error:", 1, true) then
					last_error = t
				end
			end
		end
		local pick = last_error or last
		cb(pick ~= nil and clip(pick, 120) or nil)
	end)
end

-- ---------- finishing a run ----------

-- The run's spend cap (its own copy, else the job's), nil when it has none.
local function cap_of(run: Run): number?
	local cap = tonumber(run.max_cost)
	if cap == nil then
		local job = jobs.get(tostring(run.job_id))
		cap = if job ~= nil then tonumber(job.max_cost) else nil
	end
	return cap
end

-- True when the run's spend cap stopped it: it spent the cap and its turn never ended. An interactive omp at its
-- cap (`--max-cost`) shows "Cost cap reached" and sits idle without sending the next request, and writes nothing
-- of it to the session; a reply that ends the turn past the cap (the request in flight) is a normal finish.
local function capped(run: Run, facts: session_tail.Facts?): boolean
	local cap = cap_of(run)
	if cap == nil then
		return false
	end
	local cost = tonumber(if facts ~= nil and facts.cost ~= nil then facts.cost else run.cost)
	if cost == nil or cost < cap then
		return false
	end
	return not (facts ~= nil and facts.completed_turn and facts.failed_reason == nil)
end

local function finish_with(run: Run, facts: session_tail.Facts?, unobserved: boolean)
	if const.TERMINAL[tostring(run.state)] == true then
		return
	end
	local rt = rt_of(run)
	apply_facts(run, facts)
	if capped(run, facts) then
		transition(run, "failed", "cost_cap", {})
		return
	end
	if run.detail ~= nil or rt.reported_failed == true then
		transition(run, "failed", "agent_failed", {})
		return
	end
	if unobserved then
		run.observed = false
	end
	transition(run, "finished", (run.observed == true and not unobserved) and "ok" or "ok_unobserved", {})
end

local function begin_finish(run: Run, unobserved: boolean)
	local rt = rt_of(run)
	if rt.finishing then
		return
	end
	rt.finishing = true
	read_facts(run, function(facts)
		local cur = S.runs[tostring(run.run_id)]
		if cur == nil then
			return
		end
		rt.finishing = false
		finish_with(run, facts, unobserved)
	end)
end

local function timed_out_code(run: Run): string
	return run.state == "needs_input" and "waiting_for_input" or "max_runtime"
end

local function force_deadline(run: Run)
	local rt = rt_of(run)
	if rt.deadline then
		return
	end
	rt.deadline = true
	read_facts(run, function(facts)
		if S.runs[tostring(run.run_id)] == nil then
			return
		end
		run.close_requested = true
		apply_facts(run, facts)
		if facts ~= nil and facts.completed_turn and facts.failed_reason == nil then
			run.observed = false
			transition(run, "finished", "ok_unobserved", {})
		elseif capped(run, facts) then
			transition(run, "failed", "cost_cap", {})
		else
			transition(run, "timed_out", timed_out_code(run), {})
		end
		close_block(run)
	end)
end

local function handle_exit(run: Run, status: number)
	local rt = rt_of(run)
	if rt.exiting or const.TERMINAL[tostring(run.state)] == true then
		return
	end
	rt.exiting = true
	local now = wall()
	local elapsed = if run.started ~= nil then awake_s(run, now) else now - (tonumber(run.created) or now)
	local limit = tonumber(run.max_runtime_s) or const.MAXRUN_DEFAULT_S
	read_facts(run, function(facts)
		if S.runs[tostring(run.run_id)] == nil then
			return
		end
		apply_facts(run, facts)
		if capped(run, facts) then
			transition(run, "failed", "cost_cap", {})
		elseif elapsed >= limit - const.EXIT_NEAR_LIMIT_S then
			if facts ~= nil and facts.completed_turn and facts.failed_reason == nil then
				run.observed = run.observed == true
				transition(run, "finished", run.observed == true and "ok" or "ok_unobserved", {})
			else
				transition(run, "timed_out", timed_out_code(run), {})
			end
		elseif status ~= 0 then
			capture_tail(run, function(line)
				transition(run, "failed", "agent_error", { detail = line or string.format("omp exited with status %d", status) })
			end)
		elseif facts ~= nil and facts.failed_reason ~= nil then
			transition(run, "failed", "agent_failed", {})
		elseif run.busy_seen == true or (facts ~= nil and facts.completed_turn) then
			transition(run, "finished", run.observed == true and "ok" or "ok_unobserved", {})
		else
			capture_tail(run, function(line)
				transition(run, "failed", "exited_early", { detail = line })
			end)
		end
	end)
end

-- ---------- closing panes ----------

function close_block(run: Run, cb: (() -> ())?)
	local b, block = tern_bin(), run.block
	if b == nil or block == nil then
		if cb then
			cb()
		end
		return
	end
	run.close_requested = true
	pcall(ledger.save, run)
	proc(tern_state.with_window({ b, "close", tostring(block) }, run_window(run)), { timeout_ms = 8000 }, function()
		run.pane_closed_at = wall()
		pcall(ledger.save, run)
		if cb then
			cb()
		end
	end)
end

type Cand = { run: Run, key: number }

-- EN §6.9: at most settings.max_finished_panes finished run panes stay open, oldest first. A pane someone is looking
-- at waits (tern_state.user_focus), and only such a pane keeps the slow tick re-reading state (cap_over): nothing
-- else that holds the count over the limit changes by waiting.
local function enforce_cap(st: tern_state.State)
	local limit = tonumber(jobs.settings().max_finished_panes) or const.MAX_FINISHED_PANES
	local finished: { { block: tern_state.Block, run: Run } } = {}
	for id, blk in pairs(st.blocks) do
		local key = blk.run_key
		local run_id = if key ~= nil then key:match("/(r_[%w_]+)$") else nil
		-- a pane known only from `tern inspect` lives in a window that isn't attached: left as 0.12 left it
		if run_id ~= nil and S.runs[run_id] == nil and blk.elsewhere ~= true then
			local run = ledger.get(run_id)
			-- the run's own pane: a copy someone reopened from its session is theirs
			if run ~= nil and tostring(run.block) == id then
				table.insert(finished, { block = blk, run = run })
			end
		end
	end
	local over = #finished - limit
	if over <= 0 then
		S.cap_over = false
		return
	end
	local cands: { Cand } = {}
	local watched = false
	for _, f in ipairs(finished) do
		local run = f.run
		if const.TERMINAL[tostring(run.state)] == true and run.pane_closed_at == nil then
			if tern_state.user_focus(st, f.block) then
				watched = true
			else
				table.insert(cands, { run = run, key = tonumber(run.ended) or tonumber(run.created) or 0 })
			end
		end
	end
	table.sort(cands, function(a: Cand, b: Cand)
		if a.key ~= b.key then
			return a.key < b.key
		end
		return tostring(a.run.run_id) < tostring(b.run.run_id)
	end)
	local n = 0
	for _, c in ipairs(cands) do
		if n >= over then
			break
		end
		n += 1
		close_block(c.run)
	end
	S.cap_over = n < over and watched
end

-- ---------- tern state: liveness and reconcile (EN §5.4, LA §8.2) ----------

local start_launch: (Run, RT) -> ()

local function gap_precedes(run: Run): boolean
	local since = tonumber(run.created) or 0
	for _, g in ipairs(S.gaps) do
		if g.to >= since then
			return true
		end
	end
	return false
end

-- An in-flight run Tern restarted under. A daemon restart stops every pane's program: the panes of hidden tabs come
-- back asleep with no process and nothing wakes them (this never does), a shown one comes back running Tern's reopen
-- command (no launch marker), and neither carries on the turn. A completed turn in the session tail is left to the
-- tail rule (poll_unobserved); anything else was cut off, including the failed turn omp records when it is stopped.
local function settle_restarted(run: Run, rt: RT)
	if rt.restarted or rt.finishing then
		return
	end
	rt.restarted = true
	read_facts(run, function(facts)
		if S.runs[tostring(run.run_id)] == nil then
			return
		end
		if facts ~= nil and facts.completed_turn and facts.failed_reason == nil then
			return
		end
		apply_facts(run, facts) -- the session file (for Open run) and the cost so far
		run.summary = nil -- a cut-off turn has no result: the run says why it stopped
		transition(run, "failed", "interrupted", { detail = "tern_restarted" })
	end)
end

local function process_liveness(st: tern_state.State, asked_at: number)
	local now = wall()
	for _, run in ipairs(sorted_runs()) do
		local state = tostring(run.state)
		local key = tostring(run.job_id) .. "/" .. tostring(run.run_id)
		local rt = rt_of(run)
		if state == "scheduled" then
			continue
		end
		if run.block == nil then
			-- a launch that never reported: adopt the orphan pane, or re-queue after ORPHAN_WAIT_S
			if state == "launching" and rt.stage ~= "queued" then
				local b = st.by_run[key]
				if b ~= nil then
					run.block = b.id
					S.by_block[b.id] = tostring(run.run_id)
					transition(run, "running", nil, { block = b.id, tab = b.tab, started = now })
				elseif rt.stage == nil and now - (tonumber(run.state_since) or now) >= const.ORPHAN_WAIT_S then
					rt.stage = "relaunch" -- only from a settled stage: a preflight in flight ("checking") must not be duplicated
				end
			end
			continue
		end
		if (tonumber(run.started) or 0) >= asked_at and state == "running" then
			continue -- launched after this `tern ls` was requested
		end
		-- still the run's pane: it carries the launch marker or holds the run's omp session (a daemon restart
		-- relaunches a shown pane with Tern's reopen command, which has no marker); parked panes count, they run on
		local b = st.blocks[tostring(run.block)]
		local ours = b ~= nil and b.run_key == key
		if not ours then
			-- Gone with no `pane_closed` heard (that would have recorded it already): the daemon lost it, a restart.
			-- The event may still be on its way, so it is decided on the next pump (settle_vanished).
			if run.close_requested ~= true and run.cancel_requested ~= true and rt.vanished == nil then
				rt.vanished = now
			end
		else
			rt.vanished = nil
			local ex: number? = b.exited
			if ex == nil and rt.exit_status ~= nil then
				ex = rt.exit_status
			end
			if ex ~= nil then
				handle_exit(run, ex)
			elseif (b.hibernated == true or tern_state.marker(b) == nil) and (state == "running" or state == "needs_input") then
				-- asleep, or relaunched by Tern (only the omp session file still names the run)
				settle_restarted(run, rt)
			end
		end
	end
end

-- Re-reads every window's tern state, then runs liveness and the pane cap. Single flight; cb(State?) afterwards.
local function refresh_state(cb: ((tern_state.State?) -> ())?)
	local b = tern_bin()
	if b == nil then
		if cb then
			cb(nil)
		end
		return
	end
	if S.ls_busy then
		if cb then
			table.insert(S.ls_waiters, cb)
		end
		return
	end
	S.ls_busy = true
	S.refresh_due = false
	local asked = wall()
	S.last_inspect = asked
	-- `tern inspect` alone covers liveness; each window's `tern ls` is read only when the cap needs to know who
	-- looks at a pane
	local lean = not (S.cap_check_due or S.cap_over)
	tern_state.snapshot_all(b, function(st)
		S.ls_busy = false
		if st ~= nil then
			local prev = S.tstate
			if prev ~= nil and not st.all_windows then
				-- a lean read can't say which window holds another window's pane: keep what the last full read said
				for id, blk in pairs(st.blocks) do
					local old = prev.blocks[id]
					if blk.window == nil and old ~= nil then
						blk.window = old.window
					end
				end
			end
			S.tstate = st
			pcall(daemon_events.note_clients, st.clients)
			local ok, err = pcall(function()
				process_liveness(st, asked)
				if st.all_windows then
					enforce_cap(st)
				end
			end)
			if not ok then
				log_error("runner: liveness", tostring(err))
			end
			if st.all_windows then
				S.cap_check_due = false
			end
		end
		if cb then
			cb(st)
		end
		local waiters = S.ls_waiters
		S.ls_waiters = {}
		for _, w in ipairs(waiters) do
			w(st)
		end
	end, lean)
end

-- ---------- preflight and admission (EN §5.6, §6.4) ----------

type PreResult = { bins: any, prompt: string, role_unverified: boolean }

local function preflight(run: Run, job: { [string]: any }, done: (string?, PreResult?) -> ())
	local settings = jobs.settings()
	if jobs.get(job.id) == nil or job.approval == "read_only" then
		return done("invalid_job", nil)
	end
	local function with_bins(b: any)
		-- a flag the job's settings add that this omp doesn't know would make omp exit 2: don't start
		local eff: { [string]: any } = {
			max_cost = if run.max_cost ~= nil then run.max_cost else job.max_cost,
			untrusted_project = if run.untrusted_project ~= nil then run.untrusted_project else job.untrusted_project,
		}
		local need, what = bins.lacks(b, eff)
		if need ~= nil then
			run.detail = need .. "|" .. tostring(what)
			return done("omp_too_old", nil)
		end
		local cwd = tostring(job.cwd)
		if cwd:find("%c") ~= nil then
			return done("cwd_unsafe", nil) -- cwd is only an argv element; only control characters are refused
		end
		local h = home():gsub("/+$", "")
		if h ~= "" and cwd:gsub("/+$", "") == h and job.allow_home ~= true then
			return done("cwd_home", nil)
		end
		proc({ "/bin/test", "-d", cwd }, { timeout_ms = 3000 }, function(r)
			if r.status ~= 0 then
				return done("cwd_missing", nil)
			end
			local prompt = jobs.prompt(job.id)
			if prompt == nil then
				return done("prompt_missing", nil)
			end
			if prompt:gsub("%s", "") == "" then
				return done("prompt_empty", nil)
			end
			if #prompt > const.PROMPT_MAX then
				return done("prompt_too_large", nil)
			end
			local role = tostring(job.role or "default")
			local function with_list(list: { string }?)
				local unverified = list == nil
				if list ~= nil then
					local present = false
					for _, r2 in ipairs(list) do
						if r2 == role then
							present = true
						end
					end
					if not present then
						roles.invalidate(cwd)
						return done("role_missing", nil)
					end
				end
				done(nil, { bins = b, prompt = prompt, role_unverified = unverified })
			end
			local cached = roles.cached(cwd, ROLE_FIRE_CACHE_S)
			if cached ~= nil then
				return with_list(cached)
			end
			roles.list(b.omp, cwd, function(list)
				with_list(list)
			end)
		end)
	end
	bins.resolve(settings, function(b, berr)
		if b == nil then
			return done(berr or "omp_missing", nil)
		end
		if not T().fs.exists(b.omp) then
			-- the cached path went stale (omp moved or removed): re-resolve once
			bins.invalidate()
			return bins.resolve(settings, function(b2, e2)
				if b2 == nil or not T().fs.exists(b2.omp) then
					return done(e2 or "omp_missing", nil)
				end
				with_bins(b2)
			end, true)
		end
		with_bins(b)
	end)
end

local function others_active(run: Run): boolean
	for id, r in pairs(S.runs) do
		if r ~= run and r.job_id == run.job_id then
			local s = tostring(r.state)
			if s == "launching" or s == "running" or s == "needs_input" then
				return true
			end
		end
	end
	return false
end

local function active_count(): number
	local n = 0
	for _, r in pairs(S.runs) do
		local s = tostring(r.state)
		if s == "launching" or s == "running" or s == "needs_input" then
			n += 1
		end
	end
	return n
end

local function slot_local(slot: number): string?
	local ok, s = pcall(function()
		return timefmt.date("%a %Y-%m-%d %H:%M", slot)
	end)
	return ok and s :: string or nil
end

function start_launch(run: Run, rt: RT)
	local job = jobs.get(tostring(run.job_id))
	local b = rt.bins
	if job == nil or b == nil or rt.prompt == nil then
		return
	end
	pcall(keepawake.sync) -- Availability: keep awake while runs are in progress (a run started)
	local settings = jobs.settings()
	local defaults = type(settings.defaults) == "table" and settings.defaults or {}
	local where = (type(defaults.placement) == "table" and defaults.placement.where) or "session"
	local req: launcher.LaunchRequest = {
		run = run,
		job = job,
		prompt = rt.prompt,
		bins = b,
		session_name = tostring(settings.session_name or const.SESSION_NAME_DEFAULT),
		where = tostring(where),
		focus = tostring(run.focus_override or defaults.focus or "keep"),
		trigger = tostring(run.trigger),
		slot_local = slot_local(tonumber(run.slot) or wall()),
		-- a run started from a window opens there; any other in the window the user last acted from
		window = if type(run.window) == "string" then run.window else (block_window(run.from_block, nil) or S.last_window),
	}
	req.context = rt.cond_context
	rt.stage = "queued"
	launcher.enqueue(req, function(res, err)
		if S.runs[tostring(run.run_id)] == nil then
			-- cancelled or dropped while waiting: do not leave a stray pane behind
			if res ~= nil then
				local tb = tern_bin()
				if tb ~= nil then
					proc(tern_state.with_window({ tb, "close", res.block }, res.window), { timeout_ms = 8000 }, function() end)
				end
			end
			return
		end
		if res ~= nil then
			if run.state ~= "launching" then
				-- never close the run's own pane (a duplicate attempt may have adopted the same block)
				if res.block ~= tostring(run.block) then
					local tb = tern_bin()
					if tb ~= nil then
						proc(tern_state.with_window({ tb, "close", res.block }, res.window), { timeout_ms = 8000 }, function() end)
					end
				end
				return
			end
			run.block = res.block
			run.window = res.window -- nil when its window closed and the first window took it
			S.by_block[res.block] = tostring(run.run_id)
			transition(run, "running", nil, {
				block = res.block,
				tab = res.tab,
				session = res.session,
				placement_used = res.placement_used,
				started = wall(),
			})
			return
		end
		local code = err and err.code or "launch_error"
		local text = err and err.text or ""
		if code == "data_unwritable" then
			transition(run, "failed", "data_unwritable", { detail = text })
		elseif code == "launch_timeout" then
			transition(run, "failed", "launch_timeout", { detail = text })
		else
			transition(run, "failed", "launch_error", { detail = text })
		end
	end)
end

local function blocked(run: Run, code: string)
	transition(run, "blocked", code, {})
end

local function run_admission(run: Run, rt: RT, now: number)
	local settings = jobs.settings()
	local job = jobs.get(tostring(run.job_id))
	if job == nil then
		return
	end
	-- overlap (EN §6.2)
	local mode = tostring(job.overlap or "skip")
	if mode ~= "parallel" and others_active(run) then
		if mode == "queue" then
			return -- wait for the previous run (latest waiting slot wins, below)
		end
		transition(run, "skipped", "overlap", {})
		return
	end
	-- cap (EN §6.3)
	local limit = tonumber(settings.max_concurrent) or const.MAX_CONCURRENT_DEFAULT
	if active_count() >= limit then
		if not rt.cap_marked then
			rt.cap_marked = true
			ledger.transition(run, "scheduled", "waiting_cap", { cap_limit = limit }, now)
			mark(run)
		end
		if now - (tonumber(run.created) or now) >= (tonumber(settings.cap_wait_s) or const.CAP_WAIT_S_DEFAULT) then
			transition(run, "skipped", "cap", { cap_limit = limit })
		end
		return
	end
	-- catch-up spacing (EN §5.6 step 7)
	if run.trigger == "catchup" then
		local spacing = tonumber(settings.catchup_spacing_s) or const.CATCHUP_SPACING_S_DEFAULT
		if now - S.last_catchup_launch < spacing then
			return
		end
		S.last_catchup_launch = now
	end
	-- the launch
	local b = rt.bins
	local fields: { [string]: any } = {
		omp_path = b.omp,
		omp_version = b.omp_version,
		prompt_head = clip(rt.prompt or "", 200),
		overlay = true,
	}
	if run.reason_code == "waiting_cap" then
		run.reason_code = nil
	end
	if transition(run, "launching", nil, fields) then
		start_launch(run, rt)
	end
end

-- A skipped run that repeats the previous skip (same reason and text) folds into that row. An AI skip also folds
-- when its reason differs, as long as both slots fall on the same local day.
local function fold_skip(run: Run)
	local list = ledger.recent(tostring(run.job_id), 3)
	for _, prev in ipairs(list) do
		if prev.run_id ~= run.run_id then
			local same = prev.cond_text == run.cond_text
			if not same and run.reason_code == "cond_ask" then
				local a, b = tonumber(prev.last) or tonumber(prev.slot), tonumber(run.slot)
				same = a ~= nil and b ~= nil and ledger.day_key(a) == ledger.day_key(b)
			end
			if prev.state == "skipped" and prev.reason_code == run.reason_code and same then
				ledger.fold(prev, run, wall())
				mark(nil)
			end
			return
		end
	end
end

local function evaluate_run(run: Run, rt: RT, job: { [string]: any })
	local others: { Run } = {}
	for _, r in pairs(S.runs) do
		if r ~= run and r.job_id == run.job_id then
			table.insert(others, r)
		end
	end
	cond_eval.evaluate(job, { dry = false, trigger = run.trigger, event = run.trigger_event, slot = run.slot, now = wall(), others = others }, function(v: any)
		local id = tostring(run.run_id)
		if S.runs[id] == nil or run.state ~= "scheduled" then
			return
		end
		local st = jobs.state(job.id)
		cond_eval.apply_baselines(job, v)
		if v.ok then
			cond_eval.note_pass(st)
			run.cond_passed = true
			run.cond_cost = v.cost
			run.cursor_next = if next(v.proposals) ~= nil then v.proposals else nil
			rt.cond_context = v.context
			rt.cond_done = true
			rt.stage = "ready"
			mark(run)
			jobs.save_state()
		elseif v.code == "cond_error" then
			local before = cond_eval.note_error(st, v.error_code)
			transition(run, "blocked", "cond_error", { cond_text = v.text, cond_cost = v.cost, incident_repeat = if before > 0 then true else nil })
			if before == 0 then
				alert(run, "cond_error", v.alert or clip(tostring(run.reason), 120))
			end
			local limit = tonumber(job.pause_after_failures) or 3
			if limit ~= 0 and before + 1 >= limit and job.enabled ~= false then
				jobs.pause(job.id, "conditions")
				alert(run, "paused", string.format("Its conditions couldn't be checked %d times in a row. Fix them, then resume it.", before + 1))
			end
			jobs.save_state()
		else
			cond_eval.note_skip(st, v.code, v.text, run.slot)
			transition(run, "skipped", v.code, { cond_text = v.text, cond_cost = v.cost, count = 1, first = run.slot, last = run.slot })
			fold_skip(run)
			jobs.save_state()
		end
	end)
end

local function advance_scheduled(now: number)
	local list = sorted_runs()
	-- overlap=queue: only the newest waiting slot of a job survives
	local newest: { [string]: Run } = {}
	for _, run in ipairs(list) do
		if run.state == "scheduled" then
			local job = jobs.get(tostring(run.job_id))
			if job ~= nil and job.overlap == "queue" and rt_of(run).stage == "ready" then
				local prev = newest[tostring(run.job_id)]
				if prev ~= nil then
					transition(prev, "skipped", "overlap_replaced", {})
				end
				newest[tostring(run.job_id)] = run
			end
		end
	end
	for _, run in ipairs(list) do
		if run.state == "scheduled" and S.runs[tostring(run.run_id)] ~= nil then
			local rt = rt_of(run)
			local job = jobs.get(tostring(run.job_id))
			if job == nil then
				-- handled by drop_deleted
			elseif jobs.settings().paused_all == true then
				-- EN §6.7: Pause all is an absolute kill switch, including for runs already claimed
				transition(run, "skipped", "paused_all", {})
			elseif job.enabled == false and run.trigger ~= "manual" and jobs.state(job.id).done ~= true then
				-- Paused by the user (or for failures) while this run waited. A one-shot also turns
				-- itself off (`done`) as soon as its run is claimed; that run must still go ahead.
				transition(run, "cancelled", "user_stop", {})
			elseif rt.stage == nil then
				rt.stage = "checking"
				preflight(run, job, function(code, pre)
					if S.runs[tostring(run.run_id)] == nil or run.state ~= "scheduled" then
						return
					end
					if code ~= nil then
						return blocked(run, code)
					end
					local p = pre :: PreResult
					rt.bins, rt.prompt = p.bins, p.prompt
					if p.role_unverified then
						local notes = type(run.notes) == "table" and run.notes or {}
						table.insert(notes, "role_unverified")
						run.notes = notes
					end
					rt.stage = "ready"
					mark(run)
				end)
			elseif rt.stage == "ready" then
				local needs = type(job.conditions) == "table"
					and #job.conditions > 0
					and run.trigger ~= "test"
					and run.cond_bypass == nil
					and not rt.cond_done
				if needs then
					local mode = tostring(job.overlap or "skip")
					if mode ~= "parallel" and others_active(run) then
						if mode ~= "queue" then
							transition(run, "skipped", "overlap", {})
						end
					else
						rt.stage = "conditions"
						evaluate_run(run, rt, job)
					end
				else
					run_admission(run, rt, now)
				end
			end
		end
	end
end

-- A launch that never reported (restored at load, or its `tern new` was lost) and left no pane: run the
-- preflight again to rebuild the request, then queue the launch (EN §5.4: safe, the pane provably doesn't exist).
local function relaunch_orphans()
	for _, run in ipairs(sorted_runs()) do
		local rt = rt_of(run)
		if run.state == "launching" and run.block == nil and rt.stage == "relaunch" then
			rt.stage = "checking"
			local job = jobs.get(tostring(run.job_id))
			if job == nil then
				continue
			end
			preflight(run, job, function(code, pre)
				if S.runs[tostring(run.run_id)] == nil or run.state ~= "launching" then
					return
				end
				if code ~= nil then
					transition(run, "failed", "launch_error", { detail = "Blocked: " .. code })
					return
				end
				local p = pre :: PreResult
				rt.bins, rt.prompt = p.bins, p.prompt
				start_launch(run, rt)
			end)
		end
	end
end

-- ---------- claims and the due scan (EN §5.6, §6.1) ----------

local function remove_inflight(id: string)
	local list = jobs.inflight()
	for i = #list, 1, -1 do
		if list[i] == id then
			table.remove(list, i)
		end
	end
end

-- Persist a new run before anything acts on it (claim-then-act). nil when the claim could not be written. `extra`:
-- more fields of the record (an event run's trigger_event and chain_depth).
local function claim(job: { [string]: any }, run_id: string, trigger: string, slot: number, now: number, focus_override: string?, extra: { [string]: any }?): Run?
	local run = ledger.new(job, { run_id = run_id, trigger = trigger, slot = slot, now = now, focus_override = focus_override })
	for k, v in pairs(extra or {}) do
		run[k] = v
	end
	table.insert(jobs.inflight(), run_id)
	S.runs[run_id] = run
	S.rt[run_id] = {}
	local ok_ledger = ledger.save(run)
	local ok_state = jobs.save_state()
	if not (ok_ledger and ok_state) then
		S.runs[run_id] = nil
		S.rt[run_id] = nil
		remove_inflight(run_id)
		-- never persisted: drop it from the ledger cache so the retried slot (same deterministic run id) isn't mistaken for handled
		ledger.forget(run)
		log_warn("runner: claim not persisted", run_id)
		return nil
	end
	mark(run)
	return run
end

-- A run record that never launches (skipped / missed): created and terminal at once.
local function record_only(job: { [string]: any }, run_id: string, trigger: string, slot: number, now: number, state: string, code: string, fields: { [string]: any })
	if ledger.get(run_id) ~= nil then
		return
	end
	local f: { [string]: any } = { run_id = run_id, trigger = trigger, slot = slot, now = now }
	for k, v in pairs(fields) do
		f[k] = v
	end
	local run = ledger.new(job, f)
	ledger.transition(run, state, code, nil, now)
	mark(run)
end

local function finish_once(job: { [string]: any })
	jobs.pause(job.id, nil :: any)
	local st = jobs.state(job.id)
	st.done = true
	jobs.save_state()
end

local function due_scan(now: number)
	local settings = jobs.settings()
	local paused_all = settings.paused_all == true
	local health_ok = store.health() == "ok"
	local touched = false
	local list: { { [string]: any } } = {}
	for _, j in ipairs(jobs.list()) do
		table.insert(list, j)
	end
	for _, job in ipairs(list) do
		if job.enabled == false or not jobs.timed(job) then
			continue -- Manual only and event jobs have no due times, catch-up or missed runs
		end
		local st = jobs.state(job.id)
		local view = jobs.policy_view(job)
		local ok, res = pcall(policy.decide, view, now)
		if not ok then
			log_error("runner: policy.decide", tostring(job.id), tostring(res))
			continue
		end
		if res.fire == nil and res.missed == nil then
			if st.next_run ~= res.next_run then
				st.next_run = res.next_run
				touched = true
			end
			if res.done then
				finish_once(job)
				touched = true
			end
			continue
		end
		if not paused_all and not health_ok then
			continue -- EN §5.6 step 2: do not claim; the slot stays due
		end
		local latest = res.fire ~= nil and res.fire.slot or res.missed.last
		local first_slot = res.missed ~= nil and res.missed.first or res.fire.slot
		local total = (res.fire ~= nil and 1 or 0) + (res.missed ~= nil and res.missed.count or 0)
		local old_cursor, old_next = st.cursor, st.next_run
		st.cursor = latest
		st.next_run = res.next_run
		touched = true
		if paused_all then
			record_only(job, ids.run_id(job.id, first_slot), "schedule", latest, now, "skipped", "paused_all", {
				count = total,
				first = first_slot,
				last = latest,
			})
		else
			if res.missed ~= nil then
				local over_window = res.fire == nil and job.catch_up ~= "skip"
				record_only(job, ids.run_id(job.id, res.missed.first), "schedule", res.missed.last, now, "missed", over_window and "late" or "asleep_or_closed", {
					count = res.missed.count,
					first = res.missed.first,
					last = res.missed.last,
					window_s = view.catch_up_window_s,
				})
			end
			if res.fire ~= nil then
				local run_id = ids.run_id(job.id, res.fire.slot)
				if S.runs[run_id] == nil and ledger.get(run_id) == nil then
					local run = claim(job, run_id, res.fire.catchup and "catchup" or "schedule", res.fire.slot, now, nil)
					if run == nil then
						st.cursor, st.next_run = old_cursor, old_next
					end
				end
			end
		end
		if res.done then
			finish_once(job)
		end
	end
	if touched then
		jobs.save_state()
		S.pub_dirty = true
		S.min_dirty = true
	end
end

-- The earliest next_run of the jobs due_scan acts on (math.huge when none), cached until a due scan or a publish may
-- have moved it. A job still without a next_run waits for the slow tick's scan to arm it.
local function next_due(): number
	if S.min_dirty then
		S.min_dirty = false
		local m = math.huge
		for _, job in ipairs(jobs.list()) do
			if job.enabled ~= false and jobs.timed(job) then
				local n = tonumber(jobs.state(job.id).next_run)
				if n ~= nil and n < m then
					m = n
				end
			end
		end
		S.min_next = m
	end
	return S.min_next
end

-- ---------- live view (manager rows / detail) ----------

local LIVE_MESSAGE_MAX = 500

local function live_sig(live: { [string]: any }): string
	local tool = live.tool
	return table.concat({
		tostring(live.obs),
		tostring(live.model),
		tostring(live.last_message),
		tostring(live.cost),
		tostring(live.tools),
		tostring(live.requests),
		if tool ~= nil then tostring(tool.name) .. "|" .. tostring(tool.detail) .. "|" .. tostring(tool.since) else "-",
	}, "\31")
end

local function build_live(run_id: string): { [string]: any }?
	local run = S.runs[run_id]
	local rt = S.rt[run_id]
	if run == nil or rt == nil or (run.state ~= "running" and run.state ~= "needs_input") then
		return nil
	end
	local lt = rt.live_tail
	local lm: string? = nil
	if lt ~= nil and lt.last_message ~= nil then
		lm = lt.last_message
	elseif type(run.last_message) == "string" then
		lm = run.last_message :: string
	end
	if lm ~= nil then
		lm = clip(session_tail.body(lm), LIVE_MESSAGE_MAX)
		if lm == "" then
			lm = nil
		end
	end
	local tool = rt.live_tool
	return {
		obs = if rt.obs ~= nil then rt.obs.state else nil,
		model = run.model,
		last_message = lm,
		cost = if lt ~= nil then lt.cost else nil,
		tools = if lt ~= nil then lt.tools else nil,
		requests = if lt ~= nil then lt.requests else nil,
		tool = if tool ~= nil then { name = tool.name, detail = tool.detail, since = tool.since } else nil,
		updated = rt.live_updated or wall(),
	}
end

-- Marks subscribers dirty only when what the manager would draw changed.
local function check_live(run: Run)
	local id = tostring(run.run_id)
	local rt = S.rt[id]
	local live = build_live(id)
	if rt == nil or live == nil then
		return
	end
	local sig = live_sig(live)
	if rt.live_sig ~= sig then
		rt.live_sig = sig
		S.sub_dirty = true
	end
end

local function apply_live_facts(run: Run, facts: session_tail.Facts)
	local rt = rt_of(run)
	if apply_run_facts(run, facts) then
		mark(run) -- the wait drives the needs-you state and its notice
	end
	rt.live_tail = { cost = facts.cost, tools = facts.tools, requests = facts.requests, last_message = facts.last_message }
	local t = facts.tool
	if t == nil then
		rt.live_tool = nil
	else
		local cur = rt.live_tool
		local same = cur ~= nil and cur.name == t.name and cur.detail == t.detail and cur.id == t.id
		if not same then
			rt.live_tool = { id = t.id, name = t.name, detail = t.detail, since = wall() }
		end
	end
	rt.live_updated = wall()
end

-- One tail per run at a time; no session file yet => read_facts reports nil and nothing is spawned.
local function refresh_live_one(run: Run, now: number)
	local rt = rt_of(run)
	if rt.tail_busy or rt.finishing then
		return
	end
	rt.live_at = now
	rt.tail_busy = true
	read_facts(run, function(facts)
		rt.tail_busy = false
		if S.runs[tostring(run.run_id)] == nil or (run.state ~= "running" and run.state ~= "needs_input") then
			return
		end
		if facts ~= nil then
			apply_live_facts(run, facts)
		end
		check_live(run)
	end)
end

local function refresh_live(now: number)
	for id in pairs(readers) do
		if S.runs[id] == nil then
			readers[id] = nil -- the run ended: its facts are frozen in the ledger
		end
	end
	for _, run in ipairs(sorted_runs()) do
		if run.state == "running" or run.state == "needs_input" then
			local rt = rt_of(run)
			if now - (rt.live_at or 0) >= const.LIVE_TAIL_S then
				refresh_live_one(run, now)
			end
		end
	end
end

-- ---------- the daemon's event stream (R2; R9: raw in, host decides) ----------

-- The stream's latest state for a run's pane is current: heard from the child running now, and its omp wasn't
-- stopped under it since (rt.restarted). Otherwise the session tail decides (poll_unobserved).
local function stream_fresh(rt: RT): boolean
	local o = rt.obs
	return o ~= nil and o.gen == daemon_events.gen() and daemon_events.up() and rt.restarted ~= true
end

-- A `status_changed` for a run's pane: "working", "waiting_input" or "idle". `finished` is "done" or "failed" when
-- the report says a turn ended (Tern's `outcome`).
local function on_obs(block: string, state: string, finished: string?)
	local run_id = S.by_block[block]
	local run = run_id and S.runs[run_id]
	if run == nil then
		return
	end
	local rt = rt_of(run)
	local now = wall()
	local g = daemon_events.gen()
	local prev = rt.obs
	if prev == nil or prev.state ~= state or prev.gen ~= g then
		-- a resync repeating the state keeps how long it has held
		rt.obs = { state = state, since = if prev ~= nil and prev.state == state then prev.since else now, gen = g }
		if prev ~= nil and prev.state ~= state then
			refresh_live_one(run, now) -- state change: refresh the tail now
		end
	end
	if run.observed ~= true then
		run.observed = true
		mark(run)
	end
	if state == "working" then
		if run.busy_seen ~= true then
			run.busy_seen = true
			run.first_work_at = now
			mark(run)
		end
		if run.state == "needs_input" then
			transition(run, "running", nil, {})
		end
	end
	if S.runs[tostring(run.run_id)] ~= nil then
		check_live(run)
	end
	-- omp itself reported the end of its turn, so no idle hold is needed
	if
		finished ~= nil
		and S.runs[tostring(run.run_id)] ~= nil
		and (run.state == "running" or run.state == "needs_input")
	then
		if run.busy_seen ~= true then
			run.busy_seen = true
			mark(run)
		end
		if finished == "failed" then
			rt.reported_failed = true
		end
		begin_finish(run, false)
	end
end

-- `pane_closed`: a run's pane was closed. Our own `tern close` (stop, time limit, cap, after-run close) sets
-- close_requested or cancel_requested before it asks, and the run's outcome is recorded already. Any other closer
-- is the user: a window (the event's `by_kind`), or their own `tern close`.
local function on_pane_closed(block: string)
	local id = S.by_block[block]
	local run = id and S.runs[id]
	if run == nil then
		return
	end
	S.refresh_due = true
	rt_of(run).vanished = nil
	if run.close_requested == true or run.cancel_requested == true then
		return
	end
	run.cancel_requested = true
	transition(run, "cancelled", "closed_by_user", {})
end

-- One event from the stream (lib/daemon_events.luau). Pane ids are decimal strings.
local function on_stream(ev: { [string]: any })
	local kind = ev.event
	local block = ev.pane
	if type(block) ~= "string" then
		return
	end
	if kind == "status_changed" then
		local state = ev.state
		if state == "working" or state == "waiting_input" or state == "idle" then
			local outcome = if state == "idle" then ev.outcome else nil
			on_obs(block, state, if outcome == "done" then "done" elseif outcome == "error" then "failed" else nil)
		end
	elseif kind == "pane_closed" then
		on_pane_closed(block)
	elseif kind == "pane_exited" then
		-- as the host's own pane_exited hook does: the pump reads the exit status, then Tern's state
		if S.by_block[block] ~= nil then
			table.insert(S.events, { pane = tonumber(block), status = tonumber(ev.status) or 0 })
		end
	elseif kind == "pane_hibernated" then
		-- the pane keeps its id and stays the run's; its omp is stopped, so the run follows the asleep rule
		local id = S.by_block[block]
		local run = id and S.runs[id]
		if run ~= nil and (run.state == "running" or run.state == "needs_input") then
			settle_restarted(run, rt_of(run))
		end
	elseif kind == "pane_woke" then
		if S.by_block[block] ~= nil then
			S.refresh_due = true
		end
	end
end

-- A run pane missing from `tern inspect` (process_liveness) with still no `pane_closed` a pump later: the daemon
-- lost it (it restarted, or Tern quit), so the run was cut off. "Closed by you" takes a `pane_closed`.
local function settle_vanished(now: number)
	for _, run in ipairs(sorted_runs()) do
		local rt = S.rt[tostring(run.run_id)]
		local at = if rt ~= nil then rt.vanished else nil
		if rt ~= nil and at ~= nil and now > at then
			rt.vanished = nil
			if run.close_requested ~= true and run.cancel_requested ~= true and const.TERMINAL[tostring(run.state)] ~= true then
				-- a daemon/heartbeat gap before it (EN §7.3): Tern was closed; otherwise the daemon restarted
				transition(run, "failed", "interrupted", if gap_precedes(run) then {} else { detail = "tern_restarted" })
			end
		end
	end
end

-- Tern's state is read every slow tick while the stream is down or a launch waits for its pane, else every
-- INSPECT_S while runs are in flight: the stream reports states, closes and exits as they happen.
local function poll_due(now: number): boolean
	local any = false
	for _, run in pairs(S.runs) do
		if run.state == "launching" then
			return true
		elseif run.state == "running" or run.state == "needs_input" then
			any = true
		end
	end
	return any and (not daemon_events.up() or now - S.last_inspect >= const.INSPECT_S)
end

-- ---------- advancing runs ----------

local function advance_runs(now: number)
	daemon_events.tick()
	settle_vanished(now)
	for _, run in ipairs(sorted_runs()) do
		local state = tostring(run.state)
		if state ~= "running" and state ~= "needs_input" then
			continue
		end
		local rt = rt_of(run)
		local obs = rt.obs
		local fresh = stream_fresh(rt)
		local awake = awake_s(run, now) -- the time limit and no_response count time awake only
		local limit = tonumber(run.max_runtime_s) or const.MAXRUN_DEFAULT_S
		if awake >= limit + const.MAXRUN_GRACE_S then
			force_deadline(run)
		elseif fresh and obs ~= nil then
			if state == "running" and obs.state == "waiting_input" and now - obs.since >= const.NEEDS_INPUT_S then
				if transition(run, "needs_input", nil, {}) then
					alert(run, "needs_input", "Waiting for you.")
				end
			elseif state == "needs_input" and obs.state == "waiting_input" then
				if now - (tonumber(run.state_since) or now) >= const.NEEDS_INPUT_REMIND_S then
					alert(run, "needs_input_reminder", "Still waiting for you.")
				end
			elseif obs.state == "idle" and run.busy_seen == true and now - obs.since >= const.FINISH_CONFIRM_S and not rt.finishing then
				begin_finish(run, false)
			end
		end
		if
			S.runs[tostring(run.run_id)] ~= nil
			and run.state == "running"
			and run.observed == true
			and run.busy_seen ~= true
			and fresh -- old states prove nothing: leave such runs to the tail and deadline tiers
			and awake >= const.NO_RESPONSE_S
		then
			transition(run, "failed", "no_response", {})
		end
	end
end

-- The stream says nothing current about a run (it is down, omp was stopped under the run, or omp doesn't report
-- its state): the session tail shows a completed assistant turn that has not grown for 15 s (EN §7.3 T2).
-- The same read refreshes the run's live facts, so refresh_live skips its own read this round.
local function poll_unobserved(now: number)
	for _, run in ipairs(sorted_runs()) do
		if run.state == "running" or run.state == "needs_input" then
			local rt = rt_of(run)
			if not stream_fresh(rt) and not rt.tail_busy and not rt.finishing and now - (tonumber(run.started) or now) >= 20 then
				rt.tail_busy = true
				rt.live_at = now
				read_facts(run, function(facts)
					rt.tail_busy = false
					if S.runs[tostring(run.run_id)] == nil then
						return
					end
					if facts ~= nil then
						apply_live_facts(run, facts)
						check_live(run)
					end
					if facts ~= nil and (facts.completed_turn or capped(run, facts)) then
						-- growth is a new reply: side requests after the turn (a title, a prediction) add cost, not turns
						local sig = string.format("%d|%s|%d", facts.requests, tostring(facts.session_id), #(facts.last_message or ""))
						if rt.tail_sig ~= sig then
							rt.tail_sig, rt.tail_since = sig, wall()
						elseif wall() - (rt.tail_since or wall()) >= 15 then
							finish_with(run, facts, true)
						end
					else
						rt.tail_sig = nil
					end
				end)
			end
		end
	end
end

-- A run whose job was deleted: stop tracking and close its pane, write nothing (the ledger is gone).
local function drop_deleted()
	for _, run in ipairs(sorted_runs()) do
		if jobs.get(tostring(run.job_id)) == nil then
			local id = tostring(run.run_id)
			S.runs[id] = nil
			S.rt[id] = nil
			if run.block ~= nil then
				S.by_block[tostring(run.block)] = nil
				local b = tern_bin()
				if b ~= nil then
					proc(tern_state.with_window({ b, "close", tostring(run.block) }, run_window(run)), { timeout_ms = 8000 }, function() end)
				end
			end
			remove_inflight(id)
			mark(nil)
		end
	end
end

-- ---------- publishing ----------

local function setup_ok(): boolean
	local f = bins.found()
	return f.tern ~= nil and f.omp ~= nil and store.health() == "ok"
end

-- `hb_only` (pump, when only S.hb_dirty is set): just the heartbeat, in kv "hot", unless something published changed
-- on its own (snapshot.heartbeat). Otherwise a full publish, which still writes snapshot.json only when it changed.
local function publish(now: number, hb_only: boolean?)
	S.pub_dirty, S.hb_dirty = false, false
	local welcome = false
	local settings = jobs.settings()
	if settings.welcomed ~= true and not S.welcome_done then
		local mono = T().now()
		if S.welcome_until == nil then
			S.welcome_until = mono + WELCOME_HOLD_MS
		end
		if mono < (S.welcome_until :: number) then
			welcome = true
		else
			S.welcome_done = true
			jobs.set_settings({ welcomed = true })
		end
	end
	local inflight: { Run } = {}
	local view: snapshot.View = {
		inflight = inflight,
		managers = S.managers,
		setup_ok = setup_ok(),
		scheduler = "ok",
		welcome = welcome,
		host_widget = host_widget.active(),
	}
	if hb_only then
		local okh, done = pcall(snapshot.heartbeat, view, now)
		if okh and done then
			return
		end
	end
	for _, r in ipairs(sorted_runs()) do
		table.insert(inflight, r)
	end
	S.min_dirty = true -- whatever made this publish may have moved a next_run
	local ok, err = pcall(snapshot.publish, view, now)
	if not ok then
		log_error("runner: publish", tostring(err))
	end
end

local function notify_subs()
	S.sub_dirty = false
	for _, fn in pairs(S.subs) do
		pcall(fn)
	end
end

-- ---------- housekeeping (EN §2.5) ----------

local DRAFT_AGE_S = 7 * 86400
local sweep_running = false

-- Removes image files in prompts/ (pasted by Tern beside a prompt) that are over 7 days old and that no
-- prompt or trashed prompt links to. Never touches Markdown files or anything outside prompts/.
local function sweep_images()
	if sweep_running then
		return
	end
	local dir = store.path("prompts")
	sweep_running = true
	proc({ "/usr/bin/find", dir, "-type", "f", "!", "-name", "*.md", "-mtime", "+7" }, { timeout_ms = 10000 }, function(r)
		sweep_running = false
		if r.status ~= 0 or tostring(r.stdout) == "" then
			return
		end
		-- Trashed texts were prompts in prompts/, so their relative links resolve against the same folder.
		local referenced: { [string]: boolean } = {}
		local t0 = T().now()
		local h = home()
		for _, sub in { "prompts", "trash" } do
			for _, name in store.list(sub) do
				if name:match("%.md$") then
					local text = store.read_text(sub .. "/" .. name, const.PROMPT_MAX)
					-- A text that can't be read might link the image: delete nothing this time.
					if text == nil or T().now() - t0 > 300 then
						return
					end
					for _, ref in images.refs(text) do
						local path = images.resolve(ref.dest, dir, h)
						if path ~= nil then
							referenced[path] = true
						end
					end
				end
			end
		end
		local prefix = dir .. "/"
		for line in tostring(r.stdout):gmatch("[^\n]+") do
			if line:sub(1, #prefix) == prefix and not referenced[line] then
				store.remove(line)
			end
		end
	end)
end

local function housekeeping(now: number)
	local settings = jobs.settings()
	local t0 = T().now()
	for _, job in ipairs(jobs.list()) do
		if T().now() - t0 > 200 then
			break
		end
		pcall(ledger.prune, job.id, settings, now)
	end
	pcall(intents.prune, now)
	-- trash/ after 30 days (EN §2.5); names start with their creation time.
	for _, name in store.list("trash") do
		local at = tonumber(name:match("^(%d+)%-"))
		if at ~= nil and now - at > 30 * 86400 then
			store.remove("trash/" .. name)
		end
	end
	-- ctrl+o drafts live in prompts/ as <unix time>-<id>.md and age out after 7 days. A draft still open in a
	-- manager form is rewritten on save, so aging out an old one loses nothing saved. Job prompts are j_….md.
	for _, name in store.list("prompts") do
		local at = tonumber(name:match("^(%d+)%-.+%.md$"))
		if at ~= nil and now - at > DRAFT_AGE_S then
			store.remove("prompts/" .. name)
		end
	end
	-- Older versions kept drafts in drafts/. Age them the same way; once none is left, drop the folder (and
	-- any image Tern saved there).
	local kept = false
	for _, name in store.list("drafts") do
		local at = tonumber(name:match("^(%d+)%-"))
		if at ~= nil then
			if now - at > DRAFT_AGE_S then
				store.remove("drafts/" .. name)
			else
				kept = true
			end
		end
	end
	if not kept and store.exists("drafts") then
		store.remove("drafts")
	end
	sweep_images()
end

-- ---------- gaps and the pump ----------

-- First look after load (EN §5.3): the persisted heartbeat tells how long the host was down. Runs at load,
-- BEFORE the first liveness pass, so a pane lost to a daemon restart is classified as interrupted.
local function note_start_gap(now: number)
	local okh, hot = pcall(function()
		return T().kv.get("hot")
	end)
	if okh and type(hot) == "table" and type(hot.hb) == "number" and now - hot.hb > 30 then
		table.insert(S.gaps, { from = hot.hb, to = now })
		append_event({ ev = "down", from = hot.hb, to = now })
	end
end

-- The computer slept `secs`: each run in progress gets them in `slept_s`, so its time limit counts time awake only.
local function note_sleep(secs: number)
	for _, run in pairs(S.runs) do
		if (run.state == "running" or run.state == "needs_input") and run.started ~= nil then
			run.slept_s = (tonumber(run.slept_s) or 0) + secs
			mark(run)
		end
	end
end

-- EN §5.3. Returns true when a due scan must run now. Gap events carry the monotonic seconds of the same span
-- (`mono_s`): much less than the wall span means the computer slept.
local function detect_gap(now: number, mono: number): boolean
	local gap = false
	if S.first_pump then
		S.first_pump = false
		return true
	end
	local dw = now - S.last_wall
	local dm = (mono - S.last_mono) / 1000
	local mono_s = math.floor(dm + 0.5)
	if dw > 30 then
		gap = true
		table.insert(S.gaps, { from = S.last_wall, to = now })
		append_event({ ev = "gap", from = S.last_wall, to = now, mono_s = mono_s })
	elseif dw < -5 then
		-- the wall clock moved back: the slow-tick spacing is measured on it, so re-base or the tick stalls until it catches up
		S.last_slow = now - const.TICK_S
		S.last_house = now
		append_event({ ev = "clock_back", from = S.last_wall, to = now })
		for _, job in ipairs(jobs.list()) do
			jobs.state(job.id).next_run = nil
		end
	elseif math.abs(dw - dm) > const.CLOCK_SKEW_S then
		append_event({ ev = "clock_step", from = S.last_wall, to = now, mono_s = mono_s })
		for _, job in ipairs(jobs.list()) do
			jobs.state(job.id).next_run = nil
		end
	end
	-- the wall clock ran ahead of the monotonic one (which stops while the computer sleeps); equal clocks change nothing
	if dw - dm > const.CLOCK_SKEW_S then
		note_sleep(math.floor(dw - dm + 0.5))
	end
	return gap
end

-- Drop manager blocks whose pane is gone (otherwise the list only shrinks through the manager's own on_change).
local function prune_managers()
	if #S.managers == 0 then
		return
	end
	local okl, list = pcall(function()
		return T().pane.list()
	end)
	if not okl or type(list) ~= "table" then
		return
	end
	local live: { [string]: boolean } = {}
	for _, info in list do
		live[string.format("%.0f", info.pane)] = true
	end
	local removed = false
	for i = #S.managers, 1, -1 do
		if live[S.managers[i]] ~= true then
			table.remove(S.managers, i)
			removed = true
		end
	end
	if removed then
		S.pub_dirty = true
	end
end

local handlers: intents.Handlers

-- The setup rows as "id=ok" pairs, to notice when they change. setup_rows is assigned further down.
local setup_rows: () -> { any }
local function rows_sig(rows: { any }): string
	local parts: { string } = {}
	for _, r in rows do
		table.insert(parts, tostring(r.id) .. "=" .. tostring(r.ok))
	end
	return table.concat(parts, " ")
end

local function slow_tick(now: number, gap: boolean)
	S.last_hb = now
	S.last_hb_mono = T().now()
	prune_managers()
	pcall(store.retry_dirty)
	if S.ready then
		due_scan(now)
	end
	if S.cap_check_due or S.cap_over or poll_due(now) then
		refresh_state(nil)
	end
	if now - S.last_house >= HOUSEKEEPING_S then
		S.last_house = now
		housekeeping(now)
	end
	poll_unobserved(now)
	S.hb_dirty = true
	-- A manager drew the setup rows and they've changed since (a "needs attention" line drawn in the second after a
	-- reload or a wake, or a real problem that cleared): redraw it now, not when someone next presses a key in it.
	if S.health_seen ~= nil and next(S.subs) ~= nil and rows_sig(setup_rows()) ~= S.health_seen then
		S.sub_dirty = true
	end
end

local pump: () -> ()

function pump()
	pcall(function()
		T().timer(const.PUMP_MS, pump)
	end)
	local t0 = T().now()
	local now, mono = wall(), T().now()
	local ok, err = pcall(function()
		local gap = detect_gap(now, mono)
		S.last_wall, S.last_mono = now, mono
		intents.drain(t0 + 300, handlers)
		-- queued pane_exited events
		local events = S.events
		S.events = {}
		local exited_any = false
		for _, ev in ipairs(events) do
			local id = S.by_block[string.format("%.0f", ev.pane)]
			local run = id and S.runs[id]
			if run ~= nil then
				rt_of(run).exit_status = tonumber(ev.status) or 0
				exited_any = true
			end
		end
		local ticked = gap or now - S.last_slow >= const.TICK_S
		if ticked then
			S.last_slow = now
			slow_tick(now, gap)
		elseif exited_any or S.refresh_due then
			refresh_state(nil)
		elseif S.cap_check_due then
			refresh_state(nil)
		end
		-- A slot that came due since the last slow tick is claimed now, so its run starts within a pump of its minute.
		if not ticked and S.ready and now >= next_due() then
			due_scan(now)
			if now >= next_due() then
				S.min_next = math.huge -- still due (unhealthy data holds the slot): leave it to the slow tick
			end
		end
		drop_deleted()
		if S.ready then
			-- event triggers: matched, debounced and claimed here, then started below like a due slot
			if triggers.pump(now) then
				S.pub_dirty = true
				S.sub_dirty = true
			end
			advance_scheduled(now)
			relaunch_orphans()
		end
		advance_runs(now)
		refresh_live(now)
		for id in pairs(S.dirty_runs) do
			local run = S.runs[id]
			if run ~= nil then
				pcall(ledger.save, run)
			end
			S.dirty_runs[id] = nil
		end
		if S.pub_dirty or S.hb_dirty then
			publish(now, not S.pub_dirty)
			-- Acks and the 7-day expiry change the failed count without a run change; managers mirror it.
			local _, hot = snapshot.last()
			local failed = if hot ~= nil then tonumber(hot.failed_unseen) else nil
			if failed ~= S.failed_unseen then
				S.failed_unseen = failed
				S.sub_dirty = true
			end
		end
		host_widget.update(now)
		if S.sub_dirty then
			notify_subs()
		end
	end)
	if not ok then
		log_error("pump", tostring(err))
	end
	local dt = T().now() - t0
	if dt > 500 then
		log_warn("slow pump ms", dt)
	end
end

-- ---------- public API (manager, window intents) ----------

function runner.subscribe(fn: () -> ()): number
	local token = S.next_token
	S.next_token += 1
	S.subs[token] = fn
	return token
end

function runner.unsubscribe(token: number)
	S.subs[token] = nil
end

function runner.add_manager(block: string)
	for _, b in ipairs(S.managers) do
		if b == block then
			return
		end
	end
	table.insert(S.managers, block)
	S.pub_dirty = true
end

function runner.remove_manager(block: string)
	for i = #S.managers, 1, -1 do
		if S.managers[i] == block then
			table.remove(S.managers, i)
			S.pub_dirty = true
		end
	end
end

function runner.managers(): { string }
	return S.managers
end

function runner.inflight(): { Run }
	return sorted_runs()
end

-- Live detail of an in-flight (running / needs_input) run for the manager; nil otherwise. See build_live.
function runner.live(run_id: string): { [string]: any }?
	return build_live(run_id)
end

-- After any job/settings mutation by the manager: re-arm missing next runs, publish, notify subscribers.
function runner.changed()
	local now = wall()
	S.cap_check_due = true -- settings (max_finished_panes) may have changed
	for _, job in ipairs(jobs.list()) do
		local st = jobs.state(job.id)
		if job.enabled ~= false and st.next_run == nil and jobs.timed(job) and st.done ~= true then
			st.next_run = jobs.next_run(job, now)
		end
	end
	if S.loaded then
		publish(now)
	end
	notify_subs()
end

-- opts.origin: where the request came from; the run opens in that window.
function runner.run_now(job_id: string, opts: { focus_override: string?, bypass: string?, origin: Origin? }?): (boolean, string?)
	local settings = jobs.settings()
	if settings.paused_all == true then
		return false, "Resume all jobs to run."
	end
	if store.health() ~= "ok" then
		return false, "Agent Scheduler can't use its data right now. Check Setup."
	end
	local job = jobs.get(job_id)
	if job == nil then
		return false, "That job no longer exists."
	end
	if job.overlap ~= "parallel" then
		for _, r in pairs(S.runs) do
			if r.job_id == job.id then
				return false, "A run is already in progress."
			end
		end
	end
	local now = wall()
	local override = opts ~= nil and opts.focus_override or nil
	local run = claim(job, ids.manual_run_id(job.id, now), "manual", now, now, override)
	if run == nil then
		return false, "Agent Scheduler can't write its data right now."
	end
	local origin = if opts ~= nil then opts.origin else nil
	local window = origin_window(origin, nil)
	note_window(window)
	local from_block = if window == nil and origin ~= nil then origin.block else nil
	if (opts ~= nil and opts.bypass ~= nil) or window ~= nil or from_block ~= nil then
		run.cond_bypass = if opts ~= nil then opts.bypass else nil
		run.window = window
		run.from_block = from_block -- its window is looked up at launch, when the tern state may know it
		ledger.save(run)
	end
	return true, nil
end

local function empty_verdict(ok: boolean, code: string?, text: string?): any
	return { ok = ok, code = code, text = text, results = {}, proposals = {}, baselines = {}, context = {} }
end

-- Dry run of a job's conditions (nothing is recorded or changed). `job` may be an unsaved draft.
function runner.check_draft(job: { [string]: any }, cb: (any) -> ())
	local conds = job.conditions
	if type(conds) ~= "table" or #conds == 0 then
		return cb(empty_verdict(true, nil, nil))
	end
	local others: { Run } = {}
	for _, r in pairs(S.runs) do
		if r.job_id == job.id then
			table.insert(others, r)
		end
	end
	local now = wall()
	cond_eval.evaluate(job, { dry = true, trigger = "manual", slot = now, now = now, others = others }, cb)
end

function runner.check_conditions(job_id: string, cb: (any) -> ())
	local job = jobs.get(job_id)
	if job == nil then
		return cb(empty_verdict(false, "cond_error", "that job no longer exists"))
	end
	runner.check_draft(job, cb)
end

-- Forgets the watermarks (what the conditions have already seen) of a job.
function runner.forget_conditions(job_id: string): boolean
	cond_eval.forget(job_id)
	jobs.save_state()
	runner.changed()
	return true
end

function runner.stop(run_id: string): boolean
	local run = S.runs[run_id]
	if run == nil then
		return false
	end
	run.cancel_requested = true
	run.close_requested = true
	local had_block = run.block ~= nil
	if not transition(run, "cancelled", "user_stop", {}) then
		return false
	end
	if had_block then
		close_block(run)
		-- facts for "Open run" (session file, cost), filled in after the pane is closed
		read_facts(run, function(facts)
			apply_facts(run, facts)
			pcall(ledger.save, run)
		end)
	end
	return true
end

-- The pane that shows a run: its own while it is still the run's (launch marker or omp session), else a pane holding
-- the run's session file, else one holding another of its sessions (a copy someone reopened); nil when none is open.
local function run_pane(run: Run, st: tern_state.State): tern_state.Block?
	local key = tostring(run.job_id) .. "/" .. tostring(run.run_id)
	local own = if run.block ~= nil then st.blocks[tostring(run.block)] else nil
	if own ~= nil and own.run_key == key then
		return own
	end
	local file = run.session_file
	if type(file) == "string" and file ~= "" then
		for _, b in pairs(st.blocks) do
			if b.omp_session_file == file then
				return b
			end
		end
	end
	return st.by_run[key]
end

-- Brings a pane forward in its window: `tern focus`, or `tern unpark` for a parked pane (focus reaches only panes in
-- a tab).
local function show_pane(tb: string, blk: tern_state.Block, cb: (any) -> ())
	local verb = if blk.parked == true then "unpark" else "focus"
	proc(tern_state.with_window({ tb, verb, blk.id }, blk.window), { timeout_ms = 8000 }, cb)
end

function runner.focus_run(run_id: string, origin: Origin?)
	local run = S.runs[run_id] or ledger.get(run_id)
	local b = tern_bin()
	note_window(origin_window(origin, nil))
	if run == nil or b == nil then
		return
	end
	-- where Tern's state shows its pane (parked, or relaunched after a restart), else its block. The stream reports
	-- no parking, and Tern is re-read only every INSPECT_S while it runs: an older state is read again first.
	local function go(st: tern_state.State?)
		local blk = if st ~= nil then run_pane(run, st) else nil
		if blk ~= nil and blk.elsewhere == true and blk.window == nil then
			blk = nil -- known only from `tern inspect`'s panes, window unknown: name the run's window instead
		end
		if blk ~= nil then
			show_pane(b, blk, function() end)
		elseif run.block ~= nil then
			proc(tern_state.with_window({ b, "focus", tostring(run.block) }, run_window(run)), { timeout_ms = 8000 }, function() end)
		end
	end
	if S.tstate ~= nil and wall() - S.last_inspect < const.TICK_S then
		go(S.tstate)
	else
		refresh_state(function(st)
			go(st or S.tstate)
		end)
	end
end

-- LA §10: show the live pane, else resume the session in a new tab of the requesting window. Never a second omp on
-- a session a live pane holds. cb(ok, err, elsewhere) is optional; `elsewhere` is true when the pane was shown in
-- another window than the one the request came from (a pane can't move between windows).
function runner.open_run(run_id: string, cb: ((boolean, string?, boolean?) -> ())?, origin: Origin?)
	local run = S.runs[run_id] or ledger.get(run_id)
	local found = bins.get()
	local done: (boolean, string?, boolean?) -> () = cb or function(_ok: boolean, _err: string?, _elsewhere: boolean?) end
	-- a resumed session opens in the requesting window, so never elsewhere
	local function resumed(ok: boolean, err: string?)
		done(ok, err, nil)
	end
	if run == nil then
		return done(false, "That run no longer exists.", nil)
	end
	if found == nil then
		return done(false, "Agent Scheduler can't find tern or omp. Check Setup.", nil)
	end
	tern_state.snapshot_all(found.tern, function(st)
		local from = origin_window(origin, st)
		note_window(from)
		if st == nil then
			if S.runs[run_id] ~= nil or (run.block ~= nil and run.pane_closed_at == nil and run.reason_code ~= "closed_by_user") then
				-- its pane may well be open: resuming it too would run two omp on one session
				return done(false, "Couldn't reach Tern's session service. Try again.", nil)
			end
			return launcher.resume(run, found, from, resumed)
		end
		local blk = run_pane(run, st)
		if blk == nil then
			return launcher.resume(run, found, from, resumed)
		end
		show_pane(found.tern, blk, function(r)
			if r.status ~= 0 then
				return done(false, "Couldn't show the run: " .. tostring(r.stderr or ""):sub(1, 120), nil)
			end
			done(true, nil, from ~= nil and blk.window ~= nil and blk.window ~= from)
		end)
	end)
end

function runner.ack_failed(run_id: string)
	local run = ledger.get(run_id)
	if run ~= nil and run.acked ~= true then
		run.acked = true
		ledger.save(run)
		S.pub_dirty = true
	end
	notify.seen(run_id) -- its failure banner is taken back
end

-- cb(list) or cb(nil, why). Cache first, then omp.
function runner.roles(cwd: string, cb: ({ string }?, string?) -> ())
	local cached = roles.cached(cwd)
	if cached ~= nil then
		return cb(cached, nil)
	end
	local omp = bins.found().omp
	if omp == nil then
		return cb(nil, "omp_missing")
	end
	roles.list(omp, cwd, cb)
end

-- cb(list) or cb(nil, why): local branch names of the git repo in cwd.
function runner.branches(cwd: string, cb: ({ string }?, string?) -> ())
	proc(
		{ "git", "-C", cwd, "--no-optional-locks", "for-each-ref", "--format=%(refname:short)", "refs/heads" },
		{ timeout_ms = 5000 },
		function(r)
			local status = tonumber(r.status) or -1
			local stderr = tostring(r.stderr or "")
			if r.timed_out ~= true and (status == 128 or stderr:find("not a git repository", 1, true) ~= nil) then
				return cb(nil, "This folder isn't a git repository.")
			end
			if r.timed_out == true or r.raised == true or status ~= 0 then
				return cb(nil, "Couldn't list this folder's branches.")
			end
			local list: { string } = {}
			for line in tostring(r.stdout or ""):gmatch("[^\r\n]+") do
				table.insert(list, line)
			end
			table.sort(list)
			while #list > 200 do
				table.remove(list)
			end
			cb(list, nil)
		end
	)
end

-- Focuses a manager: origin.block when it is one (the window half asks for one it can see), else the newest.
function runner.focus_manager(origin: Origin?)
	prune_managers()
	local b = tern_bin()
	local block = S.managers[#S.managers]
	local window: string? = nil
	if origin ~= nil and origin.block ~= nil and table.find(S.managers, origin.block) ~= nil then
		block, window = origin.block, origin.window
	end
	note_window(origin_window(origin, nil))
	if b == nil or block == nil then
		return
	end
	proc(tern_state.with_window({ b, "focus", block }, window or block_window(block, nil)), { timeout_ms = 8000 }, function() end)
end

-- ---------- setup rows (UX §6.2) ----------

export type SetupRow = { id: string, label: string, ok: boolean?, text: string }

-- This copy's version, and the one that last used the data folder (the rows without `ok` only inform).
local meta = require("./meta")

local function version_at_least(v: string, min: string): boolean
	local n, m = meta.version_key(v), meta.version_key(min)
	return n ~= nil and m ~= nil and n >= m
end

-- Start at login (Tern Settings › Sessions) decides whether jobs run after a restart before Tern is opened. Read in
-- the background the first time the rows are drawn and cached; Check again reads it afresh. Advisory: setup_ok
-- never looks at it.
local function check_login(done: (() -> ())?)
	S.login_busy = true
	platform.login_state(function(on: boolean?)
		S.login_busy = false
		S.login = if on == true then "on" elseif on == false then "off" else "unknown"
		if done ~= nil then
			done()
		end
	end)
end

setup_rows = function(): { SetupRow }
	local f = bins.found()
	local rows: { SetupRow } = {}
	local tern_ok = f.tern ~= nil and version_at_least(f.tern_version or "", const.TESTED_TERN)
	table.insert(rows, {
		id = "tern",
		label = "Tern version",
		ok = tern_ok,
		text = tern_ok and (f.tern_version or "")
			or "Agent Scheduler is built and tested on Tern " .. const.TESTED_TERN .. ". Update Tern.",
	})
	-- jobs whose own settings need a newer omp than the one found (bins.lacks): they are blocked at every run
	local omp_text: string? = nil
	if f.omp ~= nil then
		local need: string?, what: string? = nil, nil
		local names: { string } = {}
		local found_bins: any = { omp_version = f.omp_version }
		for _, j in jobs.list() do
			local v, w = bins.lacks(found_bins, j)
			if v ~= nil then
				table.insert(names, tostring(j.name))
				if need == nil or v == bins.UNTRUSTED_OMP then -- the newest flag
					need, what = v, w
				end
			end
		end
		if need ~= nil then
			local have = (f.omp_version or ""):match("(%d+%.%d+%.%d+)") or "of an unknown version"
			omp_text = if #names == 1
				then string.format("omp %s can't run “%s”: it needs omp %s or later %s. Update omp.", have, names[1], need, tostring(what))
				else string.format(
					"omp %s can't run %d jobs: their spend cap or ignoring their folder's omp settings needs omp %s or later. Update omp.",
					have,
					#names,
					need
				)
		end
	end
	table.insert(rows, {
		id = "omp",
		label = "omp",
		ok = f.omp ~= nil and omp_text == nil,
		text = omp_text or (f.omp ~= nil and string.format("%s (%s)", f.omp_version or "", f.omp)) or "omp wasn't found. Scheduled runs can't start. Install omp, then check setup again.",
	})
	local roles_ok: boolean? = S.roles_probe
	table.insert(rows, {
		id = "roles",
		label = "Roles readable",
		ok = roles_ok,
		text = roles_ok == false and "Couldn't read your omp roles. Jobs still run, but role names aren't checked first. Run `omp config get modelRoles` in the job's folder."
			or "omp roles are readable.",
	})
	-- Fails only when the tick missed its turn while this machine was awake. Before the first tick after a load it is
	-- starting, not stalled. After a sleep the wall clock has jumped; tern.now() is monotonic and may not have, and the
	-- first tick after the wake (within PUMP_MS) refreshes the heartbeat either way.
	local mono = T().now()
	local hb_ok: boolean
	if S.last_hb == 0 then
		hb_ok = mono - S.loaded_mono < 30000
	else
		hb_ok = wall() - S.last_hb <= 120 or mono - S.last_hb_mono <= 120000
	end
	table.insert(rows, {
		id = "heartbeat",
		label = "Scheduler heartbeat",
		ok = hb_ok,
		text = if not hb_ok
			then "The scheduler hasn't ticked in over 2 minutes. If it doesn't resume on its own, run Agent Scheduler: Reload from the palette."
			elseif S.last_hb == 0 then "The scheduler is starting."
			else "The scheduler is running.",
	})
	local health = store.health()
	-- data saved by a newer Agent Scheduler is left as it is on purpose; the folder itself may be fine
	local data_ok = (health == "ok" or health == "newer") and S.data_probe ~= false
	table.insert(rows, {
		id = "data",
		label = "Data folder writable",
		ok = data_ok,
		text = data_ok and "Plugin data is writable." or "Can't write to Tern's plugin data folder.",
	})
	if health == "newer" then
		table.insert(rows, {
			id = "data_newer",
			label = "Data",
			ok = false,
			text = "Saved by a newer Agent Scheduler. Reinstall that version to run your jobs; nothing was changed.",
		})
	end
	-- Tern's daemon stays up while any client is attached; the plugin's own `tern events` child is one, for as long
	-- as the plugin is loaded.
	local following = daemon_events.up()
	table.insert(rows, {
		id = "keepalive",
		label = "Keep-alive",
		ok = if following then true else nil,
		text = if following
			then "Agent Scheduler keeps Tern's session service running while it's installed, so jobs run after you close every window."
			else "Agent Scheduler isn't following Tern's session service right now. It tries again on its own.",
	})
	if S.login == nil and not S.login_busy then
		check_login(nil)
	end
	local login = S.login
	table.insert(rows, {
		id = "login",
		label = "Runs after a restart",
		ok = if login == "on" then true elseif login == "off" then false else nil,
		text = if login == "on"
			then "Start at login is on in Tern, so jobs run after a restart without opening Tern."
			elseif login == "off" then "Jobs don't run after a restart until you open Tern. Turn on Settings › Sessions › Start at login in Tern to change that."
			elseif login == "unknown" then "Couldn't tell whether Tern starts at login. If Settings › Sessions › Start at login is off in Tern, jobs don't run after a restart until you open Tern."
			else "Checking whether Tern starts at login…",
	})
	local notify_ok, notify_text = platform.notify_status()
	table.insert(rows, {
		id = "notifications",
		label = "System notifications",
		ok = notify_ok,
		text = notify_text,
	})
	table.insert(rows, { id = "version", label = "Version", text = meta.describe() })
	local newer = meta.newer_data()
	if newer ~= nil then
		-- still format 1 data, so jobs keep running
		table.insert(rows, { id = "data_version", label = "Data version", text = "Data was last used by Agent Scheduler " .. newer .. "." })
	end
	return rows
end

function runner.health(): { health: string, hb: number, setup: { SetupRow } }
	local rows = setup_rows()
	S.health_seen = rows_sig(rows)
	return { health = store.health(), hb = S.last_hb, setup = rows }
end

-- Re-runs the asynchronous checks (binaries, roles, Start at login, data probe), then cb(rows).
function runner.check_setup(cb: ({ SetupRow }) -> ())
	local settings = jobs.settings()
	local probe = "probe.txt"
	local probe_left = 2 -- the probe's write, and bins and roles
	local function finish()
		probe_left -= 1
		if probe_left == 0 then
			check_login(function()
				cb(setup_rows())
			end)
		end
	end
	-- read back once on disk (the store answers from memory until then)
	store.write_text(probe, tostring(wall()), function(wrote)
		S.data_probe = wrote and store.read_text(probe, 64) ~= nil
		store.remove(probe)
		finish()
	end)
	bins.resolve(settings, function(b)
		if b == nil then
			return finish()
		end
		-- roles: any job folder, else home
		local cwd = home()
		local first = jobs.list()[1]
		if first ~= nil then
			cwd = tostring(first.cwd)
		end
		roles.list(b.omp, cwd, function(list)
			S.roles_probe = list ~= nil
			finish()
		end)
	end, true)
end

-- ---------- load ----------

-- >>> HostOps: what lib/ops.luau's ops (window messages and intent files) may do here.
handlers = {
	run_now = function(id: string, window: string?)
		return runner.run_now(id, { origin = { window = window } })
	end,
	stop = runner.stop,
	focus_run = function(id: string, window: string?): boolean
		local known = S.runs[id] ~= nil or ledger.get(id) ~= nil
		runner.focus_run(id, { window = window })
		return known
	end,
	open_run = function(id: string, window: string?, cb: ((boolean, string?, boolean?) -> ())?)
		runner.open_run(id, cb, { window = window })
	end,
	ack_failed = runner.ack_failed,
	notice_ack = function(id: string, outcome: string)
		notify.ack(id, outcome)
	end,
	roles_request = function(cwd: string, cb: (({ string }?, string?) -> ())?)
		roles.invalidate(cwd)
		runner.roles(cwd, function(list: { string }?, why: string?)
			S.pub_dirty = true
			if cb ~= nil then
				cb(list, why)
			end
		end)
	end,
	focus_manager = function(block: string?, window: string?)
		runner.focus_manager({ block = block, window = window })
	end,
	changed = runner.changed,
	check_conditions = runner.check_conditions,
}

-- The handlers the ops run with (host.luau's `message` hook, through ops.listen).
function runner.handlers(): intents.Handlers
	return handlers
end
-- <<< HostOps

local function restore_runs(now: number)
	local list = jobs.inflight()
	local kept: { string } = {}
	local settings = jobs.settings()
	for _, run in ipairs(ledger.load_inflight(list)) do
		local id = tostring(run.run_id)
		if const.INFLIGHT[tostring(run.state)] == true then
			S.runs[id] = run
			S.rt[id] = {}
			if run.block ~= nil then
				S.by_block[tostring(run.block)] = id
			end
			table.insert(kept, id)
		end
	end
	-- ids without a record (or a terminal one) leave the list
	for i = #list, 1, -1 do
		list[i] = nil
	end
	for _, id in ipairs(kept) do
		table.insert(list, id)
	end
	-- EN §5.4: a scheduled slot that never launched and is now beyond its catch-up window is missed, never launched
	for _, run in ipairs(sorted_runs()) do
		local job = jobs.get(tostring(run.job_id))
		if run.state == "scheduled" and job ~= nil and (run.trigger == "schedule" or run.trigger == "catchup") then
			local window = tonumber(job.catch_up_window_s) or tonumber(settings.catchup_window_s) or const.CATCHUP_DEFAULT_S
			local slot = tonumber(run.slot) or now
			-- same rule as policy.decide: always never expires, skip only tolerates ONTIME_S, within uses the window
			local mode = job.catch_up or "within"
			if mode == "skip" then
				window = const.ONTIME_S
			end
			if mode ~= "always" and now - slot > window then
				transition(run, "missed", "late", { count = 1, first = slot, last = slot, window_s = window, lateness_s = now - slot })
			end
		end
	end
end

local function load_gaps()
	local text = store.read_text("events.jsonl", 262144) or ""
	for line in text:gmatch("[^\n]+") do
		local ok, ev = pcall(function()
			return T().json.decode(line)
		end)
		if ok and type(ev) == "table" and (ev.ev == "gap" or ev.ev == "down") and type(ev.from) == "number" and type(ev.to) == "number" then
			table.insert(S.gaps, { from = ev.from, to = ev.to })
		end
	end
end

function runner.load()
	if S.loaded then
		return
	end
	S.loaded = true
	S.loaded_mono = T().now()
	local now = wall()
	local health = jobs.load(now)
	if health ~= "ok" then
		log_warn("runner: data health", health)
	end
	local settings = jobs.settings()
	restore_runs(now)
	pcall(keepawake.load, S.runs) -- Availability: end a leftover inhibitor, hold one for runs still in progress
	load_gaps()
	note_start_gap(now)
	S.last_wall, S.last_mono = now, T().now()
	S.last_slow = 0
	pcall(host_widget.register)
	-- Tern reopening a run's chat (after a restart, or in a fork): keep the run's omp settings, not its prompt.
	pcall(function()
		T().on("reopen", function(ev: any): string?
			local ok, cmd = pcall(reopen.command, ev)
			if ok then
				return cmd
			end
			log_warn("tern-agent-scheduler: reopen", tostring(cmd))
			return nil
		end)
	end)
	pcall(function()
		T().on("pane_exited", function(ev: any)
			table.insert(S.events, ev)
		end)
	end)
	-- A button on the widget's hover card.
	pcall(function()
		T().on("widget_action", function(ev: any): boolean
			local ok, err = pcall(host_widget.on_action, ev, handlers)
			if not ok then
				log_warn("tern-agent-scheduler: widget action", tostring(err))
			end
			return true
		end)
	end)
	pcall(function()
		local w = T().kv.get("last_window")
		if type(w) == "string" then
			S.last_window = w
		end
	end)
	-- Notifications a previous VM left waiting for a window: post them from here if none answers in time.
	pcall(function()
		notify.load()
		arm_notices()
	end)
	-- Checks a previous VM left running (Tern's in-place upgrade skips `unload`) end here; their exits are ignored.
	pcall(cond_eval.reap)
	-- >>> DaemonEvents: the `tern events` child (lib/daemon_events.luau). It runs for as long as the plugin is loaded,
	-- which also keeps Tern's session daemon running. A leftover from a VM that skipped `unload` ends here; the
	-- pump starts the child once the tern binary is known, and each start re-reads Tern's state.
	pcall(daemon_events.start, tern_bin, on_stream, function()
		S.refresh_due = true
	end)
	-- <<< DaemonEvents
	-- A `tern new` that outlived the previous VM (a reload mid-launch) reports here instead of its callback: look
	-- for its pane now rather than on the next slow tick.
	pcall(function()
		T().on("process_exit", function(ev: any)
			if type(ev) == "table" and cond_eval.orphan(ev.pid) then
				return
			end
			if type(ev) == "table" and tostring(ev.stdout or ""):find('"block"%s*:%s*%d') ~= nil then
				S.refresh_due = true
			end
		end)
	end)
	-- Before a reload replaces this VM (or the plugin is turned off): persist what the pump would have flushed.
	pcall(function()
		T().on("unload", function(_cx: any)
			pcall(cond_eval.stop_all)
			pcall(daemon_events.stop) -- DaemonEvents: the child outlives this VM otherwise
			pcall(keepawake.stop) -- Availability: the next VM holds a new one if runs are still in progress
			for _, run in pairs(S.runs) do
				pcall(ledger.save, run)
			end
			S.dirty_runs = {}
			pcall(jobs.save_state)
			pcall(publish, wall(), nil)
			-- Writes started here land, but this VM's `:next` callbacks never run: finish what is queued now, so
			-- nothing is lost and the next VM reads no file mid-write. Tern allows unload 2 s.
			pcall(store.drain, 1000, nil)
		end)
	end)
	-- Event triggers (lib/triggers.luau): events from the plugin's own run panes are dropped, and a matched event
	-- claims a run with trigger "event" that then goes the way of a scheduled one.
	triggers.configure({
		own_pane = function(pane: number): boolean
			local key = string.format("%.0f", pane)
			if S.by_block[key] ~= nil then
				return true
			end
			local untl = S.ended_blocks[key]
			return untl ~= nil and untl > wall()
		end,
		start = function(job: { [string]: any }, event: { [string]: any }, depth: number): string?
			local t = wall()
			local run = claim(job, ids.manual_run_id(job.id, t), "event", t, t, nil, {
				trigger_event = event,
				chain_depth = if depth > 0 then depth else nil,
			})
			return if run ~= nil then tostring(run.run_id) else nil
		end,
	})
	S.last_house = now
	housekeeping(now)
	bins.resolve(settings, function()
		refresh_state(function()
			S.ready = true
			S.pub_dirty = true
		end)
	end)
	pcall(function()
		T().timer(1000, pump)
	end)
end

return runner
