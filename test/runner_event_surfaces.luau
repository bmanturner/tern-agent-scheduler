-- 0.18 event triggers outside the manager: carly_create, script_create, quick_create and job files take `on` (a
-- followed job by its id or its name), job_edit sets and clears it directly and switches a job between a schedule and
-- an event; Carly takes `on` (or an event phrase in `when`) on job_add and job_edit, opens drafts with the followed
-- job's id, and refuses a host older than 0.18.0 with why.
tern.chrome = tern.chrome or { refresh = function() end }
local jobs, runner, wsnap = __mods.jobs, __mods.runner, __mods.wsnap

fake.dirs["/home/u/proj"] = true
fake.write(fake.omp_bin, "binary")
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))

runner.load()
__mods.ops.listen(runner.handlers)
fake.advance(1000)
jobs.set_settings({ welcomed = true })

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

-- ---------- created with a trigger ----------
local nightly = make("nightly-build")
local c1 = msg({ op = "carly_create", name = "after-nightly", prompt = "Look into it.", when = "", folder = "/home/u/proj", on = { event = "job", job = "Nightly-Build", outcome = "failed" } })
assert(c1 and c1.ok == true, "carly_create with on: " .. tern.json.encode(c1))
assert(type(c1.on) == "table" and c1.on.job == nightly.id and c1.next == "on its event" and c1.next_at == nil, "the reply has the trigger, the job by id, no next time: " .. tern.json.encode(c1))
local follower = jobs.get(c1.job_id)
assert(follower.on.event == "job" and follower.on.job == nightly.id and follower.on.outcome == "failed" and follower.schedule.kind == "event", "stored as an event job")
local both = msg({ op = "carly_create", name = "both", prompt = "p", when = "daily 09:00", folder = "/home/u/proj", on = { event = "agent_done" } })
assert(both and both.ok == false and both.code == "invalid", "a schedule and a trigger together are refused: " .. tern.json.encode(both))
local typed = msg({ op = "carly_create", name = "typed", prompt = "p", when = "", folder = "/home/u/proj", on = "npm test" })
assert(typed and typed.ok == false and typed.error == "on must be a table of fields, like {event = \"command\", pattern = \"npm test\"}, or false to remove it.", "on must be a table: " .. tern.json.encode(typed))
print("PASS carly_create saves a trigger, naming the followed job by name, and refuses one with a schedule")

local s1 = script("eventsurf001", { name = "on-test-fail", prompt = "Find the cause.", folder = "/home/u/proj", on = { event = "command", pattern = "npm test", outcome = "failed" } })
assert(s1 and s1.ok == true and s1.on.pattern == "npm test" and s1.next_at == nil, "script_create without when: " .. tern.json.encode(s1))
assert(jobs.get(s1.job_id).on.event == "command", "stored")
for i, bad in { "npm test", { "command" }, 3 } do
	local r = script(string.format("eventsurfx%02d", i), { name = "bad-" .. i, prompt = "p", folder = "/home/u/proj", on = bad })
	assert(r and r.ok == false and r.error == "on must be an object, like {\"event\": \"command\", \"pattern\": \"npm test\"}.", "mistyped on: " .. tern.json.encode(r))
end
local s2 = script("eventsurf002", { name = "no-job", prompt = "p", folder = "/home/u/proj", on = { event = "job", job = "no-such-job" } })
assert(s2 and s2.ok == false, "a followed job that doesn't exist is refused: " .. tern.json.encode(s2))
print("PASS script_create takes on in place of when, and refuses a mistyped one")

local got = {}
fake.message({ v = 1, op = "quick_create", when = "", prompt = "Summarise the failure", folder = "/home/u/proj", on = { event = "command", pattern = "pytest*", outcome = "failed" } }, {
	on_reply = function(v)
		table.insert(got, v)
	end,
})
fake.advance(2000)
assert(got[1] and got[1].ok == true and got[1].on.pattern == "pytest*" and jobs.get(got[1].job_id).on.pattern == "pytest*", "quick_create with on: " .. tern.json.encode(got[1]))
print("PASS quick_create saves a trigger")

