--!strict
-- The form's view: the prefs page, the multi-line editor card and the dock with its buttons and key hints.

local ui = tern.ui
local C = require("./mgr_common")
local P = require("./mgr_prefs")
local textfield = require("./textfield")
local Rows = require("./mgr_form_rows")
local Valid = require("./mgr_form_valid")
local Sections = require("./mgr_form_sections")
local Text = require("./mgr_form_text")

local M = {}

type State = C.State
type Form = C.Form

local ROW_LABEL = Rows.ROW_LABEL
local MULTI_ROWS = Rows.MULTI_ROWS
local failing = Valid.failing
local field_of = Text.field_of
local seed_selected = Text.seed_selected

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

function M.hints(cols: number, editing: string?, page: string?): string
	local text = base_hints(cols, editing)
	if page == "only_when" and editing == nil then
		-- Esc goes back to Job here, not what the Cancel button's esc says.
		text = if string.find(text, "esc cancel$") ~= nil then (string.gsub(text, "esc cancel$", "esc back to Job")) else text .. " · esc back to Job"
	end
	return text
end

function M.view(state: State): (Node, Node)
	local form = state.form :: Form
	local cx = state.cx
	local errs = Valid.errors(state)
	local sections = Sections.sections(state, errs)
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
	local hints = M.hints(cx.cols, if e ~= nil then e.row else nil, form.page)
	if hints ~= "" then
		table.insert(lines, C.text({ ui.span(hints, "muted") } :: Spans, "hints"))
	end
	local dock = C.with(ui.col(lines), { role = "tas.form-dock" })
	return main, dock
end

return M
