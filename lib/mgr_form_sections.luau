--!strict
-- The form's rows by page: the Job page's, with their hints, warnings and controls; the Only when page's come from
-- mgr_form_only.

local C = require("./mgr_common")
local P = require("./mgr_prefs")
local validate = require("./validate")
local const = require("./const")
local jobs = require("./jobs")
local platform = require("./platform")
local bins = require("./bins")
local profiles = require("./profiles")
local Rows = require("./mgr_form_rows")
local Model = require("./mgr_form_model")
local When = require("./mgr_form_when")
local Only = require("./mgr_form_only")

local M = {}

type State = C.State
type Form = C.Form

local ROW_ORDER = Rows.ROW_ORDER
local ROW_LABEL = Rows.ROW_LABEL
local notify_label = Rows.notify_label
local C_ROWS = Rows.C_ROWS
local shown = Rows.shown
local summary_line = Rows.summary_line
local number_control = Rows.number_control
local money_label = Rows.money_label
local window_s = Model.window_s
local expand = Model.expand
local default_for = Model.default_for
local event_rows = When.event_rows
local only_when_sections = Only.only_when_sections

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

-- The runs session in Settings: what an empty Runs session row stands for.
local function settings_session(): string
	local name = jobs.settings().session_name
	return if type(name) == "string" and name ~= "" then name else const.SESSION_NAME_DEFAULT
end

-- The form's rows. `errs` are the current errors (F.errors); nil builds the structure only (ids, options), which is
-- all the key handlers need, so they skip validation and the schedule preview.
function M.sections(state: State, errs: { [string]: string }?): { P.Section }
	local form = state.form :: Form
	if form.page == "only_when" then
		return only_when_sections(state, errs)
	end
	local light = errs == nil
	local errors: { [string]: string } = errs or {}
	local function warn(row: string): string?
		return if shown(form, row) then errors[row] else nil
	end

	local when_hint = if light then "" else When.preview(form)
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
			role_hint = string.format(
				"%d roles in this folder%s. Enter picks one. Resolved each time the job runs.",
				#form.roles,
				if form.profile ~= "default" then " under profile " .. form.profile else ""
			)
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
	-- omp's default profile first, then the named ones (~/.omp/profiles); the job's own stays listed when it's gone
	local profile_options: { any } = {}
	local known_profiles = profiles.list()
	for _, p in known_profiles do
		table.insert(profile_options, { value = p, label = if p == "default" then "Default" else p })
	end
	if table.find(known_profiles, form.profile) == nil then
		table.insert(profile_options, { value = form.profile, label = form.profile .. " (missing)" })
	end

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
				then (if light then "" else When.sentence(form))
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
			hint = (if light then "" else Only.only_when_summary(form)) .. " · Enter changes it",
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
			id = "profile",
			label = ROW_LABEL.profile,
			hint = "The omp profile runs use: its logins, settings and roles. Default is omp's own.",
			warning = warn("profile"),
			changed = form.profile ~= "default",
			defaultLabel = "Default",
			control = { k = "choice", value = form.profile, options = profile_options, style = "menu" },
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
		{
			id = "session",
			label = ROW_LABEL.session,
			hint = "The Tern session its runs open in. Empty: the one in Settings.",
			warning = warn("session"),
			control = { k = "text", value = form.session.text, placeholder = settings_session() },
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

return M
