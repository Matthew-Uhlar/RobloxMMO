--!nocheck
-- Aether Isles UI theme ("Skyforge"): one shared visual language for every
-- client script (atlas, HUD, satchel, hotbar, Wayfinder, combat HUD).
-- ReplicatedStorage.AetherUiTheme. See docs/DEPTH-CONTRACT.md §29.
--
--   Tokens     Theme.hex / Theme.color (palette), Theme.font, Theme.text (type
--              scale), Theme.space, Theme.rarity(rarity) → {hex, color, rank}
--   Components Theme.frame (ornate 9-slice panel), Theme.slot / Theme.setSlot
--              (item slot: icon + rarity border + stack count + cooldown sweep),
--              Theme.icon (§52 procedural vector item icon, cached), Theme.tooltip /
--              Theme.showTooltip (item lore card), Theme.button / Theme.tone,
--              Theme.tabs / Theme.selectTab, Theme.bar / Theme.setBar
--   §61 kit    Theme.shell, Theme.card, Theme.statRow, Theme.progress, Theme.confirm,
--              Theme.toast, Theme.emptyState, Theme.loading, Theme.fit / Theme.place,
--              Theme.tween / Theme.press / Theme.open / Theme.close / Theme.show,
--              Theme.countUp, Theme.shimmer, Theme.rarityPips, Theme.attachLore
--              (see the §61 section near the end of this file)
--   Pure       Theme.lore(def, ctx) (tooltip lines), Theme.itemActions(def, ctx)
--              (context menu → server verbs), Theme.hudLayout(w, h, opts) (HUD
--              lanes, incl. the bottom-centre hotbar gap), Theme.hotbarStyle()
--              (STYLE table for hotbar.client.lua), Theme.isleClock(t, Data),
--              Theme.WorldMap (warp map tiles), Theme.sortItems, Theme.MapArt (§32)
-- Everything here builds from Frames, UIStroke, UIGradient and UICorner (no
-- uploaded images), so it renders identically in Studio and in the headless
-- emulator (tools/render-ui.luau). Builders never allocate per frame: callers
-- pool slots and rows and only call Theme.setSlot / Theme.setBar on change.
local Theme = {}
Theme.VERSION = 1

local function rgb(hex) return Color3.fromHex(hex) end
Theme.rgb = rgb

------------------------------------------------------------------------------
-- Tokens
------------------------------------------------------------------------------
-- Surfaces darkest → lightest: void (wells, bar tracks) < inset (slots, cards)
-- < panel (window body) < raised (controls) < hover. Bronze frames with a gold
-- top light; gold = headings / primary, mint = state / selection, ember =
-- danger / locked.
Theme.hex = {
	void = "05080C", inset = "0B1017", panel = "111822", panelTop = "1A2431", raised = "223042", hover = "2E4058",
	line = "2B3A4C", frame = "8A6A3B", frameHi = "F0CE82", frameLo = "3E2C15",
	gold = "F7C548", goldSoft = "FFE6A6", text = "F3EEE2", dim = "A9B4C0", faint = "8592A0", -- faint ≥ 4.5:1 on void / inset / panel / panelTop
	mint = "6FE3C8", ember = "FF6B5A", health = "FF4F4F", defense = "57D96A", mana = "4FA8FF", xp = "8EE05A",
	onGold = "2A1A04", prompt = "FFFF55", -- prompt: SkyBlock's yellow click line (tooltip footer, §34)
}
Theme.color = {}
for name, hex in pairs(Theme.hex) do Theme.color[name] = rgb(hex) end
Theme.color.white, Theme.color.black = Color3.new(1, 1, 1), Color3.new(0, 0, 0)

-- Rarity tiers (Data.Rarity: Common → Mythic) plus two reserved display tiers.
Theme.RarityOrder = {"Common", "Uncommon", "Rare", "Epic", "Legendary", "Mythic", "Divine", "Special"}
Theme.Rarities = {
	Common = {hex = "FFFFFF", frame = "9AA3AE", rank = 1}, Uncommon = {hex = "55FF55", frame = "4FCB4F", rank = 2},
	Rare = {hex = "6E7BFF", frame = "5562F0", rank = 3}, Epic = {hex = "C04CFF", frame = "A23ED8", rank = 4},
	Legendary = {hex = "FFAA00", frame = "F0A01A", rank = 5}, Mythic = {hex = "FF55FF", frame = "E04CE0", rank = 6},
	Divine = {hex = "55FFFF", frame = "3FD8E0", rank = 7}, Special = {hex = "FF5555", frame = "E04848", rank = 8},
}
function Theme.rarity(name)
	local r = Theme.Rarities[name] or Theme.Rarities.Common
	if not r.color then r.color, r.frameColor = rgb(r.hex), rgb(r.frame) end
	return r
end

-- Type: a pixel display face for headings, counters and stack counts (Roblox
-- "Arcade" = Press Start 2P), Builder Sans for everything people read.
Theme.font = {
	display = Enum.Font.Arcade, title = Enum.Font.Arcade, heading = Enum.Font.BuilderSansExtraBold,
	label = Enum.Font.BuilderSansBold, body = Enum.Font.BuilderSansMedium, number = Enum.Font.Arcade,
}
-- Sizes in px; `small` is the floor on desktop, `compactFloor` on phones.
Theme.text = {hero = 22, title = 16, display = 12, heading = 15, label = 13, body = 13, small = 11, micro = 10, compactFloor = 12}
Theme.space = {xs = 4, s = 8, m = 12, l = 16, xl = 24, radius = 6, touch = 44}

------------------------------------------------------------------------------
-- Builders
------------------------------------------------------------------------------
local function make(class, parent, props)
	local object = Instance.new(class)
	if class == "UIStroke" then object.ApplyStrokeMode = Enum.ApplyStrokeMode.Border end
	for key, value in pairs(props or {}) do object[key] = value end
	object.Parent = parent
	return object
end
Theme.make = make
local C = Theme.color

-- Vertical light: the fill is multiplied from `top` to `bottom`.
function Theme.sheen(object, top, bottom)
	top, bottom = top or 1, bottom or 0.72
	return make("UIGradient", object, {Name = "Sheen", Rotation = 90, Color = ColorSequence.new(Color3.new(top, top, top), Color3.new(bottom, bottom, bottom))})
end
-- Bronze frame stroke lit from the top edge.
function Theme.rim(object, thickness, hi, lo, transparency)
	local stroke = make("UIStroke", object, {Name = "Rim", Color = C.white, Thickness = thickness or 2, Transparency = transparency or 0})
	make("UIGradient", stroke, {Rotation = 90, Color = ColorSequence.new(hi or C.frameHi, lo or C.frameLo)})
	return stroke
end
function Theme.corner(object, radius)
	return make("UICorner", object, {CornerRadius = UDim.new(0, radius or Theme.space.radius)})
end
-- Ornate corners: a gold stud on each corner with bracket arms along both edges.
function Theme.ornaments(object, size, inset, color)
	size, inset, color = size or 6, inset or 4, color or C.frameHi
	local holder = make("Frame", object, {Name = "Ornaments", BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), Active = false, ZIndex = 3})
	local arm = math.floor(size * 2.6)
	for _, c in ipairs({{0, 0}, {1, 0}, {0, 1}, {1, 1}}) do
		local sx, sy = if c[1] == 0 then 1 else -1, if c[2] == 0 then 1 else -1
		make("Frame", holder, {Name = "ArmX", AnchorPoint = Vector2.new(c[1], 0.5), Position = UDim2.new(c[1], sx * (inset + size * 0.5), c[2], sy * inset),
			Size = UDim2.fromOffset(arm, 2), BackgroundColor3 = color, BackgroundTransparency = 0.25, BorderSizePixel = 0, ZIndex = 3})
		make("Frame", holder, {Name = "ArmY", AnchorPoint = Vector2.new(0.5, c[2]), Position = UDim2.new(c[1], sx * inset, c[2], sy * (inset + size * 0.5)),
			Size = UDim2.fromOffset(2, arm), BackgroundColor3 = color, BackgroundTransparency = 0.25, BorderSizePixel = 0, ZIndex = 3})
		local stud = make("Frame", holder, {Name = "Stud", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(c[1], sx * inset, c[2], sy * inset),
			Size = UDim2.fromOffset(size, size), Rotation = 45, BackgroundColor3 = color, BorderSizePixel = 0, ZIndex = 4})
		make("UIStroke", stud, {Color = C.frameLo, Thickness = 1})
	end
	return holder
end
-- Hairline divider fading out at both ends.
function Theme.rule(parent, y, color, inset)
	local line = make("Frame", parent, {Name = "Rule", BackgroundColor3 = color or C.frame, BorderSizePixel = 0, Position = UDim2.new(0, inset or 0, 0, y or 0),
		Size = UDim2.new(1, -2 * (inset or 0), 0, 1), Active = false})
	make("UIGradient", line, {Transparency = NumberSequence.new({NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(0.15, 0.15),
		NumberSequenceKeypoint.new(0.85, 0.15), NumberSequenceKeypoint.new(1, 1)})})
	return line
end
function Theme.label(parent, props)
	local base = {BackgroundTransparency = 1, Font = Theme.font.body, TextSize = Theme.text.body, TextColor3 = C.text,
		TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd}
	for k, v in pairs(props or {}) do base[k] = v end
	return make("TextLabel", parent, base)
end

-- Ornate panel ("9-slice" from code): translucent body with a top-lit sheen,
-- double bronze frame, corner studs and an optional title band. opts: name,
-- position, size, anchor, transparency, title, titleSize, ornate (default true),
-- header (px, default 28 with a title). Returns frame, body.
function Theme.frame(parent, opts)
	opts = opts or {}
	local frame = make("Frame", parent, {Name = opts.name or "Panel", Position = opts.position or UDim2.new(), Size = opts.size or UDim2.fromScale(1, 1),
		AnchorPoint = opts.anchor or Vector2.zero, BackgroundColor3 = opts.color or C.panel, BackgroundTransparency = opts.transparency or 0.08,
		BorderSizePixel = 0, Visible = opts.visible ~= false, ZIndex = opts.zIndex or 1})
	Theme.corner(frame, opts.radius or Theme.space.radius)
	make("UIGradient", frame, {Name = "Sheen", Rotation = 90, Color = ColorSequence.new(rgb("D8DEE8"), rgb("8A93A0"))})
	Theme.rim(frame, opts.rimThickness or 2)
	local inner = make("Frame", frame, {Name = "InnerRim", BackgroundTransparency = 1, Position = UDim2.fromOffset(3, 3), Size = UDim2.new(1, -6, 1, -6), Active = false})
	Theme.corner(inner, math.max(0, (opts.radius or Theme.space.radius) - 2))
	make("UIStroke", inner, {Color = C.frameHi, Thickness = 1, Transparency = 0.78})
	if opts.ornate ~= false then Theme.ornaments(frame, opts.studSize or 6, 4) end
	local headerHeight = opts.header or (if opts.title then 28 else 0)
	if opts.title then
		local band = make("Frame", frame, {Name = "Header", BackgroundColor3 = C.void, BackgroundTransparency = 0.45, BorderSizePixel = 0,
			Position = UDim2.fromOffset(3, 3), Size = UDim2.new(1, -6, 0, headerHeight - 3)})
		Theme.corner(band, 4)
		Theme.label(band, {Name = "Title", Text = opts.title, Font = Theme.font.display, TextSize = opts.titleSize or Theme.text.display, TextColor3 = C.gold,
			Position = UDim2.fromOffset(12, 0), Size = UDim2.new(1, -24, 1, 0), TextStrokeTransparency = 0.4, TextStrokeColor3 = C.void,
			TextXAlignment = opts.titleAlign or Enum.TextXAlignment.Left})
		Theme.rule(frame, headerHeight, C.frame, 10).Name = "HeaderRule"
	end
	local body = make("Frame", frame, {Name = "Body", BackgroundTransparency = 1, Position = UDim2.fromOffset(0, headerHeight), Size = UDim2.new(1, 0, 1, -headerHeight)})
	return frame, body
end

