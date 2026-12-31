--!strict
-- Window half: the palette commands (UX §2.2 #1, #2, #4, #5) and a single-plugin reload. They act on jobs on every
-- attached host that runs Agent Scheduler, through requests to that host's host half (lib/link.luau), and show the
-- host's real answer. Changes the host can't apply on its own (approval, prompt, folder, …) open the manager's Edit
-- form with the change filled in, unsaved. Nothing here runs at load time.

local const = require("./const")
local link = require("./link")
local status = require("./status")
local wsnap = require("./wsnap")
local platform = require("./platform")

local commands = {}

local GROUP = "Agent Scheduler"

-- The window's current host (the focused session's), nil when Tern can't say.
local function current_host(cx: WindowCx): ManagedHost?
	local ok, host = pcall(function()
		return cx.hosts:current()
	end)
	return if ok and type(host) == "table" then host :: any else nil
end

-- True when the window's current host is a remote machine: blocks open there, and this machine's
-- snapshot and jobs are not that machine's.
local function on_remote_host(cx: WindowCx): boolean
	local host = current_host(cx)
	return host ~= nil and host.kind == "remote"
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

-- The focused pane's host (as link.send takes it: "local" or a ManagedHost.id), its name, and the pane's working
-- directory there ("" when unknown).
function commands.focused_target(cx: WindowCx): (any, string, string)
	local host = current_host(cx)
	if host ~= nil and host.kind == "remote" then
		return host.id, tostring(host.name), pane_cwd(cx)
	end
	return "local", if host ~= nil then tostring(host.name) else "this machine", pane_cwd(cx)
end

-- A host whose snapshot this window has: `target` is what link.send and wsnap.get take. `stale` when it's this
-- machine's host half that isn't answering (reloading, or an older version): its jobs come from the files it last
-- published, and requests to it get link's answer ("Agent Scheduler is restarting…") once its retries run out.
export type HostSnap = { target: any, name: string, kind: string, current: boolean, snap: { [string]: any }, stale: boolean }

-- The hosts with state "ok" and a snapshot, this machine first; this machine is listed from its files while its host
-- half can't answer.
function commands.ok_hosts(): { HostSnap }
	local out: { HostSnap } = {}
	for _, h in wsnap.hosts() do
		local stale = h.kind == "local" and h.state ~= "ok"
		if stale and wsnap.get(h.id) == nil then
			pcall(wsnap.poll)
		end
		if h.state == "ok" or stale then
			local snap = wsnap.get(h.id)
			if type(snap) == "table" then
				table.insert(out, {
					target = h.id,
					name = tostring(h.name),
					kind = tostring(h.kind),
					current = (h :: any).current == true,
					snap = snap,
					stale = stale,
				})
			end
		end
	end
	return out
end

local function is_here(cx: WindowCx, host: any): boolean
	local cur = current_host(cx)
	if host == nil or host == "local" then
		return cur == nil or cur.kind == "local"
	end
	return cur ~= nil and cur.id == host
end

-- Opens the manager with `args` on `host` ("local" or a ManagedHost.id): a block opens on the window's current host,
-- so another host's session is shown first.
function commands.open_manager_on(cx: WindowCx, host: any, args: { string })
	if not is_here(cx, host) then
		local ok = pcall(function()
			cx.hosts:switch(if host == nil then "local" else host)
		end)
		if not ok then
			cx:toast("error", "Couldn't open the manager", link.message("unreachable", cx, host))
			return
		end
	end
	cx:new_block(const.MANAGER_KIND, args, "tab")
end

-- Shows a failed reply as an error toast titled `title`; true when the reply is ok.
local function refused(cx: WindowCx, reply: link.Reply, title: string): boolean
	if reply.ok == true then
		return false
	end
	cx:toast("error", title, tostring(reply.error or "Agent Scheduler couldn't do that."))
	return true
end

