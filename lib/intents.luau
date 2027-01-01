--!strict
-- lib/intents.luau : the file channel from a script to the host (EN §2.3 + plan overrides 8-9).
-- Files `intents/<t_ms13>-<win8>-<seq4>.json`, applied in name order inside a time budget and removed
-- after applying. Only the script_* kinds in const.INTENT_KINDS are applied: each runs lib/ops.luau's op (script_info
-- answers here, from this file's field tables) and answers through `replies/<reply>.json`. It is a public contract
-- (docs/script-api.md): add fields only as optional,
-- never rename or remove one. Windows reach the host by plugin messages (lib/ops.luau); files of any other
-- kind come from a window on an older version (0.13 and before) or are stale, and are dropped.
local const = require("./const")
local deeplink = require("./deeplink")
local manifest = require("./manifest")
local ops = require("./ops")
local store = require("./store")
local validate = require("./validate")

export type Handlers = ops.Handlers

local intents = {}

-- name -> os.time() of the first undecodable read (EN §2.3: retried for INTENT_RETRY_S, then dropped)
local first_failed: { [string]: number } = {}

local function log_warn(...: any)
	local args = table.pack(...)
	pcall(function()
		(tern :: any).log.warn(table.unpack(args, 1, args.n))
	end)
end

local function reply_id(v: unknown): string?
	if type(v) == "string" and #v == 12 and v:match("^[a-z0-9]+$") then
		return v
	end
	return nil
end

-- ---------- replies ----------

-- A script polls for replies/<id>.json and reads it as soon as it exists (docs/script-api.md), and tern.fs.write
-- truncates then writes, off the thread: so the reply is written under tmp/ and, once that settled, renamed into
-- replies/ by /bin/mv (rename(2) is atomic on one file system, and tern.fs has no rename). A script sees no file or
-- the whole reply. Only if the rename can't run is the reply written in place.
local function write_reply(id: string, tbl: { [string]: any })
	tbl.format = 1
	local text = (tern :: any).json.encode(tbl)
	local rel = "replies/" .. id .. ".json"
	local tmp = "tmp/reply-" .. id .. ".json"
	local function in_place()
		store.remove(tmp)
		store.write_text(rel, text)
	end
	store.write_text(tmp, text, function(ok)
		if not ok then
			return in_place()
		end
		store.mkdirs("replies")
		local started = pcall(function()
			(tern :: any).process.run({ "/bin/mv", "-f", store.path(tmp), store.path(rel) }, { timeout_ms = 10000 }, function(r: any)
				if type(r) ~= "table" or r.status ~= 0 then
					log_warn("intents: couldn't move the reply into place", id, tostring(type(r) == "table" and r.stderr or ""))
					in_place()
				end
			end)
		end)
		if not started then
			in_place()
		end
	end)
end

local function reply_error(id: string, text: string)
	write_reply(id, { ok = false, error = text })
end

-- ---------- script_create ----------

-- The public request (docs/script-api.md): strict, so a misspelt or unsupported field (cwd, …) fails loudly instead of quietly making a job the caller didn't ask for.
local SCRIPT_FIELDS: { [string]: boolean } = {
	format = true, kind = true, reply = true, expires = true, source = true,
	name = true, prompt = true, when = true, folder = true, role = true, quiet_ok = true, only_when = true,
	max_cost = true, untrusted_project = true, notify_results = true, on = true,
	profile = true, approval = true, overlap = true, extensions = true, session = true, notify = true,
}
local SCRIPT_TEXT = { "name", "prompt", "when", "folder", "role", "source", "profile", "approval", "overlap", "session", "notify" }

-- A JSON array of strings (an empty one too).
local function text_list(v: unknown): boolean
	if type(v) ~= "table" then
		return false
	end
	local t = v :: { [any]: any }
	local n = 0
	for _, s in pairs(t) do
		if type(s) ~= "string" then
			return false
		end
		n += 1
	end
	return n == #t
end

local function unknown_field(p: { [string]: any }, allowed: { [string]: boolean }): string?
	local keys: { string } = {}
	for k in pairs(p) do
		table.insert(keys, tostring(k))
	end
	table.sort(keys)
	for _, k in ipairs(keys) do
		if not allowed[k] then
			return string.format("Unknown field “%s”.", k)
		end
	end
	return nil
