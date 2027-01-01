--!strict
-- lib/run_live.luau : the live view of a run in progress (manager rows and details): its pane's state from the
-- stream, model, last message, cost, tool and request counts, and the tool running now. The session tail is re-read
-- every LIVE_TAIL_S per run while a manager is open, and at once on a state change or a first report that the run
-- waits for you; subscribers are marked dirty only when what a manager draws changed.
local const = require("./const")
local session_tail = require("./session_tail")
local run_state = require("./run_state")
local run_finish = require("./run_finish")

type Run = run_state.Run

local S = run_state.S
local wall = run_state.wall
local clip = run_state.clip
local sorted_runs = run_state.sorted_runs
local mark = run_state.mark
local rt_of = run_state.rt_of
local readers = run_finish.readers
local read_facts = run_finish.read_facts
local apply_run_facts = run_finish.apply_run_facts

local LIVE_MESSAGE_MAX = 500

local function live_sig(live: { [string]: any }): string
	local tool = live.tool
	return table.concat({
		tostring(live.obs),
		tostring(live.model),
		tostring(live.last_message),
		tostring(live.cost),
		tostring(live.tools),
		tostring(live.requests),
		if tool ~= nil then tostring(tool.name) .. "|" .. tostring(tool.detail) .. "|" .. tostring(tool.since) else "-",
	}, "\31")
end

local function build_live(run_id: string): { [string]: any }?
	local run = S.runs[run_id]
	local rt = S.rt[run_id]
	if run == nil or rt == nil or (run.state ~= "running" and run.state ~= "needs_input") then
		return nil
	end
	local lt = rt.live_tail
	local lm: string? = nil
	if lt ~= nil and lt.last_message ~= nil then
		lm = lt.last_message
	elseif type(run.last_message) == "string" then
		lm = run.last_message :: string
	end
	if lm ~= nil then
		lm = clip(session_tail.body(lm), LIVE_MESSAGE_MAX)
		if lm == "" then
			lm = nil
		end
	end
	local tool = rt.live_tool
	return {
		obs = if rt.obs ~= nil then rt.obs.state else nil,
		model = run.model,
		last_message = lm,
		cost = if lt ~= nil then lt.cost else nil,
		tools = if lt ~= nil then lt.tools else nil,
		requests = if lt ~= nil then lt.requests else nil,
		tool = if tool ~= nil then { name = tool.name, detail = tool.detail, since = tool.since } else nil,
		updated = rt.live_updated or wall(),
	}
end

-- Marks subscribers dirty only when what the manager would draw changed.
local function check_live(run: Run)
	local id = tostring(run.run_id)
	local rt = S.rt[id]
	local live = build_live(id)
	if rt == nil or live == nil then
		return
	end
	local sig = live_sig(live)
	if rt.live_sig ~= sig then
		rt.live_sig = sig
		S.sub_dirty = true
	end
end

local function apply_live_facts(run: Run, facts: session_tail.Facts)
	local rt = rt_of(run)
	if apply_run_facts(run, facts) then
		mark(run) -- the wait drives the needs-you state and its notice
	end
	rt.live_tail = { cost = facts.cost, tools = facts.tools, requests = facts.requests, last_message = facts.last_message }
	local t = facts.tool
	if t == nil then
		rt.live_tool = nil
	else
		local cur = rt.live_tool
		local same = cur ~= nil and cur.name == t.name and cur.detail == t.detail and cur.id == t.id
		if not same then
			rt.live_tool = { id = t.id, name = t.name, detail = t.detail, since = wall() }
		end
	end
	rt.live_updated = wall()
end

-- One tail per run at a time; no session file yet => read_facts reports nil and nothing is spawned.
local function refresh_live_one(run: Run, now: number)
	local rt = rt_of(run)
	if rt.tail_busy or rt.finishing then
		return
	end
	rt.live_at = now
	rt.tail_busy = true
	read_facts(run, function(facts)
		rt.tail_busy = false
		if S.runs[tostring(run.run_id)] == nil or (run.state ~= "running" and run.state ~= "needs_input") then
			return
		end
		if facts ~= nil then
			apply_live_facts(run, facts)
		end
		check_live(run)
	end)
end

local function refresh_live(now: number)
	for id in pairs(readers) do
		if S.runs[id] == nil then
			readers[id] = nil -- the run ended: its facts are frozen in the ledger
		end
	end
	if next(S.subs) == nil then
		return -- no manager open: nothing draws live rows (a status change still reads the tail, run_track on_obs)
	end
	for _, run in ipairs(sorted_runs()) do
		if run.state == "running" or run.state == "needs_input" then
			local rt = rt_of(run)
			if now - (rt.live_at or 0) >= const.LIVE_TAIL_S then
				refresh_live_one(run, now)
			end
		end
	end
end

return {
	build_live = build_live,
	check_live = check_live,
	apply_live_facts = apply_live_facts,
	refresh_live_one = refresh_live_one,
	refresh_live = refresh_live,
}
