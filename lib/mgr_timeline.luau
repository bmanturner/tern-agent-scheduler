--!strict
local timefmt = require("./timefmt")
-- Timeline projection shares the classic list's selection and action routing.
local C = require("./mgr_common")
local jobs = require("./jobs")
local ledger = require("./ledger")
local H = require("./mgr_history")
local ui = tern.ui
local T = {}
type Obj = C.Obj
type Row = C.Row
local TERMINAL = { finished = true, failed = true, timed_out = true, blocked = true, skipped = true, missed = true, cancelled = true }
-- The one time a result is placed, shown and counted by: when it ended (a run that never started has only its slot).
function T.result_at(r: any): number
	return r.ended or r.slot or r.started or r.created or 0
end
function T.clear(state: any)
	H.clear(C.now())
	state.looked_at = C.now()
	state.history_baseline = nil
	state.seen_results = {}
	state.visited = {}
	C.notice(state, "All results marked seen.", "muted")
end
-- The user acted in the manager, so the results it has shown count as seen: the next visit starts after them (and
-- the status line stops counting them). This visit's rows keep their places and edges; under "Stay until marked
-- seen" only Mark all seen does this.
function T.looked(state: any)
	state.touched = true
	local at = state.shown_at
	if at ~= nil and at ~= state.cleared_at and jobs.settings().manager_results ~= "stay" then
		state.cleared_at = at
		H.clear(at)
	end
end
-- The manager is closing: what the user was shown and acted on counts as seen. A manager closed without a key or a
-- click (Tern quitting with it in a background tab) leaves its results new for next time.
function T.leave(state: any)
	if state.touched then
		T.looked(state)
	end
