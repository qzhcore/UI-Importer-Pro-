--!native
--!optimize 2
-- Software rasterizer shared by the PSD and Figma importers.
--
-- Image: { x, y, w, h, data } - straight-alpha RGBA8 positioned in canvas space.
-- Mask:  { x, y, w, h, data } - 8-bit coverage positioned in canvas space.
local Raster = {}

local readu8, writeu8 = buffer.readu8, buffer.writeu8
local readu32, writeu32 = buffer.readu32, buffer.writeu32
local floor, ceil, min, max, sqrt, abs = math.floor, math.ceil, math.min, math.max, math.sqrt, math.abs

function Raster.image(x: number, y: number, w: number, h: number)
	w, h = max(0, w), max(0, h)
	return { x = x, y = y, w = w, h = h, data = buffer.create(w * h * 4) }
end

function Raster.mask(x: number, y: number, w: number, h: number)
	w, h = max(0, w), max(0, h)
	return { x = x, y = y, w = w, h = h, data = buffer.create(w * h) }
end

function Raster.intersect(a, b)
	local x0, y0 = max(a.x, b.x), max(a.y, b.y)
	local x1, y1 = min(a.x + a.w, b.x + b.w), min(a.y + a.h, b.y + b.h)
	if x1 <= x0 or y1 <= y0 then
		return nil
	end
	return { x = x0, y = y0, w = x1 - x0, h = y1 - y0 }
end

function Raster.union(a, b)
	if not a then
		return b
	elseif not b then
		return a
	end
	local x0, y0 = min(a.x, b.x), min(a.y, b.y)
	local x1, y1 = max(a.x + a.w, b.x + b.w), max(a.y + a.h, b.y + b.h)
	return { x = x0, y = y0, w = x1 - x0, h = y1 - y0 }
end

-- Copies the requested region; pixels outside the source are transparent.
function Raster.region(source, x: number, y: number, w: number, h: number)
	local result = Raster.image(x, y, w, h)
	local shared = Raster.intersect(source, result)
	if shared then
		for row = shared.y, shared.y + shared.h - 1 do
			buffer.copy(
				result.data,
				((row - y) * w + shared.x - x) * 4,
				source.data,
				((row - source.y) * source.w + shared.x - source.x) * 4,
				shared.w * 4
			)
		end
	end
	return result
end

function Raster.maskRegion(source, x: number, y: number, w: number, h: number)
	local result = Raster.mask(x, y, w, h)
	local shared = Raster.intersect(source, result)
	if shared then
		for row = shared.y, shared.y + shared.h - 1 do
			buffer.copy(
				result.data,
				(row - y) * w + shared.x - x,
				source.data,
				(row - source.y) * source.w + shared.x - source.x,
				shared.w
			)
		end
	end
	return result
end

-- Removes fully transparent borders. Returns nil when nothing is visible.
function Raster.trim(source)
	local data: buffer, w: number, h: number = source.data, source.w, source.h
	local left, right, top, bottom = w, -1, h, -1
	for y = 0, h - 1 do
		local row = y * w * 4 + 3
		local first = -1
		for x = 0, w - 1 do
			if readu8(data, row + x * 4) > 0 then
				first = x
				break
			end
		end
		if first >= 0 then
			local last = first
			for x = w - 1, first, -1 do
				if readu8(data, row + x * 4) > 0 then
					last = x
					break
				end
			end
			left, right = min(left, first), max(right, last)
			top, bottom = min(top, y), y
		end
	end
	if right < 0 then
		return nil
	end
	if left == 0 and top == 0 and right == w - 1 and bottom == h - 1 then
		return source
	end
	return Raster.region(source, source.x + left, source.y + top, right - left + 1, bottom - top + 1)
end

local function clamp01(value: number): number
	return if value < 0 then 0 elseif value > 1 then 1 else value
end

-- b = backdrop channel, s = source channel, both 0..1
local SEPARABLE = {
	DARKEN = function(b, s)
		return min(b, s)
	end,
	MULTIPLY = function(b, s)
		return b * s
	end,
	COLOR_BURN = function(b, s)
		return if b >= 1 then 1 elseif s <= 0 then 0 else 1 - min(1, (1 - b) / s)
	end,
	LINEAR_BURN = function(b, s)
		return b + s - 1
	end,
	LIGHTEN = function(b, s)
		return max(b, s)
	end,
	SCREEN = function(b, s)
		return b + s - b * s
	end,
	COLOR_DODGE = function(b, s)
		return if b <= 0 then 0 elseif s >= 1 then 1 else min(1, b / (1 - s))
	end,
	LINEAR_DODGE = function(b, s)
		return b + s
	end,
	OVERLAY = function(b, s)
		return if b <= 0.5 then 2 * b * s else 1 - 2 * (1 - b) * (1 - s)
	end,
	HARD_LIGHT = function(b, s)
		return if s <= 0.5 then 2 * b * s else 1 - 2 * (1 - b) * (1 - s)
	end,
	SOFT_LIGHT = function(b, s)
		if s <= 0.5 then
			return b - (1 - 2 * s) * b * (1 - b)
		end
		return b + (2 * s - 1) * (sqrt(b) - b)
	end,
	VIVID_LIGHT = function(b, s)
		if s <= 0.5 then
			return if s <= 0 then (if b >= 1 then 1 else 0) else 1 - min(1, (1 - b) / (2 * s))
		end
		return if s >= 1 then (if b <= 0 then 0 else 1) else min(1, b / (2 * (1 - s)))
	end,
	LINEAR_LIGHT = function(b, s)
		return b + 2 * s - 1
	end,
	PIN_LIGHT = function(b, s)
		return if s <= 0.5 then min(b, 2 * s) else max(b, 2 * s - 1)
	end,
	HARD_MIX = function(b, s)
		return if b + s >= 1 then 1 else 0
	end,
	DIFFERENCE = function(b, s)
		return abs(b - s)
	end,
	EXCLUSION = function(b, s)
		return b + s - 2 * b * s
	end,
	SUBTRACT = function(b, s)
		return b - s
	end,
	DIVIDE = function(b, s)
		return if s <= 0 then (if b <= 0 then 0 else 1) else b / s
	end,
}

