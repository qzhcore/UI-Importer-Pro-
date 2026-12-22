local roblox = require("@lune/roblox")
local loader = require("./ModuleLoader")
local passed = 0
local function expect(condition, message)
	return assert(condition, message or "Expectation failed; see named review regression case")
end
local function destroyed(instance)
	local ok = pcall(function()
		instance:GetChildren()
	end)
	return not ok
end
local function test(name, callback)
	local ok, message = pcall(callback)
	expect(ok, name .. ": " .. tostring(message))
	passed += 1
	print("PASS " .. name)
end
local function payload()
	return {
		schemaVersion = 1,
		documentId = "review-fixture",
		width = 400,
		height = 300,
		tree = {
			{ id = "title", name = "Title", width = 200, height = 40, text = "Before", suggestedRole = "TextLabel" },
			{
				id = "art",
				name = "Art",
				width = 1,
				height = 1,
				pixels = buffer.create(4),
				suggestedRole = "ImageLabel",
			},
		},
	}
end
local function harness()
	local state = {
		builds = {},
		recordings = 0,
		finishes = {},
		selected = {},
		warnings = {},
		data = payload(),
		destroyedFiles = 0,
	}
	state.parent = roblox.Instance.new("Folder")
	state.parent.Name = "StarterGui"
	local services = {
		StarterGui = state.parent,
		Selection = {
			Get = function()
				return state.selected
			end,
			Set = function(_, value)
				state.selected = value
			end,
		},
		HttpService = {
			JSONDecode = function()
				return state.data
			end,
		},
		StudioService = {
			PromptImportFileAsync = function()
				if state.cancelPicker then
					return nil
				end
				return {
					Name = "Fixture.json",
					Size = 2,
					GetBinaryContents = function()
						return "{}"
					end,
					Destroy = function()
						state.destroyedFiles += 1
					end,
				}
			end,
		},
		ChangeHistoryService = {
			TryBeginRecording = function()
				state.recordings += 1
				return "recording"
			end,
			FinishRecording = function(_, _, operation)
				table.insert(state.finishes, operation)
				if state.failCommit and operation == roblox.Enum.FinishRecordingOperation.Commit then
					error("Commit failed")
				end
			end,
		},
	}
	state.game = {
		Name = "TestPlace",
		PlaceId = 0,
		GetService = function(_, name)
			return expect(services[name], name)
		end,
	}
	local globals = setmetatable({
		game = state.game,
		warn = function(message)
			table.insert(state.warnings, message)
		end,
	}, { __index = roblox })
	local contentHolder = roblox.Instance.new("ImageLabel")
	local content = contentHolder.ImageContent
	contentHolder:Destroy()
	local modules = loader(globals, {
		AssetUploader = {
			countTiles = function(layer)
				return if layer.pixels then 1 else 0
			end,
			createLayerContent = function(layer, _, job, options)
				expect(layer.pixels and buffer.len(layer.pixels) == 4, "Preview consumed source pixels")
				table.insert(state.builds, options.imageStorage or "Session")
				if state.onBuild then
					state.onBuild(options)
				end
				if options.imageStorage == "RobloxAsset" then
					table.insert(job.uploadedAssets, { id = 123, name = "Test" })
				end
				return { { content = content, x = 0, y = 0, width = 1, height = 1 } }
			end,
		},
	})
	state.modules = modules
	state.job = modules("ImportJob").new()
	function state.run(options)
		options = table.clone(options or {})
		options.job = state.job
		return modules("DesignImporter").promptAndImport(nil, options)
	end
	function state.seed()
		local success, message, result = state.run()
		expect(success, message)
		state.root = result.root
		state.builds, state.finishes, state.recordings = {}, {}, 0
		state.job = modules("ImportJob").new()
		state.data.tree[1].text = "After"
		return state.root
	end
	return state
end

