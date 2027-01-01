--!strict
-- The form as a validator input and its errors by row, in the form's words; which rows fail where they show.

local C = require("./mgr_common")
local validate = require("./validate")
local jobs = require("./jobs")
local profiles = require("./profiles")
local store = require("./store")
local Rows = require("./mgr_form_rows")
local Model = require("./mgr_form_model")
local When = require("./mgr_form_when")
local Only = require("./mgr_form_only")

local M = {}

type State = C.State
type Form = C.Form

local ROW_ORDER = Rows.ROW_ORDER
local ON_ROWS = Rows.ON_ROWS
local error_row = Rows.error_row
local shown = Rows.shown
local expand = Model.expand

function M.input(form: Form): validate.JobInput
	local home = C.home()
	local cwd = expand(form.folder.text)
	local event = form.trigger == "event"
	return {
		name = form.name.text,
		prompt = form.prompt.text,
		-- An event job has no schedule; switching an edited event job back to a schedule clears its trigger.
		when = if event then nil else form.when.text,
		new_time = if event then nil else Model.new_time(form),
		on = if event then When.on_input(form) elseif form.id ~= nil and form.orig.trigger == "event" then false else nil,
		role = form.role,
		profile = form.profile,
		overlap = form.overlap,
		extensions = form.extensions, -- an empty list: none
		session = form.session.text, -- empty: the Settings session
		notify = form.notify,
		cwd = form.folder.text,
		approval = form.approval,
		max_runtime_s = form.stop_s,
		enabled = form.enabled,
		only_when = Only.only_when_input(form),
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
function M.errors(state: State): { [string]: string }
	local form = state.form :: Form
	local _, errs = validate.job(M.input(form), {
		jobs = jobs.list(),
		self_id = form.id,
		now = C.now(),
		home = C.home(),
		creating = form.id == nil,
		profile_exists = profiles.exists,
		-- a saved job's extensions are checked when the run starts (extension_missing); new or changed ones here
		path_exists = if form.id == nil or form.orig.extensions ~= table.concat(form.extensions, "\n") then store.exists else nil,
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
				local loop = if form.id ~= nil then validate.trigger_loop(jobs.list(), form.id, form.name.text, When.on_input(form)) else nil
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
		local under = if form.profile ~= "default" then " in omp profile " .. form.profile else ""
		out.role = string.format("No role @%s%s here. Roles: %s", form.role, under, table.concat(names, ", "))
	end
	return out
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

M.failing = failing

return M
