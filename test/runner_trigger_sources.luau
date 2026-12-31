-- Event jobs' sources (lib/daemon_events.luau): the host's command_started/command_finished, paired per pane, and the
-- `tern events` stream's agent states reach triggers.event as its contract says, with the pane's folder and title
-- (the stream's cwd_changed/title_changed, the host's cwd event, else tern.pane.list). A new child's replay of where
-- panes stood is not news; the runner still hears every status line. triggers is stubbed: these are the calls it gets.
local got = {}
__mods.triggers = {
	event = function(ev)
		got[#got + 1] = ev
	end,
}
local de = __mods.daemon_events

local function take()
	local out = got
	got = {}
	return out
end
local function states(evs)
	local out = {}
	for _, e in ipairs(evs) do
		out[#out + 1] = tostring(e.state)
	end
	return table.concat(out, ",")
end

fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))
fake.windows = {}

-- ---------- commands (host events) ----------

de.command_started({ pane = 7, line = "npm test", cwd = "/home/u/app" })
fake.advance(1000)
de.command_finished({ pane = 7, line = "npm test", status = 1, took_ms = 4200 })
local evs = take()
assert(#evs == 1, "one command event: " .. #evs)
local e = evs[1]
assert(e.kind == "command" and e.pane == 7 and e.line == "npm test", "kind, pane, line: " .. tostring(e.kind) .. " " .. tostring(e.pane))
assert(e.status == 1 and e.took_ms == 4200, "status and duration")
assert(e.cwd == "/home/u/app", "the folder its start reported: " .. tostring(e.cwd))
assert(e.at == os.time(), "at is wall seconds")
print("PASS a finished command reaches triggers with its start's folder")

de.command_finished({ pane = 8, line = "make", status = 0, took_ms = 10 })
de.command_finished({ pane = 7, line = "npm test", status = 0, took_ms = 10 })
assert(#take() == 0, "a finish without a start (or after its pair) is dropped")
de.command_started({ pane = 7, line = "ls", cwd = "/home/u/app" })
de.command_started({ pane = 7, line = "pytest -x", cwd = "/home/u/app/sub" })
de.command_started({ pane = 9, line = "sleep 100" })
de.command_finished({ pane = 7, line = "pytest -x", status = 0, took_ms = 120000 })
evs = take()
assert(#evs == 1 and evs[1].line == "pytest -x" and evs[1].cwd == "/home/u/app/sub", "the pane's last start pairs")
de.command_finished({ pane = 9, line = "sleep 100", status = 130, took_ms = 5000 })
evs = take()
assert(#evs == 1 and evs[1].pane == 9 and evs[1].status == 130 and evs[1].cwd == nil, "a start with no folder gives none")
de.command_started({ pane = 4294967299, line = "git push", cwd = "/home/u/app" })
de.command_finished({ pane = 4294967299, line = "git push", status = 0, took_ms = 900 })
evs = take()
assert(#evs == 1 and evs[1].pane == 4294967299, "a daemon-sized pane id stays exact: " .. tostring(evs[1] and evs[1].pane))
print("PASS finishes pair with their own pane's last start; unpaired finishes are dropped")

for p = 1001, 1257 do
	de.command_started({ pane = p, line = "watch " .. p, cwd = "/home/u/app" })
end
de.command_finished({ pane = 1001, line = "watch 1001", status = 0, took_ms = 1 })
assert(#take() == 0, "the oldest unfinished start was let go")
de.command_finished({ pane = 1257, line = "watch 1257", status = 0, took_ms = 1 })
assert(#take() == 1, "the newest still pairs")
print("PASS unfinished starts are bounded, oldest first")

__mods.triggers.event = function(_ev)
	error("boom")
end
de.command_started({ pane = 7, line = "make", cwd = "/home/u/app" })
de.command_finished({ pane = 7, line = "make", status = 2, took_ms = 10 })
local logged = false
for _, w in ipairs(fake.warns) do
	logged = logged or w:find("daemon_events: trigger", 1, true) ~= nil
end
assert(logged, "a triggers error is logged, not raised")
__mods.triggers.event = function(ev)
	got[#got + 1] = ev
end
print("PASS a failing triggers.event doesn't reach the host's handler")

-- ---------- agent states (the stream) ----------

local handled = {}
de.start(function()
	return fake.tern_bin
end, function(ev)
	handled[#handled + 1] = ev
end, function() end)
de.tick()
assert(de.up(), "stream up")
local filter = fake.calls_of("events")[1][4]
assert(filter:find("cwd_changed", 1, true) and filter:find("title_changed", 1, true), "filter: " .. filter)

-- a new child's first lines: where panes stand already
fake.events_emit({ event = "status_changed", pane = 5, state = "idle", outcome = "done" })
fake.events_emit({ event = "status_changed", pane = 6, state = "waiting_input" })
fake.advance(100)
assert(#take() == 0, "the replay is not news")
assert(#handled == 2 and handled[1].pane == "5" and handled[2].state == "waiting_input", "the runner hears every status line")
print("PASS the replay a new child starts with is not news; the runner still hears it")

fake.advance(3000)
fake.events_emit({ event = "cwd_changed", pane = 5, cwd = "/home/u/app", followed = false })
fake.events_emit({ event = "title_changed", pane = 5, title = "omp: fix tests" })
fake.events_emit({ event = "status_changed", pane = 5, state = "working" })
fake.advance(100)
evs = take()
assert(#evs == 1, "one agent event: " .. #evs)
e = evs[1]
assert(e.kind == "agent_state" and e.pane == 5 and e.state == "working", "kind, pane, state")
assert(e.cwd == "/home/u/app" and e.title == "omp: fix tests", "folder and title from the stream: " .. tostring(e.cwd))
assert(e.at == os.time(), "at is wall seconds")
for _, h in ipairs(handled) do
	assert(h.event ~= "cwd_changed" and h.event ~= "title_changed", "folder and title news stays here")
end

fake.events_emit({ event = "status_changed", pane = 5, state = "waiting_input" })
fake.events_emit({ event = "status_changed", pane = 5, state = "idle", outcome = "done" })
fake.events_emit({ event = "status_changed", pane = 5, state = "idle", outcome = "error" })
fake.events_emit({ event = "status_changed", pane = 5, state = "idle" })
fake.events_emit({ event = "status_changed", pane = 5, state = "idle" })
fake.events_emit({ event = "status_changed", pane = 5, state = "exited" })
fake.advance(100)
evs = take()
assert(states(evs) == "waiting,done,error,idle", "Tern's states in the triggers' words: " .. states(evs))
print("PASS status_changed maps to working, waiting, done, error and idle, with the pane's folder and title")

-- a pane first heard after the replay: its folder from the host's pane list, or the host's cwd event
local list = tern.pane.list
tern.pane.list = function()
	return { { pane = 11, cwd = "/home/u/other", title = "claude", program = "claude" } }
end
fake.events_emit({ event = "status_changed", pane = 11, state = "waiting_input" })
fake.advance(100)
tern.pane.list = list
evs = take()
assert(#evs == 1 and evs[1].state == "waiting" and evs[1].cwd == "/home/u/other" and evs[1].title == "claude", "from tern.pane.list")
de.pane_cwd({ pane = 12, path = "/home/u/x" })
fake.events_emit({ event = "status_changed", pane = 12, state = "idle", outcome = "done" })
fake.advance(100)
evs = take()
assert(#evs == 1 and evs[1].state == "done" and evs[1].cwd == "/home/u/x", "from the host's cwd event: " .. tostring(evs[1] and evs[1].cwd))
fake.events_child.opts.stdout('{"event":"status_changed","pane":4294967299,"state":"working"}')
evs = take()
assert(#evs == 1 and evs[1].pane == 4294967299, "a daemon-sized pane id stays exact")
print("PASS a pane's folder comes from the host's pane list or cwd event when the stream hasn't said")

-- the stream ends and comes back: unchanged states stay quiet, a change during the gap is told
fake.events_exit(1, "tern events: the session daemon stopped\n")
fake.advance(3000)
de.tick()
assert(de.up() and fake.events_spawned == 2, "respawned")
fake.events_emit({ event = "status_changed", pane = 5, state = "idle" })
fake.events_emit({ event = "status_changed", pane = 6, state = "idle", outcome = "done" })
fake.advance(100)
evs = take()
assert(#evs == 1 and evs[1].pane == 6 and evs[1].state == "done", "only the change: " .. states(evs))
print("PASS a respawn's replay tells only what changed while the stream was down")

-- a closed pane's unfinished command is forgotten
de.command_started({ pane = 13, line = "npm run dev", cwd = "/home/u/app" })
fake.events_emit({ event = "pane_closed", pane = 13 })
fake.advance(100)
de.command_finished({ pane = 13, line = "npm run dev", status = 130, took_ms = 9000 })
assert(#take() == 0, "nothing pairs with a closed pane's start")
print("PASS a closed pane's start is forgotten")

de.stop()
