--!strict
-- The manager's single-key actions as block-scoped Tern commands (0.16): each is listed in Settings › Keyboard and
-- in the palette while a manager has focus, and can be rebound there. The block runs in the host half and a
-- command in the window half, so a command's run sends the focused manager an event through `cx.session:event`:
-- `{ev = "action", id = K.EVENT_ID, act = K.ACT_KEY, value = <command id>}`. The manager turns it into the command's
-- default key and routes that key as if it had been pressed (blocks/manager.luau), so sheets, the form and the
-- two-press Delete act exactly as the key always did. Tern skips block-scoped commands while a text field has the
-- caret, so typing reaches the field. Where commands don't run (the browser, iPhone and iPad) the keys reach the
-- block itself and act as their commands. A built-in key also reaches the block on a desktop once the user moved its
-- command to another key or removed its key: 0.17 ignores it there in the list and details (K.moved), so only the
-- key in effect acts. Until a window has sent the keys in effect, the built-in keys act as always.
--
-- The window also sends the keys in effect (`act = K.ACT_BOUND`, a JSON object of command id → first chord, ""
-- for none) when a manager gains focus and when settings change: keycaps, the help and hints name those keys.

local K = {}

K.EVENT_ID = "tas.key"
K.ACT_KEY = "key"
K.ACT_BOUND = "bound"
K.GROUP = "Agent Scheduler manager"

-- `key`/`shift`/`text`: the key the command stands for, as the block's `key` handler gets it.
export type Cmd = {
	id: string,
	chord: string,
	key: string,
	shift: boolean?,
	text: string?,
	title: string,
	description: string,
	icon: string,
}

K.COMMANDS = {
	{ id = "manager-open", chord = "enter", key = "enter", title = "Open", description = "Open the selected job, or the terminal of a run that needs you", icon = "open" },
	{ id = "manager-run-now", chord = "r", key = "r", title = "Run now", description = "Start a run of the selected job now", icon = "play" },
	{ id = "manager-edit", chord = "e", key = "e", title = "Edit", description = "Edit the selected job", icon = "pen" },
	{ id = "manager-pause", chord = "space", key = "space", text = " ", title = "Pause or resume", description = "Pause or resume the selected job", icon = "pause" },
	{ id = "manager-duplicate", chord = "c", key = "c", title = "Duplicate", description = "Start a new job from a copy of the selected one", icon = "copy" },
	{ id = "manager-delete", chord = "d", key = "d", title = "Delete", description = "Delete the selected job: press twice; any other key cancels", icon = "trash" },
	{ id = "manager-undo", chord = "u", key = "u", title = "Undo delete", description = "Bring back the job you just deleted, for 10 s", icon = "undo" },
	{ id = "manager-check", chord = "i", key = "i", title = "Check conditions", description = "Check the selected job's conditions now", icon = "list-checks" },
	{ id = "manager-prompt", chord = "p", key = "p", title = "Edit prompt file", description = "Open the selected job's prompt file", icon = "file" },
	{ id = "manager-history", chord = "h", key = "h", title = "History", description = "Show the selected job's runs", icon = "history" },
	{ id = "manager-open-run", chord = "o", key = "o", title = "Open run terminal", description = "Open the selected job's run terminal", icon = "terminal" },
	{ id = "manager-stop", chord = "x", key = "x", title = "Stop run", description = "Stop the selected job's running run", icon = "stop" },
	{ id = "manager-message", chord = "m", key = "m", title = "Last message", description = "In a job's runs, show or hide the selected run's last message", icon = "message" },
	{ id = "manager-needs-you", chord = "a", key = "a", title = "Next run that needs you", description = "Select the next run that needs you", icon = "bell" },
	{ id = "manager-new-job", chord = "n", key = "n", title = "New job", description = "Start a new job", icon = "plus" },
	{ id = "manager-mark-seen", chord = "s", key = "s", title = "Mark all seen", description = "Mark every new result seen", icon = "check" },
	{ id = "manager-pause-all", chord = "shift+p", key = "p", shift = true, text = "P", title = "Pause or resume all", description = "Pause every job, or resume them all", icon = "pause" },
	{ id = "manager-settings", chord = ",", key = ",", title = "Settings", description = "Open the manager's settings", icon = "gear" },
	{ id = "manager-help", chord = "?", key = "?", shift = true, title = "Help", description = "Show the manager's keys", icon = "help" },
} :: { Cmd }

