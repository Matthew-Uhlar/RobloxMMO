-- The Hollow Crypts, client (StarterPlayerScripts.IsleCrypts; docs/DEPTH-CONTRACT.md §60).
-- Drawing and input only: the server's Hollow Crypts block decides everything;
-- these panels draw snapshot.crypts and snapshot.depth.equipment.
--   * Crypt HUD: the six Wardens (laid-to-rest pips), the run timer, the
--     chest preview (points / rolls), the fight line (Warden health, phase,
--     stance) or the tunnel map (5x5 rooms, this room's doors, the chest at
--     the heart) and Leave.
--   * Seal puzzle: the sealed door's riddle and its three rune options
--     (cryptDoor "<dir>:<n>"; the server holds the answer).
--   * Chest reward screen: every item of the last chest (procedural icons),
--     rolls, Wardens credited, damage, and the rare piece if one dropped.
--   * Set-bonus tooltip: a chip naming the crypt set you wear (n / 4); hover or
--     tap it for the 4-piece effect, the bonus stats, each piece (worn
--     condition) and the repair price.
--   * Crypt dressing: chambers and tunnel rooms (CryptChamber / CryptTunnel)
--     get client-local wall panels, alcoves and candles (no server parts);
--     forged pieces (RuinColumn / Torch shapes) are local parts too.
-- Every verb goes through the atlas relay (IsleActionLocal).
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local player = Players.LocalPlayer

local Data = require(ReplicatedStorage:WaitForChild("AetherData"))
local T = require(ReplicatedStorage:WaitForChild("AetherUiTheme"))
local CR = Data.Crypts
local make = T.make

local function channel(name)
	local existing = ReplicatedStorage:FindFirstChild(name)
	if existing then return existing end
	local created = Instance.new("BindableEvent")
	created.Name = name
	created.Parent = ReplicatedStorage
	return created
end
local actions, snapshots = channel("IsleActionLocal"), channel("IsleSnapshotLocal")
local function send(verb, item) actions:Fire(verb, item) end
local function tbl(v) return if type(v) == "table" then v else {} end
local function num(v, d) return if type(v) == "number" and v == v then v else d end

local S = {crypts = nil, at = os.clock(), equipment = {}, items = {}}
local View = {}

local gui = make("ScreenGui", player:WaitForChild("PlayerGui"), {Name = "IsleCrypts", ResetOnSpawn = false, DisplayOrder = 11,
	ZIndexBehavior = Enum.ZIndexBehavior.Sibling, IgnoreGuiInset = false})
local scales = {}
local function rescale()
	local camera = workspace.CurrentCamera
	local size = camera and camera.ViewportSize or Vector2.new(1280, 720)
	local s = math.clamp(math.min(size.X / 640, size.Y / 480), 0.55, 1)
	for _, u in ipairs(scales) do u.Scale = s end
end