local NON_SEPARABLE = {
	HUE = true,
	SATURATION = true,
	COLOR = true,
	LUMINOSITY = true,
	DARKER_COLOR = true,
	LIGHTER_COLOR = true,
}

local blendTables = {}

local function blendTable(mode: string): buffer
	local cached = blendTables[mode]
	if cached then
		return cached
	end
	local evaluate = SEPARABLE[mode]
	local tableData = buffer.create(65536)
	for b = 0, 255 do
		for s = 0, 255 do
			writeu8(tableData, b * 256 + s, floor(clamp01(evaluate(b / 255, s / 255)) * 255 + 0.5))
		end
	end
	blendTables[mode] = tableData
	return tableData
end

function Raster.isBlendSupported(mode)
	return SEPARABLE[mode] ~= nil or NON_SEPARABLE[mode] ~= nil
end

local function luminosity(r: number, g: number, b: number): number
	return 0.3 * r + 0.59 * g + 0.11 * b
end

local function setLuminosity(r: number, g: number, b: number, target: number): (number, number, number)
	local delta = target - luminosity(r, g, b)
	r, g, b = r + delta, g + delta, b + delta
	local l = luminosity(r, g, b)
	local low, high = min(r, g, b), max(r, g, b)
	if low < 0 and l > low then
		local k = l / (l - low)
		r, g, b = l + (r - l) * k, l + (g - l) * k, l + (b - l) * k
	end
	if high > 1 and high > l then
		local k = (1 - l) / (high - l)
		r, g, b = l + (r - l) * k, l + (g - l) * k, l + (b - l) * k
	end
	return r, g, b
end

local function setSaturation(r: number, g: number, b: number, saturation: number): (number, number, number)
	local low, high = min(r, g, b), max(r, g, b)
	if high <= low then
		return 0, 0, 0
	end
	local k = saturation / (high - low)
	return (r - low) * k, (g - low) * k, (b - low) * k
end

local function blendNonSeparable(mode: string, br, bg, bb, sr, sg, sb): (number, number, number)
	if mode == "HUE" then
		local r, g, b = setSaturation(sr, sg, sb, max(br, bg, bb) - min(br, bg, bb))
		return setLuminosity(r, g, b, luminosity(br, bg, bb))
	elseif mode == "SATURATION" then
		local r, g, b = setSaturation(br, bg, bb, max(sr, sg, sb) - min(sr, sg, sb))
		return setLuminosity(r, g, b, luminosity(br, bg, bb))
	elseif mode == "COLOR" then
		return setLuminosity(sr, sg, sb, luminosity(br, bg, bb))
	elseif mode == "LUMINOSITY" then
		return setLuminosity(br, bg, bb, luminosity(sr, sg, sb))
	elseif mode == "DARKER_COLOR" then
		if luminosity(sr, sg, sb) < luminosity(br, bg, bb) then
			return sr, sg, sb
		end
		return br, bg, bb
	end
	if luminosity(sr, sg, sb) > luminosity(br, bg, bb) then
		return sr, sg, sb
	end
	return br, bg, bb
end

