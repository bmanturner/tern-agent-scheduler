-- 0.12.4, the bridge release: data saved by a newer Agent Scheduler (its own health, no Start fresh, nothing written),
-- a job's `requires`, meta.json and the backup taken on an upgrade, pruning to three backups, Start fresh moving files
-- into backups/, a meta.json from a newer version, and the Tern version Setup asks for.
tern.ui = {
	span = function(t, s) return { t = t, s = s } end,
	node = function(k, p, c) return { k = k, p = p, c = c } end,
	el = function(k, p, c) return { k = k, p = p, c = c } end,
	text = function(spans) return { k = "text", p = {}, c = spans } end,
	rule = function(spans) return { k = "rule", p = {}, c = spans } end,
	col = function(c) return { k = "col", p = {}, c = c } end,
	row = function(c) return { k = "row", p = {}, c = c } end,
	badge = function(label, tone) return { k = "badge", p = { label = label, tone = tone }, c = {} } end,
	button = function(text, p) local q = p or {}; q.text = text; return { k = "button", p = q, c = {} } end,
}
local jobs, runner, store, validate = __mods.jobs, __mods.runner, __mods.store, __mods.validate
local L, A = __mods.mgr_list, __mods.mgr_actions

local COMMIT = "abc1234def5678abc1234def5678abc1234def56"
fake.dirs["/home/u/proj"] = true
fake.write(fake.omp_bin, "binary")
fake.write("plugin.toml", 'schema = 1\nid = "tern-agent-scheduler"\nname = "Agent Scheduler"\nversion = "0.12.4"\n\n[[blocks]]\nid = "manager"\n')
fake.write("/p/.tern-origin.json", '{"url":"https://github.com/bmanturner/tern-agent-scheduler","commit":"' .. COMMIT .. '"}')
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))

local NEWER_COPY = "Saved by a newer Agent Scheduler. Reinstall that version to run your jobs; nothing was changed."
local SAVE_FAILED_COPY = "Agent Scheduler can't save right now. Check Setup."

local function find(node, pred)
	if type(node) ~= "table" then return nil end
	if node.p ~= nil and pred(node) then return node end
	for _, c in node.c or {} do
		local hit = find(c, pred)
		if hit then return hit end
	end
	return nil
end
local function button(node, act)
	return find(node, function(n) return n.k == "button" and n.p.actions ~= nil and n.p.actions.click == act end)
end
local function ctx_text(node)
	local n = find(node, function(n) return n.p.key == "ctx" end)
	return n and n.c and n.c[1] and n.c[1].t
end
local function mkstate()
	return {
		cx = { pane = 123, cols = 100, render = function() end },
		pane_id = "123", mode = "list", looked_at = os.time(),
		seen_results = {}, seen_pending = {}, sel_idx = 1, folds = {},
		notice_at = 0, example_sel = 1,
	}
end
local function setup_row(id, rows)
	for _, r in ipairs(rows or runner.health().setup) do
		if r.id == id then return r end
	end
	return nil
end
local function backups()
	local ok, list = pcall(tern.fs.list, "/d/backups")
	return if ok then table.concat(list, ",") else ""
