-- Import workflow: open a design file, choose screens, then build them.
local ChangeHistoryService = game:GetService("ChangeHistoryService")
local Selection = game:GetService("Selection")
local StarterGui = game:GetService("StarterGui")
local StudioService = game:GetService("StudioService")

local AssetUploader = require(script.Parent.AssetUploader)
local FigParser = require(script.Parent.FigParser)
local FigScene = require(script.Parent.FigScene)
local LayerNames = require(script.Parent.LayerNames)
local PsdParser = require(script.Parent.PsdParser)
local PsdScene = require(script.Parent.PsdScene)
local SceneMerger = require(script.Parent.SceneMerger)
local UIBuilder = require(script.Parent.UIBuilder)

local DesignImporter = {}

-- Above this many 1024x1024 textures a screen gets heavy on phones.
local HEAVY_PAGE_COUNT = 16
local CANCELLED = "Import cancelled."

local function uniqueName(parent, preferred: string): string
	local name, suffix = preferred, 2
	while parent:FindFirstChild(name) do
		name = preferred .. suffix
		suffix += 1
	end
	return name
end

-- Asks for a file and lists its screens. Returns session, errorMessage.
function DesignImporter.open(onStatus)
	onStatus("Choose a .psd or .fig file.")
	local file = StudioService:PromptImportFileAsync({ "psd", "fig" })
	if not file then
		return nil, "No file chosen."
	end
	local fileName = file.Name
	onStatus(string.format("Reading %s…", fileName))
	local readOk, data = pcall(function()
		return file:GetBinaryContents()
	end)
	file:Destroy()
	if not readOk then
		return nil, "Studio could not read that file: " .. tostring(data)
	end
	return DesignImporter.openData(fileName, data)
end

function DesignImporter.openData(fileName: string, data: string)
	local isFig = string.lower(string.match(fileName, "%.([^%.]+)$") or "") == "fig"
	local baseName = string.gsub(fileName, "%.[^%.]+$", "")
	local ok, document = pcall(if isFig then FigParser.parse else PsdParser.parse, data)
	if not ok then
		return nil, tostring(document)
	end
	local screens
	if isFig then
		screens = document.screens
	else
		screens = {
			{ name = baseName, width = document.width, height = document.height, layerCount = #document.layers },
		}
	end
	return {
		fileName = fileName,
		sourceType = if isFig then "FIG" else "PSD",
		document = document,
		screens = screens,
	}
end

-- Imports the given screens. `options`:
--   layerCollectorClass  "ScreenGui" | "SurfaceGui" | "BillboardGui"
--   responsiveMode       "PreserveAspect" | "Adaptive"
--   imageStorage         "Preview" | "Permanent"
--   mergeArtwork         combine neighboring pictures into one
--   editableText         use TextLabels where Roblox has the same font
--   isCancelled          function polled while working
-- Returns success, message, roots.
function DesignImporter.import(session, screens, options, onProgress)
	local storage = options.imageStorage or AssetUploader.PREVIEW
	local roots, warnings, failures = {}, {}, {}
	local layerCount, pageCount = 0, 0
	local cancelled = false

	for position, screen in screens do
		local prefix = if #screens > 1 then string.format("%s (%d of %d): ", screen.name, position, #screens) else ""
		local function progress(message: string, current: number, total: number)
			if options.isCancelled and options.isCancelled() then
				error(CANCELLED, 0)
			end
			onProgress(prefix .. message, (position - 1 + current / math.max(1, total)) / #screens)
		end
		local ok, problem = pcall(function()
			local sceneOptions = { editableText = options.editableText ~= false, progress = progress }
			local scene = if session.sourceType == "FIG"
				then FigScene.build(session.document, screen, sceneOptions)
				else PsdScene.build(session.document, sceneOptions)
			if options.mergeArtwork then
				SceneMerger.merge(scene)
			end
			local name = LayerNames.instanceName(screen.name, "ImportedUI")
			local pages, placements = AssetUploader.pack(UIBuilder.collectArt(scene), progress)
			local contents = AssetUploader.publish(pages, storage, name, progress)

			-- Only the instances are recorded, so one Undo removes the screen.
			local recording = ChangeHistoryService:TryBeginRecording("UIImporterProImport", "Import " .. screen.name)
			if not recording then
				error("Studio could not start an undo step. Stop Play mode and try again.", 0)
			end
			local built, result = pcall(UIBuilder.build, scene, { placements = placements, contents = contents }, {
				name = uniqueName(StarterGui, name),
				sourceType = session.sourceType,
				layerCollectorClass = options.layerCollectorClass,
				responsiveMode = options.responsiveMode,
				imageStorage = storage,
			})
			if not built then
				ChangeHistoryService:FinishRecording(recording, Enum.FinishRecordingOperation.Cancel)
				error(result, 0)
			end
			-- Several full-screen menus would cover each other in the viewport.
			if #roots > 0 and result.root:IsA("ScreenGui") then
				result.root.Enabled = false
			end
			result.root.Parent = StarterGui
			ChangeHistoryService:FinishRecording(recording, Enum.FinishRecordingOperation.Commit)

			table.insert(roots, result.root)
			layerCount += scene.layerCount
			pageCount += #pages
			for _, warning in scene.warnings do
				table.insert(warnings, screen.name .. ": " .. warning)
			end
			if #pages > HEAVY_PAGE_COUNT and not options.mergeArtwork then
				table.insert(
					warnings,
					string.format(
						"%s: uses %d textures (about %d MB). Turn on 'Merge pictures' for phones.",
						screen.name,
						#pages,
						#pages * 4
					)
				)
			end
		end)
		if not ok then
			if problem == CANCELLED then
				cancelled = true
				break
			end
			table.insert(failures, screen.name .. ": " .. tostring(problem))
		end
	end

	if #roots > 0 then
		Selection:Set(roots)
	end
	for _, warning in warnings do
		warn("[UI Importer Pro] " .. warning)
	end
	for _, failure in failures do
		warn("[UI Importer Pro] Failed: " .. failure)
	end
	if #roots == 0 then
		return false, if cancelled then CANCELLED else failures[1] or "Nothing was selected.", roots
	end

	local message =
		string.format("Imported %d screen(s), %d layers, %d texture(s) into StarterGui.", #roots, layerCount, pageCount)
	if #roots > 1 and (options.layerCollectorClass or "ScreenGui") == "ScreenGui" then
		message ..= " Only the first is Enabled."
	end
	if storage == AssetUploader.PREVIEW then
		message ..= " Images are a preview and can disappear when the place is reopened; use Upload to keep them."
	end
	if cancelled then
		message ..= " The rest was cancelled."
	end
	if #failures > 0 then
		message ..= string.format(" %d screen(s) failed.", #failures)
	end
	if #warnings + #failures > 0 then
		message ..= string.format(" %d note(s) in Output.", #warnings + #failures)
	end
	return #failures == 0, message, roots
end

return DesignImporter