-- Roblox can only draw images with normal blending. This replaces the source
-- colors with "blend(backdrop, source)", so drawing the source normally over
-- the same backdrop reproduces the blend mode exactly while the layer stays a
-- separate object.
function Raster.bakeBlend(source, backdrop, mode: string)
	if not SEPARABLE[mode] and not NON_SEPARABLE[mode] then
		return
	end
	local shared = Raster.intersect(source, backdrop)
	if not shared then
		return
	end
	local separable = SEPARABLE[mode] ~= nil
	local lookup: buffer = if separable then blendTable(mode) else buffer.create(0)
	local sourceData: buffer, backdropData: buffer = source.data, backdrop.data
	local width: number = shared.w
	for y = shared.y, shared.y + shared.h - 1 do
		local s: number = ((y - source.y) * source.w + shared.x - source.x) * 4
		local b: number = ((y - backdrop.y) * backdrop.w + shared.x - backdrop.x) * 4
		for _ = 1, width do
			local backdropAlpha = readu8(backdropData, b + 3)
			if backdropAlpha > 0 and readu8(sourceData, s + 3) > 0 then
				local sr, sg, sb = readu8(sourceData, s), readu8(sourceData, s + 1), readu8(sourceData, s + 2)
				local br, bg, bb = readu8(backdropData, b), readu8(backdropData, b + 1), readu8(backdropData, b + 2)
				local r, g, bl
				if separable then
					r = readu8(lookup, br * 256 + sr)
					g = readu8(lookup, bg * 256 + sg)
					bl = readu8(lookup, bb * 256 + sb)
				else
					r, g, bl = blendNonSeparable(mode, br / 255, bg / 255, bb / 255, sr / 255, sg / 255, sb / 255)
					r, g, bl = clamp01(r) * 255, clamp01(g) * 255, clamp01(bl) * 255
				end
				local mix = backdropAlpha / 255
				writeu8(sourceData, s, floor(sr + (r - sr) * mix + 0.5))
				writeu8(sourceData, s + 1, floor(sg + (g - sg) * mix + 0.5))
				writeu8(sourceData, s + 2, floor(sb + (bl - sb) * mix + 0.5))
			end
			s += 4
			b += 4
		end
	end
end

-- Normal source-over compositing.
function Raster.over(target, source, opacity: number?)
	local shared = Raster.intersect(target, source)
	if not shared then
		return
	end
	local strength: number = opacity or 1
	local targetData: buffer, sourceData: buffer = target.data, source.data
	local width: number = shared.w
	for y = shared.y, shared.y + shared.h - 1 do
		local s: number = ((y - source.y) * source.w + shared.x - source.x) * 4
		local d: number = ((y - target.y) * target.w + shared.x - target.x) * 4
		for _ = 1, width do
			local alpha = readu8(sourceData, s + 3)
			if alpha > 0 then
				alpha = alpha * strength
				if alpha >= 254.5 then
					writeu32(targetData, d, readu32(sourceData, s))
				else
					local targetAlpha = readu8(targetData, d + 3)
					if targetAlpha == 0 then
						writeu32(targetData, d, readu32(sourceData, s))
						writeu8(targetData, d + 3, floor(alpha + 0.5))
					else
						local outAlpha = alpha + targetAlpha * (1 - alpha / 255)
						local mix = alpha / outAlpha
						local r, g, b = readu8(targetData, d), readu8(targetData, d + 1), readu8(targetData, d + 2)
						writeu8(targetData, d, floor(r + (readu8(sourceData, s) - r) * mix + 0.5))
						writeu8(targetData, d + 1, floor(g + (readu8(sourceData, s + 1) - g) * mix + 0.5))
						writeu8(targetData, d + 2, floor(b + (readu8(sourceData, s + 2) - b) * mix + 0.5))
						writeu8(targetData, d + 3, floor(outAlpha + 0.5))
					end
				end
			end
			s += 4
			d += 4
		end
	end
end

-- Adds coverage that is known not to overlap (e.g. an outside stroke whose
-- alpha was already multiplied by 1 - shape). Plain source-over would leave a
-- translucent seam along anti-aliased edges.
function Raster.plus(target, source)
	local shared = Raster.intersect(target, source)
	if not shared then
		return
	end
	local targetData: buffer, sourceData: buffer = target.data, source.data
	for y = shared.y, shared.y + shared.h - 1 do
		local s: number = ((y - source.y) * source.w + shared.x - source.x) * 4
		local d: number = ((y - target.y) * target.w + shared.x - target.x) * 4
		for _ = 1, shared.w do
			local alpha = readu8(sourceData, s + 3)
			if alpha > 0 then
				local targetAlpha = readu8(targetData, d + 3)
				local total = alpha + targetAlpha
				local mix = alpha / total
				for c = 0, 2 do
					local value = readu8(targetData, d + c)
					writeu8(targetData, d + c, floor(value + (readu8(sourceData, s + c) - value) * mix + 0.5))
				end
				writeu8(targetData, d + 3, min(255, total))
			end
			s += 4
			d += 4
		end
	end
end

function Raster.scaleAlpha(image, opacity: number)
	if opacity >= 1 then
		return
	end
	local data: buffer = image.data
	for offset = 3, buffer.len(data) - 1, 4 do
		writeu8(data, offset, floor(readu8(data, offset) * opacity + 0.5))
	end
end

-- Multiplies image alpha by a mask. Outside the mask uses `outside` (0..255).
function Raster.applyMask(image, mask, outside: number?)
	local outsideValue: number = outside or 0
	local data: buffer, maskData: buffer = image.data, mask.data
	local w: number = image.w
	local mx: number, my: number, mw: number, mh: number = mask.x, mask.y, mask.w, mask.h
	for y = 0, image.h - 1 do
		local maskY = y + image.y - my
		local rowInside = maskY >= 0 and maskY < mh
		local offset = y * w * 4 + 3
		local shift: number = image.x - mx
		for x = 0, w - 1 do
			local maskX = x + shift
			local value = outsideValue
			if rowInside and maskX >= 0 and maskX < mw then
				value = readu8(maskData, maskY * mw + maskX)
			end
			if value < 255 then
				writeu8(data, offset, floor(readu8(data, offset) * value / 255 + 0.5))
			end
			offset += 4
		end
	end
