-- Two cron jobs due in the same tick: first launch creates the "Scheduled runs" session, the second a tab in it.
-- Tern 1.0 (the fake models it) renames a new session with its first tab, so the session is named on its own first.
-- A refused `tern new` looks again and goes straight on; a launch that can't start says why.
local jobs, runner, launcher, ledger = __mods.jobs, __mods.runner, __mods.launcher, __mods.ledger

fake.dirs["/home/u/proj"] = true
fake.dirs["/home/u/proj2"] = true
fake.set_wall(fake.chicago(2026, 10, 12, 8, 59, 30)) -- Monday

-- omp reads its prompt, preamble and config as it starts: every file a `tern new` names is already on disk, even
-- with writes slower than the `tern ls` before it.
fake.fs_latency = 300
local missing_at_launch = {}
local real_run = tern.process.run
tern.process.run = function(argv, ...)
	if argv[2] == "new" then
		for i, arg in ipairs(argv) do
			local path = if arg:sub(1, 1) == "@" and arg:find("^@/d/") then arg:sub(2)
				elseif argv[i - 1] == "--append-system-prompt" or argv[i - 1] == "--config" then arg
				else nil
			if path ~= nil and fake.files[path] == nil then
				table.insert(missing_at_launch, path)
			end
		end
	end
	return real_run(argv, ...)
end

runner.load()
fake.advance(1000)
local a = jobs.create({ name = "job-a", prompt = "x", when = "0 9 * * *", cwd = "/home/u/proj" }, "Do thing A\nwith 'quotes' and $vars", "user", os.time())
local b = jobs.create({ name = "job-b", prompt = "x", when = "0 9 * * *", cwd = "/home/u/proj2", approval = "write" }, "Do thing B", "user", os.time())
assert(a and b, "jobs created")
assert(a.approval == "yolo" and b.approval == "write", "default approval is Hands-off")

local launched = fake.run_until(function()
	return #fake.calls_of("new") >= 2
end, 120000, 1000)
assert(launched, "both jobs launched")
fake.advance(2000)

local news = fake.calls_of("new")
local by_cwd = {}
for _, argv in ipairs(news) do
	by_cwd[argv[7]] = argv
end
local TERN, OMP = fake.tern_bin, fake.omp_bin
local function runs_of(job)
	for _, r in ipairs(runner.inflight()) do
		if r.job_id == job.id then
			return r
		end
	end
end
local ra, rb = runs_of(a), runs_of(b)
assert(ra and rb, "both runs in flight")
print("PASS runs claimed")

-- which one went first?
local first, second = news[1], news[2]
assert(first[3] == "session" and first[4] == "Scheduled runs", "first launch creates the session: " .. fake.join(first))
assert(second[3] == "tab" and second[4] == "Scheduled runs", "second launch is a tab in it: " .. fake.join(second))
print("PASS session then tab (queue serialized)")

