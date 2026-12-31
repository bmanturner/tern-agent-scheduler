--!strict
-- lib/run_house.luau : hourly housekeeping (EN §2.5): ledger retention, old intents, trash after 30 days, ctrl+o
-- drafts after 7 days, the old drafts/ folder, and image files in prompts/ that no prompt links to.
local const = require("./const")
local jobs = require("./jobs")
local ledger = require("./ledger")
local store = require("./store")
local images = require("./images")
local intents = require("./intents")
local run_state = require("./run_state")

local T = run_state.T
local home = run_state.home
local proc = run_state.proc

local DRAFT_AGE_S = 7 * 86400
local sweep_running = false

-- Removes image files in prompts/ (pasted by Tern beside a prompt) that are over 7 days old and that no
-- prompt or trashed prompt links to. Never touches Markdown files or anything outside prompts/.
local function sweep_images()
	if sweep_running then
		return
	end
	local dir = store.path("prompts")
	sweep_running = true
	proc({ "/usr/bin/find", dir, "-type", "f", "!", "-name", "*.md", "-mtime", "+7" }, { timeout_ms = 10000 }, function(r)
		sweep_running = false
		if r.status ~= 0 or tostring(r.stdout) == "" then
			return
		end
		-- Trashed texts were prompts in prompts/, so their relative links resolve against the same folder.
		local referenced: { [string]: boolean } = {}
		local t0 = T().now()
		local h = home()
		for _, sub in { "prompts", "trash" } do
			for _, name in store.list(sub) do
				if name:match("%.md$") then
					local text = store.read_text(sub .. "/" .. name, const.PROMPT_MAX)
					-- A text that can't be read might link the image: delete nothing this time.
					if text == nil or T().now() - t0 > 300 then
						return
					end
					for _, ref in images.refs(text) do
						local path = images.resolve(ref.dest, dir, h)
						if path ~= nil then
							referenced[path] = true
						end
					end
				end
			end
		end
		local prefix = dir .. "/"
		for line in tostring(r.stdout):gmatch("[^\n]+") do
			if line:sub(1, #prefix) == prefix and not referenced[line] then
				store.remove(line)
			end
		end
	end)
end

local function housekeeping(now: number)
	local settings = jobs.settings()
	local t0 = T().now()
	for _, job in ipairs(jobs.list()) do
		if T().now() - t0 > 200 then
			break
		end
		pcall(ledger.prune, job.id, settings, now)
	end
	pcall(intents.prune, now)
	-- trash/ after 30 days (EN §2.5); names start with their creation time.
	for _, name in store.list("trash") do
		local at = tonumber(name:match("^(%d+)%-"))
		if at ~= nil and now - at > 30 * 86400 then
			store.remove("trash/" .. name)
		end
	end
	-- ctrl+o drafts live in prompts/ as <unix time>-<id>.md and age out after 7 days. A draft still open in a
	-- manager form is rewritten on save, so aging out an old one loses nothing saved. Job prompts are j_….md.
	for _, name in store.list("prompts") do
		local at = tonumber(name:match("^(%d+)%-.+%.md$"))
		if at ~= nil and now - at > DRAFT_AGE_S then
			store.remove("prompts/" .. name)
		end
	end
	-- Older versions kept drafts in drafts/. Age them the same way; once none is left, drop the folder (and
	-- any image Tern saved there).
	local kept = false
	for _, name in store.list("drafts") do
		local at = tonumber(name:match("^(%d+)%-"))
		if at ~= nil then
			if now - at > DRAFT_AGE_S then
				store.remove("drafts/" .. name)
			else
				kept = true
			end
		end
	end
	if not kept and store.exists("drafts") then
		store.remove("drafts")
	end
	sweep_images()
end

return {
	housekeeping = housekeeping,
}
