--!strict
-- lib/keepawake.luau : Settings › Limits › Keep awake during runs. While at least one run is in progress, one
-- inhibitor process (lib/platform: `caffeinate` on macOS, `systemd-inhibit` on Linux) keeps the computer awake for
-- the longest run's remaining time limit plus a grace, renewed when that grows; it ends with the last run. Its pid
-- is kept in tmp/keepawake.pid, so the VM after an in-place Tern update (which skips `unload`) can end a leftover.
local const = require("./const")
local jobs = require("./jobs")
local platform = require("./platform")
local store = require("./store")

local keepawake = {}

local PID_FILE = "tmp/keepawake.pid"
-- After a run's own limit: the deadline's grace, then the run's exit and grading.
local GRACE_S = const.MAXRUN_GRACE_S + 120
-- Renew only when the end it needs moves later by more than this, so each launch doesn't replace the inhibitor.
local RENEW_SLACK_S = 60

type Held = { child: any, mode: string, ends: number }
local held: Held? = nil
-- The runner's table of runs in flight (by run id), from keepawake.load.
local runs_of: { [string]: any } = {}

local function T(): any
	return tern
end

local function log_warn(...: any)
	local args = table.pack(...)
	pcall(function()
		T().log.warn(table.unpack(args, 1, args.n))
	end)
end

local function proc(argv: { string }, cb: (any) -> ())
	local ok = pcall(function()
		T().process.run(argv, { timeout_ms = 3000 }, cb)
	end)
	if not ok then
		cb(nil)
	end
end

-- The setting: "off" | "plugged_in" | "always". Settings from 0.12 and earlier hold an unused `false` here: off.
function keepawake.mode(): string
	local v = jobs.settings().keep_awake
	return if v == "plugged_in" or v == "always" then v else "off"
end

-- Ends the inhibitor (the last run ended, the setting turned off, or this VM is going).
function keepawake.stop()
	local h = held
	if h == nil then
		return
	end
	held = nil
	local child = h.child
	pcall(function()
		child:kill("terminate")
	end)
	store.remove(PID_FILE)
end

-- Holds the computer awake for `secs` from `now`: a new inhibitor first, then the one it replaces ends.
local function start(mode: string, secs: number, now: number)
	local argv = platform.keep_awake_argv(mode, secs)
	if argv == nil then
		return keepawake.stop()
	end
	local mine: Held? = nil
	local ok, err = pcall(function()
		local child = T().process.spawn(argv, {
			exit = function(res: any)
				-- its time ran out, or it couldn't hold the computer awake; one that was replaced or stopped is gone
				if mine == nil or held ~= mine then
					return
				end
				held = nil
				store.remove(PID_FILE)
				if type(res) == "table" and res.status ~= 0 then
					log_warn("keepawake: inhibitor ended", tostring(res.status), tostring(res.stderr or ""))
				end
			end,
		})
		mine = { child = child, mode = mode, ends = now + secs }
	end)
	local h = mine
	if not ok or h == nil then
		log_warn("keepawake: couldn't start", argv[1], tostring(err))
		return keepawake.stop()
	end
	local old = held
	held = h
	if old ~= nil then
		local child = old.child
		pcall(function()
			child:kill("terminate")
		end)
	end
	store.write_text(PID_FILE, string.format("%d %d\n", tonumber(h.child.pid) or 0, h.ends))
end

-- Matches the inhibitor to the runs in progress and the setting: when a run starts or ends, at load, and when the
-- setting changes.
function keepawake.sync()
	local mode = keepawake.mode()
	local now = os.time()
	local need = 0
	if mode ~= "off" then
		for _, run in runs_of do
			local s = run.state
			if s == "launching" or s == "running" or s == "needs_input" then
				local limit = tonumber(run.max_runtime_s) or const.MAXRUN_DEFAULT_S
				local started = tonumber(run.started)
				-- the time limit counts time awake only (runner awake_s)
				local used = if started ~= nil then math.max(0, now - started - (tonumber(run.slept_s) or 0)) else 0
				need = math.max(need, limit - used + GRACE_S)
			end
		end
	end
	if need <= 0 then
		return keepawake.stop()
	end
	local h = held
	if h ~= nil and h.mode == mode and now + need <= h.ends + RENEW_SLACK_S then
		return
	end
	start(mode, need, now)
end

-- At load, with the runner's table of runs in flight (kept for later syncs): ends an inhibitor a previous VM left
-- running, then holds one again for runs still in progress.
function keepawake.load(runs: { [string]: any })
	runs_of = runs
	local text = store.read_text(PID_FILE, 64)
	if text ~= nil then
		store.remove(PID_FILE)
		local pid, ends = string.match(text, "^(%d+)%s+(%d+)")
		-- past its end it already exited; after a restart its pid may be someone else's, so check the name first
		if pid ~= nil and (tonumber(ends) or 0) > os.time() then
			local p: string = pid
			proc({ "/bin/ps", "-o", "comm=", "-p", p }, function(res: any)
				local comm = if type(res) == "table" and res.status == 0 then tostring(res.stdout or "") else ""
				if string.find(comm, "caffeinate", 1, true) ~= nil or string.find(comm, "systemd-inhibit", 1, true) ~= nil then
					pcall(function()
						T().log.info("tern-agent-scheduler: ending the keep-awake inhibitor left by the previous load, pid " .. p)
					end)
					proc({ "/bin/kill", "-TERM", p }, function() end)
				end
			end)
		end
	end
	keepawake.sync()
end

return keepawake
