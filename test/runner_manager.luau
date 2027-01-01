-- Manager timeline, retained counters, seen behavior and cron humanizer.
tern.ui = {
 span = function(t, s) return { t = t, s = s } end,
 node = function(k, p, c) return { k = k, p = p, c = c } end,
 el = function(k, p, c) return { k = k, p = p, c = c } end,
 text = function(spans) return { k = "text", p = {}, c = spans } end,
 rule = function(spans) return { k = "rule", p = {}, c = spans } end,
 col = function(c) return { k = "col", p = {}, c = c } end,
 row = function(c) return { k = "row", p = {}, c = c } end,
 badge = function(label, tone) return { k = "badge", p = { label = label, tone = tone }, c = {} } end,
 button = function(text, p) local q = p or {}; q.text = text; return { k = "button", p = q, c = {} } end,
}
local jobs, ledger, runner = __mods.jobs, __mods.ledger, __mods.runner
local H, T, C = __mods.mgr_history, __mods.mgr_timeline, __mods.mgr_common
fake.dirs["/home/u/proj"] = true
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))
runner.load()
local now = os.time()
local job = jobs.create({ name = "Recurring", when = "every 2h", cwd = "/home/u/proj" }, "review", "user", now)
local manual = jobs.create({ name = "Manual", when = "manual", cwd = "/home/u/proj" }, "review", "user", now)
local function finish(i, status)
 local t = now - 300 + i
 local r = ledger.new(job, { run_id = "r_" .. job.id:sub(3) .. "_" .. i, now = t, slot = t })
 ledger.transition(r, status, nil, { summary = "Result " .. i }, t)
 H.record(r)
 return r
end
finish(1, "failed")
finish(2, "missed")
finish(3, "cancelled")
assert(H.ensure(job.id).totals.failed == 1)
assert(H.ensure(job.id).totals.missed == 1)
assert(H.ensure(job.id).failed, "missed/cancelled must not clear the failure")
local function base(live)
 local rows = {
  { sec = "upcoming", key = job.id, job = job, js = jobs.state(job.id), kind = "job" },
  { sec = "upcoming", key = manual.id, job = manual, js = jobs.state(manual.id), kind = "job" },
 }
 local sections = { { id = "upcoming", rows = rows } }
 if live then table.insert(sections, { id = "running", rows = { { sec = "running", key = "r_live", kind = "run", job = job, run = { run_id = "r_live", job_id = job.id } } } }) end
 return { sections = sections }
