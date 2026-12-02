--!strict
-- Direct Trade, client (StarterPlayerScripts.IsleTrade; docs/DEPTH-CONTRACT.md §57).
-- Input and drawing only: the server's Direct Trade block decides everything
-- and the window only ever draws snapshot.trade.
--   * Ask: "/trade <name>" in chat (TextChatService command), or right-click a
--     player (long-press on touch) for a "Trade with <name>" button.
--   * Requests: a card with Accept / Decline and the time left.
--   * The window (Skyforge frame): your offer and theirs as item slots with
--     §52 icons, coins, a value estimate per side (Bazaar / auction history the
--     server has cached, else the merchant value) and a lopsided-trade warning;
--     your tradeable satchel below (click adds the chosen quantity, click an
--     offered slot to take it back); Accept waits out TR.ACCEPT_DELAY after any
--     change and names the revision it saw (a stale accept never counts).
--   * The confirmation screen lists exactly what you give and receive; Confirm
--     waits out TR.CONFIRM_DELAY.
--   * Trade log: the last 50 trades (verb tradeLog; "/tradelog").
-- Every verb goes through the atlas relay (IsleActionLocal) and is validated
-- server-side; the Settings toggle (IsleSettingTrades) lives in Menu › Settings.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Input = game:GetService("UserInputService")
local player = Players.LocalPlayer

local Data = require(ReplicatedStorage:WaitForChild("AetherData"))
local T = require(ReplicatedStorage:WaitForChild("AetherUiTheme"))
local TR = Data.Trade
local make = T.make
T.useItems(Data.Items, Data.PetDepth and Data.PetDepth.Looks)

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

local S: any = {trade = nil, items = {}, at = os.clock(), qty = 1, log = nil, logOpen = false}

local gui = make("ScreenGui", player:WaitForChild("PlayerGui"), {Name = "IsleTrade", ResetOnSpawn = false, DisplayOrder = 12,
	ZIndexBehavior = Enum.ZIndexBehavior.Sibling, IgnoreGuiInset = false})
local scales = {}
local function rescale()
	local camera = workspace.CurrentCamera
	local size = camera and camera.ViewportSize or Vector2.new(1280, 720)
	local s = math.clamp(math.min(size.X / 760, size.Y / 560), 0.55, 1)
	for _, u in ipairs(scales) do u.Scale = s end
end

------------------------------------------------------------------------------
-- Request cards.
------------------------------------------------------------------------------
local requestCard, requestBody = T.frame(gui, {name = "TradeRequest", title = "TRADE REQUEST", size = UDim2.fromOffset(340, 112),
	anchor = Vector2.new(0.5, 0), position = UDim2.new(0.5, 0, 0, 64), visible = false})
table.insert(scales, make("UIScale", requestCard, {}))
local requestText = T.label(requestBody, {Name = "Text", Position = UDim2.fromOffset(14, 6), Size = UDim2.new(1, -28, 0, 20), Text = "", Font = T.font.label})
local requestAccept = T.button(requestBody, "Accept", {name = "AcceptRequest", tone = "primary", position = UDim2.fromOffset(14, 36), size = UDim2.fromOffset(120, 34)})
local requestDecline = T.button(requestBody, "Decline", {name = "DeclineRequest", tone = "danger", position = UDim2.fromOffset(146, 36), size = UDim2.fromOffset(120, 34)})
local requestFrom = nil
requestAccept.Activated:Connect(function() if requestFrom then send("tradeAccept", tostring(requestFrom)) end end)
requestDecline.Activated:Connect(function() if requestFrom then send("tradeDecline", tostring(requestFrom)) end end)

------------------------------------------------------------------------------
-- The trade window.
------------------------------------------------------------------------------
local window, body = T.frame(gui, {name = "TradeWindow", title = "TRADE", size = UDim2.fromOffset(700, 500),
	anchor = Vector2.new(0.5, 0.5), position = UDim2.fromScale(0.5, 0.5), visible = false})
