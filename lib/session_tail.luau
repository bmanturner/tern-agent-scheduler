--!strict
-- lib/session_tail.luau : run facts from omp's session JSONL (LA §8.6), read asynchronously through
-- tern.process.run (never a large synchronous fs.read in the host). A Reader keeps a byte offset per file, so each
-- read takes only what omp wrote since the last one (`/usr/bin/tail -c +<offset>`). It reads the run's session file
-- and the subagent transcripts beside it, and sums every cost omp records there: each assistant reply's
-- `usage.cost.total` and each `model_usage` side request (titles, predictions, recaps, …).
-- Layout (verified): `<run>/session/<ISO>_<id>.jsonl` flat; ignore names starting with "." (lock files). Subagents:
-- `<session file without .jsonl>/<id>.jsonl`, nested ones as `<id>.<child>.jsonl`; `changes.jsonl` there is omp's
-- edit journal, not a transcript. A run launched with `--session-id` (omp 19.4.2 and later) reads exactly
-- `<run>/session/*_<id>.jsonl`.
-- What a run waits for comes from omp's own entries (omp 19.1.0 and later): `tool_approval_requested` until its
-- `tool_approval_resolved` or the call's result, and a pending `ask` call (omp writes no entry of its own for a
-- question). Neither entry carries the call's arguments, so the detail comes from `tool_execution_start` or the
-- assistant's tool call.
local const = require("./const")
local fmt = require("./fmt")

-- What a run waits for: an approval (kind "approval", the tool and its arguments) or a question (kind "question",
-- tool "ask", the question). `since`: epoch seconds when omp asked, nil when it recorded no time.
export type Wait = { kind: string, tool: string?, detail: string?, since: number? }

export type Facts = {
	session_file: string,
	session_id: string?,
	last_message: string?,
	summary: string?,
	failed_reason: string?,
	cost: number?,
	cost_approx: boolean,
	cost_scope: string?, -- "all": the session and its subagent transcripts, side requests included
	completed_turn: boolean,
	tools: number,
	requests: number,
	tool: { id: string?, name: string, detail: string? }?, -- last toolCall with no later toolResult
	quiet: boolean?,
	wait: Wait?, -- what omp waits for now (nil once answered, and after omp exited)
	model: string?, -- the model of the last assistant reply
	exit: { reason: string, kind: string }?, -- omp's last `session_exit`, unless the session went on after it
	unsettled: boolean, -- see Transcript.unsettled
	injected: number, -- see Transcript.injected
	replied: boolean?, -- the user replied to the run's answer; the facts stop at that answer
	answered_at: number?, -- with `replied`: when that answer was written (epoch seconds)
	user_at: number?, -- when the user last wrote in the session (a message they typed, a command they ran), epoch seconds
}

-- `ask`: what the call would wait for as a question (the question text, `ask` calls only); `args`: the argument that
-- says most about it, as sent; `at`: when the assistant sent it (epoch seconds).
type Call = { id: string?, name: string, detail: string?, args: string?, ask: string?, at: number? }

type Approval = { id: string, parent: string?, tool: string?, detail: string?, since: number? }

-- What the run's own transcript says so far.
type Transcript = {
	session_id: string?,
	pending: { Call }, -- tool calls with no result yet, oldest first
	tools: number,
	requests: number,
	last_text: string?,
	last_is_final: boolean,
	model_error: string?,
	approvals: { Approval }, -- requested and not yet resolved, oldest first
	last_start: { id: string, detail: string? }?, -- the newest `tool_execution_start`
	model: string?,
	exit: { reason: string, kind: string }?,
	unsettled: boolean, -- omp may go on by itself: the last reply failed or was cut off, or a message was injected after it
	injected: number, -- `custom_message` entries seen; each one restarts the unobserved quiet wait
	last_at: number?, -- when the newest assistant reply was written (epoch seconds), nil when omp recorded no time
	replied: boolean, -- the user replied to a complete answer: the facts stop at that answer
	answered_at: number?, -- with `replied`: that answer's last_at
	user_at: number?, -- the newest message the user wrote (from_user), epoch seconds; it keeps moving after a reply
}

-- How far one file has been read, and the cost found in it.
type FileState = {
	offset: number, -- bytes taken so far, a carried partial line included
	carry: string, -- an unfinished last line, completed by a later read
	sig: string, -- the bytes just before `offset`, read again to notice a file that was rewritten
	skip: boolean, -- dropping a line too long to hold, up to its end
	cost: number,
	costed: boolean, -- a cost entry was seen
	lost: boolean, -- a line was dropped, so the cost may be short
	t: Transcript?, -- the run's own session file only
}

