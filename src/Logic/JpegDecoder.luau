--!native
--!optimize 2
-- Baseline and progressive JPEG decoder (Huffman coded, 8-bit).
local Yield = require(script.Parent.Yield)

local JpegDecoder = {}

local readu8, writeu8, readi16, writei16 = buffer.readu8, buffer.writeu8, buffer.readi16, buffer.writei16
local band, bor, lshift, rshift = bit32.band, bit32.bor, bit32.lshift, bit32.rshift

local ZIGZAG = {
	0,
	1,
	8,
	16,
	9,
	2,
	3,
	10,
	17,
	24,
	32,
	25,
	18,
	11,
	4,
	5,
	12,
	19,
	26,
	33,
	40,
	48,
	41,
	34,
	27,
	20,
	13,
	6,
	7,
	14,
	21,
	28,
	35,
	42,
	49,
	56,
	57,
	50,
	43,
	36,
	29,
	22,
	15,
	23,
	30,
	37,
	44,
	51,
	58,
	59,
	52,
	45,
	38,
	31,
	39,
	46,
	53,
	60,
	61,
	54,
	47,
	55,
	62,
	63,
}

local COSINES = table.create(64, 0)
for x = 0, 7 do
	for u = 0, 7 do
		COSINES[x * 8 + u + 1] = math.cos((2 * x + 1) * u * math.pi / 16) * (if u == 0 then math.sqrt(0.125) else 0.5)
	end
end

local function buildHuffman(counts: { number }, symbols: { number })
	-- lookup[16-bit prefix] would be large; use canonical min/max codes instead.
	local maxCode, offset = table.create(17, -1), table.create(17, 0)
	local code, index = 0, 0
	for length = 1, 16 do
		local count = counts[length]
		offset[length] = index - code
		if count > 0 then
			index += count
			code += count
			maxCode[length] = code - 1
		end
		code *= 2
	end
	return { maxCode = maxCode, offset = offset, symbols = symbols }
end

