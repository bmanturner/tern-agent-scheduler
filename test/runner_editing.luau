-- Native editing in the manager (0.15): Tern's `edit` and `undo` events on the form's and Settings' text fields,
-- the key path for viewers with Native composer editing off, the field's focus, saved state v2 (and 0.14's), unmount.
tern.ui = {
	span = function(t, s) return { t = t, s = s } end,
	node = function(k, p, c) return { k = k, p = p, c = c } end,
	el = function(k, p, c) return { k = k, p = p, c = c } end,
	text = function(spans) return { k = "text", p = {}, c = spans } end,
	rule = function(spans) return { k = "rule", p = {}, c = spans } end,
	col = function(c) return { k = "col", p = {}, c = c } end,
	row = function(c) return { k = "row", p = {}, c = c } end,
	badge = function(label, tone) return { k = "badge", p = { label = label, tone = tone }, c = {} } end,
	button = function(text, p) local q = p or {}; q.text = text; return { k = "button", p = q, c = {} } end,
}
local textfield, C, F = __mods.textfield, __mods.mgr_common, __mods.mgr_form
local jobs, runner = __mods.jobs, __mods.runner

local function edit(from, to, text, cursor, len)
	return fake.edit_event(C.FIELD_ID, from, to, text, cursor, len)
end
local UNDO = fake.undo_event(C.FIELD_ID)
local function key(name, text, mods)
	local m = mods or {}
	return { name = name, text = text, ctrl = m.ctrl == true, alt = m.alt == true, shift = m.shift == true, meta = m.meta == true }
end

-- ---------- textfield: UTF-16 offsets, folding, stale edits ----------
local f = textfield.new("a\u{1F600}b")
assert(textfield.len16(f) == 4, "an emoji counts 2 UTF-16 units")
assert(textfield.event(f, edit(3, 3, "", 3, 4), false) and f.cur == 5 and f.text == "a\u{1F600}b", "a click after the emoji")
textfield.event(f, edit(3, 3, "\u{E9}", 4, 4), false)
assert(f.text == "a\u{1F600}\u{E9}b" and f.cur == 7 and textfield.utf16(f) == 4, "insert after the emoji: " .. f.text)
textfield.event(f, edit(2, 2, "", 2, 5), false)
assert(f.cur == 1, "a caret inside the surrogate pair lands before the emoji")
assert(not textfield.event(f, edit(0, 0, "x", 1, 99), false) and f.text == "a\u{1F600}\u{E9}b", "an edit against other text is dropped")
local one = textfield.new("")
textfield.event(one, edit(0, 0, "one\ntwo", 7, 0), false)
assert(one.text == "one two" and one.cur == 7, "a single-line field folds newlines")
local multi = textfield.new("")
textfield.event(multi, edit(0, 0, "a\r\nb", 4, 0), true)
assert(multi.text == "a\nb" and multi.cur == 3, "a multi-line field keeps one \\n: " .. multi.text)
print("PASS edit events count UTF-16 units, fold newlines in one-line fields and drop stale edits")

-- ---------- the manager: a New form's Name edited natively ----------
F.refresh_roles = function(_state) end
fake.dirs["/home/u/proj"] = true
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))
runner.load()
local manager = __mods.manager
local frames = {}
local renders = {}
local function block_cx(pane)
	return {
		pane = pane,
		cols = 100,
		render = function() renders[pane] = (renders[pane] or 0) + 1 end,
		status = function() end,
		frame = function(_self, ops)
			local t = ops[1][2]
			table.insert(frames, if t == tern.json.null then "null" else t)
		end,
	}
end
local function find(node, kind)
	if type(node) ~= "table" then
		return nil
	end
	if node.k == kind then
		return node
	end
	for _, c in node.c or {} do
		local hit = find(c, kind)
		if hit ~= nil then
			return hit
		end
	end
	return nil
end

