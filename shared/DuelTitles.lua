-- Duel titles on nameplates (ReplicatedStorage.AetherDuelTitles; docs/DEPTH-CONTRACT.md §59).
-- The §58 server publishes an earned, worn Sky Colosseum title as the player
-- attributes DuelTitle (the tier's title, "" when none) and DuelBanner (its
-- banner colour). titles.client.lua (StarterPlayerScripts.IsleDuelTitles)
-- draws it as a Skyforge chip above the Renown line on every player's head,
-- and ui.client.lua's Menu › Colosseum ladder paints it beside the name. Pure
-- rules live here so the client and the tests share them:
--   * spec: only a known tier title is drawn; its banner is the tier's own
--     colour (a stale or foreign DuelBanner never paints a title); the text
--     colour is the banner lifted until it reads >= 4.5:1 on the chip field.
--   * visible: your own title always shows; others' unless Menu › Settings ›
--     "Others' duel titles" (IsleSettingDuelTitles, default on) is off.
--   * layout: a billboard in studs plus a pixel floor (the §52 NPC plate rule),
--     its bottom edge (SizeOffset) above the Renown line's top, so the two
--     never overlap at any distance; phones get a nearer MaxDistance and a
--     >= 12 px text floor (Theme.text.compactFloor).
--   * clutter: a title stands down while its player stands within CLEAR studs
--     (flat) of a townsfolk head or a sign plaque, whose plates own that space.
local D = {}
D.SETTING = "IsleSettingDuelTitles" -- §35 saved toggle "Others' duel titles" (default ON)
D.ATTR_TITLE, D.ATTR_BANNER = "DuelTitle", "DuelBanner"
D.PLATE = {
	name = "DuelTitlePlate", field = "111822", stroke = "05080C", minContrast = 4.5,
	-- Renown line (features.client.lua RenownPlate): centred 3.9 studs over the head, 0.5 tall.
	renownLift = 3.9, renownHalf = 0.25, gap = 0.12,
	-- QC M2: the floor width fits the longest tier title at textMin on one line
	-- (D.textWidth, asserted in verify-titles); text inset = LABEL_INSET px.
	studs = {3.4, 0.34}, minSize = {196, 22}, maxSize = {268, 28},
	textMin = 12, textMax = 15, maxDistance = 60,
	phone = {maxDistance = 40, minSize = {196, 22}, maxSize = {236, 26}},
	-- QC M1: Builder Sans by family path (Font.new), bold.
	fontFamily = "rbxasset://fonts/families/BuilderSans.json", crestSize = 8,
}
D.LABEL_INSET = 28 -- px: crest column (20) + right margin (8)
-- Approximate advance widths of Builder Sans Bold in em (a conservative
-- table: Lune has no TextService). Unknown characters count as wide.
D.CHAR_EM = {[" "] = 0.27, i = 0.3, l = 0.3, j = 0.3, t = 0.38, f = 0.38, r = 0.4, I = 0.32,
	m = 0.88, w = 0.82, M = 0.9, W = 0.95}
function D.textWidth(text, px)
	local em = 0
	for _, code in utf8.codes(text) do
		local ch = utf8.char(code)
		local w = D.CHAR_EM[ch]
		if not w then
			if string.match(ch, "^%u$") then w = 0.68 elseif string.match(ch, "^[%l%d]$") then w = 0.58 else w = 0.9 end
		end
		em += w
	end
	return em * px
end
D.CLEAR = 5      -- studs (flat) around an NPC head or sign plaque
D.CLEAR_Y = 9    -- vertical window for the clutter check
D.REFRESH = 0.5  -- seconds between clutter passes

local function channels(hex)
	return tonumber(string.sub(hex, 1, 2), 16) / 255, tonumber(string.sub(hex, 3, 4), 16) / 255, tonumber(string.sub(hex, 5, 6), 16) / 255
