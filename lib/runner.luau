--!strict
-- lib/runner.luau : the clock (EN §5-§7, LA §8-§10). Host only; outlives every manager block.
--   pump (PUMP_MS, armed first): intents -> events -> [slow tick: due scan, liveness, housekeeping,
--   heartbeat] -> advance runs (admission, timeouts, debounce) -> flush dirty state.
-- Every transition goes through ledger.transition (EN §7.2); facts (tail: summary, cost, session file) are
-- read BEFORE a run turns terminal. Window samples are raw; this module owns every interpretation (R9).
-- The facade every caller uses: the pump, publishing, the public API and load live here; the work is split by
-- responsibility into lib/run_*.luau, which share one state (lib/run_state.luau):
--   run_due (claims, due scan), run_launch (preflight, admission, launch), run_track (liveness, event stream,
--   advancing runs), run_finish (session facts, how a run ends), run_live (live view), run_outcome (transitions,
--   outcome, notifications), run_clock (gaps, sleep), run_house (housekeeping), run_setup (Setup rows),
--   run_focus (showing a run's pane), run_panes (whether a finished run's pane is in use).
local const = require("./const")
local ids = require("./ids")
local jobs = require("./jobs")
local ledger = require("./ledger")
local store = require("./store")
local snapshot = require("./snapshot")
local bins = require("./bins")
local roles = require("./roles")
local tern_state = require("./tern_state")
local daemon_events = require("./daemon_events")
local notify = require("./notify")
local intents = require("./intents")
local cond_eval = require("./cond_eval")
local reopen = require("./reopen")
local host_widget = require("./host_widget")
local keepawake = require("./keepawake")
local triggers = require("./triggers")
local run_state = require("./run_state")
local run_outcome = require("./run_outcome")
local run_finish = require("./run_finish")
local run_live = require("./run_live")
local run_track = require("./run_track")
local run_launch = require("./run_launch")
local run_due = require("./run_due")
local run_clock = require("./run_clock")
local run_house = require("./run_house")
local run_setup = require("./run_setup")
local run_focus = require("./run_focus")

export type Origin = run_state.Origin
export type SetupRow = run_setup.SetupRow
type Run = run_state.Run

local S = run_state.S
local T = run_state.T
local wall = run_state.wall
local log_warn = run_state.log_warn
local log_error = run_state.log_error
local sorted_runs = run_state.sorted_runs
local rt_of = run_state.rt_of
local proc = run_state.proc
local tern_bin = run_state.tern_bin
local block_window = run_state.block_window
local origin_window = run_state.origin_window
local note_window = run_state.note_window
local close_block = run_state.close_block
local arm_notices = run_outcome.arm_notices
local transition = run_outcome.transition
local read_facts = run_finish.read_facts
local apply_facts = run_finish.apply_facts
local build_live = run_live.build_live
local refresh_live = run_live.refresh_live
local refresh_state = run_track.refresh_state
local on_stream = run_track.on_stream
local poll_due = run_track.poll_due
local advance_runs = run_track.advance_runs
local poll_unobserved = run_track.poll_unobserved
local drop_deleted = run_track.drop_deleted
local advance_scheduled = run_launch.advance_scheduled
local relaunch_orphans = run_launch.relaunch_orphans
local claim = run_due.claim
local due_scan = run_due.due_scan
local next_due = run_due.next_due
local restore_runs = run_due.restore_runs
local note_start_gap = run_clock.note_start_gap
local detect_gap = run_clock.detect_gap
local load_gaps = run_clock.load_gaps
local housekeeping = run_house.housekeeping
local rows_sig = run_setup.rows_sig
local setup_rows = run_setup.setup_rows

local runner = {}

local WELCOME_HOLD_MS = 60000
local HOUSEKEEPING_S = 3600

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

-- ---------- the pump ----------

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

local function slow_tick(now: number, gap: boolean)
	S.last_hb = now
	S.last_hb_mono = T().now()
	prune_managers()
	pcall(store.retry_dirty)
	if S.ready then
		due_scan(now)
	end
	local recheck = S.cap_recheck
	if recheck ~= nil and now >= recheck then
		S.cap_recheck = nil
		S.cap_check_due = true -- a full read: the cap needs every window's focus
	end
	if S.cap_check_due or poll_due(now) then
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
		elseif S.cap_check_due and not S.ls_failed and not S.cap_busy then -- after a failed read the slow tick retries; a pane-cap pass at work is left to end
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
function runner.run_now(job_id: string, opts: { focus_override: string?, bypass: string?, origin: Origin? }?): (boolean, string?, string?)
	local settings = jobs.settings()
	if settings.paused_all == true then
		return false, "Resume all jobs to run.", nil
	end
	if store.health() ~= "ok" then
		return false, "Agent Scheduler can't use its data right now. Check Setup.", nil
	end
	local job = jobs.get(job_id)
	if job == nil then
		return false, "That job no longer exists.", nil
	end
	if job.overlap ~= "parallel" then
		for _, r in pairs(S.runs) do
			if r.job_id == job.id then
				return false, "A run is already in progress.", nil
			end
		end
	end
	local now = wall()
	local override = opts ~= nil and opts.focus_override or nil
	local run = claim(job, ids.manual_run_id(job.id, now), "manual", now, now, override)
	if run == nil then
		return false, "Agent Scheduler can't write its data right now.", nil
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
	return true, nil, tostring(run.run_id)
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

-- Shows a run's pane in its window (lib/run_focus.luau).
runner.focus_run = run_focus.focus_run
-- Shows the live pane, else resumes the session; cb(ok, err, elsewhere) (lib/run_focus.luau).
runner.open_run = run_focus.open_run

function runner.ack_failed(run_id: string)
	local run = ledger.get(run_id)
	if run ~= nil and run.acked ~= true then
		run.acked = true
		ledger.save(run)
		S.pub_dirty = true
	end
	notify.seen(run_id) -- its failure banner is taken back
end

-- cb(list) or cb(nil, why): `cwd`'s roles under omp profile `profile` (nil: the default). Cache first, then omp.
function runner.roles(cwd: string, cb: ({ string }?, string?) -> (), profile: string?)
	local cached = roles.cached(cwd, nil, profile)
	if cached ~= nil then
		return cb(cached, nil)
	end
	local omp = bins.found().omp
	if omp == nil then
		return cb(nil, "omp_missing")
	end
	roles.list(omp, cwd, cb, profile)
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

-- Settings › Setup rows (lib/run_setup.luau); `check_setup` re-runs the asynchronous checks first.
runner.health = run_setup.health
runner.check_setup = run_setup.check_setup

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

