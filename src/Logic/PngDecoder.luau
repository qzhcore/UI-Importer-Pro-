--!native
--!optimize 2
local Deflate = require(script.Parent.Deflate)
local Yield = require(script.Parent.Yield)

local PngDecoder = {}

local PNG_SIGNATURE = "\137PNG\r\n\026\n"
local MAX_PIXELS = 64 * 1024 * 1024
local CHANNELS_BY_COLOR_TYPE = { [0] = 1, [2] = 3, [3] = 1, [4] = 2, [6] = 4 }

-- Adam7 passes: x start, y start, x step, y step
local ADAM7 =
	{ { 0, 0, 8, 8 }, { 4, 0, 8, 8 }, { 0, 4, 4, 8 }, { 2, 0, 4, 4 }, { 0, 2, 2, 4 }, { 1, 0, 2, 2 }, { 0, 1, 1, 2 } }

local readu8, writeu8 = buffer.readu8, buffer.writeu8
local band, rshift = bit32.band, bit32.rshift

local function unfilter(raw: buffer, start: number, rowBytes: number, height: number, bpp: number)
	for y = 0, height - 1 do
		if y % 64 == 0 then
			Yield.check()
		end
		local row = start + y * (rowBytes + 1)
		local filter = readu8(raw, row)
		row += 1
		local above = row - rowBytes - 1
		if filter == 1 then
			for x = bpp, rowBytes - 1 do
				writeu8(raw, row + x, band(readu8(raw, row + x) + readu8(raw, row + x - bpp), 255))
			end
		elseif filter == 2 then
			if y > 0 then
				for x = 0, rowBytes - 1 do
					writeu8(raw, row + x, band(readu8(raw, row + x) + readu8(raw, above + x), 255))
				end
			end
		elseif filter == 3 then
			for x = 0, rowBytes - 1 do
				local left = if x >= bpp then readu8(raw, row + x - bpp) else 0
				local up = if y > 0 then readu8(raw, above + x) else 0
				writeu8(raw, row + x, band(readu8(raw, row + x) + rshift(left + up, 1), 255))
			end
		elseif filter == 4 then
			for x = 0, rowBytes - 1 do
				local left = if x >= bpp then readu8(raw, row + x - bpp) else 0
				local up = if y > 0 then readu8(raw, above + x) else 0
				local corner = if x >= bpp and y > 0 then readu8(raw, above + x - bpp) else 0
				local pa, pb, pc = math.abs(up - corner), math.abs(left - corner), math.abs(left + up - 2 * corner)
				local predictor = if pa <= pb and pa <= pc then left elseif pb <= pc then up else corner
				writeu8(raw, row + x, band(readu8(raw, row + x) + predictor, 255))
			end
		elseif filter ~= 0 then
			error(string.format("PNG row %d uses unknown filter %d.", y + 1, filter))
		end
	end
end