-- A run's reading state, kept between reads. A new Reader (after a reload) reads every file from the start once.
export type Reader = {
	dir: string, -- the run's session folder
	id: string?, -- the run's `--session-id`: only `*_<id>.jsonl` is its session file
	main: string?, -- the run's session file, once chosen
	files: { [string]: FileState },
	order: { string }, -- file paths in the order first read, the session file first
	busy: boolean,
	queued: { (Facts?, string?) -> () }, -- asked for while a read ran; served by one more read after it
}

local session_tail = {}

local function clip(s: string, n: number): string
	if #s <= n then
		return s
	end
	local i = n
	while i > 0 do
		local b = s:byte(i + 1)
		if b ~= nil and b >= 0x80 and b < 0xC0 then
			i -= 1 -- do not cut inside a multi-byte character
		else
			break
		end
	end
	return s:sub(1, i)
end
session_tail.clip = clip

local function trim(s: string): string
	return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- Strips Tern's trailing per-turn cost line ("pong\n2.1s · 308 tok · $0.01 this turn").
function session_tail.body(message: string): string
	local body = message:match("^(.*)\n[^\n]*this turn%s*$")
	if body ~= nil then
		return (body:gsub("%s+$", ""))
	end
	return message
end

-- summary + failure reason from a final assistant message (R6): the last `RESULT:` line, else the first
-- non-empty line. `RESULT: FAILED - why` => failed_reason = why.
function session_tail.summarize(message: string): (string, string?, boolean?)
	local body = session_tail.body(message)
	local result: string? = nil
	for line in body:gmatch("[^\r\n]+") do
		local r = line:match("^%s*[%*_`]*RESULT:[%*_`]*%s*(.-)%s*$")
		if r ~= nil then
			r = (r:gsub("[%*_`%s]+$", ""))
		end
		if r ~= nil and r ~= "" then
			result = r
		end
	end
	if result ~= nil then
		local why = result:match("^FAILED(.*)$")
		if why ~= nil then
			why = (why:gsub("^%s*[:%-]*%s*", ""))
			why = (why:gsub("^\u{2013}%s*", "")) -- en dash
			why = (why:gsub("^\u{2014}%s*", "")) -- em dash
		end
		if why ~= nil then
			-- The run's state already says it failed; the summary is the reason alone.
			why = if why ~= "" then why else "the agent reported failure"
			return clip(why, const.SUMMARY_MAX), why, nil
		end
		local q = result:match("^%[[Qq][Uu][Ii][Ee][Tt]%]%s*[:%-]?%s*(.*)$")
		if q ~= nil then
			return clip(if q ~= "" then q else "nothing to report", const.SUMMARY_MAX), nil, true
		end
		return clip(result, const.SUMMARY_MAX), nil, nil
	end
	for line in body:gmatch("[^\r\n]+") do
		local t = trim(line)
		if t ~= "" then
			return clip(t, const.SUMMARY_MAX), nil, nil
		end
	end
	return "", nil, nil
end

local function newest_session_file(dir: string): string?
	local ok, names = pcall(function()
		return (tern :: any).fs.list(dir)
	end)
	if not ok or type(names) ~= "table" then
		return nil
	end
	local best: string? = nil
	for _, name in ipairs(names :: { string }) do
		if name:sub(1, 1) ~= "." and name:match("%.jsonl$") then
			if best == nil or name > best then
				best = name
			end
		end
	end
	return best
end

local DETAIL_KEYS: { [string]: { string } } = {
	bash = { "command" },
	read = { "path", "file_path" },
	edit = { "path", "file_path" },
	write = { "path", "file_path" },
	grep = { "pattern" },
	glob = { "pattern" },
	web_search = { "query" },
}

-- One line of display text: terminal escapes, control characters and bidi/zero-width marks removed, runs of
-- spaces made one.
local function one_line(s: string): string
	if #s > 4096 then
		s = clip(s, 4096) -- far more than any caller keeps: cleaning a huge argument would cost for nothing
	end
	s = s:gsub("\27%[[%d;?]*[%a]", "")
	s = s:gsub("%c", " ")
	s = s:gsub("\xC2[\x80-\x9F]", " ") -- C1 controls
	s = s:gsub("\xE2\x80[\xAA-\xAE]", "")
	s = s:gsub("\xE2\x81[\xA6-\xA9]", "")
	s = s:gsub("\xE2\x80[\x8B-\x8F]", "")
	s = s:gsub("\xEF\xBB\xBF", "")
	return trim((s:gsub("%s+", " ")))
