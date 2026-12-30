--!strict
-- lib/platform.luau : the few things that differ between macOS and Linux (verified on Ubuntu 24.04,
-- Tern 0.8.0). Everything is computed on call, never at load, so tests can switch `tern.runtime.os`.
-- Windows is not supported: run panes, `/bin/test` and `tail` all assume a POSIX system.
local platform = {}

local function T(): any
	return tern :: any
end

-- "macos", "linux", or whatever Tern reports; "macos" when unknown (the only other tested system).
function platform.os(): string
	local rt = T().runtime
	local os_name = if type(rt) == "table" then rt.os else nil
	return if type(os_name) == "string" and os_name ~= "" then os_name else "macos"
end

function platform.is_mac(): boolean
	return platform.os() == "macos"
end

local function home(): string
	return (T().getenv("HOME") :: string?) or ""
end

local function exists(path: string): boolean
	local ok, yes = pcall(function()
		return T().fs.exists(path)
	end)
	return ok and yes == true
end

-- How copy names the machine: "Mac" on macOS, "computer" elsewhere ("while your Mac was asleep").
function platform.machine(): string
	return if platform.is_mac() then "Mac" else "computer"
end

-- $XDG_DATA_HOME, else ~/.local/share (Linux only).
local function data_home(): string
	local x = T().getenv("XDG_DATA_HOME") :: string?
	if type(x) == "string" and x:sub(1, 1) == "/" then
		return x
	end
	return home() .. "/.local/share"
end

-- Folders where Tern's own omp manager may keep omp (`<dir>/state.json`, `<dir>/bin/omp`).
function platform.tern_omp_dirs(): { string }
	if platform.is_mac() then
		return { home() .. "/Library/Application Support/Tern/omp" }
	end
	local d = data_home()
	return { d .. "/tern/omp", d .. "/Tern/omp" }
end

-- Where a `tern` binary usually lives, most specific first.
function platform.tern_paths(): { string }
	local h = home()
	if platform.is_mac() then
		return {
			"/Applications/Tern.app/Contents/MacOS/tern",
			h .. "/Applications/Tern.app/Contents/MacOS/tern",
			h .. "/.local/bin/tern",
			"/opt/homebrew/bin/tern",
			"/usr/local/bin/tern",
		}
	end
	return { h .. "/.local/bin/tern", h .. "/.local/opt/tern/tern", "/usr/local/bin/tern", "/usr/bin/tern" }
end

-- Common omp locations outside Tern's manager, before the PATH lookup.
function platform.omp_paths_before(): { string }
	if platform.is_mac() then
		return { "/opt/homebrew/bin/omp" }
	end
	return {}
end

-- A POSIX login shell for `-l -c` scripts: the user's zsh/bash/sh, else the system default.
function platform.login_shell(): string
	local sh = T().getenv("SHELL") :: string?
	if type(sh) == "string" and sh:sub(1, 1) == "/" then
		local base = sh:match("([^/]+)$")
		if base == "zsh" or base == "bash" or base == "sh" or base == "dash" then
			return sh
		end
	end
	if platform.is_mac() then
		return "/bin/zsh"
	end
	return if exists("/bin/bash") then "/bin/bash" else "/bin/sh"
end

-- argv for one desktop notification, or nil when this system has no way to show one. Text and title
-- are argv elements, never script source.
function platform.notify_argv(title: string, text: string): { string }?
	if platform.is_mac() then
		return {
			"/usr/bin/osascript",
			"-e",
			"on run argv",
			"-e",
			"display notification (item 1 of argv) with title (item 2 of argv)",
			"-e",
			"end run",
			text,
			title,
		}
	end
	for _, bin in { "/usr/bin/notify-send", "/usr/local/bin/notify-send" } do
		if exists(bin) then
			return { bin, "--app-name=Agent Scheduler", "--", title, text }
		end
	end
	return nil
end

-- Setup row text for notifications.
function platform.notify_status(): (boolean?, string)
	if platform.is_mac() then
		return nil, "Banners come from macOS. If they're off you'll still see toasts."
	end
	if platform.notify_argv("", "") ~= nil then
		return nil, "Banners use notify-send. If none appear, your desktop has no notification service; toasts still work."
	end
	return false, "notify-send isn't installed (libnotify), so there are no desktop banners. Toasts still work."
