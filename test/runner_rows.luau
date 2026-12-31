-- Manager rows (0.15): right-click and long-press menus on job, result, run and detail-run rows, each entry routed to
-- the existing action; the `elapsed` countdown of a next run under an hour away and the live age of a run in flight;
-- the minute refresh that re-renders an open manager and stops when it unmounts.
tern.ui = setmetatable({
	span = function(t, s) return { t = t, s = s } end,
	node = function(k, p, c) return { k = k, p = p or {}, c = c } end,
	el = function(k, p, c) return { k = k, p = p or {}, c = c } end,
	text = function(spans) return { k = "text", p = {}, c = spans } end,
	rule = function(spans) return { k = "rule", p = {}, c = spans } end,
	col = function(c) return { k = "col", p = {}, c = c } end,
	row = function(c) return { k = "row", p = {}, c = c } end,
	badge = function(label, tone) return { k = "badge", p = { label = label, tone = tone }, c = {} } end,
	button = function(text, p) local q = p or {}; q.text = text; return { k = "button", p = q, c = {} } end,
}, { __index = function(_, k) return function() return { k = k, p = {}, c = {} } end end })
local jobs, runner = __mods.jobs, __mods.runner
local A, C, L, D, Live = __mods.mgr_actions, __mods.mgr_common, __mods.mgr_list, __mods.mgr_detail, __mods.mgr_live
fake.dirs["/home/u/proj"] = true
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))
runner.load()
local now = os.time()
local soon = jobs.create({ name = "Soon", when = "every 30m", cwd = "/home/u/proj" }, "review", "user", now)
local later = jobs.create({ name = "Later", when = "every 2h", cwd = "/home/u/proj" }, "review", "user", now)
local spare = jobs.create({ name = "Spare", when = "every 2h", cwd = "/home/u/proj" }, "review", "user", now)
assert(soon and later and spare, "jobs created")

local function mkstate()
	local st
	st = {
		renders = 0,
		cx = { pane = 123, cols = 100, render = function() st.renders += 1 end },
		pane_id = "123", mode = "list", looked_at = os.time(),
		seen_results = {}, seen_pending = {}, sel_idx = 1, folds = {},
		notice_at = 0, example_sel = 1,
	}
	return st
end
local function find(node, pred)
	if type(node) ~= "table" then return nil end
	if node.p ~= nil and pred(node) then return node end
	for _, c in node.c or {} do
		local hit = find(c, pred)
		if hit then return hit end
	end
	return nil
end
-- "Label:act" per entry, "-" for a separator; every value is the row's job or run id (or item id for row_open).
local function show(menu, values)
	local parts = {}
	for _, e in menu do
		if e == "-" then
			table.insert(parts, "-")
		else
			local act, value = string.match(e.id, "^([%w_]+)=(.+)$")
			assert(act ~= nil, "entry id is act=value: " .. tostring(e.id))
			assert(values[value], "unexpected value " .. value .. " for " .. act)
			table.insert(parts, e.label .. ":" .. act)
		end
	end
	return table.concat(parts, " | ")
end
local function pick(menu, label)
	for _, e in menu do
		if e ~= "-" and e.label == label then
			local act, value = string.match(e.id, "^([%w_]+)=(.+)$")
			return { ev = "action", act = act, value = value }
		end
	end
	error("no entry " .. label)
end