end

local function script_problem(p: { [string]: any }): string?
	local unknown = unknown_field(p, SCRIPT_FIELDS)
	if unknown ~= nil then
		return unknown
	end
	for _, k in ipairs(SCRIPT_TEXT) do
		if p[k] ~= nil and type(p[k]) ~= "string" then
			return k .. " must be text."
		end
	end
	if p.expires ~= nil and type(p.expires) ~= "number" then
		return "expires must be a number (unix seconds)."
	end
	if p.max_cost ~= nil and type(p.max_cost) ~= "number" then
		return "max_cost must be a number of US dollars."
	end
	if p.untrusted_project ~= nil and type(p.untrusted_project) ~= "boolean" then
		return "untrusted_project must be true or false."
	end
	if p.notify_results ~= nil and type(p.notify_results) ~= "boolean" then
		return "notify_results must be true or false."
	end
	if p.on ~= nil and (type(p.on) ~= "table" or p.on[1] ~= nil) then
		return "on must be an object, like {\"event\": \"command\", \"pattern\": \"npm test\"}."
	end
	if p.extensions ~= nil and not text_list(p.extensions) then
		return "extensions must be a list of full paths."
	end
	if p.source ~= nil and validate.source(p.source) == nil then
		return "source: use 1 to 24 letters, digits, - or _."
	end
	return nil
end

-- Job files (lib/jobfile.luau) are held to the same checks.
intents.script_problem = script_problem

-- ---------- script_runs ----------

-- The public request (docs/script-api.md), as strict as script_create's. Which job and the run list are lib/ops.luau's.
local RUNS_FIELDS: { [string]: boolean } = {
	format = true, kind = true, reply = true, expires = true,
	job_id = true, source = true, since = true, limit = true,
}

local function runs_problem(p: { [string]: any }): string?
	local unknown = unknown_field(p, RUNS_FIELDS)
	if unknown ~= nil then
		return unknown
	end
	if p.job_id ~= nil and type(p.job_id) ~= "string" then
		return "job_id must be text."
	end
	if p.source ~= nil and validate.source(p.source) == nil then
		return "source: use 1 to 24 letters, digits, - or _."
	end
	if p.since ~= nil and type(p.since) ~= "number" then
		return "since must be a number (unix seconds)."
	end
	local limit = p.limit
	if limit ~= nil and (type(limit) ~= "number" or limit % 1 ~= 0 or limit < 1 or limit > const.SCRIPT_RUNS_MAX) then
		return string.format("limit must be a whole number from 1 to %d.", const.SCRIPT_RUNS_MAX)
	end
	if p.expires ~= nil and type(p.expires) ~= "number" then
		return "expires must be a number (unix seconds)."
	end
	return nil
end

-- ---------- script_list / script_pause / script_resume / script_run_now / script_info ----------

-- The public requests (docs/script-api.md), as strict as script_create's. Which jobs a request may act on is
-- lib/ops.luau's (a request's `source` must have made them).
local LIST_FIELDS: { [string]: boolean } = {
	format = true, kind = true, reply = true, expires = true,
	job_id = true, source = true,
}
local PAUSE_FIELDS: { [string]: boolean } = {
	format = true, kind = true, reply = true, expires = true,
	job_id = true, source = true, stop_running = true,
}
local RESUME_FIELDS: { [string]: boolean } = {
	format = true, kind = true, reply = true, expires = true,
	job_id = true, source = true,
}
local RUN_NOW_FIELDS: { [string]: boolean } = {
	format = true, kind = true, reply = true, expires = true,
	job_id = true, source = true,
}
local INFO_FIELDS: { [string]: boolean } = {
	format = true, kind = true, reply = true, expires = true,
}

