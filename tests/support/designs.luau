-- Writes tiny but genuine PSD and FIG files for the end-to-end tests.
local Designs = {}

local function u16(value)
	return string.pack(">I2", value)
end

local function u32(value)
	return string.pack(">I4", value)
end

local function pascal(name: string): string
	local text = string.char(#name) .. name
	return text .. string.rep("\0", -#text % 4)
end

local function tagged(key: string, data: string): string
	data ..= string.rep("\0", #data % 2)
	return "8BIM" .. key .. u32(#data) .. data
end

-- layers (bottom to top): { name, left, top, width, height, color = {r,g,b,a},
--   opacity?, blend?, clipping?, mask? = { left, top, width, height }, section? }
function Designs.psd(width: number, height: number, layers): string
	local records, channels = {}, {}
	for _, layer in layers do
		local w, h = layer.width or 0, layer.height or 0
		local left, top = layer.left or 0, layer.top or 0
		local planes = {}
		for index, id in { 65535, 0, 1, 2 } do
			local value = if layer.color then layer.color[if index == 1 then 4 else index - 1] else 0
			table.insert(planes, { id = id, data = u16(0) .. string.rep(string.char(value), w * h) })
		end
		local maskData = u32(0)
		if layer.mask then
			local m = layer.mask
			table.insert(planes, { id = 65534, data = u16(0) .. string.rep("\255", m[3] * m[4]) })
			maskData = u32(20) .. u32(m[2]) .. u32(m[1]) .. u32(m[2] + m[4]) .. u32(m[1] + m[3]) .. "\0\0\0\0"
		end
		local record = u32(top) .. u32(left) .. u32(top + h) .. u32(left + w) .. u16(#planes)
		for _, plane in planes do
			record ..= u16(plane.id) .. u32(#plane.data)
			table.insert(channels, plane.data)
		end
		local extra = maskData .. u32(0) .. pascal(layer.name)
		if layer.section then
			extra ..= tagged(
				"lsct",
				u32(layer.section) .. (if layer.section < 3 then "8BIM" .. (layer.blend or "pass") else "")
			)
		end
		record ..= "8BIM" .. (layer.blend or "norm") .. string.char(
			layer.opacity or 255,
			if layer.clipping then 1 else 0,
			0,
			0
		)
		table.insert(records, record .. u32(#extra) .. extra)
	end
	local info = u16(#layers) .. table.concat(records) .. table.concat(channels)
	info ..= string.rep("\0", #info % 2)
	local section = u32(#info) .. info .. u32(0)
	return "8BPS"
		.. u16(1)
		.. string.rep("\0", 6)
		.. u16(3)
		.. u32(height)
		.. u32(width)
		.. u16(8)
		.. u16(3)
		.. u32(0)
		.. u32(0)
		.. u32(#section)
		.. section
		.. u16(0)
		.. string.rep("\255", width * height * 3)
end

-- Kiwi --------------------------------------------------------------------------
local PRIMITIVES = { bool = -1, byte = -2, int = -3, uint = -4, float = -5, string = -6 }
local STRUCT, MESSAGE, ENUM = 1, 2, 0

local SCHEMA = {
	{ "NodeType", ENUM, { "DOCUMENT", "CANVAS", "FRAME", "RECTANGLE", "ROUNDED_RECTANGLE", "ELLIPSE" } },
	{ "PaintType", ENUM, { "SOLID", "GRADIENT_LINEAR", "GRADIENT_RADIAL" } },
	{ "BlendMode", ENUM, { "PASS_THROUGH", "NORMAL", "MULTIPLY" } },
	{ "EffectType", ENUM, { "INNER_SHADOW", "DROP_SHADOW", "FOREGROUND_BLUR" } },
	{ "StrokeAlign", ENUM, { "CENTER", "INSIDE", "OUTSIDE" } },
	{ "GUID", STRUCT, { { "sessionID", "uint" }, { "localID", "uint" } } },
	{ "Vector", STRUCT, { { "x", "float" }, { "y", "float" } } },
	{ "Color", STRUCT, { { "r", "float" }, { "g", "float" }, { "b", "float" }, { "a", "float" } } },
	{
		"Matrix",
		STRUCT,
		{
			{ "m00", "float" },
			{ "m01", "float" },
			{ "m02", "float" },
			{ "m10", "float" },
			{ "m11", "float" },
			{ "m12", "float" },
		},
	},
	{ "ColorStop", STRUCT, { { "color", "Color" }, { "position", "float" } } },
	{ "ParentIndex", STRUCT, { { "guid", "GUID" }, { "position", "string" } } },
	{
		"Paint",
		MESSAGE,
		{
			{ "type", "PaintType" },
			{ "color", "Color" },
			{ "opacity", "float" },
			{ "visible", "bool" },
			{ "blendMode", "BlendMode" },
			{ "stops", "ColorStop", true },
			{ "transform", "Matrix" },
		},
	},
	{
		"Effect",
		MESSAGE,
		{
			{ "type", "EffectType" },
			{ "color", "Color" },
			{ "offset", "Vector" },
			{ "radius", "float" },
			{ "visible", "bool" },
			{ "blendMode", "BlendMode" },
			{ "spread", "float" },
		},
	},
	{
		"NodeChange",
		MESSAGE,
		{
			{ "guid", "GUID" },
			{ "parentIndex", "ParentIndex" },
			{ "type", "NodeType" },
			{ "name", "string" },
			{ "visible", "bool" },
			{ "opacity", "float" },
			{ "blendMode", "BlendMode" },
			{ "size", "Vector" },
			{ "transform", "Matrix" },
			{ "mask", "bool" },
			{ "cornerRadius", "float" },
			{ "strokeWeight", "float" },
			{ "strokeAlign", "StrokeAlign" },
			{ "fillPaints", "Paint", true },
			{ "strokePaints", "Paint", true },
			{ "effects", "Effect", true },
			{ "frameMaskDisabled", "bool" },
			{ "resizeToFit", "bool" },
		},
	},
	{ "Message", MESSAGE, { { "nodeChanges", "NodeChange", true } } },
}

local function varuint(value: number): string
	local bytes = ""
	repeat
		local byte = value % 128
		value = value // 128
		bytes ..= string.char(if value > 0 then byte + 128 else byte)
	until value == 0
	return bytes
end

local function varfloat(value: number): string
	if value == 0 then
		return "\0"
	end
	local bits = string.unpack("<I4", (string.pack("<f", value)))
	return string.pack("<I4", bit32.lrotate(bits, 9))
end

local function encodeSchema(): string
	local ids = {}
	for index, definition in SCHEMA do
		ids[definition[1]] = index - 1
	end
	local parts = { varuint(#SCHEMA) }
	for _, definition in SCHEMA do
		table.insert(parts, definition[1] .. "\0" .. string.char(definition[2]) .. varuint(#definition[3]))
		for index, field in definition[3] do
			if definition[2] == ENUM then
				table.insert(parts, field .. "\0" .. varuint(0) .. "\0" .. varuint(index - 1))
			else
				local id = PRIMITIVES[field[2]] or ids[field[2]]
				local zigzag = if id < 0 then -id * 2 - 1 else id * 2
				table.insert(
					parts,
					field[1] .. "\0" .. varuint(zigzag) .. (if field[3] then "\1" else "\0") .. varuint(index)
				)
			end
		end
	end
	return table.concat(parts)
end

local encodeValue
local function encodeDefinition(definition, value): string
	if definition[2] == ENUM then
		return varuint(assert(table.find(definition[3], value), "unknown enum value") - 1)
	end
	local parts = {}
	for index, field in definition[3] do
		local item = value[field[1]]
		if definition[2] == STRUCT then
			table.insert(parts, encodeValue(field[2], item))
		elseif item ~= nil then
			table.insert(parts, varuint(index))
			if field[3] then
				table.insert(parts, varuint(#item))
				for _, element in item do
					table.insert(parts, encodeValue(field[2], element))
				end
			else
				table.insert(parts, encodeValue(field[2], item))
			end
		end
	end
	return table.concat(parts) .. (if definition[2] == MESSAGE then "\0" else "")
end

function encodeValue(kind: string, value): string
	if kind == "bool" then
		return if value then "\1" else "\0"
	elseif kind == "uint" then
		return varuint(value)
	elseif kind == "float" then
		return varfloat(value)
	elseif kind == "string" then
		return value .. "\0"
	end
	for _, definition in SCHEMA do
		if definition[1] == kind then
			return encodeDefinition(definition, value)
		end
	end
	error("unknown type " .. kind)
end

local function stored(data: string): string
	assert(#data < 65536, "test design is too large for one stored block")
	return "\1" .. string.pack("<I2I2", #data, 65535 - #data) .. data
end

-- frames: Figma nodes with `children`, plus x/y shortcuts for the transform.
function Designs.fig(frames): string
	local changes, nextId = {}, 0
	local function add(node, parent, position: number)
		nextId += 1
		local guid = { sessionID = 1, localID = nextId }
		local change = table.clone(node)
		change.guid = guid
		change.parentIndex = parent and { guid = parent, position = string.char(32 + position) }
		change.transform = change.transform
			or { m00 = 1, m01 = 0, m02 = node.x or 0, m10 = 0, m11 = 1, m12 = node.y or 0 }
		table.insert(changes, change)
		for index, child in node.children or {} do
			add(child, guid, index)
		end
	end
	add(
		{ type = "DOCUMENT", name = "Document", children = { { type = "CANVAS", name = "Page 1", children = frames } } },
		nil,
		1
	)
	local schema, message = stored(encodeSchema()), stored(encodeValue("Message", { nodeChanges = changes }))
	return "fig-kiwi"
		.. string.pack("<I4", 20)
		.. string.pack("<I4", #schema)
		.. schema
		.. string.pack("<I4", #message)
		.. message
end

return Designs
