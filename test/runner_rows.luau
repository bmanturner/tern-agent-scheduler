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

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
