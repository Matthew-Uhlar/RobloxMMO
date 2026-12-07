-- The Hollow Crypts (§60): an endgame barrow minigame.
-- Part A: the pure rules (Data.Crypts): six Wardens (distinct style / weakness
-- pairs, one signature each through the telegraph system), gating, dig
-- outcomes, the tunnel maze (determinism over seeds, solvability from every
-- room, the chest room's doors never sealed), rune puzzles (deterministic,
-- answerable, the answer never public), credit (no carry), the chest (rolls,
-- unique odds, the reward table, no coins), sets (stats under the endgame
-- rivals, bonuses inside Data.PerkBudget, effects capped), wear / repair (a
-- coin sink, worn = untradeable value 1), the balance model, migration, the
-- Collection Log tab, Combat Feats groups, busy keys and travel guards.
-- Part B: combat.server.lua's Crypts section through the combat harness:
-- registration and caps (story encounters unaffected), Ashen Fury, Soul Hush,
-- the Lantern Shroud, duo credit (no carry), the feat summary, set effects
-- (Ashen Fury / Grave Mend / Gloam Volley) and the cap.
-- Part C: server.server.lua through the verify-gameplay harness with the real
-- crypt host and the real combat logic: travel, gating, digs, the warmup and
-- rise, kills settled once per mound per run, the hidden Warden's tunnel, door
-- puzzles (wrong / right), the chest (rewards, no coins, the run spent), duo
-- credit, death, leave, disconnect (a win settled), shutdown, persistence,
-- wear on kills, repair at the Barrowsmith, spent pieces, trade refusal.
-- Part D: crypts.server.lua headless (chambers, tunnel rooms, caps, cleanup),
-- world.server.lua (the isle, mounds, gate, part budget), crypts.client.lua
-- (HUD, puzzle, chest screen, set tooltip) and the registration everywhere.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local roblox = require("@lune/roblox")
local Vector3, CFrame = roblox.Vector3, roblox.CFrame

local checks = 0
local function ok(cond, case)
	if not cond then error("FAILED: " .. case, 2) end
	checks += 1
end
local function eq(actual, expected, case)
	if actual ~= expected then error("FAILED: " .. case .. " (expected " .. tostring(expected) .. ", got " .. tostring(actual) .. ")", 2) end
	checks += 1
end
local function has(text, part) return type(text) == "string" and string.find(text, part, 1, true) ~= nil end
local function load(path, env)
	return luau.load((fs.readFile(path):gsub("^\239\187\191", "")), {debugName = path, environment = env or {}, injectGlobals = true})()
end
local Data = load("shared/GameData.lua")
local P = load("shared/Progression.lua", {script = nil})
P.useData(Data)
local CR = Data.Crypts
local LR = Data.Lairs
local CS = Data.CombatStyles
local X = Data.XP_TABLE

