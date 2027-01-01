--!strict
-- Non-text row changes: switches, menus and segmented choices, steppers, the pickers' setters, Days, the page
-- switch and resetting a row to its default.

local C = require("./mgr_common")
local P = require("./mgr_prefs")
local textfield = require("./textfield")
local trigger_text = require("./trigger_text")
local Rows = require("./mgr_form_rows")
local Model = require("./mgr_form_model")
local Only = require("./mgr_form_only")
local Folder = require("./mgr_form_folder")
local Sections = require("./mgr_form_sections")
local Text = require("./mgr_form_text")

local M = {}

type State = C.State
type Form = C.Form

local C_ROWS = Rows.C_ROWS
local SWITCH_ROWS = Rows.SWITCH_ROWS
local ON_ROWS = Rows.ON_ROWS
local sorted_days = Model.sorted_days
local default_for = Model.default_for
local cond_changed = Only.cond_changed
local stop_edit = Text.stop_edit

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

-- The value of the option a menu row currently shows (what its menu opens on).
local function menu_current(form: Form, row: string): string
	if row == "catch_up" then
		return form.catch_up
	elseif row == "approval" then
		return form.approval
	elseif row == "profile" then
		return form.profile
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
	Folder.refresh_branches(state)
end

local function apply_choice(state: State, row: string, value: string)
	local form = state.form :: Form
	if row == "catch_up" then
		form.catch_up = value
	elseif row == "approval" then
		form.approval = value
	elseif row == "profile" then
		form.profile = value
		form.extra.role = nil
		Folder.api.refresh_roles(state) -- the role list is the profile's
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
	for _, sec in Sections.sections(state) do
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
	local r = P.find(Sections.sections(state), row)
	return r ~= nil and r.changed == true
end

local function reset_row(state: State, row: string)
	local form = state.form :: Form
	if row == "role" then
		form.role = default_for(form, "role") :: string
		form.touched.role = true
	elseif row == "catch_up" or row == "approval" or row == "profile" then
		apply_choice(state, row, default_for(form, row) :: string)
	elseif row == "stop" then
		apply_choice(state, row, tostring(default_for(form, row)))
	elseif row == "max_cost" or row == "on_long" then
		apply_choice(state, row, "0")
	elseif row == "c_ask_role" then
		M.set_ask_role(state, "smol")
	elseif row == "active" then
		form.enabled = true
	elseif SWITCH_ROWS[row] then
		switch_set(state, row, false)
	end
end

function M.set_role(state: State, role: string)
	local form = state.form
	if form == nil then
		return
	end
	form.role = role
	form.touched.role = true
	form.extra.role = nil
end

function M.set_ask_role(state: State, role: string)
	local form = state.form
	if form == nil then
		return
	end
	form.c_ask_role = role
	form.touched.c_ask_role = true
	cond_changed(form)
	form.focus = "c_ask_role"
end

function M.set_when(state: State, phrase: string)
	local form = state.form
	if form == nil then
		return
	end
	textfield.set(form.when, phrase)
	form.trigger = "schedule"
	form.touched.when = true
	form.when_picked = true
	form.extra.when = nil
	if form.was_done == true then
		form.enabled = true
	end
	form.focus = "when"
end

function M.set_branch(state: State, branch: string)
	local form = state.form
	if form == nil then
		return
	end
	form.c_branch = branch
	form.touched.c_branch = true
	cond_changed(form)
	form.focus = "c_branch"
end

function M.set_time(state: State, row: string, minutes: number)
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

M.switch_get = switch_get
M.switch_set = switch_set
M.menu_current = menu_current
M.switch_page = switch_page
M.apply_choice = apply_choice
M.choice_values = choice_values
M.is_changed = is_changed
M.reset_row = reset_row
M.change_days = change_days
M.toggle_day = toggle_day

return M
