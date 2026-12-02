-- World dressing (StarterPlayerScripts.IsleWorldDress; docs/DEPTH-CONTRACT.md §59).
-- The server folds purely decorative primitives into one "IsleDress" string
-- attribute per Model (shared/WorldDress.lua has the format). This script
-- rebuilds them as client-local parts inside the same Model, so the forge,
-- the terrain dressing, the Sky Chart and the minimap see exactly what they saw
-- before. Local parts never collide (they never did), carry IsleDressLocal and
-- go with their Model. Under a ShapeOwnsModel host (tree trunk, lamp mast,
-- stall counter, outcrop) a rebuilt owned sibling follows the host's local
-- ShapeDone marker: hidden while its forged mesh stands, shown as the fallback
-- otherwise (the forge hides the siblings it finds itself; late ones follow here).
-- Nothing here touches the server or gameplay.
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local W = require(ReplicatedStorage:WaitForChild("AetherWorldDress"))
local Dress = {built = {}, watched = setmetatable({}, {__mode = "k"}), parts = 0}

local function clear(model)
	local rec = Dress.built[model]
	if not rec then return end
	Dress.built[model] = nil
	for _, c in ipairs(rec.conns) do pcall(function() c:Disconnect() end) end
	for _, p in ipairs(rec.parts) do
		Dress.parts -= 1
		pcall(p.Destroy, p)
	end
end
-- The ShapeOwnsModel host of a Model (one whose slot box the server recorded).
local function ownerOf(model)
	for _, c in ipairs(model:GetChildren()) do
		if c:IsA("BasePart") and c:GetAttribute("ShapeOwnsModel") == true and typeof(c:GetAttribute(W.OWN_BOX)) == "Vector3" then return c end
	end
	return nil
end
local function apply(model)
	clear(model)
	if not model.Parent then return end
	local records = W.decode(model:GetAttribute(W.ATTR))
	if #records == 0 then return end
	local parts = W.build(model, records)
	local rec = {parts = parts, conns = {}}
	Dress.built[model] = rec
	Dress.parts += #parts
	local host = ownerOf(model)
	if host then
		local owned = {}
		for i, p in ipairs(parts) do
			if records[i] and W.ownedSibling(records[i]) then table.insert(owned, p) end
		end
		if #owned > 0 then
			local function follow()
				local hide = if host:GetAttribute("ShapeDone") == true then 1 else 0
				for _, p in ipairs(owned) do pcall(function() p.LocalTransparencyModifier = hide end) end
			end
			follow()
			table.insert(rec.conns, host:GetAttributeChangedSignal("ShapeDone"):Connect(follow))
		end
	end
	table.insert(rec.conns, model.AncestryChanged:Connect(function()
		if not model:IsDescendantOf(workspace) then clear(model) end
	end))
end
local function watch(instance)
	if not instance:IsA("Model") or Dress.watched[instance] then return end
	Dress.watched[instance] = true
	-- Appended records (a home's rebuilt edge, a crew haven's new lamps) re-apply.
	instance:GetAttributeChangedSignal(W.ATTR):Connect(function() apply(instance) end)
	if instance:GetAttribute(W.ATTR) ~= nil then apply(instance) end
end
workspace.DescendantAdded:Connect(watch)
for _, instance in ipairs(workspace:GetDescendants()) do watch(instance) end
if IsleDressTest then IsleDressTest.dress = {built = Dress.built, apply = apply, clear = clear, stats = Dress} end
