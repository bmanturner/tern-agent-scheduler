--!strict
-- Window half: the palette commands (UX §2.2 #1, #2, #4, #5) and a single-plugin reload. They act on jobs on every
-- attached host that runs Agent Scheduler, through requests to that host's host half (lib/link.luau), and show the
-- host's real answer. Changes the host can't apply on its own (approval, prompt, folder, …) open the manager's Edit
-- form with the change filled in, unsaved. Nothing here runs at load time.

local const = require("./const")
local link = require("./link")
local routes = require("./routes")
local status = require("./status")
local wsnap = require("./wsnap")
local platform = require("./platform")
local schedule = require("./schedule")
local timefmt = require("./timefmt")
local trigger_text = require("./trigger_text")
local K = require("./mgr_keys")
local states = require("./states")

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
	local ok, info = pcall(function(): PaneInfo?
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
		local bucket = buckets[state]
		bucket[#bucket + 1] = {
			label = tostring(j.name),
			detail = detail,
			group = host_name or state,
			job_id = tostring(j.id),
			invalid = j.invalid ~= nil,
			enabled = j.enabled == true,
			when = tostring(j.when), -- an event job's trigger sentence
			on = if type(j.on) == "table" then j.on else nil,
			role = tostring(j.role),
			profile = if type(j.profile) == "string" then j.profile else nil,
			folder = tostring(j.folder),
			run_id = if run ~= nil then tostring(run.run_id) else nil,
			host = host or "local",
		}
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
				it.host_name = h.name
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

-- The Agent Scheduler version that added job.notify_results; an older host doesn't know the setting.
commands.NOTIFY_RESULTS_SINCE = "0.17.0"
-- The version that added event triggers (job.on); an older host can't run a job on an event.
commands.ON_EVENT_SINCE = "0.18.0"

local function version_number(v: string?): number?
	local a, b, c = string.match(tostring(v or ""), "^(%d+)%.(%d+)%.(%d+)")
	if a == nil then
		return nil
	end
	return (tonumber(a) :: number) * 1000000 + (tonumber(b) :: number) * 1000 + (tonumber(c) :: number)
end

-- Whether host `target` runs Agent Scheduler `since` or later, and the version it runs (nil: not known). This
-- machine always does: its windows and its host half are one install.
function commands.host_runs(target: any, since: string): (boolean, string?)
	local info = wsnap.host(target)
	local version = if info ~= nil then info.version else nil
	if target == "local" or (info ~= nil and info.kind == "local") then
		return true, version
	end
	local have, want = version_number(version), version_number(since)
	return have ~= nil and want ~= nil and have >= want, version
end

-- Why host `name` (running `version`, nil: not known) can't take notify_results.
function commands.no_notify_text(name: string, version: string?): string
	local runs = if version ~= nil then "Agent Scheduler " .. version else "an older Agent Scheduler"
	return string.format("%s runs %s, which can't notify on results. Update it there first.", name, runs)
end

-- Why host `name` (running `version`, nil: not known) can't take an event trigger.
function commands.no_event_text(name: string, version: string?): string
	local runs = if version ~= nil then "Agent Scheduler " .. version else "an older Agent Scheduler"
	return string.format("%s runs %s, which can't run jobs on events. Update it there first.", name, runs)
end

-- A job name on the host whose snapshot is `snap`, by job id (trigger_text.describe's `name_of`).
function commands.name_of(snap: { [string]: any }?): (string) -> string?
	local list = (if snap ~= nil and type(snap.jobs) == "table" then snap.jobs else {}) :: { any }
	return function(id: string): string?
		for _, j in list do
			if j.id == id then
				return tostring(j.name)
			end
		end
		return nil
	end
end

-- `on` with its `job` as a job id on the host whose snapshot is `snap`: a name is matched case-insensitively when
-- no job has that id, as the host's ops.resolve_on does for what it saves. The forms take ids.
function commands.resolve_on(snap: { [string]: any }?, on: { [string]: any }): { [string]: any }
	local out = table.clone(on)
	if out.event ~= "job" or type(out.job) ~= "string" then
		return out
	end
	local want = string.lower(string.match(out.job, "^%s*(.-)%s*$") or "")
	local by_name: string? = nil
	for _, j in (if snap ~= nil and type(snap.jobs) == "table" then snap.jobs else {}) :: { any } do
		if j.id == out.job then
			return out
		elseif by_name == nil and type(j.name) == "string" and string.lower(j.name) == want then
			by_name = tostring(j.id)
		end
	end
	if by_name ~= nil then
		out.job = by_name
	end
	return out
end

-- An event phrase schedule.parse_event read ("after nightly-tests fails") as a job's `on`, naming the job it follows
-- by the name typed (the host resolves it to the job's id).
function commands.event_on(parsed: any): { [string]: any }
	local on = table.clone(parsed.on)
	if type(parsed.job_name) == "string" then
		on.job = parsed.job_name
	end
	return on
end

-- What "Change a job…" offers for `job`: `what` is the job_edit field, or "form" for the manager. The result
-- notification items need a host that knows the setting. An event job's trigger is changed in the Edit form.
function commands.change_items(job: any): { PickItem }
	local items: { PickItem } = {
		{ label = if job.enabled then "Pause" else "Resume", what = "enabled", icon = if job.enabled then "pause" else "play" },
		{ label = "Rename", what = "name", detail = tostring(job.label) },
		if job.on ~= nil
			then { label = "Change trigger", what = "form", detail = tostring(job.when) }
			else { label = "Change schedule", what = "when", detail = tostring(job.when) },
		{ label = "Change role", what = "role", detail = (if type(job.profile) == "string" then job.profile .. " " else "") .. "@" .. tostring(job.role) },
		{ label = "Allow quiet results", what = "quiet_on", detail = "A run with nothing to report ends silently" },
		{ label = "Don't allow quiet results", what = "quiet_off", detail = "Every run reports" },
	}
	if commands.host_runs(job.host, commands.NOTIFY_RESULTS_SINCE) then
		items[#items + 1] = { label = "Notify me of results", what = "notify_on", detail = "A finished run sends its summary as a notification, unless it ended quietly" }
		items[#items + 1] = { label = "Don't notify me of results", what = "notify_off", detail = "Only failures and runs that need you notify you" }
	end
	items[#items + 1] = { label = "Something else…", what = "form", detail = "Approval, prompt, folder, Only when and more, in the manager" }
	return items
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
	elseif changes.profile ~= nil then
		return label .. " now uses @" .. tostring(changes.role) .. " in omp profile " .. tostring(changes.profile)
	elseif changes.role ~= nil then
		return label .. " now uses @" .. tostring(changes.role)
	elseif changes.quiet_ok == true then
		return label .. " may end quietly"
	elseif changes.notify_results == true then
		return label .. " will notify you of results"
	elseif changes.notify_results == false then
		return label .. " no longer notifies you of results"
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
			commands.open_manager_on(c, job.host, reply.args :: { string })
		else
			refused(c, reply, label)
		end
	end)
end

local PROMPTS: { [string]: { placeholder: string, icon: string } } = {
	name = { placeholder = "New name", icon = "pencil" },
	when = { placeholder = "When: weekdays 9am, every 2h, 0 9 * * 1-5…", icon = "timer" },
	role = { placeholder = "Role: @default, @smol… (an omp profile first: work @smol)", icon = "sparkles" },
}

local function change_field(cx: WindowCx, job: any, choice: any)
	local what = tostring(choice.what)
	if what == "form" then
		commands.open_manager_on(cx, job.host, edit_args(job, "{}"))
	elseif what == "enabled" then
		commands.send_edit(cx, job, { enabled = not job.enabled })
	elseif what == "quiet_on" or what == "quiet_off" then
		commands.send_edit(cx, job, { quiet_ok = what == "quiet_on" })
	elseif what == "notify_on" or what == "notify_off" then
		commands.send_edit(cx, job, { notify_results = what == "notify_on" })
	else
		local p = PROMPTS[what]
		local profile = if type(job.profile) == "string" then job.profile else "default"
		local value = if what == "name"
			then tostring(job.label)
			elseif what == "role" then (if profile ~= "default" then profile .. " " else "") .. "@" .. tostring(job.role)
			else tostring(job.when)
		cx:prompt({ value = value, placeholder = p.placeholder, icon = p.icon, action = "save" }):next(function(text, _err, cx3)
			if type(text) ~= "string" or cx3 == nil then
				return
			end
			local v = text:match("^%s*(.-)%s*$") or ""
			if what == "role" then
				-- "work @smol": the omp profile, then the role
				local p2, r2 = v:match("^(%S+)%s+@?(%S+)$")
				if p2 ~= nil and r2 ~= nil and p2:sub(1, 1) ~= "@" then
					if p2 == profile and r2 == job.role then
						return
					end
					commands.send_edit(cx3, job, { profile = p2, role = r2 })
					return
				end
				v = (string.gsub(v, "^@", ""))
			end
			if v == "" or v == value or (what == "role" and v == job.role) then
				return
			end
			-- an event phrase ("when npm test fails") turns the job into an event job: the Edit form shows the trigger
			if what == "when" and schedule.parse_event(v) ~= nil then
				local ok, version = commands.host_runs(job.host, commands.ON_EVENT_SINCE)
				if not ok then
					cx3:toast("error", tostring(job.label), commands.no_event_text(tostring(job.host_name or "That host"), version))
					return
				end
				commands.open_manager_on(cx3, job.host, edit_args(job, tern.json.encode({ when = v })))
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

-- Open a job…, Pause or resume a job… --------------------------------------------------------------------

local function no_jobs(cx: WindowCx)
	cx:toast("info", "No jobs yet", "Open the manager to add one.")
end

local function open_job(cx: WindowCx)
	local items = all_job_items()
	if #items == 0 then
		return no_jobs(cx)
	end
	cx:pick({ items = items, placeholder = "Open which job?", icon = "open", action = "open" }):next(function(job, _err, cx2)
		if job == nil or cx2 == nil then
			return
		end
		-- A job that can't be read has no details; the list shows it under Needs fixing.
		commands.open_manager_on(cx2, job.host, if job.invalid == true then { "list", "" } else { "job", "", tostring(job.job_id) })
	end)
end

-- Items for "Pause or resume a job…": the job pickers' items, each saying what picking it does.
function commands.pause_items(): { PickItem }
	local items = all_job_items()
	for _, it in items do
		if it.invalid == true then
			it.detail = "Needs fixing in the manager"
		else
			it.detail = (if it.enabled then "Pause · " else "Resume · ") .. tostring(it.when)
			it.icon = if it.enabled then "pause" else "play"
		end
	end
	return items
end

local function pause_or_resume_job(cx: WindowCx)
	local items = commands.pause_items()
	if #items == 0 then
		return no_jobs(cx)
	end
	cx:pick({ items = items, placeholder = "Pause or resume which job?", icon = "pause", action = "choose" }):next(
		function(job, _err, cx2)
			if job == nil or cx2 == nil then
				return
			end
			if job.invalid == true then
				cx2:toast("info", tostring(job.label) .. " needs fixing", "Open the manager to fix it.")
				return
			end
			commands.send_edit(cx2, job, { enabled = not job.enabled })
		end
	)
end

-- Recent runs…, Stop a run… ------------------------------------------------------------------------------

local RUN_ICON: { [string]: string } = {
	needs_input = "bell",
	running = "play",
	finished = "check",
	failed = "x-circle",
	timed_out = "x-circle",
	blocked = "x-circle",
}

-- "16:00", or with the weekday when it isn't within a day.
local function clock_text(at: any, now: number): string?
	local t = tonumber(at)
	if t == nil then
		return nil
	end
	local ok, text = pcall(timefmt.date, if math.abs(now - t) < 86400 then "%H:%M" else "%a %H:%M", t)
	return if ok and type(text) == "string" then text else nil
end

-- Items for the run pickers: each host's runs in flight, then (with `ended`) its recent ended runs, newest first as
-- the snapshot lists them. Grouped by host when there are several, else as in progress and recent.
function commands.run_items_for(hosts: { HostSnap }, ended: boolean, now: number): { PickItem }
	local grouped = #hosts > 1
	local items: { PickItem } = {}
	local function add(h: HostSnap, r: any, live: boolean)
		if type(r) ~= "table" or type(r.run_id) ~= "string" then
			return
		end
		local state = tostring(r.state)
		local word = states.look(states.run_kind(r)).word
		local at = clock_text(if live then (r.since or r.started) else r.ended, now)
		items[#items + 1] = {
			label = tostring(r.job_name or "Deleted job"),
			detail = if at == nil then word elseif live then word .. " since " .. at else word .. " · " .. at,
			group = if grouped then h.name elseif live then "In progress" else "Recent",
			icon = RUN_ICON[state] or "clock",
			run_id = r.run_id,
			host = h.target,
		}
	end
	for _, h in hosts do
		for _, r in list_of(h.snap, "inflight") do
			add(h, r, true)
		end
		if ended then
			for _, r in list_of(h.snap, "recent") do
				add(h, r, false)
			end
		end
	end
	return items
end

-- Opens the picked run the way the widget card's Open does.
local function recent_runs(cx: WindowCx)
	local items = commands.run_items_for(commands.ok_hosts(), true, os.time())
	if #items == 0 then
		cx:toast("info", "No runs yet", "A job's runs show here once it has run.")
		return
	end
	cx:pick({ items = items, placeholder = "Open which run?", icon = "history", action = "open" }):next(function(run, _err, cx2)
		if run == nil or cx2 == nil then
			return
		end
		local label = tostring(run.label)
		link.send(cx2, run.host, "open_run", { run_id = run.run_id }, function(reply, rcx)
			refused(rcx or cx2, reply, label)
		end)
	end)
end

-- The confirmation "Stop a run…" asks, worded as the manager's.
function commands.stop_confirm_items(): { PickItem }
	return {
		{ label = "Stop run", detail = "Closes the run's terminal. Its record stays, and Open run can resume the session.", icon = "stop", stop = true },
		{ label = "Keep it running", icon = "play", stop = false },
	}
end

local function stop_a_run(cx: WindowCx)
	local items = commands.run_items_for(commands.ok_hosts(), false, os.time())
	if #items == 0 then
		cx:toast("info", "Nothing is running")
		return
	end
	cx:pick({ items = items, placeholder = "Stop which run?", icon = "stop", action = "choose" }):next(function(run, _err, cx2)
		if run == nil or cx2 == nil then
			return
		end
		local name = tostring(run.label)
		cx2:pick({ items = commands.stop_confirm_items(), placeholder = "Stop " .. name .. "?", icon = "stop", action = "choose" }):next(
			function(choice, _err2, cx3)
				if choice == nil or cx3 == nil or choice.stop ~= true then
					return
				end
				link.send(cx3, run.host, "stop_run", { run_id = run.run_id }, function(reply, rcx)
					local c = rcx or cx3
					if reply.ok == true then
						c:toast("success", "Stopped " .. name)
					else
						c:toast("error", "Couldn't stop " .. name, tostring(reply.error or "It may have just finished."))
					end
				end)
			end
		)
	end)
end

-- Quick add… ---------------------------------------------------------------------------------------------

local QUICK_EXAMPLE = "weekdays 9am: review open PRs"
local QUICK_SEND_MS = 15000

local function trim(s: string): string
	return string.match(s, "^%s*(.-)%s*$") or ""
end

-- Splits a Quick add line, "<when>: <what to do>", at the first colon followed by a space (so "9:30: …" keeps its
-- time), else at the first colon not followed by a digit. Returns when and prompt, or nil and why; nil and nil for
-- a blank line. When is a schedule or an event phrase ("when npm test fails"); for an event, the third value is the
-- job's `on` (commands.event_on).
function commands.parse_quick(text: string, now: number): (string?, string?, { [string]: any }?)
	local line = trim(text)
	if line == "" then
		return nil, nil, nil
	end
	local when, prompt = string.match(line, "^(.-):%s+(.+)$")
	if when == nil then
		when, prompt = string.match(line, "^(.-):(%D.*)$")
	end
	if when == nil and string.sub(line, -1) == ":" then
		when, prompt = string.sub(line, 1, -2), ""
	end
	if when == nil or prompt == nil then
		return nil, "Write when it runs, a colon, then what the agent should do: " .. QUICK_EXAMPLE .. ".", nil
	end
	when, prompt = trim(when), trim(prompt :: string) -- non-nil after the check above; the solver loses it
	if when == "" then
		return nil, "When should it run? Put it before the colon: " .. QUICK_EXAMPLE .. ".", nil
	elseif prompt == "" then
		return nil, "Write what the agent should do after the colon: " .. QUICK_EXAMPLE .. ".", nil
	end
	local event, event_hint = schedule.parse_event(when)
	if event ~= nil then
		return when, prompt, commands.event_on(event)
	elseif event_hint ~= nil then
		return nil, event_hint, nil
	end
	local spec, hint = schedule.parse(when, now)
	if spec == nil then
		return nil, tostring(hint or ("Couldn't read “" .. when .. "”.")), nil
	end
	return when, prompt, nil
end

-- A folder short enough for a toast line: its last part alone when the whole path is long.
local function short_folder(folder: string): string
	if #folder <= 24 then
		return folder
	end
	return "…/" .. (string.match(folder, "([^/]+)/*$") or folder)
end

-- Quick add's answer as a toast that fits one line: "Added <name> · <approval>", then when it next runs and where
-- (with the host when it isn't this machine). A Hands-off job leads with what Hands-off means, the warning every
-- Hands-off job shows, and is a warning toast so it stays long enough to read. An event job says its trigger
-- ("When `npm test` fails in ~/app"), which names the folder; `name_of` names the job it follows.
function commands.added_toast(reply: any, host_name: string?, name_of: ((string) -> string?)?): (ToastLevel, string, string)
	local approval: string? = if type(reply.approval) == "string" then reply.approval else nil
	local title = "Added " .. tostring(reply.name) .. (if approval ~= nil then " · " .. approval else "")
	local hands_off = approval == const.APPROVAL_LABEL.yolo
	local event = type(reply.on) == "table"
	local when = if event
		then trigger_text.describe(reply.on, name_of or commands.name_of(nil), short_folder(tostring(reply.folder or "")))
		else tostring(reply.when or "")
	local parts: { string } = {}
	if hands_off then
		table.insert(parts, "Runs commands and edits files as you")
	else
		table.insert(parts, when)
	end
	if not event and type(reply.next_at) == "number" then
		table.insert(parts, "next " .. tostring(reply.next))
	elseif hands_off then
		table.insert(parts, when)
	end
	if not event then
		table.insert(parts, "in " .. short_folder(tostring(reply.folder or "")) .. (if host_name ~= nil then " on " .. host_name else ""))
	elseif host_name ~= nil then
		table.insert(parts, "on " .. host_name)
	end
	return if hands_off then "warning" else "success", title, table.concat(parts, " · ")
end

-- One line, `weekdays 9am: review open PRs`, saved at once as a job in the focused pane's folder on its host, with
-- Carly's job_add defaults (its name from the prompt, @default, the default approval and limits).
local function quick_add(cx: WindowCx)
	local host, host_name, cwd = commands.focused_target(cx)
	if cwd == "" then
		cx:toast("error", "Couldn't add a job", "Focus a terminal in the job's folder, then try again.")
		return
	end
	local folder_name = string.match(cwd, "([^/]+)/*$") or cwd
	-- The approval new jobs get on that host, so the field says up front when the job will be Hands-off.
	local snap = wsnap.get(host)
	local approval = if snap ~= nil then const.APPROVAL_LABEL[tostring(snap.approval)] else nil
	local placeholder = QUICK_EXAMPLE .. " · runs in " .. folder_name .. (if approval ~= nil then ", " .. approval else "")
	cx:prompt({ placeholder = placeholder, icon = "plus", action = "add" }):next(
		function(text, _err, cx2)
			if type(text) ~= "string" or cx2 == nil then
				return
			end
			local when, prompt_or_why, on = commands.parse_quick(text, os.time())
			if when == nil then
				if prompt_or_why ~= nil then
					cx2:toast("error", "Couldn't add the job", prompt_or_why)
				end
				return
			end
			if on ~= nil then
				local ok, version = commands.host_runs(host, commands.ON_EVENT_SINCE)
				if not ok then
					cx2:toast("error", "Couldn't add the job", commands.no_event_text(host_name, version))
					return
				end
			end
			local payload = { when = if on ~= nil then "" else when, prompt = prompt_or_why, folder = cwd, on = on }
			link.send(cx2, host, "quick_create", payload, function(reply, rcx)
				local c = rcx or cx2
				if reply.code == "timeout" then
					c:toast("error", "Couldn't add the job", "Agent Scheduler didn't answer in time. The job may still have been added; check the manager.")
				elseif reply.ok ~= true then
					c:toast("error", "Couldn't add the job", tostring(reply.error or "Agent Scheduler couldn't create the job."))
				else
					c:toast(commands.added_toast(reply, if host ~= "local" then host_name else nil, commands.name_of((wsnap.get(host)))))
				end
			end, { timeout_ms = QUICK_SEND_MS })
		end
	)
end

-- New job from this pane's command… ---------------------------------------------------------------------

local PATTERN_MAX = 200 -- bytes, as validate.luau takes on.pattern

-- The New job form's fields for a job that runs when `pane`'s last command (Tern's PaneInfo.last) finishes again:
-- its first line as the pattern, on a failure when it last failed, else on any finish. Nil and why without one.
function commands.command_job_fields(pane: PaneInfo?): ({ [string]: any }?, string?)
	local last = if pane ~= nil then pane.last else nil
	local line = if last ~= nil and type(last.line) == "string" then last.line else ""
	line = trim((string.gsub(string.match(line, "^%s*([^\n]*)") or "", "%c", " ")))
	if line == "" then
		return nil, "Run a command in this pane, then try again."
	end
	if #line > PATTERN_MAX then
		local n = PATTERN_MAX
		while n > 0 and (string.byte(line, n + 1) :: number) >= 0x80 and (string.byte(line, n + 1) :: number) < 0xC0 do
			n -= 1 -- not inside a UTF-8 character
		end
		line = trim(string.sub(line, 1, n))
	end
	local failed = last ~= nil and last.status ~= 0
	return { on = { event = "command", pattern = line, outcome = if failed then "failed" else "any", scope = "folder" } }, nil
end

-- Opens the New job form on the focused pane's host, in its folder, as an event job on the pane's last command.
local function new_job_from_command(cx: WindowCx)
	local host, host_name, _ = commands.focused_target(cx)
	local ok, pane = pcall(function(): PaneInfo?
		local target = cx.session:focused()
		return if target ~= nil then cx.session:pane(target) else nil
	end)
	local fields, why = commands.command_job_fields(if ok then pane else nil)
	if fields == nil then
		cx:toast("info", "No command in this pane yet", why)
		return
	end
	local runs, version = commands.host_runs(host, commands.ON_EVENT_SINCE)
	if not runs then
		cx:toast("error", "Couldn't start the job", commands.no_event_text(host_name, version))
		return
	end
	local cwd = if ok and pane ~= nil and type(pane.cwd) == "string" then pane.cwd else ""
	commands.open_manager_on(cx, host, { "new", cwd, "", tern.json.encode(fields) })
end

-- Manager keys -------------------------------------------------------------------------------------------

-- The keys in effect for the manager's key commands, as lib/mgr_keys.luau's K.set_bound reads them (JSON).
function commands.bound_keys(cx: WindowCx): string
	local now = os.time()
	local out: { [string]: string } = {}
	for _, c in K.COMMANDS do
		out[c.id] = status.chord(cx, "plugin." .. const.PLUGIN_ID .. "." .. c.id, now) or ""
	end
	return tern.json.encode(out)
end

-- Tells manager pane `pane` (default: the focused pane) which keys are in effect, so its keycaps and help name them.
-- Anything else is left alone.
function commands.send_keys(cx: WindowCx, pane: number?)
	local ok, err = pcall(function()
		local target = pane or cx.session:focused()
		if target == nil then
			return
		end
		local info = cx.session:pane(target)
		if info == nil or info.block ~= const.MANAGER_KIND then
			return
		end
		cx.session:event(target, { ev = "action", id = K.EVENT_ID, act = K.ACT_BOUND, value = commands.bound_keys(cx) })
	end)
	if not ok then
		tern.log.debug("tern-agent-scheduler: manager keys not sent", err)
	end
end

-- Sends command `id`'s key to the focused manager (the command only runs while one has focus).
local function manager_key(id: string): (WindowCx) -> ()
	return function(cx: WindowCx)
		local ok, err = pcall(function()
			local pane = cx.session:focused()
			if pane ~= nil then
				cx.session:event(pane, { ev = "action", id = K.EVENT_ID, act = K.ACT_KEY, value = id })
			end
		end)
		if not ok then
			tern.log.warn("tern-agent-scheduler: manager key " .. id, err)
		end
	end
end

local function register_manager_keys()
	for _, c in K.COMMANDS do
		tern.command({
			id = c.id,
			title = c.title,
			description = c.description,
			icon = c.icon,
			group = K.GROUP,
			block = const.MANAGER_KIND,
			keys = { c.chord },
			run = manager_key(c.id),
		})
	end
	local okf, ferr = pcall(function()
		tern.on("focus", function(ev: FocusEvent, cx: WindowCx)
			commands.send_keys(cx, ev.pane)
		end)
	end)
	local oks, serr = pcall(function()
		tern.on("settings_changed", function(_ev: SettingsChangedEvent, cx: WindowCx)
			status.forget_chords()
			commands.send_keys(cx, nil)
		end)
	end)
	if not okf or not oks then
		tern.log.debug("tern-agent-scheduler: manager keys not followed", ferr, serr)
	end
	-- A manager focused before this window half (re)loaded.
	tern.timer(0, function(cx: WindowCx?)
		if cx ~= nil then
			commands.send_keys(cx, nil)
		end
	end)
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
		id = "new-job-from-command",
		title = "New job from this pane's command…",
		description = "Start a job that runs when the focused pane's last command finishes again",
		icon = "terminal",
		group = GROUP,
		run = new_job_from_command,
	})
	tern.command({
		id = "change-job",
		title = "Change a job…",
		description = "Pause, resume, rename or reschedule a job, or change its role, quiet results or result notifications",
		icon = "pencil",
		group = GROUP,
		run = change_job,
	})
	tern.command({
		id = "recent-runs",
		title = "Recent runs…",
		description = "Pick a recent or running run and open it",
		icon = "history",
		group = GROUP,
		run = recent_runs,
	})
	tern.command({
		id = "open-job",
		title = "Open a job…",
		description = "Pick a job and open it in the manager",
		icon = "open",
		group = GROUP,
		run = open_job,
	})
	tern.command({
		id = "pause-job",
		title = "Pause or resume a job…",
		description = "Pick a job to pause, or a paused one to resume",
		icon = "pause",
		group = GROUP,
		run = pause_or_resume_job,
	})
	tern.command({
		id = "stop-run",
		title = "Stop a run…",
		description = "Pick a run in progress and stop it",
		icon = "stop",
		group = GROUP,
		run = stop_a_run,
	})
	tern.command({
		id = "quick-add",
		title = "Quick add…",
		description = "Add a job from one line, like “weekdays 9am: review open PRs” or “when npm test fails: find the cause”, in the focused pane's folder",
		icon = "plus",
		group = GROUP,
		run = quick_add,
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
	register_manager_keys()
	-- A button on the widget's hover card, while this window draws the widget itself (this machine's).
	local okw, werr = pcall(function()
		tern.on("widget_action", function(ev: WidgetActionEvent, cx: WindowCx): boolean
			local kind, payload = status.card_intent(ev)
			if kind == nil or payload == nil then
				return false
			end
			if kind == "arm_run" then
				-- The first click on Run now: this window's card asks "Run now?" until a second click or ARM_S.
				status.arm_run(payload.job_id, os.time())
				status.recompute(os.time())
				pcall(tern.chrome.refresh)
				return true
			elseif kind == "run_now" then
				status.disarm()
			end
			link.send(cx, "local", kind, payload, function(reply, rcx)
				refused(rcx or cx, reply, "Agent Scheduler")
			end)
			return true
		end)
	end)
	if not okw then
		tern.log.debug("tern-agent-scheduler: no widget_action event", werr)
	end

	-- This plugin's links (widget card rows, Carly's and script replies) and job files (lib/routes.luau).
	routes.register({ open_manager_on = commands.open_manager_on, current_host = current_host })
end

return commands
