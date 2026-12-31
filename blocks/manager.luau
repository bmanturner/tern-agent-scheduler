--!strict
-- The Agent Scheduler manager block (host half): list, detail and form modes plus layer sheets. The views live in
-- lib/mgr_*.luau; this file owns the lifecycle (init/save/title), mode routing and the runner subscription.
-- Args: {"list"}, {"settings", <cwd>}, {"new", <cwd or "">, <prompt?>} or {"edit", <cwd>, <job id>, <changes JSON>}: the
-- job's Edit form with a palette or Carly change filled in, unsaved; {"job", "", <job id>}: that job's details.
-- 0.16: {"new", <cwd>, <prompt>, <fields JSON>} is Carly's draft (the New job form filled in from job_add's fields), and
-- {<absolute path of a *.agent-job.json>} (Open With, `tern open`) the New job form filled in from that job file.
-- Older releases read both as plain {"new", …} and the list. Nothing is saved until the user saves the form.

local ui = tern.ui
local C = require("../lib/mgr_common")
local A = require("../lib/mgr_actions")
local L = require("../lib/mgr_list")
local D = require("../lib/mgr_detail")
local F = require("../lib/mgr_form")
local S = require("../lib/mgr_sheets")
local jobs = require("../lib/jobs")
local jobfile = require("../lib/jobfile")
local runner = require("../lib/runner")
local textfield = require("../lib/textfield")
local K = require("../lib/mgr_keys")
local T = require("../lib/mgr_timeline")

type State = C.State

-- Saved state version `save` writes. 0.14 and earlier wrote none: mode, selected_id, folds and form, which v2 keeps
-- (0.14 still restores a v2 state); v2 adds the form's editing state (F.snapshot).
local SAVED_VERSION = 2

local function pane_id(cx: BlockCx): string
	return string.format("%.0f", cx.pane)
end

-- Called by the runner after any change; `unmount` unsubscribes it when the pane closes.
local function on_change(state: State)
	C.sync_status(state)
	C.render(state)
end

