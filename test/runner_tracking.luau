-- Run tracking on Tern 1.0: a run's pane is known by its launch marker or by the omp session file `tern inspect`
-- reports. A pane 0.12.3 launched, a pane Tern relaunched after a daemon restart and a parked pane all stay the
-- run's; Open run shows the pane holding the run's session instead of starting a second omp; runs that come back
-- asleep settle without being woken; with no window attached the finished-pane cap closes panes, then stops polling.
local jobs, runner, ledger, tern_state = __mods.jobs, __mods.runner, __mods.ledger, __mods.tern_state

fake.dirs["/home/u/proj"] = true
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))

-- ---------- tern_state on Tern 1.0 output ----------
local RELAUNCHED = "/d/runs/j_ab12cd34/r_ab12cd34_1"
local function inspect(clients)
	return tern.json.encode({
		sessions = {
			{
				id = 1,
				name = "Scheduled runs",
				shown = true,
				tabs = {
					{ id = 2, shown = true, blocks = { { id = 3, focused = true, args = { "-c", "omp --session-dir " .. RELAUNCHED .. "/session --resume \"$1\"", "tern", RELAUNCHED .. "/session/s.jsonl" } } } },
					{ id = 4, shown = false, blocks = { { id = 5, focused = true, hibernated = true, args = { "-c", "omp '@/d/runs/j_ab12cd34/r_ab12cd34_2/prompt.md'" } } } },
				},
			},
		},
		panes = {
			{ pane = 3, omp_session_file = RELAUNCHED .. "/session/s.jsonl", working = false, hibernated = false, quiet_ms = 900 },
			{ pane = 5, working = false, hibernated = true, quiet_ms = 80000 },
		},
		clients = clients,
	})
end
local seen = tern_state.parse(inspect({ { conn = 1, window = "", kind = "window" }, { conn = 9, window = "", kind = "cli" } }), "")
local relaunched = seen.by_run["j_ab12cd34/r_ab12cd34_1"]
assert(relaunched ~= nil and relaunched.id == "3" and tern_state.marker(relaunched) == nil, "a relaunched pane is known by its session file")
local asleep = seen.by_run["j_ab12cd34/r_ab12cd34_2"]
assert(asleep ~= nil and asleep.id == "5" and asleep.hibernated == true, "an asleep pane keeps its marker")
assert(tern_state.user_focus(seen, relaunched), "the shown tab's focused pane in an attached window is seen")
assert(not tern_state.user_focus(seen, asleep), "a hidden tab's focused pane is not")
local alone = tern_state.parse(inspect({ { conn = 9, window = "", kind = "cli" } }), "")
assert(not tern_state.user_focus(alone, alone.blocks["3"]), "with no window attached nobody sees a pane")
print("PASS tern_state reads Tern 1.0 panes: session files, asleep panes, who sees a pane")

