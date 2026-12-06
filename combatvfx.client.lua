-- Combat VFX (docs/DEPTH-CONTRACT.md §62). StarterPlayerScripts.IsleCombatVfx.
-- Client-only visuals on top of what the server already sends: nothing here
-- changes combat, damage, cadence or remotes. Rules and numbers live in
-- shared/CombatVfx.lua (AetherCombatVfx); verify-combatvfx.luau proves them
-- and boots this script headlessly.
--
-- Sources:
--   IsleCombatFx (server)    projectile / hit / snare / heal / teleport /
--                            death / hurt / telegraph / bossStrike
--   IsleCombatCueLocal       combat.client.lua's own cast / swing cues (the
--                            click, so casts and swings line up with the §47
--                            gestures it plays at the same moment)
--   Tile_<n> parts           lair / raid lattice tiles turning Neon (charged)
--   boss TelegraphAt         §48 server times that re-time a warning decal
-- Everything comes from fixed pools built per graphics tier (CV.Budgets);
-- one RenderStepped step animates every live effect without creating
-- tables, closures or instances. Other players' effects draw at the tier's
-- remote fidelity; your own and your duel foe's at full.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local CollectionService = game:GetService("CollectionService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local player = Players.LocalPlayer
local CV = require(ReplicatedStorage:WaitForChild("AetherCombatVfx"))
local Data
do
	local module = ReplicatedStorage:WaitForChild("AetherData", 10)
	if module then
		local ok, value = pcall(require, module)
		if ok and type(value) == "table" then Data = value end
	end
end
local Held = Data and Data.Held
local RB = Data and Data.Runebinding

local V = {active = {}, tele = {}, tiles = {}, tileParts = {}, tilePools = {}, live = {bolts = 0, decals = 0, trails = 0, lights = 0}, seq = {}, nseq = {},
	shakeAmp = 0, shakeUntil = 0, shakeTime = 0.2, lastFlash = -10, combo = {at = -10, step = 0}, supplies = {}, heldCache = setmetatable({}, {__mode = "k"}),
	made = 0, events = 0}
V.CV = CV

local PARK = CFrame.new(0, 5000, 0)
local SPARKLE = "rbxasset://textures/particles/sparkles_main.dds"
local SMOKE = "rbxasset://textures/particles/smoke_main.dds"
local FIRE = "rbxasset://textures/particles/fire_main.dds"
local WHITE = Color3.new(1, 1, 1)
local BLACK = Color3.new(0, 0, 0)

-- Effect kinds (numbers: the step compares integers, not strings).
local NEON = Enum.Material.Neon
local K_BOLT, K_HOST, K_DECAL, K_RING, K_GLYPH, K_TRAIL, K_HAND = 1, 2, 3, 4, 5, 6, 7

