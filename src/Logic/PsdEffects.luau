--!native
--!optimize 2
-- Renders Photoshop layer styles from their stored settings.
local Raster = require(script.Parent.Raster)

local PsdEffects = {}

local readu8, writeu8 = buffer.readu8, buffer.writeu8
local floor, min, max = math.floor, math.min, math.max

local MODES = {
	Nrml = "NORMAL",
	Dslv = "NORMAL",
	Drkn = "DARKEN",
	Mltp = "MULTIPLY",
	CBrn = "COLOR_BURN",
	linearBurn = "LINEAR_BURN",
	darkerColor = "DARKER_COLOR",
	Lghn = "LIGHTEN",
	Scrn = "SCREEN",
	CDdg = "COLOR_DODGE",
	linearDodge = "LINEAR_DODGE",
	lighterColor = "LIGHTER_COLOR",
	Ovrl = "OVERLAY",
	SftL = "SOFT_LIGHT",
	HrdL = "HARD_LIGHT",
	vividLight = "VIVID_LIGHT",
	linearLight = "LINEAR_LIGHT",
	pinLight = "PIN_LIGHT",
	hardMix = "HARD_MIX",
	Dfrn = "DIFFERENCE",
	Xclu = "EXCLUSION",
	blendSubtraction = "SUBTRACT",
	blendDivide = "DIVIDE",
	["H   "] = "HUE",
	Strt = "SATURATION",
	["Clr "] = "COLOR",
	Lmns = "LUMINOSITY",
}

function PsdEffects.color(source)
	if not source then
		return { r = 0, g = 0, b = 0 }
	end
	if source["Rd  "] then
		return { r = source["Rd  "] / 255, g = source["Grn "] / 255, b = source["Bl  "] / 255 }
	elseif source["Gry "] then
		local value = 1 - source["Gry "] / 100
		return { r = value, g = value, b = value }
	elseif source["H   "] then
		local h, s, v = source["H   "] / 60, source.Strt / 100, source.Brgh / 100
		local function channel(n: number): number
			local k = (n + h) % 6
			return v - v * s * max(0, min(k, 4 - k, 1))
		end
		return { r = channel(5), g = channel(3), b = channel(1) }
	elseif source["Cyn "] then
		local k = 1 - source["Blck"] / 100
		return {
			r = (1 - source["Cyn "] / 100) * k,
			g = (1 - source["Mgnt"] / 100) * k,
			b = (1 - source["Ylw "] / 100) * k,
		}
	end
	return { r = 0, g = 0, b = 0 }
end

-- Collects enabled effects from both single ("FrFX") and stacked
-- ("frameFXMulti") storage.
function PsdEffects.collect(descriptor)
	local result = {}
	if not descriptor or descriptor.masterFXSwitch == false then
		return result
	end
	local function add(name: string, single: string, multi: string?)
		local found = {}
		local stacked = multi and descriptor[multi]
		if stacked then
			for _, effect in stacked do
				if effect.enab then
					table.insert(found, effect)
				end
			end
		elseif descriptor[single] and descriptor[single].enab then
			table.insert(found, descriptor[single])
		end
		if #found > 0 then
			result[name] = found
		end
	end
	add("stroke", "FrFX", "frameFXMulti")
	add("dropShadow", "DrSh", "dropShadowMulti")
	add("innerShadow", "IrSh", "innerShadowMulti")
	add("outerGlow", "OrGl")
	add("innerGlow", "IrGl")
	add("bevel", "ebbl")
	add("satin", "ChFX")
	add("colorOverlay", "SoFi", "solidFillMulti")
	add("gradientOverlay", "GrFl", "gradientFillMulti")
	add("patternOverlay", "patternFill")
	return result
end

local function sampleStops(stops, position: number, key: string): number
	local previous = stops[1]
	if position <= previous.at then
		return previous[key]
	end
	for index = 2, #stops do
		local stop = stops[index]
		if position <= stop.at then
			local t = (position - previous.at) / max(1e-6, stop.at - previous.at)
			local middle = stop.middle
			t = if t < middle then 0.5 * t / middle else 0.5 + 0.5 * (t - middle) / max(1e-6, 1 - middle)
			return previous[key] + (stop[key] - previous[key]) * t
		end
		previous = stop
	end
	return previous[key]
end

