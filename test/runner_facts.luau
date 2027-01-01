-- Run facts from omp's own session entries: what a run waits for (an approval with the call's command, or a
-- question), cleared once answered or once omp exits; the detail on one clean line of at most 120 characters; the
-- model of the last reply and how omp exited. omp 19.4.2 and later get `--session-id` (never when a chat is
-- reopened), and the reader opens exactly the file named for that id. The manager's needs-you row says what the
-- run waits for.
tern.ui = {
	span = function(t, s) return { t = t, s = s } end,
	node = function(k, p, c) return { k = k, p = p, c = c } end,
	el = function(k, p, c) return { k = k, p = p, c = c } end,
	text = function(spans) return { k = "text", p = {}, c = spans } end,
	row = function(c) return { k = "row", p = {}, c = c } end,
}
local jobs, runner, launcher, bins = __mods.jobs, __mods.runner, __mods.launcher, __mods.bins
local session_tail, reopen = __mods.session_tail, __mods.reopen

fake.dirs["/home/u/proj"] = true
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))

local function read(r)
	local got, why = nil, nil
	session_tail.read(r, nil, function(f, w)
		got, why = f, w
	end)
	fake.advance(0)
	return got, why
end

-- 1. an approval wait appears with the call's command, and clears once resolved, on the call's result, or when
-- omp exits
local dir = "/d/runs/j_facts001/r_facts001_1760000000"
local main = dir .. "/session/2026-10-12T15-00-00-000Z_sess0001.jsonl"
fake.omp_session(main, {
	{ type = "session", id = "sess0001", cwd = "/home/u/proj" },
	fake.omp_user("go"),
	fake.omp_reply("Pushing now.", 0.01, { { "c1", "bash", { command = "git push origin main" } } }),
	fake.omp_custom("tool_execution_start", {
		toolCallId = "c1",
		toolName = "bash",
		startedAt = "2026-10-12T15:00:06.000Z",
		args = { command = "git push origin main" },
		intent = "Pushing the branch",
	}),
	fake.omp_custom("tool_approval_requested", { toolCallId = "c1", toolName = "bash", approvalMode = "write", requestedAt = "2026-10-12T15:00:07.000Z" }),
})
local r = session_tail.reader(dir)
local f = read(r)
assert(f ~= nil and f.wait ~= nil, "waits on the approval")
assert(f.wait.kind == "approval" and f.wait.tool == "bash" and f.wait.detail == "git push origin main", "wait: " .. tostring(f.wait.detail))
assert(f.wait.since == 1791817207, "since omp asked: " .. tostring(f.wait.since))
print("approval: " .. session_tail.wait_text(f.wait))
fake.omp_append(main, {
	fake.omp_custom("tool_approval_resolved", { toolCallId = "c1", toolName = "bash", approved = true, by = "local", resolvedAt = "2026-10-12T15:00:30.000Z" }),
})
f = read(r)
assert(f.wait == nil, "resolved")
assert(f.tool ~= nil and f.tool.name == "bash", "the approved call still runs")
print("PASS an approval wait appears with the call's command and clears once resolved")

-- the detail comes from the assistant's call when omp wrote no tool_execution_start; the result ends the wait too
fake.omp_append(main, {
	fake.omp_result("c1", "bash", "pushed"),
	fake.omp_reply(nil, 0.01, { { "c2", "bash", { command = "make deploy" } } }),
	fake.omp_custom("tool_approval_requested", { toolCallId = "c2", toolName = "bash", approvalMode = "write", requestedAt = "2026-10-12T15:01:00.000Z" }),
})
f = read(r)
assert(f.wait ~= nil and f.wait.detail == "make deploy", "detail from the call: " .. tostring(f.wait and f.wait.detail))
fake.omp_append(main, { fake.omp_result("c2", "bash", "denied") })
f = read(r)
assert(f.wait == nil, "the call's result ends the wait")
fake.omp_append(main, {
	fake.omp_reply(nil, 0.01, { { "c3", "bash", { command = "rm -rf build" } } }),
	fake.omp_custom("tool_approval_requested", { toolCallId = "c3", toolName = "bash", approvalMode = "write", requestedAt = "2026-10-12T15:02:00.000Z" }),
	fake.omp_custom("session_exit", { reason = "sighup", kind = "signal", recordedAt = "2026-10-12T15:02:30.000Z" }),
})
f = read(r)
assert(f.wait == nil, "omp exited: nothing waits")
assert(f.exit ~= nil and f.exit.reason == "sighup" and f.exit.kind == "signal", "exit recorded")
print("PASS a wait also ends with the call's result or when omp exits")

