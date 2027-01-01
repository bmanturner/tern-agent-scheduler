--!strict
-- Text rows: focus, starting and finishing an edit (folder checks, event phrasing in Schedule), the seeded value
-- selected until typed over, and native edit events.

local C = require("./mgr_common")
local textfield = require("./textfield")
local Rows = require("./mgr_form_rows")
local Model = require("./mgr_form_model")
local When = require("./mgr_form_when")
local Only = require("./mgr_form_only")
local Folder = require("./mgr_form_folder")

local M = {}

type State = C.State
type Form = C.Form

local C_ROWS = Rows.C_ROWS
local MULTI_ROWS = Rows.MULTI_ROWS
local sync_draft = Model.sync_draft
local use_event_text = When.use_event_text
local clear_verdict = Only.clear_verdict
local cond_changed = Only.cond_changed
local check_folder = Folder.check_folder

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
	elseif row == "session" then
		return form.session
	elseif row == "on_pattern" then
		return form.on_pattern
	end
	return nil
end

local function set_focus(state: State, row: string?)
	local form = state.form :: Form
	form.focus = row
	-- A row on the other page (Save's first failing row) brings its page with it.
	if row ~= nil then
		local page = if C_ROWS[row] then "only_when" else "job"
		if page ~= form.page then
			form.page = page
			Folder.refresh_branches(state)
		end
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
	form.editing = { row = row, initial = f.text, picked = if row == "when" then form.when_picked == true else nil }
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
		if e.row == "when" then
			form.when_picked = e.picked == true -- Esc: as picked as before this edit
		end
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
			Folder.api.refresh_roles(state)
			clear_verdict(form)
			Folder.refresh_branches(state)
			check_folder(state, nil)
		end
	end
end

-- Applies a native-editing event (`edit`, `undo`) to the text row being edited.
function M.edit_event(state: State, ev: UiEvent)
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
			if e.row == "when" then
				form.when_picked = true
			end
			replace_default(form, e.row, f, before)
		end
	end
end

M.field_of = field_of
M.set_focus = set_focus
M.start_edit = start_edit
M.seed_selected = seed_selected
M.replace_default = replace_default
M.stop_edit = stop_edit

return M
