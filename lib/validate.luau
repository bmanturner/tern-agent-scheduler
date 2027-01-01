--!strict
-- lib/validate.luau : the one job validator (form + carly_create), EN §1.1 rules, UX §7.5 copy. Pure: no `tern`.
local cron = require("./cron")
local schedule = require("./schedule")
local const = require("./const")
local conditions = require("./conditions")
local trigger_text = require("./trigger_text")
local profiles = require("./profiles") -- its name rule only (pure)

local validate = {}

export type JobInput = {
	name: string?,
	prompt: string?,
	when: string?,
	new_time: boolean?, -- read a one-time `when` again even when its words are the stored ones (never stored)
	only_when: conditions.Input?,
	check_acks: { [string]: string }?,
	quiet_ok: boolean?,
	notify_results: boolean?, -- notify when a finished run has something to report
	role: string?,
	-- the omp profile runs use: a name, or "default"/"" (or false) for omp's default profile
	profile: any,
	-- omp extensions runs load (`-e`): a list of full paths (or `~/…`); an empty list (or false) clears them
	extensions: any,
	-- the Tern session its runs open in (validate.session_name); "" (or false) for the one in Settings
	session: any,
	-- the scheduler's own notifications about its runs (failed, paused, needs you): "issues" or "off"
	notify: string?,
	cwd: string?,
	approval: string?,
	overlap: string?, -- skip | queue | parallel: what a run due while the job's previous run is active does
	max_runtime_s: number?,
	enabled: boolean?,
	catch_up: string?,
	catch_up_window_s: number?,
	pause_after_failures: number?,
	allow_home: boolean?,
	-- USD > 0 sets the spend cap, false (or 0) clears it; true/false turns "don't trust this folder" on/off.
	max_cost: any,
	untrusted_project: any,
	-- An event trigger (validate.trigger), or false to clear it (then `when` is required). A job has `on` or a schedule.
	on: any,
}

-- ctx: jobs = existing jobs (for uniqueness), self_id = job being edited, now, home,
--      creating = name/prompt/when/cwd are required, defaults = settings.defaults (approval fallback).
export type Ctx = {
	jobs: { any },
	self_id: string?,
	now: number,
	home: string,
	creating: boolean?,
	defaults: { [string]: any }?,
	-- true when omp profile `p` exists (lib/profiles.luau); nil skips that check (the name rule still applies)
	profile_exists: ((string) -> boolean)?,
	-- true when an absolute path is a file or folder (an extension); nil skips that check (the other rules apply)
	path_exists: ((string) -> boolean)?,
}

local MIN_INTERVAL_COPY = "Agent runs shorter than 5 minutes apart tend to overlap. Use every 5m or more."
-- Also the form's warning on a Folder row that is the home folder.
local HOME_COPY = "The agent may work in a temporary folder instead of your home folder. Pick a project folder for predictable results."
validate.HOME_COPY = HOME_COPY
local PROFILE_COPY = "Profile names use lowercase letters, numbers, ., - and _."
local EXTENSIONS_COPY = "extensions must be a list of full paths."
local SESSION_COPY = "Session names use letters, numbers, spaces, . _ - (up to 40)."
validate.SESSION_COPY = SESSION_COPY
local JOB_NOTIFY_COPY = "notify must be issues or off."
-- A job's `notify`: "issues" (the default) sends its runs' notifications, "off" sends none.
local JOB_NOTIFY: { [string]: boolean } = { issues = true, off = true }

-- True for a non-empty table whose keys are exactly 1..#t (a JSON array).
local function is_list(t: { [any]: any }): boolean
	local n = 0
	for _ in pairs(t) do
		n += 1
	end
	return n > 0 and n == #t
end
local UNSAFE_COPY = "Folder names can't contain control characters (like a newline)."
local RUNTIME_COPY = "Use a time like 45m or 2h (up to 8h)."
local COST_COPY = "Use a spend cap from $0.01 to $1000."
local TRUST_COPY = "untrusted_project must be true or false."
local NOTIFY_COPY = "Invalid notify setting."
-- The spend cap's range, in USD.
validate.MAX_COST_MIN = 0.01
validate.MAX_COST_MAX = 1000

-- "$2", "$0.50": a spend cap as the UI shows it.
function validate.usd(n: number): string
	return if n == math.floor(n) then string.format("$%d", n) else string.format("$%.2f", n)