table.insert(scales, make("UIScale", window, {}))
local logButton = T.button(window, "Log", {name = "LogButton", position = UDim2.new(1, -150, 0, 4), size = UDim2.fromOffset(64, 22), textSize = 11, tone = "ghost"})
local closeButton = T.button(window, "Cancel", {name = "CancelButton", tone = "danger", position = UDim2.new(1, -80, 0, 4), size = UDim2.fromOffset(72, 22), textSize = 11})
closeButton.Activated:Connect(function() send("tradeCancel", nil) end)

local offerPage = make("Frame", body, {Name = "OfferPage", BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1)})
local confirmPage = make("Frame", body, {Name = "ConfirmPage", BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), Visible = false})

local SLOT, GAP, COLS = 48, 6, 4
local function side(parent, x, title)
	local col = make("Frame", parent, {Name = title, BackgroundColor3 = T.color.inset, BackgroundTransparency = 0.3, BorderSizePixel = 0,
		Position = UDim2.fromOffset(x, 8), Size = UDim2.fromOffset(330, 226)})
	T.corner(col, 6)
	make("UIStroke", col, {Color = T.color.line, Thickness = 1})
	local head = T.label(col, {Name = "Head", Position = UDim2.fromOffset(10, 4), Size = UDim2.new(1, -20, 0, 20), Font = T.font.heading, TextSize = T.text.heading, TextColor3 = T.color.gold, Text = title})
	local tick = T.label(col, {Name = "Accepted", AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -10, 0, 4), Size = UDim2.fromOffset(120, 20),
		TextXAlignment = Enum.TextXAlignment.Right, TextColor3 = T.color.mint, Font = T.font.label, Text = ""})
	local grid = make("Frame", col, {Name = "Grid", BackgroundTransparency = 1, Position = UDim2.fromOffset(10, 28), Size = UDim2.fromOffset(COLS * (SLOT + GAP), 3 * (SLOT + GAP))})
	local slots = {}
	for i = 1, TR.MAX_ITEMS do
		local r, c = (i - 1) // COLS, (i - 1) % COLS
		local b = T.slot(grid, {name = "Slot" .. i, size = SLOT, position = UDim2.fromOffset(c * (SLOT + GAP), r * (SLOT + GAP))})
		slots[i] = b
	end
	local coins = T.label(col, {Name = "Coins", Position = UDim2.fromOffset(240, 34), Size = UDim2.fromOffset(84, 40), TextWrapped = true, Font = T.font.label, TextColor3 = T.color.goldSoft, Text = ""})
	local value = T.label(col, {Name = "Value", Position = UDim2.fromOffset(10, 196), Size = UDim2.new(1, -20, 0, 22), TextColor3 = T.color.dim, Text = ""})
	return {frame = col, head = head, tick = tick, slots = slots, coins = coins, value = value}
end
local mine = side(offerPage, 8, "YOUR OFFER")
local theirs = side(offerPage, 354, "THEIR OFFER")

-- Your satchel (tradeable items only) and the quantity / coin controls.
local picker = make("ScrollingFrame", offerPage, {Name = "Satchel", BackgroundColor3 = T.color.void, BackgroundTransparency = 0.35, BorderSizePixel = 0,
	Position = UDim2.fromOffset(8, 242), Size = UDim2.fromOffset(500, 116), ScrollBarThickness = 6, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y})
T.corner(picker, 6)
make("UIGridLayout", picker, {CellSize = UDim2.fromOffset(44, 44), CellPadding = UDim2.fromOffset(4, 4), SortOrder = Enum.SortOrder.LayoutOrder})
make("UIPadding", picker, {PaddingTop = UDim.new(0, 6), PaddingLeft = UDim.new(0, 6)})
local controls = make("Frame", offerPage, {Name = "Controls", BackgroundTransparency = 1, Position = UDim2.fromOffset(516, 242), Size = UDim2.fromOffset(168, 116)})
T.label(controls, {Name = "QtyLabel", Position = UDim2.fromOffset(0, 0), Size = UDim2.fromOffset(60, 22), Text = "Quantity", TextColor3 = T.color.dim, TextSize = T.text.small})
local qtyBox = make("TextBox", controls, {Name = "Qty", Position = UDim2.fromOffset(64, 0), Size = UDim2.fromOffset(56, 24), Text = "1", ClearTextOnFocus = false,
	BackgroundColor3 = T.color.inset, TextColor3 = T.color.text, Font = T.font.number, TextSize = 10, BorderSizePixel = 0})