-- The checks these kinds share: no unknown field, job_id text, source as script_create takes it, expires a number,
-- stop_running true or false.
local function target_problem(allowed: { [string]: boolean }): ({ [string]: any }) -> string?
	return function(p: { [string]: any }): string?
		local unknown = unknown_field(p, allowed)
		if unknown ~= nil then
			return unknown
		end
		if p.job_id ~= nil and type(p.job_id) ~= "string" then
			return "job_id must be text."
		end
		if p.source ~= nil and validate.source(p.source) == nil then
			return "source: use 1 to 24 letters, digits, - or _."
		end
		if p.stop_running ~= nil and type(p.stop_running) ~= "boolean" then
			return "stop_running must be true or false."
		end
		if p.expires ~= nil and type(p.expires) ~= "number" then
			return "expires must be a number (unix seconds)."
		end
		return nil
	end
end

-- ---------- applying ----------

-- Per kind: the fields it accepts (what script_info lists), the field check, the reply when it fails unexpectedly, and
-- the reply when it came too late.
type Copy = { fields: { [string]: boolean }, problem: ({ [string]: any }) -> string?, failed: string, expired: string }
local KIND_COPY: { [string]: Copy } = {
	script_create = {
		fields = SCRIPT_FIELDS,
		problem = script_problem,
		failed = "Agent Scheduler couldn't create the job.",
		expired = "Timed out before Agent Scheduler could create it.",
	},
	script_runs = {
		fields = RUNS_FIELDS,
		problem = runs_problem,
		failed = "Agent Scheduler couldn't read the runs.",
		expired = "Timed out before Agent Scheduler could read the runs.",
	},
	script_list = {
		fields = LIST_FIELDS,
		problem = target_problem(LIST_FIELDS),
		failed = "Agent Scheduler couldn't list the jobs.",
		expired = "Timed out before Agent Scheduler could list the jobs.",
	},
	script_pause = {
		fields = PAUSE_FIELDS,
		problem = target_problem(PAUSE_FIELDS),
		failed = "Agent Scheduler couldn't pause the jobs.",
		expired = "Timed out before Agent Scheduler could pause the jobs.",
	},
	script_resume = {
		fields = RESUME_FIELDS,
		problem = target_problem(RESUME_FIELDS),
		failed = "Agent Scheduler couldn't resume the jobs.",
		expired = "Timed out before Agent Scheduler could resume the jobs.",
	},
	script_run_now = {
		fields = RUN_NOW_FIELDS,
		problem = target_problem(RUN_NOW_FIELDS),
		failed = "Agent Scheduler couldn't start the run.",
		expired = "Timed out before Agent Scheduler could start the run.",
	},
	script_info = {
		fields = INFO_FIELDS,
		problem = target_problem(INFO_FIELDS),
		failed = "Agent Scheduler couldn't describe itself.",
		expired = "Timed out before Agent Scheduler could answer.",
	},
}

local function sorted_keys(t: { [string]: any }): { string }
	local out: { string } = {}
	for k in pairs(t) do
		table.insert(out, k)
	end
	table.sort(out)
	return out
end

-- The kinds this version applies, in name order; dropped files name them.
local ACCEPTED = table.concat(sorted_keys(const.INTENT_KINDS), ", ")

-- script_info's answer: this version, the file format, the kinds it applies and each kind's accepted fields, from
-- the very tables the checks above use.
local function info(): { [string]: any }
	local fields: { [string]: any } = {}
	for _, kind in sorted_keys(const.INTENT_KINDS) do
		fields[kind] = (tern :: any).json.array(sorted_keys(KIND_COPY[kind].fields))
	end
	return {
		ok = true,
		version = manifest.version(),
		kinds = (tern :: any).json.array(sorted_keys(const.INTENT_KINDS)),
		fields = fields,
	}
end

-- One request of an accepted kind: without a valid reply id it is dropped; a refused field answers in the reply.
local function apply(kind: string, p: { [string]: any }, h: Handlers)
	local rid = reply_id(p.reply)
	if rid == nil then
		log_warn("intents: " .. kind .. " without a valid reply id")
		return
	end
	local reply: string = rid
	local copy = KIND_COPY[kind]
	local ok, problem = pcall(copy.problem, p)
	if not ok then
		log_warn("intents: " .. kind .. " failed", tostring(problem))
		pcall(reply_error, reply, copy.failed)
		return
	elseif problem ~= nil then
		pcall(reply_error, reply, problem)
		return
	end
	if kind == "script_info" then
		local iok, out = pcall(info)
		if not iok then
			log_warn("intents: script_info failed", tostring(out))
			pcall(reply_error, reply, copy.failed)
			return
		end
		write_reply(reply, out)
		return
	end
	ops.run(kind, p, { window = nil, via = "file" }, function(r: ops.Reply)
		-- the reply file's fields: no code or rev
		local out = table.clone(r)
		out.code = nil
		out.rev = nil
		if kind == "script_create" and out.ok == true then
			out.link = deeplink.build("job", out.job_id) -- opens the job in the manager; it never runs it
		end
		write_reply(reply, out)
	end, h)
