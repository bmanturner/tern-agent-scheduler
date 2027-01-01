--!strict
-- The form's state: the seed a form opens from (a saved job's included), defaults, the snapshot that tells an edited
-- form from its original, and the ctrl+o draft file it follows.

local C = require("./mgr_common")
local textfield = require("./textfield")
local validate = require("./validate")
local const = require("./const")
local jobs = require("./jobs")
local store = require("./store")
local conditions = require("./conditions")
local trigger_text = require("./trigger_text")

local M = {}

type Form = C.Form

export type Seed = {
	name: string?,
	prompt: string?,
	when: string?,
	cwd: string?,
	role: string?,
	profile: string?, -- the omp profile ("default" or nil: omp's default)
	overlap: string?, -- skip | queue | parallel (no row yet: a job file's or the saved job's, kept)
	extensions: { string }?, -- omp extension paths (no row yet: a job file's, a copy's or the saved job's, kept)
	session: string?, -- the runs session (nil or "": the one in Settings)
	notify: string?, -- "issues" | "off" (no row: a job file's, a copy's or the saved job's, kept)
	enabled: boolean?,
	catch_up: string?,
	approval: string?,
	stop_s: number?,
	window_s: number?,
	only_when: conditions.Input?,
	quiet_ok: boolean?,
	notify_results: boolean?,
	max_cost: number?,
	untrusted_project: boolean?,
	-- an event trigger (job.on, its job an id); the job runs on it instead of `when`
	on: { [string]: any }?,
	-- the job name event phrasing named that matches no job ("after nightly-tests fails")
	on_missing: string?,
}

local function defaults(): { [string]: any }
	local s: any = jobs.settings()
	local d: any = s.defaults
	return if type(d) == "table" then d else {}
end

local function window_s(form: Form): number
	local s: any = jobs.settings()
	return form.catch_up_window_s or (type(s.catchup_window_s) == "number" and s.catchup_window_s) or const.CATCHUP_DEFAULT_S
end

-- Expands a leading ~ and strips trailing slashes.
local function expand(path: string): string
	local p = C.trim(path)
	local home = C.home()
	if p == "~" then
		p = home
	elseif string.sub(p, 1, 2) == "~/" then
		p = home .. string.sub(p, 2)
	end
	return validate.strip_slashes(p)
end

local function sorted_days(days: any): { number }
	local out: { number } = {}
	if type(days) == "table" then
		for _, d in days do
			if type(d) == "number" and table.find(out, d) == nil then
				table.insert(out, d)
			end
		end
	end
	table.sort(out)
	return out
end

local function snapshot_of(form: Form): { [string]: any }
	return {
		name = form.name.text,
		prompt = form.prompt.text,
		when = form.when.text,
		folder = form.folder.text,
		role = form.role,
		profile = form.profile,
		overlap = form.overlap,
		extensions = table.concat(form.extensions, "\n"), -- text, so a snapshot compares by value
		session = C.trim(form.session.text),
		notify = form.notify,
		catch_up = form.catch_up,
		approval = form.approval,
		stop_s = form.stop_s,
		enabled = form.enabled,
		quiet_ok = form.quiet_ok,
		notify_results = form.notify_results,
		max_cost = form.max_cost or 0,
		untrusted = form.untrusted,
		trigger = form.trigger,
		on_event = form.on_event,
		on_job = form.on_job,
		on_outcome = form.on_outcome,
		on_pattern = form.on_pattern.text,
		on_long = form.on_long,
		on_scope = form.on_scope,
		c_commits = form.c_commits,
		c_branch = form.c_branch,
		c_paths = form.c_paths.text,
		c_window = form.c_window,
		c_days = table.concat(sorted_days(form.c_days), ","),
		c_from = form.c_from,
		c_to = form.c_to,
		c_outside = form.c_outside,
		c_limits = form.c_limits,
		c_runs = form.c_runs or 0,
		c_usd = form.c_usd or 0,
		c_per = form.c_per,
		c_check = form.c_check,
		c_script = form.c_script.text,
		c_ask = form.c_ask,
		c_ask_prompt = form.c_ask_prompt.text,
		c_ask_role = form.c_ask_role,
	}
end

-- The draft file (ctrl+o) is the source of truth only once it was edited there, meaning its text differs from what was
-- written to it. Until then the inline prompt is, so typing after ctrl+o is never overwritten.
local function sync_draft(form: Form)
	local path = form.draft_path
	if path == nil then
		return
	end
	-- through the store: while the last write to it is on its way, that is the text, not a half-written file
	local text = store.read_text(path, const.PROMPT_MAX + 1024)
	if text ~= nil and text ~= form.draft_seed then
		textfield.set(form.prompt, text)
		form.draft_seed = text
	end
end

function M.dirty(form: Form): boolean
	sync_draft(form)
	local now = snapshot_of(form)
	for k, v in form.orig do
		if now[k] ~= v then
			return true
		end
	end
	return false
end

function M.new(seed: Seed, id: string?, title: string): Form
	local d = defaults()
	local on: any = if type(seed.on) == "table" then seed.on else nil
	local on_event: string = if on ~= nil and trigger_text.EVENT_LABEL[on.event] ~= nil then on.event else "command"
	local outcomes: { string } = trigger_text.OUTCOMES[on_event] or {}
	local ow: any = seed.only_when or {}
	local cm: any, wn: any, lm: any, ck: any, ak: any = ow.commits, ow.window, ow.limits, ow.check, ow.ask
	local form: Form = {
		id = id,
		title = title,
		name = textfield.new(seed.name),
		prompt = textfield.new(seed.prompt),
		when = textfield.new(seed.when or "weekdays 09:00"),
		folder = textfield.new(if seed.cwd ~= nil and seed.cwd ~= "" then C.tilde(seed.cwd) else nil),
		role = seed.role or (type(d.role) == "string" and d.role) or "default",
		profile = if type(seed.profile) == "string" and seed.profile ~= "" then seed.profile else "default",
		overlap = seed.overlap or (type(d.overlap) == "string" and d.overlap) or "skip",
		extensions = if type(seed.extensions) == "table" then table.clone(seed.extensions) else {},
		session = textfield.new(seed.session),
		notify = if seed.notify == "off" then "off" else "issues",
		catch_up = seed.catch_up or (type(d.catch_up) == "string" and d.catch_up) or "within",
		approval = seed.approval or (type(d.approval) == "string" and d.approval) or "yolo",
		stop_s = seed.stop_s or (type(d.max_runtime_s) == "number" and d.max_runtime_s) or const.MAXRUN_DEFAULT_S,
		enabled = seed.enabled ~= false,
		quiet_ok = seed.quiet_ok == true,
		notify_results = seed.notify_results == true,
		max_cost = if type(seed.max_cost) == "number" and seed.max_cost > 0 then seed.max_cost else nil,
		untrusted = seed.untrusted_project == true,
		trigger = if on ~= nil then "event" else "schedule",
		on_event = on_event,
		on_job = if on ~= nil and type(on.job) == "string" then on.job else "",
		on_outcome = if on ~= nil and table.find(outcomes, on.outcome) ~= nil then on.outcome else trigger_text.default_outcome(on_event),
		on_pattern = textfield.new(if on ~= nil and type(on.pattern) == "string" then on.pattern else nil),
		on_long = if on ~= nil and type(on.min_ms) == "number" and on.min_ms > 0 then on.min_ms / 60000 else 0,
		on_scope = if on ~= nil and on.scope == "anywhere" then "anywhere" else "folder",
		on_cooldown_s = if on ~= nil and type(on.cooldown_s) == "number" then on.cooldown_s else nil,
		page = "job",
		c_commits = cm ~= nil,
		c_branch = if cm ~= nil and type(cm.branch) == "string" then cm.branch else "",
		c_paths = textfield.new(if cm ~= nil and type(cm.folders) == "table" then table.concat(cm.folders, " ") else nil),
		c_window = wn ~= nil,
		c_days = if wn ~= nil then sorted_days(wn.days) else { 1, 2, 3, 4, 5 },
		c_from = if wn ~= nil and type(wn.from) == "number" then wn.from else 540,
		c_to = if wn ~= nil and type(wn.to) == "number" then wn.to else 1080,
		c_outside = wn ~= nil and wn.outside == true,
		c_limits = lm ~= nil,
		c_runs = if lm ~= nil then lm.runs else 3,
		c_usd = if lm ~= nil then lm.usd else nil,
		c_per = if lm ~= nil and lm.per == "week" then "week" else "day",
		c_check = ck ~= nil,
		c_script = textfield.new(if ck ~= nil and type(ck.path) == "string" then ck.path else nil),
		c_ask = ak ~= nil,
		c_ask_prompt = textfield.new(if ak ~= nil and type(ak.prompt) == "string" then ak.prompt else nil),
		c_ask_role = if ak ~= nil and type(ak.role) == "string" and ak.role ~= "" then ak.role else "smol",
		focus = if seed.name == nil or seed.name == "" then "name" else "prompt",
		editing = nil,
		menu = nil,
		touched = {},
		submitted = false,
		extra = {},
		roles = nil,
		roles_for = nil,
		roles_err = nil,
		folder_ok = nil,
		orig = {},
		esc_at = nil,
		busy = false,
		catch_up_window_s = seed.window_s,
		draft_path = nil,
		draft_seed = nil,
		was_done = false,
		when_default = if seed.when == nil then "weekdays 09:00" else nil,
		return_to = nil,
	}
	if seed.on_missing ~= nil then
		form.extra.on_job = string.format("No job named %s. Pick the job it follows.", seed.on_missing)
		form.touched.on_job = true
	end
	form.orig = snapshot_of(form)
	return form
end

local function default_for(form: Form, row: string): any
	local d = defaults()
	if row == "role" then
		return (type(d.role) == "string" and d.role) or "default"
	elseif row == "profile" then
		return "default"
	elseif row == "catch_up" then
		return (type(d.catch_up) == "string" and d.catch_up) or "within"
	elseif row == "approval" then
		return (type(d.approval) == "string" and d.approval) or "yolo"
	elseif row == "stop" then
		return (type(d.max_runtime_s) == "number" and d.max_runtime_s) or const.MAXRUN_DEFAULT_S
	end
	return true
end

-- The saved job `job_id` as a form seed; nil when it's gone.
local function saved_seed(job_id: string): Seed?
	local job: any = jobs.get(job_id)
	if job == nil then
		return nil
	end
	local sched: any = job.schedule
	local on: any = if type(job.on) == "table" then table.clone(job.on) else nil
	local seed: Seed = {
		name = job.name,
		prompt = jobs.prompt(job_id) or "",
		-- an event job has no schedule; Schedule shows the usual default if the user switches to it
		when = if on ~= nil then nil elseif type(sched) == "table" and type(sched.input) == "string" then sched.input else "manual",
		on = on,
		cwd = job.cwd,
		role = job.role,
		profile = if type(job.profile) == "string" then job.profile else nil,
		overlap = job.overlap,
		extensions = if type(job.extensions) == "table" then table.clone(job.extensions) else nil,
		session = if type(job.session) == "string" then job.session else nil,
		notify = if type(job.notify) == "string" then job.notify else nil,
		enabled = job.enabled ~= false,
		only_when = conditions.to_input(job.conditions),
		quiet_ok = job.quiet_ok == true,
		notify_results = job.notify_results == true,
		catch_up = job.catch_up,
		approval = job.approval,
		stop_s = job.max_runtime_s,
		window_s = job.catch_up_window_s,
		max_cost = if type(job.max_cost) == "number" then job.max_cost else nil,
		untrusted_project = job.untrusted_project == true,
	}
	return seed
end

M.window_s = window_s
M.expand = expand
M.sorted_days = sorted_days

-- Whether the form's one-time When is read again on Save: it was picked again, or a finished one-shot is made active.
function M.new_time(form: Form): boolean
	return form.when_picked == true or (form.was_done == true and form.enabled == true)
end

M.snapshot_of = snapshot_of
M.sync_draft = sync_draft
M.default_for = default_for
M.saved_seed = saved_seed

return M
