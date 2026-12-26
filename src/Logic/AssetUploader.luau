-- Packs artwork into shared texture pages and stores the pages in Roblox.
local AssetService = game:GetService("AssetService")

local Raster = require(script.Parent.Raster)
local Yield = require(script.Parent.Yield)

local AssetUploader = {}

local PAGE_SIZE = 1024
-- One duplicated pixel around every picture stops neighbors bleeding in.
local PADDING = 1
local MAX_TILE = PAGE_SIZE - PADDING * 2
local MAX_ATTEMPTS = 6

AssetUploader.PREVIEW = "Preview"
AssetUploader.PERMANENT = "Permanent"

local function sameImage(a, b): boolean
	if a.w ~= b.w or a.h ~= b.h then
		return false
	end
	for offset = 0, buffer.len(a.data) - 4, 4 do
		if buffer.readu32(a.data, offset) ~= buffer.readu32(b.data, offset) then
			return false
		end
	end
	return true
end

local function fingerprint(image): string
	local hash = 0
	local length = buffer.len(image.data)
	for offset = 0, length - 4, math.max(1, length // 16384) * 4 do
		hash = (hash * 31 + buffer.readu32(image.data, offset)) % 4294967291
	end
	return string.format("%d:%d:%d", image.w, image.h, hash)
end

-- Copies one tile plus its padding; samples outside the picture are clamped.
local function copyTile(page, tile)
	local source, target = tile.source, page.data
	for row = -PADDING, tile.h + PADDING - 1 do
		local y = math.clamp(tile.sy + row, 0, source.h - 1)
		local targetRow = (tile.v + row) * PAGE_SIZE
		local sourceRow = y * source.w
		buffer.copy(target, (targetRow + tile.u) * 4, source.data, (sourceRow + tile.sx) * 4, tile.w * 4)
		for pad = 1, PADDING do
			local left = math.max(0, tile.sx - pad)
			local right = math.min(source.w - 1, tile.sx + tile.w - 1 + pad)
			buffer.copy(target, (targetRow + tile.u - pad) * 4, source.data, (sourceRow + left) * 4, 4)
			buffer.copy(target, (targetRow + tile.u + tile.w - 1 + pad) * 4, source.data, (sourceRow + right) * 4, 4)
		end
	end
end

-- Returns pages { w, h, data } and a map from each image to its placements:
-- { page, u, v, uw, vh, left, top, width, height } (the latter as 0..1 of it).
function AssetUploader.pack(images, progress)
	local placements, known, tiles = {}, {}, {}
	for index, image in images do
		Yield.check()
		if progress then
			progress("Packing artwork", index, #images)
		end
		local key = fingerprint(image)
		known[key] = known[key] or {}
		local original
		for _, candidate in known[key] do
			if sameImage(candidate, image) then
				original = candidate
				break
			end
		end
		if original then
			placements[image] = placements[original]
			continue
		end
		table.insert(known[key], image)
		local list = {}
		placements[image] = list
		local small = Raster.compact(image)
		Raster.bleed(small)
		for sy = 0, small.h - 1, MAX_TILE do
			for sx = 0, small.w - 1, MAX_TILE do
				local w, h = math.min(MAX_TILE, small.w - sx), math.min(MAX_TILE, small.h - sy)
				local placement = {
					uw = w,
					vh = h,
					left = sx / small.w,
					top = sy / small.h,
					width = w / small.w,
					height = h / small.h,
				}
				table.insert(list, placement)
				table.insert(
					tiles,
					{ source = small, sx = sx, sy = sy, w = w, h = h, order = #tiles, placement = placement }
				)
			end
		end
	end

	table.sort(tiles, function(a, b)
		return if a.h == b.h then a.order < b.order else a.h > b.h
	end)
	local pages = {}
	for _, tile in tiles do
		Yield.check()
		local width, height = tile.w + PADDING * 2, tile.h + PADDING * 2
		local target, shelf
		for _, page in pages do
			for _, candidate in page.shelves do
				if candidate.h >= height and candidate.used + width <= PAGE_SIZE then
					target, shelf = page, candidate
					break
				end
			end
			if not shelf and page.h + height <= PAGE_SIZE then
				target, shelf = page, { y = page.h, h = height, used = 0 }
				table.insert(page.shelves, shelf)
				page.h += height
			end
			if shelf then
				break
			end
		end
		if not shelf then
			shelf = { y = 0, h = height, used = 0 }
			target = {
				index = #pages + 1,
				w = PAGE_SIZE,
				h = height,
				shelves = { shelf },
				data = buffer.create(PAGE_SIZE * PAGE_SIZE * 4),
			}
			table.insert(pages, target)
		end
		tile.u, tile.v = shelf.used + PADDING, shelf.y + PADDING
		shelf.used += width
		tile.placement.page, tile.placement.u, tile.placement.v = target.index, tile.u, tile.v
		copyTile(target, tile)
	end
	return pages, placements
end

local function readField(value, name: string)
	local ok, result = pcall(function()
		return value[name]
	end)
	return if ok then result else nil
end

local function uploadPermanently(editableImage, name: string)
	local lastError
	for attempt = 1, MAX_ATTEMPTS do
		local ok, result = pcall(function()
			return AssetService:CreatePlatformContentAsync(editableImage, Enum.AssetType.Image, { Name = name })
		end)
		if ok then
			return result
		end
		lastError = result
		local code = readField(result, "Code")
		if code == "RateLimited" or (code == "UploadFailed" and readField(result, "Retryable")) then
			task.wait(tonumber(readField(result, "RetryAfter")) or 2 ^ attempt)
		elseif code == "NotAllowed" then
			error("Roblox did not allow the upload. Accept the permission prompt, then import again.", 0)
		else
			break
		end
	end

	-- Older Studio versions only have the previous upload method.
	local ok, status, assetId = pcall(function()
		return AssetService:CreateAssetAsync(editableImage, Enum.AssetType.Image, { Name = name })
	end)
	if ok and status == Enum.CreateAssetResult.Success then
		return Content.fromUri("rbxassetid://" .. tostring(assetId))
	end
	error(
		string.format(
			"Roblox could not upload the artwork (%s; %s). Sign in to Studio, or choose Preview storage.",
			tostring(readField(lastError, "Message") or lastError),
			tostring(status)
		),
		0
	)
end

local function storeInSession(editableImage)
	local ok, status, content = pcall(function()
		return AssetService:CreateDataModelContentAsync(Content.fromObject(editableImage))
	end)
	if not ok or status ~= Enum.CreateContentResult.Success then
		error("Studio could not store the artwork: " .. tostring(if ok then content or status else status), 0)
	end
	return content
end

-- Stores every page and returns one Content value per page.
function AssetUploader.publish(pages, mode: string, name: string, progress)
	local contents = table.create(#pages)
	for index, page in pages do
		if progress then
			progress(if mode == AssetUploader.PERMANENT then "Uploading images" else "Storing images", index, #pages)
		end
		local size = Vector2.new(page.w, page.h)
		local editableImage = AssetService:CreateEditableImage({ Size = size })
		if not editableImage then
			error("Studio is out of image memory. Close other image tools, or import fewer screens at once.", 0)
		end
		local pixels = page.data
		if buffer.len(pixels) ~= page.w * page.h * 4 then
			pixels = buffer.create(page.w * page.h * 4)
			buffer.copy(pixels, 0, page.data, 0, page.w * page.h * 4)
		end
		local ok, result = pcall(function()
			editableImage:WritePixelsBuffer(Vector2.zero, size, pixels)
			if mode == AssetUploader.PERMANENT then
				return uploadPermanently(editableImage, string.sub(string.format("%s %d", name, index), 1, 50))
			end
			return storeInSession(editableImage)
		end)
		editableImage:Destroy()
		if not ok then
			error(result, 0)
		end
		contents[index] = result
		page.data = nil
	end
	return contents
end

return AssetUploader
