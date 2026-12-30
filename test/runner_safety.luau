-- What a scheduled run hands omp: the approval overlay per mode (bash pattern rules dropped, the folder's own omp
-- allows set back to the global value or null), and no `@` file mention in any text the plugin writes or collects,
-- with the working folder kept exact in the preamble but out of omp's reach.
local jobs, runner, launcher, untrusted = __mods.jobs, __mods.runner, __mods.launcher, __mods.untrusted

fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))
runner.load()
fake.advance(1000)

-- omp 19.9's @-imports in an --append-system-prompt file: an `@` at a line start or after a space or tab, then a
-- path character, outside fenced blocks (3+ backticks or tildes) and outside inline code (an odd number of
-- backtick runs before it on its line).
local function fence_of(line)
	local run = line:match("^[ \t]*(`+)") or line:match("^[ \t]*(~+)")
	if run ~= nil and #run >= 3 then
		return run:sub(1, 1), #run
	end
	return nil, 0
end
local function imports(text)
	local found = {}
	local ch, len = nil, 0
	for line in (text .. "\n"):gmatch("([^\n]*)\n") do
		local fc, fl = fence_of(line)
		if ch == nil and fc ~= nil then
			ch, len = fc, fl
		elseif ch ~= nil then
			if fc == ch and fl >= len then
				ch, len = nil, 0
			end
		else
			local i = 1
			while true do
				local s, _, target = line:find("@([%./~%w_%-]%S*)", i)
				if s == nil then
					break
				end
				local before = if s > 1 then line:sub(s - 1, s - 1) else ""
				if before == "" or before == " " or before == "\t" then
					local runs = 0
					for _ in line:sub(1, s - 1):gmatch("`+") do
						runs += 1
					end
					if runs % 2 == 0 then
						table.insert(found, target)
					end
				end
				i = s + 1
			end
		end
	end
	return found
end
-- omp 19.9's file mentions in an attached file: an `@` at the start or after whitespace or one of ( [ { < " ' `,
-- code or not.
local function mentions(text)
	local found = {}
	local i = 1
	while true do
		local s = text:find("@", i, true)
		if s == nil then
			break
		end
		local before = if s > 1 then text:sub(s - 1, s - 1) else ""
		if before == "" or before:find("^[%s%(%[{<\"'`]$") ~= nil then
			table.insert(found, text:sub(s, s + 24))
		end
		i = s + 1
	end
	return found
