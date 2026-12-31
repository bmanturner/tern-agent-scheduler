--!strict
-- lib/run_clock.luau : sleep-aware time (EN §5.3). Spots the host being down (the heartbeat at load), gaps between
-- pumps, the wall clock stepping or going back, and the computer sleeping (wall time ahead of the monotonic clock):
-- gaps go to `S.gaps` and events.jsonl, a step re-arms every next run, and sleep is added to each run's `slept_s` so
-- its time limit counts time awake only.
local const = require("./const")
local jobs = require("./jobs")
local store = require("./store")
local run_state = require("./run_state")

local S = run_state.S
local T = run_state.T
local mark = run_state.mark
local append_event = run_state.append_event

-- First look after load (EN §5.3): the persisted heartbeat tells how long the host was down. Runs at load,
-- BEFORE the first liveness pass, so a pane lost to a daemon restart is classified as interrupted.
local function note_start_gap(now: number)
	local okh, hot = pcall(function()
		return T().kv.get("hot")
	end)
	if okh and type(hot) == "table" and type(hot.hb) == "number" and now - hot.hb > 30 then
		table.insert(S.gaps, { from = hot.hb, to = now })
		append_event({ ev = "down", from = hot.hb, to = now })
	end
end

-- The computer slept `secs`: each run in progress gets them in `slept_s`, so its time limit counts time awake only.
local function note_sleep(secs: number)
	for _, run in pairs(S.runs) do
		if (run.state == "running" or run.state == "needs_input") and run.started ~= nil then
			run.slept_s = (tonumber(run.slept_s) or 0) + secs
			mark(run)
		end
	end
end

-- EN §5.3. Returns true when a due scan must run now. Gap events carry the monotonic seconds of the same span
-- (`mono_s`): much less than the wall span means the computer slept.
local function detect_gap(now: number, mono: number): boolean
	local gap = false
	if S.first_pump then
		S.first_pump = false
		return true
	end
	local dw = now - S.last_wall
	local dm = (mono - S.last_mono) / 1000
	local mono_s = math.floor(dm + 0.5)
	if dw > 30 then
		gap = true
		table.insert(S.gaps, { from = S.last_wall, to = now })
		append_event({ ev = "gap", from = S.last_wall, to = now, mono_s = mono_s })
	elseif dw < -5 then
		-- the wall clock moved back: the slow-tick spacing is measured on it, so re-base or the tick stalls until it catches up
		S.last_slow = now - const.TICK_S
		S.last_house = now
		append_event({ ev = "clock_back", from = S.last_wall, to = now })
		for _, job in ipairs(jobs.list()) do
			jobs.state(job.id).next_run = nil
		end
	elseif math.abs(dw - dm) > const.CLOCK_SKEW_S then
		append_event({ ev = "clock_step", from = S.last_wall, to = now, mono_s = mono_s })
		for _, job in ipairs(jobs.list()) do
			jobs.state(job.id).next_run = nil
		end
	end
	-- the wall clock ran ahead of the monotonic one (which stops while the computer sleeps); equal clocks change nothing
	if dw - dm > const.CLOCK_SKEW_S then
		note_sleep(math.floor(dw - dm + 0.5))
	end
	return gap
end

-- At load: the gaps events.jsonl recorded, so runs a gap preceded are classified as interrupted.
local function load_gaps()
	local text = store.read_text("events.jsonl", 262144) or ""
	for line in text:gmatch("[^\n]+") do
		local ok, ev = pcall(function()
			return T().json.decode(line)
		end)
		if ok and type(ev) == "table" and (ev.ev == "gap" or ev.ev == "down") and type(ev.from) == "number" and type(ev.to) == "number" then
			table.insert(S.gaps, { from = ev.from, to = ev.to })
		end
	end
end

return {
	note_start_gap = note_start_gap,
	detect_gap = detect_gap,
	load_gaps = load_gaps,
}
