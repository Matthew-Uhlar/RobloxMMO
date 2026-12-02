-- §61 UI polish (docs/DEPTH-CONTRACT.md §61): the shared Skyforge kit and the
-- whole-UI consistency pass.
--   A. Tokens and the component kit (radius / stroke / spacing / motion /
--      layer tokens, every component present, the interface-size setting
--      whitelisted with the same values the theme reads, skill icons).
--   B. Contrast (WCAG ≥ 4.5:1): text tokens on every surface they sit on,
--      button tones, rarity copy, the accents.
--   C. Colour-blind-safe rarity: pips + letters + labels, drawn on slots.
--   D. Motion: tweens only when live, reduced motion settles at once, open /
--      close / show, shimmer only on Legendary+ and never under reduced
--      motion, count-ups, the atlas and animate.client honour the setting.
--   E. Token usage in the feature scripts (no raw ScreenGuis, ad-hoc scale
--      loops, raw fonts or literal text sizes; raw colour literals ratcheted).
--   F. HUD lanes (pure Theme.hudLayout) at the landscape review viewports:
--      the §61 slots inside the screen and clear of the persistent HUD.
--   G. Every feature popup and HUD panel laid out headlessly at 1920×1080,
--      1366×768, 844×390 and 390×844 (tools/uipolish-shots.luau): inside the
--      screen, 44 px touch targets, text floor, no control over another, HUD
--      panels clear of the slots they do not own.
--   H. Wiring: both build lists, the contract, the preview tools, the
--      landscape orientation lock.
local fs = require("@lune/fs")
local roblox = require("@lune/roblox")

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
local function count(text, part)
	local n, at = 0, 1
	while true do
		local i = string.find(text, part, at, true)
		if not i then return n end
		n += 1
		at = i + #part
	end
end

local H = require("./tools/ui-harness")
local Data = H.Data
local baseEnv = { Enum = roblox.Enum, UDim = roblox.UDim, UDim2 = roblox.UDim2, Vector2 = roblox.Vector2, Color3 = roblox.Color3,
	ColorSequence = roblox.ColorSequence, NumberSequence = roblox.NumberSequence, NumberSequenceKeypoint = roblox.NumberSequenceKeypoint,
	Instance = { new = function(c) return H.new(c) end }, typeof = typeof }
local T = H.loadTheme(table.clone(baseEnv))

------------------------------------------------------------------------------
-- A. Tokens and the kit.
------------------------------------------------------------------------------
local partA = checks
for _, name in ipairs({ "shell", "card", "statRow", "progress", "setProgress", "confirm", "toast", "emptyState", "loading", "fit", "place", "gui",
	"tween", "press", "open", "close", "show", "reveal", "countUp", "shimmer", "rarityPips", "attachLore", "contrast", "uiScale", "fitScale",
	"rarityCue", "textFloor", "floorText", "touchViewport", "skillIcon" }) do
	ok(type(T[name]) == "function", "Theme." .. name .. " exists")
end
for _, key in ipairs({ "xs", "s", "m", "l", "xl", "touch" }) do ok(type(T.space[key]) == "number", "space." .. key) end
for _, key in ipairs({ "xs", "s", "m", "l", "xl" }) do ok(table.find(T.SPACING, T.space[key]) ~= nil, "space." .. key .. " is on the spacing scale") end
eq(T.space.touch, 44, "touch target token")
for name, r in pairs(T.radius) do if name ~= "round" then ok(r >= 2 and r <= 8, "radius." .. name .. " ≤ 8 (square-ish Skyforge corners)") end end
for _, k in ipairs({ "fast", "base", "slow" }) do ok(T.motion[k] > 0 and T.motion[k] <= 0.3, "motion." .. k .. " is short (" .. T.motion[k] .. " s)") end
ok(T.motion.fast < T.motion.base and T.motion.base < T.motion.slow, "motion scale ordered")
ok(T.motion.pop >= 0.9 and T.motion.press >= 0.94, "subtle pop / press scales")
ok(T.layer.hud < T.layer.feature and T.layer.feature < T.layer.panel and T.layer.panel < T.layer.popup and T.layer.popup < T.layer.modal, "layer order")
eq(T.minText.touch, 12, "touch text floor")
eq(T.minText.desktop, 11, "desktop text floor")
eq(T.textFloor(true), 12, "textFloor(touch)")
-- Interface size: the theme's values = the saved whitelist; parse / clean.
local PS = Data.PlayerSettings
local entry = PS.byAttr[T.UI_SCALE_ATTR]
ok(entry ~= nil and entry.kind == "enum", "Interface size is a whitelisted enum setting")
eq(table.concat(entry.values, ","), table.concat(T.UI_SCALES, ","), "theme UI_SCALES = the whitelist")
for _, v in ipairs(T.UI_SCALES) do
	local attr, value = PS.parse(T.UI_SCALE_ATTR .. "=" .. v)
	ok(attr == T.UI_SCALE_ATTR and value == v, "setting parses " .. v)
