-- §65 Clipping QA (docs/DEPTH-CONTRACT.md §65): finds geometry that clips, floats,
-- sinks, blocks a walkway or buries an NPC / prompt, as a client sees the world.
-- Library: tools/clipping.luau. Report: docs/qa/clipping-report.md (+ .json).
--   A. The detector itself: OBB / SAT / bands / support / allowlist, and one
--      synthetic world per detector (a known clip must be found, a clean
--      layout must stay clean).
--   B. The built world (tools/world-harness.luau W.client(): server parts +
--      folded IsleDress records + forged mesh boxes from forge.client.lua's
--      describe() + terrain dressing): (a) overlaps, (a') mesh-fit inside an
--      assembly, (b) walkways / doorways, (c) floating / sinking, (d) NPCs,
--      prompts and teleport anchors.
--   C. (e) creature rigs: animated pose samples vs their hitbox and the ground,
--      limb self-intersection, spawns / world-boss arenas / lair arenas.
--   D. (f) NPC outfit pieces per idle-loop key and held items per gesture key
--      against the body (forward kinematics over the real npc.server.lua rig).
--   E. (g) HUD slots and HUD panels at the §61 viewports.
--   F. The report (deterministic) and the gates: findings this team owns
--      (art fit, terrain dressing, rigs, outfits, held items, HUD) fail the
--      suite; world.server.lua placement findings are handed to the layout
--      team in the report (they never fail the build).
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local serde = require("@lune/serde")
local roblox = require("@lune/roblox")
local Vector3, CFrame, Color3, Enum = roblox.Vector3, roblox.CFrame, roblox.Color3, roblox.Enum
local C = require("./tools/clipping")

local checks = 0
local function ok(cond, case) checks += 1; if not cond then error("FAILED: " .. case, 2) end end
local function eq(a, b, case) ok(a == b, case .. " (expected " .. tostring(b) .. ", got " .. tostring(a) .. ")") end
local function near(a, b, eps, case) ok(math.abs(a - b) <= eps, case .. " (expected " .. tostring(b) .. ", got " .. tostring(a) .. ")") end
local function has(text, part) return type(text) == "string" and string.find(text, part, 1, true) ~= nil end
local function load(path, env, edit)
	local source = fs.readFile(path):gsub("^\239\187\191", "")
	if edit then source = edit(source) end
	return luau.load(source, {debugName = path, environment = env or {}, injectGlobals = true})()
end
local function count(list, pred)
	local n = 0
	for _, f in ipairs(list) do if pred(f) then n += 1 end end
	return n
end
local function open(list) return count(list, function(f) return f.allowed == nil end) end

------------------------------------------------------------------------------
-- A. The detector.
------------------------------------------------------------------------------
local partA = checks
do
	-- SAT depth: axis-aligned, rotated and separated boxes.
	local a = C.box(CFrame.new(), Vector3.new(2, 2, 2))
	near(C.depth(a, C.box(CFrame.new(1.5, 0, 0), Vector3.new(2, 2, 2))), 0.5, 1e-6, "axis-aligned overlap depth")
	eq(C.depth(a, C.box(CFrame.new(2.5, 0, 0), Vector3.new(2, 2, 2))), 0, "separated boxes")
	local rotated = C.box(CFrame.new(2.2, 0, 0) * CFrame.Angles(0, math.rad(45), 0), Vector3.new(2, 2, 2))
	near(C.depth(a, rotated), 1 + math.sqrt(2) - 2.2, 1e-4, "a 45 degree box reaches in by its half diagonal")
	eq(C.depth(a, C.box(CFrame.new(2.6, 0, 0) * CFrame.Angles(0, math.rad(45), 0), Vector3.new(2, 2, 2))), 0, "rotated, apart")
	-- Edge-edge separation needs the cross axes.
	local e1 = C.box(CFrame.Angles(0, 0, math.rad(45)), Vector3.new(4, 0.5, 0.5))
	local e2 = C.box(CFrame.new(0, 1.2, 0) * CFrame.Angles(math.rad(45), 0, 0), Vector3.new(0.5, 0.5, 4))
	ok(C.depth(e1, e2) >= 0, "cross axes evaluate")
	-- topAt / inside / segmentHits / grow.
	near(C.topAt(C.box(CFrame.new(0, 3, 0), Vector3.new(4, 2, 4)), 1, 1), 4, 1e-6, "top of an upright box")
	eq(C.topAt(C.box(CFrame.new(0, 3, 0), Vector3.new(4, 2, 4)), 3, 0), nil, "no top outside the footprint")
	local tilted = C.topAt(C.box(CFrame.Angles(0, 0, math.rad(90)), Vector3.new(4, 2, 2)), 0, 0)
	near(tilted, 2, 1e-6, "top of a box lying on its side")
	ok(C.inside(a, Vector3.new(0.5, 0.5, 0.5)) and not C.inside(a, Vector3.new(1.5, 0, 0)), "point inside")
	ok(C.segmentHits(a, Vector3.new(-3, 0, 0), Vector3.new(3, 0, 0)) and not C.segmentHits(a, Vector3.new(-3, 2, 0), Vector3.new(3, 2, 0)), "segment through a box")
	near(C.grow(a, 0.5).h.X, 1.5, 1e-9, "grow")
	-- Bands: a "tree" (thin trunk under a wide crown) is two different bands.
	local tree = {vertices = {}, faces = {}}
	local function cube(lo, hi)
		local base = #tree.vertices
		for _, v in ipairs({{lo[1], lo[2], lo[3]}, {hi[1], lo[2], lo[3]}, {hi[1], hi[2], lo[3]}, {lo[1], hi[2], lo[3]},
			{lo[1], lo[2], hi[3]}, {hi[1], lo[2], hi[3]}, {hi[1], hi[2], hi[3]}, {lo[1], hi[2], hi[3]}}) do table.insert(tree.vertices, v) end
		for _, f in ipairs({{1, 2, 3}, {1, 3, 4}, {5, 7, 6}, {5, 8, 7}, {1, 5, 6}, {1, 6, 2}, {4, 3, 7}, {4, 7, 8}, {1, 4, 8}, {1, 8, 5}, {2, 6, 7}, {2, 7, 3}}) do
			table.insert(tree.faces, {base + f[1], base + f[2], base + f[3], 1})
		end
	end
	cube({-0.5, 0, -0.5}, {0.5, 4, 0.5})
	cube({-3, 4, -3}, {3, 8, 3})
	local bands = C.bands(tree)
	eq(#bands, C.BANDS, "a mesh has one box per band")
	ok(bands[1].hi.X <= 0.5 + 1e-6 and bands[4].hi.X >= 3 - 1e-6, "trunk band is thin, crown band is wide")
	local boxes = C.meshBoxes(tree, CFrame.new(10, 0, 0), Vector3.one * 2)
	near(boxes[1].lo.Y, 0, 1e-6, "mesh boxes scale from the mesh origin")
	near(boxes[4].hi.Y, 16, 1e-6, "mesh boxes scale")
	-- Forged boxes follow describe(): centre and extent map to the MeshPart.
	local fb = C.forgedBoxes(tree, {size = Vector3.new(3, 4, 3), cframe = CFrame.new(0, 2, 0)})
	near(fb[1].lo.Y, 0, 1e-6, "forged mesh bottom on the slot floor")
	near(fb[4].hi.Y, 4, 1e-6, "forged mesh top")
	-- Allowlist: substrings with ";" alternatives over the body label.
	ok(C.matches("Cliff rock|CliffRock|rock|part|Isle", "Shore ledge|;Cliff rock|"), "alternatives match")
	ok(not C.matches("Path|", "Cliff rock|"), "alternatives miss")
	local rock = {name = "Shore boulder", class = "rock", src = "mesh", island = "Isle"}
	local house = {name = "Roofed house", class = "building", src = "mesh", island = "Isle"}
	eq(C.allowed("overlap", rock, rock) and C.allowed("overlap", rock, rock).id, "rock-cluster", "rocks nestle")
	eq(C.allowed("overlap", rock, house), nil, "a rock in a house is not allowed")
	eq(C.allowed("sink", {name = "Oak", class = "tree", src = "mesh", island = "I"}, nil).id, "roots-into-ground", "roots sink")
	for _, rule in ipairs(C.ALLOW) do ok(type(rule.id) == "string" and type(rule.reason) == "string" and #rule.reason > 10 and type(rule.a) == "string", "allow rule " .. tostring(rule.id) .. " is documented") end
	eq(C.severity(2), "high", "severity high")
	eq(C.severity(0.7), "medium", "severity medium")
	eq(C.severity(0.1), "low", "severity low")
end
-- Synthetic worlds: an island with known clips, and the same island clean.
local function syntheticWorld(clipped)
	local ws = roblox.Instance.new("Workspace")
	local islands = roblox.Instance.new("Folder")
	islands.Name = "Islands"
	islands.Parent = ws
	local isle = roblox.Instance.new("Model")
	isle.Name = "Test Isle"
	isle.Parent = islands
	local function part(name, size, cf, props)
		local p = roblox.Instance.new("Part")
		p.Name, p.Size, p.CFrame, p.Anchored = name, size, cf, true
		for k, v in pairs(props or {}) do if k ~= "__parent" then p[k] = v end end
		p.Parent = (props and props.__parent) or isle
		return p
	end
	part("Meadow", Vector3.new(0.5, 80, 80), CFrame.new(0, -0.25, 0) * CFrame.Angles(0, 0, math.pi / 2), {Shape = Enum.PartType.Cylinder})
	part("Path", Vector3.new(6, 0.2, 40), CFrame.new(0, 0.1, 0), {CanCollide = false})
	-- A crate beside the path (clean) or on it (clipped).
	part("Crate", Vector3.new(2, 2, 2), CFrame.new(if clipped then 1 else 6, 1, 0))
	-- Two barrels: apart, or one through the other.
	part("Barrel", Vector3.new(2, 3, 2), CFrame.new(10, 1.5, 10))
	part("Barrel", Vector3.new(2, 3, 2), CFrame.new(if clipped then 11 else 13, 1.5, 10))
	-- A statue on the ground, or hovering 2 studs up.
	part("Statue", Vector3.new(2, 4, 2), CFrame.new(-10, if clipped then 4 else 2, 10))
	-- A bench on the ground, or sunk to its seat.
	part("Bench", Vector3.new(4, 1, 1.5), CFrame.new(-10, if clipped then -0.2 else 0.5, -10))
	-- A hall with a doorway: lintel over the gap between two walls; a crate in it.
	local hall = roblox.Instance.new("Model")
	hall.Name = "Hall"
	hall.Parent = isle
	part("Hall wall", Vector3.new(4, 9, 0.8), CFrame.new(20 - 4, 4.5, -20), {__parent = hall})
	part("Hall wall", Vector3.new(4, 9, 0.8), CFrame.new(20 + 4, 4.5, -20), {__parent = hall})
	part("Hall lintel", Vector3.new(4.4, 2, 0.8), CFrame.new(20, 8, -20), {__parent = hall})
	if clipped then part("Barrel", Vector3.new(1.5, 2, 1.5), CFrame.new(20, 1, -20)) end
	-- A prompt on a post, open or boxed in by walls.
	local post = part("Notice post", Vector3.new(1, 4, 1), CFrame.new(-20, 2, -25))
	local prompt = roblox.Instance.new("ProximityPrompt")
	prompt.MaxActivationDistance = 8
	prompt.Parent = post
	if clipped then
		for _, o in ipairs({{12, 0}, {-12, 0}, {0, 12}, {0, -12}}) do
			part("Hedge", if o[1] ~= 0 then Vector3.new(1, 8, 24) else Vector3.new(24, 8, 1), CFrame.new(-20 + o[1] / 2 * 1, 4, -25 + o[2] / 2 * 1))
		end
		part("Hedge", Vector3.new(10, 8, 10), CFrame.new(-20, 4, -25) * CFrame.new(0, 0, 0), {Transparency = 1})
	end
	-- An NPC anchor in the open, or inside a wall.
	part("Anchor_NPC_Test", Vector3.new(1, 1, 1), CFrame.new(if clipped then 16 else 25, 0.5, if clipped then -20 else 5), {Transparency = 1, CanCollide = false})
	return ws, isle, post
end
local syntheticRig = {}
for _, p in ipairs({{"UpperTorso", Vector3.new(2, 1.5, 1), CFrame.new(0, 3.55, 0)}, {"LowerTorso", Vector3.new(2, 0.5, 1), CFrame.new(0, 2.55, 0)},
	{"Head", Vector3.new(1.2, 1.2, 1.2), CFrame.new(0, 4.92, 0)}, {"LeftUpperLeg", Vector3.new(0.9, 2, 0.9), CFrame.new(-0.5, 1.2, 0)},
	{"RightUpperLeg", Vector3.new(0.9, 2, 0.9), CFrame.new(0.5, 1.2, 0)}}) do
	table.insert(syntheticRig, {p[1], p[2], p[3]})
end
local function npcItem(isle, anchor)
	local feet = anchor.CFrame.Position - Vector3.new(0, anchor.Size.Y / 2, 0)
	local frame = CFrame.new(feet)
	local boxes = {}
	for _, p in ipairs(syntheticRig) do table.insert(boxes, C.box(frame * p[3], p[2])) end
	return {kind = "npc", name = "Test", island = isle.Name, pos = feet + Vector3.new(0, 2.5, 0), base = feet.Y, range = 11, boxes = boxes, feet = feet}
end
local function scanSynthetic(clipped)
	local ws, isle, post = syntheticWorld(clipped)
	local bodies = C.collect({world = ws, describe = function() return nil end, catalogs = {World = {shapes = {}}, Props = {shapes = {}}}})
	local G = C.grid(bodies)
	local out = {}
	for _, f in ipairs(C.overlaps(bodies, G)) do table.insert(out, f) end
	for _, f in ipairs(C.walkways(bodies, G)) do table.insert(out, f) end
	for _, f in ipairs(C.support(bodies, G)) do table.insert(out, f) end
	local items = {npcItem(isle, isle:FindFirstChild("Anchor_NPC_Test"))}
	table.insert(items, {kind = "prompt", name = "Notice", island = isle.Name, pos = post.CFrame.Position, range = 8, group = post})
	for _, f in ipairs(C.stands(bodies, G, items)) do table.insert(out, f) end
	return out
end
do
	local clean = scanSynthetic(false)
	eq(open(clean), 0, "a clean synthetic island has no findings (" .. (function() local t = {} for _, f in ipairs(clean) do table.insert(t, f.kind .. ":" .. tostring(f.a)) end return table.concat(t, ", ") end)() .. ")")
	local dirty = scanSynthetic(true)
	local kinds = {}
	for _, f in ipairs(dirty) do if not f.allowed then kinds[f.kind] = (kinds[f.kind] or 0) + 1 end end
	for _, k in ipairs({"overlap", "walkway", "doorway", "float", "sink", "npc-embedded", "prompt-unreachable"}) do
		ok((kinds[k] or 0) >= 1, "the clipped synthetic island reports " .. k)
	end
	for _, f in ipairs(dirty) do
		ok(type(f.at) == "table" and #f.at == 3 and type(f.island) == "string" and (f.severity == "high" or f.severity == "medium" or f.severity == "low"), "finding shape " .. f.kind)
	end
end
print("Part A (detector): " .. (checks - partA) .. " checks.")

------------------------------------------------------------------------------
-- B. The built world as a client sees it.
------------------------------------------------------------------------------
local partB = checks
local W = require("./tools/world-harness")
local built = W.client()
local Data = built.Data
local WorldCat = load("art/WorldCatalog.lua")
local PropCat = load("art/PropCatalog.lua")
local T = load("shared/TerrainArt.lua", {Vector3 = Vector3, CFrame = CFrame, Enum = Enum})
local TerrainCat = load("art/TerrainCatalog.lua")
local forge = C.loadForge(built.world, WorldCat, PropCat)
ok(forge ~= nil and type(forge.describe) == "function", "the production forge loads headless (describe)")
local islands = {}
for _, container in ipairs({built.islands, built.archipelago}) do
	for _, m in ipairs(container:GetChildren()) do
		if m:IsA("Model") and m:FindFirstChild("Meadow") and m:GetAttribute("IslandCenter") then table.insert(islands, m) end
	end
end
local bodies = C.collect({world = built.world, describe = forge.describe, catalogs = {World = WorldCat, Props = PropCat},
	terrain = {T = T, Catalog = TerrainCat, islands = islands, Data = Data}})
local G = C.grid(bodies)
local stats = {bodies = #bodies, meshes = 0, terrain = 0, dressing = 0, primitives = 0, islands = #islands}
for _, b in ipairs(bodies) do
	if b.src == "mesh" or b.src == "sculpture" then stats.meshes += 1
	elseif b.src == "terrain" then stats.terrain += 1
	elseif b.part and b.part:GetAttribute("IsleDressLocal") == true then stats.dressing += 1
	elseif b.src == "part" then stats.primitives += 1 end
	ok(#b.boxes >= 1 and b.lo.X <= b.hi.X, "body " .. b.name .. " has boxes")
end
ok(stats.meshes >= 600, "forged meshes are scanned at their placed boxes (" .. stats.meshes .. ")")
ok(stats.dressing >= 500, "folded IsleDress parts are scanned (" .. stats.dressing .. ")")
ok(stats.terrain >= 300, "terrain dressing is scanned (" .. stats.terrain .. ")")
ok(stats.islands >= 14, "every island (" .. stats.islands .. ")")
-- The forged box really is the mesh: a Waystone host's bands span its slot.
do
	local measured = 0
	for _, b in ipairs(bodies) do
		if b.src == "mesh" and b.shape == "Waystone" then
			local d = forge.describe(b.part)
			near(b.hi.Y - b.lo.Y, d.size.Y, 0.05, "a forged body spans its MeshPart height")
			measured += 1
		end
	end
	ok(measured >= 4, "Waystone meshes measured (" .. measured .. ")")
end
local findings = {}
local function add(list, owner)
	for _, f in ipairs(list) do
		if owner then f.owner = owner end
		-- Anything a terrain-dressing body takes part in belongs to the terrain
		-- planner (shared/TerrainArt.lua), not to world.server.lua placements.
		if f.aClass == "terrainTree" or f.aClass == "terrainRock" or f.bClass == "terrainTree" or f.bClass == "terrainRock" then f.owner = "terrain" end
		table.insert(findings, f)
	end
end
add(C.overlaps(bodies, G))
add(C.fits(bodies, G), "art")
add(C.walkways(bodies, G))
add(C.support(bodies, G))
print(string.format("Part B scan: %d bodies (%d meshes, %d folded dressing, %d terrain, %d primitives).", stats.bodies, stats.meshes, stats.dressing, stats.terrain, stats.primitives))

-- (d) NPCs on their real placements (npc.server.lua rigs, Data.Townsfolk.placement).
local function sig() return {Connect = function() return {Disconnect = function() end} end} end
local Style = load("shared/NpcStyle.lua", {Color3 = Color3})
local Theme = load("shared/UiTheme.lua", {Instance = roblox.Instance, Color3 = Color3, Enum = Enum, UDim2 = roblox.UDim2, UDim = roblox.UDim, Vector2 = roblox.Vector2,
	ColorSequence = roblox.ColorSequence, NumberSequence = roblox.NumberSequence, NumberSequenceKeypoint = roblox.NumberSequenceKeypoint, Font = roblox.Font})
local rigs
do
	local storage = roblox.Instance.new("Folder")
	local styleMarker, themeMarker = {}, {}
	rigs = load("npc.server.lua", {
		game = {GetService = function(_, n) return ({Players = {PlayerAdded = sig(), PlayerRemoving = sig(), GetPlayers = function() return {} end},
			ReplicatedStorage = {WaitForChild = function(_, c) return if c == "AetherNpcStyle" then styleMarker elseif c == "AetherUiTheme" then themeMarker else {} end},
			ServerStorage = storage})[n] end},
		workspace = {ChildAdded = sig(), ChildRemoved = sig(), FindFirstChild = function() return nil end},
		require = function(t) return if t == styleMarker then Style elseif t == themeMarker then Theme else Data end,
		Instance = roblox.Instance, RaycastParams = {new = function() return {} end},
		Vector3 = Vector3, CFrame = CFrame, Color3 = Color3, Enum = Enum, UDim2 = roblox.UDim2, UDim = roblox.UDim, Vector2 = roblox.Vector2,
		ColorSequence = roblox.ColorSequence, Font = roblox.Font, NumberSequence = roblox.NumberSequence,
		task = {delay = function() end, spawn = function() end, wait = function() end, defer = function() end}, __root = roblox.Instance.new("Folder"),
	}, function(src)
		src = src:gsub("folder%.Parent = workspace", "folder.Parent = __root")
		local cut = src:find("local function ground(position)", 1, true)
		assert(cut, "npc.server.lua placement marker")
		return src:sub(1, cut - 1) .. "\nreturn npcs"
	end)
end
local roleCount = 0
for _ in pairs(rigs) do roleCount += 1 end
ok(roleCount >= 49, "every townsperson's rig is built (" .. roleCount .. ")")
local BODY_PARTS = {"UpperTorso", "LowerTorso", "Head", "LeftUpperArm", "RightUpperArm", "LeftLowerArm", "RightLowerArm",
	"LeftUpperLeg", "RightUpperLeg", "LeftLowerLeg", "RightLowerLeg", "LeftFoot", "RightFoot"}
local scan = Data.Townsfolk.scanIslands(built.islands)
local items = {}
local placedNpcs = 0
local roles = {}
for role in pairs(rigs) do table.insert(roles, role) end
table.sort(roles)
for _, role in ipairs(roles) do
	local spot = Data.Townsfolk.placement(role, scan)
	if spot then
		local feet, frame
		if spot.source == "anchor" then
			local part = spot.part
			-- The production rule (npc.server.lua targetFrame, §65 fix).
			feet = if part:GetAttribute("AnchorPurpose") ~= nil then part.CFrame.Position else part.CFrame.Position - Vector3.new(0, part.Size.Y / 2, 0)
			local look = part.CFrame.LookVector
			look = Vector3.new(look.X, 0, look.Z)
			if look.Magnitude < 0.1 then look = Vector3.new(0, 0, -1) end
			frame = CFrame.lookAt(feet, feet + look.Unit)
		else
			local c = spot.island.center + Vector3.new(spot.x, 0, spot.z)
			local s = C.supportAt(bodies, G, nil, c.X, c.Z, c.Y + 60) or c.Y
			feet = Vector3.new(c.X, s, c.Z)
			frame = CFrame.lookAt(feet, Vector3.new(spot.island.center.X, feet.Y, spot.island.center.Z))
		end
		local model = rigs[role]
		local boxes = {}
		for _, name in ipairs(BODY_PARTS) do
			local p = model:FindFirstChild(name)
			if p then table.insert(boxes, C.box(frame * p.CFrame, p.Size)) end
		end
		placedNpcs += 1
		local island = C.islandOf(spot.part or spot.island.model)
		table.insert(items, {kind = "npc", name = role, island = island and island.Name or "?", pos = feet + Vector3.new(0, 2.5, 0), base = feet.Y,
			range = 11, boxes = boxes, feet = feet})
	end
end
ok(placedNpcs >= 49, "townsfolk placed on the built world (" .. placedNpcs .. ")")
-- Prompts and teleport anchors.
local prompts, anchors = 0, 0
for _, d in ipairs(built.world:GetDescendants()) do
	if d:IsA("ProximityPrompt") and d.Parent and d.Parent:IsA("BasePart") then
		local host = d.Parent
		local island = C.islandOf(host)
		if not (island and C.SKIP_ISLANDS[island.Name]) then
			prompts += 1
			table.insert(items, {kind = "prompt", name = host.Name .. " (" .. tostring(d:GetAttribute("IsleAction") or d.ActionText) .. ")", island = island and island.Name or "?",
				pos = host.CFrame.Position, range = d.MaxActivationDistance, group = C.groupOf(host)})
		end
	elseif d:IsA("BasePart") and (string.sub(d.Name, 1, 16) == "Anchor_Waypoint_" or d.Name == "Anchor_Spawn") then
		local island = C.islandOf(d)
		if not (island and C.SKIP_ISLANDS[island.Name]) then
			anchors += 1
			table.insert(items, {kind = "anchor", name = d.Name, island = island and island.Name or "?", pos = d.CFrame.Position})
		end
	end
end
ok(prompts >= 250 and anchors >= 100, "prompts (" .. prompts .. ") and waypoints (" .. anchors .. ") scanned")
add(C.stands(bodies, G, items))
print(string.format("Part B (world): %d checks; %d NPCs, %d prompts, %d anchors.", checks - partB, placedNpcs, prompts, anchors))

------------------------------------------------------------------------------
-- C. (e) Creature rigs: animated pose samples against their hitbox, the
-- ground and themselves; spawns, world-boss arenas and lair arenas.
------------------------------------------------------------------------------
local partC = checks
local Cat = load("art/CreatureCatalog.lua")
local Rules = load("shared/CreatureRules.lua", {CFrame = CFrame, Vector3 = Vector3})
local P = load("shared/Progression.lua", {script = nil})
P.useData(Data)
local Combat
load("combat.server.lua", {Vector3 = Vector3, CFrame = CFrame, Color3 = Color3, __CombatTestHarness = function(exports) Combat = exports end})
ok(Combat ~= nil and type(Combat.blueprint) == "function", "combat blueprints load headless")
local function kvec(k) if type(k) == "table" then return Vector3.new(k[1], k[2], k[3]) end local n = k or 1 return Vector3.new(n, n, n) end
-- Pose samples (CreatureRules.pose state tables): rest, a full gait cycle at
-- speed, the telegraph windup, the strike peak and the flinch.
C.POSES = {
	{name = "rest", t = 0},
	{name = "gait 0", t = 0.4, gait = 0, speed = 1}, {name = "gait 90", t = 0.8, gait = math.pi / 2, speed = 1},
	{name = "gait 180", t = 1.2, gait = math.pi, speed = 1}, {name = "gait 270", t = 1.6, gait = 3 * math.pi / 2, speed = 1},
	{name = "windup", t = 2.0, windup = 1}, {name = "strike", t = 2.3, strike = 1}, {name = "flinch", t = 2.6, flinch = 1},
}
local GROUND_GAIT = {quad = true, biped = true, hex = true, octo = true, roots = true, hop = true, slither = true}
local rigFindings = {}
local rigKinds = {}
for kind in pairs(Cat.rigs) do table.insert(rigKinds, kind) end
table.sort(rigKinds)
local function rigBoxes(rig, state)
	local out = Rules.pose(rig, state, {seg = {}})
	local core = C.meshBoxes(Cat.shapes[rig.core], out.core, Vector3.one)
	local segs = {}
	for i, seg in ipairs(rig.segs or {}) do
		segs[i] = C.finish({boxes = C.meshBoxes(Cat.shapes[seg.shape], out.seg[i], kvec(seg.k)), role = seg.role, shape = seg.shape, index = i})
	end
	return core, segs
end
local posesChecked = 0
for _, kind in ipairs(rigKinds) do
	local rig = Cat.rigs[kind]
	local h = rig.hitbox or {3, 3, 3}
	local half = Vector3.new(h[1], h[2], h[3]) / 2
	local flying = Rules.FLYING[rig.gait] == true or string.find(kind, "^pet_") ~= nil
	local limit = if flying then 2.2 else 1.6
	local worstSelf, worstSelfPose, worstPair = 0, nil, nil
	for _, state in ipairs(C.POSES) do
		posesChecked += 1
		local core, segs = rigBoxes(rig, state)
		local all = {}
		for _, b in ipairs(core) do table.insert(all, b) end
		-- (Orbiting shards circle outside the body by design: verify-creatures'
		-- rest-pose ratio leaves them out too.)
		for _, s in ipairs(segs) do if s.role ~= "orbit" then for _, b in ipairs(s.boxes) do table.insert(all, b) end end end
		local body = C.finish({boxes = all})
		-- e1: the drawn rig stays within its hitbox's reach (the same ratio
		-- verify-creatures holds the rest pose to, now for every pose).
		local size = body.hi - body.lo
		for axis, i in pairs({X = 1, Y = 2, Z = 3}) do
			local ratio = size[axis] / h[i]
			if ratio > limit then
				local f = C.finding("rig-hitbox", (ratio - limit) * h[i], Vector3.zero, "(rig " .. kind .. ")", {name = kind, class = "creature", src = "rig", island = "rig"}, nil,
					string.format("%s pose: %s extent %.2f is %.2fx its %.1f hitbox side (limit %.1fx)", state.name, axis, size[axis], ratio, h[i], limit))
				f.owner = "art"
				table.insert(rigFindings, f)
			end
		end
		-- e2: limb segments never pass through each other.
		for i = 1, #segs do
			for j = i + 1, #segs do
				local a, b = segs[i], segs[j]
				if not (a.role == "orbit" and b.role == "orbit") then
					local d = C.bodyDepth(a, b)
					if d > worstSelf then worstSelf, worstSelfPose, worstPair = d, state.name, a.shape .. " #" .. i .. " / " .. b.shape .. " #" .. j end
				end
			end
		end
		-- e3: ground rigs keep their feet on the ground through the gait.
		if GROUND_GAIT[rig.gait] then
			local floor = -(rig.hip or 2)
			if body.lo.Y < floor - 0.35 * math.max(1, (rig.hip or 2) / 2) then
				local f = C.finding("rig-ground", floor - body.lo.Y, Vector3.zero, "(rig " .. kind .. ")", {name = kind, class = "creature", src = "rig", island = "rig"}, nil,
					string.format("%s pose: lowest point %.2f sinks below the ground %.2f", state.name, body.lo.Y, floor))
				f.owner = "art"
				table.insert(rigFindings, f)
			elseif state.name == "rest" and body.lo.Y > floor + 0.5 then
				local f = C.finding("rig-ground", body.lo.Y - floor, Vector3.zero, "(rig " .. kind .. ")", {name = kind, class = "creature", src = "rig", island = "rig"}, nil,
					string.format("rest pose: feet %.2f hover over the ground %.2f", body.lo.Y, floor))
				f.owner = "art"
				table.insert(rigFindings, f)
			end
		end
	end
	if worstSelf > C.RIG_SELF_TOL then
		local f = C.finding("rig-self", worstSelf, Vector3.zero, "(rig " .. kind .. ")", {name = kind, class = "creature", src = "rig", island = "rig"}, nil,
			string.format("%s pose: %s interpenetrate", worstSelfPose, worstPair))
		f.owner = "art"
		table.insert(rigFindings, f)
	end
end
ok(posesChecked >= #rigKinds * #C.POSES, "every rig at every pose sample (" .. posesChecked .. ")")
for _, f in ipairs(rigFindings) do table.insert(findings, f) end
-- e4: hitboxes at their spawns and arenas, against walls and solid geometry.
local CREATURE_BLOCK = {collider = true, building = true, statue = true, stall = true, station = true, rock = true, prop = true, tree = true, lamp = true}
local function hitboxClear(label, island, kind, plan, at, out)
	local s = C.supportAt(bodies, G, nil, at.X, at.Z, at.Y + 12) or at.Y
	local centre = Vector3.new(at.X, s + (if plan.flying then plan.hip else plan.hip), at.Z)
	local box = C.box(CFrame.new(centre), plan.hitbox)
	local body = C.finish({boxes = {box}})
	local worst, by = 0, nil
	for _, j in ipairs(G.query(body.lo, body.hi)) do
		local o = bodies[j]
		if CREATURE_BLOCK[o.class] and o.solid and o.class ~= "walk" then
			local d = C.bodyDepth(body, o)
			if d > worst then worst, by = d, o end
		end
	end
	if worst > C.CREATURE_TOL then
		table.insert(out, C.finding("creature-wall", worst, centre, island, {name = label, class = "creature", src = kind, island = island}, by,
			string.format("%s hitbox (%s, %.1f x %.1f x %.1f) inside %s", label, kind, plan.hitbox.X, plan.hitbox.Y, plan.hitbox.Z, by.name)))
	end
end
local spawnFindings = {}
local spawnsChecked = 0
local spawns = built.world:FindFirstChild("MonsterSpawns")
local markers = spawns and spawns:GetChildren() or {}
table.sort(markers, function(a, b) return a.Name < b.Name or (a.Name == b.Name and a.CFrame.Position.X < b.CFrame.Position.X) end)
for _, m in ipairs(markers) do
	local id = m:GetAttribute("MonsterId")
	local def = Data.Monsters[id]
	if def then
		local plan = Combat.blueprint(Combat.BODY_KIND[id] or def.body, def.color or "AAAAAA", false)
		local radius = m:GetAttribute("Radius") or 6
		local c = m.CFrame.Position
		local island = "?"
		for _, isle in ipairs(islands) do
			local ic = isle:GetAttribute("IslandCenter")
			if typeof(ic) == "Vector3" and (Vector3.new(ic.X, 0, ic.Z) - Vector3.new(c.X, 0, c.Z)).Magnitude <= (isle:GetAttribute("IslandRadius") or 0) + 20 then island = isle.Name end
		end
		for k = 0, 8 do
			local at = if k == 0 then c else c + Vector3.new(math.cos(k * math.pi / 4) * radius, 0, math.sin(k * math.pi / 4) * radius)
			hitboxClear(id .. " spawn", island, plan.kind, plan, at, spawnFindings)
			spawnsChecked += 1
		end
	end
end
ok(spawnsChecked >= 20 * 9, "monster spawn rings checked (" .. spawnsChecked .. ")")
-- World bosses: at their arena anchor and around the leash ring.
local bossesChecked = 0
local bossIds = {}
for id in pairs(Data.WorldBosses) do table.insert(bossIds, id) end
table.sort(bossIds)
for _, id in ipairs(bossIds) do
	local def = Data.WorldBosses[id]
	local anchor = built.islands:FindFirstChild("Anchor_WorldBoss_" .. id, true)
	if anchor then
		local plan = Combat.blueprint(def.body, def.color or "AAAAAA", "world")
		local c = anchor.CFrame.Position
		local island = C.islandOf(anchor)
		hitboxClear(id .. " (world boss)", island and island.Name or "?", plan.kind, plan, c, spawnFindings)
		bossesChecked += 1
	end
end
ok(bossesChecked >= 2, "world boss arenas checked (" .. bossesChecked .. ")")
-- Lair arenas (lairs.server.lua Lair.build: a GRID x CELL floor inside four
-- walls with corner pillars): every lair boss's scaled hitbox and drawn rig
-- (every pose) fit between the pillars at the arena centre.
do
	local src = fs.readFile("lairs.server.lua")
	ok(has(src, "local HALF = LR.GRID * LR.CELL / 2") and has(src, "(HALF * math.sqrt(2) - 2)") and has(src, 'V(2.4, 10, 2.4)'), "lair arena geometry as modelled here")
	local LR = Data.Lairs
	local HALF = LR.GRID * LR.CELL / 2
	local pillarInner = (HALF * math.sqrt(2) - 2) - 2.4 * math.sqrt(2) / 2
	local lairIds = {}
	for id in pairs(LR.Bosses) do table.insert(lairIds, id) end
	table.sort(lairIds)
	for _, id in ipairs(lairIds) do
		local def = LR.Bosses[id]
		local plan = Combat.blueprint(def.body, def.color or "AAAAAA", true)
		local rig = Cat.rigs[plan.kind]
		local reach = 0
		for _, state in ipairs(C.POSES) do
			local core, segs = rigBoxes(rig, state)
			for _, b in ipairs(core) do reach = math.max(reach, math.abs(b.lo.X), math.abs(b.hi.X), math.abs(b.lo.Z), math.abs(b.hi.Z)) end
			for _, s in ipairs(segs) do reach = math.max(reach, math.abs(s.lo.X), math.abs(s.hi.X), math.abs(s.lo.Z), math.abs(s.hi.Z)) end
		end
		reach *= plan.scale
		local hit = math.max(plan.hitbox.X, plan.hitbox.Z) / 2 * math.sqrt(2)
		if math.max(reach, hit) > math.min(HALF, pillarInner) then
			table.insert(spawnFindings, C.finding("creature-wall", math.max(reach, hit) - math.min(HALF, pillarInner), Vector3.zero, "(lair " .. id .. ")",
				{name = id, class = "creature", src = plan.kind, island = "lair"}, nil, string.format("drawn reach %.1f / hitbox %.1f past the arena's %.1f", reach, hit, math.min(HALF, pillarInner))))
		end
		ok(reach > 0, id .. " lair rig measured")
	end
end
for _, f in ipairs(spawnFindings) do table.insert(findings, f) end
print(string.format("Part C (creatures): %d checks; %d rigs x %d poses, %d spawn samples, %d world bosses; %d rig findings, %d spawn / arena findings.",
	checks - partC, #rigKinds, #C.POSES, spawnsChecked, bossesChecked, open(rigFindings), open(spawnFindings)))

------------------------------------------------------------------------------
-- D. (f) Outfit pieces and held items against the body, per pose sample.
-- Forward kinematics over the real npc.server.lua rig: Part1 = Part0 * C0 *
-- R * C1^-1, R = the pose's joint rotation (npc.client.lua writes C0 = base *
-- R; animate.client.lua writes Transform = Core.jointCFrame(v) for R15).
------------------------------------------------------------------------------
local partD = checks
local Outfits = load("art/OutfitCatalog.lua")
local Core
load("animate.client.lua", {Vector3 = Vector3, CFrame = CFrame, Color3 = Color3, __GestureTestHarness = function(exports) Core = exports end})
ok(Core ~= nil and Core.GESTURES ~= nil and Core.HOLD_POSE ~= nil, "animate.client.lua gestures load headless")
local function motorsOf(model)
	local list = {}
	for _, d in ipairs(model:GetDescendants()) do
		if d:IsA("Motor6D") then table.insert(list, {name = d.Name, part0 = d.Part0, part1 = d.Part1, c0 = d.C0, c1 = d.C1}) end
	end
	return list
end
-- Posed rig-space CFrames of every body part for a pose {joint -> {rx, ry, rz, x, y, z}}.
local function posed(model, motors, pose, jointOfMotor)
	local cf = {}
	local root = model:FindFirstChild("HumanoidRootPart")
	cf[root] = root.CFrame
	local pending = table.clone(motors)
	local guard = 0
	while #pending > 0 and guard < 50 do
		guard += 1
		for i = #pending, 1, -1 do
			local m = pending[i]
			if cf[m.part0] then
				local joint = jointOfMotor[m.name]
				local v = joint and pose[joint]
				local r = if v then Core.jointCFrame(v) else CFrame.new()
				cf[m.part1] = cf[m.part0] * m.c0 * r * m.c1:Inverse()
				table.remove(pending, i)
			end
		end
	end
	return cf
end
local JOINT_OF_MOTOR = {}
for joint, motor in pairs(Style.MOTORS) do JOINT_OF_MOTOR[motor] = joint end
for _, entry in ipairs(Core.RIGS.R15) do JOINT_OF_MOTOR[entry[1]] = entry[2][1][1] end
local function bodyBoxes(model, cf, skip)
	local out = {}
	for _, name in ipairs(BODY_PARTS) do
		if not skip[name] then
			local p = model:FindFirstChild(name)
			if p and cf[p] then table.insert(out, {name = name, box = C.box(cf[p], p.Size)}) end
		end
	end
	return out
end
local function worstAgainst(boxes, body)
	local worst, by = 0, nil
	for _, b in ipairs(boxes) do
		for _, part in ipairs(body) do
			local d = C.depth(b, part.box)
			if d > worst then worst, by = d, part.name end
		end
	end
	return worst, by
end
-- Body parts each outfit slot may touch (it wraps or rides them). Pieces are
-- tested exactly (C.pokeThrough: a body part crossing the piece's outer faces).
C.OUTFIT_CONTACT = {
	hat = {Head = true}, held = {RightHand = true, RightLowerArm = true},
	cape = {UpperTorso = true, LowerTorso = true}, apron = {UpperTorso = true, LowerTorso = true, LeftUpperLeg = true, RightUpperLeg = true},
	mantle = {UpperTorso = true, Head = true, LeftUpperArm = true, RightUpperArm = true}, satchel = {UpperTorso = true, LowerTorso = true},
	tabard = {UpperTorso = true, LowerTorso = true, LeftUpperLeg = true, RightUpperLeg = true}, belt = {UpperTorso = true, LowerTorso = true},
	scarf = {UpperTorso = true, Head = true},
}
C.OUTFIT_TOL = 0.15
local function kv(k) if type(k) == "table" then return Vector3.new(k[1], k[2], k[3]) end local n = k or 1 return Vector3.new(n, n, n) end
local outfitFindings = {}
local outfitSamples = 0
for _, role in ipairs(roles) do
	local model = rigs[role]
	local def = Data.Townsfolk.NPCs[role]
	local outfit = Style.outfit(role, def)
	local loop = Style.IDLES[outfit.idle] or Style.IDLES.guard
	local motors = motorsOf(model)
	-- Samples: every key of the idle loop and the midpoints between them.
	local times = {}
	for i, k in ipairs(loop.keys) do
		table.insert(times, k.t)
		if loop.keys[i + 1] then table.insert(times, (k.t + loop.keys[i + 1].t) / 2) end
	end
	local worst = {}
	for _, t in ipairs(times) do
		if t ~= t then continue end
		local sample = Style.sample(outfit.idle, t, {}, false)
		local pose = {}
		for joint, v in pairs(sample) do pose[joint] = {v[1], v[2], v[3]} end
		local cf = posed(model, motors, pose, JOINT_OF_MOTOR)
		for _, piece in ipairs(outfit.pieces) do
			local data = Outfits.shapes[piece.shape]
			local bone = model:FindFirstChild(piece.bone)
			if data and bone and cf[bone] then
				outfitSamples += 1
				local frame = cf[bone] * CFrame.new(piece.at[1], piece.at[2], piece.at[3]) * CFrame.Angles(piece.rot[1], piece.rot[2], piece.rot[3])
				local surface = C.surface(data, kv(piece.k))
				local contact = C.OUTFIT_CONTACT[piece.slot] or {}
				local d, by = 0, nil
				for _, part in ipairs(bodyBoxes(model, cf, contact)) do
					local poke = C.pokeThrough(surface, frame, part.box)
					if poke > d then d, by = poke, part.name end
				end
				local key = piece.shape
				if d > (worst[key] and worst[key].d or C.OUTFIT_TOL) then worst[key] = {d = d, by = by, t = t, piece = piece} end
			end
		end
	end
	for shape, w in pairs(worst) do
		local f = C.finding(if w.piece.slot == "held" then "held-clip" else "outfit-clip", w.d, Vector3.zero, def.region or "Hub",
			{name = role .. " " .. shape, class = "outfit", src = w.piece.slot, island = "npc"}, w.by,
			string.format("%s's %s (%s) passes %.2f studs into the %s at %.2fs of the %s loop", role, shape, w.piece.slot, w.d, w.by, w.t, outfit.idle))
		f.owner = "art"
		f.a = "npc." .. role .. "." .. shape
		table.insert(outfitFindings, f)
	end
end
ok(outfitSamples >= 59 * 6, "outfit pieces sampled over the idle loops (" .. outfitSamples .. ")")
-- Player held items (§26 Data.Held specs) on the R15 stand-in body (the
-- townsfolk rig: same joints and proportions), at the class's carry pose and
-- every key of the gestures that swing it.
local GESTURES_OF = {pickaxe = {"mine", "mine_low", "mine_high"}, hatchet = {"chop", "chop_low"}, hoe = {"harvest", "harvest_high"},
	rod = {"fish", "reel", "bite"}, sword = {"attack", "fidget_blade"}, dagger = {"attack", "fidget_blade"}, greatblade = {"attack", "fidget_heavy"},
	maul = {"attack", "fidget_heavy"}, glaive = {"attack"}, hammer = {"hammer", "fidget_tool"}, staff = {"magic"}, wand = {"magic"},
	shortbow = {"ranged"}, longbow = {"ranged"}, shield = {}, striker = {"kindle"}}
local stand = rigs.Guide
local standMotors = motorsOf(stand)
local heldFindings = {}
local heldSamples = 0
local sampleIds = {}
do
	local ids = {}
	for id in pairs(Data.Items) do table.insert(ids, id) end
	table.sort(ids)
	for _, id in ipairs(ids) do
		local class = Data.Held.classOf(Data.Items[id])
		if class and not sampleIds[class] and Data.Held.spec(id) then sampleIds[class] = id end
	end
end
local classes = {}
for class in pairs(sampleIds) do table.insert(classes, class) end
table.sort(classes)
for _, class in ipairs(classes) do
	local spec = Data.Held.spec(sampleIds[class])
	local side = spec.hand or "right"
	local handName = if side == "left" then "LeftHand" else "RightHand"
	local skip = if side == "left" then {LeftHand = true, LeftLowerArm = true} else {RightHand = true, RightLowerArm = true}
	local poses = {{name = "carry", pose = Core.HOLD_POSE[class] or {}}}
	for _, g in ipairs(GESTURES_OF[class] or {}) do
		local gesture = Core.GESTURES[g]
		if gesture then
			for _, phase in ipairs({"intro", "loop", "outro"}) do
				for i, k in ipairs(gesture[phase] or {}) do table.insert(poses, {name = g .. " " .. phase .. " " .. i, pose = k.pose or {}}) end
			end
		end
	end
	local worst = nil
	for _, p in ipairs(poses) do
		local cf = posed(stand, standMotors, p.pose, JOINT_OF_MOTOR)
		local hand = stand:FindFirstChild(handName)
		local grip = CFrame.new(0, -hand.Size.Y / 2, 0)
		local boxes = {}
		for _, part in ipairs(spec.parts) do
			table.insert(boxes, C.box(cf[hand] * grip * CFrame.new(part.offset[1], part.offset[2], part.offset[3]), Vector3.new(part.size[1], part.size[2], part.size[3])))
		end
		heldSamples += 1
		local d, by = worstAgainst(boxes, bodyBoxes(stand, cf, skip))
		if d > (worst and worst.d or C.OUTFIT_TOL) then worst = {d = d, by = by, pose = p.name} end
	end
	if worst then
		local f = C.finding("held-clip", worst.d, Vector3.zero, "(player)", {name = class, class = "held", src = side, island = "player"}, worst.by,
			string.format("a held %s (%s) passes %.2f studs into the %s at %s", class, sampleIds[class], worst.d, worst.by, worst.pose))
		f.owner = "art"
		f.a = "held." .. class
		table.insert(heldFindings, f)
	end
end
ok(#classes >= 12 and heldSamples >= 60, "held classes (" .. #classes .. ") over carry + gesture keys (" .. heldSamples .. ")")
for _, f in ipairs(outfitFindings) do table.insert(findings, f) end
for _, f in ipairs(heldFindings) do table.insert(findings, f) end
print(string.format("Part D (outfits / held): %d checks; %d outfit samples, %d held samples; %d outfit findings, %d held findings.",
	checks - partD, outfitSamples, heldSamples, #outfitFindings, #heldFindings))

------------------------------------------------------------------------------
-- E. (g) HUD and UI overlaps at the §61 viewports (tools/uipolish-shots.luau
-- over tools/ui-harness.luau): the HUD slots against each other, and text laid
-- over text inside every HUD panel and popup.
------------------------------------------------------------------------------
local partE = checks
local Shots = require("./tools/uipolish-shots")
local UH = require("./tools/ui-harness")
local hudTheme = UH.loadTheme({Enum = roblox.Enum, UDim = roblox.UDim, UDim2 = roblox.UDim2, Vector2 = roblox.Vector2, Color3 = Color3,
	ColorSequence = roblox.ColorSequence, NumberSequence = roblox.NumberSequence, NumberSequenceKeypoint = roblox.NumberSequenceKeypoint,
	Instance = {new = function(c) return UH.new(c) end}, typeof = typeof})
-- Slot policy. Every widget of the play HUD is a Theme.hudLayout slot,
-- combat.client.lua's own included (spell bar, prayer quick bar, target / boss
-- panel, event banner, Attack button) and nav.client.lua's Wayfinder toast;
-- each layout is compared pairwise as the clients would see it:
--   * every landscape viewport of C.HUD_VIEWPORTS (the §61 review sizes, a
--     narrow 1024 px desktop window and a touch tablet);
--   * every context of Theme.HUD_CONTEXTS (ship / duel / feature panels in all
--     eight combinations: nothing is assumed exclusive), a slot showing only
--     in the contexts that hold it (C.HUD_CONTEXT);
--   * every state of the combat bars (C.HUD_BARS: hidden, the style chip
--     alone, one slot, six slots, with and without the prayer quick bar).
-- A slot that yields in a layout has zero size there (Theme.place parks it
-- off-screen) and is not compared. The only rules: a container holds its
-- children (the minimap block; the hotbar band is the reserve its residents
-- stand in, and the residents are still compared with each other and with
-- everything else), the coach card and its collapsed chip are one widget, and
-- a modal coach card covers the screen on purpose. Transient slots (toasts,
-- XP drops, banners, the pickup feed) rate lower but are findings all the same.
C.HUD_CONTAINS = {mapBlock = {map = true}, band = {action = true, pouchChip = true, heartChip = true, setChip = true, spellBar = true, prayerBar = true}}
C.HUD_EXCLUSIVE = {{coach = true, coachChip = true}}
C.HUD_CONTEXT = {shipHud = "ship", duelHud = "duel", featureHud = "feature", setChip = "feature"}
C.HUD_TRANSIENT = {toastStack = true, xpDrops = true, xpToast = true, pickupFeed = true, levelBanner = true, coach = true, eventBanner = true, wayToast = true}
C.HUD_VIEWPORTS = {}
for _, vp in ipairs(Shots.VIEWPORTS) do table.insert(C.HUD_VIEWPORTS, {vp[1], vp[2], vp[3], touch = vp[2] < 520}) end
table.insert(C.HUD_VIEWPORTS, {1024, 768, "desktop-1024", touch = false})
table.insert(C.HUD_VIEWPORTS, {1180, 820, "tablet-touch", touch = true})
C.HUD_BARS = {{name = "bars hidden", lift = 0}, {name = "style chip", spellSlots = 0}, {name = "1 spell", spellSlots = 1}, {name = "6 spells", spellSlots = 6},
	{name = "6 spells + prayers", spellSlots = 6, prayer = true}, {name = "prayers", spellSlots = 0, prayer = true}}
local function hudAllowed(a, b, L)
	if (C.HUD_CONTAINS[a] and C.HUD_CONTAINS[a][b]) or (C.HUD_CONTAINS[b] and C.HUD_CONTAINS[b][a]) then return "container" end
	for _, set in ipairs(C.HUD_EXCLUSIVE) do if set[a] and set[b] then return "exclusive-context" end end
	if (a == "coach" or b == "coach") and L.coach and L.coach.modal then return "modal-coach" end
	return nil
end
local hudFindings = {}
local slotPairs, hudLayouts = 0, 0
ok(type(hudTheme.HUD_CONTEXTS) == "table" and #hudTheme.HUD_CONTEXTS == 8, "Theme.HUD_CONTEXTS lists every combination of the context panels")
for _, vp in ipairs(C.HUD_VIEWPORTS) do
	local size = roblox.Vector2.new(vp[1], vp[2])
	-- The game is landscape-locked (default.project.json): portrait shows menus only.
	if vp[1] > vp[2] then
		local seen = {}
		for _, context in ipairs(hudTheme.HUD_CONTEXTS) do
			for _, bars in ipairs(C.HUD_BARS) do
				local slots, L = Shots.slots(hudTheme, size, {touch = vp.touch, context = context, boss = true, spellSlots = bars.spellSlots, prayer = bars.prayer, lift = bars.lift})
				hudLayouts += 1
				-- A caller that only knows the published lift gets the same chips, toasts and ship HUD.
				local byLift = hudTheme.hudLayout(vp[1], vp[2], {touch = vp.touch, context = context, lift = L.lift})
				for _, name in ipairs({"heartChip", "pouchChip", "setChip", "toastStack", "shipHud", "coach", "pickupFeed"}) do
					local a, b = L[name], byLift[name]
					ok(a.x == b.x and a.y == b.y and a.w == b.w and a.h == b.h, name .. " is the same from the published lift at " .. vp[3] .. " / " .. context .. " / " .. bars.name)
				end
				local names = {}
				for name in pairs(slots) do
					if C.HUD_CONTEXT[name] == nil or string.find(context, C.HUD_CONTEXT[name], 1, true) then table.insert(names, name) end
				end
				table.sort(names)
				for i = 1, #names do
					for j = i + 1, #names do
						local a, b = slots[names[i]], slots[names[j]]
						slotPairs += 1
						local ix = math.min(a.x + a.w, b.x + b.w) - math.max(a.x, b.x)
						local iy = math.min(a.y + a.h, b.y + b.h) - math.max(a.y, b.y)
						local key = names[i] .. "|" .. names[j] .. "|" .. a.x .. "," .. a.y .. "," .. a.w .. "," .. a.h .. "|" .. b.x .. "," .. b.y .. "," .. b.w .. "," .. b.h
						if ix > 0.5 and iy > 0.5 and not seen[key] then
							seen[key] = true
							local why = hudAllowed(names[i], names[j], L)
							local ta, tb = C.HUD_TRANSIENT[names[i]], C.HUD_TRANSIENT[names[j]]
							local frac = ix * iy / math.min(a.w * a.h, b.w * b.h)
							local sev = if not ta and not tb then "high" elseif (ta and tb) or frac < 0.25 then "low" else "medium"
							local f = {kind = "hud-overlap", severity = sev, depth = math.floor(math.min(ix, iy)), at = {vp[1], vp[2], 0}, island = vp[3],
								a = names[i], b = names[j], aClass = "hud", bClass = "hud", allowed = why, owner = "hud",
								note = string.format("%s and %s share %dx%d px (%d%% of the smaller) at %dx%d%s, %s%s", names[i], names[j], math.floor(ix), math.floor(iy),
									math.floor(frac * 100), vp[1], vp[2], if context ~= "none" then " in the " .. context .. " context" else "", bars.name, if ta or tb then " (transient)" else "")}
							table.insert(hudFindings, f)
						end
					end
				end
			end
		end
	end
end
ok(hudLayouts == 5 * 8 * 6 and slotPairs >= hudLayouts * 200, "HUD slot pairs compared in every layout (" .. hudLayouts .. " layouts, " .. slotPairs .. " pairs)")
-- §65 regressions behind the HUD zero.
do
	local T = hudTheme
	-- Phone bars vs the notice row (the raid notice used to cover the spell buttons).
	local P = T.hudLayout(844, 390, {touch = true, spellSlots = 6, prayer = true})
	ok(P.stacked and P.toastStack.y + P.toastStack.h <= P.prayerBar.y and P.toastStack.y + P.toastStack.h <= P.xpToast.y, "the phone notice row sits above the XP row, far over the spell and prayer bars")
	ok(P.eventBanner.w == 0 and P.wayToast.w == 0 and P.eventBanner.queue == P.toastStack.queue and P.wayToast.queue == P.toastStack.queue,
		"phones: the event banner and the Wayfinder toast queue on the notice row")
	-- The phone ship strip, the target panel and the notice row stack in the lane.
	local Sh = T.hudLayout(844, 390, {touch = true, context = "ship", spellSlots = 6, prayer = true, boss = true})
	ok(Sh.shipHud.strip and Sh.shipHud.w >= 280 and Sh.shipHud.y >= Sh.targetPanel.y + Sh.targetPanel.h and Sh.toastStack.y >= Sh.shipHud.y + Sh.shipHud.h,
		"phones aboard: target panel, ship strip and notice row stack in the top lane")
	local SD = T.hudLayout(844, 390, {touch = true, context = "ship+duel"})
	ok(SD.shipHud.w == 0 and SD.targetPanel.w == 0 and SD.duelHud.w > 0 and SD.toastStack.y >= SD.duelHud.y + SD.duelHud.h, "phones: a duel HUD takes the lane (the ship strip and the target panel yield)")
	-- The coach card only steps right of the feature card in the feature context.
	local N, F = T.hudLayout(1024, 768, {}), T.hudLayout(1024, 768, {context = "feature"})
	ok(N.coachChip.x == 10 + 250 + 8 and F.coachChip.x == 10 + T.FEATURE_WIDTH + 8 and not N.coach.modal and N.coach.w >= 260, "a 1024 px window keeps its docked coach card outside the feature context")
	-- Theme.place parks a yielded slot off-screen.
	local parked = {}
	T.place(parked, {x = 5, y = 5, w = 0, h = 0})
	ok(parked.Position.X.Offset < -1000 and parked.Size.X.Offset == 0, "a yielded slot is parked off-screen")
	-- The notice queue: one at a time, the next after the minimum display time.
	local log = {}
	local function entry(tag) return function() table.insert(log, "+" .. tag) end, function() table.insert(log, "-" .. tag) end end
	local a1, a2 = entry("a")
	local b1, b2 = entry("b")
	local c1, c2 = entry("c")
	T.notice("qa", 4, a1, a2, 100)
	T.notice("qa", 4, b1, b2, 100.3)
	T.notice("qa", 4, c1, c2, 100.4)
	eq(table.concat(log, " "), "+a", "a second notice waits (the first is not replaced)")
	T.noticeStep("qa", 100.5)
	eq(table.concat(log, " "), "+a", "the notice on screen keeps its minimum time")
	T.noticeStep("qa", 100 + T.NOTICE.min + 0.01)
	eq(table.concat(log, " "), "+a -a +b", "then the next shows")
	T.noticeStep("qa", 100 + 2 * T.NOTICE.min + 0.05)
	eq(table.concat(log, " "), "+a -a +b -b +c", "queued notices each get the minimum time")
	T.noticeStep("qa", 100 + 2 * T.NOTICE.min + 3)
	eq(table.concat(log, " "), "+a -a +b -b +c", "the last one keeps its full time")
	T.noticeStep("qa", 100 + 2 * T.NOTICE.min + 4.1)
	eq(table.concat(log, " "), "+a -a +b -b +c -c", "and leaves")
	local o1, o2 = entry("o1")
	local p1, p2 = entry("o2")
	log = {}
	T.notice("qa", 4, o1, o2, 200, "nav")
	T.notice("qa", 4, p1, p2, 200.1, "nav")
	eq(table.concat(log, " "), "+o1 -o1 +o2", "an owner's newer notice supersedes its own")
	T.noticeStep("qa", 300)
	local theme = fs.readFile("shared/UiTheme.lua")
	ok(has(theme, 'Theme.notice(L.toastStack.queue or "toastStack"') and has(theme, "while not queued and #items >= rows do"), "the one-row toast stack queues instead of destroying the toast on screen")
	ok(has(theme, "Theme.onHudChange(nil, function() if placed.Parent then Theme.place(placed, slot()) end end)"), "a visible toast stack is re-placed when the HUD context changes")
	local raid, nav, combat = fs.readFile("raid.client.lua"), fs.readFile("nav.client.lua"), fs.readFile("combat.client.lua")
	ok(has(raid, 'T.notice(stack.queue or "toastStack"') and has(raid, "T.onHudChange(player, function() if toast.Visible then placeToast() end end)"), "raid notices queue and are re-placed on a context change")
	ok(has(nav, "Theme.notice(toastQueue") and has(nav, "local r = L.wayToast") and has(combat, "Theme.notice(BAR.bannerQueue") and has(combat, "L.targetPanel, L.eventBanner")
		and has(combat, "local slot = L.spellBar") and has(combat, "S.barL.prayerBar") and has(combat, "L.attackButton"), "combat and nav place their widgets on the layout's slots")
	ok(has(fs.readFile("duel.client.lua"), 'T.claimSlot("duelHud", "duel", fight ~= nil or watching ~= nil, player)'), "fighters and spectators both hold the duel slot")
	ok(has(fs.readFile("sailing.client.lua"), "local size = T.screen(gui)") and not has(fs.readFile("sailing.client.lua"), "local size = cam.ViewportSize"), "the ship HUD lays out in its gui's own (safe-inset) space")
	-- Raid notices fit the compact row at the phone text floor (the longest the server sends).
	local longName = string.rep("W", 20)
	local longest = {
		"Thalvorn falls in 59:59! 99999 points (team 999999).  PURPLE: Thalvorn's Abyssal Greatblade!",
		"Thalvorn falls in 59:59! 99999 points (team 999999).  " .. longName .. " found a unique.",
		"You fell in the vault: -999 points. You will return to The Drowned Antechamber.",
		longName .. " left the raid party.",
		"Back into The Undertide Vaults • your points were kept.",
	}
	for _, context in ipairs(T.HUD_CONTEXTS) do
		local stack = T.hudLayout(844, 390, {touch = true, context = context, spellSlots = 6, prayer = true}).toastStack
		for _, text in ipairs(longest) do
			local size, fits = T.fitText(text, math.min(420, stack.w), stack.h, {T.text.label, T.text.compactFloor}, 12)
			ok(fits and size >= T.text.compactFloor, "a " .. #text .. "-character raid notice fits the phone row in the " .. context .. " context")
		end
	end
	ok(has(raid, "T.fitText(text, w, h, {T.text.label, T.text.compactFloor}, 12)") and has(raid, "Enum.TextTruncate.AtEnd"), "the raid toast sizes its text to the row")
end
-- Text over text inside HUD panels and popups (absolute layouts; list / grid
-- layouts cannot overlap). The layout model is verify-uipolish.luau's.
local GUI = {Frame = true, TextLabel = true, TextButton = true, ImageLabel = true, ImageButton = true, ScrollingFrame = true, ViewportFrame = true, TextBox = true, CanvasGroup = true}
local TEXT = {TextLabel = true, TextButton = true, TextBox = true}
local function comp(node, class)
	for _, c in ipairs(node.children) do if c.class == class then return c end end
	return nil
end
local function u2(v) return if type(v) == "table" then v else {0, 0, 0, 0} end
local function sizeOf(node, pw, ph)
	local s = u2(node.props.Size)
	local w, h = s[1] * pw + s[2], s[3] * ph + s[4]
	local c = comp(node, "UISizeConstraint")
	if c then
		local mx, mn = c.props.MaxSize, c.props.MinSize
		if type(mx) == "table" then w, h = math.min(w, mx[1]), math.min(h, mx[2]) end
		if type(mn) == "table" then w, h = math.max(w, mn[1]), math.max(h, mn[2]) end
	end
	return w, h
end
-- Where the glyphs of a text box are: TextScaled text fills the box; other
-- text is estimated at 0.55 em per character (one line), placed by its X / Y
-- alignment, so a left title and a right-aligned status in one row are apart.
local function glyphs(p)
	local k = p[1].props
	if k.TextScaled == true or k.TextWrapped == true then return p end
	local text = tostring(k.Text):gsub("<[^>]+>", "")
	local size = tonumber(k.TextSize) or 14
	local w = math.min(p[4], (utf8.len(text) or #text) * size * 0.55)
	local h = math.min(p[5], size * 1.15)
	local ax = k.TextXAlignment
	local ay = k.TextYAlignment
	local x = if ax == "Left" then p[2] elseif ax == "Right" then p[2] + p[4] - w else p[2] + (p[4] - w) / 2
	local y = if ay == "Top" then p[3] elseif ay == "Bottom" then p[3] + p[5] - h else p[3] + (p[5] - h) / 2
	return {p[1], x, y, w, h}
end
local function textOverlaps(guis, sw, sh, out, tag)
	local function walk(node, pw, ph, path)
		local kids = {}
		for _, c in ipairs(node.children) do if GUI[c.class] and c.props.Visible ~= false then table.insert(kids, c) end end
		local laidOut = comp(node, "UIListLayout") ~= nil or comp(node, "UIGridLayout") ~= nil
		local placed = {}
		for _, k in ipairs(kids) do
			local w, h = sizeOf(k, pw, ph)
			local pos, a = u2(k.props.Position), k.props.AnchorPoint or {0, 0}
			table.insert(placed, {k, pos[1] * pw + pos[2] - a[1] * w, pos[3] * ph + pos[4] - a[2] * h, w, h})
		end
		if not laidOut then
			local texts = {}
			for _, p in ipairs(placed) do
				local k = p[1]
				if TEXT[k.class] and p[4] > 1 and p[5] > 1 and type(k.props.Text) == "string" and string.match(k.props.Text, "%S")
					and (k.props.TextTransparency or 0) < 1 then table.insert(texts, p) end
			end
			for i = 1, #texts do
				for j = i + 1, #texts do
					local a, b = glyphs(texts[i]), glyphs(texts[j])
					local ix = math.min(a[2] + a[4], b[2] + b[4]) - math.max(a[2], b[2])
					local iy = math.min(a[3] + a[5], b[3] + b[5]) - math.max(a[3], b[3])
					if ix > 4 and iy > 4 then
						table.insert(out, {kind = "hud-text", severity = if ix * iy > 0.5 * math.min(a[4] * a[5], b[4] * b[5]) then "medium" else "low",
							depth = math.floor(math.min(ix, iy)), at = {sw, sh, 0}, island = tag, a = path .. "." .. tostring(a[1].props.Name),
							b = path .. "." .. tostring(b[1].props.Name), aClass = "hud", bClass = "hud", owner = "hud",
							note = string.format("text boxes overlap %dx%d px", math.floor(ix), math.floor(iy))})
					end
				end
			end
		end
		for _, p in ipairs(placed) do walk(p[1], p[4], p[5], path .. "." .. tostring(p[1].props.Name)) end
	end
	for _, gui in ipairs(guis) do
		if gui.props.Enabled ~= false then walk(gui, sw, sh, tostring(gui.props.Name)) end
	end
end
local shotsSeen = 0
for _, vp in ipairs(Shots.VIEWPORTS) do
	local size = roblox.Vector2.new(vp[1], vp[2])
	for _, filter in ipairs({"Popup", "HUD-"}) do
		for _, shot in ipairs(Shots.shots(size, filter)) do
			if #shot.guis > 0 then
				shotsSeen += 1
				textOverlaps(shot.guis, vp[1], vp[2], hudFindings, shot.id .. " @ " .. vp[3])
			end
		end
	end
end
ok(shotsSeen >= 52, "every HUD panel and popup laid out at four viewports (" .. shotsSeen .. ")")
for _, f in ipairs(hudFindings) do table.insert(findings, f) end
print(string.format("Part E (HUD): %d checks; %d slot pairs, %d shots; %d HUD findings (%d open).", checks - partE, slotPairs, shotsSeen, #hudFindings, open(hudFindings)))

------------------------------------------------------------------------------
-- F. The report and the gates.
------------------------------------------------------------------------------
local partF = checks
-- Owners: world.server.lua placements go to the layout team; the rest is ours.
for _, f in ipairs(findings) do
	if f.kind == "npc-feet" then f.owner = "npc" end
	f.owner = f.owner or "layout"
end
C.sort(findings)
-- Identical findings (a symmetric pair seen twice) collapse into one row.
do
	local seen, out = {}, {}
	for _, f in ipairs(findings) do
		local key = table.concat({f.kind, tostring(f.a), tostring(f.b), tostring(f.depth), f.at[1], f.at[2], f.at[3], tostring(f.note)}, "|")
		if not seen[key] then seen[key] = true; table.insert(out, f) end
	end
	findings = out
end
local KIND_TEXT = {
	overlap = "(a) props / rocks / trees / signs / decor interpenetrating (incl. inside a building shell)",
	fit = "(a') a forged mesh against a primitive of its own assembly (catalog fit box)",
	walkway = "(b) geometry inside a walkable corridor (path, ramp, bridge / pier deck, skydock)",
	doorway = "(b) geometry under a doorway lintel",
	float = "(c) floating: no support under any footprint sample",
	sink = "(c) sinking: buried deeper than its class allows",
	["npc-embedded"] = "(d) a townsperson's body inside geometry",
	["npc-feet"] = "(d) a townsperson's feet off / under the ground",
	["npc-unreachable"] = "(d) no standable spot within a townsperson's prompt range",
	["prompt-unreachable"] = "(d) no standable spot within a prompt's activation range",
	["anchor-blocked"] = "(d) a waypoint / spawn anchor with no clear standing box",
	["rig-hitbox"] = "(e) a creature rig's pose reaching far past its hitbox",
	["rig-self"] = "(e) a creature rig's limbs passing through each other",
	["rig-ground"] = "(e) a ground creature's pose sinking into / hovering over the ground",
	["creature-wall"] = "(e) a creature hitbox inside walls at its spawn / arena",
	["outfit-clip"] = "(f) a townsperson's body poking through a worn piece during the idle loop",
	["held-clip"] = "(f) a held item passing through the body during a pose",
	["hud-overlap"] = "(g) two HUD slots sharing screen space",
	["hud-text"] = "(g) text printed over text inside a HUD panel / popup",
}
local kinds, owners = {}, {}
local tally = {}
for _, f in ipairs(findings) do
	if not tally[f.kind] then tally[f.kind] = {open = 0, high = 0, medium = 0, low = 0, allowed = 0, owners = {}}; table.insert(kinds, f.kind) end
	local t = tally[f.kind]
	if f.allowed then t.allowed += 1 else
		t.open += 1
		t[f.severity] += 1
		t.owners[f.owner] = (t.owners[f.owner] or 0) + 1
		owners[f.owner] = (owners[f.owner] or 0) + 1
	end
	ok(KIND_TEXT[f.kind] ~= nil, "finding kind " .. f.kind .. " is described")
end
table.sort(kinds)
local function cell(v) return (tostring(v or ""):gsub("|", "/"):gsub("\n", " ")) end
local function fmtAt(f) return string.format("%.1f, %.1f, %.1f", f.at[1], f.at[2], f.at[3]) end
local md = {}
local function w(line) table.insert(md, line) end
w("# Clipping report (contract §65)")
w("")
w("Generated by `verify-clipping.luau` on every build. Do not edit by hand; on a merge conflict, rebuild and take the regenerated file. How to read it: contract §65.")
w("")
w(string.format("Scanned: %d bodies (%d forged meshes at their placed boxes, %d folded IsleDress parts, %d terrain dressing pieces), %d townsfolk, %d prompts, %d waypoints, %d creature rigs x %d poses, %d spawn samples, %d outfit samples, %d held-item samples, %d HUD slot pairs and %d UI shots.",
	stats.bodies, stats.meshes, stats.dressing, stats.terrain, placedNpcs, prompts, anchors, #rigKinds, #C.POSES, spawnsChecked, outfitSamples, heldSamples, slotPairs, shotsSeen))
w("")
w("## Summary")
w("")
w("| Kind | What | Open | High | Medium | Low | Owners (open) | Allowed |")
w("|---|---|---|---|---|---|---|---|")
for _, k in ipairs(kinds) do
	local t = tally[k]
	local o = {}
	for owner, n in pairs(t.owners) do table.insert(o, owner .. " " .. n) end
	table.sort(o)
	w(string.format("| %s | %s | %d | %d | %d | %d | %s | %d |", k, KIND_TEXT[k], t.open, t.high, t.medium, t.low, table.concat(o, ", "), t.allowed))
end
w("")
w("Owners: **layout** = world.server.lua placements (the layout team; never fails the build), **art** = catalog fit / rigs / outfit and prop frames, **terrain** = shared/TerrainArt.lua dressing, **npc** = npc.server.lua placement, **hud** = shared/UiTheme.lua layout. Findings this team owns are gated in verify-clipping.luau Part F.")
local function section(title, pick)
	local rows = {}
	for _, f in ipairs(findings) do if not f.allowed and pick(f) then table.insert(rows, f) end end
	w("")
	w("## " .. title .. " (" .. #rows .. ")")
	w("")
	if #rows == 0 then w("None.") return end
	w("| Severity | Kind | Island / scope | Object | Against | Depth | At | Note |")
	w("|---|---|---|---|---|---|---|---|")
	for _, f in ipairs(rows) do
		w(string.format("| %s | %s | %s | %s | %s | %.2f | %s | %s |", f.severity, f.kind, cell(f.island), cell(f.a), cell(f.b or ""), f.depth, fmtAt(f), cell(f.note or "")))
	end
end
section("For the layout team: world.server.lua placements", function(f) return f.owner == "layout" end)
section("Art: rigs, outfit pieces, props, fit boxes", function(f) return f.owner == "art" end)
section("Terrain dressing", function(f) return f.owner == "terrain" end)
section("NPC placement", function(f) return f.owner == "npc" end)
section("HUD and UI", function(f) return f.owner == "hud" end)
w("")
w("## Allowlist (intentional overlaps; counted, never reported above)")
w("")
w("| Rule | Kinds | Matches | Why |")
w("|---|---|---|---|")
local ruleCount = {}
for _, f in ipairs(findings) do if f.allowed then ruleCount[f.allowed] = (ruleCount[f.allowed] or 0) + 1 end end
for _, rule in ipairs(C.ALLOW) do w(string.format("| %s | %s | %d | %s |", rule.id, rule.kind, ruleCount[rule.id] or 0, cell(rule.reason))) end
for _, id in ipairs({"container", "exclusive-context", "modal-coach"}) do w(string.format("| %s | hud-overlap | %d | HUD slot policy (C.HUD_CONTAINS / C.HUD_EXCLUSIVE / modal coach) |", id, ruleCount[id] or 0)) end
w("")
local report = table.concat(md, "\n") .. "\n"
local json = serde.encode("json", {
	version = 1, contract = "§65", generated_by = "verify-clipping.luau",
	scanned = {bodies = stats.bodies, meshes = stats.meshes, dressing = stats.dressing, terrain = stats.terrain, npcs = placedNpcs, prompts = prompts,
		anchors = anchors, rigs = #rigKinds, poses = #C.POSES, spawnSamples = spawnsChecked, outfitSamples = outfitSamples, heldSamples = heldSamples,
		hudSlotPairs = slotPairs, uiShots = shotsSeen},
	tolerances = {bands = C.BANDS, overlap = C.OVERLAP_TOL, severity = C.SEVERITY, walk = {inset = C.WALK_INSET, floor = C.WALK_FLOOR, headroom = C.WALK_HEADROOM, tol = C.WALK_TOL},
		float = C.FLOAT_TOL, contact = C.CONTACT, bury = C.BURY, npc = {tol = C.NPC_TOL, feet = C.NPC_FEET}, rigSelf = C.RIG_SELF_TOL, creature = C.CREATURE_TOL, outfit = C.OUTFIT_TOL},
	allow = C.ALLOW,
	counts = tally,
	findings = findings,
}, true)
fs.writeDir("docs/qa")
fs.writeFile("docs/qa/clipping-report.md", report)
fs.writeFile("docs/qa/clipping-report.json", json)
ok(fs.readFile("docs/qa/clipping-report.md") == report, "report written")
ok(serde.decode("json", fs.readFile("docs/qa/clipping-report.json")).version == 1, "machine-readable report written")
-- Gates: everything outside world.server.lua placements (art, terrain, NPC
-- placement, HUD) is at zero and must stay there; an intentional overlap takes
-- an allowlist rule with its reason, never a raised number.
local function openOf(pred) return count(findings, function(f) return f.allowed == nil and pred(f) end) end
eq(openOf(function(f) return f.owner == "terrain" end), 0, "terrain dressing clears roofs, trunks, statues and townsfolk (§65 canopy clearance)")
eq(openOf(function(f) return f.kind == "npc-feet" end), 0, "every townsperson stands on the ground (§65 anchor feet)")
eq(openOf(function(f) return f.kind == "fit" end), 0, "forged meshes sit in their assemblies (fit boxes)")
eq(openOf(function(f) return f.kind == "held-clip" and f.owner == "art" and string.sub(tostring(f.a), 1, 5) == "held." end), 0, "player held items clear the body at every carry and swing key")
local outfitOpen = openOf(function(f) return f.kind == "outfit-clip" or (f.kind == "held-clip" and string.sub(tostring(f.a), 1, 4) == "npc.") end)
local rigOpen = openOf(function(f) return string.sub(f.kind, 1, 4) == "rig-" end)
local hudOpen = openOf(function(f) return f.owner == "hud" end)
eq(outfitOpen, 0, "no townsfolk outfit piece or held prop clips the body at any idle-loop key (§65: rolled cloak yoke, apron halter, short hood, rod wrist key)")
eq(rigOpen, 0, "no creature rig sinks into the ground, crosses its own limbs or outreaches its hitbox at any pose (§65: keel clamp, rear / wind / swing / amp, orbit flare)")
eq(hudOpen, 0, "no two HUD slots visible together overlap and no HUD text prints over text (§65: Theme.hudLayout contexts, bars and viewports)")
eq(openOf(function(f) return f.owner == "art" end), 0, "art-owned findings stay at zero")
-- The mechanisms behind the zeros are in place (a removed one would only show
-- up as findings; these name it).
for _, kind in ipairs(rigKinds) do
	local rig = Cat.rigs[kind]
	if GROUND_GAIT[rig.gait] then
		ok(type(rig.keel) == "table" and #rig.keel >= 4 and #rig.keel % 2 == 0 and type(rig.keelFloor) == "number" and rig.keelFloor <= -(rig.hip or 2) + 1e-6,
			kind .. " carries its keel (ground clamp)")
	end
end
do
	local rig = Cat.rigs.crawler
	local rest = Rules.pose(rig, {t = 0}, {seg = {}})
	local strike = Rules.pose(rig, {t = 0, strike = 1}, {seg = {}})
	ok(strike.core.Position.Y > rest.core.Position.Y + 0.2, "a low-slung body lifts its root as it pitches (keel clamp)")
	local dead = Rules.pose(rig, {t = 0, strike = 1, death = 1}, {seg = {}})
	ok(dead.core.Position.Y < rest.core.Position.Y, "the death slump still sinks")
	local s0 = Rules.pose(Cat.rigs.sentinel, {t = 0}, {seg = {}}).seg[5].Position
	local s1 = Rules.pose(Cat.rigs.sentinel, {t = 0, windup = 1}, {seg = {}}).seg[5].Position
	near(Vector3.new(s1.X, 0, s1.Z).Magnitude, Vector3.new(s0.X, 0, s0.Z).Magnitude * (1 + Rules.ORBIT_FLARE), 0.4, "orbiting shards flare out on a windup")
end
-- §65 QC: the legs stay attached (their pivots follow the lift), the root never
-- jumps across a death or a defeat, the pulse is inside the floor allowance.
do
	local worstGap, worstKind, worstFeet = 0, "", 0
	local worstJump, jumpKind = 0, ""
	for _, kind in ipairs(rigKinds) do
		local rig = Cat.rigs[kind]
		if GROUND_GAIT[rig.gait] then
			local rest = Rules.pose(rig, {t = 0}, {seg = {}})
			for _, st in ipairs({{windup = 1}, {strike = 1}, {flinch = 1}, {windup = 0.5}, {strike = 0.5}}) do
				st.t = 0
				local out = Rules.pose(rig, st, {seg = {}})
				for i, seg in ipairs(rig.segs or {}) do
					if seg.role == "legA" or seg.role == "legB" then
						local feet = out.seg[i].Position.Y - rest.seg[i].Position.Y
						local gap = (out.core.Position.Y - rest.core.Position.Y) - feet
						if gap > worstGap then worstGap, worstKind = gap, kind end
						if feet > worstFeet then worstFeet = feet end
					end
				end
			end
			-- Killed (dissolve 0 -> 1) or downed (defeat 0 -> 1) at the height of a windup and of a strike: 1/60 s steps.
			for _, held in ipairs({{windup = 1}, {strike = 1}}) do
				for _, mode in ipairs({"death", "defeat"}) do
					local last = Rules.pose(rig, {t = 0, windup = held.windup, strike = held.strike}, {seg = {}}).core.Position.Y
					local length = if mode == "death" then Rules.TIMING.DISSOLVE else Rules.TIMING.DEFEAT
					local steps = math.ceil(length * 60)
					for k = 0, steps do
						local st = {t = 0, windup = held.windup, strike = held.strike}
						if mode == "death" then st.death = k / steps else st.defeated, st.defeat = true, k / steps end
						local y = Rules.pose(rig, st, {seg = {}}).core.Position.Y
						local jump = math.abs(y - last) / math.max(1, rig.hip or 2)
						if jump > worstJump then worstJump, jumpKind = jump, kind .. " " .. mode end
						last = y
					end
				end
			end
			if rig.pulse then
				-- The pulse's low point at rest is not below what the clamp holds a pitched body to.
				local low = math.huge
				for k = 0, 40 do low = math.min(low, Rules.pose(rig, {t = k * 0.1}, {seg = {}}).core.Position.Y) end
				local pitched = math.huge
				for k = 0, 40 do pitched = math.min(pitched, Rules.pose(rig, {t = k * 0.1, strike = 0.02}, {seg = {}}).core.Position.Y) end
				ok(pitched >= low - 0.02 and pitched <= low + 0.05, kind .. ": the faintest pitch does not pop a pulsing body (the floor allows the pulse)")
			end
		end
	end
	ok(worstGap <= 0.25, string.format("leg pivots stay within 0.25 of the lifted body (worst %.2f, %s)", worstGap, worstKind))
	ok(worstFeet <= 0.4, string.format("feet leave the ground by at most 0.4 in a pounce (worst %.2f)", worstFeet))
	ok(worstJump <= 0.12, string.format("no root jump across a death or defeat (worst %.3f hip-lengths per frame, %s)", worstJump, jumpKind))
	ok(type(Rules.TIMING.DEFEAT) == "number" and has(fs.readFile("creatures.client.lua"), "state.defeat = if reduced then 1 else math.clamp((clock - rec.defeatedAt) / Rules.TIMING.DEFEAT, 0, 1)"),
		"the creature client eases the defeat slump in")
end
ok(Style.TORSO_FRAME.Cloak == nil and Outfits.shapes.Cloak ~= nil, "the cloak sits at the bone's origin (authored to clear the body)")
ok(type(hudTheme.hudContext) == "function" and has(fs.readFile("sailing.client.lua"), 'T.claimSlot("shipHud", "ship"'), "the ship HUD publishes its slot (Theme.hudContext)")
-- Wiring.
ok(has(fs.readFile("scripts/build.sh"), "verify-clipping.luau"), "suite in build.sh")
ok(has(fs.readFile("build.ps1"), "'verify-clipping.luau'"), "suite in build.ps1")
ok(has(fs.readFile("docs/DEPTH-CONTRACT.md"), "## 65. Clipping QA"), "contract §65")
local summary = {}
for _, k in ipairs(kinds) do table.insert(summary, k .. " " .. tally[k].open) end
print(string.format("Part F (report): %d checks. Open by kind: %s. Owners: layout %d, art %d, terrain %d, npc %d, hud %d.", checks - partF, table.concat(summary, ", "),
	owners.layout or 0, owners.art or 0, owners.terrain or 0, owners.npc or 0, owners.hud or 0))
print(string.format("PASS verify-clipping: %d checks.", checks))
print("SUITE-END verify-clipping.luau")
