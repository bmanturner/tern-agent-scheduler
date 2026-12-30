--!strict
-- Window half: requests to this plugin's host half on any attached host, over Tern plugin messages
-- (cx.hosts:send → the host's `message` hook, lib/ops.luau). Every request is `{v = 1, op = …, …fields}` and every
-- callback gets a table: the host's reply, or `{ok = false, code, error}` when the message didn't get through.
-- There is no fallback to intent files, so a request that was delivered but timed out is never applied twice.
-- Nothing here runs at load time.

local link = {}

link.PROTOCOL = 1
local TIMEOUT_MS = 5000
-- An older (or reloading) Agent Scheduler on this machine has no `message` hook for a few seconds during a reload.
local RETRY_MS = { 1000, 2000, 4000 }

export type Reply = { [string]: any }
export type Opts = { timeout_ms: number?, no_retry: boolean? }

-- The host spec Tern takes: "local" for nil (nil would mean the current session's host, which may be remote).
local function spec(host: any): any
	if host == nil then
		return "local"
	end
	return host
end

local function is_local(host: any): boolean
	return host == nil or host == "local"
end

-- A remote host's name for messages, read from Tern's host list; "that host" when it isn't listed.
function link.host_name(cx: WindowCx?, host: any): string
	if is_local(host) then
		return "this machine"
	end
	local name: string? = nil
	pcall(function()
		for _, h in (cx :: any).hosts:list() do
			if h.id == host or h.name == host then
				name = h.name
				break
			end
		end
	end)
	return name or "that host"
end

-- The transport code for a send error, by the strings Tern uses.
function link.classify(err: any): string
	local e = string.lower(tostring(err))
	if string.find(e, "message` handler", 1, true) or string.find(e, "message handler", 1, true) then
		return "old_host"
	elseif string.find(e, "isn't running on this host", 1, true) or string.find(e, "is not running on this host", 1, true) then
		return "no_plugin"
	elseif string.find(e, "too old", 1, true) then
		return "old_tern"
	elseif
		string.find(e, "unknown host", 1, true)
		or string.find(e, "isn't connected", 1, true)
		or string.find(e, "not connected", 1, true)
	then
		return "unreachable"
	elseif string.find(e, "timed out", 1, true) then
		return "timeout"
	end
	return "error"
end

-- The user's sentence for a transport code.
function link.message(code: string, cx: WindowCx?, host: any): string
	local here = is_local(host)
	local name = if here then "" else link.host_name(cx, host)
	if code == "old_host" then
		return if here then "Agent Scheduler is restarting. Try again in a moment." else "Update Agent Scheduler on " .. name .. "."
	elseif code == "no_plugin" then
		return if here
			then "Agent Scheduler isn't running. Run “Agent Scheduler: Reload” from the palette."
			else "Agent Scheduler isn't running on " .. name .. "."
	elseif code == "old_tern" then
		return if here then "Update Tern to use Agent Scheduler." else "Update Tern on " .. name .. " to use Agent Scheduler there."
	elseif code == "unreachable" then
		return if here then "Tern couldn't reach this machine's scheduler." else "Tern can't reach " .. name .. "."
	elseif code == "timeout" then
		return if here
			then "Agent Scheduler didn't answer in time. Try again in a moment."
			else "Agent Scheduler on " .. name .. " didn't answer in time."
	end
	return if here
		then "Agent Scheduler couldn't take that request."
		else "Agent Scheduler on " .. name .. " couldn't take that request."
end

local function failure(code: string, cx: WindowCx?, host: any): Reply
	return { ok = false, code = code, error = link.message(code, cx, host) }
end

-- Sends `op` with `payload`'s fields to the host half on `host` (nil or "local": this machine; otherwise a
-- ManagedHost.id). `cb(reply, cx?)` runs once with a table; `cx` is the fresh window cx Tern hands the answer, when
-- there is one. A send Tern refuses on the spot (an unknown host) answers before this returns.
function link.send(
	cx: WindowCx,
	host: any,
	op: string,
	payload: { [string]: any }?,
	cb: ((Reply, WindowCx?) -> ())?,
	opts: Opts?
)
	local data: { [string]: any } = {}
	if payload then
		for k, v in payload do
			data[k] = v
		end
	end
	data.v = link.PROTOCOL
	data.op = op
	local timeout = if opts and opts.timeout_ms then opts.timeout_ms else TIMEOUT_MS
	local retry = is_local(host) and not (opts and opts.no_retry == true)
	local attempt = 0

	local function finish(reply: Reply, rcx: WindowCx?)
		if cb == nil then
			if reply.ok ~= true then
				tern.log.warn("tern-agent-scheduler: " .. op, reply.code, reply.error)
			end
			return
		end
		local ok, err = pcall(cb, reply, rcx)
		if not ok then
			tern.log.warn("tern-agent-scheduler: " .. op .. " reply", err)
		end
	end

	local function try(scx: WindowCx)
		attempt += 1
		local oks, aw = pcall(function(): any
			return (scx :: any).hosts:send(spec(host), data, { timeout_ms = timeout })
		end)
		local function failed(err: any, rcx: WindowCx?)
			local code = link.classify(err)
			if code == "old_host" and retry and attempt <= #RETRY_MS then
				tern.timer(RETRY_MS[attempt], function(tcx: WindowCx?)
					try(tcx or rcx or scx)
				end)
				return
			end
			if code == "error" then
				tern.log.warn("tern-agent-scheduler: " .. op, err)
			end
			finish(failure(code, rcx or scx, host), rcx)
		end
		if not oks then
			failed(aw, nil)
			return
		end
		-- Tern's Awaitable is userdata, not a table: only its `next` method can be relied on.
		local okn, nerr = pcall(function()
			aw:next(function(result: any, err: string?, rcx: WindowCx?)
				if err ~= nil then
					failed(err, rcx)
				elseif type(result) ~= "table" then
					tern.log.warn("tern-agent-scheduler: " .. op .. " answered with", type(result))
					finish(failure("error", rcx or scx, host), rcx)
				else
					finish(result :: any, rcx)
				end
			end)
		end)
		if not okn then
			failed(nerr, nil)
		end
	end
	try(cx)
end

-- Runs `fn(tcx)` from a fresh timer cx: a Carly export's own cx can't send to the host half.
function link.later(fn: (WindowCx?) -> ())
	tern.timer(0, function(tcx: WindowCx?)
		local ok, err = pcall(fn, tcx)
		if not ok then
			tern.log.warn("tern-agent-scheduler: later", err)
		end
	end)
end

return link