end
ok(PS.parse(T.UI_SCALE_ATTR .. "=500") == nil and PS.parse(T.UI_SCALE_ATTR .. "=big") == nil, "out-of-range sizes refused")
eq(PS.sanitize({ [T.UI_SCALE_ATTR] = "115", Junk = "1" })[T.UI_SCALE_ATTR], "115", "sanitize keeps the size")
local fakePlayer = { GetAttribute = function(_, k) return if k == T.UI_SCALE_ATTR then "130" else nil end }
eq(T.uiScale(fakePlayer), 1.3, "uiScale 130 %")
eq(T.uiScale({ GetAttribute = function() return nil end }), 1, "uiScale default")
eq(T.uiScale({ GetAttribute = function() return "9999" end }), 1.3, "uiScale clamped")
-- fitScale: never above the setting, shrinks only to fit.
eq(T.fitScale(1366, 768, 420, 300, 1), 1, "fits at 1")
eq(T.fitScale(1366, 768, 420, 300, 1.3), 1.3, "a larger interface when it fits")
ok(math.abs(T.fitScale(390, 844, 420, 300, 1) - (390 - 16) / 420) < 1e-6, "shrinks to the screen")
ok(T.fitScale(390, 844, 420, 300, 1.3) <= (390 - 16) / 420 + 1e-9, "the setting never overflows the screen")
-- Skill icons: every skill maps to a real §52 motif.
for _, skill in ipairs(Data.SkillOrder) do
	local family = T.SKILL_ICONS[skill]
	ok(family ~= nil and T.ICON_MOTIFS[family] ~= nil, "skill icon for " .. skill)
end
do
	local parent = H.new("Frame")
	local icon = T.skillIcon(parent, "Mining", 22, "8C7A6B")
	ok(icon.Parent == parent and icon.Name == "SkillIcon" and icon:GetAttribute("Skill") == "Mining" and icon.AnchorPoint == roblox.Vector2.zero, "skillIcon draws top-left anchored")
end
-- Components build headless.
do
	local gui = T.gui(H.new("PlayerGui"), "KitTest", "popup")
	eq(gui.DisplayOrder, T.layer.popup, "Theme.gui layer")
	eq(gui.ResetOnSpawn, false, "Theme.gui keeps across respawns")
	local card, body = T.card(gui, { title = "Barrow Chest", subtitle = "Six Wardens", icon = Data.Items.OssricHelm })
	ok(card:FindFirstChild("Title") and card:FindFirstChild("Subtitle") and body and card:FindFirstChild("Edge"), "card parts")
	local icon = card:FindFirstChild("Icon")
	ok(icon and icon.AnchorPoint == roblox.Vector2.zero, "card icon placed top-left")
	local row, value = T.statRow(gui, "Rolls", "6")
	ok(row:FindFirstChild("Label") and value.Text == "6" and value.TextXAlignment == roblox.Enum.TextXAlignment.Right, "stat row")
	local bar = T.progress(gui, {})
	T.setProgress(bar, 0.25, "25%")
	ok(bar.Fill.Size == roblox.UDim2.fromScale(0.25, 1) and bar.Caption.Text == "25%", "progress (settled headless)")
	local dialog = T.confirm(gui, { text = "Leave?", danger = true })
	ok(not dialog.frame.Visible, "confirm starts hidden")
	dialog.show("Leave the crypt?")
	ok(dialog.frame.Visible and dialog.text.Text == "Leave the crypt?", "confirm shows its question")
	eq(dialog.yes.Size.Y.Offset, 44, "confirm buttons are touch-sized")
	eq(dialog.yes:GetAttribute("Tone"), "danger", "a dangerous confirm is ember")
	H.press(dialog.no)
	ok(not dialog.frame.Visible, "cancel hides")
	local empty = T.emptyState(gui, { title = "No trades yet.", hint = "Start one with /trade." })
	ok(empty:FindFirstChild("Title").Text == "No trades yet." and empty:FindFirstChild("Hint") and empty:FindFirstChild("Medal"), "empty state")
	local loading = T.loading(gui, "Opening your ledger")
	eq(loading.Text, "Opening your ledger…", "loading state")
	local shell = T.shell(gui, { title = "KIT", tabs = { "One", "Two" }, touch = true })
	ok(shell.tabs.One and shell.tabs.Two and shell.content:FindFirstChildOfClass("UIListLayout"), "tabbed shell")
	ok(shell.close.Size.X.Offset >= 44 and shell.close.Size.Y.Offset >= 44, "touch shell close is ≥ 44 px")
	ok(shell.tabs.One.Parent.Size.Y.Offset - 6 >= 44, "touch shell tabs are ≥ 44 px")
	shell.setTab("Two")
	eq(shell.selected, "Two", "setTab")
	eq(shell.tabs.Two:GetAttribute("Tone"), "primary", "the chosen tab is gold")
	local b = T.button(gui, "Go")
	ok(b:GetAttribute("Pressable") == true, "every Theme button gets hover / press feedback")
	b.MouseEnter:Fire()
	ok(b:FindFirstChild("Hover") ~= nil, "hover wash")
	b.MouseButton1Down:Fire()
	ok(b:FindFirstChild("Press") ~= nil, "press scale")