T.corner(qtyBox, 4)
local allToggle = T.button(controls, "All", {name = "AllToggle", position = UDim2.fromOffset(124, 0), size = UDim2.fromOffset(44, 24), textSize = 11, tone = "ghost"})
T.label(controls, {Name = "CoinLabel", Position = UDim2.fromOffset(0, 32), Size = UDim2.fromOffset(60, 22), Text = "Coins", TextColor3 = T.color.dim, TextSize = T.text.small})
local coinBox = make("TextBox", controls, {Name = "CoinInput", Position = UDim2.fromOffset(64, 32), Size = UDim2.fromOffset(104, 24), Text = "0", ClearTextOnFocus = false,
	BackgroundColor3 = T.color.inset, TextColor3 = T.color.goldSoft, Font = T.font.number, TextSize = 10, BorderSizePixel = 0})
T.corner(coinBox, 4)
local coinSet = T.button(controls, "Offer coins", {name = "CoinSet", position = UDim2.fromOffset(0, 62), size = UDim2.fromOffset(168, 26), textSize = 12})
local hint = T.label(controls, {Name = "Hint", Position = UDim2.fromOffset(0, 92), Size = UDim2.fromOffset(168, 24), TextWrapped = true, TextSize = T.text.micro, TextColor3 = T.color.faint,
	Text = "Click to add · click an offered slot to take it back"})

local status = T.label(offerPage, {Name = "Status", Position = UDim2.fromOffset(10, 366), Size = UDim2.new(1, -20, 0, 20), Text = "", TextColor3 = T.color.dim})
local warning = T.label(offerPage, {Name = "Warning", Position = UDim2.fromOffset(10, 388), Size = UDim2.new(1, -20, 0, 20), Text = "", TextColor3 = T.color.ember, Font = T.font.label})
local acceptButton = T.button(offerPage, "Accept", {name = "AcceptButton", tone = "primary", anchor = Vector2.new(0.5, 0), position = UDim2.new(0.5, 0, 0, 414), size = UDim2.fromOffset(220, 36)})

-- Confirmation screen.
local giveList = make("ScrollingFrame", confirmPage, {Name = "Give", BackgroundColor3 = T.color.inset, BackgroundTransparency = 0.3, BorderSizePixel = 0,
	Position = UDim2.fromOffset(8, 34), Size = UDim2.fromOffset(330, 300), ScrollBarThickness = 6, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y})
local getList = make("ScrollingFrame", confirmPage, {Name = "Receive", BackgroundColor3 = T.color.inset, BackgroundTransparency = 0.3, BorderSizePixel = 0,
	Position = UDim2.fromOffset(354, 34), Size = UDim2.fromOffset(330, 300), ScrollBarThickness = 6, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y})
for _, list in ipairs({giveList, getList}) do
	T.corner(list, 6)
	make("UIListLayout", list, {SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 4)})
	make("UIPadding", list, {PaddingTop = UDim.new(0, 6), PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8)})
end
T.label(confirmPage, {Name = "GiveHead", Position = UDim2.fromOffset(12, 6), Size = UDim2.fromOffset(320, 24), Text = "YOU GIVE", Font = T.font.heading, TextColor3 = T.color.ember})
local getHead = T.label(confirmPage, {Name = "GetHead", Position = UDim2.fromOffset(358, 6), Size = UDim2.fromOffset(320, 24), Text = "YOU RECEIVE", Font = T.font.heading, TextColor3 = T.color.mint})
local confirmNote = T.label(confirmPage, {Name = "Note", Position = UDim2.fromOffset(10, 342), Size = UDim2.new(1, -20, 0, 40), TextWrapped = true, TextColor3 = T.color.goldSoft,
	Text = "Check every line. Once both players confirm, the trade cannot be undone."})
