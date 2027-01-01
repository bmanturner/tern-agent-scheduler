--!strict
-- lib/run_outcome.luau : a run's transitions and what its end sets off (EN §6.5, §7.2). `transition` is the one
-- way a run in flight changes state; a terminal state takes it out of `S`, then records its outcome on the job
-- (last run, failure streak, incident, auto-pause), sends its notification (lib/notify.luau), fires "after a job"
-- triggers, commits its conditions' watermarks and schedules the after-run pane close.
local const = require("./const")
local jobs = require("./jobs")
local ledger = require("./ledger")
local tern_state = require("./tern_state")
local session_tail = require("./session_tail")
local notify = require("./notify")
local cond_eval = require("./cond_eval")
local keepawake = require("./keepawake")
local triggers = require("./triggers")
local run_state = require("./run_state")
local run_panes = require("./run_panes")

type Run = run_state.Run

local S = run_state.S
local T = run_state.T
local wall = run_state.wall
local log_warn = run_state.log_warn
local clip = run_state.clip
local mark = run_state.mark
local tern_bin = run_state.tern_bin
local run_window = run_state.run_window
local close_block = run_state.close_block

local CONFIG_BLOCKS: { [string]: boolean } = {
	cwd_missing = true,
	cwd_home = true,
	cwd_unsafe = true,
	prompt_missing = true,
	prompt_empty = true,
	prompt_too_large = true,
	role_missing = true,
	profile_missing = true,
	extension_missing = true,
	invalid_job = true,
	omp_missing = true,
	omp_too_old = true,
}
local CLOSE_DELAY_S = 5
local OWN_PANE_GRACE_S = 3600 -- a finished run's pane stays open; its late agent events are still the run's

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
				if blk == nil or blk.run_key ~= tostring(run.job_id) .. "/" .. tostring(run.run_id) or run_panes.moved_on(blk) then
					return
				end
				run_panes.in_use(st, blk, run, function(used)
					if not used then
						close_block(run)
					end
				end)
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

return {
	arm_notices = arm_notices,
	alert = alert,
	transition = transition,
}
