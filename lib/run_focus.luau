--!strict
-- lib/run_focus.luau : showing a run's pane (LA §10). Finds the pane that shows a run (its own, else one holding
-- its omp session), focuses or unparks it in its window, and otherwise resumes the session in a new tab of the
-- requesting window; never a second omp on a session a live pane holds.
local const = require("./const")
local ledger = require("./ledger")
local bins = require("./bins")
local store = require("./store")
local tern_state = require("./tern_state")
local launcher = require("./launcher")
local run_state = require("./run_state")
local run_track = require("./run_track")

type Run = run_state.Run
type Origin = run_state.Origin

local S = run_state.S
local wall = run_state.wall
local proc = run_state.proc
local tern_bin = run_state.tern_bin
local run_window = run_state.run_window
local origin_window = run_state.origin_window
local note_window = run_state.note_window
local close_block = run_state.close_block
local refresh_state = run_track.refresh_state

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

local function focus_run(run_id: string, origin: Origin?)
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

-- True when Open run should replace `blk` instead of showing it: the run's own pane still runs the omp the run launched
-- (its launch marker, awake) and that omp is past its `--max-time`, the run's limit plus MAXRUN_BACKSTOP_S from the
-- run's start: omp then records prompts but never answers them. Never for an omp that works or moved on to another
-- session, nor when the run's session isn't on disk to resume.
local function past_deadline(run: Run, blk: tern_state.Block): boolean
	local started = tonumber(run.started)
	local file = run.session_file
	if S.runs[tostring(run.run_id)] ~= nil or started == nil or blk.working == true or blk.hibernated == true then
		return false
	end
	-- Tern's reopen command and Open run's resume pass no --max-time (launcher.resume_args)
	if tern_state.marker(blk) ~= tostring(run.job_id) .. "/" .. tostring(run.run_id) then
		return false
	end
	if type(file) ~= "string" or file == "" or not store.exists(file) then
		return false
	end
	local shown = blk.omp_session_file
	if type(shown) == "string" and string.match(shown, "[^/]+$") ~= string.match(file, "[^/]+$") then
		return false
	end
	return wall() >= started + (tonumber(run.max_runtime_s) or const.MAXRUN_DEFAULT_S) + const.MAXRUN_BACKSTOP_S
end

-- LA §10: show the live pane, else resume the session in a new tab of the requesting window. Never a second omp on
-- a session a live pane holds. cb(ok, err, elsewhere) is optional; `elsewhere` is true when the pane was shown in
-- another window than the one the request came from (a pane can't move between windows). A pane whose omp is past
-- its --max-time (past_deadline) is closed and the session resumed instead.
local function open_run(run_id: string, cb: ((boolean, string?, boolean?) -> ())?, origin: Origin?)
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
		local found_blk = run_pane(run, st)
		if found_blk == nil then
			return launcher.resume(run, found, from, resumed)
		end
		local blk: tern_state.Block = found_blk
		local function show()
			show_pane(found.tern, blk, function(r)
				if r.status ~= 0 then
					return done(false, "Couldn't show the run: " .. tostring(r.stderr or ""):sub(1, 120), nil)
				end
				done(true, nil, from ~= nil and blk.window ~= nil and blk.window ~= from)
			end)
		end
		if not past_deadline(run, blk) then
			return show()
		end
		close_block(run, blk.id, function(closed)
			if closed then
				launcher.resume(run, found, from, resumed)
			else
				show() -- still open: resuming too would run two omp on one session
			end
		end)
	end)
end

return {
	focus_run = focus_run,
	open_run = open_run,
}