------------------------------------------------------------------------------
-- Pure helpers (tested headless by verify-crypts).
------------------------------------------------------------------------------
function View.clock(seconds)
	seconds = math.max(0, math.floor(num(seconds, 0)))
	local h = seconds // 3600
	if h > 0 then return string.format("%d:%02d:%02d", h, (seconds // 60) % 60, seconds % 60) end
	return string.format("%d:%02d", seconds // 60, seconds % 60)
end
-- The crypt set worn (the set with most pieces equipped): {setId, warden, count, pieces = {{id, slot, worn?}}}.
function View.wornSet(equipment)
	local counts, pieces = {}, {}
	for _, slot in ipairs(CR.SLOTS) do
		local id = tbl(equipment)[slot]
		local info = type(id) == "string" and CR.PieceOf[id]
		if info then
			local setId = CR.Sets[info.warden].id
			counts[setId] = (counts[setId] or 0) + 1
			pieces[setId] = pieces[setId] or {}
			table.insert(pieces[setId], {id = id, slot = slot, worn = id == info.worn})
		end
	end
	local best, n = nil, 0
	for setId, c in pairs(counts) do if c > n or (c == n and best and setId < best) then best, n = setId, c end end
	if not best then return nil end
	return {setId = best, warden = CR.SetOf[best], count = n, pieces = pieces[best]}
end
-- Tooltip lines for a crypt set: title, effect, bonus, pieces (owned ✓ / worn condition).
function View.setTooltip(setId, equipment, worn)
	local warden = CR.SetOf[setId]
	if not warden then return {} end
	local set = CR.Sets[warden]
	local have = View.wornSet(equipment)
	local n = if have and have.setId == setId then have.count else 0
	local lines = {set.name .. "  (" .. n .. " / 4)", set.effect.name .. ": " .. set.effect.text, "Bonus: " .. tostring(Data.Sets[setId].text:match("%. (.+)$") or "")}
	for _, slot in ipairs(CR.SLOTS) do
		local id, name = set.pieces[slot][1], set.pieces[slot][2]
		local on = tbl(equipment)[slot] == id or tbl(equipment)[slot] == id .. "Worn"
		local w = tbl(worn)[id .. "Worn"]
		-- QC M2: the repair price is shown per copy (and the copies it covers).
		table.insert(lines, (if on then "✓ " else "· ") .. name .. (if w then "  (worn " .. tostring(w.condition) .. ", repair " .. tostring(w.each or w.coins) .. " coins + "
			.. tostring(w.eachDust or w.dust) .. " Gravedust per copy" .. (if num(w.count, 1) > 1 then ", " .. tostring(w.count) .. " copies" else "") .. ")" else ""))
	end
	if n >= 4 then table.insert(lines, "Set effect ACTIVE") end
	return lines
end
-- Map cell -> row, column, and the room glyph colours for the tunnel map.
function View.mapCells(here)
	local out = {}
	local grid = num(tbl(here).grid, CR.GRID)
	for cell = 1, grid * grid do
		local r, c = CR.cellRC(cell)
		out[cell] = {row = r, col = c, current = cell == tbl(here).cell, chest = cell == CR.CHEST_CELL}
	end
	return out
end
-- The chest rows to draw, unique first then by value.
function View.rewardRows(reward)
	local rows = {}
	for id, n in pairs(tbl(tbl(reward).items)) do
		local def = Data.Items[id]
		if def then table.insert(rows, {id = id, count = n, unique = id == tbl(reward).unique, value = (def.value or 0) * n}) end
	end
	table.sort(rows, function(a, b)
		if a.unique ~= b.unique then return a.unique end
		if a.value ~= b.value then return a.value > b.value end
		return a.id < b.id
	end)
	return rows
end

------------------------------------------------------------------------------
-- Crypt HUD.
------------------------------------------------------------------------------
local hud, hudBody = T.frame(gui, {name = "CryptHud", title = "THE HOLLOW CRYPTS", size = UDim2.fromOffset(300, 176),
	anchor = Vector2.new(0, 0), position = UDim2.new(0, 12, 0, 150), visible = false})
table.insert(scales, make("UIScale", hud, {}))
local pips = {}
for i, id in ipairs(CR.Order) do
	local w = CR.Wardens[id]
	local pip = make("Frame", hudBody, {Name = "Pip" .. id, Position = UDim2.fromOffset(12 + (i - 1) * 46, 6), Size = UDim2.fromOffset(40, 40),
		BackgroundColor3 = T.color.inset, BorderSizePixel = 0})
	T.corner(pip, 6)
	make("UIStroke", pip, {Color = Color3.fromHex(w.color), Thickness = 1.5})
	T.label(pip, {Name = "Short", Text = w.short, Size = UDim2.fromScale(1, 1), TextSize = T.text.micro, Font = T.font.label, TextXAlignment = Enum.TextXAlignment.Center})
	pips[id] = pip
end
local timer = T.label(hudBody, {Name = "RunTimer", Position = UDim2.fromOffset(12, 52), Size = UDim2.fromOffset(140, 20), Text = "", Font = T.font.heading, TextColor3 = T.color.gold})
local preview = T.label(hudBody, {Name = "ChestPreview", Position = UDim2.fromOffset(150, 52), Size = UDim2.fromOffset(140, 20), Text = "", TextSize = T.text.small, TextColor3 = T.color.dim,
	TextXAlignment = Enum.TextXAlignment.Right})
local line = T.label(hudBody, {Name = "StateLine", Position = UDim2.fromOffset(12, 74), Size = UDim2.new(1, -24, 0, 34), Text = "", TextWrapped = true, TextSize = T.text.small})
local barBack = make("Frame", hudBody, {Name = "WardenHealth", Position = UDim2.fromOffset(12, 110), Size = UDim2.new(1, -24, 0, 10), BackgroundColor3 = T.color.inset, BorderSizePixel = 0, Visible = false})
T.corner(barBack, 4)
local barFill = make("Frame", barBack, {Name = "Fill", Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.fromRGB(232, 96, 86), BorderSizePixel = 0})
T.corner(barFill, 4)
local leaveButton = T.button(hudBody, "Leave crypt", {name = "LeaveCrypt", tone = "danger", position = UDim2.new(1, -112, 0, 118), size = UDim2.fromOffset(100, 26), textSize = 11})
leaveButton.Activated:Connect(function() send("cryptLeave", nil) end)
-- Tunnel map (5x5): the current room, the chest at the heart.
local map = make("Frame", hudBody, {Name = "TunnelMap", Position = UDim2.fromOffset(12, 108), Size = UDim2.fromOffset(60, 60), BackgroundTransparency = 1, Visible = false})
local mapCells = {}
for cell = 1, CR.GRID * CR.GRID do
	local r, c = CR.cellRC(cell)
	local sq = make("Frame", map, {Name = "Cell" .. cell, Position = UDim2.fromOffset((c - 1) * 12, (r - 1) * 12), Size = UDim2.fromOffset(10, 10),
		BackgroundColor3 = T.color.inset, BorderSizePixel = 0})
	T.corner(sq, 2)
	mapCells[cell] = sq
end
local doorButtons = {}
for i, dir in ipairs(CR.DIR_ORDER) do
	local b = T.button(hudBody, dir, {name = "Door" .. dir, tone = "ghost", textSize = 11, position = UDim2.fromOffset(84 + (i - 1) * 26, 120), size = UDim2.fromOffset(24, 24)})
	b.Activated:Connect(function() send("cryptDoor", dir) end)
	doorButtons[dir] = b
end

------------------------------------------------------------------------------
-- Seal puzzle.
------------------------------------------------------------------------------
local puzzle, puzzleBody = T.frame(gui, {name = "CryptSeal", title = "SEALED DOOR", size = UDim2.fromOffset(380, 150),
	anchor = Vector2.new(0.5, 0.5), position = UDim2.fromScale(0.5, 0.42), visible = false})
table.insert(scales, make("UIScale", puzzle, {}))
local puzzleText = T.label(puzzleBody, {Name = "Riddle", Position = UDim2.fromOffset(14, 4), Size = UDim2.new(1, -28, 0, 44), TextWrapped = true, Text = ""})
local optionButtons = {}
for i = 1, 3 do
	local b = T.button(puzzleBody, "", {name = "SealOption" .. i, tone = "primary", textSize = 12, position = UDim2.fromOffset(14 + (i - 1) * 120, 56), size = UDim2.fromOffset(112, 34)})
	b.Activated:Connect(function()
		local here = tbl(tbl(S.crypts).here)
		local pz = here.puzzle
		if type(pz) == "table" and type(pz.dir) == "string" then send("cryptDoor", pz.dir .. ":" .. i) end
	end)
	optionButtons[i] = b
end

------------------------------------------------------------------------------
-- Chest reward screen.
------------------------------------------------------------------------------
local reward, rewardBody = T.frame(gui, {name = "CryptChest", title = "BARROW CHEST", size = UDim2.fromOffset(420, 300),
	anchor = Vector2.new(0.5, 0.5), position = UDim2.fromScale(0.5, 0.5), visible = false})
table.insert(scales, make("UIScale", reward, {}))
local rewardSummary = T.label(rewardBody, {Name = "Summary", Position = UDim2.fromOffset(14, 4), Size = UDim2.new(1, -28, 0, 36), TextWrapped = true, Text = ""})
local rewardGrid = make("Frame", rewardBody, {Name = "Loot", Position = UDim2.fromOffset(14, 44), Size = UDim2.new(1, -28, 0, 190), BackgroundTransparency = 1})
make("UIGridLayout", rewardGrid, {CellSize = UDim2.fromOffset(84, 92), CellPadding = UDim2.fromOffset(8, 8), SortOrder = Enum.SortOrder.LayoutOrder})
local rewardClose = T.button(rewardBody, "Close", {name = "CloseChest", tone = "primary", anchor = Vector2.new(0.5, 0), position = UDim2.new(0.5, 0, 1, -42), size = UDim2.fromOffset(140, 32)})
rewardClose.Activated:Connect(function() reward.Visible = false end)
function View.showReward(r)
	for _, child in ipairs(rewardGrid:GetChildren()) do if child:IsA("GuiObject") then child:Destroy() end end
	local credited = num(r.credited, 0)
	rewardSummary.Text = num(r.rolls, 0) .. " rolls  ·  " .. credited .. " / " .. #CR.Order .. " Wardens laid to rest  ·  " .. T.commas(num(r.damage, 0)) .. " damage"
		.. "  ·  " .. View.clock(r.seconds)
	for i, row in ipairs(View.rewardRows(r)) do
		local def = Data.Items[row.id]
		local cellFrame = make("Frame", rewardGrid, {Name = "Loot_" .. row.id, LayoutOrder = i, BackgroundColor3 = if row.unique then Color3.fromRGB(70, 40, 90) else T.color.inset, BorderSizePixel = 0})
		T.corner(cellFrame, 6)
		if row.unique then make("UIStroke", cellFrame, {Color = T.rarity(def.rarity).color, Thickness = 2}) end
		pcall(function()
			local icon = T.icon(cellFrame, def, 48)
			icon.Position = UDim2.fromOffset(18, 6)
		end)
		T.label(cellFrame, {Name = "Count", Position = UDim2.fromOffset(4, 56), Size = UDim2.new(1, -8, 0, 14), Text = row.count .. "×", TextSize = T.text.micro,
			TextXAlignment = Enum.TextXAlignment.Center})
		T.label(cellFrame, {Name = "Name", Position = UDim2.fromOffset(4, 70), Size = UDim2.new(1, -8, 0, 18), Text = def.name, TextSize = T.text.micro, TextTruncate = Enum.TextTruncate.AtEnd,
			TextXAlignment = Enum.TextXAlignment.Center, TextColor3 = T.rarity(def.rarity).color})
	end
	reward.Visible = true
end

------------------------------------------------------------------------------
-- Set-bonus chip and tooltip.
------------------------------------------------------------------------------
local chip = T.button(gui, "", {name = "CryptSetChip", tone = "ghost", textSize = 11, position = UDim2.new(0, 12, 0, 330), size = UDim2.fromOffset(200, 26)})
chip.Visible = false
table.insert(scales, make("UIScale", chip, {}))
local tip, tipBody = T.frame(gui, {name = "CryptSetTooltip", size = UDim2.fromOffset(320, 170), position = UDim2.new(0, 12, 0, 360), visible = false})
local tipText = T.label(tipBody, {Name = "Lines", Position = UDim2.fromOffset(12, 8), Size = UDim2.new(1, -24, 1, -16), TextWrapped = true, Text = "",
	TextYAlignment = Enum.TextYAlignment.Top, TextSize = T.text.small, RichText = false})
local function drawTip()
	local set = View.wornSet(S.equipment)
	if not set then tip.Visible = false return end
	tipText.Text = table.concat(View.setTooltip(set.setId, S.equipment, tbl(S.crypts).worn), "\n")
end
chip.MouseEnter:Connect(function() drawTip(); tip.Visible = chip.Visible end)
chip.MouseLeave:Connect(function() tip.Visible = false end)
chip.Activated:Connect(function() drawTip(); tip.Visible = not tip.Visible and chip.Visible end)

------------------------------------------------------------------------------
-- Drawing.
------------------------------------------------------------------------------
local function onIsle()
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if not root then return false end
	local d = root.Position - Vector3.new(CR.ISLE.x, CR.ISLE.y, CR.ISLE.z)
	return Vector3.new(d.X, 0, d.Z).Magnitude <= CR.ISLE.radius + 40
end
local function draw()
	local c = S.crypts
	local set = View.wornSet(S.equipment)
	chip.Visible = set ~= nil
	if set then
		local s = CR.Sets[set.warden]
		chip.Text = s.name .. "  " .. set.count .. " / 4" .. (if set.count >= 4 then "  ✦" else "")
	else
		tip.Visible = false
	end
	if type(c) ~= "table" then hud.Visible = false; puzzle.Visible = false return end
	local run, here = c.run, c.here
	hud.Visible = here ~= nil or (run ~= nil and onIsle())
	local credited = {}
	for _, id in ipairs(tbl(tbl(run).credited)) do credited[id] = true end
	for id, pip in pairs(pips) do
		pip.BackgroundColor3 = if credited[id] then Color3.fromHex(CR.Wardens[id].color) else T.color.inset
		pip.BackgroundTransparency = if credited[id] then 0.15 else 0
	end
	if run then
		timer.Text = "⏱ " .. View.clock(num(run.elapsed, 0) + (os.clock() - S.at))
		preview.Text = num(run.count, 0) .. "/" .. #CR.Order .. "  ·  " .. num(run.rolls, 0) .. " rolls"
	else
		timer.Text, preview.Text = "", ""
	end
	leaveButton.Visible = here ~= nil
	barBack.Visible = false
	map.Visible = false
	for _, b in pairs(doorButtons) do b.Visible = false end
	if type(here) == "table" then
		local w = CR.Wardens[here.warden]
		if here.state == "warmup" then
			line.Text = (if w then w.short else "The Warden") .. " stirs... rising in " .. math.max(0, math.ceil(num(here.riseIn, 0) - (os.clock() - S.at))) .. "s"
		elseif here.state == "live" then
			line.Text = (if w then w.name else "") .. (if here.phase then "  ·  " .. tostring(here.phase) else "") .. (if here.style then "  ·  " .. tostring(here.style) else "")
			if num(here.maxHp, 0) > 0 then
				barBack.Visible = true
				barFill.Size = UDim2.fromScale(math.clamp(num(here.hp, 0) / here.maxHp, 0, 1), 1)
			end
		elseif here.kind == "tunnel" then
			line.Text = if here.chest then "The chest room. Open the chest." else "Tunnel room " .. tostring(here.cell) .. ". Find the heart of the barrows."
			map.Visible = true
			for cell, info in pairs(View.mapCells(here)) do
				local sq = mapCells[cell]
				if sq then sq.BackgroundColor3 = if info.current then T.color.gold elseif info.chest then Color3.fromRGB(155, 107, 201) else T.color.inset end
			end
			for dir, state in pairs(tbl(here.doors)) do
				local b = doorButtons[dir]
				if b then
					b.Visible = state ~= "wall"
					b.Text = if state == "sealed" then dir .. "✦" else dir
				end
			end
		end
	elseif run then
		line.Text = if run.found then "The tunnel lies under " .. tostring(run.hidden) .. "'s mound." else "Dig the mounds. One hides the tunnel."
	else
		line.Text = ""
	end
	local pz = type(here) == "table" and here.puzzle
	if type(pz) == "table" then
		puzzle.Visible = true
		puzzleText.Text = tostring(pz.prompt)
		for i, b in ipairs(optionButtons) do
			local label = tbl(pz.options)[i]
			b.Visible = label ~= nil
			b.Text = tostring(label or "")
		end
	else
		puzzle.Visible = false
	end
end
View.draw = draw

------------------------------------------------------------------------------
-- Crypt dressing (client-local; no server parts): wall panels with alcoves,
-- candles and forged pillars around each chamber / tunnel room.
------------------------------------------------------------------------------
local dressed = {}
local function dress(model)
	if dressed[model] or not model:IsA("Model") then return end
	local warden = model:GetAttribute("CryptChamber") or model:GetAttribute("CryptTunnel")
	local def = CR.warden(warden)
	local floor = model:FindFirstChild("Crypt floor")
	if not def or not floor then return end
	dressed[model] = true
	local folder = Instance.new("Folder")
	folder.Name = "CryptDressing"
	local center = floor.Position + Vector3.new(0, 1, 0)
	local H = CR.ARENA_HALF
	local stone = Color3.fromHex(def.arenaColor):Lerp(Color3.fromHex("6E665C"), 0.45)
	local function piece(name, size, cf, color, material, shape)
		local p = Instance.new("Part")
		p.Name, p.Size, p.CFrame, p.Color, p.Material = name, size, cf, color, material
		p.Anchored, p.CanCollide, p.CanQuery, p.CastShadow = true, false, false, false
		if shape then p:SetAttribute("Shape", shape); p:SetAttribute("Tint", Color3.fromHex(def.color)) end
		p.Parent = folder
		return p
	end
	for side = 1, 4 do
		local a = (side - 1) * math.pi / 2
		local out = Vector3.new(math.cos(a), 0, math.sin(a))
		local cf = CFrame.lookAt(center + out * (H + 0.8) + Vector3.new(0, 9, 0), center + Vector3.new(0, 9, 0))
		piece("Crypt wall", Vector3.new(H * 2 + 2, 18, 1.6), cf, stone, Enum.Material.Slate)
		for k = -1, 1, 2 do
			piece("Wall rib", Vector3.new(1.4, 18, 1.2), cf * CFrame.new(k * H * 0.55, 0, -1), stone:Lerp(Color3.new(0, 0, 0), 0.25), Enum.Material.Cobblestone)
			local candle = piece("Alcove candle", Vector3.new(0.5, 1.1, 0.5), cf * CFrame.new(k * H * 0.28, -3, -1.2), Color3.fromHex("F2E6C8"), Enum.Material.SmoothPlastic)
			local flame = piece("Candle flame", Vector3.new(0.35, 0.5, 0.35), candle.CFrame * CFrame.new(0, 0.8, 0), Color3.fromHex("FFC46B"), Enum.Material.Neon)
			flame.Shape = Enum.PartType.Ball
		end
	end
	for i = 1, 4 do
		local a = (i - 0.5) * math.pi / 2
		piece("Crypt torch", Vector3.new(1.2, 4.2, 1.2), CFrame.new(center + Vector3.new(math.cos(a) * (H - 2.5), 2.1, math.sin(a) * (H - 2.5))), stone, Enum.Material.Slate, "Torch")
	end
	local light = Instance.new("PointLight")
	light.Color, light.Brightness, light.Range = Color3.fromHex(def.color):Lerp(Color3.fromHex("FFC46B"), 0.5), 1.2, 40
	light.Parent = piece("Crypt glow", Vector3.new(1, 1, 1), CFrame.new(center + Vector3.new(0, 14, 0)), stone, Enum.Material.SmoothPlastic)
	folder:FindFirstChild("Crypt glow").Transparency = 1
	folder.Parent = model
	model.AncestryChanged:Connect(function(_, parent) if parent == nil then dressed[model] = nil end end)
end
View.dress = dress
local function watchInstances(root)
	for _, child in ipairs(root:GetChildren()) do task.defer(dress, child) end
	root.ChildAdded:Connect(function(child) task.delay(0.1, dress, child) end)
end

if __CryptClientHarness then
	__CryptClientHarness(View, {hud = hud, puzzle = puzzle, reward = reward, chip = chip, tip = tip, tipText = tipText, pips = pips, line = line,
		optionButtons = optionButtons, doorButtons = doorButtons, rewardGrid = rewardGrid, map = map, S = S})
	return
end

snapshots.Event:Connect(function(snap)
	if type(snap) ~= "table" then return end
	if type(snap.crypts) == "table" then
		S.crypts, S.at = snap.crypts, os.clock()
		if type(snap.crypts.reward) == "table" then pcall(View.showReward, snap.crypts.reward) end
	end
	if type(snap.depth) == "table" and type(snap.depth.equipment) == "table" then S.equipment = snap.depth.equipment end
	pcall(draw)
end)
task.spawn(function()
	while true do
		task.wait(0.5)
		if S.crypts then pcall(draw) end
	end
end)
task.spawn(function()
	local root = workspace:WaitForChild("CryptInstances", 120)
	if root then watchInstances(root) end
end)
local cameraConn = nil
local function watchCamera()
	if cameraConn then cameraConn:Disconnect(); cameraConn = nil end
	local camera = workspace.CurrentCamera
	if camera then cameraConn = camera:GetPropertyChangedSignal("ViewportSize"):Connect(rescale) end
	rescale()
end
workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(watchCamera)
watchCamera()
