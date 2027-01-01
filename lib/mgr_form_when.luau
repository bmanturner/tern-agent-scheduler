--!strict
-- The When row's two triggers: the schedule preview under Schedule, and the On event rows, their input as the job's
-- `on`, their sentence and event phrasing typed into Schedule.

local timefmt = require("./timefmt")
local C = require("./mgr_common")
local P = require("./mgr_prefs")
local textfield = require("./textfield")
local schedule = require("./schedule")
local cron = require("./cron")
local jobs = require("./jobs")
local K = require("./mgr_keys")
local trigger_text = require("./trigger_text")
local Rows = require("./mgr_form_rows")
local Model = require("./mgr_form_model")
local validate = require("./validate")

local M = {}

type Form = C.Form

local ROW_LABEL = Rows.ROW_LABEL
local number_control = Rows.number_control
local expand = Model.expand

-- The id of the job named `name` (any case), nil when there is none.
local function job_by_name(name: string): string?
	local want = string.lower(C.trim(name))
	for _, j in jobs.list() do
		if string.lower((j :: any).name) == want then
			return (j :: any).id
		end
	end
	return nil
end

-- Event phrasing parsed by schedule.parse_event as a seed's `on`, its job name resolved; the second value is the
-- name when no job has it.
local function parsed_on(parsed: any): ({ [string]: any }, string?)
	local on: { [string]: any } = table.clone(parsed.on)
	local missing: string? = nil
	if type(parsed.job_name) == "string" then
		on.job = job_by_name(parsed.job_name)
		if on.job == nil then
			missing = parsed.job_name
		end
	end
	return on, missing
end

-- The form's event trigger as the job's `on`.
function M.on_input(form: Form): { [string]: any }
	local ev = form.on_event
	local on: { [string]: any } = { event = ev }
	if ev == "job" then
		on.job = if form.on_job ~= "" then form.on_job else nil
	else
		on.scope = form.on_scope
	end
	if ev ~= "agent_needs_you" then
		on.outcome = form.on_outcome
	end
	if ev == "command" then
		on.pattern = C.trim(form.on_pattern.text)
		if form.on_long > 0 then
			on.min_ms = math.floor(form.on_long * 60000 + 0.5)
		end
	end
	on.cooldown_s = form.on_cooldown_s
	return on
end

-- The job's name by id for the event sentence.
local function name_of(id: string): string?
	local j: any = jobs.get(id)
	return if j ~= nil then j.name else nil
end

-- The form's event trigger as a sentence ("When `npm test` fails in ~/app").
function M.sentence(form: Form): string
	local folder = expand(form.folder.text)
	return trigger_text.describe(M.on_input(form), name_of, if folder ~= "" then C.tilde(folder) else nil)
end

