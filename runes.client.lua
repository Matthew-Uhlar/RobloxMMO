-- Runebinding client (StarterPlayerScripts.IsleRunes; docs/DEPTH-CONTRACT.md §49).
--   * Pouch indicator: a chip at the action bar's left end ("◆ satchel shards /
--     28   ◇ pouch shards / capacity", worn pouches flagged) whenever you carry
--     shards or stand in the Shardhollow (snapshot `runebinding`, relayed on
--     IsleSnapshotLocal).
--   * Rift HUD (top centre): the Glyph Rift phase and timer, the Guardian's power
--     bar, the two open portals in their colours, your fragments / essence /
--     contribution (player attribute RiftState) and a Leave button
--     (IsleActionLocal "riftLeave"). From workspace GlyphRift.
--   * Waygate picker: when the server accepts the Waygate prompt it bumps the
--     player attribute RuneWaygate; the panel lists the eleven altars (locked
--     ones greyed with their level) and sends `rbTravel <altar>`.
--   * Altars: keystones within KEYSTONE_RANGE bob, spin and glow locally (Neon +
--     a PointLight, client-side only); a bind (player attribute RuneBind
--     "seq:altar:runes", every player) bursts rune sparks and an expanding glyph
--     ring at that altar. Open guardian portals shimmer; the Rift Guardian's
--     light follows its power. Reduced motion keeps the colour, drops the
--     tweens and most particles.
-- Nothing here grants anything: the server checks every verb.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Tags = game:GetService("CollectionService")
local Input = game:GetService("UserInputService")
local player = Players.LocalPlayer

local Data = require(ReplicatedStorage:WaitForChild("AetherData"))
local T = require(ReplicatedStorage:WaitForChild("AetherUiTheme"))
local make = T.make
local RB = Data.Runebinding

local function channel(name)
	local existing = ReplicatedStorage:FindFirstChild(name)
	if existing then return existing end
	local created = Instance.new("BindableEvent")
	created.Name = name
	created.Parent = ReplicatedStorage
	return created
end
local actions, snapshots = channel("IsleActionLocal"), channel("IsleSnapshotLocal")
local function tbl(v) return if type(v) == "table" then v else {} end

local S = {state = nil, keystones = {}, portals = {}, seen = {}, watched = {}, lastWaygate = player:GetAttribute("RuneWaygate")}
S.KEYSTONE_RANGE = 160
S.FX_RANGE = 140
local function reduced() return T.reducedMotion and T.reducedMotion(player) or false end
local function rootPos()
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	return root and root.Position
end
local function inField()
	local pos = rootPos()
	if not pos then return false end
	local F = RB.FIELD_POS -- QC L7: the data constant, not a copy
	return (pos - Vector3.new(F.x, F.y, F.z)).Magnitude < RB.FIELD_NEAR
end

------------------------------------------------------------------------------
-- HUD: pouch indicator + Rift panel + waygate picker
------------------------------------------------------------------------------
local gui = T.gui(player:WaitForChild("PlayerGui"), "IsleRunes", "hud") -- §61: shared ScreenGui defaults (DisplayOrder 9)
-- Pouch chip (Theme.hudLayout L.pouchChip): a pill with the aether accent.
local chip = make("Frame", gui, {Name = "PouchChip", Visible = false, BorderSizePixel = 0, Size = UDim2.fromOffset(220, 26),
	BackgroundColor3 = T.color.panel, BackgroundTransparency = 0.1})
T.corner(chip, T.radius.card)
make("UIStroke", chip, {Color = T.color.aether, Thickness = T.stroke.control})
local chipText = T.label(chip, {Name = "Carry", Size = UDim2.new(1, -12, 1, 0), Position = UDim2.fromOffset(T.space.s, 0), Text = "", TextSize = T.text.label})

-- Glyph Rift HUD (§61: the feature slot, L.featureHud, in the left column; the
-- top centre belongs to the combat target panel and the Guardian's bar).
local rift = T.frame(gui, {name = "RiftHud", visible = false, size = UDim2.fromOffset(300, 104), ornate = false, rimThickness = T.stroke.control, transparency = 0.08})
make("UIStroke", rift, {Name = "Accent", Color = T.color.aether, Thickness = T.stroke.hair, Transparency = 0.3})
local riftTitle = T.label(rift, {Name = "Title", Position = UDim2.fromOffset(T.space.m, 6), Size = UDim2.new(1, -90, 0, 20), Text = "GLYPH RIFT",
	Font = T.font.display, TextSize = T.text.display, TextColor3 = T.color.aether})
local riftTimer = T.label(rift, {Name = "Timer", AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -T.space.m, 0, 6), Size = UDim2.fromOffset(68, 20), Text = "",
	Font = T.font.label, TextSize = T.text.label, TextXAlignment = Enum.TextXAlignment.Right})