end
local state = { looked_at = now - 400, mode = "list", cx = { pane = 123, render = function() end } }
local m = T.model(state, base(false))
assert(#m.sections[1].rows == 3)
assert(m.sections[1].rows[1].run.state == "failed", "results ascend toward now")
assert(m.sections[#m.sections].title == "Paused & needs fixing")
local busy = T.model(state, base(true))
local next_count, live_count = 0, 0
for _, r in busy.flat do
 if r.job.id == job.id and r.sec == "upcoming" then next_count += 1 end
 if r.job.id == job.id and r.sec == "running" then live_count += 1 end
end
assert(next_count == 0 and live_count == 1, "running job has no next-run duplicate")
print("PASS timeline order, manual group, running deduplication, missed != failed")
for i = 4, 84 do finish(i, "skipped") end
ledger.prune(job.id, { retain_runs = 5, retain_days = 90 }, now)
local h = H.ensure(job.id)
assert(h.totals.total == 84 and h.pending.total == 84, "counts survive pruning")
m = T.model(state, base(false))
local summary = m.sections[1].rows[#m.sections[1].rows]
assert(summary.error:find("84 runs", 1, true), summary.error)
assert(summary.error:find("1 failed, shown above", 1, true), summary.error)
assert(not summary.error:find("✗", 1, true), "summary uses words, not glyph counts")
print("PASS backlog counts independent of retention")
-- A newer completion must remain pending when an older three-second cohort fades.
local cutoff = now - 219
H.clear(cutoff)
assert(h.pending.total == 3, "only results through the checkpoint are seen")
assert(jobs.settings().last_looked == cutoff)
T.clear(state)
assert(h.pending.total == 0 and state.looked_at == now)
print("PASS host checkpoint and mark-all-seen")
for expr, expected in { ["0 */2 * * *"] = "Every 2 hours", ["0 */5 * * *"] = "Every 5 hours", ["*/7 * * * *"] = "Every 7 minutes", ["*/15 * * * *"] = "Every 15 minutes" } do
 assert(__mods.cron.describe(__mods.cron.parse(expr)) == expected, expr)
end
assert(jobs.set_settings({ manager_layout = "classic", manager_results = "stay" }))
assert(not jobs.set_settings({ manager_layout = "bad" }))
print("PASS cron steps and manager setting validation")
-- A new result's edge fades once the row was selected and the selection moved on, never on a timer; under Stay it
-- doesn't fade at all. The seen checkpoint moves on a key or click, or on leaving after one, never on its own.
fake.live_panes = { "123" }
local result = { key = "result", job = job, run = { state = "finished", ended = now, summary = "Reviewed" } }
T.result(state, result, true)
assert(T.result(state, result, false).p.role == "tas.new", "stay keeps the highlight after a selection pass")
jobs.set_settings({ manager_results = "fade" })
state.visited = {}
assert(T.result(state, result, false).p.role == "tas.new", "unselected: still new")
fake.advance(3100)
assert(T.result(state, result, false).p.role == "tas.new", "no fade on a timer")
assert(T.result(state, result, true).p.role == "tas.new", "the selected row keeps its edge")
assert(T.result(state, result, false).p.role == "tas.seen", "selected, then left: seen")
local real_clear, cleared = H.clear, {}
H.clear = function(at) table.insert(cleared, at) end
T.leave(state)
assert(#cleared == 0, "leaving without a key or click marks nothing seen")
T.looked(state)
assert(#cleared == 1 and cleared[1] == now, "a key or click marks what was shown seen, through its newest result")
T.looked(state)
T.leave(state)
assert(#cleared == 1, "nothing new shown since: no second checkpoint")
H.clear = real_clear
state.shown_at, state.cleared_at, state.touched = nil, nil, nil
print("PASS fade after a selection pass, stay, and the seen checkpoint on a key or leaving")
-- Review regressions: a result shows the time it's sorted by, future minutes ceil, previews omit heading syntax.
assert(C.in_text(now + 1501, now) == "in 26m")
assert(C.in_text(now + 1, now) == "in 1m")
assert(C.in_text(now + 6 * 3600 + 61, now) == "in 6h 2m")
assert(C.in_text(now, now) == "now")
assert(__mods.mgr_detail.prompt_preview("\n# Nightly tests\n\nDo the work.\nExtra") == "Nightly tests · Do the work.")
result.run.started = now - 600
result.run.created = now - 601
local result_node = T.result(state, result, false, now)
assert(result_node.p.label[1].t == __mods.timefmt.date("%H:%M", now) .. "  ", "today: its end time alone")
local older = { key = "older", job = job, run = { state = "finished", started = now - 86460, ended = now - 86400, summary = "Reviewed" } }
local older_node = T.result(state, older, false, now)
assert(older_node.p.label[1].t == "yesterday " and older_node.p.label[2].t == __mods.timefmt.date("%H:%M", now - 86400) .. "  ", "the day and the time are separate spans")
local timed = T.model(state, base(true), now)
assert(timed.sections[1].id == "now", "no results above now: the now rule leads")
assert(timed.sections[1].title == "now · " .. __mods.timefmt.date("%H:%M", now))
print("PASS now rule leads when only a live run is above next runs")
-- Calm, live-only, first-visit and unseen behavior (timeline layout).
assert(jobs.set_settings({ manager_layout = "timeline" }))
local function section(model, id)
 for _, s in model.sections do
  if s.id == id then return s end
 end
end
local function starts(s, prefix) return type(s) == "string" and s:sub(1, #prefix) == prefix end
local function mkstate(looked_at)
 return {
  cx = { pane = 123, cols = 100, render = function() end },
  pane_id = "123", mode = "list", looked_at = looked_at,
  seen_results = {}, seen_pending = {}, sel_idx = 1, folds = {},
  notice_at = 0, example_sel = 1,
 }
end
local calm = mkstate(now)
local mc = T.model(calm, base(false))
assert(section(mc, "results") == nil and section(mc, "now") == nil, "calm timeline has no results or now rule")
assert(starts(mc.quiet, "Nothing new since "), tostring(mc.quiet))
assert(mc.unseen == false, "nothing to mark seen")
print("PASS calm timeline: no results, no now rule, quiet line")
local ml = T.model(calm, base(true))
assert(section(ml, "results") == nil and section(ml, "now") ~= nil, "live run alone keeps the now rule")
assert(type(ml.quiet) == "string" and ml.unseen == false)
print("PASS live-only timeline: now rule without results, quiet line kept")
local mr = T.model(mkstate(0), base(false))
assert(section(mr, "results").title == "Results so far", section(mr, "results").title)
assert(mr.quiet == nil and mr.unseen == true)
print("PASS results with no last-looked time are titled Results so far")
local function key(state, name)
 return __mods.mgr_list.key(state, { name = name, shift = false, ctrl = false, alt = false, meta = false })
end
assert(key(calm, "s") == false, "s with nothing unseen does nothing")
local unseen = mkstate(now - 400)
assert(key(unseen, "s") == true, "s marks results seen")
assert(unseen.looked_at >= now, "checkpoint advanced")
print("PASS mark all seen only when something is unseen")
-- First visit: a job with no runs, nothing has run yet.
local ids = {}
for _, j in jobs.list() do table.insert(ids, j.id) end
for _, id in ids do assert(jobs.delete(id, now)) end
local fresh = jobs.create({ name = "Fresh review", when = "every 2h", cwd = "/home/u/proj" }, "review", "user", now)
local first = mkstate(0)
local mf = __mods.mgr_list.model(first)
assert(starts(mf.quiet, "Nothing has run yet. "), tostring(mf.quiet))
assert(mf.quiet:find("Fresh review runs first, ", 1, true), mf.quiet)
assert(section(mf, "results") == nil and section(mf, "now") == nil and mf.unseen == false)
print("PASS first visit names the first run")
-- Empty state: examples, one primary action, no job left.
assert(jobs.delete(fresh.id, now))
local function find(node, pred)
 if type(node) ~= "table" then return nil end
 if node.p ~= nil and pred(node) then return node end
 for _, c in node.c or {} do
  local hit = find(c, pred)
  if hit then return hit end
 end
end
local empty = mkstate(0)
local main, dock = __mods.mgr_list.view(empty)
local heading = find(main, function(n) return n.p.role == "tas.timeline-heading" end)
assert(heading ~= nil and heading.c[1].t == "Start from an example", "empty state heading")
local use = find(dock, function(n) return n.k == "button" and n.p.actions ~= nil and n.p.actions.click == "example" end)
assert(use ~= nil, "dock offers Use example")
__mods.mgr_list.event(empty, { ev = "action", act = "example" })
assert(empty.form ~= nil, "Use example opens the New job form")
print("PASS empty state: example heading, Use example action opens a draft")

-- The manager block mirrors unacknowledged failures with cx:status("error"), and clears it once acknowledged
local calls = {}
local st = { cx = { pane = 1, render = function() end, status = function(_, s, o)
 table.insert(calls, { s = s, msg = o and o.msg })
end } }
local fj = jobs.create({ name = "Failing", when = "manual", cwd = "/home/u/proj" }, "review", "user", now)
local fr = ledger.new(fj, { run_id = "r_" .. fj.id:sub(3) .. "_1", now = now - 60, slot = now - 60 })
ledger.transition(fr, "failed", nil, { summary = "boom" }, now - 60)
ledger.save(fr)
runner.changed()
C.sync_status(st)
local snap, hot = __mods.snapshot.last()
assert(hot ~= nil and hot.failed_unseen >= 1, "a failed run is unacknowledged")
assert(#calls == 1 and calls[1].s == "error", "error status while failed runs are unacknowledged")
assert(calls[1].msg == __mods.fmt.failed_label(hot.failed_unseen, snap.recent), "status text matches the status line: " .. tostring(calls[1].msg))
C.sync_status(st)
assert(#calls == 1, "an unchanged label calls Tern once")
for _, r in ledger.recent(nil, 80) do
 if r.state == "failed" or r.state == "timed_out" then
  runner.ack_failed(r.run_id)
 end
end
fake.advance(2000)
C.sync_status(st)
local _, hot2 = __mods.snapshot.last()
assert(hot2.failed_unseen == 0, "acknowledged runs are no longer counted")
assert(#calls == 2 and calls[2].s == nil, "status cleared once acknowledged")
print("PASS manager block mirrors unacknowledged failures")

-- A press on the backdrop closes a dialog as its quiet button does; the stop confirm needs an answer.
local Sheets = __mods.mgr_sheets
for _, sheet in { { kind = "help" }, { kind = "conditions", checking = true }, { kind = "first_run" }, { kind = "run_anyway", text = "outside its hours" } } do
 local dstate = { mode = "list", sheet = sheet }
 local outside = (Sheets.layer(dstate).p.actions or {}).outside
 assert(type(outside) == "string", sheet.kind .. " has a backdrop action")
 Sheets.event(dstate, { ev = "action", id = "layer.dialog", act = outside })
 assert(dstate.sheet == nil, sheet.kind .. " closes on a backdrop press")
end
local confirm = { mode = "list", sheet = { kind = "confirm_stop", run_id = "r_none" } }
assert(Sheets.layer(confirm).p.actions == nil, "the stop confirm has no backdrop action")
print("PASS a backdrop press closes dialogs but never answers the stop confirm")

-- An event job (0.18) sits in Next runs after the timed runs, and is never what runs next.
local followed = jobs.create({ name = "Hourly", when = "every 1h", cwd = "/home/u/proj" }, "review", "user", now)
local ej = jobs.create({ name = "After hourly", on = { event = "job", job = followed.id, outcome = "failed" }, cwd = "/home/u/proj" }, "look into it", "user", now)
assert(ej ~= nil, "event job created")
local tm = __mods.mgr_list.model({ looked_at = os.time(), seen_results = {}, folds = {} })
local up
for _, sec in tm.sections do
 if sec.id == "upcoming" then up = sec end
end
assert(up ~= nil and up.rows[#up.rows].job.id == ej.id, "the event job comes after the timed runs")
assert(tm.next_job == nil or tm.next_job.id ~= ej.id, "an event job is never next")
print("PASS an event job waits in Next runs after the timed runs")

-- A folded backlog row never claims a latest outcome the job no longer has (0.18.1): when the job's newest result is
-- the pinned failure, the row shows that failure's glyph and word and names the earlier summary as "before the failure".
do
 local t0 = os.time()
 local nightly = jobs.create({ name = "Nightly tests", when = "every 2h", cwd = "/home/u/proj" }, "test", "user", t0)
 local filler = jobs.create({ name = "Filler", when = "every 2h", cwd = "/home/u/proj" }, "fill", "user", t0)
 local fst = { looked_at = t0 - 1000, mode = "list", cx = { pane = 124, render = function() end } }
 T.model(fst, { sections = {} })
 local function run(j, id, status, summary, t)
  local r = ledger.new(j, { run_id = id, now = t, slot = t })
  if status == "finished" then ledger.transition(r, "launching", nil, nil, t); ledger.transition(r, "running", nil, nil, t) end
  ledger.transition(r, status, nil, { summary = summary }, t)
  H.record(r)
  return r
 end
 for i = 1, 8 do run(filler, "r_fill_" .. i, "skipped", "Skipped " .. i, t0 - 900 + i) end
 run(nightly, "r_nightly_ok", "finished", "All 411 tests passed.", t0 - 500)
 local bad = run(nightly, "r_nightly_bad", "failed", "3 tests failed.", t0 - 400)
 local fm = T.model(fst, { sections = {} })
 local folded, fill_row, pinned
 for _, r in fm.flat do
  if r.key == nightly.id then folded = r end
  if r.key == filler.id then fill_row = r end
  if r.key == bad.run_id then pinned = r end
 end
 assert(pinned ~= nil, "the failure keeps its own row")
 assert(folded ~= nil and folded.error ~= nil, "Nightly tests folds into one summary row")
 assert(folded.error:find("1 failed, shown above · latest before the failure “All 411 tests passed.”", 1, true), folded.error)
 assert(not folded.error:find(" · latest “", 1, true), "the passing run is not called the latest: " .. folded.error)
 assert(folded.run.run_id == bad.run_id, "the folded row stands for the job's newest result")
 local node = T.result(fst, folded, false, t0)
 assert(node.p.label[1].t == "✗ Nightly tests" and node.p.label[2].t == " · failed", "the folded row's glyph and word are the newest result's: " .. node.p.label[1].t .. node.p.label[2].t)
 assert(node.p.detail[1].s == "muted" and node.p.role ~= "tas.new-failed", "the pinned failure row carries the red edge and text, not the summary")
 assert(fill_row ~= nil and fill_row.error:find(" · latest “Skipped 8”", 1, true), "a group whose newest result isn't a failure still says latest: " .. tostring(fill_row and fill_row.error))
 assert(T.result(fst, fill_row, false, t0).p.label[1].t == "↷ Filler", "a skipped group keeps the skipped glyph")
end
print("PASS a folded row's latest outcome matches the job's newest result")

-- Run now with conditions: "Run anyway?" opens only where the key was pressed; anywhere else the answer is a notice.
do
	local R = __mods.mgr_run
	local cj = jobs.create({ name = "Checked", when = "manual", cwd = "/home/u/proj" }, "review", "user", now)
	cj.conditions = { { type = "window" } }
	local answer
	local check = runner.check_conditions
	runner.check_conditions = function(_id, cb) answer = cb end
	local function ask(s)
		s.sheet, s.notice = nil, nil
		R.run_now(s, cj.id, { toast = true })
	end
	local no = { ok = false, code = "cond_window", text = "outside its hours" }
	local function fresh_state()
		return { mode = "list", sel = { sec = "upcoming", key = cj.id }, cx = { pane = 1, render = function() end } }
	end
	local s = fresh_state()
	ask(s)
	s.sel = { sec = "rest", key = cj.id } -- redrawn: the same row, now in another section
	answer(no)
	assert(s.sheet ~= nil and s.sheet.kind == "run_anyway", "same place: asks")
	for what, move in {
		form = function(x) x.mode = "form" end,
		sheet = function(x) x.sheet = { kind = "help" } end,
		selection = function(x) x.sel = { sec = "upcoming", key = "j_other" } end,
		detail = function(x) x.mode, x.detail = "detail", { job_id = "j_other" } end,
	} do
		s = fresh_state()
		ask(s)
		move(s)
		local before = s.sheet
		answer(no)
		assert(s.sheet == before, what .. ": no dialog over what the user moved to")
		assert(s.notice == "Checked didn't start: outside its hours.", what .. ": says why, got " .. tostring(s.notice))
	end
	runner.check_conditions = check
end
print("PASS a late condition answer never takes the keyboard")
