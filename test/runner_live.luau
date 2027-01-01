-- runner.live(run_id): tail-driven live detail (tool in progress, counts, cost), the state from the daemon's event
-- stream, change-only notifications, and nil once the run leaves flight.
local jobs, runner, ledger = __mods.jobs, __mods.runner, __mods.ledger

fake.dirs["/home/u/proj"] = true
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))
runner.load()
fake.advance(1000)

-- the run pane's state as Tern reports it (status_changed), then `secs` of time
local function hold(block, state, secs)
	fake.set_status(block, state)
	fake.advance(secs * 1000)
end
local function jsonl(lines)
	local out = {}
	for _, l in ipairs(lines) do
		out[#out + 1] = tern.json.encode(l)
	end
	return table.concat(out, "\n") .. "\n"
end
local function call(id, name, args, cost)
	return { type = "message", message = { role = "assistant", content = { { type = "toolCall", id = id, name = name, arguments = args } }, usage = { cost = { total = cost } } } }
end
local function result(id, name)
	return { type = "message", message = { role = "toolResult", toolCallId = id, toolName = name, content = { { type = "text", text = "ok" } } } }
end
local head = { type = "session", id = "sess0001", cwd = "/home/u/proj" }
local function say(text, cost)
	return { type = "message", message = { role = "assistant", content = { { type = "text", text = text } }, usage = { cost = { total = cost } } } }
end

local job = jobs.create({ name = "live-job", prompt = "x", when = "manual", cwd = "/home/u/proj" }, "do it", "user", os.time())
local ok, why = runner.run_now(job.id)
assert(ok, "run_now: " .. tostring(why))
local run
assert(fake.run_until(function()
	run = runner.inflight()[1]
	return run ~= nil and run.state == "running"
end, 30000, 500), "run reached running")
local file = "/d/runs/" .. job.id .. "/" .. run.run_id .. "/session/2026-10-12T10-00-05-000Z_sess0001.jsonl"

local notified = 0
local token = runner.subscribe(function()
	notified += 1
end)

-- 1. before any session file: a Live record from what is known, no counts
local live = runner.live(run.run_id)
assert(live ~= nil and live.tools == nil and live.tool == nil and live.cost == nil, "bare live before any tail")
assert(runner.live("r_nope") == nil, "unknown run has no live")
print("PASS live exists without a session file, no counts")

-- 2. a tool call in progress is reported with its detail
fake.write(file, jsonl({
	head,
	{ type = "message", message = { role = "user", content = { { type = "text", text = "go" } } } },
	call("c1", "bash", { command = "echo   hello\nworld" }, 0.01),
}))
fake.advance(16000)
live = runner.live(run.run_id)
assert(live ~= nil and live.tools == 1 and live.requests == 1, "counts: " .. tostring(live and live.tools) .. "/" .. tostring(live and live.requests))
assert(math.abs(live.cost - 0.01) < 1e-9, "cost")
assert(live.tool ~= nil and live.tool.name == "bash" and live.tool.detail == "echo hello world", "tool in progress: " .. tostring(live.tool and live.tool.detail))
local since1 = live.tool.since
assert(type(since1) == "number", "tool.since set")
assert(notified >= 1, "subscribers notified when Live changed")
print("PASS tool in progress with single-line detail; cost/tools/requests")

-- 3. unchanged tail => same Live, no notification, since kept
fake.advance(1000)
local n0 = notified
fake.advance(16000)
live = runner.live(run.run_id)
assert(live.tool ~= nil and live.tool.since == since1, "since kept while the same call stays in progress")
assert(notified == n0, "no notification when Live content is unchanged, got " .. (notified - n0))
print("PASS unchanged tail keeps since, no notification")

-- 4. toolResult clears the tool; a new call (read) replaces it with its own since
fake.write(file, jsonl({
	head,
	call("c1", "bash", { command = "echo hello" }, 0.01),
	result("c1", "bash"),
	call("c2", "read", { path = "/home/u/proj/README.md", limit = "50" }, 0.02),
}))
local n1 = notified
fake.advance(16000)
live = runner.live(run.run_id)
assert(live.tools == 2 and live.requests == 2, "counts after second call")
assert(live.tool ~= nil and live.tool.name == "read" and live.tool.detail == "/home/u/proj/README.md", "read detail is the path")
assert(live.tool.since >= since1, "new call has its own since")
assert(notified > n1, "notified on tool change")
fake.write(file, jsonl({
	head,
	call("c1", "bash", { command = "echo hello" }, 0.01),
	result("c1", "bash"),
	call("c2", "read", { path = "/home/u/proj/README.md" }, 0.02),
	result("c2", "read"),
}))
fake.advance(16000)
live = runner.live(run.run_id)
assert(live.tool == nil, "tool cleared after its toolResult")
assert(live.tools == 2 and math.abs(live.cost - 0.03) < 1e-9, "totals retained")
print("PASS tool replaced then cleared after toolResult")

-- 5. the stream's state flows into Live; a state change refreshes the tail immediately
hold(run.block, "working", 3)
live = runner.live(run.run_id)
assert(live.obs == "working", "state in live: " .. tostring(live.obs))
fake.write(file, jsonl({
	head,
	call("c1", "grep", { pattern = "TODO", path = "src" }, 0.01),
	result("c1", "grep"),
	call("c2", "grep", { pattern = "FIXME" }, 0.01),
	result("c2", "grep"),
	call("c3", "web_search", { query = "luau strict mode" }, 0.01),
}))
local calls0 = #fake.calls_of("tail")
hold(run.block, "waiting_input", 3)
assert(#fake.calls_of("tail") > calls0, "obs state change triggered a tail now")
live = runner.live(run.run_id)
assert(live.obs == "waiting_input" and live.tools == 3 and live.tool.name == "web_search" and live.tool.detail == "luau strict mode", "refreshed on state change")
print("PASS obs fields and immediate refresh on state change")

-- 6. finish: Live is nil afterwards
fake.write(file, jsonl({ head, call("c1", "bash", { command = "true" }, 0.01), result("c1", "bash"), say("All done.\nRESULT: pong", 0.02) }))
hold(run.block, "working", 3)
hold(run.block, "idle", 12)
local rec = ledger.get(run.run_id)
assert(rec.state == "finished", "finished: " .. tostring(rec.state))
assert(runner.live(run.run_id) == nil, "live is nil after the run finished")
runner.unsubscribe(token)
print("PASS live nil after finish")

-- 7. no manager open: no 15 s re-read; a state change still reads the tail and sets what the run waits for
local job2 = jobs.create({ name = "headless", prompt = "x", when = "manual", cwd = "/home/u/proj" }, "do it", "user", os.time())
assert(runner.run_now(job2.id))
local run2
assert(fake.run_until(function()
	run2 = runner.inflight()[1]
	return run2 ~= nil and run2.state == "running"
end, 30000, 500), "second run reached running")
local file2 = "/d/runs/" .. job2.id .. "/" .. run2.run_id .. "/session/2026-10-12T10-10-00-000Z_sess0002.jsonl"
local head2 = { type = "session", id = "sess0002", cwd = "/home/u/proj" }
local waiting = {
	head2,
	call("c1", "bash", { command = "git push" }, 0.01),
	fake.omp_custom("tool_execution_start", { toolCallId = "c1", toolName = "bash", startedAt = "2026-10-12T15:10:20.000Z", args = { command = "git push" } }),
	fake.omp_custom("tool_approval_requested", { toolCallId = "c1", toolName = "bash", approvalMode = "write", requestedAt = "2026-10-12T15:10:21.000Z" }),
}
fake.write(file2, jsonl(waiting))
hold(run2.block, "working", 3)
local tails = #fake.calls_of("tail")
hold(run2.block, "working", 300)
assert(#fake.calls_of("tail") == tails, "no manager: no periodic reads, got " .. (#fake.calls_of("tail") - tails))
hold(run2.block, "waiting_input", 3)
assert(#fake.calls_of("tail") > tails, "a state change still reads the tail")
assert(type(run2.wait) == "table" and run2.wait.tool == "bash" and run2.wait.detail == "git push", "run.wait set without a manager")
local more = table.clone(waiting)
table.insert(more, fake.omp_custom("tool_approval_resolved", { toolCallId = "c1", toolName = "bash", approved = true, by = "local", resolvedAt = "2026-10-12T15:10:40.000Z" }))
table.insert(more, result("c1", "bash"))
table.insert(more, call("c2", "read", { path = "/home/u/proj/README.md" }, 0.01))
fake.write(file2, jsonl(more))
local token2 = runner.subscribe(function() end)
fake.advance(16000)
assert(runner.live(run2.run_id).tools == 2, "with a manager open the tail is read again")
runner.unsubscribe(token2)
runner.stop(run2.run_id)
fake.advance(5000)
print("PASS no periodic live read without a manager; a state change still reads the tail")

-- 8. no manager open, and the first state heard for the pane is waiting_input (as after a reload): read at once
local job3 = jobs.create({ name = "first-wait", prompt = "x", when = "manual", cwd = "/home/u/proj" }, "do it", "user", os.time())
assert(runner.run_now(job3.id))
local run3
assert(fake.run_until(function()
	run3 = runner.inflight()[1]
	return run3 ~= nil and run3.state == "running"
end, 30000, 500), "third run reached running")
local file3 = "/d/runs/" .. job3.id .. "/" .. run3.run_id .. "/session/2026-10-12T10-20-00-000Z_sess0003.jsonl"
fake.write(file3, jsonl({
	{ type = "session", id = "sess0003", cwd = "/home/u/proj" },
	call("c1", "bash", { command = "git push" }, 0.01),
	fake.omp_custom("tool_execution_start", { toolCallId = "c1", toolName = "bash", startedAt = "2026-10-12T15:20:20.000Z", args = { command = "git push" } }),
	fake.omp_custom("tool_approval_requested", { toolCallId = "c1", toolName = "bash", approvalMode = "write", requestedAt = "2026-10-12T15:20:21.000Z" }),
}))
assert(__mods.run_state.S.rt[run3.run_id].obs == nil, "nothing heard for the pane yet")
local tails3 = #fake.calls_of("tail")
hold(run3.block, "waiting_input", 3)
assert(#fake.calls_of("tail") > tails3, "a first waiting_input reads the tail")
assert(type(run3.wait) == "table" and run3.wait.tool == "bash" and run3.wait.detail == "git push", "run.wait set on the first report")
hold(run3.block, "waiting_input", 9)
assert(run3.state == "needs_input", "needs you after 10 s: " .. tostring(run3.state))
local body
for _, n in ipairs(__mods.notify.pending()) do
	if n.run_id == run3.run_id and n.key == "needs_input" then
		body = n.body
	end
end
assert(body == "Approve bash: git push", "the notice says what it waits for: " .. tostring(body))
runner.stop(run3.run_id)
fake.advance(5000)
print("PASS a first report that a run waits for you reads what it waits for without a manager")

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
