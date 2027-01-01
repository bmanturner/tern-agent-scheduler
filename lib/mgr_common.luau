--!strict
local timefmt = require("./timefmt")
-- Manager (host block) shared state type, copy and small helpers. Required by every lib/mgr_*.luau view;
-- calls tern.* only inside functions.

local ui = tern.ui
local textfield = require("./textfield")
local validate = require("./validate")
local platform = require("./platform")
local snapshot = require("./snapshot")
local fmt = require("./fmt")
local states = require("./states")

local C = {}

export type Obj = { [string]: any }

-- One selectable row of the list view.
export type Row = {
	sec: string,
	key: string,
	id: string,
	kind: string, -- "job" | "run" | "invalid"
	job: Obj?,
	run: Obj?,
	js: Obj?,
	error: string?,
}

export type Form = {
	id: string?,
	title: string,
	name: textfield.Field,
	prompt: textfield.Field,
	when: textfield.Field,
	-- "job" | "only_when": the page of the form being shown.
	page: string,
	folder: textfield.Field,
	role: string,
	profile: string, -- the omp profile runs use; "default" for omp's default profile
	overlap: string, -- skip | queue | parallel; no row yet, kept from the job or a job file
	extensions: { string }, -- omp extension paths runs load (`-e`); no row yet, kept from the job, a copy or a job file
	session: textfield.Field, -- the Tern session runs open in; empty for the one in Settings
	notify: string, -- "issues" | "off": the job's own notifications; no row, kept from the job, a copy or a job file
	catch_up: string,
	approval: string,
	stop_s: number,
	quiet_ok: boolean,
	notify_results: boolean, -- notify when a finished run has something to report (job.notify_results)
	max_cost: number?, -- the spend cap (USD), nil for none
	untrusted: boolean, -- ignore the folder's omp settings (job.untrusted_project)
	-- When: "schedule" (the `when` text) or "event" (the on_ rows, saved as job.on). on_job is a job id ("" = none
	-- picked), on_long the command's least duration in minutes (0 = any), on_cooldown_s the saved cooldown, kept.
	trigger: string,
	on_event: string,
	on_job: string,
	on_outcome: string,
	on_pattern: textfield.Field,
	on_long: number,
	on_scope: string,
	on_cooldown_s: number?,
	-- Only when page: one switch per condition and its values. c_branch "" = this folder's current branch;
	-- c_runs / c_usd nil = no limit on that.
	c_commits: boolean,
	c_branch: string,
	c_paths: textfield.Field,
	c_window: boolean,
	c_days: { number },
	c_from: number,
	c_to: number,
	c_outside: boolean,
	c_limits: boolean,
	c_runs: number?,
	c_usd: number?,
	c_per: string,
	c_check: boolean,
	c_script: textfield.Field,
	-- Ask an AI: the question (edited like the prompt) and the model role that answers it ("smol" default).
	c_ask: boolean,
	c_ask_prompt: textfield.Field,
	c_ask_role: string,
	-- Branches of the form's folder (loaded like roles).
	branches: { string }?,
	branches_for: string?,
	branches_err: string?,
	-- Last "Check now" result on the Only when page; `checking` while it runs, `check_token` tells a stale answer.
	verdict: any?,
	checking: boolean?,
	check_token: any?,
	enabled: boolean,
	focus: string?,
	-- Text row being edited (name, prompt, when, folder) and its text when editing began.
	editing: { row: string, initial: string, picked: boolean? }?, -- picked: when_picked as the When edit began
	-- Choice row whose menu is open.
	menu: { row: string, option: string }?,
	touched: { [string]: boolean },
	submitted: boolean,
	-- Extra (async) errors by row: folder existence, role missing.
	extra: { [string]: string },
	roles: { string }?,
	roles_for: string?, -- the folder (and, for a named profile, "<profile>|" before it) the roles were read for
	roles_err: string?,
	folder_ok: { path: string, ok: boolean }?,
	orig: { [string]: any },
	esc_at: number?,
	busy: boolean,
	-- The job's own late limit, kept when editing (nil = the global setting).
	catch_up_window_s: number?,
	-- Draft file opened with ctrl+o and the text written to it then; a different file text means it was edited there.
	draft_path: string?,
	draft_seed: string?,
	-- The job being edited is a finished one-shot: changing When re-activates it.
	was_done: boolean?,
	-- When was picked in this form: chosen from presets, or its text changed while editing (Esc puts it back). Save then
	-- reads a one-time When again (mgr_form_model new_time).
	when_picked: boolean?,
	-- The Schedule text a New job was seeded with, while untouched: typing onto it replaces it.
	when_default: string?,
	-- Job id whose Detail the form returns to on close (opened from Detail).
	return_to: string?,
}

