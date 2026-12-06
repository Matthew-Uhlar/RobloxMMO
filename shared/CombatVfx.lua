-- Combat VFX rules (docs/DEPTH-CONTRACT.md §62). ReplicatedStorage.AetherCombatVfx.
-- Pure data and functions (no instances): combatvfx.client.lua renders them and
-- verify-combatvfx.luau proves them. Client-only visuals: nothing here changes
-- the server's combat, damage, cadence or remotes.
--
--   CV.ELEMENTS[id] / CV.ELEMENT_ORDER     spell schools: cast (hand glow + glyph
--                                          circle), projectile (core, trail, flicker)
--                                          and impact (burst, ring, ground decal)
--   CV.TIERS[Dart|Lance|Cascade]           spell tier scale, rings, catalyst accent
--   CV.spellProfile(id, Data)              every Data.Spells id -> element + tier
--   CV.runeProfile(id, Data)               every rune (altars, combinations) -> accent
--   CV.CAST[class]                         staff / wand / bow release timing (= the
--                                          §47 gesture's impact key) and glow ramp
--   CV.WEAPONS[class]                      swing trail per held class, weight, impact
--                                          times and hit-stops (mirror §47), shake
--   CV.weaponLook(class, rarity, crit, Data) trail colour / width (rarity tint, crit)
--   CV.MATERIALS / CV.materialOf(rig)      hit sparks: flesh / stone / metal / ethereal
--   CV.SHAPES / CV.shapeFor(kind)          telegraph decal per shape (circle, ring, safe,
--                                          cone, line, beam, cross, half, tiles)
--   CV.TONES                               danger colour language + colour-blind patterns
--   CV.fillAt / CV.urgency                 fill progress to the server's impact time
--   CV.impactFlash(flashing)               the strike flash (Settings › Flashing effects)
--   CV.SIGNATURES / CV.signatureFor        boss signature moments (Wardens, lair, raid,
--                                          world and story bosses)
--   CV.Budgets / CV.budget(tier, mobile)   concurrent-effect caps per §35 graphics tier
--   CV.fidelity(...)                       full / low / cull (local, duel foe, others)
--   CV.SPLAT                               damage number accents by type
--   CV.newPool(make, size)                 the fixed pool every effect comes from
local CV = {}
CV.VERSION = 1

------------------------------------------------------------------------------
-- Colour helpers (hex strings, like the rest of the shared data)
------------------------------------------------------------------------------
local function channels(hex)
	hex = tostring(hex or "FFFFFF")
	return (tonumber(hex:sub(1, 2), 16) or 255) / 255, (tonumber(hex:sub(3, 4), 16) or 255) / 255, (tonumber(hex:sub(5, 6), 16) or 255) / 255
end
CV.channels = channels
local function toHex(r, g, b)
	local function c(v) return math.clamp(math.floor(v * 255 + 0.5), 0, 255) end
	return string.format("%02X%02X%02X", c(r), c(g), c(b))
end
CV.toHex = toHex
function CV.mix(a, b, t)
	local ar, ag, ab = channels(a)
	local br, bg, bb = channels(b)
	return toHex(ar + (br - ar) * t, ag + (bg - ag) * t, ab + (bb - ab) * t)
end
-- Relative luminance (WCAG 2.x) of a hex colour.
function CV.luminance(hex)
	local function lin(v) return if v <= 0.03928 then v / 12.92 else ((v + 0.055) / 1.055) ^ 2.4 end
	local r, g, b = channels(hex)
	return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
end
function CV.contrast(a, b)
	local la, lb = CV.luminance(a), CV.luminance(b)
	if la < lb then la, lb = lb, la end
	return (la + 0.05) / (lb + 0.05)
end
-- Colour-vision-deficiency simulation (Machado et al. 2009, severity 1.0) on
-- linear RGB, so tests can prove the telegraph tones stay apart for
-- protanopia, deuteranopia and tritanopia.
CV.CVD = {
	protanopia = {{0.152286, 1.052583, -0.204868}, {0.114503, 0.786281, 0.099216}, {-0.003882, -0.048116, 1.051998}},
	deuteranopia = {{0.367322, 0.860646, -0.227968}, {0.280085, 0.672501, 0.047413}, {-0.011820, 0.042940, 0.968881}},
	tritanopia = {{1.255528, -0.076749, -0.178779}, {-0.078411, 0.930809, 0.147602}, {0.004733, 0.691367, 0.303900}},
}
function CV.simulate(hex, kind)
	local m = CV.CVD[kind]
	if not m then return hex end
	local function lin(v) return if v <= 0.04045 then v / 12.92 else ((v + 0.055) / 1.055) ^ 2.4 end
	local function gam(v) v = math.clamp(v, 0, 1); return if v <= 0.0031308 then v * 12.92 else 1.055 * v ^ (1 / 2.4) - 0.055 end
	local r, g, b = channels(hex)
	r, g, b = lin(r), lin(g), lin(b)
	return toHex(gam(m[1][1] * r + m[1][2] * g + m[1][3] * b), gam(m[2][1] * r + m[2][2] * g + m[2][3] * b), gam(m[3][1] * r + m[3][2] * g + m[3][3] * b))
end
-- Euclidean distance in sRGB (0..~1.73): "do two colours read as different".
function CV.distance(a, b)
	local ar, ag, ab = channels(a)
	local br, bg, bb = channels(b)
	return math.sqrt((ar - br) ^ 2 + (ag - bg) ^ 2 + (ab - bb) ^ 2)
end

------------------------------------------------------------------------------
-- Spell schools. Every damage / snare / heal / teleport spell and every rune
-- resolves to one of these (verify-combatvfx: no fallback to Arcane).
--   cast      hand: the casting hand's glow; glyph: the ground circle under
--             the caster (points = star points, spokes, rings), spin rad/s
--   bolt      shape (wisp | droplet | shard | fireball | seed | mote), size,
--             speed studs/s, flicker Hz (core brightness), wobble studs,
--             trail lifetime, sparks per second
--   impact    burst (gust | splash | debris | flare | roots | bloom | glint),
--             ring (expanding ground ring radius), decal (swirl | frost |
--             crack | scorch | vine | bloom | sigil), decalLife seconds
------------------------------------------------------------------------------
CV.ELEMENT_ORDER = {"Gale", "Tide", "Stone", "Ember", "Vita", "Bind", "Spark", "Void", "Torrent", "Astral", "Crown", "Arcane"}
CV.ELEMENTS = {
	Gale = {name = "Gale", core = "F2FDFF", glow = "9FE6FF", trail = "C9F2FF", deep = "2C6E8A",
		cast = {hand = "BFEFFF", glyph = {points = 6, spokes = 3, rings = 1}, spin = 2.4},
		bolt = {shape = "wisp", size = 0.7, speed = 115, flicker = 14, wobble = 0.35, trailLife = 0.24, sparks = 30},
		impact = {burst = "gust", ring = 4, decal = "swirl", decalLife = 1.6}},
	Tide = {name = "Tide", core = "E3F6FF", glow = "3F9BE0", trail = "6FC3FF", deep = "123E66",
		cast = {hand = "7FC8FF", glyph = {points = 8, spokes = 4, rings = 2}, spin = 1.2},
		bolt = {shape = "droplet", size = 0.8, speed = 95, flicker = 7, wobble = 0.15, trailLife = 0.3, sparks = 24},
		impact = {burst = "splash", ring = 4.5, decal = "frost", decalLife = 3.0}},
	Stone = {name = "Stone", core = "F2E2C4", glow = "C9A66B", trail = "A68B6D", deep = "4A3A2A",
		cast = {hand = "E0C08A", glyph = {points = 4, spokes = 4, rings = 2}, spin = 0.6},
		bolt = {shape = "shard", size = 0.9, speed = 80, flicker = 3, wobble = 0, trailLife = 0.18, sparks = 12},
		impact = {burst = "debris", ring = 3.5, decal = "crack", decalLife = 3.5}},
	Ember = {name = "Ember", core = "FFF4C8", glow = "FF7A3D", trail = "FF4A1C", deep = "6A1A08",
		cast = {hand = "FFB27A", glyph = {points = 5, spokes = 5, rings = 1}, spin = 3.0},
		bolt = {shape = "fireball", size = 0.85, speed = 100, flicker = 18, wobble = 0.1, trailLife = 0.28, sparks = 42},
		impact = {burst = "flare", ring = 4, decal = "scorch", decalLife = 4.0}},
	Vita = {name = "Vita", core = "F2FFE8", glow = "6BBF59", trail = "9BE38B", deep = "1E4A1A",
		cast = {hand = "B6F0A0", glyph = {points = 6, spokes = 6, rings = 2}, spin = 0.9},
		bolt = {shape = "mote", size = 0.5, speed = 0, flicker = 4, wobble = 0.2, trailLife = 0.2, sparks = 16},
		impact = {burst = "bloom", ring = 3, decal = "bloom", decalLife = 2.0}},
	Bind = {name = "Bind", core = "E8F7D6", glow = "5E8C4A", trail = "7BC96F", deep = "22361A",
		cast = {hand = "9BE38B", glyph = {points = 3, spokes = 6, rings = 2}, spin = 0.8},
		bolt = {shape = "seed", size = 0.6, speed = 85, flicker = 5, wobble = 0.25, trailLife = 0.22, sparks = 14},
		impact = {burst = "roots", ring = 3.5, decal = "vine", decalLife = 5.0}},
	Spark = {name = "Spark", core = "FFFBE0", glow = "FFE680", trail = "FFD84A", deep = "6A5410",
		cast = {hand = "FFF0A8", glyph = {points = 4, spokes = 8, rings = 1}, spin = 3.4},
		bolt = {shape = "mote", size = 0.45, speed = 140, flicker = 22, wobble = 0.05, trailLife = 0.12, sparks = 36},
		impact = {burst = "glint", ring = 2.5, decal = "sigil", decalLife = 1.2}},
	Void = {name = "Void", core = "E9DBFF", glow = "9B6BDB", trail = "6A3FB0", deep = "24103F",
		cast = {hand = "C3A2F0", glyph = {points = 7, spokes = 7, rings = 2}, spin = -1.6},
		bolt = {shape = "wisp", size = 0.8, speed = 90, flicker = 9, wobble = 0.3, trailLife = 0.3, sparks = 20},
		impact = {burst = "glint", ring = 4.5, decal = "sigil", decalLife = 2.4}},
	Torrent = {name = "Torrent", core = "FFE6F4", glow = "E86FB8", trail = "C24A94", deep = "4A1236",
		cast = {hand = "F4A6D6", glyph = {points = 9, spokes = 9, rings = 3}, spin = 2.0},
		bolt = {shape = "droplet", size = 0.9, speed = 105, flicker = 12, wobble = 0.2, trailLife = 0.32, sparks = 30},
		impact = {burst = "splash", ring = 5, decal = "sigil", decalLife = 2.6}},
	Astral = {name = "Astral", core = "FFFFFF", glow = "E6F0FF", trail = "B9CCFF", deep = "2A3550",
		cast = {hand = "E6F0FF", glyph = {points = 8, spokes = 8, rings = 3}, spin = 1.4},
		bolt = {shape = "mote", size = 0.55, speed = 120, flicker = 16, wobble = 0.1, trailLife = 0.2, sparks = 28},
		impact = {burst = "glint", ring = 3.5, decal = "sigil", decalLife = 1.8}},
	Crown = {name = "Crown", core = "FFF6DA", glow = "F9CC77", trail = "FFD86B", deep = "5A3E0A",
		cast = {hand = "FFE3A0", glyph = {points = 12, spokes = 6, rings = 3}, spin = 1.0},
		bolt = {shape = "mote", size = 0.6, speed = 0, flicker = 6, wobble = 0, trailLife = 0.2, sparks = 20},
		impact = {burst = "glint", ring = 6, decal = "sigil", decalLife = 1.4}},
	Arcane = {name = "Arcane", core = "F4F0FF", glow = "C9F2FF", trail = "C9F2FF", deep = "2C3A4A",
		cast = {hand = "D8E8FF", glyph = {points = 6, spokes = 6, rings = 1}, spin = 1.5},
		bolt = {shape = "mote", size = 0.7, speed = 100, flicker = 10, wobble = 0.1, trailLife = 0.22, sparks = 24},
		impact = {burst = "glint", ring = 3.5, decal = "sigil", decalLife = 1.5}},
}
CV.BOLT_SHAPES = {wisp = true, droplet = true, shard = true, fireball = true, seed = true, mote = true}
CV.BURSTS = {gust = true, splash = true, debris = true, flare = true, roots = true, bloom = true, glint = true}
-- Ground decals (pooled discs drawn on a SurfaceGui; they fade over decalLife).
CV.DECALS = {
	scorch = {color = "2A1408", rim = "FF7A3D", pattern = "char", alpha = 0.35},
	frost = {color = "DDF4FF", rim = "7FC8FF", pattern = "crystal", alpha = 0.45},
	vine = {color = "3F6E2E", rim = "9BE38B", pattern = "tendril", alpha = 0.35},
	crack = {color = "3A2E22", rim = "C9A66B", pattern = "fracture", alpha = 0.4},
	swirl = {color = "DFF8FF", rim = "9FE6FF", pattern = "spiral", alpha = 0.55},
	bloom = {color = "CFF5C0", rim = "6BBF59", pattern = "petals", alpha = 0.5},
	sigil = {color = "F4F0FF", rim = "FFFFFF", pattern = "runes", alpha = 0.55},
}
-- Spell tiers (Data.CombatStyles.spellTiers ids). accent = the catalyst
-- rune's school, drawn as the glyph circle's inner ring.
CV.TIERS = {
	Dart = {scale = 1, rings = 1, sparks = 1, ring = 1, accent = "Spark", decal = 1},
	Lance = {scale = 1.35, rings = 2, sparks = 1.5, ring = 1.3, accent = "Void", decal = 1.25},
	Cascade = {scale = 1.75, rings = 3, sparks = 2.1, ring = 1.7, accent = "Torrent", decal = 1.6},
}
-- Utility spell kinds -> school.
CV.KIND_ELEMENT = {snare = "Bind", heal = "Vita", teleport = "Crown"}
-- Returns {element, tier, profile, tierDef, kind} for a spell id (nil for an unknown id).
function CV.spellProfile(id, Data)
	local spell = type(Data) == "table" and type(Data.Spells) == "table" and Data.Spells[id]
	if type(spell) ~= "table" then return nil end
	local element = if type(spell.element) == "string" and CV.ELEMENTS[spell.element] then spell.element else CV.KIND_ELEMENT[spell.kind]
	element = element or "Arcane"
	local tier = if type(spell.tier) == "string" and CV.TIERS[spell.tier] then spell.tier else "Dart"
	return {element = element, tier = tier, profile = CV.ELEMENTS[element], tierDef = CV.TIERS[tier], kind = spell.kind or "damage"}
end
-- Runes: an altar rune takes its element (or its own school: Spark, Vita,
-- Bind, Void, Astral, Torrent, Crown); a combination rune blends the schools
-- of the two glyphs it pays. Returns {school, schools = {..}, color, glow}.
CV.GLYPH_SCHOOL = {GaleGlyph = "Gale", TideGlyph = "Tide", StoneGlyph = "Stone", EmberGlyph = "Ember", SparkGlyph = "Spark",
	SurgeGlyph = "Void", TorrentGlyph = "Torrent", VitaGlyph = "Vita", BindGlyph = "Bind"}
function CV.runeProfile(id, Data)
	local RB = type(Data) == "table" and Data.Runebinding
	if type(RB) ~= "table" then return nil end
	local altar = RB.AltarOfRune and RB.AltarOfRune[id]
	if altar then
		local school = if altar.element and CV.ELEMENTS[altar.element] then altar.element elseif CV.ELEMENTS[altar.id] then altar.id else nil
		if not school then return nil end
		local p = CV.ELEMENTS[school]
		return {school = school, schools = {school}, color = altar.color or p.glow, glow = p.glow}
	end
	local combo = RB.ComboById and RB.ComboById[id]
	if combo and type(combo.glyphs) == "table" then
		local a, b = CV.GLYPH_SCHOOL[combo.glyphs[1]], CV.GLYPH_SCHOOL[combo.glyphs[2]]
		if not (a and b) then return nil end
		return {school = a, schools = {a, b}, color = combo.color, glow = CV.mix(CV.ELEMENTS[a].glow, CV.ELEMENTS[b].glow, 0.5)}
	end
	return nil
end

------------------------------------------------------------------------------
-- Cast gestures (staff / wand / bow) timed to the §47 gestures that
-- combat.client.lua already plays on each cast: release = the gesture's
-- "impact" / "release" key, so the glyph flares on the frame the hand thrusts.
-- The whole cast effect (glow ramp + flare + fade) fits inside the fastest
-- legal cadence: weapon speed / (1 + max Attack Speed 100%) (asserted).
--   gesture   animate.client.lua gesture name
--   release   seconds from the click to the thrust / flick / loose
--   linger    flare + fade after the release
--   circle    glyph circle radius (studs at tier scale 1)
------------------------------------------------------------------------------
CV.CAST = {
	staff = {gesture = "cast", release = 0.32, linger = 0.22, circle = 2.4, hand = "RightHand"},
	wand = {gesture = "flick", release = 0.2, linger = 0.16, circle = 1.6, hand = "RightHand"},
	shortbow = {gesture = "shoot", release = 0.4, linger = 0.12, circle = 0, hand = "LeftHand"},
	longbow = {gesture = "shoot", release = 0.4, linger = 0.14, circle = 0, hand = "LeftHand"},
	heal = {gesture = "heal", release = 0.25, linger = 0.5, circle = 2.8, hand = "RightHand"},
}
CV.MAX_HASTE = 2 -- combat.client.lua cooldown(): haste = 1 + clamp(attackSpeed, 0, 100) / 100
-- Hand glow brightness (0..1) at t seconds after the click.
function CV.castGlow(class, t)
	local c = CV.CAST[class]
	if not c then return 0 end
	if t < 0 then return 0 end
	if t <= c.release then return (t / c.release) ^ 1.6 end
	local after = t - c.release
	if after >= c.linger then return 0 end
	return 1 - after / c.linger
end

------------------------------------------------------------------------------
-- Weapons. One swing look per Data.Held class (every weapon class maps).
--   trail     ribbon (sword arc) | cleave (heavy two-handed) | flick (dagger)
--             | sweep (glaive) | snap (bow string + arrow trail) | channel
--             (staff / wand motes into the cast)
--   weight    light | medium | heavy (hit-stop and shake follow it)
--   gesture   the §47 gesture this class swings
--   impacts   seconds from the click to each combo step's impact key
--   hitstops  per combo step (the §47 values: animate.client.lua applies them;
--             verify-combatvfx proves both files agree)
--   width / life / segments: the trail ribbon; shake: camera kick on a
--   confirmed hit (local only, never under reduced motion)
------------------------------------------------------------------------------
CV.WEIGHT_ORDER = {light = 1, medium = 2, heavy = 3}
CV.WEAPONS = {
	sword = {trail = "ribbon", weight = "medium", gesture = "attack", window = 0.9, impacts = {0.18, 0.17, 0.28}, hitstops = {0.04, 0.045, 0.08},
		width = 1.0, life = 0.16, base = "F4F1E6", shake = 0.08},
	shield = {trail = "ribbon", weight = "medium", gesture = "attack", window = 0.9, impacts = {0.18, 0.17, 0.28}, hitstops = {0.04, 0.045, 0.08},
		width = 0.8, life = 0.14, base = "E6E1D6", shake = 0.08},
	greatblade = {trail = "cleave", weight = "heavy", gesture = "cleave", window = 1.3, impacts = {0.32, 0.31}, hitstops = {0.08, 0.065},
		width = 1.7, life = 0.26, base = "FFF1D6", shake = 0.16, ground = "crack"},
	maul = {trail = "cleave", weight = "heavy", gesture = "cleave", window = 1.3, impacts = {0.32, 0.31}, hitstops = {0.08, 0.065},
		width = 1.9, life = 0.28, base = "F2E2C4", shake = 0.18, ground = "crack"},
	dagger = {trail = "flick", weight = "light", gesture = "thrust", window = 0.7, impacts = {0.12, 0.12, 0.15}, hitstops = {0.025, 0.025, 0.05},
		width = 0.45, life = 0.09, base = "FFFFFF", shake = 0.04},
	glaive = {trail = "sweep", weight = "medium", gesture = "lunge", window = 1.0, impacts = {0.25, 0.34}, hitstops = {0.05, 0.05},
		width = 1.2, life = 0.2, base = "EDE6D2", shake = 0.1},
	shortbow = {trail = "snap", weight = "light", gesture = "shoot", window = 0, impacts = {0.4}, hitstops = {0},
		width = 0.3, life = 0.15, base = "F4F1E6", shake = 0.03},
	longbow = {trail = "snap", weight = "light", gesture = "shoot", window = 0, impacts = {0.4}, hitstops = {0},
		width = 0.35, life = 0.18, base = "F4F1E6", shake = 0.04},
	staff = {trail = "channel", weight = "light", gesture = "cast", window = 0, impacts = {0.32}, hitstops = {0},
		width = 0.6, life = 0.3, base = "C9F2FF", shake = 0.03},
	wand = {trail = "channel", weight = "light", gesture = "flick", window = 0, impacts = {0.2}, hitstops = {0},
		width = 0.4, life = 0.2, base = "C9F2FF", shake = 0.02},
}
CV.TRAILS = {ribbon = true, cleave = true, flick = true, sweep = true, snap = true, channel = true}
-- Gesture -> held class when the item is unknown (a remote swing seen by its gesture).
CV.GESTURE_CLASS = {attack = "sword", cleave = "greatblade", thrust = "dagger", lunge = "glaive", shoot = "longbow", cast = "staff", flick = "wand"}
CV.RARITY_MIX = {Common = 0.12, Uncommon = 0.3, Rare = 0.45, Epic = 0.6, Legendary = 0.72, Mythic = 0.85, Divine = 0.9, Special = 0.6}
-- Trail look for a class at a rarity (Data.Rarity colours), crit or not.
-- Returns {color, edge, width, life, sparkle (Legendary+), crit}.
function CV.weaponLook(class, rarity, crit, Data)
	local w = CV.WEAPONS[class] or CV.WEAPONS.sword
	local tint = "FFFFFF"
	local r = type(Data) == "table" and type(Data.Rarity) == "table" and Data.Rarity[rarity]
	if r and type(r.color) == "string" then tint = r.color end
	local color = CV.mix(w.base, tint, CV.RARITY_MIX[rarity] or 0.12)
	local look = {color = color, edge = CV.mix(color, "FFFFFF", 0.5), width = w.width, life = w.life,
		sparkle = (r and (tonumber(r.rank) or 0) >= 5) == true, crit = crit == true}
	if crit then
		look.color = CV.mix(color, CV.CRIT.color, 0.55)
		look.edge = CV.CRIT.edge
		look.width = w.width * CV.CRIT.width
		look.life = w.life * CV.CRIT.life
	end
	return look
end
-- Crit variant: amber-white, wider and longer, a star burst at the impact.
CV.CRIT = {color = "FFB13B", edge = "FFF6D8", width = 1.4, life = 1.35, sparks = 1.6, star = true}
-- Hit-stop for a class and combo step (crits add CV.CRIT_HITSTOP, capped).
CV.CRIT_HITSTOP, CV.MAX_HITSTOP = 0.02, 0.1
function CV.hitstop(class, step, crit)
	local w = CV.WEAPONS[class] or CV.WEAPONS.sword
	local list = w.hitstops
	local base = list[((math.max(1, step or 1) - 1) % #list) + 1] or 0
	if base <= 0 then return 0 end
	return math.min(CV.MAX_HITSTOP, base + (if crit then CV.CRIT_HITSTOP else 0))
end

------------------------------------------------------------------------------
-- Hit sparks by target material. Every §48 rig maps (verify-combatvfx).
--   colors {primary, secondary}; kind spurt | chips | sparks | wisps;
--   count per hit (before the tier's particle scale); speed studs/s;
--   gravity (0 = floats); streak (stretched sparks)
------------------------------------------------------------------------------
CV.MATERIALS = {
	flesh = {colors = {"B8242A", "FF8A6E"}, kind = "spurt", count = 6, speed = 9, gravity = 30, streak = false},
	stone = {colors = {"D8CBB5", "8C7A6B"}, kind = "chips", count = 8, speed = 12, gravity = 45, streak = false},
	metal = {colors = {"FFE9A8", "FFFFFF"}, kind = "sparks", count = 10, speed = 22, gravity = 25, streak = true},
	ethereal = {colors = {"C9B6FF", "9FF5FF"}, kind = "wisps", count = 7, speed = 5, gravity = 0, streak = false},
}
CV.RIG_MATERIAL = {
	basilisk = "flesh", blob = "flesh", boar = "flesh", drake = "flesh", dreadmaw = "flesh", gargant = "flesh", harrier = "flesh",
	lurker = "flesh", mite = "flesh", ray = "flesh", serpent = "flesh", shrieker = "flesh", spider = "flesh", stalker = "flesh",
	thornling = "flesh", wyrm = "flesh",
	crab = "stone", crawler = "stone", colossus = "stone", sentinel = "stone", warden = "stone",
	golem = "metal",
	wisp = "ethereal", wraith = "ethereal", sprite = "ethereal", jelly = "ethereal", seer = "ethereal", riftmaw = "ethereal",
	sovereign = "ethereal",
	pet_float = "ethereal", pet_flyer = "flesh", pet_hopper = "flesh", pet_quad = "flesh", pet_shell = "stone",
}
function CV.materialOf(rig, isPlayer)
	if isPlayer then return "flesh" end
	return CV.RIG_MATERIAL[rig or ""] or "flesh"
end

------------------------------------------------------------------------------
-- Telegraphs. Danger colour language (one meaning per tone, everywhere):
--   danger   orange-red, diagonal hazard stripes: "get out of this area"
--   safe     sky blue, concentric rings: "stand here" (blue, never green:
--            red / green is the common colour-blind confusion)
--   lethal   deep violet (a large luminance gap from danger) with a white double
--            rim and cross bars: a boss signature (QC M5, lead decision)
-- Each tone has its own pattern, so it reads without colour (verify-
-- combatvfx: tones stay apart under simulated protanopia / deuteranopia /
-- tritanopia, and no two tones share a pattern).
------------------------------------------------------------------------------
CV.TONES = {
	danger = {fill = "FF4F3A", edge = "FFB070", deep = "7A1408", pattern = "stripes", stripe = 0.55},
	safe = {fill = "3FA9F5", edge = "E6F6FF", deep = "0C3A66", pattern = "rings", stripe = 0.5},
	lethal = {fill = "4A1A8C", edge = "FFFFFF", deep = "C9A6FF", pattern = "bars", stripe = 0.6},
}
-- Shapes. fill = how the progress grows to the impact:
--   radial (centre outward), apex (cone from the boss), along (from the
--   origin along the length), arms (from the centre along both bands), sweep
--   (from the dividing line outward), closing (the danger closes in on the
--   safe disc), cells (each lattice tile from its centre).
-- server = the payload kinds that use it ("telegraph" events; lattice tiles
-- are server parts the client decorates).
CV.SHAPES = {
	circle = {server = "disc", geometry = "circle", fill = "radial", tone = "danger", hint = "Leave the red circle!"},
	ring = {server = "ring", geometry = "circle", fill = "radial", tone = "danger", ripples = true, hint = "Get clear of the boss!"},
	safe = {server = "safe", geometry = "safe", fill = "closing", tone = "safe", hint = "Get close to the boss!"},
	cone = {server = "cone", geometry = "cone", fill = "apex", tone = "danger", hint = "Step out of the cone!"},
	line = {server = "line", geometry = "rect", fill = "along", tone = "danger", hint = "Step off the line!"},
	beam = {server = "beam", geometry = "rect", fill = "along", tone = "danger", core = true, hint = "Step out of the beam!"},
	cross = {server = "cross", geometry = "cross", fill = "arms", tone = "danger", hint = "Stand between the arms!"},
	half = {server = "half", geometry = "half", fill = "sweep", tone = "danger", hint = "Cross the line!"},
	tiles = {server = "tiles", geometry = "cells", fill = "cells", tone = "danger", hint = "Off the charged tiles!"},
}
CV.SHAPE_ORDER = {"circle", "ring", "safe", "cone", "line", "beam", "cross", "half", "tiles"}
CV.SERVER_KIND = {}
for name, shape in pairs(CV.SHAPES) do CV.SERVER_KIND[shape.server] = name end
function CV.shapeFor(kind) return CV.SERVER_KIND[kind] end
-- Pattern stops for a tone (UIGradient Transparency keypoints, <= 20):
-- stripes / bars = `count` hard-edged bands (alpha `stripe` between solid
-- bands); rings = no gradient (the decal's concentric rings draw it).
-- Returns a list of {time, alpha} (time strictly increasing 0..1) or nil.
CV.STRIPES = 9
function CV.patternStops(tone)
	local t = CV.TONES[tone]
	if not t or t.pattern == "rings" then return nil end
	local n = CV.STRIPES
	local out = {}
	local eps = 0.001
	for i = 0, n - 1 do
		local a, b = i / n, (i + 1) / n
		local alpha = if i % 2 == 0 then 0 else t.stripe
		if i == 0 then table.insert(out, {0, alpha}) else table.insert(out, {a + eps, alpha}) end
		table.insert(out, {if i == n - 1 then 1 else b, alpha})
	end
	return out
end
-- Pattern rotation in degrees (stripes run diagonally; bars across).
CV.PATTERN_ROTATION = {stripes = 45, bars = 0, rings = 0}
-- Cone rays: n spokes covering `angle` degrees, each {deg = direction from
-- the cone's axis, width = fraction of the length at the far end}.
CV.CONE_RAYS = 7
function CV.coneRays(angle, n)
	n = n or CV.CONE_RAYS
	local out = {}
	local step = angle / n
	for i = 1, n do
		local deg = -angle / 2 + step * (i - 0.5)
		table.insert(out, {deg = deg, width = 2 * math.tan(math.rad(step / 2)) * 1.08})
	end
	return out
end
-- Telegraph timing: the client clamps a payload's windup like the old discs did.
CV.TELEGRAPH = {
	MIN_WINDUP = 0.3, MAX_WINDUP = 6,
	LINGER = 0.35,          -- the impact flash and fade after the strike resolves
	URGENT = 0.7,           -- progress after which the rim pulses faster
	PULSE_HZ = 1.6, URGENT_HZ = 5,
	STRIPE_SPEED = 0.6,     -- pattern scroll (cycles per second); 0 under reduced motion
	SYNC_TOLERANCE = 0.6,   -- a boss's TelegraphAt within this many seconds re-times the decal (§48)
	SYNC_RANGE = 120,       -- QC L1: only a boss this close to the warning can re-time it
	HALF_WIDTH = 80, HALF_DEPTH = 40, -- the half-arena plane (covers every arena corner)
	CONE_ANGLE = 60, CONE_LENGTH = 24,
	LINE_WIDTH = 3, LINE_LENGTH = 40,
	HEIGHT = 0.12,          -- studs above the floor
	READ_MIN = 1.5,         -- every server telegraph windup is at least this long (asserted)
}
-- Fill progress 0..1 at server time `now` for a strike that resolves at `at`.
function CV.fillAt(now, at, windup)
	windup = math.max(1e-3, tonumber(windup) or 1)
	return math.clamp(1 - (at - now) / windup, 0, 1) -- exactly 0 at the warning and 1 at the impact
end
-- Rim pulse (0..1) at `elapsed` seconds into a windup at `progress`: slow
-- before CV.TELEGRAPH.URGENT, fast after. Reduced motion or Flashing effects
-- off (QC M4): a steady rim (no blinking at all).
function CV.urgency(progress, elapsed, reduced, flashing)
	if reduced or flashing == false then return if progress >= CV.TELEGRAPH.URGENT then 1 else 0.6 end
	local hz = if progress >= CV.TELEGRAPH.URGENT then CV.TELEGRAPH.URGENT_HZ else CV.TELEGRAPH.PULSE_HZ
	return 0.5 + 0.5 * math.sin(elapsed * hz * 2 * math.pi)
end
-- The strike flash. Flashing on: a hot white flash that peaks at once and a
-- short light pulse. Flashing off (Settings › Flashing effects, or reduced
-- motion): no white, no light; the decal swells and fades (luminance never
-- jumps). FLASH_GAP keeps flashes under three per second (WCAG 2.3.1).
CV.FLASH_GAP = 0.34
function CV.impactFlash(flashing)
	if flashing then
		return {white = 0.85, rise = 0, decay = 0.14, light = 6, swell = 1.08, hold = CV.TELEGRAPH.LINGER}
	end
	return {white = 0, rise = 0.12, decay = 0.3, light = 0, swell = 1.04, hold = CV.TELEGRAPH.LINGER}
end
-- Flashing allowed: the §50 rule (shared/LightingProfiles.lua L.flashingAllowed).
function CV.flashingAllowed(setting, reduced) return reduced ~= true and setting ~= false end
-- Hand-off (QC H2 / H3): the VFX layer claims every warning it drew; for any
-- warning nobody claimed (a full pool, an error, the layer down)
-- combat.client.lua draws its legacy part a moment later. The module table
-- is shared by every LocalScript that requires it.
CV.claims = {}
CV.CLAIM_LIFE = 2
CV.CLAIM_WAIT = 0.05 -- seconds combat.client waits before it checks a claim
function CV.telegraphKey(payload)
	if type(payload) ~= "table" then return "" end
	local c = payload.center
	local x, z = 0, 0
	if typeof(c) == "Vector3" then x, z = math.floor(c.X + 0.5), math.floor(c.Z + 0.5) end
	return string.format("%s:%d:%d:%s", tostring(payload.kind), x, z, tostring(payload.name))
end
function CV.claim(key, now)
	for k, t in pairs(CV.claims) do if now - t > CV.CLAIM_LIFE then CV.claims[k] = nil end end
	CV.claims[key] = now
end
function CV.claimed(key, now)
	local t = CV.claims[key]
	return t ~= nil and now - t <= CV.CLAIM_LIFE
end
CV.FLASHING_ATTR = "IsleSettingFlashing"
CV.REDUCED_ATTR = "IsleSettingReducedMotion"
CV.GRAPHICS_ATTR = "IsleSettingGraphics"

------------------------------------------------------------------------------
-- Boss signature moments: one short distinct effect when a boss's signature
-- attack telegraphs and strikes. Wardens use Data.Crypts.SIG_ATTACK; every
-- other boss its heaviest telegraphed attack (CV.signatureAttack). motif:
--   pillars   columns of fire rise round the safe edge (Ossric, Pyrewarden)
--   wisps     soul wisps stream from the struck to the boss (Veyl, Undine)
--   volley    shadow arrows streak down the beam (Corvin)
--   shroud    the light gutters: a dark vignette ring closes in (Hollis, Gloamwick)
--   quake     bone / stone shards burst out of the ground (Maul, Siltmother, Runebound)
--   sigils    crown sigils hang over the cross arms (Ysolde)
--   storm     lightning forks along the bands (Vaelith, Aerisca)
--   eclipse   a dark sun swells over the safe zone (Aurelith, Nyxwyrm, Nihlvar)
--   thorns    thorn spikes ring the area (Bramblemaw)
--   rift      the floor tears along the line (Caedmon)
--   tide      a wave crest rolls across the area (Thalvorn, Shoalrunner, Coralglass)
--   gaze      an eye opens over the ring (Gloomfang)
------------------------------------------------------------------------------
CV.MOTIFS = {pillars = true, wisps = true, volley = true, shroud = true, quake = true, sigils = true, storm = true, eclipse = true,
	thorns = true, rift = true, tide = true, gaze = true}
CV.SIGNATURE_MOTIF = {
	-- Hollow Crypts (§60)
	Ossric = "pillars", Veyl = "wisps", Corvin = "volley", Hollis = "shroud", Maul = "quake", Ysolde = "sigils",
	-- Lairs (§25)
	Bramblemaw = "thorns", Aerisca = "storm", Pyrewarden = "pillars", Nihlvar = "eclipse",
	-- Raids (§38)
	Gloomfang = "gaze", Siltmother = "quake", Coralglass = "tide", Runebound = "quake", Undine = "wisps", Shoalrunner = "tide", Thalvorn = "tide",
	-- World bosses (§13)
	Aurelith = "eclipse", Nyxwyrm = "eclipse",
	-- Story (§53)
	Gloamwick = "shroud", Vaelith = "storm", Caedmon = "rift",
}
CV.SIGNATURE_TIME = 1.1 -- seconds the strike part of a signature plays (short; never blocks reading the decal)
-- The rosters a signature can come from: {label, table} (Data paths).
function CV.rosters(Data)
	local out = {}
	local function add(label, t) if type(t) == "table" then table.insert(out, {label, t}) end end
	add("world", Data.WorldBosses)
	add("lair", Data.Lairs and Data.Lairs.Bosses)
	add("raid", Data.Raids and Data.Raids.Encounters)
	add("story", Data.Story and Data.Story.Bosses)
	add("crypt", Data.Crypts and Data.Crypts.Wardens)
	return out
end
CV.TELEGRAPHED = {disc = true, ring = true, safe = true, tiles = true, cross = true, beam = true, half = true, cone = true, line = true}
-- The signature attack id of a boss def (Wardens: CR.SIG_ATTACK; else the
-- telegraphed attack with the highest mult, ties to the longest windup, then the id).
function CV.signatureAttack(bossId, def, Data)
	local sig = Data and Data.Crypts and Data.Crypts.SIG_ATTACK and Data.Crypts.SIG_ATTACK[bossId]
	if sig and def.attacks and def.attacks[sig] then return sig end
	local best, bestA
	for id, a in pairs(def.attacks or {}) do
		if CV.TELEGRAPHED[a.kind] then
			local better = not bestA or (a.mult or 0) > (bestA.mult or 0)
				or ((a.mult or 0) == (bestA.mult or 0) and ((a.windup or 0) > (bestA.windup or 0) or ((a.windup or 0) == (bestA.windup or 0) and id < best)))
			if better then best, bestA = id, a end
		end
	end
	return best
end
-- Index: {byBoss = {[bossId] = {attack, name, motif, color, kind}}, byName = {[attack name] = same}}.
function CV.signatureIndex(Data)
	local index = {byBoss = {}, byName = {}}
	for _, roster in ipairs(CV.rosters(Data)) do
		for bossId, def in pairs(roster[2]) do
			local attackId = CV.signatureAttack(bossId, def, Data)
			local a = attackId and def.attacks[attackId]
			if a then
				local entry = {boss = bossId, roster = roster[1], attack = attackId, name = a.name, kind = a.kind,
					motif = CV.SIGNATURE_MOTIF[bossId] or "quake", color = def.color or "FF4F3A"}
				index.byBoss[bossId] = entry
				if type(a.name) == "string" then index.byName[a.name] = entry end
			end
		end
	end
	return index
end
-- The signature entry for a telegraph payload (boss id + attack name), or nil.
function CV.signatureFor(index, bossId, name)
	local entry = index and index.byBoss[bossId or ""]
	if entry and entry.name == name then return entry end
	entry = index and index.byName[name or ""]
	if entry and (bossId == nil or entry.boss == bossId) then return entry end
	return nil
end

------------------------------------------------------------------------------
-- Budgets per §35 graphics tier (+ "Lite", phones on High / Balanced), the
-- §50 keys. Every cap is monotonic High >= Balanced >= Lite >= Performance.
--   effects      concurrent cosmetic effects (casts, bolts, impacts, sparks)
--   bolts        projectiles in flight
--   decals       impact ground decals
--   trails       swing / arrow trails
--   telegraphs   decals for warnings: never evicted for cosmetics; this is
--                the pool size (the most a fight can show at once is far less)
--   lights       PointLights on effects
--   particles    multiplier on every burst count
--   cull         studs: no effect beyond this from the camera
--   remoteCull   studs: other players' effects beyond this are culled
--   remote       other players' fidelity: "low" (one part, no light, no
--                decal) or "minimal" (impacts only)
--   decalLife    multiplier on decal lifetimes
------------------------------------------------------------------------------
CV.TIER_ORDER = {"High", "Balanced", "Lite", "Performance"}
CV.Budgets = {
	High = {effects = 48, bolts = 16, decals = 12, trails = 10, telegraphs = 16, lights = 6, particles = 1, cull = 220, remoteCull = 140, remote = "low", decalLife = 1},
	Balanced = {effects = 32, bolts = 12, decals = 8, trails = 6, telegraphs = 16, lights = 4, particles = 0.65, cull = 170, remoteCull = 100, remote = "low", decalLife = 0.8},
	Lite = {effects = 18, bolts = 8, decals = 4, trails = 3, telegraphs = 12, lights = 1, particles = 0.4, cull = 120, remoteCull = 60, remote = "minimal", decalLife = 0.5},
	Performance = {effects = 10, bolts = 5, decals = 2, trails = 2, telegraphs = 12, lights = 0, particles = 0.25, cull = 90, remoteCull = 40, remote = "minimal", decalLife = 0.35},
}
-- Telegraphs a fight may show at once (lair / raid / story / crypt specials
-- overlap at most two deep, world bosses three, plus a lattice); the pool
-- covers it on every tier (asserted).
CV.TELEGRAPH_PEAK = 8
function CV.budgetKey(tier, mobile)
	if tier == "Performance" then return "Performance" end
	if mobile then return "Lite" end
	return if CV.Budgets[tier] then tier else "High"
end
function CV.budget(tier, mobile) return CV.Budgets[CV.budgetKey(tier, mobile)] end
-- Fidelity of an effect: "full" for your own and your duel foe's, "low" /
-- "minimal" for other players' (by the tier), "cull" out of range.
function CV.fidelity(isLocal, isFoe, distance, b)
	distance = tonumber(distance) or 0
	if distance > b.cull then return "cull" end
	if isLocal or isFoe then return "full" end
	if distance > b.remoteCull then return "cull" end
	return b.remote
end
-- Particle count for a base count on a budget and fidelity (at least 1 for
-- a drawn effect, 0 when culled).
function CV.count(base, b, fidelity)
	if fidelity == "cull" then return 0 end
	local scale = b.particles * (if fidelity == "full" then 1 elseif fidelity == "low" then 0.5 else 0.25)
	return math.max(1, math.floor(base * scale + 0.5))
end

------------------------------------------------------------------------------
-- Damage numbers by type (accents on the §34 hitsplats; the kind still comes
-- from HudDepth.splatStyle and the shape / words carry the meaning):
--   crit    amber starburst (§34) + a gold edge
--   element a magic hit's edge + pip in its school's glow colour
--   poison  a sickly green pill with the word "poison" (damage over time)
--   heal    green "+N"
------------------------------------------------------------------------------
CV.SPLAT = {
	crit = {edge = "FFD86B"},
	poison = {fill = "6FA82C", edge = "2A4410", ink = "F4FFE0", tag = "poison", tagColor = "C8F27A"},
	heal = {fill = "3FBF5A", edge = "184A22"},
}
-- Accent for a hit payload: {element = id, edge = hex, pip = hex} or nil.
function CV.splatAccent(payload, Data)
	if type(payload) ~= "table" or payload.miss then return nil end
	if payload.poison or payload.tag == "poison" then return {element = "poison", edge = CV.SPLAT.poison.edge, pip = CV.SPLAT.poison.tagColor} end
	if type(payload.spell) ~= "string" then return nil end
	local p = CV.spellProfile(payload.spell, Data)
	if not p then return nil end
	return {element = p.element, edge = p.profile.glow, pip = p.profile.trail}
end

-- Applies the accent to a HudDepth.splatStyle result in place (combat.client
-- calls it when this module is present) and returns the style.
function CV.accentStyle(style, payload, Data)
	if type(style) ~= "table" then return style end
	local accent = CV.splatAccent(payload, Data)
	if accent and accent.element == "poison" and style.kind ~= "miss" and style.kind ~= "zero" then
		local p = CV.SPLAT.poison
		style.kind, style.fill, style.edge, style.ink = "poison", p.fill, p.edge, p.ink
		style.tag, style.tagColor = p.tag, p.tagColor
	elseif accent and style.kind ~= "miss" then
		style.edge, style.pip, style.element = accent.edge, accent.pip, accent.element
	end
	if style.kind == "crit" then style.edge = CV.SPLAT.crit.edge end
	return style
end

------------------------------------------------------------------------------
-- Kill / death (§48 consistency): the motes rise and fade over the creature
-- renderer's dissolve (CreatureRules TIMING.DISSOLVE / DISSOLVE_REDUCED).
------------------------------------------------------------------------------
CV.DEATH = {DISSOLVE = 0.9, DISSOLVE_REDUCED = 0.4, motes = 14, bossScale = 2.2, rise = 4}
function CV.deathTime(reduced) return if reduced then CV.DEATH.DISSOLVE_REDUCED else CV.DEATH.DISSOLVE end

------------------------------------------------------------------------------
-- Screen shake (camera offset after the camera script: never accumulates).
-- Off under reduced motion. amp studs, time seconds.
------------------------------------------------------------------------------
CV.SHAKE = {hurt = {amp = 0.14, time = 0.16}, heavyHurt = {amp = 0.26, time = 0.24}, bossStrike = {amp = 0.22, time = 0.28}, max = 0.35}
function CV.shakeAllowed(reduced) return reduced ~= true end
-- Shake amplitude for a confirmed hit by a class (crit x1.5), clamped.
function CV.hitShake(class, crit)
	local w = CV.WEAPONS[class] or CV.WEAPONS.sword
	return math.min(CV.SHAKE.max, w.shake * (if crit then 1.5 else 1))
end

------------------------------------------------------------------------------
-- Pool: a fixed set of objects made up front; acquire never allocates after
-- warm-up. When every object is live the oldest live one of a lower or equal
-- priority is recycled (telegraphs use priority 2; cosmetics 1).
--   pool.acquire(priority) -> object | nil
--   pool.release(object)
--   pool.made, pool.size, pool.live (count)
------------------------------------------------------------------------------
function CV.newPool(make, size, onRecycle)
	local P = {size = size, made = 0, live = 0, free = {}, order = {}, prio = {}, stamp = {}, clock = 0}
	for i = 1, size do
		P.made += 1
		P.free[i] = make(i)
	end
	function P.acquire(priority)
		priority = priority or 1
		local object = table.remove(P.free)
		if not object then
			if onRecycle == false then return nil end -- a pool that never recycles (records)
			local victim, oldest = nil, math.huge
			for o, s in pairs(P.stamp) do
				if (P.prio[o] or 1) <= priority and s < oldest then victim, oldest = o, s end
			end
			if not victim then return nil end
			if onRecycle then onRecycle(victim) end
			P.stamp[victim] = nil
			P.live -= 1
			object = victim
		end
		P.clock += 1
		P.stamp[object] = P.clock
		P.prio[object] = priority
		P.live += 1
		return object
	end
	function P.release(object)
		if P.stamp[object] == nil then return end
		P.stamp[object] = nil
		P.live -= 1
		table.insert(P.free, object)
	end
	return P
end

return CV
