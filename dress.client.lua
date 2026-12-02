--!strict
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
--   * QC L4: parts are paired with the record they were built from.
--   * QC L5: a Model that leaves the workspace is forgotten (parts and
--     connections); when it comes back it is watched and rebuilt again.
--   * QC L6: appended records (a crew haven's new lamps) build only the new
--     records; any other change rebuilds the Model.
--   * QC L7: each built Model gets the local attribute IsleDressBuilt, so
--     terrain.client.lua's first plan of an island waits for its dressing.
-- Nothing here touches the server or gameplay.
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local W: any = require(ReplicatedStorage:WaitForChild("AetherWorldDress") :: any)
local Dress: any = {built = {}, watched = {}, parts = 0}

local function clear(model: any)
	local rec = Dress.built[model]
	if not rec then return end
	Dress.built[model] = nil
	for _, c in ipairs(rec.conns) do pcall(function() c:Disconnect() end) end
	for _, pair in ipairs(rec.pairs) do
		Dress.parts -= 1
		pcall(function() pair.part:Destroy() end)
	end
	pcall(function() model:SetAttribute(W.BUILT, nil) end)
end
-- The ShapeOwnsModel host of a Model (one whose slot box the server recorded).
local function ownerOf(model: any): any
	for _, c in ipairs(model:GetChildren()) do
		if c:IsA("BasePart") and c:GetAttribute("ShapeOwnsModel") == true and typeof(c:GetAttribute(W.OWN_BOX)) == "Vector3" then return c end
	end
	return nil
end
-- Owned siblings follow the host's ShapeDone marker.
local function follow(rec: any, model: any, newPairs: {any})
	local host = ownerOf(model)
	if not host then return end
	for _, pair in ipairs(newPairs) do
		if W.ownedSibling(pair.record) then table.insert(rec.owned, pair.part) end
	end
	local function sync()
		local hide = if host:GetAttribute("ShapeDone") == true then 1 else 0
		for _, p in ipairs(rec.owned) do pcall(function() p.LocalTransparencyModifier = hide end) end
	end
	sync()
	if not rec.following and #rec.owned > 0 then
		rec.following = true
		table.insert(rec.conns, host:GetAttributeChangedSignal("ShapeDone"):Connect(sync))
	end
end
local function apply(model: any)
	if not model.Parent or not model:IsDescendantOf(workspace) then clear(model) return end
	local text = model:GetAttribute(W.ATTR)
	local rec = Dress.built[model]
	-- QC L6: only the appended records when the value grew by records.
	local extra = rec and W.appended(rec.text, text)
	if rec and extra then
		local newPairs = W.build(model, extra)
		for _, pair in ipairs(newPairs) do table.insert(rec.pairs, pair) end
		Dress.parts += #newPairs
		rec.text = text
		follow(rec, model, newPairs)
		return
	end
	clear(model)
	local records = W.decode(text)
	if #records == 0 then return end
	local built = W.build(model, records)
	rec = {pairs = built, owned = {}, conns = {}, text = text, following = false}
	Dress.built[model] = rec
	Dress.parts += #built
	follow(rec, model, built)
	pcall(function() model:SetAttribute(W.BUILT, true) end)
end
local function forget(model: any)
	local conns = Dress.watched[model]
	Dress.watched[model] = nil
	if type(conns) == "table" then for _, c in ipairs(conns) do pcall(function() c:Disconnect() end) end end
	clear(model)
end
local function watch(instance: Instance)
	if not instance:IsA("Model") or Dress.watched[instance] then return end
	local model: any = instance
	local conns = {}
	Dress.watched[model] = conns
	-- Appended records (a home's rebuilt edge, a crew haven's new lamps) re-apply.
	table.insert(conns, model:GetAttributeChangedSignal(W.ATTR):Connect(function() apply(model) end))
	-- QC L5: leaving the workspace forgets it; DescendantAdded watches it again on return.
	table.insert(conns, model.AncestryChanged:Connect(function()
		if not model:IsDescendantOf(workspace) then forget(model) end
	end))
	if model:GetAttribute(W.ATTR) ~= nil then apply(model) end
end
workspace.DescendantAdded:Connect(watch)
for _, instance in ipairs(workspace:GetDescendants()) do watch(instance) end
Dress.apply, Dress.clear, Dress.forget = apply, clear, forget
-- Test / tooling hook.
local api = Instance.new("BindableFunction")
api.Name = "IsleWorldDressApi"
api.OnInvoke = function() return Dress end
api.Parent = script
