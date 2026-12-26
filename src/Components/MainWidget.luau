local MainWidget = {}

local MainButton = require(script.Parent.MainButton)

local COLORS = {
	background = Color3.fromRGB(37, 37, 40),
	panel = Color3.fromRGB(48, 48, 53),
	control = Color3.fromRGB(58, 58, 64),
	accent = Color3.fromRGB(0, 125, 210),
	text = Color3.fromRGB(240, 240, 242),
	muted = Color3.fromRGB(170, 170, 176),
	info = Color3.fromRGB(145, 205, 255),
	success = Color3.fromRGB(110, 220, 145),
	warning = Color3.fromRGB(255, 190, 95),
	failure = Color3.fromRGB(255, 120, 120),
}
local ROW_HEIGHT = 30
local SETTINGS_KEY = "UIImporterProOptions"

local function round(instance, radius: number)
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, radius)
	corner.Parent = instance
end

local function stack(parent, padding: number, direction)
	local layout = Instance.new("UIListLayout")
	layout.FillDirection = direction or Enum.FillDirection.Vertical
	layout.Padding = UDim.new(0, padding)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = parent
	return layout
end

local function createLabel(parent, order: number, text: string, size: number, color, font)
	local label = Instance.new("TextLabel")
	label.LayoutOrder = order
	label.AutomaticSize = Enum.AutomaticSize.Y
	label.Size = UDim2.fromScale(1, 0)
	label.BackgroundTransparency = 1
	label.Font = font or Enum.Font.Gotham
	label.Text = text
	label.TextColor3 = color
	label.TextSize = size
	label.TextWrapped = true
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.Parent = parent
	return label
end