local confirmButton = T.button(confirmPage, "Confirm", {name = "ConfirmButton", tone = "primary", position = UDim2.new(0.5, -230, 0, 404), size = UDim2.fromOffset(220, 36)})
local backButton = T.button(confirmPage, "Decline", {name = "DeclineButton", tone = "danger", position = UDim2.new(0.5, 10, 0, 404), size = UDim2.fromOffset(220, 36)})
backButton.Activated:Connect(function() send("tradeCancel", nil) end)

-- Trade log.
local logPanel, logBody = T.frame(gui, {name = "TradeLog", title = "TRADE LOG", size = UDim2.fromOffset(420, 420), anchor = Vector2.new(0.5, 0.5),
	position = UDim2.fromScale(0.5, 0.5), visible = false, zIndex = 3})
table.insert(scales, make("UIScale", logPanel, {}))
local logClose = T.button(logPanel, "Close", {name = "LogClose", position = UDim2.new(1, -80, 0, 4), size = UDim2.fromOffset(72, 22), textSize = 11})
local logList = make("ScrollingFrame", logBody, {Name = "List", BackgroundTransparency = 1, Position = UDim2.fromOffset(8, 8), Size = UDim2.new(1, -16, 1, -16),
	ScrollBarThickness = 6, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y})
make("UIListLayout", logList, {SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 6)})
logClose.Activated:Connect(function() S.logOpen = false; logPanel.Visible = false end)
logButton.Activated:Connect(function() S.logOpen = true; send("tradeLog", nil) end)

------------------------------------------------------------------------------
-- Drawing.
------------------------------------------------------------------------------
local function itemName(id) local d = Data.Items[id] return if d then d.name else tostring(id) end
local function clearChildren(parent)
	T.releaseIcons(parent)
	for _, c in ipairs(parent:GetChildren()) do if c:IsA("GuiObject") then c:Destroy() end end
end
-- QC L6: each line shows the unit estimate and where it came from (Bazaar / auction history or the merchant value).
local function priceNote(rows: any, id: string): string
	for _, r in ipairs(tbl(rows)) do
		if r.id == id then return "  ·  ≈ " .. T.commas(r.each or 0) .. " each (" .. tostring(r.source or "merchant") .. ")" end
	end
	return ""
end
local function row(parent, id, n, order, note)
	local f = make("Frame", parent, {Name = "Row", BackgroundTransparency = 1, Size = UDim2.new(1, -8, 0, 36), LayoutOrder = order})
	if id then
		local slot = T.slot(f, {name = "Slot", size = 34})
		T.setSlot(slot, {id = id, def = Data.Items[id], count = n})
		local def = Data.Items[id]
		local r = T.rarity(def and def.rarity or "Common")
		T.label(f, {Name = "Name", Position = UDim2.fromOffset(42, 0), Size = UDim2.new(1, -42, 1, 0), Text = T.commas(n) .. " × " .. itemName(id) .. (note or ""), TextColor3 = r.color, Font = T.font.label})
	else
		T.label(f, {Name = "Name", Position = UDim2.fromOffset(42, 0), Size = UDim2.new(1, -42, 1, 0), Text = T.commas(n) .. " coins", TextColor3 = T.color.gold, Font = T.font.label})
	end
	return f
end
local function fillSide(view, offer, title, accepted)
	view.head.Text = title
	view.tick.Text = if accepted then "✓ ACCEPTED" else ""
	local items = tbl(offer.items)
	for i, slot in ipairs(view.slots) do
		local entry = items[i]
		T.setSlot(slot, if entry then {id = entry.id, def = Data.Items[entry.id], count = entry.n} else {})
		slot:SetAttribute("TradeItem", if entry then entry.id else "")
	end
	view.coins.Text = if (offer.coins or 0) > 0 then T.commas(offer.coins) .. " coins" else ""
	view.value.Text = "Estimated value ≈ " .. T.commas(offer.value or 0) .. " coins" .. (if (offer.safe or offer.value or 0) < (offer.value or 0) then "  (merchant ≈ " .. T.commas(offer.safe) .. ")" else "")