------------------------------------------------------------------------------
-- Settings and context
------------------------------------------------------------------------------
-- QC L2: the one reduced-motion rule (Settings › Reduced motion or the device's), from the shared theme.
local Theme
do
	local module = ReplicatedStorage:FindFirstChild("AetherUiTheme")
	if module then
		local ok, value = pcall(require, module)
		if ok and type(value) == "table" then Theme = value end
	end
end
local function reducedMotion()
	if Theme and Theme.reducedMotion then return Theme.reducedMotion(player) == true end
	return player:GetAttribute(CV.REDUCED_ATTR) == true
end
local function isMobile()
	return UserInputService.TouchEnabled == true and UserInputService.KeyboardEnabled ~= true
end
function V.readContext()
	V.reduced = reducedMotion()
	V.flashing = CV.flashingAllowed(player:GetAttribute(CV.FLASHING_ATTR), V.reduced)
	local tier = player:GetAttribute(CV.GRAPHICS_ATTR)
	local key = CV.budgetKey(if type(tier) == "string" then tier else "High", isMobile())
	if key == V.key then
		V.pendingKey = nil
	elseif V.key ~= nil and #V.tele > 0 then
		-- QC M1: never tear warnings down mid-fight; switch once none is live.
		V.pendingKey = key
	else
		V.applyTier(key)
	end
end
function V.applyTier(key)
	V.pendingKey = nil
	-- Finish (and detach) every cosmetic first, then rebuild and re-read charged tiles.
	if V.records then
		for i = #V.active, 1, -1 do V.finish(i, false) end
	end
	V.key = key
	V.b = CV.Budgets[key]
	V.build()
	if V.rescanTiles then V.rescanTiles() end
end

-- Cached sequences (built at event time once per colour; the step never makes one).
local function rgb(hex)
	if typeof(hex) == "Color3" then return hex end
	local r, g, b = CV.channels(hex)
	return Color3.new(r, g, b)
end
local function colorSeq(a, b)
	local key = tostring(a) .. ":" .. tostring(b or a)
	local s = V.seq[key]
	if not s then
		s = ColorSequence.new(rgb(a), rgb(b or a))
		V.seq[key] = s
	end
	return s
end
local function numSeq(a, b)
	local key = a .. ":" .. b
	local s = V.nseq[key]
	if not s then
		s = NumberSequence.new(a, b)
		V.nseq[key] = s
	end
	return s
end

------------------------------------------------------------------------------
-- Pools. Hosts: a Neon ball with a Trail, a PointLight and two particle
-- emitters (bits, puff). Decals: a thin part with a SurfaceGui (base disc /
-- band with the tone pattern, a fill, an inner safe disc, two extra rings,
-- spokes). Records: preallocated tables. All built here, never in the step.
------------------------------------------------------------------------------
local function new(class, parent, props)
	local object = Instance.new(class)
	V.made += 1
	if props then for k, v in pairs(props) do object[k] = v end end
	if parent then object.Parent = parent end
	return object
end
local function basePart(name, folder)
	return new("Part", folder, {Name = name, Anchored = true, CanCollide = false, CanQuery = false, CanTouch = false, CastShadow = false,
		Material = Enum.Material.Neon, Transparency = 1, Size = Vector3.new(1, 1, 1), CFrame = PARK})
end
local function emitter(name, part, texture)
	return new("ParticleEmitter", part, {Name = name, Enabled = false, Rate = 0, Texture = texture, LightEmission = 1, LightInfluence = 0,
		SpreadAngle = Vector2.new(180, 180), Lifetime = NumberRange.new(0.3, 0.5), Speed = NumberRange.new(4, 8),
		Shape = Enum.ParticleEmitterShape.Box, ShapeStyle = Enum.ParticleEmitterShapeStyle.Volume})
end
local function makeHost(folder)
	local part = basePart("VfxHost", folder)
	part.Shape = Enum.PartType.Ball
	local a0 = new("Attachment", part, {Name = "A0", Position = Vector3.new(0, 0.3, 0)})
	local a1 = new("Attachment", part, {Name = "A1", Position = Vector3.new(0, -0.3, 0)})
	local trail = new("Trail", part, {Name = "Trail", Attachment0 = a0, Attachment1 = a1, Enabled = false, FaceCamera = true, LightEmission = 1,
		Lifetime = 0.2, MinLength = 0.05})
	local light = new("PointLight", part, {Name = "Glow", Enabled = false, Shadows = false, Brightness = 0, Range = 8})
	return {part = part, a0 = a0, a1 = a1, trail = trail, light = light, bits = emitter("Bits", part, SPARKLE), puff = emitter("Puff", part, SMOKE)}
end
local function corner(parent, scale)
	return new("UICorner", parent, {CornerRadius = UDim.new(scale, 0)})
end
local function makeDecal(folder)
	local part = basePart("VfxDecal", folder)
	part.Size = Vector3.new(4, 0.05, 4)
	local gui = new("SurfaceGui", part, {Name = "Face", Face = Enum.NormalId.Top, LightInfluence = 0, Enabled = false, Adornee = part,
		SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud, PixelsPerStud = 8, ClipsDescendants = true, ResetOnSpawn = false})
	local base = new("Frame", gui, {Name = "Base", Size = UDim2.fromScale(1, 1), BorderSizePixel = 0, BackgroundTransparency = 1})
	local baseCorner = corner(base, 0.5)
	local pattern = new("UIGradient", base, {Name = "Pattern", Enabled = false})
	local rim = new("UIStroke", base, {Name = "Rim", Thickness = 4, Transparency = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border})
	local fill = new("Frame", gui, {Name = "Fill", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromScale(0, 0),
		BorderSizePixel = 0, BackgroundTransparency = 1, ZIndex = 2})
	local fillCorner = corner(fill, 0.5)
	local fillRim = new("UIStroke", fill, {Name = "FillRim", Thickness = 0, Transparency = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border})
	local inner = new("Frame", gui, {Name = "Inner", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromScale(0, 0),
		BorderSizePixel = 0, BackgroundTransparency = 1, ZIndex = 3})
	corner(inner, 0.5)
	local innerRim = new("UIStroke", inner, {Name = "InnerRim", Thickness = 3, Transparency = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border})
	local rings = {}
	for i = 1, 2 do
		local ring = new("Frame", gui, {Name = "Ring" .. i, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromScale(0, 0),
			BackgroundTransparency = 1, BorderSizePixel = 0, ZIndex = 4})
		corner(ring, 0.5)
		rings[i] = {frame = ring, stroke = new("UIStroke", ring, {Thickness = 2, Transparency = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border})}
	end
	local spokes = {}
	for i = 1, CV.CONE_RAYS do
		spokes[i] = new("Frame", gui, {Name = "Spoke" .. i, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
			Size = UDim2.fromScale(0, 0), BorderSizePixel = 0, BackgroundTransparency = 1, ZIndex = 2, Visible = false})
	end
	return {part = part, gui = gui, base = base, baseCorner = baseCorner, pattern = pattern, rim = rim, fill = fill, fillCorner = fillCorner,
		fillRim = fillRim, inner = inner, innerRim = innerRim, rings = rings, spokes = spokes, rays = nil}
end
local function makeTrail(folder)
	local holder = basePart("VfxTrailHome", folder)
	local a0 = new("Attachment", holder, {Name = "T0"})
	local a1 = new("Attachment", holder, {Name = "T1"})
	local trail = new("Trail", holder, {Name = "Swing", Attachment0 = a0, Attachment1 = a1, Enabled = false, FaceCamera = false, LightEmission = 0.8,
		Lifetime = 0.16, MinLength = 0.02, Transparency = NumberSequence.new(0.1, 1)})
	return {home = holder, a0 = a0, a1 = a1, trail = trail}
end
local function newRecord()
	return {kind = 0, t0 = 0, life = 0, host = nil, decal = nil, trail = nil, from = Vector3.zero, to = Vector3.zero, dir = Vector3.zero,
		color = WHITE, glow = WHITE, flicker = 0, wobble = 0, size = 1, radius = 1, alpha = 0, spin = 0, release = 0, linger = 0, follow = nil,
		hand = nil, light = 0, onEnd = 0, endA = nil, endB = nil, endC = nil, fidelity = "full", grow = 0, scale = 1, held = nil, cls = "staff", lit = false, half = Vector3.zero}
end
-- QC M2: every borrower leaves a host as it was built (size, shape, emitter
-- shape / rate / enabled, light, trail), on release and on eviction alike.
local BOX = Enum.ParticleEmitterShape.Box
local VOLUME = Enum.ParticleEmitterShapeStyle.Volume
local BALL = Enum.PartType.Ball
local ONE = Vector3.new(1, 1, 1)
local function resetHost(h)
	local part = h.part
	part.CFrame = PARK
	part.Transparency = 1
	part.Size = ONE
	part.Shape = BALL
	h.trail.Enabled = false
	h.light.Enabled = false
	h.light.Brightness = 0
	local bits, puff = h.bits, h.puff
	bits.Enabled, bits.Rate, bits.Shape, bits.ShapeStyle = false, 0, BOX, VOLUME
	puff.Enabled, puff.Rate, puff.Shape, puff.ShapeStyle = false, 0, BOX, VOLUME
end
V.resetHost = resetHost
local function releaseHost(h)
	resetHost(h)
	V.hosts.release(h)
end
local function hideDecal(d)
	d.gui.Enabled = false
	d.part.CFrame = PARK
end
function V.build()
	if V.folder then V.folder:Destroy() end
	table.clear(V.active)
	table.clear(V.tele)
	table.clear(V.tiles)
	table.clear(V.tileParts)
	table.clear(V.tilePools)
	V.live.bolts, V.live.decals, V.live.trails, V.live.lights = 0, 0, 0, 0
	local camera = Workspace.CurrentCamera
	local folder = new("Folder", camera or Workspace, {Name = "IsleCombatVfxLocal"})
	V.folder = folder
	local b = V.b
	V.hosts = CV.newPool(function() return makeHost(folder) end, b.effects, function(h) V.evict(h) end)
	V.decals = CV.newPool(function() return makeDecal(folder) end, b.decals + 4, function(d) V.evict(d) end)
	-- QC H3: live warnings are never evicted (false): a full pool falls back to the legacy part.
	V.teleDecals = CV.newPool(function() return makeDecal(folder) end, math.max(b.telegraphs, CV.TELEGRAPH_PEAK * 2), false)
	V.trails = CV.newPool(function() return makeTrail(folder) end, b.trails, function(t) V.evict(t) end)
	-- Every record holds one pooled object, so records never run out first; they are never recycled (false).
	V.records = CV.newPool(newRecord, b.effects + b.decals + b.trails + 8, false)
end
-- A cosmetic pool recycled its oldest object: drop the record that held it.
function V.evict(object)
	for i = #V.active, 1, -1 do
		local r = V.active[i]
		if r.host == object or r.decal == object or r.trail == object then
			V.finish(i, true)
			return
		end
	end
end

------------------------------------------------------------------------------
-- Records
------------------------------------------------------------------------------
local function start(kind, life, priority)
	local r = V.records.acquire(priority or 1)
	if not r then return nil end
	r.kind, r.t0, r.life = kind, os.clock(), life
	r.host, r.decal, r.trail, r.follow, r.hand, r.held = nil, nil, nil, nil, nil, nil
	r.onEnd, r.endA, r.endB, r.endC = 0, nil, nil, nil
	r.flicker, r.wobble, r.light, r.spin, r.grow, r.scale = 0, 0, 0, 0, 0, 1
	r.lit = false
	table.insert(V.active, r)
	return r
end
-- QC M3: lights on effects count against the tier's cap (a live counter).
function V.light(r, h, color, range, brightness)
	if r.lit or V.live.lights >= V.b.lights then return false end
	V.live.lights += 1
	r.lit = true
	h.light.Color, h.light.Range, h.light.Brightness, h.light.Enabled = rgb(color), range, brightness, true
	r.light = brightness
	return true
end
-- Ends active record i (swap-remove) and returns its pooled objects.
function V.finish(i, evicted)
	local r = V.active[i]
	local n = #V.active
	V.active[i] = V.active[n]
	V.active[n] = nil
	if r.kind == K_BOLT then V.live.bolts -= 1 end
	if r.lit then
		r.lit = false
		V.live.lights -= 1
	end
	if r.host then
		local h = r.host
		r.host = nil
		if not evicted then releaseHost(h) else resetHost(h) end
	end
	if r.decal then
		local d = r.decal
		r.decal = nil
		V.live.decals -= 1
		hideDecal(d)
		if not evicted then V.decals.release(d) end
	end
	if r.trail then
		-- QC H1: trails live on their own home part (never inside a replicated HeldItem).
		local t = r.trail
		r.trail = nil
		V.live.trails -= 1
		t.trail.Enabled = false
		t.home.CFrame = PARK
		if not evicted then V.trails.release(t) end
	end
	r.held = nil
	V.records.release(r)
end
local function host(priority)
	local h = V.hosts.acquire(priority or 1)
	return h
end

------------------------------------------------------------------------------
-- Decal dressing (event time)
------------------------------------------------------------------------------
local function applyPattern(d, tone)
	local stops = CV.patternStops(tone)
	if not stops then
		d.pattern.Enabled = false
		return
	end
	local key = "pattern:" .. tone
	local seq = V.nseq[key]
	if not seq then
		local points = {}
		for _, s in ipairs(stops) do table.insert(points, NumberSequenceKeypoint.new(s[1], s[2])) end
		seq = NumberSequence.new(points)
		V.nseq[key] = seq
	end
	d.pattern.Transparency = seq
	d.pattern.Rotation = CV.PATTERN_ROTATION[CV.TONES[tone].pattern] or 0
	d.pattern.Enabled = true
end
-- Resets a decal to a blank shape: round (circle) or square, size studs.
local function dressDecal(d, round, sx, sz)
	d.part.Size = Vector3.new(sx, 0.05, sz)
	d.baseCorner.CornerRadius = UDim.new(if round then 0.5 else 0, 0)
	d.fillCorner.CornerRadius = UDim.new(if round then 0.5 else 0, 0)
	d.base.BackgroundTransparency, d.rim.Transparency = 1, 1
	d.fill.BackgroundTransparency, d.fillRim.Transparency, d.fillRim.Thickness = 1, 1, 0
	d.fill.AnchorPoint, d.fill.Position, d.fill.Size = Vector2.new(0.5, 0.5), UDim2.fromScale(0.5, 0.5), UDim2.fromScale(0, 0)
	d.inner.Size, d.inner.BackgroundTransparency, d.innerRim.Transparency = UDim2.fromScale(0, 0), 1, 1
	for _, ring in ipairs(d.rings) do ring.frame.Size, ring.stroke.Transparency = UDim2.fromScale(0, 0), 1 end
	for _, spoke in ipairs(d.spokes) do spoke.Visible = false end
	d.pattern.Enabled = false
	d.rays = nil
	d.gui.Enabled = true
end
local function toneBase(d, tone, alpha)
	local t = CV.TONES[tone]
	d.base.BackgroundColor3 = rgb(t.fill)
	d.base.BackgroundTransparency = alpha
	d.rim.Color = rgb(t.edge)
	d.rim.Transparency = 0.1
	d.rim.Thickness = 5
	applyPattern(d, tone)
	d.fill.BackgroundColor3 = rgb(t.fill)
	d.fill.BackgroundTransparency = 0.35
	if t.pattern == "bars" then
		-- Lethal: a gold double rim.
		d.rings[1].frame.Size = UDim2.new(1, -14, 1, -14)
		d.rings[1].stroke.Color, d.rings[1].stroke.Transparency, d.rings[1].stroke.Thickness = rgb(t.edge), 0.15, 3
	end
end

------------------------------------------------------------------------------
-- Spells: cast (hand glow + glyph circle), bolt, impact
------------------------------------------------------------------------------
local function rootOf(character)
	return character and (character.PrimaryPart or character:FindFirstChild("HumanoidRootPart"))
end
local function camPos()
	local camera = Workspace.CurrentCamera
	return if camera then camera.CFrame.Position else Vector3.zero
end
local function fidelityAt(position, attacker)
	local isLocal = attacker == nil or attacker == player.UserId
	local foe = player:GetAttribute("DuelLive") == true and tonumber(player:GetAttribute("DuelFoe")) == attacker
	return CV.fidelity(isLocal, foe, (position - camPos()).Magnitude, V.b)
end
-- A ground decal (scorch / frost / vine / crack / swirl / bloom / sigil).
function V.groundDecal(kindName, position, radius, life, fidelity, tint)
	if fidelity ~= "full" then return nil end
	local spec = CV.DECALS[kindName]
	if not spec or V.live.decals >= V.b.decals then return nil end
	local d = V.decals.acquire(1)
	if not d then return nil end
	local r = start(K_DECAL, life * V.b.decalLife)
	if not r then V.decals.release(d) return nil end
	V.live.decals += 1
	r.decal = d
	dressDecal(d, true, radius * 2, radius * 2)
	d.base.BackgroundColor3 = rgb(spec.color)
	d.base.BackgroundTransparency = spec.alpha
	d.rim.Color, d.rim.Transparency, d.rim.Thickness = rgb(tint or spec.rim), 0.3, 3
	-- Pattern detail: spokes become cracks / crystals / tendrils / petals.
	local count = if spec.pattern == "char" or spec.pattern == "spiral" then 0 else 5
	for i = 1, count do
		local spoke = d.spokes[i]
		spoke.Visible = true
		spoke.Rotation = (i / count) * 360 + (if spec.pattern == "spiral" then 0 else 17 * i)
		spoke.Size = UDim2.new(0.9 - 0.08 * i, 0, 0, if spec.pattern == "fracture" then 2 else 4)
		spoke.BackgroundColor3 = rgb(tint or spec.rim)
		spoke.BackgroundTransparency = 0.35
	end
	r.alpha = spec.alpha
	r.from = position
	r.radius = radius
	d.part.CFrame = CFrame.new(position + Vector3.new(0, CV.TELEGRAPH.HEIGHT, 0)) * CFrame.Angles(0, math.random() * 6.283, 0)
	return r
end
-- An expanding ground ring (stroke only) from 0 to radius over life.
function V.ring(position, radius, color, life, fidelity)
	if fidelity == "cull" or fidelity == "minimal" or V.live.decals >= V.b.decals then return nil end
	local d = V.decals.acquire(1)
	if not d then return nil end
	local r = start(K_RING, life)
	if not r then V.decals.release(d) return nil end
	V.live.decals += 1
	r.decal = d
	dressDecal(d, true, radius * 2, radius * 2)
	d.rings[1].stroke.Color, d.rings[1].stroke.Thickness = rgb(color), 4
	r.from, r.radius = position, radius
	d.part.CFrame = CFrame.new(position + Vector3.new(0, CV.TELEGRAPH.HEIGHT + 0.02, 0))
	return r
end
-- A burst of particles (bits + optional puff) on a host, held until they fade.
-- spec: {color, color2, count, speed, gravity, life, size, texture, puff, light, shape}
function V.burst(position, color, color2, count, speed, gravity, life, size, texture, puffColor, light, fidelity)
	if fidelity == "cull" then return nil end
	local h = host(1)
	if not h then return nil end
	local r = start(K_HOST, life + 0.1)
	if not r then V.hosts.release(h) return nil end
	r.host = h
	h.part.Transparency = 1
	h.part.CFrame = CFrame.new(position)
	local bits = h.bits
	bits.Texture = texture or SPARKLE
	bits.Color = colorSeq(color, color2)
	bits.Size = numSeq(size, 0)
	bits.Transparency = numSeq(0, 1)
	bits.Lifetime = NumberRange.new(life * 0.6, life)
	bits.Speed = NumberRange.new(speed * 0.5, speed)
	bits.Acceleration = Vector3.new(0, -gravity, 0)
	bits.SpreadAngle = Vector2.new(180, 180)
	bits.Drag = 2
	bits:Emit(CV.count(count, V.b, fidelity))
	if puffColor and fidelity == "full" then
		h.puff.Texture = SMOKE
		h.puff.Color = colorSeq(puffColor)
		h.puff.Size = numSeq(size * 2.2, size * 3.5)
		h.puff.Transparency = numSeq(0.55, 1)
		h.puff.Lifetime = NumberRange.new(life * 0.7, life)
		h.puff.Speed = NumberRange.new(1, 3)
		h.puff.Acceleration = Vector3.new(0, 2, 0)
		h.puff:Emit(CV.count(3, V.b, fidelity))
	end
	if light and light > 0 and fidelity == "full" then V.light(r, h, color, 10, light) end
	return r
end
-- Impact of a spell school at `position` (tier scales the ring and decal).
function V.spellImpact(profile, tierDef, position, fidelity, decalLife)
	local imp = profile.impact
	local scale = tierDef and tierDef.ring or 1
	local gravity = if imp.burst == "debris" then 40 elseif imp.burst == "roots" then 20 elseif imp.burst == "bloom" or imp.burst == "gust" then -4 else 6
	local texture = if imp.burst == "flare" then FIRE else SPARKLE
	V.burst(position, profile.core, profile.glow, math.floor(12 * (tierDef and tierDef.sparks or 1)), 10 * scale, gravity, 0.55, 0.6 * scale, texture,
		profile.deep, if V.flashing then 3 else 1.2, fidelity)
	V.ring(position - Vector3.new(0, 1.5, 0), imp.ring * scale, profile.glow, 0.45, fidelity)
	V.groundDecal(imp.decal, V.floorBelow(position), imp.ring * 0.7 * (tierDef and tierDef.decal or 1), decalLife or imp.decalLife, fidelity, if imp.decal == "sigil" then profile.glow else nil) -- sigils take the school tint
end
-- Ground under a point (a short ray; falls back 3 studs below).
local rayParams
function V.floorBelow(position)
	if RaycastParams and Workspace.Raycast then
		if not rayParams then
			rayParams = RaycastParams.new()
			pcall(function() rayParams.FilterType = Enum.RaycastFilterType.Exclude end)
		end
		pcall(function() rayParams.FilterDescendantsInstances = {V.folder, player.Character} end)
		local ok, hit = pcall(function() return Workspace:Raycast(position, Vector3.new(0, -14, 0), rayParams) end)
		if ok and hit then return hit.Position end
	end
	return position - Vector3.new(0, 3, 0)
end
-- A bolt from `from` to `to`; the impact fires when it lands.
function V.bolt(payload, profile, tierDef, fidelity)
	local from, to = payload.from, payload.to
	local distance = (to - from).Magnitude
	if distance < 0.5 or fidelity == "cull" then return end
	if V.live.bolts >= V.b.bolts then
		V.spellImpact(profile, tierDef, to, fidelity)
		return
	end
	local h = host(1)
	if not h then return end
	local speed = math.max(30, profile.bolt.speed)
	local r = start(K_BOLT, math.clamp(distance / speed, 0.08, 0.6))
	if not r then V.hosts.release(h) return end
	V.live.bolts += 1
	r.host, r.from, r.to = h, from, to
	r.fidelity = fidelity
	local scale = (tierDef and tierDef.scale or 1) * (if fidelity == "full" then 1 else 0.7)
	local size = profile.bolt.size * scale
	local part = h.part
	part.Shape = if profile.bolt.shape == "shard" then Enum.PartType.Block else Enum.PartType.Ball
	part.Size = if profile.bolt.shape == "shard" then Vector3.new(size * 0.6, size * 0.6, size * 1.4) else Vector3.new(size, size, size)
	part.Color = rgb(profile.core)
	part.Transparency = 0.05
	part.CFrame = CFrame.lookAt(from, to)
	-- QC M4: no core flicker with Flashing effects off (or reduced motion).
	r.size, r.flicker, r.wobble = size, if V.flashing then profile.bolt.flicker else 0, profile.bolt.wobble
	r.color, r.glow = rgb(profile.core), rgb(profile.glow)
	h.a0.Position, h.a1.Position = Vector3.new(0, size * 0.45, 0), Vector3.new(0, -size * 0.45, 0)
	h.trail.Color = colorSeq(profile.glow, profile.trail)
	h.trail.Lifetime = profile.bolt.trailLife * (if fidelity == "full" then 1 else 0.6)
	h.trail.WidthScale = numSeq(1, 0)
	h.trail.Transparency = numSeq(0.1, 1)
	h.trail.Enabled = true
	if fidelity == "full" then
		h.bits.Texture = if profile.bolt.shape == "fireball" then FIRE else SPARKLE
		h.bits.Color = colorSeq(profile.glow, profile.trail)
		h.bits.Size = numSeq(size * 0.6, 0)
		h.bits.Lifetime = NumberRange.new(0.15, 0.3)
		h.bits.Speed = NumberRange.new(0.5, 2)
		h.bits.Acceleration = Vector3.zero
		h.bits.Rate = profile.bolt.sparks * V.b.particles
		h.bits.Enabled = true
		V.light(r, h, profile.glow, 8, 2)
	end
	r.onEnd, r.endA, r.endB = 1, profile, tierDef
end
-- An arrow: a stretched shaft with a pale vane trail (colour = the payload's / ammo tint).
function V.arrow(payload, fidelity)
	local from, to = payload.from, payload.to
	local distance = (to - from).Magnitude
	if distance < 0.5 or fidelity == "cull" or V.live.bolts >= V.b.bolts then return end
	local h = host(1)
	if not h then return end
	local r = start(K_BOLT, math.clamp(distance / 140, 0.08, 0.5))
	if not r then V.hosts.release(h) return end
	V.live.bolts += 1
	r.host, r.from, r.to, r.fidelity = h, from, to, fidelity
	local part = h.part
	part.Shape = Enum.PartType.Block
	part.Size = Vector3.new(0.14, 0.14, 2)
	part.Color = rgb(payload.color or "C49A6C")
	part.Transparency = 0
	part.CFrame = CFrame.lookAt(from, to)
	r.size, r.flicker, r.wobble = 0, 0, 0
	h.a0.Position, h.a1.Position = Vector3.new(0, 0.14, 0.9), Vector3.new(0, -0.14, 0.9)
	h.trail.Color = colorSeq("F4F1E6", payload.color or "FFD89A")
	h.trail.Lifetime = if fidelity == "full" then 0.18 else 0.1
	h.trail.WidthScale = numSeq(1, 0)
	h.trail.Transparency = numSeq(0.2, 1)
	h.trail.Enabled = true
	r.onEnd = 2
end
-- The cast: a glyph circle under the caster (outer ring = the school, inner
-- = the tier's catalyst rune) and a hand glow that ramps to the release.
function V.cast(spellId, weaponId, character, fidelity)
	local p = CV.spellProfile(spellId, Data)
	if not p or fidelity == "cull" then return end
	local class = if p.kind == "heal" then "heal" else (Held and Held.classOf and Held.classOf(Data.Items[weaponId or ""])) or "staff"
	if class ~= "wand" and class ~= "heal" then class = "staff" end
	local c = CV.CAST[class]
	local root = rootOf(character)
	if not root then return end
	local life = c.release + c.linger
	-- Hand glow.
	local hand = character:FindFirstChild(c.hand) or character:FindFirstChild("Right Arm") or root
	local h = host(1)
	if h then
		local r = start(K_HAND, life)
		if r then
			r.host, r.hand, r.release, r.linger, r.cls = h, hand, c.release, c.linger, class
			r.size = if fidelity == "full" then 0.9 else 0.6
			h.part.Shape = Enum.PartType.Ball
			h.part.Color = rgb(p.profile.cast.hand)
			h.part.Size = Vector3.new(0.1, 0.1, 0.1)
			if fidelity == "full" and V.light(r, h, p.profile.glow, 7, 0) then r.light = 2.5 end
			r.color = rgb(p.profile.cast.hand)
		else
			V.hosts.release(h)
		end
	end
	if fidelity ~= "full" or c.circle <= 0 or V.live.decals >= V.b.decals then return end
	local d = V.decals.acquire(1)
	if not d then return end
	local r = start(K_GLYPH, life)
	if not r then V.decals.release(d) return end
	V.live.decals += 1
	r.decal, r.follow, r.release, r.linger = d, root, c.release, c.linger
	r.spin = p.profile.cast.spin
	local radius = c.circle * p.tierDef.scale
	r.radius = radius
	dressDecal(d, true, radius * 2, radius * 2)
	local glyph = p.profile.cast.glyph
	d.base.BackgroundColor3, d.base.BackgroundTransparency = rgb(p.profile.deep), 0.75
	d.rim.Color, d.rim.Thickness, d.rim.Transparency = rgb(p.profile.glow), 4, 0.1
	local accent = CV.ELEMENTS[p.tierDef.accent]
	for i = 1, math.min(2, glyph.rings + p.tierDef.rings - 1) do
		local ring = d.rings[i]
		ring.frame.Size = UDim2.fromScale(0.78 - 0.2 * (i - 1), 0.78 - 0.2 * (i - 1))
		ring.stroke.Color = rgb(if i == 1 then accent.glow else p.profile.glow)
		ring.stroke.Thickness, ring.stroke.Transparency = 3, 0.15
	end
	for i = 1, math.min(CV.CONE_RAYS, glyph.spokes) do
		local spoke = d.spokes[i]
		spoke.Visible = true
		spoke.Rotation = (i - 1) * 180 / glyph.spokes
		spoke.Size = UDim2.new(0.92, 0, 0, 2)
		spoke.BackgroundColor3 = rgb(p.profile.core)
		spoke.BackgroundTransparency = 0.25
	end
	d.inner.Size, d.inner.BackgroundColor3, d.inner.BackgroundTransparency = UDim2.fromScale(0.22, 0.22), rgb(accent.core), 0.2
	-- Rune motes: the runes paying this cast (combat.client's supplies) burst at the release.
	r.onEnd, r.endA = 3, V.runeColors(spellId, weaponId)
	r.endB = p
	r.from = root.Position
	d.part.CFrame = CFrame.new(V.floorBelow(root.Position) + Vector3.new(0, CV.TELEGRAPH.HEIGHT, 0))
end
-- Colours of the runes that would pay for this cast (Runebinding pay plan), or nil.
function V.runeColors(spellId, weaponId)
	local spell = Data and Data.Spells and Data.Spells[spellId]
	if not (spell and RB and RB.payPlan and type(spell.costs) == "table") then return nil end
	local free = {}
	local weapon = Data.Items[weaponId or ""]
	local CS = Data.CombatStyles
	if weapon and type(weapon.magic) == "table" and CS and CS.elements then
		for _, element in ipairs(weapon.magic.elements or {}) do
			local e = CS.elements[element]
			if e then free[e.glyph] = true end
		end
	end
	local costs = {}
	for id, n in pairs(spell.costs) do if not free[id] then costs[id] = n end end
	if not next(costs) then return nil end
	local plan = RB.payPlan(costs, V.supplies)
	if not plan then return nil end
	local colors = {}
	for id in pairs(plan) do
		local rp = CV.runeProfile(id, Data)
		if rp then table.insert(colors, rp.color) end
	end
	return if #colors > 0 then colors else nil
end

------------------------------------------------------------------------------
-- Weapons: swing trails on the held item, hit sparks by material
------------------------------------------------------------------------------
-- The held item's blade: its longest part and that part's long axis.
function V.bladeOf(character)
	local model = character and character:FindFirstChild("HeldItem")
	if not model then return nil end
	local cached = V.heldCache[model]
	if cached then return cached.part, cached.half end
	local best, bestSize = nil, 0
	for _, part in ipairs(model:GetDescendants()) do
		if part:IsA("BasePart") then
			local s = part.Size
			local m = math.max(s.X, s.Y, s.Z)
			if m > bestSize then best, bestSize = part, m end
		end
	end
	if not best then return nil end
	local s = best.Size
	local half = if s.X >= s.Y and s.X >= s.Z then Vector3.new(s.X / 2, 0, 0) elseif s.Y >= s.Z then Vector3.new(0, s.Y / 2, 0) else Vector3.new(0, 0, s.Z / 2)
	V.heldCache[model] = {part = best, half = half}
	return best, half
end
function V.classOf(weaponId)
	local def = Data and Data.Items and Data.Items[weaponId or ""]
	return (Held and Held.classOf and Held.classOf(def)) or "sword"
end
function V.rarityOf(weaponId)
	local def = Data and Data.Items and Data.Items[weaponId or ""]
	return def and def.rarity or "Common"
end
-- A swing trail on `character`'s held item for weapon `weaponId`, timed to
-- the combo step's impact (click time = now).
-- remote = another player's swing seen through its hit: the trail plays at once, briefly.
function V.swing(character, weaponId, fidelity, remote)
	if fidelity == "cull" then return end
	local class = V.classOf(weaponId)
	local w = CV.WEAPONS[class]
	if not w or w.trail == "channel" then return end
	local now = os.clock()
	local step = 1
	if not remote then
		if w.window > 0 and now - V.combo.at <= w.window then step = V.combo.step % #w.impacts + 1 end
		V.combo.at, V.combo.step = now, step
	end
	local impact = if remote then 0.1 else (w.impacts[step] or w.impacts[1])
	if w.trail == "snap" then
		-- Bow: the string snaps at the loose (a puff ring at the bow hand).
		local hand = character:FindFirstChild("LeftHand") or character:FindFirstChild("Left Arm")
		if hand then V.delayed(impact, hand, "F4F1E6", fidelity) end
		return
	end
	if V.live.trails >= V.b.trails then return end
	local blade, half = V.bladeOf(character)
	if not blade then return end
	local t = V.trails.acquire(1)
	if not t then return end
	local look = CV.weaponLook(class, V.rarityOf(weaponId), false, Data)
	local r = start(K_TRAIL, impact + look.life + 0.05)
	if not r then V.trails.release(t) return end
	V.live.trails += 1
	r.trail, r.release = t, math.max(0, impact - 0.1)
	r.held = blade
	-- QC H1: the attachments stay on the pooled home part, which copies the
	-- blade's CFrame every frame (never parented into the replicated HeldItem).
	t.a0.Position, t.a1.Position = half, -half * 0.35
	t.home.CFrame = blade.CFrame
	t.trail.Color = colorSeq(look.edge, look.color)
	t.trail.Lifetime = look.life * (if fidelity == "full" then 1 else 0.6)
	t.trail.WidthScale = numSeq(if w.trail == "flick" then 0.6 else 1, 0)
	t.trail.LightEmission = if look.sparkle then 1 else 0.7
	t.trail.Enabled = false
	-- Heavy cleave: a ground crack + dust in front of the swing at the impact.
	if w.ground and fidelity == "full" then
		local root = rootOf(character)
		if root then
			r.onEnd, r.endA = 4, root.Position + root.CFrame.LookVector * 4
		end
	end
end
-- A snap puff at a body part after `delay` seconds (bow strings).
function V.delayed(delay, part, color, fidelity)
	local h = host(1)
	if not h then return end
	local r = start(K_HOST, delay + 0.4)
	if not r then V.hosts.release(h) return end
	r.host, r.follow, r.release, r.onEnd, r.color = h, part, delay, 5, rgb(color)
	r.fidelity = fidelity
	h.puff.Texture = SPARKLE
	h.puff.Color = colorSeq(color)
	h.puff.Size = numSeq(0.5, 0)
	h.puff.Transparency = numSeq(0, 1)
	h.puff.Lifetime = NumberRange.new(0.15, 0.3)
	h.puff.Speed = NumberRange.new(3, 6)
	h.puff.Acceleration = Vector3.zero
end
-- Hit sparks for a landed hit (material from the creature's rig).
function V.hitSparks(payload, fidelity)
	local model = payload.model
	local rig = typeof(model) == "Instance" and model:GetAttribute("CreatureRig") or nil
	local isPlayer = payload.pvp == true
	local m = CV.MATERIALS[CV.materialOf(rig, isPlayer)]
	local count = m.count * (if payload.crit then CV.CRIT.sparks else 1)
	local texture = if m.kind == "wisps" or m.kind == "spurt" then SPARKLE else SPARKLE
	V.burst(payload.position, m.colors[1], m.colors[2], count, m.speed, m.gravity, if m.kind == "wisps" then 0.7 else 0.4,
		if m.streak then 0.35 else 0.5, texture, if m.kind == "chips" then m.colors[2] else nil, if payload.crit and V.flashing then 2.5 else 0, fidelity)
	if payload.crit and fidelity ~= "cull" then
		-- Crit star: a gold ring and a short star burst.
		V.burst(payload.position, CV.CRIT.edge, CV.CRIT.color, 8, 16, 0, 0.3, 0.9, SPARKLE, nil, 0, fidelity)
		V.ring(payload.position - Vector3.new(0, 1, 0), 3, CV.CRIT.color, 0.3, fidelity)
	end
end

------------------------------------------------------------------------------
-- Telegraphs
------------------------------------------------------------------------------
-- The server time a warning resolves: a boss's §48 TelegraphAt when it
-- matches (re-times the decal to the server's own clock), else now + windup.
-- QC L1: only a boss near the warning qualifies, the payload's own boss
-- (MonsterId) first. Returns at, the boss model (or nil).
function V.resolveTime(windup, now, bossId, center)
	local guess = now + windup
	local best, bestGap, bestModel, bestOwn = guess, CV.TELEGRAPH.SYNC_TOLERANCE, nil, false
	for _, model in ipairs(CollectionService:GetTagged("IsleMonster")) do
		local at, w = model:GetAttribute("TelegraphAt"), model:GetAttribute("TelegraphWindup")
		if type(at) == "number" and type(w) == "number" and math.abs(w - windup) < 0.05 then
			local root = model.PrimaryPart
			local near = center == nil or (root ~= nil and (root.Position - center).Magnitude <= CV.TELEGRAPH.SYNC_RANGE)
			local own = bossId ~= nil and model:GetAttribute("MonsterId") == bossId
			local gap = math.abs(at - guess)
			if near and gap < CV.TELEGRAPH.SYNC_TOLERANCE and (bestModel == nil or (own and not bestOwn) or (own == bestOwn and gap < bestGap)) then
				best, bestGap, bestModel, bestOwn = at, gap, model, own
			end
		end
	end
	return best, bestModel
end
function V.serverNow()
	local ok, t = pcall(Workspace.GetServerTimeNow, Workspace) -- no closure: runs every frame a warning shows
	return if ok and type(t) == "number" then t else os.clock()
end

-- One telegraph record: {shape, tone, at, windup, decals = {..}, pool, center, kind, sig, resolved, flash, bossModel}
local function teleDecal(rec, round, sx, sz, cf)
	local d = V.teleDecals.acquire(2)
	if not d then
		rec.short = true
		return nil
	end
	dressDecal(d, round, sx, sz)
	d.part.CFrame = cf
	table.insert(rec.decals, d)
	return d
end
-- Returns the record, or nil when nothing was drawn (no claim: combat.client
-- draws its legacy part for that warning, QC H2 / H3).
function V.telegraph(payload)
	local shapeName = CV.shapeFor(payload.kind)
	local center = payload.center
	if not shapeName or typeof(center) ~= "Vector3" then return nil end
	local shape = CV.SHAPES[shapeName]
	local T = CV.TELEGRAPH
	local windup = math.clamp(tonumber(payload.windup) or 2, T.MIN_WINDUP, T.MAX_WINDUP)
	local now = V.serverNow()
	local sig = CV.signatureFor(V.sigIndex, payload.boss, payload.name)
	local tone = shape.tone
	local outer = if sig then "lethal" else "danger"
	if tone == "danger" then tone = outer end
	local at, bossModel = V.resolveTime(windup, now, payload.boss, center)
	local rec = {shape = shapeName, tone = tone, at = at, windup = windup, decals = {}, pool = V.teleDecals, center = center, bossModel = bossModel,
		kind = payload.kind, sig = sig, resolved = nil, born = os.clock(), radius = 0, fillColor = rgb(CV.TONES[tone].fill)}
	local base = CFrame.new(center + Vector3.new(0, T.HEIGHT, 0))
	local ux, uz = tonumber(payload.ux), tonumber(payload.uz)
	local yaw = if ux and uz then math.atan2(-ux, -uz) else 0
	local oriented = base * CFrame.Angles(0, yaw, 0)
	if shape.geometry == "circle" then
		local radius = math.clamp(tonumber(payload.radius) or 8, 2, 60)
		rec.radius = radius
		local d = teleDecal(rec, true, radius * 2, radius * 2, base)
		if d then toneBase(d, tone, 0.6) end
	elseif shape.geometry == "safe" then
		local radius = math.clamp(tonumber(payload.radius) or 8, 2, 60)
		rec.radius = radius
		local outerR = radius + 14
		local d = teleDecal(rec, true, outerR * 2, outerR * 2, base)
		if d then
			toneBase(d, outer, 0.62)
			d.fill.BackgroundTransparency = 1
			d.fill.Size = UDim2.fromScale(1, 1)
			d.fillRim.Color, d.fillRim.Transparency, d.fillRim.Thickness = rgb(CV.TONES[outer].edge), 0.1, 6
			local safe = CV.TONES.safe
			local frac = radius / outerR
			d.inner.Size = UDim2.fromScale(frac, frac)
			d.inner.BackgroundColor3, d.inner.BackgroundTransparency = rgb(safe.fill), 0.35
			d.innerRim.Color, d.innerRim.Transparency, d.innerRim.Thickness = rgb(safe.edge), 0, 5
			-- Safe pattern: concentric rings inside the shelter.
			for i = 1, 2 do
				local ring = d.rings[i]
				ring.frame.Size = UDim2.fromScale(frac * (0.7 - 0.3 * (i - 1)), frac * (0.7 - 0.3 * (i - 1)))
				ring.stroke.Color, ring.stroke.Transparency, ring.stroke.Thickness = rgb(safe.edge), 0.2, 3
			end
			rec.frac = frac
		end
	elseif shape.geometry == "cone" then
		local length = math.clamp(tonumber(payload.length) or T.CONE_LENGTH, 4, 80)
		local angle = math.clamp(tonumber(payload.angle) or T.CONE_ANGLE, 10, 180)
		rec.radius = length
		local d = teleDecal(rec, false, length * 2, length * 2, oriented)
		if d then
			toneBase(d, tone, 1)
			d.rim.Transparency = 1
			d.rays = CV.coneRays(angle)
			for i, ray in ipairs(d.rays) do
				local spoke = d.spokes[i]
				spoke.Visible = true
				spoke.BackgroundColor3 = rgb(CV.TONES[tone].fill)
				spoke.BackgroundTransparency = 0.45
				spoke.Rotation = ray.deg
			end
		end
	elseif shape.geometry == "rect" then
		local width = math.clamp(tonumber(payload.width) or T.LINE_WIDTH, 1, 40)
		local length = math.clamp(tonumber(payload.length) or T.LINE_LENGTH, 4, 120)
		local d = teleDecal(rec, false, width, length, oriented * CFrame.new(0, 0, -length / 2))
		if d then
			toneBase(d, tone, 0.6)
			d.fill.AnchorPoint, d.fill.Position = Vector2.new(0.5, 1), UDim2.fromScale(0.5, 1)
			if shape.core then
				local spoke = d.spokes[1]
				spoke.Visible, spoke.Rotation = true, 0
				spoke.Size = UDim2.new(0, 3, 1, 0)
				spoke.BackgroundColor3, spoke.BackgroundTransparency = rgb(CV.TONES[tone].edge), 0.2
			end
		end
	elseif shape.geometry == "cross" then
		local width = math.clamp(tonumber(payload.width) or 6, 1, 40)
		local length = math.clamp(tonumber(payload.length) or 40, 4, 120)
		for arm = 1, 2 do
			local d = teleDecal(rec, false, if arm == 1 then width else length, if arm == 1 then length else width, oriented)
			if d then toneBase(d, tone, 0.6) end
		end
		rec.cross = true
	elseif shape.geometry == "half" then
		local d = teleDecal(rec, false, T.HALF_WIDTH, T.HALF_DEPTH, oriented * CFrame.new(0, 0, -T.HALF_DEPTH / 2))
		if d then
			toneBase(d, tone, 0.6)
			d.fill.AnchorPoint, d.fill.Position = Vector2.new(0.5, 1), UDim2.fromScale(0.5, 1)
		end
	end
	if rec.short or #rec.decals == 0 then
		-- A full warning pool: hand back what we took; the legacy part draws it instead.
		for _, d in ipairs(rec.decals) do
			hideDecal(d)
			V.teleDecals.release(d)
		end
		return nil
	end
	if shape.ripples then rec.ripples = true end
	table.insert(V.tele, rec)
	if sig then V.signature(sig, rec, false) end
	return rec
end
-- Lattice tiles: a charged tile (server Neon, in the danger hue) gets a cell
-- decal that fills to the boss's TelegraphAt; it flashes when the tile goes
-- dark at the strike. QC H3: one pool per arena, sized to its tiles, never
-- evicting; tiles beyond the tier's cull are left to the server's Neon.
function V.tilePool(part)
	local arena = part.Parent
	if not arena then return nil end
	local pool = V.tilePools[arena]
	if not pool then
		local count = 0
		for _, child in ipairs(arena:GetChildren()) do
			if string.sub(child.Name, 1, 5) == "Tile_" then count += 1 end
		end
		pool = CV.newPool(function() return makeDecal(V.folder) end, math.max(1, count), false)
		V.tilePools[arena] = pool
		arena.AncestryChanged:Connect(function()
			if arena.Parent == nil and V.tilePools[arena] == pool then V.tilePools[arena] = nil end
		end)
	end
	return pool
end
function V.tileOn(part)
	if V.tileParts[part] then return end
	if (part.Position - camPos()).Magnitude > V.b.cull then return end
	local pool = V.tilePool(part)
	local d = pool and pool.acquire(2)
	if not d then return end
	local size = part.Size
	dressDecal(d, false, size.X - 0.3, size.Z - 0.3)
	toneBase(d, "danger", 0.3) -- QC M6: opaque enough to read on any floor
	d.part.CFrame = CFrame.new(part.Position + Vector3.new(0, size.Y / 2 + CV.TELEGRAPH.HEIGHT, 0))
	local now = V.serverNow()
	local at, windup, boss = now + 2.5, 2.5, nil
	local best = math.huge
	for _, model in ipairs(CollectionService:GetTagged("IsleMonster")) do
		local t, w = model:GetAttribute("TelegraphAt"), model:GetAttribute("TelegraphWindup")
		local root = model.PrimaryPart
		if type(t) == "number" and type(w) == "number" and t > now and root then
			local gap = (root.Position - part.Position).Magnitude
			if gap < best and gap < 80 then best, at, windup, boss = gap, t, w, model end
		end
	end
	local rec = {shape = "tiles", tone = "danger", at = at, windup = windup, decals = {d}, pool = pool, center = part.Position, kind = "tiles",
		born = os.clock(), tile = part, bossModel = boss, radius = math.max(size.X, size.Z) / 2, fillColor = rgb(CV.TONES.danger.fill)}
	V.tileParts[part] = rec
	table.insert(V.tele, rec)
end
-- QC M7: a tile going dark before its strike time (a lair ending, restoreTiles) only fades.
function V.tileOff(part)
	local rec = V.tileParts[part]
	if not rec then return end
	V.tileParts[part] = nil
	if rec.resolved then return end
	if V.serverNow() >= rec.at - 0.4 then V.resolve(rec) else V.cancel(rec) end
end
-- QC L4: a weak set of watched tiles (one connection each).
V.watched = setmetatable({}, {__mode = "k"})
function V.watchTile(part)
	if V.watched[part] or not part:IsA("BasePart") or not string.match(part.Name, "^Tile_%d+$") then return end
	V.watched[part] = true
	part:GetPropertyChangedSignal("Material"):Connect(function()
		if V.failed then return end
		if part.Material == Enum.Material.Neon then V.tileOn(part) else V.tileOff(part) end
	end)
	if part.Material == Enum.Material.Neon then V.tileOn(part) end
end
-- QC M1: after a tier rebuild, re-draw every tile that is still charged.
function V.rescanTiles()
	for part in pairs(V.watched) do
		if part.Parent and part.Material == Enum.Material.Neon then V.tileOn(part) end
	end
end
-- The strike: flash (or the calm swell with Flashing effects off), shake
-- when you stand in it, the signature's strike, then the decal fades.
function V.resolve(rec)
	rec.resolved = os.clock()
	local fl = V.flashing and rec.resolved - V.lastFlash >= CV.FLASH_GAP
	if fl then V.lastFlash = rec.resolved end
	rec.flash = if fl then V.HOT else V.CALM
	if rec.sig then V.signature(rec.sig, rec, true) end
	local root = rootOf(player.Character)
	if root and CV.shakeAllowed(V.reduced) and rec.radius > 0 and (root.Position - rec.center).Magnitude <= rec.radius + 2 then
		V.shake(CV.SHAKE.bossStrike.amp, CV.SHAKE.bossStrike.time)
	end
end
V.HOT, V.CALM = CV.impactFlash(true), CV.impactFlash(false)
-- QC M7: the boss died / despawned / dropped its warning: fade quietly
-- (no strike flash, no shake, no signature).
function V.cancel(rec)
	rec.resolved = os.clock()
	rec.flash = V.CALM
	rec.cancelled = true
end
-- A boss death fades every unresolved warning near it.
function V.cancelNear(position, range)
	for _, rec in ipairs(V.tele) do
		if not rec.resolved and (rec.center - position).Magnitude <= range then V.cancel(rec) end
	end
end
function V.bossStrike(payload)
	local center = payload.center
	if typeof(center) ~= "Vector3" then return end
	local matched = false
	for _, rec in ipairs(V.tele) do
		if not rec.resolved then
			if rec.kind == "tiles" and payload.kind == "ring" and (rec.center - center).Magnitude < 40 and V.serverNow() >= rec.at - 0.4 then
				V.resolve(rec); matched = true
			elseif rec.kind == payload.kind and (rec.center - center).Magnitude < 2 then
				V.resolve(rec); matched = true
				break
			end
		end
	end
	if not matched then
		local tone = CV.TONES[if payload.kind == "safe" then "safe" else "danger"]
		V.burst(center + Vector3.new(0, 1, 0), tone.fill, tone.edge, 14, 14, 10, 0.5, 0.8, SPARKLE, tone.deep, if V.flashing then 3 else 0,
			fidelityAt(center, nil))
	end
end
-- Boss signature: the intro while the warning builds (strike = false) and
-- the strike (strike = true). Short: CV.SIGNATURE_TIME.
function V.signature(sig, rec, strike)
	local center = rec.center
	local color = sig.color
	local radius = math.max(rec.radius, 6)
	local motif = sig.motif
	local fidelity = fidelityAt(center, nil)
	if fidelity == "cull" then return end
	local life = if strike then CV.SIGNATURE_TIME else math.min(rec.windup, 1.2)
	local count = if strike then 22 else 8
	local h = host(2)
	if not h then return end
	local r = start(K_HOST, life + 0.2, 2)
	if not r then V.hosts.release(h) return end
	r.host = h
	local part = h.part
	part.Shape = Enum.PartType.Block
	part.Transparency = 1
	part.Size = Vector3.new(radius * 2, 0.4, radius * 2)
	part.CFrame = CFrame.new(center + Vector3.new(0, 0.5, 0))
	local bits = h.bits
	bits.Shape = Enum.ParticleEmitterShape.Cylinder
	bits.ShapeStyle = Enum.ParticleEmitterShapeStyle.Surface
	bits.ShapeInOut = Enum.ParticleEmitterShapeInOut.Outward
	bits.Texture = if motif == "pillars" then FIRE elseif motif == "shroud" or motif == "eclipse" or motif == "rift" then SMOKE else SPARKLE
	local main, second = color, "FFFFFF"
	local speed, gravity, size = 8, 0, 1.2
	if motif == "pillars" then main, second, speed, gravity, size = "FF7A3D", "FFE08A", 16, -12, 1.6
	elseif motif == "wisps" then main, second, speed, gravity, size = "BFEFFF", color, 3, -2, 0.9
	elseif motif == "volley" then main, second, speed, gravity, size = "2C2140", "9FF5FF", 30, 0, 0.6
	elseif motif == "shroud" then main, second, speed, gravity, size = "17131C", color, -6, 0, 2.6
	elseif motif == "quake" then main, second, speed, gravity, size = "D9D2C0", "8C8577", 18, 50, 0.9
	elseif motif == "sigils" then main, second, speed, gravity, size = "FFD86B", color, 2, -3, 1.4
	elseif motif == "storm" then main, second, speed, gravity, size = "E6F6FF", "8FB8FF", 22, 0, 0.7
	elseif motif == "eclipse" then main, second, speed, gravity, size = "2C2140", "FFD86B", 4, -1, 3
	elseif motif == "thorns" then main, second, speed, gravity, size = "6BBF59", "3F6E2E", 14, 30, 1.1
	elseif motif == "rift" then main, second, speed, gravity, size = "B48CFF", "241C38", 6, -4, 1.8
	elseif motif == "tide" then main, second, speed, gravity, size = "7FD6C8", "E3F6FF", 12, 18, 1.2
	elseif motif == "gaze" then main, second, speed, gravity, size = "5FA8D3", "FFFFFF", 2, 0, 1.5 end
	-- Flashing off: the storm's lightning keeps a steady glow (no flicker texture swap, no light).
	bits.Color = colorSeq(main, second)
	bits.Size = numSeq(size, size * 0.3)
	bits.Transparency = numSeq(if strike then 0 else 0.3, 1)
	bits.Lifetime = NumberRange.new(life * 0.6, life)
	bits.Speed = NumberRange.new(math.abs(speed) * 0.6, math.abs(speed))
	bits.Acceleration = Vector3.new(0, -gravity, 0)
	bits.SpreadAngle = Vector2.new(if motif == "pillars" or motif == "thorns" then 8 else 40, if motif == "pillars" or motif == "thorns" then 8 else 40)
	bits:Emit(CV.count(count, V.b, fidelity))
	if strike and V.flashing and fidelity == "full" then V.light(r, h, second, radius + 8, 4) end
	if strike and fidelity == "full" then V.ring(center, radius + 2, color, 0.6, fidelity) end
end
-- Steps the telegraphs (called from the one step; no allocation).
local function stepTelegraphs(now, clock)
	local T = CV.TELEGRAPH
	for i = #V.tele, 1, -1 do
		local rec = V.tele[i]
		local progress = CV.fillAt(now, rec.at, rec.windup)
		local done = false
		if rec.resolved then
			local fl = rec.flash
			local k = (clock - rec.resolved) / math.max(fl.hold, 0.01)
			if k >= 1 then
				done = true
			else
				for _, d in ipairs(rec.decals) do
					local white = if fl.white > 0 then fl.white * math.max(0, 1 - (clock - rec.resolved) / fl.decay) else 0
					d.base.BackgroundTransparency = math.clamp(0.25 + 0.75 * k, 0, 1)
					d.fill.BackgroundTransparency = math.clamp(0.1 + 0.9 * k, 0, 1)
					if white > 0 then d.base.BackgroundColor3 = rec.fillColor:Lerp(WHITE, white) end
					d.rim.Transparency = k
				end
			end
		elseif rec.bossModel ~= nil and (rec.bossModel.Parent == nil or rec.bossModel:GetAttribute("Dead") == true
			or rec.bossModel:GetAttribute("Despawn") == true or rec.bossModel:GetAttribute("TelegraphAt") == nil) then
			-- QC M7: its boss died, despawned or dropped the warning: fade, no strike.
			V.cancel(rec)
		elseif progress >= 1 and now > rec.at + 0.25 then
			-- The strike event never came (out of range, lost): resolve on time.
			V.resolve(rec)
		else
			local pulse = CV.urgency(progress, clock - rec.born, V.reduced, V.flashing)
			for _, d in ipairs(rec.decals) do
				d.rim.Transparency = 0.45 - 0.45 * pulse
				if rec.shape == "safe" then
					-- The danger closes in from the rim onto the shelter's edge.
					local s = 1 - (1 - (rec.frac or 0.5)) * progress
					d.fill.Size = UDim2.fromScale(s, s)
				elseif rec.shape == "cone" and d.rays then
					for k, ray in ipairs(d.rays) do
						local spoke = d.spokes[k]
						local len = 0.5 * progress
						local rad = math.rad(ray.deg)
						spoke.Size = UDim2.fromScale(ray.width * len, len)
						spoke.Position = UDim2.fromScale(0.5 + math.sin(rad) * len / 2, 0.5 - math.cos(rad) * len / 2)
					end
				elseif rec.shape == "line" or rec.shape == "beam" or rec.shape == "half" then
					d.fill.Size = UDim2.fromScale(1, progress)
				elseif rec.shape == "cross" then
					d.fill.Size = if d.part.Size.X < d.part.Size.Z then UDim2.fromScale(1, progress) else UDim2.fromScale(progress, 1)
				else
					d.fill.Size = UDim2.fromScale(progress, progress)
				end
				if rec.ripples and not V.reduced then
					local ripple = ((clock - rec.born) * 0.8) % 1
					d.rings[2].frame.Size = UDim2.fromScale(ripple, ripple)
					d.rings[2].stroke.Transparency = 0.3 + 0.7 * ripple
				end
			end
		end
		if done then
			for _, d in ipairs(rec.decals) do
				hideDecal(d)
				rec.pool.release(d)
			end
			local n = #V.tele
			V.tele[i] = V.tele[n]
			V.tele[n] = nil
			local tile = rec.tile
			if tile then
				if V.tileParts[tile] == rec then V.tileParts[tile] = nil end
				-- QC L4: a tile charged again while this cell faded gets its own cell now.
				if tile.Parent and tile.Material == NEON and V.tileParts[tile] == nil then V.tileOn(tile) end
			end
		end
	end
end

------------------------------------------------------------------------------
-- Feedback: screen shake (off under reduced motion), death dissolve
------------------------------------------------------------------------------
function V.shake(amp, time)
	if not CV.shakeAllowed(V.reduced) then return end
	local now = os.clock()
	local left = math.max(0, V.shakeUntil - now)
	V.shakeAmp = math.min(CV.SHAKE.max, math.max(amp, V.shakeAmp * left / math.max(V.shakeTime, 0.01)))
	V.shakeTime, V.shakeUntil = time, now + time
end
function V.death(payload)
	local position = payload.position
	local scale = if payload.boss then CV.DEATH.bossScale else 1
	local life = CV.deathTime(V.reduced)
	local fidelity = fidelityAt(position, nil)
	local color = payload.color or "C9F2FF"
	V.burst(position, color, "FFFFFF", math.floor(CV.DEATH.motes * scale), 3 * scale, -CV.DEATH.rise / life, life, 0.6 * scale, SPARKLE, color, 0, fidelity)
	V.ring(V.floorBelow(position), 3 * scale, color, life, fidelity)
end

------------------------------------------------------------------------------
-- The step: every live effect, no tables / closures / instances made here.
-- >>> STEP
------------------------------------------------------------------------------
function V.step()
	local clock = os.clock()
	for i = #V.active, 1, -1 do
		local r = V.active[i]
		local t = clock - r.t0
		local k = if r.life > 0 then t / r.life else 1
		local kind = r.kind
		if kind == K_BOLT then
			local h = r.host
			local a = math.clamp(k, 0, 1)
			local pos = r.from:Lerp(r.to, a)
			if r.wobble > 0 then pos += Vector3.new(0, math.sin(t * 40) * r.wobble, 0) end
			h.part.CFrame = CFrame.lookAt(pos, r.to)
			if r.flicker > 0 then
				local f = 0.5 + 0.5 * math.sin(t * r.flicker * 6.283)
				h.part.Transparency = 0.05 + 0.25 * f
				if r.light > 0 then h.light.Brightness = r.light * (0.6 + 0.4 * f) end
			end
		elseif kind == K_HOST then
			if r.light > 0 then r.host.light.Brightness = r.light * math.max(0, 1 - k * 2.5) end
			if r.follow and r.onEnd == 5 and t >= r.release then
				-- Bow string snap at the loose.
				r.onEnd = 0
				local h = r.host
				h.part.CFrame = r.follow.CFrame
				h.puff:Emit(if r.fidelity == "full" then 4 else 1)
			end
		elseif kind == K_DECAL then
			local d = r.decal
			d.base.BackgroundTransparency = r.alpha + (1 - r.alpha) * math.clamp(k * k, 0, 1)
			d.rim.Transparency = 0.3 + 0.7 * math.clamp(k, 0, 1)
		elseif kind == K_RING then
			local d = r.decal
			local s = math.clamp(k, 0, 1)
			d.rings[1].frame.Size = UDim2.fromScale(s, s)
			d.rings[1].stroke.Transparency = s
		elseif kind == K_GLYPH then
			local d = r.decal
			local g = if t <= r.release then (t / math.max(r.release, 0.01)) else 1
			local fade = if t <= r.release then 0 else (t - r.release) / math.max(r.linger, 0.01)
			local pos = if r.follow and r.follow.Parent then r.follow.Position else r.from
			local spin = if V.reduced then 0 else r.spin * t
			d.part.CFrame = CFrame.new(pos.X, d.part.CFrame.Position.Y, pos.Z) * CFrame.Angles(0, spin, 0)
			d.part.Size = Vector3.new(r.radius * 2 * (0.4 + 0.6 * g), 0.05, r.radius * 2 * (0.4 + 0.6 * g))
			d.rim.Transparency = math.clamp(0.6 - 0.6 * g + fade, 0, 1)
			d.base.BackgroundTransparency = math.clamp(0.85 - 0.15 * g + fade, 0, 1)
			if r.onEnd == 3 and t >= r.release then
				r.onEnd = 0
				V.releaseBurst(r)
			end
		elseif kind == K_TRAIL then
			-- QC H1: the home part follows the blade (copied each frame); a
			-- blade that left the world ends the trail at once.
			local tr = r.trail
			local blade = r.held
			if blade == nil or blade.Parent == nil then
				tr.trail.Enabled = false
				r.life = t
			else
				tr.home.CFrame = blade.CFrame
				local on = t >= r.release
				if tr.trail.Enabled ~= on and t < r.life - 0.04 then tr.trail.Enabled = on end
			end
			if r.onEnd == 4 and t >= r.release + 0.1 then
				r.onEnd = 0
				V.groundDecal("crack", V.floorBelow(r.endA), 2.4, 1.6, "full")
				V.burst(r.endA, "D8CBB5", "8C7A6B", 10, 9, 35, 0.5, 0.6, SMOKE, "8C7A6B", 0, "full")
			end
		elseif kind == K_HAND then
			local h = r.host
			local g = CV.castGlow(r.cls, t)
			local hand = r.hand
			if hand and hand.Parent then h.part.CFrame = hand.CFrame end
			local s = 0.1 + r.size * g
			h.part.Size = Vector3.new(s, s, s)
			h.part.Transparency = 1 - 0.85 * g
			if r.light > 0 then h.light.Brightness = r.light * g end
		end
		if t >= r.life then
			-- Release first, then spawn the landing (a spawn may recycle pooled objects).
			local onEnd, endA, endB, to, fidelity = r.onEnd, r.endA, r.endB, r.to, r.fidelity
			V.finish(i, false)
			if onEnd == 1 then V.spellImpact(endA, endB, to, fidelity)
			elseif onEnd == 2 then V.burst(to, "F4F1E6", "C49A6C", 4, 6, 20, 0.3, 0.3, SPARKLE, nil, 0, fidelity) end
		end
	end
	if #V.tele > 0 then stepTelegraphs(V.serverNow(), clock) end
	if V.pendingKey ~= nil and #V.tele == 0 then V.applyTier(V.pendingKey) end
end
-- <<< STEP
-- The cast's release: the glyph flares and the paying runes burst as motes.
function V.releaseBurst(r)
	local p = r.endB
	local pos = r.decal.part.CFrame.Position + Vector3.new(0, 0.6, 0)
	V.burst(pos, p.profile.core, p.profile.glow, math.floor(8 * p.tierDef.sparks), 7, -6, 0.5, 0.45, SPARKLE, nil, if V.flashing then 1.5 else 0, "full")
	local colors = r.endA
	if colors then
		for _, c in ipairs(colors) do V.burst(pos, c, c, 4, 5, -8, 0.6, 0.5, SPARKLE, nil, 0, "full") end
	end
end
-- Camera shake: added after the camera script each frame (never accumulates).
function V.cameraStep()
	local now = os.clock()
	if now >= V.shakeUntil or V.reduced then return end
	local camera = Workspace.CurrentCamera
	if not camera then return end
	local a = V.shakeAmp * (V.shakeUntil - now) / math.max(V.shakeTime, 0.01)
	camera.CFrame = camera.CFrame * CFrame.new((math.random() - 0.5) * a, (math.random() - 0.5) * a, 0)
end

------------------------------------------------------------------------------
-- Wiring
------------------------------------------------------------------------------
function V.onFx(kind, payload)
	if type(payload) ~= "table" then return end
	V.events += 1
	if kind == "projectile" then
		local from, to = payload.from, payload.to
		if typeof(from) ~= "Vector3" or typeof(to) ~= "Vector3" then return end
		local fidelity = fidelityAt(to, payload.attacker)
		if payload.style == "ranged" then
			V.arrow(payload, fidelity)
		else
			local p = CV.spellProfile(payload.spell, Data)
			local profile = if p then p.profile else CV.ELEMENTS.Arcane
			V.bolt(payload, profile, p and p.tierDef or CV.TIERS.Dart, fidelity)
			-- Another player's cast: a low-fidelity hand flash at their end.
			if payload.attacker ~= player.UserId and fidelity ~= "cull" then
				V.burst(from, profile.cast.hand, profile.glow, 4, 3, 0, 0.3, 0.5, SPARKLE, nil, 0, fidelity)
			end
		end
	elseif kind == "hit" and typeof(payload.position) == "Vector3" and not payload.miss then
		local fidelity = fidelityAt(payload.position, payload.attacker)
		if payload.style == "magic" then return end -- the bolt's impact covers magic hits
		V.hitSparks(payload, fidelity)
		-- QC L2: your own swing's camera kick is animate.client.lua's (one shake source per swing).
		if payload.attacker == player.UserId then
			V.lastOwnHit = os.clock()
		elseif payload.attacker and fidelity ~= "cull" and payload.style == "melee" then
			local attacker = Players:GetPlayerByUserId(payload.attacker)
			if attacker and attacker.Character then V.swing(attacker.Character, attacker:GetAttribute("HeldItem"), fidelity, true) end
		end
	elseif kind == "snare" then
		local model = payload.model
		local position = payload.position
		if typeof(model) == "Instance" and model:IsA("Model") and model.Parent then
			local cf, size = model:GetBoundingBox()
			position = cf.Position - Vector3.new(0, size.Y / 2, 0)
		end
		if typeof(position) ~= "Vector3" then return end
		local fidelity = fidelityAt(position, payload.attacker)
		local profile = CV.ELEMENTS.Bind
		V.burst(position, profile.core, profile.glow, 10, 6, 20, 0.6, 0.6, SPARKLE, profile.deep, 0, fidelity)
		V.groundDecal("vine", position, 3.5, math.clamp(tonumber(payload.duration) or 5, 0.5, 15), fidelity)
	elseif kind == "heal" then
		local root = rootOf(player.Character)
		if root then
			local profile = CV.ELEMENTS.Vita
			V.burst(root.Position - Vector3.new(0, 1.5, 0), profile.core, profile.glow, 12, 4, -6, 0.9, 0.5, SPARKLE, nil, 0, "full")
			V.groundDecal("bloom", V.floorBelow(root.Position), 2.6, 2, "full")
		end
	elseif kind == "teleport" then
		local root = rootOf(player.Character)
		if root then
			local profile = CV.ELEMENTS.Crown
			V.burst(root.Position, profile.core, profile.glow, 16, 10, -4, 0.6, 0.7, SPARKLE, nil, if V.flashing then 4 else 0, "full")
			V.ring(V.floorBelow(root.Position), 6, profile.glow, 0.5, "full")
		end
	elseif kind == "death" and typeof(payload.position) == "Vector3" then
		V.death(payload)
		-- QC M7: a boss that dies takes its unresolved warnings with it (no strike).
		if payload.boss then V.cancelNear(payload.position, CV.TELEGRAPH.SYNC_RANGE) end
	elseif kind == "hurt" then
		local _, humanoid = rootOf(player.Character), player.Character and player.Character:FindFirstChildOfClass("Humanoid")
		local max = humanoid and humanoid.MaxHealth or 100
		local heavy = (tonumber(payload.amount) or 0) >= max * 0.2
		local s = if heavy then CV.SHAKE.heavyHurt else CV.SHAKE.hurt
		V.shake(s.amp, s.time)
	elseif kind == "telegraph" then
		-- QC H2 / H3: claim what we drew; combat.client draws anything unclaimed.
		if V.telegraph(payload) then CV.claim(CV.telegraphKey(payload), os.clock()) end
	elseif kind == "bossStrike" then
		V.bossStrike(payload)
	end
end
-- combat.client.lua's cues: ("cast", spellId, weaponId) and ("swing", style, weaponId).
function V.onCue(kind, a, b)
	local character = player.Character
	if kind == "cast" then
		V.weapon = b
		V.cast(a, b, character, "full")
	elseif kind == "swing" then
		V.weapon = b
		if character then V.swing(character, b, "full") end
	end
end
function V.acceptSnapshot(state)
	local depth = type(state) == "table" and state.depth
	local c = type(depth) == "table" and depth.combat
	if type(c) ~= "table" then return end
	if type(c.supplies) == "table" then V.supplies = c.supplies end
	if type(c.weapon) == "string" then V.weapon = c.weapon end
end

-- QC H2: any error turns the layer off for good: the attribute goes false at
-- once (combat.client.lua's legacy visuals return), pooled parts are parked.
function V.fail(problem)
	if V.failed then return end
	V.failed = true
	V.problem = tostring(problem)
	player:SetAttribute("IsleCombatVfx", false)
	pcall(function()
		for _, rec in ipairs(V.tele) do for _, d in ipairs(rec.decals) do d.gui.Enabled = false end end
		if V.folder then V.folder:Destroy() end
	end)
	table.clear(V.active)
	table.clear(V.tele)
	warn("[IsleCombatVfx] disabled after an error: " .. V.problem)
end
function V.safeFx(kind, payload)
	if V.failed then return end
	local ok, problem = pcall(V.onFx, kind, payload)
	if not ok then V.fail(problem) end
end
function V.safeCue(kind, a, b)
	if V.failed then return end
	local ok, problem = pcall(V.onCue, kind, a, b)
	if not ok then V.fail(problem) end
end
function V.safeStep()
	if V.failed then return end
	local ok, problem = pcall(V.step)
	if not ok then V.fail(problem) end
end
function V.safeContext()
	if V.failed then return end
	local ok, problem = pcall(V.readContext)
	if not ok then V.fail(problem) end
end

V.readContext()
V.sigIndex = if Data then CV.signatureIndex(Data) else {byBoss = {}, byName = {}}
for _, name in ipairs({CV.REDUCED_ATTR, CV.FLASHING_ATTR, CV.GRAPHICS_ATTR}) do
	player:GetAttributeChangedSignal(name):Connect(V.safeContext)
end
local cue = ReplicatedStorage:FindFirstChild("IsleCombatCueLocal")
if not cue then
	cue = Instance.new("BindableEvent")
	cue.Name = "IsleCombatCueLocal"
	cue.Parent = ReplicatedStorage
end
cue.Event:Connect(V.safeCue)
local fx = ReplicatedStorage:WaitForChild("IsleCombatFx")
fx.OnClientEvent:Connect(V.safeFx)
RunService.RenderStepped:Connect(V.safeStep)
if RunService.BindToRenderStep then
	RunService:BindToRenderStep("IsleCombatShake", Enum.RenderPriority.Camera.Value + 1, V.cameraStep)
end
task.spawn(function()
	local updates = ReplicatedStorage:WaitForChild("IsleUpdate", 60)
	if updates and updates:IsA("RemoteEvent") then updates.OnClientEvent:Connect(V.acceptSnapshot) end
end)
task.spawn(function()
	local channel = ReplicatedStorage:WaitForChild("IsleSnapshotLocal", 60)
	if channel and channel:IsA("BindableEvent") and channel.Event then channel.Event:Connect(V.acceptSnapshot) end
end)
-- Lattice tiles (lair / raid arenas are built on demand).
Workspace.DescendantAdded:Connect(function(object)
	if not V.failed and string.sub(object.Name, 1, 5) == "Tile_" then V.watchTile(object) end
end)
task.defer(function()
	for _, object in ipairs(Workspace:GetDescendants()) do
		if string.sub(object.Name, 1, 5) == "Tile_" then V.watchTile(object) end
	end
end)

-- Test / tooling handle (no gameplay effect).
do
	local api = Instance.new("BindableFunction")
	api.Name = "IsleCombatVfxApi"
	api.OnInvoke = function(method)
		if method == "state" then return V end
		return nil
	end
	api.Parent = player
end
-- QC H2: announce the layer only once everything above is wired.
player:SetAttribute("IsleCombatVfx", true)
