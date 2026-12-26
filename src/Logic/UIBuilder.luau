-- Builds Roblox instances from a rendered scene.
--
-- All geometry is stored as Scale so the UI looks the same at every resolution.
-- Scene nodes use canvas pixels:
--   { name, kind = "GROUP" | "IMAGE" | "SHAPE" | "TEXT", visible, children,
--     art, shape, text, bounds, groupOpacity, blendMode }
local LayerNames = require(script.Parent.LayerNames)
local Raster = require(script.Parent.Raster)
local Yield = require(script.Parent.Yield)

local UIBuilder = {}

local TEXT_X_ALIGN = {
	LEFT = Enum.TextXAlignment.Left,
	CENTER = Enum.TextXAlignment.Center,
	RIGHT = Enum.TextXAlignment.Right,
	JUSTIFIED = Enum.TextXAlignment.Left,
}

local STROKE_POSITIONS = {
	INSIDE = Enum.BorderStrokePosition.Inner,
	CENTER = Enum.BorderStrokePosition.Center,
	OUTSIDE = Enum.BorderStrokePosition.Outer,
}

local FONT_WEIGHTS = {
	[100] = Enum.FontWeight.Thin,
	[200] = Enum.FontWeight.ExtraLight,
	[300] = Enum.FontWeight.Light,
	[400] = Enum.FontWeight.Regular,
	[500] = Enum.FontWeight.Medium,
	[600] = Enum.FontWeight.SemiBold,
	[700] = Enum.FontWeight.Bold,
	[800] = Enum.FontWeight.ExtraBold,
	[900] = Enum.FontWeight.Heavy,
}

local ROOT_CLASSES = { ScreenGui = true, SurfaceGui = true, BillboardGui = true }

local function toColor(color): Color3
	return Color3.new(math.clamp(color.r, 0, 1), math.clamp(color.g, 0, 1), math.clamp(color.b, 0, 1))
end

local function place(instance, rect, parentRect)
	instance.Position = UDim2.fromScale((rect.x - parentRect.x) / parentRect.w, (rect.y - parentRect.y) / parentRect.h)
	instance.Size = UDim2.fromScale(rect.w / parentRect.w, rect.h / parentRect.h)
end

local function shapeRect(shape)
	return { x = shape.left, y = shape.top, w = shape.width, h = shape.height }
end

-- Text boxes get spare width so rounding can never shrink or wrap the text.
local function textRect(text)
	local slack = text.height
	local x = text.left
	if text.alignX == "CENTER" then
		x -= slack / 2
	elseif text.alignX == "RIGHT" then
		x -= slack
	end
	return { x = x, y = text.top, w = text.width + slack, h = text.height }
end

local function extentOf(node)
	local rect = node.art or (node.shape and shapeRect(node.shape)) or (node.text and textRect(node.text))
	if rect then
		rect = { x = rect.x, y = rect.y, w = rect.w, h = rect.h }
	end
	local stroke = node.shape and node.shape.stroke
	if rect and stroke and stroke.position ~= "INSIDE" then
		local reach = stroke.thickness
		rect = { x = rect.x - reach, y = rect.y - reach, w = rect.w + reach * 2, h = rect.h + reach * 2 }
	end
	for _, child in node.children do
		rect = Raster.union(rect, extentOf(child))
	end
	return rect
end

local function usable(rect): boolean
	return rect ~= nil and rect.w > 0 and rect.h > 0
end

