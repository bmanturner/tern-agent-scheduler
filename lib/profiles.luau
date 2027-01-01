--!strict
-- lib/profiles.luau : omp profiles (`omp --profile <name>`). The default profile is omp's own agent dir; a named one
-- lives in ~/.omp/profiles/<name>/agent/ and exists once that folder does (as omp-usage's discover_profiles). The
-- list is cached briefly: the form and validation ask for it often, and folders change rarely.
local profiles = {}

-- omp's profile name rule (normalizeProfileName): lowercase letters, digits, `.`, `_`, `-`, up to 64, starting with
-- a letter or digit, not `.`/`..` and not ending in `.`.
function profiles.valid_name(p: string): boolean
	return p:match("^[a-z0-9][a-z0-9._-]*$") ~= nil and #p <= 64 and p:sub(-1) ~= "."
end

local CACHE_S = 10
local cached: { at: number, list: { string } }? = nil

local function home(): string?
	local ok, h = pcall(function()
		return (tern :: any).getenv("HOME")
	end)
	return if ok and type(h) == "string" and h ~= "" then h else nil
end

-- A named profile's agent dir (~/.omp/profiles/<p>/agent), nil when HOME is unknown or `p` isn't a profile name.
function profiles.agent_dir(p: string): string?
	local h = home()
	if h == nil or not profiles.valid_name(p) or p == "default" then
		return nil
	end
	return h .. "/.omp/profiles/" .. p .. "/agent"
end

local function is_dir(path: string): boolean
	local ok, yes = pcall(function()
		return (tern :: any).fs.exists(path)
	end)
	return ok and yes == true
end

-- "default" first, then every named profile that has an agent dir, sorted.
function profiles.list(): { string }
	local now = os.time()
	local c = cached
	if c ~= nil and now - c.at <= CACHE_S then
		return c.list
	end
	local out: { string } = {}
	local h = home()
	if h ~= nil then
		local ok, names = pcall(function()
			return (tern :: any).fs.list(h .. "/.omp/profiles")
		end)
		if ok and type(names) == "table" then
			for _, n in names do
				if type(n) == "string" and n ~= "default" and profiles.valid_name(n) and is_dir(h .. "/.omp/profiles/" .. n .. "/agent") then
					table.insert(out, n)
				end
			end
		end
	end
	table.sort(out)
	table.insert(out, 1, "default")
	cached = { at = now, list = out }
	return out
end

-- True for "default" and for a named profile whose agent dir exists.
function profiles.exists(p: string): boolean
	if p == "default" then
		return true
	end
	local dir = profiles.agent_dir(p)
	return dir ~= nil and is_dir(dir)
end

-- Forgets the cached list (tests, a manual refresh).
function profiles.forget()
	cached = nil
end

return profiles
