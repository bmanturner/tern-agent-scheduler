-- What the scheduler costs while nothing happens: processes started and files written per tick.
local jobs, runner, ledger = __mods.jobs, __mods.runner, __mods.ledger

fake.dirs["/home/u/proj"] = true
fake.write(fake.omp_bin, "binary")
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0)) -- Monday
runner.load()
fake.advance(5000)
local function calls(key)
	return #fake.calls_of(key)
end

-- 1. Tern's state can't be read: asked again on each 15 s tick, not on every pump.
fake.override.inspect = function()
	return { status = 1, stdout = "", stderr = "tern: no Tern is running", timed_out = false }
end
runner.changed()
fake.advance(5000)
local n = calls("inspect")
fake.advance(600000)
assert(calls("inspect") - n >= 38 and calls("inspect") - n <= 41, "one try per tick, got " .. calls("inspect") - n)
fake.override.inspect = nil
fake.advance(20000)
n = calls("inspect")
fake.advance(60000)
assert(calls("inspect") == n, "read once it answers, then left alone")
print("PASS a failing tern inspect is retried on the tick")

-- 2. The live tail is only for an open manager.
local job = assert(jobs.create({ name = "headless", prompt = "x", when = "manual", cwd = "/home/u/proj" }, "x", "user", os.time()))
assert(runner.run_now(job.id))
fake.advance(20000)
local run = runner.inflight()[1]
assert(run ~= nil and run.state == "running", "running")
fake.write("/d/" .. run.run_dir .. "/session/s_1.jsonl", '{"type":"message","message":{"role":"assistant","content":[{"type":"toolCall","id":"t","name":"bash","arguments":{}}]}}\n')
n = calls("tail")
fake.advance(300000)
assert(calls("tail") - n <= 21, "no manager: only the finish check reads the tail, got " .. calls("tail") - n)
local token = runner.subscribe(function() end)
fake.advance(3000)
assert(runner.live(run.run_id).tools == 1, "a manager that opens gets it on the next pump")
runner.unsubscribe(token)
runner.stop(run.run_id)
fake.advance(5000)
print("PASS no live tail without a manager")

-- 3. Outside its hours or over its limit, a job starts no process.
local window = assert(jobs.create({ name = "weekends", prompt = "x", when = "every 5m", cwd = "/home/u/proj", only_when = { window = { days = { 0, 6 }, from = 540, to = 1080 } } }, "x", "user", os.time()))
runner.changed()
local tests, configs = calls("test"), calls("config")
fake.advance(3600000)
local row = ledger.recent(window.id, 5)[1]
assert(row.state == "skipped" and row.reason_code == "cond_window" and row.count >= 11, "skipped and folded: " .. tostring(row.reason_code) .. " x" .. tostring(row.count))
assert(calls("test") == tests and calls("config") == configs, "no preflight: " .. calls("test") - tests .. " folder checks, " .. calls("config") - configs .. " role reads")
fake.set_wall(fake.chicago(2026, 10, 17, 10, 0, 0)) -- Saturday
fake.advance(360000)
local started
for _, r in ipairs(ledger.recent(window.id, 5)) do
	started = started or (if r.state == "running" then r else nil)
end
assert(started ~= nil, "inside its hours it runs")
jobs.pause(window.id, "user")
runner.stop(started.run_id)
fake.advance(5000)
print("PASS hours and limits are checked before anything is started")

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