-- 256-entry RGBA lookup for a Photoshop gradient.
function PsdEffects.gradientStops(gradient, reverse: boolean?)
	local colors, alphas = {}, {}
	for _, stop in gradient.Clrs or {} do
		local color = PsdEffects.color(stop["Clr "])
		table.insert(colors, {
			at = stop.Lctn / 4096,
			middle = math.clamp((stop.Mdpn or 50) / 100, 0.01, 0.99),
			r = color.r,
			g = color.g,
			b = color.b,
		})
	end
	for _, stop in gradient.Trns or {} do
		table.insert(alphas, {
			at = stop.Lctn / 4096,
			middle = math.clamp((stop.Mdpn or 50) / 100, 0.01, 0.99),
			a = stop.Opct / 100,
		})
	end
	if #colors == 0 then
		return nil
	end
	if #alphas == 0 then
		alphas[1] = { at = 0, middle = 0.5, a = 1 }
	end
	local function byPosition(a, b)
		return a.at < b.at
	end
	table.sort(colors, byPosition)
	table.sort(alphas, byPosition)
	local lookup = buffer.create(1024)
	for index = 0, 255 do
		local t = index / 255
		if reverse then
			t = 1 - t
		end
		writeu8(lookup, index * 4, floor(sampleStops(colors, t, "r") * 255 + 0.5))
		writeu8(lookup, index * 4 + 1, floor(sampleStops(colors, t, "g") * 255 + 0.5))
		writeu8(lookup, index * 4 + 2, floor(sampleStops(colors, t, "b") * 255 + 0.5))
		writeu8(lookup, index * 4 + 3, floor(sampleStops(alphas, t, "a") * 255 + 0.5))
	end
	return lookup, colors, alphas
end

-- Fills `bounds` with a gradient aligned to `shape`.
function PsdEffects.gradientImage(effect, bounds, shape)
	local lookup = effect.Grad and PsdEffects.gradientStops(effect.Grad, effect.Rvrs)
	if not lookup then
		return nil
	end
	local image = Raster.image(bounds.x, bounds.y, bounds.w, bounds.h)
	local data: buffer = image.data
	local angle = math.rad(effect.Angl or 90)
	local cosine, sine = math.cos(angle), math.sin(angle)
	local scale = max(0.01, (effect["Scl "] or 100) / 100)
	local offset = effect.Ofst or {}
	local cx = shape.x + shape.w * (0.5 + (offset.Hrzn or 0) / 100)
	local cy = shape.y + shape.h * (0.5 + (offset.Vrtc or 0) / 100)
	-- The gradient line is clipped by the box edge it leaves through.
	local reach = 1e9
	if math.abs(cosine) > 1e-6 then
		reach = min(reach, shape.w / math.abs(cosine))
	end
	if math.abs(sine) > 1e-6 then
		reach = min(reach, shape.h / math.abs(sine))
	end
	local length = max(1, reach * scale)
	local kind = effect.Type or "Lnr "
	for y = 0, image.h - 1 do
		local dy = bounds.y + y + 0.5 - cy
		for x = 0, image.w - 1 do
			local dx = bounds.x + x + 0.5 - cx
			local along, across = (dx * cosine - dy * sine) / length, (dx * sine + dy * cosine) / length
			local t
			if kind == "Rdl " then
				t = math.sqrt(along * along + across * across) * 2
			elseif kind == "Angl" then
				t = (math.atan2(-across, along) / (2 * math.pi)) % 1
			elseif kind == "Rflc" then
				t = math.abs(along) * 2
			elseif kind == "Dmnd" then
				t = (math.abs(along) + math.abs(across)) * 2
			else
				t = along + 0.5
			end
			buffer.copy(data, (y * image.w + x) * 4, lookup, floor(min(1, max(0, t)) * 255 + 0.5) * 4, 4)
		end
	end
	return image
end

local function modeOf(effect): string
	return MODES[effect["Md  "]] or "NORMAL"
end

local function opacityOf(effect): number
	return (effect.Opct or 100) / 100
end

-- Paints inside the layer's own silhouette: alpha never spills over the edge.
-- `strength` is a mask relative to the shape (nil = everywhere).
local function paintInside(art, shape, paint, strength, opacity: number, mode: string)
	local source = Raster.region(paint, art.x, art.y, art.w, art.h)
	if mode ~= "NORMAL" then
		Raster.bakeBlend(source, art, mode)
	end
	local coverage = Raster.maskRegion(shape, art.x, art.y, art.w, art.h)
	local local_ = strength and Raster.maskRegion(strength, art.x, art.y, art.w, art.h)
	local data: buffer, sourceData: buffer, shapeData: buffer = art.data, source.data, coverage.data
	for index = 0, art.w * art.h - 1 do
		local a = readu8(shapeData, index)
		if a > 0 then
			local o = index * 4
			local m = readu8(sourceData, o + 3) / 255 * opacity
			if local_ then
				m *= readu8(local_.data, index) / 255
			end
			if m > 0 then
				local relative = min(1, readu8(data, o + 3) / a)
				local out = relative + (1 - relative) * m
				local mix = m / out
				for c = 0, 2 do
					local value = readu8(data, o + c)
					writeu8(data, o + c, floor(value + (readu8(sourceData, o + c) - value) * mix + 0.5))
				end
				writeu8(data, o + 3, floor(out * a + 0.5))
			end
		end
	end
