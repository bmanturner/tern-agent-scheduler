--!strict
-- Manager actions on jobs and runs shared by the list and detail views (keys and badge clicks both call these).

local C = require("./mgr_common")
local F = require("./mgr_form")
local S = require("./mgr_sheets")
local R = require("./mgr_run")
local const = require("./const")
local jobs = require("./jobs")
local runner = require("./runner")
local store = require("./store")
local conditions = require("./conditions")
local K = require("./mgr_keys")

local A = {}

type State = C.State

local function job_of(job_id: string): any
	return jobs.get(job_id)
end

-- The in-flight runs of a job, oldest first.
function A.runs_of(job_id: string): { any }
	local out: { any } = {}
	for _, r in runner.inflight() do
		local run: any = r
		if run.job_id == job_id then
			table.insert(out, run)
		end
	end
	return out
end

function A.new_job(state: State)
	F.open_new(state, { cwd = state.cwd_hint })
end

function A.edit(state: State, job_id: string)
	if job_of(job_id) ~= nil then
		F.open_edit(state, job_id)
	end
end

function A.duplicate(state: State, job_id: string)
	local job = job_of(job_id)
	if job == nil then
		return
	end
	local sched: any = job.schedule
	-- Cut the base by characters (never mid-codepoint) so " copy NN" always fits, then make the name unique.
	local base: string = job.name
	if (utf8.len(base) or #base) > const.NAME_MAX - 8 then
		base = string.sub(base, 1, (utf8.offset(base, const.NAME_MAX - 7) or (#base + 1)) - 1)
	end
	local taken: { [string]: boolean } = {}
	for _, j in jobs.list() do
		taken[string.lower((j :: any).name)] = true
	end
	local name = base .. " copy"
	local n = 2
	while taken[string.lower(name)] do
		name = string.format("%s copy %d", base, n)
		n += 1
	end
	F.open_new(state, {
		name = name,
		prompt = jobs.prompt(job_id) or "",
		when = if type(sched) == "table" and type(sched.input) == "string" then sched.input else "manual",
		cwd = job.cwd,
		role = job.role,
		profile = if type(job.profile) == "string" then job.profile else nil,
		overlap = job.overlap,
		extensions = if type(job.extensions) == "table" then table.clone(job.extensions) else nil,
		session = if type(job.session) == "string" then job.session else nil,
		notify = if type(job.notify) == "string" then job.notify else nil,
		enabled = false,
		catch_up = job.catch_up,
		approval = job.approval,
		stop_s = job.max_runtime_s,
		window_s = job.catch_up_window_s,
		only_when = conditions.to_input(job.conditions),
		quiet_ok = job.quiet_ok == true,
		notify_results = job.notify_results == true,
	})
end

-- In-manager actions report on the manager's notice line (C.notice), not a Tern toast: toasts cover the dock and are
-- kept for background events. A start that fails or waits on its conditions replaces this notice with its own.
function A.run_now(state: State, job_id: string)
	local job = job_of(job_id)
	if job == nil then
		return
	end
	C.notice(state, job.name .. " started in the background.", "muted")
	R.run_now(state, job_id, { override = nil, toast = false })
end

function A.toggle_pause(state: State, job_id: string)
	local job = job_of(job_id)
	if job == nil then
		return
	end
	if job.enabled ~= false then
		jobs.pause(job_id, "user")
		runner.changed()
		C.notice(state, "Paused " .. job.name .. ".", "muted")
		return
	end
	local now = C.now()
	jobs.resume(job_id, now)
	runner.changed()
	local js: any = jobs.state(job_id)
	local nxt = if type(js) == "table" then js.next_run else nil
	C.notice(state, "Resumed " .. job.name .. (if type(nxt) == "number" then ". Next run " .. C.when_text(nxt, now) .. "." else ". It runs only when you start it."), "muted")
end

-- First call arms, second deletes (stopping its running runs first). True when it deleted. A job that can't be read
-- (Needs fixing) is removed from jobs.json the same way.
function A.delete(state: State, job_id: string): boolean
	local job = job_of(job_id)
	if job == nil then
		for _, bad in jobs.invalid() do
			if bad.id == job_id then
				if state.armed ~= job_id then
					state.armed = job_id
					return false
				end
				state.armed = nil
				if jobs.delete_invalid(job_id) then
					runner.changed()
					C.notice(state, "Removed " .. bad.name .. ".", "muted")
					return true
				end
				C.notice(state, "Couldn't remove it. Check that the data folder is writable.")
				return false
			end
		end
		return false
	end
	if state.armed ~= job_id then
		state.armed = job_id
		return false
	end
	state.armed = nil
	for _, run in A.runs_of(job_id) do
		runner.stop(run.run_id)
	end
	if not jobs.delete(job_id, C.now()) then
		return false
	end
	runner.changed()
	state.undo_until = tern.now() + const.UNDO_DELETE_S * 1000
	local undo = K.word("manager-undo", "")
	C.notice(state, "Deleted " .. job.name .. (if undo ~= "" then ". Press " .. undo .. " to restore it." else ". Undo restores it."), "muted")
	if state.mode == "detail" then
		state.mode = "list"
		state.detail = nil
	end
	return true
end

function A.undo(state: State): boolean
	local job: any = jobs.undo_delete(C.now())
	if job == nil then
		state.undo_until = nil
		return false
	end
	state.undo_until = nil
	runner.changed()
	state.sel = { sec = "upcoming", key = job.id }
	C.notice(state, "Restored " .. job.name .. ".", "muted")
	return true
end

-- Pausing shows in the manager itself (the header, the pinned Resume all line and the paused next runs), so only
-- resuming needs a word.
function A.pause_all(state: State)
	local s = jobs.settings()
	local on = s.paused_all ~= true
	jobs.set_paused_all(on)
	runner.changed()
	C.notice(state, if on then nil else "All jobs resumed.", "muted")
end

-- "Start fresh" after damaged data: moves the damaged files to the backups folder and reloads (EN §2.2.4).
function A.start_fresh(state: State)
	jobs.start_fresh(C.now(), function(moved)
		if moved then
			runner.changed()
			C.notice(state, "Started fresh. The damaged files were moved to the backups folder.", "muted")
		else
			C.notice(state, "Couldn't start fresh. Open the data folder to check it.")
		end
		C.render(state)
	end)
end

-- Opens a run's terminal: focus when its pane lives, else resume its session in a new tab of this window.
function A.open_run(state: State, run_id: string)
	runner.open_run(run_id, function(ok, err, elsewhere)
		if not ok then
			C.notice(state, err or "Couldn't open the run.")
			C.render(state)
		elseif elsewhere then
			C.notice(state, "That run's tab is in your other Tern window, so it's shown there.")
			C.render(state)
		end
	end, C.origin(state))
end

-- The live run of a job, else its last run.
function A.open_job_run(state: State, job_id: string)
	local runs = A.runs_of(job_id)
	local first = runs[1]
	if first ~= nil then
		A.open_run(state, first.run_id)
		return
	end
	local js: any = jobs.state(job_id)
	local last: any = if type(js) == "table" then js.last_run else nil
	if type(last) == "table" and type(last.run_id) == "string" then
		A.open_run(state, last.run_id)
	else
		C.notice(state, "This job hasn't run yet.")
	end
end

-- Confirm overlay for stopping a run.
function A.stop_run(state: State, run_id: string)
	S.confirm_stop(state, run_id)
end

function A.stop_job(state: State, job_id: string)
	local first = A.runs_of(job_id)[1]
	if first == nil then
		C.notice(state, "Nothing is running for this job.")
		return
	end
	S.confirm_stop(state, first.run_id)
end

function A.edit_prompt(state: State, job_id: string)
	if job_of(job_id) == nil then
		return
	end
	local rel = "prompts/" .. job_id .. ".md"
	-- A save just now may still be writing it. Opened later, it names the window that asked: otherwise it would open
	-- in every window showing the pane.
	local later = false
	store.settled(rel, function()
		local ok = pcall(function()
			state.cx:open(store.path(rel), if later and state.window ~= nil then { window = state.window } else nil)
		end)
		if not ok then
			C.notice(state, "Couldn't open the prompt file.")
			if later then
				C.render(state)
			end
		end
	end)
	later = true
end

function A.open_detail(state: State, job_id: string)
	if job_of(job_id) == nil then
		return
	end
	state.mode = "detail"
	state.detail = { job_id = job_id, sel = nil, expanded = nil }
	state.armed = nil
end

function A.back(state: State)
	state.mode = "list"
	state.detail = nil
	state.armed = nil
end

-- Row menus ---------------------------------------------------------------------------------------------------
-- A row's right-click (`actions.menu`) and long-press (`actions.hold`) menu offers the actions its keys and dock
-- buttons already have, with the same labels and keycaps. Each entry's id is `act=value`, which Tern sends as an
-- `action` event; the views route the act to A.row_act (or their own row acts). Tern adds Copy after the entries.

local function entry(act: string, value: string, label: string, keys: { string }?, danger: boolean?): { [string]: any }
	return { id = act .. "=" .. value, label = label, keys = if keys ~= nil and #keys > 0 then keys else nil, danger = if danger then true else nil }
end

local function in_flight(run: any): boolean
	local s = run.state
	return s == "running" or s == "needs_input" or s == "launching" or s == "scheduled"
end

-- A job's less frequent actions, as the dock's More menu and the end of a row's menu: Duplicate, Check conditions
-- (when it has any), Open prompt file, then Delete. Empty for a job that no longer exists.
function A.more_entries(state: State, job_id: string): { any }
	local out: { any } = {}
	local job = job_of(job_id)
	if job == nil then
		return out
	end
	table.insert(out, entry("duplicate", job_id, "Duplicate", K.caps("manager-duplicate")))
	if type(job.conditions) == "table" and #job.conditions > 0 then
		table.insert(out, entry("check_conditions", job_id, "Check conditions", K.caps("manager-check")))
	end
	table.insert(out, entry("prompt", job_id, "Open prompt file", K.caps("manager-prompt")))
	table.insert(out, "-")
	table.insert(out, entry("delete", job_id, C.delete_label(state, job_id, job.name), K.caps("manager-delete"), true))
	return out
end

-- The job's own actions, after a separator: Run now, Edit, Pause/Resume, then A.more_entries. Nothing for a job
-- that no longer exists.
local function job_entries(state: State, out: { any }, job_id: string)
	local job = job_of(job_id)
	if job == nil then
		return
	end
	if #out > 0 then
		table.insert(out, "-")
	end
	table.insert(out, entry("run", job_id, "Run now", K.caps("manager-run-now")))
	table.insert(out, entry("edit", job_id, "Edit", K.caps("manager-edit")))
	table.insert(out, entry("pause", job_id, if job.enabled == false then "Resume" else "Pause", K.caps("manager-pause")))
	for _, e in A.more_entries(state, job_id) do
		table.insert(out, e)
	end
end

-- The menu of a list or timeline row: a job, a result, a run in flight (needs you, running) or a job that can't be
-- read. `row_open` is Enter on that row; a run's Open run and Stop run act on that run, the rest on its job.
function A.row_menu(state: State, row: C.Row): { any }
	local out: { any } = {}
	if row.kind == "invalid" then
		table.insert(out, entry("delete", row.key, C.delete_label(state, row.key, (row.job :: any).name), K.caps("manager-delete"), true))
		return out
	end
	local run: any = row.run
	local run_id: string? = if type(run) == "table" and type(run.run_id) == "string" then run.run_id else nil
	local job_id: string = if row.kind == "run" and run_id ~= nil then run.job_id else (row.job :: any).id
	if row.kind == "run" and run_id ~= nil then
		if row.sec == "needs" then
			table.insert(out, entry("open_run", run_id, "Open run", K.caps("manager-open")))
		else
			table.insert(out, entry("row_open", row.id, "Open", K.caps("manager-open")))
			table.insert(out, entry("open_run", run_id, "Open run", K.caps("manager-open-run")))
		end
		table.insert(out, entry("stop_run", run_id, "Stop run", K.caps("manager-stop"), true))
	else
		table.insert(out, entry("row_open", row.id, "Open", K.caps("manager-open")))
		if row.kind == "result" and run_id ~= nil then
			table.insert(out, entry("open_run", run_id, "Open run", K.caps("manager-open-run")))
		else
			local js: any = row.js
			local last: any = if type(js) == "table" then js.last_run else nil
			if type(last) == "table" and type(last.run_id) == "string" then
				table.insert(out, entry("open_job", job_id, "Open run", K.caps("manager-open-run")))
			end
		end
	end
	job_entries(state, out, job_id)
	return out
end

-- The menu of a run in a job's details: open it (or resume its session), show or hide its last message, and stop it
-- while it is in flight. `run_open` and `run_message` are Enter and m on that run (mgr_detail routes them).
function A.run_menu(state: State, run: any): { any }
	local out: { any } = {}
	local id: string = run.run_id
	local d = state.detail
	if run.block ~= nil or run.session_file ~= nil then
		local closed = run.session_file ~= nil and not (run.block ~= nil and run.pane_closed_at == nil)
		table.insert(out, entry("run_open", id, if closed then "Resume run" else "Open run", K.caps("manager-open")))
	end
	local shown = d ~= nil and d.expanded == id
	table.insert(out, entry("run_message", id, if shown then "Hide last message" else "Show last message", K.caps("manager-message")))
	if in_flight(run) then
		table.insert(out, entry("stop_run", id, "Stop run", K.caps("manager-stop"), true))
	end
	return out
end

-- `node` with `entries` as its right-click and long-press menu, keeping its click actions.
function A.with_menu(node: Node, entries: { any }): Node
	local p: { [string]: any } = node.p or {}
	local acts: { [string]: any } = p.actions or {}
	acts.menu = entries
	acts.hold = entries
	p.actions = acts
	node.p = p
	return node
end

-- Runs a job or run action sent by a dock button or a row menu (`act=value`); false when `act` isn't one.
function A.row_act(state: State, act: string, value: string): boolean
	if act == "run" then
		A.run_now(state, value)
	elseif act == "edit" then
		A.edit(state, value)
	elseif act == "duplicate" then
		A.duplicate(state, value)
	elseif act == "pause" then
		A.toggle_pause(state, value)
	elseif act == "history" then
		A.open_detail(state, value)
	elseif act == "delete" then
		A.delete(state, value)
	elseif act == "open_run" then
		A.open_run(state, value)
	elseif act == "open_job" then
		A.open_job_run(state, value)
	elseif act == "stop_run" then
		A.stop_run(state, value)
	elseif act == "prompt" then
		A.edit_prompt(state, value)
	elseif act == "check_conditions" then
		S.check_conditions(state, value)
	else
		return false
	end
	return true
end

return A