-- 2. the detail is one clean line of at most 120 characters; a question is the form's text
local dir2 = "/d/runs/j_facts001/r_facts001_1760000100"
local main2 = dir2 .. "/session/2026-10-12T15-05-00-000Z_sess0002.jsonl"
local messy = "\27[31mecho\27[0m\tone\ntwo\r\1three \u{202E}evil\u{200B}\127 " .. string.rep("é", 200)
fake.omp_session(main2, {
	{ type = "session", id = "sess0002" },
	fake.omp_reply(nil, 0.01, { { "m1", "bash", { command = messy } } }),
	fake.omp_custom("tool_approval_requested", { toolCallId = "m1", toolName = "bash", approvalMode = "write", requestedAt = "2026-10-12T15:05:01.000Z" }),
})
local r2 = session_tail.reader(dir2)
f = read(r2)
local d = f.wait and f.wait.detail
assert(d ~= nil and d:find("%c") == nil, "no control characters")
assert(d:find("\u{202E}", 1, true) == nil and d:find("\u{200B}", 1, true) == nil, "no bidi or zero-width marks")
assert(utf8.len(d) == 120, "clipped to 120 characters: " .. tostring(utf8.len(d)))
assert(d == "echo one two three evil " .. string.rep("é", 95) .. "…", "cleaned: " .. d)
print("PASS the detail is cleaned and clipped to 120 characters")

local form = '<form><h3>Deploy &amp; tag?</h3><style>p { color: red }</style><p>Which branch should I deploy?</p>'
	.. '<label><input type="radio" name="b" value="main"> main</label></form>'
fake.omp_append(main2, {
	fake.omp_result("m1", "bash", "denied"),
	fake.omp_reply("One question first.", 0.01, { { "q1", "ask", { html = form } } }),
})
f = read(r2)
assert(f.wait ~= nil and f.wait.kind == "question" and f.wait.tool == "ask", "a pending ask is a question")
assert(f.wait.detail == "Deploy & tag? Which branch should I deploy? main", "question text: " .. tostring(f.wait.detail))
print("question: " .. session_tail.wait_text(f.wait))
fake.omp_append(main2, { fake.omp_result("q1", "ask", "User answers: main") })
f = read(r2)
assert(f.wait == nil, "answered")
print("PASS a question waits until it is answered")

-- 3. the model of the last reply and omp's exit; a session that goes on after an exit drops it
local dir3 = "/d/runs/j_facts001/r_facts001_1760000200"
local main3 = dir3 .. "/session/2026-10-12T15-06-00-000Z_sess0003.jsonl"
local reply = fake.omp_reply("All done.\nRESULT: ok", 0.02)
reply.message.model = "claude-sonnet-5-6"
reply.message.provider = "anthropic"
fake.omp_session(main3, {
	{ type = "session", id = "sess0003" },
	fake.omp_user("go"),
	reply,
	fake.omp_custom("session_exit", { reason = "dispose", kind = "normal", recordedAt = "2026-10-12T15:07:00.000Z" }),
})
local r3 = session_tail.reader(dir3)
f = read(r3)
assert(f.model == "claude-sonnet-5-6", "model: " .. tostring(f.model))
assert(f.exit ~= nil and f.exit.reason == "dispose" and f.exit.kind == "normal", "exit")
print("model " .. f.model .. ", exit " .. f.exit.reason .. "/" .. f.exit.kind)
fake.omp_append(main3, { fake.omp_reply("Sure.", 0.01) }) -- omp goes on by itself after the exit
f = read(r3)
assert(f.exit == nil and f.model == "claude-sonnet-5-6", "resumed: no exit, model kept")
print("PASS the model and exit reason are read")

