-- Notify me when it has something to report (job.notify_results): a finished, non-quiet, non-test run of such a job
-- posts "<job> has something to report" with its summary, through the same notices as failures; marking the run seen
-- takes it back. Quiet runs, failed runs (only their failure notice), test runs and jobs without the setting post
-- nothing new. The setting is validated, and script_create, job files, Carly (carly_create and job_edit) and the job
-- form accept and keep it; Carly won't send it to a host older than 0.17.0.
tern.chrome = tern.chrome or { refresh = function() end }
local jobs, runner, ledger, notify, status, wsnap, validate, const =
	__mods.jobs, __mods.runner, __mods.ledger, __mods.notify, __mods.status, __mods.wsnap, __mods.validate, __mods.const
local PUBLISHED_MS = const.PUMP_MS + 500

fake.dirs["/home/u/proj"] = true
fake.write(fake.omp_bin, "binary")
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))

-- One window attached, so notices wait for it instead of the host posting them itself.
local okde, de = pcall(function()
	return __mods.daemon_events
end)
if not okde or type(de) ~= "table" then
	de = {}
	rawset(__mods, "daemon_events", de)
end
de.windows_attached = function()
	return 1
end

runner.load()
__mods.ops.listen(runner.handlers)
fake.advance(1000)
jobs.set_settings({ welcomed = true })

