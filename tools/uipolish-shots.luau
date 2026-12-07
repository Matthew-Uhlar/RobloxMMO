-- §61 UI preview shots (library for tools/render-uipolish.luau and
-- verify-uipolish.luau): every atlas page, the §61 HUD slots and every
-- feature popup / HUD panel, laid out headlessly at the four review viewports
-- (1920×1080, 1366×768, 844×390 phone landscape, 390×844 portrait) and drawn as
-- layout boxes by tools/draw-layout.py (one PNG per shot, plus findings:
-- overflow past the screen, touch targets under 44 px on touch viewports, text
-- under the floor, panels over the HUD slots they must keep clear).
--
-- R.shots(size, filter) -> {{id, kind, guis, slots, touch}}; R.slots(theme, size).
local fs = require("@lune/fs")
local roblox = require("@lune/roblox")
local H = require("./ui-harness")
local V2 = roblox.Vector2

local R = {}
R.VIEWPORTS = { { 1920, 1080, "desktop-1080" }, { 1366, 768, "desktop-768" }, { 844, 390, "phone-landscape" }, { 390, 844, "phone-portrait" } }
R.TABS = { "Menu", "Journal", "Hero", "Satchel", "Workshop", "Hunt", "Ledger" }
R.SKIP = { ["Hunt-Bosses"] = true } -- another team's page (rendered by them)

local function isTouch(size) return size.Y < 520 or size.X < 600 end
R.isTouch = isTouch

local function screenTree(playerGui, only)
	local guis = {}
	for _, child in ipairs(playerGui:GetChildren()) do
		if child.ClassName == "ScreenGui" and (only == nil or only[child.Name]) then table.insert(guis, H.dump(child)) end
	end
	table.sort(guis, function(a, b) return (a.props.DisplayOrder or 0) < (b.props.DisplayOrder or 0) end)
	return guis
end
local function sectionsOf(ui, tab)
	H.press(ui.tabs:FindFirstChild(tab .. "Button"))
	local bar = H.find(ui.scroll, "Sections")
	local out = {}
	if not bar then return out end
	for _, child in ipairs(bar:GetDescendants()) do
		if child.ClassName == "TextButton" and child.Name:sub(1, 7) == "Section" then table.insert(out, child.Name:sub(8)) end
	end
	return out
end
-- The Theme.hudLayout slots as plain rects (for the boxes and the overlap checks).
function R.slots(theme, size, opts)
	local L = theme.hudLayout(size.X, size.Y, opts or { touch = isTouch(size) })
	local out = {}
	for _, name in ipairs({ "map", "mapBlock", "orbs", "sidebar", "hotbar", "band", "action", "heartChip", "pouchChip", "shipHud", "coach", "coachChip",
		"featureHud", "setChip", "duelHud", "toastStack", "xpDrops", "xpToast", "pickupFeed", "levelBanner", "chatTabs", "chat", "actionLabel",
		"attackButton", "spellBar", "prayerBar", "targetPanel", "eventBanner", "wayToast" }) do
		local r = L[name]
		if type(r) == "table" then
			local w = r.w or r.size
			local h = r.h or r.size
			if type(w) == "number" and type(h) == "number" and w > 0 and h > 0 then out[name] = { x = r.x, y = r.y, w = w, h = h } end
		end
	end
	return out, L
end

------------------------------------------------------------------------------
-- Sample states for the feature scripts.
------------------------------------------------------------------------------
local function snapBase()
	local snap = H.snapshot()
	snap.items = snap.items or {}
	return snap
