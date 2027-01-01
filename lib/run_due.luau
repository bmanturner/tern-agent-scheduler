--!strict
-- lib/run_due.luau : claims and the due scan (EN §5.4, §5.6, §6.1). A run is persisted (claim-then-act) before
-- anything acts on it; the due scan asks lib/policy.luau which slots fire, are caught up or were missed and records
-- them, and next_due caches the earliest next run so the pump can claim a slot within a pump of its minute. Also
-- restores the runs in flight at load.
local const = require("./const")
local ids = require("./ids")
local jobs = require("./jobs")
local ledger = require("./ledger")
local store = require("./store")
local policy = require("./policy")
local run_state = require("./run_state")
local run_outcome = require("./run_outcome")

type Run = run_state.Run

local S = run_state.S
local log_warn = run_state.log_warn
local log_error = run_state.log_error
local sorted_runs = run_state.sorted_runs
local mark = run_state.mark
local remove_inflight = run_state.remove_inflight
local transition = run_outcome.transition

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

-- A run the ledger has in flight that S doesn't track: its claim reached the ledger but state.json's in-flight list
-- never did (Tern stopped between the two writes). It comes back as a restart brings back a listed run.
local function adopt(rec: Run)
	local id = tostring(rec.run_id)
	ledger.load_inflight({ id }) -- registers it as live in the ledger
	S.runs[id] = rec
	S.rt[id] = {}
	if rec.block ~= nil then
		S.by_block[tostring(rec.block)] = id
	end
	if table.find(jobs.inflight(), id) == nil then
		table.insert(jobs.inflight(), id)
	end
	mark(rec)
	log_warn("runner: took back a run state.json didn't list", id)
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

-- EN §5.4: a scheduled slot that never launched and is now beyond its catch-up window is missed, never launched.
-- The same rule as policy.decide: `always` never expires, `skip` tolerates ONTIME_S, `within` uses the job's window.
-- True when it was marked missed. Runs with other triggers (manual, event) never are.
local function miss_if_late(run: Run, job: { [string]: any }, now: number): boolean
	if run.trigger ~= "schedule" and run.trigger ~= "catchup" then
		return false
	end
	local window = tonumber(job.catch_up_window_s) or tonumber(jobs.settings().catchup_window_s) or const.CATCHUP_DEFAULT_S
	local slot = tonumber(run.slot) or now
	local mode = job.catch_up or "within"
	if mode == "skip" then
		window = const.ONTIME_S
	end
	if mode == "always" or now - slot <= window then
		return false
	end
	return transition(run, "missed", "late", { count = 1, first = slot, last = slot, window_s = window, lateness_s = now - slot })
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
		if paused_all and job.schedule.kind == "once" then
			continue -- EN §6.7: a one-shot's only slot stays due; its catch-up rule decides once jobs resume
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
		local claimed = true -- false: the claim was refused and the slot stays due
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
				local known = if S.runs[run_id] == nil then ledger.get(run_id) else nil
				if known ~= nil and const.INFLIGHT[tostring(known.state)] == true then
					adopt(known) -- claimed before Tern stopped, but state.json never listed it
				elseif S.runs[run_id] == nil and known == nil then
					local run = claim(job, run_id, res.fire.catchup and "catchup" or "schedule", res.fire.slot, now, nil)
					if run == nil then
						st.cursor, st.next_run = old_cursor, old_next
						claimed = false
					end
				end
			end
		end
		if res.done and claimed then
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

-- At load: the runs still in flight come back into `S`; a scheduled slot past its catch-up window is missed.
local function restore_runs(now: number)
	local list = jobs.inflight()
	local kept: { string } = {}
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
	-- A one-shot whose claim reached the ledger but not state.json: its run comes back and the job is finished, as the
	-- claim finished it. Also when jobs.json already turned the job off.
	for _, job in ipairs(jobs.list()) do
		local s = job.schedule
		local st = jobs.state(job.id)
		if s.kind == "once" and type(s.run_at) == "number" and s.run_at <= now and st.done ~= true and st.paused_reason == nil then
			local id = ids.run_id(job.id, s.run_at)
			local rec = if S.runs[id] == nil then ledger.get(id) else nil
			-- claimed after the job was last armed: a run a delete + undo (or any re-arm) dropped is not a lost half
			if rec ~= nil and const.INFLIGHT[tostring(rec.state)] == true and (tonumber(rec.created) or 0) >= (tonumber(st.armed_at) or 0) then
				adopt(rec)
				finish_once(job)
			end
		end
	end
	-- EN §5.4: a scheduled slot that never launched and is now beyond its catch-up window is missed, never launched
	for _, run in ipairs(sorted_runs()) do
		local job = jobs.get(tostring(run.job_id))
		if run.state == "scheduled" and job ~= nil then
			miss_if_late(run, job, now)
		end
	end
end

return {
	claim = claim,
	due_scan = due_scan,
	miss_if_late = miss_if_late,
	next_due = next_due,
	restore_runs = restore_runs,
}
