--!strict
-- Host half: review-first job files, `*.agent-job.json`. One JSON object with the fields of a script_create request
-- (docs/script-api.md) except format, kind, reply and expires. Opening one (`tern open`, Open With, a clicked path)
-- shows the manager's New job form filled in from it; nothing is saved until the user saves the form. The checks are
-- script_create's: unknown or mistyped fields are refused, with the file's name in the message.

local const = require("./const")
local conditions = require("./conditions")
local intents = require("./intents")
local ops = require("./ops")

local jobfile = {}

jobfile.SUFFIX = ".agent-job.json"
-- Room for the longest prompt the form takes, plus the other fields.
local MAX_BYTES = const.PROMPT_MAX + const.INTENT_MAX_BYTES

-- Request-only fields: a job file is reviewed and saved by the user, so it has no reply, expiry or kind.
local REQUEST_ONLY = { "expires", "format", "kind", "reply" }

-- True for an absolute path naming a job file (ASCII case-insensitive, like Tern's `files` globs).
function jobfile.is_path(path: any): boolean
	if type(path) ~= "string" or #path <= #jobfile.SUFFIX or #path > 4096 then
		return false
	end
	local absolute = string.sub(path, 1, 1) == "/" or string.match(path, "^%a:[\\/]") ~= nil
	return absolute and string.lower(string.sub(path, -#jobfile.SUFFIX)) == jobfile.SUFFIX
end

-- The file's name, for messages.
function jobfile.name(path: string): string
	return string.match(path, "([^/\\]+)$") or path
end

local function dir_of(path: string): string
	local dir = string.match(path, "^(.*)[/\\][^/\\]*$")
	if dir == nil or dir == "" then
		return string.sub(path, 1, 1)
	end
	return dir
end

-- The job file at `path` as the form's fields (job_edit's names: name, prompt, when, folder, role, quiet_ok,
-- only_when, …), or nil and why, naming the file. A file without `folder` uses the folder it is in.
function jobfile.read(path: string): ({ [string]: any }?, string?)
	local label = jobfile.name(path)
	local rok, text = pcall(function()
		return (tern :: any).fs.read(path, MAX_BYTES)
	end)
	if not rok or type(text) ~= "string" then
		local why = tostring(text)
		if string.find(why, "too large", 1, true) or string.find(why, "exceeds", 1, true) then
			return nil, label .. " is too big to be a job file."
		end
		return nil, "Couldn't read " .. label .. "."
	end
	local dok, t = pcall(function()
		return (tern :: any).json.decode(text)
	end)
	if not dok then
		return nil, label .. " isn't valid JSON."
	end
	if type(t) ~= "table" or t[1] ~= nil then
		return nil, label .. " must hold one JSON object."
	end
	local fields = t :: { [string]: any }
	for _, k in REQUEST_ONLY do
		if fields[k] ~= nil then
			return nil, string.format("%s: Unknown field “%s”. A job file has no %s.", label, k, k)
		end
	end
	local problem = intents.script_problem(fields)
	if problem ~= nil then
		return nil, label .. ": " .. problem
	end
	if fields.only_when ~= nil then
		local ow, owerr = conditions.from_fields(fields.only_when)
		if ow == nil then
			return nil, label .. ": " .. tostring(owerr or "only_when must be a table of fields.")
		end
	end
	local out: { [string]: any } = {}
	for k, v in fields do
		if k ~= "source" then -- the user saves the job, so it's theirs, not a script's
			out[k] = v
		end
	end
	if out.folder == nil or (type(out.folder) == "string" and string.match(out.folder, "^%s*$") ~= nil) then
		out.folder = dir_of(path)
	end
	-- an event trigger may name the job it follows; the form takes its id
	out.on = ops.resolve_on(out.on)
	return out, nil
end

return jobfile