end
R.samples = {}
function R.samples.trade(stage)
	local items = { SunsteelSword = 1, Copperstone = 120, OakLog = 64, GlowfinBroth = 6 }
	local mine, theirs = {}, {}
	for _, id in ipairs({ "SunsteelSword", "Copperstone", "OakLog" }) do
		if H.Data.Items[id] then table.insert(mine, { id = id, n = if id == "SunsteelSword" then 1 else 32 }) end
	end
	for id, def in pairs(H.Data.Items) do
		if #theirs < 5 and (def.rarity == "Legendary" or def.rarity == "Epic" or def.rarity == "Rare") then table.insert(theirs, { id = id, n = 1 }) end
	end
	return { items = items, trade = { session = { stage = stage or "offer", rev = 3, partner = { name = "Wren", uid = 2 },
		mine = { items = mine, coins = 2500, value = 18000, rows = {} }, theirs = { items = theirs, coins = 0, value = 21000, rows = {} },
		ready = { me = false, them = true }, confirmed = { me = false, them = false }, readyIn = 0, confirmIn = 0, lopsided = false } } }
end
function R.samples.duel(kind)
	if kind == "rules" then
		return { duel = { setup = { rev = 2, partner = { name = "Wren" }, rules = { style = "melee", prayer = true, food = false, normalized = true, ranked = true },
			accepted = { them = true }, readyIn = 0, rankedAllowed = true, text = "Melee only · no food · normalized gear" } } }
	elseif kind == "challenge" then
		return { duel = { incoming = { { uid = 2, name = "Wren", expiresIn = 20 }, { uid = 3, name = "Ash", expiresIn = 25 } } } }
	end
	return { duel = { fight = { partner = { name = "Wren" }, foeHp = 640, foeMax = 1000, hp = 820, max = 1000, liveIn = 0, endsIn = 140, ranked = true } } }
end

