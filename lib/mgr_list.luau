--!strict
local timefmt = require("./timefmt")
-- Manager list mode (UX §3): Needs you / Needs fixing / Running / Upcoming / Paused & finished, the empty state with
-- three example jobs, the dock (context line, action badges, key hints) and the list keys.

local ui = tern.ui
local C = require("./mgr_common")
local A = require("./mgr_actions")
local F = require("./mgr_form")
local S = require("./mgr_sheets")
local jobs = require("./jobs")
local Live = require("./mgr_live")
local runner = require("./runner")
local store = require("./store")
local validate = require("./validate")
local platform = require("./platform")
local conditions = require("./conditions")
local cond_eval = require("./cond_eval")
local trigger_text = require("./trigger_text")

local T = require("./mgr_timeline")
local D = require("./mgr_detail")
local H = require("./mgr_history")
local K = require("./mgr_keys")
local L = {}

type State = C.State
type Row = C.Row

export type Sec = { id: string, title: string, rows: { Row }, collapsed: boolean, count: number }
export type Model = {
	sections: { Sec },
	flat: { Row },
	by_id: { [string]: Row },
	active: number,
	running: number,
	needs: number,
	total: number,
	next_job: any?,
	next_at: number?,
	quiet: string?,
	unseen: boolean,
}

-- Each split column's basis in the viewer's own character cells: two of them and the gap fit side by side from about
-- 115 cells, so a pane that chose the split (C.SPLIT_COLS) looks as before, and a narrower viewer stacks them.
local SPLIT_BASIS = "56ch"

-- Setup checks that inform but never mean the scheduler is broken (UX §6.2).
local INFO_ROWS: { [string]: boolean } = { roles = true, login = true, notifications = true }

-- Classic layout's sections, in the timeline's sentence case.
local SEC_TITLES: { [string]: string } = {
	needs = "Needs you",
	fix = "Needs fixing",
	running = "Running",
	upcoming = "Next runs",
	paused = "Paused & finished",
}

local EXAMPLES = {
	{
		name = "TODO sweep",
		when = "weekdays 12:30",
		about = "Find and rank TODO/FIXME comments",
		cost = "~$0.10",
		prompt = "Search this project for TODO and FIXME comments. Group them by file, mark any that look urgent or stale, and list the five that matter most. If there are none, say so in one line. Don't change any files.",
	},
	{
		name = "Docs check",
		when = "fri 13:00",
		about = "Compare README and docs with the code",
		cost = "~$0.10",
		prompt = "Read the README and the docs folder and compare them with the code in this project. List statements that look out of date or wrong, with the file and line. Don't change any files.",
	},
	{
		name = "Dependency audit",
		when = "mon 12:30",
		about = "Report outdated or vulnerable packages",
		cost = "~$0.10",
		prompt = "Run `npm outdated` and `npm audit` in this project. Write a short report: what to update now, what can wait. Don't change any files.",
	},
}

-- Model ---------------------------------------------------------------------------------------------------

local function collapsed(state: State, sec: string): boolean
	local v = state.folds[sec]
	if v ~= nil then
		return v
	end
	return sec == "paused"
end

local function run_job(run: any): any
	local job: any = jobs.get(run.job_id)
	if job ~= nil then
		return job
	end
	return { id = run.job_id, name = run.job_name or "deleted job", role = run.role or "default", cwd = run.cwd or "", created_by = "user" }
end