-- ---------- helpers ----------
local function jsonl(lines)
	local out = {}
	for _, l in ipairs(lines) do
		out[#out + 1] = tern.json.encode(l)
	end
	return table.concat(out, "\n") .. "\n"
end
local function msg(role, content, extra)
	local m = { role = role, content = content }
	for k, v in pairs(extra or {}) do
		m[k] = v
	end
	return { type = "message", message = m }
end
local START = { type = "session", id = "sess0001", cwd = "/home/u/proj" }
local ASK = msg("user", { { type = "text", text = "go" } })
local CALL = msg("assistant", { { type = "toolCall", id = "t1", name = "bash", arguments = { command = "make" } } })
-- mid-turn: a tool call with no result yet
local WORKING = jsonl({ START, ASK, CALL })
-- answered: the last assistant message is a final one
local DONE = jsonl({ START, ASK, msg("assistant", { { type = "text", text = "RESULT: done" } }, { usage = { cost = { total = 0.01 } } }) })
-- cut off: omp records the turn it was stopped in as aborted
local CUT = jsonl({
	START,
	ASK,
	CALL,
	msg("toolResult", { { type = "text", text = "Aborted: Cancelled" } }, { toolCallId = "t1", toolName = "bash", isError = true }),
	msg("assistant", {}, { stopReason = "aborted", errorMessage = "Previous OMP process exited before completing the turn." }),
})

local function session_file(run, text)
	local path = "/d/" .. run.run_dir .. "/session/2026-10-12T15-00-00-000Z_sess0001.jsonl"
	fake.write(path, text)
	return path
end
local function start(job)
	assert(runner.run_now(job.id))
	local run
	assert(fake.run_until(function()
		for _, r in ipairs(runner.inflight()) do
			if r.job_id == job.id and r.state == "running" then
				run = r
			end
		end
		return run ~= nil
	end, 30000, 500), "running: " .. job.name)
	return run
end
local function settled(run, state)
	assert(fake.run_until(function()
		return ledger.get(run.run_id).state == state
	end, 120000, 1000), "reached " .. state .. ": " .. ledger.get(run.run_id).state)
end
-- the block the last `tern <key>` named
local function last(key)
	local calls = fake.calls_of(key)
	local argv = calls[#calls]
	return argv and argv[3]
end
local function new_job(name)
	local job = jobs.create({ name = name, prompt = "x", when = "manual", cwd = "/home/u/proj" }, "Do it", "user", os.time())
	assert(job, "job created: " .. name)
	return job
end
local ok_open, err_open
local function open(run_id)
	ok_open, err_open = nil, nil
	runner.open_run(run_id, function(ok, err)
		ok_open, err_open = ok, err
	end)
	fake.advance(500)
	assert(ok_open == true, "open run: " .. tostring(err_open))
end

-- ---------- a run 0.12.3 launched: the marker in its argv, the same ledger fields ----------
jobs.load(os.time())
local ojob = new_job("old-launch")
local old = ledger.new(ojob, { run_id = "r_" .. ojob.id:sub(3) .. "_1760000000", trigger = "manual", slot = os.time(), now = os.time() })
assert(ledger.transition(old, "launching", nil, {}, os.time()))
local odir = "/d/" .. old.run_dir
local launched = ""
tern.process.run({
	fake.tern_bin, "new", "session", "Old runs", "--json", "--cwd", "/home/u/proj", "--keep-open", "--",
	fake.omp_bin, "--model", "@default", "--approval-mode", "yolo", "--max-time", "1800", "--session-dir", odir .. "/session",
	"--append-system-prompt", odir .. "/preamble.md", "--config", odir .. "/omp.yml", "@" .. odir .. "/prompt.md",
	"Run the scheduled job described in the attached file.",
}, {}, function(r)
	launched = tostring(r.stdout)
end)
fake.advance(10)
local oblock = launched:match('"block"%s*:%s*(%d+)')
assert(oblock ~= nil, "0.12.3 pane opened: " .. launched)
assert(ledger.transition(old, "running", nil, {
	block = oblock,
	tab = launched:match('"tab"%s*:%s*(%d+)'),
	session = launched:match('"session"%s*:%s*(%d+)'),
	placement_used = "session",
	started = os.time(),
}, os.time()))
table.insert(jobs.inflight(), old.run_id)
assert(ledger.save(old) and jobs.save_state(), "0.12.3 run saved")

-- the upgrade loads with no window attached (the host on its own)
fake.windows = {}
runner.load()
fake.advance(40000)
local o = ledger.get(old.run_id)
assert(o.state == "running" and o.block == oblock, "the 0.12.3 run is still tracked: " .. o.state .. "/" .. tostring(o.reason_code))
local news = #fake.calls_of("new")
open(old.run_id)
assert(last("focus") == oblock and #fake.calls_of("new") == news, "Open run shows its pane, no new tab")
assert(runner.stop(old.run_id), "stopped")
fake.advance(2000)
print("PASS a run 0.12.3 launched is still recognised")

-- ---------- no window attached: the finished-pane cap closes the oldest pane, then stops polling ----------
-- Tern reports each tab's only block as focused here; that is nobody's focus.
assert(jobs.set_settings({ max_finished_panes = 1 }))
runner.changed()
local capjob = new_job("cap")
local c1 = start(capjob)
session_file(c1, DONE)
settled(c1, "finished")
local c2 = start(capjob)
session_file(c2, DONE)
settled(c2, "finished")
fake.advance(5000)
assert(ledger.get(c1.run_id).pane_closed_at ~= nil and fake.blocks[tonumber(c1.block)] == nil, "oldest finished pane closed")
assert(ledger.get(c2.run_id).pane_closed_at == nil and fake.blocks[tonumber(c2.block)] ~= nil, "newest finished pane kept")
local reads = #fake.calls_of("inspect")
fake.advance(120000)
assert(#fake.calls_of("inspect") == reads, "no polling once the cap has acted: " .. (#fake.calls_of("inspect") - reads) .. " reads")
print("PASS no window attached: the cap closes the oldest finished pane, then stops polling")

-- ---------- a window attached from here on ----------
fake.windows = { "" }
assert(jobs.set_settings({ max_finished_panes = 5 }))
runner.changed()

-- ---------- a daemon restart relaunches a shown run pane with Tern's reopen command: no marker, omp's session file ----------
-- The restart cut its turn off (the relaunched omp waits at its prompt): interrupted, never "closed by you".
local rr = start(new_job("restarted"))
local rdir = "/d/" .. rr.run_dir
local file = session_file(rr, WORKING)
local rid = tonumber(rr.block)
local closes = #fake.calls_of("close")
fake.blocks[rid].args = { "-c", fake.omp_bin .. " --session-dir " .. rdir .. "/session --approval-mode yolo --config " .. rdir .. "/omp.yml --resume \"$1\"", "tern", file }
fake.set_session_file(rid, file)
settled(rr, "failed")
local r = ledger.get(rr.run_id)
assert(r.reason_code == "interrupted" and r.detail == "tern_restarted", "cut off by the restart, not closed by you: " .. tostring(r.reason_code))
assert(r.session_file == file, "its session file is kept for Open run: " .. tostring(r.session_file))
assert(fake.blocks[rid] ~= nil and #fake.calls_of("close") == closes, "its pane is left open")
news = #fake.calls_of("new")
open(rr.run_id)
assert(last("focus") == rr.block and #fake.calls_of("new") == news, "Open run shows the relaunched pane, no second omp")
print("PASS a pane relaunched after a daemon restart is still the run's, and Open run shows it")

-- the run's pane is gone, but a copy someone reopened holds its session file: show that, start nothing
fake.remove_block(rid)
local copied = ""
tern.process.run({
	fake.tern_bin, "new", "session", "Copy", "--json", "--cwd", "/home/u/proj", "--keep-open", "--",
	fake.omp_bin, "--session-dir", rdir .. "/session", "--resume", file,
}, {}, function(res)
	copied = tostring(res.stdout)
end)
fake.advance(10)
local copy = copied:match('"block"%s*:%s*(%d+)')
assert(copy ~= nil, "copy opened: " .. copied)
fake.set_session_file(tonumber(copy), file)
news = #fake.calls_of("new")
open(rr.run_id)
assert(last("focus") == copy and #fake.calls_of("new") == news, "Open run shows the copy holding the session, no new tab")
print("PASS Open run shows a pane already holding the run's session instead of starting another omp")

-- ---------- runs that come back asleep: never woken; cut off => interrupted, a completed turn => the tail rule ----------
local cut = start(new_job("asleep-cut"))
local done = start(new_job("asleep-done"))
session_file(cut, CUT)
session_file(done, DONE)
fake.set_hibernated(tonumber(cut.block), true)
fake.set_hibernated(tonumber(done.block), true)
settled(cut, "failed")
settled(done, "finished")
local rc, rd = ledger.get(cut.run_id), ledger.get(done.run_id)
assert(rc.reason_code == "interrupted" and rc.detail == "tern_restarted", "cut off: interrupted, got " .. tostring(rc.reason_code))
assert(rc.reason == "Interrupted: Tern restarted while this run was in progress.", "restart reason: " .. tostring(rc.reason))
assert(rd.reason_code == "ok_unobserved", "completed turn: finished from the tail, got " .. tostring(rd.reason_code))
assert(#fake.calls_of("wake") == 0, "nothing woke a pane")
assert(fake.blocks[tonumber(cut.block)].hibernated == true and fake.blocks[tonumber(done.block)].hibernated == true, "both panes left asleep")
print("PASS runs that come back asleep settle without being woken")

-- ---------- a parked run pane runs on: not "closed by you"; Open run and Go to run unpark it ----------
local p = start(new_job("parked"))
fake.park(tonumber(p.block))
fake.advance(40000)
local rp = ledger.get(p.run_id)
assert(rp.state == "running", "a parked pane is still the run's: " .. rp.state .. "/" .. tostring(rp.reason_code))
news = #fake.calls_of("new")
local focuses = #fake.calls_of("focus")
open(p.run_id)
assert(last("unpark") == p.block and #fake.calls_of("unpark") == 1, "Open run unparks the pane")
runner.focus_run(p.run_id)
fake.advance(500)
assert(last("unpark") == p.block and #fake.calls_of("unpark") == 2, "Go to run unparks it too")
assert(#fake.calls_of("new") == news and #fake.calls_of("focus") == focuses, "no new tab, no focus on a parked pane")
assert(runner.stop(p.run_id), "stopped")
fake.advance(2000)
assert(fake.blocks[tonumber(p.block)] == nil, "stopping closes the parked pane")
print("PASS a parked run pane is not closed by you, and Open run unparks it")

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
