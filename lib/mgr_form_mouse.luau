--!strict
-- The form's mouse events: clicks on rows, switches, choices, steppers, Days and the dock's buttons.

local C = require("./mgr_common")
local P = require("./mgr_prefs")
local Rows = require("./mgr_form_rows")
local Only = require("./mgr_form_only")
local Sections = require("./mgr_form_sections")
local Text = require("./mgr_form_text")
local Choice = require("./mgr_form_choice")
local Checks = require("./mgr_form_checks")
local Save = require("./mgr_form_save")
local Keys = require("./mgr_form_keys")

local M = {}

type State = C.State

local SEG_ROWS = Rows.SEG_ROWS
local NUM_ROWS = Rows.NUM_ROWS
local SWITCH_ROWS = Rows.SWITCH_ROWS
local MENU_ROWS = Rows.MENU_ROWS
local only_when_on = Only.only_when_on
local stop_edit = Text.stop_edit
local switch_set = Choice.switch_set
local switch_page = Choice.switch_page
local apply_choice = Choice.apply_choice
local reset_row = Choice.reset_row
local change_days = Choice.change_days
local check_now = Checks.check_now
local activate = Keys.activate

function M.event(state: State, ev: UiEvent)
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
			Save.save(state, false)
		elseif act == "save_run" then
			Save.save(state, true)
		elseif act == "cancel" then
			Save.request_cancel(state)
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
				Save.request_cancel(state)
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
		if e ~= nil and e.row ~= item and P.find(Sections.sections(state), item) ~= nil then
			stop_edit(state, false)
		end
		if form.editing == nil and form.menu == nil then
			form.focus = item
		end
	end
end

return M
