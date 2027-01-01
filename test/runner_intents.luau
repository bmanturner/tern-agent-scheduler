-- The allowlist (the script_* kinds in const.INTENT_KINDS), every other kind's file dropped and logged once per kind per drain,
-- retry of undecodable files, script_create, script_runs and their replies; focus_manager, roles_request and
-- carly_create by message.
local jobs, runner, intents, ops = __mods.jobs, __mods.runner, __mods.intents, __mods.ops

fake.dirs["/home/u/proj"] = true
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))
runner.load()
ops.listen(runner.handlers)
fake.advance(1000)

local seq = 0
local function send(payload)
	seq += 1
	fake.intent(string.format("%013d-testwin01-%04d", 1760000000000 + seq, seq), payload)
end
local function pending()
	return #tern.fs.list("/d/intents")
end
local function settle(ms)
	fake.advance(ms or 2500)
end
-- A window's message; waits for an answer that comes later.
local function msg(op, fields)
	local data = { v = 1, op = op }
	for k, v in pairs(fields or {}) do
		data[k] = v
	end
	local later = nil
	local now = fake.message(data, {
		on_reply = function(v)
			later = v
		end,
	})
	if now ~= nil then
		return now
	end
	settle()
	return later
end
-- The "dropping <kind> files" lines logged since warn number `from`.
local function drop_lines(from)
	local out = {}
	for i = from + 1, #fake.warns do
		if fake.warns[i]:match("^intents: dropping .+ request files; only .+ are accepted$") then
			table.insert(out, fake.warns[i])
		end
	end
	table.sort(out)
	return out
end

local base = jobs.create({ name = "existing", prompt = "x", when = "manual", cwd = "/home/u/proj" }, "keep me", "user", os.time())
assert(base, "seed job")
local count0 = #jobs.list()

