-- Event triggers (job.on, lib/triggers.luau): validation (shape, unknown keys, the followed job, itself, a loop named,
-- `requires` and the 0.12.3 marker, switching back to a schedule); command matching (glob, outcome, min_ms) and folder
-- scope (below the folder, ~ shown, /private/tmp, anywhere); the 30 s debounce (first event + count); the cooldown;
-- own run panes and a job's own events dropped; agent done/error and the needs-you 60 s rule; "After a job" with
-- reported, chain depth and test runs; paused jobs and Pause all; Only when and the running-jobs limit; trigger.md
-- cleaning and the preamble line; the queue kept in state.json.
local jobs, runner, ledger, validate, triggers, const =
	__mods.jobs, __mods.runner, __mods.ledger, __mods.validate, __mods.triggers, __mods.const

fake.dirs["/home/u/proj"] = true
fake.dirs["/home/u/other"] = true
fake.write(fake.omp_bin, "binary")
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0)) -- Monday
runner.load()
fake.advance(1000)
jobs.set_settings({ welcomed = true })

local function jsonl(lines)
	local out = {}
	for _, l in ipairs(lines) do
		out[#out + 1] = tern.json.encode(l)
	end
	return table.concat(out, "\n") .. "\n"
end
-- A launch writes a session ending with `session_text`; nil leaves the agent working. `test_job`'s run is a test run.
local session_text = nil
local test_job = nil
fake.hooks.new = function(info)
	if test_job ~= nil then
		for _, r in ipairs(runner.inflight()) do
			if r.job_id == test_job then
				r.trigger = "test"
			end
		end
	end
	if session_text ~= nil and info.session_dir ~= nil then
		fake.write(info.session_dir .. "/2026-10-12T10-00-05-000Z_sess0001.jsonl", jsonl({
			{ type = "session", id = "sess0001", cwd = "/home/u/proj" },
			{ type = "message", message = { role = "user", content = { { type = "text", text = "go" } } } },
			{ type = "message", message = { role = "assistant", content = { { type = "text", text = session_text } }, usage = { cost = { total = 0.02 } } } },
		}))
	end
end

local function settle_until(pred, max)
	assert(fake.run_until(pred, max or 400000, 1000), "condition not reached")
end
local function make(name, fields)
	local input = { name = name, prompt = "x", when = "manual", cwd = "/home/u/proj" }
	for k, v in pairs(fields or {}) do
		input[k] = v
	end
	local job, errs = jobs.create(input, "do it", "user", os.time())
	assert(job ~= nil, "create " .. name .. ": " .. tern.json.encode(errs or {}))
	return job
end
local function event_job(name, on, fields)
	local input = { name = name, prompt = "x", on = on, cwd = "/home/u/proj" }
	for k, v in pairs(fields or {}) do
		input[k] = v
	end
	local job, errs = jobs.create(input, "do it", "user", os.time())
	assert(job ~= nil, "create " .. name .. ": " .. tern.json.encode(errs or {}))
	return job
end
local function runs(job)
	return ledger.recent(job.id, 50)
end
local function pending(job)
	return jobs.trigger_queue().pending[job.id]
end
local function cmd(line, status, cwd, extra)
	local ev = { kind = "command", pane = 7, line = line, status = status, took_ms = 1000, cwd = cwd or "/home/u/proj", at = os.time() }
	for k, v in pairs(extra or {}) do
		ev[k] = v
	end
	triggers.event(ev)
end
local function agent(pane, state, cwd)
	triggers.event({ kind = "agent_state", pane = pane, state = state, cwd = cwd or "/home/u/proj", title = "omp: fix it", at = os.time() })
end
local function stop_all()
	for _, r in ipairs(runner.inflight()) do
		runner.stop(r.run_id)
	end
	fake.advance(5000)
end
local function launches()
	return #fake.calls_of("new")
end
local PUMP = const.PUMP_MS + 500

-- ---------- validation ----------
local function ctx(self_id)
	return { jobs = jobs.list(), self_id = self_id, now = os.time(), home = "/home/u", creating = self_id == nil }
end
local function create_errs(on, extra)
	local fields = { name = "draft", prompt = "x", cwd = "/home/u/proj", on = on }
	for k, v in pairs(extra or {}) do
		fields[k] = v
	end
	local ok, errs = validate.job(fields, ctx(nil))
	assert(not ok, "refused: " .. tern.json.encode(on))
	return errs
end
assert(create_errs({ event = "command", pattern = "npm test", bogus = 1 }).on == "Unknown event setting “bogus”.", "unknown key refused")
assert(create_errs({ event = "files" }).on == "Pick the event that starts this job.", "unknown event refused")
assert(create_errs({ event = "command", pattern = "  " })["on.pattern"] == "Enter the command to watch for, e.g. npm test.", "empty pattern refused")
assert(create_errs({ event = "command", pattern = "npm test", cooldown_s = 30 }).on == "Use a cooldown from 1 minute to 24 hours.", "cooldown under 60 s refused")
assert(create_errs({ event = "agent_done", scope = "home" }).on == "Pick where: in the job's folder or anywhere.", "bad scope refused")
assert(create_errs({ event = "agent_done", outcome = "reported" }).on == "Pick which outcome starts this job.", "bad outcome refused")
assert(create_errs({ event = "job" })["on.job"] == "Pick the job it follows.", "event=job needs a job")
assert(create_errs({ event = "job", job = "j_nothere0" })["on.job"] == "Pick the job it follows.", "event=job needs an existing job")
assert(create_errs({ event = "command", pattern = "x" }, { when = "daily 09:00" }).on == "A job runs on a schedule or on an event, not both.", "on and when together refused")
local okn, _, norm = validate.job({ name = "draft", prompt = "x", cwd = "/home/u/proj", on = { event = "command", pattern = "  npm test ", min_ms = 0 } }, ctx(nil))
assert(okn and norm.on.pattern == "npm test" and norm.on.outcome == "failed" and norm.on.scope == "folder" and norm.on.min_ms == nil, "normalized: " .. tern.json.encode(norm and norm.on))
assert(norm.schedule.kind == "event", "an event job's schedule is the event record")
print("PASS validate: the shape of `on`, unknown keys refused, the followed job checked, no `when` needed")

local weekly = make("weekly-report")
local nightly = event_job("nightly-tests", { event = "job", job = weekly.id })
local okl, el = validate.job({ on = { event = "job", job = nightly.id } }, ctx(weekly.id))
assert(not okl and el.on == "That would make a loop: weekly-report → nightly-tests → weekly-report.", "loop named: " .. tern.json.encode(el))
assert(triggers.would_loop(weekly.id, { event = "job", job = nightly.id }) == "weekly-report → nightly-tests → weekly-report", "would_loop names it")
assert(triggers.would_loop(weekly.id, { event = "command", pattern = "x" }) == nil, "no loop without a job")
local _, eu = jobs.update(weekly.id, { on = { event = "job", job = nightly.id } }, nil, os.time())
assert(eu ~= nil and eu.on ~= nil and eu.on:find("loop", 1, true), "jobs.update refuses the loop")
local oks, es = validate.job({ on = { event = "job", job = weekly.id } }, ctx(weekly.id))
assert(not oks and es["on.job"] == "A job can't follow itself.", "itself refused")
print("PASS validate: a job can't follow itself, and a loop is refused with its names")

assert(nightly.schedule.kind == "event" and jobs.state(nightly.id).next_run == nil, "an event job has no due time")
assert(table.find(nightly.requires, "on") ~= nil, "requires lists on: " .. tern.json.encode(nightly.requires))
assert(jobs.describe(nightly) == "After weekly-report fails", "described: " .. jobs.describe(nightly))
fake.settle()
local stored = nil
for _, j in ipairs(tern.json.decode(fake.read("/d/jobs.json")).jobs) do
	if j.id == nightly.id then
		stored = j
	end
end
assert(stored ~= nil and stored.on.job == weekly.id and stored.schedule.kind == "event", "stored with its trigger")
local marked = false
for _, c in ipairs(stored.conditions or {}) do
	marked = marked or c.type == validate.MARKER
end
assert(marked, "stored with the 0.12.3 marker condition")
assert(jobs.get(nightly.id).conditions == nil, "the marker never reaches memory")
assert(validate.stored(stored) == nil, "this version reads it")
local known = validate.KNOWN_FEATURES
validate.KNOWN_FEATURES = { max_cost = true, untrusted_project = true }
assert(validate.stored(stored) == validate.NEWER_JOB, "a version without `on` refuses it")
validate.KNOWN_FEATURES = known
local no_req = table.clone(stored)
no_req.requires = nil
no_req.on = nil
assert(validate.stored(no_req) == "It has no schedule Agent Scheduler can read.", "no schedule: refused too")
local both = table.clone(stored)
both.schedule = { kind = "manual", expr = "", input = "manual" }
assert(validate.stored(both) == "It has both a schedule and an event trigger.", "both refused")
local back = assert(jobs.update(nightly.id, { when = "daily 09:00", on = false }, nil, os.time()))
assert(back.on == nil and back.requires == nil and back.schedule.kind == "cron" and jobs.state(nightly.id).next_run ~= nil, "back to a schedule")
local again = assert(jobs.update(nightly.id, { on = { event = "job", job = weekly.id, outcome = "any" } }, nil, os.time()))
assert(again.schedule.kind == "event" and again.on.outcome == "any" and jobs.state(nightly.id).next_run == nil, "an event trigger again")
local _, ew = jobs.update(nightly.id, { on = false }, nil, os.time())
assert(ew ~= nil and ew.when ~= nil, "clearing `on` needs a schedule")
jobs.delete(nightly.id, os.time())
print("PASS requires lists `on`, the 0.12.3 marker is stored, older versions refuse it, and it switches to a schedule and back")

-- ---------- a command: matching, scope, debounce, trigger.md, cooldown ----------
local tests = event_job("tests-fail", { event = "command", pattern = "npm test*" })
local before = launches()
cmd("npm test -- @secrets.txt \27[31mred", 1)
fake.advance(PUMP)
local p = pending(tests)
assert(p ~= nil and p.count == 1, "first event pending")
cmd("npm test", 0) -- succeeded
cmd("npm test", 1, "/home/u/other") -- another folder
cmd("npm test", 1, "/home/u/projects") -- a sibling with the same prefix
cmd("pytest", 1) -- another command
cmd("npm   test  --watch", 1, "/home/u/proj/sub") -- below the folder, spaces squashed
fake.advance(PUMP)
assert(pending(tests).count == 2, "only the matching event in or below the folder counts: " .. pending(tests).count)
assert(#runs(tests) == 0, "no run during the debounce")
fake.advance(30000)
assert(pending(tests) == nil, "the debounce ended")
local r1 = runs(tests)[1]
assert(#runs(tests) == 1 and r1.trigger == "event", "one event run")
assert(r1.trigger_event.kind == "command" and r1.trigger_event.pane == 7 and r1.trigger_event.count == 2, "first event + count: " .. tern.json.encode(r1.trigger_event))
local text = r1.trigger_event.text
assert(text:find("^`npm test %-%- ＠secrets.txt red` failed$") ~= nil, "the phrase is cleaned: " .. text)
local st = jobs.state(tests.id)
assert(st.last_event.text == text and st.last_event.run_id == r1.run_id, "last_event noted")
settle_until(function()
	return launches() == before + 1
end, 60000)
local argv = fake.calls_of("new")[launches()]
local attached = false
for _, a in ipairs(argv) do
	attached = attached or (a:sub(1, 1) == "@" and a:find("/trigger.md", 1, true) ~= nil)
end
assert(attached, "argv attaches trigger.md: " .. fake.join(argv))
local dir = "/d/runs/" .. tests.id .. "/" .. r1.run_id
local trig = fake.read(dir .. "/trigger.md")
assert(trig:find("was started by an event", 1, true) and trig:find("BEGIN UNTRUSTED DATA", 1, true), "trigger.md fences the event:\n" .. trig)
assert(trig:find("Command: npm test -- ＠secrets.txt red", 1, true) and trig:find("Exit status: 1", 1, true) and trig:find("Duration: 1s", 1, true), "the command's facts:\n" .. trig)
assert(trig:find("Folder: /home/u/proj", 1, true) and trig:find("More events like it in the next 30 seconds: 1", 1, true), "folder and count:\n" .. trig)
assert(not trig:find("@secrets", 1, true) and not trig:find("\27", 1, true), "no mention, no escape")
local pre = fake.read(dir .. "/preamble.md")
assert(pre:find("This run was started by an event; trigger.md describes it.", 1, true) and pre:find("was started by an event, at", 1, true), "the preamble says so:\n" .. pre)
print("PASS a failing command in or below the folder starts one run after 30 s, with the first event and the count")
print("PASS trigger.md describes the event, cleaned and fenced, and the preamble points at it")

cmd("npm test", 1)
fake.advance(PUMP)
assert(pending(tests) == nil and st.last_skipped.why == "cooldown" and st.last_skipped.text == "`npm test` failed", "cooldown skip noted")
assert(#runs(tests) == 1, "nothing in the timeline")
stop_all()
print("PASS events during the cooldown are skipped and noted, not run")

-- ---------- min_ms, anywhere, /private ----------
local slow = event_job("slow-build", { event = "command", pattern = "cargo build", outcome = "any", min_ms = 120000 })
local anywhere = event_job("deploys", { event = "command", pattern = "deploy *", outcome = "finished", scope = "anywhere" })
local tmp = event_job("tmp-tests", { event = "command", pattern = "make", outcome = "any" }, { cwd = "/tmp/w" })
cmd("cargo build", 0, nil, { took_ms = 1000 })
cmd("deploy prod", 1, "/var/x")
cmd("make", 0, "/private/tmp/w/sub")
fake.advance(PUMP)
assert(pending(slow) == nil and pending(anywhere) == nil, "too quick; failed")
assert(pending(tmp) ~= nil, "/private/tmp is /tmp")
cmd("cargo build", 0, nil, { took_ms = 130000 })
cmd("deploy prod", 0, "/var/x")
fake.advance(PUMP)
assert(pending(slow) ~= nil and pending(anywhere) ~= nil, "long enough; anywhere")
for _, j in ipairs({ slow, anywhere, tmp }) do
	jobs.delete(j.id, os.time())
end
fake.advance(32000)
assert(next(jobs.trigger_queue().pending) == nil, "a deleted job's pending event goes")
print("PASS min_ms, anywhere and /private/tmp match as they should")

-- ---------- own run panes ----------
local base = make("base")
local own = event_job("own-cmd", { event = "command", pattern = "own *", outcome = "any", scope = "anywhere" })
assert(runner.run_now(base.id))
settle_until(function()
	local r = runner.inflight()[1]
	return r ~= nil and r.state == "running" and r.block ~= nil
end, 60000)
local block = tonumber(runner.inflight()[1].block)
cmd("own a", 1, nil, { pane = block })
agent(block, "waiting")
fake.advance(PUMP)
assert(pending(own) == nil and jobs.trigger_queue().waits[string.format("%.0f", block)] == nil, "a run's own pane is dropped")
stop_all()
cmd("own b", 1, nil, { pane = block })
fake.advance(PUMP)
assert(pending(own) == nil, "and stays dropped once the run ended")
cmd("own c", 1, nil, { pane = 99 })
fake.advance(PUMP)
assert(pending(own) ~= nil, "another pane counts")
jobs.delete(own.id, os.time())
print("PASS events from the plugin's own run panes are dropped")

-- ---------- agents: done/error, needs you after 60 s ----------
local done = event_job("agent-done", { event = "agent_done" })
local needs = event_job("agent-needs", { event = "agent_needs_you" })
agent(20, "error")
fake.advance(PUMP)
assert(pending(done) == nil, "an error isn't a finish")
agent(20, "done")
fake.advance(PUMP)
assert(pending(done) ~= nil and pending(done).event.text == "an agent finished in ~/proj", "done: " .. tern.json.encode(pending(done)))
assert(pending(needs) == nil, "done isn't needs-you")
agent(21, "waiting")
fake.advance(30000)
assert(pending(needs) == nil, "held for a minute")
agent(21, "working")
fake.advance(40000)
assert(pending(needs) == nil and jobs.trigger_queue().waits["21"] == nil, "it stopped waiting: nothing needed you")
agent(22, "waiting")
agent(22, "waiting") -- a resync repeats it: still the first time counts
fake.advance(58000)
assert(pending(needs) == nil, "not yet a minute")
fake.advance(4000)
assert(pending(needs) ~= nil and pending(needs).event.text == "an agent needs you in ~/proj", "still waiting a minute later: needs you")
fake.advance(32000)
assert(runs(needs)[1] ~= nil and runs(needs)[1].trigger_event.text == "an agent needs you in ~/proj", "the needs-you run")
agent(23, "waiting", "/home/u/other")
fake.advance(65000)
assert(pending(needs) == nil and jobs.state(needs.id).last_skipped == nil, "another folder's agent doesn't count")
stop_all()
jobs.delete(done.id, os.time())
jobs.delete(needs.id, os.time())
print("PASS agent done/error match by outcome; needs-you counts only after a minute still waiting")

-- ---------- after a job: outcomes, chain depth, itself, test runs, paused, Pause all ----------
local up = make("upstream")
local follow = event_job("follower", { event = "job", job = up.id, outcome = "reported", cooldown_s = 60 })
triggers.event({ kind = "job", job_id = up.id, run_id = "r_x_1", outcome = "finished", depth = 0, at = os.time() })
triggers.event({ kind = "job", job_id = up.id, run_id = "r_x_2", outcome = "failed", depth = 0, at = os.time() })
fake.advance(PUMP)
assert(pending(follow) == nil, "a quiet finish and a failure aren't a report")
triggers.event({ kind = "job", job_id = up.id, run_id = "r_x_3", outcome = "reported", depth = 3, at = os.time() })
fake.advance(PUMP)
assert(pending(follow) == nil and jobs.state(follow.id).last_skipped.why == "loop", "chain depth 3 stops")
session_text = "Done.\nRESULT: 3 PRs merged"
assert(runner.run_now(up.id))
settle_until(function()
	return pending(follow) ~= nil
end, 120000)
assert(pending(follow).depth == 1 and pending(follow).event.text == "upstream reported something", "upstream's run reported: " .. tern.json.encode(pending(follow)))
settle_until(function()
	local r = runs(follow)[1]
	return r ~= nil and const.TERMINAL[r.state] == true
end, 120000)
local fr = runs(follow)[1]
assert(fr.trigger == "event" and fr.chain_depth == 1 and fr.trigger_event.kind == "job", "the follower's run carries the depth: " .. tern.json.encode(fr))
local ftrig = fake.read("/d/runs/" .. follow.id .. "/" .. fr.run_id .. "/trigger.md")
assert(ftrig:find("Job: upstream", 1, true) and ftrig:find("Outcome: finished and reported something", 1, true) and ftrig:find("Summary: 3 PRs merged", 1, true), "the job's facts:\n" .. ftrig)
print("PASS after a job: reported means finished and not quiet, the depth passes on and stops at 3")

local selfish = make("selfish")
jobs.get(selfish.id).on = { event = "job", job = selfish.id, outcome = "any" } -- as if a file said so
jobs.get(selfish.id).schedule = { kind = "event", input = "" }
triggers.event({ kind = "job", job_id = selfish.id, run_id = "r_s_1", outcome = "failed", depth = 0, at = os.time() })
fake.advance(PUMP)
assert(pending(selfish) == nil, "a job's own events never trigger it")
jobs.delete(selfish.id, os.time())

fake.advance(61000) -- past the follower's cooldown
local skipped_at = jobs.state(follow.id).last_skipped.at
test_job = up.id
assert(runner.run_now(up.id))
settle_until(function()
	local r = runs(up)[1]
	return r.trigger == "test" and const.TERMINAL[r.state] == true
end, 120000)
test_job = nil
fake.advance(PUMP)
assert(pending(follow) == nil and jobs.state(follow.id).last_skipped.at == skipped_at, "a test run triggers nothing")
print("PASS a job's own events and test runs trigger nothing")

jobs.pause(follow.id, "user")
triggers.event({ kind = "job", job_id = up.id, run_id = "r_x_4", outcome = "reported", depth = 0, at = os.time() })
fake.advance(PUMP)
assert(pending(follow) == nil and jobs.state(follow.id).last_skipped.why == "paused", "a paused job skips")
assert(jobs.resume(follow.id, os.time()))
local paused_at = jobs.state(follow.id).last_skipped.at
jobs.set_paused_all(true)
triggers.event({ kind = "job", job_id = up.id, run_id = "r_x_5", outcome = "reported", depth = 0, at = os.time() })
fake.advance(PUMP)
local ls = jobs.state(follow.id).last_skipped
assert(pending(follow) == nil and ls.why == "paused" and ls.at > paused_at and ls.kind == "job", "Pause all skips")
jobs.set_paused_all(false)
session_text = nil
print("PASS paused jobs and Pause all skip events")

-- ---------- Only when, the running-jobs limit ----------
local gated = event_job("gated", { event = "command", pattern = "deploy-check", outcome = "any" }, { only_when = { window = { days = { 0 }, from = 0, to = 1440 } } })
cmd("deploy-check", 0)
fake.advance(PUMP)
settle_until(function()
	local r = runs(gated)[1]
	return r ~= nil and r.state == "skipped"
end, 60000)
local gst = jobs.state(gated.id)
assert(runs(gated)[1].reason_code == "cond_window" and gst.last_skipped.why == "only_when", "Only when skips: " .. tern.json.encode(gst.last_skipped))
assert(gst.last_event == nil, "a skipped run didn't start: no last event")
cmd("deploy-check", 0)
fake.advance(PUMP)
assert(pending(gated) ~= nil, "and no cooldown holds the next event back")
jobs.delete(gated.id, os.time())
print("PASS Only when applies to event runs, and a skip starts no cooldown")

assert(jobs.set_settings({ max_concurrent = 1 }))
local limited = event_job("limited", { event = "command", pattern = "limit-check", outcome = "any" })
assert(runner.run_now(base.id))
settle_until(function()
	local r = runner.inflight()[1]
	return r ~= nil and r.state == "running"
end, 60000)
local n = launches()
cmd("limit-check", 0)
settle_until(function()
	local r = runs(limited)[1]
	return r ~= nil and r.reason_code == "waiting_cap"
end, 60000)
assert(launches() == n, "the event run waits in the queue")
for _, r in ipairs(runner.inflight()) do
	if r.job_id == base.id then
		runner.stop(r.run_id)
	end
end
settle_until(function()
	return launches() == n + 1
end, 60000)
assert(runs(limited)[1].state == "launching" or runs(limited)[1].state == "running", "then starts")
stop_all()
assert(jobs.set_settings({ max_concurrent = const.MAX_CONCURRENT_DEFAULT }))
print("PASS an event run waits for the running-jobs limit like a scheduled one")

-- ---------- the queue survives a reload ----------
local kept = event_job("kept", { event = "command", pattern = "persist", outcome = "any" })
cmd("persist", 0)
fake.advance(PUMP)
fake.settle()
local saved = tern.json.decode(fake.read("/d/state.json"))
assert(saved.triggers ~= nil and saved.triggers.pending[kept.id] ~= nil, "state.json holds the pending event")
jobs.load(os.time())
assert(jobs.trigger_queue().pending[kept.id] ~= nil and jobs.trigger_queue().pending[kept.id].count == 1, "a reload keeps it")
print("PASS the pending queue is saved in state.json and read back")

assert(#fake.errors == 0, "no errors logged: " .. table.concat(fake.errors, "\n"))
print("PASS no errors logged")
