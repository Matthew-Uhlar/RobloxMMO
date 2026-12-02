-- The Hollow Crypts (ServerScriptService.Crypts; docs/DEPTH-CONTRACT.md §60).
-- The Adventure script (server.server.lua, "Hollow Crypts" block) owns every
-- rule: runs, digs, fights, the tunnel, the chest, repairs. This script only
-- builds the instances, through one synchronous BindableFunction
-- ServerStorage.IsleCryptHost:
--   "open"  {uid, warden, kind = "chamber" | "tunnel"} -> {ok, id, center (floor top),
--           spawn (CFrame), lanterns = {[i] = BasePart}?} | {ok = false, reason}
--   "room"  {id, cell, doors = {N/E/S/W = "open" | "sealed" | "solved" | "wall"}, chest = bool}
--           -> true (a tunnel room re-dresses for the cell the player stands in)
--   "close" {id} -> true (destroys the instance; idempotent)
--   "count" {} -> live instances
-- Instances sit in slots along X from Data.Crypts.ARENA_ORIGIN (CR.MAX_INSTANCES)
-- under Workspace.CryptInstances. A chamber: the floor, four invisible walls,
-- the Warden's sarcophagus (forged CryptSarcophagus), two forged pillars
-- (RuinColumn), the exit plinth (prompt cryptLeave) and, for Dame Hollis, four
-- lantern heads (combat lights the lit one). A tunnel room: the floor, four
-- invisible walls, four doors (prompt cryptDoor <dir>; attribute DoorState),
-- the reward chest (forged VaultChest, prompt cryptChest; only in the chest
-- room) and the exit plinth. Wall panels, alcoves, candles and cobwebs are
-- client dressing (crypts.client.lua reads CryptChamber / CryptTunnel).
-- No server lights; static parts are untouched (instances live only while used).
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")
local Data = require(ReplicatedStorage:WaitForChild("AetherData"))
local CR = Data.Crypts
local ST = Data.Story

local Host = {instances = {}, slots = {}, seq = 0}
local V, CF = Vector3.new, CFrame.new
local HALF = CR.ARENA_HALF
local function hex(h) return Color3.fromHex(h) end

local function part(parent, name, size, cframe, color, material, collide)
	local p = Instance.new("Part")
	p.Name, p.Size, p.CFrame, p.Color = name, size, cframe, color
	p.Material = material or Enum.Material.SmoothPlastic
	p.Anchored, p.CanCollide = true, collide == true
	p.TopSurface, p.BottomSurface = Enum.SurfaceType.Smooth, Enum.SurfaceType.Smooth
	p.Parent = parent
	return p
end
local function prompt(host, actionText, objectText, action, item)
	local q = Instance.new("ProximityPrompt")
	q.ActionText, q.ObjectText = actionText, objectText
	q.HoldDuration, q.MaxActivationDistance, q.RequiresLineOfSight = 0.3, 10, false
	if action then q:SetAttribute("IsleAction", action) end
	if item then q:SetAttribute("IsleItem", item) end
	q.Parent = host
	return q
end
local function slot(p, shape, tint, fit)
	p:SetAttribute("Shape", shape)
	if tint then p:SetAttribute("Tint", tint) end
	if fit then p:SetAttribute("ShapeFit", fit) end
	return p
end
Host.part, Host.prompt = part, prompt

function Host.slotCenter(k)
	local o = CR.ARENA_ORIGIN
	return V(o.x + (k - 1) * CR.ARENA_SPACING, o.y, o.z)
end
-- Door positions (offset from the centre) and facing.
Host.DOOR_AT = {N = V(0, 4, -HALF), S = V(0, 4, HALF), E = V(HALF, 4, 0), W = V(-HALF, 4, 0)}
local DOOR_NAME = {N = "North", E = "East", S = "South", W = "West"}

local function shell(m, center, floorColor)
	part(m, "Crypt floor", V(HALF * 2, 2, HALF * 2), CF(center - V(0, 1, 0)), floorColor, Enum.Material.Slate, true)
	for i, w in ipairs({{V(0, 0, HALF), V(HALF * 2, 30, 1)}, {V(0, 0, -HALF), V(HALF * 2, 30, 1)},
		{V(HALF, 0, 0), V(1, 30, HALF * 2)}, {V(-HALF, 0, 0), V(1, 30, HALF * 2)}}) do
		local wall = part(m, "Crypt wall " .. i, w[2], CF(center + w[1] + V(0, 15, 0)), floorColor, Enum.Material.Slate, true)
		wall.Transparency = 1 -- the client dresses the visible walls
		wall.CastShadow = false
	end
	local exit = part(m, "Crypt exit", V(4, 1.2, 4), CF(center + V(-(HALF - 5), 0.6, HALF - 5)), hex("C9A24E"), Enum.Material.Metal, true)
	slot(exit, "Column", hex("8C8577"), "Uniform")
	return exit
end

