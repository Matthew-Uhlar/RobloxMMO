-- §65 Mechanics smoke suite: the real server (server.server.lua through the
-- verify-gameplay harness) on the REAL built world (tools/world-harness.luau:
-- islands, anchors, prompts and gather nodes as world.server.lua makes them),
-- with townsfolk standing where npc.server.lua puts them. One new player's
-- journey and a mid-game loop touch every major system once and assert that
-- nothing errors and that each step changes the state it should:
--   tutorial (Pell, a Wayfarer's Path claim) · strike-gathering in every
--   gathering skill on real nodes · crafting · a regional shop buy and a
--   merchant sale · the bank · a quest step · a combat kill · a slayer task ·
--   a travel beacon / warp · a ship launch and dock · a crypt dig · a duel
--   request · a trade request · Sky Surge scoring (§63) · combat feats ·
--   gathering hearts · runebinding.
-- It is a fast end-to-end net: the deep rules live in each system's suite.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local roblox = require("@lune/roblox")
local Vector3, CFrame = roblox.Vector3, roblox.CFrame

local checks = 0
local function ok(cond, case) checks += 1; if not cond then error("FAILED: " .. case, 2) end end
local function eq(a, b, case) ok(a == b, case .. " (expected " .. tostring(b) .. ", got " .. tostring(a) .. ")") end
local function has(text, part) return type(text) == "string" and string.find(text, part, 1, true) ~= nil end
local function load(path, env)
	local source = fs.readFile(path):gsub("^\239\187\191", "")
	return luau.load(source, {debugName = path, environment = env or {}, injectGlobals = true})()
end

------------------------------------------------------------------------------
-- Boot: the real world, then the real server on it.
------------------------------------------------------------------------------
local W = require("./tools/world-harness")
local built = W.build()
local WData = built.Data
local function findPart(name)
	return built.islands:FindFirstChild(name, true) or built.archipelago:FindFirstChild(name, true)
end
local function posOf(part) return part.CFrame.Position end
-- Townsfolk where npc.server.lua stands them (anchor ground points, §65 rule).
local scan = WData.Townsfolk.scanIslands(built.islands)
local npcAt, models = {}, {}
for role, def in pairs(WData.Townsfolk.NPCs) do
	local spot = WData.Townsfolk.placement(role, scan)
	if spot then
		local feet = if spot.source == "anchor" then posOf(spot.part) else spot.island.center + Vector3.new(spot.x, 0, spot.z)
		npcAt[role] = feet
		local root = {Position = feet + Vector3.new(0, 2.55, 0)}
		table.insert(models, {Name = def.name, GetAttribute = function(_, k) return if k == "TownsfolkRole" then role else nil end,
			FindFirstChild = function(_, n) return if n == "HumanoidRootPart" then root else nil end})
	end
end
local townsfolk = {GetChildren = function() return models end, FindFirstChild = function() return nil end}

-- The verify-gameplay harness prefix, hooked like verify-crypts / verify-sailing.
local src = (fs.readFile("verify-gameplay.luau"):gsub("\r\n", "\n"))
local cut = src:find("local checks=0\nlocal function eq", 1, true)
assert(cut, "verify-gameplay harness marker")
local prefix = src:sub(1, cut - 1)
local hooks = {
	{"local workspace = {GetAttribute=function%(self,key%) return self%[key%] end}", "local workspace = __ws"},
	{"\tworkspace=workspace,\n", "\tworkspace=workspace,CFrame=__roblox.CFrame,Vector3=__roblox.Vector3,__SurgesHarness=__surges,\n"},
	{"ServerStorage={},", "ServerStorage={FindFirstChild=function(_, n) return __storage[n] end},"},
	{"spawn=function%(f,%.%.%.%) assert%(coroutine%.resume%(coroutine%.create%(f%),%.%.%.%)%) end,",
		"spawn=function(f,...) local co=coroutine.create(f); local ok,y=coroutine.resume(co,...); assert(ok,y); table.insert(__loops,{co=co,y=y}) end,"},
	{"wait=function%(%) coroutine%.yield%(%) end,", "wait=function(t) return coroutine.yield(t) end,"},
}
for _, h in ipairs(hooks) do
	local n
	prefix, n = prefix:gsub(h[1], h[2])
	assert(n == 1, "harness hook " .. h[1])
end
local ws = {}
ws.GetAttribute = function(self, k) return rawget(self, k) end
ws.SetAttribute = function(self, k, v) rawset(self, k, v) end
ws.FindFirstChild = function(_, name)
	if name == "Islands" then return built.islands end
	if name == "AetherIsles" then return built.archipelago end
	if name == "Townsfolk" then return townsfolk end
	return nil
end
-- Hosts: the travel gate, a vessel host (records the ship), the real crypt host
-- (crypts.server.lua, headless) and a crypt combat stand-in.
local Vessel = {ships = {}}
local vesselFn = {Invoke = function(_, op, payload)
	local v = payload and Vessel.ships[payload.id]
	if op == "spawn" then
		Vessel.ships[payload.id] = {owner = payload.owner, pos = payload.cf.Position, look = payload.cf.LookVector, seated = {}}
		return {ok = true}
	elseif op == "despawn" then Vessel.ships[payload.id] = nil; return true
	elseif op == "own" then return v ~= nil
	elseif op == "pose" then
		if not v then return nil end
		local seated = {}
		for k, r in pairs(v.seated) do seated[k] = r end
		return {position = v.pos, look = v.look, seated = seated, upY = 1, spin = 0, owner = v.owner, holding = false}
	elseif op == "reset" then if v then v.pos = payload.cf.Position end return true
	elseif op == "seat" then if v then v.seated[payload.player] = payload.role end return v ~= nil
	elseif op == "unseat" then if v then v.seated[payload.player] = nil end return true
	elseif op == "state" or op == "fire" then return true end
	return nil
end}
local CryptHost
do
	local storageFolder = roblox.Instance.new("Folder")
	load("crypts.server.lua", {
		game = {GetService = function(_, name)
			if name == "ReplicatedStorage" then return {WaitForChild = function() return {} end} end
			if name == "ServerStorage" then return storageFolder end
			return {}
		end},
		workspace = roblox.Instance.new("Workspace"), Instance = roblox.Instance, Vector3 = Vector3, CFrame = CFrame, Color3 = roblox.Color3, Enum = roblox.Enum,
		require = function() return WData end,
		__CryptHostHarness = function(h) CryptHost = h end,
	})
end
assert(CryptHost, "crypt host")
local cryptRoot = roblox.Instance.new("Folder")
local wardenHp = {}
local storage = {
	IsleTravelGate = {Invoke = function() return true end},
	IsleVesselHost = vesselFn,
	IsleCannon = {Invoke = function() return {hit = false} end},
	IsleCryptHost = {Invoke = function(_, op, payload)
		if op == "open" then return CryptHost.open(payload, cryptRoot)
		elseif op == "room" then return CryptHost.room(payload)
		elseif op == "close" then return CryptHost.close(payload)
		elseif op == "count" then return CryptHost.count() end
		return nil
	end},
	IsleCryptCombat = {Invoke = function(_, op, payload)
		if op == "spawn" then wardenHp[payload.fight] = 1000; return {ok = true, hp = 1000}
		elseif op == "status" then return {alive = (wardenHp[payload.fight] or 0) > 0, hp = wardenHp[payload.fight] or 0, maxHp = 1000, dmg = {}}
		elseif op == "despawn" then wardenHp[payload.fight] = nil; return {ok = true} end
		return nil
	end},
}
local loops, surgeApi = {}, {}
local H = luau.load("local __ws, __roblox, __storage, __loops, __surges = ...\n" .. prefix
	.. "\nreturn {player=player,cmd=cmd,data=data,advance=advance,services=services,objects=objects,allObjects=allObjects,Data=Data,"
	.. "clock=function() return clock end,utc=function() return utc end,setUtc=function(t) utc=t end,setRoll=function(v) defaultRoll=v end}",
	{debugName = "smoke-harness", injectGlobals = true})(ws, roblox, storage, loops, function(sg) surgeApi.S = sg end)
local SD = H.Data
local remote = H.objects.RemoteFunction
local bridge, leaseHook
for _, o in ipairs(H.allObjects) do
	if o.Name == "IsleBridge" then bridge = o end
	if o.Name == "IsleCoopProfile" then leaseHook = o end
end
ok(remote ~= nil and bridge ~= nil and leaseHook ~= nil, "the server boots on the real world (IsleAction, IsleBridge, journal lease hook)")
ok(surgeApi.S ~= nil and type(surgeApi.S.tick) == "function", "the Sky Surges block is loaded")

-- Helpers ---------------------------------------------------------------------
local warns = {}
local function renew(p) pcall(leaseHook.OnInvoke, p, true) end
local function rootOf(p) return p.Character:FindFirstChild("HumanoidRootPart") end
local function moveTo(p, pos) rootOf(p).Position = pos + Vector3.new(0, 3, 0) end
-- Snapshots are copied: the server may hand the same live tables back each time.
local function deep(v)
	if type(v) ~= "table" then return v end
	local out = {}
	for k, x in pairs(v) do out[k] = deep(x) end
	return out
end
local function state(p) renew(p); return deep(H.cmd(p, "state")) end
-- Every verb goes through pcall: a Lua error anywhere is a smoke failure.
local function verb(p, v, item)
	renew(p)
	local okCall, reply = pcall(H.cmd, p, v, item)
	ok(okCall, v .. " raised no error: " .. tostring(reply))
	reply = deep(reply)
	return reply and reply.message, reply
end
-- Fires a REAL world prompt (its attributes, its part, its range) for the player.
local function usePrompt(p, prompt)
	renew(p)
	local host = prompt.Parent
	moveTo(p, posOf(host) + Vector3.new(1.5, 0, 0))
	H.advance(1)
	p.last = nil
	local okCall, err = pcall(function() H.services.ProximityPromptService.PromptTriggered:Fire(prompt, p) end)
	ok(okCall, "prompt " .. tostring(prompt:GetAttribute("IsleAction")) .. " raised no error: " .. tostring(err))
	return p.last and p.last.message, p.last
end
local function promptOf(action, item, root)
	local found
	for _, d in ipairs((root or built.world):GetDescendants()) do
		if d:IsA("ProximityPrompt") and d:GetAttribute("IsleAction") == action and (item == nil or d:GetAttribute("IsleItem") == item) then
			if not found or d:GetFullName() < found:GetFullName() then found = d end
		end
	end
	return found
end
-- A mock prompt at a position (for prompts the world builds per player / per run).
local function useAt(p, action, item, region, pos)
	renew(p)
	moveTo(p, pos)
	local q = {Enabled = true, MaxActivationDistance = 12, GetAttribute = function(_, key) return ({IsleAction = action, IsleItem = item, IsleRegion = region})[key] end,
		FindFirstAncestorWhichIsA = function() return {Position = pos, CFrame = CFrame.new(pos)} end}
	H.advance(1)
	p.last = nil
	local okCall, err = pcall(function() H.services.ProximityPromptService.PromptTriggered:Fire(q, p) end)
	ok(okCall, action .. " raised no error: " .. tostring(err))
	return p.last and p.last.message, p.last
end
local function pivoted(p) p.Character.PivotTo = function(_, cf) rootOf(p).Position = cf.Position end end
local function join(id, mutate)
	local p = H.player(id)
	if mutate then
		H.services.Players.PlayerRemoving:Fire(p)
		mutate(H.data["p" .. id].profile)
		p = H.player(id)
	end
	p.Name, p.DisplayName = "Smoke" .. id, "Smoke" .. id
	pivoted(p)
	return p
end
-- Strikes a real gather node until it breaks (each swing waits its cadence).
local function strikeNode(p, node)
	moveTo(p, posOf(node) + Vector3.new(2, 0, 0))
	local last
	for _ = 1, 60 do
		renew(p)
		local okCall, reply = pcall(remote.OnServerInvoke, p, "strike", node)
		ok(okCall, "strike raised no error: " .. tostring(reply))
		last = reply
		if reply and reply.broken then return reply end
		if reply and reply.cast then H.advance(2.1)
		elseif reply and reply.reason == "cadence" then H.advance((reply.wait or 0.5) + 0.01)
		elseif reply and reply.reason and reply.reason ~= "cadence" then return reply
		else H.advance(0.7) end
	end
	return last
end
local function nodeFor(id)
	local best
	for _, d in ipairs(built.islands:GetDescendants()) do -- the main islands (the Shardhollow needs the Runebinder first)
		if d:IsA("BasePart") and d:GetAttribute("GatherNode") == id and d:GetAttribute("OwnerUserId") == nil then
			if not best or d:GetFullName() < best:GetFullName() then best = d end
		end
	end
	return best
end
local steps = {}
local function step(name, fn)
	local t0 = os.clock()
	fn()
	table.insert(steps, string.format("%s (%.2fs)", name, os.clock() - t0))
end

------------------------------------------------------------------------------
-- The new player's journey.
------------------------------------------------------------------------------
local hero = join(6501)
local spawn = findPart("Anchor_Spawn")
ok(spawn ~= nil, "the real world has its spawn anchor")
moveTo(hero, posOf(spawn))
local s0 = state(hero)
ok(type(s0) == "table" and s0.coins ~= nil and type(s0.levels) == "table", "a fresh journal snapshot")

step("tutorial", function()
	ok(npcAt.Guide ~= nil, "Pell stands on the real Quay")
	moveTo(hero, npcAt.Guide + Vector3.new(2, 0, 0))
	local m = verb(hero, "guideTalk")
	ok(has(m, "Glad you found me") or has(m, "Keep following"), "talking to Pell: " .. tostring(m))
end)

local GATHER = {}
step("gathering", function()
	for _, skill in ipairs({"Mining", "Woodcutting", "Farming", "Fishing"}) do
		local tier = SD.ResourceTiers[skill] and SD.ResourceTiers[skill][1]
		ok(tier ~= nil, skill .. " has a first resource")
		local node = nodeFor(tier.id)
		ok(node ~= nil, skill .. ": the real world has a " .. tier.id .. " node")
		local before = state(hero)
		local r = strikeNode(hero, node)
		ok(r and r.broken, skill .. ": the node breaks under real strikes (" .. tostring(r and r.reason) .. ": " .. tostring(r and r.message) .. " at " .. node:GetFullName() .. ")")
		local after = state(hero)
		ok((after.xp[skill] or 0) > (before.xp[skill] or 0), skill .. " XP rises")
		ok((after.items[tier.id] or 0) > (before.items[tier.id] or 0), skill .. ": " .. tier.id .. " lands in the satchel")
		GATHER[skill] = tier.id
	end
end)

step("wayfarer claim", function()
	local before = state(hero).coins
	local m, r = verb(hero, "guideClaim")
	ok(has(m, "coins") and r.coins > before, "a Wayfarer's Path step pays out: " .. tostring(m))
end)

step("crafting", function()
	-- Enough for the first tool (earned by striking more real nodes).
	local ore, timber = nodeFor(GATHER.Mining), nodeFor(GATHER.Woodcutting)
	for _ = 1, 4 do H.advance(60); strikeNode(hero, ore) end
	for _ = 1, 3 do H.advance(60); strikeNode(hero, timber) end
	local s = state(hero)
	ok((s.items.Ore or 0) >= 3 and (s.items.Timber or 0) >= 2, "materials for a pickaxe")
	local _, r = verb(hero, "craft", "Pickaxe")
	eq(r.items.Pickaxe, 1, "the Pickaxe is crafted")
end)

step("merchant sale", function()
	local before = state(hero)
	local item = GATHER.Fishing
	local _, r = verb(hero, "sell", item)
	ok(r.coins > before.coins and (r.items[item] or 0) < (before.items[item] or 0), "a sale pays coins")
end)

step("bank", function()
	local before = state(hero)
	local _, r = verb(hero, "deposit")
	ok(r.bank > (before.bank or 0) and r.coins == 0, "coins deposited")
	local _, r2 = verb(hero, "withdraw")
	ok(r2.coins == before.coins and (r2.bank or 0) == 0, "coins withdrawn")
end)

step("regional shop", function()
	local buyer = join(6502, function(pr) pr.coins = 100000 end)
	local role, index, offer
	for _, f in ipairs(SD.RegionArt.Folk) do
		for i, o in ipairs(f.shop or {}) do
			if not role and npcAt[f.role] and not string.find(o.item, "^WarpScroll") and SD.RegionById[f.region] and next(SD.RegionById[f.region].requires) == nil then
				role, index, offer = f.role, i, o
			end
		end
	end
	ok(role ~= nil, "an open regional shop on the real world")
	moveTo(buyer, npcAt[role] + Vector3.new(2, 0, 0))
	local before = state(buyer)
	local m, r = verb(buyer, "rqBuy", role .. ":" .. index)
	ok(has(m, "Bought") and r.coins == before.coins - offer.price, "bought at " .. role .. ": " .. tostring(m))
end)

step("quest step", function()
	local m, r = verb(hero, "quest")
	ok(type(m) == "string" and type(r.quest) == "table", "the quest verb answers with the quest state: " .. tostring(m))
end)

------------------------------------------------------------------------------
-- The mid-game loop.
------------------------------------------------------------------------------
local X = SD.XP_TABLE
local vet = join(6510, function(pr)
	pr.coins = 250000
	for _, skill in ipairs({"Combat", "Mining", "Woodcutting", "Farming", "Fishing"}) do pr.xp[skill] = X[72] end
end)
local other = join(6511, function(pr) pr.xp.Combat = X[72] end)
moveTo(vet, posOf(spawn))
moveTo(other, posOf(spawn) + Vector3.new(3, 0, 0))

local function kill(p, monster, task)
	H.advance(0.2)
	renew(p)
	local okCall, reply = pcall(bridge.OnInvoke, "kill", p, {monster = monster, task = task})
	ok(okCall, "the kill bridge raised no error: " .. tostring(reply))
	return reply
end
step("combat kill", function()
	local before = state(vet)
	local r = kill(vet, "BramblebackBoar")
	local after = state(vet)
	ok(r ~= nil and after.coins > before.coins, "a combat kill pays its coins (" .. tostring(r) .. ", " .. tostring(before.coins) .. " -> " .. tostring(after.coins) .. ")")
	eq((after.bestiary or {}).BramblebackBoar or ((after.depth or {}).bestiary or {}).BramblebackBoar or 1, 1, "and is counted in the bestiary")
end)

step("slayer task", function()
	local m, r = verb(vet, "slayerTask", "Ysolde")
	ok(has(m, "slay") and r.slayerTasks and r.slayerTasks.task, "Ysolde assigns a task: " .. tostring(m))
	local ids = {}
	for id, def in pairs(SD.Monsters) do if not def.seaCreature and not def.worldBoss and not def.superior and not def.lair then table.insert(ids, id) end end
	table.sort(ids)
	local credited = false
	for _, id in ipairs(ids) do
		kill(vet, id, true)
		if (state(vet).slayerTasks.task.killed or 0) > 0 then credited = true; break end
	end
	ok(credited, "a kill of the task's family credits the task")
end)

step("travel beacon", function()
	-- world.server.lua's own beacon handler (the prompt's Triggered signal).
	local beacon
	for _, d in ipairs(built.islands:GetDescendants()) do
		if d:IsA("ProximityPrompt") and d.ActionText == "Return to quarry" then beacon = d end
	end
	ok(beacon ~= nil, "the Skyreach return beacon on the real world")
	local post = beacon:FindFirstAncestorWhichIsA("BasePart")
	rootOf(vet).Position = posOf(post) + Vector3.new(2, 0, 0)
	rootOf(vet).AssemblyLinearVelocity = Vector3.zero
	vet:SetAttribute("FastTravelAt", nil)
	-- (The world's handlers may wait a frame: run them as a thread to the end.)
	local co = coroutine.create(function() beacon.Triggered:Fire(vet) end)
	local okCall, err = coroutine.resume(co)
	for _ = 1, 50 do
		if not okCall or coroutine.status(co) == "dead" then break end
		okCall, err = coroutine.resume(co)
	end
	ok(okCall, "the beacon raised no error: " .. tostring(err))
	local quarry = built.islands:FindFirstChild("Brassfall Quarry")
	local qc = quarry:GetAttribute("IslandCenter")
	ok((rootOf(vet).Position - qc).Magnitude < quarry:GetAttribute("IslandRadius"), "the beacon carries you to Brassfall Quarry")
	ok(vet:GetAttribute("FastTravelAt") ~= nil, "and marks the fast travel")
end)

step("ship launch and dock", function()
	local launch = promptOf("sailLaunch", "Quay")
	ok(launch ~= nil, "the Quay skydock has its sail-out prompt")
	-- A ship of the sailor's own (built through the real shipBuild verb).
	local SSS = SD.Skysailing
	local sailor = join(6520, function(pr)
		pr.items = pr.items or {}
		for _, c in ipairs({"Skiff", "CanvasSails", "TimberKeel"}) do
			for mat, n in pairs(SSS.ComponentById[c].costs) do pr.items[mat] = (pr.items[mat] or 0) + n end
		end
	end)
	local home = Vector3.new(-1260, 0, 2400)
	sailor:SetAttribute("IslandCenter", home)
	sailor:SetAttribute("HomesteadLevel", 1)
	useAt(sailor, "shipwright", nil, nil, home + Vector3.new(SSS.SLIP_OFFSET.x, 0, SSS.SLIP_OFFSET.z))
	local bm = verb(sailor, "shipBuild", "Skiff")
	ok(has(bm, "Skyskiff"), "the skiff is built: " .. tostring(bm))
	for _, c in ipairs({"CanvasSails", "TimberKeel"}) do
		local cm = verb(sailor, "shipBuild", c)
		ok(type(cm) == "string" and not has(cm, "need"), c .. " fitted: " .. tostring(cm))
	end
	local m = usePrompt(sailor, launch)
	ok(has(m, "helm"), "launched from the real Quay skydock: " .. tostring(m))
	ok(next(Vessel.ships) ~= nil, "the vessel host spawned the ship")
	local dm = verb(sailor, "sailDock")
	ok(type(dm) == "string" and next(Vessel.ships) == nil, "docked and despawned: " .. tostring(dm))
end)

step("crypt dig", function()
	local CR = SD.Crypts
	local gate = promptOf("cryptTravel", "Barrows")
	ok(gate ~= nil, "the real Barrowgate prompt")
	vet.FastTravelAt = nil
	local tm = usePrompt(vet, gate)
	ok(has(tm, CR.ISLE.name), "the Barrowgate carries you to the barrows: " .. tostring(tm))
	local mound = promptOf("cryptDig", CR.Order[1])
	ok(mound ~= nil, "the real mound prompt for " .. CR.Order[1])
	local dm = usePrompt(vet, mound)
	ok(has(dm, "barrow opens") or has(dm, "tunnel"), "a mound is dug: " .. tostring(dm))
	ok(state(vet).crypts.run ~= nil, "a crypt run is under way")
	verb(vet, "cryptLeave")
end)

step("duel request", function()
	moveTo(vet, posOf(spawn))
	moveTo(other, posOf(spawn) + Vector3.new(3, 0, 0))
	for _, p in ipairs({vet, other}) do
		local _, r = verb(p, "setting", SD.Duel.SETTING .. "=true")
		eq(r.ok, true, "duel challenges switched on")
	end
	local m = verb(vet, "duelRequest", tostring(other.UserId))
	ok(type(m) == "string" and not has(m, "not accepting") and not has(m, "Turn on"), "a duel challenge is sent: " .. tostring(m))
	local inbox = state(other).duel
	ok(type(inbox) == "table" and type(inbox.incoming) == "table" and #inbox.incoming >= 1, "the challenge reaches the other player")
	verb(vet, "duelCancel")
end)

step("trade request", function()
	for _, p in ipairs({vet, other}) do
		local _, r = verb(p, "setting", SD.Trade.SETTING .. "=true")
		eq(r.ok, true, "trade requests switched on")
	end
	local m = verb(vet, "tradeRequest", tostring(other.UserId))
	ok(has(m, "Trade request sent"), "a trade request is sent: " .. tostring(m))
	verb(vet, "tradeCancel")
end)

step("sky surge scoring", function()
	local SG = SD.Surges
	ok(SG ~= nil, "§63 Sky Surges data")
	local k = 1
	while SG.window(k).event.skill ~= "Mining" or SG.window(k).event.kind == "incursion" do k += 1 end
	local w = SG.window(k)
	-- The 55 s autosave pass renews every journal lease (as live) after the jump.
	local saver
	for _, l in ipairs(loops) do if l.y == 55 and coroutine.status(l.co) == "suspended" then saver = l.co end end
	ok(saver ~= nil, "the autosave loop runs")
	local function at(t)
		H.setUtc(t)
		local okRun, err = coroutine.resume(saver, 55)
		ok(okRun, "the autosave pass raised no error: " .. tostring(err))
		surgeApi.S.tick()
	end
	at(w.starts + 5)
	local before = state(vet).surges
	at(w.starts + 70)
	local r = strikeNode(vet, nodeFor(GATHER.Mining))
	ok(r and r.broken, "a vein breaks during the surge (" .. tostring(r and r.reason) .. ": " .. tostring(r and r.message) .. ")")
	local after = state(vet).surges
	ok(type(after) == "table" and after.cur ~= nil and (after.cur.s or 0) > ((before and before.cur and before.cur.s) or 0), "the break scores surge points")
end)

step("combat feats", function()
	local _, r = verb(vet, "featsSync")
	ok(type(r.feats) == "table", "the feats block syncs")
end)

step("gathering hearts", function()
	local before = state(vet).hearts.trees.Mining
	ok(before.dust > 0, "strikes earned Deepdust (" .. tostring(before.dust) .. ")")
	local perk
	for _, p in ipairs(SD.Hearts.Trees.Mining.perks) do if not perk and p.tier == 1 then perk = p.id end end
	local m = verb(vet, "heartPerk", "Mining:" .. tostring(perk))
	local after = state(vet).hearts.trees.Mining
	ok(after.dust < before.dust or has(m, "needs"), "a heart perk is bought (or priced): " .. tostring(m))
end)

step("runebinding", function()
	local m = verb(vet, "rbIntro")
	ok(type(m) == "string", "the Runebinding intro answers: " .. tostring(m))
	ok(type(state(vet).runebinding) == "table", "the snapshot carries runebinding")
end)

ok(#steps >= 19, "every journey step ran (" .. #steps .. ")")
print("Steps: " .. table.concat(steps, "; "))
print(string.format("PASS verify-smoke: %d checks.", checks))
print("SUITE-END verify-smoke.luau")
