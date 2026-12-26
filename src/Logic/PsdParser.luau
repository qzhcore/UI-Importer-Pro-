--!native
--!optimize 2
-- Reads the PSD container into layers with pixels, masks, effects and text.
-- Drawing decisions live in PsdScene.
local Deflate = require(script.Parent.Deflate)
local PsdDescriptor = require(script.Parent.PsdDescriptor)
local Yield = require(script.Parent.Yield)

local PsdParser = {}

local readu8, writeu8 = buffer.readu8, buffer.writeu8

local BLEND_MODES = {
	["pass"] = "PASS_THROUGH",
	["norm"] = "NORMAL",
	["diss"] = "NORMAL",
	["dark"] = "DARKEN",
	["mul "] = "MULTIPLY",
	["idiv"] = "COLOR_BURN",
	["lbrn"] = "LINEAR_BURN",
	["dkCl"] = "DARKER_COLOR",
	["lite"] = "LIGHTEN",
	["scrn"] = "SCREEN",
	["div "] = "COLOR_DODGE",
	["lddg"] = "LINEAR_DODGE",
	["lgCl"] = "LIGHTER_COLOR",
	["over"] = "OVERLAY",
	["sLit"] = "SOFT_LIGHT",
	["hLit"] = "HARD_LIGHT",
	["vLit"] = "VIVID_LIGHT",
	["lLit"] = "LINEAR_LIGHT",
	["pLit"] = "PIN_LIGHT",
	["hMix"] = "HARD_MIX",
	["diff"] = "DIFFERENCE",
	["smud"] = "EXCLUSION",
	["fsub"] = "SUBTRACT",
	["fdiv"] = "DIVIDE",
	["hue "] = "HUE",
	["sat "] = "SATURATION",
	["colr"] = "COLOR",
	["lum "] = "LUMINOSITY",
}

local ADJUSTMENT_KEYS = {
	brit = true,
	levl = true,
	curv = true,
	expA = true,
	vibA = true,
	["hue "] = true,
	hue2 = true,
	blnc = true,
	blwh = true,
	phfl = true,
	mixr = true,
	clrL = true,
	nvrt = true,
	post = true,
	thrs = true,
	grdm = true,
	selc = true,
}

local function newReader(data: buffer)
	local reader = { position = 0, length = buffer.len(data) }
	local function advance(count: number): number
		local start = reader.position
		if start + count > reader.length then
			error("The PSD ended unexpectedly while reading layer data.")
		end
		reader.position = start + count
		return start
	end
	function reader.u8(): number
		return readu8(data, advance(1))
	end
	function reader.u16(): number
		local at = advance(2)
		return readu8(data, at) * 256 + readu8(data, at + 1)
	end
	function reader.i16(): number
		local value = reader.u16()
		return if value >= 0x8000 then value - 0x10000 else value
	end
	function reader.u32(): number
		return bit32.byteswap(buffer.readu32(data, advance(4)))
	end
	function reader.i32(): number
		local value = reader.u32()
		return if value >= 0x80000000 then value - 0x100000000 else value
	end
	function reader.string(count: number): string
		return buffer.readstring(data, advance(count), count)
	end
	reader.skip = advance
	return reader
end

-- PackBits. Bounds are checked per row so damaged files fail cleanly.
local function unpackRow(data: buffer, position: number, finish: number, out: buffer, offset: number, count: number)
	local target = offset + count
	while position < finish and offset < target do
		local control = readu8(data, position)
		position += 1
		if control < 128 then
			local run = math.min(control + 1, target - offset, finish - position)
			buffer.copy(out, offset, data, position, run)
			position += control + 1
			offset += run
		elseif control > 128 then
			local run = math.min(257 - control, target - offset)
			buffer.fill(out, offset, readu8(data, position), run)
			position += 1
			offset += run
		end
	end
end

