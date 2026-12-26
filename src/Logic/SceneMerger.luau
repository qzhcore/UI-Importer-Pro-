-- Optional: turns groups that contain nothing but pictures into one picture,
-- for screens where fewer objects matter more than editing every layer.
local LayerNames = require(script.Parent.LayerNames)
local Raster = require(script.Parent.Raster)
local Yield = require(script.Parent.Yield)

local SceneMerger = {}

local function isPicture(node): boolean
	return node.kind == "IMAGE" and node.art ~= nil and node.visible ~= false and not LayerNames.explicitRole(node.name)
end

local function flatten(name: string, pictures)
	local area
	for _, picture in pictures do
		area = Raster.union(area, picture.art)
	end
	local merged = Raster.image(area.x, area.y, area.w, area.h)
	for _, picture in pictures do
		Raster.over(merged, picture.art)
	end
	local result = table.clone(pictures[1])
	result.name, result.art, result.children = name, merged, {}
	result.originalText, result.originalFont = nil, nil
	return result
end

local function mergeChildren(children)
	local result, run = {}, {}
	local function flush()
		if #run > 1 then
			table.insert(result, flatten(run[1].name, run))
		elseif run[1] then
			table.insert(result, run[1])
		end
		table.clear(run)
	end
	for _, child in children do
		Yield.check()
		child = SceneMerger.mergeNode(child)
		if isPicture(child) and not LayerNames.isButton(child.name) then
			table.insert(run, child)
		else
			flush()
			table.insert(result, child)
		end
	end
	flush()
	return result
end

function SceneMerger.mergeNode(node)
	if #node.children == 0 then
		return node
	end
	node.children = mergeChildren(node.children)
	local only = node.children[1]
	if
		#node.children == 1
		and isPicture(only)
		and not node.shape
		and not node.text
		and node.visible ~= false
		and not LayerNames.explicitRole(node.name)
	then
		if node.groupOpacity then
			Raster.scaleAlpha(only.art, node.groupOpacity)
		end
		local pictures = if node.art then { { art = node.art, name = node.name }, only } else { only }
		local merged = flatten(node.name, pictures)
		node.kind, node.art, node.children, node.groupOpacity = "IMAGE", merged.art, {}, nil
	end
	return node
end

function SceneMerger.merge(scene)
	scene.children = mergeChildren(scene.children)
end

return SceneMerger
