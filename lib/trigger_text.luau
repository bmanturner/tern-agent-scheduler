--!strict
-- lib/trigger_text.luau : the words for an event trigger (pure). `describe` turns a job's `on` into the sentence the
-- form, the list and the details show ("When `npm test` fails in ~/app", "After nightly-tests fails"); `event` turns a
-- run's `trigger_event` into its "started by" text ("`npm test` failed in pane 3"). No requires, so either half loads it.

local M = {}

-- Event values, in the form's order, with the Event row's labels.
M.EVENTS = { "job", "command", "agent_done", "agent_needs_you" }
local EVENT_LABEL: { [string]: string } = {
	job = "After a job",
	command = "A command finishes",
	agent_done = "An agent finishes",
	agent_needs_you = "An agent needs you",
}
M.EVENT_LABEL = EVENT_LABEL

-- The outcomes each event can match, in the Match row's order, with their labels.
local OUTCOMES: { [string]: { string } } = {
	job = { "failed", "finished", "reported", "any" },
	command = { "failed", "finished", "any" },
	agent_done = { "finished", "failed", "any" },
}
M.OUTCOMES = OUTCOMES
local OUTCOME_LABEL: { [string]: { [string]: string } } = {
	job = { failed = "Fails", finished = "Finishes", reported = "Reports something", any = "Any of these" },
	command = { failed = "Fails", finished = "Succeeds", any = "Either" },
	agent_done = { finished = "Done", failed = "Error", any = "Either" },
}
M.OUTCOME_LABEL = OUTCOME_LABEL

-- The verb each outcome reads as in the sentence.
local VERB = {
	job = { failed = "fails", finished = "finishes", reported = "reports something", any = "runs" },
	command = { failed = "fails", finished = "succeeds", any = "finishes" },
	agent_done = { failed = "fails", finished = "finishes", any = "finishes or fails" },
}

-- The outcome an event matches when none was chosen.
function M.default_outcome(event: string): string
	return if event == "agent_done" then "finished" elseif event == "job" or event == "command" then "failed" else "any"
end

-- "2m", "1h", "1h 30m" for a duration in milliseconds (whole minutes, at least 1m).
function M.minutes(ms: number): string
	local m = math.max(1, math.floor(ms / 60000 + 0.5))
	if m < 60 then
		return string.format("%dm", m)
	elseif m % 60 == 0 then
		return string.format("%dh", m // 60)
	end
	return string.format("%dh %dm", m // 60, m % 60)
end

local function where(on: any, folder: string?): string
	if on.scope == "anywhere" then
		return "anywhere"
	elseif folder ~= nil and folder ~= "" then
		return "in " .. folder
	end
	return "in its folder"
end

local function trimmed(s: any): string
	return if type(s) == "string" then (string.gsub(string.gsub(s, "^%s+", ""), "%s+$", "")) else ""
end

-- The sentence for a job's `on`. `name_of` gives a job's name by id (nil when it's gone); `folder` is the job's folder
-- as shown (already shortened with ~).
function M.describe(on: any, name_of: (id: string) -> string?, folder: string?): string
	if type(on) ~= "table" then
		return "On event"
	end
	local event = on.event
	local outcome = if type(on.outcome) == "string" then on.outcome else M.default_outcome(tostring(event))
	if event == "job" then
		local name = if type(on.job) == "string" and on.job ~= "" then name_of(on.job) else nil
		local verb = (VERB.job :: any)[outcome] or VERB.job.any
		return string.format("After %s %s", name or "another job", verb)
	elseif event == "command" then
		local pattern = trimmed(on.pattern)
		local what = if pattern ~= "" then "`" .. pattern .. "`" else "a command"
		local verb = (VERB.command :: any)[outcome] or VERB.command.any
		local long = if type(on.min_ms) == "number" and on.min_ms > 0 then " after running at least " .. M.minutes(on.min_ms) else ""
		return string.format("When %s %s%s %s", what, verb, long, where(on, folder))
	elseif event == "agent_done" then
		local verb = (VERB.agent_done :: any)[outcome] or VERB.agent_done.any
		return string.format("When an agent %s %s", verb, where(on, folder))
	elseif event == "agent_needs_you" then
		return "When an agent needs you " .. where(on, folder)
	end
	return "On event"
end

-- A run's `trigger_event` ({kind, text, pane?, at, count?}) as its "started by" text: the event's phrase, its pane for
-- a command, and how many more events the 30 s debounce folded into the run.
function M.event(ev: any): string
	if type(ev) ~= "table" then
		return "an event"
	end
	local text = trimmed(ev.text)
	if text == "" then
		text = "an event"
	end
	if ev.kind == "command" and type(ev.pane) == "number" then
		text ..= string.format(" in pane %d", ev.pane)
	end
	local more = if type(ev.count) == "number" then ev.count - 1 else 0
	if more >= 1 then
		text ..= string.format(" and %d more", more)
	end
	return text
end

-- A skipped event's reason (`last_skipped.why`) in words.
local WHY = {
	cooldown = "cooldown",
	limit = "limit reached",
	only_when = "Only when said no",
	paused = "paused",
	loop = "too many jobs in a chain",
}
function M.why(code: any): string
	return (WHY :: any)[code] or (if type(code) == "string" then (string.gsub(code, "_", " ")) else "skipped")
end

return M
