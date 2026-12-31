--!strict
-- lib/triggers.luau : event triggers, a job's `on` (host only). The sources (host.luau's command events,
-- lib/daemon_events.luau's agent states, the runner's job outcomes) call triggers.event, which only queues. The
-- runner's pump calls triggers.pump, which matches queued events against jobs, applies the loop guards (the plugin's
-- own run panes, a job's own events, chain depth), holds "needs you" for 60 s, collapses a job's events within 30 s
-- into one run, applies the cooldown, and starts the run through the runner's start hook (trigger "event"), where
-- everything a scheduled run obeys still applies. The queue of pending runs and held panes is saved in state.json
-- (jobs.trigger_queue), so a reload keeps it; events that happen while Tern isn't running are lost.
local jobs = require("./jobs")
local store = require("./store")
local untrusted = require("./untrusted")
local validate = require("./validate")

local triggers = {}

triggers.DEBOUNCE_S = 30 -- a job's events within this collapse into one run
triggers.NEEDS_YOU_S = 60 -- a pane must still wait for input this long to count as needing you
triggers.MAX_DEPTH = 3 -- job chains stop after this many runs started by job events
local INCOMING_MAX = 200
local LINE_MAX = 500
local TITLE_MAX = 120
local SUMMARY_MAX = 600
local PHRASE_LINE_MAX = 60

export type Hooks = {
	-- true for a pane the plugin's own runs use (dropped: a run never triggers anything from its pane)
	own_pane: (pane: number) -> boolean,
	-- claims a run of `job` with trigger "event" and returns its id; nil when it couldn't be written (the event
	-- stays pending)
	start: (job: { [string]: any }, event: { [string]: any }, depth: number) -> string?,
}

local incoming: { { [string]: any } } = {}
local hooks: Hooks? = nil
local glob_cache: { [string]: string } = {}

-- The runner's hooks, set once it has loaded.
function triggers.configure(h: Hooks)
	hooks = h
end

-- A source reports an event; `at` is unix seconds:
--   {kind="command", pane, line, status, took_ms, cwd?, at}                                  a command finished
--   {kind="agent_state", pane, state="working"|"waiting"|"done"|"error"|"idle", cwd?, title?, at}  an agent's state
--   {kind="job", job_id, run_id, outcome="failed"|"finished"|"reported", summary?, depth, at}     a run ended
-- Only queues (a host hook has 2 s, matching costs nothing here); triggers.pump does the rest. The oldest is dropped
-- when the queue is full.
function triggers.event(ev: { [string]: any })
	if type(ev) ~= "table" then
		return
	end
	if #incoming >= INCOMING_MAX then
		table.remove(incoming, 1)
	end
	table.insert(incoming, ev)
end

-- ---------- text ----------

-- `s` cut to at most `max` bytes, never inside a character.
local function cut(s: string, max: number): string
	if #s <= max then
		return s
	end
	local i = max
	while i > 0 do
		local b = s:byte(i + 1)
		if b ~= nil and b >= 0x80 and b < 0xC0 then
			i -= 1
		else
			break
		end
	end
	return s:sub(1, i)
end

-- One line of untrusted text (a command line, a pane title, a summary): cleaned, whitespace collapsed, cut.
local function clean_line(s: any, max: number): string?
	if type(s) ~= "string" then
		return nil
	end
	local t = untrusted.clean(s):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
	if t == "" then
		return nil
	end
	return cut(t, max)
end

local function squash(s: string): string
	return (s:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""))
end

-- A folder as compared: ~ expanded, /private/tmp|var|etc as /tmp|var|etc (Tern reports real paths), no trailing /.
local function norm_dir(p: string, home: string): string
	if p == "~" then
		p = home
	elseif p:sub(1, 2) == "~/" then
		p = home .. p:sub(2)
	end
	local rest = p:match("^/private(/.*)$")
	if rest ~= nil then
		local top = rest:match("^/([^/]+)")
		if top == "tmp" or top == "var" or top == "etc" then
			p = rest
		end
	end
	return validate.strip_slashes(p)
end

