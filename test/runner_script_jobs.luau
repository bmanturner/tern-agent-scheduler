-- Scripts control their own jobs (0.21.0): a job paused by script_pause (state.json paused_reason "script" with the
-- source in paused_by) as any version reads it back, then script_list, script_pause, script_resume, script_run_now
-- and script_info.
tern.ui = setmetatable({
	span = function(t, s) return { t = t, s = s } end,
	node = function(k, p, c) return { k = k, p = p or {}, c = c } end,
	el = function(k, p, c) return { k = k, p = p or {}, c = c } end,
	text = function(spans) return { k = "text", p = {}, c = spans } end,
	rule = function(spans) return { k = "rule", p = {}, c = spans } end,
	col = function(c) return { k = "col", p = {}, c = c } end,
	row = function(c) return { k = "row", p = {}, c = c } end,
	badge = function(label, tone) return { k = "badge", p = { label = label, tone = tone }, c = {} } end,
	button = function(text, p) local q = p or {}; q.text = text; return { k = "button", p = q, c = {} } end,
}, { __index = function(_, k) return function() return { k = k, p = {}, c = {} } end end })
local jobs, runner = __mods.jobs, __mods.runner
local L = __mods.mgr_list

fake.dirs["/home/u/proj"] = true
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))
runner.load()
fake.advance(1000)

local function mkstate()
	return {
		renders = 0,
		cx = { pane = 123, cols = 100, render = function() end },
		pane_id = "123", mode = "list", looked_at = os.time(),
		seen_results = {}, seen_pending = {}, sel_idx = 1, folds = {},
		notice_at = 0, example_sel = 1,
	}
end
local function find(node, pred)
	if type(node) ~= "table" then return nil end
	if node.p ~= nil and pred(node) then return node end
	for _, c in node.c or {} do
		local hit = find(c, pred)
		if hit then return hit end
	end
	return nil
end
local function row_of(id)
	return find(L.view(mkstate()), function(n) return n.k == "item" and n.p.key == id end)
end
local function spans(v)
	local out = {}
	for _, s in v or {} do
		table.insert(out, s.t)
	end
	return table.concat(out)
end

-- 1. state.json as script_pause leaves it, read back by a fresh load: the state entry is kept as it is, the job stays
-- paused in the Paused section, and Resume clears the pause. 0.20.0's jobs.load and Resume are this code unchanged,
-- so it reads such a state the same way (its manager shows the word "paused").
local kept = assert(jobs.create({ name = "bridge-nightly", prompt = "x", when = "daily 09:00", cwd = "/home/u/proj" }, "x", "script", os.time(), "bridge"))
fake.settle()
local jf = tern.json.decode(fake.read("/d/jobs.json"))
for _, j in jf.jobs do
	if j.id == kept.id then
		j.enabled = false
	end
end
local sf = tern.json.decode(fake.read("/d/state.json"))
sf.jobs[kept.id].paused_reason = "script"
sf.jobs[kept.id].paused_by = "bridge"
sf.jobs[kept.id].next_run = nil
fake.write("/d/jobs.json", tern.json.encode(jf))
fake.write("/d/state.json", tern.json.encode(sf))
assert(jobs.load(os.time()) == "ok", "loads")
local kj = jobs.get(kept.id)
local kst = jobs.state(kept.id)
assert(kj ~= nil and kj.enabled == false and kj.invalid == nil, "the job loads, paused")
assert(kst.paused_reason == "script" and kst.paused_by == "bridge", "the state entry is kept as it is")
assert(jobs.save_state(), "saved again")
fake.settle()
local again = tern.json.decode(fake.read("/d/state.json")).jobs[kept.id]
assert(again.paused_reason == "script" and again.paused_by == "bridge", "and written back unchanged")
local prow = row_of(kept.id)
assert(prow ~= nil and prow.p.icon == "pause", "in the Paused section")
print("PASS a job paused by a script loads paused: " .. spans(prow.p.value))
assert(jobs.resume(kept.id, os.time()), "Resume")
assert(jobs.get(kept.id).enabled ~= false and jobs.state(kept.id).paused_reason == nil, "Resume clears the script's pause")
print("PASS Resume undoes a script's pause")

-- 2. the requests. Jobs: two from "bridge", one from "other", one a script made without a source, one the user made.
local ledger, const = __mods.ledger, __mods.const
fake.write(fake.omp_bin, "binary")
local seq = 0
local function request(kind, reply, fields)
	seq += 1
	local p = { format = 1, kind = kind, reply = reply }
	for k, v in pairs(fields or {}) do
		p[k] = v
	end
	fake.intent(string.format("%013d-testwin01-%04d", 1760000000000 + seq, seq), p)
	fake.advance(2500)
	return fake.reply(reply)
