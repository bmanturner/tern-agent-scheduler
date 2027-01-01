--!strict
local timefmt = require("./timefmt")
-- lib/snapshot.luau : host -> window read model. Writes snapshot.json and bumps kv "hot" (EN §2.4).
local const = require("./const")
local jobs = require("./jobs")
local ledger = require("./ledger")
local store = require("./store")
local validate = require("./validate")
local conditions = require("./conditions")
local notify = require("./notify")

local snapshot = {}

export type View = {
	inflight: { { [string]: any } },
	managers: { string },
	setup_ok: boolean,
	scheduler: string,
	welcome: boolean,
	host_widget: boolean?, -- the host registered the status widget; windows then step aside (lib/status.luau)
}

local rev = 0
local rev_seeded = false
local last_snap: { [string]: any }? = nil
local last_hot: { [string]: any }? = nil
local last_full: { [string]: any }? = nil -- snapshot.json's table as last published, rev included (snapshot.published)
local last_text: string? = nil -- snapshot.json as last written, encoded without rev, at and hb
local last_hot_text: string? = nil -- kv "hot" as last set, encoded without hb
local serial = 0 -- bumped whenever snapshot.json or "hot" changed beyond the heartbeat (snapshot.serial)
local unseen_until = math.huge -- when the oldest unacknowledged failure leaves the 7-day count
local RECENT_MAX = 30
local FAILED_UNSEEN_DAYS = 7

local function array(t: any): any
	return (tern :: any).json.array(t)
end

local function seed_rev()
	if rev_seeded then
		return
	end
	rev_seeded = true
	local ok, hot = pcall(function()
		return (tern :: any).kv.get("hot")
	end)
	if ok and type(hot) == "table" and type(hot.rev) == "number" then
		rev = hot.rev
	end
end

local function last_of(st: { [string]: any }): any?
	local l = st.last_run
	if type(l) ~= "table" then
		return nil
	end
	return {
		run_id = l.run_id,
		state = l.state,
		reason_code = l.reason_code,
		summary = l.summary,
		ended = l.ended,
	}
end

-- A run's trigger_event as windows show it ("started by: …"); its facts for trigger.md stay in the ledger.
local function event_of(te: any): any?
	if type(te) ~= "table" then
		return nil
	end
	return { kind = te.kind, text = te.text, pane = te.pane, at = te.at, count = te.count }
end

-- A job's last_event / last_skipped ({at, kind, text, pane?, why?}) as published.
local function noted(e: any): any?
	if type(e) ~= "table" then
		return nil
	end
	return { at = e.at, kind = e.kind, text = e.text, pane = e.pane, why = e.why }
end

local function job_entries(paused_all: boolean, home: string): ({ any }, { id: string, name: string, at: number }?)
	local out: { any } = {}
	local nxt: { id: string, name: string, at: number }? = nil
	for _, j in ipairs(jobs.list()) do
		local st = jobs.state(j.id)
		local enabled = j.enabled ~= false
		local next_run = enabled and st.next_run or nil
		table.insert(out, {
			id = j.id,
			name = j.name,
			when = jobs.describe(j),
			kind = j.schedule.kind,
			next_run = next_run,
			role = j.role,
			profile = j.profile, -- a named omp profile only
			folder = validate.tilde(tostring(j.cwd), home),
			enabled = enabled,
			paused_reason = (not enabled) and st.paused_reason or nil,
			only_when = if type(j.conditions) == "table" and #j.conditions > 0 then conditions.describe(j.conditions :: { conditions.Cond }) else nil,
			created_by = j.created_by or "user",
			created_source = j.created_source,
			last = last_of(st),
			-- event jobs (kind "event"): the trigger, the last event that started a run and the last one skipped
			on = j.on,
			last_event = if j.on ~= nil then noted(st.last_event) else nil,
			last_skipped = if j.on ~= nil then noted(st.last_skipped) else nil,
		})
		if not paused_all and next_run ~= nil and (nxt == nil or next_run < nxt.at) then
			nxt = { id = j.id, name = j.name, at = next_run }
		end
	end
	for _, bad in ipairs(jobs.invalid()) do
		table.insert(out, {
			id = bad.id,
			name = bad.name,
			when = "",
			kind = "manual",
			role = "",
			folder = "",
			enabled = false,
			created_by = "user",
			invalid = bad.error,
		})
	end
	return out, nxt
end

-- The recent terminal runs, the count of unacknowledged failures in the last 7 days, and when the oldest of those
-- leaves that count (math.huge when none).
local function recent_entries(now: number): ({ any }, number, number)
	local out: { any } = {}
	local unseen = 0
	local expires = math.huge
	local cutoff = now - FAILED_UNSEEN_DAYS * 86400
	for _, r in ipairs(ledger.recent(nil, 80)) do
		if const.TERMINAL[r.state] == true then
			if #out < RECENT_MAX then
				table.insert(out, {
					run_id = r.run_id,
					job_id = r.job_id,
					job_name = r.job_name,
					state = r.state,
					reason_code = r.reason_code,
					reason = r.reason,
					summary = r.summary,
					ended = r.ended,
					trigger = r.trigger,
					trigger_event = event_of(r.trigger_event),
					incident_repeat = r.incident_repeat,
					acked = r.acked == true or nil,
					block = if r.block ~= nil then tostring(r.block) else nil, -- a window clears its pane's alert once seen
				})
			end
			if
				(r.state == "failed" or r.state == "timed_out")
				and r.acked ~= true
				and (tonumber(r.ended) or 0) >= cutoff
			then
				unseen += 1
				expires = math.min(expires, (tonumber(r.ended) or 0) + FAILED_UNSEEN_DAYS * 86400)
			end
		end
	end
	return out, unseen, expires
end