local function addGradient(parent, gradient)
	local stops = gradient.stops
	local colors, transparencies = table.create(#stops), table.create(#stops)
	for index, stop in stops do
		-- Sequences must start at exactly 0 and end at exactly 1.
		local position = if index == 1 then 0 elseif index == #stops then 1 else stop.position
		colors[index] = ColorSequenceKeypoint.new(position, toColor(stop))
		transparencies[index] = NumberSequenceKeypoint.new(position, 1 - math.clamp(stop.a, 0, 1))
	end
	local instance = Instance.new("UIGradient")
	instance.Color = ColorSequence.new(colors)
	instance.Transparency = NumberSequence.new(transparencies)
	instance.Rotation = gradient.rotation
	instance.Parent = parent
end

local function addStroke(parent, stroke, reference: number, isText: boolean)
	local instance = Instance.new("UIStroke")
	instance.ApplyStrokeMode = if isText then Enum.ApplyStrokeMode.Contextual else Enum.ApplyStrokeMode.Border
	instance.Color = toColor(stroke.color)
	instance.Transparency = 1 - stroke.opacity
	-- Scaled strokes are relative to the shortest side, or to the font size.
	instance.StrokeSizingMode = Enum.StrokeSizingMode.ScaledSize
	instance.Thickness = stroke.thickness / math.max(1, reference)
	instance.LineJoinMode = if stroke.miter then Enum.LineJoinMode.Miter else Enum.LineJoinMode.Round
	if not isText then
		instance.BorderStrokePosition = STROKE_POSITIONS[stroke.position] or Enum.BorderStrokePosition.Center
	end
	instance.Parent = parent
end

local function applyShape(instance, shape)
	local shortest = math.min(shape.width, shape.height)
	if shape.color then
		instance.BackgroundColor3 = toColor(shape.color)
		instance.BackgroundTransparency = 1 - shape.opacity
	end
	if shape.gradient then
		addGradient(instance, shape.gradient)
	end
	if shape.radius and shape.radius > 0 then
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(math.min(0.5, shape.radius / shortest), 0)
		corner.Parent = instance
	end
	if shape.stroke then
		addStroke(instance, shape.stroke, shortest, false)
	end
end

local function applyText(instance, text)
	instance.Text = text.text
	instance.FontFace = Font.new(
		text.font.file,
		FONT_WEIGHTS[text.font.weight] or Enum.FontWeight.Regular,
		if text.font.italic then Enum.FontStyle.Italic else Enum.FontStyle.Normal
	)
	instance.TextColor3 = toColor(text.color)
	instance.TextTransparency = 1 - text.opacity
	instance.TextScaled = true
	instance.TextWrapped = true
	instance.LineHeight = math.clamp(text.lineHeight or 1, 1, 3)
	instance.TextXAlignment = TEXT_X_ALIGN[text.alignX] or Enum.TextXAlignment.Left
	instance.TextYAlignment = Enum.TextYAlignment.Center
	if text.stroke then
		local lines = 1 + (text.lines - 1) * (text.lineHeight or 1)
		addStroke(instance, text.stroke, text.height / lines, true)
	end
end

local function configureModifier(instance, role: string, node, rect)
	if role == "UIListLayout" then
		instance.FillDirection = if string.find(string.lower(node.name), "horizontal", 1, true)
			then Enum.FillDirection.Horizontal
			else Enum.FillDirection.Vertical
		instance.Padding = UDim.new(0, 8)
		instance.SortOrder = Enum.SortOrder.LayoutOrder
	elseif role == "UIGridLayout" then
		instance.CellPadding = UDim2.fromOffset(8, 8)
		instance.CellSize = UDim2.fromOffset(rect.w, rect.h)
		instance.SortOrder = Enum.SortOrder.LayoutOrder
	elseif role == "UIPageLayout" then
		instance.Padding = UDim.new(0, 12)
		instance.SortOrder = Enum.SortOrder.LayoutOrder
	elseif role == "UITableLayout" then
		instance.Padding = UDim2.fromOffset(8, 8)
		instance.SortOrder = Enum.SortOrder.LayoutOrder
	elseif role == "UIAspectRatioConstraint" then
		instance.AspectRatio = math.max(0.01, rect.w / rect.h)
	elseif role == "UISizeConstraint" then
		instance.MaxSize = Vector2.new(rect.w, rect.h)
	elseif role == "UITextSizeConstraint" then
		instance.MaxTextSize = math.clamp(math.floor(rect.h), 8, 100)
	elseif role == "UICorner" then
		instance.CornerRadius = UDim.new(0.08, 0)
	elseif role == "UIStroke" then
		instance.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
		instance.Color = Color3.new(1, 1, 1)
		instance.StrokeSizingMode = Enum.StrokeSizingMode.ScaledSize
		instance.Thickness = 0.01
	elseif role == "UIPadding" then
		local padding = UDim.new(0.025, 0)
		instance.PaddingBottom, instance.PaddingLeft = padding, padding
		instance.PaddingRight, instance.PaddingTop = padding, padding
	end
end

local function chooseRole(node, insideButton: boolean): string
	local explicit = LayerNames.explicitRole(node.name)
	if explicit then
		-- A text class cannot show artwork; keep the picture visible instead.
		if explicit == "TextLabel" and not node.text then
			return if node.kind == "GROUP" then "Frame" else "ImageLabel"
		elseif explicit == "TextButton" and not node.text then
			return "ImageButton"
		end
		return explicit
	end
	if LayerNames.isScroll(node.name) and node.kind == "GROUP" then
		return "ScrollingFrame"
	end
	if node.text then
		if LayerNames.isInput(node.name) then
			return "TextBox"
		end
		return if not insideButton and LayerNames.isButton(node.name) then "TextButton" else "TextLabel"
	end
	-- Only the outermost button layer is clickable, so clicks are not split.
	if not insideButton and LayerNames.isButton(node.name) then
		return "ImageButton"
	end
	return if node.kind == "IMAGE" and node.art then "ImageLabel" else "Frame"
end

function UIBuilder.build(scene, artwork, options)
	local rootClass = options.layerCollectorClass or "ScreenGui"
	if not ROOT_CLASSES[rootClass] then
		error("Unsupported UI root: " .. tostring(rootClass))
	end
	local placements, contents = artwork.placements, artwork.contents
	local instanceCount = 0

	local function create(className: string, name: string)
		Yield.check()
		instanceCount += 1
		local instance = Instance.new(className)
		instance.Name = name
		if instance:IsA("GuiObject") then
			instance.BackgroundTransparency = 1
			instance.BorderSizePixel = 0
		end
		return instance
	end

	local function setImage(instance, placement)
		instance.ImageContent = contents[placement.page]
		instance.ImageRectOffset = Vector2.new(placement.u, placement.v)
		instance.ImageRectSize = Vector2.new(placement.uw, placement.vh)
		instance.ScaleType = Enum.ScaleType.Stretch
	end

	-- Shows `art` through an image object, or tiles when it spans pages.
	local function showArt(instance, art)
		local list = placements[art]
		if #list == 1 then
			setImage(instance, list[1])
			return
		end
		for index, placement in list do
			local tile = create("ImageLabel", "Tile" .. index)
			tile.Position = UDim2.fromScale(placement.left, placement.top)
			tile.Size = UDim2.fromScale(placement.width, placement.height)
			setImage(tile, placement)
			tile.Parent = instance
		end
	end

	local function createNode(node, parent, parentRect, order: number, names, insideButton: boolean)
		local role = chooseRole(node, insideButton)
		local isGroup = #node.children > 0
		local rect
		if node.text then
			rect = textRect(node.text)
		elseif node.shape then
			rect = shapeRect(node.shape)
		elseif node.kind == "GROUP" then
			rect = if usable(node.bounds) then node.bounds else extentOf(node)
		else
			rect = node.art
		end
		if not usable(rect) then
			if not LayerNames.isModifier(role) then
				return
			end
			rect = parentRect
		end

		local name = LayerNames.instanceName(node.name, role)
		local isButton = role == "ImageButton" or role == "TextButton"
		if isButton and not string.match(name, "Button$") then
			name ..= "Button"
		elseif role == "TextBox" and not string.match(name, "Input$") then
			name ..= "Input"
		end
		local seen = names[name]
		names[name] = (seen or 0) + 1
		if seen then
			name ..= seen + 1
		end

		local groupOpacity = if isGroup then node.groupOpacity else nil
		local className = role
		if groupOpacity and role == "Frame" then
			-- A CanvasGroup clips its contents, so it has to enclose all of them.
			className = "CanvasGroup"
			rect = extentOf(node) or rect
		end
		local instance = create(className, name)
		instance:SetAttribute("UIImporterGenerated", true)
		instance:SetAttribute("UIImporterOriginalName", node.name)
		instance:SetAttribute("UIImporterRole", role)
		if node.blendMode and node.blendMode ~= "NORMAL" and node.blendMode ~= "PASS_THROUGH" then
			instance:SetAttribute("UIImporterBlendMode", node.blendMode)
		end
		if node.originalText and not node.text then
			instance:SetAttribute("UIImporterText", string.sub(node.originalText, 1, 500))
			instance:SetAttribute("UIImporterOriginalFont", node.originalFont)
		end

		if LayerNames.isModifier(role) then
			configureModifier(instance, role, node, rect)
			instance.Parent = parent
			for index, child in node.children do
				createNode(child, parent, parentRect, order + index, names, insideButton)
			end
			return
		end

		instance.Visible = node.visible ~= false
		instance.ZIndex = order
		instance.LayoutOrder = order
		place(instance, rect, parentRect)
		if isButton then
			instance.AutoButtonColor = false
		end
		if role == "ScrollingFrame" then
			instance.CanvasSize = UDim2.new()
			instance.AutomaticCanvasSize = Enum.AutomaticSize.Y
			instance.ScrollingDirection = Enum.ScrollingDirection.Y
			instance.ScrollBarThickness = 6
		elseif role == "ViewportFrame" then
			instance:SetAttribute("UIImporterSetupRequired", "Add a Camera and 3D content to this ViewportFrame.")
		elseif role == "VideoFrame" then
			instance:SetAttribute("UIImporterSetupRequired", "Set Video to a Roblox video asset ID.")
		end

		local content = instance
		if groupOpacity then
			if className ~= "CanvasGroup" then
				local area = extentOf(node) or rect
				content = create("CanvasGroup", "Content")
				place(content, area, rect)
				content.Parent = instance
				rect = area
			end
			content.GroupTransparency = 1 - groupOpacity
		end

		if node.text then
			applyText(instance, node.text)
		elseif role == "TextBox" then
			instance.Text = ""
			instance.TextTransparency = 1
			instance:SetAttribute("UIImporterSetupRequired", "Choose a font and text color for this TextBox.")
		end
		local childOrder = 0
		if node.shape then
			local target = instance
			if content ~= instance or className == "CanvasGroup" then
				childOrder += 1
				target = create("Frame", "Background")
				target.ZIndex = childOrder
				place(target, shapeRect(node.shape), rect)
				target.Parent = content
			end
			applyShape(target, node.shape)
		end
		if node.art then
			if (role == "ImageLabel" or role == "ImageButton") and not isGroup and rect == node.art then
				showArt(instance, node.art)
			else
				childOrder += 1
				local picture = create("ImageLabel", if isGroup then "Background" else "Artwork")
				picture.ZIndex = childOrder
				place(picture, node.art, rect)
				showArt(picture, node.art)
				picture.Parent = content
			end
		end

		local childNames = {}
		for _, child in node.children do
			childOrder += 1
			createNode(child, content, rect, childOrder, childNames, insideButton or isButton)
		end
		instance.Parent = parent
	end

	local root = create(rootClass, options.name)
	if rootClass == "ScreenGui" then
		root.IgnoreGuiInset = false
		root.ScreenInsets = Enum.ScreenInsets.CoreUISafeInsets
		root.ResetOnSpawn = false
	elseif rootClass == "SurfaceGui" then
		root.CanvasSize = Vector2.new(scene.width, scene.height)
		root.SizingMode = Enum.SurfaceGuiSizingMode.FixedSize
		root.LightInfluence = 0
		root:SetAttribute("UIImporterSetupRequired", "Set Adornee to the BasePart that should display this UI.")
	else
		root.AlwaysOnTop = true
		root.Size = UDim2.fromOffset(scene.width, scene.height)
		root:SetAttribute("UIImporterSetupRequired", "Set Adornee to the BasePart or Attachment this UI should follow.")
	end
	root.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

	local responsiveMode = if rootClass == "ScreenGui" and options.responsiveMode == "Adaptive"
		then "Adaptive"
		else "PreserveAspect"
	root:SetAttribute("UIImporterGenerated", true)
	root:SetAttribute("UIImporterSource", options.sourceType)
	root:SetAttribute("UIImporterCanvasWidth", scene.width)
	root:SetAttribute("UIImporterCanvasHeight", scene.height)
	root:SetAttribute("UIImporterResponsiveMode", responsiveMode)
	root:SetAttribute("UIImporterImageStorage", options.imageStorage)
	root:AddTag("UIImporterGenerated")

	local canvas = create("Frame", "Canvas")
	canvas.AnchorPoint = Vector2.new(0.5, 0.5)
	canvas.Position = UDim2.fromScale(0.5, 0.5)
	canvas.Size = UDim2.fromScale(1, 1)
	canvas.ClipsDescendants = true
	if responsiveMode == "PreserveAspect" then
		local aspect = Instance.new("UIAspectRatioConstraint")
		aspect.AspectRatio = scene.width / scene.height
		aspect.Parent = canvas
	end
	canvas.Parent = root

	local area = { x = 0, y = 0, w = scene.width, h = scene.height }
	local names = {}
	for index, node in scene.children do
		createNode(node, canvas, area, index, names, false)
	end
	return { root = root, instanceCount = instanceCount }
end

-- Every picture the scene needs, in drawing order.
function UIBuilder.collectArt(scene)
	local images = {}
	local function visit(nodes)
		for _, node in nodes do
			if node.art and not LayerNames.isModifier(LayerNames.explicitRole(node.name)) then
				table.insert(images, node.art)
			end
			visit(node.children)
		end
	end
	visit(scene.children)
	return images
end

return UIBuilder
