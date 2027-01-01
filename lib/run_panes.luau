--!strict
-- lib/run_panes.luau : whether a finished run's pane is in use, for the finished-pane cap (run_track) and the after-run
-- close (run_outcome). In use: on screen (tern_state.visible), its omp works or waits on its user (Tern's `working`, or
-- the event stream's last word on the pane), omp's session shows a question or an approval asked after the run ended,
-- or the user wrote in it after the run ended and within PANE_QUIET_S. What omp writes itself (titles, recaps, user
-- messages it attributes to itself) doesn't count.
local const = require("./const")
local store = require("./store")
local tern_state = require("./tern_state")
local session_tail = require("./session_tail")
local daemon_events = require("./daemon_events")
local run_state = require("./run_state")

type Run = run_state.Run

local wall = run_state.wall

local run_panes = {}

-- True when the omp in a pane that carries a run's launch marker went on to a conversation outside that run's session
-- folder (it reports a session file of another run, or of none): the pane is the user's now.
function run_panes.moved_on(blk: tern_state.Block): boolean
	local marker = tern_state.marker(blk)
	return marker ~= nil and type(blk.omp_session_file) == "string" and tern_state.session_key(blk) ~= marker
end

-- cb(true) when closing `blk`, the pane of finished run `run`, would take something from the user. A session that
-- can't be read counts as in use when the run had one.
function run_panes.in_use(st: tern_state.State, blk: tern_state.Block, run: Run, cb: (boolean) -> ())
	if tern_state.visible(st, blk) or blk.working == true or daemon_events.agent_state(blk.id) == "waiting" then
		return cb(true)
	end
	if type(run.run_dir) ~= "string" then
		return cb(true) -- no run folder to read (a record that failed validation): can't tell
	end
	local known: string? = if type(blk.omp_session_file) == "string"
		then blk.omp_session_file
		elseif type(run.session_file) == "string" then run.session_file
		else nil
	session_tail.read(session_tail.reader(store.path(run.run_dir), nil), known, function(facts)
		if facts == nil then
			return cb(run.session_file ~= nil)
		end
		local ended = tonumber(run.ended) or 0
		local w = facts.wait
		local user_at = facts.user_at
		cb(
			(w ~= nil and w.since ~= nil and w.since > ended)
				or (user_at ~= nil and user_at >= ended and user_at > wall() - const.PANE_QUIET_S)
		)
	end)
end

return run_panes
