-- test/fake_tern.luau : a global `tern` for the runner tests (prepended by test/run.ts to runner_*.luau).
-- In-memory fs / kv, a virtual clock (monotonic ms + wall seconds, both driven by fake.advance), a JSON codec
-- with tern semantics, and a scripted `tern.process.run` that models the tern CLI (ls/inspect/new/rename/focus/
-- close/capture, per-window sessions and `--window KEY`), omp, /bin/test, /usr/bin/tail and osascript. Every spawn
-- is recorded in fake.calls (`window`: the `--window` it carried, nil without one).
-- `os` here is the writable copy made by the test prelude; time and date are driven from the fake.
local fake_clock = __mods.fake -- America/Chicago fake (test/fake_chicago.luau)
__mods.cron.clock = fake_clock

local fake = {
	mono = 0, -- monotonic ms
	wall_ms = 0, -- wall clock, ms since the epoch
	seq = 0,
	events = {},
	files = {},
	dirs = { ["/"] = true, ["/d"] = true, ["/p"] = true },
	kv = {},
	calls = {},
	handlers = {},
	errors = {},
	warns = {},
	override = {}, -- key -> function(argv, opts) -> result | nil
	hooks = {}, -- hooks.new(info) after a successful `tern new`
	latency = 0,
	tern_bin = "/Applications/Tern.app/Contents/MacOS/tern",
	omp_bin = "/opt/homebrew/bin/omp",
	sessions = {},
	blocks = {},
	next_id = 18043157610500,
	roles_json = '{"key":"modelRoles","value":{"default":"anthropic/claude-opus-5-5:medium","smol":"anthropic/claude-haiku-5-5:low","tiny":"anthropic/claude-haiku-5-5","judge":"x/y"},"type":"record"}',
	profile_roles = {}, -- omp profile -> its `config get modelRoles` output (else roles_json)
}
fake.live_panes = {} -- pane ids (strings) reported by tern.pane.list()
-- Open windows' keys; the first is the "first window" commands without --window act on. Sessions carry `window`.
fake.windows = { "" }
-- What `tern --version` prints: the release the plugin is built and tested on (lib/const.luau TESTED_TERN).
fake.tern_version = "tern " .. __mods.const.TESTED_TERN .. " (test)\n"
fake.installed = {
	[fake.tern_bin] = fake.tern_version,
	[fake.omp_bin] = "omp/18.9.1\n",
}
fake.children = {} -- every child tern.process.spawn returned, oldest first
local next_pid = 1000

-- ---------- clock ----------
local real_time, real_date = os.time, os.date
local function step_to(t)
	fake.wall_ms += t - fake.mono
	fake.mono = t
end
function fake.wall()
	return math.floor(fake.wall_ms / 1000)
end
function fake.set_wall(unix)
	fake.wall_ms = unix * 1000
end
-- A wall-clock jump with no monotonic movement (suspend / manual change).
function fake.jump_wall(secs)
	fake.wall_ms += secs * 1000
end
os.time = function(t)
	if t == nil then
		return fake.wall()
	end
	return real_time(t)
end
local function chicago_offset(t)
	local l, u = fake_clock.date("*t", t), fake_clock.date("!*t", t)
	local d = (l.hour * 3600 + l.min * 60) - (u.hour * 3600 + u.min * 60)
	if d > 12 * 3600 then
		d -= 86400
	elseif d < -12 * 3600 then
		d += 86400
	end
	return d
end
os.date = function(fmt, t)
	t = t or fake.wall()
	if fmt == "*t" or fmt == "!*t" then
		return fake_clock.date(fmt, t)
	end
	if fmt:sub(1, 1) == "!" then
		return real_date(fmt, t)
	end
	return real_date("!" .. fmt, t + chicago_offset(t))
end
function fake.chicago(y, m, d, h, mi, s)
	return fake_clock.time({ year = y, month = m, day = d, hour = h, min = mi, sec = s or 0 })
end

function fake.at(ms, fn)
	fake.seq += 1
	table.insert(fake.events, { at = fake.mono + ms, seq = fake.seq, fn = fn })
end

function fake.advance(ms)
	local target = fake.mono + ms
	while true do
		local best, bi = nil, nil
		for i, e in ipairs(fake.events) do
			if e.at <= target and (best == nil or e.at < best.at or (e.at == best.at and e.seq < best.seq)) then
				best, bi = e, i
			end
		end
		if best == nil then
			break
		end
		table.remove(fake.events, bi)
		step_to(best.at)
		local ok, err = pcall(best.fn)
		if not ok then
			table.insert(fake.errors, "event: " .. tostring(err))
		end
	end
	step_to(target)
end
-- Advance in `step` ms slices until pred() or `max` ms elapsed. Returns pred().
function fake.run_until(pred, max, step)
	local spent = 0
	step = step or 500
	while spent < max do
		if pred() then
			return true
		end
		fake.advance(step)
		spent += step
	end
	return pred()
end

-- ---------- json ----------
local NULL = setmetatable({}, { __tostring = function() return "null" end })
local ARR = {}
local json = { null = NULL }
function json.array(t)
	t = t or {}
	return setmetatable(t, ARR)
end
local function is_array(t)
	if getmetatable(t) == ARR then
		return true
	end
	local n = 0
	for k in pairs(t) do
		if type(k) ~= "number" then
			return false
		end
		n += 1
	end
	return n > 0 and #t == n
end
local ESC = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }
local function enc_str(s)
	return '"' .. s:gsub('[%c"\\]', function(c)
		return ESC[c] or string.format("\\u%04x", c:byte())
	end) .. '"'
