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

local gui = T.gui(player:WaitForChild("PlayerGui"), "IsleCrypts", "panel") -- §61: shared ScreenGui defaults (DisplayOrder 11)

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
-- Crypt HUD (§61: the shared feature slot, Theme.hudLayout L.featureHud; a
-- compact 200 px card on phones with 44 px door / leave buttons).
------------------------------------------------------------------------------
local hud, hudBody = T.frame(gui, {name = "CryptHud", title = "THE HOLLOW CRYPTS", size = UDim2.fromOffset(300, 176), visible = false})
local hudTitle = hud:FindFirstChild("Header")
local pips = {}
for _, id in ipairs(CR.Order) do
	local w = CR.Wardens[id]
	local pip = make("Frame", hudBody, {Name = "Pip" .. id, Size = UDim2.fromOffset(40, 40), BackgroundColor3 = T.color.inset, BorderSizePixel = 0})
	T.corner(pip, T.radius.card)
	make("UIStroke", pip, {Color = Color3.fromHex(w.color), Thickness = T.stroke.control})
	T.label(pip, {Name = "Short", Text = w.short, Size = UDim2.fromScale(1, 1), TextSize = T.text.small, Font = T.font.label, TextXAlignment = Enum.TextXAlignment.Center})
	-- Laid to rest: a tick as well as the fill (never the hue alone); §65: a corner
	-- badge riding 4 px outside the pip, clear of the name on the compact pips.
	T.label(pip, {Name = "Rest", Text = "✓", AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, 4, 0, -4), Size = UDim2.fromOffset(12, 12), TextSize = T.text.micro,
		Font = T.font.heading, TextColor3 = T.color.mint, TextXAlignment = Enum.TextXAlignment.Center, Visible = false})
	pips[id] = pip
end
local timer = T.label(hudBody, {Name = "RunTimer", Size = UDim2.fromOffset(140, 18), Text = "", Font = T.font.heading, TextColor3 = T.color.gold})
local preview = T.label(hudBody, {Name = "ChestPreview", Size = UDim2.fromOffset(140, 18), Text = "", TextSize = T.text.small, TextColor3 = T.color.dim,
	TextXAlignment = Enum.TextXAlignment.Right})
local line = T.label(hudBody, {Name = "StateLine", Size = UDim2.new(1, -24, 0, 34), Text = "", TextWrapped = true, TextSize = T.text.small})
local healthBar = T.bar(hudBody, {name = "WardenHealth", height = 10, color = T.color.foe})
healthBar.Visible = false
local leaveButton = T.button(hudBody, "Leave crypt", {name = "LeaveCrypt", tone = "danger", textSize = T.text.small})
-- Tunnel map (5x5): the current room, the chest at the heart.
local map = make("Frame", hudBody, {Name = "TunnelMap", BackgroundTransparency = 1, Visible = false})
local mapCells = {}
for cell = 1, CR.GRID * CR.GRID do
	local sq = make("Frame", map, {Name = "Cell" .. cell, BackgroundColor3 = T.color.inset, BorderSizePixel = 0})
	T.corner(sq, 2)
	mapCells[cell] = sq
end
local doorButtons = {}
for _, dir in ipairs(CR.DIR_ORDER) do
	local b = T.button(hudBody, dir, {name = "Door" .. dir, tone = "ghost", textSize = T.text.small})
	b.Activated:Connect(function() send("cryptDoor", dir) end)
	doorButtons[dir] = b
