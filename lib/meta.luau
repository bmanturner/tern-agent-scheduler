--!strict
-- lib/meta.luau : meta.json, the Agent Scheduler version that last used the data folder, and backups/: copies of the
-- data taken before an upgrade, and the files Start fresh sets aside. Host only.
local const = require("./const")
local manifest = require("./manifest")
local store = require("./store")

local meta = {}

local FORMAT = 1
local FILE = "meta.json"
local DIR = "backups"

export type Running = { version: string?, commit: string? }

local running: Running? = nil
-- meta.json's version while it's newer than this copy (Settings › Setup says so)
local newer: string? = nil
-- a backup is being copied; meta.json is written once it ends
local busy = false

local function T(): any
	return tern :: any
end

local function warn(...: any)
	local args = table.pack(...)
	pcall(function()
		T().log.warn(table.unpack(args, 1, args.n))
	end)
end

-- A number that orders "X.Y.Z" versions (text around the first X.Y.Z is ignored); nil without one.
function meta.version_key(v: string): number?
	local a, b, c = v:match("(%d+)%.(%d+)%.(%d+)")
	if a == nil then
		return nil
	end
	return (tonumber(a) :: number) * 1000000 + (tonumber(b) :: number) * 1000 + (tonumber(c) :: number)
end

-- -1, 0 or 1 as version `a` is older than, the same as or newer than `b`. Text without an X.Y.Z equals only itself
-- and is older than anything else.
local function compare(a: string, b: string): number
	if a == b then
		return 0
	end
	local ka, kb = meta.version_key(a), meta.version_key(b)
	if ka == nil then
		return -1
	end
	if kb == nil then
		return 1
	end
	if ka == kb then
		return 0
	end
	return if ka < kb then -1 else 1
end

-- This copy's version (plugin.toml) and, for a git install, the commit it came from (.tern-origin.json, which linked
-- and local installs don't have).
function meta.running(): Running
	local r = running
	if r ~= nil then
		return r
	end
	local commit: string? = nil
	pcall(function()
		local origin = T().json.decode(T().fs.read(T().plugin.dir .. "/.tern-origin.json", 65536))
		if type(origin) == "table" and type(origin.commit) == "string" and string.match(origin.commit, "^%x+$") then
			commit = origin.commit
		end
	end)
	local fresh: Running = { version = manifest.version(), commit = commit }
	running = fresh
	return fresh
end

-- "Agent Scheduler 0.12.4 (abc1234)": this copy's version and short commit, as Settings › Setup shows them.
function meta.describe(): string
	local me = meta.running()
	local text = "Agent Scheduler " .. (me.version or "(version unknown)")
	local commit = me.commit
	if commit ~= nil then
		text ..= " (" .. commit:sub(1, 7) .. ")"
	end
	return text
end

-- The version in meta.json when a newer Agent Scheduler last used the data, else nil.
function meta.newer_data(): string?
	return newer
end

local function read_meta(): { [string]: any }?
	local text = store.read_text(FILE, 65536)
	if text == nil then
		return nil
	end
	local ok, value = pcall(function()
		return T().json.decode(text)
	end)
	return if ok and type(value) == "table" then value else nil
end

-- Records this copy as the last one to use the data folder.
local function write_meta()
	local me = meta.running()
	local ok, text = pcall(function()
		return T().json.encode({ format = FORMAT, version = me.version, commit = me.commit, saved_at = os.time() }, true)
	end)
	if not ok or not store.write_text(FILE, text) then
		warn("meta: couldn't write", FILE, tostring(text))
	end
end

-- A new, empty backups/<label>-<unix> folder, relative to the data folder (a second later when that one exists).
-- The label is a version, else "unknown".
function meta.new_backup(label: string?, now: number): string
	local name = if label ~= nil then (label:gsub("[^%w%.%-%+_]", "")) else ""
	if name == "" or #name > 40 then
		name = "unknown"
	end
	local at = math.floor(now)
	while store.exists(string.format("%s/%s-%d", DIR, name, at)) do
		at += 1
	end
	local dir = string.format("%s/%s-%d", DIR, name, at)
	store.mkdirs(dir)
	return dir
end

type Backup = { name: string, at: number }

