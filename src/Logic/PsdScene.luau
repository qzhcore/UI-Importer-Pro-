-- Turns a parsed PSD into the importer's scene format (see UIBuilder), keeping
-- every Photoshop layer as its own object.
local Compositor = require(script.Parent.Compositor)
local Fonts = require(script.Parent.Fonts)
local NativeShape = require(script.Parent.NativeShape)
local PsdEffects = require(script.Parent.PsdEffects)
local Raster = require(script.Parent.Raster)
local Yield = require(script.Parent.Yield)

local PsdScene = {}

local TEXT_ALIGNMENT = { [0] = "LEFT", [1] = "RIGHT", [2] = "CENTER" }

local function onlySolidOuterStroke(effects)
	for name in effects do
		if name ~= "stroke" and name ~= "colorOverlay" then
			return false
		end
	end
	local strokes = effects.stroke
	if strokes then
		local stroke = strokes[1]
		if #strokes > 1 or stroke.PntT ~= "SClr" or stroke["Md  "] ~= "Nrml" then
			return false
		end
	end
	local overlay = effects.colorOverlay
	return not overlay or (overlay[1]["Md  "] == "Nrml" and overlay[1].Opct == 100)
end

local function strokeOf(effects, opacity: number)
	local stroke = effects.stroke and effects.stroke[1]
	if not stroke then
		return nil
	end
	return {
		color = PsdEffects.color(stroke["Clr "]),
		opacity = (stroke.Opct or 100) / 100 * opacity,
		thickness = stroke["Sz  "] or 1,
		position = if stroke.Styl == "OutF" then "OUTSIDE" elseif stroke.Styl == "InsF" then "INSIDE" else "CENTER",
	}
end

local function vectorMaskCoverage(mask, bounds)
	local polygons = {}
	for _, path in mask.paths do
		local points, count = {}, #path.knots
		for index, knot in path.knots do
			local after = path.knots[index % count + 1]
			local x0, y0, x1, y1 = knot[3], knot[4], knot[5], knot[6]
			local x2, y2, x3, y3 = after[1], after[2], after[3], after[4]
			local length = math.abs(x1 - x0)
				+ math.abs(y1 - y0)
				+ math.abs(x2 - x1)
				+ math.abs(y2 - y1)
				+ math.abs(x3 - x2)
				+ math.abs(y3 - y2)
			local steps = Raster.curveSteps(length)
			for step = 0, steps - 1 do
				local t = step / steps
				local u = 1 - t
				local a, b, c, d = u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t
				table.insert(points, a * x0 + b * x1 + c * x2 + d * x3)
				table.insert(points, a * y0 + b * y1 + c * y2 + d * y3)
			end
		end
		if #points >= 6 then
			table.insert(polygons, points)
		end
	end
	local coverage = Raster.fillPolygons(polygons, true, bounds) or Raster.mask(0, 0, 0, 0)
	if mask.inverted then
		local full = Raster.maskRegion(coverage, bounds.x, bounds.y, bounds.w, bounds.h)
		for index = 0, buffer.len(full.data) - 1 do
			buffer.writeu8(full.data, index, 255 - buffer.readu8(full.data, index))
		end
		return full
	end
	return coverage
end

local function textProperties(layer, effects, art, opacity: number)
	local style, transform = layer.textStyle, layer.textTransform
	if not style or not style.uniform or style.faux or style.caps ~= "0" or style.tracking ~= 0 then
		return nil
	end
	local font = Fonts.matchPostScript(style.font)
	if not font or string.find(layer.text, "\n", 1, true) then
		return nil
	end
	-- Rotated, skewed or stretched text cannot be expressed by a TextLabel.
	local xx, xy, yx, yy, tx, ty = table.unpack(transform)
	if math.abs(xy) > 1e-3 or math.abs(yx) > 1e-3 or math.abs(xx - yy) > 0.01 * math.abs(yy) or tx ~= tx then
		return nil
	end
	local size = style.size * yy
	local overlay = effects.colorOverlay and effects.colorOverlay[1]
	return {
		text = layer.text,
		font = font,
		color = if overlay then PsdEffects.color(overlay["Clr "]) else style.color or { r = 0, g = 0, b = 0 },
		opacity = opacity,
		stroke = strokeOf(effects, opacity),
		alignX = TEXT_ALIGNMENT[style.justification] or "LEFT",
		lines = 1,
		-- Ink bounds locate the text horizontally; the baseline vertically.
		left = art.x,
		width = art.w,
		top = ty - font.ascent * size,
		height = (font.ascent + font.descent) * size,
	}