local PATH = "/home/u/proj/chain.agent-job.json"
fake.files[PATH] = '{"prompt":"Look into it.","on":{"event":"job","job":"nightly-build","outcome":"failed"}}'
local ff = __mods.jobfile.read(PATH)
assert(ff ~= nil and ff.on.job == nightly.id and ff.on.outcome == "failed" and ff.when == nil, "a job file's trigger, with the job's id for the form")
fake.files[PATH] = '{"prompt":"x","on":"npm test"}'
local _, ferr = __mods.jobfile.read(PATH)
assert(ferr == "chain.agent-job.json: on must be an object, like {\"event\": \"command\", \"pattern\": \"npm test\"}.", "a mistyped trigger: " .. tostring(ferr))
print("PASS job files carry a trigger, naming the followed job by name")

-- ---------- job_edit ----------
local sw = make("switcher", { when = "daily 09:00" })
local e1 = msg({ op = "job_edit", job_id = sw.id, changes = { on = { event = "agent_done", outcome = "any" } }, who = "carly" })
assert(e1 and e1.ok == true, "on applies at once: " .. tern.json.encode(e1))
local ev = jobs.get(sw.id)
assert(ev.on.event == "agent_done" and ev.schedule.kind == "event" and ev.changed_by.who == "carly", "the schedule gives way to the trigger")
local e2 = msg({ op = "job_edit", job_id = sw.id, changes = { when = "daily 10:00" }, who = "palette" })
assert(e2 and e2.ok == true, "a schedule again: " .. tern.json.encode(e2))
local back = jobs.get(sw.id)
assert(back.on == nil and back.schedule.kind ~= "event", "the trigger gives way to the schedule")
msg({ op = "job_edit", job_id = sw.id, changes = { on = { event = "agent_needs_you" } } })
local e3 = msg({ op = "job_edit", job_id = sw.id, changes = { on = false } })
assert(e3 and e3.ok == false and e3.code == "invalid", "removing the trigger needs a schedule: " .. tern.json.encode(e3))
assert(jobs.get(sw.id).on.event == "agent_needs_you", "and leaves the job as it was")
local e4 = msg({ op = "job_edit", job_id = sw.id, changes = { on = false, when = "daily 11:00" } })
assert(e4 and e4.ok == true and jobs.get(sw.id).on == nil, "on = false with a when: " .. tern.json.encode(e4))
local e5 = msg({ op = "job_edit", job_id = sw.id, changes = { on = "agent_done" } })
assert(e5 and e5.ok == false and e5.code == "invalid", "a mistyped trigger")
local e6 = msg({ op = "job_edit", job_id = nightly.id, changes = { on = { event = "job", job = "after-nightly" } } })
assert(e6 and e6.ok == false and string.find(tostring(e6.error), "loop", 1, true), "a loop is refused: " .. tern.json.encode(e6))
print("job_edit loop: " .. tostring(e6.error))
print("PASS job_edit sets a trigger, switches back to a schedule, and refuses a loop")

