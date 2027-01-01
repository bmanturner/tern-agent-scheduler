--!strict
-- Manager "run now": checks a job's conditions first and offers Run anyway when one says no.
local C = require("./mgr_common")
local jobs = require("./jobs")
local runner = require("./runner")

type State = C.State

local R = {}

local function start(state: State, job_id: string, opts: { override: string?, toast: boolean })
	local ok, err = runner.run_now(job_id, { focus_override = opts.override, origin = C.origin(state) })
	if ok then
		if opts.toast then
			local job: any = jobs.get(job_id)
			if job ~= nil then
				C.toast(state, "info", job.name .. " started", "@" .. job.role .. " · " .. C.tilde(job.cwd))
			end
		end
	else
		C.notice(state, err or "Couldn't start the run.")
	end
end

-- Where the keyboard is: mode, open sheet, selected row (by key: a redraw can move it to another section) and open job.
local function place(state: State): string
	local sel, detail, sheet = state.sel, state.detail, state.sheet
	return table.concat({
		state.mode,
		if sheet ~= nil then sheet.kind else "",
		if sel ~= nil then sel.key else "",
		if detail ~= nil then detail.job_id else "",
	}, "|")
end

function R.run_now(state: State, job_id: string, opts: { override: string?, toast: boolean })
	local job: any = jobs.get(job_id)
	if job == nil then
		return
	end
	if type(job.conditions) ~= "table" or #job.conditions == 0 then
		start(state, job_id, opts)
		return
	end
	C.notice(state, "Checking conditions…")
	local from = place(state)
	runner.check_conditions(job_id, function(v: any)
		if v.ok then
			state.notice = nil
			start(state, job_id, opts)
			C.render(state)
			return
		end
		if place(state) ~= from then
			-- the user moved on: a dialog here would take the keys they are typing
			C.notice(state, string.format("%s didn't start: %s.", job.name, tostring(v.text or "a condition said no")))
			C.render(state)
			return
		end
		state.notice = nil
		local text: string? = v.text
		local code: string? = v.code
		state.sheet = { kind = "run_anyway", job_id = job_id, text = text, code = code, override = opts.override }
		C.render(state)
	end)
end

return R
