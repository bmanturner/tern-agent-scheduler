-- Event triggers in the job form (0.18): When's Schedule / On event choice, the On event rows per event, the live
-- sentence, the form's validation messages, event phrasing typed into Schedule, saving and editing an event job,
-- and the trigger words (lib/trigger_text.luau, schedule.parse_event).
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
local textfield, F, P = __mods.textfield, __mods.mgr_form, __mods.mgr_prefs
local jobs, runner, schedule, trigger_text = __mods.jobs, __mods.runner, __mods.schedule, __mods.trigger_text

local function key(name, text, mods)
	local m = mods or {}
	return { name = name, text = text, ctrl = m.ctrl == true, alt = m.alt == true, shift = m.shift == true, meta = m.meta == true }
end
-- The row ids of the Job section (the When rows live there).
local function ids(state)
	local out = {}
	for _, r in F.sections(state, F.errors(state))[1].rows do
		table.insert(out, r.id)
	end
	return table.concat(out, ",")
end
local function row(state, id)
	return P.find(F.sections(state, F.errors(state)), id)
end

-- ---------- the words ----------
local function name_of(id)
	return if id == "j1" then "nightly-tests" else nil
end
local D = trigger_text.describe
assert(D({ event = "command", pattern = "npm test", outcome = "failed", scope = "folder" }, name_of, "~/app") == "When `npm test` fails in ~/app")
assert(D({ event = "command", pattern = "pytest*", outcome = "finished", scope = "anywhere" }, name_of, "~/app") == "When `pytest*` succeeds anywhere")
assert(D({ event = "command", pattern = "make", outcome = "any", min_ms = 120000 }, name_of, "~/app") == "When `make` finishes after running at least 2m in ~/app")
assert(D({ event = "job", job = "j1", outcome = "failed" }, name_of, "~/app") == "After nightly-tests fails")
assert(D({ event = "job", job = "j1", outcome = "reported" }, name_of, nil) == "After nightly-tests reports something")
assert(D({ event = "job", job = "gone", outcome = "any" }, name_of, nil) == "After another job runs")
assert(D({ event = "agent_done", outcome = "finished", scope = "folder" }, name_of, "~/app") == "When an agent finishes in ~/app")
assert(D({ event = "agent_needs_you", scope = "anywhere" }, name_of, "~/app") == "When an agent needs you anywhere")
local E = trigger_text.event
assert(E({ kind = "command", text = "`npm test` failed", pane = 3, at = 0 }) == "`npm test` failed in pane 3")
assert(E({ kind = "job", text = "nightly-tests failed", at = 0 }) == "nightly-tests failed")
assert(E({ kind = "agent_state", text = "an agent finished in ~/app", pane = 4, at = 0, count = 3 }) == "an agent finished in ~/app and 2 more")
assert(trigger_text.why("cooldown") == "cooldown" and trigger_text.why("limit") == "limit reached")
print("PASS trigger sentences and started-by texts")

local function parsed(text)
	local p, hint = schedule.parse_event(text)
	return p, hint
end
local p = parsed("after nightly-tests fails")
assert(p.on.event == "job" and p.on.outcome == "failed" and p.job_name == "nightly-tests")
p = parsed("After Nightly-Tests reports something")
assert(p.on.outcome == "reported" and p.job_name == "Nightly-Tests", "job names keep their case")
p = parsed("after weekly-report")
assert(p.on.outcome == "any" and p.job_name == "weekly-report")
p = parsed("when `npm test` fails")
assert(p.on.event == "command" and p.on.pattern == "npm test" and p.on.outcome == "failed" and p.on.scope == "folder")
p = parsed("when pytest -x succeeds anywhere")
assert(p.on.pattern == "pytest -x" and p.on.outcome == "finished" and p.on.scope == "anywhere")
p = parsed("when make finishes after 5m")
assert(p.on.pattern == "make" and p.on.outcome == "any" and p.on.min_ms == 300000)
p = parsed("when an agent finishes here")
assert(p.on.event == "agent_done" and p.on.outcome == "finished" and p.on.scope == "folder")
p = parsed("when an agent needs you anywhere")
assert(p.on.event == "agent_needs_you" and p.on.scope == "anywhere")
local none, hint = parsed("weekdays 9am")
assert(none == nil and hint == nil, "a schedule isn't event phrasing")
none, hint = parsed("when the moon is full")
assert(none == nil and type(hint) == "string" and string.find(hint, "when npm test fails", 1, true) ~= nil, "event-like but not understood")
print("PASS event phrasing parses into a trigger")

