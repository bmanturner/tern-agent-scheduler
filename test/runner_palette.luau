-- The 0.16 palette (Recent runs…, Open a job…, Pause or resume a job…, Stop a run…, Quick add…) on every attached
-- host, Quick add's line parsing and its host op, and the manager's keys as block-scoped commands: a command's
-- event reaches the manager as its key (two-press Delete included), and keycaps and the help follow the keys in
-- effect. lib/link and lib/wsnap are stubbed on their module tables for the window half.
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
	kv = function(rows) return { k = "kv", p = {}, c = rows } end,
}
local link, wsnap, const = __mods.link, __mods.wsnap, __mods.const
local commands, K = __mods.commands, __mods.mgr_keys

fake.dirs["/home/u/proj"] = true
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))
local NOW = os.time()

-- ---------- scripted hosts ----------
local HOSTS = {
	{ id = "local", name = "mac", kind = "local", state = "ok", current = true },
	{ id = 7, name = "devbox", kind = "remote", state = "ok", current = false },
}
local SNAPS = {
	["local"] = {
		format = 1,
		jobs = {
			{ id = "j_local001", name = "Nightly tests", when = "daily 09:00", folder = "~/app", role = "default", enabled = true },
			{ id = "j_local002", name = "Weekly report", when = "manual", folder = "~/app", role = "smol", enabled = false },
			{ id = "j_broken01", name = "Broken", when = "?", folder = "~/app", role = "default", enabled = false, invalid = "bad when" },
		},
		inflight = {
			{ run_id = "r_local001_1_aaaa", job_id = "j_local001", job_name = "Nightly tests", state = "running", since = NOW - 120 },
		},
		recent = {
			{ run_id = "r_local002_2_bbbb", job_id = "j_local002", job_name = "Weekly report", state = "failed", ended = NOW - 600 },
		},
	},
	[7] = {
		format = 1,
		jobs = {
			{ id = "j_remote01", name = "Remote nightly", when = "every 2h", folder = "/home/me/app", role = "default", enabled = true },
		},
		inflight = {
			{ run_id = "r_remote01_3_cccc", job_id = "j_remote01", job_name = "Remote nightly", state = "needs_input", since = NOW - 60 },
		},
		recent = {},
	},
}
local hosts_now = HOSTS
wsnap.hosts = function() return hosts_now end
wsnap.get = function(h) return SNAPS[if h == nil then "local" else h], {} end
wsnap.poll = function() return false end

-- ---------- scripted transport ----------
local sent = {}
local answers = {}
link.send = function(cx, host, op, payload, cb, _opts)
	table.insert(sent, { host = host, op = op, payload = payload })
	local f = answers[op]
	local reply = if f then f(host, payload) else { ok = true, rev = 1 }
	if cb then cb(reply, cx) end
end
local function last_sent() return sent[#sent] end

-- ---------- a window ----------
local toasts, opened, switched, events = {}, {}, {}, {}
local picks, prompts = {}, {}
local current = { id = 1, name = "mac", kind = "local" }
local pane_dir = "/Users/me/app"
local binds = {}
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
			pane = function(_self, _p) return { cwd = pane_dir, block = const.MANAGER_KIND } end,
			resolve = function(_self, _id) return nil end,
			event = function(_self, pane, ev) table.insert(events, { pane = pane, ev = ev }) end,
		},
		actions = {
			describe = function(_self, id) return { id = id, keys = binds[id] or {} } end,
		},
		window_key = function(_self) return "" end,
		new_block = function(_self, kind, args, how)
			table.insert(opened, { kind = kind, args = args, how = how })
			return 1
		end,
		toast = function(_self, level, text, sub) table.insert(toasts, { level = level, text = text, sub = sub }) end,
		pick = function(_self, opts)
			return { next = function(_aw, fn) fn(table.remove(picks, 1)(opts.items, opts), nil, cx) end }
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

