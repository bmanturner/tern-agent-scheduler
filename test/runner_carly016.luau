-- 0.16 links, Carly and job files: links to jobs and runs (with an optional host) build and parse back and refuse
-- anything else; the open route claims job files only where the user didn't ask for text; Carly's exports carry
-- links, open drafts, list a job's runs and pass spend caps only to a host that knows them; a job file opens the
-- New job form filled in, unsaved, or says what's wrong with it, by name.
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
local deeplink, routes, link, wsnap, carly = __mods.deeplink, __mods.routes, __mods.link, __mods.wsnap, __mods.carly

-- ---------- links ----------
local P = "tern-tern-agent-scheduler:"
for _, c in {
	{ "job", "j_abc12345", nil, P .. "job/j_abc12345" },
	{ "run", "r_abc12345_1760000000", nil, P .. "run/r_abc12345_1760000000" },
	{ "job", "j_abc12345", "local", P .. "job/j_abc12345" },
	{ "job", "j_abc12345", "devbox", P .. "job/j_abc12345?host=devbox" },
	{ "run", "r_abc12345_7_x9z1", "Mac Studio (2)", P .. "run/r_abc12345_7_x9z1?host=Mac%20Studio%20%282%29" },
	{ "job", "j_abc12345", "büro&x=1", P .. "job/j_abc12345?host=b%C3%BCro%26x%3D1" },
} do
	local url = deeplink.build(c[1], c[2], c[3])
	assert(url == c[4], "build: " .. tostring(url))
	local kind, id, host = deeplink.parse(url)
	assert(kind == c[1] and id == c[2] and host == (if c[3] == "local" then nil else c[3]), "parses back: " .. tostring(url))
	print("link " .. url)
end
for _, bad in {
	{ "job", "J_ABC" }, { "job", "j_abc/../x" }, { "run", "r_a b" }, { "task", "j_abc12345" }, { "job", 42 },
	{ "job", "j_abc12345", "" }, { "job", "j_abc12345", "a\nb" }, { "job", "j_abc12345", string.rep("h", 65) },
	{ "job", "j_abc12345", "\255\254" },
} do
	assert(deeplink.build(bad[1], bad[2], bad[3]) == nil, "no link for " .. tostring(bad[2]) .. " " .. tostring(bad[3]))
end
print("PASS links build and parse back, with a host name percent-encoded")

for _, url in {
	"https://example.com/job/j_abc12345",
	"tern-other:job/j_abc12345",
	P,
	P .. "job/",
	P .. "job/J_ABC12345",
	P .. "jobs/j_abc12345",
	P .. "job/j_abc12345/extra",
	P .. "run/r_../../etc",
	P .. "job/j_abc12345?",
	P .. "job/j_abc12345?host=",
	P .. "job/j_abc12345?host=local",
	P .. "job/j_abc12345?host=a&run=1",
	P .. "job/j_abc12345?host=a?host=b",
	P .. "job/j_abc12345?hosts=devbox",
	P .. "job/j_abc12345?host=%0Aevil",
	P .. "job/j_abc12345?host=%7",
	P .. "job/j_abc12345?host=%zz",
	P .. "job/j_abc12345?host=%FF%FE",
	P .. "job/j_abc12345?host=" .. string.rep("a", 65),
	P .. "job/j_" .. string.rep("a", 600),
	P .. "job/j_abc12345#run",
	P .. "job/j_abc12345 ",
} do
	assert(deeplink.parse(url) == nil, "refused: " .. url)
