-- §59 Duel titles on nameplates and in the Colosseum ladder.
-- Part A: the pure rules (shared/DuelTitles.lua): spec / contrast, visibility,
--   layout (never over the Renown line, phone floors), clutter.
-- Part B: the saved setting (Data.PlayerSettings) and Menu › Settings.
-- Part C: titles.client.lua against mocked players, heads, townsfolk and signs.
-- Part D: Menu › Colosseum ladder rows.
-- Part E: packaging.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local roblox = require("@lune/roblox")

local checks = 0
local function ok(c, label)
	if not c then error("FAIL: " .. label, 2) end
	checks += 1
end
local function eq(a, b, label) ok(a == b, label .. " (got " .. tostring(a) .. ", want " .. tostring(b) .. ")") end
local function has(text, needle) return string.find(text, needle, 1, true) ~= nil end

local Data = luau.load(fs.readFile("shared/GameData.lua"))()
local DU = Data.Duel
local D = luau.load(fs.readFile("shared/DuelTitles.lua"))()
local NpcStyle = luau.load(fs.readFile("shared/NpcStyle.lua"))()

------------------------------------------------------------------------------
-- Part A: rules.
------------------------------------------------------------------------------
do
	eq(D.SETTING, DU.TITLE_SETTING, "one setting name in data and rules")
	for _, t in ipairs(DU.TIERS) do
		local s = D.spec(DU, t.title)
		ok(s ~= nil and s.id == t.id and s.banner == t.banner, t.id .. " title draws with its tier banner")
		ok(D.contrast(s.color, D.PLATE.field) >= 4.5, t.id .. " title reads >= 4.5:1 on the chip (" .. s.color .. ")")
		ok(has(D.richText(s), s.title) and has(D.richText(s), "#" .. s.color), t.id .. " ladder rich text")
	end
	for _, bad in ipairs({"", "Grand Poobah", 5, nil, "<b>x</b>"}) do eq(D.spec(DU, bad), nil, "no chip for " .. tostring(bad)) end
	eq(D.spec(nil, "Gilded Skyduelist"), nil, "no rules, no chip")
	ok(D.visible(true, false) and D.visible(true, nil), "your own title always shows")
	ok(D.visible(false, nil) and D.visible(false, true), "others' titles show by default")
	ok(not D.visible(false, false), "the setting hides others' titles")
	-- Layout: the chip's bottom sits above the Renown line's top at every distance.
	for _, phone in ipairs({false, true}) do
		local L = D.layout(phone)
		ok(L.textMin >= 12, "text floor >= 12 px (compact floor)")
		ok(L.minSize[2] >= 22, "chip at least 22 px tall")
		for k = 1, 240, 0.5 do
			local r = D.rects(k, phone)
			ok(r.chip.lo >= r.renown.hi - 1e-9, string.format("%s chip clear of the Renown line at %.1f px/stud", if phone then "phone" else "desktop", k))
			ok(r.chipH >= L.minSize[2] and r.chipH <= L.maxSize[2], "chip clamped")
		end
	end
	-- QC M2: the longest tier title fits on one line at the text floor in the
	-- chip's floor width (label = chip minus its inset), desktop and phone.
	local longest = ""
	for _, t in ipairs(DU.TIERS) do if D.textWidth(t.title, 12) > D.textWidth(longest, 12) then longest = t.title end end
	for _, phone in ipairs({false, true}) do
		local L = D.layout(phone)
		local need = D.textWidth(longest, L.textMin)
		ok(need <= L.minSize[1] - D.LABEL_INSET, string.format("%s: \"%s\" %.0f px fits the %d px label at %d px", if phone then "phone" else "desktop", longest, need, L.minSize[1] - D.LABEL_INSET, L.textMin))
	end
	ok(D.textWidth("Stormcrowned Champion", 12) > D.textWidth("Bronze Gladiator", 12) and D.textWidth("mmm", 10) > D.textWidth("iii", 10), "width table orders text sensibly")
	-- Phones see titles no farther than townsfolk plates; desktop no farther either.
	ok(D.layout(true).maxDistance <= NpcStyle.PLATE.phone.maxDistance and D.layout(false).maxDistance <= NpcStyle.PLATE.maxDistance, "title range <= townsfolk plate range")
	-- Clutter: near a townsfolk head or sign plaque the chip stands down.
	local head = roblox.Vector3.new(10, 5, 10)
	ok(D.cluttered(head, {roblox.Vector3.new(13, 6, 12)}), "beside an NPC head")
	ok(not D.cluttered(head, {roblox.Vector3.new(20, 5, 10)}), "10 studs away is clear")
	ok(not D.cluttered(head, {roblox.Vector3.new(11, 40, 10)}), "a plaque far overhead is clear")
	ok(not D.cluttered(nil, {head}) and not D.cluttered(head, {}), "no head / no blockers")
