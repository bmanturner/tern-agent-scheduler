--!strict
-- Opening the form: New, a draft from Carly or the palette (its changes applied to the seed), and Edit.

local C = require("./mgr_common")
local schedule = require("./schedule")
local jobs = require("./jobs")
local conditions = require("./conditions")
local Model = require("./mgr_form_model")
local When = require("./mgr_form_when")
local Folder = require("./mgr_form_folder")

local M = {}

type State = C.State
type Form = C.Form
type Seed = Model.Seed

local expand = Model.expand
local snapshot_of = Model.snapshot_of
local saved_seed = Model.saved_seed
local parsed_on = When.parsed_on
local check_folder = Folder.check_folder

-- A job without a name opens with Name focused, not edited, so no card covers the page and ↑↓ move between rows;
-- typing starts its edit (key_inner).
local function start(state: State, form: Form)
	form.return_to = if state.mode == "detail" and state.detail ~= nil then state.detail.job_id else nil
	state.form = form
	state.mode = "form"
	state.sheet = nil
	state.armed = nil
	Folder.api.refresh_roles(state)
	Folder.refresh_branches(state)
	check_folder(state, nil)
end

-- A new job; `seed` pre-fills it (Folder from the focused pane, examples, duplicates).
function M.open_new(state: State, seed: Seed)
	start(state, Model.new(seed, nil, "New job"))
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
	local profile = text("profile")
	if profile ~= nil then
		seed.profile = if C.trim(profile) == "" then "default" else C.trim(profile)
	end
	local session = text("session")
	if session ~= nil then
		seed.session = session -- checked on Save
	end
	local notify = text("notify")
	if notify == "issues" or notify == "off" then
		seed.notify = notify
	end
	local overlap = text("overlap")
	if overlap == "skip" or overlap == "queue" or overlap == "parallel" then
		seed.overlap = overlap
	end
	if type(changes.extensions) == "table" then
		local list: { string } = {}
		for _, p in ipairs(changes.extensions) do
			if type(p) == "string" then
				table.insert(list, p)
			end
		end
		seed.extensions = list -- checked (and `~` expanded) on Save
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
function M.open_draft(state: State, fields: { [string]: any }, title: string?)
	local seed: Seed = {}
	apply_changes(seed, fields)
	start(state, Model.new(seed, nil, title or "New job"))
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
	{ "profile", "profile" },
	{ "extensions", "profile" }, -- no row of their own
	{ "role", "role" },
	{ "session", "session" },
	{ "notify", "notify" }, -- no row of its own: shown with the result notifications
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
function M.open_edit(state: State, job_id: string, changes: { [string]: any }?)
	local job: any = jobs.get(job_id)
	local seed = saved_seed(job_id)
	if job == nil or seed == nil then
		return
	end
	local form = Model.new(seed, job_id, "Edit " .. job.name)
	if changes ~= nil then
		local orig = form.orig
		apply_changes(seed, changes)
		form = Model.new(seed, job_id, "Edit " .. job.name)
		form.orig = orig
		form.focus = first_changed(form) or form.focus
	end
	local js: any = jobs.state(job_id)
	form.was_done = type(js) == "table" and js.done == true
	-- A filled-in change shows as a value, not as an open editor.
	start(state, form)
end

M.start = start

return M