end
local function lum(hex)
	local function lin(c) return if c <= 0.03928 then c / 12.92 else ((c + 0.055) / 1.055) ^ 2.4 end
	local r, g, b = channels(hex)
	return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
end
function D.contrast(a, b)
	local la, lb = lum(a), lum(b)
	if la < lb then la, lb = lb, la end
	return (la + 0.05) / (lb + 0.05)
end
local function mix(hex, other, k)
	local r1, g1, b1 = channels(hex)
	local r2, g2, b2 = channels(other)
	return string.format("%02X%02X%02X", math.floor((r1 + (r2 - r1) * k) * 255 + 0.5), math.floor((g1 + (g2 - g1) * k) * 255 + 0.5),
		math.floor((b1 + (b2 - b1) * k) * 255 + 0.5))
end
-- The banner lifted towards white until it reads on the field.
function D.textColor(banner)
	local c = banner
	for _ = 1, 10 do
		if D.contrast(c, D.PLATE.field) >= D.PLATE.minContrast then return c end
		c = mix(c, "FFFFFF", 0.2)
	end
	return "FFFFFF"
end
-- {id, title, banner, color} for a worn title, or nil (none / unknown).
function D.spec(DU, title)
	if type(title) ~= "string" or title == "" or type(DU) ~= "table" or type(DU.TIERS) ~= "table" then return nil end
	for _, t in ipairs(DU.TIERS) do
		if t.title == title then return {id = t.id, title = t.title, banner = t.banner, color = D.textColor(t.banner)} end
	end
	return nil
end
-- Is `target`'s title drawn for the viewer? setting = the viewer's
-- IsleSettingDuelTitles attribute (nil = default on).
function D.visible(isSelf, setting)
	if isSelf then return true end
	return setting ~= false
end
-- Billboard numbers for a device: lift (studs) of the bottom edge, the
-- studs + pixel size, the clamp and the text size bounds.
function D.layout(phone)
	local P = D.PLATE
	local minSize = if phone then P.phone.minSize else P.minSize
	local maxSize = if phone then P.phone.maxSize else P.maxSize
	return {lift = P.renownLift + P.renownHalf + P.gap, studs = P.studs, minSize = minSize, maxSize = maxSize,
		maxDistance = if phone then P.phone.maxDistance else P.maxDistance, textMin = P.textMin, textMax = P.textMax}
end
-- Pixel rects (+y up from the head anchor) at k px per stud: the renown line
-- and the title chip (clamped as the client clamps it). Used to prove the two
-- never overlap at any distance.
function D.rects(k, phone)
	local L = D.layout(phone)
	local P = D.PLATE
	local renown = {lo = (P.renownLift - P.renownHalf) * k, hi = (P.renownLift + P.renownHalf) * k}
	local boardH = L.studs[2] * k + L.minSize[2]
	local chipH = math.clamp(boardH, L.minSize[2], L.maxSize[2])
	local bottom = L.lift * k
	-- The chip is centred in its board; the board's bottom edge sits on `lift`.
	local centre = bottom + boardH / 2
	return {renown = renown, chip = {lo = centre - chipH / 2, hi = centre + chipH / 2}, chipH = chipH, boardH = boardH}
end
-- Does a player whose head is at `head` stand in another plate's space?
-- blockers: list of Vector3-like {X, Y, Z} (NPC heads, sign plaques).
function D.cluttered(head, blockers)
	if not head then return false end
	for _, b in ipairs(blockers or {}) do
		local dx, dz = b.X - head.X, b.Z - head.Z
		if dx * dx + dz * dz <= D.CLEAR * D.CLEAR and math.abs(b.Y - head.Y) <= D.CLEAR_Y then return true end
	end
	return false
end
-- The ladder row's title, as rich text (nil when not drawn).
function D.richText(spec)
	if not spec then return nil end
	local safe = string.gsub(spec.title, "[<>&\"']", "")
	return '<font color="#' .. spec.color .. '">⚔ ' .. safe .. "</font>"
end
return D
