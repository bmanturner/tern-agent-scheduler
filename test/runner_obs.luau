-- States from the daemon's event stream in, host decisions out: needs_input (+ one banner), finished with RESULT:,
-- no_response, unobserved finish from the session tail, the host deadline, closes and exits.
local jobs, runner, ledger = __mods.jobs, __mods.runner, __mods.ledger

fake.dirs["/home/u/proj"] = true
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))
runner.load()
fake.advance(1000)

-- the run pane's state as Tern reports it (status_changed), then `secs` of time
local function hold(block, state, secs, outcome)
	fake.set_status(block, state, outcome)
	fake.advance(secs * 1000)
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

-- 1. waiting_input held >= 10 s => needs_input, one banner, none for the return to working
local run = start_run(job)
local banners0 = fake.banners()
hold(run.block, "working", 3)
hold(run.block, "waiting_input", 6)
assert(run.state == "running", "not needs_input before the hold elapsed")
fake.advance(9000)
assert(run.state == "needs_input", "needs_input after 10 s held, state: " .. run.state)
assert(fake.banners() == banners0 + 1, "exactly one banner")
fake.advance(6000)
assert(fake.banners() == banners0 + 1, "no repeat banner")
hold(run.block, "working", 3)
assert(run.state == "running", "working returns to running")
print("PASS needs_input after 10 s hold, one notification")

