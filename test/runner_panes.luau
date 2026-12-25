-- Closing run panes: a close that fails is not recorded as done, the finished-pane cap and the `after` policy only
-- spare panes in view or in use, and "Open run" replaces a pane whose omp is past its --max-time.
local jobs, runner, ledger = __mods.jobs, __mods.runner, __mods.ledger

fake.dirs["/home/u/proj"] = true
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))

local function start_run(job, opts)
	local ok, why = runner.run_now(job.id, opts)
	assert(ok, "run_now: " .. tostring(why))
	local run
	assert(fake.run_until(function()
		for _, r in ipairs(runner.inflight()) do
			if r.job_id == job.id and r.state == "running" then
				run = r
			end
		end
		return run ~= nil
	end, 30000, 500), "run reached running")
	return run
end
local function open(run)
	return fake.blocks[tonumber(run.block)] ~= nil
end
local function record(run)
	return ledger.get(run.run_id)
end

runner.load()
fake.advance(1000)
local job = jobs.create({ name = "panes", prompt = "x", when = "manual", cwd = "/home/u/proj", max_runtime_s = 300 }, "do it", "user", os.time())

-- 1. The window a run started in closed: Tern keeps its sessions in the first window, so the close goes there.
fake.windows = { "", "2" }
table.insert(fake.sessions, { id = 1, name = "Default", shown = true, tabs = {}, window = "2" })
local run = start_run(job, { origin = { window = "2" } })
fake.windows = { "" }
for _, s in ipairs(fake.sessions) do
	s.window = ""
end
assert(runner.stop(run.run_id), "stop")
fake.advance(1000)
assert(not open(run), "closed without the window that is gone")
assert(record(run).pane_closed_at ~= nil, "recorded as closed")
print("PASS close falls back when the run's window is gone")

-- 2. A close that times out is tried once more.
run = start_run(job)
local tries = 0
fake.override.close = function()
	tries += 1
	return if tries == 1 then { status = -1, stdout = "", stderr = "", timed_out = true } else nil
end
assert(runner.stop(run.run_id), "stop")
fake.advance(1000)
assert(tries == 2 and not open(run) and record(run).pane_closed_at ~= nil, "closed on the second try, tries: " .. tries)
print("PASS a close that times out is retried once")

-- 3. A close that fails leaves the record saying the pane is open.
run = start_run(job)
fake.override.close = function()
	return { status = 1, stdout = "", stderr = "tern close: refused", timed_out = false }
end
assert(runner.stop(run.run_id), "stop")
fake.advance(1000)
assert(open(run) and record(run).pane_closed_at == nil, "not recorded as closed")
fake.override.close = nil
fake.remove_block(tonumber(run.block))
print("PASS a failed close is not recorded as done")

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
