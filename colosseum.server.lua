-- Sky Colosseum arenas (docs/DEPTH-CONTRACT.md §58). Builds Data.Duel.SLOTS
-- parallel arena slots once, at server start, far off the archipelago
-- (Data.Duel.ORIGIN, Data.Duel.SPACING apart). Everything here is static and
-- anchored; the duels themselves (challenges, teleports, hits, results) live in
-- the Sky Colosseum block of server.server.lua, which reads the same geometry
-- from Data.Duel (spawn marks, the floor bound, the spectator gallery).
--
-- Each slot (Data.Duel.PART_BUDGET = 7 parts; QC M8: the arenas share the 4000-part
-- static world budget):
--   * the duelling floor: an 80-stud collidable cylinder (the fallback) forged as
--     ColosseumFloor (marble, tinted sigil and inlays, the fighters' marks)
--   * the spectator ring and keel: a Stands model whose invisible host is forged
--     as ColosseumStands (ShapeOwnsModel) over 4 collidable promenade plates at
--     Data.Duel.GALLERY_Y (hidden locally once the ring mesh exists)
--   * the colonnade: one invisible host forged as ColosseumPillars (8 brazier
--     pillars on the first bench, 4 banners in the slot colour), with a warm
--     light at every fire bowl (Attachments, not parts)
-- Meshes are forged on each client by forge.client.lua (smooth, never low-poly);
-- no part here is ever replicated per player.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Data = require(ReplicatedStorage:WaitForChild("AetherData"))
local DU = Data.Duel

local V = Vector3.new
local MARBLE = Color3.fromRGB(233, 225, 214)
local STONE = Color3.fromRGB(126, 129, 124)

local function hex(h) return Color3.fromRGB(tonumber(string.sub(h, 1, 2), 16), tonumber(string.sub(h, 3, 4), 16), tonumber(string.sub(h, 5, 6), 16)) end
local function part(parent, name, size, cframe, color, collide, material)
	local p = Instance.new("Part")
	p.Name = name
	p.Anchored = true
	p.Size = size
	p.CFrame = cframe
	p.Color = color
	p.CanCollide = collide
	p.Material = material or Enum.Material.SmoothPlastic
	p.TopSurface, p.BottomSurface = Enum.SurfaceType.Smooth, Enum.SurfaceType.Smooth
	p.Parent = parent
	return p
end
-- An invisible slot box the forge fills with a catalog shape.
local function slot(parent, name, size, cframe, shape, tint, fit)
	local p = part(parent, name, size, cframe, MARBLE, false)
	p.Transparency, p.CastShadow, p.CanQuery, p.CanTouch = 1, false, false, false
	p:SetAttribute("Shape", shape)
	if tint then p:SetAttribute("Tint", tint) end
	if fit then p:SetAttribute("ShapeFit", fit) end
	return p
end

local function buildSlot(root, i)
	local c = DU.slotCenter(i)
	local centre = V(c.x, c.y, c.z)
	local tint = hex(DU.SLOT_COLORS[(i - 1) % #DU.SLOT_COLORS + 1])
	local model = Instance.new("Model")
	model.Name = "Arena" .. i
	model:SetAttribute("ArenaSlot", i)
	model.Parent = root
	-- Floor: the top of the cylinder is the duelling surface (DU.FLOOR_TOP above the centre).
	local floor = part(model, "Floor", V(4, DU.FLOOR_RADIUS * 2, DU.FLOOR_RADIUS * 2),
		CFrame.new(centre + V(0, DU.FLOOR_TOP - 2, 0)) * CFrame.Angles(0, 0, math.pi / 2), MARBLE, true, Enum.Material.Marble)
	floor.Shape = Enum.PartType.Cylinder
	floor:SetAttribute("Shape", "ColosseumFloor")
	floor:SetAttribute("Tint", tint)
	-- Spectator ring and keel: one forged ring over the walkable promenade plates.
	local stands = Instance.new("Model")
	stands.Name = "Stands"
	stands.Parent = model
	local host = slot(stands, "Ring", V(DU.STAND_OUTER * 2, 56, DU.STAND_OUTER * 2), CFrame.new(centre + V(0, (19 - 37) / 2, 0)), "ColosseumStands", tint)
	host:SetAttribute("ShapeOwnsModel", true)
	for k = 1, DU.WALKWAY do
		local a = DU.plateAngle(k)
		local at = centre + V(math.cos(a) * DU.PROMENADE_MID, DU.GALLERY_Y - 0.5, math.sin(a) * DU.PROMENADE_MID)
		part(stands, "Promenade" .. k, V(71 - 62.6 - 0.4, 1, DU.PROMENADE_LEN), CFrame.lookAt(at, V(centre.X, at.Y, centre.Z)) * CFrame.Angles(0, math.pi / 2, 0),
			MARBLE, true, Enum.Material.Marble)
	end
	-- Colonnade: eight brazier pillars and four banners in one forged mesh.
	local colonnade = slot(model, "Colonnade", V(108, 22, 108), CFrame.new(centre + V(0, 14, 0)), "ColosseumPillars", tint)
	for k = 1, DU.PILLARS do
		local a = (k - 1) * 2 * math.pi / DU.PILLARS + math.pi / DU.PILLARS
		local glow = Instance.new("Attachment")
		glow.Name = "Brazier" .. k
		glow.Position = V(math.cos(a) * 52, 25.4 - 14, math.sin(a) * 52)
		glow.Parent = colonnade
		local light = Instance.new("PointLight")
		light.Color, light.Brightness, light.Range, light.Shadows = Color3.fromRGB(255, 170, 90), 2.2, 22, false
		light.Parent = glow
	end
	return model
end

-- Builds every slot under `parent` (a Folder named SkyColosseum); returns it.
local function build(parent)
	local root = Instance.new("Folder")
	root.Name = "SkyColosseum"
	for i = 1, DU.SLOTS do buildSlot(root, i) end
	root.Parent = parent
	return root
end

if __ColosseumHarness then
	__ColosseumHarness({build = build, buildSlot = buildSlot, STONE = STONE})
	return
end
build(workspace)
