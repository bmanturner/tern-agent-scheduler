--!strict
-- lib/run_launch.luau : starting claimed runs (EN §5.6, §6.2-§6.4; LA §6). Each pump takes every scheduled run
-- through the preflight (omp and its flags, folder, prompt, role), its "Only when" conditions, the overlap rule, the
-- concurrency cap (waiting_cap) and catch-up spacing, then hands it to the launch queue (lib/launcher.luau), which
-- opens its pane in the run session. Also relaunches launches that never reported and left no pane.
local const = require("./const")
local jobs = require("./jobs")
local ledger = require("./ledger")
local bins = require("./bins")
local roles = require("./roles")
local profiles = require("./profiles")
local launcher = require("./launcher")
local cond_eval = require("./cond_eval")
local keepawake = require("./keepawake")
local timefmt = require("./timefmt")
local run_state = require("./run_state")
local run_outcome = require("./run_outcome")
local run_due = require("./run_due")

type Run = run_state.Run
type RT = run_state.RT

local S = run_state.S
local T = run_state.T
local wall = run_state.wall
local clip = run_state.clip
local home = run_state.home
local sorted_runs = run_state.sorted_runs
local mark = run_state.mark
local rt_of = run_state.rt_of
local proc = run_state.proc
local block_window = run_state.block_window
local close_pane = run_state.close_pane
local alert = run_outcome.alert
local transition = run_outcome.transition
local miss_if_late = run_due.miss_if_late

local ROLE_FIRE_CACHE_S = 60 -- LA §6: at fire time a role list older than this is re-read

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
			local profile: string? = if type(job.profile) == "string" then job.profile else nil
			if profile ~= nil and not profiles.exists(profile) then
				return done("profile_missing", nil)
			end
			-- an extension omp can't load would fail the run at start: block it and name the path
			for _, path in (if type(job.extensions) == "table" then job.extensions else {}) :: { string } do
				if not T().fs.exists(path) then
					run.detail = path
					return done("extension_missing", nil)
				end
			end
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
						roles.invalidate(cwd, profile)
						return done("role_missing", nil)
					end
				end
				done(nil, { bins = b, prompt = prompt, role_unverified = unverified })
			end
			local cached = roles.cached(cwd, ROLE_FIRE_CACHE_S, profile)
			if cached ~= nil then
				return with_list(cached)
			end
			roles.list(b.omp, cwd, function(list)
				with_list(list)
			end, profile)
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

