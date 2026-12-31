--!strict
-- Live rows of the manager list: in-flight runs drawn with Tern's `agent` element (pulse, model, tool count, cost,
-- live timer, and a second line for what the agent does now) and upcoming rows with a live countdown.
-- Neither node is a list `item`, so selection is drawn with `mark = "pick"` and kept in state; clicks send the
-- `pick` and `open` actions (value = the row's item id), handled by mgr_list's event function.

local ui = tern.ui
local C = require("./mgr_common")
local jobs = require("./jobs")
local runner = require("./runner")
local session_tail = require("./session_tail")

local M = {}

type Row = C.Row

-- Under this many seconds a next run shows a ticking countdown instead of static "in 38m".
M.COUNTDOWN_S = 3600

local function clip(text: string, max: number): string
	local first = string.match(text, "^[^\r\n]*") or ""
	if (utf8.len(first) or #first) <= max then
		return first
	end
	return string.sub(first, 1, (utf8.offset(first, max) or max + 1) - 1) .. "…"
end

local function ms_since(now: number, t: number): number
	return math.max(0, math.floor((now - t) * 1000))
end

-- True when the row's next run is close enough for a countdown.
function M.counts_down(row: Row, now: number): boolean
	if row.sec ~= "upcoming" or row.js == nil then
		return false
	end
	local nxt: any = (row.js :: any).next_run
	return type(nxt) == "number" and nxt > now and nxt - now < M.COUNTDOWN_S
end

-- One in-flight run (needs you, running, queued or starting) as an `agent` node.
function M.agent_row(row: Row, now: number, tier: number, selected: boolean): Node
	local job: any = row.job
	local run: any = row.run
	local live: any = runner.live(run.run_id)
	local needs = row.sec == "needs"

	local since: number = run.started or run.state_since or run.created or now
	local msg: string? = nil
	local lm: any = if live ~= nil and live.last_message ~= nil then live.last_message else run.last_message
	if type(lm) == "string" and lm ~= "" then
		msg = lm
	end

	local look = C.state_look(if needs then "needs_you" else C.run_kind(run))
	local status = "running"
	local task: string? = nil
	-- A needs-you row's question: drawn whole under the row, wrapped to two lines, at every width.
	local question: string? = nil
	if needs then
		status = "idle"
		-- what omp waits for (an approval and its command, or the question), else the agent's last line
		local wait: any = run.wait
		local text = if type(wait) == "table" and (wait.kind == "approval" or wait.kind == "question")
			then session_tail.wait_text(wait)
			else msg or "Waiting for you."
		-- two lines show far less than 500 characters; the clamp's tooltip carries the rest
		question = clip(C.trim((string.gsub(text, "%s+", " "))), 500)
	elseif run.state == "launching" then
		status = "pending"
		task = "Starting…"
	elseif run.state == "scheduled" then
		status = "pending"
		task = (string.gsub(look.word, "^%l", string.upper))
	elseif msg ~= nil then
		-- The agent's latest line says more than the schedule, which the Upcoming row already shows.
		task = clip((string.gsub(msg, "%s+", " ")), 120)
	elseif tier >= 4 and job.cwd ~= nil and job.cwd ~= "" then
		task = C.tilde(job.cwd)
	else
		task = jobs.describe(job)
	end
	if tier < 2 then
		task = nil
	end

	local badges: { { text: string, tone: string? } } = {}
	if needs then
		local waited = if type(run.state_since) == "number" then run.state_since else since
		table.insert(badges, { text = look.word .. " · " .. C.span_text(now - waited), tone = look.tone })
	end
	if tier >= 3 then
		table.insert(badges, { text = "@" .. tostring(job.role) })
	end
	local mark = C.creator_mark(job, tier >= 3)
	if mark ~= nil then
		table.insert(badges, { text = mark })
	end

	local stats: { [string]: any } = { age = ms_since(now, since) }
	local model: string? = nil
	if live ~= nil or run.model ~= nil then
		local m: any = if live ~= nil and live.model ~= nil then live.model else run.model
		if type(m) == "string" and m ~= "" then
			model = m
		end
	end
	if tier >= 2 and live ~= nil then
		if type(live.tools) == "number" then
			stats.tools = live.tools
		end
		if tier >= 3 and type(live.requests) == "number" then
			stats.requests = live.requests
		end
	end
	if tier >= 3 then
		local cost: any = if live ~= nil and live.cost ~= nil then live.cost else run.cost
		if type(cost) == "number" then
			stats.cost = cost
		end
	end
	-- The model belongs in details; on a needs-you row it would crowd the question.
	if tier < 3 or needs then
		model = nil
	end

	local tool: { [string]: any }? = nil
	if status == "running" and tier >= 2 then
		if live ~= nil and live.tool ~= nil then
			local t: any = live.tool
			local entry: { [string]: any } = { name = t.name, intent = if type(t.detail) == "string" then clip(t.detail, 120) else "" }
			if type(t.since) == "number" then
				entry.age = ms_since(now, t.since)
			end
			tool = entry
		end
	end

	local props: { [string]: any } = {
		key = row.key,
		name = job.name,
		status = status,
		task = task,
		badges = badges,
		model = model,
		stats = stats,
		tool = tool,
		mark = if selected then "pick" else nil,
		actions = { click = "pick=" .. row.id, dblclick = "open=" .. row.id },
		aria = string.format("%s, %s", job.name, look.word),
	}
	if question == nil then
		return ui.node("agent", props)
	end
	-- Tern draws idle (needs you) and pending (queued) with the same hollow ring; the warning tone is the hook
	-- manager.css uses to draw ⚠ instead, so needs you never reads as queued.
	props.tone = look.tone
	return ui.node("agent", props, {
		C.with(ui.text({ ui.span(question) } :: Spans), { key = "q", role = "tas.needs-you-question", lines = 2 }),
	})
end

-- An upcoming row whose next run is under an hour away: the absolute time stays, the "in …" part is an `elapsed`
-- countdown that Tern ticks on its own ("in 38m 05s"), re-anchored on each render.
function M.countdown_row(row: Row, now: number, tier: number, selected: boolean, label: Spans, detail: string?): Node
	local js: any = row.js
	local nxt: number = js.next_run
	local soon = nxt - now < 300
	local tone = if soon then "accent" else "muted"
	local failed = require("./mgr_history").ensure((row.job :: any).id).failed
	-- Same parts as a list `item` (icon, label, detail, value); manager.css gives the row an item's metrics.
	local parts: { Node } = {
		ui.node("icon", { key = "i", name = if failed then "x-circle" else "clock", tone = if failed then "error" else "muted" }),
		C.with(ui.text(label), { key = "l" }),
		C.with(ui.text({ ui.span(detail or "", "muted") } :: Spans), { key = "d", grow = 1, shrink = 1 }),
	}
	-- A no-break space: a plain one ending the text node is dropped in the gapless row ("in57m").
	local at = (if tier >= 3 then C.when_text(nxt, now) .. " · " else "") .. "in\u{00A0}"
	table.insert(parts, ui.node("row", { key = "w", gap = "none" }, {
		C.with(ui.text({ ui.span(at, tone .. " mono") } :: Spans), { key = "at" }),
		ui.node("elapsed", { key = "in", role = if soon then "tas.countdown-soon" else "tas.countdown", age = -(nxt - now) * 1000 }),
	}))
	return ui.node("row", {
		key = row.key,
		role = "tas.soon",
		mark = if selected then "pick" else nil,
		actions = { click = "pick=" .. row.id, dblclick = "open=" .. row.id },
		aria = string.format("%s, next run in %s", (row.job :: any).name, C.span_text(nxt - now)),
	}, parts)
end

-- The managers whose minute refresh is running.
local fresh: { [any]: boolean } = {}

-- Milliseconds until just past the next wall-clock minute.
function M.to_next_minute(): number
	return (60 - os.time() % 60) * 1000 + 500
end

-- Re-renders an open manager just after each minute, so the times drawn as text ("in 7h 49m", "now · 14:05",
-- "needs you · 3m", the form's "next … (in 2h)") are never more than a minute old; countdowns and run timers tick in
-- Tern on their own. Starts with the manager's first list or details view and stops when the block unmounts.
function M.keep_fresh(state: C.State)
	if fresh[state] then
		return
	end
	fresh[state] = true
	local function tick()
		if state.unmounted then
			fresh[state] = nil
			return
		end
		C.render(state)
		tern.timer(M.to_next_minute(), tick)
	end
	tern.timer(M.to_next_minute(), tick)
end

return M