local power = T.bar(rift, {name = "Power", height = 14, color = T.color.aether, position = UDim2.fromOffset(T.space.m, 30), size = UDim2.new(1, -2 * T.space.m, 0, 14),
	textSize = T.text.micro})
local barText = power:FindFirstChild("Caption")
barText.Name = "Pct"
local portalText = T.label(rift, {Name = "Portals", Position = UDim2.fromOffset(T.space.m, 48), Size = UDim2.new(1, -96, 0, 18), Text = "", TextSize = T.text.small, RichText = true})
local mineText = T.label(rift, {Name = "Mine", Position = UDim2.fromOffset(T.space.m, 68), Size = UDim2.new(1, -96, 0, 30), Text = "", TextSize = T.text.small, TextWrapped = true,
	TextTruncate = Enum.TextTruncate.None})
local leave = T.button(rift, "Leave", {name = "Leave", tone = "danger", anchor = Vector2.new(1, 1), position = UDim2.new(1, -T.space.s, 1, -T.space.s), size = UDim2.fromOffset(76, 30),
	textSize = T.text.label})
leave.Activated:Connect(function() actions:Fire("riftLeave") end)

-- Waygate picker: a framed list of altars (44 px rows on touch), locked rows
-- say why (the level) as well as dimming.
local touchPicker = Input.TouchEnabled and not Input.KeyboardEnabled
local pickerHead = if touchPicker then 50 else 34 -- a 44 px close button fits the band on touch
local picker = T.frame(gui, {name = "WaygatePicker", title = "SHARDHOLLOW WAYGATE", visible = false, anchor = Vector2.new(0.5, 0.5),
	position = UDim2.fromScale(0.5, 0.5), size = UDim2.fromOffset(360, 420), transparency = 0.04, header = pickerHead})
picker.Active = true
local close = T.button(picker, "✕", {name = "Close", tone = "ghost", anchor = Vector2.new(1, 0), position = UDim2.new(1, -4, 0, 3), size = UDim2.fromOffset(44, pickerHead - 6),
	textSize = T.text.label})
local list = make("ScrollingFrame", picker, {Name = "Altars", Position = UDim2.fromOffset(T.space.m, pickerHead + 8), Size = UDim2.new(1, -2 * T.space.m, 1, -pickerHead - 20), BorderSizePixel = 0,
	BackgroundTransparency = 1, ScrollBarThickness = 4, ScrollBarImageColor3 = T.color.frame, CanvasSize = UDim2.fromOffset(0, 0), AutomaticCanvasSize = Enum.AutomaticSize.Y})
make("UIListLayout", list, {Padding = UDim.new(0, T.space.xs), SortOrder = Enum.SortOrder.LayoutOrder})
close.Activated:Connect(function() T.close(picker) end)
S.chip, S.rift, S.picker = chip, rift, picker

function S.layout()
	local size = gui.AbsoluteSize
	local w, h = size.X, size.Y
	if w <= 0 or h <= 0 then local cam = workspace.CurrentCamera; local v = cam and cam.ViewportSize or Vector2.new(1366, 768); w, h = v.X, v.Y end
	local L = T.hudLayout(w, h, {touch = Input.TouchEnabled, lift = player:GetAttribute("IsleHudLift")})
	-- QC L8: the reserved slot (Theme.hudLayout L.pouchChip), clear of the heart chip,
	-- the chat lane and the spell / prayer bars.
	local slot = L.pouchChip
	chip.Size = UDim2.fromOffset(slot.w, slot.h)
	chip.Position = UDim2.fromOffset(slot.x, slot.y)
	S.slot = slot
	local f = L.featureHud
	T.place(rift, {x = f.x, y = f.y, w = f.w, h = math.min(104, f.h)})
	leave.Size = UDim2.fromOffset(76, if L.touch then 44 else 30)
	S.rowHeight = if L.touch then T.space.touch else 36
	picker.Size = UDim2.fromOffset(math.min(360, w - 32), math.min(420, h - 16))
	T.fit(picker)
end
gui:GetPropertyChangedSignal("AbsoluteSize"):Connect(S.layout)
player:GetAttributeChangedSignal("IsleHudLift"):Connect(S.layout)
S.layout()