-- ---------- the form ----------
F.refresh_roles = function(_state) end
fake.dirs["/home/u/proj"] = true
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))
runner.load()
local nightly = jobs.create({ name = "nightly-tests", when = "daily 02:00", cwd = "/home/u/proj" }, "run the tests", "user", os.time())
assert(nightly ~= nil, "nightly-tests created")
local manager = __mods.manager
local function block_cx()
	return { pane = 41, cols = 100, render = function() end, status = function() end, focus = function() end }
end

local st = manager.init(block_cx(), { "new", "/home/u/proj" }, nil)
local form = st.form
assert(form.trigger == "schedule", "a New job starts on a schedule")
assert(ids(st) == "name,prompt,trigger,when,only_when,catch_up,folder,profile,role,session", "schedule rows: " .. ids(st))
local trig = row(st, "trigger")
assert(trig.label == "When" and trig.control.style == "segmented" and trig.control.value == "schedule")
assert(row(st, "when").label == "Schedule")

F.event(st, { ev = "change", item = "trigger", value = "event" })
assert(form.trigger == "event" and form.on_event == "command" and form.on_outcome == "failed" and form.on_scope == "folder")
assert(ids(st) == "name,prompt,trigger,on_event,on_pattern,on_outcome,on_long,on_scope,only_when,folder,profile,role,session", "command rows: " .. ids(st))
local ev_row = row(st, "on_event")
assert(string.find(ev_row.hint, "Events that happen while Tern isn't running are lost", 1, true) ~= nil, "the lost-events note")
assert(row(st, "trigger").hint == "When a command fails in ~/proj", "sentence: " .. tostring(row(st, "trigger").hint))
print("PASS When turns On event: Event, Command, Match, Took at least, Where; no Missed runs")

-- validation: a command event needs a pattern
F.save(st, false)
local errs = F.errors(st)
assert(errs.on_pattern == "Type a command pattern.", tostring(errs.on_pattern))
assert(form.focus == "name" or form.focus == "prompt" or form.focus == "on_pattern", "focus on a failing row")
textfield.set(form.on_pattern, "npm test")
F.event(st, { ev = "change", item = "on_long", value = 5 })
assert(row(st, "trigger").hint == "When `npm test` fails after running at least 5m in ~/proj", tostring(row(st, "trigger").hint))
F.event(st, { ev = "change", item = "on_scope", value = "anywhere" })
F.event(st, { ev = "change", item = "on_outcome", value = "any" })
assert(row(st, "trigger").hint == "When `npm test` finishes after running at least 5m anywhere")
print("PASS the sentence follows the rows")

-- After a job: Job instead of Command, no Where; the job must be picked
F.event(st, { ev = "change", item = "on_event", value = "job" })
assert(ids(st) == "name,prompt,trigger,on_event,on_job,on_outcome,only_when,folder,profile,role,session", "job rows: " .. ids(st))
assert(form.on_outcome == "any", "the outcome carries over when the new event has it")
local job_row = row(st, "on_job")
assert(job_row.control.options[2].label == "nightly-tests" and job_row.control.options[2].value == nightly.id)
F.save(st, false)
assert(F.errors(st).on_job == "Pick the job it follows.", tostring(F.errors(st).on_job))
assert(row(st, "on_job").warning == "Pick the job it follows.", "shown after Save")
F.event(st, { ev = "change", item = "on_job", value = nightly.id })
F.event(st, { ev = "change", item = "on_outcome", value = "failed" })
assert(F.errors(st).on_job == nil)
assert(row(st, "trigger").hint == "After nightly-tests fails")
-- agents: needs you has nothing to match
F.event(st, { ev = "change", item = "on_event", value = "agent_needs_you" })
assert(ids(st) == "name,prompt,trigger,on_event,on_scope,only_when,folder,profile,role,session", "needs-you rows: " .. ids(st))
F.event(st, { ev = "change", item = "on_event", value = "agent_done" })
assert(form.on_outcome == "any", "Either carries over from needs you")
assert(row(st, "on_outcome").control.options[2].label == "Error")
print("PASS rows per event and the Pick the job it follows check")

-- keys: ←→ flip the segmented When and Where
form.focus = "on_scope"
F.key(st, key("left"))
assert(form.on_scope == "folder", "← picks This folder")
form.focus = "trigger"
F.key(st, key("left"))
assert(form.trigger == "schedule" and P.find(F.sections(st), "on_event") == nil, "← back to Schedule")
F.key(st, key("enter"))
assert(form.trigger == "event", "Enter flips to On event")
F.event(st, { ev = "change", item = "trigger", value = "schedule" })
print("PASS keyboard flips When and Where")

