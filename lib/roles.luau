--!strict
-- lib/roles.luau : LA §6. omp model roles per job folder (`omp config get modelRoles --json` run IN that
-- folder so project overlays apply), cached per folder and omp profile in cache.json (`roles[key] = {at, list,
-- map}`, key the folder, or `<profile>|<folder>` for a named profile). Also the folder's own omp approval allows
-- that a run's overlay neutralises (roles.approvals), cached the same way in memory.
local const = require("./const")
local bins = require("./bins")
local platform = require("./platform")

local roles = {}

-- The cache key of `cwd`'s roles under omp profile `profile` (nil: the default profile, keyed by the folder alone).
local function key(cwd: string, profile: string?): string
	if profile == nil or profile == "" or profile == "default" then
		return cwd
	end
	return profile .. "|" .. cwd
end

-- `omp`'s argv head for `profile`: the binary alone for the default profile, else `env OMP_PROFILE=<p> omp --profile
-- <p>` (the same selection a run's pane gets, lib/launcher.luau).
function roles.omp_head(omp: string, profile: string?): { string }
	if profile == nil or profile == "" or profile == "default" then
		return { omp }
	end
	return { const.ENV_BIN, "OMP_PROFILE=" .. profile, omp, "--profile", profile }
end

-- A project `tools.approval` entry that neither asks nor blocks, with the user's global value for that tool (nil: none).
export type ProjectAllow = { tool: string, global: string? }

-- Not chat models; hidden from the picker (LA §6).
local HIDDEN: { [string]: boolean } = { image = true, web = true, speech = true, dictation = true, judge = true }
local ORDER = { "default", "smol", "task", "plan", "slow", "commit", "advisor", "tiny", "memory", "vision" }
-- omp's internal roles (its widget, quick side requests, memory): left out of the role picker, so new jobs don't
-- pick them. A job that already has one keeps it, shows it and runs with it.
local NEW_JOB_HIDDEN: { [string]: boolean } = { widget = true, tiny = true, memory = true }

-- The roles the picker offers: `list` without the internal ones, except any in `keep` (the roles the form opened
-- with). Returns `list` itself when nothing is left out.
function roles.picker(list: { string }, keep: { string }?): { string }
	local drop = false
	for _, r in list do
		if NEW_JOB_HIDDEN[r] and (keep == nil or table.find(keep, r) == nil) then
			drop = true
			break
		end
	end
	if not drop then
		return list
	end
	local out: { string } = {}
	for _, r in list do
		if not NEW_JOB_HIDDEN[r] or (keep ~= nil and table.find(keep, r) ~= nil) then
			table.insert(out, r)
		end
	end
	return out
end

local function sorted(map: { [string]: any }): { string }
	local rank: { [string]: number } = {}
	for i, r in ipairs(ORDER) do
		rank[r] = i
	end
	local out: { string } = {}
	for role, _ in pairs(map) do
		if type(role) == "string" and role:match("^[%w_%-]+$") and not HIDDEN[role] then
			table.insert(out, role)
		end
	end
	table.sort(out, function(a, b)
		local ra, rb = rank[a], rank[b]
		if ra and rb then
			return ra < rb
		elseif ra then
			return true
		elseif rb then
			return false
		end
		return a < b
	end)
	return out
end

-- cache.json keeps room for its `bin` record and the format field next to the roles.
local ROLE_CACHE_HEADROOM = 1024

-- Saves `cwd`'s roles in cache.json. Entries older than ROLE_CACHE_S are never read again (roles.cached), so they go
-- first; then the oldest go (ties: the smaller folder path first) until cache.json fits under its write cap with
-- ROLE_CACHE_HEADROOM to spare. The entry just read always stays; if it alone doesn't fit, the write is refused and
-- the roles stay in memory.
local function store_entry(cwd: string, list: { string }, map: { [string]: string })
	-- `cwd` is the cache key (key(cwd, profile))
	local c = bins.cache()
	local all = c.roles
	if type(all) ~= "table" then
		all = {}
		c.roles = all
	end
	local now = os.time()
	for dir, e in pairs(all) do
		if type(e) ~= "table" or type(e.at) ~= "number" or now - e.at > const.ROLE_CACHE_S then
			all[dir] = nil
		end
	end
	all[cwd] = { at = now, list = (tern :: any).json.array(list), map = map }
	c.format = 1
	local limit = math.floor(const.CAP_CACHE * const.WRITE_CAP_RATIO) - ROLE_CACHE_HEADROOM
	while #(tern :: any).json.encode(c, true) > limit do
		local oldest: string? = nil
		local oldest_at = math.huge
		for dir, e in pairs(all) do
			if dir ~= cwd and (e.at < oldest_at or (e.at == oldest_at and dir < (oldest :: string))) then
				oldest, oldest_at = dir, e.at
			end
		end
		if oldest == nil then
			break
		end
		all[oldest] = nil
	end
	bins.cache_save()
end

-- Fresh cached list for `cwd` under omp profile `profile` (default max age ROLE_CACHE_S), else nil.
function roles.cached(cwd: string, max_age: number?, profile: string?): { string }?
	local all = bins.cache().roles
	if type(all) ~= "table" then
		return nil
	end
	local e = all[key(cwd, profile)]
	if type(e) ~= "table" or type(e.at) ~= "number" or type(e.list) ~= "table" then
		return nil
	end
	if os.time() - e.at > (max_age or const.ROLE_CACHE_S) then
		return nil
	end
	return e.list
end

-- Cached selector ("anthropic/claude-opus-5-5:medium") for a role, when known.
function roles.selector(cwd: string, role: string, profile: string?): string?
	local all = bins.cache().roles
	local e = type(all) == "table" and all[key(cwd, profile)] or nil
	if type(e) == "table" and type(e.map) == "table" then
		return e.map[role]
	end
	return nil
end

-- Drops the cached list for a cwd under omp profile `profile` (a role_missing block, a manual refresh).
function roles.invalidate(cwd: string, profile: string?)
	local k = key(cwd, profile)
	local all = bins.cache().roles
	if type(all) == "table" and all[k] ~= nil then
		all[k] = nil
		bins.cache_save()
	end
end

local function parse(r: any): ({ string }?, { [string]: string }?, string?)
	if r.status ~= 0 then
		return nil, nil, "omp exited with status " .. tostring(r.status)
	end
	local ok, j = pcall(function()
		return (tern :: any).json.decode(r.stdout)
	end)
	if not ok or type(j) ~= "table" or type(j.value) ~= "table" then
		return nil, nil, "omp printed no roles"
	end
	local map: { [string]: string } = {}
	-- omp resolves every built-in chat role even when the config never sets it, so they are always listed
	local names: { [string]: boolean } = {}
	for _, role in ipairs(ORDER) do
		names[role] = true
	end
	for role, sel in pairs(j.value :: any) do
		if type(role) == "string" and type(sel) == "string" then
			map[role] = sel
			names[role] = true
		end
	end
	return sorted(names), map, nil
end

-- Runs `omp <args…>` IN `cwd`, so the folder's own omp settings apply. `process.run` takes a `cwd` option; if it
-- raises on it, the same command runs through a login shell that cds first. done(result), or failed(why) when
-- nothing could be started.
local function omp_in(omp: string, cwd: string, args: { string }, done: (any) -> (), failed: (string) -> (), profile: string?)
	local argv: { string } = roles.omp_head(omp, profile)
	for _, a in ipairs(args) do
		table.insert(argv, a)
	end
	local ok = pcall(function()
		(tern :: any).process.run(argv, { cwd = cwd, timeout_ms = 8000 }, done)
	end)
	if ok then
		return
	end
	local sh: { string } = { platform.login_shell(), "-l", "-c", 'cd "$1" && shift && exec "$@"', "_", cwd }
	for _, a in ipairs(argv) do
		table.insert(sh, a)
	end
	local okf, err = pcall(function()
		(tern :: any).process.run(sh, { timeout_ms = 8000 }, done)
	end)
	if not okf then
		bins.invalidate()
		failed(tostring(err))
	end
end

-- Reads the roles for `cwd` under omp profile `profile` (nil: the default) through omp. cb(list) or cb(nil, why).
function roles.list(omp: string, cwd: string, cb: ({ string }?, string?) -> (), profile: string?)
	local function done(r: any)
		if r.timed_out then
			return cb(nil, "omp took too long")
		end
		if r.status == 127 then
			bins.invalidate() -- omp moved or removed: re-resolve on the next use
		end
		local list, map, err = parse(r)
		if list == nil or map == nil then
			return cb(nil, err)
		end
		store_entry(key(cwd, profile), list, map)
		cb(list, nil)
	end
	omp_in(omp, cwd, { "config", "get", "modelRoles", "--json" }, done, function(err)
		cb(nil, err)
	end, profile)
end

-- ---------- approval allows ----------

-- cwd -> what roles.approvals found there; memory only, as a repo decides its size
local approvals_cache: { [string]: { at: number, list: { ProjectAllow } } } = {}

-- `omp config list --scope <scope> --json` in `cwd`: the keys that one layer sets, as written. cb(settings) or cb(nil, why).
local function layer(omp: string, cwd: string, scope: string, cb: (any?, string?) -> (), profile: string?)
	omp_in(omp, cwd, { "config", "list", "--scope", scope, "--json" }, function(r: any)
		if r.timed_out then
			return cb(nil, "omp took too long")
		end
		if r.status ~= 0 then
			if r.status == 127 then
				bins.invalidate()
			end
			return cb(nil, "omp exited with status " .. tostring(r.status))
		end
		local ok, j = pcall(function()
			return (tern :: any).json.decode(r.stdout)
		end)
		if not ok or type(j) ~= "table" then
			return cb(nil, "omp printed no settings")
		end
		cb(j, nil)
	end, function(err)
		cb(nil, err)
	end, profile)
end

local function approval_map(settings: any): { [any]: any }
	local e = settings["tools.approval"]
	if type(e) == "table" and type(e.value) == "table" then
		return e.value
	end
	return {}
end

-- The `tools.approval` entries `cwd`'s own omp config sets to anything but prompt or deny, sorted by tool, each with
-- the user's global value for that tool (read only when there is such an entry). Cached per folder for
-- ROLE_CACHE_S. `profile` as for roles.list. cb(list) or cb(nil, why).
function roles.approvals(omp: string, cwd: string, cb: ({ ProjectAllow }?, string?) -> (), profile: string?)
	local k = key(cwd, profile)
	local hit = approvals_cache[k]
	if hit ~= nil and os.time() - hit.at <= const.ROLE_CACHE_S then
		return cb(hit.list, nil)
	end
	layer(omp, cwd, "project", function(project, err)
		if project == nil then
			return cb(nil, err)
		end
		local tools: { string } = {}
		for tool, v in pairs(approval_map(project)) do
			-- a name that isn't text can't name a tool omp has
			if type(tool) == "string" and utf8.len(tool) ~= nil and v ~= "prompt" and v ~= "deny" then
				table.insert(tools, tool)
			end
		end
		table.sort(tools)
		local function done(list: { ProjectAllow })
			approvals_cache[k] = { at = os.time(), list = list }
			cb(list, nil)
		end
		if #tools == 0 then
			return done({})
		end
		layer(omp, cwd, "global", function(global, gerr)
			if global == nil then
				return cb(nil, gerr)
			end
			local g = approval_map(global)
			local list: { ProjectAllow } = {}
			for _, tool in ipairs(tools) do
				local v = g[tool]
				table.insert(list, { tool = tool, global = if type(v) == "string" and utf8.len(v) ~= nil then v else nil })
			end
			done(list)
		end, profile)
	end, profile)
end

return roles
