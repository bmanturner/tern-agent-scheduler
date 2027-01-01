-- A job's omp extensions (`extensions`): validation and `requires`, the launch, resume and reopen argv (`-e <path>`
-- after --config; unchanged without extensions), an extension gone at launch blocking the run, and the AI check still
-- loading none.
local jobs, runner, launcher, ledger, validate = __mods.jobs, __mods.runner, __mods.launcher, __mods.ledger, __mods.validate

fake.dirs["/home/u/proj"] = true
fake.dirs["/home/u/ext/pack"] = true -- a folder extension (its manifest or index.* inside)
fake.write("/home/u/ext/guard.ts", "export default function () {}")
fake.write(fake.omp_bin, "binary")
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))
fake.set_omp_version("19.9.0")
runner.load()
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
local function count(list, word)
	local n = 0
	for _, a in ipairs(list) do
		if a == word then
			n += 1
		end
	end
	return n
end

-- 1. validation: full paths that exist, each once, up to 8; none stored as absent; `requires` lists them
local ctx = { jobs = {}, now = now, home = "/home/u", path_exists = __mods.store.exists }
local function err(list)
	local _, e = validate.job({ extensions = list }, ctx)
	return e.extensions
end
assert(err({ "/home/u/ext/nope.ts" }) == "There's no extension at /home/u/ext/nope.ts.", "missing")
assert(err({ "ext/guard.ts" }) == "Use a full path starting with / or ~ for the extension ext/guard.ts.", "relative")
assert(err({ "/home/u/ext/guard.ts", "~/ext/guard.ts" }) == "The extension /home/u/ext/guard.ts is listed twice.", "duplicate after ~")
local nine = {}
for i = 1, 9 do
	nine[i] = "/home/u/ext/e" .. i .. ".ts"
