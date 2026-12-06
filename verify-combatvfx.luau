-- Combat VFX (docs/DEPTH-CONTRACT.md §62).
-- Part A: spells: every Data.Spells id and every rune maps to a school (never
--   the Arcane fallback); each school has a distinct cast, bolt and impact.
-- Part B: weapons: every held weapon class maps to a swing trail; trail
--   timings, combo windows and hit-stops equal animate.client.lua's §47
--   gestures; weight ordering; rarity tints; crit variants.
-- Part C: hit sparks: every §48 rig maps to flesh / stone / metal / ethereal.
-- Part D: telegraphs: every server telegraph kind (and cone / line) maps to a
--   decal shape; windows equal the server's windups (never clamped); fill
--   progress; danger colour language and colour-blind patterns; flashing.
-- Part E: boss signatures for every Warden, lair, raid, world and story boss.
-- Part F: tier budgets (phone Lite), fidelity, pools (no allocation).
-- Part G: damage-number accents, the §48 dissolve, shake rules, cast timing.
-- Part H: source checks (no allocation in the step, reduced-motion and
--   flashing guards, combat.client hand-off, packaging, both build lists).
-- Part I: combatvfx.client.lua headless: every event, pools stay fixed,
--   budgets hold, telegraph fill to the impact, reduced motion, flashing.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local roblox = require("@lune/roblox")
local Vector3, Vector2, CFrame, Color3, UDim2 = roblox.Vector3, roblox.Vector2, roblox.CFrame, roblox.Color3, roblox.UDim2
local checks = 0
local function ok(cond, case) assert(cond, case); checks += 1 end
local function eq(a, b, case) assert(a == b, case .. " expected " .. tostring(b) .. ", got " .. tostring(a)); checks += 1 end
local function near(a, b, tol, case) assert(math.abs(a - b) <= tol, case .. " expected " .. tostring(b) .. ", got " .. tostring(a)); checks += 1 end
local function has(text, needle) return string.find(text, needle, 1, true) ~= nil end
local function load(path, env)
	return luau.load(fs.readFile(path), {debugName = path, environment = env or {}, injectGlobals = true})()
end
local Data = load("shared/GameData.lua")
local CV = load("shared/CombatVfx.lua")
local L = load("shared/LightingProfiles.lua", {Color3 = Color3})
local Rules = load("shared/CreatureRules.lua", {CFrame = CFrame, Vector3 = Vector3, Color3 = Color3})
local Cat = load("art/CreatureCatalog.lua")
local animateSource = fs.readFile("animate.client.lua")
local clientSource = fs.readFile("combatvfx.client.lua")
local combatSource = fs.readFile("combat.client.lua")
local part

