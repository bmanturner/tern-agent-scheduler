--!strict
-- The form's keys: typing into a text row, menus and steppers, activating a row, ctrl+o, Save and cancel.

local C = require("./mgr_common")
local P = require("./mgr_prefs")
local textfield = require("./textfield")
local store = require("./store")
local ids = require("./ids")
local Rows = require("./mgr_form_rows")
local Model = require("./mgr_form_model")
local Only = require("./mgr_form_only")
local Folder = require("./mgr_form_folder")
local Sections = require("./mgr_form_sections")
local Text = require("./mgr_form_text")
local Choice = require("./mgr_form_choice")
local Checks = require("./mgr_form_checks")
local Save = require("./mgr_form_save")

local M = {}

type State = C.State
type Form = C.Form

local NOW_ROWS = Rows.NOW_ROWS
local SEG_ROWS = Rows.SEG_ROWS
local NUM_ROWS = Rows.NUM_ROWS
local TIME_ROWS = Rows.TIME_ROWS
local DAY_ORDER = Rows.DAY_ORDER
local SWITCH_ROWS = Rows.SWITCH_ROWS
local TEXT_ROWS = Rows.TEXT_ROWS
local MULTI_ROWS = Rows.MULTI_ROWS
local MENU_ROWS = Rows.MENU_ROWS
local sync_draft = Model.sync_draft
local only_when_on = Only.only_when_on
local field_of = Text.field_of
local set_focus = Text.set_focus
local start_edit = Text.start_edit
local seed_selected = Text.seed_selected
local replace_default = Text.replace_default
local stop_edit = Text.stop_edit
local switch_get = Choice.switch_get
local switch_set = Choice.switch_set
local menu_current = Choice.menu_current
local switch_page = Choice.switch_page
local apply_choice = Choice.apply_choice
local choice_values = Choice.choice_values
local is_changed = Choice.is_changed
local reset_row = Choice.reset_row
local toggle_day = Choice.toggle_day
local check_now = Checks.check_now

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
			Save.save(state, k.shift)
		end
		return true
	elseif name == "tab" then
		stop_edit(state, false)
		set_focus(state, P.move(Sections.sections(state), e.row, if k.shift then -1 else 1) or e.row)
		return true
	elseif (name == "up" or name == "down") and not multi and not (k.shift or k.ctrl or k.meta or k.alt) then
		-- A one-line field has no lines to move through: ↑↓ keep the text and move between rows, as ⇥ does.
		stop_edit(state, false)
		set_focus(state, P.move(Sections.sections(state), e.row, if name == "up" then -1 else 1) or e.row)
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
			if e.row == "when" then
				form.when_picked = true
			end
			return true
		end
	end
	local before = f.text
	local changed = textfield.key(f, k, multi)
	if changed then
		form.touched[e.row] = true
		if e.row == "when" and f.text ~= before then
			form.when_picked = true -- a caret move changes nothing
		end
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
		Folder.api.refresh_roles(state)
		return true
	elseif row == "role" then
		state.sheet = { kind = "roles", query = textfield.new(), sel = form.role }
		Folder.api.refresh_roles(state)
		return true
	elseif row == "c_branch" then
		state.sheet = { kind = "branches", query = textfield.new(), sel = if form.c_branch == "" then Rows.CURRENT_BRANCH else form.c_branch }
		Folder.refresh_branches(state)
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
		Save.save(state, k.shift)
		return true
	elseif name == "escape" then
		if form.page == "only_when" then
			switch_page(state, "job")
		else
			Save.request_cancel(state)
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
		local target = P.move(Sections.sections(state), form.focus, delta)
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
			local r = P.find(Sections.sections(state), row)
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

function M.key(state: State, k: Key): boolean?
	local form = state.form :: Form
	-- the field the key opens takes the focus once the keys pause (C.follow_field)
	state.typed_at = tern.now()
	local pending = form.esc_at ~= nil
	local handled = key_inner(state, k)
	-- A key that clears the "esc again" prompt must redraw even when it does nothing else.
	return handled or (pending and state.form == form and form.esc_at == nil)
end

M.activate = activate

return M