end

function PsdScene.build(document, options)
	options = options or {}
	local compositor = Compositor.new(document.width, document.height)
	local warnings = document.warnings
	local missingFonts, unsupported = {}, {}
	local progress, total = 0, #document.layers

	local function fillImage(layer)
		if layer.pixels and layer.width > 0 and layer.height > 0 then
			return { x = layer.left, y = layer.top, w = layer.width, h = layer.height, data = layer.pixels }
		end
		if layer.fillKind and layer.fill then
			-- Fill layers may omit pixels because they cover the whole canvas.
			local bounds = compositor.bounds
			if layer.fillKind == "GdFl" then
				return PsdEffects.gradientImage(layer.fill, bounds, bounds)
			elseif layer.fillKind == "SoCo" then
				local image = Raster.image(bounds.x, bounds.y, bounds.w, bounds.h)
				local color = PsdEffects.color(layer.fill["Clr "])
				local value = math.floor(color.r * 255 + 0.5)
					+ math.floor(color.g * 255 + 0.5) * 256
					+ math.floor(color.b * 255 + 0.5) * 65536
				for offset = 0, buffer.len(image.data) - 4, 4 do
					buffer.writeu32(image.data, offset, value + 4278190080)
				end
				return image
			end
		end
		return nil
	end

	local function masksOf(layer)
		local masks = {}
		if layer.mask then
			table.insert(masks, layer.mask)
		end
		-- Shape layers already have their outline rasterized into the pixels.
		local isShape = layer.fillKind ~= nil and layer.pixels ~= nil
		if layer.vectorMask and not layer.vectorMask.disabled and not isShape and #layer.vectorMask.paths > 0 then
			table.insert(masks, vectorMaskCoverage(layer.vectorMask, compositor.bounds))
		end
		return masks
	end

	local convertList

	local function convertGroup(layer, visible)
		local node = {
			name = layer.name,
			index = layer.index,
			visible = layer.visible,
			blendMode = layer.blendMode,
			kind = "GROUP",
			children = {},
		}
		local opacity = layer.opacity / 255 * layer.fillOpacity
		local passThrough = layer.blendMode == "PASS_THROUGH"
		local effects = PsdEffects.collect(layer.effects)
		local styled = next(effects) ~= nil
		local isolated = not passThrough or opacity < 1 or styled
		local masks = masksOf(layer)
		for _, mask in masks do
			compositor:pushMask(mask)
		end
		if isolated then
			compositor:pushGroup(if passThrough then "NORMAL" else layer.blendMode, opacity, passThrough and not styled)
			node.groupOpacity = if opacity < 1 then opacity else nil
		end
		node.children = convertList(layer.children, visible)
		if isolated then
			local merged = compositor:popGroup(visible and not styled)
			if styled and merged then
				-- Styles apply to the group's combined silhouette, so it can only
				-- match Photoshop as one flattened image.
				local art = PsdEffects.render(merged, effects, 1, document.globalAngle, compositor.canvas)
				Raster.scaleAlpha(art, opacity)
				node.art = compositor:draw(art, if passThrough then "NORMAL" else layer.blendMode, visible)
				node.groupOpacity = nil
				node.children = {}
				node.kind = "IMAGE"
			end
		end
		for _ in masks do
			compositor:popMask()
		end
		return node
	end

	local function convertLayer(layer, visible, clipBase)
		local node = {
			name = layer.name,
			index = layer.index,
			visible = layer.visible,
			blendMode = layer.blendMode,
			kind = "IMAGE",
			children = {},
			originalText = layer.text,
			originalFont = layer.textStyle and layer.textStyle.font,
		}
		if layer.adjustment then
			table.insert(unsupported, string.format("adjustment layer '%s'", layer.name))
			node.skip = true
			return node, nil
		end
		local fill = fillImage(layer)
		layer.pixels = nil
		fill = fill and Raster.trim(fill)
		if not fill then
			return node, nil
		end
		for _, mask in masksOf(layer) do
			Raster.applyMask(fill, mask, mask.outside or 0)
		end
		fill = Raster.trim(fill)
		if not fill then
			return node, nil
		end
		local silhouette = Raster.alphaOf(fill)
		local effects = PsdEffects.collect(layer.effects)
		for _, name in { "satin", "patternOverlay" } do
			if effects[name] then
				table.insert(
					unsupported,
					string.format("%s on '%s'", if name == "satin" then "satin" else "pattern overlay", layer.name)
				)
				effects[name] = nil
			end
		end
		local opacity = layer.opacity / 255
		local styled = next(effects) ~= nil
		local simple = layer.blendMode == "NORMAL"
			and not clipBase
			and layer.fillOpacity == 1
			and onlySolidOuterStroke(effects)
			and not compositor:hasGroupBlend()

		local art = if styled or layer.fillOpacity < 1
			then PsdEffects.render(fill, effects, layer.fillOpacity, document.globalAngle, compositor.canvas)
			else Raster.region(fill, fill.x, fill.y, fill.w, fill.h)
		Raster.scaleAlpha(art, opacity)

		if layer.text and simple and options.editableText ~= false and compositor:isUnmasked(art) then
			local text = textProperties(layer, effects, fill, opacity)
			if text then
				node.kind, node.text = "TEXT", text
			end
		elseif simple and not layer.text and compositor:isUnmasked(art) then
			local shape = NativeShape.detect(fill)
			if shape then
				local overlay = effects.colorOverlay and effects.colorOverlay[1]
				node.kind = "SHAPE"
				node.shape = {
					left = shape.left,
					top = shape.top,
					width = shape.width,
					height = shape.height,
					radius = shape.radius,
					color = if overlay then PsdEffects.color(overlay["Clr "]) else shape.color,
					opacity = shape.opacity * opacity,
					stroke = strokeOf(effects, opacity),
				}
			end
		end
		if layer.text and node.kind ~= "TEXT" and layer.textStyle and layer.textStyle.font then
			if not Fonts.matchPostScript(layer.textStyle.font) then
				missingFonts[layer.textStyle.font] = true
			end
		end
		if clipBase then
			Raster.applyMask(art, clipBase)
		elseif opacity < 1 then
			local backdrop = compositor.canvas
			silhouette.backdrop = Raster.region(backdrop, silhouette.x, silhouette.y, silhouette.w, silhouette.h)
			silhouette.opacity = opacity
		end
		local mode = layer.blendMode
		if clipBase and clipBase.backdrop then
			-- The base's opacity also applies to the layers clipped to it: let the
			-- picture show what is behind the base by the same amount.
			if mode ~= "NORMAL" then
				Raster.bakeBlend(art, compositor.canvas, mode)
				mode = "NORMAL"
			end
			local coverage = Raster.alphaOf(art)
			for offset = 3, buffer.len(art.data) - 1, 4 do
				if buffer.readu8(art.data, offset) > 0 then
					buffer.writeu8(art.data, offset, 255)
				end
			end
			local mixed = Raster.region(clipBase.backdrop, art.x, art.y, art.w, art.h)
			Raster.over(mixed, art, clipBase.opacity)
			Raster.applyMask(mixed, coverage)
			art = mixed
		end
		local drawn = compositor:draw(art, mode, visible)
		if node.kind == "IMAGE" then
			node.art = drawn
		elseif not drawn then
			node.kind = "IMAGE"
		end
		return node, silhouette
	end

	function convertList(layers, visible)
		local nodes = {}
		local clipBase
		local baseVisible = true
		for _, layer in layers do
			Yield.check()
			progress += 1
			if options.progress then
				options.progress("Rendering " .. layer.name, progress, total)
			end
			local shown = visible and layer.visible
			local node
			if layer.children then
				node = convertGroup(layer, shown)
				clipBase, baseVisible = nil, layer.visible
			elseif layer.clipping == 1 then
				node = convertLayer(layer, shown and baseVisible, clipBase)
				node.visible = node.visible and baseVisible
			else
				node, clipBase = convertLayer(layer, shown, nil)
				baseVisible = layer.visible
			end
			if not node.skip then
				table.insert(nodes, node)
			end
		end
		return nodes
	end

	local children = convertList(document.tree, true)
	local names = {}
	for name in missingFonts do
		table.insert(names, name)
	end
	table.sort(names)
	if #names > 0 then
		table.insert(warnings, "Text drawn as images because Roblox does not include: " .. table.concat(names, ", "))
	end
	if #unsupported > 0 then
		table.insert(warnings, "Not reproduced: " .. table.concat(unsupported, "; "))
	end
	return {
		width = document.width,
		height = document.height,
		children = children,
		layerCount = #document.layers,
		warnings = warnings,
		preview = compositor.canvas,
	}
end

return PsdScene