end

-- ---------- availability: Start at login, keep awake ----------

-- Tern's Start at login item (Tern Settings › Sessions): launch agent `so.stencil.tern.login` on macOS, the XDG
-- autostart entry `<label>.desktop` on Linux.
local LOGIN_LABEL = "so.stencil.tern.login"

-- $XDG_CONFIG_HOME, else ~/.config (Linux only).
local function config_home(): string
	local x = T().getenv("XDG_CONFIG_HOME") :: string?
	if type(x) == "string" and x:sub(1, 1) == "/" then
		return x
	end
	return home() .. "/.config"
end

-- Whether an autostart entry is turned off: `Hidden=true` or `X-GNOME-Autostart-enabled=false` in its
-- [Desktop Entry] group, which desktop settings apps write and Tern reads as off.
local function autostart_off(text: string): boolean
	local in_entry = false
	for raw in string.gmatch(text, "[^\r\n]+") do
		local line = string.match(raw, "^%s*(.-)%s*$") or ""
		if string.sub(line, 1, 1) == "[" then
			in_entry = line == "[Desktop Entry]"
		elseif in_entry then
			local k, v = string.match(line, "^(.-)%s*=%s*(.-)$")
			if (k == "Hidden" and v == "true") or (k == "X-GNOME-Autostart-enabled" and v == "false") then
				return true
			end
		end
	end
	return false
end

local function run(argv: { string }, cb: (any) -> ())
	local ok = pcall(function()
		T().process.run(argv, { timeout_ms = 3000 }, cb)
	end)
	if not ok then
		cb(nil)
	end
end

local uid: string? = nil

-- Whether Tern starts its session service at login: cb(true) on, cb(false) off, cb(nil) when it can't tell.
function platform.login_state(cb: (boolean?) -> ())
	if not platform.is_mac() then
		local path = config_home() .. "/autostart/" .. LOGIN_LABEL .. ".desktop"
		if not exists(path) then
			return cb(false)
		end
		local ok, text = pcall(function()
			return T().fs.read(path, 65536)
		end)
		if not ok or type(text) ~= "string" then
			return cb(nil)
		end
		return cb(not autostart_off(text))
	end
	local function ask(id: string)
		run({ "/bin/launchctl", "print", "gui/" .. id .. "/" .. LOGIN_LABEL }, function(res: any)
			-- 0: the login agent is registered; 113: it isn't (Start at login off, or Tern's background item off)
			local status = if type(res) == "table" then res.status else nil
			cb(if status == 0 then true elseif status == 113 then false else nil)
		end)
	end
	local known = uid
	if known ~= nil then
		return ask(known)
	end
	run({ "/usr/bin/id", "-u" }, function(res: any)
		local id = if type(res) == "table" and res.status == 0 then string.match(tostring(res.stdout or ""), "^%s*(%d+)%s*$") else nil
		if id == nil then
			return cb(nil)
		end
		uid = id
		ask(id)
	end)
end

-- argv that keeps this computer awake for `secs` seconds, or nil when it has no way to. `mode` "plugged_in" holds a
-- Mac awake only on power (`caffeinate -s`), "always" on battery too (`-i`); Linux's systemd-inhibit can't tell
-- power from battery, so there both hold it awake.
function platform.keep_awake_argv(mode: string, secs: number): { string }?
	local t = tostring(math.max(1, math.ceil(secs)))
	if platform.is_mac() then
		if not exists("/usr/bin/caffeinate") then
			return nil
		end
		return { "/usr/bin/caffeinate", if mode == "always" then "-i" else "-s", "-t", t }
	end
	for _, bin in { "/usr/bin/systemd-inhibit", "/bin/systemd-inhibit" } do
		if exists(bin) then
			return { bin, "--what=idle:sleep", "--why=Agent Scheduler run", "sleep", t }
		end
	end
	return nil
end

-- argv that opens a folder in the file manager, or nil.
function platform.open_argv(path: string): { string }?
	if platform.is_mac() then
		return { "/usr/bin/open", path }
	end
	for _, bin in { "/usr/bin/xdg-open", "/usr/local/bin/xdg-open" } do
		if exists(bin) then
			return { bin, path }
		end
	end
	return nil
end

return platform
