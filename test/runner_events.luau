-- The daemon's event stream (`tern events`, lib/daemon_events.luau) drives runs with no window attached: needs you,
-- a finished turn within a pump, closes told apart (a window = closed by you, our own close = stopped), a pane that
-- vanished = interrupted, the stream ending (respawn, resync, the session-tail fallback while it is down), leftover
-- `obs` intents from a 0.12 window, a leftover child killed at load, and the child killed at unload.
local jobs, runner, ledger, de = __mods.jobs, __mods.runner, __mods.ledger, __mods.daemon_events

fake.dirs["/home/u/proj"] = true
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))
fake.windows = {} -- the host on its own: no window attached

-- a `tern events` an earlier version left running (an in-place upgrade skips unload)
fake.write("/d/tmp/events.pid", "4242\n")
fake.override.ps = function(argv)
	if argv[3] == "4242" then
		return { status = 0, stdout = fake.tern_bin .. " events --filter status_changed,pane_exited\n", stderr = "", timed_out = false }
	end
	return { status = 1, stdout = "", stderr = "", timed_out = false }
end

runner.load()
fake.advance(3000)

local kills = fake.calls_of("kill")
assert(#kills == 1 and kills[1][1] == "/bin/kill" and kills[1][2] == "4242", "the leftover child is killed: " .. #kills)
assert(fake.events_spawned == 1 and fake.events_child ~= nil, "one events child runs")
local ev_argv = fake.calls_of("events")[1]
assert(ev_argv[1] == fake.tern_bin and ev_argv[3] == "--filter", "the resolved tern binary, filtered")
assert(
	ev_argv[4] == "status_changed,pane_exited,pane_closed,pane_hibernated,pane_woke,client_connected,client_left,cwd_changed,title_changed",
	"filter: " .. tostring(ev_argv[4])
)
assert(fake.read("/d/tmp/events.pid") == string.format("%.0f", fake.events_child.child.pid), "the new child's pid is kept")
assert(de.up() and de.windows_attached() == 0, "stream up, no window attached: " .. tostring(de.windows_attached()))
print("PASS a leftover events child is killed at load, and one child runs")

-- ---------- helpers ----------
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
		{ type = "message", message = { role = "assistant", content = { { type = "text", text = final_text } }, usage = { cost = { total = cost } } } },
	})
end
local function session_file(run, text)
	fake.write("/d/" .. run.run_dir .. "/session/2026-10-12T15-00-00-000Z_sess0001.jsonl", text)
end
local function new_job(name)
	local job = jobs.create({ name = name, prompt = "x", when = "manual", cwd = "/home/u/proj" }, "Do it", "user", os.time())
	assert(job, "job created: " .. name)
	return job
end
local function start(job)
	assert(runner.run_now(job.id))
	local run
	assert(fake.run_until(function()
		run = nil
		for _, r in ipairs(runner.inflight()) do
			if r.job_id == job.id and r.state == "running" then
				run = r
			end
		end
		return run ~= nil
	end, 30000, 500), "running: " .. job.name)
	return run
end
local function rec(run)
	return ledger.get(run.run_id)
end

-- 1. needs you with no window: working, then waiting_input held 10 s => needs_input, notified once
local job = new_job("events-job")
local run = start(job)
local banners0 = fake.banners()
fake.set_status(run.block, "working")
fake.advance(2000)
assert(run.observed == true and run.busy_seen == true, "working heard from the stream")
fake.set_status(run.block, "waiting_input")
fake.advance(6000)
assert(run.state == "running", "not needs_input before the hold")
assert(fake.run_until(function()
	return run.state == "needs_input"
end, 8000, 1000), "needs_input after the hold: " .. run.state)
assert(fake.banners() == banners0 + 1, "one banner with no window: " .. (fake.banners() - banners0))
fake.advance(60000)
assert(run.state == "needs_input" and fake.banners() == banners0 + 1, "still one banner a minute later")
fake.set_status(run.block, "working")
fake.advance(2000)
assert(run.state == "running", "working again => running")
print("PASS needs you with no window: waiting_input held 10 s, one banner")

-- 2. a finished turn (idle, outcome done) is recorded within one pump
session_file(run, session("All done.\nRESULT: pong", 0.02))
fake.set_status(run.block, "idle", "done")
fake.advance(2000)
local r = rec(run)
assert(r.state == "finished" and r.reason_code == "ok", "finished/ok within a pump: " .. r.state .. "/" .. tostring(r.reason_code))
assert(r.summary == "pong" and r.observed == true, "summary from the session file: " .. tostring(r.summary))
print("PASS idle with outcome done => finished within one pump")

-- 2b. outcome error => failed/agent_failed
local run2 = start(job)
fake.set_status(run2.block, "working")
fake.advance(2000)
session_file(run2, session("Trying again later.", 0.01))
fake.set_status(run2.block, "idle", "error")
fake.advance(2000)
assert(rec(run2).state == "failed" and rec(run2).reason_code == "agent_failed", "error => failed: " .. rec(run2).state)
print("PASS idle with outcome error => failed/agent_failed")