end
assert(err(nine) == "Use up to 8 extensions.", "more than 8")
assert(err("/home/u/ext/guard.ts") == "extensions must be a list of full paths.", "not a list")
assert(err({ 5 }) == "extensions must be a list of full paths.", "not text")
local _, _, norm = validate.job({ extensions = { "~/ext/pack/", "/home/u/ext/guard.ts" } }, ctx)
assert(norm.extensions[1] == "/home/u/ext/pack" and norm.extensions[2] == "/home/u/ext/guard.ts", "expanded, slashes stripped, order kept")
local j = assert(jobs.create({ name = "with-ext", prompt = "x", when = "manual", cwd = "/home/u/proj", extensions = { "/home/u/ext/guard.ts", "~/ext/pack" } }, "x", "user", now))
assert(#j.extensions == 2 and table.find(j.requires, "extensions") ~= nil, "stored with requires")
local none = assert(jobs.create({ name = "no-ext", prompt = "x", when = "manual", cwd = "/home/u/proj", extensions = {} }, "x", "user", now))
assert(none.extensions == nil and none.requires == nil, "an empty list stored as absent")
local cleared = assert(jobs.create({ name = "cleared", prompt = "x", when = "manual", cwd = "/home/u/proj", extensions = { "/home/u/ext/guard.ts" } }, "x", "user", now))
cleared = assert(jobs.update(cleared.id, { extensions = {} }, nil, now))
assert(cleared.extensions == nil and cleared.requires == nil, "cleared")
assert(validate.stored({ id = "j_aaaaaaaa", name = "x", schedule = { kind = "manual" }, role = "default", cwd = "/x", extensions = { "rel.ts" } }) == "Invalid extensions.", "stored check")
local known = validate.KNOWN_FEATURES
validate.KNOWN_FEATURES = { max_cost = true, untrusted_project = true, on = true, profile = true } -- 0.19.0's list
assert(validate.stored(jobs.get(j.id)) == validate.NEWER_JOB, "0.19.0 shows a job with extensions as needing fixing")
validate.KNOWN_FEATURES = known
print("PASS extensions: full paths that exist, each once, up to 8; none stored as absent; requires lists them")

-- 2. argv: `-e <path>` after --config for each; byte-identical without extensions
local b = { tern = "/bin/tern", omp = "/bin/omp", tern_version = "", omp_version = "omp/19.9.0" }
local function req(extensions, untrusted)
	return {
		run = { run_id = "r_1", job_id = "j_aaaaaaaa", run_dir = "runs/j_aaaaaaaa/r_1", extensions = extensions, untrusted_project = untrusted },
		job = { id = "j_aaaaaaaa", name = "p", cwd = "/home/u/proj", approval = "yolo", role = "default" },
		prompt = "x", bins = b, session_name = "Scheduled runs", where = "session", focus = "keep", trigger = "manual",
	}
end
local plain = launcher.argv(req(nil))
assert(fake.join(plain) == "/bin/tern new session Scheduled runs --json --cwd /home/u/proj --keep-open -- /bin/omp --model @default --approval-mode yolo --max-time 88200 --session-dir /d/runs/j_aaaaaaaa/r_1/session --append-system-prompt /d/runs/j_aaaaaaaa/r_1/preamble.md --config /d/runs/j_aaaaaaaa/r_1/omp.yml @/d/runs/j_aaaaaaaa/r_1/prompt.md " .. __mods.const.FIXED_POSITIONAL, "none: as before: " .. fake.join(plain))
local two = { "/home/u/ext/guard.ts", "/home/u/ext/pack" }
local with = launcher.argv(req(two))
assert(has(with, "--config", "/d/runs/j_aaaaaaaa/r_1/omp.yml", "-e", "/home/u/ext/guard.ts", "-e", "/home/u/ext/pack", "@/d/runs/j_aaaaaaaa/r_1/prompt.md"), "with: " .. fake.join(with))
local untrusted = launcher.argv(req(two, true))
assert(has(untrusted, "-e", "/home/u/ext/pack", "--untrusted-project"), "an untrusted folder keeps the job's own extensions: " .. fake.join(untrusted))
local run = { run_id = "r_1", job_id = "j_aaaaaaaa", run_dir = "runs/j_aaaaaaaa/r_1", cwd = "/home/u/proj", approval = "write" }
assert(fake.join(launcher.resume_args(run, b)) == "/bin/omp --session-dir /d/runs/j_aaaaaaaa/r_1/session --approval-mode write --config /d/runs/j_aaaaaaaa/r_1/omp.yml", "resume none: as before")
run.extensions = two
assert(fake.join(launcher.resume_args(run, b)) == "/bin/omp --session-dir /d/runs/j_aaaaaaaa/r_1/session --approval-mode write --config /d/runs/j_aaaaaaaa/r_1/omp.yml -e /home/u/ext/guard.ts -e /home/u/ext/pack", "resume with")
print("PASS argv: -e <path> after --config for each extension; unchanged without any")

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
local news = #fake.calls_of("new")
local r1 = run_to_end(j)
assert(r1.state == "running" and #r1.extensions == 2 and r1.extensions[2] == "/home/u/ext/pack", "ran with its extensions: " .. tostring(r1.state))
local launch = fake.calls_of("new")[news + 1]
assert(has(launch, "-e", "/home/u/ext/guard.ts", "-e", "/home/u/ext/pack") and count(launch, "-e") == 2, "pane command: " .. fake.join(launch))
local ev = { pane = 1, cwd = "/home/u/proj", shell = "/bin/zsh", agent = "omp", how = "restore", command = "omp",
	session = "/d/runs/" .. r1.job_id .. "/" .. r1.run_id .. "/session/s.jsonl" }
local cmd = __mods.reopen.command(ev)
assert(cmd ~= nil and cmd:find(" -e /home/u/ext/guard.ts -e /home/u/ext/pack", 1, true) ~= nil, "reopen: " .. tostring(cmd))
runner.stop(r1.run_id)
fake.advance(5000)
local plain_news = #fake.calls_of("new")
local r0 = run_to_end(none)
assert(r0.state == "running" and r0.extensions == nil and count(fake.calls_of("new")[plain_news + 1], "-e") == 0, "no extensions, no -e")
runner.stop(r0.run_id)
fake.advance(5000)
print("PASS a run, its record and Tern's reopen carry the extensions")

-- 4. an extension removed after the job was made: the run is blocked and names it
fake.files["/home/u/ext/guard.ts"] = nil
local r2 = run_to_end(j)
assert(r2.state == "blocked" and r2.reason_code == "extension_missing", "blocked: " .. tostring(r2.reason_code))
assert(ledger.reason_text(r2.reason_code, r2) == "Blocked: the extension /home/u/ext/guard.ts is gone. Edit the job or restore it.", ledger.reason_text(r2.reason_code, r2))
fake.write("/home/u/ext/guard.ts", "export default function () {}")
print("PASS a missing extension blocks the run: " .. ledger.reason_text(r2.reason_code, r2))

-- 5. the AI check is a yes/no question: still --no-extensions, never the job's -e
fake.override.omp_print = function()
	return { status = 0, stdout = tern.json.encode({ type = "agent_end", messages = { { role = "assistant", content = { { type = "text", text = "ANSWER: skip\nREASON: no" } } } } }) .. "\n", stderr = "", timed_out = false }
end
local aj = assert(jobs.create({ name = "asks", prompt = "x", when = "manual", cwd = "/home/u/proj", extensions = { "/home/u/ext/guard.ts" }, only_when = { ask = { prompt = "Should it?" } } }, "x", "user", now))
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
assert(ask ~= nil and table.find(ask.argv, "--no-extensions") ~= nil and table.find(ask.argv, "-e") == nil, "AI check: " .. (ask and fake.join(ask.argv) or "none"))
fake.override.omp_print = nil
print("PASS the AI check loads no extensions")

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
