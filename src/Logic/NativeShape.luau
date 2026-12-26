--!native
--!optimize 2
-- Recognizes artwork that is really just a solid (rounded) rectangle, so it can
-- become an editable Frame instead of an image.
local Raster = require(script.Parent.Raster)

local NativeShape = {}

local readu8 = buffer.readu8

function NativeShape.roundedRect(left: number, top: number, width: number, height: number, radii)
	local right, bottom = left + width, top + height
	local points = {}
	local corners = {
		{ right, top, radii[2], -1, 1, -90 },
		{ right, bottom, radii[3], -1, -1, 0 },
		{ left, bottom, radii[4], 1, -1, 90 },
		{ left, top, radii[1], 1, 1, 180 },
	}
	for _, corner in corners do
		local x, y, r = corner[1], corner[2], corner[3]
		if r <= 0.01 then
			table.insert(points, x)
			table.insert(points, y)
		else
			local cx, cy = x + corner[4] * r, y + corner[5] * r
			local steps = Raster.curveSteps(r * 1.6)
			for step = 0, steps do
				local angle = math.rad(corner[6] + 90 * step / steps)
				table.insert(points, cx + math.cos(angle) * r)
				table.insert(points, cy + math.sin(angle) * r)
			end
		end
	end
	return points
end

function NativeShape.detect(image)
	local w: number, h: number, data: buffer = image.w, image.h, image.data
	if w < 3 or h < 3 then
		return nil
	end
	local middle = (h // 2 * w + w // 2) * 4
	local r, g, b, peak =
		readu8(data, middle), readu8(data, middle + 1), readu8(data, middle + 2), readu8(data, middle + 3)
	if peak < 8 then
		return nil
	end
	local function alpha(x: number, y: number): number
		return readu8(data, (y * w + x) * 4 + 3) / peak
	end
	-- Partial edge pixels reveal sub-pixel positions.
	local mx, my = w // 2, h // 2
	local left, right = 1 - alpha(0, my), w - 1 + alpha(w - 1, my)
	local top, bottom = 1 - alpha(mx, 0), h - 1 + alpha(mx, h - 1)

	-- Coverage missing from one corner of a circle quadrant is (1 - pi/4) r^2.
	local size = math.min(w, h) // 2
	local missing = 0
	for y = 0, size - 1 do
		for x = 0, size - 1 do
			missing += 1 - math.min(1, alpha(x, y))
		end
	end
	missing -= left * size + top * size - left * top
	local radius = math.clamp(math.sqrt(math.max(0, missing) / 0.2146), 0, math.min(right - left, bottom - top) / 2)
	if radius < 0.6 then
		radius = 0
	end

	local expected = Raster.fillPolygons(
		{ NativeShape.roundedRect(left, top, right - left, bottom - top, { radius, radius, radius, radius }) },
		false,
		{ x = 0, y = 0, w = w, h = h }
	)
	if not expected then
		return nil
	end
	expected = Raster.maskRegion(expected, 0, 0, w, h)
	local expectedData: buffer = expected.data
	local total = 0
	for index = 0, w * h - 1 do
		local o = index * 4
		local a = readu8(data, o + 3)
		if a > 24 then
			local difference = math.abs(readu8(data, o) - r)
				+ math.abs(readu8(data, o + 1) - g)
				+ math.abs(readu8(data, o + 2) - b)
			if difference > 6 then
				return nil
			end
		end
		local mismatch = math.abs(a / peak * 255 - readu8(expectedData, index))
		if mismatch > 110 then
			return nil
		end
		total += mismatch
	end
	if total / 255 > (w + h) * 0.25 then
		return nil
	end
	return {
		left = image.x + left,
		top = image.y + top,
		width = right - left,
		height = bottom - top,
		radius = radius,
		color = { r = r / 255, g = g / 255, b = b / 255 },
		opacity = peak / 255,
	}
end

return NativeShape