-- 4. a reader pinned to a session id opens exactly that file, never a newer sibling
local dir4 = "/d/runs/j_facts001/r_facts001_1760000300"
local id = "0b3f5c1e-8d2a-4c6b-9e7f-1a2b3c4d5e6f"
local pinned = dir4 .. "/session/2026-10-12T15-10-00-000Z_" .. id .. ".jsonl"
local sibling = dir4 .. "/session/2026-10-12T15-20-00-000Z_0c000000-0000-4000-8000-000000000000.jsonl"
fake.omp_session(sibling, { { type = "session", id = "0c000000-0000-4000-8000-000000000000" }, fake.omp_reply("Sibling.", 0.5) })
local r4 = session_tail.reader(dir4, id)
local none, why = read(r4)
assert(none == nil and why == "no session file", "no file for the id yet: " .. tostring(why))
fake.omp_session(pinned, { { type = "session", id = id }, fake.omp_reply("Pinned.", 0.01) })
f = read(r4)
assert(f ~= nil and f.session_file == pinned and f.session_id == id and f.last_message == "Pinned.", "pinned file: " .. tostring(f and f.session_file))
f = read(session_tail.reader(dir4))
assert(f ~= nil and f.session_file == sibling, "unpinned: the newest file")
print("PASS the reader opens the file named for the run's session id")

-- ---------- through the runner ----------
runner.load()
fake.advance(1000)