-- ---------- Recent runs… ----------
local seen
table.insert(picks, function(items) seen = items; return nil end)
defs["recent-runs"].run(window())
assert(#seen == 3, "runs in flight and ended, on both hosts: " .. #seen)
assert(seen[1].run_id == "r_local001_1_aaaa" and seen[1].group == "mac" and string.find(seen[1].detail, "running since", 1, true), "this machine's running run first: " .. seen[1].detail)
assert(seen[2].run_id == "r_local002_2_bbbb" and string.find(seen[2].detail, "failed · ", 1, true), "then its ended runs")
assert(seen[3].host == 7 and seen[3].group == "devbox" and string.find(seen[3].detail, "needs you", 1, true), "the remote run, under its host")
table.insert(picks, choose("Remote nightly"))
defs["recent-runs"].run(window())
assert(last_sent().op == "open_run" and last_sent().host == 7 and last_sent().payload.run_id == "r_remote01_3_cccc", "opens the run on its host, as the widget's Open")
answers.open_run = function() return { ok = false, code = "open_failed", error = "Couldn't open the run." } end
table.insert(picks, choose("Weekly report"))
defs["recent-runs"].run(window())
assert(last_toast().level == "error" and last_toast().text == "Weekly report" and last_toast().sub == "Couldn't open the run.", "the host's refusal is shown")
answers.open_run = nil
hosts_now = {}
local n_toasts = #toasts
defs["recent-runs"].run(window())
assert(#toasts == n_toasts + 1 and last_toast().text == "No runs yet", "no hosts: says so, no picker")
hosts_now = HOSTS
print("PASS Recent runs… lists runs on every host and opens the picked one there")

-- ---------- Open a job… ----------
table.insert(picks, choose("Remote nightly"))
defs["open-job"].run(window())
local o = opened[#opened]
assert(o.kind == const.MANAGER_KIND and o.args[1] == "job" and o.args[3] == "j_remote01", "opens the job's details")
assert(switched[#switched] == 7, "on the job's host")
table.insert(picks, choose("Broken"))
defs["open-job"].run(window())
assert(opened[#opened].args[1] == "list", "a job that needs fixing opens the list")
print("PASS Open a job… opens the manager on the job, on its host")

-- ---------- Pause or resume a job… ----------
table.insert(picks, function(items) seen = items; return nil end)
defs["pause-job"].run(window())
local by = {}
for _, it in seen do by[it.label] = it end
assert(by["Nightly tests"].detail == "Pause · daily 09:00" and by["Weekly report"].detail == "Resume · manual", "each says what picking it does")
table.insert(picks, choose("Nightly tests"))
defs["pause-job"].run(window())
local e = last_sent()
assert(e.op == "job_edit" and e.host == "local" and e.payload.changes.enabled == false and e.payload.job_id == "j_local001", "pauses through job_edit")
assert(last_toast().text == "Paused Nightly tests", "toast: " .. tostring(last_toast().text))
table.insert(picks, choose("Weekly report"))
defs["pause-job"].run(window())
assert(last_sent().payload.changes.enabled == true and last_toast().text == "Resumed Weekly report", "resumes a paused job")
answers.job_edit = function() return { ok = false, code = "no_job", error = "That job no longer exists." } end
table.insert(picks, choose("Remote nightly"))
defs["pause-job"].run(window())
assert(last_sent().host == 7 and last_toast().level == "error" and last_toast().sub == "That job no longer exists.", "the host's refusal is shown")
answers.job_edit = nil
local n_sent = #sent
table.insert(picks, choose("Broken"))
defs["pause-job"].run(window())
assert(#sent == n_sent and last_toast().text == "Broken needs fixing", "a job that needs fixing sends nothing")
print("PASS Pause or resume a job… sends job_edit to the job's host and shows its answer")

-- ---------- Stop a run… ----------
table.insert(picks, function(items) seen = items; return nil end)
defs["stop-run"].run(window())
assert(#seen == 2 and seen[1].run_id == "r_local001_1_aaaa" and seen[2].run_id == "r_remote01_3_cccc", "only runs in flight")
local asked
n_sent = #sent
table.insert(picks, choose("Remote nightly"))
table.insert(picks, function(items, opts) asked = opts.placeholder; return choose("Keep it running")(items) end)
defs["stop-run"].run(window())
assert(asked == "Stop Remote nightly?" and #sent == n_sent, "asks first; Keep sends nothing")
table.insert(picks, choose("Remote nightly"))
table.insert(picks, choose("Stop run"))
defs["stop-run"].run(window())
assert(last_sent().op == "stop_run" and last_sent().host == 7 and last_sent().payload.run_id == "r_remote01_3_cccc", "stops on the run's host")
assert(last_toast().level == "success" and last_toast().text == "Stopped Remote nightly", "toast: " .. tostring(last_toast().text))
answers.stop_run = function() return { ok = false, code = "no_run", error = "That run has already ended." } end
table.insert(picks, choose("Nightly tests"))
table.insert(picks, choose("Stop run"))
defs["stop-run"].run(window())
assert(last_toast().level == "error" and last_toast().text == "Couldn't stop Nightly tests" and last_toast().sub == "That run has already ended.", "the host's refusal is shown")
answers.stop_run = nil
local idle = table.clone(SNAPS["local"])
idle.inflight = {}
SNAPS["local"], SNAPS.saved = idle, SNAPS["local"]
hosts_now = { HOSTS[1] }
defs["stop-run"].run(window())
assert(last_toast().text == "Nothing is running", "nothing in flight: says so")
SNAPS["local"], hosts_now = SNAPS.saved, HOSTS
print("PASS Stop a run… lists runs in flight, asks, then stops on the run's host")

-- ---------- Quick add… ----------
local function parse(text)
	local a, b = commands.parse_quick(text, NOW)
	return tostring(a) .. " | " .. tostring(b)
end
for _, line in {
	"weekdays 9am: review open PRs",
	"daily 9:30: check the build: and report",
	"every 2h:tidy",
	"review open PRs",
	": review",
	"daily 9am:   ",
	"daily 9:30",
	"someday soon: review",
	"   ",
} do
	print(string.format("quick %q -> %s", line, parse(line)))
end

table.insert(prompts, answer("weekdays 9am: review open PRs"))
answers.quick_create = function(_h, p)
	return { ok = true, job_id = "j_new00001", name = "review-open-prs", when = "Weekdays at 09:00", next = "Mon 12 Oct 09:00", next_at = NOW + 3600, folder = "~/app" }
end
local placeholder
prompts[1] = function(opts) placeholder = opts.placeholder; return "weekdays 9am: review open PRs" end
defs["quick-add"].run(window())
local q = last_sent()
assert(q.op == "quick_create" and q.host == "local" and q.payload.when == "weekdays 9am" and q.payload.prompt == "review open PRs" and q.payload.folder == pane_dir, "sends when, prompt and the pane's folder")
assert(string.find(placeholder, "runs in app", 1, true), "the field names the folder: " .. placeholder)
print("quick toast: " .. last_toast().text .. " / " .. tostring(last_toast().sub))
current = { id = 7, name = "devbox", kind = "remote" }
table.insert(prompts, answer("every 2h: tidy"))
defs["quick-add"].run(window())
assert(last_sent().host == 7, "on the focused pane's host")
assert(string.find(last_toast().sub, "on devbox", 1, true), "names the remote host: " .. last_toast().sub)
current = { id = 1, name = "mac", kind = "local" }
answers.quick_create = function() return { ok = false, code = "no_folder", error = "That folder doesn't exist: /Users/me/app" } end
table.insert(prompts, answer("daily 9am: review"))
defs["quick-add"].run(window())
assert(last_toast().level == "error" and last_toast().text == "Couldn't add the job" and last_toast().sub == "That folder doesn't exist: /Users/me/app", "the host's refusal is shown")
answers.quick_create = nil
n_sent = #sent
table.insert(prompts, answer("review open PRs"))
defs["quick-add"].run(window())
assert(#sent == n_sent and last_toast().level == "error" and string.find(last_toast().sub, "a colon", 1, true), "an unparseable line sends nothing and says why")
table.insert(prompts, answer("someday soon: review"))
defs["quick-add"].run(window())
assert(#sent == n_sent and last_toast().level == "error", "an unreadable schedule sends nothing")
n_toasts = #toasts
table.insert(prompts, answer("  "))
defs["quick-add"].run(window())
assert(#sent == n_sent and #toasts == n_toasts, "a blank line does nothing")
pane_dir = ""
defs["quick-add"].run(window())
assert(#prompts == 0 and last_toast().sub == "Focus a terminal in the job's folder, then try again.", "no folder: says so before asking")
pane_dir = "/Users/me/app"
print("PASS Quick add… sends one parsed line to the focused pane's host and shows its answer")

-- ---------- manager keys: the commands ----------
local key_cmds = 0
for _, c in K.COMMANDS do
	local d = defs[c.id]
	assert(d ~= nil and d.block == const.MANAGER_KIND and d.keys[1] == c.chord and d.description ~= "", c.id .. " is a block-scoped command")
	key_cmds += 1
end
events = {}
defs["manager-delete"].run(window())
assert(#events == 1 and events[1].pane == 5 and events[1].ev.ev == "action" and events[1].ev.id == K.EVENT_ID and events[1].ev.act == K.ACT_KEY and events[1].ev.value == "manager-delete", "a key command sends its id to the focused manager")
binds["plugin.tern-agent-scheduler.manager-run-now"] = { "k", "r" }
binds["plugin.tern-agent-scheduler.manager-delete"] = { "x" }
local bound = tern.json.decode(commands.bound_keys(window()))
assert(bound["manager-run-now"] == "k" and bound["manager-delete"] == "x" and bound["manager-edit"] == "", "the first key in effect, \"\" for none")
events = {}
commands.send_keys(window(), 5)
assert(#events == 1 and events[1].ev.act == K.ACT_BOUND and type(events[1].ev.value) == "string", "the keys in effect go to the manager")
local keys_json = events[1].ev.value
print(string.format("PASS %d manager keys are block-scoped commands that reach the focused manager", key_cmds))

-- ---------- manager keys: the block ----------
local jobs, runner = __mods.jobs, __mods.runner
local F = __mods.mgr_form
F.refresh_roles = function(_state) end
runner.load()
local manager = __mods.manager
local function block_cx(pane)
	return { pane = pane, cols = 100, render = function() end, status = function() end, frame = function() end }
end
local function key_event(id)
	return { ev = "action", id = K.EVENT_ID, act = K.ACT_KEY, value = id }
end
local job = jobs.create({ name = "Keyed", when = "daily 09:00", cwd = "/home/u/proj" }, "review", "user", os.time())
assert(job, "seed job")
local st = manager.init(block_cx(61), { "list" }, nil)
manager.view(st, st.cx)
manager.event(st, key_event("manager-delete"), st.cx)
assert(st.armed == job.id and jobs.get(job.id) ~= nil, "the first Delete arms")
manager.event(st, key_event("manager-pause"), st.cx)
assert(st.armed == nil and jobs.get(job.id).enabled == false, "another key's command cancels it (and pauses)")
manager.event(st, key_event("manager-delete"), st.cx)
manager.event(st, key_event("manager-delete"), st.cx)
assert(jobs.get(job.id) == nil, "Delete twice deletes")
manager.event(st, key_event("manager-undo"), st.cx)
assert(jobs.get(job.id) ~= nil, "Undo brings it back")
manager.event(st, key_event("manager-pause-all"), st.cx)
assert(jobs.paused_all() == true, "shift+p's command pauses everything")
manager.event(st, key_event("manager-pause-all"), st.cx)
manager.event(st, key_event("manager-help"), st.cx)
assert(st.sheet ~= nil and st.sheet.kind == "help", "? opens the help")
manager.event(st, key_event("manager-help"), st.cx)
assert(st.sheet == nil, "and closes it, as the key does in the sheet")
manager.event(st, key_event("no-such-key"), st.cx)
print("PASS key commands act through the manager's key path: Delete twice, any other key cancels, sheets")

local function find_button(node, text)
	if type(node) ~= "table" then return nil end
	if node.k == "button" and node.p and node.p.text == text then return node end
	for _, c in node.c or {} do
		local hit = find_button(c, text)
		if hit then return hit end
	end
	return nil
end
local function dock_keys(text)
	local b = find_button(manager.view(st, st.cx).dock, text)
	return if b and b.p.keys then table.concat(b.p.keys, "+") else "none"
end
print("default keycaps: run " .. dock_keys("Run now") .. ", delete " .. dock_keys("Delete") .. ", pause all " .. dock_keys("Pause all"))
manager.event(st, { ev = "action", id = K.EVENT_ID, act = K.ACT_BOUND, value = keys_json }, st.cx)
print("rebound keycaps: run " .. dock_keys("Run now") .. ", delete " .. dock_keys("Delete") .. ", edit " .. dock_keys("Edit"))
assert(K.help_keys("manager-delete")[1] == "xx" and #K.help_keys("manager-edit") == 0, "the help names the keys in effect")
manager.event(st, key_event("manager-delete"), st.cx)
assert(st.armed == job.id, "a rebound command still acts as its own key")
st.armed = nil
manager.event(st, { ev = "action", id = K.EVENT_ID, act = K.ACT_BOUND, value = "not json" }, st.cx)
assert(K.chord("manager-run-now") == "k", "a bad keys message changes nothing")
K.reset()
print("PASS keycaps, hints and the help follow the keys in effect")

-- ---------- quick_create on the host ----------
local ops = __mods.ops
ops.listen(function() return runner.handlers() end)
local function send(fields, on_reply)
	local data = { v = 1, op = "quick_create" }
	for k, v in fields do data[k] = v end
	return fake.message(data, { on_reply = on_reply })
end
local got = {}
local banners = fake.banners()
assert(send({ when = "weekdays 9am", prompt = "Review open PRs", folder = "/home/u/proj" }, function(v) table.insert(got, v) end) == nil, "waits for the folder check")
fake.advance(2000)
local r = got[1]
assert(r and r.ok == true and r.name == "review-open-prs" and r.role == "@default" and r.approval == "Hands-off" and r.folder == "~/proj", "a job with job_add's defaults: " .. tern.json.encode(r))
local made = jobs.get(r.job_id)
assert(made.created_by == "user" and jobs.prompt(r.job_id) == "Review open PRs", "made by the user, with the line's prompt")
assert(fake.banners() == banners, "no banner: the palette shows the answer")
local bad = send({ when = "someday", prompt = "x", folder = "/home/u/proj" })
assert(bad and bad.ok == false and bad.code == "invalid", "an unreadable schedule is refused: " .. tern.json.encode(bad))
local empty = send({ when = "daily 9am", prompt = "  ", folder = "/home/u/proj" })
assert(empty and empty.ok == false and empty.error == "Write what the agent should do.", "an empty prompt is refused")
got = {}
send({ when = "daily 9am", prompt = "x", folder = "/nope" }, function(v) table.insert(got, v) end)
fake.advance(2000)
assert(got[1] and got[1].code == "no_folder", "a missing folder is refused")
print("PASS quick_create saves through job_add's checks with its defaults, without a banner")