end
for _, slot in ipairs(mine.slots) do
	slot.Activated:Connect(function()
		local id = slot:GetAttribute("TradeItem")
		if type(id) == "string" and id ~= "" then send("tradeOffer", id .. ":0") end
	end)
end
local function quantity(have)
	if S.qty == "all" then return have end
	local n = tonumber(qtyBox.Text)
	n = if n and n == n then math.floor(n) else 1
	return math.clamp(n, 1, math.max(1, have))
end
allToggle.Activated:Connect(function()
	S.qty = if S.qty == "all" then 1 else "all"
	T.tone(allToggle, if S.qty == "all" then "selected" else "ghost")
end)
coinSet.Activated:Connect(function()
	local n = tonumber(coinBox.Text)
	if not n or n < 0 or n % 1 ~= 0 then toast("Offer a whole number of coins.") return end
	send("tradeCoins", tostring(n))
end)
local function offeredCount(sess, id)
	for _, e in ipairs(tbl(tbl(sess.mine).items)) do if e.id == id then return e.n end end
	return 0
end
local function fillPicker(sess)
	clearChildren(picker)
	local ids = {}
	for id, n in pairs(S.items) do
		if (tonumber(n) or 0) > 0 and Data.Items[id] and TR.tradeable(id) then table.insert(ids, id) end
	end
	T.sortItems(ids, Data.Items, "rarity")
	for i, id in ipairs(ids) do
		local have = S.items[id]
		local b = T.slot(picker, {name = "Pick" .. i, size = 44, order = i})
		local offered = offeredCount(sess, id)
		T.setSlot(b, {id = id, def = Data.Items[id], count = have - offered, locked = have - offered <= 0})
		b.Activated:Connect(function()
			local left = have - offeredCount(S.trade and S.trade.session or {}, id)
			if left <= 0 then toast("All of your " .. itemName(id) .. " is already offered.") return end
			send("tradeOffer", id .. ":" .. tostring(offeredCount(S.trade and S.trade.session or {}, id) + quantity(left)))
		end)
	end
end
local function remaining(seconds) return math.max(0, math.ceil((tonumber(seconds) or 0) - (os.clock() - S.at))) end
local function drawButtons()
	local sess = S.trade and S.trade.session
	if not sess then return end
	if sess.stage == "offer" then
		local wait = remaining(sess.readyIn)
		acceptButton.Text = if sess.ready.me then "Accepted" elseif wait > 0 then "Accept (" .. wait .. ")" else "Accept"
		T.tone(acceptButton, if sess.ready.me then "selected" elseif wait > 0 then "ghost" else "primary")
	else
		local wait = remaining(sess.confirmIn)
		confirmButton.Text = if sess.confirmed.me then "Confirmed" elseif wait > 0 then "Confirm (" .. wait .. ")" else "Confirm"
		T.tone(confirmButton, if sess.confirmed.me then "selected" elseif wait > 0 then "ghost" else "primary")
	end
