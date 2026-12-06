-- Dumps the §62 combat VFX rules (shared/CombatVfx.lua) as JSON for
-- tools/render-combatvfx.py: schools, tones and patterns, shapes, cone rays,
-- decals, weapon looks per rarity (and crit), materials, splat accents,
-- signatures, budgets and colour-blind simulations.
--   lune run tools/dump-combatvfx.luau > build/combatvfx.json
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local serde = require("@lune/serde")
local function load(path) return luau.load(fs.readFile(path), {debugName = path})() end
local Data = load("shared/GameData.lua")
local CV = load("shared/CombatVfx.lua")
local out = {elements = {}, order = CV.ELEMENT_ORDER, tiers = CV.TIERS, tones = CV.TONES, shapes = CV.SHAPES, shapeOrder = CV.SHAPE_ORDER,
	patterns = {}, rotation = CV.PATTERN_ROTATION, coneRays = CV.coneRays(CV.TELEGRAPH.CONE_ANGLE), telegraph = CV.TELEGRAPH,
	decals = CV.DECALS, weapons = {}, materials = CV.MATERIALS, splat = CV.SPLAT, budgets = CV.Budgets, tierOrder = CV.TIER_ORDER,
	signatures = {}, cvd = {}, flash = {on = CV.impactFlash(true), off = CV.impactFlash(false)}, crit = CV.CRIT}
for _, id in ipairs(CV.ELEMENT_ORDER) do out.elements[id] = CV.ELEMENTS[id] end
for tone in pairs(CV.TONES) do out.patterns[tone] = CV.patternStops(tone) or {} end
local rarities = {"Common", "Uncommon", "Rare", "Epic", "Legendary", "Mythic"}
out.rarities = rarities
for class, w in pairs(CV.WEAPONS) do
	local looks = {}
	for _, r in ipairs(rarities) do looks[r] = CV.weaponLook(class, r, false, Data) end
	looks.crit = CV.weaponLook(class, "Epic", true, Data)
	out.weapons[class] = {spec = w, looks = looks}
end
local index = CV.signatureIndex(Data)
for boss, entry in pairs(index.byBoss) do out.signatures[boss] = entry end
for _, kind in ipairs({"protanopia", "deuteranopia", "tritanopia"}) do
	out.cvd[kind] = {}
	for tone, t in pairs(CV.TONES) do
		out.cvd[kind][tone] = {fill = CV.simulate(t.fill, kind), edge = CV.simulate(t.edge, kind), deep = CV.simulate(t.deep, kind)}
	end
end
print(serde.encode("json", out, false))
