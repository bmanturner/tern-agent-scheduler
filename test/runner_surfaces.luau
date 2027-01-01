-- The palette and Carly on every attached host (0.14): job pickers grouped by host, requests sent to the job's own
-- host with the host's real answer in the toast, "Change a job…" (job_edit for direct changes, the manager's Edit
-- form for the rest), Carly's exports across hosts and job_edit, and the manager seeded from {"edit", …} args.
-- lib/link and lib/wsnap are stubbed on their module tables: hosts and answers are scripted here.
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
local link, wsnap, status = __mods.link, __mods.wsnap, __mods.status
local commands, carly = __mods.commands, __mods.carly

-- ---------- scripted hosts ----------
local HOSTS = {
	{ id = "local", name = "mac", kind = "local", state = "ok", current = true },
	{ id = 7, name = "devbox", kind = "remote", state = "ok", current = false },
	{ id = 9, name = "oldbox", kind = "remote", state = "outdated", current = false },
}
local SNAPS = {
	["local"] = {
		format = 1,
		jobs = {
			{ id = "j_local001", name = "Nightly tests", when = "daily 09:00", folder = "~/app", role = "default", enabled = true },
			{ id = "j_local002", name = "Weekly report", when = "manual", folder = "~/app", role = "smol", enabled = false },
		},
		inflight = {},
	},
	[7] = {
		format = 1,
		jobs = {
			{ id = "j_remote01", name = "Remote nightly", when = "every 2h", folder = "/home/me/app", role = "default", enabled = true },
		},
		inflight = {},
	},
}
local hosts_now = HOSTS
wsnap.hosts = function() return hosts_now end
wsnap.get = function(h) return SNAPS[if h == nil then "local" else h], {} end
wsnap.poll = function() return false end
wsnap.sync_all = function(cx, cb) if cb then cb(false, cx) end end
wsnap.sync = function(cx, _h, cb) if cb then cb(false, cx) end end

-- ---------- scripted transport ----------
local sent = {}
local answers = {}
link.send = function(cx, host, op, payload, cb, _opts)
	table.insert(sent, { host = host, op = op, payload = payload })
	local f = answers[op]
	local reply = if f then f(host, payload) else { ok = true, rev = 1 }
	if cb then cb(reply, cx) end