-- event phrasing typed into Schedule becomes the rows
local before = form.when.text
F.event(st, { ev = "activate", id = "main.prefs", item = "when" })
assert(form.editing ~= nil and form.editing.row == "when")
textfield.set(form.when, "after nightly-tests finishes")
F.key(st, key("enter"))
assert(form.editing == nil and form.trigger == "event", "phrasing turns When to On event")
assert(form.on_event == "job" and form.on_job == nightly.id and form.on_outcome == "finished", "rows from the phrase")
assert(form.when.text == before, "the schedule text is kept for switching back")
assert(row(st, "trigger").hint == "After nightly-tests finishes")
F.event(st, { ev = "change", item = "trigger", value = "schedule" })
F.event(st, { ev = "activate", id = "main.prefs", item = "when" })
textfield.set(form.when, "after nobody-here fails")
F.key(st, key("enter"))
assert(form.trigger == "event" and form.on_job == "", "an unknown job leaves Job empty")
assert(F.errors(st).on_job == "No job named nobody-here. Pick the job it follows.", tostring(F.errors(st).on_job))
F.event(st, { ev = "change", item = "trigger", value = "schedule" })
F.event(st, { ev = "activate", id = "main.prefs", item = "when" })
textfield.set(form.when, "when npm test fails")
F.key(st, key("enter"))
assert(form.on_event == "command" and form.on_pattern.text == "npm test" and form.on_scope == "folder")
print("PASS event phrasing in Schedule fills in the On event rows")

-- saved state keeps the choice and its rows, and a Command edit in progress
F.event(st, { ev = "activate", id = "main.prefs", item = "on_pattern" })
assert(form.editing ~= nil and form.editing.row == "on_pattern", "Command is a text row")
local snap = F.snapshot(form)
local st_r = manager.init(block_cx(), { "list" }, nil)
assert(F.restore(st_r, snap), "restored")
assert(st_r.form.trigger == "event" and st_r.form.on_event == "command" and st_r.form.on_pattern.text == "npm test")
assert(st_r.form.editing ~= nil and st_r.form.editing.row == "on_pattern", "with Command still being edited")
F.cancel(st_r)
F.key(st, key("enter"))
assert(form.editing == nil)
print("PASS an open On event form survives a reload")

-- save: an event job with no schedule
textfield.set(form.name, "test-fixer")
textfield.set(form.prompt, "Fix the failing tests.")
F.save(st, false)
fake.run_until(function() return st.mode ~= "form" end, 5000)
assert(st.mode ~= "form", "saved")
local saved
for _, j in jobs.list() do
	if j.name == "test-fixer" then
		saved = j
	end
end
assert(saved ~= nil and type(saved.on) == "table", "saved with its trigger")
assert(saved.on.event == "command" and saved.on.pattern == "npm test" and saved.on.outcome == "failed" and saved.on.scope == "folder")
assert(saved.schedule.kind == "event" and jobs.state(saved.id).next_run == nil, "no schedule, no next run")
print("PASS Save makes an event job")

-- edit: the form comes up On event; a changed row saves only the trigger
local st2 = manager.init(block_cx(), { "edit", "/home/u/proj", saved.id, "{}" }, nil)
local f2 = st2.form
assert(f2.trigger == "event" and f2.on_pattern.text == "npm test" and not F.dirty(f2), "Edit opens on its trigger, unchanged")
jobs.update(saved.id, { quiet_ok = true }, nil, os.time()) -- changed elsewhere while the form is open
F.event(st2, { ev = "change", item = "on_outcome", value = "any" })
F.save(st2, false)
fake.run_until(function() return st2.mode ~= "form" end, 5000)
local after = jobs.get(saved.id)
assert(after.on.outcome == "any" and after.on.pattern == "npm test", "the trigger change saved")
assert(after.quiet_ok == true, "a field changed elsewhere is kept")
-- switching back to a schedule clears the trigger
local st3 = manager.init(block_cx(), { "edit", "/home/u/proj", saved.id, "{}" }, nil)
F.event(st3, { ev = "change", item = "trigger", value = "schedule" })
textfield.set(st3.form.when, "daily 08:00")
F.save(st3, false)
fake.run_until(function() return st3.mode ~= "form" end, 5000)
after = jobs.get(saved.id)
assert(after.on == nil and after.schedule.input == "daily 08:00", "Schedule replaced the trigger")
print("PASS Edit saves only the changed trigger and switching to Schedule clears it")

-- edit args from Carly or the palette: `on` and event phrasing in `when` both open On event
local st4 = manager.init(block_cx(), { "edit", "/home/u/proj", saved.id, '{"when":"after nightly-tests fails"}' }, nil)
assert(st4.form.trigger == "event" and st4.form.on_job == nightly.id and st4.form.focus == "trigger", "phrasing in edit args")
F.cancel(st4)
local st5 = manager.init(block_cx(), { "new", "/home/u/proj", "", '{"on":{"event":"command","pattern":"git push","outcome":"failed","scope":"folder"}}' }, nil)
assert(st5.form.trigger == "event" and st5.form.on_pattern.text == "git push", "`on` in new-form fields")
assert(st5.form.on_event == "command")
F.cancel(st5)
print("PASS edit and draft args open On event")