end

------------------------------------------------------------------------------
-- Part B: setting.
------------------------------------------------------------------------------
do
	local S = Data.PlayerSettings
	ok(S.byAttr[D.SETTING] and S.byAttr[D.SETTING].kind == "bool", "Others' duel titles is a saved bool setting")
	local attr, value = S.parse(D.SETTING .. "=false")
	ok(attr == D.SETTING and value == false, "the setting verb parses it")
	eq(S.sanitize({[D.SETTING] = "true"})[D.SETTING], true, "sanitised on load")
	local UH = require("./tools/ui-harness")
	local ui = UH.runAtlas(roblox.Vector2.new(1366, 768), {snapshot = UH.snapshot()})
	UH.press(UH.find(UH.find(ui.gui, "Sidebar"), "AtlasButton"))
	UH.press(UH.find(ui.scroll, "MenuSettings"))
	local card = UH.find(ui.scroll, "Setting" .. D.SETTING)
	ok(card ~= nil, "Menu › Settings shows the toggle")
	local before = #ui.sent
	UH.press(UH.find(ui.scroll, "Toggle" .. D.SETTING))
	eq(ui.player:GetAttribute(D.SETTING), false, "default on: the first tap turns others' titles off")
	local saved = false
	for i = before + 1, #ui.sent do if ui.sent[i][1] == "setting" and ui.sent[i][2] == D.SETTING .. "=false" then saved = true end end
	ok(saved, "saved through the setting verb")
end

------------------------------------------------------------------------------
-- Part C: titles.client.lua.
------------------------------------------------------------------------------
local UH = require("./tools/ui-harness")
local new = UH.new
local function signal()
	local list = {}
	return {Connect = function(_, f)
		local c = {Connected = true}
		function c.Disconnect(self) self.Connected = false end
		table.insert(list, {f, c})
		return c
	end, Fire = function(_, ...) for _, e in list do if e[2].Connected then e[1](...) end end end}