end
assert(deeplink.parse(nil) == nil and deeplink.parse({}) == nil, "not a URL")
assert(deeplink.ours(P .. "nonsense") and not deeplink.ours("tern-other:job/j_abc12345"), "ours by scheme")
-- 0.15 read only the bare form: a link with a host is refused there, never opened on the wrong machine.
local function old_parse(url)
	local rest = string.sub(url, #P + 1)
	return string.match(rest, "^run/(r_[%w_]+)$") or string.match(rest, "^job/(j_[a-z0-9]+)$")
end
assert(old_parse(deeplink.build("job", "j_abc12345", "devbox") :: string) == nil, "0.15 refuses a host link")
assert(old_parse(deeplink.build("job", "j_abc12345") :: string) == "j_abc12345", "0.15 still reads a bare link")
print("PASS hostile and unknown links are refused; 0.15 refuses links with a host")

-- ---------- the open route ----------
local function decide(path, origin, how)
	return routes.open_decision({ path = path, origin = origin, how = how or "default", host = "local" })
end
local JF = "/Users/me/app/nightly.agent-job.json"
for _, origin in { "cli", "system", "link" } do
	local d = decide(JF, origin)
	assert(d ~= nil and d.block == "tern-agent-scheduler.manager" and d.args[1] == JF and #d.args == 1, origin .. " opens the form")
end
assert(decide("/Users/me/app/NIGHTLY.Agent-Job.JSON", "cli") ~= nil, "suffix is case-insensitive")
for _, c in { { JF, "palette" }, { JF, "files" }, { JF, "drop" }, { JF, "carly" }, { JF, "link", "replace" }, { "/x/job.json", "cli" }, { "/x/.agent-job.json.bak", "cli" } } do
	assert(decide(c[1], c[2], c[3]) == nil, "stays text: " .. c[1] .. " " .. c[2] .. " " .. tostring(c[3]))
end
print("PASS tern open, the system and a clicked path open a job file as the form; editor opens stay text")

-- ---------- Carly: scripted hosts ----------
local HOSTS = {
	{ id = "local", name = "mac", kind = "local", state = "ok", current = true, version = "0.16.0" },
	{ id = 7, name = "devbox", kind = "remote", state = "ok", current = false, version = "0.15.0" },
}
local SNAPS = {
	["local"] = { format = 1, inflight = {}, jobs = {
		{ id = "j_local001", name = "Nightly tests", when = "daily 09:00", folder = "~/app", role = "default", enabled = true },
	} },
	[7] = { format = 1, inflight = {}, jobs = {
		{ id = "j_remote01", name = "Remote nightly", when = "every 2h", folder = "/home/me/app", role = "default", enabled = true },
	} },
}
wsnap.hosts = function() return HOSTS end
wsnap.host = function(h)
	for _, x in HOSTS do
		if x.id == (if h == nil then "local" else h) then
			return x
		end
	end
	return nil
end
wsnap.get = function(h) return SNAPS[if h == nil then "local" else h], {} end
wsnap.poll = function() return false end
wsnap.sync_all = function(cx, cb) if cb then cb(false, cx) end end
local sent, answers = {}, {}
link.send = function(cx, host, op, payload, cb, _opts)
	table.insert(sent, { host = host, op = op, payload = payload })
	local f = answers[op]
	local reply = if f then f(host, payload) else { ok = true, rev = 1 }
	if cb then cb(reply, cx) end
end
link.later = function(fn) fn(nil) end
local function last_sent() return sent[#sent] end
local opened = {}
local current = { id = 1, name = "mac", kind = "local" }
local pane_dir = "/Users/me/app"
local function window()
	return {
		hosts = {
			current = function(_self) return current end,
			switch = function(_self, _h) end,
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
		toast = function() end,
	}
end
local function call()
	local c = { cancelled = false }
	function c:reply(v) self.result = v end
	function c:fail(m) self.err = m end
	function c:wait(ms) return { waited = ms } end
	return c
end

-- Every export's sig and doc fit Tern's 1024 bytes without being cut, and the request context its 400.
local specs = {}
tern.carly = {
	export = function(name, spec, _fn) specs[name] = spec end,
	context = function(_fn) end,
}
carly.register()
for _, name in { "jobs_list", "job_add", "job_edit", "job_run", "job_runs", "job_check", "job_pause", "jobs_pause_all" } do
	local s = specs[name]
	assert(s ~= nil, "exported: " .. name)
	assert(#s.sig <= 1024 and #s.doc <= 1024 and string.sub(s.doc, -3) ~= "…", name .. " sig/doc fit: " .. #s.sig .. "/" .. #s.doc)
end
assert(#carly.ADD_DOC <= 1024 and #carly.EDIT_DOC <= 1024, "docs fit uncut")
assert(#carly.context_text(string.rep("x", 500)) <= 400 and #carly.GUIDE < 380, "context fits")
assert(string.find(carly.GUIDE, "on={", 1, true) and string.find(carly.GUIDE, "not a watch", 1, true) and string.find(carly.GUIDE, "not tern.carly.schedule", 1, true), "guide: event jobs over watches, and a separate engine")
print("PASS Carly's exports and context fit Tern's limits, uncut")

-- jobs_list rows link to their job; a remote job's link names its host.
local c1 = call()
carly.jobs_list(window(), c1)
assert(c1.result[1].link == P .. "job/j_local001?host=mac" and c1.result[2].link == P .. "job/j_remote01?host=devbox", "row links")
-- job_run answers with text and the job's link.
local c2 = call()
carly.job_run("Remote nightly", window(), c2)
assert(last_sent().op == "run_now" and last_sent().host == 7, "run_now to the job's host")
assert(c2.result.text == "Starting" and c2.result.link == P .. "job/j_remote01?host=devbox", "job_run: " .. tostring(c2.result))
-- job_add's reply gains the new job's link.
answers.carly_create = function(_h, p)
	return { ok = true, rev = 2, job_id = "j_new00001", name = "Check", when = p.when, next = "", folder = p.folder, role = "@default", approval = "Hands-off", only_when = "always", quiet_ok = false }
end
local c3 = call()
carly.job_add({ prompt = "Check the build", when = "daily 09:00", folder = "~/app" }, window(), c3)
assert(c3.result.link == P .. "job/j_new00001?host=mac" and c3.result.host == "mac" and c3.result.rev == nil, "job_add link")
print("PASS jobs_list, job_run and job_add carry links naming the job's host")

-- session: passed on as the job's runs session; anything but text refused before it is sent
local cs = call()
carly.job_add({ prompt = "Check the build", when = "daily 09:00", folder = "~/app", session = "Bridge runs" }, window(), cs)
assert(last_sent().op == "carly_create" and last_sent().payload.session == "Bridge runs", "session sent")
local sent_before = #sent
local cs2 = call()
carly.job_add({ prompt = "Check the build", when = "daily 09:00", folder = "~/app", session = 5 }, window(), cs2)
assert(cs2.err == "session must be text." and #sent == sent_before, "refused: " .. tostring(cs2.err))
print("PASS job_add passes a job's runs session on")

-- max_cost and untrusted_project: passed on to a host that knows them, refused before an older one sees them.
local n = #sent
local c4 = call()
carly.job_add({ prompt = "Check the build", when = "daily 09:00", folder = "~/app", max_cost = 0.5, untrusted_project = true }, window(), c4)
local e = last_sent()
assert(#sent == n + 1 and e.op == "carly_create" and e.payload.max_cost == 0.5 and e.payload.untrusted_project == true, "restrictions sent")
n = #sent
local c5 = call()
carly.job_add({ prompt = "Check the build", when = "daily 09:00", folder = "/home/me/app", host = "devbox", max_cost = 1 }, window(), c5)
assert(#sent == n and c5.err == "Update Agent Scheduler on devbox to use max_cost or untrusted_project.", "old host: " .. tostring(c5.err))
for _, bad in { { max_cost = 0 }, { max_cost = -1 }, { max_cost = "1" }, { untrusted_project = "yes" }, { draft = 1 } } do
	local args = { prompt = "x", when = "daily 09:00", folder = "~/app" }
	for k, v in bad do
		args[k] = v
	end
	local c = call()
	carly.job_add(args, window(), c)
	assert(c.err ~= nil and #sent == n, "refused: " .. tostring(c.err))
end
answers.carly_create = nil
-- job_edit: both fields pass through as changes; max_cost = false clears.
local c6 = call()
carly.job_edit("Nightly tests", { max_cost = 0.25, untrusted_project = true }, window(), c6)
e = last_sent()
assert(e.op == "job_edit" and e.payload.changes.max_cost == 0.25 and e.payload.changes.untrusted_project == true, "edit restrictions sent")
assert(c6.result.text == "Changed Nightly tests." and c6.result.link == P .. "job/j_local001?host=mac", "job_edit: text and link")
local c7 = call()
carly.job_edit("Nightly tests", { max_cost = false }, window(), c7)
assert(last_sent().payload.changes.max_cost == false, "false clears")
local c8 = call()
carly.job_edit("Nightly tests", { max_cost = 0 }, window(), c8)
assert(c8.err ~= nil and string.find(c8.err, "max_cost", 1, true), "0 refused")
n = #sent
local c9 = call()
carly.job_edit("Remote nightly", { untrusted_project = false }, window(), c9)
assert(#sent == n and c9.err == "Update Agent Scheduler on devbox to use max_cost or untrusted_project.", "old host edit: " .. tostring(c9.err))
print("PASS max_cost and untrusted_project reach only a host that knows them; bad values are refused")

-- draft = true opens the filled-in New job form and saves nothing.
n = #sent
local n_open = #opened
local c10 = call()
carly.job_add({ name = "Nightly", prompt = "Run the tests", when = "weekdays 2am", role = "@smol", max_cost = 2, draft = true }, window(), c10)
assert(#sent == n, "a draft sends nothing")
local o = opened[#opened]
assert(#opened == n_open + 1 and o.kind == "tern-agent-scheduler.manager" and o.args[1] == "new" and o.args[2] == pane_dir and o.args[3] == "Run the tests", "draft args")
local fields = tern.json.decode(o.args[4])
assert(fields.name == "Nightly" and fields.when == "weekdays 2am" and fields.role == "@smol" and fields.max_cost == 2 and fields.prompt == nil, "draft fields")
assert(c10.result.draft == true and c10.result.host == "mac" and c10.result.text == carly.DRAFT_TEXT, "draft reply")
local c11 = call()
carly.job_add({ prompt = "Run the tests", draft = true }, window(), c11)
assert(c11.result ~= nil and c11.result.draft == true, "a draft needs no schedule yet")
local c12 = call()
carly.job_add({ prompt = "Run the tests", when = "sometimes", draft = true }, window(), c12)
assert(c12.err ~= nil, "a draft's schedule is still checked")
local c13 = call()
carly.job_add({ prompt = "Run the tests", when = "daily 9am", folder = "/home/me/app", host = "devbox", draft = true }, window(), c13)
assert(c13.err == "Update Agent Scheduler on devbox to open a draft.", "old host draft: " .. tostring(c13.err))
print("PASS draft = true opens the New job form filled in, without saving")

-- job_runs: the job's newest runs from its host, as rows with links.
local NOW = os.time()
answers.job_runs = function(_h, p)
	assert(p.job_id == "j_remote01" and p.limit == 2, "job_runs payload")
	return { ok = true, runs = {
		{ run_id = "r_remote01_9", state = "timed_out", at = NOW, summary = "Ran out of time\nsecond line", cost = 0.1234 },
		{ run_id = "r_remote01_8", state = "skipped", at = NOW - 60, reason = "Skipped: nothing new.", cost = nil },
	} }
end
local c14 = call()
carly.job_runs({ job = "remote", host = "devbox", limit = 2 }, window(), c14)
local r = c14.result
assert(#r == 2 and r[1].outcome == "timed out" and r[1].summary == "Ran out of time" and r[1].cost == "$0.12", "first row")
assert(r[1].link == P .. "run/r_remote01_9?host=devbox" and r[2].summary == "Skipped: nothing new." and r[2].cost == nil, "second row")
local c15 = call()
carly.job_runs("Nightly tests", nil, 50, window(), c15)
assert(last_sent().payload.limit == 20, "limit capped at 20")
local c16 = call()
carly.job_runs("Nightly tests", nil, 0, window(), c16)
assert(c16.err ~= nil, "limit 0 refused")
answers.job_runs = function() return { ok = false, code = "unknown_op", error = "Agent Scheduler here doesn't know that request. Update it." } end
local c17 = call()
carly.job_runs("Nightly tests", window(), c17)
assert(c17.err == "Agent Scheduler here doesn't know that request. Update it.", "older host: " .. tostring(c17.err))
answers.job_runs = nil
print("PASS job_runs lists a job's newest runs with outcome, one-line summary, cost and link")

-- ---------- job files ----------
local jobfile, jobs, runner, F = __mods.jobfile, __mods.jobs, __mods.runner, __mods.mgr_form
F.refresh_roles = function(_state) end
fake.dirs["/home/u/proj"] = true
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))
runner.load()
local manager = __mods.manager
local toasts = {}
local function block_cx()
	return {
		pane = 41, cols = 100, render = function() end, status = function() end, focus = function() end,
		toast = function(_self, level, text, sub) table.insert(toasts, { level = level, text = text, sub = sub }) end,
	}
end
local PATH = "/home/u/proj/nightly.agent-job.json"
fake.files[PATH] = tern.json.encode({
	name = "nightly-tests",
	prompt = "Run the test suite and summarise any failures.",
	when = "weekdays 2am",
	role = "@smol",
	quiet_ok = true,
	source = "mytool",
	only_when = { new_commits = true, branch = "main" },
})
local before = #jobs.list()
local st = manager.init(block_cx(), { PATH }, nil)
local form = st.form
assert(st.mode == "form" and form ~= nil and form.id == nil, "New job form open")
assert(form.title == "New job from nightly.agent-job.json", "title: " .. tostring(form.title))
assert(form.name.text == "nightly-tests" and form.prompt.text == "Run the test suite and summarise any failures.", "name and prompt")
assert(form.when.text == "weekdays 2am" and form.role == "smol" and form.quiet_ok == true, "when, role, quiet")
assert(form.folder.text == "/home/u/proj" or form.folder.text == "~/proj" or string.find(form.folder.text, "proj", 1, true), "folder defaults to the file's: " .. form.folder.text)
assert(form.c_commits == true and form.c_branch == "main", "only_when filled in")
assert(#jobs.list() == before, "nothing saved")
print("PASS a job file opens the New job form filled in, unsaved, in its own folder")

for _, c in {
	{ "{ not json", "bad.agent-job.json isn't valid JSON." },
	{ "[1, 2]", "bad.agent-job.json must hold one JSON object." },
	{ '{"prompt":"x","when":"daily 9am","colour":"blue"}', "bad.agent-job.json: Unknown field “colour”." },
	{ '{"prompt":"x","when":"daily 9am","reply":"abcdefabcdef"}', "bad.agent-job.json: Unknown field “reply”. A job file has no reply." },
	{ '{"prompt":42}', "bad.agent-job.json: prompt must be text." },
	{ '{"prompt":"x","source":"no spaces allowed"}', "bad.agent-job.json: source: use 1 to 24 letters, digits, - or _." },
	{ '{"prompt":"x","only_when":{"colour":1}}', nil },
} do
	local bad = "/home/u/proj/bad.agent-job.json"
	fake.files[bad] = c[1]
	local fields, err = jobfile.read(bad)
	assert(fields == nil and err ~= nil and (c[2] == nil or err == c[2]) and string.find(err, "bad.agent-job.json", 1, true), "error: " .. tostring(err))
end
local missing = manager.init(block_cx(), { "/home/u/proj/gone.agent-job.json" }, nil)
assert(missing.mode == "list" and missing.form == nil and missing.notice == "Couldn't read gone.agent-job.json.", "missing: " .. tostring(missing.notice))
assert(toasts[#toasts].level == "error" and toasts[#toasts].sub == "Couldn't read gone.agent-job.json.", "error toast")
fake.files["/home/u/proj/big.agent-job.json"] = string.rep(" ", 90000) .. "{}"
local _, big = jobfile.read("/home/u/proj/big.agent-job.json")
assert(big == "big.agent-job.json is too big to be a job file.", "too big: " .. tostring(big))
assert(not jobfile.is_path("nightly.agent-job.json") and not jobfile.is_path("/x/nightly.json") and jobfile.is_path("/x/N.AGENT-JOB.JSON"), "paths")
assert(#jobs.list() == before, "still nothing saved")
print("PASS a bad job file shows the list and says what's wrong, naming the file")

-- Carly's draft args open the form the same way; plain "new" args keep working.
local d = manager.init(block_cx(), { "new", "/home/u/proj", "Run the tests", '{"name":"Nightly","when":"weekdays 2am","role":"@smol"}' }, nil)
assert(d.form ~= nil and d.form.name.text == "Nightly" and d.form.prompt.text == "Run the tests" and d.form.when.text == "weekdays 2am" and d.form.role == "smol", "draft args")
local p = manager.init(block_cx(), { "new", "/home/u/proj", "Just a prompt" }, nil)
assert(p.form ~= nil and p.form.prompt.text == "Just a prompt" and p.form.title == "New job", "plain new args")
print("PASS Carly's draft args open the New job form filled in")
