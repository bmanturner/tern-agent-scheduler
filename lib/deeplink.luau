--!strict
-- Links to a job or a run: `tern-tern-agent-scheduler:job/<job id>` and `…:run/<run id>`, optionally followed by
-- `?host=<host name>` (percent-encoded) for a job or run on an attached remote host. Without a host, a link means the
-- host it is clicked for (the widget card's, or the focused pane's). 0.15 reads only the bare form, so it refuses a
-- link with a host instead of opening the wrong machine's job.
--
-- A link carries ids and a host name only: following one opens or focuses, and never starts, changes or approves
-- anything (a run's own output could print one). The window's `tern.route.link` (lib/routes.luau) follows them.

local const = require("./const")

local deeplink = {}

deeplink.PREFIX = "tern-" .. const.PLUGIN_ID .. ":"

local URL_MAX = 512
local HOST_MAX = 64

local ID_PATTERN: { [string]: string } = {
	job = "^j_[a-z0-9]+$",
	run = "^r_[%w_]+$",
}

local function valid_id(kind: string, id: any): boolean
	local pat = ID_PATTERN[kind]
	return pat ~= nil and type(id) == "string" and #id <= 64 and string.match(id, pat) ~= nil
end

-- A host name that can travel in a link: 1–64 bytes of UTF-8 text with no control characters.
local function valid_host(host: any): boolean
	return type(host) == "string"
		and #host >= 1
		and #host <= HOST_MAX
		and utf8.len(host) ~= nil
		and string.find(host, "[%c\127]") == nil
end

local function encode(s: string): string
	return (string.gsub(s, "[^%w%-%._~]", function(c: string): string
		return string.format("%%%02X", string.byte(c))
	end))
end

local function decode(s: string): string?
	-- Only percent escapes and the characters `encode` leaves alone.
	if string.find(s, "[^%w%-%._~%%]") ~= nil or string.find(s, "%%%x?[^%x]") ~= nil or string.find(s, "%%%x?$") ~= nil then
		return nil
	end
	return (string.gsub(s, "%%(%x%x)", function(h: string): string
		return string.char(tonumber(h, 16) :: number)
	end))
end

-- The link to job or run `id`, on host `host` (a remote host's name; nil or "local" for no host part). Nil when the
-- id or host can't make a link that parses back.
function deeplink.build(kind: string, id: any, host: string?): string?
	if not valid_id(kind, id) then
		return nil
	end
	local url = deeplink.PREFIX .. kind .. "/" .. (id :: string)
	if host ~= nil and host ~= "local" then
		if not valid_host(host) then
			return nil
		end
		url ..= "?host=" .. encode(host)
	end
	return url
end

-- Reads a link back: kind ("job" or "run"), id, and the host name when it has one. Nil for anything else, including
-- other plugins' links and malformed ones.
function deeplink.parse(url: any): (string?, string?, string?)
	if type(url) ~= "string" or #url > URL_MAX or string.sub(url, 1, #deeplink.PREFIX) ~= deeplink.PREFIX then
		return nil, nil, nil
	end
	local rest = string.sub(url, #deeplink.PREFIX + 1)
	local path, query = string.match(rest, "^([^?]*)%?(.*)$")
	if path == nil then
		path = rest
	end
	local kind, id = string.match(path :: string, "^(%l+)/(.+)$")
	if kind == nil or not valid_id(kind, id) then
		return nil, nil, nil
	end
	local host: string? = nil
	if query ~= nil then
		local raw = string.match(query, "^host=(.+)$")
		local h = if raw ~= nil then decode(raw) else nil
		if h == nil or not valid_host(h) or h == "local" then
			return nil, nil, nil
		end
		host = h
	end
	return kind, id, host
end

-- True when `url` is meant for this plugin (its scheme), parseable or not.
function deeplink.ours(url: any): boolean
	return type(url) == "string" and string.sub(url, 1, #deeplink.PREFIX) == deeplink.PREFIX
end

return deeplink
