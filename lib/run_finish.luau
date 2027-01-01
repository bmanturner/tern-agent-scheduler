--!strict
-- lib/run_finish.luau : what a run's omp session says, and how a run in flight ends. One session reader per run
-- (lib/session_tail.luau) feeds the run record its facts (summary, cost, session file, what omp waits for); the
-- finishing paths decide the terminal state from them: a turn omp reported ended, the time limit, the spend cap
-- and a pane whose program exited. Facts are read BEFORE a run turns terminal.
local const = require("./const")
local jobs = require("./jobs")
local store = require("./store")
local tern_state = require("./tern_state")
local session_tail = require("./session_tail")
local run_state = require("./run_state")
local run_outcome = require("./run_outcome")

type Run = run_state.Run

local S = run_state.S
local wall = run_state.wall
local clip = run_state.clip
local mark = run_state.mark
local rt_of = run_state.rt_of
local awake_s = run_state.awake_s
local proc = run_state.proc
local tern_bin = run_state.tern_bin
local run_window = run_state.run_window
local close_block = run_state.close_block
local transition = run_outcome.transition

-- One session reader per run in flight. It keeps each session file's read offset, so a read takes only what omp
-- wrote since the last one; after a reload each file is read once from the start. A run that has ended reads
-- afresh and keeps nothing (refresh_live drops the readers of runs that ended).
local readers: { [string]: session_tail.Reader } = {}

local function read_facts(run: Run, cb: (session_tail.Facts?) -> ())
	local id = tostring(run.run_id)
	local r = readers[id]
	if r == nil then
		-- a run launched with `--session-id` reads exactly that session's file
		local pinned = if run.session_pinned == true and type(run.session_id) == "string" then run.session_id else nil
		r = session_tail.reader(store.path(tostring(run.run_dir)), pinned)
		if S.runs[id] ~= nil then
			readers[id] = r
		end
	end
	session_tail.read(r, if type(run.session_file) == "string" then run.session_file else nil, function(facts)
		cb(facts)
	end)
end

local function same_wait(a: any, b: session_tail.Wait): boolean
	return type(a) == "table" and a.kind == b.kind and a.tool == b.tool and a.detail == b.detail
end

-- What omp waits for (run.wait: kind "approval" | "question", tool, detail, since; nil once answered), the model of
-- its last reply (run.model) and how it last exited (run.exit_reason, run.exit_kind; nil while the session goes on
-- after it). True when any of them changed.
local function apply_run_facts(run: Run, facts: session_tail.Facts): boolean
	local changed = false
	local w = facts.wait
	if w == nil then
		if run.wait ~= nil then
			run.wait, changed = nil, true
		end
	elseif not same_wait(run.wait, w) then
		run.wait = { kind = w.kind, tool = w.tool, detail = w.detail, since = w.since or wall() }
		changed = true
	elseif w.since ~= nil and run.wait.since ~= w.since then
		run.wait.since, changed = w.since, true
	end
	if facts.model ~= nil and run.model ~= facts.model then
		run.model, changed = facts.model, true
	end
	local reason = if facts.exit ~= nil then facts.exit.reason else nil
	local kind = if facts.exit ~= nil then facts.exit.kind else nil
	if run.exit_reason ~= reason or run.exit_kind ~= kind then
		run.exit_reason, run.exit_kind, changed = reason, kind, true
	end
	return changed
end

local function apply_facts(run: Run, facts: session_tail.Facts?)
	if facts == nil then
		return
	end
	if apply_run_facts(run, facts) then
		mark(run)
	end
	run.session_file = facts.session_file
	if run.session_pinned ~= true then
		run.session_id = facts.session_id -- a pinned id is the file's by construction
	end
	if facts.cost ~= nil then
		run.cost = facts.cost
		run.cost_approx = facts.cost_approx
		run.cost_scope = facts.cost_scope -- "all": side requests and subagents counted; older rows have none
	end
	if facts.last_message ~= nil then
		run.last_message = facts.last_message
	end
	if facts.summary ~= nil and facts.summary ~= "" then
		run.summary = facts.summary
	end
	if facts.failed_reason ~= nil then
		run.detail = facts.failed_reason
	end
	if facts.quiet == true then
		run.quiet = true
	end
	if facts.replied == true and facts.answered_at ~= nil and run.ended == nil then
		run.ended = facts.answered_at -- it ended with its answer: what followed was the user's own chat
	end
end

-- Lines omp prints around its own exit that say nothing about why it failed.
local TAIL_CHROME = { "^Closing session", "^Update Available", "^New version .+ is available", "Run: omp update" }

-- `--surfaces` because plain capture is empty for omp panes even after omp exits; with it omp's text comes
-- through and ordinary grid text is still included.
local function capture_tail(run: Run, cb: (string?) -> ())
	local b, block = tern_bin(), run.block
	if b == nil or block == nil then
		return cb(nil)
	end
	proc(tern_state.with_window({ b, "capture", tostring(block), "--surfaces" }, run_window(run)), { timeout_ms = 5000 }, function(r)
		if r.status ~= 0 then
			return cb(nil)
		end
		local text = tostring(r.stdout):gsub("\27%[[%d;?]*[%a]", ""):gsub("%c", "\n")
		local last: string? = nil
		local last_error: string? = nil
		for line in text:gmatch("[^\n]+") do
			local t = line:gsub("^%s+", ""):gsub("%s+$", "")
			local chrome = t == ""
			for _, pat in TAIL_CHROME do
				chrome = chrome or t:find(pat) ~= nil
			end
			if not chrome then
				last = t
				if t:find("^Error") or t:find("error:", 1, true) or t:find("Error:", 1, true) then
					last_error = t
				end
			end
		end
		local pick = last_error or last
		cb(pick ~= nil and clip(pick, 120) or nil)
	end)
