--!strict
local timefmt = require("./timefmt")
-- Window half: Carly exports (list, add, run, pause, check and change jobs) and the request context. Every export acts
-- on the attached hosts that run Agent Scheduler, through requests to their host halves (lib/link.luau); the host does
-- the work and answers with the real outcome. This half only pre-validates, picks the host and relays.

local commands = require("./commands")
local conditions = require("./conditions")
local deeplink = require("./deeplink")
local link = require("./link")
local schedule = require("./schedule")
local status = require("./status")
local wsnap = require("./wsnap")

local carly = {}

type HostSnap = commands.HostSnap

local SPEC_MAX = 1024
-- Tern caps each plugin's request context at 400 characters.
local CONTEXT_MAX = 400
-- Hosts are refreshed first (link's 5 s per request, in parallel), then asked.
local WAIT_MS = 20000
local ADD_SEND_MS = 15000
local ADD_WAIT_MS = 30000
local CHECK_SEND_MS = 38000
local CHECK_WAIT_MS = 50000
local MIN_PREFIX = 3

-- Tern rejects an export whose sig or doc exceeds 1024 bytes, which would abort registration.
local function fit(s: string, max: number?): string
	local cap = max or SPEC_MAX
	if #s <= cap then
		return s
	end
	local stop = cap - 3 -- room for "…"
	while stop > 0 do
		local b = string.byte(s, stop + 1)
		if b < 0x80 or b >= 0xC0 then
			break
		end
		stop -= 1
	end
	return string.sub(s, 1, stop) .. "…"
end
carly.fit = fit

local function str(v: any): string?
	if type(v) == "string" then
		local t = string.gsub(v, "^%s+", "")
		t = string.gsub(t, "%s+$", "")
		return t
	end
	return nil
end

-- Exports receive positional args followed by a fresh cx and the call; split them robustly.
local function split_args(...: any): ({ any }, WindowCx, ExportCall)
	local n = select("#", ...)
	local args: { any } = {}
	for i = 1, n - 2 do
		args[i] = (select(i, ...))
	end
	return args, (select(n - 1, ...)) :: any, (select(n, ...)) :: any
end

-- Carly sometimes passes one table of named fields instead of positional arguments: map it onto `names`.
local function named_args(a: { any }, names: { string }): ({ any }, { [string]: any }?)
	local t: any = a[1]
	if a[2] == nil and type(t) == "table" and next(t) ~= nil and t[1] == nil then
		local out: { any } = {}
		for i, k in names do
			out[i] = t[k]
		end
		return out, t
	end
	return a, nil
end

-- An export's answer. Once an export has started, its request is always sent; Carly closing (or the call being
-- cancelled) only drops the answer.
local function late_fail(call: ExportCall, message: string)
	if not call.cancelled then
		call.fail(call, message)
	end
end

local function late_reply(call: ExportCall, value: any)
	if not call.cancelled then
		call.reply(call, value)
	end
end

local function fail(call: ExportCall, message: string): ExportWait
	late_fail(call, message)
	return call:wait(1000)
end

-- Why a named host can't be used.
local function host_problem(h: any): string
	local name = tostring(h.name)
	if h.state == "outdated" then
		return "Update Agent Scheduler on " .. name .. "."
	elseif h.state == "no_plugin" then
		return "Agent Scheduler isn't running on " .. name .. "."
	elseif h.state == "unreachable" then
		return name .. " isn't connected."
	end
	return "Agent Scheduler on " .. name .. " didn't answer. Try again in a moment."
end

local function host_names(): string
	local names: { string } = {}
	for _, h in wsnap.hosts() do
		table.insert(names, tostring(h.name))
	end
	return table.concat(names, ", ")
end

-- The attached host named `name` (case-insensitive; "local" or "this machine" for this one), or nil and why.
function carly.find_host(name: string): (any?, string?)
	local want = string.lower(name)
	for _, h in wsnap.hosts() do
		if string.lower(tostring(h.name)) == want or (h.kind == "local" and (want == "local" or want == "this machine")) then
			return h, nil
		end
	end
	return nil, string.format("No attached host named “%s”. Hosts: %s", name, host_names())
end

-- Refreshes every attached host, then runs `fn(cx, hosts)` with the ones Carly can use: the host named `host_name`,
-- or every host that runs Agent Scheduler. A failure fails the call, so it never waits out its timeout.
local function with_hosts(cx: WindowCx, call: ExportCall, host_name: string?, fn: (WindowCx, { HostSnap }) -> ())
	link.later(function(tcx: WindowCx?)
		wsnap.sync_all(tcx or cx, function(_changed: boolean, rcx: WindowCx?)
			local hosts = commands.ok_hosts()
			if host_name ~= nil then
				local h, err = carly.find_host(host_name)
				if h == nil then
					late_fail(call, tostring(err))
					return
				end
				local only: { HostSnap } = {}
				for _, hs in hosts do
					if hs.target == h.id then
						table.insert(only, hs)
					end
				end
				if #only == 0 then
					late_fail(call, host_problem(h))
					return
				end
				hosts = only
			end
			if #hosts == 0 then
				late_fail(call, link.message("no_plugin", rcx or tcx or cx, "local"))
				return
			end
			local ok, err = pcall(fn, rcx or tcx or cx, hosts)
			if not ok then
				tern.log.warn("tern-agent-scheduler: Carly export", err)
				late_fail(call, "Agent Scheduler couldn't do that.")
			end
		end)
	end)
