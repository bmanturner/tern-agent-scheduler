-- The status widget lives in the host half: it renders the scheduler's state without a window, refreshes at
-- most every 5 s for a ticking clock, and a window steps aside unless it has a warning of its own.
local wcalls = {}
local host_spec
local refreshes = 0
tern.chrome = {
	status = function() end,
	widget = function(id, spec)
		table.insert(wcalls, { id = id, on = spec ~= nil, spec = spec })
		if spec ~= nil and host_spec == nil then
			host_spec = spec
		end
	end,
	refresh = function()
		refreshes += 1
	end,
}
local jobs, runner, status = __mods.jobs, __mods.runner, __mods.status

fake.dirs["/home/u/proj"] = true
fake.write(fake.omp_bin, "binary")
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))

runner.load()
fake.advance(1000)
assert(wcalls[1] ~= nil and wcalls[1].id == "status" and wcalls[1].on, "host registers the widget")
assert(host_spec.name == "Agent Scheduler" and host_spec.icon == "timer", "widget spec")

jobs.create({ name = "daily", prompt = "x", when = "daily 09:00", cwd = "/home/u/proj" }, "x", "user", os.time())
runner.changed()
fake.advance(2500)
local w = host_spec.render(nil)
assert(w ~= nil and w.text:sub(1, 6) == "next: ", "host widget shows the next run, got " .. tostring(w and w.text))
assert(fake.kv.hot ~= nil and fake.kv.hot.host_widget == true, "hot says the host has the widget")
print("PASS host widget shows the next run")

local m = jobs.create({ name = "now", prompt = "x", when = "manual", cwd = "/home/u/proj" }, "x", "user", os.time())
assert(runner.run_now(m.id))
assert(fake.run_until(function()
	local r = runner.inflight()[1]
	return r ~= nil and r.state == "running"
end, 30000, 500), "run is running")
fake.advance(2000)
local wr = host_spec.render(nil)
assert(wr ~= nil and wr.icon == "activity", "host widget shows the running run, got " .. tostring(wr and wr.icon))
local before = refreshes
fake.advance(4000)
assert(refreshes - before <= 1, "a ticking clock refreshes at most every 5 s, got " .. (refreshes - before))
print("PASS host widget follows runs, refresh throttled")

-- The hover card: the running run with Open and Stop, the next run with Run now; its buttons act.
local running = runner.inflight()[1]
local function row_with(card, act)
	for _, r in card or {} do
		for _, a in r.actions or {} do
			if a.id == act then
				return r
			end
		end
	end
	return nil
end
local rrow = row_with(wr.card, "stop")
assert(rrow and rrow.id == running.run_id and rrow.text:find("^now · ") and rrow.tone == "accent", "card: running row with Stop")
assert(rrow.text:find(" of 30m$") and type(rrow.meter) == "number" and rrow.meter < 0.1, "card: running row has a meter of its 30m limit, got " .. rrow.text)
assert(rrow.href == "tern-tern-agent-scheduler:run/" .. running.run_id, "card: running row links to its run")
local nrow = row_with(wr.card, "run")
assert(nrow and nrow.text == "daily · 09:00" and nrow.id:find("^j_"), "card: next row with Run now, got " .. tostring(nrow and nrow.text))
assert(nrow.href == "tern-tern-agent-scheduler:job/" .. nrow.id, "card: next row links to its job")
local function headings(card)
	local out = {}
	for _, r in card or {} do
		if r.heading then
			table.insert(out, r.text .. "(" .. tostring(r.label) .. ")")
		end
	end
	return table.concat(out, " ")
