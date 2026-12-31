-- A job's spend cap (`max_cost`) and "ignore this folder's omp settings" (`untrusted_project`): omp's argv with and
-- without each flag, reopening without the cap, `requires` and the marker older versions refuse, the omp version
-- each needs, a run stopped at its cap, the user's APPEND_SYSTEM.md kept, omp's internal roles hidden from new jobs,
-- and script_create's checks.
local jobs, runner, launcher, ledger, validate, bins, roles, intents, ops, conditions =
	__mods.jobs, __mods.runner, __mods.launcher, __mods.ledger, __mods.validate, __mods.bins, __mods.roles, __mods.intents, __mods.ops, __mods.conditions

fake.dirs["/home/u/proj"] = true
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))
fake.set_omp_version("19.9.0")
runner.load()
ops.listen(runner.handlers)
fake.advance(1000)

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
local function req(run_fields, job_fields)
	local run = { run_id = "r_1", job_id = "j_aaaaaaaa", job_name = "capped", run_dir = "runs/j_aaaaaaaa/r_1" }
	for k, v in pairs(run_fields or {}) do
		run[k] = v
	end
	local job = { id = "j_aaaaaaaa", name = "capped", cwd = "/home/u/proj", approval = "yolo" }
	for k, v in pairs(job_fields or {}) do
		job[k] = v
	end
	return {
		run = run, job = job, prompt = "x", bins = { tern = "/bin/tern", omp = "/bin/omp", tern_version = "", omp_version = "omp/19.9.0" },
		session_name = "Scheduled runs", where = "session", focus = "keep", trigger = "manual",
	}
end

-- 1. argv: neither flag, the cap, untrusted (omp starts in the run dir, pointed at the folder), both
local plain = launcher.argv(req())
assert(not has(plain, "--max-cost") and not has(plain, "--untrusted-project"), "no flags without the settings")
assert(has(plain, "--cwd", "/home/u/proj", "--keep-open"), "the pane starts in the folder")
local capped = launcher.argv(req(nil, { max_cost = 2 }))
assert(has(capped, "--max-cost", "2.00") and not has(capped, "--untrusted-project"), "the cap, in cents")
local untr = launcher.argv(req(nil, { untrusted_project = true }))
assert(has(untr, "--untrusted-project", "--cwd", "/home/u/proj") and not has(untr, "--max-cost"), "untrusted points omp at the folder")
assert(has(untr, "--cwd", "/d/runs/j_aaaaaaaa/r_1", "--keep-open"), "and starts it in the run dir")
assert(has(untr, "--config", "/d/runs/j_aaaaaaaa/r_1/omp.yml") and has(untr, "--append-system-prompt", "/d/runs/j_aaaaaaaa/r_1/preamble.md"), "absolute overlay and preamble")
local both = launcher.omp_argv(req({ max_cost = 0.5, untrusted_project = true }, { max_cost = 9 }))
assert(has(both, "--max-cost", "0.50") and has(both, "--untrusted-project"), "the run's own copy wins")
print("PASS argv: --max-cost <cents>, --untrusted-project --cwd <folder> from the run dir, neither by default")

-- 2. reopening: never the cap, always the trust setting
local run = { run_id = "r_1", job_id = "j_aaaaaaaa", run_dir = "runs/j_aaaaaaaa/r_1", cwd = "/home/u/proj", approval = "yolo", max_cost = 0.5, untrusted_project = true }
local b = { tern = "/bin/tern", omp = "/bin/omp", tern_version = "", omp_version = "omp/19.9.0" }
local ra = launcher.resume_args(run, b)
assert(not has(ra, "--max-cost") and has(ra, "--untrusted-project", "--cwd", "/home/u/proj"), "resume args: " .. table.concat(ra, " "))
assert(launcher.resume_dir(run) == "/d/runs/j_aaaaaaaa/r_1", "reopened outside the folder")
run.untrusted_project = nil
assert(not has(launcher.resume_args(run, b), "--untrusted-project") and launcher.resume_dir(run) == "/home/u/proj", "a trusted run reopens as before")
print("PASS resume args: no --max-cost; --untrusted-project --cwd kept")

