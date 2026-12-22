-- The preview is a disposable copy in the plugin widget, never in StarterGui.
local ImportReview = {}

local function label(parent, name, text, order)
	local object = Instance.new("TextLabel")
	object.Name = name
	object.LayoutOrder = order
	object.Size = UDim2.new(1, 0, 0, 0)
	object.AutomaticSize = Enum.AutomaticSize.Y
	object.BackgroundTransparency = 1
	object.Font = Enum.Font.Gotham
	object.TextSize = 13
	object.TextColor3 = Color3.fromRGB(220, 220, 225)
	object.TextWrapped = true
	object.TextXAlignment = Enum.TextXAlignment.Left
	object.TextYAlignment = Enum.TextYAlignment.Top
	object.Text = text
	object.Parent = parent
	return object
end

local function button(parent, name, text, position, size, callback)
	local object = Instance.new("TextButton")
	object.Name = name
	object.Position = position
	object.Size = size
	object.BackgroundColor3 = Color3.fromRGB(55, 65, 80)
	object.BorderSizePixel = 0
	object.Font = Enum.Font.GothamMedium
	object.TextSize = 12
	object.TextColor3 = Color3.new(1, 1, 1)
	object.Text = text
	object.Parent = parent
	object.Activated:Connect(callback)
	return object
end