end
local function make(name, source, created_by)
	return assert(jobs.create({ name = name, prompt = "x", when = "daily 09:00", cwd = "/home/u/proj" }, "x", created_by or "script", os.time(), source))
end
local b1, b2 = make("bridge-one", "bridge"), make("bridge-two", "bridge")
local o1 = make("other-one", "other")
local anon = make("anon-one", nil)
local mine = make("users-own", nil, "user")
local function ids(list)
	local out = {}
	for _, v in list do
		table.insert(out, if type(v) == "table" then v.job_id .. ":" .. v.reason else v)
	end
	return table.concat(out, ",")
end
local function show(r)
	return tern.json.encode(r)
end

-- script_list: any job, by job_id or by source; each with its state
local all = request("script_list", "llllllllll01")
assert(all and all.ok == true and #all.jobs == #jobs.list(), "every job: " .. show(all))
local by = request("script_list", "llllllllll02", { source = "bridge" })
assert(by and by.ok == true and #by.jobs == 3 and by.jobs[1].job_id == kept.id and by.jobs[2].job_id == b1.id, "bridge's jobs in creation order: " .. show(by))
local e = by.jobs[2]
assert(e.name == "bridge-one" and e.source == "bridge" and e.enabled == true and e.paused_reason == nil and e.when ~= nil and type(e.next_at) == "number", "an entry: " .. show(e))
local one = request("script_list", "llllllllll03", { job_id = mine.id })
assert(one and one.ok == true and #one.jobs == 1 and one.jobs[1].source == nil, "a user's job is readable: " .. show(one))
local gone = request("script_list", "llllllllll04", { job_id = "j_zzzzzzzz" })
assert(gone and gone.ok == false and gone.error == "No job j_zzzzzzzz.", "no such job: " .. show(gone))
local wrong = request("script_list", "llllllllll05", { job_id = o1.id, source = "bridge" })
assert(wrong and wrong.ok == false and wrong.error == "No job " .. o1.id .. " from bridge.", "not that source's: " .. show(wrong))
local bad = request("script_list", "llllllllll06", { source = "bridge", state = "paused" })
assert(bad and bad.ok == false and bad.error == "Unknown field \u{201C}state\u{201D}.", "strict: " .. show(bad))
print("PASS script_list reads any job, by job_id or source")

-- script_pause by source: pauses that source's jobs only, reason "script" with paused_by; the manager names the source
local up = jobs.get(b2.id)
jobs.pause(up.id, "user") -- the user paused this one: left as it is
local p1 = request("script_pause", "pppppppppp01", { source = "bridge" })
assert(p1 and p1.ok == true and ids(p1.paused) == kept.id .. "," .. b1.id and ids(p1.skipped) == b2.id .. ":user" and p1.stopped == nil, "paused: " .. show(p1))
local st = jobs.state(b1.id)
assert(jobs.get(b1.id).enabled == false and st.paused_reason == "script" and st.paused_by == "bridge", "reason script, by bridge")
assert(jobs.get(o1.id).enabled ~= false and jobs.get(anon.id).enabled ~= false and jobs.get(mine.id).enabled ~= false, "nobody else's")
local row = row_of(b1.id)
assert(row ~= nil and row.p.icon == "pause" and spans(row.p.value) == "paused by bridge", "the list: " .. spans(row and row.p.value))
local ds = mkstate()
ds.mode, ds.detail = "detail", { job_id = b1.id }
local status = find(__mods.mgr_detail.view(ds), function(n) return n.p.role == "tas.detail-status" end)
assert(status.c[1].t == "Ⅱ Paused by bridge", "the details: " .. status.c[1].t)
local listed = request("script_list", "llllllllll07", { job_id = b1.id })
assert(listed.jobs[1].enabled == false and listed.jobs[1].paused_reason == "script" and listed.jobs[1].paused_by == "bridge" and listed.jobs[1].next_at == nil, "listed paused: " .. show(listed))
local again = request("script_pause", "pppppppppp02", { job_id = b1.id, source = "bridge" })
assert(again and again.ok == true and ids(again.paused) == b1.id, "pausing again answers the same: " .. show(again))
print("PASS script_pause pauses the source's jobs with reason script; the manager shows " .. spans(row.p.value) .. " · " .. status.c[1].t)

-- scope: another source's job, a user's job, a job without a source; neither job_id nor source
local scope = request("script_pause", "pppppppppp03", { job_id = o1.id, source = "bridge" })
assert(scope and scope.ok == false and scope.error == "Job " .. o1.id .. " wasn't made by bridge.", "another source's: " .. show(scope))
local users = request("script_pause", "pppppppppp04", { job_id = mine.id })
assert(users and users.ok == false and users.error == "Job " .. mine.id .. " wasn't made by a script without a source.", "a user's: " .. show(users))
local nobody = request("script_resume", "pppppppppp05", {})
assert(nobody and nobody.ok == false and nobody.error == "Give job_id or source.", "neither: " .. show(nobody))
local anon_p = request("script_pause", "pppppppppp06", { job_id = anon.id })
assert(anon_p and anon_p.ok == true and ids(anon_p.paused) == anon.id and jobs.state(anon.id).paused_by == nil, "a request without source: a script's job without one: " .. show(anon_p))
local anon_row = row_of(anon.id)
assert(spans(anon_row.p.value) == "paused by a script", "no source: " .. spans(anon_row.p.value))
assert(jobs.get(o1.id).enabled ~= false and jobs.get(mine.id).enabled ~= false, "nothing out of scope changed")
print("PASS script_pause and script_resume act only on the request's source's jobs")

-- script_resume: only the jobs that source's script_pause paused; a user's pause and a failures pause are skipped
jobs.pause(o1.id, "failures")
local r1 = request("script_resume", "rrrrrrrrrr01", { source = "bridge" })
assert(r1 and r1.ok == true and ids(r1.resumed) == kept.id .. "," .. b1.id and ids(r1.skipped) == b2.id .. ":user", "resumed: " .. show(r1))
assert(jobs.get(b1.id).enabled ~= false and jobs.state(b1.id).paused_reason == nil and jobs.state(b1.id).paused_by == nil, "resumed and cleared")
assert(jobs.get(b2.id).enabled == false and jobs.state(b2.id).paused_reason == "user", "the user's pause stays")
local r2 = request("script_resume", "rrrrrrrrrr02", { source = "other" })
assert(r2 and r2.ok == true and #r2.resumed == 0 and ids(r2.skipped) == o1.id .. ":failures" and jobs.get(o1.id).enabled == false, "a failures pause stays: " .. show(r2))
local r3 = request("script_resume", "rrrrrrrrrr03", { job_id = b1.id, source = "bridge" })
assert(r3 and r3.ok == true and #r3.resumed == 0 and ids(r3.skipped) == b1.id .. ":active", "an active job: " .. show(r3))
-- the manager's Resume undoes a script's pause too
request("script_pause", "rrrrrrrrrr04", { job_id = b1.id, source = "bridge" })
assert(jobs.get(b1.id).enabled == false, "paused again")
assert(jobs.resume(b1.id, os.time()) and jobs.state(b1.id).paused_by == nil, "the manager's Resume clears it")
-- a script's pause, then the user pauses it themselves: the reason is theirs, and script_resume leaves it
request("script_pause", "rrrrrrrrrr05", { job_id = b1.id, source = "bridge" })
jobs.pause(b1.id, "user")
local r4 = request("script_resume", "rrrrrrrrrr06", { job_id = b1.id, source = "bridge" })
assert(ids(r4.skipped) == b1.id .. ":user" and jobs.state(b1.id).paused_by == nil, "the user's own pause: " .. show(r4))
jobs.resume(b1.id, os.time())
jobs.resume(o1.id, os.time())
print("PASS script_resume resumes only what the source paused; skipped: " .. r1.skipped[1].reason .. ", " .. r2.skipped[1].reason .. ", " .. r3.skipped[1].reason)

-- script_run_now: a run of the source's job, its id in the reply; the run_now refusals; stop_running on pause
local rn = request("script_run_now", "nnnnnnnnnn01", { job_id = b1.id, source = "bridge" })
assert(rn and rn.ok == true and type(rn.run_id) == "string", "started: " .. show(rn))
assert(fake.run_until(function()
	local rec = ledger.get(rn.run_id)
	return rec ~= nil and rec.state == "running" and rec.trigger == "manual"
end, 30000, 500), "the reply's run is the one running")
local busy = request("script_run_now", "nnnnnnnnnn02", { job_id = b1.id, source = "bridge" })
assert(busy and busy.ok == false and busy.error == "A run is already in progress.", "busy: " .. show(busy))
local noid = request("script_run_now", "nnnnnnnnnn03", { source = "bridge" })
assert(noid and noid.ok == false and noid.error == "Give job_id.", "job_id needed: " .. show(noid))
local theirs = request("script_run_now", "nnnnnnnnnn04", { job_id = o1.id, source = "bridge" })
assert(theirs and theirs.ok == false and theirs.error == "Job " .. o1.id .. " wasn't made by bridge.", "scope: " .. show(theirs))
local typed = request("script_pause", "nnnnnnnnnn05", { job_id = b1.id, source = "bridge", stop_running = "yes" })
assert(typed and typed.ok == false and typed.error == "stop_running must be true or false.", "typed: " .. show(typed))
local kept_running = request("script_pause", "nnnnnnnnnn06", { job_id = b1.id, source = "bridge" })
assert(kept_running.ok == true and ledger.get(rn.run_id).state == "running", "a plain pause leaves the run going")
local stopping = request("script_pause", "nnnnnnnnnn07", { job_id = b1.id, source = "bridge", stop_running = true })
assert(stopping and stopping.ok == true and ids(stopping.stopped) == rn.run_id, "stop_running stops it: " .. show(stopping))
assert(ledger.get(rn.run_id).state == "cancelled", "cancelled: " .. ledger.get(rn.run_id).state)
fake.advance(5000)
-- stop_running also stops the runs of jobs it leaves as they are: a one-shot that finished while its run goes on, and
-- a job the user paused while it ran. They stay under skipped with their reason.
local shot = assert(jobs.create({ name = "bridge-once", prompt = "x", when = "in 2h", cwd = "/home/u/proj" }, "x", "script", os.time(), "bridge"))
local held_by_user = make("bridge-held", "bridge")
local started_n = 30
local function start(job)
	started_n += 1
	local r = request("script_run_now", "nnnnnnnnnn" .. started_n, { job_id = job.id, source = "bridge" })
	assert(r and r.ok == true, "started: " .. show(r))
	assert(fake.run_until(function()
		local rec = ledger.get(r.run_id)
		return rec ~= nil and rec.state == "running"
	end, 30000, 500), "running")
	return r.run_id
end
local shot_run, held_run = start(shot), start(held_by_user)
jobs.pause(shot.id, nil :: any) -- as a one-shot finishes once its run is claimed
jobs.state(shot.id).done = true
jobs.pause(held_by_user.id, "user")
local stop2 = request("script_pause", "nnnnnnnnnn20", { source = "bridge", stop_running = true })
assert(stop2 and stop2.ok == true, "ok: " .. show(stop2))
local skipped2 = {}
for _, s in stop2.skipped do
	skipped2[s.job_id] = s.reason
end
assert(skipped2[shot.id] == "finished" and skipped2[held_by_user.id] == "user", "left as they are: " .. show(stop2.skipped))
assert(table.find(stop2.stopped, shot_run) ~= nil and table.find(stop2.stopped, held_run) ~= nil, "their runs stopped: " .. show(stop2.stopped))
assert(ledger.get(shot_run).state == "cancelled" and ledger.get(held_run).state == "cancelled", "cancelled")
assert(jobs.state(held_by_user.id).paused_reason == "user" and jobs.state(shot.id).done == true, "their pauses unchanged")
fake.advance(5000)
jobs.set_paused_all(true)
local held = request("script_run_now", "nnnnnnnnnn08", { job_id = b1.id, source = "bridge" })
assert(held and held.ok == false and held.error == "All jobs are paused. Resume them to run this one.", "Pause all: " .. show(held))
jobs.set_paused_all(false)
print("PASS script_run_now answers with the run id and run_now's refusals; stop_running stops runs in progress, also of jobs it leaves as they are")

-- script_info: this version, format 1, every kind this version applies and each kind's exact field set
fake.write("plugin.toml", 'id = "tern-agent-scheduler"\nversion = "0.21.0"\n')
local info = request("script_info", "iiiiiiiiii01")
assert(info and info.ok == true and info.version == "0.21.0" and info.format == 1, "version and format: " .. show(info))
local kinds = table.concat(info.kinds, ",")
assert(kinds == "script_create,script_info,script_list,script_pause,script_resume,script_run_now,script_runs", "kinds: " .. kinds)
assert(table.concat(info.fields.script_create, ",") == "approval,expires,extensions,folder,format,kind,max_cost,name,notify,notify_results,on,only_when,overlap,profile,prompt,quiet_ok,reply,role,session,source,untrusted_project,when", "script_create: " .. table.concat(info.fields.script_create, ","))
assert(table.concat(info.fields.script_pause, ",") == "expires,format,job_id,kind,reply,source,stop_running", "script_pause: " .. table.concat(info.fields.script_pause, ","))
for _, k in info.kinds do
	assert(const.INTENT_KINDS[k] == true and type(info.fields[k]) == "table", "fields for " .. k)
end
local info_bad = request("script_info", "iiiiiiiiii02", { source = "bridge" })
assert(info_bad and info_bad.ok == false and info_bad.error == "Unknown field \u{201C}source\u{201D}.", "strict: " .. show(info_bad))
assert(__mods.ops.message({ data = { v = 1, op = "script_info" } }, runner.handlers()).code == "unknown_op", "never by plugin message")
print("PASS script_info lists every kind and the exact field set each accepts")

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
