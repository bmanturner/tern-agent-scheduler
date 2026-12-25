-- Raw window samples in, host decisions out: needs_input (+ one OS notification), finished with RESULT:,
-- no_response, unobserved finish from the session tail, and the host deadline.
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

local session_text = nil
fake.hooks.new = function(info)
	if session_text ~= nil and info.session_dir ~= nil then
		fake.write(info.session_dir .. "/2026-10-12T10-00-05-000Z_sess0001.jsonl", session_text)
		session_text = nil
	end
end
local function jsonl(lines)
	local out = {}
	for _, l in ipairs(lines) do
		out[#out + 1] = tern.json.encode(l)
	end
	return table.concat(out, "\n") .. "\n"
end
local function session(final_text, cost)
	return jsonl({
		{ type = "session", id = "sess0001", cwd = "/home/u/proj" },
		{ type = "message", message = { role = "user", content = { { type = "text", text = "go" } } } },
		{ type = "message", message = { role = "assistant", content = { { type = "toolCall", name = "bash", arguments = {} } }, usage = { cost = { total = 0.004 } } } },
		{ type = "message", message = { role = "toolResult", content = { { type = "text", text = "ok" } } } },
		{ type = "message", message = { role = "assistant", content = { { type = "text", text = final_text } }, usage = { cost = { total = cost } } } },
	})
end

local function start_run(job, opts)
	local ok, why = runner.run_now(job.id, opts)
	assert(ok, "run_now: " .. tostring(why))
	local run
	assert(fake.run_until(function()
		run = runner.inflight()[1]
		return run ~= nil and run.state == "running"
	end, 30000, 500), "run reached running")
	return run
end
local function finished(run)
	return ledger.get(run.run_id)
end

local job = jobs.create({ name = "obs-job", prompt = "x", when = "manual", cwd = "/home/u/proj" }, "do it", "user", os.time())

-- 1. waiting_input held >= 10 s => needs_input, one OS notification, none for the return to working
local run = start_run(job)
local osa0 = #fake.calls_of("osascript")
hold(run.block, "working", "", 3)
hold(run.block, "waiting_input", "", 6)
assert(run.state == "running", "not needs_input before the hold elapsed")
hold(run.block, "waiting_input", "", 9)
assert(run.state == "needs_input", "needs_input after 10 s held, state: " .. run.state)
assert(#fake.calls_of("osascript") == osa0 + 1, "exactly one OS notification")
local osa = fake.calls_of("osascript")[osa0 + 1]
assert(osa[#osa] == "Agent Scheduler · obs-job" and osa[#osa - 1] == "Waiting for you.", "notification text via argv")
assert(osa[3] == "on run argv" and osa[5]:find("item 1 of argv", 1, true), "argv-passing osascript form")
hold(run.block, "waiting_input", "", 6)
assert(#fake.calls_of("osascript") == osa0 + 1, "no repeat notification")
hold(run.block, "working", "", 3)
assert(run.state == "running", "working sample returns to running")
print("PASS needs_input after 10 s hold, one notification")

-- 2. working then idle held >= 6 s with a RESULT: line => finished, summary pong, cost from the tail
session_text = nil
hold(run.block, "idle", "RESULT: pong\n2.1s · 8 tok · $0.01 this turn", 3)
assert(run.state == "running", "idle must hold FINISH_CONFIRM_S")
fake.write((function()
	local dir = "/d/runs/" .. job.id .. "/" .. run.run_id .. "/session"
	return dir .. "/2026-10-12T10-00-05-000Z_sess0001.jsonl"
end)(), session("All done.\nRESULT: pong", 0.0123))
hold(run.block, "idle", "RESULT: pong\n2.1s · 8 tok · $0.01 this turn", 9)
local rec = finished(run)
assert(rec.state == "finished" and rec.reason_code == "ok", "finished/ok: " .. tostring(rec.state) .. "/" .. tostring(rec.reason_code))
assert(rec.summary == "pong", "summary from the RESULT: line: " .. tostring(rec.summary))
assert(math.abs(rec.cost - 0.0163) < 1e-9, "cost summed from the session JSONL: " .. tostring(rec.cost))
assert(rec.session_file:find("sess0001.jsonl", 1, true) and rec.session_id == "sess0001", "session file and id")
assert(rec.observed == true, "observed")
assert(#fake.calls_of("osascript") == osa0 + 1, "success never notifies")
assert(#runner.inflight() == 0, "run left the in-flight list")
local st = jobs.state(job.id)
assert(st.last_run.state == "finished" and st.failure_streak == 0, "job state updated")
print("PASS idle held 6 s with RESULT: pong => finished")

-- 3. no working sample within 180 s => failed/no_response
local run3 = start_run(job)
send(run3.block, "idle", "")
fake.advance(2500)
assert(run3.observed == true, "observed by a window")
hold(run3.block, "idle", "", 168)
assert(run3.state == "running", "still waiting before 180 s")
hold(run3.block, "idle", "", 21)
local rec3 = finished(run3)
assert(rec3.state == "failed" and rec3.reason_code == "no_response", "no_response: " .. tostring(rec3.state) .. "/" .. tostring(rec3.reason_code))
assert(rec3.reason == "Couldn't start: the prompt wasn't delivered.", "reason sentence")
assert(#fake.calls_of("osascript") == osa0 + 2, "failure notifies once")
assert(jobs.state(job.id).failure_streak == 1, "streak counts the failure")
print("PASS no working sample in 180 s => failed/no_response")

-- 4. no window: the session tail shows a completed turn that stopped growing => finished (unobserved)
session_text = session("Checked everything.\nRESULT: ok", 0.02)
local run4 = start_run(job)
fake.advance(120000)
local rec4 = finished(run4)
assert(rec4.state == "finished" and rec4.reason_code == "ok_unobserved", "unobserved finish: " .. tostring(rec4.state) .. "/" .. tostring(rec4.reason_code))
assert(rec4.summary == "ok" and rec4.observed == false, "summary from the tail")
assert(jobs.state(job.id).failure_streak == 0, "success resets the streak")
print("PASS unobserved finish from the session tail")

-- 5. RESULT: FAILED - ... => failed/agent_failed
session_text = session("Could not log in.\nRESULT: FAILED - credentials expired", 0.01)
local run5 = start_run(job)
hold(run5.block, "working", "", 3)
hold(run5.block, "idle", "RESULT: FAILED - credentials expired", 9)
local rec5 = finished(run5)
assert(rec5.state == "failed" and rec5.reason_code == "agent_failed" and rec5.detail == "credentials expired", "agent_failed: " .. tostring(rec5.state) .. "/" .. tostring(rec5.reason_code))
print("PASS RESULT: FAILED => failed/agent_failed")

-- 6. the host deadline: omp does not exit at --max-time, so max_runtime + grace closes the run
local slow = jobs.create({ name = "slow-job", prompt = "x", when = "manual", cwd = "/home/u/proj", max_runtime_s = 300 }, "slow", "user", os.time())
local run6 = start_run(slow)
local closes0 = #fake.calls_of("close")
hold(run6.block, "working", "", 3)
fake.advance(330000)
assert(run6.state == "running", "alive inside max_runtime + grace")
hold(run6.block, "working", "", 45)
local rec6 = finished(run6)
assert(rec6.state == "timed_out" and rec6.reason_code == "max_runtime", "timed_out: " .. tostring(rec6.state) .. "/" .. tostring(rec6.reason_code))
assert(rec6.close_requested == true and #fake.calls_of("close") == closes0 + 1, "pane closed by the host")
print("PASS host deadline => timed_out/max_runtime, pane closed")

-- 6b. a model call that failed right at the deadline is not a success. After a sleep, omp's own --max-time
-- aborts the request ("Deadline exceeded") just as the host deadline comes due; the session then shows a
-- complete turn with a failure reason.
local working_lines = {
	{ type = "session", id = "sess0001", cwd = "/home/u/proj" },
	{ type = "message", message = { role = "user", content = { { type = "text", text = "go" } } } },
	{ type = "message", message = { role = "assistant", content = { { type = "toolCall", id = "t1", name = "bash", arguments = {} } }, usage = { cost = { total = 0.004 } } } },
}
local sess_dir
local hook_new = fake.hooks.new
fake.hooks.new = function(info)
	sess_dir = info.session_dir
	hook_new(info)
end
session_text = jsonl(working_lines)
local slow2 = jobs.create({ name = "slow-abort", prompt = "x", when = "manual", cwd = "/home/u/proj", max_runtime_s = 300 }, "slow", "user", os.time())
local run6b = start_run(slow2)
fake.hooks.new = hook_new
hold(run6b.block, "working", "", 3)
fake.advance(330000)
assert(run6b.state == "running", "still running before the abort")
table.insert(working_lines, { type = "message", message = { role = "toolResult", toolCallId = "t1", content = { { type = "text", text = "ok" } } } })
table.insert(working_lines, { type = "message", message = { role = "assistant", content = {}, stopReason = "aborted", errorMessage = "Deadline exceeded", usage = { cost = { total = 0 } } } })
fake.write(sess_dir .. "/2026-10-12T10-00-05-000Z_sess0001.jsonl", jsonl(working_lines))
hold(run6b.block, "working", "", 45)
local rec6b = finished(run6b)
assert(rec6b.state == "timed_out" and rec6b.reason_code == "max_runtime", "model error at the deadline: " .. tostring(rec6b.state) .. "/" .. tostring(rec6b.reason_code))
assert(rec6b.detail == "Deadline exceeded", "failure reason kept: " .. tostring(rec6b.detail))
assert(jobs.state(slow2.id).failure_streak == 1, "counts as a failure")
print("PASS model error at the host deadline => timed_out/max_runtime")

-- 7. stop
local run7 = start_run(job)
assert(runner.stop(run7.run_id) == true, "stop")
fake.advance(1000)
local rec7 = finished(run7)
assert(rec7.state == "cancelled" and rec7.reason_code == "user_stop" and rec7.close_requested == true, "cancelled/user_stop")
print("PASS stop => cancelled/user_stop")

-- 8. the pane vanishing without our close => cancelled/closed_by_user
local run8 = start_run(job)
fake.remove_block(tonumber(run8.block))
fake.advance(40000)
local rec8 = finished(run8)
assert(rec8.state == "cancelled" and rec8.reason_code == "closed_by_user", "closed by user: " .. tostring(rec8.state) .. "/" .. tostring(rec8.reason_code))
print("PASS pane closed by the user => cancelled/closed_by_user")

-- 8b. session_ended re-reads Tern's state at once instead of waiting for the next slow tick
local run8b = start_run(job)
local ls0 = #fake.calls_of("inspect")
assert(fake.run_until(function() return #fake.calls_of("inspect") > ls0 end, 20000, 500), "a slow tick ran")
fake.remove_block(tonumber(run8b.block))
fake.intent("1760000000001-testwin01-0001", { format = 1, kind = "session_ended" })
fake.advance(2500)
local rec8b = finished(run8b)
assert(rec8b.state == "cancelled" and rec8b.reason_code == "closed_by_user", "session_ended: " .. tostring(rec8b.state) .. "/" .. tostring(rec8b.reason_code))
print("PASS session_ended re-reads Tern's state at once")

-- 9. finished-pane cap: keep at most settings.max_finished_panes finished run panes, oldest first,
-- once their sessions have been quiet for PANE_QUIET_S
local function our_blocks()
	local n = 0
	for _, blk in pairs(fake.blocks) do
		if blk.command:find("/runs/", 1, true) then
			n += 1
		end
	end
	return n
end
assert(our_blocks() == 4, "four finished panes kept before the cap bites, got " .. our_blocks())
fake.advance(1800000)
jobs.set_settings({ max_finished_panes = 2 })
runner.changed()
fake.advance(40000)
assert(our_blocks() == 2, "closed down to the cap, got " .. our_blocks())
assert(finished(run).pane_closed_at ~= nil and finished(run).close_requested == true, "oldest pane closed by the host")
assert(finished(run5).pane_closed_at == nil, "newest finished pane kept")
assert(finished(run).state == "finished" and finished(run).summary == "pong", "closing a pane keeps the run record")
print("PASS finished-pane cap closes the oldest panes")

local function send_finished(block, result, last_message)
	seq += 1
	fake.intent(string.format("%013d-testwin01-%04d", 1760000000000 + seq, seq), {
		format = 1, kind = "obs", block = block, state = "idle", last_message = last_message, finished = result, seen_at = os.time(),
	})
end

-- 10. agent_finished "done" finishes the run on the next pump, without the 6 s idle hold
local run10 = start_run(job)
hold(run10.block, "working", "", 3)
send_finished(run10.block, "done", "RESULT: quick")
fake.advance(2500)
local rec10 = finished(run10)
assert(rec10.state == "finished" and rec10.reason_code == "ok", "done => finished/ok: " .. tostring(rec10.state) .. "/" .. tostring(rec10.reason_code))
assert(rec10.summary == "quick", "summary from the finished sample: " .. tostring(rec10.summary))
print("PASS agent_finished done => finished without the idle hold")

-- 11. agent_finished "failed" fails the run even when its last message reports no failure
local run11 = start_run(job)
hold(run11.block, "working", "", 3)
send_finished(run11.block, "failed", "Working on it")
fake.advance(2500)
local rec11 = finished(run11)
assert(rec11.state == "failed" and rec11.reason_code == "agent_failed", "failed => failed/agent_failed: " .. tostring(rec11.state) .. "/" .. tostring(rec11.reason_code))
assert(rec11.reason == "The agent reported it couldn't finish.", "reason sentence: " .. tostring(rec11.reason))
print("PASS agent_finished failed => failed/agent_failed")

-- 12. an unknown `finished` value is a plain sample: idle must still hold FINISH_CONFIRM_S
local run12 = start_run(job)
hold(run12.block, "working", "", 3)
send_finished(run12.block, "exited", "RESULT: later")
fake.advance(2500)
assert(run12.state == "running", "unknown finished value does not end the run")
hold(run12.block, "idle", "RESULT: later", 9)
assert(finished(run12).state == "finished", "idle hold still finishes it")
print("PASS unknown finished value waits for the idle hold")

-- 13. nobody watching: a model error omp may retry, or a message that may start another turn, needs a longer quiet
-- spell than an answer; anything omp writes restarts it.
do
	local entries, file
	local function add(e)
		table.insert(entries, e)
		fake.write(file, jsonl(entries))
	end
	local function unwatched(name)
		entries = { { type = "session", id = "sess0001", cwd = "/home/u/proj" } }
		session_text = jsonl(entries)
		local r = start_run(jobs.create({ name = name, prompt = "x", when = "manual", cwd = "/home/u/proj" }, "do it", "user", os.time()))
		file = "/d/" .. r.run_dir .. "/session/2026-10-12T10-00-05-000Z_sess0001.jsonl"
		return r
	end
	local function answer(text)
		return { type = "message", message = { role = "assistant", content = { { type = "text", text = text } } } }
	end
	local failed = { type = "message", message = { role = "assistant", content = {}, stopReason = "error", errorMessage = "429 Too Many Requests" } }

	local r = unwatched("retries")
	add(failed)
	fake.advance(100000)
	assert(r.state == "running", "a retry may take over a minute: " .. r.state)
	add(failed)
	fake.advance(150000)
	assert(r.state == "running", "a second, identical error starts the wait over: " .. r.state)
	add(answer("RESULT: recovered"))
	fake.advance(100000)
	assert(finished(r).state == "finished" and finished(r).summary == "recovered", "the retry's answer is the outcome")

	r = unwatched("gives-up")
	add(failed)
	fake.advance(240000)
	assert(finished(r).state == "failed" and finished(r).detail == "429 Too Many Requests", "an error nothing follows still fails the run")

	r = unwatched("woken")
	add(answer("Waiting for the background job."))
	add({ type = "custom_message", customType = "async-result", content = "done" })
	fake.advance(100000)
	assert(r.state == "running", "the message may start another turn: " .. r.state)
	fake.advance(140000)
	assert(finished(r).state == "finished", "nothing came of it")

	r = unwatched("busy-file")
	add(answer("RESULT: ok"))
	for _ = 1, 6 do
		fake.advance(10000)
		add({ type = "model_usage" })
	end
	assert(r.state == "running", "the file still grows: " .. r.state)
	fake.advance(100000)
	assert(finished(r).state == "finished", "quiet: finished")

	-- omp can review its own answer and go on well after it
	r = unwatched("late-turn")
	fake.advance(30000)
	add(answer("RESULT: first"))
	fake.advance(40000)
	add({ type = "custom_message", customType = "advisor", content = "check the tests" })
	fake.advance(20000)
	add(answer("RESULT: second"))
	fake.advance(100000)
	assert(finished(r).state == "finished" and finished(r).summary == "second", "the later answer is the outcome: " .. tostring(finished(r).summary))
end
print("PASS unobserved runs wait out retries and follow-up turns")

-- 14. nobody watching: a message from the user after the answer ends the run with that answer.
do
	local entries, file
	local function add(role, text, extra)
		local m = { role = role, content = { { type = "text", text = text } }, timestamp = fake.wall() * 1000 }
		for k, v in pairs(extra or {}) do
			m[k] = v
		end
		table.insert(entries, { type = "message", message = m })
		fake.write(file, jsonl(entries))
		return fake.wall()
	end
	local function unwatched(name)
		entries = { { type = "session", id = "sess0001", cwd = "/home/u/proj" } }
		session_text = jsonl(entries)
		local r = start_run(jobs.create({ name = name, prompt = "x", when = "manual", cwd = "/home/u/proj" }, "do it", "user", os.time()))
		file = "/d/" .. r.run_dir .. "/session/2026-10-12T10-00-05-000Z_sess0001.jsonl"
		add("user", "do it", { attribution = "user" }) -- the launch prompt
		return r
	end
	local r = unwatched("user-replies")
	fake.advance(30000)
	local answered = add("assistant", "RESULT: FAILED - x", { usage = { cost = { total = 0.5 } } })
	fake.advance(30000)
	assert(r.state == "running", "the launch prompt is not a reply")
	add("user", "try again", { attribution = "user" })
	add("assistant", "RESULT: ok", { usage = { cost = { total = 2 } } })
	fake.advance(20000)
	local rec = finished(r)
	assert(rec.state == "failed" and rec.summary == "x" and rec.cost == 0.5, "the run's own answer counts: " .. rec.state .. "/" .. tostring(rec.summary))
	assert(rec.ended == answered, "ended with its answer")

	r = unwatched("steered")
	fake.advance(30000)
	add("assistant", "RESULT: first")
	table.insert(entries, { type = "custom_message", customType = "advisor", content = "check" })
	add("user", "go on", { attribution = "agent" }) -- omp's own
	fake.advance(20000)
	assert(r.state == "running", "omp's own message is not a reply: " .. r.state)
	add("assistant", "RESULT: second")
	fake.advance(100000)
	assert(finished(r).summary == "second", "the later answer is the outcome: " .. tostring(finished(r).summary))

	-- interrupted in the middle of a sentence, then told how to go on: still the run
	r = unwatched("interrupted")
	fake.advance(30000)
	add("assistant", "I will start with", { stopReason = "aborted" })
	add("user", "use the other branch", { attribution = "user" })
	add("assistant", "", { content = { { type = "toolCall", id = "t1", name = "bash" } }, stopReason = "toolUse" })
	fake.advance(100000)
	assert(r.state == "running", "an interrupted answer is not the outcome: " .. r.state)
	add("toolResult", "ok", { toolCallId = "t1" })
	add("assistant", "RESULT: done")
	fake.advance(100000)
	assert(finished(r).state == "finished" and finished(r).summary == "done", "the later answer is: " .. tostring(finished(r).summary))
end
print("PASS a reply from the user ends an unobserved run")

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