function PngDecoder.decode(data: string)
	if string.sub(data, 1, 8) ~= PNG_SIGNATURE then
		error("Image is not a PNG file.")
	end
	local width, height, bitDepth, colorType, interlace
	local palette, transparency
	local parts = {}
	local position = 9
	while position + 7 <= #data do
		local length, chunkType = string.unpack(">I4c4", data, position)
		local first = position + 8
		if first + length + 3 > #data then
			error("PNG file contains a truncated chunk.")
		end
		if chunkType == "IHDR" then
			width, height, bitDepth, colorType, _, _, interlace = string.unpack(">I4I4BBBBB", data, first)
		elseif chunkType == "PLTE" then
			palette = string.sub(data, first, first + length - 1)
		elseif chunkType == "tRNS" then
			transparency = string.sub(data, first, first + length - 1)
		elseif chunkType == "IDAT" then
			table.insert(parts, string.sub(data, first, first + length - 1))
		elseif chunkType == "IEND" then
			break
		end
		position = first + length + 4
	end
	if not width or width == 0 or height == 0 then
		error("PNG file is missing valid dimensions.")
	end
	if width * height > MAX_PIXELS then
		error("PNG image exceeds the 64 megapixel safety limit.")
	end
	local channels = CHANNELS_BY_COLOR_TYPE[colorType]
	if not channels then
		error(string.format("PNG color type %s is unsupported.", tostring(colorType)))
	end
	if colorType == 3 and not palette then
		error("Indexed PNG image is missing its palette.")
	end
	if #parts == 0 then
		error("PNG image has no pixel data.")
	end

	local bitsPerPixel = channels * bitDepth
	local bpp = math.max(1, bitsPerPixel // 8)
	local passes = if interlace == 1 then ADAM7 else { { 0, 0, 1, 1 } }
	local expected = 0
	for _, pass in passes do
		local pw = math.ceil((width - pass[1]) / pass[3])
		local ph = math.ceil((height - pass[2]) / pass[4])
		if pw > 0 and ph > 0 then
			expected += (math.ceil(pw * bitsPerPixel / 8) + 1) * ph
		end
	end
	local compressed = buffer.fromstring(table.concat(parts))
	local raw, rawSize = Deflate.decompressBuffer(compressed, 2, expected)
	if rawSize < expected then
		error(string.format("PNG pixels are truncated (expected %d bytes, found %d).", expected, rawSize))
	end

	local pixels = buffer.create(width * height * 4)
	local paletteData = buffer.create(1024)
	if palette then
		for index = 0, math.min(256, #palette // 3) - 1 do
			local r, g, b = string.byte(palette, index * 3 + 1, index * 3 + 3)
			writeu8(paletteData, index * 4, r)
			writeu8(paletteData, index * 4 + 1, g)
			writeu8(paletteData, index * 4 + 2, b)
			writeu8(
				paletteData,
				index * 4 + 3,
				if transparency then string.byte(transparency, index + 1) or 255 else 255
			)
		end
	end
	local keyR, keyG, keyB = -1, -1, -1
	if transparency and colorType == 0 then
		keyR = string.unpack(">I2", transparency)
	elseif transparency and colorType == 2 then
		keyR, keyG, keyB = string.unpack(">I2I2I2", transparency)
	end

	local start = 0
	local step = bitDepth // 8
	for _, pass in passes do
		local x0: number, y0: number, dx: number, dy: number = pass[1], pass[2], pass[3], pass[4]
		local pw, ph = math.ceil((width - x0) / dx), math.ceil((height - y0) / dy)
		if pw > 0 and ph > 0 then
			local rowBytes = math.ceil(pw * bitsPerPixel / 8)
			unfilter(raw, start, rowBytes, ph, bpp)
			for y = 0, ph - 1 do
				local row = start + y * (rowBytes + 1) + 1
				local target = ((y0 + y * dy) * width + x0) * 4
				if colorType == 6 and bitDepth == 8 and dx == 1 then
					buffer.copy(pixels, target, raw, row, rowBytes)
				else
					for x = 0, pw - 1 do
						local o = target + x * dx * 4
						if colorType == 0 or colorType == 3 then
							local sample
							if bitDepth >= 8 then
								sample = readu8(raw, row + x * step)
							else
								local bit = x * bitDepth
								local shift = 8 - bitDepth - bit % 8
								sample = band(rshift(readu8(raw, row + bit // 8), shift), bit32.lshift(1, bitDepth) - 1)
							end
							if colorType == 3 then
								buffer.copy(pixels, o, paletteData, sample * 4, 4)
							else
								local gray = if bitDepth < 8
									then sample * 255 // (bit32.lshift(1, bitDepth) - 1)
									else sample
								writeu8(pixels, o, gray)
								writeu8(pixels, o + 1, gray)
								writeu8(pixels, o + 2, gray)
								local key = if bitDepth == 16
									then sample * 256 + readu8(raw, row + x * 2 + 1)
									else sample
								writeu8(pixels, o + 3, if key == keyR then 0 else 255)
							end
						elseif colorType == 2 then
							local s = row + x * 3 * step
							local r, g, b = readu8(raw, s), readu8(raw, s + step), readu8(raw, s + 2 * step)
							writeu8(pixels, o, r)
							writeu8(pixels, o + 1, g)
							writeu8(pixels, o + 2, b)
							local transparent = step == 1 and r == keyR and g == keyG and b == keyB
							writeu8(pixels, o + 3, if transparent then 0 else 255)
						elseif colorType == 4 then
							local s = row + x * 2 * step
							local gray = readu8(raw, s)
							writeu8(pixels, o, gray)
							writeu8(pixels, o + 1, gray)
							writeu8(pixels, o + 2, gray)
							writeu8(pixels, o + 3, readu8(raw, s + step))
						else
							local s = row + x * 4 * step
							for c = 0, 3 do
								writeu8(pixels, o + c, readu8(raw, s + c * step))
							end
						end
					end
				end
			end
			start += (rowBytes + 1) * ph
		end
	end
	return { width = width, height = height, pixels = pixels }
end

return PngDecoder
