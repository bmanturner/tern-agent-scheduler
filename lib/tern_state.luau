--!strict
-- lib/tern_state.luau : the one reader of `tern ls --json` / `tern inspect --json` (LA §2.0, R14). Sessions, blocks
-- (in tabs, parked, or detached), liveness. Ids are turned into strings BEFORE decoding. A block belongs to a run when
-- it was started as a shell `-c '<omp command>'` (Tern lists the argv as {"-c", cmd}, or {"-l", "-c", cmd} for a
-- login shell) whose command carries `@…/runs/<job>/<run>/prompt.md` (V29), or when the omp it runs reported a
-- session file in `…/runs/<job>/<run>/session/` (`tern inspect`'s panes). After a daemon restart a pane keeps its
-- block id: a hidden omp pane comes back asleep with its argv, a shown one comes back running Tern's reopen command
-- (no marker; its session file still names the run), and a pane with nothing to resume comes back a bare shell.
-- `command` keeps showing the old line, so it is never used for ownership.
-- Sessions belong to one window, and the host has no window of its own: without `--window KEY` every `tern`
-- command acts on the first window. snapshot_all reads every window, so a block knows the window it lives in.
local bins = require("./bins")

export type Block = {
	id: string,
	session: string?, -- nil for a detached pane
	tab: string?, -- nil for a parked or detached pane
	tab_shown: boolean,
	tab_zoomed: boolean?, -- its tab is zoomed: only the tab's focused block shows
	session_shown: boolean,
	parked: boolean?, -- among its session's parked panes: in no tab, its program still running
	detached: boolean?, -- the daemon runs it, but no tab holds it and no session parks it
	elsewhere: boolean?, -- known only from `tern inspect`'s panes: a session of a window that wasn't read holds it
	cwd: string?,
	command: string?,
	args: { string }?,
	live: boolean?,
	exited: number?,
	focused: boolean?, -- its tab's focused block, shown or not: tern_state.user_focus says if someone sees it
	hibernated: boolean?, -- asleep: its program stopped until something wakes the pane
	keep_open: boolean?,
	title: string?,
	omp_session_file: string?, -- `tern inspect` only: the session file the omp it runs reported
	working: boolean?, -- `tern inspect` only: its program says it is mid-work or waiting on its user
	quiet_ms: number?, -- `tern inspect` only: since its program last wrote output
	run_key: string?, -- "<job>/<run>" it belongs to: by its launch marker, else by its omp session file
	window: string?, -- the window key whose sessions hold it; nil when only the first window was read
	[string]: any,
}
export type State = {
	sessions: { any },
	session_ids: { [string]: string }, -- session name -> id (string)
	blocks: { [string]: Block },
	by_run: { [string]: Block }, -- "<job>/<run>" -> its pane: the one carrying the launch marker, else the lowest id
	windows: { string }, -- keys of the attached windows (`tern inspect` only; empty from `tern ls`)
	panes: { [string]: any }?, -- pane id -> what `tern inspect` reports about it (nil from `tern ls`)
	clients: { any }?, -- `tern inspect`'s clients ({conn, kind, window, …}); nil from `tern ls`
	all_windows: boolean?, -- every attached window's sessions were read (snapshot_all), so focus is known
}

local tern_state = {}

-- The marker is only in a launch argv: `@<run dir>/prompt.md` is the attached prompt. A resumed
-- conversation (`--session-dir <run dir>/session --resume …`) mentions the run dir but never prompt.md.
local MARKER = "@.-/runs/(j_[%w]+)/(r_[%w_]+)/prompt%.md"

-- Run key ("<job>/<run>") a block belongs to, or nil.
function tern_state.marker(b: any): string?
	local args = b.args
	if type(args) ~= "table" then
		return nil
	end
	local at = if args[1] == "-c" then 2 elseif args[2] == "-c" then 3 else nil
	local cmd = if at ~= nil then args[at] else nil
	if type(cmd) ~= "string" then
		return nil
	end
	local job, run = cmd:match(MARKER)
	if job == nil then
		return nil
	end
	return job .. "/" .. run
end

-- omp writes a run's session in the run's `--session-dir`: `<data>/runs/<job>/<run>/session/<file>.jsonl`.
local SESSION = "/runs/(j_[%w]+)/(r_[%w_]+)/session/[^/]+%.jsonl$"

-- Run key ("<job>/<run>") whose session file the omp in `b` reported (`tern inspect`), or nil. It survives a daemon
-- restart, unlike the marker on a pane Tern relaunched; omp reports it only once its session is under way, so the
-- marker stays the early proof.
function tern_state.session_key(b: Block): string?
	local file = b.omp_session_file
	if type(file) ~= "string" then
		return nil
	end
	local job, run = file:match(SESSION)
	if job == nil then
		return nil
	end
	return job .. "/" .. run
end

-- True when someone sees `b` with focus: its tab's focused block, in the shown tab of the shown session, in an
-- attached window. Tern reports `focused` for every tab, and keeps the shown flags the last window left, so with no
-- window attached no pane counts (from `tern ls` alone attachment is unknown: none counts either).
function tern_state.user_focus(st: State, b: Block): boolean
	return b.focused == true and b.tab_shown and b.session_shown and b.window ~= nil and table.find(st.windows, b.window) ~= nil
end

-- True when `b` is on screen: a pane of the shown tab of the shown session, in an attached window, with or without
-- the focus (a split shows every pane of its tab). In a zoomed tab only the focused pane shows. As for user_focus,
-- with no window attached no pane counts.
function tern_state.visible(st: State, b: Block): boolean
	return b.tab_shown
		and b.session_shown
		and (b.tab_zoomed ~= true or b.focused == true)
		and b.window ~= nil
		and table.find(st.windows, b.window) ~= nil
end

-- `tern inspect`'s facts about a pane, onto its block.
local function annotate(b: Block, p: any)
	if type(p) ~= "table" then
		return
	end
	if type(p.omp_session_file) == "string" and p.omp_session_file ~= "" then
		b.omp_session_file = p.omp_session_file
	end
	if p.hibernated == true then
		b.hibernated = true
	end
	if type(p.working) == "boolean" then
		b.working = p.working
	end
	if type(p.quiet_ms) == "number" then
		b.quiet_ms = p.quiet_ms
	end
end

-- Labels every block with the run it belongs to (run_key) and rebuilds by_run: a pane carrying the launch marker
-- wins over one that only holds a session file of the run (a copy someone reopened), then the lowest id.
local function index(st: State)
	st.by_run = {}
	local marked: { [string]: boolean } = {}
	local panes = st.panes
	for id, b in pairs(st.blocks) do
		annotate(b, if panes ~= nil then panes[id] else nil)
		local key = tern_state.marker(b)
		local by_marker = key ~= nil
		key = key or tern_state.session_key(b)
		b.run_key = key
		if key ~= nil then
			local cur = st.by_run[key]
			if
				cur == nil
				or (by_marker and not marked[key])
				or (by_marker == marked[key] and (tonumber(id) or 0) < (tonumber(cur.id) or 0))
			then
				st.by_run[key] = b
				marked[key] = by_marker
			end
		end
	end
end

-- `argv` with `--window KEY` added (before a `--` command separator, else at the end); unchanged for nil.
function tern_state.with_window(argv: { string }, window: string?): { string }
	if window == nil then
		return argv
	end
	local out: { string } = {}
	local placed = false
	for _, a in ipairs(argv) do
		if a == "--" and not placed then
			table.insert(out, "--window")
			table.insert(out, window)
			placed = true
		end
		table.insert(out, a)
	end
	if not placed then
		table.insert(out, "--window")
		table.insert(out, window)
	end
	return out
end

-- True when a `tern` result says the window key it was given is gone (the window closed, or Tern restarted).
function tern_state.window_gone(r: any): boolean
	local text = tostring(r and r.stderr or "") .. tostring(r and r.stdout or "")
	return text:find("no window has key", 1, true) ~= nil
end

-- What parse reads of `tern ls --json` / `tern inspect --json`, ids already strings. Its blocks become Blocks once
-- parse adds what Tern doesn't print (tab_shown, session_shown, …).
type JsonTab = { id: string?, shown: boolean?, zoomed: boolean?, blocks: { Block }? }
type JsonSession = { id: string?, name: string?, shown: boolean?, tabs: { JsonTab }?, parked: { Block }? }
type JsonState = {
	sessions: { JsonSession },
	clients: { any }?, -- {kind, window, …}; checked one by one
	panes: { any }?, -- {pane, args, exited, omp_session_file, …}; checked one by one
	detached: { Block }?,
}

-- Parses `tern ls --json` or `tern inspect --json` stdout into a State; nil when it is not decodable.
-- Every block is labelled with `window`.
function tern_state.parse(stdout: string, window: string?): State?
	local s = stdout:gsub('("id"%s*:%s*)(%d+)', '%1"%2"'):gsub('("pane"%s*:%s*)(%d+)', '%1"%2"')
	local ok, decoded = pcall(function()
		return (tern :: any).json.decode(s)
	end)
	if not ok or type(decoded) ~= "table" or type(decoded.sessions) ~= "table" then
		return nil
	end
	local j = decoded :: JsonState
	local st: State = { sessions = j.sessions, session_ids = {}, blocks = {}, by_run = {}, windows = {} }
	if type(j.clients) == "table" then
		st.clients = j.clients
		local seen: { [string]: boolean } = {}
		for _, c in ipairs(j.clients) do
			if type(c) == "table" and c.kind == "window" and type(c.window) == "string" and not seen[c.window] then
				seen[c.window] = true
				table.insert(st.windows, c.window)
			end
		end
	end
	if type(j.panes) == "table" then
		local panes: { [string]: any } = {}
		for _, p in ipairs(j.panes) do
			if type(p) == "table" and p.pane ~= nil then
				panes[tostring(p.pane)] = p
			end
		end
		st.panes = panes
	end
	for _, se in ipairs(j.sessions) do
		if type(se.name) == "string" and st.session_ids[se.name] == nil then
			st.session_ids[se.name] = tostring(se.id)
		end
		for _, tab in ipairs(se.tabs or {}) do
			for _, b in ipairs(tab.blocks or {}) do
				b.session, b.tab, b.tab_shown, b.session_shown = se.name, tostring(tab.id), tab.shown == true, se.shown == true
				b.tab_zoomed = tab.zoomed == true
				b.window = window
				st.blocks[b.id] = b
			end
		end
		-- parked panes left every tab; their programs keep running
		for _, b in ipairs(se.parked or {}) do
			b.session, b.tab_shown, b.session_shown, b.parked = se.name, false, se.shown == true, true
			b.window = window
			st.blocks[b.id] = b
		end
	end
	-- panes the daemon runs that no tab holds and no session parks
	if type(j.detached) == "table" then
		for _, b in ipairs(j.detached) do
			if type(b) == "table" and b.id ~= nil then
				b.tab_shown, b.session_shown, b.detached = false, false, true
				b.window = window
				st.blocks[b.id] = b
			end
		end
	end
	-- panes `tern inspect` lists that no session above holds: another window's (inspect lists only the first
	-- window's sessions) or a window that isn't attached. Their argv and session file still say whose they are.
	if st.panes ~= nil then
		for id, p in pairs(st.panes) do
			if st.blocks[id] == nil then
				local args = if type(p.args) == "table" then p.args else nil
				st.blocks[id] = {
					id = id,
					args = args,
					exited = if type(p.exited) == "number" then p.exited else nil,
					tab_shown = false,
					session_shown = false,
					elsewhere = true,
				}
			end
		end
	end
	index(st)
	return st
end

-- Runs `tern <args> --json` and parses it. cb(State) on success; cb(nil, result) when it failed or printed
-- something undecodable.
local function read(tern_bin: string, args: { string }, window: string?, cb: (State?, any) -> ())
	local argv = { tern_bin }
	for _, a in ipairs(args) do
		table.insert(argv, a)
	end
	local ok, err = pcall(function()
		(tern :: any).process.run(tern_state.with_window(argv, window), { timeout_ms = 8000 }, function(r: any)
			if r.status ~= 0 then
				return cb(nil, r)
			end
			local st = tern_state.parse(r.stdout, window)
			if st == nil then
				return cb(nil, r)
			end
			cb(st)
		end)
	end)
	if not ok then
		bins.invalidate() -- the tern binary is gone or moved: re-resolve on the next use
		cb(nil, { status = -1, stdout = "", stderr = tostring(err), timed_out = false })
	end
end

-- One window's sessions: `window`'s, or the first window's for nil. Blocks are labelled with `window`.
function tern_state.snapshot(tern_bin: string, cb: (State?, any) -> (), window: string?)
	read(tern_bin, { "ls", "--json" }, window, cb)
end

-- Every window's sessions, each block labelled with its window's key. Sessions/session_ids are the first
-- window's. cb(nil, result) when any window couldn't be read: a partial picture would make the panes of the
-- unread window look closed. `lean` reads `tern inspect` alone: every pane is there (other windows' as
-- `elsewhere` blocks, with no window or focus), enough for liveness; `all_windows` says whether focus is known.
function tern_state.snapshot_all(tern_bin: string, cb: (State?, any) -> (), lean: boolean?)
	read(tern_bin, { "inspect", "--json" }, nil, function(first, r)
		if first == nil then
			return cb(nil, r)
		end
		local keys = first.windows
		if #keys == 1 then
			-- the first window is the only one
			for _, b in pairs(first.blocks) do
				if not b.elsewhere then
					b.window = keys[1]
				end
			end
			first.all_windows = true
			return cb(first)
		elseif #keys == 0 or lean then
			first.all_windows = #keys == 0
			return cb(first)
		end
		local pending = #keys
		local failed: any = nil
		local parts: { State } = {}
		for _, key in ipairs(keys) do
			tern_state.snapshot(tern_bin, function(st, r2)
				if st == nil then
					failed = failed or r2 or { status = -1, stdout = "", stderr = "", timed_out = false }
				else
					table.insert(parts, st)
				end
				pending -= 1
				if pending > 0 then
					return
				end
				if failed ~= nil then
					return cb(nil, failed)
				end
				for _, part in ipairs(parts) do
					for id, b in pairs(part.blocks) do
						first.blocks[id] = b
					end
				end
				index(first) -- the other windows' blocks get what `tern inspect` reports about their panes
				first.all_windows = true
				cb(first)
			end, key)
		end
	end)
end

return tern_state