-- The changes JSON of {"edit", …} args as a table ({} when it isn't one).
local function edit_changes(v: any): { [string]: any }
	if type(v) ~= "string" or v == "" then
		return {}
	end
	local ok, t = pcall(tern.json.decode, v)
	return if ok and type(t) == "table" then t :: any else {}
end

-- Carly's draft fields from {"new", cwd, prompt, fields JSON} args, or nil when there are none.
local function draft_fields(args: { string }): { [string]: any }?
	local t = edit_changes(args[4])
	if next(t) == nil then
		return nil
	end
	if type(args[2]) == "string" and args[2] ~= "" and t.folder == nil then
		t.folder = args[2]
	end
	if type(args[3]) == "string" and args[3] ~= "" then
		t.prompt = args[3]
	end
	return t
end

local function saved_folds(v: any): { [string]: boolean }
	local out: { [string]: boolean } = {}
	if type(v) == "table" then
		for k, b in v do
			if type(k) == "string" and type(b) == "boolean" then
				out[k] = b
			end
		end
	end
	return out
end

local function build_view(state: State): BlockView
	if state.split_focus and state.cx.cols < C.SPLIT_COLS then
		state.mode = "detail"
		state.split_focus = false
	end
	-- Settings is a whole page: it takes main and the dock while open.
	local page, page_dock = S.page(state)
	if page ~= nil then
		state.revealed = nil
		return { main = page, dock = page_dock }
	end
	local main: Node
	local dock: Node
	if state.mode == "form" and state.form ~= nil then
		state.revealed = nil
		main, dock = F.view(state)
	elseif state.mode == "detail" and D.job(state) ~= nil then
		state.revealed = nil
		main, dock = D.view(state)
	else
		if state.mode ~= "list" then
			A.back(state)
		end
		main, dock = L.view(state)
	end
	local layer = S.layer(state)
	if layer ~= nil then
		return { main = main, dock = dock, layer = ui.col({ layer }) }
	end
	return { main = main, dock = dock }
end

-- A key, wherever it goes now: an open sheet, the form, the details (or the split's details half), else the list.
-- Manager key commands arrive here too, as their key (the event handler below).
local function route_key(state: State, k: Key): boolean?
	if state.sheet ~= nil then
		return S.key(state, k)
	end
	if state.mode == "form" and state.form ~= nil then
		return F.key(state, k)
	end
	if k.ctrl or k.meta or k.alt then
		return false
	end
	if state.mode == "list" and state.split_focus and state.cx.cols >= C.SPLIT_COLS then
		if k.name == "escape" then state.split_focus = false; return true end
		if k.name == "n" or k.name == "u" or k.name == "s" or C.is_shift_letter(k, "p") or k.name == "a" then return L.key(state, k) end
		return D.key(state, k)
	end
	if state.mode == "detail" and D.job(state) ~= nil then
		return D.key(state, k)
	end
	return L.key(state, k)
end

local def: BlockDef<State> = {
	font = "sans",
	-- Tern's native editing in the text fields (a click places the caret, selection, copy and cut, word deletes,
	-- wrapped-line ↑/↓, phone autocorrect and dictation) as `edit` events, and ⌃Z/⌘Z as `undo`. With Settings ›
	-- Terminal › Native composer editing off, a viewer's keys all reach `key` instead, and the key path edits.
	features = { "edit", "undo" },
	init = function(cx, args, saved)
		local s: any = if type(saved) == "table" then saved else {}
		local state: State = {
			cx = cx,
			pane_id = pane_id(cx),
			token = nil,
			mode = "list",
			looked_at = jobs.settings().last_looked or 0,
			seen_results = {},
			seen_pending = {},
			sel = nil,
			sel_idx = 1,
			folds = saved_folds(s.folds),
			detail = nil,
			form = nil,
			sheet = nil,
			armed = nil,
			notice = nil,
			notice_at = 0,
			example_sel = 1,
			cwd_hint = nil,
			undo_until = nil,
		}
		if type(s.selected_id) == "string" then
			state.sel = { sec = "upcoming", key = s.selected_id }
		end
		local cwd: string? = if args[2] ~= nil and args[2] ~= "" then args[2] else nil
		state.cwd_hint = cwd
		if type(s.form) == "table" and F.restore(state, s.form) then
			-- An open New/Edit form survives a plugin reload or restart.
		elseif saved == nil and args[1] == "settings" then
			S.open_settings(state)
		elseif saved == nil and args[1] == "new" then
			local draft = draft_fields(args)
			if draft ~= nil then
				F.open_draft(state, draft)
			else
				F.open_new(state, { cwd = cwd, prompt = if type(args[3]) == "string" and args[3] ~= "" then args[3] else nil })
			end
		elseif saved == nil and jobfile.is_path(args[1]) then
			local path = args[1]
			local fields, err = jobfile.read(path)
			if fields ~= nil then
				F.open_draft(state, fields, "New job from " .. jobfile.name(path))
			else
				C.notice(state, err)
				C.toast(state, "error", "Couldn't open the job file", err)
			end
		elseif saved == nil and args[1] == "edit" then
			local job_id = args[3]
			if type(job_id) == "string" and jobs.get(job_id) ~= nil then
				F.open_edit(state, job_id, edit_changes(args[4]))
			else
				C.notice(state, "That job doesn't exist any more.")
			end
		elseif saved == nil and args[1] == "job" then
			local job_id = args[3]
			if type(job_id) == "string" and jobs.get(job_id) ~= nil then
				A.open_detail(state, job_id)
			else
				C.notice(state, "That job doesn't exist any more.")
			end
		elseif s.mode == "detail" and type(s.selected_id) == "string" then
			A.open_detail(state, s.selected_id)
		end

		state.token = runner.subscribe(function()
			on_change(state)
		end)
		runner.add_manager(state.pane_id)
		if jobs.settings().welcomed ~= true then
			jobs.set_settings({ welcomed = true })
		end
		C.sync_status(state)
		return state
	end,

	unmount = function(state, _cx)
		-- Leaving the manager: the results it showed count as seen (only after a key or click in this visit).
		pcall(T.leave, state)
		state.unmounted = true
		if state.token ~= nil then
			runner.unsubscribe(state.token)
			state.token = nil
		end
		runner.remove_manager(state.pane_id)
	end,

	title = function(state)
		if state.mode == "form" and state.form ~= nil then
			return "Agent Scheduler › " .. state.form.title
		elseif state.mode == "detail" then
			local job = D.job(state)
			if job ~= nil then
				return "Agent Scheduler › " .. job.name
			end
		end
		return "Agent Scheduler"
	end,

	view = function(state, _cx)
		state.field_kind = nil
		local v = build_view(state)
		C.follow_field(state)
		return v
	end,

	key = function(state, k, _cx)
		-- A built-in key whose command the user moved or unbound (lib/mgr_keys.luau) does nothing in the list and
		-- details, where keys are commands; sheets and the form keep reading their own keys, and typing.
		if state.sheet == nil and not (state.mode == "form" and state.form ~= nil) and K.moved(k) then
			return false
		end
		return route_key(state, k)
	end,

	event = function(state, ev, _cx)
		-- Tern says which window sent the event; runs started and opened from here go to that window
		if type(ev.window) == "string" then
			state.window = ev.window
		end
		-- A manager key's command (lib/mgr_keys.luau): its key, routed as if pressed; or the keys in effect.
		local cmd, value = K.command_event(ev)
		if cmd == K.ACT_BOUND then
			K.set_bound(value)
			return
		elseif cmd == K.ACT_KEY then
			local k = K.key_of(value)
			if k ~= nil then
				route_key(state, k)
			end
			return
		end
		if ev.ev == "edit" or ev.ev == "undo" then
			-- Native editing in the text field shown (C.field_card): a Settings row's or the form's.
			local sheet = state.sheet
			if sheet ~= nil then
				if sheet.editing ~= nil and sheet.field ~= nil then
					textfield.event(sheet.field, ev, false)
				end
			elseif state.mode == "form" and state.form ~= nil then
				F.edit_event(state, ev)
			end
			return
		end
		if state.sheet ~= nil then
			S.event(state, ev)
		elseif state.mode == "form" and state.form ~= nil then
			F.event(state, ev)
		elseif state.mode == "detail" and D.job(state) ~= nil then
			D.event(state, ev)
		elseif state.cx.cols >= C.SPLIT_COLS and type(ev.id) == "string" and string.find(ev.id, ".detail.", 1, true) then
			state.split_focus = true
			D.event(state, ev)
		else
			if ev.ev == "select" or ev.ev == "activate" or ev.act == "pick" then state.split_focus = false end
			L.event(state, ev)
		end
	end,

	save = function(state)
		local selected: string? = nil
		local d = state.detail
		if state.mode == "detail" and d ~= nil then
			selected = d.job_id
		elseif state.sel ~= nil and string.sub(state.sel.key, 1, 2) == "j_" then
			selected = state.sel.key
		end
		return {
			sv = SAVED_VERSION,
			mode = if state.mode == "detail" then "detail" else "list",
			selected_id = selected,
			folds = state.folds,
			form = if state.mode == "form" and state.form ~= nil then F.snapshot(state.form) else nil,
		}
	end,
}

return def
