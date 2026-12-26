-- Redraws a Figma screen from its own vector data and turns it into the
-- importer's scene format (see UIBuilder). The low-resolution thumbnail inside
-- the .fig file is never used.
local Compositor = require(script.Parent.Compositor)
local FigPaint = require(script.Parent.FigPaint)
local FigParser = require(script.Parent.FigParser)
local Fonts = require(script.Parent.Fonts)
local NativeShape = require(script.Parent.NativeShape)
local Raster = require(script.Parent.Raster)
local Yield = require(script.Parent.Yield)

local FigScene = {}

local IDENTITY = { m00 = 1, m01 = 0, m02 = 0, m10 = 0, m11 = 1, m12 = 0 }
local CONTAINERS = { FRAME = true, GROUP = true, SECTION = true, SYMBOL = true, INSTANCE = true }
local BOX_TYPES = {
	FRAME = true,
	SECTION = true,
	SYMBOL = true,
	INSTANCE = true,
	RECTANGLE = true,
	ROUNDED_RECTANGLE = true,
}
local UNSUPPORTED_EFFECTS = { GLASS = "glass", NOISE = "noise", GRAIN = "texture", TEXTURE = "texture" }

-- Component instances store only differences from their source component.
local INSTANCE_ONLY = { guid = true, key = true, children = true, parentIndex = true, symbolData = true, type = true }

local function visiblePaints(paints)
	local result = {}
	for _, paint in paints or {} do
		if paint.visible ~= false and (paint.opacity or 1) > 0 then
			table.insert(result, paint)
		end
	end
	return result
end

local function cornerRadii(node)
	local uniform = node.cornerRadius or 0
	return {
		node.rectangleTopLeftCornerRadius or uniform,
		node.rectangleTopRightCornerRadius or uniform,
		node.rectangleBottomRightCornerRadius or uniform,
		node.rectangleBottomLeftCornerRadius or uniform,
	}
end