function Host.open(payload, root)
	if type(payload) ~= "table" or type(payload.uid) ~= "number" then return {ok = false, reason = "invalid"} end
	local kind = if payload.kind == "tunnel" then "tunnel" else "chamber"
	local def = CR.warden(payload.warden)
	if not def then return {ok = false, reason = "invalid"} end
	local k
	for i = 1, CR.MAX_INSTANCES do if not Host.slots[i] then k = i break end end
	if not k then return {ok = false, reason = "capacity"} end
	Host.seq += 1
	local id = "crypt:" .. payload.uid .. ":" .. Host.seq
	local center = Host.slotCenter(k)
	local m = Instance.new("Model")
	m.Name = id
	local floorColor = hex(def.arenaColor)
	local exit = shell(m, center, floorColor)
	local lanterns, doors, chest
	if kind == "chamber" then
		m:SetAttribute("CryptChamber", def.id)
		prompt(exit, "Leave", def.short .. "'s crypt", "cryptLeave", nil)
		local sarc = part(m, "Sarcophagus", V(4.4, 3.2, 8.4), CF(center + V(0, 1.6, HALF - 7)), hex(def.color):Lerp(hex("2A2626"), 0.55), Enum.Material.Slate, true)
		slot(sarc, "CryptSarcophagus", hex(def.color), "Uniform")
		for i, x in ipairs({-(HALF - 6), HALF - 6}) do
			local pillar = part(m, "Crypt pillar " .. i, V(3, 14, 3), CF(center + V(x, 7, HALF - 6)), floorColor:Lerp(hex("8C8577"), 0.5), Enum.Material.Slate, true)
			slot(pillar, "RuinColumn", hex("8C8577"))
		end
	else
		m:SetAttribute("CryptTunnel", def.id)
		prompt(exit, "Climb out", "The tunnels", "cryptLeave", nil)
		doors = {}
		for _, dir in ipairs(CR.DIR_ORDER) do
			local at = Host.DOOR_AT[dir]
			local size = if dir == "N" or dir == "S" then V(6, 8, 1.2) else V(1.2, 8, 6)
			local door = part(m, DOOR_NAME[dir] .. " door", size, CF(center + at), hex("4A4238"), Enum.Material.Wood, true)
			door:SetAttribute("CryptDoor", dir)
			door:SetAttribute("DoorState", "wall")
			local q = prompt(door, "Open", DOOR_NAME[dir] .. " door", "cryptDoor", dir)
			q.Enabled = false
			doors[dir] = door
		end
		chest = part(m, "Barrow chest", V(4, 3, 3), CF(center + V(0, 1.5, 0)), hex("6E4A30"), Enum.Material.Wood, true)
		slot(chest, "VaultChest", hex(def.color), "Uniform")
		local q = prompt(chest, "Open", "The barrow chest", "cryptChest", nil)
		q.Enabled = false
		chest.Transparency = 1
		chest.CanCollide = false
		chest:SetAttribute("CryptChest", true)
	end
	-- Dame Hollis's lanterns (combat lights the lit one) in her chamber, or in the
	-- chest room when she is the run's hidden Warden.
	if def.lanterns then
		lanterns = {}
		for i, spot in ipairs(ST.lanternSpots(def)) do
			local lamp = part(m, "Lantern " .. i, V(1.8, 1.8, 1.8), CF(center + V(spot.x, 6.6, spot.z)), hex("46405F"), Enum.Material.Glass, false)
			lamp.Shape = Enum.PartType.Ball
			lamp:SetAttribute("LanternIndex", i)
			lamp:SetAttribute("LanternRadius", def.lanterns.radius)
			lanterns[i] = lamp
		end
	end
	m.Parent = root
	Host.slots[k] = id
	Host.instances[id] = {model = m, slot = k, uid = payload.uid, warden = def.id, kind = kind, doors = doors, chest = chest, center = center}
	local spawn = CFrame.lookAt(center + V(0, 4, -(HALF - 10)), center + V(0, 4, 0))
	return {ok = true, id = id, center = center, spawn = spawn, lanterns = lanterns, kind = kind}
end
-- Re-dresses a tunnel room: door states (prompts on passable doors only) and the chest.
function Host.room(payload)
	local inst = type(payload) == "table" and type(payload.id) == "string" and Host.instances[payload.id]
	if not inst or inst.kind ~= "tunnel" then return false end
	local doors = type(payload.doors) == "table" and payload.doors or {}
	for dir, door in pairs(inst.doors) do
		local state = doors[dir]
		if state ~= "open" and state ~= "sealed" and state ~= "solved" then state = "wall" end
		door:SetAttribute("DoorState", state)
		door.Transparency = if state == "wall" then 1 else 0
		local q = door:FindFirstChildOfClass("ProximityPrompt")
		if q then
			q.Enabled = state ~= "wall"
			q.ActionText = if state == "sealed" then "Unseal" else "Go through"
		end
	end
	local chestOn = payload.chest == true
	inst.chest.Transparency = if chestOn then 0 else 1
	inst.chest.CanCollide = chestOn
	local q = inst.chest:FindFirstChildOfClass("ProximityPrompt")
	if q then q.Enabled = chestOn end
	inst.model:SetAttribute("CryptCell", tonumber(payload.cell) or 0)
	inst.model:SetAttribute("CryptChestRoom", chestOn)
	return true
end
function Host.close(payload)
	local id = type(payload) == "table" and payload.id
	local inst = type(id) == "string" and Host.instances[id]
	if not inst then return true end
	Host.instances[id] = nil
	if Host.slots[inst.slot] == id then Host.slots[inst.slot] = nil end
	pcall(function() inst.model:Destroy() end)
	return true
end
function Host.count()
	local n = 0
	for _ in pairs(Host.instances) do n += 1 end
	return n
end

if __CryptHostHarness then
	__CryptHostHarness(Host)
	return
end

------------------------------------------------------------------------------
-- Runtime.
------------------------------------------------------------------------------
local root = Instance.new("Folder")
root.Name = "CryptInstances"
root.Parent = workspace
do
	local existing = ServerStorage:FindFirstChild("IsleCryptHost")
	local fn = if existing and existing:IsA("BindableFunction") then existing else Instance.new("BindableFunction")
	fn.Name = "IsleCryptHost"
	fn.OnInvoke = function(op, payload)
		if op == "open" then return Host.open(payload, root)
		elseif op == "room" then return Host.room(payload)
		elseif op == "close" then return Host.close(payload)
		elseif op == "count" then return Host.count() end
		return nil
	end
	fn.Parent = ServerStorage
end
