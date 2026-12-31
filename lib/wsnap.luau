--!strict
local timefmt = require("./timefmt")
local link = require("./link")
-- Window half: each attached host's published snapshot and kv `hot`, cached per host. Hosts come from
-- cx.hosts:list() (this machine first, then remote hosts); each is read with the host half's `sync` op, which sends
-- the snapshot only when its `rev` moved, so a big table is only taken in when something changed. A host whose
-- Agent Scheduler predates messages shows as "outdated". This machine's snapshot.json and kv `hot` stay readable
-- (wsnap.poll), and fill in while this machine's host half can't answer yet. Nothing here runs at load time.

local wsnap = {}

local SNAP_CAP = 131072
local SYNC_TIMEOUT_MS = 4000
-- After a failed hello the host is asked again only after this wait, doubling per failure up to the cap (this
-- machine's own host half is back within seconds of a reload, so its cap is short).
local HELLO_BACKOFF_MS = 5000
local HELLO_BACKOFF_MAX_MS = 300000
local HELLO_BACKOFF_LOCAL_MAX_MS = 30000
local LOCAL = "local"

export type HostState = "ok" | "outdated" | "no_plugin" | "unreachable" | "unknown"

export type HostInfo = {
	id: any, -- "local", or the remote host's ManagedHost.id
	name: string,
	kind: string, -- "local" | "remote"
	state: HostState,
	version: string?,
	current: boolean,
	hb_at: number?, -- os.time() when this window last saw the host's heartbeat move
}

type Entry = {
	info: HostInfo,
	address: string?,
	snap: { [string]: any }?,
	hot: { [string]: any }?,
	rev: any,
	hello: boolean, -- `hello` answered on this connection
	hello_wait: number?, -- the wait after the last failed hello, ms
	hello_at: number?, -- tern.now() before which hello isn't sent again
	busy: boolean, -- a sync is in flight
	code: string?, -- the last transport failure's code
	off: boolean, -- Tern lists the host as not connected
}

local function new_entry(id: any, name: string, kind: string): Entry
	return {
		info = { id = id, name = name, kind = kind, state = "unknown", current = false },
		snap = nil,
		hot = nil,
		rev = nil,
		hello = false,
		busy = false,
		off = false,
	}
end

local entries: { [string]: Entry } = {}
local order: { string } = { LOCAL } -- cache keys, this machine first
local local_id: any = nil -- this machine's ManagedHost.id, once listed
entries[LOCAL] = new_entry(LOCAL, "this machine", "local")

-- The cache key for a host spec: nil, "local" or this machine's ManagedHost.id → "local".
local function key_of(host: any): string
	if host == nil or host == LOCAL or (local_id ~= nil and host == local_id) then
		return LOCAL
	end
	return tostring(host)
end

-- ---- this machine's files --------------------------------------------------------------------------

local function read_file(e: Entry): boolean
	local ok, text = pcall(tern.fs.read, tern.plugin.data .. "/snapshot.json", SNAP_CAP)
	if not ok then
		return false
	end
	local okd, value = pcall(tern.json.decode, text)
	if okd and type(value) == "table" and (value :: any).format == 1 then
		e.snap = value :: any
		timefmt.set((value :: any).time_format)
		return true
	end
	return false
end

local function set_hot(e: Entry, new_hot: { [string]: any }?): boolean
	local old = e.hot
	local changed = new_hot ~= nil and (old == nil or (old :: any).rev ~= new_hot.rev or (old :: any).hb ~= new_hot.hb)
	if new_hot ~= nil and (old == nil or (old :: any).hb ~= new_hot.hb) then
		e.info.hb_at = os.time()
	end
	e.hot = new_hot
	return changed
end

-- Re-reads this machine's kv `hot`, and snapshot.json when its rev changed (or nothing is loaded yet).
-- Synchronous; returns true when the cached snapshot or hot changed.
function wsnap.poll(): boolean
	local e = entries[LOCAL]
	local okk, value = pcall(tern.kv.get, "hot")
	local new_hot: { [string]: any }? = nil
	if okk and type(value) == "table" then
		new_hot = value :: any
	end
	local changed = false
	local rev: any = if new_hot then new_hot.rev else nil
	if e.snap == nil or (rev ~= nil and rev ~= e.rev) then
		-- The host sets `hot` as soon as it starts writing snapshot.json, so the file read here may still be the
		-- previous one (or half written, which doesn't decode): note the rev the file holds, and read again on the
		-- next poll until it is hot's.
		local first, before = e.snap == nil, e.rev
		if read_file(e) then
			e.rev = (e.snap :: any).rev or rev
			if first or e.rev ~= before then
				changed = true
			end
		end
	end
	if set_hot(e, new_hot) then
		changed = true
	end
	return changed
end

-- ---- the host list ---------------------------------------------------------------------------------

-- Brings the cache in line with Tern's host list: a host that went away is dropped, one that reconnected says
-- hello again, a slot taken by another machine starts over. Without a host list only this machine is known.
local function refresh_list(cx: WindowCx?)
	if cx == nil then
		return
	end
	local okl, list = pcall(function(): any
		return (cx :: any).hosts:list()
	end)
	if not okl or type(list) ~= "table" then
		return
	end
	local keep: { [string]: boolean } = { [LOCAL] = true }
	local new_order: { string } = { LOCAL }
	for _, h in list :: { any } do
		if type(h) ~= "table" then
			continue
		end
		if h.kind == "local" then
			local_id = h.id
			local e = entries[LOCAL]
			if type(h.name) == "string" and h.name ~= "" then
				e.info.name = h.name
			end
			e.info.current = h.current == true
			continue
		end
		local key = tostring(h.id)
		local name = if type(h.name) == "string" and h.name ~= "" then h.name else tostring(h.address or key)
		local e = entries[key]
		if e ~= nil and (e.info.name ~= name or e.address ~= h.address) then
			e = nil -- the slot now holds another machine
		end
		if e == nil then
			e = new_entry(h.id, name, "remote")
			e.address = h.address
			entries[key] = e
		end
		local en = e :: Entry
		en.info.current = h.current == true
		if h.state ~= "connected" then
			en.off = true
			en.info.state = "unreachable"
			en.hello = false
			en.snap, en.hot, en.rev = nil, nil, nil
		elseif en.off then
			en.off = false
			en.info.state = "unknown" -- back on: say hello again, now
			en.hello_wait, en.hello_at = nil, nil
		end
		keep[key] = true
		table.insert(new_order, key)
	end
	for key in entries do
		if not keep[key] then
			entries[key] = nil
		end
	end
	order = new_order
end

-- ---- syncing ---------------------------------------------------------------------------------------

-- What a failed request says about the host.
local function state_for(code: string, prev: HostState): HostState
	if code == "old_host" or code == "old_tern" then
		return "outdated"
	elseif code == "no_plugin" then
		return "no_plugin"
	elseif code == "unreachable" then
		return "unreachable"
	end
	-- A timeout or a one-off error leaves a known host as it was.
	return if prev == "unknown" then "unreachable" else prev
end

local function fail(e: Entry, reply: link.Reply)
	local code = tostring(reply.code)
	e.code = code
	e.info.state = state_for(code, e.info.state)
	if e.info.kind == "local" then
		-- This machine's host half is reloading or predates messages: its files still say what it published.
		pcall(wsnap.poll)
		return
	end
	if e.info.state ~= "ok" then
		e.snap, e.hot, e.rev = nil, nil, nil
		e.hello = false
	end
end

-- Takes in a sync reply. The snapshot is replaced only when its rev moved. Returns true when anything changed.
local function take(e: Entry, reply: link.Reply): boolean
	local changed = e.info.state ~= "ok"
	e.info.state = "ok"
	e.code = nil
	local snap: any = reply.snap
	if type(snap) == "table" and snap.format == 1 and (e.snap == nil or reply.rev ~= e.rev) then
		e.snap = snap
		e.rev = reply.rev
		changed = true
		if e.info.kind == "local" then
			timefmt.set(snap.time_format)
		end
	end
	local hot: any = reply.hot
	if type(hot) == "table" and set_hot(e, hot) then
		changed = true
	end
	return changed
end

local function sync_entry(cx: WindowCx, e: Entry, cb: (boolean, WindowCx?) -> ())
	if e.busy then
		cb(false, nil)
		return
	end
	e.busy = true
	local host = e.info.id
	local opts: link.Opts = { timeout_ms = SYNC_TIMEOUT_MS, no_retry = true }
	local function done(changed: boolean, rcx: WindowCx?)
		e.busy = false
		cb(changed, rcx)
	end
	local function sync(scx: WindowCx)
		link.send(scx, host, "sync", { rev = if e.snap ~= nil then e.rev else nil }, function(reply, rcx)
			if reply.ok == true then
				done(take(e, reply), rcx)
			else
				local before = e.info.state
				fail(e, reply)
				done(before ~= e.info.state, rcx)
			end
		end, opts)
	end
	if e.hello then
		sync(cx)
		return
	end
	if e.hello_at ~= nil and tern.now() < e.hello_at then
		-- a failed hello waits before the next one; this machine's files still say what it published
		local changed = false
		if e.info.kind == "local" then
			local okp, c = pcall(wsnap.poll)
			changed = okp and c == true
		end
		done(changed, nil)
		return
	end
	link.send(cx, host, "hello", nil, function(reply, rcx)
		if reply.ok == true then
			e.hello_wait, e.hello_at = nil, nil
			e.hello = true
			e.info.version = if reply.version ~= nil then tostring(reply.version) else nil
			sync(rcx or cx)
		else
			local cap = if e.info.kind == "local" then HELLO_BACKOFF_LOCAL_MAX_MS else HELLO_BACKOFF_MAX_MS
			e.hello_wait = math.min(if e.hello_wait ~= nil then e.hello_wait * 2 else HELLO_BACKOFF_MS, cap)
			e.hello_at = tern.now() + (e.hello_wait :: number)
			local before = e.info.state
			fail(e, reply)
			done(before ~= e.info.state, rcx)
		end
	end, opts)
end

-- Refreshes one host (nil: this machine). `cb(changed, cx?)` runs once, with whether its cache changed and the
-- fresh cx of the answer when there is one.
function wsnap.sync(cx: WindowCx, host: any?, cb: ((boolean, WindowCx?) -> ())?)
	local key = key_of(host)
	if entries[key] == nil then
		refresh_list(cx)
	end
	local e = entries[key]
	local function finish(changed: boolean, rcx: WindowCx?)
		if cb ~= nil then
			local ok, err = pcall(cb, changed, rcx)
			if not ok then
				tern.log.warn("tern-agent-scheduler: sync", err)
			end
		end
	end
	if e == nil or e.off then
		finish(false, nil)
		return
	end
	sync_entry(cx, e, finish)
end

-- Refreshes every connected host, after reading Tern's host list again. `cb(changed, cx?)` runs once, when all of
-- them answered: `changed` when any cache changed.
function wsnap.sync_all(cx: WindowCx, cb: ((boolean, WindowCx?) -> ())?)
	refresh_list(cx)
	local pending = 0
	local any = false
	local last_cx: WindowCx? = nil
	local started = false
	local function one(changed: boolean, rcx: WindowCx?)
		any = any or changed
		last_cx = rcx or last_cx
		pending -= 1
		if pending == 0 and started and cb ~= nil then
			local ok, err = pcall(cb, any, last_cx)
			if not ok then
				tern.log.warn("tern-agent-scheduler: sync", err)
			end
		end
	end
	local todo: { Entry } = {}
	for _, key in order do
		local e = entries[key]
		if e ~= nil and not e.off then
			table.insert(todo, e)
		end
	end
	pending = #todo + 1
	for _, e in todo do
		sync_entry(cx, e, one)
	end
	started = true
	one(false, nil)
end

-- ---- reads -----------------------------------------------------------------------------------------

-- A host's cached snapshot and hot (nil host: this machine). The snapshot is nil before the host's first publish,
-- or while the host can't be read.
function wsnap.get(host: any?): ({ [string]: any }?, { [string]: any }?)
	local e = entries[key_of(host)]
	if e == nil then
		return nil, nil
	end
	return e.snap, e.hot
end

-- This machine's cached kv `hot` value.
function wsnap.hot(): { [string]: any }?
	return entries[LOCAL].hot
end

-- Every known host, this machine first: `{id, name, kind, state, version?, current, hb_at?}`.
function wsnap.hosts(): { HostInfo }
	local out: { HostInfo } = {}
	for _, key in order do
		local e = entries[key]
		if e ~= nil then
			table.insert(out, e.info)
		end
	end
	return out
end

-- One host's entry from wsnap.hosts(), nil when it isn't known.
function wsnap.host(host: any?): HostInfo?
	local e = entries[key_of(host)]
	return if e ~= nil then e.info else nil
end

-- This machine's jobs, [] when none.
function wsnap.jobs(): { any }
	local s = entries[LOCAL].snap
	if s and type(s.jobs) == "table" then
		return s.jobs :: any
	end
	return {}
end

-- This machine's runs in flight, [] when none.
function wsnap.inflight(): { any }
	local s = entries[LOCAL].snap
	if s and type(s.inflight) == "table" then
		return s.inflight :: any
	end
	return {}
end

-- True when any host has a run in flight (the status refresh then runs faster).
function wsnap.any_inflight(): boolean
	for _, e in entries do
		local s = e.snap
		if s ~= nil and type(s.inflight) == "table" and #(s.inflight :: any) > 0 then
			return true
		end
	end
	return false
end

-- Test hook: drops the cache.
function wsnap.reset()
	entries = {}
	order = { LOCAL }
	local_id = nil
	entries[LOCAL] = new_entry(LOCAL, "this machine", "local")
end

return wsnap
