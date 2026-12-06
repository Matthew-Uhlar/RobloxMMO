-- Sky Surges (§63): hourly server-wide skill events.
-- Part A: the pure rules (GameData "Sky Surges" section): the schedule
--   (determinism across module loads, the 8-event rotation, windows, the
--   epoch), lit nodes and gusts, the XP uplift cap with festivals, capped bonus
--   yields, scoring with the anti-AFK minute cap / active-minute rule, tiers,
--   settlement (ranks, goal, lanterns, raffle), the Event Exchange's no-mint and
--   stat-budget rules, migration, the live attribute, toasts, the Surge Warden,
--   the HUD view and VFX budgets.
-- Part B: server.server.lua instances on one DataStore double (shared clock):
--   every event's lifecycle (soon / start / active / bell), scoring through real
--   §42 strikes and the combat kill bridge, the XP uplift and bonus items, the
--   minute cap, idle and burst players, tag-along kills, shared goals, waves and
--   the Sundered Champion, tiers / ranks paid once, a leave and a server hop,
--   a server shutdown mid-surge, the Event Exchange and persistence.
-- Part C: combat.server.lua's logic (incursion respawns, the Champion marker,
--   the kill payload). Part D: client / packaging checks.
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
local SG = Data.Surges
local checks = 0
local function eq(actual, expected, case)
	assert(actual == expected, case .. " expected " .. tostring(expected) .. ", got " .. tostring(actual))
	checks += 1
end
local function ok(cond, case) assert(cond, case); checks += 1 end
local function has(text, part) return type(text) == "string" and string.find(text, part, 1, true) ~= nil end
local function copy(value)
	if type(value) ~= "table" then return value end
	local out = {}
	for k, v in value do out[k] = copy(v) end
	return out
end

