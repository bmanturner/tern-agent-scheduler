--!strict
-- lib/run_setup.luau : Settings › Setup (UX §6.2): the rows that say whether jobs can run (Tern version, omp and
-- the flags jobs need, roles, scheduler heartbeat, data folder, keep-alive, Start at login, notifications, version)
-- and the asynchronous re-check behind "Check again". `rows_sig` lets the slow tick notice when the rows change.
local const = require("./const")
local jobs = require("./jobs")
local store = require("./store")
local bins = require("./bins")
local roles = require("./roles")
local daemon_events = require("./daemon_events")
local platform = require("./platform")
local run_state = require("./run_state")

local S = run_state.S
local T = run_state.T
local wall = run_state.wall
local home = run_state.home

export type SetupRow = { id: string, label: string, ok: boolean?, text: string }

-- The setup rows as "id=ok" pairs, to notice when they change.
local function rows_sig(rows: { any }): string
	local parts: { string } = {}
	for _, r in rows do
		table.insert(parts, tostring(r.id) .. "=" .. tostring(r.ok))
	end
	return table.concat(parts, " ")
end

-- This copy's version, and the one that last used the data folder (the rows without `ok` only inform).
local meta = require("./meta")

local function version_at_least(v: string, min: string): boolean
	local n, m = meta.version_key(v), meta.version_key(min)
	return n ~= nil and m ~= nil and n >= m
end

-- Start at login (Tern Settings › Sessions) decides whether jobs run after a restart before Tern is opened. Read in
-- the background the first time the rows are drawn and cached; Check again reads it afresh. Advisory: setup_ok
-- never looks at it.
local function check_login(done: (() -> ())?)
	S.login_busy = true
	platform.login_state(function(on: boolean?)
		S.login_busy = false
		S.login = if on == true then "on" elseif on == false then "off" else "unknown"
		if done ~= nil then
			done()
		end
	end)
end

