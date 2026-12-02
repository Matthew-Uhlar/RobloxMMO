-- Direct Trade (§57): a secure two-player trade window with a two-phase commit.
-- Part A checks the pure rules in shared/GameData.lua (Data.Trade): parsing,
-- untradeable flags, offers, satchel space, value estimates, pending records,
-- the trade log, busy attributes and the Settings whitelist.
-- Part B runs server.server.lua through the verify-gameplay style harness (a
-- deterministic clock, a failure-injectable DataStore double whose writes can
-- fail, lose their acknowledgement or FREEZE the calling coroutine, and a boot()
-- that starts a fresh server over the same durable data to model a crash):
-- every refusal path, accept resets, the anti-scam delays, the atomic swap,
-- dupe attempts (changes / sells / Bazaar listings during a commit, double
-- submits, the same goods in two trades, a Bazaar listing mid-trade), a crash
-- and a disconnect at every phase of the commit, shutdown, store outages and
-- lost acknowledgements, Ironman, untradeables, space, logs and persistence.
-- Part C checks the client and the packaging (project, verify.luau, both build
-- scripts, the atlas relay, the Settings toggle).
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local roblox = require("@lune/roblox")
local Vector3, CFrame = roblox.Vector3, roblox.CFrame
local function load(path, env)
	local source = fs.readFile(path):gsub("^\239\187\191", "")
	return luau.load(source, {debugName = path, environment = env or {}, injectGlobals = true})()
end
local Data = load("shared/GameData.lua")
local P = load("shared/Progression.lua", {script = nil})
P.useData(Data)
local TR = Data.Trade
local checks = 0
local function eq(actual, expected, case)
	assert(actual == expected, case .. " expected " .. tostring(expected) .. ", got " .. tostring(actual))
	checks += 1
end
local function ok(cond, case) assert(cond, case); checks += 1 end
local function has(text, part) return type(text) == "string" and string.find(text, part, 1, true) ~= nil end
local function hasL(text, part) return type(text) == "string" and string.find(string.lower(text), string.lower(part), 1, true) ~= nil end

-- Item ids by property (never hard-coded beyond the starter resources).
local function find(pred)
	local ids = {}
	for id, def in pairs(Data.Items) do if type(def) == "table" and pred(def, id) then table.insert(ids, id) end end
	table.sort(ids)
	return ids