end

local WAIT_DETAIL_MAX = 120 -- characters, an ending "…" included

-- At most n characters, the last one "…" when s was longer.
local function clip_chars(s: string, n: number): string
	local len = utf8.len(s)
	if len == nil then
		return clip(s, n) -- not UTF-8: bytes, never inside a multi-byte sequence
	end
	if len <= n then
		return s
	end
	return s:sub(1, (utf8.offset(s, n) :: number) - 1) .. "…"
end

-- The argument that says most about a call: the tool's own key (a bash command, a path), else the first text
-- argument by name.
local function arg_text(name: string, args: any): string?
	if type(args) ~= "table" then
		return nil
	end
	local found: string? = nil
	local keys = DETAIL_KEYS[string.lower(name)]
	if keys ~= nil then
		for _, k in ipairs(keys) do
			if type(args[k]) == "string" and args[k] ~= "" then
				found = args[k]
				break
			end
		end
	end
	if found == nil then
		local names: { string } = {}
		for k, v in pairs(args) do
			if type(k) == "string" and type(v) == "string" and v ~= "" then
				table.insert(names, k)
			end
		end
		table.sort(names)
		if names[1] ~= nil then
			found = args[names[1]]
		end
	end
	return found
end

-- Short single-line human text for a tool call's arguments (<= 120 bytes).
local function tool_detail(name: string, args: any): string?
	local found = arg_text(name, args)
	if found == nil then
		return nil
	end
	local one = one_line(found)
	if one == "" then
		return nil
	end
	return clip(one, 120)
end

-- A waiting call's arguments as one clean line of at most WAIT_DETAIL_MAX characters.
local function wait_detail(text: string?): string?
	if text == nil then
		return nil
	end
	local one = one_line(text)
	if one == "" then
		return nil
	end
	return clip_chars(one, WAIT_DETAIL_MAX)
end

local ENTITIES: { [string]: string } = { amp = "&", lt = "<", gt = ">", quot = '"', apos = "'", nbsp = " ", ["#39"] = "'" }

-- The question an `ask` call puts to the user: its form's text without markup (omp 19), or the first of its
-- `questions` (older omp).
local function ask_text(args: any): string?
	if type(args) ~= "table" then
		return nil
	end
	if type(args.html) == "string" then
		local s: string = clip(args.html, 16384) -- the question comes first; a form's tail never reaches the detail
		s = s:gsub("<!%-%-.-%-%->", " ")
		for _, tag in ipairs({ "style", "script", "svg" }) do
			s = s:gsub("<" .. tag .. "[%s>].-</" .. tag .. ">", " ")
		end
		s = s:gsub("<[^>]*>", " ")
		s = s:gsub("&(#?%w+);", ENTITIES)
		return wait_detail(s)
	end
	local q = args.question
	if type(q) ~= "string" and type(args.questions) == "table" and type(args.questions[1]) == "table" then
		q = args.questions[1].question
	end
	return wait_detail(if type(q) == "string" then q else nil)
end

-- One part of a message's `content` in omp's session file, as read here: text, or a tool call. `arguments` is the
-- call's own argument object, any shape.
type ContentPart = { type: string?, text: string?, name: string?, intent: string?, id: string?, arguments: any }

local function text_of(content: any): (string, boolean)
	local parts: { string } = {}
	local tool = false
	if type(content) == "string" then
		return content, false
	end
	if type(content) == "table" then
		for _, part in ipairs(content) do
			if type(part) == "table" then
				local c = part :: ContentPart
				if c.type == "text" and type(c.text) == "string" then
					table.insert(parts, c.text)
				elseif c.type == "toolCall" then
					tool = true
				end
			end
		end
	end
	return table.concat(parts, "\n"), tool
end

-- ---------- one transcript ----------

local PENDING_MAX = 32 -- tool calls kept while they wait for a result; only the newest is shown
local HEAD_BYTES = 512 -- a message line's start: omp writes its role (and a tool result's call id) there

local function new_transcript(): Transcript
	return { pending = {}, tools = 0, requests = 0, last_is_final = false, approvals = {}, unsettled = false, injected = 0, replied = false }