-- 1. Each row kind's menu.
local st = mkstate()
local job_row = { sec = "upcoming", key = soon.id, id = C.item_id("upcoming", soon.id), kind = "job", job = jobs.get(soon.id), js = jobs.state(soon.id) }
local ids = { [soon.id] = true, [job_row.id] = true, r_1 = true, r_2 = true, r_9 = true, j_bad = true, r_3 = true, r_4 = true, r_5 = true }
print("job: " .. show(A.row_menu(st, job_row), ids))
local ran = { sec = "upcoming", key = soon.id, id = job_row.id, kind = "job", job = job_row.job, js = { last_run = { run_id = "r_9" } } }
print("job with a run: " .. show(A.row_menu(st, ran), ids))
local result = { sec = "results", key = "r_2", id = C.item_id("results", "r_2"), kind = "result", job = job_row.job, run = { run_id = "r_2", job_id = soon.id, state = "finished" }, js = job_row.js }
ids[result.id] = true
print("result: " .. show(A.row_menu(st, result), ids))
local running = { sec = "running", key = "r_1", id = C.item_id("running", "r_1"), kind = "run", job = job_row.job, run = { run_id = "r_1", job_id = soon.id, state = "running", started = now - 180 } }
ids[running.id] = true
print("running: " .. show(A.row_menu(st, running), ids))
local needs = { sec = "needs", key = "r_1", id = C.item_id("needs", "r_1"), kind = "run", job = job_row.job, run = { run_id = "r_1", job_id = soon.id, state = "needs_input", started = now - 300, state_since = now - 180 } }
print("needs you: " .. show(A.row_menu(st, needs), ids))
print("can't be read: " .. show(A.row_menu(st, { sec = "fix", key = "j_bad", id = C.item_id("fix", "j_bad"), kind = "invalid", job = { id = "j_bad", name = "Bad" } }), ids))
st.detail = { job_id = soon.id, sel = nil, expanded = nil }
print("detail, session kept: " .. show(A.run_menu(st, { run_id = "r_3", state = "finished", session_file = "/s/r_3.jsonl" }), ids))
print("detail, in flight: " .. show(A.run_menu(st, { run_id = "r_4", state = "running", block = 5 }), ids))
print("detail, never started: " .. show(A.run_menu(st, { run_id = "r_5", state = "failed" }), ids))
local deleted = { sec = "upcoming", key = spare.id, id = C.item_id("upcoming", spare.id), kind = "job", job = jobs.get(spare.id), js = jobs.state(spare.id) }
local m = A.row_menu(st, deleted)
assert(m[#m].danger == true and m[#m].keys[1] == "d", "Delete is last, destructive, with its keys")
print("PASS each row kind's menu offers its existing actions")

-- 2. Entries call the existing handlers.
st.detail = nil
L.event(st, pick(A.row_menu(st, job_row), "Open"))
assert(st.mode == "detail" and st.detail ~= nil and st.detail.job_id == soon.id, "Open opens the job")
A.back(st)
L.event(st, pick(A.row_menu(st, job_row), "Pause"))
assert(jobs.get(soon.id).enabled == false, "Pause pauses the job")
job_row.job = jobs.get(soon.id)
assert(pick(A.row_menu(st, job_row), "Resume").act == "pause", "the menu then offers Resume")
L.event(st, pick(A.row_menu(st, job_row), "Resume"))
assert(jobs.get(soon.id).enabled ~= false, "Resume resumes it")
job_row.job = jobs.get(soon.id)
L.event(st, pick(A.row_menu(st, running), "Stop run"))
assert(st.sheet ~= nil and st.sheet.kind == "confirm_stop" and st.sheet.run_id == "r_1", "Stop run asks to confirm")
st.sheet = nil
L.event(st, pick(A.row_menu(st, deleted), "Delete"))
assert(st.armed == spare.id and jobs.get(spare.id) ~= nil, "Delete arms, as the first d does")
L.event(st, pick(A.row_menu(st, deleted), "Delete Spare?"))
assert(jobs.get(spare.id) == nil, "the armed Delete Spare? deletes")
st.mode = "detail"
st.detail = { job_id = soon.id, sel = nil, expanded = nil }
D.event(st, pick(A.run_menu(st, { run_id = "r_5", state = "failed" }), "Show last message"))
assert(st.detail.sel == "r_5" and st.detail.expanded == "r_5", "Show last message selects and expands the run")
assert(pick(A.run_menu(st, { run_id = "r_5", state = "failed" }), "Hide last message").act == "run_message", "then offers Hide")
D.event(st, pick(A.run_menu(st, { run_id = "r_4", state = "running", block = 5 }), "Stop run"))
assert(st.sheet ~= nil and st.sheet.kind == "confirm_stop" and st.sheet.run_id == "r_4", "Stop run from details")
print("PASS menu entries call the existing actions")

-- 3. Countdowns and live ages; menus ride on the drawn rows.
local vs = mkstate()
local main = L.view(vs)
local at = os.time()
local nxt = jobs.state(soon.id).next_run
assert(type(nxt) == "number" and nxt > at and nxt - at < 3600, "Soon runs within the hour")
local row = find(main, function(n) return n.p.role == "tas.soon" and n.p.key == soon.id end)
assert(row ~= nil, "a next run under an hour away is a countdown row")
local timer = find(row, function(n) return n.k == "elapsed" end)
assert(timer ~= nil and timer.p.age == -(nxt - at) * 1000, "countdown: negative age to the next run")
local prefix = find(row, function(n) return n.p.key == "at" end)
assert(prefix.c[1].t == __mods.timefmt.date("%H:%M", nxt) .. " · in\u{00A0}", "absolute time, then in: " .. tostring(prefix.c[1].t))
assert(row.p.actions.click == "pick=" .. C.item_id("upcoming", soon.id), "the row's click is kept")
assert(row.p.actions.menu == row.p.actions.hold and row.p.actions.menu[1].id == "row_open=" .. C.item_id("upcoming", soon.id), "right-click and long-press menus")
local item = find(main, function(n) return n.k == "item" and n.p.key == later.id end)
assert(item ~= nil and string.find(item.p.value[1].t, "in 2h", 1, true), "two hours away stays a text value")
assert(item.p.actions.menu ~= nil and item.p.actions.hold ~= nil and item.p.actions.click == nil, "items keep native selection")
print("PASS a next run under an hour away counts down in Tern; later ones are text")
local agent = A.with_menu(Live.agent_row(running, at, 3, false), A.row_menu(vs, running))
assert(agent.p.stats.age == (at - running.run.started) * 1000, "a running run's timer starts at its age")
assert(agent.p.actions.click == "pick=" .. running.id and agent.p.actions.menu[1].id == "row_open=" .. running.id, "agent rows keep their clicks")
local waiting = Live.agent_row(needs, at, 3, false)
assert(waiting.p.badges[1].text == "needs you · 3m", waiting.p.badges[1].text)
print("PASS runs in flight carry their age; the needs-you badge reads 3m")

-- 4. The minute refresh.
local fresh = mkstate()
L.view(fresh)
L.view(fresh)
fake.advance(61000)
assert(fresh.renders == 1, "one render in the first minute: " .. fresh.renders)
waiting = Live.agent_row(needs, os.time(), 3, false)
assert(waiting.p.badges[1].text == "needs you · 4m", "re-rendered a minute later: " .. waiting.p.badges[1].text)
fake.advance(60000)
assert(fresh.renders == 2, "one more each minute: " .. fresh.renders)
fresh.unmounted = true
fake.advance(130000)
fresh.unmounted = nil
fake.advance(130000)
assert(fresh.renders == 2, "stops once the block unmounts: " .. fresh.renders)
print("PASS an open manager re-renders each minute and stops when it unmounts")

-- 5. An event job (0.18): its sentence where a countdown goes, the details' Last event and Last skipped, and a run
-- an event started: its row leads with the outcome, its expanded card says what started it.
local fixer = jobs.create({ name = "Fixer", on = { event = "command", pattern = "npm test", outcome = "failed", scope = "folder" }, cwd = "/home/u/proj" }, "fix it", "user", os.time())
assert(fixer ~= nil, "event job created")
local es = mkstate()
local emain = L.view(es)
local erow = find(emain, function(n) return n.k == "item" and n.p.key == fixer.id end)
assert(erow ~= nil and erow.p.icon == "bolt", "an event job sits in Next runs")
assert(erow.p.value[1].t == "When `npm test` fails in ~/proj" and erow.p.value[1].s == "muted", "its sentence, in sans: " .. tostring(erow.p.value[1].t))
assert(string.find(erow.p.detail[1].t, "◇ waiting for event", 1, true) == 1, "detail leads with its state: " .. erow.p.detail[1].t)
assert(string.find(erow.p.detail[1].t, "~/proj", 1, true) == nil, "the folder isn't repeated")
print("PASS an event job's row: " .. erow.p.value[1].t .. " · " .. erow.p.detail[1].t)
rawset(tern.ui, "kv", function(rows) return { k = "kv", p = { rows = rows }, c = {} } end)
local function facts(node)
	local out = {}
	local kv = find(node, function(n) return n.k == "kv" and n.p.rows ~= nil and #n.p.rows > 1 end)
	for _, r in kv.p.rows do
		local parts = {}
		for _, s in r[2] do table.insert(parts, s.t) end
		out[r[1][1].t] = table.concat(parts)
	end
	return out
end
es.mode = "detail"
es.detail = { job_id = fixer.id, sel = nil, expanded = nil }
local dmain = D.view(es)
local status = find(dmain, function(n) return n.p.role == "tas.detail-status" end)
local f = facts(dmain)
assert(f.When == "When `npm test` fails in ~/proj", "When: " .. tostring(f.When))
assert(f["Last event"] == "None yet" and f["Last skipped"] == nil and f["Missed runs"] == nil, "no events yet, no Missed runs")
assert(f["Only when"] == "Always runs on the event")
local js = jobs.state(fixer.id) :: any
local t0 = os.time()
js.last_event = { kind = "command", at = t0 - 120, text = "`npm test` failed", pane = 3 }
js.last_skipped = { kind = "command", at = t0 - 60, text = "`npm test` failed", pane = 3, why = "cooldown" }
local hm = function(t) return __mods.timefmt.date("%H:%M", t) end
local r = __mods.ledger.new(fixer, { run_id = "r_" .. fixer.id:sub(3) .. "_1", now = t0 - 120, slot = t0 - 120, trigger = "event" })
r.trigger = "event"
r.trigger_event = { kind = "command", text = "`npm test` failed", pane = 3, at = t0 - 120 }
r.model = "claude-sonnet-5-6"
assert(__mods.ledger.transition(r, "launching", nil, nil, t0 - 120), "launching")
assert(__mods.ledger.transition(r, "running", nil, { started = t0 - 120 }, t0 - 120), "running")
assert(__mods.ledger.transition(r, "finished", nil, { summary = "Fixed it", ended = t0 - 60 }, t0 - 60), "finished")
__mods.ledger.save(r)
dmain = D.view(es)
f = facts(dmain)
assert(f["Last event"] == "`npm test` failed in pane 3 · " .. hm(t0 - 120), "Last event: " .. tostring(f["Last event"]))
assert(f["Last skipped"] == "`npm test` failed in pane 3 · " .. hm(t0 - 60) .. " · cooldown", "Last skipped: " .. tostring(f["Last skipped"]))
local runrow = find(dmain, function(n) return n.p.role == "tas.run-row" end)
local label = {}
for _, s in runrow.p.label do table.insert(label, s.t) end
label = table.concat(label)
assert(string.find(label, hm(t0 - 120) .. " (event)  finished · “Fixed it” · claude-sonnet-5-6", 1, true) ~= nil, "the summary comes before the model: " .. label)
assert(string.find(label, "tarted by", 1, true) == nil, "the trigger stays out of the row: " .. label)
rawset(tern.ui, "card", function(_title, lines, p) return { k = "card", p = p or {}, c = lines } end)
es.detail.expanded = r.run_id
dmain = D.view(es)
local by = find(dmain, function(n) return n.p.key == "started-by" end)
assert(by ~= nil and by.c[1].t == "Started by `npm test` failed in pane 3" and by.c[1].s == "muted", "the expanded card says what started it, without the time: " .. tostring(by and by.c[1].t))
es.detail.expanded = nil
print("PASS details: " .. tostring(status.c[1].t) .. " · Last event " .. f["Last event"] .. " · Last skipped " .. f["Last skipped"] .. " · " .. label)

-- 6. Pause all: the details card says the job is held, in the warning tone, not that it is active.
jobs.set_paused_all(true)
local ps = mkstate()
ps.mode = "detail"
ps.detail = { job_id = soon.id, sel = nil, expanded = nil }
local pstatus = find(D.view(ps), function(n) return n.p.role == "tas.detail-status" end)
local nxt = jobs.state(soon.id).next_run
assert(type(nxt) == "number", "Soon has a next run")
assert(pstatus.c[1].t == "Ⅱ Paused (all jobs) · would run " .. C.when_text(nxt, os.time()) and pstatus.c[1].s == "warning", "a timed job under Pause all: " .. pstatus.c[1].t .. " (" .. tostring(pstatus.c[1].s) .. ")")
ps.detail = { job_id = fixer.id, sel = nil, expanded = nil }
local pevent = find(D.view(ps), function(n) return n.p.role == "tas.detail-status" end)
assert(pevent.c[1].t == "Ⅱ Paused (all jobs) · events are skipped" and pevent.c[1].s == "warning", "an event job under Pause all: " .. pevent.c[1].t)
jobs.set_paused_all(false)
ps.detail = { job_id = soon.id, sel = nil, expanded = nil }
local resumed = find(D.view(ps), function(n) return n.p.role == "tas.detail-status" end)
assert(resumed.c[1].t == "○ Active · next " .. C.when_text(nxt, os.time()) and resumed.c[1].s == "muted", "resumed: " .. resumed.c[1].t)
print("PASS Pause all in the details: " .. pstatus.c[1].t .. " · " .. pevent.c[1].t)

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
