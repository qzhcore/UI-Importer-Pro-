-- Draws a generated Roblox UI tree with the engine's layout rules, so tests can
-- compare what a player would see with the original design.
-- Text is not drawn: it depends on Roblox's own font renderer.
local Renderer = {}

function Renderer.render(root, width: number, height: number, pages, Raster, NativeShape)
	local canvas = Raster.image(0, 0, width, height)

	local function childrenByLayer(instance)
		local result = {}
		for index, child in instance:GetChildren() do
			if child:IsA("GuiObject") then
				table.insert(result, { child = child, index = index, z = child.ZIndex })
			end
		end
		table.sort(result, function(a, b)
			return if a.z == b.z then a.index < b.index else a.z < b.z
		end)
		return result
	end

	local function find(instance, className: string)
		return instance:FindFirstChildOfClass(className)
	end

	local function rounded(rect, radius: number, grow: number)
		local r = if radius > 0 then math.max(0, radius + grow) else 0
		return NativeShape.roundedRect(
			rect.x - grow,
			rect.y - grow,
			rect.w + grow * 2,
			rect.h + grow * 2,
			{ r, r, r, r }
		)
	end

	local function sampleSequence(gradient, t: number)
		local colors, alphas = gradient.Color.Keypoints, gradient.Transparency.Keypoints
		local function at(keys, read)
			for index = 2, #keys do
				if t <= keys[index].Time then
					local a, b = keys[index - 1], keys[index]
					local mix = (t - a.Time) / math.max(1e-6, b.Time - a.Time)
					return read(a) + (read(b) - read(a)) * mix
				end
			end
			return read(keys[#keys])
		end
		return at(colors, function(k)
			return k.Value.R
		end),
			at(colors, function(k)
				return k.Value.G
			end),
			at(colors, function(k)
				return k.Value.B
			end),
			1 - at(alphas, function(k)
				return k.Value
			end)
	end

	local function drawImage(target, instance, rect)
		local uri = instance.ImageContent.Uri
		local page = uri and pages[tonumber(string.match(uri, "%d+$"))]
		if not page then
			return
		end
		local offset, size = instance.ImageRectOffset, instance.ImageRectSize
		local area = Raster.intersect(target, {
			x = math.round(rect.x),
			y = math.round(rect.y),
			w = math.max(1, math.round(rect.x + rect.w) - math.round(rect.x)),
			h = math.max(1, math.round(rect.y + rect.h) - math.round(rect.y)),
		})
		if not area then
			return
		end
		local left, top = math.round(rect.x), math.round(rect.y)
		local fullWidth = math.max(1, math.round(rect.x + rect.w) - left)
		local fullHeight = math.max(1, math.round(rect.y + rect.h) - top)
		local layer = Raster.image(area.x, area.y, area.w, area.h)
		local data, pw, ph = page.data, page.w, page.h
		local exact = fullWidth == size.X and fullHeight == size.Y
		for y = 0, area.h - 1 do
			if exact then
				-- Unscaled pictures map pixel to pixel; no filtering is needed.
				local row = (offset.Y + area.y + y - top) * pw + offset.X + area.x - left
				buffer.copy(layer.data, y * area.w * 4, data, row * 4, area.w * 4)
				continue
			end
			local v = offset.Y + (area.y + y + 0.5 - top) / fullHeight * size.Y - 0.5
			local v0 = math.floor(v)
			local fv = v - v0
			local r0, r1 = math.clamp(v0, 0, ph - 1) * pw, math.clamp(v0 + 1, 0, ph - 1) * pw
			for x = 0, area.w - 1 do
				local u = offset.X + (area.x + x + 0.5 - left) / fullWidth * size.X - 0.5
				local u0 = math.floor(u)
				local fu = u - u0
				local c0, c1 = math.clamp(u0, 0, pw - 1), math.clamp(u0 + 1, 0, pw - 1)
				local a, b, c, d = (r0 + c0) * 4, (r0 + c1) * 4, (r1 + c0) * 4, (r1 + c1) * 4
				local o = (y * area.w + x) * 4
				-- Color and alpha are filtered separately, like on the GPU.
				for k = 0, 3 do
					local value = (buffer.readu8(data, a + k) * (1 - fu) + buffer.readu8(data, b + k) * fu) * (1 - fv)
						+ (buffer.readu8(data, c + k) * (1 - fu) + buffer.readu8(data, d + k) * fu) * fv
					buffer.writeu8(layer.data, o + k, math.floor(value + 0.5))
				end
			end
		end
		Raster.over(target, layer, 1 - instance.ImageTransparency)
	end

	local draw
	local function drawChildren(target, instance, rect)
		for _, entry in childrenByLayer(instance) do
			draw(target, entry.child, rect)
		end
	end

	function draw(target, instance, parentRect)
		if not instance.Visible then
			return
		end
		local position, size, anchor = instance.Position, instance.Size, instance.AnchorPoint
		local rect = {
			w = parentRect.w * size.X.Scale + size.X.Offset,
			h = parentRect.h * size.Y.Scale + size.Y.Offset,
		}
		local aspect = find(instance, "UIAspectRatioConstraint")
		if aspect then
			local w = math.min(rect.w, rect.h * aspect.AspectRatio)
			rect.w, rect.h = w, w / aspect.AspectRatio
		end
		rect.x = parentRect.x + parentRect.w * position.X.Scale + position.X.Offset - anchor.X * rect.w
		rect.y = parentRect.y + parentRect.h * position.Y.Scale + position.Y.Offset - anchor.Y * rect.h

		local corner = find(instance, "UICorner")
		local shortest = math.min(rect.w, rect.h)
		local radius = if corner then corner.CornerRadius.Scale * shortest + corner.CornerRadius.Offset else 0
		if instance.BackgroundTransparency < 1 then
			local mask = Raster.fillPolygons({ rounded(rect, radius, 0) }, false, target)
			if mask then
				local color = instance.BackgroundColor3
				local layer = Raster.tint(mask, { r = color.R, g = color.G, b = color.B }, 1)
				local gradient = find(instance, "UIGradient")
				if gradient then
					local vertical = gradient.Rotation == 90
					local cache = {}
					for y = 0, layer.h - 1 do
						for x = 0, layer.w - 1 do
							local t = if vertical
								then (layer.y + y + 0.5 - rect.y) / rect.h
								else (layer.x + x + 0.5 - rect.x) / rect.w
							local key = if vertical then y else x
							local sample = cache[key]
							if not sample then
								sample = { sampleSequence(gradient, math.clamp(t, 0, 1)) }
								cache[key] = sample
							end
							local r, g, b, a = sample[1], sample[2], sample[3], sample[4]
							local o = (y * layer.w + x) * 4
							buffer.writeu8(layer.data, o, math.round(r * 255))
							buffer.writeu8(layer.data, o + 1, math.round(g * 255))
							buffer.writeu8(layer.data, o + 2, math.round(b * 255))
							buffer.writeu8(layer.data, o + 3, math.round(buffer.readu8(layer.data, o + 3) * a))
						end
					end
				end
				Raster.over(target, layer, 1 - instance.BackgroundTransparency)
			end
		end
		if instance:IsA("ImageLabel") or instance:IsA("ImageButton") then
			drawImage(target, instance, rect)
		end
		local stroke = find(instance, "UIStroke")
		if stroke and not instance:IsA("TextLabel") and not instance:IsA("TextButton") then
			local thickness = stroke.Thickness
			if stroke.StrokeSizingMode.Name == "ScaledSize" then
				thickness *= shortest
			end
			local where = stroke.BorderStrokePosition.Name
			local outer = if where == "Outer" then thickness elseif where == "Center" then thickness / 2 else 0
			local mask = Raster.fillPolygons(
				{ rounded(rect, radius, outer), rounded(rect, radius, outer - thickness) },
				true,
				target
			)
			if mask then
				local color = stroke.Color
				Raster.over(
					target,
					Raster.tint(mask, { r = color.R, g = color.G, b = color.B }, 1 - stroke.Transparency)
				)
			end
		end

		if instance:IsA("CanvasGroup") then
			local group = Raster.image(target.x, target.y, target.w, target.h)
			drawChildren(group, instance, rect)
			local x, y = math.floor(rect.x), math.floor(rect.y)
			local clipped = Raster.region(group, x, y, math.ceil(rect.x + rect.w) - x, math.ceil(rect.y + rect.h) - y)
			Raster.over(target, clipped, 1 - instance.GroupTransparency)
		else
			drawChildren(target, instance, rect)
		end
	end

	for _, entry in childrenByLayer(root) do
		draw(canvas, entry.child, { x = 0, y = 0, w = width, h = height })
	end
	return canvas
end

-- Average difference per color channel (0-255) over black and over white.
function Renderer.difference(a, b): number
	local sum = 0
	for offset = 0, buffer.len(a.data) - 4, 4 do
		local aa, ba = buffer.readu8(a.data, offset + 3) / 255, buffer.readu8(b.data, offset + 3) / 255
		for channel = 0, 2 do
			local ca, cb = buffer.readu8(a.data, offset + channel) * aa, buffer.readu8(b.data, offset + channel) * ba
			sum += math.abs(ca - cb) + math.abs(ca + 255 * (1 - aa) - cb - 255 * (1 - ba))
		end
	end
	return sum / (a.w * a.h * 6)
end

return Renderer
