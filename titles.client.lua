--!strict
-- Duel titles on nameplates (StarterPlayerScripts.IsleDuelTitles; docs/DEPTH-CONTRACT.md §59).
-- Draws each player's worn Sky Colosseum title (server attributes DuelTitle /
-- DuelBanner, §58) as a Skyforge chip on their head: a dark rounded field, a
-- banner-colour rim and crest diamond, the title in Builder Sans lifted to
-- >= 4.5:1 contrast. The chip sits above the Renown line (features.client.lua)
-- and never overlaps it; it is depth-tested (never AlwaysOnTop) so townsfolk
-- plates and sign plaques in front stay on top, and it stands down while its
-- player stands in a townsfolk plate's or sign plaque's space. Menu ›
-- Settings › "Others' duel titles" (IsleSettingDuelTitles) hides everyone
-- else's; your own always shows. Rules: shared/DuelTitles.lua. Nothing here
-- grants anything.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Input = game:GetService("UserInputService")
local player = Players.LocalPlayer

local Data = require(ReplicatedStorage:WaitForChild("AetherData"))
local T = require(ReplicatedStorage:WaitForChild("AetherUiTheme"))
local D = require(ReplicatedStorage:WaitForChild("AetherDuelTitles"))
local DU = Data.Duel
local make = T.make

local S: any = {plates = {}, watches = {}, signs = {}, blockers = {}}
-- Phones (the shared §55 rule when AetherDevice exists; touch-only otherwise).
local phone = false
pcall(function()
	local module = ReplicatedStorage:FindFirstChild("AetherDevice")
	local Device: any = module and require(module :: any)
	if type(Device) == "table" and type(Device.isPhone) == "function" then
		phone = Device.isPhone(Input) == true
	else
		phone = Input.TouchEnabled == true and Input.KeyboardEnabled ~= true
	end
end)
S.phone = phone
local L = D.layout(phone)
local P = D.PLATE

local function build(head: BasePart): any
	local board = make("BillboardGui", nil, {Name = P.name, Adornee = head, StudsOffset = Vector3.new(0, L.lift, 0), SizeOffset = Vector2.new(0, 0.5),
		Size = UDim2.new(L.studs[1], L.minSize[1], L.studs[2], L.minSize[2]), MaxDistance = L.maxDistance, LightInfluence = 0,
		AlwaysOnTop = false, ClipsDescendants = false})
	local chip = make("Frame", board, {Name = "Chip", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = T.rgb(P.field), BackgroundTransparency = 0.1, BorderSizePixel = 0})
	make("UISizeConstraint", chip, {Name = "PixelClamp", MinSize = Vector2.new(L.minSize[1], L.minSize[2]), MaxSize = Vector2.new(L.maxSize[1], L.maxSize[2])})
	make("UICorner", chip, {CornerRadius = UDim.new(0.5, 0)})
	local rim = make("UIStroke", chip, {Name = "Rim", Thickness = 1.5, Transparency = 0.15})
	T.sheen(chip, 1, 0.78)
	-- Crest: a banner-colour diamond on the left (a frame, never a font glyph).
	local crest = make("Frame", chip, {Name = "Crest", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0, 12, 0.5, 0),
		Size = UDim2.fromOffset(P.crestSize, P.crestSize), Rotation = 45, BorderSizePixel = 0})
	make("UIStroke", crest, {Color = T.rgb(P.stroke), Thickness = 1})
	local label = make("TextLabel", chip, {Name = "Title", BackgroundTransparency = 1, Position = UDim2.new(0, 20, 0, 0), Size = UDim2.new(1, -D.LABEL_INSET, 1, 0),
		FontFace = Font.new(P.fontFamily, Enum.FontWeight.Bold), TextScaled = true, TextXAlignment = Enum.TextXAlignment.Center,
		TextStrokeTransparency = 0.3, TextStrokeColor3 = T.rgb(P.stroke), RichText = false})
	make("UITextSizeConstraint", label, {MinTextSize = L.textMin, MaxTextSize = L.textMax})
	board.Parent = head
	return {gui = board, chip = chip, rim = rim, crest = crest, label = label, head = head}