------------------------------------------------------------------------------
-- Shots for one viewport: {id, guis, slots, touch, kind}.
------------------------------------------------------------------------------
function R.shots(size, filter)
	local shots = {}
	local touch = isTouch(size)
	local function wanted(id) return filter == nil or string.find(string.lower(id), string.lower(filter), 1, true) ~= nil end
	local theme = H.loadTheme({ Enum = roblox.Enum, UDim = roblox.UDim, UDim2 = roblox.UDim2, Vector2 = roblox.Vector2, Color3 = roblox.Color3,
		ColorSequence = roblox.ColorSequence, NumberSequence = roblox.NumberSequence, NumberSequenceKeypoint = roblox.NumberSequenceKeypoint,
		Instance = { new = function(c) return H.new(c) end }, typeof = typeof })
	local slots = R.slots(theme, size)
	-- Atlas pages.
	local ui = H.runAtlas(size, { coop = H.coopSample(), touch = touch })
	H.press(H.find(ui.gui, "AtlasButton"))
	for _, tab in ipairs(R.TABS) do
		for _, section in ipairs(sectionsOf(ui, tab)) do
			local id = tab .. "-" .. section
			if wanted(id) and not R.SKIP[id] then
				H.press(ui.tabs:FindFirstChild(tab .. "Button"))
				local b = H.find(ui.scroll, "Section" .. section)
				if b then H.press(b) end
				table.insert(shots, { id = id, kind = "page", guis = screenTree(ui.playerGui, { AetherAtlas = true }), touch = touch })
			end
		end
	end
	-- §61 HUD slots, labelled. §65: one shot per HUD context (Theme.HUD_CONTEXTS),
	-- each with the slots visible in it (the ship HUD, the duel HUD and the
	-- feature card with its set chip never show together).
	local CONTEXT_OF = { shipHud = "ship", duelHud = "duel", featureHud = "feature", setChip = "feature" }
	for _, context in ipairs({ "none", "ship", "duel", "feature" }) do
		local id = if context == "none" then "HUD-Slots" else "HUD-Slots-" .. string.upper(string.sub(context, 1, 1)) .. string.sub(context, 2)
		if wanted(id) then
			-- The fullest bars: six spell slots and the prayer quick bar, a boss on the panel.
			local all = R.slots(theme, size, { touch = touch, context = context, spellSlots = 6, prayer = true, boss = true })
			local visible = {}
			for name, rect in pairs(all) do
				if CONTEXT_OF[name] == nil or CONTEXT_OF[name] == context then visible[name] = rect end
			end
			table.insert(shots, { id = id, kind = "slots", guis = {}, slots = visible, touch = touch })
		end
	end
	-- Feature HUD panels and popups, each in its own scene over the slots.
	local function scene(id, path, guiName, setup, opts)
		if not wanted(id) then return end
		local host = H.runAtlas(size, { touch = touch })
		local hooks = {}
		local globals = {}
		if opts and opts.hook then globals[opts.hook] = function(...) hooks.args = table.pack(...) end end
		local r = H.runClient(path, size, host.player, host.replicated, { touch = touch, gui = guiName, globals = globals })
		if not r.ok then error(id .. ": " .. tostring(r.problem)) end
		setup(host, r, hooks)
		table.insert(shots, { id = id, kind = opts and opts.kind or "popup", guis = screenTree(host.playerGui, { [guiName] = true }), slots = slots, touch = touch })
	end
	local function snapshot(host, value) host.replicated:FindFirstChild("IsleSnapshotLocal"):Fire(value) end
	-- The Hollow Crypts: HUD in a chamber fight, the tunnel, the seal, the chest, the leave dialog.
	local cryptHook = { hook = "__CryptClientHarness", kind = "hud" }
	local function crypt(host, r, hooks, here)
		local View, UI = hooks.args[1], hooks.args[2]
		UI.S.crypts = { run = { credited = { "Ossric", "Veyl" }, count = 2, rolls = 3, elapsed = 312 }, here = here }
		UI.S.equipment = { helmet = "OssricHelm", chest = "OssricHauberk", legs = "OssricGreaves", weapon = "OssricGreatblade" }
		View.draw()
		return View, UI
	end
	scene("HUD-CryptFight", "crypts.client.lua", "IsleCrypts", function(host, r, hooks)
		crypt(host, r, hooks, { kind = "chamber", state = "live", warden = "Maul", hp = 21000, maxHp = 36000, phase = "Bone Brood", style = "melee" })
	end, cryptHook)
	scene("HUD-CryptTunnel", "crypts.client.lua", "IsleCrypts", function(host, r, hooks)
		local _, UI = crypt(host, r, hooks, { kind = "tunnel", state = "tunnel", warden = "Maul", cell = 7, grid = 5, doors = { N = "open", E = "sealed", S = "wall", W = "open" } })
		UI.puzzle.Visible = false
	end, cryptHook)
	scene("Popup-CryptSeal", "crypts.client.lua", "IsleCrypts", function(host, r, hooks)
		crypt(host, r, hooks, { kind = "tunnel", state = "tunnel", warden = "Maul", cell = 7, grid = 5, doors = { N = "open", E = "sealed" },
			puzzle = { dir = "E", prompt = "Two of these runes were bound in storm and tide. Which one was bound in stone?", options = { "Gale Rune", "Tide Rune", "Stone Rune" } } })
	end, { hook = "__CryptClientHarness" })
	scene("Popup-CryptChest", "crypts.client.lua", "IsleCrypts", function(host, r, hooks)
		local View = crypt(host, r, hooks, nil)
		View.showReward({ items = { VoidRune = 120, OssricHelm = 1, Gravedust = 14, SoulRune = 80, GlowfinBroth = 3 }, unique = "OssricHelm", rolls = 6, credited = 6, damage = 280000, seconds = 700 })
	end, { hook = "__CryptClientHarness" })
	scene("Popup-LeaveCrypt", "crypts.client.lua", "IsleCrypts", function(host, r, hooks)
		crypt(host, r, hooks, { kind = "chamber", state = "live", warden = "Maul", hp = 21000, maxHp = 36000 })
		H.press(H.find(r.gui, "LeaveCrypt"))
	end, cryptHook)
	-- Sky Colosseum.
	scene("HUD-Duel", "duel.client.lua", "IsleDuel", function(host) snapshot(host, R.samples.duel("fight")) end, { kind = "hud" })
	scene("Popup-DuelRules", "duel.client.lua", "IsleDuel", function(host) snapshot(host, R.samples.duel("rules")) end)
	scene("Popup-DuelChallenge", "duel.client.lua", "IsleDuel", function(host) snapshot(host, R.samples.duel("challenge")) end)
	-- Direct trade.
	scene("Popup-TradeOffer", "trade.client.lua", "IsleTrade", function(host) snapshot(host, R.samples.trade("offer")) end)
	scene("Popup-TradeConfirm", "trade.client.lua", "IsleTrade", function(host) snapshot(host, R.samples.trade("confirm")) end)
	-- The Sundered Sky encounter strip.
	scene("HUD-StoryStrip", "story.client.lua", "IsleStoryHud", function(host)
		local boss
		for id in pairs(H.Data.Story.Bosses) do boss = boss or id end
		snapshot(host, { story = { fight = { boss = boss, state = "warmup", riseIn = 6 }, cut = { seq = 0 } } })
	end, { kind = "hud" })
	-- Runebinding: the waygate picker.
	scene("Popup-Waygate", "runes.client.lua", "IsleRunes", function(host)
		snapshot(host, { runebinding = { level = 44, carried = 18, pouchHeld = 6 } })
		host.player:SetAttribute("RuneWaygate", 1)
	end)
	-- Undertide Vaults raid HUD.
	scene("HUD-Raid", "raid.client.lua", "IsleRaid", function(host)
		host.player:SetAttribute("RaidRun", "R:1")
		host.player:SetAttribute("RaidHud", "run=R:1;room=5/5;kind=boss;name=Drowned Throne;state=active;cm=1;t=420;team=40000;me=12000;deaths=1;food=3;potion=2;foodName=Glowfin Broth;potionName=Reedroot Tonic;par=819;hp=200000/600000;phase=2/3;pname=Undertow;style=ranged;next=magic;sin=2;weak=ranged;enrage=60;ends=180;ward=0;seal=2;adds=3")
	end, { kind = "hud" })
	-- §61 kit: the confirm dialog and a toast stack on their own.
	if wanted("Popup-Kit") then
		local host = H.runAtlas(size, { touch = touch })
		local r = H.runClient("crypts.client.lua", size, host.player, host.replicated, { touch = touch, gui = "IsleCrypts", globals = { __CryptClientHarness = function() end } })
		assert(r.ok, "Popup-Kit: " .. tostring(r.problem)) -- QC L2
		local T = r.theme
		local gui = r.gui
		T.toast(gui, "Ossric the Ashen is laid to rest.", { head = "WARDEN DEFEATED", tone = "mint" })
		T.toast(gui, "+120 Void Runes", { tone = "aether" })
		local shell = T.shell(gui, { name = "KitShell", title = "SKYFORGE KIT", tabs = { "Cards", "Stats", "Empty" }, touch = touch, size = roblox.UDim2.fromOffset(math.min(460, size.X - 16), 340) })
		local card = T.card(shell.content, { title = "Barrow Chest", subtitle = "Six Wardens laid to rest", icon = H.Data.Items.OssricHelm, size = roblox.UDim2.new(1, 0, 0, 72), order = 1 })
		local _ = card
		T.statRow(shell.content, "Damage dealt", "280,000", { order = 2, zebra = true })
		T.statRow(shell.content, "Rolls", "6", { order = 3 })
		local bar = T.progress(shell.content, { name = "Progress", height = 14 })
		bar.LayoutOrder = 4
		T.setProgress(bar, 0.64, "64%")
		T.emptyState(shell.content, { order = 5, title = "No trades yet.", hint = "Your last 50 trades appear here." })
		shell.open()
		table.insert(shots, { id = "Popup-Kit", kind = "popup", guis = screenTree(host.playerGui, { IsleCrypts = true }), slots = slots, touch = touch })
	end
	return shots
end

return R