-- 2. working then idle held >= 6 s, with RESULT: in the session => finished, summary pong, cost from the tail
hold(run.block, "idle", 3)
assert(run.state == "running", "idle must hold FINISH_CONFIRM_S")
fake.write((function()
	local dir = "/d/runs/" .. job.id .. "/" .. run.run_id .. "/session"
	return dir .. "/2026-10-12T10-00-05-000Z_sess0001.jsonl"
end)(), session("All done.\nRESULT: pong", 0.0123))
fake.advance(9000)
local rec = finished(run)
assert(rec.state == "finished" and rec.reason_code == "ok", "finished/ok: " .. tostring(rec.state) .. "/" .. tostring(rec.reason_code))
assert(rec.summary == "pong", "summary from the RESULT: line: " .. tostring(rec.summary))
assert(math.abs(rec.cost - 0.0163) < 1e-9, "cost summed from the session JSONL: " .. tostring(rec.cost))
assert(rec.session_file:find("sess0001.jsonl", 1, true) and rec.session_id == "sess0001", "session file and id")
assert(rec.observed == true, "observed")
assert(fake.banners() == banners0 + 1, "success never notifies")
assert(#runner.inflight() == 0, "run left the in-flight list")
local st = jobs.state(job.id)
assert(st.last_run.state == "finished" and st.failure_streak == 0, "job state updated")
print("PASS idle held 6 s with RESULT: pong => finished")

-- 3. never working within 180 s => failed/no_response
local run3 = start_run(job)
hold(run3.block, "idle", 2.5)
assert(run3.observed == true, "observed through the stream")
fake.advance(168000)
assert(run3.state == "running", "still waiting before 180 s")
fake.advance(21000)
local rec3 = finished(run3)
assert(rec3.state == "failed" and rec3.reason_code == "no_response", "no_response: " .. tostring(rec3.state) .. "/" .. tostring(rec3.reason_code))
assert(rec3.reason == "Couldn't start: the prompt wasn't delivered.", "reason sentence")
assert(jobs.state(job.id).failure_streak == 1, "streak counts the failure")
print("PASS no working sample in 180 s => failed/no_response")

-- 4. omp reports no state: the session tail shows a completed turn that stopped growing => finished (unobserved)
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
hold(run5.block, "working", 3)
hold(run5.block, "idle", 9)
local rec5 = finished(run5)
assert(rec5.state == "failed" and rec5.reason_code == "agent_failed" and rec5.detail == "credentials expired", "agent_failed: " .. tostring(rec5.state) .. "/" .. tostring(rec5.reason_code))
print("PASS RESULT: FAILED => failed/agent_failed")

-- 6. the host deadline: omp does not exit at --max-time, so max_runtime + grace closes the run
local slow = jobs.create({ name = "slow-job", prompt = "x", when = "manual", cwd = "/home/u/proj", max_runtime_s = 300 }, "slow", "user", os.time())
local run6 = start_run(slow)
local closes0 = #fake.calls_of("close")
hold(run6.block, "working", 3)
fake.advance(330000)
assert(run6.state == "running", "alive inside max_runtime + grace")
fake.advance(45000)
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
hold(run6b.block, "working", 3)
fake.advance(330000)
assert(run6b.state == "running", "still running before the abort")
table.insert(working_lines, { type = "message", message = { role = "toolResult", toolCallId = "t1", content = { { type = "text", text = "ok" } } } })
table.insert(working_lines, { type = "message", message = { role = "assistant", content = {}, stopReason = "aborted", errorMessage = "Deadline exceeded", usage = { cost = { total = 0 } } } })
fake.write(sess_dir .. "/2026-10-12T10-00-05-000Z_sess0001.jsonl", jsonl(working_lines))
fake.advance(45000)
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

-- 8. a window closing the pane (pane_closed by a window client) => cancelled/closed_by_user, at once
local run8 = start_run(job)
hold(run8.block, "working", 2)
fake.close_by_window(run8.block, 1)
fake.advance(2500)
local rec8 = finished(run8)
assert(rec8.state == "cancelled" and rec8.reason_code == "closed_by_user", "closed by user: " .. tostring(rec8.state) .. "/" .. tostring(rec8.reason_code))
print("PASS pane closed by the user => cancelled/closed_by_user")

-- 8b. pane_exited from the stream re-reads Tern's state at once instead of waiting for the next inspect
local run8b = start_run(job)
hold(run8b.block, "working", 2)
local inspects = #fake.calls_of("inspect")
fake.exit_block(tonumber(run8b.block), 0) -- Tern reports pane_exited on the stream, not through the host hook here
fake.advance(2500)
assert(#fake.calls_of("inspect") > inspects, "Tern's state re-read")
local rec8b = finished(run8b)
assert(rec8b.state == "finished" and rec8b.reason_code == "ok", "omp exited after working: " .. tostring(rec8b.state) .. "/" .. tostring(rec8b.reason_code))
print("PASS pane_exited from the stream re-reads Tern's state at once")

-- 9. finished-pane cap: keep at most settings.max_finished_panes finished run panes, oldest unfocused first
local function our_blocks()
	local n = 0
	for _, blk in pairs(fake.blocks) do
		if blk.command:find("/runs/", 1, true) then
			n += 1
		end
	end
	return n
end
assert(our_blocks() == 5, "five finished panes kept before the cap bites, got " .. our_blocks())
jobs.set_settings({ max_finished_panes = 2 })
runner.changed()
fake.advance(40000)
assert(our_blocks() == 2, "closed down to the cap, got " .. our_blocks())
assert(finished(run).pane_closed_at ~= nil and finished(run).close_requested == true, "oldest pane closed by the host")
assert(finished(run5).pane_closed_at == nil and finished(run8b).pane_closed_at == nil, "newest finished panes kept")
assert(finished(run).state == "finished" and finished(run).summary == "pong", "closing a pane keeps the run record")
print("PASS finished-pane cap closes the oldest panes")

-- 10. idle with outcome "done" finishes the run on the next pump, without the 6 s idle hold
session_text = session("Quick one.\nRESULT: quick", 0.01)
local run10 = start_run(job)
hold(run10.block, "working", 3)
hold(run10.block, "idle", 2, "done")
local rec10 = finished(run10)
assert(rec10.state == "finished" and rec10.reason_code == "ok", "done => finished/ok: " .. tostring(rec10.state) .. "/" .. tostring(rec10.reason_code))
assert(rec10.summary == "quick", "summary from the session: " .. tostring(rec10.summary))
print("PASS outcome done => finished without the idle hold")

-- 11. outcome "error" fails the run even when its last message reports no failure
session_text = session("Working on it", 0.01)
local run11 = start_run(job)
hold(run11.block, "working", 3)
hold(run11.block, "idle", 2, "error")
local rec11 = finished(run11)
assert(rec11.state == "failed" and rec11.reason_code == "agent_failed", "error => failed/agent_failed: " .. tostring(rec11.state) .. "/" .. tostring(rec11.reason_code))
assert(rec11.reason == "The agent reported it couldn't finish.", "reason sentence: " .. tostring(rec11.reason))
print("PASS outcome error => failed/agent_failed")

-- 12. an unknown outcome is a plain idle: it must still hold FINISH_CONFIRM_S
session_text = session("RESULT: later", 0.01)
local run12 = start_run(job)
hold(run12.block, "working", 3)
hold(run12.block, "idle", 2.5, "something_new")
assert(run12.state == "running", "unknown outcome does not end the run")
fake.advance(9000)
assert(finished(run12).state == "finished", "idle hold still finishes it")
print("PASS unknown outcome waits for the idle hold")

-- ---------- nobody watching (omp reports no state): the session tail decides, blocks 13-16 ----------
local file
local function add(e)
	fake.omp_append(file, { e })
	return fake.wall()
end
local function iso(t)
	local d = os.date("!*t", t)
	return string.format("%04d-%02d-%02dT%02d:%02d:%02d.000Z", d.year, d.month, d.day, d.hour, d.min, d.sec)
end
local function answer(text, cost)
	local e = fake.omp_reply(text, cost or 0.01)
	e.timestamp = iso(fake.wall())
	return e
end
local function user(text, attribution)
	local e = fake.omp_user(text)
	e.message.attribution = attribution
	return e
end
local function unwatched(name)
	local j = jobs.create({ name = name, prompt = "x", when = "manual", cwd = "/home/u/proj" }, "do it", "user", os.time())
	local r = start_run(j)
	file = "/d/runs/" .. j.id .. "/" .. r.run_id .. "/session/2026-10-12T10-00-05-000Z_sess0001.jsonl"
	fake.omp_session(file, { { type = "session", id = "sess0001", cwd = "/home/u/proj" }, user("do it", "user") })
	fake.advance(25000) -- past the 20 s the tail rule leaves a new run alone
	return r
end
local function failed()
	local e = fake.omp_reply(nil, 0)
	e.message.stopReason, e.message.errorMessage = "error", "429 Too Many Requests"
	return e
end
local function injected(kind)
	return { type = "custom_message", customType = kind, content = "x", display = false }
end
local function interrupted(text)
	local e = fake.omp_reply(text, 0.01)
	e.message.stopReason, e.message.errorMessage = "aborted", "Interrupted by user"
	return e
end

-- 13. nobody watching: a completed answer ends the run after TAIL_QUIET_S of nothing new, not sooner
do
	local r = unwatched("quiet-minute")
	add(answer("RESULT: ok"))
	fake.advance(50000)
	assert(r.state == "running", "omp may still go on within a minute: " .. r.state)
	fake.advance(40000)
	local rec = finished(r)
	assert(rec.state == "finished" and rec.reason_code == "ok_unobserved" and rec.summary == "ok", "ended a minute after the answer: " .. rec.state)

	-- omp reviews its own answer and goes on well after it
	r = unwatched("late-turn")
	add(answer("RESULT: first"))
	fake.advance(40000)
	add({ type = "custom_message", customType = "advisor", content = "check the tests", display = false })
	fake.advance(20000)
	add(answer("RESULT: second"))
	fake.advance(100000)
	assert(finished(r).state == "finished" and finished(r).summary == "second", "the later answer is the outcome: " .. tostring(finished(r).summary))
end
print("PASS an unobserved answer ends the run after a minute of quiet")

-- 14. nobody watching: a failed request omp may retry, or a message injected after the answer, waits TAIL_UNSETTLED_S
do
	local r = unwatched("retries")
	add(failed())
	fake.advance(100000)
	assert(r.state == "running", "omp may retry a failed request: " .. r.state)
	add(failed()) -- the retry failed too: the wait starts over
	fake.advance(150000)
	assert(r.state == "running", "a second error starts the wait over: " .. r.state)
	add(answer("RESULT: recovered"))
	fake.advance(100000)
	assert(finished(r).state == "finished" and finished(r).summary == "recovered", "the retry's answer is the outcome: " .. tostring(finished(r).summary))

	r = unwatched("gives-up")
	add(failed())
	fake.advance(240000)
	local rec = finished(r)
	assert(rec.state == "failed" and rec.reason_code == "agent_failed" and rec.detail == "429 Too Many Requests", "an error nothing follows fails the run: " .. rec.state .. "/" .. tostring(rec.detail))

	r = unwatched("woken")
	add(answer("Waiting for the background job."))
	add(injected("async-result"))
	fake.advance(100000)
	assert(r.state == "running", "the job's result may start another turn: " .. r.state)
	add(answer("RESULT: merged"))
	fake.advance(100000)
	assert(finished(r).summary == "merged", "the turn it started is the outcome: " .. tostring(finished(r).summary))

	r = unwatched("woken-idle")
	add(answer("Waiting for the background job."))
	add(injected("async-result"))
	fake.advance(100000)
	assert(r.state == "running", "still waiting: " .. r.state)
	fake.advance(140000)
	assert(finished(r).state == "finished" and finished(r).summary == "Waiting for the background job.", "nothing came of it: " .. finished(r).state)
end
print("PASS unobserved runs wait out retries and injected messages")

-- 15. nobody watching: an answer cut off with Esc is not the outcome; omp waits for the user, then the run failed
do
	local r = unwatched("esc")
	add(interrupted("I will start with"))
	fake.advance(100000)
	assert(r.state == "running", "the user may still say how to go on: " .. r.state)
	fake.advance(140000)
	local rec = finished(r)
	assert(rec.state == "failed" and rec.reason_code == "agent_failed" and rec.detail == "Interrupted by user", "interrupted: " .. rec.state .. "/" .. tostring(rec.detail))
	assert(rec.summary == "Interrupted by user", "the cut-off text is not the result: " .. tostring(rec.summary))
end
print("PASS an interrupted answer is not the outcome")

-- 16. nobody watching: the user's reply to the answer ends the run with that answer
do
	local r = unwatched("user-replies")
	local answered = add(answer("RESULT: FAILED - x", 0.5))
	fake.advance(5000)
	add(user("try again", "user"))
	add(answer("RESULT: ok", 2))
	fake.advance(20000)
	local rec = finished(r)
	assert(rec.state == "failed" and rec.reason_code == "agent_failed" and rec.summary == "x", "the run's own answer counts: " .. rec.state .. "/" .. tostring(rec.summary))
	assert(math.abs(rec.cost - 0.5) < 1e-9, "its own cost: " .. tostring(rec.cost))
	assert(rec.ended == answered, "ended with its answer: " .. tostring(rec.ended) .. " vs " .. answered)

	r = unwatched("steered")
	add(answer("RESULT: first"))
	add({ type = "custom_message", customType = "advisor", content = "check", display = false })
	add(user("go on", "agent")) -- omp's own
	fake.advance(20000)
	assert(r.state == "running", "omp's own message is not a reply: " .. r.state)
	add(answer("RESULT: second"))
	fake.advance(100000)
	assert(finished(r).summary == "second", "the later answer is the outcome: " .. tostring(finished(r).summary))

	-- interrupted in the middle of a sentence, then told how to go on: still the run
	r = unwatched("interrupted")
	add(interrupted("I will start with"))
	add(user("use the other branch", "user"))
	add(fake.omp_reply(nil, 0.01, { { "t1", "bash" } }))
	fake.advance(100000)
	assert(r.state == "running", "an interrupted answer is not the outcome: " .. r.state)
	add(fake.omp_result("t1", "bash", "ok"))
	add(answer("RESULT: done"))
	fake.advance(100000)
	assert(finished(r).state == "finished" and finished(r).summary == "done", "the later answer is: " .. tostring(finished(r).summary))
end
print("PASS a reply from the user ends an unobserved run")

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
