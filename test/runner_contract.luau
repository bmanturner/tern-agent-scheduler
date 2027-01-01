-- The contract snapshot and the 0.12.3 data fixture. Part 1 prints every public or persisted identifier (plugin
-- and block ids, manager args, commands and keys, the widget, Carly exports, intent kinds, script_create fields and
-- reply keys, the run-pane and reopen patterns, data file names): any golden diff there means a contract changed.
-- Part 2 loads test/fixtures/data-0.12.3 (a data folder in 0.12.3's formats) and checks that nothing is lost,
-- that load → save → load is stable, that the old ck1 pin still approves and that the broken job is kept raw.
-- test/run.ts provides `__fixtures` (test/fixtures/**) and `__src` (lib sources and plugin.toml).
local commands, carly, host_widget = __mods.commands, __mods.carly, __mods.host_widget
local const, ids, jobs, ledger, cond_eval = __mods.const, __mods.ids, __mods.jobs, __mods.ledger, __mods.cond_eval
local runner, tern_state = __mods.runner, __mods.tern_state

local function sorted_keys(t)
	local out = {}
	for k in pairs(t) do
		table.insert(out, tostring(k))
	end
	table.sort(out)
	return out
end
local function count(t)
	local n = 0
	for _ in pairs(t) do
		n += 1
	end
	return n
end
-- Canonical text of a decoded value: sorted keys, exact numbers, any empty table as {}.
local function canon(v)
	local tv = type(v)
	if tv == "table" then
		local n = #v
		if n > 0 and count(v) == n then
			local parts = {}
			for i = 1, n do
				parts[i] = canon(v[i])
			end
			return "[" .. table.concat(parts, ",") .. "]"
		end
		local parts = {}
		for _, k in ipairs(sorted_keys(v)) do
			table.insert(parts, string.format("%q:%s", k, canon(v[k])))
		end
		return "{" .. table.concat(parts, ",") .. "}"
	elseif tv == "number" then
		if v == math.floor(v) and math.abs(v) < 2 ^ 53 then
			return string.format("%.0f", v)
		end
		return string.format("%.17g", v)
	elseif tv == "string" then
		return string.format("%q", v)
	end
	return tostring(v)
end
-- What `a` (as saved) lost or changed in `b` (as loaded), and what `b` added.
local function diff_text(a, b)
	local lost, changed, added = {}, {}, {}
	for _, k in ipairs(sorted_keys(a)) do
		if b[k] == nil then
			table.insert(lost, k)
		elseif canon(a[k]) ~= canon(b[k]) then
			table.insert(changed, k)
		end
	end
	for _, k in ipairs(sorted_keys(b)) do
		if a[k] == nil then
			table.insert(added, k)
		end
	end
	local parts = {}
	if #lost > 0 then
		table.insert(parts, "lost " .. table.concat(lost, ", "))
	end
	if #changed > 0 then
		table.insert(parts, "changed " .. table.concat(changed, ", "))
	end
	if #added > 0 then
		table.insert(parts, "added " .. table.concat(added, ", "))
	end
	return if #parts == 0 then "nothing lost" else table.concat(parts, "; ")
end

-- ========== 1. contract snapshot ==========

-- plugin and block ids (plugin.toml), and the kind Tern restores manager panes by
local toml = __src["plugin.toml"]
local plugin_id = (toml:match("^(.-)\n%[") or toml):match('id = "([^"]+)"')
assert(plugin_id == const.PLUGIN_ID and plugin_id == tern.plugin.id, "plugin id: " .. tostring(plugin_id))
print("plugin " .. plugin_id)
for block in toml:gmatch('%[%[blocks%]%][^%[]-\nid = "([^"]+)"') do
	print("block " .. block .. " kind " .. plugin_id .. "." .. block)
end
assert(const.MANAGER_KIND == plugin_id .. ".manager", "manager kind: " .. const.MANAGER_KIND)

-- palette commands, the Files button, and the manager args they open
local defs, order = {}, {}
tern.command = function(def)
	defs[def.id] = def
	table.insert(order, def.id)
end
local buttons = {}
tern.files = { button = function(def) buttons[def.id] = def end }
commands.register()

local opened = {}
local current_sel = nil
local function window(cwd)
	return {
		hosts = { current = function(_self) return { kind = "local" } end },
		session = {
			focused = function(_self) return 5 end,
			pane = function(_self, _pane) return { cwd = cwd } end,
			resolve = function(_self, _id) return nil end,
			selection = function(_self, _pane, _opts) return current_sel end,
		},
		new_block = function(_self, kind, args, how)
			table.insert(opened, { kind = kind, args = args, how = how })
			return 1
		end,
		toast = function() end,
		window_key = function() return "" end,
	}
end
local function shape(args)
	local names = { nil, "cwd", "prompt" }
	local out = { string.format("%q", tostring(args[1])) }
	for i = 2, #args do
		table.insert(out, names[i] or "?")
	end
	return "{" .. table.concat(out, ", ") .. "}"
end
for _, s in { '{"list"}', '{"list", cwd}', '{"settings", cwd}', '{"new", cwd, prompt}', '{"edit", cwd, job_id, changes_json}', '{"job", cwd, job_id}' } do
	print("manager args " .. s)
end
local function opens(label, fn)
	local n = #opened
	fn()
	assert(#opened == n + 1, label .. " opens a manager")
	local o = opened[n + 1]
	assert(o.kind == const.MANAGER_KIND, label .. " kind: " .. tostring(o.kind))
	print("opens " .. shape(o.args) .. " from " .. label)
end
opens("open-manager", function() defs["open-manager"].run(window("/home/u/proj")) end)
opens("settings", function() defs["settings"].run(window("/home/u/proj")) end)
opens("new-job", function() defs["new-job"].run(window("/home/u/proj")) end)
current_sel = { pane = 5, kind = "terminal", text = "Fix the flaky test" }
opens("new-job-from-selection", function() defs["new-job-from-selection"].run(window("/home/u/proj")) end)
current_sel = nil
opens("files button new-job", function()
	buttons["new-job"].run({ root = "/home/u/proj", host = "", selection = {}, tab = "files" }, window("/x"))
end)

table.sort(order)
for _, id in order do
	local keys = defs[id].keys
	print("command " .. id .. (if keys then " keys " .. table.concat(keys, " ") else ""))
end
for _, id in sorted_keys(buttons) do
	print("files button " .. id)
end
-- action names the plugin itself refers to (widget, status segment) must be registered commands
local actions = {}
for _, name in sorted_keys(__src) do
	for id in __src[name]:gmatch("plugin%.tern%-agent%-scheduler%.([%w%-]+)") do
		actions[id] = true
	end
end
for _, id in sorted_keys(actions) do
	print("action plugin." .. plugin_id .. "." .. id .. (if defs[id] then "" else " (not a command)"))
end

-- the widget-bar widget
local widgets = {}
tern.chrome = { widget = function(id, _spec) table.insert(widgets, id) end }
assert(host_widget.register(), "host widget registered")
for _, id in widgets do
	print("widget " .. plugin_id .. "/" .. id)
end
tern.chrome = nil -- the runner below runs without a widget bar, like the other runner tests
host_widget.reset()

-- Carly exports and their sigs
local exports = {}
tern.carly = {
	export = function(name, spec, _fn) exports[name] = spec.sig end,
	context = function(_fn) end,
}
carly.register()
for _, name in sorted_keys(exports) do
	print("carly " .. name .. " " .. tostring(exports[name]))
end

-- intent kinds, script_create fields and only_when keys
for _, k in sorted_keys(const.INTENT_KINDS) do
	print("intent " .. k)
end
local field_block = __src.intents:match("\nlocal SCRIPT_FIELDS[^\n]*\n(.-)\n}")
assert(field_block, "SCRIPT_FIELDS found in lib/intents.luau")
local fields = {}
for f in field_block:gmatch("([%w_]+) = true") do
	table.insert(fields, f)
end
table.sort(fields)
print("script_create fields " .. table.concat(fields, " "))
local ow_block = __src.conditions:match("\nlocal FIELD_KEYS = {(.-)}")
assert(ow_block, "FIELD_KEYS found in lib/conditions.luau")
local ow_keys = {}
for k in ow_block:gmatch('"([%w_]+)"') do
	table.insert(ow_keys, k)
end
table.sort(ow_keys)
print("script_create only_when " .. table.concat(ow_keys, " "))
local runs_block = __src.intents:match("\nlocal RUNS_FIELDS[^\n]*\n(.-)\n}")
assert(runs_block, "RUNS_FIELDS found in lib/intents.luau")
local runs_fields = {}
for f in runs_block:gmatch("([%w_]+) = true") do
	table.insert(runs_fields, f)
end
table.sort(runs_fields)
print("script_runs fields " .. table.concat(runs_fields, " "))
-- the 0.21.0 kinds' field tables, as the source spells them; script_info must answer the same (below)
local source_fields = { script_create = fields, script_runs = runs_fields }
for _, pair in { { "script_list", "LIST_FIELDS" }, { "script_pause", "PAUSE_FIELDS" }, { "script_resume", "RESUME_FIELDS" }, { "script_run_now", "RUN_NOW_FIELDS" }, { "script_info", "INFO_FIELDS" } } do
	local block = __src.intents:match("\nlocal " .. pair[2] .. "[^\n]*\n(.-)\n}")
	assert(block, pair[2] .. " found in lib/intents.luau")
	local list = {}
	for f in block:gmatch("([%w_]+) = true") do
		table.insert(list, f)
	end
	table.sort(list)
	source_fields[pair[1]] = list
	print(pair[1] .. " fields " .. table.concat(list, " "))
end

-- the run-pane marker and the reopen session pattern
local MARKER = __src.tern_state:match('\nlocal MARKER = "([^"]+)"')
local SESSION_PAT = __src.reopen:match('\nlocal SESSION_PAT = "([^"]+)"')
assert(MARKER and SESSION_PAT, "MARKER and SESSION_PAT found")
print("run-pane marker " .. MARKER)
print("reopen session pattern " .. SESSION_PAT)

-- id formats
local jid = ids.job_id(function() return false end)
assert(jid:match("^j_[a-z0-9]+$") and #jid == 10, "job id: " .. jid)
print("job id j_ + 8 of [a-z0-9]")
print("run id " .. ids.run_id("j_abcdefgh", 1791961200))
local mid = ids.manual_run_id("j_abcdefgh", 1791961200)
assert(mid:match("^r_abcdefgh_1791961200_[a-z0-9]+$") and #mid == #"r_abcdefgh_1791961200_" + 4, "manual run id: " .. mid)
print("manual run id r_abcdefgh_1791961200_ + 4 of [a-z0-9]")

-- ========== 2. the 0.12.3 data folder ==========

tern.plugin.data = "/f" -- its own folder, so the runner below starts empty
fake.dirs["/f"] = true
fake.dirs["/home/u/proj"] = true
local FIX = "data-0.12.3/"
local raw = {}
for _, path in sorted_keys(__fixtures) do
	if path:sub(1, #FIX) == FIX then
		local rel = path:sub(#FIX + 1)
		raw[rel] = __fixtures[path]
		fake.write("/f/" .. rel, __fixtures[path])
	end
end
print("fixture files " .. table.concat(sorted_keys(raw), " "))
local fx_jobs = tern.json.decode(raw["jobs.json"])
local fx_state = tern.json.decode(raw["state.json"])
local fx_settings = tern.json.decode(raw["settings.json"])
local fx_runs = {}
for line in raw["ledger/j_nightly1.jsonl"]:gmatch("[^\n]+") do
	table.insert(fx_runs, tern.json.decode(line))
end
assert(fx_jobs.format == 1 and fx_state.format == 1 and fx_settings.format == 1, "format 1")

local NOW = fake.chicago(2026, 10, 14, 9, 0, 0) -- Wednesday, while the manual Nightly tests run is going
fake.set_wall(NOW)
print("load: " .. jobs.load(NOW))

-- every job, its state, the settings, every run and every prompt
local invalid = {}
for _, b in jobs.invalid() do
	invalid[b.id] = b
end
local function label(j)
	if j.enabled == false then
		return "paused"
	elseif j.schedule.kind == "manual" then
		return "manual only"
	end
	return "active"
end
for _, fj in fx_jobs.jobs do
	local j = jobs.get(fj.id)
	if j ~= nil then
		local sched = j.schedule.kind .. (if j.schedule.expr ~= "" then " " .. j.schedule.expr else "")
		print(string.format("job %s (%s): %s, %s, approval %s, quiet_ok %s, %d keys, %s", fj.name, fj.id, label(j),
			sched, tostring(j.approval), tostring(j.quiet_ok), count(fj), diff_text(fj, j)))
	elseif invalid[fj.id] ~= nil then
		print(string.format("job %s (%s): needs fixing: %s", fj.name, fj.id, invalid[fj.id].error))
	else
		print(string.format("job %s (%s): missing", fj.name, fj.id))
	end
end
for _, id in sorted_keys(fx_state.jobs) do
	if jobs.get(id) ~= nil then
		print(string.format("state %s: %d keys, %s", id, count(fx_state.jobs[id]), diff_text(fx_state.jobs[id], jobs.state(id))))
	end
end
print("settings: " .. count(fx_settings) .. " keys, " .. diff_text(fx_settings, jobs.settings()))
assert(canon(jobs.inflight()) == canon(fx_state.inflight), "in-flight list kept")
for _, r in ledger.load_inflight(jobs.inflight()) do
	print(string.format("in flight %s: %s, %s", r.run_id, r.state, r.trigger))
end
local states, quiet, kept = {}, 0, 0
for _, fr in fx_runs do
	local r = ledger.get(fr.run_id)
	assert(r ~= nil, "run kept: " .. fr.run_id)
	assert(canon(r) == canon(fr), "run unchanged: " .. fr.run_id .. " " .. diff_text(fr, r))
	kept += 1
	states[r.state] = (states[r.state] or 0) + 1
	if r.outcome_flag == "quiet" then
		quiet += 1
	end
end
assert(#ledger.recent("j_nightly1", 100) == kept, "recent lists every run")
local state_parts = {}
for _, s in sorted_keys(states) do
	table.insert(state_parts, s .. " " .. states[s])
end
print(string.format("ledger j_nightly1: %d runs kept (%s; quiet %d)", kept, table.concat(state_parts, ", "), quiet))
local prompts = 0
for _, fj in fx_jobs.jobs do
	assert(jobs.prompt(fj.id) == raw["prompts/" .. fj.id .. ".md"], "prompt kept: " .. fj.id)
	prompts += 1
end
print("prompts: " .. prompts .. " kept")
local fx_pin = fx_jobs.jobs[4].conditions[1].ack
local pin = jobs.get("j_scriptg1").conditions[1].ack
print("pin Script gated: " .. pin .. (if pin == fx_pin then " kept" else " changed"))

-- load → save → load
local function model()
	local m = { jobs = {}, state = {}, prompts = {}, ledger = {}, invalid = jobs.invalid(), inflight = jobs.inflight(), settings = jobs.settings() }
	for _, j in jobs.list() do
		m.jobs[j.id] = j
		m.state[j.id] = jobs.state(j.id)
		m.prompts[j.id] = jobs.prompt(j.id)
	end
	for _, b in m.invalid do
		m.prompts[b.id] = jobs.prompt(b.id)
	end
	for line in tern.fs.read("/f/ledger/j_nightly1.jsonl"):gmatch("[^\n]+") do
		table.insert(m.ledger, tern.json.decode(line))
	end
	return m
end
local first = tern.sha256(canon(model())):sub(1, 16)
assert(jobs.pause("j_weekly01", "user"), "jobs.json and state.json saved") -- already paused: changes nothing
assert(jobs.set_settings({ last_looked = jobs.settings().last_looked }), "settings.json saved")
assert(ledger.save(ledger.get("r_nightly1_1791986100_k3v9")), "ledger saved")
local saved_jobs = tern.json.decode(tern.fs.read("/f/jobs.json"))
local saved_state = tern.json.decode(tern.fs.read("/f/state.json"))
local saved_settings = tern.json.decode(tern.fs.read("/f/settings.json"))
print("saved jobs.json: " .. (if canon(saved_jobs) == canon(fx_jobs) then "as 0.12.3 wrote it" else diff_text(fx_jobs, saved_jobs)))
saved_state.saved_at, fx_state.saved_at = nil, nil
print("saved state.json: " .. (if canon(saved_state) == canon(fx_state) then "as 0.12.3 wrote it, apart from saved_at" else diff_text(fx_state, saved_state)))
print("saved settings.json: " .. (if canon(saved_settings) == canon(fx_settings) then "as 0.12.3 wrote it" else diff_text(fx_settings, saved_settings)))
local saved_runs = {}
for line in tern.fs.read("/f/ledger/j_nightly1.jsonl"):gmatch("[^\n]+") do
	table.insert(saved_runs, tern.json.decode(line))
end
print("saved ledger: " .. (if canon(saved_runs) == canon(fx_runs) then "as 0.12.3 wrote it" else "changed"))
local broken_raw = nil
for _, e in saved_jobs.jobs do
	if e.id == "j_broken01" then
		broken_raw = e
	end
end
print("Broken job kept raw: " .. tostring(broken_raw ~= nil and canon(broken_raw) == canon(fx_jobs.jobs[5])))
print("Broken job state kept: " .. tostring(canon(saved_state.jobs.j_broken01) == canon(fx_state.jobs.j_broken01)))
print("load: " .. jobs.load(NOW))
local second = tern.sha256(canon(model())):sub(1, 16)
print("load → save → load: " .. (if first == second then "stable" else "changed") .. ", digest " .. first .. (if first == second then "" else " then " .. second))
print("pin Script gated after saving: " .. jobs.get("j_scriptg1").conditions[1].ack)

-- the old ck1 pin still approves its unchanged script, and refuses a changed one
local SCRIPT = '#!/bin/sh\n# Run only when the deploy queue has work.\n[ -s "$HOME/.deploy-queue" ] || { echo "REASON: queue empty"; exit 1; }\necho "REASON: queue has work"\n'
local script_text = SCRIPT
fake.override.sh = function(argv)
	if argv[2] == "-c" and argv[4] == "sh" then
		return { status = 0, stdout = script_text, stderr = "", timed_out = false }
	end
	return nil
end
local gate_runs = 0
fake.override["gate.sh"] = function(_argv)
	gate_runs += 1
	return { status = 0, stdout = "REASON: queue has work\n", stderr = "", timed_out = false }
end
local function check_now()
	local verdict = nil
	cond_eval.evaluate(jobs.get("j_scriptg1"), { now = NOW, trigger = "manual", dry = true }, function(v)
		verdict = v
	end)
	fake.advance(1000)
	assert(verdict ~= nil, "check finished")
	local r = verdict.results[1]
	return string.format("%s, %s%s", r.result, r.text, if verdict.error_code then " (" .. verdict.error_code .. ")" else "")
end
print("ck1 pin, unchanged script: " .. check_now())
script_text = SCRIPT .. "deploy --force\n"
print("ck1 pin, changed script: " .. check_now())
print("check ran " .. gate_runs .. " time")
fake.override.sh = nil
fake.override["gate.sh"] = nil

-- ========== 3. script_create's reply and the data a run writes ==========

tern.plugin.data = "/d"
runner.load()
fake.advance(1000)

-- intent files a 0.12.3 window left behind: only script_create files apply now, so each is removed unapplied and
-- every kind is logged once
local FX_INTENTS = "intents-0.12.3/"
local fx_intents = {}
for _, path in sorted_keys(__fixtures) do
	if path:sub(1, #FX_INTENTS) == FX_INTENTS then
		table.insert(fx_intents, path:sub(#FX_INTENTS + 1))
		fake.write("/d/intents/" .. path:sub(#FX_INTENTS + 1), __fixtures[path])
	end
end
local jobs_before, warns_before = #jobs.list(), #fake.warns
local new_before, focus_before = #fake.calls_of("new"), #fake.calls_of("focus")
fake.advance(2500)
assert(#tern.fs.list("/d/intents") == 0, "0.12.3 intent files removed")
assert(#jobs.list() == jobs_before and jobs.settings().paused_all ~= true, "0.12.3 intents changed nothing")
assert(fake.reply("oldcarly0001") == nil and fake.reply("oldcheck0001") == nil, "no replies for them")
assert(#fake.calls_of("new") == new_before and #fake.calls_of("focus") == focus_before, "no run launched, nothing focused")
local dropped = {}
for i = warns_before + 1, #fake.warns do
	if fake.warns[i]:match("^intents: dropping .+ request files; only .+ are accepted$") then
		assert(dropped[fake.warns[i]] == nil, "logged once: " .. fake.warns[i])
		dropped[fake.warns[i]] = true
	end
end
print("0.12.3 intent files dropped " .. #fx_intents)
for _, line in sorted_keys(dropped) do
	print("0.12.3 intent log " .. line)
end

local function request(n, payload)
	fake.intent(string.format("%d000-contract-%d", os.time(), n), payload)
	fake.advance(2500)
end
request(1, {
	format = 1, kind = "script_create", reply = "contract0001", source = "contract", expires = os.time() + 60,
	name = "nightly-ci", prompt = "Run the test suite and summarise any failures.", when = "weekdays 2am",
	folder = "~/proj", role = "@default", quiet_ok = true, only_when = { max_runs = 5, per = "day" },
})
local ok_reply = fake.reply("contract0001")
assert(ok_reply and ok_reply.ok == true, "script_create ok: " .. tern.json.encode(ok_reply))
print("script_create reply " .. table.concat(sorted_keys(ok_reply), " "))
request(2, { format = 1, kind = "script_create", reply = "contract0002", prompt = "p", when = "daily 09:00", folder = "~/proj", cwd = "~/proj" })
local bad_reply = fake.reply("contract0002")
assert(bad_reply and bad_reply.ok == false, "unknown field refused")
print("script_create error reply " .. table.concat(sorted_keys(bad_reply), " ") .. ": " .. tostring(bad_reply.error))

local mine = jobs.create({ name = "contract-run", prompt = "x", when = "manual", cwd = "/home/u/proj" }, "Say hello.", "user", os.time())
assert(mine, "job created")
assert(runner.handlers().run_now(mine.id, nil), "run_now accepted")
assert(fake.run_until(function() return #fake.calls_of("new") >= 1 end, 60000, 1000), "run launched")
fake.advance(3000)
local run = runner.inflight()[1]
assert(run ~= nil, "run in flight")
local _, block = fake.block_for_run(run.run_id)
print("run-pane marker finds the run: " .. tostring(tern_state.marker(block) == run.job_id .. "/" .. run.run_id))
local argv = fake.calls_of("new")[1]
local session_dir = nil
for i, a in argv do
	if a == "--session-dir" then
		session_dir = argv[i + 1]
	end
end
local sj, sr = tostring(session_dir):match(SESSION_PAT)
if sj == nil then
	sj, sr = (tostring(session_dir) .. "/2026-10-14T14-00-05-000Z_x.jsonl"):match(SESSION_PAT)
end
print("reopen pattern finds the run's sessions: " .. tostring(sj == run.job_id and sr == run.run_id))

request(3, { format = 1, kind = "script_runs", reply = "contract0003", job_id = mine.id, limit = 5 })
local runs_reply = fake.reply("contract0003")
assert(runs_reply and runs_reply.ok == true and #runs_reply.runs == 1, "script_runs ok: " .. tern.json.encode(runs_reply))
print("script_runs reply " .. table.concat(sorted_keys(runs_reply), " "))
print("script_runs run " .. table.concat(sorted_keys(runs_reply.runs[1]), " "))
request(4, { format = 1, kind = "script_runs", reply = "contract0004", source = "contract", state = "running" })
local runs_bad = fake.reply("contract0004")
assert(runs_bad and runs_bad.ok == false, "unknown field refused")
print("script_runs error reply " .. table.concat(sorted_keys(runs_bad), " ") .. ": " .. tostring(runs_bad.error))

-- the 0.21.0 kinds: their replies' keys, acting on the job request 1's source made
local made = ok_reply.job_id
request(5, { format = 1, kind = "script_list", reply = "contract0005", source = "contract" })
local list_reply = fake.reply("contract0005")
assert(list_reply and list_reply.ok == true and #list_reply.jobs == 1 and list_reply.jobs[1].job_id == made, "script_list ok: " .. tern.json.encode(list_reply))
print("script_list reply " .. table.concat(sorted_keys(list_reply), " "))
print("script_list job " .. table.concat(sorted_keys(list_reply.jobs[1]), " "))
request(6, { format = 1, kind = "script_pause", reply = "contract0006", source = "contract" })
local pause_reply = fake.reply("contract0006")
assert(pause_reply and pause_reply.ok == true and pause_reply.paused[1] == made, "script_pause ok: " .. tern.json.encode(pause_reply))
print("script_pause reply " .. table.concat(sorted_keys(pause_reply), " "))
request(7, { format = 1, kind = "script_list", reply = "contract0007", job_id = made })
print("script_list paused job " .. table.concat(sorted_keys(fake.reply("contract0007").jobs[1]), " "))
request(8, { format = 1, kind = "script_resume", reply = "contract0008", job_id = made, source = "contract" })
local resume_reply = fake.reply("contract0008")
assert(resume_reply and resume_reply.ok == true and resume_reply.resumed[1] == made, "script_resume ok: " .. tern.json.encode(resume_reply))
print("script_resume reply " .. table.concat(sorted_keys(resume_reply), " "))
request(9, { format = 1, kind = "script_run_now", reply = "contract0009", job_id = made, source = "contract" })
local run_reply = fake.reply("contract0009")
assert(run_reply and run_reply.ok == true and type(run_reply.run_id) == "string", "script_run_now ok: " .. tern.json.encode(run_reply))
print("script_run_now reply " .. table.concat(sorted_keys(run_reply), " "))
request(10, { format = 1, kind = "script_pause", reply = "contract0010", job_id = made })
local scope_reply = fake.reply("contract0010")
assert(scope_reply and scope_reply.ok == false, "another source's job refused")
print("script_pause error reply " .. table.concat(sorted_keys(scope_reply), " ") .. ": " .. (tostring(scope_reply.error):gsub("j_[a-z0-9]+", "j_<job>")))
request(11, { format = 1, kind = "script_info", reply = "contract0011" })
local info_reply = fake.reply("contract0011")
assert(info_reply and info_reply.ok == true, "script_info ok: " .. tern.json.encode(info_reply))
print("script_info reply " .. table.concat(sorted_keys(info_reply), " "))
print("script_info kinds " .. table.concat(info_reply.kinds, " "))
assert(table.concat(info_reply.kinds, " ") == table.concat(sorted_keys(const.INTENT_KINDS), " "), "script_info lists every kind")
for _, kind in info_reply.kinds do
	assert(table.concat(info_reply.fields[kind], " ") == table.concat(source_fields[kind], " "), "script_info's " .. kind .. " fields are the source's")
end
print("script_info fields: each kind's field table")

-- data file names (ids, times and scratch names replaced), then the kv keys
local function norm(rel)
	rel = rel:gsub("r_[a-z0-9]+_%d+_[a-z0-9]+", "r_<run>"):gsub("r_[a-z0-9]+_%d+", "r_<run>")
	rel = rel:gsub("j_[a-z0-9]+", "j_<job>")
	rel = rel:gsub("^replies/[a-z0-9]+%.json", "replies/<reply>.json")
	rel = rel:gsub("^intents/[^/]+%.json", "intents/<request>.json")
	rel = rel:gsub("^tmp/.+", "tmp/<scratch>")
	rel = rel:gsub("%.corrupt%-%d+", ".corrupt-<unix>")
	rel = rel:gsub("^trash/%d+%-", "trash/<unix>-")
	rel = rel:gsub("/session/[^/]+$", "/session/<omp session>")
	return rel
end
local names = {}
for path in pairs(fake.files) do
	if path:sub(1, 3) == "/d/" then
		names[norm(path:sub(4))] = true
	end
end
for dir in pairs(fake.dirs) do
	if dir:sub(1, 3) == "/d/" then
		local empty = true
		for path in pairs(fake.files) do
			if path:sub(1, #dir + 1) == dir .. "/" then
				empty = false
				break
			end
		end
		if empty then
			names[norm(dir:sub(4)) .. "/"] = true
		end
	end
end
for _, n in sorted_keys(names) do
	print("data " .. n)
end
for _, k in sorted_keys(fake.kv) do
	print("kv " .. k)
end

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
