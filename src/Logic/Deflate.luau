--!native
--!optimize 2
-- DEFLATE (RFC 1951) decoder writing straight into a growable buffer. Symbols
-- are resolved through lookup tables instead of one bit at a time.
local Yield = require(script.Parent.Yield)

local Deflate = {}

local MAX_OUTPUT_BYTES = 512 * 1024 * 1024
local FAST_BITS = 10

local LENGTH_BASE = {
	3,
	4,
	5,
	6,
	7,
	8,
	9,
	10,
	11,
	13,
	15,
	17,
	19,
	23,
	27,
	31,
	35,
	43,
	51,
	59,
	67,
	83,
	99,
	115,
	131,
	163,
	195,
	227,
	258,
}
local LENGTH_EXTRA = { 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0 }
local DISTANCE_BASE = {
	1,
	2,
	3,
	4,
	5,
	7,
	9,
	13,
	17,
	25,
	33,
	49,
	65,
	97,
	129,
	193,
	257,
	385,
	513,
	769,
	1025,
	1537,
	2049,
	3073,
	4097,
	6145,
	8193,
	12289,
	16385,
	24577,
}
local DISTANCE_EXTRA =
	{ 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13 }
local CODE_LENGTH_ORDER = { 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 }

local readu8, writeu8, readu16, writeu16 = buffer.readu8, buffer.writeu8, buffer.readu16, buffer.writeu16
local band, rshift, lshift, bor = bit32.band, bit32.rshift, bit32.lshift, bit32.bor

-- fast[reversed code prefix] = symbol * 16 + length; longer codes fall back to
-- canonical decoding.
local function buildTree(lengths: { number }, count: number)
	local counts = table.create(16, 0)
	for index = 1, count do
		counts[lengths[index] + 1] += 1
	end
	counts[1] = 0
	local offsets = table.create(17, 0)
	local nextCode = table.create(17, 0)
	local code = 0
	for length = 1, 15 do
		code = (code + counts[length]) * 2
		nextCode[length + 1] = code
		offsets[length + 1] = offsets[length] + counts[length]
	end
	local symbols = table.create(count, 0)
	local cursor = table.clone(offsets)
	local fast = buffer.create(lshift(1, FAST_BITS) * 2)
	for index = 1, count do
		local length = lengths[index]
		if length > 0 then
			symbols[cursor[length + 1] + 1] = index - 1
			cursor[length + 1] += 1
			local value = nextCode[length + 1]
			nextCode[length + 1] = value + 1
			if length <= FAST_BITS then
				local reversed = 0
				for _ = 1, length do
					reversed = bor(lshift(reversed, 1), band(value, 1))
					value = rshift(value, 1)
				end
				for slot = reversed, lshift(1, FAST_BITS) - 1, lshift(1, length) do
					writeu16(fast, slot * 2, (index - 1) * 16 + length)
				end
			end
		end
	end
	return { fast = fast, counts = counts, symbols = symbols }
end

local fixedLiteral, fixedDistance

local function fixedTrees()
	if not fixedLiteral then
		local lengths = table.create(288, 8)
		for symbol = 144, 255 do
			lengths[symbol + 1] = 9
		end
		for symbol = 256, 279 do
			lengths[symbol + 1] = 7
		end
		fixedLiteral = buildTree(lengths, 288)
		fixedDistance = buildTree(table.create(30, 5), 30)
	end
	return fixedLiteral, fixedDistance
end