export type Sheet = {
	kind: string, -- roles | presets | branches | time | setup | settings | help | first_run | confirm_stop | run_anyway | conditions
	-- picker
	query: textfield.Field?,
	sel: string?,
	-- confirm_stop / first_run
	run_id: string?,
	job_id: string?,
	-- settings sheet
	focus: string?,
	editing: { row: string, initial: string, option: string? }?,
	field: textfield.Field?,
	warnings: { [string]: string }?,
	checking: boolean?,
	checked_at: number?,
	text: string?,
	code: string?,
	override: string?,
	verdict: any?,
	-- time sheet: which row it sets (c_from | c_to); roles sheet: c_ask_role when it picks the Ask an AI model
	-- (nil = the job's own role).
	row: string?,
}

export type State = {
	cx: BlockCx,
	pane_id: string,
	window: string?, -- key of the window this manager is in, from the latest event that carried one (`ev.window`)
	token: number?,
	mode: string, -- "list" | "detail" | "form"
	sel: { sec: string, key: string }?,
	sel_idx: number,
	-- Node id of the row the list last scrolled into view (L.view); nil while main isn't the list.
	revealed: string?,
	folds: { [string]: boolean },
	detail: { job_id: string, sel: string?, expanded: string? }?,
	form: Form?,
	sheet: Sheet?,
	-- Job id armed for deletion by a first `d`.
	armed: string?,
	-- A short message for the dock's first line (errors from Run now, discard prompt), and its span tone
	-- (nil = "warning").
	notice: string?,
	notice_at: number,
	notice_tone: string?,
	example_sel: number,
	-- Folder the manager was opened for (the focused pane's); default for new jobs.
	cwd_hint: string?,
	-- tern.now() (ms) until which the last delete can be undone.
	undo_until: number?,
	split_focus: boolean?,
	history_baseline: any?,
	looked_at: number?,
	seen_results: { [string]: boolean }?,
	seen_pending: { [string]: boolean }?,
	-- Failure label last sent with cx:status, and whether one was sent at all (C.sync_status).
	status_label: string?,
	status_synced: boolean?,
	-- The kind of text field ("input" | "editor") the view being built draws (C.field_card), and the one the last
	-- render focused (C.follow_field).
	field_kind: string?,
	field_focused: string?,
	-- When the form last had a key (tern.now()), and whether a focus waits for the keys to pause (C.follow_field).
	typed_at: number?,
	focus_waiting: boolean?,
	-- Set by the block's `unmount` (pane closed, exited or reloaded): timers holding the state stop on it.
	unmounted: boolean?,
}

C.SPLIT_COLS = 150

C.AVAILABILITY = "Jobs run while Tern's session service is running, and Agent Scheduler keeps it running while it's installed. After a restart nothing runs until you open Tern, unless Start at login is on in Tern's Settings › Sessions. Nothing runs while your "
	.. platform.machine()
	.. " is asleep; Keep awake during runs holds it awake for runs already in progress."

C.NO_WINDOW =
	"With no Tern window open, a run that stops for approval waits until you open one or its time limit ends. Failed starts, early exits, time-outs and blocked jobs still notify you."

C.HANDS_OFF_WARNING =
	"Hands-off runs commands and edits files as you, with your credentials, while you're away. Only use it for prompts you'd trust unattended."

C.APPROVALS = {
	{ value = "yolo", label = "Hands-off (default)", detail = "Never asks. Runs commands and edits files as you." },
	{ value = "write", label = "Ask before commands", detail = "Edits files on its own; waits for you before running shell commands." },
	{ value = "always_ask", label = "Ask for everything", detail = "Waits for you before any edit or command." },
}

C.CATCH_UPS = {
	{ value = "within", label = "Run once when you're back, if under 3h late" },
	{ value = "always", label = "Run once, however late" },
	{ value = "skip", label = "Skip missed runs" },
}

C.STOPS = {
	{ s = 300, label = "5 min" },
	{ s = 900, label = "15 min" },
	{ s = 1800, label = "30 min" },
	{ s = 3600, label = "1 hour" },
	{ s = 7200, label = "2 hours" },
	{ s = 14400, label = "4 hours" },
	{ s = 21600, label = "6 hours" },
	{ s = 28800, label = "8 hours" },
}

-- State words, glyphs and tones live in lib/states.luau (no requires, so the window's widget shares it).
export type StateLook = states.Look
C.state_look = states.look

-- Who paused a job a script paused (state `paused_reason` "script"): the request's source, else "a script".
function C.paused_by(js: any): string
	local by = if type(js) == "table" then js.paused_by else nil
	return if type(by) == "string" and by ~= "" then by else "a script"
end
C.run_kind = states.run_kind
C.in_flight = states.in_flight

function C.trim(s: string): string
	return (string.match(s, "^%s*(.-)%s*$") or "")
end

-- `node` with `props` merged into its props.
function C.with(node: Node, props: { [string]: any }): Node
	local p: { [string]: any } = node.p or {}
	for k, v in props do
		p[k] = v
	end
	node.p = p
	return node
end

-- Who made a job, for list and live rows; nil for the user's own. wide=false gives a one-glyph mark.
function C.creator_mark(job: any, wide: boolean): string?
	if job.created_by == "carly" then
		return if wide then "by Carly" else "✦"
	elseif job.created_by == "script" then
		if not wide then
			return "⚙"
		end
		local src = job.created_source
		return "by " .. (if type(src) == "string" and src ~= "" then src else "script")
	end
	return nil
end

function C.text(spans: Spans, key: string): Node
	return C.with(ui.text(spans), { key = key })
end

function C.now(): number
	return os.time()
end

function C.home(): string
	return tern.getenv("HOME") or ""
end

function C.tilde(path: string): string
	return validate.tilde(path, C.home())
end

-- Posts a toast; host block cx has toast.
function C.toast(state: State, level: string, text: string, sub: string?)
	pcall(function()
		state.cx:toast(level :: any, text, sub)
	end)
end

function C.notice(state: State, text: string?, tone: string?)
	state.notice = text
	state.notice_tone = tone
	state.notice_at = tern.now()
end

-- Where the manager's requests come from, so runs open and panes show in its window.
function C.origin(state: State): { window: string?, block: string? }
	return { window = state.window, block = state.pane_id }
end

-- Sends a raw `focus` frame op (`target` nil = clear focus).
function C.focus(cx: BlockCx, target: string?)
	pcall(function()
		local t: any = if target ~= nil then target else tern.json.null
		cx:frame({ { "focus", t } })
	end)
end

-- Seconds as "14h", "12m", "2h 20m" (minutes dropped over 3 h), "3d".
function C.span_text(secs: number): string
	local s = math.max(0, secs)
	if s < 60 then
		return "<1m"
	elseif s < 3600 then
		return string.format("%dm", s // 60)
	elseif s < 10800 then
		local m = (s % 3600) // 60
		return if m == 0 then string.format("%dh", s // 3600) else string.format("%dh %dm", s // 3600, m)
	elseif s < 86400 then
		return string.format("%dh", s // 3600)
	end
	return string.format("%dd", s // 86400)
end

function C.in_text(t: number, now: number): string
	local d = t - now
	if d <= 0 and d > -60 then
		return "now"
	elseif d < 0 then
		return C.span_text(-d) .. " ago"
	end
	local minutes = math.ceil(d / 60)
	if minutes < 60 then return string.format("in %dm", minutes) end
	if minutes < 1440 then
		return string.format("in %dh%s", minutes // 60, if minutes % 60 == 0 then "" else string.format(" %dm", minutes % 60))
	end
	return string.format("in %dd%s", minutes // 1440, if (minutes % 1440) // 60 == 0 then "" else string.format(" %dh", (minutes % 1440) // 60))
end

-- The Delete action's label: "Delete" until a first press arms it, then "Delete <job>?". Dock, menus and details.
function C.delete_label(state: State, job_id: string, name: string): string
	return if state.armed == job_id then "Delete " .. name .. "?" else "Delete"
end

function C.abs(t: number): string
	return timefmt.stamp(t)
end

local function day_key(t: number): string
	return os.date("%Y-%m-%d", t)
end

-- UX §0 relative time rules: time today, "tomorrow 09:00", "Mon 09:00" within 6 days, else "12 Oct 09:00".
function C.when_text(t: number, now: number): string
	local hm = timefmt.date("%H:%M", t)
	if day_key(t) == day_key(now) then
		return hm
	elseif day_key(t) == day_key(now + 86400) then
		return "tomorrow " .. hm
	elseif day_key(t) == day_key(now - 86400) then
		return "yesterday " .. hm
	elseif math.abs(t - now) < 6 * 86400 then
		return timefmt.date("%a ", t) .. hm
	end
	return (string.gsub(timefmt.date("%d %b ", t), "^0", "")) .. hm
end

-- A Tern button sending `act` (`act=value` with a value) on click; `keys` are the kbd key names its keycaps show.
function C.action_button(label: string, keys: { string }, variant: ButtonVariant, act: string, id: string, value: string?, size: ("md" | "sm")?): Node
	return tern.ui.button(label, {
		key = id,
		keys = if #keys > 0 then keys else nil,
		variant = variant,
		size = size,
		actions = { click = act .. (if value then "=" .. value else "") },
	})
end

function C.cost_text(cost: any): string
	if type(cost) ~= "number" then
		return "—"
	elseif cost < 0.005 then
		return "<$0.01"
	end
	return string.format("$%.2f", cost)
end

function C.duration_text(secs: number): string
	local s = math.max(0, math.floor(secs))
	if s < 60 then
		return string.format("%ds", s)
	elseif s < 3600 then
		return string.format("%dm %02ds", s // 60, s % 60)
	end
	return string.format("%dh %02dm", s // 3600, (s % 3600) // 60)
end

function C.stop_label(s: number): string
	for _, o in C.STOPS do
		if o.s == s then
			return o.label
		end
	end
	if s % 3600 == 0 then
		return string.format("%d h", s // 3600)
	end
	return string.format("%d min", s // 60)
end

function C.approval_label(v: string?): string
	for _, o in C.APPROVALS do
		if o.value == v then
			return (string.gsub(o.label, " %(default%)$", ""))
		end
	end
	return tostring(v)
end

function C.catch_up_label(v: string?, window_s: number?): string
	if v == "always" then
		return "Run once, however late"
	elseif v == "skip" then
		return "Skip missed runs"
	end
	local w = window_s or 10800
	local text = if w % 3600 == 0 then string.format("%dh", w // 3600) else string.format("%dm", w // 60)
	return "Run once when you're back, if under " .. text .. " late"
end

-- Width tiers of the main region (UX §3.3): 4 everything, 3 drops the folder, 2 drops role chip and cost, 1 name + value.
function C.tier(cols: number): number
	if cols >= 100 then
		return 4
	elseif cols >= 80 then
		return 3
	elseif cols >= 60 then
		return 2
	end
	return 1
end

-- The item id of row `key` in list `sec`, and the reverse.
function C.item_id(sec: string, key: string): string
	return "main." .. sec .. "." .. key
end

function C.parse_item(item: any): (string?, string?)
	if type(item) ~= "string" then
		return nil, nil
	end
	local sec, key = string.match(item, "([%w_%-]+)%.([%w_%-:]+)$")
	return sec, key
end

function C.is_shift_letter(k: Key, letter: string): boolean
	local n = k.name
	return n == string.upper(letter) or (n == letter and k.shift)
end

function C.arr<T>(t: T): T
	return tern.json.array(t)
end

-- The id of the text field a prefs page (keyed "prefs" in main) shows in its editor card while a text row is edited.
C.FIELD_ID = "main.prefs.pe.text"

-- The foot of a field card: the label and keycaps of its commit button (`field_done`, Enter or ⌃Enter) and of its Esc
-- button (`field_revert`), the field's other keys ("⇥ next") if any, and `low` to draw the card at the page's foot,
-- for a row near the top that a card at the top would cover.
export type FieldFoot = { done: string, done_keys: { string }, revert: string, keys: string?, low: boolean? }

-- The glass card over a prefs page (the prefs node's child, in its editor slot) for editing one text row: `title` over
-- the field, then Done and Revert buttons (so a pointer or a touch can finish or undo the edit) and the other keys.
-- The field is an `editor` (multi-line) or an `input`, keyed so it is C.FIELD_ID, with Tern's native editing when it's
-- on, in the row's own face (mono only for a mono row); `props` adds the field's own (placeholder, mono, maxLines).
-- Marks it for C.follow_field.
function C.field_card(state: State, kind: "editor" | "input", title: Spans, f: textfield.Field, props: { [string]: any }, foot: FieldFoot): Node
	local p = table.clone(props)
	p.key = "text"
	p.text = f.text
	p.cursor = textfield.utf16(f)
	-- A `field` takes the region's sans face unless it is `mono`; the default `well` would stay mono.
	p.variant = "field"
	p.mono = props.mono == true
	state.field_kind = kind
	local acts: { Node } = {
		C.action_button(foot.done, foot.done_keys, "primary", "field_done", "done", nil, "sm"),
		C.action_button(foot.revert, { "esc" }, "quiet", "field_revert", "revert", nil, "sm"),
	}
	if foot.keys ~= nil then
		table.insert(acts, C.text({ ui.span(foot.keys, "muted") } :: Spans, "keys"))
	end
	return C.with(ui.col({
		C.text(title, "title"),
		ui.node(kind, p),
		ui.node("row", { key = "foot", gap = "sm", wrap = true }, acts),
	}), { key = "pe", slot = "editor", role = if foot.low then "tas.field-card-low" else "tas.field-card" })
end

-- Tern drops a key that arrives while a field is taking the focus, so a field opened while the user types (typing onto
-- a row, or typing right after Enter) takes it only once the keys pause this long. Until then each key reaches the
-- key handler, which edits the same text the field shows.
C.FOCUS_QUIET_MS = 300

-- After a view: focuses the text field it shows, or clears the focus once none shows. Sent from the render, the focus
-- names the field this render adds. A field of another kind under the same id is a new node, so it's focused again.
function C.follow_field(state: State)
	local kind = state.field_kind
	if kind == state.field_focused then
		return
	end
	if kind ~= nil and state.typed_at ~= nil then
		local quiet = tern.now() - state.typed_at
		if quiet < C.FOCUS_QUIET_MS then
			if not state.focus_waiting then
				state.focus_waiting = true
				-- whole milliseconds, at least one: a timer due now would run again at the same tern.now()
				tern.timer(math.max(1, math.ceil(C.FOCUS_QUIET_MS - quiet)), function()
					state.focus_waiting = nil
					if not state.unmounted then
						C.follow_field(state)
					end
				end)
			end
			return
		end
	end
	state.field_focused = kind
	C.focus(state.cx, if kind ~= nil then C.FIELD_ID else nil)
end

-- Re-renders after an async callback; the pane may be gone by then.
function C.render(state: State)
	pcall(function()
		state.cx:render()
	end)
end

-- Mirrors the status line's failure count onto the block (cx:status): "error" with the label while failed runs are
-- unacknowledged, cleared otherwise. Calls Tern only when the label changed. Never "working"/"blocked": either
-- makes Tern ask before the manager pane closes.
function C.sync_status(state: State)
	local snap, hot = snapshot.last()
	local recent = if snap ~= nil and type(snap.recent) == "table" then snap.recent :: { any } else {}
	local label = if hot ~= nil then fmt.failed_label(tonumber(hot.failed_unseen) or 0, recent) else nil
	if label ~= nil then
		label = fmt.clip(label, 200)
	end
	if state.status_synced and label == state.status_label then
		return
	end
	state.status_synced = true
	state.status_label = label
	pcall(function()
		if label ~= nil then
			state.cx:status("error", { msg = label })
		else
			state.cx:status(nil)
		end
	end)
end

return C
