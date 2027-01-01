--!strict
-- The form's row catalog: row ids in form order, their labels and kinds (switch, text, menu, ...), the validation
-- field each error belongs to, and the small control builders the row lists share.

local C = require("./mgr_common")
local validate = require("./validate")

local M = {}

type Form = C.Form

local ROW_ORDER = {
	"name",
	"prompt",
	"trigger",
	"when",
	"on_event",
	"on_job",
	"on_pattern",
	"on_outcome",
	"on_long",
	"on_scope",
	"only_when",
	"catch_up",
	"folder",
	"profile",
	"role",
	"session",
	"approval",
	"stop",
	"max_cost",
	"untrusted",
	"active",
	"quiet",
	"notify",
	"c_now",
	"c_commits",
	"c_branch",
	"c_paths",
	"c_window",
	"c_days",
	"c_from",
	"c_to",
	"c_outside",
	"c_limits",
	"c_runs",
	"c_usd",
	"c_per",
	"c_check",
	"c_script",
	"c_ask",
	"c_ask_prompt",
	"c_ask_role",
}

local ROW_LABEL: { [string]: string } = {
	name = "Name",
	prompt = "Prompt",
	trigger = "When",
	when = "Schedule",
	on_event = "Event",
	on_job = "Job",
	on_pattern = "Command",
	on_outcome = "Match",
	on_long = "Took at least",
	on_scope = "Where",
	only_when = "Only when",
	-- Tern's prefs rows lowercase a label after its first letter, so "Mac" goes in the hint, not here
	catch_up = "Missed runs",
	folder = "Folder",
	profile = "Profile",
	role = "Role",
	session = "Runs session",
	approval = "Approval",
	stop = "Stop after",
	max_cost = "Stop after spending",
	untrusted = "Ignore this folder's omp settings",
	active = "Active",
	quiet = "Quiet when nothing to report",
	notify = "Notify me when it has something to report",
	c_now = "Right now",
	c_commits = "Only when there are new commits",
	c_branch = "Branch",
	c_paths = "Only these folders",
	c_window = "Only at certain times",
	c_days = "Days",
	c_from = "From",
	c_to = "Until",
	c_outside = "These hours are",
	c_limits = "At most this many runs or this much spend",
	c_runs = "Runs",
	c_usd = "Spend",
	c_per = "Per",
	c_check = "Ask a script of yours",
	c_script = "Script",
	c_ask = "Ask an AI first",
	c_ask_prompt = "Question",
	c_ask_role = "Model",
}

-- Notify's label follows Quiet: with Quiet on only runs that report something notify, else every finished run does.
local function notify_label(form: Form): string
	return if form.quiet_ok then ROW_LABEL.notify else "Notify me after every finished run"
end

-- The rows of the Only when page.
local C_ROWS: { [string]: boolean } = {
	c_now = true,
	c_commits = true,
	c_branch = true,
	c_paths = true,
	c_window = true,
	c_days = true,
	c_from = true,
	c_to = true,
	c_outside = true,
	c_limits = true,
	c_runs = true,
	c_usd = true,
	c_per = true,
	c_check = true,
	c_script = true,
	c_ask = true,
	c_ask_prompt = true,
	c_ask_role = true,
	c_commits_now = true,
	c_window_now = true,
	c_limits_now = true,
	c_check_now = true,
	c_ask_now = true,
}

-- The "Right now" rows that follow each switch after Check now.
local NOW_ROWS: { [string]: boolean } = { c_commits_now = true, c_window_now = true, c_limits_now = true, c_check_now = true, c_ask_now = true }

-- Segmented choices (click or ←→ flips them, no menu), number steppers, and rows that open the time picker.
local SEG_ROWS: { [string]: boolean } = { c_outside = true, c_per = true, trigger = true, on_scope = true }

local NUM_ROWS: { [string]: boolean } = { c_runs = true, c_usd = true, max_cost = true, on_long = true }

local TIME_ROWS: { [string]: boolean } = { c_from = true, c_to = true }

local DAY_ORDER = { 1, 2, 3, 4, 5, 6, 0 }

local DAY_NAMES = { "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun" }

local SWITCH_ROWS: { [string]: boolean } = { active = true, quiet = true, notify = true, untrusted = true, c_commits = true, c_window = true, c_limits = true, c_check = true, c_ask = true }

