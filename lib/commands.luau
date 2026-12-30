--!strict
-- Window half: the palette commands (UX §2.2 #1, #2, #4, #5) and a single-plugin reload. They never
-- create or change jobs: they open the manager or send allowlisted intents. Nothing here runs at load time.

local const = require("./const")
local outbox = require("./outbox")
local status = require("./status")
local wsnap = require("./wsnap")
local platform = require("./platform")

local commands = {}

local GROUP = "Agent Scheduler"
-- A run_now intent the host hasn't applied by then is stale and dropped (the user was told it failed).
local RUN_NOW_TTL_S = 20

-- True when the window's current host is a remote machine: blocks open there, and this machine's
-- snapshot, intents and jobs are not that machine's.
local function on_remote_host(cx: WindowCx): boolean
	local ok, host = pcall(function()
		return cx.hosts:current()
	end)
	return ok and type(host) == "table" and (host :: any).kind == "remote"
end

-- The working directory of `pane` (default: the focused pane) on its own host ("" when unknown).
local function pane_cwd(cx: WindowCx, pane: number?): string
	local ok, info = pcall(function()
		local target = pane or cx.session:focused()
		if target == nil then
			return nil
		end
		return cx.session:pane(target)
	end)
	if ok and info ~= nil and type(info.cwd) == "string" then
		return info.cwd
	end
	return ""
end

-- The focused pane's working directory for a job on this machine ("" when unknown), plus a reason
-- when that pane is on another machine.
function commands.focused_cwd(cx: WindowCx): (string, string?)
	if on_remote_host(cx) then
		return "", "That pane is on another machine. Pick a folder on this " .. platform.machine() .. "."
	end
	return pane_cwd(cx), nil
end

local function send(cx: WindowCx, kind: string, payload: { [string]: any }?): boolean
	local name, err = outbox.send(kind, payload)
	if name == nil then
		cx:toast("error", "Agent Scheduler", err)
		return false
	end
	return true
end

-- This window's key, so the host acts in this window (runs open here, panes are focused here).
function commands.window_key(cx: any): string?
	local ok, key = pcall(function()
		return cx:window_key()
	end)
	return if ok and type(key) == "string" then key else nil
end

-- Opens the manager on the window's current host, starting in the focused pane's folder there. On
-- this machine an open manager is focused instead; a remote host's managers aren't in this
-- machine's snapshot, so there it always opens one.
local function open_manager(cx: WindowCx)
	if not on_remote_host(cx) then
		wsnap.poll()
		local snap = wsnap.get()
		local managers: any = if snap then snap.managers else nil
		if type(managers) == "table" then
			-- The snapshot can list a manager closed seconds ago (the host prunes on its slow tick), so
			-- only ask the host to focus one this window can still see; otherwise open a new one.
			for _, id in managers do
				local ok, pane = pcall(function()
					return cx.session:resolve(tostring(id))
				end)
				if ok and pane ~= nil then
					send(cx, "focus_manager", { block = tostring(id), window = commands.window_key(cx) })
					return
				end
			end
		end
	end
	cx:new_block(const.MANAGER_KIND, { "list", pane_cwd(cx) }, "tab")
end

local function new_job(cx: WindowCx)
	cx:new_block(const.MANAGER_KIND, { "new", pane_cwd(cx) }, "tab")
end

local SELECTION_MAX = 8000

local function new_job_from_selection(cx: WindowCx)
	local ok, sel = pcall(function()
		return cx.session:selection(nil, { max_chars = SELECTION_MAX })
	end)
	local text = if ok and sel ~= nil then (sel.text:match("^%s*(.-)%s*$") or "") else ""
	if text == "" or sel == nil then
		cx:toast("info", "Nothing selected", "Select the text for the job's prompt, then run this again.")
		return
	end
	cx:new_block(const.MANAGER_KIND, { "new", pane_cwd(cx, sel.pane), text }, "tab")
	if sel.chars_clipped == true then
		cx:toast("info", "Prompt shortened", "Only the first 8000 characters of the selection were used.")
	end
end

local function job_group(job: any): string
	if job.invalid ~= nil or job.paused_reason == "blocked" or job.paused_reason == "failures" then
		return "Needs fixing"
	elseif job.enabled == true then
		return "Active"
	end
	return "Paused"
end

local GROUP_ORDER = { "Needs fixing", "Active", "Paused" }

-- Items for the "Run a job now" picker, grouped Needs fixing / Active / Paused.
function commands.run_items(jobs: { any }, inflight: { any }): { PickItem }
	local running: { [string]: any } = {}
	for _, r in inflight do
		running[tostring(r.job_id)] = r
	end
	local buckets: { [string]: { PickItem } } = { ["Needs fixing"] = {}, Active = {}, Paused = {} }
	for _, j in jobs do
		local run = running[tostring(j.id)]
		local detail = if run ~= nil
			then "Already running"
			elseif j.invalid ~= nil then "Needs fixing in the manager"
			else string.format("%s · %s · @%s", tostring(j.when), tostring(j.folder), tostring(j.role))
		local group = job_group(j)
		table.insert(buckets[group], {
			label = tostring(j.name),
			detail = detail,
			group = group,
			job_id = tostring(j.id),
			invalid = j.invalid ~= nil,
			run_id = if run ~= nil then tostring(run.run_id) else nil,
		})
	end
	local items: { PickItem } = {}
	for _, g in GROUP_ORDER do
		for _, it in buckets[g] do
			table.insert(items, it)
		end
	end
	return items
end

local function run_job_now(cx: WindowCx)
	wsnap.poll()
	local snap = wsnap.get()
	if snap == nil or #wsnap.jobs() == 0 then
		cx:toast("info", "No jobs yet", "Open the manager to add one.")
		return
	end
	if snap.paused_all == true then
		cx:toast("info", "All jobs are paused", "Resume all jobs to run.")
		return
	end
	local items = commands.run_items(wsnap.jobs(), wsnap.inflight())
	cx:pick({ items = items, placeholder = "Run which job now?", icon = "timer", action = "run" }):next(
		function(item, _err, cx2)
			if item == nil or cx2 == nil then
				return
			end
			local run_id: any = item.run_id
			if type(run_id) == "string" then
				send(cx2, "focus_run", { run_id = run_id, window = commands.window_key(cx2) })
			elseif item.invalid == true then
				cx2:toast("info", tostring(item.label) .. " needs fixing", "Open the manager to fix it.")
			else
				if send(cx2, "run_now", { job_id = item.job_id, expires = os.time() + RUN_NOW_TTL_S, window = commands.window_key(cx2) }) then
					cx2:toast("info", tostring(item.label) .. " queued")
				end
			end
		end
	)
end

local function go_to_needs_you(cx: WindowCx)
	wsnap.poll()
	status.recompute(os.time())
	local needs = status.needs()
	if #needs == 0 then
		cx:toast("info", "Nothing needs you right now")
		return
	end
	send(cx, "focus_run", { run_id = tostring(needs[1].run_id), window = commands.window_key(cx) })
end

-- Reloads only this plugin (`tern plugin reload <id>`); without a tern binary, every plugin.
local function reload_plugin(cx: WindowCx)
	local bin: string? = nil
	for _, p in platform.tern_paths() do
		local ok, yes = pcall(tern.fs.exists, p)
		if ok and yes then
			bin = p
			break
		end
	end
	if bin == nil then
		cx:command("reload_plugins")
		return
	end
	tern.process.run(
		{ bin :: string, "plugin", "reload", tern.plugin.id },
		{ timeout_ms = 15000 },
		function(r: ProcessResult, cx2: WindowCx?)
			if r.status ~= 0 and cx2 ~= nil then
				local why = (if r.stderr ~= "" then r.stderr else r.stdout):match("[^\n]+") or ("exit " .. tostring(r.status))
				cx2:toast("error", "Couldn't reload Agent Scheduler", why)
			end
		end
	)
end

local registered = false

function commands.register()
	if registered then
		return
	end
	registered = true
	-- `description` is the hint under each command in Settings › Keyboard.
	tern.command({ id = "settings", title = "Settings", description = "Open Agent Scheduler's settings in a new tab", icon = "settings", group = GROUP, run = function(cx: WindowCx)
		cx:new_block(const.MANAGER_KIND, { "settings", pane_cwd(cx) }, "tab")
	end })
	tern.command({
		id = "open-manager",
		title = "Open manager",
		description = "See your jobs and their runs, or go to the manager if it's open",
		icon = "timer",
		group = GROUP,
		-- These default keys bind on Apple keyboards (m first, s too). Tern's PC keymap (Linux, or macOS with
		-- Use PC shortcuts) gives every ctrl+alt+shift chord here to its own actions, so Tern leaves all
		-- of this plugin's keys out (only q and z are free); a key the user binds in Settings › Keyboard
		-- wins on either. Copy never names these: status.chord reads back the key in effect.
		keys = { "ctrl+alt+shift+m", "ctrl+alt+shift+s" },
		run = open_manager,
	})
	tern.command({
		id = "new-job",
		title = "New job…",
		description = "Start a new job in the focused pane's folder",
		icon = "plus",
		group = GROUP,
		keys = { "ctrl+alt+shift+j" },
		run = new_job,
	})
	tern.command({
		id = "new-job-from-selection",
		title = "New job from selection…",
		description = "Start a new job with the selected text as its prompt",
		icon = "selection",
		group = GROUP,
		run = new_job_from_selection,
	})
	tern.command({
		id = "run-job-now",
		title = "Run a job now…",
		description = "Pick a job and start a run of it now",
		icon = "play",
		group = GROUP,
		keys = { "ctrl+alt+shift+r" },
		run = run_job_now,
	})
	tern.command({
		id = "go-to-needs-you",
		title = "Go to run that needs you",
		description = "Open the oldest run that needs you",
		icon = "bell",
		group = GROUP,
		keys = { "ctrl+alt+shift+a" },
		available = function(_cx: WindowCx): boolean
			return #status.needs() > 0
		end,
		run = go_to_needs_you,
	})
	tern.command({
		id = "reload",
		title = "Reload",
		description = "Reload Agent Scheduler if it hasn't ticked lately",
		icon = "timer",
		group = GROUP,
		run = reload_plugin,
	})
	local okf, ferr = pcall(function()
		tern.files.button({ id = "new-job", title = "New Agent Scheduler job in this folder", icon = "timer", run = function(files: FilesInfo, cx: WindowCx)
			if files.root == nil then
				cx:toast("info", "No folder", "Open a folder in the Files pane first.")
				return
			end
			cx:new_block(const.MANAGER_KIND, { "new", files.root :: string }, "tab")
		end })
	end)
	if not okf then
		tern.log.warn("tern-agent-scheduler: Files button not registered", ferr)
	end
	-- A button on the widget's hover card, while this window draws the widget itself.
	local okw, werr = pcall(tern.on, "widget_action", function(ev: WidgetActionEvent, cx: WindowCx): boolean
		local kind, payload = status.card_intent(ev)
		if kind == nil or payload == nil then
			return false
		end
		payload.window = commands.window_key(cx)
		if kind == "run_now" then
			payload.expires = os.time() + RUN_NOW_TTL_S
		end
		send(cx, kind, payload)
		return true
	end)
	if not okw then
		tern.log.debug("tern-agent-scheduler: no widget_action event", werr)
	end
end

return commands