-- Keeps const.BACKUPS_KEEP backups: `just` (the folder just written, even when the clock was set back since an older
-- one) and the newest others by the time in their names. Other folders there are left alone.
function meta.prune(just: string)
	local name_of = just:match("[^/]+$")
	local found: { Backup } = {}
	for _, name in store.list(DIR) do
		local at = tonumber(name:match("%-(%d+)$"))
		if at ~= nil and name ~= name_of then
			table.insert(found, { name = name, at = at })
		end
	end
	table.sort(found, function(a: Backup, b: Backup)
		if a.at ~= b.at then
			return a.at > b.at
		end
		return a.name > b.name
	end)
	for k = const.BACKUPS_KEEP, #found do
		store.remove(DIR .. "/" .. found[k].name)
	end
end

-- What a backup holds: jobs, state and settings, the run history (ledger/) and the job prompts (prompts/j_*.md).
local function data_files(): { string }
	local out: { string } = {}
	for _, name in { "jobs.json", "state.json", "settings.json" } do
		if store.exists(name) then
			table.insert(out, name)
		end
	end
	for _, name in store.list("ledger") do
		table.insert(out, "ledger/" .. name)
	end
	for _, name in store.list("prompts") do
		if name:match("^j_[a-z0-9]+%.md$") then
			table.insert(out, "prompts/" .. name)
		end
	end
	return out
end

-- Copies data file `rel` into backup folder `dir`. tern.fs reads only regular files up to a size; any other file is
-- copied by /bin/cp (argv only, no shell). cb(ok) once the copy is on disk.
local function copy_file(rel: string, dir: string, cb: (boolean) -> ())
	local to = dir .. "/" .. rel
	store.copy(rel, to, const.BACKUP_FILE_MAX, function(copied)
		if copied then
			return cb(true)
		end
		store.mkdirs(to:match("^(.*)/[^/]*$") or dir)
		local started = pcall(function()
			T().process.run({ "/bin/cp", store.path(rel), store.path(to) }, { timeout_ms = 30000 }, function(r: any)
				cb(r.status == 0 and r.timed_out ~= true)
			end)
		end)
		if not started then
			cb(false)
		end
	end)
end

-- Copies `files` into a new backups/<label>-<unix>/, a few per timer tick so no host call runs long, then keeps the
-- newest const.BACKUPS_KEEP backups. A file that can't be copied is logged and the rest still are; done() runs
-- either way.
local function backup(label: string?, now: number, files: { string }, done: () -> ())
	local dir = meta.new_backup(label, now)
	local i, pending, failed, ended = 1, 0, 0, false
	local function finish()
		if ended or pending > 0 or i <= #files then
			return
		end
		ended = true
		if failed > 0 then
			warn("meta: backup incomplete", dir, failed, "files not copied")
		else
			meta.prune(dir)
		end
		done()
	end
	local step: () -> ()
	-- the next batch on a later tick; without a timer the rest is given up
	local function later()
		local ok = pcall(function()
			T().timer(const.BACKUP_STEP_MS, step)
		end)
		if not ok then
			failed += #files - i + 1
			i = #files + 1
			finish()
		end
	end
	step = function()
		local n = 0
		while i <= #files and n < const.BACKUP_STEP_FILES do
			local rel = files[i]
			i += 1
			n += 1
			pending += 1
			copy_file(rel, dir, function(ok)
				pending -= 1
				if not ok then
					failed += 1
					warn("meta: couldn't back up", rel)
				end
				finish()
			end)
		end
		if i <= #files then
			later()
		else
			finish()
		end
	end
	later()
end

-- At load, once the data files are read. meta.json missing or older (an upgrade, or the first version that keeps
-- it): back the data up, then record this version. Newer: keep running, and say so in Setup. Nothing is written
-- while data saved by a newer Agent Scheduler is blocked.
function meta.at_load(now: number)
	local me = meta.running()
	local mine = me.version
	if busy or mine == nil then
		return
	end
	local stored = read_meta()
	local prev: string? = if stored ~= nil and type(stored.version) == "string" then stored.version else nil
	local cmp = if prev ~= nil then compare(prev, mine) else -1
	newer = if cmp > 0 then prev else nil
	if cmp > 0 or store.health() == "newer" then
		return
	end
	if cmp == 0 then
		if stored ~= nil and stored.commit ~= me.commit then
			write_meta() -- the same version from another commit: nothing to back up
		end
		return
	end
	local files = data_files()
	if #files == 0 then
		write_meta() -- a new data folder: nothing to back up
		return
	end
	busy = true
	backup(prev, now, files, function()
		busy = false
		write_meta()
	end)
end

return meta
