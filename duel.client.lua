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

local gui = make("ScreenGui", player:WaitForChild("PlayerGui"), {Name = "IsleDuel", ResetOnSpawn = false, DisplayOrder = 12,
	ZIndexBehavior = Enum.ZIndexBehavior.Sibling, IgnoreGuiInset = false})
local scales = {}
local function rescale()
	local camera = workspace.CurrentCamera
	local size = camera and camera.ViewportSize or Vector2.new(1280, 720)
	local s = math.clamp(math.min(size.X / 640, size.Y / 480), 0.55, 1)
	for _, u in ipairs(scales) do u.Scale = s end
end
local function remaining(seconds) return math.max(0, math.ceil(num(seconds, 0) - (os.clock() - S.at))) end

------------------------------------------------------------------------------
-- Challenge card.
------------------------------------------------------------------------------
local card, cardBody = T.frame(gui, {name = "DuelChallenge", title = "DUEL CHALLENGE", size = UDim2.fromOffset(340, 120),
	anchor = Vector2.new(0.5, 0), position = UDim2.new(0.5, 0, 0, 184), visible = false})
table.insert(scales, make("UIScale", card, {}))
local cardText = T.label(cardBody, {Name = "Text", Position = UDim2.fromOffset(14, 4), Size = UDim2.new(1, -28, 0, 36), TextWrapped = true, Text = "", Font = T.font.label})
local cardAccept = T.button(cardBody, "Accept", {name = "AcceptDuel", tone = "primary", position = UDim2.fromOffset(14, 44), size = UDim2.fromOffset(120, 32)})
local cardDecline = T.button(cardBody, "Decline", {name = "DeclineDuel", tone = "danger", position = UDim2.fromOffset(146, 44), size = UDim2.fromOffset(120, 32)})
local cardFrom = nil
cardAccept.Activated:Connect(function() if cardFrom then send("duelAccept", tostring(cardFrom)) end end)
cardDecline.Activated:Connect(function() if cardFrom then send("duelDecline", tostring(cardFrom)) end end)

------------------------------------------------------------------------------
-- Rules picker.
------------------------------------------------------------------------------
local rules, rulesBody = T.frame(gui, {name = "DuelRules", title = "DUEL RULES", size = UDim2.fromOffset(460, 360),
	anchor = Vector2.new(0.5, 0.5), position = UDim2.fromScale(0.5, 0.5), visible = false})
table.insert(scales, make("UIScale", rules, {}))
local rulesCancel = T.button(rules, "Cancel", {name = "CancelDuel", tone = "danger", position = UDim2.new(1, -80, 0, 4), size = UDim2.fromOffset(72, 22), textSize = 11})
rulesCancel.Activated:Connect(function() send("duelCancel", nil) end)
T.label(rulesBody, {Name = "NoStakes", Position = UDim2.fromOffset(14, 4), Size = UDim2.new(1, -28, 0, 20), TextColor3 = T.color.mint,
	Text = "No stakes: nothing is ever won or lost but ladder points."})
local ROWS = {
	{key = "style", title = "Style", options = {{"any", "Any"}, {"melee", "Melee only"}, {"magic", "Magic only"}}},
	{key = "prayer", title = "Prayer", options = {{"1", "On"}, {"0", "Off"}}},
	{key = "food", title = "Food", options = {{"1", "On"}, {"0", "Off"}}},
	{key = "normalized", title = "Gear", options = {{"0", "Own gear"}, {"1", "Normalized"}}},
	{key = "ranked", title = "Ladder", options = {{"1", "Ranked"}, {"0", "Friendly"}}},
}
local ruleButtons = {}
for r, row in ipairs(ROWS) do
	local y = 30 + (r - 1) * 40
	T.label(rulesBody, {Name = "Rule" .. row.key, Position = UDim2.fromOffset(14, y + 6), Size = UDim2.fromOffset(80, 22), Text = row.title, TextColor3 = T.color.dim, Font = T.font.label})
	ruleButtons[row.key] = {}
	for o, opt in ipairs(row.options) do
		local b = T.button(rulesBody, opt[2], {name = "Rule_" .. row.key .. "_" .. opt[1], tone = "ghost", textSize = 12,
			position = UDim2.fromOffset(100 + (o - 1) * 112, y), size = UDim2.fromOffset(104, 32)})
		b.Activated:Connect(function() send("duelRule", row.key .. "=" .. opt[1]) end)
		ruleButtons[row.key][opt[1]] = b
	end
end
local rulesStatus = T.label(rulesBody, {Name = "Status", Position = UDim2.fromOffset(14, 232), Size = UDim2.new(1, -28, 0, 36), TextWrapped = true, Text = "", TextColor3 = T.color.dim})
local rulesAccept = T.button(rulesBody, "Accept rules", {name = "AcceptRules", tone = "primary", anchor = Vector2.new(0.5, 0), position = UDim2.new(0.5, 0, 0, 274), size = UDim2.fromOffset(220, 36)})
rulesAccept.Activated:Connect(function()
	local setup = S.duel and S.duel.setup
	if setup then send("duelReady", tostring(setup.rev)) end
end)

