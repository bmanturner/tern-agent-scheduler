--!strict
-- lib/bins.luau : LA §1. Absolute `tern` and `omp` paths, each validated with `--version`, cached in
-- cache.json (`bin`). Also owns the in-memory copy of cache.json (shared with roles.luau).
-- No bare-`omp` fallback (R4): no valid candidate => "omp_missing" / "tern_missing".
local const = require("./const")
local platform = require("./platform")
local store = require("./store")

export type Bins = { tern: string, omp: string, tern_version: string, omp_version: string }

local bins = {}

local cache: { [string]: any }? = nil
local found: { tern: string?, omp: string?, tern_version: string?, omp_version: string? } = {}
local waiting: { (Bins?, string?) -> () } = {}
local resolving = false

local function home(): string
	return ((tern :: any).getenv("HOME") :: string?) or ""
end

-- cache.json, decoded once; damaged or missing => empty (regenerable, never pauses jobs).
function bins.cache(): { [string]: any }
	if cache == nil then
		local data = store.load("cache", const.CAP_CACHE)
		cache = type(data) == "table" and data or { format = 1 }
	end
	return cache :: { [string]: any }
end

function bins.cache_save()
	local c = bins.cache()
	c.format = 1
	store.save("cache", c, const.CAP_CACHE)
end

-- Whatever is known right now (either field may be nil).
function bins.found(): { tern: string?, omp: string?, tern_version: string?, omp_version: string? }
	return found
end

function bins.get(): Bins?
	if found.tern ~= nil and found.omp ~= nil then
		return {
			tern = found.tern,
			omp = found.omp,
			tern_version = found.tern_version or "",
			omp_version = found.omp_version or "",
		}
	end
	return nil
end

-- The x.y.z numbers in a `--version` line ("omp/19.9.0" -> {19, 9, 0}); nil when it has none.
function bins.parse_version(text: string?): { number }?
	if text == nil then
		return nil
	end
	local a, b, c = text:match("(%d+)%.(%d+)%.(%d+)")
	if a == nil then
		return nil
	end
	return { tonumber(a) :: number, tonumber(b) :: number, tonumber(c) :: number }
end

-- The first omp with each flag a job's own settings add (an older omp exits 2 on an unknown flag).
bins.MAX_COST_OMP = "18.13.0" -- `--max-cost`
bins.UNTRUSTED_OMP = "19.8.15" -- `--untrusted-project`

-- True when the resolved omp reports version `want` ("19.4.2") or newer; false when its version is unknown.
function bins.omp_at_least(b: Bins, want: string): boolean
	local have, need = bins.parse_version(b.omp_version), bins.parse_version(want)
	if have == nil or need == nil then
		return false
	end
	for i = 1, 3 do
		if have[i] ~= need[i] then
			return have[i] > need[i]
		end
	end
	return true
end

-- What a job's (or run's) own settings need from omp that `b` lacks: the oldest omp with all of it, and what needs
-- it ("for its spend cap"); nil when `b` has it all. An unknown omp version lacks every flag: omp exits 2 on one it
-- doesn't know, so such a run must not start.
function bins.lacks(b: Bins, f: { [string]: any }): (string?, string?)
	local need: string? = nil
	local what: { string } = {}
	if type(f.max_cost) == "number" and not bins.omp_at_least(b, bins.MAX_COST_OMP) then
		need = bins.MAX_COST_OMP
		table.insert(what, "for its spend cap")
	end
	if f.untrusted_project == true and not bins.omp_at_least(b, bins.UNTRUSTED_OMP) then
		need = bins.UNTRUSTED_OMP -- the newer of the two
		table.insert(what, "to ignore its folder's omp settings")
	end
	if need == nil then
		return nil, nil
	end
	return need, table.concat(what, " and ")
end

-- Forget the resolved paths (a spawn raised, or settings changed).
function bins.invalidate()
	found = {}
	local c = bins.cache()
	if c.bin ~= nil then
		c.bin = nil
		bins.cache_save()
	end
end

local function tern_candidates(settings: any): { string }
	local out: { string } = {}
	if type(settings.tern_path) == "string" and settings.tern_path ~= "" then
		table.insert(out, settings.tern_path)
	end
	for _, p in platform.tern_paths() do
		table.insert(out, p)
	end
	return out
end

-- Validates candidates in order; cb(path, version) for the first that answers --version.
local function first_valid(cands: { string }, accept: (any) -> string?, cb: (string?, string?) -> ())
	local seen: { [string]: boolean } = {}
	local list: { string } = {}
	for _, c in ipairs(cands) do
		if c ~= "" and c:sub(1, 1) == "/" and not seen[c] then
			seen[c] = true
			table.insert(list, c)
		end
	end
	local function step(i: number)
		local cand = list[i]
		if cand == nil then
			return cb(nil, nil)
		end
		local ok = pcall(function()
			(tern :: any).process.run({ cand, "--version" }, { timeout_ms = 3000 }, function(r: any)
				local version = r.status == 0 and accept(r) or nil
				if version ~= nil then
					return cb(cand, version)
				end
				step(i + 1)
			end)
		end)
		if not ok then
			step(i + 1)
		end
	end
	step(1)