function FigScene.build(document, screen, options)
	options = options or {}
	local warnings = {}
	local images = FigPaint.newImageCache(document)
	local data = document.data
	local unsupported, missingFonts = {}, {}
	local processed, total = 0, screen.layerCount

	local function noteUnsupported(what: string)
		unsupported[what] = (unsupported[what] or 0) + 1
	end

	---------------------------------------------------------------- geometry

	-- Appends the outline stored in a geometry blob, transformed by `m`.
	local function appendPath(polygons, blobIndex: number?, m)
		local blob = blobIndex and document.blobs[blobIndex + 1]
		if not blob or not blob.bytes then
			return
		end
		local position, finish = blob.bytes.start, blob.bytes.start + blob.bytes.length
		local readf32 = buffer.readf32
		local points = {}
		local cx, cy = 0, 0
		local function point(): (number, number)
			local x, y = readf32(data, position), readf32(data, position + 4)
			position += 8
			return m.m00 * x + m.m01 * y + m.m02, m.m10 * x + m.m11 * y + m.m12
		end
		local function flush()
			if #points >= 6 then
				table.insert(polygons, points)
			end
			points = {}
		end
		while position < finish do
			local command = buffer.readu8(data, position)
			position += 1
			if command == 0 then
				flush()
			elseif command == 1 then
				flush()
				cx, cy = point()
				points[1], points[2] = cx, cy
			elseif command == 2 then
				cx, cy = point()
				table.insert(points, cx)
				table.insert(points, cy)
			elseif command == 3 then
				local x1, y1 = point()
				local x2, y2 = point()
				local steps =
					Raster.curveSteps(math.abs(x1 - cx) + math.abs(y1 - cy) + math.abs(x2 - x1) + math.abs(y2 - y1))
				for step = 1, steps do
					local t = step / steps
					local u = 1 - t
					table.insert(points, u * u * cx + 2 * u * t * x1 + t * t * x2)
					table.insert(points, u * u * cy + 2 * u * t * y1 + t * t * y2)
				end
				cx, cy = x2, y2
			elseif command == 4 then
				local x1, y1 = point()
				local x2, y2 = point()
				local x3, y3 = point()
				local steps = Raster.curveSteps(
					math.abs(x1 - cx)
						+ math.abs(y1 - cy)
						+ math.abs(x2 - x1)
						+ math.abs(y2 - y1)
						+ math.abs(x3 - x2)
						+ math.abs(y3 - y2)
				)
				for step = 1, steps do
					local t = step / steps
					local u = 1 - t
					local a, b, c, d = u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t
					table.insert(points, a * cx + b * x1 + c * x2 + d * x3)
					table.insert(points, a * cy + b * y1 + c * y2 + d * y3)
				end
				cx, cy = x3, y3
			else
				break
			end
		end
		flush()
	end

	local compositor

	-- Returns { { mask, paints? } } because vector regions can override fills.
	local function geometryMasks(node, geometry, m, clip)
		local groups, order = {}, {}
		for _, entry in geometry or {} do
			local evenOdd = entry.windingRule == "ODD"
			local key = tostring(entry.styleID or 0) .. tostring(evenOdd)
			local group = groups[key]
			if not group then
				group = { polygons = {}, evenOdd = evenOdd, style = entry.styleID or 0 }
				groups[key] = group
				table.insert(order, group)
			end
			appendPath(group.polygons, entry.commandsBlob, m)
		end
		local result = {}
		for _, group in order do
			local mask = Raster.fillPolygons(group.polygons, group.evenOdd, clip)
			if mask then
				local paints
				if group.style ~= 0 and node.vectorData then
					for _, override in node.vectorData.styleOverrideTable or {} do
						if override.styleID == group.style and override.fillPaints then
							paints = override.fillPaints
						end
					end
				end
				table.insert(result, { mask = mask, paints = paints })
			end
		end
		return result
	end

	local function transformPoints(points, m)
		local result = table.create(#points)
		for index = 1, #points, 2 do
			local x, y = points[index], points[index + 1]
			result[index] = m.m00 * x + m.m01 * y + m.m02
			result[index + 1] = m.m10 * x + m.m11 * y + m.m12
		end
		return result
	end

	-- Outline of a box or ellipse, grown outward by `grow` (or inward if negative).
	local function boxOutline(node, m, grow: number)
		local size = node.size
		local width, height = if size then size.x + grow * 2 else 0, if size then size.y + grow * 2 else 0
		if width <= 0 or height <= 0 then
			return nil
		end
		if node.type == "ELLIPSE" then
			local points = {}
			for step = 0, 63 do
				local angle = step / 64 * 2 * math.pi
				table.insert(points, width / 2 * (1 + math.cos(angle)) - grow)
				table.insert(points, height / 2 * (1 + math.sin(angle)) - grow)
			end
			return transformPoints(points, m)
		end
		local radii = cornerRadii(node)
		local limit = math.min(size.x, size.y) / 2
		for index, radius in radii do
			radii[index] = if radius > 0 then math.max(0, math.min(radius, limit) + grow) else 0
		end
		return transformPoints(NativeShape.roundedRect(-grow, -grow, width, height, radii), m)
	end

	local function boxMask(node, m, clip)
		local outline = boxOutline(node, m, 0)
		return outline and Raster.fillPolygons({ outline }, false, clip)
	end

	-- Used when the file has no stroke outline, such as for resized instances.
	local function boxStrokeMask(node, m, clip)
		local weight = node.strokeWeight or 0
		if weight <= 0 or not (BOX_TYPES[node.type] or node.type == "ELLIPSE") then
			return nil
		end
		local align = node.strokeAlign or "CENTER"
		local outer =
			boxOutline(node, m, if align == "OUTSIDE" then weight elseif align == "CENTER" then weight / 2 else 0)
		local inner =
			boxOutline(node, m, if align == "INSIDE" then -weight elseif align == "CENTER" then -weight / 2 else 0)
		return Raster.fillPolygons(if inner then { outer, inner } else { outer }, true, clip)
	end

	------------------------------------------------------------ text glyphs

	local function textMasks(node, m, clip)
		local derived = node.derivedTextData
		local byStyle, order = {}, {}
		local styles = node.textData and node.textData.characterStyleIDs or {}
		local missing = false
		local function polygonsFor(style: number)
			local group = byStyle[style]
			if not group then
				group = { polygons = {}, style = style }
				byStyle[style] = group
				table.insert(order, group)
			end
			return group.polygons
		end
		for _, glyph in derived.glyphs or {} do
			local style = styles[(glyph.firstCharacter or 0) + 1] or 0
			if glyph.commandsBlob then
				local size = glyph.fontSize or node.fontSize or 12
				local cosine, sine = math.cos(glyph.rotation or 0), math.sin(glyph.rotation or 0)
				-- Glyph outlines are in em units with y pointing up.
				local glyphMatrix = {
					m00 = size * cosine,
					m01 = size * sine,
					m02 = glyph.position.x,
					m10 = size * sine,
					m11 = -size * cosine,
					m12 = glyph.position.y,
				}
				appendPath(polygonsFor(style), glyph.commandsBlob, FigPaint.multiply(m, glyphMatrix))
			elseif glyph.emojiCodePoints then
				missing = true
			end
		end
		for _, decoration in derived.decorations or {} do
			for _, rect in decoration.rects or {} do
				table.insert(
					polygonsFor(decoration.styleID or 0),
					transformPoints(NativeShape.roundedRect(rect.x, rect.y, rect.w, rect.h, { 0, 0, 0, 0 }), m)
				)
			end
		end
		if missing then
			noteUnsupported("emoji inside text")
		end
		local result = {}
		for _, group in order do
			local mask = Raster.fillPolygons(group.polygons, false, clip)
			if mask then
				local paints
				for _, override in node.textData and node.textData.styleOverrideTable or {} do
					if override.styleID == group.style and override.fillPaints then
						paints = override.fillPaints
					end
				end
				table.insert(result, { mask = mask, paints = paints })
			end
		end
		return result
	end

	---------------------------------------------------------- node resolving

	-- Overrides address descendants by a path of guids through nested instances.
	local function scopeOverrides(list, key: string)
		local direct, nested = nil, {}
		for _, entry in list do
			if entry.path[entry.depth] == key then
				if entry.depth == #entry.path then
					direct = direct or {}
					for name, value in entry.values do
						if name ~= "guidPath" then
							direct[name] = value
						end
					end
				else
					table.insert(nested, { path = entry.path, depth = entry.depth + 1, values = entry.values })
				end
			end
		end
		return direct, nested
	end

	local function readOverrides(source, into)
		for _, values in source or {} do
			local path = {}
			for index, guid in values.guidPath and values.guidPath.guids or {} do
				path[index] = FigParser.guidKey(guid)
			end
			if #path > 0 then
				table.insert(into, { path = path, depth = 1, values = values })
			end
		end
	end

	-- Applies component properties (text, visibility, instance swap).
	local function applyProperties(node, assignments)
		local copy
		for _, reference in node.componentPropRefs or {} do
			local assigned = reference.defID and assignments[FigParser.guidKey(reference.defID)]
			if assigned then
				copy = copy or table.clone(node)
				local field = reference.componentPropNodeField
				if field == "VISIBLE" and assigned.boolValue ~= nil then
					copy.visible = assigned.boolValue
				elseif field == "OVERRIDDEN_SYMBOL_ID" and assigned.guidValue then
					copy.overriddenSymbolID = assigned.guidValue
				elseif field == "TEXT_DATA" and assigned.textValue then
					copy.textData = assigned.textValue
				end
			end
		end
		return copy or node
	end

	-- Shared styles hold the current paints; nodes may carry a stale copy.
	local function applyStyles(node)
		local function style(reference)
			return reference and reference.guid and document.nodes[FigParser.guidKey(reference.guid)]
		end
		local fill, stroke = style(node.styleIdForFill), style(node.styleIdForStrokeFill)
		local effect = style(node.styleIdForEffect)
		if not fill and not stroke and not effect then
			return node
		end
		local copy = table.clone(node)
		copy.fillPaints = fill and fill.fillPaints or node.fillPaints
		copy.strokePaints = stroke and stroke.fillPaints or node.strokePaints
		copy.effects = effect and effect.effects or node.effects
		return copy
	end

	local resolveInstance

	-- Returns the effective node, its children, and the overrides below it.
	local function resolve(node, scope)
		local resolved, children, childScope = resolveInstance(node, scope)
		return applyStyles(resolved), children, childScope
	end

	function resolveInstance(node, scope)
		local overrides, assignments = scope.overrides, scope.assignments
		if #overrides > 0 then
			local key = if node.overrideKey then FigParser.guidKey(node.overrideKey) else node.key
			local direct, nested = scopeOverrides(overrides, key)
			if not direct and #nested == 0 and node.overrideKey then
				direct, nested = scopeOverrides(overrides, node.key)
			end
			if direct then
				node = table.clone(node)
				for name, value in direct do
					node[name] = value
				end
			end
			-- Plain containers do not add a path segment; instances do.
			overrides = if node.type == "INSTANCE" then nested else overrides
		end
		if next(assignments) then
			node = applyProperties(node, assignments)
		end
		if node.type ~= "INSTANCE" then
			return node, node.children, { overrides = overrides, assignments = assignments, depth = scope.depth }
		end
		local symbolId = node.overriddenSymbolID or (node.symbolData and node.symbolData.symbolID)
		local symbol = symbolId and document.nodes[FigParser.guidKey(symbolId)]
		if not symbol or scope.depth > 24 then
			if #node.children == 0 then
				noteUnsupported("component instance whose source is not in the file")
			end
			return node, node.children, { overrides = overrides, assignments = assignments, depth = scope.depth + 1 }
		end
		local merged = table.clone(symbol)
		for name, value in node do
			if not INSTANCE_ONLY[name] then
				merged[name] = value
			end
		end
		merged.type, merged.key = "INSTANCE", node.key
		-- Instance size drives its geometry unless Figma stored a derived one.
		if not node.fillGeometry then
			merged.fillGeometry = nil
		end
		if
			not node.strokeGeometry
			and node.size
			and symbol.size
			and (node.size.x ~= symbol.size.x or node.size.y ~= symbol.size.y)
		then
			merged.strokeGeometry = nil
		end
		local childOverrides = {}
		-- Outer overrides are appended last so they win over inner ones.
		readOverrides(node.symbolData and node.symbolData.symbolOverrides, childOverrides)
		readOverrides(node.derivedSymbolData, childOverrides)
		for _, entry in overrides do
			table.insert(childOverrides, entry)
		end
		local childAssignments = {}
		for _, assignment in node.componentPropAssignments or {} do
			if assignment.defID and assignment.value then
				childAssignments[FigParser.guidKey(assignment.defID)] = assignment.value
			end
		end
		return merged,
			if #symbol.children > 0 then symbol.children else node.children,
			{ overrides = childOverrides, assignments = childAssignments, depth = scope.depth + 1 }
	end

	-------------------------------------------------------------- appearance

	local function effectsOf(node)
		local result = { drop = {}, inner = {}, blur = 0, backdrop = 0 }
		for _, effect in node.effects or {} do
			if effect.visible ~= false then
				local kind = effect.type
				if kind == "DROP_SHADOW" then
					table.insert(result.drop, effect)
				elseif kind == "INNER_SHADOW" then
					table.insert(result.inner, effect)
				elseif kind == "FOREGROUND_BLUR" then
					result.blur = math.max(result.blur, effect.radius or 0)
				elseif kind == "BACKGROUND_BLUR" then
					result.backdrop = math.max(result.backdrop, effect.radius or 0)
				else
					noteUnsupported((UNSUPPORTED_EFFECTS[kind] or string.lower(kind or "unknown")) .. " effect")
				end
				result.any = true
			end
		end
		return result
	end

	local function reachOf(effects, scale: number): number
		local reach = effects.blur * 1.6
		for _, effect in effects.drop do
			local offset = effect.offset or { x = 0, y = 0 }
			reach = math.max(
				reach,
				(effect.radius or 0) * 1.6
					+ math.abs(effect.spread or 0)
					+ math.max(math.abs(offset.x), math.abs(offset.y))
			)
		end
		return math.ceil(reach * scale) + 2
	end

	local function expand(rect, amount: number)
		return { x = rect.x - amount, y = rect.y - amount, w = rect.w + amount * 2, h = rect.h + amount * 2 }
	end

	-- Draws fills and strokes. Returns the image and its fill coverage.
	local function drawPaints(node, m, clip)
		local size = node.size or { x = 1, y = 1 }
		local width, height = math.max(size.x, 1e-3), math.max(size.y, 1e-3)
		local inverse = FigPaint.invert(m)
		if not inverse then
			return nil, nil
		end
		local toUnit =
			FigPaint.multiply({ m00 = 1 / width, m01 = 0, m02 = 0, m10 = 0, m11 = 1 / height, m12 = 0 }, inverse)
		local fills, strokes = visiblePaints(node.fillPaints), visiblePaints(node.strokePaints)
		local isText = node.type == "TEXT"
		local regions = {}
		if isText then
			if node.derivedTextData then
				regions = textMasks(node, m, clip)
			end
		else
			local cutsStroke = #strokes > 0 and (node.strokeAlign == "INSIDE" or node.strokeAlign == "OUTSIDE")
			if #fills > 0 or node.vectorData or cutsStroke then
				regions = geometryMasks(node, node.fillGeometry, m, clip)
				if #regions == 0 and not node.fillGeometry and (BOX_TYPES[node.type] or node.type == "ELLIPSE") then
					local mask = boxMask(node, m, clip)
					if mask then
						regions = { { mask = mask } }
					end
				end
			end
		end

		local art, coverage
		local function paintRegion(mask, paints, outside: boolean?)
			for _, paint in paints do
				local layer = FigPaint.render(paint, mask, toUnit, width, height, images)
				if layer then
					local mode = paint.blendMode or "NORMAL"
					if mode ~= "NORMAL" and mode ~= "PASS_THROUGH" then
						-- A paint blends with the paints below it and the canvas.
						local backdrop = Raster.region(compositor.canvas, layer.x, layer.y, layer.w, layer.h)
						if art then
							Raster.over(backdrop, art)
						end
						Raster.bakeBlend(layer, backdrop, mode)
					end
					if not art then
						art = layer
					else
						local area = Raster.union(art, layer)
						if area.w ~= art.w or area.h ~= art.h then
							art = Raster.region(art, area.x, area.y, area.w, area.h)
						end
						if outside and mode == "NORMAL" then
							Raster.plus(art, layer)
						else
							Raster.over(art, layer)
						end
					end
				elseif paint.type ~= "IMAGE" then
					noteUnsupported("custom shader fill")
				end
			end
		end
		for _, region in regions do
			coverage = if coverage then Raster.unionMask(coverage, region.mask) else region.mask
			paintRegion(region.mask, if region.paints then visiblePaints(region.paints) else fills)
		end
		if #strokes > 0 then
			local strokeRegions = geometryMasks(node, node.strokeGeometry, m, clip)
			if #strokeRegions == 0 then
				local mask = boxStrokeMask(node, m, clip)
				if mask then
					paintRegion(mask, strokes)
				end
			end
			for _, region in strokeRegions do
				-- Aligned strokes are stored at double width, centered on the path;
				-- the half on the wrong side of the outline has to be cut away.
				local mask, outside = region.mask, false
				if coverage and node.strokeAlign == "OUTSIDE" then
					mask, outside = Raster.subtractMask(mask, coverage), #strokes == 1
				elseif coverage and node.strokeAlign == "INSIDE" then
					mask = Raster.multiplyMask(mask, coverage)
				end
				paintRegion(mask, strokes, outside)
			end
		end
		return art, coverage
	end

	local function shadowMask(shape, effect, scale: number, inner: boolean)
		local spread, sigma = (effect.spread or 0) * scale, (effect.radius or 0) * scale / 2
		local mask = shape
		if inner then
			local reach = math.ceil(
				sigma * 3
					+ math.abs(spread)
					+ math.max(
							math.abs(effect.offset and effect.offset.x or 0),
							math.abs(effect.offset and effect.offset.y or 0)
						)
						* scale
			) + 2
			mask = Raster.maskRegion(shape, shape.x - reach, shape.y - reach, shape.w + reach * 2, shape.h + reach * 2)
			for index = 0, buffer.len(mask.data) - 1 do
				buffer.writeu8(mask.data, index, 255 - buffer.readu8(mask.data, index))
			end
		end
		mask = Raster.softenMask(mask, spread, sigma)
		local offset = effect.offset or { x = 0, y = 0 }
		return {
			x = mask.x + math.round(offset.x * scale),
			y = mask.y + math.round(offset.y * scale),
			w = mask.w,
			h = mask.h,
			data = mask.data,
		}
	end

	-- Adds shadows and blurs around finished artwork.
	local function applyEffects(art, effects, scale: number, silhouette)
		local shape = Raster.alphaOf(silhouette or art)
		for index = #effects.inner, 1, -1 do
			local effect = effects.inner[index]
			local mask = Raster.multiplyMask(shape, shadowMask(shape, effect, scale, true))
			local color = effect.color or { r = 0, g = 0, b = 0, a = 0.25 }
			local layer = Raster.tint(mask, color, color.a or 1)
			local mode = effect.blendMode or "NORMAL"
			if mode ~= "NORMAL" and mode ~= "PASS_THROUGH" then
				Raster.bakeBlend(layer, art, mode)
			end
			-- Keep the silhouette's own alpha: shadows only recolor it.
			local alpha = Raster.alphaOf(art)
			Raster.over(art, layer)
			for pixel = 0, art.w * art.h - 1 do
				buffer.writeu8(
					art.data,
					pixel * 4 + 3,
					math.max(buffer.readu8(alpha.data, pixel), buffer.readu8(mask.data, pixel) * (color.a or 1) // 1)
				)
			end
		end
		if #effects.drop > 0 then
			local reach = reachOf(effects, scale)
			local under = Raster.image(art.x - reach, art.y - reach, art.w + reach * 2, art.h + reach * 2)
			for _, effect in effects.drop do
				local mask = shadowMask(shape, effect, scale, false)
				local color = effect.color or { r = 0, g = 0, b = 0, a = 0.25 }
				local layer = Raster.tint(mask, color, color.a or 1)
				if effect.showShadowBehindNode == false then
					-- Figma hides shadows beneath translucent parts of the node.
					local inverted = Raster.maskRegion(shape, layer.x, layer.y, layer.w, layer.h)
					for index = 0, buffer.len(inverted.data) - 1 do
						local alpha = buffer.readu8(inverted.data, index)
						buffer.writeu8(inverted.data, index, if alpha >= 250 then 255 else 255 - alpha)
					end
					Raster.applyMask(layer, inverted)
				end
				local mode = effect.blendMode or "NORMAL"
				if mode ~= "NORMAL" and mode ~= "PASS_THROUGH" then
					Raster.bakeBlend(layer, compositor.canvas, mode)
				end
				Raster.over(under, layer)
			end
			if silhouette then
				return under
			end
			Raster.over(under, art)
			art = under
		end
		if effects.blur > 0 then
			art = Raster.blurImage(art, effects.blur * scale / 2)
		end
		return art
	end

	--------------------------------------------------------- native objects

	local function isUpright(m): boolean
		return math.abs(m.m01) < 1e-3 and math.abs(m.m10) < 1e-3 and m.m00 > 0 and m.m11 > 0
	end

	local function nativeStroke(node, strokes, scale: number)
		if #strokes == 0 or (node.strokeWeight or 0) <= 0 then
			return nil, true
		end
		local paint = strokes[1]
		if
			#strokes > 1
			or paint.type ~= "SOLID"
			or (paint.blendMode or "NORMAL") ~= "NORMAL"
			or (node.dashPattern and #node.dashPattern > 0)
		then
			return nil, false
		end
		return {
			color = paint.color,
			opacity = (paint.opacity or 1) * (paint.color.a or 1) * (node.opacity or 1),
			thickness = node.strokeWeight * scale,
			position = node.strokeAlign or "CENTER",
			miter = node.strokeJoin == "MITER",
		},
			true
	end

	-- A vertical or horizontal linear gradient converted to edge-to-edge stops.
	local function nativeGradient(paint)
		local t = paint.transform or IDENTITY
		local along, start
		local rotation
		if math.abs(t.m01) < 1e-3 and math.abs(t.m00) > 1e-3 then
			along, start, rotation = t.m00, t.m02, 0
		elseif math.abs(t.m00) < 1e-3 and math.abs(t.m01) > 1e-3 then
			along, start, rotation = t.m01, t.m02, 90
		else
			return nil
		end
		local lookup = FigPaint.gradientLookup(paint)
		if not lookup then
			return nil
		end
		local positions = { 0, 1 }
		for _, stop in paint.stops do
			local position = (stop.position - start) / along
			if position > 0.002 and position < 0.998 then
				table.insert(positions, position)
			end
		end
		if #positions > 18 then
			return nil
		end
		table.sort(positions)
		local stops = {}
		for _, position in positions do
			local at = math.clamp(math.floor((start + along * position) * 255 + 0.5), 0, 255) * 4
			local previous = stops[#stops]
			if not previous or position - previous.position > 0.002 then
				table.insert(stops, {
					position = position,
					r = buffer.readu8(lookup, at) / 255,
					g = buffer.readu8(lookup, at + 1) / 255,
					b = buffer.readu8(lookup, at + 2) / 255,
					a = buffer.readu8(lookup, at + 3) / 255 * (paint.opacity or 1),
				})
			end
		end
		return { rotation = rotation, stops = stops }
	end

	local function isPlain(node, effects): boolean
		local mode = node.blendMode or "PASS_THROUGH"
		return not effects.any and (mode == "NORMAL" or mode == "PASS_THROUGH") and not compositor:hasGroupBlend()
	end

	local function shapeProperties(node, m, effects, scale: number)
		local size = node.size
		local isCircle = node.type == "ELLIPSE"
		if not size or not isUpright(m) or not isPlain(node, effects) or not (BOX_TYPES[node.type] or isCircle) then
			return nil
		end
		if isCircle then
			local arc = node.arcData
			if
				math.abs(size.x - size.y) > 0.05
				or (
					arc
					and (
						(arc.innerRadius or 0) > 0
						or math.abs(math.abs((arc.endingAngle or 0) - (arc.startingAngle or 0)) - 2 * math.pi)
							> 0.01
					)
				)
			then
				return nil
			end
		end
		local fills, strokes = visiblePaints(node.fillPaints), visiblePaints(node.strokePaints)
		if #fills > 1 or (#fills == 0 and #strokes == 0) or (node.cornerSmoothing or 0) > 0 then
			return nil
		end
		local radii = cornerRadii(node)
		if radii[1] ~= radii[2] or radii[1] ~= radii[3] or radii[1] ~= radii[4] then
			return nil
		end
		local top, bottom = node.borderTopWeight, node.borderBottomWeight
		if
			#strokes > 0
			and top
			and (top ~= bottom or top ~= node.borderLeftWeight or top ~= node.borderRightWeight)
		then
			return nil
		end
		local stroke, supported = nativeStroke(node, strokes, scale)
		if not supported then
			return nil
		end
		local color, opacity, gradient = nil, 0, nil
		local fill = fills[1]
		if fill then
			if (fill.blendMode or "NORMAL") ~= "NORMAL" then
				return nil
			end
			if fill.type == "SOLID" then
				color, opacity = fill.color, (fill.opacity or 1) * (fill.color.a or 1)
			elseif fill.type == "GRADIENT_LINEAR" then
				gradient = nativeGradient(fill)
				if not gradient then
					return nil
				end
				color, opacity = { r = 1, g = 1, b = 1 }, 1
			else
				return nil
			end
		end
		local rect = { x = m.m02, y = m.m12, w = size.x * m.m00, h = size.y * m.m11 }
		local spill = if stroke and stroke.position ~= "INSIDE" then stroke.thickness else 0
		if not compositor:isUnmasked(expand(rect, spill)) then
			return nil
		end
		return {
			left = rect.x,
			top = rect.y,
			width = rect.w,
			height = rect.h,
			radius = if isCircle then rect.w / 2 else math.min(radii[1] * scale, rect.w / 2, rect.h / 2),
			color = color,
			opacity = opacity * (node.opacity or 1),
			gradient = gradient,
			stroke = stroke,
		}
	end

	local function textProperties(node, m, effects, art, scale: number)
		local font = node.fontName and Fonts.match(node.fontName.family, node.fontName.style)
		if not font then
			if node.fontName then
				missingFonts[(node.fontName.family or "?") .. " " .. (node.fontName.style or "")] = true
			end
			return nil
		end
		local derived = node.derivedTextData
		local fills, strokes = visiblePaints(node.fillPaints), visiblePaints(node.strokePaints)
		local spacing = node.letterSpacing and node.letterSpacing.value or 0
		if
			not derived
			or not art
			or not isUpright(m)
			or not isPlain(node, effects)
			or math.abs(m.m00 - m.m11) > 1e-3
			or #fills ~= 1
			or fills[1].type ~= "SOLID"
			or (fills[1].blendMode or "NORMAL") ~= "NORMAL"
			or math.abs(spacing) > 0.01
			or (node.textData.styleOverrideTable and #node.textData.styleOverrideTable > 0 and node.textData.characterStyleIDs and #node.textData.characterStyleIDs > 0)
			or (derived.decorations and #derived.decorations > 0)
		then
			return nil
		end
		local stroke, supported = nativeStroke(node, strokes, scale)
		if not supported or (stroke and stroke.position ~= "OUTSIDE") then
			return nil
		end
		local baselines = derived.baselines or {}
		if #baselines == 0 or not compositor:isUnmasked(art) then
			return nil
		end
		local text = node.textData.characters or ""
		if node.textCase == "UPPER" then
			text = string.upper(text)
		elseif node.textCase == "LOWER" then
			text = string.lower(text)
		elseif node.textCase and node.textCase ~= "ORIGINAL" then
			return nil
		end
		if #baselines > 1 then
			-- Reproduce Figma's own line breaks instead of re-wrapping.
			if utf8.len(text) ~= #text then
				return nil
			end
			local lines = {}
			for index, line in baselines do
				local slice = string.sub(text, (line.firstCharacter or 0) + 1, line.endCharacter or #text)
				lines[index] = string.gsub(slice, "%s+$", "")
			end
			text = table.concat(lines, "\n")
		end
		local size = node.fontSize * scale
		local natural = (font.ascent + font.descent) * size
		local first = baselines[1]
		local pitch = if #baselines > 1 then (baselines[2].position.y - first.position.y) * scale else natural
		-- Roblox caps scaled text at 100 pixels, which must still hold on a
		-- 1440p display, and line spacing between 1x and 3x.
		if natural > 75 or pitch / natural < 1 or pitch / natural > 3 then
			return nil
		end
		return {
			text = text,
			font = font,
			color = fills[1].color,
			opacity = (fills[1].opacity or 1) * (fills[1].color.a or 1) * (node.opacity or 1),
			stroke = stroke,
			alignX = node.textAlignHorizontal or "LEFT",
			lines = #baselines,
			lineHeight = pitch / natural,
			left = art.x,
			width = art.w,
			top = m.m12 + first.position.y * m.m11 - font.ascent * size,
			height = natural + pitch * (#baselines - 1),
		}
	end

	------------------------------------------------------------- traversal

	local convert

	-- Conservative canvas-space extent, used to size scratch canvases.
	local function extentOf(node, m, scope, depth: number)
		local resolved, children, childScope = resolve(node, scope)
		if resolved.visible == false then
			return nil
		end
		local matrix = FigPaint.multiply(m, resolved.transform or IDENTITY)
		local size = resolved.size or { x = 0, y = 0 }
		local rect
		if size.x > 0 or size.y > 0 then
			local points = transformPoints({ 0, 0, size.x, 0, size.x, size.y, 0, size.y }, matrix)
			local x0, x1 =
				math.min(points[1], points[3], points[5], points[7]),
				math.max(points[1], points[3], points[5], points[7])
			local y0, y1 =
				math.min(points[2], points[4], points[6], points[8]),
				math.max(points[2], points[4], points[6], points[8])
			rect = {
				x = math.floor(x0),
				y = math.floor(y0),
				w = math.ceil(x1) - math.floor(x0),
				h = math.ceil(y1) - math.floor(y0),
			}
		end
		if depth < 40 then
			for _, child in children do
				rect = Raster.union(rect, extentOf(child, matrix, childScope, depth + 1))
			end
		end
		if rect then
			local scale = math.sqrt(math.abs(matrix.m00 * matrix.m11 - matrix.m01 * matrix.m10))
			local reach = reachOf(effectsOf(resolved), scale)
			rect = expand(rect, reach + math.ceil((resolved.strokeWeight or 0) * scale * 1.5))
		end
		return rect
	end

	local function convertChildren(children, m, scope)
		local nodes = {}
		local masked = false
		for _, child in children do
			if child.mask and child.visible ~= false then
				if masked then
					compositor:popMask()
					masked = false
				end
				local extent = extentOf(child, m, scope, 0)
				local area = extent and Raster.intersect(extent, compositor.bounds)
				local coverage = Raster.mask(0, 0, 0, 0)
				if area then
					-- Render the mask on its own, away from surrounding masks.
					local saved = compositor
					compositor = Compositor.new(1, 1)
					compositor.bounds = area
					compositor.canvas = Raster.image(area.x, area.y, area.w, area.h)
					local unmasked = table.clone(child)
					unmasked.mask = false
					convert(unmasked, m, scope)
					coverage = if child.maskType == "LUMINANCE"
						then Raster.luminanceOf(compositor.canvas)
						else Raster.alphaOf(compositor.canvas)
					compositor = saved
				end
				compositor:pushMask(coverage)
				masked = true
			else
				local node = convert(child, m, scope)
				if node then
					table.insert(nodes, node)
				end
			end
		end
		if masked then
			compositor:popMask()
		end
		return nodes
	end

	function convert(source, parentMatrix, scope)
		Yield.check()
		processed += 1
		if options.progress then
			options.progress("Rendering " .. (source.name or "layer"), math.min(processed, total), total)
		end
		local node, children, childScope = resolve(source, scope)
		if node.visible == false or (node.opacity or 1) <= 0 then
			return nil
		end
		local m = FigPaint.multiply(parentMatrix, node.transform or IDENTITY)
		local scale = math.sqrt(math.abs(m.m00 * m.m11 - m.m01 * m.m10))
		if scale <= 0 then
			return nil
		end
		local effects = effectsOf(node)
		local mode = node.blendMode or "PASS_THROUGH"
		local opacity = node.opacity or 1
		local hasChildren = #children > 0 and (CONTAINERS[node.type] or node.type ~= "BOOLEAN_OPERATION")
		local result = {
			name = node.name or node.type,
			sourceId = source.key,
			figmaType = node.type,
			visible = true,
			blendMode = mode,
			kind = if hasChildren or CONTAINERS[node.type] then "GROUP" else "IMAGE",
			children = {},
			originalText = node.textData and node.textData.characters,
			originalFont = node.type == "TEXT"
					and node.fontName
					and (node.fontName.family .. " " .. (node.fontName.style or ""))
				or nil,
		}
		if node.size and isUpright(m) and result.kind == "GROUP" then
			result.bounds = { x = m.m02, y = m.m12, w = node.size.x * m.m00, h = node.size.y * m.m11 }
		end
		-- Everything outside this area can never become visible.
		local clip = expand(compositor.bounds, reachOf(effects, scale))

		if not hasChildren then
			local art = drawPaints(node, m, clip)
			if not art then
				if node.type == "TEXT" and not node.derivedTextData and node.textData then
					noteUnsupported("text without layout data")
				end
				return if result.kind == "GROUP" then result else nil
			end
			local shape = shapeProperties(node, m, effects, scale)
			local text = if node.type == "TEXT" and options.editableText ~= false
				then textProperties(node, m, effects, art, scale)
				else nil
			if effects.backdrop > 0 then
				local coverage = Raster.alphaOf(art)
				local frosted = Raster.blurImage(
					Raster.region(compositor.canvas, art.x, art.y, art.w, art.h),
					effects.backdrop * scale / 2
				)
				frosted = Raster.region(frosted, art.x, art.y, art.w, art.h)
				for index = 0, buffer.len(coverage.data) - 1 do
					buffer.writeu8(coverage.data, index, if buffer.readu8(coverage.data, index) > 0 then 255 else 0)
				end
				Raster.applyMask(frosted, coverage)
				Raster.over(frosted, art)
				art = frosted
			end
			if effects.any then
				art = applyEffects(art, effects, scale)
			end
			Raster.scaleAlpha(art, opacity)
			local drawn = compositor:draw(art, if mode == "PASS_THROUGH" then "NORMAL" else mode)
			if not drawn then
				return nil
			end
			if text then
				result.kind, result.text = "TEXT", text
			elseif shape then
				result.shape = shape
				if result.kind == "IMAGE" then
					result.kind = "SHAPE"
				end
			else
				result.art = drawn
			end
			return result
		end

		-- Containers -----------------------------------------------------------
		local isGroup = node.resizeToFit == true or node.type == "GROUP"
		local clips = not isGroup and node.frameMaskDisabled ~= true and node.type ~= "SECTION"
		local hasFill = #visiblePaints(node.fillPaints) > 0
		-- An opaque background already defines the silhouette that casts shadows.
		local combinedShadow = (#effects.drop > 0 or #effects.inner > 0) and not hasFill
		local isolated = opacity < 1 or mode ~= "PASS_THROUGH" or effects.blur > 0 or combinedShadow
		local extent
		if isolated then
			extent = extentOf(source, parentMatrix, scope, 0)
			compositor:pushGroup(
				if mode == "PASS_THROUGH" then "NORMAL" else mode,
				opacity,
				false,
				extent or { x = 0, y = 0, w = 0, h = 0 }
			)
			result.groupOpacity = if opacity < 1 then opacity else nil
		end

		local own = table.clone(node)
		own.opacity = 1
		if hasFill or #visiblePaints(node.strokePaints) > 0 then
			local ownEffects = if combinedShadow
				then { drop = {}, inner = {}, blur = 0, backdrop = effects.backdrop }
				else table.clone(effects)
			ownEffects.blur = 0
			ownEffects.any = #ownEffects.drop > 0 or #ownEffects.inner > 0
			own.blendMode = nil
			local shape = shapeProperties(own, m, ownEffects, scale)
			local art = drawPaints(own, m, clip)
			if art then
				if effects.backdrop > 0 then
					noteUnsupported("background blur on a container")
				end
				if ownEffects.any then
					art = applyEffects(art, ownEffects, scale)
				end
				local drawn = compositor:draw(art, "NORMAL")
				if shape and effects.blur == 0 then
					result.shape = shape
				else
					result.art = drawn
				end
			end
		end

		local clipMask
		if clips and node.size then
			clipMask = boxMask(node, m, compositor.bounds)
			compositor:pushMask(clipMask or Raster.mask(0, 0, 0, 0))
		end
		result.children = convertChildren(children, m, childScope)
		if clips and node.size then
			compositor:popMask()
		end

		if isolated then
			if effects.blur > 0 or combinedShadow then
				local group = compositor.groups[#compositor.groups]
				local merged = Raster.trim(compositor:popGroup(false))
				local blendMode = if mode == "PASS_THROUGH" then "NORMAL" else mode
				if merged and effects.blur > 0 then
					-- A blurred group only exists as a single picture.
					local flattened = Raster.region(merged, merged.x, merged.y, merged.w, merged.h)
					flattened = applyEffects(flattened, effects, scale)
					Raster.scaleAlpha(flattened, opacity)
					result.art = compositor:draw(flattened, blendMode)
					result.children, result.shape, result.groupOpacity = {}, nil, nil
				elseif merged then
					local shadow = applyEffects(
						Raster.region(merged, merged.x, merged.y, merged.w, merged.h),
						{ drop = effects.drop, inner = {}, blur = 0 },
						scale,
						merged
					)
					if #effects.drop > 0 then
						local drawn = Raster.region(shadow, shadow.x, shadow.y, shadow.w, shadow.h)
						Raster.scaleAlpha(drawn, opacity)
						local visible = compositor:draw(drawn, "NORMAL")
						if visible and result.groupOpacity then
							-- The CanvasGroup applies the opacity a second time.
							visible = Raster.region(visible, visible.x, visible.y, visible.w, visible.h)
							Raster.scaleAlpha(visible, 1)
							for offset = 3, buffer.len(visible.data) - 1, 4 do
								buffer.writeu8(
									visible.data,
									offset,
									math.min(255, buffer.readu8(visible.data, offset) / opacity // 1)
								)
							end
						end
						result.art = visible
					end
					if #effects.inner > 0 then
						noteUnsupported("inner shadow on a group")
					end
					local copy = Raster.region(merged, merged.x, merged.y, merged.w, merged.h)
					Raster.bakeBlend(copy, compositor.canvas, group.mode)
					Raster.over(compositor.canvas, copy, opacity)
				end
			else
				compositor:popGroup(true)
			end
		end
		return result
	end

	---------------------------------------------------------------- screen

	local base = { overrides = {}, assignments = {}, depth = 0 }
	local origin
	if screen.frame then
		local size = screen.frame.size
		origin = { x = 0, y = 0, w = size.x, h = size.y }
	else
		for _, node in screen.roots do
			origin = Raster.union(origin, extentOf(node, IDENTITY, base, 0))
		end
	end
	if not origin or origin.w < 1 or origin.h < 1 then
		error(string.format("'%s' has no visible content.", screen.name))
	end
	-- Small components are drawn larger so they stay crisp on big screens.
	local longest = math.max(origin.w, origin.h)
	local scale = math.clamp(1920 / longest, 1, 2)
	if longest * scale > 4096 then
		scale = 4096 / longest
	end
	local width, height = math.max(1, math.ceil(origin.w * scale)), math.max(1, math.ceil(origin.h * scale))
	compositor = Compositor.new(width, height)
	local view = { m00 = scale, m01 = 0, m02 = -origin.x * scale, m10 = 0, m11 = scale, m12 = -origin.y * scale }

	local children
	if screen.frame then
		-- The frame's position on the Figma page is irrelevant to the screen.
		local root = table.clone(screen.frame)
		root.transform, root.visible = IDENTITY, true
		local node = convert(root, view, base)
		children = {}
		if node then
			if (node.art or node.shape) and not node.groupOpacity then
				local background = { name = "Background", visible = true, children = {}, blendMode = "NORMAL" }
				background.art, background.shape = node.art, node.shape
				background.kind = if node.shape then "SHAPE" else "IMAGE"
				table.insert(children, background)
			end
			if node.groupOpacity then
				children = { node }
			else
				for _, child in node.children do
					table.insert(children, child)
				end
			end
		end
	else
		children = convertChildren(screen.roots, view, base)
	end

	local function describe(values)
		local parts = {}
		for name, count in values do
			table.insert(
				parts,
				if type(count) == "number" and count > 1 then string.format("%s (%d)", name, count) else name
			)
		end
		table.sort(parts)
		return table.concat(parts, ", ")
	end
	if next(missingFonts) then
		table.insert(warnings, "Text drawn as images because Roblox does not include: " .. describe(missingFonts))
	end
	if next(unsupported) then
		table.insert(warnings, "Not reproduced: " .. describe(unsupported))
	end
	if next(images.failures) then
		table.insert(warnings, "Images that could not be decoded: " .. describe(images.failures))
	end
	return {
		name = screen.name,
		width = width,
		height = height,
		scale = scale,
		children = children,
		layerCount = processed,
		warnings = warnings,
		preview = compositor.canvas,
	}
end

return FigScene
