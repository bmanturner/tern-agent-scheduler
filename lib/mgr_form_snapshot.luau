--!strict
-- The open form as a plain table for a manager reload, and restoring it (job, page, focus, the edit in progress).

local C = require("./mgr_common")
local P = require("./mgr_prefs")
local textfield = require("./textfield")
local jobs = require("./jobs")
local trigger_text = require("./trigger_text")
local Rows = require("./mgr_form_rows")
local Model = require("./mgr_form_model")
local Sections = require("./mgr_form_sections")
local Text = require("./mgr_form_text")
local Open = require("./mgr_form_open")

local M = {}

type State = C.State
type Form = C.Form
type Seed = Model.Seed

local TEXT_ROWS = Rows.TEXT_ROWS
local sync_draft = Model.sync_draft
local field_of = Text.field_of
local start_edit = Text.start_edit
local start = Open.start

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
function M.snapshot(form: Form): { [string]: any }
	sync_draft(form)
	return {
		id = form.id,
		title = form.title,
		name = form.name.text,
		prompt = form.prompt.text,
		when = form.when.text,
		folder = form.folder.text,
		role = form.role,
		profile = form.profile,
		overlap = form.overlap,
		extensions = if #form.extensions > 0 then form.extensions else nil,
		session = form.session.text,
		notify = if form.notify == "off" then "off" else nil,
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
		when_picked = form.when_picked == true,
		when_default = form.when_default,
		return_to = form.return_to,
		orig = form.orig,
		-- Saved state v2 (0.14 ignores these): the focused row, the text row being edited with its text when the
		-- edit began, and each text field's caret (byte offset).
		focus = form.focus,
		editing = if form.editing ~= nil then { row = form.editing.row, initial = form.editing.initial, picked = form.editing.picked } else nil,
		carets = carets_of(form),
	}
end

-- The editing state a v2 snapshot adds: carets, the focused row and the open edit (a 0.14 snapshot has none of it,
-- and a restored form then opens as `start` leaves it).
local function restore_editing(state: State, form: Form, s: { [string]: any })
	local sections = Sections.sections(state)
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
			edit.picked = if edit.row == "when" then e.picked == true else nil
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
function M.restore(state: State, saved: any): boolean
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
	local function strs(v: any): { string }?
		if type(v) ~= "table" then
			return nil
		end
		local out: { string } = {}
		for _, x in ipairs(v) do
			if type(x) == "string" then
				table.insert(out, x)
			end
		end
		return if #out > 0 then out else nil
	end
	local seed: Seed = {
		name = str(s.name),
		prompt = str(s.prompt),
		when = str(s.when),
		cwd = str(s.folder),
		role = str(s.role),
		profile = str(s.profile),
		overlap = str(s.overlap),
		extensions = strs(s.extensions),
		session = str(s.session),
		notify = str(s.notify),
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
	local form = Model.new(seed, id, str(s.title) or (if id ~= nil then "Edit job" else "New job"))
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
	form.when_picked = s.when_picked == true
	form.when_default = str(s.when_default)
	start(state, form)
	form.return_to = str(s.return_to)
	if type(s.carets) == "table" then
		restore_editing(state, form, s)
	end
	return true
end

return M