end
-- paths under `prefix`, relative to it, sorted
local function files_under(prefix)
	local out = {}
	for p in pairs(fake.files) do
		if p:sub(1, #prefix) == prefix then table.insert(out, p:sub(#prefix + 1)) end
	end
	table.sort(out)
	return table.concat(out, ",")
end
local function job(id, name, extra)
	local j = {
		id = id, name = name, schedule = { kind = "manual", input = "manual" }, role = "default", cwd = "/home/u/proj",
		approval = "yolo", max_runtime_s = 1800, enabled = true, created_by = "user", created_at = 1760000000, updated_at = 1760000000,
	}
	for k, v in pairs(extra or {}) do j[k] = v end
	return j
end
local function stored_job(id)
	fake.settle()
	for _, j in ipairs(tern.json.decode(fake.files["/d/jobs.json"]).jobs) do
		if j.id == id then return j end
	end
	return nil
end

-- 1. Data saved by a newer version (format 2): its own health and banner, no Start fresh, and nothing is written.
local NEWER = {
	["/d/jobs.json"] = '{"format":2,"seq":1,"jobs":[]}',
	["/d/state.json"] = '{"format":2,"jobs":{}}',
	["/d/settings.json"] = '{"format":2}',
}
for path, text in pairs(NEWER) do
	fake.write(path, text)
end
runner.load()
fake.advance(10000)
assert(store.health() == "newer" and runner.health().health == "newer", "newer health: " .. store.health())
assert(jobs.paused_all() == true, "jobs pause")
local state = mkstate()
local _, dock = L.view(state)
assert(ctx_text(dock) == NEWER_COPY, "banner: " .. tostring(ctx_text(dock)))
assert(button(dock, "start_fresh") == nil, "no Start fresh for valid newer data")
assert(button(dock, "open_data") ~= nil, "Open data folder stays")
local newer_row = setup_row("data_newer")
assert(newer_row ~= nil and newer_row.ok == false and newer_row.text == NEWER_COPY, "Setup copy matches the banner")
assert(setup_row("data").ok ~= false, "the folder itself is fine")
local refused
jobs.start_fresh(os.time(), function(moved)
	refused = moved == false
end)
assert(refused, "start fresh refuses newer data")
local saved, why = jobs.set_settings({ max_concurrent = 3 })
assert(saved == false and why == SAVE_FAILED_COPY, "settings refused: " .. tostring(why))
assert(jobs.save_state() == false, "state refused")
fake.advance(5000)
for path, text in pairs(NEWER) do
	assert(fake.files[path] == text, "untouched: " .. path)
	assert(fake.files[path .. ".bak"] == nil, "no backup copy written: " .. path)
end
for path in pairs(fake.files) do
	assert(not path:find("^/d/backups/") and path ~= "/d/meta.json" and not path:find("^/d/%a+%.json%.corrupt%-"), "written: " .. path)
end
print("PASS data saved by a newer version: own health and banner, no Start fresh, nothing written")

-- 2. A first load without meta.json (0.12.3's data): the data is backed up first, then meta.json is written.
for path in pairs(NEWER) do
	fake.files[path] = nil
end
local J1, J2 = "j_aaaaaaa1", "j_aaaaaaa2"
local OLD = {
	["jobs.json"] = tern.json.encode({ format = 1, seq = 2, jobs = { job(J1, "Nightly tests"), job(J2, "Docs link check") } }),
	["state.json"] = '{"format":1,"inflight":[],"jobs":{}}',
	["settings.json"] = '{"format":1,"max_concurrent":2,"welcomed":true}', -- welcomed: no later settings write
	["ledger/" .. J1 .. ".jsonl"] = tern.json.encode({
		run_id = "r_aaaaaaa1_1760000000", job_id = J1, job_name = "Nightly tests", trigger = "schedule", slot = 1760000000,
		state = "finished", state_since = 1760000600, created = 1760000000, started = 1760000005, ended = 1760000600,
		summary = "All tests pass.", role = "default", cwd = "/home/u/proj",
	}) .. "\n",
	["prompts/" .. J1 .. ".md"] = "Run the test suite.",
	["prompts/" .. J2 .. ".md"] = "Check the docs for broken links.",
}
for rel, text in pairs(OLD) do
	fake.write("/d/" .. rel, text)
end
fake.write("/d/prompts/1760000000-ab12cd34.md", "a ctrl+o draft") -- not a job prompt
fake.write("/d/prompts/pasted.png", "png")
fake.write("/d/jobs.json.bak", "an older copy")
local t_first = os.time()
assert(jobs.load(t_first) == "ok", "0.12.3 data loads")
assert(fake.files["/d/meta.json"] == nil and files_under("/d/backups/") == "", "the copy runs on later ticks")
fake.advance(1000)
local first = "unknown-" .. t_first
assert(backups() == first, "one backup: " .. backups())
local dir = "/d/backups/" .. first .. "/"
assert(
	files_under(dir) == "jobs.json,ledger/" .. J1 .. ".jsonl,prompts/" .. J1 .. ".md,prompts/" .. J2 .. ".md,settings.json,state.json",
	"backed up: " .. files_under(dir)
)
for rel, text in pairs(OLD) do
	if rel ~= "state.json" then -- the scheduler may have saved state since
		assert(fake.files[dir .. rel] == text, "same bytes: " .. rel)
	end
end
assert(tern.json.decode(fake.files[dir .. "state.json"]).format == 1, "state backed up")
local m = tern.json.decode(fake.files["/d/meta.json"])
assert(m.format == 1 and m.version == "0.12.4" and m.commit == COMMIT and m.saved_at >= t_first, "meta.json: " .. fake.files["/d/meta.json"])
jobs.load(os.time())
fake.advance(1000)
assert(backups() == first, "the same version takes no second backup")
print("PASS a first load without meta.json backs up jobs, state, settings, ledger and job prompts, then writes meta.json")

-- 3. Every upgrade takes a backup; the three newest are kept.
local names = {}
for k = 1, 3 do
	fake.advance(60000)
	local v = "0.12." .. k
	fake.write("/d/meta.json", tern.json.encode({ format = 1, version = v, saved_at = os.time() }))
	table.insert(names, v .. "-" .. os.time())
	jobs.load(os.time())
	fake.advance(1000)
	assert(tern.json.decode(fake.files["/d/meta.json"]).version == "0.12.4", "meta.json records this version")
end
assert(backups() == table.concat(names, ","), "the oldest is pruned: " .. backups())
assert(fake.files["/d/backups/" .. names[3] .. "/jobs.json"] == OLD["jobs.json"], "the newest holds the data")
print("PASS a fourth backup prunes the oldest")

-- 4. Start fresh moves damaged files into backups/ instead of deleting them.
fake.write("/d/jobs.json", "not json")
fake.write("/d/jobs.json.bak", "not json either")
jobs.load(os.time())
assert(store.health() == "damaged", "damaged: " .. store.health())
state = mkstate()
_, dock = L.view(state)
assert(button(dock, "start_fresh") ~= nil, "damaged data offers Start fresh")
local toasts = {}
state.cx.toast = function(_, level, text, sub) table.insert(toasts, { level = level, text = text, sub = sub }) end
local t_fresh = os.time()
A.start_fresh(state)
assert(#toasts == 0 and state.notice == nil, "no word before the copies are on disk")
fake.settle()
local moved = "/d/backups/0.12.4-" .. t_fresh .. "/"
assert(files_under(moved) == "jobs.json,jobs.json.bak", "moved: " .. files_under(moved))
assert(fake.files[moved .. "jobs.json"] == "not json" and fake.files[moved .. "jobs.json.bak"] == "not json either", "bytes kept")
assert(fake.files["/d/jobs.json"] == nil and fake.files["/d/jobs.json.bak"] == nil, "moved, not copied")
assert(store.health() == "ok", "writable again")
assert(#toasts == 0 and state.notice == "Started fresh. The damaged files were moved to the backups folder.", "said on the manager's notice line, not in a toast: " .. tostring(state.notice))
assert(backups() == names[2] .. "," .. names[3] .. ",0.12.4-" .. t_fresh, "three kept: " .. backups())
print("PASS Start fresh moves the damaged files into backups/")

-- 5. A job that requires a feature this version doesn't know needs fixing and never runs; edits keep `requires`.
assert(validate.KNOWN_FEATURES.probe == nil, "this version doesn't know the probe feature")
validate.KNOWN_FEATURES.probe = true -- as a later version that knows the feature would
local J3, J4, J5, J6 = "j_aaaaaaa3", "j_aaaaaaa4", "j_aaaaaaa5", "j_aaaaaaa6"
fake.write("/d/jobs.json", tern.json.encode({ format = 1, seq = 6, jobs = {
	job(J3, "Plain"),
	job(J4, "In a worktree", { requires = { "worktree" }, schedule = { kind = "interval", secs = 300, anchor_at = os.time() - 600, input = "every 5m" } }),
	job(J5, "Knows probe", { requires = { "probe" } }),
	job(J6, "Odd approval", { approval = "sometimes" }),
} }))
for _, id in ipairs({ J3, J4, J5 }) do
	fake.write("/d/prompts/" .. id .. ".md", "x")
end
jobs.load(os.time())
assert(store.health() == "ok", "loads")
local bad = {}
for _, b in ipairs(jobs.invalid()) do
	bad[b.id] = b.error
end
assert(bad[J4] == "Made with a newer Agent Scheduler. Update Agent Scheduler to run it.", "needs fixing: " .. tostring(bad[J4]))
assert(bad[J6] == "Invalid approval mode." and bad[J5] == nil and bad[J3] == nil, "other reasons stay as they were")
assert(jobs.get(J4) == nil and jobs.get(J5) ~= nil, "only the unknown feature is refused")
-- the hint under the list when the job is selected
local function hint_for(id)
	local st = mkstate()
	for _, r in L.model(st).flat do
		if r.kind == "invalid" and r.key == id then
			st.sel = { sec = r.sec, key = r.key }
		end
	end
	local _, d = L.view(st)
	return ctx_text(d)
end
assert(hint_for(J4) == "This job was made with a newer Agent Scheduler. Update Agent Scheduler to run it; dd removes it.", "hint: " .. tostring(hint_for(J4)))
assert(hint_for(J6) == "This job can't be read: Invalid approval mode. dd removes it, or open the data folder to fix jobs.json.", "hint: " .. tostring(hint_for(J6)))
local edited = jobs.update(J5, { name = "Knows probe, renamed" }, nil, os.time())
assert(edited ~= nil, "edit saved")
local kept = stored_job(J5)
assert(kept.name == "Knows probe, renamed" and #kept.requires == 1 and kept.requires[1] == "probe", "edits keep requires")
assert(stored_job(J4).requires[1] == "worktree", "the newer job is kept as it was")
validate.KNOWN_FEATURES.probe = nil
assert(runner.run_now(J4) == false, "can't run it by hand")
fake.advance(10 * 60000)
assert(fake.files["/d/ledger/" .. J4 .. ".jsonl"] == nil, "never scheduled")
for _, argv in ipairs(fake.calls_of("new")) do
	assert(not fake.join(argv):find(J4, 1, true), "never launched")
end
print("PASS a job that requires an unknown feature needs fixing with its own hint and never runs; edits keep requires")

-- 6. meta.json from a newer version: still format 1 data, so jobs run; Setup says which version last used it.
local NEWER_META = tern.json.encode({ format = 1, version = "0.13.0", commit = "fedcba9876543210fedcba9876543210fedcba98", saved_at = os.time() })
fake.write("/d/meta.json", NEWER_META)
local before = backups()
jobs.load(os.time())
fake.advance(1000)
local note = setup_row("data_version")
assert(note ~= nil and note.ok == nil and note.text == "Data was last used by Agent Scheduler 0.13.0.", "Setup row: " .. tostring(note and note.text))
assert(setup_row("version").text == "Agent Scheduler 0.12.4 (abc1234)", "version row: " .. setup_row("version").text)
assert(fake.files["/d/meta.json"] == NEWER_META and backups() == before, "nothing recorded or backed up")
assert(store.health() == "ok" and jobs.paused_all() == false, "never blocks")
assert(runner.run_now(J3))
assert(fake.run_until(function()
	for _, r in ipairs(runner.inflight()) do
		if r.job_id == J3 and r.state == "running" then return true end
	end
	return false
end, 30000, 500), "the job runs")
print("PASS meta.json from a newer version shows in Setup and jobs still run")

-- 7. Setup flags a Tern older than the one Agent Scheduler is built and tested on.
local function tern_row(version)
	fake.installed[fake.tern_bin] = version .. "\n"
	local rows = nil
	runner.check_setup(function(r) rows = r end)
	assert(fake.run_until(function() return rows ~= nil end, 30000, 500), "setup checked")
	return setup_row("tern", rows)
end
local old = tern_row("tern 1.0.7 (test)")
assert(old.ok == false and old.text == "Agent Scheduler is built and tested on Tern 1.0.8. Update Tern.", "1.0.7: " .. old.text)
local current = tern_row("tern 1.0.8 (test)")
assert(current.ok == true and current.text == "tern 1.0.8 (test)", "1.0.8: " .. current.text)
print("PASS Setup flags Tern 1.0.7 and passes Tern 1.0.8")

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