local by_id: { [string]: Cmd } = {}
for _, c in K.COMMANDS do
	by_id[c.id] = c
end

-- The keys in effect as the window last sent them (command id → chord, "" for none); nil until one has. One table
-- per host: keybinds are the user's, the same in every window.
local bound: { [string]: string }? = nil

-- The key a command stands for, as the block's `key` handler gets it; nil for an unknown id.
function K.key_of(id: any): Key?
	local c = if type(id) == "string" then by_id[id] else nil
	if c == nil then
		return nil
	end
	return { name = c.key, text = c.text or (if #c.key == 1 then c.key else nil), ctrl = false, alt = false, shift = c.shift == true, meta = false }
end

-- Stores the keys a window sent (JSON); false when it isn't a table of chords.
function K.set_bound(json: any): boolean
	if type(json) ~= "string" then
		return false
	end
	local ok, t = pcall(function()
		return tern.json.decode(json)
	end)
	if not ok or type(t) ~= "table" then
		return false
	end
	local out: { [string]: string } = {}
	for id, chord in t :: any do
		if by_id[id] ~= nil and type(chord) == "string" and #chord <= 40 then
			out[id] = chord
		end
	end
	bound = out
	return true
end

-- The command whose built-in key `k` is, or nil. Matched as the list and details read keys: shift+/ is also ?, and
-- shift doesn't change a letter unless a command takes the shifted one (shift+p).
local function builtin_of(k: Key): Cmd?
	if k.ctrl or k.alt or k.meta then
		return nil
	end
	local n = k.name
	for _, c in K.COMMANDS do
		if c.shift == true and (n == string.upper(c.key) or (n == c.key and k.shift) or (c.key == "?" and n == "/" and k.shift)) then
			return c
		end
	end
	for _, c in K.COMMANDS do
		if c.shift ~= true and n == c.key then
			return c
		end
	end
	return nil
end

-- Whether key `k`, pressed in the manager itself, is a command's built-in key that the keys a window sent have moved
-- or removed. Where it's still the command's key, the command takes it before the block; with no keys sent (no
-- window runs commands here, or none has said yet) every built-in key acts.
function K.moved(k: Key): boolean
	local b = bound
	if b == nil then
		return false
	end
	local c = builtin_of(k)
	if c == nil then
		return false
	end
	local chord = b[c.id]
	return chord ~= nil and string.lower(chord) ~= c.chord
end

-- Test hook: back to the default keys.
function K.reset()
	bound = nil
end

-- The chord in effect for command `id` ("" when none is bound).
function K.chord(id: string): string
	local b = bound
	if b ~= nil and b[id] ~= nil then
		return b[id]
	end
	local c = by_id[id]
	return if c ~= nil then c.chord else ""
end

-- Keycaps for a button or menu entry: a chord's parts ({"shift", "p"}), twice for Delete; {} when none is bound.
function K.caps(id: string): { string }
	local chord = K.chord(id)
	if chord == "" then
		return {}
	end
	local parts = string.split(chord, "+")
	if id == "manager-delete" and #parts == 1 then
		return { parts[1], parts[1] }
	end
	return parts
end

-- The key as text says it ("d", "space", "P" for shift+p, "ctrl+k"), or `fallback` when none is bound.
function K.word(id: string, fallback: string): string
	local chord = K.chord(id)
	if chord == "" then
		return fallback
	end
	local letter = string.match(chord, "^shift%+(%a)$")
	return if letter ~= nil then string.upper(letter) else chord
end

-- A key pressed twice as text says it: "dd", "ctrl+k twice", or `fallback` when none is bound.
function K.twice(id: string, fallback: string): string
	local chord = K.chord(id)
	if chord == "" then
		return fallback
	end
	local w = K.word(id, fallback)
	return if #w == 1 then w .. w else w .. " twice"
end

-- The help's keycaps: as K.word ("dd" for Delete); {} when none is bound.
function K.help_keys(id: string): { string }
	if K.chord(id) == "" then
		return {}
	end
	return { if id == "manager-delete" then K.twice(id, "") else K.word(id, "") }
end

-- The command id for `act` in the event a command sent; nil when `ev` isn't one.
function K.command_event(ev: any): (string?, any)
	if type(ev) ~= "table" or ev.ev ~= "action" or ev.id ~= K.EVENT_ID then
		return nil, nil
	end
	return if type(ev.act) == "string" then ev.act else nil, ev.value
end

return K
