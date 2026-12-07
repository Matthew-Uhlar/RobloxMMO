-- Sky Surges client (StarterPlayerScripts.IsleSurges; docs/DEPTH-CONTRACT.md §63).
--   * Event HUD (§61 feature slot, Theme.hudLayout L.featureHud; claim "surge",
--     the lowest priority, so a story fight / crypt / raid / rift panel wins):
--     the surge name in its colour, the countdown (2 minutes before the start:
--     "starts in", then the time left), the server's shared bar (workspace
--     IsleSurge: progress / goal, incursion waves, the Champion), your score,
--     active minutes and tier, what the next tier needs, the region / bounty,
--     raffle tickets or lanterns. A tap asks the server for the schedule
--     (IsleActionLocal "surgeInfo"). All numbers come from Data.Surges.hudView on
--     the snapshot field `surges` and the parsed attribute, on server time.
--   * VFX (client-only, pooled, per §62 graphics tier Data.Surges.Vfx.budget):
--     lit veins / blooming heartwoods / surfacing shoals (the same SG.lit hash
--     the server pays on) get a Highlight and a sparkle emitter; Lantern Tide
--     lights fishing spots; Gale Harvest blows a wind streak around you during
--     gusts; the Sundered Champion is ringed. Reduced motion: colour only (no
--     particles, no breathing); Flashing effects off: no pulse at the champion
--     call. Phase changes fire the §50 hook IsleAmbienceCue ("surge", event, phase).
-- Nothing here grants anything: the server scores and pays.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Tags = game:GetService("CollectionService")
local Input = game:GetService("UserInputService")
local player = Players.LocalPlayer

local Data = require(ReplicatedStorage:WaitForChild("AetherData"))
local T = require(ReplicatedStorage:WaitForChild("AetherUiTheme"))
local make = T.make
local SG = Data.Surges
local V = SG.Vfx

local function channel(name)
	local existing = ReplicatedStorage:FindFirstChild(name)
	if existing then return existing end
	local created = Instance.new("BindableEvent")
	created.Name = name
	created.Parent = ReplicatedStorage
	return created
end
local actions, snapshots = channel("IsleActionLocal"), channel("IsleSnapshotLocal")
local cue = channel("IsleAmbienceCue")
local function hex(h)
	local ok, c = pcall(Color3.fromHex, tostring(h or "FFFFFF"))
	return if ok then c else Color3.new(1, 1, 1)
end
local function now()
	local ok, t = pcall(function() return workspace:GetServerTimeNow() end)
	if ok and type(t) == "number" and t > 1e9 then return t end
	return os.time()
end

local S = {state = nil, live = nil, view = nil, phase = nil, pool = {}, used = {}, emitters = {}, lights = {}, wind = nil, champ = {}}

------------------------------------------------------------------------------
-- HUD
------------------------------------------------------------------------------
local gui = T.gui(player:WaitForChild("PlayerGui"), "IsleSurges", "hud")
local hud = T.frame(gui, {name = "SurgeHud", visible = false, size = UDim2.fromOffset(300, 112), ornate = false, rimThickness = T.stroke.control, transparency = 0.08})
local accent = make("UIStroke", hud, {Name = "Accent", Color = hex(SG.COLOR), Thickness = T.stroke.hair, Transparency = 0.3})
local title = T.label(hud, {Name = "Title", Position = UDim2.fromOffset(T.space.m, 6), Size = UDim2.new(1, -92, 0, 20), Text = "SKY SURGE",
	Font = T.font.display, TextSize = T.text.display, TextColor3 = hex(SG.COLOR), TextTruncate = Enum.TextTruncate.AtEnd})
local timer = T.label(hud, {Name = "Timer", AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -T.space.m, 0, 6), Size = UDim2.fromOffset(76, 20), Text = "",
	Font = T.font.label, TextSize = T.text.label, TextXAlignment = Enum.TextXAlignment.Right})
local bar = T.bar(hud, {name = "Shared", height = 14, color = hex(SG.COLOR), position = UDim2.fromOffset(T.space.m, 30), size = UDim2.new(1, -2 * T.space.m, 0, 14),
	textSize = T.text.micro})