end

local function solid(bounds, color)
	local image = Raster.image(bounds.x, bounds.y, bounds.w, bounds.h)
	local value = floor(color.r * 255 + 0.5) + floor(color.g * 255 + 0.5) * 256 + floor(color.b * 255 + 0.5) * 65536
	for offset = 0, buffer.len(image.data) - 4, 4 do
		buffer.writeu32(image.data, offset, value + 4278190080)
	end
	return image
end

local function paintFor(effect, bounds, shape)
	if effect.Grad and effect.PntT ~= "SClr" then
		return PsdEffects.gradientImage(effect, bounds, shape)
	end
	return solid(bounds, PsdEffects.color(effect["Clr "]))
end

local function invert(mask)
	local result = Raster.mask(mask.x, mask.y, mask.w, mask.h)
	for index = 0, mask.w * mask.h - 1 do
		writeu8(result.data, index, 255 - readu8(mask.data, index))
	end
	return result
end

local function lightOffset(effect, globalAngle: number): (number, number)
	local angle = math.rad(if effect.uglg then globalAngle else effect.lagl or 120)
	local distance = effect.Dstn or 0
	return -math.cos(angle) * distance, math.sin(angle) * distance
end

-- Expands by the spread/choke share of the size and blurs by the remainder.
local function soften(mask, size: number, spread: number)
	local solidPart = size * spread / 100
	return Raster.softenMask(mask, solidPart, (size - solidPart) / 2.6)
end

-- "Range" sets which part of the falloff reaches full strength.
local function applyRange(mask, range: number?)
	local gain = 100 / math.clamp(range or 50, 1, 100)
	if gain > 1.001 then
		for index = 0, mask.w * mask.h - 1 do
			writeu8(mask.data, index, min(255, floor(readu8(mask.data, index) * gain + 0.5)))
		end
	end
	return mask
end

