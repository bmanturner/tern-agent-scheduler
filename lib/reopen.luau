--!strict
-- lib/reopen.luau : the host `reopen` filter. When Tern reopens an omp chat (after a restart, or in a fork) whose
-- session lives in a run's session dir, the chat reopens with the run's own omp settings (session dir, approval
-- mode, config, --allow-home) and without the run's `@…/prompt.md`, so the prompt isn't sent again. Tern appends
-- the flag (--resume/--restore/--fork) and the session file to the returned command.
-- A run launched with `--session-id` must never come back with it: omp refuses it next to the flag Tern appends and
-- exits. When the run's own command can't be built (omp not resolved yet, a path that can't be quoted), Tern's
-- command is returned without the id and without the run's attachments and positional prompt.
local const = require("./const")
local ledger = require("./ledger")
local bins = require("./bins")
local launcher = require("./launcher")

local reopen = {}

-- The run's omp writes its session under `<data>/runs/<job>/<run>/session/` (its --session-dir).
local SESSION_PAT = "/runs/(j_[%w]+)/(r_[%w_]+)/session/"

local function warn(...: any)
	local args = table.pack(...)
	pcall(function()
		(tern :: any).log.warn(table.unpack(args, 1, args.n))
	end)
end

-- One argument for the reopen command line: unchanged when it holds only [%w%-%._/@:=+,],
-- else single-quoted. nil when it holds a single quote or a control character (no portable quoting).
function reopen.quote(s: string): string?
	if s:find("[%c']") then
		return nil
	end
	if s:find("^[%w%-%._/@:=+,]+$") then
		return s
	end
	return "'" .. s .. "'"
end

-- Splits a POSIX shell command line into its words: separated by blanks, '…' taken literally, "…" with `\`
-- escaping " \ $ ` (and a line break), `\` escaping the next character elsewhere. nil for a line that holds
-- anything a shell would expand or run (`$`, a backquote, `;` `|` `&` `<` `>` `(` `)`, globs, braces, `!`, a leading
-- `~` `#` `=`) or an unclosed quote: such a line can't be rebuilt word by word.
function reopen.words(line: string): { string }?
	local out: { string } = {}
	local cur: { string } = {}
	local in_word = false
	local i, n = 1, #line
	while i <= n do
		local c = line:sub(i, i)
		if c == "'" then
			local close = line:find("'", i + 1, true)
			if close == nil then
				return nil
			end
			table.insert(cur, line:sub(i + 1, close - 1))
			in_word, i = true, close + 1
		elseif c == '"' then
			local j = i + 1
			local closed = false
			while j <= n do
				local d = line:sub(j, j)
				if d == '"' then
					closed = true
					break
				elseif d == "\\" then
					local e = line:sub(j + 1, j + 1)
					if e == '"' or e == "\\" or e == "$" or e == "`" then
						table.insert(cur, e)
						j += 2
					elseif e == "\n" then
						j += 2
					else
						table.insert(cur, "\\")
						j += 1
					end
				elseif d == "$" or d == "`" then
					return nil
				else
					table.insert(cur, d)
					j += 1
				end
			end
			if not closed then
				return nil
			end
			in_word, i = true, j + 1
		elseif c == "\\" then
			if i == n then
				return nil
			end
			local e = line:sub(i + 1, i + 1)
			if e ~= "\n" then
				table.insert(cur, e)
				in_word = true
			end
			i += 2
		elseif c == " " or c == "\t" or c == "\n" then
			if in_word then
				table.insert(out, table.concat(cur))
				cur, in_word = {}, false
			end
			i += 1
		elseif c:find("[%$`;|&<>()*?%[{}!]") ~= nil or (not in_word and (c == "~" or c == "#" or c == "=")) then
			return nil
		else
			table.insert(cur, c)
			in_word, i = true, i + 1
		end
	end
	if in_word then
		table.insert(out, table.concat(cur))
	end
	return out
end

-- Tern's own command for a pinned run, without `--session-id <id>` and without the run's attachments
-- (`@<run dir>/…`: prompt.md, trigger.md, images) and fixed positional prompt, so omp resumes instead of exiting
-- and the prompt isn't sent again. A command that can't be split into words loses only the id, cut from its text.
function reopen.without_run_args(command: string, run_dir: string, id: string): string
	local ws = reopen.words(command)
	if ws ~= nil then
		local attached = "@" .. run_dir .. "/"
		local quoted: { string } = {}
		local k = 1
		while k <= #ws do
			local w = ws[k]
			if w == "--session-id" then
				k += 2
			else
				if w:sub(1, 13) ~= "--session-id=" and w:sub(1, #attached) ~= attached and w ~= const.FIXED_POSITIONAL then
					local q = reopen.quote(w)
					if q == nil then
						quoted = {}
						break
					end
					table.insert(quoted, q)
				end
				k += 1
			end
		end
		if #quoted > 0 then
			return table.concat(quoted, " ")
		end
	end
	for _, form in ipairs({ " --session-id " .. id, " --session-id '" .. id .. "'", ' --session-id "' .. id .. '"', " --session-id=" .. id, " '--session-id' '" .. id .. "'" }) do
		local s, e = command:find(form, 1, true)
		if s ~= nil and e ~= nil then
			return command:sub(1, s - 1) .. command:sub(e + 1)
		end
	end
	if command:find("--session-id", 1, true) ~= nil then
		warn("tern-agent-scheduler: reopen: can't take the session id out of the command")
	end
	return command
end

-- A run that ignores its folder's omp settings (`--untrusted-project`) must start omp outside that folder: omp reads
-- the folder's .env from where it starts, and Tern reopens the chat where omp moved to (its --cwd). So its command
-- starts through `sh`, which changes to the run dir and execs the rest; Tern appends the flag and the session, which
-- reach omp through "$@". Every word is plain or single-quoted, which every shell reads alike. Idempotent: Tern hands
-- the filter its last result as the next `ev.command`.
local CD_SCRIPT = 'cd "$1" && shift && exec "$@"'

function reopen.in_dir(dir: string, command: string): string?
	local q = reopen.quote(dir)
	if q == nil then
		return nil
	end
	local prefix = "/bin/sh -c '" .. CD_SCRIPT .. "' sh " .. q .. " "
	if command:sub(1, #prefix) == prefix then
		return command
	end
	return prefix .. command
end

-- The `reopen` filter: the run's omp command (Tern appends the flag and the session), or nil to keep Tern's.
function reopen.command(ev: any): string?
	local cmd = reopen.run_command(ev)
	if type(ev) ~= "table" or ev.agent ~= "omp" or type(ev.session) ~= "string" then
		return cmd
	end
	local job, run_id = (ev.session :: string):match(SESSION_PAT)
	local run: any = if run_id ~= nil then ledger.get(run_id) else nil
	if run == nil or tostring(run.job_id) ~= job or run.untrusted_project ~= true then
		return cmd
	end
	local base = cmd or (if type(ev.command) == "string" and string.find(ev.command, "%S") ~= nil then ev.command else nil)
	if base == nil then
		return nil
	end
	local wrapped = reopen.in_dir(launcher.resume_dir(run), base)
	if wrapped == nil then
		warn("tern-agent-scheduler: reopen: can't quote the run dir for", run_id)
	end
	return wrapped
end

-- The run's own omp command, before reopen.command moves an untrusted run's start out of its folder.
function reopen.run_command(ev: any): string?
	if type(ev) ~= "table" or ev.agent ~= "omp" or type(ev.session) ~= "string" then
		return nil
	end
	local job, run_id = (ev.session :: string):match(SESSION_PAT)
	if job == nil or run_id == nil then
		return nil
	end
	local run: any = ledger.get(run_id)
	if run == nil or tostring(run.job_id) ~= job then
		return nil
	end
	local b = bins.get()
	if b == nil then
		warn("tern-agent-scheduler: reopen: omp not resolved yet")
	else
		local quoted: { string }? = {}
		for _, a in launcher.resume_args(run, b) do
			local q = reopen.quote(a)
			if q == nil then
				warn("tern-agent-scheduler: reopen: can't quote the command for", run_id)
				quoted = nil
				break
			end
			table.insert(quoted :: { string }, q)
		end
		if quoted ~= nil then
			return table.concat(quoted, " ")
		end
	end
	-- Tern's command (an unpinned run's never holds the session id, so it is kept as it is)
	if run.session_pinned ~= true or type(run.session_id) ~= "string" then
		return nil
	end
	local command: string? = nil
	if type(ev.command) == "string" and string.find(ev.command, "%S") ~= nil then
		command = ev.command
	elseif type(ev.line) == "string" and string.find(ev.line, "%S") ~= nil then
		command = ev.line
	end
	local run_dir = (ev.session :: string):match("^(.*/runs/j_[%w]+/r_[%w_]+)/session/")
	if command == nil or run_dir == nil then
		return nil
	end
	return reopen.without_run_args(command, run_dir, run.session_id)
end

return reopen