function JpegDecoder.decode(data: string)
	local input = buffer.fromstring(data)
	local length = buffer.len(input)
	local position = 2
	local quantization, dcTables, acTables = {}, {}, {}
	local components, componentById = {}, {}
	local width, height, progressive, restartInterval = 0, 0, false, 0
	local maxH, maxV = 1, 1
	local adobeTransform

	local function u16(at: number): number
		return readu8(input, at) * 256 + readu8(input, at + 1)
	end

	local bits, bitCount = 0, 0
	local function bit(): number
		if bitCount == 0 then
			if position < length then
				bits = readu8(input, position)
				if bits == 0xFF then
					if position + 1 < length and readu8(input, position + 1) == 0 then
						position += 2
					else
						bits = 0 -- marker reached: feed zeros
					end
				else
					position += 1
				end
			else
				bits = 0
			end
			bitCount = 8
		end
		bitCount -= 1
		return band(rshift(bits, bitCount), 1)
	end
	local function receive(count: number): number
		local value = 0
		for _ = 1, count do
			value = value * 2 + bit()
		end
		return value
	end
	local function extend(count: number): number
		if count == 0 then
			return 0
		end
		local value = receive(count)
		return if value < lshift(1, count - 1) then value - lshift(1, count) + 1 else value
	end
	local function huffman(tree): number
		local code = 0
		for size = 1, 16 do
			code = code * 2 + bit()
			if code <= tree.maxCode[size] then
				return tree.symbols[code + tree.offset[size] + 1]
			end
		end
		error("JPEG contains an invalid Huffman code.")
	end

	local function decodeScan(scan, spectralStart, spectralEnd, high, low)
		local eobRun = 0
		bits, bitCount = 0, 0
		for _, entry in scan do
			entry.component.prediction = 0
		end
		local scale, negative = lshift(1, low), -lshift(1, low)

		local function decodeBlock(entry, base: number)
			local component = entry.component
			local coefficients: buffer = component.coefficients
			if high == 0 then
				local k = spectralStart
				if k == 0 then
					component.prediction += extend(huffman(entry.dc))
					writei16(coefficients, base, component.prediction * scale)
					k = 1
				end
				if spectralEnd == 0 then
					return
				end
				if eobRun > 0 then
					eobRun -= 1
					return
				end
				while k <= spectralEnd do
					local rs = huffman(entry.ac)
					local run, size = rshift(rs, 4), band(rs, 15)
					if size == 0 then
						if run < 15 then
							if progressive then
								eobRun = lshift(1, run) - 1 + receive(run)
							end
							break
						end
						k += 16
					else
						k += run
						if k > 63 then
							break
						end
						writei16(coefficients, base + ZIGZAG[k + 1] * 2, extend(size) * scale)
						k += 1
					end
				end
				return
			end
			-- Successive approximation refinement.
			if spectralStart == 0 then
				if bit() == 1 then
					writei16(coefficients, base, bor(readi16(coefficients, base), scale))
				end
				return
			end
			local k = spectralStart
			local function refine(offset: number)
				local value = readi16(coefficients, offset)
				if bit() == 1 and band(math.abs(value), scale) == 0 then
					writei16(coefficients, offset, if value > 0 then value + scale else value - scale)
				end
			end
			if eobRun == 0 then
				while k <= spectralEnd do
					local rs = huffman(entry.ac)
					local run, size = rshift(rs, 4), band(rs, 15)
					local value = 0
					if size == 0 then
						if run < 15 then
							eobRun = lshift(1, run) + receive(run)
							break
						end
					else
						value = if bit() == 1 then scale else negative
					end
					while k <= spectralEnd do
						local offset = base + ZIGZAG[k + 1] * 2
						k += 1
						if readi16(coefficients, offset) ~= 0 then
							refine(offset)
						elseif run == 0 then
							if value ~= 0 then
								writei16(coefficients, offset, value)
							end
							break
						else
							run -= 1
						end
					end
				end
			end
			if eobRun > 0 then
				while k <= spectralEnd do
					local offset = base + ZIGZAG[k + 1] * 2
					if readi16(coefficients, offset) ~= 0 then
						refine(offset)
					end
					k += 1
				end
				eobRun -= 1
			end
		end

		local single = #scan == 1
		local first = scan[1].component
		local columns = if single
			then math.ceil(math.ceil(width * first.h / maxH) / 8)
			else math.ceil(width / (8 * maxH))
		local rows = if single
			then math.ceil(math.ceil(height * first.v / maxV) / 8)
			else math.ceil(height / (8 * maxV))
		local sinceRestart = 0
		for row = 0, rows - 1 do
			Yield.check()
			for column = 0, columns - 1 do
				if restartInterval > 0 and sinceRestart == restartInterval then
					sinceRestart, bitCount, eobRun = 0, 0, 0
					while position + 1 < length do
						local marker = readu8(input, position + 1)
						if readu8(input, position) == 0xFF and marker >= 0xD0 and marker <= 0xD7 then
							position += 2
							break
						end
						position += 1
					end
					for _, entry in scan do
						entry.component.prediction = 0
					end
				end
				if single then
					decodeBlock(scan[1], (row * first.blocksWide + column) * 128)
				else
					for _, entry in scan do
						local component = entry.component
						for v = 0, component.v - 1 do
							for h = 0, component.h - 1 do
								local block = (row * component.v + v) * component.blocksWide + column * component.h + h
								decodeBlock(entry, block * 128)
							end
						end
					end
				end
				sinceRestart += 1
			end
		end
		bitCount = 0
	end

	while position + 3 < length do
		if readu8(input, position) ~= 0xFF then
			position += 1
			continue
		end
		local marker = readu8(input, position + 1)
		if marker == 0xFF then
			position += 1
			continue
		end
		position += 2
		if marker == 0xD9 then
			break
		elseif marker == 0 or marker == 1 or (marker >= 0xD0 and marker <= 0xD8) then
			continue
		end
		local segmentEnd = position + u16(position)
		local at = position + 2
		if marker == 0xDB then
			while at < segmentEnd do
				local info = readu8(input, at)
				at += 1
				local values = table.create(64, 0)
				for index = 1, 64 do
					if info >= 16 then
						values[ZIGZAG[index] + 1] = u16(at)
						at += 2
					else
						values[ZIGZAG[index] + 1] = readu8(input, at)
						at += 1
					end
				end
				quantization[band(info, 15)] = values
			end
		elseif marker == 0xC4 then
			while at < segmentEnd do
				local info = readu8(input, at)
				local counts, total = {}, 0
				for index = 1, 16 do
					counts[index] = readu8(input, at + index)
					total += counts[index]
				end
				at += 17
				local symbols = table.create(total, 0)
				for index = 1, total do
					symbols[index] = readu8(input, at + index - 1)
				end
				at += total
				local target = if info >= 16 then acTables else dcTables
				target[band(info, 15)] = buildHuffman(counts, symbols)
			end
		elseif marker == 0xC0 or marker == 0xC1 or marker == 0xC2 then
			progressive = marker == 0xC2
			if readu8(input, at) ~= 8 then
				error("Only 8-bit JPEG images are supported.")
			end
			height, width = u16(at + 1), u16(at + 3)
			if width * height > 64 * 1024 * 1024 then
				error("JPEG image exceeds the 64 megapixel safety limit.")
			end
			for index = 0, readu8(input, at + 5) - 1 do
				local offset = at + 6 + index * 3
				local sampling = readu8(input, offset + 1)
				local component = {
					h = rshift(sampling, 4),
					v = band(sampling, 15),
					quantizationId = readu8(input, offset + 2),
					prediction = 0,
				}
				maxH, maxV = math.max(maxH, component.h), math.max(maxV, component.v)
				components[index + 1] = component
				componentById[readu8(input, offset)] = component
			end
			for _, component in components do
				component.blocksWide = math.ceil(width / (8 * maxH)) * component.h
				component.blocksHigh = math.ceil(height / (8 * maxV)) * component.v
				component.coefficients = buffer.create(component.blocksWide * component.blocksHigh * 128)
			end
		elseif marker == 0xDD then
			restartInterval = u16(at)
		elseif marker == 0xEE and segmentEnd - at >= 12 and buffer.readstring(input, at, 5) == "Adobe" then
			adobeTransform = readu8(input, at + 11)
		elseif marker == 0xDA then
			local count = readu8(input, at)
			local scan = {}
			for index = 0, count - 1 do
				local tables = readu8(input, at + 2 + index * 2)
				scan[index + 1] = {
					component = componentById[readu8(input, at + 1 + index * 2)],
					dc = dcTables[rshift(tables, 4)],
					ac = acTables[band(tables, 15)],
				}
			end
			at += 1 + count * 2
			local approximation = readu8(input, at + 2)
			position = segmentEnd
			decodeScan(
				scan,
				readu8(input, at),
				readu8(input, at + 1),
				rshift(approximation, 4),
				band(approximation, 15)
			)
			continue
		elseif marker >= 0xC3 and marker <= 0xCF and marker ~= 0xC8 and marker ~= 0xCC then
			error("This JPEG uses an unsupported (lossless or arithmetic) encoding.")
		end
		position = segmentEnd
	end
	if width == 0 or #components == 0 then
		error("JPEG image has no frame data.")
	end

	for _, component in components do
		local coefficients: buffer, quant = component.coefficients, quantization[component.quantizationId]
		local stride: number = component.blocksWide * 8
		local plane = buffer.create(stride * component.blocksHigh * 8)
		local work = table.create(64, 0)
		for block = 0, component.blocksWide * component.blocksHigh - 1 do
			if block % 512 == 0 then
				Yield.check()
			end
			local base = block * 128
			for v = 0, 7 do
				local c0, c1, c2, c3 = 0, 0, 0, 0
				local c4, c5, c6, c7 = 0, 0, 0, 0
				c0 = readi16(coefficients, base + v * 16) * quant[v * 8 + 1]
				c1 = readi16(coefficients, base + v * 16 + 2) * quant[v * 8 + 2]
				c2 = readi16(coefficients, base + v * 16 + 4) * quant[v * 8 + 3]
				c3 = readi16(coefficients, base + v * 16 + 6) * quant[v * 8 + 4]
				c4 = readi16(coefficients, base + v * 16 + 8) * quant[v * 8 + 5]
				c5 = readi16(coefficients, base + v * 16 + 10) * quant[v * 8 + 6]
				c6 = readi16(coefficients, base + v * 16 + 12) * quant[v * 8 + 7]
				c7 = readi16(coefficients, base + v * 16 + 14) * quant[v * 8 + 8]
				for x = 0, 7 do
					local k = x * 8
					work[v * 8 + x + 1] = c0 * COSINES[k + 1]
						+ c1 * COSINES[k + 2]
						+ c2 * COSINES[k + 3]
						+ c3 * COSINES[k + 4]
						+ c4 * COSINES[k + 5]
						+ c5 * COSINES[k + 6]
						+ c6 * COSINES[k + 7]
						+ c7 * COSINES[k + 8]
				end
			end
			local origin = (block // component.blocksWide) * 8 * stride + (block % component.blocksWide) * 8
			for x = 0, 7 do
				for y = 0, 7 do
					local k, sum = y * 8, 128.5
					for v = 0, 7 do
						sum += work[v * 8 + x + 1] * COSINES[k + v + 1]
					end
					writeu8(plane, origin + y * stride + x, math.clamp(math.floor(sum), 0, 255))
				end
			end
		end
		component.plane, component.stride = plane, stride
		component.coefficients = nil
	end

	local pixels = buffer.create(width * height * 4)
	local count = #components
	local isYcc = if count == 3 then adobeTransform ~= 0 else adobeTransform == 2
	local samples = table.create(4, 0)
	for y = 0, height - 1 do
		if y % 32 == 0 then
			Yield.check()
		end
		for x = 0, width - 1 do
			for index, component in components do
				local sx, sy = x * component.h // maxH, y * component.v // maxV
				samples[index] = readu8(component.plane, sy * component.stride + sx)
			end
			local r, g, b = samples[1], samples[1], samples[1]
			if count >= 3 then
				g, b = samples[2], samples[3]
				if isYcc then
					local cb, cr = g - 128, b - 128
					local luma = r
					r = math.clamp(luma + 1.402 * cr, 0, 255)
					g = math.clamp(luma - 0.344136 * cb - 0.714136 * cr, 0, 255)
					b = math.clamp(luma + 1.772 * cb, 0, 255)
				end
				if count == 4 then
					-- Adobe CMYK JPEGs store inverted ink values.
					local k = samples[4] / 255
					r, g, b = r * k, g * k, b * k
				end
			end
			local o = (y * width + x) * 4
			writeu8(pixels, o, math.floor(r + 0.5))
			writeu8(pixels, o + 1, math.floor(g + 0.5))
			writeu8(pixels, o + 2, math.floor(b + 0.5))
			writeu8(pixels, o + 3, 255)
		end
	end
	return { width = width, height = height, pixels = pixels }
end

return JpegDecoder