end
link.later = function(fn) fn(nil) end
local function last_sent() return sent[#sent] end

-- ---------- a window ----------
local toasts, opened, switched = {}, {}, {}
local picks, prompts = {}, {}
local current = { id = 1, name = "mac", kind = "local" }
local pane_dir = "/Users/me/app"
local function window()
	local cx
	cx = {
		hosts = {
			current = function(_self) return current end,
			switch = function(_self, h) table.insert(switched, h) end,
			list = function(_self) return {} end,
		},
		session = {
			focused = function(_self) return 5 end,
			pane = function(_self, _p) return { cwd = pane_dir } end,
			resolve = function(_self, _id) return nil end,
		},
		new_block = function(_self, kind, args, how)
			table.insert(opened, { kind = kind, args = args, how = how })
			return 1
		end,
		toast = function(_self, level, text, sub) table.insert(toasts, { level = level, text = text, sub = sub }) end,
		pick = function(_self, opts)
			return { next = function(_aw, fn) fn(table.remove(picks, 1)(opts.items), nil, cx) end }
		end,
		prompt = function(_self, opts)
			return { next = function(_aw, fn) fn(table.remove(prompts, 1)(opts), nil, cx) end }
		end,
	}
	return cx
end
local function last_toast() return toasts[#toasts] end
local function choose(label)
	return function(items)
		for _, it in items do
			if it.label == label then
				return it
			end
		end
		error("no item " .. label)
	end
end
local function answer(text) return function(_opts) return text end end

local defs = {}
tern.command = function(def) defs[def.id] = def end
tern.files = { button = function(_def) end }
commands.register()

-- ---------- pickers ----------
local seen
table.insert(picks, function(items) seen = items; return nil end)
defs["run-job-now"].run(window())
assert(#seen == 3, "jobs from both ok hosts, none from the outdated one: " .. #seen)
assert(seen[1].group == "mac" and seen[2].group == "mac" and seen[3].group == "devbox", "grouped by host, this machine first")
assert(seen[1].host == "local" and seen[3].host == 7, "each item carries its host")
hosts_now = { HOSTS[1] }
table.insert(picks, function(items) seen = items; return nil end)
defs["run-job-now"].run(window())
assert(#seen == 2 and seen[1].group == "Active" and seen[2].group == "Paused", "one host: grouped by state")
hosts_now = HOSTS
print("PASS job pickers list every ok host, grouped by host when there are several")

-- ---------- run now on a remote host, with the host's answer ----------
table.insert(picks, choose("Remote nightly"))
defs["run-job-now"].run(window())
local s = last_sent()
assert(s.op == "run_now" and s.host == 7 and s.payload.job_id == "j_remote01", "run_now goes to the job's host")
assert(s.payload.expires == nil and s.payload.window == nil, "no expiry or window in the payload")
assert(last_toast().text == "Starting Remote nightly", "toast: " .. tostring(last_toast().text))
answers.run_now = function() return { ok = false, code = "already_running", error = "A run is already in progress." } end
table.insert(picks, choose("Nightly tests"))
defs["run-job-now"].run(window())
assert(last_sent().host == "local", "a local job goes to this machine")
assert(last_toast().level == "error" and last_toast().text == "Nightly tests" and last_toast().sub == "A run is already in progress.", "refusal shown")
answers.run_now = nil
print("PASS Run a job now sends to the job's host and shows the host's real answer")

-- ---------- go to the run that needs you, on the clicked widget's host ----------
status.recompute = function(_now) end
status.needs = function()
	return { { run_id = "r_l", job_name = "Local" }, { run_id = "r_r", job_name = "Remote", host = 7, host_name = "devbox" } }
end
defs["go-to-needs-you"].run(window())
assert(last_sent().op == "focus_run" and last_sent().host == "local" and last_sent().payload.run_id == "r_l", "local window: local run")
current = { id = 7, name = "devbox", kind = "remote" }
defs["go-to-needs-you"].run(window())
assert(last_sent().host == 7 and last_sent().payload.run_id == "r_r", "remote host's widget: that host's run")
current = { id = 1, name = "mac", kind = "local" }
print("PASS Go to run that needs you uses the window's current host")

-- ---------- Change a job… ----------
local function change(job, what, text)
	table.insert(picks, choose(job))
	table.insert(picks, choose(what))
	if text ~= nil then
		table.insert(prompts, answer(text))
	end
	local n = #sent
	defs["change-job"].run(window())
	return if #sent > n then sent[#sent] else nil
end
local cases = {
	{ "Nightly tests", "Pause", nil, "enabled", false, "Paused Nightly tests" },
	{ "Weekly report", "Resume", nil, "enabled", true, "Resumed Weekly report" },
	{ "Nightly tests", "Rename", "Morning tests", "name", "Morning tests", "Renamed Nightly tests to Morning tests" },
	{ "Nightly tests", "Change schedule", "weekdays 8am", "when", "weekdays 8am", "Nightly tests now runs weekdays 8am" },
	{ "Remote nightly", "Change role", "@smol", "role", "smol", "Remote nightly now uses @smol" },
	{ "Nightly tests", "Allow quiet results", nil, "quiet_ok", true, "Nightly tests may end quietly" },
	{ "Nightly tests", "Don't allow quiet results", nil, "quiet_ok", false, "Nightly tests now always reports" },
}
for _, c in cases do
	local e = change(c[1], c[2], c[3])
	assert(e ~= nil and e.op == "job_edit" and e.payload.who == "palette", c[2] .. " sends job_edit")
	assert(e.payload.changes[c[4]] == c[5], c[2] .. " changes " .. c[4])
	local n = 0
	for _ in e.payload.changes do
		n += 1
	end
	assert(n == 1, c[2] .. " changes one field")
	assert(last_toast().text == c[6], c[2] .. " toast: " .. tostring(last_toast().text))
	print(string.format("change-job %s -> job_edit {%s = %s} on %s", c[2], c[4], tostring(c[5]), tostring(e.host)))
end
assert(change("Nightly tests", "Rename", "Nightly tests") == nil, "an unchanged value sends nothing")
answers.job_edit = function() return { ok = false, code = "bad_when", error = "Couldn't read “sometimes”." } end
change("Nightly tests", "Change schedule", "sometimes")
assert(last_toast().level == "error" and last_toast().sub == "Couldn't read “sometimes”.", "host's validation error shown")
print("PASS Change a job… sends job_edit for each direct change")

-- needs_form and "Something else…" open the manager on the job's host with edit args.
local ARGS = { "edit", "/home/me/app", "j_remote01", '{"prompt":"x"}' }
answers.job_edit = function() return { ok = false, code = "needs_form", error = "That change needs the manager.", args = ARGS } end
change("Remote nightly", "Rename", "Remote nightly 2")
local o = opened[#opened]
assert(switched[#switched] == 7, "switched to the job's host first")
assert(o.kind == "tern-agent-scheduler.manager" and o.how == "tab" and o.args == ARGS, "manager opened with the reply's args")
answers.job_edit = nil
local n_sent = #sent
change("Nightly tests", "Something else…", nil)
o = opened[#opened]
assert(#sent == n_sent, "Something else… sends nothing")
assert(o.args[1] == "edit" and o.args[2] == "~/app" and o.args[3] == "j_local001" and o.args[4] == "{}", "Something else… edit args")
assert(#switched == 1, "a local job on a local window doesn't switch hosts")
print("PASS needs_form and Something else… open the manager's Edit form on the job's host")

-- ---------- Carly ----------
local function call()
	local c = { cancelled = false }
	function c:reply(v) self.result = v end
	function c:fail(m) self.err = m end
	function c:wait(ms) return { waited = ms } end
	return c
end

local c1 = call()
carly.jobs_list(window(), c1)
assert(#c1.result == 3, "rows from both ok hosts")
for _, r in c1.result do
	print(string.format("jobs_list %s @ %s: %s", r.name, r.host, r.state))
end
local c2 = call()
carly.jobs_list({ host = "devbox" }, window(), c2)
assert(#c2.result == 1 and c2.result[1].host == "devbox", "host filter")
local c3 = call()
carly.jobs_list("oldbox", window(), c3)
assert(c3.err == "Update Agent Scheduler on oldbox.", "outdated host named: " .. tostring(c3.err))
print("PASS jobs_list gathers every ok host and names each row's host")

-- job_edit, direct
local c4 = call()
carly.job_edit("nightly t", { when = "daily 9am", paused = true }, window(), c4)
local e = last_sent()
assert(e.op == "job_edit" and e.host == "local" and e.payload.job_id == "j_local001" and e.payload.who == "carly", "job_edit sent")
assert(e.payload.changes.when == "daily 9am" and e.payload.changes.enabled == false and e.payload.changes.paused == nil, "paused becomes enabled")
assert(c4.result.text == "Changed Nightly tests.", "direct: " .. tostring(c4.result.text))
-- job_edit, through the manager, as a named table on a named host
answers.job_edit = function(_h, p)
	return { ok = false, code = "needs_form", error = "That change needs the manager.", args = { "edit", "/home/me/app", p.job_id, tern.json.encode(p.changes) } }
end
local n_open = #opened
local c5 = call()
carly.job_edit({ name = "Remote nightly", approval = "Hands-off", host = "devbox" }, window(), c5)
e = last_sent()
assert(e.host == 7 and e.payload.changes.approval == "Hands-off", "escalating change sent to its host")
assert(#opened == n_open + 1 and opened[#opened].args[1] == "edit" and opened[#opened].args[3] == "j_remote01", "manager opened with the change")
assert(c5.result.text == "Opened the manager with the change filled in. Save it there to apply it.", "form: " .. tostring(c5.result.text))
answers.job_edit = nil
local c6 = call()
carly.job_edit("Nightly tests", { colour = "blue" }, window(), c6)
assert(c6.err ~= nil and string.find(c6.err, "Unknown field “colour”", 1, true), "unknown field refused")
print("PASS Carly job_edit applies direct changes and opens the manager for the rest")

-- job_add with no folder on a focused remote pane goes to that host, in that pane's folder.
current = { id = 7, name = "devbox", kind = "remote" }
pane_dir = "/home/me/proj"
answers.carly_create = function(_h, p)
	return { ok = true, rev = 3, name = "Check", when = p.when, next = "", folder = p.folder, role = "@default", approval = "Hands-off", only_when = "always", quiet_ok = false }
end
local c7 = call()
carly.job_add({ prompt = "Check the build", when = "daily 09:00" }, window(), c7)
e = last_sent()
assert(e.op == "carly_create" and e.host == 7 and e.payload.folder == "/home/me/proj", "remote pane's host and folder")
assert(e.payload.reply == nil and e.payload.expires == nil, "no reply file or expiry")
assert(c7.result ~= nil and c7.result.host == "devbox" and c7.result.rev == nil, "reply names the host")
-- With a folder and no host, the job goes to this machine.
local c8 = call()
carly.job_add({ prompt = "Check the build", when = "daily 09:00", folder = "~/app" }, window(), c8)
assert(last_sent().host == "local" and c8.result.host == "mac", "a folder without host: this machine")
current = { id = 1, name = "mac", kind = "local" }
answers.carly_create = nil
print("PASS job_add on a focused remote pane targets that host and its folder")

-- ---------- this machine's host half reloading (or older): listed from its files, actions get link's answer ----------
hosts_now = { { id = "local", name = "mac", kind = "local", state = "outdated", current = true }, HOSTS[2] }
local RESTARTING = link.message("old_host", nil, "local")
answers.run_now = function(h) return if h == "local" then { ok = false, code = "old_host", error = RESTARTING } else { ok = true, rev = 1 } end
table.insert(picks, function(items) seen = items; return nil end)
defs["run-job-now"].run(window())
assert(#seen == 3 and seen[1].host == "local" and seen[1].group == "mac", "this machine's jobs still listed: " .. #seen)
table.insert(picks, choose("Nightly tests"))
defs["run-job-now"].run(window())
assert(last_sent().host == "local" and last_sent().op == "run_now", "still sent to this machine")
assert(last_toast().level == "error" and last_toast().sub == RESTARTING, "restarting: " .. tostring(last_toast().sub))
local c9 = call()
carly.jobs_list(window(), c9)
assert(c9.result ~= nil and #c9.result == 3 and c9.result[1].host == "mac", "Carly lists this machine's jobs too")
local c10 = call()
carly.job_run("Nightly tests", window(), c10)
assert(c10.err == RESTARTING, "Carly: " .. tostring(c10.err))
answers.run_now = nil
hosts_now = HOSTS
print("PASS while this machine's host half restarts, jobs are listed from its files and actions say " .. RESTARTING)

-- ---------- an export that has started always sends, even when Carly closes ----------
local later_q = {}
link.later = function(fn) table.insert(later_q, fn) end
local c11 = call()
carly.job_pause("Nightly tests", true, window(), c11)
c11.cancelled = true -- Carly closed before the request went out
local n11 = #sent
for _, fn in later_q do
	fn(nil)
end
later_q = {}
link.later = function(fn) fn(nil) end
assert(#sent == n11 + 1 and last_sent().op == "pause" and last_sent().payload.job_id == "j_local001", "request sent")
assert(c11.result == nil and c11.err == nil, "no answer to a cancelled call")
print("PASS a cancelled export still sends its request and only drops the answer")

-- ---------- the manager seeded from edit args ----------
local jobs, runner, F = __mods.jobs, __mods.runner, __mods.mgr_form
F.refresh_roles = function(_state) end
fake.dirs["/home/u/proj"] = true
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))
runner.load()
local job = jobs.create({ name = "Review", when = "every 2h", cwd = "/home/u/proj" }, "review the PRs", "user", os.time())
assert(job ~= nil, "job created")
local manager = __mods.manager
local function block_cx()
	return { pane = 41, cols = 100, render = function() end, status = function() end, focus = function() end }
end
local state = manager.init(block_cx(), { "edit", "/home/u/proj", job.id, '{"approval":"write","when":"daily 08:00","quiet_ok":true}' }, nil)
local form = state.form
assert(state.mode == "form" and form ~= nil and form.id == job.id, "Edit form open")
assert(form.when.text == "daily 08:00" and form.approval == "write" and form.quiet_ok == true, "changes filled in")
assert(form.name.text == "Review" and form.prompt.text == "review the PRs", "the rest as saved")
assert(F.dirty(form), "unsaved")
assert(form.focus == "when" and form.editing == nil, "focus on the first changed row, no editor open")
assert(jobs.get(job.id).approval ~= "write", "nothing saved")
print("PASS edit args open the Edit form with the change filled in, unsaved, focus " .. tostring(form.focus))

local gone = manager.init(block_cx(), { "edit", "", "j_gone0000", "{}" }, nil)
assert(gone.mode == "list" and gone.form == nil, "unknown job: the list")
assert(gone.notice == "That job doesn't exist any more.", "notice: " .. tostring(gone.notice))
print("PASS edit args for a job that's gone show the list and say so")

-- ---------- an open Edit form saves only what was changed in it ----------
local textfield = __mods.textfield
local saved_toasts = {}
local scx = block_cx()
scx.toast = function(_self, level, text, sub) table.insert(saved_toasts, { level = level, text = text, sub = sub }) end
local other = jobs.create({ name = "Digest", when = "every 2h", cwd = "/home/u/proj", quiet_ok = false }, "digest", "user", os.time())
assert(other ~= nil, "second job created")
local st = manager.init(scx, { "edit", "/home/u/proj", other.id, "{}" }, nil)
assert(st.form ~= nil and st.form.name.text == "Digest", "form open")
-- While the form is open, Carly renames and pauses the job and turns on quiet results.
local t0 = os.time()
assert(jobs.update(other.id, { name = "Renamed by Carly", enabled = false, quiet_ok = true }, nil, t0, { who = "carly", at = t0, keys = { "enabled", "name", "quiet_ok" } }))
-- The user changes the name and the schedule in the form, then saves.
textfield.set(st.form.name, "Digest v2")
textfield.set(st.form.when, "daily 07:00")
F.save(st, false)
fake.run_until(function() return st.mode ~= "form" end, 5000)
assert(st.mode ~= "form", "saved")
local after: any = jobs.get(other.id)
assert(after.name == "Digest v2", "a field changed in both places takes the form's value: " .. tostring(after.name))
assert(after.schedule.input == "daily 07:00", "the form's change saved")
assert(after.enabled == false and after.quiet_ok == true, "Carly's other changes kept")
local tst = saved_toasts[#saved_toasts]
assert(tst.text == "Saved Digest v2 (paused)" and tst.sub == "It was also changed by Carly; those changes were kept.", "toast: " .. tostring(tst.text) .. " / " .. tostring(tst.sub))
print("PASS " .. tst.text .. ": " .. tst.sub)
-- With no change elsewhere, Save says what it always did.
local st2 = manager.init(scx, { "edit", "/home/u/proj", other.id, "{}" }, nil)
textfield.set(st2.form.when, "daily 08:00")
F.save(st2, false)
fake.run_until(function() return st2.mode ~= "form" end, 5000)
tst = saved_toasts[#saved_toasts]
assert(tst.sub == "Press space to resume it.", "plain save toast: " .. tostring(tst.sub))
print("PASS a save with no change elsewhere keeps its usual toast")

-- A one-shot's When: the hint shows the stored time until the words are picked again; Save then stores a new time,
-- also for a finished one-shot picked again with the same words.
do
	local C = __mods.mgr_common
	local function hint_has(form, at)
		return F.preview(form):find(C.abs(at), 1, true) ~= nil
	end
	local soon = assert(jobs.create({ name = "Soon once", when = "in 2h", cwd = "/home/u/proj" }, "x", "user", os.time()))
	local stored = soon.schedule.run_at
	fake.jump_wall(3600)
	local s = manager.init(scx, { "edit", "/home/u/proj", soon.id, "{}" }, nil)
	assert(hint_has(s.form, stored) and F.input(s.form).new_time == false, "stored time: " .. F.preview(s.form))
	F.set_when(s, "in 2h")
	assert(hint_has(s.form, stored + 3600) and F.input(s.form).new_time == true, "picked again: " .. F.preview(s.form))
	local back = { cx = s.cx }
	assert(F.restore(back, F.snapshot(s.form)) and hint_has(back.form, stored + 3600), "kept across a reload")
	print("PASS a one-shot's When hint shows the time Save stores")
	jobs.pause(soon.id, nil)
	jobs.state(soon.id).done = true
	fake.jump_wall(2 * 3600)
	local s2 = manager.init(scx, { "edit", "/home/u/proj", soon.id, "{}" }, nil)
	assert(hint_has(s2.form, stored) and F.input(s2.form).new_time == false, "finished: its past time")
	-- moving the caret picks nothing, and Esc puts back both the text and the pick
	s2.form.focus = "when"
	F.key(s2, { name = "enter" })
	assert(s2.form.editing ~= nil and s2.form.editing.row == "when", "When is being edited")
	F.key(s2, { name = "left" })
	F.key(s2, { name = "home" })
	F.key(s2, { name = "enter" })
	assert(s2.form.editing == nil and F.input(s2.form).new_time ~= true, "caret moves pick nothing")
	F.key(s2, { name = "enter" })
	F.key(s2, { name = "x", text = "x" })
	assert(F.input(s2.form).new_time == true, "typing picks")
	F.key(s2, { name = "escape" })
	assert(s2.form.when.text == "in 2h" and F.input(s2.form).new_time ~= true, "Esc puts back the text and the pick")
	print("PASS moving the caret in When, or Esc, picks no new time")
	F.set_when(s2, "in 2h")
	F.save(s2, false)
	fake.run_until(function()
		return s2.mode ~= "form"
	end, 5000)
	local j: any = jobs.get(soon.id)
	assert(j.schedule.run_at > os.time() and j.enabled ~= false and jobs.state(soon.id).done ~= true, "armed again: " .. tostring(j.schedule.run_at))
end
print("PASS a finished one-shot picked again with the same words runs again")

-- The form's Profile row: omp's default and each named profile; picking one reads that profile's roles; kept in the
-- saved manager state; saved with the job.
do
	fake.dirs["/home/u/.omp/profiles"] = true
	fake.dirs["/home/u/.omp/profiles/work"] = true
	fake.dirs["/home/u/.omp/profiles/work/agent"] = true
	fake.profile_roles.work = '{"key":"modelRoles","value":{"default":"x/work","review":"x/review"},"type":"record"}'
	__mods.profiles.forget()
	F.refresh_roles = __mods.mgr_form_folder.refresh_roles -- read roles for real (stubbed above)
	local pj = assert(jobs.create({ name = "Profiled", prompt = "x", when = "manual", cwd = "/home/u/proj" }, "x", "user", os.time()))
	local s = manager.init(scx, { "edit", "/home/u/proj", pj.id, "{}" }, nil)
	local row = __mods.mgr_prefs.find(F.sections(s), "profile")
	assert(row ~= nil and row.control.value == "default", "the row, on the default")
	local values = {}
	for _, o in row.control.options do
		table.insert(values, o.value)
	end
	assert(table.concat(values, ",") == "default,work", "options: " .. table.concat(values, ","))
	fake.run_until(function()
		return s.form.roles ~= nil
	end, 10000)
	assert(table.find(s.form.roles, "review") == nil, "the default profile's roles")
	F.event(s, { ev = "change", item = "profile", value = "work" })
	assert(s.form.profile == "work" and s.form.roles_for == "work|/home/u/proj", "roles read again for the profile")
	fake.run_until(function()
		return s.form.roles ~= nil
	end, 10000)
	assert(table.find(s.form.roles, "review") ~= nil, "the profile's roles: " .. table.concat(s.form.roles, ","))
	local back = { cx = s.cx }
	assert(F.restore(back, F.snapshot(s.form)) and back.form.profile == "work", "kept across a reload")
	F.set_role(s, "review")
	F.save(s, false)
	fake.run_until(function()
		return s.mode ~= "form"
	end, 5000)
	local saved: any = jobs.get(pj.id)
	assert(saved.profile == "work" and saved.role == "review", "saved: " .. tostring(saved.profile) .. " @" .. tostring(saved.role))
end
print("PASS the form's Profile row lists profiles, reloads the role list, is kept across a reload and saved")

-- A job's extensions have no form row: an Edit form keeps them on Save, a reload keeps them, a copy takes them, and the
-- details show them under Agent.
do
	fake.write("/home/u/ext/guard.ts", "export default function () {}")
	fake.dirs["/home/u/ext/pack"] = true
	local xj = assert(jobs.create({ name = "Extended", prompt = "x", when = "manual", cwd = "/home/u/proj", extensions = { "/home/u/ext/guard.ts", "/home/u/ext/pack" } }, "x", "user", os.time()))
	local s = manager.init(scx, { "edit", "/home/u/proj", xj.id, "{}" }, nil)
	assert(table.concat(s.form.extensions, ",") == "/home/u/ext/guard.ts,/home/u/ext/pack" and not F.dirty(s.form), "carried, unchanged")
	local back = { cx = s.cx }
	assert(F.restore(back, F.snapshot(s.form)) and table.concat(back.form.extensions, ",") == "/home/u/ext/guard.ts,/home/u/ext/pack", "kept across a reload")
	-- a file gone since doesn't hold up saving another field: its run is blocked and says why
	fake.files["/home/u/ext/guard.ts"] = nil
	textfield.set(s.form.name, "Extended v2")
	F.save(s, false)
	fake.run_until(function()
		return s.mode ~= "form"
	end, 5000)
	local saved: any = jobs.get(xj.id)
	assert(saved.name == "Extended v2" and table.concat(saved.extensions, ",") == "/home/u/ext/guard.ts,/home/u/ext/pack", "saved with its extensions: " .. tostring(saved.name))
	fake.write("/home/u/ext/guard.ts", "export default function () {}")
	__mods.mgr_actions.duplicate(s, xj.id)
	assert(s.mode == "form" and s.form.id == nil and #s.form.extensions == 2, "the copy takes them")
	F.save(s, false)
	fake.run_until(function()
		return s.mode ~= "form"
	end, 5000)
	local copy: any = nil
	for _, j in jobs.list() do
		if j.name == "Extended v2 copy" then
			copy = j
		end
	end
	assert(copy ~= nil and copy.id ~= xj.id and #copy.extensions == 2 and table.find(copy.requires, "extensions") ~= nil, "the copy saved with them")
	s.mode, s.detail = "detail", { job_id = xj.id }
	local texts = {}
	local function walk(n)
		if type(n) ~= "table" then
			return
		end
		if type(n.t) == "string" then
			table.insert(texts, n.t)
		end
		for _, c in pairs(n) do
			walk(c)
		end
	end
	-- the ui calls the details make that this file doesn't stub: a node holding their arguments
	local ui_mt = getmetatable(tern.ui)
	setmetatable(tern.ui, { __index = function(_, name)
		return function(...)
			return { k = name, p = {}, c = table.pack(...) }
		end
	end })
	walk(table.pack(__mods.mgr_detail.view(s)))
	setmetatable(tern.ui, ui_mt)
	local at = table.find(texts, "Extensions")
	assert(at ~= nil and texts[at + 1] == "guard.ts, pack", "details: " .. tostring(at and texts[at + 1]))
end
print("PASS extensions: kept by the Edit form, a reload and a copy; the details list them")

-- A job's Runs session row (0.21.0): its placeholder is the Settings session; a job file's (or Carly's draft's) session
-- and notify fill the New job form, a reload keeps them, Save stores them, the details show the session, a bad name is
-- refused on the row and the Edit form clears it.
do
	local fields = tern.json.encode({ name = "Bridged", when = "manual", session = "Bridge runs", notify = "off" })
	local s = manager.init(scx, { "new", "/home/u/proj", "do it", fields }, nil)
	local row = __mods.mgr_prefs.find(F.sections(s), "session")
	assert(row ~= nil and row.label == "Runs session" and row.control.value == "Bridge runs" and row.control.placeholder == "Scheduled runs", "the row: " .. tostring(row and row.control.value))
	assert(s.form.notify == "off", "notify kept from the fields")
	local back = { cx = s.cx }
	assert(F.restore(back, F.snapshot(s.form)) and back.form.session.text == "Bridge runs" and back.form.notify == "off", "kept across a reload")
	F.save(s, false)
	fake.run_until(function()
		return s.mode ~= "form"
	end, 5000)
	local bj: any = nil
	for _, j in jobs.list() do
		if j.name == "Bridged" then
			bj = j
		end
	end
	assert(bj ~= nil and bj.session == "Bridge runs" and bj.notify == "off" and bj.requires == nil, "saved: " .. tostring(bj and bj.session))
	s.mode, s.detail = "detail", { job_id = bj.id }
	local texts = {}
	local function walk(n)
		if type(n) ~= "table" then
			return
		end
		if type(n.t) == "string" then
			table.insert(texts, n.t)
		end
		for _, c in pairs(n) do
			walk(c)
		end
	end
	local ui_mt = getmetatable(tern.ui)
	setmetatable(tern.ui, { __index = function(_, name)
		return function(...)
			return { k = name, p = {}, c = table.pack(...) }
		end
	end })
	walk(table.pack(__mods.mgr_detail.view(s)))
	setmetatable(tern.ui, ui_mt)
	local at = table.find(texts, "Runs session")
	assert(at ~= nil and texts[at + 1] == "Bridge runs", "details: " .. tostring(at and texts[at + 1]))
	local off = table.find(texts, "Notifications")
	assert(off ~= nil and texts[off + 1] == "Off: its runs send none", "details: " .. tostring(off and texts[off + 1]))
	local e = manager.init(scx, { "edit", "/home/u/proj", bj.id, "{}" }, nil)
	assert(e.form.session.text == "Bridge runs" and not F.dirty(e.form), "the Edit form shows it, unchanged")
	textfield.set(e.form.session, "Bridge/runs")
	assert(F.errors(e).session == "Session names use letters, numbers, spaces, . _ - (up to 40).", "a bad name: " .. tostring(F.errors(e).session))
	textfield.set(e.form.session, "")
	F.save(e, false)
	fake.run_until(function()
		return e.mode ~= "form"
	end, 5000)
	local saved: any = jobs.get(bj.id)
	assert(saved.session == nil and saved.notify == "off", "cleared, notify kept: " .. tostring(saved.session))
end
print("PASS the Runs session row: placeholder, a job file's session and notify, reload, save, details, clearing")