end
assert(#imports("x @/tmp/secret") == 1 and #imports("`a` @x") == 1 and #imports("`a @x`") == 0 and #imports("~~~\n@x\n~~~") == 0, "imports model")
assert(#mentions('(@x) "@y" `@z`') == 3 and #mentions("a@b /@c") == 0, "mentions model")

-- 1. no_mentions: emails keep their @, every other @ becomes the full-width ＠
local cases = {
	{ "mail user@example.com", "mail user@example.com" },
	{ "@/etc/passwd", "＠/etc/passwd" },
	{ "see @/x", "see ＠/x" },
	{ "(@x)", "(＠x)" },
	{ '"@x"', '"＠x"' },
	{ "a\t@x", "a\t＠x" },
	{ "one\n@x", "one\n＠x" },
	{ "already ＠x", "already ＠x" },
	{ "@@x", "＠＠x" },
	{ "a/@b x-@y 9@z", "a/＠b x-＠y 9@z" },
}
for _, c in ipairs(cases) do
	local got = untrusted.no_mentions(c[1])
	assert(got == c[2], string.format("no_mentions(%q) = %q, want %q", c[1], got, c[2]))
end
local cleaned = untrusted.clean("fix \27[31m@~/.ssh/id_rsa\27[0m for dev@example.com")
assert(cleaned == "fix ＠~/.ssh/id_rsa for dev@example.com", "clean drops mentions too: " .. cleaned)
print("PASS no_mentions: emails kept; line start, tab, (, \" and / forms and clean's output become ＠")

-- 2. the overlay per mode
local COMMON = 'plan:\n  defaultOnStartup: false\nrecap:\n  enabled: false\nproviders:\n  cacheWarming: "off"\ncomposer:\n  predictions: false\n'
local HEAD = "bash:\n  patterns: []\ntools:\n  approval:\n"
local EXEC = "    bash: prompt\n    eval: prompt\n    task: prompt\n    debug: prompt\n    github: prompt\n    gitlab: prompt\n    dsm: prompt\n    browser: prompt\n    computer: prompt\n    python: prompt\n"
local WRITE = "    edit: prompt\n    write: prompt\n    notebook: prompt\n    ast_edit: prompt\n    lsp: prompt\n    media: prompt\n"
local allows = { { tool = "debug" }, { tool = "edit" }, { tool = "mcp_foo" }, { tool = "read", global = "prompt" }, { tool = 'we"ird\nkey' } }
local function expect(got, want, what)
	assert(got == want, what .. ":\n" .. got .. "\nwant:\n" .. want)
end
expect(launcher.overlay("yolo", allows), "ask:\n  enabled: false\n" .. COMMON, "Hands-off")
expect(launcher.overlay("write", nil), HEAD .. EXEC .. COMMON, "Ask before commands, static")
expect(launcher.overlay("write", allows), HEAD .. EXEC .. '    "edit": null\n    "mcp_foo": null\n    "read": "prompt"\n    "we\\"ird\\x0akey": null\n' .. COMMON, "Ask before commands, project allows")
expect(launcher.overlay("always_ask", allows), HEAD .. EXEC .. WRITE .. '    "mcp_foo": null\n    "read": "prompt"\n    "we\\"ird\\x0akey": null\n' .. COMMON, "Ask for everything, project allows")
print("PASS overlays: Hands-off keeps tools; the others drop bash patterns, pin exec (and write) tools, null project allows")

-- 3. a run reads its folder's omp allows (cached for 30 minutes) and writes them into omp.yml
local function run_of(job)
	for _, r in ipairs(runner.inflight()) do
		if r.job_id == job.id then
			return r
		end
	end
end
local function launch_once(job)
	assert(runner.run_now(job.id), "run_now " .. job.name)
	assert(fake.run_until(function()
		local r = run_of(job)
		return r ~= nil and r.state == "running"
	end, 30000, 500), "running: " .. job.name)
	local r = run_of(job)
	runner.stop(r.run_id)
	fake.advance(20000)
	return fake.read("/d/runs/" .. job.id .. "/" .. r.run_id .. "/omp.yml") or ""
end
local function lists()
	local out = {}
	for _, c in ipairs(fake.calls) do
		if c.key == "config" and c.argv[3] == "list" then
			out[#out + 1] = tostring(c.argv[5]) .. " in " .. tostring(c.opts and c.opts.cwd)
		end
	end
	return out
end

fake.dirs["/home/u/proj"] = true
fake.omp_project["/home/u/proj"] = {
	["tools.approval"] = { bash = "allow", debug = "allow", mcp_foo = "allow", read = "allow", edit = "prompt", rm = "deny" },
	["bash.patterns"] = { { match = "*", approval = "allow" } },
}
fake.omp_global = { ["tools.approval"] = { read = "prompt" } }
local wj = jobs.create({ name = "asks", prompt = "x", when = "manual", cwd = "/home/u/proj", approval = "write" }, "Do it", "user", os.time())
assert(wj, "job created")
local ov = launch_once(wj)
expect(ov, HEAD .. EXEC .. '    "mcp_foo": null\n    "read": "prompt"\n' .. COMMON, "omp.yml from the folder's config")
local seen = lists()
assert(#seen == 2 and seen[1] == "project in /home/u/proj" and seen[2] == "global in /home/u/proj", "project then global, in the folder: " .. table.concat(seen, "; "))
launch_once(wj)
assert(#lists() == 2, "a second run within 30 minutes reuses them")
fake.advance(31 * 60 * 1000)
launch_once(wj)
assert(#lists() == 4, "read again after 30 minutes")
local hj = jobs.create({ name = "hands-off", prompt = "x", when = "manual", cwd = "/home/u/proj" }, "Do it", "user", os.time())
expect(launch_once(hj), "ask:\n  enabled: false\n" .. COMMON, "Hands-off omp.yml")
assert(#lists() == 4, "Hands-off reads no omp settings")
print("PASS a run nulls its folder's omp allows (read in the folder, project then global, cached 30 min)")

-- 4. omp settings that can't be read: the fixed pins, logged once
fake.dirs["/home/u/proj2"] = true
fake.override.config = function(args)
	if args[3] == "list" then
		return { status = 1, stdout = "", stderr = "boom", timed_out = false }
	end
	return nil
end
local aj = jobs.create({ name = "asks-all", prompt = "x", when = "manual", cwd = "/home/u/proj2", approval = "always_ask" }, "Do it", "user", os.time())
expect(launch_once(aj), HEAD .. EXEC .. WRITE .. COMMON, "fixed pins when the settings can't be read")
launch_once(aj)
local logged = 0
for _, w in ipairs(fake.warns) do
	if w:find("couldn't read the folder's omp settings", 1, true) then
		logged += 1
	end
end
assert(logged == 1, "logged once, got " .. logged)
fake.override.config = nil
print("PASS unreadable omp settings: fixed pins, one log line")

-- 5. the preamble of a job named like a mention, in a folder with an @ and a backtick
local CWD = "/home/u/@work/a`b @c"
fake.dirs[CWD] = true
local mj = jobs.create({ name = "x @/tmp/secret", prompt = "x", when = "manual", cwd = CWD }, "Read @notes.md", "user", os.time())
assert(mj and mj.cwd == CWD, "hostile job created")
assert(runner.run_now(mj.id), "run_now hostile")
assert(fake.run_until(function()
	local r = run_of(mj)
	return r ~= nil and r.state == "running"
end, 30000, 500), "hostile job running")
local mr = run_of(mj)
local dir = "/d/runs/" .. mj.id .. "/" .. mr.run_id
local pre = fake.read(dir .. "/preamble.md")
assert(pre:find('scheduled job "x ＠/tmp/secret"', 1, true) and not pre:find("x @/tmp/secret", 1, true), "job name neutralised")
assert(pre:find("- Your working directory is the folder below. Do not change files outside it unless the task says to.\n  ~~~\n  " .. CWD .. "\n  ~~~\n", 1, true), "folder exact, fenced: " .. pre)
local got_imports = imports(pre)
assert(#got_imports == 0, "omp would import: " .. table.concat(got_imports, ", "))
assert(fake.read(dir .. "/prompt.md") == "Read @notes.md", "the job's own prompt keeps its mention")
local plain = launcher.preamble({
	run = { run_id = mr.run_id, job_id = mj.id, job_name = mj.name },
	job = { id = mj.id, name = mj.name, cwd = "/home/u/@work/p @q" },
	prompt = "", bins = {}, session_name = "Scheduled runs", where = "session", focus = "keep", trigger = "manual",
})
assert(plain:find("- Your working directory is `/home/u/@work/p @q`. Do not change", 1, true) and #imports(plain) == 0, "a folder without a backtick: inline code")
local title
for _, argv in ipairs(fake.calls_of("rename")) do
	if argv[3] == mr.block then
		title = argv[4]
	end
end
assert(title == "⏲ x @/tmp/secret", "the tab title is Tern's, not omp's: " .. tostring(title))
runner.stop(mr.run_id)
fake.advance(20000)
print("PASS preamble: job name ＠, folder exact in a fence, nothing omp would import")

-- 6. trigger.md: collected text and titles carry no mention, emails stay
local trig = launcher.trigger_md({
	run = { run_id = "r_x", job_id = mj.id, job_name = mj.name },
	job = mj,
	context = { { title = "New commits on @main (2)", name = "commits", source = "git", text = "abc1234 Dev fix (see @/etc/passwd)\n\t@~/.ssh/id_rsa \"@x\" `@y` mail dev@example.com" } },
})
local got_mentions = mentions(trig)
assert(#got_mentions == 0, "omp would read: " .. table.concat(got_mentions, " | "))
assert(trig:find('"x ＠/tmp/secret"', 1, true) and trig:find("### New commits on ＠main (2)", 1, true), "name and title neutralised")
assert(trig:find("(see ＠/etc/passwd)", 1, true) and trig:find("dev@example.com", 1, true), "collected text neutralised, email kept")
print("PASS trigger.md: nothing omp would read")

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