end
local function enc(v, out)
	local tv = type(v)
	if v == NULL or v == nil then
		out[#out + 1] = "null"
	elseif tv == "boolean" then
		out[#out + 1] = v and "true" or "false"
	elseif tv == "number" then
		if v == math.floor(v) and math.abs(v) < 2 ^ 53 then
			out[#out + 1] = string.format("%.0f", v)
		else
			out[#out + 1] = string.format("%.14g", v)
		end
	elseif tv == "string" then
		out[#out + 1] = enc_str(v)
	elseif tv == "table" then
		if is_array(v) then
			out[#out + 1] = "["
			for i = 1, #v do
				if i > 1 then
					out[#out + 1] = ","
				end
				enc(v[i], out)
			end
			out[#out + 1] = "]"
		else
			local keys = {}
			for k in pairs(v) do
				keys[#keys + 1] = tostring(k)
			end
			table.sort(keys)
			out[#out + 1] = "{"
			local first = true
			for _, k in ipairs(keys) do
				if not first then
					out[#out + 1] = ","
				end
				first = false
				out[#out + 1] = enc_str(k) .. ":"
				enc(v[k], out)
			end
			out[#out + 1] = "}"
		end
	else
		error("json.encode: unsupported " .. tv)
	end
end
function json.encode(v, _pretty)
	local out = {}
	enc(v, out)
	return table.concat(out)
end
function json.decode(text)
	local i = 1
	local function ws()
		i = text:find("[^ \t\r\n]", i) or #text + 1
	end
	local val
	local function str()
		i += 1
		local buf = {}
		while true do
			local c = text:sub(i, i)
			if c == "" then
				error("json: unterminated string")
			elseif c == '"' then
				i += 1
				return table.concat(buf)
			elseif c == "\\" then
				local n = text:sub(i + 1, i + 1)
				local map = { n = "\n", r = "\r", t = "\t", b = "\b", f = "\f", ['"'] = '"', ["\\"] = "\\", ["/"] = "/" }
				if n == "u" then
					local cp = tonumber(text:sub(i + 2, i + 5), 16)
					if cp == nil then
						error("json: bad escape")
					end
					i += 6
					if cp >= 0xD800 and cp < 0xDC00 and text:sub(i, i + 1) == "\\u" then
						local lo = tonumber(text:sub(i + 2, i + 5), 16)
						if lo then
							cp = 0x10000 + (cp - 0xD800) * 0x400 + (lo - 0xDC00)
							i += 6
						end
					end
					buf[#buf + 1] = utf8.char(cp)
				elseif map[n] then
					buf[#buf + 1] = map[n]
					i += 2
				else
					error("json: bad escape")
				end
			else
				local j = text:find('["\\]', i) or #text + 1
				buf[#buf + 1] = text:sub(i, j - 1)
				i = j
			end
		end
	end
	function val()
		ws()
		local c = text:sub(i, i)
		if c == "{" then
			i += 1
			local o = {}
			ws()
			if text:sub(i, i) == "}" then
				i += 1
				return o
			end
			while true do
				ws()
				if text:sub(i, i) ~= '"' then
					error("json: expected key at " .. i)
				end
				local k = str()
				ws()
				if text:sub(i, i) ~= ":" then
					error("json: expected : at " .. i)
				end
				i += 1
				local v = val()
				if v ~= NULL then
					o[k] = v
				end
				ws()
				local d = text:sub(i, i)
				i += 1
				if d == "}" then
					return o
				elseif d ~= "," then
					error("json: expected , or } at " .. (i - 1))
				end
			end
		elseif c == "[" then
			i += 1
			local a = json.array({})
			ws()
			if text:sub(i, i) == "]" then
				i += 1
				return a
			end
			while true do
				a[#a + 1] = val()
				ws()
				local d = text:sub(i, i)
				i += 1
				if d == "]" then
					return a
				elseif d ~= "," then
					error("json: expected , or ] at " .. (i - 1))
				end
			end
		elseif c == '"' then
			return str()
		elseif text:sub(i, i + 3) == "true" then
			i += 4
			return true
		elseif text:sub(i, i + 4) == "false" then
			i += 5
			return false
		elseif text:sub(i, i + 3) == "null" then
			i += 4
			return NULL
		else
			local num = text:match("^-?%d+%.?%d*[eE]?[+-]?%d*", i)
			if num == nil or num == "" then
				error("json: unexpected character at " .. i)
			end
			i += #num
			return tonumber(num)
		end
	end
	local v = val()
	ws()
	if i <= #text then
		error("json: trailing data at " .. i)
	end
	return v
end

-- ---------- awaitables ----------
local awaitable_seq = 0
-- An Awaitable and its resolve(result, err); callbacks run on a later fake event with `cx`. Like Tern's, it is a
-- userdata (type(aw) == "userdata"), so code may only call its methods.
local function awaitable(kind, cx)
	awaitable_seq += 1
	local aw = { kind = kind, id = awaitable_seq }
	local ud = newproxy(true)
	getmetatable(ud).__index = aw
	local settled, res, er = false, nil, nil
	local waiting = {}
	local function deliver(fn)
		fake.at(0, function()
			fn(res, er, cx)
		end)
	end
	function aw.next(_self, fn)
		if settled then
			deliver(fn)
		else
			table.insert(waiting, fn)
		end
	end
	local function resolve(r, e)
		if settled then
			return
		end
		settled, res, er = true, r, e
		for _, fn in ipairs(waiting) do
			deliver(fn)
		end
		waiting = {}
	end
	return ud, resolve
end

-- ---------- fs ----------
-- tern.fs.write and tern.fs.remove are off-thread in Tern: they return an Awaitable and change the files only when
-- it settles, on a later fake event (fake.fs_delay[path] ms later, else fake.fs_latency ms), so a reader that relies
-- on an unsettled write sees the old file. fake.fs_fail[path] = "<reason>" fails that path's writes and removes.
fake.fs_delay = {}
fake.fs_latency = 0
fake.fs_fail = {}
fake.fs_inflight = 0 -- writes and removes not settled yet
local function dirname(p)
	return p:match("^(.*)/[^/]*$") or ""
end
local function mkdirs(p)
	local cur = ""
	for part in p:gmatch("[^/]+") do
		cur = cur .. "/" .. part
		fake.dirs[cur] = true
	end
end
local fs = {}
function fs.read(path, max)
	local t = fake.files[path]
	if t == nil then
		error("tern.fs.read " .. path .. ": No such file or directory")
	end
	if max ~= nil and #t > max then
		error("tern.fs.read " .. path .. ": file too large")
	end
	return t
end
local function off_thread(kind, path, apply)
	local aw, resolve = awaitable(kind, nil)
	fake.fs_inflight += 1
	fake.at(fake.fs_delay[path] or fake.fs_latency, function()
		fake.fs_inflight -= 1
		local why = fake.fs_fail[path] or apply()
		if why ~= nil then
			resolve(nil, string.format("%s %s: %s", kind, path, why))
		else
			resolve(nil, nil)
		end
	end)
	return aw
end
function fs.write(path, text)
	return off_thread("tern.fs.write", path, function()
		local d = dirname(path)
		if d ~= "" and not fake.dirs[d] then
			return "No such file or directory (os error 2)"
		end
		if fake.dirs[path] then
			return "Is a directory (os error 21)"
		end
		fake.files[path] = text
		return nil
	end)
end
function fs.list(path)
	if not fake.dirs[path] then
		error("tern.fs.list " .. path .. ": No such file or directory")
	end
	local seen, out = {}, {}
	local prefix = path .. "/"
	local function add(p)
		if p:sub(1, #prefix) == prefix then
			local name = p:sub(#prefix + 1):match("^([^/]+)")
			if name and not seen[name] then
				seen[name] = true
				out[#out + 1] = name
			end
		end
	end
	for p in pairs(fake.files) do
		add(p)
	end
	for p in pairs(fake.dirs) do
		add(p)
	end
	table.sort(out)
	return out
end
function fs.exists(path)
	return fake.files[path] ~= nil or fake.dirs[path] == true or fake.installed[path] ~= nil
end
function fs.mkdir(path)
	mkdirs(path)
end
local function remove_now(path)
	fake.files[path] = nil
	fake.dirs[path] = nil
	local prefix = path .. "/"
	for p in pairs(fake.files) do
		if p:sub(1, #prefix) == prefix then
			fake.files[p] = nil
		end
	end
	for p in pairs(fake.dirs) do
		if p:sub(1, #prefix) == prefix then
			fake.dirs[p] = nil
		end
	end
end
function fs.remove(path)
	return off_thread("tern.fs.remove", path, function()
		if fake.files[path] == nil and not fake.dirs[path] then
			return "No such file or directory (os error 2)"
		end
		remove_now(path)
		return nil
	end)
end
-- Settles every write and remove in flight (and what their callbacks start), with no clock movement.
function fake.settle()
	for _ = 1, 50 do
		fake.advance(0)
		if fake.fs_inflight == 0 then
			return
		end
	end
end
function fake.write(path, text)
	mkdirs(dirname(path))
	fake.files[path] = text
end
function fake.read(path)
	return fake.files[path]
end

-- ---------- tern CLI model ----------
local function quote(a)
	if a:find("[^%w@%._/%-:=,+]") or a == "" then
		return "'" .. a:gsub("'", "'\\''") .. "'"
	end
	return a
end
local function new_id()
	fake.next_id += 1
	return fake.next_id
end
local function find_session(name, window)
	for _, s in ipairs(fake.sessions) do
		if s.name == name and (s.window or "") == window then
			return s
		end
	end
	return nil
end
-- Sessions list their parked blocks (`parked`, block ids) apart from their tabs. `focused` is the tab's focused
-- block: the one `tern focus` named; with no window attached (fake.windows empty) Tern also reports each tab's only
-- block focused.
function fake.ls_json(window)
	window = window or fake.windows[1] or ""
	local alone = #fake.windows == 0
	local function block_entry(b, focused)
		return {
			id = b.id, title = b.title, cwd = b.cwd, program = b.program, args = json.array({ table.unpack(b.args) }),
			command = b.command, cols = 80, rows = 24, exited = b.exited, keep_open = b.keep_open,
			hibernated = b.hibernated == true, keep_awake = false, focused = focused, live = b.live ~= false,
		}
	end
	local sessions = json.array({})
	for _, s in ipairs(fake.sessions) do
		if (s.window or "") ~= window then
			continue
		end
		local tabs = json.array({})
		for n, t in ipairs(s.tabs) do
			local blocks = json.array({})
			for _, id in ipairs(t.blocks) do
				local b = fake.blocks[id]
				if b then
					blocks[#blocks + 1] = block_entry(b, b.focused == true or (alone and #t.blocks == 1))
				end
			end
			tabs[#tabs + 1] = { id = t.id, number = n, name = t.name, shown = t.shown == true, zoomed = t.zoomed == true, blocks = blocks }
		end
		local parked = json.array({})
		for _, id in ipairs(s.parked or {}) do
			local b = fake.blocks[id]
			if b then
				parked[#parked + 1] = block_entry(b, false)
			end
		end
		sessions[#sessions + 1] = { id = s.id, name = s.name, shown = s.shown == true, tabs = tabs, parked = parked }
	end
	return json.encode({ sessions = sessions, detached = json.array({}) })
end
-- The first window's sessions, a client per open window plus the cli asking, and every pane the daemon runs (any
-- window's, parked ones included) with what Tern 1.0 reports about it.
function fake.inspect_json()
	local j = json.decode(fake.ls_json(nil))
	local clients = json.array({})
	for i, w in ipairs(fake.windows) do
		clients[#clients + 1] = { conn = i, window = w, kind = "window", since = 0 }
	end
	clients[#clients + 1] = { conn = 99, window = "", kind = "cli", since = 0 }
	j.clients = clients
	local panes = json.array({})
	for _, s in ipairs(fake.sessions) do
		local ids = {}
		for _, t in ipairs(s.tabs) do
			for _, id in ipairs(t.blocks) do
				ids[#ids + 1] = id
			end
		end
		for _, id in ipairs(s.parked or {}) do
			ids[#ids + 1] = id
		end
		for _, id in ipairs(ids) do
			local b = fake.blocks[id]
			if b then
				panes[#panes + 1] = {
					pane = b.id, program = b.program, args = json.array({ table.unpack(b.args) }), cwd = b.cwd, cols = 80, rows = 24,
					width = 0, height = 0, exited = b.exited, keep_open = b.keep_open, title = b.title or "", followed = false,
					omp_session_file = b.omp_session_file, quiet_ms = b.quiet_ms or 0, working = b.working == true,
					hibernated = b.hibernated == true, keep_awake = false, can_sleep = b.omp_session_file ~= nil and b.hibernated ~= true,
				}
			end
		end
	end
	j.panes = panes
	j.detached = json.array({})
	return json.encode(j)
end
-- What Tern 1.0 reports about a fake block's pane in `tern inspect`.
function fake.set_hibernated(id, on)
	fake.blocks[id].hibernated = on ~= false
	fake.events_emit({ event = if on ~= false then "pane_hibernated" else "pane_woke", pane = id }) -- DaemonEvents
end
function fake.set_session_file(id, path)
	fake.blocks[id].omp_session_file = path
end
function fake.set_working(id, on)
	fake.blocks[id].working = on ~= false
end
-- Shows block `id` as its window would: its session and tab become the shown ones of that window (the window's
-- others are hidden); `focused` gives it its tab's focus, else it loses it.
function fake.show(id, focused)
	for _, s in ipairs(fake.sessions) do
		for _, t in ipairs(s.tabs) do
			if table.find(t.blocks, id) ~= nil then
				for _, s2 in ipairs(fake.sessions) do
					if (s2.window or "") == (s.window or "") then
						s2.shown = s2 == s
					end
				end
				for _, t2 in ipairs(s.tabs) do
					t2.shown = t2 == t
				end
				fake.blocks[id].focused = focused == true
				return
			end
		end
	end
end
-- Splits block `id`'s tab: a new shell pane beside it takes the tab's focus. Returns its id.
function fake.split(id)
	for _, s in ipairs(fake.sessions) do
		for _, t in ipairs(s.tabs) do
			if table.find(t.blocks, id) ~= nil then
				local b = { id = new_id(), title = "zsh", cwd = "/home/u/proj", program = "/bin/zsh", args = {}, command = "zsh", keep_open = true, live = true }
				fake.blocks[b.id] = b
				table.insert(t.blocks, b.id)
				for _, other in ipairs(t.blocks) do
					fake.blocks[other].focused = other == b.id
				end
				return b.id
			end
		end
	end
	return nil
end
-- Parks block `id` as Park pane does: it leaves its tab (an emptied tab closes) for its session's parked panes.
function fake.park(id)
	for _, s in ipairs(fake.sessions) do
		for ti = #s.tabs, 1, -1 do
			local at = table.find(s.tabs[ti].blocks, id)
			if at ~= nil then
				table.remove(s.tabs[ti].blocks, at)
				if #s.tabs[ti].blocks == 0 then
					table.remove(s.tabs, ti)
				end
				s.parked = s.parked or {}
				table.insert(s.parked, id)
				return
			end
		end
	end
end
-- The session whose parked panes hold block `id`, or nil.
local function parked_in(id)
	for _, s in ipairs(fake.sessions) do
		if s.parked ~= nil and table.find(s.parked, id) ~= nil then
			return s
		end
	end
	return nil
end
-- The window key whose sessions hold block `id`, or nil.
function fake.window_of(id)
	for _, s in ipairs(fake.sessions) do
		for _, t in ipairs(s.tabs) do
			for _, bid in ipairs(t.blocks) do
				if bid == id then
					return s.window or ""
				end
			end
		end
	end
	return nil
end
function fake.block_for_run(run_id)
	for id, b in pairs(fake.blocks) do
		if b.command:find(run_id, 1, true) then
			return id, b
		end
	end
	return nil
end
function fake.exit_block(id, status)
	fake.blocks[id].exited = status
	fake.events_emit({ event = "pane_exited", pane = id, status = status }) -- DaemonEvents
end
function fake.remove_block(id)
	fake.blocks[id] = nil
	for _, s in ipairs(fake.sessions) do
		for ti = #s.tabs, 1, -1 do
			local t = s.tabs[ti]
			for bi = #t.blocks, 1, -1 do
				if t.blocks[bi] == id then
					table.remove(t.blocks, bi)
				end
			end
			if #t.blocks == 0 then
				table.remove(s.tabs, ti)
			end
		end
	end
end
function fake.emit(name, ev)
	for _, fn in ipairs(fake.handlers[name] or {}) do
		fn(ev)
	end
end

local function ok(stdout)
	return { status = 0, stdout = stdout or "", stderr = "", timed_out = false }
end
local function fail(stderr)
	return { status = 1, stdout = "", stderr = stderr, timed_out = false }
end

local function tern_new(argv, window)
	local kind = argv[3]
	local name, i = nil, 4
	if argv[i] and argv[i]:sub(1, 2) ~= "--" then
		name, i = argv[i], i + 1
	end
	local cwd, cmd = "", {}
	while i <= #argv do
		local a = argv[i]
		if a == "--cwd" then
			cwd, i = argv[i + 1], i + 2
		elseif a == "--" then
			for j = i + 1, #argv do
				cmd[#cmd + 1] = argv[j]
			end
			break
		else
			i += 1
		end
	end
	local session, tab
	if kind == "session" then
		if find_session(name, window) then
			return fail("tern new: a session is already called `" .. name .. "`")
		end
		-- Tern 1.0: a new session and its first tab share a name until the session is renamed on its own (`shared`)
		session = { id = new_id(), name = name, shown = false, tabs = {}, window = window, shared = true }
		table.insert(fake.sessions, session)
	elseif name ~= nil then
		session = find_session(name, window)
		if session == nil then
			local names = {}
			for _, s in ipairs(fake.sessions) do
				if (s.window or "") == window then
					names[#names + 1] = s.name
				end
			end
			return fail(string.format("tern new: no session is called `%s` (sessions: %s)", name, table.concat(names, ", ")))
		end
	else
		for _, s in ipairs(fake.sessions) do
			if s.shown and (s.window or "") == window then
				session = s
			end
		end
		if session == nil then
			return fail("tern new: there is no session")
		end
	end
	tab = { id = new_id(), name = if kind == "session" then name else nil, shown = false, blocks = {} }
	table.insert(session.tabs, tab)
	local quoted = {}
	for k, a in ipairs(cmd) do
		quoted[k] = quote(a)
	end
	local b = {
		id = new_id(), title = "omp", cwd = cwd, program = "/bin/zsh", args = { "-c", table.concat(quoted, " ") },
		command = table.concat(quoted, " "), keep_open = true, live = true,
	}
	fake.blocks[b.id] = b
	table.insert(tab.blocks, b.id)
	if fake.hooks.new then
		local sdir
		for k = 1, #cmd do
			if cmd[k] == "--session-dir" then
				sdir = cmd[k + 1]
			end
		end
		fake.hooks.new({ block = b.id, session_dir = sdir, cmd = cmd, kind = kind, session_name = session.name })
	end
	return ok(string.format('{"session":%.0f,"tab":%.0f,"block":%.0f}\n', session.id, tab.id, b.id))
end

-- omp's own settings for `omp config list --scope project|global --json` (the keys one layer sets, as written):
-- dotted key -> value, project ones per folder (the command's cwd). Empty unless a test sets them.
fake.omp_project = {}
fake.omp_global = {}
local function omp_config_list(argv, opts)
	local scope
	for k = 3, #argv do
		if argv[k] == "--scope" then
			scope = argv[k + 1]
		end
	end
	local layers = {}
	if scope ~= "project" then
		layers[#layers + 1] = fake.omp_global
	end
	if scope ~= "global" then
		layers[#layers + 1] = fake.omp_project[opts and opts.cwd or ""] or {}
	end
	local out = {}
	for _, layer in ipairs(layers) do
		for key, value in pairs(layer) do
			out[key] = { value = value, type = if type(value) == "table" then "record" else type(value), description = "" }
		end
	end
	return ok(json.encode(out) .. "\n")
end

-- The tab holding block `id`, and its session.
local function find_tab(id)
	for _, s in ipairs(fake.sessions) do
		for _, t in ipairs(s.tabs) do
			for _, bid in ipairs(t.blocks) do
				if bid == id then
					return t, s
				end
			end
		end
	end
	return nil
end

local function respond(argv, opts)
	-- `env OMP_PROFILE=<p> omp --profile <p> …` (a named omp profile): answered as the omp command it runs; the call
	-- keeps the whole argv, with the profile
	local full, profile = argv, nil
	if argv[1]:match("([^/]+)$") == "env" then
		local i = 2
		while argv[i] ~= nil and argv[i]:find("^[%w_]+=") do
			i += 1
		end
		argv = table.move(argv, i, #argv, 1, {})
	end
	if argv[1]:match("([^/]+)$") == "omp" and argv[2] == "--profile" then
		profile = argv[3]
		local rest = { argv[1] }
		table.move(argv, 4, #argv, 2, rest)
		argv = rest
	end
	local base = argv[1]:match("([^/]+)$")
	local key
	if argv[2] == "--version" then
		key = "--version"
	elseif base == "tern" then
		key = argv[2]
	elseif base == "omp" then
		key = if argv[2] == "-p" then "omp_print" else "config"
	else
		key = base
	end
	-- `--window KEY` (before a `--` separator) picks the window; positional parsing sees argv without it
	local window, args = nil, argv
	if base == "tern" then
		args = {}
		local i, rest = 1, false
		while i <= #argv do
			if not rest and argv[i] == "--window" then
				window, i = argv[i + 1], i + 2
			else
				rest = rest or argv[i] == "--"
				args[#args + 1] = argv[i]
				i += 1
			end
		end
	end
	fake.calls[#fake.calls + 1] = { argv = full, opts = opts, key = key, window = window, profile = profile }
	local custom = fake.override[key]
	if custom then
		local r = custom(args, opts, window)
		if r ~= nil then
			return r
		end
	end
	if base == "tern" and key ~= "--version" then
		if window ~= nil and table.find(fake.windows, window) == nil then
			local keys = {}
			for _, w in ipairs(fake.windows) do
				keys[#keys + 1] = '"' .. w .. '"'
			end
			return fail(string.format("tern %s: no window has key %s; window keys: %s", key, window, table.concat(keys, ", ")))
		end
		window = window or fake.windows[1] or ""
	end
	-- a block command only finds blocks in its window's sessions
	local function here(id)
		return fake.window_of(id) == window
	end
	if key == "--version" then
		local v = fake.installed[argv[1]]
		if v == nil then
			error("tern.process.run " .. argv[1] .. ": No such file or directory")
		end
		return ok(v)
	elseif key == "ls" then
		return ok(fake.ls_json(window))
	elseif key == "inspect" then
		return ok(fake.inspect_json())
	elseif key == "events" then
		-- DaemonEvents: a child that runs until killed (fake.events_attach streams its lines)
		return { status = 0, stdout = "", stderr = "", timed_out = true, stream = fake.events_attach }
	elseif key == "new" then
		return tern_new(args, window)
	elseif key == "rename" then
		-- `rename SESSION|BLOCK NAME [--json]`: a session by id names it on its own; a block names its tab, and its
		-- session too while that tab is the session's only one and the two share a name
		local pos, as_json = {}, false
		for k = 3, #args do
			if args[k] == "--json" then
				as_json = true
			else
				pos[#pos + 1] = args[k]
			end
		end
		local id = tonumber(pos[1])
		for _, s in ipairs(fake.sessions) do
			if s.id == id and (s.window or "") == window then
				s.name, s.shared = pos[2], false
				return ok(if as_json then string.format('{"session":%.0f}\n', id) else "")
			end
		end
		if not here(id) then
			return fail("tern rename: no block is called `" .. tostring(pos[1]) .. "`")
		end
		local t, s = find_tab(id)
		if t then
			if s.shared and #s.tabs == 1 and t.name == s.name then
				s.name = pos[2]
			end
			t.name = pos[2]
		end
		return ok(if as_json then string.format('{"block":%.0f}\n', id) else "")
	elseif key == "focus" then
		if parked_in(tonumber(args[3])) ~= nil then
			return fail("tern focus: block `" .. tostring(args[3]) .. "` is in no tab")
		end
		if not here(tonumber(args[3])) then
			return fail("tern focus: no block is called `" .. tostring(args[3]) .. "`")
		end
		for id, b in pairs(fake.blocks) do
			b.focused = (string.format("%.0f", id) == args[3])
		end
		return ok()
	elseif key == "close" then
		local id = tonumber(args[3])
		local deck = parked_in(id)
		if not here(id) and (deck == nil or (deck.window or "") ~= window) then
			return fail("tern close: no block is called `" .. tostring(args[3]) .. "`")
		end
		if deck ~= nil then
			table.remove(deck.parked, table.find(deck.parked, id))
		end
		fake.remove_block(id)
		fake.events_cli_close(id) -- DaemonEvents: the stream hears this cli client close it
		return ok()
	elseif key == "capture" then
		if not here(tonumber(args[3])) then
			return fail("tern capture: no block is called `" .. tostring(args[3]) .. "`")
		end
		return ok("something failed\n")
	elseif key == "config" then
		if argv[3] == "list" then
			return omp_config_list(argv, opts)
		end
		if profile ~= nil and fake.profile_roles[profile] ~= nil then
			return ok(fake.profile_roles[profile])
		end
		return ok(fake.roles_json)
	elseif key == "test" then
		return { status = fake.dirs[argv[3]] and 0 or 1, stdout = "", stderr = "", timed_out = false }
	elseif key == "mv" then
		-- `/bin/mv -f FROM TO`: a rename
		local from, to = argv[#argv - 1], argv[#argv]
		local t = fake.files[from]
		if t == nil or not fake.dirs[dirname(to)] then
			return { status = 1, stdout = "", stderr = "mv: No such file or directory", timed_out = false }
		end
		fake.files[from], fake.files[to] = nil, t
		return ok("")
	elseif key == "tail" then
		local f = fake.files[argv[4]]
		if f == nil then
			return { status = 1, stdout = "", stderr = "tail: No such file", timed_out = false }
		end
		local from = tonumber(string.match(tostring(argv[3]), "^%+(%d+)$"))
		if from ~= nil then
			return ok(f:sub(math.max(from, 1))) -- `tail -c +N`: from byte N to the end
		end
		local n = tonumber(argv[3]) or #f
		return ok(#f > n and f:sub(-n) or f)
	elseif key == "sh" and argv[2] == "-c" and argv[3] == "command -v omp" then
		return ok(fake.omp_bin .. "\n")
	end
	if fake.availability[key] ~= nil then -- Availability: launchctl, id, caffeinate, systemd-inhibit, ps, kill
		return fake.availability[key](argv)
	end
	return ok() -- osascript, open, git, …
end

-- ---------- sha256 ----------
local SHA_K = {
	0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
	0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
	0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
	0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
	0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
	0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
	0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
	0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}
local M32 = 4294967296
local function sha256(data)
	local rr, band, bxor, bnot, rshift = bit32.rrotate, bit32.band, bit32.bxor, bit32.bnot, bit32.rshift
	local n = #data
	local bits, len = n * 8, {}
	for i = 8, 1, -1 do
		len[i] = string.char(bits % 256)
		bits = math.floor(bits / 256)
	end
	local msg = data .. "\128" .. string.rep("\0", (55 - n) % 64) .. table.concat(len)
	local h = { 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19 }
	local w = {}
	for chunk = 1, #msg, 64 do
		for i = 0, 15 do
			local a, b, c, d = string.byte(msg, chunk + i * 4, chunk + i * 4 + 3)
			w[i + 1] = ((a * 256 + b) * 256 + c) * 256 + d
		end
		for i = 17, 64 do
			local x, y = w[i - 15], w[i - 2]
			local s0 = bxor(rr(x, 7), rr(x, 18), rshift(x, 3))
			local s1 = bxor(rr(y, 17), rr(y, 19), rshift(y, 10))
			w[i] = (w[i - 16] + s0 + w[i - 7] + s1) % M32
		end
		local a, b, c, d, e, f, g, hh = h[1], h[2], h[3], h[4], h[5], h[6], h[7], h[8]
		for i = 1, 64 do
			local t1 = (hh + bxor(rr(e, 6), rr(e, 11), rr(e, 25)) + bxor(band(e, f), band(bnot(e), g)) + SHA_K[i] + w[i]) % M32
			local t2 = (bxor(rr(a, 2), rr(a, 13), rr(a, 22)) + bxor(band(a, b), band(a, c), band(b, c))) % M32
			hh, g, f, e, d, c, b, a = g, f, e, (d + t1) % M32, c, b, a, (t1 + t2) % M32
		end
		h[1], h[2], h[3], h[4] = (h[1] + a) % M32, (h[2] + b) % M32, (h[3] + c) % M32, (h[4] + d) % M32
		h[5], h[6], h[7], h[8] = (h[5] + e) % M32, (h[6] + f) % M32, (h[7] + g) % M32, (h[8] + hh) % M32
	end
	return string.format(string.rep("%08x", 8), table.unpack(h))
end

-- ---------- the global ----------
local function timer(ms, fn)
	fake.at(ms, fn)
	return {}
end
tern = {
	fs = fs,
	json = json,
	sha256 = sha256,
	kv = {
		get = function(k)
			local v = fake.kv[k]
			if v == nil then
				return nil
			end
			return json.decode(json.encode(v))
		end,
		set = function(k, v)
			if v == nil then
				fake.kv[k] = nil
			else
				fake.kv[k] = json.decode(json.encode(v))
			end
		end,
	},
	now = function()
		return fake.mono
	end,
	timer = timer,
	getenv = function(name)
		if name == "HOME" then
			return "/home/u"
		end
		return nil
	end,
	on = function(name, fn)
		fake.handlers[name] = fake.handlers[name] or {}
		table.insert(fake.handlers[name], fn)
	end,
	log = {
		debug = function() end,
		info = function() end,
		warn = function(...)
			table.insert(fake.warns, table.concat({ ... }, " "))
		end,
		error = function(...)
			local parts = {}
			for _, a in ipairs({ ... }) do
				parts[#parts + 1] = tostring(a)
			end
			table.insert(fake.errors, table.concat(parts, " "))
		end,
	},
	plugin = { id = "tern-agent-scheduler", data = "/d", dir = "/p" },
	process = {
		run = function(argv, opts, cb)
			if type(opts) == "function" then
				cb, opts = opts, nil
			end
			local result = respond(argv, opts)
			local copy = result
			fake.at(fake.latency, function()
				cb(copy)
			end)
		end,
		-- Like run, but the result streams to opts.stdout as lines and ends with opts.exit. A result with
		-- timed_out = true hangs until kill.
		spawn = function(argv, opts)
			local result = respond(argv, opts)
			next_pid += 1
			local child = { pid = next_pid, killed = nil, ended = false, argv = argv }
			local hanging = result.timed_out == true
			local function finish(status, stderr)
				if child.ended then
					return
				end
				child.ended = true
				if opts.stderr ~= nil then
					if stderr ~= "" then
						opts.stderr(stderr)
					end
					stderr = ""
				end
				if opts.exit ~= nil then
					opts.exit({ pid = child.pid, status = status, stderr = stderr })
				end
			end
			function child.write(self, _data)
				if self.ended then
					error("child ended")
				end
			end
			function child.close_stdin(self)
				if self.ended then
					error("child ended")
				end
				self.stdin_closed = true
			end
			function child.kill(self, signal)
				if self.ended then
					return
				end
				self.killed = signal or "terminate"
				if hanging then
					fake.at(fake.latency, function()
						finish(-1, "")
					end)
				end
			end
			if result.stream ~= nil then
				result.stream(child, opts, finish) -- DaemonEvents: `tern events`
			end
			table.insert(fake.children, child)
			if not hanging then
				fake.at(fake.latency, function()
					if child.killed ~= nil then
						finish(-1, "")
						return
					end
					local s = tostring(result.stdout or "")
					local i = 1
					while opts.stdout ~= nil and i <= #s do
						local j = string.find(s, "\n", i, true)
						local line = string.sub(s, i, (j or #s + 1) - 1)
						if string.sub(line, -1) == "\r" then
							line = string.sub(line, 1, -2)
						end
						opts.stdout(line)
						i = if j ~= nil then j + 1 else #s + 1
					end
					finish(result.status or 0, tostring(result.stderr or ""))
				end)
			end
			return child
		end,
	},
	pane = {
		list = function()
			local out = {}
			for _, id in ipairs(fake.live_panes) do
				out[#out + 1] = { pane = tonumber(id) }
			end
			return out
		end,
	},
}

-- ---------- helpers for tests ----------
-- omp session files, written as omp writes them: `{"type":"<kind>"` first, then an id and the other fields sorted;
-- in a message, `role` (and a tool result's `toolCallId` and `toolName`) first.
local omp_seq = 0
local function omp_fields(head, rest)
	local body = json.encode(rest)
	return head .. (if body == "{}" then "}" else "," .. body:sub(2))
end
function fake.omp_line(entry)
	omp_seq += 1
	local rest = { id = string.format("e%07d", omp_seq) }
	for k, v in pairs(entry) do
		if k ~= "type" and k ~= "message" then
			rest[k] = v
		end
	end
	local line = omp_fields('{"type":' .. enc_str(entry.type), rest)
	local msg = entry.message
	if msg == nil then
		return line
	end
	local head = '{"role":' .. enc_str(msg.role)
	for _, k in ipairs({ "toolCallId", "toolName" }) do
		if msg[k] ~= nil then
			head ..= "," .. enc_str(k) .. ":" .. enc_str(msg[k])
		end
	end
	local inner = {}
	for k, v in pairs(msg) do
		if k ~= "role" and k ~= "toolCallId" and k ~= "toolName" then
			inner[k] = v
		end
	end
	return line:sub(1, -2) .. ',"message":' .. omp_fields(head, inner) .. "}"
end
local function omp_text(entries)
	local out = {}
	for _, e in ipairs(entries) do
		out[#out + 1] = fake.omp_line(e)
	end
	return table.concat(out, "\n") .. "\n"
end
-- Writes (or replaces) a session file.
function fake.omp_session(path, entries)
	fake.write(path, omp_text(entries))
end
-- Appends entries, as omp does while a session runs.
function fake.omp_append(path, entries)
	fake.write(path, (fake.files[path] or "") .. omp_text(entries))
end
-- A subagent transcript beside session file `main`: `<main without .jsonl>/<name>`.
function fake.omp_subagent(main, name, entries)
	fake.omp_session(main:sub(1, -7) .. "/" .. name, entries)
end
function fake.omp_user(text)
	return { type = "message", message = { role = "user", content = json.array({ { type = "text", text = text } }) } }
end
-- An assistant reply costing `cost`: optional text, then tool calls given as { id, name, arguments }.
function fake.omp_reply(text, cost, calls)
	local content = json.array({})
	if text ~= nil then
		content[#content + 1] = { type = "text", text = text }
	end
	for _, c in ipairs(calls or {}) do
		content[#content + 1] = { type = "toolCall", id = c[1], name = c[2], arguments = c[3] or {} }
	end
	return {
		type = "message",
		message = { role = "assistant", content = content, stopReason = if calls ~= nil then "toolUse" else "stop", usage = { cost = { total = cost } } },
	}
end
-- A tool result answering call `id`.
function fake.omp_result(id, name, text)
	return {
		type = "message",
		message = { role = "toolResult", toolCallId = id, toolName = name, content = json.array({ { type = "text", text = text or "ok" } }) },
	}
end
-- A model call omp journals outside the conversation (`purpose`: title, composer-prediction, recap, …).
function fake.omp_usage(purpose, cost)
	return { type = "model_usage", purpose = purpose, usage = { cost = { total = cost } } }
end
-- ---------- SessionFacts: omp --version variants and omp's custom session entries ----------
-- omp 18.9.1 (the default here) predates `--session-id` (19.4.2); 19.9.0 has it. Sets what `omp --version` prints;
-- a test that already resolved the binaries calls bins.invalidate() so the next resolve reads it.
fake.OMP_OLD, fake.OMP_NEW = "18.9.1", "19.9.0"
function fake.set_omp_version(v)
	fake.installed[fake.omp_bin] = "omp/" .. v .. "\n"
end
-- A `custom` entry as omp writes it (`{"type":"custom","customType":…,"data":…}`), at ISO time `at` when given.
function fake.omp_custom(kind, data, at)
	return { type = "custom", customType = kind, data = data, timestamp = at }
end
-- ---------- Availability: Start at login, keep awake ----------
-- `fake.login_agent`: what `launchctl print gui/<uid>/so.stencil.tern.login` finds ("on" exits 0, nil exits 113,
-- "broken" exits 5). The inhibitors (`caffeinate`, `systemd-inhibit`) run until killed; they spawn only when their
-- binary is in fake.installed. `fake.procs[pid] = name` is what `ps -o comm= -p PID` prints; `kill` records the pid.
fake.login_agent = nil
fake.procs = {}
fake.killed_pids = {}
fake.inhibitor_argv = {} -- pid -> argv of every inhibitor spawned
local function inhibitor(argv)
	fake.inhibitor_argv[next_pid + 1] = argv -- spawn numbers the child right after respond
	return { status = 0, stdout = "", stderr = "", timed_out = true }
end
fake.availability = {
	id = function(argv)
		return if argv[2] == "-u" then ok("501\n") else ok()
	end,
	launchctl = function(_argv)
		local status = if fake.login_agent == "on" then 0 elseif fake.login_agent == "broken" then 5 else 113
		return { status = status, stdout = "", stderr = "", timed_out = false }
	end,
	caffeinate = inhibitor,
	["systemd-inhibit"] = inhibitor,
	ps = function(argv)
		local pid = argv[#argv]
		local name = fake.procs[pid]
		return if name ~= nil then ok(name .. "\n") else { status = 1, stdout = "", stderr = "", timed_out = false }
	end,
	kill = function(argv)
		table.insert(fake.killed_pids, argv[#argv])
		return ok()
	end,
}
-- The inhibitors still running (spawned and not killed), oldest first, as { child, argv }.
function fake.inhibitors()
	local out = {}
	for _, c in ipairs(fake.children) do
		local argv = fake.inhibitor_argv[c.pid]
		if argv ~= nil and not c.ended and c.killed == nil then
			table.insert(out, { child = c, argv = argv })
		end
	end
	return out
end

-- TernNotices: notifications the host decided on, each counted once whether a window still has it waiting (kv
-- "notices", state "new") or the host already posted it itself (osascript). The sum never moves when the host's
-- fallback posts a waiting one.
function fake.banners()
	local n = 0
	for _, c in ipairs(fake.calls) do
		if c.key == "osascript" then
			n += 1
		end
	end
	for _, e in ipairs(fake.kv.notices or {}) do
		if e.state == "new" then
			n += 1
		end
	end
	return n
end

-- ---------- DaemonEvents: the daemon's event stream ----------
-- `tern events` (spawned) runs until killed or fake.events_exit(). fake.events_emit(ev) writes one JSON line to it
-- (pane, by and conn as numbers, as Tern writes them), delivered on the next fake.advance. A new subscriber first
-- hears every live pane's state (fake.set_status). The host's own `tern close` reaches the stream as a cli client's
-- close (client_connected, pane_closed by it, client_left); fake.close_by_window(id) is a window (its inspect
-- client conn) closing a pane.
fake.events_child = nil -- { child, opts, finish } of the running `tern events`, nil when none runs
fake.events_spawned = 0
local next_conn = 200
local function events_line(me, ev)
	local copy = {}
	for k, v in pairs(ev) do
		if (k == "pane" or k == "by" or k == "conn") and type(v) == "string" then
			v = tonumber(v)
		end
		copy[k] = v
	end
	local line = json.encode(copy)
	fake.at(0, function()
		if fake.events_child == me and me.opts.stdout ~= nil then
			me.opts.stdout(line)
		end
	end)
end
function fake.events_attach(child, opts, finish)
	local me = { child = child, opts = opts, finish = finish }
	fake.events_child = me
	fake.events_spawned += 1
	local kill = child.kill
	child.kill = function(self, signal)
		if fake.events_child == me then
			fake.events_child = nil
		end
		kill(self, signal)
	end
	local ids = {}
	for id, b in pairs(fake.blocks) do
		if b.status ~= nil and b.exited == nil then
			ids[#ids + 1] = id
		end
	end
	table.sort(ids)
	for _, id in ipairs(ids) do
		local s = fake.blocks[id].status
		events_line(me, { event = "status_changed", pane = id, state = s.state, outcome = s.outcome })
	end
end
function fake.events_emit(ev)
	if fake.events_child ~= nil then
		events_line(fake.events_child, ev)
	end
end
-- The pane's status (what a new subscriber hears first) and, while the stream runs, its status_changed line.
function fake.set_status(id, state, outcome)
	id = tonumber(id)
	fake.blocks[id].status = { state = state, outcome = outcome }
	fake.events_emit({ event = "status_changed", pane = id, state = state, outcome = outcome })
end
-- The running `tern events` ends (the daemon stopped, say) with `status`.
function fake.events_exit(status, stderr)
	local me = fake.events_child
	if me ~= nil then
		fake.events_child = nil
		fake.at(0, function()
			me.finish(status or 1, stderr or "")
		end)
	end
end
function fake.events_cli_close(id)
	next_conn += 1
	fake.events_emit({ event = "client_connected", conn = next_conn, window = "", kind = "cli", since = 0, controls = false })
	fake.events_emit({ event = "pane_closed", pane = id, by = next_conn })
	fake.events_emit({ event = "client_left", conn = next_conn, window = "", kind = "cli", since = 0, controls = false })
end
-- Window `n` (fake.windows[n], inspect client conn n) closes pane `id`.
function fake.close_by_window(id, n)
	id = tonumber(id)
	fake.remove_block(id)
	fake.events_emit({ event = "pane_closed", pane = id, by = n or 1 })
end

-- ---------- window → host messages: a window cx's `hosts` (WindowLink) ----------
-- fake.window_cx(cx) gives a test's window cx a `hosts` table like Tern's: list(), current() and send(host, data,
-- opts). send returns an Awaitable whose :next(fn) gets (result, err, cx) on a later fake event. "local" (and nil
-- while the local host is current) goes to fake.message, the host half's `message` hook; other hosts are scripted
-- in fake.remote_hosts:
--   { id = 7, name = "devbox", state = "connected", err = "old_host"|"no_plugin"|"old_tern"|"timeout"|nil,
--     replies = { [op] = reply table or function(data) -> reply } }
-- Every send is recorded in fake.sent as { host = <spec>, data = <JSON copy> }, also the refused ones.
fake.LOCAL_HOST = { id = 0, name = "this-mac", kind = "local", state = "connected" }
fake.remote_hosts = {}
fake.current_host = nil -- nil: the local host is current; else a remote host's id
fake.sent = {}
fake.send_errors = {
	old_host = "plugin tern-agent-scheduler has no `message` handler on this host",
	no_plugin = "plugin tern-agent-scheduler isn't running on this host",
	old_tern = "the host's Tern is too old to take plugin messages",
	unreachable = "the host isn't connected",
	timeout = "send timed out",
}
local function json_copy(v)
	if v == nil then
		return nil
	end
	return json.decode(json.encode(v))
end
local function host_row(h, current)
	return { id = h.id, name = h.name, kind = h.kind or "remote", address = h.address, state = h.state or "connected", current = current, sessions = {}, panes = {} }
end
function fake.window_cx(cx)
	cx = cx or {}
	local hosts = {}
	function hosts.list(_self)
		local out = { host_row(fake.LOCAL_HOST, fake.current_host == nil) }
		out[1].kind = "local"
		for _, h in ipairs(fake.remote_hosts) do
			table.insert(out, host_row(h, fake.current_host == h.id))
		end
		return out
	end
	function hosts.current(_self)
		for _, h in ipairs(hosts:list()) do
			if h.current then
				return h
			end
		end
		return host_row(fake.LOCAL_HOST, true)
	end
	function hosts.send(_self, spec, data, opts)
		table.insert(fake.sent, { host = spec, data = json_copy(data) })
		local timeout_ms = (opts and opts.timeout_ms) or 30000
		local target = nil -- nil: the local host
		if spec == nil or spec == "@current" then
			spec = fake.current_host or "local"
		end
		if spec ~= "local" and spec ~= fake.LOCAL_HOST.id then
			for _, h in ipairs(fake.remote_hosts) do
				if h.id == spec or (type(spec) == "string" and string.lower(h.name) == string.lower(spec)) then
					target = h
				end
			end
			if target == nil then
				error("unknown host; use cx.hosts:list()")
			end
		end
		local copy = json_copy(data)
		local aw, resolve = awaitable("send", cx)
		local function time_out()
			fake.at(timeout_ms, function()
				resolve(nil, fake.send_errors.timeout)
			end)
		end
		if target == nil then
			if fake.message == nil then
				resolve(nil, fake.send_errors.old_host)
				return aw
			end
			local okw, wk = pcall(function()
				return cx:window_key()
			end)
			local window = if okw and type(wk) == "string" and wk ~= "" then wk else nil
			local ok, reply = pcall(fake.message, copy, {
				window = window,
				on_reply = function(v)
					resolve(json_copy(v), nil)
				end,
			})
			if not ok then
				resolve(nil, tostring(reply))
			elseif reply ~= nil then
				resolve(json_copy(reply), nil)
			else
				time_out()
			end
			return aw
		end
		if (target.state or "connected") ~= "connected" then
			resolve(nil, fake.send_errors.unreachable)
		elseif target.err == "timeout" then
			time_out()
		elseif target.err ~= nil then
			resolve(nil, fake.send_errors[target.err] or target.err)
		else
			local r = target.replies and target.replies[copy.op]
			if type(r) == "function" then
				r = r(copy)
			end
			if r == nil then
				time_out()
			else
				resolve(json_copy(r), nil)
			end
		end
		return aw
	end
	cx.hosts = hosts
	return cx
end
-- The sends recorded for `op` (and `host` when given), oldest first.
function fake.sent_of(op, host)
	local out = {}
	for _, s in ipairs(fake.sent) do
		if type(s.data) == "table" and s.data.op == op and (host == nil or s.host == host) then
			table.insert(out, s)
		end
	end
	return out
end

-- ---------- window messages (HostOps) ----------
-- A window's `cx.hosts:send` to this host: `data` (through JSON) reaches the `message` hooks with opts.window as
-- ev.window. Returns the answer when it comes at once (a hook's non-nil return, or ev:reply during the hook); an
-- ev:reply after that goes to opts.on_reply. No hook: raises Tern's error. A hook that raises: nil (the window's call
-- would time out).
if tern.runtime == nil then
	tern.runtime = { os = "macos" }
end
function fake.message(data, opts)
	opts = opts or {}
	local hooks = fake.handlers.message
	if hooks == nil or #hooks == 0 then
		error("plugin tern-agent-scheduler has no `message` handler on this host")
	end
	local answered, during, value = false, true, nil
	local ev = { data = json.decode(json.encode(data)), window = opts.window }
	function ev.reply(_self, v)
		if answered then
			return
		end
		answered = true
		v = json.decode(json.encode(v))
		if during then
			value = v
		elseif opts.on_reply ~= nil then
			opts.on_reply(v)
		end
	end
	for _, fn in ipairs(hooks) do
		local ok, r = pcall(fn, ev, {})
		if not ok then
			during = false
			return nil
		end
		if r ~= nil and not answered then
			answered = true
			value = json.decode(json.encode(r))
		end
		if answered then
			break
		end
	end
	during = false
	return value
end

-- ---------- ManagerInput: native-editing events as Tern sends them to a block ----------
-- Recorded from a headless Tern typing into the manager's field card: an `edit` carries id, from, to, text, cursor,
-- len (UTF-16) and the region tag `sf`; an `undo` only id and `sf`. Typing, Enter, Tab and Esc arrive as keys.
function fake.edit_event(id, from, to, text, cursor, len)
	return { ev = "edit", id = id, from = from, to = to, text = text, cursor = cursor, len = len, sf = "p" }
end
function fake.undo_event(id)
	return { ev = "undo", id = id, sf = "p" }
end

function fake.calls_of(key)
	local out = {}
	for _, c in ipairs(fake.calls) do
		if c.key == key then
			out[#out + 1] = c.argv
		end
	end
	return out
end
function fake.join(argv)
	return table.concat(argv, " ")
end
function fake.intent(name, payload)
	fake.write("/d/intents/" .. name .. ".json", json.encode(payload))
end
function fake.reply(id)
	local t = fake.files["/d/replies/" .. id .. ".json"]
	return t and json.decode(t) or nil
end
