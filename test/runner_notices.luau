-- Notifications through Tern (plan D): the host decides and publishes notices; the window they target posts them
-- under Tern's name on the run's pane (a toast while Tern is active), leaves needs-you ones to Tern's own Needs
-- attention setting, takes them back once resolved, and a click opens the run. With no window attached, or no
-- answer within 10 s, the host posts the notice itself, exactly once.
tern.chrome = tern.chrome or { refresh = function() end }
local jobs, runner, notify, status, wsnap = __mods.jobs, __mods.runner, __mods.notify, __mods.status, __mods.wsnap
local NEEDS_SETTING = "agents.notify_needs_attention"
local OPEN_MANAGER = "plugin.tern-agent-scheduler.open-manager"
-- A notice reaches snapshot.json on the next pump (every const.PUMP_MS), not in the call that decided it.
local PUBLISHED_MS = __mods.const.PUMP_MS + 500

fake.dirs["/home/u/proj"] = true
fake.write(fake.omp_bin, "binary")
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))

-- Windows attached to Tern's daemon, as lib/daemon_events reports them (nil: not known yet).
local attached: number? = 1
local okde, de = pcall(function()
	return __mods.daemon_events
end)
if not okde or type(de) ~= "table" then
	de = {}
	rawset(__mods, "daemon_events", de)
end
de.windows_attached = function()
	return attached
end

runner.load()
-- The host half's `message` hook, as host.luau registers it: windows answer notices over messages.
pcall(function()
	__mods.ops.listen(__mods.runner.handlers)
end)
fake.advance(1000)
jobs.set_settings({ welcomed = true })

local function snap()
	return tern.json.decode(fake.files["/d/snapshot.json"])
end
local function notice_in(s, id)
	for _, n in ipairs(s.notices or {}) do
		if n.id == id then
			return n
		end
	end
	return nil
end
local function pending(id)
	for _, n in ipairs(notify.pending()) do
		if n.id == id then
			return n
		end
	end
	return nil
end
-- What the window sent this machine's host half for `op` (about notice or run `id` when given), oldest first.
local function sent_of(op, id)
	local out = {}
	for _, s in ipairs(fake.sent_of(op, "local")) do
		if id == nil or s.data.id == id or s.data.run_id == id then
			table.insert(out, s.data)
		end
	end
	return out
end
local function osa()
	return #fake.calls_of("osascript")
end

