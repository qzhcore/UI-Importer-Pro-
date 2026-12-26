-- Tracks what has been drawn so far, so blend modes can be baked against the
-- real backdrop, and applies the masks that surround each layer.
local Raster = require(script.Parent.Raster)

local Compositor = {}
Compositor.__index = Compositor

function Compositor.new(width: number, height: number)
	return setmetatable({
		canvas = Raster.image(0, 0, width, height),
		bounds = { x = 0, y = 0, w = width, h = height },
		masks = {},
		groups = {},
	}, Compositor)
end

function Compositor:pushMask(mask)
	table.insert(self.masks, mask)
end

function Compositor:popMask()
	table.remove(self.masks)
end

-- Isolated groups blend internally first; the finished group is then blended
-- as a unit. Pass-through groups with opacity start from a backdrop copy.
-- `bounds` limits the scratch canvas to the area the group can touch.
function Compositor:pushGroup(mode: string, opacity: number, passThrough: boolean?, bounds)
	local parent = self.canvas
	local area = if bounds then Raster.intersect(parent, bounds) or { x = 0, y = 0, w = 0, h = 0 } else parent
	table.insert(self.groups, {
		parent = parent,
		mode = mode,
		opacity = opacity,
		passThrough = passThrough,
	})
	self.canvas = if passThrough
		then Raster.region(parent, area.x, area.y, area.w, area.h)
		else Raster.image(area.x, area.y, area.w, area.h)
end

function Compositor:popGroup(visible: boolean?)
	local group = table.remove(self.groups)
	local result = self.canvas
	self.canvas = group.parent
	if visible == false then
		return result
	end
	local trimmed = Raster.trim(result)
	if trimmed then
		-- `result` may be returned untrimmed to the caller, so bake on a copy.
		local copy = Raster.region(trimmed, trimmed.x, trimmed.y, trimmed.w, trimmed.h)
		if not group.passThrough then
			Raster.bakeBlend(copy, self.canvas, group.mode)
		end
		Raster.over(self.canvas, copy, group.opacity)
	end
	return trimmed
end

function Compositor:maskArtwork(art)
	for _, mask in self.masks do
		Raster.applyMask(art, mask, mask.outside or 0)
	end
end

-- True when every surrounding mask is fully opaque over the given rectangle,
-- meaning a native Roblox object would look identical to a masked image.
function Compositor:isUnmasked(rect): boolean
	for _, mask in self.masks do
		local x0, y0 = math.floor(rect.x + 0.02), math.floor(rect.y + 0.02)
		local x1, y1 = math.ceil(rect.x + rect.w - 0.02), math.ceil(rect.y + rect.h - 0.02)
		local region = Raster.maskRegion(mask, x0, y0, x1 - x0, y1 - y0)
		local outside = mask.outside or 0
		if outside < 255 and (x0 < mask.x or y0 < mask.y or x1 > mask.x + mask.w or y1 > mask.y + mask.h) then
			return false
		end
		local data = region.data
		for index = 0, buffer.len(data) - 1 do
			if buffer.readu8(data, index) < 250 then
				if outside < 255 then
					return false
				end
				local px, py = x0 + index % region.w, y0 + index // region.w
				if px >= mask.x and py >= mask.y and px < mask.x + mask.w and py < mask.y + mask.h then
					return false
				end
			end
		end
	end
	return true
end

-- Non-normal modes of enclosing groups must also affect their leaves.
function Compositor:hasGroupBlend(): boolean
	for _, group in self.groups do
		if not group.passThrough and group.mode ~= "NORMAL" then
			return true
		end
	end
	return false
end

-- Draws artwork and returns the exact image Roblox should display with normal
-- blending, or nil when nothing remains visible.
function Compositor:draw(art, mode: string, visible: boolean?)
	self:maskArtwork(art)
	local result = Raster.trim(art)
	local clipped = result and Raster.intersect(result, self.bounds)
	if not clipped then
		return nil
	end
	if clipped.w ~= result.w or clipped.h ~= result.h then
		result = Raster.region(result, clipped.x, clipped.y, clipped.w, clipped.h)
	end
	if mode ~= "NORMAL" then
		Raster.bakeBlend(result, self.canvas, mode)
	end
	if visible ~= false then
		Raster.over(self.canvas, result)
	end
	if self:hasGroupBlend() then
		result = Raster.region(result, result.x, result.y, result.w, result.h)
		for index = #self.groups, 1, -1 do
			local group = self.groups[index]
			if not group.passThrough and group.mode ~= "NORMAL" then
				Raster.bakeBlend(result, group.parent, group.mode)
			end
		end
	end
	return Raster.trim(result)
end

return Compositor
