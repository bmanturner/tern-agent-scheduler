-- Hours and limits are checked before the preflight: outside its hours a job starts no process, and a broken folder
-- isn't reported while it is skipped.
local jobs, runner, ledger = __mods.jobs, __mods.runner, __mods.ledger

fake.dirs["/home/u/proj"] = true
fake.write(fake.omp_bin, "binary")
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0)) -- Monday
runner.load()
fake.advance(5000)
local function calls(key)
	return #fake.calls_of(key)
end

local window = assert(jobs.create({ name = "weekends", prompt = "x", when = "every 5m", cwd = "/home/u/proj", only_when = { window = { days = { 0, 6 }, from = 540, to = 1080 } } }, "x", "user", os.time()))
runner.changed()
local tests, configs = calls("test"), calls("config")
fake.advance(3600000)
local row = ledger.recent(window.id, 5)[1]
assert(row.state == "skipped" and row.reason_code == "cond_window" and row.count >= 11, "skipped and folded: " .. tostring(row.reason_code) .. " x" .. tostring(row.count))
assert(calls("test") == tests and calls("config") == configs, "no preflight: " .. calls("test") - tests .. " folder checks, " .. calls("config") - configs .. " role reads")
print("PASS outside its hours a job starts no process")

fake.dirs["/home/u/proj"] = nil
fake.advance(600000)
row = ledger.recent(window.id, 5)[1]
assert(row.state == "skipped" and row.reason_code == "cond_window", "skipped, not blocked: " .. tostring(row.state) .. "/" .. tostring(row.reason_code))
fake.dirs["/home/u/proj"] = true
print("PASS a broken folder isn't reported while the job is outside its hours")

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
print("PASS inside its hours it runs")

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