-- A window cx that records what it was asked to do. `pane`: the pane any run block resolves to in it (nil: the
-- block isn't in this window); `blocks`: instead, the pane each block resolves to; `active`: Tern is the active app
-- (cx:notify posts nothing); `tern_needs`: Tern's Needs attention setting.
local function make_cx(opts)
	local cx
	cx = fake.window_cx({
		notified = {},
		removed = {},
		cleared = {},
		toasts = {},
		actions_run = {},
		window_key = function(_self)
			return opts.win or ""
		end,
		session = {
			resolve = function(_self, spec)
				if opts.blocks ~= nil then
					return opts.blocks[tostring(spec)]
				end
				return if tostring(spec):match("^%d+$") then opts.pane else nil
			end,
			clear_alert = function(_self, pane)
				table.insert(cx.cleared, pane)
				return true
			end,
		},
		settings = {
			get = function(_self, key)
				return if key == NEEDS_SETTING then opts.tern_needs else nil
			end,
		},
		actions = {
			describe = function(_self, id)
				return { id = id, label = "", group = "Agent Scheduler", keys = {}, available = true }
			end,
		},
		notify = function(_self, o)
			table.insert(cx.notified, o)
			return opts.active ~= true
		end,
		remove_notification = function(_self, id)
			table.insert(cx.removed, id)
		end,
		toast = function(_self, level, text, sub)
			table.insert(cx.toasts, { level = level, text = text, sub = sub })
		end,
		action = function(_self, name)
			table.insert(cx.actions_run, name)
		end,
	})
	return cx
end

-- Starts a run of a new job and returns it once it is running.
local function start(name)
	local job = jobs.create({ name = name, prompt = "x", when = "manual", cwd = "/home/u/proj" }, "do it", "user", os.time())
	assert(runner.run_now(job.id))
	local run
	assert(fake.run_until(function()
		for _, r in ipairs(runner.inflight()) do
			if r.job_id == job.id and r.state == "running" then
				run = r
			end
		end
		return run ~= nil
	end, 30000, 500), name .. " running")
	return run
end

-- Starts a run of a new job and ends it with exit status 1 (failed): its first failure notifies.
local function fail(name)
	local run = start(name)
	local job = { id = run.job_id }
	fake.exit_block(tonumber(run.block), 1)
	assert(fake.run_until(function()
		for _, r in ipairs(runner.inflight()) do
			if r.job_id == job.id then
				return false
			end
		end
		return true
	end, 60000, 500), name .. " ended")
	return run.run_id, tostring(run.block)
end

-- ---------- posted by the window, on the run's pane ----------
local osa0 = osa()
local r1, b1 = fail("nightly")
fake.advance(PUBLISHED_MS)
local id1 = r1 .. ":failed"
local n1 = notice_in(snap(), id1)
assert(n1 ~= nil and n1.state == "new", "the failure is published for a window")
assert(n1.block == b1 and (n1.window or "") == "", "it targets the run's window and block")
local cx1 = make_cx({ pane = 7 })
status.reset()
local covered = status.notices(cx1, snap(), os.time())
assert(#cx1.notified == 1, "one banner, got " .. #cx1.notified)
local p1 = cx1.notified[1]
assert(p1.id == id1 and p1.pane == 7, "id and pane: " .. tostring(p1.id) .. " " .. tostring(p1.pane))
assert(#cx1.toasts == 0 and covered[r1] == true, "no toast, and the window's own failure toast is left out")
print("posted: " .. p1.title .. " · pane " .. p1.pane)
assert(#sent_of("notice_ack", id1) == 1 and sent_of("notice_ack", id1)[1].outcome == "posted", "acknowledged as posted")
fake.advance(3000)
assert(pending(id1) ~= nil and pending(id1).state == "shown", "kept, to be taken back once seen")
fake.advance(15000)
assert(osa() == osa0, "the host never posts it too, got " .. (osa() - osa0))
status.notices(cx1, snap(), os.time())
assert(#cx1.notified == 1, "never posted twice")
print("PASS the run's window posts the notice under Tern's name on its pane; the host doesn't post it too")

-- ---------- taken back once seen; the pane's alert cleared ----------
runner.ack_failed(r1)
fake.advance(2000)
assert(notice_in(snap(), id1).gone == true, "published as gone")
status.notices(cx1, snap(), os.time())
assert(#cx1.removed == 1 and cx1.removed[1] == id1, "banner taken back")
assert(#cx1.cleared == 1 and cx1.cleared[1] == 7, "pane alert cleared")
fake.advance(3000)
assert(pending(id1) == nil, "dropped once taken back")
print("PASS marking a failure seen takes its banner back and clears the pane's alert")

-- ---------- a toast while Tern is active ----------
local cx2 = make_cx({ pane = 8, active = true })
status.reset()
wsnap.reset()
wsnap.poll()
status.update(cx2, os.time())
local r2, b2 = fail("weekly")
fake.advance(PUBLISHED_MS)
wsnap.poll()
status.update(cx2, os.time())
local about = {}
for _, t in cx2.toasts do
	if t.text:find("weekly", 1, true) then
		table.insert(about, t)
	end
end
assert(#cx2.notified == 1, "it tried a banner first")
assert(#about == 1, "exactly one toast, got " .. #about)
print("toast: " .. about[1].level .. " · " .. about[1].text)
assert(sent_of("notice_ack", r2 .. ":failed")[1].outcome == "toasted", "acknowledged as toasted")
fake.advance(3000)
assert(pending(r2 .. ":failed") == nil, "a toasted notice is done")
local osa2 = osa()
fake.advance(15000)
assert(osa() == osa2, "no fallback for a toasted notice")
print("PASS while Tern is active the window shows its toast instead, once")

-- ---------- needs-you: left to Tern when its Needs attention setting is on ----------
local now = os.time()
local needs = {
	notices = {
		{ id = "r_nx_1:needs_input", run_id = "r_nx_1", key = "needs_input", kind = "needs_you", state = "new", title = "triage needs you", body = "Approve bash: git push", level = "info", block = "40", at = now },
	},
}
local cx3 = make_cx({ pane = 9, tern_needs = true })
status.reset()
status.notices(cx3, needs, now)
assert(#cx3.notified == 0 and #cx3.toasts == 0, "nothing posted while Tern notifies it")
assert(sent_of("notice_ack", "r_nx_1:needs_input")[1].outcome == "skipped", "acknowledged as skipped")
local cx4 = make_cx({ pane = 9, tern_needs = false })
status.reset()
status.notices(cx4, needs, now)
assert(#cx4.notified == 1 and cx4.notified[1].pane == 9, "posted when Tern's setting is off")
print("needs you: " .. cx4.notified[1].title .. " · " .. cx4.notified[1].body)
local cx5 = make_cx({ pane = 9, tern_needs = false, active = true })
status.reset()
status.notices(cx5, needs, now)
print("needs you, toast: " .. cx5.toasts[1].text .. " · " .. cx5.toasts[1].sub)
local cx_other = make_cx({ pane = 9, win = "w-2" })
status.reset()
status.notices(cx_other, needs, now)
assert(#cx_other.notified == 0 and #cx_other.toasts == 0, "another window leaves it alone")
print("PASS needs-you notices are skipped while Tern's Needs attention is on, posted otherwise, only in their window")

-- ---------- needs-you taken back once the run stops waiting ----------
local run_n = { run_id = "r_nx_2", job_id = "j_none", job_name = "triage", block = "41", state = "needs_input" }
assert(notify.send(run_n, "needs_input", "triage needs you", "Waiting for you.", ""), "queued")
assert(notify.ack("r_nx_2:needs_input", "posted"), "posted")
local out = notify.published({ run_n }, os.time())
assert(notice_in({ notices = out }, "r_nx_2:needs_input").gone == nil, "still waiting")
run_n.state = "running"
out = notify.published({ run_n }, os.time())
assert(notice_in({ notices = out }, "r_nx_2:needs_input").gone == true, "resolved")
local cx6 = make_cx({ pane = 10 })
status.reset()
status.notices(cx6, { notices = out }, os.time())
assert(#cx6.removed == 1 and cx6.removed[1] == "r_nx_2:needs_input" and #cx6.notified == 0, "taken back, not posted")
print("PASS a needs-you banner is taken back once the run stops waiting")

-- ---------- no answer: the host posts it, exactly once, across a reload ----------
attached = nil
local osa3 = osa()
local r3 = fail("hourly")
fake.advance(PUBLISHED_MS)
local stale = snap()
assert(notice_in(stale, r3 .. ":failed") ~= nil and osa() == osa3, "waiting for a window")
notify.reset() -- a host reload: the notice comes back from kv
assert(pending(r3 .. ":failed") ~= nil, "restored")
fake.advance(10000)
assert(osa() == osa3 + 1, "posted by the host after 10 s, got " .. (osa() - osa3))
local argv = fake.calls_of("osascript")[osa3 + 1]
print("fallback: " .. argv[#argv])
fake.advance(30000)
assert(osa() == osa3 + 1, "only once")
local cx7 = make_cx({ pane = 11 })
status.reset()
status.notices(cx7, stale, os.time())
assert(#cx7.notified == 0, "a window catching up late doesn't post it again")
print("PASS with no answer in 10 s the host posts the notice itself, once")

-- ---------- no window attached: the host posts it at once ----------
attached = 0
local osa4 = osa()
local r4 = fail("monthly")
assert(osa() == osa4 + 1, "posted at once, got " .. (osa() - osa4))
fake.advance(1000)
assert(notice_in(snap(), r4 .. ":failed") == nil, "nothing left for a window")
fake.advance(20000)
assert(osa() == osa4 + 1, "only once")
attached = 1
print("PASS with no window attached the host posts the notice at once, once")

-- ---------- a run notified before the upgrade isn't notified again ----------
local old = { run_id = "r_old_1", job_id = "j_none", job_name = "legacy", state = "needs_input", notified = { needs_input = os.time() - 60 } }
local osa5 = osa()
assert(notify.send(old, "needs_input", "legacy needs you", "Waiting for you.", nil) == false, "already notified")
assert(pending("r_old_1:needs_input") == nil and osa() == osa5, "no notice, no banner")
print("PASS run.notified from 0.12.4 keeps a run in flight from being notified again")

-- ---------- a click opens the run ----------
local cx8 = make_cx({})
assert(status.on_click({ id = id1, pane = 7 }, cx8) == "pane", "Tern already showed the live pane")
assert(#sent_of("open_run") == 0 and #cx8.actions_run == 0, "nothing else to do")
assert(status.on_click({ id = id1 }, cx8) == "open_run", "a closed pane resumes the run")
local opened = sent_of("open_run", r1)
assert(#opened == 1 and opened[1].window == nil, "open_run for the run; the host takes the window from the message")
assert(status.on_click({ id = "r_gone_1:failed" }, cx8) == "manager", "a run that's gone opens the manager")
assert(#cx8.actions_run == 1 and cx8.actions_run[1] == OPEN_MANAGER, "the manager command ran")
print("PASS a click shows the run's pane, resumes the run, or opens the manager")

-- ---------- looking at a run's pane in Tern marks it seen ----------
local function alert_off(cx, pane)
	return status.alert_changed({ pane = pane, alert = false }, cx)
end
-- The window's card, from its cached snapshot, has run `id`'s unseen-failure row.
local function failed_row(id)
	local s, h = wsnap.get()
	for _, row in status.compute(s, h, os.time()).card or {} do
		if row.id == id and row.tone == "error" then
			return true
		end
	end
	return false
end
local blocks = {}
local cx9 = make_cx({ blocks = blocks })
status.reset()
wsnap.reset()
wsnap.poll()
status.update(cx9, os.time())
local r9, b9 = fail("daily")
blocks[b9] = 12
blocks[b2] = 13
fake.advance(PUBLISHED_MS)
wsnap.poll()
status.update(cx9, os.time())
local id9 = r9 .. ":failed"
assert(#cx9.notified == 1 and cx9.notified[1].id == id9 and cx9.notified[1].pane == 12, "posted on its pane")
assert(failed_row(r9), "the card shows the unseen failure")
assert(status.alert_changed({ pane = 12, alert = true }, cx9) == nil, "a pane gaining its mark changes nothing")
assert(alert_off(cx9, 12) == "seen", "its pane lost its mark")
assert(#sent_of("ack_failed", r9) == 1 and #fake.sent_of("ack_failed", 7) == 0, "marked seen once, on this machine")
assert(#cx9.removed == 1 and cx9.removed[1] == id9, "its notification taken back")
assert(sent_of("notice_ack", id9)[2].outcome == "removed", "and answered as removed")
assert(alert_off(cx9, 12) == nil and #sent_of("ack_failed", r9) == 1, "a second loss before the host answered sends nothing")
fake.advance(PUBLISHED_MS)
wsnap.poll()
assert(not failed_row(r9), "the card's row cleared")
assert(pending(id9) == nil, "the host dropped the notice")
local cleared0 = #cx9.cleared
status.update(cx9, os.time())
assert(#cx9.removed == 1, "not taken back again")
assert(#cx9.cleared == cleared0 + 1 and cx9.cleared[#cx9.cleared] == 12, "this window clears the pane's mark it already lost")
local sent9 = #fake.sent
assert(alert_off(cx9, 12) == nil and #fake.sent == sent9, "that echo sends nothing")
print("PASS a failed run's pane losing its mark in Tern marks the run seen and takes its notification back, once")

-- Seen in the plugin: this window clears the pane's mark, and the echo sends nothing.
assert(failed_row(r2), "weekly is unseen")
runner.ack_failed(r2)
fake.advance(PUBLISHED_MS)
wsnap.poll()
status.update(cx9, os.time())
assert(cx9.cleared[#cx9.cleared] == 13, "weekly's pane mark cleared")
sent9 = #fake.sent
assert(alert_off(cx9, 13) == nil and #fake.sent == sent9 and #cx9.removed == 1, "the echo of our own clear sends nothing")
print("PASS the mark this window clears itself after Seen comes back as an event that does nothing")

-- A pane that shows no run of ours, or a run already seen.
assert(failed_row(r4), "monthly is unseen")
assert(alert_off(cx9, 99) == nil and #fake.sent == sent9 and #cx9.removed == 1, "an unrelated pane does nothing")
print("PASS an unrelated pane losing its mark does nothing")

-- A run that needs you: only its notification goes; it still needs you.
local rn = start("triage")
blocks[tostring(rn.block)] = 14
fake.set_status(rn.block, "working")
fake.advance(2000)
fake.set_status(rn.block, "waiting_input")
assert(fake.run_until(function()
	return rn.state == "needs_input"
end, 20000, 1000), "needs you: " .. rn.state)
fake.advance(PUBLISHED_MS)
wsnap.poll()
status.update(cx9, os.time())
local idn = rn.run_id .. ":needs_input"
assert(cx9.notified[#cx9.notified].id == idn and cx9.notified[#cx9.notified].pane == 14, "posted on its pane")
sent9 = #fake.sent
assert(alert_off(cx9, 14) == "withdrawn", "its pane lost its mark")
assert(cx9.removed[#cx9.removed] == idn and sent_of("notice_ack", idn)[2].outcome == "removed", "notification taken back")
assert(#sent_of("ack_failed", rn.run_id) == 0 and #fake.sent == sent9 + 1, "nothing else sent")
fake.advance(PUBLISHED_MS)
wsnap.poll()
assert(rn.state == "needs_input", "the run still needs you")
local still = false
for _, r in status.compute(snap(), nil, os.time()).needs do
	still = still or r.run_id == rn.run_id
end
assert(still and notice_in(snap(), idn) == nil, "listed as needing you, its notice gone")
local posted_n = #cx9.notified
status.update(cx9, os.time())
assert(#cx9.notified == posted_n, "not posted again")
print("PASS a needs-you run's pane losing its mark takes back its notification only; the run still needs you")

-- Another host's run: its block is that host's pane id, which this window can't map, so its pane does nothing.
local remote_pane = 4573968371548162 -- how a 1.0.8 window spells the loopback host's pane 2
local rnow = os.time()
local devbox = {
	id = 7,
	name = "devbox",
	state = "connected",
	replies = {
		hello = function(_d)
			return { ok = true, protocol = 1, version = "0.15.0", os = "linux" }
		end,
		sync = function(_d)
			return {
				ok = true,
				rev = 2,
				hot = { rev = 2, hb = os.time() },
				snap = {
					format = 1,
					jobs = {},
					inflight = {},
					recent = { { run_id = "r_dev_1", job_id = "j_dev", job_name = "backup", state = "failed", ended = rnow - 60, block = "2" } },
					notices = {
						{ id = "r_dev_1:failed", run_id = "r_dev_1", key = "failed", kind = "failure", state = "shown", title = "backup failed", body = "", level = "error", block = "2", at = rnow },
					},
				},
			}
		end,
	},
}
fake.remote_hosts = { devbox }
local cxr = make_cx({ blocks = { ["2"] = 2 } })
local list = cxr.hosts.list
cxr.hosts.list = function(self)
	local hs = list(self)
	for _, h in hs do
		h.panes = if h.kind == "remote" then { remote_pane } else { 2 }
	end
	return hs
end
local synced = false
wsnap.sync_all(cxr, function()
	synced = true
end)
assert(fake.run_until(function()
	return synced
end, 10000, 100) and wsnap.get(7) ~= nil, "devbox's snapshot cached")
local sentr = #fake.sent
assert(alert_off(cxr, remote_pane) == nil, "devbox's pane does nothing")
assert(#fake.sent == sentr and #cxr.removed == 0, "nothing sent, nothing taken back")
fake.remote_hosts = {}
print("PASS another host's run pane losing its mark does nothing")

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
