--!strict
-- The [[blocks]] declarations (id and title) and the version of plugin.toml, read by both halves: tern.plugin
-- carries neither. Supports one-line, unescaped `key = "…"` strings only.

local manifest = {}

export type BlockDecl = { id: string, title: string }

local function read(): string
	return tern.fs.read("plugin.toml", 65536)
end

-- A one-line `key = "value"` (or single-quoted) assignment, else nil.
local function assignment(line: string): (string?, string?)
	local key, value = string.match(line, '^(%w+)%s*=%s*"([^"]*)"')
	if key == nil then
		key, value = string.match(line, "^(%w+)%s*=%s*'([^']*)'")
	end
	return key, value
end

-- The top-level `version`, e.g. "0.12.4"; nil when plugin.toml can't be read or has none.
function manifest.version(): string?
	local ok, text = pcall(read)
	if not ok then
		return nil
	end
	for raw in string.gmatch(text, "[^\n]*") do
		local line = string.match(raw, "^%s*(.-)%s*$") or ""
		if string.sub(line, 1, 1) == "[" then
			return nil -- top-level keys come before the first table
		end
		local key, value = assignment(line)
		if key == "version" then
			return value
		end
	end
	return nil
end

-- Every [[blocks]] entry that has an id, in file order; title defaults to the id.
function manifest.blocks(): { BlockDecl }
	local text = read()
	local out: { BlockDecl } = {}
	local id: string? = nil
	local title: string? = nil
	local inside = false

	local function flush()
		if inside and id then
			table.insert(out, { id = id, title = title or id })
		end
		inside, id, title = false, nil, nil
	end

	for raw in string.gmatch(text, "[^\n]*") do
		local line = string.match(raw, "^%s*(.-)%s*$") or ""
		if string.find(line, "^%[%[%s*blocks%s*%]%]") then
			flush()
			inside = true
		elseif string.sub(line, 1, 1) == "[" then
			flush()
		elseif inside then
			local key, value = assignment(line)
			if key == "id" then
				id = value
			elseif key == "title" then
				title = value
			end
		end
	end
	flush()
	return out
end

return manifest