function MainWidget.new(plugin, importer)
	local info = DockWidgetPluginGuiInfo.new(Enum.InitialDockState.Right, false, false, 380, 640, 320, 420)
	local widget = plugin:CreateDockWidgetPluginGuiAsync("UIImporterProWidget", info)
	widget.Title = "UI Importer Pro"
	widget.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

	local container = Instance.new("ScrollingFrame")
	container.Name = "Container"
	container.Size = UDim2.fromScale(1, 1)
	container.CanvasSize = UDim2.new()
	container.AutomaticCanvasSize = Enum.AutomaticSize.Y
	container.ScrollingDirection = Enum.ScrollingDirection.Y
	container.ScrollBarThickness = 6
	container.BackgroundColor3 = COLORS.background
	container.BorderSizePixel = 0
	container.Parent = widget
	local padding = Instance.new("UIPadding")
	padding.PaddingBottom = UDim.new(0, 16)
	padding.PaddingLeft = UDim.new(0, 16)
	padding.PaddingRight = UDim.new(0, 16)
	padding.PaddingTop = UDim.new(0, 16)
	padding.Parent = container
	stack(container, 10)

	local session = nil
	local selected = {}
	local busy, cancelRequested = false, false
	local options = {
		layerCollectorClass = "ScreenGui",
		responsiveMode = "PreserveAspect",
		imageStorage = "Preview",
		mergeArtwork = false,
		editableText = true,
	}
	local saved = plugin:GetSetting(SETTINGS_KEY)
	if type(saved) == "table" then
		for name, value in saved do
			if type(options[name]) == type(value) then
				options[name] = value
			end
		end
	end

	createLabel(container, 1, "UI Importer Pro", 20, COLORS.text, Enum.Font.GothamBold)
	createLabel(container, 2, "Rebuilds Photoshop .psd and Figma .fig designs as Roblox UI.", 13, COLORS.muted)

	local refresh
	local status, progressBar, progressFill
	local function setStatus(message: string, color)
		status.Text = message
		status.TextColor3 = color or COLORS.info
	end

	-- Screen list ----------------------------------------------------------------
	local screensLabel = createLabel(container, 4, "", 11, COLORS.muted, Enum.Font.GothamMedium)
	local screenActions = Instance.new("Frame")
	screenActions.LayoutOrder = 5
	screenActions.Size = UDim2.new(1, 0, 0, 26)
	screenActions.BackgroundTransparency = 1
	screenActions.Parent = container
	stack(screenActions, 6, Enum.FillDirection.Horizontal)

	local screenList = Instance.new("ScrollingFrame")
	screenList.Name = "Screens"
	screenList.LayoutOrder = 6
	screenList.BackgroundColor3 = COLORS.panel
	screenList.BorderSizePixel = 0
	screenList.CanvasSize = UDim2.new()
	screenList.AutomaticCanvasSize = Enum.AutomaticSize.Y
	screenList.ScrollBarThickness = 6
	screenList.Parent = container
	round(screenList, 7)
	stack(screenList, 0)

	local rows = {}
	local function addSmallButton(text: string, wanted: boolean)
		local button = Instance.new("TextButton")
		button.Size = UDim2.new(0, 96, 1, 0)
		button.BackgroundColor3 = COLORS.control
		button.BorderSizePixel = 0
		button.Font = Enum.Font.GothamMedium
		button.Text = text
		button.TextColor3 = COLORS.text
		button.TextSize = 11
		round(button, 6)
		button.Activated:Connect(function()
			if session and not busy then
				for index in session.screens do
					selected[index] = wanted
				end
				refresh()
			end
		end)
		button.Parent = screenActions
	end
	addSmallButton("Select all", true)
	addSmallButton("Select none", false)

	local function showScreens()
		for _, row in rows do
			row:Destroy()
		end
		table.clear(rows)
		table.clear(selected)
		for index, screen in session.screens do
			-- One visible screen needs no decision from the user.
			selected[index] = #session.screens == 1
			local row = Instance.new("TextButton")
			row.LayoutOrder = index
			row.Size = UDim2.new(1, 0, 0, ROW_HEIGHT)
			row.BackgroundTransparency = 1
			row.Font = Enum.Font.Gotham
			row.TextSize = 13
			row.TextTruncate = Enum.TextTruncate.AtEnd
			row.TextXAlignment = Enum.TextXAlignment.Left
			row:SetAttribute(
				"Label",
				string.format(
					"%s   %s%d layers%s",
					screen.name,
					if screen.width > 0 then string.format("%d×%d, ", screen.width, screen.height) else "",
					screen.layerCount,
					if screen.hidden then ", hidden" else ""
				)
			)
			row.Activated:Connect(function()
				if not busy then
					selected[index] = not selected[index]
					refresh()
				end
			end)
			local inset = Instance.new("UIPadding")
			inset.PaddingLeft = UDim.new(0, 10)
			inset.PaddingRight = UDim.new(0, 10)
			inset.Parent = row
			row.Parent = screenList
			rows[index] = row
		end
	end

	-- Options --------------------------------------------------------------------
	local choiceButtons = {}
	local function addChoice(order: number, title: string, option: string, choices)
		createLabel(container, order, title, 11, COLORS.muted, Enum.Font.GothamMedium)
		local holder = Instance.new("Frame")
		holder.LayoutOrder = order + 1
		holder.Size = UDim2.new(1, 0, 0, 32)
		holder.BackgroundTransparency = 1
		holder.Parent = container
		stack(holder, 6, Enum.FillDirection.Horizontal)
		for index, choice in choices do
			local button = Instance.new("TextButton")
			button.LayoutOrder = index
			button.Size = UDim2.new(1 / #choices, -6 * (#choices - 1) / #choices, 1, 0)
			button.BorderSizePixel = 0
			button.Font = Enum.Font.GothamMedium
			button.Text = choice[2]
			button.TextSize = 11
			round(button, 6)
			button.Activated:Connect(function()
				if not busy then
					options[option] = choice[1]
					plugin:SetSetting(SETTINGS_KEY, options)
					refresh()
				end
			end)
			button.Parent = holder
			table.insert(choiceButtons, { button = button, option = option, value = choice[1] })
		end
	end
	addChoice(10, "CREATE AS", "layerCollectorClass", {
		{ "ScreenGui", "ScreenGui" },
		{ "SurfaceGui", "SurfaceGui" },
		{ "BillboardGui", "BillboardGui" },
	})
	addChoice(12, "SCREEN SIZING", "responsiveMode", {
		{ "PreserveAspect", "Keep proportions" },
		{ "Adaptive", "Stretch to fill" },
	})
	addChoice(14, "LAYERS", "mergeArtwork", {
		{ false, "Keep every layer" },
		{ true, "Merge pictures (lighter)" },
	})
	addChoice(16, "TEXT", "editableText", {
		{ true, "Editable when possible" },
		{ false, "Always exact pictures" },
	})
	addChoice(18, "IMAGES", "imageStorage", {
		{ "Preview", "Preview (temporary)" },
		{ "Permanent", "Upload to my account" },
	})
	local storageNote = createLabel(container, 20, "", 12, COLORS.muted)

	-- Actions --------------------------------------------------------------------
	local openButton, importButton
	local function run(callback)
		busy, cancelRequested = true, false
		refresh()
		local ok, message, color = pcall(callback)
		busy = false
		progressBar.Visible = false
		refresh()
		if ok then
			setStatus(message, color)
		else
			setStatus("Something went wrong: " .. tostring(message), COLORS.failure)
		end
	end

	openButton = MainButton.new(container, "Choose Design File…", function()
		if busy then
			return
		end
		run(function()
			local opened, problem = importer.open(setStatus)
			if not opened then
				return problem, COLORS.warning
			end
			session = opened
			showScreens()
			return if #opened.screens == 1
				then "Ready to import."
				else string.format("Found %d screens. Tick the ones to import.", #opened.screens),
				COLORS.success
		end)
	end)
	openButton.LayoutOrder = 3

	importButton = MainButton.new(container, "Import", function()
		if busy then
			cancelRequested = true
			setStatus("Cancelling…")
			return
		end
		local screens = {}
		for index, screen in if session then session.screens else {} do
			if selected[index] then
				table.insert(screens, screen)
			end
		end
		if #screens == 0 then
			setStatus("Choose a file and tick at least one screen first.", COLORS.warning)
			return
		end
		run(function()
			progressBar.Visible = true
			local settings = table.clone(options)
			settings.isCancelled = function()
				return cancelRequested
			end
			local succeeded, message = importer.import(session, screens, settings, function(text, fraction)
				if not cancelRequested then
					setStatus(text)
				end
				progressFill.Size = UDim2.fromScale(math.clamp(fraction, 0, 1), 1)
			end)
			return message, if succeeded then COLORS.success else COLORS.warning
		end)
	end)
	importButton.LayoutOrder = 21

	progressBar = Instance.new("Frame")
	progressBar.LayoutOrder = 22
	progressBar.Size = UDim2.new(1, 0, 0, 6)
	progressBar.BackgroundColor3 = COLORS.control
	progressBar.BorderSizePixel = 0
	progressBar.Visible = false
	progressBar.Parent = container
	round(progressBar, 3)
	progressFill = Instance.new("Frame")
	progressFill.Size = UDim2.fromScale(0, 1)
	progressFill.BackgroundColor3 = COLORS.accent
	progressFill.BorderSizePixel = 0
	progressFill.Parent = progressBar
	round(progressFill, 3)

	status = createLabel(container, 23, "Choose a design file to start.", 12, COLORS.muted)
	status.Name = "Status"

	function refresh()
		local count = 0
		for index, row in rows do
			if selected[index] then
				count += 1
			end
			row.Text = (if selected[index] then "☑  " else "☐  ") .. row:GetAttribute("Label")
			row.TextColor3 = if selected[index] then COLORS.text else COLORS.muted
		end
		local hasList = session ~= nil
		screensLabel.Visible = hasList
		screenList.Visible = hasList
		screenActions.Visible = hasList and #session.screens > 1
		if hasList then
			screensLabel.Text = string.format("SCREENS IN %s (%d SELECTED)", string.upper(session.fileName), count)
			screenList.Size = UDim2.new(1, 0, 0, math.min(#session.screens, 7) * ROW_HEIGHT)
		end
		for _, entry in choiceButtons do
			local active = options[entry.option] == entry.value
			entry.button.BackgroundColor3 = if active then COLORS.accent else COLORS.control
			entry.button.TextColor3 = if active then Color3.new(1, 1, 1) else COLORS.muted
		end
		storageNote.Text = if options.imageStorage == "Permanent"
			then "Uploads the artwork as image assets on your Roblox account, so it stays in the place and in published games."
			else "Nothing is uploaded. The artwork can disappear when the place is reopened or published."
		importButton.Text = if busy
			then "Cancel"
			elseif count > 1 then string.format("Import %d Screens", count)
			else "Import"
		openButton.AutoButtonColor = not busy
	end
	refresh()

	return widget
end

return MainWidget
