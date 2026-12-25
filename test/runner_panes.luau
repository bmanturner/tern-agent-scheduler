-- Closing run panes: a close that fails is not recorded as done, the finished-pane cap and the `after` policy only
-- spare panes in view or in use, and "Open run" replaces a pane whose omp is past its --max-time.
local jobs, runner, ledger = __mods.jobs, __mods.runner, __mods.ledger

fake.dirs["/home/u/proj"] = true
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))

local function start_run(job, opts)
	local ok, why = runner.run_now(job.id, opts)
	assert(ok, "run_now: " .. tostring(why))
	local run
	assert(fake.run_until(function()
		for _, r in ipairs(runner.inflight()) do
			if r.job_id == job.id and r.state == "running" then
				run = r
			end
		end
		return run ~= nil
	end, 30000, 500), "run reached running")
	return run
end
local function open(run)
	return fake.blocks[tonumber(run.block)] ~= nil
end
local function record(run)
	return ledger.get(run.run_id)
end

runner.load()
fake.advance(1000)
local job = jobs.create({ name = "panes", prompt = "x", when = "manual", cwd = "/home/u/proj", max_runtime_s = 300 }, "do it", "user", os.time())

-- 1. The window a run started in closed: Tern keeps its sessions in the first window, so the close goes there.
fake.windows = { "", "2" }
table.insert(fake.sessions, { id = 1, name = "Default", shown = true, tabs = {}, window = "2" })
local run = start_run(job, { origin = { window = "2" } })
fake.windows = { "" }
for _, s in ipairs(fake.sessions) do
	s.window = ""
end
assert(runner.stop(run.run_id), "stop")
fake.advance(1000)
assert(not open(run), "closed without the window that is gone")
assert(record(run).pane_closed_at ~= nil, "recorded as closed")
print("PASS close falls back when the run's window is gone")

-- 2. A close that times out is tried once more.
run = start_run(job)
local tries = 0
fake.override.close = function()
	tries += 1
	return if tries == 1 then { status = -1, stdout = "", stderr = "", timed_out = true } else nil
end
assert(runner.stop(run.run_id), "stop")
fake.advance(1000)
assert(tries == 2 and not open(run) and record(run).pane_closed_at ~= nil, "closed on the second try, tries: " .. tries)
print("PASS a close that times out is retried once")

-- 3. A close that fails leaves the record saying the pane is open.
run = start_run(job)
fake.override.close = function()
	return { status = 1, stdout = "", stderr = "tern close: refused", timed_out = false }
end
assert(runner.stop(run.run_id), "stop")
fake.advance(1000)
assert(open(run) and record(run).pane_closed_at == nil, "not recorded as closed")
fake.override.close = nil
fake.remove_block(tonumber(run.block))
print("PASS a failed close is not recorded as done")


-- ---------- the finished-pane cap ----------

local MIN = 60000
local function session_dir(r)
	return "/d/" .. r.run_dir .. "/session"
end
-- Every launch leaves a session file, as omp does; `omp_session_file` is what `tern inspect` reports for the pane.
fake.hooks.new = function(info)
	local file = info.session_dir .. "/s_1.jsonl"
	fake.write(file, tern.json.encode({ type = "session", id = "s1" }) .. "\n")
	fake.blocks[info.block].omp_session_file = file
end
local function finish(r)
	fake.exit_block(tonumber(r.block), 0)
	fake.emit("pane_exited", { pane = tonumber(r.block), status = 0 })
	assert(fake.run_until(function()
		return __mods.const.TERMINAL[r.state] == true
	end, 60000, 500), "run finished")
	fake.blocks[tonumber(r.block)].exited = nil
end
local function finished_run(j, opts)
	local r = start_run(j, opts)
	finish(r)
	return r
end
local function set_cap(n)
	assert(jobs.set_settings({ max_finished_panes = n }))
	runner.changed()
end
local function touch(r)
	fake.write(session_dir(r) .. "/s_1.jsonl", "{}\n")
end
-- omp appends an entry to the session, dated now; `message` nil for one of its own.
local function add_entry(r, message)
	local file = session_dir(r) .. "/s_1.jsonl"
	if message ~= nil then
		message.timestamp = fake.wall() * 1000
	end
	local e = if message ~= nil then { type = "message", message = message } else { type = "model_usage" }
	fake.write(file, fake.read(file) .. tern.json.encode(e) .. "\n")
