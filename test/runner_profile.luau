-- A job's omp profile (`profile`): validation and `requires`, the launch, resume and reopen argv (env OMP_PROFILE and
-- --profile; unchanged without a profile), APPEND_SYSTEM.md from the profile's agent dir, roles cached per profile,
-- a role or profile that's missing, and the AI check run under the profile.
local jobs, runner, launcher, ledger, validate, roles, ops =
	__mods.jobs, __mods.runner, __mods.launcher, __mods.ledger, __mods.validate, __mods.roles, __mods.ops

fake.dirs["/home/u/proj"] = true
fake.dirs["/home/u/.omp/profiles"] = true
fake.dirs["/home/u/.omp/profiles/work"] = true
fake.dirs["/home/u/.omp/profiles/work/agent"] = true
fake.dirs["/home/u/.omp/profiles/badge"] = true -- no agent dir: not a profile
fake.write(fake.omp_bin, "binary")
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))
fake.set_omp_version("19.9.0")
fake.profile_roles.work = '{"key":"modelRoles","value":{"default":"x/work","review":"x/review"},"type":"record"}'
runner.load()
ops.listen(runner.handlers)
fake.advance(1000)
local now = os.time()

local function has(list, ...)
	local want = { ... }
	for i = 1, #list - #want + 1 do
		local all = true
		for j, w in ipairs(want) do
			if list[i + j - 1] ~= w then
				all = false
				break
			end
		end
		if all then
			return true
		end
	end
	return false
end

-- 1. validation: a name omp accepts and a profile that exists; default stored as absent; `requires` lists it
local p = __mods.profiles
assert(table.concat(p.list(), ",") == "default,work", "profiles: " .. table.concat(p.list(), ","))
local _, e1 = validate.job({ profile = "nope" }, { jobs = {}, now = now, home = "/home/u", profile_exists = p.exists })
assert(e1.profile == "There's no omp profile named nope.", "unknown: " .. tostring(e1.profile))
for _, bad in ipairs({ "Work", "-x", ".", "..", "a.", "a b", string.rep("a", 65) }) do
	local _, e = validate.job({ profile = bad }, { jobs = {}, now = now, home = "/home/u", profile_exists = p.exists })
	assert(e.profile == "Profile names use lowercase letters, numbers, ., - and _.", "bad name " .. bad)
end
local j = assert(jobs.create({ name = "in-work", prompt = "x", when = "manual", cwd = "/home/u/proj", profile = "work" }, "x", "user", now))
assert(j.profile == "work" and table.find(j.requires, "profile") ~= nil, "stored with requires")
local none = assert(jobs.create({ name = "plain", prompt = "x", when = "manual", cwd = "/home/u/proj", profile = "default" }, "x", "user", now))
assert(none.profile == nil and none.requires == nil, "default stored as absent")
local _, uerr = jobs.update(none.id, { profile = "nope" }, nil, now)
assert(uerr ~= nil and uerr.profile == "There's no omp profile named nope.", "update refuses an unknown profile")
assert(validate.stored({ id = "j_aaaaaaaa", name = "x", schedule = { kind = "manual" }, role = "default", cwd = "/x", profile = "Bad" }) == "Invalid omp profile.", "stored check")
local known = validate.KNOWN_FEATURES
validate.KNOWN_FEATURES = { max_cost = true, untrusted_project = true, on = true } -- 0.18.3's list
assert(validate.stored(jobs.get(j.id)) == validate.NEWER_JOB, "0.18.3 shows a profile job as needing fixing")
validate.KNOWN_FEATURES = known
print("PASS profile: name rule, exists, default stored as absent, requires lists it")

-- 2. argv: env OMP_PROFILE + --profile for a named profile; byte-identical without one
local b = { tern = "/bin/tern", omp = "/bin/omp", tern_version = "", omp_version = "omp/19.9.0" }
local function req(profile)
	return {
		run = { run_id = "r_1", job_id = "j_aaaaaaaa", run_dir = "runs/j_aaaaaaaa/r_1", profile = profile },
		job = { id = "j_aaaaaaaa", name = "p", cwd = "/home/u/proj", approval = "yolo", role = "default" },
		prompt = "x", bins = b, session_name = "Scheduled runs", where = "session", focus = "keep", trigger = "manual",
	}