------------------------------------------------------------------------------
-- Part A: spells and runes
------------------------------------------------------------------------------
part = checks
for _, id in ipairs(CV.ELEMENT_ORDER) do
	local e = CV.ELEMENTS[id]
	ok(e ~= nil, id .. " school exists")
	ok(CV.BOLT_SHAPES[e.bolt.shape], id .. " bolt shape " .. tostring(e.bolt.shape))
	ok(CV.BURSTS[e.impact.burst], id .. " impact burst " .. tostring(e.impact.burst))
	ok(CV.DECALS[e.impact.decal] ~= nil, id .. " impact decal " .. tostring(e.impact.decal))
	ok(e.impact.decalLife > 0 and e.impact.ring > 0, id .. " decal fades and ring expands")
	ok(e.bolt.flicker > 0 and e.bolt.trailLife > 0, id .. " bolt flickers and trails")
	ok(e.cast.glyph.points >= 3 and e.cast.glyph.spokes >= 1 and e.cast.glyph.rings >= 1, id .. " glyph circle")
	for _, key in ipairs({"core", "glow", "trail", "deep"}) do ok(type(e[key]) == "string" and #e[key] == 6, id .. " colour " .. key) end
end
-- Distinct casts: no two schools share a glyph signature or a hand colour.
local seenGlyph, seenHand = {}, {}
for _, id in ipairs(CV.ELEMENT_ORDER) do
	local e = CV.ELEMENTS[id]
	local g = e.cast.glyph
	local sig = g.points .. ":" .. g.spokes .. ":" .. g.rings .. ":" .. e.cast.spin
	ok(seenGlyph[sig] == nil, id .. " glyph circle distinct from " .. tostring(seenGlyph[sig]))
	seenGlyph[sig] = id
	ok(seenHand[e.cast.hand] == nil, id .. " hand glow distinct")
	seenHand[e.cast.hand] = id
end
-- The four elements each have their own decal (scorch / frost / crack / swirl) and bolt shape.
local decals, shapes = {}, {}
for _, id in ipairs({"Gale", "Tide", "Stone", "Ember"}) do
	local e = CV.ELEMENTS[id]
	ok(not decals[e.impact.decal], id .. " decal unique among the elements")
	ok(not shapes[e.bolt.shape], id .. " bolt shape unique among the elements")
	decals[e.impact.decal], shapes[e.bolt.shape] = true, true
end
eq(CV.ELEMENTS.Ember.impact.decal, "scorch", "Ember scorches")
eq(CV.ELEMENTS.Tide.impact.decal, "frost", "Tide frosts")
eq(CV.ELEMENTS.Bind.impact.decal, "vine", "Rootbind leaves vines")
-- Every spell.
local spellCount = 0
for _, id in ipairs(Data.SpellOrder) do
	local p = CV.spellProfile(id, Data)
	ok(p ~= nil, id .. " has a profile")
	ok(p.element ~= "Arcane", id .. " maps to a real school, not the fallback")
	ok(p.profile == CV.ELEMENTS[p.element] and p.tierDef == CV.TIERS[p.tier], id .. " profile tables")
	local spell = Data.Spells[id]
	if spell.element then eq(p.element, spell.element, id .. " element") end
	if spell.tier then eq(p.tier, spell.tier, id .. " tier") end
	spellCount += 1
end
ok(spellCount >= 15, "every spell checked (" .. spellCount .. ")")
for _, tier in ipairs(Data.CombatStyles.spellTiers) do
	ok(CV.TIERS[tier.id] ~= nil, "tier " .. tier.id .. " has a look")
end
ok(CV.TIERS.Dart.scale < CV.TIERS.Lance.scale and CV.TIERS.Lance.scale < CV.TIERS.Cascade.scale, "tiers grow")
ok(CV.TIERS.Dart.rings < CV.TIERS.Cascade.rings, "Cascade draws more glyph rings")
-- Tier accents = the catalyst runes' schools.
eq(CV.TIERS.Dart.accent, "Spark", "Dart accent = Spark")
eq(CV.TIERS.Lance.accent, "Void", "Lance accent = Void (Surge)")
eq(CV.TIERS.Cascade.accent, "Torrent", "Cascade accent = Torrent")
-- Every rune: altar runes and combination runes.
local RB = Data.Runebinding
local runeCount = 0
for _, a in ipairs(RB.Altars) do
	local rp = CV.runeProfile(a.rune, Data)
	ok(rp ~= nil and CV.ELEMENTS[rp.school] ~= nil and rp.school ~= "Arcane", a.rune .. " has a school")
	if a.element then eq(rp.school, a.element, a.rune .. " school = its element") end
	runeCount += 1
end
for _, c in ipairs(RB.Combos) do
	local rp = CV.runeProfile(c.id, Data)
	ok(rp ~= nil and #rp.schools == 2 and rp.schools[1] ~= rp.schools[2], c.id .. " blends two schools")
	eq(rp.color, c.color, c.id .. " keeps its rune colour")
	runeCount += 1
end
eq(runeCount, #RB.Altars + #RB.Combos, "every rune checked")
-- Glyph schools cover every glyph a spell can cost.
for _, id in ipairs(Data.SpellOrder) do
	for glyph in pairs(Data.Spells[id].costs) do
		if Data.Items[glyph] and Data.Items[glyph].category == "glyph" then ok(CV.GLYPH_SCHOOL[glyph] ~= nil, glyph .. " has a school") end
	end
end
print("Part A (spells, runes): " .. (checks - part) .. " checks.")

------------------------------------------------------------------------------
-- Part B: weapons
------------------------------------------------------------------------------
part = checks
local H = Data.Held
for class, def in pairs(H.CLASSES) do
	if def.kind == "weapon" or def.kind == "offhand" then
		local w = CV.WEAPONS[class]
		ok(w ~= nil, class .. " has a swing look")
		ok(CV.TRAILS[w.trail], class .. " trail kind " .. tostring(w.trail))
		ok(CV.WEIGHT_ORDER[w.weight] ~= nil, class .. " weight")
		eq(w.gesture, H.ATTACK[class], class .. " trail follows the §47 gesture it swings")
		eq(#w.impacts, #w.hitstops, class .. " one hit-stop per impact")
	end
end
-- Every weapon item resolves to a class with a look.
local weapons = 0
for id, def in pairs(Data.Items) do
	if def.kind == "weapon" then
		local class = H.classOf(def)
		ok(class ~= nil and CV.WEAPONS[class] ~= nil, id .. " weapon class has a swing look")
		weapons += 1
	end
end
ok(weapons > 30, "every weapon item checked (" .. weapons .. ")")
-- The trail kinds the brief names.
eq(CV.WEAPONS.sword.trail, "ribbon", "sword arc ribbon")
eq(CV.WEAPONS.greatblade.trail, "cleave", "greatblade heavy cleave")
eq(CV.WEAPONS.maul.trail, "cleave", "maul heavy cleave")
eq(CV.WEAPONS.dagger.trail, "flick", "dagger flicks")
eq(CV.WEAPONS.longbow.trail, "snap", "bow string snap")
eq(CV.WEAPONS.staff.trail, "channel", "staff channel")
-- §47 parity: impacts, hit-stops and combo windows parsed from animate.client.lua.
local function gestureBlock(name)
	local s = string.find(animateSource, "\n\t" .. name .. " = {", 1, true)
	assert(s, "gesture " .. name)
	local e = string.find(animateSource, "\n\t[%a_]+ = {", s + 4)
	return string.sub(animateSource, s, e)
end
local function impacts(block)
	local out = {}
	for line in string.gmatch(block, "[^\n]+") do
		local t = string.match(line, "key%(([%d%.]+), [%w_%.]+, \"%a+\", \"impact\"%)") or string.match(line, "key%(([%d%.]+), [%w_%.]+, \"%a+\", \"release\"%)")
		if t then
			-- One impact per variant line (the first marked key on it).
			table.insert(out, tonumber(t))
		end
	end
	return out
end
for class, w in pairs(CV.WEAPONS) do
	local block = gestureBlock(w.gesture)
	local hs = string.match(block, "hitstops = {([^}]*)}")
	if hs then
		local list = {}
		for v in string.gmatch(hs, "[%d%.]+") do table.insert(list, tonumber(v)) end
		eq(#list, #w.hitstops, class .. " hit-stop count = §47")
		for i, v in ipairs(list) do eq(w.hitstops[i], v, class .. " hit-stop step " .. i .. " = §47") end
		local window = tonumber(string.match(block, "window = ([%d%.]+)"))
		eq(w.window, window, class .. " combo window = §47")
	else
		for _, v in ipairs(w.hitstops) do eq(v, 0, class .. " no melee hit-stop (§47 has none)") end
	end
	local list = impacts(block)
	eq(#list, #w.impacts, class .. " impact count = §47 variants")
	for i, v in ipairs(list) do near(w.impacts[i], v, 1e-9, class .. " impact " .. i .. " = §47 key") end
	-- The trail fits inside the melee cadence after its impact.
	if w.trail ~= "snap" and w.trail ~= "channel" then
		for _, t in ipairs(w.impacts) do ok(t < 0.45, class .. " trail peaks inside the 0.45 s melee cadence") end
		ok(w.life * CV.CRIT.life <= 0.4, class .. " trail (even a crit's) fades within 0.4 s")
	end
end
-- Weight ordering: the heaviest step's hit-stop and the shake grow with weight.
local function maxStop(class) local m = 0 for _, v in ipairs(CV.WEAPONS[class].hitstops) do m = math.max(m, v) end return m end
ok(maxStop("dagger") < maxStop("sword") and maxStop("sword") <= maxStop("greatblade"), "hit-stop: light < medium <= heavy")
ok(maxStop("glaive") < maxStop("maul"), "glaive (medium) < maul (heavy)")
for a, wa in pairs(CV.WEAPONS) do
	for b, wb in pairs(CV.WEAPONS) do
		if CV.WEIGHT_ORDER[wa.weight] < CV.WEIGHT_ORDER[wb.weight] then
			ok(wa.shake <= wb.shake, a .. " shakes no more than " .. b)
			ok(wa.width <= wb.width, a .. " trail no wider than " .. b)
		end
	end
end
-- Hit-stop helper: crits add a little, capped; bows / staves never stop.
eq(CV.hitstop("sword", 3, false), 0.08, "sword finisher hit-stop")
near(CV.hitstop("dagger", 1, true), 0.045, 1e-9, "dagger crit adds 20 ms")
ok(CV.hitstop("maul", 1, true) <= CV.MAX_HITSTOP, "crit hit-stop capped")
eq(CV.hitstop("longbow", 1, true), 0, "bows never hit-stop")
eq(CV.hitstop("staff", 1, true), 0, "staves never hit-stop")
-- Rarity tints and crits.
local lastMix = -1
for _, r in ipairs({"Common", "Uncommon", "Rare", "Epic", "Legendary", "Mythic"}) do
	ok(Data.Rarity[r] ~= nil, r .. " rarity exists")
	local look = CV.weaponLook("sword", r, false, Data)
	ok(CV.RARITY_MIX[r] > lastMix, r .. " tints more than the rarity below")
	lastMix = CV.RARITY_MIX[r]
	ok(CV.distance(look.color, Data.Rarity[r].color) < CV.distance(CV.WEAPONS.sword.base, Data.Rarity[r].color) + 1e-9, r .. " trail leans toward the rarity colour")
	eq(look.sparkle, Data.Rarity[r].rank >= 5, r .. " sparkle only for Legendary+")
	local crit = CV.weaponLook("sword", r, true, Data)
	ok(crit.width > look.width and crit.life > look.life and crit.crit, r .. " crit trail wider and longer")
	eq(crit.edge, CV.CRIT.edge, r .. " crit edge")
end
ok(CV.distance(CV.weaponLook("sword", "Epic", false, Data).color, CV.weaponLook("sword", "Rare", false, Data).color) > 0.1, "Epic and Rare trails differ")
print("Part B (weapons): " .. (checks - part) .. " checks.")

------------------------------------------------------------------------------
-- Part C: hit sparks by material
------------------------------------------------------------------------------
part = checks
local used = {}
for rig in pairs(Cat.rigs) do
	local m = CV.RIG_MATERIAL[rig]
	ok(m ~= nil and CV.MATERIALS[m] ~= nil, rig .. " rig has a hit material")
	used[m or ""] = true
end
for _, m in ipairs({"flesh", "stone", "metal", "ethereal"}) do
	ok(used[m], m .. " is used by some rig")
	local spec = CV.MATERIALS[m]
	ok(spec.count > 0 and spec.speed > 0 and #spec.colors == 2, m .. " spark spec")
end
local kinds = {}
for m, spec in pairs(CV.MATERIALS) do
	ok(not kinds[spec.kind], m .. " spark kind distinct")
	kinds[spec.kind] = true
end
eq(CV.materialOf("golem"), "metal", "golems ring like metal")
eq(CV.materialOf("wraith"), "ethereal", "wraiths are ethereal")
eq(CV.materialOf("sentinel"), "stone", "the marble sentinel chips")
eq(CV.materialOf("boar"), "flesh", "boars bleed")
eq(CV.materialOf("golem", true), "flesh", "a player is flesh")
eq(CV.materialOf("no-such-rig"), "flesh", "unknown rig falls back to flesh")
eq(CV.MATERIALS.ethereal.gravity, 0, "ethereal wisps float")
ok(CV.MATERIALS.metal.streak and CV.MATERIALS.metal.speed > CV.MATERIALS.flesh.speed, "metal sparks streak fastest")
print("Part C (materials): " .. (checks - part) .. " checks.")

------------------------------------------------------------------------------
-- Part D: telegraphs
------------------------------------------------------------------------------
part = checks
-- Every shape is defined, has a tone with a pattern and a hint.
for _, name in ipairs(CV.SHAPE_ORDER) do
	local s = CV.SHAPES[name]
	ok(s ~= nil, name .. " shape")
	ok(CV.TONES[s.tone] ~= nil and CV.TONES[s.tone].pattern ~= nil, name .. " tone with a pattern")
	ok(type(s.hint) == "string" and #s.hint > 4, name .. " hint")
	eq(CV.shapeFor(s.server), name, name .. " server kind round-trip")
end
for _, need in ipairs({"circle", "cone", "line", "cross", "half", "beam"}) do ok(CV.SHAPES[need] ~= nil, "brief shape " .. need) end
-- Every telegraphed attack in every roster maps to a shape; its windup is a
-- readable server window the client never clamps.
local attacks, kindsUsed = 0, {}
for _, roster in ipairs(CV.rosters(Data)) do
	for bossId, def in pairs(roster[2]) do
		for attackId, a in pairs(def.attacks or {}) do
			if a.kind ~= "adds" and a.kind ~= "sigils" then
				local label = roster[1] .. " " .. bossId .. "." .. attackId
				ok(CV.TELEGRAPHED[a.kind], label .. " kind " .. a.kind .. " is a telegraph")
				ok(CV.shapeFor(a.kind) ~= nil, label .. " maps to a decal shape")
				ok(a.windup >= CV.TELEGRAPH.READ_MIN, label .. " windup readable")
				ok(a.windup >= CV.TELEGRAPH.MIN_WINDUP and a.windup <= CV.TELEGRAPH.MAX_WINDUP, label .. " windup inside the client clamp (decal = server window)")
				if a.radius then ok(a.radius >= 2 and a.radius <= 60, label .. " radius inside the decal clamp") end
				if a.width then ok(a.width >= 1 and a.width <= 40 and a.length >= 4 and a.length <= 120, label .. " band inside the decal clamp") end
				kindsUsed[a.kind] = true
				attacks += 1
			end
		end
	end
end
ok(attacks >= 50, "every telegraphed attack checked (" .. attacks .. ")")
for _, k in ipairs({"disc", "ring", "safe", "tiles", "cross", "beam", "half"}) do ok(kindsUsed[k], "server uses " .. k) end
-- The server broadcasts exactly these kinds, and the lattice tiles are named Tile_<n>.
local server = fs.readFile("combat.server.lua")
ok(has(server, 'broadcast(r.center, "telegraph", {center = tg.center, radius = tg.radius, kind = tg.kind, windup = tg.windup'), "lair / raid / story / crypt telegraph payload")
ok(has(server, 'ux = tg.ux, uz = tg.uz, width = tg.width, length = tg.length'), "band payload carries direction and size")
ok(has(fs.readFile("lairs.server.lua"), '"Tile_" .. index') and has(fs.readFile("raids.server.lua"), '"Tile_" .. index'), "lattice tiles are Tile_<n>")
do -- QC M6 (lead): the server's charged tile is Neon in the danger hue.
	local r, g, b = string.match(server, "part%.Color, part%.Material = Color3%.fromRGB%((%d+), (%d+), (%d+)%), Enum%.Material%.Neon")
	ok(r ~= nil, "a charged tile turns Neon (the client watches Material)")
	eq(string.format("%02X%02X%02X", tonumber(r), tonumber(g), tonumber(b)), CV.TONES.danger.fill, "M6: the charged tile is the danger hue")
end
-- Fill progress: 0 at the warning, 1 exactly at the server's resolve, monotonic.
for _, windup in ipairs({0.3, 1.5, 1.8, 2.2, 3.0, 3.4, 6}) do
	local at = 500 + windup
	near(CV.fillAt(500, at, windup), 0, 1e-9, "fill 0 at the warning (" .. windup .. ")")
	eq(CV.fillAt(at, at, windup), 1, "fill exactly 1 at the impact (" .. windup .. ")")
	near(CV.fillAt(at - windup / 2, at, windup), 0.5, 1e-9, "fill half way (" .. windup .. ")")
	local last = -1
	for i = 0, 60 do
		local f = CV.fillAt(500 + windup * i / 60, at, windup)
		ok(f >= last, "fill monotonic")
		last = f
	end
	eq(CV.fillAt(at + 5, at, windup), 1, "fill holds at 1 after the impact")
end
-- Urgency: faster near the impact; steady under reduced motion.
eq(CV.urgency(0.2, 1, true), 0.6, "reduced motion: steady rim before urgent")
eq(CV.urgency(0.9, 1, true), 1, "reduced motion: solid rim when urgent")
ok(CV.TELEGRAPH.URGENT_HZ > CV.TELEGRAPH.PULSE_HZ, "the rim pulses faster when urgent")
-- §48 sync: the client's tolerance is inside the shortest windup.
ok(CV.TELEGRAPH.SYNC_TOLERANCE < CV.TELEGRAPH.READ_MIN, "TelegraphAt sync never jumps a whole window")
-- Danger colour language and colour-blind patterns.
local tones = {"danger", "safe", "lethal"}
local patterns = {}
for _, t in ipairs(tones) do
	local tone = CV.TONES[t]
	ok(not patterns[tone.pattern], t .. " pattern unique (" .. tone.pattern .. ")")
	patterns[tone.pattern] = t
	ok(CV.contrast(tone.fill, tone.edge) >= 1.5, t .. " rim stands off its fill")
	ok(CV.contrast(tone.fill, tone.deep) >= 2, t .. " fill stands off its deep shade")
	local stops = CV.patternStops(t)
	if tone.pattern == "rings" then
		eq(stops, nil, t .. " rings are drawn by strokes")
	else
		ok(#stops <= 20, t .. " pattern fits a UIGradient (<= 20 keypoints)")
		eq(stops[1][1], 0, t .. " pattern starts at 0")
		eq(stops[#stops][1], 1, t .. " pattern ends at 1")
		for i = 2, #stops do ok(stops[i][1] > stops[i - 1][1], t .. " pattern keypoints increase") end
		local solid, clear = false, false
		for _, s in ipairs(stops) do if s[2] == 0 then solid = true elseif s[2] > 0.3 then clear = true end end
		ok(solid and clear, t .. " pattern alternates solid and see-through bands")
	end
end
ok(CV.PATTERN_ROTATION.stripes ~= CV.PATTERN_ROTATION.bars, "stripes and bars run different ways")
for _, kind in ipairs({"none", "protanopia", "deuteranopia", "tritanopia"}) do
	local d = CV.simulate(CV.TONES.danger.fill, kind)
	local s = CV.simulate(CV.TONES.safe.fill, kind)
	ok(CV.distance(d, s) >= 0.45, "danger vs safe stay apart under " .. kind .. " (" .. string.format("%.2f", CV.distance(d, s)) .. ")")
	-- QC M5 (lead): lethal = violet with a large luminance gap and a white double rim.
	local lf = CV.simulate(CV.TONES.lethal.fill, kind)
	ok(CV.distance(lf, d) >= 0.5, "M5: lethal fill vs danger fill apart under " .. kind .. " (" .. string.format("%.2f", CV.distance(lf, d)) .. ")")
	ok(CV.contrast(lf, d) >= 1.9, "M5: lethal fill vs danger fill luminance gap under " .. kind .. " (" .. string.format("%.2f", CV.contrast(lf, d)) .. ")")
	local le, de = CV.simulate(CV.TONES.lethal.edge, kind), CV.simulate(CV.TONES.danger.edge, kind)
	ok(CV.distance(le, de) >= 0.4, "M5: lethal rim vs danger rim apart under " .. kind .. " (" .. string.format("%.2f", CV.distance(le, de)) .. ")")
	ok(CV.distance(lf, s) >= 0.5, "lethal fill vs safe fill apart under " .. kind)
end
eq(CV.TONES.lethal.edge, "FFFFFF", "M5: the lethal rim is white")
ok(CV.luminance(CV.TONES.lethal.fill) < CV.luminance(CV.TONES.danger.fill) / 3, "M5: the lethal fill is much darker than danger")
ok(CV.distance(CV.TONES.safe.fill, "6BE38B") > 0.3, "safe is blue, not the old green")
-- Every shape's tone: safe shapes use the safe tone, the rest danger (lethal for signatures).
for name, s in pairs(CV.SHAPES) do
	if name == "safe" then eq(s.tone, "safe", "safe shape tone") else eq(s.tone, "danger", name .. " tone") end
end
-- Cone rays cover the angle.
local rays = CV.coneRays(60)
eq(#rays, CV.CONE_RAYS, "cone rays")
near(rays[1].deg, -60 / 2 + 60 / CV.CONE_RAYS / 2, 1e-9, "first ray")
near(rays[#rays].deg, 60 / 2 - 60 / CV.CONE_RAYS / 2, 1e-9, "last ray")
-- Flashing effects (§50 setting): the calm path never goes white or lights up.
local calm, hot = CV.impactFlash(false), CV.impactFlash(true)
eq(calm.white, 0, "flashing off: no white flash")
eq(calm.light, 0, "flashing off: no light pulse")
ok(calm.rise >= 0.1, "flashing off: luminance eases in")
ok(calm.swell <= 1.05, "flashing off: a gentle swell")
ok(hot.white > 0.5 and hot.light > 0, "flashing on: a real flash")
ok(CV.FLASH_GAP >= 1 / 3, "at most three flashes per second (WCAG 2.3.1)")
for _, setting in ipairs({true, false}) do
	for _, reduced in ipairs({true, false}) do
		eq(CV.flashingAllowed(setting, reduced), L.flashingAllowed(setting, reduced), "flashing rule = §50 (" .. tostring(setting) .. ", " .. tostring(reduced) .. ")")
	end
end
eq(CV.flashingAllowed(nil, false), true, "flashing defaults on")
eq(CV.FLASHING_ATTR, L.FLASHING_ATTR, "same Flashing effects attribute as §50")
eq(CV.GRAPHICS_ATTR, L.SETTING_ATTR, "same graphics attribute as §35")
print("Part D (telegraphs): " .. (checks - part) .. " checks.")

------------------------------------------------------------------------------
-- Part E: boss signatures
------------------------------------------------------------------------------
part = checks
local index = CV.signatureIndex(Data)
local bosses, motifsByRoster = 0, {}
for _, roster in ipairs(CV.rosters(Data)) do
	motifsByRoster[roster[1]] = {}
	for bossId, def in pairs(roster[2]) do
		ok(CV.SIGNATURE_MOTIF[bossId] ~= nil, roster[1] .. " " .. bossId .. " has an authored signature motif")
		ok(CV.MOTIFS[CV.SIGNATURE_MOTIF[bossId]], bossId .. " motif is known")
		local entry = index.byBoss[bossId]
		ok(entry ~= nil, bossId .. " has a signature attack")
		ok(CV.TELEGRAPHED[entry.kind], bossId .. " signature is telegraphed (" .. entry.kind .. ")")
		eq(CV.signatureFor(index, bossId, entry.name), entry, bossId .. " signature found by boss + name")
		eq(CV.signatureFor(index, nil, entry.name), entry, bossId .. " signature found by name alone")
		ok(CV.signatureFor(index, bossId, "Not An Attack") == nil, bossId .. " other attacks are not signatures")
		motifsByRoster[roster[1]][CV.SIGNATURE_MOTIF[bossId]] = true
		bosses += 1
	end
end
ok(bosses >= 22, "every boss checked (" .. bosses .. ")")
for warden, attack in pairs(Data.Crypts.SIG_ATTACK) do
	eq(index.byBoss[warden].attack, attack, warden .. " signature = CR.SIG_ATTACK")
end
local wardenMotifs = 0
for _ in pairs(motifsByRoster.crypt) do wardenMotifs += 1 end
eq(wardenMotifs, #Data.Crypts.Order, "six Wardens, six distinct signature motifs")
-- Attack names are unique across rosters (the name index never collides).
local names = {}
for _, roster in ipairs(CV.rosters(Data)) do
	for bossId, def in pairs(roster[2]) do
		local entry = index.byBoss[bossId]
		ok(names[entry.name] == nil, entry.name .. " signature name unique")
		names[entry.name] = bossId
	end
end
ok(CV.SIGNATURE_TIME <= 1.5, "signatures are short")
print("Part E (signatures): " .. (checks - part) .. " checks.")

------------------------------------------------------------------------------
-- Part F: budgets, fidelity, pools
------------------------------------------------------------------------------
part = checks
local FIELDS = {"effects", "bolts", "decals", "trails", "telegraphs", "lights", "particles", "cull", "remoteCull", "decalLife"}
eq(#CV.TIER_ORDER, 4, "four budget sets")
for i = 2, #CV.TIER_ORDER do
	local hi, lo = CV.Budgets[CV.TIER_ORDER[i - 1]], CV.Budgets[CV.TIER_ORDER[i]]
	for _, f in ipairs(FIELDS) do
		ok(type(hi[f]) == "number" and type(lo[f]) == "number", f .. " numeric")
		ok(hi[f] >= lo[f], f .. ": " .. CV.TIER_ORDER[i - 1] .. " >= " .. CV.TIER_ORDER[i])
	end
end
for _, key in ipairs(CV.TIER_ORDER) do
	local b = CV.Budgets[key]
	ok(b.telegraphs >= CV.TELEGRAPH_PEAK, key .. " telegraph pool covers the peak (warnings are never dropped)")
	ok(b.remoteCull <= b.cull, key .. " remote cull inside the cull")
	ok(b.bolts <= b.effects and b.trails <= b.effects, key .. " sub-caps inside the effect cap")
	ok(b.remote == "low" or b.remote == "minimal", key .. " remote fidelity is reduced")
end
eq(CV.budgetKey("High", true), "Lite", "phones on High use Lite")
eq(CV.budgetKey("Balanced", true), "Lite", "phones on Balanced use Lite")
eq(CV.budgetKey("Performance", true), "Performance", "Performance wins on phones")
eq(CV.budgetKey("Nonsense", false), "High", "unknown tier -> High")
local lite = CV.Budgets.Lite
ok(lite.effects <= 18 and lite.lights <= 1 and lite.decals <= 4, "phone Lite budget is small")
eq(CV.fidelity(true, false, 10, lite), "full", "own effects full")
eq(CV.fidelity(false, true, 10, lite), "full", "duel foe full")
eq(CV.fidelity(false, false, 10, lite), "minimal", "other players minimal on Lite")
eq(CV.fidelity(false, false, 10, CV.Budgets.High), "low", "other players low on High")
eq(CV.fidelity(false, false, lite.remoteCull + 1, lite), "cull", "far other players culled")
eq(CV.fidelity(true, false, lite.cull + 1, lite), "cull", "beyond the cull even your own")
eq(CV.count(10, CV.Budgets.High, "full"), 10, "full count on High")
ok(CV.count(10, CV.Budgets.High, "low") < 10, "low fidelity fewer bits")
eq(CV.count(10, lite, "cull"), 0, "culled: nothing")
ok(CV.count(1, CV.Budgets.Performance, "minimal") >= 1, "a drawn effect keeps one bit")
-- Pool: fixed objects, no allocation after warm-up, priorities.
local made = 0
local pool = CV.newPool(function() made += 1; return {} end, 6)
eq(made, 6, "pool made up front")
local held = {}
for i = 1, 10000 do
	local o = pool.acquire(1)
	ok(o ~= nil, "acquire " .. i % 7) ; checks -= 1
	table.insert(held, o)
	if #held > 4 then pool.release(table.remove(held, 1)) end
end
eq(made, 6, "10,000 acquire / release cycles made nothing new")
local tele = CV.newPool(function() return {} end, 2)
local a1, a2 = tele.acquire(2), tele.acquire(2)
eq(tele.acquire(1), nil, "a cosmetic never evicts a warning")
local recycled = nil
local cos = CV.newPool(function() return {} end, 2, function(o) recycled = o end)
local c1 = cos.acquire(1)
cos.acquire(1)
eq(cos.acquire(1), c1, "a full cosmetic pool recycles the oldest")
eq(recycled, c1, "the recycle hook sees the evicted object")
eq(cos.live, 2, "live count stays at the pool size")
ok(a1 and a2, "warnings acquired")
print("Part F (budgets, pools): " .. (checks - part) .. " checks.")

------------------------------------------------------------------------------
-- Part G: splats, dissolve, shake, cast timing
------------------------------------------------------------------------------
part = checks
local HD = load("shared/HudDepth.lua")
for _, id in ipairs(Data.SpellOrder) do
	local spell = Data.Spells[id]
	if spell.kind == "damage" then
		local style = CV.accentStyle(HD.splatStyle({amount = 40, spell = id}, nil), {amount = 40, spell = id}, Data)
		eq(style.element, spell.element, id .. " splat names its school")
		eq(style.edge, CV.ELEMENTS[spell.element].glow, id .. " splat edge = school glow")
		eq(style.pip, CV.ELEMENTS[spell.element].trail, id .. " splat pip (the school trail colour)")
		eq(style.kind, "hit", id .. " still a hit")
	end
end
local crit = CV.accentStyle(HD.splatStyle({amount = 90, crit = true, spell = "EmberDart"}, nil), {amount = 90, crit = true, spell = "EmberDart"}, Data)
eq(crit.kind, "crit", "magic crit stays a crit")
eq(crit.edge, CV.SPLAT.crit.edge, "crit edge gold")
eq(crit.pip, CV.ELEMENTS.Ember.trail, "crit keeps its school pip")
local poison = CV.accentStyle(HD.splatStyle({amount = 7, poison = true}, nil), {amount = 7, poison = true}, Data)
eq(poison.kind, "poison", "poison splat")
eq(poison.tag, "poison", "poison says so in words (colour-blind safe)")
eq(poison.fill, CV.SPLAT.poison.fill, "poison fill")
local heal = CV.accentStyle(HD.splatStyle({amount = 25, heal = true}, nil), {amount = 25, heal = true}, Data)
eq(heal.kind, "heal", "heal untouched")
eq(heal.text, "+25", "heal reads +N")
local miss = CV.accentStyle(HD.splatStyle({miss = true, spell = "GaleDart"}, nil), {miss = true, spell = "GaleDart"}, Data)
eq(miss.kind, "miss", "miss untouched")
eq(miss.pip, nil, "miss carries no pip")
local melee = CV.accentStyle(HD.splatStyle({amount = 12}, nil), {amount = 12}, Data)
eq(melee.pip, nil, "melee hit has no pip")
ok(CV.contrast(CV.SPLAT.poison.fill, CV.SPLAT.poison.ink) >= 2.5, "poison number readable")
-- §48 dissolve consistency.
eq(CV.DEATH.DISSOLVE, Rules.TIMING.DISSOLVE, "death motes span the §48 dissolve")
eq(CV.DEATH.DISSOLVE_REDUCED, Rules.TIMING.DISSOLVE_REDUCED, "reduced dissolve matches §48")
eq(CV.deathTime(true), Rules.TIMING.DISSOLVE_REDUCED, "deathTime reduced")
eq(CV.deathTime(false), Rules.TIMING.DISSOLVE, "deathTime")
-- Shake: never under reduced motion; capped.
eq(CV.shakeAllowed(true), false, "no shake under reduced motion")
eq(CV.shakeAllowed(false), true, "shake otherwise")
for class in pairs(CV.WEAPONS) do ok(CV.hitShake(class, true) <= CV.SHAKE.max, class .. " shake capped") end
ok(CV.hitShake("maul", false) > CV.hitShake("dagger", false), "heavier weapons shake more")
-- Cast timing = the §47 gestures; the whole cast fits the fastest legal cadence.
local function releaseOf(gesture)
	local list = impacts(gestureBlock(gesture))
	return list[1]
end
for class, c in pairs(CV.CAST) do
	near(c.release, releaseOf(c.gesture), 1e-9, class .. " release = the §47 " .. c.gesture .. " key")
	eq(CV.castGlow(class, 0), 0, class .. " glow starts dark")
	near(CV.castGlow(class, c.release), 1, 1e-9, class .. " glow peaks at the release")
	eq(CV.castGlow(class, c.release + c.linger + 0.01), 0, class .. " glow gone after the linger")
	local last = -1
	for i = 0, 20 do
		local g = CV.castGlow(class, c.release * i / 20)
		ok(g >= last, class .. " glow ramps up")
		last = g
	end
end
for id, def in pairs(Data.Items) do
	if def.kind == "weapon" and (def.style == "magic" or def.style == "ranged") then
		local class = H.classOf(def)
		local c = CV.CAST[class]
		local speed = if def.style == "magic" then def.magic.speed else def.ranged.speed
		ok(c ~= nil, id .. " cast class " .. tostring(class))
		if def.style == "magic" then
			ok(c.release + c.linger <= speed / CV.MAX_HASTE + 1e-9, id .. " cast VFX fits the fastest cadence (" .. (speed / CV.MAX_HASTE) .. " s)")
		else
			-- Bows: the string snap rides the §47 loose key itself (no glow to outlast the shot).
			eq(c.release, CV.WEAPONS[class].impacts[1], id .. " string snap at the §47 loose")
			ok(c.linger <= speed / CV.MAX_HASTE, id .. " snap puff shorter than the fastest shot gap")
		end
	end
end
ok(has(combatSource, "local haste = 1 + math.clamp(attackSpeed, 0, 100) / 100"), "MAX_HASTE matches combat.client cooldown()")
eq(CV.MAX_HASTE, 2, "max haste x2")
print("Part G (splats, dissolve, shake, cast): " .. (checks - part) .. " checks.")

------------------------------------------------------------------------------
-- Part H: source checks
------------------------------------------------------------------------------
part = checks
local stepBlock = string.match(clientSource, "%-%- >>> STEP(.-)%-%- <<< STEP")
ok(stepBlock ~= nil, "the step block is marked")
local teleBlock = string.match(clientSource, "local function stepTelegraphs(.-)\n%-%-%-%-%-%-")
ok(teleBlock ~= nil, "the telegraph step is found")
for label, block in pairs({step = stepBlock, telegraphs = teleBlock}) do
	ok(not has(block, "{"), label .. ": no table constructors per frame")
	ok(not has(block, "function("), label .. ": no closures per frame")
	ok(not has(block, "Instance.new") and not has(block, ":Clone("), label .. ": no instances per frame")
	ok(not has(block, "TweenService"), label .. ": no tweens per frame")
	ok(not has(block, " .. "), label .. ": no string building per frame")
	ok(not has(block, "colorSeq(") and not has(block, "numSeq(") and not has(block, "rgb("), label .. ": no sequence / colour building per frame")
end
ok(has(clientSource, "pcall(Workspace.GetServerTimeNow, Workspace)"), "server time read without a closure")
local _, renders = string.gsub(clientSource, "RenderStepped:Connect", "")
eq(renders, 1, "one RenderStepped step")
ok(not has(clientSource, "Heartbeat:Connect"), "no Heartbeat loop")
ok(not has(clientSource, "FireServer") and not has(clientSource, "InvokeServer"), "client-only: never talks to the server")
ok(not has(clientSource, "TweenService"), "effects are stepped, not tweened")
-- Every Instance.new happens in the pool builders (or the one-time wiring).
local _, news = string.gsub(clientSource, "Instance%.new%(", "")
eq(news, 3, "Instance.new only in new() plus the cue and the API handle")
ok(has(clientSource, "CV.newPool(function() return makeHost(folder) end, b.effects"), "hosts pooled by the tier")
ok(has(clientSource, "CV.newPool(function() return makeDecal(folder) end, b.decals + 4"), "decals pooled by the tier")
ok(has(clientSource, "math.max(b.telegraphs, CV.TELEGRAPH_PEAK * 2)"), "warnings have their own pool")
ok(has(clientSource, "CV.newPool(function() return makeTrail(folder) end, b.trails"), "trails pooled by the tier")
ok(has(clientSource, "V.teleDecals.acquire(2)") and has(clientSource, "pool.acquire(2)"), "warnings acquire at priority 2")
-- Reduced motion and flashing guards.
ok(has(clientSource, "V.flashing = CV.flashingAllowed(player:GetAttribute(CV.FLASHING_ATTR), V.reduced)"), "flashing read from Settings")
ok(has(clientSource, "if not CV.shakeAllowed(V.reduced) then return end"), "shake refused under reduced motion")
ok(has(clientSource, "if now >= V.shakeUntil or V.reduced then return end"), "camera step idles under reduced motion")
ok(has(clientSource, "local spin = if V.reduced then 0 else r.spin * t"), "glyph circles do not spin under reduced motion")
ok(has(clientSource, "if rec.ripples and not V.reduced then"), "no ripples under reduced motion")
ok(has(clientSource, "local fl = V.flashing and rec.resolved - V.lastFlash >= CV.FLASH_GAP"), "strike flashes rate-limited")
ok(has(clientSource, "if strike and V.flashing and fidelity == \"full\""), "signature light only with flashing on")
-- combat.client.lua hand-off.
ok(has(combatSource, 'local function vfxLive() return player:GetAttribute("IsleCombatVfx") == true end'), "combat.client knows when the VFX layer runs")
ok(has(combatSource, 'vfxCue("cast", id, S.loadout.weapon)') and has(combatSource, 'vfxCue("swing", style, S.loadout.weapon)'), "cast / swing cues at the click")
ok(has(combatSource, "if not vfxLive() then projectile(payload) end"), "legacy bolts stand down")
ok(has(combatSource, "WBH.legacy(payload, WBH.drawBands)") and has(combatSource, "WBH.legacy(payload, WBH.drawDisc)"), "legacy warnings only for unclaimed warnings")
ok(has(combatSource, "if CVX and CVX.accentStyle then CVX.accentStyle(style, payload, Data) end"), "hitsplat accents")
ok(has(combatSource, "HD.splatStyle(payload, Theme)"), "the §34 splat style still drives the badge")
ok(has(clientSource, 'player:SetAttribute("IsleCombatVfx", true)'), "the VFX layer announces itself")
-- Cadence untouched: combat.client's cooldown and remotes are as before.
ok(has(combatSource, "local BASE_COOLDOWN = 0.45"), "melee cadence unchanged")
ok(has(combatSource, 'combat:FireServer("cast", model, id)') and has(combatSource, 'combat:FireServer(if style == "ranged" then "ranged" else "attack", model)'), "verbs unchanged")
-- Packaging and both build lists.
local project = fs.readFile("default.project.json")
ok(has(project, '"AetherCombatVfx": { "$path": "shared/CombatVfx.lua" }'), "rules module in ReplicatedStorage")
ok(has(project, '"IsleCombatVfx": { "$path": "combatvfx.client.lua" }'), "client in StarterPlayerScripts")
local packaging = fs.readFile("verify.luau")
ok(has(packaging, 'IsleCombatVfx = "combatvfx.client.lua"') and has(packaging, 'AetherCombatVfx = "shared/CombatVfx.lua"'), "verify.luau checks both")
ok(has(fs.readFile("scripts/build.sh"), "verify-combatvfx.luau") and has(fs.readFile("build.ps1"), "verify-combatvfx.luau"), "suite in both build lists")
ok(#luau.compile(clientSource) > 0 and #luau.compile(fs.readFile("shared/CombatVfx.lua")) > 0, "both compile")
print("Part H (source checks): " .. (checks - part) .. " checks.")

------------------------------------------------------------------------------
-- Part I: the client headless
------------------------------------------------------------------------------
part = checks
local UH = require("./tools/ui-harness")
local function boot(opts)
	opts = opts or {}
	local clock = {now = 10, server = 1000}
	local made = {n = 0, emitted = 0}
	local replicated = UH.new("ReplicatedStorage")
	UH.new("RemoteEvent", {Name = "IsleCombatFx"}).Parent = replicated
	local player = UH.new("Player", {Name = "Voyager", UserId = 1})
	UH.new("PlayerGui").Parent = player
	for k, v in pairs(opts.attrs or {}) do player:SetAttribute(k, v) end
	-- A character with a root, hands and a held sword.
	local character = UH.new("Model", {Name = "Voyager"})
	local root = UH.new("Part", {Name = "HumanoidRootPart", Position = Vector3.new(0, 3, 0), CFrame = CFrame.new(0, 3, 0), Size = Vector3.new(2, 2, 1)})
	root.Parent = character
	character.PrimaryPart = root
	for _, n in ipairs({"RightHand", "LeftHand"}) do UH.new("Part", {Name = n, Position = Vector3.new(1, 3, 0), CFrame = CFrame.new(1, 3, 0), Size = Vector3.new(1, 1, 1)}).Parent = character end
	local heldModel = UH.new("Model", {Name = "HeldItem"})
	UH.new("Part", {Name = "Blade", Size = Vector3.new(0.3, 4, 0.2), CFrame = CFrame.new(1, 4, 0)}).Parent = heldModel
	heldModel.Parent = character
	local humanoid = UH.new("Humanoid", {MaxHealth = 100, Health = 100})
	humanoid.Parent = character
	player.Character = character
	local camera = UH.new("Camera", {CFrame = CFrame.new(0, 10, 20)})
	local space = UH.new("Workspace", {CurrentCamera = camera})
	camera.Parent = space
	space.Raycast = function() return nil end
	local monsters = opts.monsters or {}
	local services = {
		Workspace = space,
		CollectionService = {GetTagged = function() return monsters end, HasTag = function() return false end},
	}
	local env = {
		Instance = {new = function(class)
			made.n += 1
			local o = UH.new(class)
			if class == "ParticleEmitter" then o.Emit = function(_, n) made.emitted += n end end
			return o
		end},
		os = {clock = function() return clock.now end, time = os.time},
		NumberSequenceKeypoint = roblox.NumberSequenceKeypoint,
	}
	local r = UH.runClient("combatvfx.client.lua", Vector2.new(1366, 768), player, replicated, {touch = opts.touch, services = services,
		globals = env, modules = {AetherCombatVfx = CV}})
	assert(r.ok, tostring(r.problem))
	local api = player:FindFirstChild("IsleCombatVfxApi")
	local V = api.OnInvoke("state")
	V.serverNow = function() return clock.server end
	local fx = replicated:FindFirstChild("IsleCombatFx")
	local cue = replicated:FindFirstChild("IsleCombatCueLocal")
	return {V = V, fx = fx, cue = cue, clock = clock, made = made, player = player, character = character, space = space, run = r,
		advance = function(dt, frames)
			frames = frames or 1
			for _ = 1, frames do
				clock.now += dt
				clock.server += dt
				V.safeStep()
				assert(not V.failed or V.expectFail, "the VFX layer failed: " .. tostring(V.problem))
				V.cameraStep()
			end
		end}
end
local P = boot()
local V = P.V
ok(V ~= nil and V.b ~= nil, "client booted with a budget")
eq(V.key, "High", "desktop on High")
eq(P.player:GetAttribute("IsleCombatVfx"), true, "the layer announces itself")
ok(P.cue ~= nil, "the cue channel exists")
local bootMade = P.made.n
ok(bootMade > 0, "pools built at boot (" .. bootMade .. " instances)")
-- Every event kind once per variant.
local function fireAll(round, T)
	T = T or P
	for _, id in ipairs(Data.SpellOrder) do
		local spell = Data.Spells[id]
		if spell.kind == "damage" or spell.kind == "snare" then
			T.fx.OnClientEvent:Fire("projectile", {from = Vector3.new(0, 4, 0), to = Vector3.new(12, 4, 0), style = "magic", spell = id, attacker = 1})
		end
		T.cue:Fire("cast", id, "AetherheartStaff")
	end
	T.fx.OnClientEvent:Fire("projectile", {from = Vector3.new(0, 4, 0), to = Vector3.new(20, 4, 0), style = "ranged", color = "FFB347", attacker = 1})
	for rig in pairs(CV.RIG_MATERIAL) do
		local model = UH.new("Model", {Name = rig})
		model:SetAttribute("CreatureRig", rig)
		T.fx.OnClientEvent:Fire("hit", {model = model, position = Vector3.new(4, 3, 0), amount = 10, attacker = 1, style = "melee", crit = (round % 2 == 0)})
	end
	for class in pairs(CV.WEAPONS) do
		local id
		for itemId, def in pairs(Data.Items) do if def.kind == "weapon" and H.classOf(def) == class then id = itemId break end end
		T.cue:Fire("swing", if class == "staff" or class == "wand" then "magic" else "melee", id)
	end
	T.fx.OnClientEvent:Fire("snare", {position = Vector3.new(5, 3, 0), duration = 5, attacker = 1})
	T.fx.OnClientEvent:Fire("heal", {spell = "Mend"})
	T.fx.OnClientEvent:Fire("teleport", {spell = "Hubward"})
	T.fx.OnClientEvent:Fire("death", {position = Vector3.new(6, 3, 0), color = "6BBF59", boss = round % 2 == 0, scale = 1})
	T.fx.OnClientEvent:Fire("hurt", {amount = 30})
end
for round = 1, 3 do
	fireAll(round)
	P.advance(0.05, 40)
end
local warmMade = P.made.n
ok(P.made.emitted > 0, "bursts emitted particles (" .. P.made.emitted .. ")")
for round = 4, 12 do
	fireAll(round)
	P.advance(0.05, 40)
	ok(V.live.bolts <= V.b.bolts and V.live.decals <= V.b.decals and V.live.trails <= V.b.trails, "round " .. round .. " live counts inside the budget")
	ok(#V.active <= V.records.size, "round " .. round .. " records inside the pool")
end
eq(P.made.n, warmMade, "nine more rounds of every event made no new instances")
eq(warmMade, bootMade, "events never made instances at all (everything pooled at boot)")
P.advance(0.1, 60)
eq(#V.active, 0, "every effect finished and returned")
eq(V.hosts.live, 0, "every host back in the pool")
eq(V.decals.live, 0, "every decal back in the pool")
eq(V.trails.live, 0, "every trail back in the pool")
-- Telegraphs: every shape, fill to the impact, resolve, release.
local function tele(kind, extra)
	local payload = {center = Vector3.new(0, 0, 0), kind = kind, windup = 2.2, name = "Test " .. kind, boss = "Nobody", radius = 9,
		ux = 0, uz = -1, width = 6, length = 40}
	for k, v in pairs(extra or {}) do payload[k] = v end
	P.fx.OnClientEvent:Fire("telegraph", payload)
	return V.tele[#V.tele]
end
for _, name in ipairs(CV.SHAPE_ORDER) do
	if name ~= "tiles" then
		local server = CV.SHAPES[name].server
		local rec = tele(server)
		ok(rec ~= nil and rec.shape == name, name .. " telegraph drawn")
		eq(rec.at, P.clock.server + 2.2, name .. " resolves at the server window")
		ok(#rec.decals >= 1, name .. " has decals")
		eq(#rec.decals, if name == "cross" then 2 else 1, name .. " decal count")
		P.advance(1.1, 1)
		local d = rec.decals[1]
		if name == "circle" or name == "ring" then
			near(d.fill.Size.X.Scale, 0.5, 0.01, name .. " half filled half way")
		elseif name == "line" or name == "beam" or name == "half" then
			near(d.fill.Size.Y.Scale, 0.5, 0.01, name .. " half filled half way")
		elseif name == "safe" then
			ok(d.fill.Size.X.Scale < 1 and d.fill.Size.X.Scale > rec.frac, "safe: the danger is closing in")
		elseif name == "cone" then
			ok(d.spokes[1].Visible and d.spokes[1].Size.Y.Scale > 0, "cone rays grow")
		end
		P.advance(1.1, 1)
		if name == "circle" or name == "ring" then near(d.fill.Size.X.Scale, 1, 1e-6, name .. " full at the impact") end
		-- The strike event resolves it.
		P.fx.OnClientEvent:Fire("bossStrike", {center = Vector3.new(0, 0, 0), kind = server, radius = 9, hits = 0})
		ok(rec.resolved ~= nil, name .. " resolved by the strike")
		P.advance(0.1, 10)
		ok(table.find(V.tele, rec) == nil, name .. " released after the linger")
	end
end
eq(V.teleDecals.live, 0, "warning decals back in the pool")
-- A lost strike event: the decal resolves on its own just after the window.
do
	local rec = tele("disc")
	P.advance(0.1, 25)
	ok(rec.resolved ~= nil, "a warning resolves on time without a strike event")
	P.advance(0.1, 10)
end
-- Lattice tiles: a Tile_ part turning Neon gets a cell decal; going dark at the strike flashes it.
local function arena(name, origin, n)
	local folder = UH.new("Model", {Name = name})
	local tiles = {}
	for i = 1, n do
		local tile = UH.new("Part", {Name = "Tile_" .. i, Size = Vector3.new(6, 1, 6),
			Position = origin + Vector3.new(((i - 1) % 5) * 6, -0.5, ((i - 1) // 5) * 6), Material = roblox.Enum.Material.Slate})
		tile.Parent = folder
		tiles[i] = tile
	end
	folder.Parent = P.space
	for _, tile in ipairs(tiles) do P.space.DescendantAdded:Fire(tile) end
	return folder, tiles
end
do
	local _, tiles = arena("LairA", Vector3.new(-12, 0, -12), 25)
	local tile = tiles[7]
	tile.Material = roblox.Enum.Material.Neon
	local rec = V.tileParts[tile]
	ok(rec ~= nil and rec.shape == "tiles", "a charged tile gets a warning cell")
	eq(rec.pool.size, 25, "H3: the arena's tile pool is sized to its 25 tiles")
	ok(rec.decals[1].base.BackgroundTransparency <= 0.35, "M6: the cell decal is opaque enough")
	P.advance(2.6, 1)
	tile.Material = roblox.Enum.Material.Slate
	ok(rec.resolved ~= nil and not rec.cancelled, "the cell flashes when the tile goes dark at the strike")
	-- QC M7: a tile going dark before its strike (the lair ended) only fades.
	local early = tiles[8]
	early.Material = roblox.Enum.Material.Neon
	local erec = V.tileParts[early]
	P.advance(0.3, 1)
	early.Material = roblox.Enum.Material.Slate
	ok(erec.cancelled == true and erec.flash.white == 0, "M7: restoreTiles before the strike fades without a flash")
	P.advance(0.1, 10)
	eq(rec.pool.live, 0, "tile cells back in the pool")
end
-- §48 sync: a boss's TelegraphAt near the guess re-times the decal.
do
	local boss = UH.new("Model", {Name = "Boss"})
	local bossRoot = UH.new("Part", {Name = "Root", Position = Vector3.new(4, 3, 0)})
	bossRoot.Parent = boss
	boss.PrimaryPart = bossRoot
	boss:SetAttribute("TelegraphWindup", 2.2)
	local Q = boot({monsters = {boss}})
	Q.V.serverNow = function() return Q.clock.server end
	boss:SetAttribute("TelegraphAt", Q.clock.server + 2.2 + 0.3)
	Q.fx.OnClientEvent:Fire("telegraph", {center = Vector3.zero, kind = "disc", windup = 2.2, name = "Sync", radius = 6})
	local rec = Q.V.tele[1]
	eq(rec.at, boss:GetAttribute("TelegraphAt"), "the decal uses the server's TelegraphAt")
	boss:SetAttribute("TelegraphAt", Q.clock.server + 9)
	Q.fx.OnClientEvent:Fire("telegraph", {center = Vector3.zero, kind = "disc", windup = 2.2, name = "Far", radius = 6})
	eq(Q.V.tele[2].at, Q.clock.server + 2.2, "a far-off TelegraphAt is ignored")
end
-- Signatures: a Warden's signature draws lethal, its strike plays the motif.
do
	local entry = index.byBoss.Ossric
	local hostsBefore = V.hosts.live
	local rec = tele(entry.kind, {boss = "Ossric", name = entry.name})
	eq(rec.tone, "safe", "Pyre Collapse is a safe zone (shelter stays blue)")
	ok(rec.sig ~= nil and rec.sig.boss == "Ossric" and rec.sig.attack == entry.attack and rec.sig.motif == "pillars", "the signature is recognised")
	ok(V.hosts.live > hostsBefore, "the signature intro plays")
	local corvin = index.byBoss.Corvin
	local beam = tele(corvin.kind, {boss = "Corvin", name = corvin.name})
	eq(beam.tone, "lethal", "Gloam Volley draws in the lethal tone")
	local plain = tele("disc", {boss = "Corvin", name = "Arrow Rain"})
	eq(plain.tone, "danger", "an ordinary attack stays danger")
	P.advance(0.1, 40)
end
-- Flashing: on -> white flash; a second strike inside FLASH_GAP is calm; off -> always calm.
do
	local a = tele("disc", {center = Vector3.new(30, 0, 0)})
	local b = tele("disc", {center = Vector3.new(-30, 0, 0)})
	P.fx.OnClientEvent:Fire("bossStrike", {center = Vector3.new(30, 0, 0), kind = "disc"})
	P.fx.OnClientEvent:Fire("bossStrike", {center = Vector3.new(-30, 0, 0), kind = "disc"})
	ok(a.flash.white > 0, "flashing on: the first strike flashes")
	eq(b.flash.white, 0, "a second flash inside the gap is calm")
	P.advance(0.1, 10)
	P.player:SetAttribute("IsleSettingFlashing", false)
	eq(V.flashing, false, "Settings › Flashing effects off is read live")
	local c = tele("disc")
	P.advance(0.5, 1)
	P.fx.OnClientEvent:Fire("bossStrike", {center = Vector3.zero, kind = "disc"})
	eq(c.flash.white, 0, "flashing off: no white")
	eq(c.flash.light, 0, "flashing off: no light")
	P.advance(0.1, 10)
	P.player:SetAttribute("IsleSettingFlashing", true)
end
-- Shake: your hit shakes; reduced motion never does.
do
	local model = UH.new("Model", {Name = "golem"})
	model:SetAttribute("CreatureRig", "golem")
	local before0 = V.shakeUntil
	P.fx.OnClientEvent:Fire("hit", {model = model, position = Vector3.new(4, 3, 0), amount = 10, attacker = 1, style = "melee", crit = true})
	eq(V.shakeUntil, before0, "L2: your own hit adds no second shake (animate.client.lua owns the swing kick)")
	P.fx.OnClientEvent:Fire("hurt", {amount = 30})
	ok(V.shakeUntil > P.clock.now, "being hurt shakes the camera")
	P.advance(0.1, 5)
	P.player:SetAttribute("IsleSettingReducedMotion", true)
	eq(V.reduced, true, "reduced motion read live")
	eq(V.flashing, false, "reduced motion turns flashing off")
	local before = V.shakeUntil
	P.fx.OnClientEvent:Fire("hit", {model = model, position = Vector3.new(4, 3, 0), amount = 10, attacker = 1, style = "melee", crit = true})
	P.fx.OnClientEvent:Fire("hurt", {amount = 90})
	eq(V.shakeUntil, before, "no shake under reduced motion")
	local cam = P.space.CurrentCamera
	local cf = cam.CFrame
	V.shakeUntil = P.clock.now + 1
	V.cameraStep()
	eq(cam.CFrame, cf, "the camera step never moves the camera under reduced motion")
	local rec = tele("ring")
	P.advance(0.3, 1)
	eq(rec.decals[1].rings[2].frame.Size.X.Scale, 0, "no ripples under reduced motion")
	P.advance(0.1, 40)
	P.player:SetAttribute("IsleSettingReducedMotion", false)
end
-- Other players: their bolt draws at low fidelity (no light); far ones are culled.
do
	local hostsBefore = V.hosts.live
	P.fx.OnClientEvent:Fire("projectile", {from = Vector3.new(0, 4, 10), to = Vector3.new(10, 4, 10), style = "magic", spell = "EmberLance", attacker = 77})
	local bolt
	for _, r in ipairs(V.active) do if r.kind == 1 then bolt = r end end
	ok(bolt ~= nil and bolt.fidelity == "low", "another player's bolt is low fidelity on High")
	eq(bolt.host.light.Enabled, false, "low fidelity: no light")
	local count = #V.active
	P.fx.OnClientEvent:Fire("projectile", {from = Vector3.new(0, 4, 900), to = Vector3.new(10, 4, 900), style = "magic", spell = "EmberLance", attacker = 77})
	eq(#V.active, count, "a far-off player's bolt is culled")
	ok(V.hosts.live >= hostsBefore, "hosts in use")
	P.advance(0.1, 40)
	-- Your duel foe's effects are full.
	P.player:SetAttribute("DuelLive", true)
	P.player:SetAttribute("DuelFoe", 77)
	P.fx.OnClientEvent:Fire("projectile", {from = Vector3.new(0, 4, 10), to = Vector3.new(10, 4, 10), style = "magic", spell = "EmberLance", attacker = 77})
	local foeBolt
	for _, r in ipairs(V.active) do if r.kind == 1 then foeBolt = r end end
	eq(foeBolt.fidelity, "full", "the duel foe's bolt is full fidelity")
	P.advance(0.1, 40)
	P.player:SetAttribute("DuelLive", false)
end
-- Tier switch: Performance rebuilds smaller pools; a phone boots on Lite.
do
	P.player:SetAttribute("IsleSettingGraphics", "Performance")
	eq(V.key, "Performance", "Settings › Graphics switches the budget")
	eq(V.hosts.size, CV.Budgets.Performance.effects, "hosts resized for Performance")
	for round = 1, 3 do fireAll(round); P.advance(0.05, 20) end
	ok(V.live.bolts <= CV.Budgets.Performance.bolts and V.live.decals <= CV.Budgets.Performance.decals, "Performance caps hold under load")
	local phone = boot({touch = true})
	eq(phone.V.key, "Lite", "a phone boots on the Lite budget")
	eq(phone.V.hosts.size, CV.Budgets.Lite.effects, "Lite host pool")
	eq(phone.V.trails.size, CV.Budgets.Lite.trails, "Lite trail pool")
	for round = 1, 4 do
		for _ = 1, 3 do
			phone.fx.OnClientEvent:Fire("telegraph", {center = Vector3.new(round, 0, 0), kind = "disc", windup = 2.2, name = "Phone", radius = 7})
		end
		phone.advance(0.05, 4)
	end
	ok(#phone.V.tele >= CV.TELEGRAPH_PEAK, "a phone still draws a peak fight's warnings (" .. #phone.V.tele .. ")")
end
-- Rune motes: the runes paying a cast colour its release.
do
	local Q = boot()
	Q.V.acceptSnapshot({depth = {combat = {supplies = {EmberRune = 40, SparkRune = 40}, weapon = "MeadowWand"}}})
	local colors = Q.V.runeColors("EmberDart", "MeadowWand")
	ok(colors ~= nil and #colors == 2, "Ember Dart paid by an Ember and a Spark rune: two rune colours")
	local staffColors = Q.V.runeColors("EmberDart", "GlimmerbarkStaff")
	ok(staffColors ~= nil and #staffColors == 1, "an Ember staff pays the element: only the Spark rune shows")
end
print("Part I (client headless): " .. (checks - part) .. " checks.")


------------------------------------------------------------------------------
-- Part J: §62 QC fix round (one behavioural regression per finding)
------------------------------------------------------------------------------
part = checks
local swordId
for id, def in pairs(Data.Items) do if def.kind == "weapon" and H.classOf(def) == "sword" then swordId = id break end end
local function liveOf(Q, kind)
	for _, r in ipairs(Q.V.active) do if r.kind == kind then return r end end
	return nil
end
local function countLights(Q)
	local n = 0
	for _, o in ipairs(Q.V.folder:GetDescendants()) do if o.ClassName == "PointLight" and o.Enabled then n += 1 end end
	return n
end
-- H1: trails stay on pooled home parts; a weapon destroyed mid-swing is safe.
do
	local Q = boot()
	local held = Q.character:FindFirstChild("HeldItem")
	local blade = held:FindFirstChild("Blade")
	local before = #held:GetDescendants()
	Q.cue:Fire("swing", "melee", swordId)
	Q.advance(0.05, 2)
	local r = liveOf(Q, 6)
	ok(r ~= nil and r.trail.trail.Enabled, "H1: the swing trail is live")
	eq(#held:GetDescendants(), before, "H1: nothing pooled is ever parented into the replicated HeldItem")
	eq(r.trail.trail.Parent, r.trail.home, "H1: the trail stays on its home part")
	eq(r.trail.home.CFrame, blade.CFrame, "H1: the home part copies the blade's CFrame")
	blade.CFrame = CFrame.new(5, 6, 7)
	Q.advance(0.01, 1)
	eq(r.trail.home.CFrame, blade.CFrame, "H1: and follows it every frame")
	Q.advance(0.1, 10)
	Q.cue:Fire("swing", "melee", swordId)
	Q.advance(0.05, 2)
	ok(liveOf(Q, 6) ~= nil, "H1: second swing live")
	held:Destroy() -- the server rebuilds the HeldItem mid-swing (Parent-locked from here on)
	Q.advance(0.016, 3)
	ok(not Q.V.failed, "H1: a weapon destroyed mid-swing raises nothing")
	eq(Q.V.live.trails, 0, "H1: the trail ended with its blade")
	eq(Q.V.trails.live, 0, "H1: the trail is back in its pool")
	eq(Q.player:GetAttribute("IsleCombatVfx"), true, "H1: the layer stays up")
end
-- H2: errors turn the layer off at once; combat.client then draws the legacy warnings.
do
	local Q = boot()
	eq(Q.player:GetAttribute("IsleCombatVfx"), true, "H2: the layer announces itself after wiring")
	Q.V.expectFail = true
	Q.V.hitSparks = function() error("boom") end
	local model = UH.new("Model", {Name = "boar"})
	Q.fx.OnClientEvent:Fire("hit", {model = model, position = Vector3.new(4, 3, 0), amount = 10, attacker = 1, style = "melee"})
	ok(Q.V.failed == true, "H2: an event error is caught")
	eq(Q.player:GetAttribute("IsleCombatVfx"), false, "H2: the attribute goes false at once")
	Q.fx.OnClientEvent:Fire("telegraph", {center = Vector3.zero, kind = "disc", windup = 2, name = "After", radius = 6})
	eq(#Q.V.tele, 0, "H2: a failed layer draws nothing more")
	Q.advance(0.1, 3)
	ok(true, "H2: a failed layer's step is a no-op")
	local R = boot()
	R.V.expectFail = true
	table.insert(R.V.active, {kind = 1, t0 = R.clock.now, life = 1, host = nil, from = Vector3.zero, to = Vector3.one, wobble = 0, flicker = 0, light = 0})
	R.advance(0.016, 2)
	ok(R.V.failed == true and R.player:GetAttribute("IsleCombatVfx") == false, "H2: a step error turns the layer off")
	-- A load that dies before the wiring never announces the layer.
	local replicated = UH.new("ReplicatedStorage") -- no IsleCombatFx remote
	local player = UH.new("Player", {Name = "Late", UserId = 2})
	UH.new("PlayerGui").Parent = player
	local cam = UH.new("Camera", {CFrame = CFrame.new(0, 10, 20)})
	local space = UH.new("Workspace", {CurrentCamera = cam})
	cam.Parent = space
	local run = UH.runClient("combatvfx.client.lua", Vector2.new(1366, 768), player, replicated, {services = {Workspace = space}, modules = {AetherCombatVfx = CV},
		globals = {NumberSequenceKeypoint = roblox.NumberSequenceKeypoint}})
	ok(not run.ok, "H2: (the load really died)")
	ok(player:GetAttribute("IsleCombatVfx") ~= true, "H2: no IsleCombatVfx before the wiring is done")
end
-- combat.client.lua: unclaimed warnings get the legacy part; claimed ones do not.
local function bootCombat(flag)
	local replicated = UH.new("ReplicatedStorage")
	UH.new("RemoteEvent", {Name = "IsleCombatFx"}).Parent = replicated
	UH.new("RemoteEvent", {Name = "IsleCombat"}).Parent = replicated
	local player = UH.new("Player", {Name = "Voyager", UserId = 1})
	UH.new("PlayerGui").Parent = player
	player:SetAttribute("IsleCombatVfx", flag)
	local cam = UH.new("Camera", {CFrame = CFrame.new(0, 10, 20), ViewportSize = Vector2.new(1366, 768)})
	local space = UH.new("Workspace", {CurrentCamera = cam})
	cam.Parent = space
	local delays = {}
	local run = UH.runClient("combat.client.lua", Vector2.new(1366, 768), player, replicated, {delays = delays, services = {Workspace = space},
		modules = {AetherCombatVfx = CV}})
	assert(run.ok, tostring(run.problem))
	local C = {fx = replicated:FindFirstChild("IsleCombatFx"), WBH = player:FindFirstChild("IsleCombatApi").OnInvoke("worldBoss"), delays = delays,
		player = player, camera = cam, ran = 0}
	function C.flush()
		while C.ran < #delays do
			C.ran += 1
			local d = delays[C.ran]
			if d.seconds <= CV.CLAIM_WAIT + 1e-9 then d.fn(table.unpack(d.args, 1, d.args.n)) end
		end
	end
	return C
end
do
	local C = bootCombat(true)
	local p1 = {center = Vector3.new(3, 0, 3), kind = "disc", windup = 2, name = "Unclaimed", radius = 6}
	C.fx.OnClientEvent:Fire("telegraph", p1)
	eq(C.WBH.legacyDrawn, 0, "H2/H3: the legacy part waits for the claim")
	C.flush()
	eq(C.WBH.legacyDrawn, 1, "H2/H3: an unclaimed warning gets the legacy part")
	local p2 = {center = Vector3.new(9, 0, 3), kind = "beam", windup = 2, name = "Claimed", ux = 0, uz = -1, width = 6, length = 40}
	CV.claim(CV.telegraphKey(p2), os.clock())
	C.fx.OnClientEvent:Fire("telegraph", p2)
	C.flush()
	eq(C.WBH.legacyDrawn, 1, "a claimed warning is never drawn twice")
	C.player:SetAttribute("IsleCombatVfx", false)
	C.fx.OnClientEvent:Fire("telegraph", {center = Vector3.new(20, 0, 3), kind = "safe", windup = 2, name = "Down", radius = 6})
	eq(C.WBH.legacyDrawn, 2, "H2: with the layer down the legacy part draws at once")
	-- QC L3: the legacy shelter is the §62 safe blue.
	eq(C.WBH.SAFE_FILL, CV.TONES.safe.fill, "L3: legacy safe fill = CV.TONES.safe.fill")
	local safePart
	for _, o in ipairs(C.camera:GetChildren()) do if o.Name == "BossTelegraph" and o.Shape == roblox.Enum.PartType.Cylinder then safePart = o end end
	ok(safePart ~= nil and safePart.Color:ToHex():upper() == CV.TONES.safe.fill, "L3: the legacy safe disc is drawn blue")
end
-- H3: >16 warnings: the pool never evicts a live warning; the rest go legacy.
do
	local Q = boot()
	local size = Q.V.teleDecals.size
	eq(size, 16, "H3: the High warning pool")
	local recs, keys = {}, {}
	for i = 1, 20 do
		local payload = {center = Vector3.new(i * 3, 0, 40), kind = "disc", windup = 3, name = "Overflow" .. i, radius = 5}
		Q.fx.OnClientEvent:Fire("telegraph", payload)
		keys[i] = CV.telegraphKey(payload)
		if i <= size then recs[i] = Q.V.tele[#Q.V.tele] end
	end
	eq(#Q.V.tele, size, "H3: 16 warnings drawn")
	local claimed = 0
	for i = 1, 20 do if CV.claimed(keys[i], Q.clock.now) then claimed += 1 end end
	eq(claimed, size, "H3: the four overflow warnings stay unclaimed (legacy draws them)")
	for _, rec in ipairs(recs) do ok(not rec.resolved and table.find(Q.V.tele, rec) ~= nil, "H3: no live warning was evicted") end
	-- A burst of cosmetics never takes a warning's decal either.
	for _ = 1, 5 do fireAll(1) end
	for _, rec in ipairs(recs) do ok(table.find(Q.V.tele, rec) ~= nil, "H3: cosmetics never evict warnings") end
	-- Cross needs two decals: a pool with one left hands it back whole.
	Q.V.teleDecals.release(recs[1].decals[1])
	table.remove(Q.V.tele, table.find(Q.V.tele, recs[1]))
	local crossKey = {center = Vector3.new(0, 0, 80), kind = "cross", windup = 2, name = "TooBig", ux = 0, uz = -1, width = 6, length = 40}
	Q.fx.OnClientEvent:Fire("telegraph", crossKey)
	ok(not CV.claimed(CV.telegraphKey(crossKey), Q.clock.now), "H3: a half-drawn cross is handed back and left to the legacy part")
	eq(Q.V.teleDecals.live, size - 1, "H3: the partial cross returned its decal")
	-- >25 tiles: two arenas of 25, all charged; a far arena is left to the server's Neon.
	local function lattice(name, origin, n)
		local folder = UH.new("Model", {Name = name})
		local tiles = {}
		for i = 1, n do
			local tile = UH.new("Part", {Name = "Tile_" .. i, Size = Vector3.new(6, 1, 6), Position = origin + Vector3.new(((i - 1) % 5) * 6, -0.5, ((i - 1) // 5) * 6),
				Material = roblox.Enum.Material.Slate})
			tile.Parent = folder
			tiles[i] = tile
		end
		folder.Parent = Q.space
		for _, tile in ipairs(tiles) do Q.space.DescendantAdded:Fire(tile) end
		return tiles
	end
	local all = {}
	for _, t in ipairs(lattice("A", Vector3.new(-40, 0, -10), 25)) do table.insert(all, t) end
	for _, t in ipairs(lattice("B", Vector3.new(10, 0, -10), 25)) do table.insert(all, t) end
	local far = lattice("Far", Vector3.new(5000, 0, 0), 25)
	for _, t in ipairs(all) do t.Material = roblox.Enum.Material.Neon end
	for _, t in ipairs(far) do t.Material = roblox.Enum.Material.Neon end
	local drawn = 0
	for _, t in ipairs(all) do if Q.V.tileParts[t] then drawn += 1 end end
	eq(drawn, 50, "H3: 50 charged tiles across two arenas all drawn")
	local farDrawn = 0
	for _, t in ipairs(far) do if Q.V.tileParts[t] then farDrawn += 1 end end
	eq(farDrawn, 0, "H3: tiles beyond the cull are left to the server's Neon")
end
-- M1: a tier change mid-fight waits for the warnings; a rebuild re-reads charged tiles.
do
	local Q = boot()
	local rec = (function()
		Q.fx.OnClientEvent:Fire("telegraph", {center = Vector3.zero, kind = "disc", windup = 2, name = "Mid", radius = 6})
		return Q.V.tele[1]
	end)()
	Q.player:SetAttribute("IsleSettingGraphics", "Performance")
	eq(Q.V.key, "High", "M1: no rebuild while a warning is live")
	eq(Q.V.pendingKey, "Performance", "M1: the switch is pending")
	ok(table.find(Q.V.tele, rec) ~= nil and rec.decals[1].gui.Enabled, "M1: the warning keeps drawing")
	Q.advance(0.1, 30)
	eq(Q.V.key, "Performance", "M1: the switch lands once no warning is live")
	local tile = UH.new("Part", {Name = "Tile_1", Size = Vector3.new(6, 1, 6), Position = Vector3.new(0, -0.5, 0), Material = roblox.Enum.Material.Slate})
	local folder = UH.new("Model", {Name = "Arena"})
	tile.Parent = folder
	folder.Parent = Q.space
	Q.space.DescendantAdded:Fire(tile)
	tile.Material = roblox.Enum.Material.Neon
	local old = Q.V.tileParts[tile]
	ok(old ~= nil, "M1: a charged tile drawn")
	Q.V.applyTier("Lite")
	local again = Q.V.tileParts[tile]
	ok(again ~= nil and again ~= old and again.decals[1].gui.Enabled, "M1: the rebuild re-draws the still-charged tile")
	Q.cue:Fire("swing", "melee", swordId)
	Q.advance(0.05, 2)
	Q.V.applyTier("High")
	eq(Q.V.live.trails, 0, "M1: trails are detached before a rebuild")
end
-- M2: hosts come back exactly as built (release and eviction).
do
	local Q = boot()
	local entry = index.byBoss.Corvin
	Q.fx.OnClientEvent:Fire("telegraph", {center = Vector3.zero, kind = entry.kind, windup = 2, name = entry.name, boss = "Corvin", ux = 0, uz = -1, width = 6, length = 40})
	Q.fx.OnClientEvent:Fire("projectile", {from = Vector3.new(0, 4, 0), to = Vector3.new(10, 4, 0), style = "magic", spell = "StoneLance", attacker = 1})
	for _ = 1, 4 do fireAll(2) end -- more than the pool: evictions happen
	Q.advance(0.1, 60)
	eq(#Q.V.active, 0, "M2: drained")
	local bad = 0
	for _, h in ipairs(Q.V.hosts.free) do
		if h.part.Shape ~= roblox.Enum.PartType.Ball or h.part.Size ~= Vector3.new(1, 1, 1) or h.bits.Shape ~= roblox.Enum.ParticleEmitterShape.Box
			or h.bits.Rate ~= 0 or h.bits.Enabled or h.puff.Rate ~= 0 or h.light.Enabled or h.trail.Enabled then
			bad += 1
		end
	end
	eq(bad, 0, "M2: every host reset (shape, size, emitter shape / rate / enabled, light, trail)")
	eq(#Q.V.hosts.free, Q.V.hosts.size, "M2: every host free")
end
-- M3: lights never exceed the tier's cap (phone Lite: 1).
do
	local Q = boot({touch = true})
	local cap = Q.V.b.lights
	eq(cap, 1, "M3: Lite allows one light")
	local worst = 0
	for _ = 1, 6 do
		for _, id in ipairs({"EmberCascade", "TideLance", "GaleDart"}) do
			Q.fx.OnClientEvent:Fire("projectile", {from = Vector3.new(0, 4, 0), to = Vector3.new(10, 4, 0), style = "magic", spell = id, attacker = 1})
			Q.cue:Fire("cast", id, "AetherheartStaff")
			worst = math.max(worst, countLights(Q), Q.V.live.lights)
		end
		Q.fx.OnClientEvent:Fire("teleport", {})
		Q.advance(0.05, 3)
		worst = math.max(worst, countLights(Q), Q.V.live.lights)
	end
	ok(worst <= cap, "M3: at most " .. cap .. " light(s) live (saw " .. worst .. ")")
	ok(worst >= 1, "M3: (lights were requested and one was granted)")
	Q.advance(0.1, 40)
	eq(Q.V.live.lights, 0, "M3: the light counter drains")
end
-- M4: Flashing effects off -> a steady rim and no bolt core flicker.
do
	eq(CV.urgency(0.9, 0.1, false, false), CV.urgency(0.9, 0.37, false, false), "M4: urgency steady with flashing off")
	ok(CV.urgency(0.9, 0.1, false, true) ~= CV.urgency(0.9, 0.17, false, true), "M4: (it pulses with flashing on)")
	local Q = boot({attrs = {IsleSettingFlashing = false}})
	Q.fx.OnClientEvent:Fire("projectile", {from = Vector3.new(0, 4, 0), to = Vector3.new(60, 4, 0), style = "magic", spell = "EmberLance", attacker = 1})
	local bolt = liveOf(Q, 1)
	eq(bolt.flicker, 0, "M4: no core flicker with flashing off")
	local t1 = bolt.host.part.Transparency
	Q.advance(0.03, 1)
	eq(bolt.host.part.Transparency, t1, "M4: the bolt core holds steady")
	Q.fx.OnClientEvent:Fire("telegraph", {center = Vector3.zero, kind = "disc", windup = 3, name = "Steady", radius = 6})
	local rec = Q.V.tele[1]
	Q.advance(0.05, 1)
	local rim = rec.decals[1].rim.Transparency
	Q.advance(0.13, 1)
	eq(rec.decals[1].rim.Transparency, rim, "M4: the warning rim does not blink")
end
-- M7 + L1: a boss that dies / despawns / drops its warning fades it quietly.
do
	local function bossModel(id, pos)
		local m = UH.new("Model", {Name = id})
		local root = UH.new("Part", {Name = "Root", Position = pos})
		root.Parent = m
		m.PrimaryPart = root
		m:SetAttribute("MonsterId", id)
		m:SetAttribute("TelegraphWindup", 3)
		return m
	end
	local ossric = bossModel("Ossric", Vector3.new(0, 3, 0))
	local other = bossModel("Other", Vector3.new(5, 3, 0))
	local far = bossModel("Far", Vector3.new(900, 3, 0))
	local Q = boot({monsters = {ossric, other, far}})
	-- L1: the payload's own boss wins over a closer-timed neighbour; a far boss never re-times.
	ossric:SetAttribute("TelegraphAt", Q.clock.server + 3 + 0.4)
	other:SetAttribute("TelegraphAt", Q.clock.server + 3 + 0.05)
	far:SetAttribute("TelegraphAt", Q.clock.server + 3)
	local entry = index.byBoss.Ossric
	Q.fx.OnClientEvent:Fire("telegraph", {center = Vector3.zero, kind = entry.kind, windup = 3, name = entry.name, boss = "Ossric", radius = 9})
	local rec = Q.V.tele[1]
	eq(rec.bossModel, ossric, "L1: re-timed by its own boss (MonsterId)")
	eq(rec.at, ossric:GetAttribute("TelegraphAt"), "L1: at = Ossric's TelegraphAt")
	local at2 = Q.V.resolveTime(3, Q.clock.server, nil, Vector3.new(900, 0, 400))
	eq(at2, Q.clock.server + 3, "L1: a boss beyond SYNC_RANGE never re-times a warning")
	-- M7: Ossric dies -> fade, no flash, no shake, no signature strike.
	Q.advance(0.5, 1)
	local hostsBefore, shakeBefore = Q.V.hosts.live, Q.V.shakeUntil
	ossric:SetAttribute("Dead", true)
	Q.advance(0.016, 1)
	ok(rec.cancelled == true, "M7: a dead boss's warning is cancelled")
	eq(rec.flash.white, 0, "M7: no strike flash")
	eq(Q.V.shakeUntil, shakeBefore, "M7: no shake")
	ok(Q.V.hosts.live <= hostsBefore, "M7: no signature strike plays")
	-- A boss model removed (despawn) and a cleared TelegraphAt do the same.
	other:SetAttribute("TelegraphAt", Q.clock.server + 3)
	Q.fx.OnClientEvent:Fire("telegraph", {center = Vector3.new(5, 0, 0), kind = "disc", windup = 3, name = "Gone", boss = "Other", radius = 6})
	local gone = Q.V.tele[#Q.V.tele]
	eq(gone.bossModel, other, "M7: bound to its boss")
	other:SetAttribute("TelegraphAt", nil)
	Q.advance(0.016, 1)
	ok(gone.cancelled == true, "M7: a cleared TelegraphAt fades the warning")
	-- A world boss's death event (no model bound) fades the warnings around it.
	local R = boot()
	R.fx.OnClientEvent:Fire("telegraph", {center = Vector3.new(10, 0, 10), kind = "ring", windup = 3, name = "Shard Nova", boss = "Aurelith", radius = 18})
	local nova = R.V.tele[1]
	R.fx.OnClientEvent:Fire("death", {position = Vector3.new(12, 3, 10), color = "F2D27A", boss = true})
	ok(nova.cancelled == true and nova.flash.white == 0, "M7: a boss death fades its unresolved warnings")
	R.advance(0.1, 10)
	eq(#R.V.tele, 0, "M7: and releases them")
end
-- L2: the shared reduced-motion rule (the device setting too, through the theme).
do
	local gs = UH.new("GuiService", {ReducedMotionEnabled = true})
	local replicated = UH.new("ReplicatedStorage")
	UH.new("RemoteEvent", {Name = "IsleCombatFx"}).Parent = replicated
	local player = UH.new("Player", {Name = "Calm", UserId = 3})
	UH.new("PlayerGui").Parent = player
	local cam = UH.new("Camera", {CFrame = CFrame.new(0, 10, 20)})
	local space = UH.new("Workspace", {CurrentCamera = cam})
	cam.Parent = space
	local run = UH.runClient("combatvfx.client.lua", Vector2.new(1366, 768), player, replicated, {services = {Workspace = space, GuiService = gs},
		modules = {AetherCombatVfx = CV}, globals = {NumberSequenceKeypoint = roblox.NumberSequenceKeypoint}})
	assert(run.ok, tostring(run.problem))
	local QV = player:FindFirstChild("IsleCombatVfxApi").OnInvoke("state")
	eq(QV.reduced, true, "L2: the device's reduced-motion setting is honoured (Theme.reducedMotion)")
	eq(QV.flashing, false, "L2: and turns flashing off")
end
-- L4: one watcher per tile; a cell re-checks Neon when it ends.
do
	local Q = boot()
	local folder = UH.new("Model", {Name = "Arena"})
	local tile = UH.new("Part", {Name = "Tile_3", Size = Vector3.new(6, 1, 6), Position = Vector3.new(0, -0.5, 0), Material = roblox.Enum.Material.Slate})
	tile.Parent = folder
	folder.Parent = Q.space
	for _ = 1, 3 do Q.space.DescendantAdded:Fire(tile) end
	eq(#tile:GetPropertyChangedSignal("Material").handlers, 1, "L4: a tile seen three times is watched once")
	tile.Material = roblox.Enum.Material.Neon
	local first = Q.V.tileParts[tile]
	Q.V.resolve(first) -- resolved (a strike) while the server keeps the tile charged
	Q.V.tileParts[tile] = nil
	Q.advance(0.1, 6)
	local second = Q.V.tileParts[tile]
	ok(second ~= nil and second ~= first, "L4: a still-charged tile gets a fresh cell when the old one ends")
end
print("Part J (QC fix round): " .. (checks - part) .. " checks.")
print("Combat VFX: " .. checks .. " checks passed.")
print("SUITE-END verify-combatvfx.luau")
