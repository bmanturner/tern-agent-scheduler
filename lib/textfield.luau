--!strict
-- A program-owned text field for host blocks: text plus a byte cursor kept on UTF-8 boundaries.
-- Movement is by codepoint; `utf16` converts the cursor for the `cursor` prop of `input`/`editor`.
-- Every mutator returns true when the text or the cursor changed. `key` (the key path) and `event` (Tern's native
-- editing: `edit` and `undo` events) both record undo steps.

local textfield = {}

-- One undo step: the text and caret before a change.
export type Step = { text: string, cur: number }

-- `undo`: the steps of the current edit, oldest first; `run`: the kind of change ("type", "del") the last step
-- groups, so a typed word undoes at once.
export type Field = { text: string, cur: number, undo: { Step }?, run: string? }

local NL = 10
local UNDO_MAX = 100

-- True when byte `i` (1-based) is a UTF-8 continuation byte.
local function is_cont(s: string, i: number): boolean
	local b = string.byte(s, i)
	return b ~= nil and b >= 0x80 and b < 0xC0
end

-- Cursor (byte offset) of the codepoint boundary before `cur`.
local function prev_boundary(s: string, cur: number): number
	if cur <= 0 then
		return 0
	end
	local i = cur -- 1-based index of the byte just before the cursor
	while i > 1 and is_cont(s, i) do
		i -= 1
	end
	return i - 1
end

-- Cursor (byte offset) of the codepoint boundary after `cur`.
local function next_boundary(s: string, cur: number): number
	local n = #s
	if cur >= n then
		return n
	end
	local i = cur + 2 -- 1-based index of the byte after the one at the cursor
	while i <= n and is_cont(s, i) do
		i += 1
	end
	return i - 1
end

-- Byte offset where the line holding `cur` starts.
local function line_start_of(s: string, cur: number): number
	local i = cur
	while i > 0 and string.byte(s, i) ~= NL do
		i -= 1
	end
	return i
end

-- Byte offset where the line holding `cur` ends (before its newline, or the end of the text).
local function line_end_of(s: string, cur: number): number
	local n = #s
	local i = cur
	while i < n and string.byte(s, i + 1) ~= NL do
		i += 1
	end
	return i
end

-- Codepoints between byte offsets `from` and `to`.
local function count_cps(s: string, from: number, to: number): number
	local n = 0
	for i = from + 1, to do
		if not is_cont(s, i) then
			n += 1
		end
	end
	return n
end

-- Byte offset `cols` codepoints after `from`, stopping at `limit`.
local function advance(s: string, from: number, cols: number, limit: number): number
	local cur = from
	for _ = 1, cols do
		if cur >= limit then
			break
		end
		cur = next_boundary(s, cur)
	end
	return math.min(cur, limit)
end

-- UTF-16 units from the start of `s` to byte offset `stop` (codepoints above 0xFFFF, 4-byte UTF-8, count 2).
local function units_to(s: string, stop: number): number
	local n = 0
	for i = 1, stop do
		local b = string.byte(s, i) :: number
		if b < 0x80 or b >= 0xC0 then
			n += if b >= 0xF0 then 2 else 1
		end
	end
	return n
end

-- Byte offset of UTF-16 offset `u` in `s`, clamped to the text; inside a surrogate pair, its codepoint's start.
local function byte_at(s: string, u: number): number
	local n = 0
	local i = 0
	local len = #s
	while i < len and n < u do
		local b = string.byte(s, i + 1) :: number
		local w = if b >= 0xF0 then 2 else 1
		if n + w > u then
			break
		end
		n += w
		i = next_boundary(s, i)
	end
	return i
end

-- Text a single-line field takes: newlines fold into spaces. A multi-line field keeps them as \n.
local function fold(text: string, multiline: boolean): string
	if multiline then
		return (string.gsub(text, "\r\n?", "\n"))
	end
	local t = string.gsub(text, "\r\n", " ")
	return (string.gsub(t, "[\r\n]", " "))
end

local function set(f: Field, text: string, cur: number): boolean
	if f.text == text and f.cur == cur then
		return false
	end
	f.text = text
	f.cur = cur
	return true
end

