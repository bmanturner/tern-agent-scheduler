--!strict
-- lib/intents.luau : the file channel from a window (or a script) to the host (EN §2.3 + plan overrides 8-9).
-- Files `intents/<t_ms13>-<win8>-<seq4>.json`, applied in name order inside a time budget and removed
-- after applying. Allowlisted kinds only (const.INTENT_KINDS); everything else (create/update/delete/
-- settings included) is dropped at once. Each kind is an op of lib/ops.luau, the same one a window's message
-- runs. `carly_create`, `script_create` and `check_conditions` answer through `replies/<reply>.json`; the
-- other kinds' answers are only logged when they matter. `script_create` is a public contract
-- (docs/script-api.md): add fields only as optional, never rename or remove one.
local const = require("./const")
local ops = require("./ops")
local store = require("./store")
local validate = require("./validate")

export type Handlers = ops.Handlers

local intents = {}

-- name -> os.time() of the first undecodable read (EN §2.3: retried for INTENT_RETRY_S, then dropped)
local first_failed: { [string]: number } = {}

-- Kinds 0.12.x windows sent (the window observer's `obs` samples and `session_ended`): the host now hears the daemon
-- itself. A window still on old code for a few seconds after an update may leave some; they are dropped, logged once.
local RETIRED: { [string]: boolean } = { obs = true, session_ended = true }
local retired_logged: { [string]: boolean } = {}

local function log_warn(...: any)
	local args = table.pack(...)
	pcall(function()
		(tern :: any).log.warn(table.unpack(args, 1, args.n))
	end)
end

-- Kinds with an `expires` stamp (unix seconds) are dropped once it has passed: the window told its
-- caller they failed, so applying them later would duplicate or surprise.
local EXPIRING: { [string]: boolean } = { carly_create = true, script_create = true, run_now = true, check_conditions = true }

-- Kinds that answer in `replies/<reply>.json`; without a valid reply id they are dropped.
local REPLY_KINDS: { [string]: boolean } = { carly_create = true, script_create = true, check_conditions = true }

local function reply_id(v: any): string?
	if type(v) == "string" and #v == 12 and v:match("^[a-z0-9]+$") then
		return v
	end
	return nil
end

-- ---------- replies ----------

local function write_reply(id: string, tbl: { [string]: any })
	tbl.format = 1
	store.write_text("replies/" .. id .. ".json", (tern :: any).json.encode(tbl))
end

local function reply_error(id: string, text: string)
	write_reply(id, { ok = false, error = text })
end

-- ---------- script_create ----------

-- The public request (docs/script-api.md): strict, so a misspelt or unsupported field (approval,
-- cwd, …) fails loudly instead of quietly making a job the caller didn't ask for.
local SCRIPT_FIELDS: { [string]: boolean } = {
	format = true, kind = true, reply = true, expires = true, source = true,
	name = true, prompt = true, when = true, folder = true, role = true, quiet_ok = true, only_when = true,
}
local SCRIPT_TEXT = { "name", "prompt", "when", "folder", "role", "source" }

local function script_problem(p: { [string]: any }): string?
	local keys: { string } = {}
	for k in pairs(p) do
		table.insert(keys, tostring(k))
	end
	table.sort(keys)
	for _, k in ipairs(keys) do
		if not SCRIPT_FIELDS[k] then
			return string.format("Unknown field “%s”.", k)
		end
	end
	for _, k in ipairs(SCRIPT_TEXT) do
		if p[k] ~= nil and type(p[k]) ~= "string" then
			return k .. " must be text."
		end
	end
	if p.expires ~= nil and type(p.expires) ~= "number" then
		return "expires must be a number (unix seconds)."
	end
	if p.source ~= nil and validate.source(p.source) == nil then
		return "source: use 1 to 24 letters, digits, - or _."
	end
	return nil
end

-- ---------- applying ----------

-- The sending window's key (`""` is the first window's).
local function window_of(p: { [string]: any }): string?
	local w = p.window
	if type(w) == "string" and #w <= 64 and w:match("^[%w%-_%.:]*$") then
		return w
	end
	return nil
end

local function apply(kind: string, p: { [string]: any }, h: Handlers)
	local reply: string? = nil
	if REPLY_KINDS[kind] then
		reply = reply_id(p.reply)
		if reply == nil then
			log_warn("intents: " .. kind .. " without a valid reply id")
			return
		end
	end
	if kind == "script_create" and reply ~= nil then
		local ok, problem = pcall(script_problem, p)
		if not ok then
			log_warn("intents: script_create failed", tostring(problem))
			pcall(reply_error, reply, "Agent Scheduler couldn't create the job.")
			return
		elseif problem ~= nil then
			pcall(reply_error, reply, problem)
			return
		end
	end
	ops.run(kind, p, { window = window_of(p), via = "file" }, function(r: ops.Reply)
		if reply ~= nil then
			-- the reply file's fields, as before messages: no code or rev
			local out = table.clone(r)
			out.code = nil
			out.rev = nil
			write_reply(reply, out)
		elseif r.ok ~= true and kind == "run_now" then
			log_warn("intents: run_now refused", tostring(r.error))
		end
	end, h)
end

-- Applies pending intent files in name order until `deadline_ms` (a tern.now() value). Returns how many
-- files were consumed (applied or dropped).
function intents.drain(deadline_ms: number, h: Handlers): number
	local names = store.list("intents")
	local consumed = 0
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
					if type(kind) == "string" and RETIRED[kind] then
						if not retired_logged[kind] then
							retired_logged[kind] = true
							log_warn("intents: dropping", kind, "intents from a window on an older version")
						end
					elseif p.format ~= 1 or type(kind) ~= "string" or const.INTENT_KINDS[kind] ~= true then
						log_warn("intents: dropping intent", name, tostring(kind))
					elseif EXPIRING[kind] and type(p.expires) == "number" and p.expires < os.time() then
						log_warn("intents: dropping expired intent", name, kind)
						local reply = reply_id(p.reply)
						if (kind == "carly_create" or kind == "script_create") and reply ~= nil then
							pcall(reply_error, reply, "Timed out before Agent Scheduler could create it.")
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
		if t ~= nil and first_failed[name] ~= nil and now - tonumber(t) / 1000 > const.INTENT_RETRY_S then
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