end

local function new_file(main: boolean): FileState
	return {
		offset = 0,
		carry = "",
		sig = "",
		skip = false,
		cost = 0,
		costed = false,
		lost = false,
		t = if main then new_transcript() else nil,
	}
end

local function reset(fs: FileState)
	fs.offset, fs.carry, fs.sig, fs.skip = 0, "", "", false
	fs.cost, fs.costed, fs.lost = 0, false, false
	if fs.t ~= nil then
		fs.t = new_transcript()
	end
end

local function add_cost(fs: FileState, usage: any)
	if type(usage) == "table" and type(usage.cost) == "table" and type(usage.cost.total) == "number" then
		fs.cost += usage.cost.total
		fs.costed = true
	end
end

-- `at`: the entry's time (epoch seconds).
local function on_assistant(t: Transcript, msg: any, at: number?)
	t.requests += 1
	t.last_at = at
	-- a reply starts a new turn: every call of the last one has its result, so nothing waits on approval, and a
	-- session that exited before has been resumed
	if #t.approvals > 0 then
		t.approvals = {}
	end
	t.exit = nil
	if type(msg.model) == "string" and msg.model ~= "" then
		t.model = msg.model
	end
	if type(msg.content) == "table" then
		for _, part in ipairs(msg.content) do
			local c = if type(part) == "table" then part :: ContentPart else nil
			if c ~= nil and c.type == "toolCall" then
				t.tools += 1
				local tname = if type(c.name) == "string" then c.name else "tool"
				-- omp records a human-readable `intent` ("Reading model role settings") on each
				-- call; it reads better than raw arguments, which stay the fallback.
				local intent = if type(c.intent) == "string" then tool_detail(tname, { intent = c.intent }) else nil
				table.insert(t.pending, {
					id = if type(c.id) == "string" then c.id else nil,
					name = tname,
					detail = intent or tool_detail(tname, c.arguments),
					args = arg_text(tname, c.arguments),
					ask = if tname == "ask" then ask_text(c.arguments) else nil,
					at = at,
				})
				if #t.pending > PENDING_MAX then
					table.remove(t.pending, 1)
				end
			end
		end
	end
	local text, tool = text_of(msg.content)
	if text ~= "" then
		t.last_text = text
	end
	t.last_is_final = (not tool) and text ~= ""
	t.model_error = nil
	t.unsettled = false
	if msg.stopReason == "error" or msg.stopReason == "aborted" then -- a cut-off reply is never the answer
		local why = type(msg.errorMessage) == "string" and trim(msg.errorMessage) or ""
		t.model_error = clip(if why ~= "" then why else "the model request failed", const.SUMMARY_MAX)
		t.last_is_final = false
		t.unsettled = true -- omp retries a failed request, and after Esc it waits for the user: it may go on
	end
end

-- Any other message means the assistant's reply is no longer the last word; a tool result also settles its call.
local function on_message(t: Transcript, role: string?, rid: string?, rname: string?)
	if role == "toolResult" then
		for i, p in ipairs(t.pending) do
			if (rid ~= nil and p.id == rid) or (rid == nil and (rname == nil or p.name == rname)) then
				table.remove(t.pending, i)
				break
			end
		end
		-- a result ends the approval its call (or a call an eval made from it) waited on
		if rid ~= nil then
			for i = #t.approvals, 1, -1 do
				local a = t.approvals[i]
				if a.id == rid or a.parent == rid then
					table.remove(t.approvals, i)
				end
			end
		end
	elseif role == "user" and #t.approvals > 0 then
		t.approvals = {}
	end
	t.last_is_final = false
	t.model_error = nil
	t.unsettled = false
	t.exit = nil
end

local function pending_call(t: Transcript, id: string?): Call?
	if id == nil then
		return nil
	end
	for i = #t.pending, 1, -1 do
		if t.pending[i].id == id then
			return t.pending[i]
		end
	end
	return nil
end

local function text_or_nil(v: any): string?
	return if type(v) == "string" and v ~= "" then v else nil
end

