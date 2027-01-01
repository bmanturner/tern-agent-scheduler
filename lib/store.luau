--!strict
-- lib/store.luau : host-side file store under tern.plugin.data (EN §2.2 damage protection 1-9).
-- Structured files (`settings|cache|jobs|state`) go through load/save; other text files through
-- safe_write (backup-then-write) or write_text (plain).
--
-- tern.fs.write and tern.fs.remove run off-thread and settle later. Two writes to one file in flight at once can land
-- in either order or interleave into a mix of both, and a read while one is in flight can see the old text, an empty
-- file or the new text. So every file has a lane: at most one write or remove in flight, the next one issued when it
-- settles, and a newer one for the same file replaces one still waiting (latest wins). A file and its `.bak` share a
-- lane. Until a file's lane is done, read_text, exists, list and load answer from the text on its way to disk, so no
-- reader depends on a write having landed. Callers that act on the file itself (spawn a process on it, copy or move
-- it) pass `done`, which runs once it settled.
local const = require("./const")

local store = {}

local FORMAT = 1

export type Done = (ok: boolean, err: string?) -> ()

-- last text known to be on disk per absolute path, the backup source of safe_write (EN §2.2.3)
local known_good: { [string]: string } = {}
-- absolute path -> latest text whose write failed (EN §2.2.9); retried every tick
local dirty: { [string]: { text: string, backup: boolean, err: string } } = {}
-- absolute paths whose last write was refused for size (EN §2.2.8)
local too_big: { [string]: boolean } = {}
-- structured names never written: "newer" (saved by a newer Agent Scheduler) or "damaged" (EN §2.2.2, §2.2.4)
local blocked: { [string]: string } = {}
local made_dirs: { [string]: boolean } = {}

-- One write (`text`) or remove (`text` nil) of `abs`. `backup` writes the previous known-good text to `abs.bak` first.
-- `quiet`: a failure goes only to `cbs`, never to dirty (the caller handles it).
type Op = { abs: string, text: string?, backup: boolean, quiet: boolean, cbs: { Done } }
-- The fs call of a lane in flight; `after` runs once when it settles (from :next, or from store.drain).
type Step = { path: string, text: string?, after: (string?) -> () }
type Lane = { busy: Op?, step: Step?, waiting: { Op } }
local lanes: { [string]: Lane } = {}
-- absolute path -> its newest op not yet settled (in flight or waiting)
local pending: { [string]: Op } = {}

local function warn(...: any)
	local args = table.pack(...)
	pcall(function()
		(tern :: any).log.warn(table.unpack(args, 1, args.n))
	end)
end

function store.root(): string
	return (tern :: any).plugin.data
end

function store.path(rel: string): string
	if rel:sub(1, 1) == "/" then
		return rel
	end
	return store.root() .. "/" .. rel
end

local function dirname(p: string): string
	return (p:match("^(.*)/[^/]*$")) or "."
end

local function lane_key(abs: string): string
	return (abs:gsub("%.bak$", ""))
end

function store.mkdirs(path: string)
	local abs = store.path(path)
	if made_dirs[abs] then
		return
	end
	local ok = pcall(function()
		(tern :: any).fs.mkdir(abs)
	end)
	if ok then
		made_dirs[abs] = true
	end
end

-- ---------- lanes ----------

local issue: (key: string) -> ()

local function call_all(cbs: { Done }, ok: boolean, err: string?)
	for _, cb in cbs do
		local okc, e = pcall(cb, ok, err)
		if not okc then
			warn("store: callback failed", tostring(e))
		end
	end
end

-- Starts one fs call for the lane; `after(err)` runs once, when it settles.
local function start(lane: Lane, path: string, text: string?, after: (string?) -> ())
	local step: Step = { path = path, text = text, after = after }
	lane.step = step
	local function settled(err: string?)
		if lane.step ~= step then
			return -- store.drain already saw it land
		end
		lane.step = nil
		after(err)
	end
	local ok, aw = pcall(function()
		if text ~= nil then
			return (tern :: any).fs.write(path, text)
		end
		return (tern :: any).fs.remove(path)
	end)
	if not ok then
		return settled(tostring(aw))
	end
	aw:next(function(_: any, err: string?)
		settled(err)
	end)