function S.drawChip()
	local st = S.state
	local show = st ~= nil and (tonumber(st.carried) or 0) + (tonumber(st.pouchHeld) or 0) > 0 or (st ~= nil and inField())
	chip.Visible = show == true and (S.slot == nil or S.slot.w > 0)
	if show then chipText.Text = RB.carryText(st) end
end
local PHASE = {lobby = "GATHERING", active = "ROUND", rest = "RESTING", idle = "QUIET"}
function S.drawRift()
	local r = RB.parseRift(workspace:GetAttribute("GlyphRift"))
	local frags, essence, contrib = RB.parseRiftState(player:GetAttribute("RiftState"))
	local member = player:GetAttribute("RiftState") ~= nil and player:GetAttribute("RiftState") ~= ""
	local show = r ~= nil and r.phase ~= "idle" and (member or inField())
	T.show(rift, T.claimSlot("featureHud", "rift", show == true, player)) -- QC L5
	S.drawPortals(r)
	if not show then return end
	riftTitle.Text = "GLYPH RIFT · " .. (PHASE[r.phase] or string.upper(r.phase)) .. (if r.round > 0 then " " .. r.round else "")
	riftTimer.Text = string.format("%d:%02d", r.left // 60, r.left % 60)
	local frac = math.clamp(r.power / r.goal, 0, 1)
	T.setProgress(power, frac)
	barText.Text = "Guardian " .. math.floor(frac * 100 + 0.5) .. "%   ·   " .. r.members .. " binder" .. (if r.members == 1 then "" else "s")
	local function chipFor(id)
		local a = id and RB.AltarById[id]
		return if a then '<font color="#' .. a.color .. '">◈ ' .. a.id .. "</font> (" .. a.level .. ")" else "—"
	end
	portalText.Text = if r.phase == "active" then "Open portals: " .. chipFor(r.low) .. "   " .. chipFor(r.high) else "Portals dark · next round soon"
	mineText.Text = if member then "Fragments " .. frags .. "   Essence " .. essence .. "/" .. RB.Rift.ESSENCE_CAP .. "   Given " .. contrib else "Enter at the Rift plinth"
	leave.Visible = member
end
function S.openPicker()
	for _, child in ipairs(list:GetChildren()) do if child:IsA("TextButton") then child:Destroy() end end
	local level = tonumber(tbl(S.state).level) or 1
	for i, row in ipairs(RB.pickerRows(level)) do
		-- §61: Theme buttons (hover / press); open rows carry the altar's colour
		-- dot, locked rows name the level they need as well as dimming.
		local b = T.button(list, "", {name = row.id, order = i, tone = if row.open then "secondary" else "ghost", size = UDim2.new(1, -8, 0, S.rowHeight or 36),
			textSize = T.text.label})
		b.TextXAlignment = Enum.TextXAlignment.Left
		b.Text = "      " .. row.name .. "  ·  " .. row.isle .. (if row.open then "" else "   (locked: Runebinding " .. row.level .. ")")
		if not row.open then b.TextColor3 = T.color.faint end
		local dot = make("Frame", b, {Name = "Dot", AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 10, 0.5, 0), Size = UDim2.fromOffset(10, 10),
			BackgroundColor3 = Color3.fromHex(row.color), BackgroundTransparency = if row.open then 0 else 0.6, BorderSizePixel = 0})
		T.corner(dot, 5)
		if row.open then
			b.Activated:Connect(function()
				T.close(picker)
				actions:Fire("rbTravel", row.id)
			end)
		end
	end
	T.open(picker)
	S.pickerAt = os.clock()
end
player:GetAttributeChangedSignal("RuneWaygate"):Connect(function()
	local v = player:GetAttribute("RuneWaygate")
	if v ~= nil and v ~= S.lastWaygate then S.lastWaygate = v; S.openPicker() end
end)

function S.accept(snapshot)
	if type(snapshot) ~= "table" or type(snapshot.runebinding) ~= "table" then return end
	S.state = snapshot.runebinding
	S.drawChip()
end
snapshots.Event:Connect(S.accept)
actions:Fire("snapshot")

------------------------------------------------------------------------------
-- World: keystones, bind bursts, portals, the Guardian
------------------------------------------------------------------------------
local function altarBase(id)
	for _, base in ipairs(Tags:GetTagged("RuneAltar")) do
		if base:GetAttribute("AltarId") == id then return base end
	end
	return nil
