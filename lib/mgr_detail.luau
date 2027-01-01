--!strict
-- Manager detail mode (UX §3.5): one job's settings, its prompt and its last 20 runs from the ledger.

local ui = tern.ui
local C = require("./mgr_common")
local A = require("./mgr_actions")
local S = require("./mgr_sheets")
local jobs = require("./jobs")
local ledger = require("./ledger")
local conditions = require("./conditions")
local validate = require("./validate")
local trigger_text = require("./trigger_text")

local H = require("./mgr_history")
local Live = require("./mgr_live")
local K = require("./mgr_keys")
local D = {}

type State = C.State

local function clip(text: string, max: number): string
	if (utf8.len(text) or #text) <= max then
		return text
	end
	return string.sub(text, 1, (utf8.offset(text, max) or max + 1) - 1) .. "…"
end

-- The job being shown, or nil when it no longer exists.
function D.job(state: State): any
	local d = state.detail
	if d == nil then
		return nil
	end
	return jobs.get(d.job_id)
end

local function kv(label: string, value: string): { Spans }
	return { { ui.span(label, "muted") } :: Spans, { ui.span(value) } :: Spans }
end

-- "Started by `npm test` failed in pane 3" for a run an event started; nil for any other run. No time: the run's
-- row already says when it started.
function D.started_by(run: any): string?
	if run.trigger ~= "event" then
		return nil
	end
	return "Started by " .. trigger_text.event(run.trigger_event)
end

-- An event the job saw (`last_event`, `last_skipped`): its phrase, then when (mono), then why it was skipped.
local function event_kv(label: string, ev: any, now: number, why: boolean): { Spans }
	local value: { Span | string } = { ui.span(trigger_text.event(ev)) }
	if type(ev.at) == "number" then
		table.insert(value, ui.span(" · ", "muted"))
		table.insert(value, ui.span(C.when_text(ev.at, now), "mono"))
	end
	if why then
		table.insert(value, ui.span(" · " .. trigger_text.why(ev.why), "muted"))
	end
	return { { ui.span(label, "muted") } :: Spans, value :: Spans }
end

-- Runs ---------------------------------------------------------------------------------------------------------

local function run_item(run: any, now: number, tier: number): Node
	local props: { [string]: any } = { key = run.run_id, role = "tas.run-row" }
	local t: number = run.started or run.created or run.slot or now
	local suffix = ""
	if run.trigger == "manual" then
		suffix = " (manual)"
	elseif run.trigger == "catchup" then
		suffix = " (caught up)"
	elseif run.trigger == "event" then
		-- what the event was is in the expanded card; the row keeps its room for the outcome
		suffix = " (event)"
	end
	local look = C.state_look(C.run_kind(run))
	if look.tone ~= "neutral" then
		props.tone = look.tone
	end
	props.label = { ui.span(string.format("%s %s%s", look.glyph, C.when_text(t, now), suffix), "mono") }

	local not_attached = ""
	if type(run.images) == "table" and type(run.images.skipped) == "table" and #run.images.skipped > 0 then
		local k = #run.images.skipped
		not_attached = string.format("%d %s not attached", k, if k == 1 then "image" else "images")
	end
	local detail: string
	if run.state == "finished" then
		local parts: { string } = {}
		local quiet = run.outcome_flag == "quiet"
		-- the outcome first, so it is the last thing a narrow row cuts
		if type(run.summary) == "string" and run.summary ~= "" and not (quiet and run.summary == "nothing to report") then
			table.insert(parts, "“" .. clip(run.summary, 80) .. "”")
		elseif run.reason_code == "ok_unobserved" then
			table.insert(parts, "finished (no window was open to watch it)")
		end
		if type(run.model) == "string" then
			table.insert(parts, run.model)
		end
		if not_attached ~= "" then
			table.insert(parts, not_attached)
		end
		detail = table.concat(parts, " · ")
	elseif type(run.summary) == "string" and run.summary ~= "" then
		detail = clip(run.summary, 120)
	elseif type(run.reason) == "string" and run.reason ~= "" then
		detail = clip(run.reason, 120)
		if not_attached ~= "" then
			detail ..= " · " .. not_attached
		end
	else
		-- Nothing but the state, which the label already says.
		detail = not_attached
	end
	if run.cond_bypass ~= nil then
		detail ..= (if detail ~= "" then " · " else "") .. "ran without checking conditions"
	end
	-- The state word stays at every width (a glyph alone is not enough on a phone); the detail needs room.
	table.insert(props.label, ui.span("  " .. look.word .. (if tier >= 2 and detail ~= "" then " · " .. detail else ""), "muted"))
	local value = ""
	if type(run.started) == "number" and type(run.ended) == "number" then
		value = C.duration_text(run.ended - run.started)
		if tier >= 3 and (run.state == "finished" or run.state == "failed" or run.state == "timed_out") then
			value ..= " · " .. C.cost_text(run.cost)
		end
	elseif (run.state == "running" or run.state == "needs_input") and type(run.started) == "number" then
		-- How long it has been going, like a finished run's duration; the label says it's still going.
		value = C.duration_text(now - run.started)
	end
	props.value = { ui.span(value, "num") }
	return ui.node("item", props)
end

local function runs_of_job(state: State): { any }
	local d = state.detail
	if d == nil then
		return {}
	end
	local ok, list = pcall(ledger.recent, d.job_id, 50)
	if ok and type(list) == "table" then
		return list
	end
	return {}
end

local function selected_run(state: State, runs: { any }): any
	local d = state.detail :: { job_id: string, sel: string?, expanded: string? }
	for _, r in runs do
		if r.run_id == d.sel then
			return r
		end
	end
	local first = runs[1]
	if first ~= nil then
		d.sel = first.run_id
	else
		d.sel = nil
	end
	return first
end

-- A compact plain-text preview, without Markdown heading punctuation.
function D.prompt_preview(text: string): string
	local lines = {}
	for line in string.gmatch(text, "[^\r\n]+") do
		line = string.gsub(line, "^%s*#+%s*", "")
		line = string.gsub(line, "%s+#+%s*$", "")
		if string.match(line, "%S") then table.insert(lines, line) end
		if #lines >= 2 then break end
	end
	return table.concat(lines, " · ")
end

-- First `max` lines of `text` as Markdown source (an unclosed code fence is closed), and whether lines were dropped.
local function md_head(text: string, max: number): (string, boolean)
	local lines: { string } = {}
	local cut = false
	for line in string.gmatch((string.gsub(text, "\r\n?", "\n")) .. "\n", "([^\n]*)\n") do
		if #lines >= max then
			cut = true
			break
		end
		table.insert(lines, clip(line, 240))
	end
	while #lines > 0 and string.match(lines[#lines] :: string, "^%s*$") ~= nil do
		table.remove(lines)
	end
	local src = table.concat(lines, "\n")
	local _, fences = string.gsub(src, "\n?%s*```", "")
	if fences % 2 == 1 then
		src ..= "\n```"
	end
	return src, cut
end

local function expanded_card(run: any, now: number): Node
	local lines: { Node } = {}
	local started_by = D.started_by(run)
	if started_by ~= nil then
		table.insert(lines, C.text({ ui.span(started_by, "muted") } :: Spans, "started-by"))
	end
	local msg: any = run.last_message
	if type(msg) == "string" and msg ~= "" then
		local src, cut = md_head(msg, 14)
		-- the agent's own text: its shell code blocks get no Run button
		table.insert(lines, C.with(ui.md(src, { run = false }), { key = "result-md" }))
		if cut then
			table.insert(lines, C.text({ ui.span("…", "muted") } :: Spans, "result-more"))
		end
	elseif type(run.reason) == "string" and run.reason ~= "" then
		table.insert(lines, ui.text({ ui.span(run.reason) } :: Spans))
	else
		table.insert(lines, ui.text({ ui.span("No message was recorded for this run.", "muted") } :: Spans))
	end
	local facts: { string } = {}
	if type(run.model) == "string" then
		table.insert(facts, run.model)
	end
	if type(run.session_id) == "string" then
		table.insert(facts, "session " .. run.session_id)
	end
	table.insert(facts, C.cost_text(run.cost))
	return C.with(ui.card({ ui.span("Last message", "strong") } :: Spans, lines, { icon = "message", meta = { ui.span(table.concat(facts, " · "), "mono") } :: Spans }), { key = "expanded" })
end

-- View ---------------------------------------------------------------------------------------------------------

function D.view(state: State, embedded: boolean?, frame_now: number?): (Node, Node)
	Live.keep_fresh(state)
	local d = state.detail :: { job_id: string, sel: string?, expanded: string? }
	local job: any = jobs.get(d.job_id)
	local js: any = jobs.state(d.job_id)
	local now = frame_now or C.now()
	local cols = if embedded then state.cx.cols / 2 else state.cx.cols
	local tier = C.tier(cols)
	local runs = runs_of_job(state)
	local sel = selected_run(state, runs)
	local h = H.ensure(job.id)
	local counts = h.totals
	local function cap(word: string): string
		return (string.gsub(word, "^%l", string.upper))
	end
	local on: any = if type(job.on) == "table" then job.on else nil
	-- Pause all holds every job that would otherwise run, in the warning tone like the list's pinned line.
	local held = not js.done and job.enabled ~= false and jobs.paused_all()
	local paused = C.state_look("paused")
	local status = if js.done
		then C.state_look("finished").glyph .. " Finished"
		elseif job.enabled == false and js.paused_reason == "script" then paused.glyph .. " Paused by " .. C.paused_by(js)
		elseif job.enabled == false then paused.glyph .. " " .. cap(paused.word)
		elseif held then paused.glyph .. " " .. cap(paused.word) .. " (all jobs)"
		elseif on ~= nil then C.state_look("waiting_event").glyph .. " " .. cap(C.state_look("waiting_event").word)
		else "○ Active"
	if held and on ~= nil then
		status ..= " · events are skipped"
	elseif type(js.next_run) == "number" and job.enabled ~= false then
		status ..= (if held then " · would run " else " · next ") .. C.when_text(js.next_run, now)
	end
	local children: { Node } = {
		C.with(C.text({ ui.span(job.name, "strong") } :: Spans, "title"), { role = "tas.detail-title" }),
		C.with(C.text({ ui.span(status, if held then "warning" else "muted") } :: Spans, "status"), { role = "tas.detail-status" }),
	}
	-- The run in flight, if any, on its own line: "● Running since 09:19", with a way to it.
	local live = A.runs_of(job.id)[1]
	if live ~= nil then
		local look = C.state_look(C.run_kind(live))
		local since: number = if live.state == "needs_input" and type(live.state_since) == "number"
			then live.state_since
			else live.started or live.created or live.slot or now
		table.insert(children, ui.node("row", { key = "live", role = "tas.detail-live", gap = "sm" }, {
			C.text({ ui.span(look.glyph .. " " .. cap(look.word) .. " since " .. C.when_text(since, now), look.tone) } :: Spans, "live-text"),
			C.action_button("Open run", K.caps("manager-open-run"), "default", "open_job", "live-open", job.id, "sm"),
		}))
	end
	-- Totals as one muted line, not tiles: "5 runs · 4 finished · 1 failed". Counters outlive ledger retention.
	if counts.total > 0 then
		local parts = { string.format("%d %s", counts.total, if counts.total == 1 then "run" else "runs") }
		local function count(n: number, kind: string)
			if n > 0 then
				table.insert(parts, string.format("%d %s", n, C.state_look(kind).word))
			end
		end
		count(counts.ok, "finished")
		count(counts.failed, "failed")
		count(counts.missed, "missed")
		count(counts.skipped, "skipped")
		table.insert(children, C.with(C.text({ ui.span(table.concat(parts, " · "), "muted") } :: Spans, "totals"), { role = "tas.detail-totals" }))
	end
	-- Latest result is the newest run that ended; one still going has the live line above.
	local latest: any = nil
	for _, r in runs do
		if not C.in_flight(r) then
			latest = r
			break
		end
	end
	if latest then
		local bad = H.failed(latest)
		local look = C.state_look(C.run_kind(latest))
		local summary = latest.summary or latest.reason or "No summary recorded."
		table.insert(children, ui.node("col", { key = "latest", role = if bad then "tas.latest-failed" else "tas.latest", gap = "xs" }, {
			ui.text({ ui.span(look.glyph .. " Latest result · " .. look.word .. " · " .. C.when_text(latest.started or latest.created or latest.slot or now, now), if bad then "error" else "strong") } :: Spans),
			ui.text({ ui.span(summary, if bad then "error" else "muted") } :: Spans),
		}))
	end
	local facts = {
		kv("When", jobs.describe(job)),
		kv("Folder", C.tilde(job.cwd)),
		kv("Agent", (if type(job.profile) == "string" then job.profile .. " · " else "") .. "@" .. tostring(job.role) .. " · " .. C.approval_label(job.approval) .. " · stops after " .. C.span_text(job.max_runtime_s or 1800)),
		kv(
			"Only when",
			if type(job.conditions) == "table" and #job.conditions > 0
				then conditions.describe(job.conditions)
				elseif on ~= nil then "Always runs on the event"
				else "Always runs when due"
		),
	}
	-- Missed runs are a schedule's; events while Tern isn't running are lost.
	if on == nil then
		table.insert(facts, kv("Missed runs", C.catch_up_label(job.catch_up, job.catch_up_window_s or tonumber(jobs.settings().catchup_window_s))))
	end
	if type(job.max_cost) == "number" then
		table.insert(facts, 4, kv("Spend cap", "Stops after spending " .. validate.usd(job.max_cost) .. " a run"))
	end
	if job.untrusted_project == true then
		table.insert(facts, if type(job.max_cost) == "number" then 5 else 4, kv("Folder settings", "Ignores this folder's omp settings"))
	end
	-- right under Agent: the omp extensions its runs load, by file or folder name
	if type(job.extensions) == "table" and #job.extensions > 0 then
		local names: { string } = {}
		for _, path in job.extensions do
			table.insert(names, string.match(tostring(path), "([^/]+)/*$") or tostring(path))
		end
		table.insert(facts, 4, kv("Extensions", table.concat(names, ", ")))
	end
	-- right under Agent: the job's own runs session
	if type(job.session) == "string" then
		table.insert(facts, 4, kv("Runs session", job.session))
	end
	if job.notify == "off" then
		table.insert(facts, kv("Notifications", "Off: its runs send none"))
	end
	-- An event job: the last event that started a run and the last one skipped, and why, right under When.
	if on ~= nil then
		local skipped: any = js.last_skipped
		if type(skipped) == "table" then
			table.insert(facts, 2, event_kv("Last skipped", skipped, now, true))
		end
		local last: any = js.last_event
		table.insert(facts, 2, if type(last) == "table" then event_kv("Last event", last, now, false) else kv("Last event", "None yet"))
	end
	table.insert(children, C.with(ui.kv(facts), { key = "facts", role = "tas.detail-settings" }))
	local prompt = jobs.prompt(d.job_id) or ""
	table.insert(children, C.with(ui.kv({ kv("Prompt", clip(D.prompt_preview(prompt), if embedded then 160 else 240)) }), { key = "prompt", role = "tas.detail-prompt" }))
	table.insert(children, C.action_button("Open prompt file", K.caps("manager-prompt"), "default", "prompt", "prompt-file", job.id, "sm"))
	local label = "Recent runs"
	if counts.total > #runs then label ..= string.format(" · latest %d of %d", #runs, counts.total) end
	table.insert(children, C.with(ui.rule({ ui.span(label, "muted") } :: Spans), { key = "run-heading", role = "tas.run-heading" }))
	local items: { Node } = {}
	for _, r in runs do
		local node = A.with_menu(run_item(r, now, tier), A.run_menu(state, r))
		if sel and r.run_id == sel.run_id then C.with(node, { mark = "pick" }) end
		table.insert(items, node)
	end
	table.insert(children, ui.node("list", { key = "runs", role = "tas.run-list", selected = if sel then (if embedded then C.item_id("runs", sel.run_id) else "main.detail-card.runs." .. sel.run_id) else nil, empty = { ui.span("Never run. Press " .. K.word("manager-run-now", "Run now") .. " to run it now.", "muted") } }, items))
	if sel ~= nil and d.expanded == sel.run_id then table.insert(children, expanded_card(sel, now)) end

	-- Dock.
	local ctx: Node
	if state.armed == job.id then
		local running = #A.runs_of(job.id) > 0
		local text = if running
			then string.format("%s is running. %s again stops it and deletes the job, or esc to keep it.", job.name, K.word("manager-delete", "Delete"))
			else string.format("Press %s again to delete %s, or esc to keep it.", K.word("manager-delete", "Delete"), job.name)
		ctx = C.text({ ui.span(text, "warning") } :: Spans, "ctx")
	elseif state.notice ~= nil and tern.now() - state.notice_at < 6000 then
		ctx = C.text({ ui.span(state.notice, state.notice_tone or "warning") } :: Spans, "ctx")
	elseif sel ~= nil and sel.block ~= nil and sel.pane_closed_at == nil then
		ctx = C.text({ ui.span("⏎", "key"), ui.span(" jumps to the run's tab.", "muted") } :: Spans, "ctx")
	elseif sel ~= nil and sel.session_file ~= nil then
		ctx = C.text({ ui.span("⏎", "key"), ui.span(" reopens this run's session in a new tab.", "muted") } :: Spans, "ctx")
	elseif sel ~= nil and sel.block ~= nil then
		ctx = C.text({ ui.span("This run's pane is closed and its session file is gone; only the summary is kept.", "muted") } :: Spans, "ctx")
	elseif sel ~= nil then
		ctx = C.text({ ui.span("This run never started a terminal. ", "muted"), ui.span("⏎", "key"), ui.span(" shows why.", "muted") } :: Spans, "ctx")
	else
		ctx = C.text({ ui.span("No runs yet.", "muted") } :: Spans, "ctx")
	end
	local acts: { Node } = {}
	local function add(label: string, variant: ButtonVariant, act: string, key: string, value: string?)
		local keys: { [string]: { string } } = { open_run = K.caps("manager-open"), run = K.caps("manager-run-now"), edit = K.caps("manager-edit"), pause = K.caps("manager-pause"), delete = K.caps("manager-delete"), back = { "esc" }, check_conditions = K.caps("manager-check") }
		table.insert(acts, C.action_button(label, keys[act] or {}, variant, act, key, value))
	end
	if sel ~= nil then
		local closed = sel.session_file ~= nil and not (sel.block ~= nil and sel.pane_closed_at == nil)
		add(if closed then "Resume run" else "Open run", "primary", "open_run", "open", sel.run_id)
	end
	add("Run now", "default", "run", "run", job.id)
	if type(job.conditions) == "table" and #job.conditions > 0 then
		add("Check conditions", "default", "check_conditions", "check", job.id)
	end
	add("Edit", "default", "edit", "edit", job.id)
	add(if job.enabled == false then "Resume" else "Pause", "default", "pause", "pause", job.id)
	add(C.delete_label(state, job.id, job.name), "danger", "delete", "delete", job.id)
	if state.armed == job.id then
		-- armed: the filled "Delete <job>?" button the list's dock shows, so the second press is one click
		C.with(acts[#acts], { role = "tas.delete-armed" })
	end
	add("Back", "quiet", "back", "back")
	local back = table.remove(acts) :: Node
	local dock = ui.col({ ctx, C.with(ui.row({
		ui.node("row", { key = "job-actions", role = "tas.dock-job", gap = "xs" }, acts),
		ui.node("row", { key = "global-actions", role = "tas.dock-global", gap = "xs" }, { back }),
	}), { key = "acts", role = "tas.dock-actions" }) })
	if embedded then return ui.col(children), dock end
	return ui.col({ ui.node("col", { key = "detail-card", role = "tas.detail", gap = "sm" }, children) }), dock
end

-- Keys ----------------------------------------------------------------------------------------------------------

local function move(state: State, delta: number): boolean
	local runs = runs_of_job(state)
	local d = state.detail :: { job_id: string, sel: string?, expanded: string? }
	if #runs == 0 then
		return false
	end
	local at = 1
	for i, r in runs do
		if r.run_id == d.sel then
			at = i
		end
	end
	local j = math.clamp(at + delta, 1, #runs)
	if runs[j].run_id == d.sel then
		return false
	end
	d.sel = runs[j].run_id
	d.expanded = nil
	return true
end

local function open_selected(state: State)
	local d = state.detail :: { job_id: string, sel: string?, expanded: string? }
	local runs = runs_of_job(state)
	local run = selected_run(state, runs)
	if run == nil then
		return
	end
	if run.block ~= nil or run.session_file ~= nil then
		A.open_run(state, run.run_id)
	else
		d.expanded = if d.expanded == run.run_id then nil else run.run_id
	end
end

local function key_inner(state: State, k: Key): boolean?
	local d = state.detail :: { job_id: string, sel: string?, expanded: string? }
	local name = k.name
	local id = d.job_id
	if name == "?" or (name == "/" and k.shift) then
		S.open_help(state)
		return true
	elseif name == "," then
		S.open_settings(state)
		return true
	end
	if state.armed ~= nil and name ~= "d" then
		state.armed = nil
		if name == "escape" then
			return true
		end
	end
	if name == "escape" then
		A.back(state)
		return true
	elseif name == "j" or name == "down" then
		return move(state, 1)
	elseif name == "k" or name == "up" then
		return move(state, -1)
	elseif name == "enter" then
		open_selected(state)
		return true
	elseif name == "m" then
		local run = selected_run(state, runs_of_job(state))
		if run == nil then
			return false
		end
		d.expanded = if d.expanded == run.run_id then nil else run.run_id
		return true
	elseif name == "e" then
		A.edit(state, id)
		return true
	elseif name == "r" then
		A.run_now(state, id)
		return true
	elseif name == "i" then
		local job: any = jobs.get(id)
		if job ~= nil and type(job.conditions) == "table" and #job.conditions > 0 then
			S.check_conditions(state, id)
		else
			C.notice(state, "This job has no conditions. Press " .. K.word("manager-edit", "Edit") .. " and open Only when.")
		end
		return true
	elseif name == "space" then
		A.toggle_pause(state, id)
		return true
	elseif name == "d" then
		A.delete(state, id)
		return true
	elseif name == "p" then
		A.edit_prompt(state, id)
		return true
	elseif name == "o" then
		A.open_job_run(state, id)
		return true
	elseif name == "x" then
		A.stop_job(state, id)
		return true
	elseif name == "c" then
		A.duplicate(state, id)
		return true
	elseif name == "h" then
		return false
	end
	return false
end

function D.key(state: State, k: Key): boolean?
	-- A key that disarms a pending delete must redraw even when it does nothing else.
	local disarmed = state.armed ~= nil and k.name ~= "d"
	local handled = key_inner(state, k)
	return handled or disarmed
end

function D.event(state: State, ev: UiEvent)
	local d = state.detail
	if d == nil then
		return
	end
	local kind = ev.ev
	if kind == "select" then
		local sec, key = C.parse_item(ev.item)
		if sec == "runs" and key ~= nil then
			d.sel = key
			d.expanded = nil
		end
	elseif kind == "activate" then
		local sec, key = C.parse_item(ev.item)
		if sec == "runs" and key ~= nil then
			d.sel = key
			open_selected(state)
		end
	elseif kind == "action" then
		local act = ev.act
		local value: any = ev.value
		-- An entry of a run's menu arrives from that run's row: select it first (Tern sends nothing when a menu opens).
		local sec, key = C.parse_item(ev.id)
		if sec == "runs" and key ~= nil and d.sel ~= key then
			d.sel = key
			d.expanded = nil
		end
		if act == "back" then
			A.back(state)
		elseif type(act) == "string" and type(value) == "string" then
			-- A run's menu: Enter (open it, or show why it never started) and m (its last message) on that run.
			if act == "run_open" then
				d.sel = value
				open_selected(state)
			elseif act == "run_message" then
				d.sel = value
				d.expanded = if d.expanded == value then nil else value
			else
				A.row_act(state, act, value)
			end
		end
	end
end

return D