end
local plain = launcher.argv(req(nil))
assert(fake.join(plain) == "/bin/tern new session Scheduled runs --json --cwd /home/u/proj --keep-open -- /bin/omp --model @default --approval-mode yolo --max-time 88200 --session-dir /d/runs/j_aaaaaaaa/r_1/session --append-system-prompt /d/runs/j_aaaaaaaa/r_1/preamble.md --config /d/runs/j_aaaaaaaa/r_1/omp.yml @/d/runs/j_aaaaaaaa/r_1/prompt.md " .. __mods.const.FIXED_POSITIONAL, "default: as before: " .. fake.join(plain))
local named = launcher.argv(req("work"))
assert(has(named, "--keep-open", "--", "/usr/bin/env", "OMP_PROFILE=work", "/bin/omp", "--profile", "work", "--model", "@default"), "named: " .. fake.join(named))
local run = { run_id = "r_1", job_id = "j_aaaaaaaa", run_dir = "runs/j_aaaaaaaa/r_1", cwd = "/home/u/proj", approval = "write" }
assert(fake.join(launcher.resume_args(run, b)) == "/bin/omp --session-dir /d/runs/j_aaaaaaaa/r_1/session --approval-mode write --config /d/runs/j_aaaaaaaa/r_1/omp.yml", "resume default: as before")
run.profile = "work"
assert(has(launcher.resume_args(run, b), "/usr/bin/env", "OMP_PROFILE=work", "/bin/omp", "--profile", "work", "--session-dir"), "resume named")
print("PASS argv: env OMP_PROFILE=<p> omp --profile <p> for a named profile; unchanged without one")

-- 3. a real run: the pane's command, the run record, Tern's reopen
local function run_to_end(job)
	assert(runner.run_now(job.id), "run_now")
	local id
	assert(fake.run_until(function()
		for _, r in ipairs(runner.inflight()) do
			if r.job_id == job.id then
				id = r.run_id
			end
		end
		local rec = id and ledger.get(id)
		return rec ~= nil and (rec.state == "blocked" or rec.state == "running")
	end, 30000, 500), "run settled")
	return ledger.get(id)
end
j = assert(jobs.update(j.id, { role = "review" }, nil, now))
local news = #fake.calls_of("new")
local r1 = run_to_end(j)
assert(r1.state == "running" and r1.profile == "work", "ran under the profile: " .. tostring(r1.state) .. " " .. tostring(r1.reason))
local launch = fake.calls_of("new")[news + 1]
assert(has(launch, "/usr/bin/env", "OMP_PROFILE=work", fake.omp_bin, "--profile", "work", "--model", "@review"), "pane command: " .. fake.join(launch))
local ev = { pane = 1, cwd = "/home/u/proj", shell = "/bin/zsh", agent = "omp", how = "restore", command = "omp",
	session = "/d/runs/" .. r1.job_id .. "/" .. r1.run_id .. "/session/s.jsonl" }
