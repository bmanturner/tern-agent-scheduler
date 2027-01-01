--!strict
-- lib/daemon_events.luau : host half. One `tern events` child for as long as the plugin is loaded: the session
-- daemon's own news about every pane's agent state (`status_changed`), panes closed, exited, put to sleep and woken,
-- and clients coming and going. It needs no window, and while it runs the daemon never stops for being idle, so
-- runs carry on after every window is closed (README "Good to know"). A new subscriber first hears how every
-- running pane stands, so each (re)start resyncs the runs' states.
--
-- The child outlives a reload of this VM, so `stop` (from the runner's unload hook) kills it. Tern's in-place
-- upgrade skips `unload`: the child's pid is kept in `tmp/events.pid`, and `start` ends a leftover one (after
-- checking it is still a `tern events`, since a pid can be reused once that process is gone).
--
-- Ids arrive as JSON numbers; they are turned into strings before decoding, as tern_state does, so a handler sees
-- `pane`, `by` and `conn` as decimal strings.
--
-- It is also where event jobs hear about panes (lib/triggers.luau): each agent state change, with the pane's folder
-- and title (from the stream's `cwd_changed`/`title_changed`, the host's `cwd` event, or `tern.pane.list`), and each
-- shell command that finished (host.luau hands it the host's `command_started`/`command_finished`; a finish carries
-- no folder, so it is paired with the pane's last start). One id space throughout: the session daemon's pane ids are
-- the ids `tern new`/`tern ls`/`tern inspect` print, the stream's `pane` and the host events' `pane` (verified on
-- 1.0.8: all four gave 4294967299 for one pane). Triggers get `pane` as a number and `at` in os.time() seconds.
local store = require("./store")

-- triggers is loaded on first use, not here: it starts runs through the runner, which requires this module.
local load_module: (string) -> any = require :: any

local daemon_events = {}

local FILTER =
	"status_changed,pane_exited,pane_closed,pane_hibernated,pane_woke,client_connected,client_left,cwd_changed,title_changed"
local PID_FILE = "tmp/events.pid"
-- Wait before each respawn, growing while the child keeps ending soon after it started.
local BACKOFF_MS = { 1000, 2000, 5000, 15000, 30000, 60000 }
local STABLE_MS = 60000 -- a child that ran this long starts the backoff over
local KINDS_MAX = 256 -- connection kinds remembered (for `pane_closed.by`), live ones always kept
local PANES_MAX = 512 -- panes whose folder, title and agent state are remembered
local STARTS_MAX = 256 -- commands started and not finished yet
-- A new child first replays every running pane's state: a pane first heard this soon after the spawn is that
-- replay (where it already stood), not a change.
local REPLAY_MS = 2000

export type Event = { [string]: any }

local child: any = nil
local running = false -- a child is spawned and has not exited
local stopped = false
local generation = 0 -- bumped at each spawn: states heard from an older child are stale
local failures = 0
local spawned_at = 0
local retry_at: number? = 0 -- tern.now() when to (re)spawn; nil while a child runs
local tern_bin: () -> string? = function()
	return nil
end
local handle: (Event) -> () = function(_ev: Event) end
local on_start: () -> () = function() end

-- conn -> client kind ("window", "cli", "remote"), and the connections still attached
local kinds: { [string]: string } = {}
local attached: { [string]: boolean } = {}
local kinds_n = 0
local clients_known = false

-- pane id -> its folder and title as last reported, and the agent state last heard from the stream
type PaneFacts = { cwd: string?, title: string?, state: string? }
local facts: { [string]: PaneFacts } = {}
local facts_n = 0
-- pane id -> the command line running in it, until its command_finished; `seq` orders the starts
type Started = { line: string, cwd: string?, seq: number }
local started: { [string]: Started } = {}
local started_n = 0
local start_seq = 0

local function T(): any
	return tern
end

local function log_warn(...: any)
	local args = table.pack(...)
	pcall(function()
		T().log.warn(table.unpack(args, 1, args.n))
	end)
end

local function id_text(v: unknown): string?
	if type(v) == "number" then
		return string.format("%.0f", v)
	elseif type(v) == "string" and v:match("^%d+$") then
		return v
	end
	return nil
end

local function remember(conn: string, kind: string)
	if kinds[conn] == nil then
		kinds_n += 1
	end
	kinds[conn] = kind
	if kinds_n > KINDS_MAX then
		for c in pairs(kinds) do
			if not attached[c] then
				kinds[c] = nil
				kinds_n -= 1
			end
		end
	end
end

local function facts_of(pane: string): PaneFacts
	local known = facts[pane]
	if known ~= nil then
		return known
	end
	if facts_n >= PANES_MAX then
		facts, facts_n = {}, 0 -- refilled as panes report, or from tern.pane.list
	end
	local f: PaneFacts = { cwd = nil, title = nil, state = nil }
	facts[pane] = f
	facts_n += 1
	return f
end

local function forget(pane: string)
	if facts[pane] ~= nil then
		facts[pane] = nil
		facts_n -= 1
	end
	if started[pane] ~= nil then
		started[pane] = nil
		started_n -= 1
	end
end

-- The pane's folder and title. A pane with no folder heard yet is looked up in the host's pane list (in memory).
local function where(pane: string): PaneFacts
	local f = facts_of(pane)
	if f.cwd ~= nil then
		return f
	end
	local ok, list = pcall(function()
		return T().pane.list()
	end)
	if ok and type(list) == "table" then
		for _, info in list do
			if type(info) == "table" and id_text(info.pane) == pane then
				if type(info.cwd) == "string" and info.cwd ~= "" then
					f.cwd = info.cwd
				end
				if f.title == nil and type(info.title) == "string" and info.title ~= "" then
					f.title = info.title
				end
				break
			end
		end
	end
	return f
end

-- Hands one event to lib/triggers.luau, which only queues it.
local function emit(ev: { [string]: any })
	local ok, err = pcall(function()
		load_module("./triggers").event(ev)
	end)
	if not ok then
		log_warn("daemon_events: trigger", ev.kind, tostring(err))
	end
end

-- A `status_changed` in the triggers' words: working, waiting (needs you), done, error or idle.
local function agent_state(ev: Event): string?
	local s = ev.state
	if s == "working" then
		return "working"
	elseif s == "waiting_input" then
		return "waiting"
	elseif s == "idle" then
		return if ev.outcome == "done" then "done" elseif ev.outcome == "error" then "error" else "idle"
	end
	return nil
end

-- Tells triggers when a pane's agent state changed. The replay a new child starts with repeats states already
-- known (nothing changed), or is the first word of a pane (where it stood before: not news).
local function agent_changed(ev: Event, pane: string)
	local state = agent_state(ev)
	if state == nil then
		return
	end
	local f = facts_of(pane)
	local prev = f.state
	f.state = state
	if prev == state or (prev == nil and T().now() - spawned_at < REPLAY_MS) then
		return
	end
	where(pane)
	emit({ kind = "agent_state", pane = tonumber(pane), state = state, cwd = f.cwd, title = f.title, at = os.time() })
end

local function on_line(line: string)
	if line == "" then
		return
	end
	local text = line:gsub('("pane"%s*:%s*)(%d+)', '%1"%2"'):gsub('("by"%s*:%s*)(%d+)', '%1"%2"'):gsub('("conn"%s*:%s*)(%d+)', '%1"%2"')
	local ok, ev = pcall(function()
		return T().json.decode(text)
	end)
	if not ok or type(ev) ~= "table" or type(ev.event) ~= "string" then
		return
	end
	local kind = ev.event
	if kind == "cwd_changed" or kind == "title_changed" then
		local pane = id_text(ev.pane)
		if pane == nil then
			return
		end
		if kind == "cwd_changed" and type(ev.cwd) == "string" and ev.cwd ~= "" then
			facts_of(pane).cwd = ev.cwd
		elseif kind == "title_changed" and type(ev.title) == "string" then
			facts_of(pane).title = if ev.title ~= "" then ev.title else nil
		end
		return
	end
	if kind == "client_connected" or kind == "client_left" then
		local conn = id_text(ev.conn)
		if conn == nil then
			return
		end
		if kind == "client_connected" then
			remember(conn, tostring(ev.kind))
			attached[conn] = true
		else
			attached[conn] = nil
		end
		return
	end
	if kind == "pane_closed" then
		local by = id_text(ev.by)
		ev.by_kind = if by ~= nil then kinds[by] else nil
	end
	local hok, err = pcall(handle, ev)
	if not hok then
		log_warn("daemon_events: handler", kind, tostring(err))
	end
	local pane = id_text(ev.pane)
	if pane == nil then
		return
	end
	if kind == "status_changed" then
		agent_changed(ev, pane)
	elseif kind == "pane_closed" or kind == "pane_exited" then
		forget(pane)
	end
end

local function spawn()
	local b = tern_bin()
	if b == nil then
		return
	end
	generation += 1
	local me: any = nil
	local ok, err = pcall(function()
		me = T().process.spawn({ b, "events", "--filter", FILTER }, {
			split = "lines",
			stdout = function(line: string)
				if child == me then
					on_line(line)
				end
			end,
			exit = function(r: any)
				if child ~= me then
					return
				end
				child, running = nil, false
				clients_known = false
				pcall(store.remove, PID_FILE, nil)
				if stopped then
					return
				end
				local lived = T().now() - spawned_at
				failures = if lived >= STABLE_MS then 1 else failures + 1
				local wait = BACKOFF_MS[math.min(failures, #BACKOFF_MS)]
				retry_at = T().now() + wait
				local why = tostring(r and r.stderr or ""):match("([^\n]+)\n*$") or ""
				-- First few ends, then every tenth: a missing daemon shouldn't flood the log.
				if failures <= 3 or failures % 10 == 0 then
					log_warn("daemon_events: tern events ended", tostring(r and r.status), why, "retrying in", math.floor(wait / 1000), "s")
				end
			end,
		})
	end)
	if not ok or me == nil then
		failures += 1
		retry_at = T().now() + BACKOFF_MS[math.min(failures, #BACKOFF_MS)]
		log_warn("daemon_events: couldn't start tern events", tostring(err))
		return
	end
	child, running, retry_at = me, true, nil
	spawned_at = T().now()
	attached = {}
	clients_known = false
	if type(me.pid) == "number" then
		store.write_text(PID_FILE, string.format("%.0f", me.pid))
	end
	pcall(on_start)
end

-- Ends a `tern events` child an earlier VM left running (an in-place upgrade skips `unload`). Only a process that
-- still runs `tern events` is killed: its pid may belong to something else by now.
local function kill_leftover()
	local text = store.read_text(PID_FILE, 64)
	store.remove(PID_FILE)
	local pid = if text ~= nil then text:match("^%s*(%d+)%s*$") else nil
	if pid == nil then
		return
	end
	pcall(function()
		T().process.run({ "/bin/ps", "-p", pid, "-o", "command=" }, { timeout_ms = 3000 }, function(r: any)
			local cmd = tostring(r.stdout or "")
			if r.status == 0 and cmd:find(" events", 1, true) ~= nil and cmd:find("--filter", 1, true) ~= nil then
				log_warn("daemon_events: ending a tern events left by an earlier version", pid)
				pcall(function()
					T().process.run({ "/bin/kill", pid }, { timeout_ms = 3000 }, function(_r: any) end)
				end)
			end
		end)
	end)
end

-- Load: end a leftover child now; the stream itself starts on the first `tick` that finds the tern binary.
-- `bin` gives the resolved tern binary (nil while unknown), `on_event` gets every pane event and `started` runs
-- each time a new child starts (time to re-read Tern's state).
function daemon_events.start(bin: () -> string?, on_event: (Event) -> (), started: () -> ())
	tern_bin, handle, on_start = bin, on_event, started
	stopped = false
	kill_leftover()
end

-- From the pump: (re)spawns the child when none runs and its backoff has passed.
function daemon_events.tick()
	if stopped or running or retry_at == nil or T().now() < retry_at then
		return
	end
	spawn()
end

-- Unload: ends the child and forgets its pid.
function daemon_events.stop()
	stopped = true
	local c = child
	child, running = nil, false
	if c ~= nil then
		pcall(function()
			c:kill("terminate")
		end)
	end
	pcall(store.remove, PID_FILE, nil)
end

-- Host `command_started` (host.luau): kept per pane until its command_finished, which has no folder of its own.
function daemon_events.command_started(ev: any)
	local pane = if type(ev) == "table" then id_text(ev.pane) else nil
	if pane == nil or type(ev.line) ~= "string" then
		return
	end
	local cwd = if type(ev.cwd) == "string" and ev.cwd ~= "" then ev.cwd else nil
	if started[pane] == nil then
		if started_n >= STARTS_MAX then
			-- the oldest start is a command that never reported its end (its shell went away mid-command)
			local oldest: string? = nil
			for p, s in pairs(started) do
				if oldest == nil or s.seq < started[oldest].seq then
					oldest = p
				end
			end
			if oldest ~= nil then
				started[oldest] = nil
				started_n -= 1
			end
		end
		started_n += 1
	end
	start_seq += 1
	started[pane] = { line = ev.line, cwd = cwd, seq = start_seq }
	if cwd ~= nil then
		facts_of(pane).cwd = cwd
	end
end

-- Host `command_finished` (host.luau): a trigger event with the folder its start reported. A finish with no start
-- heard (the plugin loaded mid-command) is dropped: there is no folder to match.
function daemon_events.command_finished(ev: any)
	local pane = if type(ev) == "table" then id_text(ev.pane) else nil
	local s = if pane ~= nil then started[pane] else nil
	if pane == nil or s == nil then
		return
	end
	started[pane] = nil
	started_n -= 1
	emit({
		kind = "command",
		pane = tonumber(pane),
		line = if type(ev.line) == "string" then ev.line else s.line,
		status = tonumber(ev.status) or 0,
		took_ms = tonumber(ev.took_ms) or 0,
		cwd = s.cwd,
		at = os.time(),
	})
end

-- Host `cwd` (host.luau): the pane's new folder, for agent events while the stream was down or before it says so.
function daemon_events.pane_cwd(ev: any)
	local pane = if type(ev) == "table" then id_text(ev.pane) else nil
	if pane ~= nil and type(ev.path) == "string" and ev.path ~= "" then
		facts_of(pane).cwd = ev.path
	end
end

-- True while the child runs: pane news reaches the host as it happens.
function daemon_events.up(): boolean
	return running
end

-- The current child's number; a state heard under another one is stale.
function daemon_events.gen(): number
	return generation
end

-- What the stream last said of `pane`'s agent: "working", "waiting" (needs its user), "done", "error" or "idle". nil when
-- nothing was heard of it, or the stream isn't running.
function daemon_events.agent_state(pane: string): string?
	if not running then
		return nil
	end
	local f = facts[pane]
	return if f ~= nil then f.state else nil
end

-- True once the running child has been up REPLAY_MS: every pane's current state has been replayed (agent_changed).
function daemon_events.replayed(): boolean
	return running and T().now() - spawned_at >= REPLAY_MS
end

-- The clients `tern inspect` listed (`{conn, kind}`): the attached set as of that read, kept current by the stream.
function daemon_events.note_clients(list: { any }?)
	if not running or type(list) ~= "table" then
		return
	end
	attached = {}
	for _, c in ipairs(list) do
		local conn = if type(c) == "table" then id_text(c.conn) else nil
		if conn ~= nil and type(c.kind) == "string" then
			remember(conn, c.kind)
			attached[conn] = true
		end
	end
	clients_known = true
end

-- How many desktop windows are attached to this host's daemon (clients of kind "window"); nil while unknown (no
-- stream, or no `tern inspect` read since it started).
function daemon_events.windows_attached(): number?
	if not running or not clients_known then
		return nil
	end
	local n = 0
	for conn in pairs(attached) do
		if kinds[conn] == "window" then
			n += 1
		end
	end
	return n
end

return daemon_events
