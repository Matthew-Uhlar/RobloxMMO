-- §59 Folded dressing: static-part headroom without a gameplay change.
-- Part A: the codec (shared/WorldDress.lua) round trip and malformed input.
-- Part B: the real world (tools/world-harness.luau) built twice — folded (as
--   shipped) and with __IsleKeepDressing (every decorative part left on the
--   server) — compared part by part: every collider, prompt / node / light /
--   anchor host, walkable surface and looked-up part stays a server part with
--   identical properties; every folded part comes back from its Model's
--   records exactly; part counts per area and per builder; the budget.
-- Part C: ShapeOwnsModel hosts keep their slot box; server scripts never look
--   up a folded name; no folded part sits over an anchor (server raycasts).
-- Part D: dress.client.lua against the folded world (mocked services).
-- Part E: packaging.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local roblox = require("@lune/roblox")
local Vector3, CFrame = roblox.Vector3, roblox.CFrame

local checks = 0
local function ok(c, label)
	if not c then error("FAIL: " .. label, 2) end
	checks += 1
end
local function eq(a, b, label) ok(a == b, label .. " (got " .. tostring(a) .. ", want " .. tostring(b) .. ")") end
local function near(a, b, tol) return math.abs(a - b) <= (tol or 1e-3) end
local function nearV(a, b, tol) return near(a.X, b.X, tol) and near(a.Y, b.Y, tol) and near(a.Z, b.Z, tol) end
local function has(text, needle) return string.find(text, needle, 1, true) ~= nil end

local WH = require("./tools/world-harness")
local W = WH.dressModule()

