-- Data-layer review regressions: F19 cache.json damage, F20 blocked jobs.json, F21 one-shot edit, F54 delete + undo.
local jobs, ledger, store = __mods.jobs, __mods.ledger, __mods.store
local const = __mods.const

fake.dirs["/d"] = true
fake.dirs["/home/u/proj"] = true
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))

-- F19: an unreadable cache.json (and backup) never pauses jobs; it is set aside and treated as empty.
fake.write("/d/cache.json", "{ truncated")
fake.write("/d/cache.json.bak", "also bad")
local cache, why = store.load("cache", const.CAP_CACHE)
assert(cache == nil and why == "missing", "damaged cache loads as missing: " .. tostring(why))
assert(store.health() == "ok", "health stays ok: " .. store.health())
assert(#store.blocked_names() == 0, "nothing blocked")
assert(store.save("cache", { format = 1, bin = {} }, const.CAP_CACHE), "cache can be rewritten")
jobs.load(os.time())
assert(jobs.paused_all() == false, "jobs are not paused by a bad cache")
print("PASS F19 corrupt cache.json does not pause jobs")

-- F20: with jobs.json unusable, create is refused and leaves nothing behind.
fake.write("/d/jobs.json", "not json")
fake.write("/d/jobs.json.bak", "not json either")
jobs.load(os.time())
assert(store.health() == "damaged", "jobs.json damaged: " .. store.health())
assert(jobs.paused_all() == true, "damaged data pauses everything")
local made, errs = jobs.create({ name = "ghost", prompt = "x", when = "manual", cwd = "/home/u/proj" }, "boo", "user", os.time())
assert(made == nil and errs ~= nil and errs.name == "Agent Scheduler can't save right now. Check Setup.", "create refused")
assert(#jobs.list() == 0, "no job in memory")
for path in pairs(fake.files) do
	assert(not path:find("^/d/prompts/"), "no prompt written: " .. path)
end
assert(fake.files["/d/jobs.json"] == "not json", "damaged file untouched")
print("PASS F20 create fails cleanly when jobs.json is blocked")

-- F22: start fresh moves the bad files into backups/ and writes work again.
assert(table.concat(store.blocked_names(), ",") == "jobs", "jobs is the blocked name")
local fresh
jobs.start_fresh(os.time(), function(moved)
	fresh = moved
end)
assert(fresh == nil, "start fresh waits for the copies")
fake.settle()
assert(fresh == true, "start fresh")
assert(store.health() == "ok" and #store.blocked_names() == 0, "healthy after start fresh")
local moved = "/d/backups/unknown-" .. os.time() -- no plugin.toml in the fake: the version is unknown
assert(fake.files[moved .. "/jobs.json"] == "not json", "bad bytes moved to " .. moved)
assert(fake.files[moved .. "/jobs.json.bak"] == "not json either", "bad backup moved too")
assert(fake.files["/d/jobs.json"] == nil and fake.files["/d/jobs.json.bak"] == nil, "nothing left in place")
print("PASS F22 start fresh recovers")

-- F21: editing a pending relative one-shot without touching When keeps its run_at.
local once = assert(jobs.create({ name = "later", prompt = "x", when = "in 30m", cwd = "/home/u/proj" }, "later", "user", os.time()))
local run_at = once.schedule.run_at
fake.jump_wall(600)
local edited, e2 = jobs.update(once.id, { name = "later-renamed", when = once.schedule.input }, "changed prompt", os.time())
assert(edited ~= nil, "edit accepted: " .. tostring(e2 and (e2.when or e2.name)))
assert(edited.schedule.run_at == run_at, "run_at unchanged: " .. tostring(edited.schedule.run_at) .. " vs " .. tostring(run_at))
assert(jobs.state(once.id).next_run == run_at, "next_run unchanged")
print("PASS F21 editing a one-shot without changing When keeps run_at")

-- F54: delete keeps ledger and run folders for the undo window; undo brings the history back.
local keep = assert(jobs.create({ name = "history", prompt = "x", when = "manual", cwd = "/home/u/proj" }, "hist", "user", os.time()))
local run = ledger.new(keep, { run_id = "r_" .. keep.id:sub(3) .. "_1760000000", trigger = "manual", slot = os.time(), now = os.time() })
assert(ledger.transition(run, "failed", "launch_error", {}, os.time()))
local run_file = "/d/runs/" .. keep.id .. "/" .. run.run_id .. "/prompt.md"
fake.write(run_file, "x")
assert(#ledger.recent(keep.id, 10) == 1, "one record before delete")

assert(jobs.delete(keep.id, os.time()))
assert(jobs.get(keep.id) == nil, "job gone")
fake.settle()
assert(fake.files["/d/ledger/" .. keep.id .. ".jsonl"] ~= nil and fake.files[run_file] ~= nil, "history kept for undo")
for _, r in ipairs(ledger.recent(nil, 50)) do
	assert(r.job_id ~= keep.id, "deleted job's runs are hidden")
end
fake.advance(3000)
local back = jobs.undo_delete(os.time())
assert(back ~= nil and back.id == keep.id, "undo restores the job")
local hist = ledger.recent(keep.id, 10)
assert(#hist == 1 and hist[1].run_id == run.run_id, "history restored")
assert(hist[1].run_dir == "runs/" .. keep.id .. "/" .. run.run_id, "run_dir derived from ids")
local seen = false
for _, r in ipairs(ledger.recent(nil, 50)) do
	seen = seen or r.run_id == run.run_id
end
assert(seen, "run visible in the global list again")
assert(fake.files[run_file] ~= nil, "run folder intact")
print("PASS F54 undo restores run history")

-- a delete that is not undone is purged once the window passes
assert(jobs.delete(keep.id, os.time()))
fake.advance((const.UNDO_DELETE_S + 2) * 1000)
local pending = jobs.removed()
assert(#pending == 1 and pending[1].id == keep.id and pending[1].undo == false, "handed over to the pane check")
assert(fake.files["/d/ledger/" .. keep.id .. ".jsonl"] ~= nil, "kept until the runner has seen no pane needs it")
assert(jobs.purge_removed(keep.id), "purged")
fake.settle()
assert(fake.files["/d/ledger/" .. keep.id .. ".jsonl"] == nil and fake.files[run_file] == nil, "purged after the window")
assert(jobs.undo_delete(os.time()) == nil, "no undo after the window")
assert(ledger.save(run) == true and fake.files["/d/ledger/" .. keep.id .. ".jsonl"] == nil, "late save doesn't recreate the ledger")
print("PASS F54 purge after the undo window")

-- Writes are off-thread: one in flight per file, the newest waiting text wins, the backup lands before the main file
-- is touched, and reads answer with the text on its way.
fake.settle()
local issued = {}
local real_write = tern.fs.write
tern.fs.write = function(path, text)
	table.insert(issued, path .. "=" .. text)
	return real_write(path, text)
end
local LANE = "/d/lane.txt"
fake.fs_delay[LANE], fake.fs_delay[LANE .. ".bak"] = 500, 500
assert(store.safe_write("lane.txt", "one", 1000) and store.safe_write("lane.txt", "two", 1000), "queued")
local landed3
assert(store.safe_write("lane.txt", "three", 1000, function(ok)
	landed3 = ok
end), "queued")
assert(store.read_text("lane.txt", 1000) == "three" and fake.files[LANE] == nil, "reads see the newest text before it lands")
fake.advance(600)
assert(table.concat(issued, " ") == "/d/lane.txt=one /d/lane.txt.bak=one", "the backup goes before the next write: " .. table.concat(issued, " "))
assert(fake.files[LANE] == "one" and landed3 == nil, "the first write landed alone")
fake.advance(1000)
assert(table.concat(issued, " ") == "/d/lane.txt=one /d/lane.txt.bak=one /d/lane.txt=three", "two never written: " .. table.concat(issued, " "))
assert(fake.files[LANE] == "three" and fake.files[LANE .. ".bak"] == "one" and landed3 == true, "the newest text landed last")
tern.fs.write = real_write
fake.fs_delay[LANE], fake.fs_delay[LANE .. ".bak"] = nil, nil
store.write_text("lanes/a.txt", "a")
fake.settle()
store.remove("lanes/a.txt")
store.write_text("lanes/b.txt", "b")
assert(not store.exists("lanes/a.txt") and store.exists("lanes/b.txt") and table.concat(store.list("lanes"), ",") == "b.txt", "a remove or write on its way already shows")
assert(fake.files["/d/lanes/a.txt"] == "a" and fake.files["/d/lanes/b.txt"] == nil, "the disk hasn't caught up yet")
fake.settle()
assert(fake.files["/d/lanes/a.txt"] == nil and fake.files["/d/lanes/b.txt"] == "b", "then it has")
print("PASS writes keep their order, the newest wins, the backup lands first, reads see what's on its way")

-- Unloading: writes still land but the VM's callbacks never run, so drain reads each file back and starts what waits.
tern.fs.write = function(path, text)
	fake.files[path] = text
	return { next = function() end }
end
store.safe_write("lane.txt", "four", 1000)
store.safe_write("lane.txt", "five", 1000)
assert(fake.files[LANE] == "three" and fake.files[LANE .. ".bak"] == "three", "only the backup started")
assert(store.drain(1000) == true and not store.busy(), "drained")
assert(fake.files[LANE] == "five" and fake.files[LANE .. ".bak"] == "four", "the newest text landed, its backup first")
tern.fs.write = real_write
print("PASS unload drains what waits behind a write in flight")

-- A write that fails is data_unwritable and retried every tick until it lands; once it's known to fail, saves say so.
assert(store.health() == "ok", "healthy before: " .. store.health())
fake.fs_fail["/d/state.json"] = "Permission denied (os error 13)"
assert(jobs.save_state(), "the first failure isn't known yet")
fake.settle()
assert(store.health() == "data_unwritable", "unwritable: " .. store.health())
assert(jobs.save_state() == false, "a save while it fails is refused (and kept for the retry)")
fake.settle()
store.retry_dirty()
fake.settle()
assert(store.health() == "data_unwritable", "still failing")
fake.fs_fail["/d/state.json"] = nil
store.retry_dirty()
fake.settle()
assert(store.health() == "ok" and tern.json.decode(fake.files["/d/state.json"]).format == 1, "landed on retry")
local warned = 0
for _, w in ipairs(fake.warns) do
	if w:find("store: write failed /d/state.json", 1, true) then
		warned += 1
	end
end
assert(warned == 3, "each failed attempt logged: " .. warned)
print("PASS a failed write is data_unwritable and retried until it lands")

-- Limits count every run of the day or week, including those retention has dropped from the ledger.
do
	local cond_eval = __mods.cond_eval
	fake.set_wall(fake.chicago(2026, 10, 14, 8, 0, 0)) -- Wednesday
	local lj = assert(jobs.create({ name = "limited", prompt = "x", when = "manual", cwd = "/home/u/proj" }, "x", "user", os.time()))
	local n = 0
	local function add(count, fields, state)
		for _ = 1, count do
			n += 1
			local r = ledger.new(lj, { run_id = string.format("r_%s_%d", lj.id:sub(3), n), trigger = fields.trigger or "schedule", slot = os.time(), now = os.time() })
			if state == "skipped" then
				assert(ledger.transition(r, "skipped", "cond_ask", { cond_text = "no", cond_cost = fields.cond_cost }, os.time()))
			else
				ledger.transition(r, "launching", nil, {}, os.time())
				ledger.transition(r, "running", nil, { started = os.time() }, os.time())
				ledger.transition(r, "finished", "ok", { cost = fields.cost, last_message = string.rep("m", 1800) }, os.time())
			end
			fake.jump_wall(60)
		end
	end
	local function check(what, per, runs, usd, unknown)
		local s = cond_eval.spend(lj.id, per, os.time())
		assert(s.runs == runs and math.abs(s.usd - usd) < 1e-6 and s.unknown == unknown, string.format("%s: %d runs, $%.2f, %d unknown", what, s.runs, s.usd, s.unknown))
	end
	add(5, { cost = 1 }) -- counted for the week only, once it is Thursday
	fake.set_wall(fake.chicago(2026, 10, 15, 8, 0, 0))
	add(90, { cost = 1 })
	add(2, {})
	add(3, { cost = 1, trigger = "test" })
	add(4, { cond_cost = 0.25 }, "skipped")
	assert(#ledger.recent(lj.id, 1000) < 104, "the size cap dropped some")
	check("size cap, day", "day", 92, 91, 2)
	ledger.prune(lj.id, { retain_runs = 1, retain_days = 90 }, os.time())
	assert(#ledger.recent(lj.id, 1000) == 1, "one record left")
	check("retention, day", "day", 92, 91, 2)
	check("retention, week", "week", 97, 96, 2)
	-- the counts are in the ledger file, so they outlive a restart
	rawset(__mods, "ledger", nil)
	rawset(__mods, "cond_eval", nil)
	ledger, cond_eval = __mods.ledger, __mods.cond_eval
	check("after a restart", "week", 97, 96, 2)
	fake.set_wall(fake.chicago(2026, 10, 19, 8, 0, 0)) -- next Monday
	check("next week", "week", 0, 0, 0)
end
print("PASS limits count runs that left the ledger")

-- A record that pushes itself out of a full ledger stays out, whoever saves it next.
do
	local fj = assert(jobs.create({ name = "full", prompt = "x", when = "manual", cwd = "/home/u/proj" }, "x", "user", os.time()))
	local oldest
	for i = 1, 3 do
		local r = ledger.new(fj, { run_id = "r_" .. fj.id:sub(3) .. "_" .. i, trigger = "manual", slot = os.time(), now = os.time() })
		assert(ledger.transition(r, "launching", nil, {}, os.time()))
		assert(ledger.transition(r, "running", nil, { started = os.time() }, os.time()))
		assert(ledger.transition(r, "finished", "ok", { cost = 1, notes = { string.rep("x", 30000) } }, os.time()))
		oldest = oldest or r
		fake.jump_wall(60)
	end
	oldest.notes = { string.rep("x", 60000) }
	ledger.save(oldest)
	assert(ledger.get(oldest.run_id) == nil, "pruned by its own save")
	oldest.notes, oldest.pane_closed_at = nil, os.time()
	ledger.save(oldest)
	assert(ledger.get(oldest.run_id) == nil, "still out of the ledger after the next save")
	local s = __mods.cond_eval.spend(fj.id, "day", os.time())
	assert(s.runs == 3 and s.usd == 3, string.format("counted once: %d runs, $%.2f", s.runs, s.usd))
end
print("PASS a pruned run is not counted twice")

-- F20: re-arming a one-shot with the same words reads them again; an untouched When keeps the stored time.
do
	local again = assert(jobs.create({ name = "again", prompt = "x", when = "in 2h", cwd = "/home/u/proj" }, "x", "user", os.time()))
	local first_at = again.schedule.run_at
	fake.jump_wall(3600)
	assert(jobs.update(again.id, { when = "in 2h", new_time = true }, nil, os.time()))
	assert(again.schedule.run_at == first_at + 3600 and jobs.state(again.id).next_run == first_at + 3600, "pending: counted from now")
	jobs.pause(again.id, nil)
	jobs.state(again.id).done = true
	fake.jump_wall(3 * 3600)
	assert(jobs.update(again.id, { when = "in 2h", enabled = false }, "new prompt", os.time()))
	assert(again.schedule.run_at == first_at + 3600 and jobs.state(again.id).done == true, "a finished job edited elsewhere stays finished")
	assert(jobs.update(again.id, { when = "in 2h", enabled = true, new_time = true }, nil, os.time()))
	assert(again.schedule.run_at > os.time() and jobs.state(again.id).next_run == again.schedule.run_at, "finished: runs again")
	assert(jobs.state(again.id).done ~= true and again.enabled == true, "active again")
end
print("PASS F20 the same words re-arm a one-shot")

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
