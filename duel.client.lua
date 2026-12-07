--!strict
-- Sky Colosseum, client (StarterPlayerScripts.IsleDuel; docs/DEPTH-CONTRACT.md §58).
-- Input and drawing only: the server's Sky Colosseum block decides everything
-- and these panels only draw snapshot.duel and the fighters' replicated
-- attributes (DuelHp / DuelMaxHp / DuelFoeHp / DuelFoeMaxHp / DuelLive).
--   * Ask: "/duel <name>" in chat (TextChatService command) or right-click a
--     player (long-press on touch) for a "Duel <name>" button.
--   * Challenge card: Accept / Decline and the time left ("no stakes").
--   * Rules picker (both players see the same screen): style (any / melee only
--     / magic only), prayer, food, normalized gear and ranked toggles; any
--     change resets both accepts and Accept waits DU.ACCEPT_DELAY and names the
--     revision it saw.
--   * Duel HUD: both health bars, the countdown / fight timer, the rules and a
--     Forfeit button with a confirming second tap.
--   * Spectator strip: both fighters' bars and Leave.
-- Every verb goes through the atlas relay (IsleActionLocal) and is validated
-- server-side; the ladder page is Menu › Colosseum, the toggle Menu › Settings.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Input = game:GetService("UserInputService")
local player = Players.LocalPlayer

local Data = require(ReplicatedStorage:WaitForChild("AetherData"))
local T = require(ReplicatedStorage:WaitForChild("AetherUiTheme"))
local DU = Data.Duel
local make = T.make

local function channel(name)
	local existing = ReplicatedStorage:FindFirstChild(name)
	if existing then return existing end
	local created = Instance.new("BindableEvent")
	created.Name = name
	created.Parent = ReplicatedStorage
	return created
end
local actions, snapshots, toasts = channel("IsleActionLocal"), channel("IsleSnapshotLocal"), channel("IsleToastLocal")
local function send(verb, item) actions:Fire(verb, item) end
local function toast(text) pcall(function() toasts:Fire(text) end) end
local function tbl(v) return if type(v) == "table" then v else {} end
local function num(v, d) return if type(v) == "number" and v == v then v else d end

local S: any = {duel = nil, at = os.clock(), forfeitAt = 0}

local gui = T.gui(player:WaitForChild("PlayerGui"), "IsleDuel", "popup") -- §61: shared ScreenGui defaults (DisplayOrder 12)
local function touchLayout(): boolean return Input.TouchEnabled and not Input.KeyboardEnabled end
local function remaining(seconds) return math.max(0, math.ceil(num(seconds, 0) - (os.clock() - S.at))) end

------------------------------------------------------------------------------
-- Challenge card (§61: fitted to the screen, 44 px answers).
------------------------------------------------------------------------------
local card, cardBody = T.frame(gui, {name = "DuelChallenge", title = "DUEL CHALLENGE", size = UDim2.fromOffset(340, 128),
	anchor = Vector2.new(0.5, 0), position = UDim2.new(0.5, 0, 0, 184), visible = false})
T.fit(card)
local cardText = T.label(cardBody, {Name = "Text", Position = UDim2.fromOffset(T.space.l, T.space.xs), Size = UDim2.new(1, -2 * T.space.l, 0, 36), TextWrapped = true, Text = "",
	Font = T.font.label, TextTruncate = Enum.TextTruncate.None})
local cardAccept = T.button(cardBody, "Accept", {name = "AcceptDuel", tone = "primary", position = UDim2.fromOffset(T.space.l, 44), size = UDim2.fromOffset(146, 44)})
local cardDecline = T.button(cardBody, "Decline", {name = "DeclineDuel", tone = "danger", position = UDim2.fromOffset(T.space.l + 146 + T.space.s, 44), size = UDim2.fromOffset(146, 44)})
local cardFrom = nil
cardAccept.Activated:Connect(function() if cardFrom then send("duelAccept", tostring(cardFrom)) end end)
cardDecline.Activated:Connect(function() if cardFrom then send("duelDecline", tostring(cardFrom)) end end)

