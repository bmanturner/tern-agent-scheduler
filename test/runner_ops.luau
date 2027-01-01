-- Window messages (lib/ops.luau): not running, hello, sync, run_now outcomes, pause/resume, job_edit tiers and checks,
-- unknown ops, a raising op, async answers, exactly one answer each.
local jobs, runner, ops, validate = __mods.jobs, __mods.runner, __mods.ops, __mods.validate

fake.dirs["/home/u/proj"] = true
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))

local running = false
ops.listen(function()
	return if running then runner.handlers() else nil
end)

local function send(op, fields, opts)
	local data = { v = 1, op = op }
	for k, v in pairs(fields or {}) do
		data[k] = v
	end
	return fake.message(data, opts)
end
local function show(r)
	return tern.json.encode(r)
end

-- 1. before the runner runs, every op says so
local r0 = send("hello")
assert(r0 and r0.ok == false and r0.code == "not_running", "not running: " .. show(r0))
print("PASS not running: " .. r0.error)

runner.load()
running = true
fake.advance(1000)

-- 2. hello
local h = send("hello")
assert(h and h.ok == true and h.protocol == 1 and h.os == tern.runtime.os and type(h.rev) == "number", "hello: " .. show(h))
print("PASS hello protocol " .. h.protocol .. " os " .. h.os)