local function setup_rows(): { SetupRow }
	local f = bins.found()
	local rows: { SetupRow } = {}
	local tern_ok = f.tern ~= nil and version_at_least(f.tern_version or "", const.TESTED_TERN)
	table.insert(rows, {
		id = "tern",
		label = "Tern version",
		ok = tern_ok,
		text = tern_ok and (f.tern_version or "")
			or "Agent Scheduler is built and tested on Tern " .. const.TESTED_TERN .. ". Update Tern.",
	})
	-- jobs whose own settings need a newer omp than the one found (bins.lacks): they are blocked at every run
	local omp_text: string? = nil
	if f.omp ~= nil then
		local need: string?, what: string? = nil, nil
		local names: { string } = {}
		local found_bins: any = { omp_version = f.omp_version }
		for _, j in jobs.list() do
			local v, w = bins.lacks(found_bins, j)
			if v ~= nil then
				table.insert(names, tostring(j.name))
				if need == nil or v == bins.UNTRUSTED_OMP then -- the newest flag
					need, what = v, w
				end
			end
		end
		if need ~= nil then
			local have = (f.omp_version or ""):match("(%d+%.%d+%.%d+)") or "of an unknown version"
			omp_text = if #names == 1
				then string.format("omp %s can't run “%s”: it needs omp %s or later %s. Update omp.", have, names[1], need, tostring(what))
				else string.format(
					"omp %s can't run %d jobs: their spend cap or ignoring their folder's omp settings needs omp %s or later. Update omp.",
					have,
					#names,
					need
				)
		end
	end
	table.insert(rows, {
		id = "omp",
		label = "omp",
		ok = f.omp ~= nil and omp_text == nil,
		text = omp_text or (f.omp ~= nil and string.format("%s (%s)", f.omp_version or "", f.omp)) or "omp wasn't found. Scheduled runs can't start. Install omp, then check setup again.",
	})
	local roles_ok: boolean? = S.roles_probe
	table.insert(rows, {
		id = "roles",
		label = "Roles readable",
		ok = roles_ok,
		text = roles_ok == false and "Couldn't read your omp roles. Jobs still run, but role names aren't checked first. Run `omp config get modelRoles` in the job's folder."
			or "omp roles are readable.",
	})
	-- Fails only when the tick missed its turn while this machine was awake. Before the first tick after a load it is
	-- starting, not stalled. After a sleep the wall clock has jumped; tern.now() is monotonic and may not have, and the
	-- first tick after the wake (within PUMP_MS) refreshes the heartbeat either way.
	local mono = T().now()
	local hb_ok: boolean
	if S.last_hb == 0 then
		hb_ok = mono - S.loaded_mono < 30000
	else
		hb_ok = wall() - S.last_hb <= 120 or mono - S.last_hb_mono <= 120000
	end
	table.insert(rows, {
		id = "heartbeat",
		label = "Scheduler heartbeat",
		ok = hb_ok,
		text = if not hb_ok
			then "The scheduler hasn't ticked in over 2 minutes. If it doesn't resume on its own, run Agent Scheduler: Reload from the palette."
			elseif S.last_hb == 0 then "The scheduler is starting."
			else "The scheduler is running.",
	})
	local health = store.health()
	-- data saved by a newer Agent Scheduler is left as it is on purpose; the folder itself may be fine
	local data_ok = (health == "ok" or health == "newer") and S.data_probe ~= false
	table.insert(rows, {
		id = "data",
		label = "Data folder writable",
		ok = data_ok,
		text = data_ok and "Plugin data is writable." or "Can't write to Tern's plugin data folder.",
	})
	if health == "newer" then
		table.insert(rows, {
			id = "data_newer",
			label = "Data",
			ok = false,
			text = "Saved by a newer Agent Scheduler. Reinstall that version to run your jobs; nothing was changed.",
		})
	end
	-- Tern's daemon stays up while any client is attached; the plugin's own `tern events` child is one, for as long
	-- as the plugin is loaded.
	local following = daemon_events.up()
	table.insert(rows, {
		id = "keepalive",
		label = "Keep-alive",
		ok = if following then true else nil,
		text = if following
			then "Agent Scheduler keeps Tern's session service running while it's installed, so jobs run after you close every window."
			else "Agent Scheduler isn't following Tern's session service right now. It tries again on its own.",
	})
	if S.login == nil and not S.login_busy then
		check_login(nil)
	end
	local login = S.login
	table.insert(rows, {
		id = "login",
		label = "Runs after a restart",
		ok = if login == "on" then true elseif login == "off" then false else nil,
		text = if login == "on"
			then "Start at login is on in Tern, so jobs run after a restart without opening Tern."
			elseif login == "off" then "Jobs don't run after a restart until you open Tern. Turn on Settings › Sessions › Start at login in Tern to change that."
			elseif login == "unknown" then "Couldn't tell whether Tern starts at login. If Settings › Sessions › Start at login is off in Tern, jobs don't run after a restart until you open Tern."
			else "Checking whether Tern starts at login…",
	})
	local notify_ok, notify_text = platform.notify_status()
	table.insert(rows, {
		id = "notifications",
		label = "System notifications",
		ok = notify_ok,
		text = notify_text,
	})
	table.insert(rows, { id = "version", label = "Version", text = meta.describe() })
	local newer = meta.newer_data()
	if newer ~= nil then
		-- still format 1 data, so jobs keep running
		table.insert(rows, { id = "data_version", label = "Data version", text = "Data was last used by Agent Scheduler " .. newer .. "." })
	end
	return rows
end

local function health(): { health: string, hb: number, setup: { SetupRow } }
	local rows = setup_rows()
	S.health_seen = rows_sig(rows)
	return { health = store.health(), hb = S.last_hb, setup = rows }
end

-- Re-runs the asynchronous checks (binaries, roles, Start at login, data probe), then cb(rows).
local function check_setup(cb: ({ SetupRow }) -> ())
	local settings = jobs.settings()
	local probe = "probe.txt"
	local probe_left = 2 -- the probe's write, and bins and roles
	local function finish()
		probe_left -= 1
		if probe_left == 0 then
			check_login(function()
				cb(setup_rows())
			end)
		end
	end
	-- read back once on disk (the store answers from memory until then)
	store.write_text(probe, tostring(wall()), function(wrote)
		S.data_probe = wrote and store.read_text(probe, 64) ~= nil
		store.remove(probe)
		finish()
	end)
	bins.resolve(settings, function(b)
		if b == nil then
			return finish()
		end
		-- roles: any job folder, else home
		local cwd = home()
		local first = jobs.list()[1]
		if first ~= nil then
			cwd = tostring(first.cwd)
		end
		roles.list(b.omp, cwd, function(list)
			S.roles_probe = list ~= nil
			finish()
		end)
	end, true)
end

return {
	rows_sig = rows_sig,
	setup_rows = setup_rows,
	health = health,
	check_setup = check_setup,
}
