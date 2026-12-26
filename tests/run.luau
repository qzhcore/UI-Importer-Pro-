local Designs = require("./support/designs")
local Load = require("./support/load")
local Renderer = require("./support/renderer")

local PngDecoder = Load.module("PngDecoder")
local Raster = Load.module("Raster")
local NativeShape = Load.module("NativeShape")
local AssetUploader = Load.module("AssetUploader")
local LayerNames = Load.module("LayerNames")
local PsdParser = Load.module("PsdParser")
local PsdScene = Load.module("PsdScene")
local FigParser = Load.module("FigParser")
local FigScene = Load.module("FigScene")
local DesignImporter = Load.module("DesignImporter")

local passed = 0

local function fail(message)
	error(message, 2)
end

local function expectEqual(actual, expected, message)
	if actual ~= expected then
		fail(string.format("%s: expected %s, got %s", message, tostring(expected), tostring(actual)))
	end
end

local function test(name, callback)
	local ok, message = pcall(callback)
	if not ok then
		error(string.format("FAIL %s\n%s", name, tostring(message)), 0)
	end
	passed = passed + 1
	print("PASS " .. name)
end

local function u32be(value)
	return string.char(
		math.floor(value / 16777216) % 256,
		math.floor(value / 65536) % 256,
		math.floor(value / 256) % 256,
		value % 256
	)
end

