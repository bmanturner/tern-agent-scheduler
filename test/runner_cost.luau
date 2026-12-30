-- A run's cost and facts from omp's whole session: assistant replies and model_usage side requests, in the session
-- file and its subagent transcripts (not changes.jsonl); later reads take only new bytes; a partial last line waits
-- for its end; a rewritten file is read again; a file over the old 1 MiB window is read whole, in bounded reads;
-- the ledger marks such costs cost_scope = "all"; facts freeze when the run ends.
local jobs, runner, ledger = __mods.jobs, __mods.runner, __mods.ledger
local session_tail, const = __mods.session_tail, __mods.const

fake.dirs["/home/u/proj"] = true
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))

local function near(a, b)
	return type(a) == "number" and math.abs(a - b) < 1e-9
end
-- where each `tail -c +N` read of `path` started
local function froms(path)
	local out = {}
	for _, argv in ipairs(fake.calls_of("tail")) do
		if argv[4] == path then
			table.insert(out, tonumber(string.match(argv[3], "^%+(%d+)$")))
		end
	end
	return out
end
local function read(r)
	local got = nil
	session_tail.read(r, nil, function(f)
		got = f
	end)
	fake.advance(0)
	return got
end
local decodes = 0
local real_decode = tern.json.decode
tern.json.decode = function(text)
	decodes += 1
	return real_decode(text)
end

-- 1. every cost entry counts: replies and side requests, in the session file and every subagent transcript
local dir = "/d/runs/j_cost0001/r_cost0001_1760000000"
local main = dir .. "/session/2026-10-12T10-00-05-000Z_sess0001.jsonl"
local stem = main:sub(1, -7)
fake.omp_session(main, {
	{ type = "title", title = "" },
	{ type = "session", id = "sess0001", cwd = "/home/u/proj" },
	{ type = "custom", customType = "committed-head", data = { systemPrompt = string.rep("x", 4000) } },
	fake.omp_usage("auto-parallel", 0.001),
	fake.omp_user("go"),
	fake.omp_reply(nil, 0.01, { { "c1", "bash", { command = "make test" } } }),
	fake.omp_result("c1", "bash", string.rep("log line\n", 500)),
	fake.omp_usage("title", 0.002),
	fake.omp_reply("All green.\nRESULT: tests pass", 0.02),
	fake.omp_usage("composer-prediction", 0.003),
})
fake.omp_subagent(main, "Explore.jsonl", {
	{ type = "session", id = "sub0001" },
	fake.omp_reply(nil, 0.5, { { "s1", "read", { path = "a.txt" } } }),
	fake.omp_result("s1", "read", string.rep("y", 5000)),
	fake.omp_reply("Found it.", 0.25),
	fake.omp_usage("task-completion-probe", 0.05),
})
fake.omp_subagent(main, "Explore.Deep.jsonl", { fake.omp_reply("Deeper.", 0.125) })
fake.omp_subagent(main, "changes.jsonl", { fake.omp_usage("not-a-transcript", 100) })
fake.write(stem .. "/Explore.md", "Found it.")
local r = session_tail.reader(dir)
local f = read(r)
assert(f ~= nil, "facts read")
assert(near(f.cost, 0.961), "cost: " .. tostring(f.cost))
assert(f.cost_scope == "all" and f.cost_approx == false, "whole scope, exact")
assert(f.summary == "tests pass" and f.completed_turn == true and f.requests == 2 and f.tools == 1 and f.tool == nil, "transcript facts")
assert(f.session_id == "sess0001" and f.session_file == main, "session file and id")
assert(decodes == 10, "decoded only replies, side requests and the session header, got " .. decodes)
print("PASS cost counts replies and side requests in the session and its subagent transcripts, not changes.jsonl")