end

function Raster.alphaOf(image)
	local result = Raster.mask(image.x, image.y, image.w, image.h)
	local data: buffer, out: buffer = image.data, result.data
	for index = 0, image.w * image.h - 1 do
		writeu8(out, index, readu8(data, index * 4 + 3))
	end
	return result
end

function Raster.luminanceOf(image)
	local result = Raster.mask(image.x, image.y, image.w, image.h)
	local data: buffer, out: buffer = image.data, result.data
	for index = 0, image.w * image.h - 1 do
		local o = index * 4
		local l = readu8(data, o) * 0.2126 + readu8(data, o + 1) * 0.7152 + readu8(data, o + 2) * 0.0722
		writeu8(out, index, floor(l * readu8(data, o + 3) / 255 + 0.5))
	end
	return result
end

-- Solid color through a coverage mask. `color` channels are 0..1.
function Raster.tint(mask, color, opacity: number)
	local result = Raster.image(mask.x, mask.y, mask.w, mask.h)
	local data: buffer, maskData: buffer = result.data, mask.data
	local rgb = floor(clamp01(color.r) * 255 + 0.5)
		+ floor(clamp01(color.g) * 255 + 0.5) * 256
		+ floor(clamp01(color.b) * 255 + 0.5) * 65536
	for index = 0, mask.w * mask.h - 1 do
		local coverage = readu8(maskData, index)
		if coverage > 0 then
			writeu32(data, index * 4, rgb + floor(coverage * opacity + 0.5) * 16777216)
		end
	end
	return result
end

-- One box pass along lines of `count` values spaced `step` bytes apart.
local function boxLine(source: buffer, target: buffer, start: number, step: number, count: number, radius: number)
	local divisor = 1 / (2 * radius + 1)
	local sum = 0
	for index = 0, min(radius, count - 1) do
		sum += readu8(source, start + index * step)
	end
	for index = 0, count - 1 do
		writeu8(target, start + index * step, floor(sum * divisor + 0.5))
		local entering, leaving = index + radius + 1, index - radius
		if entering < count then
			sum += readu8(source, start + entering * step)
		end
		if leaving >= 0 then
			sum -= readu8(source, start + leaving * step)
		end
	end
end

local function boxRadii(sigma: number): { number }
	-- Three box passes approximate a Gaussian (W3C filter-effects algorithm).
	local ideal = sqrt(12 * sigma * sigma / 3 + 1)
	local low = floor(ideal)
	if low % 2 == 0 then
		low -= 1
	end
	local lowCount = floor((12 * sigma * sigma - 3 * low * low - 12 * low - 9) / (-4 * low - 4) + 0.5)
	local radii = {}
	for pass = 1, 3 do
		radii[pass] = ((if pass <= lowCount then low else low + 2) - 1) // 2
	end
	return radii
end

local function blurPlane(data: buffer, w: number, h: number, stride: number, channel: number, radii): ()
	local scratch = buffer.create(buffer.len(data))
	for _, radius in radii do
		if radius > 0 then
			for y = 0, h - 1 do
				boxLine(data, scratch, y * w * stride + channel, stride, w, radius)
			end
			for x = 0, w - 1 do
				boxLine(scratch, data, x * stride + channel, w * stride, h, radius)
			end
		end
	end
end

local function shrink(data: buffer, w: number, h: number, stride: number, factor: number): (buffer, number, number)
	local sw, sh = ceil(w / factor), ceil(h / factor)
	local out = buffer.create(sw * sh * stride)
	local area = factor * factor
	for y = 0, sh - 1 do
		for x = 0, sw - 1 do
			for c = 0, stride - 1 do
				local sum = 0
				for yy = y * factor, min(h, (y + 1) * factor) - 1 do
					for xx = x * factor, min(w, (x + 1) * factor) - 1 do
						sum += readu8(data, (yy * w + xx) * stride + c)
					end
				end
				writeu8(out, (y * sw + x) * stride + c, floor(sum / area + 0.5))
			end
		end
	end
	return out, sw, sh
end

local function enlarge(
	data: buffer,
	sw: number,
	sh: number,
	w: number,
	h: number,
	stride: number,
	factor: number
): buffer
	local out = buffer.create(w * h * stride)
	for y = 0, h - 1 do
		local v = min(sh - 1, max(0, (y + 0.5) / factor - 0.5))
		local v0 = floor(v)
		local v1, fv = min(sh - 1, v0 + 1), v - v0
		for x = 0, w - 1 do
			local u = min(sw - 1, max(0, (x + 0.5) / factor - 0.5))
			local u0 = floor(u)
			local u1, fu = min(sw - 1, u0 + 1), u - u0
			for c = 0, stride - 1 do
				local a = readu8(data, (v0 * sw + u0) * stride + c)
				local b = readu8(data, (v0 * sw + u1) * stride + c)
				local e = readu8(data, (v1 * sw + u0) * stride + c)
				local f = readu8(data, (v1 * sw + u1) * stride + c)
				local top = a + (b - a) * fu
				writeu8(out, (y * w + x) * stride + c, floor(top + (e + (f - e) * fu - top) * fv + 0.5))
			end
		end
	end
	return out