end
acceptButton.Activated:Connect(function()
	local sess = S.trade and S.trade.session
	if not sess or sess.ready.me then return end
	if remaining(sess.readyIn) > 0 then toast("The offer just changed. Check it before accepting (" .. TR.ACCEPT_DELAY .. "s).") return end
	send("tradeReady", tostring(sess.rev))
end)
confirmButton.Activated:Connect(function()
	local sess = S.trade and S.trade.session
	if not sess or sess.confirmed.me then return end
	if remaining(sess.confirmIn) > 0 then toast("Read the confirmation screen first.") return end
	send("tradeConfirm", tostring(sess.rev))
end)
local function drawConfirm(sess)
	for _, pair in ipairs({{giveList, sess.mine}, {getList, sess.theirs}}) do
		local list, offer = pair[1], tbl(pair[2])
		clearChildren(list)
		local order = 0
		for _, e in ipairs(tbl(offer.items)) do order += 1; row(list, e.id, e.n, order, priceNote(offer.rows, e.id)) end
		if (offer.coins or 0) > 0 then order += 1; row(list, nil, offer.coins, order) end
		if order == 0 then T.label(list, {Name = "Nothing", Size = UDim2.new(1, 0, 0, 30), Text = "Nothing", TextColor3 = T.color.faint}) end
	end
	getHead.Text = "YOU RECEIVE FROM " .. string.upper(tostring(tbl(sess.partner).name or ""))
	confirmNote.Text = "Check every line: you give ≈ " .. T.commas(tbl(sess.mine).value or 0) .. " coins of value and receive ≈ "
		.. T.commas(tbl(sess.theirs).value or 0) .. ". Once both players confirm, the trade cannot be undone."
		.. (if sess.confirmed.them then "  " .. tostring(tbl(sess.partner).name) .. " has confirmed." else "")
end
local function drawLog()
	clearChildren(logList)
	for i, e in ipairs(tbl(S.log)) do
		local f = make("Frame", logList, {Name = "Entry", BackgroundColor3 = T.color.inset, BackgroundTransparency = 0.3, BorderSizePixel = 0,
			Size = UDim2.new(1, -8, 0, 58), LayoutOrder = i})
		T.corner(f, 4)
		local when = os.date("!%Y-%m-%d %H:%M", tonumber(e.t) or 0)
		T.label(f, {Name = "Head", Position = UDim2.fromOffset(8, 2), Size = UDim2.new(1, -16, 0, 18), Font = T.font.label, TextColor3 = T.color.gold,
			Text = tostring(e.name) .. "  ·  " .. when .. (if e.how == "recovered" then "  ·  recovered" else "")})
		T.label(f, {Name = "Gave", Position = UDim2.fromOffset(8, 20), Size = UDim2.new(1, -16, 0, 17), TextSize = T.text.small, TextColor3 = T.color.ember,
			Text = "Gave: " .. TR.describe(TR.cleanOffer(e.gave))})
		T.label(f, {Name = "Got", Position = UDim2.fromOffset(8, 37), Size = UDim2.new(1, -16, 0, 17), TextSize = T.text.small, TextColor3 = T.color.mint,
			Text = "Got: " .. TR.describe(TR.cleanOffer(e.got))})
	end
	if #tbl(S.log) == 0 then T.label(logList, {Name = "Empty", Size = UDim2.new(1, 0, 0, 30), Text = "No trades yet.", TextColor3 = T.color.faint}) end
end
local function render()
	local trade = S.trade or {}
	-- Requests (the newest incoming one).
	local incoming = tbl(trade.incoming)[1]
	if incoming and not trade.session then
		requestFrom = incoming.uid
		requestText.Text = tostring(incoming.name) .. " wants to trade (" .. remaining(incoming.expiresIn) .. "s)"
		requestCard.Visible = remaining(incoming.expiresIn) > 0
	else
		requestFrom = nil
		requestCard.Visible = false
	end
	local sess = trade.session
	window.Visible = sess ~= nil
	if not sess then return end
	local title = window:FindFirstChild("Header") and window.Header:FindFirstChild("Title")
	if title then title.Text = "TRADE WITH " .. string.upper(tostring(tbl(sess.partner).name)) end
	offerPage.Visible = sess.stage == "offer"
	confirmPage.Visible = sess.stage ~= "offer"
	if sess.stage == "offer" then
		fillSide(mine, tbl(sess.mine), "YOUR OFFER", sess.ready.me)
		fillSide(theirs, tbl(sess.theirs), string.upper(tostring(tbl(sess.partner).name)) .. "'S OFFER", sess.ready.them)
		fillPicker(sess)
		status.Text = if sess.ready.them and not sess.ready.me then tostring(tbl(sess.partner).name) .. " has accepted this offer."
			elseif sess.ready.me then "Waiting for " .. tostring(tbl(sess.partner).name) .. "…"
			else "Any change resets both accepts. Accept unlocks " .. TR.ACCEPT_DELAY .. "s after the last change."
		warning.Text = if sess.lopsided then "Careful: you are giving far more value than you receive." else ""
	else
		drawConfirm(sess)
	end
	drawButtons()