end
local function runClient(opts)
	local me = new("Player", {Name = "Voyager", UserId = 1})
	local roster = {me}
	local players = {LocalPlayer = me, PlayerAdded = signal(), PlayerRemoving = signal()}
	function players.GetPlayers() return roster end
	local wsp = new("Workspace")
	wsp.DescendantAdded, wsp.DescendantRemoving = signal(), signal()
	local folk = new("Folder", {Name = "Townsfolk"})
	folk.Parent = wsp
	local npc = new("Model", {Name = "Pell"})
	npc.Parent = folk
	new("Part", {Name = "Head", Position = roblox.Vector3.new(100, 5, 100)}).Parent = npc
	local signPart = new("Part", {Name = "Sign anchor", Position = roblox.Vector3.new(-50, 3, 0)})
	signPart.Parent = wsp
	new("BillboardGui", {Name = "SignBillboard", StudsOffsetWorldSpace = roblox.Vector3.new(0, 4, 0)}).Parent = signPart
	local replicated = {WaitForChild = function(_, n) return n end, FindFirstChild = function() return nil end}
	local services = {Players = players, ReplicatedStorage = replicated, UserInputService = {TouchEnabled = opts.phone == true, KeyboardEnabled = opts.phone ~= true}}
	local spawned = {}
	local env = {
		game = {GetService = function(_, name) return assert(services[name], name) end},
		workspace = wsp, Enum = roblox.Enum, UDim = roblox.UDim, UDim2 = roblox.UDim2, Vector2 = roblox.Vector2, Vector3 = roblox.Vector3,
		CFrame = roblox.CFrame, Color3 = roblox.Color3, ColorSequence = roblox.ColorSequence, NumberSequence = roblox.NumberSequence,
		NumberSequenceKeypoint = roblox.NumberSequenceKeypoint, Font = {new = function(family, weight) return {Family = family, Weight = weight} end},
		Instance = {new = function(class) return new(class) end},
		task = {spawn = function(f, ...) local co = coroutine.create(f); assert(coroutine.resume(co, ...)); table.insert(spawned, co) end,
			wait = function() return coroutine.yield() end, delay = function() end, defer = function(f, ...) f(...) end},
		print = function() end, warn = function() end,
	}
	local theme = UH.loadTheme(env)
	env.require = function(name)
		if name == "AetherData" then return Data elseif name == "AetherUiTheme" then return theme elseif name == "AetherDuelTitles" then return D end
		error("unexpected require " .. tostring(name))
	end
	local function character(p, at)
		local model = new("Model", {Name = p.Name})
		new("Part", {Name = "Head", Position = at}).Parent = model
		p.Character = model
		return model
	end
	character(me, roblox.Vector3.new(0, 5, 0))
	me:SetAttribute("DuelTitle", opts.myTitle)
	luau.load(fs.readFile("titles.client.lua"), {debugName = "titles.client.lua", environment = env, injectGlobals = true})()
	local S = me:FindFirstChild("IsleDuelTitlesApi").OnInvoke()
	local function join(name, uid, title, at)
		local p = new("Player", {Name = name, UserId = uid})
		character(p, at or roblox.Vector3.new(20, 5, 0))
		p:SetAttribute("DuelTitle", title)
		table.insert(roster, p)
		players.PlayerAdded:Fire(p)
		return p
	end
	local function leave(p)
		table.remove(roster, table.find(roster, p))
		players.PlayerRemoving:Fire(p)
	end
	return {S = S, me = me, join = join, leave = leave, character = character, npc = npc, wsp = wsp, spawned = spawned}
