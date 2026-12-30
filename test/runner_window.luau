-- Window events: `budget` pauses show in the scheduler status until every paused hook resumes; toasts and chords.
-- (Runs are watched by the host from the daemon's event stream; windows send no samples.)
tern.chrome = tern.chrome or { refresh = function() end }
local status = __mods.status

fake.files["/d/snapshot.json"] = tern.json.encode({ format = 1, jobs = {}, inflight = {} })
__mods.wsnap.reset()

local PAUSED = "Agent Scheduler paused · it ran too long"
status.budget("timer", "paused")
local seg = status.view().seg
assert(seg ~= nil and seg.text == PAUSED, "paused segment")
assert(seg.command == "plugin.tern-agent-scheduler.reload", "reload command: " .. tostring(seg.command))
status.budget("command run-job-now", "paused")
status.budget("timer", "resumed")
seg = status.view().seg
assert(seg ~= nil and seg.text == PAUSED, "still paused while another hook is")
status.budget("command run-job-now", "resumed")
seg = status.view().seg
assert(seg == nil or seg.text ~= PAUSED, "cleared once all resume")
print("PASS paused hooks show in the status line until all resume")

status.reset()
status.diff({ jobs = {} }, nil, os.time())
local made = {
	jobs = {
		{ id = "j_a", name = "n1", when = "Daily at 09:00", created_by = "script", created_source = "ci-bot" },
		{ id = "j_b", name = "n2", when = "Daily", created_by = "script" },
		{ id = "j_c", name = "n3", when = "Daily", created_by = "carly" },
	},
}
local texts = {}
for _, t in status.diff(made, nil, os.time()) do
	texts[t.text] = true
end
assert(texts["ci-bot scheduled n1"] and texts["A script scheduled n2"] and texts["Carly scheduled n3"], "creator toasts")
for _, t in status.diff(made, nil, os.time()) do
	assert(not t.text:find("scheduled", 1, true), "toasted once: " .. t.text)
end
print("PASS creator toasts name Carly, the source, or a script")

-- Toasts name the key in effect in this window, read back from Tern's keymap. Tern's PC keymap leaves
-- all of this plugin's keys out (describe reports no keys): then they name the palette command instead.
local NEEDS_ID = "plugin.tern-agent-scheduler.go-to-needs-you"
local OPEN_ID = "plugin.tern-agent-scheduler.open-manager"
local function keyed_cx(win, keymap, reads, shown)
	return {
		window_key = function(_self)
			return win
		end,
		actions = {
			describe = function(_self, id)
				table.insert(reads, id)
				return { id = id, label = "", group = "Agent Scheduler", keys = keymap[id] or {}, available = true }
			end,
		},
		toast = function(_self, level, text, sub)
			table.insert(shown, { level = level, text = text, sub = sub })
		end,
	}
end
local waiting = {
	jobs = {},
	inflight = {
		{ run_id = "r_k1", job_name = "nightly", state = "needs_input" },
		{ run_id = "r_k2", job_name = "weekly", state = "needs_input" },
	},
}
local function needs_subs(cx_)
	status.reset()
	local t = os.time()
	status.diff({ jobs = {}, inflight = {} }, nil, t, cx_)
	local subs = {}
	for _, toast in status.diff(waiting, nil, t, cx_) do
		if toast.text:find("needs you", 1, true) then
			table.insert(subs, toast.sub)
		end
	end
	return subs
end

local apple_reads = {}
local subs = needs_subs(keyed_cx("w-apple", { [NEEDS_ID] = { "ctrl+alt+shift+a" } }, apple_reads, {}))
assert(#subs == 2 and subs[1] == subs[2], "two needs-you toasts, same hint")
assert(#apple_reads == 1 and apple_reads[1] == NEEDS_ID, "one keymap read for both, got " .. #apple_reads)
print("needs you, key bound: " .. subs[1])
local pc_reads = {}
subs = needs_subs(keyed_cx("w-pc", {}, pc_reads, {}))
assert(#subs == 2 and not subs[1]:find("ctrl+", 1, true), "PC keymap names no key: " .. tostring(subs[1]))
print("needs you, no key: " .. subs[1])
subs = needs_subs({ toast = function() end })
assert(#subs == 2 and not subs[1]:find("ctrl+", 1, true), "no actions cx names no key: " .. tostring(subs[1]))
print("PASS needs-you toasts name the key in effect, or the palette command")

-- The ready toast, once per window.
local function ready_sub(cx_)
	status.reset()
	local shown = cx_.__shown
	status.update(cx_, os.time())
	status.update(cx_, os.time())
	local subs_ = {}
	for _, toast in shown do
		if toast.text == "Agent Scheduler is ready." then
			table.insert(subs_, toast.sub)
		end
	end
	assert(#subs_ == 1, "one ready toast, got " .. #subs_)
	return subs_[1]
end
fake.kv.hot = { rev = 991, welcome = true }
__mods.wsnap.poll()
local apple_shown, pc_shown = {}, {}
local apple_cx = keyed_cx("w-apple", { [OPEN_ID] = { "ctrl+alt+shift+m", "ctrl+alt+shift+s" } }, {}, apple_shown)
apple_cx.__shown = apple_shown
local pc_cx = keyed_cx("w-pc", {}, {}, pc_shown)
pc_cx.__shown = pc_shown
print("ready, key bound: " .. ready_sub(apple_cx))
print("ready, no key: " .. ready_sub(pc_cx))
fake.kv.hot = nil
__mods.wsnap.reset()
print("PASS the ready toast names the key in effect, or the palette command")

-- A window's chord read is cached for a minute, per window: a key bound later shows up after it.
status.reset()
local keymap, reads = {}, {}
local cx1 = keyed_cx("w-1", keymap, reads, {})
local t0 = os.time()
assert(status.chord(cx1, OPEN_ID, t0) == nil, "no key yet")
keymap[OPEN_ID] = { "ctrl+alt+shift+q" }
assert(status.chord(cx1, OPEN_ID, t0 + 30) == nil and #reads == 1, "cached within a minute")
assert(status.chord(keyed_cx("w-2", keymap, reads, {}), OPEN_ID, t0 + 30) == "ctrl+alt+shift+q" and #reads == 2, "another window reads its own")
assert(status.chord(cx1, OPEN_ID, t0 + 60) == "ctrl+alt+shift+q" and #reads == 3, "read again after a minute")
print("PASS chord reads are cached per window for a minute")

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