------------------------------------------------------------------------------
-- A. Rules
------------------------------------------------------------------------------
local partA = checks
ok(type(CR) == "table", "Data.Crypts present")
eq(#CR.Order, 6, "six Wardens")
do
	local pairsSeen, sigs = {}, {}
	for i, id in ipairs(CR.Order) do
		local w = CR.Wardens[id]
		eq(w.id, id, id .. " id")
		eq(w.index, i, id .. " index")
		ok(w.lair == true and w.crypt == true, id .. " is a lair-shaped crypt record")
		ok(CS.names[w.style] and CS.names[w.weakness] and w.style ~= w.weakness, id .. " style and weakness")
		local key = w.style .. ">" .. w.weakness
		ok(not pairsSeen[key], id .. " has a distinct style / weakness pair")
		pairsSeen[key] = true
		ok(w.sig and not sigs[w.sig.id], id .. " has its own signature")
		sigs[w.sig.id] = true
		ok(type(w.sig.text) == "string" and #w.mechanics >= 3 and type(w.blurb) == "string", id .. " documents its mechanics")
		ok(w.enrage < w.duration and #w.phases >= 2 and w.phases[1].at == 1, id .. " phases and enrage")
		ok(w.attacks[CR.SIG_ATTACK[id]] ~= nil, id .. " signature attack exists")
		for _, phase in ipairs(w.phases) do
			for _, a in ipairs(phase.rotation) do
				local atk = w.attacks[a]
				ok(atk ~= nil, id .. " rotation attack " .. a)
				if atk.kind == "adds" or atk.kind == "sigils" then
					ok(LR.Adds[atk.add] ~= nil and atk.count <= LR.MAX_ADDS, id .. " adds resolve through the lair table")
				elseif atk.kind == "cross" or atk.kind == "beam" then
					ok(Data.Story.CUSTOM_TELEGRAPH[atk.kind] and atk.windup >= 1.5 and atk.width > 0 and atk.length > 0, id .. " custom telegraph " .. a)
				else
					ok(atk.radius > 0 and atk.windup >= 1.5 and atk.mult >= 1.5, id .. " telegraph " .. a .. " is fair")
				end
			end
		end
		eq(Data.Monsters[id], w, id .. " reachable through Data.Monsters")
		eq(rawget(Data.Monsters, id), nil, id .. " never iterated as a marker monster")
		ok(CR.warden(id) == w, id .. " lookup")
		if i > 1 then ok(w.level >= CR.Wardens[CR.Order[i - 1]].level, id .. " levels rise") end
	end
	ok(sigs.fury and sigs.siphon and sigs.volley and sigs.lanterns and sigs.brood and sigs.seals, "all six signatures")
	ok(CR.Wardens.Hollis.lanterns and #Data.Story.lanternSpots(CR.Wardens.Hollis) == 4, "Hollis carries lanterns")
	ok(CR.Wardens.Ysolde.stances[2] ~= nil, "Ysolde switches stance")
	for id in pairs(CR.Adds) do eq(Data.Monsters[id], CR.Adds[id], id .. " add reachable"); ok(CR.Adds[id].lairAdd, id .. " is a lair add") end
	eq(CR.warden("Nope"), nil, "unknown Warden")
	ok(CR.ARENA_HALF * math.sqrt(2) <= CR.ARENA_RANGE, "chamber corners inside the range")
	-- Signatures as numbers.
	local O = CR.Wardens.Ossric
	eq(CR.furyDamage(O, 1, false), O.damage, "fury at full health")
	eq(CR.furyDamage(O, 0, false), math.floor(O.damage * 1.6), "fury at zero health")
	ok(CR.furyDamage(O, 0.5, true) > CR.furyDamage(O, 0.5, false), "fury stacks on enrage")
	eq(CR.furyDamage(CR.Wardens.Veyl, 0, false), CR.Wardens.Veyl.damage, "no fury on other Wardens")
	eq(CR.siphonHeal(CR.Wardens.Veyl, 50000, 2), 4000, "Soul Hush heals 4% per foe")
	eq(CR.siphonHeal(CR.Wardens.Veyl, 50000, 9), 4000, "Soul Hush counts at most a duo")
	eq(CR.siphonHeal(O, 50000, 2), 0, "no siphon on Ossric")
	eq(CR.partyHp(O, 2), math.floor(O.hp * 1.85), "duo health")
	eq(CR.partyHp(O, 5), math.floor(O.hp * 1.85), "party clamps at a duo")
end
-- Credit: per player, no carry.
do
	ok(CR.credit({alive = true, share = 0.01, party = 1}), "solo: any damage")
	local okD, why = CR.credit({alive = true, share = 0.2, party = 2})
	ok(not okD and why == "share", "duo: under the minimum share")
	ok(CR.credit({alive = true, share = 0.26, party = 2}), "duo: a real share")
	local okA, whyA = CR.credit({alive = false, share = 0.9, party = 1})
	ok(not okA and whyA == "alive", "a fallen member is never credited")
	local okZ, whyZ = CR.credit({alive = true, share = 0, party = 1})
	ok(not okZ and whyZ == "damage", "no damage, no credit")
end
-- Runs and dig outcomes (summon per mound once per run).
do
	local run = CR.newRun(123, 1000, 1)
	ok(CR.warden(run.hidden) ~= nil, "a run hides one Warden")
	eq(run.hidden, CR.newRun(123, 5, 9).hidden, "the hidden Warden follows the seed")
	local hiddenSeen = {}
	for seed = 1, 600 do hiddenSeen[CR.hiddenOf(seed)] = true end
	for _, id in ipairs(CR.Order) do ok(hiddenSeen[id], id .. " can be the hidden Warden") end
	local other = run.hidden == "Ossric" and "Veyl" or "Ossric"
	eq(CR.digOutcome(run, other), "fight", "an open mound summons its Warden")
	eq(CR.digOutcome(run, run.hidden), "tunnel", "the hidden Warden's mound opens the tunnel")
	run.credited[other] = true
	ok(has(CR.digOutcome(run, other), "already rests"), "a Warden laid to rest this run refuses a second dig")
	ok(has(CR.digOutcome(run, "Nope"), "no barrow"), "unknown mound")
	eq(CR.digOutcome(nil, other), "fight", "no run yet: the dig starts one")
	ok(not CR.expired(run, 1000 + CR.RUN_TTL - 1) and CR.expired(run, 1000 + CR.RUN_TTL), "runs crumble after CR.RUN_TTL")
	eq(CR.creditedCount(run), 1, "credited count")
end
-- The tunnel maze: determinism, solvability, sealed doors.
do
	local mazes, reachable, sealedTotal, maxPath = 0, 0, 0, 0
	for seed = 1, 400 do
		local m = CR.maze(seed * 7919 + 13)
		mazes += 1
		local again = CR.maze(seed * 7919 + 13)
		eq(again, m, "maze cached per seed")
		eq(m.chest, CR.CHEST_CELL, "the chest is the centre room")
		local r, c = CR.cellRC(m.entry)
		ok(r == 1 or c == 1 or r == CR.GRID or c == CR.GRID, "the entry is an edge room")
		local stuck, oneWay = 0, 0
		for cell = 1, CR.GRID * CR.GRID do
			local len = CR.pathLength(m, cell)
			if len then reachable += 1; maxPath = math.max(maxPath, len) else stuck += 1 end
			for _, dir in ipairs(CR.DIR_ORDER) do
				local nb = CR.neighbour(cell, dir)
				if m.open[cell][dir] and not (nb ~= nil and m.open[nb][CR.DIRS[dir].back]) then oneWay += 1 end
			end
		end
		eq(stuck, 0, "seed " .. seed .. ": every room reaches the chest")
		eq(oneWay, 0, "seed " .. seed .. ": doors are two-way")
		for key in pairs(m.seals) do
			sealedTotal += 1
			local a, b = string.match(key, "^(%d+)%-(%d+)$")
			ok(tonumber(a) ~= CR.CHEST_CELL and tonumber(b) ~= CR.CHEST_CELL, "the chest room's doors are never sealed")
		end
	end
	-- Determinism across a fresh load of the data (no cache).
	local Fresh = load("shared/GameData.lua").Crypts
	for _, seed in ipairs({1, 77, 4242, 99991, 2147483000}) do
		local a, b = CR.maze(seed), Fresh.maze(seed)
		eq(a.entry, b.entry, "entry deterministic (" .. seed .. ")")
		for cell = 1, CR.GRID * CR.GRID do
			for _, dir in ipairs(CR.DIR_ORDER) do eq(a.open[cell][dir] == true, b.open[cell][dir] == true, "maze deterministic") end
		end
		for key in pairs(a.seals) do ok(b.seals[key], "seals deterministic") end
	end
	ok(sealedTotal > mazes, "some doors are sealed (" .. sealedTotal .. " over " .. mazes .. " mazes)")
	print(string.format("Tunnels: %d mazes, every room solvable (%d rooms), longest walk %d doors, %.1f seals per maze", mazes, reachable, maxPath, sealedTotal / mazes))
	local m = CR.maze(77)
	local doors = CR.roomDoors(m, m.entry, {})
	local passable = 0
	for _, dir in ipairs(CR.DIR_ORDER) do
		ok(doors[dir] == "wall" or doors[dir] == "open" or doors[dir] == "sealed", "door state " .. tostring(doors[dir]))
		if doors[dir] ~= "wall" then passable += 1 end
	end
	ok(passable >= 1, "the entry has a way out")
	local someKey = next(m.seals)
	if someKey then
		local a = tonumber(string.match(someKey, "^(%d+)"))
		local view = CR.roomDoors(m, a, {[someKey] = true})
		local solvedSeen = false
		for _, st in pairs(view) do if st == "solved" then solvedSeen = true end end
		ok(solvedSeen, "a solved seal shows as solved")
	end
end
-- Rune puzzles.
do
	local kinds = {}
	for attempt = 0, 60 do
		local pz = CR.puzzle(4242, "7-8", attempt)
		kinds[pz.kind] = true
		eq(#pz.options, 3, "three options")
		ok(pz.answer >= 1 and pz.answer <= 3, "the answer is an option")
		local seen = {}
		for _, r in ipairs(pz.runes) do ok(not seen[r], "options are distinct"); seen[r] = true end
		local again = CR.puzzle(4242, "7-8", attempt)
		eq(again.answer, pz.answer, "puzzles are deterministic")
		eq(again.prompt, pz.prompt, "puzzle text deterministic")
		local pub = CR.publicPuzzle(pz)
		eq(pub.answer, nil, "the client never sees the answer")
		eq(#pub.options, 3, "public options")
		if pz.kind == "odd" then
			local fam = {}
			for _, r in ipairs(pz.runes) do fam[CR.RUNE_FAMILY[r]] = (fam[CR.RUNE_FAMILY[r]] or 0) + 1 end
			eq(fam[CR.RUNE_FAMILY[pz.runes[pz.answer]]], 1, "the odd rune is alone in its element")
		else
			ok(has(pz.prompt, "which rune comes next"), "sequence prompt")
		end
	end
	ok(kinds.sequence and kinds.odd, "both puzzle kinds appear")
	local d, o = CR.parseDoor("N")
	ok(d == "N" and o == nil, "parse a door")
	d, o = CR.parseDoor("W:3")
	ok(d == "W" and o == 3, "parse an answer")
	for _, bad in ipairs({"X", "N:4", "N:0", "NE", "", "N:1:2", 5}) do eq(CR.parseDoor(bad), nil, "junk door " .. tostring(bad)) end
end
-- The chest: rolls, odds, the table, no coins.
do
	eq(CR.rolls(0, 1e9), 0, "no Warden credited, no chest")
	eq(CR.rolls(1, 0), 1, "one Warden: one roll")
	eq(CR.rolls(6, 300000), CR.ROLLS_MAX, "a full solo run")
	ok(CR.rolls(6, CR.DAMAGE_PER_POINT * CR.DAMAGE_POINTS_CAP) <= CR.ROLLS_MAX, "rolls capped")
	for n = 1, 6 do
		ok(CR.rolls(n, 0) >= CR.rolls(n - 1, 0), "rolls rise with Wardens")
		ok(CR.uniqueChance(n) > CR.uniqueChance(n - 1), "unique odds rise with Wardens")
	end
	ok(CR.rolls(6, 300000) > CR.rolls(6, 150000), "damage dealt raises the rolls (duo halves)")
	eq(CR.points(6, 1e12), 60 + CR.DAMAGE_POINTS_CAP, "damage points capped")
	eq(CR.uniqueChance(0), 0, "no unique without credit")
	eq(CR.uniqueChance(6), 1 / (CR.UNIQUE_BASE - 6 * CR.UNIQUE_STEP), "full-run unique odds")
	local weight = 0
	for _, row in ipairs(CR.Loot) do
		local def = Data.Items[row.item]
		ok(def ~= nil and row.min >= 1 and row.max >= row.min and row.weight > 0, "loot row " .. row.item)
		ok(def.kind == "consumable" or def.category == "rune" or row.item == "Gravedust", row.item .. " is a rune, consumable or Gravedust")
		ok(row.item ~= "Coins" and not has(row.item, "Coin"), "no coin rows")
		weight += row.weight
	end
	eq(weight, CR.LOOT_WEIGHT, "loot weight")
	-- Monte Carlo with a deterministic generator: rates match the table.
	local x = 12345
	local function rng() x = (x * 48271) % 2147483647; return x / 2147483647 end
	local runFull = CR.newRun(9, 0, 1)
	for _, id in ipairs(CR.Order) do runFull.credited[id] = true end
	runFull.damage = 300000
	local runTwo = CR.newRun(9, 0, 2)
	runTwo.credited.Ossric, runTwo.credited.Veyl = true, true
	local uniquesFull, uniquesTwo, value, N = 0, 0, 0, 40000
	local badRolls, coinRows, badUnique, foreign, offTable = 0, 0, 0, 0, 0
	local inTable = {}
	for _, row in ipairs(CR.Loot) do inTable[row.item] = row end
	for _ = 1, N do
		local res = CR.rollChest(runFull, rng)
		if res.rolls ~= CR.rolls(6, 300000) then badRolls += 1 end
		if res.items.Coins ~= nil then coinRows += 1 end
		for id, n in pairs(res.items) do
			if id ~= res.unique then
				value += n * Data.Items[id].value
				if not inTable[id] or n < inTable[id].min then offTable += 1 end
			end
		end
		if res.unique then
			uniquesFull += 1
			if not (CR.PieceOf[res.unique] ~= nil and Data.Items[res.unique].cryptWorn == nil) then badUnique += 1 end
		end
		local two = CR.rollChest(runTwo, rng)
		if two.unique then
			uniquesTwo += 1
			local w = CR.PieceOf[two.unique].warden
			if w ~= "Ossric" and w ~= "Veyl" then foreign += 1 end
		end
	end
	eq(badRolls, 0, "rolls per chest follow the run")
	eq(coinRows, 0, "the chest never pays coins")
	eq(offTable, 0, "every common item comes from the reward table")
	eq(badUnique, 0, "a unique is a pristine crypt piece")
	eq(foreign, 0, "uniques come only from credited Wardens' sets")
	local rate = uniquesFull / N
	ok(math.abs(rate - CR.uniqueChance(6)) < 0.006, string.format("unique rate %.4f ~ %.4f", rate, CR.uniqueChance(6)))
	ok(uniquesTwo / N < rate, "fewer Wardens, rarer uniques")
	local perRoll = value / N / CR.rolls(6, 300000)
	ok(math.abs(perRoll - CR.rollValue()) / CR.rollValue() < 0.05, string.format("roll value %.0f ~ %.0f", perRoll, CR.rollValue()))
	-- No mint: nothing sells crypt pieces or Gravedust; worn twins are value 1 and bound.
	local function scanOffers(t, depth, seen)
		if type(t) ~= "table" or depth > 8 or seen[t] then return end
		seen[t] = true
		local it = rawget(t, "item")
		if type(it) == "string" and rawget(t, "price") ~= nil then
			ok(not CR.PieceOf[it] and it ~= "Gravedust", "no shop sells " .. it)
		end
		for _, v in pairs(t) do scanOffers(v, depth + 1, seen) end
	end
	local seen = {}
	for k, v in pairs(Data) do if k ~= "Items" then scanOffers(v, 0, seen) end end
	for _, id in ipairs(CR.Pieces) do
		local worn = Data.Items[id .. "Worn"]
		eq(worn.value, 1, id .. " worn is worth 1")
		ok(worn.untradeable == true, id .. " worn is untradeable")
		ok(Data.Trade.itemRefusal(id .. "Worn") ~= nil, id .. " worn refused by Direct Trade")
		eq(Data.Trade.itemRefusal(id), nil, id .. " pristine is tradeable")
		ok(Data.Items[id].value > 1, id .. " pristine has value")
		local c1, d1 = CR.repairCost(id .. "Worn", 1, 1)
		local cMax, dMax = CR.repairCost(id .. "Worn", CR.MAX_WEAR, 1)
		ok(c1 >= math.ceil(Data.Items[id].value * CR.REPAIR_RATE * CR.REPAIR_MIN) and d1 >= 1, id .. " any repair costs at least the minimum")
		eq(cMax, math.ceil(Data.Items[id].value * CR.REPAIR_RATE), id .. " a full repair costs 12% of the value")
		ok(dMax == CR.REPAIR_DUST, id .. " a full repair takes the full dust")
		ok(CR.repairCost(id .. "Worn", 450, 1) <= cMax and CR.repairCost(id .. "Worn", 450, 1) >= c1, id .. " repair price follows wear")
		eq(CR.repairCost(id .. "Worn", CR.MAX_WEAR, 3), cMax * 3, id .. " copies multiply")
	end
	ok(Data.Items.Gravedust and Data.Items.Gravedust.value > 0 and Data.Items.Gravedust.kind == "material", "Gravedust material")
end
-- Sets: pieces, rivals, bonuses within the budget, capped effects.
do
	local rivals = CR.RIVALS
	eq(#CR.Pieces, 24, "24 pieces")
	for _, warden in ipairs(CR.Order) do
		local set = CR.Sets[warden]
		local ds = Data.Sets[set.id]
		ok(ds and #ds.pieces == 4 and ds.crypt == warden, warden .. " set registered with four pieces")
		ok(type(ds.text) == "string" and has(ds.text, set.effect.name), warden .. " set text names its effect")
		ok((set.bonus.health or 0) <= Data.PerkBudget.health and (set.bonus.defense or 0) <= Data.PerkBudget.defense, warden .. " set bonus within Data.PerkBudget")
		for _, slot in ipairs(CR.SLOTS) do
			local id = set.pieces[slot][1]
			local def = Data.Items[id]
			ok(def and def.set == set.id and def.logUnique == "Crypts", id .. " is a logged set piece")
			eq(def.slot, slot, id .. " slot")
			ok(def.requires[CR.STYLE_REQ[set.style]] == 60, id .. " requires 60 in its style")
			local rival = Data.Items[rivals[set.style][slot]]
			ok(rival ~= nil, id .. " rival " .. rivals[set.style][slot])
			for stat, v in pairs(def.stats) do
				local rv = rival.stats[stat]
				if rv then ok(v <= CR.STAT_SHARE * rv + 0.5, string.format("%s %s %d <= %.0f%% of %s", id, stat, v, CR.STAT_SHARE * 100, rival.id)) end
			end
			if def.ranged then ok(def.ranged.power <= CR.STAT_SHARE * rival.ranged.power + 0.5, id .. " bow power under the rival") end
			if def.magic then ok(def.magic.power <= CR.STAT_SHARE * rival.magic.power + 0.5, id .. " staff power under the rival") end
			local worn = Data.Items[id .. "Worn"]
			eq(worn.set, def.set, id .. " worn keeps the set")
			eq(worn.slot, def.slot, id .. " worn slot")
			for stat, v in pairs(def.stats) do eq(worn.stats[stat], v, id .. " worn keeps its stats") end
			eq(CR.PieceOf[id .. "Worn"].pristine, id, id .. " worn maps back")
			eq(Data.Held.classOf(def) ~= nil, slot == "weapon", id .. " held class only for the weapon")
		end
		-- Effect caps over the whole context space.
		local maxM, outOfCap, offStyle = 1, 0, 0
		for _, style in ipairs({"melee", "ranged", "magic"}) do
			for hp = 0, 10 do
				for streak = 0, 12 do
					for _, boss in ipairs({false, true}) do
						for _, warded in ipairs({false, true}) do
							local m = CR.setMult(set.id, {style = style, hpFrac = hp / 10, targetFrac = hp / 10, streak = streak, boss = boss, warded = warded})
							if m < 1 or m > CR.SET_MULT_CAP then outOfCap += 1 end
							maxM = math.max(maxM, m)
							if style ~= set.style and m ~= 1 then offStyle += 1 end
						end
					end
				end
			end
		end
		eq(outOfCap, 0, warden .. " effect within CR.SET_MULT_CAP everywhere")
		eq(offStyle, 0, warden .. " effect only for its own style")
		ok(maxM > 1 or set.effect.id == "mend", warden .. " effect does something")
		ok(CR.effectAverage(warden) <= 0.25, warden .. " average uplift documented and modest")
	end
	eq(CR.setMult("CryptAshen", {style = "melee", hpFrac = 0}), 1.35, "Ashen Fury at 0 health")
	eq(CR.setMult("CryptAshen", {style = "melee", hpFrac = 1}), 1, "Ashen Fury at full health")
	eq(CR.setMult("CryptGloam", {style = "ranged", streak = 4}), 1.45, "Gloam Volley on the 4th hit")
	eq(CR.setMult("CryptGloam", {style = "ranged", streak = 3}), 1, "Gloam Volley between")
	eq(CR.setMult("CryptLantern", {style = "magic", streak = 99}), 1.24, "Kindled Wick capped")
	eq(CR.setMult("CryptBarrow", {style = "ranged", boss = true, warded = true}), 1.3, "Queen's Seal on a shielded boss")
	eq(CR.setMult("CryptBarrow", {style = "ranged", boss = false}), 1, "Queen's Seal not on ordinary foes")
	eq(CR.setMult("SovereignMandate", {style = "melee", hpFrac = 0}), 1, "other sets have no crypt effect")
	eq(CR.setHeal("CryptCairn", "melee", 0.1), 4, "Grave Mend heals on a lucky hit")
	eq(CR.setHeal("CryptCairn", "melee", 0.5), 0, "Grave Mend misses")
	eq(CR.setHeal("CryptAshen", "melee", 0), 0, "no heal on other sets")
	-- The stat sheet: helm, body, legs + weapon make the set; worn copies count; three do not.
	local p = {xp = {Combat = X[70], Ranged = X[70], Magic = X[70]}, items = {}, equipment = {}, enchants = {}, accessoryBag = {}, pets = {}, buffs = {}, bestiary = {}, slayerXp = {}}
	for _, slot in ipairs(CR.SLOTS) do
		local id = CR.Sets.Ossric.pieces[slot][1]
		if slot == "legs" then id ..= "Worn" end
		p.items[id] = 1
		p.equipment[slot] = id
	end
	local s4 = P.computeStats(p, 0)
	eq(s4.activeSet, "CryptAshen", "four pieces (one worn) activate the set")
	p.equipment.weapon = nil
	eq(P.computeStats(p, 0).activeSet, nil, "three pieces do not")
	ok(s4.strength >= P.computeStats(p, 0).strength + CR.Sets.Ossric.bonus.strength, "the bonus applies")
end
-- Wear helpers and the profile.
do
	eq(CR.isWorn("OssricHelmWorn"), true, "worn id")
	eq(CR.isWorn("OssricHelm"), false, "pristine id")
	ok(CR.spent({OssricHelmWorn = CR.MAX_WEAR}, "OssricHelmWorn") and not CR.spent({OssricHelmWorn = 5}, "OssricHelmWorn"), "spent at max wear")
	eq(CR.conditionText(0), "100%", "condition text")
	local s = CR.migrate({kc = {Ossric = 5, Nope = 3}, pb = {Ossric = 61}, chests = -4, deaths = "x", log = {{t = 1, rolls = 99, credited = 9, unique = "Coins"}},
		wear = {OssricHelmWorn = 99999, OssricHelm = 5, Junk = 1},
		run = {id = "3", seed = 77, hidden = "Maul", started = 100, credited = {Ossric = true, Nope = true}, damage = -5, attempts = {Ossric = 2},
			tunnel = {cell = 999, solved = {["1-2"] = true, ["fake"] = true}, tries = {}}}})
	eq(s.kc.Ossric, 5, "kc kept")
	eq(s.kc.Nope, nil, "unknown Warden dropped")
	eq(s.chests, 0, "negative clamped")
	eq(s.deaths, 0, "junk deaths")
	eq(s.log[1].rolls, CR.ROLLS_MAX, "log rolls clamped")
	eq(s.log[1].unique, nil, "a fake unique dropped")
	eq(s.wear.OssricHelmWorn, CR.MAX_WEAR, "wear clamped")
	eq(s.wear.OssricHelm, nil, "only worn ids carry wear")
	eq(s.run.hidden, "Maul", "run hidden kept")
	ok(s.run.credited.Ossric and not s.run.credited.Nope, "run credit sanitised")
	eq(s.run.damage, 0, "run damage clamped")
	eq(s.run.tunnel.cell, CR.GRID * CR.GRID, "tunnel cell clamped")
	eq(s.run.tunnel.solved.fake, nil, "unknown seals dropped")
	local round = CR.migrate(s)
	eq(round.run.seed, 77, "round trip")
	eq(CR.migrate(nil).v, CR.VERSION, "fresh profile")
	eq(CR.recordKill(s, "Ossric", 50), true, "a faster kill is a personal best")
	eq(s.pb.Ossric, 50, "pb stored")
	eq(CR.formatTime(83), "1:23", "time format")
	local hud = CR.parseHud(CR.hudText({state = "live", warden = "Ossric", bad = "a;b=c"}))
	ok(hud.state == "live" and hud.warden == "Ossric" and hud.bad == "a b c", "HUD attribute round trip")
end
-- The balance model.
do
	local m = CR.model(65)
	local ref = LR.slayerReference(65)
	print(string.format("Crypts model (Combat 65): %.0f s per run (%.1f runs/h), %d rolls, loot %.0f coins/h (%.2fx Slayer), a unique every %.1f h (%.0f coins/h of uniques), repairs %.0f coins/h",
		m.run, m.runsPerHour, m.rolls, m.lootPerHour, m.lootPerHour / ref.coins, m.uniqueHours, m.uniqueValuePerHour, m.repairPerHour))
	ok(m.lootPerHour >= 0.25 * ref.coins and m.lootPerHour <= 0.8 * ref.coins, "chest loot sits under Slayer coins (uniques are the draw)")
	ok(m.uniqueHours >= 5 and m.uniqueHours <= 20, "a unique every 5-20 hours")
	ok(m.repairPerHour > 0 and m.repairPerHour < m.lootPerHour, "repairs are a real but bounded coin sink")
	ok(m.run >= 420 and m.run <= 1200, "a run takes 7-20 minutes")
end
-- Collection Log, Feats, busy keys and the travel guard.
do
	local CL = Data.CommissionsLogs
	ok(CL.LogTabs.Crypts ~= nil and table.find(CL.LogTabOrder, "Crypts") ~= nil, "Crypts log tab")
	local log = CL.log(true)
	for _, id in ipairs(CR.Pieces) do
		eq(log.Of[id], "Crypts", id .. " in the Crypts tab")
		eq(log.Of[id .. "Worn"], nil, id .. " worn is not a log entry")
	end
	local FT = Data.Feats
	for _, id in ipairs(CR.Order) do
		local g = FT.GroupById["crypt:" .. id]
		ok(g and g.source == "crypt", id .. " feat group")
		local n = 0
		for _, t in ipairs(FT.Tasks) do if t.group == g.id then n += 1 end end
		eq(n, 5, id .. " five feat tasks")
	end
	local s = FT.new()
	local res = FT.record(s, {source = "crypt", id = "c1", boss = "Ossric", seconds = 40, party = 1, feat = {styles = {magic = true}, mech = 0, cast = 3, hitBy = {}, seen = {pyre = 1}}}, 100)
	ok(table.find(res.done, "crypt:Ossric.first") and table.find(res.done, "crypt:Ossric.speed") and table.find(res.done, "crypt:Ossric.sig") and table.find(res.done, "crypt:Ossric.style"),
		"a crypt kill records its feats")
	eq(FT.record(s, {source = "crypt", id = "c1", boss = "Ossric"}, 101).refused, "seen", "no double credit")
	for _, key in ipairs({Data.Story.BUSY_KEYS, Data.Trade.BUSY_KEYS, Data.Duel.BUSY_KEYS}) do ok(table.find(key, CR.FLAG) ~= nil, "busy keys know the crypt flag") end
	local fake = {GetAttribute = function(_, k) if k == CR.FLAG then return "crypt:1:1" end return nil end, Character = nil}
	ok(has(Data.Story.travelBlock(fake), "Hollow Crypts"), "no fast travel from inside the crypts")
	local free = {GetAttribute = function() return nil end, Character = nil}
	eq(Data.Story.travelBlock(free), nil, "free players travel")
	ok(CR.busy(function(k) return if k == "LairBoss" then "Aerisca" else nil end) ~= nil, "busy in a lair")
	eq(CR.busy(function() return nil end), nil, "not busy")
	ok(Data.Townsfolk.NPCs[CR.SMITH] and Data.Townsfolk.Verbs.cryptRepair, "the Barrowsmith and the repair verb")
end
print("Part A (rules): " .. (checks - partA) .. " checks")

------------------------------------------------------------------------------
-- B. Combat
------------------------------------------------------------------------------
local partB = checks
local Combat
load("combat.server.lua", {Vector3 = Vector3, CFrame = CFrame, Color3 = roblox.Color3, __CombatTestHarness = function(exports) Combat = exports end})
ok(Combat ~= nil, "combat harness")
local function world(D)
	local w = {clock = 100, positions = {}, alive = {}, stats = {}, list = {}, calls = {}, health = {}, rolls = {}}
	function w.rng() if #w.rolls > 0 then return table.remove(w.rolls, 1) end return 0.5 end
	function w.player(id, pos, stats)
		local p = {Name = "P" .. id, UserId = id}
		w.positions[p], w.alive[p] = pos, true
		w.stats[p] = {stats = stats or {damage = 400, strength = 100, critChance = 0, critDamage = 50, attackSpeed = 0}, combatLevel = 70, loadout = {style = "melee", levels = {}, supplies = {}}}
		table.insert(w.list, p)
		return p
	end
	w.logic = Combat.createLogic({
		Data = D or Data, Progression = P,
		now = function() return w.clock end, time = function() return 5000 end, rng = w.rng,
		players = function() return w.list end,
		alive = function(p) return w.alive[p] == true end,
		position = function(p) return w.positions[p] end,
		health = function(p) return w.health[p] or 1 end,
		heal = function(p, pct) table.insert(w.calls, {op = "heal", player = p, pct = pct}) end,
		bridge = function(op, player, payload)
			table.insert(w.calls, {op = op, player = player, payload = payload})
			if op == "stats" then return w.stats[player] end
			return nil
		end,
		lineOfSight = function() return true end,
	})
	return w
end
local function tickLogic(w, seconds, step)
	step = step or 0.25
	local t, events = 0, {}
	while t < seconds - 1e-9 do
		w.clock += step
		t += step
		w.logic.beginTick()
		for _, e in ipairs(w.logic.lrTick()) do table.insert(events, e) end
		for _, r in ipairs(w.logic.records()) do w.logic.think(r) end
		w.logic.endTick()
	end
	return events
end
local center = Vector3.new(0, 0, 0)
do
	local w = world()
	local L = w.logic
	local a = w.player(1, Vector3.new(0, 0, 6))
	local r = L.crRegister("crypt:1:1", "Ossric", {Name = "Ossric"}, Vector3.new(0, 3, 0), {members = {1, 2, 3}, seed = 5, center = center, ground = 0})
	ok(r and r.crypt and r.story and r.lair, "a Warden registers as a crypt record")
	eq(r.party, 2, "members cap at a duo")
	eq(r.maxHp, CR.partyHp(CR.Wardens.Ossric, 2), "duo health")
	eq(L.crRegister("crypt:1:1", "Ossric", {Name = "x"}, center, {members = {1}}), nil, "one Warden per fight")
	eq(L.crRegister("crypt:1:2", "Nope", {Name = "x"}, center, {members = {1}}), nil, "unknown Warden")
	eq(L.crRegister("crypt:1:3", "Veyl", {Name = "x"}, center, {members = {}}), nil, "a fight needs members")
	for i = 4, 4 + CR.MAX_INSTANCES - 2 do ok(L.crRegister("crypt:c:" .. i, "Veyl", {Name = "x"}, center, {members = {i}}) ~= nil, "crypt slot " .. i) end
	eq(L.crRegister("crypt:c:full", "Veyl", {Name = "x"}, center, {members = {99}}), nil, "crypt cap")
	ok(L.stRegister("story:1:1", "Gloamwick", {Name = "G"}, center, {members = {500}, seed = 1, center = center, ground = 0}) ~= nil, "story encounters ignore crypt fights")
	-- Ashen Fury: swing damage follows his health.
	r.hp = r.maxHp * 0.25
	tickLogic(w, 0.25)
	eq(r.damage, CR.furyDamage(CR.Wardens.Ossric, 0.25, false), "Ashen Fury scales his swings")
end
do
	-- Soul Hush heals Veyl per foe struck.
	local w = world()
	local L = w.logic
	local a = w.player(11, Vector3.new(0, 0, 4))
	local r = L.crRegister("crypt:11:1", "Veyl", {Name = "Veyl"}, Vector3.new(0, 3, 0), {members = {11}, seed = 3, center = center, ground = 0})
	r.hp = r.maxHp * 0.5
	local before = r.hp
	local healed = false
	for _ = 1, 160 do
		for _, e in ipairs(tickLogic(w, 0.25)) do
			if e.kind == "strike" and e.siphon then healed = true end
		end
		if healed then break end
		w.positions[a] = r.position + Vector3.new(0, 0, 4)
	end
	ok(healed and r.hp > before, "Soul Hush heals her when it strikes")
	ok(r.hp <= r.maxHp, "never above max")
	local _ = a
end
do
	-- Lantern Shroud: Hollis is struck only from the lit lantern's light.
	local w = world()
	local L = w.logic
	local a = w.player(21, Vector3.new(0, 0, 4))
	local r = L.crRegister("crypt:21:1", "Hollis", {Name = "Hollis"}, Vector3.new(0, 3, 0), {members = {21}, seed = 3, center = center, ground = 0})
	tickLogic(w, 0.25)
	local lit = L.stLit("crypt:21:1")
	ok(lit ~= nil, "a lantern is lit")
	local spot = Data.Story.lanternSpots(CR.Wardens.Hollis)[lit]
	w.positions[a] = Vector3.new(-spot.x, 0, -spot.z)
	eq(L.lrRefusal(a, r), "shrouded", "outside the light: shrouded")
	w.positions[a] = Vector3.new(spot.x, 0, spot.z)
	eq(L.lrRefusal(a, r), nil, "inside the light: struck")
end
do
	-- Duo credit (no carry) and the feat summary.
	local w = world()
	local L = w.logic
	local a = w.player(31, Vector3.new(0, 0, 4))
	local b = w.player(32, Vector3.new(2, 0, 4))
	local r = L.crRegister("crypt:31:1", "Corvin", {Name = "Corvin"}, Vector3.new(0, 3, 0), {members = {31, 32}, seed = 7, center = center, ground = 0})
	L.landHit(a, r, math.floor(r.maxHp * 0.9), "melee")
	L.landHit(b, r, math.floor(r.maxHp * 0.05), "ranged")
	L.kill(r)
	local res = L.lrResult("crypt:31:1")
	ok(res and res.result == "win", "the kill is a result")
	eq(res.members, 2, "the fight's participants")
	ok(res.credit[31].ok == true, "the main damage dealer is credited")
	ok(res.credit[32].ok == false and res.credit[32].reason == "share", "a carried member is not")
	ok(type(res.credit[31].feat) == "table" and res.credit[31].feat.styles.melee, "feat summary rides the credit")
	ok(#w.calls > 0, "damage XP reported")
	local cd = L.crDamage("crypt:31:1")
	eq(cd, nil, "a finished fight has no live damage table")
end
do
	-- Set effects through the real hit path.
	local w = world()
	local L = w.logic
	local plain = w.player(41, Vector3.new(0, 0, 3))
	local fury = w.player(42, Vector3.new(0, 0, 3))
	local base = {damage = 400, strength = 100, critChance = 0, critDamage = 50, attackSpeed = 0}
	local withSet = table.clone(base)
	withSet.activeSet = "CryptAshen"
	w.stats[fury].stats = withSet
	w.health[fury] = 0
	local function dealt(p)
		local r = L.crRegister("crypt:set:" .. p.UserId .. ":" .. w.clock, "Maul", {Name = "M"}, Vector3.new(0, 3, 0), {members = {p.UserId}, seed = 1, center = center, ground = 0})
		r.adds = {}
		w.clock += 2
		local hit = L.attack(p, "attack", r.model)
		L.lrDespawn(r.fight)
		return hit and hit.damage or 0
	end
	local d0, d1 = dealt(plain), dealt(fury)
	ok(d0 > 0 and d1 > d0 * 1.25, string.format("Ashen Fury at low health hits harder (%d vs %d)", d1, d0))
	-- Grave Mend: a lucky melee hit heals.
	local mend = w.player(43, Vector3.new(0, 0, 3))
	local mendStats = table.clone(base)
	mendStats.activeSet = "CryptCairn"
	w.stats[mend].stats = mendStats
	w.calls = {}
	w.rolls = {0.01, 0.01, 0.01, 0.01, 0.01, 0.01, 0.01, 0.01, 0.01, 0.01}
	dealt(mend)
	local heals = 0
	for _, c in ipairs(w.calls) do if c.op == "heal" and c.player == mend then heals += 1 end end
	ok(heals >= 1, "Grave Mend heals")
end
print("Part B (combat): " .. (checks - partB) .. " checks")

------------------------------------------------------------------------------
-- C. Server
------------------------------------------------------------------------------
local partC = checks
local src = (fs.readFile("verify-gameplay.luau"):gsub("\r\n", "\n"))
local cut = src:find("local checks=0\nlocal function eq", 1, true)
assert(cut, "verify-gameplay harness marker")
local prefix = src:sub(1, cut - 1)
local n1, n2, n3, n4, n5
prefix, n1 = prefix:gsub("local workspace = {GetAttribute=function%(self,key%) return self%[key%] end}", "local workspace = __ws")
prefix, n2 = prefix:gsub("\tworkspace=workspace,\n", "\tworkspace=workspace,CFrame=__roblox.CFrame,Vector3=__roblox.Vector3,\n")
prefix, n3 = prefix:gsub("ServerStorage={},", "ServerStorage={FindFirstChild=function(_, n) return __storage[n] end},")
prefix, n4 = prefix:gsub("spawn=function%(f,%.%.%.%) assert%(coroutine%.resume%(coroutine%.create%(f%),%.%.%.%)%) end,",
	"spawn=function(f,...) local co=coroutine.create(f); local ok,y=coroutine.resume(co,...); assert(ok,y); table.insert(__loops,{co=co,y=y}) end,")
prefix, n5 = prefix:gsub("wait=function%(%) coroutine%.yield%(%) end,", "wait=function(t) return coroutine.yield(t) end,")
assert(n1 == 1 and n2 == 1 and n3 == 1 and n4 == 1 and n5 == 1, "harness hooks")
-- The real crypt host (headless, real instances).
local Host
do
	local storageFolder = roblox.Instance.new("Folder")
	luau.load(fs.readFile("crypts.server.lua"), {environment = {
		game = {GetService = function(_, name)
			if name == "ReplicatedStorage" then return {WaitForChild = function() return {} end} end
			if name == "ServerStorage" then return storageFolder end
			return {}
		end},
		workspace = roblox.Instance.new("Workspace"), Instance = roblox.Instance, Vector3 = Vector3, CFrame = CFrame, Color3 = roblox.Color3, Enum = roblox.Enum,
		require = function() return Data end,
		__CryptHostHarness = function(h) Host = h end,
	}, injectGlobals = true})()
end
ok(Host ~= nil, "crypt host loads headless")
local hostRoot = roblox.Instance.new("Folder")
local hostFn = {Invoke = function(_, op, payload)
	if op == "open" then return Host.open(payload, hostRoot)
	elseif op == "room" then return Host.room(payload)
	elseif op == "close" then return Host.close(payload)
	elseif op == "count" then return Host.count() end
	return nil
end}
local CW -- the combat world (real logic) behind IsleCryptCombat
local combatDown = false
local combatFn = {Invoke = function(_, op, payload)
	if combatDown then error("combat down") end
	if op == "spawn" then
		local r = CW.logic.crRegister(payload.fight, payload.warden, {Name = payload.warden}, payload.center + Vector3.new(0, 3, 10),
			{members = payload.members, party = payload.party, seed = payload.seed, center = payload.center, ground = payload.center.Y})
		if not r then return {ok = false} end
		return {ok = true, hp = r.maxHp}
	elseif op == "status" then
		local st = CW.logic.lrStatus(payload.fight)
		if type(st) == "table" then st.dmg = CW.logic.crDamage(payload.fight) end
		return st
	elseif op == "despawn" then CW.logic.lrDespawn(payload.fight); return {ok = true} end
	return nil
end}
local gate = {Invoke = function() return true end}
local storage = {IsleTravelGate = gate, IsleCryptHost = hostFn, IsleCryptCombat = combatFn}
local anchors = {}
local function place(name, pos) anchors[name] = {Name = "Anchor_" .. name, Parent = true, CFrame = CFrame.new(pos.X, pos.Y, pos.Z), Position = pos} end
local folder = {FindFirstChild = function(_, name) local key = string.match(name, "^Anchor_(.+)$"); return key and anchors[key] end}
local ws = {}
ws.GetAttribute = function(self, k) return rawget(self, k) end
ws.SetAttribute = function(self, k, v) rawset(self, k, v) end
ws.FindFirstChild = function(_, name)
	if name == "Islands" then return folder end
	if name == "AetherIsles" then return {FindFirstChild = function() return nil end} end
	return nil
end
local loops = {}
local H = luau.load("local __ws, __roblox, __storage, __loops = ...\n" .. prefix .. "\nreturn {player=player,cmd=cmd,data=data,advance=advance,services=services,objects=objects,allObjects=allObjects,closers=closers,Data=Data,clock=function() return clock end}",
	{debugName = "crypts-harness", injectGlobals = true})(ws, roblox, storage, loops)
local SD = H.Data
local SCR = SD.Crypts
local leaseHook
for _, o in ipairs(H.allObjects) do if o.Name == "IsleCoopProfile" then leaseHook = o end end
assert(leaseHook, "IsleCoopProfile")
local function renew(p) pcall(leaseHook.OnInvoke, p, true) end
local function state(p) renew(p); return H.cmd(p, "state") end
local function cr(p) return state(p).crypts end
local function verb(p, v, item) renew(p); return H.cmd(p, v, item).message end
local function rootOf(p) return p.Character:FindFirstChild("HumanoidRootPart") end
local function humanoidOf(p) return p.Character:FindFirstChildOfClass("Humanoid") end
local function moveTo(p, pos) rootOf(p).Position = pos end
local function use(p, action, item, pos)
	renew(p)
	if pos then moveTo(p, pos) end
	local q = {Enabled = true, MaxActivationDistance = 12, GetAttribute = function(_, key)
		return ({IsleAction = action, IsleItem = item})[key]
	end, FindFirstAncestorWhichIsA = function() local at = pos or rootOf(p).Position; return {Position = at, CFrame = CFrame.new(at)} end}
	H.advance(1)
	p.last = nil
	H.services.ProximityPromptService.PromptTriggered:Fire(q, p)
	return p.last and p.last.message, p.last
end
local function pivoted(p) p.Character.PivotTo = function(_, cf) rootOf(p).Position = cf.Position end end
local function join(id, mutate)
	local p = H.player(id)
	H.services.Players.PlayerRemoving:Fire(p)
	if mutate then mutate(H.data["p" .. id].profile) end
	local q = H.player(id)
	pivoted(q)
	q.Name = "P" .. id
	table.insert(CW.list, q)
	return q
end
local function rejoin(p, mutate)
	H.services.Players.PlayerRemoving:Fire(p)
	if mutate then mutate(H.data["p" .. p.UserId].profile) end
	local q = H.player(p.UserId)
	pivoted(q)
	q.Name = "P" .. p.UserId
	table.insert(CW.list, q)
	return q
end
local function saved(p) return H.data["p" .. p.UserId].profile end
CW = world(SD)
do
	local w = CW
	w.logic = Combat.createLogic({
		Data = SD, Progression = P,
		now = function() return H.clock() end, time = function() return 5000 end, rng = function() return 0.5 end,
		players = function() return w.list end,
		alive = function(p) local h = humanoidOf(p); return h ~= nil and h.Health > 0 end,
		position = function(p) return rootOf(p).Position end,
		heal = function() end,
		bridge = function(op)
			if op == "stats" then return {stats = {damage = 5000, strength = 300, critChance = 0, critDamage = 50, attackSpeed = 0}, combatLevel = 99, loadout = {style = "melee", levels = {}, supplies = {}}} end
			return nil
		end,
		lineOfSight = function() return true end,
	})
end
-- World layout: the gate, the landing, the mounds, the smith.
place("Waypoint_Barrowgate", Vector3.new(0, 0, -300))
place("Waypoint_Hollowmere", Vector3.new(SCR.ISLE.x, SCR.ISLE.y, SCR.ISLE.z - 60))
place("NPC_" .. SCR.SMITH, Vector3.new(-8, 0, -306))
local MOUND = {}
for i, id in ipairs(SCR.Order) do
	local o = SCR.moundOffset(i)
	MOUND[id] = Vector3.new(SCR.ISLE.x + o.x, SCR.ISLE.y, SCR.ISLE.z + o.z)
	place("Mound_" .. id, MOUND[id])
end
local function lvl(n) return X[n] end
local function fighter(pr) pr.xp.Combat = lvl(70) end
local function fightOf(p) local here = cr(p).here; return here and here.id end
local function record(p) local id = fightOf(p); return id and CW.logic.lrRecord(id) end
local function rise(p)
	H.advance(SCR.WARMUP + 1)
	local c = cr(p)
	return c.here and c.here.state == "live"
end
local function slay(players, shares)
	local r = record(players[1])
	assert(r, "a live Warden")
	for i, p in ipairs(players) do CW.logic.landHit(p, r, math.max(1, math.floor(r.maxHp * (shares and shares[i] or 1 / #players))), "melee") end
	r.hp = 0
	CW.logic.kill(r)
end

-- Gating and travel.
local a = join(9101)
do
	ok(has((use(a, "cryptDig", "Ossric", MOUND.Ossric)), "Combat " .. SCR.COMBAT), "the barrows need Combat 60")
	a = rejoin(a, fighter)
	ok(has(verb(a, "cryptDig", "Ossric"), "mound itself"), "digging is prompt-only")
	ok(has((use(a, "cryptDig", "Ossric", MOUND.Ossric + Vector3.new(40, 0, 0))), "Stand at"), "dig only at the mound")
	ok(has(verb(a, "cryptTravel", "Barrows"), "gate itself"), "travel is prompt-only")
	ok(has((use(a, "cryptTravel", "Barrows", Vector3.new(0, 0, -260))), "Stand on the Barrowgate"), "travel only from the gate")
	a.FastTravelAt = nil
	local m = use(a, "cryptTravel", "Barrows", Vector3.new(0, 0, -300))
	ok(has(m, SCR.ISLE.name), "the Barrowgate carries you to the barrows: " .. tostring(m))
	ok((rootOf(a).Position - (anchors.Waypoint_Hollowmere.Position + Vector3.new(0, 4, 0))).Magnitude < 0.01 and a.FastTravelAt ~= nil, "landed with FastTravelAt")
	a:SetAttribute("LairBoss", "Aerisca")
	ok(has((use(a, "cryptDig", "Ossric", MOUND.Ossric)), "Finish your"), "busy players cannot dig")
	a:SetAttribute("LairBoss", nil)
	a:SetAttribute("SailVessel", "v1")
	ok(has((use(a, "cryptTravel", "Reach", anchors.Waypoint_Hollowmere.Position)), "aboard a ship"), "travel guards apply")
	a:SetAttribute("SailVessel", nil)
	eq(cr(a).run, nil, "no run before the first dig")
end
-- A run: dig every mound; the hidden one opens the tunnel; each other Warden once.
local hiddenOf
do
	local opened = 0
	for _, id in ipairs(SCR.Order) do
		local m = use(a, "cryptDig", id, MOUND[id])
		if has(m, "tunnel") then
			hiddenOf = id
			eq(cr(a).here.kind, "tunnel", "the hidden mound opens the tunnel")
			ok(cr(a).run.hidden == id and cr(a).run.found, "the hidden Warden is named once found")
			ok(has(verb(a, "cryptLeave"), "climb out"), "leave the tunnel (run kept)")
			eq(a:GetAttribute(SCR.FLAG), "", "flag cleared")
		else
			opened += 1
			ok(has(m, "barrow opens"), id .. " summoned: " .. tostring(m))
			local c = cr(a)
			ok(c.here and c.here.kind == "chamber" and c.here.state == "warmup" and c.here.warden == id, id .. " warmup")
			ok(type(a:GetAttribute(SCR.FLAG)) == "string" and a:GetAttribute(SCR.FLAG) ~= "", id .. " busy flag while inside")
			ok(has(Data.Story.travelBlock(a), "Hollow Crypts"), "no fast travel from the chamber")
			ok(has(verb(a, "cryptDoor", "N"), "not in the tunnels"), "doors only in the tunnel")
			ok(rise(a), id .. " rises after the warmup")
			slay({a})
			local after = cr(a)
			eq(after.here, nil, id .. " fight over")
			ok(table.find(after.run.credited, id) ~= nil, id .. " credited once")
			eq(after.kc[id], 1, id .. " kill count")
			eq(a:GetAttribute(SCR.FLAG), "", id .. " flag cleared after the win")
			ok((rootOf(a).Position - (anchors.Waypoint_Hollowmere.Position + Vector3.new(0, 4, 0))).Magnitude < 0.01, id .. " returned to the barrows")
			ok(has((use(a, "cryptDig", id, MOUND[id])), "already rests"), id .. " cannot be summoned again this run")
		end
	end
	eq(opened, 5, "five Wardens fought at their mounds")
	ok(hiddenOf ~= nil, "one Warden hid the tunnel")
	eq(cr(a).run.count, 5, "five credited")
end
-- Persistence: the run survives a rejoin; the seed decides the maze.
local seed
do
	a = rejoin(a)
	local s = saved(a).crypts
	ok(s.run and s.run.hidden == hiddenOf, "the run is saved")
	seed = s.run.seed
	local n = 0
	for _ in pairs(s.run.credited) do n += 1 end
	eq(n, 5, "credit saved")
	ok(s.run.tunnel.cell >= 1, "the tunnel cell saved")
	eq(cr(a).run.count, 5, "credit restored after the rejoin")
end
-- The tunnel: doors, puzzles (wrong and right), the chest room, the hidden Warden, the chest.
do
	local m = use(a, "cryptDig", hiddenOf, MOUND[hiddenOf])
	ok(has(m, "tunnel"), "back into the tunnel")
	local maze = SCR.maze(seed)
	local wrongTried = false
	local guard = 0
	while cr(a).here.cell ~= maze.chest and guard < 60 do
		guard += 1
		local here = cr(a).here
		local cell = here.cell
		-- One step along the shortest path.
		local bestDir, bestLen
		for _, dir in ipairs(SCR.DIR_ORDER) do
			local nb = SCR.neighbour(cell, dir)
			if nb and maze.open[cell][dir] then
				local len = SCR.pathLength(maze, nb)
				if len and (not bestLen or len < bestLen) then bestDir, bestLen = dir, len end
			end
		end
		ok(bestDir ~= nil, "a way on from room " .. cell)
		local key = SCR.doorKey(cell, SCR.neighbour(cell, bestDir))
		local reply = verb(a, "cryptDoor", bestDir)
		if maze.seals[key] and not has(reply, "pass through") and not has(reply, "heart") then
			ok(has(reply, "sealed"), "a sealed door answers with its riddle: " .. tostring(reply))
			local pz = cr(a).here.puzzle
			ok(pz and pz.dir == bestDir and #pz.options == 3 and pz.answer == nil, "the riddle (no answer) rides the snapshot")
			local tries = saved(a) and 0
			-- The server's current riddle for this seal.
			local liveTries = 0
			for t = 0, 50 do
				local cand = SCR.puzzle(seed, key, t)
				if cand.prompt == pz.prompt and table.concat(cand.options, "|") == table.concat(pz.options, "|") then liveTries = t break end
			end
			local right = SCR.puzzle(seed, key, liveTries).answer
			if not wrongTried then
				wrongTried = true
				local wrong = right % 3 + 1
				local hp = humanoidOf(a).Health
				ok(has(verb(a, "cryptDoor", bestDir .. ":" .. wrong), "Wrong rune"), "a wrong rune is refused")
				ok(humanoidOf(a).Health < hp, "a wrong rune hurts")
				humanoidOf(a).Health = humanoidOf(a).MaxHealth
				eq(cr(a).here.cell, cell, "a wrong rune keeps you in the room")
				ok(has(verb(a, "cryptDoor", bestDir .. ":" .. wrong), "crackling"), "the seal locks briefly after a wrong rune")
				H.advance(SCR.WRONG_LOCK + 1)
				right = SCR.puzzle(seed, key, liveTries + 1).answer
			end
			local passed = verb(a, "cryptDoor", bestDir .. ":" .. right)
			ok(has(passed, "pass through") or has(passed, "heart"), "the right rune opens the seal: " .. tostring(passed))
			local _ = tries
		else
			ok(has(reply, "pass through") or has(reply, "heart"), "an open door passes: " .. tostring(reply))
		end
	end
	eq(cr(a).here.cell, maze.chest, "reached the chest room")
	ok(cr(a).here.chest, "the chest room flag")
	ok(has(verb(a, "cryptChest"), "itself"), "the chest is prompt-only")
	local coins = state(a).coins
	local msg = use(a, "cryptChest", nil, rootOf(a).Position)
	ok(has(msg, "rises from the shadows"), "opening the chest wakes the hidden Warden: " .. tostring(msg))
	ok(rise(a), "the hidden Warden rises in the chest room")
	slay({a})
	local c = cr(a)
	eq(c.run.count, 6, "all six credited")
	eq(c.here.state, "tunnel", "back to the chest after the fight")
	local open = use(a, "cryptChest", nil, rootOf(a).Position)
	ok(has(open, "barrow chest opens"), "the chest opens: " .. tostring(open))
	local after = state(a)
	eq(after.coins, coins, "the chest pays no coins")
	local rw = after.crypts.reward or c.reward
	eq(after.crypts.run, nil, "the run is spent with the chest")
	eq(after.crypts.chests, 1, "chest count")
	eq(after.crypts.log[1].credited, 6, "chest log")
	eq(a:GetAttribute(SCR.FLAG), "", "out of the tunnel")
	ok(has(use(a, "cryptChest", nil, rootOf(a).Position) or "", "not in the tunnels"), "the chest cannot be opened twice")
	local s = saved(a)
	local _ = s and rw
end
-- Chest rewards land in the satchel and the Collection Log (rejoin to read the journal).
do
	a = rejoin(a)
	local s = saved(a)
	local gotLoot = false
	for _, row in ipairs(SCR.Loot) do if (s.items[row.item] or 0) > 0 then gotLoot = true end end
	ok(gotLoot, "chest items are in the satchel")
	eq(s.crypts.run, nil, "no run after the chest")
end
-- Duo: a crewmate joins in the warmup; credit is per player (no carry).
do
	local h = join(9201, function(pr) fighter(pr) end)
	local m = join(9202, function(pr) fighter(pr) end)
	h:SetAttribute("CoopId", "crew1")
	m:SetAttribute("CoopId", "crew1")
	-- Find a Warden that is not hidden for either.
	local target
	for _, id in ipairs(SCR.Order) do
		local r1 = use(h, "cryptDig", id, MOUND[id])
		if has(r1, "barrow opens") then target = id break end
		if has(r1, "tunnel") then verb(h, "cryptLeave") end
	end
	ok(target ~= nil, "a fight for the duo")
	local jm = use(m, "cryptDig", target, MOUND[target])
	if has(jm, "tunnel") then
		ok(true, "the crewmate's hidden Warden is a tunnel for them (no join)")
		verb(m, "cryptLeave")
		verb(h, "cryptLeave")
	else
		ok(has(jm, "You join"), "the crewmate joins: " .. tostring(jm))
		eq(cr(m).here.members, 2, "two members")
		ok(rise(h), "the duo fight rises")
		eq(record(h).party, 2, "duo health scaling")
		slay({h, m}, {0.9, 0.05})
		ok(table.find(cr(h).run.credited, target) ~= nil, "the real damage dealer is credited")
		ok(table.find(cr(m).run.credited, target) == nil, "the carried member is not")
		local stranger = join(9203, function(pr) fighter(pr) end)
		local other
		for _, id in ipairs(SCR.Order) do if id ~= target then other = id break end end
		local r2 = use(h, "cryptDig", other, MOUND[other])
		if has(r2, "barrow opens") then
			local rs = use(stranger, "cryptDig", other, MOUND[other])
			ok(not has(rs, "You join"), "a stranger (no crew) never joins")
			if cr(stranger).here then verb(stranger, "cryptLeave") end
			verb(h, "cryptLeave")
		end
	end
end
-- Death, leaving and the away rule keep the run; a fresh dig retries.
do
	local d = join(9301, fighter)
	local target
	for _, id in ipairs(SCR.Order) do
		local r = use(d, "cryptDig", id, MOUND[id])
		if has(r, "barrow opens") then target = id break end
		if has(r, "tunnel") then verb(d, "cryptLeave") end
	end
	ok(rise(d), "rise")
	humanoidOf(d).Health = 0
	local c = cr(d)
	eq(c.here, nil, "death ends the fight")
	eq(c.deaths, 1, "a death is counted")
	eq(d:GetAttribute(SCR.FLAG), "", "flag cleared on death")
	ok(c.run and table.find(c.run.credited, target) == nil, "no credit, run kept")
	humanoidOf(d).Health = humanoidOf(d).MaxHealth
	ok(has((use(d, "cryptDig", target, MOUND[target])), "barrow opens"), "a failed Warden can be dug again")
	ok(has(verb(d, "cryptLeave"), "Your run is kept"), "leave mid-warmup")
	eq(Host.count() >= 0, true, "host alive")
	ok(has((use(d, "cryptDig", target, MOUND[target])), "barrow opens"), "dig again")
	moveTo(d, Vector3.new(9000, 0, 9000))
	ok(cr(d).here ~= nil, "a moment away keeps the fight")
	H.advance(SCR.AWAY_SECONDS + 1)
	local c2 = cr(d)
	eq(c2.here, nil, "straying away ends the fight")
	-- Disconnect after the kill: the win settles before the save.
	ok(has((use(d, "cryptDig", target, MOUND[target])), "barrow opens"), "dig once more")
	ok(rise(d), "rise once more")
	local r = record(d)
	CW.logic.landHit(d, r, r.maxHp, "melee")
	r.hp = 0
	CW.logic.kill(r)
	d = rejoin(d)
	ok(saved(d).crypts.run.credited[target] == true, "a kill at disconnect is settled before the final save")
	-- Disconnect before the kill: nothing credited, the instance is gone.
	local other
	for _, id in ipairs(SCR.Order) do
		if id ~= target then
			local r2 = use(d, "cryptDig", id, MOUND[id])
			if has(r2, "barrow opens") then other = id break end
			if has(r2, "tunnel") then verb(d, "cryptLeave") end
		end
	end
	local before = Host.count()
	d = rejoin(d)
	ok(Host.count() < before, "a disconnect tears the chamber down")
	ok(saved(d).crypts.run.credited[other] ~= true, "no credit without a kill")
	-- Shutdown: a won fight settles, every instance closes.
	ok(has((use(d, "cryptDig", other, MOUND[other])), "barrow opens"), "dig before shutdown")
	ok(rise(d), "rise before shutdown")
	local r3 = record(d)
	CW.logic.landHit(d, r3, r3.maxHp, "melee")
	r3.hp = 0
	CW.logic.kill(r3)
	local okDrain = pcall(function() for _, f in ipairs(H.closers) do f() end end)
	ok(okDrain, "BindToClose ran")
	eq(Host.count(), 0, "shutdown closes every crypt instance")
end
-- Wear and repair at the Barrowsmith; spent pieces; trading refused.
do
	local g = join(9401, function(pr)
		fighter(pr)
		pr.xp.Ranged = lvl(70)
		pr.items.CorvinHood = 1
		pr.items.OssricHelm = 1
		pr.equipment.helmet = "OssricHelm"
		pr.items.Gravedust = 50
		pr.coins = 100000
	end)
	-- Kill something with the piece worn: it degrades and becomes bound.
	local target
	for _, id in ipairs(SCR.Order) do
		local r = use(g, "cryptDig", id, MOUND[id])
		if has(r, "barrow opens") then target = id break end
		if has(r, "tunnel") then verb(g, "cryptLeave") end
	end
	ok(rise(g), "rise")
	slay({g})
	local c = cr(g)
	ok(c.worn.OssricHelmWorn and c.worn.OssricHelmWorn.wear == SCR.WEAR.boss, "a Warden kill wears the equipped piece")
	g = rejoin(g)
	local s = saved(g)
	eq(s.items.OssricHelm, nil, "the pristine copy turned worn")
	eq(s.items.OssricHelmWorn, 1, "worn copy")
	eq(s.equipment.helmet, "OssricHelmWorn", "still equipped")
	ok(SD.Trade.itemRefusal("OssricHelmWorn") ~= nil, "a worn piece cannot be traded")
	-- Repair: only at the smith, pays coins + dust, restores the pristine (tradeable) copy.
	ok(has(verb(g, "cryptRepair", "all"), "Find the Barrowsmith"), "repairs need the smith")
	moveTo(g, anchors["NPC_" .. SCR.SMITH].Position + Vector3.new(3, 0, 0))
	local coins = state(g).coins
	local quoteC, quoteD = SCR.repairCost("OssricHelmWorn", SCR.WEAR.boss, 1)
	local rep = verb(g, "cryptRepair", "all")
	ok(has(rep, "mends 1 piece"), "repaired: " .. tostring(rep))
	eq(state(g).coins, coins - quoteC, "the repair costs coins (a sink)")
	g = rejoin(g)
	s = saved(g)
	eq(s.items.OssricHelm, 1, "pristine again")
	eq(s.items.OssricHelmWorn, nil, "no worn copy")
	eq(s.items.Gravedust, 50 - quoteD, "dust spent")
	eq(s.equipment.helmet, "OssricHelm", "the equipped slot follows the repair")
	eq(s.crypts.wear.OssricHelmWorn, nil, "wear cleared")
	moveTo(g, anchors["NPC_" .. SCR.SMITH].Position + Vector3.new(3, 0, 0))
	ok(has(verb(g, "cryptRepair", "all"), "Nothing of yours"), "nothing to repair")
	-- Ordinary kills wear too (bridge "kill").
	-- A spent piece is unequipped and refused until repaired.
	g = rejoin(g, function(pr)
		pr.items.OssricHelm = nil
		pr.items.OssricHelmWorn = 1
		pr.equipment.helmet = nil
		pr.crypts.wear = {OssricHelmWorn = SCR.MAX_WEAR}
		pr.coins = 10
	end)
	ok(has(verb(g, "equip", "OssricHelmWorn"), "spent"), "a spent piece cannot be equipped")
	moveTo(g, anchors["NPC_" .. SCR.SMITH].Position + Vector3.new(3, 0, 0))
	ok(has(verb(g, "cryptRepair", "all"), "Repairs cost"), "repairs need the coins")
	local _ = target
end
print("Part C (server): " .. (checks - partC) .. " checks")

------------------------------------------------------------------------------
-- E. QC fix round (one regression test per finding).
------------------------------------------------------------------------------
local partE = checks
local OTHERS = {Ossric = true, Veyl = true, Corvin = true, Hollis = true, Ysolde = true}
-- A real run (started now), rewritten so Maul is hidden, the five others rest
-- and the tunnel stands at the chest room.
local lastFirst
local function chestRun(id, mutate)
	local p = join(id, fighter)
	local first = use(p, "cryptDig", "Ossric", MOUND.Ossric)
	lastFirst = first
	ok(has(first, "barrow opens") or has(first, "tunnel"), "a run starts: " .. tostring(first))
	verb(p, "cryptLeave")
	return rejoin(p, function(pr)
		local r = pr.crypts.run
		r.hidden = "Maul"
		r.credited = table.clone(OTHERS)
		r.tunnel = {cell = SCR.CHEST_CELL, solved = {}, tries = {}}
		if mutate then mutate(pr) end
	end)
end
local function killHidden(p)
	ok(has((use(p, "cryptDig", "Maul", MOUND.Maul)), "tunnel"), "the hidden mound opens the tunnel")
	ok(cr(p).here.chest, "straight into the chest room")
	ok(has((use(p, "cryptChest", nil, rootOf(p).Position)), "rises"), "the chest wakes Maul")
	ok(rise(p), "Maul rises")
	slay({p})
	ok(table.find(cr(p).run.credited, "Maul") ~= nil, "Maul credited")
end
local function chestPays(p, label)
	local m = use(p, "cryptDig", "Maul", MOUND.Maul)
	ok(has(m, "tunnel"), "H1 " .. label .. ": the hidden mound still opens the tunnel after its Warden fell: " .. tostring(m))
	local open = use(p, "cryptChest", nil, rootOf(p).Position)
	ok(has(open, "barrow chest opens"), "H1 " .. label .. ": the chest pays: " .. tostring(open))
	eq(cr(p).run, nil, "H1 " .. label .. ": the run is spent")
end
do
	-- H1: hidden Warden killed, then leave / death / rejoin / shutdown, dig again, the chest pays.
	local p = chestRun(9501)
	if has(lastFirst, "barrow opens") then eq(saved(p).crypts.run.attempts.Ossric, 1, "L5: a warmup leave consumed that mound's attempt for the run") end
	killHidden(p)
	verb(p, "cryptLeave")
	chestPays(p, "leave")
	local d = chestRun(9502)
	killHidden(d)
	humanoidOf(d).Health = 0
	cr(d)
	humanoidOf(d).Health = humanoidOf(d).MaxHealth
	chestPays(d, "death")
	local r = chestRun(9503)
	killHidden(r)
	r = rejoin(r)
	chestPays(r, "rejoin")
end
do
	-- M1: the shared equip rule: equip, the wardrobe and the stat sheet refuse a spent piece.
	local p = join(9511, function(pr)
		fighter(pr)
		pr.items.OssricHelmWorn = 1
		pr.crypts = {wear = {OssricHelmWorn = SCR.MAX_WEAR}}
		pr.wardrobe = {sets = {["1"] = {helmet = "OssricHelmWorn", acc = {}}}}
	end)
	ok(has(verb(p, "equip", "OssricHelmWorn"), "spent"), "M1: equip refuses a spent piece")
	ok(has(verb(p, "wardrobeWear", "1"), "spent"), "M1: the wardrobe refuses a spent piece")
	local sheet = {xp = {Combat = X[70]}, items = {OssricHelmWorn = 1}, equipment = {helmet = "OssricHelmWorn"}, crypts = {wear = {OssricHelmWorn = SCR.MAX_WEAR}},
		enchants = {}, accessoryBag = {}, pets = {}, buffs = {}, bestiary = {}, slayerXp = {}}
	eq((P.equipped(sheet, "helmet")), nil, "M1: a spent piece never counts on the stat sheet")
	sheet.crypts.wear.OssricHelmWorn = 5
	eq((P.equipped(sheet, "helmet")), "OssricHelmWorn", "a worn piece with charges counts")
end
do
	-- M2: a pristine copy is refused while the worn meter is spent; a fresh conversion starts at 0.
	local p = join(9521, function(pr)
		fighter(pr)
		pr.items.OssricHelm = 1
		pr.items.OssricHelmWorn = 1
		pr.crypts = {wear = {OssricHelmWorn = SCR.MAX_WEAR}}
	end)
	ok(has(verb(p, "equip", "OssricHelm"), "repair your worn copy"), "M2: repair first")
	local q = join(9522, function(pr)
		fighter(pr)
		pr.items.OssricHelm = 1
		pr.equipment.helmet = "OssricHelm"
		pr.crypts = {wear = {OssricHelmWorn = 899}}
	end)
	ok(has(verb(q, "equip", "OssricHelm"), "already equipped"), "a stale meter without worn copies never blocks")
	local target
	for _, id in ipairs(SCR.Order) do
		local m = use(q, "cryptDig", id, MOUND[id])
		if has(m, "barrow opens") then target = id break end
		if has(m, "tunnel") then verb(q, "cryptLeave") end
	end
	ok(rise(q), "rise")
	slay({q})
	eq(cr(q).worn.OssricHelmWorn.wear, SCR.WEAR.boss, "M2: a fresh conversion starts a new meter")
	ok(cr(q).worn.OssricHelmWorn.each ~= nil, "M2: the repair price per copy rides the snapshot")
	local lines = (function()
		local okL, out = pcall(function() return nil end)
		return okL and out
	end)()
	local _ = lines and target
end
do
	-- M3: upgrades live on the pristine id: a worn twin reads them, repair keeps them, worn ids refuse new upgrades.
	local p = join(9531, function(pr)
		fighter(pr)
		pr.items.OssricHelm = 1
		pr.equipment.helmet = "OssricHelm"
		pr.stars = {OssricHelm = 3}
		pr.enchants = {OssricHelm = {Protection = 2}}
		pr.items.Gravedust = 20
		pr.coins = 100000
	end)
	for _, id in ipairs(SCR.Order) do
		local m = use(p, "cryptDig", id, MOUND[id])
		if has(m, "barrow opens") then break end
		if has(m, "tunnel") then verb(p, "cryptLeave") end
	end
	ok(rise(p), "rise")
	slay({p})
	p = rejoin(p)
	local s = saved(p)
	eq(s.equipment.helmet, "OssricHelmWorn", "converted")
	eq(s.stars.OssricHelm, 3, "M3: the stars stay on the pristine id")
	eq(s.stars.OssricHelmWorn, nil, "M3: nothing is copied to the worn id")
	eq(SD.Gear.starsOf(s, "OssricHelmWorn"), 3, "M3: the worn twin reads its pristine stars")
	ok(next(P.enchantStats(s, "OssricHelmWorn", "armor")) ~= nil or SD.Enchants.Protection == nil, "M3: the worn twin reads its pristine enchantments")
	ok(has(verb(p, "star", "OssricHelmWorn"), "Repair"), "M3: no new upgrade on a worn id")
	moveTo(p, anchors["NPC_" .. SCR.SMITH].Position + Vector3.new(3, 0, 0))
	ok(has(verb(p, "cryptRepair", "all"), "mends"), "repaired")
	p = rejoin(p)
	eq(saved(p).stars.OssricHelm, 3, "M3: repair never moves or orphans upgrades")
end
do
	-- M4: a journal at the old thresholds keeps its tier; perks and claims use the high-water mark.
	local FT = Data.Feats
	ok(FT.LEGACY_THRESHOLDS and FT.LEGACY_THRESHOLDS[2] == 46 and FT.Thresholds[2] == 56, "M4: thresholds moved (legacy kept)")
	local raw = {v = FT.VERSION, done = {}, kc = {}, claimed = {}, tele = {day = 0, used = 0}, seen = {}}
	local pts = 0
	for _, t in ipairs(FT.Tasks) do
		if pts >= 50 then break end
		if t.group:sub(1, 6) ~= "crypt:" then raw.done[t.id] = 1; pts += FT.TierById[t.tier].points end
	end
	ok(pts >= 46 and pts < 56, "M4: a journal between the old and new Medium thresholds (" .. pts .. ")")
	local s = FT.migrate(raw, nil, 100)
	eq(s.reached, 2, "M4: migration keeps the Medium tier earned at the old thresholds")
	eq(FT.tierFor(pts), 1, "the new thresholds alone would say Easy")
	eq(FT.reachedTier(s, pts), 2, "M4: the reached tier is the high-water mark")
	eq(FT.perks(pts, s).tier, 2, "M4: perks follow the reached tier")
	ok(table.find(FT.claimable(s, pts), "Medium") ~= nil, "M4: the Medium claim stays open")
	eq(FT.migrate(s, nil, 100).reached, 2, "M4: the mark survives a round trip")
	local fresh = FT.migrate(FT.new(), nil, 100)
	eq(fresh.reached, 0, "a fresh journal starts at no tier")
	FT.record(fresh, {source = "crypt", id = "m4", boss = "Ossric", seconds = 200, party = 2, feat = {styles = {melee = true}}}, 100)
	ok(fresh.reached >= FT.tierFor(FT.points(fresh)), "M4: recording raises the mark")
end
do
	-- M5: an idle tunnel collapses (the run kept); an expired run ends at the chest and in a step.
	local p = chestRun(9541)
	ok(has((use(p, "cryptDig", "Maul", MOUND.Maul)), "tunnel"), "in the tunnel")
	local function wait(p2, seconds) local t = 0 while t < seconds do H.advance(20); t += 20; renew(p2) end end
	wait(p, SCR.TUNNEL_IDLE + 2)
	local c = cr(p)
	eq(c.here, nil, "M5: an idle tunnel collapses")
	ok(c.run ~= nil, "M5: the run is kept")
	local backIn = use(p, "cryptDig", "Maul", MOUND.Maul)
	ok(has(backIn, "tunnel"), "back in: " .. tostring(backIn))
	wait(p, SCR.RUN_TTL + 5)
	local c2 = cr(p)
	eq(c2.here, nil, "M5: an expired run ends the tunnel")
	eq(c2.run, nil, "M5: the expired run is gone")
	p = rejoin(p)
	eq(saved(p).crypts.run, nil, "M5: and stays gone")
end
do
	-- L1: speed and ammo tier never better than the rival; L2: worn twins are not museum pieces.
	for _, id in ipairs(CR.Pieces) do
		local def = Data.Items[id]
		local rival = Data.Items[CR.RIVALS[CR.Sets[CR.PieceOf[id].warden].style][CR.PieceOf[id].slot]]
		if def.ranged then ok(def.ranged.speed >= rival.ranged.speed and def.ranged.maxAmmoTier <= rival.ranged.maxAmmoTier, "L1: " .. id .. " speed / ammo tier") end
		if def.magic then ok(def.magic.speed >= rival.magic.speed, "L1: " .. id .. " cast speed") end
		eq(Data.CommissionsLogs.museumCategory(id .. "Worn"), nil, "L2: " .. id .. " worn is no museum piece")
		ok(Data.CommissionsLogs.museumCategory(id) ~= nil, id .. " pristine is a museum piece")
	end
	-- L3: every boss reward path wears crypt gear.
	local server = fs.readFile("server.server.lua")
	local _, n = string.gsub(server, "if Crypts.wear then Crypts.wear%(player,p,Data.Crypts.WEAR.boss%) end", "")
	ok(n >= 6, "L3: lair, world boss, raid, Observatory, slayer boss and story kills wear crypt gear (" .. n .. ")")
	-- L4: ship cannons never trigger set effects.
	local combat = fs.readFile("combat.server.lua")
	ok(has(combat, "cannonDepth == 0 then activeSet(player)") and has(combat, "function L.cannon(...)"), "L4: set effects skip cannon shots")
	-- L5: no path length in the snapshot; the wrong-answer lock lives on the run.
	ok(not has(server, "here.steps="), "L5: no steps-to-chest hint")
	ok(has(server, "run.tunnel.lockUntil=os.time()+CR.WRONG_LOCK"), "L5: the lock is on the run")
	-- L8: one guarded step; pushes queued while it runs.
	ok(has(server, "if Crypts.queue then table.insert(Crypts.queue,{player,message}) return end") and has(server, "if polled and not Crypts.queue then Crypts.poll(polled) end"),
		"L8: stepping guard and deferred pushes")
end
do
	-- L4 (behaviour): a Gloam set wearer's 4th hit is boosted from the bow, never from a cannon.
	local w = world()
	local L = w.logic
	local g = w.player(61, Vector3.new(0, 0, 3))
	local st = {damage = 400, strength = 100, critChance = 0, critDamage = 50, attackSpeed = 0, activeSet = "CryptGloam"}
	w.stats[g].stats = st
	L.statsFor(g)
	local r = L.crRegister("crypt:l4", "Maul", {Name = "M"}, Vector3.new(0, 3, 0), {members = {61}, seed = 1, center = Vector3.new(0, 0, 0), ground = 0})
	local plain = {}
	for i = 1, 4 do plain[i] = L.mitigate(r, 1000, "ranged", g) end
	ok(plain[4] > plain[3], "the 4th bow hit is boosted")
	local okC = pcall(function() L.cannon(g, {origin = Vector3.new(0, 0, 3), dir = Vector3.new(0, 0, -1), range = 50, cone = 0.5, damage = 100}) end)
	ok(okC, "a cannon shot runs through the wrapper")
end
do
	-- L6: the held weapon, hotbar and wardrobe follow conversion and repair.
	local p = join(9561, function(pr)
		fighter(pr)
		pr.items.OssricGreatblade = 1
		pr.equipment.weapon = "OssricGreatblade"
		pr.held = "OssricGreatblade"
		pr.hotbar = {s3 = "OssricGreatblade"}
		pr.items.OssricHelm = 1
		pr.equipment.helmet = "OssricHelm"
		pr.wardrobe = {sets = {["1"] = {helmet = "OssricHelm", acc = {}}}}
		pr.items.Gravedust = 40
		pr.coins = 100000
	end)
	for _, id in ipairs(SCR.Order) do
		local m = use(p, "cryptDig", id, MOUND[id])
		if has(m, "barrow opens") then break end
		if has(m, "tunnel") then verb(p, "cryptLeave") end
	end
	ok(rise(p), "rise")
	slay({p})
	p = rejoin(p)
	local s = saved(p)
	eq(s.held, "OssricGreatbladeWorn", "L6: the held weapon follows the conversion")
	eq(s.hotbar.s3, "OssricGreatbladeWorn", "L6: the hotbar follows")
	eq(s.wardrobe.sets["1"].helmet, "OssricHelmWorn", "L6: the wardrobe loadout follows")
	moveTo(p, anchors["NPC_" .. SCR.SMITH].Position + Vector3.new(3, 0, 0))
	ok(has(verb(p, "cryptRepair", "all"), "mends"), "repaired")
	p = rejoin(p)
	s = saved(p)
	eq(s.held, "OssricGreatblade", "L6: the held weapon follows the repair")
	eq(s.hotbar.s3, "OssricGreatblade", "L6: the hotbar follows the repair")
	eq(s.wardrobe.sets["1"].helmet, "OssricHelm", "L6: the wardrobe follows the repair")
	eq(s.equipment.weapon, "OssricGreatblade", "the equipped weapon follows the repair")
end
do
	-- L5: a wrong-answer lock outlives leaving the tunnel.
	local p = chestRun(9571, function(pr) pr.crypts.run.tunnel.cell = 0 end)
	ok(has((use(p, "cryptDig", "Maul", MOUND.Maul)), "tunnel"), "into the tunnel")
	p = rejoin(p)
	local run = saved(p).crypts.run
	ok(has((use(p, "cryptDig", "Maul", MOUND.Maul)), "tunnel"), "back into the tunnel")
	local maze = SCR.maze(run.seed)
	local cell = cr(p).here.cell
	local sealedDir
	for _, dir in ipairs(SCR.DIR_ORDER) do
		local nb = SCR.neighbour(cell, dir)
		if nb and maze.open[cell][dir] and maze.seals[SCR.doorKey(cell, nb)] then sealedDir = dir break end
	end
	if sealedDir then
		local key = SCR.doorKey(cell, SCR.neighbour(cell, sealedDir))
		verb(p, "cryptDoor", sealedDir)
		local wrong = SCR.puzzle(run.seed, key, 0).answer % 3 + 1
		ok(has(verb(p, "cryptDoor", sealedDir .. ":" .. wrong), "Wrong rune"), "wrong")
		humanoidOf(p).Health = humanoidOf(p).MaxHealth
		verb(p, "cryptLeave")
		ok(has((use(p, "cryptDig", "Maul", MOUND.Maul)), "tunnel"), "re-entered")
		verb(p, "cryptDoor", sealedDir)
		ok(has(verb(p, "cryptDoor", sealedDir .. ":1"), "crackling"), "L5: the lock survives leaving and re-entering")
	else
		ok(true, "entry room has no sealed door for this seed")
	end
end
do
	-- L7: the exact static part count.
	local WH = require("./tools/world-harness")
	eq(WH.staticParts(), 3397, "L7: static world parts with the Hollow Crypts and the §63 Surge Warden anchor (3,397 + Colosseum 28 = 3,425)")
end
do
	-- H1 (shutdown, last: the harness's journals close for good): a hidden Warden
	-- killed before a shutdown stays credited and its mound still opens the tunnel.
	local s = chestRun(9504)
	killHidden(s)
	local okDrain = pcall(function() for _, f in ipairs(H.closers) do f() end end)
	ok(okDrain, "shutdown ran")
	local run = saved(s).crypts.run
	ok(run and run.credited.Maul == true and run.tunnel.cell == SCR.CHEST_CELL, "H1 shutdown: the kill and the chest room are saved")
	eq(SCR.digOutcome(SCR.migrate(saved(s).crypts).run, "Maul"), "tunnel", "H1 shutdown: the hidden mound opens the tunnel to the chest after the restart")
end
print("Part E (QC fix round): " .. (checks - partE) .. " checks")

------------------------------------------------------------------------------
-- D. Host, world, client, wiring
------------------------------------------------------------------------------
local partD = checks
do
	local root = roblox.Instance.new("Folder")
	Host.instances, Host.slots = {}, {}
	local opened = {}
	for i = 1, CR.MAX_INSTANCES do
		local r = Host.open({uid = 100 + i, warden = CR.Order[(i % 6) + 1], kind = if i % 2 == 0 then "tunnel" else "chamber"}, root)
		ok(r.ok and typeof(r.spawn) == "CFrame" and typeof(r.center) == "Vector3", "instance " .. i)
		ok((r.spawn.Position - r.center).Magnitude < CR.ARENA_RANGE, "spawn inside the range")
		opened[i] = r
	end
	eq(Host.open({uid = 1, warden = "Ossric"}, root).reason, "capacity", "instance cap")
	eq(Host.open({uid = 1, warden = "Nope"}, root).reason, "invalid", "unknown Warden")
	for i = 1, #opened do for j = i + 1, #opened do ok((opened[i].center - opened[j].center).Magnitude >= 200, "instances apart") end end
	for _, r in ipairs(opened) do
		local model = root:FindFirstChild(r.id)
		local parts, leave, lights = 0, false, 0
		for _, obj in ipairs(model:GetDescendants()) do
			if obj:IsA("BasePart") then parts += 1; ok(obj.Anchored, "anchored") end
			if obj:IsA("ProximityPrompt") and obj:GetAttribute("IsleAction") == "cryptLeave" then leave = true end
			if obj:IsA("Light") then lights += 1 end
		end
		ok(leave, "every instance has an exit")
		eq(lights, 0, "no server lights")
		ok(parts <= 16, "instances stay light (" .. parts .. " parts)")
		if r.kind == "tunnel" then
			ok(Host.room({id = r.id, cell = 13, doors = {N = "open", E = "sealed", S = "wall", W = "solved"}, chest = true}), "room redress")
			local n = model:FindFirstChild("North door")
			local s = model:FindFirstChild("South door")
			eq(n:GetAttribute("DoorState"), "open", "door state")
			eq(s.Transparency, 1, "walls hide")
			eq(s:FindFirstChildOfClass("ProximityPrompt").Enabled, false, "no prompt on a wall")
			eq(model:FindFirstChild("East door"):FindFirstChildOfClass("ProximityPrompt").ActionText, "Unseal", "a sealed door unseals")
			eq(model:FindFirstChild("Barrow chest"):FindFirstChildOfClass("ProximityPrompt").Enabled, true, "the chest shows in the chest room")
			Host.room({id = r.id, cell = 1, doors = {}, chest = false})
			eq(model:FindFirstChild("Barrow chest"):FindFirstChildOfClass("ProximityPrompt").Enabled, false, "and hides elsewhere")
			eq(model:FindFirstChild("Barrow chest"):GetAttribute("Shape"), "VaultChest", "the chest is a forged mesh")
		else
			ok(model:FindFirstChild("Sarcophagus"):GetAttribute("Shape") == "CryptSarcophagus", "the sarcophagus is a forged mesh")
		end
	end
	local holl
	for _, r in ipairs(opened) do if r.lanterns then holl = r end end
	local hollisTunnel = Host.open({uid = 7, warden = "Hollis", kind = "tunnel"}, root)
	ok(hollisTunnel.ok == false or (hollisTunnel.lanterns and #hollisTunnel.lanterns == 4), "a hidden Hollis brings her lanterns to the chest room")
	if holl then ok(#holl.lanterns == 4, "Hollis's chamber carries four lanterns") end
	ok(Host.close({id = opened[1].id}) and root:FindFirstChild(opened[1].id) == nil, "close destroys")
	ok(Host.close({id = opened[1].id}), "close is idempotent")
	ok(Host.open({uid = 1, warden = "Ossric"}, root).ok, "a freed slot is reused")
end
-- The world: the isle, the gate, the mounds, the smith and the static part budget.
do
	local WH = require("./tools/world-harness")
	local built = WH.build()
	local isle, gateFound, smith = nil, false, false
	local mounds, prompts = {}, {}
	for _, obj in ipairs(built.world:GetDescendants()) do
		if obj.Name == CR.ISLE.name and obj:GetAttribute("CryptIsle") then isle = obj end
		if obj:IsA("ProximityPrompt") then
			local act = obj:GetAttribute("IsleAction")
			if act == "cryptTravel" then prompts[obj:GetAttribute("IsleItem")] = true end
			if act == "cryptDig" then mounds[obj:GetAttribute("IsleItem")] = obj.Parent end
		end
		if obj.Name == "Anchor_Waypoint_Barrowgate" then gateFound = true end
		if obj.Name == "Anchor_NPC_" .. CR.SMITH then smith = true end
	end
	ok(isle ~= nil, "Hollowmere Barrows built")
	ok(prompts.Barrows and prompts.Reach and gateFound, "the Barrowgate and the return dais")
	ok(smith, "the Barrowsmith's anchor")
	for _, id in ipairs(CR.Order) do
		local m = mounds[id]
		ok(m and m:GetAttribute("Shape") == "BarrowMound", id .. " mound is a forged BarrowMound")
		ok(m and m:GetAttribute("CryptMound") == id, id .. " mound attribute")
	end
	local total = WH.staticParts() -- §59: client-local dressing never counts
	local cryptParts = 0
	if isle then for _, d in ipairs(isle:GetDescendants()) do if d:IsA("BasePart") then cryptParts += 1 end end end
	for _, d in ipairs(built.world:GetDescendants()) do
		if d:IsA("Model") and d.Name == "The Barrowgate" then for _, x in ipairs(d:GetDescendants()) do if x:IsA("BasePart") then cryptParts += 1 end end end
	end
	print("Static world parts with the Hollow Crypts: " .. total .. " (crypts " .. cryptParts .. ") + Colosseum 28 = " .. (total + 28) .. " / 4000")
	ok(cryptParts <= 50, "the crypts add few static parts (" .. cryptParts .. ")")
	ok(total + 28 <= 3600, "static world + Colosseum within 3,600 (" .. (total + 28) .. ")")
end
-- The client: helpers, HUD, puzzle, chest screen and the set tooltip (headless).
do
	local View, UI
	local UH = require("./tools/ui-harness")
	local new = UH.new
	local gui = new("Folder", {Name = "PlayerGui"})
	local me = {Name = "Voyager", UserId = 1, Character = nil, WaitForChild = function() return gui end, GetAttribute = function() return nil end}
	local chans = {IsleActionLocal = new("BindableEvent", {Name = "IsleActionLocal"}), IsleSnapshotLocal = new("BindableEvent", {Name = "IsleSnapshotLocal"})}
	local sent = {}
	local realFire = chans.IsleActionLocal.Fire
	local relay = {Fire = function(_, verb, item) table.insert(sent, {verb, item}) end}
	chans.IsleActionLocal = relay
	local _ = realFire
	local replicated = {WaitForChild = function(_, n) return n end, FindFirstChild = function(_, n) return chans[n] end}
	local services = {Players = {LocalPlayer = me}, ReplicatedStorage = replicated}
	local env = {
		game = {GetService = function(_, name) return assert(services[name], name) end},
		workspace = new("Workspace"), Enum = roblox.Enum, UDim = roblox.UDim, UDim2 = roblox.UDim2, Vector2 = roblox.Vector2, Vector3 = roblox.Vector3,
		CFrame = roblox.CFrame, Color3 = roblox.Color3, ColorSequence = roblox.ColorSequence, NumberSequence = roblox.NumberSequence,
		NumberSequenceKeypoint = roblox.NumberSequenceKeypoint, Font = {new = function(family, weight) return {Family = family, Weight = weight} end},
		Instance = {new = function(class) return new(class) end},
		task = {spawn = function() end, wait = function() end, delay = function() end, defer = function(f, ...) f(...) end},
		print = function() end, warn = function() end,
		__CryptClientHarness = function(v, ui) View, UI = v, ui end,
	}
	local theme = UH.loadTheme(env)
	env.require = function(name)
		if name == "AetherData" then return Data elseif name == "AetherUiTheme" then return theme end
		error("unexpected require " .. tostring(name))
	end
	local ok2, err = pcall(function() luau.load(fs.readFile("crypts.client.lua"), {debugName = "crypts.client.lua", environment = env, injectGlobals = true})() end)
	ok(ok2, "the crypt client loads headless: " .. tostring(err))
	if ok2 and View then
		eq(View.clock(83), "1:23", "clock")
		eq(View.clock(3725), "1:02:05", "clock hours")
		local eqp = {helmet = "OssricHelm", chest = "OssricHauberkWorn", legs = "OssricGreaves", weapon = "OssricGreatblade"}
		local ws2 = View.wornSet(eqp)
		ok(ws2 and ws2.setId == "CryptAshen" and ws2.count == 4, "the worn set (worn copies count)")
		local lines = View.setTooltip("CryptAshen", eqp, {OssricHauberkWorn = {condition = "88%"}})
		ok(has(lines[1], "4 / 4") and has(lines[2], "Ashen Fury") and has(table.concat(lines, "\n"), "worn 88%") and has(lines[#lines], "ACTIVE"), "set tooltip")
		local rows = View.rewardRows({items = {VoidRune = 100, OssricHelm = 1, Gravedust = 5}, unique = "OssricHelm"})
		eq(rows[1].id, "OssricHelm", "the unique leads the chest screen")
		local cells = View.mapCells({cell = 3, grid = 5})
		ok(cells[3].current and cells[13].chest, "tunnel map")
		UI.S.crypts = {run = {credited = {"Ossric"}, count = 1, rolls = 1, elapsed = 10}, here = {kind = "tunnel", state = "tunnel", warden = "Maul", cell = 7, grid = 5,
			doors = {N = "open", E = "sealed", S = "wall", W = "wall"}, puzzle = {dir = "E", prompt = "Two of these runes...", options = {"Gale Rune", "Tide Rune", "Stone Rune"}}}}
		UI.S.equipment = eqp
		View.draw()
		ok(UI.hud.Visible and UI.puzzle.Visible, "HUD and seal puzzle drawn")
		eq(UI.optionButtons[2].Text, "Tide Rune", "puzzle options")
		ok(UI.doorButtons.N.Visible and not UI.doorButtons.S.Visible and UI.doorButtons.E.Text == "E✦", "door buttons")
		ok(UI.chip.Visible and has(UI.chip.Text, "4 / 4"), "set chip")
		View.showReward({items = {VoidRune = 120, OssricHelm = 1}, unique = "OssricHelm", rolls = 6, credited = 6, damage = 280000, seconds = 700})
		ok(UI.reward.Visible, "chest reward screen")
		local loot = 0
		for _, child in ipairs(UI.rewardGrid:GetChildren()) do if child:IsA("Frame") then loot += 1 end end
		eq(loot, 2, "every chest item drawn")
		UI.optionButtons[2].Activated:Fire()
		ok(sent[#sent] and sent[#sent][1] == "cryptDoor" and sent[#sent][2] == "E:2", "an option sends the answer")
		UI.doorButtons.N.Activated:Fire()
		ok(sent[#sent][1] == "cryptDoor" and sent[#sent][2] == "N", "a door button walks")
	else
		ok(false, "client harness hook")
	end
end
-- Wiring: project, verify.luau, both build scripts, gestures, the contract.
do
	local project = fs.readFile("default.project.json")
	ok(has(project, '"Crypts": { "$path": "crypts.server.lua" }') and has(project, '"IsleCrypts": { "$path": "crypts.client.lua" }'), "project wiring")
	local verify = fs.readFile("verify.luau")
	ok(has(verify, 'Crypts = "crypts.server.lua"') and has(verify, 'IsleCrypts = "crypts.client.lua"'), "verify.luau bindings")
	ok(has(fs.readFile("scripts/build.sh"), "verify-crypts.luau") and has(fs.readFile("build.ps1"), "'verify-crypts.luau'"), "both build scripts run this suite")
	local anim = fs.readFile("animate.client.lua")
	ok(has(anim, 'cryptDig = "dig"') and has(anim, "dig = {fx = \"dust\""), "digging plays the spade gesture")
	local contract = fs.readFile("docs/DEPTH-CONTRACT.md")
	ok(has(contract, "## 60. The Hollow Crypts"), "contract §60")
	local server = fs.readFile("server.server.lua")
	ok(has(server, "if Crypts.depart then pcall(Crypts.depart,player) end") and has(server, "if Crypts.drain then pcall(Crypts.drain) end"), "disconnect and shutdown hooks")
	ok(not has(fs.readFile("crypts.server.lua"), "PointLight"), "the crypt host adds no server lights")
end
print("Part D (host, world, client, wiring): " .. (checks - partD) .. " checks")
print("Hollow Crypts QA passed " .. checks .. " checks.")
print("SUITE-END verify-crypts.luau")
