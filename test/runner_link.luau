-- Window → host messages (lib/link.luau) and the per-host snapshot cache (lib/wsnap.luau): every transport error
-- becomes a reply with a code and a sentence; an old local host is retried while it reloads, a remote one isn't;
-- every attached host is synced, an outdated one says so once; a snapshot is only replaced when its rev moved; a
-- remote host's runs reach the user named after their host, with notification ids that never collide.
tern.chrome = tern.chrome or { refresh = function() end }
local link, wsnap, status = __mods.link, __mods.wsnap, __mods.status

fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))

-- A host half that answers the contract's ops from a script: `snap` and `hot` are what it publishes.
local function scripted(name, id)
	local h = {
		id = id,
		name = name,
		state = "connected",
		rev = 1,
		snap = { format = 1, jobs = {}, inflight = {}, recent = {}, notices = {} },
		hot = { rev = 1, hb = os.time() },
		snap_sends = 0,
		always_snap = false,
		got = {},
	}
	h.replies = {
		hello = function(_d)
			return { ok = true, protocol = 1, version = "0.14.0", os = "linux" }
		end,
		sync = function(d)
			local r = { ok = true, rev = h.rev, hot = h.hot }
			if d.rev ~= h.rev or h.always_snap then
				r.snap = h.snap
				h.snap_sends += 1
			end
			return r
		end,
		notice_ack = function(d)
			table.insert(h.got, d)
			return { ok = true, rev = h.rev }
		end,
		open_run = function(d)
			table.insert(h.got, d)
			return { ok = true, rev = h.rev }
		end,
	}
	return h
end
local function publish(h, snap)
	h.rev += 1
	snap.format = 1
	h.snap = snap
	h.hot = { rev = h.rev, hb = os.time() }
end

-- This machine's host half, scripted the same way (the real hook is covered by runner_ops).
local saved_message = fake.message
local here = scripted("this-mac", 0)
local function local_hook(data, _opts)
	local f = here.replies[data.op]
	if f == nil then
		return { ok = false, code = "unknown_op", error = "Unknown request." }
	end
	return f(data)
end
fake.message = local_hook

local function make_cx(win)
	local cx
	cx = fake.window_cx({
		toasts = {},
		notified = {},
		actions_run = {},
		window_key = function(_self)
			return win or ""
		end,
		settings = {
			get = function(_self, _key)
				return false
			end,
		},
		actions = {
			describe = function(_self, id)
				return { id = id, label = "", group = "Agent Scheduler", keys = {}, available = true }
			end,
		},
		session = {
			resolve = function(_self, _spec)
				return nil
			end,
			clear_alert = function(_self, _pane)
				return true
			end,
		},
		notify = function(_self, o)
			table.insert(cx.notified, o)
			return true
		end,
		remove_notification = function(_self, _id) end,
		toast = function(_self, level, text, sub)
			table.insert(cx.toasts, { level = level, text = text, sub = sub })
		end,
		action = function(_self, name)
			table.insert(cx.actions_run, name)
		end,
	})
	return cx
end
local cx = make_cx()

-- Sends and waits for the callback.
local function call(host, op, payload, opts)
	local got
	link.send(cx, host, op, payload, function(reply)
		got = reply
	end, opts)
	fake.run_until(function()
		return got ~= nil
	end, 60000, 100)
	return got
end

-- ---------- every transport error becomes a code and a sentence ----------
fake.remote_hosts = {
	{ id = 3, name = "oldbox", err = "old_host" },
	{ id = 4, name = "bare", err = "no_plugin" },
	{ id = 5, name = "ancient", err = "old_tern" },
	{ id = 6, name = "slow", err = "timeout" },
	{ id = 8, name = "away", state = "reconnecting" },
	{ id = 9, name = "odd", replies = { hello = function() return "not a table" end } },
}
local cases = {
	{ 3, "old_host" },
	{ 4, "no_plugin" },
	{ 5, "old_tern" },
	{ 6, "timeout" },
	{ 8, "unreachable" },
	{ 77, "unreachable" }, -- not listed: Tern raises "unknown host" on the spot
	{ 9, "error" },
}
for _, c in cases do
	local r = call(c[1], "hello", nil, { timeout_ms = 2000 })
	assert(r.ok == false and r.code == c[2], "host " .. c[1] .. ": " .. tostring(r.code))
	assert(type(r.error) == "string" and r.error ~= "", "a sentence for " .. c[2])
	print(c[2] .. ": " .. r.error)
