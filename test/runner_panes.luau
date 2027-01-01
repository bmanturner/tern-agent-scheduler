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
	end, 120000, 500), "run finished") -- an exit heard on a slow-tick pump is read with the next inspect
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
-- omp appends an entry to the session, dated now; `message` nil for one of its own (a side request's cost).
local function add_entry(r, message)
	if message ~= nil then
		message.timestamp = fake.wall() * 1000
	end
	fake.omp_append(session_dir(r) .. "/s_1.jsonl", { if message ~= nil then { type = "message", message = message } else { type = "model_usage" } })
end
local function user_says(r)
	add_entry(r, { role = "user", content = { { type = "text", text = "and then?" } } })
end
local function iso(t)
	return os.date("!%Y-%m-%dT%H:%M:%S.000Z", t)
end
-- Only run panes go; every tab and pane is hidden and unfocused. "Default" (block 1's) stays the shown session: Open
-- run's resume (`tern new tab` with no session name, lib/launcher.luau) opens in the window's shown session. Its tabs
-- stay hidden, so nothing in it counts as visible.
local function reset(n)
	for id, blk in pairs(fake.blocks) do
		if tostring(blk.command):find("/runs/", 1, true) then
			fake.remove_block(id)
		end
	end
	for _, s in ipairs(fake.sessions) do
		s.shown = s.name == "Default"
		for _, t in ipairs(s.tabs) do
			t.shown, t.zoomed = false, nil
		end
	end
	for _, blk in pairs(fake.blocks) do
		blk.focused = false
	end
	set_cap(n or 20)
	fake.advance(2000)
end

-- A pane the cap can't close stays recorded as open, and no newer pane is closed in its place.
reset(20)
do
	local a, b, c = finished_run(job), finished_run(job), finished_run(job)
	fake.override.close = function()
		return { status = 1, stdout = "", stderr = "tern close: refused", timed_out = false }
	end
	set_cap(2)
	fake.advance(20000)
	fake.override.close = nil
	assert(open(a) and record(a).pane_closed_at == nil, "a failed close leaves the record open")
	assert(open(b) and open(c), "no newer pane closed in its place")
	runner.changed()
	fake.advance(20000)
	assert(not open(a) and record(a).pane_closed_at ~= nil and open(b) and open(c), "closed on the next pass")
end
print("PASS a pane the cap couldn't close is closed on a later pass, not a newer one")

-- A pane beside the focused one in a split is on screen too; in a zoomed tab only the focused pane is.
reset(20)
do
	local a = finished_run(job)
	fake.show(tonumber(a.block), true)
	local shell = fake.split(tonumber(a.block))
	local b = finished_run(job)
	set_cap(1)
	fake.advance(20000)
	assert(open(a), "visible without the focus: kept")
	assert(not open(b), "the pane nobody sees goes instead")
	for _, s in ipairs(fake.sessions) do
		for _, t in ipairs(s.tabs) do
			if table.find(t.blocks, shell) ~= nil then
				t.zoomed = true -- the shell fills the tab
			end
		end
	end
	local c = finished_run(job)
	fake.advance(20000)
	assert(not open(a) and open(c), "hidden by a zoomed pane: closed")
	fake.remove_block(shell)
end
print("PASS a visible pane without the focus stays")

-- Only a pane on screen is spared; with nothing over the limit nothing polls.
reset(20)
do
	local a, b, c = finished_run(job), finished_run(job), finished_run(job)
	fake.show(tonumber(a.block), true)
	set_cap(1)
	fake.advance(20000)
	assert(open(a), "the pane on screen stays")
	assert(not open(b) and not open(c), "the panes nobody sees go")
	assert(record(b).pane_closed_at ~= nil, "recorded as closed")
end
reset(20)
do
	local inspects = #fake.calls_of("inspect")
	fake.advance(4 * MIN)
	assert(#fake.calls_of("inspect") == inspects, "nothing to do: no polling")
end
print("PASS the cap closes panes that are not on screen")

-- A working omp keeps its pane; over the limit with every pane in use is looked at again slowly.
reset(20)
do
	local a, b, c = finished_run(job), finished_run(job), finished_run(job)
	fake.set_working(tonumber(a.block))
	set_cap(2)
	fake.advance(20000)
	assert(open(a) and not open(b) and open(c), "the working pane stays, the idle one goes")
	fake.set_working(tonumber(c.block))
	set_cap(1)
	local inspects = #fake.calls_of("inspect")
	fake.advance(20 * MIN)
	assert(open(a) and open(c), "both in use")
	assert(#fake.calls_of("inspect") - inspects <= 6, "held back is polled slowly: " .. #fake.calls_of("inspect") - inspects)
	fake.set_working(tonumber(a.block), false)
	fake.advance(6 * MIN)
	assert(not open(a) and open(c), "closed once idle; a working omp stays")
	fake.set_working(tonumber(c.block), false)
end
print("PASS the cap spares panes in use")

-- The user writing in a finished run's pane keeps it for half an hour.
reset(20)
do
	local a, b = finished_run(job), finished_run(job)
	fake.advance(MIN)
	user_says(a)
	set_cap(1)
	fake.advance(20000)
	assert(open(a) and not open(b), "the pane the user wrote in stays")
	fake.advance(31 * MIN)
	local c = finished_run(job)
	fake.advance(20000)
	assert(not open(a) and open(c), "closed half an hour later")
end
print("PASS a pane the user wrote in stays for half an hour")

-- What omp writes itself (a side request's cost, a user message it attributes to itself, a recap) keeps nothing.
reset(20)
do
	local a, b = finished_run(job), finished_run(job)
	fake.advance(MIN)
	add_entry(a)
	add_entry(a, { role = "user", attribution = "agent", content = {} })
	add_entry(a, { role = "assistant", content = { { type = "text", text = "recap" } } })
	set_cap(1)
	fake.advance(20000)
	assert(not open(a) and open(b), "omp's own writes don't keep a pane")
end
print("PASS omp's own writes don't keep a pane")

-- A question omp asked after the run ended keeps its pane.
reset(20)
do
	local a, b = finished_run(job), finished_run(job)
	fake.advance(MIN)
	fake.omp_append(session_dir(a) .. "/s_1.jsonl", {
		{
			type = "message",
			timestamp = iso(fake.wall()),
			message = { role = "assistant", content = { { type = "toolCall", id = "q1", name = "ask", arguments = { question = "Which one?" } } } },
		},
	})
	set_cap(1)
	fake.advance(20000)
	assert(open(a) and not open(b), "the pane waiting for the user stays")
end
print("PASS a pane that waits for the user stays")

-- omp in the run's pane moved on to another conversation: the user's pane, neither counted nor closed.
reset(20)
do
	local a, b, c = finished_run(job), finished_run(job), finished_run(job)
	fake.blocks[tonumber(a.block)].omp_session_file = "/home/u/.omp/agent/sessions/x/s_2.jsonl"
	set_cap(1)
	fake.advance(20000)
	assert(open(a) and not open(b) and open(c), "the user's conversation is neither closed nor counted")
end
print("PASS a pane showing another conversation is left alone")

-- `after = close` closes a finished pane nobody uses.
reset(20)
do
	local closing = jobs.create({ name = "closing", prompt = "x", when = "manual", cwd = "/home/u/proj" }, "do it", "user", os.time())
	jobs.get(closing.id).after = "close"
	local a = finished_run(closing)
	fake.advance(6000)
	assert(not open(a), "closed when done")
	a = finished_run(closing)
	fake.advance(2000)
	add_entry(a)
	fake.advance(4000)
	assert(not open(a), "omp's own entries don't count as an answer")
	local b = finished_run(closing)
	fake.advance(2000)
	user_says(b)
	fake.advance(6000)
	assert(open(b), "answered: kept")
	local c = finished_run(closing)
	fake.advance(2000)
	fake.show(tonumber(c.block), false)
	fake.advance(6000)
	assert(open(c), "visible without the focus: kept")
	local d = finished_run(closing)
	fake.override.tail = function()
		return { status = 1, stdout = "", stderr = "tail: denied", timed_out = false }
	end
	fake.advance(6000)
	fake.override.tail = nil
	assert(open(d), "a session that can't be read: kept")
end
print("PASS after = close")

-- The user replied to the run's answer and went on: each message they write keeps the pane for half an hour.
reset(20)
do
	local a = finished_run(job)
	add_entry(a, { role = "assistant", content = { { type = "text", text = "Done." } } })
	fake.advance(MIN)
	user_says(a)
	add_entry(a, { role = "assistant", content = { { type = "text", text = "Sure." } } })
	fake.advance(20 * MIN)
	user_says(a)
	fake.advance(15 * MIN)
	set_cap(1)
	local b = finished_run(job)
	fake.advance(20000)
	assert(open(a) and not open(b), "35 minutes after the reply, 15 after the last message: kept")
	fake.advance(16 * MIN)
	local c = finished_run(job)
	fake.advance(20000)
	assert(not open(a) and open(c), "half an hour after the last message: closed")
end
print("PASS a pane the user went on chatting in stays")

-- A replied chat whose agent waits on the user (the event stream says so) stays past the half hour.
reset(20)
do
	local a = finished_run(job)
	add_entry(a, { role = "assistant", content = { { type = "text", text = "Done." } } })
	fake.advance(MIN)
	local summary, ended = record(a).summary, record(a).ended
	user_says(a)
	fake.set_status(tonumber(a.block), "waiting_input")
	fake.advance(31 * MIN)
	set_cap(1)
	local b = finished_run(job)
	fake.advance(20000)
	assert(open(a) and not open(b), "its agent waits for the user: kept")
	assert(record(a).summary == summary and record(a).ended == ended, "the cap's read leaves the record as it was")
	fake.set_status(tonumber(a.block), "idle", "done")
	local c = finished_run(job)
	fake.advance(20000)
	assert(not open(a) and open(c), "once it no longer waits: closed")
end
print("PASS a replied chat waiting on the user stays")

-- ---------- a deleted job's panes and files ----------

-- A shell pane of the user's own stays listed from here on: a deleted job's files go only after Tern listings that
-- show some pane (reset() leaves it, as its command isn't a run's).
do
	local r = finished_run(job)
	fake.split(tonumber(r.block))
	fake.remove_block(tonumber(r.block))
end

-- Deleting a job closes its finished panes nobody uses once the undo window is over; its files stay while a pane
-- still shows one of its runs, and go once none does.
reset(20)
do
	local gone = jobs.create({ name = "gone", prompt = "x", when = "manual", cwd = "/home/u/proj", overlap = "parallel" }, "do it", "user", os.time())
	local a, b = finished_run(gone), finished_run(gone)
	user_says(b)
	assert(jobs.delete(gone.id, os.time()))
	runner.changed()
	fake.advance(5000)
	assert(open(a), "kept during the undo window")
	fake.advance(30000)
	assert(not open(a) and open(b), "the idle pane goes after the undo window, the one in use stays")
	local ledger_file, sfile = "/d/ledger/" .. gone.id .. ".jsonl", session_dir(b) .. "/s_1.jsonl"
	fake.advance(20 * MIN)
	assert(open(b) and fake.files[ledger_file] ~= nil and fake.files[sfile] ~= nil, "its record and session stay with the pane")
	fake.advance(15 * MIN)
	assert(not open(b), "closed once nobody uses it")
	fake.advance(12 * MIN)
	assert(fake.files[ledger_file] == nil and fake.files[sfile] == nil and #jobs.removed() == 0, "and its files go")
	local inspects = #fake.calls_of("inspect")
	fake.advance(20 * MIN)
	assert(#fake.calls_of("inspect") == inspects, "nothing to do: no polling")
end
print("PASS deleting a job closes its idle finished panes")

-- A deleted job's pane in use is closed once it no longer is.
reset(20)
do
	local g2 = jobs.create({ name = "gone-2", prompt = "x", when = "manual", cwd = "/home/u/proj" }, "do it", "user", os.time())
	local a = finished_run(g2)
	local ledger_file, sfile = "/d/ledger/" .. g2.id .. ".jsonl", session_dir(a) .. "/s_1.jsonl"
	fake.set_working(tonumber(a.block))
	assert(jobs.delete(g2.id, os.time()))
	runner.changed()
	fake.advance(20 * MIN)
	assert(open(a) and fake.files[ledger_file] ~= nil and fake.files[sfile] ~= nil, "working: kept, with its files")
	fake.set_working(tonumber(a.block), false)
	fake.advance(7 * MIN)
	assert(not open(a), "closed once idle")
	fake.advance(12 * MIN)
	assert(fake.files[ledger_file] == nil and fake.files[sfile] == nil, "then its files go")
end
print("PASS a deleted job's pane is still closed later")

-- A tab Open run resumed a deleted job's run in keeps the job's files; the cap never closes it (not the run's block).
reset(20)
do
	local g3 = jobs.create({ name = "gone-3", prompt = "x", when = "manual", cwd = "/home/u/proj" }, "do it", "user", os.time())
	local a = finished_run(g3)
	local ledger_file, sfile = "/d/ledger/" .. g3.id .. ".jsonl", session_dir(a) .. "/s_1.jsonl"
	assert(record(a).session_file ~= nil, "the run has a session")
	fake.remove_block(tonumber(a.block))
	runner.open_run(a.run_id, function() end)
	fake.advance(2000)
	local tab = fake.next_id
	assert(fake.blocks[tab] ~= nil, "resumed in a new tab")
	assert(jobs.delete(g3.id, os.time()))
	runner.changed()
	fake.advance(15 * MIN)
	assert(fake.files[ledger_file] ~= nil and fake.files[sfile] ~= nil and fake.blocks[tab] ~= nil, "the resumed tab keeps them")
	fake.close_by_window(tab, 1)
	fake.advance(12 * MIN)
	assert(fake.files[ledger_file] == nil and fake.files[sfile] == nil, "they go once it is closed")
end
print("PASS a tab Open run resumed keeps a deleted job's files")

-- A listing with no pane at all (a session daemon that has just started) purges nothing.
reset(20)
do
	finished_run(job)
	local g4 = jobs.create({ name = "gone-4", prompt = "x", when = "manual", cwd = "/home/u/proj" }, "do it", "user", os.time())
	local a = finished_run(g4)
	local ledger_file, sfile = "/d/ledger/" .. g4.id .. ".jsonl", session_dir(a) .. "/s_1.jsonl"
	fake.remove_block(tonumber(a.block))
	assert(jobs.delete(g4.id, os.time()))
	runner.changed()
	local saved = fake.sessions
	fake.sessions = {}
	fake.advance(15 * MIN)
	assert(fake.files[ledger_file] ~= nil and fake.files[sfile] ~= nil, "nothing listed: kept")
	fake.sessions = saved
	fake.advance(12 * MIN)
	assert(fake.files[ledger_file] == nil and fake.files[sfile] == nil, "purged once a listing shows panes and none of its")
end
print("PASS nothing is purged while Tern lists no pane")

-- omp stops answering once its --max-time (the run's limit plus a day) has passed: Open run then replaces the pane.
reset(20)
do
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
	local function past_deadline()
		fake.jump_wall(300 + __mods.const.MAXRUN_BACKSTOP_S + 60)
		fake.advance(1000)
	end
	local a = finished_run(job)
	assert(record(a).session_file ~= nil, "the run has a session")
	assert(open_run(a) == true and open(a) and not resumed(), "before the deadline: the pane is shown")
	past_deadline()
	local id = tonumber(a.block)
	fake.set_working(id)
	assert(open_run(a) == true and open(a) and not resumed(), "a working omp is shown, never replaced")
	fake.set_working(id, false)
	fake.blocks[id].hibernated = true
	assert(open_run(a) == true and open(a) and not resumed(), "an asleep pane is shown: waking it reopens omp without a deadline")
	fake.blocks[id].hibernated = nil
	fake.override.close = function()
		return { status = 1, stdout = "", stderr = "tern close: refused", timed_out = false }
	end
	assert(open_run(a) == true and open(a) and not resumed(), "not closed: shown, never two omp on one session")
	fake.override.close = nil
	fake.blocks[id].omp_session_file = session_dir(a) .. "/s_2.jsonl"
	assert(open_run(a) == true and open(a) and not resumed(), "another conversation in the pane: shown")
	fake.blocks[id].omp_session_file = session_dir(a) .. "/s_1.jsonl"
	assert(open_run(a) == true and not open(a) and resumed(), "past the deadline: closed and resumed")
	assert(record(a).pane_closed_at ~= nil, "recorded as closed")
	local b = finished_run(job)
	past_deadline()
	fake.files[record(b).session_file] = nil
	assert(open_run(b) == true and open(b) and not resumed(), "no session to resume: the pane is shown")
	local c = finished_run(job)
	past_deadline()
	fake.blocks[tonumber(c.block)].args = {} -- Tern reopened it: no launch marker, no --max-time
	assert(open_run(c) == true and open(c) and not resumed(), "a pane Tern reopened is shown")
end
print("PASS open run replaces a pane past its deadline")

-- A reload inside the undo window: the cap waits for the event stream's replay, and the job's files still go.
reset(20)
do
	local w = finished_run(job)
	add_entry(w, { role = "assistant", content = { { type = "text", text = "Done." } } })
	fake.advance(MIN)
	user_says(w)
	fake.set_status(tonumber(w.block), "waiting_input")
	local keep_pane = finished_run(job)
	local g5 = jobs.create({ name = "gone-5", prompt = "x", when = "manual", cwd = "/home/u/proj" }, "do it", "user", os.time())
	local a = finished_run(g5)
	local ledger_file, sfile = "/d/ledger/" .. g5.id .. ".jsonl", session_dir(a) .. "/s_1.jsonl"
	fake.remove_block(tonumber(a.block))
	fake.advance(31 * MIN)
	assert(jobs.set_settings({ max_finished_panes = 1 }))
	assert(jobs.delete(g5.id, os.time()))
	fake.settle()
	fake.events = {}
	for _, name in ipairs({ "jobs", "ledger", "store", "snapshot", "bins", "roles", "runner", "launcher", "intents", "notify", "tern_state", "session_tail", "validate", "ids", "cond_eval", "untrusted", "daemon_events", "run_state", "run_outcome", "run_finish", "run_live", "run_track", "run_launch", "run_due", "run_clock", "run_house", "run_setup", "run_focus", "run_panes" }) do
		rawset(__mods, name, nil)
	end
	jobs, runner, ledger = __mods.jobs, __mods.runner, __mods.ledger
	runner.load()
	fake.advance(1000)
	assert(open(w), "the load's own read doesn't run the cap")
	fake.advance(30000)
	assert(open(w) and not open(keep_pane), "once the stream replayed: the pane whose agent waits stays, the idle one goes")
	print("PASS the cap waits for the event stream after a load")
	for _, r in ipairs(ledger.recent(nil, 80)) do
		assert(r.job_id ~= g5.id, "the deleted job's runs stay hidden after the reload")
	end
	assert(fake.files[ledger_file] ~= nil, "its ledger is still there")
	fake.advance(12 * MIN)
	assert(fake.files[ledger_file] == nil and fake.files[sfile] == nil and #jobs.removed() == 0, "purged after the reload")
end
print("PASS a reload right after a delete still purges the job's files")

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
