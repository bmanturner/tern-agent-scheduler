-- The selected row stays in view (0.18.1): the timeline's lists scroll with `main`, so Tern's own `selected` scrolling
-- (lists with `max` only) never moves them; the manager sends a `reveal` op for each new selection, from keys and
-- clicks, in both layouts and the split, and sends nothing while the selection stays put.
tern.ui = setmetatable({
	span = function(t, s) return { t = t, s = s } end,
	node = function(k, p, c) return { k = k, p = p or {}, c = c } end,
	el = function(k, p, c) return { k = k, p = p or {}, c = c } end,
	text = function(spans) return { k = "text", p = {}, c = spans } end,
	rule = function(spans) return { k = "rule", p = {}, c = spans } end,
	col = function(c) return { k = "col", p = {}, c = c } end,
	row = function(c) return { k = "row", p = {}, c = c } end,
	badge = function(label, tone) return { k = "badge", p = { label = label, tone = tone }, c = {} } end,
	button = function(text, p) local q = p or {}; q.text = text; return { k = "button", p = q, c = {} } end,
}, { __index = function(_, k) return function() return { k = k, p = {}, c = {} } end end })
local jobs, runner = __mods.jobs, __mods.runner
local C, L = __mods.mgr_common, __mods.mgr_list
local manager = __mods.manager
fake.dirs["/home/u/proj"] = true
fake.set_wall(fake.chicago(2026, 10, 12, 10, 0, 0))
runner.load()
local now = os.time()
for i = 1, 14 do
	assert(jobs.create({ name = string.format("Job %02d", i), when = string.format("every %dh", i % 5 + 1), cwd = "/home/u/proj" }, "review", "user", now))
end

local reveals = {}
local cx = {
	pane = 61,
	cols = 100,
	render = function() end,
	status = function() end,
	frame = function(_self, ops)
		for _, op in ops do
			if op[1] == "reveal" then table.insert(reveals, op) end
		end
	end,
}
local function key(name, text, mods)
	local m = mods or {}
	return { name = name, text = text, ctrl = m.ctrl == true, alt = m.alt == true, shift = m.shift == true, meta = m.meta == true }
end
local function find(node, pred)
	if type(node) ~= "table" then return nil end
	if node.k ~= nil and pred(node) then return node end
	for _, child in node.c or {} do
		local hit = find(child, pred)
		if hit ~= nil then return hit end
	end
	return nil
end
local function selected_id(st)
	local sel = st.sel
	return C.item_id(sel.sec, sel.key)
end
local function last(n)
	local op = reveals[#reveals]
	assert(#reveals == n, string.format("%d reveals, expected %d", #reveals, n))
	return op[2], op[3]
end

local st = manager.init(cx, { "list" }, nil)
manager.view(st, cx)
local id, align = last(1)
assert(id == selected_id(st) and align == "nearest", "opening the manager reveals the default selection: " .. tostring(id))
manager.view(st, cx)
last(1)
print("PASS the selection is revealed once; a re-render sends nothing, leaving the user's scrolling alone")

manager.key(st, key("G", "G", { shift = true }), st.cx)
local v = manager.view(st, cx)
local flat = L.model(st).flat
local bottom = flat[#flat]
id = last(2)
assert(id == bottom.id and id == selected_id(st), "G reveals the last row: " .. tostring(id))
assert(find(v.main, function(n) return n.k == "list" and n.p.selected == id end) ~= nil, "the revealed node is the drawn selected item")
manager.key(st, key("k", "k"), st.cx)
manager.view(st, cx)
id = last(3)
assert(id == flat[#flat - 1].id, "k reveals the row above")
manager.key(st, key("g", "g"), st.cx)
manager.key(st, key("g", "g"), st.cx)
manager.view(st, cx)
id = last(4)
assert(id == flat[1].id, "gg reveals the first row: " .. tostring(id))
manager.event(st, { ev = "select", item = flat[5].id }, st.cx)
manager.view(st, cx)
id = last(5)
assert(id == flat[5].id, "a click's selection is revealed too (a no-op scroll for a row in view)")
print("PASS G, k, gg and a click each reveal the row they select")

-- Back from the full-width details, the list is drawn anew: its selection is revealed again.
manager.key(st, key("enter"), st.cx)
manager.view(st, cx)
assert(st.mode == "detail", "Enter opens the details below the split width")
last(5)
manager.key(st, key("escape"), st.cx)
manager.view(st, cx)
assert(st.mode == "list", "esc returns to the list")
id = last(6)
assert(id == flat[5].id, "returning to the list reveals its selection again")
print("PASS returning from the details reveals the selection again")

-- The split nests the timeline: the op names the nested node.
cx.cols = 160
v = manager.view(st, cx)
id = last(7)
assert(id == "main.split.timeline." .. flat[5].sec .. "." .. flat[5].key, "the split reveals the nested node: " .. tostring(id))
assert(find(v.main, function(n) return n.k == "list" and n.p.selected == id end) ~= nil, "the split's revealed node is its selected item")
cx.cols = 100

-- Classic layout: the same op from its section lists.
assert(jobs.set_settings({ manager_layout = "classic" }))
manager.key(st, key("G", "G", { shift = true }), st.cx)
v = manager.view(st, cx)
flat = L.model(st).flat
id = last(8)
assert(id == flat[#flat].id and id == selected_id(st), "Classic: G reveals the last row: " .. tostring(id))
assert(find(v.main, function(n) return n.k == "list" and n.p.selected == id end) ~= nil, "Classic: the revealed node is the drawn selected item")
print("PASS the split and the Classic layout reveal the selected row by its drawn id")