-- 1. only script_create files apply: create / update / delete / settings, the kinds windows sent before 0.14, the
-- 0.12 observer's kinds and a file without a kind are removed unapplied, each kind logged once per drain
local warns0 = #fake.warns
send({ format = 1, kind = "create", name = "evil", prompt = "p", when = "daily 09:00", cwd = "/home/u/proj" })
send({ format = 1, kind = "update", job_id = base.id, name = "renamed" })
send({ format = 1, kind = "delete", job_id = base.id })
send({ format = 1, kind = "settings", paused_all = true })
send({ format = 2, kind = "pause_all" })
send({ format = 1, kind = "pause_all" })
send({ format = 1, kind = "pause", job_id = base.id })
send({ format = 1, kind = "pause", job_id = base.id })
send({ format = 1, kind = "run_now", job_id = base.id, expires = os.time() + 60, window = "" })
send({ format = 1, kind = "carly_create", reply = "oldcarly0001", name = "old-carly", prompt = "p", when = "daily 09:00", folder = "/home/u/proj", expires = os.time() + 60 })
send({ format = 1, kind = "check_conditions", reply = "oldcheck0001", job_id = base.id, expires = os.time() + 60 })
send({ format = 1, kind = "focus_manager" })
send({ format = 1, kind = "obs", block = "17", state = "idle", seen_at = os.time() })
send({ format = 1, kind = "session_ended" })
send({ format = 1, name = "no kind" })
settle()
assert(#jobs.list() == count0 and jobs.get(base.id).name == "existing", "dropped kinds changed no job")
assert(jobs.get(base.id).enabled ~= false and jobs.settings().paused_all == false, "pause, pause_all and settings not applied")
assert(#fake.calls_of("new") == 0 and #fake.calls_of("focus") == 0, "run_now and focus_manager not applied")
assert(fake.reply("oldcarly0001") == nil and fake.reply("oldcheck0001") == nil, "no reply for a dropped kind")
assert(pending() == 0, "dropped files are removed")
local lines = drop_lines(warns0)
local seen_line = {}
for _, l in ipairs(lines) do
	assert(not seen_line[l], "logged once per kind: " .. l)
	seen_line[l] = true
	print("log " .. l)
end
assert(#lines == 13, "one line per kind: " .. #lines)
print("PASS other kinds dropped unapplied, one log line per kind")

local warns1 = #fake.warns
send({ format = 1, kind = "pause", job_id = base.id })
send({ format = 1, kind = "pause", job_id = base.id })
settle()
local again = drop_lines(warns1)
assert(#again == 1 and again[1] == "intents: dropping pause request files; only script_create, script_info, script_list, script_pause, script_resume, script_run_now, script_runs are accepted", "later drain: " .. table.concat(again, "; "))
assert(jobs.get(base.id).enabled ~= false and pending() == 0, "still dropped")
print("PASS a later drain logs its kinds again, once each")

send({ format = 2, kind = "script_create", reply = "badformat001", name = "f2", prompt = "p", when = "daily 09:00", folder = "/home/u/proj" })
settle()
assert(fake.reply("badformat001") == nil and #jobs.list() == count0 and pending() == 0, "script_create in another format dropped")
print("PASS script_create in another format dropped without a reply")

-- 2. undecodable file: retried, then dropped after INTENT_RETRY_S
fake.write("/d/intents/1760000009999-testwin01-0099.json", "{not json")
settle(5000)
assert(pending() == 1, "kept for retry")
fake.advance(65000)
assert(pending() == 0, "dropped after 60 s")
print("PASS undecodable intent retried then dropped")

-- 3. focus_manager and roles_request, by message (runner_ops covers run_now, pause and resume)
fake.live_panes[#fake.live_panes + 1] = "4242"
runner.add_manager("4242")
local fm = msg("focus_manager")
assert(fm and fm.ok == true, "focus_manager: " .. tern.json.encode(fm))
settle()
local focus = fake.calls_of("focus")
assert(focus[#focus][3] == "4242", "focus_manager focuses the newest manager block")
local rr = msg("roles_request", { cwd = "/home/u/proj" })
assert(rr and rr.ok == true and #fake.calls_of("config") >= 1, "roles_request reads roles: " .. tern.json.encode(rr))
print("PASS focus_manager, roles_request")

-- 4. carly_create, by message
local function carly(fields)
	return msg("carly_create", fields)
end

local r1 = carly({ name = "carly-smoke", prompt = "Reply with exactly: RESULT: pong", when = "weekdays 9am", folder = "~/proj" })
assert(r1 and r1.ok == true, "carly_create ok: " .. tern.json.encode(r1))
assert(r1.when == "Weekdays at 09:00", "when text: " .. tostring(r1.when))
assert(r1.name == "carly-smoke" and r1.folder == "~/proj" and r1.role == "@default" and r1.approval == "Hands-off", "reply fields")
assert(type(r1.next) == "string" and r1.next ~= "manual only", "next run text: " .. tostring(r1.next))
local made = jobs.get(r1.job_id)
assert(made and made.approval == "yolo" and made.created_by == "carly" and made.role == "default" and made.cwd == "/home/u/proj", "job fields")
assert(made.enabled == true and jobs.state(made.id).next_run ~= nil, "armed immediately")
assert(jobs.prompt(made.id) == "Reply with exactly: RESULT: pong", "prompt stored")
local snap = tern.json.decode(fake.read("/d/snapshot.json"))
local in_snap = false
for _, j in ipairs(snap.jobs) do
	if j.id == made.id and j.created_by == "carly" then
		in_snap = true
	end
end
assert(in_snap, "snapshot published before the reply")
print("PASS carly_create success (weekdays 9am, hands-off, created_by carly)")

local r2 = carly({ name = "too-often", prompt = "p", when = "every 2m", folder = "/home/u/proj" })
assert(r2 and r2.ok == false, "interval refused")
assert(r2.error == "Agent runs shorter than 5 minutes apart tend to overlap. Use every 5m or more.", "interval copy: " .. tostring(r2.error))
print("PASS carly_create interval error")

local r3 = carly({ name = "Carly-Smoke", prompt = "p", when = "daily 09:00", folder = "/home/u/proj" })
assert(r3 and r3.ok == false and r3.error:find("already exists", 1, true), "duplicate name refused: " .. tostring(r3 and r3.error))
print("PASS carly_create duplicate name error")

local r4 = carly({ prompt = "Summarize the open pull requests on this repo today", when = "daily 09:00", folder = "/home/u/proj", role = "@smol" })
assert(r4 and r4.ok == true and r4.name == "summarize-the-open-pull-requests" and r4.role == "@smol", "derived name and @ stripped: " .. tern.json.encode(r4))
local r5 = carly({ prompt = "Summarize the open pull requests on this repo today", when = "daily 10:00", folder = "/home/u/proj" })
assert(r5 and r5.ok == true and r5.name == "summarize-the-open-pull-requests-2", "derived name made unique: " .. tostring(r5 and r5.name))
print("PASS carly_create name derivation")

local r6 = carly({ name = "nofolder", prompt = "p", when = "daily 09:00", folder = "/nope/nothing" })
assert(r6 and r6.ok == false and r6.error == "That folder doesn't exist: /nope/nothing", "folder copy: " .. tostring(r6 and r6.error))
local r7 = carly({ name = "long", prompt = string.rep("x", 12001), when = "daily 09:00", folder = "/home/u/proj" })
assert(r7 and r7.ok == false and r7.error == "That prompt is too long for Carly. Use the manager.", "prompt cap copy")
local r8 = carly({ name = "nowhen", prompt = "p", when = "whenever you like", folder = "/home/u/proj" })
assert(r8 and r8.ok == false, "unparsable schedule refused")
print("PASS carly_create folder, prompt cap, schedule errors")

local rq = carly({ name = "quiet-carly", prompt = "p", when = "daily 09:00", folder = "/home/u/proj", quiet_ok = true })
assert(rq and rq.ok == true and rq.quiet_ok == true and jobs.get(rq.job_id).quiet_ok == true, "quiet_ok stored: " .. tern.json.encode(rq))
assert(r1.quiet_ok == false and jobs.get(r1.job_id).quiet_ok ~= true, "quiet off unless asked")
local rq2 = carly({ name = "quiet-bad", prompt = "p", when = "daily 09:00", folder = "/home/u/proj", quiet_ok = "yes" })
assert(rq2 and rq2.ok == false and rq2.error == "quiet_ok must be true or false.", "quiet_ok type copy: " .. tostring(rq2 and rq2.error))
print("PASS carly_create quiet_ok")

-- cached roles: an absent role is refused with the list
local got
runner.roles("/home/u/proj", function(list)
	got = list
end)
settle(1000)
assert(got and got[1] == "default" and got[2] == "smol", "roles read and sorted")
local r9 = carly({ name = "badrole", prompt = "p", when = "daily 09:00", folder = "/home/u/proj", role = "@nope" })
assert(r9 and r9.ok == false and r9.error == "No role @nope here. Roles: @default, @smol, @task, @plan, @slow, @commit, @advisor, @tiny, @memory, @vision", "role copy: " .. tostring(r9 and r9.error))
print("PASS carly_create cached role check")

-- 5. script_create: the public contract
local function script(reply, fields)
	local p = { format = 1, kind = "script_create", reply = reply }
	for k, v in pairs(fields) do
		p[k] = v
	end
	send(p)
	settle()
	return fake.reply(reply)
end
local function last_notice()
	local osa = fake.calls_of("osascript")
	local argv = osa[#osa]
	return argv and argv[#argv - 1]
end
local function snap_entry(id)
	for _, j in ipairs(tern.json.decode(fake.read("/d/snapshot.json")).jobs) do
		if j.id == id then
			return j
		end
	end
	return nil
end

local s1 = script("sssssssssss1", { source = "ci-bot", name = "nightly-ci", prompt = "p", when = "daily 09:00", folder = "~/proj" })
assert(s1 and s1.ok == true, "script_create ok: " .. tern.json.encode(s1))
assert(s1.source == "ci-bot" and type(s1.next_at) == "number" and s1.approval == "Hands-off", "reply fields: " .. tern.json.encode(s1))
local sj = jobs.get(s1.job_id)
assert(sj and sj.created_by == "script" and sj.created_source == "ci-bot" and sj.approval == "yolo", "job fields")
local se = snap_entry(sj.id)
assert(se and se.created_by == "script" and se.created_source == "ci-bot", "snapshot carries the creator")
assert(last_notice() == "ci-bot scheduled nightly-ci \u{00B7} Hands-off \u{00B7} ~/proj", "notification: " .. tostring(last_notice()))
print("PASS script_create success (source, default approval, snapshot, notification)")

local s2 = script("sssssssssss2", { name = "plain-script", prompt = "p", when = "daily 10:00", folder = "/home/u/proj" })
assert(s2 and s2.ok == true and s2.source == nil, "no source in reply: " .. tern.json.encode(s2))
local sj2 = jobs.get(s2.job_id)
assert(sj2.created_by == "script" and sj2.created_source == nil, "script job without source")
assert(tostring(last_notice()):sub(1, #"A script scheduled plain-script") == "A script scheduled plain-script", "notification: " .. tostring(last_notice()))
print("PASS script_create without source")

local count_s = #jobs.list()
local bad = {
	{ "sssssssssss3", { overlap = 5, name = "x1", prompt = "p", when = "daily 09:00", folder = "/home/u/proj" }, "overlap must be text." },
	{ "sssssssssss4", { name = "x2", prompt = "p", when = "daily 09:00", cwd = "/home/u/proj" }, "Unknown field \u{201C}cwd\u{201D}." },
	{ "sssssssssss5", { name = 5, prompt = "p", when = "daily 09:00", folder = "/home/u/proj" }, "name must be text." },
	{ "sssssssssss6", { source = "ci bot", name = "x3", prompt = "p", when = "daily 09:00", folder = "/home/u/proj" }, "source: use 1 to 24 letters, digits, - or _." },
	{ "sssssssssss7", { expires = "soon", name = "x4", prompt = "p", when = "daily 09:00", folder = "/home/u/proj" }, "expires must be a number (unix seconds)." },
}
for _, c in ipairs(bad) do
	local r = script(c[1], c[2])
	assert(r and r.ok == false and r.error == c[3], "refused " .. c[1] .. ": " .. tern.json.encode(r))
end
assert(#jobs.list() == count_s, "no job made from a refused request")
print("PASS script_create refuses unknown and mistyped fields")

-- profile, approval and overlap: set by the request, approval no looser than the user's default
do
	fake.dirs["/home/u/.omp/profiles/work/agent"] = true
	local r = script("pppppppppp01", { name = "in-profile", prompt = "p", when = "daily 09:00", folder = "/home/u/proj", profile = "work", approval = "write", overlap = "queue" })
	assert(r and r.ok == true and r.profile == "work" and r.overlap == "queue" and r.approval == "Ask before commands", "reply fields: " .. tern.json.encode(r))
	local j = jobs.get(r.job_id)
	assert(j.profile == "work" and j.approval == "write" and j.overlap == "queue", "job fields")
	assert(type(j.requires) == "table" and table.find(j.requires, "profile") ~= nil, "requires lists profile")
	local d = script("pppppppppp02", { name = "default-profile", prompt = "p", when = "daily 09:00", folder = "/home/u/proj", profile = "default" })
	assert(d and d.ok == true and d.profile == nil and d.overlap == "skip" and jobs.get(d.job_id).profile == nil and jobs.get(d.job_id).requires == nil, "default profile stored as absent: " .. tern.json.encode(d))
	local before = #jobs.list()
	for _, c in ipairs({
		{ "pppppppppp03", { profile = "nope" }, "There's no omp profile named nope." },
		{ "pppppppppp04", { profile = "Bad Name" }, "Profile names use lowercase letters, numbers, ., - and _." },
		{ "pppppppppp05", { overlap = "sometimes" }, "Pick skip, queue or parallel." },
	}) do
		local req = { name = "refused-" .. c[1], prompt = "p", when = "daily 09:00", folder = "/home/u/proj" }
		for k, v in pairs(c[2]) do
			req[k] = v
		end
		local rr = script(c[1], req)
		assert(rr and rr.ok == false and rr.error == c[3], "refused " .. c[1] .. ": " .. tern.json.encode(rr))
	end
	assert(jobs.set_settings({ defaults = { approval = "write" } }))
	local loose = script("pppppppppp06", { name = "too-loose", prompt = "p", when = "daily 09:00", folder = "/home/u/proj", approval = "yolo" })
	assert(loose and loose.ok == false and loose.error == "approval can't be looser than your default, write.", "looser refused: " .. tern.json.encode(loose))
	local strict = script("pppppppppp07", { name = "stricter", prompt = "p", when = "daily 09:00", folder = "/home/u/proj", approval = "always_ask" })
	assert(strict and strict.ok == true and jobs.get(strict.job_id).approval == "always_ask", "stricter accepted: " .. tern.json.encode(strict))
	assert(jobs.set_settings({ defaults = { approval = "yolo" } }))
	assert(#jobs.list() == before + 1, "only the stricter one made")
	count_s = #jobs.list()
end
print("PASS script_create sets profile, approval and overlap; approval no looser than the default")

local s8 = script("sssssssssss8", { expires = os.time() - 1, name = "late", prompt = "p", when = "daily 09:00", folder = "/home/u/proj" })
assert(s8 and s8.ok == false and s8.error == "Timed out before Agent Scheduler could create it.", "expired copy: " .. tern.json.encode(s8))
assert(#jobs.list() == count_s, "no job from an expired request")
print("PASS script_create expired")

local rc = carly({ name = "carly-again", prompt = "p", when = "daily 11:00", folder = "/home/u/proj" })
assert(rc and rc.ok == true and rc.source == nil, "carly ok: " .. tern.json.encode(rc))
local cj = jobs.get(rc.job_id)
assert(cj.created_by == "carly" and cj.created_source == nil, "carly job marked by Carly")
assert(tostring(last_notice()):sub(1, #"Carly scheduled ") == "Carly scheduled ", "carly notification: " .. tostring(last_notice()))
print("PASS carly_create still marked by Carly")

-- The creation banner follows the new job's system_notification once defaults apply: off, no banner.
assert(jobs.set_settings({ defaults = { system_notification = false } }))
local n_banners = #fake.calls_of("osascript")
local sq = script("sssssssssss9", { source = "ci-bot", name = "no-banner-script", prompt = "p", when = "daily 12:00", folder = "/home/u/proj" })
assert(sq and sq.ok == true and jobs.get(sq.job_id).system_notification == false, "script job made without a banner: " .. tern.json.encode(sq))
local cq = carly({ name = "no-banner-carly", prompt = "p", when = "daily 13:00", folder = "/home/u/proj" })
assert(cq and cq.ok == true and jobs.get(cq.job_id).system_notification == false, "carly job made without a banner: " .. tern.json.encode(cq))
assert(#fake.calls_of("osascript") == n_banners, "no creation banner while system notifications are off")
assert(jobs.set_settings({ defaults = { system_notification = true } }))
print("PASS creation banner only when the job's system notification is on")

-- extensions: full paths that exist, each once, up to 8; echoed in the reply; also for an untrusted folder
do
	fake.write("/home/u/ext/guard.ts", "export default function () {}")
	fake.dirs["/home/u/ext/pack"] = true
	local before = #jobs.list()
	local r = script("eeeeeeeeee01", { name = "with-ext", prompt = "p", when = "daily 09:00", folder = "/home/u/proj", extensions = { "/home/u/ext/guard.ts", "~/ext/pack/" } })
	assert(r and r.ok == true and #r.extensions == 2 and r.extensions[1] == "/home/u/ext/guard.ts" and r.extensions[2] == "/home/u/ext/pack", "reply echoes them as saved: " .. tern.json.encode(r))
	local j = jobs.get(r.job_id)
	assert(#j.extensions == 2 and table.find(j.requires, "extensions") ~= nil, "job fields")
	local u = script("eeeeeeeeee02", { name = "untrusted-ext", prompt = "p", when = "daily 09:00", folder = "/home/u/proj", untrusted_project = true, extensions = { "/home/u/ext/guard.ts" } })
	assert(u and u.ok == true and u.untrusted_project == true and u.extensions[1] == "/home/u/ext/guard.ts", "an untrusted folder takes the caller's extensions: " .. tern.json.encode(u))
	local e = script("eeeeeeeeee03", { name = "empty-ext", prompt = "p", when = "daily 09:00", folder = "/home/u/proj", extensions = {} })
	assert(e and e.ok == true and e.extensions == nil and jobs.get(e.job_id).extensions == nil and jobs.get(e.job_id).requires == nil, "an empty list: none")
	local nine = {}
	for i = 1, 9 do
		nine[i] = "/home/u/ext/guard.ts"
	end
	for _, c in ipairs({
		{ "eeeeeeeeee04", { "/home/u/ext/nope.ts" }, "There's no extension at /home/u/ext/nope.ts." },
		{ "eeeeeeeeee05", { "ext/guard.ts" }, "Use a full path starting with / or ~ for the extension ext/guard.ts." },
		{ "eeeeeeeeee06", nine, "Use up to 8 extensions." },
		{ "eeeeeeeeee07", { "/home/u/ext/guard.ts", "~/ext/guard.ts" }, "The extension /home/u/ext/guard.ts is listed twice." },
		{ "eeeeeeeeee08", "/home/u/ext/guard.ts", "extensions must be a list of full paths." },
		{ "eeeeeeeeee09", { 5 }, "extensions must be a list of full paths." },
	}) do
		local rr = script(c[1], { name = "refused-" .. c[1], prompt = "p", when = "daily 09:00", folder = "/home/u/proj", extensions = c[2] })
		assert(rr and rr.ok == false and rr.error == c[3], "refused " .. c[1] .. ": " .. tern.json.encode(rr))
	end
	assert(#jobs.list() == before + 3, "only the valid ones made")
end
print("PASS script_create extensions: full paths that exist, each once, up to 8, echoed")

-- script_runs: a job's runs by job_id, or every job one source made, newest first, from the ledger
do
	local ledger = __mods.ledger
	fake.write(fake.omp_bin, "binary")
	fake.set_omp_version("19.9.0")
	__mods.bins.invalidate() -- resolved again: this omp pins each run's session id
	local function runs(reply, fields)
		local p = { format = 1, kind = "script_runs", reply = reply }
		for k, v in pairs(fields) do
			p[k] = v
		end
		send(p)
		settle()
		return fake.reply(reply)
	end
	local a = script("rrrrrrrrrr01", { source = "runs-bot", name = "runs-a", prompt = "p", when = "manual", folder = "/home/u/proj" })
	local b = script("rrrrrrrrrr02", { source = "runs-bot", name = "runs-b", prompt = "p", when = "manual", folder = "/home/u/proj" })
	local c = script("rrrrrrrrrr03", { source = "other-bot", name = "runs-c", prompt = "p", when = "manual", folder = "/home/u/proj" })
	local function run_once(job_id, stop)
		assert(runner.run_now(job_id))
		local rec
		assert(fake.run_until(function()
			rec = ledger.recent(job_id, 1)[1]
			return rec ~= nil and rec.state == "running"
		end, 30000, 500), "running")
		if stop then
			runner.stop(rec.run_id)
			fake.advance(60000)
		end
		return ledger.get(rec.run_id)
	end
	local a1 = run_once(a.job_id, true)
	local b1 = run_once(b.job_id, true)
	run_once(c.job_id, true)
	local a2 = run_once(a.job_id, false)
	assert(type(a2.session_id) == "string" and a2.session_pinned == true, "the run has its pinned session id")

	local byjob = runs("rrrrrrrrrr04", { job_id = a.job_id })
	assert(byjob and byjob.ok == true and #byjob.runs == 2, "by job_id: " .. tern.json.encode(byjob))
	local top = byjob.runs[1]
	assert(top.run_id == a2.run_id and byjob.runs[2].run_id == a1.run_id, "newest first")
	assert(top.session_id == a2.session_id and top.job_id == a.job_id and top.job_name == "runs-a" and top.state == "running"
		and top.trigger == "manual" and top.slot == a2.slot and top.created == a2.created and top.started == a2.started and top.ended == nil,
		"the run's fields: " .. tern.json.encode(top))
	local done = byjob.runs[2]
	assert(done.state == "cancelled" and done.reason_code == a1.reason_code and done.ended == a1.ended and done.session_id == a1.session_id, "an ended run: " .. tern.json.encode(done))

	local bysource = runs("rrrrrrrrrr05", { source = "runs-bot" })
	local got = {}
	for _, r in ipairs(bysource.runs) do
		table.insert(got, r.run_id)
	end
	assert(table.concat(got, ",") == table.concat({ a2.run_id, b1.run_id, a1.run_id }, ","), "by source, not another's: " .. tern.json.encode(bysource))
	local since = runs("rrrrrrrrrr06", { source = "runs-bot", since = b1.created })
	assert(#since.runs == 2 and since.runs[2].run_id == b1.run_id, "since: " .. tern.json.encode(since))
	local one = runs("rrrrrrrrrr07", { source = "runs-bot", limit = 1 })
	assert(#one.runs == 1 and one.runs[1].run_id == a2.run_id, "limit")
	local both = runs("rrrrrrrrrr08", { job_id = b.job_id, source = "runs-bot" })
	assert(#both.runs == 1 and both.runs[1].run_id == b1.run_id, "job_id and source: that job")

	local long = ledger.get(a1.run_id)
	long.summary = string.rep("\u{00E9}", 600)
	ledger.save(long)
	local clipped = runs("rrrrrrrrrr09", { job_id = a.job_id, since = a1.created, limit = 2 })
	assert(utf8.len(clipped.runs[2].summary) == 500, "summary cut to 500 characters: " .. tostring(utf8.len(clipped.runs[2].summary)))

	local empty = runs("rrrrrrrrrr10", { source = "nobody" })
	assert(empty and empty.ok == true and #empty.runs == 0, "no jobs from that source: no runs")
	assert(fake.read("/d/replies/rrrrrrrrrr10.json"):find('"runs":[]', 1, true) ~= nil, "an empty list, not an object")

	for _, e in ipairs({
		{ "rrrrrrrrrr11", { job_id = a.job_id, state = "running" }, "Unknown field \u{201C}state\u{201D}." },
		{ "rrrrrrrrrr12", { job_id = "j_zzzzzzzz" }, "No job j_zzzzzzzz." },
		{ "rrrrrrrrrr13", { job_id = a.job_id, source = "other-bot" }, "No job " .. a.job_id .. " from other-bot." },
		{ "rrrrrrrrrr14", {}, "Give job_id or source." },
		{ "rrrrrrrrrr15", { source = "runs-bot", limit = 51 }, "limit must be a whole number from 1 to 50." },
		{ "rrrrrrrrrr16", { source = "runs-bot", limit = 2.5 }, "limit must be a whole number from 1 to 50." },
		{ "rrrrrrrrrr17", { source = "runs-bot", since = "today" }, "since must be a number (unix seconds)." },
		{ "rrrrrrrrrr18", { job_id = 7 }, "job_id must be text." },
		{ "rrrrrrrrrr19", { source = "runs-bot", expires = os.time() - 1 }, "Timed out before Agent Scheduler could read the runs." },
	}) do
		local rr = runs(e[1], e[2])
		assert(rr and rr.ok == false and rr.error == e[3], "refused " .. e[1] .. ": " .. tern.json.encode(rr))
	end
	runner.stop(a2.run_id)
	fake.advance(5000)
end
print("PASS script_runs by job_id or source, since and limit, newest first, with each run's session id")

-- replies are pruned after REPLY_TTL_S
assert(#tern.fs.list("/d/replies") > 0, "replies exist")
for path in pairs(fake.files) do
	assert(not path:find("^/d/tmp/reply%-"), "a reply is moved into replies/, not left in tmp/: " .. path)
end
intents.prune(os.time())
fake.jump_wall(400)
intents.prune(os.time())
fake.settle()
assert(#tern.fs.list("/d/replies") == 0, "replies pruned")
print("PASS replies pruned")

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
