--!strict
local timefmt = require("./timefmt")
-- Window half: the status segment (UX §2.3, §7.4), the scheduler stall check (EN §5.5) and toasts from snapshot
-- transitions (UX §7.3). The widget-bar widget is drawn by the host (lib/host_widget.luau); a window registers its
-- own, which wins in that window, only for what the host can't say: the host has no widget, the scheduler stalled,
-- or one of this window's hooks is paused. It also posts the notifications the host hands it (status.notices) and
-- answers clicks on them (status.on_click). Other attached hosts that run Agent Scheduler add their runs that need
-- you, their notices and their failure toasts, each naming its host. The formatter only reads an upvalue; a timer
-- refreshes every host's snapshot (wsnap.sync_all), then the view. Nothing here runs at load time.

local const = require("./const")
local wsnap = require("./wsnap")
local fmt = require("./fmt")
local link = require("./link")

local status = {}

local REFRESH_MS = 5000
local REFRESH_INFLIGHT_MS = 3000
local FORCE_REFRESH_S = 60
local STALL_MIN_S = 120
-- How long a window's chord read stays trusted; a key bound in Settings › Keyboard shows up within it.
local CHORD_TTL_S = 60
local CMD_OPEN = "plugin.tern-agent-scheduler.open-manager"
local CMD_NEEDS = "plugin.tern-agent-scheduler.go-to-needs-you"
local CMD_RELOAD = "plugin.tern-agent-scheduler.reload"
-- Shown while Tern has paused one of this plugin's hooks for running over its time budget.
local PAUSED_SEG: StatusSegment =
	{ text = "Agent Scheduler paused · it ran too long", icon = "warn", tone = "warning", command = CMD_RELOAD }
local paused_hooks: { [string]: boolean } = {}

export type View = {
	seg: StatusSegment?,
	card: { WidgetCardRow }?,
	stalled: boolean,
	stall_age: number,
	setup_bad: boolean,
	needs: { any },
	context: string?,
}

export type Toast = { level: ToastLevel, text: string, sub: string? }

local view: View = { seg = nil, stalled = false, stall_age = 0, setup_bad = false, needs = {}, context = nil }
local registered = false
local window_widget = false -- this window has its own status widget registered

local function window_render(_pane: StatusPaneInfo?): WidgetView?
	return status.widget_view(view.seg, view.card)
end

-- The window's own widget wins over the host's in this window: register it only when the host has none,
-- the scheduler stalled, or one of this window's hooks is paused.
local function sync_widget(v: View)
	if not registered then
		return
	end
	local h = wsnap.hot()
	local want = not (h ~= nil and h.host_widget == true) or v.stalled or next(paused_hooks) ~= nil
	if want == window_widget then
		return
	end
	local ok, err = pcall(tern.chrome.widget, "status", if want then status.widget_spec(window_render) else nil)
	if ok then
		window_widget = want
	else
		tern.log.warn("tern-agent-scheduler: widget", err)
	end
end

-- The widget's view of a status segment and its hover card.
function status.widget_view(seg: StatusSegment?, card: { WidgetCardRow }?): WidgetView?
	if seg == nil then
		return nil
	end
	return { text = seg.text, icon = seg.icon, tone = seg.tone, command = seg.command, card = card }
end

-- What decides the card's shape (rows, their tones and buttons), without its ticking times: a change here
-- redraws the widget at once, a changed clock only at the throttled pace.
function status.card_key(card: { WidgetCardRow }?): string
	if card == nil then
		return ""
	end
	local parts: { string } = {}
	for _, row in card do
		local acts: { string } = {}
		for _, a in row.actions or {} do
			table.insert(acts, a.id)
		end
		table.insert(parts, table.concat({ row.id or "", row.label or "", row.tone or "", table.concat(acts, ",") }, "\1"))
	end
	return table.concat(parts, "\2")
end

-- A hover-card button click, as the intent kind and payload the host applies; nil for anything else.
-- Row ids are run or job ids the card itself set; they're checked again here.
function status.card_intent(ev: WidgetActionEvent): (string?, { [string]: any }?)
	if type(ev) ~= "table" or ev.widget ~= "status" or type(ev.row) ~= "string" then
		return nil, nil
	end
	local row, act = ev.row, ev.act
	local run = string.match(row, "^r_[%w_]+$") ~= nil
	local job = string.match(row, "^j_[a-z0-9]+$") ~= nil
	if act == "open" and run then
		return "open_run", { run_id = row }
	elseif act == "stop" and run then
		return "stop_run", { run_id = row }
	elseif act == "seen" and run then
		return "ack_failed", { run_id = row }
	elseif act == "run" and job then
		return "run_now", { job_id = row }
	elseif act == "resume_all" and row == "all" then
		return "resume_all", {}
	end
	return nil, nil
end

-- The status widget's spec; the host and a window offer the same one.
function status.widget_spec(render: (StatusPaneInfo?) -> WidgetView?): WidgetSpec
	return {
		name = "Agent Scheduler",
		description = "Next scheduled run, runs in progress, and runs that need you or failed.",
		icon = "timer",
		render = render,
	}
end

