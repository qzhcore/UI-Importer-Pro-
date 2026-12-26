--!native
--!optimize 2
-- Figma paints: solid colors, all four gradient types and images.
local JpegDecoder = require(script.Parent.JpegDecoder)
local PngDecoder = require(script.Parent.PngDecoder)
local Raster = require(script.Parent.Raster)

local FigPaint = {}

local readu8, writeu8 = buffer.readu8, buffer.writeu8
local floor, min, max, sqrt, abs = math.floor, math.min, math.max, math.sqrt, math.abs

function FigPaint.multiply(a, b)
	return {
		m00 = a.m00 * b.m00 + a.m01 * b.m10,
		m01 = a.m00 * b.m01 + a.m01 * b.m11,
		m02 = a.m00 * b.m02 + a.m01 * b.m12 + a.m02,
		m10 = a.m10 * b.m00 + a.m11 * b.m10,
		m11 = a.m10 * b.m01 + a.m11 * b.m11,
		m12 = a.m10 * b.m02 + a.m11 * b.m12 + a.m12,
	}
end

function FigPaint.invert(m)
	local determinant = m.m00 * m.m11 - m.m01 * m.m10
	if abs(determinant) < 1e-12 then
		return nil
	end
	local k = 1 / determinant
	return {
		m00 = m.m11 * k,
		m01 = -m.m01 * k,
		m02 = (m.m01 * m.m12 - m.m11 * m.m02) * k,
		m10 = -m.m10 * k,
		m11 = m.m00 * k,
		m12 = (m.m10 * m.m02 - m.m00 * m.m12) * k,
	}
end

local function hex(bytes, data: buffer): string
	local parts = table.create(bytes.length)
	for index = 0, bytes.length - 1 do
		parts[index + 1] = string.format("%02x", readu8(data, bytes.start + index))
	end
	return table.concat(parts)
end

-- Loads and caches decoded images for one import.
function FigPaint.newImageCache(document)
	local cache = { document = document, images = {}, failures = {} }
	function cache.get(paint)
		local hash = paint.image and paint.image.hash
		if not hash then
			return nil
		end
		local key = if type(hash) == "string" then hash else hex(hash, document.data)
		local cached = cache.images[key]
		if cached ~= nil then
			return cached or nil
		end
		local encoded = document.readEntry("images/" .. key)
		local decoded = false
		if not encoded then
			cache.failures["missing from the file"] = (cache.failures["missing from the file"] or 0) + 1
		else
			local decoder = if string.sub(encoded, 2, 4) == "PNG"
				then PngDecoder
				elseif string.sub(encoded, 1, 2) == "\255\216" then JpegDecoder
				else nil
			if decoder then
				local ok, result = pcall(decoder.decode, encoded)
				if ok then
					decoded = { { x = 0, y = 0, w = result.width, h = result.height, data = result.pixels } }
				else
					cache.failures[tostring(result)] = (cache.failures[tostring(result)] or 0) + 1
				end
			else
				local kind = if string.sub(encoded, 1, 4) == "RIFF" then "WebP" else string.sub(encoded, 1, 3)
				cache.failures[kind .. " format"] = (cache.failures[kind .. " format"] or 0) + 1
			end
		end
		cache.images[key] = decoded
		return decoded or nil
	end
	return cache
end