local cmd = __mods.reopen.command(ev)
local head = "/usr/bin/env OMP_PROFILE=work " .. fake.omp_bin .. " --profile work "
assert(cmd ~= nil and cmd:sub(1, #head) == head, "reopen: " .. tostring(cmd))
runner.stop(r1.run_id)
fake.advance(5000)
print("PASS a run, its record and Tern's reopen carry the profile")

-- 4. APPEND_SYSTEM.md: the profile's own agent dir, never the default one
fake.write("/home/u/.omp/agent/APPEND_SYSTEM.md", "default's")
assert(launcher.append_system_file(req(nil)) == "/home/u/.omp/agent/APPEND_SYSTEM.md", "default")
assert(launcher.append_system_file(req("work")) == nil, "not the default profile's")
fake.write("/home/u/.omp/profiles/work/agent/APPEND_SYSTEM.md", "work's")
assert(launcher.append_system_file(req("work")) == "/home/u/.omp/profiles/work/agent/APPEND_SYSTEM.md", "the profile's")
print("PASS APPEND_SYSTEM.md: the profile's agent dir")

-- 5. roles: read with the profile, cached apart; a role missing there refuses the create and blocks the run
assert(table.find(roles.cached("/home/u/proj", nil, "work") or {}, "review") ~= nil, "work's roles cached")
assert(table.find(roles.cached("/home/u/proj") or {}, "review") == nil, "the default's apart")
local cfg = 0
for _, c in ipairs(fake.calls) do
	if c.key == "config" and c.profile == "work" and c.argv[1] == "/usr/bin/env" and c.argv[2] == "OMP_PROFILE=work" then
		cfg += 1
	end
end
assert(cfg > 0, "roles read under the profile")
local res
res = fake.message({ v = 1, op = "carly_create", name = "no-such-role", prompt = "x", when = "manual", folder = "/home/u/proj", role = "nosuch", profile = "work" }, {
	on_reply = function(v)
		res = v
	end,
}) or res
fake.advance(3000)
assert(res and res.ok == false and tostring(res.error):find("^No role @nosuch in omp profile work here%. Roles: @default, .*@review") ~= nil, "create: " .. tern.json.encode(res))
fake.profile_roles.work = '{"key":"modelRoles","value":{"default":"x/work"},"type":"record"}'
roles.invalidate("/home/u/proj", "work")
local r2 = run_to_end(j)
assert(r2.state == "blocked" and r2.reason_code == "role_missing", "blocked: " .. tostring(r2.reason_code))
assert(ledger.reason_text(r2.reason_code, r2) == "Blocked: role @review no longer exists in omp profile work. Edit the job and pick another role.", ledger.reason_text(r2.reason_code, r2))
print("PASS roles per profile: cached apart, create refused, run blocked")

-- 6. a profile removed after the job was made: the run is blocked, it says why
j = assert(jobs.update(j.id, { role = "default" }, nil, now))
fake.dirs["/home/u/.omp/profiles/work/agent"] = nil
local r3 = run_to_end(j)
assert(r3.state == "blocked" and r3.reason_code == "profile_missing", "blocked: " .. tostring(r3.reason_code))
assert(ledger.reason_text(r3.reason_code, r3) == "Blocked: there's no omp profile named work any more. Edit the job and pick another profile.", ledger.reason_text(r3.reason_code, r3))
fake.dirs["/home/u/.omp/profiles"] = true
fake.dirs["/home/u/.omp/profiles/work"] = true
fake.dirs["/home/u/.omp/profiles/work/agent"] = true
print("PASS a missing profile blocks the run: " .. ledger.reason_text(r3.reason_code, r3))

-- 7. the AI check runs under the job's profile
fake.override.omp_print = function()
	return { status = 0, stdout = tern.json.encode({ type = "agent_end", messages = { { role = "assistant", content = { { type = "text", text = "ANSWER: skip\nREASON: no" } } } } }) .. "\n", stderr = "", timed_out = false }
end
local aj = assert(jobs.create({ name = "asks", prompt = "x", when = "manual", cwd = "/home/u/proj", profile = "work", only_when = { ask = { prompt = "Should it?" } } }, "x", "user", now))
local asked
runner.check_draft(aj, function()
	asked = true
end)
assert(fake.run_until(function()
	return asked == true
end, 60000, 500), "checked")
local ask
for _, c in ipairs(fake.calls) do
	if c.key == "omp_print" then
		ask = c
	end
end
assert(ask ~= nil and ask.profile == "work" and ask.argv[1] == "/usr/bin/env" and ask.argv[2] == "OMP_PROFILE=work", "AI check: " .. (ask and fake.join(ask.argv) or "none"))
fake.override.omp_print = nil
print("PASS the AI check runs under the job's profile")

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