local st = manager.init(block_cx(51), { "new", "/home/u/proj" }, nil)
local form = st.form
assert(st.mode == "form" and form.editing == nil and form.focus == "name", "a New form opens on Name, with no card over the page")
manager.key(st, key("enter"), st.cx)
assert(form.editing ~= nil and form.editing.row == "name", "Enter opens Name's card")
local v = manager.view(st, st.cx)
manager.view(st, st.cx)
local input = find(v.main, "input")
assert(input ~= nil and input.p.key == "text" and input.p.text == "", "Name is a real input in the editor card")
-- Tern drops a key that arrives while a field takes the focus: the field opened by a key waits for the keys to pause.
assert(#frames == 0, "no focus while the keys come: " .. table.concat(frames, ","))
fake.advance(C.FOCUS_QUIET_MS)
assert(#frames == 1 and frames[1] == C.FIELD_ID, "the field is focused once: " .. table.concat(frames, ","))
print("PASS a text row opens as a focused input in the editor card")

manager.event(st, edit(0, 0, "Nightly report", 14, 0), st.cx)
assert(form.name.text == "Nightly report" and form.name.cur == 14, "typed text arrives as an edit")
manager.event(st, edit(7, 7, "", 7, 14), st.cx)
assert(form.name.text == "Nightly report" and form.name.cur == 7, "a click moves the caret")
manager.event(st, edit(8, 14, "digest", 14, 14), st.cx)
assert(form.name.text == "Nightly digest" and form.name.cur == 14, "typing over a selection replaces it")
manager.event(st, edit(0, 8, "", 0, 14), st.cx)
assert(form.name.text == "digest" and form.name.cur == 0, "a word delete")
manager.event(st, edit(0, 0, "x", 1, 99), st.cx)
assert(form.name.text == "digest", "a stale edit changes nothing")
manager.key(st, key("end"), st.cx)
manager.key(st, key("s", "s"), st.cx)
assert(form.name.text == "digests" and form.name.cur == 7, "keys still type at the caret")
assert(input.p.cursor == 0 and find(manager.view(st, st.cx).main, "input").p.cursor == 7, "the view's caret follows")
print("PASS edit events insert, replace and delete text and move the caret")

local undone = {}
for _ = 1, 5 do
	manager.event(st, UNDO, st.cx)
	table.insert(undone, form.name.text .. "@" .. form.name.cur)
end
print("undo steps: " .. table.concat(undone, " | "))
assert(form.name.text == "", "undo goes back to the empty name")
print("PASS undo steps back through edits and typing")

-- ---------- native editing off: every key reaches the key path ----------
for _, ch in { "D", "a", "i", "l", "y", " ", "s", "y", "n", "c" } do
	manager.key(st, key(if ch == " " then "space" else ch, ch), st.cx)
end
assert(form.name.text == "Daily sync", "typed: " .. form.name.text)
manager.key(st, key("backspace"), st.cx)
manager.key(st, key("backspace"), st.cx)
assert(form.name.text == "Daily sy", "backspace")
manager.key(st, key("backspace", nil, { alt = true }), st.cx)
assert(form.name.text == "Daily ", "word delete by key: [" .. form.name.text .. "]")
manager.key(st, key("z", nil, { meta = true }), st.cx)
assert(form.name.text == "Daily sy", "⌘Z by key undoes the word delete")
manager.key(st, key("z", nil, { ctrl = true }), st.cx)
assert(form.name.text == "Daily sync", "⌃Z undoes both backspaces at once")
manager.key(st, key("z", nil, { ctrl = true }), st.cx)
assert(form.name.text == "Daily ", "then the typed word")
manager.key(st, key("z", nil, { ctrl = true }), st.cx)
assert(form.name.text == "", "then the word before it")
for _, ch in { "W", "e", "e", "k", "l", "y" } do
	manager.key(st, key(ch, ch), st.cx)
end
manager.key(st, key("enter"), st.cx)
assert(form.editing == nil and form.name.text == "Weekly", "enter keeps the name")
manager.view(st, st.cx)
assert(frames[#frames] == "null", "the focus goes once the card closes")
print("PASS the key path types, deletes and undoes with native editing off")

-- ---------- the edit card's Done and Revert, for a pointer or a touch ----------
local function card_button(act)
	local function walk(n)
		if type(n) ~= "table" then return nil end
		if n.k == "button" and n.p and n.p.actions and n.p.actions.click == act then return n end
		for _, c in n.c or {} do
			local hit = walk(c)
			if hit then return hit end
		end
		return nil
	end
	return walk(manager.view(st, st.cx).main)
end
manager.event(st, { ev = "activate", item = "name" }, st.cx)
assert(form.editing ~= nil and form.editing.row == "name", "a click on Name opens its card")
local name_input = find(manager.view(st, st.cx).main, "input")
assert(name_input.p.variant == "field" and name_input.p.mono == false, "Name edits in the row's own face, not mono")
assert(card_button("field_done") ~= nil and card_button("field_revert") ~= nil, "the card has Done and Revert buttons")
manager.event(st, edit(6, 6, " digest", 13, 6), st.cx)
manager.event(st, { ev = "action", act = "field_revert" }, st.cx)
assert(form.editing == nil and form.name.text == "Weekly", "Revert drops the edit: " .. form.name.text)
manager.event(st, { ev = "activate", item = "name" }, st.cx)
manager.event(st, edit(6, 6, " digest", 13, 6), st.cx)
manager.event(st, { ev = "action", act = "field_done" }, st.cx)
assert(form.editing == nil and form.name.text == "Weekly digest", "Done keeps the edit: " .. form.name.text)
manager.event(st, { ev = "activate", item = "prompt" }, st.cx)
manager.event(st, edit(0, 0, "Sum up the week.", 16, 0), st.cx)
manager.event(st, { ev = "action", act = "field_revert" }, st.cx)
assert(form.editing == nil and form.prompt.text == "", "Revert on the prompt needs no second press")
textfield.set(form.name, "Weekly") -- the saved-state checks below start from this name
print("PASS the edit card's Done keeps the edit and Revert drops it")

-- ---------- Settings text rows take edit events too ----------
local form_name = form.name.text
st.sheet = { kind = "settings", editing = { row = "omp_path", initial = "" }, field = textfield.new("") }
manager.event(st, edit(0, 0, "/opt/omp", 8, 0), st.cx)
assert(st.sheet.field.text == "/opt/omp" and form.name.text == form_name, "the Settings field takes the edit")
manager.event(st, UNDO, st.cx)
assert(st.sheet.field.text == "", "and the undo")
st.sheet = nil
print("PASS Settings text fields edit natively")

local session0 = jobs.settings().session_name
st.sheet = { kind = "settings", focus = "session_name", warnings = {} }
manager.event(st, { ev = "activate", item = "session_name" }, st.cx)
local len0 = textfield.len16(st.sheet.field)
manager.event(st, edit(len0, len0, " two", len0 + 4, len0), st.cx)
manager.event(st, { ev = "action", act = "field_revert" }, st.cx)
assert(st.sheet.editing == nil and jobs.settings().session_name == session0, "Cancel leaves the setting")
manager.event(st, { ev = "activate", item = "session_name" }, st.cx)
manager.event(st, edit(len0, len0, " two", len0 + 4, len0), st.cx)
manager.event(st, { ev = "action", act = "field_done" }, st.cx)
assert(st.sheet.editing == nil and jobs.settings().session_name == tostring(session0 or "Scheduled runs") .. " two", "Save applies it: " .. tostring(jobs.settings().session_name))
st.sheet = nil
print("PASS Settings' card saves on Save and keeps the setting on Cancel")

-- ---------- saved state v2 ----------
manager.event(st, { ev = "activate", id = "main.prefs", item = "when" }, st.cx)
assert(form.editing ~= nil and form.editing.row == "when", "When is being edited")
local initial = form.editing.initial
manager.event(st, edit(0, textfield.len16(form.when), "daily 07:00", 5, textfield.len16(form.when)), st.cx)
local saved = tern.json.decode(tern.json.encode(manager.save(st)))
assert(saved.sv == 2 and saved.mode == "list" and type(saved.folds) == "table", "v2 keeps the 0.14 keys")
assert(saved.form.name == "Weekly" and saved.form.when == "daily 07:00", "the form's text")
assert(saved.form.editing.row == "when" and saved.form.editing.initial == initial and saved.form.carets.when == 5, "and its editing state")
print("PASS save writes sv 2 with the 0.14 keys and the editing state")

frames = {}
local st2 = manager.init(block_cx(52), { "new", "/home/u/proj" }, saved)
local f2 = st2.form
assert(st2.mode == "form" and f2.name.text == "Weekly" and f2.when.text == "daily 07:00", "sv 2 restores the form")
assert(f2.editing ~= nil and f2.editing.row == "when" and f2.editing.initial == initial, "with When still being edited")
assert(f2.when.cur == 5 and f2.focus == "when", "the caret where it was")
manager.view(st2, st2.cx)
assert(frames[#frames] == C.FIELD_ID, "and the field focused")
manager.key(st2, key("escape"), st2.cx)
assert(f2.editing == nil and f2.when.text == initial, "esc still reverts to the text the edit began with")
print("PASS sv 2 round-trips the open edit and the caret")

-- 0.14's init reads only the keys it knows: strip the v2 ones.
local old_view = tern.json.decode(tern.json.encode(saved))
old_view.sv = nil
old_view.form.focus = nil
old_view.form.editing = nil
old_view.form.carets = nil
local st3 = manager.init(block_cx(53), { "new", "/home/u/proj" }, old_view)
local f3 = st3.form
assert(st3.mode == "form" and f3.name.text == "Weekly" and f3.when.text == "daily 07:00", "a v2 form restores without its v2 keys")
assert(f3.editing == nil and f3.when.cur == #"daily 07:00", "as 0.14 restores it: no edit open, carets at the end")
print("PASS a v2 state read as 0.14 reads it still restores the form")

local v014 = {
	mode = "list",
	folds = { results = true },
	form = { title = "New job", name = "Backlog", prompt = "Tidy the backlog", when = "fridays 16:00", folder = "/home/u/proj", page = "job" },
}
local st4 = manager.init(block_cx(54), { "list" }, v014)
assert(st4.mode == "form" and st4.form.name.text == "Backlog" and st4.form.prompt.text == "Tidy the backlog", "0.14 state restores")
assert(st4.folds.results == true and st4.form.editing == nil, "folds kept, no edit open")
local again = manager.save(st4)
assert(again.sv == 2 and again.form.name == "Backlog" and again.folds.results == true, "and saves as v2")
print("PASS 0.14 saved state restores and saves as v2")

-- ---------- unmount ends the subscription ----------
local live = table.find(runner.managers(), "54") ~= nil
local before = renders[54] or 0
runner.changed()
local rendered = (renders[54] or 0) > before
manager.unmount(st4, st4.cx)
before = renders[54] or 0
runner.changed()
assert(live and rendered, "a mounted manager re-renders on changes")
assert(st4.unmounted == true and st4.token == nil and renders[54] == before and table.find(runner.managers(), "54") == nil, "unmount unsubscribes and unregisters")
print("PASS unmount unsubscribes the manager")

-- ---------- typing straight onto a focused text row ----------
-- The first key opens the row's card; the field takes the focus only once the keys pause (a key that arrives while
-- it does is lost in Tern), so every key in the run reaches the key handler and lands in order.
fake.advance(C.FOCUS_QUIET_MS) -- the managers above settle their own focus first
frames = {}
local st5 = manager.init(block_cx(55), { "new", "/home/u/proj" }, nil)
local f5 = st5.form
assert(f5.focus == "name" and f5.editing == nil, "Name focused, no card")
manager.view(st5, st5.cx)
local typed = "Find out why it fails"
for i = 1, #typed do
	local ch = string.sub(typed, i, i)
	manager.key(st5, key(if ch == " " then "space" else ch, ch), st5.cx)
	manager.view(st5, st5.cx) -- a render between keys, as Tern does
	fake.advance(5)
end
assert(f5.editing ~= nil and f5.editing.row == "name" and f5.name.text == typed, "every key landed in order: " .. f5.name.text)
assert(#frames == 0, "no focus while the keys come: " .. table.concat(frames, ","))
fake.advance(C.FOCUS_QUIET_MS)
assert(#frames == 1 and frames[1] == C.FIELD_ID, "then the field takes the focus once: " .. table.concat(frames, ","))
manager.key(st5, key("enter"), st5.cx)
manager.view(st5, st5.cx)
assert(f5.editing == nil and f5.name.text == typed and frames[#frames] == "null", "Enter keeps the name and ends the focus")
-- Enter then typing at once: the same wait, so the first keys after Enter aren't lost either.
frames = {}
manager.key(st5, key("down"), st5.cx)
manager.key(st5, key("enter"), st5.cx)
assert(f5.editing ~= nil and f5.editing.row == "prompt", "Enter opens the prompt")
manager.view(st5, st5.cx)
for _, ch in { "F", "i", "x", " ", "i", "t" } do
	manager.key(st5, key(if ch == " " then "space" else ch, ch), st5.cx)
	manager.view(st5, st5.cx)
end
assert(f5.prompt.text == "Fix it" and #frames == 0, "typed after Enter: " .. f5.prompt.text)
fake.advance(C.FOCUS_QUIET_MS)
assert(#frames == 1 and frames[1] == C.FIELD_ID, "then focused")
F.cancel(st5)
print("PASS keys typed onto a row or right after Enter land in order; the field takes the focus when they pause")
