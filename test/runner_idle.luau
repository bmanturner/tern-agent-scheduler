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

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