------------------------------------------------------------------------------
-- §52 item icons: procedural vector icons (Skyforge "Icon Atlas"). Every item
-- resolves, by data alone (kind → category → skill / slot / tool / held class →
-- id keywords → the kind's own default), to one of the FAMILY motifs below: a
-- short list of layered shapes (sticks, boxes, discs) in named tones derived
-- from the item's colour, each lit from the top-left by a three-stop
-- UIGradient (the light stays put however the layer is turned), with a dark
-- outline and a soft gleam. Gear wears a rarity corner gem; Rare and above sit
-- on a rarity halo (Data.Rarity hues via Theme.Rarities); Condensed / Radiant
-- materials stack on a compressed block (Radiant adds a glow and a spark).
-- Built icons are cached as unparented templates (LRU, Theme.IconCache) and
-- cloned, so a satchel refresh never rebuilds the same icon twice.
------------------------------------------------------------------------------
local function lighten(color, amount) return color:Lerp(C.white, amount) end
local function darken(color, amount) return color:Lerp(C.black, amount) end
Theme.lighten, Theme.darken = lighten, darken
Theme.ICON_LIGHT = 45 -- UIGradient rotation of the key light (top-left → bottom-right)

-- Fixed tones (hex); "base", "lite", "deep", "metal", "glass" and "glow" come from
-- the item's own colour (Theme.iconTones).
Theme.ICON_TONES = {
	steel = "D3DCE6", iron = "59616C", gold = "F2C14E", wood = "8A5A32", woodlite = "C99A62", leather = "7A4E2D",
	paper = "F2E6C8", cloth = "C9B68E", leaf = "5FAE45", stone = "7C828C", stonelite = "A7ADB5", bone = "EDE2C4",
	ink = "1A1F2A", flame = "FFB347", soil = "5A4030", plate = "E9E4DA", white = "FFFFFF", crust = "C98A4A",
}
function Theme.iconTones(def)
	local base = rgb(type(def) == "table" and type(def.color) == "string" and #def.color == 6 and def.color or "9FB4C8")
	local t = {base = base, lite = lighten(base, 0.4), deep = darken(base, 0.42), metal = base:Lerp(rgb("D3DCE6"), 0.55),
		glass = base:Lerp(rgb("E6F4FF"), 0.6), glow = lighten(base, 0.55)}
	for name, hex in pairs(Theme.ICON_TONES) do t[name] = rgb(hex) end
	return t
end

-- Layer authoring: positions and sizes are fractions of the icon box.
-- {x, y, w, h, rotation, tone, round, flags}; flags: o = outline, g = gleam (flat
-- white, translucent), a = translucency 0..1, ring = hollow (stroke only).
local function stick(x1, y1, x2, y2, width, tone, round, flags)
	local dx, dy = x2 - x1, y2 - y1
	return {(x1 + x2) / 2, (y1 + y2) / 2, width, math.sqrt(dx * dx + dy * dy), math.deg(math.atan2(dx, -dy)), tone, round or 0.35, flags or {o = true}}
end
local function box(x, y, w, h, tone, round, rotation, flags) return {x, y, w, h, rotation or 0, tone, round or 0.15, flags or {o = true}} end
local function disc(x, y, d, tone, flags) return {x, y, d, d, 0, tone, 0.5, flags or {o = true}} end
local function oval(x, y, w, h, tone, rotation, flags) return {x, y, w, h, rotation or 0, tone, 0.5, flags or {o = true}} end
local function gleam(x, y, w, h, rotation, alpha) return {x, y, w, h, rotation or 0, "white", 0.5, {g = true, a = alpha or 0.55}} end
local function halo(x, y, d, tone, alpha) return {x, y, d, d, 0, tone, 0.5, {a = alpha or 0.6, soft = true}} end
local function ring(x, y, w, h, tone, thickness) return {x, y, w, h, 0, tone, 0.5, {ring = thickness or 0.07}} end
local NO = {}

-- Motifs by family. Gear families are authored blade-up-right like the hotbar's held items.
Theme.ICON_MOTIFS = {
	-- Weapons
	sword = {stick(0.33, 0.67, 0.82, 0.18, 0.14, "steel", 0.3), stick(0.38, 0.62, 0.78, 0.22, 0.035, "white", 0.5, {g = true, a = 0.4}),
		stick(0.2, 0.55, 0.45, 0.8, 0.085, "base", 0.45), stick(0.33, 0.67, 0.18, 0.82, 0.075, "leather", 0.45), disc(0.16, 0.84, 0.1, "base"), disc(0.33, 0.67, 0.07, "lite", NO)},
	greatblade = {stick(0.34, 0.66, 0.86, 0.14, 0.21, "steel", 0.25), stick(0.4, 0.6, 0.8, 0.2, 0.05, "white", 0.5, {g = true, a = 0.45}),
		stick(0.18, 0.52, 0.48, 0.82, 0.1, "base", 0.4), stick(0.34, 0.66, 0.16, 0.84, 0.08, "leather", 0.45), disc(0.14, 0.86, 0.11, "base"), disc(0.34, 0.66, 0.09, "lite", NO)},
	dagger = {stick(0.42, 0.58, 0.78, 0.22, 0.13, "steel", 0.4), stick(0.46, 0.54, 0.74, 0.26, 0.03, "white", 0.5, {g = true, a = 0.4}),
		stick(0.3, 0.48, 0.52, 0.7, 0.08, "base", 0.45), stick(0.42, 0.58, 0.24, 0.76, 0.085, "leather", 0.45), disc(0.22, 0.78, 0.11, "base")},
	maul = {stick(0.2, 0.84, 0.6, 0.44, 0.08, "wood", 0.4), stick(0.44, 0.24, 0.8, 0.6, 0.26, "metal", 0.15), stick(0.5, 0.3, 0.74, 0.54, 0.05, "base", 0.2, NO),
		box(0.62, 0.42, 0.12, 0.12, "base", 0.2, 45), gleam(0.56, 0.32, 0.18, 0.05, 45, 0.5)},
	glaive = {stick(0.14, 0.88, 0.66, 0.36, 0.06, "wood", 0.4), oval(0.74, 0.27, 0.18, 0.36, "steel", 45), stick(0.66, 0.36, 0.78, 0.48, 0.07, "base", 0.4),
		stick(0.6, 0.42, 0.72, 0.3, 0.08, "base", 0.4), gleam(0.72, 0.24, 0.05, 0.22, 45, 0.45), disc(0.15, 0.87, 0.08, "base")},
	bow = {stick(0.58, 0.1, 0.36, 0.38, 0.075, "base", 0.5), stick(0.36, 0.38, 0.33, 0.62, 0.085, "leather", 0.4), stick(0.36, 0.62, 0.58, 0.9, 0.075, "base", 0.5),
		stick(0.6, 0.1, 0.6, 0.9, 0.018, "paper", 0.5, NO), stick(0.3, 0.5, 0.86, 0.5, 0.03, "woodlite", 0.5, NO), box(0.86, 0.5, 0.08, 0.08, "steel", 0.1, 45)},
	staff = {stick(0.24, 0.88, 0.6, 0.34, 0.07, "wood", 0.4), halo(0.68, 0.24, 0.46, "glow", 0.62), stick(0.57, 0.36, 0.56, 0.16, 0.035, "gold", 0.5),
		stick(0.72, 0.38, 0.84, 0.22, 0.035, "gold", 0.5), disc(0.68, 0.25, 0.24, "base"), gleam(0.63, 0.2, 0.08, 0.06, 0, 0.35)},
	wand = {stick(0.3, 0.82, 0.64, 0.4, 0.065, "base", 0.45), stick(0.27, 0.86, 0.38, 0.72, 0.075, "leather", 0.45), halo(0.7, 0.32, 0.38, "glow", 0.55),
		box(0.7, 0.32, 0.16, 0.16, "lite", 0.05, 45), box(0.7, 0.32, 0.16, 0.16, "white", 0.05, 0, {a = 0.4}), disc(0.7, 0.32, 0.08, "white", NO)},
	-- Armour
	helmet = {oval(0.5, 0.48, 0.64, 0.6, "metal"), box(0.5, 0.66, 0.7, 0.13, "base", 0.4), box(0.5, 0.52, 0.38, 0.06, "ink", 0.5, 0, NO),
		stick(0.5, 0.2, 0.5, 0.42, 0.09, "base", 0.5), gleam(0.37, 0.36, 0.12, 0.2, 20, 0.5)},
	chest = {box(0.5, 0.57, 0.5, 0.56, "metal", 0.22), oval(0.26, 0.37, 0.26, 0.22, "base", -15), oval(0.74, 0.37, 0.26, 0.22, "base", 15),
		box(0.5, 0.31, 0.26, 0.08, "base", 0.4), box(0.5, 0.78, 0.5, 0.08, "leather", 0.3), stick(0.5, 0.36, 0.5, 0.72, 0.04, "deep", 0.5, NO), gleam(0.38, 0.5, 0.07, 0.28, 0, 0.45)},
	legs = {box(0.5, 0.24, 0.56, 0.12, "leather", 0.3), box(0.37, 0.57, 0.2, 0.56, "metal", 0.25), box(0.63, 0.57, 0.2, 0.56, "metal", 0.25),
		disc(0.37, 0.55, 0.13, "base"), disc(0.63, 0.55, 0.13, "base"), gleam(0.33, 0.44, 0.05, 0.18, 0, 0.45)},
	boots = {box(0.35, 0.44, 0.19, 0.38, "base", 0.25), box(0.42, 0.68, 0.32, 0.15, "deep", 0.45), box(0.65, 0.44, 0.19, 0.38, "base", 0.25),
		box(0.72, 0.68, 0.32, 0.15, "deep", 0.45), box(0.35, 0.27, 0.23, 0.07, "metal", 0.3), box(0.65, 0.27, 0.23, 0.07, "metal", 0.3)},
	-- Tools
	pickaxe = {stick(0.22, 0.86, 0.6, 0.34, 0.075, "wood", 0.4), stick(0.3, 0.24, 0.62, 0.32, 0.1, "base", 0.5), stick(0.62, 0.32, 0.86, 0.6, 0.1, "base", 0.5),
		disc(0.6, 0.33, 0.12, "metal"), gleam(0.44, 0.26, 0.14, 0.03, 10, 0.5)},
	hatchet = {stick(0.26, 0.86, 0.56, 0.22, 0.075, "wood", 0.4), oval(0.66, 0.32, 0.28, 0.32, "base", 25), oval(0.76, 0.33, 0.08, 0.3, "steel", 25, NO),
		box(0.55, 0.26, 0.1, 0.12, "metal", 0.2, 25), gleam(0.64, 0.26, 0.1, 0.05, 25, 0.5)},
	rod = {stick(0.16, 0.88, 0.82, 0.14, 0.045, "wood", 0.5), disc(0.3, 0.72, 0.14, "metal"), stick(0.82, 0.14, 0.82, 0.62, 0.012, "paper", 0.5, NO),
		disc(0.82, 0.66, 0.11, "base"), box(0.82, 0.62, 0.11, 0.04, "white", 0.4, 0, NO), stick(0.16, 0.88, 0.26, 0.77, 0.06, "leather", 0.4)},
	hoe = {stick(0.24, 0.88, 0.62, 0.26, 0.07, "wood", 0.4), box(0.68, 0.3, 0.3, 0.12, "base", 0.25, -30), disc(0.62, 0.27, 0.08, "metal"), gleam(0.66, 0.27, 0.14, 0.03, -30, 0.5)},
	hammer = {stick(0.28, 0.86, 0.58, 0.4, 0.08, "wood", 0.4), stick(0.42, 0.24, 0.74, 0.56, 0.22, "base", 0.15), box(0.58, 0.4, 0.07, 0.25, "metal", 0.2, 45), gleam(0.5, 0.3, 0.14, 0.04, 45, 0.45)},
	crafttool = {stick(0.24, 0.84, 0.48, 0.6, 0.09, "wood", 0.4), stick(0.48, 0.6, 0.8, 0.28, 0.06, "metal", 0.3), box(0.48, 0.6, 0.12, 0.06, "base", 0.3, 45), oval(0.7, 0.72, 0.3, 0.16, "base", -20)},
	striker = {box(0.38, 0.6, 0.3, 0.22, "stone", 0.25, -20), stick(0.5, 0.44, 0.82, 0.66, 0.1, "base", 0.3), disc(0.6, 0.3, 0.07, "flame", NO), disc(0.7, 0.4, 0.05, "flame", NO), halo(0.62, 0.36, 0.26, "flame", 0.7)},
	-- Gathered goods
	ore = {oval(0.5, 0.6, 0.76, 0.58, "stone", -8), oval(0.44, 0.5, 0.5, 0.32, "stonelite", -8, NO), box(0.35, 0.56, 0.16, 0.16, "base", 0.15, 45), box(0.63, 0.67, 0.13, 0.13, "base", 0.15, 45),
		box(0.6, 0.45, 0.1, 0.1, "lite", 0.1, 45), gleam(0.33, 0.52, 0.05, 0.05, 45, 0.3)},
	crystal = {oval(0.5, 0.84, 0.64, 0.16, "stone"), box(0.34, 0.6, 0.15, 0.38, "deep", 0.12, -22), box(0.66, 0.6, 0.15, 0.36, "deep", 0.12, 22),
		box(0.5, 0.48, 0.2, 0.56, "base", 0.12), box(0.5, 0.22, 0.14, 0.14, "lite", 0.05, 45), gleam(0.45, 0.44, 0.04, 0.32, 0, 0.45)},
	bar = {box(0.5, 0.66, 0.74, 0.24, "deep", 0.12), box(0.5, 0.52, 0.58, 0.16, "base", 0.12), box(0.5, 0.42, 0.42, 0.1, "lite", 0.2), gleam(0.4, 0.5, 0.24, 0.04, 0, 0.45)},
	log = {oval(0.44, 0.54, 0.74, 0.36, "base", -25), stick(0.2, 0.62, 0.58, 0.44, 0.03, "deep", 0.5, NO), disc(0.76, 0.38, 0.3, "woodlite"), ring(0.76, 0.38, 0.19, 0.19, "wood", 0.04),
		disc(0.76, 0.38, 0.06, "wood", NO), oval(0.3, 0.36, 0.16, 0.08, "leaf", -30)},
	crop = {stick(0.5, 0.9, 0.5, 0.42, 0.05, "leaf", 0.5), oval(0.36, 0.6, 0.26, 0.1, "leaf", -35), oval(0.64, 0.64, 0.26, 0.1, "leaf", 35),
		disc(0.5, 0.33, 0.36, "base"), oval(0.5, 0.16, 0.16, 0.08, "leaf", 10), gleam(0.42, 0.26, 0.1, 0.08, -20, 0.5)},
	seed = {box(0.5, 0.6, 0.52, 0.5, "cloth", 0.4), box(0.5, 0.36, 0.3, 0.1, "leather", 0.4), oval(0.5, 0.3, 0.18, 0.1, "cloth", 0, NO),
		disc(0.36, 0.84, 0.1, "base"), disc(0.5, 0.88, 0.1, "base"), disc(0.64, 0.84, 0.1, "base"), oval(0.5, 0.6, 0.2, 0.14, "leaf", 20)},
	fish = {box(0.8, 0.52, 0.22, 0.22, "deep", 0.12, 45), oval(0.46, 0.52, 0.64, 0.38, "base"), oval(0.44, 0.62, 0.48, 0.14, "lite", 0, NO),
		box(0.48, 0.36, 0.18, 0.1, "deep", 0.3, -15), disc(0.28, 0.48, 0.08, "ink", NO), disc(0.27, 0.47, 0.03, "white", NO), gleam(0.44, 0.44, 0.24, 0.05, -5, 0.45)},
	-- Food and drink
	cooked = {oval(0.5, 0.7, 0.84, 0.3, "plate"), oval(0.5, 0.66, 0.64, 0.18, "white", 0, {a = 0.6}), oval(0.48, 0.56, 0.58, 0.28, "base"),
		stick(0.36, 0.48, 0.46, 0.64, 0.025, "deep", 0.5, NO), stick(0.5, 0.46, 0.6, 0.62, 0.025, "deep", 0.5, NO), oval(0.74, 0.5, 0.12, 0.07, "leaf", -30)},
	meal = {box(0.5, 0.68, 0.66, 0.32, "cloth", 0.45), oval(0.5, 0.52, 0.62, 0.22, "base"), oval(0.46, 0.48, 0.24, 0.08, "lite", 0, NO),
		stick(0.4, 0.34, 0.38, 0.14, 0.03, "white", 0.5, {g = true, a = 0.55}), stick(0.58, 0.34, 0.6, 0.12, 0.03, "white", 0.5, {g = true, a = 0.55})},
	pie = {oval(0.5, 0.64, 0.76, 0.36, "crust"), oval(0.5, 0.54, 0.68, 0.26, "base"), stick(0.34, 0.46, 0.62, 0.62, 0.035, "crust", 0.5, NO),
		stick(0.4, 0.62, 0.68, 0.46, 0.035, "crust", 0.5, NO), gleam(0.38, 0.5, 0.16, 0.05, 0, 0.4)},
	roast = {stick(0.26, 0.76, 0.42, 0.6, 0.08, "bone", 0.5), disc(0.24, 0.79, 0.1, "bone"), oval(0.6, 0.42, 0.5, 0.4, "base", -35), oval(0.54, 0.36, 0.2, 0.12, "lite", -35, NO)},
	potion = {disc(0.5, 0.64, 0.54, "glass", {o = true, a = 0.15}), oval(0.5, 0.7, 0.46, 0.3, "base", 0, NO), box(0.5, 0.31, 0.16, 0.18, "glass", 0.2, 0, {o = true, a = 0.15}),
		box(0.5, 0.19, 0.2, 0.09, "wood", 0.25), gleam(0.38, 0.56, 0.09, 0.16, 20, 0.4), halo(0.5, 0.66, 0.7, "glow", 0.78)},
	flask = {box(0.5, 0.6, 0.38, 0.54, "glass", 0.28, 0, {o = true, a = 0.15}), box(0.5, 0.68, 0.32, 0.36, "base", 0.25, 0, NO), box(0.5, 0.27, 0.14, 0.14, "glass", 0.2, 0, {o = true, a = 0.15}),
		box(0.5, 0.17, 0.18, 0.08, "wood", 0.25), box(0.5, 0.6, 0.34, 0.12, "paper", 0.1), gleam(0.4, 0.52, 0.05, 0.26, 0, 0.45)},
	-- Ammunition, runes and gems
	arrow = {stick(0.18, 0.82, 0.76, 0.24, 0.04, "wood", 0.5), box(0.78, 0.22, 0.14, 0.14, "base", 0.1, 45), stick(0.16, 0.76, 0.26, 0.74, 0.06, "lite", 0.5),
		stick(0.24, 0.84, 0.26, 0.74, 0.06, "lite", 0.5)},
	arrowhead = {box(0.3, 0.64, 0.18, 0.18, "deep", 0.1, 45), box(0.7, 0.64, 0.18, 0.18, "deep", 0.1, 45), box(0.5, 0.42, 0.22, 0.22, "base", 0.1, 45), gleam(0.47, 0.38, 0.06, 0.06, 45, 0.45)},
	shaft = {stick(0.2, 0.8, 0.72, 0.28, 0.04, "wood", 0.5), stick(0.28, 0.84, 0.8, 0.32, 0.04, "woodlite", 0.5), stick(0.14, 0.74, 0.66, 0.22, 0.04, "wood", 0.5), box(0.46, 0.56, 0.3, 0.06, "base", 0.4, -45)},
	rune = {halo(0.5, 0.5, 0.86, "glow", 0.68), box(0.5, 0.5, 0.58, 0.68, "stone", 0.28), stick(0.42, 0.3, 0.58, 0.7, 0.05, "base", 0.5, NO),
		stick(0.6, 0.32, 0.38, 0.56, 0.05, "base", 0.5, NO), disc(0.5, 0.5, 0.12, "lite", NO), gleam(0.34, 0.26, 0.12, 0.05, 0, 0.4)},
	glyph = {halo(0.5, 0.5, 0.86, "glow", 0.7), disc(0.5, 0.5, 0.66, "deep"), ring(0.5, 0.5, 0.5, 0.5, "base", 0.05), stick(0.5, 0.3, 0.5, 0.7, 0.04, "lite", 0.5, NO),
		stick(0.33, 0.6, 0.67, 0.4, 0.04, "lite", 0.5, NO), disc(0.5, 0.5, 0.1, "white", NO)},
	gem = {halo(0.5, 0.5, 0.82, "glow", 0.72), box(0.5, 0.52, 0.46, 0.46, "base", 0.1, 45), box(0.5, 0.45, 0.22, 0.14, "lite", 0.15, 0, NO), gleam(0.42, 0.42, 0.06, 0.06, 45, 0.35)},
	roughgem = {oval(0.5, 0.6, 0.72, 0.54, "stone", 10), box(0.44, 0.52, 0.22, 0.22, "base", 0.1, 45), box(0.62, 0.64, 0.14, 0.14, "lite", 0.1, 45), gleam(0.42, 0.48, 0.05, 0.05, 45, 0.35)},
	-- Jewellery and trinkets
	ring = {ring(0.5, 0.6, 0.56, 0.56, "gold", 0.08), box(0.5, 0.4, 0.18, 0.09, "gold", 0.3), box(0.5, 0.31, 0.22, 0.22, "base", 0.1, 45), box(0.5, 0.31, 0.1, 0.1, "white", 0.1, 45, {g = true, a = 0.45}), gleam(0.33, 0.58, 0.05, 0.16, 0, 0.5)},
	amulet = {ring(0.5, 0.34, 0.56, 0.48, "gold", 0.04), disc(0.5, 0.66, 0.36, "gold"), disc(0.5, 0.66, 0.24, "base"), gleam(0.45, 0.61, 0.08, 0.06, 0, 0.35)},
	charm = {stick(0.5, 0.18, 0.5, 0.36, 0.04, "gold", 0.5, NO), ring(0.5, 0.2, 0.14, 0.14, "gold", 0.03), box(0.5, 0.58, 0.4, 0.4, "base", 0.22, 45), disc(0.5, 0.58, 0.14, "lite"), gleam(0.42, 0.5, 0.08, 0.05, 45, 0.45)},
	lantern = {ring(0.5, 0.16, 0.18, 0.14, "iron", 0.03), box(0.5, 0.27, 0.36, 0.1, "iron", 0.3), box(0.5, 0.56, 0.38, 0.46, "glass", 0.12, 0, {o = true, a = 0.25}),
		halo(0.5, 0.58, 0.5, "flame", 0.5), oval(0.5, 0.6, 0.16, 0.24, "flame", 0, NO), stick(0.32, 0.34, 0.32, 0.78, 0.04, "iron", 0.3, NO), stick(0.68, 0.34, 0.68, 0.78, 0.04, "iron", 0.3, NO), box(0.5, 0.82, 0.44, 0.08, "iron", 0.3)},
	crown = {box(0.5, 0.66, 0.68, 0.2, "gold", 0.15), box(0.26, 0.48, 0.12, 0.24, "gold", 0.2), box(0.5, 0.42, 0.13, 0.32, "gold", 0.2), box(0.74, 0.48, 0.12, 0.24, "gold", 0.2),
		disc(0.26, 0.34, 0.08, "base"), disc(0.5, 0.24, 0.09, "base"), disc(0.74, 0.34, 0.08, "base"), disc(0.5, 0.66, 0.12, "base"), gleam(0.36, 0.62, 0.16, 0.04, 0, 0.45)},
	seal = {stick(0.4, 0.7, 0.32, 0.92, 0.1, "deep", 0.2), stick(0.6, 0.7, 0.68, 0.92, 0.1, "deep", 0.2), disc(0.5, 0.5, 0.62, "base"), disc(0.5, 0.5, 0.42, "deep", NO),
		box(0.5, 0.5, 0.18, 0.18, "lite", 0.15, 45), gleam(0.38, 0.38, 0.12, 0.06, -30, 0.4)},
	orb = {halo(0.5, 0.46, 0.8, "glow", 0.6), disc(0.5, 0.46, 0.56, "base"), oval(0.4, 0.36, 0.16, 0.1, "white", -30, {g = true, a = 0.35}), box(0.5, 0.84, 0.4, 0.08, "gold", 0.3), stick(0.42, 0.72, 0.36, 0.84, 0.05, "gold", 0.3), stick(0.58, 0.72, 0.64, 0.84, 0.05, "gold", 0.3)},
	tome = {box(0.54, 0.56, 0.52, 0.66, "paper", 0.08), box(0.48, 0.54, 0.54, 0.68, "base", 0.1), box(0.24, 0.54, 0.06, 0.68, "deep", 0.3, 0, NO),
		disc(0.48, 0.48, 0.18, "gold"), box(0.48, 0.48, 0.08, 0.08, "base", 0.1, 45, NO), box(0.74, 0.56, 0.06, 0.16, "gold", 0.3)},
	quiver = {stick(0.36, 0.86, 0.58, 0.34, 0.24, "leather", 0.3), stick(0.5, 0.36, 0.6, 0.12, 0.03, "wood", 0.5, NO), stick(0.58, 0.36, 0.72, 0.14, 0.03, "wood", 0.5, NO),
		box(0.6, 0.12, 0.1, 0.1, "base", 0.1, 45), box(0.73, 0.14, 0.1, 0.1, "base", 0.1, 45), stick(0.38, 0.66, 0.6, 0.72, 0.05, "base", 0.3)},
	cloak = {box(0.5, 0.58, 0.62, 0.64, "base", 0.3), box(0.5, 0.62, 0.3, 0.56, "deep", 0.35, 0, NO), oval(0.5, 0.3, 0.52, 0.16, "deep"), disc(0.5, 0.32, 0.12, "gold"), gleam(0.3, 0.5, 0.05, 0.3, 0, 0.45)},
	gauntlet = {box(0.5, 0.62, 0.42, 0.44, "metal", 0.3), box(0.36, 0.34, 0.08, 0.2, "metal", 0.4), box(0.46, 0.3, 0.08, 0.22, "metal", 0.4), box(0.56, 0.3, 0.08, 0.22, "metal", 0.4),
		box(0.66, 0.36, 0.08, 0.18, "metal", 0.4), box(0.5, 0.84, 0.48, 0.1, "base", 0.3), disc(0.5, 0.6, 0.12, "base")},
	lens = {ring(0.44, 0.44, 0.54, 0.54, "gold", 0.06), disc(0.44, 0.44, 0.44, "glass", {a = 0.35}), stick(0.62, 0.62, 0.86, 0.86, 0.08, "wood", 0.4), gleam(0.36, 0.36, 0.1, 0.06, -45, 0.35)},
	-- Pets and pet items
	pet = {oval(0.48, 0.52, 0.56, 0.7, "base"), disc(0.38, 0.4, 0.12, "lite", NO), disc(0.58, 0.64, 0.1, "lite", NO), disc(0.72, 0.76, 0.26, "paper"),
		disc(0.72, 0.8, 0.1, "deep", NO), disc(0.65, 0.71, 0.05, "deep", NO), disc(0.72, 0.68, 0.05, "deep", NO), disc(0.79, 0.71, 0.05, "deep", NO), gleam(0.38, 0.34, 0.08, 0.12, -20, 0.4)},
	pet_flyer = {oval(0.5, 0.56, 0.5, 0.56, "base"), oval(0.24, 0.42, 0.34, 0.18, "lite", -30), oval(0.76, 0.42, 0.34, 0.18, "lite", 30),
		disc(0.5, 0.32, 0.26, "base"), box(0.5, 0.38, 0.08, 0.08, "gold", 0.1, 45), disc(0.44, 0.3, 0.05, "ink", NO), disc(0.56, 0.3, 0.05, "ink", NO), gleam(0.42, 0.5, 0.06, 0.14, 0, 0.4)},
	pet_quad = {oval(0.5, 0.6, 0.6, 0.4, "base"), disc(0.34, 0.4, 0.32, "base"), box(0.24, 0.26, 0.1, 0.14, "base", 0.3, -20), box(0.42, 0.24, 0.1, 0.14, "base", 0.3, 20),
		disc(0.3, 0.42, 0.05, "ink", NO), disc(0.22, 0.48, 0.06, "deep", NO), oval(0.82, 0.48, 0.24, 0.1, "lite", -40), gleam(0.5, 0.52, 0.2, 0.05, 0, 0.4)},
	pet_shell = {oval(0.5, 0.72, 0.74, 0.2, "lite"), disc(0.52, 0.5, 0.5, "base"), ring(0.52, 0.5, 0.3, 0.3, "deep", 0.04), disc(0.52, 0.5, 0.1, "deep", NO),
		disc(0.22, 0.66, 0.16, "lite"), disc(0.2, 0.64, 0.04, "ink", NO), gleam(0.42, 0.38, 0.12, 0.06, -20, 0.4)},
	pet_hopper = {oval(0.5, 0.62, 0.62, 0.42, "base"), disc(0.34, 0.4, 0.18, "base"), disc(0.66, 0.4, 0.18, "base"), disc(0.34, 0.38, 0.08, "ink", NO),
		disc(0.66, 0.38, 0.08, "ink", NO), oval(0.5, 0.68, 0.36, 0.16, "lite", 0, NO), oval(0.22, 0.82, 0.2, 0.08, "deep"), oval(0.78, 0.82, 0.2, 0.08, "deep")},
	pet_float = {halo(0.5, 0.5, 0.86, "glow", 0.6), oval(0.5, 0.48, 0.5, 0.56, "base"), oval(0.5, 0.78, 0.3, 0.16, "lite", 0, NO), disc(0.42, 0.44, 0.07, "ink", NO),
		disc(0.58, 0.44, 0.07, "ink", NO), gleam(0.4, 0.34, 0.1, 0.08, -20, 0.4)},
	collar = {ring(0.5, 0.46, 0.66, 0.44, "base", 0.08), box(0.5, 0.7, 0.12, 0.08, "metal", 0.3), disc(0.5, 0.78, 0.18, "gold"), gleam(0.47, 0.75, 0.05, 0.04, 0, 0.4)},
	candy = {box(0.24, 0.5, 0.16, 0.22, "lite", 0.1, 45), box(0.76, 0.5, 0.16, 0.22, "lite", 0.1, 45), oval(0.5, 0.5, 0.42, 0.32, "base"),
		stick(0.42, 0.38, 0.5, 0.62, 0.04, "white", 0.5, {g = true, a = 0.3}), stick(0.54, 0.36, 0.62, 0.6, 0.04, "white", 0.5, {g = true, a = 0.3})},
	bell = {box(0.5, 0.28, 0.2, 0.08, "base", 0.4), box(0.5, 0.52, 0.44, 0.42, "gold", 0.45), box(0.5, 0.74, 0.58, 0.09, "gold", 0.4), disc(0.5, 0.83, 0.1, "iron"), gleam(0.4, 0.46, 0.06, 0.18, 0, 0.45)},
	sprig = {stick(0.34, 0.86, 0.6, 0.2, 0.04, "leaf", 0.5), oval(0.42, 0.56, 0.26, 0.12, "base", -40), oval(0.6, 0.42, 0.26, 0.12, "base", 30), oval(0.52, 0.26, 0.22, 0.11, "lite", -30), disc(0.62, 0.2, 0.08, "gold")},
	-- Scrolls, banners and containers
	scroll = {box(0.5, 0.5, 0.52, 0.52, "paper", 0.06), box(0.5, 0.24, 0.62, 0.1, "woodlite", 0.5), box(0.5, 0.76, 0.62, 0.1, "woodlite", 0.5),
		box(0.46, 0.42, 0.32, 0.03, "ink", 0.5, 0, {a = 0.45}), box(0.44, 0.52, 0.28, 0.03, "ink", 0.5, 0, {a = 0.45}), disc(0.64, 0.6, 0.15, "base")},
	banner = {stick(0.3, 0.92, 0.3, 0.1, 0.05, "wood", 0.5), box(0.54, 0.4, 0.44, 0.5, "base", 0.05), box(0.43, 0.68, 0.16, 0.16, "base", 0.05, 45), box(0.65, 0.68, 0.16, 0.16, "base", 0.05, 45),
		disc(0.54, 0.38, 0.16, "gold"), box(0.54, 0.16, 0.5, 0.05, "gold", 0.4), disc(0.3, 0.1, 0.07, "gold")},
	casket = {box(0.5, 0.64, 0.7, 0.4, "wood", 0.1), box(0.5, 0.38, 0.7, 0.2, "base", 0.4), box(0.3, 0.56, 0.06, 0.48, "gold", 0.2, 0, NO), box(0.7, 0.56, 0.06, 0.48, "gold", 0.2, 0, NO),
		box(0.5, 0.52, 0.12, 0.14, "gold", 0.25), gleam(0.4, 0.34, 0.2, 0.04, 0, 0.45)},
	coffer = {box(0.5, 0.62, 0.68, 0.42, "iron", 0.12), box(0.5, 0.38, 0.68, 0.16, "base", 0.35), box(0.5, 0.62, 0.68, 0.06, "base", 0.2, 0, NO), box(0.5, 0.54, 0.14, 0.16, "gold", 0.25), gleam(0.36, 0.36, 0.2, 0.04, 0, 0.45)},
	spade = {stick(0.5, 0.12, 0.5, 0.6, 0.065, "wood", 0.4), box(0.5, 0.13, 0.22, 0.07, "wood", 0.4), box(0.5, 0.72, 0.34, 0.34, "base", 0.38), gleam(0.42, 0.68, 0.05, 0.16, 0, 0.45)},
	pouch = {box(0.5, 0.62, 0.58, 0.52, "base", 0.42), box(0.5, 0.35, 0.36, 0.12, "deep", 0.3), box(0.5, 0.41, 0.42, 0.05, "gold", 0.4), disc(0.5, 0.64, 0.14, "lite"), gleam(0.36, 0.56, 0.06, 0.16, 0, 0.4)},
	trap = {box(0.5, 0.6, 0.68, 0.46, "wood", 0.06), stick(0.32, 0.4, 0.32, 0.82, 0.03, "iron", 0.3, NO), stick(0.5, 0.4, 0.5, 0.82, 0.03, "iron", 0.3, NO),
		stick(0.68, 0.4, 0.68, 0.82, 0.03, "iron", 0.3, NO), box(0.5, 0.36, 0.72, 0.08, "base", 0.3), ring(0.5, 0.22, 0.16, 0.14, "iron", 0.03)},
	fuel = {box(0.5, 0.64, 0.58, 0.4, "base", 0.15), box(0.5, 0.52, 0.58, 0.08, "deep", 0.2, 0, NO), halo(0.5, 0.32, 0.4, "flame", 0.6), oval(0.5, 0.32, 0.18, 0.28, "flame")},
	cog = {box(0.5, 0.5, 0.16, 0.8, "base", 0.15), box(0.5, 0.5, 0.16, 0.8, "base", 0.15, 45), box(0.5, 0.5, 0.16, 0.8, "base", 0.15, 90), box(0.5, 0.5, 0.16, 0.8, "base", 0.15, 135),
		disc(0.5, 0.5, 0.6, "base"), disc(0.5, 0.5, 0.24, "deep"), gleam(0.4, 0.38, 0.12, 0.05, -30, 0.45)},
	gloves = {box(0.5, 0.58, 0.42, 0.42, "base", 0.32), box(0.36, 0.32, 0.09, 0.22, "base", 0.45), box(0.47, 0.28, 0.09, 0.24, "base", 0.45), box(0.58, 0.3, 0.09, 0.22, "base", 0.45),
		box(0.72, 0.52, 0.09, 0.2, "base", 0.45, 40), box(0.5, 0.84, 0.46, 0.1, "deep", 0.3)},
	salve = {box(0.5, 0.62, 0.52, 0.42, "glass", 0.22, 0, {o = true, a = 0.2}), oval(0.5, 0.64, 0.42, 0.24, "base", 0, NO), box(0.5, 0.37, 0.56, 0.1, "wood", 0.3), gleam(0.36, 0.6, 0.05, 0.2, 0, 0.45)},
	compost = {oval(0.5, 0.68, 0.74, 0.36, "soil"), oval(0.46, 0.6, 0.44, 0.2, "base", 0, NO), stick(0.5, 0.56, 0.5, 0.32, 0.03, "leaf", 0.5, NO), oval(0.42, 0.32, 0.14, 0.07, "leaf", -30), oval(0.58, 0.3, 0.14, 0.07, "leaf", 30)},
	bait = {oval(0.5, 0.5, 0.5, 0.24, "base", -30), disc(0.38, 0.58, 0.06, "lite", NO), disc(0.5, 0.5, 0.06, "lite", NO), ring(0.7, 0.32, 0.12, 0.12, "iron", 0.03), stick(0.28, 0.66, 0.2, 0.84, 0.04, "steel", 0.5)},
	remains = {stick(0.24, 0.8, 0.76, 0.66, 0.08, "bone", 0.5), stick(0.3, 0.6, 0.72, 0.84, 0.07, "bone", 0.5), disc(0.5, 0.42, 0.38, "bone"), disc(0.43, 0.42, 0.09, "ink", NO), disc(0.57, 0.42, 0.09, "ink", NO), box(0.5, 0.56, 0.18, 0.08, "bone", 0.3)},
	-- Crafting materials
	dust = {oval(0.5, 0.7, 0.74, 0.34, "base"), oval(0.5, 0.6, 0.46, 0.22, "lite", 0, NO), disc(0.32, 0.38, 0.05, "white", {g = true, a = 0.3}), disc(0.66, 0.32, 0.04, "white", {g = true, a = 0.3}), disc(0.52, 0.26, 0.03, "white", {g = true, a = 0.3})},
	essence = {halo(0.5, 0.5, 0.86, "glow", 0.55), disc(0.5, 0.52, 0.46, "base"), oval(0.44, 0.44, 0.2, 0.1, "white", -30, {g = true, a = 0.35}), stick(0.36, 0.72, 0.66, 0.3, 0.04, "lite", 0.5, NO)},
	core = {halo(0.5, 0.5, 0.86, "glow", 0.6), ring(0.5, 0.5, 0.72, 0.72, "metal", 0.07), disc(0.5, 0.5, 0.5, "deep"), disc(0.5, 0.5, 0.28, "lite"), gleam(0.44, 0.44, 0.08, 0.06, 0, 0.35)},
	geode = {oval(0.5, 0.56, 0.7, 0.58, "stone"), oval(0.5, 0.56, 0.48, 0.38, "deep", 0, NO), box(0.42, 0.56, 0.12, 0.12, "base", 0.1, 45, NO), box(0.58, 0.58, 0.12, 0.12, "lite", 0.1, 45, NO), box(0.5, 0.48, 0.1, 0.1, "lite", 0.1, 45, NO)},
	ember = {halo(0.5, 0.58, 0.8, "flame", 0.62), disc(0.5, 0.6, 0.52, "iron"), stick(0.36, 0.5, 0.56, 0.7, 0.03, "flame", 0.5, NO), stick(0.56, 0.44, 0.64, 0.66, 0.03, "flame", 0.5, NO), oval(0.5, 0.36, 0.14, 0.22, "base")},
	glass = {box(0.5, 0.52, 0.56, 0.56, "glass", 0.2, 12, {o = true, a = 0.2}), box(0.5, 0.52, 0.38, 0.38, "lite", 0.2, 12, {a = 0.6}), gleam(0.38, 0.4, 0.05, 0.26, 12, 0.35)},
	vial = {box(0.5, 0.56, 0.22, 0.62, "glass", 0.5, 0, {o = true, a = 0.15}), box(0.5, 0.66, 0.17, 0.38, "base", 0.5, 0, NO), box(0.5, 0.22, 0.2, 0.08, "wood", 0.3), gleam(0.46, 0.5, 0.03, 0.3, 0, 0.4)},
	jelly = {oval(0.5, 0.6, 0.62, 0.5, "base", 0, {o = true, a = 0.2}), disc(0.4, 0.58, 0.1, "lite", NO), disc(0.58, 0.68, 0.07, "lite", NO), gleam(0.4, 0.46, 0.16, 0.07, -20, 0.35)},
	hide = {box(0.5, 0.52, 0.6, 0.56, "base", 0.38, -8), box(0.24, 0.26, 0.14, 0.14, "base", 0.4, 30), box(0.76, 0.26, 0.14, 0.14, "base", 0.4, -30),
		box(0.26, 0.78, 0.14, 0.14, "base", 0.4, -30), box(0.74, 0.78, 0.14, 0.14, "base", 0.4, 30), oval(0.5, 0.52, 0.32, 0.3, "lite", -8, NO)},
	leather = {box(0.5, 0.62, 0.66, 0.36, "deep", 0.14), box(0.5, 0.48, 0.66, 0.36, "base", 0.14), box(0.5, 0.48, 0.56, 0.02, "paper", 0.5, 0, {a = 0.4}), gleam(0.36, 0.38, 0.22, 0.04, 0, 0.45)},
	thread = {box(0.5, 0.52, 0.34, 0.44, "base", 0.2), box(0.5, 0.28, 0.5, 0.08, "wood", 0.4), box(0.5, 0.76, 0.5, 0.08, "wood", 0.4),
		box(0.5, 0.46, 0.34, 0.03, "lite", 0.5, 0, NO), box(0.5, 0.58, 0.34, 0.03, "lite", 0.5, 0, NO), stick(0.66, 0.54, 0.86, 0.84, 0.025, "base", 0.5, NO)},
	cloth = {oval(0.44, 0.58, 0.64, 0.4, "base", -20), disc(0.74, 0.46, 0.3, "lite"), ring(0.74, 0.46, 0.16, 0.16, "deep", 0.03), stick(0.22, 0.74, 0.5, 0.82, 0.03, "lite", 0.5, NO)},
	scale = {oval(0.36, 0.38, 0.3, 0.26, "deep"), oval(0.64, 0.38, 0.3, 0.26, "deep"), oval(0.5, 0.58, 0.34, 0.3, "base"), oval(0.32, 0.66, 0.26, 0.22, "base"),
		oval(0.68, 0.66, 0.26, 0.22, "base"), gleam(0.46, 0.52, 0.1, 0.05, -20, 0.4)},
	shell = {box(0.5, 0.84, 0.18, 0.08, "deep", 0.3), oval(0.5, 0.56, 0.68, 0.52, "base"), stick(0.5, 0.82, 0.5, 0.32, 0.03, "lite", 0.5, NO), stick(0.5, 0.82, 0.3, 0.4, 0.03, "lite", 0.5, NO), stick(0.5, 0.82, 0.7, 0.4, 0.03, "lite", 0.5, NO)},
	pearl = {oval(0.5, 0.72, 0.6, 0.2, "deep"), disc(0.5, 0.52, 0.42, "base"), disc(0.42, 0.44, 0.12, "white", {g = true, a = 0.3}), halo(0.5, 0.52, 0.66, "glow", 0.7)},
	fang = {stick(0.36, 0.22, 0.58, 0.8, 0.16, "bone", 0.5), stick(0.58, 0.8, 0.62, 0.86, 0.06, "bone", 0.5), stick(0.32, 0.2, 0.44, 0.28, 0.14, "base", 0.4), gleam(0.42, 0.4, 0.04, 0.24, -20, 0.4)},
	feather = {oval(0.54, 0.44, 0.26, 0.66, "base", 40), oval(0.58, 0.4, 0.12, 0.5, "lite", 40, NO), stick(0.24, 0.84, 0.74, 0.18, 0.025, "paper", 0.5, NO)},
	key = {ring(0.3, 0.3, 0.3, 0.3, "gold", 0.07), stick(0.38, 0.38, 0.8, 0.8, 0.075, "gold", 0.4), box(0.7, 0.8, 0.08, 0.14, "gold", 0.2, 45), box(0.78, 0.7, 0.08, 0.12, "gold", 0.2, 45), disc(0.3, 0.3, 0.1, "base")},
	coin = {oval(0.5, 0.76, 0.66, 0.22, "deep"), oval(0.5, 0.67, 0.66, 0.22, "base"), oval(0.5, 0.58, 0.66, 0.22, "base"), oval(0.5, 0.49, 0.66, 0.24, "lite"), box(0.5, 0.49, 0.12, 0.08, "deep", 0.1, 45, NO)},
	kit = {box(0.5, 0.62, 0.7, 0.42, "base", 0.12), ring(0.5, 0.36, 0.3, 0.18, "iron", 0.04), box(0.5, 0.56, 0.7, 0.06, "deep", 0.2, 0, NO), box(0.5, 0.58, 0.12, 0.12, "gold", 0.25)},
	hilt = {stick(0.28, 0.82, 0.5, 0.6, 0.08, "leather", 0.45), stick(0.36, 0.46, 0.64, 0.74, 0.1, "base", 0.4), stick(0.5, 0.6, 0.66, 0.44, 0.07, "steel", 0.3), disc(0.25, 0.85, 0.12, "base"), gleam(0.48, 0.56, 0.1, 0.03, 45, 0.45)},
	meat = {stick(0.26, 0.76, 0.42, 0.6, 0.07, "bone", 0.5), oval(0.58, 0.46, 0.56, 0.42, "base", -25), oval(0.66, 0.4, 0.2, 0.14, "lite", -25, NO), disc(0.24, 0.78, 0.1, "bone")},
	ink = {disc(0.46, 0.64, 0.46, "ink"), box(0.46, 0.38, 0.16, 0.1, "ink", 0.3), stick(0.5, 0.42, 0.8, 0.1, 0.03, "paper", 0.5, NO), oval(0.72, 0.2, 0.12, 0.28, "base", 40), gleam(0.38, 0.58, 0.06, 0.1, 0, 0.4)},
}

-- Rules (data-driven by kind; another team's new items fall in automatically).
Theme.ICON_KIND = {weapon = "sword", armor = "chest", tool = "pickaxe", resource = "ore", consumable = "potion", accessory = "charm",
	pet = "pet", petitem = "charm", trail = "scroll", material = "essence", shield = "seal"}
Theme.ICON_SLOT = {helmet = "helmet", chest = "chest", legs = "legs", boots = "boots"}
Theme.ICON_TOOL = {Pickaxe = "pickaxe", Hatchet = "hatchet", Rod = "rod", Hoe = "hoe", Hammer = "hammer"}
Theme.ICON_SKILL = {Mining = "ore", Woodcutting = "log", Fishing = "fish", Farming = "crop"}
Theme.ICON_HELD = {sword = "sword", greatblade = "greatblade", dagger = "dagger", maul = "maul", glaive = "glaive", shortbow = "bow", longbow = "bow",
	staff = "staff", wand = "wand", shield = "seal", pickaxe = "pickaxe", hatchet = "hatchet", rod = "rod", hoe = "hoe", hammer = "hammer"}
-- Weapon silhouettes by name (Data.Held's patterns): checked in order.
Theme.ICON_WEAPON_NAMES = {{"Greatblade", "greatblade"}, {"Cleaver", "greatblade"}, {"Claymore", "greatblade"}, {"Dagger", "dagger"}, {"Fang", "dagger"},
	{"Knife", "dagger"}, {"Maul", "maul"}, {"Hammer", "maul"}, {"Glaive", "glaive"}, {"Spear", "glaive"}, {"Halberd", "glaive"}}
Theme.ICON_CATEGORY = {ammo = "arrow", bait = "bait", beaconTool = "striker", craftTool = "crafttool", fertiliser = "compost", gem = "gem", roughGem = "roughgem",
	gloves = "gloves", glyph = "glyph", tablet = "glyph", pouch = "pouch", remains = "remains", rune = "rune", shard = "crystal", trap = "trap",
	treatment = "salve", warp = "scroll", workerChest = "coffer", workerFuel = "fuel", workerUpgrade = "cog", banner = "banner", casket = "casket",
	emote = "scroll", scroll = "scroll", spade = "spade", teleport = "scroll", potion = "potion", buff = "flask", food = "meal", seed = "seed"}
-- Id keywords per kind (first match wins), checked after the category.
Theme.ICON_KEYWORDS = {
	material = {{"Ingot", "bar"}, {"wood", "log"}, {"Plank", "log"}, {"Timber", "log"}, {"Heads", "arrowhead"}, {"Shaft", "shaft"}, {"Bowstring", "thread"}, {"String", "thread"}, {"Thread", "thread"},
		{"Silk", "thread"}, {"Coil", "thread"}, {"Bolt", "cloth"}, {"Leather", "leather"}, {"Hide", "hide"}, {"Pelt", "hide"}, {"Plate", "scale"},
		{"Scale", "scale"}, {"Chitin", "scale"}, {"Shell", "shell"}, {"Pearl", "pearl"}, {"Knot", "pearl"}, {"Fang", "fang"}, {"Barb", "fang"},
		{"Horn", "fang"}, {"Plume", "feather"}, {"Feather", "feather"}, {"Quill", "feather"}, {"Keystone", "key"}, {"Key", "key"}, {"Dust", "dust"},
		{"Grit", "dust"}, {"Ash", "dust"}, {"Sand", "dust"}, {"sand", "dust"}, {"Spore", "dust"}, {"Starcore", "core"}, {"Core", "core"}, {"Geode", "geode"},
		{"Cinder", "ember"}, {"Candy", "candy"}, {"Orb", "orb"}, {"Bauble", "orb"}, {"Globe", "orb"}, {"Lens", "lens"}, {"Vial", "vial"},
		{"Oil", "vial"}, {"Ichor", "vial"}, {"MoltenGlass", "glass"}, {"Glass", "glass"}, {"Jelly", "jelly"}, {"Shard", "crystal"},
		{"Crystal", "crystal"}, {"Stormglass", "crystal"}, {"Fragment", "crystal"}, {"Tome", "tome"}, {"Ink", "ink"}, {"Seal", "seal"},
		{"Sigil", "seal"}, {"Crest", "seal"}, {"Mark", "seal"}, {"Token", "coin"}, {"Skymark", "coin"}, {"Satchel", "pouch"}, {"Kit", "kit"},
		{"Hilt", "hilt"}, {"Haunch", "meat"}, {"Shank", "meat"}, {"Raw", "meat"}, {"Essence", "essence"}},
	accessory = {{"Ring", "ring"}, {"Band", "ring"}, {"Signet", "ring"}, {"Necklace", "amulet"}, {"Amulet", "amulet"}, {"Locket", "amulet"},
		{"Pendant", "amulet"}, {"Pearl", "amulet"}, {"Heartstone", "amulet"}, {"Medallion", "amulet"}, {"Lantern", "lantern"}, {"Censer", "lantern"},
		{"Crown", "crown"}, {"Halo", "crown"}, {"Diadem", "crown"}, {"Sigil", "seal"}, {"Seal", "seal"}, {"Emblem", "seal"}, {"Crest", "seal"},
		{"Orb", "orb"}, {"Orrery", "orb"}, {"Astrolabe", "orb"}, {"Compass", "orb"}, {"Tome", "tome"}, {"Quiver", "quiver"}, {"Mantle", "cloak"},
		{"Gauntlet", "gauntlet"}, {"Bracer", "gauntlet"}, {"Cord", "ring"}, {"Monocle", "lens"}, {"Bead", "pearl"}},
	petitem = {{"Collar", "collar"}, {"Tag", "collar"}, {"Candy", "candy"}, {"Bell", "bell"}, {"Lens", "lens"}, {"Prism", "crystal"}, {"Pendant", "amulet"},
		{"Ribbon", "sprig"}, {"Clover", "sprig"}, {"Sprig", "sprig"}, {"Pouch", "pouch"}, {"Anklet", "ring"}, {"Thimble", "charm"}},
	consumable = {{"Tonic", "potion"}, {"Cooked", "cooked"}, {"Pie", "pie"}, {"Tart", "pie"}, {"Roast", "roast"}, {"Skewer", "roast"}, {"Haunch", "roast"},
		{"Stew", "meal"}, {"Broth", "meal"}, {"Banquet", "meal"}, {"Feast", "meal"}, {"Ration", "meal"}, {"Cocoa", "meal"}},
	resource = {{"Seeds", "seed"}, {"Spores", "seed"}, {"Bulb", "seed"}, {"Pit", "seed"}, {"Bud", "seed"}, {"Aetherite", "crystal"}, {"Prismite", "crystal"}, {"Celestium", "crystal"}},
	trail = {{"Spade", "spade"}, {"Casket", "casket"}, {"Banner", "banner"}},
	weapon = {}, armor = {}, tool = {}, pet = {},
}
-- Kinds whose id keywords beat the category (a "food" that is a Cooked fish).
Theme.ICON_KEYWORD_FIRST = {consumable = true}
-- Compressed materials keep the family of the item they compress.
Theme.ICON_MODIFIERS = {{"Condensed", "condensed"}, {"Radiant", "radiant"}}
Theme.ICON_GEAR = {weapon = true, armor = true, tool = true, accessory = true}
Theme.items = nil -- Data.Items, set by Theme.useItems (resolves a compressed item's base)
Theme.petLooks = nil -- Data.PetDepth.Looks (species -> {form}); pets draw their form's motif
function Theme.useItems(items, petLooks)
	if type(items) == "table" then Theme.items = items end
	if type(petLooks) == "table" then Theme.petLooks = petLooks end
end
-- Pet form → motif ("pet_flyer" …); unknown forms keep the generic pet egg.
Theme.ICON_PET_FORMS = {flyer = "pet_flyer", quad = "pet_quad", shell = "pet_shell", hopper = "pet_hopper", float = "pet_float"}

local function keyword(list, id)
	for _, entry in ipairs(list or {}) do if string.find(id, entry[1], 1, true) then return entry[2] end end
	return nil
end
local function weaponFamily(def)
	if type(def.heldClass) == "string" and Theme.ICON_HELD[def.heldClass] then return Theme.ICON_HELD[def.heldClass], "held" end
	local name = tostring(def.name or def.id or "")
	if def.style == "ranged" then return "bow", "style" end
	if def.style == "magic" then
		local wand = string.find(name, "Wand", 1, true) ~= nil or (type(def.magic) == "table" and type(def.magic.elements) == "table" and #def.magic.elements == 0)
		return if wand then "wand" else "staff", "style"
	end
	local named = keyword(Theme.ICON_WEAPON_NAMES, name)
	if named then return named, "name" end
	return "sword", "kind"
end
-- Pure: def (+ optional items table) → icon spec {family, rule, modifier, rarity,
-- rank, gear, halo, color, key}; rule says which data decided ("fallback" only
-- for a missing def or an unknown kind).
function Theme.iconSpec(def, items)
	items = items or Theme.items
	if type(def) ~= "table" then return {family = "gem", rule = "fallback", rarity = "Common", rank = 1, key = "fallback"} end
	local id = tostring(def.id or def.name or "")
	local kind, family, rule, modifier = def.kind, nil, nil, nil
	for _, m in ipairs(Theme.ICON_MODIFIERS) do
		if string.sub(id, 1, #m[1]) == m[1] and #id > #m[1] then
			local baseId = string.sub(id, #m[1] + 1)
			local base = type(items) == "table" and items[baseId]
			if type(base) == "table" and base ~= def then
				local inner = Theme.iconSpec(base, items)
				family, rule, modifier = inner.family, "condensed:" .. inner.rule, m[2]
			end
		end
	end
	if not family then
		if kind == "weapon" then family, rule = weaponFamily(def)
		elseif kind == "armor" then family, rule = Theme.ICON_SLOT[def.slot], "slot"
		elseif kind == "tool" then family, rule = Theme.ICON_TOOL[def.toolKind] or Theme.ICON_HELD[def.heldClass or ""], "tool"
		elseif kind == "pet" then
			local looks = Theme.petLooks
			local look = type(looks) == "table" and looks[def.pet or ""]
			local form = (type(look) == "table" and look.form) or def.petForm
			if form and Theme.ICON_PET_FORMS[form] then family, rule = Theme.ICON_PET_FORMS[form], "petForm" end
		end
		if not family and Theme.ICON_KEYWORD_FIRST[kind or ""] then
			local hit = keyword(Theme.ICON_KEYWORDS[kind], id)
			if hit then family, rule = hit, "keyword" end
		end
		if not family and def.category and Theme.ICON_CATEGORY[def.category] then family, rule = Theme.ICON_CATEGORY[def.category], "category" end
		if not family and kind == "accessory" and def.category == "jewellery" then
			family, rule = keyword(Theme.ICON_KEYWORDS.accessory, id), "keyword"
			if not family then family, rule = "orb", "category" end
		end
		if not family and Theme.ICON_KEYWORDS[kind or ""] then
			local hit = keyword(Theme.ICON_KEYWORDS[kind], id)
			if hit then family, rule = hit, "keyword" end
		end
		if not family and kind == "resource" and Theme.ICON_SKILL[def.skill or ""] then family, rule = Theme.ICON_SKILL[def.skill], "skill" end
		if not family and kind == "material" and def.heldClass == "striker" then family, rule = "striker", "held" end
		if not family and Theme.ICON_KIND[kind or ""] then family, rule = Theme.ICON_KIND[kind], "kind" end
	end
	if not family or not Theme.ICON_MOTIFS[family] then family, rule = "gem", "fallback" end
	local rarity = Theme.rarity(def.rarity or "Common")
	local spec = {family = family, rule = rule, modifier = modifier, rarity = def.rarity or "Common", rank = rarity.rank,
		gear = Theme.ICON_GEAR[kind or ""] == true, color = type(def.color) == "string" and def.color or "9FB4C8"}
	spec.halo = spec.rank >= 3
	spec.key = table.concat({family, modifier or "", spec.color, spec.rarity, spec.gear and "g" or ""}, "|")
	return spec
end
function Theme.shapeOf(def) return Theme.iconSpec(def).family end

-- Template cache (unparented icon trees, cloned per use). Phones keep fewer.
-- Templates are built at a size bucket (ICON_BUCKETS) and clones are scaled to
-- the requested size (every layer is scale-positioned), so a page of mixed
-- sizes shares a handful of templates. Released icons (Theme.releaseIcons) go
-- to a bounded free list per key and are reused by the next render.
Theme.IconCache = {templates = {}, max = 160, compactMax = 72, compact = false, builds = 0, clones = 0, evictions = 0, tick = 0, count = 0,
	pool = {}, pooled = 0, poolMax = 96, compactPoolMax = 40, reused = 0}
Theme.ICON_BUCKETS = {24, 32, 40, 48, 64}
Theme.ICON_SMALL = 36 -- below this, gleams and tiny details are dropped
function Theme.iconBucket(px)
	px = tonumber(px) or 32
	for _, b in ipairs(Theme.ICON_BUCKETS) do if px <= b then return b end end
	return Theme.ICON_BUCKETS[#Theme.ICON_BUCKETS]
end
local function trimIconCache()
	local cache = Theme.IconCache
	local max = if cache.compact then cache.compactMax else cache.max
	while cache.count > max do
		local oldestKey, oldest = nil, math.huge
		for k, e in pairs(cache.templates) do if e.used < oldest then oldestKey, oldest = k, e.used end end
		if not oldestKey then break end
		cache.templates[oldestKey].template:Destroy()
		cache.templates[oldestKey] = nil
		cache.count -= 1
		cache.evictions += 1
	end
	local poolMax = if cache.compact then cache.compactPoolMax else cache.poolMax
	for key, list in pairs(cache.pool) do
		while cache.pooled > poolMax and #list > 0 do table.remove(list):Destroy(); cache.pooled -= 1 end
		if #list == 0 then cache.pool[key] = nil end
	end
end
-- The satchel layout (hud.client.lua) is the one owner of this flag; shrinking
-- trims the cache and the free list at once.
function Theme.iconCacheCompact(compact)
	local was = Theme.IconCache.compact
	Theme.IconCache.compact = compact == true
	if Theme.IconCache.compact and not was then trimIconCache() end
end
-- Live ViewportFrame previews (the atlas's 3D thumbnails) are bounded: only
-- icons at least ICON_VIEWPORT_MIN px wide may use one, at most ICON_VIEWPORTS
-- per page (phones fewer); everything else is the cached vector icon.
Theme.ICON_VIEWPORT_MIN = 56
Theme.ICON_VIEWPORTS = {desktop = 6, compact = 2}
function Theme.iconViewportAllowed(size, used, compact)
	local cap = if compact then Theme.ICON_VIEWPORTS.compact else Theme.ICON_VIEWPORTS.desktop
	return (tonumber(size) or 0) >= Theme.ICON_VIEWPORT_MIN and (tonumber(used) or 0) < cap
end
Theme.ICON_LAYER_MAX = 12

-- Layers kept at a small size: no gleams and no tiny details (< 1.2% of the box).
function Theme.iconLayerKept(L, px)
	if px >= Theme.ICON_SMALL then return true end
	local flags = L[8] or NO
	if flags.g then return false end
	return L[3] * L[4] >= 0.012 or flags.soft == true
end
local function drawLayer(holder, L, tones, px, z)
	local tone = tones[L[6]] or tones.base
	local flags = L[8] or NO
	local f = make("Frame", holder, {Name = "Layer", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(L[1], L[2]), Size = UDim2.fromScale(L[3], L[4]),
		Rotation = L[5], BackgroundColor3 = C.white, BorderSizePixel = 0, Active = false, ZIndex = z})
	if L[7] and L[7] > 0 then make("UICorner", f, {CornerRadius = UDim.new(math.min(0.5, L[7]), 0)}) end
	if flags.ring then
		f.BackgroundTransparency = 1
		make("UIStroke", f, {Color = tone, Thickness = math.max(1, math.floor(px * flags.ring + 0.5))})
		return f
	end
	if flags.g then
		f.BackgroundColor3, f.BackgroundTransparency = C.white, flags.a or 0.5
		return f
	end
	if flags.soft then
		-- Glow halo: two concentric translucent discs (no images), brighter inside.
		local a = flags.a or 0.6
		f.BackgroundColor3, f.BackgroundTransparency = tone, a + (1 - a) * 0.55
		local inner = make("Frame", f, {Name = "Core", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromScale(0.66, 0.66),
			BackgroundColor3 = tone, BackgroundTransparency = a, BorderSizePixel = 0, Active = false, ZIndex = z})
		make("UICorner", inner, {CornerRadius = UDim.new(0.5, 0)})
		return f
	end
	f.BackgroundTransparency = flags.a or 0
	make("UIGradient", f, {Name = "Light", Rotation = Theme.ICON_LIGHT - L[5], Color = ColorSequence.new(lighten(tone, 0.38), darken(tone, 0.36))})
	if flags.o then make("UIStroke", f, {Color = darken(tone, 0.68), Thickness = if px >= 40 then 1.5 else 1, Transparency = 0.1}) end
	return f
end
-- Builds a fresh icon tree (no cache).
function Theme.buildIcon(def, size, spec)
	spec = spec or Theme.iconSpec(def)
	local px = if typeof(size) == "UDim2" then size.X.Offset else (size or 32)
	local holder = make("Frame", nil, {Name = "Icon", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
		Size = if typeof(size) == "UDim2" then size else UDim2.fromOffset(px, px), BackgroundTransparency = 1, Active = false})
	local tones = Theme.iconTones(def)
	local r = Theme.rarity(spec.rarity)
	tones.rarity = r.color
	local z = 1
	if spec.halo then
		-- Rarity halo (Rare and above): a soft disc in the rarity colour behind the art.
		local h = drawLayer(holder, halo(0.5, 0.52, 0.92, "rarity", if spec.rank >= 5 then 0.62 else 0.74), tones, px, z)
		h.Name = "RarityHalo"
	end
	if spec.modifier then
		-- Compressed block behind the art; Radiant adds a glow and a spark.
		local back = drawLayer(holder, box(0.5, 0.54, 0.84, 0.8, "deep", 0.18, 0, {o = true, a = 0.25}), tones, px, z)
		back.Name = "Compressed"
		drawLayer(holder, box(0.5, 0.54, 0.7, 0.66, "base", 0.16, 0, {a = 0.6}), tones, px, z).Name = "CompressedFace"
		if spec.modifier == "radiant" then drawLayer(holder, halo(0.5, 0.5, 1, "glow", 0.45), tones, px, z).Name = "Radiance" end
	end
	local art = make("Frame", holder, {Name = "Art", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromScale(if spec.modifier then 0.8 else 1, if spec.modifier then 0.8 else 1), BackgroundTransparency = 1, Active = false})
	local artPx = px * (if spec.modifier then 0.8 else 1)
	for _, L in ipairs(Theme.ICON_MOTIFS[spec.family]) do
		if Theme.iconLayerKept(L, artPx) then drawLayer(art, L, tones, artPx, z) end
	end
	if spec.modifier then
		drawLayer(holder, box(0.84, 0.16, 0.2, 0.2, if spec.modifier == "radiant" then "gold" else "lite", 0.1, 45), tones, px, z).Name = "CompressedBadge"
		if spec.modifier == "radiant" and px >= Theme.ICON_SMALL then drawLayer(holder, disc(0.84, 0.16, 0.08, "white", NO), tones, px, z).Name = "Spark" end
	end
	if spec.gear and spec.rank >= 2 then
		-- Gear: a rarity gem in the top-right corner (the rarity frame's jewel).
		drawLayer(holder, box(0.86, 0.14, 0.15, 0.15, "rarity", 0.1, 45), tones, px, z).Name = "RarityGem"
	end
	local veil = make("Frame", holder, {Name = "Veil", BackgroundColor3 = C.void, BackgroundTransparency = 0.45, Size = UDim2.fromScale(1, 1), BorderSizePixel = 0,
		Visible = false, Active = false})
	Theme.corner(veil, 4)
	holder:SetAttribute("Shape", spec.family)
	return holder
end
-- Draws the icon for `def` into `parent` (size: UDim2 or px): a pooled icon,
-- or a clone of the cached template for that spec and size bucket (built once),
-- sized to the request.
function Theme.icon(parent, def, size)
	local spec = Theme.iconSpec(def)
	local w = if typeof(size) == "UDim2" then size.X.Offset else (tonumber(size) or 32)
	local bucket = Theme.iconBucket(w)
	local cache = Theme.IconCache
	local key = spec.key .. "@" .. bucket
	cache.tick += 1
	local icon
	local free = cache.pool[key]
	if free and #free > 0 then
		icon = table.remove(free)
		cache.pooled -= 1
		cache.reused += 1
	else
		local entry = cache.templates[key]
		if not entry then
			entry = {template = Theme.buildIcon(def, bucket, spec), used = cache.tick}
			cache.templates[key] = entry
			cache.builds += 1
			cache.count += 1
			trimIconCache()
		else
			cache.clones += 1
		end
		entry.used = cache.tick
		icon = entry.template:Clone()
	end
	icon.Size = if typeof(size) == "UDim2" then size else UDim2.fromOffset(w, w)
	icon:SetAttribute("Shape", spec.family)
	icon:SetAttribute("IconKey", key)
	icon.Parent = parent
	return icon
end
-- A trade / page medallion: one motif family drawn in a single colour (the
-- townsfolk nameplates' trade medallion, §52 QC M2). Not cached (built once per rig).
function Theme.motifIcon(parent, family, hex, px)
	family = if Theme.ICON_MOTIFS[family] then family else "gem"
	local spec = {family = family, rule = "motif", rarity = "Common", rank = 1, gear = false, halo = false, color = hex, key = family .. "|" .. tostring(hex)}
	local icon = Theme.buildIcon({color = hex}, px or 30, spec)
	icon.Parent = parent
	return icon
end
-- §61 skill icons: one §52 motif per skill, drawn in the skill's colour
-- (skill lists, the skills page, XP toasts).
Theme.SKILL_ICONS = {Combat = "sword", Mining = "pickaxe", Woodcutting = "hatchet", Fishing = "rod", Farming = "hoe", Smithing = "hammer", Cooking = "meal",
	Alchemy = "flask", Enchanting = "tome", Taming = "collar", Dungeoneering = "key", Carpentry = "cog", Ranged = "bow", Magic = "staff", Fletching = "arrow",
	Glyphcraft = "glyph", Agility = "feather", Hunter = "trap", Prayer = "amulet", Thieving = "gloves", Slayer = "dagger", Crafting = "ring", Beaconry = "ember",
	Runebinding = "rune", Skysailing = "banner"}
function Theme.skillIcon(parent, skill, px, hex)
	local icon = Theme.motifIcon(parent, Theme.SKILL_ICONS[skill] or "gem", hex or "F7C548", px or 24)
	icon.Name = "SkillIcon"
	icon.AnchorPoint, icon.Position = Vector2.zero, UDim2.new() -- top-left placed (item icons are centre-anchored)
	icon:SetAttribute("Skill", skill)
	return icon
end
-- Hands every icon under `container` back to the free list (call before a page
-- is cleared); returns how many were kept for reuse.
function Theme.releaseIcons(container)
	local cache = Theme.IconCache
	local poolMax = if cache.compact then cache.compactPoolMax else cache.poolMax
	local kept = 0
	if not container then return 0 end
	for _, d in ipairs(container:GetDescendants()) do
		local key = d.Name == "Icon" and d:GetAttribute("IconKey")
		if type(key) == "string" and cache.pooled < poolMax then
			d.Parent = nil
			local veil = d:FindFirstChild("Veil")
			if veil then veil.Visible = false end
			cache.pool[key] = cache.pool[key] or {}
			table.insert(cache.pool[key], d)
			cache.pooled += 1
			kept += 1
		end
	end
	return kept
end

------------------------------------------------------------------------------
-- Item slot: well + rarity border + pictogram + stack count + cooldown sweep.
-- Name it yourself; children: Well, Rarity (UIStroke), Icon, Count, Sweep,
-- Glow (hover / selected), Tag (corner tag, e.g. "E" for equipped), Key (hotkey).
------------------------------------------------------------------------------
function Theme.slot(parent, opts)
	opts = opts or {}
	local size = opts.size or 44
	local b = make("TextButton", parent, {Name = opts.name or "Slot", Text = "", AutoButtonColor = false, BackgroundColor3 = C.inset,
		BackgroundTransparency = opts.transparency or 0.05, BorderSizePixel = 0, Size = UDim2.fromOffset(size, size), Position = opts.position or UDim2.new(),
		LayoutOrder = opts.order or 0, Selectable = true})
	Theme.corner(b, 4)
	make("UIGradient", b, {Name = "Vignette", Rotation = 90, Color = ColorSequence.new(rgb("1C2633"), rgb("0A0E14"))})
	make("UIStroke", b, {Name = "Rarity", Color = Theme.rarity("Common").frameColor, Thickness = 2, Transparency = 0.6})
	local glow = make("Frame", b, {Name = "Glow", BackgroundColor3 = C.white, BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), Active = false, ZIndex = 2})
	Theme.corner(glow, 4)
	local sweep = make("Frame", b, {Name = "Sweep", AnchorPoint = Vector2.new(0, 1), Position = UDim2.fromScale(0, 1), Size = UDim2.fromScale(1, 0),
		BackgroundColor3 = C.void, BackgroundTransparency = 0.35, BorderSizePixel = 0, Active = false, ZIndex = 4, Visible = false})
	Theme.corner(sweep, 4)
	Theme.label(b, {Name = "Count", AnchorPoint = Vector2.new(1, 1), Position = UDim2.new(1, -3, 1, -2), Size = UDim2.fromOffset(size - 4, 12),
		Font = Theme.font.number, TextSize = 9, TextColor3 = C.text, TextXAlignment = Enum.TextXAlignment.Right,
		TextStrokeTransparency = 0.15, TextStrokeColor3 = C.void, Text = "", ZIndex = 5, TextTruncate = Enum.TextTruncate.None})
	local tag = Theme.label(b, {Name = "Tag", Position = UDim2.fromOffset(2, 2), Size = UDim2.fromOffset(13, 13), BackgroundTransparency = 0, BackgroundColor3 = C.gold,
		Font = Theme.font.heading, TextSize = 10, TextColor3 = C.onGold, TextXAlignment = Enum.TextXAlignment.Center, Text = "E", Visible = false, ZIndex = 5})
	Theme.corner(tag, 3)
	if opts.key then
		Theme.label(b, {Name = "Key", Position = UDim2.fromOffset(3, 2), Size = UDim2.fromOffset(12, 10), Font = Theme.font.number, TextSize = 8,
			TextColor3 = C.dim, Text = tostring(opts.key), ZIndex = 5})
	end
	return b
end
-- Fills a slot. data: {id, def, count, equipped, locked, selected, cooldown (0..1), placeholder}.
-- The pictogram is rebuilt only when the item changes (ItemId attribute).
function Theme.setSlot(b, data)
	data = data or {}
	local def = data.def
	local id = if def then data.id or def.id or "" else ""
	if b:GetAttribute("ItemId") ~= id then
		b:SetAttribute("ItemId", id)
		local old = b:FindFirstChild("Icon")
		if old then old:Destroy() end
		if def then
			local px = b.Size.X.Offset
			local icon = Theme.icon(b, def, math.floor(px * 0.72))
			icon.ZIndex = 3
		end
	end
	local r = Theme.rarity(def and def.rarity or "Common")
	-- §61: rarity pips (shape, not hue alone) and the Legendary+ shimmer.
	Theme.rarityPips(b, if def then def.rarity else "Common", if b.Size.X.Offset < 40 then 2 else 3)
	-- QC L7: slots of 44 px and up also carry the tier letter (top right), so
	-- tiers with similar pips (Divine / Special) never rely on hue.
	if b.Size.X.Offset >= 44 then
		local letter = b:FindFirstChild("TierLetter")
		if not letter then
			letter = Theme.label(b, {Name = "TierLetter", AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -3, 0, 2), Size = UDim2.fromOffset(12, 12),
				Font = Theme.font.number, TextSize = Theme.minText.counter, TextXAlignment = Enum.TextXAlignment.Right, TextStrokeTransparency = 0.15,
				TextStrokeColor3 = C.void, TextTruncate = Enum.TextTruncate.None, ZIndex = 5, Text = ""})
		end
		local rr = Theme.rarity(if def then def.rarity else "Common")
		letter.Text = if def and rr.rank >= 2 then rr.letter else ""
		letter.TextColor3 = Color3.fromHex(rr.text)
	end
	Theme.shimmer(b, if def then def.rarity else "Common")
	local stroke = b:FindFirstChild("Rarity")
	stroke.Color = if def then r.frameColor else C.line
	stroke.Transparency = if not def then 0.5 elseif r.rank <= 1 then 0.45 else 0.05
	local count = data.count or 0
	b:FindFirstChild("Count").Text = if def and count > 1 then Theme.shortCount(count) else ""
	b:FindFirstChild("Tag").Visible = data.equipped == true
	b:FindFirstChild("Glow").BackgroundTransparency = if data.selected then 0.86 else 1
	local icon = b:FindFirstChild("Icon")
	local veil = icon and icon:FindFirstChild("Veil")
	if veil then veil.Visible = data.locked == true end
	local cd = math.clamp(tonumber(data.cooldown) or 0, 0, 1)
	b:FindFirstChild("Sweep").Visible = cd > 0
	b:FindFirstChild("Sweep").Size = UDim2.fromScale(1, cd)
end
function Theme.shortCount(n)
	n = math.floor(tonumber(n) or 0)
	if n >= 1e6 then return (string.format("%.1fM", n / 1e6):gsub("%.0M", "M")) end
	if n >= 1e4 then return math.floor(n / 1000) .. "k" end
	return tostring(n)
end
function Theme.commas(n)
	local s = tostring(math.floor(tonumber(n) or 0))
	local neg = s:sub(1, 1) == "-"
	if neg then s = s:sub(2) end
	s = s:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
	return (if neg then "-" else "") .. s
end
-- (gsub returns two values; callers only ever see the string.)

------------------------------------------------------------------------------
-- Buttons, tabs and bars
------------------------------------------------------------------------------
local TONES = {
	primary = {bg = "F7C548", text = "2A1A04", hi = "FFF0B8", lo = "8A5A10"},
	secondary = {bg = "223042", text = "F3EEE2", hi = "F0CE82", lo = "3E2C15"},
	danger = {bg = "3A1A1A", text = "FF9A8C", hi = "FF8A7A", lo = "5A1A12"},
	selected = {bg = "1F4A44", text = "BFFFF0", hi = "6FE3C8", lo = "174038"},
	ghost = {bg = "111822", text = "A9B4C0", hi = "6E7A88", lo = "1A2431"},
}
function Theme.tone(b, tone)
	local t = TONES[tone] or TONES.secondary
	b.BackgroundColor3, b.TextColor3 = rgb(t.bg), rgb(t.text)
	local rim = b:FindFirstChild("Rim")
	if rim then rim:FindFirstChildOfClass("UIGradient").Color = ColorSequence.new(rgb(t.hi), rgb(t.lo)) end
	b:SetAttribute("Tone", tone)
end
-- opts: name, position, size, anchor, tone, textSize, order.
function Theme.button(parent, caption, opts)
	opts = opts or {}
	local b = make("TextButton", parent, {Name = opts.name or (tostring(caption) .. "Button"), Text = caption, AutoButtonColor = false, BorderSizePixel = 0,
		Font = Theme.font.label, TextSize = opts.textSize or Theme.text.label, Position = opts.position or UDim2.new(), Size = opts.size or UDim2.fromOffset(96, 34),
		AnchorPoint = opts.anchor or Vector2.zero, LayoutOrder = opts.order or 0, TextTruncate = Enum.TextTruncate.AtEnd, Selectable = true})
	Theme.corner(b, 5)
	Theme.sheen(b, 1, 0.78)
	Theme.rim(b, 1.5)
	Theme.tone(b, opts.tone or "secondary")
	Theme.press(b) -- §61 hover wash + press scale (lazy; reduced-motion aware)
	return b
end
-- A row of tabs (segmented control). Returns {name → button}.
function Theme.tabs(parent, names, selected, onPick, opts)
	opts = opts or {}
	local row = make("Frame", parent, {Name = opts.name or "Tabs", BackgroundColor3 = C.void, BackgroundTransparency = 0.35, BorderSizePixel = 0,
		Position = opts.position or UDim2.new(), Size = opts.size or UDim2.new(1, 0, 0, 32)})
	Theme.corner(row, 5)
	make("UIStroke", row, {Color = C.line, Thickness = 1})
	make("UIListLayout", row, {FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 3), SortOrder = Enum.SortOrder.LayoutOrder,
		VerticalAlignment = Enum.VerticalAlignment.Center})
	make("UIPadding", row, {PaddingLeft = UDim.new(0, 3), PaddingRight = UDim.new(0, 3)})
	local buttons = {}
	for i, name in ipairs(names) do
		local b = Theme.button(row, name, {name = "Tab" .. name, order = i, size = UDim2.new(1 / #names, -3, 1, -6), textSize = opts.textSize or 12})
		b.Activated:Connect(function() if onPick then onPick(name) end end)
		buttons[name] = b
	end
	Theme.selectTab(buttons, selected)
	return buttons, row
end
function Theme.selectTab(buttons, selected)
	for name, b in pairs(buttons) do Theme.tone(b, if name == selected then "primary" else "ghost") end
end
-- Progress bar: sunken track, gradient fill with gloss, centred caption.
function Theme.bar(parent, opts)
	opts = opts or {}
	local height = opts.height or 14
	local color = opts.color or C.xp
	local track = make("Frame", parent, {Name = opts.name or "Bar", BackgroundColor3 = C.void, BackgroundTransparency = 0.1, BorderSizePixel = 0,
		Position = opts.position or UDim2.new(), Size = opts.size or UDim2.new(1, 0, 0, height), AnchorPoint = opts.anchor or Vector2.zero})
	Theme.corner(track, 3)
	make("UIStroke", track, {Color = C.frameLo, Thickness = 1})
	local fill = make("Frame", track, {Name = "Fill", BackgroundColor3 = color, BorderSizePixel = 0, Size = UDim2.fromScale(0, 1)})
	Theme.corner(fill, 3)
	make("UIGradient", fill, {Rotation = 90, Color = ColorSequence.new(lighten(color, 0.35), darken(color, 0.25))})
	make("Frame", fill, {Name = "Gloss", BackgroundColor3 = C.white, BackgroundTransparency = 0.78, BorderSizePixel = 0, Position = UDim2.fromOffset(1, 1),
		Size = UDim2.new(1, -2, 0.38, 0)})
	Theme.label(track, {Name = "Caption", Text = "", Size = UDim2.fromScale(1, 1), TextXAlignment = Enum.TextXAlignment.Center, Font = Theme.font.label,
		TextSize = opts.textSize or math.max(10, height - 3), TextStrokeTransparency = 0.25, TextStrokeColor3 = C.void, ZIndex = 2})
	return track
end
function Theme.setBar(track, fraction, caption)
	fraction = math.clamp(tonumber(fraction) or 0, 0, 1)
	if fraction ~= fraction then fraction = 0 end
	local fill = track:FindFirstChild("Fill")
	fill.Size = UDim2.fromScale(fraction, 1)
	fill.Visible = fraction > 0
	if caption ~= nil then track:FindFirstChild("Caption").Text = caption end
end

------------------------------------------------------------------------------
-- Tooltip: a lore card sized to its lines (pooled labels, one per line).
------------------------------------------------------------------------------
function Theme.tooltip(parent)
	local tip = Theme.frame(parent, {name = "Tooltip", size = UDim2.fromOffset(250, 60), transparency = 0.04, ornate = false, rimThickness = 1.5, zIndex = 50})
	tip.Visible = false
	tip.AutomaticSize = Enum.AutomaticSize.Y
	local list = tip:FindFirstChild("Body")
	list.AutomaticSize = Enum.AutomaticSize.Y
	list.Size = UDim2.new(1, 0, 0, 0)
	make("UIListLayout", list, {SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 1)})
	make("UIPadding", list, {PaddingTop = UDim.new(0, 8), PaddingBottom = UDim.new(0, 8), PaddingLeft = UDim.new(0, 10), PaddingRight = UDim.new(0, 10)})
	return tip
end
-- lines: Theme.lore output. at: Vector2 anchor point on screen; screen: Vector2.
function Theme.showTooltip(tip, lines, at, screen)
	local list = tip:FindFirstChild("Body")
	local pool = {}
	for _, child in ipairs(list:GetChildren()) do if child:IsA("TextLabel") then pool[child.LayoutOrder] = child end end
	local height = 16
	for i, line in ipairs(lines) do
		local l = pool[i]
		if not l then
			l = Theme.label(list, {Name = "Line" .. i, LayoutOrder = i, Size = UDim2.new(1, 0, 0, 15), RichText = true, TextWrapped = true,
				TextTruncate = Enum.TextTruncate.None, ZIndex = 51, AutomaticSize = Enum.AutomaticSize.Y})
		end
		l.Visible = true
		l.Text = line.text
		l.TextColor3 = rgb(line.color or Theme.hex.dim)
		l.Font = if line.title then Theme.font.heading elseif line.bold then Theme.font.label else Theme.font.body
		l.TextSize = if line.title then 15 elseif line.blank then 6 else 12
		l.Size = UDim2.new(1, 0, 0, if line.blank then 6 elseif line.title then 18 else 15)
		height += if line.blank then 7 elseif line.title then 19 else 16 + 15 * math.floor(#(line.text:gsub("<[^>]+>", "")) / 40)
	end
	for i, l in pairs(pool) do if i > #lines then l.Visible = false end end
	local width = 250
	screen = screen or Vector2.new(1366, 768)
	at = at or Vector2.new(0, 0)
	local x = math.clamp(at.X + 16, 4, math.max(4, screen.X - width - 4))
	if at.X + 16 + width > screen.X then x = math.max(4, at.X - width - 12) end
	local y = math.clamp(at.Y, 4, math.max(4, screen.Y - height - 4))
	tip.Position = UDim2.fromOffset(x, y)
	tip.Size = UDim2.fromOffset(width, 0)
	tip.Visible = true
	tip:SetAttribute("EstimatedHeight", height)
	return x, y, width, height
end

------------------------------------------------------------------------------
-- Item lore (pure): SkyBlock-style tooltip lines for an item definition.
-- ctx: {Data, count, equipped, levels = {Skill = level}, enchants = {id = level},
--       bagged (accessory in the bag), examine (OSRS examine text first)}.
-- Each line: {text, color (hex), title?, bold?, blank?, kind}.
------------------------------------------------------------------------------
local STAT_FALLBACK = {damage = {"Damage", "FF5555"}, damagePercent = {"Damage", "FF5555", true}, lifesteal = {"Lifesteal", "FF5555", true},
	magicalPower = {"Magical Power", "FFAA00"}}
local function escape(text) return (tostring(text):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")) end
Theme.escape = escape
function Theme.kindLabel(def)
	if type(def) ~= "table" then return "ITEM" end
	local kind = def.kind
	if kind == "weapon" then return if def.style == "ranged" then "BOW" elseif def.style == "magic" then "STAFF" else "SWORD" end
	if kind == "armor" then return ({helmet = "HELMET", chest = "CHESTPLATE", legs = "LEGGINGS", boots = "BOOTS"})[def.slot] or "ARMOR" end
	if kind == "tool" then return string.upper(def.toolKind or "TOOL") end
	if kind == "consumable" then return if def.category == "potion" then "POTION" elseif def.category == "buff" then "FEAST" else "FOOD" end
	if def.category == "ammo" then return "ARROWS" end
	if kind == "accessory" then return "ACCESSORY" end
	if kind == "pet" then return "PET" end
	if kind == "resource" then return "RESOURCE" end
	return "MATERIAL"
end
function Theme.lore(def, ctx)
	ctx = ctx or {}
	local Data = ctx.Data
	local lines = {}
	local function add(text, color, extra)
		local line = {text = text, color = color}
		for k, v in pairs(extra or {}) do line[k] = v end
		table.insert(lines, line)
		return line
	end
	if type(def) ~= "table" then
		add("Unknown item", Theme.hex.ember, {title = true, kind = "name"})
		return lines
	end
	local rarity = Theme.rarity(def.rarity)
	add(escape(def.name or def.id or "Item") .. (if (ctx.count or 0) > 1 then " <font color=\"#A9B4C0\">x" .. Theme.commas(ctx.count) .. "</font>" else ""),
		rarity.hex, {title = true, kind = "name"})
	local sub = string.lower(Theme.kindLabel(def))
	add(sub:sub(1, 1):upper() .. sub:sub(2) .. (if def.tier then "  ·  Tier " .. def.tier else ""), Theme.hex.faint, {kind = "kind"})
	local stats = type(def.stats) == "table" and def.stats or nil
	if stats and next(stats) then
		add("", nil, {blank = true})
		local order = (Data and Data.StatOrder) or {}
		local seen = {}
		local keys = {}
		for _, k in ipairs({"damage", "damagePercent"}) do if stats[k] then table.insert(keys, k); seen[k] = true end end
		for _, k in ipairs(order) do if stats[k] and not seen[k] then table.insert(keys, k); seen[k] = true end end
		local rest = {}
		for k in pairs(stats) do if not seen[k] then table.insert(rest, k) end end
		table.sort(rest)
		for _, k in ipairs(rest) do table.insert(keys, k) end
		for _, k in ipairs(keys) do
			local v = tonumber(stats[k])
			if v and v ~= 0 then
				local sdef = Data and Data.Stats and Data.Stats[k]
				local name = if sdef then sdef.name else (STAT_FALLBACK[k] and STAT_FALLBACK[k][1] or k)
				local percent = if sdef then sdef.percent else (STAT_FALLBACK[k] and STAT_FALLBACK[k][3])
				local good = if k == "damage" or k == "strength" or k == "critDamage" or k == "critChance" or k == "damagePercent" then "FF5555" else "55FF55"
				add(escape(name) .. ": <font color=\"#" .. good .. "\">" .. (if v > 0 then "+" else "") .. Theme.commas(v) .. (if percent then "%" else "") .. "</font>",
					Theme.hex.dim, {kind = "stat", stat = k})
			end
		end
	end
	if type(def.heal) == "number" then add("Restores <font color=\"#FF5555\">" .. def.heal .. " ❤ Health</font>" .. (if def.recovery then ", " .. def.recovery .. "s recovery" else ""), Theme.hex.dim, {kind = "stat"}) end
	if type(def.buff) == "table" and type(def.buff.stats) == "table" then
		local parts = {}
		for k, v in pairs(def.buff.stats) do
			local sdef = Data and Data.Stats and Data.Stats[k]
			table.insert(parts, "+" .. v .. " " .. (if sdef then sdef.name else k))
		end
		table.sort(parts)
		add("Buff: <font color=\"#55FF55\">" .. escape(table.concat(parts, ", ")) .. "</font> for " .. math.floor((def.buff.duration or 0) / 60) .. " min", Theme.hex.dim, {kind = "stat"})
	end
	local enchants = type(ctx.enchants) == "table" and ctx.enchants or nil
	if enchants and next(enchants) then
		local parts = {}
		for id, level in pairs(enchants) do
			local e = Data and Data.Enchants and Data.Enchants[id]
			table.insert(parts, (if e then e.name else id) .. " " .. tostring(level))
		end
		table.sort(parts)
		add("", nil, {blank = true})
		add(escape(table.concat(parts, ", ")), "8C9BFF", {kind = "enchant"})
	end
	local ability = def.ability
	if type(ability) == "table" and type(ability.text) == "string" then
		add("", nil, {blank = true})
		add("Ability: " .. escape(ability.name or "Surge") .. "  <font color=\"#F7C548\"><b>RIGHT CLICK</b></font>", Theme.hex.gold, {kind = "ability", bold = true})
		add(escape(ability.text), Theme.hex.dim, {kind = "ability"})
	end
	if type(def.description) == "string" and def.description ~= "" then
		add("", nil, {blank = true})
		add(escape(def.description), Theme.hex.faint, {kind = "description"})
	end
	if type(def.requires) == "table" and next(def.requires) then
		local parts, unmet = {}, false
		for skill, need in pairs(def.requires) do
			if type(need) == "number" then
				local have = ctx.levels and tonumber(ctx.levels[skill]) or 0
				if have < need then unmet = true end
				table.insert(parts, skill .. " " .. need)
			end
		end
		table.sort(parts)
		if #parts > 0 then add("Requires " .. escape(table.concat(parts, ", ")), if unmet then Theme.hex.ember else Theme.hex.faint, {kind = "requires", unmet = unmet}) end
	end
	if ctx.equipped then add("Currently equipped", Theme.hex.mint, {kind = "state"}) end
	if ctx.bagged then add("In your accessory bag", Theme.hex.mint, {kind = "state"}) end
	-- SkyBlock footer (§34): the bold RARITY TYPE line, the sell price, then the
	-- yellow click prompt (the satchel's left-click action; ctx.click = false
	-- hides it, a string replaces it).
	add("", nil, {blank = true})
	add("<b>" .. string.upper(def.rarity or "Common") .. " " .. Theme.kindLabel(def) .. "</b>", rarity.hex, {kind = "rarity", bold = true})
	if tonumber(def.value) then add("Sell price: <font color=\"#F7C548\">" .. Theme.commas(def.value) .. " coins</font>" .. (if (ctx.count or 0) > 1 then " each" else ""), Theme.hex.faint, {kind = "value"}) end
	-- Market price (§33 IslePriceCheckLocal text, passed in by the caller).
	if type(ctx.price) == "string" and ctx.price ~= "" then add("Market: <font color=\"#F7C548\">" .. escape(ctx.price) .. "</font>", Theme.hex.faint, {kind = "price"}) end
	local click = Theme.clickPrompt(def, ctx)
	if click then add(click, Theme.hex.prompt, {kind = "click", bold = true}) end
	return lines
end
-- The yellow click line for an item: ctx.click (string) or the first context
-- option's verb ("Click to wield!"), plus "Right-click for options." when more exist.
Theme.CLICK_WORDS = {Wield = "wield", Equip = "equip", Unequip = "unequip", Eat = "eat", Drink = "drink", Use = "use", Hotbar = "move it to your hotbar"}
function Theme.clickPrompt(def, ctx)
	ctx = ctx or {}
	if ctx.click == false then return nil end
	if type(ctx.click) == "string" then return ctx.click end
	if type(def) ~= "table" or type(def.id) ~= "string" then return nil end
	local options = Theme.itemActions(def, ctx)
	local first = options[1]
	if not first then return nil end
	local word = Theme.CLICK_WORDS[first.id]
	if first.id == "Use" and def.kind == "pet" then word = "adopt" end
	if first.id == "Use" and (def.kind == "resource" or def.kind == "material") then word = "view its collection" end
	if first.id == "Unequip" and def.kind == "accessory" then word = "remove it" end
	if not word then return "Right-click for options!" end
	return "Click to " .. word .. "!" .. (if #options > 1 then "  Right-click for options." else "")
end
-- OSRS examine text: the description, or a short line from the kind.
function Theme.examine(def)
	if type(def) ~= "table" then return "Nothing interesting happens." end
	if type(def.description) == "string" and def.description ~= "" then return def.name .. ": " .. def.description end
	return def.name .. ": a " .. string.lower(Theme.kindLabel(def)) .. "."
end

------------------------------------------------------------------------------
-- Context menu (pure): the options for an item, each mapped to an existing
-- server verb (or a local action). ctx: {count, equipped, bagged, canAdopt, upgraded}.
-- Option: {id, label, verb?, arg?, local?, confirm?, danger?}
--   Wield/Equip → equip "<id>" (Unequip → unequip "<slot>")
--   Eat/Drink   → consume "<id>"      Use (pet) → petAdopt "<id>"
--   Equip (accessory) → accessory "<id>" (toggles the bag)
--   Sell        → sell "<id>" (whole stack, merchant price; not while equipped; always confirms)
--   Sell…       → local "sellQty": the quantity picker (sell "<id>:<n>"), when 2+ can be sold
--   Drop        → drop "<id>" (whole stack, confirm; §29)
--   Move to hotbar → local (ReplicatedStorage.HotbarApi "assign")
--   Examine     → local (examine text toast)
------------------------------------------------------------------------------
Theme.GEAR_SLOTS = {weapon = true, helmet = true, chest = true, legs = true, boots = true, ammo = true}
function Theme.itemActions(def, ctx)
	ctx = ctx or {}
	local out = {}
	if type(def) ~= "table" or type(def.id) ~= "string" then return out end
	local id = def.id
	local function add(o) table.insert(out, o) end
	if def.kind == "weapon" or (def.slot and Theme.GEAR_SLOTS[def.slot] and def.kind ~= "tool") then
		if ctx.equipped then add({id = "Unequip", label = "Unequip", verb = "unequip", arg = def.slot})
		else add({id = if def.kind == "weapon" then "Wield" else "Equip", label = if def.kind == "weapon" then "Wield" else "Equip", verb = "equip", arg = id}) end
	elseif def.kind == "consumable" then
		local drink = def.category == "potion" or def.category == "buff"
		add({id = if drink then "Drink" else "Eat", label = if drink then "Drink" else "Eat", verb = "consume", arg = id})
	elseif def.kind == "accessory" then
		add({id = if ctx.bagged then "Unequip" else "Equip", label = if ctx.bagged then "Remove from bag" else "Equip", verb = "accessory", arg = id})
	elseif def.kind == "pet" then
		add({id = "Use", label = "Use (adopt)", verb = "petAdopt", arg = id})
	elseif def.kind == "resource" or def.kind == "material" then
		add({id = "Use", label = "Use", ["local"] = "use"})
	end
	add({id = "Hotbar", label = "Move to hotbar", ["local"] = "hotbar"})
	add({id = "Examine", label = "Examine", ["local"] = "examine"})
	if not ctx.equipped and not ctx.bagged then
		-- Sell always confirms (as the atlas does); with upgrades (reforge, stars,
		-- tome, enchantments) the server keeps the upgraded copy (§29 last-copy rule):
		-- spares say "spares", and the last upgraded copy offers neither verb, only
		-- an explanation (the server would refuse both).
		local count = ctx.count or 1
		if ctx.upgraded == true and count <= 1 then
			add({id = "Kept", label = "Upgraded: kept", ["local"] = "kept"})
		elseif ctx.upgraded == true then
			add({id = "Sell", label = "Sell " .. (count - 1) .. " spare" .. (if count > 2 then "s" else ""), verb = "sell", arg = id, confirm = true, upgraded = true})
			if count > 2 then add({id = "SellQty", label = "Sell…", ["local"] = "sellQty", max = count - 1}) end
			add({id = "Drop", label = "Drop spares", verb = "drop", arg = id, confirm = true, danger = true, upgraded = true})
		else
			add({id = "Sell", label = "Sell" .. (if count > 1 then " all" else ""), verb = "sell", arg = id, confirm = true, upgraded = false})
			if count > 1 then add({id = "SellQty", label = "Sell…", ["local"] = "sellQty", max = count}) end
			add({id = "Drop", label = "Drop", verb = "drop", arg = id, confirm = true, danger = true, upgraded = false})
		end
	end
	return out
end

------------------------------------------------------------------------------
-- Sorting (pure): ids sorted by mode ("rarity" | "name" | "kind" | "value").
------------------------------------------------------------------------------
Theme.SORTS = {"rarity", "name", "kind", "value"}
local KIND_RANK = {weapon = 1, armor = 2, tool = 3, accessory = 4, consumable = 5, pet = 6, resource = 7, material = 8}
function Theme.sortItems(ids, Items, mode)
	local function def(id) return Items[id] or {} end
	table.sort(ids, function(a, b)
		local da, db = def(a), def(b)
		local ra, rb = Theme.rarity(da.rarity).rank, Theme.rarity(db.rarity).rank
		if mode == "name" then return tostring(da.name or a) < tostring(db.name or b) end
		if mode == "value" then
			if (da.value or 0) ~= (db.value or 0) then return (da.value or 0) > (db.value or 0) end
		elseif mode == "kind" then
			local ka, kb = KIND_RANK[da.kind] or 9, KIND_RANK[db.kind] or 9
			if ka ~= kb then return ka < kb end
		end
		if ra ~= rb then return ra > rb end
		return tostring(da.name or a) < tostring(db.name or b)
	end)
	return ids
end

------------------------------------------------------------------------------
-- HUD lanes (pure). Every HUD script places itself from this one table so the
-- pieces never collide (verify-ui.luau checks it at 1366x768, 844x390 and
-- 730x303). The bottom centre belongs to the 9-slot hotbar (hotbar.client.lua):
-- slot 52 px (46 on short screens), gap 4, 6 px from the bottom, with a 70 px
-- band above it for the action bar and toasts.
-- opts: {touch, satchelOpen, satchelWidth, lift, context, spellSlots, prayer, boss}
-- §65 context: which context panels are on screen: any of "ship", "duel",
-- "feature" joined with "+" ("none" / nil = none; Theme.HUD_CONTEXTS lists all
-- eight). The lanes a live panel would cross step aside (toasts rise over the
-- ship HUD, the phone coach chip yields the left column to the feature card,
-- the target panel stands down for the duel HUD, the phone ship strip yields
-- the top lane to a duel). When opts.context is nil the published holders
-- decide (Theme.hudContext), so every caller sees the same layout.
-- §65 bars: combat.client.lua passes spellSlots (spell buttons on the bar) and
-- prayer (the quick bar shows) and publishes the resulting L.lift as
-- IsleHudLift; every other caller passes lift (default: the published value)
-- and gets the same chips, toasts and ship HUD. L.spellBar / L.prayerBar are
-- only present when spellSlots is given.
------------------------------------------------------------------------------
Theme.HOTBAR = {count = 9, slot = 52, slotCompact = 46, gap = 4, bottom = 6, reserve = 70}
Theme.HUD_CONTEXTS = {"none", "ship", "duel", "feature", "ship+duel", "ship+feature", "duel+feature", "ship+duel+feature"}
Theme.FEATURE_WIDTH = 300 -- the tall-screen feature card (left column); the coach card docks right of it in the feature context
function Theme.hudContext(player)
	local ok, ctx = pcall(function()
		local p = player or Theme.localPlayer()
		if not p then return nil end
		local parts = {}
		if p:GetAttribute("IsleSlot_shipHud") ~= nil then table.insert(parts, "ship") end
		-- A fighter (DuelLive) or a spectator in the stands (duel.client.lua claims the slot).
		if p:GetAttribute("DuelLive") == true or p:GetAttribute("IsleSlot_duelHud") ~= nil then table.insert(parts, "duel") end
		if p:GetAttribute("IsleSlot_featureHud") ~= nil then table.insert(parts, "feature") end
		return if #parts > 0 then table.concat(parts, "+") else nil
	end)
	return if ok then ctx else nil
end
-- The published height of the spell / prayer bars (combat.client.lua).
function Theme.hudLift(player)
	local ok, lift = pcall(function()
		local p = player or Theme.localPlayer()
		return p and tonumber(p:GetAttribute("IsleHudLift")) or 0
	end)
	return if ok and lift then lift else 0
end
function Theme.hudLayout(w, h, opts)
	opts = opts or {}
	local ctx = opts.context
	if ctx == nil then ctx = Theme.hudContext() end
	if ctx == "none" or ctx == "" then ctx = nil end
	local inShip = ctx ~= nil and string.find(ctx, "ship", 1, true) ~= nil
	local inDuel = ctx ~= nil and string.find(ctx, "duel", 1, true) ~= nil
	local inFeature = ctx ~= nil and string.find(ctx, "feature", 1, true) ~= nil
	local short = h < 520
	local tiny = h < 340
	local touch = opts.touch == true or short
	local L = {w = w, h = h, short = short, tiny = tiny, touch = touch, edge = 10, context = ctx}
	local HB = Theme.HOTBAR
	local slot = if short then HB.slotCompact else HB.slot
	-- §61: a narrow (portrait) screen shrinks the slots so the bar never overflows.
	slot = math.min(slot, math.floor((w - 20 - (HB.count - 1) * HB.gap) / HB.count))
	local hbw = HB.count * slot + (HB.count - 1) * HB.gap
	L.hotbar = {x = math.floor((w - hbw) / 2), y = h - HB.bottom - slot, w = hbw, h = slot, slot = slot}
	L.band = {x = L.hotbar.x, y = L.hotbar.y - HB.reserve, w = hbw, h = HB.reserve}
	-- Action bar: hotbar-wide on desktop; on short screens it narrows so the left
	-- column trackers (x <= 194) and the touch Attack column stay clear.
	local ah = if tiny then 20 elseif short then 26 else 30
	local aw = if short then math.min(hbw, w - 2 * 204) else hbw
	L.action = {x = math.floor((w - aw) / 2), y = L.hotbar.y - 6 - ah, w = aw, h = ah}
	-- Toasts sit on the band's top edge (bottom offset from the screen foot).
	L.toastBottom = h - L.band.y + 6
	-- §65 combat bars (combat.client.lua) and the touch Attack button. The spell
	-- bar (a style chip and n slots) sits in the bottom-right corner, left of the
	-- Attack button; when that would reach over the hotbar it is "stacked" in
	-- the band over the action bar (centred on tall screens; on short screens
	-- left-aligned after the heart chip, which shares its row). The prayer quick
	-- bar rides above it (on short screens it always stacks). L.lift is what
	-- combat publishes as IsleHudLift: screen foot to the top of the bars, minus
	-- the 44 px base.
	local barSize, barGap = if short then 44 else 48, 4
	local prayerSlot = if barSize < 48 then 30 else 34
	local prayerWidth = prayerSlot + 12 + 5 * (prayerSlot + 4)
	local attackRight = if touch then 96 else 10
	L.attackButton = {x = w - 10 - 78, y = h - 4 - 78, w = if touch then 78 else 0, h = 78}
	local stackLift = barSize + 6 + (h - L.action.y + 4 - 44)
	local lift = math.clamp(tonumber(opts.lift) or Theme.hudLift() or 0, 0, 260)
	local spellSlots, prayerOn = opts.spellSlots, opts.prayer == true
	local stacked
	if spellSlots ~= nil then
		local width = barSize + spellSlots * (barSize + barGap)
		stacked = w - attackRight - width < L.hotbar.x + L.hotbar.w + 8 or (short and prayerOn)
		lift = (if stacked then stackLift else barSize + 6) + (if prayerOn then prayerSlot + 6 else 0)
	else
		stacked = lift >= stackLift - 0.5
		prayerOn = lift >= (if stacked then stackLift else barSize + 6) + prayerSlot
	end
	L.lift, L.stacked = lift, stacked
	local spellY = if stacked then L.action.y - 4 - barSize else h - 44 - barSize
	local prayerY = spellY - 6 - prayerSlot
	-- The top of the stacked bars (nil when they sit in the corner or are hidden).
	local barsTop = if stacked then (if prayerOn then prayerY else spellY) else nil
	local shortStack = short and stacked
	-- Short screens: right of the heart chip (and of the left column's trackers).
	local stackX = math.max(L.band.x + 44 + 6, 10 + (if short then 184 else 250) + 6)
	if spellSlots ~= nil then
		local width = barSize + spellSlots * (barSize + barGap)
		local sx, px
		if shortStack then sx, px = stackX, stackX
		elseif stacked then sx, px = math.floor((w - width) / 2), math.floor((w - prayerWidth) / 2)
		else sx, px = w - attackRight - width, w - attackRight - prayerWidth end
		L.spellBar = {x = sx, y = spellY, w = width, h = barSize, slot = barSize, gap = barGap, stacked = stacked}
		L.prayerBar = {x = px, y = prayerY, w = if prayerOn then prayerWidth else 0, h = prayerSlot, slot = prayerSlot, gap = 4, width = prayerWidth}
	end
	-- The x-range the stacked bars can take (their widest: six spell slots).
	local barsLeft, barsRight = nil, nil
	if stacked then
		local widest = math.max(barSize + 6 * (barSize + barGap), prayerWidth)
		if shortStack then barsLeft, barsRight = stackX, stackX + widest
		else barsLeft, barsRight = math.floor((w - widest) / 2), math.floor((w - widest) / 2) + widest end
	end
	local function overBars(x, ww) return barsTop ~= nil and x < barsRight and barsLeft < x + ww end
	-- Minimap: top-left. Desktop: map, info strip and a controls row below;
	-- touch / short: a 44 px controls column right of the map, info inside the map.
	local map = if tiny then 96 elseif short then 118 else 156
	L.map = {x = 10, y = 8, size = map}
	if touch then
		L.mapInfo = {x = 10, y = 8 + map - 22, w = map, h = 22, inside = true}
		L.mapControls = {x = 10 + map + 4, y = 8, w = 44, h = map, column = true}
		L.mapBlock = {x = 10, y = 8, w = map + 4 + 44, h = math.max(map, 92)}
	else
		L.mapInfo = {x = 10, y = 8 + map + 4, w = map, h = 26}
		L.mapControls = {x = 10, y = 8 + map + 4 + 26 + 4, w = map, h = 30}
		L.mapBlock = {x = 10, y = 8, w = map, h = map + 4 + 26 + 4 + 30}
	end
	-- Status orbs (overlay.client.lua, §34): Health, Prayer, Speed, Special beside
	-- the minimap. Desktop: a column of four 34 px orbs right of the map; touch:
	-- a 2 × 2 grid of 44 px orbs right of the controls column (touch floor).
	do
		local size, cols = if touch then 44 else 34, if touch then 2 else 1
		local x = if touch then L.mapControls.x + L.mapControls.w + 6 else L.map.x + map + 6
		local rows = math.ceil(4 / cols)
		L.orbs = {x = x, y = 8, size = size, cols = cols, gap = 4, w = cols * size + (cols - 1) * 4, h = rows * size + (rows - 1) * 4}
	end
	L.leftTop = L.mapBlock.y + L.mapBlock.h + 6
	L.leftWidth = if short then 184 else 250
	-- Sidebar (top-right scoreboard) with its dock row of buttons.
	local sw = if short then 156 else 214
	local sh = if tiny then 112 elseif short then 150 elseif touch then 234 else 226
	L.sidebar = {x = w - 10 - sw, y = 8, w = sw, h = sh}
	L.rightTop = L.sidebar.y + L.sidebar.h + 6
	-- The satchel panel docks under the sidebar on desktop (pinned option); on
	-- short screens it opens as a centred modal.
	local satW = opts.satchelWidth or 360
	if short then
		local mh = math.min(h - 16, 360)
		L.satchel = {x = math.floor((w - 420) / 2), y = math.floor((h - mh) / 2), w = 420, h = mh, modal = true}
	else
		L.satchel = {x = w - 10 - satW, y = L.rightTop, w = satW, h = math.min(372, h - L.rightTop - 140), modal = false}
	end
	-- Right column (party / minigame / lair HUDs, world boss board): under the
	-- sidebar, stepping left of a docked satchel; rightWidth is its widest HUD.
	L.rightEdge = if opts.satchelOpen and not short then w - 10 - satW - 8 else w - 10
	L.rightWidth = if short then 100 else 220 -- the widest right-column HUD (phones fold theirs to 96–100 px)
	-- Top lane between the map block and the sidebar (target panel, banners).
	-- (It starts right of the status orbs, which sit right of the minimap block.)
	L.lane = {left = math.max(L.mapBlock.x + L.mapBlock.w, L.orbs.x + L.orbs.w) + 10, right = L.sidebar.x - 10}
	-- Action label (§34, OSRS "verb target / N more options"): the top of the top
	-- lane, left of the centred target / boss panel (≤ 420 px wide from y 10).
	-- Mouse only: w = 0 on touch layouts or when the lane is too narrow.
	local alw = math.min(360, math.floor(w / 2) - 218 - L.lane.left)
	L.actionLabel = {x = L.lane.left, y = 8, w = if alw >= 180 and not touch then alw else 0, h = 34}
	-- XP lane (hud.client.lua: OSRS XP drops and the skill progress toast): its
	-- own column left of the right column, from rightTop, clear of the left
	-- column. Phones: one row (toast | drops) under the Wayfinder toast slot;
	-- desktop: drops over the toast. A narrow window with a docked satchel moves
	-- the lane under the right column instead.
	local leftLimit = 10 + L.leftWidth + 8
	local xr = L.rightEdge - L.rightWidth - 8
	if tiny then
		-- The smallest phones: one compact toast ("+48 Mining", level bar) between
		-- the Wayfinder toast (ends y 139), the prayer / spell bars and the right
		-- column; the drops column folds into it.
		L.xpToast = {x = xr - 120, y = 140, w = 120, h = 36, compact = true}
		L.xpDrops = {x = xr, y = 140, w = 0, h = 0, lines = 0}
	elseif short then
		local dw, tw, th = 120, 190, 46
		L.xpDrops = {x = xr - dw, y = L.rightTop, w = dw, h = th, lines = 2}
		L.xpToast = {x = xr - dw - 6 - tw, y = L.rightTop, w = tw, h = th}
	else
		local dw, tw = 170, 230
		local x, y = xr, L.rightTop
		if xr - tw < leftLimit then x, y = L.rightEdge, L.rightTop + 192 end
		L.xpDrops = {x = x - dw, y = y, w = dw, h = 120, lines = 5}
		L.xpToast = {x = x - tw, y = y + 126, w = tw, h = 46}
	end
	-- §65 top lane (combat.client.lua target / boss panel and event banner,
	-- nav.client.lua Wayfinder toast, duel.client.lua duel HUD, the phone ship
	-- strip): one stack from y 8. An item centres on the screen when that fits
	-- the lane, else centres in the lane (shrunk to it).
	local function inLane(wanted, y, hh)
		local left, right = L.lane.left, L.lane.right
		if w / 2 - wanted / 2 >= left and w / 2 + wanted / 2 <= right then return {x = math.floor(w / 2 - wanted / 2), y = y, w = wanted, h = hh} end
		if right - left >= 220 then
			local ww = math.min(wanted, right - left)
			return {x = left + math.floor((right - left - ww) / 2), y = y, w = ww, h = hh}
		end
		return nil
	end
	do
		-- Duel HUD: centred in the top lane, compact on touch with 44 px controls.
		local lw = L.lane.right - L.lane.left
		local dw = math.max(0, math.min(420, lw))
		local dx = L.lane.left + math.floor((lw - dw) / 2)
		-- Clear of the mouse action label (top-left of the lane) when the lane allows.
		local al = L.actionLabel
		if al.w > 0 and dx < al.x + al.w + 6 then
			dx = al.x + al.w + 6
			dw = math.max(0, math.min(dw, L.lane.right - dx))
		end
		L.duelHud = {x = dx, y = 8, w = dw, h = if touch then 118 else 104, compact = touch}
		local panelW, gap = if opts.boss then 380 else 300, if short then 4 else 8
		local y
		local panel = inLane(panelW, 10, 58)
		local banner = panel and inLane(460, 76, 34)
		local column = banner == nil -- a very narrow lane: the panel and banner stack at the top of the left column
		if column then
			panel = {x = 10, y = L.leftTop, w = math.max(160, math.min(panelW, L.lane.right - 10)), h = 58, column = true}
			banner = {x = 10, y = L.leftTop + 58 + 8, w = math.max(160, math.min(460, L.lane.right - 10)), h = 34, column = true}
		end
		if inDuel then
			-- The duel HUD shows the foe; the target panel stands down.
			panel.w, panel.h = 0, 0
			y = if column then 10 else L.duelHud.y + L.duelHud.h + gap
		else
			y = if column then 10 else 68 + gap
		end
		L.targetPanel = panel
		local laneW = math.max(0, L.lane.right - L.lane.left)
		if short then
			-- Short screens. The ship HUD is a one-row strip under the target panel
			-- (it yields the lane to a duel HUD: both do not fit a phone).
			if inShip then
				local sw, sh = math.min(384, laneW), if tiny then 36 else 52
				local x = L.lane.left + math.floor((laneW - sw) / 2)
				if inDuel then
					L.shipHud = {x = x, y = y, w = 0, h = 0, compact = true, strip = true}
				elseif sw < 280 then
					-- A narrow phone (no real lane): between the minimap block and the
					-- sidebar, under the status orbs.
					local left, right = L.mapBlock.x + L.mapBlock.w + 4, L.sidebar.x - 4
					sw = math.max(0, math.min(316, right - left))
					local sy = math.max(y, L.orbs.y + L.orbs.h + 4)
					L.shipHud = {x = left + math.floor((right - left - sw) / 2), y = sy, w = sw, h = sh, compact = true, strip = true}
					y = sy + sh + 4
				else
					L.shipHud = {x = x, y = y, w = sw, h = sh, compact = true, strip = true}
					y += sh + 4
				end
			end
			-- One notice row for every transient line (the event banner, the
			-- Wayfinder toast, raid notices, Theme.toast): they queue through
			-- Theme.notice("toastStack"), one at a time, between the lane stack and
			-- the XP row.
			local xpTop = L.xpToast.y
			local ny = math.max(y, xpTop - 4 - 36)
			local nw = math.min(420, laneW)
			L.toastStack = {x = L.lane.left + math.floor((laneW - nw) / 2), y = ny, w = nw, h = math.max(20, xpTop - 4 - ny), rows = 1, compact = true, queue = "toastStack"}
			-- (A very narrow lane: the row is the banner's place in the left column.)
			if column then L.toastStack = {x = banner.x, y = banner.y, w = banner.w, h = banner.h, rows = 1, compact = true, queue = "toastStack"} end
			L.toastStack.row = L.toastStack.h
			L.eventBanner = {x = L.toastStack.x, y = ny, w = 0, h = 0, queue = "toastStack"}
			L.wayToast = {x = L.toastStack.x, y = ny, w = 0, h = 0, queue = "toastStack"}
		else
			if not column then banner = inLane(460, y, 34) or banner end
			L.eventBanner = banner
			local wy = if column then 118 else y + 34 + 8
			local ww = math.max(200, math.min(380, laneW))
			L.wayToast = inLane(380, wy, 40) or {x = L.lane.left + math.floor((laneW - ww) / 2), y = wy, w = ww, h = 40}
			L.wayToast.queue = "wayToast"
		end
	end
	-- Level-up banner (ui.client.lua): centred under the top lane's stack on wide
	-- screens (stepping left of the XP lane on a narrow window); on short
	-- screens it sits in the XP row between the left column and the XP toast,
	-- so it never covers the XP lane (phones: same row).
	if short then
		local x0 = math.max(L.lane.left, leftLimit)
		local x1 = L.xpToast.x - 6
		local bw = math.min(340, x1 - x0)
		L.levelBanner = {x = x0 + math.floor((x1 - x0 - bw) / 2), y = if tiny then 112 else L.xpToast.y, w = bw, h = if tiny then 60 else 52, slim = true}
	else
		local bw = math.min(if w < 900 then 340 else 440, math.floor(w * 0.9))
		local x, y = math.floor((w - bw) / 2), L.wayToast.y + L.wayToast.h + 6
		local xpLeft, xpTop = math.min(L.xpDrops.x, L.xpToast.x), math.min(L.xpDrops.y, L.xpToast.y)
		-- (A feature card owns the left column up to Theme.FEATURE_WIDTH.)
		local left = if inFeature then math.max(leftLimit, 10 + Theme.FEATURE_WIDTH + 8) else leftLimit
		if x + bw > xpLeft - 6 and y + 82 > xpTop - 6 then
			local x0 = math.max(left, math.min(x, xpLeft - 6 - bw))
			bw = math.max(0, math.min(bw, xpLeft - 6 - x0))
			x = x0
		end
		L.levelBanner = {x = x, y = y, w = bw, h = 82, slim = false}
	end
	-- Chat: kept to the bottom-left on desktop, clear of the hotbar and under the
	-- left column (tutorial 66 + lap 70 + traps 30 with their gaps: 176 px).
	-- §34: the chat filter tabs (All / Game / Public / Private / Crew / Trade) take
	-- the lane's top row and the docked window sits under them. Touch layouts keep
	-- Roblox's chat position, so the tab row is desktop-only (w = 0 on touch).
	local chatTop = math.max(h - 300, L.leftTop + 176 + 6)
	local chatW = math.max(0, L.hotbar.x - 24)
	L.chatTabs = {x = 10, y = chatTop, w = if touch then 0 else math.min(chatW, 6 * 64 + 5 * 3), h = 26, gap = 3}
	L.chat = {x = 10, y = chatTop + 30, w = chatW, h = math.max(0, h - 10 - chatTop - 30)}
	-- §34: the item pickup feed ("+3 Copperstone Ore"). Tall screens: under the
	-- XP toast in the XP lane (up to five 20 px lines, clear of the hotbar band);
	-- short screens: two 18 px lines (150 px) at the right edge above the touch Attack
	-- button (78 px, 4 px from the foot).
	if short then
		local fh = 2 * 18
		L.pickupFeed = {x = w - 10 - 150, y = h - 4 - 78 - 6 - fh, w = 150, h = fh, lines = 2, row = 18}
	else
		local y = L.xpToast.y + L.xpToast.h + 6
		local lines = math.clamp(math.floor((L.band.y - 8 - y) / 20), 0, 5)
		L.pickupFeed = {x = L.xpToast.x, y = y, w = L.xpToast.w, h = lines * 20, lines = lines, row = 20}
		if lines < 2 then
			-- No room under the toast (a narrow window with a docked satchel): the
			-- feed takes the column left of the XP lane, level with the drops.
			local right = math.min(L.xpDrops.x, L.xpToast.x) - 8
			local x = math.max(leftLimit, right - 220)
			local n = math.clamp(math.floor((L.band.y - 8 - L.xpDrops.y) / 20), 0, 5)
			L.pickupFeed = {x = x, y = L.xpDrops.y, w = right - x, h = n * 20, lines = n, row = 20}
		end
	end
	-- §43 Tutorial coach cards (tutorial.client.lua). Tall screens: a docked card
	-- right of the left column, under the level-up banner, left of the XP lane and
	-- pickup feed, above the chat lane and the announcement toast (never over the
	-- hotbar or the action bar); collapsed, it keeps only its 44 px header row.
	-- Short screens: the card opens as a centred modal (like the phone satchel)
	-- that ends above the action bar; collapsed it is a 44 px chip at the top of
	-- the left column (it steps aside while the lap / trap trackers show there).
	if short then
		-- Between the status orbs and the sidebar, so the minimap, orbs and sidebar
		-- stay readable; above the hotbar band (action bar, spell bar, notices).
		local floorY = L.band.y - 6
		local x0, x1 = L.orbs.x + L.orbs.w + 6, L.sidebar.x - 6
		local mw = math.min(400, x1 - x0)
		local mh = math.min(188, floorY - 8)
		L.coach = {x = x0 + math.floor((x1 - x0 - mw) / 2), y = math.max(8, math.floor((floorY - mh) / 2)), w = mw, h = mh, modal = true}
		-- §65: a live feature card owns the left column; the chip stands down.
		L.coachChip = {x = 10, y = L.leftTop, w = if inFeature then 0 else L.leftWidth, h = 44}
	else
		-- §65: right of the feature card (Theme.FEATURE_WIDTH) while one shows.
		local x = if inFeature then math.max(leftLimit, 10 + Theme.FEATURE_WIDTH + 8) else leftLimit
		local y = math.max(L.leftTop, L.levelBanner.y + L.levelBanner.h + 6)
		local right = math.min(L.xpDrops.x, L.xpToast.x) - 8
		if L.pickupFeed.lines > 0 then right = math.min(right, L.pickupFeed.x - 8) end
		local cw = math.max(0, math.min(360, right - x))
		local bottom = L.band.y - 64 - 54 - 6 -- the §31 announcement toast's top edge
		if x < L.chat.x + L.chat.w then bottom = math.min(bottom, L.chatTabs.y - 6) end
		L.coach = {x = x, y = y, w = cw, h = math.max(0, math.min(176, bottom - y)), modal = false}
		L.coachChip = {x = x, y = y, w = cw, h = 44}
		-- A docked satchel pulls the XP lane into that space (narrow windows), or
		-- the bottom stack rises into it (§65, below): the card opens centred
		-- above the action bar instead, chip as above.
		function L.coachModal()
			local floorY = L.band.y - 6
			local right = if opts.satchelOpen then L.satchel.x - 8 else w - 10
			local mw, mh = math.min(400, right - x), math.min(188, floorY - 8)
			L.coach = {x = x + math.floor((right - x - mw) / 2), y = math.max(8, floorY - mh), w = mw, h = mh, modal = true}
			L.coachChip = {x = x, y = y, w = math.max(cw, 0), h = 44}
		end
		if cw < 260 or L.coach.h < 150 then L.coachModal() end
	end
	-- §46 heart ability chip (hearts.client.lua). Desktop: right of the hotbar,
	-- clear of the chat lane (bottom-left) and of the spell bar's corner
	-- (up to 360 px at the bottom right); when that corner would reach it, the
	-- chip sits above the action bar's right end instead (above stacked bars
	-- when they reach it). Touch: a 44 px chip above the band's left edge,
	-- lifted over the spell / prayer bars (L.lift); short screens with stacked
	-- bars seat it at the head of the spell row.
	do
		local size = if touch then 44 else 40
		if shortStack then
			L.heartChip = {x = L.band.x, y = spellY, w = size, h = size}
		elseif touch then
			local y = math.min(L.band.y - size - 6, h - 44 - math.min(lift, 200) - size - 6)
			L.heartChip = {x = L.band.x, y = math.max(8, y), w = size, h = size}
		else
			local x = L.hotbar.x + L.hotbar.w + 10
			if x + size <= w - 10 - 360 - 8 then
				L.heartChip = {x = x, y = L.hotbar.y + math.floor((L.hotbar.h - size) / 2), w = size, h = size}
			else
				x = L.action.x + L.action.w - size
				L.heartChip = {x = x, y = if overBars(x, size) then barsTop - 6 - size else L.action.y - 6 - size, w = size, h = size}
			end
		end
	end
	-- §49 QC L8: the Runebinding pouch chip (runes.client.lua). Desktop: above
	-- the action bar's left end (above stacked bars); touch: the heart chip's
	-- row, from the band's right end; short screens with stacked bars seat it
	-- in the prayer row, right of the prayer bar.
	do
		local ph = 26
		if shortStack then
			local x = stackX + prayerWidth + 6
			local right = L.band.x + L.band.w
			-- (The smallest phones: the XP toast reaches down to this row; end before it.)
			local xt = L.xpToast
			if xt.w > 0 and xt.y + xt.h > prayerY and xt.x > x then right = math.min(right, xt.x - 6) end
			L.pouchChip = {x = x, y = prayerY + math.floor((prayerSlot - ph) / 2), w = math.max(0, math.min(200, right - x)), h = ph}
		elseif touch then
			local hc = L.heartChip
			local pw = math.max(0, math.min(200, L.band.x + L.band.w - (hc.x + hc.w + 6)))
			L.pouchChip = {x = L.band.x + L.band.w - pw, y = hc.y + math.floor((hc.h - ph) / 2), w = pw, h = ph}
		else
			local pw = math.max(0, math.min(220, math.floor(L.action.w / 2) - 8))
			L.pouchChip = {x = L.action.x, y = if overBars(L.action.x, pw) then barsTop - 6 - ph else L.action.y - 6 - ph, w = pw, h = ph}
		end
	end
	-- §51 QC M9: the ship HUD (sailing.client.lua, only while aboard). Tall
	-- screens: centred on top of the bottom stack (action bar, chips, stacked
	-- bars), its button row inside the panel; compact on touch. Short screens:
	-- the one-row strip in the top lane (placed with the lane stack above).
	if not short then
		local top = math.min(L.action.y, L.heartChip.y, L.pouchChip.y, barsTop or L.action.y) - 8
		if touch then
			-- Tablets: a slim panel between the minimap block and the sidebar, above the chips.
			local left = if L.mapBlock then L.mapBlock.x + L.mapBlock.w + 4 else 10
			local right = if L.sidebar then L.sidebar.x - 4 else w - 10
			local sw, sh = math.max(0, math.min(316, right - left)), 96 -- §61: room for the 44 px button row
			local x = math.clamp(math.floor((w - sw) / 2), left, math.max(left, right - sw))
			local o = L.orbs
			local floorY = if o and o.x < x + sw and x < o.x + o.w then o.y + o.h + 4 else 8
			local y = math.max(floorY, top - sh)
			L.shipHud = {x = x, y = y, w = sw, h = math.max(56, top - y), compact = true}
		else
			local sw = math.min(420, w - 2 * 10)
			L.shipHud = {x = math.floor((w - sw) / 2), y = math.max(8, top - 168), w = sw, h = 168, compact = false}
		end
	elseif L.shipHud == nil then
		-- Not aboard: where the strip would sit (kept for callers that read it).
		local laneW = math.max(0, L.lane.right - L.lane.left)
		local sw = math.min(384, laneW)
		L.shipHud = {x = L.lane.left + math.floor((laneW - sw) / 2), y = 72, w = sw, h = if tiny then 36 else 52, compact = true, strip = true}
	end
-- §61 slots for the feature HUDs and popups (shared/UiTheme.lua Theme.place):
	-- every HUD panel a feature script draws has one rectangle here, so the
	-- overlap checks (verify-uipolish.luau) see the whole screen at once.
	do
		-- Feature panel (crypt HUD, Glyph Rift HUD): the left column under the
		-- minimap block, above the hotbar band; phones get a compact 200 px card.
		local floorY = L.band.y - 6
		local fw = if short then math.min(200, L.leftWidth + 16, L.heartChip.x - 6 - 10) else Theme.FEATURE_WIDTH -- phones: clear of the heart chip
		local fy = L.leftTop
		-- A narrow screen whose sidebar reaches over the left column: start under it.
		if 10 + fw > L.sidebar.x then fy = math.max(fy, L.sidebar.y + L.sidebar.h + 6) end
		local fh = math.max(0, math.min(if short then 130 else 176, floorY - fy))
		L.featureHud = {x = 10, y = fy, w = fw, h = fh, compact = short}
		-- Feature chip (crypt set chip): under the feature panel on tall screens;
		-- phones put it at the band's left end (the heart chip's row, right of it).
		if shortStack then
			-- Stacked bars: the tail of the spell row (a count-only chip).
			local x = stackX + barSize + 6 * (barSize + barGap) + 6
			local right = math.min(L.band.x + L.band.w, L.pickupFeed.x - 6)
			L.setChip = {x = x, y = spellY, w = math.max(0, right - x), h = 44, brief = true}
		elseif short then
			local x = L.heartChip.x + L.heartChip.w + 6
			local w = math.max(0, math.min(200, L.pouchChip.x - 6 - x))
			L.setChip = {x = x, y = L.heartChip.y, w = w, h = 44}
		else
			local ch = if touch then 44 else 30
			local cy = L.featureHud.y + L.featureHud.h + 6
			-- Above the chat tab row: a short window trims the feature card to make room.
			if L.chatTabs.w > 0 and cy + ch > L.chatTabs.y - 6 then
				cy = L.chatTabs.y - 6 - ch
				L.featureHud.h = math.max(0, cy - 6 - L.featureHud.y)
				L.featureHud.dense = true
			end
			L.setChip = {x = 10, y = cy, w = math.min(220, fw), h = ch}
		end
		-- Popups (trade, duel rules, crypt chest, story panels): the safe rect
		-- inside the screen edges (centred cards and windows fit into it).
		local m = if short then 8 else 16
		L.popup = {x = m, y = m, w = w - 2 * m, h = h - 2 * m}
		-- Toast stack (Theme.toast, raid notices). Tall screens: centred above
		-- the hotbar band, three 48 px rows, rising over whatever stands on the
		-- band under it (stacked spell / prayer bars, chips, the ship HUD) and
		-- leaving a docked coach card its 150 px. Short screens: the one queued
		-- notice row of the top lane (set with the lane stack above).
		if not short then
			local function xHits(r, x, ww) return r.w > 0 and r.h > 0 and r.x < x + ww and x < r.x + r.w end
			local function hits(a, b) return xHits(a, b.x, b.w) and b.h > 0 and a.y < b.y + b.h and b.y < a.y + a.h end
			local xpLeft = math.min(L.xpDrops.x, L.xpToast.x)
			-- A full ship panel that would cross the XP lane or the feature card
			-- (narrow windows, risen bars) takes its compact form.
			if inShip and not L.shipHud.compact then
				local sh = L.shipHud
				if hits(sh, L.xpDrops) or hits(sh, L.xpToast) or (inFeature and hits(sh, L.featureHud)) then
					L.shipHud = {x = math.floor((w - 316) / 2), y = sh.y + sh.h - 96, w = 316, h = 96, compact = true}
					sh = L.shipHud
					if hits(sh, L.xpDrops) or hits(sh, L.xpToast) then
						-- A short window: no room under the XP lane either; the compact
						-- panel steps left of it (right of the left column / feature card).
						local x0 = math.max(if inFeature then 10 + Theme.FEATURE_WIDTH + 8 else leftLimit, xpLeft - 6 - 316)
						if xpLeft - 6 - x0 >= 220 then sh.x, sh.w = x0, xpLeft - 6 - x0 end
					end
				end
			end
			local tw = math.min(420, w - 2 * 10)
			local x = math.floor((w - tw) / 2)
			local floorY = L.band.y
			if overBars(x, tw) then floorY = math.min(floorY, barsTop) end
			for _, name in ipairs({"heartChip", "pouchChip"}) do
				if xHits(L[name], x, tw) then floorY = math.min(floorY, L[name].y) end
			end
			if inShip then floorY = math.min(floorY, L.shipHud.y) end
			local function floorFor(x0, ww)
				local f = L.band.y
				if overBars(x0, ww) then f = math.min(f, barsTop) end
				for _, name in ipairs({"heartChip", "pouchChip"}) do
					if xHits(L[name], x0, ww) then f = math.min(f, L[name].y) end
				end
				if inShip and xHits(L.shipHud, x0, ww) then f = math.min(f, L.shipHud.y) end
				return f
			end
			local bottom = floorY - 6
			-- What stands over the stack: the XP lane, the level-up banner, the
			-- feature card, the docked coach card (its 150 px) or its chip.
			local feed = L.pickupFeed
			local keep = 5 -- pickup feed lines the stack leaves standing
			local function ceiling(x0, ww)
				local top = 8
				if xHits(feed, x0, ww) then top = math.max(top, feed.y + math.min(feed.lines, keep) * feed.row + 6) end
				if xHits(L.xpToast, x0, ww) or xHits(L.xpDrops, x0, ww) then top = math.max(top, L.xpToast.y + L.xpToast.h + 6) end
				if xHits(L.levelBanner, x0, ww) then top = math.max(top, L.levelBanner.y + L.levelBanner.h + 6) end
				if inFeature and xHits(L.featureHud, x0, ww) then top = math.max(top, L.featureHud.y + L.featureHud.h + 6) end
				local c = L.coach
				if not c.modal and xHits(c, x0, ww) then top = math.max(top, c.y + 150 + 6)
				elseif xHits(L.coachChip, x0, ww) then top = math.max(top, L.coachChip.y + L.coachChip.h + 6) end
				return top
			end
			local rows = math.floor((bottom - ceiling(x, tw)) / 48)
			if rows < 1 then
				keep = 2
				rows = math.floor((bottom - ceiling(x, tw)) / 48)
			end
			if rows < 1 then
				-- No row under them: the stack narrows to the gap between the feature
				-- card and the XP lane.
				local x0 = if inFeature then math.max(x, L.featureHud.x + L.featureHud.w + 6) else x
				local x1 = math.min(x + tw, xpLeft - 6)
				if x1 - x0 >= 200 then
					local r = math.floor((bottom - ceiling(x0, x1 - x0)) / 48)
					if r >= 1 then x, tw, rows = x0, x1 - x0, r end
				end
			end
			if rows < 1 then
				-- Or to the gap right of the XP lane (a docked satchel pulls the lane inwards).
				local x0 = math.max(L.xpDrops.x + L.xpDrops.w, L.xpToast.x + L.xpToast.w) + 6
				local x1 = math.min(x0 + 420, L.rightEdge - 8)
				if x1 - x0 >= 200 then
					local b = floorFor(x0, x1 - x0) - 6
					local r = math.floor((b - ceiling(x0, x1 - x0)) / 48)
					if r >= 1 then x, tw, rows, bottom = x0, x1 - x0, r, b end
				end
			end
			if rows < 1 and not L.coach.modal and L.coachModal then
				-- Still none: the docked coach card gives way (it opens as the modal).
				L.coachModal()
				rows = math.floor((bottom - ceiling(x, tw)) / 48)
			end
			if rows < 1 then
				keep = 0
				rows = math.floor((bottom - ceiling(x, tw)) / 48)
			end
			rows = math.clamp(rows, 1, 3)
			local y = math.max(8, bottom - rows * 48)
			L.toastStack = {x = x, y = y, w = tw, h = bottom - y, row = 48, rows = rows, queue = "toastStack"}
			-- The docked coach card ends above whatever rose into it (its 150 px
			-- kept), else it opens as the modal.
			local c = L.coach
			if not c.modal and c.w > 0 then
				local limit = c.y + c.h
				for _, r in ipairs({L.toastStack, if inShip then L.shipHud else L.toastStack}) do
					if xHits(r, c.x, c.w) and r.y - 6 < limit then limit = r.y - 6 end
				end
				if limit - c.y >= 150 then c.h = limit - c.y elseif L.coachModal then L.coachModal() end
			end
			-- The pickup feed keeps the lines that end above the stack / the ship HUD.
			for _, r in ipairs({L.toastStack, if inShip then L.shipHud else L.toastStack}) do
				if feed.lines > 0 and hits(feed, r) then
					feed.lines = math.max(0, math.floor((r.y - 6 - feed.y) / feed.row))
					feed.h = feed.lines * feed.row
				end
			end
			if feed.lines < 1 then feed.w, feed.h = 0, 0 end
		end
	end
	L.coachModal = nil
	return L
end
-- Reduced motion: Settings › Reduced motion (IsleSettingReducedMotion) or the
-- device's own setting (GuiService.ReducedMotionEnabled, where available).
-- XP drops and banners then appear in place instead of tweening.
function Theme.reducedMotion(player)
	if player and player:GetAttribute("IsleSettingReducedMotion") == true then return true end
	local ok, on = pcall(function() return game:GetService("GuiService").ReducedMotionEnabled end)
	return ok and on == true
end
------------------------------------------------------------------------------
-- §61 Skyforge polish: the one component kit every page, panel, HUD chip and
-- popup draws from (docs/DEPTH-CONTRACT.md §61).
--   Tokens     Theme.radius, Theme.stroke, Theme.space (4 px grid), Theme.motion,
--              Theme.layer (ScreenGui DisplayOrder per role), Theme.minText,
--              Theme.Rarities[*].pips / .letter / .label / .text (colour-blind-
--              safe rarity cues), accents aether / sky / foe / ally / chest …
--   Motion     Theme.tween (reduced-motion aware), Theme.press (hover / press),
--              Theme.open / Theme.close / Theme.show (pop in, fall away),
--              Theme.reveal (tab change), Theme.countUp, Theme.shimmer
--   Components Theme.gui (ScreenGui), Theme.shell (tabbed page shell),
--              Theme.card, Theme.statRow, Theme.progress / Theme.setProgress,
--              Theme.confirm (dialog), Theme.toast, Theme.emptyState,
--              Theme.loading, Theme.rarityPips, Theme.attachLore (item tooltip
--              with the §34 footer), Theme.fit (viewport + UI scale), Theme.place
--   Pure       Theme.contrast, Theme.fitScale, Theme.uiScale, Theme.rarityCue,
--              Theme.textFloor
-- Every helper degrades gracefully in a headless harness: services are looked
-- up lazily under pcall, and tweens settle instantly when they cannot run.
------------------------------------------------------------------------------
Theme.radius = {chip = 4, control = 5, card = 6, panel = 6, round = 999}
Theme.stroke = {hair = 1, control = 1.5, panel = 2, accent = 2}
Theme.space.xxs, Theme.space.xxl = 2, 32
Theme.SPACING = {2, 4, 8, 12, 16, 24, 32} -- every gap / pad in a §61 component is one of these
-- Durations in seconds: fast (press, close), base (open, tab), slow (bars),
-- count (reward count-ups), shimmer (one sweep across a rare item).
Theme.motion = {fast = 0.12, base = 0.18, slow = 0.28, count = 0.7, shimmer = 1.6, shimmerGap = 2.6, pop = 0.94, press = 0.96}
-- ScreenGui DisplayOrder by role (higher draws on top).
-- QC L5: the one draw order (low → high): coach card < atlas < HUDs < feature
-- HUDs < panels / request cards < dialogs (popups) < modal confirms < toasts <
-- cutscenes (the cinematic letterbox covers everything).
Theme.layer = {world = 5, coach = 7, atlas = 8, hud = 9, feature = 10, panel = 11, request = 11, popup = 12, modal = 20, toast = 30, cutscene = 40}
-- Smallest readable text in px: Builder Sans copy and the Arcade counters.
Theme.minText = {desktop = 11, touch = 12, counter = 9}
-- Accents (ex-raw colours in the feature scripts). Text accents are ≥ 4.5:1 on
-- panel (verify-uipolish); the *Deep / *Well / scrim / ink tones are surfaces.
Theme.ACCENTS = {aether = "C38BFF", aetherDeep = "231B33", aetherWell = "2E2546", sky = "4AA8E8", foe = "E86056", ally = "6EDC8C",
	chest = "9B6BC9", uniqueWell = "46285A", candle = "FFD166", scrim = "000000", ink = "10151C"}
Theme.SURFACE_ACCENTS = {aetherDeep = true, aetherWell = true, uniqueWell = true, scrim = true, ink = true}
for name, hex in pairs(Theme.ACCENTS) do
	Theme.hex[name] = hex
	Theme.color[name] = rgb(hex)
end
-- Colour-blind-safe rarity cues: a pip count and a letter in addition to the
-- hue (slots draw the pips, tooltips and rows the label); `text` is the hue
-- lifted where needed so rarity-coloured copy stays ≥ 4.5:1 on raised controls.
do
	local cues = {Common = {0, "C"}, Uncommon = {1, "U"}, Rare = {2, "R"}, Epic = {3, "E"}, Legendary = {4, "L"}, Mythic = {5, "M"}, Divine = {6, "D"}, Special = {6, "S"}}
	local lifted = {Rare = "9AA3FF", Epic = "D58BFF", Special = "FF7B7B"}
	for name, r in pairs(Theme.Rarities) do
		r.pips, r.letter = cues[name][1], cues[name][2]
		r.text = lifted[name] or r.hex
		r.label = string.upper(name)
	end
end
function Theme.rarityCue(name)
	local r = Theme.rarity(name)
	return {pips = r.pips, letter = r.letter, label = r.label, hex = r.hex, text = r.text, rank = r.rank}
end

-- WCAG contrast ratio of two hex colours (pure).
function Theme.contrast(a, b)
	local function lum(hex)
		local out = 0
		for i, weight in ipairs({0.2126, 0.7152, 0.0722}) do
			local c = tonumber(string.sub(hex, i * 2 - 1, i * 2), 16) / 255
			c = if c <= 0.03928 then c / 12.92 else ((c + 0.055) / 1.055) ^ 2.4
			out += weight * c
		end
		return out
	end
	local la, lb = lum(a), lum(b)
	return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05)
end
-- The text floor for a screen (px of Builder Sans copy).
function Theme.textFloor(touch) return if touch then Theme.minText.touch else Theme.minText.desktop end
-- A touch layout: a phone-sized viewport, or touch input without a keyboard.
function Theme.touchViewport(size)
	size = size or Theme.viewport()
	if size.Y < 520 or size.X < 600 then return true end
	local input = Theme.service("UserInputService")
	local ok, touch = pcall(function() return input ~= nil and input.TouchEnabled == true and input.KeyboardEnabled ~= true end)
	return ok and touch == true
end
-- Raises every text under `root` to the floor for this screen once scaled by
-- `scale` (Builder Sans copy to Theme.textFloor, Arcade counters to
-- minText.counter). The authored size is kept as BaseTextSize, so a later pass
-- on a bigger screen restores it. Called by Theme.fit / Theme.open on touch
-- screens and by the HUD layouts.
function Theme.floorText(root, touch, scale)
	if root == nil then return end
	scale = scale or 1
	local floor = Theme.textFloor(touch)
	local function one(o)
		if not (o:IsA("TextLabel") or o:IsA("TextButton") or o:IsA("TextBox")) or o.TextScaled then return end
		local base = o:GetAttribute("BaseTextSize")
		if base == nil then
			base = o.TextSize or 14
			o:SetAttribute("BaseTextSize", base)
		end
		local want = if o.Font == Theme.font.number then Theme.minText.counter else floor
		o.TextSize = math.max(base, math.ceil(want / math.max(0.4, scale) - 0.01))
	end
	one(root)
	for _, o in ipairs(root:GetDescendants()) do one(o) end
end

------------------------------------------------------------------------------
-- Services (lazy, pcall-guarded) and the live check.
------------------------------------------------------------------------------
local SERVICES = {}
function Theme.service(name)
	if SERVICES[name] == nil then
		local ok, service = pcall(function() return game:GetService(name) end)
		SERVICES[name] = if ok and service then service else false
	end
	return SERVICES[name] or nil
end
-- True only in a running client (tweens, loops and count-ups animate there;
-- headless harnesses settle everything at once).
function Theme.live()
	if Theme._live == nil then
		local run = Theme.service("RunService")
		local ok, client = pcall(function() return run ~= nil and run:IsClient() and run:IsRunning() end)
		Theme._live = ok and client == true
	end
	return Theme._live
end
function Theme.localPlayer()
	local players = Theme.service("Players")
	return players and players.LocalPlayer or nil
end
function Theme.reduced()
	local ok, on = pcall(Theme.reducedMotion, Theme.localPlayer())
	return ok and on == true
end

------------------------------------------------------------------------------
-- Motion.
------------------------------------------------------------------------------
local EASE = {out = "Quart", back = "Back", sine = "Sine", linear = "Linear"}
-- Tweens `object` to `goals` over `duration` (Theme.motion.base by default).
-- Reduced motion, a harness or a missing TweenService set the goals at once.
-- opts: always (animate even under reduced motion), repeats, reverses, delay.
-- Returns the tween (nil when applied instantly).
function Theme.tween(object, goals, duration, ease, opts)
	opts = opts or {}
	if object == nil then return nil end
	local tweens = Theme.service("TweenService")
	local function settle()
		for k, v in pairs(goals) do pcall(function() object[k] = v end) end
		return nil
	end
	if not tweens or (Theme.reduced() and not opts.always) or not Theme.live() then return settle() end
	local ok, tween = pcall(function()
		local style = Enum.EasingStyle[EASE[ease or "out"] or ease or "Quart"]
		local info = TweenInfo.new(duration or Theme.motion.base, style, Enum.EasingDirection.Out, opts.repeats or 0, opts.reverses or false, opts.delay or 0)
		return tweens:Create(object, info, goals)
	end)
	if not ok or not tween then return settle() end
	tween:Play()
	return tween
end
-- Hover / press feedback for any button: a white wash on hover or gamepad
-- selection (created on first hover) and a 0.96 press scale. Idempotent.
function Theme.press(b)
	if b == nil or b:GetAttribute("Pressable") then return b end
	b:SetAttribute("Pressable", true)
	pcall(function()
		local function wash(on)
			local glow = b:FindFirstChild("Hover")
			if not glow then
				if not on then return end
				local corner = b:FindFirstChildOfClass("UICorner")
				glow = make("Frame", b, {Name = "Hover", BackgroundColor3 = C.white, BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), Active = false,
					BorderSizePixel = 0})
				make("UICorner", glow, {CornerRadius = corner and corner.CornerRadius or UDim.new(0, Theme.radius.control)})
			end
			Theme.tween(glow, {BackgroundTransparency = if on then 0.9 else 1}, Theme.motion.fast)
		end
		local function scale()
			return b:FindFirstChild("Press") or make("UIScale", b, {Name = "Press", Scale = 1})
		end
		b.MouseEnter:Connect(function() wash(true) end)
		b.MouseLeave:Connect(function()
			wash(false)
			local s = b:FindFirstChild("Press")
			if s then s.Scale = 1 end
		end)
		local function release()
			local s = b:FindFirstChild("Press")
			if s and s.Scale ~= 1 then Theme.tween(s, {Scale = 1}, Theme.motion.fast, "back") end
		end
		b.SelectionGained:Connect(function() wash(true) end)
		b.SelectionLost:Connect(function() wash(false); release() end)
		b.MouseButton1Down:Connect(function() Theme.tween(scale(), {Scale = Theme.motion.press}, 0.08) end)
		b.MouseButton1Up:Connect(release)
		-- QC L6: a touch lifted off the button (no MouseButton1Up) still springs back.
		b.InputEnded:Connect(function(input)
			local t = input and input.UserInputType
			if t == Enum.UserInputType.Touch or t == Enum.UserInputType.MouseButton1 then release() end
		end)
	end)
	return b
end
-- Pops a panel in: Visible, then its Fit scale from 94 % to its target (Back
-- out, Theme.motion.base). Reduced motion / harness: shown at its target.
function Theme.open(frame)
	if frame == nil then return end
	local fit = frame:FindFirstChild("Fit")
	frame:SetAttribute("Closing", false)
	frame.Visible = true
	if fit then
		local target = fit:GetAttribute("Target") or fit.Scale
		Theme.floorText(frame, Theme.touchViewport(), target) -- §61 text floor at the fitted size
		if Theme.live() and not Theme.reduced() then fit.Scale = target * Theme.motion.pop end
		Theme.tween(fit, {Scale = target}, Theme.motion.base, "back")
	end
end
-- Closes a panel: a short shrink, then hidden (live clients); instantly in a
-- harness or under reduced motion so nothing waits on an animation.
function Theme.close(frame)
	if frame == nil or not frame.Visible then return end
	local fit = frame:FindFirstChild("Fit")
	if not fit or not Theme.live() or Theme.reduced() then frame.Visible = false return end
	local target = fit:GetAttribute("Target") or fit.Scale
	frame:SetAttribute("Closing", true)
	local tween = Theme.tween(fit, {Scale = target * Theme.motion.pop}, Theme.motion.fast)
	local function done()
		if frame:GetAttribute("Closing") == true then
			frame.Visible = false
			frame:SetAttribute("Closing", false)
			fit.Scale = target
		end
	end
	if tween then tween.Completed:Connect(done) else done() end
end
-- Shows or hides with the matching transition, only when the state changes
-- (safe to call on every redraw).
function Theme.show(frame, on)
	if frame == nil then return end
	if on then
		if not frame.Visible or frame:GetAttribute("Closing") == true then Theme.open(frame) end
	elseif frame.Visible and frame:GetAttribute("Closing") ~= true then
		Theme.close(frame)
	end
end
-- Tab / page change: the content rises 8 px into place (its UIPadding top).
function Theme.reveal(container)
	if container == nil then return end
	local pad = container:FindFirstChild("RevealPad") or container:FindFirstChildOfClass("UIPadding")
	if not pad then return end
	local rest = pad:GetAttribute("RestTop")
	if rest == nil then
		rest = if pad.PaddingTop then pad.PaddingTop.Offset else 0
		pad:SetAttribute("RestTop", rest)
	end
	if Theme.live() and not Theme.reduced() then pad.PaddingTop = UDim.new(0, rest + 8) end
	Theme.tween(pad, {PaddingTop = UDim.new(0, rest)}, Theme.motion.base)
end
-- Counts a label up to `to` (rewards, totals): format(n) -> text. Instant in a
-- harness or under reduced motion.
function Theme.countUp(label, to, format, from)
	format = format or Theme.commas
	to = tonumber(to) or 0
	if label == nil then return end
	if not Theme.live() or Theme.reduced() or to == 0 then label.Text = format(to) return end
	local ok = pcall(function()
		local value = Instance.new("NumberValue")
		value.Value = tonumber(from) or 0
		value.Changed:Connect(function(v) label.Text = format(math.floor(v + 0.5)) end)
		local tween = Theme.service("TweenService"):Create(value, TweenInfo.new(Theme.motion.count, Enum.EasingStyle.Quart, Enum.EasingDirection.Out), {Value = to})
		tween.Completed:Connect(function() label.Text = format(to); value:Destroy() end)
		tween:Play()
	end)
	if not ok then label.Text = format(to) end
end
-- A subtle diagonal light sweep across Legendary-and-above items (rank >= 5):
-- one overlay frame per object, looping with a pause. Never under reduced
-- motion or in a harness (returns nil then).
function Theme.shimmer(object, rarity)
	if object == nil then return nil end
	local r = Theme.rarity(rarity)
	local old = object:FindFirstChild("Shimmer")
	if r.rank < 5 or not Theme.live() or Theme.reduced() then
		if old then old:Destroy() end
		return nil
	end
	if old then return old end
	local sheet = make("Frame", object, {Name = "Shimmer", BackgroundColor3 = C.white, BackgroundTransparency = 0.2, BorderSizePixel = 0, Size = UDim2.fromScale(1, 1),
		Active = false, ZIndex = (object.ZIndex or 1) + 4})
	local corner = object:FindFirstChildOfClass("UICorner")
	make("UICorner", sheet, {CornerRadius = corner and corner.CornerRadius or UDim.new(0, Theme.radius.chip)})
	local band = make("UIGradient", sheet, {Rotation = 25, Offset = Vector2.new(-1, 0), Transparency = NumberSequence.new({NumberSequenceKeypoint.new(0, 1),
		NumberSequenceKeypoint.new(0.42, 1), NumberSequenceKeypoint.new(0.5, 0.55), NumberSequenceKeypoint.new(0.58, 1), NumberSequenceKeypoint.new(1, 1)})})
	-- QC L4: no tween per item; one Heartbeat driver sweeps every band in a weak set.
	Theme.SHIMMERS[sheet] = band
	Theme.shimmerDriver()
	return sheet
end
-- Weak set of live shimmer sheets → their gradient band.
Theme.SHIMMERS = setmetatable({}, {__mode = "k"})
-- The band's offset at time t (pure): a sweep of Theme.motion.shimmer seconds,
-- then a rest of shimmerGap seconds off the item.
function Theme.shimmerOffset(t)
	local period = Theme.motion.shimmer + Theme.motion.shimmerGap
	local phase = t % period
	if phase >= Theme.motion.shimmer then return -1 end
	return -1 + 2 * (phase / Theme.motion.shimmer)
end
-- Removes every shimmer (reduced motion turned on).
function Theme.clearShimmers()
	for sheet in pairs(Theme.SHIMMERS) do
		Theme.SHIMMERS[sheet] = nil
		pcall(function() sheet:Destroy() end)
	end
end
function Theme.stepShimmers(t)
	local x = Theme.shimmerOffset(t)
	for sheet, band in pairs(Theme.SHIMMERS) do
		if sheet.Parent == nil then Theme.SHIMMERS[sheet] = nil else band.Offset = Vector2.new(x, 0) end
	end
end
function Theme.shimmerDriver()
	if Theme._shimmerWired then return end
	Theme._shimmerWired = true
	pcall(function()
		Theme.service("RunService").Heartbeat:Connect(function()
			if next(Theme.SHIMMERS) ~= nil then Theme.stepShimmers(os.clock()) end
		end)
	end)
	pcall(function()
		Theme.localPlayer():GetAttributeChangedSignal("IsleSettingReducedMotion"):Connect(function()
			if Theme.reduced() then Theme.clearShimmers() end
		end)
	end)
end

------------------------------------------------------------------------------
-- Viewport fit and the interface size setting (Settings › Interface size).
------------------------------------------------------------------------------
Theme.UI_SCALE_ATTR = "IsleSettingUiScale"
Theme.UI_SCALES = {"85", "100", "115", "130"} -- = the Data.Settings whitelist (asserted)
-- The player's interface size as a factor (0.85 .. 1.3; default 1).
function Theme.uiScale(player)
	player = player or Theme.localPlayer()
	local ok, raw = pcall(function() return player and player:GetAttribute(Theme.UI_SCALE_ATTR) end)
	local n = ok and tonumber(raw) or nil
	if not n then return 1 end
	return math.clamp(n / 100, 0.85, 1.3)
end
-- The UIScale that fits a w × h panel into a vw × vh screen at the player's
-- interface size, keeping `margin` px clear on every side (pure). Never above
-- `user`; it shrinks only when the panel would not fit.
function Theme.fitScale(vw, vh, w, h, user, margin)
	margin = margin or 8
	user = user or 1
	local s = math.min(user, (vw - 2 * margin) / math.max(1, w), (vh - 2 * margin) / math.max(1, h))
	return math.max(0.4, s)
end
-- Registers a panel for fitting: a UIScale "Fit" kept at Theme.fitScale for
-- the camera viewport and interface size (re-fitted on resize and on a setting
-- change). opts: {w, h} (default: the panel's offset size), margin. Returns the UIScale.
local FITTED = setmetatable({}, {__mode = "k"})
local function viewport()
	local ok, size = pcall(function() return workspace.CurrentCamera.ViewportSize end)
	return if ok and typeof(size) == "Vector2" and size.X > 0 then size else Vector2.new(1366, 768)
end
Theme.viewport = viewport
-- QC H1: the size of a ScreenGui's own space (AbsoluteSize: the viewport minus
-- the top-bar inset unless IgnoreGuiInset), the viewport when not yet laid
-- out. Every Theme.hudLayout call passes this, so a HUD panel shares the
-- coordinate space of the lanes it is placed in.
function Theme.screen(gui)
	local ok, size = pcall(function() return gui.AbsoluteSize end)
	if ok and typeof(size) == "Vector2" and size.X > 0 and size.Y > 0 then return size end
	return viewport()
end
-- QC M2: on touch screens the interface never shrinks under 100 % (44 px
-- targets and the 12 px floor hold); bigger sizes still apply.
function Theme.effectiveUiScale(touch, player)
	local s = Theme.uiScale(player)
	if touch then s = math.max(1, s) end
	return s
end
function Theme.refit()
	local size = viewport()
	local touch = Theme.touchViewport(size)
	local user = Theme.effectiveUiScale(touch)
	for frame, o in pairs(FITTED) do
		local fit = frame:FindFirstChild("Fit")
		if fit then
			local s = Theme.fitScale(size.X, size.Y, o.w or frame.Size.X.Offset, o.h or frame.Size.Y.Offset, user, o.margin)
			fit:SetAttribute("Target", s)
			fit.Scale = s
			Theme.floorText(frame, touch, s)
		end
	end
end
function Theme.fit(frame, opts)
	opts = opts or {}
	local fit = frame:FindFirstChild("Fit") or make("UIScale", frame, {Name = "Fit", Scale = 1})
	FITTED[frame] = opts
	if not Theme._fitWired then
		Theme._fitWired = true
		pcall(function()
			local conn = nil
			local function watch()
				if conn then conn:Disconnect() end
				local camera = workspace.CurrentCamera
				if camera then conn = camera:GetPropertyChangedSignal("ViewportSize"):Connect(Theme.refit) end
				Theme.refit()
			end
			workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(watch)
			watch()
		end)
		pcall(function() Theme.localPlayer():GetAttributeChangedSignal(Theme.UI_SCALE_ATTR):Connect(Theme.refit) end)
	end
	local size = viewport()
	local s = Theme.fitScale(size.X, size.Y, opts.w or frame.Size.X.Offset, opts.h or frame.Size.Y.Offset, Theme.effectiveUiScale(Theme.touchViewport(size)), opts.margin)
	fit:SetAttribute("Target", s)
	fit.Scale = s
	if not frame:GetAttribute("FloorWired") then
		frame:SetAttribute("FloorWired", true)
		-- Rows added later (lists, rewards) meet the floor as they arrive.
		pcall(function()
			frame.DescendantAdded:Connect(function(o)
				local f = frame:FindFirstChild("Fit")
				if f and Theme.touchViewport() then task.defer(Theme.floorText, o, true, f.Scale) end
			end)
		end)
	end
	return fit
end
-- QC L5: one panel per shared HUD slot. Every script that wants a slot
-- (featureHud: story fight 4 > crypt 3 > raid 2 > rift 1 > surge 0.5) claims it each
-- draw; the highest-priority claim holds it and the rest stay hidden. The
-- holder is published as the LocalPlayer attribute IsleSlot_<slot>.
Theme.SLOT_PRIORITY = {featureHud = {story = 4, crypt = 3, raid = 2, rift = 1, surge = 0.5}} -- §63: the Sky Surge panel yields to all of them
Theme.CLAIMS = {}
function Theme.claimSlot(slot, owner, want, player)
	local claims = Theme.CLAIMS[slot] or {}
	Theme.CLAIMS[slot] = claims
	claims[owner] = if want then true else nil
	local best, rank = nil, -1
	local order = Theme.SLOT_PRIORITY[slot] or {}
	for name in pairs(claims) do
		local r = order[name] or 0
		if r > rank or (r == rank and best and name < best) then best, rank = name, r end
	end
	pcall(function() (player or Theme.localPlayer()):SetAttribute("IsleSlot_" .. slot, best) end)
	return want and best == owner
end
-- The holder of a slot as published (another script's claim), else the local table.
function Theme.slotHolder(slot, player)
	local ok, v = pcall(function() return (player or Theme.localPlayer()):GetAttribute("IsleSlot_" .. slot) end)
	return if ok and v ~= nil then v else nil
end
-- QC M4: a popup sized to its content: the body height `content` plus its
-- chrome, never under `min` and never past the screen (then it scrolls / fits).
function Theme.contentHeight(content, chrome, min, screenH)
	local h = math.max(min or 0, content + (chrome or 0))
	if screenH then h = math.min(h, math.max(min or 0, screenH - 16)) end
	return math.floor(h)
end
-- Places a GuiObject on a Theme.hudLayout rectangle ({x, y, w, h}). §65: a
-- slot that has yielded (w or h = 0) parks the object off-screen, so a panel
-- whose script keeps it Visible draws nothing.
function Theme.place(object, rect)
	if object == nil or type(rect) ~= "table" then return end
	object.AnchorPoint = Vector2.zero
	if (rect.w or 0) <= 0 or (rect.h or 0) <= 0 then
		object.Position = UDim2.fromOffset(-10000, -10000)
		object.Size = UDim2.fromOffset(0, 0)
		return
	end
	object.Position = UDim2.fromOffset(rect.x, rect.y)
	object.Size = UDim2.fromOffset(rect.w, rect.h)
end
-- §65: the largest of `sizes` (px, descending) at which `text` wraps into a
-- w × h box (pad px each side), by estimated glyph extents (0.55 em per
-- character, 1.15 em per line). Returns size, fits (false: even the smallest
-- overflows; the caller truncates).
function Theme.fitText(text, w, h, sizes, pad)
	local n = utf8.len(text) or #text
	local last = 12
	for _, size in ipairs(sizes) do
		last = size
		local perLine = math.max(1, math.floor((w - 2 * (pad or 0)) / (size * 0.55)))
		if math.ceil(n / perLine) * size * 1.15 <= h then return size, true end
	end
	return last, false
end
-- §65: the LocalPlayer attributes Theme.hudLayout reads by default (context
-- holders, the bars' lift) or that callers pass (the docked satchel). A script
-- that keeps something placed re-places it when one changes.
Theme.HUD_LAYOUT_ATTRS = {"IsleSlot_shipHud", "IsleSlot_duelHud", "IsleSlot_featureHud", "DuelLive", "IsleHudLift", "IsleSatchelOpen"}
function Theme.onHudChange(player, fn)
	pcall(function()
		local p = player or Theme.localPlayer()
		for _, name in ipairs(Theme.HUD_LAYOUT_ATTRS) do p:GetAttributeChangedSignal(name):Connect(fn) end
	end)
end
-- §65: one notice at a time per lane. Theme.notice(key, seconds, show, hide)
-- shows at once when the lane is free; otherwise it queues (the newest
-- NOTICE.max wait) and the one on screen makes way once it has had NOTICE.min
-- seconds. Short screens route the event banner, the Wayfinder toast, raid
-- notices and Theme.toast through the key "toastStack" (L.<slot>.queue), so
-- the single notice row never holds two lines. A notice with an `owner` tag
-- replaces that owner's own notice on screen in place (a script's newer line
-- supersedes its older one); other owners queue. `now` is for tests (os.clock).
Theme.NOTICE = {min = 1.2, max = 4, queues = {}}
local function noticeArm(key, delay)
	pcall(function() task.delay(math.max(0, delay) + 0.02, function() Theme.noticeStep(key) end) end)
end
local function noticeStart(key, q, entry, now)
	q.current = entry
	entry.at = now
	entry.ends = now + (if #q.list > 0 then math.min(entry.seconds, Theme.NOTICE.min) else entry.seconds)
	pcall(entry.show)
	noticeArm(key, entry.ends - now)
end
function Theme.notice(key, seconds, show, hide, now, owner)
	local N = Theme.NOTICE
	local q = N.queues[key] or {list = {}}
	N.queues[key] = q
	now = now or os.clock()
	local entry = {seconds = seconds or 4, show = show, hide = hide, owner = owner}
	if q.current ~= nil and owner ~= nil and q.current.owner == owner then
		local old = q.current
		q.current = nil
		pcall(old.hide)
	end
	for i = #q.list, 1, -1 do
		if owner ~= nil and q.list[i].owner == owner then table.remove(q.list, i) end
	end
	if q.current == nil then
		noticeStart(key, q, entry, now)
	else
		while #q.list >= N.max do table.remove(q.list, 1) end
		table.insert(q.list, entry)
		local ends = math.min(q.current.ends, math.max(now, q.current.at + N.min))
		if ends < q.current.ends then
			q.current.ends = ends
			noticeArm(key, ends - now)
		end
	end
	return entry
end
function Theme.noticeStep(key, now)
	local q = Theme.NOTICE.queues[key]
	if not q or not q.current then return end
	now = now or os.clock()
	if now + 1e-3 < q.current.ends then return end
	local done = q.current
	q.current = nil
	pcall(done.hide)
	local nextUp = table.remove(q.list, 1)
	if nextUp then noticeStart(key, q, nextUp, now) end
end
-- The entry on screen in a lane (nil when it is free), and how many wait.
function Theme.noticeState(key)
	local q = Theme.NOTICE.queues[key]
	return q and q.current or nil, q and #q.list or 0
end

------------------------------------------------------------------------------
-- Components.
------------------------------------------------------------------------------
-- A ScreenGui with the shared defaults: no reset on spawn, sibling Z, the
-- role's DisplayOrder (Theme.layer) and the device safe area.
function Theme.gui(parent, name, role)
	local gui = make("ScreenGui", parent, {Name = name, ResetOnSpawn = false, DisplayOrder = Theme.layer[role or "feature"] or Theme.layer.feature,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling, IgnoreGuiInset = false})
	pcall(function() gui.ScreenInsets = Enum.ScreenInsets.CoreUISafeInsets end)
	return gui
end
-- A card: an inset well with a hairline stroke (or an accent edge), padding and
-- an optional title / subtitle / item icon. opts: name, position, size, order,
-- anchor, accent (Color3), title, titleColor, subtitle, icon (item def),
-- iconSize, transparency. Returns card, body (the content box under the title).
function Theme.card(parent, opts)
	opts = opts or {}
	local card = make("Frame", parent, {Name = opts.name or "Card", BackgroundColor3 = C.inset, BackgroundTransparency = opts.transparency or 0.15, BorderSizePixel = 0,
		Position = opts.position or UDim2.new(), Size = opts.size or UDim2.new(1, 0, 0, 64), LayoutOrder = opts.order or 0, AnchorPoint = opts.anchor or Vector2.zero})
	Theme.corner(card, Theme.radius.card)
	make("UIStroke", card, {Name = "Edge", Color = opts.accent or C.line, Thickness = if opts.accent then Theme.stroke.accent else Theme.stroke.hair,
		Transparency = if opts.accent then 0.1 else 0})
	local pad = Theme.space.m
	local x = pad
	if opts.icon then
		local px = opts.iconSize or 40
		local ok, icon = pcall(Theme.icon, card, opts.icon, px)
		if ok and icon then icon.AnchorPoint = Vector2.zero; icon.Position = UDim2.fromOffset(pad, pad) end
		x = pad + px + Theme.space.s
	end
	local top = pad
	if opts.title then
		Theme.label(card, {Name = "Title", Text = opts.title, Font = Theme.font.heading, TextSize = Theme.text.heading, TextColor3 = opts.titleColor or C.text,
			Position = UDim2.fromOffset(x, pad - 2), Size = UDim2.new(1, -x - pad, 0, 20), RichText = true})
		top = pad + 20
		if opts.subtitle then
			Theme.label(card, {Name = "Subtitle", Text = opts.subtitle, TextSize = Theme.text.small, TextColor3 = C.dim, Position = UDim2.fromOffset(x, top),
				Size = UDim2.new(1, -x - pad, 0, 16), RichText = true})
			top += 18
		end
	end
	local body = make("Frame", card, {Name = "Body", BackgroundTransparency = 1, Position = UDim2.fromOffset(pad, top + Theme.space.xs),
		Size = UDim2.new(1, -2 * pad, 1, -top - Theme.space.xs - pad)})
	return card, body
end
-- A stat row: dim label on the left, value on the right (Builder Sans Bold).
-- opts: name, size, height, position, order, zebra, color, textSize. Returns row, valueLabel.
function Theme.statRow(parent, labelText, valueText, opts)
	opts = opts or {}
	local row = make("Frame", parent, {Name = opts.name or "StatRow", BackgroundColor3 = C.white, BackgroundTransparency = if opts.zebra then 0.97 else 1, BorderSizePixel = 0,
		Size = opts.size or UDim2.new(1, 0, 0, opts.height or 22), Position = opts.position or UDim2.new(), LayoutOrder = opts.order or 0})
	Theme.corner(row, Theme.radius.chip)
	Theme.label(row, {Name = "Label", Text = labelText, TextColor3 = C.dim, TextSize = opts.textSize or Theme.text.body, Position = UDim2.fromOffset(Theme.space.s, 0),
		Size = UDim2.new(0.6, -Theme.space.s, 1, 0), RichText = true})
	local value = Theme.label(row, {Name = "Value", Text = valueText or "", Font = Theme.font.label, TextColor3 = opts.color or C.text, TextSize = opts.textSize or Theme.text.body,
		AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -Theme.space.s, 0, 0), Size = UDim2.new(0.4, -Theme.space.s, 1, 0), TextXAlignment = Enum.TextXAlignment.Right, RichText = true})
	-- §65: the value column ends where the label's begins (0.6 of the row), so
	-- a long label and a long value never print over each other.
	return row, value
end
-- Progress bar: Theme.bar plus an animated setter (the fill eases to its new
-- width; instant under reduced motion or in a harness).
function Theme.progress(parent, opts) return Theme.bar(parent, opts) end
function Theme.setProgress(track, fraction, caption)
	fraction = math.clamp(tonumber(fraction) or 0, 0, 1)
	if fraction ~= fraction then fraction = 0 end
	local fill = track:FindFirstChild("Fill")
	fill.Visible = fraction > 0
	Theme.tween(fill, {Size = UDim2.fromScale(fraction, 1)}, Theme.motion.slow)
	if caption ~= nil then track:FindFirstChild("Caption").Text = caption end
end
-- Rarity pips (colour-blind-safe cue): 0–6 small squares along an item's
-- bottom-left edge, one per rarity step above Common (pooled per holder).
function Theme.rarityPips(holder, rarity, px)
	px = px or 3
	local r = Theme.rarity(rarity)
	local pips = holder:FindFirstChild("Tier")
	if not pips then
		pips = make("Frame", holder, {Name = "Tier", BackgroundTransparency = 1, AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 3, 1, -3),
			Size = UDim2.fromOffset(6 * (px + 1), px), Active = false, ZIndex = 5})
		make("UIListLayout", pips, {FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 1), SortOrder = Enum.SortOrder.LayoutOrder})
	end
	local have = 0
	for _, child in ipairs(pips:GetChildren()) do if child:IsA("Frame") then have += 1 end end
	for i = have + 1, r.pips do
		local pip = make("Frame", pips, {Name = "Pip" .. i, LayoutOrder = i, Size = UDim2.fromOffset(px, px), BorderSizePixel = 0, Active = false, ZIndex = 5})
		make("UIStroke", pip, {Color = C.void, Thickness = 1, Transparency = 0.2})
	end
	for _, child in ipairs(pips:GetChildren()) do
		if child:IsA("Frame") then
			child.Visible = child.LayoutOrder <= r.pips
			child.BackgroundColor3 = r.color
		end
	end
	pips.Visible = r.pips > 0
	pips:SetAttribute("Rarity", r.label)
	return pips
end
-- One shared item tooltip per ScreenGui (Theme.tooltip + Theme.lore, so the
-- §34 footer comes along). getDef() -> def, ctx (nil hides). Hover / gamepad
-- selection, and a long press on touch. Returns the tooltip.
function Theme.attachLore(button, getDef, gui)
	gui = gui or button:FindFirstAncestorWhichIsA("ScreenGui")
	if gui == nil then return nil end
	local tip = gui:FindFirstChild("Tooltip") or Theme.tooltip(gui)
	pcall(function()
		local function show()
			local def, ctx = getDef()
			if not def then tip.Visible = false return end
			local at = button.AbsolutePosition + Vector2.new(button.AbsoluteSize.X, 0)
			Theme.showTooltip(tip, Theme.lore(def, ctx), at, viewport())
		end
		local function hide() tip.Visible = false end
		-- QC M1: a destroyed / re-parented button never leaves its tooltip up.
		pcall(function() button.Destroying:Connect(hide) end)
		pcall(function() button.AncestryChanged:Connect(function(_, parent) if parent == nil then hide() end end) end)
		button.MouseEnter:Connect(show)
		button.SelectionGained:Connect(show)
		button.MouseLeave:Connect(hide)
		button.SelectionLost:Connect(hide)
		button.TouchLongPress:Connect(show)
	end)
	return tip
end
-- An empty state: a medallion glyph, a heading and a hint, centred in its box.
-- opts: name, glyph, title, hint, size, position, order.
function Theme.emptyState(parent, opts)
	opts = opts or {}
	local box = make("Frame", parent, {Name = opts.name or "Empty", BackgroundTransparency = 1, Size = opts.size or UDim2.new(1, 0, 0, 96), LayoutOrder = opts.order or 0,
		Position = opts.position or UDim2.new()})
	local medal = make("Frame", box, {Name = "Medal", AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, Theme.space.s), Size = UDim2.fromOffset(32, 32),
		BackgroundColor3 = C.inset, BorderSizePixel = 0})
	Theme.corner(medal, 16)
	make("UIStroke", medal, {Color = C.frame, Thickness = Theme.stroke.control})
	Theme.label(medal, {Name = "Glyph", Text = opts.glyph or "✦", Size = UDim2.fromScale(1, 1), TextXAlignment = Enum.TextXAlignment.Center, TextColor3 = C.gold,
		Font = Theme.font.heading, TextSize = Theme.text.heading})
	Theme.label(box, {Name = "Title", Text = opts.title or "Nothing here yet", Position = UDim2.fromOffset(0, 46), Size = UDim2.new(1, 0, 0, 20), Font = Theme.font.heading,
		TextSize = Theme.text.label, TextXAlignment = Enum.TextXAlignment.Center})
	Theme.label(box, {Name = "Hint", Text = opts.hint or "", Position = UDim2.fromOffset(Theme.space.m, 66), Size = UDim2.new(1, -2 * Theme.space.m, 0, 28), TextColor3 = C.dim,
		TextSize = Theme.text.small, TextWrapped = true, TextXAlignment = Enum.TextXAlignment.Center, TextYAlignment = Enum.TextYAlignment.Top})
	return box
end
-- A loading state ("Loading…", gently pulsing while live).
function Theme.loading(parent, text, opts)
	opts = opts or {}
	local l = Theme.label(parent, {Name = opts.name or "Loading", Text = (text or "Loading") .. "…", TextColor3 = C.dim, Font = Theme.font.label, TextSize = Theme.text.label,
		Size = opts.size or UDim2.new(1, 0, 0, 28), Position = opts.position or UDim2.new(), LayoutOrder = opts.order or 0, TextXAlignment = Enum.TextXAlignment.Center})
	if Theme.live() and not Theme.reduced() then
		Theme.tween(l, {TextTransparency = 0.45}, 0.6, "sine", {repeats = -1, reverses = true})
	end
	return l
end
-- A toast in the shared stack (Theme.hudLayout L.toastStack): an accent edge,
-- an optional heading and a line; rises into place and leaves after `seconds`
-- (at most L.toastStack.rows at once: three on tall screens; the one row of a
-- short screen queues through Theme.notice). The stack is re-placed when the
-- HUD context or the bars' lift changes. opts: head, tone ("gold" | "mint" | "ember" | "aether"), seconds.
function Theme.toast(gui, text, opts)
	opts = opts or {}
	local function slot()
		local size = Theme.screen(gui)
		return Theme.hudLayout(size.X, size.Y, {touch = Theme.touchViewport(size)}).toastStack
	end
	local where = slot()
	local stack = gui:FindFirstChild("ToastStack")
	if not stack then
		stack = make("Frame", gui, {Name = "ToastStack", BackgroundTransparency = 1, Active = false})
		make("UIListLayout", stack, {SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, Theme.space.xs), VerticalAlignment = Enum.VerticalAlignment.Bottom})
		local placed = stack
		Theme.onHudChange(nil, function() if placed.Parent then Theme.place(placed, slot()) end end)
	end
	Theme.place(stack, where)
	local L = {toastStack = where}
	local items = {}
	for _, c in ipairs(stack:GetChildren()) do if c:IsA("Frame") then table.insert(items, c) end end
	table.sort(items, function(a, b) return a.LayoutOrder < b.LayoutOrder end)
	local rows, compact = L.toastStack.rows or 3, L.toastStack.compact == true
	local queued = rows <= 1
	while not queued and #items >= rows do table.remove(items, 1):Destroy() end
	local order = (stack:GetAttribute("Seq") or 0) + 1
	stack:SetAttribute("Seq", order)
	local accent = C[opts.tone or "gold"] or C.gold
	local t = make("Frame", stack, {Name = "Toast", LayoutOrder = order, BackgroundColor3 = C.panel, BackgroundTransparency = 0.06, BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, if compact then L.toastStack.row else L.toastStack.row - Theme.space.xs)})
	Theme.corner(t, Theme.radius.card)
	Theme.rim(t, Theme.stroke.control)
	make("Frame", t, {Name = "Accent", BackgroundColor3 = accent, BorderSizePixel = 0, Position = UDim2.fromOffset(4, 6), Size = UDim2.new(0, 3, 1, -12)})
	-- §65: the compact (short-screen) row stacks the heading over one line.
	local headY, headH = if compact then 2 else 5, 14
	local lineY = if compact then 16 else 21
	Theme.label(t, {Name = "Head", Text = opts.head or "", Font = Theme.font.display, TextSize = Theme.text.display, TextColor3 = accent,
		Position = UDim2.fromOffset(16, headY), Size = UDim2.new(1, -28, 0, headH), Visible = opts.head ~= nil})
	Theme.label(t, {Name = "Message", Text = text, Font = Theme.font.label, TextSize = if compact then Theme.text.compactFloor else Theme.text.label,
		Position = UDim2.fromOffset(16, if opts.head then lineY else 0),
		Size = UDim2.new(1, -28, if opts.head then 0 else 1, if opts.head then (if compact then L.toastStack.row - lineY - 2 else 20) else 0), TextWrapped = not (compact and opts.head ~= nil)})
	make("UIPadding", t, {Name = "RevealPad", PaddingTop = UDim.new(0, 0)})
	if queued then
		-- The single row: wait for the notice before it (never replace it).
		t.Visible = false
		Theme.notice(L.toastStack.queue or "toastStack", opts.seconds or 4, function()
			if t.Parent then t.Visible = true; Theme.reveal(t) end
		end, function()
			if t.Parent then t:Destroy() end
		end)
		return t
	end
	Theme.reveal(t)
	pcall(function()
		task.delay(opts.seconds or 4, function()
			if t.Parent then t:Destroy() end
		end)
	end)
	return t
end
-- A confirm dialog: a scrim (tap to cancel), a framed card with a title, the
-- question and 44 px Confirm / Cancel buttons. opts: name, title, text, confirm
-- (caption), cancel (caption), danger (ember Confirm), onConfirm, onCancel.
-- Returns {frame, card, text, yes, no, show(question?), hide()}.
function Theme.confirm(gui, opts)
	opts = opts or {}
	local scrim = make("TextButton", gui, {Name = opts.name or "Confirm", Text = "", AutoButtonColor = false, BackgroundColor3 = C.scrim, BackgroundTransparency = 0.45,
		BorderSizePixel = 0, Size = UDim2.fromScale(1, 1), Visible = false, ZIndex = 40, Selectable = false})
	local card, body = Theme.frame(scrim, {name = "Dialog", title = opts.title or "ARE YOU SURE?", size = UDim2.fromOffset(360, 176), anchor = Vector2.new(0.5, 0.5),
		position = UDim2.fromScale(0.5, 0.5), zIndex = 41})
	card.Active = true
	Theme.fit(card, {w = 360, h = 176})
	local text = Theme.label(body, {Name = "Text", Text = opts.text or "", Position = UDim2.fromOffset(Theme.space.l, Theme.space.s), Size = UDim2.new(1, -2 * Theme.space.l, 0, 56),
		TextWrapped = true, TextYAlignment = Enum.TextYAlignment.Top, TextTruncate = Enum.TextTruncate.None})
	local yes = Theme.button(body, opts.confirm or "Confirm", {name = "ConfirmYes", tone = if opts.danger then "danger" else "primary", anchor = Vector2.new(1, 1),
		position = UDim2.new(0.5, -Theme.space.xs, 1, -Theme.space.l), size = UDim2.fromOffset(150, 44)})
	local no = Theme.button(body, opts.cancel or "Cancel", {name = "ConfirmNo", tone = "ghost", anchor = Vector2.new(0, 1),
		position = UDim2.new(0.5, Theme.space.xs, 1, -Theme.space.l), size = UDim2.fromOffset(150, 44)})
	local dialog = {frame = scrim, card = card, text = text, yes = yes, no = no}
	function dialog.hide() scrim.Visible = false end
	function dialog.show(question)
		if question then text.Text = question end
		scrim.Visible = true
		Theme.open(card)
	end
	yes.Activated:Connect(function() dialog.hide(); if opts.onConfirm then opts.onConfirm() end end)
	no.Activated:Connect(function() dialog.hide(); if opts.onCancel then opts.onCancel() end end)
	scrim.Activated:Connect(function() dialog.hide(); if opts.onCancel then opts.onCancel() end end)
	return dialog
end
-- A tabbed page shell: a framed window (title band, close button, a tab row)
-- around a scrolling content list. opts: name, title, tabs ({names}), selected,
-- onTab(name), onClose, size (UDim2 offsets), position, anchor, touch.
-- Returns {frame, body, tabs, content, close, setTab(name), open(), closeNow()}.
function Theme.shell(parent, opts)
	opts = opts or {}
	local size = opts.size or UDim2.fromOffset(460, 380)
	local header = if opts.touch then 50 else 34
	local frame, body = Theme.frame(parent, {name = opts.name or "Shell", title = opts.title, size = size, anchor = opts.anchor or Vector2.new(0.5, 0.5),
		position = opts.position or UDim2.fromScale(0.5, 0.5), visible = false, header = header})
	frame.Active = true
	Theme.fit(frame, {w = size.X.Offset, h = size.Y.Offset})
	local close = Theme.button(frame, "✕", {name = "CloseShell", tone = "ghost", anchor = Vector2.new(1, 0), position = UDim2.new(1, -4, 0, 3),
		size = UDim2.fromOffset(if opts.touch then 44 else 30, header - 6), textSize = Theme.text.label})
	local shell = {frame = frame, body = body, close = close}
	local top = 0
	if opts.tabs and #opts.tabs > 0 then
		local th = if opts.touch then Theme.space.touch + 6 else 32 -- the row's 3 px inset keeps each tab ≥ 44 px
		shell.tabs = Theme.tabs(body, opts.tabs, opts.selected or opts.tabs[1], function(name) shell.setTab(name) end,
			{position = UDim2.fromOffset(Theme.space.m, Theme.space.s), size = UDim2.new(1, -2 * Theme.space.m, 0, th)})
		top = Theme.space.s + th
	end
	local content = make("ScrollingFrame", body, {Name = "Content", BackgroundTransparency = 1, BorderSizePixel = 0, Position = UDim2.fromOffset(Theme.space.m, top + Theme.space.s),
		Size = UDim2.new(1, -2 * Theme.space.m, 1, -top - 2 * Theme.space.s), ScrollBarThickness = 4, ScrollBarImageColor3 = C.frame, CanvasSize = UDim2.new(),
		AutomaticCanvasSize = Enum.AutomaticSize.Y, ScrollingDirection = Enum.ScrollingDirection.Y})
	make("UIListLayout", content, {SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, Theme.space.s)})
	make("UIPadding", content, {Name = "RevealPad", PaddingTop = UDim.new(0, 2), PaddingBottom = UDim.new(0, Theme.space.s)})
	shell.content = content
	shell.selected = opts.selected or (opts.tabs and opts.tabs[1])
	function shell.setTab(name)
		shell.selected = name
		if shell.tabs then Theme.selectTab(shell.tabs, name) end
		Theme.reveal(content)
		if opts.onTab then opts.onTab(name) end
	end
	function shell.open() Theme.open(frame) end
	function shell.closeNow() Theme.close(frame) end
	close.Activated:Connect(function()
		Theme.close(frame)
		if opts.onClose then opts.onClose() end
	end)
	return shell
end

-- The hotbar team's STYLE table (hotbar.client.lua) in this theme's colours.
function Theme.hotbarStyle()
	local HB = Theme.HOTBAR
	return {
		slot = HB.slot, slotCompact = HB.slotCompact, gap = HB.gap, bottom = HB.bottom, reserve = HB.reserve, radius = 4, pad = 4,
		deep = C.inset, raised = C.raised, ivory = C.text, gold = C.gold, brass = C.frame, mint = C.mint, track = C.void,
		selected = C.gold, auto = C.mint, font = Theme.font.heading, countFont = Theme.font.number,
		glyphSize = 22, countSize = 10, keySize = 8, nameSize = 15,
	}
end

------------------------------------------------------------------------------
-- Isle clock (pure): date / season / time of day from Data.calendarAt.
------------------------------------------------------------------------------
local function ordinal(n)
	local tens = n % 100
	local suffix = if tens >= 11 and tens <= 13 then "th" else ({"st", "nd", "rd"})[n % 10] or "th"
	return n .. suffix
end
Theme.ordinal = ordinal
function Theme.isleClock(t, Data)
	if not Data or type(Data.calendarAt) ~= "function" then return nil end
	local ok, cal = pcall(Data.calendarAt, t)
	if not ok or type(cal) ~= "table" then return nil end
	local season = Data.SeasonById and Data.SeasonById[cal.season] or {}
	local dayLength = Data.Calendar and Data.Calendar.dayLength or 9150
	local minutes = math.floor((t - cal.dayStart) / dayLength * 1440) % 1440
	local hour, minute = minutes // 60, (minutes % 60) // 10 * 10
	local h12 = hour % 12
	if h12 == 0 then h12 = 12 end
	return {
		year = cal.year, season = cal.season, seasonName = season.name or cal.season, seasonColor = season.color or "F3EEE2", day = cal.day,
		date = (season.name or cal.season) .. " " .. ordinal(cal.day), clock = string.format("%d:%02d%s", h12, minute, if hour < 12 then "am" else "pm"),
		night = hour < 6 or hour >= 19, event = cal.event,
	}
end

------------------------------------------------------------------------------
-- World map (warp map tiles): island layout from world.server.lua (X/Z studs),
-- each tile's region (Data.Regions id) and its warp. travel = "recall" (the
-- recall charm verb, Hub/Home) or "guide" (Wayfinder waypoint to the island's
-- skyway beacon / entrance; region warps happen at the beacons in the world).
-- u / v / size place the illustrated tile on the Sky Chart (0..1 of the canvas,
-- px at full scale); x / z / r are the world layout the minimap tints use.
------------------------------------------------------------------------------
Theme.WorldMap = {
	bounds = {minX = -640, maxX = 940, minZ = -720, maxZ = 560},
	islands = {
		{id = "Hub", u = 0.42, v = 0.5, size = 150, name = "Compass Quay", region = "Hub", x = 0, z = 0, r = 115, top = "9DAA85", travel = "recall", target = "Hub"},
		{id = "SkywayTerrace", u = 0.42, v = 0.82, size = 100, name = "Guild Terrace", region = "Hub", x = 0, z = 232, r = 75, top = "A7B08A", travel = "guide", specs = {"anchor:Waypoint_Skyway"}},
		{id = "WardenReach", u = 0.42, v = 0.2, size = 95, name = "Warden Reach", region = "Hub", x = 0, z = -230, r = 70, top = "7C8498", travel = "guide", specs = {"region:Hub"}},
		{id = "Meadow", u = 0.24, v = 0.48, size = 100, name = "Mosswake Grove", region = "Meadow", x = -230, z = 0, r = 72, top = "8DB86E", travel = "guide", specs = {"region:Meadow", "warp:Meadow"}},
		{id = "MeadowReach", u = 0.24, v = 0.8, size = 95, name = "Meadow Reach", region = "Meadow", x = -230, z = 185, r = 70, top = "8DB86E", travel = "guide", specs = {"anchor:Waypoint_Entrance_Meadow", "region:Meadow"}},
		{id = "Quarry", u = 0.6, v = 0.48, size = 100, name = "Brassfall Quarry", region = "Quarry", x = 230, z = 0, r = 74, top = "9C9682", travel = "guide", specs = {"region:Quarry", "warp:Quarry"}},
		{id = "CinderShelf", u = 0.6, v = 0.2, size = 85, name = "Cinder Shelf", region = "Quarry", x = 230, z = -185, r = 58, top = "8F8676", travel = "guide", specs = {"anchor:Waypoint_Entrance_CinderShelf", "region:Quarry"}},
		{id = "Skyreach", u = 0.76, v = 0.64, size = 95, name = "Skyreach Heights", region = "Skyreach", x = 430, z = 110, r = 66, top = "96ACAB", travel = "guide", specs = {"warp:Skyreach", "region:Skyreach"}},
		{id = "Windpine", u = 0.08, v = 0.28, size = 110, name = "Windpine Grove", region = "Windpine", x = -500, z = -160, r = 85, top = "6B8E5A", travel = "guide", specs = {"warp:Windpine", "region:Windpine"}},
		{id = "Gloomhollow", u = 0.75, v = 0.18, size = 105, name = "Gloomhollow Caverns", region = "Gloomhollow", x = 440, z = -440, r = 82, top = "5B4F7A", travel = "guide", specs = {"warp:Gloomhollow", "region:Gloomhollow"}},
		{id = "Tidewater", u = 0.08, v = 0.74, size = 115, name = "Tidewater Shoals", region = "Tidewater", x = -520, z = 440, r = 92, top = "4FB0C6", travel = "guide", specs = {"warp:Tidewater", "region:Tidewater"}},
		{id = "Tempest", u = 0.89, v = 0.42, size = 95, name = "Tempest Spire", region = "Tempest", x = 600, z = -220, r = 70, top = "6F7FA8", travel = "guide", specs = {"warp:Tempest", "region:Tempest"}},
		{id = "ShatteredCrown", u = 0.92, v = 0.13, size = 115, name = "The Shattered Crown", region = "ShatteredCrown", x = 820, z = -600, r = 96, top = "B48CFF", travel = "guide", specs = {"warp:ShatteredCrown", "region:ShatteredCrown"}},
	},
	home = {id = "Home", u = 0.92, v = 0.86, size = 80, name = "Your Isle", region = "Home", travel = "recall", target = "Home", top = "7FA86A"},
}
-- Tile rectangle (0..1 of the map canvas) for an island.
function Theme.mapPoint(island)
	local b = Theme.WorldMap.bounds
	return (island.x - b.minX) / (b.maxX - b.minX), (island.z - b.minZ) / (b.maxZ - b.minZ)
end

------------------------------------------------------------------------------
-- Map art (§32, shared/MapArt.lua): tokens for the Sky Chart's 3D miniature
-- archipelago and the minimap's island plates. Added only; nothing above is
-- renamed. A bright day sky, cool stone, saturated foliage and a warm sun.
------------------------------------------------------------------------------
Theme.MapArt = {
	-- Sky Chart backdrop (top → horizon) and its cloud layers.
	skyTop = "4F8FD0", skyMid = "93C3EA", skyLow = "E3EFF7", cloud = "FFFFFF", cloudShade = "C9DBEA", haze = "F4F8FB",
	-- Miniature lighting (ViewportFrame Ambient / LightColor / LightDirection).
	ambient = "9AA4B8", sun = "FFF0D4", sunDirection = {-0.45, -1, -0.55},
	-- Island names: the theme's pixel display face, white with a heavy dark outline.
	labelFont = Theme.font.display, labelSize = 12, labelSizeCompact = 12, labelInk = "FFFFFF", labelOutline = "10151C",
	-- Warp points: a violet aether gem with a soft glow, a light pillar and a ground pad.
	warp = "7B4DFF", warpHi = "F0E6FF", warpGlow = "B48CFF", warpPad = "D9C8FF",
	-- Hover halo, the player's marker, locked-island wash and the requirement chip.
	halo = "FFE6A6", you = "6FE3C8", youInk = "05080C", lockWash = "7E8796", lockChip = "FF6B5A",
	-- Insets for the instanced isles (home, crew haven).
	insetFrame = "F0CE82", insetBack = "1A3550",
	-- Minimap plates: sea, cliff shadow and rim, water, paths, foliage, roofs, icons.
	sea = "173452", seaLow = "0D2238", shadow = "06101A", rim = "3E4856", water = "4FB6D8", waterDeep = "2D7FAE",
	path = "E2D3AC", bridge = "8B6A4A", canopy = "3F7A45", roof = "B0533F", beacon = "B48CFF", landmark = "FFD86B",
	npc = "F7C548", quest = "FFE14D", station = "6FE3C8",
}

------------------------------------------------------------------------------
-- HUD depth tokens (§34: shared/HudDepth.lua, overlay.client.lua, combat hitsplats).
------------------------------------------------------------------------------
Theme.HudDepth = {
	-- Action label / context menu: verb ivory, objects cyan, townsfolk yellow,
	-- creatures gold (level coloured green → red), players white, "/ N more" dim.
	verb = "F3EEE2", object = "5FE0E8", npc = "F7E26B", monster = "FFE14D", player = "FFFFFF", more = "A9B4C0",
	met = "6FE3C8", unmet = "FF6B5A", menuHead = "F7C548",
	-- Status orbs: liquid colours and the orb glass.
	orbHealth = "E8413C", orbPrayer = "5EC8E6", orbSpeed = "F2D15C", orbSpecial = "B07CFF", orbGlass = "0B1017", orbLow = "FF6B5A",
	-- Chat: game line colours by kind.
	chatLevel = "F7C548", chatRare = "FF8CF0", chatWarn = "FF8A7A", chatDrop = "8EE05A", chatCoins = "FFE6A6", chatAnnounce = "6FE3C8", chatInfo = "C9D3DC",
	-- Hitsplats: damage red, crit amber, miss blue, heal green, resist grey.
	splatHit = "C8282C", splatHitEdge = "4E0A0C", splatCrit = "FF9A1F", splatCritEdge = "6A2A00", splatMiss = "3E78C8", splatMissEdge = "1C3A66",
	splatHeal = "3FBF5A", splatHurt = "D2452E", splatResist = "7A858C", splatWeak = "FFD24A",
}

return Theme
