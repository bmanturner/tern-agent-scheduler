-- A job's own runs session (`session`, 0.21.0): the name rule, stored as absent when empty and never in `requires`;
-- the launch opens in it even when Settings places runs in background tabs; a job without it launches as before.
local jobs, runner, launcher, ledger, validate = __mods.jobs, __mods.runner, __mods.launcher, __mods.ledger, __mods.validate

fake.dirs["/home/u/proj"] = true
fake.write(fake.omp_bin, "binary")
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))
runner.load()
fake.advance(1000)
local now = os.time()

-- 1. the name rule is Settings' runs session rule; empty is the Settings session, stored as absent
local ctx = { jobs = {}, now = now, home = "/home/u" }
local function err(v)
	local _, e = validate.job({ session = v }, ctx)
	return e.session
end
assert(err("Bridge/runs") == "Session names use letters, numbers, spaces, . _ - (up to 40).", "a slash")
assert(err(string.rep("x", 41)) == "Session names use letters, numbers, spaces, . _ - (up to 40).", "too long")
assert(err(5) == "Session names use letters, numbers, spaces, . _ - (up to 40).", "not text")
assert(err(" Bridge runs ") == nil and err("") == nil and err(false) == nil, "valid, empty and false")
local own = assert(jobs.create({ name = "own-session", prompt = "x", when = "manual", cwd = "/home/u/proj", session = " Bridge runs " }, "x", "user", now))
assert(own.session == "Bridge runs" and own.requires == nil, "stored trimmed, not in requires")
local plain = assert(jobs.create({ name = "plain", prompt = "x", when = "manual", cwd = "/home/u/proj", session = "" }, "x", "user", now))
assert(plain.session == nil, "empty stored as absent")
local cleared = assert(jobs.create({ name = "cleared", prompt = "x", when = "manual", cwd = "/home/u/proj", session = "Other" }, "x", "user", now))
cleared = assert(jobs.update(cleared.id, { session = "" }, nil, now))
assert(cleared.session == nil, "cleared")
assert(validate.stored({ id = "j_aaaaaaaa", name = "x", schedule = { kind = "manual" }, role = "default", cwd = "/x", session = "a/b" }) == "Invalid runs session.", "stored check")
local known = validate.KNOWN_FEATURES
validate.KNOWN_FEATURES = { max_cost = true, untrusted_project = true, on = true, profile = true, extensions = true } -- 0.20.0's list
assert(validate.stored(jobs.get(own.id)) == nil, "0.20.0 reads a job with a session as a job it can run")
validate.KNOWN_FEATURES = known
print("PASS session: the Settings name rule, empty stored as absent, not in requires")

-- 2. the launch: the request run_launch hands the launcher, and the `tern new` it runs
local reqs = {}
local enqueue = launcher.enqueue
launcher.enqueue = function(req, cb)
	table.insert(reqs, req)
	return enqueue(req, cb)
end
local function run_to_running(job)
	assert(runner.run_now(job.id), "run_now")
	local id
	assert(fake.run_until(function()
		for _, r in ipairs(runner.inflight()) do
			if r.job_id == job.id then
				id = r.run_id
			end
		end
		local rec = id and ledger.get(id)
		return rec ~= nil and rec.state == "running"
	end, 30000, 500), "running")
	return ledger.get(id)
end
local function stop(run)
	runner.stop(run.run_id)
	fake.advance(5000)
end
local news = #fake.calls_of("new")
local r0 = run_to_running(plain)
local q0 = reqs[#reqs]
assert(q0.session_name == "Scheduled runs" and q0.where == "session", "no session: Settings' name and placement")
assert(r0.session_name == nil, "its run carries none")
local a0 = fake.calls_of("new")[news + 1]
assert(fake.join(a0):find(" new session Scheduled runs --json", 1, true) ~= nil, "opens the Settings session: " .. fake.join(a0))
stop(r0)

news = #fake.calls_of("new")
local r1 = run_to_running(own)
local q1 = reqs[#reqs]
assert(q1.session_name == "Bridge runs" and q1.where == "session", "its own session")
assert(r1.session_name == "Bridge runs", "its run carries it, so a relaunch lands there too")
local a1 = fake.calls_of("new")[news + 1]
assert(fake.join(a1):find(" new session Bridge runs --json", 1, true) ~= nil, "opens its session: " .. fake.join(a1))
stop(r1)

-- Settings places runs in background tabs: a job with a session still opens in it; one without follows Settings
assert(jobs.set_settings({ defaults = { placement = { where = "tab" } } }))
local r2 = run_to_running(own)
assert(reqs[#reqs].session_name == "Bridge runs" and reqs[#reqs].where == "session", "the job's session wins over background tabs")
stop(r2)
local r3 = run_to_running(plain)
assert(reqs[#reqs].session_name == "Scheduled runs" and reqs[#reqs].where == "tab", "without one: Settings' placement, as before")
stop(r3)
assert(jobs.set_settings({ defaults = { placement = { where = "session" } } }))
launcher.enqueue = enqueue
print("PASS a job's runs open in its own session, also when Settings uses background tabs; others as before")

-- 3. script_create: `session` and `notify` are set by the request and echoed; job files take both
local seq = 0
local function script(reply, fields)
	seq += 1
	local p = { format = 1, kind = "script_create", reply = reply }
	for k, v in pairs(fields) do
		p[k] = v
	end
	fake.intent(string.format("%013d-testwin01-%04d", 1760000000000 + seq, seq), p)
	fake.advance(2500)
	return fake.reply(reply)
end
local made = script("ssssssssss01", { source = "bridge", name = "bridged", prompt = "p", when = "manual", folder = "/home/u/proj", session = "Bridge runs", notify = "off" })
assert(made and made.ok == true and made.session == "Bridge runs" and made.notify == "off", "echoed: " .. tern.json.encode(made))
local mj = jobs.get(made.job_id)
assert(mj.session == "Bridge runs" and mj.notify == "off" and mj.requires == nil, "stored, not in requires")
local usual = script("ssssssssss02", { name = "usual", prompt = "p", when = "manual", folder = "/home/u/proj" })
assert(usual and usual.ok == true and usual.session == nil and usual.notify == "issues", "defaults echoed: " .. tern.json.encode(usual))
local count = #jobs.list()
for _, c in ipairs({
	{ "ssssssssss03", { session = "a/b" }, "Session names use letters, numbers, spaces, . _ - (up to 40)." },
	{ "ssssssssss04", { session = 5 }, "session must be text." },
	{ "ssssssssss05", { notify = "sometimes" }, "notify must be issues or off." },
	{ "ssssssssss06", { notify = false }, "notify must be text." },
}) do
	local req = { name = "refused-" .. c[1], prompt = "p", when = "manual", folder = "/home/u/proj" }
	for k, v in pairs(c[2]) do
		req[k] = v
	end
	local r = script(c[1], req)
	assert(r and r.ok == false and r.error == c[3], "refused " .. c[1] .. ": " .. tern.json.encode(r))
end
assert(#jobs.list() == count, "nothing made from a refused request")
fake.write("/home/u/proj/bridge.agent-job.json", tern.json.encode({ name = "from-file", prompt = "p", when = "manual", session = "Bridge runs", notify = "off" }))
local ff = assert(__mods.jobfile.read("/home/u/proj/bridge.agent-job.json"))
assert(ff.session == "Bridge runs" and ff.notify == "off", "a job file takes both")
print("PASS script_create sets and echoes session and notify; job files take them")

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