local function under(path: string, folder: string): boolean
	return path == folder or folder == "/" or path:sub(1, #folder + 1) == folder .. "/"
end

-- The trimmed command line matched against a glob (`*` any text, `?` one character), whitespace runs as one space.
function triggers.glob(pattern: string, line: string): boolean
	local p = squash(pattern)
	local lp = glob_cache[p]
	if lp == nil then
		local out = { "^" }
		for i = 1, #p do
			local c = p:sub(i, i)
			if c == "*" then
				table.insert(out, ".*")
			elseif c == "?" then
				table.insert(out, ".")
			elseif c:match("^%w$") then
				table.insert(out, c)
			else
				table.insert(out, "%" .. c)
			end
		end
		table.insert(out, "$")
		lp = table.concat(out)
		glob_cache[p] = lp
	end
	return squash(line):find(lp :: string) ~= nil
end

local function shown_dir(cwd: any): string?
	if type(cwd) ~= "string" or cwd == "" then
		return nil
	end
	local home = jobs.home()
	return clean_line(validate.tilde(norm_dir(cwd, home), validate.strip_slashes(home)), 200)
end

local function job_name(id: any, fallback: any): string
	local j = if type(id) == "string" then jobs.get(id) else nil
	if j ~= nil then
		return tostring(j.name)
	end
	return clean_line(fallback, 80) or "another job"
end

-- The event as a short phrase without its pane ("`npm test` failed", "an agent finished in ~/app",
-- "nightly-tests reported something"): the manager's "Last event", "Last skipped" and "started by" lines.
local function phrase(ev: { [string]: any }): string
	if ev.kind == "command" then
		local line = clean_line(ev.line, LINE_MAX) or ""
		line = (line:gsub("`", "'"))
		if #line > PHRASE_LINE_MAX then
			line = cut(line, PHRASE_LINE_MAX) .. "…"
		end
		return string.format("`%s` %s", line, if tonumber(ev.status) == 0 then "succeeded" else "failed")
	elseif ev.kind == "agent_state" then
		local dir = shown_dir(ev.cwd)
		local where = if dir ~= nil then " in " .. dir else ""
		if ev.state == "needs_you" then
			return "an agent needs you" .. where
		end
		return (if ev.state == "error" then "an agent failed" else "an agent finished") .. where
	end
	local verb = if ev.outcome == "failed" then "failed" elseif ev.outcome == "reported" then "reported something" else "finished"
	return job_name(ev.job_id, ev.job_name) .. " " .. verb
end

-- The record a run keeps of the event that started it (run.trigger_event): kind, phrase, pane and time, plus the
-- cleaned facts trigger.md tells the run. Never any pane output.
local function facts(ev: { [string]: any }, text: string, now: number): { [string]: any }
	local f: { [string]: any } = {
		kind = ev.kind,
		text = text,
		pane = tonumber(ev.pane),
		at = tonumber(ev.at) or now,
	}
	if ev.kind == "command" then
		f.line = clean_line(ev.line, LINE_MAX)
		f.status = tonumber(ev.status)
		f.took_ms = tonumber(ev.took_ms)
		f.cwd = clean_line(ev.cwd, 1024)
	elseif ev.kind == "agent_state" then
		f.state = ev.state
		f.title = clean_line(ev.title, TITLE_MAX)
		f.cwd = clean_line(ev.cwd, 1024)
	else
		f.job_id = ev.job_id
		f.job_name = job_name(ev.job_id, ev.job_name)
		f.run_id = ev.run_id
		f.outcome = ev.outcome
		f.summary = clean_line(ev.summary, SUMMARY_MAX)
	end
	return f
end

-- ---------- matching ----------

local function matches(job: { [string]: any }, on: { [string]: any }, ev: { [string]: any }): boolean
	local event = on.event
	if event == "job" then
		if ev.kind ~= "job" or ev.job_id ~= on.job or ev.job_id == job.id then
			return false
		end
		local o = on.outcome or "failed"
		return o == "any" or o == ev.outcome or (o == "finished" and ev.outcome == "reported")
	elseif event == "command" then
		if ev.kind ~= "command" or type(ev.line) ~= "string" or type(on.pattern) ~= "string" then
			return false
		end
		local o = on.outcome or "failed"
		local ok = tonumber(ev.status) == 0
		if (o == "failed" and ok) or (o == "finished" and not ok) then
			return false
		end
		if type(on.min_ms) == "number" and (tonumber(ev.took_ms) or 0) < on.min_ms then
			return false
		end
		if not triggers.glob(on.pattern, ev.line) then
			return false
		end
	elseif event == "agent_done" then
		if ev.kind ~= "agent_state" or (ev.state ~= "done" and ev.state ~= "error") then
			return false
		end
		local o = on.outcome or "finished"
		if (o == "finished" and ev.state ~= "done") or (o == "failed" and ev.state ~= "error") then
			return false
		end
	elseif event == "agent_needs_you" then
		if ev.kind ~= "agent_state" or ev.state ~= "needs_you" then
			return false
		end
	else
		return false
	end
	if on.scope == "anywhere" then
		return true
	end
	if type(ev.cwd) ~= "string" or ev.cwd == "" then
		return false
	end
	local home = jobs.home()
	return under(norm_dir(ev.cwd, home), norm_dir(tostring(job.cwd), home))
end

local function note_skip(st: { [string]: any }, kind: any, text: string, pane: any, why: string, now: number)
	st.last_skipped = { at = now, kind = kind, text = text, why = why, pane = tonumber(pane) }
end

local function paused(job: { [string]: any }): boolean
	return job.enabled == false or jobs.settings().paused_all == true
end

-- A matched event for `job`: skipped (loop, paused, cooldown), folded into the job's pending run, or pending.
local function consider(job: { [string]: any }, ev: { [string]: any }, now: number)
	local q = jobs.trigger_queue()
	local st = jobs.state(job.id)
	local text = phrase(ev)
	local depth = if ev.kind == "job" then (tonumber(ev.depth) or 0) + 1 else 0
	if depth > triggers.MAX_DEPTH then
		return note_skip(st, ev.kind, text, ev.pane, "loop", now)
	end
	if paused(job) then
		return note_skip(st, ev.kind, text, ev.pane, "paused", now)
	end
	local p = q.pending[job.id]
	if p ~= nil then
		p.count = (tonumber(p.count) or 1) + 1
		return
	end
	local last = st.last_event
	local cool = tonumber(job.on.cooldown_s) or validate.COOLDOWN_DEFAULT_S
	if type(last) == "table" and type(last.at) == "number" and now < last.at + cool then
		return note_skip(st, ev.kind, text, ev.pane, "cooldown", now)
	end
	q.pending[job.id] = { event = facts(ev, text, now), first = now, count = 1, depth = depth }
end

local function own(pane: any): boolean
	local p = tonumber(pane)
	return p ~= nil and hooks ~= nil and (hooks :: Hooks).own_pane(p)
end

local function dispatch(ev: { [string]: any }, now: number): boolean
	if own(ev.pane) then
		return false
	end
	local changed = false
	for _, job in ipairs(jobs.list()) do
		local on = job.on
		if type(on) == "table" and matches(job, on, ev) then
			consider(job, ev, now)
			changed = true
		end
	end
	return changed
end

-- Starts the pending run of job `id` once its debounce has passed. True when the queue or the job's state changed.
local function fire(id: string, p: { [string]: any }, now: number): boolean
	local q = jobs.trigger_queue()
	local job = jobs.get(id)
	local ev = p.event
	if job == nil or type(job.on) ~= "table" or type(ev) ~= "table" then
		q.pending[id] = nil
		return true
	end
	local st = jobs.state(id)
	if paused(job) then
		q.pending[id] = nil
		note_skip(st, ev.kind, tostring(ev.text), ev.pane, "paused", now)
		return true
	end
	if store.health() ~= "ok" or hooks == nil then
		return false -- stays pending, like a due slot the data can't take
	end
	local te = table.clone(ev)
	local count = tonumber(p.count) or 1
	te.count = if count > 1 then count else nil
	local prev = st.last_event
	local kept = if type(prev) == "table" then { at = prev.at, kind = prev.kind, text = prev.text, pane = prev.pane } else nil
	local last: { [string]: any } = { at = now, kind = ev.kind, text = ev.text, pane = ev.pane, prev = kept }
	st.last_event = last -- before the claim, which saves the state
	local run_id = (hooks :: Hooks).start(job, te, tonumber(p.depth) or 0)
	if run_id == nil then
		st.last_event = prev
		return false
	end
	last.run_id = run_id
	q.pending[id] = nil
	return true
end

local function pane_key(p: any): string?
	local n = tonumber(p)
	return if n ~= nil then string.format("%.0f", n) else nil
end

-- Matches the queued events and starts the runs that are due. Cheap when nothing is queued. True when a job's
-- trigger state (last_event, last_skipped) or the saved queue changed.
function triggers.pump(now: number): boolean
	local q = jobs.trigger_queue()
	if #incoming == 0 and next(q.pending) == nil and next(q.waits) == nil then
		return false
	end
	local list = incoming
	incoming = {}
	local changed = false
	for _, ev in ipairs(list) do
		if ev.kind == "agent_state" then
			local key = pane_key(ev.pane)
			if ev.state == "waiting" then
				if key ~= nil and q.waits[key] == nil and not own(ev.pane) then
					q.waits[key] = {
						since = now,
						event = { kind = "agent_state", pane = tonumber(ev.pane), cwd = ev.cwd, title = clean_line(ev.title, TITLE_MAX), at = ev.at },
					}
					changed = true
				end
			else
				if key ~= nil and q.waits[key] ~= nil then
					q.waits[key] = nil -- it stopped waiting within the minute: nothing needed you
					changed = true
				end
				if ev.state == "done" or ev.state == "error" then
					changed = dispatch(ev, now) or changed
				end
			end
		elseif ev.kind == "command" or ev.kind == "job" then
			changed = dispatch(ev, now) or changed
		end
	end
	for key, w in pairs(q.waits) do
		if type(w) ~= "table" or type(w.event) ~= "table" then
			q.waits[key] = nil
			changed = true
		elseif now - (tonumber(w.since) or now) >= triggers.NEEDS_YOU_S then
			q.waits[key] = nil
			changed = true
			local ev = table.clone(w.event)
			ev.state = "needs_you"
			dispatch(ev, now)
		end
	end
	for id, p in pairs(q.pending) do
		if type(p) ~= "table" then
			q.pending[id] = nil
			changed = true
		elseif now - (tonumber(p.first) or now) >= triggers.DEBOUNCE_S then
			changed = fire(id, p, now) or changed
		end
	end
	if changed then
		jobs.save_state()
	end
	return changed
end

-- The loop giving job `job_id` the trigger `on` would close ("weekly-report → nightly-tests → weekly-report"), or nil.
function triggers.would_loop(job_id: string, on: any): string?
	local j = jobs.get(job_id)
	return validate.trigger_loop(jobs.list(), job_id, if j ~= nil then tostring(j.name) else job_id, on)
end

-- Why an event run that ended before it started was skipped (last_skipped.why), from its end state and reason code;
-- nil for an end that isn't a skip.
function triggers.why(state: string, code: string?): string?
	local c = code or ""
	if state == "cancelled" then
		return if c == "user_stop" then "paused" else nil
	elseif state ~= "skipped" then
		return nil
	elseif c == "paused_all" then
		return "paused"
	elseif c == "cap" or c == "overlap" or c == "overlap_replaced" or c == "cond_budget" then
		return "limit"
	elseif c:sub(1, 5) == "cond_" then
		return "only_when"
	end
	return nil
end

-- An event run ended without starting (skipped by Only when or a limit, cancelled when its job was paused): noted as
-- the job's last skipped event, and the event no longer counts as the one that started a run, so the cooldown
-- doesn't hold back the next event.
function triggers.run_skipped(run: { [string]: any }, why: string, now: number)
	local st = jobs.state(tostring(run.job_id))
	local te = run.trigger_event
	local text = if type(te) == "table" and type(te.text) == "string" then te.text else "an event"
	note_skip(st, if type(te) == "table" then te.kind else nil, text, if type(te) == "table" then te.pane else nil, why, now)
	local last = st.last_event
	if type(last) == "table" and last.run_id == run.run_id then
		st.last_event = last.prev
	end
end

return triggers