local mine = T.label(hud, {Name = "Mine", Position = UDim2.fromOffset(T.space.m, 48), Size = UDim2.new(1, -2 * T.space.m, 0, 18), Text = "", TextSize = T.text.small, RichText = true})
local need = T.label(hud, {Name = "Need", Position = UDim2.fromOffset(T.space.m, 66), Size = UDim2.new(1, -2 * T.space.m, 0, 18), Text = "", TextSize = T.text.small,
	TextColor3 = T.color.dim})
local where = T.label(hud, {Name = "Where", Position = UDim2.fromOffset(T.space.m, 86), Size = UDim2.new(1, -2 * T.space.m, 0, 18), Text = "", TextSize = T.text.small})
local tap = make("TextButton", hud, {Name = "Tap", BackgroundTransparency = 1, Text = "", Size = UDim2.fromScale(1, 1), ZIndex = 5})
tap.Activated:Connect(function() actions:Fire("surgeInfo") end)
S.hud = hud

function S.layout()
	local size = gui.AbsoluteSize
	local w, h = size.X, size.Y
	if w <= 0 or h <= 0 then local cam = workspace.CurrentCamera; local v = cam and cam.ViewportSize or Vector2.new(1366, 768); w, h = v.X, v.Y end
	local L = T.hudLayout(w, h, {touch = Input.TouchEnabled, lift = player:GetAttribute("IsleHudLift")})
	local f = L.featureHud
	-- Compact slot (short screens): the where row folds away.
	local height = math.min(112, f.h)
	T.place(hud, {x = f.x, y = f.y, w = f.w, h = height})
	where.Visible = height >= 108
	S.slot = f
end
gui:GetPropertyChangedSignal("AbsoluteSize"):Connect(S.layout)
player:GetAttributeChangedSignal("IsleHudLift"):Connect(S.layout)
S.layout()

local PHASE = {soon = "starts in", active = "left", champion = "left", won = "left"}
function S.draw()
	local t = now()
	local view = SG.hudView(S.state, S.live, t)
	S.view = view
	local show = view ~= nil and (S.slot == nil or (S.slot.w > 0 and S.slot.h > 0))
	T.show(hud, T.claimSlot("featureHud", "surge", show == true, player))
	if not view then return end
	local color = hex(view.color)
	title.Text = (if view.active then "" else "SOON · ") .. view.title
	title.TextColor3 = color
	accent.Color = color
	timer.Text = view.timer .. " " .. (PHASE[view.phase or ""] or (if view.active then "left" else "starts in"))
	local caption
	if view.phase == "champion" then caption = "The Sundered Champion stands!"
	elseif view.phase == "won" then caption = "Goal reached  ·  " .. view.n .. " contributing"
	elseif view.wave and view.wave > 0 then caption = "Wave " .. view.wave .. "  ·  " .. view.progress .. " / " .. view.goal
	else caption = "Server goal " .. view.progress .. " / " .. view.goal .. (if view.n > 0 then "  ·  " .. view.n .. " contributing" else "") end
	T.setProgress(bar, view.frac, caption)
	local extra = if view.tickets then "  ·  " .. view.tickets .. " ticket" .. (if view.tickets == 1 then "" else "s")
		elseif view.lanterns then "  ·  " .. view.lanterns .. " lantern" .. (if view.lanterns == 1 then "" else "s") else ""
	mine.Text = "You: <b>" .. view.score .. "</b> pts  ·  " .. view.minutes .. "/" .. SG.MINUTES .. " min  ·  " .. view.tier .. extra
	if not view.active then need.Text = "Real breaks, catches and kills only: idling earns nothing."
	elseif view.need then
		need.Text = view.need.name .. ": " .. (if view.need.points > 0 then view.need.points .. " pts" else "points done")
			.. (if view.need.minutes > 0 then "  ·  " .. view.need.minutes .. " more active min" else "")
	else need.Text = "Top tier reached: keep going for the server top 3." end
	where.Text = view.where or ""
end

------------------------------------------------------------------------------
-- VFX
------------------------------------------------------------------------------
local folder = nil
local function fxFolder()
	if folder and folder.Parent then return folder end
	folder = workspace:FindFirstChild("IsleSurgeLocal") or make("Folder", workspace, {Name = "IsleSurgeLocal"})
	return folder