test("cancelled review creates no import, undo entry, or upload", function()
	local h = harness()
	local preview
	local success, message = h.run({
		imageStorage = "RobloxAsset",
		reviewCallback = function(result, context)
			preview = result.root
			expect(preview.Parent == nil and #h.parent:GetChildren() == 0)
			expect(h.recordings == 0 and #h.job.uploadedAssets == 0)
			expect(context.imageStorage == "RobloxAsset" and context.placeName == "TestPlace")
			return false
		end,
	})
	expect(not success and message == "Import cancelled.")
	expect(#h.parent:GetChildren() == 0 and destroyed(preview))
	expect(h.recordings == 0 and #h.builds == 1 and h.builds[1] == "Session" and h.destroyedFiles == 1)
	h.parent:Destroy()
end)

test("approved upload builds temporary artwork first and preserves source pixels for upload", function()
	local h = harness()
	local preview
	local success, message, result = h.run({
		imageStorage = "RobloxAsset",
		assetOwner = "User",
		reviewCallback = function(staged, context)
			preview = staged.root
			expect(h.recordings == 0 and #h.builds == 1 and context.assetOwner == "User")
			return true
		end,
	})
	expect(success, message)
	expect(#h.builds == 2 and h.builds[1] == "Session" and h.builds[2] == "RobloxAsset")
	expect(destroyed(preview) and result.root ~= preview and result.root.Parent == h.parent)
	expect(result.root:GetAttribute("UIImporterImageStorage") == "RobloxAsset")
	expect(h.recordings == 1 and #h.finishes == 1 and h.finishes[1] == roblox.Enum.FinishRecordingOperation.Commit)
	expect(buffer.len(h.data.tree[2].pixels) == 4)
	h.parent:Destroy()
end)

test("session approval commits the reviewed instance without rebuilding", function()
	local h = harness()
	local preview
	local success, message, result = h.run({
		reviewCallback = function(staged)
			preview = staged.root
			return true
		end,
	})
	expect(success, message)
	expect(result.root == preview and #h.builds == 1 and #h.job.uploadedAssets == 0)
	h.parent:Destroy()
end)

test("review errors release staging without starting an undo recording", function()
	local h = harness()
	local preview
	local success, message = h.run({
		reviewCallback = function(result)
			preview = result.root
			error("Review unavailable")
		end,
	})
	expect(not success and string.find(message, "Review unavailable", 1, true))
	expect(destroyed(preview) and h.recordings == 0 and #h.parent:GetChildren() == 0)
	h.parent:Destroy()
end)

test("cancellation while review is open wins over a late approval", function()
	local h = harness()
	local success = h.run({
		imageStorage = "RobloxAsset",
		reviewCallback = function(_, _, job)
			job:cancel()
			return true
		end,
	})
	expect(not success and h.recordings == 0 and #h.job.uploadedAssets == 0)
	h.parent:Destroy()
end)

test("switching place during review aborts before uploads and mutations", function()
	local h = harness()
	local success, message = h.run({
		imageStorage = "RobloxAsset",
		reviewCallback = function()
			h.game.PlaceId = 42
			return true
		end,
	})
	expect(not success and string.find(message, "place changed", 1, true))
	expect(#h.builds == 1 and h.recordings == 0)
	h.parent:Destroy()
end)

test("reviewed re-import keeps scripts, identity, and developer edits to untracked children", function()
	local h = harness()
	local root = h.seed()
	local title = root:FindFirstChild("Title", true)
	local custom = roblox.Instance.new("LocalScript")
	custom.Source = "return 'keep me'"
	custom.Parent = title
	local success, message = h.run({
		reimportSelected = true,
		reviewCallback = function(_, context)
			expect(context.reimport and context.matched > 0 and context.added == 0)
			expect(title.Text == "Before" and h.recordings == 0)
			title:SetAttribute("DeveloperValue", 42)
			local config = roblox.Instance.new("Configuration")
			config.Parent = title
			return true
		end,
	})
	expect(success, message)
	expect(root:FindFirstChild("Title", true) == title and title.Text == "After")
	expect(
		custom.Parent == title and custom.Source == "return 'keep me'" and title:GetAttribute("DeveloperValue") == 42
	)
	h.parent:Destroy()
end)

test("moved tracked objects invalidate review before uploads", function()
	local h = harness()
	local root = h.seed()
	local title = root:FindFirstChild("Title", true)
	local success, message = h.run({
		reimportSelected = true,
		imageStorage = "RobloxAsset",
		reviewCallback = function()
			title.Parent = root
			return true
		end,
	})
	expect(not success and string.find(message, "changed during review", 1, true))
	expect(title.Text == "Before" and h.recordings == 0 and #h.job.uploadedAssets == 0)
	h.parent:Destroy()
end)

test("hierarchy changes during yielding upload also abort without overwriting developer edits", function()
	local h = harness()
	local root = h.seed()
	local title = root:FindFirstChild("Title", true)
	h.onBuild = function(options)
		if options.imageStorage == "RobloxAsset" then
			title.Parent = root
		end
	end
	local success, message = h.run({
		reimportSelected = true,
		imageStorage = "RobloxAsset",
		reviewCallback = function()
			return true
		end,
	})
	expect(not success and string.find(message, "uploaded image asset(s) remain", 1, true))
	expect(title.Text == "Before" and h.recordings == 0 and #h.parent:GetChildren() == 1)
	h.parent:Destroy()
end)

test("failed undo commit rolls back a reviewed update", function()
	local h = harness()
	local root = h.seed()
	local title = root:FindFirstChild("Title", true)
	h.failCommit = true
	local success = h.run({
		reimportSelected = true,
		reviewCallback = function()
			return true
		end,
	})
	expect(not success and title.Text == "Before" and #h.parent:GetChildren() == 1)
	expect(h.finishes[#h.finishes] == roblox.Enum.FinishRecordingOperation.Cancel)
	h.parent:Destroy()
end)

test("picker cancellation does not enter review", function()
	local h = harness()
	h.cancelPicker = true
	local success = h.run({
		reviewCallback = function()
			error("Unexpected review")
		end,
	})
	expect(not success and h.recordings == 0 and #h.builds == 0 and h.destroyedFiles == 0)
	h.parent:Destroy()
end)

test("added tracked objects invalidate a pending plan but untracked custom content does not", function()
	local h = harness()
	local root = h.seed()
	local success, message = h.run({
		reimportSelected = true,
		reviewCallback = function()
			local injected = roblox.Instance.new("Frame")
			injected:SetAttribute("DesignUID", "new-developer-tracked-node")
			injected.Parent = root.Canvas
			return true
		end,
	})
	expect(not success and string.find(message, "changed during review", 1, true))
	expect(h.recordings == 0)
	h.parent:Destroy()
end)

test("a new name collision aborts before uploading to the reviewed destination", function()
	local h = harness()
	local success, message = h.run({
		imageStorage = "RobloxAsset",
		reviewCallback = function(result)
			local collision = roblox.Instance.new("ScreenGui")
			collision.Name = result.root.Name
			collision.Parent = h.parent
			return true
		end,
	})
	expect(not success and string.find(message, "destination name", 1, true), message)
	expect(h.recordings == 0 and #h.job.uploadedAssets == 0 and #h.parent:GetChildren() == 1)
	h.parent:Destroy()
end)

test("replaced tracked instances invalidate review even when their IDs match", function()
	local h = harness()
	local root = h.seed()
	local success, message = h.run({
		reimportSelected = true,
		reviewCallback = function()
			local title = root:FindFirstChild("Title", true)
			local replacement = title:Clone()
			replacement.Parent = title.Parent
			title:Destroy()
			return true
		end,
	})
	expect(not success and string.find(message, "changed during review", 1, true), message)
	expect(root:FindFirstChild("Title", true).Text == "Before" and h.recordings == 0)
	h.parent:Destroy()
end)

print(string.format("All %d review workflow regression tests passed.", passed))