-- Opens the manager on the window's current host, starting in the focused pane's folder there. On
-- this machine an open manager is focused instead; a remote host's manager blocks can't be resolved
-- from here, so there it always opens one.
local function open_manager(cx: WindowCx)
	if not on_remote_host(cx) then
		wsnap.poll()
		local snap = wsnap.get("local")
		local managers: any = if snap then snap.managers else nil
		if type(managers) == "table" then
			-- The snapshot can list a manager closed seconds ago (the host prunes on its slow tick), so
			-- only ask the host to focus one this window can still see; otherwise open a new one.
			for _, id in managers do
				local ok, pane = pcall(function()
					return cx.session:resolve(tostring(id))
				end)
				if ok and pane ~= nil then
					link.send(cx, "local", "focus_manager", { block = tostring(id) }, function(reply, rcx)
						refused(rcx or cx, reply, "Couldn't open the manager")
					end)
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

-- Items for a job picker, ordered Needs fixing / Active / Paused. Each carries `host` (link.send's target, "local" when
-- not given) and is grouped under `host_name` when given, else under its state.
function commands.run_items(jobs: { any }, inflight: { any }, host: any?, host_name: string?): { PickItem }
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
		local state = job_group(j)
		table.insert(buckets[state], {
			label = tostring(j.name),
			detail = detail,
			group = host_name or state,
			job_id = tostring(j.id),
			invalid = j.invalid ~= nil,
			enabled = j.enabled == true,
			when = tostring(j.when),
			role = tostring(j.role),
			folder = tostring(j.folder),
			run_id = if run ~= nil then tostring(run.run_id) else nil,
			host = host or "local",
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

local function list_of(snap: { [string]: any }, key: string): { any }
	local v = snap[key]
	return if type(v) == "table" then v :: any else {}
end

-- Every job on every ok host, grouped by host when more than one is connected. `paused` is true when every host with
-- jobs has all its jobs paused.
local function all_job_items(): ({ PickItem }, boolean)
	local hosts = commands.ok_hosts()
	local grouped = #hosts > 1
	local items: { PickItem } = {}
	local paused = true
	for _, h in hosts do
		local jobs = list_of(h.snap, "jobs")
		if #jobs > 0 then
			local host_paused = h.snap.paused_all == true
			paused = paused and host_paused
			for _, it in commands.run_items(jobs, list_of(h.snap, "inflight"), h.target, if grouped then h.name else nil) do
				it.paused_all = host_paused
				table.insert(items, it)
			end
		end
	end
	return items, #items > 0 and paused
end

local function run_job_now(cx: WindowCx)
	local items, paused = all_job_items()
	if #items == 0 then
		cx:toast("info", "No jobs yet", "Open the manager to add one.")
		return
	end
	if paused then
		cx:toast("info", "All jobs are paused", "Resume all jobs to run.")
		return
	end
	cx:pick({ items = items, placeholder = "Run which job now?", icon = "timer", action = "run" }):next(
		function(item, _err, cx2)
			if item == nil or cx2 == nil then
				return
			end
			local label = tostring(item.label)
			local run_id: any = item.run_id
			if type(run_id) == "string" then
				link.send(cx2, item.host, "focus_run", { run_id = run_id }, function(reply, rcx)
					refused(rcx or cx2, reply, label)
				end)
			elseif item.invalid == true then
				cx2:toast("info", label .. " needs fixing", "Open the manager to fix it.")
			elseif item.paused_all == true then
				cx2:toast("info", "All jobs are paused there", "Resume all jobs to run.")
			else
				link.send(cx2, item.host, "run_now", { job_id = item.job_id }, function(reply, rcx)
					if not refused(rcx or cx2, reply, label) then
						(rcx or cx2):toast("info", "Starting " .. label)
					end
				end)
			end
		end
	)
end

-- The run to go to: the oldest that needs you on the window's current host (where its widget was clicked), else the
-- oldest anywhere. status.needs() lists this machine's first (no `host`), then remote ones with `host`.
function commands.needs_target(cx: WindowCx, needs: { any }): any?
	local cur = current_host(cx)
	local want: any = if cur ~= nil and cur.kind == "remote" then cur.id else nil
	for _, r in needs do
		if r.host == want then
			return r
		end
	end
	return needs[1]
end

local function go_to_needs_you(cx: WindowCx)
	wsnap.poll()
	status.recompute(os.time())
	local needs = status.needs()
	if #needs == 0 then
		cx:toast("info", "Nothing needs you right now")
		return
	end
	local run = commands.needs_target(cx, needs)
	local host: any = if run.host ~= nil then run.host else "local"
	link.send(cx, host, "focus_run", { run_id = tostring(run.run_id) }, function(reply, rcx)
		refused(rcx or cx, reply, tostring(run.job_name or "Agent Scheduler"))
	end)
end

-- Change a job… ------------------------------------------------------------------------------------------

-- What "Change a job…" offers for `job`: `what` is the job_edit field, or "form" for the manager.
function commands.change_items(job: any): { PickItem }
	return {
		{ label = if job.enabled then "Pause" else "Resume", what = "enabled", icon = if job.enabled then "pause" else "play" },
		{ label = "Rename", what = "name", detail = tostring(job.label) },
		{ label = "Change schedule", what = "when", detail = tostring(job.when) },
		{ label = "Change role", what = "role", detail = "@" .. tostring(job.role) },
		{ label = "Allow quiet results", what = "quiet_on", detail = "A run with nothing to report ends silently" },
		{ label = "Don't allow quiet results", what = "quiet_off", detail = "Every run reports" },
		{ label = "Something else…", what = "form", detail = "Approval, prompt, folder, Only when and more, in the manager" },
	}
end

local function edit_args(job: any, changes_json: string): { string }
	return { "edit", tostring(job.folder or ""), tostring(job.job_id), changes_json }
end

-- What a successful change says.
local function changed_text(label: string, changes: { [string]: any }): string
	if changes.enabled == true then
		return "Resumed " .. label
	elseif changes.enabled == false then
		return "Paused " .. label
	elseif changes.name ~= nil then
		return "Renamed " .. label .. " to " .. tostring(changes.name)
	elseif changes.when ~= nil then
		return label .. " now runs " .. tostring(changes.when)
	elseif changes.role ~= nil then
		return label .. " now uses @" .. tostring(changes.role)
	elseif changes.quiet_ok == true then
		return label .. " may end quietly"
	end
	return label .. " now always reports"
end

-- Sends `changes` for the picked `job` (a run_items item) as `job_edit`; a change the host can't apply directly opens
-- the manager's Edit form on that host with it filled in.
function commands.send_edit(cx: WindowCx, job: any, changes: { [string]: any })
	local label = tostring(job.label)
	link.send(cx, job.host, "job_edit", { job_id = job.job_id, changes = changes, who = "palette" }, function(reply, rcx)
		local c = rcx or cx
		if reply.ok == true then
			c:toast("info", changed_text(label, changes))
		elseif reply.code == "needs_form" and type(reply.args) == "table" then
			commands.open_manager_on(c, job.host, reply.args)
		else
			refused(c, reply, label)
		end
	end)
end

local PROMPTS: { [string]: { placeholder: string, icon: string } } = {
	name = { placeholder = "New name", icon = "pencil" },
	when = { placeholder = "When: weekdays 9am, every 2h, 0 9 * * 1-5…", icon = "timer" },
	role = { placeholder = "Role: @default, @smol…", icon = "sparkles" },
}

local function change_field(cx: WindowCx, job: any, choice: any)
	local what = tostring(choice.what)
	if what == "form" then
		commands.open_manager_on(cx, job.host, edit_args(job, "{}"))
	elseif what == "enabled" then
		commands.send_edit(cx, job, { enabled = not job.enabled })
	elseif what == "quiet_on" or what == "quiet_off" then
		commands.send_edit(cx, job, { quiet_ok = what == "quiet_on" })
	else
		local p = PROMPTS[what]
		local value = if what == "name" then tostring(job.label) elseif what == "role" then "@" .. tostring(job.role) else tostring(job.when)
		cx:prompt({ value = value, placeholder = p.placeholder, icon = p.icon, action = "save" }):next(function(text, _err, cx3)
			if type(text) ~= "string" or cx3 == nil then
				return
			end
			local v = text:match("^%s*(.-)%s*$") or ""
			if what == "role" then
				v = (string.gsub(v, "^@", ""))
			end
			if v == "" or v == value or (what == "role" and v == job.role) then
				return
			end
			commands.send_edit(cx3, job, { [what] = v })
		end)
	end
end

local function change_job(cx: WindowCx)
	local items = all_job_items()
	if #items == 0 then
		cx:toast("info", "No jobs yet", "Open the manager to add one.")
		return
	end
	cx:pick({ items = items, placeholder = "Change which job?", icon = "pencil", action = "choose" }):next(
		function(job, _err, cx2)
			if job == nil or cx2 == nil then
				return
			end
			if job.invalid == true then
				cx2:toast("info", tostring(job.label) .. " needs fixing", "Open the manager to fix it.")
				return
			end
			cx2:pick({ items = commands.change_items(job), placeholder = "Change what?", icon = "pencil", action = "choose" }):next(
				function(choice, _err2, cx3)
					if choice ~= nil and cx3 ~= nil then
						change_field(cx3, job, choice)
					end
				end
			)
		end
	)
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
		id = "change-job",
		title = "Change a job…",
		description = "Pause, resume, rename or reschedule a job, or change its role or quiet results",
		icon = "pencil",
		group = GROUP,
		run = change_job,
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
	-- A button on the widget's hover card, while this window draws the widget itself (this machine's).
	local okw, werr = pcall(tern.on, "widget_action", function(ev: WidgetActionEvent, cx: WindowCx): boolean
		local kind, payload = status.card_intent(ev)
		if kind == nil or payload == nil then
			return false
		end
		link.send(cx, "local", kind, payload, function(reply, rcx)
			refused(rcx or cx, reply, "Agent Scheduler")
		end)
		return true
	end)
	if not okw then
		tern.log.debug("tern-agent-scheduler: no widget_action event", werr)
	end

	-- 0.15 (WidgetCard): a link on the widget's hover card (a row's text): the run, as its Open button, or the job in a
	-- new manager. The card shown is this window's own (this machine's) or the focused pane's host's, so the link goes
	-- to that host. Any other URL is left to Tern and other plugins.
	local function card_host(cx: WindowCx, pane: number): any
		if status.draws_widget() then
			return "local"
		end
		local okh, list = pcall(function()
			return cx.hosts:list()
		end)
		if okh and type(list) == "table" then
			for _, h in list do
				if type(h.panes) == "table" and table.find(h.panes, pane) ~= nil then
					return if h.kind == "remote" then h.id else "local"
				end
			end
		end
		local cur = current_host(cx)
		return if cur ~= nil and cur.kind == "remote" then cur.id else "local"
	end
	local okl, lerr = pcall(function()
		tern.route.link(function(req: LinkRequest, cx: WindowCx): RouteDecision?
			local kind, id = status.card_link(req.url)
			if kind == nil or id == nil then
				return nil
			end
			local host = card_host(cx, req.pane)
			if kind == "run" then
				link.send(cx, host, "open_run", { run_id = id }, function(reply, rcx)
					refused(rcx or cx, reply, "Agent Scheduler")
				end)
			else
				commands.open_manager_on(cx, host, { "job", "", id })
			end
			return { handled = true }
		end)
	end)
	if not okl then
		tern.log.debug("tern-agent-scheduler: no link route", lerr)
	end
end

return commands