end

local function jobs_of(h: HostSnap): { any }
	local v = h.snap.jobs
	return if type(v) == "table" then v :: any else {}
end

local function inflight_of(h: HostSnap): { any }
	local v = h.snap.inflight
	return if type(v) == "table" then v :: any else {}
end

-- A link to job or run `id` on `h` (deeplink), naming the host: Carly's panel is no pane, so a link without one would
-- go to the window's current host, which may be another machine. It opens, never runs.
local function link_on(kind: string, id: any, h: HostSnap): string?
	return deeplink.build(kind, tostring(id), h.name) or (if h.kind == "local" then deeplink.build(kind, tostring(id)) else nil)
end

-- Spend caps and untrusted projects (0.16): an older Agent Scheduler would drop them and run the job unrestricted.
local RESTRICT_SINCE = 16000 -- 0.16.0
local function knows_restrictions(h: HostSnap): boolean
	local info = wsnap.host(h.target)
	local a, b, c = string.match(tostring(if info ~= nil then info.version else ""), "(%d+)%.(%d+)%.(%d+)")
	return a ~= nil and (tonumber(a) :: number) * 1000000 + (tonumber(b) :: number) * 1000 + (tonumber(c) :: number) >= RESTRICT_SINCE
end

-- The job named `name` on `hosts` (case-insensitive exact, then a unique prefix when `name` has at least MIN_PREFIX
-- characters), with its host; or nil and an error naming the candidates.
function carly.find_job(hosts: { HostSnap }, name: string): (any?, HostSnap?, string?)
	local want = string.lower(name)
	local exact: { { any } } = {}
	local prefix: { { any } } = {}
	local names: { string } = {}
	for _, h in hosts do
		for _, j in jobs_of(h) do
			local n = string.lower(tostring(j.name))
			table.insert(names, tostring(j.name))
			if n == want then
				table.insert(exact, { j, h })
			elseif #want >= MIN_PREFIX and string.sub(n, 1, #want) == want then
				table.insert(prefix, { j, h })
			end
		end
	end
	if #names == 0 then
		return nil, nil, "There are no scheduled jobs yet."
	end
	local hits = if #exact > 0 then exact else prefix
	if #hits == 1 then
		return hits[1][1], hits[1][2], nil
	end
	if #hits == 0 then
		return nil, nil, string.format("No job named “%s”. Jobs: %s", name, table.concat(names, ", "))
	end
	local list: { string } = {}
	local on: { [string]: boolean } = {}
	local several = false
	for _, hit in hits do
		local host_name = (hit[2] :: HostSnap).name
		table.insert(list, tostring(hit[1].name) .. if #hosts > 1 then " (" .. host_name .. ")" else "")
		several = several or (next(on) ~= nil and not on[host_name])
		on[host_name] = true
	end
	local tail = if several then " Pass host to pick one." else ""
	return nil, nil, string.format("“%s” is ambiguous. Matches: %s.%s", name, table.concat(list, ", "), tail)
end

local function job_state(j: any): string
	if j.invalid ~= nil or j.paused_reason == "blocked" or j.paused_reason == "failures" or j.paused_reason == "conditions" then
		return "needs fixing"
	elseif j.enabled == true then
		return "active"
	end
	return "paused"
end

local function next_text(at: any, j: any, paused_all: boolean): string
	if j.enabled ~= true then
		return "paused"
	elseif paused_all then
		return "all jobs paused"
	elseif type(at) == "number" then
		return timefmt.stamp(at)
	end
	return "manual only"
end

local function last_text(j: any, inflight: { any }): string
	for _, r in inflight do
		if r.job_id == j.id then
			return if r.state == "needs_input" then "running: needs you" else "running"
		end
	end
	local last = j.last
	if type(last) ~= "table" then
		return "never run"
	end
	local text = tostring(last.state)
	if type(last.summary) == "string" and last.summary ~= "" then
		text ..= ": " .. last.summary
	end
	return text
end

-- Every job on `hosts`, as jobs_list rows.
function carly.list_rows(hosts: { HostSnap }): { any }
	local out: { any } = {}
	for _, h in hosts do
		local paused_all = h.snap.paused_all == true
		local inflight = inflight_of(h)
		for _, j in jobs_of(h) do
			table.insert(out, {
				name = tostring(j.name),
				host = h.name,
				when = tostring(j.when),
				only_when = tostring(j.only_when or "always"),
				next = next_text(j.next_run, j, paused_all),
				role = "@" .. tostring(j.role),
				folder = tostring(j.folder),
				state = job_state(j),
				last = last_text(j, inflight),
				link = link_on("job", j.id, h),
			})
		end
	end
	return out
end

-- Strips the transport fields from a host's reply before Carly sees it.
local function clean(reply: { [string]: any }): { [string]: any }
	reply.rev = nil
	reply.format = nil
	reply.code = nil
	return reply
end

-- The first problem with an only_when table, or nil.
local function only_when_problem(only_when: any): string?
	local input, ierr = conditions.from_fields(only_when)
	if input == nil then
		return tostring(ierr)
	end
	local list, cerrs = conditions.build(input)
	if list == nil then
		for _, k in { "branch", "folders", "days", "hours", "limits" } do
			if cerrs ~= nil and cerrs[k] ~= nil then
				return cerrs[k]
			end
		end
		return "Those conditions can't be used."
	end
	return nil
end

-- `on`, Carly's event trigger: the host checks its fields (validate.luau).
local ON_TYPE_TEXT = "on must be a table of fields, like {event=\"command\", pattern=\"npm test\", outcome=\"failed\"}."
local BOTH_TEXT = "A job runs on a schedule (when) or on an event (on), not both. Pass one."

local ADD_DOC =
	"Creates an omp agent job, live at once: confirm with the user first, or pass draft=true to open the New job form filled in for the user to save. Positional or named args. The agent gets only `prompt`, runs unattended in `folder`, works alone and ends with a summary. `when`: `weekdays 9am`, `every 2h` (min 5m), `in 30m`, `2026-10-14 15:00`, `manual`, or cron `0 9 * * 1-5`. Or `on` instead, to run on an event: {event=\"command\", pattern=\"npm test\", outcome=\"failed\"}, {event=\"job\", job=\"nightly\"}, {event=\"agent_done\"}, {event=\"agent_needs_you\"}; scope=\"anywhere\": any folder. `folder`: default the focused pane's. `host`: an attached host's name. `role`: e.g. `@smol`. Approval: the user's default. `quiet_ok=true`: nothing to report ends silently. `notify_results=true`: notifies results. `max_cost`: stops a run after about $X. `untrusted_project=true`: omp ignores the folder's config and code. `session`: Tern session for its runs. `only_when` e.g. {new_commits=true, branch=\"main\"}, {ask=\"Only if PRs are open\"}."
carly.ADD_DOC = ADD_DOC

local EDIT_DOC =
	"Changes one job. `name` is matched like job_run. `changes` fields: name, when and on (as in job_add; one replaces the other, on=false goes back to `when`), role, profile (an omp profile name), session (\"\": the one in Settings), quiet_ok, notify_results, paused (true or false) apply at once, as do a lower or new max_cost and untrusted_project=true. prompt, folder, approval (\"Hands-off\", \"Ask before commands\", \"Ask for everything\"), only_when (as in job_add), max_runtime_s, catch_up (\"within\", \"always\", \"skip\"), a higher max_cost, max_cost=false (no cap) and untrusted_project=false need the user: the manager opens with the change filled in and nothing is saved until they save. Confirm with the user first. Returns what happened and the job's link. `host`: an attached host's name, needed only when two hosts have a job of that name."
carly.EDIT_DOC = EDIT_DOC

-- Carly gets the request context with every request, but reads export docs only through help(), whose
-- output she can lose. So the routing rule and the call shape live here, after the status line.
local GUIDE =
	"For omp agent work in a folder (recurring, or over 3 min), use await(plugins[\"tern-agent-scheduler\"].job_add{prompt=\"...\", when=\"weekdays 9am\", folder=\"~/app\"}), not tern.carly.schedule. Jobs go live at once: confirm first, or pass draft=true. To act when a command fails or an agent or job ends, pass on={...}, not a watch."
carly.GUIDE = GUIDE

-- The request context: the status line (or nothing) followed by GUIDE, at most CONTEXT_MAX bytes.
function carly.context_text(line: string?): string
	if line == nil or line == "" then
		return GUIDE
	end
	return fit(line, CONTEXT_MAX - #GUIDE - 1) .. " " .. GUIDE
end

function carly.jobs_list(...: any): any
	local a, cx, call = split_args(...)
	a = named_args(a, { "host" })
	with_hosts(cx, call, str(a[1]), function(_tcx, hosts)
		late_reply(call, (tern :: any).json.array(carly.list_rows(hosts)))
	end)
	return call:wait(WAIT_MS)
end

carly.DRAFT_TEXT = "Opened the New job form, filled in. Nothing is saved until the user saves it there."

function carly.job_add(...: any): any
	local a, cx, call = split_args(...)
	a = named_args(a, { "name", "prompt", "when", "folder", "role", "only_when", "quiet_ok", "host", "max_cost", "untrusted_project", "draft", "notify_results", "on", "profile", "session" })
	local name = str(a[1]) or ""
	local prompt = a[2]
	local when = str(a[3])
	local folder = str(a[4]) or ""
	local role = str(a[5]) or ""
	local only_when: any = a[6]
	local quiet_ok: any = a[7]
	local host_name = str(a[8])
	if host_name == "" then
		host_name = nil
	end
	local max_cost: any = a[9]
	local untrusted: any = a[10]
	local draft: any = a[11]
	local notify_results: any = a[12]
	local on: any = a[13]
	local profile = str(a[14])
	if a[14] ~= nil and type(a[14]) ~= "string" then
		return fail(call, "profile must be text.")
	end
	local session = str(a[15])
	if a[15] ~= nil and type(a[15]) ~= "string" then
		return fail(call, "session must be text.")
	end
	if only_when ~= nil and type(only_when) ~= "table" then
		return fail(call, "only_when must be a table of fields.")
	end
	if on ~= nil and type(on) ~= "table" then
		return fail(call, ON_TYPE_TEXT)
	end
	if quiet_ok ~= nil and type(quiet_ok) ~= "boolean" then
		return fail(call, "quiet_ok must be true or false.")
	end
	if notify_results ~= nil and type(notify_results) ~= "boolean" then
		return fail(call, "notify_results must be true or false.")
	end
	if max_cost ~= nil and (type(max_cost) ~= "number" or not (max_cost > 0) or max_cost == math.huge) then
		return fail(call, "max_cost must be a number of dollars above 0.")
	end
	if untrusted ~= nil and type(untrusted) ~= "boolean" then
		return fail(call, "untrusted_project must be true or false.")
	end
	if draft ~= nil and type(draft) ~= "boolean" then
		return fail(call, "draft must be true or false.")
	end
	draft = draft == true

	if prompt ~= nil and type(prompt) ~= "string" then
		return fail(call, "prompt must be text.")
	end
	if not draft and (prompt == nil or str(prompt) == "") then
		return fail(call, "Write what the agent should do.")
	end
	if #name > 200 then
		return fail(call, "Names can be up to 40 characters.")
	end
	if when ~= nil and when ~= "" then
		-- "after nightly-tests fails", "when npm test fails": an event trigger, as `on` would give it
		local event, event_hint = schedule.parse_event(when)
		if event ~= nil and on == nil then
			on, when = commands.event_on(event), nil
		elseif on ~= nil then
			return fail(call, BOTH_TEXT)
		elseif event_hint ~= nil then
			return fail(call, tostring(event_hint))
		else
			local spec, hint = schedule.parse(when, os.time())
			if spec == nil then
				return fail(call, tostring(hint or ("Couldn't read “" .. when .. "”.")))
			end
		end
	end
	if not draft and (when == nil or when == "") and on == nil then
		return fail(call, "When should it run? Try “weekdays 9am”, “every 2h”, or a cron like 0 9 * * 1-5, or pass `on` to run on an event.")
	end
	if only_when ~= nil then
		local problem = only_when_problem(only_when)
		if problem ~= nil then
			return fail(call, problem)
		end
	end
	-- The focused pane's host and folder: a job with no folder runs there.
	local pane_host, pane_host_name, pane_dir = commands.focused_target(cx)

	local payload: { [string]: any } = { prompt = prompt, when = when or "", folder = folder }
	if name ~= "" then
		payload.name = name
	end
	if max_cost ~= nil then
		payload.max_cost = max_cost
	end
	if untrusted == true then
		payload.untrusted_project = true
	end
	if role ~= "" then
		payload.role = role
	end
	if profile ~= nil and profile ~= "" then
		payload.profile = profile
	end
	if session ~= nil and session ~= "" then
		payload.session = session
	end
	if only_when ~= nil then
		payload.only_when = only_when
	end
	if quiet_ok ~= nil then
		payload.quiet_ok = quiet_ok
	end
	if notify_results ~= nil then
		payload.notify_results = notify_results
	end
	if on ~= nil then
		payload.on = on
	end

	local pane_filter = if pane_host == "local" then "local" else pane_host_name
	with_hosts(cx, call, host_name or (if folder == "" then pane_filter else nil), function(tcx, hosts)
		-- A named host (or, with no folder, the focused pane's); else this machine.
		local target: HostSnap? = nil
		if host_name ~= nil or folder == "" then
			target = hosts[1]
		else
			for _, h in hosts do
				if h.kind == "local" then
					target = h
				end
			end
		end
		if target == nil then
			late_fail(call, link.message("no_plugin", tcx, "local"))
			return
		end
		local t = target :: HostSnap
		local same = t.target == pane_host or (t.kind == "local" and pane_host == "local")
		-- An older Agent Scheduler would drop it: the job would never notify. Off is what such a host does anyway.
		if payload.notify_results == true then
			local ok, version = commands.host_runs(t.target, commands.NOTIFY_RESULTS_SINCE)
			if not ok then
				late_fail(call, commands.no_notify_text(t.name, version))
				return
			end
		end
		-- An older one would refuse a job without a schedule, or open a form with no trigger.
		if payload.on ~= nil then
			local ok, version = commands.host_runs(t.target, commands.ON_EVENT_SINCE)
			if not ok then
				late_fail(call, commands.no_event_text(t.name, version))
				return
			end
		end
		-- An older Agent Scheduler would drop these: run the job without its limit, or open a bare form.
		if (draft or payload.max_cost ~= nil or payload.untrusted_project ~= nil) and not knows_restrictions(t) then
			local what = if draft then "open a draft" else "use max_cost or untrusted_project"
			late_fail(call, "Update Agent Scheduler on " .. t.name .. " to " .. what .. ".")
			return
		end
		if draft then
			-- The New job form, filled in: the user reviews and saves it there. Fields the form shows as their own rows
			-- travel as JSON after the folder and prompt.
			local fields = table.clone(payload)
			fields.prompt, fields.folder = nil, nil
			if fields.when == "" then
				fields.when = nil
			end
			if fields.on ~= nil then
				fields.on = commands.resolve_on(t.snap, fields.on) -- the form takes the followed job's id
			end
			local folder_arg = if folder ~= "" then folder elseif same then pane_dir else ""
			local ok, json = pcall((tern :: any).json.encode, fields)
			commands.open_manager_on(tcx, t.target, { "new", folder_arg, payload.prompt or "", if ok and next(fields) ~= nil then json else "" })
			late_reply(call, { draft = true, host = t.name, text = carly.DRAFT_TEXT })
			return
		end
		if payload.folder == "" then
			if not same or pane_dir == "" then
				late_fail(call, if same then "Which folder should it run in?" else "Which folder on " .. t.name .. " should it run in?")
				return
			end
			payload.folder = pane_dir
		end
		link.send(tcx, t.target, "carly_create", payload, function(reply)
			if reply.code == "timeout" then
				late_fail(call, "Agent Scheduler didn't answer in time. The job may still have been created; check the manager.")
			elseif reply.ok ~= true then
				late_fail(call, tostring(reply.error or "Agent Scheduler couldn't create the job."))
			else
				-- The "Carly scheduled …" toast comes from the snapshot diff in status, once per window.
				local out = clean(reply)
				out.host = t.name
				out.link = link_on("job", out.job_id, t)
				late_reply(call, out)
			end
		end, { timeout_ms = ADD_SEND_MS })
	end)
	return call:wait(ADD_WAIT_MS)
end

-- Resolves `name` on the hosts (or the one named `host_name`), then runs `fn(cx, job, host)`.
local function with_job(cx: WindowCx, call: ExportCall, name: string, host_name: string?, fn: (WindowCx, any, HostSnap) -> ())
	with_hosts(cx, call, host_name, function(tcx, hosts)
		local job, host, err = carly.find_job(hosts, name)
		if job == nil or host == nil then
			late_fail(call, tostring(err))
			return
		end
		fn(tcx, job, host)
	end)
end

-- Sends `op` and answers the call with `text` on success, or the host's own reason.
local function relay(tcx: WindowCx, call: ExportCall, host: any, op: string, payload: { [string]: any }?, text: string)
	link.send(tcx, host, op, payload, function(reply)
		if reply.ok == true then
			late_reply(call, text)
		else
			late_fail(call, tostring(reply.error or "Agent Scheduler couldn't do that."))
		end
	end)
end

local function job_name_arg(call: ExportCall, v: any): (string?, ExportWait?)
	local name = str(v)
	if name == nil or name == "" then
		return nil, fail(call, "Which job? Use jobs_list() for the names.")
	end
	return name, nil
end

function carly.job_run(...: any): any
	local a, cx, call = split_args(...)
	a = named_args(a, { "name", "host" })
	local name, bad = job_name_arg(call, a[1])
	if name == nil then
		return bad
	end
	with_job(cx, call, name, str(a[2]), function(tcx, job, host)
		if host.snap.paused_all == true then
			late_fail(call, "Resume all jobs to run.")
			return
		end
		if job.invalid ~= nil then
			late_fail(call, tostring(job.name) .. " needs fixing in the manager.")
			return
		end
		for _, r in inflight_of(host) do
			if tostring(r.job_id) == tostring(job.id) then
				late_fail(call, tostring(job.name) .. " is already running.")
				return
			end
		end
		link.send(tcx, host.target, "run_now", { job_id = tostring(job.id) }, function(reply)
			if reply.ok == true then
				late_reply(call, { text = "Starting", link = link_on("job", job.id, host) })
			else
				late_fail(call, tostring(reply.error or "Agent Scheduler couldn't do that."))
			end
		end)
	end)
	return call:wait(WAIT_MS)
end

function carly.job_check(...: any): any
	local a, cx, call = split_args(...)
	a = named_args(a, { "name", "host" })
	local name, bad = job_name_arg(call, a[1])
	if name == nil then
		return bad
	end
	with_job(cx, call, name, str(a[2]), function(tcx, job, host)
		link.send(tcx, host.target, "check_conditions", { job_id = tostring(job.id) }, function(reply)
			if reply.ok ~= true then
				late_fail(call, tostring(reply.error or "Agent Scheduler couldn't check the job."))
				return
			end
			late_reply(call, clean(reply))
		end, { timeout_ms = CHECK_SEND_MS })
	end)
	return call:wait(CHECK_WAIT_MS)
end

function carly.job_pause(...: any): any
	local a, cx, call = split_args(...)
	a = named_args(a, { "name", "paused", "host" })
	local name, bad = job_name_arg(call, a[1])
	if name == nil then
		return bad
	end
	local pause = a[2]
	if type(pause) ~= "boolean" then
		return fail(call, "paused must be true or false.")
	end
	with_job(cx, call, name, str(a[3]), function(tcx, job, host)
		local text = (if pause then "Paused " else "Resumed ") .. tostring(job.name)
		relay(tcx, call, host.target, if pause then "pause" else "resume", { job_id = tostring(job.id) }, text)
	end)
	return call:wait(WAIT_MS)
end

function carly.jobs_pause_all(...: any): any
	local a, cx, call = split_args(...)
	a = named_args(a, { "paused", "host" })
	local pause = a[1]
	if type(pause) ~= "boolean" then
		return fail(call, "paused must be true or false.")
	end
	with_hosts(cx, call, str(a[2]), function(tcx, hosts)
		local pending = #hosts
		local done: { string } = {}
		local failed: { string } = {}
		for _, h in hosts do
			link.send(tcx, h.target, if pause then "pause_all" else "resume_all", nil, function(reply)
				if reply.ok == true then
					table.insert(done, h.name)
				else
					table.insert(failed, tostring(reply.error or ("Agent Scheduler on " .. h.name .. " couldn't do that.")))
				end
				pending -= 1
				if pending > 0 then
					return
				end
				if #done == 0 then
					late_fail(call, table.concat(failed, " "))
					return
				end
				local text = if pause then "All jobs paused" else "All jobs resumed"
				if #hosts > 1 then
					text ..= " on " .. table.concat(done, ", ")
				end
				if #failed > 0 then
					text ..= ". " .. table.concat(failed, " ")
				end
				late_reply(call, text)
			end)
		end
	end)
	return call:wait(WAIT_MS)
end

-- Carly's names for job_edit's `changes` -> the host's job_edit fields (lib/ops.luau).
local EDIT_KEYS: { [string]: string } = {
	name = "name",
	when = "when",
	role = "role",
	profile = "profile",
	session = "session",
	quiet_ok = "quiet_ok",
	notify_results = "notify_results",
	paused = "enabled",
	enabled = "enabled",
	prompt = "prompt",
	folder = "cwd",
	cwd = "cwd",
	approval = "approval",
	only_when = "only_when",
	max_runtime_s = "max_runtime_s",
	catch_up = "catch_up",
	max_cost = "max_cost",
	untrusted_project = "untrusted_project",
	on = "on",
}
local EDIT_TYPES: { [string]: string } = {
	name = "string",
	when = "string",
	role = "string",
	profile = "string",
	session = "string",
	quiet_ok = "boolean",
	notify_results = "boolean",
	enabled = "boolean",
	prompt = "string",
	cwd = "string",
	approval = "string",
	only_when = "table",
	max_runtime_s = "number",
	catch_up = "string",
	max_cost = "number", -- or false to clear it
	untrusted_project = "boolean",
	on = "table", -- or false to go back to a schedule (with `when`)
}

-- Carly's `changes` as job_edit fields, or nil and what's wrong.
function carly.edit_changes(t: any): ({ [string]: any }?, string?)
	if type(t) ~= "table" or next(t) == nil then
		return nil, "What should change? Pass changes, e.g. {when=\"daily 9am\"} or {paused=true}."
	end
	local keys: { string } = {}
	for k in t do
		table.insert(keys, tostring(k))
	end
	table.sort(keys)
	local out: { [string]: any } = {}
	for _, k in keys do
		local field = EDIT_KEYS[k]
		if field == nil then
			return nil, string.format("Unknown field “%s” in changes. Use name, when, on, role, profile, session, quiet_ok, notify_results, paused, prompt, folder, approval, only_when, max_runtime_s, catch_up, max_cost or untrusted_project.", k)
		end
		local v = t[k]
		local want = EDIT_TYPES[field]
		if field == "max_cost" then
			if v ~= false and (type(v) ~= "number" or not (v > 0) or v == math.huge) then
				return nil, "max_cost must be a number of dollars above 0, or false to remove the cap."
			end
		elseif field == "on" then
			if v ~= false and type(v) ~= "table" then
				return nil, ON_TYPE_TEXT
			end
		elseif type(v) ~= want then
			return nil, if want == "boolean" then k .. " must be true or false." else string.format("%s must be a %s.", k, want)
		end
		if k == "paused" then
			v = not v
		elseif type(v) == "string" then
			v = str(v)
			if v == "" then
				return nil, k .. " can't be empty."
			end
		end
		out[field] = v
	end
	if type(out.role) == "string" then
		out.role = (string.gsub(out.role, "^@", ""))
	end
	if type(out.when) == "string" then
		local event, event_hint = schedule.parse_event(out.when)
		if event ~= nil then
			if out.on ~= nil then
				return nil, BOTH_TEXT
			end
			out.on, out.when = commands.event_on(event), nil
		elseif type(out.on) == "table" then
			return nil, BOTH_TEXT
		elseif event_hint ~= nil then
			return nil, tostring(event_hint)
		else
			local spec, hint = schedule.parse(out.when, os.time())
			if spec == nil then
				return nil, tostring(hint or ("Couldn't read “" .. out.when .. "”."))
			end
		end
	end
	if out.only_when ~= nil then
		local problem = only_when_problem(out.only_when)
		if problem ~= nil then
			return nil, problem
		end
	end
	return out, nil
end

carly.FORM_TEXT = "Opened the manager with the change filled in. Save it there to apply it."

function carly.job_edit(...: any): any
	local a, cx, call = split_args(...)
	local named: { [string]: any }?
	a, named = named_args(a, { "name", "changes", "host" })
	if named ~= nil and named.changes == nil then
		-- job_edit{name = "Nightly", when = "daily 9am"}: the other fields are the changes.
		local changes: { [string]: any } = {}
		for k, v in named do
			if k ~= "name" and k ~= "host" and k ~= "job" then
				changes[k] = v
			end
		end
		a[2] = changes
		a[1] = named.job or named.name
	end
	local name, bad = job_name_arg(call, a[1])
	if name == nil then
		return bad
	end
	local edits, err = carly.edit_changes(a[2])
	if edits == nil then
		return fail(call, tostring(err))
	end
	local changes: { [string]: any } = edits
	with_job(cx, call, name, str(a[3]), function(tcx, job, host)
		if (changes.max_cost ~= nil or changes.untrusted_project ~= nil) and not knows_restrictions(host) then
			late_fail(call, "Update Agent Scheduler on " .. host.name .. " to use max_cost or untrusted_project.")
			return
		end
		if changes.notify_results ~= nil then
			-- an older Agent Scheduler would open its Edit form, which has no such setting
			local ok, version = commands.host_runs(host.target, commands.NOTIFY_RESULTS_SINCE)
			if not ok then
				late_fail(call, commands.no_notify_text(host.name, version))
				return
			end
		end
		if changes.on ~= nil then
			local ok, version = commands.host_runs(host.target, commands.ON_EVENT_SINCE)
			if not ok then
				late_fail(call, commands.no_event_text(host.name, version))
				return
			end
		end
		local payload = { job_id = tostring(job.id), changes = changes, who = "carly" }
		link.send(tcx, host.target, "job_edit", payload, function(reply, rcx)
			local job_link = link_on("job", job.id, host)
			if reply.ok == true then
				late_reply(call, { text = "Changed " .. tostring(if type(changes.name) == "string" then changes.name else job.name) .. ".", link = job_link })
			elseif reply.code == "needs_form" and type(reply.args) == "table" then
				commands.open_manager_on(rcx or tcx, host.target, reply.args :: { string })
				late_reply(call, { text = carly.FORM_TEXT, link = job_link })
			else
				late_fail(call, tostring(reply.error or "Agent Scheduler couldn't change the job."))
			end
		end)
	end)
	return call:wait(WAIT_MS)
end

local RUNS_DEFAULT = 5
local RUNS_MAX = 20

-- One job_runs row from a host's job_runs answer.
local function run_row(r: any, h: HostSnap): { [string]: any }
	local summary = if type(r.summary) == "string" and r.summary ~= "" then r.summary else r.reason
	local line = if type(summary) == "string" then string.match(summary, "^%s*([^\n]*)") or "" else ""
	if #line > 200 then
		line = carly.fit(line, 200)
	end
	local cost = r.cost
	return {
		when = if type(r.at) == "number" then timefmt.stamp(r.at) else "",
		outcome = (string.gsub(tostring(r.state or "unknown"), "_", " ")),
		summary = line,
		cost = if type(cost) ~= "number" then nil elseif cost < 0.005 then "<$0.01" else string.format("$%.2f", cost),
		link = link_on("run", r.run_id, h),
	}
end

function carly.job_runs(...: any): any
	local a, cx, call = split_args(...)
	local named: { [string]: any }?
	a, named = named_args(a, { "job", "host", "limit" })
	if named ~= nil and a[1] == nil then
		a[1] = named.name
	end
	local name, bad = job_name_arg(call, a[1])
	if name == nil then
		return bad
	end
	local limit: any = a[3]
	if limit ~= nil and (type(limit) ~= "number" or limit < 1) then
		return fail(call, "limit must be a number from 1 to " .. RUNS_MAX .. ".")
	end
	local n = math.min(math.floor(limit or RUNS_DEFAULT), RUNS_MAX)
	with_job(cx, call, name, str(a[2]), function(tcx, job, host)
		link.send(tcx, host.target, "job_runs", { job_id = tostring(job.id), limit = n }, function(reply)
			if reply.ok ~= true then
				late_fail(call, tostring(reply.error or "Agent Scheduler couldn't read the runs."))
				return
			end
			local rows: { any } = {}
			for _, r in (if type(reply.runs) == "table" then reply.runs else {}) :: { any } do
				table.insert(rows, run_row(r, host))
			end
			late_reply(call, (tern :: any).json.array(rows))
		end)
	end)
	return call:wait(WAIT_MS)
end

local NAME_DOC = "`name` is matched case-insensitively (a unique prefix of 3+ characters works); an unknown or ambiguous name fails and lists the matches. `host`: an attached host's name, needed only when two hosts have a job of that name."

function carly.register()
	tern.carly.export("jobs_list", {
		sig = "(host: string?) -> {{name: string, host: string, when: string, only_when: string, next: string, role: string, folder: string, state: string, last: string, link: string?}}",
		doc = fit("Lists the scheduled agent jobs on every attached host that runs Agent Scheduler (or only `host`, a host's name): name, host, schedule text, next run, role, folder, state (\"active\", \"paused\" or \"needs fixing\"), the last run's outcome, and `link`, which opens the job in the manager when the user clicks it (it never runs it). Read-only."),
	}, carly.jobs_list)

	tern.carly.export("job_add", {
		sig = "(name: string?, prompt: string, when: string?, folder: string?, role: string?, only_when: {new_commits: boolean?, branch: string?, folders: {string}?, days: string?, from: string?, to: string?, quiet_hours: boolean?, max_runs: number?, max_usd: number?, per: string?, ask: string?, ask_model: string?}?, quiet_ok: boolean?, host: string?, max_cost: number?, untrusted_project: boolean?, draft: boolean?, notify_results: boolean?, on: {event: string, job: string?, outcome: string?, pattern: string?, min_ms: number?, scope: string?, cooldown_s: number?}?, profile: string?) -> {name: string, when: string, next: string, folder: string, role: string, approval: string, only_when: string, quiet_ok: boolean, notify_results: boolean?, host: string, link: string?} | {draft: boolean, host: string, text: string}",
		doc = fit(ADD_DOC),
	}, carly.job_add)

	tern.carly.export("job_edit", {
		sig = "(name: string, changes: {name: string?, when: string?, on: ({[string]: any} | false)?, role: string?, profile: string?, quiet_ok: boolean?, notify_results: boolean?, paused: boolean?, prompt: string?, folder: string?, approval: string?, only_when: {[string]: any}?, max_runtime_s: number?, catch_up: string?, max_cost: (number | false)?, untrusted_project: boolean?}, host: string?) -> {text: string, link: string?}",
		doc = fit(EDIT_DOC),
	}, carly.job_edit)

	tern.carly.export("job_run", {
		sig = "(name: string, host: string?) -> {text: string, link: string?}",
		doc = fit("Runs a scheduled job now, with its saved settings. " .. NAME_DOC .. " Fails with the reason if the job is already running, needs fixing or all jobs are paused. Returns text \"Starting\" once Agent Scheduler has taken it (the run starts within a few seconds) and the job's link; job_runs shows how it went. For work each time a command fails, an agent finishes or another job ends, prefer a job with `on` (job_add) to a watch of your own that calls job_run. Your watches stay yours; Agent Scheduler's jobs are separate from your Scheduled tasks."),
	}, carly.job_run)

	tern.carly.export("job_runs", {
		sig = "(job: string, host: string?, limit: number?) -> {{when: string, outcome: string, summary: string, cost: string?, link: string?}}",
		doc = fit("Lists one job's recent runs, newest first (`limit`, default 5, at most 20): when each ended (or started), its outcome (\"finished\", \"failed\", \"skipped\", \"timed out\", \"running\", …), a one-line summary or reason, its cost, and `link`, which opens that run when the user clicks it. " .. NAME_DOC .. " Read-only."),
	}, carly.job_runs)

	tern.carly.export("job_check", {
		sig = "(name: string, host: string?) -> {pass: boolean, conditions: {{condition: string, result: string, text: string}}}",
		doc = fit("Checks one job's \"Only when\" conditions now without running it or changing anything. name and host are matched like job_run. Returns pass (true when a run would start now) and each condition's result: pass, fail, error, or skip (not checked after an earlier one said no)."),
	}, carly.job_check)

	tern.carly.export("job_pause", {
		sig = "(name: string, paused: boolean, host: string?) -> string",
		doc = fit("Pauses (paused = true) or resumes (paused = false) one scheduled job. " .. NAME_DOC .. " `paused` must be true or false. A run already in progress keeps going. Returns what happened."),
	}, carly.job_pause)

	tern.carly.export("jobs_pause_all", {
		sig = "(paused: boolean, host: string?) -> string",
		doc = fit("Pauses (paused = true) or resumes (paused = false) every scheduled job at once, on every attached host that runs Agent Scheduler or only on `host` (a host's name). Runs already in progress keep going. Returns what happened."),
	}, carly.jobs_pause_all)

	-- The hook has a 4 ms budget and runs on every request; rebuild the text only when the line changes.
	local ctx_line: string? = nil
	local ctx_text = GUIDE
	tern.carly.context(function(_cx: WindowCx): string?
		local line = status.context()
		if line ~= ctx_line then
			ctx_line = line
			ctx_text = carly.context_text(line)
		end
		return ctx_text
	end)
end

return carly