------------------------------------------------------------------------------
-- Rules picker: five rule rows of option buttons; on touch the rows sit in two
-- columns of 44 px buttons so the whole screen fits a phone without shrinking.
------------------------------------------------------------------------------
local rules, rulesBody = T.frame(gui, {name = "DuelRules", title = "DUEL RULES", size = UDim2.fromOffset(460, 372),
	anchor = Vector2.new(0.5, 0.5), position = UDim2.fromScale(0.5, 0.5), visible = false})
T.fit(rules, {w = 460, h = 372})
local rulesCancel = T.button(rules, "Cancel", {name = "CancelDuel", tone = "danger", anchor = Vector2.new(1, 0), position = UDim2.new(1, -6, 0, 3), size = UDim2.fromOffset(80, 24),
	textSize = T.text.small})
rulesCancel.Activated:Connect(function() send("duelCancel", nil) end)
local noStakes = T.label(rulesBody, {Name = "NoStakes", Position = UDim2.fromOffset(T.space.l, T.space.xs), Size = UDim2.new(1, -2 * T.space.l, 0, 20), TextColor3 = T.color.mint,
	Text = "No stakes: nothing is ever won or lost but ladder points."})
local ROWS = {
	{key = "style", title = "Style", options = {{"any", "Any"}, {"melee", "Melee only"}, {"magic", "Magic only"}}},
	{key = "prayer", title = "Prayer", options = {{"1", "On"}, {"0", "Off"}}},
	{key = "food", title = "Food", options = {{"1", "On"}, {"0", "Off"}}},
	{key = "normalized", title = "Gear", options = {{"0", "Own gear"}, {"1", "Normalized"}}},
	{key = "ranked", title = "Ladder", options = {{"1", "Ranked"}, {"0", "Friendly"}}},
}
local ruleButtons, ruleTitles = {}, {}
for _, row in ipairs(ROWS) do
	ruleTitles[row.key] = T.label(rulesBody, {Name = "Rule" .. row.key, Size = UDim2.fromOffset(70, 22), Text = row.title, TextColor3 = T.color.dim, Font = T.font.label})
	ruleButtons[row.key] = {}
	for _, opt in ipairs(row.options) do
		local b = T.button(rulesBody, opt[2], {name = "Rule_" .. row.key .. "_" .. opt[1], tone = "ghost", textSize = T.text.label})
		b.Activated:Connect(function() send("duelRule", row.key .. "=" .. opt[1]) end)
		ruleButtons[row.key][opt[1]] = b
	end
end
local rulesStatus = T.label(rulesBody, {Name = "Status", Size = UDim2.new(1, -2 * T.space.l, 0, 36), TextWrapped = true, Text = "", TextColor3 = T.color.dim,
	TextTruncate = Enum.TextTruncate.None})