end
fake.message = function(_data, _opts)
	error("something odd")
end
local odd = call("local", "hello")
assert(odd.code == "error", "a raise in the fake is an error: " .. tostring(odd.code))
print("error, here: " .. odd.error)
fake.message = local_hook
local s0 = #fake.sent
local ok = call(nil, "hello")
assert(ok.ok == true and ok.version == "0.14.0", "nil means this machine")
assert(fake.sent[s0 + 1].host == "local" and fake.sent[s0 + 1].data.v == 1 and fake.sent[s0 + 1].data.op == "hello", "sent to \"local\" as {v = 1, op}")
print("PASS every transport error maps to its code and a sentence naming the host")

-- ---------- an old host: retried here while it reloads, not on another host ----------
fake.message = nil
s0 = #fake.sent
local t0 = fake.mono
local r = call("local", "hello")
assert(r.code == "old_host" and #fake.sent - s0 == 4, "tried 4 times here, got " .. (#fake.sent - s0))
print(string.format("old_host here: %d tries over %d ms · %s", #fake.sent - s0, fake.mono - t0, r.error))
s0 = #fake.sent
fake.at(1500, function()
	fake.message = local_hook -- the reload finishes
end)
r = call("local", "hello")
assert(r.ok == true and #fake.sent - s0 == 3, "answered on the third try, got " .. (#fake.sent - s0))
s0 = #fake.sent
r = call(3, "hello")
assert(r.code == "old_host" and #fake.sent - s0 == 1, "another host is asked once")
print("PASS an old host here is retried after 1, 2 and 4 s; another host is not")

-- ---------- link.later runs from a fresh timer ----------
local later_ran = false
link.later(function(_tcx)
	later_ran = true
end)
assert(not later_ran, "not in the same call")
fake.advance(0)
assert(later_ran, "on the next timer")
print("PASS link.later runs on the next timer")

-- ---------- sync_all: every host, one outdated ----------
local devbox = scripted("devbox", 7)
local oldbox = { id = 3, name = "oldbox", err = "old_host" }
fake.remote_hosts = { devbox, oldbox }
wsnap.reset()
status.reset()
local done = false
wsnap.sync_all(cx, function(_changed, _rcx)
	done = true
end)
assert(fake.run_until(function()
	return done
end, 10000, 100), "sync_all answered")
local rows = {}
for _, h in wsnap.hosts() do
	table.insert(rows, string.format("%s %s %s %s", tostring(h.id), h.name, h.kind, h.state) .. (if h.version then " " .. h.version else ""))
end
print("hosts: " .. table.concat(rows, " | "))
local hs = wsnap.hosts()
assert(#hs == 3 and hs[1].kind == "local" and hs[1].state == "ok", "this machine first")
assert(hs[2].name == "devbox" and hs[2].state == "ok" and hs[2].version == "0.14.0", "devbox ok")
assert(hs[3].name == "oldbox" and hs[3].state == "outdated", "oldbox outdated")
assert(wsnap.get(7) ~= nil and wsnap.get(3) == nil and wsnap.get() ~= nil, "snapshots for the hosts that answered")
print("PASS sync_all reads every attached host and marks an old one outdated")

-- ---------- a failed hello waits: 5 s, then 10 s, never every pass ----------
local function pass()
	local fin = false
	wsnap.sync_all(cx, function()
		fin = true
	end)
	fake.run_until(function()
		return fin
	end, 10000, 100)
end
local h0 = #fake.sent_of("hello", 3)
pass()
pass()
pass()
assert(#fake.sent_of("hello", 3) == h0, "no hello again within 5 s")
fake.advance(5000)
pass()
assert(#fake.sent_of("hello", 3) == h0 + 1, "asked again after 5 s")
pass()
fake.advance(5000)
pass()
assert(#fake.sent_of("hello", 3) == h0 + 1, "then waits 10 s")
assert(wsnap.host(3).state == "outdated", "still outdated")
print("PASS a host whose hello failed is asked again after 5 s, then 10 s, not on every pass")

-- ---------- a snapshot is replaced only when its rev moved ----------
local function sync(host)
	local fin = false
	wsnap.sync(cx, host, function()
		fin = true
	end)
	fake.run_until(function()
		return fin
	end, 10000, 100)
end
local first = wsnap.get(7)
local sends = devbox.snap_sends
sync(7)
assert(devbox.snap_sends == sends and wsnap.get(7) == first, "same rev: no snapshot sent")
devbox.always_snap = true
sync(7)
assert(devbox.snap_sends == sends + 1 and wsnap.get(7) == first, "same rev sent anyway: kept")
devbox.always_snap = false
publish(devbox, { jobs = { { id = "j_n", name = "nightly", enabled = true, next_run = os.time() + 600 } }, inflight = {}, recent = {}, notices = {} })
sync(7)
assert(wsnap.get(7) ~= first and #wsnap.get(7).jobs == 1, "new rev: replaced")
print("PASS a host's snapshot is replaced only when its rev moved")

-- ---------- a remote host's runs reach the user, named after it ----------
cx = make_cx()
status.update(cx, os.time()) -- baseline
local outdated = 0
for _, t in cx.toasts do
	if t.text == "Agent Scheduler on oldbox is out of date." then
		print("outdated: " .. t.text .. " " .. t.sub)
	end
end
local now = os.time()
publish(devbox, {
	jobs = { { id = "j_n", name = "nightly", enabled = true } },
	inflight = { { run_id = "r_dv_1", job_id = "j_n", job_name = "nightly", state = "needs_input", since = now - 30 } },
	recent = { { run_id = "r_dv_0", job_id = "j_n", job_name = "nightly", state = "failed", reason = "exit 1", ended = now } },
	notices = {},
})
done = false
wsnap.sync_all(cx, function()
	done = true
end)
fake.run_until(function()
	return done
end, 10000, 100)
status.update(cx, os.time())
status.update(cx, os.time())
local texts, needs_sub = {}, nil
for _, t in cx.toasts do
	texts[t.text] = (texts[t.text] or 0) + 1
	if t.text == "nightly on devbox needs you" then
		needs_sub = t.sub
	end
	if t.text == "Agent Scheduler on oldbox is out of date." then
		outdated += 1
	end
end
assert(texts["nightly on devbox needs you"] == 1, "needs-you toast names its host")
assert(texts["nightly on devbox failed"] == 1, "failed toast names its host")
print("toast: nightly on devbox needs you · " .. tostring(needs_sub))
local seg = status.view().seg
assert(seg ~= nil and seg.text:find("nightly on devbox", 1, true), "the segment names it: " .. tostring(seg and seg.text))
print("segment: " .. seg.text)
local needs = status.needs()
assert(#needs == 1 and needs[1].host == 7 and needs[1].host_name == "devbox", "needs carry their host")
assert(outdated == 1, "the outdated note shows once, got " .. outdated)
print("PASS a remote run's needs-you and failure toasts name its host; an outdated host is told once")

-- ---------- notification ids are unique per host ----------
local devbox2 = scripted("devbox2", 11)
fake.remote_hosts = { devbox, devbox2 }
local function failed_notice(h, snap_now)
	publish(h, {
		jobs = {},
		inflight = {},
		recent = { { run_id = "r_same_1", job_id = "j_x", job_name = "backup", state = "failed", reason = "exit 1", ended = snap_now - 100000 } },
		notices = {
			{ id = "r_same_1:failed", run_id = "r_same_1", key = "failed", kind = "failed", state = "new", title = "backup failed", body = "exit 1", level = "error", at = snap_now },
		},
	})
end
now = os.time()
failed_notice(devbox, now)
failed_notice(devbox2, now)
here.rev += 1
here.snap = {
	format = 1,
	jobs = {},
	inflight = {},
	recent = {},
	notices = { { id = "r_same_1:failed", run_id = "r_same_1", key = "failed", kind = "failed", state = "new", title = "backup failed", body = "", level = "error", at = now } },
}
here.hot = { rev = here.rev, hb = now }
cx = make_cx()
done = false
wsnap.sync_all(cx, function()
	done = true
end)
fake.run_until(function()
	return done
end, 10000, 100)
status.update(cx, os.time())
local ids, titles = {}, {}
for _, n in cx.notified do
	ids[n.id] = (ids[n.id] or 0) + 1
	titles[n.id] = n.title
end
for _, id in { "r_same_1:failed", "@devbox/r_same_1:failed", "@devbox2/r_same_1:failed" } do
	assert(ids[id] == 1, "posted once: " .. id)
	print("notified: " .. id .. " · " .. titles[id])
end
fake.advance(100)
assert(#devbox.got == 1 and devbox.got[1].id == "r_same_1:failed" and devbox.got[1].outcome == "posted", "devbox acked with its own id")
assert(#devbox2.got == 1 and devbox2.got[1].id == "r_same_1:failed", "devbox2 acked with its own id")
assert(status.on_click({ id = "@devbox2/r_same_1:failed" }, cx) == "open_run", "a click opens the run")
fake.advance(100)
assert(#devbox2.got == 2 and devbox2.got[2].run_id == "r_same_1" and #devbox.got == 1, "on the host it came from")
print("PASS notification ids are unique per host, and each is answered and opened on its own host")

-- ---------- a remote host's clock ahead or behind: its runs' ages are measured on its own clock ----------
-- Per skew: run a failed 3 s ago with a notice, run b failed 5 s ago without one, run c failed 12 min ago and its
-- notice is a minute old, all by skewbox's clock. a is posted once and b toasts once; c neither (too old).
here.rev += 1
here.snap = { format = 1, jobs = {}, inflight = {}, recent = {}, notices = {} }
here.hot = { rev = here.rev, hb = os.time() }
for _, skew in { -900, 900 } do
	local skewbox = scripted("skewbox", 13)
	fake.remote_hosts = { skewbox }
	wsnap.reset()
	status.reset()
	cx = make_cx()
	local function at_host(snap)
		local host_now = os.time() + skew
		skewbox.rev += 1
		snap.format = 1
		snap.hb = host_now
		skewbox.snap = snap
		skewbox.hot = { rev = skewbox.rev, hb = host_now }
		return host_now
	end
	local function refresh()
		local fin = false
		wsnap.sync_all(cx, function()
			fin = true
		end)
		fake.run_until(function()
			return fin
		end, 10000, 100)
		status.update(cx, os.time())
	end
	at_host({ jobs = {}, inflight = {}, recent = {}, notices = {} })
	refresh() -- baseline
	fake.advance(30000)
	local host_now = at_host({ jobs = {}, inflight = {}, recent = {}, notices = {} })
	local function failed(run, ago)
		return { run_id = run, job_id = "j_" .. run, job_name = run, state = "failed", reason = "exit 1", ended = host_now - ago }
	end
	local function notice(run, ago)
		return { id = run .. ":failed", run_id = run, key = "failed", kind = "failed", state = "new", title = run .. " failed", body = "exit 1", level = "error", at = host_now - ago }
	end
	skewbox.snap.recent = { failed("r_a", 3), failed("r_b", 5), failed("r_c", 720) }
	skewbox.snap.notices = { notice("r_a", 3), notice("r_c", 60) }
	refresh()
	fake.advance(5000)
	refresh()
	local toasts, posted = {}, {}
	for _, t in cx.toasts do
		toasts[t.text] = (toasts[t.text] or 0) + 1
	end
	for _, n in cx.notified do
		posted[n.id] = (posted[n.id] or 0) + 1
	end
	local label = if skew < 0 then "15 min behind" else "15 min ahead"
	assert(posted["@skewbox/r_a:failed"] == 1 and toasts["r_a on skewbox failed"] == nil, label .. ": a posted once, not toasted too")
	assert(toasts["r_b on skewbox failed"] == 1, label .. ": b toasts once")
	assert(posted["@skewbox/r_c:failed"] == nil and toasts["r_c on skewbox failed"] == nil, label .. ": old c stays quiet")
	print(string.format("clock %s: posted @skewbox/r_a:failed · toast r_b on skewbox failed · r_c quiet", label))
end
print("PASS a remote host's runs and notices are aged on its own clock, ahead or behind")

fake.message = saved_message
fake.remote_hosts = {}
wsnap.reset()
status.reset()
assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