-- a loop is refused with the cycle named
local weekly = jobs.create({ name = "weekly-report", on = { event = "job", job = nightly.id, outcome = "finished" }, cwd = "/home/u/proj" }, "write the report", "user", os.time())
assert(weekly ~= nil, "weekly-report follows nightly-tests")
local st6 = manager.init(block_cx(), { "edit", "/home/u/proj", nightly.id, "{}" }, nil)
F.event(st6, { ev = "change", item = "trigger", value = "event" })
F.event(st6, { ev = "change", item = "on_event", value = "job" })
F.event(st6, { ev = "change", item = "on_job", value = weekly.id })
local loop = F.errors(st6).on_job
assert(type(loop) == "string" and string.find(loop, "That would make a loop: ", 1, true) == 1, tostring(loop))
assert(string.find(loop, "nightly-tests", 1, true) ~= nil and string.find(loop, "weekly-report", 1, true) ~= nil, loop)
local own = row(st6, "on_job")
for _, o in own.control.options do
	assert(o.value ~= nightly.id, "a job can't follow itself")
end
F.cancel(st6)
print("PASS a loop is refused with the cycle named: " .. loop)

-- a New job's seeded Schedule: typing replaces it, straight on the row or after Enter, and an event phrase saves an
-- On event job; the seed shows selected while it would be replaced (F33)
local function type_text(state, s)
	for ch in string.gmatch(s, ".") do
		F.key(state, key(if ch == " " then "space" else ch, ch))
	end
end
for i, via_enter in { false, true } do
	local stn = manager.init(block_cx(), { "new", "/home/u/proj" }, nil)
	local fn = stn.form
	assert(fn.when.text == "weekdays 09:00", "seeded")
	textfield.set(fn.name, "fixer-" .. i)
	textfield.set(fn.prompt, "Fix the failing tests.")
	fn.focus = "when"
	if via_enter then
		F.key(stn, key("enter"))
		assert(fn.editing ~= nil and fn.editing.row == "when")
	end
	type_text(stn, "when npm test fails")
	assert(fn.when.text == "when npm test fails", "typing replaced the seed: " .. fn.when.text)
	F.key(stn, key("enter"))
	assert(fn.trigger == "event" and fn.on_pattern.text == "npm test", "an On event job")
	F.save(stn, false)
	fake.run_until(function() return stn.mode ~= "form" end, 5000)
	local got
	for _, j in jobs.list() do
		if j.name == "fixer-" .. i then
			got = j
		end
	end
	assert(got ~= nil and type(got.on) == "table" and got.on.pattern == "npm test" and got.on.outcome == "failed", "saved On event")
end
-- the open edit shows the seed selected; ⌫ clears it, ← collapses the selection and keeps it
local function input_of(n)
	if type(n) ~= "table" then return nil end
	if n.k == "input" then return n end
	for _, c in n.c or {} do
		local hit = input_of(c)
		if hit then return hit end
	end
	return nil
end
local stk = manager.init(block_cx(), { "new", "/home/u/proj" }, nil)
stk.form.focus = "when"
F.key(stk, key("enter"))
local inp = input_of(manager.view(stk, stk.cx).main)
assert(inp ~= nil and inp.p.anchor == 0 and inp.p.cursor == 14, "the seed is drawn selected")
F.key(stk, key("backspace"))
assert(stk.form.when.text == "", "⌫ clears the selected seed")
assert(input_of(manager.view(stk, stk.cx).main).p.anchor == nil, "no selection once cleared")
F.cancel(stk)
local stl = manager.init(block_cx(), { "new", "/home/u/proj" }, nil)
stl.form.focus = "when"
F.key(stl, key("enter"))
F.key(stl, key("left"))
type_text(stl, "5")
assert(stl.form.when.text == "weekdays 09:050", "← keeps the seed: " .. stl.form.when.text)
assert(input_of(manager.view(stl, stl.cx).main).p.anchor == nil, "no selection after ←")
F.cancel(stl)
-- a native edit event appending to the seed replaces it too
local ste = manager.init(block_cx(), { "new", "/home/u/proj" }, nil)
ste.form.focus = "when"
F.key(ste, key("enter"))
F.edit_event(ste, { ev = "edit", from = 14, to = 14, len = 14, text = "in 30m", cursor = 20 })
assert(ste.form.when.text == "in 30m", "native typing replaced the seed: " .. ste.form.when.text)
F.cancel(ste)
print("PASS typing onto a New job's seeded Schedule replaces it")
