--!strict
-- Agent Scheduler window half: palette commands, the status segment, toasts and Carly exports. The clock lives in
-- the host half; this half reads its snapshots and sends it requests as Tern plugin messages (lib/link.luau).
--
-- Everything loads and registers in this one call, so the commands and the status segment exist on the window's
-- first frame. Compiling is native and doesn't count toward the 50 ms budget; all of it takes about 20 ms.

-- iOS has no tern.process, and the scheduler is desktop-only.
if tern.runtime.os == "ios" then
	return
end

local t0 = tern.now()
local status = require("./lib/status")
local commands = require("./lib/commands")
local carly = require("./lib/carly")

-- Tern pauses a hook that runs over its time budget (5 s, doubling on repeats, at most 5 min) and resumes it on its
-- own. Log it, and let the scheduler status say so while anything is paused.
local function on_budget(ev: BudgetEvent, _cx: WindowCx)
	if ev.state == "paused" then
		tern.log.warn(
			string.format(
				"tern-agent-scheduler: %s paused for %d ms after running over its %d ms budget",
				tostring(ev.hook),
				ev.paused_ms or 0,
				ev.ms or 0
			)
		)
	else
		tern.log.info(string.format("tern-agent-scheduler: %s resumed", tostring(ev.hook)))
	end
	pcall(status.budget, ev.hook, ev.state)
end
-- Through a closure: pcall(tern.on, …) would type-check against tern.on's first overload ("locale") only.
local okb = pcall(function()
	tern.on("budget", on_budget)
end)
if not okb then
	tern.log.debug("tern-agent-scheduler: no budget event")
end

-- A pane lost its unread mark: looking at a run's pane in Tern marks the run seen.
tern.on("pane_alert_changed", function(ev: PaneAlertChangedEvent, cx: WindowCx)
	local ok, err = pcall(status.alert_changed, ev, cx)
	if not ok then
		tern.log.warn("tern-agent-scheduler: pane alert", err)
	end
end)

commands.register()
status.register()
if tern.carly then
	-- Carly exports are optional; a failure here must not keep the rest from starting.
	local ok, err = pcall(carly.register)
	if not ok then
		tern.log.warn("tern-agent-scheduler: Carly exports not registered", err)
	end
end

tern.log.debug(string.format("tern-agent-scheduler: window half loaded in %.1f ms", tern.now() - t0))