end
print("Part A (tokens, kit): " .. (checks - partA) .. " checks.")

------------------------------------------------------------------------------
-- B. Contrast.
------------------------------------------------------------------------------
local partB = checks
local hex = T.hex
local surfaces = { "void", "inset", "panel", "panelTop" }
for _, fg in ipairs({ "text", "dim", "faint", "gold", "goldSoft", "mint", "ember", "health", "defense", "mana", "xp", "aether", "sky", "foe", "ally", "candle" }) do -- (chest: a map-cell fill, not copy)
	for _, bg in ipairs(surfaces) do
		ok(T.contrast(hex[fg], hex[bg]) >= 4.5, fg .. " on " .. bg .. " ≥ 4.5 (" .. string.format("%.2f", T.contrast(hex[fg], hex[bg])) .. ")")
	end
end
for _, fg in ipairs({ "text", "dim", "gold", "mint", "ember" }) do
	ok(T.contrast(hex[fg], hex.raised) >= 4.5, fg .. " on raised controls ≥ 4.5")
end
for name, r in pairs(T.Rarities) do
	for _, bg in ipairs({ "void", "inset", "panel" }) do ok(T.contrast(r.hex, hex[bg]) >= 4.5, name .. " on " .. bg) end
	for _, bg in ipairs({ "void", "inset", "panel", "panelTop", "raised" }) do ok(T.contrast(r.text, hex[bg]) >= 4.5, name .. " copy on " .. bg) end
end
-- Button tones: copy on fill.
for _, tone in ipairs({ "primary", "secondary", "danger", "selected", "ghost" }) do
	local b = T.button(H.new("Frame"), "X", { tone = tone })
	local fg, bg = b.TextColor3:ToHex(), b.BackgroundColor3:ToHex()
	ok(T.contrast(fg, bg) >= 4.5, tone .. " button copy ≥ 4.5 (" .. string.format("%.2f", T.contrast(fg, bg)) .. ")")
end
-- The §34 footer (prompt yellow) and HUD depth chat colours on the tooltip.
ok(T.contrast(hex.prompt, hex.panel) >= 4.5, "the §34 click prompt on the tooltip")
for _, k in ipairs({ "chatLevel", "chatRare", "chatWarn", "chatDrop", "chatCoins", "chatAnnounce", "chatInfo" }) do
	ok(T.contrast(T.HudDepth[k], hex.void) >= 4.5, k .. " readable")
end
print("Part B (contrast): " .. (checks - partB) .. " checks.")

------------------------------------------------------------------------------
-- C. Colour-blind-safe rarity cues.
------------------------------------------------------------------------------
local partC = checks
local letters, last = {}, -1
for _, name in ipairs({ "Common", "Uncommon", "Rare", "Epic", "Legendary", "Mythic" }) do
	local cue = T.rarityCue(name)
	ok(cue.pips > last, name .. " has more pips than the tier below (" .. cue.pips .. ")")
	last = cue.pips
	ok(letters[cue.letter] == nil, name .. " letter is unique")
	letters[cue.letter] = true
	eq(cue.label, string.upper(name), name .. " label")
end
do
	local defs = {}
	for id, def in pairs(Data.Items) do if not defs[def.rarity or "Common"] then defs[def.rarity or "Common"] = def end end
	for rarity, def in pairs(defs) do
		local slot = T.slot(H.new("Frame"), { size = 44 })
		T.setSlot(slot, { def = def, id = def.id, count = 3 })
		local tier = slot:FindFirstChild("Tier")
		local shown = 0
		for _, pip in ipairs(tier:GetChildren()) do if pip.ClassName == "Frame" and pip.Visible then shown += 1 end end
		eq(shown, T.rarity(rarity).pips, rarity .. " slot draws its pips")
		eq(tier:GetAttribute("Rarity"), string.upper(rarity), rarity .. " slot names its tier")
		ok(slot:FindFirstChild("Shimmer") == nil, rarity .. ": no shimmer headless")
	end
	local slot = T.slot(H.new("Frame"), { size = 44 })
	T.setSlot(slot, {})
	ok(not slot.Tier.Visible, "an empty slot shows no pips")
end
-- The tooltip names the rarity in words (§34 lore), so the hue is never alone.
do
	local def
	for _, d in pairs(Data.Items) do if d.rarity == "Epic" then def = d break end end
	local lines = T.lore(def, { Data = Data })
	local found = false
	for _, l in ipairs(lines) do if l.kind == "rarity" and has(l.text, "EPIC") then found = true end end
	ok(found, "lore spells out the rarity")
	local clickFound = false
	for _, l in ipairs(lines) do if l.kind == "click" and l.color == hex.prompt then clickFound = true end end
	ok(clickFound, "lore ends with the §34 click footer")
end
print("Part C (rarity cues): " .. (checks - partC) .. " checks.")