-- 2. later reads take only the new bytes, starting just before where the last read ended
local size1 = #fake.read(main)
local starts = froms(main)
assert(#starts == 1 and starts[1] == 1, "the first read starts at the first byte")
fake.omp_append(main, { fake.omp_usage("recap", 0.004) })
fake.omp_append(stem .. "/Explore.jsonl", { fake.omp_reply("More.", 0.0625) })
local d0 = decodes
f = read(r)
starts = froms(main)
assert(#starts == 2 and starts[2] == size1 - const.SESSION_OVERLAP_BYTES + 1, "second read starts at " .. tostring(starts[2]) .. " of " .. size1)
assert(decodes - d0 == 2, "only the new lines decoded, got " .. (decodes - d0))
assert(near(f.cost, 1.0275), "cost with the new lines: " .. tostring(f.cost))
f = read(r)
assert(near(f.cost, 1.0275) and decodes - d0 == 2, "nothing new: same cost, nothing decoded")
print("PASS later reads take only the new bytes")

-- 3. a line omp is still writing counts once it ends
local line = fake.omp_line(fake.omp_usage("recap", 0.008))
fake.write(main, fake.read(main) .. line:sub(1, 20))
f = read(r)
assert(near(f.cost, 1.0275), "half a line isn't counted: " .. tostring(f.cost))
fake.write(main, fake.read(main) .. line:sub(21) .. "\n")
f = read(r)
assert(near(f.cost, 1.0355), "the finished line is: " .. tostring(f.cost))
print("PASS a partial last line is carried to the next read")

-- 4. a file omp rewrote (a migration, a repair) is read again from the start and never counted twice
fake.omp_session(main, {
	{ type = "session", id = "sess0001", cwd = "/home/u/proj" },
	fake.omp_reply(nil, 0.01, { { "c1", "bash", { command = "make test" } } }),
	fake.omp_result("c1", "bash", "ok"),
	fake.omp_reply("All green.\nRESULT: tests pass", 0.02),
})
f = read(r)
starts = froms(main)
assert(starts[#starts] == 1, "read again from the first byte")
assert(near(f.cost, 1.0175), "the rewritten session counted once: " .. tostring(f.cost))
assert(f.summary == "tests pass" and f.requests == 2 and f.tools == 1, "transcript rebuilt")
print("PASS a rewritten session file is read again from the start")

-- 5. a session larger than the old 1 MiB window is read whole; a long backlog takes several bounded reads
local dir2 = "/d/runs/j_cost0001/r_cost0001_1760000100"
local big = dir2 .. "/session/2026-10-12T10-01-45-000Z_sess0002.jsonl"
local entries = { { type = "session", id = "sess0002" }, fake.omp_reply(nil, 0.1, { { "b0", "read", { path = "big.log" } } }) }
for k = 1, 12 do
	table.insert(entries, fake.omp_result("b" .. (k - 1), "read", string.rep("z", 100000)))
	table.insert(entries, fake.omp_reply(nil, 0.001, { { "b" .. k, "read", { path = "big.log" } } }))
end
table.insert(entries, fake.omp_result("b12", "read", "end"))
table.insert(entries, fake.omp_reply("Read it all.\nRESULT: done", 0.2))
fake.omp_session(big, entries)
assert(#fake.read(big) > 1048576, "bigger than the old window")
f = read(session_tail.reader(dir2))
assert(near(f.cost, 0.312) and f.summary == "done" and f.tool == nil and f.tools == 13, "whole file: " .. tostring(f.cost))
assert(#froms(big) == 1, "one read when it fits")
local read_bytes = const.SESSION_READ_BYTES
const.SESSION_READ_BYTES = 65536
f = read(session_tail.reader(dir2))
const.SESSION_READ_BYTES = read_bytes
assert(near(f.cost, 0.312) and f.summary == "done" and f.tools == 13, "same facts in bounded reads: " .. tostring(f.cost))
assert(#froms(big) > 6, "bounded reads: " .. (#froms(big) - 1))
print("PASS a session over 1 MiB is read whole, in bounded reads")

-- 6. an unfinished line too long to hold is dropped up to its end, and the cost is marked approximate
local line_max = const.SESSION_LINE_MAX
const.SESSION_LINE_MAX = 50000
local dir3 = "/d/runs/j_cost0001/r_cost0001_1760000200"
local long_file = dir3 .. "/session/2026-10-12T10-03-25-000Z_sess0003.jsonl"
fake.omp_session(long_file, { { type = "session", id = "sess0003" }, fake.omp_reply("Working.", 0.01) })
local r3 = session_tail.reader(dir3)
local long = fake.omp_line(fake.omp_reply(string.rep("w", 60000), 0.5))
fake.write(long_file, fake.read(long_file) .. long:sub(1, 55000))
f = read(r3)
assert(near(f.cost, 0.01) and f.cost_approx == true, "dropped line: " .. tostring(f.cost) .. " " .. tostring(f.cost_approx))
fake.write(long_file, fake.read(long_file) .. long:sub(55001) .. "\n" .. fake.omp_line(fake.omp_reply("RESULT: done", 0.02)) .. "\n")
f = read(r3)
const.SESSION_LINE_MAX = line_max
assert(near(f.cost, 0.03) and f.cost_approx == true and f.summary == "done", "lines after it count: " .. tostring(f.cost))
print("PASS an unfinished line too long to hold is dropped and the cost marked approximate")
tern.json.decode = real_decode

-- ---------- through the runner ----------
runner.load()
fake.advance(1000)

local seq = 0
local function send(block, state, last_message)
	seq += 1
	fake.intent(string.format("%013d-testwin01-%04d", 1760000000000 + seq, seq), {
		format = 1, kind = "obs", block = block, state = state, last_message = last_message, seen_at = os.time(),
	})
end
local function hold(block, state, last_message, secs)
	local spent = 0
	while spent < secs do
		send(block, state, last_message)
		fake.advance(3000)
		spent += 3
	end
end
local opening = nil -- what the next run's session file starts with
local sess = nil
fake.hooks.new = function(info)
	if opening ~= nil and info.session_dir ~= nil then
		sess = info.session_dir .. "/2026-10-12T10-00-05-000Z_sess0009.jsonl"
		fake.omp_session(sess, opening)
		opening = nil
	end
end

-- 7. the ledger's cost is the whole session's, subagents included, marked cost_scope = "all"
opening = {
	{ type = "session", id = "sess0009", cwd = "/home/u/proj" },
	fake.omp_usage("auto-parallel", 0.001),
	fake.omp_user("go"),
	fake.omp_reply(nil, 0.01, { { "t1", "task", { assignment = "Look around." } } }),
}
local job = jobs.create({ name = "cost-job", prompt = "x", when = "manual", cwd = "/home/u/proj" }, "do it", "user", os.time())
local ok, why = runner.run_now(job.id)
assert(ok, "run_now: " .. tostring(why))
local run
assert(fake.run_until(function()
	run = runner.inflight()[1]
	return run ~= nil and run.state == "running"
end, 30000, 500), "run reached running")
assert(sess ~= nil, "session file written")
fake.omp_subagent(sess, "Scout.jsonl", { fake.omp_reply("Looked.", 0.3), fake.omp_usage("task-completion-probe", 0.02) })
hold(run.block, "working", "", 21)
local live = runner.live(run.run_id)
assert(live ~= nil and near(live.cost, 0.331), "live cost counts the subagent: " .. tostring(live and live.cost))
fake.omp_append(sess, {
	fake.omp_result("t1", "task", "Looked."),
	fake.omp_usage("title", 0.002),
	fake.omp_reply("Done.\nRESULT: all good", 0.02),
})
hold(run.block, "idle", "RESULT: all good", 9)
local rec = ledger.get(run.run_id)
assert(rec.state == "finished" and rec.summary == "all good", "finished: " .. tostring(rec.state) .. "/" .. tostring(rec.summary))
assert(near(rec.cost, 0.353) and rec.cost_scope == "all" and rec.cost_approx == false, "ledger cost: " .. tostring(rec.cost) .. " " .. tostring(rec.cost_scope))
print("PASS the ledger's cost is the whole session's, marked cost_scope all")

-- 8. facts freeze when the run ends: what omp writes afterwards (an idle recap, a resumed chat) never adds to it
local tails = #fake.calls_of("tail")
fake.omp_append(sess, { fake.omp_usage("recap", 0.004) })
fake.omp_append(sess:sub(1, -7) .. "/Scout.jsonl", { fake.omp_reply("Later.", 0.5) })
fake.advance(60000)
local after = ledger.get(run.run_id)
assert(near(after.cost, 0.353), "cost frozen: " .. tostring(after.cost))
assert(#fake.calls_of("tail") == tails, "no session reads after the run ended")
print("PASS facts freeze when the run ends")

assert(#fake.errors == 0, "no error logs: " .. table.concat(fake.errors, "; "))
print("PASS no errors")
