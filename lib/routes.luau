--!strict
-- Window half: the plugin's routes. `tern.route.link` follows this plugin's links (lib/deeplink.luau) from the widget
-- card, Carly's replies, script replies and terminal output: a run opens like its Open button, a job in a new
-- manager. Links only open or focus; they never start, change or approve anything. `tern.route.open` opens a job file
-- (`*.agent-job.json`) as the manager's New job form, filled in and unsaved, except where the user asked for the text.

local const = require("./const")
local deeplink = require("./deeplink")
local link = require("./link")
local status = require("./status")
local wsnap = require("./wsnap")

local routes = {}

-- lib/jobfile.luau's suffix; that module is the host half's.
local JOB_FILE = ".agent-job.json"

-- What lib/commands.luau lends the routes (it requires this module, so this one can't require it).
export type Env = {
	open_manager_on: (cx: WindowCx, host: any, args: { string }) -> (),
	current_host: (cx: WindowCx) -> ManagedHost?,
}

-- Opens a job file asks for the form: the palette's and Files pane's opens stay text (Open With › Agent Scheduler is
-- there), as do drops and in-place opens (a link in a file block, a peek).
local FORM_ORIGINS: { [string]: boolean } = { cli = true, system = true, link = true }

-- The open a job file gets: the manager block with the file's path, or nil for the built-in text open.
function routes.open_decision(req: any): RouteDecision?
	local path = req.path
	if type(path) ~= "string" or #path <= #JOB_FILE or string.lower(string.sub(path, -#JOB_FILE)) ~= JOB_FILE then
		return nil
	end
	if not FORM_ORIGINS[req.origin] or req.how == "replace" then
		return nil
	end
	return { block = const.MANAGER_KIND, args = { path } }
end

-- The attached host named `name` as link.send takes it ("local" or a ManagedHost id), or nil.
local function host_named(name: string): any
	local want = string.lower(name)
	for _, h in wsnap.hosts() do
		if string.lower(tostring(h.name)) == want then
			return if h.kind == "remote" then h.id else "local"
		end
	end
	return nil
end

function routes.register(env: Env)
	-- A link without a host goes to the host whose card it is: this window's own while it draws the widget, else the
	-- clicked pane's host, else the window's current host.
	local function pane_host(cx: WindowCx, pane: number?): any
		if status.draws_widget() then
			return "local"
		end
		local okh, list = pcall(function()
			return cx.hosts:list()
		end)
		if pane ~= nil and okh and type(list) == "table" then
			for _, h in list do
				if type(h.panes) == "table" and table.find(h.panes, pane) ~= nil then
					return if h.kind == "remote" then h.id else "local"
				end
			end
		end
		local cur = env.current_host(cx)
		return if cur ~= nil and cur.kind == "remote" then cur.id else "local"
	end

	local okl, lerr = pcall(function()
		tern.route.link(function(req: LinkRequest, cx: WindowCx): RouteDecision?
			if not deeplink.ours(req.url) then
				return nil
			end
			local kind, id, host_name = deeplink.parse(req.url)
			if kind == nil or id == nil then
				cx:toast("error", "Agent Scheduler can't open that link", "It isn't a job or run link it knows. It may come from a newer Agent Scheduler.")
				return { handled = true }
			end
			local host: any
			if host_name ~= nil then
				host = host_named(host_name)
				if host == nil then
					cx:toast("error", "Agent Scheduler can't open that link", "No attached host named “" .. host_name .. "”.")
					return { handled = true }
				end
			else
				host = pane_host(cx, req.pane)
			end
			if kind == "run" then
				link.send(cx, host, "open_run", { run_id = id }, function(reply, rcx)
					if reply.ok ~= true then
						(rcx or cx):toast("error", "Agent Scheduler", tostring(reply.error or "Couldn't open the run."))
					end
				end)
			else
				env.open_manager_on(cx, host, { "job", "", id })
			end
			return { handled = true }
		end)
	end)
	if not okl then
		tern.log.debug("tern-agent-scheduler: no link route", lerr)
	end

	local oko, oerr = pcall(function()
		tern.route.open(function(req: OpenRequest, _cx: WindowCx): RouteDecision?
			return routes.open_decision(req)
		end)
	end)
	if not oko then
		tern.log.debug("tern-agent-scheduler: no open route", oerr)
	end
end

return routes