end
snapshots.Event:Connect(function(snap)
	if type(snap) ~= "table" then return end
	if type(snap.items) == "table" then S.items = snap.items end
	if type(snap.trade) ~= "table" then return end
	S.trade, S.at = snap.trade, os.clock()
	if type(snap.trade.log) == "table" then S.log = snap.trade.log; if S.logOpen then logPanel.Visible = true; drawLog() end end
	render()
end)
task.spawn(function()
	while true do
		task.wait(0.5)
		if S.trade then pcall(function()
			drawButtons()
			local incoming = tbl(S.trade.incoming)[1]
			if incoming and requestCard.Visible then
				requestText.Text = tostring(incoming.name) .. " wants to trade (" .. remaining(incoming.expiresIn) .. "s)"
				if remaining(incoming.expiresIn) <= 0 then requestCard.Visible = false end
			end
		end) end
	end
end)

------------------------------------------------------------------------------
-- Asking: "/trade <name>" and right-click (long-press) on a player.
------------------------------------------------------------------------------
local function findPlayer(text)
	text = string.lower(tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""):gsub("^@", ""))
	if text == "" then return nil end
	local exact, partial
	for _, other in ipairs(Players:GetPlayers()) do
		if other ~= player then
			local n, d = string.lower(other.Name), string.lower(other.DisplayName)
			if n == text or d == text then exact = other end
			if not partial and (string.sub(n, 1, #text) == text or string.sub(d, 1, #text) == text) then partial = other end
		end
	end
	return exact or partial
end
local function ask(target)
	if not target or target == player then return end
	if player:GetAttribute(TR.SETTING) ~= true then toast("Turn on Trade requests in Menu › Settings first.") end
	send("tradeRequest", tostring(target.UserId))
end
pcall(function()
	local chat = game:GetService("TextChatService")
	local commands = chat:FindFirstChild("TextChatCommands") or chat
	local tradeCommand = make("TextChatCommand", commands, {Name = "IsleTradeCommand", PrimaryAlias = "/trade"})
	tradeCommand.Triggered:Connect(function(_, text)
		local name = string.match(tostring(text), "^/%a+%s+(.+)$")
		local target = findPlayer(name)
		if not target then toast("Type /trade <player name> while standing near them.") return end
		ask(target)
	end)
	local logCommand = make("TextChatCommand", commands, {Name = "IsleTradeLogCommand", PrimaryAlias = "/tradelog"})
	logCommand.Triggered:Connect(function() S.logOpen = true; send("tradeLog", nil) end)
end)

local menu = T.button(gui, "Trade", {name = "TradeWithButton", size = UDim2.fromOffset(170, 32), tone = "primary"})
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
	local target = playerAt(screen)
	if not target then menu.Visible = false return end
	menuTarget = target
	-- QC L5: the account @Name beside the display name (display names are not unique).
	menu.Text = "Trade with " .. (if target.DisplayName ~= target.Name then target.DisplayName .. " (@" .. target.Name .. ")" else target.Name)
	local inset = game:GetService("GuiService"):GetGuiInset()
	menu.Position = UDim2.fromOffset(screen.X + 8, screen.Y - inset.Y - 8)
	menu.Visible = true
	task.delay(4, function() if menuTarget == target then menu.Visible = false end end)
end
-- A right CLICK (not a camera turn: under 6 px of travel and 0.4 s, as the §34 world menu reads it).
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
local camera = workspace.CurrentCamera
if camera then camera:GetPropertyChangedSignal("ViewportSize"):Connect(rescale) end
rescale()
-- A late start asks the atlas for the latest snapshot.
send("snapshot", nil)