end

local function finish(key: string, lane: Lane, op: Op, err: string?)
	lane.busy = nil
	local latest = pending[op.abs] == op
	if latest then
		pending[op.abs] = nil
	end
	if op.text == nil then
		-- removing what isn't there leaves it gone too
		if err ~= nil and err:find("No such file or directory", 1, true) then
			err = nil
		end
	elseif err == nil then
		if op.backup then
			known_good[op.abs] = op.text
		end
		if latest then
			dirty[op.abs] = nil
		end
	else
		-- the parent may have been removed since: make it again on the next try
		made_dirs[dirname(op.abs)] = nil
		if latest and not op.quiet then
			dirty[op.abs] = { text = op.text :: string, backup = op.backup, err = err }
			warn("store: write failed", op.abs, err)
		end
	end
	call_all(op.cbs, err == nil, err)
	issue(key)
end

issue = function(key: string)
	local lane = lanes[key]
	if lane == nil or lane.busy ~= nil then
		return
	end
	local op = table.remove(lane.waiting, 1)
	if op == nil then
		lanes[key] = nil
		return
	end
	lane.busy = op
	local text = op.text
	if text == nil then
		return start(lane, op.abs, nil, function(err)
			finish(key, lane, op, err)
		end)
	end
	store.mkdirs(dirname(op.abs))
	local prev = if op.backup then known_good[op.abs] else nil
	if prev ~= nil and prev ~= text then
		-- the backup settles before the main file is touched
		return start(lane, op.abs .. ".bak", prev, function(err)
			if err ~= nil then
				return finish(key, lane, op, err)
			end
			start(lane, op.abs, text, function(err2)
				finish(key, lane, op, err2)
			end)
		end)
	end
	start(lane, op.abs, text, function(err)
		finish(key, lane, op, err)
	end)
end

local function enqueue(op: Op)
	local key = lane_key(op.abs)
	local lane = lanes[key]
	if lane == nil then
		local fresh: Lane = { waiting = {} }
		lane = fresh
		lanes[key] = fresh
	end
	for i, w in lane.waiting do
		if w.abs == op.abs then
			-- latest wins: the older one never starts, and its callers hear how the newer one went
			table.remove(lane.waiting, i)
			table.move(op.cbs, 1, #op.cbs, #w.cbs + 1, w.cbs)
			op.cbs = w.cbs
			break
		end
	end
	table.insert(lane.waiting, op)
	pending[op.abs] = op
	issue(key)
end

-- The text the plugin last asked to write to `abs` (false: asked to remove it), while that isn't settled.
local function intended(abs: string): (string | boolean)?
	local op = pending[abs]
	if op == nil then
		return nil
	end
	return op.text or false
end

-- Whether any write or remove is waiting or in flight.
function store.busy(): boolean
	return next(lanes) ~= nil
end

-- Runs fn() once the writes and removes of `path` asked for so far settled: at once when there are none.
function store.settled(path: string, fn: () -> ())
	local op = pending[store.path(path)]
	if op == nil then
		return fn()
	end
	table.insert(op.cbs, function()
		fn()
	end)
end

-- For `unload`. Tern drops this VM with its pending `:next` callbacks: a write still waiting behind another would
-- never start, and the next VM could read a file mid-write. So this waits for each write in flight by reading the
-- file back until it holds the text (a remove: until the file is gone), starts what waits behind it, and gives up
-- after `budget_ms` or `max_rounds` passes over the lanes. A write whose last try failed isn't waited for (it would
-- never land). True when nothing is left to wait for. The budget is kept on both tern.now() and os.clock(): a
-- headless Tern's tern.now() stands still inside a handler.
function store.drain(budget_ms: number, max_rounds: number?): boolean
	local T = tern :: any
	local deadline = T.now() + budget_ms
	local cpu_deadline = os.clock() + budget_ms / 1000
	local rounds = max_rounds or 20000
	while true do
		local left = 0
		local landed: { Step } = {}
		for _, lane in lanes do
			local step, op = lane.step, lane.busy
			if step ~= nil and op ~= nil and not (op.text ~= nil and dirty[op.abs] ~= nil) then
				local done: boolean
				if step.text == nil then
					local okx, there = pcall(T.fs.exists, step.path)
					done = okx and there ~= true
				else
					local okr, now_text = pcall(T.fs.read, step.path)
					done = okr and now_text == step.text
				end
				if done then
					lane.step = nil
					table.insert(landed, step)
				else
					left += 1
				end
			end
		end
		for _, step in landed do
			step.after(nil)
		end
		if left == 0 and #landed == 0 then
			return true
		end
		rounds -= 1
		if left > 0 and (rounds < 0 or T.now() > deadline or os.clock() > cpu_deadline) then
			warn("store: unload left files being written", left)
			return false
		end
	end