function L.model(state: State, frame_now: number?): Model
	local now = frame_now or C.now()
	local secs: { [string]: { Row } } = { needs = {}, fix = {}, running = {}, upcoming = {}, paused = {} }
	local inflight_jobs: { [string]: boolean } = {}

	for _, r in runner.inflight() do
		local run: any = r
		inflight_jobs[run.job_id] = true
		local sec = if run.state == "needs_input" then "needs" else "running"
		table.insert(secs[sec], {
			sec = sec,
			key = run.run_id,
			id = C.item_id(sec, run.run_id),
			kind = "run",
			job = run_job(run),
			run = run,
			js = nil,
		})
	end

	local upcoming: { { row: Row, at: number } } = {}
	local active = 0
	for _, j in jobs.list() do
		local job: any = j
		local js: any = jobs.state(job.id)
		local last: any = js.last_run
		local watch_err: any = if type(js.watch) == "table" and type(js.watch.conditions) == "table" then js.watch.conditions.err else nil
		local blocked = js.paused_reason == "blocked"
			or js.paused_reason == "conditions"
			or (
				job.enabled ~= false
				and type(last) == "table"
				and last.state == "blocked"
				and not inflight_jobs[job.id]
				and not (last.reason_code == "cond_error" and watch_err == nil)
			)
		local sec: string
		if blocked then
			sec = "fix"
		elseif job.enabled == false or js.done == true then
			sec = "paused"
		else
			sec = "upcoming"
			active += 1
		end
		local row: Row = { sec = sec, key = job.id, id = C.item_id(sec, job.id), kind = "job", job = job, run = nil, js = js }
		if sec == "upcoming" then
			table.insert(upcoming, { row = row, at = if type(js.next_run) == "number" then js.next_run else math.huge })
		else
			table.insert(secs[sec], row)
		end
	end
	table.sort(upcoming, function(a: { row: Row, at: number }, b: { row: Row, at: number })
		if a.at ~= b.at then
			return a.at < b.at
		end
		return string.lower((a.row.job :: any).name) < string.lower((b.row.job :: any).name)
	end)
	for _, u in upcoming do
		table.insert(secs.upcoming, u.row)
	end
	for _, bad in jobs.invalid() do
		local row: Row = {
			sec = "fix",
			key = bad.id,
			id = C.item_id("fix", bad.id),
			kind = "invalid",
			job = { id = bad.id, name = bad.name },
			run = nil,
			js = nil,
			error = bad.error,
		}
		table.insert(secs.fix, row)
	end

	local model: Model = {
		sections = {},
		flat = {},
		by_id = {},
		active = active,
		running = #secs.running,
		needs = #secs.needs,
		total = #jobs.list() + #jobs.invalid(),
		next_job = nil,
		next_at = nil,
		quiet = nil,
		unseen = false,
	}
	-- While everything is paused nothing is next: no "next" in the header, the quiet line or the dock.
	local paused_all = jobs.paused_all()
	if not paused_all and #upcoming > 0 and upcoming[1].at ~= math.huge then
		model.next_job = upcoming[1].row.job
		model.next_at = upcoming[1].at
	end
	for _, id in { "needs", "fix", "running", "upcoming", "paused" } do
		local rows = secs[id]
		if #rows > 0 then
			local title = if id == "upcoming" and paused_all then "Paused: would run next" else SEC_TITLES[id]
			local sec: Sec = { id = id, title = title, rows = rows, collapsed = collapsed(state, id), count = #rows }
			table.insert(model.sections, sec)
			for _, row in rows do
				model.by_id[row.id] = row
				if not sec.collapsed then
					table.insert(model.flat, row)
				end
			end
		end
	end
	if jobs.settings().manager_layout == "classic" then
		for _, j in jobs.list() do
			if H.ensure(j.id).pending.total > 0 then model.unseen = true; break end
		end
		return model
	end
	return T.model(state, model, now)
end

local function find_selected(state: State, model: Model): Row?
	local sel = state.sel
	if sel == nil then
		return nil
	end
	local row = model.by_id[C.item_id(sel.sec, sel.key)]
	if row ~= nil then
		for _, f in model.flat do
			if f == row then
				return row
			end
		end
	end
	-- The row moved section (paused, resumed, finished): follow the job.
	for _, f in model.flat do
		if f.key == sel.key then
			return f
		end
	end
	return nil
end

-- The row a fresh manager selects: the first run that needs you, else the newest new failure, else the newest new
-- result, else the first row.
local function default_row(model: Model): Row?
	local failure: Row?, newest: Row? = nil, nil
	local failure_at, newest_at = -1, -1
	for _, r in model.flat do
		if r.sec == "needs" then
			return r
		elseif r.kind == "result" and type(r.run) == "table" then
			local at = T.result_at(r.run)
			if H.failed(r.run) and at > failure_at then
				failure, failure_at = r, at
			end
			if at > newest_at then
				newest, newest_at = r, at
			end
		end
	end
	return failure or newest or model.flat[1]
end

-- Makes the selection valid: the same row, else the one now at its index, else (nothing selected yet) the default.
function L.sync(state: State, model: Model): Row?
	local row = find_selected(state, model)
	if row == nil and #model.flat > 0 then
		row = if state.sel == nil then default_row(model) else model.flat[math.clamp(state.sel_idx, 1, #model.flat)]
	end
	if row ~= nil then
		state.sel = { sec = row.sec, key = row.key }
		for i, f in model.flat do
			if f == row then
				state.sel_idx = i
			end
		end
	else
		state.sel = nil
	end
	return row
end

local function move_to(state: State, model: Model, idx: number): boolean
	local row = model.flat[idx]
	if row == nil then
		return false
	end
	if state.sel ~= nil and state.sel.sec == row.sec and state.sel.key == row.key then
		return false
	end
	state.sel = { sec = row.sec, key = row.key }
	state.sel_idx = idx
	return true
end

-- Rows ----------------------------------------------------------------------------------------------------

local function last_text(last: any, now: number): string
	if type(last) ~= "table" then
		return "— never run"
	end
	local t: number = last.started or last.slot or now
	local kind = C.run_kind(last)
	local look = C.state_look(kind)
	return string.format("%s %s%s", look.glyph, C.when_text(t, now), if kind ~= "finished" then " " .. look.word else "")
end

local function clip(text: string, max: number): string
	local first = string.match(text, "^[^\r\n]*") or ""
	if (utf8.len(first) or #first) <= max then
		return first
	end
	return string.sub(first, 1, (utf8.offset(first, max) or max + 1) - 1) .. "…"
end

-- The creator mark (`by Carly`, `by <source>`, `by script`) is the only sign a job wasn't made in the manager, so it
-- stays at every width: the role chip goes first, and below tier 3 the mark shrinks to a glyph.
local function job_label(job: any, tier: number): Spans
	local spans: { Span | string } = { ui.span(job.name, "strong") }
	if tier >= 3 then
		table.insert(spans, ui.span("  @" .. tostring(job.role), "muted"))
	end
	local mark = C.creator_mark(job, tier >= 3)
	if mark ~= nil then
		table.insert(spans, ui.span("  " .. mark, "muted"))
	end
	return spans
end

-- "only when <conditions>" for a job row, or nil when the job has none.
local function only_when_part(job: any): string?
	if type(job.conditions) == "table" and #job.conditions > 0 then
		return "only when " .. conditions.describe(job.conditions)
	end
	return nil
end

local function item_node(row: Row, now: number, tier: number, paused_all: boolean): Node
	local job: any = row.job
	local props: { [string]: any } = { key = row.key, role = "tas.job-row" }
	local detail_parts: { string } = {}
	local value: string = ""
	local sec = row.sec
	if sec == "rest" then
		sec = if row.kind == "invalid" or (row.js and (row.js.paused_reason == "blocked" or row.js.paused_reason == "conditions")) then "fix" elseif job.schedule.kind == "manual" and job.enabled ~= false then "manual" else "paused"
	end
	if sec == "fix" then
		-- Its own role: a narrow viewer keeps this row's reason (manager.css).
		props.role = "tas.fix-row"
	end

	if row.kind == "invalid" then
		props.label = { ui.span(job.name, "strong") }
		props.detail = { ui.span(row.error or "Can't be read.", "muted") }
		props.value = { ui.span(C.state_look("needs_fixing").word, "muted") }
		props.icon = "shield-alert"
		props.tone = "warning"
		props.aria = job.name .. ", " .. (row.error or "can't be read")
		return ui.node("item", props)
	end

	if row.kind == "run" then
		local run: any = row.run
		local since: number = run.started or run.created or now
		if sec == "needs" and type(run.state_since) == "number" then
			since = run.state_since
		end
		local look = C.state_look(C.run_kind(run))
		if sec == "needs" then
			props.icon = "warn"
			props.tone = "warning"
			local msg: any = run.last_message
			table.insert(detail_parts, if type(msg) == "string" and msg ~= "" then clip(msg, 70) else "Waiting for you.")
			value = look.word .. " · " .. C.span_text(now - since)
		else
			props.icon = "activity"
			props.tone = "accent"
			if run.state == "launching" then
				table.insert(detail_parts, "Starting…")
				value = look.word
			elseif run.state == "scheduled" then
				table.insert(detail_parts, "Queued")
				value = look.word
			else
				local msg: any = run.last_message
				table.insert(detail_parts, if type(msg) == "string" and msg ~= "" then clip(msg, 70) else jobs.describe(job))
				value = look.word .. " " .. C.span_text(now - since)
			end
		end
		if tier >= 4 and job.cwd ~= "" then
			table.insert(detail_parts, C.tilde(job.cwd))
		end
	else
		local js: any = row.js or {}
		-- An event job: its sentence is the value, so the detail leads with its state instead of repeating it.
		local on: any = if type(job.on) == "table" then job.on else nil
		local waiting = on ~= nil and sec == "upcoming" and not paused_all
		if tier >= 2 then
			if waiting then
				local look = C.state_look("waiting_event")
				table.insert(detail_parts, look.glyph .. " " .. look.word)
			else
				table.insert(detail_parts, jobs.describe(job))
			end
			local cond = only_when_part(job)
			if cond ~= nil then
				table.insert(detail_parts, cond)
				if tier >= 3 then
					local ok, s = pcall(cond_eval.spend, job.id, "day", now)
					if ok and type(s) == "table" and s.runs > 0 then
						table.insert(detail_parts, string.format("$%.2f today", s.usd))
					end
				end
			end
			table.insert(detail_parts, last_text(js.last_run, now))
		end
		if tier >= 4 and not (waiting and on.event ~= "job" and on.scope ~= "anywhere") then
			-- (an event job's sentence already names its folder)
			table.insert(detail_parts, C.tilde(job.cwd))
		end
		local W: any = if type(js.watch) == "table" then js.watch.conditions else nil
		if type(W) == "table" and type(W.skips) == "table" and (tonumber(W.skips.n) or 0) >= 50 then
			local last_run: any = js.last_run
			local since: number = (type(last_run) == "table" and last_run.ended) or job.created_at or now
			if now - since >= 14 * 86400 then
				detail_parts = {
					string.format("Hasn't run since %s: %s (%d checks)", timefmt.date("%b %d", since), tostring(W.skips.text), W.skips.n),
				}
			end
		end
		if sec == "fix" then
			props.icon = "shield-alert"
			props.tone = "warning"
			local last: any = js.last_run
			if type(last) == "table" and type(last.reason) == "string" and last.reason ~= "" then
				detail_parts = { clip(last.reason, 90) }
			end
			value = C.state_look("needs_fixing").word
		elseif sec == "paused" then
			if js.paused_reason == "failures" then
				props.icon = "x-circle"
				props.tone = "error"
				value = "paused after failures"
			elseif js.done == true then
				props.icon = "check"
				props.tone = "muted"
				value = "finished"
			elseif js.paused_reason == "script" then
				props.icon = "pause"
				props.tone = "muted"
				value = "paused by " .. C.paused_by(js)
			else
				props.icon = "pause"
				props.tone = "muted"
				value = C.state_look("paused").word
			end
		elseif paused_all and sec == "upcoming" then
			-- Pause all: what would run next, in order, but paused and with no countdown.
			props.icon = "pause"
			props.tone = "muted"
			value = C.state_look("paused").word
		else
			local last: any = js.last_run
			local failed = H.ensure(job.id).failed
			if failed and not (type(last) == "table" and (last.state == "failed" or last.state == "timed_out")) then table.insert(detail_parts, "✗ Previous failure") end
			props.icon = if failed then "x-circle" elseif on ~= nil then "bolt" else "clock"
			props.tone = if failed then "error" else "muted"
			local nxt: any = js.next_run
			if on ~= nil then
				-- The sentence where a scheduled job shows its countdown; narrow panes keep the state word.
				value = if tier >= 3
					then trigger_text.describe(on, function(id: string): string?
						local j: any = jobs.get(id)
						return if j ~= nil then j.name else nil
					end, if tier >= 4 and job.cwd ~= "" then C.tilde(job.cwd) else nil)
					else C.state_look("waiting_event").word
			elseif type(nxt) == "number" then
				value = if tier >= 3 then C.when_text(nxt, now) .. " · " .. C.in_text(nxt, now) else C.in_text(nxt, now)
			else
				value = "manual"
			end
		end
	end
	props.label = job_label(job, tier)
	if tier >= 2 and #detail_parts > 0 then
		props.detail = { ui.span(table.concat(detail_parts, " · "), "muted") }
	end
	-- Accent only for a fire under 5 minutes away (UX §8.1); everything else scheduled is muted.
	local tone = "muted"
	local js_next: any = if row.js ~= nil then (row.js :: any).next_run else nil
	if sec == "needs" then
		tone = "warning"
	elseif sec == "running" then
		tone = "num"
	elseif sec == "upcoming" and not paused_all and type(js_next) == "number" and js_next - now < 300 then
		tone = "accent"
	end
	if row.kind == "job" and sec == "upcoming" and not paused_all and Live.counts_down(row, now) then
		-- Under an hour away: the same parts with a countdown Tern ticks on its own.
		return Live.countdown_row(row, now, tier, false, props.label, if tier >= 2 and #detail_parts > 0 then table.concat(detail_parts, " · ") else nil)
	end
	-- Words in sans: an event job's sentence isn't a time.
	local event_value = row.kind == "job" and sec == "upcoming" and not paused_all and type(job.on) == "table"
	props.value = { ui.span(value, if event_value then "muted" else tone .. " mono") }
	props.aria = string.format("%s, %s", job.name, value)
	return ui.node("item", props)
end

-- Dock ------------------------------------------------------------------------------------------------------

local DATA_TEXT: { [string]: string } = {
	damaged = "Saved data is damaged, so jobs are paused. Start fresh moves it to the backups folder, or open the data folder to repair it by hand.",
	newer = "Saved by a newer Agent Scheduler. Reinstall that version to run your jobs; nothing was changed.",
}

-- "damaged" or "newer" (saved by a newer Agent Scheduler) while the store refuses writes (EN §2.2.4), else nil.
-- Only damaged data offers Start fresh: newer data is valid and stays as it is.
local function data_problem(): string?
	local ok, health = pcall(store.health)
	if ok and (health == "damaged" or health == "newer") then
		return health
	end
	return nil
end

-- A menu entry for a dock action (`act=value`, or `act` alone), with the same label and keycaps as its button.
local function menu_entry(act: string, value: string?, label: string, keys: { string }, danger: boolean?): { [string]: any }
	return { id = act .. (if value then "=" .. value else ""), label = label, keys = if #keys > 0 then keys else nil, danger = if danger then true else nil }
end

-- The dock: the selected job's actions, then the manager's own. The job group shows Open, Run now, Edit and Pause,
-- and its More menu holds the rest (Delete last); an armed Delete comes out as a filled "Delete <job>?" button, so
-- the second press is one click. The manager group is New job (and Undo while it lasts) plus a … menu. Under 480px
-- (manager.css) the dock is Open, Run now and one More menu holding everything else, plus Undo.
local function row_badges(state: State, row: Row?, model: Model): { Node }
	local out: { Node } = {}
	local function add(label: string, keys: { string }, act: string, value: string?, variant: ButtonVariant?, role: string?)
		local b = C.action_button(label, keys, variant or "default", act, act, value)
		table.insert(out, if role ~= nil then C.with(b, { role = role }) else b)
	end
	local problem = data_problem()
	if problem == "damaged" then
		add("Start fresh", {}, "start_fresh", nil, "danger")
	end
	if problem ~= nil then
		add("Open data folder", {}, "open_data", nil)
	end
	local job_more: { any } = {}
	if row ~= nil then
		local job: any = row.job
		local armed = state.armed == job.id
		local delete_label = C.delete_label(state, job.id, tostring(job.name))
		if row.kind ~= "invalid" then
			add("Open", K.caps("manager-open"), "details", job.id, "primary")
			add("Run now", K.caps("manager-run-now"), "run", job.id)
			add("Edit", K.caps("manager-edit"), "edit", job.id, nil, "tas.dock-wide")
			add(if job.enabled == false then "Resume" else "Pause", K.caps("manager-pause"), "pause", job.id, nil, "tas.dock-wide")
			job_more = A.more_entries(state, job.id)
			table.insert(out, ui.node("menu", { key = "more", role = "tas.dock-wide", text = "More", caret = true, title = "More for " .. tostring(job.name), items = job_more }))
			if armed then
				add(delete_label, K.caps("manager-delete"), "delete", job.id, "danger", "tas.delete-armed")
			end
		else
			-- A job that can't be read has one action, so Delete stays a button; it fills once armed.
			local variant: ButtonVariant = if armed then "danger" else "default"
			add(delete_label, K.caps("manager-delete"), "delete", job.id, variant, if armed then "tas.delete-armed" else nil)
		end
	end
	local paused_all = jobs.paused_all()
	local global_more: { any } = {}
	if model.unseen then table.insert(global_more, menu_entry("seen", nil, "Mark all seen", K.caps("manager-mark-seen"))) end
	table.insert(global_more, menu_entry("settings", nil, "Settings", K.caps("manager-settings")))
	table.insert(global_more, menu_entry("help", nil, "Help", K.caps("manager-help")))
	table.insert(global_more, "-")
	table.insert(global_more, menu_entry("pause_all", nil, if paused_all then "Resume all" else "Pause all", K.caps("manager-pause-all")))
	-- The phone dock's one menu: the job's other actions, then the manager's.
	local phone: { any } = {}
	if row ~= nil and row.kind ~= "invalid" then
		local job: any = row.job
		table.insert(phone, menu_entry("edit", job.id, "Edit", K.caps("manager-edit")))
		table.insert(phone, menu_entry("pause", job.id, if job.enabled == false then "Resume" else "Pause", K.caps("manager-pause")))
		for _, e in job_more do table.insert(phone, e) end
		table.insert(phone, "-")
	end
	table.insert(phone, menu_entry("new", nil, "New job", K.caps("manager-new-job")))
	for _, e in global_more do table.insert(phone, e) end
	table.insert(out, ui.node("menu", { key = "more-all", role = "tas.dock-phone", text = "More", caret = true, title = "More actions", items = phone }))
	local job_actions = out
	out = {}
	add("New job", K.caps("manager-new-job"), "new", nil)
	if state.undo_until ~= nil and tern.now() < state.undo_until then add("Undo", K.caps("manager-undo"), "undo", nil, nil, "tas.dock-undo") end
	table.insert(out, ui.node("menu", { key = "more-manager", trigger = "quiet", title = "Settings, help and Pause all", items = global_more }))
	return { ui.node("row", { key = "job-actions", role = "tas.dock-job", gap = "sm" }, job_actions), ui.node("row", { key = "global-actions", role = "tas.dock-global", gap = "sm" }, out) }
end

local function setup_failing(): boolean
	local ok, health = pcall(runner.health)
	if not ok or type(health) ~= "table" then
		return false
	end
	local rows: any = (health :: any).setup
	if type(rows) ~= "table" then
		return false
	end
	for _, r in rows do
		if r.ok == false and not INFO_ROWS[r.id] then
			return true
		end
	end
	return false
end

local function setup_line(): Node
	return ui.node("row", { key = "ctx", gap = "md", wrap = true }, {
		ui.text({ ui.span("Agent Scheduler needs attention", "warning") } :: Spans),
		C.action_button("Check setup", {}, "default", "setup", "setup", nil, "sm"),
	})
end

local function context_line(state: State, model: Model, row: Row?): Node
	local now = C.now()
	local armed = state.armed
	if armed ~= nil then
		local job: any = jobs.get(armed)
		if job ~= nil then
			local running = #A.runs_of(armed) > 0
			-- From a result or a run, say that Delete takes the whole job: there is no deleting a single result.
			local from_run = row ~= nil and (row.kind == "result" or row.kind == "run")
			local text = if running
				then string.format("%s is running. %s again stops it and deletes the whole job, or esc to keep it.", job.name, K.word("manager-delete", "Delete"))
				elseif from_run then string.format("Press %s again to delete the whole job %s, not just this run, or esc to keep it.", K.word("manager-delete", "Delete"), job.name)
				else string.format("Press %s again to delete %s, or esc to keep it.", K.word("manager-delete", "Delete"), job.name)
			return C.text({ ui.span(text, "warning") } :: Spans, "ctx")
		elseif row ~= nil and row.kind == "invalid" and row.key == armed then
			return C.text({ ui.span(string.format("Press %s again to remove %s, or esc to keep it.", K.word("manager-delete", "Delete"), (row.job :: any).name), "warning") } :: Spans, "ctx")
		end
	end
	if state.notice ~= nil and tern.now() - state.notice_at < 6000 then
		return C.text({ ui.span(state.notice, state.notice_tone or "warning") } :: Spans, "ctx")
	end
	local problem = data_problem()
	if problem ~= nil then
		return C.text({ ui.span(DATA_TEXT[problem], "warning") } :: Spans, "ctx")
	end
	if row ~= nil and row.kind == "invalid" then
		if row.error == validate.NEWER_JOB then
			-- valid data from a newer version: nothing in jobs.json to fix
			return C.text({ ui.span("This job was made with a newer Agent Scheduler. Update Agent Scheduler to run it; " .. K.twice("manager-delete", "Delete twice") .. " removes it.", "warning") } :: Spans, "ctx")
		end
		return C.text({ ui.span(string.format("This job can't be read: %s. %s removes it, or open the data folder to fix jobs.json.", string.gsub(row.error or "unknown error", "%.$", ""), K.twice("manager-delete", "Delete twice")), "warning") } :: Spans, "ctx")
	end
	if setup_failing() then
		return setup_line()
	end
	if row ~= nil then
		return C.text({ ui.span((row.job :: any).name, "strong"), ui.span(if state.split_focus then " · runs selected · esc returns to jobs" else " · selected job", "muted") } :: Spans, "ctx")
	end
	if model.next_job ~= nil and model.next_at ~= nil then
		local at: number = model.next_at
		return C.text({ ui.span("Next: ", "muted"), ui.span((model.next_job :: any).name, "strong"), ui.span(string.format(" %s (%s)", C.in_text(at, now), C.abs(at)), "muted") } :: Spans, "ctx")
	end
	return C.text({ ui.span(if model.total > 0 then "Nothing scheduled." else "No jobs yet.", "muted") } :: Spans, "ctx")
end

-- Header ----------------------------------------------------------------------------------------------------

-- "Agent Scheduler   7 active · 1 running · next 31m", or under Pause all "All jobs paused · 7 jobs · 1 running" with
-- the first words in the warning tone. Runs that need you are a warning-tone button that selects the next of them
-- (the needs-you key's action).
local function header_node(model: Model, now: number): Node
	local paused_all = jobs.paused_all()
	local spans: { Span | string } = { ui.span("Agent Scheduler", "strong"), ui.span("   ", "muted") }
	local parts: { string } = {}
	if paused_all then
		table.insert(spans, ui.span("All jobs paused", "warning"))
		table.insert(parts, "")
		table.insert(parts, string.format("%d %s", model.total, if model.total == 1 then "job" else "jobs"))
	else
		table.insert(parts, string.format("%d active", model.active))
	end
	if model.running > 0 then
		table.insert(parts, string.format("%d running", model.running))
	end
	if not paused_all and model.next_at ~= nil then
		table.insert(parts, "next " .. string.gsub(C.in_text(model.next_at, now), "^in ", ""))
	end
	table.insert(spans, ui.span(table.concat(parts, " · "), "muted"))
	local line = C.text(spans :: Spans, "header")
	if model.needs == 0 then
		return line
	end
	local look = C.state_look("needs_you")
	local needs = C.with(
		C.action_button(string.format("%s %d %s", look.glyph, model.needs, look.word), K.caps("manager-needs-you"), "default", "needs", "needs-you", nil, "sm"),
		{ role = "tas.needs-count" }
	)
	return ui.node("row", { key = "head", gap = "md", wrap = true }, { line, needs })
end

-- Pause all's pinned line above the list: what it means, and the way back.
local function paused_all_line(): Node
	return ui.node("row", { key = "paused-all", role = "tas.paused-all", gap = "md", wrap = true }, {
		ui.text({ ui.span(C.state_look("paused").glyph .. " Nothing starts until you resume. Running jobs keep going.", "warning") } :: Spans),
		C.action_button("Resume all", K.caps("manager-pause-all"), "default", "pause_all", "resume-all", nil, "sm"),
	})
end

-- Classic layout's section heading: the timeline's sentence-case rule, with its fold arrow and count.
local function section_header(sec: Sec): Node
	local arrow = if sec.collapsed then "▸" else "▾"
	return C.with(
		ui.rule({ ui.span(string.format("%s %s · %d", arrow, sec.title, sec.count), "muted") } :: Spans),
		{ key = "h-" .. sec.id, role = "tas.timeline-heading", actions = { click = "fold=" .. sec.id } }
	)
end

-- Empty state -----------------------------------------------------------------------------------------------

-- Scrolls `main` to the selected row once per new selection (a key, a click, the row moving section). Tern keeps a
-- list's `selected` item in view only for a list with `max`, and these lists scroll with `main`, so the view sends a
-- `reveal` op. Re-renders of the same selection send nothing, leaving the user's own scrolling alone.
local function reveal(state: State, id: string)
	if state.revealed == id then
		return
	end
	state.revealed = id
	pcall(function()
		state.cx:frame({ { "reveal", id, "nearest" } })
	end)
end

local function example_view(state: State): (Node, Node)
	local items: { Node } = {}
	local split = state.cx.cols >= C.SPLIT_COLS
	local narrow = C.tier(if split then state.cx.cols / 2 else state.cx.cols) < 3
	for i, ex in EXAMPLES do
		local selected_row = i == state.example_sel
		local label: { Span | string } = { ui.span(ex.name, "strong") }
		local detail: { Span | string }
		local value: { Span | string }?
		if narrow then
			detail = { ui.span(ex.about, "muted") }
			value = if selected_row then { ui.span("  ⏎ use", "key") } else nil
		else
			detail = { ui.span(string.format("%s · @smol · %s", ex.when, ex.cost), "muted") }
			value = { ui.span(ex.about, "muted") }
			if selected_row then table.insert(value, ui.span("  ⏎ use", "key")) end
		end
		table.insert(
			items,
			ui.node("item", {
				key = tostring(i),
				label = label,
				detail = detail,
				value = value,
				icon = "lightbulb",
			})
		)
	end
	local selected = C.item_id("examples", tostring(state.example_sel))
	reveal(state, selected)
	local main = ui.col({
		C.text({ ui.span("Run an agent on a schedule.", "strong") } :: Spans, "title"),
		C.text({ ui.span("Pick a time, write a prompt, point it at a folder. Runs show up here when they need you.", "muted") } :: Spans, "body"),
		C.with(ui.rule({ ui.span("Start from an example", "muted") } :: Spans), { key = "head", role = "tas.timeline-heading" }),
		ui.node("list", { key = "examples", selected = selected }, items),
		C.with(
			ui.text({ ui.span("Jobs run while Tern's session service is running, never while your " .. platform.machine() .. " is asleep.  ", "muted"), ui.span("Details", "key") } :: Spans),
			{ key = "avail", actions = { click = "setup" } }
		),
	})
	local job_actions: { Node } = {}
	local problem = data_problem()
	if problem == "damaged" then
		table.insert(job_actions, C.action_button("Start fresh", {}, "danger", "start_fresh", "start_fresh"))
	end
	if problem ~= nil then
		table.insert(job_actions, C.action_button("Open data folder", {}, "default", "open_data", "open_data"))
	end
	table.insert(job_actions, C.action_button("Use example", K.caps("manager-open"), "primary", "example", "example"))
	local global_actions: { Node } = {
		C.action_button("New job", K.caps("manager-new-job"), "default", "new", "new"),
		C.action_button("Settings", K.caps("manager-settings"), "default", "settings", "settings"),
		C.action_button("Help", K.caps("manager-help"), "default", "help", "help"),
	}
	local ctx: Node
	if problem ~= nil then
		ctx = C.text({ ui.span(DATA_TEXT[problem], "warning") } :: Spans, "ctx")
	elseif setup_failing() then
		ctx = setup_line()
	else
		local ex = EXAMPLES[state.example_sel]
		ctx = C.text({
			ui.span("No jobs yet. ⏎ opens ", "muted"),
			ui.span(if ex ~= nil then ex.name else "an example", "strong"),
			ui.span(" as a draft; nothing is saved until you save it.", "muted"),
		} :: Spans, "ctx")
	end
	local dock = ui.col({
		ctx,
		C.with(ui.row({
			ui.node("row", { key = "job-actions", role = "tas.dock-job", gap = "sm" }, job_actions),
			ui.node("row", { key = "global-actions", role = "tas.dock-global", gap = "sm" }, global_actions),
		}), { key = "acts", role = "tas.dock-actions" }),
	})
	return main, dock
end

local function use_example(state: State, i: number)
	local ex = EXAMPLES[i]
	if ex == nil then
		return
	end
	F.open_new(state, { name = ex.name, prompt = ex.prompt, when = ex.when, cwd = state.cwd_hint, role = "smol" })
end

-- View --------------------------------------------------------------------------------------------------------

function L.view(state: State): (Node, Node)
	Live.keep_fresh(state)
	local now = C.now()
	local model = L.model(state, now)
	if model.total == 0 then
		return example_view(state)
	end
	local row = L.sync(state, model)
	local split = state.cx.cols >= C.SPLIT_COLS
	local tier = C.tier(if split then state.cx.cols / 2 else state.cx.cols)
	local timeline = jobs.settings().manager_layout ~= "classic"
	local paused_all = jobs.paused_all()
	local children: { Node } = { header_node(model, now) }
	if paused_all then
		table.insert(children, paused_all_line())
	end
	if timeline and model.quiet ~= nil then
		table.insert(children, C.with(C.text({ ui.span(model.quiet, "muted") } :: Spans, "quiet"), { key = "quiet", role = "tas.quiet" }))
	end
	-- Rows glide to their new places on each update (a run moving from Now into the results, a job
	-- reordering by its next run). Keys are unique within the container, and kept across sections.
	local motion_used: { [string]: boolean } = {}
	local function motion(node: Node, r: Row)
		local run: any = r.run
		local key = if r.kind ~= "job" and r.kind ~= "invalid" and run ~= nil and run.run_id ~= nil
			then "run:" .. tostring(run.run_id)
			else "job:" .. tostring(if r.job ~= nil then (r.job :: any).id else r.id)
		if motion_used[key] then
			return
		end
		motion_used[key] = true
		local props: any = node.p or {}
		props.motionKey = key
		node.p = props
	end
	for _, sec in model.sections do
		if timeline and sec.id == "now" then
			table.insert(children, ui.el("div", { key = "h-now", role = "tas.now-rule" }, { ui.el("span", { role = "tas.now-pill", text = sec.title }) }))
		else
			table.insert(children, if timeline then C.with(ui.rule({ ui.span(sec.title, "muted") } :: Spans), { key = "h-" .. sec.id, role = if sec.id == "results" then "tas.last-looked" else "tas.timeline-heading" }) else section_header(sec))
		end
		if not sec.collapsed and #sec.rows > 0 then
			local selected: string? = nil
			if sec.id == "needs" or sec.id == "running" then
				-- In-flight runs are `agent` nodes, which a `list` can't select: keep them in a col.
				local nodes: { Node } = {}
				for _, r in sec.rows do
					local node = Live.agent_row(r, now, tier, row ~= nil and r == row)
					local nxt = jobs.state((r.job :: any).id).next_run
					local props: any = node.p
					props.role = "tas.live-row"
					-- A run that needs you shows its question instead; under Pause all nothing is next.
					if timeline and sec.id ~= "needs" and not paused_all and type(nxt) == "number" then table.insert(props.badges, { text = "next " .. timefmt.date("%H:%M", nxt) }) end
					A.with_menu(node, A.row_menu(state, r))
					motion(node, r)
					table.insert(nodes, node)
				end
				table.insert(children, ui.node("col", { key = sec.id, gap = "xs" }, nodes))
			else
				local items: { Node } = {}
				for _, r in sec.rows do
					if r.kind == "result" then
						table.insert(items, T.result(state, r, row ~= nil and r == row, now))
					else
						table.insert(items, item_node(r, now, tier, paused_all))
					end
					A.with_menu(items[#items], A.row_menu(state, r))
					motion(items[#items], r)
					if row ~= nil and r == row then
						selected = r.id
						C.with(items[#items], { mark = "pick" })
					end
				end
				table.insert(children, ui.node("list", { key = sec.id, selected = selected }, items))
			end
		end
	end
	local dock = ui.col({
		context_line(state, model, row),
		C.with(ui.row(row_badges(state, row, model)), { key = "acts", role = "tas.dock-actions" }),
	})
	if split and row ~= nil and row.kind ~= "invalid" then
		local id = (row.job :: any).id
		local cur = state.detail
		local d: { job_id: string, sel: string?, expanded: string? } = if cur ~= nil and cur.job_id == id then cur else { job_id = id, sel = nil, expanded = nil }
		state.detail = d
		if row.kind == "result" and not state.split_focus then d.sel = (row.run :: any).run_id end
		local detail = D.view(state, true, now)
		-- Two equal columns that wrap, each viewer by its own width: side by side on the desktop pane that chose the
		-- split, the details under the timeline on a phone or a narrow web tab.
		local left = ui.node("col", { key = "timeline", role = "tas.timeline", gap = "sm", transition = "layout", basis = SPLIT_BASIS, grow = 1 }, children)
		local right = C.with(detail, { key = "detail", role = "tas.detail", basis = SPLIT_BASIS, grow = 1 })
		-- Native lists require absolute node ids after nesting.
		local function rebase(n: any, prefix: string)
			if n.p and type(n.p.selected) == "string" then n.p.selected = string.gsub(n.p.selected, "^main%.", prefix .. ".") end
			for _, child in n.c or {} do rebase(child, prefix) end
		end
		rebase(left, "main.split.timeline"); rebase(right, "main.split.detail")
		reveal(state, (string.gsub(row.id, "^main%.", "main.split.timeline.")))
		return ui.col({ ui.node("row", { key = "split", role = "tas.split", gap = "lg", wrap = true }, { left, right }) }), dock
	end
	if row ~= nil then
		reveal(state, row.id)
	end
	local body = ui.col(children)
	local props: any = body.p or {}
	props.transition = "layout"
	body.p = props
	return body, dock
end

-- Keys --------------------------------------------------------------------------------------------------------

local function enter(state: State, row: Row)
	if state.cx.cols >= C.SPLIT_COLS and row.kind ~= "invalid" and row.sec ~= "needs" then
		state.detail = { job_id = (row.job :: any).id, sel = nil, expanded = nil }
		state.split_focus = true
		return
	end
	if row.kind == "run" then
		local run: any = row.run
		if row.sec == "needs" then
			A.open_run(state, run.run_id)
		else
			A.open_detail(state, run.job_id)
		end
	elseif row.kind == "job" or row.kind == "result" then
		A.open_detail(state, (row.job :: any).id)
	end
end

local function next_needs(state: State, model: Model): boolean
	local needs: { Row } = {}
	for _, r in model.flat do
		if r.sec == "needs" then
			table.insert(needs, r)
		end
	end
	if #needs == 0 then
		return false
	end
	local at = 0
	for i, r in needs do
		if state.sel ~= nil and state.sel.sec == r.sec and state.sel.key == r.key then
			at = i
		end
	end
	local target = needs[at % #needs + 1]
	for i, r in model.flat do
		if r == target then
			return move_to(state, model, i)
		end
	end
	return false
end

-- The job id of a row (a run row's job).
local function job_id_of(row: Row): string
	if row.kind == "run" then
		return (row.run :: any).job_id
	end
	return (row.job :: any).id
end

-- Starts the form for a new job or opens a settings sheet, etc.; `true` when the state changed.
local function key_inner(state: State, k: Key): boolean?
	local name = k.name
	local model = L.model(state)

	if name == "?" or (name == "/" and k.shift) then
		S.open_help(state)
		return true
	elseif name == "s" then
		if not model.unseen then return false end
		T.clear(state)
		return true
	elseif name == "," then
		S.open_settings(state)
		return true
	end

	if model.total == 0 then
		if name == "j" or name == "down" then
			if state.example_sel < #EXAMPLES then
				state.example_sel += 1
				return true
			end
			return false
		elseif name == "k" or name == "up" then
			if state.example_sel > 1 then
				state.example_sel -= 1
				return true
			end
			return false
		elseif name == "enter" then
			use_example(state, state.example_sel)
			return true
		elseif name == "n" then
			A.new_job(state)
			return true
		elseif name == "u" then
			return A.undo(state)
		end
		return false
	end

	local armed = state.armed
	if armed ~= nil and name ~= "d" then
		state.armed = nil
		if name == "escape" then
			return true
		end
	end

	local row = L.sync(state, model)
	if name == "j" or name == "down" then
		return move_to(state, model, state.sel_idx + 1)
	elseif name == "k" or name == "up" then
		return move_to(state, model, state.sel_idx - 1)
	elseif name == "g" and not k.shift then
		return move_to(state, model, 1)
	elseif name == "G" or (name == "g" and k.shift) then
		return move_to(state, model, #model.flat)
	elseif name == "n" then
		A.new_job(state)
		return true
	elseif name == "a" then
		return next_needs(state, model)
	elseif C.is_shift_letter(k, "p") then
		A.pause_all(state)
		return true
	elseif name == "u" then
		return A.undo(state)
	end

	if row == nil then
		return false
	elseif row.kind == "invalid" then
		if name == "d" then
			A.delete(state, row.key)
			return true
		end
		return false
	end
	local jid = job_id_of(row)
	if name == "enter" then
		enter(state, row)
		return true
	elseif name == "e" then
		A.edit(state, jid)
		return true
	elseif name == "r" then
		A.run_now(state, jid)
		return true
	elseif name == "i" then
		local job: any = jobs.get(jid)
		if job ~= nil and type(job.conditions) == "table" and #job.conditions > 0 then
			S.check_conditions(state, jid)
		else
			C.notice(state, "This job has no conditions. Press " .. K.word("manager-edit", "Edit") .. " and open Only when.")
		end
		return true
	elseif name == "space" then
		A.toggle_pause(state, jid)
		return true
	elseif name == "d" then
		A.delete(state, jid)
		return true
	elseif name == "h" then
		A.open_detail(state, jid)
		return true
	elseif name == "o" then
		A.open_job_run(state, jid)
		return true
	elseif name == "x" then
		if row.kind == "run" then
			A.stop_run(state, (row.run :: any).run_id)
		else
			A.stop_job(state, jid)
		end
		return true
	elseif name == "p" then
		A.edit_prompt(state, jid)
		return true
	elseif name == "c" then
		A.duplicate(state, jid)
		return true
	end
	return false
end

function L.key(state: State, k: Key): boolean?
	T.looked(state)
	-- A key that disarms a pending delete must redraw even when it does nothing else.
	local disarmed = state.armed ~= nil and k.name ~= "d"
	local handled = key_inner(state, k)
	return handled or disarmed
end

-- Events ------------------------------------------------------------------------------------------------------

local function select_item(state: State, item: any): Row?
	local sec, key = C.parse_item(item)
	if sec == nil or key == nil then
		return nil
	end
	if sec == "examples" then
		state.example_sel = tonumber(key) or state.example_sel
		return nil
	end
	local model = L.model(state)
	local row = model.by_id[C.item_id(sec, key)]
	if row ~= nil then
		state.sel = { sec = row.sec, key = row.key }
		for i, f in model.flat do
			if f == row then
				state.sel_idx = i
			end
		end
	end
	return row
end

function L.event(state: State, ev: UiEvent)
	local kind = ev.ev
	if kind == "select" or kind == "activate" or kind == "action" then
		T.looked(state)
	end
	if kind == "select" then
		select_item(state, ev.item)
	elseif kind == "activate" then
		local sec = C.parse_item(ev.item)
		if sec == "examples" then
			select_item(state, ev.item)
			use_example(state, state.example_sel)
			return
		end
		local row = select_item(state, ev.item)
		if row ~= nil then
			enter(state, row)
		end
	elseif kind == "action" then
		local act = ev.act
		local value: any = ev.value
		-- An entry of a row's menu arrives from that row: select it first, so the details follow the row the menu was
		-- on (Tern sends nothing when a menu opens). A dock button's id names no row.
		select_item(state, ev.id)
		if act == "pick" or act == "open" or act == "row_open" then
			local row = if type(value) == "string" then select_item(state, value) else nil
			if row ~= nil and act ~= "pick" then
				enter(state, row)
			end
			return
		end
		if act == "fold" and type(value) == "string" then
			state.folds[value] = not collapsed(state, value)
		elseif act == "start_fresh" then
			A.start_fresh(state)
		elseif act == "open_data" then
			S.open_data_folder()
		elseif act == "undo" then
			if not A.undo(state) then
				C.notice(state, "Nothing to undo.")
			end
		elseif act == "pause_all" then
			A.pause_all(state)
		elseif act == "needs" then
			next_needs(state, L.model(state))
		elseif act == "new" then
			A.new_job(state)
		elseif act == "details" then
			local row = L.sync(state, L.model(state))
			if row then
				if state.split_focus then D.key(state, { name = "enter" } :: any) else enter(state, row) end
			end
		elseif act == "seen" then
			if L.model(state).unseen then T.clear(state) end
		elseif act == "example" then
			use_example(state, state.example_sel)
		elseif act == "settings" then
			S.open_settings(state)
		elseif act == "help" then
			S.open_help(state)
		elseif act == "setup" then
			S.open_setup(state)
		elseif type(act) == "string" and type(value) == "string" then
			A.row_act(state, act, value)
		end
	end
end

return L