-- The custom entries a run's facts use (CUSTOM_ENTRIES); `at`: the entry's time.
local function on_custom(t: Transcript, kind: string, data: any, at: number?)
	if type(data) ~= "table" then
		return
	end
	local id = text_or_nil(data.toolCallId)
	if kind == "tool_execution_start" then
		if id ~= nil then
			t.last_start = { id = id, detail = wait_detail(arg_text(tostring(data.toolName or ""), data.args)) }
		end
	elseif kind == "tool_approval_requested" then
		if id == nil then
			return
		end
		for i = #t.approvals, 1, -1 do
			if t.approvals[i].id == id then
				table.remove(t.approvals, i)
			end
		end
		local start = t.last_start
		local call = pending_call(t, id)
		local detail = if start ~= nil and start.id == id then start.detail else nil
		if detail == nil and call ~= nil then
			detail = wait_detail(call.args)
		end
		table.insert(t.approvals, {
			id = id,
			parent = text_or_nil(data.parentToolCallId),
			tool = wait_detail(text_or_nil(data.toolName) or (if call ~= nil then call.name else nil)),
			detail = detail or wait_detail(text_or_nil(data.reason)),
			since = (if type(data.requestedAt) == "string" then fmt.epoch(data.requestedAt) else nil) or at,
		})
		if #t.approvals > PENDING_MAX then
			table.remove(t.approvals, 1)
		end
	elseif kind == "tool_approval_resolved" then
		for i = #t.approvals, 1, -1 do
			if t.approvals[i].id == id then
				table.remove(t.approvals, i)
			end
		end
	elseif kind == "session_exit" then
		-- omp is gone: nothing it asked can be answered in this process
		t.approvals = {}
		t.exit = { reason = text_or_nil(data.reason) or "", kind = text_or_nil(data.kind) or "" }
	end
end

-- Custom entries worth decoding; every other custom entry is skipped by its prefix.
local CUSTOM_ENTRIES: { [string]: boolean } = {
	tool_execution_start = true,
	tool_approval_requested = true,
	tool_approval_resolved = true,
	session_exit = true,
}