local function pngChunk(chunkType, contents)
	-- The decoder deliberately does not validate CRCs, so a zero checksum keeps
	-- these focused fixtures small and independent from another CRC module.
	return u32be(#contents) .. chunkType .. contents .. "\0\0\0\0"
end

local function storedPng(width, height, bitDepth, colorType, raw, palette, transparency)
	local inverseLength = bit32.bxor(#raw, 0xFFFF)
	local deflate = string.char(
		1,
		#raw % 256,
		math.floor(#raw / 256),
		inverseLength % 256,
		math.floor(inverseLength / 256)
	) .. raw
	local zlib = "\120\1" .. deflate .. "\0\0\0\0"
	local header = u32be(width) .. u32be(height) .. string.char(bitDepth, colorType, 0, 0, 0)
	return "\137PNG\r\n\26\n"
		.. pngChunk("IHDR", header)
		.. (if palette then pngChunk("PLTE", palette) else "")
		.. (if transparency then pngChunk("tRNS", transparency) else "")
		.. pngChunk("IDAT", zlib)
		.. pngChunk("IEND", "")
end

test("decodes embedded RGBA PNG pixels", function()
	local png = string.char(
		137,
		80,
		78,
		71,
		13,
		10,
		26,
		10,
		0,
		0,
		0,
		13,
		73,
		72,
		68,
		82,
		0,
		0,
		0,
		2,
		0,
		0,
		0,
		2,
		8,
		6,
		0,
		0,
		0,
		114,
		182,
		13,
		36,
		0,
		0,
		0,
		21,
		73,
		68,
		65,
		84,
		120,
		156,
		99,
		248,
		207,
		192,
		240,
		31,
		8,
		27,
		24,
		128,
		52,
		8,
		48,
		0,
		0,
		67,
		211,
		8,
		121,
		201,
		21,
		28,
		15,
		0,
		0,
		0,
		0,
		73,
		69,
		78,
		68,
		174,
		66,
		96,
		130
	)
	local decoded = PngDecoder.decode(png)
	expectEqual(decoded.width, 2, "PNG width")
	expectEqual(decoded.height, 2, "PNG height")
	expectEqual(buffer.readu8(decoded.pixels, 0), 255, "red pixel red")
	expectEqual(buffer.readu8(decoded.pixels, 7), 128, "green pixel alpha")
	expectEqual(buffer.readu8(decoded.pixels, 10), 255, "blue pixel blue")
	expectEqual(buffer.readu8(decoded.pixels, 15), 0, "transparent white alpha")
end)

test("decodes packed indexed PNG pixels and palette transparency", function()
	local png = storedPng(
		4,
		1,
		2,
		3,
		string.char(0, 0x1B),
		string.char(0, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255),
		string.char(0, 85, 170, 255)
	)
	local decoded = PngDecoder.decode(png)
	expectEqual(buffer.readu8(decoded.pixels, 3), 0, "palette alpha 0")
	expectEqual(buffer.readu8(decoded.pixels, 4), 255, "palette red")
	expectEqual(buffer.readu8(decoded.pixels, 7), 85, "palette alpha 1")
	expectEqual(buffer.readu8(decoded.pixels, 9), 255, "palette green")
	expectEqual(buffer.readu8(decoded.pixels, 11), 170, "palette alpha 2")
	expectEqual(buffer.readu8(decoded.pixels, 14), 255, "palette blue")
end)

test("decodes packed grayscale PNG pixels", function()
	local decoded = PngDecoder.decode(storedPng(2, 1, 4, 0, string.char(0, 0x0F)))
	expectEqual(buffer.readu8(decoded.pixels, 0), 0, "black grayscale sample")
	expectEqual(buffer.readu8(decoded.pixels, 4), 255, "white grayscale sample")
end)

test("reconstructs all five PNG row filters", function()
	local raw = string.char(0, 10, 20, 30, 40, 1, 11, 21, 31, 41, 2, 9, 9, 9, 9, 3, 20, 25, 30, 35, 4, 10, 10, 10, 10)
	local decoded = PngDecoder.decode(storedPng(1, 5, 8, 6, raw))
	expectEqual(buffer.readu8(decoded.pixels, 0), 10, "filter none")
	expectEqual(buffer.readu8(decoded.pixels, 4), 11, "filter sub")
	expectEqual(buffer.readu8(decoded.pixels, 8), 20, "filter up")
	expectEqual(buffer.readu8(decoded.pixels, 12), 30, "filter average")
	expectEqual(buffer.readu8(decoded.pixels, 16), 40, "filter Paeth")
end)

-- End to end --------------------------------------------------------------------
local function pixel(image, x: number, y: number)
	local offset = ((y - image.y) * image.w + x - image.x) * 4
	return {
		buffer.readu8(image.data, offset),
		buffer.readu8(image.data, offset + 1),
		buffer.readu8(image.data, offset + 2),
		buffer.readu8(image.data, offset + 3),
	}
end

local function expectPixel(image, x: number, y: number, expected, message: string)
	local actual = pixel(image, x, y)
	for channel = 1, 4 do
		if math.abs(actual[channel] - expected[channel]) > 2 then
			fail(
				string.format(
					"%s at %d,%d: expected %s, got %s",
					message,
					x,
					y,
					table.concat(expected, ","),
					table.concat(actual, ",")
				)
			)
		end
	end
end

local function expectBelow(actual: number, limit: number, message: string)
	if actual > limit then
		fail(string.format("%s: %.3f is above %.3f", message, actual, limit))
	end
end

local function renderRoot(root, width: number, height: number)
	return Renderer.render(root, width, height, Load.pages, Raster, NativeShape)
end

local function find(root, name: string)
	return root:FindFirstChild(name, true) or fail("missing instance " .. name)
end

local PSD = Designs.psd(64, 48, {
	{ name = "Back", left = 0, top = 0, width = 64, height = 48, color = { 200, 100, 50, 255 } },
	{ name = "</Layer group>", section = 3 },
	{ name = "Shade", left = 8, top = 8, width = 20, height = 20, color = { 128, 128, 128, 255 }, blend = "mul " },
	{
		name = "Masked",
		left = 32,
		top = 8,
		width = 24,
		height = 24,
		color = { 0, 0, 255, 255 },
		mask = { 40, 12, 8, 8 },
	},
	{ name = "Buy Button", section = 1, opacity = 128, blend = "norm" },
	{ name = "Half", left = 4, top = 36, width = 10, height = 8, color = { 255, 255, 255, 255 }, opacity = 128 },
	{ name = "Clip", left = 0, top = 38, width = 64, height = 4, color = { 0, 255, 0, 255 }, clipping = true },
})

test("PSD: opacity, blend modes, masks, groups and clipping match Photoshop", function()
	local scene = PsdScene.build(PsdParser.parse(PSD), {})
	expectPixel(scene.preview, 60, 2, { 200, 100, 50, 255 }, "background")
	-- The isolated group multiplies against nothing, then blends at 50%.
	expectPixel(scene.preview, 12, 12, { 164, 114, 89, 255 }, "layer in half-visible group")
	expectPixel(scene.preview, 44, 16, { 100, 50, 153, 255 }, "inside mask")
	expectPixel(scene.preview, 36, 16, { 200, 100, 50, 255 }, "outside mask")
	expectPixel(scene.preview, 6, 37, { 228, 178, 153, 255 }, "half opacity")
	expectPixel(scene.preview, 6, 40, { 100, 178, 25, 255 }, "clipped layer")
	expectPixel(scene.preview, 30, 40, { 200, 100, 50, 255 }, "outside clipping base")
end)

test("PSD: the built Roblox UI looks like the design", function()
	local session = DesignImporter.openData("Shop.psd", PSD)
	local ok, message, roots = DesignImporter.import(session, session.screens, {}, function() end)
	expectEqual(ok, true, message)
	local scene = PsdScene.build(PsdParser.parse(PSD), {})
	expectBelow(Renderer.difference(renderRoot(roots[1], 64, 48), scene.preview), 0.6, "difference from the design")
	expectEqual(roots[1].Name, "Shop", "root name")
	expectEqual(find(roots[1], "BuyButton").ClassName, "ImageButton", "button role")
	expectEqual(
		find(roots[1], "Canvas"):FindFirstChildOfClass("UIAspectRatioConstraint") ~= nil,
		true,
		"keeps proportions"
	)
end)

local WHITE = { r = 1, g = 1, b = 1, a = 1 }
local RED = { r = 1, g = 0, b = 0, a = 1 }
local function solid(color, blendMode: string?)
	return { type = "SOLID", color = color, opacity = 1, visible = true, blendMode = blendMode or "NORMAL" }
end
local BLUE_FILL = solid({ r = 0, g = 0, b = 1, a = 1 })

local FIG = Designs.fig({
	{
		type = "FRAME",
		name = "Menu",
		x = 500,
		y = 900,
		size = { x = 1000, y = 500 },
		fillPaints = { solid({ r = 0.2, g = 0.4, b = 0.6, a = 1 }) },
		children = {
			{
				type = "ROUNDED_RECTANGLE",
				name = "Card",
				x = 100,
				y = 100,
				size = { x = 200, y = 100 },
				cornerRadius = 20,
				fillPaints = { solid(RED) },
				strokePaints = { solid(WHITE) },
				strokeWeight = 10,
				strokeAlign = "INSIDE",
			},
			{
				type = "RECTANGLE",
				name = "Fade",
				x = 400,
				y = 100,
				size = { x = 100, y = 200 },
				fillPaints = {
					{
						type = "GRADIENT_LINEAR",
						opacity = 1,
						visible = true,
						blendMode = "NORMAL",
						stops = {
							{ color = WHITE, position = 0 },
							{ color = { r = 0, g = 0, b = 0, a = 1 }, position = 1 },
						},
						transform = { m00 = 0, m01 = 1, m02 = 0, m10 = -1, m11 = 0, m12 = 1 },
					},
				},
			},
			{
				type = "RECTANGLE",
				name = "Tint",
				x = 150,
				y = 120,
				size = { x = 50, y = 50 },
				fillPaints = { solid({ r = 0.5, g = 0.5, b = 0.5, a = 1 }) },
				blendMode = "MULTIPLY",
			},
			{
				type = "FRAME",
				name = "Mask group",
				x = 600,
				y = 100,
				size = { x = 200, y = 200 },
				resizeToFit = true,
				children = {
					{
						type = "ELLIPSE",
						name = "Mask",
						size = { x = 100, y = 100 },
						mask = true,
						fillPaints = { solid(WHITE) },
					},
					{ type = "RECTANGLE", name = "Fill", size = { x = 200, y = 200 }, fillPaints = { BLUE_FILL } },
				},
			},
			{
				type = "RECTANGLE",
				name = "Shadow",
				x = 100,
				y = 300,
				size = { x = 100, y = 100 },
				fillPaints = { solid(WHITE) },
				effects = {
					{
						type = "DROP_SHADOW",
						color = { r = 0, g = 0, b = 0, a = 1 },
						offset = { x = 40, y = 0 },
						radius = 0,
						spread = 0,
						visible = true,
						blendMode = "NORMAL",
					},
				},
			},
			{
				type = "FRAME",
				name = "Dim",
				x = 850,
				y = 300,
				size = { x = 100, y = 100 },
				opacity = 0.5,
				children = {
					{ type = "RECTANGLE", name = "A", size = { x = 80, y = 80 }, fillPaints = { solid(RED) } },
					{
						type = "RECTANGLE",
						name = "B",
						x = 40,
						y = 40,
						size = { x = 90, y = 90 },
						fillPaints = { BLUE_FILL },
					},
				},
			},
			{
				type = "RECTANGLE",
				name = "Hidden",
				visible = false,
				size = { x = 900, y = 400 },
				fillPaints = { solid(RED) },
			},
		},
	},
	{ type = "FRAME", name = "HUD", x = 3000, size = { x = 200, y = 100 }, fillPaints = { solid(RED) } },
})

test("FIG: lists every screen separately", function()
	local document = FigParser.parse(FIG)
	expectEqual(#document.screens, 2, "screen count")
	expectEqual(document.screens[1].name, "Menu", "first screen")
	expectEqual(document.screens[2].width, 200, "second screen width")
end)

test("FIG: draws fills, strokes, gradients, blends, masks, shadows and opacity", function()
	local document = FigParser.parse(FIG)
	local scene = FigScene.build(document, document.screens[1])
	local scale = scene.scale
	local function at(x: number, y: number, expected, message: string)
		expectPixel(scene.preview, math.floor(x * scale), math.floor(y * scale), expected, message)
	end
	at(20, 20, { 51, 102, 153, 255 }, "frame fill")
	at(101, 101, { 51, 102, 153, 255 }, "outside the rounded corner")
	at(200, 104, { 255, 255, 255, 255 }, "inside stroke")
	at(250, 150, { 255, 0, 0, 255 }, "card fill")
	at(170, 150, { 128, 0, 0, 255 }, "multiply blend")
	at(450, 150, { 191, 191, 191, 255 }, "vertical gradient")
	at(650, 150, { 0, 0, 255, 255 }, "inside the mask")
	at(603, 103, { 51, 102, 153, 255 }, "outside the mask")
	at(220, 350, { 0, 0, 0, 255 }, "drop shadow")
	at(860, 310, { 153, 51, 77, 255 }, "group opacity")
	at(920, 370, { 26, 51, 204, 255 }, "overlap in a half-visible group")
	at(960, 390, { 51, 102, 153, 255 }, "frame clips its children")
end)

test("FIG: only chosen screens are built, and match at other screen sizes", function()
	local session = DesignImporter.openData("Game.fig", FIG)
	local ok, message, roots = DesignImporter.import(session, { session.screens[1] }, {}, function() end)
	expectEqual(ok, true, message)
	expectEqual(#roots, 1, "root count")
	local document = FigParser.parse(FIG)
	local scene = FigScene.build(document, document.screens[1])
	local full = renderRoot(roots[1], scene.width, scene.height)
	expectBelow(Renderer.difference(full, scene.preview), 0.3, "difference at design size")
	-- Half size, with every measurement expected to shrink along.
	local half = renderRoot(roots[1], scene.width // 2, scene.height // 2)
	local reference = Raster.halve(scene.preview)
	expectBelow(Renderer.difference(half, reference), 1, "difference at half size")
	local card = find(roots[1], "Card")
	expectEqual(card.ClassName, "Frame", "simple shapes are native")
	expectEqual(card:FindFirstChildOfClass("UIStroke").StrokeSizingMode.Name, "ScaledSize", "stroke scales")
	expectEqual(find(roots[1], "Dim").ClassName, "CanvasGroup", "group opacity")
end)

test("FIG: merging pictures keeps the look with fewer objects", function()
	local session = DesignImporter.openData("Game.fig", FIG)
	local _, _, plain = DesignImporter.import(session, { session.screens[1] }, {}, function() end)
	local _, _, merged = DesignImporter.import(session, { session.screens[1] }, { mergeArtwork = true }, function() end)
	local width, height = 500, 250
	expectBelow(
		Renderer.difference(renderRoot(plain[1], width, height), renderRoot(merged[1], width, height)),
		0.6,
		"difference"
	)
	expectEqual(#merged[1]:GetDescendants() < #plain[1]:GetDescendants(), true, "fewer objects")
end)

test("import can be cancelled and uploads retry when rate limited", function()
	local session = DesignImporter.openData("Shop.psd", PSD)
	local ok, message = DesignImporter.import(session, session.screens, {
		isCancelled = function()
			return true
		end,
	}, function() end)
	expectEqual(ok, false, "cancelled")
	expectEqual(message, "Import cancelled.", "cancel message")
	local uploaded = DesignImporter.import(session, session.screens, { imageStorage = "Permanent" }, function() end)
	expectEqual(uploaded, true, "upload after a retry")
	expectEqual(Load.uploads >= 2, true, "retried")
end)

test("packs large, repeated and smooth artwork", function()
	local function noise(x: number, y: number, w: number, h: number)
		local image = Raster.image(x, y, w, h)
		for index = 0, w * h - 1 do
			buffer.writeu32(image.data, index * 4, 0xFF000000 + (index * 7919) % 16777216)
		end
		return image
	end
	local large, copy = noise(0, 0, 1500, 40), noise(9, 9, 1500, 40)
	local smooth = Raster.image(0, 0, 256, 256)
	for index = 0, 65535 do
		buffer.writeu32(smooth.data, index * 4, 0xFF000000 + (index % 256) // 2)
	end
	local pages, placements = AssetUploader.pack({ large, copy, smooth })
	expectEqual(#placements[large], 2, "large pictures are split")
	expectEqual(placements[large], placements[copy], "repeated pictures are stored once")
	expectEqual(placements[smooth][1].uw < 256, true, "smooth pictures are stored smaller")
	for _, page in pages do
		expectEqual(page.w <= 1024 and page.h <= 1024, true, "page size")
	end
	local second = placements[large][2]
	local offset = (second.v * 1024 + second.u) * 4
	expectEqual(
		buffer.readu32(pages[second.page].data, offset),
		buffer.readu32(large.data, second.left * 1500 * 4 // 1),
		"second tile starts where the first ends"
	)
end)

test("layer names choose classes and clean names", function()
	expectEqual(LayerNames.explicitRole("[Scroll] Inventory"), "ScrollingFrame", "marker")
	expectEqual(LayerNames.isButton("Buy_Button"), true, "button word")
	expectEqual(LayerNames.isButton("Buttons"), false, "whole words only")
	expectEqual(LayerNames.instanceName("[Button] close menu", "X"), "CloseMenu", "clean name")
	expectEqual(LayerNames.instanceName("1st place", "X"), "_1stPlace", "leading digit")
end)

print(string.format("All %d importer tests passed.", passed))