end

local function trim(s: string): string
	return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- Lowercase, runs of non-alphanumerics become "-", ≤40 chars. May be "".
function validate.slug(name: string): string
	local s = name:lower():gsub("[^a-z0-9]+", "-"):gsub("^%-+", ""):gsub("%-+$", "")
	if #s > const.NAME_MAX then
		s = s:sub(1, const.NAME_MAX):gsub("%-+$", "")
	end
	return s
end

-- A Tern session name, as Settings takes one for the runs session: 1..40 letters, digits, spaces, . _ or -; else nil.
function validate.session_name(v: unknown): string?
	if type(v) == "string" and #v >= 1 and #v <= 40 and string.match(v, "^[%w _%.%-]+$") then
		return v
	end
	return nil
end

-- A script_create `source`: 1..24 letters, digits, - or _; else nil.
function validate.source(v: unknown): string?
	if type(v) == "string" and #v >= 1 and #v <= 24 and v:match("^[%w_%-]+$") then
		return v
	end
	return nil
end

-- LA §2.3: ' " \ $ ` ! and control characters (newline included).
function validate.unsafe_path(p: string): boolean
	return p:find("['\"\\%$`!%c]") ~= nil
end

-- "/Users/me/Dev/app" -> "~/Dev/app" when under home.
function validate.tilde(path: string, home: string): string
	if home ~= "" and home ~= "/" then
		if path == home then
			return "~"
		end
		if path:sub(1, #home + 1) == home .. "/" then
			return "~" .. path:sub(#home + 1)
		end
	end
	return path
end

local function expand_home(p: string, home: string): string
	if p == "~" then
		return home
	end
	if p:sub(1, 2) == "~/" then
		return home .. p:sub(2)
	end
	return p
end

local function strip_trailing_slashes(p: string): string
	local s = p
	while #s > 1 and s:sub(-1) == "/" do
		s = s:sub(1, -2)
	end
	return s
end
validate.strip_slashes = strip_trailing_slashes

local function count_words(s: string): number
	local n = 0
	for _ in s:gmatch("%S+") do
		n += 1
	end
	return n
end

local function when_error(text: string, hint: string): string
	if hint:find("Minimum interval", 1, true) then
		return MIN_INTERVAL_COPY
	end
	if hint:find("Minimum is 1 minute", 1, true) then
		return "Use 1 minute or more, e.g. “in 5m”."
	end
	if hint:find("already passed", 1, true) then
		return "That time has already passed."
	end
	if hint:find("^hour:") then
		return "Hour must be 0–23."
	end
	if hint:find("Maximum interval", 1, true) then
		return "Repeats can be at most every 24h. For longer gaps use “daily 09:00”, “every monday 9am” or a cron."
	end
	if hint:find("That date does not exist", 1, true) then
		return "That date doesn't exist."
	end
	if hint:find("never fires", 1, true) then
		return "That schedule never fires: the day doesn't exist in the chosen months."
	end
	if hint:find("I can't read the time", 1, true) then
		return "Couldn't read that time. Try 9am, 09:30 or noon."
	end
	if text:match("^[%d%*/,%-%s]+$") then
		local n = count_words(text)
		if n ~= 5 then
			return string.format("Cron has %d fields; it needs 5 (minute hour day month weekday).", n)
		end
	end
	if hint:find("^need 5 fields") then
		return string.format("Cron has %d fields; it needs 5 (minute hour day month weekday).", count_words(text))
	end
	local shown = text
	if #shown > 60 then
		shown = shown:sub(1, 60) .. "…"
	end
	return string.format("Couldn't read “%s”. Try “weekdays 9am”, “every 2h”, or a cron like 0 9 * * 1-5.", shown)
end

local function find_job(jobs: { any }, id: string?): any?
	if id == nil then
		return nil
	end
	for _, j in ipairs(jobs) do
		if j.id == id then
			return j
		end
	end
	return nil
end

local function int_in(v: any, lo: number, hi: number): number?
	local n = tonumber(v)
	if n == nil or n ~= math.floor(n) or n < lo or n > hi then
		return nil
	end
	return n
end

-- ---------- event triggers (a job's `on`) ----------

validate.PATTERN_MAX = 200 -- bytes of a command pattern
validate.COOLDOWN_MIN_S = 60
validate.COOLDOWN_DEFAULT_S = 300
validate.COOLDOWN_MAX_S = 86400
validate.MIN_MS_MAX = 86400000
local ON_KEYS = { event = true, job = true, outcome = true, pattern = true, min_ms = true, scope = true, cooldown_s = true }
local ON_OUTCOMES: { [string]: { [string]: boolean } } = {
	job = { failed = true, finished = true, reported = true, any = true },
	command = { failed = true, finished = true, any = true },
	agent_done = { failed = true, finished = true, any = true },
	agent_needs_you = { any = true },
}
local EVENT_COPY = "Pick the event that starts this job."
local FOLLOW_COPY = "Pick the job it follows."

-- Checks the shape of an event trigger and returns it normalized (only the keys its event uses, the outcome and, but
-- for "After a job", the scope filled in), or nil, the field the error belongs to ("on", "on.job", "on.pattern") and
-- the error. Doesn't check that the followed job exists (validate.job does).
function validate.trigger(v: any): ({ [string]: any }?, string?, string?)
	if type(v) ~= "table" then
		return nil, "on", EVENT_COPY
	end
	for k in pairs(v) do
		if type(k) ~= "string" or ON_KEYS[k] ~= true then
			return nil, "on", string.format("Unknown event setting “%s”.", tostring(k))
		end
	end
	local event = v.event
	local outcomes = if type(event) == "string" then ON_OUTCOMES[event] else nil
	if outcomes == nil then
		return nil, "on", EVENT_COPY
	end
	local out: { [string]: any } = { event = event }
	local outcome = if v.outcome == nil then trigger_text.default_outcome(event) else v.outcome
	if type(outcome) ~= "string" or outcomes[outcome] ~= true then
		return nil, "on", "Pick which outcome starts this job."
	end
	if event ~= "agent_needs_you" then
		out.outcome = outcome
	end
	if event == "job" then
		if type(v.job) ~= "string" or v.job == "" then
			return nil, "on.job", FOLLOW_COPY
		end
		out.job = v.job
	else
		local scope = if v.scope == nil then "folder" else v.scope
		if scope ~= "folder" and scope ~= "anywhere" then
			return nil, "on", "Pick where: in the job's folder or anywhere."
		end
		out.scope = scope
	end
	if event == "command" then
		local p = if type(v.pattern) == "string" then trim(v.pattern) else ""
		if p == "" then
			return nil, "on.pattern", "Enter the command to watch for, e.g. npm test."
		elseif #p > validate.PATTERN_MAX or p:find("%c") ~= nil then
			return nil, "on.pattern", "Use one line of up to 200 characters."
		end
		out.pattern = p
		if v.min_ms ~= nil and v.min_ms ~= 0 then
			local n = int_in(v.min_ms, 1, validate.MIN_MS_MAX)
			if n == nil then
				return nil, "on", "Use a duration of up to 24 hours."
			end
			out.min_ms = n
		end
	end
	if v.cooldown_s ~= nil then
		local n = int_in(v.cooldown_s, validate.COOLDOWN_MIN_S, validate.COOLDOWN_MAX_S)
		if n == nil then
			return nil, "on", "Use a cooldown from 1 minute to 24 hours."
		end
		out.cooldown_s = n
	end
	return out, nil, nil
end

-- The loop that giving job `self_id` (named `self_name`) the trigger `on` would close among `list`, as its names
-- ("weekly-report → nightly-tests → weekly-report"), or nil. Pure: lib/triggers.luau's would_loop calls it with
-- the live job list.
function validate.trigger_loop(list: { any }, self_id: string?, self_name: string, on: any): string?
	if self_id == nil or type(on) ~= "table" or on.event ~= "job" then
		return nil
	end
	local by: { [string]: any } = {}
	for _, j in ipairs(list) do
		by[j.id] = j
	end
	local names = { self_name }
	local seen: { [string]: boolean } = {}
	local cur: any = on.job
	while type(cur) == "string" and not seen[cur] do
		if cur == self_id then
			table.insert(names, self_name)
			return table.concat(names, " → ")
		end
		seen[cur] = true
		local j = by[cur]
		if j == nil then
			return nil
		end
		table.insert(names, tostring(j.name))
		local o = j.on
		cur = if type(o) == "table" and o.event == "job" then o.job else nil
	end
	return nil
end

-- True when saving `when` keeps the stored schedule: the same words on a cron, interval or Manual only schedule, or
-- on a one-shot whose time wasn't picked again (`new_time`). The same words can mean another time later ("in 2h").
function validate.keeps_schedule(old: any, when: string?, new_time: boolean?): boolean
	if old == nil or old.input ~= when then
		return false
	end
	if old.kind == "once" then
		return new_time ~= true
	end
	return old.kind == "cron" or old.kind == "interval" or old.kind == "manual"
end

-- Returns ok, errors_by_field, normalized partial job (only the supplied fields; `schedule` is the record).
function validate.job(fields: JobInput, ctx: Ctx): (boolean, { [string]: string }, { [string]: any }?)
	local errs: { [string]: string } = {}
	local out: { [string]: any } = {}
	local creating = ctx.creating == true
	local existing = find_job(ctx.jobs, ctx.self_id)

	-- name
	if fields.name ~= nil or creating then
		local name = trim(fields.name or "")
		if name == "" then
			errs.name = "Give the job a name."
		elseif name:find("%c") then
			errs.name = "Names can't contain control characters."
		elseif (utf8.len(name) or #name) > const.NAME_MAX then
			errs.name = "Names can be up to 40 characters."
		else
			local lower, slug = name:lower(), validate.slug(name)
			for _, j in ipairs(ctx.jobs) do
				if j.id ~= ctx.self_id and type(j.name) == "string" then
					local jl = string.lower(j.name)
					if jl == lower or (slug ~= "" and validate.slug(j.name) == slug) then
						errs.name = string.format("A job named “%s” already exists. Pick another name.", j.name)
						break
					end
				end
			end
			if errs.name == nil then
				out.name = name
			end
		end
	end

	-- prompt
	if fields.prompt ~= nil or creating then
		local p = fields.prompt or ""
		if trim(p) == "" then
			errs.prompt = "Write what the agent should do."
		elseif #p > const.PROMPT_MAX then
			errs.prompt = "That prompt is too long (up to 64 KiB)."
		end
	end

	-- on: an event trigger instead of a schedule
	local on_table = type(fields.on) == "table"
	local when_given = fields.when ~= nil and trim(fields.when) ~= ""
	local had_on = existing ~= nil and type(existing.on) == "table"
	if fields.on ~= nil then
		if fields.on == false then
			out.on = false
		elseif not on_table then
			errs.on = EVENT_COPY
		elseif when_given then
			errs.on = "A job runs on a schedule or on an event, not both."
		else
			local on, key, msg = validate.trigger(fields.on)
			if on == nil then
				errs[key or "on"] = msg or EVENT_COPY
			elseif on.event == "job" and on.job == ctx.self_id then
				errs["on.job"] = "A job can't follow itself."
			elseif on.event == "job" and find_job(ctx.jobs, on.job) == nil then
				errs["on.job"] = FOLLOW_COPY
			else
				local self_name = trim(fields.name or (existing and existing.name) or "this job")
				local loop = validate.trigger_loop(ctx.jobs, ctx.self_id, self_name, on)
				if loop ~= nil then
					errs.on = "That would make a loop: " .. loop .. "."
				else
					out.on = on
					out.schedule = { kind = "event", input = "" }
				end
			end
		end
	elseif had_on and when_given then
		out.on = false -- a schedule replaces the event trigger
	end

	-- when (an event job has none; clearing `on` needs one)
	if not on_table and (fields.when ~= nil or creating or (fields.on == false and had_on)) then
		local text = trim(fields.when or "")
		local old = existing and existing.schedule
		if validate.keeps_schedule(old, fields.when, fields.new_time) then
			out.schedule = old
		elseif text == "" then
			errs.when = "Enter a schedule, e.g. “weekdays 9am”."
		else
			local rec, hint = schedule.parse(text, ctx.now)
			if rec == nil then
				errs.when = when_error(text, tostring(hint))
			else
				local bad: string? = nil
				if rec.kind == "cron" then
					local spec = cron.parse(rec.expr)
					if spec == nil then
						bad = when_error(text, "")
					elseif cron.min_gap(spec, ctx.now) < cron.MIN_INTERVAL_S then
						bad = MIN_INTERVAL_COPY
					end
				elseif rec.kind == "interval" then
					if (rec.secs or 0) < cron.MIN_INTERVAL_S then
						bad = MIN_INTERVAL_COPY
					end
					rec.anchor_at = ctx.now - ctx.now % 60
				elseif rec.kind == "once" then
					if (rec.run_at or 0) < ctx.now + 60 then
						bad = "That time has already passed."
					end
				end
				if bad ~= nil then
					errs.when = bad
				else
					rec.input = text:sub(1, 200)
					out.schedule = rec
				end
			end
		end
	end

	-- only_when
	if fields.only_when ~= nil then
		local list, cerrs = conditions.build(fields.only_when)
		if list == nil then
			for k, msg in (cerrs or {}) do
				errs["only_when." .. k] = msg
			end
		else
			for _, c in list do
				if c.type == "check" and fields.check_acks ~= nil then
					c.ack = fields.check_acks[c.path]
					if c.ack == nil then
						errs["only_when.script"] = string.format("Couldn't read %s to approve it.", c.path)
					end
				end
			end
			if errs["only_when.script"] == nil then
				out.conditions = list
			end
		end
	end
	if fields.quiet_ok ~= nil then
		out.quiet_ok = fields.quiet_ok == true
	end
	if fields.notify_results ~= nil then
		if type(fields.notify_results) == "boolean" then
			out.notify_results = fields.notify_results
		else
			errs.notify_results = NOTIFY_COPY
		end
	end

	-- role
	if fields.role ~= nil then
		local role = trim(fields.role):gsub("^@", "")
		if role == "" then
			role = "default"
		end
		if role:match("^[%w_%-]+$") and #role <= 64 then
			out.role = role
		else
			errs.role = "Role names use letters, numbers, - and _."
		end
	end

	-- omp profile: stored by name, the default profile as absent (false clears it, validate.sync_requires)
	if fields.profile ~= nil then
		local p = if type(fields.profile) == "string" then trim(fields.profile) elseif fields.profile == false then "" else nil
		if p == nil then
			errs.profile = PROFILE_COPY
		elseif p == "" or p == "default" then
			out.profile = false
		elseif not profiles.valid_name(p) then
			errs.profile = PROFILE_COPY
		elseif ctx.profile_exists ~= nil and not ctx.profile_exists(p) then
			errs.profile = string.format("There's no omp profile named %s.", p)
		else
			out.profile = p
		end
	end

	-- omp extensions: full paths, each once, that exist; stored as the list, none as absent (false clears it)
	if fields.extensions ~= nil then
		local list = fields.extensions
		if list == false or (type(list) == "table" and next(list) == nil) then
			out.extensions = false
		elseif type(list) ~= "table" or not is_list(list) then
			errs.extensions = EXTENSIONS_COPY
		elseif #list > const.EXTENSIONS_MAX then
			errs.extensions = string.format("Use up to %d extensions.", const.EXTENSIONS_MAX)
		else
			local paths: { string } = {}
			for _, raw in ipairs(list) do
				if type(raw) ~= "string" then
					errs.extensions = EXTENSIONS_COPY
					break
				end
				local p = strip_trailing_slashes(expand_home(trim(raw), ctx.home))
				if p:sub(1, 1) ~= "/" then
					errs.extensions = string.format("Use a full path starting with / or ~ for the extension %s.", trim(raw))
				elseif #p > 1024 then
					errs.extensions = "That extension path is too long."
				elseif p:find("%c") ~= nil then
					errs.extensions = "Extension paths can't contain control characters (like a newline)."
				elseif table.find(paths, p) ~= nil then
					errs.extensions = string.format("The extension %s is listed twice.", p)
				elseif ctx.path_exists ~= nil and not ctx.path_exists(p) then
					errs.extensions = string.format("There's no extension at %s.", p)
				end
				if errs.extensions ~= nil then
					break
				end
				table.insert(paths, p)
			end
			if errs.extensions == nil then
				out.extensions = paths
			end
		end
	end

	-- runs session: a session name; none (the Settings one) as absent (false clears it, validate.sync_requires)
	if fields.session ~= nil then
		local s = if type(fields.session) == "string" then trim(fields.session) elseif fields.session == false then "" else nil
		if s == "" then
			out.session = false
		elseif validate.session_name(s) == nil then
			errs.session = SESSION_COPY
		else
			out.session = s
		end
	end

	-- the scheduler's notifications about its runs
	if fields.notify ~= nil then
		if JOB_NOTIFY[fields.notify :: any] == true then
			out.notify = fields.notify
		else
			errs.notify = JOB_NOTIFY_COPY
		end
	end

	-- cwd
	if fields.cwd ~= nil or creating then
		local raw = trim(fields.cwd or "")
		if raw == "" then
			errs.cwd = "Pick a project folder."
		else
			local home = strip_trailing_slashes(ctx.home)
			local p = strip_trailing_slashes(expand_home(raw, ctx.home))
			if p:sub(1, 1) ~= "/" then
				errs.cwd = "Use a full folder path starting with / or ~."
			elseif #p > 1024 then
				errs.cwd = "That folder path is too long."
			elseif p:find("%c") ~= nil then -- cwd only travels as an argv element (`tern new --cwd`), never shell text
				errs.cwd = UNSAFE_COPY
			else
				local allow = fields.allow_home
				if allow == nil and existing ~= nil then
					allow = existing.allow_home == true
				end
				if home ~= "" and p == home and allow ~= true then
					errs.cwd = HOME_COPY
				else
					out.cwd = p
					out.allow_home = (p == home) and allow == true
				end
			end
		end
	end

	-- approval
	if fields.approval ~= nil then
		local a = fields.approval
		if a == "yolo" or a == "write" or a == "always_ask" then
			out.approval = a
		else
			errs.approval = "Pick Hands-off, Ask before commands, or Ask for everything."
		end
	end

	-- overlap
	if fields.overlap ~= nil then
		local o = fields.overlap
		if o == "skip" or o == "queue" or o == "parallel" then
			out.overlap = o
		else
			errs.overlap = "Pick skip, queue or parallel."
		end
	end

	-- max_runtime_s
	if fields.max_runtime_s ~= nil then
		local n = int_in(fields.max_runtime_s, const.MAXRUN_MIN_S, const.MAXRUN_MAX_S)
		if n == nil then
			errs.max_runtime_s = RUNTIME_COPY
		else
			out.max_runtime_s = n
		end
	end

	-- catch up
	if fields.catch_up ~= nil then
		local c = fields.catch_up
		if c == "within" or c == "always" or c == "skip" then
			out.catch_up = c
		else
			errs.catch_up = "Pick whether to catch up missed runs."
		end
	end
	if fields.catch_up_window_s ~= nil then
		local n = int_in(fields.catch_up_window_s, const.CATCHUP_MIN_S, const.CATCHUP_MAX_S)
		if n == nil then
			errs.catch_up = "Use 15m or more."
		else
			out.catch_up_window_s = n
		end
	end

	-- pause_after_failures: 0 or 2–10
	if fields.pause_after_failures ~= nil then
		local n = int_in(fields.pause_after_failures, 0, 10)
		if n == nil or n == 1 then
			errs.pause_after_failures = "Use 0 (never) or a number from 2 to 10."
		else
			out.pause_after_failures = n
		end
	end

	-- enabled (placement and focus are global settings, not per-job fields)
	if fields.enabled ~= nil then
		out.enabled = fields.enabled == true
	end

	-- spend cap, rounded to cents; false keeps "clear it" for jobs.update (sync_requires drops it)
	if fields.max_cost ~= nil then
		local v = fields.max_cost
		if v == false or v == 0 then
			out.max_cost = false
		elseif type(v) == "number" and v >= validate.MAX_COST_MIN and v <= validate.MAX_COST_MAX then
			out.max_cost = math.floor(v * 100 + 0.5) / 100
		else
			errs.max_cost = COST_COPY
		end
	end
	if fields.untrusted_project ~= nil then
		if type(fields.untrusted_project) == "boolean" then
			out.untrusted_project = fields.untrusted_project
		else
			errs.untrusted_project = TRUST_COPY
		end
	end

	if next(errs) ~= nil then
		return false, errs, nil
	end
	return true, errs, out
end

local APPROVALS = { yolo = true, write = true, always_ask = true, read_only = true }
local KINDS = { manual = true, cron = true, interval = true, once = true }

-- The features a stored job's `requires` list may name. A newer Agent Scheduler lists one there when a job depends
-- on it (anything that limits or redirects its runs); a version that doesn't know it never runs the job.
validate.KNOWN_FEATURES = { max_cost = true, untrusted_project = true, on = true, profile = true, extensions = true } :: { [string]: boolean }
-- The job fields that restrict a run, each listed in `requires` (under its own name) while it is set. `on` is listed
-- because an older version would read an event job as one it can run on a schedule, `profile` because an older
-- version would run the job under omp's default profile, and `extensions` because it would run the job without them.
local RESTRICTIONS = { "max_cost", "untrusted_project", "on", "profile", "extensions" }

local function restricted(job: any, key: string): boolean
	if key == "max_cost" then
		return type(job.max_cost) == "number"
	elseif key == "on" then
		return type(job.on) == "table"
	elseif key == "profile" then
		return type(job.profile) == "string"
	elseif key == "extensions" then
		return type(job.extensions) == "table"
	end
	return job[key] == true
end

-- Brings a job's `requires` in line with its restricting fields (after a create or an update): a cleared field
-- (false) is removed, a set one is listed, a cleared one unlisted. Other entries stay. Every save path goes through
-- jobs.create/jobs.update, which call this.
function validate.sync_requires(job: { [string]: any })
	if job.max_cost == false then
		job.max_cost = nil
	end
	if job.untrusted_project ~= true then
		job.untrusted_project = nil
	end
	if job.on == false then
		job.on = nil
	end
	if type(job.profile) ~= "string" or job.profile == "" or job.profile == "default" then
		job.profile = nil
	end
	if type(job.extensions) ~= "table" or next(job.extensions) == nil then
		job.extensions = nil
	end
	if type(job.session) ~= "string" then
		job.session = nil -- not a restriction: an older version opens the runs in its Settings session
	end
	local list: { string } = {}
	if type(job.requires) == "table" then
		for _, f in job.requires do
			if table.find(RESTRICTIONS, f) == nil then
				table.insert(list, f)
			end
		end
	end
	for _, f in RESTRICTIONS do
		if restricted(job, f) then
			table.insert(list, f)
		end
	end
	job.requires = if #list > 0 then list else nil
end

-- True when changing `key` to `value` only restricts the job's runs further: setting or lowering the spend cap,
-- turning untrusted_project on, or leaving either as it is. Clearing or raising the cap and trusting the folder
-- again loosen it (those need the user to save the manager's Edit form).
function validate.restricts_only(job: { [string]: any }, key: string, value: any): boolean
	if key == "max_cost" then
		local old = job.max_cost
		if value == false or value == 0 then
			return type(old) ~= "number"
		end
		return type(value) == "number" and (type(old) ~= "number" or value <= old)
	elseif key == "untrusted_project" then
		return value == true or job.untrusted_project ~= true
	end
	return false
end

-- A stored-only condition entry that makes Agent Scheduler 0.12.3 (which has no `requires`) refuse a job with a
-- restricting field: it marks a condition type it doesn't know "needs fixing" instead of running the job
-- unrestricted. 0.12.4–0.17 refuse such a job by its `requires` first; this version adds the entry on save
-- (jobs.luau) and drops it on load, so nothing else ever sees it.
validate.MARKER = "requires"

function validate.marker_entry(): { [string]: any }
	return { id = validate.MARKER, type = validate.MARKER, note = "Agent Scheduler 0.12.4 or later runs this job; older versions mustn't." }
end

-- The job's conditions without the marker; nil when nothing else is left.
function validate.without_marker(list: any): any
	if type(list) ~= "table" then
		return list
	end
	local found = false
	for _, c in list do
		if type(c) == "table" and c.type == validate.MARKER then
			found = true
			break
		end
	end
	if not found then
		return list
	end
	local out = {}
	for _, c in list do
		if not (type(c) == "table" and c.type == validate.MARKER) then
			table.insert(out, c)
		end
	end
	return if #out > 0 then out else nil
end

-- True when a job has any restricting field, so its stored form carries the marker.
function validate.has_restriction(job: any): boolean
	for _, f in RESTRICTIONS do
		if restricted(job, f) then
			return true
		end
	end
	return false
end
-- The needs-fixing reason of such a job (the manager words its hint by it).
validate.NEWER_JOB = "Made with a newer Agent Scheduler. Update Agent Scheduler to run it."

-- Structural check of a stored job (load time). Returns an error sentence or nil. Does NOT re-run the
-- "already passed" or uniqueness rules, so an expired one-shot stays valid.
function validate.stored(job: any): string?
	if type(job) ~= "table" then
		return "Not a job."
	end
	-- first: a job from a newer version may fail the checks below for the same reason
	if job.requires ~= nil then
		if type(job.requires) ~= "table" then
			return validate.NEWER_JOB
		end
		for _, feature in job.requires do
			if type(feature) ~= "string" or validate.KNOWN_FEATURES[feature] ~= true then
				return validate.NEWER_JOB
			end
		end
	end
	if type(job.id) ~= "string" or not string.match(job.id, "^j_[a-z0-9]+$") or #job.id ~= 10 then
		return "Invalid job id."
	end
	if type(job.name) ~= "string" or trim(job.name) == "" or #job.name > const.NAME_MAX * 4 then
		return "Missing or invalid name."
	end
	local s = job.schedule
	if type(s) == "table" and s.kind == "event" and type(job.on) == "table" then
		local _, _, msg = validate.trigger(job.on)
		if msg ~= nil then
			return msg
		end
	elseif job.on ~= nil then
		return "It has both a schedule and an event trigger."
	elseif type(s) ~= "table" or not KINDS[s.kind] then
		-- Quote what the user wrote; the manager's line for the row says what to do next.
		if type(s) == "table" and type(s.input) == "string" and trim(s.input) ~= "" then
			return string.format("“%s” isn't a schedule Agent Scheduler can read.", trim(s.input))
		end
		return "It has no schedule Agent Scheduler can read."
	end
	if s.kind == "cron" then
		if type(s.expr) ~= "string" or cron.parse(s.expr) == nil then
			if type(s.expr) == "string" and trim(s.expr) ~= "" then
				return string.format("“%s” isn't a cron schedule Agent Scheduler can read.", trim(s.expr))
			end
			return "Its cron schedule is empty."
		end
	elseif s.kind == "interval" then
		if type(s.secs) ~= "number" or s.secs < 300 or s.secs > 86400 or type(s.anchor_at) ~= "number" then
			return "The repeat interval is invalid."
		end
	elseif s.kind == "once" then
		if type(s.run_at) ~= "number" then
			return "The one-time schedule is invalid."
		end
	end
	if type(job.role) ~= "string" or not string.match(job.role, "^[%w_%-]+$") then
		return "Missing or invalid role."
	end
	if type(job.cwd) ~= "string" or job.cwd == "" or #job.cwd > 1024 then
		return "Missing or invalid folder."
	end
	if job.approval ~= nil and not APPROVALS[job.approval] then
		return "Invalid approval mode."
	end
	if job.profile ~= nil and (type(job.profile) ~= "string" or not profiles.valid_name(job.profile)) then
		return "Invalid omp profile."
	end
	if job.overlap ~= nil and job.overlap ~= "skip" and job.overlap ~= "queue" and job.overlap ~= "parallel" then
		return "Invalid overlap setting."
	end
	if job.extensions ~= nil then
		local list = job.extensions
		if type(list) ~= "table" or #list < 1 or #list > const.EXTENSIONS_MAX then
			return "Invalid extensions."
		end
		for _, p in list do
			if type(p) ~= "string" or p:sub(1, 1) ~= "/" or #p > 1024 or p:find("%c") ~= nil then
				return "Invalid extensions."
			end
		end
	end
	if job.max_runtime_s ~= nil and int_in(job.max_runtime_s, const.MAXRUN_MIN_S, const.MAXRUN_MAX_S) == nil then
		return "Invalid time limit."
	end
	local conds = validate.without_marker(job.conditions)
	if conds ~= nil then
		local cerr = conditions.check_stored(conds)
		if cerr ~= nil then
			return cerr
		end
		for _, c in conds do
			if c.type == "check" and c.ack == nil then
				return "Its script check isn't approved."
			end
		end
	end
	if job.quiet_ok ~= nil and type(job.quiet_ok) ~= "boolean" then
		return "Invalid quiet setting."
	end
	if job.notify_results ~= nil and type(job.notify_results) ~= "boolean" then
		return NOTIFY_COPY
	end
	if job.max_cost ~= nil and (type(job.max_cost) ~= "number" or job.max_cost < validate.MAX_COST_MIN or job.max_cost > validate.MAX_COST_MAX) then
		return "Invalid spend cap."
	end
	if job.untrusted_project ~= nil and job.untrusted_project ~= true then
		return "Invalid folder trust setting."
	end
	if job.session ~= nil and validate.session_name(job.session) == nil then
		return "Invalid runs session."
	end
	return nil
end

return validate
