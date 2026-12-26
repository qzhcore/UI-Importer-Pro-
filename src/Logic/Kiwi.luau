--!native
--!optimize 2
-- Reader for Figma's self-describing "Kiwi" binary messages.
local Yield = require(script.Parent.Yield)

local Kiwi = {}

local readu8 = buffer.readu8
local band, lshift = bit32.band, bit32.lshift

-- Fields that are large and never affect rendering are parsed but not kept.
local DISCARDED = {
	editInfo = true,
	vectorNetworkBlob = true,
	prototypeInteractions = true,
	exportSettings = true,
	stopsVar = true,
	authoredColor = true,
	colorVar = true,
	thumbHash = true,
	imageThumbnail = true,
	logicalIndexToCharacterOffsetMap = true,
	pluginData = true,
	pluginRelaunchData = true,
	variableConsumptionMap = true,
	parameterConsumptionMap = true,
	fontDigest = true,
}

local function newReader(data: buffer)
	local position = 0
	local scratch = buffer.create(4)
	local reader = {}

	local function byte(): number
		local value = readu8(data, position)
		position += 1
		return value
	end
	local function uint(): number
		local value, shift = 0, 0
		repeat
			local nextByte = readu8(data, position)
			position += 1
			value += lshift(band(nextByte, 127), shift)
			shift += 7
		until nextByte < 128 or shift > 28
		return value
	end
	reader.byte = byte
	reader.uint = uint
	function reader.int(): number
		local value = uint()
		return if value % 2 == 1 then -(value // 2) - 1 else value // 2
	end
	function reader.uint64(): number
		local value, multiplier = 0, 1
		for _ = 1, 8 do
			local nextByte = byte()
			value += band(nextByte, 127) * multiplier
			if nextByte < 128 then
				return value
			end
			multiplier *= 128
		end
		return value + byte() * multiplier
	end
	function reader.float(): number
		if readu8(data, position) == 0 then
			position += 1
			return 0
		end
		local bits = buffer.readu32(data, position)
		position += 4
		buffer.writeu32(scratch, 0, bit32.lrotate(bits, 23))
		return buffer.readf32(scratch, 0)
	end
	function reader.string(): string
		local start = position
		while readu8(data, position) ~= 0 do
			position += 1
		end
		position += 1
		return buffer.readstring(data, start, position - start - 1)
	end
	-- Byte arrays are returned as { start, length } views; geometry blobs are
	-- numerous and most belong to screens that are never imported.
	function reader.bytes(count: number)
		local start = position
		if start + count > buffer.len(data) then
			error("Unexpected end of Kiwi byte array.")
		end
		position += count
		return { start = start, length = count }
	end
	return reader
end

function Kiwi.readSchema(data: buffer)
	local reader = newReader(data)
	local types = {}
	for index = 1, reader.uint() do
		local typeInfo = { name = reader.string(), kind = reader.byte(), fields = {}, list = {} }
		for _ = 1, reader.uint() do
			local name = reader.string()
			local field = { name = name, type = reader.int(), array = reader.byte() > 0, keep = not DISCARDED[name] }
			typeInfo.fields[reader.uint()] = field
			table.insert(typeInfo.list, field)
		end
		types[index] = typeInfo
	end
	return types
end

function Kiwi.readMessage(data: buffer, types)
	local reader = newReader(data)
	local uint = reader.uint
	local decode

	local function decodeArray(datatype: number)
		local count = uint()
		if datatype == -2 then
			return reader.bytes(count)
		end
		local values = table.create(count)
		for index = 1, count do
			values[index] = decode(datatype)
		end
		return values
	end

	local primitives = {
		[-1] = function()
			return reader.byte() > 0
		end,
		[-2] = reader.byte,
		[-3] = reader.int,
		[-4] = reader.uint,
		[-5] = reader.float,
		[-6] = reader.string,
		[-7] = function()
			local value = reader.uint64()
			return if value % 2 == 1 then -(value // 2) - 1 else value // 2
		end,
		[-8] = reader.uint64,
	}

	function decode(datatype: number): any
		if datatype < 0 then
			return primitives[datatype]()
		end
		local typeInfo = types[datatype + 1]
		if typeInfo.kind == 0 then
			local field = typeInfo.fields[uint()]
			return if field then field.name else "UNKNOWN"
		end
		local value = {}
		if typeInfo.kind == 1 then
			for _, field in typeInfo.list do
				value[field.name] = if field.array then decodeArray(field.type) else decode(field.type)
			end
			return value
		end
		if typeInfo.name == "NodeChange" then
			Yield.check()
		end
		while true do
			local id = uint()
			if id == 0 then
				return value
			end
			local field = typeInfo.fields[id]
			if not field then
				error(string.format("Unknown field %d on Kiwi type %s.", id, typeInfo.name))
			end
			local item = if field.array then decodeArray(field.type) else decode(field.type)
			if field.keep then
				value[field.name] = item
			end
		end
	end

	for index, typeInfo in types do
		if typeInfo.name == "Message" then
			return decode(index - 1)
		end
	end
	error("The .fig Kiwi schema does not contain a Message root.")
end

return Kiwi
