-- Opens a .fig archive, decodes its scene graph and lists the screens (top
-- level frames) that can be imported. Nothing is rendered here; see FigScene.
local Deflate = require(script.Parent.Deflate)
local Kiwi = require(script.Parent.Kiwi)

local FigParser = {}

local ZSTD_MAGIC = "\x28\xb5\x2f\xfd"
local MAX_ENTRY_BYTES = 512 * 1024 * 1024
local SCREEN_TYPES = { FRAME = true, SYMBOL = true, INSTANCE = true }

local function openArchive(data: string)
	local endRecord
	local cursor = math.max(1, #data - 65557)
	while true do
		local found = string.find(data, "PK\5\6", cursor, true)
		if not found then
			break
		end
		endRecord, cursor = found, found + 1
	end
	if not endRecord then
		error("This .fig ZIP archive is missing its central directory.")
	end
	local count = string.unpack("<I2", data, endRecord + 10)
	local position = string.unpack("<I4", data, endRecord + 16) + 1
	local entries = {}
	for _ = 1, count do
		if string.sub(data, position, position + 3) ~= "PK\1\2" then
			error("This .fig ZIP archive has a damaged central directory.")
		end
		local method = string.unpack("<I2", data, position + 10)
		local compressedSize, size, nameLength, extraLength, commentLength =
			string.unpack("<I4I4I2I2I2", data, position + 20)
		local offset = string.unpack("<I4", data, position + 42)
		entries[string.sub(data, position + 46, position + 45 + nameLength)] = {
			method = method,
			compressedSize = compressedSize,
			size = size,
			offset = offset,
		}
		position += 46 + nameLength + extraLength + commentLength
	end

	-- Entries are extracted on demand: most images belong to other screens.
	return function(name: string): string?
		local entry = entries[name]
		if not entry then
			return nil
		end
		if entry.size > MAX_ENTRY_BYTES then
			error(string.format("The .fig archive entry %s exceeds the 512 MB safety limit.", name))
		end
		local at = entry.offset + 1
		if string.sub(data, at, at + 3) ~= "PK\3\4" then
			error("This .fig ZIP archive has a damaged local entry.")
		end
		local nameLength, extraLength = string.unpack("<I2I2", data, at + 26)
		local start = at + 30 + nameLength + extraLength
		local contents = string.sub(data, start, start + entry.compressedSize - 1)
		if entry.method == 8 then
			contents = Deflate.decompress(contents, entry.size)
		elseif entry.method ~= 0 then
			error(string.format("Unsupported ZIP compression method %d in %s.", entry.method, name))
		end
		return contents
	end
end

local function decompressSegment(segment: string): buffer
	if string.sub(segment, 1, 4) == ZSTD_MAGIC then
		local EncodingService = game:GetService("EncodingService")
		return EncodingService:DecompressBuffer(buffer.fromstring(segment), Enum.CompressionAlgorithm.Zstd)
	end
	return buffer.fromstring(Deflate.decompress(segment))
end

function FigParser.guidKey(guid): string
	return guid.sessionID .. ":" .. guid.localID
end

local function countNodes(node): number
	local count = 1
	for _, child in node.children do
		count += countNodes(child)
	end
	return count
end

function FigParser.parse(data: string)
	local readEntry
	local canvas = data
	if string.sub(data, 1, 2) == "PK" then
		readEntry = openArchive(data)
		canvas = readEntry("canvas.fig")
			or readEntry("canvas")
			or error("This .fig archive does not contain canvas.fig.")
	end
	if string.sub(canvas, 1, 8) ~= "fig-kiwi" then
		error("This is not a Figma Design .fig file (missing fig-kiwi header).")
	end
	local segments = {}
	local position = 13
	while position + 3 <= #canvas and #segments < 2 do
		local length = string.unpack("<I4", canvas, position)
		segments[#segments + 1] = decompressSegment(string.sub(canvas, position + 4, position + 3 + length))
		position += 4 + length
	end
	if #segments < 2 then
		error("This .fig file is truncated.")
	end
	local message = Kiwi.readMessage(segments[2], Kiwi.readSchema(segments[1]))
	if not message.nodeChanges or #message.nodeChanges == 0 then
		error("This .fig file does not contain a scene graph.")
	end

	local nodes, ordered = {}, {}
	for _, node in message.nodeChanges do
		if node.guid then
			local key = FigParser.guidKey(node.guid)
			if node.phase == "REMOVED" then
				nodes[key] = nil
			else
				node.key = key
				node.children = {}
				if not nodes[key] then
					table.insert(ordered, key)
				end
				nodes[key] = node
			end
		end
	end
	for _, key in ordered do
		local node = nodes[key]
		local parent = node and node.parentIndex and nodes[FigParser.guidKey(node.parentIndex.guid)]
		if parent then
			table.insert(parent.children, node)
		end
	end
	for _, node in nodes do
		if #node.children > 1 then
			-- Fractional index strings sort children from back to front.
			table.sort(node.children, function(a, b)
				if a.parentIndex.position == b.parentIndex.position then
					return a.key < b.key
				end
				return a.parentIndex.position < b.parentIndex.position
			end)
		end
	end

	local document = {
		sourceType = "FIG",
		nodes = nodes,
		blobs = message.blobs or {},
		data = segments[2],
		readEntry = readEntry or function()
			return nil
		end,
		screens = {},
		warnings = {},
	}

	local pages = {}
	for _, key in ordered do
		local node = nodes[key]
		if node and node.type == "CANVAS" and not node.internalOnly and node.visible ~= false then
			table.insert(pages, node)
		end
	end
	table.sort(pages, function(a, b)
		return a.parentIndex.position < b.parentIndex.position
	end)
	if #pages == 0 then
		error("This .fig file does not contain a visible Figma page.")
	end

	local function addScreen(page, node, hidden: boolean)
		local size = node.size or { x = 0, y = 0 }
		table.insert(document.screens, {
			name = node.name or "Screen",
			pageName = page.name,
			width = math.floor(size.x + 0.5),
			height = math.floor(size.y + 0.5),
			layerCount = countNodes(node),
			hidden = hidden,
			roots = { node },
			frame = node,
		})
	end
	for _, page in pages do
		local loose, looseCount = {}, 0
		local function scan(children, hidden: boolean)
			for _, node in children do
				local isHidden = hidden or node.visible == false
				if node.type == "SECTION" then
					scan(node.children, isHidden)
				elseif SCREEN_TYPES[node.type] then
					addScreen(page, node, isHidden)
				elseif not isHidden and node.size then
					table.insert(loose, node)
					looseCount += countNodes(node)
				end
			end
		end
		scan(page.children, false)
		if #loose > 0 then
			table.insert(document.screens, {
				name = "Loose layers",
				pageName = page.name,
				width = 0,
				height = 0,
				layerCount = looseCount,
				hidden = false,
				roots = loose,
			})
		end
	end
	if #document.screens == 0 then
		error("This Figma file has no frames or layers to import.")
	end
	return document
end

return FigParser