end

local function blurData(data: buffer, w: number, h: number, stride: number, sigma: number): buffer
	-- Wide blurs contain no fine detail, so they are computed at low resolution.
	local factor = 1
	while sigma / factor > 4 and factor < 32 do
		factor *= 2
	end
	local work, ww, wh = data, w, h
	if factor > 1 then
		work, ww, wh = shrink(data, w, h, stride, factor)
	end
	local radii = boxRadii(sigma / factor)
	for channel = 0, stride - 1 do
		blurPlane(work, ww, wh, stride, channel, radii)
	end
	return if factor > 1 then enlarge(work, ww, wh, w, h, stride, factor) else work
end

function Raster.blurMask(mask, sigma: number, margin: number?)
	local pad = if margin then margin else ceil(sigma * 3)
	local result = Raster.maskRegion(mask, mask.x - pad, mask.y - pad, mask.w + pad * 2, mask.h + pad * 2)
	if sigma > 0.2 then
		result.data = blurData(result.data, result.w, result.h, 1, sigma)
	end
	return result
end

-- Returns the packed RGB shared by every visible pixel, or nil.
local function uniformColor(image): number?
	local data: buffer = image.data
	local color = -1
	for offset = 0, buffer.len(data) - 4, 4 do
		local pixel = readu32(data, offset)
		if pixel >= 16777216 then
			local rgb = pixel % 16777216
			if color < 0 then
				color = rgb
			elseif color ~= rgb then
				return nil
			end
		end
	end
	return if color >= 0 then color else nil
end

function Raster.blurImage(image, sigma: number)
	local pad = ceil(sigma * 3)
	local flat = uniformColor(image)
	if flat then
		-- One color: only the alpha channel needs blurring.
		local mask = Raster.blurMask(Raster.alphaOf(image), sigma, pad)
		local out = Raster.image(mask.x, mask.y, mask.w, mask.h)
		for index = 0, mask.w * mask.h - 1 do
			local alpha = readu8(mask.data, index)
			if alpha > 0 then
				writeu32(out.data, index * 4, flat + alpha * 16777216)
			end
		end
		return out
	end
	local result = Raster.region(image, image.x - pad, image.y - pad, image.w + pad * 2, image.h + pad * 2)
	local data: buffer = result.data
	for offset = 0, buffer.len(data) - 4, 4 do
		local alpha = readu8(data, offset + 3)
		if alpha < 255 then
			for c = 0, 2 do
				writeu8(data, offset + c, floor(readu8(data, offset + c) * alpha / 255 + 0.5))
			end
		end
	end
	data = blurData(data, result.w, result.h, 4, sigma)
	for offset = 0, buffer.len(data) - 4, 4 do
		local alpha = readu8(data, offset + 3)
		if alpha > 0 and alpha < 255 then
			for c = 0, 2 do
				writeu8(data, offset + c, min(255, floor(readu8(data, offset + c) * 255 / alpha + 0.5)))
			end
		end
	end
	result.data = data
	return result
end

local INFINITE = 1e20

-- Exact 1D squared distance transform (Felzenszwalb & Huttenlocher) that also
-- carries the index of the nearest seed pixel.
local function distanceLine(grid: { number }, seeds: { number }, start: number, step: number, n: number, f, g, v, z)
	for q = 0, n - 1 do
		f[q + 1] = grid[start + q * step]
		g[q + 1] = seeds[start + q * step]
	end
	local k = 0
	for q = 0, n - 1 do
		local value = f[q + 1]
		if value < INFINITE then
			local s = -INFINITE
			while k > 0 do
				local r = v[k]
				s = (value - f[r + 1] + q * q - r * r) / (2 * (q - r))
				if s > z[k] then
					break
				end
				k -= 1
				s = -INFINITE
			end
			k += 1
			v[k], z[k] = q, s
		end
	end
	if k == 0 then
		return
	end
	z[k + 1] = INFINITE
	k = 1
	for q = 0, n - 1 do
		while z[k + 1] < q do
			k += 1
		end
		local r = v[k]
		grid[start + q * step] = (q - r) * (q - r) + f[r + 1]
		seeds[start + q * step] = g[r + 1]
	end
end

-- Distance from each pixel center to the nearest covered pixel. Partially
-- covered seeds sit further away, which keeps offset edges anti-aliased.
local function distanceField(mask, invert: boolean): { number }
	local w: number, h: number, data: buffer = mask.w, mask.h, mask.data
	local grid, seeds = table.create(w * h, INFINITE), table.create(w * h, 0)
	for index = 0, w * h - 1 do
		local alpha = readu8(data, index)
		if invert then
			alpha = 255 - alpha
		end
		if alpha > 8 then
			grid[index + 1] = 0
			seeds[index + 1] = 1 - alpha / 255
		end
	end
	local n = max(w, h) + 2
	local f, g, v, z = table.create(n, 0), table.create(n, 0), table.create(n, 0), table.create(n, 0)
	for x = 0, w - 1 do
		distanceLine(grid, seeds, x + 1, w, h, f, g, v, z)
	end
	for y = 0, h - 1 do
		distanceLine(grid, seeds, y * w + 1, 1, w, f, g, v, z)
	end
	for index = 1, w * h do
		grid[index] = sqrt(grid[index]) + seeds[index]
	end
	return grid
