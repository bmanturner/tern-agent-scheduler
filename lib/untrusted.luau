--!strict
-- lib/untrusted.luau : cleaning and fencing of collected text that is handed to a model as data (pure).
local untrusted = {}

-- omp reads any file an `@path` mention names and sends it to the model provider, in every approval mode, even
-- inside code or an UNTRUSTED DATA fence of an attached file. Turns each `@` not preceded by an ASCII letter or
-- digit into the full-width ＠, which omp never reads; `x@y` is never a mention, so email addresses keep theirs.
function untrusted.no_mentions(s: string): string
	if s:find("@", 1, true) == nil then
		return s
	end
	local out: { string } = {}
	local from = 1
	while true do
		local at = s:find("@", from, true)
		if at == nil then
			break
		end
		table.insert(out, s:sub(from, at - 1))
		table.insert(out, if at > 1 and s:sub(at - 1, at - 1):find("^[A-Za-z0-9]$") ~= nil then "@" else "＠")
		from = at + 1
	end
	table.insert(out, s:sub(from))
	return table.concat(out)
end

-- Removes terminal escapes, control characters and bidi/zero-width marks from collected text, and file mentions.
function untrusted.clean(s: string): string
	s = s:gsub("\27%[[%d;?]*[%a]", "")
	s = s:gsub("\r\n", "\n")
	s = s:gsub("[\0-\8\11-\31\127]", " ")
	s = s:gsub("\xE2\x80[\xAA-\xAE]", "")
	s = s:gsub("\xE2\x81[\xA6-\xA9]", "")
	s = s:gsub("\xE2\x80[\x8B-\x8F]", "")
	s = s:gsub("\xEF\xBB\xBF", "")
	return untrusted.no_mentions(s)
end

-- BEGIN/END marker lines around one block of untrusted text.
function untrusted.fence(nonce: string, name: string, source: string, text: string): string
	return string.format("----- BEGIN UNTRUSTED DATA %s [name=%s source=%s] -----", nonce, name, source)
		.. "\n"
		.. text
		.. "\n"
		.. string.format("----- END UNTRUSTED DATA %s -----", nonce)
end

return untrusted