-- A `custom_message` entry: omp put a message into the conversation itself (a background job's result, an
-- advisor's note, a message from another agent). It can start another turn, so the last answer may not be the end.
local function on_injected(t: Transcript)
	t.unsettled = true
	t.injected += 1
end

-- Roles of what the user puts in a session: what they typed, or ran with ! or $.
local USER_ROLES: { [string]: boolean } = { user = true, bashExecution = true, pythonExecution = true }

-- True for what the user typed or ran; omp marks the user messages it writes itself with another `attribution`.
local function from_user(msg: any): boolean
	local role = msg.role
	return (role == "user" and (msg.attribution == nil or msg.attribution == "user"))
		or role == "bashExecution"
		or role == "pythonExecution"
end

-- A message's time in epoch seconds: its own `timestamp` (milliseconds), else the entry's ISO time; nil when neither.
local function entry_time(m: any, msg: any): number?
	local ms = tonumber(msg.timestamp)
	if ms ~= nil then
		return ms // 1000
	end
	return if type(m.timestamp) == "string" then fmt.epoch(m.timestamp) else nil
end

-- A message the user wrote (from_user) in entry `m`: moves t.user_at to its time when that is newer. No time, no move,
-- so such a message never counts as recent.
local function note_user(t: Transcript, m: any, msg: any)
	local at = entry_time(m, msg)
	local cur = t.user_at
	if at ~= nil and (cur == nil or at > cur) then
		t.user_at = at
	end
end

-- One complete line, text[i..j]. omp writes `{"type":"<kind>"` first, so that prefix tells what a line is and only
-- lines that can matter are decoded. A tool result (most of a transcript's bytes) is read from its head alone. A
-- line in another key order is decoded whole. What the user writes is decoded whole too: its `attribution` comes
-- after the content, and its time moves user_at. After a complete answer it is the user's reply (t.replied): from
-- then on the file changes nothing but user_at.
local function take(fs: FileState, text: string, i: number, j: number)
	local t = fs.t
	local kind = string.match(text, '^{"type":"([%w_]+)"', i)
	if t ~= nil and t.replied then
		-- the user replied to the run's answer: the rest of this file is their own chat. Only a message whose head names
		-- a user role is decoded, for when they last wrote; every other line (one in another key order too) is skipped.
		if kind == "message" then
			local role = string.match(string.sub(text, i, math.min(j, i + HEAD_BYTES - 1)), '"message":{"role":"(%a+)"')
			if role ~= nil and USER_ROLES[role] == true then
				local ok, m = pcall(function()
					return (tern :: any).json.decode(string.sub(text, i, j))
				end)
				if ok and type(m) == "table" and type(m.message) == "table" and from_user(m.message) then
					note_user(t, m, m.message)
				end
			end
		end
		return
	end
	if kind == "message" then
		local head = string.sub(text, i, math.min(j, i + HEAD_BYTES - 1))
		local role = string.match(head, '"message":{"role":"(%a+)"')
		if role == "toolResult" then
			if t == nil then
				return
			end
			local rid, rname = string.match(head, '"role":"toolResult","toolCallId":"([^"\\]*)","toolName":"([^"\\]*)"')
			if rid ~= nil then
				on_message(t, role, rid, rname)
				return
			end
		elseif role ~= nil and role ~= "assistant" then
			if t == nil then
				return
			end
			if USER_ROLES[role] ~= true then
				on_message(t, role, nil, nil)
				return
			end
			-- the user's (or a user-role message omp wrote itself): decoded whole below
		end
	elseif kind == "custom" then
		if t == nil then
			return
		end
		local ct = string.match(text, '^{"type":"custom","customType":"([^"]*)"', i)
		if ct ~= nil and not CUSTOM_ENTRIES[ct] then
			return -- an extension's or another subsystem's record
		end
	elseif kind == "custom_message" then
		if t ~= nil then
			on_injected(t)
		end
		return -- its content is not needed: never decoded
	elseif kind ~= nil and kind ~= "model_usage" and (kind ~= "session" or t == nil) then
		return -- titles, model changes, …: nothing a run's facts use
	end
	local ok, m = pcall(function()
		return (tern :: any).json.decode(string.sub(text, i, j))
	end)
	if not ok or type(m) ~= "table" then
		return
	end
	if m.type == "model_usage" then
		add_cost(fs, m.usage)
	elseif m.type == "message" and type(m.message) == "table" then
		local msg = m.message
		if msg.role == "assistant" then
			add_cost(fs, msg.usage)
			if t ~= nil then
				on_assistant(t, msg, if type(m.timestamp) == "string" then fmt.epoch(m.timestamp) else nil)
			end
		elseif t ~= nil then
			if from_user(msg) then
				note_user(t, m, msg)
				if t.last_is_final then
					-- the user's reply to a complete answer: the facts stop at that answer
					t.replied, t.answered_at = true, t.last_at
					return
				end
			end
			on_message(
				t,
				if type(msg.role) == "string" then msg.role else nil,
				if type(msg.toolCallId) == "string" then msg.toolCallId else nil,
				if type(msg.toolName) == "string" then msg.toolName else nil
			)
		end
	elseif m.type == "session" and t ~= nil and type(m.id) == "string" then
		t.session_id = m.id
	elseif m.type == "custom_message" and t ~= nil then
		on_injected(t)
	elseif m.type == "custom" and t ~= nil and type(m.customType) == "string" and CUSTOM_ENTRIES[m.customType] then
		on_custom(t, m.customType, m.data, if type(m.timestamp) == "string" then fmt.epoch(m.timestamp) else nil)
	end
end

-- What omp waits for now: the newest approval it asked for, else a question (`ask`) with no answer yet. Nothing
-- once omp has exited.
local function wait_of(t: Transcript): Wait?
	if t.exit ~= nil then
		return nil
	end
	local a = t.approvals[#t.approvals]
	if a ~= nil then
		return { kind = "approval", tool = a.tool, detail = a.detail, since = a.since }
	end
	for i = #t.pending, 1, -1 do
		local p = t.pending[i]
		if p.name == "ask" then
			return { kind = "question", tool = "ask", detail = p.ask, since = p.at }
		end
	end
	return nil
end

local function facts_from(file: string, t: Transcript, cost: number?, approx: boolean): Facts
	local name = file:match("([^/]+)$") or file
	local facts: Facts = {
		session_file = file,
		session_id = t.session_id or name:match("_([^_]+)%.jsonl$"),
		cost = cost,
		cost_approx = approx,
		completed_turn = t.last_is_final,
		tools = t.tools,
		requests = t.requests,
		wait = wait_of(t),
		model = t.model,
		exit = t.exit,
		unsettled = t.unsettled,
		injected = t.injected,
		replied = if t.replied then true else nil,
		answered_at = if t.replied then t.answered_at else nil,
		user_at = t.user_at,
	}
	local top = t.pending[#t.pending]
	if top ~= nil then
		facts.tool = { id = top.id, name = top.name, detail = top.detail }
	end
	if t.last_text ~= nil then
		facts.last_message = clip(t.last_text, const.LAST_MESSAGE_MAX)
		local summary, failed, quiet = session_tail.summarize(t.last_text)
		facts.summary = summary
		facts.failed_reason = failed
		facts.quiet = quiet
	end
	if t.model_error ~= nil then
		-- the model call itself failed; an earlier narration message is not the outcome
		facts.quiet = nil
		facts.failed_reason = t.model_error
		facts.summary = t.model_error
		facts.completed_turn = true
	end
	return facts
end

-- Parses session text (pure; exposed for tests). `truncated`: the text starts mid-line.
function session_tail.parse(text: string, truncated: boolean, file: string): Facts
	local fs = new_file(true)
	local n = #text
	local i = 1
	if truncated then
		i = (string.find(text, "\n", 1, true) or n) + 1
	end
	while i <= n do
		local nl = string.find(text, "\n", i, true) or (n + 1)
		if nl > i then
			take(fs, text, i, nl - 1)
		end
		i = nl + 1
	end
	return facts_from(file, fs.t :: Transcript, if fs.costed then fs.cost else nil, truncated)
end

-- ---------- incremental reading ----------

-- Takes the complete lines of text[from..] into fs, after finishing the line carried over from the last read, and
-- carries the unfinished last one. Starts no line past SESSION_READ_BYTES; returns the index of the last byte taken.
local function consume(fs: FileState, text: string, from: number): number
	local n = #text
	local i = from
	if fs.carry ~= "" or fs.skip then
		local nl = string.find(text, "\n", i, true)
		if nl == nil then
			if not fs.skip then
				fs.carry ..= string.sub(text, i)
				if #fs.carry > const.SESSION_LINE_MAX then
					fs.carry, fs.skip, fs.lost = "", true, true
				end
			end
			return n
		end
		if not fs.skip then
			local line = fs.carry .. string.sub(text, i, nl - 1)
			take(fs, line, 1, #line)
		end
		fs.carry, fs.skip = "", false
		i = nl + 1
	end
	local stop = from + const.SESSION_READ_BYTES
	while i <= n do
		if i >= stop then
			return i - 1 -- the rest in another read
		end
		local nl = string.find(text, "\n", i, true)
		if nl == nil then
			if n - i + 1 > const.SESSION_LINE_MAX then
				fs.skip, fs.lost = true, true
			else
				fs.carry = string.sub(text, i)
			end
			return n
		end
		if nl > i then
			take(fs, text, i, nl - 1)
		end
		i = nl + 1
	end
	return n
end

-- Reads what was added to `path` since fs's offset; done(false) when it couldn't be read. tern.process.run keeps at
-- most 16 MiB of a command's output, and one read takes at most SESSION_READ_BYTES of lines from it, so a long
-- backlog (the first read after a reload) is taken in several reads, each its own short host call.
local function read_file(path: string, fs: FileState, done: (boolean) -> ())
	local back = #fs.sig
	local ok = pcall(function()
		(tern :: any).process.run(
			{ "/usr/bin/tail", "-c", string.format("+%d", fs.offset - back + 1), path },
			{ timeout_ms = 8000 },
			function(r: any)
				if r.status ~= 0 then
					return done(false)
				end
				local text = tostring(r.stdout)
				if back > 0 and string.sub(text, 1, back) ~= fs.sig then
					-- omp rewrote the file (a migration, a repair) or it was replaced: read it again from the start
					reset(fs)
					return read_file(path, fs, done)
				end
				if #text > back then
					local last = consume(fs, text, back + 1)
					fs.offset += last - back
					fs.sig = string.sub(text, math.max(1, last - const.SESSION_OVERLAP_BYTES + 1), last)
					if last < #text then
						return read_file(path, fs, done)
					end
				end
				done(true)
			end
		)
	end)
	if not ok then
		done(false)
	end
end

-- `run_dir` is the absolute run directory; `session_id` the run's `--session-id`, when it was launched with one.
function session_tail.reader(run_dir: string, session_id: string?): Reader
	return { dir = run_dir .. "/session", id = session_id, files = {}, order = {}, busy = false, queued = {} }
end

-- The file in `dir` named for session `id` (omp names it `<ISO time>_<id>.jsonl`).
local function file_for_id(dir: string, id: string): string?
	local ok, names = pcall(function()
		return (tern :: any).fs.list(dir)
	end)
	if not ok or type(names) ~= "table" then
		return nil
	end
	local suffix = "_" .. id .. ".jsonl"
	for _, name in ipairs(names :: { string }) do
		if name:sub(1, 1) ~= "." and #name > #suffix and name:sub(-#suffix) == suffix then
			return name
		end
	end
	return nil
end

local function exists(path: string): boolean
	local ok, yes = pcall(function()
		return (tern :: any).fs.exists(path)
	end)
	return ok and yes == true
end

-- The run's session file: the one being read, else the one the ledger knows, else the newest in its folder. Once
-- chosen it stays, so a sibling file another omp opened on the same session is never taken for the run's. A run
-- launched with a session id has exactly one: the file named for it, and none until omp writes it.
local function main_file(r: Reader, known: string?): string?
	if r.main ~= nil then
		return r.main
	end
	local prefix = r.dir .. "/"
	if r.id ~= nil then
		local name = file_for_id(r.dir, r.id)
		return if name ~= nil then prefix .. name else nil
	end
	if
		known ~= nil
		and known:sub(1, #prefix) == prefix
		and known:find("/", #prefix + 1, true) == nil
		and known:match("%.jsonl$") ~= nil
		and exists(known)
	then
		return known
	end
	local name = newest_session_file(r.dir)
	return if name ~= nil then prefix .. name else nil
end

local function file_of(r: Reader, path: string, main: boolean): FileState
	local fs = r.files[path]
	if fs == nil then
		fs = new_file(main)
		r.files[path] = fs
		table.insert(r.order, path)
	end
	return fs
end

local function subagent_files(main: string): { string }
	local dir = main:sub(1, -7)
	local out: { string } = {}
	local ok, names = pcall(function()
		return (tern :: any).fs.list(dir)
	end)
	if ok and type(names) == "table" then
		for _, name in ipairs(names :: { string }) do
			if name:sub(1, 1) ~= "." and name ~= "changes.jsonl" and name:match("%.jsonl$") ~= nil then
				table.insert(out, dir .. "/" .. name)
			end
		end
	end
	return out
end

-- What a run waits for, as the manager and notifications say it: "Approve bash: git push", or the question.
function session_tail.wait_text(w: Wait): string
	if w.kind == "question" then
		return w.detail or "Answer the agent's question"
	end
	local tool = w.tool or "a tool call"
	if w.detail ~= nil then
		return string.format("Approve %s: %s", tool, w.detail)
	end
	return "Approve " .. tool
end

local function facts_of(r: Reader, main: string, short: boolean): Facts
	local cost, costed, lost = 0, false, false
	for _, path in ipairs(r.order) do
		local fs = r.files[path]
		cost += fs.cost
		costed = costed or fs.costed
		lost = lost or fs.lost
	end
	local facts = facts_from(main, r.files[main].t :: Transcript, if costed then cost else nil, short or lost)
	facts.cost_scope = "all"
	return facts
end

-- Reads what omp added since r's last read and calls cb(Facts) with the run's facts so far, or cb(nil, why).
-- `known`: the session file the ledger has for the run. Reads of one Reader never overlap: one asked for while
-- another runs is served by one more read after it.
function session_tail.read(r: Reader, known: string?, cb: (Facts?, string?) -> ())
	if r.busy then
		table.insert(r.queued, cb)
		return
	end
	local main = main_file(r, known)
	if main == nil then
		return cb(nil, "no session file")
	end
	if r.main ~= main then
		r.main, r.files, r.order = main, {}, {}
	end
	r.busy = true
	local function finish(facts: Facts?, why: string?)
		r.busy = false
		cb(facts, why)
		if #r.queued > 0 then
			local waiting = r.queued
			r.queued = {}
			session_tail.read(r, known, function(f: Facts?, w: string?)
				for _, each in ipairs(waiting) do
					each(f, w)
				end
			end)
		end
	end
	read_file(main, file_of(r, main, true), function(ok: boolean)
		if not ok then
			if not exists(main) then
				r.main = nil -- gone: the next read takes the newest file
			end
			return finish(nil, "tail failed")
		end
		local subs = subagent_files(main)
		local short = false
		local k = 0
		local function step()
			k += 1
			local path = subs[k]
			if path == nil then
				return finish(facts_of(r, main, short), nil)
			end
			read_file(path, file_of(r, path, false), function(sub_ok: boolean)
				short = short or not sub_ok
				step()
			end)
		end
		step()
	end)
end

return session_tail