-- 3. APPEND_SYSTEM.md: the folder's, else the user's, imported by the preamble; not the folder's when untrusted
local r3 = req()
assert(launcher.append_system_file(r3) == nil, "none")
fake.write("/home/u/.omp/agent/APPEND_SYSTEM.md", "mine")
assert(launcher.append_system_file(r3) == "/home/u/.omp/agent/APPEND_SYSTEM.md", "the user's")
fake.write("/home/u/proj/.omp/APPEND_SYSTEM.md", "the repo's")
assert(launcher.append_system_file(r3) == "/home/u/proj/.omp/APPEND_SYSTEM.md", "the folder's first, as omp reads it")
assert(launcher.append_system_file(req(nil, { untrusted_project = true })) == "/home/u/.omp/agent/APPEND_SYSTEM.md", "untrusted: the user's only")
r3.append_system = "/home/u/my dir/APPEND_SYSTEM.md"
local pre = launcher.preamble(r3)
assert(pre:sub(1, #"@/home/u/my\\ dir/APPEND_SYSTEM.md\n\n") == "@/home/u/my\\ dir/APPEND_SYSTEM.md\n\n", "import first, space escaped: " .. pre:sub(1, 60))
assert(pre:find('This is an unattended run of the scheduled job "capped"', 1, true), "then the run's own text")
assert(not launcher.preamble(req()):find("@", 1, true), "no import without one")
fake.files["/home/u/.omp/agent/APPEND_SYSTEM.md"] = nil
fake.files["/home/u/proj/.omp/APPEND_SYSTEM.md"] = nil
print("PASS APPEND_SYSTEM.md: folder's, else user's (user's only when untrusted), imported first by the preamble")

-- 4. requires and the marker: added and removed on save, stored for 0.12.3, never in memory
local now = os.time()
local j = jobs.create({ name = "caps", prompt = "x", when = "manual", cwd = "/home/u/proj", max_cost = 1.234 }, "x", "user", now)
assert(j and j.max_cost == 1.23 and #j.requires == 1 and j.requires[1] == "max_cost", "create: cap rounded, requires max_cost")
j = jobs.update(j.id, { untrusted_project = true }, nil, now)
assert(j and j.untrusted_project == true and table.concat(j.requires, ",") == "max_cost,untrusted_project", "both listed")
fake.settle()
local function stored_of(id)
	for _, raw in ipairs(tern.json.decode(fake.read("/d/jobs.json")).jobs) do
		if raw.id == id then
			return raw
		end
	end
end
local raw = stored_of(j.id)
assert(raw.conditions and #raw.conditions == 1 and raw.conditions[1].type == validate.MARKER, "stored with the marker")
assert(j.conditions == nil, "memory never holds it")
assert(conditions.check_stored(raw.conditions) == "Its conditions can't be read.", "a version without `requires` (0.12.3) marks it needs fixing")
local known = validate.KNOWN_FEATURES
validate.KNOWN_FEATURES = {}
assert(validate.stored(raw) == validate.NEWER_JOB, "0.12.4–0.15 (no known features) refuse it by requires")
validate.KNOWN_FEATURES = known
assert(validate.stored(raw) == nil, "this version loads it")
j = jobs.update(j.id, { max_cost = false }, nil, now)
assert(j and j.max_cost == nil and table.concat(j.requires, ",") == "untrusted_project", "cleared cap unlisted")
j = jobs.update(j.id, { untrusted_project = false }, nil, now)
assert(j and j.untrusted_project == nil and j.requires == nil, "nothing restricts: no requires")
fake.settle()
assert(stored_of(j.id).conditions == nil, "and no marker")
local cj = jobs.create({ name = "caps-cond", prompt = "x", when = "manual", cwd = "/home/u/proj", max_cost = 3, only_when = { window = { days = { 1, 2 }, from = 540, to = 1020 } } }, "x", "user", now)
assert(cj, "a capped job with a condition")
fake.settle()
assert(#stored_of(cj.id).conditions == 2, "the marker after its own condition")
runner.load()
fake.advance(1000)
local back = jobs.get(cj.id)
assert(back and #back.conditions == 1 and back.conditions[1].type == "window" and back.max_cost == 3, "reloaded without the marker")
print("PASS requires: added and removed on save; stored marker refused by 0.12.3 and requires by 0.12.4–0.15")

-- 5. palette/Carly: restricting changes apply, loosening ones open the form
assert(validate.restricts_only({}, "max_cost", 5) and validate.restricts_only({ max_cost = 5 }, "max_cost", 2), "set, lower")
assert(not validate.restricts_only({ max_cost = 5 }, "max_cost", 8) and not validate.restricts_only({ max_cost = 5 }, "max_cost", false), "raise, clear")
assert(validate.restricts_only({}, "untrusted_project", true) and not validate.restricts_only({ untrusted_project = true }, "untrusted_project", false), "trust")
local function edit(id, changes)
	return fake.message({ v = 1, op = "job_edit", job_id = id, changes = changes, who = "carly" })
end
local e1 = edit(cj.id, { max_cost = 1 })
assert(e1 and e1.ok == true and jobs.get(cj.id).max_cost == 1, "lower: applied")
local e2 = edit(cj.id, { untrusted_project = true })
assert(e2 and e2.ok == true and table.concat(jobs.get(cj.id).requires, ",") == "max_cost,untrusted_project", "trust off: applied")
local e3 = edit(cj.id, { max_cost = false })
assert(e3 and e3.ok == false and e3.code == "needs_form" and jobs.get(cj.id).max_cost == 1, "clear: the form")
local e4 = edit(cj.id, { untrusted_project = false })
assert(e4 and e4.ok == false and e4.code == "needs_form", "trust again: the form")
local e5 = edit(cj.id, { max_cost = "2" })
assert(e5 and e5.ok == false and e5.code == "invalid", "wrong type: " .. tostring(e5 and e5.error))
print("PASS job_edit: lower cap / untrust apply; clear, raise, trust open the form; " .. tostring(e5.error))

-- 6. omp too old for a job's flag: the run is blocked, Setup flags omp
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
local old = jobs.create({ name = "old-omp", prompt = "x", when = "manual", cwd = "/home/u/proj", max_cost = 2 }, "x", "user", now)
fake.set_omp_version("18.12.6")
bins.invalidate()
local rec = run_to_end(old)
assert(rec.state == "blocked" and rec.reason_code == "omp_too_old", "blocked: " .. tostring(rec.state) .. "/" .. tostring(rec.reason_code))
print("PASS old omp: " .. rec.reason)
local row
for _, r in ipairs(runner.health().setup) do
	if r.id == "omp" then
		row = r
	end
end
assert(row and row.ok == false, "Setup flags omp")
print("PASS Setup: " .. row.text)
fake.set_omp_version("19.0.0")
bins.invalidate()
jobs.update(old.id, { max_cost = false, untrusted_project = true }, nil, now)
rec = run_to_end(old)
assert(rec.state == "blocked" and rec.reason:find("19.8.15", 1, true), "untrusted needs 19.8.15: " .. rec.reason)
print("PASS old omp: " .. rec.reason)
jobs.delete(old.id, now)

-- 7. a run stopped at its cap: its own outcome, notified, not counted toward the pause; a reply past it finishes
fake.set_omp_version("18.13.0") -- no pinned session id: the newest session file is read
bins.invalidate()
local cap_job = jobs.create({ name = "cap-run", prompt = "x", when = "manual", cwd = "/home/u/proj", max_cost = 0.05 }, "x", "user", now)
local function jsonl(lines)
	local out = {}
	for _, l in ipairs(lines) do
		out[#out + 1] = tern.json.encode(l)
	end
	return table.concat(out, "\n") .. "\n"
end
local function session_of(r, final)
	local lines = {
		{ type = "session", id = "sess0001", cwd = "/home/u/proj" },
		{ type = "message", message = { role = "user", content = { { type = "text", text = "go" } } } },
		{ type = "message", message = { role = "assistant", content = { { type = "toolCall", name = "bash", arguments = {} } }, usage = { cost = { total = 0.09 } } } },
		{ type = "message", message = { role = "toolResult", content = { { type = "text", text = "3 a.txt" } } } },
	}
	if final then
		table.insert(lines, { type = "message", message = { role = "assistant", content = { { type = "text", text = "RESULT: 3 lines" } }, usage = { cost = { total = 0.01 } } } })
	end
	fake.write("/d/runs/" .. r.job_id .. "/" .. r.run_id .. "/session/2026-10-12T10-00-05-000Z_sess0001.jsonl", jsonl(lines))
end
local banners0 = fake.banners()
local r1 = run_to_end(cap_job)
assert(r1.state == "running", "started: " .. tostring(r1.state))
local argv = fake.calls_of("new")[#fake.calls_of("new")]
assert(has(argv, "--max-cost", "0.05"), "launched with the cap")
session_of(r1, false)
fake.set_status(r1.block, "working")
fake.advance(3000)
fake.set_status(r1.block, "idle", "error")
fake.advance(9000)
r1 = ledger.get(r1.run_id)
assert(r1.state == "failed" and r1.reason_code == "cost_cap", "cap outcome: " .. tostring(r1.state) .. "/" .. tostring(r1.reason_code))
assert(r1.reason:find("^Stopped at its %$0%.05 spend cap%."), "reason: " .. r1.reason)
assert((tonumber(jobs.state(cap_job.id).failure_streak) or 0) == 0 and jobs.get(cap_job.id).enabled ~= false, "not counted")
assert(fake.banners() == banners0 + 1, "notified once")
print("PASS capped run: " .. r1.reason)
local r2 = run_to_end(cap_job)
session_of(r2, true)
fake.set_status(r2.block, "working")
fake.advance(3000)
fake.set_status(r2.block, "idle", "done")
fake.advance(9000)
r2 = ledger.get(r2.run_id)
assert(r2.state == "finished" and r2.summary == "3 lines", "past the cap but finished: " .. tostring(r2.state) .. "/" .. tostring(r2.reason_code))
print("PASS a reply that ends the turn past the cap finishes as usual")

-- 8. roles: omp's internal ones hidden from new jobs, kept for a job that has one
local all = { "default", "smol", "task", "tiny", "memory", "widget", "vision" }
assert(table.concat(roles.picker(all, { "default", "smol" }), ",") == "default,smol,task,vision", "new job")
assert(table.concat(roles.picker(all, { "tiny", "smol" }), ",") == "default,smol,task,tiny,vision", "a job with @tiny keeps it")
local plain_list = { "default", "smol" }
assert(roles.picker(plain_list, nil) == plain_list, "nothing hidden: the same list")
print("PASS roles: widget, tiny, memory hidden for new jobs, kept for a job that has one")

-- 9. script_create: types refused in the reply style, range checked, saved with requires
local function send(id, payload)
	local p = { format = 1, kind = "script_create", reply = id, prompt = "x", when = "manual", folder = "/home/u/proj" }
	for k, v in pairs(payload) do
		p[k] = v
	end
	fake.intent(string.format("%013d-testscr01-%04d", 1760000000000 + #id, #id), p)
	fake.advance(3000)
	return fake.reply(id)
end
local s1 = send("aaaaaaaaaaa1", { name = "s-cap", max_cost = "2" })
assert(s1 and s1.ok == false and s1.error == "max_cost must be a number of US dollars.", "type: " .. tern.json.encode(s1))
local s2 = send("aaaaaaaaaaa2", { name = "s-trust", untrusted_project = "yes" })
assert(s2 and s2.ok == false and s2.error == "untrusted_project must be true or false.", "type: " .. tern.json.encode(s2))
local s3 = send("aaaaaaaaaaa3", { name = "s-big", max_cost = 5000 })
assert(s3 and s3.ok == false and s3.error == "Use a spend cap from $0.01 to $1000.", "range: " .. tern.json.encode(s3))
local s4 = send("aaaaaaaaaaa4", { name = "s-ok", max_cost = 2.5, untrusted_project = true })
assert(s4 and s4.ok == true and s4.max_cost == 2.5 and s4.untrusted_project == true, "ok: " .. tern.json.encode(s4))
local made = jobs.get(s4.job_id)
assert(made and table.concat(made.requires, ",") == "max_cost,untrusted_project", "saved with requires")
local s5 = send("aaaaaaaaaaa5", { name = "s-plain" })
assert(s5 and s5.ok == true and s5.max_cost == nil and s5.untrusted_project == nil, "replies without them when unset")
print("PASS script_create: " .. s1.error .. " / " .. s2.error .. " / " .. s3.error)

-- 10. Tern's own reopen of an untrusted run starts omp in the run dir, not in the folder (omp reads the folder's .env
-- where it starts); idempotent, as Tern hands back the last result. A trusted run keeps its plain command.
local reopen = __mods.reopen
fake.set_omp_version("19.9.0")
bins.invalidate()
local uj = jobs.create({ name = "untrusted-run", prompt = "x", when = "manual", cwd = "/home/u/proj", untrusted_project = true }, "x", "user", now)
local ur = run_to_end(uj)
assert(ur.state == "running" and ur.untrusted_project == true, "untrusted run started: " .. tostring(ur.state))
local rdir = "/d/runs/" .. uj.id .. "/" .. ur.run_id
local function ev_of(r, command)
	return { pane = 1, cwd = "/home/u/proj", shell = "/bin/zsh", agent = "omp", how = "restore", command = command,
		session = "/d/runs/" .. r.job_id .. "/" .. r.run_id .. "/session/s.jsonl" }
end
local prefix = "/bin/sh -c 'cd \"$1\" && shift && exec \"$@\"' sh " .. rdir .. " "
local c1 = reopen.command(ev_of(ur, "omp"))
assert(c1 ~= nil and c1:sub(1, #prefix) == prefix, "starts in the run dir: " .. tostring(c1))
assert(c1:find("--untrusted-project --cwd /home/u/proj", 1, true) and not c1:find("--max-cost", 1, true), "untrusted flags kept")
assert(reopen.command(ev_of(ur, c1)) == c1, "idempotent")
assert(reopen.in_dir(rdir, reopen.in_dir(rdir, "omp --x") :: string) == prefix .. "omp --x", "never stacked")
assert(reopen.in_dir("/d/it's", "omp") == nil, "a dir it can't quote")
local plain_cmd = reopen.command(ev_of(r2, "omp"))
assert(plain_cmd ~= nil and plain_cmd:sub(1, 1) == "/" and not plain_cmd:find("/bin/sh -c", 1, true), "trusted run unchanged: " .. tostring(plain_cmd))
assert(reopen.command({ agent = "acp", session = ev_of(ur, "x").session, command = "tern acp", shell = "/bin/zsh" }) == nil, "not omp: untouched")
print("PASS reopen: " .. c1:sub(1, #prefix - #rdir - 2) .. " <run dir> <omp …> for an untrusted run, idempotent")
