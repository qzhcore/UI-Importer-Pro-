-- Loads plugin modules outside Studio, with Lune's Roblox classes standing in
-- for the engine and small fakes for the services the importer talks to.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local roblox = require("@lune/roblox")
local serde = require("@lune/serde")
local task = require("@lune/task")

local Load = { pages = {}, starterGui = roblox.Instance.new("Folder"), selection = {}, uploads = 0 }

local Enum = setmetatable({
	CompressionAlgorithm = { Zstd = "Zstd" },
	CreateContentResult = { Success = "Success" },
	CreateAssetResult = { Success = "Success" },
	AssetType = { Image = "Image" },
	FinishRecordingOperation = { Commit = "Commit", Cancel = "Cancel" },
}, {
	__index = function(_, name)
		return roblox.Enum[name]
	end,
})

local function store(image)
	table.insert(Load.pages, { w = image.size.X, h = image.size.Y, data = image.pixels })
	return roblox.Content.fromUri("rbxassetid://" .. #Load.pages)
end

local services = {
	AssetService = {
		CreateEditableImage = function(_, options)
			return {
				size = options.Size,
				WritePixelsBuffer = function(self, _, size, pixels)
					assert(buffer.len(pixels) == size.X * size.Y * 4, "pixel buffer does not match its size")
					self.pixels = pixels
				end,
				Destroy = function() end,
			}
		end,
		CreateDataModelContentAsync = function(_, image)
			return "Success", store(image)
		end,
		CreatePlatformContentAsync = function(_, image)
			Load.uploads += 1
			if Load.uploads == 1 then
				error({ Code = "RateLimited", RetryAfter = 0 })
			end
			return store(image)
		end,
	},
	ChangeHistoryService = {
		TryBeginRecording = function()
			return "recording"
		end,
		FinishRecording = function() end,
	},
	EncodingService = {
		DecompressBuffer = function(_, data)
			return buffer.fromstring(serde.decompress("zstd", buffer.tostring(data)))
		end,
	},
	Selection = {
		Set = function(_, items)
			Load.selection = items
		end,
	},
	StarterGui = Load.starterGui,
	StudioService = {},
}

local environment = {
	game = {
		GetService = function(_, name)
			return services[name] or error("No fake for service " .. name)
		end,
	},
	Content = setmetatable({
		fromObject = function(object)
			return object
		end,
	}, { __index = roblox.Content }),
	Enum = Enum,
	task = task,
	warn = function() end,
}
for _, name in
	{
		"Color3",
		"ColorSequence",
		"ColorSequenceKeypoint",
		"Font",
		"Instance",
		"NumberSequence",
		"NumberSequenceKeypoint",
		"UDim",
		"UDim2",
		"Vector2",
	}
do
	environment[name] = roblox[name]
end

local loaded = {}
function Load.module(name: string)
	if not loaded[name] then
		local path = "src/Logic/" .. name .. ".luau"
		local scope = table.clone(environment)
		scope.script = { Parent = setmetatable({}, {
			__index = function(_, sibling)
				return sibling
			end,
		}) }
		scope.require = Load.module
		loaded[name] = { luau.load(fs.readFile(path), { debugName = path, environment = scope })() }
	end
	return loaded[name][1]
end

return Load
