--!strict
-- Check now: runs the Only when conditions without starting anything, and pins Save's answers (folder, script).

local C = require("./mgr_common")
local runner = require("./runner")
local conditions = require("./conditions")
local cond_eval = require("./cond_eval")
local Rows = require("./mgr_form_rows")
local Model = require("./mgr_form_model")
local Only = require("./mgr_form_only")
local Valid = require("./mgr_form_valid")
local Text = require("./mgr_form_text")

local M = {}

type State = C.State
type Form = C.Form

local ROW_ORDER = Rows.ROW_ORDER
local C_ROWS = Rows.C_ROWS
local NOW_ROWS = Rows.NOW_ROWS
local expand = Model.expand
local set_focus = Text.set_focus

-- Dry-runs the conditions that are switched on without starting anything; the result shows on the Only when page.
local function check_now(state: State)
	local form = state.form
	if form == nil or form.checking == true then
		return
	end
	local list = conditions.build(Only.only_when_input(form))
	if list == nil then
		form.submitted = true
		local errs = Valid.errors(state)
		for _, row in ROW_ORDER do
			if C_ROWS[row] and errs[row] ~= nil then
				set_focus(state, row)
				break
			end
		end
		return
	end
	local draft = {
		id = form.id or "_draft",
		name = form.name.text,
		cwd = expand(form.folder.text),
		conditions = list,
	}
	local token = {}
	form.check_token = token
	form.checking = true
	form.verdict = nil
	if NOW_ROWS[form.focus or ""] then
		form.focus = "c_now"
	end
	runner.check_draft(draft, function(v: any)
		if state.form ~= form or form.check_token ~= token then
			return
		end
		form.checking = false
		form.verdict = v
		C.render(state)
	end)
end

-- Reads the script check of the form and pins its hash, so a later edit of the script blocks runs until re-saved.
local function pin_checks(state: State, form: Form, cb: ({ [string]: string }) -> ())
	local acks: { [string]: string } = {}
	if not form.c_check then
		cb(acks)
		return
	end
	local path = C.trim(form.c_script.text)
	cond_eval.read_script(conditions.script_path(path, expand(form.folder.text), C.home()), function(text: string?, err_text: string?)
		if state.form ~= form then
			return
		end
		if text == nil then
			local msg = err_text or "couldn't read your check"
			form.busy = false
			form.submitted = true
			form.extra["only_when.script"] = string.upper(string.sub(msg, 1, 1)) .. string.sub(msg, 2) .. "."
			set_focus(state, "c_script")
			C.render(state)
			return
		end
		acks[path] = cond_eval.ack(text)
		cb(acks)
	end)
end

M.check_now = check_now
M.pin_checks = pin_checks

return M