local TEXT_ROWS: { [string]: boolean } = { name = true, prompt = true, when = true, folder = true, session = true, on_pattern = true, c_paths = true, c_script = true, c_ask_prompt = true }

-- Text rows edited in the multi-line overlay editor (Enter adds a line, ctrl+Enter finishes). The overlay sits at the
-- top of the page, so only rows near the top may use it.
local MULTI_ROWS: { [string]: boolean } = { prompt = true }

local MENU_ROWS: { [string]: boolean } = { catch_up = true, profile = true, approval = true, stop = true, on_event = true, on_job = true, on_outcome = true }

-- The On event rows, shown instead of the schedule's while When is On event.
local ON_ROWS: { [string]: boolean } = { on_event = true, on_job = true, on_pattern = true, on_outcome = true, on_long = true, on_scope = true }

-- Validation field -> form row, for the fields that don't share their row's name.
local ERROR_ROW: { [string]: string } = {
	cwd = "folder",
	extensions = "profile", -- no row of their own: shown with the omp profile
	max_runtime_s = "stop",
	["only_when.branch"] = "c_branch",
	["only_when.folders"] = "c_paths",
	["only_when.days"] = "c_days",
	["only_when.hours"] = "c_to",
	["only_when.limits"] = "c_runs",
	["only_when.script"] = "c_script",
	["only_when.ask"] = "c_ask_prompt",
	["only_when.ask_role"] = "c_ask_role",
	untrusted_project = "untrusted",
	notify_results = "notify",
	on = "trigger",
	["on.event"] = "on_event",
	["on.job"] = "on_job",
	["on.pattern"] = "on_pattern",
	["on.outcome"] = "on_outcome",
	["on.min_ms"] = "on_long",
	["on.scope"] = "on_scope",
}

local function error_row(field: string): string
	return ERROR_ROW[field] or field
end

-- Stands for "this folder's current branch" in the branch picker.
M.CURRENT_BRANCH = "__current__"

local function shown(form: Form, row: string): boolean
	return form.touched[row] == true or form.submitted or (C_ROWS[row] == true and form.touched.cond == true)
end

local function summary_line(text: string): string
	-- First meaningful lines as plain text: Markdown heading marks dropped, up to two lines joined.
	local lines: { string } = {}
	local more = false
	for line in string.gmatch(text, "[^\r\n]+") do
		line = C.trim((string.gsub(string.gsub(line, "^%s*#+%s*", ""), "%s+#+%s*$", "")))
		if line ~= "" then
			if #lines >= 2 then
				more = true
				break
			end
			table.insert(lines, line)
		end
	end
	local first = table.concat(lines, " · ")
	local clipped = if (utf8.len(first) or #first) > 90 then string.sub(first, 1, utf8.offset(first, 90) or 90) .. "…" else first
	if more and clipped == first then
		clipped ..= " …"
	end
	return clipped
end

-- Stepper labels for a number row: 0 reads "No limit"; a seeded value off the list is added.
local function number_control(base: { number }, current: number?, label: (number) -> string): { [string]: any }
	local nums = table.clone(base)
	if current ~= nil and table.find(nums, current) == nil then
		table.insert(nums, current)
		table.sort(nums)
	end
	local labels: { [string]: string } = { ["0"] = "No limit" }
	for _, n in nums do
		labels[tostring(n)] = label(n)
	end
	return { k = "number", value = current or 0, min = 0, max = nums[#nums], labels = labels }
end

local function money_label(n: number): string
	return validate.usd(n)
end

M.ROW_ORDER = ROW_ORDER
M.ROW_LABEL = ROW_LABEL
M.notify_label = notify_label
M.C_ROWS = C_ROWS
M.NOW_ROWS = NOW_ROWS
M.SEG_ROWS = SEG_ROWS
M.NUM_ROWS = NUM_ROWS
M.TIME_ROWS = TIME_ROWS
M.DAY_ORDER = DAY_ORDER
M.DAY_NAMES = DAY_NAMES
M.SWITCH_ROWS = SWITCH_ROWS
M.TEXT_ROWS = TEXT_ROWS
M.MULTI_ROWS = MULTI_ROWS
M.MENU_ROWS = MENU_ROWS
M.ON_ROWS = ON_ROWS
M.error_row = error_row
M.shown = shown
M.summary_line = summary_line
M.number_control = number_control
M.money_label = money_label

return M