end

-- Grows (amount > 0) or shrinks (amount < 0) a mask by a Euclidean distance.
function Raster.offsetMask(mask, amount: number)
	if amount == 0 then
		return mask
	end
	local pad = if amount > 0 then ceil(amount) + 1 else 1
	local source = Raster.maskRegion(mask, mask.x - pad, mask.y - pad, mask.w + pad * 2, mask.h + pad * 2)
	local grid = distanceField(source, amount < 0)
	local out: buffer, original: buffer = buffer.create(source.w * source.h), source.data
	local reach = abs(amount) + 1
	for index = 0, source.w * source.h - 1 do
		local coverage = clamp01(reach - grid[index + 1]) * 255
		if amount > 0 then
			writeu8(out, index, max(readu8(original, index), floor(coverage + 0.5)))
		else
			writeu8(out, index, min(readu8(original, index), floor(255 - coverage + 0.5)))
		end
	end
	return { x = source.x, y = source.y, w = source.w, h = source.h, data = out }
end

-- Grows a mask by `spread`, then blurs it. Soft results are computed at a
-- reduced resolution because the blur removes all fine detail anyway.
function Raster.softenMask(mask, spread: number, sigma: number)
	if abs(spread) < 0.5 then
		return if sigma > 0.2 then Raster.blurMask(mask, sigma) else mask
	end
	local factor = 1
	while sigma / factor > 4 and factor < 32 do
		factor *= 2
	end
	if factor == 1 then
		local grown = Raster.offsetMask(mask, spread)
		return if sigma > 0.2 then Raster.blurMask(grown, sigma) else grown
	end
	local pad = ceil((max(0, spread) + sigma * 3) / factor + 1) * factor
	local source = Raster.maskRegion(mask, mask.x - pad, mask.y - pad, mask.w + pad * 2, mask.h + pad * 2)
	local small, sw, sh = shrink(source.data, source.w, source.h, 1, factor)
	local grown = Raster.offsetMask({ x = 0, y = 0, w = sw, h = sh, data = small }, spread / factor)
	grown = Raster.maskRegion(grown, 0, 0, sw, sh)
	local blurred = blurData(grown.data, sw, sh, 1, sigma / factor)
	source.data = enlarge(blurred, sw, sh, source.w, source.h, 1, factor)
	return source
end

-- result = a * (1 - b)
function Raster.subtractMask(a, b)
	local result = Raster.maskRegion(b, a.x, a.y, a.w, a.h)
	local out: buffer, source: buffer = result.data, a.data
	for index = 0, a.w * a.h - 1 do
		writeu8(out, index, floor(readu8(source, index) * (255 - readu8(out, index)) / 255 + 0.5))
	end
	return result
end

function Raster.multiplyMask(a, b)
	local result = Raster.maskRegion(b, a.x, a.y, a.w, a.h)
	local out: buffer, source: buffer = result.data, a.data
	for index = 0, a.w * a.h - 1 do
		writeu8(out, index, floor(readu8(source, index) * readu8(out, index) / 255 + 0.5))
	end
	return result
end

-- Union of coverages, used for shapes made of several geometries.
function Raster.unionMask(a, b)
	local bounds = Raster.union(a, b)
	local result = Raster.maskRegion(a, bounds.x, bounds.y, bounds.w, bounds.h)
	local out: buffer, data: buffer = result.data, b.data
	for y = 0, b.h - 1 do
		local o = (y + b.y - bounds.y) * bounds.w + b.x - bounds.x
		for x = 0, b.w - 1 do
			local value = readu8(data, y * b.w + x)
			if value > 0 then
				local existing = readu8(out, o + x)
				writeu8(out, o + x, floor(existing + value * (255 - existing) / 255 + 0.5))
			end
		end
	end
	return result
end

local CURVE_STEPS_MAX = 24

-- Path: flat list of polylines, each { x1, y1, x2, y2, ... } in canvas space.
function Raster.curveSteps(length: number): number
	return min(CURVE_STEPS_MAX, max(3, ceil(sqrt(length) * 1.2)))
end

