--!strict
-- Save and cancel: validation, committing only the fields this form changed, the run-now handoff, closing.

local C = require("./mgr_common")
local validate = require("./validate")
local jobs = require("./jobs")
local runner = require("./runner")
local store = require("./store")
local R = require("./mgr_run")
local Rows = require("./mgr_form_rows")
local Model = require("./mgr_form_model")
local When = require("./mgr_form_when")
local Folder = require("./mgr_form_folder")
local Valid = require("./mgr_form_valid")
local Text = require("./mgr_form_text")
local Checks = require("./mgr_form_checks")

local M = {}

type State = C.State
type Form = C.Form

local error_row = Rows.error_row
local snapshot_of = Model.snapshot_of
local sync_draft = Model.sync_draft
local saved_seed = Model.saved_seed
local next_text = When.next_text
local check_folder = Folder.check_folder
local failing = Valid.failing
local set_focus = Text.set_focus
local stop_edit = Text.stop_edit
local pin_checks = Checks.pin_checks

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

function M.cancel(state: State)
	close_form(state, nil)
end

-- Esc / Cancel: closes at once when nothing changed, else asks to confirm within 3 s (UX §4.10).
function M.request_cancel(state: State)
	local form = state.form
	if form == nil then
		return
	end
	if not Model.dirty(form) or (form.esc_at ~= nil and tern.now() - form.esc_at < 3000) then
		M.cancel(state)
		return
	end
	form.esc_at = tern.now()
	tern.timer(3100, function()
		if state.form == form then
			C.render(state)
		end
	end)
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
	when = { "when", "new_time" },
	folder = { "cwd", "allow_home" },
	role = { "role" },
	profile = { "profile" },
	overlap = { "overlap" },
	extensions = { "extensions" },
	session = { "session" },
	notify = { "notify" },
	catch_up = { "catch_up", "catch_up_window_s" },
	approval = { "approval" },
	stop_s = { "max_runtime_s" },
	enabled = { "enabled" },
	quiet_ok = { "quiet_ok" },
	notify_results = { "notify_results" },
	max_cost = { "max_cost" },
	untrusted = { "untrusted_project" },
	-- Schedule ↔ On event saves both: the new one, and the old one cleared.
	trigger = { "when", "on", "new_time" },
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
	local input = Valid.input(form)
	input.check_acks = acks
	local prompt = form.prompt.text
	local now = C.now()
	local was_empty = #jobs.list() == 0
	local job: any, errs: any
	local note: string? = nil
	local edit_id = form.id
	if edit_id ~= nil then
		local mine = differing(form.orig, snapshot_of(form))
		if form.trigger ~= "event" and Model.new_time(form) then
			mine.when = true -- picked again (or a finished one-shot made active): the same words are a new time
		end
		local seed = saved_seed(edit_id)
		local theirs = if seed ~= nil then differing(form.orig, snapshot_of(Model.new(seed, edit_id, ""))) else {}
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
		local errors = Valid.errors(state)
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
function M.save(state: State, run_now: boolean)
	local form = state.form
	if form == nil or form.busy then
		return
	end
	if form.editing ~= nil then
		stop_edit(state, false)
	end
	sync_draft(form)
	form.extra["only_when.script"] = nil -- a script-read error from the last Save is re-checked by pin_checks
	local errs = Valid.errors(state)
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

return M