------------------------------------------------------------------------------
-- Part A: codec.
------------------------------------------------------------------------------
do
	local rec = {name = "Canopy", shape = "Ball", material = "LeafyGrass", color = "6E9A5E", transparency = 0.2, castShadow = false, canQuery = true,
		size = {6.8, 6.8, 6.8}, pos = {-123.4567, 7.2, 88.125}, rot = {0.1, -1.23456, 0}, attrs = {Shape = "Rock", Tint = "AABBCC", ShapeFit = "Uniform", ShapeScale = 1.5, ShapeOwnsModel = true}}
	local text = W.encode({rec, {name = "Lamp foot", shape = "Block", material = "Slate", color = "192D3B", transparency = 0, castShadow = true, canQuery = false,
		size = {1.4, 0.6, 1.4}, pos = {0, 0.3, 0}, rot = {0, 0, 0}, attrs = {}}})
	local back = W.decode(text)
	eq(#back, 2, "two records round-trip")
	local a = back[1]
	ok(a.name == "Canopy" and a.shape == "Ball" and a.material == "LeafyGrass" and a.color == "6E9A5E" and near(a.transparency, 0.2) and a.castShadow == false and a.canQuery == true, "record fields")
	ok(near(a.pos[1], -123.457) and near(a.pos[3], 88.125) and near(a.rot[2], -1.23456, 1e-5) and near(a.size[1], 6.8), "numbers")
	ok(a.attrs.Shape == "Rock" and a.attrs.Tint == "AABBCC" and a.attrs.ShapeFit == "Uniform" and a.attrs.ShapeScale == 1.5 and a.attrs.ShapeOwnsModel == true, "mesh-slot attributes")
	ok(back[2].canQuery == false and back[2].castShadow == true and next(back[2].attrs) == nil, "flags")
	eq(W.encode(back), text, "decode / encode is stable")
	eq(#W.decode(W.append(text, {rec})), 3, "append adds records")
	for _, bad in ipairs({nil, 5, "", "2;x", "1;a,B,Slate,ZZZZZZ,0,-,1,1,1,0,0,0,0,0,0", "1;a,Q,Slate,FFFFFF,0,-,1,1,1,0,0,0,0,0,0", "1;a,B,Slate,FFFFFF,0,-,1,1,nan,0,0,0,0,0,0", "1;a,B"}) do
		eq(#W.decode(bad), 0, "malformed input decodes to nothing: " .. tostring(bad))
	end
	eq(W.num(-0.00001), "0", "never -0")
	eq(W.num(2.5000), "2.5", "trailing zeros trimmed")
	ok(W.safeName("Shore ledge") and not W.safeName("a,b") and not W.safeName("a;b"), "wire-safe names")
	ok(W.ownedSibling({attrs = {}, transparency = 0, material = "Slate"}) and not W.ownedSibling({attrs = {Shape = "Rock"}, transparency = 0, material = "Slate"})
		and not W.ownedSibling({attrs = {}, transparency = 0, material = "Neon"}) and not W.ownedSibling({attrs = {}, transparency = 1, material = "Slate"}), "owned-sibling rule = forge ownedSiblings")
end

------------------------------------------------------------------------------
-- Part B: folded vs unfolded worlds.
------------------------------------------------------------------------------
local folded = WH.build()
local full = WH.unfolded()
local function path(inst, root)
	local names = {}
	local node = inst.Parent
	while node and node ~= root do table.insert(names, 1, node.Name) node = node.Parent end
	return table.concat(names, "/")
end
local function key(pathText, name, _pos)
	return pathText .. "|" .. name
end
-- Take the bucket entry nearest `pos` (within tol), or nil.
local function take(bucket, pos, tol, posOf)
	if not bucket then return nil end
	local best, bestD = nil, tol
	for i, e in bucket do
		local d = (posOf(e) - pos).Magnitude
		if d <= bestD then best, bestD = i, d end
	end
	return if best then table.remove(bucket, best) else nil
end
local function partPos(e) return e.CFrame.Position end
local function recPos(r) return Vector3.new(r.pos[1], r.pos[2], r.pos[3]) end
local server, records, recordModels = {}, {}, {}
local serverCount, recordCount, marks = 0, 0, 0
local recordNames = {}
for _, d in folded.world:GetDescendants() do
	if d:GetAttribute("IsleDressPart") ~= nil then marks += 1 end
	if d:IsA("BasePart") then
		serverCount += 1
		local k = key(path(d, folded.world), d.Name, d.CFrame.Position)
		server[k] = server[k] or {}
		table.insert(server[k], d)
	end
	local text = d:GetAttribute(W.ATTR)
	if text ~= nil then
		ok(d:IsA("Model"), "IsleDress lives on Models only (" .. d:GetFullName() .. ")")
		local list = W.decode(text)
		local _, semis = string.gsub(text, ";", "")
		eq(#list, semis, d:GetFullName() .. ": every record decodes")
		recordModels[d] = list
		local p = path(d, folded.world)
		p = if p == "" then d.Name else p .. "/" .. d.Name
		for _, r in list do
			recordCount += 1
			recordNames[r.name] = (recordNames[r.name] or 0) + 1
			local k = key(p, r.name, Vector3.new(r.pos[1], r.pos[2], r.pos[3]))
			records[k] = records[k] or {}
			table.insert(records[k], r)
		end
	end
end
eq(marks, 0, "no part is left waiting to be folded")
local fullCount, colliders, fullColliders = 0, 0, 0
local function attrsOf(p)
	local out = {}
	for k, v in p:GetAttributes() do if k ~= W.OWN_BOX and k ~= W.OWN_OFFSET then out[k] = v end end
	return out
end
local function sameAttrs(a, b)
	for k, v in a do if b[k] ~= v then return false end end
	for k, v in b do if a[k] ~= v then return false end end
	return true
end
local foldedByName = {}
for _, d in full.world:GetDescendants() do
	if d:IsA("BasePart") then
		fullCount += 1
		if d.CanCollide then fullColliders += 1 end
		local k = key(path(d, full.world), d.Name, d.CFrame.Position)
		local twin = take(server[k], d.CFrame.Position, 1e-6, partPos)
		if twin then
			ok(twin.ClassName == d.ClassName and twin.CanCollide == d.CanCollide and twin.CanQuery == d.CanQuery and twin.Transparency == d.Transparency
				and nearV(twin.Size, d.Size, 1e-6) and nearV(twin.CFrame.Position, d.CFrame.Position, 1e-6) and nearV(twin.CFrame.LookVector, d.CFrame.LookVector, 1e-6)
				and nearV(twin.CFrame.UpVector, d.CFrame.UpVector, 1e-6) and twin.Material == d.Material and twin.Color == d.Color and sameAttrs(attrsOf(twin), attrsOf(d))
				and #twin:GetChildren() == #d:GetChildren(), "server part unchanged: " .. d:GetFullName())
			if twin.CanCollide then colliders += 1 end
		else
			-- Folded: it must come back exactly from its Model's records.
			local r = take(records[k], d.CFrame.Position, 5e-3, recPos)
			ok(r ~= nil, "folded part has a record: " .. d:GetFullName())
			ok(not d.CanCollide and d.Anchored and #d:GetChildren() == 0 and d.ClassName == "Part", "only non-colliding childless Parts fold: " .. d:GetFullName())
			ok(d:GetAttribute("GatherNode") == nil and string.sub(d.Name, 1, 7) ~= "Anchor_", "no node or anchor folds: " .. d.Name)
			local cf = CFrame.new(r.pos[1], r.pos[2], r.pos[3]) * CFrame.fromEulerAnglesXYZ(r.rot[1], r.rot[2], r.rot[3])
			ok(nearV(cf.Position, d.CFrame.Position, 2e-3) and nearV(cf.LookVector, d.CFrame.LookVector, 1e-4) and nearV(cf.UpVector, d.CFrame.UpVector, 1e-4), "record frame: " .. d:GetFullName())
			ok(near(r.size[1], d.Size.X, 1e-4) and near(r.size[2], d.Size.Y, 1e-4) and near(r.size[3], d.Size.Z, 1e-4), "record size: " .. d:GetFullName())
			ok(r.shape == d.Shape.Name and r.material == d.Material.Name and near(r.transparency, d.Transparency) and r.castShadow == d.CastShadow and r.canQuery == d.CanQuery, "record look: " .. d:GetFullName())
			local c = roblox.Color3.fromHex(r.color)
			ok(near(c.R, d.Color.R, 0.5 / 255 + 1e-6) and near(c.G, d.Color.G, 0.5 / 255 + 1e-6) and near(c.B, d.Color.B, 0.5 / 255 + 1e-6), "record colour: " .. d:GetFullName())
			for k2, v in attrsOf(d) do
				local got = r.attrs[k2]
				if typeof(v) == "Color3" then ok(got ~= nil and roblox.Color3.fromHex(got):ToHex() ~= nil and near(roblox.Color3.fromHex(got).R, v.R, 0.5 / 255 + 1e-6), "record tint: " .. d.Name)
				elseif type(v) == "number" then ok(near(got, v, 1e-4), "record number attribute " .. k2)
				else eq(got, v, "record attribute " .. k2 .. " of " .. d.Name) end
			end
			foldedByName[d.Name] = (foldedByName[d.Name] or 0) + 1
		end
	end
end
for k, bucket in server do eq(#bucket, 0, "every folded-world server part exists in the reference: " .. k) end
for k, bucket in records do eq(#bucket, 0, "every record matches a reference part: " .. k) end
eq(serverCount + recordCount, fullCount, "server parts + records = the unfolded world")
eq(colliders, fullColliders, "every collider stays a server part (" .. colliders .. ")")
local freed = fullCount - serverCount
local ARENA = 28 -- §58 Colosseum (DU.SLOTS x DU.PART_BUDGET), asserted in verify-duels
ok(freed >= 500, "at least 500 static parts freed (" .. freed .. ")")
eq(WH.staticParts(), serverCount, "staticParts counts server parts only")
ok(serverCount + ARENA <= 3500, "static world + Colosseum <= 3,500 (" .. serverCount .. " + " .. ARENA .. " = " .. (serverCount + ARENA) .. ")")
print(string.format("Static parts: %d -> %d (+%d Colosseum = %d / 4000); %d folded into client dressing.", fullCount, serverCount, ARENA, serverCount + ARENA, freed))

-- Per area (each island / top-level model): before -> after.
do
	local function census(root)
		local out = {}
		for _, top in ipairs({root:FindFirstChild("Islands"), root:FindFirstChild("AetherIsles")}) do
			for _, m in top:GetChildren() do
				local n = if m:IsA("BasePart") then 1 else 0
				for _, d in m:GetDescendants() do if d:IsA("BasePart") then n += 1 end end
				local name = string.gsub(m.Name, "_%d+$", "")
				out[name] = (out[name] or 0) + n
			end
		end
		return out
	end
	local before, after = census(full.world), census(folded.world)
	local rows = {}
	for name, n in before do
		ok((after[name] or 0) <= n, name .. " never gains parts")
		if n - (after[name] or 0) > 0 then table.insert(rows, {name, n, after[name] or 0}) end
	end
	table.sort(rows, function(a, b) return a[2] - a[3] > b[2] - b[3] end)
	local lines = {}
	for _, r in rows do table.insert(lines, string.format("%s %d->%d", r[1], r[2], r[3])) end
	print("Freed per area: " .. table.concat(lines, "; "))
	local byName = {}
	for name, n in foldedByName do table.insert(byName, name .. " " .. n) end
	table.sort(byName)
	print("Folded per part: " .. table.concat(byName, ", "))
end

-- Per builder: what each builder keeps on the server and what it folds.
do
	local function each(root, name, fn)
		local n = 0
		for _, d in root:GetDescendants() do if d.Name == name and d:IsA("Model") then fn(d) n += 1 end end
		return n
	end
	local function serverParts(m)
		local list = {}
		for _, c in m:GetChildren() do if c:IsA("BasePart") then table.insert(list, c.Name) end end
		table.sort(list)
		return table.concat(list, "+")
	end
	local function recordNamesOf(m)
		local list = {}
		for _, r in W.decode(m:GetAttribute(W.ATTR)) do table.insert(list, r.name) end
		table.sort(list)
		return table.concat(list, "+")
	end
	local expect = {
		["Lamp post"] = {"Aether lantern+Bronze mast", "Lamp foot"},
		["Meadow tree"] = {"Trunk", "Canopy"},
		["Pine tree"] = {"Trunk", "Pine boughs+Pine crown"},
		["Palm tree"] = {"Trunk", "Palm fronds"},
		["Dead tree"] = {"Trunk", "Bare bough"},
		["Rock outcrop"] = {"Outcrop rock+Outcrop rock", "Outcrop rock"},
		["Towering windpine"] = {"Pine trunk", "Needle tier+Needle tier+Needle tier+Needle tier+Needle tier"},
		["Drifting spire"] = {"", "Distant basalt+Distant shard"},
	}
	for name, want in expect do
		local n = each(folded.world, name, function(m)
			eq(serverParts(m), want[1], name .. " keeps " .. (if want[1] == "" then "nothing" else want[1]) .. " on the server")
			eq(recordNamesOf(m), want[2], name .. " folds " .. want[2])
		end)
		ok(n > 0, "builder seen: " .. name .. " x" .. n)
	end
	-- Log trees stay whole (their tiers are the node's own visuals).
	for _, d in folded.world:GetDescendants() do
		if d:IsA("BasePart") and d:GetAttribute("GatherNode") ~= nil then
			ok(d.Parent:GetAttribute(W.ATTR) == nil, "a gather node's model folds nothing: " .. d.Parent.Name)
		end
	end
	-- Pagoda pines of the grove fold their tiers; a Windpine Log tree keeps them.
	local logTiers = 0
	for _, d in folded.world:GetDescendants() do if d.Name == "Needle tier" and d:IsA("BasePart") then logTiers += 1 end end
	ok(logTiers > 0 and (foldedByName["Needle tier"] or 0) == 30, "decorative pines fold 30 tiers, log trees keep theirs (" .. logTiers .. ")")
	-- Market stalls: the counter (collider + MarketStall mesh) stays; awning and top fold.
	local stalls = 0
	for _, d in folded.world:GetDescendants() do
		if d:IsA("BasePart") and d.Name == "Counter" and d:GetAttribute("Shape") == "MarketStall" then
			stalls += 1
			ok(d.CanCollide, "stall counter still collides")
			local names = recordNamesOf(d.Parent)
			ok(has(names, "Counter top") and (has(names, "Striped canvas") or has(names, "Awning")), "stall dressing folded: " .. d.Parent.Name)
		end
	end
	ok(stalls >= 10, "market and thieving stalls (" .. stalls .. ")")
	-- Agility perches: the perch (walkable, collides) and its four invisible guards stay; the keel folds.
	local perches, guards = 0, 0
	for _, d in folded.world:GetDescendants() do
		if d:IsA("BasePart") and d.Name == "Agility perch" then perches += 1; ok(d.CanCollide, "perch walkable") end
		if d:IsA("BasePart") and d.Name == "Perch guard" then guards += 1; ok(d.CanCollide and d.Transparency == 1, "perch guard collider") end
	end
	eq(guards, perches * 4, "four guards per perch")
	eq(foldedByName["Perch keel"], perches, "one keel folded per perch")
	-- Islands: rim guards (colliders) stay; the shore ledges below the rim fold.
	local edge = 0
	for _, d in folded.world:GetDescendants() do if d:IsA("BasePart") and d.Name == "Edge guard" then edge += 1; ok(d.CanCollide, "edge guard collides") end end
	ok(edge >= 380, "edge guards stay (" .. edge .. ")")
	ok((foldedByName["Shore ledge"] or 0) >= 70 and (foldedByName["Cliff rock"] or 0) >= 100, "shore ledges and tier cliff rocks fold")
end

------------------------------------------------------------------------------
-- Part C: slot boxes, lookups, anchors.
------------------------------------------------------------------------------
do
	-- Every ShapeOwnsModel host whose siblings folded carries the box the forge
	-- would have computed from the unfolded siblings (WorldDress.ownBox mirrors
	-- forge.client.lua slotBox; verify-mesh compares the forged meshes too).
	local hosts = 0
	local refHosts = {}
	for _, d in full.world:GetDescendants() do
		if d:IsA("BasePart") and d:GetAttribute("ShapeOwnsModel") == true then
			local k = key(path(d, full.world), d.Name, d.CFrame.Position)
			refHosts[k] = refHosts[k] or {}
			table.insert(refHosts[k], d)
		end
	end
	for _, d in folded.world:GetDescendants() do
		if d:IsA("BasePart") and d:GetAttribute(W.OWN_BOX) ~= nil then
			hosts += 1
			ok(d:GetAttribute("ShapeOwnsModel") == true and d.Parent:GetAttribute(W.ATTR) ~= nil, "only owner hosts of folded models carry a box")
			local ref = take(refHosts[key(path(d, folded.world), d.Name, d.CFrame.Position)], d.CFrame.Position, 1e-6, partPos)
			ok(ref ~= nil, "reference host")
			local siblings = {}
			for _, c in ref.Parent:GetChildren() do
				if c ~= ref and c:IsA("BasePart") and c:GetAttribute("Shape") == nil and c.Transparency < 1 and c.Material ~= roblox.Enum.Material.Neon then
					table.insert(siblings, {cframe = c.CFrame, size = c.Size})
				end
			end
			ok(#ref.Parent:GetChildren() <= W.OWN_LIMIT, "owner model small enough for the forge")
			local centre, size = W.ownBox({cframe = ref.CFrame, size = ref.Size, cylinder = ref.Shape == roblox.Enum.PartType.Cylinder}, siblings)
			ok(nearV(d:GetAttribute(W.OWN_BOX), Vector3.new(size[1], size[2], size[3]), 1e-4) and nearV(d:GetAttribute(W.OWN_OFFSET), Vector3.new(centre[1], centre[2], centre[3]), 1e-4),
				"owner box = the unfolded slot box: " .. d:GetFullName())
		end
	end
	ok(hosts >= 150, "owner hosts with a recorded box (" .. hosts .. ")")
	-- No server script looks a folded part up by name (client readers see the local parts).
	local servers = {}
	for _, file in fs.readDir(".") do
		if string.match(file, "%.server%.lua$") and file ~= "world.server.lua" then table.insert(servers, {file, fs.readFile(file)}) end
	end
	table.insert(servers, {"trails.lua", fs.readFile("trails.lua")})
	ok(#servers >= 15, "server scripts scanned")
	for name in recordNames do
		for _, s in servers do ok(not has(s[2], '"' .. name .. '"'), s[1] .. " never looks up folded \"" .. name .. "\"") end
	end
	-- World-script lookups of folded names happen only at build time (before the fold).
	local world = fs.readFile("world.server.lua")
	local foldAt = select(1, string.find(world, "Dress.fold(world)", 1, true))
	ok(foldAt ~= nil and foldAt > select(1, string.find(world, "Signs.settle(islandsFolder)", 1, true)), "the static fold runs after the sign settle (awnings / stalls)")
	-- Walkable / path surfaces are never folded.
	local Terrain = luau.load(fs.readFile("shared/TerrainArt.lua"), {environment = {Enum = roblox.Enum, Vector3 = Vector3, CFrame = CFrame, Color3 = roblox.Color3, typeof = typeof}, injectGlobals = true})
	local okT, T = pcall(Terrain)
	if okT and type(T) == "table" then
		for name in recordNames do ok(not T.PATH_NAMES[name] and not T.WATER_NAMES[name], name .. " is no path or water surface") end
	end
	-- Server raycasts for townsfolk feet (npc.server.lua: from 60 studs above
	-- the NPC anchor) must find the same ground: no folded part over an NPC anchor.
	local anchors = 0
	for _, d in folded.world:GetDescendants() do
		if d:IsA("BasePart") and string.sub(d.Name, 1, 11) == "Anchor_NPC_" then
			anchors += 1
			local a = d.CFrame.Position
			for m, list in recordModels do
				for _, r in list do
					local half = math.max(r.size[1], r.size[2], r.size[3]) / 2
					local dx, dz = r.pos[1] - a.X, r.pos[3] - a.Z
					if dx * dx + dz * dz < (half * 0.7) ^ 2 and r.pos[2] - half > a.Y + 1 and r.pos[2] - half < a.Y + 60 then
						error("FAIL: folded " .. r.name .. " (" .. m.Name .. ") hangs over " .. d:GetFullName())
					end
				end
			end
		end
	end
	ok(anchors >= 30, "NPC anchors checked (" .. anchors .. ")")
	checks += 1
end

------------------------------------------------------------------------------
-- Part D: dress.client.lua.
------------------------------------------------------------------------------
do
	local client = WH.client()
	local locals = 0
	for _, d in client.world:GetDescendants() do
		if d:IsA("BasePart") and d:GetAttribute(W.LOCAL) == true then
			locals += 1
			ok(not d.CanCollide and not d.CanTouch and d.Anchored, "local dressing never collides")
		end
	end
	eq(locals, recordCount, "the client harness rebuilds every record")
	eq(WH.staticParts(), serverCount, "local parts never count as static")
	-- The real client script against folded models and mocked signals.
	local function signal()
		local list = {}
		return {Connect = function(_, f)
			local c = {Connected = true}
			function c.Disconnect(self) self.Connected = false end
			table.insert(list, {f, c})
			return c
		end, Fire = function(_, ...) for _, e in list do if e[2].Connected then e[1](...) end end end}
	end
	local attrSignals = {}
	local function attrSignal(inst, name)
		attrSignals[inst] = attrSignals[inst] or {}
		attrSignals[inst][name] = attrSignals[inst][name] or signal()
		return attrSignals[inst][name]
	end
	local ancestry = {}
	for _, class in ipairs({"Model", "Part"}) do
		roblox.implementMethod(class, "GetAttributeChangedSignal", function(self, name) return attrSignal(self, name) end)
		roblox.implementProperty(class, "AncestryChanged", function(self)
			ancestry[self] = ancestry[self] or signal()
			return ancestry[self]
		end)
	end
	local function setAttr(inst, name, value)
		inst:SetAttribute(name, value)
		attrSignal(inst, name):Fire()
	end
	local wsp = roblox.Instance.new("Model")
	wsp.Name = "Workspace"
	local probes = {}
	for _, name in ipairs({"Lamp post", "Meadow tree", "Rock outcrop"}) do
		for _, d in folded.world:GetDescendants() do
			if d.Name == name and d:IsA("Model") and d:GetAttribute(W.ATTR) then
				local copy = d:Clone()
				for _, c in copy:GetChildren() do if c:GetAttribute(W.LOCAL) then c:Destroy() end end -- WH.client() dressed the source
				table.insert(probes, copy)
				break
			end
		end
	end
	eq(#probes, 3, "probe models")
	local added = signal()
	local scriptHost = {}
	local env = {
		game = {GetService = function(_, name)
			if name == "ReplicatedStorage" then return {WaitForChild = function() return "AetherWorldDress" end} end
			error(name)
		end},
		workspace = wsp, script = scriptHost,
		require = function(target) assert(target == "AetherWorldDress") return W end,
		Instance = {new = function(class)
			if class == "BindableFunction" then return {} end -- the test hook (no OnInvoke in Lune)
			return roblox.Instance.new(class)
		end},
		Vector3 = Vector3, CFrame = CFrame, Color3 = roblox.Color3, Enum = roblox.Enum,
	}
	roblox.implementProperty("Model", "DescendantAdded", function(self) return if self == wsp then added else signal() end)
	probes[1].Parent = wsp -- present when the script starts
	local source = fs.readFile("dress.client.lua")
	ok(string.sub(source, 1, 9) == "--!strict", "QC L10: dress.client.lua is --!strict")
	ok(string.sub(fs.readFile("shared/WorldDress.lua"), 1, 9) == "--!strict", "QC L10: shared/WorldDress.lua is --!strict")
	luau.load(source, {debugName = "dress.client.lua", environment = env, injectGlobals = true})()
	local lamp = probes[1]
	local foot = lamp:FindFirstChild("Lamp foot")
	ok(foot and foot:GetAttribute(W.LOCAL) == true and not foot.CanCollide and not foot.CanTouch, "existing lamp rebuilt its foot locally")
	eq(lamp:GetAttribute(W.BUILT), true, "QC L7: a built Model is marked IsleDressBuilt")
	local mast = lamp:FindFirstChild("Bronze mast")
	eq(foot.LocalTransparencyModifier, 0, "fallback foot shows while the mast has no mesh")
	setAttr(mast, "ShapeDone", true)
	eq(foot.LocalTransparencyModifier, 1, "the foot hides once the lamp mesh stands")
	setAttr(mast, "ShapeDone", nil)
	eq(foot.LocalTransparencyModifier, 0, "and shows again when the mesh is released")
	-- A model added later (a home, a crew haven).
	probes[2].Parent = wsp
	added:Fire(probes[2])
	local canopy = probes[2]:FindFirstChild("Canopy")
	ok(canopy and canopy:GetAttribute(W.LOCAL) == true, "late model rebuilt")
	-- QC L6: appending records builds only the new record; the old part stays.
	local text = probes[2]:GetAttribute(W.ATTR)
	setAttr(probes[2], W.ATTR, text .. ";" .. "Wildflowers,C,Fabric,D67D6A,0,-,0.06,4,4,1,2,3,0,0,1.5708")
	local cnt = 0
	for _, c in probes[2]:GetChildren() do if c:GetAttribute(W.LOCAL) then cnt += 1 end end
	eq(cnt, 2, "appended record built once")
	ok(probes[2]:FindFirstChild("Canopy") == canopy and canopy.Parent == probes[2], "QC L6: the earlier local part is kept, not rebuilt")
	-- A rewrite (not an append) rebuilds the Model.
	setAttr(probes[2], W.ATTR, text)
	cnt = 0
	for _, c in probes[2]:GetChildren() do if c:GetAttribute(W.LOCAL) then cnt += 1 end end
	ok(cnt == 1 and probes[2]:FindFirstChild("Canopy") ~= canopy, "a rewrite rebuilds")
	-- QC L4: a record that fails to build is skipped and the pairs stay aligned.
	do
		local scratch = roblox.Instance.new("Model")
		local recs = W.decode("1;Bad,B,NoSuchMaterial,FFFFFF,0,-,1,1,1,0,0,0,0,0,0;Good,S,Slate,FFFFFF,0,-,1,1,1,0,5,0,0,0,0")
		eq(#recs, 2, "two records decode")
		local pairs_ = W.build(scratch, recs)
		ok(#pairs_ == 1 and pairs_[1].record.name == "Good" and pairs_[1].part.Name == "Good", "QC L4: the failed record is skipped; part and record stay paired")
		ok(W.appended("1;a", "1;a;b") ~= nil and W.appended("1;a", "1;ab") == nil and W.appended("1;a", "2;x") == nil, "QC L6: only a true append is incremental")
	end
	-- An outcrop's third rock; removing the attribute clears the local parts.
	probes[3].Parent = wsp
	added:Fire(probes[3])
	ok(#probes[3]:GetChildren() == 3, "outcrop: two server rocks + one local")
	setAttr(probes[3], W.ATTR, nil)
	eq(#probes[3]:GetChildren(), 2, "attribute removed: local part gone, server parts stay")
	-- QC L5: a Model that leaves is forgotten; back under the workspace it is rebuilt.
	probes[2].Parent = nil
	ancestry[probes[2]]:Fire()
	cnt = 0
	for _, c in probes[2]:GetChildren() do if c:GetAttribute(W.LOCAL) then cnt += 1 end end
	eq(cnt, 0, "a removed model drops its local parts")
	probes[2].Parent = wsp
	added:Fire(probes[2])
	cnt = 0
	for _, c in probes[2]:GetChildren() do if c:GetAttribute(W.LOCAL) then cnt += 1 end end
	eq(cnt, 1, "QC L5: back in the workspace it is rebuilt")
	setAttr(probes[2], W.ATTR, text .. ";" .. "Wildflowers,C,Fabric,D67D6A,0,-,0.06,4,4,1,2,3,0,0,1.5708")
	cnt = 0
	for _, c in probes[2]:GetChildren() do if c:GetAttribute(W.LOCAL) then cnt += 1 end end
	eq(cnt, 2, "QC L5: exactly one live watch after the return (no doubled parts)")
	-- QC L7: terrain's readiness rule.
	local T = luau.load(fs.readFile("shared/TerrainArt.lua"), {environment = {Enum = roblox.Enum, Vector3 = Vector3, CFrame = CFrame, Color3 = roblox.Color3, typeof = typeof}, injectGlobals = true})()
	local isle = roblox.Instance.new("Model")
	local sub = roblox.Instance.new("Model")
	sub.Parent = isle
	ok(T.dressReady(isle), "an island without dressing is ready")
	sub:SetAttribute(W.ATTR, "1;x")
	ok(not T.dressReady(isle), "QC L7: dressing not yet rebuilt -> wait")
	sub:SetAttribute(W.BUILT, true)
	ok(T.dressReady(isle), "rebuilt -> ready")
	local terrain = fs.readFile("terrain.client.lua")
	ok(has(terrain, "T.dressReady(state.model)") and has(terrain, "Terrain.DRESS_WAIT"), "terrain's first plan waits for the dressing (with a time-out)")
	-- The phone tour (verify-mesh) forges these local parts as the client does.
	ok(has(fs.readFile("verify-mesh.luau"), "AetherWorldDress") , "verify-mesh's tour rebuilds the local dressing")
end

------------------------------------------------------------------------------
-- Part F: fold rules (QC L2 / L3 / L10) and story set-piece spots (QC L8).
------------------------------------------------------------------------------
do
	local Fold = folded.dress
	ok(Fold ~= nil and type(Fold.fold) == "function", "the world's Dress table (harness hook)")
	eq(Fold.MAX_CHARS, W.MAX_CHARS, "one IsleDress length cap in the world and the codec")
	local function scratchModel()
		local root = roblox.Instance.new("Folder")
		local m = roblox.Instance.new("Model")
		m.Name = "Scratch"
		m.Parent = root
		return root, m
	end
	local function piece(m, name, at, collide)
		local p = roblox.Instance.new("Part")
		p.Name, p.Anchored, p.CanCollide, p.Size, p.CFrame = name, true, collide == true, Vector3.new(1, 1, 1), CFrame.new(at)
		p:SetAttribute(Fold.MARK, true)
		p.Parent = m
		return p
	end
	-- QC L2: one bad part keeps every part of the Model; strict build errors.
	local root, m = scratchModel()
	piece(m, "Good A", Vector3.new(0, 0, 0))
	piece(m, "Bad collider", Vector3.new(2, 0, 0), true)
	piece(m, "Good B", Vector3.new(4, 0, 0))
	local okStrict, err = pcall(Fold.fold, root)
	ok(not okStrict and has(tostring(err), "non-colliding"), "QC L2: the static (strict) fold names the bad part")
	eq(#m:GetChildren(), 3, "QC L2: nothing destroyed before validation failed")
	for _, c in m:GetChildren() do c:SetAttribute(Fold.MARK, true) end
	eq(Fold.fold(root, true), 0, "QC L2: a live (lenient) fold skips the Model")
	ok(#m:GetChildren() == 3 and m:GetAttribute(Fold.ATTR) == nil, "lenient: every part kept, no record")
	for _, c in m:GetChildren() do eq(c:GetAttribute(Fold.MARK), nil, "marks cleared on a skipped Model") end
	-- QC L3: a second fold keeps the union of the host's box.
	local root2, m2 = scratchModel()
	local host = roblox.Instance.new("Part")
	host.Name, host.Anchored, host.CanCollide, host.Size, host.CFrame = "Host", true, true, Vector3.new(1, 1, 1), CFrame.new(0, 0, 0)
	host:SetAttribute("ShapeOwnsModel", true)
	host:SetAttribute("Shape", "Rock")
	host.Parent = m2
	piece(m2, "East", Vector3.new(5, 0, 0))
	eq(Fold.fold(root2), 1, "first fold")
	local box1, off1 = host:GetAttribute(W.OWN_BOX), host:GetAttribute(W.OWN_OFFSET)
	ok(near(box1.X, 6, 1e-4) and near(off1.X, 2.5, 1e-4), "box spans host + east")
	piece(m2, "West", Vector3.new(-7, 0, 0))
	eq(Fold.fold(root2, true), 1, "re-fold")
	local box2, off2 = host:GetAttribute(W.OWN_BOX), host:GetAttribute(W.OWN_OFFSET)
	ok(near(box2.X, 13, 1e-4) and near(off2.X, -1, 1e-4), "QC L3: the re-fold keeps the union (east + host + west), never shrinks")
	eq(#W.decode(m2:GetAttribute(Fold.ATTR)), 2, "records append")
	-- QC L10: an IsleDress value never reaches MAX_CHARS.
	local root3, m3 = scratchModel()
	for i = 1, 900 do piece(m3, "Long dressing name number " .. i, Vector3.new(i, 0, 0)) end
	local okBig, errBig = pcall(Fold.fold, root3)
	ok(not okBig and has(tostring(errBig), tostring(Fold.MAX_CHARS)), "QC L10: an oversize IsleDress is refused (strict)")
	eq(Fold.fold(root3, true), 0, "lenient: kept on the server")
	local longest = 0
	for _, d in folded.world:GetDescendants() do
		local t = d:GetAttribute(W.ATTR)
		if type(t) == "string" then longest = math.max(longest, #t) end
	end
	ok(longest > 0 and longest < W.MAX_CHARS, "every shipped IsleDress is under the cap (longest " .. longest .. ")")
	-- QC L1 (home additions fold) is exercised in verify-world (HomeLanterns at runtime).
	ok(has(fs.readFile("verify-world.luau"), "QC L1"), "verify-world covers a runtime home addition")
	-- QC L8: story set pieces are placed by a ray from 60 studs above
	-- Host.placeOf's spot: no folded part may hang over any of them.
	local Host
	local storyEnv = {
		game = {GetService = function(_, name)
			if name == "ReplicatedStorage" then return {WaitForChild = function() return {} end} end
			if name == "ServerStorage" then return roblox.Instance.new("Folder") end
			return {}
		end},
		workspace = roblox.Instance.new("Workspace"), Instance = roblox.Instance, Vector3 = Vector3, CFrame = CFrame, Color3 = roblox.Color3, Enum = roblox.Enum,
		require = function() return folded.Data end,
		__StoryHostHarness = function(h) Host = h end,
	}
	luau.load(fs.readFile("story.server.lua"), {environment = storyEnv, injectGlobals = true})()
	ok(Host ~= nil and type(Host.placeOf) == "function", "story host loads (Host.placeOf)")
	local spots = 0
	for _, pc in ipairs(folded.Data.Story.Pieces) do
		local isle = folded.islands:FindFirstChild(pc.isle)
		if isle then
			local pos = Host.placeOf(isle, pc, nil)
			if pos then
				spots += 1
				-- The vertical ray through the spot, against each folded part's box
				-- (sampled along the ray in the part's own frame).
				for mdl, list in recordModels do
					for _, r in list do
						local cf = CFrame.new(r.pos[1], r.pos[2], r.pos[3]) * CFrame.fromEulerAnglesXYZ(r.rot[1], r.rot[2], r.rot[3])
						local reach = math.max(r.size[1], r.size[2], r.size[3])
						if math.abs(r.pos[1] - pos.X) <= reach and math.abs(r.pos[3] - pos.Z) <= reach then
							for y = pos.Y - 80, pos.Y + 60, 0.25 do
								local l = cf:PointToObjectSpace(Vector3.new(pos.X, y, pos.Z))
								if math.abs(l.X) <= r.size[1] / 2 and math.abs(l.Y) <= r.size[2] / 2 and math.abs(l.Z) <= r.size[3] / 2 then
									error("FAIL: folded " .. r.name .. " (" .. mdl.Name .. ") is on the ray of story piece " .. pc.id)
								end
							end
						end
					end
				end
			end
		end
	end
	ok(spots >= #folded.Data.Story.Pieces - 1 and spots >= 5, "QC L8: story set-piece spots checked (" .. spots .. ")")
end

------------------------------------------------------------------------------
-- Part E: packaging and docs.
------------------------------------------------------------------------------
do
	local project = fs.readFile("default.project.json")
	ok(has(project, '"AetherWorldDress": { "$path": "shared/WorldDress.lua" }') and has(project, '"IsleWorldDress": { "$path": "dress.client.lua" }'), "project registers the codec and the client")
	local verify = fs.readFile("verify.luau")
	ok(has(verify, 'IsleWorldDress = "dress.client.lua"') and has(verify, 'AetherWorldDress = "shared/WorldDress.lua"'), "verify.luau binds both")
	for _, file in ipairs({"scripts/build.sh", "build.ps1"}) do ok(has(fs.readFile(file), "verify-dressing.luau"), file .. " runs this suite") end
	local forge = fs.readFile("forge.client.lua")
	ok(has(forge, 'part:GetAttribute("ShapeOwnBox")') and has(forge, "local OWN_LIMIT = " .. W.OWN_LIMIT), "the forge reads ShapeOwnBox; OWN_LIMIT matches")
	ok(#luau.compile(fs.readFile("dress.client.lua")) > 0 and #luau.compile(fs.readFile("shared/WorldDress.lua")) > 0, "client and codec compile")
	ok(has(fs.readFile("docs/DEPTH-CONTRACT.md"), "## 59."), "contract §59")
end

print("verify-dressing: " .. checks .. " checks passed")
print("SUITE-END verify-dressing.luau")