-- effects: result of collect(); fill: layer image; returns the styled image.
function PsdEffects.render(fill, effects, fillOpacity: number, globalAngle: number, backdrop)
	local pad = 0
	for _, effect in effects.stroke or {} do
		pad = max(pad, (effect["Sz  "] or 0) + 2)
	end
	for _, name in { "dropShadow", "outerGlow" } do
		for _, effect in effects[name] or {} do
			pad = max(pad, (effect.blur or 0) * 1.5 + (effect.Dstn or 0) + 3)
		end
	end
	pad = math.ceil(pad)
	local shape = Raster.alphaOf(Raster.region(fill, fill.x - pad, fill.y - pad, fill.w + pad * 2, fill.h + pad * 2))
	local art = Raster.region(fill, shape.x, shape.y, shape.w, shape.h)
	local alignment = Raster.trim(fill) or fill
	Raster.scaleAlpha(art, fillOpacity)

	-- Inside effects, bottom to top.
	for _, name in { "gradientOverlay", "colorOverlay" } do
		local list = effects[name] or {}
		for index = #list, 1, -1 do
			local effect = list[index]
			local paint = if name == "colorOverlay"
				then solid(art, PsdEffects.color(effect["Clr "]))
				else PsdEffects.gradientImage(effect, art, alignment)
			if paint then
				paintInside(art, shape, paint, nil, opacityOf(effect), modeOf(effect))
			end
		end
	end
	for _, effect in effects.innerGlow or {} do
		local glow = applyRange(soften(invert(shape), effect.blur or 0, effect.Ckmt or 0), effect.Inpr)
		if effect.glwS == "SrcC" then
			glow = invert(glow)
		end
		paintInside(art, shape, paintFor(effect, art, alignment), glow, opacityOf(effect), modeOf(effect))
	end
	local innerShadows = effects.innerShadow or {}
	for index = #innerShadows, 1, -1 do
		local effect = innerShadows[index]
		local dx, dy = lightOffset(effect, globalAngle)
		-- Pad so the area outside the layer still casts inwards after shifting.
		local reach = math.ceil((effect.blur or 0) * 1.5 + (effect.Dstn or 0)) + 2
		local padded =
			Raster.maskRegion(shape, shape.x - reach, shape.y - reach, shape.w + reach * 2, shape.h + reach * 2)
		local shadow = soften(invert(padded), effect.blur or 0, effect.Ckmt or 0)
		shadow.x += floor(dx + 0.5)
		shadow.y += floor(dy + 0.5)
		paintInside(art, shape, solid(art, PsdEffects.color(effect["Clr "])), shadow, opacityOf(effect), modeOf(effect))
	end
	for _, effect in effects.bevel or {} do
		-- Emboss shading from the slope of a softened silhouette.
		local size = max(1, effect.blur or 5)
		local height = Raster.maskRegion(Raster.blurMask(shape, size / 2), art.x, art.y, art.w, art.h)
		local angle = math.rad(if effect.uglg then globalAngle else effect.lagl or 120)
		local lx, ly = math.cos(angle), -math.sin(angle)
		if effect.bvlD == "Out " then
			lx, ly = -lx, -ly
		end
		local light, dark = Raster.mask(art.x, art.y, art.w, art.h), Raster.mask(art.x, art.y, art.w, art.h)
		local strength = size * 1.6 * (effect.srgR or 100) / 100
		local w = art.w
		for y = 1, art.h - 2 do
			for x = 1, w - 2 do
				local index = y * w + x
				local gx = readu8(height.data, index + 1) - readu8(height.data, index - 1)
				local gy = readu8(height.data, index + w) - readu8(height.data, index - w)
				local shade = -(gx * lx + gy * ly) * strength / 2
				if shade > 0 then
					writeu8(light.data, index, min(255, floor(shade)))
				elseif shade < 0 then
					writeu8(dark.data, index, min(255, floor(-shade)))
				end
			end
		end
		paintInside(
			art,
			shape,
			solid(art, PsdEffects.color(effect.sdwC)),
			dark,
			(effect.sdwO or 75) / 100,
			MODES[effect.sdwM] or "MULTIPLY"
		)
		paintInside(
			art,
			shape,
			solid(art, PsdEffects.color(effect.hglC)),
			light,
			(effect.hglO or 75) / 100,
			MODES[effect.hglM] or "SCREEN"
		)
	end

	local strokes = effects.stroke or {}
	for index = #strokes, 1, -1 do
		local effect = strokes[index]
		local size = effect["Sz  "] or 1
		local style = effect.Styl
		local outer = if style == "OutF" then size elseif style == "CtrF" then size / 2 else 0
		local inner = if style == "InsF" then size elseif style == "CtrF" then size / 2 else 0
		local extent = {
			x = alignment.x - outer,
			y = alignment.y - outer,
			w = alignment.w + outer * 2,
			h = alignment.h + outer * 2,
		}
		local paint = paintFor(effect, art, extent)
		if paint and inner > 0 then
			local band = Raster.subtractMask(shape, Raster.offsetMask(shape, -inner))
			-- `band` is absolute coverage; paintInside expects it relative.
			for offset = 0, shape.w * shape.h - 1 do
				local a = readu8(shape.data, offset)
				if a > 0 then
					writeu8(band.data, offset, min(255, floor(readu8(band.data, offset) * 255 / a + 0.5)))
				end
			end
			paintInside(art, shape, paint, band, opacityOf(effect), modeOf(effect))
		end
		if paint and outer > 0 then
			local ring = Raster.subtractMask(
				Raster.maskRegion(Raster.offsetMask(shape, outer), art.x, art.y, art.w, art.h),
				shape
			)
			Raster.applyMask(paint, ring)
			Raster.scaleAlpha(paint, opacityOf(effect))
			if modeOf(effect) ~= "NORMAL" and backdrop then
				Raster.bakeBlend(paint, backdrop, modeOf(effect))
			end
			Raster.plus(art, paint)
		end
	end

	-- Outside effects sit beneath the finished layer.
	local under = nil
	local function beneath(mask, effect)
		local paint = paintFor(effect, art, alignment)
		if not paint then
			return
		end
		Raster.applyMask(paint, mask)
		if effect.layerConceals ~= false and fillOpacity < 1 then
			Raster.applyMask(paint, invert(shape))
		end
		Raster.scaleAlpha(paint, opacityOf(effect))
		if modeOf(effect) ~= "NORMAL" and backdrop then
			Raster.bakeBlend(paint, backdrop, modeOf(effect))
		end
		if under then
			Raster.over(under, paint)
		else
			under = paint
		end
	end
	local shadows = effects.dropShadow or {}
	for index = #shadows, 1, -1 do
		local effect = shadows[index]
		local dx, dy = lightOffset(effect, globalAngle)
		local mask = soften(shape, effect.blur or 0, effect.Ckmt or 0)
		mask = { x = mask.x + floor(dx + 0.5), y = mask.y + floor(dy + 0.5), w = mask.w, h = mask.h, data = mask.data }
		beneath(mask, effect)
	end
	for _, effect in effects.outerGlow or {} do
		beneath(applyRange(soften(shape, effect.blur or 0, effect.Ckmt or 0), effect.Inpr), effect)
	end
	if under then
		Raster.over(under, art)
		return under
	end
	return art
end

return PsdEffects