end
do
	local c = runClient({myTitle = "Gilded Skyduelist"})
	local S = c.S
	ok(S ~= nil and S.phone == false, "titles client loaded (desktop)")
	local mine = S.plates[c.me]
	ok(mine ~= nil, "my own title draws")
	local gui = mine.gui
	ok(gui.Name == D.PLATE.name and gui.Parent == c.me.Character:FindFirstChild("Head") and gui.Adornee == gui.Parent, "billboard on the head")
	local L = D.layout(false)
	ok(math.abs(gui.StudsOffset.Y - L.lift) < 1e-5 and gui.SizeOffset.Y == 0.5 and gui.AlwaysOnTop == false and gui.MaxDistance == L.maxDistance and gui.LightInfluence == 0,
		"lift above the Renown line, bottom-anchored, depth-tested, ranged")
	ok(math.abs(gui.Size.X.Scale - L.studs[1]) < 1e-5 and gui.Size.X.Offset == L.minSize[1] and math.abs(gui.Size.Y.Scale - L.studs[2]) < 1e-5 and gui.Size.Y.Offset == L.minSize[2], "studs + pixel-floor size")
	local spec = D.spec(DU, "Gilded Skyduelist")
	eq(mine.label.Text, "Gilded Skyduelist", "title text")
	ok(mine.label.TextColor3 == roblox.Color3.fromHex(spec.color) and mine.rim.Color == roblox.Color3.fromHex(spec.banner) and mine.crest.BackgroundColor3 == roblox.Color3.fromHex(spec.banner), "banner colours")
	local clamp = mine.chip:FindFirstChild("PixelClamp")
	ok(clamp and clamp.MinSize.Y == L.minSize[2] and clamp.MaxSize.Y == L.maxSize[2], "pixel clamp")
	local sizeC = mine.label:FindFirstChildOfClass("UITextSizeConstraint")
	ok(sizeC and sizeC.MinTextSize == L.textMin, "text floor")
	-- QC M1: the title face is Builder Sans by its family path, bold.
	ok(mine.label.FontFace.Family == "rbxasset://fonts/families/BuilderSans.json" and mine.label.FontFace.Weight == roblox.Enum.FontWeight.Bold, "Builder Sans Bold by family path")
	ok(mine.label.Size.X.Scale == 1 and mine.label.Size.X.Offset == -D.LABEL_INSET, "label inset")
	ok(gui.Enabled ~= false, "shown in the open")
	-- Another player with a title, one without, one with a bogus title.
	local ann = c.join("Ann", 9, "Stormcrowned Champion")
	local bo = c.join("Bo", 10, "")
	local cy = c.join("Cy", 11, "Emperor of Everything")
	ok(S.plates[ann] ~= nil and S.plates[ann].label.Text == "Stormcrowned Champion", "another player's title draws")
	ok(S.plates[bo] == nil and S.plates[cy] == nil, "no chip without a known title")
	-- Wearing / hiding a title follows the attribute.
	bo:SetAttribute("DuelTitle", "Bronze Gladiator")
	ok(S.plates[bo] ~= nil and S.plates[bo].label.Text == "Bronze Gladiator", "a new title appears")
	bo:SetAttribute("DuelTitle", "")
	eq(S.plates[bo], nil, "hiding the title removes the chip")
	-- The setting hides everyone else's, never mine.
	c.me:SetAttribute(D.SETTING, false)
	ok(S.plates[ann] == nil and S.plates[c.me] ~= nil, "setting off: others hidden, mine stays")
	c.me:SetAttribute(D.SETTING, true)
	ok(S.plates[ann] ~= nil, "setting on: others back")
	-- Respawn: the chip moves to the new head.
	local oldGui = S.plates[ann].gui
	local model = c.character(ann, roblox.Vector3.new(30, 5, 0))
	ann.CharacterAdded:Fire(model)
	ok(S.plates[ann].gui ~= oldGui and S.plates[ann].gui.Parent == model:FindFirstChild("Head"), "re-drawn on the new head")
	-- Clutter: standing at a townsfolk plate or a sign plaque stands the chip down.
	c.npc:FindFirstChild("Head").Position = roblox.Vector3.new(32, 6, 1)
	S.declutter()
	eq(S.plates[ann].gui.Enabled, false, "beside a townsfolk head the title stands down")
	c.npc:FindFirstChild("Head").Position = roblox.Vector3.new(100, 5, 100)
	S.declutter()
	eq(S.plates[ann].gui.Enabled, true, "back in the open it shows")
	model:FindFirstChild("Head").Position = roblox.Vector3.new(-50, 5, 2)
	S.declutter()
	eq(S.plates[ann].gui.Enabled, false, "under a sign plaque the title stands down")
	local loops = 0
	for _, co in c.spawned do if coroutine.status(co) == "suspended" then loops += 1 end end
	eq(loops, 1, "one declutter loop (yielding)")
	-- Leaving drops the chip and the connections.
	local conns = S.watches[ann]
	c.leave(ann)
	ok(S.plates[ann] == nil and S.watches[ann] == nil, "leaving drops the chip")
	for _, cn in conns do ok(not cn.Connected, "connection closed") end
end
do
	local c = runClient({phone = true, myTitle = "Silverwing Duelist"})
	local L = D.layout(true)
	local gui = c.S.plates[c.me].gui
	ok(c.S.phone == true and gui.MaxDistance == L.maxDistance and gui.Size.Y.Offset == L.minSize[2], "phone layout: nearer range, phone floor")
	ok(c.S.plates[c.me].label:FindFirstChildOfClass("UITextSizeConstraint").MinTextSize >= 12, "phone text >= 12 px")