end
-- §61: leaving mid-run asks first (the run's credit stays with the Wardens already laid to rest).
local leaveConfirm = T.confirm(gui, {name = "LeaveCryptConfirm", title = "LEAVE THE CRYPT?", danger = true, confirm = "Leave", cancel = "Stay",
	text = "You return to the barrows. Wardens already laid to rest keep their credit for this run.", onConfirm = function() send("cryptLeave", nil) end})
leaveButton.Activated:Connect(function() leaveConfirm.show() end)
-- Places every HUD piece for the slot (desktop card or compact phone card).
local function layoutHud(L)
	local slot = L.featureHud
	T.place(hud, slot)
	local compact = slot.compact == true or slot.dense == true or slot.h < 170 -- phones, or a short window trimmed by the chat row
	S.compactHud = compact
	leaveButton.Text = if compact then "Leave" else "Leave crypt"
	local tunnel = map.Visible
	if hudTitle then hudTitle.Visible = not compact end
	hudBody.Position = UDim2.fromOffset(0, if compact then 0 else 28)
	hudBody.Size = UDim2.new(1, 0, 1, if compact then 0 else -28)
	local pad = if compact then T.space.s else T.space.m
	local pipSize = if compact then math.min(26, math.floor((slot.w - 2 * pad - (#CR.Order - 1) * 2) / #CR.Order)) else 40
	local gap = math.floor((slot.w - 2 * pad - #CR.Order * pipSize) / math.max(1, #CR.Order - 1))
	local y = if compact then 6 else T.space.s
	for i, id in ipairs(CR.Order) do
		local pip = pips[id]
		pip.Visible = not (compact and tunnel)
		pip.Size = UDim2.fromOffset(pipSize, pipSize)
		pip.Position = UDim2.fromOffset(pad + (i - 1) * (pipSize + gap), y)
		local short = CR.Wardens[id].short
		local label = pip:FindFirstChild("Short")
		label.Text = if pipSize < 22 then string.sub(short, 1, 1) elseif compact then string.sub(short, 1, 3) else short
		label.TextSize = if compact then T.textFloor(true) else T.text.small
		label:SetAttribute("BaseTextSize", label.TextSize)
	end
	if not (compact and tunnel) then y += pipSize + (if compact then T.space.xs else T.space.xxs) end
	local half = math.floor((slot.w - 2 * pad) / 2)
	timer.Position, timer.Size = UDim2.fromOffset(pad, y), UDim2.fromOffset(half, 18)
	preview.Position, preview.Size = UDim2.fromOffset(pad + half, y), UDim2.fromOffset(half, 18)
	y += 20
	local button = if L.touch then T.space.touch else 28
	if tunnel then
		local cell = if compact then 8 else 10
		local step = cell + 2
		line.Visible = not compact
		line.Position, line.Size = UDim2.fromOffset(pad, y), UDim2.new(1, -2 * pad, 0, 30)
		local top = if compact then y else y + 32
		map.Position, map.Size = UDim2.fromOffset(pad, top), UDim2.fromOffset(CR.GRID * step, CR.GRID * step)
		for c, sq in pairs(mapCells) do
			local r, col = CR.cellRC(c)
			sq.Position, sq.Size = UDim2.fromOffset((col - 1) * step, (r - 1) * step), UDim2.fromOffset(cell, cell)
		end
		-- Doors: a 2 x 2 pad beside the map; Leave under the map.
		local dx = pad + CR.GRID * step + T.space.s
		local size = if compact then T.space.touch else math.max(button, 30)
		for i, dir in ipairs(CR.DIR_ORDER) do
			local b = doorButtons[dir]
			local r, c = (i - 1) // 2, (i - 1) % 2
			b.Position, b.Size = UDim2.fromOffset(dx + c * (size + T.space.xs), top + r * (size + T.space.xs)), UDim2.fromOffset(size, size)
		end
		local lw = if compact then CR.GRID * step else 110
		leaveButton.Position = if compact then UDim2.fromOffset(pad, top + CR.GRID * step + T.space.xs) else UDim2.new(1, -pad - lw, 0, top)
		leaveButton.Size = UDim2.fromOffset(lw, if compact then math.min(button, slot.h - (top + CR.GRID * step + T.space.xs) - 4) else button)
	else
		line.Visible = true
		local oneLine = compact or L.touch -- touch: one line, so the 44 px Leave fits under the bar
		line.Position, line.Size = UDim2.fromOffset(pad, y), UDim2.new(1, -2 * pad, 0, if oneLine then 16 else 30)
		line.TextWrapped = not oneLine
		y += if oneLine then 18 else 32
		healthBar.Position, healthBar.Size = UDim2.fromOffset(pad, y), UDim2.new(1, -2 * pad, 0, if compact then 8 else 10)
		y += if compact then 12 else 14
		local lw = if compact then 96 else 110
		leaveButton.AnchorPoint = Vector2.zero
		leaveButton.Position = UDim2.new(1, -pad - lw, 0, math.min(y, slot.h - (if compact then 0 else 28) - button - 4))
		leaveButton.Size = UDim2.fromOffset(lw, button)
	end
end

------------------------------------------------------------------------------
-- Seal puzzle (a centred card; 44 px options on touch).
------------------------------------------------------------------------------
local puzzle, puzzleBody = T.frame(gui, {name = "CryptSeal", title = "SEALED DOOR", size = UDim2.fromOffset(372, 156),
	anchor = Vector2.new(0.5, 0.5), position = UDim2.fromScale(0.5, 0.42), visible = false})
T.fit(puzzle)
puzzle.ZIndex = 5
local puzzleText = T.label(puzzleBody, {Name = "Riddle", Position = UDim2.fromOffset(T.space.l, T.space.xs), Size = UDim2.new(1, -2 * T.space.l, 0, 44), TextWrapped = true, Text = "",
	TextTruncate = Enum.TextTruncate.None})
local optionButtons = {}
for i = 1, 3 do
	local b = T.button(puzzleBody, "", {name = "SealOption" .. i, tone = "primary", textSize = T.text.label, position = UDim2.fromOffset(T.space.l + (i - 1) * 118, 56), size = UDim2.fromOffset(110, 44)})
	b.Activated:Connect(function()
		local here = tbl(tbl(S.crypts).here)
		local pz = here.puzzle
		if type(pz) == "table" and type(pz.dir) == "string" then send("cryptDoor", pz.dir .. ":" .. i) end
	end)
	optionButtons[i] = b
end

------------------------------------------------------------------------------
-- Chest reward screen (§61: count-ups, rarity pips, the unique's shimmer and
-- the item tooltip with the §34 footer on every cell).
------------------------------------------------------------------------------
local reward, rewardBody = T.frame(gui, {name = "CryptChest", title = "BARROW CHEST", size = UDim2.fromOffset(420, 312),
	anchor = Vector2.new(0.5, 0.5), position = UDim2.fromScale(0.5, 0.5), visible = false})
T.fit(reward)
reward.ZIndex = 5 -- over the HUD card and the set chip (same gui)
local rewardSummary = T.label(rewardBody, {Name = "Summary", Position = UDim2.fromOffset(T.space.l, T.space.xs), Size = UDim2.new(1, -2 * T.space.l, 0, 36), TextWrapped = true, Text = "",
	TextTruncate = Enum.TextTruncate.None})
local rewardGrid = make("ScrollingFrame", rewardBody, {Name = "Loot", Position = UDim2.fromOffset(T.space.l, 44), Size = UDim2.new(1, -2 * T.space.l, 0, 188), BackgroundTransparency = 1,
	BorderSizePixel = 0, ScrollBarThickness = 4, ScrollBarImageColor3 = T.color.frame, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y})
make("UIGridLayout", rewardGrid, {CellSize = UDim2.fromOffset(84, 92), CellPadding = UDim2.fromOffset(T.space.s, T.space.s), SortOrder = Enum.SortOrder.LayoutOrder})
local rewardClose = T.button(rewardBody, "Close", {name = "CloseChest", tone = "primary", anchor = Vector2.new(0.5, 1), position = UDim2.new(0.5, 0, 1, -T.space.m), size = UDim2.fromOffset(140, 44)})
rewardClose.Activated:Connect(function() T.close(reward) end)
function View.showReward(r)
	local shared = gui:FindFirstChild("Tooltip")
	if shared then shared.Visible = false end -- QC M1: the cells it described are going
	T.releaseIcons(rewardGrid)
	for _, child in ipairs(rewardGrid:GetChildren()) do if child:IsA("GuiObject") then child:Destroy() end end
	local credited = num(r.credited, 0)
	local tail = "  ·  " .. credited .. " / " .. #CR.Order .. " Wardens laid to rest  ·  "
	local function summary(damage) return num(r.rolls, 0) .. " rolls" .. tail .. T.commas(damage) .. " damage  ·  " .. View.clock(r.seconds) end
	rewardSummary.Text = summary(num(r.damage, 0))
	T.countUp(rewardSummary, num(r.damage, 0), summary)
	for i, row in ipairs(View.rewardRows(r)) do
		local def = Data.Items[row.id]
		local rarity = T.rarity(def.rarity)
		local cellFrame = make("Frame", rewardGrid, {Name = "Loot_" .. row.id, LayoutOrder = i, Active = true,
			BackgroundColor3 = if row.unique then T.color.uniqueWell else T.color.inset, BorderSizePixel = 0})
		T.corner(cellFrame, T.radius.card)
		make("UIStroke", cellFrame, {Name = "Rarity", Color = rarity.frameColor, Thickness = if row.unique then T.stroke.accent else T.stroke.hair,
			Transparency = if row.unique or rarity.rank > 2 then 0 else 0.5})
		pcall(function()
			local icon = T.icon(cellFrame, def, 48)
			icon.Position = UDim2.new(0.5, 0, 0, 30) -- icons are centre-anchored
		end)
		local count = T.label(cellFrame, {Name = "Count", Position = UDim2.fromOffset(4, 56), Size = UDim2.new(1, -8, 0, 14), Text = "", TextSize = T.text.small, Font = T.font.label,
			TextXAlignment = Enum.TextXAlignment.Center})
		T.countUp(count, row.count, function(n) return T.commas(n) .. "×" end)
		T.label(cellFrame, {Name = "Name", Position = UDim2.fromOffset(4, 71), Size = UDim2.new(1, -8, 0, 16), Text = def.name, TextSize = T.text.small, TextTruncate = Enum.TextTruncate.AtEnd,
			TextXAlignment = Enum.TextXAlignment.Center, TextColor3 = Color3.fromHex(rarity.text)})
		T.rarityPips(cellFrame, def.rarity, 3)
		T.shimmer(cellFrame, def.rarity)
		T.attachLore(cellFrame, function() return def, {Data = Data, count = row.count, click = false} end, gui)
	end
	-- §61 / QC M4: as wide as the screen allows and as tall as its loot: the
	-- grid shows up to three rows (more scroll), the chrome is the title band,
	-- the summary and the Close row.
	local screen = T.screen(gui)
	local w = math.min(420, screen.X - 16)
	local cols = math.max(1, math.floor((w - 2 * T.space.l + T.space.s) / (84 + T.space.s)))
	local cells = 0
	for _, child in ipairs(rewardGrid:GetChildren()) do if child:IsA("GuiObject") then cells += 1 end end
	local rows = math.max(1, math.ceil(cells / cols))
	local gridH = math.min(rows, 3) * (92 + T.space.s) - T.space.s
	rewardGrid.Size = UDim2.new(1, -2 * T.space.l, 0, gridH)
	reward.Size = UDim2.fromOffset(w, T.contentHeight(gridH, 28 + 44 + T.space.m + 44 + T.space.m, 240, screen.Y))
	T.fit(reward)
	T.open(reward)
end

------------------------------------------------------------------------------
-- Set-bonus chip and tooltip (Theme.tooltip lines with the §34 footer).
------------------------------------------------------------------------------
local chip = T.button(gui, "", {name = "CryptSetChip", tone = "ghost", textSize = T.text.small, size = UDim2.fromOffset(200, 30)})
chip.Visible = false
local tip = T.tooltip(gui)
tip.Name = "CryptSetTooltip"
local tipText = T.label(tip, {Name = "Lines", Text = "", Visible = false}) -- the plain lines (kept for tests and copy; the card draws rows)
local function drawTip()
	local set = View.wornSet(S.equipment)
	if not set then tip.Visible = false return end
	local lines = View.setTooltip(set.setId, S.equipment, tbl(S.crypts).worn)
	tipText.Text = table.concat(lines, "\n")
	local rows = {}
	for i, text in ipairs(lines) do
		local active = text == "Set effect ACTIVE"
		table.insert(rows, {text = T.escape(text), color = if i == 1 then T.hex.gold elseif active then T.hex.mint elseif i == 2 then T.hex.text else T.hex.dim,
			title = i == 1, bold = active})
	end
	table.insert(rows, {text = "", blank = true})
	table.insert(rows, {text = "Repair worn pieces at the Barrowsmith.", color = T.hex.prompt, bold = true}) -- §34 footer
	local at = chip.AbsolutePosition + Vector2.new(0, chip.AbsoluteSize.Y + 4)
	T.showTooltip(tip, rows, at, T.viewport())
end
chip.MouseEnter:Connect(function() drawTip(); tip.Visible = chip.Visible end)
chip.MouseLeave:Connect(function() tip.Visible = false end)
chip.Activated:Connect(function() local was = tip.Visible; drawTip(); tip.Visible = not was and chip.Visible end)

-- Re-place the HUD slots for the current screen (resize, rotation, chips lifting).
local Input = nil
pcall(function() Input = game:GetService("UserInputService") end)
local function relayout()
	local size = T.screen(gui) -- QC H1: the gui's own space (top-bar inset excluded)
	local L = T.hudLayout(size.X, size.Y, {touch = Input ~= nil and Input.TouchEnabled == true and not Input.KeyboardEnabled, lift = player:GetAttribute("IsleHudLift")})
	layoutHud(L)
	T.place(chip, L.setChip)
	if S.chipBrief ~= (L.setChip.brief == true) then
		S.chipBrief = L.setChip.brief == true
		if S.redraw then pcall(S.redraw) end
	end
	-- §61: copy meets the touch floor on phones (the authored size elsewhere).
	T.floorText(hud, L.touch)
	T.floorText(chip, L.touch)
end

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
		-- §65: the phone's spell-row tail holds the count only (tap for the tooltip).
		chip.Text = (if S.chipBrief then "" else s.name .. "  ") .. set.count .. " / 4" .. (if set.count >= 4 then "  ✦" else "")
	else
		tip.Visible = false
	end
	if type(c) ~= "table" then T.claimSlot("featureHud", "crypt", false, player); T.show(hud, false); T.show(puzzle, false); leaveConfirm.hide() return end
	local run, here = c.run, c.here
	-- QC L5: the feature slot holds one panel (Theme.claimSlot priority).
	T.show(hud, T.claimSlot("featureHud", "crypt", here ~= nil or (run ~= nil and onIsle()), player))
	local credited = {}
	for _, id in ipairs(tbl(tbl(run).credited)) do credited[id] = true end
	for id, pip in pairs(pips) do
		pip.BackgroundColor3 = if credited[id] then Color3.fromHex(CR.Wardens[id].color) else T.color.inset
		pip.BackgroundTransparency = if credited[id] then 0.15 else 0
		pip:FindFirstChild("Rest").Visible = credited[id] == true
	end
	if run then
		timer.Text = "⏱ " .. View.clock(num(run.elapsed, 0) + (os.clock() - S.at))
		preview.Text = num(run.count, 0) .. "/" .. #CR.Order .. "  ·  " .. num(run.rolls, 0) .. " rolls"
	else
		timer.Text, preview.Text = "", ""
	end
	leaveButton.Visible = here ~= nil
	if here == nil then leaveConfirm.hide() end -- QC L3: the question ends with the run
	healthBar.Visible = false
	map.Visible = false
	for _, b in pairs(doorButtons) do b.Visible = false end
	if type(here) == "table" then
		local w = CR.Wardens[here.warden]
		if here.state == "warmup" then
			line.Text = (if w then w.short else "The Warden") .. " stirs... rising in " .. math.max(0, math.ceil(num(here.riseIn, 0) - (os.clock() - S.at))) .. "s"
		elseif here.state == "live" then
			line.Text = (if w then w.name else "") .. (if here.phase then "  ·  " .. tostring(here.phase) else "") .. (if here.style then "  ·  " .. tostring(here.style) else "")
			if num(here.maxHp, 0) > 0 then
				healthBar.Visible = true
				-- Compact (phones): the 8 px bar carries no caption; the numbers join the state line.
				local hpText = T.commas(math.max(0, num(here.hp, 0))) .. " / " .. T.commas(here.maxHp)
				T.setProgress(healthBar, math.clamp(num(here.hp, 0) / here.maxHp, 0, 1), if S.compactHud then "" else hpText)
				if S.compactHud then line.Text = hpText .. "  ·  " .. line.Text end
			end
		elseif here.kind == "tunnel" then
			line.Text = if here.chest then "The chest room. Open the chest." else "Tunnel room " .. tostring(here.cell) .. ". Find the heart of the barrows."
			map.Visible = true
			for cell, info in pairs(View.mapCells(here)) do
				local sq = mapCells[cell]
				if sq then sq.BackgroundColor3 = if info.current then T.color.gold elseif info.chest then T.color.chest else T.color.inset end
			end
			for dir, state in pairs(tbl(here.doors)) do
				local b = doorButtons[dir]
				if b then
					b.Visible = state ~= "wall"
					b.Text = if state == "sealed" then dir .. "✦" else dir
					T.tone(b, if state == "sealed" then "secondary" else "ghost")
				end
			end
		end
	elseif run then
		line.Text = if run.found then "The tunnel lies under " .. tostring(run.hidden) .. "'s mound." else "Dig the mounds. One hides the tunnel."
	else
		line.Text = ""
	end
	pcall(relayout)
	local pz = type(here) == "table" and here.puzzle
	if type(pz) == "table" then
		T.show(puzzle, true)
		puzzleText.Text = tostring(pz.prompt)
		for i, b in ipairs(optionButtons) do
			local label = tbl(pz.options)[i]
			b.Visible = label ~= nil
			b.Text = tostring(label or "")
		end
	else
		T.show(puzzle, false)
	end
end
S.redraw = draw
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
-- §61: popups re-fit through Theme.fit; the HUD slots follow the camera and
-- the chips lifting over the spell / prayer bars.
local cameraConn = nil
local function watchCamera()
	if cameraConn then cameraConn:Disconnect(); cameraConn = nil end
	local camera = workspace.CurrentCamera
	if camera then cameraConn = camera:GetPropertyChangedSignal("ViewportSize"):Connect(function() pcall(relayout) end) end
	pcall(relayout)
end
workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(watchCamera)
player:GetAttributeChangedSignal("IsleHudLift"):Connect(function() pcall(relayout) end)
watchCamera()