local function start_launch(run: Run, rt: RT)
	local job = jobs.get(tostring(run.job_id))
	local b = rt.bins
	if job == nil or b == nil or rt.prompt == nil then
		return
	end
	pcall(keepawake.sync) -- Availability: keep awake while runs are in progress (a run started)
	local settings = jobs.settings()
	local defaults = type(settings.defaults) == "table" and settings.defaults or {}
	local where = (type(defaults.placement) == "table" and defaults.placement.where) or "session"
	-- a job with its own runs session (run.session_name, copied from the job) always opens there, whatever the placement
	local own: string? = if type(run.session_name) == "string" then run.session_name else nil
	local req: launcher.LaunchRequest = {
		run = run,
		job = job,
		prompt = rt.prompt,
		bins = b,
		session_name = own or tostring(settings.session_name or const.SESSION_NAME_DEFAULT),
		where = if own ~= nil then "session" else tostring(where),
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
				close_pane(res.block, res.window)
			end
			return
		end
		if res ~= nil then
			if run.state ~= "launching" then
				-- never close the run's own pane (a duplicate attempt may have adopted the same block)
				if res.block ~= tostring(run.block) then
					close_pane(res.block, res.window)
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
		if now - (rt.cap_since or tonumber(run.created) or now) >= (tonumber(settings.cap_wait_s) or const.CAP_WAIT_S_DEFAULT) then
			if job.schedule.kind == "once" and (run.trigger == "schedule" or run.trigger == "catchup") then
				miss_if_late(run, job, now) -- its only slot: past the usual wait, its catch-up rule decides
			else
				transition(run, "skipped", "cap", { cap_limit = limit })
			end
		end
		return
	end
	-- A run reads its job again before it launches (EN §6.3). After an edit it is checked again in full; after a long
	-- wait its hours, limits and preflight are (the other conditions keep their pass).
	if run.trigger ~= "test" then
		if rt.job_rev ~= jobs.revision(job.id) then
			rt.stage, rt.cond_done, rt.cond_context = nil, nil, nil
			return
		end
		if now - (rt.checked_at or now) >= const.RECHECK_AFTER_S then
			rt.stage = nil
			return
		end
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

-- `first`: only the conditions that read nothing outside the plugin (hours, limits), before the preflight starts any
-- process. A run they let through goes on to the preflight and, once ready, is checked in full.
local function evaluate_run(run: Run, rt: RT, job: { [string]: any }, first: boolean?)
	local checked = job
	if first then
		local list: { any } = {}
		for _, c in ipairs(job.conditions) do
			if c.type == "window" or c.type == "budget" then
				table.insert(list, c)
			end
		end
		if #list == 0 then
			return
		end
		checked = table.clone(job)
		checked.conditions = list
	end
	local others: { Run } = {}
	for _, r in pairs(S.runs) do
		if r ~= run and r.job_id == run.job_id then
			table.insert(others, r)
		end
	end
	cond_eval.evaluate(checked, { dry = false, trigger = run.trigger, event = run.trigger_event, slot = run.slot, now = wall(), others = others }, function(v: any)
		local id = tostring(run.run_id)
		if S.runs[id] == nil or run.state ~= "scheduled" then
			return
		end
		if first and v.ok then
			return -- on to the preflight; the full check follows once ready
		end
		local st = jobs.state(job.id)
		cond_eval.apply_baselines(job, v)
		if v.ok then
			cond_eval.note_pass(st)
			run.cond_passed = true
			if v.cost ~= nil then
				run.cond_cost = (tonumber(run.cond_cost) or 0) + v.cost -- every check of this run counts
			end
			run.cursor_next = if next(v.proposals) ~= nil then v.proposals else nil
			rt.cond_context = v.context
			rt.cond_done = true
			rt.stage, rt.checked_at = "ready", wall()
			mark(run)
			jobs.save_state()
		elseif v.code == "cond_error" then
			local before = cond_eval.note_error(st, v.error_code)
			transition(run, "blocked", "cond_error", {
				cond_text = v.text,
				cond_cost = if v.cost ~= nil then (tonumber(run.cond_cost) or 0) + v.cost else nil,
				incident_repeat = if before > 0 then true else nil,
			})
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
			transition(run, "skipped", v.code, {
				cond_text = v.text,
				cond_cost = if v.cost ~= nil then (tonumber(run.cond_cost) or 0) + v.cost else nil,
				count = 1,
				first = run.slot,
				last = run.slot,
			})
			fold_skip(run)
			jobs.save_state()
		end
	end)
end

-- The job's launch options a run carries, as ledger.new copies them when the run is claimed. Taken again each time the
-- run reads its job (stage nil), so an edit made while it waited applies to its launch.
local function take_job(run: Run, job: { [string]: any })
	run.job_name = job.name
	run.role = job.role
	run.profile = if type(job.profile) == "string" then job.profile else nil
	run.extensions = if type(job.extensions) == "table" and #job.extensions > 0 then table.clone(job.extensions) else nil
	run.session_name = if type(job.session) == "string" then job.session else nil
	run.cwd = job.cwd
	run.allow_home = job.allow_home == true
	run.approval = job.approval
	run.max_runtime_s = job.max_runtime_s
	run.max_cost = if type(job.max_cost) == "number" then job.max_cost else nil
	run.untrusted_project = if job.untrusted_project == true then true else nil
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
			elseif job.schedule.kind == "once" and run.slot ~= job.schedule.run_at and (run.trigger == "schedule" or run.trigger == "catchup") then
				transition(run, "cancelled", "replaced", {}) -- given another time while this run waited
			elseif jobs.settings().paused_all == true then
				-- EN §6.7: Pause all stops every claimed run except a one-shot's only slot: that one is held, and its
				-- catch-up rule decides once jobs resume
				if job.schedule.kind == "once" and (run.trigger == "schedule" or run.trigger == "catchup") then
					rt.held = true
				else
					transition(run, "skipped", "paused_all", {})
				end
			elseif rt.held then
				-- Pause all ended: the run is checked again from the start, and its wait for a free slot starts over
				rt.held = nil
				rt.cap_since = now
				rt.stage, rt.cond_done, rt.cond_context = nil, nil, nil
				miss_if_late(run, job, now)
			elseif job.enabled == false and run.trigger ~= "manual" and jobs.state(job.id).done ~= true then
				-- Paused by the user (or for failures) while this run waited. A one-shot also turns
				-- itself off (`done`) as soon as its run is claimed; that run must still go ahead.
				transition(run, "cancelled", "user_stop", {})
			elseif rt.stage == nil then
				-- the run reads its job now: an edit made since it was claimed applies (EN §6.3)
				rt.job_rev = jobs.revision(job.id)
				if run.trigger ~= "test" then
					take_job(run, job)
				end
				-- hours and limits read nothing outside the plugin: checked before the preflight starts any process
				local conds = type(job.conditions) == "table" and #job.conditions > 0 and run.trigger ~= "test" and run.cond_bypass == nil
				if conds and (job.overlap == "parallel" or not others_active(run)) then
					evaluate_run(run, rt, job, true)
					if run.state ~= "scheduled" then
						continue
					end
				end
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
						if table.find(notes, "role_unverified") == nil then
							table.insert(notes, "role_unverified")
						end
						run.notes = notes
					end
					rt.stage, rt.checked_at = "ready", wall()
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

return {
	advance_scheduled = advance_scheduled,
	relaunch_orphans = relaunch_orphans,
}