end
local function keystoneOf(base)
	local model = base and base.Parent
	if not model then return nil end
	for _, child in ipairs(model:GetChildren()) do
		if child:IsA("BasePart") and child:GetAttribute("AltarKeystone") ~= nil then return child end
	end
	return nil
end
-- One-time local glow on a keystone (client-side Neon + light; the server keeps glass).
function S.dress(stone)
	if S.keystones[stone] then return S.keystones[stone] end
	local rec = {home = stone.CFrame, phase = (#Tags:GetTagged("RuneAltar") % 7) * 0.9 + math.random() * 2}
	pcall(function()
		stone.Material = Enum.Material.Neon
		stone.Transparency = 0.05
		local l = Instance.new("PointLight")
		l.Name = "Keystone glow"
		l.Color, l.Brightness, l.Range, l.Shadows = stone.Color, 0.9, 12, false
		l.Parent = stone
		rec.light = l
		local e = Instance.new("ParticleEmitter")
		e.Name = "Keystone motes"
		e.Rate, e.LightEmission, e.Enabled = 3, 0.8, true
		e.Lifetime, e.Speed = NumberRange.new(1.2, 2), NumberRange.new(0.6, 1.4)
		e.Size = NumberSequence.new(0.18, 0)
		e.Color = ColorSequence.new(stone.Color)
		e.SpreadAngle = Vector2.new(180, 180)
		e.Parent = stone
		rec.motes = e
	end)
	S.keystones[stone] = rec
	return rec
end
function S.burst(altarId, runes)
	local base = altarBase(altarId)
	local pos = rootPos()
	if not base or not pos or (base.Position - pos).Magnitude > S.FX_RANGE then return end
	local stone = keystoneOf(base)
	local a = RB.AltarById[altarId]
	local color = Color3.fromHex(a and a.color or T.hex.aether)
	local calm = reduced()
	pcall(function()
		local e = base:FindFirstChild("Bind sparks")
		if not e then
			e = Instance.new("ParticleEmitter")
			e.Name = "Bind sparks"
			e.Enabled, e.LightEmission = false, 1
			e.Lifetime, e.Speed = NumberRange.new(0.8, 1.6), NumberRange.new(6, 12)
			e.Size = NumberSequence.new(0.3, 0)
			e.SpreadAngle = Vector2.new(25, 25)
			e.EmissionDirection = Enum.NormalId.Top
			e.Acceleration = Vector3.new(0, -4, 0)
			e.Parent = base
		end
		e.Color = ColorSequence.new(color, Color3.new(1, 1, 1))
		e:Emit(if calm then 6 else math.clamp(10 + (tonumber(runes) or 0), 12, 48))
	end)
	if stone then
		local rec = S.dress(stone)
		if rec.light then
			rec.light.Brightness = 1.5
			if not calm then TweenService:Create(rec.light, TweenInfo.new(0.9, Enum.EasingStyle.Quad), {Brightness = 0.9}):Play()
			else task.delay(0.6, function() if rec.light then rec.light.Brightness = 0.9 end end) end
		end
	end
	if not calm then
		-- An expanding glyph ring on the plinth.
		pcall(function()
			local ring = Instance.new("Part")
			ring.Name = "Bind ring"
			ring.Shape = Enum.PartType.Cylinder
			ring.Anchored, ring.CanCollide, ring.CanQuery, ring.CanTouch, ring.CastShadow = true, false, false, false, false
			ring.Material = Enum.Material.Neon
			ring.Color = color
			ring.Transparency = 0.25
			ring.Size = Vector3.new(0.08, 3, 3)
			ring.CFrame = CFrame.new(base.Position + Vector3.new(0, 1.2, 0)) * CFrame.Angles(0, 0, math.pi / 2)
			ring.Parent = workspace
			TweenService:Create(ring, TweenInfo.new(0.8, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {Size = Vector3.new(0.08, 11, 11), Transparency = 1}):Play()
			task.delay(0.9, function() ring:Destroy() end)
		end)
	end
end
-- QC L7: one remembered sequence number per UserId (a rejoin restarts at 1).
local function watch(other)
	if S.watched[other] then return end
	S.seen[other.UserId] = nil
	S.watched[other] = other:GetAttributeChangedSignal("RuneBind"):Connect(function()
		local v = other:GetAttribute("RuneBind")
		local seq, altar, runes = string.match(type(v) == "string" and v or "", "^(%d+):(%a+):(%d+)$")
		seq = tonumber(seq)
		if not seq or seq == S.seen[other.UserId] then return end
		S.seen[other.UserId] = seq
		S.burst(altar, tonumber(runes))
	end)
end
for _, other in ipairs(Players:GetPlayers()) do watch(other) end
Players.PlayerAdded:Connect(watch)
Players.PlayerRemoving:Connect(function(other)
	local c = S.watched[other]
	if c then c:Disconnect() end
	S.watched[other] = nil
	S.seen[other.UserId] = nil
end)

function S.drawPortals(r)
	local open = {}
	if r and r.phase == "active" then
		if r.low then open[r.low] = true end
		if r.high then open[r.high] = true end
	end
	-- QC L7: the portal list is cached (refreshed every few seconds); records of gone parts are dropped.
	if not S.portalList or os.clock() - (S.portalListAt or 0) > 5 then
		S.portalList, S.portalListAt = Tags:GetTagged("RiftPortal"), os.clock()
		for portal in pairs(S.portals) do if not portal.Parent then S.portals[portal] = nil end end
	end
	for _, portal in ipairs(S.portalList) do
		local id = portal:GetAttribute("RiftPortal")
		local rec = S.portals[portal]
		if not rec then
			rec = {}
			pcall(function()
				local a = RB.AltarById[id]
				local color = Color3.fromHex(a and a.color or T.hex.aether)
				local e = Instance.new("ParticleEmitter")
				e.Name = "Portal shimmer"
				e.Enabled, e.Rate, e.LightEmission = false, 14, 1
				e.Lifetime, e.Speed = NumberRange.new(0.8, 1.4), NumberRange.new(0.5, 2)
				e.Size = NumberSequence.new(0.35, 0)
				e.Color = ColorSequence.new(color)
				e.Parent = portal
				local l = Instance.new("PointLight")
				l.Name = "Portal glow"
				l.Color, l.Brightness, l.Range, l.Enabled = color, 1.2, 14, false
				l.Parent = portal
				rec.emitter, rec.light = e, l
			end)
			S.portals[portal] = rec
		end
		local on = open[id] == true
		if rec.emitter then rec.emitter.Enabled = on and not reduced() end
		if rec.light then rec.light.Enabled = on end
	end
	-- The Guardian's light follows its power.
	local guardian = S.guardian
	if not guardian or not guardian.Parent then
		guardian = nil
		local root = workspace:FindFirstChild("AetherIsles")
		local field = root and root:FindFirstChild(RB.FIELD)
		if field then
			for _, d in ipairs(field:GetDescendants()) do if d:IsA("BasePart") and d:GetAttribute("RiftGuardian") then guardian = d break end end
		end
		S.guardian = guardian
		if guardian and not guardian:FindFirstChild("Guardian glow") then
			pcall(function()
				local l = Instance.new("PointLight")
				l.Name = "Guardian glow"
				l.Color, l.Range, l.Brightness = T.color.aether, 28, 0.4
				l.Parent = guardian
			end)
		end
	end
	local glow = guardian and guardian:FindFirstChild("Guardian glow")
	if glow then glow.Brightness = 0.4 + 1.4 * (if r and r.phase == "active" then math.clamp(r.power / r.goal, 0, 1) else 0) end
end

-- Keystones bob and spin (nearby altars only, a reused list each frame).
local near, nearAt = {}, 0
RunService.Heartbeat:Connect(function()
	local now = os.clock()
	local pos = rootPos()
	if now - nearAt > 1 then
		nearAt = now
		table.clear(near)
		for stone in pairs(S.keystones) do if not stone.Parent then S.keystones[stone] = nil end end -- QC L7
		if pos then
			for _, base in ipairs(Tags:GetTagged("RuneAltar")) do
				if (base.Position - pos).Magnitude <= S.KEYSTONE_RANGE then
					local stone = keystoneOf(base)
					if stone then table.insert(near, stone) end
				end
			end
		end
		S.drawRift()
		S.drawChip()
		if picker.Visible and S.pickerAt and now - S.pickerAt > 30 then T.close(picker) end
	end
	if reduced() then return end
	for _, stone in ipairs(near) do
		local rec = S.dress(stone)
		local t = now + rec.phase
		pcall(function() stone.CFrame = rec.home * CFrame.new(0, math.sin(t * 1.6) * 0.25, 0) * CFrame.Angles(0, t * 0.8, 0) end)
	end
end)
workspace:GetAttributeChangedSignal("GlyphRift"):Connect(S.drawRift)
player:GetAttributeChangedSignal("RiftState"):Connect(S.drawRift)
S.drawRift()