local function launch(name)
	local job = jobs.create({ name = name, prompt = "x", when = "manual", cwd = "/home/u/proj" }, "do it", "user", os.time())
	local ok, err = runner.run_now(job.id)
	assert(ok, "run_now: " .. tostring(err))
	local run
	assert(fake.run_until(function()
		for _, each in ipairs(runner.inflight()) do
			if each.job_id == job.id and each.state ~= "launching" and each.block ~= nil then
				run = each
			end
		end
		return run ~= nil
	end, 30000, 500), name .. " launched")
	local calls = fake.calls_of("new")
	return job, run, calls[#calls]
end

-- 5. omp 18.9.1: no --session-id, nothing pinned
local _, old_run, old_argv = launch("old-omp")
assert(table.find(old_argv, "--session-id") == nil, "no --session-id on omp 18.9.1: " .. fake.join(old_argv))
assert(old_run.session_pinned == nil, "nothing pinned")
print("PASS omp " .. fake.OMP_OLD .. " gets no --session-id")

-- 6. omp 19.9.0: a fresh v4 id per run, recorded on the run; the reader reads that file, not a newer sibling
fake.set_omp_version(fake.OMP_NEW)
bins.invalidate()
fake.hooks.new = function(info)
	local k = table.find(info.cmd, "--session-id")
	if k ~= nil and info.session_dir ~= nil then
		local sid = info.cmd[k + 1]
		local first = fake.omp_reply("Working on it.", 0.01, { { "c1", "bash", { command = "git push" } } })
		first.message.model = "claude-sonnet-5-6"
		fake.omp_session(info.session_dir .. "/2026-10-12T15-00-05-000Z_" .. sid .. ".jsonl", { { type = "session", id = sid }, fake.omp_user("go"), first })
		fake.omp_session(info.session_dir .. "/2026-10-12T15-09-00-000Z_sibling.jsonl", { { type = "session", id = "sibling" }, fake.omp_reply("Sibling.", 0.5) })
	end
end
local _, run, argv = launch("new-omp")
fake.hooks.new = nil
local k = table.find(argv, "--session-id")
assert(k ~= nil and table.find(argv, "--session-id", k + 1) == nil, "one --session-id: " .. fake.join(argv))
local sid = argv[k + 1]
assert(sid:match("^%x%x%x%x%x%x%x%x%-%x%x%x%x%-4%x%x%x%-[89ab]%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$") ~= nil and sid == sid:lower(), "a lowercase v4 uuid: " .. sid)
assert(run.session_id == sid and run.session_pinned == true, "recorded on the run")
print("PASS omp " .. fake.OMP_NEW .. " gets --session-id <uuid>, recorded on the run")

-- reopening the chat never passes it: omp refuses it next to --resume
assert(table.find(launcher.resume_args(run, bins.get()), "--session-id") == nil, "resume_args has no --session-id")
local file = "/d/" .. run.run_dir .. "/session/2026-10-12T15-00-05-000Z_" .. sid .. ".jsonl"
local cmd = reopen.command({ agent = "omp", session = file, how = "resume", command = "omp", pane = 1, cwd = "/home/u/proj", shell = "/bin/zsh" })
assert(cmd ~= nil and cmd:find("--session-id", 1, true) == nil, "reopen command has no --session-id: " .. tostring(cmd))
print("PASS a reopened chat gets no --session-id")

local facts_token = runner.subscribe(function() end)
fake.advance(18000)
local live = runner.live(run.run_id)
assert(live ~= nil and live.last_message == "Working on it.", "read the pinned file: " .. tostring(live and live.last_message))
assert(run.model == "claude-sonnet-5-6", "model on the run: " .. tostring(run.model))
assert(run.session_file == nil or run.session_file == file, "never the sibling: " .. tostring(run.session_file))
print("PASS the runner reads the file named for the run's id")
runner.unsubscribe(facts_token)

-- 7. the run carries what it waits for, and drops it once answered
fake.omp_append(file, {
	fake.omp_custom("tool_execution_start", { toolCallId = "c1", toolName = "bash", startedAt = "2026-10-12T15:00:20.000Z", args = { command = "git push" } }),
	fake.omp_custom("tool_approval_requested", { toolCallId = "c1", toolName = "bash", approvalMode = "write", requestedAt = "2026-10-12T15:00:21.000Z" }),
})
fake.advance(18000)
assert(type(run.wait) == "table" and run.wait.kind == "approval" and run.wait.tool == "bash" and run.wait.detail == "git push", "run.wait set")
assert(type(run.wait.since) == "number", "since is a number")
print("run waits: " .. session_tail.wait_text(run.wait))
fake.omp_append(file, {
	fake.omp_custom("tool_approval_resolved", { toolCallId = "c1", toolName = "bash", approved = true, by = "local", resolvedAt = "2026-10-12T15:00:40.000Z" }),
})
fake.advance(18000)
assert(run.wait == nil, "cleared once resolved")
print("PASS the run carries its wait and drops it once answered")

-- 8. the manager's needs-you row says what the run waits for
local L = __mods.mgr_live
local job = jobs.create({ name = "row-job", prompt = "x", when = "manual", cwd = "/home/u/proj" }, "do it", "user", os.time())
local function task_of(wait, last)
	local row_run = { run_id = "r_row", job_id = job.id, state = "needs_input", state_since = os.time() - 60, wait = wait, last_message = last }
	local node = L.agent_row({ sec = "needs", key = "r_row", id = "r_row", kind = "run", job = job, run = row_run }, os.time(), 3, false)
	-- the question is the row's wrapped second line, not its one-line task
	assert(node.p.task == nil and node.p.model == nil, "a needs-you row keeps its line for the question")
	local q = node.c[1]
	assert(q.p.role == "tas.needs-you-question" and q.p.lines == 2, "the question wraps to two lines")
	return q.c[1].t
end
print("row: " .. tostring(task_of({ kind = "approval", tool = "bash", detail = "git push origin main", since = os.time() - 60 })))
print("row: " .. tostring(task_of({ kind = "approval", tool = "edit", since = os.time() - 60 })))
print("row: " .. tostring(task_of({ kind = "question", tool = "ask", detail = "Which branch should I deploy?", since = os.time() - 60 })))
print("row: " .. tostring(task_of({ kind = "question", tool = "ask", since = os.time() - 60 })))
print("row: " .. tostring(task_of(nil, "Done for now.")))
print("PASS the needs-you row shows the approval or the question")

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