end

local function tern_version(r: any): string?
	local line = tostring(r.stdout):match("^%s*(tern %d[^\r\n]*)")
	return line
end

local function omp_version(r: any): string?
	local line = tostring(r.stdout):match("^%s*([^\r\n]+)")
	return line
end

-- Candidates tried before the PATH lookup, and those tried after it.
local function omp_candidates(settings: any): ({ string }, { string })
	local h = home()
	local before: { string } = {}
	if type(settings.omp_path) == "string" and settings.omp_path ~= "" then
		table.insert(before, settings.omp_path)
	end
	-- the link Tern's own omp manager records (a small file at a fixed path), then its own copy
	local dirs = platform.tern_omp_dirs()
	for _, dir in dirs do
		local okr, text = pcall(function()
			return (tern :: any).fs.read(dir .. "/state.json", 65536)
		end)
		if okr and type(text) == "string" then
			local okd, j = pcall(function()
				return (tern :: any).json.decode(text)
			end)
			if okd and type(j) == "table" and type(j.link) == "string" then
				table.insert(before, j.link)
			end
		end
	end
	for _, dir in dirs do
		table.insert(before, dir .. "/bin/omp")
	end
	for _, p in platform.omp_paths_before() do
		table.insert(before, p)
	end
	local after: { string } = {
		h .. "/.local/bin/omp",
		h .. "/.bun/bin/omp",
		"/usr/local/bin/omp",
	}
	return before, after
end

-- `command -v omp` on the PATH Tern gives a plugin's processes: the one the user's login shell builds.
local LOOKUP_ARGV = { "/bin/sh", "-c", "command -v omp" }

local function finish(b: Bins?, err: string?)
	resolving = false
	local list = waiting
	waiting = {}
	for _, cb in ipairs(list) do
		cb(b, err)
	end
end

local function resolve_fresh(settings: any)
	first_valid(tern_candidates(settings), tern_version, function(tpath, tver)
		local function with_omp(omp_path: string?, over: string?)
			-- the known paths are replaced only now, so they stay usable while the probes run
			found = { tern = tpath, tern_version = tver, omp = omp_path, omp_version = over }
			local c = bins.cache()
			if found.tern ~= nil or found.omp ~= nil then
				c.bin = {
					tern = found.tern,
					omp = found.omp,
					tern_version = found.tern_version,
					omp_version = found.omp_version,
					at = os.time(),
					tern_path_setting = settings.tern_path,
					omp_path_setting = settings.omp_path,
				}
				bins.cache_save()
			end
			if tpath == nil then
				return finish(nil, "tern_missing")
			end
			if omp_path == nil then
				return finish(nil, "omp_missing")
			end
			finish(bins.get(), nil)
		end
		local before, after = omp_candidates(settings)
		first_valid(before, omp_version, function(p1, v1)
			if p1 ~= nil then
				return with_omp(p1, v1)
			end
			local okl = pcall(function()
				(tern :: any).process.run(LOOKUP_ARGV, { timeout_ms = 5000 }, function(r: any)
					local rest: { string } = {}
					local looked = r.status == 0 and tostring(r.stdout):match("^%s*(/.-)%s*$") or nil
					if looked ~= nil then
						table.insert(rest, looked)
					end
					for _, p in ipairs(after) do
						table.insert(rest, p)
					end
					first_valid(rest, omp_version, with_omp)
				end)
			end)
			if not okl then
				first_valid(after, omp_version, with_omp)
			end
		end)
	end)
end

-- cb(Bins) or cb(nil, "tern_missing" | "omp_missing"). A cached result is used without re-validation
-- unless `force`, or the explicit tern_path/omp_path settings changed since it was stored.
function bins.resolve(settings: any, cb: (Bins?, string?) -> (), force: boolean?)
	if not force then
		local current = bins.get()
		if current ~= nil then
			return cb(current, nil)
		end
		local c = bins.cache().bin
		if type(c) == "table" and type(c.tern) == "string" and type(c.omp) == "string"
			and c.tern_path_setting == settings.tern_path and c.omp_path_setting == settings.omp_path then
			found = { tern = c.tern, omp = c.omp, tern_version = c.tern_version, omp_version = c.omp_version }
			return cb(bins.get(), nil)
		end
	end
	table.insert(waiting, cb)
	if resolving then
		return
	end
	resolving = true
	resolve_fresh(settings)
end

return bins