------------------------------------------------------------------------------
-- Duel HUD and spectator strip.
------------------------------------------------------------------------------
local hud = make("Frame", gui, {Name = "DuelHud", AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 8), Size = UDim2.fromOffset(420, 104),
	BackgroundColor3 = T.color.void, BackgroundTransparency = 0.25, BorderSizePixel = 0, Visible = false})
T.corner(hud, 8)
make("UIStroke", hud, {Color = T.color.line, Thickness = 1})
table.insert(scales, make("UIScale", hud, {}))
local function bar(parent, name, y, color)
	local label = T.label(parent, {Name = name .. "Name", Position = UDim2.fromOffset(10, y), Size = UDim2.new(1, -20, 0, 16), Text = "", Font = T.font.label, TextSize = T.text.small})
	local back = make("Frame", parent, {Name = name, Position = UDim2.fromOffset(10, y + 17), Size = UDim2.new(1, -20, 0, 10), BackgroundColor3 = T.color.inset, BorderSizePixel = 0})
	T.corner(back, 4)
	local fill = make("Frame", back, {Name = "Fill", Size = UDim2.fromScale(1, 1), BackgroundColor3 = color, BorderSizePixel = 0})
	T.corner(fill, 4)
	return {label = label, fill = fill}
end
local foeBar = bar(hud, "FoeHealth", 6, Color3.fromRGB(232, 96, 86))
local myBar = bar(hud, "MyHealth", 38, Color3.fromRGB(110, 220, 140))
local timer = T.label(hud, {Name = "Timer", Position = UDim2.fromOffset(10, 72), Size = UDim2.fromOffset(240, 24), Text = "", Font = T.font.heading, TextColor3 = T.color.gold})
local forfeit = T.button(hud, "Forfeit", {name = "ForfeitButton", tone = "danger", position = UDim2.new(1, -110, 0, 70), size = UDim2.fromOffset(100, 28), textSize = 12})
forfeit.Activated:Connect(function()
	-- A confirming second tap within 3 s (a stray click never concedes).
	if os.clock() - S.forfeitAt < 3 then
		S.forfeitAt = 0
		send("duelForfeit", nil)
	else
		S.forfeitAt = os.clock()
		forfeit.Text = "Confirm?"
		task.delay(3, function() forfeit.Text = "Forfeit" end)
	end
end)
local leave = T.button(hud, "Leave stands", {name = "LeaveStands", position = UDim2.new(1, -130, 0, 70), size = UDim2.fromOffset(120, 28), textSize = 12})
leave.Activated:Connect(function() send("duelLeave", nil) end)

local function setBar(b, name, hp, max)
	hp, max = num(hp, 0), math.max(1, num(max, 1))
	b.label.Text = name .. "  ·  " .. T.commas(math.max(0, math.floor(hp))) .. " / " .. T.commas(math.floor(max))
	b.fill.Size = UDim2.fromScale(math.clamp(hp / max, 0, 1), 1)
end
local function clock(seconds)
	seconds = math.max(0, math.floor(seconds))
	return string.format("%d:%02d", seconds // 60, seconds % 60)
end
local function drawHud()
	local d = S.duel
	local fight = d and d.fight
	local watching = d and d.watching
	hud.Visible = fight ~= nil or watching ~= nil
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
	rules.Visible = setup ~= nil
	if not setup then return end
	local title = rules:FindFirstChild("Header") and rules.Header:FindFirstChild("Title")
	if title then title.Text = "DUEL RULES  ·  VS " .. string.upper(tostring(tbl(setup.partner).name)) end
	local r = tbl(setup.rules)
	local chosen = {style = tostring(r.style), prayer = if r.prayer then "1" else "0", food = if r.food then "1" else "0",
		normalized = if r.normalized then "1" else "0", ranked = if r.ranked then "1" else "0"}
	for key, buttons in pairs(ruleButtons) do
		for value, b in pairs(buttons) do
			local on = chosen[key] == value
			b.BackgroundColor3 = if on then T.color.gold else T.color.inset
			b.TextColor3 = if on then T.color.void else T.color.text
		end
	end
	if not setup.rankedAllowed then ruleButtons.ranked["1"].TextColor3 = T.color.faint end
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
		card.Visible = remaining(incoming.expiresIn) > 0
	else
		cardFrom = nil
		card.Visible = false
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
				if remaining(incoming.expiresIn) <= 0 then card.Visible = false end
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
local menu = T.button(gui, "Duel", {name = "DuelWithButton", size = UDim2.fromOffset(170, 32)})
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
	menu.Position = UDim2.fromOffset(screen.X + 8, screen.Y - inset.Y + 28)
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
	if camera then cameraConn = camera:GetPropertyChangedSignal("ViewportSize"):Connect(rescale) end
	rescale()
end
workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(watchCamera)
watchCamera()
send("snapshot", nil)