end
local function user_says(r)
	add_entry(r, { role = "user", content = { { type = "text", text = "and then?" } } })
end
local function focus_tab(r, shown)
	for _, s in ipairs(fake.sessions) do
		for _, t in ipairs(s.tabs) do
			if t.blocks[1] == tonumber(r.block) then
				t.shown, s.shown = shown, shown
			end
		end
	end
end
-- After a daemon restart Tern reopens a pane's chat under the same block id, without the launch command.
local function restore(r, foreground)
	local b = fake.blocks[tonumber(r.block)]
	b.args = {}
	b.foreground = foreground or { name = "omp", argv = { "omp", "--restore", session_dir(r) .. "/s_1.jsonl" } }
end
jobs.set_settings({ max_finished_panes = 20 })

-- 4. Each run is alone in its tab, so its pane always has the tab's focus: only a pane on screen is spared.
local a, b, c = finished_run(job), finished_run(job), finished_run(job)
focus_tab(a, true)
fake.advance(31 * MIN)
set_cap(1)
fake.advance(20000)
assert(open(a), "the pane on screen stays")
assert(not open(b), "a focused pane in a hidden tab is closed")
assert(record(b).pane_closed_at ~= nil and record(b).state == record(a).state, "closing keeps the record")
assert(not open(c), "and the next one, as the pane on screen still counts")
focus_tab(a, false)
local inspects = #fake.calls_of("inspect")
fake.advance(4 * MIN)
assert(#fake.calls_of("inspect") == inspects, "nothing to do: no polling")
print("PASS the cap closes panes that are not on screen")

-- 5. A finished pane whose conversation went on is left alone until it has been quiet for a while.
set_cap(20)
b = finished_run(job)
fake.advance(31 * MIN)
touch(a)
set_cap(1)
fake.advance(20000)
assert(open(a) and not open(b), "the pane in use stays, the idle one goes")
b = finished_run(job)
fake.blocks[tonumber(b.block)].working = true
inspects = #fake.calls_of("inspect")
fake.advance(20 * MIN)
assert(open(a) and open(b), "both in use")
assert(#fake.calls_of("inspect") - inspects <= 6, "over the cap with every pane in use is polled slowly: " .. #fake.calls_of("inspect") - inspects)
fake.advance(20 * MIN)
assert(not open(a) and open(b), "closed once its session is quiet; a working omp stays")
fake.blocks[tonumber(b.block)].working = false
print("PASS the cap spares panes in use")

-- 6. omp in the run's pane moved on to another conversation: no longer the run's pane.
set_cap(20)
fake.blocks[tonumber(b.block)].omp_session_file = "/home/u/.omp/agent/sessions/x/s_2.jsonl"
c = finished_run(job)
local d = finished_run(job)
fake.advance(31 * MIN)
set_cap(1)
fake.advance(20000)
assert(open(b) and not open(c) and open(d), "the user's conversation is neither closed nor counted")
fake.remove_block(tonumber(b.block))
print("PASS a pane showing another conversation is left alone")

-- 7. Panes Tern restored after a daemon restart still count, once they are known to run the run's omp.
set_cap(20)
a, b, c = d, finished_run(job), finished_run(job)
restore(a)
restore(b, { name = "bash", argv = { "/bin/bash" } })
local tab = start_run(job) -- stands for a tab the user resumed run `c` in: same session, another block
finish(tab)
fake.blocks[tonumber(tab.block)].args = {}
fake.blocks[tonumber(tab.block)].omp_session_file = session_dir(c) .. "/s_1.jsonl"
fake.advance(31 * MIN)
set_cap(1)
fake.advance(20000)
assert(not open(a), "restored pane closed")
assert(open(b), "a shell left behind by omp is not the run's pane")
assert(open(c) and open(tab), "the newest run's pane is kept, a resumed tab is the user's")
fake.remove_block(tonumber(b.block))
fake.remove_block(tonumber(tab.block))
print("PASS restored panes count toward the cap")

-- 8. Deleting a job closes its idle finished panes; one in use stays and no longer counts.
set_cap(20)
local gone = jobs.create({ name = "gone", prompt = "x", when = "manual", cwd = "/home/u/proj", overlap = "parallel" }, "do it", "user", os.time())
a, b = finished_run(gone), finished_run(gone)
fake.advance(4 * MIN)
add_entry(a) -- omp's own, minutes after its last answer
add_entry(a, { role = "user", attribution = "agent", content = {} })
user_says(b)
fake.advance(6 * MIN)
assert(jobs.delete(gone.id, os.time()))
runner.changed()
fake.advance(5000)
assert(not open(a), "idle pane of the deleted job closed under the cap")
assert(open(b), "the pane in use stays")
local ledger_file, run_dir = "/d/ledger/" .. gone.id .. ".jsonl", "/d/runs/" .. gone.id
fake.advance(31 * MIN)
assert(open(b) and fake.read(ledger_file) ~= nil and fake.dirs[run_dir], "its record and session stay with the pane")
fake.remove_block(tonumber(b.block))
fake.advance(6 * MIN)
assert(fake.read(ledger_file) == nil and not fake.dirs[run_dir], "and go once it is closed")
assert(#jobs.removed() == 0, "nothing left to watch")
inspects = #fake.calls_of("inspect")
fake.advance(20 * MIN)
assert(#fake.calls_of("inspect") == inspects, "nothing to do: no polling")
set_cap(2)
print("PASS deleting a job closes its idle finished panes")

-- 9. `after = close` works for a run alone in its tab, unless the user answered it meanwhile.
local closing = jobs.create({ name = "closing", prompt = "x", when = "manual", cwd = "/home/u/proj" }, "do it", "user", os.time())
jobs.get(closing.id).after = "close"
a = finished_run(closing)
fake.advance(6000)
assert(not open(a), "closed when done")
a = finished_run(closing)
fake.advance(2000)
add_entry(a)
fake.advance(4000)
assert(not open(a), "omp's own entries don't count as an answer")
b = finished_run(closing)
fake.advance(2000)
user_says(b)
fake.advance(6000)
assert(open(b), "answered: kept")
c = finished_run(closing)
fake.override.tail = function()
	return { status = 1, stdout = "", stderr = "tail: denied", timed_out = false }
end
fake.advance(6000)
fake.override.tail = nil
assert(open(c), "a session that can't be read: kept")
-- only the end of a long session is read: without anything from the run in it, an answer could have come before
c = finished_run(closing)
fake.advance(2000)
user_says(c)
for _ = 1, 3 do
	add_entry(c, { role = "assistant", content = { { type = "text", text = string.rep("x", 500000) } } })
end
fake.advance(6000)
assert(open(c), "a session read only in part: kept")
print("PASS after = close")

-- 10. omp stops answering once its --max-time has passed, however idle it was: "Open run" then replaces the pane.
local function open_run(r)
	local got
	runner.open_run(r.run_id, function(ok, err)
		got = ok or err
	end)
	fake.advance(1000)
	return got
end
local function resumed()
	local argv = fake.calls_of("new")[#fake.calls_of("new")]
	return table.find(argv, "--resume") ~= nil
end
set_cap(20)
a = finished_run(job)
assert(open_run(a) == true and open(a) and not resumed(), "before the deadline: the pane is shown")
fake.advance(6 * MIN)
fake.blocks[tonumber(a.block)].working = true
assert(open_run(a) == true and open(a) and not resumed(), "a working omp is shown, never replaced")
fake.blocks[tonumber(a.block)].working = false
fake.override.close = function()
	return { status = 1, stdout = "", stderr = "tern close: refused", timed_out = false }
end
assert(open_run(a) == true and open(a) and not resumed(), "not closed: shown, never two omp on one session")
fake.override.close = nil
fake.blocks[tonumber(a.block)].omp_session_file = session_dir(a) .. "/s_2.jsonl"
assert(open_run(a) == true and open(a) and not resumed(), "another conversation in the pane: shown")
fake.blocks[tonumber(a.block)].omp_session_file = session_dir(a) .. "/s_1.jsonl"
assert(open_run(a) == true and not open(a) and resumed(), "past the deadline: closed and resumed")
assert(record(a).pane_closed_at ~= nil, "recorded as closed")
b = finished_run(job)
tern.fs.remove(session_dir(b) .. "/s_1.jsonl")
fake.advance(6 * MIN)
assert(open_run(b) == true and open(b), "no session to resume: the pane is shown")
print("PASS open run replaces a pane past its deadline")

-- 11. A pane beside the focused one is on screen too.
set_cap(20)
jobs.set_settings({ max_finished_panes = 1 })
a = finished_run(job)
focus_tab(a, true)
fake.blocks[tonumber(a.block)].focused = false
b = finished_run(job)
fake.advance(31 * MIN)
runner.changed()
fake.advance(20000)
assert(open(a), "visible without the focus: kept")
focus_tab(a, false)
print("PASS a visible pane without the focus stays")

-- 12. "Open run" goes to the tab that already has the run's chat, whether it resumed it or Tern restored it.
set_cap(20)
local function tabs_opened()
	return #fake.calls_of("new")
end
local function focused()
	local calls = fake.calls_of("focus")
	return calls[#calls][3]
end
a = finished_run(job)
fake.advance(6 * MIN)
local news = tabs_opened()
assert(open_run(a) == true and tabs_opened() == news + 1, "past the deadline: resumed in a new tab")
local again = string.format("%.0f", fake.next_id)
assert(open_run(a) == true and tabs_opened() == news + 1 and focused() == again, "opened again: that tab is shown")
fake.blocks[tonumber(again)].omp_session_file = nil
assert(open_run(a) == true and tabs_opened() == news + 1, "also before omp has reported its session")
fake.blocks[tonumber(again)].omp_session_file = "/home/u/.omp/agent/sessions/x/s_3.jsonl"
assert(open_run(a) == true and tabs_opened() == news + 2, "the tab moved on to another conversation: resumed")
b = finished_run(job)
restore(b)
assert(open_run(b) == true and tabs_opened() == news + 3 and focused() == b.block, "restored by Tern: shown")
restore(b, { name = "bash", argv = { "/bin/bash" } })
assert(open_run(b) == true and tabs_opened() == news + 4, "omp ended there: resumed")
restore(b)
fake.remove_block(fake.next_id)
fake.override.process = function()
	return { status = -1, stdout = "", stderr = "", timed_out = true }
end
assert(open_run(b) == true and tabs_opened() == news + 4 and focused() == b.block, "can't tell: shown, never two omp on one session")
fake.override.process = nil
print("PASS open run shows the tab that already has the chat")

-- 13. A question or a tool call that waits since the run ended keeps its pane, however long nothing is written.
set_cap(20)
a, b = finished_run(job), finished_run(job)
add_entry(b, { role = "assistant", content = { { type = "toolCall", id = "t0", name = "bash" } } }) -- cut off by the end
fake.advance(1000)
user_says(a)
add_entry(a, { role = "assistant", content = { { type = "toolCall", id = "t1", name = "ask" } } })
fake.advance(31 * MIN)
c = finished_run(job)
set_cap(1)
fake.advance(20000)
assert(open(a), "waiting for an answer: kept")
add_entry(a, { role = "toolResult", toolCallId = "t1", content = {} })
fake.advance(37 * MIN)
assert(not open(a), "answered and quiet: closed")
print("PASS a pane that waits for the user stays")

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")

-- 14. A deleted job's pane outlives a restart of the plugin, but its files don't stay for ever. (Last: it replaces
-- every module, as a new VM would.)
do
	local function restart()
		fake.events, fake.handlers = {}, {}
		for name in pairs(table.clone(__mods)) do
			if name ~= "fake" then
				rawset(__mods, name, nil)
			end
		end
		__mods.cron.clock = __mods.fake
		jobs, runner, ledger = __mods.jobs, __mods.runner, __mods.ledger
		runner.load()
		fake.advance(20000)
	end
	local function deleted_job(name)
		local j = jobs.create({ name = name, prompt = "x", when = "manual", cwd = "/home/u/proj" }, "do it", "user", os.time())
		local r = finished_run(j)
		fake.blocks[tonumber(r.block)].working = true
		assert(jobs.delete(j.id, os.time()))
		runner.changed()
		return r, "/d/ledger/" .. j.id .. ".jsonl"
	end
	set_cap(20)
	local r, file = deleted_job("restart")
	fake.advance(1000)
	restart()
	assert(open(r) and fake.read(file) ~= nil, "omp works in it: kept")
	for _, x in ipairs(ledger.recent(nil, 50)) do
		assert(x.job_id ~= r.job_id, "still out of the history")
	end
	fake.blocks[tonumber(r.block)].working = false
	fake.advance(6 * MIN)
	assert(not open(r), "closed after the restart")
	fake.advance(6 * MIN)
	assert(fake.read(file) == nil and #jobs.removed() == 0, "files removed")

	r, file = deleted_job("kept")
	fake.advance(6 * 86400000)
	assert(open(r) and fake.read(file) ~= nil, "still watched")
	fake.advance(2 * 86400000)
	assert(open(r) and fake.read(file) == nil and #jobs.removed() == 0, "a week later the files go")

	-- the job's chat is open in the tab that resumed it
	r, file = deleted_job("resumed")
	fake.blocks[tonumber(r.block)].working = false
	assert(jobs.undo_delete(os.time()), "undone")
	fake.advance(31 * MIN)
	assert(open_run(r) == true and not open(r), "resumed in a new tab")
	local tab_id = fake.next_id
	fake.blocks[tab_id].omp_session_file = nil
	assert(jobs.delete(r.job_id, os.time()))
	runner.changed()
	fake.advance(20 * MIN)
	assert(fake.read(file) ~= nil and fake.dirs[session_dir(r)], "kept for the resumed tab")
	fake.remove_block(tab_id)
	fake.advance(6 * MIN)
	assert(fake.read(file) == nil and not fake.dirs[session_dir(r)], "removed with it")

	-- Tern restored the pane, and omp hasn't reported its session yet
	r, file = deleted_job("restored")
	local restored = fake.blocks[tonumber(r.block)]
	restored.args, restored.command, restored.omp_session_file = {}, "", nil
	restart()
	assert(fake.read(file) ~= nil and fake.dirs[session_dir(r)], "kept for the restored pane")

	-- a daemon that has just started may list no pane, or not all of them yet
	local other = { sessions = fake.sessions, blocks = fake.blocks }
	fake.sessions, fake.blocks = {}, {}
	restart()
	assert(fake.read(file) ~= nil, "nothing listed: kept")
	fake.advance(10 * MIN)
	assert(fake.read(file) ~= nil and #jobs.removed() == 1, "still nothing listed: kept and watched")
	fake.tern_new({ fake.tern_bin, "new", "session", "Other", "--", "omp", "--session-dir", "/tmp/other" }, "")
	restart()
	assert(fake.read(file) ~= nil, "only another pane listed so soon after loading: kept")
	fake.sessions, fake.blocks = other.sessions, other.blocks
	fake.advance(10 * MIN)
	assert(fake.read(file) ~= nil and #jobs.removed() == 1, "its pane is back: kept")

	-- a delete made while Tern was being read is decided by the next look
	local late = jobs.create({ name = "late-delete", prompt = "x", when = "manual", cwd = "/home/u/proj" }, "do it", "user", os.time())
	fake.advance(10 * MIN)
	fake.latency = 30000
	runner.changed()
	fake.advance(3000)
	assert(jobs.delete(late.id, os.time()))
	fake.advance(28000)
	fake.latency = 0
	assert(#jobs.removed() == 2, "not decided on what was read before the delete")
	runner.changed()
	fake.advance(6 * MIN)
	assert(#jobs.removed() == 1, "decided later")

	-- the files of one deleted job go without losing track of the others
	local state = tern.json.decode(fake.read("/d/state.json"))
	for i = 1, 6 do
		state.removed["j_gone000" .. i] = os.time()
	end
	fake.write("/d/state.json", tern.json.encode(state))
	local write = tern.fs.write
	local forgot = false
	tern.fs.write = function(path, text)
		if path == "/d/state.json" then
			forgot = forgot or tern.json.decode(text).removed[r.job_id] == nil
		end
		return write(path, text)
	end
	restart()
	fake.advance(6 * MIN)
	tern.fs.write = write
	assert(#jobs.removed() == 1 and not forgot, "every save lists the job that is kept")
	fake.remove_block(tonumber(r.block))
	fake.advance(6 * MIN)
	assert(fake.read(file) == nil and #jobs.removed() == 0, "removed once its pane is gone")

	r, file = deleted_job("undone")
	assert(jobs.undo_delete(os.time()), "undone")
	fake.blocks[tonumber(r.block)].working = false
	fake.advance(10 * MIN)
	restart()
	assert(open(r) and jobs.get(r.job_id) ~= nil and #ledger.recent(r.job_id, 5) == 1, "undo keeps the job, its history and its pane")
	assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
end
print("PASS a deleted job's pane is still closed later")