-- Decodes one DEFLATE stream. `sizeHint` avoids repeated reallocation.
function Deflate.decompressBuffer(input: buffer, start: number, sizeHint: number?): (buffer, number)
	local inputLength = buffer.len(input)
	local position = start
	local bits, bitCount = 0, 0
	local capacity = math.max(sizeHint or 0, 1024)
	local output = buffer.create(capacity)
	local size = 0

	local function reserve(extra: number)
		if size + extra > capacity then
			while size + extra > capacity do
				capacity *= 2
			end
			if capacity > MAX_OUTPUT_BYTES * 2 then
				error("Decompressed data exceeds the 512 MB safety limit.")
			end
			local grown = buffer.create(capacity)
			buffer.copy(grown, 0, output, 0, size)
			output = grown
		end
	end

	local function need(count: number)
		while bitCount < count do
			if position >= inputLength then
				-- Trailing zero bits are only legal while finishing the last symbol.
				if position > inputLength + 4 then
					error("Unexpected end of DEFLATE stream.")
				end
			else
				bits = bor(bits, lshift(readu8(input, position), bitCount))
			end
			position += 1
			bitCount += 8
		end
	end

	local function take(count: number): number
		if count == 0 then
			return 0
		end
		need(count)
		local value = band(bits, lshift(1, count) - 1)
		bits = rshift(bits, count)
		bitCount -= count
		return value
	end

	local function symbol(tree): number
		need(15)
		local entry = readu16(tree.fast, band(bits, 1023) * 2)
		if entry > 0 then
			local length = band(entry, 15)
			bits = rshift(bits, length)
			bitCount -= length
			return rshift(entry, 4)
		end
		local code, first, index = 0, 0, 0
		for length = 1, 15 do
			code = bor(code, band(bits, 1))
			bits = rshift(bits, 1)
			bitCount -= 1
			local count = tree.counts[length + 1]
			if code - first < count then
				return tree.symbols[index + code - first + 1]
			end
			index += count
			first = (first + count) * 2
			code *= 2
		end
		error("Invalid Huffman code in DEFLATE stream.")
	end

	local final = false
	while not final do
		Yield.check()
		final = take(1) == 1
		local kind = take(2)
		if kind == 0 then
			local drop = bitCount % 8
			bits = rshift(bits, drop)
			bitCount -= drop
			local length = take(8) + take(8) * 256
			local inverse = take(8) + take(8) * 256
			if length + inverse ~= 65535 then
				error("Invalid uncompressed DEFLATE block length.")
			end
			position -= bitCount // 8
			bits, bitCount = 0, 0
			if position + length > inputLength then
				error("Unexpected end of DEFLATE stream.")
			end
			reserve(length)
			buffer.copy(output, size, input, position, length)
			size += length
			position += length
		elseif kind == 3 then
			error("Reserved DEFLATE block type.")
		else
			local literals, distances
			if kind == 1 then
				literals, distances = fixedTrees()
			else
				local literalCount, distanceCount, codeCount = take(5) + 257, take(5) + 1, take(4) + 4
				local codeLengths = table.create(19, 0)
				for index = 1, codeCount do
					codeLengths[CODE_LENGTH_ORDER[index] + 1] = take(3)
				end
				local codeTree = buildTree(codeLengths, 19)
				local lengths = table.create(320, 0)
				local filled, total = 0, literalCount + distanceCount
				while filled < total do
					local value = symbol(codeTree)
					local repeated, times = value, 1
					if value == 16 then
						if filled == 0 then
							error("Invalid repeated code length in DEFLATE stream.")
						end
						repeated, times = lengths[filled], take(2) + 3
					elseif value == 17 then
						repeated, times = 0, take(3) + 3
					elseif value == 18 then
						repeated, times = 0, take(7) + 11
					end
					if filled + times > total then
						error("DEFLATE code lengths exceed the announced count.")
					end
					for _ = 1, times do
						filled += 1
						lengths[filled] = repeated
					end
				end
				local distanceLengths = table.move(lengths, literalCount + 1, total, 1, table.create(distanceCount))
				literals = buildTree(lengths, literalCount)
				distances = buildTree(distanceLengths, distanceCount)
			end

			while true do
				local value = symbol(literals)
				if value < 256 then
					if size >= capacity then
						reserve(1)
					end
					writeu8(output, size, value)
					size += 1
				elseif value == 256 then
					break
				else
					if value > 285 then
						error("Invalid DEFLATE literal/length symbol.")
					end
					local length = LENGTH_BASE[value - 256] + take(LENGTH_EXTRA[value - 256])
					local distanceSymbol = symbol(distances)
					if distanceSymbol > 29 then
						error("Invalid DEFLATE distance symbol.")
					end
					local distance = DISTANCE_BASE[distanceSymbol + 1] + take(DISTANCE_EXTRA[distanceSymbol + 1])
					if distance > size then
						error("DEFLATE distance points before the start of the output.")
					end
					reserve(length)
					if distance >= length then
						buffer.copy(output, size, output, size - distance, length)
					elseif distance == 1 then
						buffer.fill(output, size, readu8(output, size - 1), length)
					else
						for offset = size, size + length - 1 do
							writeu8(output, offset, readu8(output, offset - distance))
						end
					end
					size += length
				end
			end
		end
	end
	return output, size
end

function Deflate.decompress(data: string, sizeHint: number?): string
	local output, size = Deflate.decompressBuffer(buffer.fromstring(data), 0, sizeHint)
	return buffer.readstring(output, 0, size)
end

return Deflate