-- 256-entry RGBA table for a gradient paint.
function FigPaint.gradientLookup(paint): buffer?
	local stops = table.clone(paint.stops or {})
	if #stops == 0 then
		return nil
	end
	table.sort(stops, function(a, b)
		return a.position < b.position
	end)
	local lookup = buffer.create(1024)
	local index = 1
	for step = 0, 255 do
		local t = step / 255
		while index < #stops and stops[index + 1].position < t do
			index += 1
		end
		local a, b = stops[index], stops[min(#stops, index + 1)]
		local mix = if t <= a.position
			then 0
			elseif t >= b.position then 1
			else (t - a.position) / max(1e-6, b.position - a.position)
		local ca, cb = a.color, b.color
		for channel, name in { "r", "g", "b", "a" } do
			local value = ca[name] + (cb[name] - ca[name]) * mix
			writeu8(lookup, step * 4 + channel - 1, floor(min(1, max(0, value)) * 255 + 0.5))
		end
	end
	return lookup
end

local function shadeGradient(paint, image, toUnit)
	local lookup = FigPaint.gradientLookup(paint)
	if not lookup then
		return
	end
	local m = FigPaint.multiply(paint.transform or { m00 = 1, m01 = 0, m02 = 0, m10 = 0, m11 = 1, m12 = 0 }, toUnit)
	local m00: number, m01: number, m02: number = m.m00, m.m01, m.m02
	local m10: number, m11: number, m12: number = m.m10, m.m11, m.m12
	local data: buffer, w: number = image.data, image.w
	local kind = paint.type
	for y = 0, image.h - 1 do
		local py = image.y + y + 0.5
		for x = 0, w - 1 do
			local px = image.x + x + 0.5
			local gx, gy = m00 * px + m01 * py + m02, m10 * px + m11 * py + m12
			local t
			if kind == "GRADIENT_LINEAR" then
				t = gx
			else
				local dx, dy = (gx - 0.5) * 2, (gy - 0.5) * 2
				if kind == "GRADIENT_RADIAL" then
					t = sqrt(dx * dx + dy * dy)
				elseif kind == "GRADIENT_DIAMOND" then
					t = abs(dx) + abs(dy)
				else
					t = (math.atan2(dy, dx) / (2 * math.pi)) % 1
				end
			end
			t = if t < 0 then 0 elseif t > 1 then 1 else t
			buffer.copy(data, (y * w + x) * 4, lookup, floor(t * 255 + 0.5) * 4, 4)
		end
	end
end

local function shadeImage(paint, image, toUnit, width: number, height: number, levels)
	local full = levels[1]
	local iw: number, ih: number = full.w, full.h
	local mode = paint.imageScaleMode or "FILL"
	-- Build a matrix from canvas pixels to source image pixels.
	local m
	if mode == "STRETCH" then
		local transform = paint.transform or { m00 = 1, m01 = 0, m02 = 0, m10 = 0, m11 = 1, m12 = 0 }
		m = FigPaint.multiply(
			{ m00 = iw, m01 = 0, m02 = 0, m10 = 0, m11 = ih, m12 = 0 },
			FigPaint.multiply(transform, toUnit)
		)
	else
		local quarter = (math.round((paint.rotation or 0) / 90)) % 4
		local rw, rh = if quarter % 2 == 1 then ih else iw, if quarter % 2 == 1 then iw else ih
		local scale
		if mode == "TILE" then
			scale = max(0.001, paint.scale or 1)
		elseif mode == "FIT" then
			scale = min(width / rw, height / rh)
		else
			scale = max(width / rw, height / rh)
		end
		local toNode = FigPaint.multiply({ m00 = width, m01 = 0, m02 = 0, m10 = 0, m11 = height, m12 = 0 }, toUnit)
		local originX = if mode == "TILE" then 0 else (width - rw * scale) / 2
		local originY = if mode == "TILE" then 0 else (height - rh * scale) / 2
		m = FigPaint.multiply(
			{ m00 = 1 / scale, m01 = 0, m02 = -originX / scale, m10 = 0, m11 = 1 / scale, m12 = -originY / scale },
			toNode
		)
		if quarter == 1 then
			m = FigPaint.multiply({ m00 = 0, m01 = 1, m02 = 0, m10 = -1, m11 = 0, m12 = ih }, m)
		elseif quarter == 2 then
			m = FigPaint.multiply({ m00 = -1, m01 = 0, m02 = iw, m10 = 0, m11 = -1, m12 = ih }, m)
		elseif quarter == 3 then
			m = FigPaint.multiply({ m00 = 0, m01 = -1, m02 = iw, m10 = 1, m11 = 0, m12 = 0 }, m)
		end
	end

	-- Pick the pre-shrunk copy closest to the drawn size to avoid shimmer.
	local footprint = sqrt(abs(m.m00 * m.m11 - m.m01 * m.m10))
	local level = 1
	while footprint > 1.5 and levels[level].w > 1 and levels[level].h > 1 do
		if not levels[level + 1] then
			levels[level + 1] = Raster.halve(levels[level])
		end
		level += 1
		footprint /= 2
	end
	local source = levels[level]
	local sw: number, sh: number, pixels: buffer = source.w, source.h, source.data
	local kx, ky = sw / iw, sh / ih
	local m00: number, m01: number, m02: number = m.m00 * kx, m.m01 * kx, m.m02 * kx - 0.5
	local m10: number, m11: number, m12: number = m.m10 * ky, m.m11 * ky, m.m12 * ky - 0.5
	local tiled = mode == "TILE"
	local data: buffer, w: number = image.data, image.w
	for y = 0, image.h - 1 do
		local py = image.y + y + 0.5
		for x = 0, w - 1 do
			local px = image.x + x + 0.5
			local u, v = m00 * px + m01 * py + m02, m10 * px + m11 * py + m12
			if tiled or (u >= -1 and v >= -1 and u <= sw and v <= sh) then
				local u0, v0 = floor(u), floor(v)
				local fu, fv = u - u0, v - v0
				local u1, v1 = u0 + 1, v0 + 1
				if tiled then
					u0, u1, v0, v1 = u0 % sw, u1 % sw, v0 % sh, v1 % sh
				else
					u0, u1 = min(sw - 1, max(0, u0)), min(sw - 1, max(0, u1))
					v0, v1 = min(sh - 1, max(0, v0)), min(sh - 1, max(0, v1))
				end
				local a, b = (v0 * sw + u0) * 4, (v0 * sw + u1) * 4
				local c, d = (v1 * sw + u0) * 4, (v1 * sw + u1) * 4
				local wa = (1 - fu) * (1 - fv) * readu8(pixels, a + 3)
				local wb = fu * (1 - fv) * readu8(pixels, b + 3)
				local wc = (1 - fu) * fv * readu8(pixels, c + 3)
				local wd = fu * fv * readu8(pixels, d + 3)
				local alpha = wa + wb + wc + wd
				if alpha > 0.4 then
					local o = (y * w + x) * 4
					for k = 0, 2 do
						local sum = readu8(pixels, a + k) * wa
							+ readu8(pixels, b + k) * wb
							+ readu8(pixels, c + k) * wc
							+ readu8(pixels, d + k) * wd
						writeu8(data, o + k, floor(sum / alpha + 0.5))
					end
					writeu8(data, o + 3, min(255, floor(alpha + 0.5)))
				end
			end
		end
	end

	local filter = paint.paintFilter
	if filter then
		local exposure = 2 ^ ((filter.exposure or 0) * 1.5)
		local contrast = 1 + (filter.contrast or 0) * 0.6
		local saturation = 1 + (filter.vibrance or 0)
		local temperature, tint = (filter.temperature or 0) * 40, (filter.tint or 0) * 40
		local highlights, shadows = (filter.highlights or 0) * 0.4, (filter.shadows or 0) * 0.4
		if
			exposure == 1
			and contrast == 1
			and saturation == 1
			and temperature == 0
			and tint == 0
			and highlights == 0
			and shadows == 0
		then
			return
		end
		for o = 0, buffer.len(data) - 4, 4 do
			if readu8(data, o + 3) > 0 then
				local r, g, b =
					readu8(data, o) * exposure, readu8(data, o + 1) * exposure, readu8(data, o + 2) * exposure
				r, g, b = r + temperature, g - tint, b - temperature
				local l = 0.2126 * r + 0.7152 * g + 0.0722 * b
				r, g, b = l + (r - l) * saturation, l + (g - l) * saturation, l + (b - l) * saturation
				local n = min(1, max(0, l / 255))
				local lift = highlights * n * n * 255 * (1 - n * 0.5) + shadows * (1 - n) * (1 - n) * n * 255 * 2
				r = (r - 127.5) * contrast + 127.5 + lift
				g = (g - 127.5) * contrast + 127.5 + lift
				b = (b - 127.5) * contrast + 127.5 + lift
				writeu8(data, o, floor(min(255, max(0, r)) + 0.5))
				writeu8(data, o + 1, floor(min(255, max(0, g)) + 0.5))
				writeu8(data, o + 2, floor(min(255, max(0, b)) + 0.5))
			end
		end
	end
end

-- Renders `paint` through a coverage mask. toUnit maps canvas pixels to the
-- node's 0..1 box; width/height are the node's own (unscaled) size.
function FigPaint.render(paint, mask, toUnit, width: number, height: number, images)
	local opacity = paint.opacity or 1
	if paint.type == "SOLID" then
		local color = paint.color or { r = 0, g = 0, b = 0, a = 1 }
		return Raster.tint(mask, color, opacity * (color.a or 1))
	end
	local image = Raster.image(mask.x, mask.y, mask.w, mask.h)
	if string.sub(paint.type or "", 1, 9) == "GRADIENT_" then
		shadeGradient(paint, image, toUnit)
	elseif paint.type == "IMAGE" then
		local levels = images.get(paint)
		if not levels then
			return nil
		end
		shadeImage(paint, image, toUnit, width, height, levels)
	else
		return nil
	end
	Raster.applyMask(image, mask)
	Raster.scaleAlpha(image, opacity)
	return image
end

return FigPaint
