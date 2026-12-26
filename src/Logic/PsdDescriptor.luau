-- Reads Photoshop "descriptor" structures (layer effects, fills, text) and the
-- PostScript-like EngineData embedded in text layers.
local PsdDescriptor = {}

local function newCursor(data: string, position: number)
	local cursor = { position = position }
	local function unpack(format: string)
		local value, nextPosition = string.unpack(format, data, cursor.position)
		cursor.position = nextPosition
		return value
	end
	local function fourCC(): string
		return unpack("c4")
	end
	local function identifier(): string
		local length = unpack(">I4")
		if length == 0 then
			return fourCC()
		end
		local value = string.sub(data, cursor.position, cursor.position + length - 1)
		cursor.position += length
		return value
	end
	local function unicode(): string
		local count = unpack(">I4")
		local text = PsdDescriptor.utf16(data, cursor.position, count)
		cursor.position += count * 2
		return text
	end
	local readValue
	local function readObject()
		local object = {}
		unicode()
		object._class = identifier()
		for _ = 1, unpack(">I4") do
			local key = identifier()
			object[key] = readValue(fourCC())
		end
		return object
	end
	function readValue(kind: string): any
		if kind == "Objc" or kind == "GlbO" then
			return readObject()
		elseif kind == "VlLs" then
			local list = {}
			for index = 1, unpack(">I4") do
				list[index] = readValue(fourCC())
			end
			return list
		elseif kind == "doub" then
			return unpack(">d")
		elseif kind == "UntF" then
			fourCC()
			return unpack(">d")
		elseif kind == "UnFl" then
			fourCC()
			local list = {}
			for index = 1, unpack(">I4") do
				list[index] = unpack(">d")
			end
			return list
		elseif kind == "TEXT" then
			return unicode()
		elseif kind == "enum" then
			identifier()
			return identifier()
		elseif kind == "long" then
			return unpack(">i4")
		elseif kind == "comp" then
			return unpack(">i8")
		elseif kind == "bool" then
			return unpack("B") ~= 0
		elseif kind == "type" or kind == "GlbC" then
			unicode()
			return identifier()
		elseif kind == "alis" or kind == "tdta" or kind == "Pth " then
			local length = unpack(">I4")
			local value = string.sub(data, cursor.position, cursor.position + length - 1)
			cursor.position += length
			return value
		end
		error("Unsupported Photoshop descriptor type " .. kind)
	end
	cursor.readObject = readObject
	return cursor
end

function PsdDescriptor.utf16(data: string, position: number, count: number): string
	local parts = {}
	local index = 0
	while index < count and position + index * 2 + 1 <= #data do
		local code = string.unpack(">I2", data, position + index * 2)
		index += 1
		if code >= 0xD800 and code <= 0xDBFF and index < count then
			local low = string.unpack(">I2", data, position + index * 2)
			if low >= 0xDC00 and low <= 0xDFFF then
				code = 0x10000 + (code - 0xD800) * 0x400 + low - 0xDC00
				index += 1
			end
		end
		if code >= 0xD800 and code <= 0xDFFF then
			code = 0xFFFD
		end
		if code ~= 0 then
			table.insert(parts, utf8.char(code))
		end
	end
	return table.concat(parts)
end

-- Returns the descriptor, or nil if it could not be understood.
function PsdDescriptor.read(data: string, position: number)
	local cursor = newCursor(data, position)
	local ok, result = pcall(cursor.readObject)
	if ok then
		return result, cursor.position
	end
	return nil
end

local function engineString(raw: string): string
	-- "(\254\255...)" holds UTF-16BE with backslash escapes.
	local unescaped = string.gsub(raw, "\\(.)", "%1")
	if string.sub(unescaped, 1, 2) == "\254\255" then
		return PsdDescriptor.utf16(unescaped, 3, (#unescaped - 2) // 2)
	end
	return unescaped
end

-- Extracts the uniform style of a text layer. `uniform` is false when several
-- fonts, sizes or colors are mixed in one layer.
function PsdDescriptor.readTextStyle(engine: string)
	local result = { uniform = true }
	local resources = string.find(engine, "/ResourceDict", 1, true) or 1
	local fontSet = string.find(engine, "/FontSet", resources, true)
	local fonts = {}
	if fontSet then
		local position = fontSet
		while true do
			local first, last = string.find(engine, "/Name%s*%(", position)
			if not first or string.find(string.sub(engine, position, first), "/SuperscriptSize", 1, true) then
				break
			end
			local cursor = last + 1
			while cursor <= #engine do
				local character = string.sub(engine, cursor, cursor)
				if character == "\\" then
					cursor += 1
				elseif character == ")" then
					break
				end
				cursor += 1
			end
			table.insert(fonts, engineString(string.sub(engine, last + 1, cursor - 1)))
			position = cursor
		end
	end
	local styleStart = string.find(engine, "/StyleRun", 1, true)
	local runs = styleStart and string.find(engine, "/RunArray", styleStart, true)
	local styleEnd = runs and string.find(engine, "/RunLengthArray", runs, true)
	if runs and styleEnd then
		local style = string.sub(engine, runs, styleEnd)
		local function unique(pattern: string)
			local value
			for match in string.gmatch(style, pattern) do
				if value and value ~= match then
					result.uniform = false
				end
				value = value or match
			end
			return value
		end
		result.font = fonts[(tonumber(unique("/Font%s+(%d+)")) or 0) + 1]
		result.size = tonumber(unique("/FontSize%s+([%d%.]+)")) or 12
		result.tracking = tonumber(unique("/Tracking%s+(%-?[%d%.]+)")) or 0
		result.caps = unique("/FontCaps%s+(%d+)") or "0"
		result.faux = string.find(style, "/FauxBold%s+true") ~= nil or string.find(style, "/FauxItalic%s+true") ~= nil
		local color = unique("/FillColor%s*<<%s*/Type%s+1%s*/Values%s*%[([^%]]+)%]")
		if color then
			local values = {}
			for value in string.gmatch(color, "[%d%.]+") do
				table.insert(values, tonumber(value))
			end
			result.color = { r = values[2] or 0, g = values[3] or 0, b = values[4] or 0 }
		end
	end
	result.justification = tonumber(string.match(engine, "/Justification%s+(%d+)")) or 0
	return result
end

return PsdDescriptor