end

local function drop(target: Player)
	local held = S.plates[target]
	if held then pcall(function() held.gui:Destroy() end) end
	S.plates[target] = nil
end
-- Draw (or remove) one player's chip from their attributes and the setting.
local function refresh(target: Player)
	local character = target.Character
	local head = character and character:FindFirstChild("Head")
	local spec = D.spec(DU, target:GetAttribute(D.ATTR_TITLE))
	local shown = D.visible(target == player, player:GetAttribute(D.SETTING))
	if not head or not head:IsA("BasePart") or not spec or not shown then drop(target) return end
	local held = S.plates[target]
	if not held or held.head ~= head or not held.gui.Parent then
		drop(target)
		held = build(head :: BasePart)
		S.plates[target] = held
	end
	held.spec = spec
	held.label.Text = spec.title
	held.label.TextColor3 = T.rgb(spec.color)
	held.rim.Color = T.rgb(spec.banner)
	held.crest.BackgroundColor3 = T.rgb(spec.banner)
	held.gui.Enabled = not D.cluttered((head :: BasePart).Position, S.blockers)
end
S.refresh = refresh

-- Townsfolk heads and sign plaques: the spaces a title stands down in.
local function signSpot(gui: Instance): Vector3?
	if not gui:IsA("BillboardGui") or gui.Name ~= "SignBillboard" then return nil end
	local anchor = gui.Parent
	if not anchor or not anchor:IsA("BasePart") then return nil end
	return anchor.Position + gui.StudsOffsetWorldSpace
end
local function gatherBlockers(): {Vector3}
	local list = {}
	for _, spot in pairs(S.signs) do table.insert(list, spot) end
	local folk = workspace:FindFirstChild("Townsfolk")
	if folk then
		for _, npc in ipairs(folk:GetChildren()) do
			local head = npc:FindFirstChild("Head")
			if head and head:IsA("BasePart") then table.insert(list, head.Position) end
		end
	end
	return list
end
local function declutter()
	S.blockers = gatherBlockers()
	for _, held in pairs(S.plates) do
		if held.head and held.head.Parent then held.gui.Enabled = not D.cluttered(held.head.Position, S.blockers) end
	end
end
S.declutter = declutter
local function noteSign(inst: Instance)
	local spot = signSpot(inst)
	if spot then S.signs[inst] = spot end
end
for _, inst in ipairs(workspace:GetDescendants()) do noteSign(inst) end
workspace.DescendantAdded:Connect(function(inst) if inst:IsA("BillboardGui") then noteSign(inst) end end)
workspace.DescendantRemoving:Connect(function(inst) S.signs[inst] = nil end)

local function watch(target: Player)
	if S.watches[target] then return end
	local conns = {}
	S.watches[target] = conns
	for _, key in ipairs({D.ATTR_TITLE, D.ATTR_BANNER}) do
		table.insert(conns, target:GetAttributeChangedSignal(key):Connect(function() refresh(target) end))
	end
	table.insert(conns, target.CharacterAdded:Connect(function(character)
		task.spawn(function()
			if character:WaitForChild("Head", 10) and S.watches[target] then refresh(target) end
		end)
	end))
	refresh(target)
end
for _, other in ipairs(Players:GetPlayers()) do watch(other) end
Players.PlayerAdded:Connect(watch)
Players.PlayerRemoving:Connect(function(other)
	for _, c in ipairs(S.watches[other] or {}) do c:Disconnect() end
	S.watches[other] = nil
	drop(other)
end)
-- The setting hides / shows everyone else's chip at once.
player:GetAttributeChangedSignal(D.SETTING):Connect(function()
	for _, other in ipairs(Players:GetPlayers()) do refresh(other) end
end)
task.spawn(function()
	while true do
		task.wait(D.REFRESH)
		pcall(declutter)
	end
end)
-- Test / tooling hook (like IsleFeaturesApi).
local api = Instance.new("BindableFunction")
api.Name = "IsleDuelTitlesApi"
api.OnInvoke = function() return S end
api.Parent = player