end
local function isMobile() return Input.TouchEnabled and not Input.KeyboardEnabled end
local function settings()
	local reduced = T.reducedMotion(player)
	local tier = player:GetAttribute("IsleSettingGraphics")
	return V.budget(if type(tier) == "string" then tier else "High", isMobile()), V.rules(reduced, player:GetAttribute("IsleSettingFlashing"))
end
-- QC L6: pooled objects go through SG.Vfx.acquire, which rebuilds one whose
-- reparent fails (destroyed / locked) instead of erroring every scan.
local function parentTo(obj, parent)
	return pcall(function() obj.Parent = parent end)
end
local function highlight(i)
	S.maxH = math.max(S.maxH or 0, i)
	return V.acquire(S.pool, i, fxFolder(), function()
		local h = Instance.new("Highlight")
		h.Name = "SurgeGlow"
		h.DepthMode = Enum.HighlightDepthMode.Occluded
		h.Enabled = false
		return h
	end)
end
local function emitter(i, part, look, rules)
	S.maxE = math.max(S.maxE or 0, i)
	local e = V.acquire(S.emitters, i, part, function()
		local o = Instance.new("ParticleEmitter")
		o.Name = "SurgeSparkle"
		o.LightEmission, o.Rate, o.Speed = 0.8, 6, NumberRange.new(1, 2.5)
		o.Lifetime = NumberRange.new(0.6, 1.2)
		o.Size = NumberSequence.new({NumberSequenceKeypoint.new(0, 0.35), NumberSequenceKeypoint.new(1, 0)})
		return o
	end)
	if e then
		e.Color = ColorSequence.new(hex(look.particle))
		e.Enabled = rules.particles
	end
	return e
end
local function light(i, part, look)
	S.maxL = math.max(S.maxL or 0, i)
	local l = V.acquire(S.lights, i, part, function()
		local o = Instance.new("PointLight")
		o.Name = "SurgeLantern"
		o.Range, o.Brightness, o.Shadows = 14, 1.6, false
		return o
	end)
	if l then l.Color = hex(look.fill) end
	return l
end
local function clearFx(fromH, fromE, fromL)
	for i = fromH, S.maxH or 0 do local h = S.pool[i]; if h and not pcall(function() h.Enabled = false; h.Adornee = nil end) then S.pool[i] = nil end end
	for i = fromE, S.maxE or 0 do local e = S.emitters[i]; if e then pcall(function() e.Enabled = false end); if not parentTo(e, nil) then S.emitters[i] = nil end end end
	for i = fromL, S.maxL or 0 do local l = S.lights[i]; if l and not parentTo(l, nil) then S.lights[i] = nil end end
end
-- Rescan the nodes near the player (every V.SCAN s): the nearest event nodes, lit ones first.
function S.scan()
	local view = S.view
	local t = now()
	local at = SG.at(t)
	local budget, rules = settings()
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if not at.active or not root or budget.highlights <= 0 then clearFx(1, 1, 1); S.windOn(false) return end
	local e = at.event
	local look = V.Looks[e.vfx] or V.Looks.veins
	local picks = {}
	if e.family ~= "Combat" then
		for _, node in ipairs(Tags:GetTagged("AetherNode")) do
			local item = node:GetAttribute("GatherNode")
			if type(item) == "string" and Data.ResourceSkill[item] == e.skill and node:IsA("BasePart") then
				local d = (node.Position - root.Position).Magnitude
				if d <= budget.radius then
					local lit = e.kind == "lit" and SG.lit(at.k, SG.nodeKey(node.Position.X, node.Position.Z), t, e)
					if lit or e.kind == "lantern" then table.insert(picks, {node = node, d = d}) end
				end
			end
		end
	end
	table.sort(picks, function(a, b) return a.d < b.d end)
	local nh, ne, nl = 0, 0, 0
	for _, pick in ipairs(picks) do
		if nh >= budget.highlights then break end
		local h = highlight(nh + 1)
		if not h then break end
		nh += 1
		h.FillColor, h.OutlineColor = hex(look.fill), hex(look.outline)
		h.FillTransparency, h.OutlineTransparency = 0.55, 0.1
		h.Adornee = pick.node.Parent and pick.node.Parent:IsA("Model") and pick.node.Parent or pick.node
		h.Enabled = true
		if rules.particles and ne < budget.emitters and emitter(ne + 1, pick.node, look, rules) then ne += 1 end
		if look.light and nl < budget.lights and light(nl + 1, pick.node, look) then nl += 1 end
	end
	-- The Sundered Champion: ringed while it stands.
	for _, model in ipairs(Tags:GetTagged("IsleMonster")) do
		if model:GetAttribute("SurgeChampion") == true and model:GetAttribute("Dead") ~= true and nh < budget.highlights + 1 then
			local h = highlight(nh + 1)
			if not h then break end
			nh += 1
			h.FillColor, h.OutlineColor = hex(V.Looks.incursion.fill), hex(V.Looks.incursion.outline)
			h.FillTransparency, h.OutlineTransparency = 0.7, 0
			h.Adornee, h.Enabled = model, true
		end
	end
	clearFx(nh + 1, ne + 1, nl + 1)
	S.windOn(look.wind == true and rules.particles and SG.gust(t) and budget.emitters > 0, root, look)