-- Scanline fill with analytic horizontal and supersampled vertical coverage.
function Raster.fillPolygons(polygons: { { number } }, evenOdd: boolean, clip)
	local minX, minY, maxX, maxY = math.huge, math.huge, -math.huge, -math.huge
	for _, points in polygons do
		for index = 1, #points, 2 do
			local x, y = points[index], points[index + 1]
			minX, maxX = min(minX, x), max(maxX, x)
			minY, maxY = min(minY, y), max(maxY, y)
		end
	end
	if minX == math.huge then
		return nil
	end
	local bounds = { x = floor(minX), y = floor(minY), w = ceil(maxX) - floor(minX), h = ceil(maxY) - floor(minY) }
	if clip then
		bounds = Raster.intersect(bounds, clip)
	end
	if not bounds or bounds.w <= 0 or bounds.h <= 0 then
		return nil
	end

	local samples = if bounds.h <= 160 then 8 elseif bounds.h <= 500 then 5 else 4
	local ox: number, oy: number, w: number, h: number = bounds.x, bounds.y, bounds.w, bounds.h
	local rows = h * samples
	local buckets = table.create(rows)
	for _, points in polygons do
		local count = #points
		local px, py = points[count - 1], points[count]
		for index = 1, count, 2 do
			local x, y = points[index], points[index + 1]
			if y ~= py then
				local x0, y0, x1, y1, winding = px, py, x, y, 1
				if y0 > y1 then
					x0, y0, x1, y1, winding = x1, y1, x0, y0, -1
				end
				local first = max(0, ceil((y0 - oy) * samples - 0.5))
				local last = min(rows - 1, ceil((y1 - oy) * samples - 0.5) - 1)
				local slope = (x1 - x0) / (y1 - y0)
				for row = first, last do
					local crossing = x0 + ((row + 0.5) / samples + oy - y0) * slope - ox
					local bucket = buckets[row + 1]
					if not bucket then
						buckets[row + 1] = { crossing, winding }
					else
						-- Insertion sort: rows rarely have more than a few crossings.
						local position = #bucket - 1
						while position >= 1 and bucket[position] > crossing do
							bucket[position + 2], bucket[position + 3] = bucket[position], bucket[position + 1]
							position -= 2
						end
						bucket[position + 2], bucket[position + 3] = crossing, winding
					end
				end
			end
			px, py = x, y
		end
	end

	local result = Raster.mask(ox, oy, w, h)
	local data: buffer = result.data
	local accumulator = table.create(w + 2, 0)
	local weight = 255 / samples
	for y = 0, h - 1 do
		local touched = false
		for sample = 1, samples do
			local bucket = buckets[y * samples + sample]
			if bucket then
				touched = true
				local winding = 0
				for index = 1, #bucket - 3, 2 do
					winding += bucket[index + 1]
					local inside = if evenOdd then winding % 2 ~= 0 else winding ~= 0
					if inside then
						local x0, x1 = max(0, bucket[index]), min(w, bucket[index + 2])
						if x1 > x0 then
							local c0, c1 = floor(x0), floor(x1)
							-- Difference encoding: the running sum gives coverage.
							if c0 == c1 then
								local covered = x1 - x0
								accumulator[c0 + 1] += covered
								accumulator[c0 + 2] -= covered
							else
								local head = c0 + 1 - x0
								accumulator[c0 + 1] += head
								accumulator[c0 + 2] += 1 - head
								local tail = x1 - c1
								accumulator[c1 + 1] -= 1 - tail
								accumulator[c1 + 2] -= tail
							end
						end
					end
				end
			end
		end
		if touched then
			local sum = 0
			for x = 0, w - 1 do
				sum += accumulator[x + 1]
				accumulator[x + 1] = 0
				if sum > 0.001 then
					writeu8(data, y * w + x, min(255, floor(sum * weight + 0.5)))
				end
			end
			accumulator[w + 1], accumulator[w + 2] = 0, 0
		end
	end
	return result
end