end
function T.model(state: any, model: any, frame_now: number?): any
	-- Every results row has a job and a run.
	local results: { Row }, nexts: { Row }, bottom: { Row }, live: { Row } = {}, {}, {}, {}
	local since = state.looked_at or jobs.settings().last_looked or 0
	local busy = {}
	for _, sec in model.sections do
		for _, row in sec.rows do
			if row.kind == "run" then busy[row.job.id] = true; table.insert(live, row) end
		end
	end
	for _, sec in model.sections do
		for _, row in sec.rows do
			if row.kind ~= "run" and not busy[row.job.id] then
				if row.kind == "job" and sec.id == "upcoming" and row.job.schedule.kind ~= "manual" then table.insert(nexts, row)
				else table.insert(bottom, row) end
			end
		end
	end
	state.history_baseline = state.history_baseline or {}
	local counts: { [string]: { [string]: number } }, total = {}, 0
	for _, j in jobs.list() do
		local h = H.ensure(j.id)
		local base = state.history_baseline[j.id]
		if base == nil then
			base = {}
			for k, n in h.totals do base[k] = n - (h.pending[k] or 0) end
			state.history_baseline[j.id] = base
		end
		local c: { [string]: number } = {}
		for k, n in h.totals do c[k] = math.max(0, n - (base[k] or 0)) end
		counts[j.id] = c
		total += c.total
		for _, r in ledger.recent(j.id, 500) do
			if TERMINAL[r.state] and r.trigger ~= "test" and (r.ended or r.slot or 0) > since then
				table.insert(results, { sec = "results", key = r.run_id, id = C.item_id("results", r.run_id), kind = "result", job = j, run = r, js = jobs.state(j.id) })
			end
		end
	end
	table.sort(results, function(a: Row, b: Row)
		local x: number, y: number = T.result_at(a.run), T.result_at(b.run)
		return if x == y then a.key < b.key else x < y
	end)
	if total > 8 then
		-- Failures keep their own rows (pinned above). Each other job folds into one summary row whose
		-- "latest" names its newest result that isn't pinned, so a failure is never shown twice. The row itself
		-- (its glyph, word and run) is the job's newest result, so it never claims an outcome the job no longer has.
		local folded: { Row }, latest: { [string]: Row }, newest: { [string]: Row }, singles: { Row } = {}, {}, {}, {}
		for _, row in results do
			newest[(row.job :: Obj).id] = row
			if H.failed(row.run) then
				table.insert(folded, row)
			else
				latest[(row.job :: Obj).id] = row
			end
		end
		for _, j in jobs.list() do
			local c = counts[j.id]
			local r = latest[j.id]
			if c.total == 1 and r ~= nil then
				-- One new run: show it as itself; a summary of one reads oddly.
				table.insert(singles, r)
			elseif c.total > 1 then
				local parts: { string } = {}
				local function add(n: number?, word: string)
					if n ~= nil and n > 0 then table.insert(parts, string.format("%d %s", n, word)) end
				end
				add(c.ok, "finished")
				add(c.skipped, "skipped")
				add(c.missed, "missed")
				add(c.failed, "failed, shown above")
				local text = string.format("%d %s since %s: %s", c.total, if c.total == 1 then "run" else "runs", if since > 0 then timefmt.date("%a", since) else "your first visit", table.concat(parts, ", "))
				local top = newest[j.id]
				if r then
					local rr = r.run :: Obj
					text ..= (if top == r then " · latest “" else " · latest before the failure “") .. tostring(rr.summary or rr.reason or rr.state) .. "”"
				end
				table.insert(folded, { sec = "results", key = j.id, id = C.item_id("results", j.id), kind = "result", job = j, run = if top then top.run else {}, js = jobs.state(j.id), error = text })
			end
		end
		for _, r in singles do table.insert(folded, r) end
		results = folded
	else
		-- Failures lead the results at every count, each group still in time order toward now.
		local pinned: { Row }, rest: { Row } = {}, {}
		for _, row in results do
			table.insert(if H.failed(row.run) then pinned else rest, row)
		end
		for _, row in rest do table.insert(pinned, row) end
		results = pinned
	end
	model.sections, model.flat, model.by_id = {}, {}, {}
	local function section(id: string, title: string, rows: { Row })
		local sec = { id = id, title = title, rows = rows, collapsed = false, count = #rows }
		table.insert(model.sections, sec)
		for _, row in rows do
			row.sec = id; row.id = C.item_id(id, row.key)
			table.insert(model.flat, row); model.by_id[row.id] = row
		end
	end
	local needs: { Row }, running: { Row } = {}, {}
	for _, r in live do table.insert(if r.sec == "needs" then needs else running, r) end
	local now_at = frame_now or C.now()
	model.unseen = #results > 0
	model.quiet = nil
	if #results == 0 then
		if since > 0 then
			model.quiet = string.format("Nothing new since %s.", C.when_text(since, now_at))
		elseif model.next_job ~= nil and model.next_at ~= nil then
			local at: number = model.next_at
			model.quiet = string.format("Nothing has run yet. %s runs first, %s (%s).", (model.next_job :: any).name, C.when_text(at, now_at), C.in_text(at, now_at))
		else
			model.quiet = "Nothing has run yet."
		end
	end
	if #results > 0 then section("results", if since > 0 then "You last looked " .. C.abs(since) else "Results so far", results) end
	-- Keep needs/running section identities for their existing key semantics.
	if #results > 0 or #live > 0 then section("now", "now · " .. timefmt.date("%H:%M", now_at), {}) end
	if #needs > 0 then section("needs", "Needs you", needs) end
	if #running > 0 then section("running", "Running", running) end
	if #nexts > 0 then section("upcoming", if jobs.paused_all() then "Paused: would run next" else "Next runs", nexts) end
	if #bottom > 0 then section("rest", "Paused & needs fixing", bottom) end
	return model
end
-- A result row. Its edge marks it new until the user has selected it and moved on (or, under "Stay until marked
-- seen", until Mark all seen); `picked` is whether it is the selected row now.
function T.result(state: any, row: any, picked: boolean?, frame_now: number?): Node
	local r = row.run
	local seen = state.seen_results or {}
	state.seen_results = seen
	local at = T.result_at(r)
	local stamp = row.key .. ":" .. tostring(at)
	local visited = state.visited or {}
	state.visited = visited
	if picked then
		visited[stamp] = true
	elseif visited[stamp] and jobs.settings().manager_results ~= "stay" then
		seen[stamp] = true
	end
	if at > (state.shown_at or 0) then state.shown_at = at end
	local fresh = not seen[stamp]
	local look = C.state_look(C.run_kind(r))
	-- A folded row's run is its job's newest result; when that failed, its own pinned row carries the red edge and
	-- the error text, and the summary keeps the muted look.
	local bad = H.failed(r) and not row.error
	local word_tone = if look.tone == "neutral" then "muted" else look.tone
	local text = row.error or tostring(r.summary or r.reason or r.state or "No result recorded")
	text = string.match(text, "^[^\r\n]*") or text
	local label: { Span | string } = {}
	if not row.error then
		-- The day and the time are separate spans so a phone-width viewer can drop the day (manager.css).
		local when = C.when_text(at, frame_now or C.now())
		local hm = timefmt.date("%H:%M", at)
		local day = string.sub(when, 1, #when - #hm)
		if day ~= "" then table.insert(label, ui.span(day, "muted mono")) end
		table.insert(label, ui.span(hm .. "  ", "mono"))
	end
	table.insert(label, ui.span(look.glyph .. " " .. row.job.name, "strong"))
	table.insert(label, ui.span(" · " .. look.word, word_tone))
	-- The duration is its own span (with its separator) so a phone-width viewer can drop it and keep the cost.
	local value: { Span | string }? = nil
	if not row.error and r.started and r.ended then
		value = { ui.span(C.duration_text(r.ended - r.started) .. " · ", "muted mono"), ui.span(C.cost_text(r.cost), "mono") }
	end
	return ui.node("item", { key = row.key, role = if fresh then (if bad then "tas.new-failed" else "tas.new") else "tas.seen",
		label = label,
		detail = { ui.span(text, if bad then "error" else "muted") },
		value = value })
end
return T