end

-- ---------- finishing a run ----------

-- The run's spend cap (its own copy, else the job's), nil when it has none.
local function cap_of(run: Run): number?
	local cap = tonumber(run.max_cost)
	if cap == nil then
		local job = jobs.get(tostring(run.job_id))
		cap = if job ~= nil then tonumber(job.max_cost) else nil
	end
	return cap
end

-- True when the run's spend cap stopped it: it spent the cap and its turn never ended. An interactive omp at its
-- cap (`--max-cost`) shows "Cost cap reached" and sits idle without sending the next request, and writes nothing
-- of it to the session; a reply that ends the turn past the cap (the request in flight) is a normal finish.
local function capped(run: Run, facts: session_tail.Facts?): boolean
	local cap = cap_of(run)
	if cap == nil then
		return false
	end
	local cost = tonumber(if facts ~= nil and facts.cost ~= nil then facts.cost else run.cost)
	if cost == nil or cost < cap then
		return false
	end
	return not (facts ~= nil and facts.completed_turn and facts.failed_reason == nil)
end

local function finish_with(run: Run, facts: session_tail.Facts?, unobserved: boolean)
	if const.TERMINAL[tostring(run.state)] == true then
		return
	end
	local rt = rt_of(run)
	apply_facts(run, facts)
	if capped(run, facts) then
		transition(run, "failed", "cost_cap", {})
		return
	end
	if run.detail ~= nil or rt.reported_failed == true then
		transition(run, "failed", "agent_failed", {})
		return
	end
	if unobserved then
		run.observed = false
	end
	transition(run, "finished", (run.observed == true and not unobserved) and "ok" or "ok_unobserved", {})
end

local function begin_finish(run: Run, unobserved: boolean)
	local rt = rt_of(run)
	if rt.finishing then
		return
	end
	rt.finishing = true
	read_facts(run, function(facts)
		local cur = S.runs[tostring(run.run_id)]
		if cur == nil then
			return
		end
		rt.finishing = false
		finish_with(run, facts, unobserved)
	end)
end

local function timed_out_code(run: Run): string
	return run.state == "needs_input" and "waiting_for_input" or "max_runtime"
end

local function force_deadline(run: Run)
	local rt = rt_of(run)
	if rt.deadline then
		return
	end
	rt.deadline = true
	read_facts(run, function(facts)
		if S.runs[tostring(run.run_id)] == nil then
			return
		end
		run.close_requested = true
		apply_facts(run, facts)
		if facts ~= nil and facts.completed_turn and facts.failed_reason == nil then
			run.observed = false
			transition(run, "finished", "ok_unobserved", {})
		elseif capped(run, facts) then
			transition(run, "failed", "cost_cap", {})
		else
			transition(run, "timed_out", timed_out_code(run), {})
		end
		close_block(run)
	end)
end

local function handle_exit(run: Run, status: number)
	local rt = rt_of(run)
	if rt.exiting or const.TERMINAL[tostring(run.state)] == true then
		return
	end
	rt.exiting = true
	local now = wall()
	local elapsed = if run.started ~= nil then awake_s(run, now) else now - (tonumber(run.created) or now)
	local limit = tonumber(run.max_runtime_s) or const.MAXRUN_DEFAULT_S
	read_facts(run, function(facts)
		if S.runs[tostring(run.run_id)] == nil then
			return
		end
		apply_facts(run, facts)
		if capped(run, facts) then
			transition(run, "failed", "cost_cap", {})
		elseif elapsed >= limit - const.EXIT_NEAR_LIMIT_S then
			if facts ~= nil and facts.completed_turn and facts.failed_reason == nil then
				run.observed = run.observed == true
				transition(run, "finished", run.observed == true and "ok" or "ok_unobserved", {})
			else
				transition(run, "timed_out", timed_out_code(run), {})
			end
		elseif status ~= 0 then
			capture_tail(run, function(line)
				transition(run, "failed", "agent_error", { detail = line or string.format("omp exited with status %d", status) })
			end)
		elseif facts ~= nil and facts.failed_reason ~= nil then
			transition(run, "failed", "agent_failed", {})
		elseif run.busy_seen == true or (facts ~= nil and facts.completed_turn) then
			transition(run, "finished", run.observed == true and "ok" or "ok_unobserved", {})
		else
			capture_tail(run, function(line)
				transition(run, "failed", "exited_early", { detail = line })
			end)
		end
	end)
end

return {
	readers = readers,
	read_facts = read_facts,
	apply_run_facts = apply_run_facts,
	apply_facts = apply_facts,
	capped = capped,
	finish_with = finish_with,
	begin_finish = begin_finish,
	force_deadline = force_deadline,
	handle_exit = handle_exit,
}