-- Compact age: "<1m", "4m", "14h", "3d".
local function span(secs: number): string
	if secs < 60 then
		return "<1m"
	elseif secs < 3600 then
		return string.format("%dm", secs // 60)
	elseif secs < 172800 then
		return string.format("%dh", secs // 3600)
	end
	return string.format("%dd", secs // 86400)
end
status.span = span

-- Live running time with seconds: "42s", "4m 05s", "2h 03m". The segment only takes plain text, so
-- the 5 s refresh timer (status.update) is what makes it tick.
local function live(secs: number): string
	secs = math.max(0, math.floor(secs))
	if secs < 60 then
		return string.format("%ds", secs)
	elseif secs < 3600 then
		return string.format("%dm %02ds", secs // 60, secs % 60)
	end
	return string.format("%dh %02dm", secs // 3600, (secs % 3600) // 60)
end

local function num(v: any): number
	if type(v) == "number" then
		return v
	elseif v == true then
		return 1
	end
	return 0
end

local function is_active(job: any): boolean
	return job.enabled == true and job.invalid == nil and job.paused_reason == nil
end

-- The soonest next run among active jobs: {name, at} or nil.
local function soonest(snap: { [string]: any }): (string?, number?)
	local best_name: string? = nil
	local best_at: number? = nil
	local jobs: { any } = if type(snap.jobs) == "table" then snap.jobs else {}
	for _, j in jobs do
		if is_active(j) and type(j.next_run) == "number" then
			if best_at == nil or j.next_run < best_at then
				best_at, best_name = j.next_run, tostring(j.name)
			end
		end
	end
	return best_name, best_at
end

local CARD_FAILED_MAX = 3
local CARD_NEXT_MAX = 3
local FAILED_CARD_DAYS = 7
local OPEN: WidgetCardButton = { id = "open", label = "Open" }

-- "16:00", or with the weekday when it isn't within a day: the card is narrow.
local function next_text(at: number, now: number): string
	return timefmt.date(if at - now < 86400 then "%H:%M" else "%a %H:%M", at)
end

-- The hover card: what needs you, what's running, unseen failures and the next runs, each with its
-- buttons. The card is narrow, so rows have no label: the tone says which kind a row is and the text
-- stays short. Rows only carry ids the snapshot gave; status.card_intent maps a click back to an intent.
local function build_card(
	snap: { [string]: any },
	out: View,
	needs: { any },
	running: { any },
	paused_all: boolean,
	now: number
): { WidgetCardRow }
	local rows: { WidgetCardRow } = {}
	if out.stalled then
		table.insert(rows, { text = "Scheduler stalled · last tick " .. span(out.stall_age) .. " ago", tone = "error" })
	end
	if out.setup_bad then
		table.insert(rows, { text = "Setup needed · open Settings", tone = "warn" })
	end
	if paused_all then
		table.insert(rows, {
			id = "all",
			text = "All jobs paused",
			tone = "warn",
			actions = { { id = "resume_all", label = "Resume all" } },
		})
	end
	for _, r in needs do
		table.insert(rows, { id = tostring(r.run_id), text = fmt.clip(tostring(r.job_name) .. " · needs you", 200), tone = "warn", actions = { OPEN } })
	end
	for _, r in running do
		local started: any = r.started
		local elapsed = if type(started) == "number" then live(now - started) else "starting"
		table.insert(rows, {
			id = tostring(r.run_id),
			text = fmt.clip(tostring(r.job_name) .. " · " .. elapsed, 200),
			tone = "accent",
			actions = { OPEN, { id = "stop", label = "Stop" } },
		})
	end
	local recent: { any } = if type(snap.recent) == "table" then snap.recent else {}
	local failed = 0
	local cutoff = now - FAILED_CARD_DAYS * 86400
	for _, r in recent do
		if failed >= CARD_FAILED_MAX then
			break
		end
		if (r.state == "failed" or r.state == "timed_out") and r.acked ~= true and num(r.ended) >= cutoff then
			failed += 1
			local word = if r.state == "timed_out" then "timed out" else "failed"
			table.insert(rows, {
				id = tostring(r.run_id),
				text = fmt.clip(tostring(r.job_name) .. " · " .. word, 200),
				tone = "error",
				actions = { OPEN, { id = "seen", label = "Seen" } },
			})
		end
	end
	if not paused_all then
		local upcoming: { any } = {}
		for _, j in (if type(snap.jobs) == "table" then snap.jobs else {}) :: { any } do
			if is_active(j) and type(j.next_run) == "number" then
				table.insert(upcoming, j)
			end
		end
		table.sort(upcoming, function(a, b)
			return a.next_run < b.next_run
		end)
		for i = 1, math.min(#upcoming, CARD_NEXT_MAX) do
			local j = upcoming[i]
			table.insert(rows, {
				id = tostring(j.id),
				text = fmt.clip(tostring(j.name) .. " · " .. next_text(j.next_run, now), 200),
				tone = "muted",
				actions = { { id = "run", label = "Run now" } },
			})
		end
	end
	return rows
end

-- The segment for runs that need you, oldest first. `running`: how many run besides. A run from another host
-- carries `host_name` (status.update adds it), which its name is shown with.
local function needs_seg(needs: { any }, running: number, now: number): StatusSegment
	local text: string
	if running > 0 then
		text = string.format("%d needs you · %d running", #needs, running)
		if #needs > 1 then
			text = string.format("%d need you · %d running", #needs, running)
		end
	elseif #needs == 1 then
		local r = needs[1]
		text = "1 needs you · " .. tostring(r.job_name)
		if type(r.host_name) == "string" then
			text ..= " on " .. r.host_name
		end
		local since: any = r.since
		if type(since) == "number" then
			text ..= " · " .. span(math.max(0, now - since))
		end
	else
		text = string.format("%d need you", #needs)
	end
	return { text = text, icon = "bell", tone = "warning", command = CMD_NEEDS }
end

-- Builds the whole view from a snapshot and hot value. Pure: `now` is unix seconds.
-- `skip_stall` leaves the stall check out of this pass (the window itself was asleep or throttled).
function status.compute(snap: { [string]: any }?, hot: { [string]: any }?, now: number, skip_stall: boolean?): View
	local out: View = { seg = nil, stalled = false, stall_age = 0, setup_bad = false, needs = {}, context = nil }
	if snap == nil then
		return out
	end
	local jobs: { any } = if type(snap.jobs) == "table" then snap.jobs else {}
	local inflight: { any } = if type(snap.inflight) == "table" then snap.inflight else {}
	local recent: { any } = if type(snap.recent) == "table" then snap.recent else {}
	local h: { [string]: any } = hot or {}
	local paused_all = (if hot then h.paused_all else snap.paused_all) == true

	local active, paused = 0, 0
	for _, j in jobs do
		if is_active(j) then
			active += 1
		elseif j.enabled ~= true then
			paused += 1
		end
	end

	local needs: { any } = {}
	local running: { any } = {}
	for _, r in inflight do
		if r.state == "needs_input" then
			table.insert(needs, r)
		elseif r.state == "running" or r.state == "launching" then
			table.insert(running, r)
		end
	end
	table.sort(needs, function(a, b)
		return num(a.since) < num(b.since)
	end)
	out.needs = needs

	local nxt_name, nxt_at = soonest(snap)
	if paused_all then
		nxt_name, nxt_at = nil, nil
	end

	-- Context line for Carly.
	if #jobs == 0 then
		out.context = "Agent Scheduler: no jobs yet."
	else
		local line = string.format("Agent Scheduler: %d active, %d paused", active, paused)
		if nxt_name and nxt_at then
			line ..= string.format("; next %s in %s", nxt_name, span(math.max(0, nxt_at - now)))
		end
		line ..= string.format("; %d need you.", #needs)
		out.context = line
	end

	if #jobs == 0 then
		return out -- the segment stays hidden until there is a job
	end

	local hb: any = if hot then h.hb else nil
	if type(hb) ~= "number" then
		hb = snap.hb
	end
	if active > 0 and type(hb) == "number" and skip_stall ~= true then
		local limit = math.max(STALL_MIN_S, 3 * const.TICK_S)
		if now - hb > limit then
			out.stalled = true
			out.stall_age = now - hb
		end
	end
	local setup_ok: any = if hot then h.setup_ok else snap.setup_ok
	out.setup_bad = setup_ok == false

	local seg: StatusSegment
	if out.stalled then
		seg = {
			text = "scheduler stalled · last tick " .. span(out.stall_age) .. " ago",
			icon = "warn",
			tone = "error",
			command = CMD_OPEN,
		}
	elseif out.setup_bad then
		seg = { text = "setup needed", icon = "warn", tone = "warning", command = CMD_OPEN }
	elseif #needs > 0 then
		seg = needs_seg(needs, #running, now)
	else
		local text = fmt.failed_label(math.floor(num(h.failed_unseen)), recent)
		if text ~= nil then
			seg = { text = text, icon = "x-circle", tone = "error", command = CMD_OPEN }
		elseif #running == 1 then
			local started: any = running[1].started
			local elapsed = if type(started) == "number" then live(now - started) else "starting"
			seg = {
				text = tostring(running[1].job_name) .. " · " .. elapsed,
				icon = "activity",
				tone = "pending",
				command = CMD_OPEN,
			}
		elseif #running > 1 then
			seg = { text = string.format("%d running", #running), icon = "activity", tone = "accent", command = CMD_OPEN }
		elseif nxt_name and nxt_at then
			local left = nxt_at - now
			seg = {
				text = "next: " .. nxt_name .. " in " .. span(math.max(0, left)),
				icon = "timer",
				tone = if left < 300 then "accent" else "muted",
				command = CMD_OPEN,
			}
		else
			return out
		end
	end
	out.seg = seg
	out.card = build_card(snap, out, needs, running, paused_all, now)
	return out
end

-- ---- key hints -------------------------------------------------------------------------------------

type ChordRead = { chord: string, at: number }

-- Per window key, then per action id: the first chord in effect ("" for none) and when it was read.
local chords: { [string]: { [string]: ChordRead } } = {}

-- The first chord in effect for action `cmd` in `cx`'s window, or nil. Tern leaves a plugin's default
-- key out when its keymap already uses it (the PC keymap takes all of this plugin's), so the chord is
-- read back from Tern, never assumed. Read at most once a minute per window, and only for a toast.
function status.chord(cx: WindowCx, cmd: string, now: number): string?
	local okw, wk = pcall(function()
		return cx:window_key()
	end)
	local win = if okw and type(wk) == "string" then wk else ""
	local per = chords[win]
	if per == nil then
		per = {}
		chords[win] = per
	end
	local hit = per[cmd]
	if hit == nil or now - hit.at >= CHORD_TTL_S or now < hit.at then
		local ok, keys = pcall(function(): any
			return cx.actions:describe(cmd).keys
		end)
		local first = if ok and type(keys) == "table" then keys[1] else nil
		hit = { chord = if type(first) == "string" then first else "", at = now }
		per[cmd] = hit :: ChordRead
	end
	local c = (hit :: ChordRead).chord
	return if c ~= "" then c else nil
end

-- "Press <chord> to <does>.", or with no key in effect the palette command `title` and where to bind one.
local function key_or_palette(chord: string?, does: string, title: string): string
	if chord ~= nil then
		return "Press " .. chord .. " to " .. does .. "."
	end
	return "To " .. does .. ", run “Agent Scheduler: " .. title .. "” from the palette, or bind a key to it in Settings › Keyboard."
end

-- ---- toasts from snapshot transitions --------------------------------------------------------------

type Memo = {
	primed: boolean,
	runs: { [string]: string },
	recent: { [string]: boolean },
	jobs: { [string]: string },
	needs_toasted: { [string]: boolean },
	had_history: boolean,
	setup_ok: boolean,
	created_toasted: { [string]: boolean },
}

local function fresh_memo(): Memo
	return {
		primed = false,
		runs = {},
		recent = {},
		jobs = {},
		needs_toasted = {},
		had_history = false,
		setup_ok = true,
		created_toasted = {},
	}
end

-- Per host: "local", or a remote host's ManagedHost.id as a string.
local memos: { [string]: Memo } = {}

-- Another host, as status.diff and status.notices name it: `key` keys its memo, `id` is what link.send takes.
export type Remote = { key: string, id: any, name: string }

local function clip(s: string, max: number): string
	if #s <= max then
		return s
	end
	local stop = max - 3
	while stop > 0 do
		local b = string.byte(s, stop + 1)
		if b == nil or b < 0x80 or b >= 0xC0 then
			break
		end
		stop -= 1
	end
	return string.sub(s, 1, stop) .. "…"
end

local function next_text(at: any): string
	if type(at) == "number" then
		return timefmt.date("%a %d %b %H:%M", at)
	end
	return "manual only"
end

-- Toasts for what changed since the previous call. The first call only records a baseline. `cx` is the
-- window they show in, for the key that opens a run that needs you (nil: name the palette command).
-- `covered`: run and job ids this window just notified about (status.notices); their toasts are left out.
-- `remote`: the snapshot is another host's: only its needs-you and failure toasts show, naming the host.
function status.diff(
	snap: { [string]: any },
	hot: { [string]: any }?,
	now: number,
	cx: WindowCx?,
	covered: { [string]: boolean }?,
	remote: Remote?
): { Toast }
	local mkey = if remote then remote.key else "local"
	local memo = memos[mkey]
	if memo == nil then
		memo = fresh_memo()
		memos[mkey] = memo
	end
	local on = if remote then " on " .. remote.name else ""
	local out: { Toast } = {}
	local skip: { [string]: boolean } = covered or {}
	local needs_sub: string? = nil -- built once, and only when a needs-you toast is due
	local jobs: { any } = if type(snap.jobs) == "table" then snap.jobs else {}
	local inflight: { any } = if type(snap.inflight) == "table" then snap.inflight else {}
	local recent: { any } = if type(snap.recent) == "table" then snap.recent else {}
	local setup_ok: any = if hot then hot.setup_ok else snap.setup_ok

	-- Where runs open: the configured session name when the snapshot publishes it.
	local where = "in the run session"
	if snap.placement == "tab" then
		where = "in a background tab"
	elseif type(snap.session_name) == "string" and snap.session_name ~= "" then
		where = "in the “" .. snap.session_name .. "” session"
	end

	local history = #recent > 0
	for _, j in jobs do
		if j.last ~= nil then
			history = true
		end
	end

	if memo.primed then
		for _, r in inflight do
			local id = tostring(r.run_id)
			if r.state == "needs_input" and not memo.needs_toasted[id] and skip[id] then
				memo.needs_toasted[id] = true
			elseif r.state == "needs_input" and not memo.needs_toasted[id] then
				memo.needs_toasted[id] = true
				if needs_sub == nil then
					local chord = if cx ~= nil then status.chord(cx, CMD_NEEDS, now) else nil
					needs_sub = "Waiting for you. " .. key_or_palette(chord, "open it", "Go to run that needs you")
				end
				table.insert(out, {
					level = "info",
					text = tostring(r.job_name) .. on .. " needs you",
					sub = needs_sub,
				})
			end
			if memo.runs[id] == nil and not memo.had_history and remote == nil then
				table.insert(out, {
					level = "info",
					text = tostring(r.job_name) .. " started",
					sub = "It runs " .. where .. ". Later runs start quietly.",
				})
			end
		end
		for _, r in recent do
			local id = tostring(r.run_id)
			local fresh = not memo.recent[id] and not skip[id] and (type(r.ended) ~= "number" or now - r.ended <= 600)
			if fresh then
				local reason = clip(tostring(r.reason or ""), 120)
				if r.state == "failed" then
					table.insert(out, { level = "error", text = tostring(r.job_name) .. on .. " failed", sub = reason })
				elseif r.state == "timed_out" then
					table.insert(out, { level = "error", text = tostring(r.job_name) .. on .. " timed out", sub = reason })
				elseif r.state == "blocked" and r.incident_repeat ~= true then
					table.insert(out, { level = "error", text = tostring(r.job_name) .. on .. " is blocked", sub = reason })
				end
			end
		end
		for _, j in (if remote == nil then jobs else {}) :: { any } do
			local id = tostring(j.id)
			local before = memo.jobs[id]
			if before == nil then
				if (j.created_by == "carly" or j.created_by == "script") and not memo.created_toasted[id] then
					memo.created_toasted[id] = true
					local who = if j.created_by == "carly" then "Carly"
						elseif type(j.created_source) == "string" and j.created_source ~= "" then j.created_source
						else "A script"
					table.insert(out, {
						level = "success",
						text = who .. " scheduled " .. tostring(j.name),
						sub = tostring(j.when) .. " · next " .. next_text(j.next_run),
					})
				end
			elseif before ~= "failures" and j.paused_reason == "failures" and not skip[id] then
				table.insert(out, {
					level = "error",
					text = tostring(j.name) .. " paused after failures",
					sub = "Fix the problem, then press space.",
				})
			end
		end
		if memo.setup_ok and setup_ok == false and remote == nil then
			table.insert(out, { level = "error", text = "Agent Scheduler needs attention", sub = "Open the manager to check setup." })
		end
	end

	memo.runs = {}
	for _, r in inflight do
		memo.runs[tostring(r.run_id)] = tostring(r.state)
	end
	for _, r in recent do
		memo.recent[tostring(r.run_id)] = true
	end
	memo.jobs = {}
	for _, j in jobs do
		memo.jobs[tostring(j.id)] = if j.paused_reason ~= nil then tostring(j.paused_reason) else ""
	end
	memo.had_history = history
	memo.setup_ok = setup_ok ~= false
	memo.primed = true
	return out
end

-- ---- notifications the host hands this window (lib/notify.luau) --------------------------------------

-- A notice older than this is left to the host's own fallback (it posts after notify.FALLBACK_S, 10 s), so the
-- two never both post one.
local NOTICE_LATE_S = 8
local NEEDS_SETTING = "agents.notify_needs_attention"

local noticed: { [string]: boolean } = {} -- notice ids this VM answered ("-" prefix: taken back)
local seen_runs: { [string]: boolean } = {} -- runs already marked seen when last looked
local seen_primed = false

-- This window's pane for a run's block, nil when it isn't in this window.
local function pane_of(cx: WindowCx, block: any): number?
	if block == nil then
		return nil
	end
	local ok, pane = pcall(function(): any
		return cx.session:resolve(tostring(block))
	end)
	return if ok and type(pane) == "number" then pane else nil
end

-- Answers notice `id` on its host (nil: this machine); a failure is only logged, and the host posts it itself.
local function notice_ack(cx: WindowCx, host: any, id: string, outcome: string)
	link.send(cx, host or "local", "notice_ack", { id = id, outcome = outcome })
end

-- A remote notice's title with its host: "nightly failed" → "nightly on devbox failed" when the title starts with
-- the run's job name, else "<title> · devbox".
local function remote_title(snap: { [string]: any }, n: any, title: string, host_name: string): string
	for _, field in { "inflight", "recent" } do
		for _, r in (if type(snap[field]) == "table" then snap[field] else {}) :: { any } do
			if type(r) == "table" and r.run_id == n.run_id and type(r.job_name) == "string" then
				local name: string = r.job_name
				if name ~= "" and string.sub(title, 1, #name) == name then
					return name .. " on " .. host_name .. string.sub(title, #name + 1)
				end
			end
		end
	end
	return title .. " · " .. host_name
end

-- A remote host's notices are posted under "@<host name>/<its id>", so ids from two hosts never collide.
local function remote_notice_id(remote: Remote, id: string): string
	return "@" .. remote.name .. "/" .. id
end

-- The toast for a notice while Tern is active: the one a window has always shown.
local function notice_toast(cx: WindowCx, n: any, now: number)
	local body = tostring(n.body or "")
	if n.kind == "needs_you" then
		local hint = key_or_palette(status.chord(cx, CMD_NEEDS, now), "open it", "Go to run that needs you")
		local sep = if body == "" or body:match("[%.%?!…]$") then " " else ". "
		cx:toast("info", tostring(n.title), if body == "" then hint else body .. sep .. hint)
	else
		cx:toast(if n.level == "info" then "info" else "error", tostring(n.title), if body ~= "" then body else nil)
	end
end

-- Posts the notices the host targets at this window under Tern's name (a toast while Tern is active), leaves a
-- needs-you one to Tern when its Needs attention notification is on, takes back resolved ones, and answers each
-- with a `notice_ack` message. Clears a run's pane alert once it is marked seen. Returns the run and job ids it
-- notified about, whose transition toasts status.diff then leaves out.
-- `remote`: the snapshot is another host's. Its notices are posted with prefixed ids and no pane (its panes aren't
-- this machine's), by the window they target or else the first window, and answered on that host.
function status.notices(cx: WindowCx, snap: { [string]: any }, now: number, remote: Remote?): { [string]: boolean }
	local covered: { [string]: boolean } = {}
	local okw, wk = pcall(function()
		return cx:window_key()
	end)
	local win = if okw and type(wk) == "string" then wk else ""
	local host: any = if remote then remote.id else nil
	local tern_needs: boolean? = nil
	local list: { any } = if type(snap.notices) == "table" then snap.notices else {}
	for _, n in list do
		if type(n) ~= "table" or type(n.id) ~= "string" then
			continue
		end
		local host_nid: string = n.id
		local id: string = if remote then remote_notice_id(remote, host_nid) else host_nid
		local target = if type(n.window) == "string" then n.window else ""
		if n.gone == true then
			if not noticed["-" .. id] then
				noticed["-" .. id] = true
				pcall(function()
					cx:remove_notification(id)
				end)
				notice_ack(cx, host, host_nid, "removed")
			end
		elseif n.state == "new" and not noticed[id] and (target == win or (remote ~= nil and win == ""))
			and now - num(n.at) <= NOTICE_LATE_S
		then
			noticed[id] = true
			if n.key == "needs_input" then
				if tern_needs == nil then
					local ok, v = pcall(function(): any
						return cx.settings:get(NEEDS_SETTING)
					end)
					tern_needs = ok and v == true
				end
			end
			if n.key == "needs_input" and tern_needs == true then
				notice_ack(cx, host, host_nid, "skipped")
			else
				local pane = if remote then nil else pane_of(cx, n.block)
				local title = tostring(n.title)
				if remote then
					title = remote_title(snap, n, title, remote.name)
				end
				local okn, posted = pcall(function(): any
					return cx:notify({ id = id, title = title, body = tostring(n.body or ""), pane = pane })
				end)
				if okn and posted == true then
					notice_ack(cx, host, host_nid, "posted")
				else
					notice_toast(cx, if remote then { kind = n.kind, level = n.level, title = title, body = n.body } else n, now)
					notice_ack(cx, host, host_nid, "toasted")
				end
				covered[tostring(n.run_id)] = true
				if n.kind == "paused" and type(n.job_id) == "string" then
					covered[n.job_id] = true
				end
			end
		end
	end
	if remote ~= nil then
		return covered
	end
	-- A run marked seen: clear its pane's alert too, so Tern's inbox and tab marks agree.
	for _, r in (if type(snap.recent) == "table" then snap.recent else {}) :: { any } do
		local rid = tostring(r.run_id)
		if r.acked == true and not seen_runs[rid] then
			seen_runs[rid] = true
			local pane = if seen_primed then pane_of(cx, r.block) else nil
			if pane ~= nil then
				pcall(function()
					cx.session:clear_alert(pane)
				end)
			end
		end
	end
	seen_primed = true
	return covered
end

-- A click on one of this plugin's notifications. Tern is already in front, on the run's pane when it is still
-- open; otherwise the run is opened (its session resumed in this window), or the manager when the run is gone.
-- A remote host's notification ("@<host>/<id>") opens the run on that host. Returns what it did: "pane",
-- "open_run" or "manager".
function status.on_click(ev: NotificationActionEvent, cx: WindowCx): string
	if ev.pane ~= nil then
		return "pane"
	end
	local id = if type(ev.id) == "string" then ev.id else ""
	local host: any = "local"
	local host_name, rest = id:match("^@(.*)/(r_[%w_]+:.*)$")
	if host_name ~= nil then
		host = nil
		for _, h in wsnap.hosts() do
			if h.kind == "remote" and h.name == host_name then
				host = h.id
				break
			end
		end
		id = rest :: string
	end
	local run_id = id:match("^(r_[%w_]+):")
	if run_id ~= nil and host ~= nil then
		if host == "local" then
			wsnap.poll()
		end
		local snap = wsnap.get(host) or {}
		for _, field in { "inflight", "recent", "notices" } do
			for _, r in (if type(snap[field]) == "table" then snap[field] else {}) :: { any } do
				if type(r) == "table" and r.run_id == run_id then
					link.send(cx, host, "open_run", { run_id = run_id }, function(reply, rcx)
						if reply.ok ~= true then
							(rcx or cx):toast("error", "Agent Scheduler", tostring(reply.error))
						end
					end)
					return "open_run"
				end
			end
		end
	end
	cx:action(CMD_OPEN)
	return "manager"
end

local ready_shown = false
local remote_stall: { [string]: boolean } = {} -- remote hosts whose stall was toasted, by memo key
local outdated_shown: { [string]: boolean } = {} -- remote host names told about being out of date

-- Test hook: forgets the toast baseline, the ready toast, the chords read and the notices answered.
function status.reset()
	ready_shown = false
	chords = {}
	noticed = {}
	seen_runs = {}
	seen_primed = false
	memos = {}
	view = { seg = nil, stalled = false, stall_age = 0, setup_bad = false, needs = {}, context = nil }
	window_widget = false
	remote_stall = {}
	outdated_shown = {}
end

-- ---- other hosts -----------------------------------------------------------------------------------

type RemoteSnap = { remote: Remote, snap: { [string]: any }, hot: { [string]: any }?, hb_at: number? }

-- The remote hosts whose Agent Scheduler answered, with their cached snapshots.
local function remotes(): { RemoteSnap }
	local out: { RemoteSnap } = {}
	for _, h in wsnap.hosts() do
		if h.kind == "remote" and h.state == "ok" then
			local snap, hot = wsnap.get(h.id)
			if snap ~= nil then
				table.insert(out, { remote = { key = tostring(h.id), id = h.id, name = h.name }, snap = snap, hot = hot, hb_at = h.hb_at })
			end
		end
	end
	return out
end

-- Adds other hosts' runs that need you to the view, after this machine's, as copies carrying `host` (what
-- link.send takes) and `host_name`. The segment then counts them too, unless it already warns about this machine.
local function add_remote_needs(v: View, snap: { [string]: any }?, rs: { RemoteSnap }, now: number)
	local extra: { any } = {}
	local running = 0
	for _, r in rs do
		for _, run in (if type(r.snap.inflight) == "table" then r.snap.inflight else {}) :: { any } do
			if run.state == "needs_input" then
				local copy = table.clone(run)
				copy.host = r.remote.id
				copy.host_name = r.remote.name
				table.insert(extra, copy)
			elseif run.state == "running" or run.state == "launching" then
				running += 1
			end
		end
	end
	if #extra == 0 then
		return
	end
	table.sort(extra, function(a, b)
		return num(a.since) < num(b.since)
	end)
	local needs = table.clone(v.needs)
	for _, r in extra do
		table.insert(needs, r)
	end
	v.needs = needs
	if v.stalled or v.setup_bad then
		return
	end
	for _, run in (if snap ~= nil and type(snap.inflight) == "table" then snap.inflight else {}) :: { any } do
		if run.state == "running" or run.state == "launching" then
			running += 1
		end
	end
	v.seg = needs_seg(needs, running, now)
end

-- The view of every host: this machine's segment and card, plus other hosts' runs that need you.
local function build_view(now: number, skip_stall: boolean?): (View, { RemoteSnap })
	local snap, hot = wsnap.get()
	local v = status.compute(snap, hot, now, skip_stall)
	local rs = remotes()
	add_remote_needs(v, snap, rs, now)
	if next(paused_hooks) ~= nil then
		v.seg = PAUSED_SEG
	end
	return v, rs
end

-- ---- upvalue accessors -----------------------------------------------------------------------------

function status.view(): View
	return view
end

-- Recomputes only the view (no toasts, no refresh) from the cached snapshots.
function status.recompute(now: number)
	view = build_view(now)
end

-- A `budget` event: `hook` paused or resumed. While any hook is paused the segment says so.
function status.budget(hook: string, state: string)
	if state == "paused" then
		paused_hooks[hook] = true
	else
		paused_hooks[hook] = nil
	end
	status.recompute(os.time())
	sync_widget(view)
	pcall(tern.chrome.refresh)
end

-- Runs that need the user: this machine's oldest first, then other hosts' (with `host` and `host_name`).
function status.needs(): { any }
	return view.needs
end

-- The status line for Carly's request context, or nil; carly.context_text fits it to Tern's cap.
function status.context(): string?
	return view.context
end

-- ---- timer + registration --------------------------------------------------------------------------

local stall_toasted = false
local last_key = ""
local last_refresh = 0
local last_update = 0

local function seg_key(seg: StatusSegment?): string
	if seg == nil then
		return ""
	end
	return table.concat({ seg.text, seg.icon or "", seg.tone or "", seg.command or "" }, "\0")
end

-- Another host's scheduler counts as stalled when this window hasn't seen its heartbeat move for the stall limit
-- while it has active jobs. Measured on this machine's clock, so the two clocks needn't agree.
local function remote_stall_age(r: RemoteSnap, now: number): number?
	if r.hb_at == nil then
		return nil
	end
	local active = false
	for _, j in (if type(r.snap.jobs) == "table" then r.snap.jobs else {}) :: { any } do
		if is_active(j) then
			active = true
			break
		end
	end
	local age = now - (r.hb_at :: number)
	if active and age > math.max(STALL_MIN_S, 3 * const.TICK_S) then
		return age
	end
	return nil
end

-- Other hosts: their notices and toasts, named after the host; a stall toast each; and one quiet note per session
-- for a host whose Agent Scheduler is too old to answer.
local function update_remotes(cx: WindowCx, rs: { RemoteSnap }, now: number, asleep: boolean)
	for _, r in rs do
		local covered = status.notices(cx, r.snap, now, r.remote)
		for _, t in status.diff(r.snap, r.hot, now, cx, covered, r.remote) do
			cx:toast(t.level, t.text, t.sub)
		end
		local age = if asleep then nil else remote_stall_age(r, now)
		if age ~= nil and not remote_stall[r.remote.key] then
			remote_stall[r.remote.key] = true
			cx:toast(
				"error",
				"Agent Scheduler on " .. r.remote.name .. " hasn't ticked lately",
				"Last tick seen " .. span(age) .. " ago. If Tern paused it for running too long, it resumes on its own. If not, reload Agent Scheduler on " .. r.remote.name .. "."
			)
		elseif age == nil and not asleep then
			remote_stall[r.remote.key] = nil
		end
	end
	for _, h in wsnap.hosts() do
		if h.kind == "remote" and h.state == "outdated" and not outdated_shown[h.name] then
			outdated_shown[h.name] = true
			cx:toast("info", "Agent Scheduler on " .. h.name .. " is out of date.", "Update it there to see its runs here.")
		end
	end
end

-- Recomputes the view from the cached snapshots, toasts what changed and refreshes the segment when
-- it differs (and at least once a minute). `cx` may be nil when the timer gave none.
function status.update(cx: WindowCx?, now: number)
	local snap, hot = wsnap.get()
	-- A gap much longer than the refresh interval means this window was asleep or throttled; the host
	-- heartbeat can't be judged until it has had a chance to run again.
	local asleep = last_update > 0 and now - last_update > 3 * REFRESH_MS / 1000
	last_update = now
	local nv, rs = build_view(now, asleep)
	view = nv
	sync_widget(nv)

	if cx ~= nil then
		if hot ~= nil and hot.welcome == true and not ready_shown then
			ready_shown = true
			cx:toast("info", "Agent Scheduler is ready.", key_or_palette(status.chord(cx, CMD_OPEN, now), "open the manager", "Open manager"))
		end
		if snap ~= nil then
			local covered = status.notices(cx, snap, now)
			for _, t in status.diff(snap, hot, now, cx, covered) do
				cx:toast(t.level, t.text, t.sub)
			end
		end
		if nv.stalled and not stall_toasted then
			stall_toasted = true
			cx:toast(
				"error",
				"Agent Scheduler hasn't ticked lately",
				"Last tick "
					.. span(nv.stall_age)
					.. " ago. If Tern paused it for running too long, it resumes on its own. If not, run “Agent Scheduler: Reload” from the palette."
			)
		elseif not nv.stalled then
			stall_toasted = false
		end
		update_remotes(cx, rs, now, asleep)
	end

	local key = seg_key(nv.seg)
	if key ~= last_key or now - last_refresh >= FORCE_REFRESH_S then
		last_key = key
		last_refresh = now
		pcall(tern.chrome.refresh)
	end
end

local function after_sync(cx: WindowCx?)
	local t0 = tern.now()
	local ok, err = pcall(status.update, cx, os.time())
	if not ok then
		tern.log.warn("tern-agent-scheduler: status", err)
	end
	local took = tern.now() - t0
	if took >= const.WINDOW_SLOW_MS then
		tern.log.warn(string.format("tern-agent-scheduler: status pass took %.1f ms", took))
	end
end

-- One refresh: every host's snapshot (wsnap.sync_all), then the view and toasts once all of them answered.
-- Without a cx this machine's files are read instead.
function status.pass(cx: WindowCx?)
	if cx == nil then
		pcall(wsnap.poll)
		after_sync(nil)
		return
	end
	local ok, err = pcall(wsnap.sync_all, cx, function(_changed: boolean, rcx: WindowCx?)
		after_sync(rcx or cx)
	end)
	if not ok then
		tern.log.warn("tern-agent-scheduler: sync", err)
		after_sync(cx)
	end
end

-- Every 5 s, or 3 s while any host has a run in flight.
local function arm()
	tern.timer(if wsnap.any_inflight() then REFRESH_INFLIGHT_MS else REFRESH_MS, function(cx: WindowCx?)
		arm()
		status.pass(cx)
	end)
end

-- Registers the status segment, the window's widget when it needs one (sync_widget), and their refresh timer.
function status.register()
	if registered then
		return
	end
	registered = true
	-- A click on a notification this plugin posted (status.notices).
	local okc, cerr = pcall(tern.on, "notification_action", function(ev: NotificationActionEvent, cx: WindowCx)
		local ok, err = pcall(status.on_click, ev, cx)
		if not ok then
			tern.log.warn("tern-agent-scheduler: notification click", err)
		end
	end)
	if not okc then
		tern.log.debug("tern-agent-scheduler: no notification_action event", cerr)
	end
	tern.chrome.status(function(_pane: StatusPaneInfo): { StatusSegment }?
		local seg = view.seg
		if seg == nil then
			return nil
		end
		return { seg }
	end)
	sync_widget(view)
	arm()
end

return status