end

-- ---------- reads ----------

function store.exists(path: string): boolean
	local abs = store.path(path)
	local want = intended(abs)
	if want ~= nil then
		return want ~= false
	end
	local ok, res = pcall(function()
		return (tern :: any).fs.exists(abs)
	end)
	return ok and res == true
end

-- Entry names of a directory, sorted; files being written are in it and files being removed are not.
function store.list(path: string): { string }
	local abs = store.path(path)
	local ok, res = pcall(function()
		return (tern :: any).fs.list(abs)
	end)
	local out: { string } = if ok and type(res) == "table" then res else {}
	local prefix = abs .. "/"
	local adjust: { [string]: boolean }? = nil
	for p, op in pending do
		if p:sub(1, #prefix) == prefix and not p:find("/", #prefix + 1, true) then
			adjust = adjust or {}
			;(adjust :: any)[p:sub(#prefix + 1)] = op.text ~= nil
		end
	end
	if adjust == nil then
		return out
	end
	local seen: { [string]: boolean } = {}
	local kept: { string } = {}
	for _, name in out do
		seen[name] = true
		if adjust[name] ~= false then
			table.insert(kept, name)
		end
	end
	for name, there in adjust do
		if there and not seen[name] then
			table.insert(kept, name)
		end
	end
	table.sort(kept)
	return kept
end

-- The file's text: what the plugin is writing to it when that hasn't settled, else the disk's. Raises like
-- tern.fs.read when there is none or it's over `cap`.
local function read_now(abs: string, cap: number): string
	local want = intended(abs)
	if want == false then
		error("tern.fs.read " .. abs .. ": No such file or directory")
	elseif type(want) == "string" then
		if #want > cap then
			error("tern.fs.read " .. abs .. ": file too large")
		end
		return want
	end
	return (tern :: any).fs.read(abs, cap)
end

-- Bounded read of a plugin-owned file; nil when missing, oversized or unreadable.
-- `track` remembers the text as the known-good backup source for the next safe_write.
function store.read_text(path: string, cap: number, track: boolean?): string?
	local abs = store.path(path)
	local ok, text = pcall(read_now, abs, cap)
	if not ok or type(text) ~= "string" then
		return nil
	end
	if track and pending[abs] == nil then
		known_good[abs] = text
	end
	return text
end

-- ---------- writes ----------

-- Refuses `..` segments and absolute paths outside the plugin data folder (F60).
local function safe_target(path: string): boolean
	if path:find("%.%.") and (path == ".." or path:find("^%.%./") or path:find("/%.%./") or path:find("/%.%.$")) then
		return false
	end
	if path:sub(1, 1) == "/" then
		local root = store.root()
		return path:sub(1, #root + 1) == root .. "/"
	end
	return true
end

-- Removes a file, or a folder with everything in it. done(ok, err) once that settled; a missing file counts as removed.
function store.remove(path: string, done: Done?)
	if not safe_target(path) then
		warn("store: refused to remove", path)
		if done ~= nil then
			done(false, "refused")
		end
		return
	end
	local abs = store.path(path)
	known_good[abs] = nil
	dirty[abs] = nil
	too_big[abs] = nil
	made_dirs[abs] = nil
	enqueue({ abs = abs, text = nil, backup = false, quiet = true, cbs = if done ~= nil then { done } else {} })
end

-- Plain write (creates the parent directory); no backup. With `done`, done(ok, err) once it settled and a failure is
-- the caller's to handle; without, a failure is retried every tick like safe_write's. False when the last write of
-- this file failed (the text is still queued).
function store.write_text(path: string, text: string, done: Done?): (boolean, string?)
	local abs = store.path(path)
	local d = dirty[abs]
	if d ~= nil then
		d.text = text
	end
	enqueue({ abs = abs, text = text, backup = false, quiet = done ~= nil, cbs = if done ~= nil then { done } else {} })
	if d ~= nil then
		return false, d.err
	end
	return true, nil
end

-- Copies a file inside the data folder: a bounded read (`cap`), then a plain write. done(ok) once the copy is on disk;
-- false when either failed.
function store.copy(from: string, to: string, cap: number, done: (boolean) -> ())
	local text = store.read_text(from, cap)
	if text == nil then
		return done(false)
	end
	store.write_text(to, text, function(ok)
		done(ok)
	end)
end

-- Files that can be rebuilt from scratch (cache.json): a bad copy is set aside and never blocks writes or pauses
-- jobs, and a write of one that is refused for size or fails never makes the data folder unwritable.
local REGENERABLE: { [string]: boolean } = { cache = true }

-- Whether a failed or refused write of `abs` counts against data health: every file but a regenerable one.
local function counts_for_health(abs: string): boolean
	for name in pairs(REGENERABLE) do
		if abs == store.path(name .. ".json") then
			return false
		end
	end
	return true
end

local function any_counted(paths: { [string]: any }): boolean
	for abs in pairs(paths) do
		if counts_for_health(abs) then
			return true
		end
	end
	return false
end

local function recompute_health(): string
	for _, why in pairs(blocked) do
		if why == "newer" then
			return "newer"
		end
	end
	for _, why in pairs(blocked) do
		if why == "damaged" then
			return "damaged"
		end
	end
	if any_counted(dirty) or any_counted(too_big) then
		return "data_unwritable"
	end
	return "ok"
end

function store.health(): string
	return recompute_health()
end

-- Backup-then-write (EN §2.2.3, §2.2.8, §2.2.9). `cap` is the READ cap; text over 90 % of it is refused. The write
-- is queued; false (and the text kept for the retry) when it's refused or the last write of this file failed.
-- `done(ok, err)` runs once the text is on disk or the write failed.
function store.safe_write(path: string, text: string, cap: number, done: Done?): (boolean, string?)
	local abs = store.path(path)
	if #text > math.floor(cap * const.WRITE_CAP_RATIO) then
		too_big[abs] = true
		if done ~= nil then
			done(false, "too_large")
		end
		return false, "too_large"
	end
	too_big[abs] = nil
	local d = dirty[abs]
	local op = pending[abs]
	local latest: string? = if op ~= nil then op.text else known_good[abs]
	if d == nil and latest == text then
		if done ~= nil then
			if op ~= nil then
				table.insert(op.cbs, done)
			else
				done(true, nil)
			end
		end
		return true, nil
	end
	enqueue({ abs = abs, text = text, backup = true, quiet = false, cbs = if done ~= nil then { done } else {} })
	if d ~= nil then
		d.text = text
		d.backup = true
		return false, d.err
	end
	return true, nil
end

-- Re-attempts every failed write that isn't already queued again; call each tick.
function store.retry_dirty()
	for abs, d in pairs(dirty) do
		if pending[abs] == nil then
			enqueue({ abs = abs, text = d.text, backup = d.backup, quiet = false, cbs = {} })
		end
	end
end

-- ---------- structured files ----------

local function decode_file(abs: string, cap: number): (any?, string?, string?)
	local okr, text = pcall(read_now, abs, cap)
	if not okr or type(text) ~= "string" then
		return nil, nil, "unreadable"
	end
	local okd, value = pcall(function()
		return (tern :: any).json.decode(text)
	end)
	if not okd or type(value) ~= "table" then
		return nil, text, "invalid"
	end
	if type(value.format) ~= "number" then
		return nil, text, "invalid"
	end
	if value.format > FORMAT then
		return nil, text, "newer"
	end
	return value, text, nil
end

-- Keep the bytes of an unusable main file as <name>.json.corrupt-<t> (best effort).
local function keep_corrupt(abs: string, cap: number)
	local okc, raw = pcall(read_now, abs, cap * 4)
	if okc and type(raw) == "string" then
		store.write_text(string.format("%s.corrupt-%d", abs, os.time()), raw, function() end)
	end
end

-- Decoded structured file (`settings|cache|jobs|state`). Returns data, or nil + "missing" | "newer" | "damaged".
function store.load(name: string, cap: number): (any?, string?)
	local abs = store.path(name .. ".json")
	local bak = abs .. ".bak"
	blocked[name] = nil
	local main_exists = store.exists(abs)
	if not main_exists and not store.exists(bak) then
		return nil, "missing"
	end
	local value, text, why = decode_file(abs, cap)
	if value ~= nil and text ~= nil then
		if pending[abs] == nil then
			known_good[abs] = text
		end
		return value, nil
	end
	if why == "newer" and not REGENERABLE[name] then
		blocked[name] = "newer"
		warn("store: saved by a newer Agent Scheduler, read-only", name)
		return nil, "newer"
	end
	if main_exists then
		warn("store: main file unusable, trying backup", name, tostring(why))
	end
	local bval, btext, bwhy = decode_file(bak, cap)
	if bval ~= nil and btext ~= nil then
		-- the newer main bytes would be lost on the next write: keep a copy first (F64)
		if main_exists then
			keep_corrupt(abs, cap)
		end
		known_good[abs] = btext
		return bval, nil
	end
	if bwhy == "newer" and not REGENERABLE[name] then
		blocked[name] = "newer"
		return nil, "newer"
	end
	-- both unusable: keep whatever bytes exist
	if main_exists then
		keep_corrupt(abs, cap)
		if REGENERABLE[name] then
			warn("store: regenerable file unusable, starting empty", name)
			return nil, "missing"
		end
		blocked[name] = "damaged"
		warn("store: damaged, not overwriting", name)
		return nil, "damaged"
	end
	return nil, "missing"
end

-- Writes sorted pretty JSON. Refused while the file is damaged, and for every file but the rebuildable cache while
-- any was saved by a newer Agent Scheduler: going back to an older version changes nothing. Queued like safe_write.
function store.save(name: string, tbl: any, cap: number, done: Done?): (boolean, string?)
	local why = blocked[name]
	if why == nil and not REGENERABLE[name] and recompute_health() == "newer" then
		why = "newer"
	end
	if why ~= nil then
		if done ~= nil then
			done(false, why)
		end
		return false, why
	end
	local okj, text = pcall(function()
		return (tern :: any).json.encode(tbl, true)
	end)
	if not okj then
		if done ~= nil then
			done(false, tostring(text))
		end
		return false, tostring(text)
	end
	return store.safe_write(name .. ".json", text :: string, cap, done)
end

-- User chose "Start fresh": moves a damaged <name>.json and its .bak into `dir` (a backups/ folder) and allows
-- writes again. done(false), leaving both in place, when one couldn't be copied; done(true) once both copies are on
-- disk and the originals are being removed (reads already see them gone). Data saved by a newer Agent Scheduler is
-- never touched.
function store.start_fresh(name: string, dir: string, done: (boolean) -> ())
	if blocked[name] == "newer" then
		return done(false)
	end
	local rel = name .. ".json"
	local files: { string } = {}
	for _, file in { rel, rel .. ".bak" } do
		if store.exists(file) then
			table.insert(files, file)
		end
	end
	local left, failed, ended = #files, false, false
	local function copied()
		if left > 0 or ended then
			return
		end
		ended = true
		if failed then
			return done(false)
		end
		store.remove(rel)
		store.remove(rel .. ".bak")
		blocked[name] = nil
		done(true)
	end
	for _, file in files do
		store.copy(file, dir .. "/" .. file, const.BACKUP_FILE_MAX, function(ok)
			if not ok then
				failed = true
				warn("store: couldn't move to backups, start fresh refused", file)
			end
			left -= 1
			copied()
		end)
	end
	copied()
end

-- Structured files currently blocked ("damaged" or "newer"; only those blocked for `why` when given), sorted.
function store.blocked_names(why: string?): { string }
	local out: { string } = {}
	for name, w in pairs(blocked) do
		if why == nil or w == why then
			table.insert(out, name)
		end
	end
	table.sort(out)
	return out
end
return store