end
assert(headings(wr.card) == "● Running(1) Next up(1)", "card: group headings, got " .. headings(wr.card))
fake.emit("widget_action", { widget = "status", row = "r_../../etc", act = "stop" })
fake.emit("widget_action", { widget = "other", row = running.run_id, act = "stop" })
assert(runner.inflight()[1] ~= nil, "malformed or foreign clicks do nothing")
local closes = #fake.calls_of("close")
fake.emit("widget_action", { widget = "status", row = running.run_id, act = "stop" })
assert(fake.run_until(function()
	return runner.inflight()[1] == nil
end, 30000, 500), "Stop on the card stops the run")
assert(#fake.calls_of("close") > closes, "the run's pane was closed")
print("PASS hover card lists runs and next runs; its Stop stops the run")

-- The stopped run shows at once under Recent with its glyph and word, linking to the job. One run is too few for a
-- spark strip.
fake.advance(6000)
local ws = host_spec.render(nil)
local spark
for _, r in ws.card or {} do
	if r.href == "tern-tern-agent-scheduler:job/" .. m.id then
		spark = r
	end
end
assert(spark and spark.text:find("^■ now · stopped") and spark.tone == "muted", "card: a row for the stopped job")
assert(spark.chart == nil, "card: no spark strip under 5 runs")
assert(headings(ws.card) == "Next up(1) Recent(nil)", "card: Running gone, Recent added, got " .. headings(ws.card))
print("PASS hover card shows each job's last outcome; its strip waits for 5 runs")

-- Run now on the card takes two clicks: the first only asks "Run now?" in place, and the question lapses.
local daily = row_with(ws.card, "run")
local n_inflight = #runner.inflight()
fake.emit("widget_action", { widget = "status", row = daily.id, act = "run" })
local armed = row_with(host_spec.render(nil).card, "run_confirm")
assert(armed and armed.id == daily.id and armed.actions[1].label == "Run now?" and armed.actions[1].selected, "a first click asks Run now? in place")
assert(#runner.inflight() == n_inflight, "a first click starts nothing")
local kind, payload = status.card_intent({ widget = "status", row = daily.id, act = "run_confirm" } :: any)
assert(kind == "run_now" and payload and payload.job_id == daily.id, "the second click runs it")
fake.advance(11000)
assert(row_with(host_spec.render(nil).card, "run") ~= nil, "unanswered, the question lapses")
print("PASS card Run now asks before it starts a run")

-- A window: with the host's widget in place it takes its own away; a paused hook brings it back.
status.register()
fake.advance(5100)
local last = wcalls[#wcalls]
assert(last.id == "status" and not last.on, "window steps aside for the host widget")
status.budget("timer", "paused")
last = wcalls[#wcalls]
assert(last.on and last.spec.render(nil).text == "Agent Scheduler paused · it ran too long", "a paused window shows its own widget")
assert(status.card_key(last.spec.render(nil).card) == status.card_key(host_spec.render(nil).card), "the window draws the same card as the host")
status.budget("timer", "resumed")
last = wcalls[#wcalls]
assert(not last.on, "window steps aside again once resumed")
print("PASS window widget only for window-side warnings")

-- The card's groups from a snapshot: headings, a meter per running run, a spark strip per job, rows that link.
local T0 = fake.chicago(2026, 10, 12, 12, 0, 0)
local snap = {
	format = 1,
	jobs = {
		{ id = "j_aaa1", name = "nightly", enabled = true, next_run = T0 + 3600 },
		{ id = "j_bbb2", name = "report", enabled = true, next_run = T0 + 7200 },
		{ id = "j_old9", name = "broken", enabled = false, invalid = "bad when" },
		-- an event job has no next run: Next up lists only timed runs
		{ id = "j_ccc3", name = "fixer", enabled = true, kind = "event", when = "When `npm test` fails in ~/app" },
	},
	inflight = {
		{ run_id = "r_aaa1_1", job_id = "j_aaa1", job_name = "nightly", state = "running", started = T0 - 1500, limit = 1800, slept = 60 },
		{ run_id = "r_bbb2_1", job_id = "j_bbb2", job_name = "report", state = "needs_input", started = T0 - 600, since = T0 - 240, limit = 1800 },
	},
	recent = {
		{ run_id = "r_bbb2_0", job_id = "j_bbb2", job_name = "report", state = "failed", ended = T0 - 3600 },
		{ run_id = "r_aaa1_0", job_id = "j_aaa1", job_name = "nightly", state = "finished", ended = T0 - 7200 },
		{ run_id = "r_aaa1_m", job_id = "j_aaa1", job_name = "nightly", state = "skipped", ended = T0 - 90000 },
		{ run_id = "r_aaa1_n1", job_id = "j_aaa1", job_name = "nightly", state = "missed", ended = T0 - 180000 },
		{ run_id = "r_aaa1_n2", job_id = "j_aaa1", job_name = "nightly", state = "cancelled", ended = T0 - 270000 },
		{ run_id = "r_aaa1_n3", job_id = "j_aaa1", job_name = "nightly", state = "finished", ended = T0 - 360000 },
		{ run_id = "r_old9_0", job_id = "j_old9", job_name = "broken", state = "finished", ended = T0 - 100 },
	},
}
local card = status.compute(snap, nil, T0, true).card
local function line(r)
	local acts = {}
	for _, a in r.actions or {} do
		table.insert(acts, a.id)
	end
	local bars = {}
	for _, b in (r.chart and r.chart.series) or {} do
		table.insert(bars, b.tone .. ":" .. b.value .. ":" .. b.label)
	end
	return table.concat({
		if r.heading then "#" else "",
		r.text or "",
		r.label or "",
		r.tone or "",
		if r.meter then string.format("%.2f", r.meter) else "",
		table.concat(acts, ","),
		(r.href or ""):gsub("^tern%-tern%-agent%-scheduler:", ""),
		table.concat(bars, ","),
	}, "|")
end
local want = {
	"#|⚠ Needs you|1|||||",
	"|report · needs you · 4m||warn||open|run/r_bbb2_1|",
	"#|● Running|1|||||",
	"|nightly · 24m 00s of 30m||warn|0.80|open,stop|run/r_aaa1_1|",
	"#|Next up|2|||||",
	"|nightly · 13:00||muted||run|job/j_aaa1|",
	"|report · 14:00||muted||run|job/j_bbb2|",
	"#|Recent||||||",
	"|✗ report · failed||error||open,seen|run/r_bbb2_0|",
	"|✗ report · failed 1h ago||error|||job/j_bbb2|",
	"|✓ nightly · finished 2h ago|||||job/j_aaa1|ok:0.5:✓ finished · Thu 08:00,muted:0.25:■ stopped · Fri 09:00,warn:0.25:◌ missed · Sat 10:00,muted:0.25:↷ skipped · Sun 11:00,ok:0.5:✓ finished · 10:00",
}
assert(#card == #want, "card rows: " .. #card)
for i, w in want do
	assert(line(card[i]) == w, "card row " .. i .. ": " .. line(card[i]))
end
for _, r in card do
	assert(string.find(r.text or "", "fixer", 1, true) == nil, "an event job isn't under Next up")
end
print("PASS card groups under headings, with a time-limit meter, spark strips and links")

-- Every link reads back as its run or job; nothing else does.
for _, r in card do
	if not r.heading then
		local kind, id = __mods.deeplink.parse(r.href)
		assert(kind ~= nil and (r.href:sub(-#id) == id), "row link reads back: " .. tostring(r.href))
	end
end
for _, url in {
	"https://example.com/run/r_aaa1_1",
	"tern-other-plugin:job/j_aaa1",
	"tern-tern-agent-scheduler:run/r_../../etc",
	"tern-tern-agent-scheduler:job/J_AAA1",
	"tern-tern-agent-scheduler:jobs/j_aaa1",
	"tern-tern-agent-scheduler:job/j_aaa1/extra",
	"tern-tern-agent-scheduler:",
} do
	assert(__mods.deeplink.parse(url) == nil, "not a card link: " .. url)
end
assert(__mods.deeplink.parse(nil) == nil and __mods.deeplink.parse(42) == nil, "not a URL")
print("PASS card links read back; other and malformed URLs are not claimed")

-- The shape key ignores ticking clocks and meters, and changes with a new outcome.
local key0 = status.card_key(card)
assert(status.card_key(status.compute(snap, nil, T0 + 5, true).card) == key0, "a ticking clock keeps the shape")
table.insert(snap.recent, 1, { run_id = "r_aaa1_2", job_id = "j_aaa1", job_name = "nightly", state = "finished", ended = T0 - 30 })
assert(status.card_key(status.compute(snap, nil, T0, true).card) ~= key0, "a new outcome changes the shape")
table.remove(snap.recent, 1)

-- A snapshot from before 0.15 has no limit: the run shows its time without a meter. Groups stop at 3 rows; the
-- heading still counts them all.
local old = table.clone(snap)
old.inflight = {}
for i = 1, 5 do
	table.insert(old.inflight, { run_id = "r_bbb2_n" .. i, job_id = "j_bbb2", job_name = "report", state = "needs_input", since = T0 - 60 * i })
end
table.insert(old.inflight, { run_id = "r_aaa1_1", job_id = "j_aaa1", job_name = "nightly", state = "running", started = T0 - 240 })
local oc = status.compute(old, nil, T0, true).card
assert(line(oc[1]) == "#|⚠ Needs you|5|||||" and oc[5].heading and oc[5].text == "● Running", "needs you capped at 3 rows under a heading of 5")
assert(line(oc[6]) == "|nightly · 4m 00s||accent||open,stop|run/r_aaa1_1|", "no limit, no meter: " .. line(oc[6]))
assert(#oc <= 32, "within the card's 32 rows")
print("PASS card stays small, and a pre-0.15 snapshot shows no meter")

-- A link click reaches the window's link route: a run opens like its Open button, a job opens in a new manager, on
-- the host whose card it is (the focused pane's, or this machine while this window draws its own widget).
tern.command = function() end
tern.files = { button = function() end }
local route
tern.route = {
	link = function(fn)
		route = fn
	end,
}
__mods.commands.register()
assert(route ~= nil, "a link route is registered")
local opened = {}
local cx = fake.window_cx({
	new_block = function(_self, kind, args, how)
		table.insert(opened, { kind = kind, args = args, how = how })
		return 1
	end,
	toast = function() end,
	window_key = function()
		return "w1"
	end,
})
cx.hosts.switch = function(_self, h)
	fake.current_host = if h == "local" then nil else h
end
local RUN = "tern-tern-agent-scheduler:run/r_aaa1_1"
local JOB = "tern-tern-agent-scheduler:job/j_aaa1"
local function click(url, pane)
	return route({ url = url, pane = pane or 5, mods = { cmd = false, alt = false, shift = false, ctrl = false } }, cx)
end
assert(click("https://example.com") == nil, "other links are left alone")
local s0 = #fake.sent_of("open_run", "local")
local bad = click("tern-tern-agent-scheduler:run/r_../x")
assert(bad and bad.handled == true and #fake.sent_of("open_run", "local") == s0 and #opened == 0, "a malformed link of ours opens nothing")
local d = click(RUN)
assert(d and d.handled == true and #fake.sent_of("open_run", "local") == s0 + 1, "a run link opens the run here")
assert(fake.sent_of("open_run", "local")[s0 + 1].data.run_id == "r_aaa1_1", "the clicked run")
d = click(JOB)
local o = opened[#opened]
assert(d and d.handled and o.kind == "tern-agent-scheduler.manager" and table.concat(o.args, ",") == "job,,j_aaa1" and o.how == "tab", "a job link opens the job in a manager")

fake.remote_hosts = { { id = 7, name = "devbox", state = "connected", replies = { open_run = { ok = true } } } }
fake.current_host = 7
click(RUN)
assert(#fake.sent_of("open_run", 7) == 1, "on a remote host's card, the run opens on that host")
local n = #opened
click(JOB)
assert(#opened == n + 1 and fake.current_host == 7 and opened[#opened].args[3] == "j_aaa1", "and the job opens in that host's manager")
-- The focused pane decides whose card shows.
fake.current_host = nil
local list = cx.hosts.list
cx.hosts.list = function(self)
	local hs = list(self)
	for _, h in hs do
		h.panes = if h.kind == "remote" then { 12 } else { 5 }
	end
	return hs
end
click(RUN, 12)
assert(#fake.sent_of("open_run", 7) == 2, "a remote pane's card opens on its host")
click(RUN, 5)
assert(#fake.sent_of("open_run", "local") == s0 + 2, "this machine's pane's card opens here")
-- While this window draws its own widget, its card is this machine's.
status.budget("timer", "paused")
assert(status.draws_widget(), "the window draws its own widget")
click(RUN, 12)
assert(#fake.sent_of("open_run", 7) == 2 and #fake.sent_of("open_run", "local") == s0 + 3, "the window's own card opens here")
status.budget("timer", "resumed")
cx.hosts.list = list
fake.remote_hosts = {}
print("PASS card links open the run or job on the card's host")
