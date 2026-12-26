-- Turns design layer names into Roblox classes and clean instance names.
local LayerNames = {}

local ROLE_ALIASES = {
	frame = "Frame",
	scroll = "ScrollingFrame",
	scrollingframe = "ScrollingFrame",
	viewport = "ViewportFrame",
	viewportframe = "ViewportFrame",
	text = "TextLabel",
	textlabel = "TextLabel",
	image = "ImageLabel",
	imagelabel = "ImageLabel",
	video = "VideoFrame",
	videoframe = "VideoFrame",
	textbutton = "TextButton",
	button = "ImageButton",
	imagebutton = "ImageButton",
	input = "TextBox",
	textbox = "TextBox",
	list = "UIListLayout",
	listlayout = "UIListLayout",
	uilistlayout = "UIListLayout",
	grid = "UIGridLayout",
	gridlayout = "UIGridLayout",
	uigridlayout = "UIGridLayout",
	page = "UIPageLayout",
	pagelayout = "UIPageLayout",
	uipagelayout = "UIPageLayout",
	table = "UITableLayout",
	tablelayout = "UITableLayout",
	uitablelayout = "UITableLayout",
	aspect = "UIAspectRatioConstraint",
	aspectratio = "UIAspectRatioConstraint",
	uiaspectratioconstraint = "UIAspectRatioConstraint",
	sizeconstraint = "UISizeConstraint",
	uisizeconstraint = "UISizeConstraint",
	textsizeconstraint = "UITextSizeConstraint",
	uitextsizeconstraint = "UITextSizeConstraint",
	corner = "UICorner",
	uicorner = "UICorner",
	stroke = "UIStroke",
	uistroke = "UIStroke",
	gradient = "UIGradient",
	uigradient = "UIGradient",
	padding = "UIPadding",
	uipadding = "UIPadding",
	scale = "UIScale",
	uiscale = "UIScale",
	uiscaling = "UIScale",
}

local MODIFIERS = {
	UIListLayout = true,
	UIGridLayout = true,
	UIPageLayout = true,
	UITableLayout = true,
	UIAspectRatioConstraint = true,
	UISizeConstraint = true,
	UITextSizeConstraint = true,
	UICorner = true,
	UIStroke = true,
	UIGradient = true,
	UIPadding = true,
	UIScale = true,
}

local NAME_PREFIXES = { "button", "text", "image", "frame", "panel" }

local function containsWord(value: string, word: string): boolean
	return string.find(string.lower(value), "%f[%a]" .. word .. "%f[%A]") ~= nil
end

-- The class requested by a "[Class] Name" marker, if any.
function LayerNames.explicitRole(name: string): string?
	local marker = string.match(name, "^%s*%[([^%]]+)%]")
	return if marker then ROLE_ALIASES[string.lower((string.gsub(marker, "[^%w]", "")))] else nil
end

function LayerNames.isModifier(role: string?): boolean
	return role ~= nil and MODIFIERS[role] == true
end

function LayerNames.isButton(name: string): boolean
	return containsWord(name, "button")
		or containsWord(name, "btn")
		or containsWord(name, "imagebutton")
		or containsWord(name, "textbutton")
end

function LayerNames.isInput(name: string): boolean
	return containsWord(name, "textbox") or containsWord(name, "input")
end

function LayerNames.isScroll(name: string): boolean
	return containsWord(name, "scrollingframe")
end

function LayerNames.instanceName(source: string, fallback: string): string
	local stripped = string.gsub(source, "^%s*%b[]%s*", "")
	for _, prefix in NAME_PREFIXES do
		local first = string.sub(prefix, 1, 1)
		local pattern = "^%s*[" .. string.upper(first) .. first .. "]" .. string.sub(prefix, 2) .. "%s*:%s*"
		stripped = string.gsub(stripped, pattern, "")
	end
	local words = {}
	for word in string.gmatch(stripped, "%w+") do
		table.insert(words, string.upper(string.sub(word, 1, 1)) .. string.sub(word, 2))
	end
	local name = string.sub(table.concat(words), 1, 60)
	if name == "" then
		name = fallback
	end
	return if string.match(name, "^%d") then "_" .. name else name
end

return LayerNames