-- 3. sync, with and without rev
local base = jobs.create({ name = "existing", prompt = "x", when = "daily 09:00", cwd = "/home/u/proj" }, "keep me", "user", os.time())
assert(base, "seed job")
runner.changed()
local s1 = send("sync")
assert(s1 and s1.ok == true and s1.snap ~= nil and s1.hot ~= nil, "sync: " .. show(s1))
assert(s1.rev == s1.snap.rev and s1.hot.rev == s1.rev, "one rev: " .. show(s1.hot))
fake.settle()
local disk = tern.json.decode(fake.read("/d/snapshot.json"))
assert(disk.rev == s1.rev and #disk.jobs == #s1.snap.jobs and s1.snap.jobs[1].name == "existing", "same as snapshot.json")
local s2 = send("sync", { rev = s1.rev })
assert(s2 and s2.ok == true and s2.snap == nil and s2.hot ~= nil and s2.rev == s1.rev, "unchanged rev: no snap: " .. show(s2))
local s3 = send("sync", { rev = s1.rev - 1 })
assert(s3 and s3.snap ~= nil, "older rev: snap")
print("PASS sync with and without rev")

-- 4. run_now outcomes
local ok1 = send("run_now", { job_id = base.id })
assert(ok1 and ok1.ok == true and type(ok1.rev) == "number", "run_now: " .. show(ok1))
local busy = send("run_now", { job_id = base.id })
assert(busy and busy.ok == false and busy.code == "already_running", "already running: " .. show(busy))
print("PASS run_now ok, then " .. busy.code .. ": " .. busy.error)
assert(send("pause_all").ok == true and jobs.settings().paused_all == true, "pause_all")
local paused = send("run_now", { job_id = base.id })
assert(paused and paused.ok == false and paused.code == "paused_all", "paused all: " .. show(paused))
print("PASS run_now " .. paused.code .. ": " .. paused.error)
assert(send("resume_all").ok == true and jobs.settings().paused_all == false, "resume_all")
local gone = send("run_now", { job_id = "j_zzzzzzzz" })
assert(gone and gone.code == "no_job", "unknown job: " .. show(gone))
print("PASS run_now " .. gone.code .. ": " .. gone.error)

-- 5. pause / resume
local p = send("pause", { job_id = base.id })
assert(p and p.ok == true and jobs.get(base.id).enabled == false, "pause: " .. show(p))
local p2 = send("pause", { job_id = base.id })
assert(p2 and p2.ok == true, "pausing a paused job is fine")
local rs = send("resume", { job_id = base.id })
assert(rs and rs.ok == true and jobs.get(base.id).enabled == true and jobs.state(base.id).next_run ~= nil, "resume: " .. show(rs))
print("PASS pause and resume")

-- 6. job_edit: each change that applies directly
local job = jobs.create({ name = "editable", prompt = "x", when = "daily 09:00", cwd = "/home/u/proj" }, "edit me", "user", os.time())
assert(job, "second job")
runner.changed()
local id = job.id
local function edit(changes, who)
	return send("job_edit", { job_id = id, changes = changes, who = who or "palette" })
end

local e1 = edit({ enabled = false })
assert(e1 and e1.ok == true and e1.job.id == id and e1.job.enabled == false and jobs.get(id).enabled == false, "enabled: " .. show(e1))
assert(jobs.get(id).changed_by.who == "palette" and jobs.get(id).changed_by.keys[1] == "enabled", "who changed it")
assert(edit({ enabled = true }).job.enabled == true and jobs.state(id).next_run ~= nil, "resumed and armed")
local e2 = edit({ name = "renamed-job" }, "carly")
assert(e2 and e2.ok == true and e2.job.name == "renamed-job" and jobs.get(id).name == "renamed-job", "name: " .. show(e2))
assert(jobs.get(id).changed_by.who == "carly" and jobs.get(id).changed_by.keys[1] == "name", "Carly recorded")
local e3 = edit({ when = "weekdays 9am" })
assert(e3 and e3.ok == true and e3.job.when == "Weekdays at 09:00", "when: " .. show(e3))
local e4 = edit({ role = "@smol" })
assert(e4 and e4.ok == true and e4.job.role == "smol", "role: " .. show(e4))
local e5 = edit({ quiet_ok = true })
assert(e5 and e5.ok == true and jobs.get(id).quiet_ok == true, "quiet_ok: " .. show(e5))
fake.settle()
local saved = tern.json.decode(fake.read("/d/jobs.json"))
local stored
for _, j in ipairs(saved.jobs) do
	if j.id == id then
		stored = j
	end
end
assert(stored and stored.quiet_ok == true and stored.changed_by.who == "palette" and stored.changed_by.keys[1] == "quiet_ok", "saved with who changed it")
print("PASS job_edit enabled, name, when, role, quiet_ok (changed_by recorded)")

-- 7. changes that need the manager: nothing saved, the manager's args come back
for _, c in ipairs({ { approval = "always_ask" }, { prompt = "new prompt" }, { cwd = "/home/u" }, { name = "other", approval = "write" } }) do
	local r = edit(c)
	assert(r and r.ok == false and r.code == "needs_form", "needs_form: " .. show(r))
	assert(r.args[1] == "edit" and r.args[2] == "/home/u/proj" and r.args[3] == id, "args: " .. show(r.args))
	local back = tern.json.decode(r.args[4])
	for k, v in pairs(c) do
		assert(back[k] == v, "changes carried: " .. k)
	end
end
assert(jobs.get(id).approval == "yolo" and jobs.get(id).name == "renamed-job" and jobs.prompt(id) == "edit me", "nothing changed")
print("PASS job_edit needs_form for approval, prompt, cwd: That change needs the manager.")

-- 8. checks as the form makes them
local _, form_errs = validate.job({ when = "whenever you like" }, { jobs = jobs.list(), self_id = id, now = os.time(), home = "/home/u" })
local bad_when = edit({ when = "whenever you like" })
assert(bad_when and bad_when.code == "invalid" and bad_when.field == "when" and bad_when.error == form_errs.when, "form's message: " .. show(bad_when))
print("PASS job_edit bad schedule: " .. bad_when.error)
local short = edit({ when = "every 2m" })
assert(short and short.code == "invalid", "interval")
print("PASS job_edit short interval: " .. short.error)
local dup = edit({ name = "EXISTING" })
assert(dup and dup.code == "invalid" and dup.field == "name", "unique name: " .. show(dup))
assert(jobs.get(id).name == "renamed-job" and jobs.get(id).schedule.input == "weekdays 9am", "nothing saved on a refusal")
print("PASS job_edit name taken: " .. dup.error)
local typed = edit({ enabled = "yes" })
assert(typed and typed.code == "invalid", "type")
print("PASS job_edit wrong type: " .. typed.error)
local none = send("job_edit", { job_id = "j_zzzzzzzz", changes = { name = "x" }, who = "palette" })
assert(none and none.code == "no_job", "unknown job: " .. show(none))
print("PASS job_edit unknown job: " .. none.error)

-- a job that needs fixing: pause or resume only
jobs.pause(id, "failures")
runner.changed()
local fix = edit({ name = "fixed-name" })
assert(fix and fix.code == "needs_form", "needs fixing: rename needs the manager")
local unfix = edit({ enabled = true })
assert(unfix and unfix.ok == true and jobs.get(id).enabled == true and jobs.state(id).paused_reason == nil, "resume a job that needs fixing")
print("PASS job_edit on a job that needs fixing: resume applies, rename needs the manager")

-- 9. unknown ops, file-only kinds, unreadable requests
local u = send("frobnicate")
assert(u and u.ok == false and u.code == "unknown_op", "unknown op: " .. show(u))
local sc = send("script_create", { reply = "aaaaaaaaaaaa", name = "x", prompt = "p", when = "daily 09:00", folder = "/home/u/proj" })
assert(sc and sc.code == "unknown_op", "script_create is file-only")
local junk = fake.message("hello")
assert(junk and junk.code == "bad_request", "not a table: " .. show(junk))
print("PASS unknown_op and bad_request")

-- 10. an op that raises still answers
local hs = runner.handlers()
local real_stop = hs.stop
hs.stop = function(_id)
	error("boom")
end
local boom = send("stop_run", { run_id = "r_abc_1" })
hs.stop = real_stop
assert(boom and boom.ok == false and boom.code == "error", "raised: " .. show(boom))
local logged = false
for _, w in ipairs(fake.warns) do
	if w:find("ops: stop_run failed", 1, true) then
		logged = true
	end
end
assert(logged, "the raise is logged")
print("PASS a raising op answers error: " .. boom.error)

-- 11. answers that come later: once each, through ev:reply
local answers = {}
local now_reply = send("carly_create", { name = "by-message", prompt = "p", when = "daily 10:00", folder = "~/proj" }, {
	on_reply = function(v)
		table.insert(answers, v)
	end,
})
assert(now_reply == nil, "waits for the folder check")
fake.advance(2000)
assert(#answers == 1 and answers[1].ok == true and answers[1].name == "by-message" and type(answers[1].rev) == "number", "carly_create: " .. show(answers))
assert(answers[1].approval == "Hands-off" and answers[1].folder == "~/proj" and jobs.get(answers[1].job_id).created_by == "carly", "same fields as its reply file")
local cc = send("check_conditions", { job_id = id })
assert(cc and cc.ok == true and cc.pass == true, "check_conditions answers: " .. show(cc))
print("PASS carly_create answers once, later; check_conditions answers")

local stop_none = send("stop_run", { run_id = "r_nothing_1" })
assert(stop_none and stop_none.code == "no_run", "no such run")
print("PASS stop_run " .. stop_none.code .. ": " .. stop_none.error)

-- job_edit: the same words on a finished one-shot mean a new time; on a pending one they keep it.
do
	local o = assert(jobs.create({ name = "once-edit", prompt = "x", when = "in 2h", cwd = "/home/u/proj" }, "x", "user", os.time()))
	local at = o.schedule.run_at
	fake.jump_wall(600)
	local k = send("job_edit", { job_id = o.id, changes = { when = "in 2h" }, who = "carly" })
	assert(k and k.ok == true and jobs.get(o.id).schedule.run_at == at, "pending: the stored time stays: " .. show(k))
	jobs.pause(o.id, nil)
	jobs.state(o.id).done = true
	fake.jump_wall(3 * 3600)
	local r = send("job_edit", { job_id = o.id, changes = { when = "in 2h" }, who = "carly" })
	local j = jobs.get(o.id)
	assert(r and r.ok == true and j.schedule.run_at > os.time() and j.enabled ~= false and jobs.state(o.id).done ~= true, "finished: runs again: " .. show(r))
	assert(table.find(j.changed_by.keys, "new_time") == nil, "new_time isn't recorded as a changed field")
end
print("PASS job_edit re-arms a finished one-shot given the same words")

-- job_edit (Carly's and the palette's): a job's runs session applies at once; "" goes back to the Settings one
do
	local sj = assert(jobs.create({ name = "session-edit", prompt = "x", when = "manual", cwd = "/home/u/proj" }, "x", "user", os.time()))
	local changes = assert(__mods.carly.edit_changes({ session = "Bridge runs" }))
	local r = send("job_edit", { job_id = sj.id, changes = changes, who = "carly" })
	assert(r and r.ok == true and jobs.get(sj.id).session == "Bridge runs" and jobs.get(sj.id).changed_by.keys[1] == "session", "set: " .. show(r))
	local bad = send("job_edit", { job_id = sj.id, changes = { session = "a/b" }, who = "carly" })
	assert(bad and bad.ok == false and bad.field == "session" and bad.error == "Session names use letters, numbers, spaces, . _ - (up to 40).", "refused: " .. show(bad))
	local typed = send("job_edit", { job_id = sj.id, changes = { session = 5 }, who = "carly" })
	assert(typed and typed.ok == false and typed.error == "session must be text.", "typed: " .. show(typed))
	local back = send("job_edit", { job_id = sj.id, changes = { session = "" }, who = "carly" })
	assert(back and back.ok == true and jobs.get(sj.id).session == nil, "cleared: " .. show(back))
end
print("PASS job_edit sets and clears a job's runs session")

assert(#fake.errors == 0, "no errors: " .. table.concat(fake.errors, "\n"))
print("PASS no errors")
