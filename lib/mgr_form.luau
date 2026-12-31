--!strict
local timefmt = require("./timefmt")
-- Manager form mode (UX §4.11): the 9-row New job / Edit form as a `prefs` page in `main`, with a multi-line
-- Prompt editor card, a live schedule preview, a role picker (sheets) and Save / Save & run now.

local ui = tern.ui
local C = require("./mgr_common")
local P = require("./mgr_prefs")
local textfield = require("./textfield")
local validate = require("./validate")
local schedule = require("./schedule")
local cron = require("./cron")
local const = require("./const")
local jobs = require("./jobs")
local runner = require("./runner")
local store = require("./store")
local ids = require("./ids")
local platform = require("./platform")
local conditions = require("./conditions")
local cond_eval = require("./cond_eval")
local R = require("./mgr_run")
local bins = require("./bins")
local K = require("./mgr_keys")
local trigger_text = require("./trigger_text")

local F = {}

type State = C.State
type Form = C.Form

export type Seed = {
	name: string?,
	prompt: string?,
	when: string?,
	cwd: string?,
	role: string?,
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

local ROW_ORDER = {
	"name",
	"prompt",
	"trigger",
	"when",
	"on_event",
	"on_job",
	"on_pattern",
	"on_outcome",
	"on_long",
	"on_scope",
	"only_when",
	"catch_up",
	"folder",
	"role",
	"approval",
	"stop",
	"max_cost",
	"untrusted",
	"active",
	"quiet",
	"notify",
	"c_now",
	"c_commits",
	"c_branch",
	"c_paths",
	"c_window",
	"c_days",
	"c_from",
	"c_to",
	"c_outside",
	"c_limits",
	"c_runs",
	"c_usd",
	"c_per",
	"c_check",
	"c_script",
	"c_ask",
	"c_ask_prompt",
	"c_ask_role",
}
local ROW_LABEL: { [string]: string } = {
	name = "Name",
	prompt = "Prompt",
	trigger = "When",
	when = "Schedule",
	on_event = "Event",
	on_job = "Job",
	on_pattern = "Command",
	on_outcome = "Match",
	on_long = "Took at least",
	on_scope = "Where",
	only_when = "Only when",
	-- Tern's prefs rows lowercase a label after its first letter, so "Mac" goes in the hint, not here
	catch_up = "Missed runs",
	folder = "Folder",
	role = "Role",
	approval = "Approval",
	stop = "Stop after",
	max_cost = "Stop after spending",
	untrusted = "Ignore this folder's omp settings",
	active = "Active",
	quiet = "Quiet when nothing to report",
	notify = "Notify me when it has something to report",
	c_now = "Right now",
	c_commits = "Only when there are new commits",
	c_branch = "Branch",
	c_paths = "Only these folders",
	c_window = "Only at certain times",
	c_days = "Days",
	c_from = "From",
	c_to = "Until",
	c_outside = "These hours are",
	c_limits = "At most this many runs or this much spend",
	c_runs = "Runs",
	c_usd = "Spend",
	c_per = "Per",
	c_check = "Ask a script of yours",
	c_script = "Script",
	c_ask = "Ask an AI first",
	c_ask_prompt = "Question",
	c_ask_role = "Model",
}
-- Notify's label follows Quiet: with Quiet on only runs that report something notify, else every finished run does.
local function notify_label(form: Form): string
	return if form.quiet_ok then ROW_LABEL.notify else "Notify me after every finished run"
end
-- The rows of the Only when page.
local C_ROWS: { [string]: boolean } = {
	c_now = true,
	c_commits = true,
	c_branch = true,
	c_paths = true,
	c_window = true,
	c_days = true,
	c_from = true,
	c_to = true,
	c_outside = true,
	c_limits = true,
	c_runs = true,
	c_usd = true,
	c_per = true,
	c_check = true,
	c_script = true,
	c_ask = true,
	c_ask_prompt = true,
	c_ask_role = true,
	c_commits_now = true,
	c_window_now = true,
	c_limits_now = true,
	c_check_now = true,
	c_ask_now = true,
}
-- The "Right now" rows that follow each switch after Check now.
local NOW_ROWS: { [string]: boolean } = { c_commits_now = true, c_window_now = true, c_limits_now = true, c_check_now = true, c_ask_now = true }
-- Segmented choices (click or ←→ flips them, no menu), number steppers, and rows that open the time picker.
local SEG_ROWS: { [string]: boolean } = { c_outside = true, c_per = true, trigger = true, on_scope = true }
local NUM_ROWS: { [string]: boolean } = { c_runs = true, c_usd = true, max_cost = true, on_long = true }
local TIME_ROWS: { [string]: boolean } = { c_from = true, c_to = true }
local DAY_ORDER = { 1, 2, 3, 4, 5, 6, 0 }
local DAY_NAMES = { "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun" }
local SWITCH_ROWS: { [string]: boolean } = { active = true, quiet = true, notify = true, untrusted = true, c_commits = true, c_window = true, c_limits = true, c_check = true, c_ask = true }
local TEXT_ROWS: { [string]: boolean } = { name = true, prompt = true, when = true, folder = true, on_pattern = true, c_paths = true, c_script = true, c_ask_prompt = true }
-- Text rows edited in the multi-line overlay editor (Enter adds a line, ctrl+Enter finishes). The overlay sits at the
-- top of the page, so only rows near the top may use it.
local MULTI_ROWS: { [string]: boolean } = { prompt = true }
local MENU_ROWS: { [string]: boolean } = { catch_up = true, approval = true, stop = true, on_event = true, on_job = true, on_outcome = true }
-- The On event rows, shown instead of the schedule's while When is On event.
local ON_ROWS: { [string]: boolean } = { on_event = true, on_job = true, on_pattern = true, on_outcome = true, on_long = true, on_scope = true }
-- Validation field -> form row, for the fields that don't share their row's name.
local ERROR_ROW: { [string]: string } = {
	cwd = "folder",
	max_runtime_s = "stop",
	["only_when.branch"] = "c_branch",
	["only_when.folders"] = "c_paths",
	["only_when.days"] = "c_days",
	["only_when.hours"] = "c_to",
	["only_when.limits"] = "c_runs",
	["only_when.script"] = "c_script",
	["only_when.ask"] = "c_ask_prompt",
	["only_when.ask_role"] = "c_ask_role",
	untrusted_project = "untrusted",
	notify_results = "notify",
	on = "trigger",
	["on.event"] = "on_event",
	["on.job"] = "on_job",
	["on.pattern"] = "on_pattern",
	["on.outcome"] = "on_outcome",
	["on.min_ms"] = "on_long",
	["on.scope"] = "on_scope",
}

local function error_row(field: string): string
	return ERROR_ROW[field] or field
end

-- Stands for "this folder's current branch" in the branch picker.
F.CURRENT_BRANCH = "__current__"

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

function F.dirty(form: Form): boolean
	sync_draft(form)
	local now = snapshot_of(form)
	for k, v in form.orig do
		if now[k] ~= v then
			return true
		end
	end
	return false
end

function F.new(seed: Seed, id: string?, title: string): Form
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

-- The id of the job named `name` (any case), nil when there is none.
local function job_by_name(name: string): string?
	local want = string.lower(C.trim(name))
	for _, j in jobs.list() do
		if string.lower((j :: any).name) == want then
			return (j :: any).id
		end
	end
	return nil
end

-- Event phrasing parsed by schedule.parse_event as a seed's `on`, its job name resolved; the second value is the
-- name when no job has it.
local function parsed_on(parsed: any): ({ [string]: any }, string?)
	local on: { [string]: any } = table.clone(parsed.on)
	local missing: string? = nil
	if type(parsed.job_name) == "string" then
		on.job = job_by_name(parsed.job_name)
		if on.job == nil then
			missing = parsed.job_name
		end
	end
	return on, missing
end

-- The form's event trigger as the job's `on`.
function F.on_input(form: Form): { [string]: any }
	local ev = form.on_event
	local on: { [string]: any } = { event = ev }
	if ev == "job" then
		on.job = if form.on_job ~= "" then form.on_job else nil
	else
		on.scope = form.on_scope
	end
	if ev ~= "agent_needs_you" then
		on.outcome = form.on_outcome
	end
	if ev == "command" then
		on.pattern = C.trim(form.on_pattern.text)
		if form.on_long > 0 then
			on.min_ms = math.floor(form.on_long * 60000 + 0.5)
		end
	end
	on.cooldown_s = form.on_cooldown_s
	return on
end

-- The job's name by id for the event sentence.
local function name_of(id: string): string?
	local j: any = jobs.get(id)
	return if j ~= nil then j.name else nil
end

-- The form's event trigger as a sentence ("When `npm test` fails in ~/app").
function F.sentence(form: Form): string
	local folder = expand(form.folder.text)
	return trigger_text.describe(F.on_input(form), name_of, if folder ~= "" then C.tilde(folder) else nil)
end

local function default_for(form: Form, row: string): any
	local d = defaults()
	if row == "role" then
		return (type(d.role) == "string" and d.role) or "default"
	elseif row == "catch_up" then
		return (type(d.catch_up) == "string" and d.catch_up) or "within"
	elseif row == "approval" then
		return (type(d.approval) == "string" and d.approval) or "yolo"
	elseif row == "stop" then
		return (type(d.max_runtime_s) == "number" and d.max_runtime_s) or const.MAXRUN_DEFAULT_S
	end
	return true
end

-- Folder checks and roles ----------------------------------------------------------------------

-- Reads the roles of the form's folder (cached by the runner) when the folder changed.
function F.refresh_roles(state: State)
	local form = state.form
	if form == nil then
		return
	end
	local cwd = expand(form.folder.text)
	if cwd == "" or string.sub(cwd, 1, 1) ~= "/" or cwd:find("%c") ~= nil then
		form.roles_for = nil
		form.roles = nil
		form.roles_err = nil
		return
	end
	if form.roles_for == cwd then
		return
	end
	form.roles_for = cwd
	form.roles = nil
	form.roles_err = nil
	runner.roles(cwd, function(list, err)
		if state.form ~= form or form.roles_for ~= cwd then
			return
		end
		if list ~= nil then
			form.roles = list
			form.roles_err = nil
		else
			form.roles = nil
			form.roles_err = err or "Couldn't read your omp roles."
		end
		C.render(state)
	end)
end

-- Reads the branches of the form's folder when the Only when page is shown and the folder changed (or the last read failed).
function F.refresh_branches(state: State)
	local form = state.form
	if form == nil or form.page ~= "only_when" then
		return
	end
	local cwd = expand(form.folder.text)
	if cwd == "" or string.sub(cwd, 1, 1) ~= "/" or cwd:find("%c") ~= nil then
		form.branches_for = nil
		form.branches = nil
		form.branches_err = nil
		return
	end
	if form.branches_for == cwd and form.branches_err == nil then
		return
	end
	form.branches_for = cwd
	form.branches = nil
	form.branches_err = nil
	runner.branches(cwd, function(list, err)
		if state.form ~= form or form.branches_for ~= cwd then
			return
		end
		if list ~= nil then
			form.branches = list
			form.branches_err = nil
		else
			form.branches = nil
			form.branches_err = err or "Couldn't list this folder's branches."
		end
		C.render(state)
	end)
end

-- Checks the folder exists (async, `/bin/test -d`); `cb(ok)` runs unless the form was closed.
local function check_folder(state: State, cb: ((boolean) -> ())?)
	local form = state.form
	if form == nil then
		return
	end
	local path = expand(form.folder.text)
	if path == "" or string.sub(path, 1, 1) ~= "/" or path:find("%c") ~= nil then
		return
	end
	if form.folder_ok ~= nil and form.folder_ok.path == path then
		if cb ~= nil then
			cb(form.folder_ok.ok)
		end
		return
	end
	local started, err = pcall(function()
		tern.process.run({ "/bin/test", "-d", path }, { timeout_ms = 3000 }, function(res)
			if state.form ~= form then
				return
			end
			local ok = res.status == 0
			form.folder_ok = { path = path, ok = ok }
			if cb ~= nil then
				cb(ok)
			end
			C.render(state)
		end)
	end)
	if not started then
		tern.log.warn("tern-agent-scheduler: folder check failed to start", tostring(err))
		form.folder_ok = { path = path, ok = true }
		if cb ~= nil then
			cb(true)
		end
	end
end

-- Validation -------------------------------------------------------------------------------------

-- The conditions the Only when page has switched on, as the structured input (always present, so Save clears the rest).
function F.only_when_input(form: Form): conditions.Input
	local input: any = {}
	if form.c_commits then
		local folders: { string } = {}
		for word in string.gmatch(form.c_paths.text, "%S+") do
			table.insert(folders, word)
		end
		input.commits = { branch = if form.c_branch ~= "" then form.c_branch else nil, folders = if #folders > 0 then folders else nil }
	end
	if form.c_window then
		input.window = { days = sorted_days(form.c_days), from = form.c_from, to = form.c_to, outside = form.c_outside }
	end
	if form.c_limits then
		input.limits = { runs = form.c_runs, usd = form.c_usd, per = form.c_per }
	end
	if form.c_check then
		input.check = { path = C.trim(form.c_script.text) }
	end
	if form.c_ask then
		input.ask = { prompt = form.c_ask_prompt.text, role = form.c_ask_role }
	end
	return input
end

function F.input(form: Form): validate.JobInput
	local home = C.home()
	local cwd = expand(form.folder.text)
	local event = form.trigger == "event"
	return {
		name = form.name.text,
		prompt = form.prompt.text,
		-- An event job has no schedule; switching an edited event job back to a schedule clears its trigger.
		when = if event then nil else form.when.text,
		on = if event then F.on_input(form) elseif form.id ~= nil and form.orig.trigger == "event" then false else nil,
		role = form.role,
		cwd = form.folder.text,
		approval = form.approval,
		max_runtime_s = form.stop_s,
		enabled = form.enabled,
		only_when = F.only_when_input(form),
		quiet_ok = form.quiet_ok,
		notify_results = form.notify_results,
		catch_up = form.catch_up,
		catch_up_window_s = form.catch_up_window_s,
		allow_home = home ~= "" and cwd == validate.strip_slashes(home),
		max_cost = form.max_cost or false,
		untrusted_project = form.untrusted,
	}
end

-- Errors by row id; the row ids are the form's (`folder` for the cwd, `stop` for the time limit).
function F.errors(state: State): { [string]: string }
	local form = state.form :: Form
	local _, errs = validate.job(F.input(form), {
		jobs = jobs.list(),
		self_id = form.id,
		now = C.now(),
		home = C.home(),
		creating = form.id == nil,
	})
	local out: { [string]: string } = {}
	for field, msg in errs do
		local row = error_row(field)
		out[row] = msg
	end
	for field, msg in form.extra do
		local row = error_row(field)
		if out[row] == nil then
			out[row] = msg
		end
	end
	-- What the On event rows need, in the form's words; only the rows on show keep their errors.
	if form.trigger == "event" then
		out.when = nil
		if form.on_event == "job" then
			if form.on_job == "" then
				out.on_job = form.extra.on_job or "Pick the job it follows."
			elseif jobs.get(form.on_job) == nil then
				out.on_job = "That job no longer exists. Pick the job it follows."
			else
				-- a new job can't close a loop yet: nothing follows it
				local loop = if form.id ~= nil then validate.trigger_loop(jobs.list(), form.id, form.name.text, F.on_input(form)) else nil
				if loop ~= nil then
					out.on_job = "That would make a loop: " .. loop .. "."
					if out.trigger ~= nil and string.find(out.trigger, loop, 1, true) ~= nil then
						out.trigger = nil
					end
				end
			end
		elseif form.on_event == "command" and C.trim(form.on_pattern.text) == "" then
			out.on_pattern = "Type a command pattern."
		end
	else
		out.trigger = nil
		for row in ON_ROWS do
			out[row] = nil
		end
	end
	local fok = form.folder_ok
	if out.folder == nil and fok ~= nil and not fok.ok and fok.path == expand(form.folder.text) then
		out.folder = string.format("%s doesn't exist or can't be opened.", C.tilde(fok.path))
	end
	if out.role == nil and form.role ~= "default" and form.roles ~= nil and #form.roles > 0 and table.find(form.roles, form.role) == nil then
		local names: { string } = {}
		for _, r in form.roles do
			table.insert(names, "@" .. r)
		end
		out.role = string.format("No role @%s here. Roles: %s", form.role, table.concat(names, ", "))
	end
	return out
end

local function shown(form: Form, row: string): boolean
	return form.touched[row] == true or form.submitted or (C_ROWS[row] == true and form.touched.cond == true)
end

-- The rows with an error that should be shown, in form order.
local function failing(state: State, errs: { [string]: string }): { string }
	local form = state.form :: Form
	local out: { string } = {}
	for _, row in ROW_ORDER do
		if errs[row] ~= nil and shown(form, row) then
			table.insert(out, row)
		end
	end
	return out
end

-- Schedule preview ---------------------------------------------------------------------------------

local function interval_text(secs: number): string
	if secs % 3600 == 0 then
		return string.format("Every %dh", secs // 3600)
	end
	return string.format("Every %dm", secs // 60)
end

local function next_pair(ups: { number }, now: number): string
	local parts: { string } = {}
	if ups[1] ~= nil then
		table.insert(parts, string.format("next %s (%s)", C.abs(ups[1]), C.in_text(ups[1], now)))
	end
	if ups[2] ~= nil then
		local more: { string } = { C.abs(ups[2]) }
		if ups[3] ~= nil then
			table.insert(more, C.abs(ups[3]))
		end
		table.insert(parts, "then " .. table.concat(more, " · "))
	end
	return table.concat(parts, " · ")
end

-- The hint under the When row: reading, next dates, time zone. Empty when the input doesn't parse.
function F.preview(form: Form): string
	local now = C.now()
	local text = C.trim(form.when.text)
	if text == "" then
		return "For example weekdays 9am, every 2h, in 30m, or a cron like 0 9 * * 1-5."
	end
	local rec = schedule.parse(text, now)
	if rec == nil then
		return if schedule.parse_event(text) ~= nil then "An event, not a schedule: Enter turns When to On event." else ""
	end
	local tz = timefmt.date("%Z", now)
	if rec.kind == "manual" then
		return "Manual only · runs when you press " .. K.word("manager-run-now", "Run now") .. ". Never on a schedule."
	elseif rec.kind == "once" then
		local at: number = rec.run_at or now
		return string.format("Once · %s (%s) · runs one time, then stays here as finished · %s", C.abs(at), C.in_text(at, now), tz)
	elseif rec.kind == "interval" then
		local secs: number = rec.secs or 0
		local anchor = now - now % 60
		local ups: { number } = {}
		local t = now
		for _ = 1, 3 do
			t = cron.next_interval(anchor, secs, t)
			table.insert(ups, t)
		end
		return string.format("%s · %s · %s", interval_text(secs), next_pair(ups, now), tz)
	end
	local spec = cron.parse(rec.expr)
	if spec == nil then
		return ""
	end
	local reading = cron.describe(spec)
	local lead = if string.match(text, "^[%d%*@]") then "Reads as: " .. reading else reading
	local ups = cron.upcoming(spec, 3, now, 3000)
	return string.format("%s · %s · %s", lead, next_pair(ups, now), tz)
end

local function only_when_on(form: Form): boolean
	return form.c_commits or form.c_window or form.c_limits or form.c_check or form.c_ask
end

-- The hint under the Only when row on the Job page: what the switched-on conditions read as.
function F.only_when_summary(form: Form): string
	if not only_when_on(form) then
		return if form.trigger == "event" then "Always runs on the event." else "Always runs when due."
	end
	local list = conditions.build(F.only_when_input(form))
	if list == nil then
		return "Some conditions need fixing."
	end
	local text = conditions.describe(list)
	return string.upper(string.sub(text, 1, 1)) .. string.sub(text, 2)
end

-- Rows -------------------------------------------------------------------------------------------

local function summary_line(text: string): string
	-- First meaningful lines as plain text: Markdown heading marks dropped, up to two lines joined.
	local lines: { string } = {}
	local more = false
	for line in string.gmatch(text, "[^\r\n]+") do
		line = C.trim((string.gsub(string.gsub(line, "^%s*#+%s*", ""), "%s+#+%s*$", "")))
		if line ~= "" then
			if #lines >= 2 then
				more = true
				break
			end
			table.insert(lines, line)
		end
	end
	local first = table.concat(lines, " · ")
	local clipped = if (utf8.len(first) or #first) > 90 then string.sub(first, 1, utf8.offset(first, 90) or 90) .. "…" else first
	if more and clipped == first then
		clipped ..= " …"
	end
	return clipped
end

-- Stepper labels for a number row: 0 reads "No limit"; a seeded value off the list is added.
local function number_control(base: { number }, current: number?, label: (number) -> string): { [string]: any }
	local nums = table.clone(base)
	if current ~= nil and table.find(nums, current) == nil then
		table.insert(nums, current)
		table.sort(nums)
	end
	local labels: { [string]: string } = { ["0"] = "No limit" }
	for _, n in nums do
		labels[tostring(n)] = label(n)
	end
	return { k = "number", value = current or 0, min = 0, max = nums[#nums], labels = labels }
end

local function money_label(n: number): string
	return validate.usd(n)
end

-- The warning on the spend cap or untrusted row while it's on and the omp found is too old for its flag.
local function omp_too_old(form: Form, row: string): string?
	local on: { [string]: any } = if row == "max_cost" then { max_cost = form.max_cost } else { untrusted_project = form.untrusted }
	local f = bins.found()
	if f.omp == nil then
		return nil
	end
	local need = bins.lacks({ omp_version = f.omp_version } :: any, on)
	if need == nil then
		return nil
	end
	return string.format("Needs omp %s or later; runs won't start until you update omp.", need)
end

function F.time_label(row: string, m: number): string
	return if row == "c_to" and m == 1440 then "Midnight" else conditions.hhmm(m)
end

-- The half-hour picks of the From / Until picker (From 00:00..23:30, Until 00:30..24:00), plus an off-grid value
-- the form already holds (seeded from Carly).
function F.time_entries(form: Form, row: string): { { id: string, label: string } }
	local lo, hi = if row == "c_to" then 30 else 0, if row == "c_to" then 1440 else 1410
	local current = if row == "c_to" then form.c_to else form.c_from
	local mins: { number } = {}
	for m = lo, hi, 30 do
		table.insert(mins, m)
	end
	if table.find(mins, current) == nil then
		table.insert(mins, current)
		table.sort(mins)
	end
	local out: { { id: string, label: string } } = {}
	for _, m in mins do
		table.insert(out, { id = tostring(m), label = F.time_label(row, m) })
	end
	return out
end

-- The "Right now" row under a condition's switch once Check now has answered; nil before that.
local function now_row(form: Form, row_id: string, kind: string): P.Row?
	local v: any = form.verdict
	if v == nil or type(v.results) ~= "table" then
		return nil
	end
	for _, r in v.results do
		if r.type == kind then
			local hint: string? = nil
			local warning: string? = nil
			if r.result == "pass" then
				hint = "✓ " .. tostring(r.text)
			elseif r.result == "fail" then
				hint = "✗ " .. tostring(r.text)
			elseif r.result == "error" then
				warning = "⚠ " .. tostring(r.text)
			else
				hint = "Not checked: an earlier condition said no."
			end
			return { id = row_id, label = "Right now", hint = hint, warning = warning, control = { k = "action", act = "c_now", label = "Check again" } }
		end
	end
	return nil
end

-- The rows of the Only when page: one section per condition, each with its switch first.
local function only_when_sections(state: State, errs: { [string]: string }?): { P.Section }
	local form = state.form :: Form
	local errors: { [string]: string } = errs or {}
	local function warn(row: string): string?
		return if shown(form, row) then errors[row] else nil
	end

	local now_hint: string
	local v: any = form.verdict
	if form.checking == true then
		now_hint = "Checking…"
	elseif not only_when_on(form) then
		now_hint = "Nothing to check: this job always runs when due."
	elseif v ~= nil then
		now_hint = if v.ok == true then "A run would start now." else "A run would not start now: " .. tostring(v.text or "a condition said no") .. "."
	else
		now_hint = "Check runs every condition that's on, without starting anything." .. (if form.c_ask then " The AI check costs one model call." else "")
	end

	local branch_hint = "Enter picks one."
	if form.branches_for == nil then
		branch_hint = "Pick the job's folder on the Job page to list its branches."
	elseif form.branches ~= nil then
		branch_hint = string.format("%d %s in this folder.", #form.branches, if #form.branches == 1 then "branch" else "branches")
	elseif form.branches_err == nil then
		branch_hint = "Reading branches…"
	end
	local branch_warning = warn("c_branch")
	if branch_warning == nil and form.c_commits then
		branch_warning = form.branches_err
	end

	local days_values: { string } = {}
	for _, d in sorted_days(form.c_days) do
		table.insert(days_values, tostring(d))
	end
	local days_options: { any } = {}
	for i, d in DAY_ORDER do
		table.insert(days_options, { value = tostring(d), label = DAY_NAMES[i] })
	end
	local function time_control(row: string, m: number): { [string]: any }
		return { k = "choice", style = "menu", mono = true, value = tostring(m), options = { { value = tostring(m), label = F.time_label(row, m) } } }
	end

	local sections: { P.Section } = {
		{
			id = "now",
			title = nil,
			rows = {
				{
					id = "c_now",
					label = ROW_LABEL.c_now,
					hint = now_hint,
					control = if only_when_on(form) then { k = "action", act = "c_now", label = "Check now" } else { k = "keys", keys = C.arr({}) },
				},
			},
		},
		{
			id = "commits",
			title = "New commits",
			rows = {
				{
					id = "c_commits",
					label = ROW_LABEL.c_commits,
					hint = "Wait for new commits since the last successful run.",
					warning = warn("c_commits"),
					control = { k = "switch", on = form.c_commits },
				},
				{
					id = "c_branch",
					label = ROW_LABEL.c_branch,
					hint = "The first check records the branch and waits. Later runs give the agent the new commits. " .. branch_hint,
					warning = branch_warning,
					control = {
						k = "choice",
						style = "menu",
						value = form.c_branch,
						options = { { value = form.c_branch, label = if form.c_branch == "" then "This folder's current branch" else form.c_branch } },
					},
				},
				{
					id = "c_paths",
					label = ROW_LABEL.c_paths,
					hint = "Space-separated, inside the job's folder, e.g. src docs.",
					warning = warn("c_paths"),
					control = { k = "text", value = form.c_paths.text, placeholder = "Any folder", mono = true },
				},
			},
		},
		{
			id = "time",
			title = "Time",
			rows = {
				{
					id = "c_window",
					label = ROW_LABEL.c_window,
					hint = "Uses your " .. platform.machine() .. "'s local time.",
					warning = warn("c_window"),
					control = { k = "switch", on = form.c_window },
				},
				{
					id = "c_days",
					label = ROW_LABEL.c_days,
					warning = warn("c_days"),
					control = { k = "multi", values = days_values, options = days_options },
				},
				{
					id = "c_from",
					label = ROW_LABEL.c_from,
					warning = warn("c_from"),
					control = time_control("c_from", form.c_from),
				},
				{
					id = "c_to",
					label = ROW_LABEL.c_to,
					warning = warn("c_to"),
					control = time_control("c_to", form.c_to),
				},
				{
					id = "c_outside",
					label = ROW_LABEL.c_outside,
					warning = warn("c_outside"),
					control = {
						k = "choice",
						style = "segmented",
						value = if form.c_outside then "outside" else "inside",
						options = { { value = "inside", label = "When it may run" }, { value = "outside", label = "Quiet hours" } },
					},
				},
			},
		},
		{
			id = "limits",
			title = "Limits",
			rows = {
				{
					id = "c_limits",
					label = ROW_LABEL.c_limits,
					hint = "Cap this job's runs or spending per day or week.",
					warning = warn("c_limits"),
					control = { k = "switch", on = form.c_limits },
				},
				{
					id = "c_runs",
					label = ROW_LABEL.c_runs,
					hint = "Counts since midnight, or Monday for weekly limits. Test runs don't count.",
					warning = warn("c_runs"),
					control = number_control({ 1, 2, 3, 4, 5, 6, 8, 10, 12, 24 }, form.c_runs, function(n: number): string
						return if n == 1 then "1 run" else string.format("%d runs", n)
					end),
				},
				{
					id = "c_usd",
					label = ROW_LABEL.c_usd,
					hint = "Unknown costs use this job's typical cost.",
					warning = warn("c_usd"),
					control = number_control({ 0.5, 1, 2, 3, 5, 10, 20, 50 }, form.c_usd, money_label),
				},
				{
					id = "c_per",
					label = ROW_LABEL.c_per,
					warning = warn("c_per"),
					control = {
						k = "choice",
						style = "segmented",
						value = form.c_per,
						options = { { value = "day", label = "Day" }, { value = "week", label = "Week" } },
					},
				},
			},
		},
		{
			id = "check",
			title = "Your own check",
			rows = {
				{
					id = "c_check",
					label = ROW_LABEL.c_check,
					hint = "Run your script to decide whether there is work to do.",
					warning = warn("c_check"),
					control = { k = "switch", on = form.c_check },
				},
				{
					id = "c_script",
					label = ROW_LABEL.c_script,
					hint = "Runs in the job's folder with a run JSON file as its argument (30 s limit). Exit 0 runs; 1 skips; other exits block and notify you. Print REASON: for history, CONTEXT: for the agent, or CURSOR: for the next check. Saving approves this script; changes block runs until you save again.",
					warning = warn("c_script"),
					control = { k = "text", value = form.c_script.text, placeholder = "./scripts/has-work.sh", mono = true },
				},
			},
		},
		{
			id = "ask",
			title = "Ask an AI",
			rows = {
				{
					id = "c_ask",
					label = ROW_LABEL.c_ask,
					hint = "Ask a model after the other conditions pass.",
					warning = warn("c_ask"),
					control = { k = "switch", on = form.c_ask },
				},
				{
					id = "c_ask_prompt",
					label = ROW_LABEL.c_ask_prompt,
					hint = "Ask a yes/no question. The model sees the job, last run and other conditions' results, and can read the job's folder. Each check costs one model call, counted toward Limits.",
					warning = warn("c_ask_prompt"),
					control = { k = "text", value = summary_line(form.c_ask_prompt.text), placeholder = "Run only if there are open pull requests that need a review." },
				},
				{
					id = "c_ask_role",
					label = ROW_LABEL.c_ask_role,
					hint = "A small, fast model is usually enough.",
					warning = warn("c_ask_role"),
					changed = form.c_ask_role ~= "smol",
					defaultLabel = "@smol",
					control = { k = "choice", value = form.c_ask_role, options = { { value = form.c_ask_role, label = "@" .. form.c_ask_role } }, style = "menu" },
				},
			},
		},
	}
	-- After a Check now, each switched-on condition gets its own "Right now" row right after its switch.
	local NOW_FOR = { c_commits = { "c_commits_now", "commits" }, c_window = { "c_window_now", "window" }, c_limits = { "c_limits_now", "budget" }, c_check = { "c_check_now", "check" }, c_ask = { "c_ask_now", "ask" } }
	for _, sec in sections do
		local toggle = sec.rows[1]
		if toggle.control.k == "switch" and not toggle.control.on then
			-- Hide dependents, not their draft values. Navigation uses this same row set.
			sec.rows = { toggle }
		end
		for i, r in sec.rows do
			local nf = NOW_FOR[r.id]
			if nf ~= nil and r.control.on == true then
				local nr = now_row(form, nf[1], nf[2])
				if nr ~= nil then
					table.insert(sec.rows, i + 1, nr)
				end
				break
			end
		end
	end
	return sections
end

-- The On event rows: Event, what it matches (the job it follows, or the command and its result, or the agent's
-- result) and Where (not for After a job, which is the other job's business).
local function event_rows(form: Form, warn: (string) -> string?): { P.Row }
	local ev = form.on_event
	local event_options: { any } = {}
	for _, e in trigger_text.EVENTS do
		table.insert(event_options, { value = e, label = trigger_text.EVENT_LABEL[e] })
	end
	local cooldown = trigger_text.minutes((form.on_cooldown_s or 300) * 1000)
	local rows: { P.Row } = {
		{
			id = "on_event",
			label = ROW_LABEL.on_event,
			hint = string.format(
				"Events that happen while Tern isn't running are lost; nothing catches up. After a run starts, more events are skipped for %s.",
				cooldown
			),
			warning = warn("on_event"),
			control = { k = "choice", value = ev, options = event_options, style = "menu" },
		},
	}
	if ev == "job" then
		local others: { any } = {}
		for _, j in jobs.list() do
			local job: any = j
			if job.id ~= form.id then
				table.insert(others, { value = job.id, label = job.name })
			end
		end
		table.sort(others, function(a: any, b: any)
			return string.lower(a.label) < string.lower(b.label)
		end)
		if form.on_job ~= "" and jobs.get(form.on_job) == nil then
			table.insert(others, 1, { value = form.on_job, label = "A deleted job" })
		end
		local options: { any } = if form.on_job == "" then { { value = "", label = "Pick a job" } } else {}
		for _, o in others do
			table.insert(options, o)
		end
		table.insert(rows, {
			id = "on_job",
			label = ROW_LABEL.on_job,
			hint = if #others == 0 then "Make the job it follows first." else "Runs after this job's runs.",
			warning = warn("on_job"),
			control = { k = "choice", value = form.on_job, options = options, style = "menu" },
		})
	elseif ev == "command" then
		table.insert(rows, {
			id = "on_pattern",
			label = ROW_LABEL.on_pattern,
			hint = "Matched against the whole command line; * matches anything, as in pytest*. Needs Tern's shell integration in that pane.",
			warning = warn("on_pattern"),
			control = { k = "text", value = form.on_pattern.text, placeholder = "npm test", mono = true },
		})
	end
	local outcomes: { string }? = trigger_text.OUTCOMES[ev]
	if outcomes ~= nil then
		local labels: { [string]: string } = trigger_text.OUTCOME_LABEL[ev]
		local options: { any } = {}
		for _, o in outcomes do
			table.insert(options, { value = o, label = labels[o] })
		end
		table.insert(rows, {
			id = "on_outcome",
			label = ROW_LABEL.on_outcome,
			hint = if ev == "job"
				then "Reports something means it finished and wasn't quiet."
				elseif ev == "command" then "Succeeds means it exited with status 0."
				else "Error means the agent stopped on an error.",
			warning = warn("on_outcome"),
			control = { k = "choice", value = form.on_outcome, options = options, style = "menu" },
		})
	end
	if ev == "command" then
		local num = number_control({ 1, 2, 5, 10, 15, 30, 60 }, if form.on_long > 0 then form.on_long else nil, function(n: number): string
			return trigger_text.minutes(n * 60000)
		end)
		num.labels["0"] = "Any time"
		table.insert(rows, {
			id = "on_long",
			label = ROW_LABEL.on_long,
			hint = "Only commands that ran this long.",
			warning = warn("on_long"),
			changed = form.on_long > 0,
			defaultLabel = "Any time",
			control = num,
		})
	end
	if ev ~= "job" then
		table.insert(rows, {
			id = "on_scope",
			label = ROW_LABEL.on_scope,
			hint = if form.on_scope == "anywhere" then "Any folder on this computer." else "The job's folder and the folders below it.",
			warning = warn("on_scope"),
			control = {
				k = "choice",
				style = "segmented",
				value = form.on_scope,
				options = { { value = "folder", label = "This folder" }, { value = "anywhere", label = "Anywhere" } },
			},
		})
	end
	return rows
end

-- The form's rows. `errs` are the current errors (F.errors); nil builds the structure only (ids, options), which is
-- all the key handlers need, so they skip validation and the schedule preview.
function F.sections(state: State, errs: { [string]: string }?): { P.Section }
	local form = state.form :: Form
	if form.page == "only_when" then
		return only_when_sections(state, errs)
	end
	local light = errs == nil
	local errors: { [string]: string } = errs or {}
	local function warn(row: string): string?
		return if shown(form, row) then errors[row] else nil
	end

	local when_hint = if light then "" else F.preview(form)
	local cond_warning: string? = nil
	for _, row in ROW_ORDER do
		if C_ROWS[row] and warn(row) ~= nil then
			cond_warning = "Fix the conditions on the Only when page."
			break
		end
	end
	local prompt_hint = "Enter to edit · ctrl+o to open as a file. Say how to handle unclear instructions while you’re away."
	if #form.prompt.text > 4000 then
		prompt_hint = string.format("%d characters · long prompts read better as a file (ctrl+o)", #form.prompt.text)
	end

	local folder_path = expand(form.folder.text)
	local folder_warning = warn("folder")
	local folder_hint: string? = "Runs start in this folder. Enter to edit the path."
	if folder_warning == nil and folder_path ~= "" and C.home() ~= "" and folder_path == validate.strip_slashes(C.home()) then
		folder_warning = validate.HOME_COPY
	end

	local role_hint = "Resolved each time the job runs."
	if form.roles_for ~= nil then
		if form.roles ~= nil then
			role_hint = string.format("%d roles in this folder. Enter picks one. Resolved each time the job runs.", #form.roles)
		elseif form.roles_err ~= nil then
			role_hint = "Couldn't read your omp roles. Jobs still run, but role names aren't checked first."
		else
			role_hint = "Reading your omp roles…"
		end
	end

	local catch_options: { any } = {}
	for _, o in C.CATCH_UPS do
		table.insert(catch_options, { value = o.value, label = if o.value == "within" then (string.gsub(C.catch_up_label("within", window_s(form)), "when you're back, ", "")) else o.label })
	end
	local approval_options: { any } = {}
	for _, o in C.APPROVALS do
		table.insert(approval_options, { value = o.value, label = o.label, detail = o.detail })
	end
	local stop_options: { any } = {}
	local stop_known = false
	for _, o in C.STOPS do
		if o.s == form.stop_s then
			stop_known = true
		end
	end
	if not stop_known then
		table.insert(stop_options, { value = tostring(form.stop_s), label = C.stop_label(form.stop_s) })
	end
	for _, o in C.STOPS do
		table.insert(stop_options, { value = tostring(o.s), label = o.label })
	end
	local role_options: { any } = { { value = form.role, label = "@" .. form.role } }

	local approval_hint: string?
	local approval_warning: string? = warn("approval")
	if form.approval == "yolo" then
		approval_warning = approval_warning or C.HANDS_OFF_WARNING
	elseif form.approval == "write" then
		approval_hint = "If a run stops to ask, it shows up under Needs you. Use Save & run now to see what it asks for."
	else
		approval_hint = "Every edit and command waits for you; those runs show up under Needs you."
	end

	local job_rows: { P.Row } = {
		{
			id = "name",
			label = ROW_LABEL.name,
			warning = warn("name"),
			control = { k = "text", value = form.name.text, placeholder = "e.g. daily-review" },
		},
		{
			id = "prompt",
			label = ROW_LABEL.prompt,
			hint = prompt_hint,
			warning = warn("prompt"),
			control = { k = "text", value = summary_line(form.prompt.text), placeholder = "What should the agent do?" },
		},
		{
			id = "trigger",
			label = ROW_LABEL.trigger,
			-- On event: the live sentence the rows below build.
			hint = if form.trigger == "event"
				then (if light then "" else F.sentence(form))
				else "On a schedule, or when a command, an agent or another job finishes.",
			warning = warn("trigger"),
			control = {
				k = "choice",
				style = "segmented",
				value = form.trigger,
				options = { { value = "schedule", label = "Schedule" }, { value = "event", label = "On event" } },
			},
		},
	}
	if form.trigger == "event" then
		for _, r in event_rows(form, warn) do
			table.insert(job_rows, r)
		end
	else
		table.insert(job_rows, {
			id = "when",
			label = ROW_LABEL.when,
			hint = if when_hint ~= "" then when_hint .. " · ctrl+p presets" else "ctrl+p presets",
			warning = warn("when"),
			control = { k = "text", value = form.when.text, placeholder = "weekdays 9am or when npm test fails", mono = true },
		})
	end
	local rest_rows: { P.Row } = {
		{
			id = "only_when",
			label = ROW_LABEL.only_when,
			hint = (if light then "" else F.only_when_summary(form)) .. " · Enter changes it",
			warning = cond_warning,
			control = { k = "action", act = "only_when", label = "Change…" },
		},
		{
			id = "catch_up",
			label = ROW_LABEL.catch_up,
			hint = "Missed means Tern wasn't running or your " .. platform.machine() .. " was asleep. Several misses count as one.",
			warning = warn("catch_up"),
			changed = form.catch_up ~= default_for(form, "catch_up"),
			defaultLabel = C.catch_up_label(default_for(form, "catch_up") :: string, window_s(form)),
			control = { k = "choice", value = form.catch_up, options = catch_options, style = "menu" },
		},
		{
			id = "folder",
			label = ROW_LABEL.folder,
			hint = folder_hint,
			warning = folder_warning,
			control = { k = "text", value = form.folder.text, placeholder = "Pick a project folder.", mono = true },
		},
		{
			id = "role",
			label = ROW_LABEL.role,
			hint = role_hint,
			warning = warn("role"),
			changed = form.role ~= default_for(form, "role"),
			defaultLabel = "@" .. (default_for(form, "role") :: string),
			control = { k = "choice", value = form.role, options = role_options, style = "menu" },
		},
	}
	for _, r in rest_rows do
		-- Missed runs are a schedule's: events while Tern isn't running are lost, nothing catches up.
		if not (r.id == "catch_up" and form.trigger == "event") then
			table.insert(job_rows, r)
		end
	end
	local safety_rows: { P.Row } = {
		{
			id = "approval",
			label = ROW_LABEL.approval,
			hint = approval_hint,
			warning = approval_warning,
			changed = form.approval ~= default_for(form, "approval"),
			defaultLabel = C.approval_label(default_for(form, "approval") :: string),
			control = { k = "choice", value = form.approval, options = approval_options, style = "menu" },
		},
		{
			id = "stop",
			label = ROW_LABEL.stop,
			hint = "The run is stopped, not paused, when time is up.",
			warning = warn("stop"),
			changed = form.stop_s ~= default_for(form, "stop"),
			defaultLabel = C.stop_label(default_for(form, "stop") :: number),
			control = { k = "choice", value = tostring(form.stop_s), options = stop_options, style = "menu", mono = true },
		},
		{
			id = "max_cost",
			label = ROW_LABEL.max_cost,
			hint = "The agent stops sending requests once a run has spent this. The request in flight can still go past it, and a single request can cost more than a small cap.",
			warning = warn("max_cost") or omp_too_old(form, "max_cost"),
			changed = form.max_cost ~= nil,
			defaultLabel = "No limit",
			control = number_control({ 0.5, 1, 2, 5, 10, 20 }, form.max_cost, money_label),
		},
		{
			id = "untrusted",
			label = ROW_LABEL.untrusted,
			hint = "For code you don't trust: runs skip the settings, prompts, extensions and language servers this folder gives omp. Your own omp settings still apply.",
			warning = warn("untrusted") or omp_too_old(form, "untrusted"),
			changed = form.untrusted,
			defaultLabel = "Off",
			control = { k = "switch", on = form.untrusted },
		},
	}
	local state_rows: { P.Row } = {
		{
			id = "active",
			label = ROW_LABEL.active,
			hint = "Off saves the job paused. You can still run it manually.",
			changed = not form.enabled,
			defaultLabel = "On",
			control = { k = "switch", on = form.enabled },
		},
	}
	local results_rows: { P.Row } = {
		{
			id = "quiet",
			label = ROW_LABEL.quiet,
			hint = "The agent can say it has nothing to report; those runs show as ✓ quiet and stay silent.",
			changed = form.quiet_ok,
			defaultLabel = "Off",
			control = { k = "switch", on = form.quiet_ok },
		},
		{
			-- One setting (notify_results); its label says what it does with Quiet as it is now.
			id = "notify",
			label = notify_label(form),
			hint = if form.quiet_ok
				then "A run that reports something sends a notification with its summary. Quiet runs stay silent."
				else "Each finished run sends a notification with its summary. Turn on Quiet when nothing to report to hear only about runs that report something.",
			changed = form.notify_results,
			defaultLabel = "Off",
			control = { k = "switch", on = form.notify_results },
		},
	}
	return {
		{ id = "job", title = "Job", rows = job_rows },
		{ id = "safety", title = "Safety", rows = safety_rows },
		{ id = "state", title = nil, rows = state_rows },
		{ id = "results", title = "Results", rows = results_rows },
	}
end

-- Editing helpers ------------------------------------------------------------------------------------

local function field_of(form: Form, row: string): textfield.Field?
	if row == "name" then
		return form.name
	elseif row == "prompt" then
		return form.prompt
	elseif row == "when" then
		return form.when
	elseif row == "c_paths" then
		return form.c_paths
	elseif row == "c_script" then
		return form.c_script
	elseif row == "c_ask_prompt" then
		return form.c_ask_prompt
	elseif row == "folder" then
		return form.folder
	elseif row == "on_pattern" then
		return form.on_pattern
	end
	return nil
end

-- Event phrasing typed in the Schedule row ("after nightly-tests fails", "when npm test fails"): When turns to On
-- event with the rows it produced; the Schedule text goes back to what it was.
local function use_event_text(form: Form, f: textfield.Field, initial: string): boolean
	local parsed = schedule.parse_event(f.text)
	if parsed == nil then
		return false
	end
	local on, missing = parsed_on(parsed)
	textfield.set(f, initial)
	form.trigger = "event"
	form.on_event = on.event
	form.on_outcome = if type(on.outcome) == "string" then on.outcome else trigger_text.default_outcome(on.event)
	form.on_job = if type(on.job) == "string" then on.job else ""
	if type(on.pattern) == "string" then
		textfield.set(form.on_pattern, on.pattern)
	end
	form.on_long = if type(on.min_ms) == "number" then on.min_ms / 60000 else 0
	form.on_scope = if on.scope == "anywhere" then "anywhere" else "folder"
	form.extra.on_job = if missing ~= nil then string.format("No job named %s. Pick the job it follows.", missing) else nil
	form.touched.trigger = true
	form.touched.on_job = missing ~= nil
	form.focus = "trigger"
	return true
end

local function set_focus(state: State, row: string?)
	local form = state.form :: Form
	form.focus = row
	-- A row on the other page (Save's first failing row) brings its page with it.
	if row ~= nil then
		local page = if C_ROWS[row] then "only_when" else "job"
		if page ~= form.page then
			form.page = page
			F.refresh_branches(state)
		end
	end
end

-- A Check now result stops applying as soon as anything it was based on changes.
local function clear_verdict(form: Form)
	form.verdict = nil
	form.checking = nil
	form.check_token = nil
end

-- A condition value changed: forget the last Check now, show its errors, drop its stale server errors.
local function cond_changed(form: Form)
	clear_verdict(form)
	form.touched.cond = true
	for row in C_ROWS do
		form.extra[row] = nil
	end
	form.extra["only_when.script"] = nil
	form.extra["only_when.ask"] = nil
	form.extra["only_when.ask_role"] = nil
end

local function switch_get(form: Form, row: string): boolean
	if row == "active" then
		return form.enabled
	elseif row == "quiet" then
		return form.quiet_ok
	elseif row == "notify" then
		return form.notify_results
	elseif row == "untrusted" then
		return form.untrusted
	elseif row == "c_commits" then
		return form.c_commits
	elseif row == "c_window" then
		return form.c_window
	elseif row == "c_limits" then
		return form.c_limits
	end
	if row == "c_ask" then
		return form.c_ask
	end
	return form.c_check
end

local function switch_set(state: State, row: string, on: boolean)
	local form = state.form :: Form
	if row == "active" then
		form.enabled = on
	elseif row == "quiet" then
		form.quiet_ok = on
	elseif row == "notify" then
		form.notify_results = on
	elseif row == "untrusted" then
		form.untrusted = on
		form.touched.untrusted = true
		form.extra.untrusted = nil
	else
		if row == "c_commits" then
			form.c_commits = on
		elseif row == "c_window" then
			form.c_window = on
		elseif row == "c_limits" then
			form.c_limits = on
		elseif row == "c_check" then
			form.c_check = on
		elseif row == "c_ask" then
			form.c_ask = on
		end
		cond_changed(form)
	end
end

local function start_edit(state: State, row: string)
	local form = state.form :: Form
	local f = field_of(form, row)
	if f == nil then
		return
	end
	if row == "prompt" then
		-- Adopt the draft file if it was edited there.
		sync_draft(form)
	end
	form.focus = row
	form.menu = nil
	form.editing = { row = row, initial = f.text }
	-- The view's editor card focuses the field (C.follow_field); undo starts with this edit.
	textfield.forget(f)
end

-- The untouched seed shows selected in its editor (Tern's `anchor`), as typing replaces it.
local function seed_selected(form: Form, row: string, f: textfield.Field): boolean
	return row == "when" and form.when_default ~= nil and f.text == form.when_default
end

-- The first change to a New job's untouched seeded Schedule: text typed after it replaces it, so "when npm test
-- fails" doesn't land after "weekdays 09:00". Any other change keeps the text and ends the seeding.
local function replace_default(form: Form, row: string, f: textfield.Field, before: string)
	local seeded = form.when_default
	if row ~= "when" or seeded == nil or f.text == before then
		return
	end
	form.when_default = nil
	if before == seeded and #f.text > #before and string.sub(f.text, 1, #before) == before then
		textfield.set(f, string.sub(f.text, #before + 1))
	end
end

local function stop_edit(state: State, revert: boolean)
	local form = state.form :: Form
	local e = form.editing
	if e == nil then
		return
	end
	form.esc_at = nil
	local f = field_of(form, e.row)
	if f ~= nil and revert then
		textfield.set(f, e.initial)
	end
	form.editing = nil
	if f ~= nil then
		textfield.forget(f)
	end
	if not revert and f ~= nil and f.text ~= e.initial then
		if e.row == "when" and use_event_text(form, f, e.initial) then
			return
		end
		form.touched[e.row] = true
		form.extra[e.row] = nil
		if C_ROWS[e.row] then
			cond_changed(form)
		end
		if e.row == "when" and form.was_done == true then
			-- A new time on a finished one-shot makes it active again (EN §6.6).
			form.enabled = true
		end
		if e.row == "folder" then
			form.folder_ok = nil
			form.extra.role = nil
			F.refresh_roles(state)
			clear_verdict(form)
			F.refresh_branches(state)
			check_folder(state, nil)
		end
	end
end

-- The value of the option a menu row currently shows (what its menu opens on).
local function menu_current(form: Form, row: string): string
	if row == "catch_up" then
		return form.catch_up
	elseif row == "approval" then
		return form.approval
	elseif row == "trigger" then
		return form.trigger
	elseif row == "on_event" then
		return form.on_event
	elseif row == "on_job" then
		return form.on_job
	elseif row == "on_outcome" then
		return form.on_outcome
	elseif row == "on_scope" then
		return form.on_scope
	end
	return tostring(form.stop_s)
end

-- Shows the other page (Escape on Only when goes back to Job); stops any edit or menu first.
local function switch_page(state: State, page: string)
	local form = state.form :: Form
	if page ~= "job" and page ~= "only_when" then
		return
	end
	if form.editing ~= nil then
		stop_edit(state, false)
	end
	form.menu = nil
	form.esc_at = nil
	if form.page == page then
		return
	end
	form.page = page
	form.focus = if page == "job" then "only_when" else "c_commits"
	F.refresh_branches(state)
end

local function apply_choice(state: State, row: string, value: string)
	local form = state.form :: Form
	if row == "catch_up" then
		form.catch_up = value
	elseif row == "approval" then
		form.approval = value
	elseif row == "stop" then
		form.stop_s = tonumber(value) or form.stop_s
	elseif row == "c_outside" then
		form.c_outside = value == "outside"
	elseif row == "c_runs" then
		local n = tonumber(value)
		form.c_runs = if n ~= nil and n > 0 then n else nil
	elseif row == "c_usd" then
		local n = tonumber(value)
		form.c_usd = if n ~= nil and n > 0 then n else nil
	elseif row == "max_cost" then
		local n = tonumber(value)
		form.max_cost = if n ~= nil and n > 0 then n else nil
	elseif row == "c_per" then
		form.c_per = if value == "week" then "week" else "day"
	elseif row == "trigger" then
		form.trigger = if value == "event" then "event" else "schedule"
	elseif row == "on_event" then
		if trigger_text.EVENT_LABEL[value] == nil then
			return
		end
		form.on_event = value
		-- the outcome carries over where the new event has it, else the new event's default
		if table.find(trigger_text.OUTCOMES[value] or {}, form.on_outcome) == nil then
			form.on_outcome = trigger_text.default_outcome(value)
		end
		for r in ON_ROWS do
			form.extra[r] = nil
		end
	elseif row == "on_job" then
		form.on_job = value
	elseif row == "on_outcome" then
		form.on_outcome = value
	elseif row == "on_scope" then
		form.on_scope = if value == "anywhere" then "anywhere" else "folder"
	elseif row == "on_long" then
		local n = tonumber(value)
		form.on_long = if n ~= nil and n > 0 then n else 0
	end
	form.touched[row] = true
	form.extra[row] = nil
	if C_ROWS[row] then
		cond_changed(form)
	end
end

local function choice_values(state: State, row: string): { string }
	for _, sec in F.sections(state) do
		for _, r in sec.rows do
			if r.id == row then
				return P.option_values(r.control)
			end
		end
	end
	return {}
end

-- Whether `row` shows as changed from its default (its Reset applies).
local function is_changed(state: State, row: string): boolean
	local r = P.find(F.sections(state), row)
	return r ~= nil and r.changed == true
end

local function reset_row(state: State, row: string)
	local form = state.form :: Form
	if row == "role" then
		form.role = default_for(form, "role") :: string
		form.touched.role = true
	elseif row == "catch_up" or row == "approval" then
		apply_choice(state, row, default_for(form, row) :: string)
	elseif row == "stop" then
		apply_choice(state, row, tostring(default_for(form, row)))
	elseif row == "max_cost" or row == "on_long" then
		apply_choice(state, row, "0")
	elseif row == "c_ask_role" then
		F.set_ask_role(state, "smol")
	elseif row == "active" then
		form.enabled = true
	elseif SWITCH_ROWS[row] then
		switch_set(state, row, false)
	end
end

function F.set_role(state: State, role: string)
	local form = state.form
	if form == nil then
		return
	end
	form.role = role
	form.touched.role = true
	form.extra.role = nil
end

function F.set_ask_role(state: State, role: string)
	local form = state.form
	if form == nil then
		return
	end
	form.c_ask_role = role
	form.touched.c_ask_role = true
	cond_changed(form)
	form.focus = "c_ask_role"
end

function F.set_when(state: State, phrase: string)
	local form = state.form
	if form == nil then
		return
	end
	textfield.set(form.when, phrase)
	form.trigger = "schedule"
	form.touched.when = true
	form.extra.when = nil
	if form.was_done == true then
		form.enabled = true
	end
	form.focus = "when"
end

function F.set_branch(state: State, branch: string)
	local form = state.form
	if form == nil then
		return
	end
	form.c_branch = branch
	form.touched.c_branch = true
	cond_changed(form)
	form.focus = "c_branch"
end

function F.set_time(state: State, row: string, minutes: number)
	local form = state.form
	if form == nil then
		return
	end
	if row == "c_to" then
		form.c_to = minutes
	else
		form.c_from = minutes
	end
	form.touched[row] = true
	cond_changed(form)
	form.focus = row
end

-- Applies a new selection of the Days chips; at least one day must stay on.
local function change_days(state: State, days: { number })
	local form = state.form :: Form
	local clean = sorted_days(days)
	if #clean == 0 then
		C.notice(state, "Pick at least one day.")
		return
	end
	form.c_days = clean
	form.touched.c_days = true
	cond_changed(form)
end

-- Flips one weekday (0 = Sunday .. 6 = Saturday) in the Days chips.
local function toggle_day(state: State, day: number)
	local form = state.form :: Form
	local days: { number } = {}
	local found = false
	for _, d in form.c_days do
		if d == day then
			found = true
		else
			table.insert(days, d)
		end
	end
	if not found then
		table.insert(days, day)
	end
	change_days(state, days)
end

-- Save -------------------------------------------------------------------------------------------------

local function close_form(state: State, select_job: string?)
	local form = state.form
	if form ~= nil and form.draft_path ~= nil then
		store.remove(form.draft_path)
	end
	state.form = nil
	state.mode = "list"
	state.sheet = nil
	state.armed = nil
	if select_job ~= nil then
		state.sel = { sec = "upcoming", key = select_job }
	end
	-- Opened from a job's Detail: go back to it (the new job after a duplicate was saved).
	local back: string? = if form ~= nil and form.return_to ~= nil then (select_job or form.return_to) else nil
	if back ~= nil and jobs.get(back) ~= nil then
		state.mode = "detail"
		state.detail = { job_id = back, sel = nil, expanded = nil }
	end
end

function F.cancel(state: State)
	close_form(state, nil)
end

-- Esc / Cancel: closes at once when nothing changed, else asks to confirm within 3 s (UX §4.10).
function F.request_cancel(state: State)
	local form = state.form
	if form == nil then
		return
	end
	if not F.dirty(form) or (form.esc_at ~= nil and tern.now() - form.esc_at < 3000) then
		F.cancel(state)
		return
	end
	form.esc_at = tern.now()
	tern.timer(3100, function()
		if state.form == form then
			C.render(state)
		end
	end)
end

local function next_text(job_id: string): string
	local job: any = jobs.get(job_id)
	if job ~= nil and type(job.on) == "table" then
		return trigger_text.describe(job.on, name_of, if job.cwd ~= "" then C.tilde(job.cwd) else nil)
	end
	local js: any = jobs.state(job_id)
	local nxt = if type(js) == "table" then js.next_run else nil
	if type(nxt) == "number" then
		return "Next " .. C.abs(nxt)
	end
	return "Manual only"
end

-- Dry-runs the conditions that are switched on without starting anything; the result shows on the Only when page.
local function check_now(state: State)
	local form = state.form
	if form == nil or form.checking == true then
		return
	end
	local list = conditions.build(F.only_when_input(form))
	if list == nil then
		form.submitted = true
		local errs = F.errors(state)
		for _, row in ROW_ORDER do
			if C_ROWS[row] and errs[row] ~= nil then
				set_focus(state, row)
				break
			end
		end
		return
	end
	local draft = {
		id = form.id or "_draft",
		name = form.name.text,
		cwd = expand(form.folder.text),
		conditions = list,
	}
	local token = {}
	form.check_token = token
	form.checking = true
	form.verdict = nil
	if NOW_ROWS[form.focus or ""] then
		form.focus = "c_now"
	end
	runner.check_draft(draft, function(v: any)
		if state.form ~= form or form.check_token ~= token then
			return
		end
		form.checking = false
		form.verdict = v
		C.render(state)
	end)
end

-- Reads the script check of the form and pins its hash, so a later edit of the script blocks runs until re-saved.
local function pin_checks(state: State, form: Form, cb: ({ [string]: string }) -> ())
	local acks: { [string]: string } = {}
	if not form.c_check then
		cb(acks)
		return
	end
	local path = C.trim(form.c_script.text)
	cond_eval.read_script(conditions.script_path(path, expand(form.folder.text), C.home()), function(text: string?, err_text: string?)
		if state.form ~= form then
			return
		end
		if text == nil then
			local msg = err_text or "couldn't read your check"
			form.busy = false
			form.submitted = true
			form.extra["only_when.script"] = string.upper(string.sub(msg, 1, 1)) .. string.sub(msg, 2) .. "."
			set_focus(state, "c_script")
			C.render(state)
			return
		end
		acks[path] = cond_eval.ack(text)
		cb(acks)
	end)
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

-- The snapshot_of keys whose values differ between `a` and `b`.
local function differing(a: { [string]: any }, b: { [string]: any }): { [string]: boolean }
	local out: { [string]: boolean } = {}
	for k, v in a do
		if b[k] ~= v then
			out[k] = true
		end
	end
	return out
end

-- The job input fields each form value (a snapshot_of key) saves; the c_ keys all save only_when.
local SAVE_FIELDS: { [string]: { string } } = {
	name = { "name" },
	when = { "when" },
	folder = { "cwd", "allow_home" },
	role = { "role" },
	catch_up = { "catch_up", "catch_up_window_s" },
	approval = { "approval" },
	stop_s = { "max_runtime_s" },
	enabled = { "enabled" },
	quiet_ok = { "quiet_ok" },
	notify_results = { "notify_results" },
	max_cost = { "max_cost" },
	untrusted = { "untrusted_project" },
	-- Schedule ↔ On event saves both: the new one, and the old one cleared.
	trigger = { "when", "on" },
	on_event = { "on" },
	on_job = { "on" },
	on_outcome = { "on" },
	on_pattern = { "on" },
	on_long = { "on" },
	on_scope = { "on" },
}

-- The fields of `full` the user changed in the form (`mine`), so a Save leaves fields changed elsewhere while the
-- form was open (Carly, the palette, another manager) as they are now.
local function changed_input(full: validate.JobInput, mine: { [string]: boolean }): validate.JobInput
	local src: any = full
	local out: any = {}
	for key in mine do
		local fields = SAVE_FIELDS[key]
		if fields == nil and string.sub(key, 1, 2) == "c_" then
			fields = { "only_when", "check_acks" }
		end
		for _, f in fields or {} do
			out[f] = src[f]
		end
	end
	return out
end

local CHANGED_BY: { [string]: string } = { carly = "by Carly", palette = "from the palette" }

-- The save toast's note when the job was also changed elsewhere while the form was open, nil when it wasn't.
local function elsewhere_note(job_id: string, theirs: { [string]: boolean }, mine: { [string]: boolean }): string?
	if next(theirs) == nil then
		return nil
	end
	local job: any = jobs.get(job_id)
	local by: any = if job ~= nil then job.changed_by else nil
	local who = if type(by) == "table" then CHANGED_BY[tostring(by.who)] else nil
	local kept = false
	for k in theirs do
		if not mine[k] then
			kept = true
		end
	end
	return string.format(
		"It was also changed %s; %s.",
		who or "elsewhere",
		if kept then "those changes were kept" else "your changes replaced those"
	)
end

local function commit(state: State, form: Form, run_now: boolean, acks: { [string]: string })
	local input = F.input(form)
	input.check_acks = acks
	local prompt = form.prompt.text
	local now = C.now()
	local was_empty = #jobs.list() == 0
	local job: any, errs: any
	local note: string? = nil
	local edit_id = form.id
	if edit_id ~= nil then
		local mine = differing(form.orig, snapshot_of(form))
		local seed = saved_seed(edit_id)
		local theirs = if seed ~= nil then differing(form.orig, snapshot_of(F.new(seed, edit_id, ""))) else {}
		local full: any = input
		input = changed_input(input, mine)
		if next(acks) ~= nil then
			-- Saving approves the check script as it is now, even with Only when unchanged.
			local part: any = input
			part.only_when, part.check_acks = full.only_when, acks
		end
		-- Before saving: a manager save makes the user the job's last changer.
		local pending = elsewhere_note(edit_id, theirs, mine)
		job, errs = jobs.update(edit_id, input, if mine.prompt then prompt else nil, now)
		if job ~= nil then
			note = pending
		end
	else
		job, errs = jobs.create(input, prompt, "user", now)
	end
	form.busy = false
	if job == nil then
		form.submitted = true
		local failed = false
		if type(errs) == "table" then
			for field, msg in errs do
				local row = error_row(field)
				form.extra[row] = msg
				failed = true
			end
		end
		if not failed then
			form.extra.name = "Couldn't save the job. Check the data folder is writable."
		end
		local errors = F.errors(state)
		set_focus(state, failing(state, errors)[1] or "name")
		C.render(state)
		return
	end
	local id: string = job.id
	local editing = form.id ~= nil
	local was_running = false
	for _, r in runner.inflight() do
		if (r :: any).job_id == id then
			was_running = true
		end
	end
	runner.changed()
	close_form(state, id)
	if job.enabled == false then
		C.toast(state, "success", "Saved " .. job.name .. " (paused)", note or "Press space to resume it.")
	elseif editing and was_running then
		C.toast(state, "success", "Saved " .. job.name, note or "Takes effect on the next run.")
	else
		C.toast(state, "success", "Saved " .. job.name, note or next_text(id))
	end
	if run_now then
		R.run_now(state, id, { override = "front", toast = false })
	elseif was_empty and not editing and job.enabled ~= false then
		state.sheet = { kind = "first_run", job_id = id }
	end
	C.render(state)
end

-- Validates, checks the folder, then saves. `run_now` also starts a run brought to the front.
function F.save(state: State, run_now: boolean)
	local form = state.form
	if form == nil or form.busy then
		return
	end
	if form.editing ~= nil then
		stop_edit(state, false)
	end
	sync_draft(form)
	form.extra["only_when.script"] = nil -- a script-read error from the last Save is re-checked by pin_checks
	local errs = F.errors(state)
	if next(errs) ~= nil then
		form.submitted = true
		set_focus(state, failing(state, errs)[1])
		return
	end
	form.busy = true
	check_folder(state, function(ok)
		local fm = state.form
		if fm == nil or fm ~= form then
			return
		end
		if not ok then
			fm.busy = false
			fm.submitted = true
			set_focus(state, "folder")
			return
		end
		pin_checks(state, fm, function(acks)
			commit(state, fm, run_now, acks)
		end)
	end)
end

-- Opening ------------------------------------------------------------------------------------------------

-- A job without a name opens with Name focused, not edited, so no card covers the page and ↑↓ move between rows;
-- typing starts its edit (key_inner).
local function start(state: State, form: Form)
	form.return_to = if state.mode == "detail" and state.detail ~= nil then state.detail.job_id else nil
	state.form = form
	state.mode = "form"
	state.sheet = nil
	state.armed = nil
	F.refresh_roles(state)
	F.refresh_branches(state)
	check_folder(state, nil)
end

-- A new job; `seed` pre-fills it (Folder from the focused pane, examples, duplicates).
function F.open_new(state: State, seed: Seed)
	start(state, F.new(seed, nil, "New job"))
end

-- Approval names Carly may use, as stored values.
local APPROVAL_WORDS: { [string]: string } = {
	yolo = "yolo",
	write = "write",
	always_ask = "always_ask",
	["hands-off"] = "yolo",
	["ask before commands"] = "write",
	["ask for everything"] = "always_ask",
}

-- `seed` with a palette or Carly change applied on top (manager args {"edit", cwd, job_id, changes_json}). Fields of
-- the wrong type or with unknown values are left as saved; Save validates the rest as usual.
local function apply_changes(seed: Seed, changes: { [string]: any })
	local function text(k: string): string?
		local v = changes[k]
		return if type(v) == "string" then v else nil
	end
	seed.name = text("name") or seed.name
	seed.prompt = text("prompt") or seed.prompt
	-- When: event phrasing becomes the trigger; a schedule replaces one; `on` (a table, or false to clear) wins.
	local when = text("when")
	if when ~= nil then
		local parsed = schedule.parse_event(when)
		if parsed ~= nil then
			local on, missing = parsed_on(parsed)
			seed.on, seed.on_missing = on, missing
		else
			seed.when = when
			seed.on, seed.on_missing = nil, nil
		end
	end
	if type(changes.on) == "table" then
		seed.on = table.clone(changes.on)
		seed.on_missing = nil
	elseif changes.on == false then
		seed.on, seed.on_missing = nil, nil
	end
	local cwd = text("cwd") or text("folder")
	if cwd ~= nil and C.trim(cwd) ~= "" then
		seed.cwd = expand(cwd)
	end
	local role = text("role")
	if role ~= nil and C.trim(role) ~= "" then
		seed.role = (string.gsub(C.trim(role), "^@", ""))
	end
	local approval = text("approval")
	if approval ~= nil then
		seed.approval = APPROVAL_WORDS[string.lower(C.trim(approval))] or seed.approval
	end
	local catch_up = text("catch_up")
	if catch_up == "within" or catch_up == "always" or catch_up == "skip" then
		seed.catch_up = catch_up
	end
	if type(changes.max_runtime_s) == "number" then
		seed.stop_s = changes.max_runtime_s
	end
	if type(changes.enabled) == "boolean" then
		seed.enabled = changes.enabled
	end
	if type(changes.quiet_ok) == "boolean" then
		seed.quiet_ok = changes.quiet_ok
	end
	if type(changes.notify_results) == "boolean" then
		seed.notify_results = changes.notify_results
	end
	-- a number sets the spend cap, false (or 0) clears it
	if type(changes.max_cost) == "number" and changes.max_cost > 0 then
		seed.max_cost = changes.max_cost
	elseif changes.max_cost == false or changes.max_cost == 0 then
		seed.max_cost = nil
	end
	if type(changes.untrusted_project) == "boolean" then
		seed.untrusted_project = changes.untrusted_project
	end
	if changes.only_when ~= nil then
		local input = conditions.from_fields(changes.only_when)
		if input ~= nil then
			seed.only_when = input
		end
	end
end

-- A new job filled in from `fields` (job_edit's change names: name, prompt, when, folder, role, …), unsaved: a job
-- file's (lib/jobfile.luau) or Carly's draft. `title` names where it came from.
function F.open_draft(state: State, fields: { [string]: any }, title: string?)
	local seed: Seed = {}
	apply_changes(seed, fields)
	start(state, F.new(seed, nil, title or "New job"))
end

-- The form row each snapshot_of field is edited on, in form order: the first one that differs from the saved job
-- takes focus.
local CHANGE_ROWS: { { string } } = {
	{ "name", "name" },
	{ "prompt", "prompt" },
	{ "trigger", "trigger" },
	{ "when", "when" },
	{ "on_", "on_event" },
	{ "c_", "only_when" },
	{ "catch_up", "catch_up" },
	{ "folder", "folder" },
	{ "role", "role" },
	{ "approval", "approval" },
	{ "stop_s", "stop" },
	{ "max_cost", "max_cost" },
	{ "untrusted", "untrusted" },
	{ "enabled", "active" },
	{ "quiet_ok", "quiet" },
	{ "notify_results", "notify" },
}

local function first_changed(form: Form): string?
	local now = snapshot_of(form)
	for _, pair in CHANGE_ROWS do
		local key, row = pair[1], pair[2]
		if key == "c_" or key == "on_" then
			for k, v in now do
				if string.sub(k, 1, #key) == key and form.orig[k] ~= v then
					return row
				end
			end
		elseif form.orig[key] ~= now[key] then
			return row
		end
	end
	return nil
end

-- The Edit form for `job_id`. `changes` (from the manager's "edit" args) is filled in on top of the saved job and left
-- unsaved, with focus on the first changed row.
function F.open_edit(state: State, job_id: string, changes: { [string]: any }?)
	local job: any = jobs.get(job_id)
	local seed = saved_seed(job_id)
	if job == nil or seed == nil then
		return
	end
	local form = F.new(seed, job_id, "Edit " .. job.name)
	if changes ~= nil then
		local orig = form.orig
		apply_changes(seed, changes)
		form = F.new(seed, job_id, "Edit " .. job.name)
		form.orig = orig
		form.focus = first_changed(form) or form.focus
	end
	local js: any = jobs.state(job_id)
	form.was_done = type(js) == "table" and js.done == true
	-- A filled-in change shows as a value, not as an open editor.
	start(state, form)
end

-- Each text field's caret, by row.
local function carets_of(form: Form): { [string]: number }
	local out: { [string]: number } = {}
	for row in TEXT_ROWS do
		local f = field_of(form, row)
		if f ~= nil then
			out[row] = f.cur
		end
	end
	return out
end

-- The form's fields for the block `save`, so an open form survives a plugin reload or restart.
function F.snapshot(form: Form): { [string]: any }
	sync_draft(form)
	return {
		id = form.id,
		title = form.title,
		name = form.name.text,
		prompt = form.prompt.text,
		when = form.when.text,
		folder = form.folder.text,
		role = form.role,
		catch_up = form.catch_up,
		approval = form.approval,
		stop_s = form.stop_s,
		enabled = form.enabled,
		page = form.page,
		c_commits = form.c_commits,
		c_branch = form.c_branch,
		c_paths = form.c_paths.text,
		c_window = form.c_window,
		c_days = table.clone(form.c_days),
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
		on_cooldown_s = form.on_cooldown_s,
		window_s = form.catch_up_window_s,
		draft_path = form.draft_path,
		draft_seed = form.draft_seed,
		was_done = form.was_done,
		when_default = form.when_default,
		return_to = form.return_to,
		orig = form.orig,
		-- Saved state v2 (0.14 ignores these): the focused row, the text row being edited with its text when the
		-- edit began, and each text field's caret (byte offset).
		focus = form.focus,
		editing = if form.editing ~= nil then { row = form.editing.row, initial = form.editing.initial } else nil,
		carets = carets_of(form),
	}
end

-- The editing state a v2 snapshot adds: carets, the focused row and the open edit (a 0.14 snapshot has none of it,
-- and a restored form then opens as `start` leaves it).
local function restore_editing(state: State, form: Form, s: { [string]: any })
	local sections = F.sections(state)
	local e = s.editing
	local row: string? = if type(e) == "table" and type(e.row) == "string" and TEXT_ROWS[e.row] and P.find(sections, e.row) ~= nil
		then e.row
		else nil
	form.editing = nil
	if row ~= nil then
		start_edit(state, row)
		local edit = form.editing
		if edit ~= nil and type(e.initial) == "string" then
			edit.initial = e.initial
		end
	elseif type(s.focus) == "string" and P.find(sections, s.focus) ~= nil then
		form.focus = s.focus
	end
	for r, cur in s.carets do
		local f = if type(r) == "string" and TEXT_ROWS[r] then field_of(form, r) else nil
		if f ~= nil and type(cur) == "number" then
			textfield.place(f, cur)
		end
	end
end

-- Rebuilds a form from F.snapshot output; false when it can't be (the edited job is gone, bad data).
function F.restore(state: State, saved: any): boolean
	if type(saved) ~= "table" then
		return false
	end
	local s: { [string]: any } = saved
	local id: string? = if type(s.id) == "string" then s.id else nil
	if id ~= nil and jobs.get(id) == nil then
		return false
	end
	local function str(v: any): string?
		return if type(v) == "string" then v else nil
	end
	local seed: Seed = {
		name = str(s.name),
		prompt = str(s.prompt),
		when = str(s.when),
		cwd = str(s.folder),
		role = str(s.role),
		enabled = if type(s.enabled) == "boolean" then s.enabled else nil,
		quiet_ok = if type(s.quiet_ok) == "boolean" then s.quiet_ok else nil,
		notify_results = if type(s.notify_results) == "boolean" then s.notify_results else nil,
		catch_up = str(s.catch_up),
		approval = str(s.approval),
		stop_s = if type(s.stop_s) == "number" then s.stop_s else nil,
		window_s = if type(s.window_s) == "number" then s.window_s else nil,
		max_cost = if type(s.max_cost) == "number" and s.max_cost > 0 then s.max_cost else nil,
		untrusted_project = if type(s.untrusted) == "boolean" then s.untrusted else nil,
	}
	local form = F.new(seed, id, str(s.title) or (if id ~= nil then "Edit job" else "New job"))
	-- The condition values of a saved form override the defaults F.new made (0 stands for "no limit").
	if type(s.c_commits) == "boolean" then
		form.c_commits = s.c_commits
	end
	if type(s.c_branch) == "string" then
		form.c_branch = s.c_branch
	end
	if type(s.c_paths) == "string" then
		textfield.set(form.c_paths, s.c_paths)
	end
	if type(s.c_window) == "boolean" then
		form.c_window = s.c_window
	end
	if type(s.c_days) == "table" then
		local days: { number } = {}
		for _, d in s.c_days do
			if type(d) == "number" then
				table.insert(days, d)
			end
		end
		if #days > 0 then
			form.c_days = days
		end
	end
	if type(s.c_from) == "number" then
		form.c_from = s.c_from
	end
	if type(s.c_to) == "number" then
		form.c_to = s.c_to
	end
	if type(s.c_outside) == "boolean" then
		form.c_outside = s.c_outside
	end
	if type(s.c_limits) == "boolean" then
		form.c_limits = s.c_limits
	end
	if type(s.c_runs) == "number" then
		form.c_runs = if s.c_runs > 0 then s.c_runs else nil
	end
	if type(s.c_usd) == "number" then
		form.c_usd = if s.c_usd > 0 then s.c_usd else nil
	end
	if type(s.c_per) == "string" then
		form.c_per = s.c_per
	end
	if type(s.c_check) == "boolean" then
		form.c_check = s.c_check
	end
	if type(s.c_script) == "string" then
		textfield.set(form.c_script, s.c_script)
	end
	if type(s.c_ask) == "boolean" then
		form.c_ask = s.c_ask
	end
	if type(s.c_ask_prompt) == "string" then
		textfield.set(form.c_ask_prompt, s.c_ask_prompt)
	end
	if type(s.c_ask_role) == "string" and s.c_ask_role ~= "" then
		form.c_ask_role = s.c_ask_role
	end
	-- The When choice and its On event rows (saved since 0.18; older snapshots have none and stay a schedule).
	if s.trigger == "event" then
		form.trigger = "event"
	end
	if type(s.on_event) == "string" and trigger_text.EVENT_LABEL[s.on_event] ~= nil then
		form.on_event = s.on_event
	end
	if type(s.on_job) == "string" then
		form.on_job = s.on_job
	end
	if type(s.on_outcome) == "string" and table.find(trigger_text.OUTCOMES[form.on_event] or {}, s.on_outcome) ~= nil then
		form.on_outcome = s.on_outcome
	else
		form.on_outcome = trigger_text.default_outcome(form.on_event)
	end
	if type(s.on_pattern) == "string" then
		textfield.set(form.on_pattern, s.on_pattern)
	end
	if type(s.on_long) == "number" and s.on_long >= 0 then
		form.on_long = s.on_long
	end
	if s.on_scope == "anywhere" then
		form.on_scope = "anywhere"
	end
	if type(s.on_cooldown_s) == "number" then
		form.on_cooldown_s = s.on_cooldown_s
	end
	if s.page == "only_when" then
		form.page = "only_when"
		form.focus = "c_commits"
	end
	if type(s.orig) == "table" then
		local orig: { [string]: any } = {}
		for k, v in s.orig do
			local t = type(v)
			if type(k) == "string" and (t == "string" or t == "number" or t == "boolean") then
				orig[k] = v
			end
		end
		if next(orig) ~= nil then
			form.orig = orig
		end
	end
	form.draft_path = str(s.draft_path)
	form.draft_seed = str(s.draft_seed)
	form.was_done = s.was_done == true
	form.when_default = str(s.when_default)
	start(state, form)
	form.return_to = str(s.return_to)
	if type(s.carets) == "table" then
		restore_editing(state, form, s)
	end
	return true
end

-- View -------------------------------------------------------------------------------------------------------

-- Under this many columns the dock's buttons drop their keycaps (and Save & run now its "now").
local NARROW_COLS = 70

-- The key row under the dock's buttons names only keys nothing else on screen shows: the edit card carries Done,
-- Revert and its own keys, and wide buttons carry theirs. "" draws no row.
local function base_hints(cols: number, editing: string?): string
	if editing ~= nil then
		return if cols < NARROW_COLS and editing ~= "prompt" then "^⏎ save" else ""
	elseif cols >= NARROW_COLS then
		return "↑↓ move · ←→ change · ⏎ edit"
	elseif cols < 56 then
		return "^⏎ save · esc cancel"
	end
	return "↑↓ move · ←→ change · ⏎ edit · ^⏎ save · esc cancel"
end

function F.hints(cols: number, editing: string?, page: string?): string
	local text = base_hints(cols, editing)
	if page == "only_when" and editing == nil then
		-- Esc goes back to Job here, not what the Cancel button's esc says.
		text = if string.find(text, "esc cancel$") ~= nil then (string.gsub(text, "esc cancel$", "esc back to Job")) else text .. " · esc back to Job"
	end
	return text
end

function F.view(state: State): (Node, Node)
	local form = state.form :: Form
	local cx = state.cx
	local errs = F.errors(state)
	local sections = F.sections(state, errs)
	if P.find(sections, form.focus) == nil then
		form.focus = P.move(sections, nil, 1)
	end

	-- A text row is edited in the editor card below (a real field, so Tern's native editing works in it); the page
	-- only opens menus.
	local editing: any = nil
	local e = form.editing
	if e == nil and form.menu ~= nil then
		editing = { row = form.menu.row, option = form.menu.option }
	end

	local props: { [string]: any } = {
		key = "prefs",
		role = "tas.job-form",
		title = "Agent Scheduler",
		lead = if form.page == "only_when"
			then "All enabled conditions must pass. A no skips the due run and records it in history without notifying you. Run now asks before ignoring a condition."
			elseif form.id ~= nil then "Change this job. Saved changes apply from its next run."
			elseif form.trigger == "event" then "Run an agent when something happens."
			else "Run an agent on a schedule.",
		pages = C.arr({
			{ id = "job", label = "Job", icon = "timer" },
			{ id = "only_when", label = "Only when", icon = "funnel" },
		}),
		page = form.page,
		sections = P.node_sections(sections),
		focus = form.focus,
		editing = editing,
	}
	local children: { Node } = {}
	local ef: textfield.Field? = if e ~= nil then field_of(form, e.row) else nil
	if e ~= nil and ef ~= nil then
		-- The card sits at the top of the page, so the page's first two rows get it at the foot instead, under them.
		local low = (table.find(P.flat(sections), P.find(sections, e.row) :: any) or 3) <= 2
		if MULTI_ROWS[e.row] then
			table.insert(children, C.field_card(state, "editor", {
				ui.span("Prompt", "strong"),
				ui.span("  Markdown. Sent to the agent as an attached file.", "muted"),
			} :: Spans, ef, {
				maxLines = 14,
				placeholder = "What should the agent do? Say what to do if something is unclear.",
			}, { done = "Done", done_keys = { "ctrl", "enter" }, revert = "Revert", keys = "⏎ newline · ⇥ next", low = low }))
		else
			-- The row's own label, hint (or problem) and field look.
			local row = P.find(sections, e.row)
			local c: { [string]: any } = if row ~= nil then row.control else {}
			local title: { Span | string } = { ui.span(if row ~= nil then row.label else e.row, "strong") }
			local note: string? = if row ~= nil then row.warning or row.hint else nil
			if note ~= nil and note ~= "" then
				table.insert(title, ui.span("  " .. note, if row ~= nil and row.warning ~= nil then "warning" else "muted"))
			end
			table.insert(children, C.field_card(state, "input", title, ef, {
				placeholder = c.placeholder,
				mono = c.mono,
				anchor = if seed_selected(form, e.row, ef) then 0 else nil,
			}, { done = "Done", done_keys = { "enter" }, revert = "Revert", keys = "⇥ next", low = low }))
		end
	end
	local main = ui.col({ ui.node("prefs", props, children) })

	-- Dock: status line, badges, hints.
	local failing_rows = failing(state, errs)
	local status: { Span | string }? = nil
	local discard = form.esc_at ~= nil and tern.now() - form.esc_at < 3000
	if state.notice ~= nil and tern.now() - state.notice_at < 6000 then
		status = { ui.span(state.notice, "warning") }
	elseif discard then
		status = { ui.span(if e ~= nil and MULTI_ROWS[e.row] then "Discard prompt edits? esc again" else "Discard changes? esc again", "warning") }
	elseif #failing_rows > 0 then
		local names: { string } = {}
		for _, row in failing_rows do
			table.insert(names, ROW_LABEL[row])
		end
		status = { ui.span("Fix: " .. table.concat(names, ", "), "warning") }
	end
	local blocked = next(errs) ~= nil
	local narrow = cx.cols < NARROW_COLS
	-- Buttons never take focus, so Save & run now's caveat is its tooltip rather than a permanent dock line.
	local run_label = if narrow then "Save & run" else "Save & run now"
	local acts: { Node } = {
		C.action_button("Save", if narrow then {} else { "ctrl", "enter" }, if blocked then "default" else "primary", "save", "save"),
		ui.button(run_label, {
			key = "save_run",
			keys = if narrow then nil else { "ctrl", "shift", "enter" },
			variant = "default",
			title = run_label .. " uses these settings. If an Only when condition says no, you’ll be asked first. It can change files.",
			actions = { click = "save_run" },
		}),
		C.action_button("Cancel", if narrow then {} else { "esc" }, "quiet", "cancel", "cancel"),
	}
	local lines: { Node } = {}
	if status ~= nil then
		table.insert(lines, C.text(status :: Spans, "status"))
	end
	table.insert(lines, C.with(ui.row(acts), { key = "acts" }))
	local hints = F.hints(cx.cols, if e ~= nil then e.row else nil, form.page)
	if hints ~= "" then
		table.insert(lines, C.text({ ui.span(hints, "muted") } :: Spans, "hints"))
	end
	local dock = C.with(ui.col(lines), { role = "tas.form-dock" })
	return main, dock
end

-- Keys -------------------------------------------------------------------------------------------------------

local function key_text(state: State, k: Key): boolean
	local form = state.form :: Form
	local e = form.editing :: { row: string, initial: string }
	local f = field_of(form, e.row) :: textfield.Field
	local name = k.name
	local multi = MULTI_ROWS[e.row] == true
	if name == "escape" then
		-- A multi-line prompt can hold minutes of typing: ask before throwing it away.
		if multi and f.text ~= e.initial and not (form.esc_at ~= nil and tern.now() - form.esc_at < 3000) then
			form.esc_at = tern.now()
			tern.timer(3100, function()
				if state.form == form then
					C.render(state)
				end
			end)
			return true
		end
		stop_edit(state, true)
		return true
	end
	local pending = form.esc_at ~= nil
	form.esc_at = nil
	if name == "enter" then
		if multi then
			if k.ctrl or k.meta then
				stop_edit(state, false)
				return true
			end
			form.touched[e.row] = true
			local text0, cur0 = f.text, f.cur
			textfield.insert(f, "\n")
			textfield.record(f, text0, cur0, nil)
			return true
		end
		stop_edit(state, false)
		if k.ctrl or k.meta then
			F.save(state, k.shift)
		end
		return true
	elseif name == "tab" then
		stop_edit(state, false)
		set_focus(state, P.move(F.sections(state), e.row, if k.shift then -1 else 1) or e.row)
		return true
	elseif (name == "up" or name == "down") and not multi and not (k.shift or k.ctrl or k.meta or k.alt) then
		-- A one-line field has no lines to move through: ↑↓ keep the text and move between rows, as ⇥ does.
		stop_edit(state, false)
		set_focus(state, P.move(F.sections(state), e.row, if name == "up" then -1 else 1) or e.row)
		return true
	elseif name == "p" and k.ctrl and e.row == "when" then
		stop_edit(state, false)
		state.sheet = { kind = "presets", sel = nil }
		return true
	end
	if seed_selected(form, e.row, f) and (k.text == nil or k.text == "") then
		-- Keys act on the drawn selection: ⌫ or ⌦ clears it, any other key (an arrow) collapses it and keeps the text.
		form.when_default = nil
		if (name == "backspace" or name == "delete") and not (k.ctrl or k.meta or k.alt) then
			local text0, cur0 = f.text, f.cur
			textfield.set(f, "")
			textfield.record(f, text0, cur0, nil)
			form.touched[e.row] = true
			return true
		end
	end
	local before = f.text
	local changed = textfield.key(f, k, multi)
	if changed then
		form.touched[e.row] = true
		replace_default(form, e.row, f, before)
	end
	return changed or pending
end

local function key_menu(state: State, k: Key): boolean
	local form = state.form :: Form
	local m = form.menu :: { row: string, option: string }
	local name = k.name
	if m.row == "c_days" then
		-- Days chips: ←→ move the highlight, space toggles that day, Enter or Escape closes.
		local at = table.find(DAY_ORDER, tonumber(m.option) or 1) or 1
		if name == "left" or name == "right" then
			local j = math.clamp(at + (if name == "left" then -1 else 1), 1, #DAY_ORDER)
			if j == at then
				return false
			end
			m.option = tostring(DAY_ORDER[j])
			return true
		elseif name == "space" then
			toggle_day(state, DAY_ORDER[at])
			return true
		elseif name == "enter" or name == "escape" then
			form.menu = nil
			return true
		end
		return false
	end
	local values = choice_values(state, m.row)
	if name == "up" or name == "down" then
		local at = table.find(values, m.option) or 0
		local j = math.clamp(at + (if name == "up" then -1 else 1), 1, math.max(#values, 1))
		if values[j] == nil or values[j] == m.option then
			return false
		end
		m.option = values[j]
		return true
	elseif name == "enter" or name == "space" then
		form.menu = nil
		apply_choice(state, m.row, m.option)
		return true
	elseif name == "escape" then
		form.menu = nil
		return true
	end
	return false
end

local function activate(state: State, row: string): boolean
	local form = state.form :: Form
	form.focus = row
	if TEXT_ROWS[row] then
		start_edit(state, row)
		return true
	elseif MENU_ROWS[row] then
		form.menu = { row = row, option = menu_current(form, row) }
		return true
	elseif row == "c_days" then
		local first = 1
		for _, d in DAY_ORDER do
			if table.find(form.c_days, d) ~= nil then
				first = d
				break
			end
		end
		form.menu = { row = row, option = tostring(first) }
		return true
	elseif TIME_ROWS[row] then
		state.sheet = { kind = "time", row = row, query = textfield.new(), sel = tostring(if row == "c_to" then form.c_to else form.c_from) }
		return true
	elseif row == "c_outside" or row == "c_per" then
		apply_choice(state, row, if row == "c_outside" then (if form.c_outside then "inside" else "outside") else (if form.c_per == "day" then "week" else "day"))
		return true
	elseif SEG_ROWS[row] then
		-- Schedule / On event, This folder / Anywhere: Enter or space flips to the other one.
		local values = choice_values(state, row)
		local at = table.find(values, menu_current(form, row)) or 0
		local nxt = values[at % #values + 1]
		if nxt ~= nil then
			apply_choice(state, row, nxt)
		end
		return true
	elseif NOW_ROWS[row] then
		check_now(state)
		return true
	elseif row == "c_ask_role" then
		state.sheet = { kind = "roles", query = textfield.new(), sel = form.c_ask_role, row = "c_ask_role" }
		F.refresh_roles(state)
		return true
	elseif row == "role" then
		state.sheet = { kind = "roles", query = textfield.new(), sel = form.role }
		F.refresh_roles(state)
		return true
	elseif row == "c_branch" then
		state.sheet = { kind = "branches", query = textfield.new(), sel = if form.c_branch == "" then F.CURRENT_BRANCH else form.c_branch }
		F.refresh_branches(state)
		return true
	elseif SWITCH_ROWS[row] then
		switch_set(state, row, not switch_get(form, row))
		return true
	elseif row == "only_when" then
		switch_page(state, "only_when")
		return true
	elseif row == "c_now" and only_when_on(form) then
		check_now(state)
		return true
	end
	return false
end

-- Opens the prompt as a draft file beside (ctrl+o).
local function open_file(state: State)
	local form = state.form :: Form
	local path = form.draft_path
	if path == nil then
		local dir = tern.plugin.data .. "/prompts"
		local made = pcall(tern.fs.mkdir, dir)
		if not made then
			C.notice(state, "Couldn't create the prompts folder.")
			return
		end
		-- Drafts live beside job prompts so an image Tern saves beside the draft keeps its relative link when
		-- the text is saved as the job's prompt. The time leads the name because tern.fs has no mtime.
		path = string.format("%s/%d-%s.md", dir, os.time(), ids.draft_id())
	else
		-- Keep edits already made in the file before writing the current prompt over it.
		sync_draft(form)
	end
	local was = form.draft_path
	form.draft_path = path
	form.draft_seed = form.prompt.text
	-- the editor opens the file once the text is on disk
	store.write_text(path :: string, form.prompt.text, function(ok)
		if state.form ~= form or form.draft_path ~= path then
			return
		end
		if not ok then
			form.draft_path = was
			C.notice(state, "Couldn't write the prompt file.")
		else
			-- after the key handler, so name the window that pressed ⌃O, else it opens in every one showing the pane
			pcall(function()
				state.cx:open(path :: string, if state.window ~= nil then { window = state.window } else nil)
			end)
			C.notice(state, "Editing the file replaces the prompt here when you save.")
		end
		C.render(state)
	end)
end

local function key_inner(state: State, k: Key): boolean?
	local form = state.form :: Form
	local name = k.name
	if form.editing ~= nil then
		return key_text(state, k)
	elseif form.menu ~= nil then
		return key_menu(state, k)
	end

	if name == "enter" and (k.ctrl or k.meta) then
		F.save(state, k.shift)
		return true
	elseif name == "escape" then
		if form.page == "only_when" then
			switch_page(state, "job")
		else
			F.request_cancel(state)
		end
		return true
	end
	form.esc_at = nil

	if name == "o" and k.ctrl then
		open_file(state)
		return true
	elseif name == "p" and k.ctrl then
		if form.page ~= "job" then
			return false
		end
		state.sheet = { kind = "presets", sel = nil }
		return true
	elseif name == "up" or name == "down" or name == "tab" then
		local delta = if name == "up" or (name == "tab" and k.shift) then -1 else 1
		local target = P.move(F.sections(state), form.focus, delta)
		if target == nil then
			return false
		end
		form.focus = target
		return true
	elseif k.ctrl or k.meta or k.alt then
		return false
	end

	local row = form.focus
	if row == nil then
		return false
	end
	if name == "left" or name == "right" then
		if MENU_ROWS[row] then
			local values = choice_values(state, row)
			local cur = menu_current(form, row)
			local at = table.find(values, cur) or 0
			local j = math.clamp(at + (if name == "left" then -1 else 1), 1, math.max(#values, 1))
			if values[j] == nil or values[j] == cur then
				return false
			end
			apply_choice(state, row, values[j])
			return true
		elseif SEG_ROWS[row] and row ~= "c_outside" and row ~= "c_per" then
			local values = choice_values(state, row)
			local cur = menu_current(form, row)
			local at = table.find(values, cur) or 0
			local j = math.clamp(at + (if name == "left" then -1 else 1), 1, math.max(#values, 1))
			if values[j] == nil or values[j] == cur then
				return false
			end
			apply_choice(state, row, values[j])
			return true
		elseif SEG_ROWS[row] then
			local want_second = name == "right"
			if row == "c_outside" then
				if form.c_outside == want_second then
					return false
				end
				apply_choice(state, row, if want_second then "outside" else "inside")
			else
				if (form.c_per == "week") == want_second then
					return false
				end
				apply_choice(state, row, if want_second then "week" else "day")
			end
			return true
		elseif NUM_ROWS[row] then
			local r = P.find(F.sections(state), row)
			local n = if r ~= nil then P.step_number(r.control, if name == "left" then -1 else 1) else nil
			if n == nil then
				return false
			end
			apply_choice(state, row, tostring(n))
			return true
		elseif SWITCH_ROWS[row] then
			local want = name == "right"
			if switch_get(form, row) == want then
				return false
			end
			switch_set(state, row, want)
			return true
		end
		return false
	elseif name == "enter" or name == "space" then
		return activate(state, row)
	end
	local reset_key = name == "R" or (name == "r" and k.shift)
	-- Typing on a focused text row opens its edit with that character, so a New job's Name takes typing at once.
	-- R stays Reset on a changed row.
	if TEXT_ROWS[row] and k.text ~= nil and k.text ~= "" and not (reset_key and is_changed(state, row)) then
		start_edit(state, row)
		return key_text(state, k)
	elseif reset_key then
		reset_row(state, row)
		return true
	end
	return false
end

function F.key(state: State, k: Key): boolean?
	local form = state.form :: Form
	-- the field the key opens takes the focus once the keys pause (C.follow_field)
	state.typed_at = tern.now()
	local pending = form.esc_at ~= nil
	local handled = key_inner(state, k)
	-- A key that clears the "esc again" prompt must redraw even when it does nothing else.
	return handled or (pending and state.form == form and form.esc_at == nil)
end

-- Applies a native-editing event (`edit`, `undo`) to the text row being edited.
function F.edit_event(state: State, ev: UiEvent)
	local form = state.form
	local e = if form ~= nil then form.editing else nil
	if form == nil or e == nil then
		return
	end
	local f = field_of(form, e.row)
	if f == nil then
		return
	end
	local before = f.text
	if textfield.event(f, ev, MULTI_ROWS[e.row] == true) then
		form.esc_at = nil
		if f.text ~= before then
			form.touched[e.row] = true
			replace_default(form, e.row, f, before)
		end
	end
end

-- Events (mouse) ---------------------------------------------------------------------------------------------

function F.event(state: State, ev: UiEvent)
	local form = state.form
	if form == nil then
		return
	end
	local kind = ev.ev
	local item = ev.item
	if kind == "action" then
		local act = ev.act
		if act == "field_done" or act == "field_revert" then
			-- The edit card's Done and Revert: Enter (⌃Enter in the prompt) and Esc, without Esc's second press.
			stop_edit(state, act == "field_revert")
		elseif act == "save" then
			F.save(state, false)
		elseif act == "save_run" then
			F.save(state, true)
		elseif act == "cancel" then
			F.request_cancel(state)
		elseif act == "page" and type(ev.value) == "string" then
			switch_page(state, ev.value)
		elseif act == "only_when" then
			switch_page(state, "only_when")
		elseif act == "c_now" and only_when_on(form) then
			check_now(state)
		elseif act == "close" then
			-- Close on an open menu's button (it carries a row) closes the menu; the header's Close leaves the form.
			if form.menu ~= nil and ev.value ~= nil and ev.value ~= tern.json.null then
				form.menu = nil
			else
				F.request_cancel(state)
			end
		end
	elseif kind == "change" and type(item) == "string" then
		if form.editing ~= nil then
			stop_edit(state, false)
		end
		form.menu = nil
		form.focus = item
		if ev.value == nil or ev.value == tern.json.null then
			reset_row(state, item)
		elseif SWITCH_ROWS[item] and type(ev.value) == "boolean" then
			switch_set(state, item, ev.value)
		elseif SEG_ROWS[item] and type(ev.value) == "string" then
			apply_choice(state, item, ev.value)
		elseif NUM_ROWS[item] and type(ev.value) == "number" then
			apply_choice(state, item, tostring(ev.value))
		elseif item == "c_days" and type(ev.value) == "table" then
			local days: { number } = {}
			for _, v in ev.value :: { any } do
				local n = tonumber(v)
				if n ~= nil then
					table.insert(days, n)
				end
			end
			change_days(state, days)
		elseif MENU_ROWS[item] and type(ev.value) == "string" then
			apply_choice(state, item, ev.value)
		end
	elseif kind == "activate" and type(item) == "string" then
		if form.editing ~= nil then
			stop_edit(state, false)
		end
		activate(state, item)
	elseif kind == "select" and type(item) == "string" and string.find(item, "=", 1, true) == nil then
		-- A click on another row finishes the open edit (keeping it), so no field traps focus.
		local e = form.editing
		if e ~= nil and e.row ~= item and P.find(F.sections(state), item) ~= nil then
			stop_edit(state, false)
		end
		if form.editing == nil and form.menu == nil then
			form.focus = item
		end
	end
end

return F
