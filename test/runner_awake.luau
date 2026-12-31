-- Availability: Keep awake during runs (lib/keepawake: one inhibitor while any run is in progress, renewed when the
-- longest remaining limit grows, ended with the last run, a leftover ended at load; the setting's defaults) and the
-- "Runs after a restart" setup row (Tern's Start at login on macOS and Linux).
local jobs, runner, keepawake = __mods.jobs, __mods.runner, __mods.keepawake

fake.dirs["/home/u/proj"] = true
fake.write(fake.omp_bin, "binary")
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))

local PID = "/d/tmp/keepawake.pid"

-- 1. the setting: settings saved before it existed read as off; a new install (not welcomed yet) gets While plugged in
local function mode_after(settings_json: string?): string
	fake.files["/d/settings.json"] = settings_json
	jobs.load(os.time())
	return keepawake.mode()
end
print("new install: " .. mode_after(nil))
print("0.12 settings (keep_awake false, welcomed): " .. mode_after('{"format":1,"keep_awake":false,"welcomed":true}'))
print("settings without the key (welcomed): " .. mode_after('{"format":1,"welcomed":true}'))
print("settings without the key (not welcomed yet): " .. mode_after('{"format":1,"welcomed":false}'))
print("chosen off before the welcome: " .. mode_after('{"format":1,"keep_awake":"off"}'))
local bad_ok, bad_err = jobs.set_settings({ keep_awake = true })
print("keep_awake true refused: " .. tostring(bad_ok) .. " " .. tostring(bad_err))

