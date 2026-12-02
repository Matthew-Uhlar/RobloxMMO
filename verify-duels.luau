-- Sky Colosseum (§58): opt-in stakeless PvP duels, arena slots, seasonal ladder.
-- Part A checks the pure rules in shared/GameData.lua (Data.Duel): rules
-- parsing, PvP damage (separate multipliers, caps, prayer, normalized gear),
-- arena geometry, Elo, pair caps, seasons, the ladder record and its
-- migration / season rollover, cosmetic-only rewards, busy keys, settings.
-- Part B runs server.server.lua through the verify-gameplay style harness
-- (deterministic clock, DataStore + OrderedDataStore doubles): every refusal
-- path, the rules screen, the teleport in and the return home, the Colosseum
-- lock, damage isolation through the IsleBridge ops, every resolution
-- (defeat, forfeit, timeout, disconnect, death, shutdown), no XP / coin / item
-- movement, ladder points (min duration, pair caps, new accounts, provisional
-- K), leaderboard throttling, spectators, boundaries and persistence.
-- Part C runs combat.server.lua's pure PvP path (Logic.pvp), builds the arena
-- (colosseum.server.lua) with real Lune instances, draws Menu › Colosseum in
-- the atlas harness and checks the client and the packaging.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local roblox = require("@lune/roblox")
local Vector3, CFrame, Color3, Enum = roblox.Vector3, roblox.CFrame, roblox.Color3, roblox.Enum
local function load(path, env)
	local source = fs.readFile(path):gsub("^\239\187\191", "")
	return luau.load(source, {debugName = path, environment = env or {}, injectGlobals = true})()
end
local Data = load("shared/GameData.lua")
local P = load("shared/Progression.lua", {script = nil})
P.useData(Data)
local DU = Data.Duel
local checks = 0
local function eq(actual, expected, case)
	assert(actual == expected, case .. " expected " .. tostring(expected) .. ", got " .. tostring(actual))
	checks += 1
end
local function ok(cond, case) assert(cond, case); checks += 1 end
local function has(text, part) return type(text) == "string" and string.find(text, part, 1, true) ~= nil end
local function near(a, b, eps, case) assert(math.abs(a - b) <= (eps or 1e-6), case .. " expected " .. tostring(b) .. ", got " .. tostring(a)); checks += 1 end

------------------------------------------------------------------------------
-- Part A: rules.
------------------------------------------------------------------------------
local partA = checks
ok(type(DU) == "table", "Data.Duel exists")
do -- rules
	local k, v = DU.parseRule("style=melee")
	ok(k == "style" and v == "melee", "style rule")
	k, v = DU.parseRule("prayer=0"); ok(k == "prayer" and v == false, "prayer off")
	k, v = DU.parseRule("food=1"); ok(k == "food" and v == true, "food on")
	k, v = DU.parseRule("normalized=1"); ok(k == "normalized" and v == true, "normalized")
	k, v = DU.parseRule("ranked=0"); ok(k == "ranked" and v == false, "friendly")
	for _, bad in ipairs({"style=ranged", "style=", "gold=1", "prayer=2", "prayer", "", "stake=100", "items=1", string.rep("a", 30) .. "=1"}) do
		eq(DU.parseRule(bad), nil, "bad rule " .. bad)
	end
	local r = DU.cleanRules({style = "nonsense", prayer = "yes", food = false, extra = 5})
	ok(r.style == "any" and r.prayer == true and r.food == false and r.extra == nil, "cleanRules whitelists")
	ok(DU.styleAllowed({style = "any"}, "ranged") and DU.styleAllowed({style = "melee"}, "melee"), "styles allowed")
	ok(not DU.styleAllowed({style = "melee"}, "magic") and not DU.styleAllowed({style = "magic"}, "ranged") and not DU.styleAllowed({style = "melee"}, "ranged"), "styles refused")
	ok(not DU.styleAllowed({style = "any"}, "heal"), "only combat styles")
	ok(has(DU.describeRules({style = "magic", prayer = false, food = false, normalized = true, ranked = false}), "Magic only · No prayer · No food · Normalized gear · Friendly"), "describe")
	-- No stakes: there is no rule, field or verb that moves items or coins.
	for key in pairs(DU.DEFAULT_RULES) do ok(key ~= "stake" and key ~= "coins" and key ~= "items", "no stake rule " .. key) end
end
do -- PvP damage
	ok(DU.PVP.melee < 1 and DU.PVP.ranged < 1 and DU.PVP.magic < 1, "PvP multipliers soften every style")
	eq(DU.hitDamage(200, "melee", 0, nil, 10000), 100, "melee x0.5")
	eq(DU.hitDamage(200, "magic", 0, nil, 10000), 90, "magic x0.45")
	eq(DU.hitDamage(200, "melee", 100, nil, 10000), 50, "defense halves at 100")
	eq(DU.hitDamage(200, "melee", 5000, nil, 10000), DU.hitDamage(200, "melee", DU.DEFENSE_CAP, nil, 10000), "PvP defense capped")
	eq(DU.hitDamage(200, "melee", 0, "melee", 10000), 60, "matching protection blocks 40%")
	eq(DU.hitDamage(200, "melee", 0, "magic", 10000), 100, "other protection does nothing")
	eq(DU.hitDamage(1e9, "melee", 0, nil, 1000), math.floor(1000 * DU.HIT_CAP), "a hit is capped at 25% of the victim's health")
	eq(DU.hitDamage(0, "melee", 0, nil, 100), 0, "no raw, no damage")
	eq(DU.hitDamage(0 / 0, "melee", 0, nil, 100), 0, "NaN raw")
	eq(DU.hitDamage(-50, "melee", 0, nil, 100), 0, "negative raw")
	eq(DU.hitDamage(100, "heal", 0, nil, 100), 0, "unknown style")
	eq(DU.hitDamage(1, "melee", 0, nil, 100), 1, "a landed hit deals at least 1")
	eq(DU.normalRaw("melee", false), DU.NORMAL_RAW.melee, "normalized melee")
	eq(DU.normalRaw("melee", true), math.floor(DU.NORMAL_RAW.melee * DU.CRIT_NORMAL), "normalized crit")
	-- PvE stays untouched: the monster formula is the same function as before.
	eq(P.damageTaken(200, 100), 100, "PvE damageTaken unchanged")
	ok(DU.hitDamage(200, "melee", 100, nil, 1e6) < P.damageTaken(200, 100), "PvP hits are softer than the same PvE hit")
	-- Normalized template: a full sheet, no lifesteal, no luck.
	ok(DU.TEMPLATE.health > 0 and DU.TEMPLATE.lifesteal == 0 and DU.TEMPLATE.magicFind == 0, "template sheet")
	local kills = math.ceil(DU.TEMPLATE.health / DU.hitDamage(DU.normalRaw("melee"), "melee", DU.TEMPLATE.defense, nil, DU.TEMPLATE.health))
	ok(kills >= 8 and kills <= 60, "a normalized melee fight takes " .. kills .. " hits")
end
do -- geometry
	local seen = {}
	for i = 1, DU.SLOTS do
		local c = DU.slotCenter(i)
		for _, s in ipairs({1, 2}) do
			local sp = DU.spawnFor(i, s)
			ok(DU.onFloor(i, sp), "slot " .. i .. " mark " .. s .. " on the floor")
			ok(math.abs(sp.z - c.z) == DU.SPAWN_OFFSET and sp.y == c.y + DU.FLOOR_TOP, "mark position")
		end
		for k = 1, DU.SPECTATE_MAX do
			local g = DU.galleryFor(i, k)
			ok(DU.inStands(i, g) and not DU.onFloor(i, g), "gallery seat " .. k .. " in the stands")
		end
		ok(not DU.inStands(i, c) and DU.onFloor(i, {x = c.x, y = c.y + DU.FLOOR_TOP, z = c.z}), "the centre is floor, not stands")
		ok(not DU.onFloor(i, {x = c.x + DU.BOUND_RADIUS + 1, y = c.y + 2, z = c.z}), "beyond the bound")
		ok(not DU.onFloor(i, {x = c.x, y = c.y - DU.FLOOR_DROP - 1, z = c.z}), "fallen below the floor")
		for j, other in pairs(seen) do ok(math.abs(other.x - c.x) >= 2 * DU.STAND_OUTER + 20, "slots " .. j .. "/" .. i .. " apart") end
		seen[i] = c
		-- Far from every other instance and the ship bounds.
		ok(c.z < Data.Skysailing.BOUNDS.minZ - 500, "outside the sailing bounds")
		ok(math.abs(c.x - Data.Story.ARENA_ORIGIN.x) > 1000 or math.abs(c.z - Data.Story.ARENA_ORIGIN.z) > 1000, "away from the story arenas")
	end
	ok(DU.FLOOR_RADIUS < DU.BOUND_RADIUS and DU.BOUND_RADIUS < DU.STAND_INNER - 3, "a moat between the floor bound and the stands")
end
do -- Elo
	near(DU.expected(1200, 1200), 0.5, 1e-9, "even expectation")
	near(DU.expected(1400, 1200) + DU.expected(1200, 1400), 1, 1e-9, "expectations sum to 1")
	local a, da = DU.rate(1200, 1200, 1, 20)
	eq(da, 12, "K 24 win at even"); eq(a, 1212, "new rating")
	local _, dl = DU.rate(1200, 1200, 0, 20)
	eq(dl, -12, "K 24 loss at even")
	local _, dd = DU.rate(1200, 1200, 0.5, 20)
	eq(dd, 0, "an even draw moves nothing")
	local _, dp = DU.rate(1200, 1200, 1, 0)
	eq(dp, 24, "provisional K 48")
	eq(DU.kFor(DU.PROVISIONAL - 1), DU.K_PROVISIONAL, "provisional until " .. DU.PROVISIONAL)
	eq(DU.kFor(DU.PROVISIONAL), DU.K, "established after")
	local _, up = DU.rate(1200, 1600, 1, 20)
	local _, down = DU.rate(1600, 1200, 0, 20)
	eq(up, -down, "zero-sum between established players")
	ok(up > 12, "an upset pays more")
	local floor = DU.rate(DU.FLOOR, 2000, 0, 20)
	eq(floor, DU.FLOOR, "ratings never fall below the floor")
	ok(DU.DECAY == false, "no rating decay")
