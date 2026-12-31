--!strict
-- lib/notify.luau : notifications (plan D). The host decides, and dedupes by (run, transition) on `run.notified`;
-- a window posts. Each notice waits in snapshot.json (`notices`) for the window it targets, which posts it under
-- Tern's name (cx:notify), toasts it while Tern is active, or skips a needs-you one that Tern's own Needs attention
-- notification covers, then answers with a `notice_ack` intent (lib/status.luau). With no window attached, or no
-- answer within FALLBACK_S, the host posts it itself, exactly once: osascript on macOS, notify-send on Linux
-- (lib/platform). Text and title are argv elements, NEVER interpolated into script source. Notices persist in kv
-- "notices", so a reload neither drops nor repeats one.
local jobs = require("./jobs")
local ledger = require("./ledger")
local platform = require("./platform")

local notify = {}

notify.FALLBACK_S = 10 -- a window answers within this, else the host posts it
local GONE_S = 60 -- a resolved notice stays listed this long, for windows to take its banner back
local KEEP_S = 7 * 86400 -- a posted banner is tracked this long for taking back
local MAX = 30
local KV = "notices"

-- `state`: "new" (no window has answered yet) or "shown" (posted under Tern's name, taken back once resolved).
export type Notice = {
	id: string,
	run_id: string,
	job_id: string?,
	key: string,
	kind: string, -- "needs_you", "failure", "paused" or "result"
	title: string,
	body: string,
	level: string,
	block: string?,
	window: string?,
	at: number,
	state: string,
	acked: boolean?, -- a failure or result the user marked seen
	gone_at: number?, -- when it was resolved: windows take its banner back
}

local KIND: { [string]: string } = {
	needs_input = "needs_you",
	needs_input_reminder = "needs_you",
	failed = "failure",
	timed_out = "failure",
	blocked = "failure",
	cond_error = "failure",
	paused = "paused",
	result = "result", -- a finished run with something to report (job.notify_results)
}

local list: { Notice } = {}
local loaded = false
local on_change: () -> () = function() end
local load_module: (string) -> any = require :: any

-- Control characters out, whitespace collapsed, a leading "-" out (no notifier may read it as an
-- option), at most 200 characters.
function notify.clean(s: string): string
	local out = s:gsub("%c", " "):gsub("%s+", " "):gsub("^[%s%-]+", "")
	local cut = utf8.offset(out, 201)
	if cut ~= nil then
		return out:sub(1, cut - 1)
	end
	return out
end

-- Sends one banner from the host; failure (or no notifier on this system) is cosmetic.
function notify.raw(text: string, title: string)
	local argv = platform.notify_argv(notify.clean(title), notify.clean(text))
	if argv == nil then
		return
	end
	pcall(function()
		(tern :: any).process.run(argv, { timeout_ms = 5000 }, function() end)
	end)
end

-- One banner with no run record and no dedupe (e.g. Carly created a job). Failure is cosmetic.
function notify.plain(title: string, text: string)
	notify.raw(text, title)
end

local function save()
	pcall(function()
		(tern :: any).kv.set(KV, if #list > 0 then list else nil)
	end)
end

local function str(v: any): string?
	return if type(v) == "string" then v else nil
end

-- Restores the notices a previous VM left (idempotent).
function notify.load()
	if loaded then
		return
	end
	loaded = true
	local ok, saved = pcall(function(): any
		return (tern :: any).kv.get(KV)
	end)
	if not ok or type(saved) ~= "table" then
		return
	end
	for _, e in saved :: { any } do
		if type(e) == "table" and type(e.id) == "string" and type(e.run_id) == "string" and type(e.at) == "number" and KIND[e.key] ~= nil then
			table.insert(list, {
				id = e.id,
				run_id = e.run_id,
				job_id = str(e.job_id),
				key = e.key,
				kind = KIND[e.key] :: string,
				title = str(e.title) or "",
				body = str(e.body) or "",
				level = str(e.level) or "error",
				block = str(e.block),
				window = str(e.window),
				at = e.at,
				state = if e.state == "shown" then "shown" else "new",
				acked = if e.acked == true then true else nil,
				gone_at = if type(e.gone_at) == "number" then e.gone_at else nil,
			})
		end
	end
end

-- Called after any change a publish should carry (the runner marks itself dirty).
function notify.set_changed(fn: () -> ())
	on_change = fn
end

-- Local windows attached to Tern's daemon (lib/daemon_events), nil when unknown.
local function windows_attached(): number?
	local ok, n = pcall(function(): any
		return load_module("./daemon_events").windows_attached()
	end)
	return if ok and type(n) == "number" then n else nil
end

local function post_fallback(n: Notice)
	notify.raw(n.body, "Agent Scheduler · " .. n.title)
end

-- true when the user is told: a notice queued for a window, or with none attached posted by the host. `transition`
-- is the dedupe key stored in run.notified. `window` is the window to post it in (nil: the first window).
function notify.send(run: any, transition: string, title: string, body: string, window: string?): boolean
	local notified = run.notified
	if type(notified) ~= "table" then
		notified = {}
		run.notified = notified
	end
	if notified[transition] ~= nil then
		return false
	end
	notified[transition] = os.time()
	pcall(function()
		ledger.save(run)
	end)
	local job = jobs.get(run.job_id)
	if job ~= nil and (job.system_notification == false or job.notify == "off") then
		return false
	end
	local kind = KIND[transition] or "failure"
	local n: Notice = {
		id = tostring(run.run_id) .. ":" .. transition,
		run_id = tostring(run.run_id),
		job_id = str(run.job_id),
		key = transition,
		kind = kind,
		title = notify.clean(title),
		body = notify.clean(body),
		level = if kind == "needs_you" or kind == "result" then "info" else "error",
		block = if run.block ~= nil then tostring(run.block) else nil,
		window = window,
		at = os.time(),
		state = "new",
	}
	if windows_attached() == 0 then
		post_fallback(n)
		return true
	end
	notify.load()
	for i = #list, 1, -1 do
		if list[i].id == n.id then
			table.remove(list, i)
		end
	end
	table.insert(list, n)
	while #list > MAX do
		table.remove(list, 1)
	end
	save()
	on_change()
	return true
end

-- A window's answer for notice `id`: "posted", "toasted", "skipped" or "removed". false when no notice has that id
-- (already answered, or the host already posted it).
function notify.ack(id: string, outcome: string): boolean
	notify.load()
	for i, n in list do
		if n.id == id then
			if outcome == "posted" and n.state == "new" and n.kind ~= "paused" then
				n.state = "shown" -- kept until resolved, then taken back
			elseif outcome == "posted" and n.state == "shown" then
				return false
			else
				table.remove(list, i)
			end
			save()
			on_change()
			return true
		end
	end
	return false
end

-- The user marked run `run_id` seen: its failure and result banners are taken back.
function notify.seen(run_id: string)
	notify.load()
	local changed = false
	for _, n in list do
		if n.run_id == run_id and (n.kind == "failure" or n.kind == "result") and n.acked ~= true then
			n.acked = true
			changed = true
		end
	end
	if changed then
		save()
		on_change()
	end
end

-- Posts, from the host, every notice no window answered within FALLBACK_S, once each.
function notify.fallback_due(now: number)
	notify.load()
	local changed = false
	for i = #list, 1, -1 do
		local n = list[i]
		if n.state == "new" and n.gone_at == nil and now - n.at >= notify.FALLBACK_S then
			table.remove(list, i)
			post_fallback(n)
			changed = true
		end
	end
	if changed then
		save()
		on_change()
	end
end

-- Seconds until the next fallback is due (0: now), nil when nothing waits for a window.
function notify.next_due(now: number): number?
	notify.load()
	local soonest: number? = nil
	for _, n in list do
		if n.state == "new" and n.gone_at == nil then
			local d = math.max(0, n.at + notify.FALLBACK_S - now)
			if soonest == nil or d < soonest then
				soonest = d
			end
		end
	end
	return soonest
end

-- The `notices` field of snapshot.json. Marks resolved notices first: a needs-you one once its run no longer
-- waits (`inflight`: the runs in flight), a failure once marked seen; drops those that have waited long enough.
function notify.published(inflight: { any }, now: number): { any }
	notify.load()
	local waiting: { [string]: boolean } = {}
	for _, r in inflight do
		if r.state == "needs_input" then
			waiting[tostring(r.run_id)] = true
		end
	end
	local changed = false
	for i = #list, 1, -1 do
		local n = list[i]
		if n.gone_at == nil and ((n.kind == "needs_you" and not waiting[n.run_id]) or ((n.kind == "failure" or n.kind == "result") and n.acked == true)) then
			n.gone_at = now
			changed = true
		end
		if (n.gone_at ~= nil and now - n.gone_at >= GONE_S) or now - n.at >= KEEP_S then
			table.remove(list, i)
			changed = true
		end
	end
	if changed then
		save()
	end
	local out: { any } = {}
	for _, n in list do
		table.insert(out, {
			id = n.id,
			run_id = n.run_id,
			job_id = n.job_id,
			key = n.key,
			kind = n.kind,
			title = n.title,
			body = n.body,
			level = n.level,
			block = n.block,
			window = n.window,
			at = n.at,
			state = n.state,
			gone = if n.gone_at ~= nil then true else nil,
		})
	end
	return out
end

-- The notices waiting or shown (tests and the publish).
function notify.pending(): { Notice }
	notify.load()
	return list
end

-- Test hook: forgets the notices in memory (kv is left as it is, as a reload would).
function notify.reset()
	list = {}
	loaded = false
end

return notify