-- 2. load: a leftover inhibitor from the previous VM (an in-place Tern update skips unload) is ended
fake.files["/d/settings.json"] = nil -- a new install: While plugged in
fake.installed["/usr/bin/caffeinate"] = "caffeinate"
fake.write(PID, "4242 " .. tostring(os.time() + 600) .. "\n")
fake.procs["4242"] = "/usr/bin/caffeinate"
runner.load()
fake.advance(1000)
print("leftover ended at load: " .. table.concat(fake.killed_pids, ","))
print("inhibitors with no runs: " .. #fake.inhibitors() .. ", pid file " .. tostring(fake.files[PID] ~= nil))

local function run_of(job: any): any
	for _, r in ipairs(runner.inflight()) do
		if r.job_id == job.id then
			return r
		end
	end
	return nil
end
local function start(job: any)
	assert(runner.run_now(job.id))
	assert(fake.run_until(function()
		local r = run_of(job)
		return r ~= nil and r.state == "running"
	end, 30000, 500), job.name .. " is running")
end
local function stop(job: any)
	runner.stop(run_of(job).run_id)
	assert(fake.run_until(function()
		return run_of(job) == nil
	end, 60000, 500), job.name .. " ended")
end
local function held(): string
	local list = fake.inhibitors()
	if #list == 0 then
		return "none"
	end
	local out = {}
	for _, h in ipairs(list) do
		table.insert(out, fake.join(h.argv))
	end
	return table.concat(out, " + ")
end

local a = jobs.create({ name = "awake-a", prompt = "x", when = "manual", cwd = "/home/u/proj", max_runtime_s = 600 }, "first", "user", os.time())
local b = jobs.create({ name = "awake-b", prompt = "x", when = "manual", cwd = "/home/u/proj", max_runtime_s = 3600 }, "second", "user", os.time())
assert(a and b, "jobs created")

-- 3. the first run starts the inhibitor for its limit plus a grace; a longer run renews it; it ends with the last run
start(a)
print("first run: " .. held())
local pid_text = fake.files[PID]
print("pid file names the inhibitor: " .. tostring(pid_text ~= nil and string.match(pid_text, "^%d+ %d+\n$") ~= nil))
start(b)
print("longer second run: " .. held() .. " (spawned " .. #fake.calls_of("caffeinate") .. ")")
stop(a)
print("one run left: " .. held() .. " (spawned " .. #fake.calls_of("caffeinate") .. ")")
stop(b)
fake.settle()
print("last run ended: " .. held() .. ", pid file " .. tostring(fake.files[PID] ~= nil))

-- 4. the setting changed while a run is in progress (the Settings row syncs it); Off spawns nothing
start(a)
assert(jobs.set_settings({ keep_awake = "always" }))
keepawake.sync()
print("Always, mid-run: " .. (string.gsub(held(), "%-t %d+", "-t <left>")))
assert(jobs.set_settings({ keep_awake = "off" }))
keepawake.sync()
print("Off, mid-run: " .. held())
stop(a)
local spawned = #fake.calls_of("caffeinate")
start(b)
print("Off, new run: " .. held() .. ", spawned " .. (#fake.calls_of("caffeinate") - spawned))
stop(b)

-- 5. Linux: systemd-inhibit when it's installed, else nothing
assert(jobs.set_settings({ keep_awake = "plugged_in" }))
tern.runtime = { os = "linux" }
start(a)
print("Linux, no systemd-inhibit: " .. held())
stop(a)
fake.installed["/usr/bin/systemd-inhibit"] = "systemd-inhibit"
start(a)
print("Linux: " .. held())
stop(a)
print("Linux, last run ended: " .. held())
tern.runtime = nil

-- 6. the "Runs after a restart" row: advisory (never a blocking problem), re-read by Check again
local function login_row(): any
	for _, r in ipairs(runner.health().setup) do
		if r.id == "login" then
			return r
		end
	end
	return nil
end
local function check(): any
	local done = false
	runner.check_setup(function()
		done = true
	end)
	assert(fake.run_until(function()
		return done
	end, 30000, 100), "setup checked")
	return login_row()
end
local function show(name: string, r: any)
	print(name .. ": " .. tostring(r.ok) .. " " .. r.text)
end
local ka = nil
for _, r in ipairs(runner.health().setup) do
	if r.id == "keepalive" then
		ka = r
	end
end
show("keep-alive", ka)
fake.login_agent = nil
show("mac off", check())
local asked = fake.calls_of("launchctl")
print("asks " .. fake.join(asked[#asked]))
fake.login_agent = "on"
show("mac on, before Check again (cached)", login_row())
show("mac on", check())
fake.login_agent = "broken"
show("mac unknown", check())

tern.runtime = { os = "linux" }
local ENTRY = "/home/u/.config/autostart/so.stencil.tern.login.desktop"
local BODY = '[Desktop Entry]\nType=Application\nName=Tern\nExec="/usr/bin/tern" "daemon" "--login"\nNoDisplay=true\n'
show("linux missing", check())
fake.write(ENTRY, BODY .. "X-GNOME-Autostart-enabled=true\n")
show("linux on", check())
fake.write(ENTRY, BODY .. "Hidden=true\n")
show("linux hidden", check())
fake.write(ENTRY, BODY .. "X-GNOME-Autostart-enabled=false\n")
show("linux gnome off", check())
fake.write(ENTRY, BODY .. "[Desktop Action x]\nHidden=true\n")
show("linux hidden in another group", check())
fake.files[ENTRY] = nil
fake.dirs[ENTRY] = true -- exists but can't be read
show("linux unknown", check())
fake.dirs[ENTRY] = nil
tern.runtime = nil

-- 7. a leftover whose pid now belongs to another program, or whose time already ran out, is left alone
local killed = #fake.killed_pids
fake.write(PID, "777 " .. tostring(os.time() + 600) .. "\n")
fake.procs["777"] = "/usr/bin/vim"
keepawake.load({})
fake.advance(1000)
fake.write(PID, "778 " .. tostring(os.time() - 10) .. "\n")
fake.procs["778"] = "/usr/bin/caffeinate"
keepawake.load({})
fake.advance(1000)
print("not ours or already over: killed " .. (#fake.killed_pids - killed) .. ", pid file " .. tostring(fake.files[PID] ~= nil))