-- Decodes one channel to 8-bit samples. `position` points past the 2-byte
-- compression code.
local function decodeChannel(data: buffer, position: number, compression: number, w: number, h: number, depth: number)
	local step = depth // 8
	local rowBytes = w * step
	local size = rowBytes * h
	local raw = buffer.create(size)
	if compression == 0 then
		buffer.copy(raw, 0, data, position, size)
	elseif compression == 1 then
		local cursor = position + h * 2
		for row = 0, h - 1 do
			local length = readu8(data, position + row * 2) * 256 + readu8(data, position + row * 2 + 1)
			unpackRow(data, cursor, cursor + length, raw, row * rowBytes, rowBytes)
			cursor += length
		end
	elseif compression == 2 or compression == 3 then
		local inflated, count = Deflate.decompressBuffer(data, position + 2, size)
		if count < size then
			error("ZIP channel data is truncated.")
		end
		buffer.copy(raw, 0, inflated, 0, size)
		if compression == 3 then
			for row = 0, h - 1 do
				local at = row * rowBytes
				if step == 1 then
					for x = 1, w - 1 do
						writeu8(raw, at + x, bit32.band(readu8(raw, at + x) + readu8(raw, at + x - 1), 255))
					end
				else
					local previous = readu8(raw, at) * 256 + readu8(raw, at + 1)
					for x = 1, w - 1 do
						local o = at + x * 2
						previous = (previous + readu8(raw, o) * 256 + readu8(raw, o + 1)) % 65536
						writeu8(raw, o, previous // 256)
						writeu8(raw, o + 1, previous % 256)
					end
				end
			end
		end
	else
		error("Unknown channel compression.")
	end
	if step == 1 then
		return raw
	end
	local reduced = buffer.create(w * h)
	for index = 0, w * h - 1 do
		writeu8(reduced, index, readu8(raw, index * 2))
	end
	return reduced
end

local function combine(channels, count: number)
	local red = channels[0]
	if not red then
		return nil
	end
	local green, blue, alpha = channels[1] or red, channels[2] or red, channels[-1]
	local pixels = buffer.create(count * 4)
	for index = 0, count - 1 do
		local o = index * 4
		writeu8(pixels, o, readu8(red, index))
		writeu8(pixels, o + 1, readu8(green, index))
		writeu8(pixels, o + 2, readu8(blue, index))
		writeu8(pixels, o + 3, if alpha then readu8(alpha, index) else 255)
	end
	return pixels
end

-- Bezier path records of a vector mask, in document-relative coordinates.
local function readVectorMask(block: string, width: number, height: number)
	local flags = string.unpack(">I4", block, 5)
	local paths, current = {}, nil
	local position = 9
	local initialFill = 0
	while position + 25 <= #block do
		local kind = string.unpack(">I2", block, position)
		if kind == 0 or kind == 3 then
			local operation = string.unpack(">i2", block, position + 4)
			current = { closed = kind == 0, operation = operation, knots = {} }
			table.insert(paths, current)
		elseif kind == 8 then
			initialFill = string.unpack(">I2", block, position + 2)
		elseif current and (kind == 1 or kind == 2 or kind == 4 or kind == 5) then
			local values = { string.unpack(">i4i4i4i4i4i4", block, position + 2) }
			local knot = {}
			for index = 1, 6, 2 do
				knot[index] = values[index + 1] / 16777216 * width
				knot[index + 1] = values[index] / 16777216 * height
			end
			table.insert(current.knots, knot)
		end
		position += 26
	end
	return {
		inverted = bit32.band(flags, 1) ~= 0,
		disabled = bit32.band(flags, 4) ~= 0,
		initialFill = initialFill,
		paths = paths,
	}
end

local function readTaggedBlocks(data: buffer, reader, finish: number, layer, document)
	while reader.position + 12 <= finish do
		local signature = reader.string(4)
		if signature ~= "8BIM" and signature ~= "8B64" then
			break
		end
		local key, length = reader.string(4), reader.u32()
		local start = reader.position
		if start + length > finish then
			table.insert(
				document.warnings,
				string.format("Layer '%s' contains a truncated '%s' block.", layer.name, key)
			)
			break
		end
		if key == "luni" then
			local block = buffer.readstring(data, start, length)
			layer.name = PsdDescriptor.utf16(block, 5, (string.unpack(">I4", block)))
		elseif key == "lsct" or key == "lsdk" then
			layer.sectionType = reader.u32()
			if length >= 12 then
				reader.skip(4)
				layer.blendMode = BLEND_MODES[reader.string(4)] or "NORMAL"
			end
		elseif key == "iOpa" then
			layer.fillOpacity = reader.u8() / 255
		elseif key == "lfx2" or key == "lmfx" then
			-- lmfx carries stacked effects and supersedes lfx2 when present.
			if key == "lmfx" or not layer.effects then
				layer.effects = PsdDescriptor.read(buffer.readstring(data, start, length), 9)
			end
		elseif key == "TySh" then
			local block = buffer.readstring(data, start, length)
			local transform = { string.unpack(">dddddd", block, 3) }
			local descriptor = PsdDescriptor.read(block, 57)
			if descriptor then
				layer.text = string.gsub(string.gsub(descriptor["Txt "] or "", "\r", "\n"), "\n$", "")
				layer.textTransform = transform
				if descriptor.EngineData then
					local ok, style = pcall(PsdDescriptor.readTextStyle, descriptor.EngineData)
					layer.textStyle = if ok then style else nil
				end
			end
		elseif key == "SoCo" or key == "GdFl" or key == "PtFl" then
			layer.fillKind = key
			layer.fill = PsdDescriptor.read(buffer.readstring(data, start, length), 5)
		elseif key == "vmsk" or key == "vsms" then
			local ok, mask =
				pcall(readVectorMask, buffer.readstring(data, start, length), document.width, document.height)
			layer.vectorMask = if ok then mask else nil
		elseif ADJUSTMENT_KEYS[key] then
			layer.adjustment = key
		end
		reader.position = start + length + length % 2
	end
end

local function readLayers(data: buffer, reader, document)
	local count = math.abs(reader.i16())
	local layers = {}
	for index = 1, count do
		local top, left, bottom, right = reader.i32(), reader.i32(), reader.i32(), reader.i32()
		local channels = {}
		for channel = 1, reader.u16() do
			channels[channel] = { id = reader.i16(), length = reader.u32() }
		end
		if reader.string(4) ~= "8BIM" then
			error(string.format("Layer %d has an invalid blend-mode signature.", index))
		end
		local layer = {
			index = index,
			top = top,
			left = left,
			width = math.max(0, right - left),
			height = math.max(0, bottom - top),
			blendMode = BLEND_MODES[reader.string(4)] or "NORMAL",
			opacity = reader.u8(),
			clipping = reader.u8(),
			fillOpacity = 1,
			sectionType = 0,
			channelInfo = channels,
		}
		layer.visible = bit32.band(reader.u8(), 2) == 0
		reader.skip(1)
		local extraLength = reader.u32()
		local finish = reader.position + extraLength

		local maskLength = reader.u32()
		local maskEnd = reader.position + maskLength
		if maskLength >= 18 then
			local mTop, mLeft, mBottom, mRight = reader.i32(), reader.i32(), reader.i32(), reader.i32()
			local outside, flags = reader.u8(), reader.u8()
			layer.maskInfo = {
				x = mLeft,
				y = mTop,
				w = math.max(0, mRight - mLeft),
				h = math.max(0, mBottom - mTop),
				outside = outside,
				disabled = bit32.band(flags, 2) ~= 0,
				inverted = bit32.band(flags, 4) ~= 0,
			}
		end
		reader.position = maskEnd
		reader.skip(reader.u32())
		local nameLength = reader.u8()
		layer.name = reader.string(nameLength)
		reader.skip((4 - (nameLength + 1) % 4) % 4)
		readTaggedBlocks(data, reader, finish, layer, document)
		reader.position = finish
		layers[index] = layer
	end

	for _, layer in layers do
		Yield.check()
		local channels = {}
		for _, info in layer.channelInfo do
			local start = reader.position
			reader.skip(info.length)
			local isMask = info.id == -2
			local w = if isMask and layer.maskInfo then layer.maskInfo.w else layer.width
			local h = if isMask and layer.maskInfo then layer.maskInfo.h else layer.height
			if info.id >= -2 and info.id <= 2 and info.length > 2 and w > 0 and h > 0 then
				local compression = readu8(data, start) * 256 + readu8(data, start + 1)
				local ok, plane = pcall(decodeChannel, data, start + 2, compression, w, h, document.depth)
				if ok then
					channels[info.id] = plane
				else
					table.insert(
						document.warnings,
						string.format("Layer '%s' contains unreadable pixels: %s", layer.name, tostring(plane))
					)
				end
			end
		end
		layer.pixels = combine(channels, layer.width * layer.height)
		if layer.maskInfo and not layer.maskInfo.disabled then
			local info = layer.maskInfo
			local plane = channels[-2] or buffer.create(0)
			if not channels[-2] then
				info.w, info.h = 0, 0
			end
			if info.inverted then
				info.outside = 255 - info.outside
				for index = 0, buffer.len(plane) - 1 do
					writeu8(plane, index, 255 - readu8(plane, index))
				end
			end
			layer.mask = { x = info.x, y = info.y, w = info.w, h = info.h, data = plane, outside = info.outside }
		end
		layer.channelInfo, layer.maskInfo = nil, nil
	end
	return layers
end

-- Records are stored bottom-to-top with a group's divider below its children
-- and its header above them.
local function buildTree(layers)
	local roots = {}
	local stack = { roots }
	for index = #layers, 1, -1 do
		local layer = layers[index]
		if layer.sectionType == 1 or layer.sectionType == 2 then
			layer.children = {}
			table.insert(stack[#stack], 1, layer)
			table.insert(stack, layer.children)
		elseif layer.sectionType == 3 then
			if #stack > 1 then
				table.remove(stack)
			end
		else
			table.insert(stack[#stack], 1, layer)
		end
	end
	return roots
end

local function readComposite(data: buffer, reader, document, channelCount: number)
	local w, h, step = document.width, document.height, document.depth // 8
	local compression = reader.u16()
	local position = reader.position
	local channels = {}
	local used = math.min(channelCount, if document.colorMode == 1 then 1 else 3)
	local rowTable, cursor = position, position + channelCount * h * 2
	for channel = 0, used - 1 do
		local plane
		if compression == 0 then
			plane = decodeChannel(data, position + channel * w * h * step, 0, w, h, document.depth)
		elseif compression == 1 then
			local raw = buffer.create(w * h * step)
			for row = 0, h - 1 do
				local at = rowTable + (channel * h + row) * 2
				local length = readu8(data, at) * 256 + readu8(data, at + 1)
				unpackRow(data, cursor, cursor + length, raw, row * w * step, w * step)
				cursor += length
			end
			plane = raw
			if step == 2 then
				plane = decodeChannel(raw, 0, 0, w, h, 16)
			end
		else
			return nil
		end
		channels[channel] = plane
	end
	return combine(channels, w * h)
end

function PsdParser.parse(source: string)
	if type(source) ~= "string" or #source < 26 then
		error("Choose a valid Photoshop PSD file.")
	end
	local data = buffer.fromstring(source)
	local reader = newReader(data)
	if reader.string(4) ~= "8BPS" then
		error("The selected file is not a Photoshop PSD.")
	end
	if reader.u16() ~= 1 then
		error("PSB files are not supported yet. Save the design as a standard PSD.")
	end
	reader.skip(6)
	local channelCount = reader.u16()
	local height, width = reader.u32(), reader.u32()
	local depth, colorMode = reader.u16(), reader.u16()
	if depth ~= 8 and depth ~= 16 then
		error(string.format("This PSD uses %d-bit channels. Save an 8-bit or 16-bit copy before importing.", depth))
	end
	if colorMode ~= 3 and colorMode ~= 1 then
		error("Only RGB and grayscale documents are supported. Use Image > Mode > RGB Color before importing.")
	end
	local document = {
		width = width,
		height = height,
		depth = depth,
		colorMode = colorMode,
		globalAngle = 120,
		warnings = {},
	}
	reader.skip(reader.u32())

	local resourcesEnd = reader.u32()
	resourcesEnd += reader.position
	while reader.position + 12 <= resourcesEnd do
		if reader.string(4) ~= "8BIM" then
			break
		end
		local id = reader.u16()
		local nameLength = reader.u8()
		reader.skip(nameLength + (nameLength + 1) % 2)
		local length = reader.u32()
		local start = reader.position
		if id == 1037 and length >= 4 then
			document.globalAngle = reader.i32()
		end
		reader.position = start + length + length % 2
	end
	reader.position = resourcesEnd

	local layers = {}
	local sectionEnd = reader.u32()
	sectionEnd += reader.position
	if sectionEnd > reader.position then
		local infoLength = reader.u32()
		local infoEnd = reader.position + infoLength
		if infoLength > 0 then
			layers = readLayers(data, reader, document)
		end
		reader.position = infoEnd
		if #layers == 0 and reader.position + 4 <= sectionEnd then
			-- 16-bit documents store their layers in a tagged block instead.
			reader.skip(reader.u32())
			while reader.position + 12 <= sectionEnd do
				local signature = reader.string(4)
				if signature ~= "8BIM" and signature ~= "8B64" then
					break
				end
				local key, length = reader.string(4), reader.u32()
				local start = reader.position
				if key == "Lr16" or key == "Layr" then
					layers = readLayers(data, reader, document)
					break
				end
				reader.position = start + math.ceil(length / 4) * 4
			end
		end
	end
	if #layers == 0 then
		error("This PSD does not contain readable Photoshop layers.")
	end
	reader.position = sectionEnd

	document.layers = layers
	document.tree = buildTree(layers)
	-- Photoshop's own flattened render; used to verify the rebuilt design.
	local ok, composite = pcall(readComposite, data, reader, document, channelCount)
	document.compositePixels = if ok then composite else nil
	return document
end

return PsdParser