local function interval_text(secs: number): string
	if secs % 3600 == 0 then
		return string.format("Every %dh", secs // 3600)
	end
	return string.format("Every %dm", secs // 60)
end

local function next_pair(ups: { number }, now: number): string
	local parts: { string } = {}
	if ups[1] ~= nil then
		table.insert(parts, string.format("next %s (%s)", C.abs(ups[1]), C.in_text(ups[1], now)))
	end
	if ups[2] ~= nil then
		local more: { string } = { C.abs(ups[2]) }
		if ups[3] ~= nil then
			table.insert(more, C.abs(ups[3]))
		end
		table.insert(parts, "then " .. table.concat(more, " · "))
	end
	return table.concat(parts, " · ")
end

-- The hint under the When row: reading, next dates, time zone. Empty when the input doesn't parse.
function M.preview(form: Form): string
	local now = C.now()
	local text = C.trim(form.when.text)
	if text == "" then
		return "For example weekdays 9am, every 2h, in 30m, or a cron like 0 9 * * 1-5."
	end
	-- an edited job's stored schedule while Save keeps it: its time, not a new reading of the words
	local job: any = if form.id ~= nil then jobs.get(form.id) else nil
	local rec: any
	if job ~= nil and validate.keeps_schedule(job.schedule, form.when.text, Model.new_time(form)) then
		rec = job.schedule
	else
		rec = schedule.parse(text, now)
	end
	if rec == nil then
		return if schedule.parse_event(text) ~= nil then "An event, not a schedule: Enter turns When to On event." else ""
	end
	local tz = timefmt.date("%Z", now)
	if rec.kind == "manual" then
		return "Manual only · runs when you press " .. K.word("manager-run-now", "Run now") .. ". Never on a schedule."
	elseif rec.kind == "once" then
		local at: number = rec.run_at or now
		return string.format("Once · %s (%s) · runs one time, then stays here as finished · %s", C.abs(at), C.in_text(at, now), tz)
	elseif rec.kind == "interval" then
		local secs: number = rec.secs or 0
		local anchor: number = rec.anchor_at or now - now % 60
		local ups: { number } = {}
		local t = now
		for _ = 1, 3 do
			t = cron.next_interval(anchor, secs, t)
			table.insert(ups, t)
		end
		return string.format("%s · %s · %s", interval_text(secs), next_pair(ups, now), tz)
	end
	local spec = cron.parse(rec.expr)
	if spec == nil then
		return ""
	end
	local reading = cron.describe(spec)
	local lead = if string.match(text, "^[%d%*@]") then "Reads as: " .. reading else reading
	local ups = cron.upcoming(spec, 3, now, 3000)
	return string.format("%s · %s · %s", lead, next_pair(ups, now), tz)
end

-- The On event rows: Event, what it matches (the job it follows, or the command and its result, or the agent's
-- result) and Where (not for After a job, which is the other job's business).
local function event_rows(form: Form, warn: (string) -> string?): { P.Row }
	local ev = form.on_event
	local event_options: { any } = {}
	for _, e in trigger_text.EVENTS do
		table.insert(event_options, { value = e, label = trigger_text.EVENT_LABEL[e] })
	end
	local cooldown = trigger_text.minutes((form.on_cooldown_s or 300) * 1000)
	local rows: { P.Row } = {
		{
			id = "on_event",
			label = ROW_LABEL.on_event,
			hint = string.format(
				"Events that happen while Tern isn't running are lost; nothing catches up. After a run starts, more events are skipped for %s.",
				cooldown
			),
			warning = warn("on_event"),
			control = { k = "choice", value = ev, options = event_options, style = "menu" },
		},
	}
	if ev == "job" then
		local others: { any } = {}
		for _, j in jobs.list() do
			local job: any = j
			if job.id ~= form.id then
				table.insert(others, { value = job.id, label = job.name })
			end
		end
		table.sort(others, function(a: any, b: any)
			return string.lower(a.label) < string.lower(b.label)
		end)
		if form.on_job ~= "" and jobs.get(form.on_job) == nil then
			table.insert(others, 1, { value = form.on_job, label = "A deleted job" })
		end
		local options: { any } = if form.on_job == "" then { { value = "", label = "Pick a job" } } else {}
		for _, o in others do
			table.insert(options, o)
		end
		table.insert(rows, {
			id = "on_job",
			label = ROW_LABEL.on_job,
			hint = if #others == 0 then "Make the job it follows first." else "Runs after this job's runs.",
			warning = warn("on_job"),
			control = { k = "choice", value = form.on_job, options = options, style = "menu" },
		})
	elseif ev == "command" then
		table.insert(rows, {
			id = "on_pattern",
			label = ROW_LABEL.on_pattern,
			hint = "Matched against the whole command line; * matches anything, as in pytest*. Needs Tern's shell integration in that pane.",
			warning = warn("on_pattern"),
			control = { k = "text", value = form.on_pattern.text, placeholder = "npm test", mono = true },
		})
	end
	local outcomes: { string }? = trigger_text.OUTCOMES[ev]
	if outcomes ~= nil then
		local labels: { [string]: string } = trigger_text.OUTCOME_LABEL[ev]
		local options: { any } = {}
		for _, o in outcomes do
			table.insert(options, { value = o, label = labels[o] })
		end
		table.insert(rows, {
			id = "on_outcome",
			label = ROW_LABEL.on_outcome,
			hint = if ev == "job"
				then "Reports something means it finished and wasn't quiet."
				elseif ev == "command" then "Succeeds means it exited with status 0."
				else "Error means the agent stopped on an error.",
			warning = warn("on_outcome"),
			control = { k = "choice", value = form.on_outcome, options = options, style = "menu" },
		})
	end
	if ev == "command" then
		local num = number_control({ 1, 2, 5, 10, 15, 30, 60 }, if form.on_long > 0 then form.on_long else nil, function(n: number): string
			return trigger_text.minutes(n * 60000)
		end)
		num.labels["0"] = "Any time"
		table.insert(rows, {
			id = "on_long",
			label = ROW_LABEL.on_long,
			hint = "Only commands that ran this long.",
			warning = warn("on_long"),
			changed = form.on_long > 0,
			defaultLabel = "Any time",
			control = num,
		})
	end
	if ev ~= "job" then
		table.insert(rows, {
			id = "on_scope",
			label = ROW_LABEL.on_scope,
			hint = if form.on_scope == "anywhere" then "Any folder on this computer." else "The job's folder and the folders below it.",
			warning = warn("on_scope"),
			control = {
				k = "choice",
				style = "segmented",
				value = form.on_scope,
				options = { { value = "folder", label = "This folder" }, { value = "anywhere", label = "Anywhere" } },
			},
		})
	end
	return rows
end

-- Event phrasing typed in the Schedule row ("after nightly-tests fails", "when npm test fails"): When turns to On
-- event with the rows it produced; the Schedule text goes back to what it was.
local function use_event_text(form: Form, f: textfield.Field, initial: string): boolean
	local parsed = schedule.parse_event(f.text)
	if parsed == nil then
		return false
	end
	local on, missing = parsed_on(parsed)
	textfield.set(f, initial)
	form.trigger = "event"
	form.on_event = on.event
	form.on_outcome = if type(on.outcome) == "string" then on.outcome else trigger_text.default_outcome(on.event)
	form.on_job = if type(on.job) == "string" then on.job else ""
	if type(on.pattern) == "string" then
		textfield.set(form.on_pattern, on.pattern)
	end
	form.on_long = if type(on.min_ms) == "number" then on.min_ms / 60000 else 0
	form.on_scope = if on.scope == "anywhere" then "anywhere" else "folder"
	form.extra.on_job = if missing ~= nil then string.format("No job named %s. Pick the job it follows.", missing) else nil
	form.touched.trigger = true
	form.touched.on_job = missing ~= nil
	form.focus = "trigger"
	return true
end

local function next_text(job_id: string): string
	local job: any = jobs.get(job_id)
	if job ~= nil and type(job.on) == "table" then
		return trigger_text.describe(job.on, name_of, if job.cwd ~= "" then C.tilde(job.cwd) else nil)
	end
	local js: any = jobs.state(job_id)
	local nxt = if type(js) == "table" then js.next_run else nil
	if type(nxt) == "number" then
		return "Next " .. C.abs(nxt)
	end
	return "Manual only"
end

M.parsed_on = parsed_on
M.event_rows = event_rows
M.use_event_text = use_event_text
M.next_text = next_text

return M
