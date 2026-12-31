-- The AI check on omp's structured answer (`--output-schema`, omp 19.5.1 and newer): its argv and per-call overlay,
-- run and skip read from the yield event, cost summed over every agent loop, exit 4, garbage and a timeout blocking
-- as an unclear answer does, an older omp keeping the two-line text answer, and an untrusted project's check started
-- outside it (refused on an omp without --untrusted-project).
local jobs, runner, ledger, bins = __mods.jobs, __mods.runner, __mods.ledger, __mods.bins

fake.dirs["/home/u/proj"] = true
fake.write(fake.omp_bin, "binary")
fake.set_omp_version("19.9.1")
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 30)) -- Monday 10:00:30
runner.load()
fake.advance(1000)

local function jsonl(lines)
	local out = {}
	for _, l in ipairs(lines) do
		out[#out + 1] = if type(l) == "string" then l else tern.json.encode(l)
	end
	return table.concat(out, "\n") .. "\n"
end
-- One agent loop's end as omp 19.9.1 prints it: its own messages only, the assistant ones priced.
local function agent_end(first_role, cost)
	return {
		type = "agent_end",
		isTerminal = true,
		yielded = true,
		messages = {
			{ role = first_role, content = { { type = "text", text = "q" } } },
			{ role = "assistant", content = { { type = "toolCall", name = "yield" } }, usage = { cost = { total = cost } } },
			{ role = "toolResult", toolName = "yield", content = { { type = "text", text = "Result submitted." } } },
		},
	}
end
local function yield_end(data, text)
	return {
		type = "tool_execution_end",
		toolCallId = "toolu_2",
		toolName = "yield",
		result = { content = { { type = "text", text = text or "Result submitted." } }, details = { data = data, status = "success" } },
		isError = false,
	}
end
local GREP_END = {
	type = "tool_execution_end",
	toolCallId = "toolu_1",
	toolName = "grep",
	result = { content = { { type = "text", text = '*1|{"type":"agent_end"} "toolName":"yield"' } } },
	isError = false,
}

-- mode: answer (exit 0, a yield with `data`), exit4, garbage, empty, timeout, fail, text (an old omp's reply)
local omp = { mode = "answer", data = nil :: any, text = "", costs = { 0.001 } }
local argvs, overlays, prompts, spawn_cwds = {}, {}, {}, {}
fake.override.omp_print = function(argv, opts)
	table.insert(argvs, argv)
	table.insert(spawn_cwds, opts.cwd)
	local k = table.find(argv, "--config")
	table.insert(overlays, if k ~= nil then fake.read(argv[k + 1]) or "" else false)
	table.insert(prompts, fake.read(argv[#argv]:sub(2)) or "")
	local m = omp.mode
	if m == "timeout" then
		return { status = -1, stdout = "", stderr = "", timed_out = true }
	elseif m == "garbage" then
		return { status = 0, stdout = 'Error: not json\n{"type":"agent_end","messages":[\n', stderr = "", timed_out = false }
	elseif m == "empty" then
		return { status = 4, stdout = "", stderr = "Error: no result\n", timed_out = false }
	elseif m == "fail" then
		return { status = 1, stdout = "", stderr = "Error: no model matches @smol\n", timed_out = false }
	elseif m == "text" then
		return {
			status = 0,
			stdout = jsonl({
				{ type = "agent_start" },
				{
					type = "agent_end",
					messages = {
						{ role = "user", content = { { type = "text", text = "q" } } },
						{ role = "assistant", content = { { type = "text", text = omp.text } }, usage = { cost = { total = omp.costs[1] } } },
					},
				},
			}),
			stderr = "",
			timed_out = false,
		}
	end
	local events: { any } = { { type = "session", id = "s1" }, { type = "agent_start" }, { type = "message_update" }, GREP_END }
	for i, cost in ipairs(omp.costs) do
		if i == #omp.costs then
			if m == "exit4" then
				table.insert(events, yield_end('{"answer":"maybe","reason":"test"}', "Result recorded after 4 failed attempt(s), but it fails the schema: the run fails with a schema violation."))
			else
				table.insert(events, yield_end(omp.data))
			end
		end
		table.insert(events, agent_end(if i == 1 then "user" else "developer", cost))
	end
	return {
		status = if m == "exit4" then 4 else 0,
		stdout = jsonl(events),
		stderr = if m == "exit4" then "Error: schema_violation: answer: must be one of the allowed enum values\n" else "",
		timed_out = false,
	}
end

fake.hooks.new = function(info)
	if info.session_dir ~= nil then
		fake.write(info.session_dir .. "/2026-10-12T10-00-05-000Z_sess0001.jsonl", jsonl({
			{ type = "session", id = "sess0001", cwd = "/home/u/proj" },
			{ type = "message", message = { role = "assistant", content = { { type = "text", text = "Done.\nRESULT: ok" } }, usage = { cost = { total = 0.02 } } } },
		}))
	end
end

local function newest(job)
	return ledger.recent(job.id, 50)[1]
end
local function settle_until(pred, max)
	assert(fake.run_until(pred, max or 400000, 1000), "condition not reached")
end
local function no_tmp_leftovers()
	for p in pairs(fake.files) do
		assert(not p:find("/d/tmp/ask-", 1, true), "leftover AI check file " .. p)
	end
end
local QUESTION = "Are there open PRs to review?"
local function asker(name)
	return jobs.create({ name = name, prompt = "x", when = "manual", cwd = "/home/u/proj", only_when = { ask = { prompt = QUESTION } } }, "do it", "user", os.time())
end
local function run_to(job, state, max)
	assert(runner.run_now(job.id))
	settle_until(function()
		local r = newest(job)
		return r ~= nil and r.state == state
	end, max or 60000)
	return newest(job)
end
local function close(a, b)
	return math.abs((tonumber(a) or -1) - b) < 1e-9
end

-- 1. run: the structured argv, the fetch-off overlay, the yield prompt; the reason reaches trigger.md, cost summed
local rj = asker("runner")
omp.mode, omp.data, omp.costs = "answer", { answer = "run", reason = "two PRs\nare open " }, { 0.001, 0.0005 }
local launches = #fake.calls_of("new")
assert(runner.run_now(rj.id))
settle_until(function()
	return #fake.calls_of("new") == launches + 1
end, 60000)
local argv = argvs[#argvs]
local joined = fake.join(argv)
assert(argv[1] == fake.omp_bin and argv[2] == "-p", "omp -p: " .. joined)
assert(
	joined:find("--mode json --no-session --no-extensions --no-skills --no-rules --model @smol --approval-mode always-ask --no-tools --tools read,grep,glob --thinking off --max-time 55 --config /d/tmp/ask-", 1, true),
	"structured argv: " .. joined
)
local k = assert(table.find(argv, "--config"))
local nonce = argv[k + 1]:match("^/d/tmp/ask%-(%w+)%.yml$")
assert(nonce ~= nil and argv[#argv] == "@/d/tmp/ask-" .. nonce .. ".md", "overlay and prompt share the call's name: " .. joined)
assert(argv[k + 2] == "--output-schema", "schema after the overlay: " .. joined)
local schema = tern.json.decode(argv[k + 3])
assert(schema.type == "object" and schema.additionalProperties == false, "object schema")
assert(fake.join(schema.properties.answer.enum) == "run skip" and schema.properties.reason.type == "string", "answer run|skip, reason string")
assert(fake.join(schema.required) == "answer reason", "both required")
assert(overlays[#overlays] == "fetch:\n  enabled: false\n", "overlay turns URL reads off: " .. tostring(overlays[#overlays]))
local p1 = prompts[#prompts]
assert(p1:find("## The question\n\n" .. QUESTION .. "\n", 1, true), "prompt has the question")
assert(p1:find("End by calling yield with `answer` run or skip and `reason`, one short sentence.", 1, true) and not p1:find("ANSWER:", 1, true), "yield instructions, no text format")
local run1 = newest(rj)
local trig = fake.read("/d/runs/" .. rj.id .. "/" .. run1.run_id .. "/trigger.md")
assert(trig and trig:find("Why the AI said run", 1, true) and trig:find("two PRs are open", 1, true), "trigger.md carries the reason on one line")
assert(close(run1.cond_cost, 0.0015), "cond_cost sums every agent loop: " .. tostring(run1.cond_cost))
local omp_child = nil
for _, c in fake.children do
	if c.argv == argv then
		omp_child = c
	end
end
assert(omp_child ~= nil and omp_child.stdin_closed == true, "omp's stdin is closed, or omp -p waits for it")
no_tmp_leftovers()
print("PASS run => launches; --no-tools, fetch-off overlay, schema, yield prompt; cost of every loop")

-- 2. skip, reason from the yield data
local sj = asker("skipper")
omp.mode, omp.data, omp.costs = "answer", { answer = "skip", reason = "queue empty" }, { 0.002 }
local s = run_to(sj, "skipped")
assert(s.reason_code == "cond_ask" and s.reason == 'Skipped: the AI said skip: "queue empty".', "skip sentence: " .. tostring(s.reason))
assert(close(s.cond_cost, 0.002), "skip cost: " .. tostring(s.cond_cost))
print("PASS skip => skipped/cond_ask with the yielded reason")

-- 3. exit 4 (no answer that fits the schema): the rejected data is ignored, blocked as unclear, cost kept
local fj = asker("no-answer")
omp.mode, omp.costs = "exit4", { 0.003, 0.001 }
local f = run_to(fj, "blocked")
assert(f.reason_code == "cond_error" and f.reason == "Blocked: the AI didn't answer run or skip.", "exit 4 sentence: " .. tostring(f.reason))
assert(close(f.cond_cost, 0.004), "exit 4 still costs: " .. tostring(f.cond_cost))
print("PASS exit 4 => blocked: the AI didn't answer run or skip, cost kept")

-- 4. an answer outside run|skip, garbage output, an empty exit 4, a timeout; another exit fails as before
local mj = asker("odd-answer")
omp.mode, omp.data, omp.costs = "answer", { answer = "maybe", reason = "unsure" }, { 0.001 }
assert(run_to(mj, "blocked").reason == "Blocked: the AI didn't answer run or skip.", "odd answer")
local gj = asker("garbage")
omp.mode = "garbage"
local g = run_to(gj, "blocked")
assert(g.reason == "Blocked: the AI check's output couldn't be read.", "garbage sentence: " .. tostring(g.reason))
local ej = asker("empty")
omp.mode = "empty"
assert(run_to(ej, "blocked").reason == "Blocked: the AI didn't answer run or skip.", "empty exit 4")
local tj = asker("slow")
omp.mode = "timeout"
assert(run_to(tj, "blocked", 120000).reason == "Blocked: the AI check took longer than 60 s.", "timeout sentence")
local xj = asker("broken")
omp.mode = "fail"
local x = run_to(xj, "blocked")
assert(x.reason == "Blocked: the AI check failed (exit 1): Error: no model matches @smol.", "exit 1 sentence: " .. tostring(x.reason))
no_tmp_leftovers()
print("PASS odd answer, garbage, empty exit 4, timeout and exit 1 block as before")

-- 5. omp before 19.5.1: the text answer, no --no-tools, overlay or schema
fake.set_omp_version("19.5.0")
bins.invalidate()
local oj = asker("old-omp")
omp.mode, omp.text, omp.costs = "text", "Looking.\nANSWER: skip\nREASON: nothing new", { 0.002 }
local o = run_to(oj, "skipped")
local oargv = argvs[#argvs]
local ojoined = fake.join(oargv)
assert(ojoined:find("--approval-mode always-ask --tools read,grep,glob --thinking off --max-time 55 @/d/tmp/ask-", 1, true), "old argv: " .. ojoined)
assert(table.find(oargv, "--no-tools") == nil and table.find(oargv, "--config") == nil and table.find(oargv, "--output-schema") == nil, "no structured flags: " .. ojoined)
assert(prompts[#prompts]:find("ANSWER: run   (or ANSWER: skip)", 1, true), "text answer format")
assert(o.reason == 'Skipped: the AI said skip: "nothing new".' and close(o.cond_cost, 0.002), "old skip: " .. tostring(o.reason))
no_tmp_leftovers()
print("PASS omp 19.5.0 => the two-line text answer")

-- 6. untrusted project: omp 19.8.14 can't keep its config out, so no check; 19.9.1 starts in the data folder with --cwd
local uj = asker("untrusted")
jobs.get(uj.id).untrusted_project = true
fake.set_omp_version("19.8.14")
bins.invalidate()
local calls6 = #argvs
local u = run_to(uj, "blocked")
-- The launch gate refuses the run before its conditions are checked, so no model is asked.
assert(u.reason == "Blocked: needs omp 19.8.15 or later to ignore its folder's omp settings. Update omp.", "old omp sentence: " .. tostring(u.reason))
assert(#argvs == calls6, "no model call without --untrusted-project")
fake.set_omp_version("19.9.1")
bins.invalidate()
omp.mode, omp.data, omp.costs = "answer", { answer = "skip", reason = "nothing to do" }, { 0.001 }
assert(run_to(uj, "skipped").reason == 'Skipped: the AI said skip: "nothing to do".', "untrusted check answers")
local ujoined = fake.join(argvs[#argvs])
assert(ujoined:find("--no-rules --model @smol --approval-mode always-ask --untrusted-project --cwd /home/u/proj --no-tools --tools read,grep,glob", 1, true), "untrusted argv: " .. ujoined)
assert(spawn_cwds[#spawn_cwds] == "/d", "starts in the data folder: " .. tostring(spawn_cwds[#spawn_cwds]))
assert(spawn_cwds[#spawn_cwds - 1] == "/home/u/proj", "other checks start in the job folder")
no_tmp_leftovers()
print("PASS untrusted project => --untrusted-project --cwd from the data folder; refused on omp 19.8.14")
