--!strict
-- lib/run_track.luau : tracking runs in flight (EN §5.4, §6.9, §7.3; LA §8.2). Reads Tern's state (`tern
-- inspect`, and each window's `tern ls` when the pane cap needs it) for liveness and reconciles it with the runs:
-- adopting orphan panes, exits, panes lost to a daemon restart, asleep or relaunched panes. Takes the daemon's event
-- stream (pane states, closes, exits), then advances runs each pump: time limits, needs-you and its reminder, the
-- idle finish, no response, and the session-tail rule for runs the stream says nothing current about.
local const = require("./const")
local jobs = require("./jobs")
local ledger = require("./ledger")
local tern_state = require("./tern_state")
local daemon_events = require("./daemon_events")
local run_state = require("./run_state")
local run_outcome = require("./run_outcome")
local run_finish = require("./run_finish")
local run_live = require("./run_live")

type Run = run_state.Run
type RT = run_state.RT

local S = run_state.S
local wall = run_state.wall
local log_error = run_state.log_error
local sorted_runs = run_state.sorted_runs
local mark = run_state.mark
local rt_of = run_state.rt_of
local awake_s = run_state.awake_s
local proc = run_state.proc
local tern_bin = run_state.tern_bin
local run_window = run_state.run_window
local close_block = run_state.close_block
local remove_inflight = run_state.remove_inflight
local alert = run_outcome.alert
local transition = run_outcome.transition
local read_facts = run_finish.read_facts
local apply_facts = run_finish.apply_facts
local capped = run_finish.capped
local finish_with = run_finish.finish_with
local begin_finish = run_finish.begin_finish
local force_deadline = run_finish.force_deadline
local handle_exit = run_finish.handle_exit
local check_live = run_live.check_live
local apply_live_facts = run_live.apply_live_facts
local refresh_live_one = run_live.refresh_live_one

-- ---------- the pane cap ----------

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
		if facts ~= nil and (facts.replied == true or (facts.completed_turn and facts.failed_reason == nil)) then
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
		S.ls_failed = st == nil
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
		if (prev ~= nil and prev.state ~= state) or (prev == nil and state == "waiting_input") then
			-- a state change, or a first report that it waits (after a reload): read what it waits for now
			refresh_live_one(run, now)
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
-- its state): the session tail shows a completed assistant turn that has not grown for TAIL_QUIET_S, or
-- TAIL_UNSETTLED_S when omp may still go on by itself (a failed or cut-off reply, a message injected after it)
-- (EN §7.3 T2). A reply from the user to that answer ends the run at once, with that answer. The same read
-- refreshes the run's live facts, so refresh_live skips its own read this round.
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
					if facts ~= nil and facts.replied == true then
						finish_with(run, facts, true) -- the user replied to its answer: the run ended there
					elseif facts ~= nil and (facts.completed_turn or capped(run, facts)) then
						-- growth is a new reply or an injected message: side requests after the turn (a title, a
						-- prediction) add cost, not turns
						local sig = string.format(
							"%d|%d|%s|%d",
							facts.requests,
							facts.injected,
							tostring(facts.session_id),
							#(facts.last_message or "")
						)
						local quiet = if facts.unsettled then const.TAIL_UNSETTLED_S else const.TAIL_QUIET_S
						if rt.tail_sig ~= sig then
							rt.tail_sig, rt.tail_since = sig, wall()
						elseif wall() - (rt.tail_since or wall()) >= quiet then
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

return {
	refresh_state = refresh_state,
	on_stream = on_stream,
	poll_due = poll_due,
	advance_runs = advance_runs,
	poll_unobserved = poll_unobserved,
	drop_deleted = drop_deleted,
}