------------------------------------------------------------------------------
-- Part A: rules
------------------------------------------------------------------------------
ok(type(SG) == "table" and #SG.Events == 8, "eight surge events")
local fam = {}
for _, e in ipairs(SG.Events) do fam[e.family] = (fam[e.family] or 0) + 1 end
for _, f in ipairs(SG.Families) do eq(fam[f], 2, "two events for " .. f) end
local names = {}
for _, e in ipairs(SG.Events) do
	ok(not names[e.name] and #e.blurb > 20, "named and described: " .. e.id)
	names[e.name] = true
	ok(e.xpMult >= 1 and e.xpMult <= SG.XP_CAP, e.id .. ": XP uplift within +25 %")
	ok(SG.expectedExtra(e) <= SG.YIELD_UPLIFT_CAP + 1e-9, e.id .. ": expected bonus items per break within the cap (" .. SG.expectedExtra(e) .. ")")
	ok(SG.Vfx.Looks[e.vfx] ~= nil, e.id .. ": a VFX look")
	ok(e.family == "Combat" and e.skill == "Combat" or Data.ResourceTiers[e.skill] ~= nil, e.id .. ": a gathering skill or combat")
end
for _, id in ipairs({"VeinRush", "DelversRaffle", "GaleHarvest", "HeartwoodBloom", "SkyShoal", "LanternTide", "SunderedIncursion", "BountyHunt"}) do
	ok(SG.EventById[id] ~= nil, "event " .. id)
end
-- Schedule determinism: a second fresh module load agrees everywhere.
local Data2 = load("shared/GameData.lua")
local SG2 = Data2.Surges
for i = 0, 3999 do
	local t = SG.EPOCH + i * 977 + 13
	local a, b = SG.at(t), SG2.at(t)
	if a.k ~= b.k or a.id ~= b.id or a.active ~= b.active or a.starts ~= b.starts or a.region ~= b.region or a.bounty ~= b.bounty then
		error("schedule differs at " .. t)
	end
end
checks += 1
-- Rotation: every 8-surge cycle plays all eight; never the same event twice in a row.
local prev = nil
for k = 0, 2399 do
	local w = SG.window(k)
	ok(w.id ~= prev, "no event twice in a row (k " .. k .. ")")
	prev = w.id
	if k % 8 == 7 then
		local seen = {}
		for j = k - 7, k do seen[SG.window(j).id] = true end
		local n = 0
		for _ in pairs(seen) do n += 1 end
		eq(n, 8, "cycle " .. (k // 8) .. " plays every event")
	end
	eq(w.ends - w.starts, SG.DURATION, "20-minute window")
	eq(w.starts, SG.EPOCH + k * 3600 + SG.OFFSET, "one surge an hour")
	if w.event.kind == "incursion" then ok(table.find(SG.INCURSION_REGIONS, w.region) ~= nil, "incursion region") end
	if w.event.kind == "bounty" then ok(Data.Monsters[w.bounty] ~= nil and Data.Monsters[w.bounty].region ~= nil, "bounty creature") end
end
-- Window edges.
do
	local w = SG.window(42)
	local at = SG.at(w.starts - 1)
	ok(not at.active and at.soon and at.k == 42, "one second before: soon")
	at = SG.at(w.warn - 1)
	ok(not at.active and not at.soon and at.k == 42, "before the warning: quiet")
	at = SG.at(w.starts)
	ok(at.active and at.k == 42 and at.next.k == 43, "the bell opens it")
	at = SG.at(w.ends - 1)
	ok(at.active and at.k == 42, "last second active")
	at = SG.at(w.ends)
	ok(not at.active and at.k == 43 and not at.soon, "closed at its end; the next named")
	at = SG.at(SG.EPOCH - 5000)
	ok(not at.active and not at.soon and at.k == 0 and at.next.k == 0 and at.id == SG.window(0).id, "nothing runs before the epoch (the first surge is named)")
	ok(SG.at(SG.window(0).warn + 1).soon, "the first surge is announced")
	eq(SG.minuteOf(w, w.starts), 0, "minute 0")
	eq(SG.minuteOf(w, w.ends - 1), SG.MINUTES - 1, "last minute")
end
-- Lit nodes: shares close to the event's; both sides compute the same answer; gusts a third of the time.
for _, id in ipairs({"VeinRush", "HeartwoodBloom", "SkyShoal"}) do
	local e = SG.EventById[id]
	local k = 0
	while SG.window(k).id ~= id do k += 1 end
	local lit = 0
	for x = 1, 4000 do if SG.lit(k, SG.nodeKey(x * 2, 77), SG.window(k).starts, e) then lit += 1 end end
	ok(math.abs(lit / 4000 - e.litShare) < 0.03, id .. ": lit share " .. lit / 4000)
	ok(SG.lit(k, SG.nodeKey(10, 20), SG.window(k).starts) == SG2.lit(k, SG2.nodeKey(10, 20), SG2.window(k).starts), id .. ": lit agrees across loads")
	local moved = 0
	for x = 1, 400 do
		local key = SG.nodeKey(x * 2, 5)
		if SG.lit(k, key, SG.window(k).starts) ~= SG.lit(k, key, SG.window(k).starts + SG.LIT_SLOT) then moved += 1 end
	end
	ok(moved > 40, id .. ": lit nodes move every slot")
end
ok(not SG.lit(0, 1, 0, SG.EventById.DelversRaffle), "only lit events light nodes")
local gusts = 0
for t = SG.EPOCH, SG.EPOCH + SG.GUST_CYCLE * 100 - 1 do if SG.gust(t) then gusts += 1 end end
eq(gusts, SG.GUST_LEN * 100, "gusts blow a third of the time")
-- XP uplift cap (with any festival multiplier).
for _, e in ipairs(SG.Events) do
	for _, fest in ipairs({1, 1.1, 1.2, 1.25, 1.5, 2}) do
		local m = SG.xpMult(e, fest)
		ok(m >= 1 and m * fest <= math.max(fest, SG.XP_CAP) + 1e-9, e.id .. ": total XP multiplier ≤ max(festival, 1.25) at festival " .. fest)
	end
	eq(SG.xpMult(e, 1), e.xpMult, e.id .. ": full uplift without a festival")
end
eq(SG.xpMult(nil, 1), 1, "no surge, no uplift")
-- Break outcomes: points, at most YIELD_CAP bonus items, never for another skill.
do
	local rolls = {0.01, 0.3, 0.6, 0.99}
	for _, e in ipairs(SG.Events) do
		for skill, tiers in pairs(Data.ResourceTiers) do
			for _, r in ipairs(tiers) do
				for _, lit in ipairs({false, true}) do
					for _, gust in ipairs({false, true}) do
						for _, rv in ipairs(rolls) do
							local o = SG.breakOutcome(e, r, lit, gust, function() return rv end)
							local n = 0
							for id, c in pairs(o.extra) do n += c; ok(Data.Items[id] ~= nil, "bonus item exists") end
							ok(n <= SG.YIELD_CAP, e.id .. " " .. r.id .. ": ≤ 1 bonus item")
							if skill ~= e.skill then ok(o.points == 0 and n == 0, e.id .. ": another skill scores nothing") end
						end
					end
				end
			end
		end
	end
	local ore = Data.ResourceTiers.Mining[1]
	eq(SG.breakOutcome(SG.EventById.VeinRush, ore, false, false, function() return 0 end).points, 2, "a dark vein: 1 + tier")
	local litO = SG.breakOutcome(SG.EventById.VeinRush, ore, true, false, function() return 0.99 end)
	ok(litO.points == 4 and litO.extra.Ore == 1, "a lit vein: double points, +1 ore")
	local glass = Data.ResourceTiers.Fishing[2]
	local shoal = SG.breakOutcome(SG.EventById.SkyShoal, Data.ResourceTiers.Fishing[1], true, false, function() return 0.01 end, {level = glass.level, rod = glass.tool})
	ok(shoal.extra.Glassfin == 1, "a shoal's rare catch is the next tier fish")
	-- QC M6: never a fish above the angler's level or rod.
	local low = SG.breakOutcome(SG.EventById.SkyShoal, Data.ResourceTiers.Fishing[1], true, false, function() return 0.01 end, {level = glass.level - 1, rod = 9})
	ok(low.extra.Fish == 1 and low.extra.Glassfin == nil, "QC M6: below the upgraded fish's level, the bonus is the same fish")
	local norod = SG.breakOutcome(SG.EventById.SkyShoal, Data.ResourceTiers.Fishing[1], true, false, function() return 0.01 end, {level = 99, rod = glass.tool - 1})
	ok(norod.extra.Fish == 1, "QC M6: below the upgraded fish's rod tier, the same fish")
	local gustO = SG.breakOutcome(SG.EventById.GaleHarvest, Data.ResourceTiers.Woodcutting[1], false, true, function() return 0.1 end)
	ok(gustO.extra.Timber == 1, "a gust knocks a bonus log")
	eq(next(SG.breakOutcome(SG.EventById.GaleHarvest, Data.ResourceTiers.Woodcutting[1], false, false, function() return 0.1 end).extra), nil, "no gust, no bonus log")
	local lan = SG.breakOutcome(SG.EventById.LanternTide, Data.ResourceTiers.Fishing[1], false, false, function() return 0.1 end)
	ok(lan.lantern and lan.points == 2 + 4 and next(lan.extra) == nil, "a netted lantern: +4 points, no extra item")
	-- Empirical uplift over many uniform breaks stays within the cap.
	for _, e in ipairs(SG.Events) do
		if e.family ~= "Combat" then
			local tiers = Data.ResourceTiers[e.skill]
			local k = 0
			while SG.window(k).id ~= e.id do k += 1 end
			local w = SG.window(k)
			local extra, n = 0, 0
			local seed = 7
			local function rnd() seed = (seed * 16807) % 2147483647; return seed / 2147483647 end
			for i = 1, 6000 do
				local t = w.starts + (i % SG.DURATION)
				local lit = SG.lit(k, SG.nodeKey(i * 6, i % 97), t, e)
				local o = SG.breakOutcome(e, tiers[(i % #tiers) + 1], lit, SG.gust(t), rnd)
				for _, c in pairs(o.extra) do extra += c end
				n += 1
			end
			ok(extra / n <= SG.YIELD_UPLIFT_CAP + 0.02, e.id .. ": measured bonus items per break " .. extra / n)
		end
	end
end
-- Kill points.
do
	local inc = nil
	local k = 0
	while true do local w = SG.window(k); if w.event.kind == "incursion" then inc = w break end; k += 1 end
	local inRegion, outRegion
	for id, m in pairs(Data.Monsters) do
		if m.region == inc.region and not inRegion then inRegion = id end
		if m.region ~= inc.region and m.region and not outRegion then outRegion = id end
	end
	ok(SG.killPoints(inc, inRegion, Data.Monsters[inRegion]) > 0, "an incursion-region kill scores")
	eq(SG.killPoints(inc, outRegion, Data.Monsters[outRegion]), 0, "a kill elsewhere scores nothing")
	eq(SG.killPoints(inc, inRegion, Data.Monsters[inRegion], true), SG.CHAMPION_POINTS, "the Champion")
	local bw
	k = 0
	while true do local w = SG.window(k); if w.event.kind == "bounty" then bw = w break end; k += 1 end
	local bm = Data.Monsters[bw.bounty]
	ok(SG.killPoints(bw, bw.bounty, bm) == 3 * (2 + bm.level // 10), "a bounty kill scores triple")
	eq(SG.killPoints(SG.window(0), inRegion, Data.Monsters[inRegion]), 0, "gathering surges ignore kills")
	eq(SG.killPoints(bw, bw.bounty, bm, true), 0, "no Champion outside an incursion")
end
-- Scoring: the minute cap, the window, the total cap, active minutes.
do
	local w = SG.window(5)
	local cur = SG.newEntry(w)
	eq(SG.addPoints(cur, w, 10, w.starts - 1), 0, "nothing before the bell")
	eq(SG.addPoints(cur, w, 10, w.ends), 0, "nothing after it")
	eq(SG.addPoints(cur, SG.window(6), 10, SG.window(6).starts + 5), 0, "never into another surge's entry")
	local got = 0
	for i = 1, 30 do got += SG.addPoints(cur, w, 4, w.starts + i) end
	eq(got, SG.MINUTE_CAP, "one minute caps at " .. SG.MINUTE_CAP)
	eq(SG.activeMinutes(cur.m), 1, "one active minute")
	eq(SG.tierFor(cur.s, SG.activeMinutes(cur.m)), nil, "a one-minute burst earns no tier")
	for m = 1, 3 do SG.addPoints(cur, w, 10, w.starts + m * 60 + 1) end
	eq(SG.activeMinutes(cur.m), 4, "four active minutes")
	eq(SG.tierFor(cur.s, 4).id, "Participant", "Participant at 30+ points over 4 minutes")
	eq(SG.addPoints(cur, w, 50, w.starts + 600, true), 50, "free points skip the minute cap")
	local full = SG.newEntry(w)
	for m = 0, SG.MINUTES - 1 do for s = 0, 59, 3 do SG.addPoints(full, w, 9, w.starts + m * 60 + s) end end
	eq(full.s, SG.MINUTE_CAP * SG.MINUTES, "a whole surge of perfect play")
	SG.addPoints(full, w, 999, w.ends - 1, true)
	eq(full.s, SG.SCORE_CAP, "the total cap")
	eq(SG.activeMinutes(full.m), SG.MINUTES, "every minute active")
	eq(SG.tierFor(full.s, SG.MINUTES).id, "Champion", "the top tier")
	eq(SG.tierFor(299, 20).id, "Contributor", "points gate the tier")
	eq(SG.tierFor(1000, 11).id, "Contributor", "active minutes gate the tier")
	local need = SG.nextNeed(40, 4)
	ok(need.tier == "Contributor" and need.points == 80 and need.minutes == 4, "the next tier's need")
	eq(SG.nextNeed(999, 20), nil, "nothing above the top")
	ok(SG.Tiers[3].min <= SG.MINUTE_CAP * SG.Tiers[3].minutes, "every tier reachable inside its minutes")
end
-- Settlement.
do
	local k = 0
	while SG.window(k).id ~= "VeinRush" do k += 1 end
	local w = SG.window(k)
	local idle = SG.newEntry(w)
	local nothing = SG.settle(idle, {uid = 1, skillLevel = 50})
	ok(nothing.tier == nil and nothing.tokens == 0 and next(nothing.items) == nil, "idle: nothing at all")
	local cur = {k = k, e = "VeinRush", s = 130, m = 255, l = 0}
	local paid = SG.settle(cur, {uid = 2, skillLevel = 31})
	ok(paid.tier == "Contributor" and paid.tokens == 6 and paid.items.SunsteelOre == 12, "Contributor: tokens + the best ore you can mine")
	local ranked = SG.settle(cur, {uid = 2, rank = 1, skillLevel = 31})
	eq(ranked.tokens, 6 + SG.TOP_BONUS[1], "first on the server")
	eq(SG.settle(cur, {uid = 2, rank = 4, skillLevel = 31}).tokens, 6, "no bonus past third")
	cur.goal = true
	eq(SG.settle(cur, {uid = 2, skillLevel = 31}).tokens, 6 + SG.GOAL_BONUS, "the shared goal")
	local lk = 0
	while SG.window(lk).id ~= "LanternTide" do lk += 1 end
	local lan = SG.settle({k = lk, e = "LanternTide", s = 40, m = 15, l = 100}, {uid = 3, skillLevel = 1})
	eq(lan.lanternTokens, SG.LANTERN_TOKEN_CAP, "lantern tokens capped")
	ok(SG.settle({k = lk, e = "LanternTide", s = 40, m = 15, l = 100}, {uid = 3}).tier ~= nil, "lantern entries take a tier")
	local rk = 0
	while SG.window(rk).id ~= "DelversRaffle" do rk += 1 end
	local raf = {k = rk, e = "DelversRaffle", s = 400, m = 2 ^ 20 - 1, l = 0}
	local r1, r2 = SG.settle(raf, {uid = 77, skillLevel = 1}), SG.settle(raf, {uid = 77, skillLevel = 1})
	eq(r1.tickets, SG.EventById.DelversRaffle.ticketCap, "tickets capped")
	eq(r1.tokens, r2.tokens, "raffle draws are deterministic per journal (no reroll)")
	eq(#r1.prizes, r1.tickets, "one prize per ticket")
	local spread = {}
	for uid = 1, 400 do local p = SG.rafflePrize(rk, uid, 1); spread[p.kind .. p.n] = true end
	ok(spread.tokens1 and spread.tokens2 and spread.material3 and spread.tokens5, "every raffle prize drawn somewhere")
	ok(SG.maxTokens() <= 80, "one surge pays at most " .. SG.maxTokens() .. " tokens")
	eq(SG.material(SG.EventById.SunderedIncursion, 99), "ArcaneDust", "combat surges pay Arcane Dust")
	eq(SG.material(SG.EventById.GaleHarvest, 1), "Timber", "a new forester gets Meadow Timber")
end
-- The Event Exchange: no coin mint, no stat power beyond the tier, no token item.
do
	ok(Data.Items.SurgeToken == nil, "Surge Tokens are a journal currency, never an item")
	for _, e in ipairs(SG.Shop) do
		ok(e.tokens >= 1, e.id .. ": priced")
		if e.kind == "item" then
			local def = Data.Items[e.item]
			ok(def ~= nil, e.id .. ": a real item")
			ok(def.value * e.amount <= e.tokens * SG.TOKEN_VALUE / 1.3 + 1e-9, e.id .. ": sells for no more than tokens × value / 1.3")
		else
			ok(SG.TitleById[e.title] ~= nil, e.id .. ": a title")
		end
		ok(#SG.offerLabel(e) <= 80, e.id .. ": label fits a dialogue button")
	end
	local groups = {}
	for _, e in ipairs(SG.Shop) do groups[e.group] = true end
	ok(groups.cosmetics and groups.tools and groups.consumables, "cosmetics, tools and consumables")
	for _, t in ipairs(SG.ToolDefs) do
		local d = Data.Items[t.id]
		ok(d and d.kind == "tool" and d.toolKind == t.kind and d.toolTier == SG.TOOL_TIER, t.id .. ": a tier " .. SG.TOOL_TIER .. " tool")
		for id, other in pairs(Data.Items) do
			if other.kind == "tool" and other.toolKind == t.kind and other.toolTier == SG.TOOL_TIER and other ~= d then
				for stat, v in pairs(d.stats) do ok(v <= (other.stats[stat] or 0), t.id .. " " .. stat .. " ≤ " .. id) end
			end
			if other.kind == "tool" and other.toolKind == t.kind and (other.toolTier or 0) > SG.TOOL_TIER then
				for stat, v in pairs(d.stats) do ok(v <= (other.stats[stat] or math.huge), t.id .. " below the next tier (" .. id .. ")") end
			end
		end
		ok(d.requires and next(d.requires) ~= nil, t.id .. ": the tier's skill requirement")
	end
	for _, e in ipairs(SG.Shop) do
		if e.group == "consumables" then ok(Data.Items[e.item].kind == "consumable" and not Data.Items[e.item].surge and Data.Recipes[e.item] ~= nil, e.id .. ": an existing brewable consumable") end
	end
end
-- Migration.
do
	local fresh = SG.migrate(nil)
	ok(fresh.v == SG.VERSION and fresh.tokens == 0 and fresh.cur == nil and #fresh.paid == 0, "a fresh record")
	local k = 0
	while SG.window(k).id ~= "VeinRush" do k += 1 end
	local m = SG.migrate({tokens = -4, earned = "x", cur = {k = k, e = "VeinRush", s = 99999, m = -1, l = 5000, goal = "yes"},
		paid = {100, 100, 200, "x", 3.5, -1}, tiers = {Participant = 3, Fake = 9}, titles = {Surgerider = true, Nope = true, Stormchaser = "x"},
		title = "Nope", history = {{k = 1, e = "VeinRush", s = 5, t = "Champion", tk = 3}, {e = "Nope"}, "x"}})
	ok(m.tokens == 0 and m.earned == 0, "negative / malformed currency → 0")
	ok(m.cur and m.cur.s == SG.SCORE_CAP and m.cur.m == 0 and m.cur.l == 999 and m.cur.goal == nil, "entry bounded")
	ok(#m.paid == 2 and m.paid[1] == 100 and m.paid[2] == 200, "paid keys deduped, whole numbers only")
	ok(m.tiers.Participant == 3 and m.tiers.Fake == nil, "known tiers only")
	ok(m.titles.Surgerider and not m.titles.Nope and not m.titles.Stormchaser and m.title == nil, "known, owned titles only")
	ok(#m.history == 1 and m.history[1].t == "Champion", "history sanitised")
	eq(SG.migrate({cur = {k = k, e = "SkyShoal", s = 5}}).cur, nil, "an entry naming the wrong event is dropped")
	eq(SG.migrate({cur = {k = k, e = "VeinRush", s = 5}, paid = {k}}).cur, nil, "an entry already paid is dropped")
	local many = {}
	for i = 1, 60 do many[i] = i end
	eq(#SG.migrate({paid = many}).paid, SG.PAID_MAX, "paid keys bounded")
	local again = SG.migrate(SG.migrate({tokens = 12, titles = {SurgeEye = true}, title = "SurgeEye"}))
	ok(again.tokens == 12 and again.title == "SurgeEye", "migration is idempotent")
end
-- Live attribute.
do
	local s = {k = 9, e = "SunderedIncursion", phase = "champion", progress = 180, goal = 180, wave = 3, n = 2, region = "Quarry"}
	local parsed = SG.parse(SG.encode(s))
	ok(parsed and parsed.k == 9 and parsed.phase == "champion" and parsed.region == "Quarry" and parsed.bounty == nil and parsed.goal == 180, "encode ↔ parse")
	for _, bad in ipairs({nil, 5, "", "2|1|VeinRush|active|0|1|0|0||", "1|x|VeinRush|active|0|1|0|0||", "1|1|Nope|active|0|1|0|0||", "1|1|VeinRush|party|0|1|0|0||", string.rep("x", 300)}) do
		eq(SG.parse(bad), nil, "malformed attribute ignored: " .. tostring(bad))
	end
end
-- Toasts.
do
	local F = Data.Features
	ok(has(F.announceText({kind = "surge", phase = "soon", event = "VeinRush", left = 120}).head, "SKY SURGE IN 2:00"), "the countdown toast")
	ok(has(F.announceText({kind = "surge", phase = "start", event = "GaleHarvest"}).head, "GALE HARVEST"), "the start toast")
	ok(has(F.announceText({kind = "surge", phase = "reward", event = "VeinRush", tier = "Contributor", tokens = 11, rank = 1}).body, "#1 on this server"), "the reward toast")
	ok(has(F.announceText({kind = "surge", phase = "reward", event = "VeinRush"}).body, "No reward"), "the no-reward toast explains why")
	ok(has(F.announceText({kind = "surge", phase = "champion", event = "SunderedIncursion", where = "Quarry"}).head, "CHAMPION"), "the champion toast")
	ok(F.ANNOUNCE_PRIORITY.surge == true, "surge toasts survive a full queue")
	ok(has(F.announceText({kind = "skill", skill = "Mining", level = 2}).head, "SKILL LEVEL UP"), "older toasts pass through")
end
-- The Surge Warden.
do
	local T, RA = Data.Townsfolk, Data.RegionArt
	ok(T.NPCs[SG.NPC] and RA.FolkByRole[SG.NPC] and table.find(T.RegionFolkOrder, SG.NPC), "the Surge Warden stands in Compass Quay")
	local buys = 0
	for _, node in pairs(T.NPCs[SG.NPC].nodes) do
		for _, o in ipairs(node.options) do if o.verb == "surgeBuy" then buys += 1; ok(T.Verbs.surgeBuy.item[o.item], "whitelisted offer " .. o.item) end end
	end
	eq(buys, #SG.Shop, "every offer is on the Warden's ledger")
end
-- HUD view and VFX rules.
do
	local k = 0
	while SG.window(k).id ~= "BountyHunt" do k += 1 end
	local w = SG.window(k)
	eq(SG.hudView({}, nil, w.warn - 10), nil, "no panel when quiet")
	local soon = SG.hudView({}, nil, w.warn + 5)
	ok(soon and soon.soon and not soon.active and soon.timer == "1:55", "the countdown before the bell")
	local v = SG.hudView({cur = {k = k, s = 45, m = 31}}, {k = k, phase = "active", progress = 50, goal = 200, wave = 0, n = 3}, w.starts + 100)
	ok(v.active and v.score == 45 and v.minutes == 5 and v.tier == "Participant" and math.abs(v.frac - 0.25) < 1e-9 and has(v.where, "Bounty"), "the live panel")
	ok(v.need.tier == "Contributor", "the next tier")
	local stale = SG.hudView({cur = {k = k - 1, s = 999, m = 1}}, nil, w.starts + 100)
	eq(stale.score, 0, "an old entry never shows on a new surge")
	local hi, bal, lite, perf = SG.Vfx.budget("High", false), SG.Vfx.budget("Balanced", false), SG.Vfx.budget("High", true), SG.Vfx.budget("Performance", false)
	for _, key in ipairs({"highlights", "emitters", "lights", "radius"}) do
		ok(hi[key] >= bal[key] and bal[key] >= lite[key] and lite[key] >= perf[key], "budget " .. key .. " falls by tier")
		eq(perf[key], 0, "Performance draws nothing: " .. key)
	end
	ok(lite.lights <= 1 and lite.highlights <= 4, "phones: one light, four highlights")
	local rm = SG.Vfx.rules(true, true)
	ok(not rm.particles and not rm.pulse and not rm.flash, "reduced motion: colour only")
	local nf = SG.Vfx.rules(false, false)
	ok(nf.particles and nf.pulse and not nf.flash, "Flashing effects off: no flash")
	ok(SG.Vfx.rules(false, nil).flash, "flashing by default")
end
-- QC fix round (pure rules): one regression per finding.
do
	-- H1: the surge tools are bound (untradeable, value 1); unique offers tracked on the journal; brew cap.
	for _, t in ipairs(SG.ToolDefs) do
		local d = Data.Items[t.id]
		ok(d.untradeable == true and d.value == 1, "QC H1: " .. t.id .. " is bound (untradeable, value 1)")
		ok(not Data.Trade.tradeable(t.id, Data.Items) and has(Data.Trade.itemRefusal(t.id, Data.Items), "bound"), "QC H1: " .. t.id .. " refused by direct trade")
		ok(SG.ShopById[t.id].unique, "QC H1: one per journal")
	end
	local mb = SG.migrate({bought = {SurgeglassPickaxe = true, ProspectorsBrew = true, Nope = true}, brews = {c = 7, n = 99}})
	ok(mb.bought.SurgeglassPickaxe and mb.bought.ProspectorsBrew == nil and mb.bought.Nope == nil, "QC H1: bought keeps unique offers only")
	ok(mb.brews.c == 7 and mb.brews.n == SG.BREW_CAP, "QC H1: the brew count is bounded")
	local brewCoins = 0
	for _, e in ipairs(SG.Shop) do
		if e.group == "consumables" then brewCoins = math.max(brewCoins, Data.Items[e.item].value * e.amount) end
	end
	ok(brewCoins * SG.BREW_CAP <= 800, "QC H1: brews resell for at most " .. brewCoins * SG.BREW_CAP .. " coins per 8-hour cycle")
	eq(SG.cycleNow(SG.window(15).starts), 1, "QC H1: surge 15 is in cycle 1")
	-- M1: festival × council × mastery × pet; the surge fills only the gap to +25 %.
	local vr = SG.EventById.VeinRush
	local council = 1.15
	local m = SG.xpMult(vr, council)
	ok(m * council <= SG.XP_CAP + 1e-9 and m > 1, "QC M1: with Council +15 % the total stays at +25 % (×" .. m .. ")")
	eq(SG.xpMult(vr, 1.15 * 1.1 * 1.05), 1, "QC M1: council × festival × pet already past the cap: no surge uplift")
	eq(SG.xpMult(vr, 1), vr.xpMult, "QC M1: nothing else running: the event's full uplift")
	-- M2 / L1: migration keeps the Champion flag and the minute bucket.
	local k = 0
	while SG.window(k).id ~= "SunderedIncursion" do k += 1 end
	local mm = SG.migrate({cur = {k = k, e = "SunderedIncursion", s = 50, m = 3, b = 1, bp = 33, ch = true, kc = 5, nk = {a = 3, [5] = 1}, lb = {x = 9}}})
	ok(mm.cur.ch == true and mm.cur.b == 1 and mm.cur.bp == 33 and mm.cur.kc == 5, "QC M2 / L1: ch, the minute bucket and kills survive a rejoin")
	ok(mm.cur.nk.a == 3 and mm.cur.nk[5] == nil and mm.cur.lb.x == 9, "QC M7: node maps keep string keys only")
	local bad = SG.migrate({cur = {k = k, e = "SunderedIncursion", b = 99, bp = 400}})
	ok(bad.cur.b == -1 and bad.cur.bp == 0, "QC L1: a bucket outside the window resets")
	-- L3: one stochastic rounding.
	eq(SG.round(13.8, 0.5), 14, "QC L3: rounds up below the fraction")
	eq(SG.round(13.8, 0.9), 13, "QC L3: rounds down above it")
	eq(SG.round(14, 0), 14, "QC L3: whole numbers stay")
	local sum = 0
	for i = 0, 999 do sum += SG.round(13.8, (i + 0.5) / 1000) end
	ok(math.abs(sum / 1000 - 13.8) < 0.01, "QC L3: exact on average")
	-- M5: the bonus once per node key per lit slot / gust.
	local cur = SG.newEntry(SG.window(1))
	local t0 = SG.window(1).starts
	ok(SG.bonusAllowed(cur, "n1", true, false, t0), "QC M5: a fresh lit node pays")
	cur.lb.n1 = SG.litSlot(t0)
	ok(not SG.bonusAllowed(cur, "n1", true, false, t0 + 1), "QC M5: not twice in one lit slot")
	ok(SG.bonusAllowed(cur, "n2", true, false, t0 + 1), "QC M5: another lit node pays")
	ok(SG.bonusAllowed(cur, "n1", true, false, t0 + SG.LIT_SLOT), "QC M5: the next slot pays again")
	cur.gb.n1 = SG.gustIndex(t0)
	ok(not SG.bonusAllowed(cur, "n1", false, true, t0) and SG.bonusAllowed(cur, "n1", false, true, t0 + SG.GUST_CYCLE), "QC M5: once per node per gust")
	-- M7: node fading, distinct work for the top tier, bounded maps.
	local seq = {}
	for n = 1, 14 do table.insert(seq, SG.nodePoints(2, n)) end
	eq(table.concat(seq, ","), "2,2,2,2,2,2,1,1,1,1,1,1,0,0", "QC M7: one node fades: full, half, none")
	eq(SG.tierFor(840, 20, 3).id, "Contributor", "QC M7: the Champion tier needs 4 distinct nodes or kills")
	eq(SG.tierFor(840, 20, 4).id, "Champion", "QC M7: 4 distinct is enough")
	local map = {}
	for i = 1, SG.NODE_MAP_MAX + 5 do SG.mapSet(map, "k" .. i, 1) end
	local n = 0
	for _ in pairs(map) do n += 1 end
	eq(n, SG.NODE_MAP_MAX, "QC M7: node maps are bounded")
	eq(SG.distinctOf({nk = {a = 1, b = 1}, kc = 5}), 5, "QC M7: kills count as distinct work")
	-- M3: rank minimums.
	ok(SG.RANK_MIN[1] == 4 and SG.RANK_MIN[2] == 6 and SG.RANK_MIN[3] == 8, "QC M3: 4 / 6 / 8 qualifying contributors per rank")
	-- L6: a pooled object whose reparent fails is rebuilt.
	local function obj(locked)
		return setmetatable({}, {__newindex = function(t, key, v)
			if key == "Parent" and locked then error("The Parent property is locked") end
			rawset(t, key, v)
		end})
	end
	local pool = {obj(true)}
	local made = 0
	local got = SG.Vfx.acquire(pool, 1, "folder", function() made += 1; return obj(false) end)
	ok(got ~= nil and made == 1 and pool[1] == got and got.Parent == "folder", "QC L6: a locked pooled object is replaced")
	local again = SG.Vfx.acquire(pool, 1, "part", function() made += 1; return obj(false) end)
	ok(again == got and made == 1 and got.Parent == "part", "QC L6: a healthy one is reused")
	eq(SG.Vfx.acquire({}, 1, "x", function() return obj(true) end), nil, "QC L6: nothing when even a fresh one cannot be placed")
	eq(SG.Vfx.acquire({}, 1, "x", function() error("no instances") end), nil, "QC L6: a failed build is skipped")
	-- L7: the switch the other suites use.
	SG.enabled = false
	ok(not SG.at(SG.window(3).starts + 5).active, "QC L7: a disabled schedule never runs")
	SG.enabled = true
	ok(SG.at(SG.window(3).starts + 5).active, "QC L7: and runs again when enabled")
end
local partA = checks
print("PASS: " .. partA .. " Sky Surges rule assertions.")

------------------------------------------------------------------------------
-- Part B: server instances on one DataStore double (the §39 harness)
------------------------------------------------------------------------------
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
local serverSource = fs.readFile("server.server.lua"):gsub("^\239\187\191", ""):gsub("base%.Position", "base.CFrame.Position")
local RA = Data.RegionArt
-- MemoryStore double: sorted maps by name. fail: "before" | "after" (commits,
-- ack lost); throttle(name, key) -> true throws; down = true fails everything.
local function newMemory()
	local M = {maps = {}, sortKeys = {}, writes = 0, reads = 0, ranges = 0, keyWrites = {}, keyReads = {}, ttls = {}, fail = nil, throttle = nil, down = false}
	function M.map(name)
		M.maps[name] = M.maps[name] or {}
		M.sortKeys[name] = M.sortKeys[name] or {}
		return M.maps[name], M.sortKeys[name]
	end
	M.service = {GetSortedMap = function(_, name)
		local data, sorts = M.map(name)
		local sm = {}
		function sm:GetAsync(key)
			if M.down then error("Injected MemoryStore outage") end
			M.reads += 1
			M.keyReads[name .. "/" .. key] = (M.keyReads[name .. "/" .. key] or 0) + 1
			return copy(data[key]), sorts[key]
		end
		function sm:UpdateAsync(key, op, ttl)
			M.writes += 1
			M.keyWrites[name .. "/" .. key] = (M.keyWrites[name .. "/" .. key] or 0) + 1
			assert(type(ttl) == "number" and ttl > 0 and ttl <= 3888000, "a valid expiration")
			M.ttls[name .. "/" .. key] = ttl
			if M.yieldNext then M.yieldNext = false; coroutine.yield("memory") end -- a slow call (QC L4 / L7)
			if M.down or (M.throttle and M.throttle(name, key)) then error("Injected throttle") end
			if M.fail == "before" then M.fail = nil; error("Injected outage") end
			local value, sortKey = op(copy(data[key]), sorts[key])
			if value ~= nil then data[key] = copy(value); sorts[key] = sortKey end
			if M.fail == "after" then M.fail = nil; error("Injected lost acknowledgement") end
			return if value ~= nil then copy(value) else nil
		end
		function sm:RemoveAsync(key)
			if M.down then error("Injected MemoryStore outage") end
			data[key], sorts[key] = nil, nil
		end
		function sm:GetRangeAsync(_, count, lower, upper)
			if M.down then error("Injected MemoryStore outage") end
			M.ranges += 1
			assert(type(count) == "number" and count >= 1 and count <= 200, "range count within 200")
			local lo, hi = lower and lower.sortKey or -math.huge, upper and upper.sortKey or math.huge
			local list = {}
			for key, v in pairs(data) do
				local sk = sorts[key]
				if type(sk) == "number" and sk > lo and sk < hi then table.insert(list, {key = key, value = copy(v), sortKey = sk}) end
			end
			table.sort(list, function(a, b) if a.sortKey ~= b.sortKey then return a.sortKey > b.sortKey end return a.key < b.key end)
			while #list > count do table.remove(list) end
			return list
		end
		return sm
	end}
	return M
end
-- One shared DataStore (journals and the contest result ring).
local function newStore()
	local S = {data = {}, writes = 0, reads = 0, fail = nil, failGets = false, memory = newMemory()}
	function S:GetAsync(key)
		if self.failGets and key:match("^contest") then error("Injected read outage") end
		self.reads += 1
		return copy(self.data[key])
	end
	function S:UpdateAsync(key, op)
		if self.failKeys and self.failKeys[key] then error("Injected journal outage") end
		local contest = key:match("^contest") ~= nil
		if contest then
			self.writes += 1
			if self.fail == "before" then self.fail = nil; error("Injected outage") end
		end
		local value = op(copy(self.data[key]))
		if value ~= nil then self.data[key] = copy(value) end
		if contest and self.fail == "after" then self.fail = nil; error("Injected lost acknowledgement") end
		return if value ~= nil then copy(self.data[key]) else nil
	end
	function S:RemoveAsync(key) self.data[key] = nil end
	return S
end
local rngValue = 0.999
-- Builds one server. clock = {utc, cpu}; skew seconds are added to os.time().
local function newServer(store, clock, skew)
	local S = {objects = {}, delayed = {}, live = {}, skew = skew or 0, seedless = {}, trophyRolls = {}, co = {}, warns = {}}
	local models = {}
	for i, f in ipairs(RA.Folk) do
		local root = {Position = Vector3.new(i * 100, 5, 0)}
		table.insert(models, {GetAttribute = function(_, k) return if k == "TownsfolkRole" then f.role else nil end,
			FindFirstChild = function(_, n) return if n == "HumanoidRootPart" then root else nil end})
	end
	local townsfolk = {GetChildren = function() return models end}
	local storage = {AetherTrails = {Name = "AetherTrails"}, IsleTravelGate = {Invoke = function() return true end}}
	local markers = {AetherData = {Name = "AetherData"}, AetherProgression = {Name = "AetherProgression"}}
	local modules = {[markers.AetherData] = Data, [markers.AetherProgression] = P, [storage.AetherTrails] = load("trails.lua")}
	local guid = 0
	S.wsAttrs = {}
	S.services = {
		Players = {PlayerAdded = signal(), PlayerRemoving = signal(), GetPlayers = function() return {} end},
		ProximityPromptService = {PromptTriggered = signal()},
		ReplicatedStorage = {WaitForChild = function(_, name) return assert(markers[name], name) end},
		ServerStorage = {FindFirstChild = function(_, name) return storage[name] end},
		DataStoreService = {GetDataStore = function() return store end},
		MemoryStoreService = store.memory.service,
		HttpService = {GenerateGUID = function() guid += 1; return "contest-test-" .. tostring(S) .. guid end},
		RunService = {IsStudio = function() return false end},
	}
	local env = {
		game = {GetService = function(_, name) return S.services[name] end, BindToClose = function(_, f) S.onClose = f end, PrivateServerId = ""},
		workspace = {GetAttribute = function(_, key) return S.wsAttrs[key] end, SetAttribute = function(_, key, v) S.wsAttrs[key] = v end,
			FindFirstChild = function(_, name) return if name == "Townsfolk" then townsfolk else nil end},
		Vector3 = Vector3, CFrame = CFrame,
		Instance = {new = function(className)
			local o = {ClassName = className, Event = signal(), FireClient = function(_, player, state) player.last = state; player.pushed = (player.pushed or 0) + 1 end}
			function o:Destroy() self.Parent = nil end
			table.insert(S.objects, o)
			return o
		end},
		UDim2 = roblox.UDim2, Color3 = roblox.Color3, Font = roblox.Font, Enum = roblox.Enum,
		os = {clock = function() return clock.cpu end, time = function() return math.floor(clock.utc + S.skew) end},
		require = function(target) return assert(modules[target], "unexpected require") end,
		Random = {new = function(seed)
			if seed == nil then
				-- Seedless generators: the last one created is the trophy stream (queued rolls), the others jitter.
				local r = {}
				function r.NextNumber(self)
					if self == S.trophyRandom then
						if #S.trophyRolls > 0 then return table.remove(S.trophyRolls, 1) end
						return 0.999
					end
					return S.jitter or 0.999
				end
				function r.NextInteger(_, lo) return lo end
				table.insert(S.seedless, r)
				return r
			end
			return {NextNumber = function() return rngValue end, NextInteger = function(_, lo) return lo end}
		end},
		warn = function(m) table.insert(S.warns, tostring(m)) end,
		__SurgesHarness = function(sg) S.surges = sg end,
		task = {
			spawn = function(f, ...)
				local co = coroutine.create(f)
				local okRun, res = coroutine.resume(co, ...)
				assert(okRun, res)
				if coroutine.status(co) == "suspended" then table.insert(S.co, {co, res}) end
				return co
			end,
			defer = function(f, ...) f(...) end,
			wait = function(t) return coroutine.yield(t) end,
			delay = function(t, f, ...) table.insert(S.delayed, {t, f, {...}}) end,
		},
	}
	luau.load(serverSource, {environment = env, injectGlobals = true})()
	S.game = env.game
	S.trophyRandom = S.seedless[#S.seedless]
	for _, o in ipairs(S.objects) do
		if o.OnServerInvoke then S.remote = o end
		if o.Name == "IsleBridge" then S.bridge = o end
	end
	assert(S.remote and S.bridge, "server remotes")
	-- §42: mock gather prompts harvest through real `strike` verbs (tools/strike-shim.luau);
	-- the strikes advance the server's os.clock only (contest windows read os.time).
	require("./tools/strike-shim").install({signal = S.services.ProximityPromptService.PromptTriggered,
		invoke = function(p, verb, item) return S.remote.OnServerInvoke(p, verb, item) end, advance = function(s) clock.cpu += s end})
	for _, c in ipairs(S.co) do if c[2] == 55 then S.saver = c[1] end end
	assert(S.saver, "autosave loop")
	-- Renews every journal lease (the 55 s autosave pass).
	function S.renew() assert(coroutine.resume(S.saver, 55)) end
	function S.join(id, mutate)
		if mutate then
			local rec = store.data["p" .. id]
			if rec then mutate(rec.profile) end
		end
		local humanoid = {Health = 100, MaxHealth = 100, WalkSpeed = 16, Died = signal(), TakeDamage = function(self, n) self.Health -= n end}
		local p = {UserId = id, Name = "Farmer" .. id, DisplayName = "Farmer" .. id, Parent = true, CharacterAdded = signal(), Kick = function(self, why) self.kicked = why end, attrs = {}}
		function p:GetAttribute(key) return self.attrs[key] end
		function p:SetAttribute(key, value) self.attrs[key] = value end
		p.root = {Position = Vector3.new(0, 5000, 0), Anchored = false, AssemblyLinearVelocity = Vector3.zero}
		p.Character = {Parent = true, FindFirstChild = function() return p.root end, FindFirstChildOfClass = function() return humanoid end,
			WaitForChild = function() return humanoid end, PivotTo = function(_, cf) p.root.Position = cf.Position end}
		p.humanoid = humanoid
		S.live[id] = p
		S.services.Players.PlayerAdded:Fire(p)
		assert(not p.kicked, "joined: " .. tostring(p.kicked))
		return p
	end
	function S.leave(p)
		S.live[p.UserId] = nil
		p.Parent = nil
		S.services.Players.PlayerRemoving:Fire(p)
	end
	function S.cmd(p, verb, item)
		clock.cpu += 1; clock.utc += 1
		return S.remote.OnServerInvoke(p, verb, item)
	end
	-- A gather prompt for `item` (optional region) at the player's feet.
	function S.gather(p, item, region)
		local q = {Enabled = true, MaxActivationDistance = 10, attrs = {IsleAction = "gather", IsleItem = item, IsleRegion = region}}
		function q:GetAttribute(k) return self.attrs[k] end
		local basePart = {CFrame = CFrame.new(p.root.Position), Position = p.root.Position}
		function q:FindFirstAncestorWhichIsA() return basePart end
		clock.cpu += 1; clock.utc += 1
		p.last = nil
		S.services.ProximityPromptService.PromptTriggered:Fire(q, p)
		return p.last
	end
	function S.shutdown()
		local co = coroutine.create(S.onClose)
		local okRun, err = coroutine.resume(co)
		assert(okRun, err)
		assert(coroutine.status(co) == "dead", "BindToClose finished")
	end
	return S
end

------------------------------------------------------------------------------
-- Part B helpers
------------------------------------------------------------------------------
local X = Data.XP_TABLE
local ORIG_COUNCIL_XP = Data.Council.xpMult
local function profileOf(store, id) return store.data["p" .. id] and store.data["p" .. id].profile end
local store = newStore()
local clock = {utc = SG.EPOCH, cpu = 10}
local servers = {}
local function server(skew)
	local sv = newServer(store, clock, skew or 0)
	ok(sv.surges ~= nil and type(sv.surges.tick) == "function", "the Sky Surges block is loaded")
	table.insert(servers, sv)
	sv.up = true
	return sv
end
local S1, S2 = server(0), server(0)
local function tickAll(list)
	for _, sv in ipairs(list or servers) do
		if sv.up then sv.renew(); sv.surges.tick() end
	end
end
local function seed(sv, id, mutate)
	if not store.data["p" .. id] then sv.leave(sv.join(id)) end
	return sv.join(id, function(pr)
		pr.xp.Mining, pr.xp.Woodcutting, pr.xp.Fishing, pr.xp.Combat = X[31], X[31], X[31], X[40]
		pr.items.Pickaxe = 1; pr.items.CopperHatchet = 1; pr.items.WovenRod = 1
		pr.started = true
		if mutate then mutate(pr) end
	end)
end
local function st(sv, p) return sv.cmd(p, "state") end
local function live(sv) return SG.parse(sv.wsAttrs[SG.ATTR]) end
local function toasted(s, phase)
	for _, e in ipairs(s and s.announce and s.announce.list or {}) do
		if e.kind == "surge" and e.phase == phase then return e end
	end
	return nil
end
local function curOf(s) return s.surges and s.surges.cur end
-- Node positions (2-stud grid on x, z = 0) that stay dark for every lit slot of surge k.
local CURK = nil
local darkCache = {}
local function darkXs(k)
	if darkCache[k] then return darkCache[k] end
	local w = SG.window(k)
	local list = {}
	for x = 2, 400000, 2 do
		local dark = true
		for t = w.starts, w.ends, SG.LIT_SLOT do if SG.lit(k, SG.nodeKey(x, 0), t) then dark = false; break end end
		if dark then table.insert(list, x); if #list >= 24 then break end end
	end
	assert(#list == 24, "dark nodes")
	darkCache[k] = list
	return list
end
local function darkX(k) return darkXs(k)[1] end
local function litX(k, t, skip)
	skip = skip or 0
	for x = 2, 400000, 2 do
		if SG.lit(k, SG.nodeKey(x, 0), t) and SG.lit(k, SG.nodeKey(x, 0), t + 5) then
			if skip == 0 then return x end
			skip -= 1
		end
	end
	error("no lit node")
end
-- A break at x, or (x nil) at the player's next dark node of surge CURK (players work many nodes).
local function gatherAt(sv, p, item, x)
	if x == nil then
		local list = darkXs(CURK)
		p.cursor = ((p.cursor or 0) % #list) + 1
		x = list[p.cursor]
	end
	p.root.Position = Vector3.new(x, 5000, 0)
	return sv.gather(p, item)
end
local function kill(sv, p, monster, task, champion, extra)
	clock.cpu += 1
	local payload = {monster = monster, task = task, champion = champion}
	for key, v in pairs(extra or {}) do payload[key] = v end
	if champion and payload.damage == nil then payload.damage = Data.Monsters[monster].hp end
	return sv.bridge.OnInvoke("kill", p, payload)
end
local function at(t)
	clock.utc = t; clock.cpu += 1
	for _, sv in ipairs(servers) do if sv.up then sv.renew() end end -- leases renew as the autosave would
end
local function findK(from, pred)
	for k = from, from + 400 do if pred(SG.window(k)) then return k end end
	error("no surge found")
end
local function noWarnings(sv, case)
	for _, w in ipairs(sv.warns or {}) do if has(w, "Strike harvest failed") then error(case .. ": " .. w) end end
	checks += 1
end

------------------------------------------------------------------------------
-- B1. Aether Vein Rush on two servers: scoring, the cap, idle / burst, a leave,
-- a rejoin, a hop, the bell, ranks, paid once.
------------------------------------------------------------------------------
local KV = findK(24, function(w) return w.id == "VeinRush" end)
local W = SG.window(KV)
CURK = KV
local SINGLE = darkXs(KV)[1]
at(W.warn - 30)
tickAll()
local l0 = live(S1)
ok(l0 and l0.phase == "idle" and l0.k == KV, "quiet before the warning: idle, naming the next surge")
local A = seed(S1, 9101, function(pr) pr.xp.Mining = X[31] end)
local B = seed(S1, 9102)
local Cb = seed(S1, 9103)
local D = seed(S1, 9104)
local E = seed(S1, 9105)
local Kr = seed(S1, 9106)
local Mac = seed(S1, 9107)
local fillers = {}
for i = 1, 5 do fillers[i] = seed(S1, 9110 + i) end
local sa = st(S1, A)
local axp, aitems = sa.xp, sa.items
ok(type(sa.surges) == "table" and not sa.surges.active and sa.surges.next.e == "VeinRush", "the snapshot names the next surge")
-- Baseline (no surge): one dark Ore break.
local xp0, ore0 = axp.Mining, aitems.Ore or 0
local g0 = gatherAt(S1, A, "Ore")
local baseXp, baseOre = axp.Mining - xp0, (aitems.Ore or 0) - ore0
ok(baseXp > 0 and baseOre > 0 and not has(g0.message, "surge"), "a break before the surge earns no surge points (" .. tostring(g0.message) .. ")")
eq(curOf(st(S1, A)), nil, "no entry before the bell")
-- The warning.
at(W.warn + 1)
tickAll()
ok(live(S1).phase == "soon" and live(S1).k == KV, "the live attribute counts down")
ok(toasted(st(S1, D), "soon"), "SKY SURGE IN 2:00 toast (even for an idle journal)")
local soonView = SG.hudView(st(S1, A).surges, live(S1), clock.utc)
ok(soonView and soonView.soon and soonView.left <= SG.WARN, "the HUD shows the countdown")
-- The bell.
at(W.starts + 1)
tickAll()
ok(live(S1).phase == "active" and live(S1).e == "VeinRush", "active at the bell")
ok(live(S2).phase == "active" and live(S2).k == KV, "every server agrees")
ok(toasted(st(S1, B), "start"), "the start toast")
-- Minute blocks.
local function minute(m) at(W.starts + m * 60 + 2) end
minute(0)
xp0, ore0 = axp.Mining, aitems.Ore or 0
local g1 = gatherAt(S1, A, "Ore")
eq(axp.Mining - xp0, math.floor(baseXp * SG.xpMult(SG.EventById.VeinRush, 1)), "XP uplift during the surge (×" .. SG.EventById.VeinRush.xpMult .. ")")
ok((axp.Mining - xp0) / baseXp <= SG.XP_CAP, "XP uplift ≤ +25 %")
eq((aitems.Ore or 0) - ore0, baseOre, "a dark vein gives no bonus ore")
ok(has(g1.message, "+2 surge pts"), "the harvest line names the surge points (" .. tostring(g1.message) .. ")")
-- QC L3: one stochastic rounding (a low roll rounds 12 × 1.15 = 13.8 up).
S1.jitter = 0
xp0 = axp.Mining
gatherAt(S1, A, "Ore")
eq(axp.Mining - xp0, math.ceil(baseXp * SG.EventById.VeinRush.xpMult), "QC L3: stochastic rounding (a low roll rounds up)")
S1.jitter = nil
for _ = 1, 6 do gatherAt(S1, A, "Ore") end
for _ = 1, 4 do gatherAt(S1, B, "Ore") end
for _ = 1, 22 do gatherAt(S1, Cb, "Ore") end
for _ = 1, 5 do gatherAt(S1, E, "Ore") end
for _ = 1, 5 do gatherAt(S1, Kr, "Ore") end
eq(curOf(st(S1, Cb)).s, SG.MINUTE_CAP, "a macro burst is capped at " .. SG.MINUTE_CAP .. " points a minute")
-- QC L1: leaving and rejoining in the same minute never resets the minute cap.
S1.leave(Cb)
Cb = S1.join(9103)
gatherAt(S1, Cb, "Ore")
gatherAt(S1, Cb, "Ore")
eq(curOf(st(S1, Cb)).s, SG.MINUTE_CAP, "QC L1: a rejoin keeps the minute's cap")
eq(curOf(st(S1, A)).s, 16, "8 dark breaks = 16 points")
for m = 1, 7 do
	minute(m)
	for _ = 1, 8 do gatherAt(S1, A, "Ore") end
	if m <= 3 then for _ = 1, 4 do gatherAt(S1, B, "Ore") end end
	if m <= 2 then for _ = 1, 5 do gatherAt(S1, Cb, "Ore") end end
	if m >= 4 then for _, f in ipairs(fillers) do for _ = 1, 4 do gatherAt(S1, f, "Ore") end end end
	if m == 5 or m == 6 then for _ = 1, 7 do gatherAt(S1, Mac, "Ore", SINGLE) end end -- QC M7: a macro on one node
	if m == 1 then for _ = 1, 5 do gatherAt(S1, E, "Ore") end; for _ = 1, 5 do gatherAt(S1, Kr, "Ore") end end
	if m == 2 then
		-- E leaves S1 (journal saved with its entry) and hops to S2; Kr leaves for a minute.
		S1.leave(E)
		S1.leave(Kr)
		local board = st(S1, A).surges.board
		local seenE, seenK = false, false
		for _, row in ipairs(board) do
			if row.n == "Farmer9105" and row.s == 20 then seenE = true end
			if row.n == "Farmer9106" and row.s == 20 then seenK = true end
		end
		ok(seenE and seenK, "departed contributors keep their score on this server's board until the bell")
		local saved = profileOf(store, 9105).surges
		ok(saved.cur and saved.cur.k == KV and saved.cur.s == 20, "the leaving journal saved its entry")
		E = S2.join(9105)
		eq(curOf(st(S2, E)).s, 20, "the entry follows the journal to another server")
		for _ = 1, 5 do gatherAt(S2, E, "Ore") end
	end
	if m == 3 then
		for _ = 1, 5 do gatherAt(S2, E, "Ore") end
		Kr = S1.join(9106)
		eq(curOf(st(S1, Kr)).s, 20, "a rejoin continues the entry")
		for _ = 1, 5 do gatherAt(S1, Kr, "Ore") end
	end
	if m == 4 then for _ = 1, 5 do gatherAt(S1, Kr, "Ore") end end
	tickAll()
end
eq(curOf(st(S1, Mac)).s, 6 * 2 + 6 * 1 + 2 * 0, "QC M7: one node fades (6 full, 6 half, then nothing)")
-- QC M3: the board ranks what was scored here: E has 40 in its journal, 20 on each server.
local rowE
for _, row in ipairs(st(S2, E).surges.board) do if row.me then rowE = row end end
ok(rowE and rowE.s == 20 and curOf(st(S2, E)).s == 40, "QC M3: S2's board counts only the points scored on S2")
-- A lit vein: double points and one bonus ore; QC M5: once per node per lit slot.
minute(8)
local tl = clock.utc + 1
local LIT, LIT2 = litX(KV, tl), litX(KV, tl, 1)
ore0 = aitems.Ore or 0
local before = curOf(st(S1, A)).s
local g2 = gatherAt(S1, A, "Ore", LIT)
eq((aitems.Ore or 0) - ore0, baseOre + 1, "a lit vein gives exactly one bonus ore")
eq(curOf(st(S1, A)).s - before, 4, "a lit vein scores double")
ok(has(g2.message, "surge-lit"), "the harvest line says the vein was lit")
ore0, before = aitems.Ore or 0, curOf(st(S1, A)).s
gatherAt(S1, A, "Ore", LIT)
ok((aitems.Ore or 0) - ore0 == baseOre and curOf(st(S1, A)).s - before == 2, "QC M5: the same lit vein again in its slot: no bonus, normal points")
ore0 = aitems.Ore or 0
gatherAt(S1, A, "Ore", LIT2)
eq((aitems.Ore or 0) - ore0, baseOre + 1, "QC M5: another lit vein pays its bonus")
-- Idle presence.
eq(curOf(st(S1, D)), nil, "an idle journal has no entry")
local view = SG.hudView(st(S1, A).surges, live(S1), clock.utc)
ok(view.active and view.score >= 128 and view.minutes == 9 and view.tier == "Contributor", "the HUD view: score, minutes, tier")
ok(live(S1).n == 11 and live(S1).progress > 0, "the shared bar on S1 (11 contributors)")
ok(live(S2).n == 1, "S2's own board")
noWarnings(S1, "B1 harvests")
-- The bell.
local coins = {}
for _, p in ipairs({A, B, Cb, D, Kr}) do coins[p] = st(S1, p).coins end
local coinsE = st(S2, E).coins
at(W.ends + 1)
tickAll()
local function rec(sv, p) return st(sv, p).surges end
local ra, rb, rc, rd, rk, re = rec(S1, A), rec(S1, B), rec(S1, Cb), rec(S1, D), rec(S1, Kr), rec(S2, E)
eq(ra.cur, nil, "the entry closes at the bell")
ok(ra.history[1] and ra.history[1].k == KV and ra.history[1].t == "Contributor", "A: Contributor")
eq(ra.tokens, 6 + SG.TOP_BONUS[1], "A: Contributor tokens + first on the server (8 qualifying present)")
eq(rk.tokens, 3 + SG.TOP_BONUS[2], "Kr: Participant + second (left and came back before the bell)")
eq(rb.tokens, 3 + SG.TOP_BONUS[3], "B: Participant + third (ties go to the lower UserId)")
eq(rec(S1, fillers[1]).tokens, 3, "a fourth place: Participant only")
eq(rc.tokens, 0, "C: a burst in three minutes earns nothing")
ok(rc.history[1] and rc.history[1].t == nil, "C's surge is recorded without a tier")
ok(toasted(st(S1, Cb), "reward") and has(Data.Features.announceText(toasted(st(S1, Cb), "reward")).body, "No reward"), "C is told why")
eq(rd.tokens, 0, "D: idle presence earns nothing")
eq(#rd.history, 0, "D: no history")
eq(re.tokens, 3, "QC M3: E is paid once on S2 and unranked there (one qualifying contributor < 4)")
ok(toasted(st(S1, A), "reward"), "the reward toast")
ok((aitems.SunsteelOre or 0) >= 12, "A: the material reward (the best ore at Mining 31)")
for _, p in ipairs({A, B, Cb, D, Kr}) do eq(st(S1, p).coins, coins[p], "no coins from a surge") end
eq(st(S2, E).coins, coinsE, "no coins from a surge (E)")
-- Paid once: more ticks, rejoins and a hop back change nothing.
local tokensA = rec(S1, A).tokens
for _ = 1, 3 do at(clock.utc + SG.TICK); tickAll() end
eq(rec(S1, A).tokens, tokensA, "a second tick pays nothing more")
S1.leave(A)
A = S1.join(9101)
eq(rec(S1, A).tokens, tokensA, "a rejoin pays nothing more")
S2.leave(E)
E = S1.join(9105)
eq(rec(S1, E).tokens, 3, "a hop back to the first server pays nothing more")
S1.leave(E)
ok(table.find(profileOf(store, 9105).surges.paid, KV) ~= nil and profileOf(store, 9105).surges.cur == nil, "the paid key persisted with the journal")
ok(live(S1).k == KV + 1 and (live(S1).phase == "idle" or live(S1).phase == "soon"), "the attribute moved on to the next surge")
eq(profileOf(store, 9101).surges.v, SG.VERSION, "saved with the record version")

------------------------------------------------------------------------------
-- B2. Sundered Incursion: region kills only, tag-alongs score nothing, waves,
-- the Champion, its kill, the goal bonus.
------------------------------------------------------------------------------
local KI = findK(KV + 1, function(w) return w.event.kind == "incursion" end)
local WI = SG.window(KI)
local inR, outR = nil, nil
for id, m in pairs(Data.Monsters) do
	if not (m.seaCreature or m.worldBoss or m.superior or m.lair) and type(m.drops) == "table" then
		if m.region == WI.region and (not inR or m.level > Data.Monsters[inR].level) then inR = id end
		if m.region ~= WI.region and m.region and not outR then outR = id end
	end
end
assert(inR and outR, "incursion creatures")
local F = seed(S1, 9201, function(pr) pr.xp.Combat = X[60] end)
local G = seed(S1, 9202)
local G2 = seed(S2, 9203, function(pr) pr.xp.Combat = X[60] end)
at(WI.starts + 1)
tickAll()
local li = live(S1)
ok(li.phase == "active" and li.region == WI.region and li.wave == 1, "the incursion names its region, wave 1")
local pts = SG.killPoints(WI, inR, Data.Monsters[inR])
kill(S1, F, inR, true)
eq(curOf(st(S1, F)).s, pts, "a credited region kill scores " .. pts)
kill(S1, G, inR, false)
eq(curOf(st(S1, G)), nil, "a tag-along kill (no damage share) scores nothing")
kill(S1, F, outR, true)
eq(curOf(st(S1, F)).s, pts, "a kill outside the region scores nothing")
-- QC M4: an event-only spawn pays surge points and nothing else.
local fc0 = st(S1, F).coins
local beforeSpawn = curOf(st(S1, F)).s
local reply = kill(S1, F, inR, true, nil, {surge = true})
ok(reply and next(reply.drops) == nil and st(S1, F).coins == fc0, "QC M4: an event-only spawn pays no coins or drops")
eq(curOf(st(S1, F)).s - beforeSpawn, pts, "QC M4: but scores surge points")
local waves = {}
local m = 0
while (live(S1).phase ~= "champion" or live(S2).phase ~= "champion") and m < SG.MINUTES - 4 do
	at(WI.starts + m * 60 + 2)
	if live(S1).phase ~= "champion" then for _ = 1, math.ceil(SG.MINUTE_CAP / pts) + 1 do kill(S1, F, inR, true) end end
	if live(S2).phase ~= "champion" then for _ = 1, math.ceil(SG.MINUTE_CAP / pts) + 1 do kill(S2, G2, inR, true) end end
	tickAll()
	waves[live(S1).wave] = true
	m += 1
end
ok(live(S1).phase == "champion" and live(S2).phase == "champion", "full bars call the Champion on both servers (" .. m .. " minutes)")
ok(waves[1] and waves[2] and waves[3], "three waves on the way")
eq(live(S1).progress, live(S1).goal, "the bar holds at its goal")
ok(toasted(st(S1, G), "champion"), "everyone hears the Champion")
-- QC L5: G's credited kill (a quarter of the base health in damage) wins the surge and pays a quarter.
local hp = Data.Monsters[inR].hp
kill(S1, G, inR, true, true, {damage = hp / 4})
tickAll()
ok(live(S1).phase == "won", "QC L5: any credited Champion kill wins the surge")
eq(curOf(st(S1, G)).s, math.floor(SG.CHAMPION_POINTS / 4), "QC L5: Champion points by damage share vs base health")
local before2 = curOf(st(S1, F)).s
kill(S1, F, inR, true, true)
kill(S1, F, inR, true, true) -- a repeated report
local cf = curOf(st(S1, F))
eq(cf.s - before2, SG.CHAMPION_POINTS, "the Champion pays its points once")
ok(cf.goal == true, "the Champion falls: the goal is shared")
ok(toasted(st(S1, F), "goal"), "the goal toast")
-- QC M2: kill → hop → kill: the Champion flag travels with the journal.
S1.leave(F)
F = S2.join(9201)
ok(profileOf(store, 9201).surges.cur.ch == true, "QC M2: the Champion flag is saved")
local before3 = curOf(st(S2, F)).s
kill(S2, F, inR, true, true)
eq(curOf(st(S2, F)).s, before3, "QC M2: a second Champion on another server pays nothing more")
tickAll()
ok(live(S2).phase == "won", "but it still wins that server's surge")
at(WI.ends + 1)
tickAll()
eq(rec(S2, F).tokens, 3 + SG.GOAL_BONUS, "F: Participant + goal (unranked: fewer than 4 qualifying contributors)")
eq(rec(S1, G).tokens, 0, "G: one Champion share is not a surge's work (no tier)")
ok((st(S2, F).items.ArcaneDust or 0) >= 6, "combat surges pay Arcane Dust")

------------------------------------------------------------------------------
-- B3. Bounty Hunt: the marked creature, its region, the shared goal.
------------------------------------------------------------------------------
local KB = findK(KI + 1, function(w) return w.event.kind == "bounty" end)
local WB = SG.window(KB)
local H = seed(S2, 9301, function(pr) pr.xp.Combat = X[70] end)
at(WB.starts + 1)
tickAll()
ok(live(S2).bounty == WB.bounty, "the bounty is published")
local bpts = SG.killPoints(WB, WB.bounty, Data.Monsters[WB.bounty])
kill(S2, H, WB.bounty, true)
eq(curOf(st(S2, H)).s, bpts, "a bounty kill scores triple")
m = 0
while live(S2).phase ~= "won" and m < SG.MINUTES - 1 do
	at(WB.starts + m * 60 + 2)
	for _ = 1, math.ceil(SG.MINUTE_CAP / bpts) + 1 do kill(S2, H, WB.bounty, true) end
	tickAll()
	m += 1
end
tickAll()
ok(live(S2).phase == "won", "the shared goal is reached")
ok(curOf(st(S2, H)).goal == true and toasted(st(S2, H), "goal"), "the goal flag and toast")
at(WB.ends + 1)
tickAll()
local th = SG.tierFor(rec(S2, H).history[1].s, m, 99).id
eq(rec(S2, H).tokens, SG.TierById[th].tokens + SG.GOAL_BONUS, "H: tier + goal (alone: no rank)")

------------------------------------------------------------------------------
-- B4. Every event's lifecycle (one full rotation): warning, start, active
-- scoring, the bell; event-specific rules on the way.
------------------------------------------------------------------------------
local c0 = (KB // 8) + 1
local L = seed(S2, 9401, function(pr) pr.xp.Combat = X[70] end)
local ITEM = {Mining = "Ore", Woodcutting = "Timber", Fishing = "Fish"}
local seenIds = {}
for k = c0 * 8, c0 * 8 + 7 do
	local w = SG.window(k)
	local e = w.event
	CURK = k
	seenIds[e.id] = true
	local councilBase
	if e.id == "VeinRush" then
		-- QC M1: with a Council +15 % XP perk running, a surge adds only what keeps the total at +25 %.
		at(w.warn - 60)
		Data.Council.xpMult = function() return 1.15 end
		local lx = st(S2, L).xp
		local x0 = lx.Mining
		gatherAt(S2, L, "Ore")
		councilBase = lx.Mining - x0
	end
	at(w.warn + 1)
	tickAll()
	ok(live(S2).phase == "soon" and live(S2).e == e.id, e.id .. ": soon")
	ok(toasted(st(S2, L), "soon"), e.id .. ": warning toast")
	at(w.starts + 1)
	tickAll()
	ok(live(S2).phase == "active" and live(S2).k == k, e.id .. ": active")
	ok(toasted(st(S2, L), "start"), e.id .. ": start toast")
	local function act()
		if e.family == "Combat" then
			local id = w.bounty
			if not id then
				for mid, mm in pairs(Data.Monsters) do if mm.region == w.region and not (mm.seaCreature or mm.worldBoss or mm.superior or mm.lair) then id = mid break end end
			end
			kill(S2, L, id, true)
		else
			local g = gatherAt(S2, L, ITEM[e.skill])
			ok(g and has(g.message, "surge pts"), e.id .. ": the break scores (" .. tostring(g and g.message) .. ")")
		end
	end
	local rounds = if e.kind == "raffle" then 5 else 1
	for r = 0, rounds - 1 do
		at(w.starts + r * 60 + 2)
		S2.renew()
		for _ = 1, (if e.kind == "raffle" then 7 else 1) do act() end
	end
	local cur = curOf(st(S2, L))
	ok(cur and cur.k == k and cur.s > 0, e.id .. ": a validated action scores")
	if councilBase then
		local lx = st(S2, L).xp
		local x0 = lx.Mining
		gatherAt(S2, L, "Ore")
		local withSurge = lx.Mining - x0
		local plain = Data.ResourceTiers.Mining[1].xp
		ok(withSurge <= math.ceil(plain * SG.XP_CAP) and withSurge >= councilBase, "QC M1: Council +15 % and a surge stay within +25 % (" .. councilBase .. " → " .. withSurge .. " of " .. plain .. ")")
		ok(withSurge < math.floor(plain * 1.15 * SG.EventById.VeinRush.xpMult), "QC M1: the surge no longer stacks its full ×1.15 on the Council's")
		Data.Council.xpMult = ORIG_COUNCIL_XP
	end
	if e.kind == "gust" then
		-- A gust knocks a bonus log (rolls forced low); outside a gust nothing extra.
		local inGust, calm = nil, nil
		for t = w.starts + 400, w.starts + 600 do
			if SG.gust(t + 1) and SG.gust(t + 3) and not inGust then inGust = t end
			if not SG.gust(t + 1) and not SG.gust(t + 3) and not calm then calm = t end
		end
		S2.jitter = 0.1
		at(calm)
		local items = st(S2, L).items
		local t0 = items.Timber or 0
		gatherAt(S2, L, "Timber", darkX(k))
		local calmGain = (items.Timber or 0) - t0
		at(inGust)
		t0 = items.Timber or 0
		gatherAt(S2, L, "Timber", darkX(k))
		eq((items.Timber or 0) - t0, calmGain + 1, "Gale Harvest: a gust knocks one bonus log")
		S2.jitter = nil
	elseif e.id == "SkyShoal" then
		S2.jitter = 0.1
		at(w.starts + 500)
		local items = st(S2, L).items
		local g0f = items.Glassfin or 0
		gatherAt(S2, L, "Fish", litX(k, clock.utc + 1))
		eq((items.Glassfin or 0) - g0f, 1, "Sky Shoal: a shoal's rare catch (the next tier fish)")
		S2.jitter = nil
	elseif e.id == "LanternTide" then
		S2.jitter = 0.1
		at(w.starts + 500)
		local l0c = curOf(st(S2, L)).l or 0
		local before3 = curOf(st(S2, L)).s
		gatherAt(S2, L, "Fish", darkX(k))
		local c3 = curOf(st(S2, L))
		ok(c3.l == l0c + 1 and c3.s - before3 == 2 + SG.EventById.LanternTide.lanternPoints, "Lantern Tide: a netted lantern counts and scores")
		S2.jitter = nil
	end
	noWarnings(S2, e.id)
	at(w.ends + 1)
	tickAll()
	local r = rec(S2, L)
	eq(r.cur, nil, e.id .. ": closed at the bell")
	ok(r.history[1] and r.history[1].k == k and r.history[1].e == e.id, e.id .. ": recorded once")
	if e.kind == "raffle" then
		local h = r.history[1]
		ok(h.t == "Participant", "Delver's Raffle: a Participant (" .. tostring(h.t) .. " " .. h.s .. ")")
		local expect = SG.settle({k = k, e = e.id, s = h.s, m = 31, l = 0}, {uid = 9401, skillLevel = 31})
		ok(expect.tickets >= 1 and h.tk == expect.tokens, "the raffle draws its tickets at the bell (" .. expect.tickets .. " tickets)")
	end
	ok(live(S2).k == k + 1, e.id .. ": the attribute moves on")
	local tokensNow = r.tokens
	at(clock.utc + 5)
	tickAll()
	eq(rec(S2, L).tokens, tokensNow, e.id .. ": paid once")
end
local nSeen = 0
for _ in pairs(seenIds) do nSeen += 1 end
eq(nSeen, 8, "one rotation ran all eight events")

------------------------------------------------------------------------------
-- B5. A server shutdown mid-surge: the journal keeps its entry; paid after the
-- bell, once, on a fresh server (no rank there).
------------------------------------------------------------------------------
local KH = findK(c0 * 8 + 8, function(w) return w.event.skill == "Mining" end)
local WH = SG.window(KH)
CURK = KH
local S3 = server(0)
local J = seed(S3, 9501)
at(WH.starts + 1)
tickAll()
for mm = 0, 4 do
	at(WH.starts + mm * 60 + 2)
	for _ = 1, 5 do gatherAt(S3, J, "Ore") end
end
local js = curOf(st(S3, J)).s
ok(js >= SG.Tiers[1].min, "J reached Participant before the shutdown (" .. js .. ")")
at(WH.starts + 6 * 60)
S3.shutdown()
S3.up = false
local saved = profileOf(store, 9501).surges
ok(saved.cur and saved.cur.k == KH and saved.cur.s == js and SG.activeMinutes(saved.cur.m) == 5, "the shutdown saved the running entry")
eq(saved.tokens, 0, "nothing paid while the surge still ran")
at(WH.ends + 30)
local S4 = server(0)
J = S4.join(9501)
local rj = rec(S4, J)
eq(rj.cur, nil, "the entry is paid on the next load after the bell")
eq(rj.tokens, SG.Tiers[1].tokens, "J: Participant tokens (no rank on a server that never ran the surge)")
tickAll()
S4.leave(J)
J = S4.join(9501)
eq(rec(S4, J).tokens, SG.Tiers[1].tokens, "and never twice")

------------------------------------------------------------------------------
-- B6. The Event Exchange (Surge Warden): tokens only, gates, uniques, titles,
-- straight to the satchel, no coins, persistence.
------------------------------------------------------------------------------
local Xp = seed(S2, 9601, function(pr) pr.surges = {tokens = 200}; pr.xp.Mining = X[20] end)
local function buy(id) return S2.cmd(Xp, "surgeBuy", id).message end
local wardenAt
for i2, f in ipairs(Data.RegionArt.Folk) do if f.role == SG.NPC then wardenAt = Vector3.new(i2 * 100, 5, 0) end end
assert(wardenAt, "the Warden stands in the harness town")
local coinsX = st(S2, Xp).coins
eq(rec(S2, Xp).tokens, 200, "seeded tokens migrate")
-- QC L2: only beside the Surge Warden.
Xp.root.Position = Vector3.new(0, 5000, 0)
ok(has(buy("TitleSurgerider"), "Find Corvina Galewright"), "QC L2: the exchange refuses away from the Warden")
eq(rec(S2, Xp).tokens, 200, "QC L2: nothing spent")
Xp.root.Position = wardenAt
ok(has(buy("Nope"), "does not stock"), "unknown offers refused")
ok(has(buy("TitleSurgerider"), "Title unlocked"), "a title")
ok(has(buy("TitleSurgerider"), "already hold"), "a title once")
ok(has(S2.cmd(Xp, "surgeTitle", "Surgerider").message, "Now wearing") and Xp.attrs.SurgeTitle == "Surgerider", "wear it (SurgeTitle attribute)")
ok(has(S2.cmd(Xp, "surgeTitle", "Stormchaser").message, "Buy that title"), "only owned titles")
local tool = Data.Items.SurgeglassPickaxe
local need = tool.requires.Mining
ok(has(buy("SurgeglassPickaxe"), "requires Mining " .. need), "the tool's skill gate")
eq(rec(S2, Xp).tokens, 180, "refusals spend nothing")
S2.leave(Xp)
Xp = S2.join(9601, function(pr) pr.xp.Mining = X[need] end)
Xp.root.Position = wardenAt
eq(Xp.attrs.SurgeTitle, "Surgerider", "the worn title comes back on join")
ok(has(buy("SurgeglassPickaxe"), "Bought 1× Surgeglass Pickaxe"), "the tool")
eq(st(S2, Xp).items.SurgeglassPickaxe, 1, "straight to the satchel")
ok(has(buy("SurgeglassPickaxe"), "one per journal"), "one tool each")
-- QC H1: the tool is bound (no drop, no sale) and the one-per-journal rule never reads holdings.
ok(has(S2.cmd(Xp, "drop", "SurgeglassPickaxe").message, "bound to your journal"), "QC H1: the surge tool cannot be dropped")
ok(has(S2.cmd(Xp, "sell", "SurgeglassPickaxe").message, "bound to your journal"), "QC H1: nor sold")
S2.leave(Xp)
Xp = S2.join(9601, function(pr) pr.items.SurgeglassPickaxe = nil end) -- however a copy leaves the satchel
Xp.root.Position = wardenAt
ok(has(buy("SurgeglassPickaxe"), "one per journal"), "QC H1: bought once per journal, tracked on the journal")
-- QC H1: brews are capped per 8-surge cycle.
local brew0 = st(S2, Xp).items.ProspectorsBrew or 0
for b = 1, SG.BREW_CAP do
	local bm = buy("ProspectorsBrew")
	ok(has(bm, "Bought 2×"), "a consumable " .. b .. ": " .. tostring(bm))
end
eq(st(S2, Xp).items.ProspectorsBrew, brew0 + 2 * SG.BREW_CAP, "brews to the satchel")
ok(has(buy("MightDraught"), "brew stock is spent"), "QC H1: the cycle's brew cap covers every brew")
local left = rec(S2, Xp).tokens
eq(left, 200 - 20 - SG.ShopById.SurgeglassPickaxe.tokens - SG.BREW_CAP * SG.ShopById.ProspectorsBrew.tokens, "token arithmetic")
eq(rec(S2, Xp).brewsLeft, 0, "the snapshot shows the brews left")
at(clock.utc + SG.PERIOD * #SG.Events)
ok(has(buy("MightDraught"), "Bought 3×"), "QC H1: the next cycle restocks")
left = rec(S2, Xp).tokens
ok(has(buy("TitleSurgeEye"), "You need 150 Surge Tokens"), "not enough tokens")
eq(st(S2, Xp).coins, coinsX, "the exchange never moves coins")
ok(has(S2.cmd(Xp, "surgeInfo").message, "Surge Token"), "the schedule line")
ok(has(S2.cmd(Xp, "surgeTitle", "none").message, "hidden") and Xp.attrs.SurgeTitle == "", "hide the title")
S2.leave(Xp)
local px = profileOf(store, 9601).surges
ok(px.tokens == left and px.titles.Surgerider == true and px.spent == 200 - left and px.bought.SurgeglassPickaxe == true, "tokens, titles, purchases and spending persist")
-- Malformed saved data is cleaned on load.
Xp = S2.join(9601, function(pr) pr.surges = {tokens = "lots", cur = {k = -3}, paid = "x", titles = {Hack = true}, bought = "x"} end)
local rx = rec(S2, Xp)
ok(rx.tokens == 0 and rx.cur == nil and rx.titles.Hack == nil and next(rx.bought) == nil, "a malformed record migrates to a clean one")
-- QC M7: identical cast→reel timings stop scoring; varied ones keep scoring (the server's own check).
do
	local okAll = true
	for i3 = 1, SG.REEL_RING - 1 do okAll = okAll and S2.surges.reelOk(77, 2.05) end
	ok(okAll and not S2.surges.reelOk(77, 2.05), "QC M7: " .. SG.REEL_RING .. " identical reels in a row stop scoring")
	ok(S2.surges.reelOk(77, 2.6), "QC M7: a varied reel scores again")
	local varied = true
	for i3 = 1, 20 do varied = varied and S2.surges.reelOk(78, 1.5 + (i3 % 7) * 0.13) end
	ok(varied, "QC M7: human-like timings always score")
end
-- QC M3: ranks need enough qualifying contributors present, and never on a private server.
do
	local KB2 = findK(SG.at(clock.utc).k + 1, function(w) return w.event.kind == "bounty" end)
	local WB2 = SG.window(KB2)
	local SQ, SP = server(0), server(0)
	SP.game.PrivateServerId = "vip-1"
	ok(SP.surges.privateServer() and not SQ.surges.privateServer(), "QC M3: the private server is recognised")
	local pub, priv = {}, {}
	for i4 = 1, 4 do
		pub[i4] = seed(SQ, 9700 + i4, function(pr) pr.xp.Combat = X[70] end)
		priv[i4] = seed(SP, 9710 + i4, function(pr) pr.xp.Combat = X[70] end)
	end
	at(WB2.starts + 1)
	tickAll()
	for mm = 0, 3 do
		at(WB2.starts + mm * 60 + 2)
		for i4 = 1, 4 do
			for _ = 1, (if i4 == 1 then 3 else 2) do kill(SQ, pub[i4], WB2.bounty, true); kill(SP, priv[i4], WB2.bounty, true) end
		end
	end
	at(WB2.ends + 1)
	tickAll()
	local t1, t2, t3 = rec(SQ, pub[1]).tokens, rec(SQ, pub[2]).tokens, rec(SQ, pub[3]).tokens
	eq(t1 - t2, SG.TOP_BONUS[1], "QC M3: first place pays with 4 qualifying contributors")
	eq(t2, t3, "QC M3: second place needs 6 (no bonus)")
	eq(rec(SP, priv[1]).tokens, rec(SP, priv[2]).tokens, "QC M3: no ranks on a private server")
	eq(rec(SP, priv[1]).tokens, t2, "QC M3: the private top scorer earns what an unranked public one does")
	ok(SG.tierFor(rec(SQ, pub[1]).history[1].s, 4, 12) ~= nil, "QC M7: credited kills count as distinct work")
end
for _, sv in ipairs(servers) do if sv.up then noWarnings(sv, "server") end end
local partB = checks - partA
print("PASS: " .. partB .. " Sky Surges server assertions.")

------------------------------------------------------------------------------
-- Part C: combat.server.lua logic (the incursion hooks)
------------------------------------------------------------------------------
local Combat
load("combat.server.lua", {Vector3 = Vector3, CFrame = CFrame, Color3 = roblox.Color3, __CombatTestHarness = function(exports) Combat = exports end})
assert(Combat, "combat harness")
do
	local w = {clock = 100, calls = {}, list = {}, positions = {}, alive = {}}
	local L2 = Combat.createLogic({
		Data = Data, Progression = P,
		now = function() return w.clock end, time = function() return 5000 end, rng = function() return 0.5 end,
		players = function() return w.list end,
		alive = function(p) return w.alive[p] == true end,
		position = function(p) return w.positions[p] end,
		heal = function() end,
		bridge = function(op, player, payload, done)
			table.insert(w.calls, {op = op, player = player, payload = payload})
			if op == "stats" then return {stats = {damage = 100000, strength = 0, critChance = 0, critDamage = 0, attackSpeed = 0}, combatLevel = 90} end
			if done then done(nil) end
			return nil
		end,
		lineOfSight = function() return true end, teleport = function() return true end, moving = function() return false end,
	})
	local origin = Vector3.new(0, 0, 0)
	local hero = {Name = "hero", UserId = 1}
	w.list = {hero}
	w.positions[hero] = Vector3.new(3, 0, 0)
	w.alive[hero] = true
	local mq = L2.addMarker("q", "ShaleCrawler", 1, origin, "Quarry")
	local mm = L2.addMarker("m", "BramblebackBoar", 1, origin, "Meadow")
	L2.dueSpawns()
	local function killOne(marker, name)
		local model = {Name = name}
		local r = L2.register(marker, model, origin)
		w.clock += 2
		local res = L2.attack(hero, "attack", model)
		assert(res and res.killed, "the hit kills " .. name)
		return r
	end
	killOne(mq, "q1")
	local normal = mq.queue[#mq.queue] - w.clock
	-- QC M4 (lead): ordinary markers keep their pace; the incursion adds event-only spawns.
	L2.setSurgeWave(9, "Quarry")
	local keys = L2.surgeWaveKeys()
	eq(#keys, 1, "QC M4: one event-only spawn beside each region marker (one marker here)")
	local wm = L2.marker(keys[1])
	ok(wm and wm.surgeSpawn and wm.id == "ShaleCrawler" and wm.region == "Quarry", "QC M4: the event spawn copies its marker")
	killOne(mq, "q2")
	ok(math.abs((mq.queue[#mq.queue] - w.clock) - normal) < 1e-6, "QC M4: the ordinary marker keeps its normal respawn during the incursion")
	w.calls = {}
	local wr = killOne(wm, "wave1")
	ok(wr.surgeSpawn, "QC M4: the record is an event spawn")
	ok(math.abs((wm.queue[#wm.queue] - w.clock) - normal * SG.INCURSION_RESPAWN) < 1e-6, "QC M4: only event spawns run at the fast cadence")
	local kp, xpCalls = nil, 0
	for _, c in ipairs(w.calls) do
		if c.op == "kill" then kp = c.payload end
		if c.op == "combatXp" then xpCalls += 1 end
	end
	ok(kp and kp.surge == true, "QC M4: the kill bridge marks the event spawn")
	eq(xpCalls, 0, "QC M4: event spawns pay no combat XP")
	killOne(mm, "m1")
	ok(math.abs((mm.queue[#mm.queue] - w.clock) - L2.respawnDelay(Data.Monsters.BramblebackBoar)) < 1e-6, "other regions keep their pace")
	eq(#L2.setSurgeWave(9, "Quarry"), 0, "QC M4: the same surge never doubles its spawns")
	L2.setSurgeWave(nil)
	eq(L2.marker(keys[1]), nil, "QC M4: the bell removes the event spawns")
	eq(#L2.surgeWaveKeys(), 0, "QC M4: none left")
	eq(L2.championSpot("Quarry").id, "ShaleCrawler", "the Champion rises at the region's strongest marker")
	local cm = L2.addMarker("surgeChampion:9", "ShaleCrawler", 1, origin, "Quarry", {champion = true, once = true})
	local due = L2.dueSpawns()
	local found = false
	for _, mk in ipairs(due) do if mk == cm then found = true end end
	ok(found, "the Champion spawns")
	local champModel = {Name = "champ"}
	local cr = L2.register(cm, champModel, origin)
	local def = Data.Monsters.ShaleCrawler
	ok(cr.champion and cr.maxHp == def.hp * SG.CHAMPION_HP and cr.level == def.level + 5 and cr.name == "Sundered " .. def.name, "the Sundered Champion: ×" .. SG.CHAMPION_HP .. " health, +5 levels")
	w.calls = {}
	w.clock += 2
	local res = L2.attack(hero, "attack", champModel)
	while res and not res.killed do w.clock += 2; res = L2.attack(hero, "attack", champModel) end
	ok(res and res.killed, "the Champion falls")
	local payload
	for _, c in ipairs(w.calls) do if c.op == "kill" then payload = c.payload end end
	ok(payload and payload.champion == true and payload.monster == "ShaleCrawler", "the kill bridge names the Champion")
	eq(L2.marker("surgeChampion:9"), nil, "the Champion never respawns")
	ok(L2.championSpot("Quarry").champion == nil, "the Champion marker never seeds another Champion")
	-- An ordinary kill's payload carries no champion flag.
	w.calls = {}
	killOne(mq, "q4")
	for _, c in ipairs(w.calls) do if c.op == "kill" then eq(c.payload.champion, nil, "ordinary kills are not the Champion") end end
	-- Removing a live Champion (the bell) despawns it.
	local cm2 = L2.addMarker("surgeChampion:10", "ShaleCrawler", 1, origin, "Quarry", {champion = true, once = true})
	L2.register(cm2, {Name = "champ2"}, origin)
	eq(#L2.removeMarker("surgeChampion:10"), 1, "the bell despawns a standing Champion")
end
local src = fs.readFile("combat.server.lua")
ok(has(src, "GetAttributeChangedSignal(Data.Surges and Data.Surges.ATTR"), "combat watches the live surge attribute")
ok(has(src, 'model:SetAttribute("SurgeChampion", true)'), "the Champion's model is marked for the client")
local partC = checks - partA - partB
print("PASS: " .. partC .. " combat hook assertions.")

------------------------------------------------------------------------------
-- Part D: client and packaging
------------------------------------------------------------------------------
local client = fs.readFile("surges.client.lua")
local project = fs.readFile("default.project.json")
ok(has(project, '"IsleSurges": { "$path": "surges.client.lua" }'), "the client is in the place")
ok(has(fs.readFile("verify.luau"), 'IsleSurges = "surges.client.lua"'), "verify.luau checks it")
for _, f in ipairs({"scripts/build.sh", "build.ps1"}) do ok(has(fs.readFile(f), "verify-surges.luau"), "suite listed in " .. f) end
ok(has(client, 'T.claimSlot("featureHud", "surge"'), "the §61 feature slot")
local Theme = fs.readFile("shared/UiTheme.lua")
ok(has(Theme, "rift = 1, surge = 0.5"), "the surge panel yields to every other feature panel")
ok(has(client, "SG.hudView(") and has(client, "V.budget(") and has(client, "V.rules(") and has(client, "T.reducedMotion(player)"), "the client draws from the shared rules (tiers, reduced motion, flashing)")
ok(has(client, 'cue:Fire("surge"'), "the §50 ambience cue hook")
ok(not has(client, "InvokeServer") and has(client, 'actions:Fire("surgeInfo")'), "the client only asks (no grant path)")
local n = 0
for verb in string.gmatch(client, 'actions:Fire%("(%w+)"') do n += 1; ok(verb == "surgeInfo" or verb == "snapshot", "client verb " .. verb) end
ok(n >= 2, "client verbs found")
local okc, err = pcall(luau.compile, client)
ok(okc, "the client compiles: " .. tostring(err))
local server = fs.readFile("server.server.lua")
for _, verb in ipairs({"surgeBuy", "surgeTitle", "surgeInfo"}) do ok(has(server, 'verb=="' .. verb .. '"'), "server verb " .. verb) end
ok(has(server, "Surges.harvest and Surges.harvest(player,p,resource,node,xpRaw,event.xpMult,elapsed,result.tool)"), "the §42 harvest hook")
ok(select(2, string.gsub(client, "V%.acquire%(", "")) >= 4, "QC L6: every pooled VFX object goes through SG.Vfx.acquire")
ok(has(server, "pcall(Surges.kill,player,p,monsterId,monster,payload)"), "the kill hook")
ok(has(server, "if Surges.drain then pcall(Surges.drain) end"), "the shutdown hook")
print("PASS: " .. (checks - partA - partB - partC) .. " client / packaging assertions.")
print("verify-surges: " .. checks .. " checks passed.")
print("SUITE-END verify-surges.luau")