function textfield.new(text: string?): Field
	local t = text or ""
	return { text = t, cur = #t }
end

function textfield.insert(f: Field, s: string): boolean
	if s == "" then
		return false
	end
	local t = f.text
	return set(f, string.sub(t, 1, f.cur) .. s .. string.sub(t, f.cur + 1), f.cur + #s)
end

function textfield.backspace(f: Field): boolean
	if f.cur <= 0 then
		return false
	end
	local p = prev_boundary(f.text, f.cur)
	return set(f, string.sub(f.text, 1, p) .. string.sub(f.text, f.cur + 1), p)
end

function textfield.delete(f: Field): boolean
	if f.cur >= #f.text then
		return false
	end
	local n = next_boundary(f.text, f.cur)
	return set(f, string.sub(f.text, 1, f.cur) .. string.sub(f.text, n + 1), f.cur)
end

function textfield.left(f: Field): boolean
	return set(f, f.text, prev_boundary(f.text, f.cur))
end

function textfield.right(f: Field): boolean
	return set(f, f.text, next_boundary(f.text, f.cur))
end

local function is_space(b: number?): boolean
	return b == 32 or b == 9 or b == 10 or b == 13
end

-- Deletes the word before the cursor and the whitespace after it (alt+backspace).
function textfield.word_back(f: Field): boolean
	local s = f.text
	local i = f.cur
	while i > 0 and is_space(string.byte(s, i)) do
		i -= 1
	end
	while i > 0 and not is_space(string.byte(s, i)) do
		i -= 1
	end
	-- Stops after an ASCII whitespace byte or at 0, so `i` is a boundary.
	return set(f, string.sub(s, 1, i) .. string.sub(s, f.cur + 1), i)
end

function textfield.line_start(f: Field, multiline: boolean?): boolean
	return set(f, f.text, if multiline then line_start_of(f.text, f.cur) else 0)
end

function textfield.line_end(f: Field, multiline: boolean?): boolean
	return set(f, f.text, if multiline then line_end_of(f.text, f.cur) else #f.text)
end

-- Same codepoint column on the previous line, clamped to its length; no-op on the first line.
function textfield.up(f: Field): boolean
	local s = f.text
	local ls = line_start_of(s, f.cur)
	if ls == 0 then
		return false
	end
	local col = count_cps(s, ls, f.cur)
	local prev_end = ls - 1 -- before the newline at byte `ls`
	local prev_start = line_start_of(s, prev_end)
	return set(f, s, advance(s, prev_start, col, prev_end))
end

-- Same codepoint column on the next line, clamped to its length; no-op on the last line.
function textfield.down(f: Field): boolean
	local s = f.text
	local le = line_end_of(s, f.cur)
	if le >= #s then
		return false
	end
	local col = count_cps(s, line_start_of(s, f.cur), f.cur)
	local next_start = le + 1 -- after the newline at byte `le + 1`
	return set(f, s, advance(s, next_start, col, line_end_of(s, next_start)))
end

-- Replaces the text and puts the cursor at the end.
function textfield.set(f: Field, text: string)
	f.text = text
	f.cur = #text
end

-- Puts the caret at byte offset `cur`, clamped to the text and moved back onto a codepoint boundary.
function textfield.place(f: Field, cur: number)
	local c = math.clamp(math.floor(cur), 0, #f.text)
	while c > 0 and is_cont(f.text, c + 1) do
		c -= 1
	end
	f.cur = c
end

-- Call after a change: records `text` and `cur` (from before it) as an undo step. Changes of the same `run` kind in
-- a row share the step of the first; nil always starts one.
function textfield.record(f: Field, text: string, cur: number, run: string?)
	if f.text == text then
		return
	end
	if run == nil or f.run ~= run then
		local u = f.undo or {}
		f.undo = u
		table.insert(u, { text = text, cur = cur })
		if #u > UNDO_MAX then
			table.remove(u, 1)
		end
	end
	f.run = run
end

-- Steps back to the text before the last recorded change. False with nothing to undo.
function textfield.undo(f: Field): boolean
	f.run = nil
	local u = f.undo
	if u == nil then
		return false
	end
	local step = table.remove(u)
	if step == nil then
		return false
	end
	f.text = step.text
	textfield.place(f, step.cur)
	return true
end

-- Drops the undo steps: a new edit of the field starts.
function textfield.forget(f: Field)
	f.undo = nil
	f.run = nil
end

-- The text's length in UTF-16 code units, as Tern measures `len` in an `edit` event.
function textfield.len16(f: Field): number
	return units_to(f.text, #f.text)
end

-- Applies a native-editing event: `edit` replaces UTF-16 `from..to` with `text` and puts the caret at `cursor` (a
-- click, a selection's typing, ⌥⌫, a wrapped-line ↑/↓, autocorrect or dictation); `undo` steps back. An `edit`
-- measured against other text than the field's (`len`) is dropped, as Tern sends it again. Single-line fields fold
-- newlines into spaces. Returns whether the text or the caret changed.
function textfield.event(f: Field, ev: UiEvent, multiline: boolean): boolean
	if ev.ev == "undo" then
		return textfield.undo(f)
	elseif ev.ev ~= "edit" then
		return false
	end
	local s = f.text
	local from16, to16 = ev.from, ev.to
	if type(from16) ~= "number" or type(to16) ~= "number" or ev.len ~= units_to(s, #s) then
		return false
	end
	local a = byte_at(s, math.min(from16, to16))
	local b = byte_at(s, math.max(from16, to16))
	local raw: string = if type(ev.text) == "string" then ev.text else ""
	local ins = fold(raw, multiline)
	local text = string.sub(s, 1, a) .. ins .. string.sub(s, b + 1)
	-- Folding can change the length, and with it where Tern's caret lands: then the caret goes after the insert.
	local cur = if ins == raw and type(ev.cursor) == "number" then byte_at(text, ev.cursor) else a + #ins
	local cur0 = f.cur
	local changed = set(f, text, cur)
	if text ~= s then
		textfield.record(f, s, cur0, nil)
	else
		f.run = nil
	end
	return changed
end

-- The key's change to the field, without undo bookkeeping.
local function key_change(f: Field, k: Key, multiline: boolean): boolean
	local name = k.name
	if name == "backspace" then
		return if k.alt then textfield.word_back(f) else textfield.backspace(f)
	elseif name == "delete" then
		return textfield.delete(f)
	elseif name == "left" then
		return if k.meta then textfield.line_start(f, multiline) else textfield.left(f)
	elseif name == "right" then
		return if k.meta then textfield.line_end(f, multiline) else textfield.right(f)
	elseif name == "home" then
		return textfield.line_start(f, multiline)
	elseif name == "end" then
		return textfield.line_end(f, multiline)
	elseif multiline and name == "up" then
		return textfield.up(f)
	elseif multiline and name == "down" then
		return textfield.down(f)
	end
	local text = k.text
	if text ~= nil and text ~= "" and (name == "paste" or not (k.ctrl or k.meta)) then
		return textfield.insert(f, fold(text, multiline))
	end
	return false
end

-- Editing keys for a field (backspace, delete, movement, typed and pasted text, ⌃Z/⌘Z undo). Single-line
-- fields fold newlines into spaces. Returns whether anything changed.
function textfield.key(f: Field, k: Key, multiline: boolean): boolean
	local name = k.name
	if name == "z" and (k.ctrl or k.meta) and not k.shift and not k.alt then
		-- ⌃Z/⌘Z reaches the key path when Tern's native editing (or its `undo`) is off.
		return textfield.undo(f)
	end
	local text0, cur0 = f.text, f.cur
	local changed = key_change(f, k, multiline)
	if f.text ~= text0 then
		local typed = k.text
		local run: string? = if (name == "backspace" and not k.alt) or name == "delete"
			then "del"
			elseif name ~= "paste" and typed ~= nil and typed ~= ""
			then "type"
			else nil
		textfield.record(f, text0, cur0, run)
		-- A typed space or newline ends the word: the next one is a step of its own.
		if run == "type" and string.find(typed :: string, "%s$") ~= nil then
			f.run = nil
		end
	elseif changed then
		f.run = nil
	end
	return changed
end

-- The cursor in UTF-16 code units (codepoints above 0xFFFF, 4-byte UTF-8, count 2).
function textfield.utf16(f: Field): number
	return units_to(f.text, f.cur)
end

return textfield