end

------------------------------------------------------------------------------
-- Part D: the ladder.
------------------------------------------------------------------------------
do
	local snap = UH.snapshot()
	snap.duel = {opted = true, season = 2, seasonEndsIn = 86400 * 10, rating = 1650, games = 12, wins = 9, losses = 3, draws = 0, peak = 1660, provisional = false,
		tier = "Gilded", rewards = {{s = 1, tier = "Gilded"}}, title = "Gilded", recent = {}, eligible = true, incoming = {}, outgoing = {}, live = {},
		board = {season = 2, age = 5, rows = {{rank = 1, uid = 9, rating = 1820}, {rank = 2, uid = 1, rating = 1650}, {rank = 3, uid = 77, rating = 1500}}}}
	local ui = UH.runAtlas(roblox.Vector2.new(1366, 768), {snapshot = snap})
	local ann = new("Player", {Name = "Ann", UserId = 9})
	ann:SetAttribute("DuelTitle", "Stormcrowned Champion")
	ui.player:SetAttribute("DuelTitle", "Gilded Skyduelist")
	function ui.players.GetPlayerByUserId(_, uid) return if uid == 9 then ann elseif uid == 1 then ui.player else nil end
	local function boardText()
		local card = UH.find(ui.scroll, "DuelBoard")
		local out = {}
		for _, o in ipairs(card:GetDescendants()) do if o:IsA("TextLabel") then table.insert(out, o.Text) end end
		return table.concat(out, " | ")
	end
	UH.press(UH.find(UH.find(ui.gui, "Sidebar"), "AtlasButton"))
	UH.press(UH.find(ui.scroll, "MenuColosseum"))
	local text = boardText()
	ok(has(text, "Stormcrowned Champion") and has(text, "#" .. D.spec(DU, "Stormcrowned Champion").color), "an in-server player's title on the ladder")
	ok(has(text, "Gilded Skyduelist"), "my own title on the ladder")
	local _, swords = string.gsub(text, "⚔ ", "")
	eq(swords, 2, "only the two in-server rows carry a title (offline rows draw without one)")
	ui.player:SetAttribute(D.SETTING, false)
	UH.press(UH.find(UH.find(ui.gui, "Sidebar"), "AtlasButton"))
	UH.press(UH.find(UH.find(ui.gui, "Sidebar"), "AtlasButton"))
	UH.press(UH.find(ui.scroll, "MenuColosseum"))
	text = boardText()
	ok(not has(text, "Stormcrowned Champion") and has(text, "Gilded Skyduelist"), "setting off: others' ladder titles hidden, mine kept")
	ok(#ui.warnings == 0, "no warnings: " .. table.concat(ui.warnings, " ; "))
end

------------------------------------------------------------------------------
-- Part E: packaging.
------------------------------------------------------------------------------
do
	local project = fs.readFile("default.project.json")
	ok(has(project, '"AetherDuelTitles": { "$path": "shared/DuelTitles.lua" }') and has(project, '"IsleDuelTitles": { "$path": "titles.client.lua" }'), "project registers the rules and the client")
	local verify = fs.readFile("verify.luau")
	ok(has(verify, 'IsleDuelTitles = "titles.client.lua"') and has(verify, 'AetherDuelTitles = "shared/DuelTitles.lua"'), "verify.luau binds both")
	for _, file in ipairs({"scripts/build.sh", "build.ps1"}) do ok(has(fs.readFile(file), "verify-titles.luau"), file .. " runs this suite") end
	local client = fs.readFile("titles.client.lua")
	ok(string.sub(client, 1, 9) == "--!strict" and #luau.compile(client) > 0, "titles client is --!strict and compiles")
	ok(not has(client, "AlwaysOnTop = true"), "never drawn over townsfolk plates and signs")
	ok(has(fs.readFile("ui.client.lua"), 'attr="IsleSettingDuelTitles"'), "Settings card")
end

print("verify-titles: " .. checks .. " checks passed")
print("SUITE-END verify-titles.luau")