local rulesAccept = T.button(rulesBody, "Accept rules", {name = "AcceptRules", tone = "primary", anchor = Vector2.new(0.5, 0), size = UDim2.fromOffset(220, 44)})
rulesAccept.Activated:Connect(function()
	local setup = S.duel and S.duel.setup
	if setup then send("duelReady", tostring(setup.rev)) end
end)
-- Lays the rules screen out for the current input (one column on desktop, two on touch).
local function layoutRules()
	local touch = touchLayout()
	local vw = T.screen(gui).X
	-- Touch: two columns of 44 px rows on a wide phone, one column on a narrow one.
	local twoCols = touch and vw >= 796
	local w = if twoCols then 780 elseif touch then math.min(460, vw - 16) else 460
	local h = if twoCols then 330 elseif touch then 420 else 372
	rules.Size = UDim2.fromOffset(w, h)
	T.fit(rules, {w = w, h = h})
	local rowH, btnH = if touch then 52 else 40, if touch then 44 else 32
	local btnW = if twoCols then math.floor((math.floor((w - 2 * T.space.l) / 2) - 76 - 3 * T.space.s) / 3) elseif touch then math.min(104, math.floor((w - 2 * T.space.l - 76 - 2 * T.space.s) / 3)) else 104
	local colW = if twoCols then math.floor((w - 2 * T.space.l) / 2) else w - 2 * T.space.l
	local top = 30
	for r, row in ipairs(ROWS) do
		local col = if twoCols and r > 3 then 1 else 0
		local slot = if twoCols and r > 3 then r - 4 else r - 1
		local x, y = T.space.l + col * colW, top + slot * rowH
		ruleTitles[row.key].Position = UDim2.fromOffset(x, y + math.floor((btnH - 22) / 2))
		for o, opt in ipairs(row.options) do
			local b = ruleButtons[row.key][opt[1]]
			b.Position, b.Size = UDim2.fromOffset(x + 76 + (o - 1) * (btnW + T.space.s), y), UDim2.fromOffset(btnW, btnH)
		end
	end
	local rowsEnd = top + (if twoCols then 3 else #ROWS) * rowH
	rulesStatus.Position = UDim2.fromOffset(T.space.l, rowsEnd)
	if touch then
		-- Touch: Cancel joins Accept in a 44 px bottom row (the title band is too short for a touch target).
		rulesCancel.Parent = rulesBody
		rulesCancel.AnchorPoint, rulesCancel.Position, rulesCancel.Size = Vector2.zero, UDim2.fromOffset(T.space.l, rowsEnd + 40), UDim2.fromOffset(140, 44)
		rulesAccept.AnchorPoint, rulesAccept.Position = Vector2.new(1, 0), UDim2.new(1, -T.space.l, 0, rowsEnd + 40)
		rulesAccept.Size = UDim2.fromOffset(math.min(220, w - 2 * T.space.l - 140 - T.space.s), 44)
	else
		rulesCancel.Parent = rules
		rulesCancel.AnchorPoint, rulesCancel.Position, rulesCancel.Size = Vector2.new(1, 0), UDim2.new(1, -6, 0, 3), UDim2.fromOffset(80, 24)
		rulesAccept.AnchorPoint, rulesAccept.Position = Vector2.new(0.5, 0), UDim2.new(0.5, 0, 0, rowsEnd + 40)
		rulesAccept.Size = UDim2.fromOffset(220, 44)
	end
	noStakes.Visible = true
	T.floorText(rules, touch, rules:FindFirstChild("Fit") and rules.Fit.Scale or 1)
end

------------------------------------------------------------------------------
-- Duel HUD and spectator strip (§61: Theme.hudLayout L.duelHud in the top
-- lane, Theme bars in the foe / ally accents, 44 px controls on touch).
------------------------------------------------------------------------------
local hud, hudBody = T.frame(gui, {name = "DuelHud", size = UDim2.fromOffset(420, 104), ornate = false, rimThickness = T.stroke.control, transparency = 0.12, visible = false})
local function bar(parent, name, color)
	local label = T.label(parent, {Name = name .. "Name", Size = UDim2.new(1, -20, 0, 16), Text = "", Font = T.font.label, TextSize = T.text.small})
	local track = T.bar(parent, {name = name, height = 10, color = color})
	return {label = label, track = track}
end
local foeBar = bar(hudBody, "FoeHealth", T.color.foe)
local myBar = bar(hudBody, "MyHealth", T.color.ally)
local timer = T.label(hudBody, {Name = "Timer", Size = UDim2.fromOffset(240, 24), Text = "", Font = T.font.heading, TextColor3 = T.color.gold})
local forfeit = T.button(hudBody, "Forfeit", {name = "ForfeitButton", tone = "danger", anchor = Vector2.new(1, 0), textSize = T.text.label})
forfeit.Activated:Connect(function()
	-- A confirming second tap within 3 s (a stray click never concedes).
	if os.clock() - S.forfeitAt < 3 then
		S.forfeitAt = 0
		send("duelForfeit", nil)
	else
		S.forfeitAt = os.clock()
		forfeit.Text = "Confirm?"
		T.tone(forfeit, "primary")
		task.delay(3, function() forfeit.Text = "Forfeit"; T.tone(forfeit, "danger") end)
	end
end)
local leave = T.button(hudBody, "Leave stands", {name = "LeaveStands", anchor = Vector2.new(1, 0), textSize = T.text.label})
leave.Activated:Connect(function() send("duelLeave", nil) end)
local function layoutHud()
	local size = T.screen(gui) -- QC H1
	local L = T.hudLayout(size.X, size.Y, {touch = touchLayout()})
	local slot = L.duelHud
	T.place(hud, slot)
	local pad = T.space.s + 2
	foeBar.label.Position = UDim2.fromOffset(pad, 6)
	foeBar.track.Position, foeBar.track.Size = UDim2.fromOffset(pad, 23), UDim2.new(1, -2 * pad, 0, 10)
	myBar.label.Position = UDim2.fromOffset(pad, 38)
	myBar.track.Position, myBar.track.Size = UDim2.fromOffset(pad, 55), UDim2.new(1, -2 * pad, 0, 10)
	local bh = if slot.compact then T.space.touch else 28
	local by = slot.h - bh - 6
	timer.Position, timer.Size = UDim2.fromOffset(pad, by + math.floor((bh - 24) / 2)), UDim2.new(1, -2 * pad - 130, 0, 24)
	for _, b in ipairs({forfeit, leave}) do
		b.Position, b.Size = UDim2.new(1, -pad, 0, by), UDim2.fromOffset(if b == leave then 124 else 110, bh)
	end
	T.floorText(hud, L.touch)
end

local function setBar(b, name, hp, max)
	hp, max = num(hp, 0), math.max(1, num(max, 1))
	b.label.Text = name .. "  ·  " .. T.commas(math.max(0, math.floor(hp))) .. " / " .. T.commas(math.floor(max))
	T.setProgress(b.track, math.clamp(hp / max, 0, 1))
end
local function clock(seconds)
	seconds = math.max(0, math.floor(seconds))
	return string.format("%d:%02d", seconds // 60, seconds % 60)
end
local function drawHud()
	local d = S.duel
	local fight = d and d.fight
	local watching = d and d.watching
	T.show(hud, fight ~= nil or watching ~= nil)
	-- §65: fighters and spectators both hold the duel slot (Theme.hudContext),
	-- so the target panel, the top-lane stack and the phone ship strip step aside.
	T.claimSlot("duelHud", "duel", fight ~= nil or watching ~= nil, player)
	if hud.Visible then layoutHud() end
	forfeit.Visible = fight ~= nil
	leave.Visible = watching ~= nil and fight == nil
	if fight then
		local foe = tbl(fight.partner)
		setBar(foeBar, tostring(foe.name or "Opponent"), player:GetAttribute("DuelFoeHp") or fight.foeHp, player:GetAttribute("DuelFoeMaxHp") or fight.foeMax)
		setBar(myBar, "You", player:GetAttribute("DuelHp") or fight.hp, player:GetAttribute("DuelMaxHp") or fight.max)
		local liveIn = remaining(fight.liveIn)
		timer.Text = if liveIn > 0 then "Fight in " .. liveIn else "⚔ " .. clock(remaining(fight.endsIn)) .. (if fight.ranked then "  ·  ranked" else "  ·  friendly")
	elseif watching then
		for _, side in ipairs({{watching.a, foeBar}, {watching.b, myBar}}) do
			local info, b = tbl(side[1]), side[2]
			local other = Players:GetPlayerByUserId(num(info.uid, 0))
			setBar(b, tostring(info.name or "?"), other and other:GetAttribute("DuelHp") or info.hp, other and other:GetAttribute("DuelMaxHp") or info.max)
		end
		timer.Text = "Watching  ·  " .. clock(remaining(watching.endsIn))
	end
end

------------------------------------------------------------------------------
-- Drawing from the snapshot.
------------------------------------------------------------------------------
local function drawRules()
	local setup = S.duel and S.duel.setup
	if setup ~= nil and not rules.Visible then layoutRules() end
	T.show(rules, setup ~= nil)
	if not setup then return end
	local title = rules:FindFirstChild("Header") and rules.Header:FindFirstChild("Title")
	if title then title.Text = "DUEL RULES  ·  VS " .. string.upper(tostring(tbl(setup.partner).name)) end
	local r = tbl(setup.rules)
	local chosen = {style = tostring(r.style), prayer = if r.prayer then "1" else "0", food = if r.food then "1" else "0",
		normalized = if r.normalized then "1" else "0", ranked = if r.ranked then "1" else "0"}
	for key, buttons in pairs(ruleButtons) do
		for value, b in pairs(buttons) do
			local on = chosen[key] == value
			T.tone(b, if on then "primary" else "ghost")
		end
	end
	if not setup.rankedAllowed then T.tone(ruleButtons.ranked["1"], "ghost"); ruleButtons.ranked["1"].TextColor3 = T.color.faint end
	local accepted = tbl(setup.accepted)
	local readyIn = remaining(setup.readyIn)
	rulesStatus.Text = tostring(setup.text or "") .. "\n" .. (if accepted.them and not accepted.me then tostring(tbl(setup.partner).name) .. " accepted these rules."
		elseif accepted.me then "Waiting for " .. tostring(tbl(setup.partner).name) .. "…"
		elseif not setup.rankedAllowed then "Friendly only: " .. tostring(setup.why or "")
		else "Any change resets both accepts.")
	rulesAccept.Text = if accepted.me then "Accepted ✓" elseif readyIn > 0 then "Accept rules (" .. readyIn .. ")" else "Accept rules"
end
local function render()
	local d = S.duel
	if not d then return end
	-- QC L9: challenges queue: the soonest-expiring first, with a count of the rest.
	local list = tbl(d.incoming)
	table.sort(list, function(x, y) return num(x.expiresIn, 0) < num(y.expiresIn, 0) end)
	local incoming = list[1]
	if incoming and not d.setup and not d.fight then
		cardFrom = incoming.uid
		cardText.Text = tostring(incoming.name) .. " challenges you to a duel. No stakes (" .. remaining(incoming.expiresIn) .. "s)."
			.. (if #list > 1 then "  +" .. (#list - 1) .. " more" else "")
		T.show(card, remaining(incoming.expiresIn) > 0)
	else
		cardFrom = nil
		T.show(card, false)
	end
	drawRules()
	drawHud()
end
snapshots.Event:Connect(function(snap)
	if type(snap) ~= "table" or type(snap.duel) ~= "table" then return end
	S.duel, S.at = snap.duel, os.clock()
	render()
end)
for _, attr in ipairs({"DuelHp", "DuelMaxHp", "DuelFoeHp", "DuelFoeMaxHp", "DuelLive"}) do
	player:GetAttributeChangedSignal(attr):Connect(function() pcall(drawHud) end)
end
task.spawn(function()
	while true do
		task.wait(0.5)
		if S.duel then pcall(function()
			drawHud()
			drawRules()
			local incoming = tbl(S.duel.incoming)[1]
			if incoming and card.Visible then
				cardText.Text = tostring(incoming.name) .. " challenges you to a duel. No stakes (" .. remaining(incoming.expiresIn) .. "s)."
				if remaining(incoming.expiresIn) <= 0 then T.show(card, false) end
			end
		end) end
	end
end)

------------------------------------------------------------------------------
-- Asking: "/duel <name>" and right-click (long-press) on a player.
------------------------------------------------------------------------------
local function findPlayer(text)
	text = string.lower(tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""):gsub("^@", ""))
	if text == "" then return nil end
	-- QC L9: an exact account name wins, then an exact display name, then a
	-- prefix only when exactly one player matches (never a guess between two).
	local byName, byDisplay, prefix, prefixes = nil, nil, nil, 0
	for _, other in ipairs(Players:GetPlayers()) do
		if other ~= player then
			local n, d = string.lower(other.Name), string.lower(other.DisplayName)
			if n == text then byName = other end
			if d == text and not byDisplay then byDisplay = other end
			if string.sub(n, 1, #text) == text or string.sub(d, 1, #text) == text then prefix = other; prefixes += 1 end
		end
	end
	return byName or byDisplay or (if prefixes == 1 then prefix else nil)
end
local function ask(target)
	if not target or target == player then return end
	if player:GetAttribute(DU.SETTING) ~= true then toast("Turn on Duel challenges in Menu › Settings first.") end
	send("duelRequest", tostring(target.UserId))
end
pcall(function()
	local chat = game:GetService("TextChatService")
	local commands = chat:FindFirstChild("TextChatCommands") or chat
	local duelCommand = make("TextChatCommand", commands, {Name = "IsleDuelCommand", PrimaryAlias = "/duel"})
	duelCommand.Triggered:Connect(function(_, text)
		local name = string.match(tostring(text), "^/%a+%s+(.+)$")
		local target = findPlayer(name)
		if not target then toast("Type /duel <player name> while standing near them.") return end
		ask(target)
	end)
	local forfeitCommand = make("TextChatCommand", commands, {Name = "IsleForfeitCommand", PrimaryAlias = "/forfeit"})
	forfeitCommand.Triggered:Connect(function() send("duelForfeit", nil) end)
end)

-- Shown 36 px under the §57 "Trade with" button for the same right-click.
local menu = T.button(gui, "Duel", {name = "DuelWithButton", size = UDim2.fromOffset(190, if touchLayout() then 44 else 32)}) -- §61: 44 px on touch
menu.Visible = false
local menuTarget = nil
menu.Activated:Connect(function() menu.Visible = false; ask(menuTarget) end)
local function playerAt(screen)
	local camera = workspace.CurrentCamera
	if not camera then return nil end
	local ray = camera:ViewportPointToRay(screen.X, screen.Y)
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = {player.Character}
	local hit = workspace:Raycast(ray.Origin, ray.Direction * 120, params)
	local model = hit and hit.Instance and hit.Instance:FindFirstAncestorOfClass("Model")
	local other = model and Players:GetPlayerFromCharacter(model)
	return if other and other ~= player then other else nil
end
local function offerMenu(screen)
	if S.duel and (S.duel.fight or S.duel.watching) then menu.Visible = false return end
	local target = playerAt(screen)
	if not target then menu.Visible = false return end
	menuTarget = target
	menu.Text = "Duel " .. (if target.DisplayName ~= target.Name then target.DisplayName .. " (@" .. target.Name .. ")" else target.Name)
	local inset = game:GetService("GuiService"):GetGuiInset()
	menu.Position = UDim2.fromOffset(screen.X + 8, screen.Y - inset.Y + 28 + (if touchLayout() then 4 else 0))
	menu.Visible = true
	task.delay(4, function() if menuTarget == target then menu.Visible = false end end)
end
local rightDown = nil
Input.InputBegan:Connect(function(input, processed)
	if processed then return end
	if input.UserInputType == Enum.UserInputType.MouseButton2 then
		rightDown = {at = Input:GetMouseLocation(), time = os.clock()}
	elseif input.UserInputType == Enum.UserInputType.MouseButton1 and menu.Visible then
		task.delay(0.1, function() menu.Visible = false end)
	end
end)
Input.InputEnded:Connect(function(input, processed)
	if input.UserInputType ~= Enum.UserInputType.MouseButton2 or not rightDown then return end
	local down = rightDown
	rightDown = nil
	local at = Input:GetMouseLocation()
	if processed or (at - down.at).Magnitude >= 6 or os.clock() - down.time >= 0.4 then return end
	offerMenu(Vector2.new(at.X, at.Y))
end)
Input.TouchLongPress:Connect(function(positions, state, processed)
	if processed or state ~= Enum.UserInputState.Begin or not positions[1] then return end
	local inset = game:GetService("GuiService"):GetGuiInset()
	offerMenu(Vector2.new(positions[1].X, positions[1].Y + inset.Y))
end)
-- QC L9: follow camera replacements, not just the first camera's viewport.
local cameraConn = nil
local function watchCamera()
	if cameraConn then cameraConn:Disconnect(); cameraConn = nil end
	local camera = workspace.CurrentCamera
	if camera then cameraConn = camera:GetPropertyChangedSignal("ViewportSize"):Connect(function() pcall(layoutHud); if rules.Visible then pcall(layoutRules) end end) end
	pcall(layoutHud) -- §61: popups re-fit through Theme.fit; the HUD follows L.duelHud
end
workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(watchCamera)
watchCamera()
send("snapshot", nil)
