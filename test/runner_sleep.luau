-- Time asleep doesn't count toward a run's limits: a 2 h sleep mid-run (the wall clock jumps, the monotonic clock
-- doesn't) neither times the run out nor counts toward auto-pause, and no_response waits for 180 s awake. A stall
-- in which both clocks move on is no sleep: the run still times out.
local jobs, runner, ledger = __mods.jobs, __mods.runner, __mods.ledger

fake.dirs["/home/u/proj"] = true
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))
runner.load()
fake.advance(1000)

local seq = 0
local function send(block, state, last_message)
	seq += 1
	fake.intent(string.format("%013d-testwin01-%04d", 1760000000000 + seq, seq), {
		format = 1, kind = "obs", block = block, state = state, last_message = last_message, seen_at = os.time(),
	})
end
-- keep sending the same raw sample every 3 s (window observer cadence) for `secs`
local function hold(block, state, last_message, secs)
	local spent = 0
	while spent < secs do
		send(block, state, last_message)
		fake.advance(3000)
		spent += 3
	end
end
local function start_run(job)
	local ok, why = runner.run_now(job.id)
	assert(ok, "run_now: " .. tostring(why))
	local run
	assert(fake.run_until(function()
		run = runner.inflight()[1]
		return run ~= nil and run.state == "running"
	end, 30000, 500), "run reached running")
	return run
end
local function last_gap()
	local gap = nil
	for line in (fake.read("/d/events.jsonl") or ""):gmatch("[^\n]+") do
		local ev = tern.json.decode(line)
		if ev.ev == "gap" then
			gap = ev
		end
	end
	return gap
end

-- 1. a 2 h sleep mid-run: the run goes on, then finishes; nothing counts toward auto-pause
local job = jobs.create({ name = "sleepy", prompt = "x", when = "manual", cwd = "/home/u/proj", max_runtime_s = 300 }, "do it", "user", os.time())
local run = start_run(job)
hold(run.block, "working", "", 60)
fake.jump_wall(7200)
hold(run.block, "working", "", 120)
assert(run.state == "running", "still running after waking: " .. tostring(run.state) .. "/" .. tostring(run.reason_code))
assert(run.slept_s == 7200, "the sleep is noted on the run: " .. tostring(run.slept_s))
local gap = last_gap()
assert(gap ~= nil and gap.to - gap.from == 7202 and gap.mono_s == 2, "the gap keeps its monotonic seconds: " .. tern.json.encode(gap or {}))
fake.omp_session("/d/runs/" .. job.id .. "/" .. run.run_id .. "/session/2026-10-12T10-00-05-000Z_sess0001.jsonl", {
	{ type = "session", id = "sess0001" },
	fake.omp_user("go"),
	fake.omp_reply("Done.\nRESULT: ok", 0.01),
})
hold(run.block, "idle", "RESULT: ok", 9)
local rec = ledger.get(run.run_id)
assert(rec.state == "finished" and rec.reason_code == "ok", "finished after the sleep: " .. tostring(rec.state) .. "/" .. tostring(rec.reason_code))
assert(rec.slept_s == 7200, "the sleep is kept in the run's record")
assert(jobs.state(job.id).failure_streak == 0 and jobs.get(job.id).enabled ~= false, "no failure counted")
print("PASS a 2 h sleep mid-run neither times the run out nor counts toward auto-pause")

-- 2. no_response counts time awake: an undelivered prompt fails 180 s awake after the start, not on waking
local quiet = jobs.create({ name = "sleepy-quiet", prompt = "x", when = "manual", cwd = "/home/u/proj" }, "do it", "user", os.time())
local run2 = start_run(quiet)
hold(run2.block, "idle", "", 60)
fake.jump_wall(7200)
hold(run2.block, "idle", "", 60)
assert(run2.state == "running", "no_response waits for time awake: " .. tostring(run2.state) .. "/" .. tostring(run2.reason_code))
hold(run2.block, "idle", "", 75)
local rec2 = ledger.get(run2.run_id)
assert(rec2.state == "failed" and rec2.reason_code == "no_response", "no_response once 180 s awake: " .. tostring(rec2.state) .. "/" .. tostring(rec2.reason_code))
print("PASS no_response counts only time awake")

-- 3. a stall: the host's timers come 10 minutes late while both clocks move on. That's no sleep, so the run times out.
local stalled = jobs.create({ name = "stalled", prompt = "x", when = "manual", cwd = "/home/u/proj", max_runtime_s = 300 }, "do it", "user", os.time())
local run3 = start_run(stalled)
hold(run3.block, "working", "", 3)
for _, e in ipairs(fake.events) do
	e.at += 600000
end
fake.advance(602000)
local rec3 = ledger.get(run3.run_id)
assert(rec3.state == "timed_out" and rec3.reason_code == "max_runtime", "timed out: " .. tostring(rec3.state) .. "/" .. tostring(rec3.reason_code))
assert(rec3.slept_s == nil, "nothing counted as sleep")
assert(jobs.state(stalled.id).failure_streak == 1, "the timeout counts as a failure")
local stall = last_gap()
assert(stall ~= nil and stall.to - stall.from == stall.mono_s and stall.mono_s >= 600, "wall and monotonic spans match: " .. tern.json.encode(stall or {}))
print("PASS a stall where both clocks move on still times the run out")

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