end
function S.windOn(on, root, look)
	if not on then if S.wind then pcall(function() S.wind.Enabled = false end) end return end
	local holder = {S.wind}
	S.wind = V.acquire(holder, 1, root, function()
		local e = Instance.new("ParticleEmitter")
		e.Name = "SurgeGust"
		e.Rate, e.LightEmission = 18, 0.4
		e.Lifetime = NumberRange.new(0.8, 1.4)
		e.Speed = NumberRange.new(24, 34)
		e.SpreadAngle = Vector2.new(25, 8)
		e.Size = NumberSequence.new({NumberSequenceKeypoint.new(0, 0.12), NumberSequenceKeypoint.new(1, 0.02)})
		e.Transparency = NumberSequence.new({NumberSequenceKeypoint.new(0, 0.4), NumberSequenceKeypoint.new(1, 1)})
		return e
	end)
	if not S.wind then return end
	S.wind.Color = ColorSequence.new(hex(look.particle))
	S.wind.Enabled = true
end
-- Breathing highlights (not under reduced motion); a pulse at the champion call only with Flashing effects on.
function S.pulse(dt)
	local _, rules = settings()
	if not rules.pulse then return end
	S.clock = (S.clock or 0) + dt
	local a = 0.45 + 0.15 * math.sin(S.clock * 2 * math.pi / V.PULSE)
	for _, h in pairs(S.pool) do if h.Enabled then h.FillTransparency = a end end
end
function S.phaseChanged(live)
	local key = live and (live.k .. ":" .. live.phase) or "none"
	if key == S.phase then return end
	S.phase = key
	if live then pcall(function() cue:Fire("surge", live.e, live.phase) end) end
	local _, rules = settings()
	if live and live.phase == "champion" and rules.flash then
		T.tween(hud, {BackgroundTransparency = 0}, 0.12)
		task.delay(0.25, function() T.tween(hud, {BackgroundTransparency = 0.08}, 0.4) end)
	end
end

------------------------------------------------------------------------------
-- Wiring
------------------------------------------------------------------------------
function S.accept(snapshot)
	if type(snapshot) ~= "table" or type(snapshot.surges) ~= "table" then return end
	S.state = snapshot.surges
	S.draw()
end
snapshots.Event:Connect(S.accept)
local function onLive()
	S.live = SG.parse(workspace:GetAttribute(SG.ATTR))
	S.phaseChanged(S.live)
	S.draw()
end
workspace:GetAttributeChangedSignal(SG.ATTR):Connect(onLive)
onLive()
actions:Fire("snapshot")
task.spawn(function()
	local scanAt = 0
	while true do
		local dt = task.wait(0.5)
		pcall(S.draw)
		pcall(S.pulse, dt or 0.5)
		if os.clock() >= scanAt then scanAt = os.clock() + V.SCAN; pcall(S.scan) end
	end
end)