-- Halves an image with alpha-weighted averaging so transparent pixels never
-- bleed their hidden colors into visible edges.
function Raster.halve(image)
	local w: number, h: number, data: buffer = image.w, image.h, image.data
	local hw, hh = max(1, w // 2), max(1, h // 2)
	local result = Raster.image(0, 0, hw, hh)
	local out: buffer = result.data
	for y = 0, hh - 1 do
		local y0 = min(h - 1, y * 2)
		local y1 = min(h - 1, y0 + 1)
		for x = 0, hw - 1 do
			local x0 = min(w - 1, x * 2)
			local x1 = min(w - 1, x0 + 1)
			local a, b = (y0 * w + x0) * 4, (y0 * w + x1) * 4
			local c, d = (y1 * w + x0) * 4, (y1 * w + x1) * 4
			local aa, ba, ca, da = readu8(data, a + 3), readu8(data, b + 3), readu8(data, c + 3), readu8(data, d + 3)
			local total = aa + ba + ca + da
			if total > 0 then
				local o = (y * hw + x) * 4
				for k = 0, 2 do
					local sum = readu8(data, a + k) * aa
						+ readu8(data, b + k) * ba
						+ readu8(data, c + k) * ca
						+ readu8(data, d + k) * da
					writeu8(out, o + k, floor(sum / total + 0.5))
				end
				writeu8(out, o + 3, floor(total / 4 + 0.5))
			end
		end
	end
	return result
end

-- True when neighboring pixels change so slowly that a smaller copy may do.
local function isSmooth(image): boolean
	local data: buffer, w: number, h: number = image.data, image.w, image.h
	for y = 0, h - 1, 5 do
		local row = y * w * 4
		for x = 2, w - 3 do
			local o = row + x * 4
			local alpha = readu8(data, o + 3)
			local a, b = readu8(data, o - 5), readu8(data, o + 11)
			if abs(alpha * 2 - a - b) > 6 then
				return false
			end
			if alpha > 0 and a > 0 and b > 0 then
				for k = 0, 2 do
					local bend = abs(readu8(data, o + k) * 2 - readu8(data, o - 8 + k) - readu8(data, o + 8 + k))
					if bend * alpha > 2040 then
						return false
					end
				end
			end
		end
	end
	return true
end

local function shrinkImage(image, sw: number, sh: number)
	local data: buffer, w: number, h: number = image.data, image.w, image.h
	local result = Raster.image(image.x, image.y, sw, sh)
	local out: buffer = result.data
	for y = 0, sh - 1 do
		local y0 = y * h // sh
		local y1 = max(y0, (y + 1) * h // sh - 1)
		for x = 0, sw - 1 do
			local x0 = x * w // sw
			local x1 = max(x0, (x + 1) * w // sw - 1)
			local r, g, b, total = 0, 0, 0, 0
			for v = y0, y1 do
				for u = x0, x1 do
					local o = (v * w + u) * 4
					local alpha = readu8(data, o + 3)
					total += alpha
					r += readu8(data, o) * alpha
					g += readu8(data, o + 1) * alpha
					b += readu8(data, o + 2) * alpha
				end
			end
			if total > 0 then
				local o = (y * sw + x) * 4
				writeu8(out, o, floor(r / total + 0.5))
				writeu8(out, o + 1, floor(g / total + 0.5))
				writeu8(out, o + 2, floor(b / total + 0.5))
				writeu8(out, o + 3, floor(total / ((x1 - x0 + 1) * (y1 - y0 + 1)) + 0.5))
			end
		end
	end
	return result
end

-- Checks that stretching `small` back up reproduces `image`.
local function matchesEnlarged(image, small): boolean
	local data: buffer, w: number, h: number = image.data, image.w, image.h
	local source: buffer, sw: number, sh: number = small.data, small.w, small.h
	for y = 0, h - 1 do
		local v = min(sh - 1, max(0, (y + 0.5) * sh / h - 0.5))
		local v0 = floor(v)
		local fv = v - v0
		local r0, r1 = v0 * sw, min(sh - 1, v0 + 1) * sw
		for x = 0, w - 1 do
			local u = min(sw - 1, max(0, (x + 0.5) * sw / w - 0.5))
			local u0 = floor(u)
			local fu = u - u0
			local u1 = min(sw - 1, u0 + 1)
			local a, b, c, d = (r0 + u0) * 4, (r0 + u1) * 4, (r1 + u0) * 4, (r1 + u1) * 4
			local wa = (1 - fu) * (1 - fv) * readu8(source, a + 3)
			local wb = fu * (1 - fv) * readu8(source, b + 3)
			local wc = (1 - fu) * fv * readu8(source, c + 3)
			local wd = fu * fv * readu8(source, d + 3)
			local o = (y * w + x) * 4
			local alpha = readu8(data, o + 3)
			if abs(wa + wb + wc + wd - alpha) > 3 then
				return false
			end
			for k = 0, 2 do
				local value = readu8(source, a + k) * wa
					+ readu8(source, b + k) * wb
					+ readu8(source, c + k) * wc
					+ readu8(source, d + k) * wd
				if abs(value - readu8(data, o + k) * alpha) > 1020 then
					return false
				end
			end
		end
	end
	return true
end

-- Blurs and soft gradients survive being stored small and stretched by Roblox,
-- which saves most of their texture memory. Detailed art is returned as is.
function Raster.compact(image)
	local best = image
	if image.w < 48 or image.h < 48 or not isSmooth(image) then
		return best
	end
	for _, factor in { 2, 4, 8, 16 } do
		if image.w / factor < 12 or image.h / factor < 12 then
			break
		end
		local small = shrinkImage(image, ceil(image.w / factor), ceil(image.h / factor))
		if not matchesEnlarged(image, small) then
			break
		end
		best = small
	end
	return best
end

-- Gives invisible pixels the color of a visible neighbor. Roblox filters color
-- and alpha separately, so black hidden pixels would show up as dark fringes.
function Raster.bleed(image)
	local data: buffer, w: number, h: number = image.data, image.w, image.h
	for y = 0, h - 1 do
		for x = 0, w - 1 do
			local o = (y * w + x) * 4
			if readu8(data, o + 3) == 0 then
				local from = -1
				if x > 0 and readu8(data, o - 1) > 0 then
					from = o - 4
				elseif x < w - 1 and readu8(data, o + 7) > 0 then
					from = o + 4
				elseif y > 0 and readu8(data, o - w * 4 + 3) > 0 then
					from = o - w * 4
				elseif y < h - 1 and readu8(data, o + w * 4 + 3) > 0 then
					from = o + w * 4
				elseif x > 0 and y > 0 and readu8(data, o - w * 4 - 1) > 0 then
					from = o - w * 4 - 4
				elseif x < w - 1 and y > 0 and readu8(data, o - w * 4 + 7) > 0 then
					from = o - w * 4 + 4
				elseif x > 0 and y < h - 1 and readu8(data, o + w * 4 - 1) > 0 then
					from = o + w * 4 - 4
				elseif x < w - 1 and y < h - 1 and readu8(data, o + w * 4 + 7) > 0 then
					from = o + w * 4 + 4
				end
				writeu32(data, o, if from >= 0 then readu32(data, from) % 16777216 else 0)
			end
		end
	end
end

return Raster