local function jsonl(lines)
	local out = {}
	for _, l in ipairs(lines) do
		out[#out + 1] = tern.json.encode(l)
	end
	return table.concat(out, "\n") .. "\n"
end
-- Each launch writes a session ending with `session_text`; `test_job`'s run is made a test run as it launches.
local session_text = "Done.\nRESULT: ok"
local test_job = nil
local last_block = nil
fake.hooks.new = function(info)
	last_block = tostring(info.block)
	if test_job ~= nil then
		for _, r in ipairs(runner.inflight()) do
			if r.job_id == test_job then
				r.trigger = "test"
			end
		end
	end
	if info.session_dir ~= nil then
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
-- Runs `job` once, its agent ending with `text`; returns the ended run record and its block.
local function run_job(job, text)
	session_text = text
	local launches = #fake.calls_of("new")
	assert(runner.run_now(job.id))
	settle_until(function()
		return #fake.calls_of("new") == launches + 1
	end, 60000)
	local rid = ledger.recent(job.id, 1)[1].run_id
	settle_until(function()
		return const.TERMINAL[ledger.get(rid).state] == true
	end)
	return ledger.get(rid), last_block
end
local function notices_of(run_id)
	local out = {}
	for _, n in ipairs(notify.pending()) do
		if n.run_id == run_id then
			table.insert(out, n.key)
		end
	end
	table.sort(out)
	return table.concat(out, ",")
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
-- A window's message to this machine's host half; waits for an answer that comes later.
local function msg(data)
	data.v = 1
	local later = nil
	local now = fake.message(data, {
		on_reply = function(v)
			later = v
		end,
	})
	if now ~= nil then
		return now
	end
	fake.advance(2500)
	return later
end
local function sent_of(op, id)
	local out = {}
	for _, s in ipairs(fake.sent_of(op, "local")) do
		if s.data.id == id or s.data.run_id == id then
			table.insert(out, s.data)
		end
	end
	return out
end

-- ---------- validate ----------
local base = make("base")
local ctx = { jobs = jobs.list(), self_id = base.id, now = os.time(), home = "/home/u", creating = false }
local vok, verrs = validate.job({ notify_results = "yes" } :: any, ctx)
assert(vok == false and verrs.notify_results == "Invalid notify setting.", "non-boolean refused: " .. tern.json.encode(verrs))
local okt, _, norm = validate.job({ notify_results = true }, ctx)
assert(okt and norm.notify_results == true, "true kept")
local okf, _, normf = validate.job({}, ctx)
assert(okf and normf.notify_results == nil, "absent stays absent")
local stored = table.clone(jobs.get(base.id))
assert(validate.stored(stored) == nil, "a stored job without it is fine")
stored.notify_results = "yes"
assert(validate.stored(stored) == "Invalid notify setting.", "a stored non-boolean is invalid")
print("PASS validate: notify_results is true, false or absent")

-- ---------- created and changed from outside the manager ----------
local seq = 0
local function script(reply, fields)
	seq += 1
	local p = { format = 1, kind = "script_create", reply = reply }
	for k, v in pairs(fields) do
		p[k] = v
	end
	fake.intent(string.format("%013d-testwin01-%04d", 1760000000000 + seq, seq), p)
	fake.advance(2500)
	return fake.reply(reply)
end
local s1 = script("notifyres001", { name = "from-script", prompt = "p", when = "daily 09:00", folder = "/home/u/proj", notify_results = true })
assert(s1 and s1.ok == true and s1.notify_results == true, "script_create ok: " .. tern.json.encode(s1))
assert(jobs.get(s1.job_id).notify_results == true, "script_create stores it")
local s2 = script("notifyres002", { name = "from-script-2", prompt = "p", when = "daily 09:00", folder = "/home/u/proj" })
assert(s2 and s2.ok == true and s2.notify_results == nil and jobs.get(s2.job_id).notify_results == nil, "absent: not in the reply or the job")
local s3 = script("notifyres003", { name = "bad", prompt = "p", when = "daily 09:00", folder = "/home/u/proj", notify_results = "yes" })
assert(s3 and s3.ok == false and s3.error == "notify_results must be true or false.", "mistyped: " .. tern.json.encode(s3))
print("PASS script_create accepts and stores notify_results")

local PATH = "/home/u/proj/digest.agent-job.json"
fake.files[PATH] = '{"prompt":"Summarise new issues.","when":"daily 9am","notify_results":true}'
local ff = __mods.jobfile.read(PATH)
assert(ff ~= nil and ff.notify_results == true, "a job file carries it")
fake.files[PATH] = '{"prompt":"x","when":"daily 9am","notify_results":1}'
local _, ferr = __mods.jobfile.read(PATH)
assert(ferr == "digest.agent-job.json: notify_results must be true or false.", "job file mistyped: " .. tostring(ferr))
local F = __mods.mgr_form
local form = F.new({ notify_results = true }, nil, "New job")
assert(form.notify_results == true and F.input(form).notify_results == true, "the form shows and saves it")
assert(F.new({}, nil, "New job").notify_results == false, "off by default")
print("PASS job files and the job form carry notify_results")

local c1 = msg({ op = "carly_create", name = "from-carly", prompt = "p", when = "daily 09:00", folder = "/home/u/proj", notify_results = true })
assert(c1 and c1.ok == true, "carly_create ok: " .. tern.json.encode(c1))
assert(jobs.get(c1.job_id).notify_results == true, "carly_create stores it")
local c2 = msg({ op = "carly_create", name = "carly-bad", prompt = "p", when = "daily 09:00", folder = "/home/u/proj", notify_results = "yes" })
assert(c2 and c2.ok == false and c2.error == "notify_results must be true or false.", "carly_create mistyped: " .. tern.json.encode(c2))
local changes, cerr = __mods.carly.edit_changes({ notify_results = true })
assert(changes ~= nil and changes.notify_results == true, "Carly's job_edit takes it: " .. tostring(cerr))
local e1 = msg({ op = "job_edit", job_id = base.id, changes = { notify_results = true }, who = "carly" })
assert(e1 and e1.ok == true, "job_edit applies it at once: " .. tern.json.encode(e1))
local edited = jobs.get(base.id)
assert(edited.notify_results == true and edited.changed_by.who == "carly" and edited.changed_by.keys[1] == "notify_results", "stored, changed by Carly")
local e2 = msg({ op = "job_edit", job_id = base.id, changes = { notify_results = "on" }, who = "carly" })
assert(e2 and e2.ok == false and e2.error == "notify_results must be true or false.", "job_edit mistyped: " .. tern.json.encode(e2))
print("PASS Carly creates and edits jobs with notify_results")

-- ---------- a finished run with something to report ----------
local digest = make("digest", { notify_results = true })
local r1, b1 = run_job(digest, "Triaged the queue.\nRESULT: 3 new issues triaged")
assert(r1.state == "finished" and r1.summary == "3 new issues triaged", "finished: " .. tostring(r1.state) .. "/" .. tostring(r1.summary))
assert(notices_of(r1.run_id) == "result", "one result notice, got " .. notices_of(r1.run_id))
local n1 = nil
for _, n in ipairs(notify.pending()) do
	if n.id == r1.run_id .. ":result" then
		n1 = n
	end
end
assert(n1 ~= nil and n1.kind == "result" and n1.level == "info", "an info notice")
print("notice: " .. n1.title .. " · " .. n1.body)

-- the window posts it on the run's pane; looking at the pane in Tern marks the run seen and takes it back
local blocks = {}
local cx = fake.window_cx({
	notified = {},
	removed = {},
	toasts = {},
	window_key = function(_self)
		return ""
	end,
	session = {
		resolve = function(_self, spec)
			return blocks[tostring(spec)]
		end,
		clear_alert = function(_self, _pane)
			return true
		end,
	},
	settings = {
		get = function(_self, _key)
			return nil
		end,
	},
	actions = {
		describe = function(_self, id)
			return { id = id, label = "", group = "Agent Scheduler", keys = {}, available = true }
		end,
	},
	notify = function(self, o)
		table.insert(self.notified, o)
		return true
	end,
	remove_notification = function(self, id)
		table.insert(self.removed, id)
	end,
	toast = function(self, level, text, sub)
		table.insert(self.toasts, { level = level, text = text, sub = sub })
	end,
	action = function(_self, _name) end,
})
blocks[b1] = 21
status.reset()
wsnap.reset()
fake.advance(PUBLISHED_MS)
wsnap.poll()
status.update(cx, os.time())
local id1 = r1.run_id .. ":result"
assert(#cx.notified == 1 and cx.notified[1].id == id1 and cx.notified[1].pane == 21, "posted on its pane")
assert(cx.notified[1].title == "digest has something to report" and cx.notified[1].body == "3 new issues triaged", "title and summary")
assert(status.alert_changed({ pane = 21, alert = false }, cx) == "seen", "looking at its pane marks it seen")
assert(#cx.removed == 1 and cx.removed[1] == id1, "its notification taken back")
assert(#sent_of("ack_failed", r1.run_id) == 1, "the run marked seen on the host")
fake.advance(PUBLISHED_MS)
assert(notices_of(r1.run_id) == "", "the host dropped the notice")
assert(ledger.get(r1.run_id).acked == true, "the run is seen")
print("PASS a finished run notifies with its summary; looking at its pane takes the notice back")

-- marked seen on the host (its Seen button): the notice is published as gone, for windows to take back
local r2 = run_job(digest, "Triaged again.\nRESULT: 1 new issue")
assert(notices_of(r2.run_id) == "result", "notified again for a new run")
runner.ack_failed(r2.run_id)
local gone = false
for _, n in ipairs(notify.published({}, os.time())) do
	if n.id == r2.run_id .. ":result" then
		gone = n.gone == true
	end
end
assert(gone, "published as gone once seen")
print("PASS marking the run seen takes its notice back")

-- ---------- what doesn't notify ----------
local quiet = make("quiet-digest", { notify_results = true, quiet_ok = true })
local rq = run_job(quiet, "Nothing new.\nRESULT: [quiet]")
assert(rq.state == "finished" and rq.outcome_flag == "quiet", "quiet run")
assert(notices_of(rq.run_id) == "", "a quiet run posts nothing, got " .. notices_of(rq.run_id))
print("PASS a quiet run doesn't notify")

local failing = make("failing-digest", { notify_results = true })
local rf = run_job(failing, "Could not log in.\nRESULT: FAILED - credentials expired")
assert(rf.state == "failed", "failed run: " .. tostring(rf.state))
assert(notices_of(rf.run_id) == "failed", "only the failure notice, got " .. notices_of(rf.run_id))
print("PASS a failed run gets only its failure notice")

local plain = make("plain")
local rp = run_job(plain, "Done.\nRESULT: ok")
assert(rp.state == "finished" and notices_of(rp.run_id) == "", "no setting: no notice")
local off = make("off", { notify_results = false })
assert(jobs.get(off.id).notify_results == false, "false stored")
local ro = run_job(off, "Done.\nRESULT: ok")
assert(ro.state == "finished" and notices_of(ro.run_id) == "", "false: no notice")
print("PASS without the setting, or with it off, success never notifies")

local tested = make("tested", { notify_results = true })
test_job = tested.id
local rt = run_job(tested, "Done.\nRESULT: ok")
test_job = nil
assert(rt.trigger == "test" and rt.state == "finished", "a finished test run")
assert(notices_of(rt.run_id) == "", "a test run doesn't notify")
print("PASS a test run doesn't notify")

-- ---------- Carly and an older host (window half; lib/link and lib/wsnap stubbed) ----------
-- A host older than 0.17.0 would drop the setting, so Carly refuses to send it there and says why.
local link, carly = __mods.link, __mods.carly
local HOSTS = {
	{ id = "local", name = "mac", kind = "local", state = "ok", current = true, version = "0.17.0" },
	{ id = 7, name = "devbox", kind = "remote", state = "ok", current = false, version = "0.16.0" },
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
wsnap.sync_all = function(wcx, cb) if cb then cb(false, wcx) end end
local sent = {}
link.send = function(wcx, host, op, payload, cb, _opts)
	table.insert(sent, { host = host, op = op, payload = payload })
	if cb then cb({ ok = true, rev = 1, job_id = "j_new00001", name = "x" }, wcx) end
end
link.later = function(fn) fn(nil) end
local function window()
	return {
		hosts = {
			current = function(_self) return { id = 1, name = "mac", kind = "local" } end,
			switch = function(_self, _h) end,
			list = function(_self) return {} end,
		},
		session = {
			focused = function(_self) return 5 end,
			pane = function(_self, _p) return { cwd = "/Users/me/app" } end,
			resolve = function(_self, _id) return nil end,
		},
		new_block = function(_self, _kind, _args, _how) return 1 end,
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
local OLD = "devbox runs Agent Scheduler 0.16.0, which can't notify on results. Update it there first."

local n = #sent
local a1 = call()
carly.job_add({ prompt = "Summarise new issues.", when = "daily 09:00", folder = "/home/me/app", host = "devbox", notify_results = true }, window(), a1)
assert(#sent == n and a1.err == OLD, "job_add to a 0.16 host: " .. tostring(a1.err))
print("carly job_add on devbox: " .. a1.err)
local a2 = call()
carly.job_add({ prompt = "Summarise new issues.", when = "daily 09:00", folder = "/home/me/app", host = "devbox", notify_results = false }, window(), a2)
assert(a2.err == nil and sent[#sent].op == "carly_create" and sent[#sent].host == 7, "off is what a 0.16 host does anyway: sent")
local a3 = call()
carly.job_add({ prompt = "Summarise new issues.", when = "daily 09:00", folder = "/Users/me/app", host = "mac", notify_results = true }, window(), a3)
assert(a3.err == nil and sent[#sent].op == "carly_create" and sent[#sent].payload.notify_results == true, "job_add here sends it: " .. tostring(a3.err))
n = #sent
local e3 = call()
carly.job_edit("Remote nightly", { notify_results = false }, window(), e3)
assert(#sent == n and e3.err == OLD, "job_edit on a 0.16 host: " .. tostring(e3.err))
local e4 = call()
carly.job_edit("Nightly tests", { notify_results = true }, window(), e4)
assert(e4.err == nil and sent[#sent].op == "job_edit" and sent[#sent].payload.changes.notify_results == true, "job_edit here sends it: " .. tostring(e4.err))
HOSTS[2].version = nil
local e5 = call()
carly.job_edit("Remote nightly", { notify_results = true }, window(), e5)
assert(e5.err == "devbox runs an older Agent Scheduler, which can't notify on results. Update it there first.", "unknown version: " .. tostring(e5.err))
print("PASS Carly sends notify_results only to a host running 0.17.0 or later, and says why otherwise")

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
