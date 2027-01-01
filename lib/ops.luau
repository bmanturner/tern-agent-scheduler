--!strict
-- lib/ops.luau : the host's operations, one table serving both ways to reach the host: a window's plugin messages
-- (`cx.hosts:send`, lib/link.luau on the window side; `ops.listen`) and a script's intent files (lib/intents.luau,
-- which checks a file's format, expiry, reply id and script_create's public fields, then calls `ops.run`).
--
-- A message is `{v = 1, op = <name>, …fields}`; its reply is always a table: `{ok = true, rev = <snapshot rev>, …}`
-- or `{ok = false, code = <code>, error = <one sentence>}`. Every op answers exactly once, a raise included. Files
-- carry only the file kinds (const.INTENT_KINDS: the script_* requests), which messages never run; intents.luau turns the
-- answer into its reply file.
local cond_eval = require("./cond_eval")
local conditions = require("./conditions")
local const = require("./const")
local jobs = require("./jobs")
local ledger = require("./ledger")
local manifest = require("./manifest")
local notify = require("./notify")
local profiles = require("./profiles")
local roles = require("./roles")
local snapshot = require("./snapshot")
local store = require("./store")
local timefmt = require("./timefmt")
local validate = require("./validate")

-- What the runner lends the ops (lib/runner.luau `runner.handlers`). `window` arguments: the key of the window that
-- asked (`""` is the first window's), nil when it didn't say.
export type Handlers = {
	run_now: (string, string?) -> (boolean, string?, string?), -- ok, why refused, the new run's id
	stop: (string) -> boolean,
	focus_run: (string, string?) -> boolean, -- false when the run isn't known
	open_run: (string, string?, ((boolean, string?, boolean?) -> ())?) -> (),
	ack_failed: (string) -> (),
	notice_ack: (string, string) -> (), -- notice id, outcome (lib/notify.luau)
	roles_request: (string, (({ string }?, string?) -> ())?) -> (),
	focus_manager: (string?, string?) -> (),
	changed: () -> (),
	check_conditions: (string, (cond_eval.Verdict) -> ()) -> (),
}

-- Where a request came from: the sending window, and the transport ("message" or "file").
export type Origin = { window: string?, via: string }
export type Reply = { [string]: any }
export type Respond = (Reply) -> ()
type Op = ({ [string]: any }, Origin, Respond, Handlers) -> ()

local ops = {}

ops.PROTOCOL = 1

local GENERIC = "Agent Scheduler couldn't do that. Try again."
local NOT_RUNNING = "Agent Scheduler couldn't start on this computer. Check Settings › Setup."

-- The order a job's field errors are reported in, as the manager form lists them.
local FIELD_ORDER = {
	"name", "prompt", "when", "on.job", "on.pattern", "on",
	"only_when.branch", "only_when.folders", "only_when.days", "only_when.hours", "only_when.limits", "only_when.script",
	"only_when.ask", "only_when.ask_role",
	"role", "profile", "extensions", "session", "cwd", "approval", "overlap", "max_runtime_s", "catch_up", "max_cost", "untrusted_project",
	"notify",
}

local NOTICE_OUTCOMES: { [string]: boolean } = { posted = true, toasted = true, skipped = true, removed = true }

-- runner.run_now's refusals: the code a caller can act on, and the sentence it shows.
local RUN_REFUSED: { [string]: { string } } = {
	["Resume all jobs to run."] = { "paused_all", "All jobs are paused. Resume them to run this one." },
	["Agent Scheduler can't use its data right now. Check Setup."] = { "data", "Agent Scheduler can't use its data right now. Check Settings › Setup." },
	["That job no longer exists."] = { "no_job", "That job no longer exists." },
	["A run is already in progress."] = { "already_running", "A run is already in progress." },
	["Agent Scheduler can't write its data right now."] = { "data", "Agent Scheduler can't write its data right now. Check Settings › Setup." },
}

-- Paused for a reason the user has to look at (Needs fixing in the manager).
local FIX_REASONS: { [string]: boolean } = { blocked = true, failures = true, conditions = true }

-- job_edit: the fields changed directly, and the type each takes. Any other field needs the manager.
local EDIT_TYPES: { [string]: string } = {
	enabled = "boolean",
	name = "string",
	when = "string",
	role = "string",
	profile = "string",
	session = "string",
	quiet_ok = "boolean",
	notify_results = "boolean",
}
local EDIT_TYPE_COPY: { [string]: string } = {
	enabled = "enabled must be true or false.",
	name = "name must be text.",
	when = "when must be text.",
	role = "role must be text.",
	profile = "profile must be text.",
	session = "session must be text.",
	quiet_ok = "quiet_ok must be true or false.",
	notify_results = "notify_results must be true or false.",
}
-- job_edit: the fields that restrict a run apply at once only when the change restricts it further
-- (validate.restricts_only); clearing or raising the spend cap, or trusting the folder again, needs the manager.
local COST_TYPE_COPY = "max_cost must be a number of US dollars, or false to remove the spend cap."
local TRUST_TYPE_COPY = "untrusted_project must be true or false."
local ON_TYPE_COPY = "on must be a table of fields, like {event = \"command\", pattern = \"npm test\"}, or false to remove it."

-- A request's max_cost / untrusted_project, checked for type: (value, nil) or (nil, error sentence). max_cost may be
-- false to clear it; nil stays nil.
local function restriction_value(k: string, v: any): (any, string?)
	if v == nil then
		return nil, nil
	elseif k == "max_cost" then
		if v == false or type(v) == "number" then
			return v, nil
		end
		return nil, COST_TYPE_COPY
	end
	if type(v) == "boolean" then
		return v, nil
	end
	return nil, TRUST_TYPE_COPY
end

local function log_warn(...: any)
	local args = table.pack(...)
	pcall(function()
		(tern :: any).log.warn(table.unpack(args, 1, args.n))
	end)
end

local function array(t: { any }): any
	return (tern :: any).json.array(t)
end

local function home(): string
	return ((tern :: any).getenv("HOME") :: string?) or ""
end

local function str(v: unknown, max: number): string?
	if type(v) ~= "string" then
		return nil
	end
	if #v > max then
		return v:sub(1, max)
	end
	return v
end

-- `s` cut to `n` characters (UTF-8), never mid-character.
local function clip_chars(s: string, n: number): string
	local cut = utf8.offset(s, n + 1)
	if cut == nil or cut > #s then
		return s
	end
	return s:sub(1, cut - 1)
end

local function trim(s: string): string
	return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function fail(code: string, text: string): Reply
	return { ok = false, code = code, error = text }
end

local function first_error(errs: { [string]: string }, fallback: string): (string, string?)
	for _, f in ipairs(FIELD_ORDER) do
		if errs[f] ~= nil then
			return errs[f], f
		end
	end
	for k, v in pairs(errs) do
		return v, k
	end
	return fallback, nil
end

-- "No role @x here. Roles: …" when `cwd`'s roles under omp profile `profile` (nil: the default) are known and `role`
-- isn't one of them. A named profile is named in the sentence.
local function role_problem(cwd: string, role: string, profile: string?): string?
	local known = roles.cached(cwd, nil, profile)
	if known == nil or table.find(known, role) ~= nil then
		return nil
	end
	local list: { string } = {}
	for _, r in ipairs(known) do
		table.insert(list, "@" .. r)
	end
	if profile ~= nil then
		return string.format("No role @%s in omp profile %s here. Roles: %s", role, profile, table.concat(list, ", "))
	end
	return string.format("No role @%s here. Roles: %s", role, table.concat(list, ", "))
end

-- How much a run may do without asking, by approval mode: always_ask < write < yolo.
local APPROVAL_RANK: { [string]: number } = { always_ask = 1, write = 2, yolo = 3 }

local function invalid_entry(id: string): { [string]: any }?
	for _, bad in ipairs(jobs.invalid()) do
		if bad.id == id then
			return bad :: any
		end
	end
	return nil
end

-- The refusal for a job id that isn't a loaded job: one that needs fixing, or one that's gone.
local function missing_job(id: string?, gone: string): Reply
	local bad = if id ~= nil then invalid_entry(id) else nil
	if bad ~= nil then
		return fail("needs_fixing", tostring(bad.name) .. " needs fixing in the manager.")
	end
	return fail("no_job", gone)
end

local function run_id_of(p: { [string]: any }): string?
	local id = str(p.run_id, 120)
	if id ~= nil and id:match("^r_[%w_]+$") then
		return id
	end
	return nil
end

local function job_of(p: { [string]: any }): (any?, string?)
	local id = str(p.job_id, 20)
	local job = if id ~= nil then jobs.get(id) else nil
	return job, id
end

-- `fn` for a callback that answers later, outside ops.run's pcall: a raise in it answers `code = "error"`.
local function guarded<A...>(op: string, respond: Respond, fn: (A...) -> ()): (A...) -> ()
	return function(...: A...)
		local ok, err = pcall(fn, ...)
		if not ok then
			log_warn("ops: " .. op .. " failed", tostring(err))
			respond(fail("error", GENERIC))
		end
	end
end

-- The snapshot and "hot" a window reads: as last published, else (before this VM's first publish) as the previous
-- one left them.
local function published(): ({ [string]: any }?, { [string]: any }?)
	local snap, hot = snapshot.published()
	if snap == nil then
		local text = store.read_text("snapshot.json", const.CAP_SNAPSHOT)
		if text ~= nil then
			local ok, v = pcall(function()
				return (tern :: any).json.decode(text)
			end)
			snap = if ok and type(v) == "table" then v else nil
		end
	end
	if hot == nil then
		local ok, v = pcall(function()
			return (tern :: any).kv.get("hot")
		end)
		hot = if ok and type(v) == "table" then v else nil
	end
	return snap, hot
end

local function current_rev(): number
	local snap, hot = published()
	return tonumber(snap and snap.rev) or tonumber(hot and hot.rev) or 0
end

-- The job's row in the snapshot as last published.
local function snapshot_row(id: string): any?
	local snap = snapshot.published()
	for _, row: any in ipairs(snap and snap.jobs or {}) do
		if row.id == id then
			return row
		end
	end
	return nil
end

-- ---------- carly_create / script_create ----------

-- name derived from the prompt: first 5 words, lowercased, joined by "-", ≤ 40 chars, unique.
local function derive_name(prompt: string): string
	local words: { string } = {}
	for w in prompt:lower():gmatch("[%a%d]+") do
		table.insert(words, w)
		if #words == 5 then
			break
		end
	end
	local base = table.concat(words, "-"):sub(1, const.NAME_MAX):gsub("%-+$", "")
	if base == "" then
		base = "job"
	end
	local taken: { [string]: boolean } = {}
	for _, j in ipairs(jobs.list()) do
		taken[(j.name :: string):lower()] = true
		taken[validate.slug(j.name)] = true
	end
	local name = base
	local n = 1
	while taken[name] do
		n += 1
		local suffix = "-" .. tostring(n)
		name = base:sub(1, const.NAME_MAX - #suffix):gsub("%-+$", "") .. suffix
	end
	return name
end

-- A request's event trigger (`on`) with its `job` as a job id: callers may name the job instead, matched
-- case-insensitively when no job has that id. nil and false (no trigger) stay as they are; anything but a table is
-- refused with why. The trigger's own checks are validate.job's.
function ops.resolve_on(on: any): (any, string?)
	if on == nil or on == false then
		return on, nil
	elseif type(on) ~= "table" then
		return nil, ON_TYPE_COPY
	end
	local out = table.clone(on)
	if out.event == "job" and type(out.job) == "string" and jobs.get(out.job) == nil then
		local want = string.lower(trim(out.job))
		for _, j in ipairs(jobs.list()) do
			if string.lower(j.name) == want then
				out.job = j.id
				break
			end
		end
	end
	return out, nil
end

-- Whether two triggers are the same, field by field.
local function same_on(a: { [string]: any }, b: { [string]: any }): boolean
	for k, v in a do
		if b[k] ~= v then
			return false
		end
	end
	for k, v in b do
		if a[k] ~= v then
			return false
		end
	end
	return true
end

-- Who asked for a job: the stored creator, a script's own name, and how the notification names it.
type Creator = { created_by: string, source: string?, who: string }

-- The creation both kinds share. f: name, prompt, when, folder, role (strings, may be ""), on, only_when, quiet_ok,
-- notify_results, max_cost, untrusted_project, profile, approval, overlap, extensions, session, notify (raw request values). `approval` may be no
-- looser than the user's default approval. A job with `on` runs on that event instead of a
-- schedule, so its `when` stays empty. Always answers, now or once the folder check returns.
local function create_job(f: { [string]: any }, creator: Creator, respond: Respond, h: Handlers)
	local function failed(err: any)
		log_warn("ops: " .. creator.created_by .. "_create failed", tostring(err))
		respond(fail("error", "Agent Scheduler couldn't create the job."))
	end
	local ok, err = pcall(function()
		local prompt = f.prompt :: string
		local name = trim(f.name :: string)
		if name == "" then
			name = derive_name(prompt)
		end
		local role = trim(f.role :: string):gsub("^@", "")
		if role == "" then
			role = "default"
		end
		local folder = f.folder :: string
		local when = f.when :: string
		local now = os.time()
		local input: { [string]: any } = { name = name, prompt = prompt, when = when, role = role, cwd = folder }
		if f.on ~= nil and f.on ~= false then
			local on, onerr = ops.resolve_on(f.on)
			if onerr ~= nil then
				return respond(fail("invalid", onerr))
			end
			input.on = on
			if trim(when) == "" then
				input.when = nil
			end
		end
		if f.only_when ~= nil then
			local ow, owerr = conditions.from_fields(f.only_when)
			if ow == nil then
				return respond(fail("invalid", owerr or "only_when must be a table of fields."))
			end
			input.only_when = ow
		end
		if f.quiet_ok ~= nil then
			if type(f.quiet_ok) ~= "boolean" then
				return respond(fail("invalid", "quiet_ok must be true or false."))
			end
			input.quiet_ok = f.quiet_ok
		end
		if f.notify_results ~= nil then
			if type(f.notify_results) ~= "boolean" then
				return respond(fail("invalid", "notify_results must be true or false."))
			end
			input.notify_results = f.notify_results
		end
		for _, k in { "max_cost", "untrusted_project" } do
			local v, verr = restriction_value(k, f[k])
			if verr ~= nil then
				return respond(fail("invalid", verr))
			end
			input[k] = v
		end
		input.profile = f.profile
		input.overlap = f.overlap
		input.extensions = f.extensions
		input.session = f.session
		input.notify = f.notify
		if f.approval ~= nil then
			local default = tostring((jobs.settings().defaults or {}).approval or "yolo")
			local rank = APPROVAL_RANK[tostring(f.approval)]
			if rank ~= nil and rank > (APPROVAL_RANK[default] or 1) then
				return respond(fail("invalid", string.format("approval can't be looser than your default, %s.", default)))
			end
			input.approval = f.approval
		end
		local vok, errs, norm = validate.job(input, {
			jobs = jobs.list(),
			now = now,
			home = home(),
			creating = true,
			defaults = jobs.settings().defaults,
			profile_exists = profiles.exists,
			path_exists = store.exists,
		})
		if not vok or norm == nil then
			return respond(fail("invalid", (first_error(errs, "Couldn't create the job."))))
		end
		local cwd = norm.cwd :: string
		-- the folder, checked asynchronously (user-controlled path)
		local spawned = pcall(function()
			(tern :: any).process.run({ "/bin/test", "-d", cwd }, { timeout_ms = 3000 }, function(r: any)
				local cok, cerr = pcall(function()
					if r.status ~= 0 then
						return respond(fail("no_folder", "That folder doesn't exist: " .. folder))
					end
					local bad_role = role_problem(cwd, role, if type(norm.profile) == "string" then norm.profile else nil)
					if bad_role ~= nil then
						return respond(fail("no_role", bad_role))
					end
					local job, cerrs = jobs.create(input, prompt, creator.created_by, os.time(), creator.source)
					if job == nil then
						return respond(fail("invalid", (first_error(cerrs or {}, "Couldn't create the job."))))
					end
					h.changed() -- recompute + publish the snapshot before the window sees the reply
					local st = jobs.state(job.id)
					local on: any = if type(job.on) == "table" then job.on else nil
					local nxt = if on ~= nil then "on its event" else "manual only"
					if on == nil and type(st.next_run) == "number" then
						local dok, d = pcall(function()
							return timefmt.stamp(st.next_run)
						end)
						if dok and type(d) == "string" then
							nxt = d
						end
					end
					local folder_label = validate.tilde(job.cwd, home())
					local approval = const.APPROVAL_LABEL[tostring(job.approval)] or tostring(job.approval)
					-- a banner works without any window open; the job is live and may run commands. It
					-- follows the new job's system_notification (defaults already applied), as run banners do.
					if job.system_notification ~= false and creator.who ~= "" then
						pcall(notify.plain, "Agent Scheduler", string.format("%s scheduled %s · %s · %s", creator.who, tostring(job.name), approval, folder_label))
					end
					respond({
						ok = true,
						job_id = job.id,
						name = job.name,
						when = jobs.describe(job), -- an event job's trigger sentence
						next = nxt,
						next_at = if on == nil and type(st.next_run) == "number" then st.next_run else nil,
						on = on, -- only for an event job
						folder = folder_label,
						role = "@" .. tostring(job.role),
						profile = job.profile, -- only for a named omp profile
						extensions = job.extensions, -- only when set
						session = job.session, -- only when set
						notify = job.notify,
						approval = approval,
						overlap = job.overlap,
						only_when = if #conditions.describe(job.conditions) > 0 then conditions.describe(job.conditions) else "always",
						quiet_ok = job.quiet_ok == true,
						notify_results = if job.notify_results == true then true else nil, -- only when on
						source = creator.source,
						max_cost = job.max_cost, -- only when set
						untrusted_project = if job.untrusted_project == true then true else nil,
					})
				end)
				if not cok then
					failed(cerr)
				end
			end)
		end)
		if not spawned then
			respond(fail("error", "Agent Scheduler couldn't check that folder."))
		end
	end)
	if not ok then
		failed(err)
	end
end

-- ---------- job_edit ----------

local function sorted_keys(t: { [string]: any }): { string }
	local out: { string } = {}
	for k in pairs(t) do
		table.insert(out, tostring(k))
	end
	table.sort(out)
	return out
end

local function needs_form(job: any, changes: any): Reply
	local ok, text = pcall(function()
		return (tern :: any).json.encode(changes)
	end)
	local r = fail("needs_form", "That change needs the manager.")
	r.args = array({ "edit", tostring(job.cwd or ""), tostring(job.id or ""), if ok and type(text) == "string" then text else "{}" })
	return r
end

local function job_edit(p: { [string]: any }, _origin: Origin, respond: Respond, h: Handlers)
	local id = str(p.job_id, 20)
	local job = if id ~= nil then jobs.get(id) else nil
	local changes = p.changes
	if job == nil then
		local bad = if id ~= nil then invalid_entry(id) else nil
		if bad ~= nil then
			-- it needs fixing in the manager before anything else
			local raw: any = bad.raw
			return respond(needs_form({ id = bad.id, cwd = if type(raw) == "table" and type(raw.cwd) == "string" then raw.cwd else "" }, changes))
		end
		return respond(fail("no_job", "That job doesn't exist any more."))
	end
	if type(changes) ~= "table" then
		return respond(fail("invalid", "Say what to change."))
	end
	local st = jobs.state(job.id)
	local fixing = job.enabled == false and FIX_REASONS[tostring(st.paused_reason)] == true
	for _, k in { "max_cost", "untrusted_project" } do
		local _, verr = restriction_value(k, changes[k])
		if verr ~= nil then
			return respond(fail("invalid", verr))
		end
	end
	-- an event trigger applies at once: it changes when the job runs, not what a run may do
	local on, onerr = ops.resolve_on(changes.on)
	if onerr ~= nil then
		return respond(fail("invalid", onerr))
	end
	for k in pairs(changes) do
		if k == "on" then
			if fixing then
				return respond(needs_form(job, changes))
			end
		elseif k == "max_cost" or k == "untrusted_project" then
			if fixing or not validate.restricts_only(job, k, changes[k]) then
				return respond(needs_form(job, changes))
			end
		elseif EDIT_TYPES[k :: string] == nil or (fixing and k ~= "enabled") then
			return respond(needs_form(job, changes))
		end
	end
	for _, k in ipairs(sorted_keys(changes)) do
		if EDIT_TYPES[k] ~= nil and type(changes[k]) ~= EDIT_TYPES[k] then
			return respond(fail("invalid", EDIT_TYPE_COPY[k]))
		end
	end
	-- only what differs: an unchanged field isn't recorded as changed
	local input: { [string]: any } = {}
	if changes.enabled ~= nil and changes.enabled ~= (job.enabled ~= false) then
		input.enabled = changes.enabled
	end
	if changes.name ~= nil and trim(changes.name) ~= job.name then
		input.name = changes.name
	end
	-- switching between a schedule and an event clears the other
	local had_on = type(job.on) == "table"
	if on == false then
		if had_on then
			input.on = false
		end
	elseif on ~= nil and not (had_on and same_on(job.on, on)) then
		input.on = on
	end
	-- the same words on a finished one-shot mean a new time ("tomorrow 9am" again)
	local finished_once = job.schedule.kind == "once" and st.done == true
	if changes.when ~= nil and (finished_once or trim(changes.when) ~= trim(tostring(job.schedule.input or ""))) then
		input.when = changes.when
		if finished_once then
			input.new_time = true
		end
		if had_on and on == nil then
			input.on = false
		end
	end
	if changes.role ~= nil then
		local role = trim(changes.role):gsub("^@", "")
		if role == "" then
			role = "default"
		end
		if role ~= job.role then
			input.role = role
		end
	end
	if changes.profile ~= nil then
		local profile = trim(changes.profile)
		if profile == "" then
			profile = "default"
		end
		if profile ~= (job.profile or "default") then
			input.profile = profile
		end
	end
	if changes.session ~= nil then
		local session = trim(changes.session)
		if session ~= (if type(job.session) == "string" then job.session else "") then
			input.session = if session == "" then false else session
		end
	end
	if changes.quiet_ok ~= nil and changes.quiet_ok ~= (job.quiet_ok == true) then
		input.quiet_ok = changes.quiet_ok
	end
	if changes.notify_results ~= nil and changes.notify_results ~= (job.notify_results == true) then
		input.notify_results = changes.notify_results
	end
	if changes.max_cost ~= nil then
		local v = if changes.max_cost == 0 then false else changes.max_cost
		if v ~= (if type(job.max_cost) == "number" then job.max_cost else false) then
			input.max_cost = v
		end
	end
	if changes.untrusted_project ~= nil and changes.untrusted_project ~= (job.untrusted_project == true) then
		input.untrusted_project = changes.untrusted_project
	end
	if next(input) ~= nil then
		local now = os.time()
		-- the form's checks, reported in the form's order
		local _, verrs = validate.job(input :: any, {
			jobs = jobs.list(),
			self_id = job.id,
			now = now,
			home = home(),
			defaults = jobs.settings().defaults,
			profile_exists = profiles.exists,
		})
		local p_raw: any = if input.profile ~= nil then input.profile else job.profile
		local profile: string? = if type(p_raw) == "string" and p_raw ~= "default" then p_raw else nil
		local role_now = input.role or (if input.profile ~= nil then job.role else nil)
		if verrs.role == nil and verrs.profile == nil and role_now ~= nil and role_now ~= "default" then
			-- a role the folder doesn't have under the job's profile, when known
			verrs.role = role_problem(tostring(job.cwd), role_now :: string, profile) :: any
		end
		local errs: { [string]: string }? = verrs
		local saved: any = nil
		if next(verrs) == nil then
			local who = if p.who == "carly" then "carly" else "palette"
			local keys = sorted_keys(input)
			local nt = table.find(keys, "new_time")
			if nt ~= nil then
				table.remove(keys, nt)
			end
			saved, errs = jobs.update(job.id, input :: any, nil, now, { who = who, at = now, keys = keys })
		end
		if saved == nil then
			local text, field = first_error(errs or {}, "Couldn't save the job. Check the data folder is writable.")
			local r = fail("invalid", text)
			r.field = field
			return respond(r)
		end
		h.changed()
	end
	respond({ ok = true, job = snapshot_row(job.id) })
end

-- ---------- script_list / script_pause / script_resume / script_run_now ----------

-- The jobs a script's request may change (script_pause, script_resume, script_run_now): those a script made with the
-- request's `source`; a request without one, those a script made without one. `job_id` picks one of them, else
-- `source` takes them all. (nil, the refusal) when the job isn't there or isn't the source's.
local function own_jobs(p: { [string]: any }): ({ any }?, Reply?)
	local source: string? = p.source
	local function mine(job: any): boolean
		return job.created_by == "script" and job.created_source == source
	end
	local id: string? = p.job_id
	if id ~= nil then
		local job = jobs.get(id)
		if job == nil then
			return nil, missing_job(id, string.format("No job %s.", id))
		elseif not mine(job) then
			local who = if source ~= nil then source else "a script without a source"
			return nil, fail("not_yours", string.format("Job %s wasn't made by %s.", id, who))
		end
		return { job }, nil
	elseif source == nil then
		return nil, fail("invalid", "Give job_id or source.")
	end
	local list: { any } = {}
	for _, job in ipairs(jobs.list()) do
		if mine(job) then
			table.insert(list, job)
		end
	end
	return list, nil
end

-- Why a script request left a job as it was: "active", "finished" (a one-shot that ran) or its pause reason ("user",
-- "failures", "conditions", "blocked", or "script" when another source paused it).
local function left_because(job: any): string
	local st = jobs.state(job.id)
	if job.enabled ~= false then
		return "active"
	elseif st.done == true then
		return "finished"
	end
	return if type(st.paused_reason) == "string" then st.paused_reason else "paused"
end

-- One job as script_list answers it.
local function list_entry(job: any): { [string]: any }
	local st = jobs.state(job.id)
	local enabled = job.enabled ~= false
	local last: any = st.last_run
	return {
		job_id = job.id,
		name = job.name,
		source = job.created_source,
		enabled = enabled,
		paused_reason = if enabled then nil else st.paused_reason,
		paused_by = if not enabled and st.paused_reason == "script" then st.paused_by else nil,
		finished = if st.done == true then true else nil,
		when = jobs.describe(job),
		on = if type(job.on) == "table" then job.on else nil,
		next_at = if enabled and type(st.next_run) == "number" then st.next_run else nil,
		profile = job.profile,
		session = job.session,
		last_run = if type(last) == "table" then { run_id = last.run_id, state = last.state, ended = last.ended } else nil,
	}
end

-- The in-flight runs of `job_id` that have started (a run still waiting to launch is dropped by the pause itself).
local function started_runs(job_id: string): { string }
	local out: { string } = {}
	for _, id in ipairs(jobs.inflight()) do
		local run = ledger.get(id)
		if run ~= nil and run.job_id == job_id and run.state ~= "scheduled" then
			table.insert(out, id)
		end
	end
	return out
end

-- ---------- the ops ----------

local version: string? = nil

local OPS: { [string]: Op } = {
	hello = function(_p, _origin, respond, _h)
		if version == nil then
			version = manifest.version()
		end
		local os_ok, os_name = pcall(function()
			return (tern :: any).runtime.os
		end)
		respond({ ok = true, protocol = ops.PROTOCOL, version = version, os = if os_ok then os_name else nil })
	end,

	sync = function(p, _origin, respond, _h)
		local snap, hot = published()
		if snap == nil or hot == nil then
			return respond(fail("not_ready", "Agent Scheduler is still starting. Try again in a moment."))
		end
		local rev = tonumber(snap.rev) or tonumber(hot.rev) or 0
		respond({ ok = true, rev = rev, hot = hot, snap = if p.rev ~= rev then snap else nil })
	end,

	job_edit = job_edit,

	run_now = function(p, origin, respond, h)
		local job, id = job_of(p)
		if job == nil then
			return respond(missing_job(id, "That job no longer exists."))
		end
		local ok, why = h.run_now(job.id, origin.window)
		if ok then
			return respond({ ok = true })
		end
		local known = RUN_REFUSED[why or ""]
		respond(fail(if known ~= nil then known[1] else "refused", if known ~= nil then known[2] else why or GENERIC))
	end,

	pause = function(p, _origin, respond, h)
		local job, id = job_of(p)
		if job == nil then
			return respond(missing_job(id, "That job no longer exists."))
		end
		if job.enabled ~= false then
			jobs.pause(job.id, "user") -- takes effect in memory even when the save fails
			h.changed()
		end
		respond({ ok = true, enabled = false })
	end,

	resume = function(p, _origin, respond, h)
		local job, id = job_of(p)
		if job == nil then
			return respond(missing_job(id, "That job no longer exists."))
		end
		if job.enabled == false then
			local resumed = jobs.resume(job.id, os.time())
			h.changed()
			if not resumed then
				return respond(fail("data", "Couldn't resume it. Check that the data folder is writable."))
			end
		end
		respond({ ok = true, enabled = true })
	end,

	pause_all = function(_p, _origin, respond, h)
		jobs.set_paused_all(true)
		h.changed()
		respond({ ok = true, paused_all = true })
	end,

	resume_all = function(_p, _origin, respond, h)
		jobs.set_paused_all(false)
		h.changed()
		respond({ ok = true, paused_all = false })
	end,

	stop_run = function(p, _origin, respond, h)
		local id = run_id_of(p)
		if id == nil or not h.stop(id) then
			return respond(fail("no_run", "That run has already ended."))
		end
		respond({ ok = true })
	end,

	focus_run = function(p, origin, respond, h)
		local id = run_id_of(p)
		if id == nil or not h.focus_run(id, origin.window) then
			return respond(fail("no_run", "That run no longer exists."))
		end
		respond({ ok = true })
	end,

	open_run = function(p, origin, respond, h)
		local id = run_id_of(p)
		if id == nil then
			return respond(fail("no_run", "That run no longer exists."))
		end
		h.open_run(id, origin.window, guarded("open_run", respond, function(ok: boolean, err: string?, elsewhere: boolean?)
			if ok then
				respond({ ok = true, elsewhere = elsewhere == true })
			else
				respond(fail("open_failed", err or "Couldn't open the run."))
			end
		end))
	end,

	ack_failed = function(p, _origin, respond, h)
		local id = run_id_of(p)
		if id == nil then
			return respond(fail("no_run", "That run no longer exists."))
		end
		h.ack_failed(id)
		respond({ ok = true })
	end,

	-- A window's answer for a notification it was given: `<run id>:<transition>`, and what it did.
	notice_ack = function(p, _origin, respond, h)
		local id = str(p.id, 160)
		local outcome = str(p.outcome, 20)
		if id == nil or not id:match("^r_[%w_]+:[%w_]+$") or not NOTICE_OUTCOMES[outcome or ""] then
			return respond(fail("invalid", "That notification isn't known."))
		end
		h.notice_ack(id, outcome :: string)
		respond({ ok = true })
	end,

	-- Re-reads the roles of a job's folder; answers with them.
	roles_request = function(p, _origin, respond, h)
		local cwd = str(p.cwd, 1100)
		local used = false
		for _, j in ipairs(jobs.list()) do
			if cwd ~= nil and j.cwd == cwd then
				used = true
				break
			end
		end
		if not used or cwd == nil then
			return respond(fail("no_job", "No job uses that folder."))
		end
		h.roles_request(cwd, guarded("roles_request", respond, function(list: { string }?, why: string?)
			if list ~= nil then
				respond({ ok = true, roles = array(table.clone(list)) })
			elseif why == "omp_missing" then
				respond(fail("no_omp", "Agent Scheduler can't find omp. Check Settings › Setup."))
			else
				respond(fail("roles", "Couldn't read the roles for that folder."))
			end
		end))
	end,

	focus_manager = function(p, origin, respond, h)
		local block = p.block
		if type(block) == "number" then
			block = string.format("%.0f", block)
		end
		h.focus_manager(if type(block) == "string" and string.match(block, "^%d+$") and #block <= 24 then block else nil, origin.window)
		respond({ ok = true })
	end,

	-- Carly's request: lenient (over-long text is cut), with Carly's own prompt cap.
	carly_create = function(p, _origin, respond, h)
		local prompt = type(p.prompt) == "string" and p.prompt or ""
		if #prompt > const.CARLY_PROMPT_MAX then
			return respond(fail("invalid", "That prompt is too long for Carly. Use the manager."))
		end
		create_job({
			name = str(p.name, 200) or "",
			prompt = prompt,
			when = str(p.when, 200) or "",
			folder = str(p.folder, 1100) or "",
			role = str(p.role, 100) or "",
			profile = str(p.profile, 100),
			session = str(p.session, 100),
			on = p.on,
			only_when = p.only_when,
			quiet_ok = p.quiet_ok,
			notify_results = p.notify_results,
			max_cost = p.max_cost,
			untrusted_project = p.untrusted_project,
		}, { created_by = "carly", who = "Carly" }, respond, h)
	end,

	-- The palette's Quick add: one line split into when (or an event trigger, `on`) and prompt, in the focused pane's
	-- folder, with job_add's defaults. The user made it, so no banner: the palette shows the answer.
	quick_create = function(p, _origin, respond, h)
		local prompt = if type(p.prompt) == "string" then p.prompt else ""
		if trim(prompt) == "" then
			return respond(fail("invalid", "Write what the agent should do."))
		elseif #prompt > const.CARLY_PROMPT_MAX then
			return respond(fail("invalid", "That's too long for Quick add. Use New job in the manager."))
		end
		create_job({
			name = "",
			prompt = prompt,
			when = str(p.when, 200) or "",
			folder = str(p.folder, 1100) or "",
			role = "",
			on = p.on,
		}, { created_by = "user", who = "" }, respond, h)
	end,

	-- The public request; intents.luau has already refused unknown and mistyped fields (docs/script-api.md).
	script_create = function(p, _origin, respond, h)
		local source: string? = p.source
		create_job({
			name = p.name or "",
			prompt = p.prompt or "",
			when = p.when or "",
			folder = p.folder or "",
			role = p.role or "",
			profile = p.profile,
			approval = p.approval,
			overlap = p.overlap,
			on = p.on,
			only_when = p.only_when,
			quiet_ok = p.quiet_ok,
			notify_results = p.notify_results,
			max_cost = p.max_cost,
			untrusted_project = p.untrusted_project,
			extensions = p.extensions,
			session = p.session,
			notify = p.notify,
		}, { created_by = "script", source = source, who = source or "A script" }, respond, h)
	end,

	-- The public requests below (docs/script-api.md); intents.luau has already refused unknown and mistyped fields.
	-- Jobs by `job_id`, or every job a script made with `source` (both: that job, if that source made it), or every
	-- job; at most SCRIPT_LIST_MAX, in the manager's creation order.
	script_list = function(p, _origin, respond, _h)
		local id: string? = p.job_id
		local source: string? = p.source
		local list: { any } = {}
		for _, job in ipairs(jobs.list()) do
			if (id == nil or job.id == id) and (source == nil or (job.created_by == "script" and job.created_source == source)) then
				if #list >= const.SCRIPT_LIST_MAX then
					break
				end
				table.insert(list, list_entry(job))
			end
		end
		if id ~= nil and #list == 0 then
			return respond(missing_job(id, string.format("No job %s%s.", id, if source ~= nil then " from " .. source else "")))
		end
		respond({ ok = true, jobs = array(list) })
	end,

	-- Pauses the source's jobs (own_jobs) with reason "script", the source kept as paused_by: the manager shows
	-- "Paused by <source>" and its Resume undoes it. A job already paused for another reason (or a finished one-shot)
	-- is left paused as it is. stop_running: also stops the runs in progress of every one of those jobs, skipped ones
	-- included (a one-shot's run goes on after the job finished), as the manager's Stop does.
	script_pause = function(p, _origin, respond, h)
		local list, refused = own_jobs(p)
		if list == nil then
			return respond(refused :: Reply)
		end
		local source: string? = p.source
		local paused, skipped, stopped = {}, {}, {}
		for _, job in ipairs(list) do
			local st = jobs.state(job.id)
			local mine = job.enabled ~= false or (st.paused_reason == "script" and st.paused_by == source)
			if job.enabled ~= false then
				jobs.pause(job.id, "script", source) -- takes effect in memory even when the save fails
			end
			if mine then
				table.insert(paused, job.id)
			else
				table.insert(skipped, { job_id = job.id, reason = left_because(job) })
			end
			if p.stop_running == true then
				for _, run_id in ipairs(started_runs(job.id)) do
					if h.stop(run_id) then
						table.insert(stopped, run_id)
					end
				end
			end
		end
		h.changed()
		respond({
			ok = true,
			paused = array(paused),
			skipped = array(skipped),
			stopped = if p.stop_running == true then array(stopped) else nil,
		})
	end,

	-- Resumes the source's jobs (own_jobs) that a script_pause from the same source paused, and only those: a job the
	-- user paused, or one paused after failures or by its conditions, is listed under skipped with why.
	script_resume = function(p, _origin, respond, h)
		local list, refused = own_jobs(p)
		if list == nil then
			return respond(refused :: Reply)
		end
		local source: string? = p.source
		local resumed, skipped = {}, {}
		for _, job in ipairs(list) do
			local st = jobs.state(job.id)
			if job.enabled == false and st.done ~= true and st.paused_reason == "script" and st.paused_by == source then
				if jobs.resume(job.id, os.time()) then
					table.insert(resumed, job.id)
				else
					table.insert(skipped, { job_id = job.id, reason = "data" }) -- the data folder isn't writable
				end
			else
				table.insert(skipped, { job_id = job.id, reason = left_because(job) })
			end
		end
		h.changed()
		respond({ ok = true, resumed = array(resumed), skipped = array(skipped) })
	end,

	-- Starts a run of the source's job `job_id` now, as the manager's Run now does (a paused job too), with its refusals.
	script_run_now = function(p, _origin, respond, h)
		if p.job_id == nil then
			return respond(fail("invalid", "Give job_id."))
		end
		local list, refused = own_jobs(p)
		if list == nil then
			return respond(refused :: Reply)
		end
		local ok, why, run_id = h.run_now(list[1].id, nil)
		if ok then
			return respond({ ok = true, run_id = run_id })
		end
		local known = RUN_REFUSED[why or ""]
		respond(fail(if known ~= nil then known[1] else "refused", if known ~= nil then known[2] else why or GENERIC))
	end,

	-- The public request (docs/script-api.md); intents.luau has already refused unknown and mistyped fields. The runs
	-- of job `job_id`, or of every job a script made with `source` (both: that job, if that source made it), newest
	-- first, from the ledger only.
	script_runs = function(p, _origin, respond, _h)
		local id: string? = p.job_id
		local source: string? = p.source
		local ids: { string } = {}
		if id ~= nil then
			local job = jobs.get(id)
			if job == nil or (source ~= nil and job.created_source ~= source) then
				return respond(fail("no_job", string.format("No job %s%s.", id, if source ~= nil then " from " .. source else "")))
			end
			table.insert(ids, id)
		elseif source ~= nil then
			for _, job in ipairs(jobs.list()) do
				if job.created_by == "script" and job.created_source == source then
					table.insert(ids, job.id)
				end
			end
		else
			return respond(fail("invalid", "Give job_id or source."))
		end
		local since = tonumber(p.since)
		local limit = tonumber(p.limit) or const.SCRIPT_RUNS_DEFAULT
		local list: { any } = {}
		for _, r in ipairs(ledger.recent_of(ids, math.huge)) do
			if #list >= limit then
				break
			end
			local at = math.max(tonumber(r.created) or 0, tonumber(r.ended) or 0)
			if since == nil or at >= since then
				table.insert(list, {
					run_id = r.run_id,
					job_id = r.job_id,
					job_name = r.job_name,
					state = r.state,
					reason_code = r.reason_code,
					trigger = r.trigger,
					slot = r.slot,
					created = r.created,
					started = r.started,
					ended = r.ended,
					session_id = r.session_id,
					session_file = r.session_file,
					profile = r.profile,
					extensions = if type(r.extensions) == "table" then array(table.clone(r.extensions :: { any })) else nil,
					cost = r.cost,
					summary = if type(r.summary) == "string" then clip_chars(r.summary, const.SCRIPT_RUNS_SUMMARY_MAX) else nil,
				})
			end
		end
		respond({ ok = true, runs = array(list) })
	end,

	-- Carly's job_runs: the job's newest runs (1–20, default 5), from its ledger, newest first.
	job_runs = function(p, _origin, respond, _h)
		local job, id = job_of(p)
		if job == nil then
			return respond(missing_job(id, "That job no longer exists."))
		end
		local n = math.clamp(math.floor(tonumber(p.limit) or 5), 1, 20)
		local list: { any } = {}
		for _, r in ipairs(ledger.recent(job.id, n)) do
			table.insert(list, {
				run_id = r.run_id,
				state = r.state,
				at = r.ended or r.started or r.slot or r.created,
				trigger = r.trigger,
				summary = r.summary,
				reason = r.reason,
				cost = r.cost,
			})
		end
		respond({ ok = true, runs = array(list) })
	end,

	check_conditions = function(p, _origin, respond, h)
		local job = job_of(p)
		if job == nil then
			return respond(fail("no_job", "That job no longer exists."))
		end
		h.check_conditions(job.id, guarded("check_conditions", respond, function(v: cond_eval.Verdict)
			local list: { any } = {}
			for _, r in ipairs(v.results or {}) do
				table.insert(list, { condition = r.label, result = r.result, text = r.text })
			end
			respond({ ok = true, pass = v.ok == true, conditions = array(list) })
		end))
	end,
}

-- Runs op `op` and answers through `respond` exactly once: a raise (now, or in a `guarded` callback) answers
-- `code = "error"`, and any later answer is dropped.
function ops.run(op: string, p: { [string]: any }, origin: Origin, respond: Respond, h: Handlers)
	local answered = false
	local function once(r: Reply)
		if answered then
			return
		end
		answered = true
		local ok, err = pcall(respond, r)
		if not ok then
			log_warn("ops: answering " .. op .. " failed", tostring(err))
		end
	end
	local fn = OPS[op]
	-- each op has one transport: the file kinds (the public script API, docs/script-api.md) by file, the rest by message
	if fn == nil or (const.INTENT_KINDS[op] == true) ~= (origin.via == "file") then
		return once(fail("unknown_op", "Agent Scheduler here doesn't know that request. Update it."))
	end
	local ok, err = pcall(fn, p, origin, once, h)
	if not ok then
		log_warn("ops: " .. op .. " failed", tostring(err))
		once(fail("error", GENERIC))
	end
end

-- A message's reply as the window gets it: rev on success, code and error on failure.
local function finish(r: Reply): Reply
	if r.ok == true then
		if r.rev == nil then
			r.rev = current_rev()
		end
	else
		r.ok = false
		r.code = if type(r.code) == "string" then r.code else "error"
		r.error = if type(r.error) == "string" then r.error else GENERIC
	end
	return r
end

-- Answers one message (`tern.on("message")`). Returns the reply when it's ready now; otherwise answers later with
-- `ev:reply`. `h` nil: the runner didn't start, and every op says so.
function ops.message(ev: any, h: Handlers?): Reply?
	if h == nil then
		return fail("not_running", NOT_RUNNING)
	end
	local data = ev.data
	if type(data) ~= "table" or type(data.op) ~= "string" then
		return fail("bad_request", "Agent Scheduler couldn't read that request.")
	end
	local origin: Origin = { window = if type(ev.window) == "string" then ev.window else "", via = "message" }
	local now: Reply? = nil
	local later = false
	ops.run(data.op, data, origin, function(r: Reply)
		local out = finish(r)
		if later then
			ev:reply(out)
		else
			now = out
		end
	end, h)
	later = true
	return now
end

-- Registers the `message` hook. `handlers` returns the runner's handlers, nil while it isn't running. Call it before
-- the runner loads: a window that sends earlier hears "not running", never "no handler".
function ops.listen(handlers: () -> Handlers?)
	(tern :: any).on("message", function(ev: any, _cx: any): any
		local ok, r = pcall(function()
			return ops.message(ev, handlers())
		end)
		if ok then
			return r
		end
		log_warn("ops: message failed", tostring(r))
		return fail("error", GENERIC)
	end)
end

return ops