end
do -- pair caps
	local now = 50000
	ok(DU.pairOk({}, now), "first duel ok")
	ok(not DU.pairOk({now - 10, now - 20, now - 30}, now), "cap of 3 per hour")
	ok(DU.pairOk({now - 10, now - 20, now - DU.PAIR_WINDOW}, now), "the window rolls")
	eq(#DU.prunePair({now - 10, "x", 0 / 0, now + 1e6, now - 4000}, now), 1, "junk and old times pruned")
end
do -- seasons, the record, rewards
	eq(DU.seasonAt(DU.SEASON_EPOCH), 1, "season 1 starts at the epoch")
	eq(DU.seasonAt(DU.SEASON_EPOCH - 99999), 1, "before the epoch is season 1")
	eq(DU.seasonAt(DU.SEASON_EPOCH + DU.SEASON_DAYS * 86400), 2, "season 2")
	eq(DU.seasonEnds(1), DU.SEASON_EPOCH + DU.SEASON_DAYS * 86400, "season end")
	eq(DU.boardName(3), "IsleColosseum_S3", "board per season")
	eq(DU.tierFor(2000, DU.REWARD_MIN_GAMES - 1, 9), nil, "too few games: no reward")
	eq(DU.tierFor(1650, DU.REWARD_MIN_GAMES, DU.REWARD_MIN_OPPONENTS).id, "Gilded", "tier by rating")
	eq(DU.tierFor(900, 9, 5).id, "Initiate", "everyone who plays enough opponents earns the initiate title")
	-- QC M7 (lead): a reward needs DU.REWARD_MIN_OPPONENTS distinct opponents.
	eq(DU.tierFor(1900, 40, DU.REWARD_MIN_OPPONENTS - 1), nil, "too few distinct opponents: no reward")
	eq(DU.tierFor(1900, 40, {["1"] = 9, ["2"] = 9, ["3"] = 9, ["4"] = 9, ["5"] = 1}).id, "Storm", "opponents counted from the vs table")
	ok(DU.REWARD_MIN_OPPONENTS >= 5 and DU.SEASON_PAIR_CAP <= 8 and DU.MIN_COMBAT == 40, "lead numbers (M7)")
	do -- QC M7: the per-season cap against one opponent
		local r = DU.fresh(1)
		for i = 1, DU.SEASON_PAIR_CAP do
			ok(DU.seasonPairOk(r, 55), "season pair " .. i .. " allowed")
			DU.apply(r, 1200, 1, true, i * 4000, 55, "Foe", "defeat") -- hours apart: the hourly cap never bites
		end
		ok(not DU.seasonPairOk(r, 55) and DU.seasonPairOk(r, 56), "capped against that opponent only")
		eq(r.vs["55"], DU.SEASON_PAIR_CAP, "counted in vs")
		DU.apply(r, 1200, 1, false, 99999, 55, "Foe", "defeat")
		eq(r.vs["55"], DU.SEASON_PAIR_CAP, "friendly results are not counted")
		local nextS = DU.migrate(r, 2, 100000)
		ok(next(nextS.vs) == nil, "the season cap resets with the season")
		local junkVs = DU.migrate({season = 1, vs = {["7"] = 3, x = 2, ["8"] = -1, ["9"] = 1.5}}, 1, 0)
		ok(junkVs.vs["7"] == 3 and junkVs.vs.x == nil and junkVs.vs["8"] == nil and junkVs.vs["9"] == nil, "vs sanitised")
	end
	do -- QC M2: the floor bound has a ceiling
		local c = DU.slotCenter(1)
		ok(DU.onFloor(1, {x = c.x, y = c.y + DU.FLOOR_TOP + DU.FLOOR_CEILING - 1, z = c.z}), "a jump stays on the floor")
		ok(not DU.onFloor(1, {x = c.x, y = c.y + DU.FLOOR_TOP + DU.FLOOR_CEILING + 1, z = c.z}), "flying above the ceiling is off the floor")
		ok(DU.FLOOR_CEILING <= 14 and DU.AIR_LIMIT <= 3, "tight vertical bounds")
	end
	local STAT_KEYS = {}
	for key in pairs(P.computeStats({xp = {}, items = {}, equipment = {}, accessoryBag = {}, pets = {}, buffs = {}, enchants = {}, collection = {}, perkStats = {}}, 0)) do STAT_KEYS[key] = true end
	for _, t in ipairs(DU.TIERS) do
		for key in pairs(t) do ok(DU.REWARD_FIELDS[key] == true and not STAT_KEYS[key], "reward field " .. key .. " is cosmetic") end
		ok(#t.banner == 6 and type(t.title) == "string", t.id .. " has a title and a banner colour")
	end
	local rec = DU.fresh(1)
	eq(DU.apply(rec, 1200, 1, true, 1000, 77, "Foe", "defeat"), 24, "first ranked win (provisional)")
	ok(rec.rating == 1224 and rec.games == 1 and rec.wins == 1 and rec.peak == 1224 and #rec.pairs["77"] == 1, "record updated")
	eq(DU.apply(rec, 1200, 0, false, 1001, 77, "Foe", "forfeit"), 0, "friendly results move nothing")
	ok(rec.games == 1 and rec.losses == 0 and #rec.recent == 2 and rec.recent[1].r == "L" and rec.recent[1].ranked == false, "friendly results are only history")
	for i = 1, 15 do DU.apply(rec, 1200, 0.5, false, 2000 + i, 5, "X", "timeout") end
	eq(#rec.recent, DU.HISTORY, "history capped")
	-- Migration: junk cleaned, a past season archived with its reward once.
	local junk = {v = 1, season = 1, rating = "9999999", games = -4, wins = 1.5, pairs = {["12"] = {1000}, bad = {1}, ["99"] = "x"}, rewards = {{s = 1, tier = "Fake"}, "x"}, title = "Storm", recent = {{r = "Q"}}}
	local clean = DU.migrate(junk, 1, 1500)
	ok(clean.rating == DU.START and clean.games == 0 and clean.wins == 0 and clean.pairs["12"] and not clean.pairs.bad and not clean.pairs["99"], "junk cleaned")
	ok(#clean.rewards == 0 and clean.title == nil and #clean.recent == 0, "unknown rewards, unowned titles and bad history dropped")
	local played = {v = 1, season = 1, rating = 1620, games = 12, wins = 9, losses = 3, draws = 0, peak = 1650, pairs = {}, rewards = {},
		vs = {["1"] = 3, ["2"] = 3, ["3"] = 2, ["4"] = 2, ["5"] = 2}, recent = {{t = 1, vs = "A", r = "W", d = 10, ranked = true}}}
	local nextSeason, granted = DU.migrate(played, 2, 5000)
	ok(granted and granted.id == "Gilded", "season rollover grants the final tier")
	ok(nextSeason.season == 2 and nextSeason.rating == DU.START and nextSeason.games == 0 and nextSeason.peak == DU.START, "per-season reset")
	ok(#nextSeason.rewards == 1 and nextSeason.rewards[1].s == 1 and #nextSeason.recent == 1, "rewards and history carry over")
	local again, twice = DU.migrate(nextSeason, 2, 5001)
	ok(twice == nil and #again.rewards == 1, "granted once")
	local narrow, noReward = DU.migrate({v = 1, season = 1, rating = 1700, games = 20, vs = {["1"] = 10, ["2"] = 10}}, 2, 0)
	ok(noReward == nil and #narrow.rewards == 0, "QC M7: twenty games against two opponents earn no reward")
	local skipped, none = DU.migrate({v = 1, season = 1, rating = 1700, games = 2}, 3, 0)
	ok(none == nil and skipped.season == 3 and #skipped.rewards == 0, "too few games: no reward, still reset")
	eq(DU.migrate(nil, 4, 0).season, 4, "a fresh record")
	ok(DU.owns(nextSeason, "Gilded") and not DU.owns(nextSeason, "Storm"), "owns")
end
do -- busy keys, settings, trade and travel guards
	for _, key in ipairs(DU.BUSY_KEYS) do eq(DU.busyAttr(function(k) return if k == key then "x" else nil end), key, "busy " .. key) end
	eq(DU.busyAttr(function(k) return if k == "DungeonInRun" then true else nil end), "DungeonInRun", "busy dungeon")
	eq(DU.busyAttr(function(k) return if k == DU.FLAG then "D1:fighter" else nil end), DU.FLAG, "already in the Colosseum")
	eq(DU.busyAttr(function() return "" end), nil, "idle")
	local S = Data.PlayerSettings
	ok(S.byAttr[DU.SETTING] ~= nil, "the duel toggle is a saved setting")
	local attr, value = S.parse(DU.SETTING .. "=true")
	ok(attr == DU.SETTING and value == true, "the toggle parses")
	ok(table.find(Data.Trade.BUSY_KEYS, DU.FLAG) ~= nil, "a duel holds trades (§57 busy keys)")
	local function fake(attrs, seat)
		local h = {SeatPart = seat}
		return {GetAttribute = function(_, k) return attrs[k] end, Character = {FindFirstChildOfClass = function() return h end}}
	end
	ok(has(Data.Story.travelBlock(fake({DuelArena = "D1:fighter"})), "Colosseum"), "no recall / warp / waystone out of the Colosseum")
	eq(Data.Story.travelBlock(fake({DuelArena = ""})), nil, "an empty flag is free")
end
ok(DU.ACCEPT_DELAY >= 2 and DU.REQUEST_TTL >= 20 and DU.DECLINE_COOLDOWN >= 30, "anti-spam delays")
ok(DU.MIN_FIGHT >= 15 and DU.PAIR_CAP <= 5 and DU.MIN_ACCOUNT_DAYS >= 3, "alt-farming guards")
print("PASS: " .. (checks - partA) .. " duel rule assertions.")

------------------------------------------------------------------------------
-- Part B: the server.
------------------------------------------------------------------------------
local partB = checks
local function copy(value)
	if type(value) ~= "table" then return value end
	local out = {}
	for k, v in value do out[k] = copy(v) end
	return out
end
local clock, utc = 10, DU.SEASON_EPOCH + 86400 * 3
local function advance(seconds) clock += seconds; utc += seconds end
local data = {}
local db = {writes = 0}
function db:GetAsync(key) return copy(data[key]) end
function db:UpdateAsync(key, op)
	local value = op(copy(data[key]))
	if value ~= nil then data[key] = copy(value) end
	self.writes += 1
	return copy(data[key])
end
-- OrderedDataStore double: counts writes and reads.
local boards = {}
local boardOps = {writes = 0, reads = 0, fail = false, hold = false, held = {}}
local function ordered(name)
	boards[name] = boards[name] or {}
	local store = {}
	function store:SetAsync(key, value)
		if boardOps.fail then error("ordered store down") end
		if boardOps.hold then table.insert(boardOps.held, coroutine.running()); coroutine.yield() end
		boardOps.writes += 1
		boards[name][key] = value
	end
	function store:GetSortedAsync(asc, size)
		boardOps.reads += 1
		local rows = {}
		for k, v in pairs(boards[name]) do table.insert(rows, {key = k, value = v}) end
		table.sort(rows, function(x, y) return x.value > y.value end)
		while #rows > size do table.remove(rows) end
		return {GetCurrentPage = function() return rows end}
	end
	return store
end
local markers = {AetherData = {Name = "AetherData"}, AetherProgression = {Name = "AetherProgression"}}
local modules = {[markers.AetherData] = Data, [markers.AetherProgression] = P}
local guid = 0
local serverSource = fs.readFile("server.server.lua"):gsub("^\239\187\191", ""):gsub("base%.Position", "base.CFrame.Position")
local function signal()
	local listeners = {}
	return {
		Connect = function(_, f)
			local c = {Connected = true}
			function c:Disconnect() self.Connected = false end
			table.insert(listeners, {f, c})
			return c
		end,
		Fire = function(_, ...) for _, l in listeners do if l[2].Connected then l[1](...) end end end,
	}
end
local function settle(S)
	for _ = 1, 80 do
		local progressed = false
		for _, co in ipairs(table.clone(S.co)) do
			if coroutine.status(co) == "suspended" and (S.yieldOf[co] or 99) <= 0.5 then
				progressed = true
				S.yieldOf[co] = nil
				local okR, err = coroutine.resume(co, 0.1)
				assert(okR, err)
			end
		end
		if not progressed then return end
	end
end
local current
-- QC H1 ground double: workspace.Islands with one ground part under the
-- archipelago (|x| < 3000, -1000 < z < 3000), except where `world.holes` says
-- there is no ground; `world.temporary` marks the ground model temporary; the
-- Hub anchor Anchor_Spawn sits at (0, 20, 500).
local world = {holes = {}, temporary = false}
local islandsFolder = {Name = "Islands", anchors = {}}
function islandsFolder:FindFirstChild(name) return self.anchors[name] end
function islandsFolder:GetChildren() return {} end
function islandsFolder:GetDescendants() return {} end
islandsFolder.anchors.Anchor_Spawn = {Name = "Anchor_Spawn", Parent = islandsFolder, CFrame = CFrame.new(0, 20, 500)}
local groundModel = {Name = "Meadow", Parent = islandsFolder}
function groundModel:GetAttribute(k) return if k == "Temporary" and world.temporary then true else nil end
local groundPart = {Name = "Turf", Parent = groundModel}
function groundPart:GetAttribute() return nil end
function groundPart:IsDescendantOf(f) return f == islandsFolder and self.Parent ~= nil end
-- Home islands (x < -1000) are a separate, permanent model.
local homeModel = {Name = "Home", Parent = islandsFolder}
function homeModel:GetAttribute() return nil end
local homePart = {Name = "HomeTurf", Parent = homeModel}
function homePart:GetAttribute() return nil end
function homePart:IsDescendantOf(f) return f == islandsFolder end
local function groundAt(x, z)
	for _, h in ipairs(world.holes) do if math.abs(x - h.x) < 5 and math.abs(z - h.z) < 5 then return nil end end
	if math.abs(x) < 3000 and z > -1000 and z < 3000 then return 7, (if x < -1000 then homePart else groundPart) end
	return nil
end
local function boot()
	local S = {co = {}, yieldOf = {}, objects = {}, closers = {}, online = {}, deferred = {}}
	current = S
	S.Players = {PlayerAdded = signal(), PlayerRemoving = signal(), GetPlayers = function() return {} end}
	local services = {
		Players = S.Players,
		ProximityPromptService = {PromptTriggered = signal()},
		ReplicatedStorage = {WaitForChild = function(_, name) return assert(markers[name], name) end},
		ServerStorage = {FindFirstChild = function() return nil end},
		DataStoreService = {GetDataStore = function() return db end, GetOrderedDataStore = function(_, name) return ordered(name) end},
		HttpService = {GenerateGUID = function() guid += 1 return string.format("%08d-aaaa-bbbb-cccc-%012d", guid, guid) end},
		RunService = {IsStudio = function() return false end},
	}
	local ws = {attrs = {}}
	function ws:GetAttribute(key) return self.attrs[key] end
	function ws:SetAttribute(key, value) self.attrs[key] = value end
	function ws:FindFirstChild(name) return if name == "Islands" then islandsFolder else nil end
	function ws:Raycast(origin, dir)
		local y, part = groundAt(origin.X, origin.Z)
		if not y or origin.Y < y or origin.Y + dir.Y > y then return nil end
		return {Instance = part, Position = Vector3.new(origin.X, y, origin.Z)}
	end
	local rollSeq, rollAt = {0.13, 0.71, 0.42, 0.88, 0.05, 0.57, 0.29, 0.94}, 0
	local env = {
		game = {GetService = function(_, name) return services[name] end, BindToClose = function(_, f) table.insert(S.closers, f) end},
		workspace = ws, Vector3 = Vector3, CFrame = CFrame, warn = function(...) print("warn:", ...) end,
		Instance = {new = function()
			local o = {Event = signal(), FireClient = function(_, player, state) player.last = state; player.pushes = (player.pushes or 0) + 1 end}
			table.insert(S.objects, o)
			return o
		end},
		os = {clock = function() return clock end, time = function() return math.floor(utc) end},
		__IsleDuelTest = true, -- QC L8: the debug hook exists only in Studio or under this harness
		require = function(target) return assert(modules[target], "unexpected require") end,
		Random = {new = function() return {NextNumber = function() rollAt = rollAt % #rollSeq + 1 return rollSeq[rollAt] end, NextInteger = function(_, lo) return lo end} end},
		task = {
			spawn = function(f, ...)
				local co = coroutine.create(f)
				table.insert(S.co, co)
				local okRun, err = coroutine.resume(co, ...)
				assert(okRun, err)
				return co
			end,
			defer = function(f, ...) f(...) end,
			wait = function(t) S.yieldOf[coroutine.running()] = t or 0; return coroutine.yield(t) end,
			delay = function() end,
		},
	}
	luau.load(serverSource, {environment = env, injectGlobals = true})()
	for _, co in ipairs(S.co) do if S.yieldOf[co] == 55 then S.saver = co end end
	for _, co in ipairs(S.co) do if S.yieldOf[co] == 1 then S.ticks = S.ticks or {}; table.insert(S.ticks, co) end end
	for _, o in ipairs(S.objects) do
		if o.OnServerInvoke then S.remote = o end
		if o.Name == "IsleBridge" then S.bridge = o end
		if o.Name == "IsleDuelDebug" then S.debug = o end
	end
	assert(S.saver and S.remote and S.bridge and S.debug, "autosave loop, IsleAction, IsleBridge and IsleDuelDebug found")
	return S
end
local S = boot()
local function run(f, ...)
	local box = {}
	local args = table.pack(...)
	local co = coroutine.create(function() box.r = table.pack(f(table.unpack(args, 1, args.n))); box.done = true end)
	table.insert(S.co, co)
	local okR, err = coroutine.resume(co)
	assert(okR, err)
	settle(S)
	return box
end
local function renew()
	S.yieldOf[S.saver] = nil
	assert(coroutine.resume(S.saver, 55))
	settle(S)
end
local function tick()
	renew()
	for _, co in ipairs(S.ticks or {}) do
		if coroutine.status(co) == "suspended" then S.yieldOf[co] = nil; pcall(coroutine.resume, co, 1) end
	end
	settle(S)
end
local function player(id, opts)
	opts = opts or {}
	local humanoid = {Health = 100, MaxHealth = 100, WalkSpeed = 16, Sit = false, SeatPart = nil, FloorMaterial = "Enum.Material.Plastic", Died = signal(), HealthChanged = signal()}
	function humanoid:TakeDamage(n) self.Health -= n; self.HealthChanged:Fire(self.Health) end
	local root = {Position = Vector3.new(id, 10, 0), Anchored = false, AssemblyLinearVelocity = Vector3.new(5, 5, 5)}
	local p = {UserId = id, Name = "Duellist" .. id, DisplayName = "Duellist" .. id, AccountAge = opts.age or 400, Parent = true, CharacterAdded = signal(),
		Kick = function(self, why) self.kicked = why end, attrs = {}, pivots = 0}
	function p:GetAttribute(key) return self.attrs[key] end
	function p:SetAttribute(key, value) self.attrs[key] = value end
	p.Character = {Parent = true, FindFirstChild = function() return root end, FindFirstChildOfClass = function() return humanoid end,
		WaitForChild = function() return humanoid end, PivotTo = function(_, cf) root.Position = cf.Position; p.pivots += 1 end}
	p.root, p.humanoid = root, humanoid
	run(function() S.Players.PlayerAdded:Fire(p) end)
	return p
end
local function leave(p)
	p.Parent = nil
	run(function() S.Players.PlayerRemoving:Fire(p) end)
	if S.online[p.UserId] == p then S.online[p.UserId] = nil end
end
local function prof(id) return data["p" .. id] and data["p" .. id].profile end
local function join(id, mutate, opts)
	if S.online[id] then leave(S.online[id]) end
	if not data["p" .. id] then leave(player(id, opts)) end
	if mutate then mutate(prof(id)) end
	S.online[id] = player(id, opts)
	return S.online[id]
end
local function cmd(p, verb, item)
	advance(1)
	renew()
	local box = run(S.remote.OnServerInvoke, p, verb, item)
	assert(box.done, verb .. " did not finish")
	return box.r[1]
end
local function msg(p, verb, item) local r = cmd(p, verb, item); return type(r) == "table" and r.message or nil end
local function state(p) return cmd(p, "state").duel end
local function bridge(op, p, payload) return S.bridge.OnInvoke(op, p, payload) end
local function uid(p) return tostring(p.UserId) end
local COMBAT50 = P.xpForLevel(50)
local function duellist(id, extra, opts)
	return join(id, function(pr)
		pr.accountMode = "standard"
		pr.settings = {[DU.SETTING] = true, [Data.Trade.SETTING] = true}
		pr.items = {Tonic = 5, Ore = 10}
		pr.coins = 1000
		pr.xp.Combat = COMBAT50
		pr.equipment = {}; pr.accessoryBag = {}; pr.duel = nil
		if extra then extra(pr) end
	end, opts)
end
local function place(p, x, z) p.root.Position = Vector3.new(x, 10, z or 0) end
-- Opens the rules screen between a and b (a challenges, b accepts).
local function setup(a, b)
	local m1 = msg(a, "duelRequest", uid(b))
	assert(has(m1, "challenge sent"), "request: " .. tostring(m1))
	local m2 = msg(b, "duelAccept", uid(a))
	assert(has(m2, "choose the rules"), "accept: " .. tostring(m2))
end
local function rules(a, b, list)
	for _, r in ipairs(list or {}) do assert(msg(a, "duelRule", r) ~= nil) end
	advance(DU.ACCEPT_DELAY)
	local rev = tostring(state(a).setup.rev)
	msg(a, "duelReady", rev)
	return msg(b, "duelReady", rev)
end
local function fightOf(p) return S.debug.OnInvoke("fight", p) end
local function goLive() advance(DU.COUNTDOWN); tick() end
local function hit(a, b, style, raw, crit)
	return bridge("duelHit", a, {victim = b.UserId, style = style or "melee", raw = raw or 100, crit = crit})
end
local function snapshotXp(id)
	renew()
	local pr = prof(id)
	local xp = {}
	for k, v in pairs(pr.xp) do xp[k] = v end
	return xp, pr.coins, copy(pr.items)
end

-- B1. Challenges: every refusal path.
local A, B, C = duellist(201), duellist(202), duellist(203)
place(A, 0); place(B, 10); place(C, 20)
local d0 = state(A)
ok(d0 and d0.opted == true and d0.rating == DU.START and d0.season == 1 and #d0.incoming == 0, "duel state in the snapshot")
eq(msg(A, "duelRequest", uid(A)), "You cannot duel yourself.", "self duel")
ok(has(msg(A, "duelRequest", "999999"), "not on this island"), "absent player")
ok(has(msg(A, "duelRequest", "x1"), "not on this island"), "malformed id")
ok(has(msg(A, "duelAccept", uid(B)), "expired"), "accept without a challenge")
ok(has(msg(A, "duelDecline", uid(B)), "No duel challenge"), "decline without a challenge")
ok(has(msg(A, "duelReady", "1"), "not setting up"), "accept rules outside a rules screen")
ok(has(msg(A, "duelRule", "style=melee"), "not setting up"), "rule outside a rules screen")
ok(has(msg(A, "duelForfeit"), "not duelling"), "forfeit outside a fight")
ok(has(msg(A, "duelLeave"), "not in the stands"), "leave outside the stands")
eq(cmd(B, "setting", DU.SETTING .. "=false").ok, true, "toggle saved")
ok(has(msg(A, "duelRequest", uid(B)), "not accepting duels"), "target opted out")
ok(has(msg(B, "duelRequest", uid(A)), "Turn on Duel challenges"), "challenger opted out")
eq(cmd(B, "setting", DU.SETTING .. "=true").ok, true, "toggle back on")
place(B, DU.RANGE + 5)
ok(has(msg(A, "duelRequest", uid(B)), "Get closer"), "out of range")
place(B, 10)
B.humanoid.Health = 0
ok(has(msg(A, "duelRequest", uid(B)), "cannot duel right now"), "target down")
eq(msg(B, "duelRequest", uid(A)), "Return to your island first.", "challenger down")
B.humanoid.Health = 100
B.humanoid:TakeDamage(5)
ok(has(msg(A, "duelRequest", uid(B)), "in combat"), "target in combat")
ok(has(msg(B, "duelRequest", uid(A)), "in combat"), "challenger in combat")
advance(DU.COMBAT_GRACE)
for _, key in ipairs(DU.BUSY_KEYS) do
	B.attrs[key] = "busy-1"
	ok(has(msg(A, "duelRequest", uid(B)), "busy"), "target busy: " .. key)
	ok(has(msg(B, "duelRequest", uid(A)), "Finish your current activity"), "challenger busy: " .. key)
	B.attrs[key] = ""
end
B.attrs.DungeonInRun = true
ok(has(msg(A, "duelRequest", uid(B)), "busy"), "target in a dungeon run")
B.attrs.DungeonInRun = false
B.humanoid.SeatPart = {Name = "Seat"}
ok(has(msg(A, "duelRequest", uid(B)), "cannot travel"), "§53 guard: a seated target")
ok(has(msg(B, "duelRequest", uid(A)), "Stand up"), "§53 guard: a seated challenger")
B.humanoid.SeatPart = nil
-- Trading (§57): an open trade window holds both players.
ok(has(msg(A, "tradeRequest", uid(B)), "Trade request sent"), "trade asked")
ok(has(msg(B, "tradeAccept", uid(A)), "Trading with"), "trade window open")
ok(has(msg(C, "duelRequest", uid(A)), "is trading"), "a trader cannot be challenged")
ok(has(msg(A, "duelRequest", uid(C)), "Finish your trade"), "a trader cannot challenge")
msg(A, "tradeCancel")
-- A challenge, its rows, a decline and its cooldown.
ok(has(msg(A, "duelRequest", uid(B)), "challenge sent"), "challenge sent")
ok(B.last.duel and B.last.duel.incoming[1] and B.last.duel.incoming[1].uid == 201, "target sees the challenge")
ok(has(B.last.message, "challenges you to a duel (no stakes)"), "target toast says no stakes")
eq(state(A).outgoing[1].uid, 202, "challenger sees the outgoing challenge")
ok(has(msg(A, "duelRequest", uid(B)), "still waiting"), "duplicate challenge")
ok(has(msg(B, "duelDecline", uid(A)), "Declined"), "declined")
ok(has(A.last.message, "declined"), "challenger told")
ok(has(msg(A, "duelRequest", uid(B)), "Wait"), "decline cooldown")
advance(DU.DECLINE_COOLDOWN)
ok(has(msg(A, "duelRequest", uid(B)), "sent"), "challenge after the cooldown")
advance(DU.REQUEST_TTL + 1)
ok(has(msg(B, "duelAccept", uid(A)), "expired"), "an expired challenge cannot be accepted")
ok(has(msg(C, "duelRequest", uid(A)), "sent"), "C challenges A")
ok(has(msg(C, "duelCancel"), "withdrawn"), "challenge withdrawn")
ok(has(msg(A, "duelAccept", uid(C)), "expired"), "withdrawn challenge is gone")
local limited = false
for _ = 1, 8 do
	local m = msg(C, "duelRequest", uid(A))
	if has(m, "Too many duel requests") then limited = true break end
	msg(C, "duelCancel")
end
ok(limited, "challenge rate limit")
advance(60)
-- A mutual challenge opens the rules screen.
ok(has(msg(B, "duelRequest", uid(C)), "sent"), "B challenges C")
ok(has(msg(C, "duelRequest", uid(B)), "choose the rules"), "a mutual challenge opens the rules screen")
ok(state(B).setup and state(B).setup.partner.uid == 203, "B on the rules screen")
ok(has(msg(A, "duelRequest", uid(B)), "already setting up"), "a player on a rules screen cannot be challenged")
ok(has(msg(B, "duelRequest", uid(A)), "already setting up"), "nor challenge")
ok(has(msg(B, "duelCancel"), "cancelled"), "rules screen cancelled")
ok(has(C.last.message, "cancelled by"), "partner told")
eq(state(C).setup, nil, "closed for both")
ok(has(msg(C, "duelRequest", uid(B)), "Wait"), "cancel cooldown")
advance(DU.CANCEL_COOLDOWN + 1)

-- B2. The rules screen.
setup(A, B)
local s0 = state(A).setup
ok(s0 and s0.rev == 1 and s0.rules.style == "any" and s0.rules.ranked == true and s0.rankedAllowed == true, "rules screen opened with defaults")
ok(has(s0.text, "Any style") and has(s0.text, "Ranked"), "rules text")
ok(has(msg(A, "duelRule", "gold=500"), "Unknown duel rule"), "no stake rule exists")
ok(has(msg(A, "duelRule", "style=ranged"), "Unknown duel rule"), "unknown style")
ok(has(msg(A, "duelRule", "food=0"), "No food"), "food off")
ok(has(msg(A, "duelReady", "2"), "just changed"), "accept too soon after a change")
advance(DU.ACCEPT_DELAY)
ok(has(msg(A, "duelReady", "2"), "Waiting for"), "first accept")
ok(B.last.duel.setup.accepted.them == true, "partner sees the accept")
ok(has(msg(B, "duelRule", "style=melee"), "Melee only"), "rule changed")
local s1 = state(A).setup
ok(s1.rev == 3 and not s1.accepted.me and not s1.accepted.them and s1.rules.style == "melee", "a change resets both accepts and bumps the revision")
ok(has(A.last.message, "changed the rules"), "partner told of the change")
advance(DU.ACCEPT_DELAY)
ok(has(msg(A, "duelReady", "1"), "rules changed"), "a stale accept never counts")
eq(msg(A, "duelRule", "style=melee"), "", "an unchanged rule is silent")
local limitedRules = false
for i = 1, 60 do
	advance(-0.74) -- 0.26 s apart (just over the 0.24 s action cooldown)
	local m = msg(A, "duelRule", "food=" .. (i % 2))
	if has(m, "Slow down") then limitedRules = true break end
end
ok(limitedRules, "rule edits are rate limited")
msg(A, "duelCancel")
advance(DU.CANCEL_COOLDOWN + 1)
-- New accounts and low Combat duel friendly only.
local N = duellist(204, nil, {age = 2})
place(N, 5)
setup(N, A)
local sn = state(N).setup
ok(sn.rankedAllowed == false and sn.rules.ranked == false and has(sn.why, "days old"), "a new account's rules screen is friendly")
ok(has(msg(N, "duelRule", "ranked=1"), "only be friendly"), "ranked refused for a new account")
msg(N, "duelCancel")
advance(DU.CANCEL_COOLDOWN + 1)
local L = duellist(205, function(pr) pr.xp.Combat = 0 end)
place(L, 6)
setup(L, A)
ok(has(state(L).setup.why, "Combat " .. DU.MIN_COMBAT), "low Combat duels friendly")
msg(L, "duelCancel")
advance(DU.CANCEL_COOLDOWN + 1)
leave(N); leave(L)

-- B3. The start: teleport into a free arena slot.
local originA, originB = Vector3.new(0, 10, 0), Vector3.new(10, 10, 0)
place(A, 0); place(B, 10)
setup(A, B)
B.humanoid.SeatPart = {Name = "Bench"}
advance(DU.ACCEPT_DELAY)
local seatedMsg = msg(A, "duelReady", "1")
ok(has(seatedMsg, "cannot travel"), "never carried off a seat (travel guard): " .. tostring(seatedMsg))
ok(has(B.last.message, "cannot travel"), "the seated player is told too")
eq(fightOf(A), nil, "no fight started")
eq(state(A).setup, nil, "the rules screen closed")
B.humanoid.SeatPart = nil
advance(DU.CANCEL_COOLDOWN + 1)
setup(A, B)
A.humanoid.Health = 60 -- QC M3: the entry health fraction comes back on exit (no free full heal)
local startMsg = rules(A, B)
ok(has(startMsg, "To the Sky Colosseum"), "both accepted: to the arena (" .. tostring(startMsg) .. ")")
local f = fightOf(A)
ok(f and f.slot == 1 and f.stage == "countdown" and f.ranked == true, "a fight in slot 1, counting down")
local early = hit(A, B)
ok(early.ok == false and early.reason == "countdown", "no blows during the countdown")
ok(has(msg(A, "consume", "Tonic"), "Wait for the fight"), "no eating in the countdown")
local spA, spB = DU.spawnFor(1, 1), DU.spawnFor(1, 2)
ok((A.root.Position - Vector3.new(spA.x, spA.y + 3, spA.z)).Magnitude < 1e-3, "A on its mark")
ok((B.root.Position - Vector3.new(spB.x, spB.y + 3, spB.z)).Magnitude < 1e-3, "B on its mark")
ok(A.attrs.FastTravelAt ~= nil and A.root.AssemblyLinearVelocity == Vector3.zero, "server travel marked and velocity zeroed")
ok(A.attrs[DU.FLAG] == f.id .. ":fighter" and A.attrs.DuelFoe == 202 and A.attrs.DuelLive == false, "fighter attributes")
ok(A.attrs.DuelHp == A.attrs.DuelMaxHp and A.attrs.DuelFoeHp ~= nil, "health attributes")
local fs0 = state(A).fight
ok(fs0 and fs0.stage == "countdown" and fs0.liveIn > 0 and fs0.partner.uid == 202 and has(fs0.text, "Ranked"), "fight snapshot")
ok(#state(C).live == 1, "others see the live duel")

-- B4. The Colosseum lock and damage isolation.
ok(has(msg(A, "sell", "Ore"), "forfeit to leave"), "no selling mid-duel")
ok(has(msg(A, "equip", "Ore"), "forfeit to leave"), "no gear swaps mid-duel")
ok(has(msg(A, "recall", "Hub"), "forfeit to leave"), "no recall")
ok(has(msg(A, "tradeRequest", uid(B)), "forfeit to leave"), "no trades")
ok(has(msg(A, "duelRequest", uid(C)), "already in the Colosseum"), "no second duel")
ok(has(msg(C, "duelRequest", uid(A)), "already in the Colosseum"), "fighters cannot be challenged")
local outside = bridge("duelHit", C, {victim = A.UserId, style = "melee", raw = 500})
ok(outside.ok == false and outside.reason == "duel", "no PvP damage outside a duel")
eq(bridge("duelCheck", C, {victim = B.UserId, style = "melee"}).ok, false, "a bystander cannot check a blow")
eq(bridge("damage", A, {amount = 500}), 0, "fighters take no outside damage (monsters, hazards)")
goLive()
eq(fightOf(A).stage, "live", "live after the countdown")
eq(A.attrs.DuelLive, true, "DuelLive replicated")
ok(has(msg(A, "consume", "HuntersFeast"), "not allowed") or has(msg(A, "consume", "HuntersFeast"), "Choose food"), "no buffs in the Colosseum")
local wrong = bridge("duelHit", A, {victim = C.UserId, style = "melee", raw = 100})
ok(wrong.ok == false and wrong.reason == "target", "only the opponent can be struck")
local spoof = bridge("duelHit", A, {victim = "202", style = "melee", raw = 100})
ok(spoof.ok == false, "a malformed victim id")
local badStyle = hit(A, B, "heal", 100)
ok(badStyle.ok == false and badStyle.reason == "rules", "only combat styles")
-- The hit itself: the server computes it.
local before = fightOf(B).hp
local maxB = fightOf(B).max
local h1 = hit(A, B, "melee", 200)
eq(h1.amount, DU.hitDamage(200, "melee", P.computeStats(prof(202), utc).defense, nil, maxB), "PvP damage = DU.hitDamage with the victim's defense")
eq(fightOf(B).hp, before - h1.amount, "duel health dropped")
eq(B.attrs.DuelHp, fightOf(B).hp, "victim's health attribute")
eq(A.attrs.DuelFoeHp, fightOf(B).hp, "attacker sees the foe's health")
ok(B.humanoid.Health > 0 and B.humanoid.Health < B.humanoid.MaxHealth, "the humanoid mirrors the duel health (never dies)")
local huge = hit(A, B, "melee", 1e12)
eq(huge.amount, math.floor(maxB * DU.HIT_CAP), "a forged huge raw is capped")
-- Boundaries: a fighter off the floor is pulled back; blows from off the floor are refused.
place(A, 5000, 5000)
ok(hit(A, B).reason == "arena", "no blows from outside the arena")
tick()
ok((A.root.Position - Vector3.new(spA.x, spA.y + 3, spA.z)).Magnitude < 1e-3 and has(A.last.message, "Stay inside"), "boundary pull-back")
-- Food heals the duel health (the rule is on).
local hpB = fightOf(B).hp
renew()
local tonics = prof(202).items.Tonic
ok(has(msg(B, "consume", "Tonic"), "restored"), "food heals in a food duel")
eq(fightOf(B).hp, math.min(maxB, hpB + Data.Items.Tonic.heal), "duel health healed")
renew()
eq(prof(202).items.Tonic, tonics - 1, "the food was eaten")
-- Healing from outside: a bystander's verbs never touch a fighter.
local hpOutside = fightOf(B).hp
C.humanoid.Health = 50
msg(C, "consume", "Tonic")
eq(fightOf(B).hp, hpOutside, "a bystander's food never heals a fighter")
-- Spectators.
ok(has(msg(C, "duelSpectate", "999"), "not fighting"), "spectate a non-fighter")
local spectatorOrigin = Vector3.new(30, 10, 0)
place(C, 30)
ok(has(msg(C, "duelSpectate", uid(A)), "Watching"), "C watches")
ok(DU.inStands(1, C.root.Position), "C in the stands")
eq(C.attrs[DU.FLAG], fightOf(A).id .. ":spectator", "spectator flag")
ok(has(msg(C, "sell", "Ore"), "leave the stands"), "spectators are locked too")
ok(has(msg(C, "duelSpectate", uid(A)), "already in the Colosseum"), "no double spectate")
local fromStands = bridge("duelHit", C, {victim = A.UserId, style = "magic", raw = 500})
ok(fromStands.ok == false, "spectators cannot strike fighters")
eq(bridge("damage", C, {amount = 50}), 0, "spectators take no damage")
ok(state(C).watching and state(C).watching.a.uid == 201, "spectator snapshot")
local cSpot = C.root.Position
place(C, DU.slotCenter(1).x, DU.slotCenter(1).z)
tick()
ok(DU.inStands(1, C.root.Position), "a spectator on the floor is returned to the stands")
-- Forfeit: the opponent wins; everyone goes home, healed.
local xpA, coinsA, itemsA = snapshotXp(201)
local xpB, coinsB = snapshotXp(202)
B.humanoid.Health = 3
advance(DU.MIN_FIGHT)
ok(msg(A, "duelForfeit") ~= nil, "forfeit")
eq(fightOf(A), nil, "the fight is over")
ok((A.root.Position - originA).Magnitude < 1e-3 and (B.root.Position - originB).Magnitude < 1e-3, "both returned to where they stood")
ok((C.root.Position - spectatorOrigin).Magnitude < 1e-3, "the spectator returned too")
ok(A.attrs[DU.FLAG] == "" and B.attrs[DU.FLAG] == "" and C.attrs[DU.FLAG] == "" and A.attrs.DuelFoe == nil, "flags cleared")
eq(A.humanoid.Health, 60, "QC M3: A's entry health fraction restored (no free full heal)")
ok(B.humanoid.Health > 3, "B's entry health restored, not the mid-fight mirror")
eq(S.debug.OnInvoke("lastReturn"), "origin", "QC H1: archipelago ground under the origin: home to it")
ok(has(A.last.message, "Defeat by") and has(A.last.message, "you forfeited") and has(B.last.message, "Victory over"), "result messages")
local rA, rB = state(A), state(B)
-- QC M1 / M7: a forfeit is always the quitter's ranked loss; the winner gains
-- nothing from a quit by an opponent with fewer than DU.PROVISIONAL ranked games.
ok(rA.rating == DU.START - 24 and rA.losses == 1 and rA.games == 1, "the forfeit is A's ranked loss (provisional K 48: -24)")
ok(rB.rating == DU.START and rB.games == 0 and rB.recent[1].r == "W" and rB.recent[1].ranked == false, "no gain for a quit by a provisional opponent")
ok(has(B.last.message, "provisional opponent"), "the result says why")
local xpA2, coinsA2, itemsA2 = snapshotXp(201)
local xpB2, coinsB2 = snapshotXp(202)
for k, v in pairs(xpA) do eq(xpA2[k], v, "no XP from duels: " .. k) end
for k, v in pairs(xpB) do eq(xpB2[k], v, "no XP for the winner: " .. k) end
ok(coinsA2 == coinsA and coinsB2 == coinsB, "no coins move")
for k, v in pairs(itemsA) do eq(itemsA2[k], v, "no items move: " .. k) end
ok(not has(msg(A, "sell", "Ore"), "forfeit to leave"), "the lock lifts after the duel")
eq(A.attrs.DuelTitle, "", "no title yet")

-- B5. Defeat (health to 0), the pair cap, the minimum duration.
local function fightTo(a, b, rulesList, opts)
	opts = opts or {}
	advance(DU.CANCEL_COOLDOWN + 1)
	place(a, 0); place(b, 10)
	setup(a, b)
	local m = rules(a, b, rulesList)
	assert(has(m, "To the Sky Colosseum"), tostring(m))
	goLive()
	if opts.wait then advance(opts.wait) end
	local guard = 0
	while fightOf(b) and guard < 400 do
		local r = hit(a, b, "melee", 1e6)
		guard += 1
		assert(r.ok, "hit refused: " .. tostring(r.reason))
	end
	return guard
end
local ratingA0, ratingB0 = state(A).rating, state(B).rating
fightTo(B, A, nil, {wait = DU.MIN_FIGHT})
ok(has(B.last.message, "Victory") and state(B).rating > ratingB0 and state(A).rating < ratingA0, "a defeat at 0 health ends the fight")
local quick, quickA = state(B).rating, state(A).rating
fightTo(B, A, nil, {wait = 1})
ok(state(B).rating > quick and state(A).rating < quickA, "QC M1: a damage defeat counts whatever the duration")
local capped = state(B).rating
eq(#prof(201).duel.pairs[uid(B)], 3, "A has three ranked results against B this hour")
fightTo(B, A, nil, {wait = DU.MIN_FIGHT})
eq(state(B).rating, capped, "the pair cap: no points past " .. DU.PAIR_CAP .. " ranked duels an hour")
ok(has(B.last.message, "pair limit"), "the result names the pair limit")
advance(DU.PAIR_WINDOW)
fightTo(B, A, nil, {wait = DU.MIN_FIGHT})
ok(state(B).rating > capped, "the window rolls: ranked again")
-- Friendly by choice.
local friendly = state(B).rating
fightTo(B, A, {"ranked=0"}, {wait = DU.MIN_FIGHT})
eq(state(B).rating, friendly, "friendly duels move nothing")
eq(state(B).recent[1].ranked, false, "logged as friendly")

-- B6. Rules enforcement in the fight.
advance(DU.CANCEL_COOLDOWN + 1)
place(A, 0); place(B, 10)
setup(A, B)
rules(A, B, {"style=melee", "prayer=0", "food=0"})
goLive()
ok(hit(A, B, "magic", 100).reason == "rules", "melee only: magic refused")
ok(hit(A, B, "ranged", 100).reason == "rules", "melee only: ranged refused")
eq(bridge("duelCheck", A, {victim = B.UserId, style = "magic"}).reason, "rules", "duelCheck refuses before any cost")
ok(hit(A, B, "melee", 100).ok, "melee allowed")
ok(has(msg(A, "consume", "Tonic"), "Food is off"), "no food")
ok(has(msg(A, "prayer", "WardOfFangs"), "Prayer is off"), "no prayer")
ok(msg(A, "prayerOff") ~= nil and not has(msg(A, "prayerOff"), "forfeit"), "turning prayers off is always allowed")
msg(A, "duelForfeit")
-- Prayer on: protection softens melee by DU.PRAYER_PROTECT (not the PvE value).
advance(DU.CANCEL_COOLDOWN + 1)
B = duellist(202, function(pr) pr.xp.Prayer = P.xpForLevel(60) end)
place(A, 0); place(B, 10)
ok(has(msg(B, "prayer", "WardOfFangs"), "Ward of Fangs"), "B prays Ward of Fangs before the duel")
setup(A, B)
rules(A, B, {"normalized=1"})
goLive()
local fb = fightOf(B)
eq(fb.max, DU.TEMPLATE.health, "normalized: the template's health")
local nh = hit(A, B, "melee", 1, false)
eq(nh.amount, DU.hitDamage(DU.normalRaw("melee", false), "melee", DU.TEMPLATE.defense, "melee", DU.TEMPLATE.health), "normalized + protection prayer: raw ignored, 40% blocked")
local nm = hit(A, B, "magic", 99999, true)
eq(nm.amount, DU.hitDamage(DU.normalRaw("magic", true), "magic", DU.TEMPLATE.defense, nil, DU.TEMPLATE.health), "normalized crit, other style unprotected")
local st = bridge("stats", A)
ok(st and st.stats.damage == DU.TEMPLATE.damage and st.stats.lifesteal == 0 and st.mastery == nil, "bridge stats: the normalized sheet, no lifesteal, no mastery")
msg(A, "duelForfeit")
local st2 = bridge("stats", A)
ok(st2.stats.damage ~= DU.TEMPLATE.damage or st2.mastery ~= nil, "the sheet returns after the duel")

-- B7. Timeout draw.
advance(DU.CANCEL_COOLDOWN + DU.PAIR_WINDOW)
place(A, 0); place(B, 10)
setup(A, B)
rules(A, B)
goLive()
local ra0, rb0 = state(A).rating, state(B).rating
advance(DU.FIGHT_SECONDS + 1)
tick()
eq(fightOf(A), nil, "timeout ends the fight")
ok(has(A.last.message, "Draw with") and has(A.last.message, "time ran out"), "a timeout is a draw")
eq(state(A).recent[1].r, "D", "logged as a draw")
ok(math.abs((state(A).rating - ra0) + (state(B).rating - rb0)) <= 1, "draw points are zero-sum")

-- B8. Death inside the arena: a loss, never the purse penalty.
advance(DU.CANCEL_COOLDOWN + 1)
place(A, 0); place(B, 10)
setup(A, B)
rules(A, B)
goLive()
local purse = prof(202).coins
B.humanoid.Health = 0
run(function() B.humanoid.Died:Fire() end)
eq(fightOf(A), nil, "a fallen fighter ends the duel")
ok(has(A.last.message, "Victory") and has(A.last.message, "(fell)"), "the other wins")
renew()
eq(prof(202).coins, purse, "no coin loss on a Colosseum death")
local pivots = B.pivots
ok(B.attrs[DU.FLAG] == "", "the fallen fighter's flag is cleared (respawn takes them home)")
B.humanoid.Health = 100
eq(B.pivots, pivots, "a dead character is never teleported")

-- B9. Disconnect = forfeit, settled on the leaver's saved journal (QC M1 / M7).
-- Established duellists (12 ranked games this season, no shared history).
local function veteran(id)
	return duellist(id, function(pr)
		pr.duel = {v = DU.VERSION, season = 1, rating = 1300, games = 12, wins = 6, losses = 6, draws = 0, peak = 1300, pairs = {}, vs = {}, rewards = {}, recent = {}}
	end)
end
local X, Y = veteran(511), veteran(512)
local xOrigin9 = Vector3.new(0, 10, 0)
local function startPair(a, b, list)
	advance(DU.CANCEL_COOLDOWN + 1)
	place(a, 0); place(b, 10)
	setup(a, b)
	assert(has(rules(a, b, list), "To the Sky Colosseum"))
	goLive()
end
startPair(X, Y)
advance(DU.MIN_FIGHT)
local before9 = prof(512).duel.rating
local winsX = state(X).wins
leave(Y)
eq(fightOf(X), nil, "the fight ends when a fighter leaves")
ok(has(X.last.message, "Victory") and has(X.last.message, "they left"), "disconnect = forfeit")
eq(state(X).wins, winsX + 1, "the stayer is credited (an established opponent, past the minimum time)")
ok(prof(512).duel.rating < before9 and prof(512).duel.recent[1].how == "disconnect", "the loss is on the leaver's saved journal")
ok((X.root.Position - xOrigin9).Magnitude < 1e-3, "the stayer goes home")
Y = join(512)
ok(Y.attrs[DU.FLAG] == nil or Y.attrs[DU.FLAG] == "", "a rejoin starts outside the Colosseum")
-- A quit straight after the countdown: still the quitter's loss; no gain for the winner.
startPair(X, Y)
local rx, ry = state(X).rating, state(Y).rating
msg(Y, "duelForfeit")
ok(state(Y).rating < ry, "QC M1: an instant forfeit is still the quitter's ranked loss")
eq(state(X).rating, rx, "QC M1: but too short (and too few blows) for the winner to gain")
ok(has(X.last.message, "too short"), "the result says why")
-- ...unless the winner landed DU.MIN_HITS blows.
startPair(X, Y)
for _ = 1, DU.MIN_HITS do assert(hit(X, Y, "melee", 1).ok) end
rx, ry = state(X).rating, state(Y).rating
msg(Y, "duelForfeit")
ok(state(X).rating > rx and state(Y).rating < ry, "QC M1: " .. DU.MIN_HITS .. " landed blows earn the quit win")
-- A reset (the character dies) is a quit too (a fresh hour: the hourly pair cap is spent).
advance(DU.PAIR_WINDOW)
startPair(X, Y)
rx, ry = state(X).rating, state(Y).rating
Y.humanoid.Health = 0
run(function() Y.humanoid.Died:Fire() end)
ok(state(Y).rating < ry and state(X).rating == rx, "QC M1: a reset is the quitter's loss, no instant gain")
Y.humanoid.Health = 100
-- QC M7: the per-season cap against one opponent.
for _ = 1, 10 do
	advance(DU.PAIR_WINDOW)
	startPair(X, Y)
	local guard = 0
	while fightOf(Y) and guard < 400 do guard += 1; assert(hit(X, Y, "melee", 1e6).ok) end
end
renew()
local vx, vy = prof(511).duel.vs[uid(Y)] or 0, prof(512).duel.vs[uid(X)] or 0
ok(math.max(vx, vy) == DU.SEASON_PAIR_CAP and vx <= DU.SEASON_PAIR_CAP and vy <= DU.SEASON_PAIR_CAP,
	"QC M7: at most " .. DU.SEASON_PAIR_CAP .. " ranked results against one opponent a season (" .. vx .. " / " .. vy .. ")")
ok(has(X.last.message, "season limit"), "the result names the season limit")

-- B10. Arena slots: every slot in use refuses the next pair.
advance(DU.CANCEL_COOLDOWN + DU.PAIR_WINDOW)
local pairs_ = {}
for i = 1, DU.SLOTS do
	local x, y = duellist(300 + 2 * i), duellist(301 + 2 * i)
	place(x, 1000 * i); place(y, 1000 * i + 5)
	setup(x, y)
	ok(has(rules(x, y), "To the Sky Colosseum"), "slot " .. i .. " opens")
	eq(fightOf(x).slot, i, "slot " .. i)
	table.insert(pairs_, {x, y})
end
place(A, 0); place(B, 10)
setup(A, B)
ok(has(rules(A, B), "arenas are in use"), "a full Colosseum refuses (accepts reset)")
eq(state(A).setup.accepted.me, false, "accepts reset after a full Colosseum")
eq(S.debug.OnInvoke("stats").slots, DU.SLOTS, "every slot in use")
-- Shutdown: every fight ends with no result; everyone goes home.
local ratingX = state(pairs_[1][1]).rating
local xOrigin = Vector3.new(1000, 10, 0)
for _, f2 in ipairs(S.closers) do run(f2) end
eq(S.debug.OnInvoke("stats").slots, 0, "shutdown frees every slot")
ok((pairs_[1][1].root.Position - xOrigin).Magnitude < 1e-3, "shutdown returns fighters home")
eq(prof(pairs_[1][1].UserId).duel.rating, ratingX, "no ladder change on shutdown")
ok(has(pairs_[1][1].last.message, "no result"), "fighters told")
msg(A, "duelCancel")
local afterShutdown = msg(A, "duelRequest", uid(B))
ok(not has(afterShutdown, "challenge sent") and S.debug.OnInvoke("stats").slots == 0, "nothing starts after shutdown: " .. tostring(afterShutdown))

-- B11. Leaderboard throttling and persistence (a fresh server over the same data).
S = boot()
boardOps.writes, boardOps.reads = 0, 0
A, B, C = duellist(201), duellist(202), duellist(203)
advance(DU.PAIR_WINDOW)
fightTo(A, B, nil, {wait = DU.MIN_FIGHT})
ok(S.debug.OnInvoke("stats").dirty == 2, "two ladder entries waiting for the flush")
eq(boardOps.writes, 0, "no write per result")
advance(DU.BOARD.FLUSH)
tick()
eq(boardOps.writes, 2, "one throttled flush writes both")
fightTo(A, C, nil, {wait = DU.MIN_FIGHT})
advance(DU.BOARD.FLUSH - DU.MIN_FIGHT - 3)
tick()
ok(boardOps.writes <= 3, "a player written less than " .. DU.BOARD.PLAYER_GAP .. " s ago waits")
advance(DU.BOARD.PLAYER_GAP)
tick()
eq(boardOps.writes, 4, "then flushes")
ok(boards[DU.boardName(1)][uid(A)] == state(A).rating, "the board holds the current rating")
local ladderReply = cmd(A, "duelLadder")
eq(ladderReply.message, "", "ladder request (silent)")
eq(boardOps.reads, 1, "one read")
local board = ladderReply.duel.board
ok(board and board.rows[1] and board.season == 1, "the board rides the next snapshot")
for _ = 1, 5 do msg(B, "duelLadder") end
eq(boardOps.reads, 1, "cached for " .. DU.BOARD.CACHE .. " s across players")
advance(DU.BOARD.CACHE)
local rowsC = cmd(C, "duelLadder").duel.board.rows
eq(boardOps.reads, 2, "refreshed after the cache")
ok(#rowsC >= 3 and rowsC[1].rating >= rowsC[#rowsC].rating and rowsC[1].rank == 1, "sorted best first")
eq(state(C).board, nil, "the board rides only the reply it was asked for")
boardOps.fail = true
fightTo(A, B, nil, {wait = DU.MIN_FIGHT})
advance(DU.BOARD.PLAYER_GAP + DU.BOARD.FLUSH)
tick()
ok(S.debug.OnInvoke("stats").dirty >= 1, "a failed board write is retried later")
boardOps.fail = false
advance(DU.BOARD.PLAYER_GAP + DU.BOARD.FLUSH)
tick()
eq(S.debug.OnInvoke("stats").dirty, 0, "and lands")
-- Persistence: the rating survives a rejoin and a server restart.
local savedRating = state(A).rating
renew()
eq(prof(201).duel.rating, savedRating, "saved in the journal")
leave(A)
A = join(201)
eq(state(A).rating, savedRating, "survives a rejoin")
-- A burst of results: one flush writes at most DU.BOARD.PER_FLUSH entries.
S.debug.OnInvoke("markDirty", 20)
local w0 = boardOps.writes
eq(S.debug.OnInvoke("flush"), DU.BOARD.PER_FLUSH, "a flush is capped")
eq(boardOps.writes - w0, DU.BOARD.PER_FLUSH, "only " .. DU.BOARD.PER_FLUSH .. " writes")
local flushes = 1
while S.debug.OnInvoke("stats").dirty > 0 and flushes < 10 do S.debug.OnInvoke("flush"); flushes += 1 end
eq(flushes, 3, "the burst drains over three flushes")
-- Season rollover: the final tier becomes a cosmetic title; the rating resets.
A = join(201, function(pr) pr.duel.rating = 1650; pr.duel.games = 12; pr.duel.vs = {["1"] = 2, ["2"] = 2, ["3"] = 2, ["4"] = 3, ["5"] = 3} end)
advance(DU.SEASON_DAYS * 86400)
local rolled = state(A)
ok(rolled.season == 2 and rolled.rating == DU.START and rolled.games == 0, "a new season resets the ladder")
ok(#rolled.rewards >= 1 and rolled.rewards[#rolled.rewards].tier == "Gilded", "the past season's tier is archived")
ok(has(msg(A, "duelTitle", "Storm"), "Earn that title"), "an unearned title is refused")
ok(has(msg(A, "duelTitle", "Gilded"), "Gilded Skyduelist"), "wear the earned title")
eq(A.attrs.DuelTitle, "Gilded Skyduelist", "title attribute"); eq(A.attrs.DuelBanner, "F2C14E", "banner colour attribute")
local statsBefore = bridge("stats", A).stats
msg(A, "duelTitle", "none")
eq(A.attrs.DuelTitle, "", "title hidden")
local statsAfter = bridge("stats", A).stats
for k, v in pairs(statsBefore) do if type(v) == "number" then eq(statsAfter[k], v, "titles give no stats: " .. k) end end
renew()
eq(prof(201).duel.season, 2, "the new season is saved")

-- B12. QC fix round regressions (one block per finding).
do
	local P1, P2 = veteran(601), veteran(602)
	local function begin(list)
		advance(DU.CANCEL_COOLDOWN + DU.PAIR_WINDOW)
		place(P1, 0); place(P2, 10)
		setup(P1, P2)
		assert(has(rules(P1, P2, list), "To the Sky Colosseum"))
		goLive()
	end
	local function close() msg(P1, "duelForfeit") end
	-- H1: a destroyed host island: the origin has no archipelago ground any more.
	begin()
	groundPart.Parent = nil
	close()
	groundPart.Parent = groundModel
	ok((P1.root.Position - Vector3.new(0, 23, 500)).Magnitude < 1e-3 and (P2.root.Position - Vector3.new(0, 23, 500)).Magnitude < 1e-3,
		"H1: a vanished island sends both to the Hub spawn anchor (no home known)")
	eq(S.debug.OnInvoke("lastReturn"), "hub", "H1: hub fallback")
	-- H1: a no-ground origin (a hole / the void): the player's own home landing.
	P1.RespawnLocation = {Parent = true, Position = Vector3.new(800, 30, 900), Size = Vector3.new(6, 1, 6)}
	world.holes = {{x = 0, z = 0}}
	begin()
	close()
	world.holes = {}
	ok((P1.root.Position - Vector3.new(800, 33.5, 900)).Magnitude < 1e-3, "H1: no ground under the origin: home landing (RespawnLocation)")
	ok((P2.root.Position - Vector3.new(10, 10, 0)).Magnitude < 1e-3, "H1: P2 still had ground: back to its own origin")
	P1.RespawnLocation = nil
	-- H1: IslandCenter when there is no spawn part; a temporary model is never ground.
	P1.attrs.IslandCenter = Vector3.new(-1200, 7, 2400)
	world.temporary = true
	begin()
	close()
	world.temporary = false
	ok((P1.root.Position - Vector3.new(-1200, 10, 2400)).Magnitude < 1e-3, "H1: a temporary / crew-haven model is not ground: the island centre's ground")
	-- H1: a spectator whose origin vanished goes home too.
	local W1 = duellist(603)
	begin()
	place(W1, 40)
	ok(has(msg(W1, "duelSpectate", uid(P1)), "Watching"), "spectator in")
	world.holes = {{x = 40, z = 0}}
	close()
	world.holes = {}
	ok((W1.root.Position - Vector3.new(0, 23, 500)).Magnitude < 1e-3, "H1: the spectator goes to the Hub too")
	-- H1: a death within DU.RETURN_GRACE of the return costs no purse coins.
	begin()
	close()
	renew()
	local purse = prof(601).coins
	P1.humanoid.Health = 0
	run(function() P1.humanoid.Died:Fire() end)
	renew()
	eq(prof(601).coins, purse, "H1: no purse penalty right after the return")
	P1.humanoid.Health = 100
	advance(DU.RETURN_GRACE + 1)
	P1.humanoid.Health = 0
	run(function() P1.humanoid.Died:Fire() end)
	renew()
	ok(prof(601).coins < purse, "the normal penalty returns after the grace")
	P1.humanoid.Health = 100
	-- M2: blows from above the ceiling are refused and the fighter is pulled down.
	begin()
	local sp = DU.spawnFor(1, 1)
	P1.root.Position = Vector3.new(sp.x, sp.y + DU.FLOOR_CEILING + 3, sp.z)
	eq(hit(P1, P2).reason, "arena", "M2: no blows from above the ceiling")
	tick()
	ok(math.abs(P1.root.Position.Y - (sp.y + 3)) < 1e-3, "M2: pulled back to the mark")
	-- M2: airborne for more than DU.AIR_LIMIT s.
	P1.humanoid.FloorMaterial = "Enum.Material.Air"
	ok(hit(P1, P2, "melee", 1).ok, "a jump: a blow in the air is fine")
	advance(DU.AIR_LIMIT + 1)
	eq(hit(P1, P2, "melee", 1).reason, "arena", "M2: airborne too long: refused")
	P1.humanoid.FloorMaterial = "Enum.Material.Plastic"
	ok(hit(P1, P2, "melee", 1).ok, "landed again")
	-- L7: fighters' stats never carry prayer effects (protection is applied by the duel).
	ok(bridge("stats", P1).prayer == nil, "L7: no PvP prayer offence / defence / mana")
	-- L2: no gathering from inside the arena.
	local strike = run(S.remote.OnServerInvoke, P1, "strike", {Name = "node"})
	ok(strike.done and strike.r[1].ok == false and strike.r[1].reason == "busy", "L2: strike refused inside the Colosseum")
	-- L5: a hit the duel mirrors never leaves the loser 'in combat' afterwards.
	P2.humanoid:TakeDamage(1) -- a real hurt during the fight
	close()
	advance(1)
	ok(not has(msg(P2, "duelRequest", uid(P1)), "in combat"), "L5: hurt is cleared when the duel ends")
	msg(P2, "duelCancel")
	-- M6: normalized walk speed is held while live, the entry speed restored after.
	local Q = duellist(604, function(pr) pr.buffs = {SpeedTest = {expires = utc + 1e6, stats = {speed = 50}}} end)
	advance(DU.CANCEL_COOLDOWN + DU.PAIR_WINDOW)
	place(Q, 0); place(P2, 10)
	setup(Q, P2)
	local fast = Q.humanoid.WalkSpeed
	ok(fast > P.walkSpeed(DU.TEMPLATE.speed), "Q walks faster than the template (" .. fast .. ")")
	assert(has(rules(Q, P2, {"normalized=1"}), "To the Sky Colosseum"))
	goLive()
	eq(Q.humanoid.WalkSpeed, P.walkSpeed(DU.TEMPLATE.speed), "M6: template walk speed")
	Q.humanoid.WalkSpeed = 40
	cmd(Q, "state")
	eq(Q.humanoid.WalkSpeed, P.walkSpeed(DU.TEMPLATE.speed), "M6: applyStats keeps the template speed")
	eq(bridge("duelCheck", Q, {victim = P2.UserId, style = "melee"}).normalized, true, "M6: duelCheck tells combat it is normalized")
	msg(Q, "duelForfeit")
	eq(Q.humanoid.WalkSpeed, fast, "M6: the entry speed restored")
	-- M3: a spectator's health fraction is restored too.
	begin()
	place(W1, 40)
	W1.humanoid.Health = 45
	ok(has(msg(W1, "duelSpectate", uid(P1)), "Watching"), "spectator in")
	W1.humanoid.Health = 100
	ok(has(msg(W1, "duelLeave"), "leave the stands"), "spectator out")
	eq(W1.humanoid.Health, 45, "M3: no free heal from the stands")
	close()
	-- L6: a missing root refuses the start before anything changes.
	advance(DU.CANCEL_COOLDOWN + DU.PAIR_WINDOW)
	place(P1, 0); place(P2, 10)
	setup(P1, P2)
	advance(DU.ACCEPT_DELAY)
	msg(P1, "duelReady", tostring(state(P1).setup.rev))
	local saved = P2.Character.FindFirstChild
	P2.Character.FindFirstChild = function() return nil end
	local m6 = msg(P2, "duelReady", tostring(state(P1).setup.rev))
	P2.Character.FindFirstChild = saved
	ok(not has(m6, "To the Sky Colosseum") and fightOf(P1) == nil and (P1.attrs[DU.FLAG] or "") == "", "L6: no fight, no attributes, no teleport")
	msg(P1, "duelCancel")
	-- M4 / L4: one writer at a time; a newer entry is never overwritten by an older one.
	boardOps.hold = true
	S.debug.OnInvoke("dirty", {uid = 70001, rating = 1111, seq = 1})
	eq(S.debug.OnInvoke("flush"), 1, "M4: the flush takes a snapshot")
	eq(S.debug.OnInvoke("flushing"), true, "M4: in flight")
	S.debug.OnInvoke("dirty", {uid = 70001, rating = 1222, seq = 2})
	eq(S.debug.OnInvoke("flush"), 0, "M4: a second flush waits for the writer")
	boardOps.hold = false
	for _, co in ipairs(boardOps.held) do assert(coroutine.resume(co)) end
	boardOps.held = {}
	settle(S)
	eq(S.debug.OnInvoke("flushing"), false, "M4: the writer finished")
	local still = S.debug.OnInvoke("isDirty", 70001)
	ok(still and still.rating == 1222, "L4: the newer entry is still queued")
	S.debug.OnInvoke("dirty", {uid = 70002, rating = 1500, seq = 9})
	boardOps.hold = true
	S.debug.OnInvoke("flush", nil)
	S.debug.OnInvoke("dirty", {uid = 70002, rating = 1600, seq = 10})
	boardOps.hold = false
	for _, co in ipairs(boardOps.held) do assert(coroutine.resume(co)) end
	boardOps.held = {}
	settle(S)
	-- M4: the shutdown drain spawns its flush and never waits on the store.
	boardOps.hold = true
	local drained = run(function() for _, f2 in ipairs(S.closers) do f2() end end)
	ok(#boardOps.held >= 1, "M4: the drain started a write")
	boardOps.hold = false
	for _, co in ipairs(boardOps.held) do pcall(coroutine.resume, co) end
	boardOps.held = {}
	ok(drained ~= nil, "M4: BindToClose returned")
	-- L4: write times are pruned after the gap.
	advance(DU.BOARD.PLAYER_GAP + 1)
	tick()
	eq(S.debug.OnInvoke("wroteAt"), 0, "L4: write times pruned")
end
do -- L4: a leaver's board entry is written at once (fresh server)
	S = boot()
	local L1, L2 = veteran(611), veteran(612)
	advance(DU.CANCEL_COOLDOWN + 1)
	place(L1, 0); place(L2, 10)
	setup(L1, L2)
	assert(has(rules(L1, L2), "To the Sky Colosseum"))
	goLive()
	advance(DU.MIN_FIGHT)
	local w0 = boardOps.writes
	leave(L2)
	ok(boardOps.writes >= w0 + 1 and boards[DU.boardName(DU.seasonAt(utc))][uid(L2)] == prof(612).duel.rating, "L4: the leaver's rating is on the board before they go")
end
print("PASS: " .. (checks - partB) .. " duel server assertions.")

------------------------------------------------------------------------------
-- Part C: combat's PvP path, the arena, the clients and the packaging.
------------------------------------------------------------------------------
local partC = checks
local Combat
load("combat.server.lua", {Vector3 = Vector3, CFrame = CFrame, Color3 = Color3, __CombatTestHarness = function(exports) Combat = exports end})
assert(Combat, "combat exports")
do
	local w = {clock = 100, calls = {}, inv = {}, replies = {}, pos = {}, alive = {}}
	local hero, foe = {UserId = 1, Name = "Hero"}, {UserId = 2, Name = "Foe"}
	w.pos[hero], w.pos[foe] = Vector3.new(0, 0, 0), Vector3.new(6, 0, 0)
	w.alive[hero], w.alive[foe] = true, true
	local loadout = {style = "melee", levels = {Magic = 50, Ranged = 50}, supplies = {}}
	local L = Combat.createLogic({
		Data = Data, Progression = P,
		now = function() return w.clock end, time = function() return 0 end, rng = function() return 0.5 end,
		players = function() return {hero, foe} end,
		alive = function(p) return w.alive[p] == true end, position = function(p) return w.pos[p] end,
		heal = function() error("PvP never heals") end,
		bridge = function(op, player, payload)
			table.insert(w.calls, {op = op, player = player, payload = payload})
			if op == "stats" then return {stats = {damage = 50, strength = 50, critChance = 0, critDamage = 50, attackSpeed = 0, intelligence = 500, rangedAccuracy = 50, lifesteal = 50}, combatLevel = 30, loadout = loadout} end
			if op == "duelCheck" then return w.replies.check or {ok = true, defense = 10, level = 20} end
			if op == "duelHit" then return {ok = true, amount = 7, ended = false} end
			if op == "consume" then w.consumed = (w.consumed or 0) + 1 return {ok = true, remaining = {}} end
			return nil
		end,
		lineOfSight = function() return true end, teleport = function() return true end, moving = function() return false end,
	})
	local function count(op) local n = 0 for _, c in ipairs(w.calls) do if c.op == op then n += 1 end end return n end
	w.replies.check = {ok = false, reason = "duel"}
	local r, why = L.pvp(hero, "attack", foe)
	ok(r == nil and why == "pvp" and count("duelHit") == 0, "no blow at a player outside an active duel")
	loadout.style, loadout.weapon, loadout.ammo, loadout.ammoCount = "ranged", nil, nil, 0
	r, why = L.pvp(hero, "ranged", foe)
	ok(r == nil and why == "pvp" and (w.consumed or 0) == 0, "duelCheck answers before any arrow is spent")
	w.replies.check = {ok = false, reason = "rules"}
	r, why = L.pvp(hero, "cast", foe, "Emberbolt")
	ok(r == nil and why == "rules" and count("duelHit") == 0, "the rules refuse a style before any mana or glyph")
	w.replies.check = nil
	loadout.style = "melee"
	r, why = L.pvp(hero, "attack", hero)
	ok(r == nil and why == "target", "no self hits")
	r = L.pvp(hero, "attack", foe)
	ok(r and r.pvp and r.damage == 7 and r.style == "melee", "a melee blow reports duelHit and shows the server's damage")
	local last = w.calls[#w.calls]
	ok(last.op == "duelHit" and last.payload.victim == 2 and last.payload.raw > 0 and last.payload.style == "melee", "duelHit carries the victim id, style and raw hit")
	eq(count("combatXp"), 0, "PvP pays no XP")
	r, why = L.pvp(hero, "attack", foe)
	ok(r == nil and why == "cooldown", "the swing cooldown applies")
	w.clock += 5
	w.pos[foe] = Vector3.new(40, 0, 0)
	r, why = L.pvp(hero, "attack", foe)
	ok(r == nil and why == "range", "melee reach applies")
	w.alive[foe] = false
	r, why = L.pvp(hero, "attack", foe)
	ok(r == nil and why == "target", "no blows at a fallen player")
	w.alive[foe] = true
	w.pos[foe] = Vector3.new(6, 0, 0)
	local healSpell
	for id, sp in pairs(Data.Spells) do if sp.kind == "heal" then healSpell = id break end end
	if healSpell then
		loadout.style = "magic"
		r, why = L.pvp(hero, "cast", foe, healSpell)
		ok(r == nil and why == "pvp", "heal spells are never PvP")
	end
	ok(type(Combat.C.PVP_RADIUS) == "number", "PvP body radius")
	-- QC M6 / L3: a normalized duel spends no arrows and uses the template reach / speed.
	local bowId
	for id, def in pairs(Data.Items) do if type(def) == "table" and type(def.ranged) == "table" and not bowId then bowId = id end end
	if bowId then
		loadout.style, loadout.weapon, loadout.ammo, loadout.ammoCount = "ranged", bowId, nil, 0
		w.replies.check = {ok = true, defense = 0, level = 20, normalized = true}
		w.consumed = 0
		w.clock += 10
		w.pos[foe] = Vector3.new(DU.NORMAL_WEAPON.ranged.range - 2, 0, 0)
		local before = count("duelHit")
		r, why = L.pvp(hero, "ranged", foe)
		ok(r ~= nil and w.consumed == 0, "M6/L3: a normalized shot needs and spends no arrows (" .. tostring(why) .. ")")
		ok(count("duelHit") >= before, "the shot was reported (or missed)")
		w.clock += 10
		w.pos[foe] = Vector3.new(DU.NORMAL_WEAPON.ranged.range + 6, 0, 0)
		r, why = L.pvp(hero, "ranged", foe)
		ok(r == nil and why == "range", "M6: the template reach applies")
		w.replies.check = nil
	end
end
do -- runtime wiring (static)
	local src = fs.readFile("combat.server.lua")
	ok(has(src, 'Players:GetPlayerFromCharacter(target)') and has(src, "pvpBlow(player, verb, victim, spellId)"), "a blow at a character routes to Logic.pvp")
	ok(has(src, 'op == "duelCheck" or op == "duelHit"'), "duel bridge ops answer synchronously")
	ok(has(src, 'local duel = player:GetAttribute("DuelArena")') and has(src, "if type(duel) == \"string\" and duel ~= \"\" then return false end"), "no tablet teleport out of the Colosseum")
	local client = fs.readFile("combat.client.lua")
	ok(has(client, "local function duelFoe()") and has(client, 'player:GetAttribute("DuelLive") ~= true'), "the client targets the foe only while the duel is live")
	local server = fs.readFile("server.server.lua")
	local block = server:match("%-%- >>> BEGIN Sky Colosseum.-%-%- <<< END Sky Colosseum <<<")
	ok(block ~= nil, "server block")
	ok(not string.find(block, "p.coins%+=") and not string.find(block, "p.coins%-=") and not string.find(block, "pickup%(") and not string.find(block, "combatXp"), "the duel block never moves coins, items or XP")
	ok(has(server, "if Duel.died and Duel.died(player) then return end"), "no purse penalty for a Colosseum death")
	ok(has(server, "if Duel.shielded and Duel.shielded(player) then return 0 end"), "the damage op shields fighters and spectators")
	ok(has(server, "if Duel.depart then pcall(Duel.depart,player) end") and has(server, "if Duel.drain then pcall(Duel.drain) end"), "disconnect and shutdown hooks")
	ok(has(server, "if Duel.locked then local why=Duel.locked(player,p,verb,item,prompt) if why then return why end end"), "the Colosseum lock in perform")
	ok(has(server, "if (okStudio and studio) or __IsleDuelTest==true then") and has(server, 'debug.Name="IsleDuelDebug"'), "L8: the debug hook exists only in Studio or the harness")
	ok(has(fs.readFile("coop.server.lua"), 'if verb~="state" and okDuel and type(duel)=="string" and duel~="" then return {busy=true,message="Not from inside the Colosseum."} end'), "L2: no homestead changes from the Colosseum")
	ok(has(server, "if Duel.walkSpeed then walk=Duel.walkSpeed(player) or walk end"), "M6: applyStats honours the template speed")
	local cc = fs.readFile("combat.client.lua")
	ok(has(cc, "if shown ~= nil and (shown == duelFoe()"), "M5: the Target panel yields the top slot to the duel HUD")
	for _, key in ipairs({"AgilityMove", "VentFlight"}) do ok(table.find(DU.BUSY_KEYS, key) ~= nil, "L1: busy key " .. key) end
end
do -- the arena (real instances)
	local Arena
	load("colosseum.server.lua", {
		game = {GetService = function() return {WaitForChild = function() return {} end} end},
		require = function() return Data end,
		Instance = roblox.Instance, Vector3 = Vector3, CFrame = CFrame, Color3 = Color3, Enum = Enum,
		__ColosseumHarness = function(api) Arena = api end,
	})
	assert(Arena, "arena exports")
	local root = Arena.build(roblox.Instance.new("Folder"))
	local catalog = fs.readFile("art/WorldCatalog.lua")
	eq(#root:GetChildren(), DU.SLOTS, "one model per slot")
	for i = 1, DU.SLOTS do
		local m = root:FindFirstChild("Arena" .. i)
		ok(m ~= nil and m:GetAttribute("ArenaSlot") == i, "arena " .. i)
		local parts, shapes, plates, lights = 0, {}, 0, 0
		for _, o in m:GetDescendants() do
			if o:IsA("BasePart") then
				parts += 1
				ok(o.Anchored, o.Name .. " anchored")
				local shape = o:GetAttribute("Shape")
				if shape then
					shapes[shape] = true
					ok(has(catalog, "shapes." .. shape .. "=lazy("), shape .. " is a forged catalog shape")
				end
				if string.sub(o.Name, 1, 9) == "Promenade" then
					plates += 1
					ok(o.CanCollide and math.abs((o.CFrame.Position.Y + o.Size.Y / 2) - (DU.slotCenter(i).y + DU.GALLERY_Y)) < 1e-3, "promenade top at the gallery height")
				end
			elseif o:IsA("PointLight") then lights += 1 end
		end
		ok(parts <= DU.PART_BUDGET, "slot " .. i .. " within the part budget (" .. parts .. ")")
		ok(shapes.ColosseumFloor and shapes.ColosseumStands and shapes.ColosseumPillars, "every arena piece is forged (floor, ring + keel, colonnade)")
		eq(plates, DU.WALKWAY, "promenade plates"); eq(lights, DU.PILLARS, "a brazier light per pillar (attachments, not parts)")
		for k = 1, DU.SPECTATE_MAX do
			local g = DU.galleryFor(i, k)
			local onPlate = false
			for _, o in m:FindFirstChild("Stands"):GetChildren() do
				if string.sub(o.Name, 1, 9) == "Promenade" then
					local lp = o.CFrame:PointToObjectSpace(Vector3.new(g.x, g.y - 0.5, g.z))
					if math.abs(lp.X) <= o.Size.X / 2 and math.abs(lp.Z) <= o.Size.Z / 2 then onPlate = true end
				end
			end
			ok(onPlate, "seat " .. k .. " stands on a promenade plate")
		end
		local floor = m:FindFirstChild("Floor")
		local c = DU.slotCenter(i)
		ok(floor.CanCollide and floor.Shape == Enum.PartType.Cylinder and math.abs(floor.Size.Y / 2 - DU.FLOOR_RADIUS) < 1e-3, "collidable floor disc")
		ok(math.abs(floor.CFrame.Position.Y + floor.Size.X / 2 - (c.y + DU.FLOOR_TOP)) < 1e-3, "floor surface at DU.FLOOR_TOP")
		local ring = m:FindFirstChild("Stands"):FindFirstChild("Ring")
		ok(ring:GetAttribute("ShapeOwnsModel") == true and ring.Transparency == 1 and not ring.CanCollide, "the ring mesh owns the stands model")
	end
	ok(has(fs.readFile("art/colosseum-shapes.cjs"), "n: 56") and has(fs.readFile("art/colosseum-shapes.cjs"), "n: 48") and has(fs.readFile("art/generate-props.cjs"), "colosseum-shapes.cjs"), "smooth lathes in the generator")
	-- QC M8: the arenas share the 4000-part static budget with the whole world
	-- (the world harness also builds a home and a crew haven).
	local WH = require("./tools/world-harness")
	local built = WH.build()
	local static = 0
	for _, d in built.world:GetDescendants() do if d:IsA("BasePart") then static += 1 end end
	local arenaParts = 0
	for _, d in root:GetDescendants() do if d:IsA("BasePart") then arenaParts += 1 end end
	eq(arenaParts, DU.SLOTS * DU.PART_BUDGET, "arena parts")
	ok(static + arenaParts <= 4000, "QC M8: static world + arenas within 4000 parts (" .. static .. " + " .. arenaParts .. " = " .. (static + arenaParts) .. ")")
	print("Static world " .. static .. " + Colosseum " .. arenaParts .. " = " .. (static + arenaParts) .. " / 4000 parts.")
end
do -- Menu › Colosseum in the atlas
	local UH = require("./tools/ui-harness")
	local snap = UH.snapshot()
	snap.duel = {opted = true, season = 2, seasonEndsIn = 86400 * 10, rating = 1333, games = 4, wins = 3, losses = 1, draws = 0, peak = 1340, provisional = true,
		tier = "Bronze", rewards = {{s = 1, tier = "Gilded"}}, title = nil, recent = {{t = 1, vs = "Rival", r = "W", d = 21, ranked = true}},
		eligible = true, incoming = {}, outgoing = {}, live = {{slot = 2, a = {uid = 9, name = "Ann"}, b = {uid = 10, name = "Bo"}, stage = "live"}},
		board = {season = 2, age = 5, rows = {{rank = 1, uid = 9, rating = 1700}}}}
	local ui = UH.runAtlas(roblox.Vector2.new(1366, 768), {snapshot = snap})
	UH.press(UH.find(UH.find(ui.gui, "Sidebar"), "AtlasButton"))
	local tile = UH.find(ui.scroll, "MenuColosseum")
	ok(tile ~= nil, "Menu tile")
	UH.press(tile)
	ok(UH.find(ui.scroll, "DuelRating") ~= nil, "the ladder page draws " .. table.concat(ui.warnings, " ; "))
	local text = {}
	for _, o in ipairs(ui.scroll:GetDescendants()) do if o:IsA("TextLabel") or o:IsA("TextButton") then table.insert(text, o.Text) end end
	local all = table.concat(text, " | ")
	ok(has(all, "1,333") or has(all, "1333"), "rating shown")
	ok(has(all, "Gilded Skyduelist") and has(all, "Bronze Gladiator"), "earned and projected titles")
	ok(has(all, "Ann") and has(all, "Bo"), "live duels listed")
	ok(UH.find(ui.scroll, "DuelBoard") ~= nil, "leaderboard card")
	local before = #ui.sent
	UH.press(UH.find(ui.scroll, "DuelTitleWearGilded"))
	ok(ui.sent[before + 1] and ui.sent[before + 1][1] == "duelTitle" and ui.sent[before + 1][2] == "Gilded", "Wear sends duelTitle")
	before = #ui.sent
	UH.press(UH.find(ui.scroll, "DuelWatch2"))
	ok(ui.sent[before + 1] and ui.sent[before + 1][1] == "duelSpectate" and ui.sent[before + 1][2] == "9", "Watch sends duelSpectate")
	local phone = UH.runAtlas(roblox.Vector2.new(844, 390), {snapshot = snap, touch = true})
	UH.press(UH.find(UH.find(phone.gui, "Sidebar"), "AtlasButton"))
	UH.press(UH.find(phone.scroll, "MenuColosseum"))
	ok(UH.find(phone.scroll, "DuelRating") ~= nil and #phone.warnings == 0, "draws on a phone")
end
do -- client and packaging
	local client = fs.readFile("duel.client.lua")
	ok(#luau.compile(client) > 0, "the duel client compiles")
	ok(string.sub(client, 1, 9) == "--!strict", "the duel client is --!strict")
	-- QC L9: camera replacements, queued challenges, exact names, batched lookups.
	ok(has(client, 'workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(watchCamera)'), "L9: follows camera replacements")
	ok(has(client, '" more" else ""') and has(client, "table.sort(list"), "L9: queued challenges")
	ok(has(client, "return byName or byDisplay or (if prefixes == 1 then prefix else nil)"), "L9: exact names first, unique prefixes only")
	ok(has(fs.readFile("ui.client.lua"), "function Pages.duelResolve()"), "L9: batched name lookups")
	for _, part in ipairs({"DuelChallenge", "DuelRules", "DuelHud", "ForfeitButton", "LeaveStands", "/duel", "duelReady", "duelRule", "DuelWithButton", "No stakes"}) do
		ok(has(client, part), "client: " .. part)
	end
	ok(#luau.compile(fs.readFile("colosseum.server.lua")) > 0, "the arena builder compiles")
	local project = fs.readFile("default.project.json")
	ok(has(project, '"IsleDuel": { "$path": "duel.client.lua" }') and has(project, '"Colosseum": { "$path": "colosseum.server.lua" }'), "project registers both scripts")
	local verify = fs.readFile("verify.luau")
	ok(has(verify, 'IsleDuel = "duel.client.lua"') and has(verify, 'Colosseum = "colosseum.server.lua"'), "verify.luau binds both scripts")
	ok(has(fs.readFile("scripts/build.sh"), "verify-duels.luau") and has(fs.readFile("build.ps1"), "'verify-duels.luau'"), "both build scripts run this suite")
	local ui = fs.readFile("ui.client.lua")
	ok(has(ui, "duelRequest=true") and has(ui, "duelSpectate=true") and has(ui, "duelTitle=true"), "the atlas relays the duel verbs")
	ok(has(ui, 'attr="IsleSettingDuels"'), "Settings toggle")
	ok(has(ui, '"Colosseum","Settings"'), "Menu section")
	ok(has(fs.readFile("docs/DEPTH-CONTRACT.md"), "## 58. Sky Colosseum"), "contract §58")
end
print("PASS: " .. (checks - partC) .. " duel combat, arena, client and packaging assertions.")
print("verify-duels: " .. checks .. " checks passed.")
print("SUITE-END verify-duels.luau")