end

-- How a dropped file's kind is logged: its name, cut short.
local function kind_label(kind: unknown): string
	return if type(kind) == "string" then kind:sub(1, 40) else "(no kind)"
end

-- Applies pending intent files in name order until `deadline_ms` (a tern.now() value). Returns how many
-- files were consumed (applied or dropped).
function intents.drain(deadline_ms: number, h: Handlers): number
	local names = store.list("intents")
	local consumed = 0
	local dropped_logged: { [string]: boolean } = {} -- kinds dropped this drain, logged once each
	for _, name in ipairs(names) do
		if (tern :: any).now() >= deadline_ms then
			break
		end
		if name:match("^%d+%-[%w]+%-%d+%.json$") then
			local rel = "intents/" .. name
			local abs = store.path(rel)
			local rok, text = pcall(function()
				return (tern :: any).fs.read(abs, const.INTENT_MAX_BYTES)
			end)
			if not rok or type(text) ~= "string" then
				log_warn("intents: dropping unreadable or oversized intent", name)
				store.remove(rel)
				consumed += 1
			else
				local dok, p = pcall(function()
					return (tern :: any).json.decode(text)
				end)
				if not dok or type(p) ~= "table" then
					local now = os.time()
					local first = first_failed[name]
					if first == nil then
						first_failed[name] = now
					elseif now - first >= const.INTENT_RETRY_S then
						log_warn("intents: dropping undecodable intent", name)
						first_failed[name] = nil
						store.remove(rel)
						consumed += 1
					end
				else
					first_failed[name] = nil
					local kind = p.kind
					if type(kind) ~= "string" or const.INTENT_KINDS[kind] ~= true then
						local label = kind_label(kind)
						if not dropped_logged[label] then
							dropped_logged[label] = true
							log_warn("intents: dropping " .. label .. " request files; only " .. ACCEPTED .. " are accepted")
						end
					elseif p.format ~= 1 then
						log_warn("intents: dropping intent", name, kind)
					elseif type(p.expires) == "number" and p.expires < os.time() then
						log_warn("intents: dropping expired intent", name, kind)
						local reply = reply_id(p.reply)
						if reply ~= nil then
							pcall(reply_error, reply, KIND_COPY[kind].expired)
						end
					else
						local aok, aerr = pcall(apply, kind, p, h)
						if not aok then
							log_warn("intents: apply failed", name, tostring(aerr))
						end
					end
					store.remove(rel)
					consumed += 1
				end
			end
		end
	end
	return consumed
end

-- reply file name -> os.time() first seen (replies carry no timestamp and their names are random)
local seen_reply: { [string]: number } = {}

-- Housekeeping: undecodable intents older than INTENT_RETRY_S (by their t_ms prefix), replies older than
-- REPLY_TTL_S. `now` is unix seconds.
function intents.prune(now: number)
	for _, name in ipairs(store.list("intents")) do
		local t = name:match("^(%d+)%-")
		-- t is all digits, so tonumber never fails
		if t ~= nil and first_failed[name] ~= nil and now - (tonumber(t) :: number) / 1000 > const.INTENT_RETRY_S then
			store.remove("intents/" .. name)
			first_failed[name] = nil
		end
	end
	local present: { [string]: boolean } = {}
	for _, name in ipairs(store.list("replies")) do
		present[name] = true
		local first = seen_reply[name]
		if first == nil then
			seen_reply[name] = now
		elseif now - first > const.REPLY_TTL_S then
			store.remove("replies/" .. name)
			seen_reply[name] = nil
		end
	end
	for name in pairs(seen_reply) do
		if not present[name] then
			seen_reply[name] = nil
		end
	end
end

return intents
