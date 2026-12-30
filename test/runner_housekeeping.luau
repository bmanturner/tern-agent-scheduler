-- Engine housekeeping: checks a previous VM left running end at load, a quiet tick writes no snapshot (only the
-- heartbeat in kv "hot"), a real change writes once, the host widget recomputes only on a change or its clock, a
-- running check is listed in tmp/checks.json until it ends, and a due slot is claimed on the next pump instead of the
-- next slow tick. window.luau isn't loaded by this harness; the real-Tern scenarios cover its one-call load.
local jobs, runner, ledger, cond_eval, status = __mods.jobs, __mods.runner, __mods.ledger, __mods.cond_eval, __mods.status

tern.chrome = {
	status = function() end,
	widget = function() end,
	refresh = function() end,
}
local snap_writes = 0
local real_write = tern.fs.write
tern.fs.write = function(path, text)
	if path == "/d/snapshot.json" then
		snap_writes += 1
	end
	return real_write(path, text)
end
local computes = 0
local real_compute = status.compute
status.compute = function(...)
	computes += 1
	return real_compute(...)
end

fake.dirs["/home/u/proj"] = true
fake.write(fake.omp_bin, "binary")
fake.set_wall(fake.chicago(2026, 10, 12, 8, 50, 0)) -- Monday

-- 1. A previous VM (Tern upgraded in place, so no `unload`) left two checks in tmp/checks.json. One still runs its
-- check; the other pid now belongs to another program and is left alone.
fake.write("/d/tmp/checks.json", tern.json.encode({
	{ pid = 4242, cmd = "/d/tmp/check-left.json" },
	{ pid = 4343, cmd = "@/d/tmp/ask-gone.md" },
}))
fake.override.ps = function(argv)
	local pid = argv[#argv]
	if pid == "4242" then
		return { status = 0, stdout = "/bin/sh /home/u/proj/scripts/has-work.sh /d/tmp/check-left.json\n", stderr = "", timed_out = false }
	end
	return { status = 0, stdout = "/usr/bin/vim notes.txt\n", stderr = "", timed_out = false }
end
runner.load()
fake.advance(1000)
local kills = {}
for _, argv in ipairs(fake.calls_of("kill")) do
	table.insert(kills, fake.join(argv))
end
print("leftover checks ended: " .. table.concat(kills, ", "))
assert(#kills == 1 and kills[1] == "/bin/kill -TERM 4242", "only the check still running is ended")
assert(fake.read("/d/tmp/checks.json") == nil, "the list is forgotten")
assert(cond_eval.orphan(4242) and cond_eval.orphan(4343) and not cond_eval.orphan(5000), "their exits are ignored")
print("PASS leftover checks end at load and their exits are ignored")

-- 2. Nothing changes: the ticks write no snapshot and keep rev, but the heartbeat moves.
local daily = jobs.create({ name = "daily", prompt = "x", when = "daily 09:00", cwd = "/home/u/proj" }, "x", "user", os.time())
assert(daily, "job created")
runner.changed()
fake.advance(70000) -- past the welcome hold, which changes what is published once
local writes0, rev0, hb0 = snap_writes, fake.kv.hot.rev, fake.kv.hot.hb
assert(writes0 >= 1, "the snapshot was written")
fake.advance(32000)
assert(snap_writes == writes0, "a quiet tick rewrote snapshot.json " .. (snap_writes - writes0) .. " times")
assert(fake.kv.hot.rev == rev0, "a quiet tick bumped rev")
assert(fake.kv.hot.hb >= hb0 + 15, "the heartbeat moves, got " .. tostring(fake.kv.hot.hb - hb0) .. " s")
print("PASS a quiet tick writes no snapshot, only the heartbeat")

-- 3. The host widget isn't recomputed on every pump while nothing changes, only for its clock.
computes = 0
fake.advance(20000)
assert(computes >= 1 and computes <= 4, "10 quiet pumps recomputed the widget " .. computes .. " times")
print("PASS the widget isn't recomputed without a change")

-- 4. A real change writes once, bumps rev once, and the widget follows on the next pump.
local manual = jobs.create({ name = "by hand", prompt = "x", when = "manual", cwd = "/home/u/proj" }, "x", "user", os.time())
assert(manual, "second job created")
runner.changed()
computes = 0
fake.advance(2000)
assert(snap_writes == writes0 + 1, "a change writes once, got " .. (snap_writes - writes0))
assert(fake.kv.hot.rev == rev0 + 1, "a change bumps rev once")
assert(computes >= 1, "the widget recomputes after a change")
local snap = tern.json.decode(fake.read("/d/snapshot.json"))
assert(snap.format == 1 and snap.rev == rev0 + 1 and #snap.jobs == 2, "snapshot.json has the change")
fake.advance(4000)
assert(snap_writes == writes0 + 1, "no write after the change")
print("PASS a real change writes once")

-- 5. A running check is listed with its pid and input file until it ends.
local SCRIPT = "#!/bin/sh\necho REASON: nothing to do\nexit 1\n"
fake.override.sh = function(argv)
	if argv[2] == "-c" and argv[4] == "sh" then
		return { status = 0, stdout = SCRIPT, stderr = "", timed_out = false }
	end
	return nil
end
fake.override["has-work.sh"] = function()
	return { status = 0, stdout = "", stderr = "", timed_out = true } -- hangs until killed
end
local acks = { ["./scripts/has-work.sh"] = cond_eval.ack(SCRIPT) }
local kj = jobs.create({ name = "scripted", prompt = "x", when = "manual", cwd = "/home/u/proj", only_when = { check = { path = "./scripts/has-work.sh" } }, check_acks = acks }, "x", "user", os.time())
assert(kj, "check job created")
runner.changed()
local verdict = nil
runner.check_conditions(kj.id, function(v)
	verdict = v
end)
assert(fake.run_until(function()
	return fake.read("/d/tmp/checks.json") ~= nil
end, 5000, 100), "the running check is listed")
local child = fake.children[#fake.children]
local listed = tern.json.decode(fake.read("/d/tmp/checks.json"))
assert(#listed == 1 and listed[1].pid == child.pid, "listed by pid")
assert(string.find(listed[1].cmd, "^/d/tmp/check%-") ~= nil, "with its input file, got " .. tostring(listed[1].cmd))
assert(fake.run_until(function()
	return verdict ~= nil
end, 40000, 1000), "the check timed out")
assert(child.killed == "kill" and fake.read("/d/tmp/checks.json") == nil, "an ended check leaves the list")
print("PASS a running check is listed until it ends")

-- 6. A due slot is claimed on the first pump after its minute; the slow tick would come up to 15 s later.
assert(fake.run_until(function()
	return ledger.recent(daily.id, 5)[1] ~= nil
end, 600000, 500), "the 09:00 run was claimed")
local run = ledger.recent(daily.id, 5)[1]
assert(run.slot == fake.chicago(2026, 10, 12, 9, 0, 0), "the 09:00 slot")
assert(run.lateness_s <= 2, "claimed within a pump of its minute, got " .. tostring(run.lateness_s) .. " s late")
print("PASS a due run starts on the next pump")

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
