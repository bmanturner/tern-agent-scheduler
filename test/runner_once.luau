-- A one-shot job turns itself off as soon as its run is claimed; that run must still launch (regression:
-- it was cancelled as "Stopped by you" by the check for jobs paused while a run waits). A user pause of a
-- recurring job while its run waits still cancels it.
local jobs, runner, ledger = __mods.jobs, __mods.runner, __mods.ledger

fake.dirs["/home/u/proj"] = true
fake.write(fake.omp_bin, "binary")
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))
runner.load()
fake.advance(1000)

local once = assert(jobs.create({ name = "once", prompt = "x", when = "in 2m", cwd = "/home/u/proj" }, "do it", "user", os.time()))
runner.changed()
local run
assert(fake.run_until(function()
	for _, r in ipairs(runner.inflight()) do
		if r.job_id == once.id then
			run = r
		end
	end
	return run ~= nil and run.state == "running"
end, 240000, 1000), "the one-shot run reaches running")
assert(#fake.calls_of("new") == 1, "one launch")
assert(jobs.get(once.id).enabled == false and jobs.state(once.id).done == true, "the one-shot is done")
print("PASS one-shot run launches although the job turned itself off")
runner.stop(run.run_id)
fake.advance(10000)

-- a recurring job paused by the user while its claimed run waits on the cap is cancelled
assert(jobs.set_settings({ max_concurrent = 1 }))
local busy = assert(jobs.create({ name = "busy", prompt = "x", when = "manual", cwd = "/home/u/proj" }, "x", "user", os.time()))
local every = assert(jobs.create({ name = "every", prompt = "x", when = "every 5m", cwd = "/home/u/proj" }, "x", "user", os.time()))
runner.changed()
assert(runner.run_now(busy.id))
assert(fake.run_until(function()
	local r = runner.inflight()[1]
	return r ~= nil and r.state == "running"
end, 30000, 500), "busy run holds the cap")
local waiting
assert(fake.run_until(function()
	for _, r in ipairs(runner.inflight()) do
		if r.job_id == every.id and r.state == "scheduled" then
			waiting = r
		end
	end
	return waiting ~= nil
end, 400000, 1000), "the recurring run waits on the cap")
jobs.pause(every.id, "user")
runner.changed()
fake.advance(5000)
local rec = ledger.get(waiting.run_id)
assert(rec.state == "cancelled" and rec.reason_code == "user_stop", "user pause cancels the waiting run: " .. tostring(rec.state))
print("PASS user pause cancels a waiting recurring run")

-- Shared by the one-shot tests below.
runner.stop(runner.inflight()[1].run_id)
fake.advance(5000)
assert(jobs.set_settings({ max_concurrent = 3 }))
local function one_shot(name, when, extra)
	local input = { name = name, prompt = "x", when = when, cwd = "/home/u/proj" }
	for k, v in pairs(extra or {}) do
		input[k] = v
	end
	local j = assert(jobs.create(input, "do it", "user", os.time()))
	runner.changed()
	return j
end
local function runs(j)
	return ledger.recent(j.id, 10)
end

-- A claim whose save is refused (state.json over its write cap) leaves the one-shot due; it runs once saving works.
do
	local kept = one_shot("claim-refused", "in 2m")
	local pad = assert(jobs.create({ name = "pad", prompt = "x", when = "manual", cwd = "/home/u/proj" }, "x", "user", os.time()))
	fake.advance(5000)
	jobs.state(pad.id).pad = string.rep("x", 250000)
	for _ = 1, 240 do
		fake.advance(1000)
	end
	assert(#runs(kept) == 0 and jobs.state(kept.id).done ~= true and jobs.get(kept.id).enabled ~= false, "still due after a refused claim")
	jobs.state(pad.id).pad = nil
	assert(jobs.save_state(), "state.json fits again")
	fake.advance(60000)
	assert(#runs(kept) == 1 and runs(kept)[1].state == "running", "runs once saving works again: " .. tostring(runs(kept)[1] and runs(kept)[1].state))
	assert(jobs.state(kept.id).done == true, "then it is done")
	runner.stop(runs(kept)[1].run_id)
	fake.advance(5000)
end
print("PASS a one-shot survives a claim whose save is refused")

-- F19: Pause all doesn't use up a one-shot: on resume its own catch-up rule decides.
local always = one_shot("p-always", "in 10m", { catch_up = "always" })
local within = one_shot("p-within", "in 10m", { catch_up = "within" })
local late = one_shot("p-late", "in 10m", { catch_up = "within", catch_up_window_s = 900 })
local skip = one_shot("p-skip", "in 10m", { catch_up = "skip" })
local later = one_shot("p-later", "in 3h", { catch_up = "skip" })
jobs.set_paused_all(true)
runner.changed()
fake.advance(3600000)
for _, j in ipairs({ always, within, late, skip, later }) do
	assert(#runs(j) == 0 and jobs.state(j.id).done ~= true, j.name .. " stays due while paused")
end
jobs.set_paused_all(false)
runner.changed()
fake.advance(60000)
assert(runs(always)[1].state == "running" and runs(always)[1].trigger == "catchup", "always: runs late")
assert(runs(within)[1].state == "running", "within: 50 min late is under 3 h")
assert(runs(late)[1].state == "missed" and runs(late)[1].reason_code == "late", "within: over its 15 min limit")
assert(runs(skip)[1].state == "missed", "skip: missed")
assert(#runs(later) == 0 and jobs.state(later.id).done ~= true, "not due yet: untouched")
for _, j in ipairs({ always, within, late, skip }) do
	assert(jobs.state(j.id).done == true and #runs(j) == 1, j.name .. " handled once")
end
runner.stop(runs(always)[1].run_id)
runner.stop(runs(within)[1].run_id)
fake.advance(5000)
print("PASS one-shots wait out Pause all, then follow their catch-up rule")

-- F19: the same for a one-shot already claimed but not launched when Pause all comes.
assert(jobs.set_settings({ max_concurrent = 1 }))
local function claim_and_pause(name, catch_up)
	assert(runner.run_now(busy.id))
	fake.advance(10000)
	local j = one_shot(name, "in 2m", { catch_up = catch_up })
	fake.advance(200000)
	assert(runs(j)[1].state == "scheduled", "claimed, waiting on the cap")
	jobs.set_paused_all(true)
	runner.changed()
	fake.advance(1200000)
	assert(runs(j)[1].state == "scheduled", "held while paused: " .. runs(j)[1].state)
	return j
end
local function resume(free)
	if free then
		runner.stop(ledger.recent(busy.id, 1)[1].run_id)
		fake.advance(3000)
	end
	jobs.set_paused_all(false)
	runner.changed()
	fake.advance(20000)
end
local held = claim_and_pause("h-always", "always")
resume(false)
assert(runs(held)[1].state == "scheduled", "the wait for a free slot starts over on resume: " .. runs(held)[1].state)
runner.stop(ledger.recent(busy.id, 1)[1].run_id)
fake.advance(20000)
assert(runs(held)[1].state == "running", "launched after resume: " .. runs(held)[1].state)
runner.stop(runs(held)[1].run_id)
fake.advance(5000)
held = claim_and_pause("h-skip", "skip")
local news = #fake.calls_of("new")
resume(true)
assert(runs(held)[1].state == "missed" and #fake.calls_of("new") == news, "skip: missed, not launched: " .. runs(held)[1].state)
print("PASS a claimed one-shot is held by Pause all")

-- More overdue one-shots than free slots: none is given up while it waits for one.
runner.stop(runs(held)[1].run_id)
runner.stop((runner.inflight()[1] or {}).run_id or "")
fake.advance(5000)
assert(#runner.inflight() == 0, "nothing left running")
assert(jobs.set_settings({ max_concurrent = 2 }))
local queue = {}
for i = 1, 3 do
	queue[i] = one_shot("q-" .. i, "in 10m", { catch_up = "always" })
end
local short = one_shot("q-short", "in 10m", { catch_up = "within", catch_up_window_s = 4200 })
jobs.set_paused_all(true)
runner.changed()
fake.advance(3600000)
jobs.set_paused_all(false)
runner.changed()
for _ = 1, 3 do
	fake.advance(1200000)
	for _, r in ipairs(runner.inflight()) do
		if r.state == "running" then
			runner.stop(r.run_id)
		end
	end
end
fake.advance(5000)
for _, j in ipairs(queue) do
	assert(runs(j)[1].started ~= nil, j.name .. " ran: " .. runs(j)[1].state .. "/" .. tostring(runs(j)[1].reason_code))
end
assert(runs(short)[1].started ~= nil or runs(short)[1].state == "missed", "its own limit still applies: " .. runs(short)[1].state)
print("PASS overdue one-shots wait for a free slot")

-- "Skip missed runs": a one-shot that is due on time gets the same wait for a free slot as any run.
assert(jobs.set_settings({ max_concurrent = 1 }))
local function wait_for_slot(name, catch_up, ms)
	assert(runner.run_now(busy.id))
	fake.advance(10000)
	local j = one_shot(name, "in 2m", { catch_up = catch_up })
	assert(fake.run_until(function()
		return #runs(j) == 1
	end, 240000, 1000), "claimed")
	fake.advance(ms)
	return j
end
local function free_slot()
	runner.stop(ledger.recent(busy.id, 1)[1].run_id)
	fake.advance(20000)
end
local waits = wait_for_slot("w-skip", "skip", 300000)
free_slot()
assert(runs(waits)[1].state == "running", "5 min for a slot: runs: " .. runs(waits)[1].state)
runner.stop(runs(waits)[1].run_id)
fake.advance(5000)
waits = wait_for_slot("w-skip-long", "skip", 620000)
assert(runs(waits)[1].state == "missed", "no slot in 10 min: missed: " .. runs(waits)[1].state)
free_slot()
print("PASS a skip one-shot waits for a slot too")

-- A claimed one-shot that gets a new time while it waits runs at the new time only.
assert(jobs.set_settings({ max_concurrent = 1 }))
held = claim_and_pause("h-retimed", "always")
local first = runs(held)[1].run_id
assert(jobs.update(held.id, { when = "in 10m" }, nil, os.time()))
news = #fake.calls_of("new")
resume(true)
assert(#fake.calls_of("new") == news, "the old time doesn't launch")
assert(ledger.get(first).state == "cancelled" and ledger.get(first).reason_code == "replaced", "old claim: " .. ledger.get(first).state)
fake.advance(700000)
assert(#fake.calls_of("new") == news + 1 and runs(held)[1].state == "running", "one launch, at the new time: " .. #fake.calls_of("new") - news .. " " .. runs(held)[1].state .. "/" .. tostring(runs(held)[1].reason_code))
runner.stop(runs(held)[1].run_id)
fake.advance(5000)
print("PASS a new time replaces a claimed one-shot")

-- A one-shot that waited launches with the job as it is now.
assert(jobs.set_settings({ cap_wait_s = 600 }))
waits = wait_for_slot("w-edited", "always", 60000)
assert(jobs.update(waits.id, { approval = "always_ask" }, "the new prompt", os.time()))
free_slot()
local late_run = runs(waits)[1]
assert(late_run.state == "running" and fake.read("/d/" .. late_run.run_dir .. "/prompt.md"):find("the new prompt", 1, true), "the new prompt is used")
local launch = fake.join(fake.calls_of("new")[#fake.calls_of("new")])
assert(late_run.approval == "always_ask" and launch:find("--approval-mode always-ask", 1, true), "and the stricter approval: " .. launch)
runner.stop(late_run.run_id)
fake.advance(5000)

-- its hours are checked again after a long wait, not after a short one
local function hours_job(name, ms)
	assert(runner.run_now(busy.id))
	fake.advance(10000)
	local now = os.date("*t", os.time())
	local j = one_shot(name, "in 2m", { catch_up = "always" })
	jobs.get(j.id).conditions = { { id = "window", type = "window", days = { 0, 1, 2, 3, 4, 5, 6 }, from = 0, to = now.hour * 60 + now.min + 60, negate = false } }
	fake.advance(ms)
	assert(runs(j)[1].state == "scheduled", "waits for a slot: " .. runs(j)[1].state)
	free_slot()
	return runs(j)[1]
end
fake.set_wall(fake.chicago(2026, 10, 14, 10, 0, 0))
fake.advance(20000)
late_run = hours_job("w-hours-short", 300000)
assert(late_run.state == "running", "inside its hours: " .. late_run.state)
runner.stop(late_run.run_id)
fake.advance(5000)
assert(jobs.update(busy.id, { max_runtime_s = 28800 }, nil, os.time()))
late_run = hours_job("w-hours-long", 5400000)
assert(late_run.state == "skipped", "past its hours: " .. late_run.state)
print("PASS a one-shot that waited is checked again before it launches")

-- The same for a recurring run waiting for a free slot, and for a run queued behind its job's previous run.
local function run_of(j, trigger)
	for _, r in ipairs(runs(j)) do
		if r.trigger == trigger then
			return r
		end
	end
	return nil
end
assert(runner.run_now(busy.id))
fake.advance(10000)
local rec = assert(jobs.create({ name = "w-recurring", prompt = "x", when = "every 5m", cwd = "/home/u/proj" }, "x", "user", os.time()))
runner.changed()
assert(fake.run_until(function()
	return #runs(rec) == 1
end, 400000, 1000), "its slot is claimed and waits for a free slot")
assert(jobs.update(rec.id, { approval = "always_ask" }, nil, os.time()))
free_slot()
assert(runs(rec)[1].state == "running" and runs(rec)[1].approval == "always_ask", "recurring: the stricter approval: " .. tostring(runs(rec)[1].approval))
jobs.pause(rec.id, "user")
runner.stop(runs(rec)[1].run_id)
fake.advance(5000)
local q = assert(jobs.create({ name = "w-queue", prompt = "x", when = "every 5m", cwd = "/home/u/proj" }, "x", "user", os.time()))
jobs.get(q.id).overlap = "queue"
runner.changed()
assert(runner.run_now(q.id))
assert(fake.run_until(function()
	local s = run_of(q, "schedule")
	return s ~= nil and s.state == "scheduled"
end, 400000, 1000), "its slot waits behind its manual run")
assert(jobs.update(q.id, { approval = "always_ask" }, nil, os.time()))
runner.stop(run_of(q, "manual").run_id)
fake.advance(20000)
local queued = run_of(q, "schedule")
assert(queued.state == "running" and queued.approval == "always_ask", "queued: the stricter approval: " .. tostring(queued.approval))
jobs.pause(q.id, "user")
runner.stop(queued.run_id)
fake.advance(5000)
print("PASS a recurring or queued run that waited launches with the job as it is now")

-- A claim that reached the ledger but not state.json comes back after Tern stops between the writes: with jobs.json
-- lost too (the job comes back on) and with jobs.json written (the job comes back off). Last: it replaces every module.
local function restart()
	fake.events, fake.handlers = {}, {}
	for name in pairs(table.clone(__mods)) do
		if name ~= "fake" then
			rawset(__mods, name, nil)
		end
	end
	__mods.cron.clock = __mods.fake
	jobs, runner, ledger = __mods.jobs, __mods.runner, __mods.ledger
	runner.load()
end
local function half_claim(name, lost_files)
	assert(jobs.set_settings({ max_concurrent = 1 }))
	local hold = assert(jobs.create({ name = "hold-" .. name, prompt = "x", when = "manual", cwd = "/home/u/proj" }, "x", "user", os.time()))
	assert(runner.run_now(hold.id))
	fake.advance(10000)
	local lost = one_shot(name, "in 2m", { catch_up = "always" })
	fake.advance(60000)
	local write = tern.fs.write
	tern.fs.write = function(path, text)
		for _, f in ipairs(lost_files) do
			if path:find("^/d/" .. f) then
				error("disk full")
			end
		end
		return write(path, text)
	end
	fake.advance(150000)
	assert(runs(lost)[1].state == "scheduled" and fake.read("/d/ledger/" .. lost.id .. ".jsonl") ~= nil, "claimed, waiting for a slot")
	tern.fs.write = write
	restart()
	local launches = #fake.calls_of("new")
	assert(jobs.set_settings({ max_concurrent = 2 }))
	fake.advance(60000)
	local r = runs(lost)
	assert(#fake.calls_of("new") == launches + 1 and #r == 1 and r[1].state == "running", "launched once: " .. tostring(r[1] and r[1].state))
	assert(jobs.state(lost.id).done == true and jobs.get(lost.id).enabled == false, "then finished")
	runner.stop(r[1].run_id)
	runner.stop(runs(hold)[1].run_id)
	fake.advance(5000)
end
half_claim("half-ledger", { "state%.json", "jobs%.json" })
half_claim("half-ledger-jobs", { "state%.json" })
print("PASS a claim state.json never listed comes back after a restart")

-- A run a delete dropped stays dropped after the delete is undone and Tern restarts: the undo re-armed the job.
do
	assert(jobs.set_settings({ max_concurrent = 1 }))
	local hold = assert(jobs.create({ name = "hold-undo", prompt = "x", when = "manual", cwd = "/home/u/proj" }, "x", "user", os.time()))
	assert(runner.run_now(hold.id))
	fake.advance(10000)
	local undone = one_shot("undone", "in 2m", { catch_up = "always" })
	fake.advance(200000)
	assert(runs(undone)[1].state == "scheduled", "claimed, waiting for a slot")
	assert(jobs.delete(undone.id, os.time()))
	fake.advance(3000) -- drop_deleted takes it out of S
	assert(jobs.undo_delete(os.time()) ~= nil, "undone")
	fake.settle()
	restart()
	local launches = #fake.calls_of("new")
	assert(jobs.set_settings({ max_concurrent = 2 }))
	fake.advance(60000)
	assert(#fake.calls_of("new") == launches and jobs.state(undone.id).done ~= true, "the dropped run isn't taken back")
	runner.stop(runs(hold)[1].run_id)
	fake.advance(5000)
end
print("PASS a run a delete dropped stays dropped after an undo and a restart")