function ImportReview.show(widget, result, context, job)
	local root = Instance.new("Frame")
	root.Name = "ImportReview"
	root.Size = UDim2.fromScale(1, 1)
	root.BackgroundColor3 = Color3.fromRGB(37, 37, 40)
	root.BorderSizePixel = 0
	root.Parent = widget
	local preview
	local decision
	local ok, message = pcall(function()
		local scroll = Instance.new("ScrollingFrame")
		scroll.Name = "ReviewDetails"
		scroll.Position = UDim2.fromOffset(12, 12)
		scroll.Size = UDim2.new(1, -24, 1, -76)
		scroll.BackgroundTransparency = 1
		scroll.BorderSizePixel = 0
		scroll.CanvasSize = UDim2.new()
		scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
		scroll.ScrollBarThickness = 5
		scroll.Parent = root
		local padding = Instance.new("UIPadding")
		padding.PaddingRight = UDim.new(0, 8)
		padding.Parent = scroll
		local layout = Instance.new("UIListLayout")
		layout.Padding = UDim.new(0, 12)
		layout.SortOrder = Enum.SortOrder.LayoutOrder
		layout.Parent = scroll
		local title = label(scroll, "ReviewHeading", "Review import", 1)
		title.Font = Enum.Font.GothamBold
		title.TextSize = 20
		label(
			scroll,
			"Destination",
			string.format(
				"Place: %s%s\n%s: %s",
				context.placeName,
				if context.placeId > 0 then " (" .. tostring(context.placeId) .. ")" else " (local file)",
				if context.reimport then "Update" else "Create",
				context.destination
			),
			2
		)
		local summary = if context.reimport
			then string.format(
				"%d matched objects; %d new objects. Developer content is preserved. Preview shows incoming design; retained or moved existing objects may differ.",
				context.matched,
				context.added
			)
			else string.format(
				"%d editable layers; %d image tiles. %s root.",
				result.layerCount,
				result.imageCount,
				result.root.ClassName
			)
		summary ..= if context.includeBackground
			then "\nDocument background: included."
			else "\nDocument background: excluded when identified."
		if context.imageStorage == "RobloxAsset" and result.imageCount > 0 then
			summary ..= string.format(
				"\nImport will upload %d image tiles to %s. Moderation and asset permissions apply. Undo cannot delete uploads.",
				result.imageCount,
				if context.assetOwner == "Experience" then "the experience creator" else "your account"
			)
		elseif result.imageCount > 0 then
			summary ..= "\nArtwork is temporary and will not survive restarting Studio."
		end
		label(scroll, "ReviewSummary", summary, 3)
		label(
			scroll,
			"PreviewExplanation",
			"Generated UI preview. Compare it with your original before importing. This is a 2D layout preview; device safe areas and 3D placement need testing in your game.",
			4
		)
		local modes = Instance.new("Frame")
		modes.Name = "PreviewSizes"
		modes.LayoutOrder = 5
		modes.Size = UDim2.new(1, 0, 0, 32)
		modes.BackgroundTransparency = 1
		modes.Parent = scroll
		local host = Instance.new("Frame")
		host.Name = "PreviewHost"
		host.LayoutOrder = 6
		host.Size = UDim2.new(1, 0, 0, 260)
		host.BackgroundColor3 = Color3.fromRGB(20, 20, 23)
		host.BorderSizePixel = 0
		host.ClipsDescendants = true
		host.Parent = scroll
		local viewport = Instance.new("Frame")
		viewport.Name = "PreviewViewport"
		viewport.AnchorPoint = Vector2.new(0.5, 0.5)
		viewport.Position = UDim2.fromScale(0.5, 0.5)
		viewport.BackgroundColor3 = Color3.fromRGB(75, 75, 80)
		viewport.BorderSizePixel = 0
		viewport.ClipsDescendants = true
		viewport.Parent = host
		local scale = Instance.new("UIScale")
		scale.Parent = viewport
		local dimensions = label(scroll, "PreviewDimensions", "", 7)
		local sourceWidth = result.root:GetAttribute("UIImporterCanvasWidth")
		local sourceHeight = result.root:GetAttribute("UIImporterCanvasHeight")
		local width, height = sourceWidth, sourceHeight
		local function resize()
			-- Render at the chosen resolution before scaling the entire view. Otherwise
			-- UITextSizeConstraint would clamp text against the small dock's dimensions.
			viewport.Size = UDim2.fromOffset(width, height)
			scale.Scale = math.max(0.001, math.min(host.AbsoluteSize.X / width, host.AbsoluteSize.Y / height))
			dimensions.Text = string.format("%d x %d - preview backdrop is not imported", width, height)
		end
		host:GetPropertyChangedSignal("AbsoluteSize"):Connect(resize)
		for index, mode in ipairs({
			{ "Source", sourceWidth, sourceHeight },
			{ "Phone", 390, 844 },
			{ "Desktop", 1920, 1080 },
		}) do
			button(
				modes,
				"Preview" .. mode[1],
				if mode[1] == "Source" then "Design size" else mode[1],
				UDim2.new((index - 1) / 3, 0, 0, 0),
				UDim2.new(1 / 3, -4, 1, 0),
				function()
					width, height = mode[2], mode[3]
					resize()
				end
			)
		end
		preview = assert(result.root:FindFirstChild("Canvas"), "Import is missing its generated canvas"):Clone()
		local instances = preview:GetDescendants()
		table.insert(instances, preview)
		for _, object in ipairs(instances) do
			job:checkpoint()
			-- Preview copies must not activate consumers of the imported CollectionService tags.
			for _, tag in ipairs(object:GetTags()) do
				object:RemoveTag(tag)
			end
			for name in pairs(object:GetAttributes()) do
				object:SetAttribute(name, nil)
			end
		end
		preview.Parent = viewport
		resize()
		local warningTitle = label(scroll, "WarningsHeading", "", 8)
		warningTitle.TextColor3 = Color3.fromRGB(255, 205, 130)
		local warnings = label(scroll, "Warnings", "", 9)
		local pages = Instance.new("Frame")
		pages.Name = "WarningPages"
		pages.LayoutOrder = 10
		pages.Size = UDim2.new(1, 0, 0, 32)
		pages.BackgroundTransparency = 1
		pages.Visible = #context.warnings > 10
		pages.Parent = scroll
		local page = 1
		local pageCount = math.max(1, math.ceil(#context.warnings / 10))
		local function updateWarnings()
			warningTitle.Text = string.format("%d warning(s) - page %d of %d", #context.warnings, page, pageCount)
			local lines = {}
			for index = (page - 1) * 10 + 1, math.min(page * 10, #context.warnings) do
				table.insert(lines, tostring(index) .. ". " .. context.warnings[index])
			end
			warnings.Text = if #lines == 0
				then "No conversion warnings reported. Visual comparison is still recommended."
				else table.concat(lines, "\n\n")
		end
		button(pages, "PreviousWarnings", "Previous warnings", UDim2.new(), UDim2.new(0.5, -3, 1, 0), function()
			page = math.max(1, page - 1)
			updateWarnings()
		end)
		button(pages, "NextWarnings", "Next warnings", UDim2.new(0.5, 3, 0, 0), UDim2.new(0.5, -3, 1, 0), function()
			page = math.min(pageCount, page + 1)
			updateWarnings()
		end)
		updateWarnings()
		button(root, "CancelReview", "Cancel", UDim2.new(0, 12, 1, -52), UDim2.new(0.4, -18, 0, 40), function()
			decision = false
		end)
		local confirm = button(
			root,
			"ConfirmImport",
			if context.reimport then "Update selected import" else "Import into this place",
			UDim2.new(0.4, 0, 1, -52),
			UDim2.new(0.6, -12, 0, 40),
			function()
				decision = true
			end
		)
		confirm.BackgroundColor3 = Color3.fromRGB(0, 125, 210)
		while decision == nil do
			task.wait(0.05)
			job:checkpoint()
		end
	end)
	if preview then
		preview:Destroy()
	end
	root:Destroy()
	if not ok then
		error(message, 0)
	end
	return decision == true
end

return ImportReview