-- ---------- Carly (window half; lib/link and lib/wsnap stubbed) ----------
local link, carly = __mods.link, __mods.carly
local HOSTS = {
	{ id = "local", name = "mac", kind = "local", state = "ok", current = true, version = "0.18.0" },
	{ id = 7, name = "devbox", kind = "remote", state = "ok", current = false, version = "0.17.0" },
}
local SNAPS = {
	["local"] = { format = 1, inflight = {}, jobs = {
		{ id = "j_local001", name = "nightly-build", when = "daily 09:00", folder = "~/app", role = "default", enabled = true },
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
local opened = {}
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
local OLD = "devbox runs Agent Scheduler 0.17.0, which can't run jobs on events. Update it there first."
local BOTH = "A job runs on a schedule (when) or on an event (on), not both. Pass one."

local n = #sent
local a1 = call()
carly.job_add({ prompt = "Look into it.", folder = "/home/me/app", host = "devbox", on = { event = "agent_done" } }, window(), a1)
assert(#sent == n and a1.err == OLD, "job_add with on to a 0.17 host: " .. tostring(a1.err))
print("carly job_add on devbox: " .. a1.err)
local a2 = call()
carly.job_add({ prompt = "Find the cause.", when = "when npm test fails", folder = "/Users/me/app", host = "mac" }, window(), a2)
local p2 = sent[#sent].payload
assert(a2.err == nil and sent[#sent].op == "carly_create" and p2.when == "" and p2.on.event == "command" and p2.on.pattern == "npm test" and p2.on.outcome == "failed", "an event phrase in when is sent as on: " .. tostring(a2.err))
local a3 = call()
carly.job_add({ prompt = "p", when = "daily 9am", folder = "/Users/me/app", on = { event = "agent_done" } }, window(), a3)
assert(a3.err == BOTH, "when and on: " .. tostring(a3.err))
local a4 = call()
carly.job_add({ prompt = "p", folder = "/Users/me/app", on = "npm test" }, window(), a4)
assert(a4.err == "on must be a table of fields, like {event=\"command\", pattern=\"npm test\", outcome=\"failed\"}.", "mistyped on: " .. tostring(a4.err))
local a5 = call()
carly.job_add({ prompt = "p", folder = "/Users/me/app" }, window(), a5)
assert(a5.err ~= nil and string.find(a5.err, "pass `on`", 1, true), "neither when nor on: " .. tostring(a5.err))
local a6 = call()
carly.job_add({ prompt = "Look into it.", folder = "/Users/me/app", host = "mac", draft = true, on = { event = "job", job = "Nightly-Build", outcome = "failed" } }, window(), a6)
local d = opened[#opened]
assert(a6.result ~= nil and a6.result.draft == true and d.args[1] == "new", "a draft opens the New job form")
local df = tern.json.decode(d.args[4])
assert(df.on.event == "job" and df.on.job == "j_local001" and df.when == nil, "the draft names the followed job by id: " .. d.args[4])
print("PASS Carly's job_add takes on or an event phrase, refuses both, and opens drafts with the job's id")

local ch, cerr = carly.edit_changes({ on = { event = "agent_done" } })
assert(ch ~= nil and ch.on.event == "agent_done", "on is a change: " .. tostring(cerr))
local _, cerr2 = carly.edit_changes({ on = "npm test" })
assert(cerr2 == "on must be a table of fields, like {event=\"command\", pattern=\"npm test\", outcome=\"failed\"}.", "mistyped: " .. tostring(cerr2))
local ch3 = carly.edit_changes({ when = "after nightly-build fails" })
assert(ch3 ~= nil and ch3.when == nil and ch3.on.event == "job" and ch3.on.job == "nightly-build" and ch3.on.outcome == "failed", "an event phrase in when becomes on")
local ch4 = carly.edit_changes({ on = false, when = "daily 9am" })
assert(ch4 ~= nil and ch4.on == false and ch4.when == "daily 9am", "back to a schedule")
local _, cerr5 = carly.edit_changes({ on = { event = "agent_done" }, when = "daily 9am" })
assert(cerr5 == BOTH, "both: " .. tostring(cerr5))
n = #sent
local e7 = call()
carly.job_edit("Remote nightly", { on = { event = "agent_done" } }, window(), e7)
assert(#sent == n and e7.err == OLD, "job_edit with on on a 0.17 host: " .. tostring(e7.err))
local e8 = call()
carly.job_edit("nightly-build", { when = "when an agent finishes" }, window(), e8)
assert(e8.err == nil and sent[#sent].op == "job_edit" and sent[#sent].payload.changes.on.event == "agent_done" and sent[#sent].payload.changes.when == nil, "job_edit here sends on: " .. tostring(e8.err))
assert(string.find(carly.ADD_DOC, "`on`", 1, true) and string.find(carly.GUIDE, "on={", 1, true), "the docs and the guide name on")
print("PASS Carly's job_edit takes on, and refuses a host older than 0.18.0")

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