-- 3. closes told apart: a window client => closed by you; our own close (a cli client) => stopped
fake.windows = { "" }
fake.events_emit({ event = "client_connected", conn = 1, window = "", kind = "window", since = 0, controls = false })
fake.advance(10)
assert(de.windows_attached() == 1, "a window attached: " .. tostring(de.windows_attached()))
local run3 = start(job)
fake.set_status(run3.block, "working")
fake.advance(2000)
fake.close_by_window(run3.block, 1)
fake.advance(2000)
assert(rec(run3).state == "cancelled" and rec(run3).reason_code == "closed_by_user", "window close: " .. rec(run3).state .. "/" .. tostring(rec(run3).reason_code))
assert(rec(run3).reason == "Closed by you.", "reason: " .. tostring(rec(run3).reason))
local run4 = start(job)
fake.set_status(run4.block, "working")
fake.advance(2000)
assert(runner.stop(run4.run_id), "stop")
fake.advance(4000)
assert(fake.blocks[tonumber(run4.block)] == nil, "our close removed the pane")
assert(rec(run4).state == "cancelled" and rec(run4).reason_code == "user_stop", "our own close keeps user_stop: " .. tostring(rec(run4).reason_code))
fake.events_emit({ event = "client_left", conn = 1, window = "", kind = "window", since = 0, controls = false })
fake.windows = {}
fake.advance(10)
assert(de.windows_attached() == 0, "the window left")
print("PASS closed by a window => closed by you; our own close => stopped")

-- 4. a pane that vanishes with no pane_closed (the daemon lost it) => interrupted, never "closed by you"
local run5 = start(job)
fake.set_status(run5.block, "working")
fake.advance(2000)
fake.remove_block(tonumber(run5.block))
assert(fake.run_until(function()
	return rec(run5).state ~= "running"
end, 90000, 1000), "settled")
assert(rec(run5).state == "failed" and rec(run5).reason_code == "interrupted" and rec(run5).detail == "tern_restarted", "vanished: " .. rec(run5).state .. "/" .. tostring(rec(run5).reason_code))
assert(rec(run5).reason == "Interrupted: Tern restarted while this run was in progress.", "reason: " .. tostring(rec(run5).reason))
print("PASS a pane gone without pane_closed => interrupted")

-- 5. the stream ends: while it is down the session tail finishes runs; it comes back, resyncs and re-reads Tern
local tail_job, wait_job = new_job("tail-job"), new_job("wait-job")
local a = start(tail_job)
local b = start(wait_job)
fake.set_status(a.block, "working")
fake.set_status(b.block, "working")
fake.advance(2000)
assert(a.observed == true and b.observed == true, "both heard")
fake.override.events = function()
	return { status = 1, stdout = "", stderr = "tern events: no daemon is running\n", timed_out = false }
end
fake.events_exit(1, "tern events: the session daemon stopped\n")
fake.advance(500)
assert(not de.up() and de.windows_attached() == nil, "stream down, window count unknown")
local warned = false
for _, w in ipairs(fake.warns) do
	warned = warned or w:find("daemon_events: tern events ended", 1, true) ~= nil
end
assert(warned, "the end is logged")
session_file(a, session("Done.\nRESULT: ok", 0.01))
fake.blocks[tonumber(b.block)].status = { state = "waiting_input" } -- changed while nobody listened
assert(fake.run_until(function()
	return rec(a).state == "finished"
end, 240000, 1000), "tail fallback finished the run while the stream was down")
assert(rec(a).reason_code == "ok_unobserved" and rec(a).summary == "ok", "finished from the tail: " .. tostring(rec(a).reason_code))
assert(b.state == "running", "the other run waits: nothing current about it")
fake.override.events = nil
local inspects = #fake.calls_of("inspect")
assert(fake.run_until(function()
	return fake.events_spawned == 2
end, 90000, 1000), "respawned after its backoff")
assert(fake.run_until(function()
	return b.state == "needs_input"
end, 14000, 1000), "the resync's first lines give the current state: " .. b.state)
assert(#fake.calls_of("inspect") > inspects, "Tern's state is re-read when the stream starts")
assert(de.up() and de.windows_attached() == 0, "up again")
print("PASS stream exit => tail fallback while down, respawn and resync")

-- 6. obs and session_ended intents a 0.12 window left: dropped, logged once, no effect
local warns0 = #fake.warns
local blk = b.block
fake.intent("1760000000001-testwin01-0001", { format = 1, kind = "obs", block = blk, state = "working", seen_at = os.time() })
fake.intent("1760000000002-testwin01-0002", { format = 1, kind = "obs", block = blk, state = "idle", finished = "done", seen_at = os.time() })
fake.intent("1760000000003-testwin01-0003", { format = 1, kind = "session_ended" })
fake.advance(2000)
assert(fake.read("/d/intents/1760000000001-testwin01-0001.json") == nil and fake.read("/d/intents/1760000000003-testwin01-0003.json") == nil, "files removed")
assert(b.state == "needs_input", "a leftover sample changes nothing")
local drops = {}
for i = warns0 + 1, #fake.warns do
	if fake.warns[i]:find("intents: dropping", 1, true) then
		drops[#drops + 1] = fake.warns[i]
	end
end
assert(#drops == 2, "one line per retired kind: " .. table.concat(drops, " | "))
print(drops[1])
print(drops[2])
print("PASS leftover obs and session_ended intents are dropped with one log line each")

-- 7. unload kills the child and forgets its pid
local me = fake.events_child
fake.emit("unload", {})
fake.advance(10)
assert(me.child.killed == "terminate" and fake.events_child == nil, "child killed")
assert(fake.read("/d/tmp/events.pid") == nil, "pid file removed")
fake.advance(10000)
assert(fake.events_spawned == 2, "not respawned after unload")
print("PASS unload kills the events child")

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
