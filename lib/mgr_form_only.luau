--!strict
-- The Only when page: its conditions as the job's input, their summary on the Job page, the page's rows (Right now
-- verdicts, From / Until picks) and what a changed condition forgets.

local C = require("./mgr_common")
local P = require("./mgr_prefs")
local platform = require("./platform")
local conditions = require("./conditions")
local Rows = require("./mgr_form_rows")
local Model = require("./mgr_form_model")

local M = {}

type State = C.State
type Form = C.Form

local ROW_LABEL = Rows.ROW_LABEL
local C_ROWS = Rows.C_ROWS
local DAY_ORDER = Rows.DAY_ORDER
local DAY_NAMES = Rows.DAY_NAMES
local shown = Rows.shown
local summary_line = Rows.summary_line
local number_control = Rows.number_control
local money_label = Rows.money_label
local sorted_days = Model.sorted_days

-- The conditions the Only when page has switched on, as the structured input (always present, so Save clears the rest).
function M.only_when_input(form: Form): conditions.Input
	local input: any = {}
	if form.c_commits then
		local folders: { string } = {}
		for word in string.gmatch(form.c_paths.text, "%S+") do
			table.insert(folders, word)
		end
		input.commits = { branch = if form.c_branch ~= "" then form.c_branch else nil, folders = if #folders > 0 then folders else nil }
	end
	if form.c_window then
		input.window = { days = sorted_days(form.c_days), from = form.c_from, to = form.c_to, outside = form.c_outside }
	end
	if form.c_limits then
		input.limits = { runs = form.c_runs, usd = form.c_usd, per = form.c_per }
	end
	if form.c_check then
		input.check = { path = C.trim(form.c_script.text) }
	end
	if form.c_ask then
		input.ask = { prompt = form.c_ask_prompt.text, role = form.c_ask_role }
	end
	return input
end

local function only_when_on(form: Form): boolean
	return form.c_commits or form.c_window or form.c_limits or form.c_check or form.c_ask
end

-- The hint under the Only when row on the Job page: what the switched-on conditions read as.
function M.only_when_summary(form: Form): string
	if not only_when_on(form) then
		return if form.trigger == "event" then "Always runs on the event." else "Always runs when due."
	end
	local list = conditions.build(M.only_when_input(form))
	if list == nil then
		return "Some conditions need fixing."
	end
	local text = conditions.describe(list)
	return string.upper(string.sub(text, 1, 1)) .. string.sub(text, 2)
end

function M.time_label(row: string, m: number): string
	return if row == "c_to" and m == 1440 then "Midnight" else conditions.hhmm(m)
end

-- The half-hour picks of the From / Until picker (From 00:00..23:30, Until 00:30..24:00), plus an off-grid value
-- the form already holds (seeded from Carly).
function M.time_entries(form: Form, row: string): { { id: string, label: string } }
	local lo, hi = if row == "c_to" then 30 else 0, if row == "c_to" then 1440 else 1410
	local current = if row == "c_to" then form.c_to else form.c_from
	local mins: { number } = {}
	for m = lo, hi, 30 do
		table.insert(mins, m)
	end
	if table.find(mins, current) == nil then
		table.insert(mins, current)
		table.sort(mins)
	end
	local out: { { id: string, label: string } } = {}
	for _, m in mins do
		table.insert(out, { id = tostring(m), label = M.time_label(row, m) })
	end
	return out
end

-- The "Right now" row under a condition's switch once Check now has answered; nil before that.
local function now_row(form: Form, row_id: string, kind: string): P.Row?
	local v: any = form.verdict
	if v == nil or type(v.results) ~= "table" then
		return nil
	end
	for _, r in v.results do
		if r.type == kind then
			local hint: string? = nil
			local warning: string? = nil
			if r.result == "pass" then
				hint = "✓ " .. tostring(r.text)
			elseif r.result == "fail" then
				hint = "✗ " .. tostring(r.text)
			elseif r.result == "error" then
				warning = "⚠ " .. tostring(r.text)
			else
				hint = "Not checked: an earlier condition said no."
			end
			return { id = row_id, label = "Right now", hint = hint, warning = warning, control = { k = "action", act = "c_now", label = "Check again" } }
		end
	end
	return nil
end

-- The rows of the Only when page: one section per condition, each with its switch first.
local function only_when_sections(state: State, errs: { [string]: string }?): { P.Section }
	local form = state.form :: Form
	local errors: { [string]: string } = errs or {}
	local function warn(row: string): string?
		return if shown(form, row) then errors[row] else nil
	end

	local now_hint: string
	local v: any = form.verdict
	if form.checking == true then
		now_hint = "Checking…"
	elseif not only_when_on(form) then
		now_hint = "Nothing to check: this job always runs when due."
	elseif v ~= nil then
		now_hint = if v.ok == true then "A run would start now." else "A run would not start now: " .. tostring(v.text or "a condition said no") .. "."
	else
		now_hint = "Check runs every condition that's on, without starting anything." .. (if form.c_ask then " The AI check costs one model call." else "")
	end

	local branch_hint = "Enter picks one."
	if form.branches_for == nil then
		branch_hint = "Pick the job's folder on the Job page to list its branches."
	elseif form.branches ~= nil then
		branch_hint = string.format("%d %s in this folder.", #form.branches, if #form.branches == 1 then "branch" else "branches")
	elseif form.branches_err == nil then
		branch_hint = "Reading branches…"
	end
	local branch_warning = warn("c_branch")
	if branch_warning == nil and form.c_commits then
		branch_warning = form.branches_err
	end

	local days_values: { string } = {}
	for _, d in sorted_days(form.c_days) do
		table.insert(days_values, tostring(d))
	end
	local days_options: { any } = {}
	for i, d in DAY_ORDER do
		table.insert(days_options, { value = tostring(d), label = DAY_NAMES[i] })
	end
	local function time_control(row: string, m: number): { [string]: any }
		return { k = "choice", style = "menu", mono = true, value = tostring(m), options = { { value = tostring(m), label = M.time_label(row, m) } } }
	end

	local sections: { P.Section } = {
		{
			id = "now",
			title = nil,
			rows = {
				{
					id = "c_now",
					label = ROW_LABEL.c_now,
					hint = now_hint,
					control = if only_when_on(form) then { k = "action", act = "c_now", label = "Check now" } else { k = "keys", keys = C.arr({}) },
				},
			},
		},
		{
			id = "commits",
			title = "New commits",
			rows = {
				{
					id = "c_commits",
					label = ROW_LABEL.c_commits,
					hint = "Wait for new commits since the last successful run.",
					warning = warn("c_commits"),
					control = { k = "switch", on = form.c_commits },
				},
				{
					id = "c_branch",
					label = ROW_LABEL.c_branch,
					hint = "The first check records the branch and waits. Later runs give the agent the new commits. " .. branch_hint,
					warning = branch_warning,
					control = {
						k = "choice",
						style = "menu",
						value = form.c_branch,
						options = { { value = form.c_branch, label = if form.c_branch == "" then "This folder's current branch" else form.c_branch } },
					},
				},
				{
					id = "c_paths",
					label = ROW_LABEL.c_paths,
					hint = "Space-separated, inside the job's folder, e.g. src docs.",
					warning = warn("c_paths"),
					control = { k = "text", value = form.c_paths.text, placeholder = "Any folder", mono = true },
				},
			},
		},
		{
			id = "time",
			title = "Time",
			rows = {
				{
					id = "c_window",
					label = ROW_LABEL.c_window,
					hint = "Uses your " .. platform.machine() .. "'s local time.",
					warning = warn("c_window"),
					control = { k = "switch", on = form.c_window },
				},
				{
					id = "c_days",
					label = ROW_LABEL.c_days,
					warning = warn("c_days"),
					control = { k = "multi", values = days_values, options = days_options },
				},
				{
					id = "c_from",
					label = ROW_LABEL.c_from,
					warning = warn("c_from"),
					control = time_control("c_from", form.c_from),
				},
				{
					id = "c_to",
					label = ROW_LABEL.c_to,
					warning = warn("c_to"),
					control = time_control("c_to", form.c_to),
				},
				{
					id = "c_outside",
					label = ROW_LABEL.c_outside,
					warning = warn("c_outside"),
					control = {
						k = "choice",
						style = "segmented",
						value = if form.c_outside then "outside" else "inside",
						options = { { value = "inside", label = "When it may run" }, { value = "outside", label = "Quiet hours" } },
					},
				},
			},
		},
		{
			id = "limits",
			title = "Limits",
			rows = {
				{
					id = "c_limits",
					label = ROW_LABEL.c_limits,
					hint = "Cap this job's runs or spending per day or week.",
					warning = warn("c_limits"),
					control = { k = "switch", on = form.c_limits },
				},
				{
					id = "c_runs",
					label = ROW_LABEL.c_runs,
					hint = "Counts since midnight, or Monday for weekly limits. Test runs don't count.",
					warning = warn("c_runs"),
					control = number_control({ 1, 2, 3, 4, 5, 6, 8, 10, 12, 24 }, form.c_runs, function(n: number): string
						return if n == 1 then "1 run" else string.format("%d runs", n)
					end),
				},
				{
					id = "c_usd",
					label = ROW_LABEL.c_usd,
					hint = "Unknown costs use this job's typical cost.",
					warning = warn("c_usd"),
					control = number_control({ 0.5, 1, 2, 3, 5, 10, 20, 50 }, form.c_usd, money_label),
				},
				{
					id = "c_per",
					label = ROW_LABEL.c_per,
					warning = warn("c_per"),
					control = {
						k = "choice",
						style = "segmented",
						value = form.c_per,
						options = { { value = "day", label = "Day" }, { value = "week", label = "Week" } },
					},
				},
			},
		},
		{
			id = "check",
			title = "Your own check",
			rows = {
				{
					id = "c_check",
					label = ROW_LABEL.c_check,
					hint = "Run your script to decide whether there is work to do.",
					warning = warn("c_check"),
					control = { k = "switch", on = form.c_check },
				},
				{
					id = "c_script",
					label = ROW_LABEL.c_script,
					hint = "Runs in the job's folder with a run JSON file as its argument (30 s limit). Exit 0 runs; 1 skips; other exits block and notify you. Print REASON: for history, CONTEXT: for the agent, or CURSOR: for the next check. Saving approves this script; changes block runs until you save again.",
					warning = warn("c_script"),
					control = { k = "text", value = form.c_script.text, placeholder = "./scripts/has-work.sh", mono = true },
				},
			},
		},
		{
			id = "ask",
			title = "Ask an AI",
			rows = {
				{
					id = "c_ask",
					label = ROW_LABEL.c_ask,
					hint = "Ask a model after the other conditions pass.",
					warning = warn("c_ask"),
					control = { k = "switch", on = form.c_ask },
				},
				{
					id = "c_ask_prompt",
					label = ROW_LABEL.c_ask_prompt,
					hint = "Ask a yes/no question. The model sees the job, last run and other conditions' results, and can read the job's folder. Each check costs one model call, counted toward Limits.",
					warning = warn("c_ask_prompt"),
					control = { k = "text", value = summary_line(form.c_ask_prompt.text), placeholder = "Run only if there are open pull requests that need a review." },
				},
				{
					id = "c_ask_role",
					label = ROW_LABEL.c_ask_role,
					hint = "A small, fast model is usually enough.",
					warning = warn("c_ask_role"),
					changed = form.c_ask_role ~= "smol",
					defaultLabel = "@smol",
					control = { k = "choice", value = form.c_ask_role, options = { { value = form.c_ask_role, label = "@" .. form.c_ask_role } }, style = "menu" },
				},
			},
		},
	}
	-- After a Check now, each switched-on condition gets its own "Right now" row right after its switch.
	local NOW_FOR = { c_commits = { "c_commits_now", "commits" }, c_window = { "c_window_now", "window" }, c_limits = { "c_limits_now", "budget" }, c_check = { "c_check_now", "check" }, c_ask = { "c_ask_now", "ask" } }
	for _, sec in sections do
		local toggle = sec.rows[1]
		if toggle.control.k == "switch" and not toggle.control.on then
			-- Hide dependents, not their draft values. Navigation uses this same row set.
			sec.rows = { toggle }
		end
		for i, r in sec.rows do
			local nf = NOW_FOR[r.id]
			if nf ~= nil and r.control.on == true then
				local nr = now_row(form, nf[1], nf[2])
				if nr ~= nil then
					table.insert(sec.rows, i + 1, nr)
				end
				break
			end
		end
	end
	return sections
end

-- A Check now result stops applying as soon as anything it was based on changes.
local function clear_verdict(form: Form)
	form.verdict = nil
	form.checking = nil
	form.check_token = nil
end

-- A condition value changed: forget the last Check now, show its errors, drop its stale server errors.
local function cond_changed(form: Form)
	clear_verdict(form)
	form.touched.cond = true
	for row in C_ROWS do
		form.extra[row] = nil
	end
	form.extra["only_when.script"] = nil
	form.extra["only_when.ask"] = nil
	form.extra["only_when.ask_role"] = nil
end

M.only_when_on = only_when_on
M.only_when_sections = only_when_sections
M.clear_verdict = clear_verdict
M.cond_changed = cond_changed

return M