local function expect_argv(argv, job, run, approval, verb)
	local dir = "/d/runs/" .. job.id .. "/" .. run.run_id
	local head = { TERN, "new", verb, "Scheduled runs", "--json", "--cwd", job.cwd, "--keep-open", "--", OMP, "--model", "@default", "--approval-mode", approval }
	for i, v in ipairs(head) do
		assert(argv[i] == v, string.format("argv[%d] = %s, want %s", i, tostring(argv[i]), v))
	end
	assert(argv[#argv] == "Run the scheduled job described in the attached file.", "fixed positional last")
	assert(argv[#argv - 1] == "@" .. dir .. "/prompt.md", "attachment second to last: " .. tostring(argv[#argv - 1]))
	local joined = table.concat(argv, " ")
	local mt = table.find(argv, "--max-time")
	assert(mt ~= nil and argv[mt + 1] == "88200", "omp's own limit is a backstop a day past the 30 minutes: " .. tostring(mt and argv[mt + 1]))
	assert(joined:find("--session-dir " .. dir .. "/session", 1, true), "session dir")
	assert(joined:find("--append-system-prompt " .. dir .. "/preamble.md", 1, true), "preamble")
	assert(joined:find("--config " .. dir .. "/omp.yml", 1, true), "overlay")
end
local function arg_for(job)
	return by_cwd[job.cwd]
end
expect_argv(arg_for(a), a, ra, "yolo", arg_for(a) == first and "session" or "tab")
expect_argv(arg_for(b), b, rb, "write", arg_for(b) == first and "session" or "tab")
print("PASS argv shape (yolo and write)")
print("PASS --max-time is the limit plus a day (88200), a backstop for time asleep")

assert(type(ra.block) == "string" and ra.block:match("^%d+$"), "block is a string")
assert(type(rb.block) == "string", "block is a string")
assert(ra.state == "running" and rb.state == "running", "both running")
assert(ra.placement_used == "session", "placement recorded")
print("PASS run records carry string block ids")

-- run files
local dir_a = "/d/runs/" .. a.id .. "/" .. ra.run_id
assert(fake.read(dir_a .. "/prompt.md") == "Do thing A\nwith 'quotes' and $vars", "prompt snapshot verbatim")
local ov_a = fake.read(dir_a .. "/omp.yml")
assert(ov_a == 'ask:\n  enabled: false\nplan:\n  defaultOnStartup: false\nrecap:\n  enabled: false\nproviders:\n  cacheWarming: "off"\ncomposer:\n  predictions: false\n', "hands-off overlay disables ask, plan review, recap, cache warming and predictions: " .. ov_a)
local ov_b = fake.read("/d/runs/" .. b.id .. "/" .. rb.run_id .. "/omp.yml")
assert(ov_b:find("    bash: prompt\n", 1, true) and ov_b:find("    debug: prompt\n", 1, true) and ov_b:find("bash:\n  patterns: []\n", 1, true), "ask-mode overlay pins exec tier, drops bash rules")
local pre = fake.read(dir_a .. "/preamble.md")
assert(pre:find('unattended run of the scheduled job "job-a"', 1, true), "preamble names the job")
assert(pre:find("- Your working directory is `/home/u/proj`. Do not change files outside it", 1, true), "preamble folder in inline code")
assert(pre:find("RESULT: FAILED - <reason>", 1, true), "preamble asks for RESULT")
assert(pre:find("about 30 minutes", 1, true), "preamble time limit")
assert(pre:find("started on schedule", 1, true), "preamble how")
print("PASS run directory files")

-- best-effort rename of the tab
local renamed = {}
for _, argv in ipairs(fake.calls_of("rename")) do
	renamed[argv[4]] = true
end
assert(renamed["⏲ job-a"] and renamed["⏲ job-b"], "tabs renamed")
assert(#fake.calls_of("focus") == 0, "focus=keep never focuses")
print("PASS tab rename, no focus steal")

-- one "Scheduled runs" session holds both: the run that made it named it on its own before naming its tab
local ours = {}
for _, s in ipairs(fake.sessions) do
	if (s.window or "") == "" then
		ours[#ours + 1] = s
	end
end
assert(#ours == 1 and ours[1].name == "Scheduled runs" and #ours[1].tabs == 2, "one Scheduled runs session with two tabs")
local renames = fake.calls_of("rename")
assert(#renames == 3, "one session rename and two tab renames, got " .. #renames)
assert(renames[1][3] == string.format("%.0f", ours[1].id) and renames[1][4] == "Scheduled runs", "the new session is named first: " .. fake.join(renames[1]))
assert(renames[2][3] == tostring((first == arg_for(a) and ra or rb).block), "then the first run's tab: " .. fake.join(renames[2]))
print("PASS both runs in one Scheduled runs session, named on its own before its first tab")

-- state files and snapshot
local snap = tern.json.decode(fake.read("/d/snapshot.json"))
assert(#snap.inflight == 2 and type(snap.inflight[1].block) == "string", "snapshot lists in-flight runs with string blocks")
local hot = tern.kv.get("hot")
assert(hot and hot.running == 2 and hot.scheduler == "ok", "kv hot")
assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS snapshot and hot state")

-- the launcher argv helper builds the same thing for the third verb
local req = { run = ra, job = a, prompt = "x", bins = { tern = TERN, omp = OMP }, session_name = "Scheduled runs", where = "tab", focus = "keep", trigger = "schedule" }
local shown = launcher.argv(req, "new_tab_shown")
assert(shown[3] == "tab" and shown[4] == "--json", "tab placement passes no session name")
print("PASS shown-session tab argv")

-- ---------- a refused `tern new`: look again, go straight on ----------
local function start(job)
	assert(runner.run_now(job.id), "run_now " .. job.name)
	return function()
		local r = runs_of(job)
		return r ~= nil and r.state == "running"
	end
end
local function stop(job)
	local r = runs_of(job)
	if r ~= nil then
		runner.stop(r.run_id)
	end
	fake.advance(20000)
end
stop(a)
stop(b)
local function news_since(n)
	local out = {}
	local all = fake.calls_of("new")
	for k = n + 1, #all do
		out[#out + 1] = all[k][3]
	end
	return table.concat(out, ",")
end

-- the session is gone between `tern ls` and `tern new tab`: a new session at once, named on its own
local before = #fake.calls_of("new")
local stamps = {}
fake.override.new = function(args)
	stamps[#stamps + 1] = fake.mono
	if #stamps == 1 then
		for i = #fake.sessions, 1, -1 do
			if fake.sessions[i].name == "Scheduled runs" then
				table.remove(fake.sessions, i)
			end
		end
	end
	return nil
end
assert(fake.run_until(start(a), 30000, 500), "running after the session vanished")
fake.override.new = nil
assert(news_since(before) == "tab,session", "tab refused, then a new session: " .. news_since(before))
assert(stamps[2] == stamps[1], "no wait between the two")
local last_renames = fake.calls_of("rename")
local named = last_renames[#last_renames - 1]
assert(named[4] == "Scheduled runs" and tonumber(named[3]) == fake.sessions[#fake.sessions].id, "the new session is named: " .. fake.join(named))
print("PASS session gone between ls and new: a new session at once")

-- a session appears between `tern ls` and `tern new session`: a tab in it at once
stop(a)
for i = #fake.sessions, 1, -1 do
	if fake.sessions[i].name == "Scheduled runs" then
		table.remove(fake.sessions, i)
	end
end
before = #fake.calls_of("new")
local renames_before = #fake.calls_of("rename")
local made = nil
fake.override.new = function(args, _opts, window)
	if args[3] == "session" and made == nil then
		made = { id = 7, name = "Scheduled runs", shown = false, tabs = {}, window = window or "" }
		table.insert(fake.sessions, made)
	end
	return nil
end
assert(fake.run_until(start(a), 30000, 500), "running after a session appeared")
fake.override.new = nil
assert(news_since(before) == "session,tab", "new session refused, then a tab in the one there: " .. news_since(before))
assert(made ~= nil and #made.tabs == 1 and fake.window_of(tonumber(runs_of(a).block)) == "", "the run's tab is in the session that appeared")
assert(#fake.calls_of("rename") == renames_before + 1, "only the tab is renamed")
print("PASS session made between ls and new: a tab in it at once")
stop(a)

-- ---------- a launch that can't start says why ----------
local function failed_run(job)
	local id = runs_of(job).run_id
	assert(fake.run_until(function()
		return ledger.get(id).state == "failed"
	end, 120000, 1000), "launch failed: " .. job.name)
	return ledger.get(id)
end
fake.override.ls = function()
	return { status = 1, stdout = "", stderr = "tern ls: no Tern is running\n", timed_out = false }
end
start(b)
fake.advance(1000)
local f1 = failed_run(b)
fake.override.ls = nil
assert(f1.reason_code == "launch_error" and f1.detail == "Tern's session service isn't reachable.", "code and detail: " .. tostring(f1.reason_code) .. " / " .. tostring(f1.detail))
assert(f1.reason == "Couldn't start: Tern's session service isn't reachable.", "reason: " .. tostring(f1.reason))
before = #fake.calls_of("new")
fake.override.new = function()
	return { status = 1, stdout = "", stderr = "tern new: the session daemon is shutting down\n", timed_out = false }
end
start(a)
fake.advance(1000)
local f2 = failed_run(a)
fake.override.new = nil
assert(f2.reason == "Couldn't start: Tern said “tern new: the session daemon is shutting down”.", "reason: " .. tostring(f2.reason))
assert(#fake.calls_of("new") - before == 6, "three attempts, each tried once more at once: " .. (#fake.calls_of("new") - before))
print("PASS a failed launch's cause reaches its reason")
assert(#missing_at_launch == 0, "tern new before its files were on disk: " .. table.concat(missing_at_launch, ", "))
assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
