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

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
