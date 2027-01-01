--!strict
-- Checks on the form's folder: that it exists, and its omp roles and git branches for the pickers (async).

local C = require("./mgr_common")
local runner = require("./runner")
local Model = require("./mgr_form_model")

local M = {}

type State = C.State

local expand = Model.expand

-- Reads the roles of the form's folder under its omp profile (cached by the runner) when either changed.
function M.refresh_roles(state: State)
	local form = state.form
	if form == nil then
		return
	end
	local cwd = expand(form.folder.text)
	if cwd == "" or string.sub(cwd, 1, 1) ~= "/" or cwd:find("%c") ~= nil then
		form.roles_for = nil
		form.roles = nil
		form.roles_err = nil
		return
	end
	local profile: string? = if form.profile ~= "default" then form.profile else nil
	local key = if profile ~= nil then profile .. "|" .. cwd else cwd
	if form.roles_for == key then
		return
	end
	form.roles_for = key
	form.roles = nil
	form.roles_err = nil
	runner.roles(cwd, function(list, err)
		if state.form ~= form or form.roles_for ~= key then
			return
		end
		if list ~= nil then
			form.roles = list
			form.roles_err = nil
		else
			form.roles = nil
			form.roles_err = err or "Couldn't read your omp roles."
		end
		C.render(state)
	end, profile)
end

-- Reads the branches of the form's folder when the Only when page is shown and the folder changed (or the last read failed).
function M.refresh_branches(state: State)
	local form = state.form
	if form == nil or form.page ~= "only_when" then
		return
	end
	local cwd = expand(form.folder.text)
	if cwd == "" or string.sub(cwd, 1, 1) ~= "/" or cwd:find("%c") ~= nil then
		form.branches_for = nil
		form.branches = nil
		form.branches_err = nil
		return
	end
	if form.branches_for == cwd and form.branches_err == nil then
		return
	end
	form.branches_for = cwd
	form.branches = nil
	form.branches_err = nil
	runner.branches(cwd, function(list, err)
		if state.form ~= form or form.branches_for ~= cwd then
			return
		end
		if list ~= nil then
			form.branches = list
			form.branches_err = nil
		else
			form.branches = nil
			form.branches_err = err or "Couldn't list this folder's branches."
		end
		C.render(state)
	end)
end

-- Checks the folder exists (async, `/bin/test -d`); `cb(ok)` runs unless the form was closed.
local function check_folder(state: State, cb: ((boolean) -> ())?)
	local form = state.form
	if form == nil then
		return
	end
	local path = expand(form.folder.text)
	if path == "" or string.sub(path, 1, 1) ~= "/" or path:find("%c") ~= nil then
		return
	end
	if form.folder_ok ~= nil and form.folder_ok.path == path then
		if cb ~= nil then
			cb(form.folder_ok.ok)
		end
		return
	end
	local started, err = pcall(function()
		tern.process.run({ "/bin/test", "-d", path }, { timeout_ms = 3000 }, function(res)
			if state.form ~= form then
				return
			end
			local ok = res.status == 0
			form.folder_ok = { path = path, ok = ok }
			if cb ~= nil then
				cb(ok)
			end
			C.render(state)
		end)
	end)
	if not started then
		tern.log.warn("tern-agent-scheduler: folder check failed to start", tostring(err))
		form.folder_ok = { path = path, ok = true }
		if cb ~= nil then
			cb(true)
		end
	end
end

-- The table the form calls refresh_roles through: this module until mgr_form points it at itself, so a stub of
-- F.refresh_roles (the tests') reaches every caller.
M.api = M :: { refresh_roles: (State) -> () }

M.check_folder = check_folder

return M