local function set_hot(hot: { [string]: any })
	last_hot = hot
	pcall(function()
		(tern :: any).kv.set("hot", hot)
	end)
end

-- Sets kv "hot" with a new heartbeat `hb`; rev and snapshot.json stay as they are. False, doing nothing, when a full
-- publish is due instead: none yet, or a field the host doesn't mark dirty changed on its own (setup, data health,
-- the welcome hold, a failure leaving the 7-day count).
function snapshot.heartbeat(view: View, now: number): boolean
	local hot = last_hot
	if
		hot == nil
		or now >= unseen_until
		or hot.setup_ok ~= view.setup_ok
		or hot.welcome ~= view.welcome
		or hot.host_widget ~= (view.host_widget == true)
		or hot.scheduler ~= view.scheduler
		or hot.health ~= store.health()
	then
		return false
	end
	hot.hb = now
	if last_snap ~= nil then
		(last_snap :: any).hb = now
	end
	set_hot(hot)
	return true
end

-- Writes snapshot.json when its content changed (bumping rev) and always sets kv "hot" with the heartbeat. Safe to
-- call often; kv failures are swallowed.
function snapshot.publish(view: View, now: number)
	seed_rev()
	local home = jobs.home()
	local paused_all = jobs.paused_all()
	local job_rows, nxt = job_entries(paused_all, home)
	local recent, failed_unseen, expires = recent_entries(now)
	unseen_until = expires

	local inflight: { any } = {}
	local running, needs_input = 0, 0
	for _, r in ipairs(view.inflight) do
		local state = tostring(r.state)
		if state == "needs_input" then
			needs_input += 1
			running += 1
		elseif state == "running" or state == "launching" then
			running += 1
		end
		table.insert(inflight, {
			run_id = r.run_id,
			job_id = r.job_id,
			job_name = r.job_name,
			block = r.block ~= nil and tostring(r.block) or nil,
			state = state,
			started = r.started,
			since = r.state_since or r.started or r.created,
			-- 0.15 (WidgetCard): the time limit and the time asleep so far, for the widget card's meter; they rarely
			-- change, so they don't rewrite the file on every tick.
			limit = tonumber(r.max_runtime_s) or const.MAXRUN_DEFAULT_S,
			slept = tonumber(r.slept_s),
			trigger_event = event_of(r.trigger_event),
		})
	end

	local health = store.health()
	local settings = jobs.settings()
	local defaults: { [string]: any } = type(settings.defaults) == "table" and settings.defaults or {}
	local placement_where = "session"
	if type(defaults.placement) == "table" and (defaults.placement :: any).where == "tab" then
		placement_where = "tab"
	end
	-- rev, at and hb are added only when the rest changed: a tick with nothing new writes no file.
	local snap: { [string]: any } = {
		format = 1,
		time_format = timefmt.get(),
		paused_all = paused_all,
		health = health,
		setup_ok = view.setup_ok,
		jobs = array(job_rows),
		inflight = array(inflight),
		recent = array(recent),
		managers = array(view.managers),
		session_name = type(settings.session_name) == "string" and settings.session_name or const.SESSION_NAME_DEFAULT,
		placement = placement_where,
		-- The approval new jobs get (Quick add's field names it); jobs.luau applies the same default.
		approval = if type(defaults.approval) == "string" then defaults.approval else "yolo",
		-- Notifications waiting for their window, or posted and to be taken back once resolved (lib/notify.luau).
		notices = array(notify.published(view.inflight, now)),
	}
	local json = (tern :: any).json
	local content = json.encode(snap)
	local changed = content ~= last_text
	if changed then
		rev += 1
		snap.rev, snap.at, snap.hb = rev, now, now
		local limit = math.floor(const.CAP_SNAPSHOT * const.WRITE_CAP_RATIO)
		local text = json.encode(snap)
		-- EN §2.2.8: shrink snapshot.json recent-run entries until it fits
		while #text > limit and #recent > 0 do
			for _ = 1, math.max(1, #recent // 2) do
				table.remove(recent)
			end
			snap.recent = array(recent)
			text = json.encode(snap)
		end
		-- A failed write is tried again by the next publish.
		last_text = if store.write_text("snapshot.json", text) then content else nil
		last_full = snap
	end

	local hot: { [string]: any } = {
		v = 1,
		rev = rev,
		paused_all = paused_all,
		running = running,
		needs_input = needs_input,
		failed_unseen = failed_unseen,
		setup_ok = view.setup_ok,
		scheduler = view.scheduler,
		health = health,
		next = nxt,
		welcome = view.welcome,
		host_widget = view.host_widget == true,
	}
	local hot_text = json.encode(hot)
	hot.hb = now
	if changed or hot_text ~= last_hot_text or last_snap == nil then
		serial += 1
		last_hot_text = hot_text
		-- The host widget (lib/host_widget.luau) computes from these, as a window does from snapshot.json and "hot".
		last_snap = {
			jobs = job_rows,
			inflight = inflight,
			recent = recent,
			paused_all = paused_all,
			hb = now,
			setup_ok = view.setup_ok,
		}
	else
		(last_snap :: any).hb = now
	end
	set_hot(hot)
end

-- Bumped by every publish that changed something beyond the heartbeat: the host widget recomputes only then (or when
-- its clock is due).
function snapshot.serial(): number
	return serial
end

-- The plain snapshot fields and the "hot" table of the last publish (nil before the first).
function snapshot.last(): ({ [string]: any }?, { [string]: any }?)
	return last_snap, last_hot
end

-- What a window reads (lib/ops.luau `sync`): snapshot.json's table and kv "hot" as this VM last published them, nil
-- before its first publish. Never rebuilt here.
function snapshot.published(): ({ [string]: any }?, { [string]: any }?)
	return last_full, last_hot
end

return snapshot