------------------------------------------------------------------------------
-- D. Motion.
------------------------------------------------------------------------------
local partD = checks
local function liveTheme(reduced)
	local created = {}
	local playerAttrs = { IsleSettingReducedMotion = reduced }
	local player = H.new("Player")
	for k, v in pairs(playerAttrs) do player:SetAttribute(k, v) end
	local tweens = {
		Create = function(_, object, info, goals)
			local done = { handlers = {} }
			function done:Connect(f) table.insert(self.handlers, f) return { Disconnect = function() end } end
			local tween = { object = object, goals = goals, Completed = done, played = false }
			function tween.Play() tween.played = true end
			function tween.finish()
				for k, v in pairs(goals) do object[k] = v end
				for _, f in ipairs(done.handlers) do f() end
			end
			table.insert(created, tween)
			return tween
		end,
	}
	local services = {
		RunService = { IsClient = function() return true end, IsRunning = function() return true end },
		TweenService = tweens,
		Players = { LocalPlayer = player },
	}
	local env = table.clone(baseEnv)
	env.game = { GetService = function(_, name) return services[name] end }
	env.TweenInfo = { new = function(...) return { ... } end }
	env.task = { delay = function() end, defer = function(f, ...) f(...) end }
	return H.loadTheme(env), created, player
end
do
	local LT, created = liveTheme(false)
	ok(LT.live(), "a running client is live")
	local f = H.new("Frame", { BackgroundTransparency = 1 })
	local tween = LT.tween(f, { BackgroundTransparency = 0.5 }, LT.motion.fast)
	ok(tween ~= nil and tween.played and #created == 1, "tweens play when live")
	eq(f.BackgroundTransparency, 1, "a live tween does not jump")
	-- open: pop from 94 % of the fitted size to it.
	local panel = H.new("Frame", { Size = roblox.UDim2.fromOffset(300, 200), Visible = false })
	LT.fit(panel)
	local fit = panel:FindFirstChild("Fit")
	LT.open(panel)
	ok(panel.Visible and math.abs(fit.Scale - fit:GetAttribute("Target") * LT.motion.pop) < 1e-6, "open starts at the pop scale")
	eq(created[#created].goals.Scale, fit:GetAttribute("Target"), "open eases to the fitted size")
	-- close: hidden only once the shrink completes.
	LT.close(panel)
	ok(panel.Visible and panel:GetAttribute("Closing") == true, "close animates first")
	created[#created].finish()
	ok(not panel.Visible and fit.Scale == fit:GetAttribute("Target"), "close hides at the end and restores the scale")
	-- show: only on a change.
	local before = #created
	LT.show(panel, false)
	eq(#created, before, "show(false) on a hidden panel does nothing")
	LT.show(panel, true)
	ok(panel.Visible and #created == before + 1, "show(true) opens")
	-- shimmer: Legendary+ only, live only.
	local slot = H.new("Frame")
	ok(LT.shimmer(slot, "Legendary") ~= nil and slot:FindFirstChild("Shimmer") ~= nil, "Legendary shimmers")
	ok(LT.shimmer(H.new("Frame"), "Rare") == nil, "Rare does not shimmer")
	ok(LT.shimmer(slot, "Common") == nil and slot:FindFirstChild("Shimmer") == nil, "a slot that drops below Legendary loses the shimmer")
	-- reveal: the page rises from +8 px.
	local list = H.new("ScrollingFrame")
	local pad = H.new("UIPadding", { PaddingTop = roblox.UDim.new(0, 2) })
	pad.Parent = list
	LT.reveal(list)
	eq(pad.PaddingTop.Offset, 10, "reveal starts 8 px low")
	eq(created[#created].goals.PaddingTop.Offset, 2, "reveal eases to rest")
end
do
	local LT, created = liveTheme(true)
	ok(LT.reduced(), "reduced motion read from Settings")
	local f = H.new("Frame", { BackgroundTransparency = 1 })
	ok(LT.tween(f, { BackgroundTransparency = 0.5 }) == nil and f.BackgroundTransparency == 0.5 and #created == 0, "reduced motion settles at once")
	local panel = H.new("Frame", { Size = roblox.UDim2.fromOffset(300, 200), Visible = true })
	LT.fit(panel)
	LT.close(panel)
	ok(not panel.Visible, "reduced motion closes at once")
	LT.open(panel)
	eq(panel.Fit.Scale, panel.Fit:GetAttribute("Target"), "reduced motion opens at size")
	ok(LT.shimmer(H.new("Frame"), "Mythic") == nil, "no shimmer under reduced motion")
	local l = H.new("TextLabel", { Text = "" })
	LT.countUp(l, 1234)
	eq(l.Text, "1,234", "count-up lands on the total at once")
	ok(LT.tween(f, { BackgroundTransparency = 0.2 }, 0.1, nil, { always = true }) ~= nil, "opts.always animates essential motion")
end
do
	-- Harness (not live): everything settles, close is immediate.
	local panel = H.new("Frame", { Size = roblox.UDim2.fromOffset(300, 200), Visible = true })
	T.fit(panel)
	T.close(panel)
	ok(not panel.Visible, "headless close is immediate")
	local l = H.new("TextLabel", { Text = "" })
	T.countUp(l, 50, function(n) return "+" .. n end)
	eq(l.Text, "+50", "headless count-up")
end
do
	local ui = fs.readFile("ui.client.lua")
	ok(has(ui, "UI.T.tween(UI.atlasScale,{Scale=UI.atlasTarget},.26,\"back\")") and has(ui, "local reducedOpen=UI.T.reduced()"), "the atlas opens through the shared reduced-motion-aware tween")
	ok(has(ui, "UI.T.tween(glow,{BackgroundTransparency=on and .9 or 1},UI.T.motion.fast)") and has(ui, "UI.T.tween(pressScale,{Scale=UI.T.motion.press},.08)"), "atlas hover / press use the motion tokens")
	ok(has(ui, "if UI.lastPage~=pageKey then UI.lastPage=pageKey;UI.T.reveal(scroll) end"), "tab / section changes reveal the page")
	ok(not has(ui, "TweenService:Create(UI.atlasScale"), "no raw atlas tween left")
	local anim = fs.readFile("animate.client.lua")
	ok(has(anim, 'player:GetAttribute("IsleSettingReducedMotion") == true'), "animate.client honours Settings › Reduced motion")
	for _, f in ipairs({ "crypts.client.lua", "hearts.client.lua", "duel.client.lua" }) do
		local src = fs.readFile(f)
		ok(has(src, "T.countUp(") or has(src, "T.setProgress(") or has(src, "T.show("), f .. " uses the shared motion")
	end
	ok(has(fs.readFile("crypts.client.lua"), "T.shimmer(cellFrame, def.rarity)"), "rare chest loot shimmers")
	ok(has(fs.readFile("crypts.client.lua"), "T.countUp(count, row.count"), "chest counts count up")
end
print("Part D (motion): " .. (checks - partD) .. " checks.")

------------------------------------------------------------------------------
-- E. Token usage in the feature scripts.
------------------------------------------------------------------------------
local partE = checks
-- Raw colour literals left per script (world dressing / FX parts, data hues):
-- a ratchet, so UI drift cannot creep back. Lower it when you remove one.
local RAW_COLOUR_BUDGET = { ["crypts.client.lua"] = 6, ["duel.client.lua"] = 0, ["trade.client.lua"] = 0, ["story.client.lua"] = 0, ["runes.client.lua"] = 1,
	["sailing.client.lua"] = 6, ["hearts.client.lua"] = 0, ["raid.client.lua"] = 0, ["features.client.lua"] = 1, ["titles.client.lua"] = 0 }
for file, budget in pairs(RAW_COLOUR_BUDGET) do
	local src = fs.readFile(file)
	local raw = count(src, "Color3.fromRGB(") + count(src, "Color3.new(") + count(src, 'Color3.fromHex("')
	ok(raw <= budget, file .. ": raw colour literals " .. raw .. " ≤ " .. budget)
	ok(not has(src, 'make("ScreenGui"'), file .. ": ScreenGui through Theme.gui")
	ok(not has(src, "local scales = {}") and not has(src, "local function rescale"), file .. ": no ad-hoc scale loop (Theme.fit)")
	ok(not string.find(src, "TextSize = %d"), file .. ": no literal text sizes (Theme.text)")
	ok(not has(src, "Enum.Font."), file .. ": fonts from Theme.font")
end
for file, needles in pairs({
	["crypts.client.lua"] = { "T.gui(", "L.featureHud", "L.setChip", "T.fit(puzzle)", "T.fit(reward)", "T.show(hud", "T.confirm(gui", "T.attachLore(cellFrame", "T.rarityPips(cellFrame", "T.floorText(hud, L.touch)" },
	["duel.client.lua"] = { "T.gui(", "L.duelHud", "T.fit(card)", "T.fit(rules", "T.show(rules", "T.show(hud", "T.setProgress(b.track" },
	["trade.client.lua"] = { "T.gui(", "T.fit(window", "T.fit(requestCard)", "T.show(window", "T.attachLore(", "T.emptyState(logList", "local function layoutTrade()" },
	["story.client.lua"] = { "T.gui(", "T.fit(panel)", "T.fit(title)", "L.featureHud", "T.show(strip" },
	["runes.client.lua"] = { "T.gui(", "L.featureHud", "L.pouchChip", "T.open(picker)", "T.setProgress(power" },
	["sailing.client.lua"] = { "T.gui(", "L.shipHud", "T.fit(picker)", "T.card(list" },
	["hearts.client.lua"] = { "T.gui(", "L.heartChip", "T.press(chip)", "T.countUp(pop" },
	["raid.client.lua"] = { "T.gui(", "L.featureHud", "L.rightTop", "toastStack", "T.show(hud" },
	["features.client.lua"] = { "T.gui(", "T.fit(picker)", "T.open(picker)" },
}) do
	local src = fs.readFile(file)
	for _, n in ipairs(needles) do ok(has(src, n), file .. " uses " .. n) end
end
-- Every feature script reaches the theme the same way.
for _, file in ipairs({ "crypts.client.lua", "duel.client.lua", "trade.client.lua", "story.client.lua", "runes.client.lua", "sailing.client.lua", "hearts.client.lua",
	"raid.client.lua", "features.client.lua", "titles.client.lua" }) do
	ok(has(fs.readFile(file), 'require(ReplicatedStorage:WaitForChild("AetherUiTheme"))'), file .. " requires the shared theme")
end
-- The atlas: Interface size, skill icons.
do
	local ui = fs.readFile("ui.client.lua")
	ok(has(ui, 'card({name="SettingUiScale"') and has(ui, "UI.saveSetting(SA,v)") and has(ui, 'table.insert(watchedSettings,{attr="IsleSettingUiScale"})'), "Settings › Interface size")
	ok(has(ui, "function UI.applyScale()") and has(ui, "atlas.Size=UDim2.new(1/s,-20/s,1/s,-20/s)"), "the atlas draws at the interface size without overflowing")
	ok(has(ui, "UI.T.skillIcon(tileButton,skill"), "skill tiles show their skill icon")
end
print("Part E (token usage): " .. (checks - partE) .. " checks.")

------------------------------------------------------------------------------
-- F. HUD lanes (pure).
------------------------------------------------------------------------------
local partF = checks
local function hit(a, b) return a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h end
local PERSISTENT = { "mapBlock", "orbs", "sidebar", "hotbar", "action", "heartChip", "pouchChip", "chatTabs" }
local LANDSCAPE = { { 1920, 1080 }, { 1366, 768 }, { 1280, 720 }, { 1024, 768 }, { 844, 390 }, { 730, 303 } }
for _, vp in ipairs(LANDSCAPE) do
	for _, lift in ipairs({ 0, 60 }) do
		local w, h = vp[1], vp[2]
		local touch = h < 520
		local tag = " at " .. w .. "x" .. h .. (if lift > 0 then " lift " .. lift else "")
		local L = T.hudLayout(w, h, { touch = touch, lift = lift })
		for _, name in ipairs({ "featureHud", "setChip", "duelHud", "toastStack", "popup" }) do
			local r = L[name]
			ok(r.x >= 0 and r.y >= 0 and r.x + r.w <= w and r.y + r.h <= h, name .. " on screen" .. tag)
		end
		local owned = { featureHud = { mapBlock = false }, setChip = {}, duelHud = {} }
		for name, _ in pairs(owned) do
			local r = L[name]
			if r.w > 0 and r.h > 0 then
				for _, other in ipairs(PERSISTENT) do
					local o = L[other]
					if o and (o.w or o.size or 0) > 0 then
						local ow, oh = o.w or o.size, o.h or o.size
						ok(not hit(r, { x = o.x, y = o.y, w = ow, h = oh }), name .. " clear of " .. other .. tag)
					end
				end
			end
		end
		if L.actionLabel.w > 0 and L.duelHud.w > 0 then ok(not hit(L.duelHud, L.actionLabel), "duelHud clear of the action label" .. tag) end
		ok(not hit(L.featureHud, L.chat) or L.chat.y >= L.featureHud.y + L.featureHud.h, "featureHud above the chat lane" .. tag)
		ok(L.toastStack.y + L.toastStack.h <= L.band.y, "toasts sit above the hotbar band" .. tag)
		if touch then
			ok(L.setChip.h >= 44 and L.heartChip.w >= 44, "touch chips ≥ 44 px" .. tag)
			ok(L.duelHud.compact and L.duelHud.h >= 118, "touch duel HUD has room for 44 px controls" .. tag)
		end
		if L.short then ok(L.featureHud.compact and L.featureHud.w <= 200, "phones get the compact feature card" .. tag) end
		ok(L.shipHud.h >= 56, "ship HUD has room for its controls" .. tag)
	end
end
-- A narrow screen never overflows the hotbar.
for _, w in ipairs({ 390, 480, 600 }) do
	local L = T.hudLayout(w, 844, { touch = true })
	ok(L.hotbar.x >= 0 and L.hotbar.x + L.hotbar.w <= w, "hotbar fits a " .. w .. " px wide screen")
end
print("Part F (HUD lanes): " .. (checks - partF) .. " checks.")

------------------------------------------------------------------------------
-- G. Every feature popup and HUD panel at the four review viewports.
------------------------------------------------------------------------------
local partG = checks
local R = require("./tools/uipolish-shots")
-- Minimal layout evaluator over H.dump trees (the same model as
-- tools/draw-layout.py): UDim2 + AnchorPoint, UIScale about the anchor,
-- UIPadding, UISizeConstraint, list / grid layouts, scrolling canvases.
local GUI = { Frame = true, TextLabel = true, TextButton = true, ImageLabel = true, ImageButton = true, ScrollingFrame = true, ViewportFrame = true, TextBox = true, CanvasGroup = true }
local TEXT = { TextLabel = true, TextButton = true, TextBox = true }
local function comp(node, class)
	for _, c in ipairs(node.children) do if c.class == class then return c end end
	return nil
end
local function u2(v) return if type(v) == "table" then v else { 0, 0, 0, 0 } end
local function pad(node, w, h)
	local p = comp(node, "UIPadding")
	if not p then return 0, 0, 0, 0 end
	local function d(k, ref) local v = p.props[k] return if type(v) == "table" then v[1] * ref + v[2] else 0 end
	return d("PaddingLeft", w), d("PaddingTop", h), d("PaddingRight", w), d("PaddingBottom", h)
end
local function visibleKids(node)
	local out = {}
	for _, c in ipairs(node.children) do if GUI[c.class] and c.props.Visible ~= false then table.insert(out, c) end end
	return out
end
local function sizeOf(node, pw, ph)
	local s = u2(node.props.Size)
	local w, h = s[1] * pw + s[2], s[3] * ph + s[4]
	local c = comp(node, "UISizeConstraint")
	if c then
		local mx, mn = c.props.MaxSize, c.props.MinSize
		if type(mx) == "table" then w, h = math.min(w, mx[1]), math.min(h, mx[2]) end
		if type(mn) == "table" then w, h = math.max(w, mn[1]), math.max(h, mn[2]) end
	end
	return w, h
end
-- Children placements in the parent's logical content box: {node, x, y, w, h}.
local function place(node, cw, ch)
	local kids = visibleKids(node)
	local out = {}
	local list, grid = comp(node, "UIListLayout"), comp(node, "UIGridLayout")
	if list or grid then table.sort(kids, function(a, b) return (a.props.LayoutOrder or 0) < (b.props.LayoutOrder or 0) end) end
	if grid then
		local cs, cp = u2(grid.props.CellSize), u2(grid.props.CellPadding)
		local w, h = cs[1] * cw + cs[2], cs[3] * ch + cs[4]
		local gx, gy = cp[1] * cw + cp[2], cp[3] * ch + cp[4]
		local cols = math.max(1, math.floor((cw + gx) / math.max(1, w + gx)))
		for i, k in ipairs(kids) do
			local r, c = (i - 1) // cols, (i - 1) % cols
			table.insert(out, { k, c * (w + gx), r * (h + gy), w, h })
		end
	elseif list then
		local horizontal = list.props.FillDirection == "Horizontal"
		local p = list.props.Padding
		local gap = if type(p) == "table" then p[1] * (if horizontal then cw else ch) + p[2] else 0
		local at = 0
		for _, k in ipairs(kids) do
			local w, h = sizeOf(k, cw, ch)
			if horizontal then table.insert(out, { k, at, 0, w, h }); at += w + gap
			else table.insert(out, { k, 0, at, w, h }); at += h + gap end
		end
	else
		for _, k in ipairs(kids) do
			local w, h = sizeOf(k, cw, ch)
			local pos, a = u2(k.props.Position), k.props.AnchorPoint or { 0, 0 }
			table.insert(out, { k, pos[1] * cw + pos[2] - a[1] * w, pos[3] * ch + pos[4] - a[2] * h, w, h })
		end
	end
	return out, (list or grid) ~= nil
end
local function scaleOf(node)
	local s = comp(node, "UIScale")
	local v = s and s.props.Scale
	return if type(v) == "number" then v else 1
end
local function evaluate(guis, sw, sh)
	local boxes, overlaps = {}, {}
	local function walk(node, px, py, pw, ph, S, depth, clip, top)
		local s = scaleOf(node)
		if s ~= 1 then
			local a = node.props.AnchorPoint or { 0, 0 }
			local ax, ay = px + pw * a[1], py + ph * a[2]
			pw, ph = pw * s, ph * s
			px, py = ax - pw * a[1], ay - ph * a[2]
			S *= s
		end
		table.insert(boxes, { node = node, x = px, y = py, w = pw, h = ph, S = S, depth = depth, clip = clip, top = top })
		local lw, lh = pw / S, ph / S
		local pl, pt, pr, pb = pad(node, lw, lh)
		local inner = clip
		if node.class == "ScrollingFrame" or node.props.ClipsDescendants == true then
			inner = { math.max(clip[1], px), math.max(clip[2], py), math.min(clip[3], px + pw), math.min(clip[4], py + ph) }
		end
		local placements, laidOut = place(node, lw - pl - pr, lh - pt - pb)
		if not laidOut then
			-- Controls laid over each other (absolute layouts only).
			local controls = {}
			for _, p in ipairs(placements) do
				local k = p[1]
				if TEXT[k.class] and p[4] > 1 and p[5] > 1 and (k.class == "TextButton" or (type(k.props.Text) == "string" and k.props.Text ~= "")) then table.insert(controls, p) end
			end
			for i = 1, #controls do
				for j = i + 1, #controls do
					local a, b = controls[i], controls[j]
					if a[1].class == "TextButton" or b[1].class == "TextButton" then
						local ix = math.min(a[2] + a[4], b[2] + b[4]) - math.max(a[2], b[2])
						local iy = math.min(a[3] + a[5], b[3] + b[5]) - math.max(a[3], b[3])
						if ix > 4 and iy > 4 then table.insert(overlaps, a[1].props.Name .. " / " .. b[1].props.Name) end
					end
				end
			end
		end
		for _, p in ipairs(placements) do
			walk(p[1], px + (pl + p[2]) * S, py + (pt + p[3]) * S, p[4] * S, p[5] * S, S, depth + 1, inner, top)
		end
	end
	for _, gui in ipairs(guis) do
		if gui.props.Enabled ~= false then
			local placements = place(gui, sw, sh)
			for _, p in ipairs(placements) do walk(p[1], p[2], p[3], p[4], p[5], 1, 0, { 0, 0, sw, sh }, p[1]) end
		end
	end
	return boxes, overlaps
end
local OWN = { CryptHud = { mapBlock = true }, RaidHud = {}, EncounterStrip = {}, DuelHud = {}, CryptSetChip = {} }
local shotsSeen = 0
for _, vp in ipairs(R.VIEWPORTS) do
	local size = roblox.Vector2.new(vp[1], vp[2])
	local sw, sh = vp[1], vp[2]
	local touch = R.isTouch(size)
	local landscape = sw > sh
	local floor = T.textFloor(touch)
	local shots = {}
	for _, filter in ipairs({ "Popup", "HUD-" }) do
		for _, s in ipairs(R.shots(size, filter)) do if #s.guis > 0 then table.insert(shots, s) end end
	end
	ok(#shots >= 13, "feature shots at " .. sw .. "x" .. sh .. " (" .. #shots .. ")")
	for _, shot in ipairs(shots) do
		shotsSeen += 1
		local tag = shot.id .. " at " .. sw .. "x" .. sh
		local boxes, overlaps = evaluate(shot.guis, sw, sh)
		eq(#overlaps, 0, tag .. ": no control laid over another (" .. table.concat(overlaps, ", ") .. ")")
		local problems = {}
		for _, b in ipairs(boxes) do
			local n = b.node
			local vis = b.x + b.w > b.clip[1] + 0.5 and b.x < b.clip[3] - 0.5 and b.y + b.h > b.clip[2] + 0.5 and b.y < b.clip[4] - 0.5
			if vis and b.w > 0.5 and b.h > 0.5 then
				local onScreen = b.clip[1] == 0 and b.clip[2] == 0 and b.clip[3] == sw and b.clip[4] == sh
				if onScreen and (n.props.BackgroundTransparency or 0) < 1 and (b.x < -0.5 or b.y < -0.5 or b.x + b.w > sw + 0.5 or b.y + b.h > sh + 0.5) then
					table.insert(problems, "overflow " .. tostring(n.props.Name))
				end
				if touch and (n.class == "TextButton" or n.class == "TextBox") and n.props.Active ~= false and (b.w < 43.5 or b.h < 43.5) then
					table.insert(problems, string.format("touch %s %dx%d", tostring(n.props.Name), b.w, b.h))
				end
				if TEXT[n.class] and not n.props.TextScaled and type(n.props.Text) == "string" and string.match(n.props.Text, "%S") then
					local short = #(n.props.Text:gsub("^%s+", ""):gsub("%s+$", "")) <= 2
					local want = if n.props.Font == "Arcade" or short then T.minText.counter else floor
					if (n.props.TextSize or 14) * b.S < want - 0.05 then
						table.insert(problems, string.format("text %s %.1fpx", tostring(n.props.Name), (n.props.TextSize or 14) * b.S))
					end
				end
				if shot.kind == "hud" and landscape and b.depth == 0 and not (b.w >= sw * 0.95 and b.h >= sh * 0.95) then
					local own = OWN[n.props.Name] or {}
					for _, sname in ipairs(PERSISTENT) do
						local r = shot.slots[sname]
						if r and not own[sname] and hit({ x = b.x, y = b.y, w = b.w, h = b.h }, r) then table.insert(problems, n.props.Name .. " over " .. sname) end
					end
				end
			end
		end
		eq(#problems, 0, tag .. ": inside the screen, touch-sized, text floor, clear of the HUD (" .. table.concat(problems, "; ") .. ")")
	end
end
ok(shotsSeen >= 52, "every feature surface checked at four viewports (" .. shotsSeen .. ")")
print("Part G (feature surfaces at 4 viewports): " .. (checks - partG) .. " checks over " .. shotsSeen .. " shots.")

------------------------------------------------------------------------------
-- H. Wiring.
------------------------------------------------------------------------------
local partH = checks
ok(has(fs.readFile("scripts/build.sh"), "verify-uipolish.luau"), "suite in build.sh")
ok(has(fs.readFile("build.ps1"), "'verify-uipolish.luau'"), "suite in build.ps1")
ok(has(fs.readFile("docs/DEPTH-CONTRACT.md"), "## 61. UI polish"), "contract §61")
for _, file in ipairs({ "tools/render-uipolish.luau", "tools/uipolish-shots.luau", "tools/draw-layout.py" }) do ok(fs.isFile(file), file .. " exists") end
ok(has(fs.readFile("default.project.json"), '"ScreenOrientation": "LandscapeSensor"'), "phones play in landscape (the portrait viewport checks menus and popups only)")
print("Part H (wiring): " .. (checks - partH) .. " checks.")

print("UI polish (§61) passed " .. checks .. " checks.")
print("SUITE-END verify-uipolish.luau")