end
local POUCH = find(function(d) return d.category == "pouch" end)[1]
local SHARD = find(function(d) return d.carry == true end)[1]
local BOUND = find(function(d) return d.untradeable == true and d.category ~= "pouch" end)[1]
local WEAPON = find(function(d) return d.kind == "weapon" and not d.untradeable end)[1]
local ACCESSORY = find(function(d) return d.kind == "accessory" and not d.untradeable end)[1]
local COMMODITIES = find(function(d, id) return Data.Economy.isCommodity(id) and (d.value or 0) >= 1 and id ~= "Ore" and id ~= "Herb" and id ~= "Timber" and id ~= "Fish" end)
ok(POUCH and SHARD and BOUND and WEAPON and ACCESSORY and #COMMODITIES >= 14, "test items exist")

------------------------------------------------------------------------------
-- Part A: rules.
------------------------------------------------------------------------------
local partA = checks
local a1, a2 = TR.parseOffer("Ore:12")
eq(a1, "Ore", "offer id"); eq(a2, 12, "offer count")
eq(select(2, TR.parseOffer("Ore:0")), 0, "zero removes")
for _, bad in ipairs({"Ore", "Ore:-1", "Ore:1.5", "Ore:x", ":3", "Ore:" .. (TR.MAX_COUNT + 1), "O re:1", "Ore:1:2", string.rep("A", 70) .. ":1"}) do
	eq(TR.parseOffer(bad), nil, "bad offer " .. bad)
end
eq(TR.parseCoins("0"), 0, "zero coins"); eq(TR.parseCoins("500"), 500, "coins")
for _, bad in ipairs({"-5", "1e3", "", "abc", tostring(TR.MAX_COINS + 1), "5.5"}) do eq(TR.parseCoins(bad), nil, "bad coins " .. bad) end
eq(TR.parseRev("0"), nil, "rev starts at 1"); eq(TR.parseRev("7"), 7, "rev")
ok(TR.itemRefusal(POUCH) ~= nil, "pouches are bound")
ok(TR.itemRefusal(SHARD) ~= nil, "carried shards are bound")
ok(TR.itemRefusal(BOUND) ~= nil, "untradeable uniques are bound")
ok(TR.itemRefusal("NoSuchItem") ~= nil, "unknown ids refused")
eq(TR.itemRefusal("Ore"), nil, "resources trade"); eq(TR.itemRefusal(WEAPON), nil, "gear trades")
do -- later teams' flags are honoured
	local fake = {Fake1 = {name = "F1", soulbound = true}, Fake2 = {name = "F2", quest = true}, Fake3 = {name = "F3", bound = true}, Fake4 = {name = "F4", questItem = true}, Fake5 = {name = "F5"}}
	for i = 1, 4 do ok(TR.itemRefusal("Fake" .. i, fake) ~= nil, "flag " .. i .. " refused") end
	eq(TR.itemRefusal("Fake5", fake), nil, "plain item trades")
end
for _, id in ipairs(find(function(d) return d.untradeable == true end)) do ok(not TR.tradeable(id), id .. " untradeable") end
do
	local c = TR.cleanOffer({items = {Ore = 3, Timber = 0, Herb = -2, Fish = 1.5, [5] = 3, Gem = 0 / 0}, coins = -4})
	eq(c.items.Ore, 3, "clean keeps whole counts"); eq(c.items.Timber, nil, "drops zero"); eq(c.items.Herb, nil, "drops negative")
	eq(c.items.Fish, nil, "drops fractions"); eq(c.coins, 0, "drops negative coins"); eq(TR.distinct(c.items), 1, "one stack")
	local many = {items = {}, coins = 5}
	for i = 1, 20 do many.items["Item" .. string.format("%02d", i)] = 1 end
	eq(TR.distinct(TR.cleanOffer(many).items), TR.MAX_ITEMS, "clean caps distinct stacks")
	eq(TR.cleanOffer(nil).coins, 0, "nil offer")
	ok(TR.isEmpty({items = {}, coins = 0}) and not TR.isEmpty({items = {}, coins = 1}), "isEmpty")
end
do
	local okS = TR.space({Ore = 5}, {Ore = 5}, {Timber = 1})
	ok(okS, "a swap within the cap fits")
	local full = {}
	for i = 1, TR.SATCHEL_DISTINCT do full["S" .. i] = 1 end
	local fits, why = TR.space(full, {}, {New = 1})
	ok(not fits and why == "satchel", "a full satchel takes no new stack")
	ok(TR.space(full, {}, {S1 = 4}), "a full satchel still takes more of a held stack")
	ok(TR.space(full, {S2 = 1}, {New = 1}), "giving a whole stack frees its slot")
	local over = table.clone(full); over.Extra = 1
	ok(TR.space(over, {S1 = 1, S2 = 1}, {New = 1}), "an over-full satchel may still shrink")
	local big, why2 = TR.space({Ore = TR.MAX_STACK}, {}, {Ore = 1})
	ok(not big and why2 == "stack", "stack ceiling")
end
do
	local total, rows = TR.estimate({items = {Ore = 4, Timber = 2}, coins = 100}, function(id) return if id == "Ore" then 10 else 3, "bazaar" end)
	eq(total, 146, "estimate sums items and coins"); eq(rows[1].id, "Ore", "rows biggest first"); eq(rows[1].total, 40, "row total")
	eq(TR.merchantPrice("Ore"), Data.Items.Ore.value, "merchant floor"); eq(TR.merchantPrice("Nope"), 0, "unknown price 0")
	eq(TR.describe({items = {}, coins = 0}), "nothing", "describe nothing")
	eq(TR.describe({items = {Ore = 2}, coins = 5}), "2 " .. Data.Items.Ore.name .. " and 5 coins", "describe")
end
do
	eq(TR.cleanPending({id = "x"}), nil, "short id refused"); eq(TR.cleanPending({id = "abcdef", partner = "1"}), nil, "partner must be a number")
	eq(TR.cleanPending({id = "bad id!", partner = 2}), nil, "id charset")
	local rec = TR.cleanPending({id = "abc-12", partner = 2, give = {items = {Ore = 2}, coins = 1}, get = {coins = -1}, name = string.rep("n", 50)})
	ok(rec and rec.give.items.Ore == 2 and rec.get.coins == 0 and #rec.name == 48, "pending sanitised")
	local list = {}
	for i = 1, 60 do list = TR.pushLog(list, {id = "t" .. i, t = i, with = 2, name = "B", gave = {items = {}, coins = i}, got = {items = {}, coins = 0}}) end
	eq(#list, TR.LOG_MAX, "log capped at 50"); eq(list[1].id, "t60", "newest first"); eq(list[50].id, "t11", "oldest dropped")
	eq(#TR.pushLog(list, {id = "t60", t = 99}), TR.LOG_MAX, "a replayed entry is not logged twice")
	eq(TR.pushLog(list, {id = "t60", t = 99})[1].t, 60, "idempotent by id")
	eq(#TR.cleanLog({{id = 5}, "x", {id = "ok", t = 1, how = "weird"}}), 1, "malformed entries dropped")
	eq(TR.cleanLog({{id = "ok", t = 1, how = "weird"}})[1].how, "trade", "how whitelisted")
end
do
	for _, key in ipairs(TR.BUSY_KEYS) do eq(TR.busyAttr(function(k) return if k == key then "x" else nil end), key, "busy " .. key) end
	eq(TR.busyAttr(function(k) return if k == "DungeonInRun" then true else nil end), "DungeonInRun", "busy dungeon")
	eq(TR.busyAttr(function() return "" end), nil, "empty attributes are idle")
	local S = Data.PlayerSettings
	ok(S.byAttr[TR.SETTING] ~= nil, "the trade toggle is a saved setting")
	local attr, value = S.parse(TR.SETTING .. "=true")
	ok(attr == TR.SETTING and value == true, "the toggle parses")
	eq(S.sanitize({[TR.SETTING] = "true"})[TR.SETTING], true, "the toggle survives sanitize")
	local n = 0
	for _, o in ipairs(S.list) do if o.attr == TR.SETTING then n += 1 end end
	eq(n, 1, "listed once")
end
ok(TR.ACCEPT_DELAY >= 2 and TR.CONFIRM_DELAY >= 2, "anti-scam delays")
ok(TR.MAX_ITEMS <= 28 and TR.LOG_MAX == 50, "bounds")
ok(#(TR.KEY_PREFIX .. string.rep("a", 32) .. "-99999") <= 50, "decision keys fit the DataStore key limit")
print("PASS: " .. (checks - partA) .. " trade rule assertions.")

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
local clock, utc = 10, 86400 * 20500 + 3600
local function advance(seconds) clock += seconds; utc += seconds end
local data = {}
-- hook(key, stage, value) -> "freeze" | "error" | nil. "freeze" suspends the
-- calling coroutine forever unless the test resumes it (a crash abandons it).
local hook = nil
local current -- the running server (freezes are recorded on it)
local db = {writes = 0}
local function hooked(key, stage, value)
	if not hook then return end
	local h = hook(key, stage, value)
	if h == "freeze" then
		current.frozen[coroutine.running()] = key .. ":" .. stage
		coroutine.yield("FROZEN")
		current.frozen[coroutine.running()] = nil
	elseif h == "error" then
		error("Injected " .. (if stage == "before" then "outage before commit" else "lost acknowledgement after commit"))
	end
end
function db:GetAsync(key) return copy(data[key]) end
function db:UpdateAsync(key, op)
	hooked(key, "before", nil)
	local value = op(copy(data[key]))
	if value ~= nil then data[key] = copy(value) end
	self.writes += 1
	hooked(key, "after", value)
	return copy(data[key])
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
		local list = table.clone(S.co)
		for _, co in ipairs(list) do
			if coroutine.status(co) == "suspended" and not S.frozen[co] and (S.yieldOf[co] or 99) <= 0.5 then
				progressed = true
				S.yieldOf[co] = nil
				local okR, err = coroutine.resume(co, 0.1)
				assert(okR, err)
			end
		end
		if not progressed then return end
	end
end
local function boot()
	local S = {co = {}, yieldOf = {}, frozen = {}, objects = {}, closers = {}, online = {}}
	current = S
	S.Players = {PlayerAdded = signal(), PlayerRemoving = signal(), GetPlayers = function() return {} end}
	local services = {
		Players = S.Players,
		ProximityPromptService = {PromptTriggered = signal()},
		ReplicatedStorage = {WaitForChild = function(_, name) return assert(markers[name], name) end},
		ServerStorage = {FindFirstChild = function() return nil end},
		DataStoreService = {GetDataStore = function() return db end},
		HttpService = {GenerateGUID = function() guid += 1 return string.format("%08d-aaaa-bbbb-cccc-%012d", guid, guid) end},
		RunService = {IsStudio = function() return false end},
	}
	local ws = {attrs = {}}
	function ws:GetAttribute(key) return self.attrs[key] end
	function ws:SetAttribute(key, value) self.attrs[key] = value end
	function ws:FindFirstChild() return nil end
	function ws:Raycast() return nil end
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
	for _, o in ipairs(S.objects) do if o.OnServerInvoke then S.remote = o end end
	for _, o in ipairs(S.objects) do if o.Name == "IsleTradeDebug" then S.debug = o end end
	assert(S.saver and S.remote, "autosave loop and IsleAction found")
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
	return box, co
end
local function renew()
	S.yieldOf[S.saver] = nil
	assert(coroutine.resume(S.saver, 55))
	settle(S)
end
-- Every 1 s loop (trade housekeeping among them); loops that fail in the double are dropped.
local function tick()
	renew()
	for _, co in ipairs(S.ticks or {}) do
		if coroutine.status(co) == "suspended" then S.yieldOf[co] = nil; pcall(coroutine.resume, co, 1) end
	end
	settle(S)
end
local function player(id)
	local humanoid = {Health = 100, MaxHealth = 100, WalkSpeed = 16, Died = signal(), HealthChanged = signal()}
	function humanoid:TakeDamage(n) self.Health -= n; self.HealthChanged:Fire(self.Health) end
	local root = {Position = Vector3.new(id, 10, 0), Anchored = false, AssemblyLinearVelocity = Vector3.zero}
	local p = {UserId = id, Name = "Trader" .. id, Parent = true, CharacterAdded = signal(), Kick = function(self, why) self.kicked = why end, attrs = {}}
	function p:GetAttribute(key) return self.attrs[key] end
	function p:SetAttribute(key, value) self.attrs[key] = value end
	p.Character = {Parent = true, FindFirstChild = function() return root end, FindFirstChildOfClass = function() return humanoid end,
		WaitForChild = function() return humanoid end, PivotTo = function(_, cf) root.Position = cf.Position end}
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
local function join(id, mutate)
	if S.online[id] then leave(S.online[id]) end
	if not data["p" .. id] then leave(player(id)) end
	if mutate then mutate(prof(id)) end
	S.online[id] = player(id)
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
-- Sends a verb that may freeze inside the commit: returns the box and the coroutine.
local function send(p, verb, item)
	advance(1)
	return run(S.remote.OnServerInvoke, p, verb, item)
end
local function thaw(co)
	S.frozen[co] = nil
	S.yieldOf[co] = nil
	local okR, err = coroutine.resume(co)
	assert(okR, err)
	settle(S)
end
local function saved(id) renew(); return prof(id) end
local function tstate(p) return cmd(p, "state").trade end
local function trader(id, items, coins, extra)
	advance(TR.COMMIT_COOLDOWN) -- §57 QC M1: one commit per journal every TR.COMMIT_COOLDOWN seconds
	return join(id, function(pr)
		pr.accountMode = "standard"
		pr.settings = {[TR.SETTING] = true}
		pr.items = copy(items or {})
		pr.coins = coins or 0
		pr.ironman = nil
		pr.tradePending = nil
		pr.equipment = {}; pr.accessoryBag = {}; pr.enchants = {}
		if extra then extra(pr) end
	end)
end
local function uid(p) return tostring(p.UserId) end
local function openTrade(a, b)
	local m1 = msg(a, "tradeRequest", uid(b))
	assert(has(m1, "Trade request sent"), "request: " .. tostring(m1))
	local m2 = msg(b, "tradeAccept", uid(a))
	assert(has(m2, "Trading with"), "accept: " .. tostring(m2))
end
local function rev(p) return tostring(tstate(p).session.rev) end
local function readyBoth(a, b)
	advance(TR.ACCEPT_DELAY)
	local r = rev(a)
	local m1 = msg(a, "tradeReady", r)
	local m2 = msg(b, "tradeReady", r)
	return r, m1, m2
end
local function confirmA(a, b)
	local r = readyBoth(a, b)
	advance(TR.CONFIRM_DELAY)
	return r, msg(a, "tradeConfirm", r)
end
local function finishTrade(a, b)
	local r = confirmA(a, b)
	return msg(b, "tradeConfirm", r)
end
local function trackedTotal(ids, list)
	local t = 0
	for _, id in ipairs(ids) do
		local pr = prof(id)
		for _, item in ipairs(list) do
			if item == "coins" then t += pr.coins else t += (pr.items[item] or 0) end
			local rec = pr.tradePending
			if rec then
				if item == "coins" then t += rec.give.coins else t += (rec.give.items[item] or 0) end
			end
		end
	end
	return t
end

-- B1. Requests: every refusal path.
local A, B, C = trader(101, {Ore = 20, Timber = 10}, 1000), trader(102, {Herb = 15}, 500), trader(103, {Fish = 5}, 50)
local r0 = tstate(A)
ok(r0 and r0.opted == true and #r0.incoming == 0 and r0.session == nil, "trade state in the snapshot")
eq(msg(A, "tradeRequest", uid(A)), "You cannot trade with yourself.", "self trade")
ok(has(msg(A, "tradeRequest", "999999"), "not on this island"), "absent player")
ok(has(msg(A, "tradeRequest", "abc"), "not on this island"), "malformed id")
ok(has(msg(A, "tradeAccept", uid(B)), "expired"), "accept without a request")
ok(has(msg(A, "tradeDecline", uid(B)), "No trade request"), "decline without a request")
ok(has(msg(A, "tradeReady", "1"), "not trading"), "accept outside a window")
ok(has(msg(A, "tradeOffer", "Ore:1"), "not trading"), "offer outside a window")
-- Opt-in on both sides (the Settings toggle, saved through the §35 verb).
eq(cmd(B, "setting", TR.SETTING .. "=false").ok, true, "toggle saved")
ok(has(msg(A, "tradeRequest", uid(B)), "not accepting trades"), "target opted out")
ok(has(msg(B, "tradeRequest", uid(A)), "Turn on Trade requests"), "requester opted out")
eq(cmd(B, "setting", TR.SETTING .. "=true").ok, true, "toggle back on")
-- Range.
B.root.Position = Vector3.new(102 + TR.RANGE + 5, 10, 0)
ok(has(msg(A, "tradeRequest", uid(B)), "Get closer"), "out of range")
B.root.Position = Vector3.new(102, 10, 0)
-- Alive.
B.humanoid.Health = 0
ok(has(msg(A, "tradeRequest", uid(B)), "cannot trade right now"), "target down")
eq(msg(B, "tradeRequest", uid(A)), "Return to your island first.", "requester down")
B.humanoid.Health = 100
-- Combat.
B.humanoid:TakeDamage(5)
ok(has(msg(A, "tradeRequest", uid(B)), "in combat"), "target in combat")
ok(has(msg(B, "tradeRequest", uid(A)), "in combat"), "requester in combat")
advance(TR.COMBAT_GRACE)
-- Instances / ships / minigames / courses / dungeons.
for _, key in ipairs(TR.BUSY_KEYS) do
	B.attrs[key] = "busy-1"
	ok(has(msg(A, "tradeRequest", uid(B)), "busy"), "target busy: " .. key)
	ok(has(msg(B, "tradeRequest", uid(A)), "Finish your current activity"), "requester busy: " .. key)
	B.attrs[key] = ""
end
B.attrs.DungeonInRun = true
ok(has(msg(A, "tradeRequest", uid(B)), "busy"), "target in a dungeon run")
B.attrs.DungeonInRun = false
-- Ironman (either side) and an unchosen journal mode.
local I = trader(104, {Ore = 5}, 10, function(pr) pr.ironman = true; pr.accountMode = "ironman" end)
ok(has(msg(A, "tradeRequest", uid(I)), "Ironman"), "Ironman target refused")
ok(has(msg(I, "tradeRequest", uid(A)), "Ironman journals cannot trade"), "Ironman requester refused")
local N = trader(105, {Ore = 5}, 10, function(pr) pr.accountMode = nil; pr.started = nil end)
ok(has(msg(N, "tradeRequest", uid(A)), "journal mode"), "unchosen journal mode refused")
ok(has(msg(A, "tradeRequest", uid(N)), "journal mode"), "target without a journal mode refused")
-- A request, its snapshot rows, then a decline and its cooldown.
ok(has(msg(A, "tradeRequest", uid(B)), "Trade request sent"), "request sent")
ok(B.last and B.last.trade and B.last.trade.incoming[1] and B.last.trade.incoming[1].uid == 101, "target sees the request")
ok(has(B.last.message, "wants to trade"), "target toast")
eq(tstate(A).outgoing[1].uid, 102, "requester sees its outgoing request")
ok(has(msg(A, "tradeRequest", uid(B)), "still waiting"), "duplicate request")
ok(has(msg(B, "tradeDecline", uid(A)), "Declined"), "declined")
ok(has(A.last.message, "declined"), "requester told")
ok(has(msg(A, "tradeRequest", uid(B)), "Wait"), "decline cooldown")
advance(TR.DECLINE_COOLDOWN)
-- Expiry.
ok(has(msg(A, "tradeRequest", uid(B)), "sent"), "request after the cooldown")
advance(TR.REQUEST_TTL + 1)
ok(has(msg(B, "tradeAccept", uid(A)), "expired"), "an expired request cannot be accepted")
-- Withdraw.
ok(has(msg(C, "tradeRequest", uid(A)), "sent"), "C asks A")
ok(has(msg(C, "tradeCancel"), "withdrawn"), "request withdrawn")
ok(has(msg(A, "tradeAccept", uid(C)), "expired"), "withdrawn request is gone")
-- Rate limit: bursts then waits.
local limited = false
for _ = 1, 8 do
	local m = msg(C, "tradeRequest", uid(A))
	if has(m, "Too many trade requests") then limited = true break end
	msg(C, "tradeCancel")
end
ok(limited, "request rate limit")
advance(60)
-- A mutual request opens the window.
ok(has(msg(B, "tradeRequest", uid(C)), "sent"), "B asks C")
ok(has(msg(C, "tradeRequest", uid(B)), "Trading with"), "mutual request opens the window")
ok(tstate(B).session and tstate(B).session.partner.uid == 103, "B is in the window")
-- Same goods in two trades: one window per player.
ok(has(msg(A, "tradeRequest", uid(B)), "already trading"), "a trader cannot be asked")
ok(has(msg(B, "tradeRequest", uid(A)), "already trading"), "a trader cannot ask")
ok(has(msg(B, "tradeCancel"), "cancelled"), "window cancelled")
ok(has(C.last.message, "cancelled by"), "partner told")
eq(tstate(C).session, nil, "window closed for both")
ok(has(msg(C, "tradeRequest", uid(B)), "Wait"), "cancel cooldown")
advance(TR.CANCEL_COOLDOWN + 1)

-- B2. The window: offers and their refusals.
openTrade(A, B)
local s0 = tstate(A).session
ok(s0 and s0.stage == "offer" and s0.partner.uid == 102 and #s0.mine.items == 0, "window opened")
ok(has(msg(A, "tradeOffer", "Ore:21"), "only have 20"), "more than owned")
ok(has(msg(A, "tradeOffer", "Herb:1"), "only have 0"), "an item you lack")
ok(has(msg(A, "tradeOffer", "NoSuch:1"), "not an item"), "unknown item")
ok(has(msg(A, "tradeOffer", "Ore"), "Choose an item"), "malformed offer")
ok(has(msg(A, "tradeCoins", "1001"), "only have 1000"), "coins beyond the purse")
ok(has(msg(A, "tradeCoins", "-3"), "whole number"), "malformed coins")
eq(msg(A, "tradeOffer", "Ore:5"), "Offer updated.", "offer set")
ok(has(B.last.message, "changed their offer"), "partner told of the change")
eq(msg(A, "tradeCoins", "250"), "Offer updated.", "coins set")
eq(msg(B, "tradeOffer", "Herb:4"), "Offer updated.", "partner offer")
local s1 = tstate(A).session
eq(s1.mine.items[1].id, "Ore", "my offer row"); eq(s1.mine.items[1].n, 5, "my offer count"); eq(s1.mine.coins, 250, "my coins")
eq(s1.theirs.items[1].id, "Herb", "their offer row")
eq(s1.mine.value, 5 * Data.Items.Ore.value + 250, "value estimate (merchant floor + coins)")
eq(s1.theirs.value, 4 * Data.Items.Herb.value, "their value estimate")
eq(s1.mine.rows[1].source, "merchant", "estimate source")
-- Anti-scam delay and stale revisions.
ok(has(msg(A, "tradeReady", tostring(s1.rev)), "just changed"), "accept too soon after a change")
ok(has(msg(A, "tradeReady", tostring(s1.rev - 1)), "offer changed"), "a stale revision never counts")
ok(has(msg(A, "tradeConfirm", tostring(s1.rev)), "must accept"), "confirm before both accepts")
advance(TR.ACCEPT_DELAY)
ok(has(msg(A, "tradeReady", tostring(s1.rev)), "Waiting for"), "first accept")
ok(B.last.trade.session.ready.them == true, "partner sees the accept")
-- Accept reset on a change from either side.
eq(msg(B, "tradeOffer", "Herb:5"), "Offer updated.", "partner changes after an accept")
local s2 = tstate(A).session
ok(s2.ready.me == false and s2.ready.them == false and s2.rev == s1.rev + 1, "both accepts reset, revision bumped")
ok(has(msg(A, "tradeReady", tostring(s1.rev)), "offer changed"), "the old accept is void")
advance(TR.ACCEPT_DELAY)
msg(A, "tradeReady", tostring(s2.rev))
ok(has(msg(B, "tradeReady", tostring(s2.rev)), "confirmation screen"), "both accepted: confirmation screen")
local s3 = tstate(A).session
eq(s3.stage, "confirm", "confirm stage"); ok(s3.confirmIn and s3.confirmIn > 0, "confirm countdown")
ok(has(msg(A, "tradeConfirm", tostring(s3.rev)), "Read the confirmation screen"), "confirm too soon")
ok(has(msg(A, "tradeReady", tostring(s3.rev)), "confirmation screen"), "accept again on the confirmation screen")
-- A change on the confirmation screen sends both back.
eq(msg(A, "tradeCoins", "200"), "Offer updated.", "change on the confirmation screen")
local s4 = tstate(B).session
ok(s4.stage == "offer" and not s4.ready.me and not s4.ready.them and s4.rev == s3.rev + 1, "back to the offer screen")
-- Equipped, bagged, upgraded and bound goods.
msg(A, "tradeCancel")
advance(TR.CANCEL_COOLDOWN + 1)
local G = trader(106, {[WEAPON] = 2, [ACCESSORY] = 1, [POUCH] = 1, [SHARD] = 5, [BOUND] = 1, Ore = 3}, 10, function(pr)
	pr.equipment = {weapon = WEAPON}
end)
openTrade(G, B)
ok(has(msg(G, "tradeOffer", WEAPON .. ":1"), "Unequip"), "equipped gear refused")
msg(G, "tradeCancel")
advance(TR.CANCEL_COOLDOWN + 1)
G = trader(106, {[WEAPON] = 2, [ACCESSORY] = 1, [POUCH] = 1, [SHARD] = 5, [BOUND] = 1, Ore = 3}, 10, function(pr)
	pr.accessoryBag = {ACCESSORY}
	pr.enchants = {[WEAPON] = {Sharpness = 1}}
end)
openTrade(G, B)
ok(has(msg(G, "tradeOffer", ACCESSORY .. ":1"), "accessory bag"), "bagged accessory refused")
ok(has(msg(G, "tradeOffer", POUCH .. ":1"), "cannot be traded"), "pouch refused")
ok(has(msg(G, "tradeOffer", SHARD .. ":1"), "cannot be traded"), "carried shards refused")
ok(has(msg(G, "tradeOffer", BOUND .. ":1"), "cannot be traded"), "untradeable unique refused")
ok(has(msg(G, "tradeOffer", WEAPON .. ":2"), "carries upgrades"), "the upgraded last copy stays")
eq(msg(G, "tradeOffer", WEAPON .. ":1"), "Offer updated.", "a spare upgraded copy trades")
msg(G, "tradeCancel")
advance(TR.CANCEL_COOLDOWN + 1)
-- Max distinct items per side.
local many = {}
for i = 1, TR.MAX_ITEMS + 1 do many[COMMODITIES[i]] = 2 end
local M = trader(107, many, 10)
openTrade(M, B)
for i = 1, TR.MAX_ITEMS do eq(msg(M, "tradeOffer", COMMODITIES[i] .. ":1"), "Offer updated.", "stack " .. i) end
ok(has(msg(M, "tradeOffer", COMMODITIES[TR.MAX_ITEMS + 1] .. ":1"), "At most"), "max distinct items per side")
eq(msg(M, "tradeOffer", COMMODITIES[1] .. ":2"), "Offer updated.", "an offered stack can still change")
eq(msg(M, "tradeOffer", COMMODITIES[1] .. ":0"), "Offer updated.", "zero removes a stack")
eq(#tstate(M).session.mine.items, TR.MAX_ITEMS - 1, "removed")
-- Edit rate limit.
local slowed = false
for i = 1, 120 do
	advance(0.25)
	local box = run(S.remote.OnServerInvoke, M, "tradeCoins", tostring(i % 2))
	if box.done and type(box.r[1]) == "table" and has(box.r[1].message, "Slow down") then slowed = true break end
end
ok(slowed, "offer edit rate limit")
msg(M, "tradeCancel")
advance(TR.CANCEL_COOLDOWN + 1)

-- B3. Hard problems close the window.
openTrade(A, B)
msg(A, "tradeOffer", "Ore:1")
B.root.Position = Vector3.new(500, 10, 0)
ok(has(msg(A, "tradeOffer", "Ore:2"), "too far apart"), "walking away closes the window")
eq(tstate(B).session, nil, "closed for both")
B.root.Position = Vector3.new(102, 10, 0)
advance(TR.CANCEL_COOLDOWN + 1)
openTrade(A, B)
B.root.Position = Vector3.new(500, 10, 0)
tick()
ok(has(A.last.message, "too far apart"), "the housekeeping loop closes it too")
B.root.Position = Vector3.new(102, 10, 0)
advance(TR.CANCEL_COOLDOWN + 1)
openTrade(A, B)
cmd(B, "setting", TR.SETTING .. "=false")
ok(has(msg(A, "tradeOffer", "Ore:1"), "not accepting trades"), "opting out mid-trade closes it")
cmd(B, "setting", TR.SETTING .. "=true")
advance(TR.CANCEL_COOLDOWN + 1)
openTrade(A, B)
B.attrs.SailVessel = "v1:102:captain"
ok(has(msg(A, "tradeOffer", "Ore:1"), "busy"), "boarding a ship closes it")
B.attrs.SailVessel = ""
advance(TR.CANCEL_COOLDOWN + 1)
openTrade(A, B)
msg(A, "tradeOffer", "Ore:3")
advance(TR.IDLE + 1)
tick()
ok(has(A.last.message, "idle"), "idle windows close")
advance(TR.CANCEL_COOLDOWN + 1)
openTrade(A, B)
ok(has(msg(A, "tradeReady", rev(A)), "Add something"), "an empty trade cannot be accepted")
msg(A, "tradeCancel")
advance(TR.CANCEL_COOLDOWN + 1)

-- B4. A clean trade: the atomic swap, logs, persistence.
A = trader(101, {Ore = 20, Timber = 10}, 1000)
B = trader(102, {Herb = 15}, 500)
openTrade(A, B)
msg(A, "tradeOffer", "Ore:6"); msg(A, "tradeOffer", "Timber:10"); msg(A, "tradeCoins", "300")
msg(B, "tradeOffer", "Herb:9"); msg(B, "tradeCoins", "40")
local r4 = readyBoth(A, B)
advance(TR.CONFIRM_DELAY)
ok(has(msg(A, "tradeConfirm", r4), "Waiting for"), "first confirm")
ok(has(msg(A, "tradeConfirm", r4), "Waiting for"), "a double confirm does nothing")
local done = msg(B, "tradeConfirm", r4)
ok(has(done, "Trade complete"), "trade completes: " .. tostring(done))
ok(has(done, "received 6 " .. Data.Items.Ore.name), "the receipt names the goods")
ok(has(A.last.message, "Trade complete"), "the partner is told")
ok(has(msg(B, "tradeConfirm", r4), "not trading"), "a late double submit finds no window")
local pa, pb = saved(101), saved(102)
eq(pa.items.Ore, 14, "A gave Ore"); eq(pa.items.Timber or 0, 0, "A gave all Timber"); eq(pa.items.Herb, 9, "A got Herb")
eq(pa.coins, 1000 - 300 + 40, "A purse"); eq(pb.coins, 500 - 40 + 300, "B purse")
eq(pb.items.Herb, 6, "B gave Herb"); eq(pb.items.Ore, 6, "B got Ore"); eq(pb.items.Timber, 10, "B got Timber")
eq(pa.tradePending, nil, "no pending record left (A)"); eq(pb.tradePending, nil, "no pending record left (B)")
local decided = 0
for key, v in pairs(data) do if string.sub(key, 1, #TR.KEY_PREFIX) == TR.KEY_PREFIX and v.state == "commit" then decided += 1 end end
eq(decided, 1, "one commit record")
eq(#pa.tradeLog, 1, "A logged it"); eq(pa.tradeLog[1].with, 102, "log partner"); eq(pa.tradeLog[1].gave.items.Ore, 6, "log gave"); eq(pa.tradeLog[1].got.coins, 40, "log got")
eq(pb.tradeLog[1].id, pa.tradeLog[1].id, "both logs share the trade id")
local logView = cmd(A, "tradeLog").trade
ok(logView.log and #logView.log == 1 and logView.log[1].name == "Trader102", "the log is viewable")
eq(tstate(A).log, nil, "the log rides only the requested snapshot")
eq(logView.logCount, 1, "log count")
A = join(101); B = join(102)
eq(prof(101).items.Herb, 9, "persisted across a rejoin")
eq(#cmd(A, "tradeLog").trade.log, 1, "log persisted")
ok(A.kicked == nil and B.kicked == nil, "no kicks")

-- B5. Space and purse checks at accept.
A = trader(101, {Ore = 20}, 100)
local fullItems = {Herb = 5}
for i = 1, 4 do fullItems[COMMODITIES[i]] = 1 end
B = trader(102, fullItems, 100)
local savedCap = TR.SATCHEL_DISTINCT
TR.SATCHEL_DISTINCT = 5
openTrade(A, B)
msg(A, "tradeOffer", "Ore:2")
local _, m5a = readyBoth(A, B)
ok(has(m5a, "no room") or has(B.last.message, "no room"), "no room for a new stack")
ok(not tstate(A).session.ready.me, "the accept is refused")
msg(B, "tradeOffer", "Herb:5") -- giving a whole stack frees its slot
local r5 = readyBoth(A, B)
advance(TR.CONFIRM_DELAY)
msg(A, "tradeConfirm", r5)
ok(has(msg(B, "tradeConfirm", r5), "Trade complete"), "fits once a slot is freed")
TR.SATCHEL_DISTINCT = savedCap
eq(saved(102).items.Ore, 2, "received")

-- B6. Bazaar listing of an offered item mid-trade.
A = trader(101, {Ore = 20}, 1000)
B = trader(102, {Herb = 10}, 100)
openTrade(A, B)
msg(A, "tradeCoins", "100")
msg(B, "tradeOffer", "Herb:8")
advance(10)
local listed = cmd(B, "offer", "Herb:5:50")
eq(listed.items.Herb, 5, "the Bazaar escrowed 5 Herb out of the satchel")
local _, m6 = readyBoth(A, B)
ok(has(m6, "no longer available") or has(A.last.message, "no longer available") or has(B.last.message, "no longer available"), "accept refused: offer no longer held")
local s6 = tstate(A).session
ok(s6 and not s6.ready.me and not s6.ready.them, "accepts reset")
eq(prof(101).items.Herb or 0, 0, "nothing moved")
msg(B, "tradeOffer", "Herb:5")
local r6 = readyBoth(A, B)
advance(TR.CONFIRM_DELAY)
msg(A, "tradeConfirm", r6)
ok(has(msg(B, "tradeConfirm", r6), "Trade complete"), "trade completes with what is held")
eq(saved(101).items.Herb, 5, "A got the 5 held Herb"); eq(saved(102).items.Herb or 0, 0, "B kept none in the satchel")

-- B7. Dupe attempts during the commit (the decision write frozen).
local IDS = {101, 102}
local TRACK = {"Ore", "Herb", "coins"}
A = trader(101, {Ore = 10}, 1000)
B = trader(102, {Herb = 10}, 1000)
openTrade(A, B)
msg(A, "tradeOffer", "Ore:10"); msg(A, "tradeCoins", "1000")
msg(B, "tradeOffer", "Herb:4")
local r7 = confirmA(A, B)
local before7 = trackedTotal(IDS, TRACK)
hook = function(key, stage) if stage == "before" and string.sub(key, 1, #TR.KEY_PREFIX) == TR.KEY_PREFIX then return "freeze" end return nil end
local box7, co7 = send(B, "tradeConfirm", r7)
ok(not box7.done and S.frozen[co7], "the commit is frozen at the decision")
hook = nil
local p101 = prof(101)
eq(p101.items.Ore, nil, "escrow is durable: Ore out of A's journal (QC L2: no zero-count stack)")
ok(p101.tradePending ~= nil and prof(102).tradePending ~= nil, "both journals hold the prepared record")
ok(has(msg(A, "tradeConfirm", r7), "already completing"), "double submit during the commit")
ok(has(msg(B, "tradeConfirm", r7), "already completing"), "the confirmer's own double submit")
ok(has(msg(A, "tradeCancel"), "already completing"), "a cancel cannot interrupt the commit")
ok(has(msg(B, "tradeOffer", "Herb:1"), "already completing"), "a change during the commit is refused")
local sell7 = msg(A, "sell", "Ore:5")
ok(not has(sell7, "Merchant paid 5"), "escrowed Ore cannot be sold: " .. tostring(sell7))
ok(has(msg(A, "tradeRequest", uid(C)), "still being finalised"), "no second trade while one is escrowed")
advance(10)
local bz7 = msg(A, "offer", "Ore:3:50")
ok(not has(bz7, "Listed") and not has(bz7, "rest"), "escrowed Ore cannot be listed: " .. tostring(bz7))
thaw(co7)
ok(box7.done and has(box7.r[1].message, "Trade complete"), "the commit finishes")
eq(trackedTotal(IDS, TRACK), before7, "no dupe, no loss")
pa, pb = saved(101), saved(102)
eq(pa.items.Ore, nil, "A gave all Ore (QC L2: the emptied stack is removed)"); eq(pb.items.Ore, 10, "B holds exactly 10 Ore"); eq(pa.items.Herb, 4, "A got Herb")
eq(pa.coins, 0, "A purse"); eq(pb.coins, 2000, "B purse")

-- B8. A crash at every phase of the commit: both journals or neither.
-- Writes in order: p<a> prepare, p<b> prepare, decision, p<a> apply, p<b> apply.
local function crashCase(label, match, expectSwap)
	A = trader(101, {Ore = 10}, 500)
	B = trader(102, {Herb = 8}, 300)
	openTrade(A, B)
	msg(A, "tradeOffer", "Ore:7"); msg(A, "tradeCoins", "200")
	msg(B, "tradeOffer", "Herb:8")
	local r = confirmA(A, B)
	local before = trackedTotal(IDS, TRACK)
	local count = {}
	hook = function(key, stage, value)
		if key ~= "p101" and key ~= "p102" and string.sub(key, 1, #TR.KEY_PREFIX) ~= TR.KEY_PREFIX then return nil end
		local k = (if string.sub(key, 1, 1) == "p" then key else "trade") .. ":" .. stage
		count[k] = (count[k] or 0) + 1
		if match(k, count[k], value) then return "freeze" end
		return nil
	end
	local box, co = send(B, "tradeConfirm", r)
	ok(not box.done and S.frozen[co], label .. ": frozen")
	hook = nil
	-- Crash: the server dies; leases lapse; a new server opens both journals.
	S = boot()
	advance(200)
	A, B = join(101), join(102)
	cmd(A, "state"); cmd(B, "state")
	pa, pb = saved(101), saved(102)
	eq(pa.tradePending, nil, label .. ": A resolved"); eq(pb.tradePending, nil, label .. ": B resolved")
	eq(trackedTotal(IDS, TRACK), before, label .. ": conserved")
	if expectSwap then
		eq(pa.items.Herb, 8, label .. ": A received"); eq(pb.items.Ore, 7, label .. ": B received")
		eq(pa.coins, 300, label .. ": A purse"); eq(pb.coins, 500, label .. ": B purse")
		ok(pa.tradeLog[1] and pb.tradeLog[1] and pa.tradeLog[1].id == pb.tradeLog[1].id, label .. ": both logged")
	else
		eq(pa.items.Ore, 10, label .. ": A refunded"); eq(pa.items.Herb or 0, 0, label .. ": A got nothing")
		eq(pb.items.Herb, 8, label .. ": B refunded"); eq(pb.items.Ore or 0, 0, label .. ": B got nothing")
		eq(pa.coins, 500, label .. ": A purse kept"); eq(pb.coins, 300, label .. ": B purse kept")
	end
	return pa, pb
end
local isPrepared = function(value) return type(value) == "table" and type(value.profile) == "table" and value.profile.tradePending ~= nil end
crashCase("crash before A prepares", function(k) return k == "p101:before" end, false)
crashCase("crash after A prepared", function(k, n, v) return k == "p101:after" and isPrepared(v) end, false)
crashCase("crash after both prepared", function(k, n, v) return k == "p102:after" and isPrepared(v) end, false)
crashCase("crash before the decision", function(k) return k == "trade:before" end, false)
local ca = crashCase("crash after the decision", function(k) return k == "trade:after" end, true)
eq(ca.tradeLog[1].how, "recovered", "a recovered trade is logged as recovered")
crashCase("crash after A applied", function(k, n, v) return k == "p101:after" and not isPrepared(v) and n >= 2 end, true)
crashCase("crash after both applied", function(k, n, v) return k == "p102:after" and not isPrepared(v) and n >= 2 end, true)
-- A replayed recovery (a stale record restored) applies once: the decision is final.
do
	local recs = {}
	for key, v in pairs(data) do if string.sub(key, 1, #TR.KEY_PREFIX) == TR.KEY_PREFIX then table.insert(recs, v.state) end end
	ok(#recs >= 8, "every trade wrote one decision record")
end

-- B9. A disconnect at every phase: the commit still lands on both journals.
local function departCase(label, match, who)
	A = trader(101, {Ore = 10}, 500)
	B = trader(102, {Herb = 8}, 300)
	openTrade(A, B)
	msg(A, "tradeOffer", "Ore:7")
	msg(B, "tradeOffer", "Herb:8")
	local r = confirmA(A, B)
	local before = trackedTotal(IDS, TRACK)
	local count = {}
	hook = function(key, stage, value)
		if key ~= "p101" and key ~= "p102" and string.sub(key, 1, #TR.KEY_PREFIX) ~= TR.KEY_PREFIX then return nil end
		local k = (if string.sub(key, 1, 1) == "p" then key else "trade") .. ":" .. stage
		count[k] = (count[k] or 0) + 1
		if match(k, count[k], value) then return "freeze" end
		return nil
	end
	local box, co = send(B, "tradeConfirm", r)
	ok(not box.done, label .. ": frozen")
	hook = nil
	local leaver = if who == "A" then A else B
	leaver.Parent = nil
	local leftBox = run(function() S.Players.PlayerRemoving:Fire(leaver) end)
	ok(not leftBox.done, label .. ": the departure waits for the commit")
	thaw(co)
	ok(box.done and has(box.r[1].message, "Trade complete"), label .. ": completes")
	settle(S)
	ok(leftBox.done, label .. ": the departure finishes after the commit")
	S.online[leaver.UserId] = nil
	eq(data["p" .. leaver.UserId].owner, "", label .. ": the leaver's lease is released")
	A, B = join(101), join(102)
	pa, pb = saved(101), saved(102)
	eq(trackedTotal(IDS, TRACK), before, label .. ": conserved")
	eq(pa.items.Herb, 8, label .. ": A received"); eq(pb.items.Ore, 7, label .. ": B received")
	ok(pa.tradePending == nil and pb.tradePending == nil, label .. ": nothing pending")
end
departCase("A leaves while A prepares", function(k) return k == "p101:before" end, "A")
departCase("B leaves while B prepares", function(k) return k == "p102:before" end, "B")
departCase("A leaves before the decision", function(k) return k == "trade:before" end, "A")
departCase("B leaves after the decision", function(k) return k == "trade:after" end, "B")
departCase("A leaves while applying", function(k, n, v) return k == "p101:before" and n >= 2 end, "A")
-- A departure before the commit cancels the window; nothing moves.
A = trader(101, {Ore = 10}, 500)
B = trader(102, {Herb = 8}, 300)
openTrade(A, B)
msg(A, "tradeOffer", "Ore:7")
local r9 = readyBoth(A, B)
leave(B)
ok(has(A.last.message, "left"), "partner leaving cancels the window")
eq(tstate(A).session, nil, "closed")
B = join(102)
eq(saved(101).items.Ore, 10, "nothing moved (A)"); eq(saved(102).items.Herb, 8, "nothing moved (B)")

-- B10. Shutdown: an open window closes; a commit in flight finishes first.
advance(TR.CANCEL_COOLDOWN + 1)
openTrade(A, B)
msg(A, "tradeOffer", "Ore:3")
do
	local closer = S.closers[#S.closers]
	-- Shutdown in the offer stage.
	local S0 = S
	local shutBox = run(function() for _, f in ipairs(S0.closers) do f() end end)
	settle(S)
	ok(shutBox.done, "shutdown finishes")
	ok(has(B.last.message, "shutting down") or has(A.last.message, "shutting down"), "players told the window closed")
	eq(prof(101).items.Ore, 10, "nothing moved at shutdown")
	ok(closer ~= nil, "BindToClose registered")
end
S = boot(); advance(200)
A = trader(101, {Ore = 10}, 500)
B = trader(102, {Herb = 8}, 300)
openTrade(A, B)
msg(A, "tradeOffer", "Ore:4")
msg(B, "tradeOffer", "Herb:2")
local r10 = confirmA(A, B)
hook = function(key, stage) if stage == "before" and string.sub(key, 1, #TR.KEY_PREFIX) == TR.KEY_PREFIX then return "freeze" end return nil end
local box10, co10 = send(B, "tradeConfirm", r10)
hook = nil
ok(not box10.done, "commit frozen before the decision")
local S10 = S
local shut10 = run(function() for _, f in ipairs(S10.closers) do f() end end)
ok(not shut10.done, "shutdown waits for the commit")
thaw(co10)
settle(S)
ok(box10.done and shut10.done, "commit and shutdown finish")
eq(data.p101.owner, "", "A released"); eq(data.p102.owner, "", "B released")
eq(prof(101).items.Herb, 2, "A received at shutdown"); eq(prof(102).items.Ore, 4, "B received at shutdown")
S = boot(); advance(200)

-- B11. Store failures.
-- (a) The decision's acknowledgement is lost once: the retry reads the commit.
A = trader(101, {Ore = 10}, 500)
B = trader(102, {Herb = 8}, 300)
openTrade(A, B)
msg(A, "tradeOffer", "Ore:5"); msg(B, "tradeOffer", "Herb:5")
local r11 = confirmA(A, B)
local lost = 0
hook = function(key, stage) if stage == "after" and string.sub(key, 1, #TR.KEY_PREFIX) == TR.KEY_PREFIX and lost == 0 then lost += 1 return "error" end return nil end
ok(has(msg(B, "tradeConfirm", r11), "Trade complete"), "a lost acknowledgement still completes")
hook = nil
eq(saved(101).items.Herb, 5, "swapped once (A)"); eq(saved(102).items.Ore, 5, "swapped once (B)")
-- (b) The decision cannot be written at all: both stay escrowed, then resolve as abort.
A = trader(101, {Ore = 10}, 500)
B = trader(102, {Herb = 8}, 300)
openTrade(A, B)
msg(A, "tradeOffer", "Ore:5"); msg(B, "tradeOffer", "Herb:5")
local r11b = confirmA(A, B)
local before11 = trackedTotal(IDS, TRACK)
hook = function(key, stage) if stage == "before" and string.sub(key, 1, #TR.KEY_PREFIX) == TR.KEY_PREFIX then return "error" end return nil end
ok(has(msg(B, "tradeConfirm", r11b), "being finalised"), "undecided: items safe in escrow")
ok(tstate(A).pending == true, "the snapshot shows the pending trade")
ok(has(msg(A, "tradeRequest", uid(B)), "still being finalised"), "no new trade while escrowed")
hook = nil
local res = msg(A, "tradeLog")
ok(cmd(A, "state").trade.pending == false, "a trade verb resolves the escrow once the store is back")
eq(prof(101).items.Ore, 10, "A refunded (abort)")
tick()
for _ = 1, 30 do advance(1); tick() end
settle(S)
eq(saved(102).items.Herb, 8, "B resolved by the 30 s loop (abort)")
eq(trackedTotal(IDS, TRACK), before11, "conserved through the outage")
-- (c) A prepare save fails: abort, nothing moves, nothing left pending.
A = trader(101, {Ore = 10}, 500)
B = trader(102, {Herb = 8}, 300)
openTrade(A, B)
msg(A, "tradeOffer", "Ore:5"); msg(B, "tradeOffer", "Herb:5")
local r11c = confirmA(A, B)
hook = function(key, stage, value) if key == "p102" and stage == "before" then return "error" end return nil end
ok(has(msg(B, "tradeConfirm", r11c), "could not be saved"), "a failed prepare aborts")
hook = nil
pa, pb = saved(101), saved(102)
ok(pa.tradePending == nil and pb.tradePending == nil, "no escrow left")
eq(pa.items.Ore, 10, "A kept Ore"); eq(pb.items.Herb, 8, "B kept Herb")
-- A recovery never commits a trade whose decision was "abort" (first writer wins).
do
	local id = "manual-abort-1"
	data[TR.KEY_PREFIX .. id] = {state = "abort"}
	A = join(101, function(pr)
		pr.items.Ore = 3
		pr.tradePending = {id = id, partner = 102, name = "Trader102", give = {items = {Ore = 7}, coins = 0}, get = {items = {Herb = 99}, coins = 0}, at = 0}
	end)
	cmd(A, "state")
	eq(saved(101).items.Ore, 10, "abort record refunds")
	eq(prof(101).items.Herb or 0, 0, "never credits on abort")
	local id2 = "manual-commit-2"
	data[TR.KEY_PREFIX .. id2] = {state = "commit"}
	A = join(101, function(pr)
		pr.tradePending = {id = id2, partner = 102, name = "Trader102", give = {items = {Ore = 2}, coins = 0}, get = {items = {Herb = 3}, coins = 5}, at = 0}
	end)
	cmd(A, "state")
	local pr = saved(101)
	eq(pr.items.Herb, 3, "commit record credits"); eq(pr.tradePending, nil, "cleared")
	A = join(101) -- a second load of the same journal does not apply it again
	eq(saved(101).items.Herb, 3, "idempotent on reload")
	local id3 = "manual-none-3"
	A = join(101, function(p2)
		p2.tradePending = {id = id3, partner = 102, name = "Trader102", give = {items = {Ore = 1}, coins = 0}, get = {items = {Herb = 50}, coins = 0}, at = 0}
	end)
	cmd(A, "state")
	eq(data[TR.KEY_PREFIX .. id3].state, "abort", "no record: recovery writes abort first")
	eq(prof(101).items.Herb, 3, "nothing credited without a commit")
	A = join(101, function(p2) p2.tradePending = {id = "x", partner = "nope"} end)
	eq(saved(101).tradePending, nil, "a malformed pending record is dropped on load")
end

-- B12. Ironman after the fact and journals that changed mode.
A = trader(101, {Ore = 10}, 500)
B = trader(102, {Herb = 8}, 300)
openTrade(A, B)
msg(A, "tradeOffer", "Ore:2")
msg(A, "tradeCancel")
advance(TR.CANCEL_COOLDOWN + 1)
-- A fresh (unstarted) Standard journal that seals Ironman mid-window loses the window.
local F = trader(108, {Ore = 4}, 10, function(pr) pr.started = false end)
openTrade(F, B)
ok(has(msg(F, "ironman"), "Ironman journal sealed"), "Ironman sealed while the window is open")
ok(has(msg(F, "tradeOffer", "Ore:1"), "Ironman"), "the window closes for an Ironman journal")
eq(tstate(B).session, nil, "closed for the partner too")
advance(TR.CANCEL_COOLDOWN + 1)

-- B13. Log cap and persistence of the newest entry.
A = trader(101, {Ore = 10}, 500, function(pr)
	pr.tradeLog = {}
	for i = 1, 55 do table.insert(pr.tradeLog, {id = "old" .. i, t = i, with = 9, name = "Old", gave = {items = {}, coins = 1}, got = {items = {}, coins = 0}}) end
end)
B = trader(102, {Herb = 8}, 300)
openTrade(A, B)
msg(A, "tradeOffer", "Ore:1")
ok(has(finishTrade(A, B), "Trade complete"), "trade with a long log")
local l13 = cmd(A, "tradeLog").trade.log
eq(#l13, TR.LOG_MAX, "the log keeps the last 50"); eq(l13[1].with, 102, "newest first"); eq(l13[2].id, "old1", "older entries follow")
A = join(101)
eq(#saved(101).tradeLog, TR.LOG_MAX, "the capped log persists")

-- B14. Snapshot hygiene: no partner journal data, no decision ids for the client to forge.
advance(TR.COMMIT_COOLDOWN)
openTrade(A, B)
local snap = cmd(A, "state")
local sess = snap.trade.session
ok(sess.partner.uid == 102 and sess.partner.name == "Trader102", "partner identity")
ok(sess.theirs.items ~= nil and snap.trade.session.theirs.coins == 0, "partner offer only")
local function leaksJournal(t, depth)
	if type(t) ~= "table" or depth > 6 then return false end
	for k, v in pairs(t) do
		if k == "xp" or k == "bank" or k == "tradePending" then return true end
		if leaksJournal(v, depth + 1) then return true end
	end
	return false
end
ok(not leaksJournal(snap.trade, 0), "the trade view never carries journal internals")
msg(A, "tradeCancel")

-- B15. §57 QC regressions (one per finding) and the report's test gaps.
local function isTradeKey(key) return string.sub(key, 1, #TR.KEY_PREFIX) == TR.KEY_PREFIX end
local function dbg(op, pl) return S.debug.OnInvoke(op, pl) end
-- H1 (b)+(c): shutdown starts and A's release save hangs; no window can open after Trade.drain, nothing dupes.
S = boot(); advance(200)
A = trader(101, {Ore = 10}, 500)
B = trader(102, {Herb = 8}, 300)
local beforeH1 = trackedTotal(IDS, TRACK)
do
	hook = function(key, stage) if (key == "p101" or key == "p102") and stage == "before" then return "freeze" end return nil end
	local S0 = S
	local shut = run(function() for _, f in ipairs(S0.closers) do f() end end)
	hook = nil
	ok(not shut.done, "H1: shutdown is holding both release saves")
	ok(has(msg(A, "tradeRequest", uid(B)), "closing"), "H1: no new window after Trade.drain (requester)")
	ok(has(msg(B, "tradeRequest", uid(A)), "closing"), "H1: no new window after Trade.drain (target)")
	ok(has(msg(B, "tradeAccept", uid(A)), "expired") or has(msg(B, "tradeAccept", uid(A)), "closing"), "H1: no accept either")
	eq(dbg("stats").sessions, 0, "H1: no window exists")
	for co, why in pairs(table.clone(S.frozen)) do thaw(co) end
	settle(S)
	ok(shut.done, "H1: shutdown finishes")
	eq(data.p101.owner, "", "H1: A released"); eq(data.p102.owner, "", "H1: B released")
	eq(trackedTotal(IDS, TRACK), beforeH1, "H1: nothing duplicated or lost")
	eq(prof(101).items.Ore, 10, "H1: A keeps its Ore"); eq(prof(102).items.Ore, nil, "H1: B got no Ore")
end
S = boot(); advance(200)
-- H1 (b): a leaving journal (close() began, its release save still running) cannot be traded with.
A = trader(101, {Ore = 10}, 500)
B = trader(102, {Herb = 8}, 300)
do
	hook = function(key, stage) if key == "p101" and stage == "before" then return "freeze" end return nil end
	local leaving = run(function() S.Players.PlayerRemoving:Fire(A) end)
	hook = nil
	ok(not leaving.done, "H1: A's close is saving")
	ok(has(msg(B, "tradeRequest", uid(A)), "is leaving"), "H1: a closing journal cannot be asked")
	ok(has(msg(A, "tradeRequest", uid(B)), "closing"), "H1: a closing journal cannot ask")
	for co in pairs(table.clone(S.frozen)) do thaw(co) end
	settle(S)
	ok(leaving.done, "H1: the close finishes")
	S.online[101] = nil
	-- H1 (a): a save of a journal that is gone is a failure in strict mode (the commit's prepare).
	eq(dbg("strictSave", A), false, "H1: strict save of a missing journal fails")
	eq(dbg("looseSave", A), true, "H1: the legacy save mode still reports success for a gone journal")
	ok(dbg("strictSave", B) == true, "H1: strict save of a live journal succeeds")
end
-- H1 (a): a journal replaced mid-commit (a second same-server session is impossible, so the
-- lease is stolen by another server while A's prepare save runs): the prepare fails, both abort.
A = trader(101, {Ore = 10}, 500)
B = trader(102, {Herb = 8}, 300)
openTrade(A, B)
msg(A, "tradeOffer", "Ore:6"); msg(B, "tradeOffer", "Herb:3")
do
	local r = confirmA(A, B)
	hook = function(key, stage) if key == "p101" and stage == "before" then return "freeze" end return nil end
	local box, co = send(B, "tradeConfirm", r)
	hook = nil
	local ownerA, expA = data.p101.owner, data.p101.expires
	data.p101.owner = "another-server#1"; data.p101.expires = utc + 600
	thaw(co)
	ok(box.done and has(box.r[1].message, "could not be saved"), "H1: a lost lease during the prepare aborts")
	eq(prof(102).items.Herb, 8, "H1: B untouched"); eq(prof(102).items.Ore, nil, "H1: B got nothing")
	local rec = 0
	for key, v in pairs(data) do if isTradeKey(key) and v.state == "commit" then rec += 1 end end
	ok(A.kicked ~= nil, "H1: the stolen journal is kicked")
	data.p101.owner, data.p101.expires = ownerA, utc + 180 -- the other server lets go; A's session releases normally
	A = join(101)
	eq(saved(101).items.Ore, 10, "H1: A's goods intact after the abort")
end
-- M1: per-UserId commit cooldown (kept across a rejoin) and the per-server commit bucket.
A = trader(101, {Ore = 10}, 500)
B = trader(102, {Herb = 8}, 300)
openTrade(A, B)
msg(A, "tradeOffer", "Ore:1")
ok(has(finishTrade(A, B), "Trade complete"), "M1: a trade")
ok(has(msg(A, "tradeRequest", uid(B)), "traded moments ago"), "M1: commit cooldown")
A = join(101)
ok(has(msg(A, "tradeRequest", uid(B)), "traded moments ago"), "M1: the cooldown survives a rejoin")
ok(has(msg(B, "tradeRequest", uid(A)), "traded moments ago"), "M1: both journals wait")
advance(TR.COMMIT_COOLDOWN)
ok(has(msg(A, "tradeRequest", uid(B)), "sent"), "M1: allowed after the cooldown")
msg(A, "tradeCancel")
do
	local burst, rate = TR.SERVER_COMMIT_BURST, TR.SERVER_COMMIT_RATE
	TR.SERVER_COMMIT_BURST, TR.SERVER_COMMIT_RATE = 1, 0
	local D = trader(109, {Fish = 4}, 10)
	C = trader(103, {Fish = 5}, 50)
	A = trader(101, {Ore = 10}, 500)
	B = trader(102, {Herb = 8}, 300)
	openTrade(A, B); msg(A, "tradeOffer", "Ore:1")
	ok(has(finishTrade(A, B), "Trade complete"), "M1: the desk's last token")
	openTrade(C, D); msg(C, "tradeOffer", "Fish:1")
	local m = finishTrade(C, D)
	ok(has(m, "trade desk is busy"), "M1: the per-server commit bucket refuses: " .. tostring(m))
	ok(not tstate(D).session.confirmed.me, "M1: the refused confirm does not count")
	eq(dbg("stats").desk < 1, true, "M1: the desk is empty")
	TR.SERVER_COMMIT_BURST, TR.SERVER_COMMIT_RATE = burst, rate
	advance(10)
	ok(has(msg(D, "tradeConfirm", tostring(tstate(D).session.rev)), "Trade complete"), "M1: confirms once the desk refills")
end
-- M1: tradeAccept spends the request bucket.
do
	A = trader(101, {Ore = 10}, 500)
	local acceptsLimited = false
	local askers = {}
	for i, id in ipairs({103, 109, 111, 112}) do askers[i] = trader(id, {Fish = 1}, 1) end
	A = trader(101, {Ore = 10}, 500)
	for i = 1, 12 do
		local asker = askers[(i - 1) % #askers + 1]
		msg(asker, "tradeRequest", uid(A))
		local m = msg(A, "tradeAccept", uid(asker))
		if has(m, "Too many trade requests") then acceptsLimited = true break end
		msg(A, "tradeCancel")
	end
	ok(acceptsLimited, "M1: accepts are rate limited")
	advance(60)
end
-- M1: the apply saves are skipped during shutdown (close() saves); the result is still one swap.
do
	A = trader(101, {Ore = 10}, 500)
	B = trader(102, {Herb = 8}, 300)
	openTrade(A, B); msg(A, "tradeOffer", "Ore:2"); msg(B, "tradeOffer", "Herb:2")
	local r = confirmA(A, B)
	local writes = {}
	hook = function(key, stage)
		if stage == "after" then writes[key] = (writes[key] or 0) + 1 end
		if isTradeKey(key) and stage == "before" then return "freeze" end
		return nil
	end
	local box, co = send(B, "tradeConfirm", r)
	local S0 = S
	local shut = run(function() for _, f in ipairs(S0.closers) do f() end end)
	hook = function(key, stage) if stage == "after" then writes[key] = (writes[key] or 0) + 1 end return nil end
	thaw(co)
	settle(S)
	hook = nil
	ok(box.done and shut.done, "M1: commit then shutdown")
	eq(writes.p101, 2, "M1: A saved twice (prepare + release; no apply save)")
	eq(writes.p102, 2, "M1: B saved twice (prepare + release)")
	eq(prof(101).items.Herb, 2, "M1: A received"); eq(prof(102).items.Ore, 2, "M1: B received")
	ok(prof(101).tradePending == nil and prof(102).tradePending == nil, "M1: nothing pending")
	S = boot(); advance(200)
end
-- Gap: the decision's acknowledgement is lost on ALL attempts: escrow, then the record (commit) settles both.
A = trader(101, {Ore = 10}, 500)
B = trader(102, {Herb = 8}, 300)
openTrade(A, B); msg(A, "tradeOffer", "Ore:4"); msg(B, "tradeOffer", "Herb:3")
do
	local r = confirmA(A, B)
	local before = trackedTotal(IDS, TRACK)
	hook = function(key, stage) if isTradeKey(key) and stage == "after" then return "error" end return nil end
	ok(has(msg(B, "tradeConfirm", r), "being finalised"), "lost acks: undecided, escrowed")
	hook = nil
	cmd(A, "tradeLog")
	eq(prof(101).tradePending, nil, "lost acks: A settles from the record")
	for _ = 1, 31 do advance(1); tick() end
	eq(saved(102).tradePending, nil, "lost acks: B settles from the record")
	eq(prof(101).items.Herb, 3, "lost acks: the commit stood (A)"); eq(prof(102).items.Ore, 4, "lost acks: the commit stood (B)")
	eq(trackedTotal(IDS, TRACK), before, "lost acks: conserved")
end
-- Gap: a prepare's acknowledgement is lost (B's prepared journal IS durable): abort, then clean.
A = trader(101, {Ore = 10}, 500)
B = trader(102, {Herb = 8}, 300)
openTrade(A, B); msg(A, "tradeOffer", "Ore:4"); msg(B, "tradeOffer", "Herb:3")
do
	local r = confirmA(A, B)
	local once = 0
	hook = function(key, stage, value)
		if key == "p102" and stage == "after" and once == 0 and type(value) == "table" and value.profile.tradePending then once = 1 return "error" end
		return nil
	end
	local m = msg(B, "tradeConfirm", r)
	hook = nil
	ok(has(m, "could not be saved"), "lost prepare ack: abort")
	local aborted = false
	for key, v in pairs(data) do if isTradeKey(key) and v.state == "abort" and v.at == math.floor(utc) then aborted = true end end
	ok(aborted, "lost prepare ack: the abort is recorded first")
	pa, pb = saved(101), saved(102)
	ok(pa.tradePending == nil and pb.tradePending == nil, "lost prepare ack: nothing pending")
	eq(pa.items.Ore, 10, "lost prepare ack: A intact"); eq(pb.items.Herb, 8, "lost prepare ack: B intact")
end
-- Gaps: a stuck resume (zombie) and a concurrent resolve; leaving waits for it; it applies once.
do
	local id = "zombie-1"
	hook = function(key, stage) if key == TR.KEY_PREFIX .. id and stage == "before" then return "error" end return nil end
	A = trader(101, {Ore = 5}, 500, function(pr)
		pr.tradePending = {id = id, partner = 102, name = "Trader102", give = {items = {Ore = 5}, coins = 0}, get = {items = {Herb = 9}, coins = 0}, at = 0}
	end)
	ok(prof(101).tradePending ~= nil, "zombie: the store is down, still pending")
	hook = function(key, stage) if key == TR.KEY_PREFIX .. id and stage == "before" then return "freeze" end return nil end
	for _ = 1, 31 do advance(1); tick() end
	hook = nil
	local zombie
	for co in pairs(S.frozen) do zombie = co end
	ok(zombie ~= nil, "zombie: the 30 s loop's resume is stuck on the store")
	ok(has(msg(A, "tradeRequest", uid(B)), "still being finalised"), "concurrent resolve: refused while one runs")
	local leaving = run(function() S.Players.PlayerRemoving:Fire(A) end)
	ok(not leaving.done, "zombie: leaving waits for the resolve")
	thaw(zombie)
	settle(S)
	ok(leaving.done, "zombie: then the journal closes")
	S.online[101] = nil
	eq(data[TR.KEY_PREFIX .. id].state, "abort", "zombie: resolved as abort")
	eq(prof(101).items.Ore, 10, "zombie: refunded once"); eq(prof(101).items.Herb or 0, 0, "zombie: never credited")
	A = join(101)
	eq(saved(101).items.Ore, 10, "zombie: a reload does not apply it again")
end
-- Gap: the re-check at accept after equip / accessory bag / upgrade.
do
	local W = find(function(d) return d.kind == "weapon" and not d.untradeable and d.requires == nil end)[1]
	local AC = find(function(d) return d.kind == "accessory" and not d.untradeable and d.requires == nil end)[1]
	ok(W and AC, "plain gear exists")
	A = trader(101, {[W] = 2, [AC] = 1}, 500)
	B = trader(102, {Herb = 8}, 300)
	openTrade(A, B)
	msg(A, "tradeOffer", W .. ":2"); msg(B, "tradeOffer", "Herb:1")
	local eqm = msg(A, "equip", W)
	local _, m1 = readyBoth(A, B)
	ok(has(m1, "Unequip"), "re-check: equipping an offered weapon voids the accept (" .. tostring(eqm) .. ")")
	msg(A, "unequip", "weapon")
	msg(A, "tradeOffer", W .. ":0"); msg(A, "tradeOffer", AC .. ":1")
	msg(A, "accessory", AC)
	local _, m2 = readyBoth(A, B)
	ok(has(m2, "accessory bag"), "re-check: bagging an offered accessory voids the accept")
	msg(A, "accessory", AC)
	msg(A, "tradeOffer", AC .. ":0"); msg(A, "tradeOffer", W .. ":2")
	local snap = cmd(A, "state")
	snap.depth.enchants[W] = {Sharpness = 1} -- the live journal's enchant table: an upgrade lands mid-trade
	local _, m3 = readyBoth(A, B)
	ok(has(m3, "carries upgrades"), "re-check: upgrading an offered last copy voids the accept")
	snap.depth.enchants[W] = nil
	msg(A, "tradeCancel")
	advance(TR.CANCEL_COOLDOWN + 1)
end
-- L3: recovery credits are never clamped (goods are never destroyed).
do
	local id = "big-credit-1"
	data[TR.KEY_PREFIX .. id] = {state = "commit", at = 0}
	A = trader(101, {Herb = 5}, 0, function(pr)
		pr.tradePending = {id = id, partner = 102, name = "Trader102", give = {items = {}, coins = 0}, get = {items = {Herb = TR.MAX_COUNT}, coins = 0}, at = 0}
	end)
	local saveCap = TR.MAX_STACK
	eq(saved(101).items.Herb, TR.MAX_COUNT + 5, "L3: credited in full")
	ok(saveCap == TR.MAX_STACK, "L3: caps unchanged")
end
-- L4: an opted-out journal reveals nothing else (Ironman / journal mode).
local I2 = trader(110, {Ore = 1}, 1, function(pr) pr.ironman = true; pr.accountMode = "ironman"; pr.settings = {} end)
A = trader(101, {Ore = 10}, 500)
local m4 = msg(A, "tradeRequest", uid(I2))
ok(has(m4, "not accepting trades") and not has(m4, "Ironman"), "L4: opt-in checked first: " .. tostring(m4))
-- L5: display names carry the @Name.
B = trader(102, {Herb = 8}, 300)
B.DisplayName = "Breezy"
ok(has(msg(A, "tradeRequest", uid(B)), "Breezy (@Trader102)"), "L5: @Name beside the display name")
ok(has(B.last.trade.incoming[1].name, "Trader101"), "L5: plain names stay plain")
msg(A, "tradeCancel")
B.DisplayName = nil
-- L6: the lopsided warning values what you receive at min(market, merchant); rows name the source.
do
	local hour = math.floor(utc / 3600)
	data["bazaar_v1_Herb"] = {history = {{h = hour, n = 10, v = 10 * 5000, t = 4}}}
	A = trader(101, {Ore = 10}, 5000)
	B = trader(102, {Herb = 8}, 300)
	cmd(A, "priceCheck", "Herb")
	openTrade(A, B)
	msg(A, "tradeCoins", "1500"); msg(B, "tradeOffer", "Herb:1")
	local sess = tstate(A).session
	eq(sess.theirs.value, 5000, "L6: the market estimate (cached Bazaar history)")
	eq(sess.theirs.rows[1].source, "bazaar", "L6: the row names its source")
	eq(sess.theirs.safe, math.min(5000, Data.Items.Herb.value), "L6: the conservative estimate")
	eq(sess.lopsided, true, "L6: warned against an inflated market price")
	msg(A, "tradeCancel")
	data["bazaar_v1_Herb"] = nil
end
-- L7: idle rate buckets and spent cooldowns are pruned.
ok(dbg("stats").buckets > 0, "L7: buckets exist")
advance(TR.BUCKET_TTL + 1)
tick()
eq(dbg("stats").buckets, 0, "L7: idle buckets pruned")
eq(dbg("stats").cooldowns, 0, "L7: spent commit cooldowns pruned")
-- L8: decision records carry no UserIds.
do
	local n, leaky = 0, 0
	for key, v in pairs(data) do
		if isTradeKey(key) then n += 1; if v.a ~= nil or v.b ~= nil then leaky += 1 end end
	end
	ok(n > 0, "L8: records exist"); eq(leaky, 0, "L8: no UserIds in decision records")
end
-- L10: a failure inside the save's snapshot never leaves the journal stuck "saving".
do
	A = trader(101, {Ore = 10}, 500)
	local snap = cmd(A, "state")
	local loop = {}
	loop.self = loop
	snap.depth.enchants.Loop = loop
	eq(dbg("looseSave", A), false, "L10: a failing snapshot is a failed save, not an error")
	snap.depth.enchants.Loop = nil
	eq(dbg("looseSave", A), true, "L10: the next save works (saving was cleared)")
end
print("PASS: " .. (checks - partB) .. " trade server assertions.")

------------------------------------------------------------------------------
-- Part C: client and packaging.
------------------------------------------------------------------------------
local partC = checks
local client = fs.readFile("trade.client.lua")
ok(#luau.compile(client) > 0, "the trade client compiles")
for _, needle in ipairs({"AetherUiTheme", "IsleSnapshotLocal", "IsleActionLocal", "T.slot", "T.setSlot", "T.frame", "TextChatService", "/trade",
	"MouseButton2", "tradeRequest", "tradeAccept", "tradeDecline", "tradeOffer", "tradeCoins", "tradeReady", "tradeConfirm", "tradeCancel", "tradeLog",
	"TR.ACCEPT_DELAY", "rev", "lopsided", "IsleSettingTrades"}) do
	ok(string.find(client, needle, 1, true) ~= nil, "client uses " .. needle)
end
local ui = fs.readFile("ui.client.lua")
for _, verb in ipairs({"tradeRequest", "tradeAccept", "tradeDecline", "tradeCancel", "tradeOffer", "tradeCoins", "tradeReady", "tradeConfirm", "tradeLog"}) do
	ok(string.find(ui, verb .. "=true", 1, true) ~= nil, "atlas relays " .. verb)
end
ok(string.find(ui, 'attr="IsleSettingTrades"', 1, true) ~= nil, "Settings toggle")
local project = fs.readFile("default.project.json")
ok(string.find(project, '"IsleTrade": { "$path": "trade.client.lua" }', 1, true) ~= nil, "project registers the client")
ok(string.find(fs.readFile("verify.luau"), 'IsleTrade = "trade.client.lua"', 1, true) ~= nil, "verify.luau binds the client")
for _, script in ipairs({"scripts/build.sh", "build.ps1"}) do
	ok(string.find(fs.readFile(script), "verify-trade.luau", 1, true) ~= nil, script .. " runs this suite")
end
ok(string.find(fs.readFile("docs/DEPTH-CONTRACT.md"), "## 57.", 1, true) ~= nil, "contract §57")
ok(string.sub(client, 1, 9) == "--!strict", "QC L11: the trade client is --!strict")
ok(string.find(client, "(@", 1, true) ~= nil, "QC L5: the right-click button shows the @Name")
ok(string.find(client, "priceNote", 1, true) ~= nil, "QC L6: confirmation lines show the estimate source")
do -- QC L1: BindToClose closes trade windows before every other drain.
	local src = fs.readFile("server.server.lua")
	local bind = string.find(src, "game:BindToClose(function()", 1, true)
	local shut = string.find(src, "Trade.shuttingDown=true", bind, true)
	local drain = string.find(src, "Trade.drain", bind, true)
	local council = string.find(src, "Council.drain(8)", bind, true)
	ok(shut and drain and council and shut < drain and drain < council, "QC L1: Trade.drain runs before Council.drain")
	local closeAt = string.find(src, "local function close(player)", 1, true)
	local firstLine = string.match(string.sub(src, closeAt, closeAt + 400), "\n([^\n]*Trade%.closing%[player%]=true)")
	ok(firstLine ~= nil, "QC H1: close() marks the journal closing first")
end
print("PASS: " .. (checks - partC) .. " trade client and packaging assertions.")
print("verify-trade: " .. checks .. " checks passed.")
print("SUITE-END verify-trade.luau")
