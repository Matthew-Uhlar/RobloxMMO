-- Islebound authoritative progression. Only registered world prompts award resources.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")
local DataStoreService = game:GetService("DataStoreService")
local RunService = game:GetService("RunService")
local HttpService = game:GetService("HttpService")
local prompts = game:GetService("ProximityPromptService")
-- Shared Depth rules (docs/DEPTH-CONTRACT.md). Pure data + pure functions.
local Data = require(ReplicatedStorage:WaitForChild("AetherData"))
local Progression = require(ReplicatedStorage:WaitForChild("AetherProgression"))
Progression.useData(Data)
local action = Instance.new("RemoteFunction")
action.Name = "IsleAction"
local update = Instance.new("RemoteEvent")
update.Name = "IsleUpdate"
update.Parent = ReplicatedStorage

local exchangeAction, resumeExchange
local applySigilRefund -- Endgame: unspent altar sigils owed to a journal (defined in the Endgame block)
local marketViews,marketReads={},{}
-- Economy (Bazaar orders + Auction House); defined with the market at the end of this file.
local Econ={views={},reads={}}
local profiles, cooldown, lastRead, saving, preview, leaseEnd = {}, {}, {}, {}, {}, {}
local stateRead, exchangeReady, sessionOwner, opening = {}, {}, {}, {}
-- Unfinished sessions per UserId on this server (opening, live or closing).
local userSessions = {}
-- Instance-keyed state tables are STRONG: Roblox may collect an Instance's Lua
-- wrapper while the Instance lives, which silently empties weak-keyed entries
-- (lost traps, skipped regrowth). Prompt-keyed entries are cleared by
-- watchPrompt when the prompt is destroyed or leaves the DataModel; player-keyed
-- entries are cleared by forget()/close() when the player leaves.
local enemies = {}
-- Per-player resource node depletion: [prompt] = {[player] = os.clock() ready time}.
local nodeRegrowth = {}
-- §42 Gathering Feel: struck nodes (filled in the Gathering Feel section above perform).
local Strike = {state = {}}
-- A node host's position (its CFrame first: headless Lune parts keep Position apart).
function Strike.where(part)
	local ok,cf=pcall(function() return part.CFrame end)
	if ok and typeof(cf)=="CFrame" then return cf.Position end
	return part.Position
end
local promptGoneHooks, watchedPrompts = {}, {}
local function promptGone(prompt)
	local conns=watchedPrompts[prompt]
	if not conns then return end
	watchedPrompts[prompt]=nil
	for _,c in ipairs(conns) do pcall(function() c:Disconnect() end) end
	nodeRegrowth[prompt],enemies[prompt]=nil,nil
	for _,hook in ipairs(promptGoneHooks) do hook(prompt) end
end
local function watchPrompt(prompt)
	if watchedPrompts[prompt] or typeof(prompt)~="Instance" then return end
	local conns={}
	watchedPrompts[prompt]=conns
	pcall(function()
		table.insert(conns,prompt.Destroying:Connect(function() promptGone(prompt) end))
		table.insert(conns,prompt.AncestryChanged:Connect(function()
			if not prompt:IsDescendantOf(game) then promptGone(prompt) end
		end))
	end)
end
local uid = HttpService:GenerateGUID(false)
local sessionSeq = 0
local STATE_INTERVAL, EXCHANGE_COOLDOWN, REJOIN_WAIT = 0.5, 6, 15
local store
pcall(function()
	store = DataStoreService:GetDataStore("Islebound_RPG_v1")
end)
-- One seeded generator for every server roll (fortune, crits, drops).
local rng = Random.new(os.time())
local function roll() return rng:NextNumber() end
local prices = {Timber=3, Ore=4, Herb=2, Fish=5}
local recipes = {Pickaxe={Ore=3,Timber=2}, Blade={Ore=4,Timber=3}, Tonic={Herb=2},Stormblade={Stormglass=1,Shard=3,Ore=6}}
local recipeGates={Pickaxe={Ore=3},Blade={Ore=6},Tonic={Herb=2},Stormblade={Ore=30}}
recipes.AlloyIngot={Ore=2,Timber=1}
recipes.AetherIngot={Aetherite=2,AlloyIngot=1}
recipes.ReinforcedPickaxe={AetherIngot=3,Timber=5,Pickaxe=1}
recipes.Skyplate={AetherIngot=4,Herb=4}
recipes.ExpeditionRation={Fish=2,Herb=1}
recipeGates.ExpeditionRation={Fish=5}
recipeGates.AlloyIngot={}
recipeGates.AetherIngot={}
recipeGates.ReinforcedPickaxe={Aetherite=6}
recipeGates.Skyplate={Aetherite=8}
local recipeLevels={AetherIngot=3,ReinforcedPickaxe=3,Skyplate=3}
local repeatableRecipes={Tonic=true,ExpeditionRation=true,AlloyIngot=true,AetherIngot=true}
local consumables={Tonic={healing=40,recovery=0,action="Drink"},ExpeditionRation={healing=65,recovery=12,action="Eat"}}
local recipeDescriptions={Pickaxe="+1 Ore per harvest",Blade="+8 Warden strike damage",Tonic="Restore up to 40 health",
	Stormblade="+12 Warden strike damage",AlloyIngot="Repeatable refining trains Smithing; used in Aether Ingots",
	AetherIngot="Refined material for reinforced equipment",ReinforcedPickaxe="Replaces Pickaxe: +2 Ore and +1 Aetherite per harvest",
	Skyplate="Automatically equipped: +2 defense",ExpeditionRation="Restore up to 65 health; wait 12 seconds between rations"}
local decorations={Lanterns={Timber=5},Garden={Herb=3,Timber=3},Deck={Timber=10,Ore=5}}
-- Depth constants.
local gearSlots={weapon=true,helmet=true,chest=true,legs=true,boots=true,ammo=true} -- ammo: the Quiver (Combat styles)
local collectionSet={}
for _,id in ipairs(Data.CollectionItems) do collectionSet[id]=true end
local MAX_PETS=64
local function validId(value) return type(value)=="string" and #value>0 and #value<=64 end
local function deepCopy(value)
	if type(value)~="table" then return value end
	local out={}
	for k,v in pairs(value) do out[k]=deepCopy(v) end
	return out
end
-- One DataStore request budget per player for every market/economy call (quotes,
-- browses, claim checks and order writes, legacy exchange included): MARKET_RATE
-- tokens per second (6 requests/min sustained) with a small burst. An order costs
-- two requests (journal save + shared key), a read one. Keyed by UserId so a
-- rejoin cannot refill it. Reads go through a per-server cache shared by every
-- player (BROWSE_TTL seconds), refreshed by this server's own committed writes.
local MARKET_RATE, MARKET_BURST, BROWSE_TTL = 0.1, 6, 10
local marketBudget, browseCache = {}, {}
local function spendMarketBudget(player, cost)
	if preview[player] then return true end
	local now = os.clock()
	local bucket = marketBudget[player.UserId]
	if not bucket then bucket = {tokens = MARKET_BURST, at = now}; marketBudget[player.UserId] = bucket end
	bucket.tokens = math.min(MARKET_BURST, bucket.tokens + (now - bucket.at) * MARKET_RATE)
	bucket.at = now
	if bucket.tokens < cost then return false, math.max(1, math.ceil((cost - bucket.tokens) / MARKET_RATE)) end
	bucket.tokens -= cost
	return true
end
local function marketBusy(wait) return "Market busy — try again in "..wait.."s." end
-- §33 QC M3: price checks (Ledger › Prices, tooltips) read through the same
-- cache but spend their own budget, so browsing prices never starves trading.
local PRICE_RATE, PRICE_BURST = 0.2, 8
local priceBudget = {}
local function spendPriceBudget(player, cost)
	if preview[player] then return true end
	local now = os.clock()
	local bucket = priceBudget[player.UserId]
	if not bucket then bucket = {tokens = PRICE_BURST, at = now}; priceBudget[player.UserId] = bucket end
	bucket.tokens = math.min(PRICE_BURST, bucket.tokens + (now - bucket.at) * PRICE_RATE)
	bucket.at = now
	if bucket.tokens < cost then return false, math.max(1, math.ceil((cost - bucket.tokens) / PRICE_RATE)) end
	bucket.tokens -= cost
	return true
end
-- Returns ok, book | ok=false, message. Fresh cache entries cost nothing.
-- budget "price" spends the price-check budget instead of the market budget.
local function cachedBook(player, key, budget)
	local entry = browseCache[key]
	if entry and os.clock() - entry.at < BROWSE_TTL then return true, deepCopy(entry.book) end
	local allowed, wait = (if budget == "price" then spendPriceBudget else spendMarketBudget)(player, 1)
	if not allowed then return false, marketBusy(wait) end
	local ok, book = pcall(function() return store:GetAsync(key) end)
	if not ok then return false, nil end
	browseCache[key] = {book = deepCopy(book), at = os.clock()}
	return true, book
end
local function rememberBook(key, book)
	browseCache[key] = {book = deepCopy(book), at = os.clock()}
end
local function fresh()
	local xp={}
	for _,skill in ipairs(Data.SkillOrder) do xp[skill]=0 end
	local slayerXp={}
	for _,line in ipairs(Data.SlayerOrder) do slayerXp[line]=0 end
	return {version=2, xp=xp,items={},collection={},decorations={},coins=0,bank=0,worker=false,ironman=false,started=false,lastClaim=0,kills=0,
		equipment={},enchants={},accessoryBag={},pets={},buffs={},bestiary={},slayerXp=slayerXp,levelRewards={},collectionRewards={}}
end
local function level(xp)
	return Progression.levelForXp(xp or 0)
end
-- Player-facing notices raised by shared helpers (level-ups, collection tiers);
-- appended to the next snapshot message for that profile.
local notes=setmetatable({},{__mode="k"})
local function note(p,text)
	local list=notes[p] or {}
	notes[p]=list
	table.insert(list,text)
end
-- Skill Mastery (perk trees, capstones, mantles); filled in by the Mastery block before perform().
local Mastery={verbs={}}
-- Verdant Garden (plots, composter, visitors); filled in by the Garden block before perform().
local Garden={verbs={}}
-- Pets depth (held items, candy, Roost upgrades, ability hooks); filled in by the Pets block before perform().
local Pets={verbs={}}
-- Dungeon classes (class choice, Master Mode, class XP); filled in by the Classes block beside the expedition grant.
local Classes={verbs={}}
-- Dungeon endgame (bonus chest, Master stars, Essence Exchange, run log); filled in by the Delve block beside the expedition grant.
local Delve={verbs={}}
-- Treasure Trails (clue scrolls, steps, caskets); filled in by the Trails block after Prayer & Thieving.
local Trails={verbs={trailBegin=true,trailAbandon=true,trailDig=true,trailSearch=true,trailEmote=true,trailSlide=true,trailCheck=true,trailOpen=true,trailTeleport=true,trailLearn=true,trailBanner=true}}
-- Commissions & Logs (commissions, Forgeheart, Collection Log, Museum); filled in by the Logs block after Slayer tasks.
local Logs={verbs={commissionClaim=true,commissionClaimAll=true,forgeBuy=true,logClaim=true,logTitle=true,museumDonate=true,logsBoard=true,logsSync=true}}
-- Crafting (gem cutting, jewellery, leather, glass); filled in by the Crafting block before perform().
local Crafting={verbs={craftStation=true,craftBatch=true,craftStop=true},jobs={},visits={},seq={}}
-- Beaconry (§37: kindling, campfires, beacons, campfire cooking); filled in by the Beaconry block before perform().
local Beaconry={verbs={kindle=true,fireCook=true,fireStop=true,beaconLight=true,beaconClaim=true},jobs={},next={},gseq={},beacons={},seq=0}
-- Lairs (instanced lair bosses: altars, fees, kill rewards); filled in by the Lairs block after Endgame.
local Lairs={verbs={lairEnter=true,lairLeave=true}}
-- Raids (§38: the Undertide Vaults party raid); filled in by the Raids block after Lairs.
local Raids={verbs={raidPortal=true,raidHost=true,raidJoin=true,raidLeave=true,raidReady=true,raidChallenge=true,raidStart=true,raidAct=true,raidUse=true,raidTitle=true}}
-- World Art & Regions (regional quests, shops, warp scrolls); filled in by the Regions block before perform().
local Regions={verbs={rqAccept=true,rqTalk=true,rqClaim=true,rqBuy=true,warpBuy=true,warpLearn=true,warpTo=true,landmark=true},warpAt={}}
-- MMO Features (§31: Isle Renown, Wayfarer's Path, announcements, Resonance); filled in by the Features block before perform().
local Features={verbs={guideTalk=true,guideClaim=true,guideMode=true,resonanceVisit=true,resonanceSet=true}}
-- Systems Depth (§33: quest helper pins, goal board, price checks, daily shop stock); filled in by the Systems block before perform().
local Systems={verbs={helperPin=true,goalSet=true,goalRemove=true,goalClear=true,priceCheck=true}}
-- Isle Council (§36: elected council, cross-server ballots, term perks); filled in by the Council block before perform().
local Council={verbs={councilVote=true,councilView=true,councilVisit=true}}
-- Contests & Trophy Angling (§39: Harvest Contests, Medal Exchange, trophy fishing); filled in by the Contests block before perform().
-- QoL Depth (§41: Lumen Lectern, Wardrobe, Vault Charters, Roost tethers); filled in by the QoL block before perform().
local QoL={verbs={},hurtAt={},swapAt={}}
-- Tutorial (§43: coach cards over the Wayfarer's Path and starter quests); filled in by the Tutorial block before perform().
local Tutorial={verbs={tutorial=true}}
-- Combat Feats (§45: tiered boss tasks, points, tier rewards, feat teleports); filled in by the Feats block before perform().
local Feats={verbs={featClaim=true,featTeleport=true,featsSync=true},tpAt={}}
local Contests={verbs={contestEnter=true,contestBuy=true,contestTitle=true,trophyBait=true,trophyClaim=true,trophyTitle=true}}
-- Sky Surges (§63: hourly server-wide skill events, the Event Exchange); filled in by the Sky Surges block after Contests.
local Surges={verbs={surgeBuy=true,surgeTitle=true,surgeInfo=true}}
-- Gathering Hearts (§46: Heart of the Deep, Rootheart, Loamheart); filled in by the Hearts block after the Gathering Feel section.
local Hearts={verbs={heartPerk=true,heartRespec=true,heartAbility=true},next={},seq={}}
-- Direct Trade (§57: secure two-player trade window, two-phase commit); filled in by the Direct Trade block after the IsleAction wiring.
-- closing[player] (close() began) and shuttingDown (BindToClose began) refuse every new window, accept and commit (QC H1).
local Trade={verbs={},closing={},shuttingDown=false,resolving={},busy={}}
-- Sky Colosseum (§58: opt-in stakeless PvP duels, arena slots, seasonal ladder); filled in by the Sky Colosseum block after Direct Trade.
local Duel={verbs={},closing={},shuttingDown=false}
-- Runebinding (§49: shards, altars, pouches, combination runes, the Glyph Rift); filled in by the Runebinding block before perform().
local Runebinding={verbs={runeAltar=true,rbIntro=true,rbGate=true,rbWaygate=true,rbTravel=true,rbCombo=true,pouchRepair=true,riftJoin=true,riftLeave=true,riftShape=true,riftCharge=true,riftBuy=true},gseq={}}
-- Skysailing (§51: ship building, vessels, charting, cargo contracts, salvage, reef fishing, corsairs, crew); filled in by the Skysailing block before perform().
local Skysailing={verbs={shipwright=true,shipBuild=true,sailLaunch=true,sailDock=true,sailBoard=true,sailLeave=true,sailJump=true,sailRole=true,sailTrim=true,sailFire=true,sailSalvage=true,sailFish=true,harbourBoard=true,sailContract=true,sailAbandon=true,sailRepair=true,sailCrew=true}}
-- The Sundered Sky (§53: the eight-chapter main story); filled in by the Story block after Skysailing.
local Story={verbs={storyTalk=true,storyInspect=true,storyPuzzle=true,storyBoss=true,storyLeave=true,storyLamp=true,storyWarp=true}}
-- The Hollow Crypts (§60: barrow mounds, Warden chambers, the tunnel maze, the chest, repairs); filled in by the Hollow Crypts block after Story.
local Crypts={verbs={cryptDig=true,cryptDoor=true,cryptChest=true,cryptLeave=true,cryptRepair=true,cryptTravel=true}}
-- One-time coins for each newly reached skill level.
local function levelCoins(p,skill,newLevel)
	p.levelRewards=p.levelRewards or {}
	local rewarded=p.levelRewards[skill] or 1
	if newLevel>rewarded then
		local coins=0
		for lvl=rewarded+1,newLevel do coins+=Data.levelCoinReward(lvl) end
		p.levelRewards[skill]=newLevel
		p.coins+=coins
		note(p,skill.." level "..newLevel.."! +"..coins.." coins")
		if Features.announce then Features.announce(p,{kind="skill",skill=skill,level=newLevel,coins=coins}) end -- §31 SKILL LEVEL UP
	end
end
-- Every XP grant: OSRS curve with cap, active pet share, one-time level coins.
-- source (optional): "worker" for idle worker claims, which skip every pet
-- hook (the pet's player-XP multiplier, its XP share and Taming, skilling-pet
-- rolls); pets reward the player's own active play only.
-- §36 council perk (QC L3): +XP in a skill category (capped), applied once to
-- the player's own grant after pet multipliers (never to the pet's share, so it
-- cannot compound through Taming). The input is floored; stochastic rounding
-- keeps the bonus exact on average for small grants (XP is stored in whole points).
local function councilXp(skill,amount)
	amount=math.max(0,math.floor(amount))
	if Council.xpMult and amount>0 then
		local mult=Council.xpMult(skill)
		if mult>1 then
			local boosted=amount*mult
			amount=math.floor(boosted)
			if roll()<boosted-amount then amount+=1 end
		end
	end
	return amount
end
local function grantXp(p,skill,amount,source)
	if not Data.Skills[skill] or type(amount)~="number" or amount<=0 then return end
	if source=="worker" then
		local _,newLevel=Progression.addXp(p,skill,councilXp(skill,amount))
		return levelCoins(p,skill,newLevel)
	end
	if source=="lectern" then
		-- §41 QC L2: the Lumen Lectern's audited daily caps (A.dailyMaxXp) are
		-- flat XP: no pet or council multipliers and no pet XP.
		local _,newLevel=Progression.addXp(p,skill,amount)
		return levelCoins(p,skill,newLevel)
	end
	-- Pets depth: the summoned pet's XP abilities raise the player's grant; the
	-- pet itself shares the base amount, and its gain trains Taming.
	local _,newLevel=Progression.addXp(p,skill,councilXp(skill,amount*Progression.petSkillXpMult(p,skill)))
	local pet,petDef=Progression.activePet(p)
	local petLevel=pet and pet.level
	-- Taming is earned from pets, so it never feeds them back.
	local petGain,petNotional=0,0
	if skill~="Taming" then _,petGain,petNotional=Progression.addPetXp(p,skill,amount) end
	if pet and pet.level>petLevel then note(p,petDef.name.." pet level "..pet.level.."!") end
	if Pets.tamingShare and (petGain or 0)>0 then Pets.tamingShare(p,petGain) end
	-- §41: Roost tethers share what the summoned pet earned (or, at max level, would have earned).
	if QoL.tetherShare and (petNotional or 0)>0 then QoL.tetherShare(p,petNotional) end
	if Pets.skillRoll then Pets.skillRoll(p,skill,amount) end
	levelCoins(p,skill,newLevel)
end
local function collect(p,item,count)
	local before=p.collection[item] or 0
	p.items[item]=(p.items[item] or 0)+count
	p.collection[item]=before+count
	if Logs.collect then Logs.collect(p,item,count) end -- Commissions & Logs: Collection Log credit
	if not collectionSet[item] then return end
	-- §31: COLLECTION UNLOCKED on the first lifetime unit of a collection item.
	if before<=0 and count>0 and Features.announce then Features.announce(p,{kind="collection",item=item}) end
	p.collectionRewards=p.collectionRewards or {}
	local tier=Progression.collectionTier(p,item)
	local claimed=p.collectionRewards[item] or 0
	if tier>claimed then
		local coins=0
		for t=claimed+1,tier do coins+=Data.collectionTierReward(t).coins end
		p.collectionRewards[item]=tier
		p.coins+=coins
		note(p,Data.Items[item].name.." collection tier "..tier.."! +"..coins.." coins")
		if Features.announce then
			Features.announce(p,{kind="collectionTier",item=item,tier=tier}) -- §31
			-- Polish: a tier that unlocks a worker type announces it (SkyBlock's minion recipe unlock).
			for _,t in ipairs(Data.Features.workerUnlocks(item,claimed,tier)) do
				-- Polish QC L3: when the worker's skill level gate is not met yet, say so.
				local gated=type(t.skill)=="string" and (tonumber(t.level) or 0)>level(p.xp[t.skill])
				Features.announce(p,{kind="workerRecipe",item=item,worker=t.id,tier=t.collectionTier,
					skill=if gated then t.skill else nil,level=if gated then t.level else nil})
				note(p,"Worker recipe unlocked: "..t.name..(if gated then "! Available at "..t.skill.." "..t.level.."." else "! Assign it at your worker slots."))
			end
		end
		if Mastery.tokenNote then Mastery.tokenNote(p,claimed,tier) end
	end
end
-- §34 HUD depth: snapshot sequence numbers and the pickup feed.
-- HudFeed.seq[player] stamps every snapshot (snapshot.seq, monotonically rising
-- per player per server) so clients print a snapshot's message once even when
-- the atlas replays it to a late-starting script. HudFeed.pending[p] collects
-- what came from gathering, fishing, loot and kill drops (pickup / HudFeed.coins
-- at those call sites only: never bank withdrawals, trades, market collects,
-- crafting or shop buys) and is handed out once as snapshot.pickups = {{id, n}}.
-- Both tables are strong (player / profile keys) and cleared by forget().
local HudFeed={seq={},pending={},MAX=24}
function HudFeed.push(p,id,n)
	if type(n)~="number" or n<=0 then return end
	local list=HudFeed.pending[p] or {}
	HudFeed.pending[p]=list
	for _,e in ipairs(list) do if e.id==id then e.n+=n return end end
	if #list<HudFeed.MAX then table.insert(list,{id=id,n=n}) end
end
function HudFeed.coins(p,n) HudFeed.push(p,"coins",n) end
function HudFeed.take(p)
	local list=HudFeed.pending[p]
	HudFeed.pending[p]=nil
	return list
end
function HudFeed.stamp(player)
	local n=(HudFeed.seq[player] or 0)+1
	HudFeed.seq[player]=n
	return n
end
-- collect() for gathered / looted / dropped / fished items (feeds the pickup feed).
local function pickup(p,item,count)
	collect(p,item,count)
	HudFeed.push(p,item,count)
end
local function spend(p,cost)
	for item,n in pairs(cost) do
		if (p.items[item] or 0)<n then return false end
	end
	for item,n in pairs(cost) do p.items[item]-=n end
	return true
end
-- Gear depth (Data.Gear): Reforge Anvil, reforge stones, essence stars and tomes.
-- Items are stackable counts per id, so upgrades are bound to the item id like
-- enchants: p.reforges[id]=reforgeId, p.stars[id]=1..5, p.books[id]={tempering,masterwork}.
-- Equipped and bagged items may be upgraded; Ironman journals use every verb.
local Gear={verbs={}}
do
	local G=Data.Gear
	local function owned(p,item)
		local def=validId(item) and Data.Items[item]
		local category=def and G.category(def)
		if not category then return nil,"Choose a weapon, armor piece, tool or accessory to upgrade." end
		if (p.items[item] or 0)<1 then return nil,"You do not own "..def.name.."." end
		if def.cryptWorn then return nil,"Repair "..def.name.." first: its upgrades live on the pristine piece." end -- §60 QC M3
		return def,category
	end
	local function split(item)
		if not validId(item) then return nil end
		return string.match(item,"^(%w+):(%w+)$")
	end
	-- reforge "itemId": random reforge for coins (never the current one).
	function Gear.verbs.reforge(p,item)
		local def,category=owned(p,item)
		if not def then return category end
		local cost=G.reforgeCost(p,item)
		if p.coins<cost then return "Reforging "..def.name.." costs "..cost.." coins." end
		local before=G.reforgeOf(p,item)
		local after=G.rollReforge(def,before,roll())
		if not after then return def.name.." cannot be reforged." end
		p.coins-=cost
		p.reforges[item]=after
		p.started=true
		return "Reforged "..def.name..": "..(if before then G.Reforges[before].name.." → " else "")..G.Reforges[after].name.." • -"..cost.." coins."
	end
	-- reforgeStone "itemId:stoneId": a specific reforge, consuming the stone plus the anvil fee.
	function Gear.verbs.reforgeStone(p,item)
		local target,stoneId=split(item)
		if not target then return "Choose an item and a reforge stone." end
		local def,category=owned(p,target)
		if not def then return category end
		local stone=Data.Items[stoneId]
		local reforgeId=stone and stone.reforgeStone
		if not reforgeId then return "Choose a reforge stone." end
		local reforge=G.Reforges[reforgeId]
		if (p.items[stoneId] or 0)<1 then return "You have no "..stone.name.."." end
		if not G.reforgeFits(reforgeId,def) then return reforge.name.." cannot be applied to "..def.name.."." end
		if G.reforgeOf(p,target)==reforgeId then return def.name.." is already "..reforge.name.."." end
		local cost=G.reforgeCost(p,target)
		if p.coins<cost then return "Applying "..stone.name.." costs "..cost.." coins." end
		spend(p,{[stoneId]=1})
		p.coins-=cost
		p.reforges[target]=reforgeId
		p.started=true
		return def.name.." reforged "..reforge.name.." with "..stone.name.." • -"..cost.." coins."
	end
	-- star "itemId": next star for essence + coins (weapons, armor and tools).
	function Gear.verbs.star(p,item)
		local def,category=owned(p,item)
		if not def then return category end
		if not G.canStar(category) then return "Accessories cannot be starred." end
		local stars=G.starsOf(p,item)
		if stars>=G.STAR_MAX then return def.name.." already has "..G.STAR_MAX.." stars." end
		local cost=G.starCost(def,stars+1)
		local essence=Data.Items[cost.essence]
		if (p.items[cost.essence] or 0)<cost.amount then return "Star "..(stars+1).." needs "..cost.amount.." "..essence.name.."." end
		if p.coins<cost.coins then return "Star "..(stars+1).." costs "..cost.coins.." coins." end
		spend(p,{[cost.essence]=cost.amount})
		p.coins-=cost.coins
		p.stars[item]=stars+1
		p.started=true
		return def.name.." starred "..string.rep("★",stars+1).." • -"..cost.amount.." "..essence.name..", -"..cost.coins.." coins."
	end
	-- tome "itemId:tomeId": Tempering (stacking, weapons/armor) or Masterwork (rarity +1, once).
	function Gear.verbs.tome(p,item)
		local target,tomeId=split(item)
		if not target then return "Choose an item and a tome." end
		local def,category=owned(p,target)
		if not def then return category end
		if not G.Tomes[tomeId] then return "Choose a Tempering Tome or a Masterwork Tome." end
		if (p.items[tomeId] or 0)<1 then return "You have no "..Data.Items[tomeId].name.."." end
		local book=G.bookOf(p,target)
		local message
		if tomeId=="TemperingTome" then
			if not G.canTemper(category) then return "Tempering Tomes apply to weapons and armor." end
			if book.tempering>=G.TEMPERING_MAX then return def.name.." already holds "..G.TEMPERING_MAX.." Tempering Tomes." end
			book.tempering+=1
			message=def.name.." tempered ("..book.tempering.."/"..G.TEMPERING_MAX..")."
		else
			if book.masterwork then return def.name.." is already a masterwork." end
			if def.rarity==Data.RarityOrder[#Data.RarityOrder] then return def.name.." is already "..def.rarity.."." end
			book.masterwork=true
			message=def.name.." is now a "..G.bumpRarity(def.rarity).." masterwork."
		end
		spend(p,{[tomeId]=1})
		p.books[target]={tempering=book.tempering,masterwork=book.masterwork or nil}
		p.started=true
		return message
	end
	-- Older saves gain empty tables; unknown items, reforges that no longer fit,
	-- and out-of-range counts are dropped or clamped.
	function Gear.migrate(profile)
		for _,key in ipairs({"reforges","stars","books"}) do
			if type(profile[key])~="table" then profile[key]={} end
		end
		for id,r in pairs(profile.reforges) do
			if not (type(id)=="string" and Data.Items[id] and type(r)=="string" and G.reforgeFits(r,Data.Items[id])) then profile.reforges[id]=nil end
		end
		for id,n in pairs(profile.stars) do
			local def=type(id)=="string" and Data.Items[id]
			local v=tonumber(n)
			if not def or not G.canStar(G.category(def)) or not v or v~=v or v<1 then profile.stars[id]=nil
			else profile.stars[id]=math.clamp(math.floor(v),1,G.STAR_MAX) end
		end
		for id,b in pairs(profile.books) do
			local def=type(id)=="string" and Data.Items[id]
			if not def or not G.category(def) or type(b)~="table" then profile.books[id]=nil
			else
				local book=G.bookOf(profile,id)
				if not G.canTemper(G.category(def)) then book.tempering=0 end
				if book.tempering==0 and not book.masterwork then profile.books[id]=nil
				else profile.books[id]={tempering=book.tempering,masterwork=book.masterwork or nil} end
			end
		end
	end
	function Gear.view(p) return {reforges=p.reforges,stars=p.stars,books=p.books,masterStars=p.masterStars} end -- masterStars: Dungeon endgame
end
-- True when an item id carries upgrades bound to it (reforge, stars, master
-- stars, tomes or enchantments). Shared by every "last copy" rule: Museum
-- donations, faction crests and the satchel's sell / drop (§29) all keep one
-- upgraded copy back.
-- Upgrades are read through Data.Gear.isUpgraded (valid reforge, stars, tempering /
-- masterwork tome, Gear.Layers such as master stars), so an empty or stale record
-- (a reforge id that no longer exists, a book with nothing applied) never locks
-- an item; enchantments are checked here (they live outside Gear.view).
function Gear.upgraded(p,id)
	if Data.Crypts then id=Data.Crypts.upgradeKey(id) end -- §60 QC M3: a worn crypt twin shares its pristine id's upgrades
	if Data.Gear and Data.Gear.isUpgraded(p,id) then return true end
	return type(p.enchants)=="table" and type(p.enchants[id])=="table" and next(p.enchants[id])~=nil
end
-- Workers depth (Data.Workers): up to 12 slots unlocked by unique worker crafts,
-- a type per gathering resource tier plus combat workers, fuel, two upgrade
-- slots, a chest, Condensed/Radiant pressing and an auto-seller. Output is
-- settled lazily from server os.time() (Data.Workers.settle), capped by storage
-- and Data.Workers.MAX_ACCRUAL; claims empty the store exactly once.
-- Worker record: {resource=typeId, tier, lastClaim, carry, store={id=n}, made,
-- coins, bonusCarry, fuel={id,expires|permanent}, upgrades={id|false,id|false}, chest}.
local Workers={verbs={}}
do
	local W=Data.Workers
	for _,verb in ipairs({"worker","workerBuild","workerResource","workerAssign","workerUpgrade","claim","workerClaim","workerClaimAll",
		"workerFuel","workerUnfuel","workerInstall","workerRemove","workerBlueprint"}) do Workers.verbs[verb]=true end
	local function int(n,lo,hi)
		n=tonumber(n)
		return n~=nil and n==n and n%1==0 and n>=lo and n<=hi
	end
	local function haste(p) return math.clamp(tonumber(p and p.perkWorkerHaste) or 0,0,Data.MAX_WORKER_HASTE) end
	-- Sanitise one stored record; nil when unusable.
	local function clean(w,now)
		if type(w)~="table" then return nil end
		local out={resource=if W.TypeById[w.resource] then w.resource else "Ore"}
		out.tier=math.clamp(math.floor(tonumber(w.tier) or 1),1,#Data.WorkerTiers)
		local last=tonumber(w.lastClaim)
		out.lastClaim=if last and last==last then math.min(math.floor(last),now) else now
		out.carry=if int(w.carry,0,1e9) then w.carry else 0
		out.made=if int(w.made,0,W.MAX_STORE*W.RATIO) then w.made else 0
		out.coins=if int(w.coins,0,1e12) then w.coins else 0
		out.bonusCarry=if int(w.bonusCarry,0,1000) then w.bonusCarry else 0
		out.collectCarry=if int(w.collectCarry,0,W.COMBAT_COLLECTION_DIV-1) then w.collectCarry else 0
		out.store={}
		local output=W.TypeById[out.resource].output
		local press=W.Press[output]
		local allowed={[output]=true,[press.condensed]=true,[press.radiant]=true}
		for _,u in pairs(W.Upgrades) do if u.bonus then allowed[u.bonus.item]=true end end
		if type(w.store)=="table" then
			for id,n in pairs(w.store) do
				if allowed[id] and int(n,1,W.MAX_STORE) then out.store[id]=n end
			end
		end
		local fuel=type(w.fuel)=="table" and W.Fuels[w.fuel.id]
		if fuel then
			if fuel.permanent then out.fuel={id=fuel.id,permanent=true}
			elseif int(w.fuel.expires,0,now+fuel.duration*W.FUEL_STACK) then out.fuel={id=fuel.id,expires=w.fuel.expires} end
		end
		out.upgrades={false,false}
		local groups={}
		if type(w.upgrades)=="table" then
			for i=1,W.UPGRADE_SLOTS do
				local u=W.Upgrades[w.upgrades[i]]
				if u and not groups[u.group] then groups[u.group]=true; out.upgrades[i]=u.id end
			end
		end
		out.chest=if W.Chests[w.chest] then w.chest else nil
		return out
	end
	-- Fleet with one-time migration of pre-fleet saves and bounded sanitising.
	function Workers.fleet(p)
		if not p.workers then
			p.workers={}
			if p.worker then p.workers[1]={resource=p.workerResource or "Ore",tier=1,lastClaim=p.lastClaim} end
		end
		if not p.workersClean then
			local now=os.time()
			local fleet={}
			if type(p.workers)=="table" then
				for slot=1,W.MAX_SLOTS do
					local w=clean(p.workers[slot],now)
					if not w then break end
					fleet[slot]=w
				end
			end
			p.workers=fleet
			if type(p.workerUniques)~="table" then
				-- First depth load: credit every tier the legacy workers already reached.
				p.workerUniques={}
				for _,w in ipairs(fleet) do for t=1,w.tier do W.addUnique(p.workerUniques,w.resource,t) end end
			else
				local uniques={}
				for typeId,mask in pairs(p.workerUniques) do
					if W.TypeById[typeId] and int(mask,1,2^#Data.WorkerTiers-1) then uniques[typeId]=mask end
				end
				p.workerUniques=uniques
			end
			-- Session-only flag (stripped before saving) so sanitising runs once per load.
			p.workersClean=true
		end
		return p.workers
	end
	function Workers.migrate(p) p.workersClean=nil; Workers.fleet(p) end
	function Workers.slots(p) return W.slotsFor(W.uniqueCount(p.workerUniques)) end
	function Workers.allowed(p,typeId)
		local t=type(typeId)=="string" and W.TypeById[typeId]
		if not t then return false,"Choose a gathering resource such as Ore, Timber, Herb or Fish, or a combat worker." end
		if t.collectionTier<=0 then return true end
		local name=if t.kind=="gather" then Data.Items[t.output].name else t.name
		if level(p.xp[t.skill])<t.level then return false,name.." workers require "..t.skill.." "..t.level.."." end
		if Progression.collectionTier(p,t.output)<t.collectionTier then
			return false,"Reach "..Data.Items[t.output].name.." collection tier "..t.collectionTier.." ("..Progression.collectionThreshold(t.output,t.collectionTier).." lifetime) to assign workers."
		end
		-- Region-exclusive resources: the region must be unlocked (Workers.regionAllowed
		-- is bound to regionAllowed once that local is defined below).
		if t.region and not (Workers.regionAllowed and Workers.regionAllowed(p,t.region)) then
			local region=Data.RegionById[t.region]
			return false,name.." workers require "..(region and region.name or t.region).." to be unlocked."
		end
		return true
	end
	-- Why the worker in `slot` cannot run right now (nil when it works): its type
	-- is no longer allowed, or earlier slots already fill the type/combat cap.
	-- Idle workers keep their stored output but produce nothing.
	function Workers.idle(p,slot)
		local fleet=Workers.fleet(p)
		local w=fleet[slot]
		if not w then return nil end
		local allowed,why=Workers.allowed(p,w.resource)
		if not allowed then return why end
		return W.capReason(fleet,slot,w.resource,false)
	end
	local function settle(p,w)
		local now=os.time()
		local slot=table.find(Workers.fleet(p),w)
		local idle=slot and Workers.idle(p,slot)
		if idle then
			w.store=w.store or {}
			w.lastClaim=now; w.carry=0
			if W.activeFuel(w,now)==nil then w.fuel=nil end
			return 0
		end
		if Council.workerWork then Council.workerWork(w,now,W.MAX_ACCRUAL) end -- §36 council perk: workers work faster this term (capped)
		return W.settle(w,now,haste(p))
	end
	function Workers.ready(p)
		local w=Workers.fleet(p)[1]
		if not w then return 0 end
		settle(p,w)
		return W.storeCount(w.store)
	end
	local function costText(cost)
		local parts={}
		for id,n in pairs(cost) do table.insert(parts,n.." "..(Data.Items[id] and Data.Items[id].name or id)) end
		table.sort(parts)
		return table.concat(parts,", ")
	end
	function Workers.state(p)
		local now,h=os.time(),haste(p)
		local result={}
		for slot,w in ipairs(Workers.fleet(p)) do
			settle(p,w)
			local idle=Workers.idle(p,slot)
			local t=W.TypeById[w.resource]
			local fuel=W.activeFuel(w,now)
			local press,sell,bonus=W.effects(w)
			local cap=W.capacity(w)
			local stored=W.storeCount(w.store)
			result[slot]={slot=slot,resource=w.resource,name=t.name,kind=t.kind,output=t.output,tier=w.tier,maxTier=#Data.WorkerTiers,
				ready=stored,capacity=cap,interval=W.interval(w.resource,w.tier,h),speed=W.speedPercent(w,now),
				perHour=if idle then 0 else math.floor(W.perHour(w,now,h)*10+0.5)/10,full=stored>=cap,store=table.clone(w.store),coins=w.coins or 0,
				fuel=fuel and {id=fuel.id,permanent=fuel.permanent,speed=fuel.speed,remaining=if fuel.permanent then nil else w.fuel.expires-now} or nil,
				upgrades={w.upgrades[1] or false,w.upgrades[2] or false},chest=w.chest,press=press,autoSell=sell~=nil,bonus=bonus and bonus.item or nil,
				upgradeCost=if w.tier<#Data.WorkerTiers then W.upgradeCost(w.tier+1,w.resource) else nil,idle=idle}
		end
		return result
	end
	function Workers.info(p)
		local count=W.uniqueCount(p.workerUniques)
		return {slots=Workers.slots(p),maxSlots=W.MAX_SLOTS,uniques=count,nextAt=W.nextSlotAt(count),crafted=table.clone(p.workerUniques or {}),
			built=#Workers.fleet(p),buildCost=if #p.workers<W.MAX_SLOTS then W.buildCost(#p.workers+1) else nil}
	end
	local function record(p,typeId,tier)
		local before=Workers.slots(p)
		if W.addUnique(p.workerUniques,typeId,tier) then
			local after=Workers.slots(p)
			if after>before then note(p,"Unique worker crafts "..W.uniqueCount(p.workerUniques).."! Worker slot "..after.." unlocked.") end
			return true
		end
		return false
	end
	Workers.record=record
	-- Credit stored output to the satchel; Condensed/Radiant forms count their
	-- raw units toward the raw collection. Returns items, resource, xp, coins.
	function Workers.claim(p,slot)
		local w=Workers.fleet(p)[slot or 1]
		if not w then return 0,"Ore",0,0 end
		settle(p,w)
		local t=W.TypeById[w.resource]
		local count=0
		local store=w.store
		w.store={}
		local ids={}
		for id in pairs(store) do table.insert(ids,id) end
		table.sort(ids)
		for _,id in ipairs(ids) do
			local n=store[id]
			count+=n
			local source=W.PressSource[id]
			if t.kind=="combat" then
				-- Combat-worker output credits its collection at 1/COMBAT_COLLECTION_DIV
				-- (25%); the remainder carries to the next claim.
				local raw=if source then source.raw else id
				local units=n*(if source then source.units else 1)
				p.items[id]=(p.items[id] or 0)+n
				if raw==t.output then
					local total=(w.collectCarry or 0)+units
					w.collectCarry=total%W.COMBAT_COLLECTION_DIV
					units=total
				end
				p.collection[raw]=(p.collection[raw] or 0)+units//W.COMBAT_COLLECTION_DIV
				collect(p,raw,0)
			elseif source then
				p.items[id]=(p.items[id] or 0)+n
				p.collection[source.raw]=(p.collection[source.raw] or 0)+n*source.units
				collect(p,source.raw,0)
			else
				collect(p,id,n)
			end
		end
		local xp=(w.made or 0)*t.xp
		w.made=0
		if xp>0 then grantXp(p,t.skill,xp,"worker") end -- Pets depth: no pet hooks on idle XP
		local coins=w.coins or 0
		w.coins=0
		w.sold=nil
		if coins>0 then p.coins+=coins end
		if slot==1 or slot==nil then p.lastClaim=w.lastClaim; p.workerResource=w.resource end
		return count,w.resource,xp,coins
	end
	local function slotOf(p,raw)
		local slot=tonumber(raw)
		if not int(slot,1,W.MAX_SLOTS) then return nil end
		return slot,Workers.fleet(p)[slot]
	end
	local function split(item)
		if not validId(item) then return nil end
		return string.match(item,"^(%d+):(%w+)$")
	end
	local function restart(p,slot,w)
		w.lastClaim=os.time(); w.carry=0
		if slot==1 then p.lastClaim=w.lastClaim end
	end
	function Workers.action(player,p,verb,item)
		local fleet=Workers.fleet(p)
		if verb=="workerResource" or verb=="workerAssign" then
			local slot,typeId=1,item
			if verb=="workerAssign" then
				local raw,name=split(item)
				slot,typeId=tonumber(raw),name
			end
			local w=int(slot,1,W.MAX_SLOTS) and fleet[slot]
			if not w then return "Build this worker first." end
			local allowed,why=Workers.allowed(p,typeId)
			if not allowed then return why end
			if typeId==w.resource then return "Worker already gathering "..typeId.."." end
			local capped=W.capReason(fleet,slot,typeId,true)
			if capped then return capped end
			local count,previous=Workers.claim(p,slot)
			w.resource=typeId
			w.collectCarry=0
			restart(p,slot,w)
			if slot==1 then p.workerResource=typeId end
			return "Worker "..slot.." now "..W.TypeById[typeId].name.." • collected "..count.." "..previous.."."
		elseif verb=="worker" or verb=="workerBuild" then
			local raw,typeId=if verb=="worker" then "1" else item,nil
			if verb=="workerBuild" and validId(item) and string.find(item,":",1,true) then raw,typeId=split(item) end
			local slot=tonumber(raw)
			local unlocked=Workers.slots(p)
			if not int(slot,1,W.MAX_SLOTS) then return "Choose a worker slot from 1 to "..W.MAX_SLOTS.."." end
			if fleet[slot] then return "This worker is already active." end
			if slot~=#fleet+1 then return "Build the previous worker first." end
			if slot>unlocked then
				return "Worker slot "..slot.." unlocks at "..W.SlotUniques[slot-W.BASE_SLOTS].." unique worker crafts (you have "..W.uniqueCount(p.workerUniques)..")."
			end
			typeId=typeId or "Ore"
			local allowed,why=Workers.allowed(p,typeId)
			if not allowed then return why end
			local capped=W.capReason(fleet,slot,typeId,true)
			if capped then return capped end
			local cost=W.buildCost(slot)
			if not spend(p,cost) then return "Worker needs "..cost.Timber.." Timber and "..cost.Ore.." Ore." end
			fleet[slot]={resource=typeId,tier=1,lastClaim=os.time(),carry=0,store={},made=0,coins=0,bonusCarry=0,upgrades={false,false}}
			record(p,typeId,1)
			p.worker=true
			p.started=true
			if slot==1 then p.lastClaim=os.time(); p.workerResource=typeId end
			return "Worker "..slot.." built • "..W.TypeById[typeId].name.." gathers 1 every "..W.interval(typeId,1,haste(p)).." s, including offline."
		elseif verb=="workerUpgrade" then
			local slot,w=slotOf(p,item)
			if not w then return "Build this worker first." end
			if w.tier>=#Data.WorkerTiers then return "Worker is at maximum tier." end
			local tier=w.tier+1
			local cost=W.upgradeCost(tier,w.resource)
			if not spend(p,cost) then return "Upgrade needs "..costText(cost).."." end
			Workers.claim(p,slot)
			w.tier=tier
			restart(p,slot,w)
			record(p,w.resource,tier)
			return "Worker "..slot.." upgraded to tier "..tier..". Completed output collected; new cycle started."
		elseif verb=="claim" or verb=="workerClaim" then
			local slot=if verb=="claim" then 1 else tonumber(item)
			if not int(slot,1,W.MAX_SLOTS) or not fleet[slot] then return "Build this worker first." end
			local n,typeId,xp,coins=Workers.claim(p,slot)
			if n<1 and coins<1 then return "Next resource is still being gathered." end
			local t=W.TypeById[typeId]
			return "Collected "..n.." worker "..t.output..(coins>0 and (" and "..coins.." auto-sold coins") or "").." • +"..xp.." "..t.skill.." XP."
		elseif verb=="workerClaimAll" then
			local items,coins=0,0
			for slot in ipairs(fleet) do
				local n,_,_,c=Workers.claim(p,slot)
				items+=n; coins+=c
			end
			if items<1 and coins<1 then return "Your workers are still gathering." end
			return "Collected "..items.." items"..(coins>0 and (" and "..coins.." coins") or "").." from "..#fleet.." workers."
		elseif verb=="workerFuel" then
			-- "slot:FuelId" or "slot:FuelId:n" (n burns of the same fuel, 1..64).
			local raw,fuelId,amount
			if validId(item) then raw,fuelId,amount=string.match(item,"^(%d+):(%w+):?(%d*)$") end
			local slot,w=slotOf(p,raw)
			if not w then return "Build this worker first." end
			local f=W.Fuels[fuelId]
			if not f then return "Choose a worker fuel." end
			local n=if amount and amount~="" then tonumber(amount) else 1
			if not int(n,1,W.FUEL_STACK) or (f.permanent and n~=1) then return "Add between 1 and "..W.FUEL_STACK.." fuel at a time." end
			if (p.items[fuelId] or 0)<n then return "You need "..n.." "..Data.Items[fuelId].name.."." end
			settle(p,w)
			local now=os.time()
			local active=W.activeFuel(w,now)
			if active and active.id~=fuelId then return "Worker "..slot.." is burning "..Data.Items[active.id].name..". Remove it or let it burn out first." end
			if f.permanent then
				if active then return "Worker "..slot.." already holds "..Data.Items[fuelId].name.."." end
				p.items[fuelId]-=n
				w.fuel={id=fuelId,permanent=true}
				return "Worker "..slot.." fuelled with "..Data.Items[fuelId].name.." • +"..f.speed.."% speed, permanently."
			end
			local from=if active then w.fuel.expires else now
			local expires=from+f.duration*n
			if expires-now>f.duration*W.FUEL_STACK then return "Worker "..slot.." can hold at most "..W.FUEL_STACK.." "..Data.Items[fuelId].name.."." end
			p.items[fuelId]-=n
			w.fuel={id=fuelId,expires=expires}
			return "Worker "..slot.." fuelled • +"..f.speed.."% speed for "..math.floor((expires-now)/60+0.5).." min."
		elseif verb=="workerUnfuel" then
			local slot,w=slotOf(p,item)
			if not w then return "Build this worker first." end
			settle(p,w)
			local f=W.activeFuel(w,os.time())
			if not f then w.fuel=nil; return "Worker "..slot.." has no fuel." end
			w.fuel=nil
			if f.permanent then
				p.items[f.id]=(p.items[f.id] or 0)+1
				return "Removed "..Data.Items[f.id].name.." from worker "..slot.." (returned to your satchel)."
			end
			return "Worker "..slot.." fuel removed. Burnt fuel is not returned."
		elseif verb=="workerInstall" then
			local raw,partId=split(item)
			local slot,w=slotOf(p,raw)
			if not w then return "Build this worker first." end
			local u,chest=W.Upgrades[partId],W.Chests[partId]
			if not u and not chest then return "Choose a worker upgrade or chest." end
			if (p.items[partId] or 0)<1 then return "You need a "..Data.Items[partId].name.."." end
			settle(p,w)
			if chest then
				if w.chest==partId then return "Worker "..slot.." already has a "..Data.Items[partId].name.."." end
				p.items[partId]-=1
				local old=w.chest
				if old then p.items[old]=(p.items[old] or 0)+1 end
				w.chest=partId
				return "Installed "..Data.Items[partId].name.." on worker "..slot.." • storage "..W.capacity(w).."."..(old and (" "..Data.Items[old].name.." returned.") or "")
			end
			local free
			for i=1,W.UPGRADE_SLOTS do
				local current=W.Upgrades[w.upgrades[i]]
				if current and current.group==u.group then return "Worker "..slot.." already has a "..Data.Items[current.id].name.." (one of each kind)." end
				if not current and not free then free=i end
			end
			if not free then return "Worker "..slot.." has no free upgrade slot. Remove an upgrade first." end
			p.items[partId]-=1
			w.upgrades[free]=partId
			return "Installed "..Data.Items[partId].name.." on worker "..slot.."."
		elseif verb=="workerRemove" then
			-- "slot:1" / "slot:2" (upgrade slot) or "slot:chest".
			local raw,which=split(item)
			local slot,w=slotOf(p,raw)
			if not w then return "Build this worker first." end
			settle(p,w)
			local id
			if which=="chest" then id=w.chest; w.chest=nil
			elseif which=="1" or which=="2" then id=w.upgrades[tonumber(which)] or nil; w.upgrades[tonumber(which)]=false
			else return "Choose upgrade slot 1, 2 or the chest." end
			if not id then return "Nothing installed there." end
			p.items[id]=(p.items[id] or 0)+1
			return "Removed "..Data.Items[id].name.." from worker "..slot.." (returned to your satchel)."
		elseif verb=="workerBlueprint" then
			-- "TypeId:tier": draft a unique worker (counts toward slots) without building it.
			local typeId,rawTier
			if validId(item) then typeId,rawTier=string.match(item,"^(%w+):(%d)$") end
			local tier=tonumber(rawTier)
			local t=typeId and W.TypeById[typeId]
			if not t or not int(tier,1,#Data.WorkerTiers) then return "Choose a worker type and tier 1-"..#Data.WorkerTiers.."." end
			local allowed,why=Workers.allowed(p,typeId)
			if not allowed then return why end
			if W.hasUnique(p.workerUniques,typeId,tier) then return t.name.." tier "..tier.." is already crafted." end
			if tier>1 and not W.hasUnique(p.workerUniques,typeId,tier-1) then return "Craft "..t.name.." tier "..(tier-1).." first." end
			local cost=W.blueprintCost(typeId,tier)
			if not spend(p,cost) then return "Blueprint needs "..costText(cost).."." end
			record(p,typeId,tier)
			p.started=true
			return "Crafted unique "..t.name.." tier "..tier.." • "..W.uniqueCount(p.workerUniques).." unique worker crafts."
		end
		return "Unknown worker action."
	end
end
local function recipeState(p)
	local result={}
	for _,item in ipairs({"Pickaxe","Blade","Tonic","AlloyIngot","AetherIngot","ReinforcedPickaxe","Skyplate","Stormblade","ExpeditionRation"}) do
		local skill=if consumables[item] then "Alchemy" else "Smithing"
		local required=recipeLevels[item] or 1
		local unlocked=level(p.xp[skill])>=required
		for material,amount in pairs(recipeGates[item]) do if (p.collection[material] or 0)<amount then unlocked=false end end
		table.insert(result,{id=item,costs=table.clone(recipes[item]),skill=skill,level=required,collection=table.clone(recipeGates[item]),
			description=recipeDescriptions[item],repeatable=repeatableRecipes[item]==true,unlocked=unlocked,xp=if item=="AlloyIngot" then 16 else 24})
	end
	return result
end
-- Regions: Data.Regions requirements (quest = completed guild contracts).
local function regionAllowed(p,region)
	local def=type(region)=="string" and Data.RegionById[region]
	if not def then return false end
	local requires=def.requires or {}
	if requires.quest and (p.questCompleted or 0)<requires.quest then return false end
	for skill,lvl in pairs(requires.skills or {}) do
		if level(p.xp[skill])<lvl then return false end
	end
	-- Endgame: quest-gated regions (the Shattered Crown needs Crown of the Tempest).
	for _,id in ipairs(requires.questsDone or {}) do
		if not (type(p.questsDone)=="table" and p.questsDone[id]) then return false end
	end
	return true
end
Workers.regionAllowed=regionAllowed -- Workers depth: region-exclusive worker types
local function regionRequirement(def)
	local parts={}
	local requires=def.requires or {}
	if requires.quest then table.insert(parts,"Complete "..requires.quest.." guild contracts") end
	local skills={}
	for skill in pairs(requires.skills or {}) do table.insert(skills,skill) end
	table.sort(skills)
	for _,skill in ipairs(skills) do table.insert(parts,skill.." "..requires.skills[skill]) end
	for _,id in ipairs(requires.questsDone or {}) do
		local q=Data.QuestById[id]
		table.insert(parts,"the quest "..(q and q.title or id))
	end
	return table.concat(parts,", ")
end
local function regionDenied(region)
	if region=="Skyreach" then return "Claim the Skyreach charter in your journal before entering this region." end
	local def=type(region)=="string" and Data.RegionById[region]
	if not def then return "That region is not on the guild charts." end
	return def.name.." requires "..regionRequirement(def).."."
end
------------------------------------------------------------------------------
-- Quests, achievement diaries and Carpentry construction (Quests team).
-- Every check reads profile state server-side (Data.describeCheck kinds).
-- Stat perks go to p.perkStats under "quest:", "diary:" and "furniture:" keys
-- (Progression.computeStats adds them); non-stat perks are p.perkAccessorySlots
-- and p.perkWorkerHaste. All three are rebuilt from the source records by
-- Journal.refresh, so they can never drift from what the player has earned.
------------------------------------------------------------------------------
local Journal={}
do
	local tierIndex={}
	for i,name in ipairs(Data.DiaryTiers) do tierIndex[name]=i end
	local perkPrefixes={"quest:","diary:","furniture:"}
	-- Accessory slots from perks: until Progression.accessorySlots reads
	-- p.perkAccessorySlots itself (lead sets Progression.perkSlotsIntegrated),
	-- the server extends it here so the bag verb and active accessories agree.
	if not Progression.perkSlotsIntegrated then
		local baseSlots=Progression.accessorySlots
		Progression.perkSlotsIntegrated=true
		Progression.accessorySlots=function(p)
			local bonus=math.clamp(math.floor(tonumber(p and p.perkAccessorySlots) or 0),0,Data.MAX_PERK_SLOTS)
			return math.min(Data.AccessoryBag.maxSlots+Data.MAX_PERK_SLOTS,baseSlots(p)+bonus)
		end
	end
	function Journal.counters(p)
		local c=p.counters
		if type(c)~="table" then c={} p.counters=c end
		for _,key in ipairs({"gathers","crafts","built"}) do
			if type(c[key])~="table" then c[key]={} end
		end
		return c
	end
	function Journal.count(p,bucket,key,n)
		local list=Journal.counters(p)[bucket]
		list[key]=(list[key] or 0)+n
	end
	function Journal.questPoints(p)
		local total=(p.questCompleted or 0)*Data.CONTRACT_QUEST_POINTS
		for id in pairs(p.questsDone or {}) do
			local q=Data.QuestById[id]
			if q then total+=q.rewards.points or 0 end
		end
		return total
	end
	-- Returns have, need for one check.
	function Journal.measure(p,o)
		local kind=o.kind
		if kind=="contracts" then return p.questCompleted or 0,o.count
		elseif kind=="quest" then return if p.questsDone[o.quest] then 1 else 0,1
		elseif kind=="questPoints" then return Journal.questPoints(p),o.count
		elseif kind=="level" then return level(p.xp[o.skill]),o.level
		elseif kind=="collect" then return p.collection[o.item] or 0,o.count
		elseif kind=="collectionTier" then return Progression.collectionTier(p,o.item),o.tier
		elseif kind=="have" then return p.items[o.item] or 0,o.count
		elseif kind=="kills" then return p.bestiary[o.monster] or 0,o.count
		elseif kind=="craft" then return Journal.counters(p).crafts[o.item] or 0,o.count
		elseif kind=="gather" then return Journal.counters(p).gathers[o.region] or 0,o.count
		elseif kind=="build" then return if (Journal.counters(p).built[o.furniture] or 0)>0 then 1 else 0,1
		elseif kind=="slayer" then return Progression.slayerLevel(p.slayerXp[o.line] or 0),o.level
		elseif kind=="flag" then return if p[o.flag]==true then 1 else 0,1
		end
		return 0,1
	end
	function Journal.met(p,list)
		for _,o in ipairs(list) do
			local have,need=Journal.measure(p,o)
			if have<need then return false,o end
		end
		return true
	end
	function Journal.progress(p,list)
		local out={}
		for i,o in ipairs(list) do
			local have,need=Journal.measure(p,o)
			out[i]={math.min(have,need),need}
		end
		return out
	end
	function Journal.shortcuts(p)
		local out={}
		for id in pairs(p.questsDone) do
			local q=Data.QuestById[id]
			local region=q and q.rewards.unlock and q.rewards.unlock.shortcut
			if region then out[region]=true end
		end
		return out
	end
	-- Regions the home portal can be attuned to (needs portal furniture).
	function Journal.portalRegions(p)
		local f=Data.Furniture[p.furniture.Portal or ""]
		if not f then return {} end
		local shortcuts=Journal.shortcuts(p)
		local out={}
		for _,region in ipairs(Data.PortalRegions) do
			if shortcuts[region] or table.find(f.effect.portal,region) then table.insert(out,region) end
		end
		return out
	end
	function Journal.refresh(p)
		local perks=if type(p.perkStats)=="table" then p.perkStats else {}
		p.perkStats=perks
		for key in pairs(perks) do
			for _,prefix in ipairs(perkPrefixes) do
				if type(key)=="string" and string.sub(key,1,#prefix)==prefix then perks[key]=nil end
			end
		end
		local slots,haste=0,0
		for id in pairs(p.questsDone) do
			local q=Data.QuestById[id]
			if q.rewards.perk then perks["quest:"..id]=table.clone(q.rewards.perk) end
			local unlock=q.rewards.unlock
			if unlock then slots+=unlock.accessorySlots or 0; haste+=unlock.workerHaste or 0 end
		end
		for region,claimed in pairs(p.diaries) do
			local diary=Data.DiaryByRegion[region]
			for i=1,claimed do
				local tier=Data.DiaryTiers[i]
				perks["diary:"..region..":"..tier]=table.clone(diary.tiers[tier].perk)
			end
		end
		for hotspot,id in pairs(p.furniture) do
			local effect=Data.Furniture[id].effect
			if effect.perk then perks["furniture:"..hotspot]=table.clone(effect.perk) end
			slots+=effect.accessorySlots or 0
			haste+=effect.workerHaste or 0
		end
		p.perkAccessorySlots=math.min(Data.MAX_PERK_SLOTS,slots)
		p.perkWorkerHaste=math.min(Data.MAX_WORKER_HASTE,haste)
	end
	-- Older saves and tampered records: keep only known quests, tiers, furniture.
	function Journal.migrate(p)
		local done={}
		if type(p.questsDone)=="table" then
			for id,v in pairs(p.questsDone) do if v==true and Data.QuestById[id] then done[id]=true end end
		end
		p.questsDone=done
		local diaries={}
		if type(p.diaries)=="table" then
			for region,v in pairs(p.diaries) do
				local n=tonumber(v)
				if Data.DiaryByRegion[region] and n and n==n then
					n=math.clamp(math.floor(n),0,#Data.DiaryTiers)
					if n>0 then diaries[region]=n end
				end
			end
		end
		p.diaries=diaries
		local furniture={}
		if type(p.furniture)=="table" then
			for hotspot,id in pairs(p.furniture) do
				local f=type(id)=="string" and Data.Furniture[id]
				if f and f.hotspot==hotspot then furniture[hotspot]=id end
			end
		end
		p.furniture=furniture
		local counters=Journal.counters(p)
		for _,bucket in pairs({counters.gathers,counters.crafts,counters.built}) do
			for key,v in pairs(bucket) do
				local n=tonumber(v)
				bucket[key]=if type(key)=="string" and n and n==n and n>0 then math.floor(math.min(n,1e9)) else nil
			end
		end
		if p.homePortal~=nil and not table.find(Journal.portalRegions(p),p.homePortal) then p.homePortal=nil end
		Journal.refresh(p)
		Journal.isle.migrate(p)
	end
	-- World reads these attributes to render furniture and the home portal.
	function Journal.apply(player,p)
		for _,h in ipairs(Data.Hotspots) do player:SetAttribute("Furniture"..h.id,p.furniture[h.id] or "") end
		player:SetAttribute("HomePortal",p.homePortal or "")
		Journal.isle.apply(player,p)
	end
	local function addItems(p,items)
		for id,n in pairs(items or {}) do p.items[id]=(p.items[id] or 0)+n end
	end
	function Journal.claimQuest(p,item)
		local id,skill=string.match(item,"^(%w+):(%w+)$")
		id=id or string.match(item,"^%w+$")
		local q=id and Data.QuestById[id]
		if not q then return "That quest is not in your journal." end
		if p.questsDone[id] then return q.title.." is already complete." end
		local ok,missing=Journal.met(p,q.requires)
		if not ok then return q.title.." requires: "..Data.describeCheck(missing).."." end
		ok,missing=Journal.met(p,q.objectives)
		if not ok then return q.title.." • still to do: "..Data.describeCheck(missing).."." end
		local lamp=q.rewards.lamp
		if lamp then
			if not skill then return "Choose a skill for the "..lamp.xp.." XP lamp." end
			if not Data.Skills[skill] or (lamp.skills and not table.find(lamp.skills,skill)) then return "This lamp cannot train "..skill.."." end
			-- Gated skills (floor clears, hotspot builds) never take open-ended lamp XP,
			-- whatever the data says, unless a lamp lists them explicitly.
			if not lamp.skills and (skill=="Dungeoneering" or skill=="Carpentry" or (lamp.exclude and table.find(lamp.exclude,skill))) then
				return "This lamp cannot train "..skill..": earn it through its own activity."
			end
		elseif skill then
			return q.title.." has no XP lamp to rub."
		end
		local handIn={}
		for _,o in ipairs(q.objectives) do
			if o.kind=="have" and o.consume then handIn[o.item]=(handIn[o.item] or 0)+o.count end
		end
		if not spend(p,handIn) then return "Bring the items listed in "..q.title.."." end
		local r=q.rewards
		p.questsDone[id]=true
		p.started=true
		p.coins+=r.coins or 0
		addItems(p,r.items)
		for xpSkill,amount in pairs(r.xp or {}) do grantXp(p,xpSkill,amount) end
		if lamp then grantXp(p,skill,lamp.xp) end
		Journal.refresh(p)
		local parts={"Quest complete • "..q.title,"+"..(r.points or 0).." Quest Points"}
		if r.coins then table.insert(parts,"+"..r.coins.." coins") end
		if lamp then table.insert(parts,"+"..lamp.xp.." "..skill.." XP") end
		if r.unlock and r.unlock.shortcut then table.insert(parts,"portal attunement: "..Data.RegionById[r.unlock.shortcut].name) end
		return table.concat(parts,"   ·   ")
	end
	function Journal.claimDiary(p,item)
		local region,tier=string.match(item or "","^(%a+):(%a+)$")
		local diary=region and Data.DiaryByRegion[region]
		local index=tier and tierIndex[tier]
		if not diary or not index then return "Choose a diary region and tier." end
		local claimed=p.diaries[region] or 0
		if index<=claimed then return diary.name.." "..tier.." is already claimed." end
		if index>claimed+1 then return "Claim the "..Data.DiaryTiers[claimed+1].." tier of the "..diary.name.." first." end
		local ok,missing=Journal.met(p,diary.tiers[tier].tasks)
		if not ok then return diary.name.." "..tier.." • still to do: "..Data.describeCheck(missing).."." end
		p.diaries[region]=index
		p.started=true
		local coins=Data.DiaryCoins[tier]
		p.coins+=coins
		Journal.refresh(p)
		return diary.name.." "..tier.." complete • +"..coins.." coins and a permanent perk."
	end
	function Journal.build(player,p,item)
		local hotspot,id=string.match(item or "","^(%a+):(%w+)$")
		local h=hotspot and Data.HotspotById[hotspot]
		local f=id and Data.Furniture[id]
		if not h or not f then return "Choose a hotspot and a furniture plan." end
		if f.hotspot~=hotspot then return f.name.." does not fit the "..h.name.."." end
		local current=p.furniture[hotspot]
		if current then return "Remove the "..Data.Furniture[current].name.." from the "..h.name.." first." end
		local need=f.level
		if level(p.xp.Carpentry)<need then return f.name.." requires Carpentry "..need.."." end
		for material,n in pairs(f.costs) do
			if (p.items[material] or 0)<n then return f.name.." needs "..n.." "..Data.Items[material].name.."." end
		end
		spend(p,f.costs)
		p.furniture[hotspot]=id
		Journal.count(p,"built",id,1)
		grantXp(p,"Carpentry",f.xp)
		p.started=true
		Journal.refresh(p)
		Journal.apply(player,p)
		return f.name.." built on your terrace   ·   +"..f.xp.." Carpentry XP"
	end
	function Journal.remove(player,p,hotspot)
		local h=type(hotspot)=="string" and Data.HotspotById[hotspot]
		if not h then return "Choose a hotspot." end
		local id=p.furniture[hotspot]
		if not id then return "Nothing is built on the "..h.name.."." end
		local f=Data.Furniture[id]
		local refund={}
		for material,n in pairs(f.costs) do refund[material]=math.floor(n*Data.FurnitureRefund) end
		addItems(p,refund)
		p.furniture[hotspot]=nil
		if hotspot=="Portal" then p.homePortal=nil end
		Journal.refresh(p)
		Journal.apply(player,p)
		return f.name.." dismantled • half of its materials returned."
	end
	function Journal.attune(player,p,region)
		local def=type(region)=="string" and Data.RegionById[region]
		if not def or not table.find(Data.PortalRegions,region) then return "Choose a region for your home portal." end
		if not p.furniture.Portal then return "Build a Portal Frame on your terrace first." end
		if not table.find(Journal.portalRegions(p),region) then return "Your portal cannot reach "..def.name.." yet. Quests attune more isles." end
		if not regionAllowed(p,region) then return regionDenied(region) end
		if p.homePortal==region then return "Your portal already opens to "..def.name.."." end
		p.homePortal=region
		Journal.apply(player,p)
		return "Home portal attuned to "..def.name.."."
	end
	function Journal.state(p)
		local quests={}
		for i,q in ipairs(Data.Quests) do
			local done=p.questsDone[q.id]==true
			local available=done or Journal.met(p,q.requires)
			quests[i]={id=q.id,done=done,available=available==true,ready=not done and available==true and Journal.met(p,q.objectives)==true,
				requires=Journal.progress(p,q.requires),objectives=Journal.progress(p,q.objectives)}
		end
		local diaries={}
		for i,d in ipairs(Data.Diaries) do
			local claimed=p.diaries[d.region] or 0
			local tiers={}
			for t,name in ipairs(Data.DiaryTiers) do
				local tasks=d.tiers[name].tasks
				local complete=Journal.met(p,tasks)==true
				tiers[t]={tier=name,tasks=Journal.progress(p,tasks),complete=complete,claimed=t<=claimed,claimable=complete and t==claimed+1}
			end
			diaries[i]={region=d.region,claimed=claimed,tiers=tiers}
		end
		return {questPoints=Journal.questPoints(p),contracts=p.questCompleted or 0,quests=quests,diaries=diaries,
			construction={furniture=table.clone(p.furniture),portal=p.homePortal,portalRegions=Journal.portalRegions(p),
				carpentry=level(p.xp.Carpentry),accessorySlots=p.perkAccessorySlots or 0,workerHaste=p.perkWorkerHaste or 0,
				island=Journal.isle.state(p)}}
	end
end
------------------------------------------------------------------------------
-- Island placement (Island Builder team): free-form decor on the caller's own
-- home island (Data.Island grid rules). Every verb edits only the caller's
-- profile, so ownership is implicit; the world renders the replicated records
-- on that player's island only. p.island = {placed={"id:prop:x:z:rot"...},
-- paid={[propId]=copies already paid Carpentry XP}}. Pickup refunds 100% of
-- materials; XP is paid once per copy (paid is a high-water mark <= max).
------------------------------------------------------------------------------
do
	local I=Data.Island
	local Isle={budget={}} -- [player]; cleared in forget()
	Journal.isle=Isle
	function Isle.list(p)
		local out={}
		for _,record in ipairs(p.island.placed) do
			local e=I.parseRecord(record)
			if e then table.insert(out,e) end
		end
		return out
	end
	-- Home islands (§27): p.homestead={level=1..5} (expansion rings bought with
	-- "homeExpand"); the placement grid and cap follow the level.
	local Home=Data.Home
	function Isle.stage(p) return Home.stage(p.homestead and p.homestead.level) end
	-- Sanitises the Homestead level, then Island.migrate: well-formed records
	-- keep their cell; anything that no longer fits (legacy layout, overlap,
	-- protected zone, duplicate id) moves to the nearest free cell, and only a
	-- record that cannot stand at all (per-prop max, stage cap, part budget, no
	-- free cell) is refunded in full (never deleted).
	function Isle.migrate(p)
		local raw=if type(p.homestead)=="table" then p.homestead else {}
		p.homestead={level=Home.level(raw.level)}
		local island,refunds,report=I.migrate(p.island,Isle.stage(p))
		local paid,counts={},{}
		local rawPaid=if type(p.island)=="table" and type(p.island.paid)=="table" then p.island.paid else {}
		for id,n in pairs(rawPaid) do
			local def=type(id)=="string" and I.Props[id]
			n=tonumber(n)
			if def and n and n==n and n>=1 then paid[id]=math.min(math.floor(n),def.max) end
		end
		for _,record in ipairs(island.placed) do
			local e=I.parseRecord(record)
			counts[e.prop]=(counts[e.prop] or 0)+1
		end
		for id,n in pairs(counts) do paid[id]=math.max(paid[id] or 0,n) end
		island.paid=paid
		p.island=island
		if type(p.items)=="table" then
			for material,n in pairs(refunds) do p.items[material]=(p.items[material] or 0)+n end
		end
		if report.moved>0 or report.refunded>0 then
			note(p,"Your island grew: "..report.moved.." decoration"..(if report.moved==1 then "" else "s").." moved to a free spot"
				..(if report.refunded>0 then ", "..report.refunded.." returned to your satchel" else "")..".")
		end
		return report
	end
	function Isle.apply(player,p)
		-- Level first: the world re-checks placements against the grown grid.
		player:SetAttribute("HomesteadLevel",p.homestead.level)
		player:SetAttribute("IslandPlacements",table.concat(p.island.placed,";"))
	end
	-- Buy the next expansion ring: Carpentry gate, coins and materials, all
	-- checked before anything is spent; the level only ever grows.
	function Isle.expand(player,p)
		if not Isle.allow(player) then return "Building too quickly. One moment…" end
		local levelNow=p.homestead.level
		local okRing,ring=Home.canExpand(levelNow,level(p.xp.Carpentry),p.coins,p.items)
		if not okRing then return ring end
		if not spend(p,ring.costs) then return "Gather the materials for the next expansion ring first." end
		p.coins-=ring.coins
		p.homestead.level=levelNow+1
		p.started=true
		Isle.apply(player,p)
		local area=math.floor(Home.area(p.homestead.level)/Home.area(levelNow)*100-100+.5)
		return "Homestead level "..p.homestead.level.." · your island grew to radius "..ring.radius.." (+"..area.."% build area)"
	end
	-- Token bucket (Data.Island.RATE per second, BURST) on top of the verb cooldown.
	function Isle.allow(player)
		local now=os.clock()
		local b=Isle.budget[player]
		if not b then b={tokens=I.BURST,at=now}; Isle.budget[player]=b end
		b.tokens=math.min(I.BURST,b.tokens+(now-b.at)*I.RATE)
		b.at=now
		if b.tokens<1 then return false end
		b.tokens-=1
		return true
	end
	function Isle.place(player,p,item)
		if not Isle.allow(player) then return "Building too quickly. One moment…" end
		local propId,x,z,rot=I.parseRequest(item)
		local def=propId and I.Props[propId]
		if not def then return "Choose a prop and a spot on your island." end
		if level(p.xp.Carpentry)<def.level then return def.name.." requires Carpentry "..def.level.."." end
		local list=Isle.list(p)
		local cap=I.cap(Isle.stage(p))
		if #list>=cap then return "Your island holds at most "..cap.." placed props. Pick some up first"..(if cap<I.MAX_PLACEMENTS then " or expand your island" else "").."." end
		local count=0
		local used={}
		for _,e in ipairs(list) do
			used[e.id]=true
			if e.prop==propId then count+=1 end
		end
		if count>=def.max then return "You have placed the most "..def.name.." pieces allowed ("..def.max..")." end
		-- §27 performance: per-home placement part budget (Data.Island.PART_BUDGET).
		local parts=I.parts(list)
		if parts+def.parts>I.PART_BUDGET then
			return "Your island's decorations are at their detail budget ("..parts.."/"..I.PART_BUDGET.." parts). Pick something up first."
		end
		local ok,why=I.check(I.occupancy(list),propId,x,z,rot,Isle.stage(p))
		if not ok then return why end
		for material,n in pairs(def.costs) do
			if (p.items[material] or 0)<n then return def.name.." needs "..n.." "..Data.Items[material].name.."." end
		end
		spend(p,def.costs)
		local id=1
		while used[id] do id+=1 end
		table.insert(p.island.placed,I.record({id=id,prop=propId,x=x,z=z,rot=rot}))
		count+=1
		local text=def.name.." placed on your island"
		if count>(p.island.paid[propId] or 0) then
			p.island.paid[propId]=count
			grantXp(p,"Carpentry",def.xp)
			text..="   ·   +"..def.xp.." Carpentry XP"
		end
		p.started=true
		Isle.apply(player,p)
		return text
	end
	function Isle.pickup(player,p,item)
		if not Isle.allow(player) then return "Building too quickly. One moment…" end
		local id=type(item)=="string" and string.match(item,"^%d+$") and tonumber(item)
		if not id then return "Choose a placed prop to pick up." end
		for index,record in ipairs(p.island.placed) do
			local e=I.parseRecord(record)
			if e and e.id==id then
				local def=I.Props[e.prop]
				table.remove(p.island.placed,index)
				for material,n in pairs(def.costs) do
					local back=math.floor(n*I.REFUND)
					if back>0 then p.items[material]=(p.items[material] or 0)+back end
				end
				Isle.apply(player,p)
				return def.name.." picked up   ·   materials returned"
			end
		end
		return "That prop is no longer on your island."
	end
	function Isle.state(p)
		local list=Isle.list(p)
		local counts={}
		for _,e in ipairs(list) do counts[e.prop]=(counts[e.prop] or 0)+1 end
		local value=I.value(list)
		local tier,def=I.tier(value)
		-- Records themselves replicate through the IslandPlacements attribute.
		local lv=p.homestead.level
		local ring=Home.nextRing(lv)
		return {count=#list,cap=I.cap(Isle.stage(p)),counts=counts,parts=I.parts(list),partBudget=I.PART_BUDGET,
			paid=table.clone(p.island.paid),value=value,tier=tier,tierName=def.name,
			homestead={level=lv,max=Home.MAX_LEVEL,radius=Home.radius(lv),area=math.floor(Home.area(lv)),
				next=ring and {radius=ring.radius,coins=ring.coins,costs=table.clone(ring.costs),carpentry=ring.carpentry} or nil}}
	end
end
------------------------------------------------------------------------------
-- Agility & Hunter (New Skills team). Rules and data: Data.Agility,
-- Data.Hunter (shared/GameData.lua); world prompts: world.server.lua.
-- Agility: obstacle prompts (IsleAction "agility", IsleItem "<course>:<index>")
-- run in order (Data.Agility.step: order, a STEP_WINDOW after each landing,
-- no new obstacle while moving), the player must stand at the obstacle, and a
-- failure roll (risk fading with level, cut by Surefoot) drops them back to
-- the course start with damage. Success moves the character to AgilityEnd
-- (stepped PivotTo, root anchored) and pays obstacle XP; the last obstacle
-- pays the lap bonus, counts the lap, rolls a Skymark and the Gustling pet.
-- Shortcuts (IsleAction "shortcut", IsleItem "<id>:A|B") check Agility level
-- and the destination region, then move the player to ShortcutTo.
-- Hunter: trap prompts (IsleAction "trap") place one of the player's traps
-- (Data.Hunter.maxTraps by level, kit owned); traps roll every TICK seconds
-- (sweep loop, and lazily on use) and collapse after MAX_TICKS. Using your trap
-- collects a catch, reports progress, or (twice within DISMANTLE_WINDOW) picks
-- it up. Nets (IsleAction "net") roll immediately. Trap state is session-only.
-- Player attributes for clients: AgilityMove "<anim>:<seq>" ("" when done),
-- AgilityMoveTo (Vector3), AgilityMoveDuration (s), AgilityRun
-- "<course>:<next>:<total>" or "", AgilityRunExpires (os.time), HunterTraps
-- "<placed>/<max>", HunterTrapsCaught (n), SkillVendor + SkillVendorUntil.
-- Trap host parts get TrapState ("" | set | caught | collapsed) and TrapOwner (UserId, 0 = none).
------------------------------------------------------------------------------
-- All tables strong (see watchPrompt): player keys cleared by Skills.forget,
-- prompt keys by Skills.forgetPrompt. netReady = per-player miss cooldowns,
-- swarmReady = the shared post-catch swarm cooldown of each net spot.
local Skills={
	runs={},busyUntil={},moveSeq={},
	traps={},owned={},netReady={},swarmReady={},
	verbs={agility=true,shortcut=true,trap=true,net=true,skillVendor=true,skillBuy=true},
}
do
	local AG,HU=Data.Agility,Data.Hunter
	local function clean(map,valid,limit)
		local out={}
		if type(map)=="table" then
			for id,v in pairs(map) do
				local n=tonumber(v)
				if type(id)=="string" and valid[id] and n and n==n and n>0 then out[id]=math.min(n,limit) end
			end
		end
		return out
	end
	function Skills.refreshPerks(p)
		if type(p.perkStats)~="table" then p.perkStats={} end
		p.perkStats["agility:laps"]=(AG.lapPerk(p.agility and p.agility.laps))
		p.perkStats["hunter:log"]=(HU.logPerk(p.hunterLog))
	end
	-- Older saves gain empty records; tampered entries are dropped or clamped.
	function Skills.migrate(p)
		local ag=type(p.agility)=="table" and p.agility or {}
		local laps=clean(ag.laps,AG.CourseById,1e9)
		for id,n in pairs(laps) do laps[id]=math.floor(n) end
		local best=clean(ag.best,AG.CourseById,AG.MAX_LAP_SECONDS)
		for id,t in pairs(best) do if t>=AG.MAX_LAP_SECONDS then best[id]=nil end end
		p.agility={laps=laps,best=best}
		local log=clean(p.hunterLog,HU.CreatureById,1e9)
		for id,n in pairs(log) do log[id]=math.floor(n) end
		p.hunterLog=log
		Skills.refreshPerks(p)
	end
	-- Quest and diary checks: laps {course,count}, catches {creature,count}.
	local measure=Journal.measure
	function Journal.measure(p,o)
		if type(o)=="table" and o.kind=="laps" then return (p.agility and p.agility.laps[o.course]) or 0,o.count
		elseif type(o)=="table" and o.kind=="catches" then return (p.hunterLog and p.hunterLog[o.creature]) or 0,o.count end
		return measure(p,o)
	end
	local function itemsText(drops)
		local names={}
		for id,n in pairs(drops) do table.insert(names,"+"..n.." "..(Data.Items[id] and Data.Items[id].name or id)) end
		table.sort(names)
		return if #names>0 then " • "..table.concat(names,", ") else ""
	end
	local function costText(cost)
		local parts={}
		for id,n in pairs(cost) do table.insert(parts,if id=="coins" then n.." coins" else n.." "..Data.Items[id].name) end
		table.sort(parts)
		return table.concat(parts," + ")
	end
	local function rootOf(player)
		local character=player.Character
		return character and character:FindFirstChild("HumanoidRootPart"),character
	end

	-- Server-driven movement: stepped PivotTo from the current root to `to`
	-- (arc from Data.Agility.Kinds). A newer move cancels an older one.
	function Skills.move(player,to,duration,kind)
		local root,character=rootOf(player)
		if not root or typeof(to)~="Vector3" then return end
		local seq=(Skills.moveSeq[player] or 0)+1
		Skills.moveSeq[player]=seq
		local spec=AG.Kinds[kind]
		player:SetAttribute("FastTravelAt",os.clock()) -- server-driven movement (Aether Mote pickup checks)
		player:SetAttribute("AgilityMoveTo",to)
		player:SetAttribute("AgilityMoveDuration",duration)
		player:SetAttribute("AgilityMove",(if spec then spec.anim else kind)..":"..seq)
		local from=root.Position
		task.spawn(function()
			local steps=math.max(4,math.floor(duration/.1))
			local heading=Vector3.new(to.X-from.X,0,to.Z-from.Z)
			local look=if heading.Magnitude>.01 then heading.Unit else Vector3.new(0,0,-1)
			pcall(function() root.Anchored=true end)
			for i=1,steps do
				task.wait(duration/steps)
				if Skills.moveSeq[player]~=seq or not character.Parent then return end
				local t=i/steps
				local pos=from:Lerp(to,t)+Vector3.new(0,(spec and spec.arc or 0)*4*t*(1-t),0)
				character:PivotTo(CFrame.lookAt(pos,pos+look))
			end
			pcall(function() root.Anchored=false; root.AssemblyLinearVelocity=Vector3.zero end)
			player:SetAttribute("AgilityMove","")
		end)
	end
	function Skills.publishRun(player,run)
		local course=run and run.next>1 and AG.CourseById[run.course]
		if course then
			player:SetAttribute("AgilityRun",run.course..":"..run.next..":"..#course.obstacles)
			player:SetAttribute("AgilityRunExpires",os.time()+math.max(0,math.ceil(run.deadline-os.clock())))
		else
			player:SetAttribute("AgilityRun","")
			player:SetAttribute("AgilityRunExpires",0)
		end
	end
	function Skills.lap(p,course,lvl,seconds)
		grantXp(p,"Agility",course.lapXp)
		local laps=p.agility.laps
		laps[course.id]=(laps[course.id] or 0)+1
		local parts={"Lap "..laps[course.id].." of the "..course.name.." • +"..course.lapXp.." bonus XP"}
		local secs=math.floor(seconds*10+.5)/10
		local best=p.agility.best[course.id]
		if secs>0 and secs<AG.MAX_LAP_SECONDS and (not best or secs<best) then
			p.agility.best[course.id]=secs
			parts[1]..=" (best lap "..secs.."s)"
		end
		if roll()<AG.markChance(course,lvl) then
			collect(p,AG.MARK_ITEM,course.lapMarks)
			table.insert(parts,"+"..course.lapMarks.." Skymark")
		end
		local stats=Progression.computeStats(p,os.time())
		local drops=Progression.rollDrops(AG.LapDrops,stats.magicFind,roll,stats.petLuck)
		for id,n in pairs(drops) do pickup(p,id,n); table.insert(parts,"+"..n.." "..Data.Items[id].name.."!") end
		Skills.refreshPerks(p)
		return table.concat(parts,"   ·   ")
	end
	function Skills.agility(player,p,item,prompt,humanoid)
		if not prompt then return "Run agility courses at their obstacles." end
		local courseId,raw
		if validId(item) then courseId,raw=string.match(item,"^(%w+):(%d+)$") end
		local course=courseId and AG.CourseById[courseId]
		local index=raw and tonumber(raw)
		local obstacle=course and index and course.obstacles[index]
		if not obstacle or prompt:GetAttribute("AgilityCourse")~=courseId or prompt:GetAttribute("AgilityIndex")~=index then return "That obstacle is not part of a course." end
		local lvl=level(p.xp.Agility)
		if lvl<course.level then return course.name.." requires Agility "..course.level.."." end
		if not regionAllowed(p,course.region) then return regionDenied(course.region) end
		local now=os.clock()
		if now<(Skills.busyUntil[player] or 0) then return "Still moving…" end
		-- Position: the runner must stand at this obstacle (it starts where the previous one landed).
		local root=rootOf(player)
		local base=prompt:FindFirstAncestorWhichIsA("BasePart")
		if not root or not base or (root.Position-base.Position).Magnitude>12 then return "Stand at the "..obstacle.name.." to attempt it." end
		local verdict,run=AG.step(Skills.runs[player],courseId,index,now)
		if verdict=="busy" then return "Still moving…" end
		if verdict=="expired" then
			Skills.runs[player]=nil
			Skills.publishRun(player,nil)
			return "Too slow: the lap is broken. Start again at the "..course.obstacles[1].name.."."
		end
		if verdict=="order" then
			local current=Skills.runs[player]
			local nextIndex=if current and current.course==courseId and current.next>1 then current.next else 1
			return "Obstacles run in order: "..(if nextIndex==1 then "start at the " else "next is the ")..course.obstacles[nextIndex].name.."."
		end
		local landing=prompt:GetAttribute("AgilityEnd")
		if typeof(landing)~="Vector3" then return "This obstacle is being repaired." end
		p.started=true
		local stats=Progression.computeStats(p,os.time())
		local fail=AG.failChance(course,obstacle,lvl,stats.surefoot)
		if fail>0 and roll()<fail then
			Skills.runs[player]=nil
			Skills.publishRun(player,nil)
			local damage=math.max(1,math.floor((humanoid.MaxHealth or 100)*.06)+course.level)
			damage=math.min(damage,math.max(0,math.floor(humanoid.Health-1)))
			if damage>0 then humanoid:TakeDamage(damage) end
			local fall=prompt:GetAttribute("AgilityFall")
			Skills.busyUntil[player]=now+.8
			if typeof(fall)=="Vector3" then Skills.move(player,fall,.8,"fall") end
			return "You slip on the "..obstacle.name.." and fall! -"..damage.." health. Start the lap again."
		end
		Skills.runs[player]=run
		Skills.busyUntil[player]=run.readyAt
		Skills.move(player,landing,obstacle.duration,obstacle.kind)
		grantXp(p,"Agility",obstacle.xp)
		local message=obstacle.name.." • +"..obstacle.xp.." Agility XP"
		if verdict=="lap" then message..="   ·   "..Skills.lap(p,course,lvl,run.readyAt-run.startedAt) end
		Skills.publishRun(player,run)
		return message
	end
	function Skills.shortcut(player,p,item,prompt)
		if not prompt then return "Use shortcuts at their posts." end
		local id
		if validId(item) then id=string.match(item,"^(%w+):[AB]$") end
		local sc=id and AG.ShortcutById[id]
		if not sc then return "That shortcut is not charted." end
		if level(p.xp.Agility)<sc.level then return sc.name.." requires Agility "..sc.level.."." end
		-- Each end carries its own destination region (ShortcutRegion, "" = open),
		-- so B->A checks where you land, not where you stand.
		local dest=prompt:GetAttribute("ShortcutRegion")
		if type(dest)~="string" then return "This shortcut is being repaired." end
		if dest~="" and not regionAllowed(p,dest) then return regionDenied(dest) end
		local now=os.clock()
		if now<(Skills.busyUntil[player] or 0) then return "Still moving…" end
		local to=prompt:GetAttribute("ShortcutTo")
		if typeof(to)~="Vector3" then return "This shortcut is being repaired." end
		Skills.runs[player]=nil
		Skills.publishRun(player,nil)
		Skills.busyUntil[player]=now+sc.duration
		Skills.move(player,to,sc.duration,sc.kind)
		grantXp(p,"Agility",sc.xp)
		p.started=true
		return sc.name.." • +"..sc.xp.." Agility XP"
	end

	-- Hunter ------------------------------------------------------------------
	local function kitFor(p,method)
		for _,id in ipairs(HU.Kits[method] or {}) do if (p.items[id] or 0)>0 then return id end end
		return nil
	end
	function Skills.count(player)
		local n=0
		for _ in pairs(Skills.owned[player] or {}) do n+=1 end
		return n
	end
	function Skills.mark(prompt)
		local trap=Skills.traps[prompt]
		local host=prompt and prompt.Parent
		if type(host)~="table" and typeof(host)~="Instance" then return end
		pcall(function()
			host:SetAttribute("TrapState",if trap then trap.state else "")
			host:SetAttribute("TrapOwner",if trap then trap.owner.UserId else 0)
		end)
	end
	function Skills.publishTraps(player)
		local p=profiles[player]
		local caught=0
		for prompt in pairs(Skills.owned[player] or {}) do
			local trap=Skills.traps[prompt]
			if trap and trap.state=="caught" then caught+=1 end
		end
		player:SetAttribute("HunterTraps",Skills.count(player).."/"..HU.maxTraps(if p then level(p.xp.Hunter) else 1))
		player:SetAttribute("HunterTrapsCaught",caught)
	end
	-- Rolls every whole tick that has elapsed (deterministic for a given roll stream).
	function Skills.advance(trap,now)
		while trap.state=="set" and now>=trap.nextTick do
			trap.ticks+=1
			trap.nextTick+=trap.tick or HU.TICK
			if roll()<trap.chance then trap.state="caught"
			elseif trap.ticks>=HU.MAX_TICKS then trap.state="collapsed" end
		end
	end
	function Skills.release(prompt)
		local trap=Skills.traps[prompt]
		if not trap then return end
		Skills.traps[prompt]=nil
		local owned=Skills.owned[trap.owner]
		if owned then owned[prompt]=nil end
		Skills.mark(prompt)
		Skills.publishTraps(trap.owner)
	end
	function Skills.sweep(now)
		for prompt,trap in pairs(Skills.traps) do
			local before=trap.state
			Skills.advance(trap,now)
			if trap.state~=before then
				Skills.mark(prompt)
				Skills.publishTraps(trap.owner)
			end
		end
	end
	function Skills.catch(p,creature)
		local stats=Progression.computeStats(p,os.time())
		local hunt=Progression.masteryPerks(p,"Hunter",os.time()) -- Skill Mastery: Keen Nose, Twin Snare, Trail Lore
		local drops=Progression.rollDrops(creature.drops,stats.magicFind+math.min(Data.Mastery.PERK_CAPS.rareFind,hunt.rareFind or 0),roll,stats.petLuck)
		local primary=creature.drops[1].item
		if drops[primary] then drops[primary]=Progression.fortuneRoll(drops[primary],stats.huntingFortune,roll) end
		local xp,doubled=creature.xp,false
		drops,xp,doubled=Progression.applyHuntMastery(p,drops,xp,roll,os.time())
		for id,n in pairs(drops) do pickup(p,id,n) end
		grantXp(p,"Hunter",xp)
		local _,before=HU.logPerk(p.hunterLog)
		p.hunterLog[creature.id]=(p.hunterLog[creature.id] or 0)+1
		Trails.event(p,"catch",creature.id) -- Treasure Trails: scroll drops + trail tasks
		Logs.event(p,"catch",creature.id) -- Commissions & Logs: Hunter commissions
		Skills.refreshPerks(p)
		local _,after=HU.logPerk(p.hunterLog)
		p.started=true
		local text="Caught a "..creature.name.." • +"..xp.." Hunter XP"..itemsText(drops)..(if doubled then " (twin catch)" else "")
		if after>before then text..="   ·   Hunter log milestone: permanent Trap Luck and Hunting Fortune." end
		return text
	end
	local function creatureAt(item,prompt,trap)
		local creature=validId(item) and HU.CreatureById[item]
		local method=creature and HU.Methods[creature.method]
		if not method or method.trap~=trap or prompt:GetAttribute("HunterMethod")~=creature.method then return nil end
		return creature,method
	end
	function Skills.trap(player,p,item,prompt)
		if not prompt then return "Set traps at a hunting ground." end
		local creature,method=creatureAt(item,prompt,true)
		if not creature then return "Nothing to trap here." end
		local what=string.lower(method.name)
		local now=os.clock()
		local trap=Skills.traps[prompt]
		if trap then
			if trap.owner~=player then return "Another hunter's "..what.." is set here." end
			Skills.advance(trap,now)
			if trap.state=="caught" then
				Skills.release(prompt)
				return Skills.catch(p,creature)
			elseif trap.state=="collapsed" then
				Skills.release(prompt)
				return "Your "..what.." collapsed empty. Set it again."
			end
			if now-trap.touched<=HU.DISMANTLE_WINDOW then
				Skills.release(prompt)
				return "You pick up your "..what.."."
			end
			trap.touched=now
			Skills.mark(prompt)
			return "Your "..what.." is set ("..trap.ticks.."/"..HU.MAX_TICKS.." checks). Use it again within "..HU.DISMANTLE_WINDOW.."s to pick it up."
		end
		local lvl=level(p.xp.Hunter)
		if lvl<creature.level then return creature.name.." requires Hunter "..creature.level.."." end
		if not kitFor(p,creature.method) then return "You need a "..Data.Items[method.kit].name.." (Trackers' Lodge)." end
		local cap=HU.maxTraps(lvl)
		local placed=Skills.count(player)
		if placed>=cap then return "You can tend "..cap.." trap"..(if cap==1 then "" else "s").." at Hunter "..lvl..". Collect one first." end
		local stats=Progression.computeStats(p,os.time())
		-- Skill Mastery: Spring Tension / Hair Trigger shorten the trap check interval (at most 60%).
		local tick=HU.TICK*(1-math.min(60,Progression.masteryPerks(p,"Hunter",os.time()).trapTick or 0)/100)
		Skills.traps[prompt]={owner=player,creature=creature.id,state="set",placed=now,nextTick=now+tick,tick=tick,ticks=0,touched=-math.huge,
			chance=HU.catchChance(creature,lvl,stats.trapLuck)}
		Skills.owned[player]=Skills.owned[player] or {}
		Skills.owned[player][prompt]=true
		watchPrompt(prompt)
		Skills.mark(prompt)
		Skills.publishTraps(player)
		p.started=true
		return method.name.." set for a "..creature.name..". Traps "..(placed+1).."/"..cap.."."
	end
	function Skills.net(player,p,item,prompt)
		if not prompt then return "Swing your net at a swarm." end
		local creature=creatureAt(item,prompt,false)
		if not creature then return "Nothing to net here." end
		local lvl=level(p.xp.Hunter)
		if lvl<creature.level then return creature.name.." requires Hunter "..creature.level.."." end
		local kit=kitFor(p,"net")
		if not kit then return "You need a "..Data.Items[HU.Methods.net.kit].name.." (Trackers' Lodge)." end
		local now=os.clock()
		local swarm=Skills.swarmReady[prompt]
		if swarm and now<swarm then return "The swarm has scattered ("..math.ceil(swarm-now).."s)." end
		local ready=Skills.netReady[prompt]
		if not ready then ready={}; Skills.netReady[prompt]=ready; watchPrompt(prompt) end
		if ready[player] and now<ready[player] then return "The swarm has scattered ("..math.ceil(ready[player]-now).."s)." end
		local stats=Progression.computeStats(p,os.time())
		local chance=math.min(.95,HU.catchChance(creature,lvl,stats.trapLuck)+(Data.Items[kit].netBonus or 0))
		p.started=true
		if roll()<chance then
			-- A catch scatters the swarm for everyone at this spot.
			Skills.swarmReady[prompt]=now+(creature.respawn or 5)
			return Skills.catch(p,creature)
		end
		ready[player]=now+HU.NET_MISS_COOLDOWN
		return "The "..creature.name.." slips through your net."
	end

	-- Skill vendors ------------------------------------------------------------
	function Skills.vendor(player,item,prompt)
		local vendor=prompt and type(item)=="string" and Data.SkillVendors[item]
		if not vendor then return "Nobody is trading here." end
		player:SetAttribute("SkillVendor",item)
		player:SetAttribute("SkillVendorUntil",os.time()+Data.SKILL_VENDOR_SECONDS)
		player:SetAttribute("IsleStation",if item=="Agility" then "SkymarkExchange" else "TrackersLodge")
		player:SetAttribute("IsleStationVisit",(player:GetAttribute("IsleStationVisit") or 0)+1)
		return vendor.name.." • browse the stock in your atlas."
	end
	function Skills.buy(player,p,item)
		local skill,id
		-- §31 shop quantities: "Skill:Item[:qty]" (1..Data.Features.Shop.MAX_LOTS, same unit price).
		local base,qty=Data.Features.splitQty(item,2)
		if base and validId(base) then skill,id=string.match(base,"^(%a+):(%w+)$") end
		local vendor=skill and Data.SkillVendors[skill]
		if not vendor then return "Choose an item from a skill vendor." end
		if player:GetAttribute("SkillVendor")~=skill or (player:GetAttribute("SkillVendorUntil") or 0)<os.time() then return "Visit the "..vendor.name.." to trade." end
		local entry
		for _,e in ipairs(vendor.shop) do if e.item==id then entry=e end end
		if not entry then return vendor.name.." does not stock that." end
		local def=Data.Items[id]
		local unique=def.kind=="armor" or def.kind=="accessory" or def.category=="trap"
		if unique and (p.items[id] or 0)>0 then return "You already own "..def.name.."." end
		if unique and qty>1 then return def.name.." is one of a kind: buy one." end
		local stockKey=Data.Systems.Stock.key("sv",skill,id) -- §33 per-player daily stock
		local stockProblem=Systems.stockCheck(p,stockKey,qty,def.name)
		if stockProblem then return stockProblem end
		local coins=(entry.cost.coins or 0)*qty
		local materials,total={},{}
		for k,n in pairs(entry.cost) do total[k]=n*qty; if k~="coins" then materials[k]=n*qty end end
		if p.coins<coins then return (if qty>1 then qty.."× " else "")..def.name.." costs "..costText(total).."." end
		for k,n in pairs(materials) do if (p.items[k] or 0)<n then return (if qty>1 then qty.."× " else "")..def.name.." costs "..costText(total).."." end end
		spend(p,materials)
		p.coins-=coins
		p.items[id]=(p.items[id] or 0)+qty -- bought, not collected (no collection / log / museum credit)
		Systems.stockTake(p,stockKey,qty)
		p.started=true
		return "Bought "..(if qty>1 then qty.."× " else "")..def.name.." for "..costText(total).."."
	end
	function Skills.action(player,p,verb,item,prompt,humanoid)
		if verb=="agility" then return Skills.agility(player,p,item,prompt,humanoid)
		elseif verb=="shortcut" then return Skills.shortcut(player,p,item,prompt)
		elseif verb=="trap" then return Skills.trap(player,p,item,prompt)
		elseif verb=="net" then return Skills.net(player,p,item,prompt)
		elseif verb=="skillVendor" then return Skills.vendor(player,item,prompt)
		elseif verb=="skillBuy" then return Skills.buy(player,p,item) end
		return "Unknown action."
	end
	-- Snapshot key `agilityHunter` (see docs in the report for the client team).
	function Skills.state(player,p)
		local run=Skills.runs[player]
		local traps={}
		for prompt in pairs(Skills.owned[player] or {}) do
			local trap=Skills.traps[prompt]
			if trap then table.insert(traps,{creature=trap.creature,state=trap.state,ticks=trap.ticks,spot=prompt:GetAttribute("HunterSpot")}) end
		end
		table.sort(traps,function(a,b) return tostring(a.spot)<tostring(b.spot) end)
		local hunterLevel=level(p.xp.Hunter)
		local _,lapTiers=AG.lapPerk(p.agility.laps)
		local _,logTiers=HU.logPerk(p.hunterLog)
		return {
			agility={laps=p.agility.laps,best=p.agility.best,lapTiers=lapTiers,
				run=if run and run.next>1 then {course=run.course,next=run.next,expiresIn=math.max(0,math.ceil(run.deadline-os.clock()))} else nil},
			hunter={log=p.hunterLog,logTiers=logTiers,traps=traps,maxTraps=HU.maxTraps(hunterLevel)},
			vendor={skill=player:GetAttribute("SkillVendor") or "",openUntil=player:GetAttribute("SkillVendorUntil") or 0},
		}
	end
	function Skills.forget(player)
		for prompt in pairs(Skills.owned[player] or {}) do
			Skills.traps[prompt]=nil
			Skills.mark(prompt)
		end
		Skills.owned[player],Skills.runs[player],Skills.busyUntil[player],Skills.moveSeq[player]=nil,nil,nil,nil
		for prompt,ready in pairs(Skills.netReady) do
			ready[player]=nil
			if not next(ready) then Skills.netReady[prompt]=nil end
		end
	end
	-- A prompt left the world: drop its trap (freeing the owner's slot) and cooldowns.
	function Skills.forgetPrompt(prompt)
		if Skills.traps[prompt] then Skills.release(prompt) end
		Skills.netReady[prompt],Skills.swarmReady[prompt]=nil,nil
	end
	table.insert(promptGoneHooks,Skills.forgetPrompt)
	task.spawn(function()
		while task.wait(HU.TICK) do Skills.sweep(os.clock()) end
	end)
end
------------------------------------------------------------------------------
-- Prayer & Thieving (Prayer & Thieving team). Rules and data: Data.Prayer,
-- Data.Thieving (shared/GameData.lua); world prompts: world.server.lua.
-- Verbs (item <= 64 chars):
--   prayer "<id>"            toggle a prayer (Prayer level, points > 0); prayers
--                            sharing a group with it switch off
--   prayerOff                every prayer off
--   prayerQuickToggle        §34 quick-prayer orb: any active -> all off, else every quick prayer on
--   prayerQuick "<slot>:<id>" | "<slot>:"  HUD favourite slot 1-2 (empty clears)
--   offerRemains "<remains>" offer a batch of that remains at the altar visited in
--                            the last PR.ALTAR_SECONDS (atlas Prayer page)
--   consume "<draught>"      Devotion Draught / Choir Tonic restore prayer points
--                            (claimed before the generic consume)
-- Prompts (server-validated, IsleItem + matching prompt attribute):
--   altarOffer  IsleItem altar id (PrayerAltar): offers PR.BATCH of the best remains
--               held (one rite per PR.RITE_SECONDS each); holding none, it prays
--   altarPray   IsleItem altar id (PrayerAltar): restores prayer points to max
--   thieve      IsleItem target id (ThievingTarget): stall, mark or strongbox
-- Drain is time-based (PR.charge, cut by Devotion): p.prayer.since (os.clock)
-- marks the last settle; every tick, toggle, prayerOff, draught and altar prayer
-- first charges the elapsed time for the prayers active during it. Switching a
-- prayer on pays PR.activationCost (one tick of its drain) up front as prepaid
-- credit (p.prayer.credit), so flicking is never free. Every PR.TICK s Mending
-- Hymn heals and Amber Vigil pushes buff expiries back; at 0 points every
-- prayer switches off (snapshot notice). Active prayers are cleared on load;
-- points persist (p.prayer.points).
-- Bridge: "stats" adds prayer = Prayer.combat(p) = {protect, offence={style=fraction},
-- sap, mana (regen multiplier), defence %} | nil; "damage" applies protection
-- (payload.style, payload.worldBoss) before defence and wards (defence x (1+%)).
-- Thieving: success pays coins + loot + XP and starts that target's per-player
-- cooldown (respawn); failure stuns (no thieving, WalkSpeed 0) for target.stun
-- seconds and deals target.damage (never lethal). Cooldowns and the stun are
-- persisted (p.thieving.cooldowns = {[target] = os.time ready}, stunUntil =
-- os.time) so rejoining or hopping servers never resets them; the session
-- tables (os.clock) keep sub-second precision and are seeded from the save.
-- Player attributes: PrayerLevel, PrayerPoints (rounded up), PrayerMax, PrayerDrain
-- (points/min), PrayerActive / PrayerQuick ("Id,Id"), PrayerAltar + PrayerAltarUntil
-- (os.time), ThievingStunUntil (os.time). Snapshot keys: prayer, thieving.
-- All tables strong and player-keyed; Prayer.forget clears them.
------------------------------------------------------------------------------
local Prayer={verbs={prayer=true,prayerOff=true,prayerQuick=true,prayerQuickToggle=true,offerRemains=true,altarOffer=true,altarPray=true,thieve=true},
	riteUntil={},altarSeen={},stunUntil={},stunSeq={},cooldowns={}}
do
	local PR,TH=Data.Prayer,Data.Thieving
	local function whole(v,limit)
		local n=tonumber(v)
		if not n or n~=n or n<=0 then return nil end
		return math.floor(math.min(n,limit or 1e9))
	end
	local function prayerLevel(p) return level(p.xp.Prayer) end
	local function nameOf(id) return Data.Items[id] and Data.Items[id].name or tostring(id) end
	local function lootText(drops)
		local names={}
		for id,n in pairs(drops) do table.insert(names,"+"..n.." "..nameOf(id)) end
		table.sort(names)
		return if #names>0 then ", "..table.concat(names,", ") else ""
	end
	function Prayer.max(p) return PR.maxPoints(prayerLevel(p)) end
	-- Older saves gain empty records; tampered entries are dropped or clamped.
	function Prayer.migrate(p)
		local r=type(p.prayer)=="table" and p.prayer or {}
		local maxPoints=Prayer.max(p)
		local points=tonumber(r.points)
		if not points or points~=points then points=maxPoints end
		local quick={}
		for i=1,PR.QUICK_SLOTS do
			local id=type(r.quick)=="table" and r.quick[i]
			quick[i]=if type(id)=="string" and PR.PrayerById[id] then id else ""
		end
		local offered={}
		if type(r.offered)=="table" then
			for id,n in pairs(r.offered) do if PR.RemainsById[id] then offered[id]=whole(n) end end
		end
		p.prayer={points=math.clamp(points,0,maxPoints),quick=quick,offered=offered,active={},carry=0,credit={}}
		local saved=type(p.thieving)=="table" and p.thieving or {}
		local thefts={}
		if type(saved.thefts)=="table" then
			for id,n in pairs(saved.thefts) do if TH.TargetById[id] then thefts[id]=whole(n) end end
		end
		-- Cooldowns / stun: known targets only, expired entries pruned, never
		-- further out than that respawn / the longest stun (bounded, tamper-proof).
		local now=os.time()
		local cooldowns={}
		if type(saved.cooldowns)=="table" then
			for id,at in pairs(saved.cooldowns) do
				local t=TH.TargetById[id]
				at=tonumber(at)
				if t and at and at==at and at>now then cooldowns[id]=math.min(at,now+t.respawn) end
			end
		end
		local stun=tonumber(saved.stunUntil)
		p.thieving={thefts=thefts,cooldowns=cooldowns,stunUntil=if stun and stun==stun and stun>now then math.min(stun,now+TH.MAX_STUN) else nil}
	end
	-- Quest and diary checks: offerings {count, remains?}, thefts {target, count}.
	local measure=Journal.measure
	function Journal.measure(p,o)
		if type(o)=="table" and o.kind=="offerings" then
			local offered=p.prayer and p.prayer.offered or {}
			if o.remains then return offered[o.remains] or 0,o.count end
			local total=0
			for _,n in pairs(offered) do total+=n end
			return total,o.count
		elseif type(o)=="table" and o.kind=="thefts" then
			return (p.thieving and p.thieving.thefts[o.target]) or 0,o.count
		end
		return measure(p,o)
	end
	-- Favourites for the HUD: configured ids, else the best unlocked ward and the
	-- best unlocked offence prayer for the wielded style.
	function Prayer.quick(p)
		local lvl=prayerLevel(p)
		local style=Progression.weaponStyle(Data.Items[p.equipment and p.equipment.weapon or ""])
		local defaults={"",""}
		for _,def in ipairs(PR.Prayers) do
			if def.level<=lvl then
				if def.defence and not def.offence then defaults[1]=def.id end
				if def.offence and def.offence[style] and not def.defence then defaults[2]=def.id end
			end
		end
		local out={}
		for i=1,PR.QUICK_SLOTS do
			local id=p.prayer.quick[i]
			out[i]=if type(id)=="string" and id~="" then id else defaults[i]
		end
		return out
	end
	local function drainPerMinute(p,stats)
		return PR.drainPerSecond(p.prayer.active,(stats or Progression.computeStats(p,os.time())).devotion)*60
	end
	function Prayer.publish(player,p,stats)
		local r=p.prayer
		player:SetAttribute("PrayerLevel",prayerLevel(p))
		player:SetAttribute("PrayerMax",Prayer.max(p))
		player:SetAttribute("PrayerPoints",math.ceil(r.points-1e-6))
		player:SetAttribute("PrayerActive",table.concat(PR.list(r.active),","))
		player:SetAttribute("PrayerQuick",table.concat(Prayer.quick(p),","))
		player:SetAttribute("PrayerDrain",math.floor(drainPerMinute(p,stats)*10+.5)/10)
	end
	-- Charge the drain for the time since the last settle (prayers active during
	-- it, prepaid credit first) and stretch buffs under Amber Vigil. At 0 points
	-- every prayer switches off with a notice. Returns stats? and whether it emptied.
	function Prayer.settle(player,p,stats)
		local r=p.prayer
		local now=os.clock()
		if not next(r.active) then r.since=nil; r.credit={}; return stats,false end
		local seconds=math.max(0,now-(r.since or now))
		r.since=now
		r.credit=r.credit or {}
		if seconds<=0 then return stats,false end
		stats=stats or Progression.computeStats(p,os.time())
		local effects=PR.effects(r.active)
		local left,empty=PR.charge(r.points,r.active,r.credit,stats.devotion,seconds)
		r.points=left
		if effects.preserve>0 then
			r.carry=(r.carry or 0)+PR.preserveExtend(seconds,effects.preserve)
			local add=math.floor(r.carry)
			if add>=1 then
				r.carry-=add
				local wall=os.time()
				for _,buff in pairs(p.buffs or {}) do
					if type(buff)=="table" and buff.expires and buff.expires>wall then buff.expires+=add end
				end
			end
		end
		if empty then
			r.active,r.credit,r.since={},{},nil
			Prayer.publish(player,p,stats)
			if Prayer.push then Prayer.push(player,"You have run out of prayer points. Your prayers fade.") end
		end
		return stats,empty
	end
	function Prayer.toggle(player,p,id)
		local r=p.prayer
		local stats=Prayer.settle(player,p)
		stats=stats or Progression.computeStats(p,os.time())
		local verdict,active,dropped=PR.toggle(r.active,id,prayerLevel(p),r.points,stats.devotion)
		local def=PR.PrayerById[id]
		if verdict=="unknown" then return "Choose a prayer from your prayer book." end
		if verdict=="level" then return def.name.." requires Prayer "..def.level.."." end
		if verdict=="points" then
			if r.points>0 then return "Not enough prayer points for "..def.name.." (needs "..(math.ceil(PR.activationCost(id,stats.devotion)*100)/100)..")." end
			return "You have no prayer points left. Pray at an altar or drink a Devotion Draught."
		end
		r.credit=r.credit or {}
		for k in pairs(r.credit) do if not active[k] then r.credit[k]=nil end end
		if verdict=="on" then
			-- Activation: one tick of drain up front, held as prepaid credit.
			r.points=math.max(0,r.points-PR.activationCost(id,stats.devotion))
			r.credit[id]=PR.TICK
		end
		r.active=active
		r.since=if next(active) then os.clock() else nil
		Prayer.publish(player,p,stats)
		if verdict=="off" then return def.name.." off." end
		p.started=true
		local names={}
		for _,k in ipairs(dropped) do table.insert(names,PR.PrayerById[k].name) end
		return def.name.." on • draining "..(player:GetAttribute("PrayerDrain") or 0).." points/min"..(if #names>0 then " (replaces "..table.concat(names,", ")..")" else "")
	end
	function Prayer.quickSet(player,p,item)
		local slot,id
		if type(item)=="string" then slot,id=string.match(item,"^(%d):(%w*)$") end
		slot=tonumber(slot)
		if not slot or slot<1 or slot>PR.QUICK_SLOTS or (id~="" and not PR.PrayerById[id]) then return "Choose a quick prayer slot." end
		p.prayer.quick[slot]=id
		Prayer.publish(player,p)
		return if id=="" then "Quick prayer "..slot.." reset." else PR.PrayerById[id].name.." set as quick prayer "..slot.."."
	end
	-- §34 quick-prayer orb: the whole plan in one verb (no per-prayer toggles to
	-- be dropped by the action cooldown). Any prayer active -> every prayer off
	-- (as prayerOff); none active -> each quick prayer switched on through the
	-- same PR.toggle validation as the prayer verb (level, points, groups).
	function Prayer.quickToggle(player,p)
		local r=p.prayer
		if next(r.active) then
			local _,empty=Prayer.settle(player,p)
			if empty then return "Your prayers have already faded." end
			r.active,r.credit,r.since={},{},nil
			Prayer.publish(player,p)
			return "Quick-prayers off."
		end
		local parts={}
		for _,id in ipairs(Prayer.quick(p)) do
			if type(id)=="string" and id~="" and PR.PrayerById[id] and not r.active[id] then table.insert(parts,(Prayer.toggle(player,p,id))) end
		end
		if #parts==0 then return "Choose quick-prayers on the Hero › Prayer page." end
		return table.concat(parts,"   ·   ")
	end
	-- One drain tick for a live profile: settle the elapsed time, then Mending
	-- Hymn heals (only prayers still on at the tick).
	function Prayer.step(player,p)
		local r=p.prayer
		if not r or not next(r.active) then return end
		local stats,empty=Prayer.settle(player,p)
		if empty then return end
		stats=stats or Progression.computeStats(p,os.time())
		local effects=PR.effects(r.active)
		local humanoid=player.Character and player.Character:FindFirstChildOfClass("Humanoid")
		if effects.heal>0 and humanoid and humanoid.Health>0 then
			humanoid.Health=math.min(humanoid.MaxHealth,humanoid.Health+humanoid.MaxHealth*effects.heal/100)
		end
		Prayer.publish(player,p,stats)
	end
	function Prayer.isRestore(item)
		local def=validId(item) and Data.Items[item]
		return def~=nil and def~=false and def.prayerRestore~=nil
	end
	function Prayer.drink(player,p,item)
		local def=Data.Items[item]
		if (p.items[item] or 0)<1 then return "You have no "..def.name.."." end
		local r=p.prayer
		local maxPoints=Prayer.max(p)
		Prayer.settle(player,p)
		if r.points>=maxPoints then return "Your prayer points are already full." end
		spend(p,{[item]=1})
		local before=r.points
		r.points=PR.restore(r.points,maxPoints,def)
		Prayer.publish(player,p)
		return def.name.." restored "..math.floor(r.points-before+.5).." prayer points."
	end
	-- Altars ------------------------------------------------------------------
	local function altarAt(item,prompt)
		local altar=validId(item) and PR.AltarById[item]
		if not altar or prompt:GetAttribute("PrayerAltar")~=item then return nil end
		return altar
	end
	local function visit(player,altar)
		local untilAt=os.time()+PR.ALTAR_SECONDS
		Prayer.altarSeen[player]={id=altar.id,untilAt=untilAt}
		player:SetAttribute("PrayerAltar",altar.id)
		player:SetAttribute("PrayerAltarUntil",untilAt)
	end
	function Prayer.pray(player,p,altar)
		local r=p.prayer
		local maxPoints=Prayer.max(p)
		Prayer.settle(player,p)
		if r.points>=maxPoints then return "You pray at the "..altar.name..". Your prayer points are full." end
		r.points=maxPoints
		Prayer.publish(player,p)
		p.started=true
		return "You pray at the "..altar.name..". Prayer points restored ("..maxPoints..")."
	end
	function Prayer.offer(player,p,altar,remainsId)
		local remains=PR.RemainsById[remainsId]
		if not remains then return "Offer remains at an altar." end
		local now=os.clock()
		local busy=Prayer.riteUntil[player]
		if busy and now<busy then return "The rite is still underway ("..math.ceil(busy-now).."s)." end
		local have=p.items[remainsId] or 0
		if have<1 then return "You have no "..remains.name.."." end
		local n=math.min(have,PR.BATCH)
		local xp=PR.offerXp(remainsId,altar.id,n)
		spend(p,{[remainsId]=n})
		grantXp(p,"Prayer",xp)
		p.prayer.offered[remainsId]=(p.prayer.offered[remainsId] or 0)+n
		Prayer.riteUntil[player]=now+n*PR.RITE_SECONDS
		p.started=true
		Prayer.publish(player,p)
		return "Offered "..n.." "..remains.name.." at the "..altar.name.." • +"..xp.." Prayer XP"
	end
	-- Thieving ----------------------------------------------------------------
	-- Session cooldowns / stun (os.clock), seeded once per session from the
	-- persisted wall-clock record so a rejoin or server hop resets nothing.
	local function sessionOf(player,p)
		local cds=Prayer.cooldowns[player]
		if cds then return cds end
		cds={}
		Prayer.cooldowns[player]=cds
		local now,wall=os.clock(),os.time()
		local saved=type(p.thieving)=="table" and p.thieving or {}
		for id,at in pairs(type(saved.cooldowns)=="table" and saved.cooldowns or {}) do
			if tonumber(at) and at>wall then cds[id]=now+(at-wall) end
		end
		if tonumber(saved.stunUntil) and saved.stunUntil>wall and not Prayer.stunUntil[player] then
			Prayer.stunUntil[player]=now+(saved.stunUntil-wall)
		end
		return cds
	end
	-- Persist a cooldown (id) or the stun (id nil) as os.time; expired entries
	-- are dropped on every write (bounded by TH.Targets).
	local function persist(p,id,seconds)
		local wall=os.time()
		local rec=p.thieving
		rec.cooldowns=type(rec.cooldowns)=="table" and rec.cooldowns or {}
		for k,at in pairs(rec.cooldowns) do if not TH.TargetById[k] or not tonumber(at) or at<=wall then rec.cooldowns[k]=nil end end
		if rec.stunUntil and (tonumber(rec.stunUntil) or 0)<=wall then rec.stunUntil=nil end
		if id then rec.cooldowns[id]=wall+seconds else rec.stunUntil=wall+seconds end
	end
	function Prayer.stunned(player) return os.clock()<(Prayer.stunUntil[player] or 0) end
	function Prayer.thieve(player,p,item,prompt,humanoid)
		if not prompt then return "Thieve at market stalls, marks and strongboxes around the isles." end
		local target=validId(item) and TH.TargetById[item]
		if not target or prompt:GetAttribute("ThievingTarget")~=item then return "There is nothing to take here." end
		local kind=TH.Kinds[target.kind]
		local lvl=level(p.xp.Thieving)
		if lvl<target.level then return target.name.." requires Thieving "..target.level.."." end
		if not regionAllowed(p,target.region) then return regionDenied(target.region) end
		local now=os.clock()
		local cds=sessionOf(player,p)
		if Prayer.stunned(player) then return "You are stunned ("..math.ceil(Prayer.stunUntil[player]-now).."s)." end
		if cds[target.id] and now<cds[target.id] then return "The "..target.name.." is "..kind.wait.." ("..math.ceil(cds[target.id]-now).."s)." end
		local stats=Progression.computeStats(p,os.time())
		local _,bonus=TH.gloves(p.items)
		local chance=TH.chance(target,lvl,bonus,stats.deftness)
		p.started=true
		if roll()<chance then
			local coins=TH.coins(target,roll)
			local drops=Progression.rollDrops(target.drops,stats.magicFind,roll,stats.petLuck)
			p.coins+=coins; HudFeed.coins(p,coins)
			for id,n in pairs(drops) do pickup(p,id,n) end
			grantXp(p,"Thieving",target.xp)
			p.thieving.thefts[target.id]=(p.thieving.thefts[target.id] or 0)+1
			Trails.event(p,"thieve",target.id) -- Treasure Trails: scroll drops + trail tasks
			cds[target.id]=now+target.respawn
			persist(p,target.id,target.respawn)
			return kind.past.." the "..target.name.." • +"..coins.." coins, +"..target.xp.." Thieving XP"..lootText(drops)
		end
		-- Caught: stunned in place (applyStats keeps WalkSpeed 0) and hurt, never killed.
		local seq=(Prayer.stunSeq[player] or 0)+1
		Prayer.stunSeq[player]=seq
		Prayer.stunUntil[player]=now+target.stun
		persist(p,nil,target.stun)
		player:SetAttribute("ThievingStunUntil",os.time()+math.ceil(target.stun))
		local damage=math.min(target.damage,math.max(0,math.floor(humanoid.Health-1)))
		if damage>0 then humanoid:TakeDamage(damage) end
		humanoid.WalkSpeed=0
		task.delay(target.stun,function()
			if Prayer.stunSeq[player]~=seq then return end
			Prayer.stunUntil[player]=nil
			local live=profiles[player]
			local current=player.Character and player.Character:FindFirstChildOfClass("Humanoid")
			if live and current==humanoid then humanoid.WalkSpeed=Progression.walkSpeed(Progression.computeStats(live,os.time()).speed) end
		end)
		local who=if target.kind=="pocket" then "The "..target.name.." "..kind.fail else kind.fail
		return who.."! Stunned for "..target.stun.."s"..(if damage>0 then ", -"..damage.." health" else "").."."
	end
	-- Verbs -------------------------------------------------------------------
	function Prayer.claims(verb,item) return Prayer.verbs[verb]==true or (verb=="consume" and Prayer.isRestore(item)) end
	function Prayer.action(player,p,verb,item,prompt,humanoid)
		if verb=="prayer" then return Prayer.toggle(player,p,item)
		elseif verb=="prayerOff" then
			if not next(p.prayer.active) then return "No prayers are active." end
			local _,empty=Prayer.settle(player,p)
			if empty then return "Your prayers have already faded." end
			p.prayer.active,p.prayer.credit,p.prayer.since={},{},nil
			Prayer.publish(player,p)
			return "Every prayer off."
		elseif verb=="prayerQuick" then return Prayer.quickSet(player,p,item)
		elseif verb=="prayerQuickToggle" then return Prayer.quickToggle(player,p)
		elseif verb=="consume" then return Prayer.drink(player,p,item)
		elseif verb=="thieve" then return Prayer.thieve(player,p,item,prompt,humanoid)
		elseif verb=="altarOffer" or verb=="altarPray" then
			if not prompt then return "Visit an altar." end
			local altar=altarAt(item,prompt)
			if not altar then return "This altar is cold." end
			if not regionAllowed(p,altar.region) then return regionDenied(altar.region) end
			visit(player,altar)
			local best=verb=="altarOffer" and PR.bestRemains(p.items)
			if best then return Prayer.offer(player,p,altar,best) end
			return Prayer.pray(player,p,altar)
		elseif verb=="offerRemains" then
			local seen=Prayer.altarSeen[player]
			local altar=seen and os.time()<=seen.untilAt and PR.AltarById[seen.id]
			if not altar then return "Visit an altar to make offerings." end
			if not regionAllowed(p,altar.region) then return regionDenied(altar.region) end
			return Prayer.offer(player,p,altar,validId(item) and item or "")
		end
		return "Unknown action."
	end
	-- Combat view (bridge "stats") and incoming damage (bridge "damage").
	function Prayer.combat(p)
		local r=p.prayer
		if not r or r.points<=0 or not next(r.active) then return nil end
		local e=PR.effects(r.active)
		return {protect=e.protect,offence={melee=e.offence.melee/100,ranged=e.offence.ranged/100,magic=e.offence.magic/100},
			sap=e.sap,mana=1+e.mana,defence=e.defence}
	end
	function Prayer.incoming(p,raw,defense,payload)
		local r=p.prayer
		if not r or r.points<=0 or not next(r.active) then return raw,defense end
		local style=payload.style
		if not Data.CombatStyles.names[style] then style=nil end
		local amount,mult=PR.incoming(raw,style,PR.effects(r.active),payload.worldBoss==true)
		return amount,defense*mult
	end
	-- Snapshot keys.
	function Prayer.state(player,p,stats)
		Prayer.publish(player,p,stats)
		local r=p.prayer
		local seen=Prayer.altarSeen[player]
		local open=seen and os.time()<=seen.untilAt
		local perMinute=drainPerMinute(p,stats)
		local busy=Prayer.riteUntil[player]
		return {points=math.floor(r.points*10+.5)/10,max=Prayer.max(p),active=PR.list(r.active),quick=Prayer.quick(p),
			drain=math.floor(perMinute*10+.5)/10,secondsLeft=if perMinute>0 then math.floor(r.points/perMinute*60) else nil,
			offered=r.offered,altar=if open then seen.id else nil,altarUntil=if open then seen.untilAt else 0,
			riteIn=if busy and busy>os.clock() then math.ceil(busy-os.clock()) else 0}
	end
	function Prayer.thievingState(player,p,stats)
		stats=stats or Progression.computeStats(p,os.time())
		local lvl=level(p.xp.Thieving)
		local gloves,bonus=TH.gloves(p.items)
		local now=os.clock()
		local cds=sessionOf(player,p)
		local chances,cooldowns={},{}
		for _,t in ipairs(TH.Targets) do
			chances[t.id]=math.floor(TH.chance(t,lvl,bonus,stats.deftness)*1000+.5)/1000
			if cds[t.id] and cds[t.id]>now then cooldowns[t.id]=math.ceil(cds[t.id]-now) end
		end
		local stun=Prayer.stunUntil[player]
		return {thefts=p.thieving.thefts,gloves=gloves,gloveBonus=bonus,deftness=stats.deftness,chances=chances,cooldowns=cooldowns,
			stunIn=if stun and stun>now then math.ceil(stun-now) else 0}
	end
	function Prayer.forget(player)
		Prayer.riteUntil[player],Prayer.altarSeen[player],Prayer.stunUntil[player],Prayer.stunSeq[player],Prayer.cooldowns[player]=nil,nil,nil,nil,nil
	end
	task.spawn(function()
		while task.wait(PR.TICK) do
			for player,p in pairs(profiles) do
				if type(p.prayer)=="table" and next(p.prayer.active) then Prayer.step(player,p) end
			end
		end
	end)
end
-- End Prayer & Thieving block.
------------------------------------------------------------------------------
-- Treasure Trails (Treasure Trails team; self-contained block). Shared rules
-- live in Data.Trails (shared/GameData.lua); the step pool, generation, step
-- text and the sanitiser are server-only (trails.lua -> ServerStorage.AetherTrails,
-- so clients never receive an answer). Server-authoritative: the step list,
-- step index, seed, puzzle board and progress are stored in p.trails and only
-- ever advance by a validated action here; clients name a tier or a gesture,
-- never a step. Scroll drops, trail seeds and casket rolls draw from one
-- server-entropy Random.new() (never persisted, never derived from profile
-- state), and a drop that could not be granted (scroll or trail already held)
-- draws nothing. Location steps (dig / riddle / emote) complete only
-- TR.MIN_STEP_SECONDS after the step began and once the reader could have
-- travelled from the trail's previous location step (TR.TRAVEL_SPEED, capped
-- at TR.WARP_SECONDS for legitimate warps).
-- Verbs: trailBegin "<tier>", trailAbandon "<tier>", trailDig ["<tier>"],
-- trailSearch ["<tier>"], trailEmote "<gesture>", trailSlide "<tier>:<UDLR...>",
-- trailCheck, trailOpen "<tier>", trailTeleport "<leaf id>", trailLearn
-- "<emote scroll id>", trailBanner "<banner id>|none".
-- trailTeleport passes the recall gates (ServerStorage.IsleTravelGate from
-- npc.server.lua: not mid-fight, not inside an expedition, alive), has its own
-- cooldown (TR.TELEPORT_COOLDOWN) and zeroes the character's velocity.
-- Hooks: Trails.event(p, kind, id) from the kill bridge, gathering (fishing
-- counts as "fish"), thieving and hunter catches; Trails.migrate in migrate();
-- snapshot key `trails`. Player attribute TrailBanner = banner name or "".
------------------------------------------------------------------------------
do
	-- Server-only step module; absent (e.g. a harness without it) = trails offline.
	local TR
	do
		local okFind,module=pcall(function() return ServerStorage:FindFirstChild("AetherTrails") end)
		if okFind and module then
			local okReq,build=pcall(require,module)
			if okReq and type(build)=="function" then
				local okBuild,lib=pcall(build,Data)
				if okBuild and type(lib)=="table" then TR=lib end
			end
		end
	end
	local Shared=Data.Trails
	Trails.enabled=TR~=nil
	Trails.anchors={} -- name -> {part=BasePart?, retry=os.clock() deadline for a miss}
	Trails.random=Random.new() -- server entropy; never persisted
	Trails.leafAt={} -- UserId -> os.clock() of the last waystone leaf (cleared on leave)
	Players.PlayerRemoving:Connect(function(player) Trails.leafAt[player.UserId]=nil end)
	local function emptyRecord()
		local log={}
		for _,tier in ipairs(Shared.TierOrder) do log[tier]={completed=0,opened=0} end
		return {active={},log=log,uniques={},emotes={},version=Shared.VERSION}
	end
	local function rec(p)
		if type(p.trails)~="table" then p.trails=if TR then (TR.sanitize(nil)) else emptyRecord() end
		return p.trails
	end
	local function tierOf(item) return type(item)=="string" and Shared.Tiers[item] and item or nil end
	local function nameOf(id) return Data.Items[id] and Data.Items[id].name or tostring(id) end
	-- Reader context for step selection: levels and unlocked regions.
	local function readerContext(p)
		local levels,regions={},{}
		for _,skill in ipairs(Data.SkillOrder) do levels[skill]=level((p.xp or {})[skill] or 0) end
		for _,def in ipairs(Data.Regions) do regions[def.id]=regionAllowed(p,def.id)==true end
		return {levels=levels,regions=regions}
	end
	-- Sanitise with the reader's context; a trail that can no longer be drawn
	-- for this reader is dropped and its scroll handed back.
	function Trails.migrate(p)
		if not TR then
			if type(p.trails)~="table" then p.trails=emptyRecord() end
			return
		end
		local clean,lost=TR.sanitize(p.trails,readerContext(p))
		p.trails=clean
		-- A step with no (or a future) start time starts its pacing clock now.
		local now=os.time()
		for _,a in pairs(clean.active) do
			if a.began<=0 or a.began>now then a.began=now end
			if a.lt and a.lt>now then a.lt=now end
		end
		p.items=type(p.items)=="table" and p.items or {}
		for _,tier in ipairs(lost or {}) do
			local scroll=Shared.Tiers[tier].scroll
			if (p.items[scroll] or 0)<1 then p.items[scroll]=1 end
		end
	end
	if __TrailsHarness then __TrailsHarness(Trails) end -- headless tests only (nil in Roblox)
	function Trails.holds(p,tier)
		return (p.items[Shared.Tiers[tier].scroll] or 0)>0 or rec(p).active[tier]~=nil
	end
	-- One scroll or active trail per tier: a second find is simply not made.
	function Trails.grantScroll(p,tier)
		if Trails.holds(p,tier) then return false end
		local id=Shared.Tiers[tier].scroll
		p.items[id]=(p.items[id] or 0)+1
		return true
	end
	-- Set up the step that just became current.
	function Trails.prime(p,tier,a)
		local step=TR.StepById[a.steps[a.step]]
		a.base,a.moves,a.board,a.began=0,0,nil,os.time()
		if step.kind=="skill" and step.action=="craft" then a.base=Journal.counters(p).crafts[step.target] or 0 end
		if step.kind=="puzzle" then a.board=TR.scramble(TR.stepSeed(a.seed,a.step),TR.Tiers[tier].scramble) end
	end
	-- Completes the current step; returns the message.
	function Trails.advance(p,tier,done)
		local t=rec(p)
		local a=t.active[tier]
		if a.step>=#a.steps then
			t.active[tier]=nil
			t.log[tier].completed+=1
			local casket=TR.Tiers[tier].casket
			p.items[casket]=(p.items[casket] or 0)+1
			p.started=true
			return done.."   ·   The "..tier.." trail ends: a "..nameOf(casket).." is yours! Open it from Satchel › Trails."
		end
		a.step+=1
		Trails.prime(p,tier,a)
		return done.."   ·   Your "..tier.." trail continues (step "..a.step..")."
	end
	-- Progress for the current skill step.
	local function skillHave(p,a,step)
		if step.action=="craft" then return math.max(0,(Journal.counters(p).crafts[step.target] or 0)-a.base) end
		return a.base
	end
	-- Craft steps read the craft counters (no craft hook needed).
	function Trails.settle(p)
		local t=rec(p)
		local out={}
		if not TR then return out end
		for _,tier in ipairs(TR.TierOrder) do
			local a=t.active[tier]
			local step=a and TR.StepById[a.steps[a.step]]
			if step and step.kind=="skill" and step.action=="craft" and skillHave(p,a,step)>=step.count then
				table.insert(out,Trails.advance(p,tier,"Crafted "..nameOf(step.target).."."))
			end
		end
		return out
	end
	-- Content hook: kill / gather (fish) / thieve / catch. Rolls scroll drops
	-- and counts skill steps.
	-- A drop is rolled only when it could be granted: holding that tier's scroll
	-- or trail draws nothing, so no player action steers the shared stream.
	function Trails.event(p,kind,id)
		if not TR or type(p)~="table" or type(p.trails)~="table" or type(id)~="string" then return end
		if kind=="gather" and Data.ResourceSkill[id]=="Fishing" then kind="fish" end
		for _,d in ipairs(TR.dropsFor(kind,id)) do
			if not Trails.holds(p,d.tier) and Trails.random:NextNumber()<d.chance and Trails.grantScroll(p,d.tier) then
				note(p,"You found a "..nameOf(TR.Tiers[d.tier].scroll).."! Read it in Satchel › Trails.")
			end
		end
		for _,tier in ipairs(TR.TierOrder) do
			local a=p.trails.active[tier]
			local step=a and TR.StepById[a.steps[a.step]]
			if step and step.kind=="skill" and step.action==kind and step.target==id then
				a.base+=1
				if a.base>=step.count then note(p,Trails.advance(p,tier,"Trail task done.")) end
			end
		end
	end
	-- Positions: anchors under Workspace.Islands (contract §10), found by name.
	-- Hits are kept while parented; misses are cached for TR.ANCHOR_MISS_SECONDS
	-- so a missing anchor never turns every request into a recursive search.
	function Trails.anchor(name)
		local cached=Trails.anchors[name]
		local now=os.clock()
		if cached then
			if cached.part and cached.part.Parent then return cached.part end
			if not cached.part and now<cached.retry then return nil end
		end
		local ok,found=pcall(function()
			local islands=workspace:FindFirstChild("Islands")
			return islands and islands:FindFirstChild("Anchor_"..name,true)
		end)
		found=if ok then found else nil
		Trails.anchors[name]={part=found,retry=now+Shared.ANCHOR_MISS_SECONDS}
		return found
	end
	local function rootPosition(player)
		local character=player.Character
		local root=character and character:FindFirstChild("HumanoidRootPart")
		return root and root.Position
	end
	function Trails.near(player,anchorName,east,north,radius)
		local a=Trails.anchor(anchorName)
		local pos=rootPosition(player)
		if not a or not pos then return false end
		local c=a.CFrame.Position
		local dx,dz=pos.X-(c.X+(east or 0)),pos.Z-(c.Z-(north or 0))
		return dx*dx+dz*dz<=radius*radius and math.abs(pos.Y-c.Y)<=TR.HEIGHT_TOLERANCE
	end
	-- Active trails (optionally one tier) whose current step is `kind`.
	local function current(p,kind,tier)
		local out={}
		for _,id in ipairs(TR.TierOrder) do
			local a=rec(p).active[id]
			local step=a and TR.StepById[a.steps[a.step]]
			if step and step.kind==kind and (tier==nil or tier==id) then table.insert(out,{tier=id,a=a,step=step}) end
		end
		return out
	end
	local function begin(p,tier)
		if not tier then return "Choose a trail tier." end
		local t=rec(p)
		if t.active[tier] then return "You are already following a "..tier.." trail." end
		local scroll=TR.Tiers[tier].scroll
		if (p.items[scroll] or 0)<1 then return "You have no "..nameOf(scroll).."." end
		local seed=Trails.random:NextInteger(1,2147483646) -- server entropy, kept server-side
		local steps=TR.generate(tier,seed,readerContext(p))
		if #steps==0 then return "You cannot make sense of this scroll yet: train further or open more of the isles, then read it again." end
		p.items[scroll]-=1
		local a={seed=seed,steps=steps,step=1}
		t.active[tier]=a
		Trails.prime(p,tier,a)
		p.started=true
		return "You unroll the "..nameOf(scroll)..": "..TR.describe(TR.StepById[steps[1]]).text
	end
	-- Seconds a trail must still wait before its location step may complete:
	-- TR.MIN_STEP_SECONDS since the step began, and the travel time from the
	-- trail's previous location step (distance / TR.TRAVEL_SPEED, at most
	-- TR.WARP_SECONDS). Depends only on time and the reader's own movement, so
	-- the answer is checked only once this is 0 and a wait never leaks it.
	function Trails.wait(player,tier,a)
		local now=os.time()
		local wait=(tonumber(a.began) or 0)+(Shared.MIN_STEP_SECONDS[tier] or 0)-now
		local pos=rootPosition(player)
		if a.lt and a.lx and a.lz and pos then
			local dx,dz=pos.X-a.lx,pos.Z-a.lz
			wait=math.max(wait,a.lt+math.min(math.sqrt(dx*dx+dz*dz)/Shared.TRAVEL_SPEED,Shared.WARP_SECONDS)-now)
		end
		return math.max(0,math.ceil(wait))
	end
	local function located(player,p,kind,tier,radius,fit,success,fail)
		local list=current(p,kind,tier)
		if #list==0 then return nil end
		local waitFor
		for _,c in ipairs(list) do
			local s=c.step
			local w=Trails.wait(player,c.tier,c.a)
			if w>0 then
				waitFor=math.min(waitFor or w,w)
			elseif Trails.near(player,s.anchor,if kind=="dig" then s.east else 0,if kind=="dig" then s.north else 0,radius) and fit(c) then
				if s.region and not regionAllowed(p,s.region) then return regionDenied(s.region) end
				local pos=rootPosition(player)
				if pos then c.a.lt,c.a.lx,c.a.lz=os.time(),pos.X,pos.Z end
				return Trails.advance(p,c.tier,success(c))
			end
		end
		if waitFor then return "The trail is still fresh: study the clue a little longer ("..waitFor.."s)." end
		return fail
	end
	local function openCasket(p,tier)
		if not tier then return "Choose a casket." end
		local id=TR.Tiers[tier].casket
		if (p.items[id] or 0)<1 then return "You have no "..nameOf(id).."." end
		local stats=Progression.computeStats(p,os.time())
		local t=rec(p)
		local loot=TR.openCasket(tier,function() return Trails.random:NextNumber() end,stats.magicFind,stats.petLuck,Progression.rollDrops)
		p.items[id]-=1
		t.log[tier].opened+=1
		p.coins+=loot.coins
		local names={}
		for item,n in pairs(loot.items) do
			p.items[item]=(p.items[item] or 0)+n
			table.insert(names,"+"..n.." "..nameOf(item))
		end
		table.sort(names)
		local text="Opened the "..nameOf(id)..": +"..loot.coins.." coins"..(if #names>0 then ", "..table.concat(names,", ") else "")
		for item,n in pairs(loot.uniques) do
			t.uniques[item]=(t.uniques[item] or 0)+n
			text..="   ·   Clue log: "..nameOf(item).."!"
		end
		if loot.master then
			text..=if Trails.grantScroll(p,"Master") then "   ·   An "..nameOf(TR.Tiers.Master.scroll).." was tucked inside!" else "   ·   A Master scroll crumbles: you already hold one."
		end
		return text
	end
	function Trails.action(player,p,verb,item)
		if not TR then return "The trail-keepers are still charting the isles. Try again shortly." end
		local t=rec(p)
		if verb=="trailBegin" then return begin(p,tierOf(item))
		elseif verb=="trailAbandon" then
			local tier=tierOf(item)
			if not tier or not t.active[tier] then return "No such trail to abandon." end
			t.active[tier]=nil
			return "You let the "..tier.." trail go cold."
		elseif verb=="trailDig" then
			if (p.items[TR.SPADE] or 0)<1 then return "You need a "..nameOf(TR.SPADE).." to dig (forge one at a Forge)." end
			return located(player,p,"dig",tierOf(item),TR.DIG_RADIUS,function() return true end,
				function(c) return "Your spade strikes a buried tin! ("..c.tier.." trail)" end,"You dig, but find only soil and worms.")
				or "None of your trails asks you to dig."
		elseif verb=="trailSearch" then
			return located(player,p,"riddle",tierOf(item),TR.SEARCH_RADIUS,function() return true end,
				function(c)
					local npc=c.step.npc and Data.Townsfolk.NPCs[c.step.npc]
					return (if npc then npc.name.." slips you a folded note." else "Tucked out of sight, you find the next note.").." ("..c.tier.." trail)"
				end,"You search, but find nothing here.") or "None of your trails is a riddle right now."
		elseif verb=="trailEmote" then
			local gesture=type(item)=="string" and TR.Gestures[item] and item
			if not gesture then return "Choose an emote." end
			local missing
			local result=located(player,p,"emote",nil,TR.EMOTE_RADIUS,function(c)
				if c.step.gesture~=gesture then return false end
				for _,id in ipairs(c.step.wear) do
					local def=Data.Items[id]
					if not def or p.equipment[def.slot]~=id then missing=id return false end
				end
				return true
			end,function(c) return "A hooded stranger nods at your "..TR.Gestures[gesture].." and hands you a note. ("..c.tier.." trail)" end,nil)
			if result then return result end
			if missing then return "The stranger frowns: you are not wearing "..nameOf(missing).."." end
			return "You perform the "..TR.Gestures[gesture]..". Nobody seems to notice."
		elseif verb=="trailSlide" then
			local tierText,moves=string.match(type(item)=="string" and item or "","^(%a+):([UDLR]+)$")
			local tier=tierOf(tierText)
			local c=tier and current(p,"puzzle",tier)[1]
			if not c then return "No puzzle box is open." end
			local board,bad=TR.applyMoves(c.a.board,moves)
			if not board then return if bad and bad>0 then "That tile cannot slide (move "..bad..")." else "Too many moves at once." end
			c.a.board=board
			c.a.moves+=#moves
			if board==TR.SOLVED then return Trails.advance(p,tier,"The "..c.step.name.." clicks open after "..c.a.moves.." moves!") end
			return "The tiles slide."
		elseif verb=="trailCheck" then
			local done=Trails.settle(p)
			return if #done>0 then table.concat(done,"   ·   ") else "Your trails are as you left them."
		elseif verb=="trailOpen" then return openCasket(p,tierOf(item))
		elseif verb=="trailTeleport" then
			local tp=type(item)=="string" and TR.TeleportById[item]
			if not tp then return "Choose a waystone leaf." end
			if (p.items[tp.id] or 0)<1 then return "You have no "..nameOf(tp.id).."." end
			if not regionAllowed(p,tp.region) then return regionDenied(tp.region) end
			local last=Trails.leafAt[player.UserId]
			local now=os.clock()
			if last and now-last<Shared.TELEPORT_COOLDOWN then
				return "The Skyway is still settling from your last leaf ("..math.ceil(Shared.TELEPORT_COOLDOWN-(now-last)).."s)."
			end
			-- The recall gates (npc.server.lua): alive, not mid-fight, not in an expedition.
			local gate=ServerStorage:FindFirstChild("IsleTravelGate")
			if not gate then return "The leaf will not carry you right now." end
			local okGate,verdict=pcall(gate.Invoke,gate,player)
			if not okGate or verdict~=true then return if okGate and type(verdict)=="string" then verdict else "The leaf will not carry you right now." end
			local a=Trails.anchor(tp.anchor)
			local character=player.Character
			local root=character and character:FindFirstChild("HumanoidRootPart")
			if not a or not root then return "The leaf will not carry you right now." end
			p.items[tp.id]-=1
			Trails.leafAt[player.UserId]=now
			player:SetAttribute("FastTravelAt",os.clock()) -- known fast travel (Aether Mote pickup checks)
			character:PivotTo(CFrame.new(a.CFrame.Position+Vector3.new(0,4,0)))
			root.AssemblyLinearVelocity=Vector3.zero
			return "The leaf crumbles to light: you step out at "..tp.name.."."
		elseif verb=="trailLearn" then
			local def=type(item)=="string" and Data.Items[item]
			if not def or def.category~="emote" or not TR.Emotes[def.emote] then return "Choose an emote scroll." end
			if (p.items[item] or 0)<1 then return "You have no "..def.name.."." end
			if table.find(t.emotes,def.emote) then return "You already know "..TR.Emotes[def.emote].name.."." end
			p.items[item]-=1
			table.insert(t.emotes,def.emote)
			return "You learned the "..TR.Emotes[def.emote].name.." emote."
		elseif verb=="trailBanner" then
			if item=="none" then t.banner=nil; player:SetAttribute("TrailBanner","") return "Banner lowered." end
			local def=type(item)=="string" and Data.Items[item]
			if not def or def.category~="banner" or (p.items[item] or 0)<1 then return "Choose a banner you own." end
			t.banner=item
			player:SetAttribute("TrailBanner",def.name)
			return "You raise the "..def.name.."."
		end
		return "Unknown action."
	end
	-- Snapshot key `trails` (step text and hints only; never the answers).
	function Trails.state(player,p)
		local t=rec(p)
		if not TR then return {active={},log=t.log,uniques=t.uniques or {},emotes=t.emotes or {},spade=(p.items[Shared.SPADE] or 0)>0,offline=true} end
		for _,text in ipairs(Trails.settle(p)) do note(p,text) end
		local active={}
		for _,tier in ipairs(TR.TierOrder) do
			local a=t.active[tier]
			if a then
				local step=TR.StepById[a.steps[a.step]]
				local d=TR.describe(step)
				local row={tier=tier,step=a.step,kind=step.kind,style=d.style,text=d.text,hint=d.hint,guide=d.guide}
				if step.kind=="emote" then row.gesture=step.gesture; row.wear=table.clone(step.wear) end
				if step.kind=="skill" then row.need=step.count; row.have=skillHave(p,a,step) end
				if step.kind=="puzzle" then row.board=a.board; row.moves=a.moves end
				active[tier]=row
			end
		end
		local banner=t.banner and (p.items[t.banner] or 0)>0 and Data.Items[t.banner].name or ""
		if player.GetAttribute and player:GetAttribute("TrailBanner")~=banner then player:SetAttribute("TrailBanner",banner) end
		return {active=active,log=t.log,uniques=t.uniques,emotes=t.emotes,banner=t.banner,spade=(p.items[TR.SPADE] or 0)>0}
	end
end
-- End Treasure Trails block.
-- Slayer tasks (Slayer team). Rules and data: Data.SlayerTasks (shared/GameData.lua).
-- Verbs (item <= 64 chars):
--   slayerTask "<master>"    take a task from a master (Combat/Slayer gates, no
--                            current task); weighted among reachable, unblocked
--                            families (ST.assign), never the family just finished
--                            when another is possible
--   slayerSkip               pay ST.SKIP_COST points: a new task from the same
--                            master; the streak is kept
--   slayerCancel             drop the task for free; the streak resets to 0
--   slayerBlock "<family>"   pay ST.BLOCK_COST points to stop a family being
--                            assigned (ST.blockSlots); blocking the current task drops it;
--                            refused when an available master would be left with
--                            fewer than ST.MIN_CANDIDATES families (ST.blockAllowed)
--   slayerUnblock "<family>" free a block slot (no refund)
--   slayerBuy "<shop id>"    ST.Shop: unlocks, extensions, consumables, titles, visor crafts
--                            (a craft refuses while a cost item is worn: unequip it first)
--   slayerTitle "<id>|none"  wear an owned title (player attribute SlayerTitle)
-- Credit: bridge "kill" (combat's credit rules: damage dealt, alive, within
-- range, Ironman solo; multishot extras and party members each report their own
-- kill) with task=true (combat: ST.taskEligible, >= ST.TASK_SHARE of max health
-- or top damager) and "seaCreature" kills (owner only) call SlayerTasks.onKill. Only a kill
-- of the assigned family counts; each pays ST.killXp Slayer XP. With Call of the
-- Superior unlocked a land task kill rolls ST.SUPERIOR_CHANCE (none when the
-- monster's level < Combat x ST.SUPERIOR_LEVEL_RATIO): the server issues
-- a ticket {id, expires} under a per-player sequence and returns
-- superior = {id, seq} in the kill reply; Combat spawns it by the dead monster,
-- owned by this player, and settles it once through bridge "slayerSuperior"
-- {seq, monster, result = "kill"|"despawn"} (unique loot, Slayer XP, superior
-- log, +1 task progress). Bridge "stats" adds slayer = {level, family, visor}.
-- Profile p.slayerTasks = {task = {master, family, amount, killed, extended} | nil,
-- streak, completed, points, blocked = {family...}, unlocks = {[id] = true},
-- superiors = {[superiorId] = kills}, title = shop id | "", last = family | nil}.
-- Player attributes: SlayerTask "<family>:<killed>:<amount>" | "", SlayerTitle, SlayerLevel,
-- SlayerVisor (worn visor id | ""; combat drops its stats cache when it or SlayerTask changes).
-- Snapshot key: slayerTasks. Tickets are session-only (SlayerTasks.forget).
------------------------------------------------------------------------------
local SlayerTasks={verbs={slayerTask=true,slayerSkip=true,slayerCancel=true,slayerBlock=true,slayerUnblock=true,slayerBuy=true,slayerTitle=true},
	tickets={},deniedAt={}}
do
	local ST=Data.SlayerTasks
	local function count(v,limit)
		local n=tonumber(v)
		if not n or n~=n or n<0 then return 0 end
		return math.floor(math.min(n,limit or 1e12))
	end
	local function itemName(id) return Data.Items[id] and Data.Items[id].name or tostring(id) end
	local function familyName(id) local f=ST.FamilyById[id]; return f and f.name or tostring(id) end
	-- Older saves gain an empty ledger; tampered entries are dropped or clamped.
	function SlayerTasks.migrate(p)
		local r=type(p.slayerTasks)=="table" and p.slayerTasks or {}
		local out={streak=count(r.streak),completed=count(r.completed),points=count(r.points,1e9),blocked={},unlocks={},superiors={},title="",task=nil,last=nil}
		local t=r.task
		if type(t)=="table" and ST.MasterById[t.master] and ST.FamilyById[t.family] then
			local amount=count(t.amount,ST.MAX_AMOUNT)
			local killed=count(t.killed,amount)
			if amount>=1 and killed<amount then out.task={master=t.master,family=t.family,amount=amount,killed=killed,extended=t.extended==true} end
		end
		local slots=0
		if type(r.unlocks)=="table" then
			for id,v in pairs(r.unlocks) do
				local e=ST.ShopById[id]
				if v==true and e and (e.kind=="unlock" or e.kind=="extend" or e.kind=="title") then out.unlocks[id]=true end
			end
		end
		slots=ST.blockSlots(out.unlocks)
		if type(r.blocked)=="table" then
			for _,id in ipairs(r.blocked) do
				if ST.FamilyById[id] and not table.find(out.blocked,id) and #out.blocked<slots then table.insert(out.blocked,id) end
			end
		end
		if out.task and table.find(out.blocked,out.task.family) then out.task=nil end
		if type(r.superiors)=="table" then
			for id,n in pairs(r.superiors) do if ST.Superiors[id] and count(n)>0 then out.superiors[id]=count(n) end end
		end
		if type(r.title)=="string" and out.unlocks[r.title] and ST.ShopById[r.title].kind=="title" then out.title=r.title end
		if ST.FamilyById[r.last] then out.last=r.last end
		p.slayerTasks=out
	end
	local function ledger(p)
		if type(p.slayerTasks)~="table" then SlayerTasks.migrate(p) end
		return p.slayerTasks
	end
	local function slayerLevel(p) return level(p.xp.Slayer) end
	-- Context for the pure rules: levels and the regions this journal may enter.
	function SlayerTasks.context(p)
		local levels={}
		for _,skill in ipairs(Data.SkillOrder) do levels[skill]=level(p.xp[skill]) end
		local regions={}
		for _,r in ipairs(Data.Regions) do if regionAllowed(p,r.id) then regions[r.id]=true end end
		return {combat=levels.Combat,slayer=levels.Slayer,levels=levels,regions=regions}
	end
	function SlayerTasks.publish(player,p)
		local st=ledger(p)
		local t=st.task
		player:SetAttribute("SlayerTask",if t then t.family..":"..t.killed..":"..t.amount else "")
		local title=st.title~="" and ST.ShopById[st.title]
		player:SetAttribute("SlayerTitle",if title then title.title else "")
		player:SetAttribute("SlayerLevel",slayerLevel(p))
		-- Combat drops its cached "stats" when this (or SlayerTask) changes, so the visor bonus is never stale.
		local helmet=p.equipment and p.equipment.helmet
		player:SetAttribute("SlayerVisor",if ST.visorBonus(helmet) then helmet else "")
	end
	-- Is a shop cost item worn (gear slot or accessory bag)? Crafting refuses rather than consume it.
	local function worn(p,id)
		for _,e in pairs(p.equipment or {}) do if e==id then return true end end
		return type(p.accessoryBag)=="table" and table.find(p.accessoryBag,id)~=nil
	end
	-- Combat view (bridge "stats"): Slayer level, task family, equipped visor bonus.
	function SlayerTasks.combat(p)
		local st=ledger(p)
		return {level=slayerLevel(p),family=st.task and st.task.family or nil,visor=ST.visorBonus(p.equipment and p.equipment.helmet)}
	end
	-- Snapshot (Hunt > Slayer page).
	function SlayerTasks.state(player,p)
		local st=ledger(p)
		SlayerTasks.publish(player,p)
		local ctx=SlayerTasks.context(p)
		local masters,families={},{}
		for _,m in ipairs(ST.Masters) do
			local ok,reason=ST.masterAvailable(m.id,ctx)
			masters[m.id]={ok=ok==true,reason=reason}
		end
		for _,f in ipairs(ST.Families) do
			local ok,reason=ST.familyReachable(f.id,ctx)
			families[f.id]={ok=ok==true,reason=reason}
		end
		local unlocks={}
		for id in pairs(st.unlocks) do table.insert(unlocks,id) end
		table.sort(unlocks)
		local book=SlayerTasks.tickets[player]
		local live=0
		if book then for _ in pairs(book.live) do live+=1 end end
		-- Families a block would refuse (ST.blockAllowed): {[family] = reason}.
		local blockRefusal={}
		for _,f in ipairs(ST.Families) do
			if not table.find(st.blocked,f.id) then
				local ok,reason=ST.blockAllowed(f.id,ctx,st.blocked)
				if not ok then blockRefusal[f.id]=reason end
			end
		end
		return {task=st.task and table.clone(st.task) or nil,streak=st.streak,completed=st.completed,points=st.points,blocked=table.clone(st.blocked),
			blockSlots=ST.blockSlots(st.unlocks),unlocks=unlocks,superiors=table.clone(st.superiors),title=st.title,level=ctx.slayer,
			masters=masters,families=families,superiorsLive=live,nextMult=ST.streakMult(st.streak+1),blockRefusal=blockRefusal}
	end
	local function assign(p,masterId)
		local st=ledger(p)
		local task,reason=ST.assign(masterId,SlayerTasks.context(p),st.blocked,st.unlocks,roll(),roll(),st.last)
		if not task then return nil,reason end
		st.task=task
		return task
	end
	local function taskText(task)
		local m=ST.MasterById[task.master]
		return (m and m.name or task.master).." assigns: slay "..task.amount.." "..familyName(task.family)..(if task.extended then " (extended)" else "").."."
	end
	-- Task completion: points (x streak), bounty, notices.
	local function complete(p)
		local st=ledger(p)
		local task=st.task
		st.task=nil
		st.streak+=1
		st.completed+=1
		st.last=task.family
		local mult=ST.streakMult(st.streak)
		local points=ST.pointsFor(task.master,st.streak)
		st.points+=points
		local bounty=ST.bountyFor(task.master,st.unlocks)
		p.coins+=bounty
		note(p,"Slayer task complete! +"..points.." Slayer points"..(if mult>1 then " (streak "..st.streak.." x"..mult..")" else "").." · +"..bounty.." coins. Return to a master for a new task.")
	end
	-- One credited kill. Returns {id, seq} when a superior rises (land kills only).
	function SlayerTasks.onKill(player,p,monsterId,monster,sea)
		local st=ledger(p)
		local task=st.task
		if not task or not ST.inFamily(task.family,monsterId) then return nil end
		task.killed=math.min(task.amount,task.killed+1)
		grantXp(p,"Slayer",ST.killXp(monster))
		local superior=nil
		if not sea then
			local id=ST.rollSuperior(st.unlocks.SuperiorCalling==true,monsterId,roll,level(p.xp.Combat))
			if id then superior=SlayerTasks.issue(player,id) end
			if superior then note(p,"A "..ST.Superiors[id].name.." emerges! Only you can claim it.") end
		end
		if task.killed>=task.amount then complete(p) end
		SlayerTasks.publish(player,p)
		return superior
	end
	-- Superior tickets ------------------------------------------------------------
	function SlayerTasks.book(player)
		local book=SlayerTasks.tickets[player]
		if not book then book={seq=0,live={}}; SlayerTasks.tickets[player]=book end
		local now=os.clock()
		for seq,ticket in pairs(book.live) do if now>ticket.expires then book.live[seq]=nil end end
		return book
	end
	function SlayerTasks.issue(player,id)
		local book=SlayerTasks.book(player)
		local live=0
		for _ in pairs(book.live) do live+=1 end
		if live>=ST.SUPERIOR_LIVE then return nil end
		book.seq+=1
		book.live[book.seq]={id=id,expires=os.clock()+ST.SUPERIOR_LIFETIME+15}
		return {id=id,seq=book.seq}
	end
	-- Bridge "slayerSuperior" {seq, monster, result}: settles a ticket once.
	function SlayerTasks.superiorReport(player,p,payload)
		local seq,id,result=payload.seq,payload.monster,payload.result
		if type(seq)~="number" or seq%1~=0 or not validId(id) or (result~="kill" and result~="despawn") then return {ok=false,reason="invalid"} end
		local book=SlayerTasks.tickets[player]
		local ticket=book and book.live[seq]
		if not ticket or ticket.id~=id then return {ok=false,reason="ticket"} end
		book.live[seq]=nil
		if result=="despawn" then return {ok=true,message="The superior withdrew."} end
		if os.clock()>ticket.expires then return {ok=false,reason="expired"} end
		local def=ST.Superiors[id]
		local st=ledger(p)
		local stats=Progression.computeStats(p,os.time())
		p.started=true
		local xp=ST.killXp(def)
		grantXp(p,"Slayer",xp)
		p.coins+=def.coins; HudFeed.coins(p,def.coins)
		local drops=Progression.rollDrops(def.drops,stats.magicFind,roll,stats.petLuck)
		for item,n in pairs(drops) do pickup(p,item,n) end
		p.bestiary[def.base]=(p.bestiary[def.base] or 0)+1
		st.superiors[id]=(st.superiors[id] or 0)+1
		local task=st.task
		if task and ST.inFamily(task.family,def.base) then
			task.killed=math.min(task.amount,task.killed+1)
			if task.killed>=task.amount then complete(p) end
		end
		SlayerTasks.publish(player,p)
		local names={}
		for item,n in pairs(drops) do table.insert(names,"+"..n.." "..itemName(item)) end
		table.sort(names)
		return {ok=true,drops=drops,message=def.name.." slain • +"..def.coins.." coins, +"..xp.." Slayer XP"..(if #names>0 then ", "..table.concat(names,", ") else "")}
	end
	-- Bridge "slayerDenied" {monster}: tell the player the Slayer level a monster needs (rate-limited).
	function SlayerTasks.denied(player,p,payload)
		local need=ST.slayerLevelFor(payload.monster)
		if need<=0 or os.clock()<(SlayerTasks.deniedAt[player] or 0) then return nil end
		SlayerTasks.deniedAt[player]=os.clock()+3
		local def=Data.Monsters[payload.monster]
		return "You need Slayer "..need.." to harm the "..def.name.." (you have "..slayerLevel(p)..")."
	end
	function SlayerTasks.forget(player)
		SlayerTasks.tickets[player],SlayerTasks.deniedAt[player]=nil,nil
	end
	-- Verbs ------------------------------------------------------------------------
	function SlayerTasks.action(player,p,verb,item)
		local st=ledger(p)
		local reply
		if verb=="slayerTask" then
			if st.task then return "You already have a task: "..ST.describe(st.task)..". Finish, skip or cancel it first." end
			if not validId(item) or not ST.MasterById[item] then return "Choose a Slayer master." end
			local task,reason=assign(p,item)
			if not task then return ST.MasterById[item].name..": "..tostring(reason).."." end
			reply=taskText(task)
		elseif verb=="slayerSkip" then
			if not st.task then return "You have no task to skip." end
			if st.points<ST.SKIP_COST then return "Skipping costs "..ST.SKIP_COST.." Slayer points." end
			local master=st.task.master
			local skipped=st.task.family
			st.points-=ST.SKIP_COST
			st.task=nil
			local task=assign(p,master)
			if not task then reply="Task skipped (-"..ST.SKIP_COST.." points). "..ST.MasterById[master].name.." has nothing else for you right now."
			else reply="Task skipped (-"..ST.SKIP_COST.." points). "..taskText(task) end
			if task and task.family==skipped then reply..=" (the same family again)" end
		elseif verb=="slayerCancel" then
			if not st.task then return "You have no task to cancel." end
			st.task=nil
			local lost=st.streak
			st.streak=0
			reply="Task cancelled."..(if lost>0 then " Your streak of "..lost.." is broken." else "")
		elseif verb=="slayerBlock" then
			local f=validId(item) and ST.FamilyById[item]
			if not f then return "Choose a monster family to block." end
			if table.find(st.blocked,f.id) then return f.name.." is already blocked." end
			if #st.blocked>=ST.blockSlots(st.unlocks) then return "Every block slot is full. Unblock a family first." end
			if st.points<ST.BLOCK_COST then return "Blocking costs "..ST.BLOCK_COST.." Slayer points." end
			local allowed,why=ST.blockAllowed(f.id,SlayerTasks.context(p),st.blocked)
			if not allowed then return "You cannot block "..f.name..": "..tostring(why).."." end
			st.points-=ST.BLOCK_COST
			table.insert(st.blocked,f.id)
			reply=f.name.." blocked (-"..ST.BLOCK_COST.." points)."
			if st.task and st.task.family==f.id then st.task=nil; reply..=" Your current task was dropped (streak kept)." end
		elseif verb=="slayerUnblock" then
			local index=validId(item) and table.find(st.blocked,item)
			if not index then return "That family is not blocked." end
			table.remove(st.blocked,index)
			reply=familyName(item).." unblocked."
		elseif verb=="slayerBuy" then
			local e=validId(item) and ST.ShopById[item]
			local levels={}
			for _,skill in ipairs(Data.SkillOrder) do levels[skill]=level(p.xp[skill]) end
			local ok,reason=ST.canBuy(item,{points=st.points,unlocks=st.unlocks,levels=levels,items=p.items})
			if not ok then return reason end
			-- A worn cost item (e.g. the Hunter's Visor being imbued) is never consumed: unequip it first.
			for id in pairs(e.costs or {}) do
				if worn(p,id) then return "Unequip "..itemName(id).." before using it to craft." end
			end
			st.points-=e.cost
			for id,n in pairs(e.costs or {}) do p.items[id]=(p.items[id] or 0)-n; if p.items[id]<=0 then p.items[id]=nil end end
			if e.kind=="unlock" or e.kind=="extend" or e.kind=="title" then st.unlocks[e.id]=true end
			if e.kind=="title" then st.title=e.id end
			for id,n in pairs(e.gives or {}) do collect(p,id,n) end
			reply=if e.kind=="craft" then "Assembled: "..itemName(next(e.gives)).."." elseif e.kind=="consumable" then "Bought "..e.name.." (-"..e.cost.." points)."
				else "Unlocked "..e.name.." (-"..e.cost.." points)."
		elseif verb=="slayerTitle" then
			if item=="none" then st.title=""; reply="Title hidden."
			else
				local e=validId(item) and ST.ShopById[item]
				if not e or e.kind~="title" or not st.unlocks[e.id] then return "You have not earned that title." end
				st.title=e.id
				reply="Now wearing the title "..e.title.."."
			end
		else
			return "Unknown slayer action."
		end
		p.started=true
		SlayerTasks.publish(player,p)
		return reply
	end
end
-- End Slayer tasks block.
------------------------------------------------------------------------------
-- Minigames (Minigames team; self-contained block). Skybreach Siege and
-- Tempest Haul run in minigames.server.lua; this block owns the journal side:
--   bridge op "minigame" {action = "info"}   -> {combat, levels, ironman, lumenward, rollRoom}
--                        {action = "spend", item = "Timber", amount}  -> {ok} (barricade repairs)
--                        {action = "settle", game, tier, points, won, partySize, seconds, xp,
--                         forfeit, xpOnly, required, recent}
--       validates and clamps everything (points <= MAX_POINTS_PER_SECOND x seconds;
--       XP only in the game's skills: Siege Carpentry <= REPAIR_XP_LIMIT repairs,
--       Haul XP <= Haul.xpPerSecond x seconds summed over its skills), pays XP,
--       Commendations (Siege: Data.Minigames.Siege.reward with the required points,
--       never below Siege.requiredPoints(seconds), and only with a recent action)
--       or Squall Cache rolls (Haul: Data.Minigames.Haul.rolls, capped by match
--       time), and writes the minigame log. xpOnly = pay XP only (a member who
--       disconnected mid-match; no log, no reward). Rolls past the 500 bank cap
--       are opened on the spot, never dropped.
--   verbs  mgBuy "<shop id>"     Commendation shop (Lumenward armour, XP lamps, cosmetics)
--          mgRoll "1"|"all"      open banked Squall Cache rolls (up to 20 at once)
--          mgTitle "<id>|none"   wear an owned cosmetic title (player attribute MinigameTitle)
-- Lumenward: the four-piece outfit's helm style is applied inside the shared
-- Progression.computeStats (Data.Sets.Lumenward.style), so the client agrees.
-- Profile p.minigames = {commendations, rolls, unlocks = {[id] = true}, title,
-- log = {[game] = {played, won, points, best, paid}}}; snapshot key minigames.
------------------------------------------------------------------------------
local Minigames={verbs={mgBuy=true,mgRoll=true,mgTitle=true}}
do
	local MG=Data.Minigames
	local ROLL_BANK=500
	local function styleOf(p) return MG.lumenwardStyle(p,Progression.equipped) end
	function Minigames.migrate(p) p.minigames=MG.migrate(p.minigames) end
	local function ledger(p)
		if type(p.minigames)~="table" then Minigames.migrate(p) end
		return p.minigames
	end
	local function levels(p)
		local out={}
		for _,skill in ipairs(Data.SkillOrder) do out[skill]=level(p.xp[skill]) end
		return out
	end
	local function int(v,lo,hi)
		v=tonumber(v)
		if not v or v~=v then return lo end
		return math.clamp(math.floor(v),lo,hi)
	end
	function Minigames.publish(player,p)
		local m=ledger(p)
		local e=m.title~="" and MG.ShopById[m.title]
		player:SetAttribute("MinigameTitle",if e then e.title else "")
	end
	function Minigames.state(player,p)
		local m=ledger(p)
		Minigames.publish(player,p)
		local lv=levels(p)
		local lamps={}
		for skill in pairs(MG.LampSkills) do lamps[skill]=MG.lampXp(skill,lv[skill]) end
		local unlocks={}
		for id in pairs(m.unlocks) do table.insert(unlocks,id) end
		table.sort(unlocks)
		local log={}
		for game,l in pairs(m.log) do log[game]=table.clone(l) end
		local style=styleOf(p)
		return {commendations=m.commendations,rolls=m.rolls,unlocks=unlocks,title=m.title,log=log,lamps=lamps,lumenward=style and style.style or nil}
	end
	-- XP a settlement may pay, by skill (only the game's own skills).
	-- Siege: Carpentry from at most REPAIR_XP_LIMIT repairs (and one per cooldown).
	-- Haul: each skill's XP is worth amount / Haul.xpPerSecond(level) seconds of
	-- play; the sum may not exceed the seconds played (plus one action of slack),
	-- else everything scales down: XP/h stays at XP_RATIO x the solo rate.
	local function settleXp(game,lv,seconds,xp)
		local out={}
		if type(xp)~="table" then return out end
		if game=="Siege" then
			local per=MG.Siege.repairXp(lv.Carpentry)
			out.Carpentry=int(xp.Carpentry,0,math.floor(per*math.min(MG.Siege.REPAIR_XP_LIMIT,seconds/MG.ACTION_COOLDOWN+1)))
			return out
		end
		local used=0
		for _,skill in pairs(MG.Haul.ActionSkill) do
			local a=tonumber(xp[skill])
			if out[skill]==nil and a and a==a and a>0 and a<1e9 then
				out[skill]=a
				used+=a/MG.Haul.xpPerSecond(lv[skill])
			end
		end
		local budget=seconds+MG.Haul.Model.catch
		local scale=if used>budget then budget/used else 1
		for skill,a in pairs(out) do out[skill]=math.floor(a*scale) end
		return out
	end
	-- Opens n Squall Caches straight into the journal; returns the loot text.
	local function openCaches(p,n)
		local coins,items=0,{}
		for _=1,n do
			local loot=MG.Haul.rollCache(level(p.xp.Fishing),roll)
			coins+=loot.coins
			for id,k in pairs(loot.items) do items[id]=(items[id] or 0)+k end
		end
		p.coins+=coins
		local names={}
		for id,k in pairs(items) do
			collect(p,id,k)
			local def=Data.Items[id]
			table.insert(names,"+"..k.." "..(def and def.name or id))
		end
		table.sort(names)
		return "+"..coins.." coins"..(if #names>0 then ", "..table.concat(names,", ") else "")
	end
	function Minigames.settle(player,p,payload)
		local game=payload.game
		local rules=(game=="Siege" or game=="Haul") and MG[game]
		if not rules then return {ok=false,reason="invalid"} end
		if game=="Siege" and not MG.Siege.TierById[payload.tier] then return {ok=false,reason="invalid"} end
		local m=ledger(p)
		local lv=levels(p)
		local seconds=int(payload.seconds,1,rules.TIME_LIMIT+120)
		local gained={}
		-- xpSeconds: the part of the match this XP covers (after an earlier xpOnly settlement).
		local xpSeconds=if payload.xpSeconds~=nil then int(payload.xpSeconds,1,seconds) else seconds
		for skill,amount in pairs(settleXp(game,lv,xpSeconds,payload.xp)) do
			if amount>0 then grantXp(p,skill,amount); table.insert(gained,"+"..amount.." "..skill.." XP") end
		end
		table.sort(gained)
		p.started=true
		-- A disconnected member's XP (paid while the journal is still live): no log, no reward.
		if payload.xpOnly==true then return {ok=true,paid=0,points=0,message=table.concat(gained," • ")} end
		local points=int(payload.points,0,MG.MAX_POINTS_PER_SECOND*seconds)
		local won=payload.won==true and payload.forfeit~=true
		local required=rules.MIN_POINTS
		local recent=true
		if game=="Siege" then
			required=math.max(MG.Siege.requiredPoints(seconds,0),int(payload.required,0,MG.MAX_POINTS_PER_SECOND*seconds+1))
			recent=payload.recent~=false
		end
		local log=m.log[game]
		log.played+=1
		log.points+=points
		log.best=math.max(log.best,points)
		if won and recent and points>=required then log.won+=1 end -- a win counts only for members who earned it
		local parts={}
		local paid=0
		if game=="Siege" then
			paid=if recent then MG.Siege.reward(payload.tier,points,won,required) else 0
			m.commendations+=paid
			if paid>0 then table.insert(parts,"+"..paid.." Commendations ("..m.commendations.." banked)")
			elseif won and not recent then table.insert(parts,"No Commendations: no action in the last "..MG.Siege.RECENT_SECONDS.." s")
			elseif won then table.insert(parts,"No Commendations: "..points.." / "..required.." points") end
		else
			paid=MG.Haul.rolls(points,won,payload.partySize,seconds)
			local banked=math.min(paid,math.max(0,ROLL_BANK-m.rolls))
			m.rolls+=banked
			if banked>0 then table.insert(parts,"+"..banked.." Squall Cache roll"..(if banked==1 then "" else "s").." (open them in Hunt › Minigames)")
			elseif won and paid==0 then table.insert(parts,"No reward: "..points.." / "..MG.Haul.MIN_POINTS.." points") end
			if paid>banked then
				-- The bank is full: never drop a roll, open the overflow on the spot.
				table.insert(parts,"Cache bank full ("..ROLL_BANK.."): "..(paid-banked).." opened on the spot: "..openCaches(p,paid-banked))
			end
		end
		log.paid+=paid
		for _,g in ipairs(gained) do table.insert(parts,g) end
		return {ok=true,paid=paid,points=points,required=required,message=table.concat(parts," • ")}
	end
	function Minigames.bridge(player,p,payload)
		local action=payload.action
		if action=="info" then
			local lv=levels(p)
			return {combat=lv.Combat,levels=lv,ironman=p.ironman==true,lumenward=styleOf(p)~=nil,rollRoom=math.max(0,ROLL_BANK-ledger(p).rolls)}
		elseif action=="spend" then
			local n=int(payload.amount,1,5)
			if payload.item~="Timber" or (p.items.Timber or 0)<n then return {ok=false} end
			p.items.Timber-=n
			return {ok=true}
		elseif action=="settle" then
			return Minigames.settle(player,p,payload)
		end
		return nil
	end
	function Minigames.action(player,p,verb,item)
		local m=ledger(p)
		local reply
		if verb=="mgBuy" then
			local lv=levels(p)
			local e,why=MG.canBuy(validId(item) and item or "",m,lv)
			if not e then return why end
			m.commendations-=e.cost
			if e.kind=="armor" then
				collect(p,e.item,1)
				reply="Bought "..Data.Items[e.item].name.." for "..e.cost.." Commendations."
			elseif e.kind=="lamp" then
				local xp=MG.lampXp(e.skill,lv[e.skill])
				grantXp(p,e.skill,xp)
				reply="The Lumen lamp flares: +"..xp.." "..e.skill.." XP (-"..e.cost.." Commendations)."
			else
				m.unlocks[e.id]=true
				m.title=e.id
				reply="Unlocked the "..e.title.." title (-"..e.cost.." Commendations). Wearing it now."
			end
		elseif verb=="mgRoll" then
			if m.rolls<1 then return "You have no Squall Cache rolls. Win a Tempest Haul with "..MG.Haul.MIN_POINTS.."+ points." end
			local n=if item=="all" then math.min(m.rolls,20) else 1
			m.rolls-=n
			reply="Opened "..n.." Squall Cache"..(if n==1 then "" else "s")..": "..openCaches(p,n).."."
		elseif verb=="mgTitle" then
			if item=="none" then m.title=""; reply="Title hidden."
			elseif validId(item) and m.unlocks[item] then m.title=item; reply="Now wearing "..MG.ShopById[item].title.."."
			else return "You do not own that title." end
		end
		p.started=true
		Minigames.publish(player,p)
		return reply
	end
end
-- End Minigames block.
-- Commissions & Logs (Mining & Logs team). Rules and data: Data.CommissionsLogs
-- (shared/GameData.lua, "Commissions & Logs" section).
-- Verbs (item <= 64 chars):
--   commissionClaim "<slot 1-4>"  claim a finished commission (once): skill XP,
--                                 coins and Glimmerdust (milestone boosts apply)
--   commissionClaimAll            claim every finished commission
--   forgeBuy "<perk id>"          buy the next Forgeheart level with Glimmerdust
--   logClaim "<tab>"              claim a completed Collection Log tab (coins + title, once)
--   logTitle "<tab>|Paragon|none" wear an unlocked title (attribute LogTitle)
--   museumDonate "<item id>"      donate one owned copy (consumed): refused when
--                                 already donated, not owned, or when it would take
--                                 the last copy held by gear/bag/upgrades (spares go)
--   logsBoard "<Commissions|Museum|Log>" (world prompt only) greeting text
--   logsSync                      resend the full snapshot.logs (client cache miss)
-- Hooks: Logs.prime before the gather stats (Forgeheart fortune budget),
-- Logs.regrow before Mastery.gather (Steadfast Pick joins the regrowth text),
-- Logs.gather after a harvest (commission progress, gem roll),
-- Logs.event from the kill bridge and Hunter catches, Logs.collect from collect().
-- Log credit: one full retroactive sweep on the first load only (no p.colLog
-- yet); afterwards entries come from collect() (drops, gathering, crafting)
-- plus a narrow sweep of adopted pets and the Treasure Trails clue log.
-- Items that land in p.items without collect() (Auction House, Bazaar, crew
-- withdrawals, refunds) never credit the log.
-- Snapshot: snapshot.logs is the full state (with .rev) when it changed since
-- the last one sent to this player, else {rev, resetIn, compact = true}.
-- Profile: p.commissions = {day, salt, slots = {{id, progress, claimed}}, total,
--   dust, earned, forge = {[perk] = level}}; p.colLog = {counts = {[item] = n},
--   claimed = {[tab] = true}, title = tab | "Paragon" | "", retro = n};
--   p.museum = {donated = {[item] = true}, count, paid}. All sanitised by
--   Logs.migrate (unknown ids dropped, numbers clamped).
-- Perks: p.perkStats["commissions:milestones"], ["forgeheart"], ["museum"].
-- A UTC day change auto-claims finished commissions, then draws a new board.
-- The board only rolls forward: a server clock behind the saved day keeps it.
-- Snapshot key: logs. Player attribute: LogTitle (title text or ""), shown on
-- a small billboard above the character's head (LogTitlePlate).
------------------------------------------------------------------------------
do
	local CL=Data.CommissionsLogs
	local MAX_COUNT=1e9
	if __LogsHarness then __LogsHarness(Logs) end -- headless tests only (nil in Roblox)
	local function whole(v,limit)
		local n=tonumber(v)
		if not n or n~=n or n<0 then return 0 end
		return math.floor(math.min(n,limit or MAX_COUNT))
	end
	local function itemName(id) return Data.Items[id] and Data.Items[id].name or tostring(id) end
	-- Session-only revisions: snapshot.logs is sent in full only when it changed.
	-- Strong tables, emptied when the player leaves (see the end of this block).
	local revOf={} -- [profile] = revision
	local sentRev={} -- [player] = revision last sent in full
	local profileOf={} -- [player] = profile whose revision was sent
	local lastRev=0
	local function bump(p) lastRev+=1; revOf[p]=lastRev end
	Logs.bump=bump
	function Logs.migrate(p)
		local c=type(p.commissions)=="table" and p.commissions or {}
		local out={day=whole(c.day),salt=whole(c.salt,1e6),slots={},total=whole(c.total,CL.MAX_TOTAL),dust=whole(c.dust,CL.MAX_DUST),earned=whole(c.earned,CL.MAX_DUST*10),forge={}}
		if out.salt==0 then out.salt=1+math.floor(roll()*999999) end
		if type(c.slots)=="table" then
			for _,s in ipairs(c.slots) do
				local t=type(s)=="table" and CL.TaskById[s.id]
				if t and #out.slots<CL.SLOTS then table.insert(out.slots,{id=t.id,progress=whole(s.progress,t.amount),claimed=s.claimed==true}) end
			end
		end
		if type(c.forge)=="table" then
			for id,f in pairs(CL.Forge) do
				local lvl=whole(c.forge[id],f.max)
				if lvl>0 then out.forge[id]=lvl end
			end
		end
		p.commissions=out
		local L=CL.log()
		local g=type(p.colLog)=="table" and p.colLog or nil
		local log={counts={},claimed={},title="",retro=0}
		if g then
			if type(g.counts)=="table" then for id,n in pairs(g.counts) do if L.Of[id] and whole(n)>0 then log.counts[id]=whole(n) end end end
			if type(g.claimed)=="table" then for tab,v in pairs(g.claimed) do if v==true and CL.LogTabs[tab] then log.claimed[tab]=true end end end
			if type(g.title)=="string" and (log.claimed[g.title] or (g.title=="Paragon" and CL.milestonePerks(out.total).title)) then log.title=g.title end
			log.retro=whole(g.retro,L.total)
		end
		p.colLog=log
		local m=type(p.museum)=="table" and p.museum or {}
		local museum={donated={},count=0,paid=0}
		if type(m.donated)=="table" then
			for id,v in pairs(m.donated) do if v==true and CL.museumCategory(id) then museum.donated[id]=true; museum.count+=1 end end
		end
		museum.paid=math.min(whole(m.paid,#CL.MuseumMilestones),select(2,CL.museumPerks(museum.count)))
		p.museum=museum
		-- First load of the log only: retroactive credit from what the journal
		-- already holds. Later loads never sweep p.items (bought/borrowed items).
		if not g then log.retro=Logs.sweep(p) else Logs.sweepOngoing(p) end
		Logs.refresh(p)
	end
	-- First-load sweep: raises log counts to what the journal provably obtained
	-- (lifetime collections, held items, worn gear, adopted pets, clue-log
	-- uniques, museum donations). Returns how many entries were newly credited.
	function Logs.sweep(p)
		local L=CL.log()
		local counts=p.colLog.counts
		local owned={}
		for _,pet in ipairs(type(p.pets)=="table" and p.pets or {}) do
			local id=type(pet)=="table" and type(pet.id)=="string" and pet.id.."Pet"
			if id then owned[id]=(owned[id] or 0)+1 end
		end
		for _,id in pairs(type(p.equipment)=="table" and p.equipment or {}) do if type(id)=="string" then owned[id]=math.max(owned[id] or 0,1) end end
		for _,id in ipairs(type(p.accessoryBag)=="table" and p.accessoryBag or {}) do if type(id)=="string" then owned[id]=math.max(owned[id] or 0,1) end end
		local trailUniques=type(p.trails)=="table" and type(p.trails.uniques)=="table" and p.trails.uniques or {}
		local fresh=0
		for id in pairs(L.Of) do
			local n=math.max(whole(p.items and p.items[id]),whole(p.collection and p.collection[id]),owned[id] or 0,whole(trailUniques[id]),if p.museum and p.museum.donated[id] then 1 else 0)
			local had=counts[id] or 0
			if n>had then
				counts[id]=n
				if had==0 then fresh+=1 end
			end
		end
		return fresh
	end
	-- Ongoing sweep (every load and snapshot, cheap): only adopted pets and the
	-- Treasure Trails clue log, which are earned and never traded in. Returns
	-- how many entries were newly credited.
	function Logs.sweepOngoing(p)
		local log=p.colLog
		if not log then return 0 end
		local L=CL.log()
		local counts=log.counts
		local seen={}
		for _,pet in ipairs(type(p.pets)=="table" and p.pets or {}) do
			local id=type(pet)=="table" and type(pet.id)=="string" and pet.id.."Pet"
			if id and L.Of[id] then seen[id]=(seen[id] or 0)+1 end
		end
		local trailUniques=type(p.trails)=="table" and type(p.trails.uniques)=="table" and p.trails.uniques or nil
		if trailUniques then
			for id,n in pairs(trailUniques) do if L.Of[id] then seen[id]=math.max(seen[id] or 0,whole(n)) end end
		end
		local fresh,changed=0,false
		for id,n in pairs(seen) do
			local had=counts[id] or 0
			if n>had then
				counts[id]=n
				changed=true
				if had==0 then fresh+=1 end
			end
		end
		if changed then bump(p) end
		return fresh
	end
	local function board(p) return p.commissions end
	local function context(p) return SlayerTasks.context(p) end
	local function pay(p,t)
		local c=board(p)
		local r=CL.reward(t,c.total)
		grantXp(p,r.skill,r.xp)
		p.coins+=r.coins
		c.dust=math.min(CL.MAX_DUST,c.dust+r.dust)
		c.earned=math.min(CL.MAX_DUST*10,c.earned+r.dust)
		local before=CL.milestonePerks(c.total).reached
		c.total=math.min(CL.MAX_TOTAL,c.total+1)
		local after=CL.milestonePerks(c.total).reached
		if after>before then
			for i=before+1,after do note(p,"Commission milestone: "..CL.Milestones[i].name.."! "..CL.Milestones[i].text) end
		end
		return r
	end
	-- Fortune budget: Forgeheart fills only what Mastery leaves under CL.FORTUNE_BUDGET.
	local function fortuneOf(p) return type(p.perkStats)=="table" and p.perkStats.forgeheart and p.perkStats.forgeheart.miningFortune or 0 end
	function Logs.prime(p)
		if type(p.perkStats)~="table" then p.perkStats={} end
		local c=p.commissions
		if not c then return end
		local mastery=(type(p.mastery)=="table" and Progression.masteryStats(p,os.time()).miningFortune) or 0
		local stats=CL.forgeStats(c.forge,mastery)
		p.perkStats.forgeheart=if next(stats) then stats else nil
	end
	-- True when the board must be drawn: a later UTC day, or an empty board.
	-- A server clock behind the saved day never redraws (forward only).
	local function stale(c,today) return today>c.day or #c.slots==0 end
	-- Full refresh: day roll (forward only), milestone/museum perks, Forgeheart.
	-- Runs on load, on a new day and after verbs, never on every snapshot.
	function Logs.refresh(p)
		local c=board(p)
		local today=CL.dayOf(os.time())
		if stale(c,today) then
			if today>c.day then
				local paid=0
				for _,s in ipairs(c.slots) do
					local t=CL.TaskById[s.id]
					if t and not s.claimed and s.progress>=t.amount then s.claimed=true; pay(p,t); paid+=1 end
				end
				if paid>0 then note(p,"Yesterday's finished commissions were claimed for you ("..paid..").") end
			end
			c.day=math.max(today,c.day)
			c.slots={}
			for _,id in ipairs(CL.draw(c.day,c.salt,context(p))) do table.insert(c.slots,{id=id,progress=0,claimed=false}) end
		end
		if type(p.perkStats)~="table" then p.perkStats={} end
		local perks=CL.milestonePerks(c.total)
		p.perkStats["commissions:milestones"]=if next(perks.stats) then table.clone(perks.stats) else nil
		local stats=CL.museumPerks(p.museum.count)
		p.perkStats.museum=if next(stats) then stats else nil
		Logs.prime(p)
		bump(p)
	end
	-- Cheap per-snapshot upkeep: a day change triggers the full refresh; the
	-- narrow pet/clue sweep and the Forgeheart budget bump the revision only
	-- when they change something.
	function Logs.tick(p)
		local c=p.commissions
		if not c then return end
		if stale(c,CL.dayOf(os.time())) then Logs.refresh(p) end
		Logs.sweepOngoing(p)
		local before=fortuneOf(p)
		Logs.prime(p)
		if fortuneOf(p)~=before then bump(p) end
	end
	-- Commission progress: kind "gather" (resource id), "kill" (monster id), "catch" (Hunter creature id).
	function Logs.event(p,kind,id)
		local c=p.commissions
		if not c or type(id)~="string" then return end
		if CL.dayOf(os.time())>c.day then Logs.refresh(p) end
		for _,s in ipairs(c.slots) do
			local t=CL.TaskById[s.id]
			if t and t.kind==kind and t.target==id and s.progress<t.amount then
				s.progress+=1
				bump(p)
				if s.progress>=t.amount then note(p,"Commission complete: "..t.name.."! Claim it in Journal › Commissions.") end
			end
		end
	end
	-- The only ongoing item credit: collect() (genuine drops, gathering, crafting).
	function Logs.collect(p,item,count)
		local log=p.colLog
		if not log or not CL.log().Of[item] or type(count)~="number" or count<=0 then return end
		local had=log.counts[item] or 0
		log.counts[item]=math.min(MAX_COUNT,had+math.floor(count))
		bump(p)
		if had==0 then note(p,"New Collection Log entry: "..itemName(item).."!") end
	end
	-- Steadfast Pick regrowth, before Mastery.gather so its "quick regrowth"
	-- text reports the combined timer (Mastery + Forgeheart, one cap).
	function Logs.regrow(p,result,resource)
		local c=p.commissions
		if not c or resource.skill~="Mining" then return end
		local skip=CL.forgeSkip(c.forge)
		if skip<=0 then return end
		local base=tonumber(resource.respawn) or 3
		local mastery=Progression.masteryPerks(p,"Mining",os.time()).respawnSkip or 0
		local total=math.max(mastery,math.min(Data.Mastery.PASSIVE_CAPS.respawnSkip,mastery+skip))
		result.regrowth=Progression.regrowthTime(base,total)
		if result.regrowth<base then result.respawnSkip=true end
	end
	-- After a harvest: commission progress and the Gemseeker roll (Mining).
	function Logs.gather(p,item,result,resource)
		Logs.event(p,"gather",item)
		if not p.commissions or resource.skill~="Mining" then return "" end
		local c=p.commissions
		local text=""
		local chance=CL.gemChance(c.forge,c.total)
		if chance>0 and roll()*100<chance then
			local gem=CL.gemFor(resource.index,roll())
			pickup(p,gem,1)
			text="   ·   Gemseeker: +1 "..itemName(gem)
		end
		return text
	end
	function Logs.titleText(p)
		local t=p.colLog and p.colLog.title or ""
		if t=="Paragon" then return CL.milestonePerks(p.commissions.total).title or "" end
		local tab=CL.LogTabs[t]
		return tab and tab.title or ""
	end
	-- Title billboard: one small plate per titled character, sized in studs so
	-- it keeps its gap above the name tag at any distance; destroyed when the
	-- title is removed, rebuilt on respawn.
	local plates={} -- [player] = {head, board, label}
	local hooked={} -- [player] = CharacterAdded connection
	local function plate(player,text)
		local held=plates[player]
		if text=="" and not held then return end
		if text~="" and not hooked[player] and player.CharacterAdded then
			hooked[player]=player.CharacterAdded:Connect(function(character)
				task.spawn(function()
					local head=character:WaitForChild("Head",10)
					if head and player.Parent then plates[player]=nil; Logs.plate(player,player:GetAttribute("LogTitle") or "") end
				end)
			end)
		end
		local character=player.Character
		local head=character and character:FindFirstChild("Head")
		if text=="" or not head then
			if held then held.board:Destroy(); plates[player]=nil end
			return
		end
		if held and held.head==head and held.board.Parent then
			if held.label.Text~=text then held.label.Text=text end
			return
		end
		if held then held.board:Destroy() end
		local gui=Instance.new("BillboardGui")
		gui.Name="LogTitlePlate"
		gui.Size=UDim2.new(5,0,0.55,0)
		gui.StudsOffset=Vector3.new(0,3.3,0)
		gui.MaxDistance=60
		gui.LightInfluence=0
		gui.AlwaysOnTop=false
		local label=Instance.new("TextLabel")
		label.Name="Title"
		label.BackgroundTransparency=1
		label.Size=UDim2.fromScale(1,1)
		label.Font=Enum.Font.GothamBold
		label.TextScaled=true
		label.TextColor3=Color3.fromRGB(243,198,110)
		label.TextStrokeTransparency=0.35
		label.Text=text
		label.Parent=gui
		gui.Adornee=head
		gui.Parent=head
		plates[player]={head=head,board=gui,label=label}
	end
	Logs.plate=plate
	function Logs.applyTitle(player,p)
		local text=Logs.titleText(p)
		if player:GetAttribute("LogTitle")~=text then player:SetAttribute("LogTitle",text) end
		plate(player,text)
	end
	local function tabDone(p,tab)
		local list=CL.log().Tabs[tab]
		if not list or #list==0 then return false end
		for _,id in ipairs(list) do if (p.colLog.counts[id] or 0)<=0 then return false end end
		return true
	end
	Logs.tabDone=tabDone
	-- Donation check without changing anything: nil = allowed, else the refusal.
	-- Equipped, bagged and upgraded ids each hold copies back: a donation is
	-- refused only when it would take one of those held copies (a spare goes).
	function Logs.donateCheck(p,id)
		local cat=CL.museumCategory(id)
		if not cat then return "That item cannot be displayed in the Museum." end
		if p.museum.donated[id] then return itemName(id).." is already on display." end
		local have=p.items[id] or 0
		if have<1 then return "You do not own "..itemName(id).."." end
		local worn,bagged=0,0
		for _,eq in pairs(type(p.equipment)=="table" and p.equipment or {}) do if eq==id then worn+=1 end end
		for _,b in ipairs(type(p.accessoryBag)=="table" and p.accessoryBag or {}) do if b==id then bagged+=1 end end
		local upgraded=Gear.upgraded(p,id)
		if have>math.max(worn+bagged,if upgraded then 1 else 0) then return nil end
		if worn>0 then return "Unequip "..itemName(id).." before donating it (or donate a spare copy)." end
		if bagged>0 then return "Take "..itemName(id).." out of your accessory bag first (or donate a spare copy)." end
		return itemName(id).." carries upgrades; donate a spare copy instead."
	end
	function Logs.action(player,p,verb,item,prompt)
		if verb=="logsSync" then sentRev[player]=nil; return "" end
		Logs.tick(p)
		local c=board(p)
		local reply
		if verb=="logsBoard" then
			if not prompt then return "Visit the board in person." end
			if item=="Museum" then return "The Museum curator welcomes you • "..p.museum.count.." items on display." end
			if item=="Log" then local _,_,found=CL.logScore(p.colLog.counts); return "The Collection Log • "..found.." of "..CL.log().total.." entries." end
			return "The Commission Board • "..#c.slots.." commissions today, resets in "..math.ceil(CL.resetIn(os.time())/3600).."h."
		elseif verb=="commissionClaim" or verb=="commissionClaimAll" then
			local slots={}
			if verb=="commissionClaimAll" then
				for i=1,#c.slots do table.insert(slots,i) end
			else
				local i=tonumber(item)
				if not i or i~=math.floor(i) or not c.slots[i] then return "Unknown commission." end
				slots={i}
			end
			local done,dust,coins=0,0,0
			for _,i in ipairs(slots) do
				local s=c.slots[i]
				local t=CL.TaskById[s.id]
				if t and not s.claimed and s.progress>=t.amount then
					s.claimed=true
					local r=pay(p,t)
					done+=1; dust+=r.dust; coins+=r.coins
				end
			end
			if done==0 then return if verb=="commissionClaimAll" then "No finished commissions to claim." else "That commission is not finished (or already claimed)." end
			reply="Commission"..(if done>1 then "s" else "").." claimed • +"..coins.." coins, +"..dust.." Glimmerdust."
		elseif verb=="forgeBuy" then
			local f=CL.Forge[item]
			if not f then return "Unknown Forgeheart perk." end
			local lvl=c.forge[item] or 0
			local cost=CL.forgeCost(item,lvl,CL.milestonePerks(c.total).forgeDiscount)
			if not cost then return f.name.." is already mastered." end
			if c.dust<cost then return f.name.." "..(lvl+1).." needs "..cost.." Glimmerdust (you have "..c.dust..")." end
			c.dust-=cost
			c.forge[item]=lvl+1
			reply=f.name.." "..(lvl+1).."/"..f.max.." forged • -"..cost.." Glimmerdust."
		elseif verb=="logClaim" then
			local tab=CL.LogTabs[item]
			if not tab then return "Unknown log tab." end
			if p.colLog.claimed[item] then return "That tab's reward is already claimed." end
			if not tabDone(p,item) then return "Complete every "..tab.name.." entry first." end
			p.colLog.claimed[item]=true
			p.coins+=tab.coins
			reply=tab.name.." log complete • +"..tab.coins.." coins and the "..tab.title.." title."
		elseif verb=="logTitle" then
			if item=="none" then p.colLog.title=""
			elseif item=="Paragon" and CL.milestonePerks(c.total).title then p.colLog.title="Paragon"
			elseif CL.LogTabs[item] and p.colLog.claimed[item] then p.colLog.title=item
			else return "Title not unlocked." end
			reply=if p.colLog.title=="" then "Title removed." else "Now titled: "..Logs.titleText(p).."."
		elseif verb=="museumDonate" then
			local refusal=Logs.donateCheck(p,item)
			if refusal then return refusal end
			if not spend(p,{[item]=1}) then return "You do not own "..itemName(item).."." end
			local m=p.museum
			m.donated[item]=true
			m.count+=1
			local coins=0
			local _,reached=CL.museumPerks(m.count)
			for i=m.paid+1,reached do coins+=CL.MuseumMilestones[i].coins end
			m.paid=math.max(m.paid,reached)
			p.coins+=coins
			reply=itemName(item).." donated to the Museum ("..m.count.." on display)"..(if coins>0 then " • milestone! +"..coins.." coins" else "").."."
		else
			return "Unknown action."
		end
		p.started=true
		Logs.refresh(p) -- perks, Forgeheart budget and a new revision after every change
		Logs.applyTitle(player,p)
		return reply
	end
	function Logs.state(player,p)
		if not p.commissions then return nil end
		Logs.tick(p)
		Logs.applyTitle(player,p)
		local c=p.commissions
		local now=os.time()
		if not revOf[p] then bump(p) end
		local rev=revOf[p]
		profileOf[player]=p
		if sentRev[player]==rev then return {rev=rev,resetIn=CL.resetIn(now),compact=true} end
		sentRev[player]=rev
		local slots={}
		for i,s in ipairs(c.slots) do
			local t=CL.TaskById[s.id]
			slots[i]={id=s.id,progress=s.progress,claimed=s.claimed,done=s.progress>=t.amount,reward=CL.reward(t,c.total)}
		end
		local perks=CL.milestonePerks(c.total)
		local costs={}
		for id in pairs(CL.Forge) do costs[id]=CL.forgeCost(id,c.forge[id] or 0,perks.forgeDiscount) end
		local score,max,found=CL.logScore(p.colLog.counts)
		local rank=CL.logRank(score,max)
		local complete={}
		for _,tab in ipairs(CL.log().Order) do complete[tab]=tabDone(p,tab) end
		local _,reached=CL.museumPerks(p.museum.count)
		return {
			rev=rev,
			commissions={day=c.day,resetIn=CL.resetIn(now),slots=slots,total=c.total,dust=c.dust,earned=c.earned,milestone=perks.reached,
				forge=table.clone(c.forge),costs=costs,discount=perks.forgeDiscount,gemChance=CL.gemChance(c.forge,c.total),
				fortune=fortuneOf(p),paragon=perks.title},
			log={counts=table.clone(p.colLog.counts),claimed=table.clone(p.colLog.claimed),complete=complete,title=p.colLog.title,titleText=Logs.titleText(p),score=score,max=max,found=found,rank=rank.name,retro=p.colLog.retro},
			museum={donated=table.clone(p.museum.donated),count=p.museum.count,milestone=reached,stats=table.clone(p.perkStats.museum or {})},
		}
	end
	Players.PlayerRemoving:Connect(function(player)
		if profileOf[player] then revOf[profileOf[player]]=nil end
		if hooked[player] then hooked[player]:Disconnect() end
		sentRev[player],profileOf[player],plates[player],hooked[player]=nil,nil,nil,nil
	end)
end
-- End Commissions & Logs block.
------------------------------------------------------------------------------
-- Exploration & Factions (Exploration & Factions team; self-contained block).
-- Rules and data: Data.Exploration / Data.Factions (shared/GameData.lua,
-- "Exploration & Factions" section); contract docs/DEPTH-CONTRACT.md §24.
-- Verbs (item <= 64 chars):
--   moteCollect                 pick up the nearest unfound Aether Mote within
--                               EX.PICKUP_RADIUS of the character (the client's
--                               item is ignored: no client-trusted ids); region
--                               access and the mote's Agility gate are checked.
--                               Anti-teleport: EX.DWELL_SECONDS inside the
--                               mote's island region since arriving, and the
--                               implied travel speed since the last pickup at
--                               most EX.SPEED_FACTOR x WalkSpeed unless a known
--                               fast travel (FastTravelAt attribute: leaf,
--                               recall, ferry; or a respawn) came in between;
--                               refusals do not consume the pickup cooldown.
--                               Perch motes need the root within
--                               EX.PERCH_VERTICAL studs of the mote's height.
--   moteShrine "<region>"       (world prompt only) claim every pending
--                               milestone step and that region's completion bonus
--   moteHint                    buy a Wayglass bearing: the nearest reachable
--                               unfound mote in the island region you stand in
--   factionPledge "<faction>"   first pledge free; a change costs
--                               FA.SWITCH_COST coins, needs FA.SWITCH_COOLDOWN
--                               since the last pledge and forfeits 25% of the
--                               old faction's reputation
--   factionClaim "<faction>:<slot>|all"   claim finished kill/gather tasks
--   factionDeliver "<faction>:<slot>"     hand in a delivery task's items
--   factionBuy "<shop id>[:<skill>]"      rank/pledge-gated shop (lamps name a skill)
--   factionTitle "<shop id>|none"         wear an owned faction title
--   factionBoard "<faction>"    (world prompt only) greeting text
--   exploreSync                 resend the full snapshot.exploration (client cache miss)
-- Hooks: Logs.event is wrapped (kill/gather credits faction tasks too; a
-- failing Explore.event is caught and warned, never breaking the Logs credit).
-- Explore.refresh runs at the top of snapshot() so a day roll's note joins it.
-- Snapshot: snapshot.exploration is the full state (with .rev) when it changed
-- since the last one sent to this player, else {rev, resetIn, switchIn, compact = true}.
-- Profile: p.motes = {found = {[id] = true}, count, steps, regions = {[region] = true},
--   paid = {[region] = true} (completion coins paid once, ever), hints};
--   p.factions = {pledge, pledgedAt, switches, day, salt, rep, sigils, done,
--   boards = {[faction] = {{id, progress, claimed}}}, unlocks = {[shopId] = true}, title}.
--   Both sanitised by Explore.migrate (unknown ids dropped, numbers clamped).
-- Perks: p.perkStats.motes (EX.perkStats). Snapshot key: exploration.
-- Player attributes: MoteHint (mote id or ""), MoteHintUntil (os.time),
--   FactionPledge (faction id or ""), FactionTitle (title text or "").
------------------------------------------------------------------------------
local Explore={verbs={moteCollect=true,moteShrine=true,moteHint=true,factionPledge=true,factionClaim=true,factionDeliver=true,
	factionBuy=true,factionTitle=true,factionBoard=true,exploreSync=true}}
do
	local EX,FA=Data.Exploration,Data.Factions
	if __ExploreHarness then __ExploreHarness(Explore) end -- headless tests only (nil in Roblox)
	-- Session-only revisions: snapshot.exploration is sent in full only when it
	-- changed (Logs pattern). Strong tables, emptied when the player leaves.
	local revOf={} -- [profile] = revision
	local sentRev={} -- [player] = revision last sent in full
	local keyOf={} -- [profile] = context key (Agility level, region access, live bearing)
	local profileOf={} -- [player] = profile whose revision was sent
	local lastRev=0
	local function bump(p) lastRev+=1; revOf[p]=lastRev end
	Explore.bump=bump
	local function whole(v,limit)
		local n=tonumber(v)
		if not n or n~=n or n<0 then return 0 end
		return math.floor(math.min(n,limit or 1e9))
	end
	-- Island centres from the world anchors (Workspace.Islands, contract §10).
	local isles={} -- [isle name] = {center, radius, region}
	local function isleInfo(name)
		local info=isles[name]
		if info then return info end
		local root=workspace:FindFirstChild("Islands")
		local model=root and root:FindFirstChild(name)
		local center=model and model:GetAttribute("IslandCenter")
		if typeof(center)~="Vector3" then return nil end
		info={center=center,radius=tonumber(model:GetAttribute("IslandRadius")) or 0,region=EX.IsleRegion[name]}
		isles[name]=info
		return info
	end
	function Explore.motePosition(mote)
		local info=isleInfo(mote.isle)
		return info and info.center+Vector3.new(mote.at[1],mote.at[2],mote.at[3]) or nil
	end
	local function rootOf(player)
		local character=player.Character
		local root=character and character:FindFirstChild("HumanoidRootPart")
		return root and root.Position or nil
	end
	-- The island region a position stands in (nearest island within its radius +
	-- `reach` studs: 70 for the Wayglass, EX.TRACK_REACH for the pickup dwell, so
	-- the far arenas and bridge ends still count as their island).
	local function regionAt(pos,reach)
		local best,bestGap=nil,reach or 70
		for name,region in pairs(EX.IsleRegion) do
			local info=isleInfo(name)
			if info then
				local gap=Vector3.new(pos.X-info.center.X,0,pos.Z-info.center.Z).Magnitude-info.radius
				if gap<bestGap then best,bestGap=region,gap end
			end
		end
		return best
	end
	local function agility(p) return level(p.xp.Agility) end
	------------------------------------------------------------------------
	-- Migration.
	------------------------------------------------------------------------
	local function context(p)
		local levels={}
		for _,skill in ipairs(Data.SkillOrder) do levels[skill]=level(p.xp[skill]) end
		local regions={}
		for _,r in ipairs(Data.Regions) do if regionAllowed(p,r.id) then regions[r.id]=true end end
		return {levels=levels,regions=regions}
	end
	local function motePerks(p)
		if type(p.perkStats)~="table" then p.perkStats={} end
		local m=p.motes
		local regions=0
		for _ in pairs(m.regions) do regions+=1 end
		local stats=EX.perkStats(m.steps,regions)
		p.perkStats.motes=if next(stats) then stats else nil
	end
	function Explore.migrate(p)
		local m=type(p.motes)=="table" and p.motes or {}
		local motes={found={},count=0,steps=0,regions={},paid={},hints=whole(m.hints,1e6)}
		if type(m.found)=="table" then
			for id,v in pairs(m.found) do if v==true and EX.MoteById[id] then motes.found[id]=true; motes.count+=1 end end
		end
		-- Steps are never clamped down to the motes found (a content update that
		-- moves or removes motes must not let a milestone pay twice): claimable
		-- is max(0, floor(count / STEP) - steps).
		motes.steps=whole(m.steps,EX.STEPS)
		-- Completion coins are paid once per region, ever (paid survives a region
		-- claim dropped because an update added motes to it). Older saves: every
		-- region they had claimed was paid.
		for _,source in ipairs({m.paid,m.regions}) do
			if type(source)=="table" then
				for region,v in pairs(source) do if v==true and EX.RegionTotal[region] then motes.paid[region]=true end end
			end
		end
		if type(m.regions)=="table" then
			for region,v in pairs(m.regions) do
				if v==true and EX.RegionTotal[region] then
					local all=true
					for _,id in ipairs(EX.MotesByRegion[region]) do if not motes.found[id] then all=false end end
					if all then motes.regions[region]=true end
				end
			end
		end
		p.motes=motes
		motePerks(p)
		local f=type(p.factions)=="table" and p.factions or {}
		local out={pledge="",pledgedAt=whole(f.pledgedAt,4e9),switches=whole(f.switches,1e6),day=whole(f.day),salt=whole(f.salt,1e6),
			rep={},sigils={},done={},boards={},unlocks={},title="",total=whole(f.total,1e9)}
		if type(f.pledge)=="string" and FA.Factions[f.pledge] then out.pledge=f.pledge end
		if out.salt==0 then out.salt=1+math.floor(roll()*999999) end
		for _,id in ipairs(FA.Order) do
			out.rep[id]=whole(type(f.rep)=="table" and f.rep[id],FA.REP_CAP)
			out.sigils[id]=whole(type(f.sigils)=="table" and f.sigils[id],FA.SIGIL_CAP)
			out.done[id]=whole(type(f.done)=="table" and f.done[id],1e9)
			local list={}
			local saved=type(f.boards)=="table" and f.boards[id]
			if type(saved)=="table" then
				for _,s in ipairs(saved) do
					local t=type(s)=="table" and FA.TaskById[s.id]
					if t and t.faction==id and #list<FA.TASKS then table.insert(list,{id=t.id,progress=whole(s.progress,t.amount),claimed=s.claimed==true}) end
				end
			end
			out.boards[id]=list
		end
		if type(f.unlocks)=="table" then
			for id,v in pairs(f.unlocks) do
				local e=v==true and FA.ShopById[id]
				if e and e.kind=="title" then out.unlocks[id]=true end
			end
		end
		if type(f.title)=="string" and out.unlocks[f.title] then out.title=f.title end
		p.factions=out
		Explore.refresh(p)
		bump(p)
	end
	------------------------------------------------------------------------
	-- Faction boards: UTC day roll (forward only), auto-claim on a new day.
	------------------------------------------------------------------------
	local function pay(p,t)
		local f=p.factions
		local r=FA.reward(t,f.pledge)
		if Council.factionRep then r.rep=Council.factionRep(r.rep) end -- §36 council perk: +faction reputation (capped)
		f.rep[t.faction]=math.min(FA.REP_CAP,f.rep[t.faction]+r.rep)
		f.sigils[t.faction]=math.min(FA.SIGIL_CAP,f.sigils[t.faction]+r.sigils)
		f.done[t.faction]+=1
		f.total=math.min(1e9,f.total+1)
		p.coins+=r.coins
		if r.xp>0 and r.skill then grantXp(p,r.skill,r.xp) end
		return r
	end
	-- Any faction's board short of FA.TASKS (new journal, dropped unknown tasks).
	local function short(f)
		for _,id in ipairs(FA.Order) do if #(f.boards[id] or {})<FA.TASKS then return true end end
		return false
	end
	local function stale(f,today) return today>f.day or short(f) end
	function Explore.refresh(p)
		local f=p.factions
		if not f then return end
		local today=FA.dayOf(os.time())
		if not stale(f,today) then return end
		if today<=f.day then
			-- Same day: top up only the short boards, keeping every saved task
			-- (and its progress); a full board is never redrawn mid-day.
			local ctx,changed=context(p),false
			for _,id in ipairs(FA.Order) do
				local list=f.boards[id] or {}
				f.boards[id]=list
				if #list<FA.TASKS then
					local have={}
					for _,s in ipairs(list) do have[s.id]=true end
					for _,tid in ipairs(FA.draw(id,f.day,f.salt,ctx)) do
						if #list<FA.TASKS and not have[tid] then table.insert(list,{id=tid,progress=0,claimed=false}); have[tid]=true; changed=true end
					end
				end
			end
			if changed then bump(p) end
			return
		end
		bump(p)
		if today>f.day then
			local paid=0
			for _,id in ipairs(FA.Order) do
				for _,s in ipairs(f.boards[id]) do
					local t=FA.TaskById[s.id]
					if t and t.kind~="deliver" and not s.claimed and s.progress>=t.amount then s.claimed=true; pay(p,t); paid+=1 end
				end
			end
			if paid>0 then note(p,"Yesterday's finished faction tasks were claimed for you ("..paid..").") end
		end
		f.day=math.max(today,f.day)
		local ctx=context(p)
		for _,id in ipairs(FA.Order) do
			local list={}
			for _,tid in ipairs(FA.draw(id,f.day,f.salt,ctx)) do table.insert(list,{id=tid,progress=0,claimed=false}) end
			f.boards[id]=list
		end
	end
	-- Task progress: kind "kill" (monster id) or "gather" (resource id).
	function Explore.event(p,kind,id)
		local f=p.factions
		if not f or type(id)~="string" or (kind~="kill" and kind~="gather") then return end
		if FA.dayOf(os.time())>f.day then Explore.refresh(p) end
		for _,fid in ipairs(FA.Order) do
			for _,s in ipairs(f.boards[fid]) do
				local t=FA.TaskById[s.id]
				if t and t.kind==kind and t.target==id and s.progress<t.amount then
					s.progress+=1
					bump(p)
					if s.progress>=t.amount then note(p,FA.Factions[fid].short.." task complete: claim it in Journal › Factions.") end
				end
			end
		end
	end
	-- Every Commissions & Logs progress event (kill bridge, harvests) also
	-- feeds the faction boards: one hook, no new call sites. One event advances
	-- every board holding a matching task (no deduplication; FA.taskSeconds
	-- models the shared work). A faction error never breaks the Logs credit.
	local logsEvent=Logs.event
	Logs.event=function(p,kind,id)
		logsEvent(p,kind,id)
		local okEvent,problem=pcall(Explore.event,p,kind,id)
		if not okEvent then warn("Explore.event failed: "..tostring(problem)) end
	end
	local function titleText(p)
		local e=p.factions and p.factions.title~="" and FA.ShopById[p.factions.title]
		return e and e.title or ""
	end
	local function publish(player,p)
		local pledge=p.factions and p.factions.pledge or ""
		if player:GetAttribute("FactionPledge")~=pledge then player:SetAttribute("FactionPledge",pledge) end
		local title=titleText(p)
		if player:GetAttribute("FactionTitle")~=title then player:SetAttribute("FactionTitle",title) end
	end
	------------------------------------------------------------------------
	-- Motes.
	------------------------------------------------------------------------
	local lastPickup={} -- [player] = os.clock() before which the next pickup is refused
	local lastFind={} -- [player] = {pos, t} of the last credited pickup (os.clock)
	local track={} -- [player] = {root, pos, t, region, since, travel, mark}: server position samples
	local function nearestUnfound(p,pos,radius,filter)
		local best,bestDist=nil,radius
		for _,mote in ipairs(EX.Motes) do
			if not p.motes.found[mote.id] and (not filter or filter(mote)) then
				local at=Explore.motePosition(mote)
				if at then
					local d=(at-pos).Magnitude
					if d<=bestDist then best,bestDist=mote,d end
				end
			end
		end
		return best,bestDist
	end
	local function flat(a,b) return Vector3.new(a.X-b.X,0,a.Z-b.Z).Magnitude end
	-- Fastest honest horizontal travel: SPEED_FACTOR x the server's WalkSpeed.
	local function speedLimit(player)
		local character=player.Character
		local humanoid=character and character:FindFirstChildOfClass("Humanoid")
		local walk=humanoid and tonumber(humanoid.WalkSpeed) or EX.BASE_WALK
		return EX.SPEED_FACTOR*math.max(EX.BASE_WALK,walk)
	end
	-- One position sample (slow server tick, and at every pickup). A new
	-- HumanoidRootPart (respawn) or a changed FastTravelAt attribute (set by
	-- the server's own teleports: waystone leaves, recall charms, the ferry,
	-- the teleport spell) records a known fast travel. A jump faster than the
	-- speed limit between samples, or a change of island region, restarts
	-- the dwell clock.
	function Explore.sample(player)
		local character=player.Character
		local root=character and character:FindFirstChild("HumanoidRootPart")
		if not root then track[player]=nil return nil end
		local now=os.clock()
		local pos=root.Position
		local region=regionAt(pos,EX.TRACK_REACH)
		local mark=player:GetAttribute("FastTravelAt")
		local tr=track[player]
		if not tr or tr.root~=root then
			tr={root=root,pos=pos,t=now,region=region,since=now,travel=now,mark=mark}
			track[player]=tr
			return tr
		end
		if mark~=tr.mark then tr.mark=mark; tr.travel=now end
		if flat(pos,tr.pos)>speedLimit(player)*math.max(0,now-tr.t)+EX.SPEED_SLACK then tr.since=now end
		if region~=tr.region then tr.region,tr.since=region,now end
		tr.pos,tr.t=pos,now
		return tr
	end
	function Explore.trackRegion(pos) return regionAt(pos,EX.TRACK_REACH) end
	task.spawn(function()
		while true do
			task.wait(EX.SAMPLE_SECONDS)
			for _,player in ipairs(Players:GetPlayers()) do
				if profiles[player] then pcall(Explore.sample,player) end
			end
		end
	end)
	-- Steps claimed are never clamped down, so a shrunken count claims nothing.
	local function claimable(p) return math.max(0,math.floor(p.motes.count/EX.STEP)-p.motes.steps) end
	local function regionDone(p,region)
		for _,id in ipairs(EX.MotesByRegion[region] or {}) do if not p.motes.found[id] then return false end end
		return (EX.RegionTotal[region] or 0)>0
	end
	local function collectMote(player,p)
		local pos=rootOf(player)
		if not pos then return "Return to your island first." end
		local now=os.clock()
		if now<(lastPickup[player] or 0) then return "One moment…" end
		local tr=Explore.sample(player)
		-- Perch motes need the root at the perch's height (no jumping up to them).
		local mote=nearestUnfound(p,pos,EX.PICKUP_RADIUS,function(mote)
			if mote.agility<=0 then return true end
			local at=Explore.motePosition(mote)
			return at~=nil and math.abs(pos.Y-at.Y)<=EX.PERCH_VERTICAL
		end)
		if not mote then return "No unfound "..EX.MOTE.name.." within reach." end
		-- Anti-teleport (refusals keep the cooldown unspent).
		if not tr or tr.region~=mote.region or now-tr.since<EX.DWELL_SECONDS then
			return "The motes here are still settling around you. Give them a few seconds."
		end
		local last=lastFind[player]
		if last and not (tr.travel>=last.t) and flat(pos,last.pos)>speedLimit(player)*math.max(0,now-last.t)+EX.SPEED_SLACK then
			return "The motes scatter from such a sudden arrival. Travel on foot, by waystone leaf or by recall charm."
		end
		lastPickup[player]=now+EX.PICKUP_COOLDOWN
		if not regionAllowed(p,mote.region) then return regionDenied(mote.region) end
		if not EX.canReach(mote,agility(p)) then return "This mote drifts over an Agility "..mote.agility.." course; train Agility to claim it." end
		local m=p.motes
		lastFind[player]={pos=pos,t=now}
		m.found[mote.id]=true
		m.count+=1
		local text=EX.MOTE.name.." found! ("..m.count.." / "..EX.TOTAL..")"
		if p.motes.count%EX.STEP==0 then text..="   ·   A milestone awaits at any Mote Shrine." end
		if regionDone(p,mote.region) and not m.regions[mote.region] then
			text..="   ·   Every mote of "..((Data.RegionById[mote.region] or {}).name or mote.region).." found: visit its shrine."
		end
		if player:GetAttribute("MoteHint")==mote.id then player:SetAttribute("MoteHint",""); player:SetAttribute("MoteHintUntil",0) end
		return text
	end
	local function shrine(player,p,region)
		if not EX.ShrineIsle[region] then return "Unknown shrine." end
		local m=p.motes
		local parts={}
		local steps=claimable(p)
		if steps>0 then
			local coins=0
			for s=m.steps+1,m.steps+steps do coins+=EX.stepCoins(s) end
			m.steps+=steps
			p.coins+=coins
			table.insert(parts,steps.." milestone"..(if steps==1 then "" else "s").." claimed (+"..coins.." coins)")
		end
		if regionDone(p,region) and not m.regions[region] then
			m.regions[region]=true
			local name=(Data.RegionById[region] or {}).name or region
			if m.paid[region] then
				-- Re-completed after a content update: the Health returns, the coins were paid once already.
				table.insert(parts,name.." complete again! +"..EX.REGION_HEALTH.." Health")
			else
				m.paid[region]=true
				local coins=EX.regionCoins(region)
				p.coins+=coins
				table.insert(parts,name.." complete! +"..coins.." coins, +"..EX.REGION_HEALTH.." Health")
			end
		end
		motePerks(p)
		if #parts==0 then
			local here=0
			for _,id in ipairs(EX.MotesByRegion[region]) do if m.found[id] then here+=1 end end
			return "The Mote Shrine hums • "..m.count.." / "..EX.TOTAL.." found ("..here.." / "..EX.RegionTotal[region].." here). Next milestone at "..((m.steps+1)*EX.STEP).."."
		end
		p.started=true
		return table.concat(parts,"   ·   ").."."
	end
	local function hint(player,p)
		local pos=rootOf(player)
		if not pos then return "Return to your island first." end
		local region=regionAt(pos)
		if not region then return "Stand on an island to take a Wayglass bearing." end
		local lvl=agility(p)
		local mote,dist=nearestUnfound(p,pos,1e6,function(mote) return mote.region==region and EX.canReach(mote,lvl) end)
		if not mote then
			local gated=nearestUnfound(p,pos,1e6,function(mote) return mote.region==region end)
			if gated then return "The motes left here drift over Agility "..gated.agility.." courses." end
			return "Every mote of "..((Data.RegionById[region] or {}).name or region).." is already found."
		end
		local cost=EX.hintCost(p.motes.count)
		if p.coins<cost then return "A Wayglass bearing costs "..cost.." coins." end
		p.coins-=cost
		p.motes.hints=math.min(1e6,p.motes.hints+1)
		player:SetAttribute("MoteHint",mote.id)
		player:SetAttribute("MoteHintUntil",os.time()+EX.HINT_SECONDS)
		return "The Wayglass points "..math.floor(dist).." studs away: "..mote.hint..". (-"..cost.." coins)"
	end
	------------------------------------------------------------------------
	-- Faction verbs.
	------------------------------------------------------------------------
	local function slotOf(f,item)
		local fid,slot=string.match(tostring(item),"^(%a+):(%d+)$")
		local board=fid and f.boards[fid]
		local i=tonumber(slot)
		if not board or not i or not board[i] then return nil end
		return fid,i,board[i],FA.TaskById[board[i].id]
	end
	local function factionAction(player,p,verb,item,prompt)
		Explore.refresh(p)
		local f=p.factions
		if verb=="factionBoard" then
			if not prompt then return "Visit the faction's standard in person." end
			local def=FA.Factions[item]
			if not def then return "Unknown faction." end
			local _,rank=FA.rankOf(f.rep[item])
			return def.name.." • \""..def.motto.."\" • "..rank.name.." ("..f.rep[item].." reputation)."
		elseif verb=="factionPledge" then
			local def=FA.Factions[item]
			if not def then return "Unknown faction." end
			if f.pledge==item then return "You are already pledged to the "..def.name.."." end
			local now=os.time()
			if f.pledge~="" then
				local wait=f.pledgedAt+FA.SWITCH_COOLDOWN-now
				if wait>0 then return "Your pledge to the "..FA.Factions[f.pledge].name.." holds for another "..math.ceil(wait/3600).."h." end
				if p.coins<FA.SWITCH_COST then return "Changing a pledge costs "..FA.SWITCH_COST.." coins." end
				p.coins-=FA.SWITCH_COST
				local old=f.pledge
				local lost=math.floor(f.rep[old]*FA.SWITCH_FORFEIT)
				f.rep[old]-=lost
				f.switches+=1
				f.pledge,f.pledgedAt=item,now
				publish(player,p)
				p.started=true
				return "You renounce the "..FA.Factions[old].name.." (-"..lost.." reputation, -"..FA.SWITCH_COST.." coins) and pledge to the "..def.name.."."
			end
			f.pledge,f.pledgedAt=item,now
			publish(player,p)
			p.started=true
			return "You pledge to the "..def.name..". Its rival, the "..FA.Factions[def.rival].name..", will trust you less."
		elseif verb=="factionClaim" then
			local list={}
			if item=="all" then
				for _,fid in ipairs(FA.Order) do for i=1,#f.boards[fid] do table.insert(list,fid..":"..i) end end
			else
				if not slotOf(f,item) then return "Unknown faction task." end
				list={item}
			end
			local done,rep,coins=0,0,0
			for _,key in ipairs(list) do
				local _,_,s,t=slotOf(f,key)
				if t and t.kind~="deliver" and not s.claimed and s.progress>=t.amount then
					s.claimed=true
					local r=pay(p,t)
					done+=1; rep+=r.rep; coins+=r.coins
				end
			end
			if done==0 then return if item=="all" then "No finished faction tasks to claim." else "That task is not finished (or already claimed)." end
			p.started=true
			return "Faction task"..(if done>1 then "s" else "").." claimed • +"..rep.." reputation, +"..coins.." coins."
		elseif verb=="factionDeliver" then
			local fid,_,s,t=slotOf(f,item)
			if not t then return "Unknown faction task." end
			if t.kind~="deliver" then return "That task is not a delivery." end
			if s.claimed then return "Already delivered today." end
			local name=Data.Items[t.target] and Data.Items[t.target].name or t.target
			if not spend(p,{[t.target]=t.amount}) then return "Deliver "..t.amount.." "..name.." (you have "..(p.items[t.target] or 0)..")." end
			s.progress=t.amount
			s.claimed=true
			local r=pay(p,t)
			p.started=true
			return "Delivered "..t.amount.." "..name.." to the "..FA.Factions[fid].name.." • +"..r.rep.." reputation, +"..r.sigils.." sigils, +"..r.coins.." coins."
		elseif verb=="factionBuy" then
			local id,skill=string.match(tostring(item),"^(%w+):?(%a*)$")
			local e,why=FA.canBuy(id or "",f,p.coins,skill,nil)
			if not e then return why end
			local def=FA.Factions[e.faction]
			if e.kind=="crest" then
				-- Upgrade: needs a spare charm (not bagged, reforged or enchanted).
				local charm=e.consumes
				local held=p.items[charm] or 0
				local bagged=table.find(p.accessoryBag or {},charm)~=nil
				-- Same last-copy rule as a Museum donation: reforges, stars, books, enchants.
				local upgraded=Gear.upgraded(p,charm)
				if held<1 then return "The "..Data.Items[e.item].name.." is forged from a "..Data.Items[charm].name.."." end
				if held<2 and (bagged or upgraded) then return "Take your "..Data.Items[charm].name.." out of the accessory bag (and off the anvil) first." end
			end
			f.sigils[e.faction]-=e.sigils
			p.coins-=e.coins or 0
			p.started=true
			if e.kind=="title" then
				f.unlocks[e.id]=true
				f.title=e.id
				publish(player,p)
				return "Earned the "..e.title.." title of the "..def.name..". Wearing it now."
			elseif e.kind=="lamp" then
				local xp=FA.lampXp(skill,level(p.xp[skill]))
				grantXp(p,skill,xp)
				return "The "..def.short.." lamp flares: +"..xp.." "..skill.." XP (-"..e.sigils.." sigils)."
			elseif e.kind=="crest" then
				spend(p,{[e.consumes]=1})
				collect(p,e.item,1)
				return "Your "..Data.Items[e.consumes].name.." is reforged into the "..Data.Items[e.item].name.."!"
			end
			collect(p,e.item,1)
			return "Bought the "..Data.Items[e.item].name.." (-"..e.sigils.." sigils, -"..(e.coins or 0).." coins)."
		elseif verb=="factionTitle" then
			if item=="none" then f.title=""
			elseif type(item)=="string" and f.unlocks[item] then f.title=item
			else return "You do not hold that title." end
			publish(player,p)
			return if f.title=="" then "Faction title hidden." else "Now titled: "..titleText(p).."."
		end
		return "Unknown action."
	end
	function Explore.action(player,p,verb,item,prompt)
		if not p.motes or not p.factions then Explore.migrate(p) end
		local reply
		if verb=="moteCollect" then reply=collectMote(player,p)
		elseif verb=="moteShrine" then
			if not prompt then return "Visit a Mote Shrine in person." end
			reply=shrine(player,p,item)
		elseif verb=="moteHint" then reply=hint(player,p)
		elseif verb=="exploreSync" then sentRev[player]=nil; return ""
		else reply=factionAction(player,p,verb,item,prompt) end
		bump(p) -- any verb may change the state: the next snapshot carries it in full
		return reply
	end
	-- What the full state reads from outside p.motes / p.factions: a change
	-- (Agility level, region access, a bearing set or faded) bumps the revision.
	local function contextKey(player,p)
		local parts={tostring(agility(p))}
		for _,region in ipairs(EX.RegionOrder) do table.insert(parts,if regionAllowed(p,region) then "1" else "0") end
		local hintId=player:GetAttribute("MoteHint")
		local hintUntil=tonumber(player:GetAttribute("MoteHintUntil")) or 0
		table.insert(parts,if type(hintId)=="string" and hintId~="" and hintUntil>os.time() then hintId else "")
		return table.concat(parts,":")
	end
	function Explore.state(player,p)
		if not p.motes or not p.factions then return nil end
		publish(player,p)
		local f=p.factions
		local now=os.time()
		local switchIn=if f.pledge~="" then math.max(0,f.pledgedAt+FA.SWITCH_COOLDOWN-now) else 0
		local key=contextKey(player,p)
		if keyOf[p]~=key then keyOf[p]=key; bump(p) end
		if not revOf[p] then bump(p) end
		local rev=revOf[p]
		profileOf[player]=p
		if sentRev[player]==rev then return {rev=rev,resetIn=FA.resetIn(now),switchIn=switchIn,compact=true} end
		sentRev[player]=rev
		local m=p.motes
		local bits=table.create(EX.TOTAL,"0")
		for i,mote in ipairs(EX.Motes) do if m.found[mote.id] then bits[i]="1" end end
		local regions={}
		for _,region in ipairs(EX.RegionOrder) do
			local here=0
			for _,id in ipairs(EX.MotesByRegion[region]) do if m.found[id] then here+=1 end end
			regions[region]={found=here,total=EX.RegionTotal[region],claimed=m.regions[region]==true,allowed=regionAllowed(p,region)}
		end
		local factions={}
		for _,id in ipairs(FA.Order) do
			local index,rank,nextRank=FA.rankOf(f.rep[id])
			local board={}
			-- Derivable fields stay on the client: done = progress >= amount,
			-- reward = FA.reward(task, pledge), items held from snapshot.items.
			for i,s in ipairs(f.boards[id]) do board[i]={id=s.id,progress=s.progress,claimed=s.claimed} end
			factions[id]={rep=f.rep[id],sigils=f.sigils[id],done=f.done[id],rank=index,rankName=rank.name,nextAt=nextRank and nextRank.at or nil,mult=FA.mult(id,f.pledge),board=board}
		end
		local unlocks={}
		for id in pairs(f.unlocks) do table.insert(unlocks,id) end
		table.sort(unlocks)
		local hintId=player:GetAttribute("MoteHint")
		local hintUntil=player:GetAttribute("MoteHintUntil") or 0
		return {
			rev=rev,
			motes={found=table.concat(bits),count=m.count,total=EX.TOTAL,steps=m.steps,claimable=claimable(p),regions=regions,hintCost=EX.hintCost(m.count),
				hint=if type(hintId)=="string" and hintId~="" and hintUntil>now then hintId else nil,hintUntil=hintUntil,stats=table.clone(p.perkStats and p.perkStats.motes or {}),agility=agility(p)},
			factions={pledge=f.pledge,pledgedAt=f.pledgedAt,switchIn=switchIn,
				resetIn=FA.resetIn(now),day=f.day,list=factions,unlocks=unlocks,title=f.title,titleText=titleText(p),total=f.total},
		}
	end
	Players.PlayerRemoving:Connect(function(player)
		if profileOf[player] then revOf[profileOf[player]]=nil; keyOf[profileOf[player]]=nil end
		lastPickup[player],lastFind[player],track[player],sentRev[player],profileOf[player]=nil,nil,nil,nil,nil
	end)
end
-- End Exploration & Factions block.
-- Held items & swings (docs/DEPTH-CONTRACT.md §26): p.held ("<itemId>" | "none" |
-- nil = the equipped weapon) and p.hotbar ({s3..s9 = itemId}) are published as the
-- HeldItem / Hotbar player attributes; held.server.lua builds the visible model.
-- `hold "<id>"` is an explicit choice; `hold "~<id>"` and every gather are
-- temporary auto switches that return to the explicit choice after
-- Data.Held.AUTO_RETURN idle seconds. A temporary switch lives only in
-- Held.auto[player].id (published with HeldAuto=true), never in p.held, so no
-- save can ever store it. Both verbs skip the action cooldown (a hotbar
-- key must never block the gather it precedes) and spend their own token bucket.
local Held={verbs={hold=true,hotbarSet=true},buckets={},auto={}}
do
	local HD=Data.Held
	local meets=Progression.meetsRequirements
	function Held.apply(player,p)
		local a=Held.auto[player]
		local id,temporary=HD.resolve(p,meets,a and a.id)
		id=id or ""
		if player:GetAttribute("HeldItem")~=id then player:SetAttribute("HeldItem",id) end
		local auto=temporary==true
		if (player:GetAttribute("HeldAuto")==true)~=auto then player:SetAttribute("HeldAuto",auto) end
		local bar=HD.hotbarString(p)
		if player:GetAttribute("Hotbar")~=bar then player:SetAttribute("Hotbar",bar) end
		return id
	end
	-- temporary: hold id until the return timer runs out; p.held stays the explicit choice.
	function Held.set(player,p,id,temporary)
		if temporary then
			local a=Held.auto[player]
			if not a then a={}; Held.auto[player]=a end
			a.id=id
			a.untilAt=os.clock()+HD.AUTO_RETURN
		else
			Held.auto[player]=nil
			p.held=id
		end
		return Held.apply(player,p)
	end
	-- A gather auto-holds the best owned tool for the skill (pickaxe, hatchet, rod, hoe).
	function Held.gather(player,p,skill)
		local class=HD.SKILL_CLASS[skill]
		if not class then return end
		local current=HD.classOf(Data.Items[player:GetAttribute("HeldItem") or ""])
		local a=Held.auto[player]
		if current==class then
			if a then a.untilAt=os.clock()+HD.AUTO_RETURN end
			return
		end
		local id=Progression.bestTool(p,skill)
		if id then Held.set(player,p,id,true) end
	end
	function Held.tick(now)
		for player,a in pairs(Held.auto) do
			if now>=a.untilAt then
				Held.auto[player]=nil
				local p=profiles[player]
				if p and player.Parent then Held.apply(player,p) end
			end
		end
	end
	-- Returns message, ok (ok feeds the compact reply's status field).
	function Held.action(player,p,verb,item)
		local bucket=Held.buckets[player]
		if not bucket then bucket={}; Held.buckets[player]=bucket end
		if not HD.take(bucket,os.clock()) then return "One moment…",false end
		if verb=="hold" then
			local ok,id,temporary=HD.validate(p,item,meets)
			if not ok then return id,false end
			local shown=Held.set(player,p,id,temporary)
			if shown=="" then return "Hands empty.",true end
			return "Holding "..(Data.Items[shown] and Data.Items[shown].name or shown)..".",true
		end
		local slot,id=HD.parseSlot(item)
		if not slot then return "Choose hotbar slot 3-9.",false end
		p.hotbar=type(p.hotbar)=="table" and p.hotbar or {}
		if id=="" then
			p.hotbar["s"..slot]=nil
			Held.apply(player,p)
			return "Hotbar slot "..slot.." cleared.",true
		end
		if not HD.assignable(p,id) then return (if Data.Items[id] then "You do not own "..Data.Items[id].name.."." else "Choose an item for the hotbar."),false end
		p.hotbar["s"..slot]=id
		Held.apply(player,p)
		return Data.Items[id].name.." set to hotbar slot "..slot..".",true
	end
	function Held.forget(player)
		-- p.held is always the explicit choice: dropping the timer is all a leave needs.
		Held.auto[player]=nil
		Held.buckets[player]=nil
		if player.Parent and player:GetAttribute("HeldAuto")==true then player:SetAttribute("HeldAuto",false) end
	end
end
local function applyStats(player,p,spawned,power)
	Held.apply(player,p)
	local stats=Progression.computeStats(p,os.time(),power) -- power: Magical Power already computed by snapshot (else recomputed)
	player:SetAttribute("SkyreachUnlocked",(p.questCompleted or 0)>=6)
	for _,region in ipairs(Data.Regions) do player:SetAttribute(region.id.."Unlocked",regionAllowed(p,region.id)) end
	local fleet=Workers.fleet(p)
	player:SetAttribute("WorkerSlots",Workers.slots(p)) -- Workers depth: unlocked slots (world stations)
	for slot=1,Data.Workers.MAX_SLOTS do
		local worker=fleet[slot]
		player:SetAttribute("Worker"..slot.."Tier",if worker then worker.tier else 0)
		player:SetAttribute("Worker"..slot.."Resource",if worker then worker.resource else "Ore")
	end
	local health=stats.health
	player:SetAttribute("CompanionBond",p.companionBond or 0)
	player:SetAttribute("ActivePet",Pets.attribute(p)) -- Pets depth: followers (pets.client.lua)
	player:SetAttribute("CombatLevel",level(p.xp.Combat))
	local quest=p.slayerQuest
	player:SetAttribute("SlayerBossReady",if quest and quest.bossReady then quest.line..":"..quest.tier else "")
	Journal.apply(player,p)
	if Mastery.apply then Mastery.apply(player,p) end
	if Garden.apply then Garden.apply(player,p) end -- Verdant Garden world attributes
	local humanoid=player.Character and player.Character:FindFirstChildOfClass("Humanoid")
	if humanoid and humanoid.MaxHealth~=health then
		local oldMax,current=humanoid.MaxHealth,humanoid.Health
		humanoid.MaxHealth=health
		if current>0 then
			-- A fresh character receives its full sheet; later stat changes (gear,
			-- accessories, pets, buffs) keep the health fraction so toggling never heals.
			humanoid.Health=if spawned then math.min(health,current+math.max(0,health-oldMax))
				else math.clamp(current/math.max(oldMax,1)*health,0,health)
		end
	end
	local walk=Progression.walkSpeed(stats.speed)
	if Duel.walkSpeed then walk=Duel.walkSpeed(player) or walk end -- §58 QC M6: a normalized duel walks at the template's speed
	if Prayer.stunned(player) then walk=0 end -- Thieving: caught and stunned
	if humanoid and humanoid.WalkSpeed~=walk then humanoid.WalkSpeed=walk end
	-- Legacy small-number defense (0-7) used by the Warden and the Observatory.
	local armorDefense=if (p.items.Skyplate or 0)>0 then 2 else 0
	local defense=math.min(5,math.floor((level(p.xp.Mining)-1)/3))+armorDefense
	player:SetAttribute("SkillDefense",defense)
	local enchantDamage=(p.enchantRank or 0)*3
	player:SetAttribute("EnchantDamage",enchantDamage)
	return {maxHealth=health,defense=defense,armorDefense=armorDefense,enchantDamage=enchantDamage},stats
end
local quests={
	{title="First sparks",detail="Gather 3 Ore. Reward 10 coins.",ready=function(p) return (p.collection.Ore or 0)>=3 end,coins=10},
	{title="Tools of the trade",detail="Craft a Pickaxe. Reward 20 Smithing XP.",ready=function(p) return (p.items.Pickaxe or 0)>0 or (p.items.ReinforcedPickaxe or 0)>0 end,xp=20},
	{title="A helping hand",detail="Build your worker. Reward 15 coins.",ready=function(p) return p.worker end,coins=15},
	{title="Stand against the Warden",detail="Defeat a Warden. Reward 2 Tonics.",ready=function(p) return p.kills>0 end,tonics=2},
	{title="Beyond the storm",detail="Clear the Observatory expedition. Reward 30 coins.",ready=function(p) return (p.collection.Stormglass or 0)>0 end,coins=30},
	{title="Skyreach charter",detail="Reach Mining 3 and refine 3 Alloy Ingots. Claim to unlock Skyreach Heights and earn 25 coins.",ready=function(p) return level(p.xp.Mining)>=3 and (p.collection.AlloyIngot or 0)>=3 end,coins=25},
	{title="Chart the heights",detail="Take the Brassfall Quarry transit to Skyreach Heights and survey its cartographer beacon. Reward 50 Smithing XP.",ready=function(p) return p.skyreachVisited==true end,xp=50},
	{title="Armored wayfarer",detail="Craft a Reinforced Pickaxe and Skyplate. Reward 75 coins.",ready=function(p) return (p.items.ReinforcedPickaxe or 0)>0 and (p.items.Skyplate or 0)>0 end,coins=75},
}
local function regionState(p)
	return {{id="Skyreach",name="Skyreach Heights",unlocked=(p.questCompleted or 0)>=6,visited=p.skyreachVisited==true,
		requirement="Claim the Skyreach charter: Mining 3 and 3 lifetime Alloy Ingots.",benefit="Rich Aetherite seams yield one extra mineral per harvest."}}
end
local function questState(p)
	local stage=(p.questCompleted or 0)+1
	local quest=quests[stage]
	if not quest then return {title="Guild contracts complete",detail="Your next goal is the Stormblade.",ready=false,stage=#quests,total=#quests,complete=true} end
	return {title=quest.title,detail=quest.detail,ready=quest.ready(p),stage=stage,total=#quests}
end
local huntTiers={{target=2,coins=20,xp=30},{target=4,coins=45,xp=60},{target=6,coins=80,xp=100}}
local function slayerState(p)
	local tier=math.min(3,(p.huntsCompleted or 0)+1)
	local config=huntTiers[tier]
	local progress=math.min(config.target,p.huntProgress or 0)
	return {tier=tier,active=p.huntActive==true,progress=progress,target=config.target,
		ready=p.huntActive==true and progress>=config.target,completed=p.huntsCompleted or 0,coins=config.coins,xp=config.xp}
end
-- snapshot.depth, exactly as docs/DEPTH-CONTRACT.md §3.
local function depthState(p,stats)
	local now=os.time()
	local skills={}
	for _,skill in ipairs(Data.SkillOrder) do
		local xp=p.xp[skill] or 0
		local progress=Progression.progress(xp)
		skills[skill]={level=progress.level,xp=xp,floor=progress.floor,ceiling=progress.ceiling,fraction=progress.fraction,maxed=progress.maxed}
	end
	local total,average=Progression.totals(p)
	local equipment={}
	for slot,id in pairs(p.equipment) do equipment[slot]=id end
	local tools={}
	for skill in pairs(Data.ToolKind) do tools[skill]=(Progression.bestTool(p,skill)) end
	local pets={}
	for index,pet in ipairs(p.pets) do table.insert(pets,Pets.row(p,pet,index,now)) end -- Pets depth rows
	local buffs={}
	for id,buff in pairs(p.buffs) do
		if buff.expires and buff.expires>now then buffs[id]={remaining=buff.expires-now,stats=buff.stats} end
	end
	local collections={}
	for _,id in ipairs(Data.CollectionItems) do
		local tier=Progression.collectionTier(p,id)
		collections[id]={count=p.collection[id] or 0,tier=tier,nextAt=Progression.collectionThreshold(id,tier+1)}
	end
	local lines={}
	for _,line in ipairs(Data.SlayerOrder) do
		local xp=p.slayerXp[line] or 0
		local lvl=Progression.slayerLevel(xp)
		lines[line]={xp=xp,level=lvl,nextAt=Data.SlayerLevels[lvl+1]}
	end
	local regions={}
	for _,def in ipairs(Data.Regions) do
		table.insert(regions,{id=def.id,name=def.name,unlocked=regionAllowed(p,def.id),requirement=regionRequirement(def)})
	end
	return {skills=skills,totalLevel=total,skillAverage=average,stats=stats,equipment=equipment,tools=tools,
		accessoryBag=table.clone(p.accessoryBag),activeAccessories=Progression.activeAccessories(p),accessorySlots=Progression.accessorySlots(p),
		pets=pets,petDepth=Pets.view(p,now),buffs=buffs,collections=collections,bestiary=p.bestiary,slayer={lines=lines,quest=p.slayerQuest},enchants=p.enchants,regions=regions,
		gear=Gear.view(p), -- Gear depth: {reforges, stars, books} (Data.Gear helpers read it)
		combat=Progression.combatLoadout(p), -- Combat styles: {style,weapon,ammo,ammoCount,supplies,levels,autocast}
		mastery=Mastery.state and Mastery.state(p)} -- Skill Mastery: points, trees, capstones, milestones, mantles
end
-- Satchel (UI overhaul, docs/DEPTH-CONTRACT.md §29): p.satchel is the player's
-- item order for the satchel panel (a list of item ids, <= Satchel.MAX). It is
-- display order only: counts stay in p.items. Unknown or unowned ids are
-- dropped whenever it is read; owned ids missing from it follow in snapshot order.
local Satchel={MAX=400,sorts={rarity=true,name=true,kind=true,value=true}}
function Satchel.rank(def) local r=Data.Rarity[def.rarity] return r and r.rank or 1 end
function Satchel.clean(p)
	local list,seen={},{}
	for _,id in ipairs(type(p.satchel)=="table" and p.satchel or {}) do
		if type(id)=="string" and not seen[id] and Data.Items[id] and (p.items[id] or 0)>0 and #list<Satchel.MAX then seen[id]=true; table.insert(list,id) end
	end
	-- Owned ids not yet placed keep a stable spot at the end (rarity, then name).
	local rest={}
	for id,n in pairs(p.items) do if not seen[id] and Data.Items[id] and (n or 0)>0 then table.insert(rest,id) end end
	table.sort(rest,function(a,b)
		local ra,rb=Satchel.rank(Data.Items[a]),Satchel.rank(Data.Items[b])
		if ra~=rb then return ra>rb end
		return Data.Items[a].name<Data.Items[b].name
	end)
	for _,id in ipairs(rest) do if #list<Satchel.MAX then table.insert(list,id) end end
	p.satchel=list
	return list
end
-- satchelMove "<itemId>:<index>": move an owned item to a 1-based slot.
function Satchel.move(p,item)
	local id,raw
	if type(item)=="string" then id,raw=string.match(item,"^(%w+):(%d+)$") end
	local index=raw and #raw<=4 and tonumber(raw) -- up to 4 digits; clamped below
	if not id or not index or index<1 or not Data.Items[id] then return "Choose an item and a satchel slot." end
	if (p.items[id] or 0)<1 then return "You do not have that item." end
	local list=Satchel.clean(p)
	local from=table.find(list,id)
	-- An owned id past Satchel.MAX (more than 400 distinct items) is not in the
	-- stored list yet: insert it, then trim the tail so the saved list stays bounded
	-- (trimmed ids are still owned and follow at the end on the next read). The
	-- target is clamped to MAX first, so the moved id itself is never the one trimmed.
	if from then table.remove(list,from) end
	table.insert(list,math.clamp(index,1,math.min(#list+1,Satchel.MAX)),id)
	while #list>Satchel.MAX do table.remove(list) end
	if index>Satchel.MAX then return "Your satchel order keeps "..Satchel.MAX.." slots: moved to slot "..table.find(list,id).."." end
	return ""
end
-- satchelSort "<rarity|name|kind|value>": reorders the whole satchel.
function Satchel.sort(p,item)
	if not Satchel.sorts[item] then return "Sort by rarity, name, kind or value." end
	local kindRank={weapon=1,armor=2,tool=3,accessory=4,consumable=5,pet=6,resource=7,material=8}
	local list=Satchel.clean(p)
	table.sort(list,function(a,b)
		local da,db=Data.Items[a],Data.Items[b]
		local ra,rb=Satchel.rank(da),Satchel.rank(db)
		if item=="name" then return da.name<db.name end
		if item=="value" and (da.value or 0)~=(db.value or 0) then return (da.value or 0)>(db.value or 0) end
		if item=="kind" and (kindRank[da.kind] or 9)~=(kindRank[db.kind] or 9) then return (kindRank[da.kind] or 9)<(kindRank[db.kind] or 9) end
		if ra~=rb then return ra>rb end
		return da.name<db.name
	end)
	p.satchelSort=item -- the last applied mode (the satchel's sort label); read back through Satchel.sortMode
	return "Satchel sorted by "..item.."."
end
-- The saved sort mode, whitelisted on read (nil when unset or unknown).
function Satchel.sortMode(p) return if Satchel.sorts[p.satchelSort] then p.satchelSort else nil end
local function snapshot(player,message)
	local p=profiles[player]
	if not p then return {loading=true,message="Opening your journal…"} end
	-- Exploration & Factions: roll the faction day first, so its auto-claim note
	-- and the paid rewards land in this same snapshot (notes, applyStats below).
	if p.factions then Explore.refresh(p) end
	Held.tick(os.clock()) -- Held items: settle any due auto-return before HeldItem is published
	local power=Progression.magicalPower(p) -- computed once per snapshot (§31 resonance + the stat sheet)
	if QoL.refresh then QoL.refresh(player,p) end -- §41: lectern day roll / timed-out trials, vault interest (notes before the message)
	if Surges.refresh then Surges.refresh(player,p) end -- §63: pay an ended surge entry, surge toasts (before §31 flushes announcements)
	if Contests.refresh then Contests.refresh(player,p) end -- §39: close / pay contest entries, contest toasts (before §31 flushes announcements)
	if Council.refresh then Council.refresh(player,p) end -- §36: re-queue an unacknowledged ballot, phase toasts, p.perkStats.council (before §31 flushes announcements)
	if Story.refresh then Story.refresh(player,p) end -- §53: encounter step, counting steps settle (before the §33 pin reads the story)
	if Systems.refresh then Systems.refresh(player,p) end -- §33: goal completions, pinned objective (before §31 flushes announcements)
	if Features.refresh then Features.refresh(player,p,power) end -- §31: renown, onboarding, resonance (before notes and stats)
	if Tutorial.refresh then Tutorial.refresh(player,p) end -- §43: the current coach card from this snapshot's Path / quest progress
	local levels={}
	local provisions={}
	for item,config in pairs(consumables) do
		provisions[item]={healing=config.healing,recovery=config.recovery,action=config.action,
			readyIn=if item=="ExpeditionRation" then math.max(0,(p.rationReadyAt or 0)-os.time()) else 0}
	end
	for skill,xp in pairs(p.xp) do levels[skill]=level(xp) end
	if notes[p] then
		local extra=table.concat(notes[p],"   ·   ")
		notes[p]=nil
		message=if message and message~="" then message.."   ·   "..extra else extra
	end
	local legacyStats,stats=applyStats(player,p,nil,power)
	return {seq=HudFeed.stamp(player),pickups=HudFeed.take(p), -- §34: message dedupe + pickup feed
		satchel=Satchel.clean(p),satchelSort=Satchel.sortMode(p), -- §29 satchel order and its last sort mode
		xp=p.xp,items=p.items,consumables=provisions,collection=p.collection,coins=p.coins,bank=p.bank,bankRevision=p.bankRevision or 0,worker=p.worker,
		ironman=p.ironman,levels=levels,enchantRank=p.enchantRank or 0,workerResource=p.workerResource or "Ore",workerReady=Workers.ready(p),workers=Workers.state(p),workerInfo=Workers.info(p),message=message or "",kills=p.kills,
		companionBond=p.companionBond or 0,market=marketViews[player],economy=Econ.view and Econ.view(player,p),recipes=recipeState(p),regions=regionState(p),stats=legacyStats,quest=questState(p),slayer=slayerState(p),started=p.started,decorations=p.decorations,preview=preview[player]==true,
		depth=depthState(p,stats),journal=Journal.state(p),agilityHunter=Skills.state(player,p), -- Agility & Hunter page state
		events={claims=p.eventClaims or {},vendorUntil=player:GetAttribute("EventVendorUntil") or 0,serverTime=os.time()}, -- Events hook: Calendar page state
		dungeonClasses=Classes.state and Classes.state(p), -- Dungeon classes: Hunt > Dungeon page state
		dungeonEndgame=Delve.state and Delve.state(p), -- Dungeon endgame: bonus chest, run log, weekly bests, gear score
		garden=Garden.state and Garden.state(player,p), -- Verdant Garden page state
		prayer=Prayer.state(player,p,stats),thieving=Prayer.thievingState(player,p,stats), -- Prayer & Thieving page state
		trails=Trails.state(player,p), -- Treasure Trails: Satchel > Trails page state
		slayerTasks=SlayerTasks.state(player,p), -- Slayer tasks: Hunt > Slayer page state
		minigames=Minigames.state(player,p), -- Minigames: Hunt > Minigames page state
		crafting=Crafting.state and Crafting.state(player,p), -- Crafting: Workshop › Crafting page state
		beaconry=Beaconry.state and Beaconry.state(player,p), -- Beaconry (§37): Workshop › Beaconry page state
		runebinding=Runebinding.state and Runebinding.state(player,p), -- Runebinding (§49): carry, pouches, Rift points, the Glyph Rift round
		skysailing=Skysailing.state and Skysailing.state(player,p), -- Skysailing (§51): ship, hull, charts, contract, the vessel you are aboard
		story=Story.state and Story.state(player,p), -- The Sundered Sky (§53): chapters, current step, Quest Points, lamps, puzzle, cutscene, encounter
		crypts=Crypts.state and Crypts.state(player,p), -- The Hollow Crypts (§60): run, Wardens credited, tunnel room / puzzle, worn pieces, the last chest
		lairs=Lairs.state and Lairs.state(player,p), -- Lairs: Hunt › Bosses (kill counts, personal bests, uniques)
		raids=Raids.state and Raids.state(player,p), -- Raids (§38): Raid Log (KC, PBs, uniques, points records, titles)
		feats=Feats.state and Feats.state(player,p), -- Combat Feats (§45): Menu › Feats (points, tier, done, counters, claims, teleports)
		exploration=Explore.state(player,p), -- Exploration & Factions: Journal > Motes / Factions (full when changed, else {rev, resetIn, switchIn, compact})
		regionQuests=Regions.state(p), -- World Art & Regions: accepted/talked/visited/warps
		logs=Logs.state(player,p), -- Commissions & Logs: Journal > Commissions / Collection Log / Museum (full when changed, else {rev, resetIn, compact})
		renown=Features.renownState and Features.renownState(player,p), -- §31 Isle Renown page + sidebar
		guide=Features.guideState and Features.guideState(p), -- §31 Wayfarer's Path (sidebar Objective)
		accountMode=if p.ironman then "ironman" elseif p.accountMode=="standard" then "standard" else nil, -- Polish: the Path's journal-mode step
		resonance=Features.resonanceState and Features.resonanceState(player,p,power), -- §31 Resonance page
		announce=Features.announceState and Features.announceState(player), -- §31 toasts: {seq, list} (recent ring)
		council=Council.state and Council.state(player,p), -- §36 Journal › Council: election, cached tally, term, history
		surges=Surges.state and Surges.state(player,p), -- §63 Sky Surges: schedule, entry, board, tokens, titles, history
		contests=Contests.state and Contests.state(player,p), -- §39 Workshop › Contests: schedule, entry, live estimate, leaderboard, medals
		trophies=Contests.trophyState and Contests.trophyState(player,p), -- §39 Hunt › Trophies: ledger, pity, bait, conditions
		qol=QoL.state and QoL.state(player,p), -- §41: lectern, wardrobe, vault charter, tethers
		hearts=Hearts.state and Hearts.state(p), -- §46: Heart of the Deep / Rootheart / Loamheart trees, currency, abilities
		tutorial=Tutorial.state and Tutorial.state(player,p), -- §43 coach cards: {card, read, dots, next, tips, skipped, off, vet, done, owed, rewards}
		trade=Trade.state and Trade.state(player,p), -- §57: requests, the trade window, pending escrow, log (on request)
		duel=Duel.state and Duel.state(player,p), -- §58: challenges, rules screen, fight / stands, ladder record, board (on request)
		systems=Systems.state and Systems.state(player,p)} -- §33: pinned guide, goals (ETA), XP rates, price checks, daily stock
end
-- Prayer & Thieving: drain-loop notices (prayer points ran out).
Prayer.push=function(player,message) if player.Parent then update:FireClient(player,snapshot(player,message)) end end
-- strict (§57 QC H1): a journal that is gone (closed / forgotten) or a Studio
-- preview is a FAILED save, never a silent success (a two-phase trade must not
-- treat a vanished journal as prepared).
local function persist(player,release,strict)
	if preview[player] or not profiles[player] then return not strict end
	while saving[player] do task.wait(0.1) end
	local p=profiles[player]
	if not p then return not strict end
	saving[player]=true
	local owner=sessionOwner[player]
	local owned=false
	local committed
	-- §57 QC L10: the fleet settle and the deep copy run inside the pcall, so a
	-- failure there can never leave saving[player] stuck.
	local ok=pcall(function()
		Workers.fleet(p)
		-- Deep copy: every nested Depth table (pets, buffs, enchants...) is snapshotted.
		local payload=deepCopy(p)
		payload.workersClean=nil -- Workers depth: session-only sanitise marker
		committed=store:UpdateAsync("p"..player.UserId,function(old)
			owned=old~=nil and old.owner==owner
			if not owned then return nil end
			return {owner=if release then "" else owner, expires=os.time()+180,profile=payload}
		end)
	end)
	saving[player]=nil
	owned=owned and committed~=nil and committed.owner==(if release then "" else owner)
	if ok and owned then leaseEnd[player]=committed.expires end
	if not release and ok and not owned and player.Parent then player:Kick("Your journal opened in another server. Please rejoin.") end
	return ok and owned and (release or committed.expires>os.time())
end
-- Older saves gain Depth defaults. Level and collection rewards baseline at the
-- save's current standing so migration never pays a retroactive windfall.
local function migrate(profile)
	profile.decorations=profile.decorations or {}
	profile.items=profile.items or {}
	profile.collection=profile.collection or {}
	profile.xp=profile.xp or {}
	for _,skill in ipairs(Data.SkillOrder) do
		if type(profile.xp[skill])~="number" then profile.xp[skill]=0 end
	end
	for _,key in ipairs({"equipment","enchants","accessoryBag","pets","buffs","bestiary"}) do
		if type(profile[key])~="table" then profile[key]={} end
	end
	if type(profile.slayerXp)~="table" then profile.slayerXp={} end
	for _,line in ipairs(Data.SlayerOrder) do profile.slayerXp[line]=tonumber(profile.slayerXp[line]) or 0 end
	if type(profile.levelRewards)~="table" then
		profile.levelRewards={}
		for _,skill in ipairs(Data.SkillOrder) do profile.levelRewards[skill]=level(profile.xp[skill]) end
	end
	if type(profile.collectionRewards)~="table" then
		profile.collectionRewards={}
		for _,id in ipairs(Data.CollectionItems) do
			local tier=Progression.collectionTier(profile,id)
			if tier>0 then profile.collectionRewards[id]=tier end
		end
	end
	-- Drop unknown or malformed pets, keeping the active pet pointed at the same entry.
	local pets,active={},nil
	for index,pet in ipairs(profile.pets) do
		if type(pet)=="table" and type(pet.id)=="string" and Data.PetById[pet.id] and type(pet.level)=="number" and pet.level==pet.level then
			table.insert(pets,pet)
			if profile.activePet==index then active=#pets end
		end
	end
	profile.pets=pets
	profile.activePet=active
	Pets.migrate(profile) -- Pets depth: rarity, held item, candy, Roost job
	-- Combat styles: autocast must name an autocast spell.
	if profile.autocast~=nil and not (type(profile.autocast)=="string" and Data.Spells[profile.autocast] and Data.Spells[profile.autocast].autocast) then profile.autocast=nil end
	local quest=profile.slayerQuest
	if quest~=nil and (type(quest)~="table" or not Data.Slayers[quest.line] or not Data.Slayers[quest.line].tiers[quest.tier]) then profile.slayerQuest=nil end
	profile.version=math.max(tonumber(profile.version) or 1,2)
	Workers.migrate(profile) -- Workers depth: sanitise fleet, seed unique crafts
	Journal.migrate(profile)
	Skills.migrate(profile) -- Agility & Hunter records + milestone perks
	Prayer.migrate(profile) -- Prayer & Thieving: points, favourites, offerings, thefts
	SlayerTasks.migrate(profile) -- Slayer tasks: task, streak, points, blocks, unlocks, superior log
	Gear.migrate(profile) -- Gear depth: reforges, stars, books
	Progression.masteryMigrate(profile) -- Skill Mastery: drop unknown/invalid nodes, reset overspent trees
	if Garden.migrate then Garden.migrate(profile) end -- Verdant Garden: sanitise and bound p.garden
	if Classes.migrate then Classes.migrate(profile) end -- Dungeon classes: sanitise p.dungeonClasses
	if Delve.migrate then Delve.migrate(profile) end -- Dungeon endgame: sanitise p.dungeonEndgame and p.masterStars
	Trails.migrate(profile) -- Treasure Trails: sanitise p.trails (re-draws trails whose steps left the pool)
	Minigames.migrate(profile) -- Minigames: Commendations, cache rolls, titles, minigame log
	Logs.migrate(profile) -- Commissions & Logs: board, Glimmerdust, Forgeheart, log (retroactive on first load), museum
	if Crafting.migrate then Crafting.migrate(profile) end -- Crafting: p.crafting {made, shattered}
	if Beaconry.migrate then Beaconry.migrate(profile) end -- Beaconry (§37): p.beaconry, quest flags
	if Runebinding.migrate then Runebinding.migrate(profile) end -- Runebinding (§49): p.runebinding, quest flags
	if Skysailing.migrate then Skysailing.migrate(profile) end -- Skysailing (§51): p.skysailing (ship, hull, charts, contract, purse)
	if Story.migrate then Story.migrate(profile) end -- The Sundered Sky (§53): p.story (chapter, step, base, marks, puzzle, lamps)
	if Crypts.migrate then Crypts.migrate(profile) end -- The Hollow Crypts (§60): p.crypts (kill counts, chests, wear, the run)
	Explore.migrate(profile) -- Exploration & Factions: p.motes, p.factions, p.perkStats.motes
	if Lairs.migrate then Lairs.migrate(profile) end -- Lairs: kill counts, personal bests, uniques
	if Raids.migrate then Raids.migrate(profile) end -- Raids (§38): p.raids Raid Log
	if Feats.migrate then Feats.migrate(profile) end -- Combat Feats (§45): p.feats (seeded once from lair / raid / Observatory / world boss kill records)
	if Regions.migrate then Regions.migrate(profile) end -- World Art & Regions: p.regionQuests
	if Features.migrate then Features.migrate(profile) end -- §31: p.renown (retroactive once), p.guide, p.resonance
	if Systems.migrate then Systems.migrate(profile) end -- §33: p.goals, p.goalSeq, p.helperPin, p.shopStock
	if Council.migrate then Council.migrate(profile) end -- §36: p.council ballot record, p.perkStats.council
	if Contests.migrate then Contests.migrate(profile) end
	if Surges.migrate then Surges.migrate(profile) end -- §63: p.surges (tokens, the running entry, paid keys, titles, history)
	if Tutorial.migrate then Tutorial.migrate(profile) end -- §43: p.tutorial (after §31 marks a veteran's skipped Path)
	if Hearts.migrate then Hearts.migrate(profile) end -- §46: p.hearts (veteran tree XP seed once, perks / timers sanitised)
	if Duel.migrate then Duel.migrate(profile) end -- §58: p.duel (season ladder record; a past season archives its cosmetic reward)
	if Trade.migrate then Trade.migrate(profile) end -- §57: p.tradePending (escrowed half of a two-phase trade), p.tradeLog (last 50)
	if QoL.migrate then QoL.migrate(profile) end -- §41: p.lectern, p.wardrobe, p.vault, pet.kin -- §39: p.contests, p.trophy, p.perkStats.contests
end
-- Clears every per-player table and ends this player's session slot.
-- Sea creatures: a successful Fishing gather may hook one (Data.rollSeaCreature).
-- The server issues a ticket {id, expires} under a per-player sequence number and
-- sets SeaCreatureAt (node position) then SeaCreatureSpawn = "<id>:<seq>"; Combat
-- spawns it and reports back through bridge op "seaCreature". Only the ticket's
-- owner is ever credited, once; despawns free the slot without a reward.
local Sea={tickets={},GRACE=15} -- tickets[player]; cleared in forget()
function Sea.book(player)
	local book=Sea.tickets[player]
	if not book then book={seq=0,live={}}; Sea.tickets[player]=book end
	local now=os.clock()
	for seq,ticket in pairs(book.live) do if now>ticket.expires then book.live[seq]=nil end end
	return book
end
function Sea.count(book)
	local n=0
	for _ in pairs(book.live) do n+=1 end
	return n
end
function Sea.cast(player,p,stats,toolId,region,prompt)
	local book=Sea.book(player)
	local capped=Sea.count(book)>=Data.SeaCreatureCap
	local rod=toolId and Data.Items[toolId]
	local chance=Data.seaCreatureChance(stats,rod and rod.stats,toolId and Progression.enchantStats(p,toolId,"tool","Fishing"))
	local id=Data.rollSeaCreature(level(p.xp.Fishing),region,chance,roll)
	if not id then return "" end
	-- §39 QC L6: at the cap the chance is still rolled; a hit spends the cast
	-- (second result true: no trophy roll), so a full book never raises the trophy rate.
	if capped then return "",true end
	book.seq+=1
	book.live[book.seq]={id=id,expires=os.clock()+Data.SeaCreatureLifetime+Sea.GRACE,region=region} -- region: §36 council Magic Find
	-- §42: `prompt` is the struck node's host part (older callers: a prompt under one).
	local base=prompt and (if prompt:IsA("BasePart") then prompt else prompt:FindFirstAncestorWhichIsA("BasePart"))
	if base then player:SetAttribute("SeaCreatureAt",Strike.where(base)) end
	player:SetAttribute("SeaCreatureSpawn",id..":"..book.seq)
	return "   ·   A "..Data.SeaCreatures[id].name.." surfaces!"
end
-- Bridge op "seaCreature" {seq, monster, result = "kill"|"despawn"} for the owner.
function Sea.report(player,p,payload)
	local seq,id,result=payload.seq,payload.monster,payload.result
	if type(seq)~="number" or seq%1~=0 or not validId(id) or (result~="kill" and result~="despawn") then return {ok=false,reason="invalid"} end
	local book=Sea.tickets[player]
	local ticket=book and book.live[seq]
	if not ticket or ticket.id~=id then return {ok=false,reason="ticket"} end
	book.live[seq]=nil
	if result=="despawn" then return {ok=true} end
	if os.clock()>ticket.expires then return {ok=false,reason="expired"} end
	local monster=Data.SeaCreatures[id]
	local stats=Progression.computeStats(p,os.time())
	p.started=true
	grantXp(p,"Fishing",monster.fishingXp)
	grantXp(p,"Combat",monster.xp)
	p.coins+=monster.coins; HudFeed.coins(p,monster.coins)
	-- §36 QC L6: council Magic Find against the creatures of the waters it surfaced in (Tide Trove: Tidewater).
	local council=if Council.magicFind and type(ticket.region)=="string" then Council.magicFind({region=ticket.region}) else 0
	local drops=Progression.rollDrops(monster.drops,stats.magicFind+council,roll,stats.petLuck)
	for item,n in pairs(drops) do pickup(p,item,n) end
	p.bestiary[id]=(p.bestiary[id] or 0)+1
	SlayerTasks.onKill(player,p,id,monster,true) -- Slayer tasks: sea creature task credit (owner only)
	-- §51 Skysailing: sky corsairs (pirate tickets) pay Skysailing XP to the captain and the crew.
	if monster.pirate and Skysailing.onCorsair then
		local extra=Skysailing.onCorsair(player,p,monster)
		return {ok=true,drops=drops,message=monster.name.." slain • +"..monster.coins.." coins, +"..monster.xp.." Combat XP"..extra}
	end
	return {ok=true,drops=drops,message=monster.name.." slain • +"..monster.coins.." coins, +"..monster.fishingXp.." Fishing XP, +"..monster.xp.." Combat XP"}
end
local function forget(player)
	if Features.forget then Features.forget(player,profiles[player]) end -- §31: announcement ring, queue, renown cache
	if Trade.forget then Trade.forget(player) end -- §57: requests, an open (uncommitted) window
	if Duel.forget then Duel.forget(player) end -- §58: challenges, rules screen, fight, stands
	if Systems.forget then Systems.forget(player) end -- §33: XP / goal samples, price checks, pinned-step cache
	if Council.forget then Council.forget(player) end -- §36: (nothing per session since QC H1; kept as the hook)
	if Contests.forget then Contests.forget(player) end
	if Surges.forget then Surges.forget(player) end -- §63: reel-timing ring
	if QoL.forget then QoL.forget(player) end -- §41: wardrobe hurt / swap clocks -- §39: queue a leaving journal's unwritten score; display name, entry cooldown
	if profiles[player] then HudFeed.pending[profiles[player]]=nil end -- §34 pickup feed
	HudFeed.seq[player]=nil
	profiles[player],cooldown[player],lastRead[player],preview[player],leaseEnd[player]=nil,nil,nil,nil,nil
	marketViews[player],marketReads[player],stateRead[player],exchangeReady[player]=nil,nil,nil,nil
	Econ.views[player],Econ.reads[player]=nil,nil
	sessionOwner[player],opening[player]=nil,nil
	Sea.tickets[player]=nil
	Journal.isle.budget[player]=nil
	for prompt,regrowth in pairs(nodeRegrowth) do
		regrowth[player]=nil
		if not next(regrowth) then nodeRegrowth[prompt]=nil end
	end
	Strike.forget(player) -- §42: partial node progress, cadence and casts (session-only)
	if Hearts.forget then Hearts.forget(player) end -- §46: verb throttle (timers persist in p.hearts)
	Skills.forget(player) -- Agility runs, Hunter traps (session-only)
	Prayer.forget(player) -- Prayer rites/altar window, Thieving stuns and cooldowns
	SlayerTasks.forget(player) -- Slayer tasks: superior tickets
	if Crafting.forget then Crafting.forget(player) end -- Crafting: batch job and station visit (session-only)
	if Beaconry.forget then Beaconry.forget(player) end -- Beaconry (§37): cooking job, kindle cooldown (fires keep burning)
	if Runebinding.forget then Runebinding.forget(player) end -- Runebinding (§49): Rift membership, bind cadence (travel cooldowns outlive a rejoin)
	if Story.forget then Story.forget(player) end -- §53: an encounter still open is torn down (no reward)
	if Crypts.forget then Crypts.forget(player) end -- §60: a crypt chamber / tunnel still open is left (the run is kept)
	if Skysailing.forget then Skysailing.forget(player) end -- Skysailing (§51): the vessel despawns, its crew are landed (launch cooldowns outlive a rejoin)
	local set=userSessions[player.UserId]
	if set then
		set[player]=nil
		if not next(set) then userSessions[player.UserId]=nil end
	end
end
-- Leases written by any session of this server ("<uid>" legacy or "<uid>#<n>").
local function ownedByThisServer(owner)
	return owner==uid or (type(owner)=="string" and string.sub(owner,1,#uid+1)==uid.."#")
end
local function open(player)
	-- A rejoin on this server waits until the previous session (still loading or
	-- saving) has finished, so it never loads a stale autosave.
	local deadline=os.clock()+REJOIN_WAIT
	while userSessions[player.UserId] and os.clock()<deadline do task.wait(0.1) end
	if not player.Parent then return end
	if userSessions[player.UserId] then
		player:Kick("Your journal is still saving. Please rejoin in a moment.")
		return
	end
	userSessions[player.UserId]={[player]=true}
	opening[player]=true
	sessionSeq+=1
	local owner=uid.."#"..sessionSeq
	sessionOwner[player]=owner
	local profile,conflict
	local committed
	local ok=pcall(function()
		committed=store:UpdateAsync("p"..player.UserId,function(old)
			-- Every earlier session of this server has finished (above), so its lease may be taken over.
			if old and old.owner~="" and not ownedByThisServer(old.owner) and old.expires>os.time() then
				conflict=true
				return nil
			end
			profile=old and old.profile or fresh()
			return {owner=owner,expires=os.time()+180,profile=profile}
		end)
	end)
	if ok and (not committed or committed.owner~=owner) then conflict=true end
	if conflict or (not ok and not RunService:IsStudio()) then
		forget(player)
		player:Kick("Your journal is busy. Please rejoin in a moment.")
		return
	end
	if not ok then profile=fresh(); preview[player]=true else profile=committed.profile end
	-- Never strand the session slot (and block same-server rejoins) on a bad save.
	if not pcall(migrate,profile) then
		forget(player)
		player:Kick("Your journal could not be opened. Please rejoin in a moment.")
		return
	end
	profiles[player]=profile
	-- §35 QC L6: saved Settings (whitelisted IsleSetting* values) come back as
	-- server-set attributes, so the graphics tier and toggles survive a rejoin.
	profile.settings=Data.PlayerSettings.sanitize(profile.settings)
	for attr,value in pairs(profile.settings) do player:SetAttribute(attr,value) end
	if Classes.publish then Classes.publish(player,profile) end -- Dungeon classes: DungeonClass / DungeonMasterOn attributes
	if Contests.publish then Contests.publish(player,profile) end -- §39: ContestTitle / TrophyTitle attributes
	if Surges.publishTitle then Surges.publishTitle(player,profile) end -- §63: SurgeTitle attribute
	if Raids.publishTitle then Raids.publishTitle(player,profile) end -- Raids (§38): worn raid title (RaidTitle)
	for name in pairs(decorations) do player:SetAttribute("Home"..name,profile.decorations[name]==true) end
	leaseEnd[player]=if preview[player] then os.time()+180 else committed.expires
	opening[player]=nil
	-- Abandoned open (the player left while loading): release and clear everything.
	if not player.Parent then persist(player,true); forget(player); return end
	local function spawnCharacter(character)
		local humanoid=character:WaitForChild("Humanoid",10)
		if not humanoid then return end
		applyStats(player,profile,true)
		-- §41 QC L1: any lost health (agility falls, thieving, the Warden,
		-- expedition / raid / lair damage, every non-bridge path) holds the
		-- wardrobe. A lowered MaxHealth (gear swap) is not a hit.
		if QoL.watchHealth then QoL.watchHealth(player,humanoid) end
		humanoid.Died:Connect(function()
			local p=profiles[player]
			-- §58: falling in the Sky Colosseum loses the duel, never coins or items.
			if Duel.died and Duel.died(player) then return end
			-- Raids (§38): a death inside the vaults costs raid points (raids.server.lua), not purse coins.
			if p and Raids.deathExempt and Raids.deathExempt(player) then
				update:FireClient(player,snapshot(player,"You fell in the Undertide Vaults: your raid points take the loss. Your purse is safe."))
				return
			end
			if p then
				local lost=math.floor(p.coins*0.10)
				p.coins-=lost
				p.bankRevision=(p.bankRevision or 0)+1
				update:FireClient(player,snapshot(player,"You lost "..lost.." purse coins. Banked coins are safe."))
			end
		end)
	end
	if profile.pending or profile.pricedPending or profile.econPending then task.defer(function() if resumeExchange then resumeExchange(player) end end) end
	if profile.tradePending and Trade.resume then task.defer(Trade.resume,player) end -- §57: resolve an escrowed trade through its decision record
	player.CharacterAdded:Connect(spawnCharacter)
	if player.Character then task.spawn(spawnCharacter,player.Character) end
	local refundNote=applySigilRefund and applySigilRefund(player,profile) -- Endgame: altar refunds owed while away
	local lairNote=Lairs.settle and Lairs.settle(player,profile) -- Lairs: an entry fee owed from a fight that closed while away
	if lairNote then refundNote=if refundNote then refundNote.." • "..lairNote else lairNote end
	update:FireClient(player,snapshot(player,(if preview[player] then "Studio practice session • saving unavailable" else "Journal opened")..(if refundNote then " • "..refundNote else "")))
end
local function live(player)
	local p=profiles[player]
	if p and (preview[player] or os.time()<(leaseEnd[player] or 0)) then return p end
	return nil
end
-- Legacy provisions (Tonic, ExpeditionRation) keep their recovery rules.
local function provision(p,humanoid,item)
	local config=consumables[item]
	if not config then return "Choose a Tonic or ExpeditionRation." end
	if humanoid.Health>=humanoid.MaxHealth then return "Already at full health." end
	if item=="ExpeditionRation" and os.time()<(p.rationReadyAt or 0) then return "Wait "..(p.rationReadyAt-os.time()).." seconds before another ration." end
	if not spend(p,{[item]=1}) then return "Craft "..item.." in the Forge first." end
	if item=="ExpeditionRation" then p.rationReadyAt=os.time()+config.recovery end
	humanoid.Health=math.min(humanoid.MaxHealth,humanoid.Health+config.healing)
	return item.." restored up to "..config.healing.." health."
end
local function isEquipped(p,item)
	for _,id in pairs(p.equipment) do if id==item then return true end end
	return table.find(p.accessoryBag,item)~=nil
end
local function dropText(drops)
	local names={}
	for item,n in pairs(drops) do table.insert(names,"+"..n.." "..(Data.Items[item] and Data.Items[item].name or item)) end
	table.sort(names)
	return if #names>0 then " • "..table.concat(names,", ") else ""
end

------------------------------------------------------------------------------
-- Skill Mastery (Data.Mastery; rules in Progression.mastery*).
-- Verbs: masteryUnlock "Tree:Node" (one level), masteryRespec "Tree" (coins,
-- scaling cost), ability "Tree" (capstone, server cooldown, persisted),
-- masteryWear "cape:Skill" | "aura:Skill" | "title:Skill" | "cape:" (clear).
-- Hooks: gather (Mastery.gather), Hunter catches/traps (Skills.catch/trap),
-- bridge "consume" (Mastery.thrift: arrow/glyph save), "combatXp" (style XP
-- boost), "stats" → result.mastery = Progression.masteryCombat(p, now):
--   melee  = {firstStrike %, execute %, xpBoost %}
--   ranged = {firstStrike %, execute %, arrowSave %, multishot n (1 = off), xpBoost %}
--   magic  = {manaThrift %, glyphSave %, xpBoost %}
--   active = {[tree] = expires (os.time)} while a combat capstone runs.
-- Combat applies firstStrike (force a crit on the first hit against a monster
-- at full health), execute (+% damage below 30% health), manaThrift (spell
-- mana x (1 - %/100)) and multishot (extra targets per shot); stat effects
-- (Warcry, Volley strength, Glyphstorm ability damage) already arrive in stats.
-- Player attributes: MasteryCape, MasteryAura (skill or ""), MasteryTitle
-- (title text), MasteryAbility ("Tree:expires" of the last capstone fired).
------------------------------------------------------------------------------
do
	local MA=Data.Mastery
	Mastery.verbs={masteryUnlock=true,masteryRespec=true,ability=true,masteryWear=true}
	function Mastery.tokenNote(p,claimed,tier)
		for _,t in ipairs(MA.TOKEN_TIERS) do
			if claimed<t and tier>=t then note(p,"+1 Mastery Token (spend it in any mastery tree)") end
		end
	end
	-- Bonus ingots and coins from a harvest; returns the message suffix.
	function Mastery.gather(p,result)
		local parts={}
		for id,n in pairs(result.bonus or {}) do
			pickup(p,id,n)
			table.insert(parts,"+"..n.." "..Data.Items[id].name)
		end
		if result.coins then p.coins+=result.coins; table.insert(parts,"+"..result.coins.." coins") end
		if result.multiplied then table.insert(parts,"x"..result.multiplied.." yield") end
		if result.surge then table.insert(parts,"surge") end
		if result.respawnSkip then table.insert(parts,"quick regrowth ("..(math.floor(result.regrowth*10+0.5)/10).."s)") end
		return if #parts>0 then "   ·   "..table.concat(parts,", ") else ""
	end
	-- Arrow/glyph save: removes saved supplies from cost, returns {id=n} saved.
	function Mastery.thrift(p,cost)
		local saved={}
		if type(p.mastery)~="table" then return saved end
		local perks=Progression.masteryCombat(p,os.time())
		for id,n in pairs(table.clone(cost)) do
			local def=Data.Items[id]
			local chance=if def.category=="ammo" then perks.ranged.arrowSave elseif def.category=="glyph" or def.category=="rune" then perks.magic.glyphSave else 0 -- §49: runes are glyphs for Ink Thrift
			if chance>=100 or (chance>0 and roll()<chance/100) then
				saved[id]=n
				cost[id]=nil
			end
		end
		return saved
	end
	function Mastery.apply(player,p)
		local m=type(p.mastery)=="table" and p.mastery or {}
		player:SetAttribute("MasteryCape",Progression.masteryCape(p) or "")
		local aura=m.aura
		player:SetAttribute("MasteryAura",if type(aura)=="string" and level(p.xp[aura])>=50 then aura else "")
		local title=type(m.title)=="string" and MA.title(m.title,level(p.xp[m.title]))
		player:SetAttribute("MasteryTitle",title or "")
	end
	-- Snapshot depth.mastery (Progression.masteryView): points, node levels/states, capstones, mantles.
	function Mastery.state(p) return Progression.masteryView(p,os.time()) end
	local function unlock(p,item)
		local treeId,nodeId
		if validId(item) then treeId,nodeId=string.match(item,"^(%a+):(%w+)$") end
		local tree=treeId and MA.TreeById[treeId]
		if not tree then return "Choose a mastery node." end
		local ok,why=Progression.masteryUnlock(p,treeId,nodeId)
		if not ok then return why end
		local node=tree.NodeById[nodeId]
		p.started=true
		local left=Progression.masteryPoints(p).trees[treeId].available
		return node.name.." "..(if node.max>1 then why.." / "..node.max else "unlocked").."   ·   "..left.." "..tree.name.." point"..(if left==1 then "" else "s").." left"
	end
	local function respec(p,item)
		local tree=validId(item) and MA.TreeById[item]
		if not tree then return "Choose a mastery tree to reset." end
		local ok,why=Progression.masteryRespec(p,tree.id)
		if not ok then return why end
		p.bankRevision=(p.bankRevision or 0)+1
		return tree.name.." reset for "..why.." coins. Every point is yours to spend again."
	end
	local function ability(player,p,item)
		local tree=validId(item) and MA.TreeById[item]
		if not tree then return "Choose a mastery capstone." end
		local now=os.time()
		local ok,result=Progression.masteryActivate(p,tree.id,now)
		if not ok then return result end
		local node=tree.NodeById[tree.capstone]
		player:SetAttribute("MasteryAbility",tree.id..":"..(now+result.duration))
		return node.name.."! "..result.text.." Recharges in "..result.cooldown.."s."
	end
	local function wear(p,item)
		local kind,skill
		if type(item)=="string" and #item<=64 then kind,skill=string.match(item,"^(%a+):(%a*)$") end
		if kind~="cape" and kind~="aura" and kind~="title" then return "Choose a mantle, aura or title." end
		local m=Progression.ensureMastery(p)
		if skill=="" then m[kind]=nil return "Removed your "..kind.."." end
		if not Data.Skills[skill] then return "Choose a skill." end
		local need=if kind=="cape" then Data.MAX_LEVEL elseif kind=="aura" then 50 else MA.MilestoneLevels[1]
		if level(p.xp[skill])<need then return "Reach "..skill.." "..need.." first." end
		m[kind]=skill
		if kind=="cape" then
			local def=Data.Skills[skill]
			return "You don the Mantle of the "..(def.title or skill).."."
		elseif kind=="aura" then return "Your "..skill.." aura shimmers." end
		return "Title set: "..MA.title(skill,level(p.xp[skill]))
	end
	function Mastery.action(player,p,verb,item)
		if verb=="masteryUnlock" then return unlock(p,item)
		elseif verb=="masteryRespec" then return respec(p,item)
		elseif verb=="ability" then return ability(player,p,item)
		elseif verb=="masteryWear" then return wear(p,item) end
		return "Unknown action."
	end
end

------------------------------------------------------------------------------
-- Verdant Garden (Farming Depth team). Rules: Data.Garden (shared/GameData.lua);
-- world: the garden islet beside each home (world.server.lua, Garden section).
-- Every timer is server os.time(); growth, composting and visitor arrivals are
-- integrated lazily (Garden.refresh) on every garden verb, snapshot and the
-- G.TICK loop, so they continue offline. The record is p.garden (G.sanitize
-- on load bounds it). Verbs (item ≤ 64 chars):
--   plant "plot:seed"  (seed id or crop id)       harvestPlot "plot"|"all"
--   waterPlot "plot"|"all"   fertilise "plot" (Rich Compost)   treatPlot "plot" (Blightward Salve)
--   clearPest "plot"   clearPlot "plot" (uproot)   gardenPlot "plot" (world prompt: contextual)
--   compost "item[:count]"   compostClaim   composterUpgrade
--   visitorAccept "id"   visitorDecline "id"   gardenBuy "shopId"   gardenSkin "skin"   gardenOpen
-- Snapshot key `garden` (Garden.state). Player attributes for the world:
--   GardenLevel, GardenPlots (unlocked count), GardenSkin, GardenComposter
--   ("locked"|"idle"|"working"|"ready"), GardenVisitors ("npc,npc"), and
--   GardenPlot1..12 = "" (empty) or "<crop>:<stage 0-4>:<flags>" with flags
--   w watered, c composted, t treated, s sick, x dead, r ripe, p<n> pest n.
-- Milestone fortune lives in p.perkStats["garden:milestones"]. Refresh runs at
-- most once per second per garden (so a snapshot's applyStats + state pair
-- refreshes once); its events (ripe, visitors, pests, withering) queue per
-- garden and are told once: in the next garden verb's message, or by the
-- G.TICK loop, which fires only while news is pending.
------------------------------------------------------------------------------
do
	local G=Data.Garden
	for _,verb in ipairs({"plant","harvestPlot","waterPlot","fertilise","treatPlot","clearPest","clearPlot","gardenPlot","gardenOpen",
		"compost","compostClaim","composterUpgrade","visitorAccept","visitorDecline","gardenBuy","gardenSkin"}) do Garden.verbs[verb]=true end
	local function rec(p)
		if type(p.garden)~="table" or type(p.garden.plots)~="table" then p.garden=G.sanitize(p.garden,os.time()) end
		return p.garden
	end
	local function farming(p) return level(p.xp.Farming) end
	local function name(id) return Data.Items[id] and Data.Items[id].name or tostring(id) end
	local function span(seconds)
		seconds=math.max(0,math.floor(seconds or 0))
		if seconds>=3600 then return (seconds//3600).."h "..string.format("%02d",(seconds%3600)//60).."m" end
		if seconds>=60 then return (seconds//60).."m "..string.format("%02d",seconds%60).."s" end
		return seconds.."s"
	end
	local function setActive(p)
		local n=0
		for _,slot in ipairs(Data.ArmorSlots) do
			local _,def=Progression.equipped(p,slot)
			if def and def.set==G.SET then n+=1 end
		end
		return n>=4
	end
	function Garden.ctx(p) return {level=G.level(rec(p).xp),set=setActive(p),petGrowth=Progression.petEffects(p).garden/100} end -- Pets depth: growth abilities
	function Garden.refreshPerk(p)
		if type(p.perkStats)~="table" then p.perkStats={} end
		p.perkStats["garden:milestones"]=(G.milestonePerk(rec(p).harvested))
	end
	function Garden.migrate(p)
		p.garden=G.sanitize(p.garden,os.time())
		-- Milestones baseline at the save's standing (no retroactive windfall).
		for id,n in pairs(p.garden.harvested) do
			p.garden.milestones[id]=math.max(p.garden.milestones[id] or 0,G.milestoneTier(id,n))
		end
		Garden.refreshPerk(p)
	end
	function Garden.addXp(p,g,amount)
		local before=G.level(g.xp)
		g.xp=math.min(1e9,g.xp+math.max(0,math.floor(amount)))
		local after=G.level(g.xp)
		if after>before then
			local fl=farming(p)
			local was,now=G.plotCount(before,fl),G.plotCount(after,fl)
			note(p,"Garden level "..after.."!"..(if now>was then " New plot unlocked ("..now.."/"..G.MAX_PLOTS..")." else "")
				..(if before<G.COMPOSTER_LEVEL and after>=G.COMPOSTER_LEVEL then " The composter is ready." else ""))
		end
	end
	-- Events found by refresh wait here (per garden record) until a snapshot
	-- or the G.TICK loop announces them, so no refresh can swallow them.
	-- Strong tables keyed by the garden record; the G.TICK loop drops records
	-- that no live profile holds (players who left, replaced records).
	local pending,refreshedAt={},{}
	-- Advance every timer to now (at most once per second per garden). Returns
	-- g, ctx, events {ripe, pests, visitors, dead}; events also queue as pending.
	function Garden.refresh(p,now)
		local g=rec(p)
		local ctx=Garden.ctx(p)
		local events={ripe=0,pests=0,visitors=0,dead=0}
		if refreshedAt[g]==now then return g,ctx,events end
		refreshedAt[g]=now
		for i=1,G.MAX_PLOTS do
			local plot=g.plots[i]
			if plot.crop then
				local wasRipe,wasDead=G.ripe(plot),plot.dead
				G.advance(plot,now,ctx)
				if G.ripe(plot) and not wasRipe then events.ripe+=1 end
				if plot.dead and not wasDead then events.dead+=1 end
				if G.pestRoll(plot,now,roll) then events.pests+=1 end
			end
		end
		if ctx.level>=G.COMPOSTER_LEVEL then G.composterAdvance(g.composter,now) else g.composter.at=now end
		local n,nextAt=G.visitorsDue(g.nextVisitor,now,#g.visitors,G.visitorCap(ctx.level))
		for _=1,n do
			g.seq+=1
			table.insert(g.visitors,G.makeVisitor(g.seq,ctx.level,farming(p),roll))
		end
		g.nextVisitor=nextAt
		events.visitors=n
		if events.ripe+events.pests+events.visitors+events.dead>0 then
			local q=pending[g] or {ripe=0,pests=0,visitors=0,dead=0}
			for k,v in pairs(events) do q[k]+=v end
			pending[g]=q
		end
		return g,ctx,events
	end
	-- Pending news as text (capped by what is still true now), then cleared.
	function Garden.takeNews(p)
		local g=rec(p)
		local q=pending[g]
		if not q then return "" end
		pending[g]=nil
		local ripe,pests,dead=0,0,0
		for i=1,G.MAX_PLOTS do
			local plot=g.plots[i]
			if G.ripe(plot) then ripe+=1 end
			if plot.pest then pests+=1 end
			if plot.dead then dead+=1 end
		end
		return Garden.eventText({ripe=math.min(q.ripe,ripe),pests=math.min(q.pests,pests),visitors=math.min(q.visitors,#g.visitors),dead=math.min(q.dead,dead)})
	end

	function Garden.plotCode(plot,now)
		local c=G.CropById[plot.crop]
		local flags=(if c and (plot.water or 0)>now then "w" else "")..(if plot.compost then "c" else "")..(if plot.treated then "t" else "")
			..(if plot.sick and not plot.dead then "s" else "")..(if plot.dead then "x" else "")..(if G.ripe(plot) then "r" else "")
			..(if plot.pest then "p"..plot.pest else "")
		if not c and flags=="" then return "" end
		return (plot.crop or "")..":"..G.stage(plot)..":"..flags
	end
	-- World attributes (refreshes first). Returns the refresh events.
	function Garden.apply(player,p)
		local now=os.time()
		local g,ctx,events=Garden.refresh(p,now)
		player:SetAttribute("GardenLevel",ctx.level)
		player:SetAttribute("GardenPlots",G.plotCount(ctx.level,farming(p)))
		player:SetAttribute("GardenSkin",g.skin)
		for i=1,G.MAX_PLOTS do player:SetAttribute("GardenPlot"..i,Garden.plotCode(g.plots[i],now)) end
		local ids={}
		for _,v in ipairs(g.visitors) do table.insert(ids,v.npc) end
		player:SetAttribute("GardenVisitors",table.concat(ids,","))
		local c=g.composter
		player:SetAttribute("GardenComposter",if ctx.level<G.COMPOSTER_LEVEL then "locked" elseif c.out>0 or c.dust>0 then "ready"
			elseif c.matter>=G.COMPOST_MATTER then "working" else "idle")
		return events
	end
	function Garden.eventText(ev)
		local parts={}
		if ev.ripe>0 then table.insert(parts,ev.ripe.." garden crop"..(if ev.ripe==1 then " is" else "s are").." ripe") end
		if ev.visitors>0 then table.insert(parts,(if ev.visitors==1 then "A visitor is" else ev.visitors.." visitors are").." waiting in your garden") end
		if ev.pests>0 then table.insert(parts,"Pests are nibbling your crops") end
		if ev.dead>0 then table.insert(parts,"A blighted crop withered") end
		return table.concat(parts,"   ·   ")
	end
	-- Field Farming gathers: every FIELD_SEED_EVERY-th harvest of a crop bundles a seed.
	function Garden.fieldSeed(p,item)
		local c=G.CropById[item]
		if not c then return end
		local g=rec(p)
		local n=(g.fieldSeeds[item] or 0)+1
		g.fieldSeeds[item]=n
		if n%G.FIELD_SEED_EVERY==0 then
			collect(p,c.seed,1)
			note(p,"Seed pouch • +1 "..name(c.seed))
		end
	end
	local function plotOf(p,g,item)
		local i=tonumber(item)
		if not i or i~=math.floor(i) or i<1 or i>G.MAX_PLOTS then return nil,"Choose a garden plot." end
		local unlocked=G.plotCount(G.level(g.xp),farming(p))
		if i>unlocked then return nil,"Plot "..i.." is locked. Next plot: "..(G.nextPlotUnlock(G.level(g.xp),farming(p)) or "—").."." end
		return i,g.plots[i]
	end
	local function milestones(p,g,cropId)
		local tier=G.milestoneTier(cropId,g.harvested[cropId] or 0)
		local paid=g.milestones[cropId] or 0
		if tier<=paid then return end
		local coins,gxp=0,0
		for t=paid+1,tier do
			local r=G.milestoneReward(cropId,t)
			coins+=r.coins; gxp+=r.gxp
		end
		g.milestones[cropId]=tier
		p.coins+=coins
		note(p,name(cropId).." milestone "..tier.."! +"..coins.." coins, +"..(G.MILESTONE_CROP_FORTUNE*tier).." "..name(cropId).." fortune")
		Garden.addXp(p,g,gxp)
		Garden.refreshPerk(p)
	end
	local function fortuneFor(p,g,c,stats)
		local fortune=stats.farmingFortune or 0
		local toolId,tool=Progression.bestTool(p,"Farming")
		if tool then
			fortune+=(tool.stats and tool.stats.farmingFortune) or 0
			fortune+=Progression.enchantStats(p,toolId,"tool","Farming").farmingFortune or 0
		end
		return fortune+G.milestoneTier(c.id,g.harvested[c.id] or 0)*G.MILESTONE_CROP_FORTUNE
	end
	local function harvest(p,g,i,stats,now)
		local plot=g.plots[i]
		local c=G.CropById[plot.crop]
		local pest=plot.pest~=nil
		local result={xp=c.xp,skill="Farming",resource={id=c.id,skill="Farming",value=Data.Items[c.id].value}}
		-- Mastery Twin/Bountiful procs and surges join the base before fortune (as field gathering).
		local mult,perks=1,nil
		if type(p.mastery)=="table" then mult,perks=Progression.gatherYieldMult(p,result,roll,now) end
		result.amount=G.yieldFor(c.id,fortuneFor(p,g,c,stats),pest,roll,mult)
		if perks then Progression.applyGatherMastery(p,result,roll,now,perks) end
		result.respawnSkip=nil
		pickup(p,c.id,result.amount)
		local mastered=Mastery.gather(p,result)
		grantXp(p,"Farming",result.xp)
		local seeds=G.seedReturn(c,roll)
		if seeds>0 then pickup(p,c.seed,seeds) end
		g.harvested[c.id]=math.min(1e9,(g.harvested[c.id] or 0)+result.amount)
		g.plots[i]={}
		Garden.addXp(p,g,c.gxp)
		milestones(p,g,c.id)
		p.started=true
		return result.amount,result.xp,seeds,mastered..(if pest then "   ·   pests cut the yield" else "")
	end
	local function plant(p,g,i,plot,id,now,chosen)
		local c=G.CropBySeed[id] or G.CropById[id]
		if not c then return "Choose a seed to plant." end
		if plot.crop then return "Plot "..i.." is already planted." end
		if farming(p)<c.level then return name(c.id).." needs Farming "..c.level.."." end
		if (p.items[c.seed] or 0)<1 then return "You have no "..name(c.seed)..". Buy seeds in the garden ledger." end
		p.items[c.seed]-=1
		if chosen then g.lastSeed=c.seed end -- the world prompt replants the player's own pick
		G.plant(plot,c.id,now,roll)
		p.started=true
		return "Planted "..name(c.id).." in plot "..i.."   ·   ripe in about "..span(G.timeLeft(plot,now,Garden.ctx(p)))
	end
	local function water(g,i,plot,now)
		local c=G.CropById[plot.crop]
		if not c then return "Plot "..i.." has nothing to water." end
		if plot.dead then return "Plot "..i.."'s crop has withered." end
		if G.ripe(plot) then return "Plot "..i.." is ripe — harvest it." end
		if plot.sick then return "Plot "..i.." is blighted; treat it first." end
		if (plot.water or 0)>now then return "Plot "..i.." is still damp ("..span(plot.water-now)..")." end
		plot.water=now+G.WATER_SECONDS
		return nil
	end
	local function harvestAll(p,g,now,list)
		local stats=Progression.computeStats(p,now)
		local xp,seeds,crops,extra=0,0,{},""
		-- §39 QC L8: the entered contest crop's plots first (an unscored entry
		-- follows the first featured harvest, so plot order must not switch it).
		local entered=Contests.entryCrop and Contests.entryCrop(p)
		if entered and #list>1 then
			local ordered={}
			for _,i in ipairs(list) do if g.plots[i].crop==entered then table.insert(ordered,i) end end
			for _,i in ipairs(list) do if g.plots[i].crop~=entered then table.insert(ordered,i) end end
			list=ordered
		end
		for _,i in ipairs(list) do
			local id=g.plots[i].crop
			local n,x,s,more=harvest(p,g,i,stats,now)
			if Contests.harvest then Contests.harvest(p,id,n) end -- §39: Harvest Contest entry score (plot order)
			xp+=x; seeds+=s
			crops[id]=(crops[id] or 0)+n
			extra..=more
		end
		local parts={}
		for id,n in pairs(crops) do table.insert(parts,"+"..n.." "..name(id)) end
		table.sort(parts)
		return table.concat(parts,", ").."   ·   +"..xp.." Farming XP   ·   "..(if seeds>0 then "+"..seeds.." seed"..(if seeds==1 then "" else "s") else "no seed saved")..extra
	end
	local function clearPest(p,g,i,plot)
		local pest=plot.pest and G.Pests[plot.pest]
		if not pest then return "Plot "..i.." has no pests." end
		local c=G.CropById[plot.crop]
		plot.pest=nil
		local cxp,fxp=pest.combatXp+2*c.index,8*c.index
		grantXp(p,"Combat",cxp)
		grantXp(p,"Farming",fxp)
		collect(p,G.CHITIN,1)
		Garden.addXp(p,g,2)
		local seed=""
		if roll()<G.PEST_SEED_CHANCE then collect(p,c.seed,1); seed=", +1 "..name(c.seed) end
		return "Swatted the "..pest.name.."!   ·   +"..cxp.." Combat XP, +"..fxp.." Farming XP, +1 "..name(G.CHITIN)..seed
	end
	local function treat(p,i,plot,now)
		if plot.dead then return "Plot "..i.."'s crop is beyond saving. Clear it." end
		if plot.treated then return "Plot "..i.." is already treated." end
		if (p.items[G.SALVE] or 0)<1 then return "You need a "..name(G.SALVE).." (Alchemy 12 or the garden shop)." end
		p.items[G.SALVE]-=1
		local cured=plot.sick~=nil
		plot.treated,plot.blight,plot.sick=true,nil,nil
		if plot.crop then plot.at=now end
		return if cured then "Plot "..i.." cured; it grows again and stays immune." elseif plot.crop then "Plot "..i.." treated: immune to blight until harvest."
			else "Plot "..i.." treated: the next crop is immune to blight."
	end
	local function fertilise(p,i,plot)
		if plot.compost then return "Plot "..i.." is already fertilised." end
		if plot.dead then return "Plot "..i.."'s crop has withered." end
		if G.ripe(plot) then return "Plot "..i.." is ripe — harvest it first." end
		if (p.items[G.COMPOST] or 0)<1 then return "You need "..name(G.COMPOST).." from the composter." end
		p.items[G.COMPOST]-=1
		plot.compost=true
		if plot.crop and plot.blight and not plot.sick and roll()<G.COMPOST_CLEANSE then plot.blight=nil end
		return if plot.crop then "Plot "..i.." fertilised: +"..math.floor(G.COMPOST_BOOST*100).."% growth." else "Plot "..i.." fertilised for the next crop."
	end
	local function shopOwned(p,item)
		if (p.items[item] or 0)>0 then return true end
		for _,e in ipairs(G.Shop) do
			if e.upgrade==item and shopOwned(p,e.item) then return true end
		end
		return false
	end
	local function costText(cost)
		local parts={}
		if cost.coins then table.insert(parts,cost.coins.." coins") end
		for id,n in pairs(cost) do if id~="coins" then table.insert(parts,n.." "..name(id)) end end
		table.sort(parts)
		return table.concat(parts,", ")
	end
	local function buy(p,g,item)
		local e=validId(item) and G.ShopById[item]
		if not e then return "The garden shop does not stock that." end
		local gl=G.level(g.xp)
		if gl<e.level then return "Reach garden level "..e.level.." to buy that." end
		if e.kind=="skin" then
			if g.skins[e.skin] then return "You already own the "..G.SkinById[e.skin].name.." skin." end
		else
			if e.unique and shopOwned(p,e.item) then return "You already own "..name(e.item).."." end
			if e.upgrade and (p.items[e.upgrade] or 0)<1 then return name(e.item).." upgrades your "..name(e.upgrade)..". Buy that first." end
		end
		if p.coins<(e.cost.coins or 0) then return "That costs "..costText(e.cost).."." end
		for id,n in pairs(e.cost) do if id~="coins" and (p.items[id] or 0)<n then return "That costs "..costText(e.cost).."." end end
		for id,n in pairs(e.cost) do if id~="coins" then p.items[id]-=n end end
		p.coins-=e.cost.coins or 0
		p.started=true
		if e.kind=="skin" then
			g.skins[e.skin]=true
			g.skin=e.skin
			return "Plot skin "..G.SkinById[e.skin].name.." unlocked and applied."
		end
		if e.upgrade then p.items[e.upgrade]-=1 end
		collect(p,e.item,e.amount)
		return "Bought "..(if e.amount>1 then e.amount.." " else "")..name(e.item).." for "..costText(e.cost).."."
	end
	local function visitorOf(g,item)
		local id=tonumber(item)
		for index,v in ipairs(g.visitors) do if v.id==id then return index,v end end
		return nil
	end
	local function accept(p,g,item)
		local index,v=visitorOf(g,item)
		if not v then return "That visitor has already left." end
		for id,n in pairs(v.wants) do
			if (p.items[id] or 0)<n then return G.VisitorById[v.npc].name.." wants "..n.." "..name(id).." (you have "..(p.items[id] or 0)..")." end
		end
		for id,n in pairs(v.wants) do p.items[id]-=n end
		table.remove(g.visitors,index)
		p.coins+=v.coins
		collect(p,G.MARK,v.marks)
		for id,n in pairs(v.items) do collect(p,id,n) end
		grantXp(p,"Farming",v.xp)
		Garden.addXp(p,g,v.gxp)
		g.served+=1
		p.started=true
		local extra={}
		for id,n in pairs(v.items) do table.insert(extra,"+"..n.." "..name(id)) end
		table.sort(extra)
		return G.VisitorById[v.npc].name.." is delighted!   ·   +"..v.coins.." coins, +"..v.marks.." Verdant Marks, +"..v.gxp.." garden XP"
			..(if #extra>0 then ", "..table.concat(extra,", ") else "")
	end
	local function feed(p,g,item)
		if G.level(g.xp)<G.COMPOSTER_LEVEL then return "The composter opens at garden level "..G.COMPOSTER_LEVEL.."." end
		local id,count
		if validId(item) then id,count=string.match(item,"^(%w+):(%d+)$") end
		if not id then id=item end
		local value=validId(id) and G.organic(id) or 0
		if value<=0 then return "The composter only takes crops and organic matter." end
		if count and (tonumber(count) or 0)<1 then return "Choose at least 1 "..name(id).." to compost." end
		local c=g.composter
		local room=math.floor((G.matterCap(c.upgrade)-c.matter)/value)
		local n=math.min(tonumber(count) or math.huge,p.items[id] or 0,room)
		if (p.items[id] or 0)<1 then return "You have no "..name(id).."." end
		if n<1 then return "The composter is full." end
		if c.matter<G.COMPOST_MATTER then c.at=os.time() end
		p.items[id]-=n
		c.matter+=n*value
		return "Composted "..n.." "..name(id).."   ·   +"..(n*value).." matter ("..c.matter.."/"..G.matterCap(c.upgrade)..")"
	end
	local function claim(p,g)
		local c=g.composter
		if c.out<1 and c.dust<1 then return "Nothing in the composter yet." end
		local out,dust=c.out,c.dust
		if out>0 then collect(p,G.COMPOST,out) end
		if dust>0 then collect(p,G.DUST,dust) end
		c.out,c.dust=0,0
		return "Collected "..out.." "..name(G.COMPOST)..(if dust>0 then " and "..dust.." "..name(G.DUST) else "").."."
	end
	local function upgrade(p,g)
		if G.level(g.xp)<G.COMPOSTER_LEVEL then return "The composter opens at garden level "..G.COMPOSTER_LEVEL.."." end
		local c=g.composter
		local up=G.ComposterUpgrades[c.upgrade+1]
		if not up then return "The composter is fully upgraded." end
		if (p.items[G.DUST] or 0)<up.dust or (p.items[G.MARK] or 0)<up.marks then
			return "Upgrade "..(c.upgrade+1).." costs "..up.dust.." "..name(G.DUST).." and "..up.marks.." "..name(G.MARK).."."
		end
		p.items[G.DUST]-=up.dust
		p.items[G.MARK]-=up.marks
		c.upgrade+=1
		return "Composter upgraded to tier "..c.upgrade.."   ·   a Compost every "..span(G.composterInterval(c.upgrade))
	end
	local act
	-- Garden verbs (and world prompts) carry any pending news in their message;
	-- otherwise the G.TICK loop tells it. Other snapshots leave it pending.
	function Garden.action(player,p,verb,item,prompt)
		local message=act(player,p,verb,item,prompt)
		local news=Garden.takeNews(p)
		if news~="" then message=(if message and message~="" then message.."   ·   " else "")..news end
		return message
	end
	function act(player,p,verb,item,prompt)
		local now=os.time()
		local g=Garden.refresh(p,now)
		if verb=="gardenOpen" then
			local ripe=0
			for _,plot in ipairs(g.plots) do if G.ripe(plot) then ripe+=1 end end
			return "Verdant Garden   ·   level "..G.level(g.xp).."   ·   "..ripe.." ripe   ·   "..#g.visitors.." visitor"..(if #g.visitors==1 then "" else "s")
		elseif verb=="compost" then return feed(p,g,item)
		elseif verb=="compostClaim" then return claim(p,g)
		elseif verb=="composterUpgrade" then return upgrade(p,g)
		elseif verb=="visitorAccept" then return accept(p,g,item)
		elseif verb=="visitorDecline" then
			local index,v=visitorOf(g,item)
			if not v then return "That visitor has already left." end
			table.remove(g.visitors,index)
			return G.VisitorById[v.npc].name.." wanders off."
		elseif verb=="gardenBuy" then return buy(p,g,item)
		elseif verb=="gardenSkin" then
			if not (validId(item) and g.skins[item]) then return "Unlock that skin in the garden shop first." end
			g.skin=item
			return "Plot skin set to "..G.SkinById[item].name.."."
		end
		local unlocked=G.plotCount(G.level(g.xp),farming(p))
		if (verb=="harvestPlot" or verb=="waterPlot") and item=="all" then
			local list,count={},0
			for i=1,unlocked do
				local plot=g.plots[i]
				if verb=="harvestPlot" and G.ripe(plot) then table.insert(list,i)
				elseif verb=="waterPlot" and plot.crop and water(g,i,plot,now)==nil then count+=1 end
			end
			if verb=="waterPlot" then return if count>0 then "Watered "..count.." plot"..(if count==1 then "" else "s").."   ·   +"..math.floor(G.WATER_BOOST*100).."% growth for "..span(G.WATER_SECONDS) else "Nothing needs water right now." end
			if #list==0 then return "Nothing is ripe yet." end
			return harvestAll(p,g,now,list)
		end
		local id,seed
		if verb=="plant" then
			if validId(item) then id,seed=string.match(item,"^(%d+):(%w+)$") end
			if not id then return "Choose a plot and a seed." end
		else id=item end
		local i,plot=plotOf(p,g,id)
		if not i then return plot end
		if verb=="plant" then return plant(p,g,i,plot,seed,now,true)
		elseif verb=="harvestPlot" then
			if plot.dead then return "Plot "..i.."'s crop withered. Clear it to replant." end
			if not G.ripe(plot) then return if plot.crop then "Plot "..i.." is not ripe yet." else "Plot "..i.." is empty." end
			return harvestAll(p,g,now,{i})
		elseif verb=="waterPlot" then
			return water(g,i,plot,now) or ("Watered plot "..i.."   ·   +"..math.floor(G.WATER_BOOST*100).."% growth for "..span(G.WATER_SECONDS))
		elseif verb=="fertilise" then return fertilise(p,i,plot)
		elseif verb=="treatPlot" then return treat(p,i,plot,now)
		elseif verb=="clearPest" then return clearPest(p,g,i,plot)
		elseif verb=="clearPlot" then
			if not plot.crop then return "Plot "..i.." is already clear." end
			local what=if plot.dead then "withered "..name(plot.crop) else name(plot.crop)
			g.plots[i]={}
			return "Cleared the "..what.." from plot "..i.."."
		elseif verb=="gardenPlot" then
			-- One world prompt per plot: the most useful action for its state.
			if plot.pest then return clearPest(p,g,i,plot) end
			if plot.dead then g.plots[i]={} return "Cleared the withered crop from plot "..i.."." end
			if plot.sick then return treat(p,i,plot,now) end
			if G.ripe(plot) then return harvestAll(p,g,now,{i}) end
			if not plot.crop then
				local c=G.autoSeed(p.items,farming(p),g.lastSeed)
				if not c then
					for seed in pairs(G.MarkSeeds) do
						if (p.items[seed] or 0)>0 then return "Choose a seed in the garden ledger first: seeds bought with Verdant Marks are only planted when you pick them." end
					end
					return "No seeds to plant. Open the garden ledger to buy some."
				end
				return plant(p,g,i,plot,c.seed,now)
			end
			local wet=water(g,i,plot,now)
			if wet==nil then return "Watered plot "..i.."   ·   +"..math.floor(G.WATER_BOOST*100).."% growth for "..span(G.WATER_SECONDS) end
			return name(plot.crop).." · "..G.STAGE_NAMES[G.stage(plot)].."   ·   ripe in "..span(G.timeLeft(plot,now,Garden.ctx(p)))
		end
		return "Unknown action."
	end
	-- Snapshot key `garden`.
	function Garden.state(player,p)
		local now=os.time()
		local g,ctx=Garden.refresh(p,now)
		local fl=farming(p)
		local unlocked=G.plotCount(ctx.level,fl)
		local plots={}
		for i=1,G.MAX_PLOTS do
			local plot=g.plots[i]
			local c=G.CropById[plot.crop]
			plots[i]={index=i,unlocked=i<=unlocked,crop=plot.crop,stage=G.stage(plot),ripe=G.ripe(plot),remaining=G.timeLeft(plot,now,ctx),
				fraction=if c then math.min(1,(plot.grown or 0)/c.grow) else 0,watered=math.max(0,(plot.water or 0)-now),
				compost=plot.compost==true,treated=plot.treated==true,sick=plot.sick~=nil and not plot.dead,dead=plot.dead==true,
				pest=if plot.pest then G.Pests[plot.pest].id else nil,
				deathIn=if plot.sick and not plot.dead then math.max(0,plot.sick+G.DEATH_SECONDS-now) else nil}
		end
		local milestones={}
		for _,c in ipairs(G.Crops) do
			local n=g.harvested[c.id] or 0
			local tier=G.milestoneTier(c.id,n)
			milestones[c.id]={count=n,tier=tier,nextAt=G.milestoneThreshold(c.id,tier+1),fortune=tier*G.MILESTONE_CROP_FORTUNE}
		end
		local cmp=g.composter
		local interval=G.composterInterval(cmp.upgrade)
		local working=ctx.level>=G.COMPOSTER_LEVEL and cmp.matter>=G.COMPOST_MATTER and cmp.out<G.COMPOST_OUT_CAP
		local visitors={}
		for _,v in ipairs(g.visitors) do
			table.insert(visitors,{id=v.id,npc=v.npc,wants=table.clone(v.wants),order=table.clone(v.order),coins=v.coins,marks=v.marks,gxp=v.gxp,xp=v.xp,items=table.clone(v.items)})
		end
		local owned={}
		for _,e in ipairs(G.Shop) do
			if e.kind=="item" and e.unique and shopOwned(p,e.item) then owned[e.id]=true end
		end
		local lvl,floor,ceiling=G.progress(g.xp)
		local _,tiers=G.milestonePerk(g.harvested)
		return {level=lvl,xp=g.xp,floor=floor,nextAt=ceiling,plots=plots,unlocked=unlocked,maxPlots=G.MAX_PLOTS,nextPlot=G.nextPlotUnlock(lvl,fl),
			milestones=milestones,milestoneTiers=tiers,
			composter={unlocked=ctx.level>=G.COMPOSTER_LEVEL,matter=cmp.matter,cap=G.matterCap(cmp.upgrade),out=cmp.out,dust=cmp.dust,upgrade=cmp.upgrade,
				interval=interval,nextIn=if working then math.max(0,cmp.at+interval-now) else nil},
			visitors=visitors,visitorCap=G.visitorCap(lvl),nextVisitorIn=if #g.visitors<G.visitorCap(lvl) then math.max(0,g.nextVisitor-now) else nil,
			served=g.served,skin=g.skin,skins=table.clone(g.skins),owned=owned,lastSeed=g.lastSeed,rate=G.rate({},ctx,false),setActive=ctx.set,serverTime=now}
	end
	task.spawn(function()
		while task.wait(G.TICK) do
			local live={}
			for _,p in pairs(profiles) do if type(p.garden)=="table" then live[p.garden]=true end end
			for g in pairs(refreshedAt) do if not live[g] then refreshedAt[g]=nil; pending[g]=nil end end
			for g in pairs(pending) do if not live[g] then pending[g]=nil end end
			for player,p in pairs(profiles) do
				if player.Parent then
					local ok,news=pcall(function() Garden.apply(player,p) return Garden.takeNews(p) end)
					if ok and news~="" then update:FireClient(player,snapshot(player,news)) end
				end
			end
		end
	end)
end
-- End Verdant Garden block.

------------------------------------------------------------------------------
-- Pets depth (Data.PetDepth): held items, Pet Candy, Tier Boost, the Roost
-- (timed rarity upgrades), its shop and the ability hooks other systems call.
-- Verbs (item <= 64 chars). A pet is named "index:speciesId" (index = position
-- in p.pets, 1-based); the server checks p.pets[index].id == speciesId so a
-- roster that shifted (Roost, adoption) never hits the wrong pet. A bare index
-- is refused.
--   petItem "index:speciesId:itemId" equip a held item (old one returns to the
--     satchel); "index:speciesId:" or "index:speciesId:none" takes it off
--   petCandy "index:speciesId:PetCandy|StarlitCandy" (+XP, PD.CANDY_MAX uses per pet)
--   petTierBoost "index:speciesId" spends an Ascendant Prism: +1 rarity tier at once
--   petUpgrade "index:speciesId" hands the pet to the Roost: coins + materials, os.time timer
--   petClaim collects it once the timer is done (exactly once; refused while the
--     roster is full); petCancel takes it back early (no refund), and once the
--     timer is done it claims instead (a finished upgrade is never thrown away)
--   petShop "itemId" buys from the Roost keeper (PD.Shop)
-- Profile: pet.rarity/item/candy, p.petUpgrade={pet,from,to,ends}, p.petTamingCarry.
-- Player attribute ActivePet = "speciesId:rarity:level" or "" (pets.client.lua).
------------------------------------------------------------------------------
do
	local PD=Data.PetDepth
	Pets.verbs={petItem=true,petCandy=true,petTierBoost=true,petUpgrade=true,petClaim=true,petCancel=true,petShop=true}
	local function petAt(p,raw,species)
		local index=tonumber(raw)
		if not index or index%1~=0 or tostring(index)~=raw then return nil end
		local pet=p.pets[index]
		if type(pet)~="table" or not Data.PetById[pet.id] or pet.id~=species then return nil end
		return pet,Data.PetById[pet.id],index
	end
	-- Garden growth reads the summoned pet: advance the garden to now before the
	-- summoned pet (or its held item, level, rarity) changes.
	function Pets.gardenSync(p)
		if type(p.garden)=="table" and Garden.refresh then Garden.refresh(p,os.time()) end
	end
	local function petName(pet,def) return Progression.petRarity(pet).." "..def.name end
	-- Remove p.pets[index], keeping the active pointer on the same pet.
	local function takePet(p,index)
		local pet=table.remove(p.pets,index)
		if p.activePet==index then p.activePet=nil
		elseif p.activePet and p.activePet>index then p.activePet-=1 end
		return pet
	end
	local function costText(cost)
		local parts={}
		if cost.coins>0 then table.insert(parts,cost.coins.." coins") end
		for id,n in pairs(cost.items) do table.insert(parts,n.." "..(Data.Items[id] and Data.Items[id].name or id)) end
		table.sort(parts)
		return table.concat(parts,", ")
	end
	local function span(seconds)
		seconds=math.max(0,math.floor(seconds))
		if seconds>=3600 then return math.floor(seconds/3600).."h "..math.floor(seconds%3600/60).."m" end
		if seconds>=60 then return math.floor(seconds/60).."m "..(seconds%60).."s" end
		return seconds.."s"
	end
	Pets.span=span
	function Pets.action(player,p,verb,item)
		if verb=="petShop" then
			-- §31 shop quantities: "Item[:qty]" (1..Data.Features.Shop.MAX_LOTS, same unit price).
			local id,qty=Data.Features.splitQty(item,1)
			local entry=id and validId(id) and PD.ShopByItem[id]
			if not entry then return "The Roost keeper does not sell that." end
			local price=entry.coins*qty
			local name=(if qty>1 then qty.."× " else "")..Data.Items[id].name
			local stockKey=Data.Systems.Stock.key("roost",id) -- §33 per-player daily stock
			local stockProblem=Systems.stockCheck(p,stockKey,qty,Data.Items[id].name)
			if stockProblem then return stockProblem end
			if p.coins<price then return "You need "..price.." coins for "..name.."." end
			p.coins-=price
			p.items[id]=(p.items[id] or 0)+qty -- bought, not collected (no collection / log / museum credit)
			Systems.stockTake(p,stockKey,qty)
			return "Bought "..name.." for "..price.." coins."
		elseif verb=="petClaim" or (verb=="petCancel" and p.petUpgrade and os.time()>=p.petUpgrade.ends) then
			local job=p.petUpgrade
			if not job then return "No pet is waiting at the Roost." end
			if os.time()<job.ends then return "The Roost needs "..span(job.ends-os.time()).." more." end
			if #p.pets>=MAX_PETS then return "Your pet menu is full ("..MAX_PETS.."). Release a pet, then claim." end
			p.petUpgrade=nil
			local def=Data.PetById[job.pet.id]
			Progression.petSetRarity(job.pet,job.to)
			table.insert(p.pets,job.pet)
			grantXp(p,"Taming",200*PD.rank(job.to))
			return "Your "..def.name.." returns "..job.to.."! (Lv "..job.pet.level..")"
		elseif verb=="petCancel" then
			local job=p.petUpgrade
			if not job then return "No pet is waiting at the Roost." end
			if #p.pets>=MAX_PETS then return "Your pet menu is full." end
			p.petUpgrade=nil
			table.insert(p.pets,job.pet)
			return "You take your "..Data.PetById[job.pet.id].name.." home. The fee is not refunded."
		end
		local raw,species,rest=nil,nil,nil
		if validId(item) then
			raw,species,rest=string.match(item,"^(%d+):(%w+):(.*)$")
			if not raw then raw,species=string.match(item,"^(%d+):(%w+)$"); rest=if raw then "" else nil end
		end
		local pet,def,index=nil,nil,nil
		if raw then pet,def,index=petAt(p,raw,species) end
		if not pet then
			local moved=raw and Data.PetById[species] and type(p.pets[tonumber(raw)])=="table"
			return if moved then "That pet moved in your roster. Choose it again." else "Choose one of your pets."
		end
		local takesArg=verb=="petItem" or verb=="petCandy"
		if takesArg~=(string.find(item,"^%d+:%w+:")~=nil) then return "Choose one of your pets." end
		if p.activePet==index then Pets.gardenSync(p) end
		if verb=="petItem" then
			if rest=="" or rest=="none" then
				if not pet.item then return def.name.." holds nothing." end
				local old=pet.item
				pet.item=nil
				p.items[old]=(p.items[old] or 0)+1
				return def.name.." hands back the "..Data.Items[old].name.."."
			end
			local held=PD.held(rest)
			if not held then return "Choose a pet held item." end
			if pet.item==rest then return def.name.." already holds "..held.name.."." end
			if (p.items[rest] or 0)<1 then return "You do not own "..held.name.."." end
			p.items[rest]-=1
			if pet.item then p.items[pet.item]=(p.items[pet.item] or 0)+1 end
			pet.item=rest
			return def.name.." now holds "..held.name..": "..held.text.."."
		elseif verb=="petCandy" then
			local candy=PD.Candies[rest]
			if not candy then return "Choose a Pet Candy to feed." end
			if (p.items[rest] or 0)<1 then return "You have no "..Data.Items[rest].name.."." end
			if (pet.candy or 0)>=PD.CANDY_MAX then return def.name.." has eaten all "..PD.CANDY_MAX.." candies it ever will." end
			if pet.level>=Data.PET_MAX_LEVEL then return def.name.." is already level "..Data.PET_MAX_LEVEL.."." end
			p.items[rest]-=1
			pet.candy=(pet.candy or 0)+1
			local gained=Progression.addXpToPet(pet,candy.xp)
			return def.name.." enjoys the "..Data.Items[rest].name.."! +"..candy.xp.." pet XP"..(if gained>0 then " · Lv "..pet.level else "").." ("..pet.candy.."/"..PD.CANDY_MAX.." candies)"
		elseif verb=="petTierBoost" then
			local to=PD.nextRarity(Progression.petRarity(pet))
			if not to then return def.name.." is already "..PD.MAX_RARITY.."." end
			if (p.items.AscendantPrism or 0)<1 then return "You need an Ascendant Prism." end
			p.items.AscendantPrism-=1
			Progression.petSetRarity(pet,to)
			return "The prism flares: your "..def.name.." is now "..to.."! (Lv "..pet.level..")"
		elseif verb=="petUpgrade" then
			if p.petUpgrade then return "The Roost is already caring for your "..Data.PetById[p.petUpgrade.pet.id].name.."." end
			local from=Progression.petRarity(pet)
			local cost=PD.upgradeCost(def,from)
			if not cost then return def.name.." is already "..PD.MAX_RARITY.."." end
			if p.coins<cost.coins then return "The Roost asks "..costText(cost).."." end
			for id,n in pairs(cost.items) do
				if (p.items[id] or 0)<n then return "The Roost asks "..costText(cost)..". Missing "..(n-(p.items[id] or 0)).." "..Data.Items[id].name.."." end
			end
			spend(p,cost.items)
			p.coins-=cost.coins
			takePet(p,index)
			pet.kin=nil -- §41 QC L3: a pet at the Roost is untethered
			p.petUpgrade={pet=pet,from=from,to=cost.to,ends=os.time()+cost.seconds}
			return PD.KEEPER.." takes your "..petName(pet,def)..". It returns "..cost.to.." in "..span(cost.seconds).."."
		end
		return "Unknown pet action."
	end
	-- Ability hooks ---------------------------------------------------------------
	-- % bonus vs a monster's slayer family (coins, slayer progress, Magic Find).
	function Pets.familyBonus(p,monster)
		local line=type(monster)=="table" and monster.slayer
		return line and (Progression.petEffects(p).family[line] or 0) or 0
	end
	-- Doubled harvests roll inside Progression.gatherYieldMult (max with mastery).
	-- Extra craft: only stackable outputs (materials, consumables and pet candy,
	-- which is used up when fed); armour, weapons, accessories, held pet items
	-- and other one-of-a-kind gear never duplicate, even from a repeatable recipe.
	function Pets.craftStackable(recipe)
		local def=type(recipe)=="table" and Data.Items[recipe.output]
		if not def then return false end
		return def.kind=="material" or def.kind=="consumable" or (def.kind=="petitem" and def.petItem=="candy")
	end
	function Pets.craftExtra(p,recipe)
		if not Pets.craftStackable(recipe) then return false end
		local chance=Progression.petEffects(p).craft[recipe.skill] or 0
		return chance>0 and roll()*100<chance
	end
	-- Taming XP share of pet XP earned from skills (fractions carried).
	function Pets.tamingShare(p,petGain)
		local carry=(tonumber(p.petTamingCarry) or 0)+petGain*PD.TAMING_SHARE
		local whole=math.floor(carry)
		p.petTamingCarry=carry-whole
		if whole>0 then grantXp(p,"Taming",whole) end
	end
	-- True when the player already has the species anywhere: an unadopted pet
	-- item, the roster, or the Roost.
	function Pets.ownsSpecies(p,speciesId)
		local def=Data.PetById[speciesId]
		if def and (p.items[def.id.."Pet"] or 0)>0 then return true end
		for _,pet in ipairs(p.pets or {}) do if type(pet)=="table" and pet.id==speciesId then return true end end
		local job=p.petUpgrade
		return type(job)=="table" and type(job.pet)=="table" and job.pet.id==speciesId
	end
	-- Skilling pets: one roll per SKILL_PET_STEP XP banked in a skill that has a pet
	-- (~1 per PD.SKILL_PET_XP XP). Rule: a skilling pet drops only while the player
	-- has none of that species (item, roster or Roost), so each species is one
	-- drop per player unless it was sold or traded away; the banked XP is still
	-- spent while a copy is owned, so owning one never stores up rolls.
	function Pets.skillRoll(p,skill,amount)
		local itemId=PD.SkillPets[skill]
		if not itemId then return end
		p.petSkillXp=type(p.petSkillXp)=="table" and p.petSkillXp or {}
		local banked=(tonumber(p.petSkillXp[skill]) or 0)+amount
		local step=PD.SKILL_PET_STEP
		if banked<step then p.petSkillXp[skill]=banked return end
		local rolls=math.min(10,math.floor(banked/step))
		p.petSkillXp[skill]=banked-rolls*step
		if Pets.ownsSpecies(p,Data.Items[itemId].pet) then return end
		local luck=Progression.computeStats(p,os.time()).petLuck
		for _=1,rolls do
			if roll()<PD.skillPetChance(step,luck) then
				p.items[itemId]=(p.items[itemId] or 0)+1
				note(p,"A "..Data.Items[itemId].name.." follows you home from your "..skill.." work!")
				return
			end
		end
	end
	-- Snapshot rows ---------------------------------------------------------------
	function Pets.row(p,pet,index,now)
		local def=Data.PetById[pet.id]
		local lvl=Progression.petLevel(pet)
		local rarity=Progression.petRarity(pet)
		local cost=PD.upgradeCost(def,rarity)
		return {id=pet.id,level=lvl,xp=pet.xp or 0,next=if lvl<Data.PET_MAX_LEVEL then Data.petXpToNext(lvl,rarity) else nil,active=index~=nil and p.activePet==index,
			rarity=rarity,item=pet.item,candy=pet.candy or 0,candyMax=PD.CANDY_MAX,abilities=PD.abilityView(def,lvl,rarity),
			stats=Progression.petStats(p,pet,def),totalXp=PD.totalXp(lvl,pet.xp,rarity),upgrade=cost}
	end
	function Pets.view(p,now)
		local job=p.petUpgrade
		local tl=Progression.tamingLevel(p)
		return {upgrade=job and {id=job.pet.id,level=job.pet.level,from=job.from,to=job.to,ends=job.ends,remaining=math.max(0,job.ends-now),ready=now>=job.ends} or nil,
			taming={level=tl,xpBonus=math.floor(PD.tamingXpBonus(tl)*100+0.5),statBonus=PD.tamingStatBonus(tl)*100}}
	end
	function Pets.attribute(p)
		local pet,def=Progression.activePet(p)
		return if pet then PD.attribute(def.id,Progression.petRarity(pet),pet.level) else ""
	end
	-- Migration: explicit rarity for older pets, integer level/xp/candy, valid held
	-- items (unknown ones dropped), a sane Roost job (bad timer: pet returned,
	-- even past MAX_PETS).
	local function cleanPet(pet)
		local def=Data.PetById[pet.id]
		if not PD.validRarity(pet.rarity) then pet.rarity=def.rarity end
		pet.level=PD.clampLevel(pet.level)
		local xp=tonumber(pet.xp) or 0
		if xp~=xp or xp<0 then xp=0 end
		local need=Data.petXpToNext(pet.level,pet.rarity)
		pet.xp=if pet.level>=Data.PET_MAX_LEVEL then 0 else math.min(xp,need-1)
		if pet.item~=nil and not PD.held(pet.item) then pet.item=nil end
		local candy=tonumber(pet.candy)
		pet.candy=if candy and candy==candy then math.clamp(math.floor(candy),0,PD.CANDY_MAX) else nil
		if pet.candy==0 then pet.candy=nil end
	end
	function Pets.migrate(profile)
		for _,pet in ipairs(profile.pets) do cleanPet(pet) end
		local job=profile.petUpgrade
		if job~=nil then
			local valid=type(job)=="table" and type(job.pet)=="table" and type(job.pet.id)=="string" and Data.PetById[job.pet.id]~=nil
			if not valid then profile.petUpgrade=nil
			else
				cleanPet(job.pet)
				local ends=tonumber(job.ends)
				if PD.validRarity(job.to) and PD.rank(job.to)==PD.rank(job.pet.rarity)+1 and ends and ends==ends then
					job.from,job.ends=job.pet.rarity,math.floor(ends)
				else
					-- Never delete a pet: it returns even past MAX_PETS (adoption and
					-- claims stay refused until the roster is back under the cap).
					profile.petUpgrade=nil
					table.insert(profile.pets,job.pet)
				end
			end
		end
		local carry=tonumber(profile.petTamingCarry)
		profile.petTamingCarry=if carry and carry==carry and carry>0 and carry<1 then carry else nil
		if profile.petSkillXp~=nil then
			local clean={}
			if type(profile.petSkillXp)=="table" then
				for skill,n in pairs(profile.petSkillXp) do
					if PD.SkillPets[skill] and type(n)=="number" and n==n and n>0 then clean[skill]=math.min(n,PD.SKILL_PET_STEP) end
				end
			end
			profile.petSkillXp=clean
		end
	end
end
-- End Pets depth block.

local exchangeBusy={}
------------------------------------------------------------------------------
-- Endgame (Endgame team): the Sovereign Altar verb and world boss rewards.
--   bossSigil (prompt IsleAction, IsleItem = boss id, IsleRegion gate): needs a
--     Crown Sigil; combat.server.lua's ServerStorage.IsleWorldBoss accepts the
--     placement first ({ok, reason, count, needed}), then the sigil is spent.
--   bridge "worldBoss" {boss, tier, rank, share, damage, sigils, fight}: pays a
--     credited contributor once per fight (journal in the region's gate, else
--     reason "region"; not live: reason "sync" and combat resends): coins and
--     Sovereign Essence scaled by share, then Data.Endgame.bossRewards drops
--     rolled with Magic Find / Pet Luck (Progression.rollDrops), bestiary +1.
--   bridge "worldBossRefund" / shutdown drain: unspent altar sigils (below).
------------------------------------------------------------------------------
local Endgame={verbs={bossSigil=true},paid={},paidCount=0} -- paid["boss:fight:userId"]=os.time()
do
	local E=Data.Endgame
	local SIGIL_TEXT={full="The altar already holds every sigil.",mine="You have placed all the sigils one wayfarer may.",
		active="The Sovereign is already awake.",boss="This altar is silent."}
	function Endgame.action(player,p,verb,item)
		if verb~="bossSigil" then return "Unknown action." end
		local def=E.boss(item)
		if not def or def.summon~="altar" then return "This altar is silent." end
		local sigil="CrownSigil"
		if (p.items[sigil] or 0)<1 then return "You need a Crown Sigil (Glyphcraft 85) to place in the altar." end
		local fn=ServerStorage:FindFirstChild("IsleWorldBoss")
		if not fn then return "The altar stirs, but nothing answers yet." end
		local ok,reply=pcall(fn.Invoke,fn,"sigil",player,item)
		if not ok or type(reply)~="table" then return "The altar flickers. Try again shortly." end
		if not reply.ok then return SIGIL_TEXT[reply.reason] or "The altar refuses the sigil." end
		spend(p,{[sigil]=1})
		p.started=true
		if reply.reason=="ready" then return "The last sigil blazes! "..def.name.." awakens!" end
		return "Sigil placed ("..tostring(reply.count).."/"..tostring(reply.needed)..")."
	end
	function Endgame.reward(player,p,payload)
		local def=E.boss(payload.boss)
		local tier=type(payload.tier)=="string" and E.TierById[payload.tier]
		local rank=tonumber(payload.rank)
		if not def or not tier or not rank or rank<1 or rank%1~=0 then return {ok=false,reason="invalid"} end
		-- Credit needs the region gate too (no noclip alts below Combat 60 / the quest).
		if not regionAllowed(p,def.region or E.REGION) then return {ok=false,reason="region"} end
		-- Once per fight per journal (keys pruned after an hour).
		local key=payload.boss..":"..tostring(payload.fight)..":"..tostring(player.UserId)
		if Endgame.paid[key] then return {ok=false,reason="paid"} end
		local now=os.time()
		if Endgame.paidCount>=500 then
			Endgame.paidCount=0
			for k,at in pairs(Endgame.paid) do if now-at>3600 then Endgame.paid[k]=nil else Endgame.paidCount+=1 end end
		end
		Endgame.paid[key]=now
		Endgame.paidCount+=1
		local plan=E.bossRewards(payload.boss,tier.id,rank,math.clamp(math.floor(tonumber(payload.sigils) or 0),0,E.ALTAR_PER_PLAYER),payload.share)
		local stats=Progression.computeStats(p,os.time())
		local drops=Progression.rollDrops(plan.drops,stats.magicFind+(if Feats.bossMagicFind then Feats.bossMagicFind(p) else 0),roll,stats.petLuck) -- §45 boss-loot perk
		for id,n in pairs(plan.items) do drops[id]=(drops[id] or 0)+n end
		for id,n in pairs(drops) do pickup(p,id,n) end
		p.coins+=plan.coins
		p.bestiary[payload.boss]=(p.bestiary[payload.boss] or 0)+1
		if Feats.record then Feats.record(player,p,{source="world",id=key,boss=payload.boss,rank=rank,share=plan.share,seconds=tonumber(payload.seconds)}) end -- §45
		if Crypts.wear then Crypts.wear(player,p,Data.Crypts.WEAR.boss) end -- §60 QC L3
		p.started=true
		local share=math.floor(plan.share*1000+0.5)/10
		return {ok=true,drops=drops,coins=plan.coins,tier=tier.id,
			message=def.short.." felled • #"..rank.." · "..share.."% · "..tier.name.." • +"..plan.coins.." coins"..dropText(drops)}
	end
	-- Unspent altar sigils: combat bridge "worldBossRefund" {boss, userId,
	-- sigils, reason} (failed summon, departure before anyone struck the boss)
	-- and the shutdown drain. A live journal on this server gets them at once;
	-- one still syncing keeps them as profile.sigilRefund; an offline journal
	-- has sigilRefund written into its save once no server holds its lease
	-- (retried for OFFLINE_WINDOW s). sigilRefund is applied on the next join,
	-- bounded by Data.Endgame.REFUND_CAP.
	local SIGIL="CrownSigil"
	Endgame.offline={} -- [userId]={n, deadline} refunds still to write
	Endgame.OFFLINE_RETRY,Endgame.OFFLINE_WINDOW=30,900
	local function journalOf(uid)
		for player,p in pairs(profiles) do if player.UserId==uid then return player,p end end
		return nil,nil
	end
	local function plural(n) return n.." unspent Crown Sigil"..(if n==1 then "" else "s") end
	function Endgame.credit(uid,n)
		local player,p=journalOf(uid)
		if not p then return nil end
		if live(player) then
			p.items[SIGIL]=(p.items[SIGIL] or 0)+n
			if player.Parent then update:FireClient(player,snapshot(player,"The Sovereign Altar returns "..plural(n)..".")) end
			return "items"
		end
		p.sigilRefund=math.min(E.REFUND_CAP,math.max(0,math.floor(tonumber(p.sigilRefund) or 0))+n)
		return "profile"
	end
	-- One write into a saved journal nobody holds. true = settled (written, or no journal).
	function Endgame.writeOffline(uid,n)
		if not store then return true end
		local done=false
		local ok=pcall(function()
			store:UpdateAsync("p"..uid,function(old)
				done=false
				if type(old)~="table" or type(old.profile)~="table" then done=true; return nil end
				if old.owner~="" and (tonumber(old.expires) or 0)>os.time() then return nil end
				old.profile.sigilRefund=math.min(E.REFUND_CAP,math.max(0,math.floor(tonumber(old.profile.sigilRefund) or 0))+n)
				done=true
				return old
			end)
		end)
		return ok and done
	end
	function Endgame.queueOffline(uid,n)
		local job=Endgame.offline[uid]
		if job then job.n=math.min(E.REFUND_CAP,job.n+n); return end
		job={n=n,deadline=os.time()+Endgame.OFFLINE_WINDOW}
		Endgame.offline[uid]=job
		task.spawn(function()
			while Endgame.offline[uid]==job do
				local n2=job.n
				local settled=Endgame.credit(uid,n2)~=nil or Endgame.writeOffline(uid,n2)
				if settled then
					job.n-=n2
					if job.n<=0 then Endgame.offline[uid]=nil; break end
				elseif os.time()>job.deadline then
					Endgame.offline[uid]=nil
					break
				end
				task.wait(Endgame.OFFLINE_RETRY)
			end
		end)
	end
	function Endgame.refund(payload,shutdown)
		local uid=tonumber(payload.userId)
		local n=math.floor(tonumber(payload.sigils) or 0)
		if not uid or uid%1~=0 or uid<=0 or n<1 then return {ok=false,reason="invalid"} end
		n=math.min(n,E.ALTAR_PER_PLAYER)
		local mode=Endgame.credit(uid,n)
		if mode then return {ok=true,mode=mode} end
		if shutdown then
			for _=1,2 do if Endgame.writeOffline(uid,n) then return {ok=true,mode="saved"} end end
			return {ok=false,reason="busy"}
		end
		Endgame.queueOffline(uid,n)
		return {ok=true,mode="pending"}
	end
	-- Shutdown: combat empties its altars (IsleWorldBoss "drain") and every
	-- placer is refunded before the journals save.
	function Endgame.drain()
		local fn=ServerStorage:FindFirstChild("IsleWorldBoss")
		if not fn then return 0 end
		local ok,list=pcall(fn.Invoke,fn,"drain")
		if not ok or type(list)~="table" then return 0 end
		local n=0
		for _,e in ipairs(list) do
			if type(e)=="table" and Endgame.refund(e,true).ok then n+=1 end
		end
		return n
	end
	applySigilRefund=function(_,p)
		local n=math.floor(tonumber(p.sigilRefund) or 0)
		p.sigilRefund=nil
		if n<=0 then return nil end
		n=math.min(n,E.REFUND_CAP)
		p.items[SIGIL]=(p.items[SIGIL] or 0)+n
		return "The Sovereign Altar returned "..plural(n).."."
	end
end
------------------------------------------------------------------------------
-- Lairs (Bossing team). Rules and data: Data.Lairs (shared/GameData.lua);
-- instances: lairs.server.lua (ServerStorage.IsleLairs); creatures:
-- combat.server.lua Lairs section. docs/DEPTH-CONTRACT.md §25.
--   lairEnter "<boss>" (altar prompt only, IsleRegion gate): Combat level,
--     region, coins (the entry fee), not busy in a dungeon run / minigame /
--     another lair; IsleLairs "enter" opens an instance (or joins a crewmate's
--     during its warmup) synchronously, then the fee is spent. Lairs.entered
--     [userId] = {fight, boss, fee, at} is the only key a reward can match.
--   lairLeave (arena exit prompt): forfeits the fight (IsleLairs "leave").
--   bridge "lair" {action = "kill", boss, fight, seconds, party, share}: once
--     per fight per journal: coin roll + LR.Loot via Progression.rollDrops
--     (Magic Find / Pet Luck) through collect() (Collection Log: tab Lairs),
--     kill count, personal best and uniques (LR.record). Not live -> "sync"
--     (lairs.server.lua resends). {action = "end", result} closes the entry
--     (a "died" result counts a death); {action = "refund"} returns the fee
--     when the arena or boss could not be built (never after a reward).
-- Profile p.lairs (LR.migrate); snapshot key lairs = {kc, pb, pbParty, got,
-- deaths, log, active}.
------------------------------------------------------------------------------
do
	local LR=Data.Lairs
	Lairs.entered={} -- [userId]={fight,boss,fee,at,paid,refunded}
	Lairs.closed={} -- [userId]={fight,refund}: entries closed by UserId while the member was offline
	Lairs.ENTRY_TTL=7200
	local TEXT={level="Your Combat level is too low for this lair.",region="You cannot reach this lair's region yet.",
		coins="You cannot afford the lair's entry fee.",busy="Finish your current dungeon run, minigame or lair first.",
		boss="This altar is silent.",capacity="Every lair on this server is in use. Try again in a minute.",
		full="That lair is full.",active="You are already inside a lair.",invalid="The altar flickers. Try again shortly.",
		pending="Your last lair reward is still being counted. Try again in a moment."}
	function Lairs.migrate(p) p.lairs=LR.migrate(p.lairs) end
	function Lairs.of(p)
		local s=p.lairs
		if type(s)~="table" or type(s.kc)~="table" or type(s.pb)~="table" or type(s.got)~="table" or type(s.log)~="table" then Lairs.migrate(p) end
		return p.lairs
	end
	local function invoke(op,player,arg)
		local fn=ServerStorage:FindFirstChild("IsleLairs")
		if not fn then return nil end
		local ok,reply=pcall(fn.Invoke,fn,op,player,arg)
		if not ok or type(reply)~="table" then return nil end
		return reply
	end
	local function busy(player)
		local game=player:GetAttribute("MinigameGame")
		local lair=player:GetAttribute("LairBoss")
		local raid=player:GetAttribute("RaidRun") -- Raids (§38): a raid run or party lobby keeps a raider busy
		local lobby=player:GetAttribute("RaidLobby")
		local story=player:GetAttribute(Data.Story.FIGHT_FLAG) -- §53 QC M1
		return player:GetAttribute("DungeonInRun")==true or (type(game)=="string" and game~="") or (type(lair)=="string" and lair~="")
			or (type(raid)=="string" and raid~="") or (type(lobby)=="string" and lobby~="") or (type(story)=="string" and story~="")
	end
	function Lairs.action(player,p,verb,item,prompt)
		if verb=="lairLeave" then
			local reply=invoke("leave",player)
			if not reply then return "The way out is sealed for a moment." end
			return if reply.ok then "You leave the lair. The boss keeps its hoard." else "You are not inside a lair."
		end
		if verb~="lairEnter" then return "Unknown lair action." end
		if not prompt then return "Summon a lair boss at its altar." end
		local def=LR.boss(item)
		if not def then return TEXT.boss end
		local ok,reason=LR.canEnter(item,{combat=level(p.xp.Combat),region=regionAllowed(p,def.region),coins=p.coins,busy=busy(player)})
		if not ok then
			if reason=="level" then return def.short.."'s lair needs Combat "..def.combat.."." end
			if reason=="coins" then return def.short.."'s lair costs "..def.fee.." coins to enter." end
			return TEXT[reason] or TEXT.invalid
		end
		local reply=invoke("enter",player,item)
		if not reply then return TEXT.invalid end
		if not reply.ok then return TEXT[reply.reason] or TEXT.invalid end
		p.coins-=def.fee
		local now=os.time()
		for uid,e in pairs(Lairs.entered) do if now-e.at>Lairs.ENTRY_TTL then Lairs.entered[uid]=nil end end
		Lairs.entered[player.UserId]={fight=reply.fight,boss=item,fee=def.fee,at=now}
		Lairs.of(p).owed={fight=reply.fight,boss=item,fee=def.fee} -- saved with the journal until the entry settles
		p.started=true
		if reply.mode=="join" then return "You join the hunt in "..def.lairName.." • -"..def.fee.." coins." end
		return "The altar flares: "..def.lairName.." opens • -"..def.fee.." coins. "..def.short.." rises in "..LR.WARMUP.."s."
	end
	-- Bridge op "lair" (lairs.server.lua only).
	function Lairs.bridge(player,p,payload)
		local def=LR.boss(payload.boss)
		local e=Lairs.entered[player.UserId]
		if not def or type(payload.fight)~="string" then return {ok=false,reason="invalid"} end
		if not e or e.fight~=payload.fight or e.boss~=payload.boss then return {ok=false,reason="entry"} end
		local action=payload.action
		local s=Lairs.of(p)
		local function settled() if s.owed and s.owed.fight==payload.fight then s.owed=nil end end
		if action=="refund" then
			if e.paid or e.refunded then return {ok=false,reason="paid"} end
			e.refunded=true
			p.coins+=e.fee
			Lairs.entered[player.UserId]=nil
			settled()
			return {ok=true,coins=e.fee,message="The altar returns your "..e.fee.."-coin offering."}
		elseif action=="end" then
			Lairs.entered[player.UserId]=nil
			settled()
			if payload.result=="died" then
				s.deaths[payload.boss]=math.min(LR.MAX_KC,(s.deaths[payload.boss] or 0)+1)
				if payload.penalty==true then
					-- Disconnected to dodge a death: the usual 10% purse-coin death loss (Humanoid.Died never fired).
					local lost=math.floor(p.coins*0.10)
					p.coins-=lost
					p.bankRevision=(p.bankRevision or 0)+1
					return {ok=true,lost=lost}
				end
			end
			return {ok=true}
		elseif action~="kill" then
			return {ok=false,reason="invalid"}
		end
		if e.paid then return {ok=false,reason="paid"} end
		e.paid=true
		settled()
		local seconds=math.clamp(math.floor(tonumber(payload.seconds) or def.duration),1,def.duration)
		local party=math.clamp(math.floor(tonumber(payload.party) or 1),1,LR.MAX_PARTY)
		local stats=Progression.computeStats(p,os.time())
		local drops=Progression.rollDrops(LR.Loot[payload.boss],stats.magicFind+(if Feats.bossMagicFind then Feats.bossMagicFind(p) else 0),roll,stats.petLuck) -- §45 boss-loot perk
		local coins=LR.coinRoll(payload.boss,roll())
		p.coins+=coins; HudFeed.coins(p,coins)
		for id,n in pairs(drops) do pickup(p,id,n) end
		local rec=LR.record(Lairs.of(p),payload.boss,seconds,party,drops,os.time())
		Logs.event(p,"kill",payload.boss) -- Commissions & Logs (and faction boards) see the kill
		if Crypts.wear then Crypts.wear(player,p,Data.Crypts.WEAR.boss) end -- §60: worn crypt pieces degrade with use
		-- §45 QC H1: solo / party tasks use the fight's participants (held-offline crewmates included), never the health-scaling party.
		if Feats.record then Feats.record(player,p,{source="lair",id=payload.fight,boss=payload.boss,seconds=seconds,party=tonumber(payload.members),feat=payload.feat}) end
		p.started=true
		local extra=""
		for _,id in ipairs(rec.uniques) do
			local d=Data.Items[id]
			extra..="   ·   "..(if d.kind=="pet" then "PET DROP! " else "RARE DROP! ")..d.name
		end
		return {ok=true,drops=drops,coins=coins,kc=rec.kc,pb=rec.pb,uniques=rec.uniques,
			message=def.short.." slain in "..LR.formatTime(seconds)..(if rec.pb then " (personal best!)" else "").." • KC "..rec.kc.." • +"..coins.." coins"..dropText(drops)..extra}
	end
	function Lairs.state(player,p)
		local s=Lairs.of(p)
		local lair=player:GetAttribute("LairBoss")
		return {kc=s.kc,pb=s.pb,pbParty=s.pbParty,got=s.got,deaths=s.deaths,log=s.log,active=if type(lair)=="string" then lair else ""}
	end
	local function heldJournal(uid)
		for player,p in pairs(profiles) do if player.UserId==uid then return player,p end end
		return nil
	end
	-- Bridge "lair" by UserId (lairs.server.lua: a member removed while offline).
	-- A journal still held here settles at once; the close is always filed so
	-- the next load knows whether the owed fee was forfeited or refunded.
	function Lairs.offline(uid,payload)
		if uid%1~=0 or uid<=0 or type(payload.fight)~="string" or not LR.boss(payload.boss) then return {ok=false,reason="invalid"} end
		if payload.action~="end" and payload.action~="refund" then return {ok=false,reason="invalid"} end
		local e=Lairs.entered[uid]
		local reply
		if e and e.fight==payload.fight then
			local player,p=heldJournal(uid)
			if player then reply=Lairs.bridge(player,p,payload); reply.message=nil end
			Lairs.entered[uid]=nil
		end
		Lairs.closed[uid]={fight=payload.fight,refund=payload.action=="refund"}
		return reply or {ok=true,mode="filed"}
	end
	-- Load: an entry still owed (p.lairs.owed) is kept while the fight holds the
	-- member (a rejoin), dropped when this server filed a forfeit, else refunded
	-- once (a shutdown, a failed refund, a fight that closed elsewhere).
	function Lairs.settle(player,p)
		local s=Lairs.of(p)
		local o=s.owed
		if not o then return nil end
		local uid=player.UserId
		local held=invoke("holds",player,o.fight)
		if held and held.held then
			local e=Lairs.entered[uid]
			if not e or e.fight~=o.fight then Lairs.entered[uid]={fight=o.fight,boss=o.boss,fee=o.fee,at=os.time()} end
			return nil
		end
		local c=Lairs.closed[uid]
		Lairs.closed[uid]=nil
		s.owed=nil
		local e=Lairs.entered[uid]
		if e and e.fight==o.fight then Lairs.entered[uid]=nil end
		if c and c.fight==o.fight and not c.refund then return nil end
		p.coins+=o.fee
		return "The altar returned your "..o.fee.."-coin lair offering."
	end
	-- Shutdown (BindToClose, before the journals save): lairs.server.lua tears
	-- down unfinished fights and lists unpaid members; held journals are refunded
	-- now, offline ones keep p.lairs.owed (refunded at their next load).
	function Lairs.drain()
		local fn=ServerStorage:FindFirstChild("IsleLairs")
		if not fn then return 0 end
		local ok,list=pcall(fn.Invoke,fn,"drain")
		if not ok or type(list)~="table" then return 0 end
		local n=0
		for _,e in ipairs(list) do
			local player,p=heldJournal(type(e)=="table" and e.userId or 0)
			if player and Lairs.bridge(player,p,{action="refund",boss=e.boss,fight=e.fight}).ok then n+=1 end
		end
		return n
	end
end
------------------------------------------------------------------------------
-- Raids (Raid team, §38). Rules and data: Data.Raids (shared/GameData.lua);
-- lobbies, the vault complex and points: raids.server.lua (ServerStorage.
-- IsleRaids); encounters: combat.server.lua Raids section.
--   raidPortal (portal prompt only, IsleRegion gate): opens the party board
--     (player attribute RaidPortalUntil) and says what the raid needs.
--   raidHost "normal"|"challenge", raidJoin "<lobby id>": Combat RD.COMBAT,
--     region, not busy (dungeon run / minigame / lair / another raid), then
--     IsleRaids "host"/"join" (which also needs the portal in reach).
--   raidReady, raidChallenge "on|off" (host), raidStart (host), raidLeave
--     (a lobby, or forfeits a run: no reward).
--   raidAct (room prompts only): IsleRaids "act" {target, part}.
--   raidUse "food"|"potion": a supply from the team pool.
--   raidTitle "<title id>|none": wear a raid title (attribute RaidTitle).
--   bridge "raid" {action = "complete", run, seconds, party, points, team,
--     challenge, underPar, unique, deaths, xp}: once per run id per journal
--     (RD.RUN_MEMORY): coins RD.coins(points), regular loot RD.regularLoot
--     (points) and the unique / Challenge kit through collect() (Collection
--     Log tab Raids), resource-room XP (Farming / Fishing / Cooking / Alchemy,
--     capped), the Raid Log (RD.record: KC, PBs per party size, points
--     records, uniques, titles). {action = "end", result, deaths} records a
--     failed or uncredited run. Not live -> "sync" (raids.server.lua resends).
-- No entry fee and no coin mint: coins are paid only by a credited clear.
-- Deaths inside a raid cost raid points (raids.server.lua), not purse coins.
-- Profile p.raids (RD.migrate); snapshot key raids.
------------------------------------------------------------------------------
do
	local RD=Data.Raids
	local XP_SKILLS={Farming=true,Fishing=true,Cooking=true,Alchemy=true}
	local TEXT={level="The Undertide Vaults need Combat "..RD.COMBAT..".",region="You cannot reach the Undertide portal's isle yet.",
		busy="Finish your dungeon run, minigame, lair or raid first.",active="You are already in a raid party.",portal="Stand at the Undertide portal first.",
		lobbies="Every raid party slot is taken. Try again in a minute.",lobby="That raid party has set out or disbanded.",full="That raid party is full.",
		host="Only the party leader can do that.",party="A raid needs at least "..RD.MIN_PARTY.." raiders.",ready="Not everyone is ready.",
		capacity="Every vault on this server is in use. Try again shortly.",invalid="The portal flickers. Try again shortly.",
		raid="You are not inside a raid.",room="Nothing to do here yet.",busy2="One moment…",target="That does nothing.",depleted="That node is spent.",
		stock="You need more gathered supplies for that.",empty="The party has none of those left.",kind="Choose food or a draught.",dead="You are down.",
		full="You are already at full health.",warded="Your ward is still up."}
	function Raids.migrate(p) p.raids=RD.migrate(p.raids) end
	function Raids.of(p)
		local s=p.raids
		if type(s)~="table" or type(s.pb)~="table" or type(s.got)~="table" or type(s.log)~="table" or type(s.titles)~="table" or type(s.runs)~="table" then Raids.migrate(p) end
		return p.raids
	end
	local function invoke(op,player,arg)
		local fn=ServerStorage:FindFirstChild("IsleRaids")
		if not fn then return nil end
		local ok,reply=pcall(fn.Invoke,fn,op,player,arg)
		if not ok or type(reply)~="table" then return nil end
		return reply
	end
	-- §42: a raid resource node's break (Strike.kinds.raid): the retired prompt's
	-- "act" on its RaidTarget. Returns message, done.
	function Raids.strikeNode(player,node)
		local reply=invoke("act",player,{target=node:GetAttribute("RaidTarget"),part=node})
		if not reply then return TEXT.invalid,false end
		if not reply.ok then return TEXT[if reply.reason=="busy" then "busy2" else reply.reason] or TEXT.target,false end
		if reply.raw then return "+1 "..reply.raw.." (party stock "..reply.stock..").",true end
		return "Done.",false
	end
	local function busy(player)
		local game=player:GetAttribute("MinigameGame")
		local lair=player:GetAttribute("LairBoss")
		local story=player:GetAttribute(Data.Story.FIGHT_FLAG) -- §53 QC M1: a story encounter keeps a player busy
		return player:GetAttribute("DungeonInRun")==true or (type(game)=="string" and game~="") or (type(lair)=="string" and lair~="") or (type(story)=="string" and story~="")
	end
	local function publishTitle(player,p)
		local t=RD.TitleById[Raids.of(p).title]
		local text=if t then t.text else ""
		if player:GetAttribute("RaidTitle")~=text then player:SetAttribute("RaidTitle",text) end
	end
	Raids.publishTitle=publishTitle
	-- Damage taken while a brewed ward is up (bridge "damage"); the attribute is server-set only.
	function Raids.wardMult(player)
		local run=player:GetAttribute("RaidRun")
		local untilAt=player:GetAttribute("RaidWardUntil")
		if type(run)=="string" and run~="" and type(untilAt)=="number" and untilAt>os.time() then return RD.WARD_MULT end
		return 1
	end
	-- A death inside a raid costs raid points (raids.server.lua), not purse coins.
	function Raids.deathExempt(player)
		local run=player:GetAttribute("RaidRun")
		return type(run)=="string" and run~=""
	end
	function Raids.action(player,p,verb,item,prompt)
		if verb=="raidTitle" then
			local s=Raids.of(p)
			if item=="none" or item==nil or item=="" then s.title=""; publishTitle(player,p) return "Raid title hidden." end
			if not RD.TitleById[item] then return "Choose a raid title." end
			if not s.titles[item] then return "You have not earned "..RD.TitleById[item].text.." yet." end
			s.title=item
			publishTitle(player,p)
			return "You now wear the title "..RD.TitleById[item].text.."."
		elseif verb=="raidPortal" then
			if not prompt then return "Visit the Undertide portal on "..RD.ISLE.."." end
			player:SetAttribute("RaidPortalUntil",os.time()+RD.PORTAL_SECONDS)
			if level(p.xp.Combat)<RD.COMBAT then return TEXT.level.." Gather a party of "..RD.MIN_PARTY.."–"..RD.MAX_PARTY.." at the portal." end
			return RD.NAME..": host or join a party of "..RD.MIN_PARTY.."–"..RD.MAX_PARTY.." raiders on the portal board."
		elseif verb=="raidHost" or verb=="raidJoin" then
			local ok,reason=RD.canJoin({combat=level(p.xp.Combat),region=regionAllowed(p,RD.REGION),busy=busy(player)})
			if not ok then return TEXT[reason] or TEXT.invalid end
			local reply=if verb=="raidHost" then invoke("host",player,item=="challenge") else invoke("join",player,item)
			if not reply then return TEXT.invalid end
			if not reply.ok then return TEXT[reply.reason] or TEXT.invalid end
			p.started=true
			if verb=="raidHost" then return "You lead a new raid party"..(if item=="challenge" then " (Challenge Mode)" else "")..". Gather "..RD.MIN_PARTY.."–"..RD.MAX_PARTY.." raiders, then begin." end
			return "You join the raid party ("..tostring(reply.members).." raiders)."
		elseif verb=="raidLeave" then
			local reply=invoke("leave",player)
			if not reply or not reply.ok then return "You are not in a raid party." end
			return if reply.mode=="run" then "You leave the Undertide Vaults. Your party fights on without you." else "You leave the raid party."
		elseif verb=="raidReady" then
			local reply=invoke("ready",player)
			if not reply or not reply.ok then return "You are not in a raid party." end
			return if reply.ready then "Ready for the vaults." else "Not ready."
		elseif verb=="raidChallenge" then
			local reply=invoke("challenge",player,item=="on")
			if not reply then return TEXT.invalid end
			if not reply.ok then return TEXT[reply.reason] or TEXT.invalid end
			return if reply.challenge then "Challenge Mode on: tougher guardians, a par time, cosmetic rewards." else "Challenge Mode off."
		elseif verb=="raidStart" then
			local reply=invoke("start",player)
			if not reply then return TEXT.invalid end
			if not reply.ok then return TEXT[reply.reason] or TEXT.invalid end
			return "The portal opens: "..RD.NAME.." ("..tostring(reply.members).." raiders)."
		elseif verb=="raidAct" then
			if not prompt then return "Use the vault's own fixtures." end
			if string.sub(tostring(item),1,5)=="node:" then return "Resource nodes are struck now: swing at them." end -- §42
			local reply=invoke("act",player,{target=item,part=prompt:FindFirstAncestorWhichIsA("BasePart")})
			if not reply then return TEXT.invalid end
			if not reply.ok then return TEXT[if reply.reason=="busy" then "busy2" else reply.reason] or TEXT.target end
			if reply.solved then return "Solved!" end
			if reply.mistake then return "Wrong glyph: the chant restarts." end
			if reply.raw then return "+1 "..reply.raw.." (party stock "..reply.stock..")." end
			if reply.supply then return "Prepared a supply ("..reply.made.." made)." end
			if reply.step then return "Glyph "..reply.step.." holds." end
			if reply.open then return reply.open.."/"..RD.VALVES.." valves open." end
			return "Done."
		elseif verb=="raidUse" then
			local reply=invoke("use",player,item)
			if not reply then return TEXT.invalid end
			if not reply.ok then return TEXT[if reply.reason=="busy" then "busy2" else reply.reason] or TEXT.invalid end
			return (if item=="potion" then "A draught: healed and warded." else "You eat: healed.").." ("..tostring(reply.left or 0).." left)"
		end
		return "Unknown raid action."
	end
	-- Bridge op "raid" (raids.server.lua only).
	function Raids.bridge(player,p,payload)
		local s=Raids.of(p)
		local id=payload.run
		if type(id)~="string" or #id==0 or #id>64 then return {ok=false,reason="invalid"} end
		if payload.action=="end" then
			-- QC L2: a server shutdown is not the party's failure.
			if payload.result~="nocredit" and payload.result~="shutdown" then s.fails=math.min(RD.MAX_KC,s.fails+1) end
			s.deaths=math.min(RD.MAX_KC,s.deaths+RD.whole(payload.deaths,100))
			return {ok=true}
		elseif payload.action~="complete" then
			return {ok=false,reason="invalid"}
		end
		if RD.seen(s,id) then return {ok=false,reason="paid"} end
		local challenge=payload.challenge==true
		local party=math.clamp(RD.whole(payload.party),1,RD.MAX_PARTY)
		local maxPoints=RD.maxPersonal(party,challenge)
		local points=RD.whole(payload.points,maxPoints)
		local team=math.clamp(RD.whole(payload.team),points,maxPoints*party)
		local seconds=math.clamp(RD.whole(payload.seconds),1,86400)
		-- QC L1: build every grant first, record the run id, then apply, so a
		-- resend after an error never pays twice.
		local coins=RD.coins(points)
		local drops=RD.regularLoot(points,roll)
		local unique=if RD.isUnique(payload.unique) and payload.unique~="GildedTideKit" then payload.unique else nil
		local underPar=challenge and payload.underPar==true
		local xp={}
		for skill,n in pairs(type(payload.xp)=="table" and payload.xp or {}) do
			if XP_SKILLS[skill] then xp[skill]=RD.whole(n,4000) end
		end
		local rec=RD.record(s,{id=id,seconds=seconds,party=party,points=points,team=team,challenge=challenge,underPar=underPar,unique=unique,kit=underPar,now=os.time()})
		s.deaths=math.min(RD.MAX_KC,s.deaths+RD.whole(payload.deaths,100))
		p.coins+=coins; HudFeed.coins(p,coins)
		for item,n in pairs(drops) do pickup(p,item,n) end
		if unique then pickup(p,unique,1) end
		if underPar then pickup(p,"GildedTideKit",1) end
		for skill,n in pairs(xp) do grantXp(p,skill,n) end
		-- §45 (QC L1): feats are recorded after the payout (and Feats.record never throws).
		if Crypts.wear then Crypts.wear(player,p,Data.Crypts.WEAR.boss) end -- §60 QC L3
		if Feats.record then Feats.record(player,p,{source="raid",id=id,boss=RD.ID,seconds=seconds,party=party,challenge=challenge,underPar=underPar,
			deaths=RD.whole(payload.deaths,100),feat=payload.feat}) end
		if Features.announce then
			if unique then Features.announce(p,{kind="raidUnique",item=unique}) end
			for _,t in ipairs(rec.newTitles) do Features.announce(p,{kind="raidTitle",title=t}) end
		end
		p.started=true
		return {ok=true,coins=coins,drops=drops,unique=unique,kc=rec.kc,pb=rec.pb,
			message=RD.NAME.." cleared in "..RD.formatTime(seconds)..(if rec.pb then " (personal best!)" else "").." • KC "..rec.kc.." • "..points.." points • +"..coins.." coins"
				..dropText(drops)..(if unique then "   ·   RAID UNIQUE! "..Data.Items[unique].name else "")..(if underPar then "   ·   Under par: Gilded Tide Kit" else "")}
	end
	function Raids.state(player,p)
		local s=Raids.of(p)
		local run=player:GetAttribute("RaidRun")
		local untilAt=player:GetAttribute("RaidPortalUntil")
		return {kc=s.kc,cm=s.cm,fails=s.fails,deaths=s.deaths,pb=s.pb,pbCm=s.pbCm,best=s.best,got=s.got,log=s.log,titles=s.titles,title=s.title,
			active=if type(run)=="string" then run else "",portalIn=if type(untilAt)=="number" then math.max(0,untilAt-os.time()) else 0,combat=RD.COMBAT}
	end
	function Raids.drain()
		local fn=ServerStorage:FindFirstChild("IsleRaids")
		if fn then pcall(fn.Invoke,fn,"drain") end
	end
end
------------------------------------------------------------------------------
-- Crafting (Crafting team). Rules and data: Data.Crafting (shared/GameData.lua);
-- stations: world.server.lua (prompt IsleAction "craftStation", IsleItem
-- Jeweller | Tannery | Glassworks on the Guild Terrace).
--   craftStation (prompt only) records a station visit (CR.VISIT_SECONDS) at
--     the prompt's part and opens Workshop › Crafting (IsleStation).
--   craftBatch "recipe:count" (1..CR.MAX_BATCH) starts a batch at the visited
--     station; a newer batch replaces the old one. The server performs ONE
--     action every CR.Branches[b].seconds (the first after a full cadence, no
--     catch-up bursts): it re-checks the station range, level, tool, collection
--     gate and materials (CR.check), spends, rolls a shatter for gem cutting
--     (Gem Grit, CR.SHATTER_XP of the XP), grants the output through collect()
--     (collections, Collection Log), counts crafts (quests) and "craft"
--     commissions, pays XP (recipe.skill: Crafting, or Enchanting for amulets)
--     and pushes a snapshot. Quantities are never taken from the client.
--   craftStop ends the batch.
-- Mining harvests roll a rough gem (CR.gemChance / CR.roughFor) after every
-- other harvest hook. Player attributes: CraftingGesture "<gesture>:<seq>"
-- (animate.client.lua plays it each action), CraftingJob "<recipe>:<done>:<total>"
-- or "". Profile p.crafting = {made={[recipe]=n}, shattered=n}; snapshot key
-- `crafting`. Jobs and visits are session-only (strong tables, cleared by forget).
------------------------------------------------------------------------------
do
	local CR=Data.Crafting
	local function levelsOf(p) return function(skill) return level(p.xp[skill]) end end
	local function tiersOf(p) return function(id) return Progression.collectionTier(p,id) end end
	local function nameOf(id) return Data.Items[id] and Data.Items[id].name or id end
	function Crafting.migrate(p)
		local c=type(p.crafting)=="table" and p.crafting or {}
		local made={}
		if type(c.made)=="table" then
			for id,n in pairs(c.made) do
				n=tonumber(n)
				if type(id)=="string" and CR.Recipes[id] and n and n==n and n>0 then made[id]=math.min(math.floor(n),CR.MAX_MADE) end
			end
		end
		local shattered=tonumber(c.shattered)
		if not shattered or shattered~=shattered then shattered=0 end
		p.crafting={made=made,shattered=math.clamp(math.floor(shattered),0,CR.MAX_MADE)}
	end
	local function near(player,visit)
		local root=player.Character and player.Character:FindFirstChild("HumanoidRootPart")
		return root~=nil and visit~=nil and (root.Position-visit.pos).Magnitude<=CR.STATION_RANGE
	end
	local function alive(player)
		local humanoid=player.Character and player.Character:FindFirstChildOfClass("Humanoid")
		return humanoid~=nil and humanoid.Health>0
	end
	-- A cost item that is worn (gear slot) or bagged keeps those copies back:
	-- a batch never consumes them (Slayer review rule). CR.check counts only
	-- CR.spare copies, so the UI (same rule) and the server agree.
	local function publish(player,job)
		player:SetAttribute("CraftingJob",if job then job.recipe..":"..job.done..":"..job.total else "")
	end
	local function push(player,message)
		if player.Parent then update:FireClient(player,snapshot(player,message)) end
	end
	function Crafting.visit(player,item,prompt)
		local station=type(item)=="string" and CR.Stations[item]
		local base=prompt and prompt:FindFirstAncestorWhichIsA("BasePart")
		if not station or not base then return "This bench is not ready." end
		Crafting.visits[player]={station=item,pos=base.Position,untilAt=os.clock()+CR.VISIT_SECONDS}
		player:SetAttribute("IsleStation",item)
		player:SetAttribute("IsleStationVisit",(player:GetAttribute("IsleStationVisit") or 0)+1)
		return station.name.." • choose a pattern in Workshop › Crafting."
	end
	function Crafting.start(player,p,item)
		local id,n=CR.parseBatch(item)
		if not id then return "Choose a Crafting pattern (and how many, up to "..CR.MAX_BATCH..")." end
		local rec=CR.Recipes[id]
		local station=CR.Stations[rec.station]
		local visit=Crafting.visits[player]
		if not visit or visit.station~=rec.station or os.clock()>visit.untilAt then
			return "Use the "..station.name.." on the Guild Terrace to craft "..nameOf(rec.output).."."
		end
		if not near(player,visit) then return "Stand at the "..station.name.." to craft." end
		local ok,why=CR.check(p,id,levelsOf(p),tiersOf(p))
		if not ok then return why end
		local replaced=Crafting.jobs[player]~=nil
		Crafting.jobs[player]={recipe=id,total=n,done=0,made=0,shattered=0,xp=0,visit=visit,nextAt=os.clock()+rec.seconds}
		publish(player,Crafting.jobs[player])
		p.started=true
		return (if replaced then "Switched to " else "Crafting ")..n.."× "..nameOf(rec.output).." • "..rec.seconds.."s each."
	end
	function Crafting.stop(player)
		local job=Crafting.jobs[player]
		if not job then return "You are not crafting anything." end
		Crafting.jobs[player]=nil
		publish(player,nil)
		return "Crafting stopped after "..job.done.."/"..job.total.."."
	end
	local function summary(job)
		local rec=CR.Recipes[job.recipe]
		local text=nameOf(rec.output).." "..job.done.."/"..job.total.." • +"..job.made.." made"
		if job.shattered>0 then text..=", "..job.shattered.." shattered" end
		return text.." • +"..job.xp.." "..rec.skill.." XP"
	end
	-- Run a grant hook; a throw is logged, never propagated (the action's
	-- materials are already spent, so the rest of the grant must still happen).
	local function safely(what,f,...)
		local ok,err=pcall(f,...)
		if not ok then (warn or print)("Crafting "..what.." failed: "..tostring(err)) end
		return ok
	end
	-- Grant `amount` of `item`; if collect() throws before the item lands, the
	-- spent costs come back (materials are never lost). Returns true if granted.
	local function grantOutput(p,rec,item,amount)
		local before=p.items[item] or 0
		if safely("grant",collect,p,item,amount) then return true end
		if (p.items[item] or 0)>=before+amount then return true end -- landed; a later hook threw
		for id,n in pairs(rec.costs) do p.items[id]=(p.items[id] or 0)+n end
		return false
	end
	-- One action of a live job. Returns nothing; pushes its own snapshot.
	function Crafting.step(player,job)
		local p=live(player)
		if not p or not player.Parent then
			-- Journal lease lost (or the player left): drop the job and clear its attribute.
			Crafting.jobs[player]=nil
			safely("publish",publish,player,nil)
			return
		end
		local rec=CR.Recipes[job.recipe]
		local station=CR.Stations[rec.station]
		local function finish(text)
			Crafting.jobs[player]=nil
			publish(player,nil)
			push(player,text)
		end
		if not alive(player) then return finish("Crafting stopped.") end
		if not near(player,job.visit) then return finish("You stepped away from the "..station.name..". "..summary(job)) end
		local ok,why=CR.check(p,job.recipe,levelsOf(p),tiersOf(p))
		if not ok then return finish(summary(job).." • "..why) end
		local shatter=CR.cutFailChance(rec,level(p.xp.Crafting))
		local shattered=shatter>0 and roll()<shatter
		local amount=rec.amount
		-- Pets depth: an extra-craft ability may add one more batch of a stackable output (no XP).
		if not shattered and Pets.craftExtra and Pets.craftExtra(p,rec) then amount+=rec.amount end
		if not spend(p,rec.costs) then return finish(summary(job).." • Materials missing.") end
		-- From here the costs are spent: every grant is protected. If the output
		-- cannot be granted the costs are refunded; a failing hook (journal,
		-- commissions, XP) is logged and the rest still happens.
		local xp=rec.xp
		local text
		if shattered then
			if not grantOutput(p,rec,"GemGrit",1) then return finish(summary(job).." • Something went wrong; your materials were returned.") end
			xp=math.max(1,math.floor(rec.xp*CR.SHATTER_XP))
			job.shattered+=1
			p.crafting.shattered=math.min(CR.MAX_MADE,p.crafting.shattered+1)
			text="The "..nameOf(next(rec.costs)).." shattered into Gem Grit"
		else
			if not grantOutput(p,rec,rec.output,amount) then return finish(summary(job).." • Something went wrong; your materials were returned.") end
			safely("journal",Journal.count,p,"crafts",rec.output,amount)
			safely("commission",Logs.event,p,"craft",rec.output) -- Commissions & Logs: "craft" commissions
			job.made+=amount
			p.crafting.made[rec.id]=math.min(CR.MAX_MADE,(p.crafting.made[rec.id] or 0)+1)
			text="+"..amount.." "..nameOf(rec.output)..(if amount>rec.amount then " (pet ×2)" else "")
		end
		safely("xp",grantXp,p,rec.skill,xp)
		job.xp+=xp
		job.done+=1
		p.started=true
		Crafting.seq[player]=(Crafting.seq[player] or 0)+1
		player:SetAttribute("CraftingGesture",CR.Branches[rec.branch].gesture..":"..Crafting.seq[player])
		if job.done>=job.total then return finish(text.."   ·   Batch done • "..summary(job)) end
		job.nextAt=os.clock()+rec.seconds
		publish(player,job)
		push(player,text.."   ·   +"..xp.." "..rec.skill.." XP   ·   "..job.done.."/"..job.total)
	end
	-- Every live job whose cadence has elapsed takes exactly one action.
	function Crafting.tick(now)
		local due={}
		for player,job in pairs(Crafting.jobs) do if now>=job.nextAt then table.insert(due,player) end end
		for _,player in ipairs(due) do
			local job=Crafting.jobs[player]
			if job then
				local ok,err=pcall(Crafting.step,player,job)
				if not ok then Crafting.jobs[player]=nil; (warn or print)("Crafting step failed: "..tostring(err)) end
			end
		end
	end
	-- Mining harvests: a rare rough gem, gated by the ore tier.
	function Crafting.gather(p,resource)
		if resource.skill~="Mining" or roll()>=CR.gemChance(resource.index) then return "" end
		local rough=CR.roughFor(resource.index,roll())
		if not rough then return "" end
		pickup(p,rough,1)
		return "   ·   Rough gem! +1 "..nameOf(rough)
	end
	function Crafting.action(player,p,verb,item,prompt)
		if verb=="craftStation" then
			if not prompt then return "Visit a Crafting station on the Guild Terrace." end
			return Crafting.visit(player,item,prompt)
		elseif verb=="craftBatch" then return Crafting.start(player,p,item)
		elseif verb=="craftStop" then return Crafting.stop(player) end
		return "Unknown action."
	end
	function Crafting.state(player,p)
		local job=Crafting.jobs[player]
		local visit=Crafting.visits[player]
		local now=os.clock()
		return {
			job=job and {recipe=job.recipe,done=job.done,total=job.total,made=job.made,shattered=job.shattered,xp=job.xp,nextIn=math.max(0,job.nextAt-now)} or nil,
			station=if visit and now<=visit.untilAt then visit.station else "",
			stationIn=if visit then math.max(0,math.floor(visit.untilAt-now)) else 0,
			near=visit~=nil and near(player,visit),
			made=p.crafting and p.crafting.made or {},shattered=p.crafting and p.crafting.shattered or 0,
		}
	end
	function Crafting.forget(player)
		Crafting.jobs[player],Crafting.visits[player],Crafting.seq[player]=nil,nil,nil
	end
	task.spawn(function()
		while task.wait(CR.TICK) do Crafting.tick(os.clock()) end
	end)
end
------------------------------------------------------------------------------
-- >>> BEGIN Beaconry (Beaconry team; docs/DEPTH-CONTRACT.md §37). Rules and data:
-- Data.Beaconry (shared/GameData.lua). Verbs (IsleAction, item <= 64 chars):
--   kindle "<log>" | "" (best log you can light) — remote; one attempt per
--     B.KINDLE_SECONDS. Needs a striker, the level, a log and open ground under
--     the kindler (a raycast: static isles under Workspace.Islands or your own
--     WayfarersRest; never a path, bridge, deck, another player's home, a lair
--     or an arena; B.FIRE_SPACING from other fires, B.BEACON_CLEARANCE from
--     beacon pyres). A failed attempt keeps the log. Success spends one log,
--     lights a campfire (B.MAX_PER_PLAYER per kindler: the oldest is snuffed;
--     B.MAX_FIRES per server), pays XP, credits "kindle" commissions.
--   fireCook "<recipe>:<n>" — remote; a paced batch at the nearest lit campfire
--     within B.COOK_RANGE (anyone's): one action per B.COOK_SECONDS, burn
--     chance B.burnChance (Cooking level), Cooking XP x B.FIRE_XP_MULT.
--   fireStop — ends the batch.
--   beaconLight "<beacon>" — prompt only (world.server.lua pyres). Unlit: feed
--     B.BEACON_LOGS logs, light it for B.BEACON_SECONDS, warmth for the lighter
--     and every live journal within B.WARMTH_RADIUS, +1 to the weekly community
--     goal. Lit: bask (warmth refresh, no XP).
--   beaconClaim — the weekly community reward (B.canClaim).
-- World state lives in server memory and is published for beaconry.server.lua
-- (which draws it) as workspace attributes: BeaconryFires
-- "id:x:y:z:tier:until;..." (until = os.time()), BeaconryBeacons
-- "id:until;..." (lit beacons) and BeaconryWeek "week:total:goal". Campfires
-- burn down on the server tick (B.TICK) and leave one Pyre Ash for their
-- kindler's UserId if a live journal of it is on this server. The community total is one DataStore key per UTC week
-- (B.WEEK_KEY..week) holding per-server contributions (B.weekMerge: this
-- server's JobId and hourly segment -> its monotonic local count, so a write
-- that timed out but committed is never counted twice; B.weekSum reads it).
-- Written every B.FLUSH s while lightings are pending, re-read (GetAsync)
-- every B.WEEK_REFRESH s when idle and before a claim is refused, flushed in
-- BindToClose. Beacon XP: the beacon's own tier (B.beaconXpFor) for the first
-- B.BEACON_XP_PER_DAY lightings per isle day (p.beaconry.xpDay). Player attributes: BeaconryGesture "<gesture>:<seq>:<item>"
-- (animate.client.lua plays kindle / flip once per seq), BeaconryJob
-- "<recipe>:<done>:<total>" or "". Profile p.beaconry (B.migrate) and quest
-- flags p.beaconKindled / p.beaconLit / p.beaconNetwork. Jobs, cooldowns and
-- fires are session-only.
------------------------------------------------------------------------------
do
	local B=Data.Beaconry
	local fires,fireOrder={},{} -- fires[id]={id,userId,player,pos,log,tier,untilAt}; fireOrder = ids oldest first
	Beaconry.fires=fires
	local week={id=B.weekOf(os.time()),total=0,pending=0,shared=0,segs={},acked={},loaded=false,flushAt=0,readAt=0,claimReadAt=-math.huge,busy=false}
	Beaconry.week=week
	local jobId
	do
		local okJ,jid=pcall(function() return game.JobId end)
		jobId=if okJ and type(jid)=="string" and jid~="" then jid else uid
	end
	Beaconry.jobId=jobId
	-- total = the shared sum last read or written + this server's unacknowledged lightings.
	local function recount()
		local pending=0
		for seg,n in pairs(week.segs) do pending+=math.max(0,n-(week.acked[seg] or 0)) end
		week.pending=pending
		week.total=week.shared+pending
	end
	local function nameOf(id) return Data.Items[id] and Data.Items[id].name or id end
	local function levelOf(p,skill) return level(p.xp[skill or "Beaconry"]) end
	local function capeOn(p) return Progression.masteryCape and Progression.masteryCape(p)=="Beaconry" end
	local function rootOf(player)
		local character=player.Character
		local root=character and character:FindFirstChild("HumanoidRootPart")
		return root
	end
	local function alive(player)
		local humanoid=player.Character and player.Character:FindFirstChildOfClass("Humanoid")
		return humanoid~=nil and humanoid.Health>0
	end
	local function safely(what,f,...)
		local ok,err=pcall(f,...)
		if not ok then (warn or print)("Beaconry "..what.." failed: "..tostring(err)) end
		return ok
	end
	local function setWorld(key,value)
		pcall(function() if workspace:GetAttribute(key)~=value then workspace:SetAttribute(key,value) end end)
	end
	local function push(player,message)
		if player and player.Parent and profiles[player] then update:FireClient(player,snapshot(player,message)) end
	end
	function Beaconry.migrate(p)
		p.beaconry=B.migrate(p.beaconry)
		for _,flag in ipairs({"beaconKindled","beaconLit","beaconNetwork"}) do
			if p[flag]~=nil and p[flag]~=true then p[flag]=nil end
		end
	end
	local function journal(p)
		if type(p.beaconry)~="table" or type(p.beaconry.week)~="table" then Beaconry.migrate(p) end
		B.rollWeek(p.beaconry,B.weekOf(os.time()))
		return p.beaconry
	end
	-- World publication -----------------------------------------------------------
	local function fmt1(n) return string.format("%.1f",n) end
	function Beaconry.publishFires()
		local list={}
		for _,id in ipairs(fireOrder) do
			local f=fires[id]
			if f then table.insert(list,id..":"..fmt1(f.pos.X)..":"..fmt1(f.pos.Y)..":"..fmt1(f.pos.Z)..":"..f.tier..":"..f.untilAt) end
		end
		setWorld("BeaconryFires",table.concat(list,";"))
	end
	function Beaconry.publishBeacons()
		local list={}
		local now=os.time()
		for _,id in ipairs(B.BeaconOrder) do
			local b=Beaconry.beacons[id]
			if b and b.untilAt>now then table.insert(list,id..":"..b.untilAt) end
		end
		setWorld("BeaconryBeacons",table.concat(list,";"))
	end
	local function publishWeek() setWorld("BeaconryWeek",week.id..":"..week.total..":"..B.WEEK_GOAL) end
	local function gesture(player,name,itemId)
		Beaconry.gseq[player]=(Beaconry.gseq[player] or 0)+1
		player:SetAttribute("BeaconryGesture",name..":"..Beaconry.gseq[player]..(if itemId then ":"..itemId else ""))
	end
	local function publishJob(player,job)
		player:SetAttribute("BeaconryJob",if job then job.recipe..":"..job.done..":"..job.total else "")
	end
	-- Ground and spacing -----------------------------------------------------------
	local function chainOf(inst)
		local chain={}
		local node=inst
		for _=1,24 do
			if node==nil or node==workspace or type(node)~="userdata" and type(node)~="table" then break end
			local okB,bridge=pcall(function() return node:GetAttribute("BridgeStyle")~=nil end)
			-- §40 QC L1: buildings (models with Building, hosts with BuildingType) refuse kindling.
			local okH,building=pcall(function() return node:GetAttribute("Building")~=nil or node:GetAttribute("BuildingType")~=nil end)
			table.insert(chain,{name=tostring(node.Name),bridge=okB and bridge==true,building=okH and building==true})
			node=node.Parent
		end
		return chain
	end
	local function groundUnder(player,root)
		local params
		pcall(function()
			params=RaycastParams.new()
			params.FilterType=Enum.RaycastFilterType.Exclude
			local skip={}
			if player.Character then table.insert(skip,player.Character) end
			local isles=workspace:FindFirstChild("AetherIsles")
			local camp=isles and isles:FindFirstChild("Campfires")
			if camp then table.insert(skip,camp) end
			params.FilterDescendantsInstances=skip
		end)
		local ok,hit=pcall(function() return workspace:Raycast(root.Position+Vector3.new(0,1,0),Vector3.new(0,-14,0),params) end)
		if ok and hit and hit.Instance then return hit end
		return nil
	end
	local beaconSpots={list={},at=-math.huge}
	function Beaconry.beaconPositions()
		local now=os.clock()
		if #beaconSpots.list>0 or now-beaconSpots.at<15 then return beaconSpots.list end
		beaconSpots.at=now
		pcall(function()
			local root=workspace:FindFirstChild("Islands")
			if not root then return end
			for _,obj in ipairs(root:GetDescendants()) do
				if obj:IsA("ProximityPrompt") and obj:GetAttribute("IsleAction")=="beaconLight" and obj.Parent and obj.Parent:IsA("BasePart") then
					table.insert(beaconSpots.list,obj.Parent.CFrame.Position)
				end
			end
		end)
		return beaconSpots.list
	end
	-- QC L2: prompt parents, creature spawn markers and townsfolk anchors (cached).
	local busySpots={list={},at=-math.huge}
	function Beaconry.busySpots()
		local now=os.clock()
		if now-busySpots.at<30 then return busySpots.list end
		busySpots.at=now
		local list={}
		pcall(function()
			local root=workspace:FindFirstChild("Islands")
			if root then
				for _,obj in ipairs(root:GetDescendants()) do
					if obj:IsA("ProximityPrompt") and obj.Parent and obj.Parent:IsA("BasePart") then
						table.insert(list,obj.Parent.CFrame.Position)
					elseif obj:IsA("BasePart") and string.find(obj.Name,"^Anchor_NPC_") then
						table.insert(list,obj.CFrame.Position)
					end
				end
			end
			local spawns=workspace:FindFirstChild("MonsterSpawns")
			if spawns then
				for _,marker in ipairs(spawns:GetChildren()) do
					if marker:IsA("BasePart") then table.insert(list,marker.CFrame.Position) end
				end
			end
		end)
		busySpots.list=list
		return list
	end
	local function fireList()
		local out={}
		for _,id in ipairs(fireOrder) do if fires[id] then table.insert(out,fires[id]) end end
		return out
	end
	local function countFires() local n=0 for _ in pairs(fires) do n+=1 end return n end
	-- Campfires belong to a UserId, so a rejoin on this server keeps them (and their ash).
	local function ownFires(player)
		local out={}
		for _,id in ipairs(fireOrder) do local f=fires[id] if f and f.userId==player.UserId then table.insert(out,f) end end
		return out
	end
	local function ownerOf(f)
		for player in pairs(profiles) do
			if player.UserId==f.userId and player.Parent and live(player) then return player end
		end
		return nil
	end
	-- Fires ----------------------------------------------------------------------
	local function removeFire(id,why)
		local f=fires[id]
		if not f then return end
		fires[id]=nil
		local i=table.find(fireOrder,id)
		if i then table.remove(fireOrder,i) end
		-- The kindler (still online, journal live) gathers the ash.
		local owner=ownerOf(f)
		local p=owner and live(owner)
		if p and owner.Parent then
			safely("ash",pickup,p,B.ASH,1)
			local c=journal(p)
			c.ash=math.min(B.MAX_COUNT,c.ash+1)
			f.ashed=true
			if why then note(p,why.." • +1 "..nameOf(B.ASH)) end
		end
		-- Cooking batches on this fire end.
		for player,job in pairs(Beaconry.jobs) do
			if job.fire==id then
				Beaconry.jobs[player]=nil
				publishJob(player,nil)
				if player~=owner then push(player,"The campfire burned down. Cooking stopped.") end
			end
		end
		if p and owner.Parent then push(owner,nil) end
	end
	Beaconry.removeFire=removeFire
	local function addFire(player,pos,log,cape)
		local mine=ownFires(player)
		while #mine>=B.MAX_PER_PLAYER do
			removeFire(mine[1].id,"Your oldest campfire was snuffed")
			table.remove(mine,1)
		end
		-- QC M1: at the server cap the kindler's own oldest fire makes room; with none, refuse.
		while countFires()>=B.MAX_FIRES do
			if #mine==0 then return nil end
			removeFire(mine[1].id,"The isles are crowded: your oldest campfire was snuffed")
			table.remove(mine,1)
		end
		Beaconry.seq+=1
		local id=Beaconry.seq
		fires[id]={id=id,userId=player.UserId,pos=pos,log=log.id,tier=log.tier,untilAt=os.time()+B.fireSeconds(log,cape)}
		table.insert(fireOrder,id)
		Beaconry.publishFires()
		return fires[id]
	end
	-- Nearest lit campfire within B.COOK_RANGE of the player (anyone's), or nil.
	local function nearFire(player)
		local root=rootOf(player)
		if not root then return nil end
		local best,bestD
		for _,f in pairs(fires) do
			local d=(root.Position-f.pos).Magnitude
			if d<=B.COOK_RANGE and (not bestD or d<bestD) then best,bestD=f,d end
		end
		return best
	end
	-- Kindle -----------------------------------------------------------------------
	function Beaconry.kindle(player,p,item)
		local c=journal(p)
		local now=os.clock()
		if now<(Beaconry.next[player] or 0) then return "Your striker is still smoking…" end
		local lvl=levelOf(p)
		local striker=B.bestStriker(p.items,function(skill) return levelOf(p,skill) end)
		if not striker then return "You need a Flint Striker to kindle logs (forge one at the Forge: Smithing 1)." end
		local log
		if item==nil or item=="" or item=="best" then
			for i=#B.Logs,1,-1 do
				local l=B.Logs[i]
				if l.level<=lvl and (p.items[l.id] or 0)>0 then log=l break end
			end
			if not log then return "You have no logs you can kindle. Chop some Meadow Timber first." end
		else
			log=B.LogById[item]
			if not log then return "Choose a log to kindle." end
			if lvl<log.level then return log.name.." requires Beaconry "..log.level.."." end
			if (p.items[log.id] or 0)<1 then return "You have no "..log.name.."." end
		end
		local root=rootOf(player)
		if not root then return "Return to your island first." end
		local hit=groundUnder(player,root)
		local okGround,why=B.groundVerdict(hit and chainOf(hit.Instance) or {},player.UserId)
		if not okGround then return why end
		local pos=hit.Position or (root.Position-Vector3.new(0,3,0))
		local okSpace,whySpace=B.spacingVerdict(pos,fireList(),Beaconry.beaconPositions(),Beaconry.busySpots())
		if not okSpace then return whySpace end
		if countFires()>=B.MAX_FIRES and #ownFires(player)==0 then return "Too many fires are burning on the isles right now. Try again shortly." end
		Beaconry.next[player]=now+B.KINDLE_SECONDS
		p.started=true
		gesture(player,"kindle",striker.id)
		safely("hold",Held.set,player,p,striker.id,true) -- §26: the striker is in hand for the strike
		local cape=capeOn(p)
		local chance=if cape then 1 else B.successChance(lvl,log,striker.tier)
		if roll()>=chance then
			c.failed=math.min(B.MAX_COUNT,c.failed+1)
			return "The sparks fail to catch on the "..log.name..". Strike again ("..math.floor(chance*100+.5).."% chance)."
		end
		if not spend(p,{[log.id]=1}) then return "You have no "..log.name.."." end
		local fire=addFire(player,pos,log,cape)
		if not fire then
			p.items[log.id]=(p.items[log.id] or 0)+1
			return "Too many fires are burning on the isles right now. Try again shortly."
		end
		c.kindled[log.id]=math.min(B.MAX_COUNT,(c.kindled[log.id] or 0)+1)
		p.beaconKindled=true
		safely("commission",Logs.event,p,"kindle",log.id) -- Commissions: "kindle" tasks
		safely("xp",grantXp,p,"Beaconry",log.xp)
		return "The "..log.name.." catches! Campfire lit for "..(fire.untilAt-os.time()).."s   ·   +"..log.xp.." Beaconry XP"
	end
	-- Campfire cooking ---------------------------------------------------------------
	local function cookSummary(job)
		local rec=B.cookRecipe(job.recipe)
		local text=nameOf(rec.output).." "..job.done.."/"..job.total.." • +"..job.cooked.." cooked"
		if job.burnt>0 then text..=", "..job.burnt.." burnt" end
		return text.." • +"..job.xp.." Cooking XP"
	end
	local function has(p,costs)
		for id,n in pairs(costs) do if (p.items[id] or 0)<n then return false,"Needs "..n.." "..nameOf(id).."." end end
		return true
	end
	function Beaconry.cook(player,p,item)
		local id,n=B.parseBatch(item)
		if not id then return "Choose a campfire recipe (and how many, up to "..B.MAX_BATCH..")." end
		local rec=B.cookRecipe(id)
		if levelOf(p,"Cooking")<rec.level then return nameOf(rec.output).." requires Cooking "..rec.level.."." end
		-- QC L4: a Data.Recipes meal keeps every Hearth gate (collection tiers included).
		if Data.Recipes[id]==rec then
			local okCraft,whyCraft=Progression.canCraft(p,id)
			if not okCraft then return whyCraft end
		end
		local fire=nearFire(player)
		if not fire then return "Stand beside a lit campfire to cook on it (kindle one in Workshop › Beaconry)." end
		local okHave,why=has(p,rec.costs)
		if not okHave then return why end
		local replaced=Beaconry.jobs[player]~=nil
		Beaconry.jobs[player]={recipe=id,total=n,done=0,cooked=0,burnt=0,xp=0,fire=fire.id,nextAt=os.clock()+B.COOK_SECONDS}
		publishJob(player,Beaconry.jobs[player])
		p.started=true
		return (if replaced then "Switched to " else "Cooking ")..n.."× "..nameOf(rec.output).." on the campfire • "..B.COOK_SECONDS.."s each."
	end
	function Beaconry.stop(player)
		local job=Beaconry.jobs[player]
		if not job then return "You are not cooking on a campfire." end
		Beaconry.jobs[player]=nil
		publishJob(player,nil)
		return "Campfire cooking stopped after "..job.done.."/"..job.total.."."
	end
	function Beaconry.step(player,job)
		local p=live(player)
		if not p or not player.Parent then
			Beaconry.jobs[player]=nil
			safely("publish",publishJob,player,nil)
			return
		end
		local rec=B.cookRecipe(job.recipe)
		local function finish(text)
			Beaconry.jobs[player]=nil
			publishJob(player,nil)
			push(player,text)
		end
		if not alive(player) then return finish("Cooking stopped.") end
		local fire=fires[job.fire]
		local root=rootOf(player)
		if not fire then return finish("The campfire burned down. "..cookSummary(job)) end
		if not root or (root.Position-fire.pos).Magnitude>B.COOK_RANGE then return finish("You stepped away from the campfire. "..cookSummary(job)) end
		if levelOf(p,"Cooking")<rec.level then return finish(cookSummary(job).." • requires Cooking "..rec.level..".") end
		local okHave,why=has(p,rec.costs)
		if not okHave then return finish(cookSummary(job).." • "..why) end
		if Data.Recipes[job.recipe]==rec then
			local okCraft,whyCraft=Progression.canCraft(p,job.recipe)
			if not okCraft then return finish(cookSummary(job).." • "..tostring(whyCraft)) end
		end
		local burnt=roll()<B.burnChance(levelOf(p,"Cooking"),rec)
		if not spend(p,rec.costs) then return finish(cookSummary(job).." • Ingredients missing.") end
		local c=journal(p)
		local text,xp
		if burnt then
			job.burnt+=1
			c.burnt=math.min(B.MAX_COUNT,c.burnt+1)
			xp=0
			text="The "..nameOf(rec.output).." burnt in the flames"
		else
			local before=p.items[rec.output] or 0
			if not safely("grant",collect,p,rec.output,rec.amount) and (p.items[rec.output] or 0)<before+rec.amount then
				for cid,cn in pairs(rec.costs) do p.items[cid]=(p.items[cid] or 0)+cn end
				return finish(cookSummary(job).." • Something went wrong; your ingredients were returned.")
			end
			safely("journal",Journal.count,p,"crafts",rec.output,rec.amount)
			safely("commission",Logs.event,p,"craft",rec.output)
			job.cooked+=rec.amount
			c.cooked=math.min(B.MAX_COUNT,c.cooked+1)
			xp=B.cookXp(rec)
			safely("xp",grantXp,p,"Cooking",xp)
			text="+"..rec.amount.." "..nameOf(rec.output)
		end
		job.xp+=xp
		job.done+=1
		gesture(player,"flip")
		if job.done>=job.total then return finish(text.."   ·   Batch done • "..cookSummary(job)) end
		job.nextAt=os.clock()+B.COOK_SECONDS
		publishJob(player,job)
		push(player,text..(if xp>0 then "   ·   +"..xp.." Cooking XP" else "").."   ·   "..job.done.."/"..job.total)
	end
	-- Beacons ------------------------------------------------------------------------
	local function warm(p,b,now)
		p.buffs[B.WARMTH_ID]={expires=now+B.warmthSeconds(capeOn(p)),stats=table.clone(b.buff)}
	end
	local function buffText(b)
		local parts={}
		for stat,v in pairs(b.buff) do table.insert(parts,"+"..v.." "..(Data.Stats[stat] and Data.Stats[stat].name or stat)) end
		table.sort(parts)
		return table.concat(parts,", ")
	end
	function Beaconry.beacon(player,p,item,prompt)
		local b=type(item)=="string" and B.Beacons[item]
		if not prompt then return "Light beacons at their pyres across the isles." end
		if not b then return "This pyre is cold and silent." end
		local base=prompt:FindFirstAncestorWhichIsA("BasePart")
		local root=rootOf(player)
		local at=base and base.CFrame.Position
		if not base or not root or (root.Position-at).Magnitude>B.BEACON_RANGE then return "Stand at the "..b.name.."." end
		local now=os.time()
		local c=journal(p)
		local state=Beaconry.beacons[item]
		if state and state.untilAt>now then
			warm(p,b,now)
			return b.name.." burns for "..math.ceil((state.untilAt-now)/60).." more min • you bask in its warmth ("..buffText(b)..")."
		end
		if levelOf(p)<b.level then return b.name.." requires Beaconry "..b.level.."." end
		local striker=B.bestStriker(p.items,function(skill) return levelOf(p,skill) end)
		if not striker then return "You need a Flint Striker to light a beacon." end
		-- QC H1: only logs this Beaconry level can kindle feed it.
		local fuel=B.beaconFuel(b,p.items,levelOf(p))
		if not fuel then return "Feed the "..b.name.." "..B.BEACON_LOGS.." "..nameOf(b.log).." (or better logs you can kindle)." end
		if not spend(p,{[fuel.id]=B.BEACON_LOGS}) then return "Feed the "..b.name.." "..B.BEACON_LOGS.." logs." end
		Beaconry.beacons[item]={untilAt=now+B.BEACON_SECONDS,by=player.UserId}
		Beaconry.publishBeacons()
		c.beacons[item]=math.min(B.MAX_COUNT,(c.beacons[item] or 0)+1)
		p.beaconLit=true
		if B.distinctBeacons(c)>=B.NETWORK_BEACONS then p.beaconNetwork=true end
		local w=B.rollWeek(c,B.weekOf(now))
		w.lit=math.min(B.MAX_COUNT,w.lit+1)
		if week.id==w.id then
			local seg=B.weekSeg(now)
			week.segs[seg]=(week.segs[seg] or 0)+1
			recount()
			publishWeek()
		end
		p.started=true
		gesture(player,"kindle",striker.id)
		safely("hold",Held.set,player,p,striker.id,true)
		-- QC H1: the beacon's own tier pays (never the logs spent), for the first
		-- B.BEACON_XP_PER_DAY lightings per isle day on any server.
		local xp=if B.takeBeaconXp(c,B.dayOf(now)) then B.beaconXpFor(b) else 0
		if xp>0 then safely("xp",grantXp,p,"Beaconry",xp) end
		-- Warmth for the lighter and every live journal near the pyre.
		warm(p,b,now)
		local warmed=0
		for other,q in pairs(profiles) do
			local r=other~=player and rootOf(other)
			if r and live(other) and (r.Position-at).Magnitude<=B.WARMTH_RADIUS then
				warm(q,b,now)
				warmed+=1
				push(other,b.name.." was lit by "..tostring(player.Name or "a wayfarer").."! Beacon Warmth: "..buffText(b)..".")
			end
		end
		return b.name.." blazes up! ("..B.BEACON_LOGS.." "..fuel.name..")   ·   "
			..(if xp>0 then "+"..xp.." Beaconry XP" else "no XP (today's "..B.BEACON_XP_PER_DAY.." beacon lightings already paid)").."   ·   Warmth: "..buffText(b)
			..(if warmed>0 then " (shared with "..warmed..")" else "").."   ·   Week: "..week.total.."/"..B.WEEK_GOAL
	end
	function Beaconry.claim(player,p)
		local c=journal(p)
		local w=B.weekOf(os.time())
		local ok,why=B.canClaim(c,w,if week.id==w then week.total else 0)
		-- QC M2: below the goal, re-read the shared total before refusing (rate-limited per server).
		if not ok and week.id==w and c.week.id==w and c.week.lit>=1 and not c.week.claimed and week.total<B.WEEK_GOAL then
			local now=os.clock()
			if now-week.claimReadAt>=B.CLAIM_REFRESH then
				week.claimReadAt=now
				Beaconry.read()
				ok,why=B.canClaim(c,w,if week.id==w then week.total else 0)
			end
		end
		if not ok then return why end
		c.week.claimed=true
		c.weeks=math.min(10000,c.weeks+1)
		local xp=B.weekXp(levelOf(p))
		safely("xp",grantXp,p,"Beaconry",xp)
		return "The isles burned bright this week! +"..xp.." Beaconry XP."
	end
	-- Community total (cross-server, one key per UTC week) ------------------------------
	-- QC M2: re-read the shared total (GetAsync); our acknowledged lightings are inside it.
	function Beaconry.read()
		if week.busy or not store then return false end
		week.busy=true
		local id=week.id
		local ok,value=pcall(function() return store:GetAsync(B.WEEK_KEY..id) end)
		week.busy=false
		if ok and week.id==id then
			week.shared=math.max(week.shared,B.weekSum(value))
			week.loaded=true
			week.readAt=os.clock()+B.WEEK_REFRESH
			recount()
			publishWeek()
			return true
		end
		return false
	end
	-- QC M3: write this server's segment counts idempotently (B.weekMerge).
	function Beaconry.flush(force)
		if not store then return end
		if week.busy then
			if not force then return end
			for _=1,50 do if not week.busy then break end task.wait(0.1) end
			if week.busy then return end
		end
		local now=os.clock()
		if not force and now<week.flushAt then return end
		week.flushAt=now+B.FLUSH
		recount()
		if week.pending<=0 then
			if force or (week.loaded and now<week.readAt) then return end
			Beaconry.read()
			return
		end
		local id,cur=week.id,B.weekSeg(os.time())
		local sent={}
		for seg,n in pairs(week.segs) do
			if seg>=cur-1 then sent[seg]=n
			elseif (week.acked[seg] or 0)<n then week.acked[seg]=n end -- older than a fold window: never resent (no double count)
		end
		week.busy=true
		local ok,result=pcall(function()
			return store:UpdateAsync(B.WEEK_KEY..id,function(old)
				return B.weekMerge(old,jobId,sent,os.time())
			end)
		end)
		week.busy=false
		if ok and week.id==id then
			for seg,n in pairs(sent) do week.acked[seg]=math.max(week.acked[seg] or 0,n) end
			week.shared=math.max(week.shared,B.weekSum(result))
			week.loaded=true
			week.readAt=os.clock()+B.WEEK_REFRESH
		end
		recount()
		publishWeek()
	end
	function Beaconry.tick()
		local t=os.time()
		-- Weeks roll forward only.
		local w=B.weekOf(t)
		if w>week.id then
			week.id,week.total,week.pending,week.shared,week.loaded,week.flushAt,week.readAt=w,0,0,0,false,0,0
			week.segs,week.acked={},{}
			publishWeek()
		end
		local burnt={}
		for id,f in pairs(fires) do if f.untilAt<=t then table.insert(burnt,id) end end
		table.sort(burnt)
		for _,id in ipairs(burnt) do removeFire(id,"Your campfire burned down") end
		if #burnt>0 then Beaconry.publishFires() end
		local dark=false
		for id,b in pairs(Beaconry.beacons) do if b.untilAt<=t then Beaconry.beacons[id]=nil; dark=true end end
		if dark then Beaconry.publishBeacons() end
		local due={}
		local now=os.clock()
		for player,job in pairs(Beaconry.jobs) do if now>=job.nextAt then table.insert(due,player) end end
		for _,player in ipairs(due) do
			local job=Beaconry.jobs[player]
			if job then
				local ok,err=pcall(Beaconry.step,player,job)
				if not ok then Beaconry.jobs[player]=nil; (warn or print)("Beaconry step failed: "..tostring(err)) end
			end
		end
		if not week.busy and now>=week.flushAt then task.spawn(Beaconry.flush) end
	end
	function Beaconry.action(player,p,verb,item,prompt)
		if verb=="kindle" then return Beaconry.kindle(player,p,item)
		elseif verb=="fireCook" then return Beaconry.cook(player,p,item)
		elseif verb=="fireStop" then return Beaconry.stop(player)
		elseif verb=="beaconLight" then return Beaconry.beacon(player,p,item,prompt)
		elseif verb=="beaconClaim" then return Beaconry.claim(player,p) end
		return "Unknown action."
	end
	function Beaconry.state(player,p)
		local c=journal(p)
		local t,now=os.time(),os.clock()
		local mine={}
		for _,f in ipairs(ownFires(player)) do table.insert(mine,{id=f.id,log=f.log,left=math.max(0,f.untilAt-t)}) end
		local near=nearFire(player)
		local job=Beaconry.jobs[player]
		local beacons={}
		for id,b in pairs(Beaconry.beacons) do if b.untilAt>t then beacons[id]=b.untilAt-t end end
		local total=if week.id==c.week.id then week.total else 0
		local can=B.canClaim(c,week.id,total)
		local striker=B.bestStriker(p.items,function(skill) return levelOf(p,skill) end)
		return {
			fires=mine,near=near and {id=near.id,log=near.log,left=math.max(0,near.untilAt-t),mine=near.userId==player.UserId} or nil,
			job=job and {recipe=job.recipe,done=job.done,total=job.total,cooked=job.cooked,burnt=job.burnt,xp=job.xp,nextIn=math.max(0,job.nextAt-now)} or nil,
			beacons=beacons,week={id=week.id,total=total,goal=B.WEEK_GOAL,lit=c.week.lit,claimed=c.week.claimed,canClaim=can==true,resetIn=B.weekResetIn(t)},
			kindled=c.kindled,lit=c.beacons,failed=c.failed,cooked=c.cooked,burnt=c.burnt,ash=c.ash,weeks=c.weeks,
			kindleIn=math.max(0,(Beaconry.next[player] or 0)-now),striker=striker and striker.id or nil,everflame=capeOn(p),
			burning=countFires(),
		}
	end
	function Beaconry.forget(player)
		-- Fires keep burning for everyone (owned by UserId: a rejoin keeps them; a
		-- kindler who has left gets no ash).
		Beaconry.jobs[player],Beaconry.next[player],Beaconry.gseq[player]=nil,nil,nil
	end
	setWorld("BeaconryFires","")
	setWorld("BeaconryBeacons","")
	publishWeek()
	task.spawn(function()
		while task.wait(B.TICK) do Beaconry.tick() end
	end)
end
-- <<< END Beaconry <<<
------------------------------------------------------------------------------
------------------------------------------------------------------------------
-- World Art & Regions (World Art & Regions team; self-contained section,
-- docs/DEPTH-CONTRACT.md §30). Regional quest chains on the Journal framework,
-- regional shops and warp scrolls. Profile: p.regionQuests = {accepted={[quest]=true},
-- talked={[role]=true}, visited={[landmark]=true}, warps={[region]=true},
-- base={[quest]={[objective index]=lifetime total at acceptance}}} (bounded to known
-- ids by Regions.migrate, so saves stay rejoin-safe). Regional kills / collect /
-- gather objectives count progress since acceptance (have = lifetime - base);
-- Journal quests keep lifetime totals. Shop purchases (rqBuy, warpBuy) go
-- straight to p.items: bought goods never count as collection, log, museum or
-- mastery progress. Regions.warpAt[UserId] = warp cooldown expiry (os.clock);
-- expired entries are pruned when players leave (an unexpired one outlives a
-- quick rejoin). Verbs:
--   rqAccept <quest>          at its giver (within RA.TALK_RADIUS), requirements met
--   rqTalk <role>             at that NPC; records the talk for accepted quests that need it
--   rqClaim <quest[:Skill]>   at its giver; Journal.claimQuest (lamps name a skill)
--   rqBuy <role:i>            regional shop offer i, at that shopkeeper
--   warpBuy / warpLearn <region>   at the Warp Keeper: buy a scroll / read one (learn the warp)
--   warpTo <region>           at the Warp Keeper: travel to the region's entrance anchor
--                             (learned warp, region access, travel gate, cooldown)
--   landmark <id>             prompt-only (IsleAction "landmark"): survey a landmark
-- Quests with a giver must be accepted before any claim (NPC or Journal).
------------------------------------------------------------------------------
do
	local RA=Data.RegionArt
	local function bucket(p)
		local r=p.regionQuests
		if type(r)~="table" then r={} p.regionQuests=r end
		for _,key in ipairs({"accepted","talked","visited","warps","base"}) do if type(r[key])~="table" then r[key]={} end end
		return r
	end
	-- Regional objectives measured since acceptance: objective table -> {quest, index}.
	local SINCE={kills=true,collect=true,gather=true}
	local owner={}
	for _,q in ipairs(RA.Quests) do
		for i,o in ipairs(q.objectives) do if SINCE[o.kind] then owner[o]={q=q,i=i} end end
	end
	local scrollRegion={}
	for _,w in ipairs(RA.Warps) do scrollRegion[w.scroll]=w.region end
	local function addItems(p,item,n) p.items[item]=(p.items[item] or 0)+n end -- bought, not collected
	function Regions.migrate(p)
		local old=type(p.regionQuests)=="table" and p.regionQuests or {}
		local r={accepted={},talked={},visited={},warps={},base={}}
		for id,v in pairs(type(old.accepted)=="table" and old.accepted or {}) do if v==true and RA.QuestById[id] then r.accepted[id]=true end end
		for role,v in pairs(type(old.talked)=="table" and old.talked or {}) do if v==true and RA.FolkByRole[role] then r.talked[role]=true end end
		for id,v in pairs(type(old.visited)=="table" and old.visited or {}) do if v==true and RA.LandmarkById[id] then r.visited[id]=true end end
		for region,v in pairs(type(old.warps)=="table" and old.warps or {}) do if v==true and RA.WarpByRegion[region] then r.warps[region]=true end end
		for id,list in pairs(type(old.base)=="table" and old.base or {}) do
			local q=r.accepted[id] and RA.QuestById[id]
			if q and type(list)=="table" then
				local clean={}
				for i,o in ipairs(q.objectives) do
					local n=tonumber(list[i])
					if SINCE[o.kind] and n and n==n and n>=0 then clean[i]=math.floor(n) end
				end
				r.base[id]=clean
			end
		end
		p.regionQuests=r
	end
	-- Warps known: learned scrolls plus quest unlocks (derived, never stored twice).
	function Regions.warps(p)
		local out=table.clone(bucket(p).warps)
		for id in pairs(p.questsDone or {}) do
			local q=Data.QuestById[id]
			local warp=q and q.rewards.unlock and q.rewards.unlock.warp
			if warp then out[warp]=true end
		end
		return out
	end
	function Regions.state(p)
		local r=bucket(p)
		return {accepted=table.clone(r.accepted),talked=table.clone(r.talked),visited=table.clone(r.visited),warps=Regions.warps(p)}
	end
	-- New objective kinds on the Journal (talk / visit).
	local measure=Journal.measure
	function Journal.measure(p,o)
		if o.kind=="talk" then return if bucket(p).talked[o.npc] then 1 else 0,1
		elseif o.kind=="visit" then return if bucket(p).visited[o.landmark] then 1 else 0,1 end
		local own=owner[o]
		if own then
			local have,need=measure(p,o)
			local r=bucket(p)
			if not r.accepted[own.q.id] then return 0,need end
			-- Accepted before baselines existed: lifetime totals (legacy saves).
			local base=r.base[own.q.id] and r.base[own.q.id][own.i] or 0
			return math.max(0,have-base),need
		end
		return measure(p,o)
	end
	-- Giver quests are accepted before they can be handed in (NPC or Journal).
	local claim=Journal.claimQuest
	function Journal.claimQuest(p,item)
		local id=string.match(item or "","^(%w+)")
		local q=id and RA.QuestById[id]
		if q and not p.questsDone[id] and not bucket(p).accepted[id] then
			return "Speak with "..RA.FolkByRole[q.giver].name.." to take on "..q.title.." first."
		end
		local result=claim(p,item)
		if q and p.questsDone[id] then
			-- Talks only count for the quests that asked; clear the ones no open quest needs.
			local r=bucket(p)
			r.base[id]=nil
			for role in pairs(r.talked) do
				local needed=false
				for _,other in ipairs(RA.Quests) do
					if r.accepted[other.id] and not p.questsDone[other.id] then
						for _,o in ipairs(other.objectives) do if o.kind=="talk" and o.npc==role then needed=true end end
					end
				end
				if not needed then r.talked[role]=nil end
			end
		end
		return result
	end
	-- Live NPC position by role (Workspace.Townsfolk, placed by npc.server.lua).
	local function npcNear(player,role)
		local root=player.Character and player.Character:FindFirstChild("HumanoidRootPart")
		local folder=workspace:FindFirstChild("Townsfolk")
		if not root or not folder then return false end
		for _,model in ipairs(folder:GetChildren()) do
			if model:GetAttribute("TownsfolkRole")==role then
				local npcRoot=model:FindFirstChild("HumanoidRootPart")
				if npcRoot and (npcRoot.Position-root.Position).Magnitude<=RA.TALK_RADIUS then return true end
			end
		end
		return false
	end
	local function away(role)
		local f=RA.FolkByRole[role]
		return "Find "..(if f then f.name else "them").." to do that."
	end
	local function itemName(id) local def=Data.Items[id]; return if def then def.name else tostring(id) end
	function Regions.action(player,p,verb,item,prompt)
		local r=bucket(p)
		if verb=="landmark" then
			local l=type(item)=="string" and RA.LandmarkById[item]
			if not prompt or not l then return "Survey a landmark in person." end
			if r.visited[l.id] then return l.name.." is already in your survey log." end
			r.visited[l.id]=true
			p.started=true
			return "Surveyed "..l.name.."   ·   "..RA.Regions[l.region].epithet
		elseif verb=="rqAccept" then
			local q=type(item)=="string" and RA.QuestById[item]
			if not q then return "That quest is not on offer." end
			if p.questsDone[q.id] then return q.title.." is already complete." end
			if r.accepted[q.id] then return q.title.." is already in your Journal." end
			if not npcNear(player,q.giver) then return away(q.giver) end
			local ok,missing=Journal.met(p,q.requires)
			if not ok then return q.title.." requires: "..Data.describeCheck(missing).."." end
			-- Baselines: kills / collect / gather count from here on.
			local base={}
			for i,o in ipairs(q.objectives) do if SINCE[o.kind] then base[i]=(measure(p,o)) end end
			r.base[q.id]=base
			r.accepted[q.id]=true
			p.started=true
			local steps={}
			for _,o in ipairs(q.objectives) do table.insert(steps,Data.describeCheck(o)) end
			return "Quest accepted • "..q.title..": "..table.concat(steps,", ").."."
		elseif verb=="rqTalk" then
			local f=type(item)=="string" and RA.FolkByRole[item]
			if not f then return "Nobody by that name." end
			if not npcNear(player,f.role) then return away(f.role) end
			local wanted=false
			for _,q in ipairs(RA.Quests) do
				if r.accepted[q.id] and not p.questsDone[q.id] then
					for _,o in ipairs(q.objectives) do if o.kind=="talk" and o.npc==f.role then wanted=true end end
				end
			end
			if not wanted then return f.name.." nods politely. Nobody sent you here." end
			if r.talked[f.role] then return "You've already spoken with "..f.name.."." end
			r.talked[f.role]=true
			p.started=true
			return f.name..": \"Good, you came. Tell them I'm ready.\"   ·   Quest step complete."
		elseif verb=="rqClaim" then
			local id=string.match(type(item)=="string" and item or "","^(%w+)")
			local q=id and RA.QuestById[id]
			if not q then return "That quest is not in your journal." end
			if not npcNear(player,q.giver) then return away(q.giver) end
			return Journal.claimQuest(p,item)
		elseif verb=="rqBuy" then
			-- §31 shop quantities: "Role:i[:qty]" buys qty lots at the same per-lot price.
			local base,qty=Data.Features.splitQty(item,2)
			local role,index=string.match(base or "","^(%w+):(%d+)$")
			local f=role and RA.FolkByRole[role]
			local offer=f and f.shop and f.shop[tonumber(index)]
			if not offer then return "That isn't for sale." end
			if not npcNear(player,f.role) then return away(f.role) end
			local warp=scrollRegion[offer.item]
			if warp and Regions.warps(p)[warp] then return "You already know the warp to "..Data.RegionById[warp].name.."." end
			if warp and qty>1 then return "One scroll is all you need." end
			local price=offer.price*qty
			local stockKey=Data.Systems.Stock.key("rq",f.role,offer.item) -- §33 per-player daily stock (units)
			local stockProblem=Systems.stockCheck(p,stockKey,offer.amount*qty,itemName(offer.item))
			if stockProblem then return stockProblem end
			if (p.coins or 0)<price then return "You need "..price.." coins for that." end
			p.coins-=price
			addItems(p,offer.item,offer.amount*qty)
			Systems.stockTake(p,stockKey,offer.amount*qty)
			p.started=true
			return "Bought "..(offer.amount*qty).."× "..itemName(offer.item).." for "..price.." coins."
		end
		-- Warps: always at the Warp Keeper.
		local w=type(item)=="string" and RA.WarpByRegion[item]
		if not w then return "Name a charted region." end
		local name=Data.RegionById[w.region].name
		if not npcNear(player,"WarpKeeper") then return away("WarpKeeper") end
		local known=Regions.warps(p)
		if verb=="warpBuy" then
			if known[w.region] then return "You already know the warp to "..name.."." end
			if (p.coins or 0)<w.price then return "A scroll to "..name.." costs "..w.price.." coins." end
			p.coins-=w.price
			addItems(p,w.scroll,1)
			p.started=true
			return "Bought "..itemName(w.scroll)..". Read it to learn the warp."
		elseif verb=="warpLearn" then
			if known[w.region] then return "You already know the warp to "..name.."." end
			if (p.items[w.scroll] or 0)<1 then return "You have no "..itemName(w.scroll).."." end
			p.items[w.scroll]-=1
			r.warps[w.region]=true
			p.started=true
			return "Warp learned • "..name..". Ilsabet can send you there any time."
		elseif verb=="warpTo" then
			if not known[w.region] then return "You haven't learned the warp to "..name.." yet." end
			if not regionAllowed(p,w.region) then return regionDenied(w.region) end
			local now=os.clock()
			local ready=Regions.warpAt[player.UserId]
			if ready and now<ready then return "The thread is still settling ("..math.ceil(ready-now).."s)." end
			local gate=ServerStorage:FindFirstChild("IsleTravelGate")
			if not gate then return "The warp will not open right now." end
			local okGate,verdict=pcall(gate.Invoke,gate,player)
			if not okGate or verdict~=true then return if okGate and type(verdict)=="string" then verdict else "The warp will not open right now." end
			local a=Trails.anchor(w.anchor)
			local character=player.Character
			local root=character and character:FindFirstChild("HumanoidRootPart")
			if not a or not root then return "The warp will not open right now." end
			Regions.warpAt[player.UserId]=now+RA.WARP_COOLDOWN
			player:SetAttribute("FastTravelAt",os.clock()) -- known fast travel (Aether Mote pickup checks)
			character:PivotTo(CFrame.new(a.CFrame.Position+Vector3.new(0,4,0)))
			root.AssemblyLinearVelocity=Vector3.zero
			return "Warped to "..name.."."
		end
		return "Unknown action."
	end
	-- Leaving prunes every expired warp cooldown (the leaver's too); an unexpired
	-- one stays until it lapses, so a quick rejoin cannot skip it.
	Players.PlayerRemoving:Connect(function()
		local now=os.clock()
		for id,ready in pairs(Regions.warpAt) do if ready<=now then Regions.warpAt[id]=nil end end
	end)
end
------------------------------------------------------------------------------
-- MMO Features (Feature Gap team; docs/DEPTH-CONTRACT.md §31). Data in the
-- "MMO Features" section of shared/GameData.lua.
-- * Isle Renown: an account level DERIVED from the journal (Data.Renown.breakdown)
--   every snapshot. p.renown = {xp = highest total ever, level, species = {[petId]
--   = true} (ever adopted), retro = true}. The first load after the update credits
--   all existing progress once (silently, one summary note); because renown is a
--   pure function of progress it can never count anything twice, and the stored
--   maximum means a level never drops (released pets, emptied museum...).
--   Rewards: bag slots (Progression.accessorySlots reads p.renown.level) and
--   p.perkStats.renown (Health ≤ 20, Defense ≤ 5: Data.PerkBudget). Player
--   attributes RenownLevel / RenownTitle / RenownColor drive nameplates.
-- * Wayfarer's Path: p.guide = {done = {[step] = true}, flags = {visit, talk,
--   sell}, complete, skipped}. Steps are paid once when completed live; the
--   first load marks satisfied steps done unpaid, and veterans skip the path.
--   Verb guideTalk at Pell (the Guide) raises the talk flag.
-- * Announcements: Features.announce(p, entry) queues COLLECTION UNLOCKED,
--   collection / skill / renown level-ups and path steps; every snapshot carries
--   the player's recent ring (announce = {seq, list}, ≤ 12 entries, 30 s) so a
--   toast survives a snapshot another script consumed; clients dedupe by seq.
--   The queue is weak-keyed by profile and, with the ring and the renown cache,
--   cleared by forget() (Features.forget) after the final save, so an announce
--   during close() can never pin a profile. A full queue / ring drops the oldest
--   ordinary entry first (F.trimAnnouncements): renown and path entries stay.
-- * Cost: the renown breakdown is recomputed only when an announced event
--   (skill / collection level, path step) marks the profile dirty, or every
--   RENOWN_INTERVAL seconds for the other sources; Magical Power is computed
--   once per snapshot and passed to refresh / resonanceState / applyStats.
-- * Resonance: p.resonance = {id, at}. resonanceVisit (at the Resonance Keeper)
--   opens the atlas page for R.VISIT_SECONDS; resonanceSet <template> there:
--   first tuning free, a change costs R.SWITCH_FEE coins after R.SWITCH_COOLDOWN.
--   Stats = Data.Resonance.stats(id, Magical Power) in p.perkStats.resonance.
------------------------------------------------------------------------------
do
	local F,RN,G,R=Data.Features,Data.Renown,Data.Features.Guide,Data.Resonance
	local whole=F.whole
	local pending=setmetatable({},{__mode="k"}) -- profile -> queued announcements (flushed every snapshot; weak + cleared in forget)
	local dirty=setmetatable({},{__mode="k"})   -- profile -> true when a renown input changed since the cached breakdown
	local cache={}   -- player -> {p, b = renown breakdown, at = os.clock()} (cleared in forget)
	local rings={}   -- player -> {seq, list} (cleared in forget)
	local RING_SECONDS,RING_MAX=30,F.ANNOUNCE_MAX
	local RENOWN_INTERVAL=5 -- seconds a cached breakdown serves snapshots when nothing marked it dirty
	-- Move a profile's queued announcements into the player's recent ring.
	local function toRing(player,p)
		local list=pending[p]
		if not list then return end
		pending[p]=nil
		local ring=rings[player]
		if not ring then ring={seq=0,list={}}; rings[player]=ring end
		for _,entry in ipairs(list) do
			ring.seq+=1
			local copy=table.clone(entry)
			copy.seq,copy.at=ring.seq,os.clock()
			table.insert(ring.list,copy)
		end
		F.trimAnnouncements(ring.list,RING_MAX) -- oldest ordinary entries first; renown / path entries stay
	end
	function Features.announce(p,entry)
		local list=pending[p]
		if not list then list={}; pending[p]=list end
		table.insert(list,entry)
		F.trimAnnouncements(list,RING_MAX)
		-- Skill / collection levels and path steps change renown inputs.
		-- Renown inputs only: §33 objective and goal toasts never change renown (QC L6).
		if entry.kind~="renown" and entry.kind~="objective" and entry.kind~="goal" and entry.kind~="workerRecipe" then dirty[p]=true end
	end
	-- Called by forget() after the final save (never before: close() may still announce).
	function Features.forget(player,p)
		rings[player],cache[player]=nil,nil
		if p then pending[p],dirty[p]=nil,nil end
	end
	local function renownOf(p)
		local r=p.renown
		if type(r)~="table" then r={}; p.renown=r end
		r.xp=whole(r.xp); r.level=whole(r.level)
		if type(r.species)~="table" then r.species={} end
		return r
	end
	local function guideOf(p)
		local g=p.guide
		if type(g)~="table" then g={}; p.guide=g end
		for _,key in ipairs({"done","flags"}) do if type(g[key])~="table" then g[key]={} end end
		return g
	end
	local function resonanceOf(p)
		local r=p.resonance
		if type(r)~="table" then r={}; p.resonance=r end
		if r.id~=nil and not (type(r.id)=="string" and R.ById[r.id]) then r.id=nil end
		r.at=whole(r.at)
		return r
	end
	local function stepsDone(p)
		local n=0
		for _,s in ipairs(G.Steps) do if guideOf(p).done[s.id] then n+=1 end end
		return n
	end
	local function noteSpecies(p)
		local r=renownOf(p)
		for _,pet in ipairs(type(p.pets)=="table" and p.pets or {}) do
			if type(pet)=="table" and type(pet.id)=="string" and Data.PetById[pet.id] and not r.species[pet.id] then
				r.species[pet.id]=true
				dirty[p]=true
			end
		end
		return r
	end
	local function breakdown(p)
		local r=noteSpecies(p)
		-- Veterans who skipped the path earn no path renown (only steps walked count).
		local g=guideOf(p)
		return RN.breakdown(p,Progression,{species=r.species,guideSteps=if g.skipped then 0 else stepsDone(p)})
	end
	-- The cached breakdown unless dirty, stale or for another profile.
	local function cachedBreakdown(player,p)
		noteSpecies(p)
		local c=cache[player]
		local now=os.clock()
		if c and c.p==p and not dirty[p] and now-c.at<RENOWN_INTERVAL then return c.b end
		dirty[p]=nil
		local b=breakdown(p)
		cache[player]={p=p,b=b,at=now}
		return b
	end
	local function guideCtx(p) return {warps=Regions.warps(p)} end
	-- Polish QC L1: Ironman is never sealed while in a crew (crews are single-mode;
	-- coop.server.lua publishes CoopId while the player is a member).
	function Features.inCrew(player)
		local ok,id=pcall(function() return player:GetAttribute("CoopId") end)
		return ok and id~=nil
	end
	local function totalLevel(p)
		local total=0
		for _,skill in ipairs(Data.SkillOrder) do total+=level(p.xp[skill]) end
		return total
	end
	-- Load: sanitise, credit existing progress once (renown), seed the path.
	function Features.migrate(p)
		local first=type(p.renown)~="table"
		local r=renownOf(p)
		for id,v in pairs(r.species) do if v~=true or not Data.PetById[id] then r.species[id]=nil end end
		local guideFirst=type(p.guide)~="table"
		local g=guideOf(p)
		for id,v in pairs(g.done) do if v~=true or not G.StepById[id] then g.done[id]=nil end end
		for id,v in pairs(g.flags) do if v~=true or not G.Flags[id] then g.flags[id]=nil end end
		g.complete=g.complete==true or nil
		g.skipped=g.skipped==true or nil
		g.owed=math.min(whole(g.owed),G.MAX_OWED)
		g.paid=if g.paid~=nil then math.min(whole(g.paid),G.MAX_OWED) else nil -- §43 QC L1: Path coins paid to date (guideClaim)
		-- Polish QC (lead decision): schema 2 moved the journal-mode step to the front
		-- of the Path. Progress is keyed by step id (done / flags), so no index is
		-- rewritten: an unfinished v1 Path keeps every step it walked and now shows
		-- the journal mode as its open first step (Standard only once started); a
		-- finished one stays finished below, unpaid. Future reorders bump G.VERSION.
		g.v=G.VERSION
		-- Polish: journal mode is "standard" | "ironman" | nil (an Ironman flag wins).
		if p.ironman==true then p.accountMode="ironman"
		elseif p.accountMode~="standard" then p.accountMode=nil end
		-- A Path finished before the journal-mode step existed stays finished (no new pay).
		if g.complete then for _,s in ipairs(G.Steps) do g.done[s.id]=true end end
		if guideFirst then
			local veteran=totalLevel(p)>=G.VETERAN_TOTAL_LEVEL or (tonumber(p.questCompleted) or 0)>=G.VETERAN_CONTRACTS
			local ctx=guideCtx(p)
			for _,s in ipairs(G.Steps) do
				if veteran then g.done[s.id]=true; if s.flag then g.flags[s.flag]=true end
				elseif not s.flag and G.satisfied(p,s,ctx) then g.done[s.id]=true end
			end
			if veteran then g.complete=true; g.skipped=true end
		end
		resonanceOf(p)
		if first then
			-- Retroactive credit, exactly once: the derived total of everything already earned.
			local b=breakdown(p)
			r.xp=b.total
			r.level=RN.levelFor(r.xp)
			r.retro=true
			if r.level>0 then note(p,RN.NAME.." awakened: level "..r.level.." from your past deeds ("..r.xp.." renown).") end
		else
			r.retro=r.retro==true or nil
			-- A tampered save can never lift the level past its own XP.
			r.level=math.min(r.level,RN.levelFor(r.xp))
		end
	end
	-- Sidebar step "Visit Compass Quay": the rider stands on the Compass Quay isle.
	local function onHub(player)
		local ok,inside=pcall(function()
			local root=player.Character and player.Character:FindFirstChild("HumanoidRootPart")
			local folder=workspace:FindFirstChild("Islands")
			local isle=folder and folder:FindFirstChild("Compass Quay")
			if not root or not isle then return false end
			local centre,radius=isle:GetAttribute("IslandCenter"),isle:GetAttribute("IslandRadius")
			if typeof(centre)~="Vector3" or type(radius)~="number" then return false end
			local d=root.Position-centre
			return Vector3.new(d.X,0,d.Z).Magnitude<=radius+12 and math.abs(d.Y)<=60
		end)
		return ok and inside==true
	end
	function Features.flag(p,flag)
		if not G.Flags[flag] then return end
		guideOf(p).flags[flag]=true
	end
	local function setAttr(player,key,value)
		if player:GetAttribute(key)~=value then player:SetAttribute(key,value) end
	end
	-- Every snapshot: onboarding steps, renown (level-ups, perks, nameplate) and resonance.
	function Features.refresh(player,p,power)
		local g=guideOf(p)
		if not g.complete then
			if not g.flags.visit and onHub(player) then g.flags.visit=true end
			local ctx=guideCtx(p)
			local progressed=false
			for _,s in ipairs(G.Steps) do
				if not g.done[s.id] and G.satisfied(p,s,ctx) then
					-- Completed live: its coins wait in g.owed until guideClaim (never paid twice).
					g.done[s.id]=true
					g.owed=whole(g.owed)+s.coins
					Features.announce(p,{kind="guide",title=s.title,coins=s.coins})
					progressed=true
				end
			end
			if progressed and stepsDone(p)<#G.Steps then Features.announce(p,{kind="objective",title=G.view(g).title}) end
			if stepsDone(p)>=#G.Steps then
				g.complete=true
				g.owed=whole(g.owed)+G.COMPLETE_COINS
				Features.announce(p,{kind="guide",title="Path complete",coins=G.COMPLETE_COINS})
				note(p,G.NAME.." complete! Claim your rewards from Pell or Menu › Renown.")
			end
		end
		local r=renownOf(p)
		local b=cachedBreakdown(player,p)
		if b.total>r.xp then r.xp=b.total end
		local reached=RN.levelFor(r.xp)
		if reached>r.level then
			-- Announce at most the last three levels of a big jump.
			for lvl=math.max(r.level+1,reached-2),reached do
				Features.announce(p,{kind="renown",level=lvl,reward=RN.rewardText(lvl)})
			end
			note(p,RN.NAME.." "..reached.."!")
			r.level=reached
		end
		p.perkStats=type(p.perkStats)=="table" and p.perkStats or {}
		local perk=RN.stats(r.level)
		p.perkStats.renown=if next(perk) then perk else nil
		local res=resonanceOf(p)
		local tuned=if res.id then R.stats(res.id,power or Progression.magicalPower(p)) else {}
		p.perkStats.resonance=if next(tuned) then tuned else nil
		local tier=RN.tier(r.level)
		setAttr(player,"RenownLevel",r.level)
		setAttr(player,"RenownTitle",tier.title)
		setAttr(player,"RenownColor",tier.color)
		toRing(player,p) -- move this profile's queue into the player's recent ring
	end
	-- §39 QC L1: a toast-only push ({announce = ring}) for news that changes
	-- nothing else (another player's Diamond catch): no full snapshot is built.
	function Features.toastPayload(player,p)
		toRing(player,p)
		return {announce=Features.announceState(player)}
	end
	function Features.announceState(player)
		local ring=rings[player]
		if not ring then return {seq=0,list={}} end
		local now=os.clock()
		while ring.list[1] and now-ring.list[1].at>RING_SECONDS do table.remove(ring.list,1) end
		local out={}
		for i,entry in ipairs(ring.list) do
			local e=table.clone(entry)
			e.at=nil
			out[i]=e
		end
		return {seq=ring.seq,list=out}
	end
	function Features.renownState(player,p)
		local r=renownOf(p)
		local c=player and cache[player]
		local b=if c and c.p==p then c.b else breakdown(p)
		-- Rows carry only {id, xp, count}: names and hints are static (Data.Renown.SourceById).
		local sources={}
		for _,s in ipairs(RN.Sources) do
			local row=b.sources[s.id]
			table.insert(sources,{id=s.id,xp=row.xp,count=row.count})
		end
		local tier=RN.tier(r.level)
		return {level=r.level,xp=r.xp,into=r.xp-r.level*RN.XP_PER_LEVEL,need=RN.XP_PER_LEVEL,title=tier.title,color=tier.color,
			slots=RN.slots(r.level),stats=RN.stats(r.level),sources=sources,next=RN.nextUnlocks(r.level,6)}
	end
	function Features.guideState(p)
		local g=guideOf(p)
		local view=G.view(g)
		view.owed=whole(g.owed)
		-- Polish: per-step marks for Pell's checklist ("1" done, "0" open, in step order).
		local marks={}
		for i,s in ipairs(G.Steps) do marks[i]=if g.done[s.id] then "1" else "0" end
		view.marks=table.concat(marks)
		return view
	end
	function Features.resonanceState(player,p,power)
		local res=resonanceOf(p)
		power=power or Progression.magicalPower(p)
		local now=os.time()
		return {id=res.id,power=power,stats=if res.id then R.stats(res.id,power) else {},
			fee=if res.id then R.SWITCH_FEE else 0,readyIn=if res.id then math.max(0,res.at+R.SWITCH_COOLDOWN-now) else 0,
			visitIn=math.max(0,(tonumber(player:GetAttribute("ResonanceUntil")) or 0)-now)}
	end
	-- Live NPC check by role (Workspace.Townsfolk, placed by npc.server.lua).
	local TALK_RADIUS=Data.RegionArt.TALK_RADIUS or 14
	local function npcNear(player,role)
		local root=player.Character and player.Character:FindFirstChild("HumanoidRootPart")
		local folder=workspace:FindFirstChild("Townsfolk")
		if not root or not folder then return false end
		for _,model in ipairs(folder:GetChildren()) do
			if model:GetAttribute("TownsfolkRole")==role then
				local npcRoot=model:FindFirstChild("HumanoidRootPart")
				if npcRoot and (npcRoot.Position-root.Position).Magnitude<=TALK_RADIUS then return true end
			end
		end
		return false
	end
	function Features.action(player,p,verb,item,prompt)
		if verb=="guideTalk" then
			if not npcNear(player,"Guide") then return "Find Pell Ashgrove in Compass Quay." end
			local g=guideOf(p)
			if g.complete then return "Pell: \"You've walked the whole Wayfarer's Path. The isles are yours!\"" end
			if g.flags.talk then return "Pell: \"Keep following the Objective in your sidebar.\"" end
			g.flags.talk=true
			g.flags.visit=true -- Pell stands in Compass Quay
			return "Pell: \"Glad you found me! Your sidebar Objective shows each step of the Wayfarer's Path.\""
		elseif verb=="guideMode" then
			-- Polish: the Path's final step. Standard always; Ironman needs the confirm
			-- token and follows the ironman verb's rule (only before any progression).
			if not npcNear(player,"Guide") then return "Find Pell Ashgrove in Compass Quay to choose your journal mode." end
			if p.ironman then p.accountMode="ironman"; return "Your journal is already an Ironman journal. It cannot be undone." end
			-- Choosing at Pell also counts as finding him (Path steps visit / talk).
			local g=guideOf(p)
			if item==G.MODE_STANDARD then
				p.accountMode="standard"
				g.flags.talk=true; g.flags.visit=true
				return "Pell: \"A Standard journal it is: trade, bid and hunt with anyone.\""
			elseif item==G.MODE_IRONMAN then
				if p.started then return "Ironman can only be sealed before any progression. Your journal stays Standard; choose Standard to continue the Path." end
				if Features.inCrew(player) then return "Ironman can't be sealed while you are in a crew. Leave your crew first, or keep a Standard journal." end
				p.ironman=true
				p.accountMode="ironman"
				g.flags.talk=true; g.flags.visit=true
				return "Ironman journal sealed. No player exchange, Bazaar or Auction House; your Warden hunts are solo."
			end
			return "Choose Standard, or confirm the Ironman charter."
		elseif verb=="guideClaim" then
			local g=guideOf(p)
			local owed=whole(g.owed)
			if owed<=0 then return "No Wayfarer's Path rewards to claim yet." end
			g.owed=0
			g.paid=whole(g.paid)+owed -- §43 QC L1: paid to date (the tutorial finale's summary)
			p.coins+=owed
			return G.NAME.." rewards claimed • +"..owed.." coins."
		elseif verb=="resonanceVisit" then
			if not npcNear(player,"Resonator") then return "Find the Resonance Keeper in Compass Quay." end
			player:SetAttribute("ResonanceUntil",os.time()+R.VISIT_SECONDS)
			player:SetAttribute("IsleStation","Resonance")
			player:SetAttribute("IsleStationVisit",(player:GetAttribute("IsleStationVisit") or 0)+1)
			return "The Resonance Keeper listens to your accessory bag • choose a resonance in your atlas."
		elseif verb=="resonanceSet" then
			local t=type(item)=="string" and R.ById[item]
			if not t then return "Choose a resonance." end
			if (tonumber(player:GetAttribute("ResonanceUntil")) or 0)<os.time() then return "Visit the Resonance Keeper in Compass Quay to tune your Magical Power." end
			local res=resonanceOf(p)
			if res.id==t.id then return t.name.." is already your resonance." end
			local power=Progression.magicalPower(p)
			if power<t.minPower then return t.name.." needs "..t.minPower.." Magical Power (you have "..power..")." end
			local now=os.time()
			if res.id then
				local wait=res.at+R.SWITCH_COOLDOWN-now
				if wait>0 then return "Your resonance is still settling ("..wait.."s)." end
				if p.coins<R.SWITCH_FEE then return "Changing resonance costs "..R.SWITCH_FEE.." coins." end
				p.coins-=R.SWITCH_FEE
			end
			local paid=res.id~=nil
			res.id,res.at=t.id,now
			return "Resonance tuned: "..t.name..(if paid then " • -"..R.SWITCH_FEE.." coins" else " • first tuning free").."."
		end
		return "Unknown action."
	end
end
------------------------------------------------------------------------------
-- Systems Depth (Systems Depth team; docs/DEPTH-CONTRACT.md §33). Data in the
-- "Systems Depth" section of shared/GameData.lua (Data.Systems).
-- * Quest helper: verb helperPin "quest:<id>" | "diary:<region>" | "contract" |
--   "" (unpin) stores p.helperPin. Every snapshot derives the pinned guide from
--   the journal (Data.Systems.Helper), publishes its current step as the player
--   attribute IsleObjectivePin (the sidebar Objective slot reads it before the
--   §31 path step) and announces NEW OBJECTIVE when the step changes; a finished
--   quest unpins itself.
-- * Goal board: p.goals = {{id, k, a, n, at, done}} (≤ 12), p.goalSeq. Verbs
--   goalSet "kind:arg:n", goalRemove "<id>", goalClear (drops finished goals).
--   Completion is detected server-side and announced through §31 (kind "goal").
--   ETAs come from a rolling 30-minute window of samples taken at most once a
--   minute (XP per skill and each goal's measure), session-only, per player.
-- * Price history: trades write hourly buckets into the shared economy key in
--   the same UpdateAsync transform (Systems.recordTrade from Econ's transact);
--   verb priceCheck <item> reads them through the shared read cache.
-- * Daily shop stock: p.shopStock = {day, n = {[key] = units}}; stockCheck /
--   stockTake wrap rqBuy, skillBuy and petShop (UTC day, rolls forward only).
------------------------------------------------------------------------------
do
	local SY=Data.Systems
	local HP,GL,PR,ST=SY.Helper,SY.Goals,SY.Prices,SY.Stock
	local whole=SY.whole
	local samples={}  -- player -> {p, at, xp = {{t, {[skill] = xp}}}, goals = {[id] = {{t, v}}}} (cleared in forget)
	local pinStep={}  -- player -> {id, step} last published pinned step (cleared in forget)
	local checks={}   -- player -> {summary...} newest first, ≤ PR.CHECKS (cleared in forget)
	local checkAt={}  -- player -> true while a price check read is in flight (cleared in forget)
	local stockKeys={} -- every limited key, for the snapshot
	-- Keys are per item across every shop (§33 QC M2), so each limited ware is listed once.
	local function addKey(key) if ST.limit(key) and not table.find(stockKeys,key) then table.insert(stockKeys,key) end end
	for _,f in ipairs(Data.RegionArt.Folk) do
		for _,o in ipairs(f.shop or {}) do addKey(ST.key("rq",f.role,o.item)) end
	end
	for skill,v in pairs(Data.SkillVendors) do
		for _,e in ipairs(v.shop) do addKey(ST.key("sv",skill,e.item)) end
	end
	for _,e in ipairs(Data.PetDepth.Shop) do addKey(ST.key("roost",e.item)) end
	table.sort(stockKeys)
	Systems.stockKeys=stockKeys
	function Systems.forget(player)
		samples[player],pinStep[player],checks[player],checkAt[player]=nil,nil,nil,nil
	end
	local function goalsOf(p)
		if type(p.goals)~="table" then p.goals={} end
		return p.goals
	end
	-- Load: keep only well-formed goals (≤ 12, unique ids), a valid pin, today's stock.
	function Systems.migrate(p)
		local kept,seen={},{}
		local seq=whole(p.goalSeq)
		for _,g in ipairs(type(p.goals)=="table" and p.goals or {}) do
			if #kept>=GL.MAX then break end
			local parsed=type(g)=="table" and type(g.k)=="string" and type(g.a)=="string" and GL.parse(g.k..":"..g.a..":"..whole(g.n))
			local id=type(g)=="table" and whole(g.id) or 0
			if parsed and id>0 and not seen[id] then
				seen[id]=true
				seq=math.max(seq,id)
				table.insert(kept,{id=id,k=parsed.k,a=parsed.a,n=parsed.n,at=whole(g.at),done=g.done==true or nil})
			end
		end
		p.goals,p.goalSeq=kept,seq
		if p.helperPin~=nil and not HP.validPin(p.helperPin) then p.helperPin=nil end
		p.shopStock=ST.roll(p.shopStock,os.time())
	end
	-- Daily stock ------------------------------------------------------------
	local function stockOf(p)
		local rec=ST.roll(p.shopStock,os.time())
		p.shopStock=rec
		return rec
	end
	local function resetIn() return 86400-os.time()%86400 end
	local function span(seconds)
		seconds=math.max(0,math.floor(seconds))
		if seconds>=3600 then return math.floor(seconds/3600).."h "..math.floor(seconds%3600/60).."m" end
		return math.max(1,math.ceil(seconds/60)).."m"
	end
	-- nil when `units` fit in today's stock, else the refusal text.
	function Systems.stockCheck(p,key,units,name)
		local left,lim=ST.left(stockOf(p),key)
		if not lim or units<=left then return nil end
		if left<=0 then return "You've bought today's "..lim.." "..name.." (restocks in "..span(resetIn())..")." end
		return "Only "..left.." of today's "..lim.." "..name.." left for you (restocks in "..span(resetIn())..")."
	end
	function Systems.stockTake(p,key,units)
		if not ST.limit(key) then return end
		local rec=stockOf(p)
		rec.n[key]=math.min(ST.limit(key),whole(rec.n[key])+units)
	end
	-- Price history (called inside Econ's UpdateAsync transform) ---------------
	-- Bazaar fills only: auction sales go to their own history key per category
	-- (hist:auction:<cat>), queued by Econ after the sale commits.
	function Systems.recordTrade(book,kind,order,result,now)
		local hour=PR.hour(now)
		if kind=="bazaar" then
			if type(result.fills)~="table" or #result.fills==0 then return end
			if type(book.history)~="table" then book.history={} end
			-- fill = {maker's price, units, maker uid, taker uid}: pair caps and distinct traders (QC M1).
			for _,fill in ipairs(result.fills) do PR.record(book.history,hour,fill[1],fill[2],fill[3],fill[4],PR.BazaarCaps) end
		end
	end
	-- Samples (rolling window for XP/hour and goal ETAs) ----------------------
	local MAX_SAMPLES=math.ceil(GL.WINDOW/GL.SAMPLE)+2
	local function sample(player,p,now)
		local rec=samples[player]
		if not rec or rec.p~=p then rec={p=p,at=-math.huge,xp={},goals={}}; samples[player]=rec end
		if now-rec.at<GL.SAMPLE then return rec end
		rec.at=now
		local xp={}
		for skill,v in pairs(p.xp) do if type(v)=="number" then xp[skill]=v end end
		table.insert(rec.xp,{now,xp})
		while #rec.xp>MAX_SAMPLES do table.remove(rec.xp,1) end
		local live={}
		for _,g in ipairs(goalsOf(p)) do
			live[g.id]=true
			if not g.done then
				local list=rec.goals[g.id] or {}
				rec.goals[g.id]=list
				table.insert(list,{now,(GL.measure(p,g,Progression))})
				while #list>MAX_SAMPLES do table.remove(list,1) end
			end
		end
		for id in pairs(rec.goals) do if not live[id] then rec.goals[id]=nil end end
		-- §33 QC L3: XP and goal rates are computed here, once per sample (at most
		-- once a minute), and served from this cache by every snapshot.
		local rates={}
		for _,skill in ipairs(Data.SkillOrder) do
			local list={}
			for _,s in ipairs(rec.xp) do table.insert(list,{s[1],s[2][skill] or 0}) end
			local r=GL.rate(list,now)
			if r>0 then rates[skill]=r end
		end
		local goalRates={}
		for id,list in pairs(rec.goals) do goalRates[id]=GL.rate(list,now) end
		rec.rates,rec.goalRates=rates,goalRates
		return rec
	end
	Systems.sample=sample
	local function goalRate(rec,g)
		if not rec then return 0 end
		if g.k=="level" or g.k=="xp" then return (rec.rates and rec.rates[g.a]) or 0 end
		return (rec.goalRates and rec.goalRates[g.id]) or 0
	end
	-- Pinned guide ------------------------------------------------------------
	-- Region access for waypoints (§33 QC L4): locked places show their requirement.
	local function accessOf(p)
		local access={}
		for _,def in ipairs(Data.Regions) do access[def.id]=regionAllowed(p,def.id) end
		return access
	end
	Systems.accessOf=accessOf
	local function pinGuide(p)
		local id=p.helperPin
		if not id then return nil end
		if id=="contract" then return HP.contractGuide(questState(p)) end
		if id=="story" then return Story.guide and Story.guide(nil,p) or nil end -- §53 The Sundered Sky
		local kind,arg=string.match(id,"^(%a+):(%w+)$")
		if kind=="quest" then
			local q=Data.QuestById[arg]
			local accepted=type(p.regionQuests)=="table" and type(p.regionQuests.accepted)=="table" and p.regionQuests.accepted[q.id]==true
			return HP.questGuide(q,{done=p.questsDone[q.id]==true,requires=Journal.progress(p,q.requires),objectives=Journal.progress(p,q.objectives)},{accepted=accepted,access=accessOf(p)})
		end
		local d=Data.DiaryByRegion[arg]
		local claimed=math.clamp(whole(p.diaries[arg]),0,#Data.DiaryTiers)
		local tierName=HP.diaryTier(claimed)
		local index=table.find(Data.DiaryTiers,tierName)
		local tasks=d.tiers[tierName].tasks
		local complete=Journal.met(p,tasks)==true
		return HP.diaryGuide(d,tierName,{tasks=Journal.progress(p,tasks),claimed=index<=claimed,claimable=complete and index==claimed+1},{access=accessOf(p)})
	end
	local function setAttr(player,key,value)
		if player:GetAttribute(key)~=value then player:SetAttribute(key,value) end
	end
	-- Every snapshot (before §31 flushes the announcement queue).
	function Systems.refresh(player,p)
		local now=os.time()
		local rec=sample(player,p,now)
		for _,g in ipairs(goalsOf(p)) do
			if not g.done then
				local have,need=GL.measure(p,g,Progression)
				if have>=need then
					g.done=true
					local title=GL.label(g)
					if Features.announce then Features.announce(p,{kind="goal",title=title}) end
					note(p,"Goal complete: "..title.."!")
				end
			end
		end
		rec.guide=nil
		local g=pinGuide(p)
		if g and g.status=="done" then
			note(p,g.title.." is complete. Unpinned from your sidebar.")
			p.helperPin=nil
			g=nil
		end
		rec.guide=g
		local text=if g then HP.objective(g) else ""
		setAttr(player,"IsleObjectivePin",text)
		-- NEW OBJECTIVE only when the pinned guide moves to another step (counts
		-- such as "3/15" update the attribute silently).
		local last=pinStep[player]
		if g and last and last.id==g.id and last.step~=g.current and Features.announce then
			Features.announce(p,{kind="objective",title=text})
		end
		pinStep[player]=if g then {id=g.id,step=g.current} else nil
	end
	function Systems.state(player,p)
		local rec=samples[player]
		if rec and rec.p~=p then rec=nil end
		local rates={}
		for skill,r in pairs(rec and rec.rates or {}) do rates[skill]=math.floor(r+0.5) end
		local goals={}
		for _,g in ipairs(goalsOf(p)) do
			local have,need=GL.measure(p,g,Progression)
			local rate=if g.done then 0 else goalRate(rec,g)
			table.insert(goals,{id=g.id,k=g.k,a=g.a,n=g.n,done=g.done==true,have=have,need=need,label=GL.label(g),
				rate=math.floor(rate+0.5),eta=if g.done then 0 else GL.eta(need-have,rate)})
		end
		local g=rec and rec.p==p and rec.guide or pinGuide(p)
		local stock=stockOf(p)
		local left={}
		for _,key in ipairs(stockKeys) do
			local n,lim=ST.left(stock,key)
			left[key]={n,lim}
		end
		return {pin=if g then {id=g.id,title=g.title,status=g.status,step=g.current,total=g.total,text=HP.objective(g),
				specs=g.steps[g.current] and g.steps[g.current].specs or nil,blocked=g.steps[g.current] and g.steps[g.current].blocked or nil} else nil,
			goals=goals,goalMax=GL.MAX,rates=rates,window=GL.WINDOW,prices=checks[player] or {},
			stock={resetIn=resetIn(),left=left}}
	end
	-- Verbs -------------------------------------------------------------------
	function Systems.action(player,p,verb,item)
		if type(item)~="string" then item="" end
		if verb=="helperPin" then
			if item=="" then
				if not p.helperPin then return "Nothing is pinned." end
				p.helperPin=nil
				return "Unpinned. Your sidebar shows the Wayfarer's Path again."
			end
			if not HP.validPin(item) then return "Choose a quest, diary or contract to pin." end
			local kind,arg=string.match(item,"^(%a+):(%w+)$")
			if kind=="quest" and p.questsDone[arg] then return Data.QuestById[arg].title.." is already complete." end
			if kind=="diary" and whole(p.diaries[arg])>=#Data.DiaryTiers then return Data.DiaryByRegion[arg].name.." is complete." end
			if item=="contract" and questState(p).complete then return "Every guild contract is complete." end
			if item=="story" and Data.Story.done(p.story) then return "The Sundered Sky is complete." end
			p.helperPin=item
			pinStep[player]=nil -- the reply names the step; no NEW OBJECTIVE toast for the pin itself
			local g=pinGuide(p)
			return "Pinned to your sidebar: "..g.title.." • "..HP.objective(g)
		elseif verb=="goalSet" then
			local goal,why=GL.parse(item)
			if not goal then return why end
			local list=goalsOf(p)
			for _,g in ipairs(list) do
				if g.k==goal.k and g.a==goal.a and g.n==goal.n then return "That goal is already on your board." end
			end
			if #list>=GL.MAX then return "Your goal board is full ("..GL.MAX.."). Remove a goal first." end
			local have,need=GL.measure(p,goal,Progression)
			if have>=need then return "You've already reached "..GL.label(goal).."." end
			p.goalSeq=whole(p.goalSeq)+1
			goal.id,goal.at=p.goalSeq,os.time()
			table.insert(list,goal)
			return "Goal set: "..GL.label(goal).."."
		elseif verb=="goalRemove" then
			local id=string.match(item,"^(%d+)$") and #item<=9 and tonumber(item)
			local list=goalsOf(p)
			for i,g in ipairs(list) do
				if g.id==id then
					table.remove(list,i)
					return "Goal removed: "..GL.label(g).."."
				end
			end
			return "That goal is not on your board."
		elseif verb=="goalClear" then
			local list,kept,n=goalsOf(p),{},0
			for _,g in ipairs(list) do if g.done then n+=1 else table.insert(kept,g) end end
			p.goals=kept
			return if n>0 then "Cleared "..n.." finished goal"..(if n==1 then "" else "s").."." else "No finished goals to clear."
		elseif verb=="priceCheck" then
			if not validId(item) or not Data.Items[item] then return "Choose an item to price-check." end
			-- §33 QC M3: price checks skip the 0.24 s action cooldown (only the read
			-- throttle applies); uncached reads spend their own read budget, and one
			-- check per player is in flight at a time.
			if checkAt[player] then return "Checking prices… try again in a moment." end
			checkAt[player]=true
			local okCheck,summary,problem=pcall(Econ.priceCheck,player,item)
			checkAt[player]=nil
			if not okCheck then summary,problem=nil,"The ledger could not be read. Try again shortly." end
			-- §33 QC L1: the read may yield; drop the result if the player left or the journal changed.
			if not player.Parent or profiles[player]~=p then return "Price check cancelled." end
			if not summary then return problem end
			local list=checks[player] or {}
			checks[player]=list
			for i=#list,1,-1 do if list[i].item==item then table.remove(list,i) end end
			table.insert(list,1,summary)
			while #list>PR.CHECKS do table.remove(list) end
			return Data.Items[item].name.." price check: "..PR.text(summary).."."
		end
		return "Unknown action."
	end
end
------------------------------------------------------------------------------
-- Isle Council (Isle Council team; docs/DEPTH-CONTRACT.md §36). Data in the
-- "Isle Council" section of shared/GameData.lua (Data.Council = C).
-- * Calendar: C.election(os.time()) — the ballot for term year Y+1 is open from
--   day C.OPEN_DAY of year Y to its end; every server derives the same slate
--   (C.slate) from the year. termYear (the year now ruled) only rolls FORWARD:
--   a server whose clock steps back keeps the newer term, and a journal whose
--   ballot is for a later election than this server's clock refuses to vote.
-- * Ballots: verb councilVote <candidateId> (Isle Renown >= C.MIN_RENOWN). The
--   journal (p.council = {e, c, s, n, t, ok, k, refused, ann}) is the source
--   of truth for the account's choice: s its ballot sequence number, n ballots
--   cast this election (<= C.MAX_CHANGES), t the server-stamped cast time, ok
--   the highest sequence the store acknowledged, k the candidate last
--   confirmed. Each ballot queues {u = UserId, c = slate slot, s, t} for
--   MemoryStore shard item C.shardOf(UserId) (C.SHARDS per election, map
--   C.mapName(e)); every C.FLUSH seconds one UpdateAsync per pending shard
--   applies the batch with C.applyBallots (atomic; one ballot per account,
--   replaced only by a higher sequence; idempotent under retries, lost
--   acknowledgements, rejoins and out-of-order flushes). A failing key backs
--   off (C.backoff: exponential, jittered) and its ballots stay queued until
--   written; nothing is dropped while a ballot can still count (until
--   C.writeDeadline). Whenever a live journal's acknowledged sequence is behind
--   its current one and nothing is queued for it, it is re-queued.
-- * Tally: committed shard counts are mirrored (versioned) into C.GROUPS small
--   items; each server reads only those, at most every C.READ seconds, so tally
--   reads never download ballots. councilView asks for an early read
--   (per account every C.VIEW_COOLDOWN s, per server every C.VIEW_FLOOR s).
-- * Sealing: C.GRACE seconds after the close, one server claims the seal
--   (MemoryStore lease), reads the shard items once, writes C.resultKey(y) to
--   DataStore only if it is absent, merges the history key and removes the
--   election's items (and any legacy v1 DataStore shards); every server adopts
--   the stored result. The shared history key keeps C.HISTORY terms.
-- * Perks (C.effects of C.termPerks: winner's perks + the Minister's one), all
--   capped by C.CAPS: grantXp (category XP on the player's own grant, after
--   pet multipliers), the kill bridge and sea-creature reports (Magic Find vs a
--   region's creatures), worker settle, Observatory chest rolls, faction board
--   rep, the Auction House listing fee, and p.perkStats.council.
-- * §31 announcements (kind "council"): election open, ballot closed, new term;
--   once per account per election via p.council.ann.
-- * Alt accounts: one vote per Roblox account (UserId), gated by Isle Renown.
-- * Ironman journals vote like everyone else (perks never move items between players).
------------------------------------------------------------------------------
do
	local C=Data.Council
	local whole=C.whole
	local memory={}            -- DataStore stand-in (Studio without DataStore access)
	local useMemory=store==nil
	local memoryStore=nil
	pcall(function() memoryStore=game:GetService("MemoryStoreService") end)
	local maps={}              -- [e] = MemoryStore hash map for election e (or a local stand-in)
	local queue={}             -- [shard] = {[u] = {u, c, s, t, e}}
	local keyState={}          -- ["<e>:<key>"] = {fails, at}: per-key backoff
	local mirrorQ={}           -- [e] = {[group] = {[shard] = {ver, n}}}: committed counts awaiting their mirror write
	local tally={e=0,shards={},at=0} -- shards[shard] = {ver, n}
	local results={}           -- [term year] = sealed, cleaned result
	local history={}           -- shared history list (newest first)
	local historyAt=-math.huge
	local termYear=0           -- the term now ruled; rolls forward only
	local sealTry={}           -- [year] = os.clock() of the last sealing attempt
	local lastVote={}          -- [UserId] = os.clock() of the last accepted ballot
	local lastView={}          -- [UserId] = os.clock() of the last forced tally read
	local flushAt,mirrorAt,readAt,forcedAt=0,0,-math.huge,-math.huge
	local busy=false           -- a heartbeat or the shutdown drain is talking to the stores
	local jitter=Random.new()
	local fxCache={y=-1}
	-- ok, value. Studio without API access falls back to memory for the session.
	local function dsGet(key)
		if useMemory then return true,deepCopy(memory[key]) end
		local ok,value=pcall(function() return store:GetAsync(key) end)
		if not ok and RunService:IsStudio() then useMemory=true; return true,deepCopy(memory[key]) end
		return ok,value
	end
	-- ok, committed value (nil when the transform cancelled the write).
	local function dsUpdate(key,transform)
		if useMemory then
			local value=transform(deepCopy(memory[key]))
			if value~=nil then memory[key]=deepCopy(value) end
			return true,if value~=nil then deepCopy(value) else nil
		end
		local ok,value=pcall(function() return store:UpdateAsync(key,transform) end)
		if not ok and RunService:IsStudio() then
			useMemory=true
			return dsUpdate(key,transform)
		end
		return ok,value
	end
	local function dsRemove(key)
		if useMemory then memory[key]=nil return true end
		return (pcall(function() return store:RemoveAsync(key) end))
	end
	-- A local stand-in for a MemoryStore hash map (no MemoryStoreService, or Studio without access).
	local function localMap()
		local data={}
		return {local_=true,
			GetAsync=function(_,key) return deepCopy(data[key]) end,
			UpdateAsync=function(_,key,transform)
				local value=transform(deepCopy(data[key]))
				if value~=nil then data[key]=deepCopy(value) end
				return if value~=nil then deepCopy(value) else nil
			end,
			RemoveAsync=function(_,key) data[key]=nil end}
	end
	local function mapOf(e)
		local m=maps[e]
		if m then return m end
		if memoryStore then
			local ok,res=pcall(function() return memoryStore:GetHashMap(C.mapName(e)) end)
			if ok and res then m=res end
		end
		m=m or localMap()
		maps[e]=m
		for old in pairs(maps) do if old<e-2 then maps[old]=nil end end
		return m
	end
	-- ok, value for method "get" | "update" | "remove" on election e's map.
	local function ms(e,method,key,transform)
		local m=mapOf(e)
		local ok,value=pcall(function()
			if method=="get" then return m:GetAsync(key) end
			if method=="remove" then return m:RemoveAsync(key) end
			return m:UpdateAsync(key,transform,C.ttl(e,os.time()))
		end)
		if not ok and not m.local_ and RunService:IsStudio() then
			maps[e]=localMap()
			return ms(e,method,key,transform)
		end
		return ok,value
	end
	-- Per-key jittered exponential backoff (QC H1).
	local function keyReady(name) local st=keyState[name] return st==nil or os.clock()>=st.at end
	local function keyFailed(name)
		local st=keyState[name] or {fails=0,at=0}
		st.fails+=1
		st.at=os.clock()+C.backoff(st.fails,jitter:NextNumber())
		keyState[name]=st
	end
	local function rollTerm(now)
		local y=C.election(now).termYear
		if y>termYear then termYear=y end
		return termYear
	end
	-- The election as this server sees it, rolled forward: once a later term has
	-- begun here, a clock that steps back never reopens the ballot that chose it.
	local function election(now)
		local y=rollTerm(now)
		local el=C.election(now)
		if el.termYear<y then
			el=C.election(C.termWindow(y).starts)
			el.open=false
		end
		return el
	end
	local REFUSALS={closed=true,full=true,bad=true,late=true}
	local function ballotOf(p)
		local b=p.council
		if type(b)~="table" then b={}; p.council=b end
		b.e,b.s,b.ok=whole(b.e),math.min(whole(b.s),C.MAX_SEQ),whole(b.ok)
		b.n=math.min(whole(b.n or b.s),C.MAX_CHANGES)
		if b.c~=nil and not (type(b.c)=="string" and b.e>0 and C.slotOf(b.e,b.c)) then b.c=nil end
		if b.c==nil then b.s,b.ok,b.n=0,0,0 end
		b.ok=math.min(b.ok,b.s)
		b.t=whole(b.t)
		if b.c~=nil and b.t==0 then b.t=C.termWindow(b.e).opens end -- a journal from before cast times were stamped
		if b.k~=nil and not (type(b.k)=="string" and b.e>0 and C.slotOf(b.e,b.k)) then b.k=nil end
		if b.refused~=nil and not REFUSALS[b.refused] then b.refused=nil end
		if type(b.ann)~="table" then b.ann={} end
		local ann={}
		for _,k in ipairs({"open","closed","term"}) do ann[k]=whole(b.ann[k]) end
		b.ann=ann
		return b
	end
	Council.ballotOf=ballotOf
	local function renownOf(p) return type(p.renown)=="table" and whole(p.renown.level) or 0 end
	-- Effects of the term now ruling (nil while it is unsealed or unknown).
	function Council.effects()
		local y=rollTerm(os.time())
		local r=results[y]
		if not r then return nil end
		if fxCache.y~=y then fxCache={y=y,perks=C.termPerks(r)}; fxCache.fx=C.effects(fxCache.perks) end
		return fxCache.fx
	end
	function Council.xpMult(skill) return C.xpMult(Council.effects(),skill) end
	function Council.magicFind(monster) return C.magicFind(Council.effects(),monster) end
	function Council.auctionFee(price) return C.auctionFee(Council.effects(),price) end
	function Council.dungeonRolls() return C.dungeonRolls(Council.effects()) end
	function Council.factionRep(rep) return C.factionRep(Council.effects(),rep) end
	-- Workers: extra work for the perk time since the later of the last claim,
	-- the accrual window and the term's start (an earlier term's span gets nothing).
	function Council.workerWork(w,now,maxAccrual)
		local fx=Council.effects()
		if not fx or fx.workers<=0 then return 0 end
		local from=math.max(tonumber(w.lastClaim) or now,now-maxAccrual,C.termWindow(termYear).starts)
		local extra=C.workerWork(fx,now-from)
		if extra>0 then w.carry=(tonumber(w.carry) or 0)+extra end
		return extra
	end
	-- Queue ---------------------------------------------------------------------
	local function enqueue(u,e,slot,s,t)
		if not slot then return end
		local shard=C.shardOf(u)
		local q=queue[shard] or {}
		queue[shard]=q
		local cur=q[u]
		if cur and cur.e==e and cur.s>=s then return end
		q[u]={u=u,c=slot,s=s,t=t,e=e}
	end
	local function queuedFor(u,e,s)
		local q=queue[C.shardOf(u)]
		local op=q and q[u]
		return op~=nil and op.e==e and op.s>=s
	end
	Council.queuedFor=queuedFor
	-- Re-queues a live journal's ballot whenever its acknowledged sequence is
	-- behind its current one and nothing is queued for it (QC H1), while the
	-- ballot can still be written (cast before the close, before the deadline).
	local function requeue(player,p,now)
		local b=ballotOf(p)
		if b.e<=0 or not b.c or b.ok>=b.s or b.refused then return false end
		if b.t>=C.termWindow(b.e).starts or now>=C.writeDeadline(b.e) then return false end
		local u=tostring(player.UserId)
		if queuedFor(u,b.e,b.s) then return false end
		enqueue(u,b.e,C.slotOf(b.e,b.c),b.s,b.t)
		return true
	end
	local function liveByUser()
		local out={}
		for player,p in pairs(profiles) do out[tostring(player.UserId)]={player=player,p=p} end
		return out
	end
	-- Committed shard counts: into the local tally and the mirror queue.
	local function noteShard(e,shard,ver,n)
		local g=C.groupOf(shard)
		mirrorQ[e]=mirrorQ[e] or {}
		local group=mirrorQ[e][g] or {}
		mirrorQ[e][g]=group
		if not group[shard] or group[shard].ver<ver then group[shard]={ver=ver,n=table.clone(n)} end
		if tally.e==e then
			local cur=tally.shards[shard]
			if not cur or cur.ver<ver then tally.shards[shard]={ver=ver,n=table.clone(n)} end
		end
	end
	local REFUSAL_TEXT={closed="The ballot had closed: your last vote change was not counted.",
		late="The ballot closed before your last vote could be written: it was not counted.",
		full="The ballot box is full this election: your vote could not be counted.",bad="Your ballot was refused."}
	-- One op's verdict from a shard write (nil = the write failed: it stays queued).
	local function settle(q,op,verdict,stored,who)
		local e=op.e
		local current=q[op.u]
		local same=current~=nil and current.e==op.e and current.s==op.s
		local live=who[op.u]
		local b=live and live.p.council
		local mine=type(b)=="table" and b.e==e
		local slate=C.slate(e)
		if verdict=="ok" or verdict=="stale" then
			if same then q[op.u]=nil end
			local st=if verdict=="stale" then stored and stored[op.u] else {c=op.c,s=op.s}
			if not st then return end
			local storedId=slate[st.c] and slate[st.c].id
			if not mine or not storedId then return end
			b.k=storedId
			if b.c==storedId then
				-- The store holds the journal's choice: acknowledged (a rolled-back journal catches up its sequence).
				if st.s>b.s then b.s=math.min(st.s,C.MAX_SEQ) end
				b.ok=math.max(b.ok,math.min(b.s,math.max(op.s,st.s)))
			elseif st.s>=b.s then
				-- QC M3: the store holds a newer ballot for another candidate than this
				-- (live) journal's choice: outbid it and re-queue; never shown as counted.
				b.s=math.min(st.s+1,C.MAX_SEQ)
				if b.s>st.s then enqueue(op.u,e,C.slotOf(e,b.c),b.s,b.t) end
			end
		elseif verdict then
			if same then q[op.u]=nil end
			if mine and b.s==op.s then
				b.refused=verdict
				note(live.p,REFUSAL_TEXT[verdict] or REFUSAL_TEXT.bad)
			end
		end
	end
	local function flushShard(shard,now,who,force)
		local q=queue[shard]
		if not q then return end
		local byElection={}
		for _,op in pairs(q) do
			local list=byElection[op.e] or {}
			byElection[op.e]=list
			table.insert(list,op)
		end
		for e,ops in pairs(byElection) do
			local key=C.shardKey(shard)
			local name=e..":"..key
			if now>=C.writeDeadline(e) then
				for _,op in ipairs(ops) do settle(q,op,"late",nil,who) end
			elseif force or keyReady(name) then
				local closes=C.termWindow(e).starts
				local batch={}
				for _,op in ipairs(ops) do table.insert(batch,{u=op.u,c=op.c,s=op.s,t=op.t}) end
				local verdicts,stored
				local ok,committed=ms(e,"update",key,function(old)
					local book,res,changed,st=C.applyBallots(old,batch,e,closes,os.time())
					verdicts,stored=res,st
					return if changed then book else nil
				end)
				if ok then keyState[name]=nil else keyFailed(name) end
				if ok and type(committed)=="table" and committed.e==e then
					local book=C.cleanBook(committed,e)
					noteShard(e,shard,book.ver,book.n)
				end
				for _,op in ipairs(ops) do settle(q,op,ok and verdicts and verdicts[op.u] or nil,stored,who) end
			end
		end
		if not next(q) then queue[shard]=nil end
	end
	local function flushQueue(now,force,deadline)
		local who=liveByUser()
		local shards={}
		for shard in pairs(queue) do table.insert(shards,shard) end
		table.sort(shards)
		for _,shard in ipairs(shards) do
			if deadline and os.clock()>=deadline then break end
			flushShard(shard,now,who,force)
		end
	end
	local function flushMirrors(force,deadline)
		local now=os.time()
		for e,groups in pairs(mirrorQ) do
			if now>=C.termWindow(e).sealAt+C.TTL_PAD then mirrorQ[e]=nil
			else
				for g,entries in pairs(groups) do
					local key=C.groupKey(g)
					local name=e..":"..key
					if (force or keyReady(name)) and not (deadline and os.clock()>=deadline) then
						local ok=ms(e,"update",key,function(old)
							local item,changed=C.mirror(old,entries)
							return if changed then item else nil
						end)
						if ok then keyState[name]=nil; groups[g]=nil else keyFailed(name) end
					end
				end
				if not next(groups) then mirrorQ[e]=nil end
			end
		end
	end
	-- Tally: the C.GROUPS count-mirror items only (never the ballots).
	local function readTally(e)
		local groups={}
		for g=1,C.GROUPS do
			local ok,item=ms(e,"get",C.groupKey(g))
			if not ok then return false end
			groups[g]=item
		end
		local shards=C.fromMirror(groups)
		if tally.e==e then -- keep this server's newer committed counts
			for shard,cur in pairs(tally.shards) do
				if not shards[shard] or shards[shard].ver<cur.ver then shards[shard]=cur end
			end
		end
		return true,shards
	end
	local function tallyCounts(shards)
		local list={}
		for shard,row in pairs(shards) do list[shard]=row.n end
		return C.sum(list)
	end
	-- Authoritative counts for sealing: every shard item, read once by the claimant.
	local function readShards(e)
		local list={}
		for shard=1,C.SHARDS do
			local ok,book=ms(e,"get",C.shardKey(shard))
			if not ok then return false end
			list[shard]=C.cleanBook(book,e).n
		end
		return true,list
	end
	-- QC L5: once the result is in history, remove the election's items (TTL is
	-- the backstop) and any legacy v1 DataStore ballot shards.
	local function sweep(y)
		for shard=1,C.SHARDS do ms(y,"remove",C.shardKey(shard)) end
		for g=1,C.GROUPS do ms(y,"remove",C.groupKey(g)) end
		for shard=1,C.LEGACY_SHARDS do dsRemove(C.legacyKey(y,shard)) end
		mirrorQ[y]=nil
	end
	local function announceAll()
		local now=os.time()
		for player,p in pairs(profiles) do
			if Council.phases(player,p,now) and player.Parent then update:FireClient(player,snapshot(player,nil)) end
		end
	end
	local function seal(y)
		sealTry[y]=os.clock()
		local key=C.resultKey(y)
		local ok,stored=dsGet(key)
		if not ok then return false end
		local final=C.cleanResult(stored,y)
		local sealer=false
		if not final then
			-- One server seals: claim a short lease, then read the shard items once.
			local okClaim,claim=ms(y,"update",C.SEAL_KEY,function(old)
				if type(old)=="table" and old.by~=uid and (tonumber(old.till) or 0)>os.time() then return nil end
				return {by=uid,till=os.time()+C.SEAL_LEASE}
			end)
			if not okClaim or type(claim)~="table" or claim.by~=uid then return false end
			local okRead,list=readShards(y)
			if not okRead then return false end
			local decided=C.decide(y,C.sum(list))
			decided.at=os.time()
			local okWrite,committed=dsUpdate(key,function(old)
				if C.cleanResult(old,y) then return nil end
				return decided
			end)
			if not okWrite then return false end
			final=C.cleanResult(committed,y)
			if not final then
				local okAgain,again=dsGet(key)
				final=okAgain and C.cleanResult(again,y) or nil
			end
			if not final then return false end
			sealer=true
		end
		results[y]=final
		-- History: read first; only a server that finds the term missing writes.
		local okHist,list=dsGet(C.HISTORY_KEY)
		local merged,added=C.mergeHistory(if okHist then list else history,final)
		local inHistory=okHist and not added
		if okHist and added then
			local okW,written=dsUpdate(C.HISTORY_KEY,function(old)
				local m,a=C.mergeHistory(old,final)
				return if a then m else nil
			end)
			if okW then
				inHistory=true
				if type(written)=="table" then merged=C.mergeHistory(written,final) end
			end
		end
		history=merged
		if okHist then historyAt=os.clock() end
		if sealer and inHistory then sweep(y) end
		return true
	end
	-- Council heartbeat (C.TICK): re-queue journals, flush ballots and count
	-- mirrors, refresh the tally, seal the term's result, read the history,
	-- announce phase changes.
	function Council.tick()
		local now=os.time()
		local el=election(now)
		local y=rollTerm(now)
		local anyone=next(profiles)~=nil
		for userId,at in pairs(lastVote) do if os.clock()-at>C.VOTE_COOLDOWN then lastVote[userId]=nil end end -- bounded rate-limit tables
		for userId,at in pairs(lastView) do if os.clock()-at>C.VIEW_COOLDOWN then lastView[userId]=nil end end
		if busy then return end
		busy=true
		local okRun,err=pcall(function()
			for player,p in pairs(profiles) do requeue(player,p,now) end
			if next(queue) and os.clock()>=flushAt then
				flushAt=os.clock()+C.FLUSH
				flushQueue(now,false)
			end
			if next(mirrorQ) and os.clock()>=mirrorAt then
				mirrorAt=os.clock()+C.MIRROR
				flushMirrors(false)
			end
			if el.open and anyone and os.clock()>=readAt then
				readAt=os.clock()+C.READ
				local ok,shards=readTally(el.e)
				if ok then tally={e=el.e,shards=shards,at=now} end
			end
			local sealAt=C.termWindow(y).sealAt
			if not results[y] and now>=sealAt and os.clock()-(sealTry[y] or -math.huge)>=C.SEAL_RETRY then seal(y) end
			if anyone and os.clock()-historyAt>=600 then
				historyAt=os.clock()
				local ok,list=dsGet(C.HISTORY_KEY)
				if ok then
					history=C.mergeHistory(list,nil)
					for _,r in ipairs(history) do if not results[r.e] then results[r.e]=r end end
				end
			end
		end)
		busy=false
		if not okRun then error(err,0) end
		if anyone then announceAll() end
	end
	-- QC M2: BindToClose flushes queued ballots and count mirrors (ignoring
	-- backoff, within `budget` seconds) before the journals save, so the saved
	-- journals carry their acknowledgements.
	function Council.drain(budget)
		local deadline=os.clock()+(budget or 8)
		while busy and os.clock()<deadline do task.wait(0.1) end
		if busy then return end
		busy=true
		pcall(function()
			for _=1,3 do
				if not next(queue) or os.clock()>=deadline then break end
				flushQueue(os.time(),true,deadline)
			end
			if next(mirrorQ) and os.clock()<deadline then flushMirrors(true,deadline) end
		end)
		busy=false
	end
	local function loop()
		pcall(Council.tick)
		task.delay(C.TICK,loop)
	end
	task.delay(C.TICK,loop)
	-- Phase announcements for one journal (once per election / term). True when one was queued.
	function Council.phases(player,p,now)
		if not Features.announce then return false end
		local b=ballotOf(p)
		local el=election(now)
		local queued=false
		if el.open and b.ann.open<el.e then
			b.ann.open=el.e
			Features.announce(p,{kind="council",phase="open",e=el.e})
			queued=true
		end
		local y=termYear
		local r=results[y]
		local win=C.termWindow(y)
		if r and b.ann.term<y then
			b.ann.term,b.ann.closed=y,math.max(b.ann.closed,y)
			Features.announce(p,{kind="council",phase="term",e=y,winner=r.winner,minister=r.minister})
			queued=true
		elseif not r and now>=win.starts and now<win.sealAt+600 and b.ann.closed<y then
			b.ann.closed=y
			Features.announce(p,{kind="council",phase="closed",e=y})
			queued=true
		end
		return queued
	end
	-- Every snapshot: re-queue an unacknowledged ballot, queue phase toasts, and
	-- keep p.perkStats.council in step with the ruling term.
	function Council.refresh(player,p)
		local now=os.time()
		rollTerm(now)
		requeue(player,p,now)
		Council.phases(player,p,now)
		local stats=C.stats(Council.effects())
		if type(p.perkStats)~="table" then p.perkStats={} end
		p.perkStats.council=if next(stats) then stats else nil
	end
	function Council.migrate(p)
		ballotOf(p)
		local stats=C.stats(Council.effects())
		if type(p.perkStats)=="table" then p.perkStats.council=if next(stats) then stats else nil end
	end
	function Council.forget(_player) end -- per-account limits are keyed by UserId and pruned by the heartbeat (a rejoin never resets them)
	function Council.state(player,p)
		local now=os.time()
		local el=election(now)
		local y=rollTerm(now)
		local b=ballotOf(p)
		local mine=b.e==el.e
		local counts,total=nil,nil
		if tally.e==el.e and next(tally.shards) then counts,total=tallyCounts(tally.shards) end
		local r=results[y]
		local hist={}
		for i,h in ipairs(history) do
			if i>C.HISTORY then break end
			table.insert(hist,{e=h.e,winner=h.winner,minister=h.minister,ministerPerk=h.ministerPerk,total=h.total,
				votes=h.counts[C.slotOf(h.e,h.winner) or 1] or 0})
		end
		local renown=renownOf(p)
		-- QC L1: the previous election's ballot (counted, or why not) once its ballot has closed.
		local last=if b.c and b.e>0 and b.e<el.e then {e=b.e,vote=b.c,counted=b.k,refused=b.refused,confirmed=b.ok>=b.s and b.k==b.c} else nil
		return {e=el.e,last=last,opens=el.opens,closes=el.closes,open=el.open,now=now,
			vote=if mine then b.c else nil,confirmed=mine and b.c~=nil and b.ok>=b.s and b.k==b.c,
			counted=if mine then b.k else nil,refused=if mine and b.c then b.refused else nil,
			changesLeft=C.MAX_CHANGES-(if mine then b.n else 0),readyIn=math.max(0,math.ceil((lastVote[player.UserId] or -math.huge)+C.VOTE_COOLDOWN-os.clock())),
			renown=renown,minRenown=C.MIN_RENOWN,eligible=renown>=C.MIN_RENOWN,
			counts=counts,total=total,tallyAt=if counts then tally.at else nil,
			term={y=y,ends=C.termWindow(y).ends,sealed=r~=nil,winner=r and r.winner,minister=r and r.minister,ministerPerk=r and r.ministerPerk,
				perks=r and C.termPerks(r) or {},counts=r and r.counts,total=r and r.total},
			history=hist}
	end
	-- Live NPC check by role (Workspace.Townsfolk).
	local function clerkNear(player)
		local root=player.Character and player.Character:FindFirstChild("HumanoidRootPart")
		local folder=workspace:FindFirstChild("Townsfolk")
		if not root or not folder then return false end
		for _,model in ipairs(folder:GetChildren()) do
			if model:GetAttribute("TownsfolkRole")==C.CLERK then
				local npcRoot=model:FindFirstChild("HumanoidRootPart")
				if npcRoot and (npcRoot.Position-root.Position).Magnitude<=(Data.RegionArt.TALK_RADIUS or 16) then return true end
			end
		end
		return false
	end
	function Council.action(player,p,verb,item,prompt)
		local now=os.time()
		local el=election(now)
		if verb=="councilVisit" then
			if not clerkNear(player) then return "Find the Council Clerk at the Council Hall in Compass Quay." end
			player:SetAttribute("IsleStation","Council")
			player:SetAttribute("IsleStationVisit",(player:GetAttribute("IsleStationVisit") or 0)+1)
			return "The Council Clerk unrolls the ballot • see Journal › Council."
		elseif verb=="councilView" then
			-- QC M4: one forced read per account per C.VIEW_COOLDOWN, and per server per C.VIEW_FLOOR.
			local u=player.UserId
			if el.open and os.clock()-(lastView[u] or -math.huge)>=C.VIEW_COOLDOWN and os.clock()-forcedAt>=C.VIEW_FLOOR then
				lastView[u],forcedAt,readAt=os.clock(),os.clock(),0
			end
			if prompt then return C.NAME.." • "..(if el.open then "the Year "..el.e.." ballot closes in "..C.span(el.closes-now).."." else "the next ballot opens in "..C.span(el.opens-now)..".") end
			return ""
		elseif verb=="councilVote" then
			local b=ballotOf(p)
			if b.e>el.e then return "This isle's calendar is a moment behind yours. Try again shortly." end
			if not el.open then
				return if now<el.opens and now>=C.termWindow(el.e-1).starts+86400 then "The Year "..el.e.." ballot opens in "..C.span(el.opens-now).."."
					else "The ballot is closed. The Year "..el.e.." ballot opens in "..C.span(math.max(0,el.opens-now)).."."
			end
			local slot=type(item)=="string" and C.slotOf(el.e,item)
			if not slot then return "Choose one of this election's candidates." end
			local renown=renownOf(p)
			if renown<C.MIN_RENOWN then
				return "Voting needs Isle Renown "..C.MIN_RENOWN.." (you are Renown "..renown.."). Earn renown from skills, collections and the Wayfarer's Path."
			end
			if b.e<el.e then b.e,b.c,b.s,b.n,b.t,b.ok,b.k,b.refused=el.e,nil,0,0,0,0,nil,nil end
			local name=C.candidateName(item)
			if b.c==item then return "Your vote is already with "..name.."." end
			local wait=(lastVote[player.UserId] or -math.huge)+C.VOTE_COOLDOWN-os.clock()
			if wait>0 then return "The clerk is still inking your last ballot ("..math.ceil(wait).."s)." end
			if b.n>=C.MAX_CHANGES or b.s>=C.MAX_SEQ then return "You have changed your vote "..(C.MAX_CHANGES-1).." times this election; it stays with "..C.candidateName(b.c).."." end
			local changed=b.c~=nil
			b.c,b.s,b.n,b.t,b.refused=item,b.s+1,b.n+1,now,nil
			lastVote[player.UserId]=os.clock()
			enqueue(tostring(player.UserId),el.e,slot,b.s,now)
			p.started=true
			return (if changed then "Vote changed to " else "Vote cast for ")..name.." • you can change it until the ballot closes in "..C.span(el.closes-now).."."
		end
		return "Unknown action."
	end
end
------------------------------------------------------------------------------
-- >>> BEGIN Contests & Trophy Angling (Contests team; docs/DEPTH-CONTRACT.md §39) >>>
-- Data in the "Contests & Trophy Angling" section of shared/GameData.lua
-- (Data.Contests = CT, Data.Trophies = TF).
-- * Harvest Contests. CT.at(os.time()) names the contest (k, window, three
--   featured crops), identical on every server. Contests.harvest (field
--   gathers and Verdant Garden harvests) credits the journal's entry
--   p.contests.cur = {k, c, s}: one featured crop per contest (contestEnter,
--   or the first featured crop harvested). The journal is the source of truth
--   for its score; the heartbeat (CT.TICK) queues any score the stores have
--   not acknowledged and every CT.FLUSH seconds writes one UpdateAsync per
--   pending shard item (CT.applyScores: atomic max-merge, idempotent across
--   retries, lost acknowledgements, rejoins and server hops; refused after the
--   contest's write deadline) plus up to CT.LB_BATCH leaderboard entries (one
--   per entrant, sortKey = slot * 1e8 + score). Committed shard histograms are
--   mirrored (versioned) into CT.GROUPS group items every CT.MIRROR s; servers
--   with entrants read only those (and the top CT.LB_TOP per crop) every
--   CT.READ s for the live bracket estimate. Failing keys back off (CT.backoff).
--   Every MemoryStore structure is a SortedMap per contest (CT.mapName,
--   CT.boardName) whose items expire CT.TTL_PAD after the close.
-- * Sealing: CT.GRACE after the close, a server that wrote scores for the
--   contest (or holds a journal waiting on it) reads the DataStore ring slot
--   CT.resultKey(k); when absent it claims the seal lease, reads the CT.SHARDS
--   score items once, computes exact cut-offs (CT.seal) and writes the result
--   only if the slot does not already hold contest k. Every server adopts the
--   stored result; journals are paid once (entry removed from p.contests.open
--   in the same mutation that pays it), online at the heartbeat or on their
--   next load.
-- * Medal Exchange (contestBuy), titles (contestTitle), Furrow Almanac
--   (p.perkStats.contests, Farming Fortune only).
-- * Trophy Angling: Contests.trophyCast runs on a Fishing gather that did NOT
--   hook a sea creature (the cast credits one or the other, never both); its
--   rolls come from a dedicated generator. Records p.trophy; verbs trophyBait,
--   trophyClaim, trophyTitle; §31 toasts (Diamond catches to every player on
--   the server).
------------------------------------------------------------------------------
do
	local CT,TF=Data.Contests,Data.Trophies
	local whole=CT.whole
	local memoryStore=nil
	pcall(function() memoryStore=game:GetService("MemoryStoreService") end)
	local memory={}            -- DataStore stand-in (Studio without DataStore access)
	local useMemory=store==nil
	local maps={}              -- [map name] = SortedMap (or a local stand-in)
	local queue={}             -- [k] = {[shard] = {[uid] = {c, s}}}
	local board={}             -- [k] = {[uid] = {c, s, n}}: leaderboard writes pending
	local acked={}             -- [k] = {[uid] = highest score the store acknowledged (or refused)}
	local mirrorQ={}           -- [k] = {[group] = {[shard] = {ver, h}}}
	local keyState={}          -- ["<map>/<key>"] = {fails, at}
	local wrote={}             -- [k] = true: this server wrote scores for contest k (it helps seal)
	local liveEst={}           -- [k] = {sum, at, board = {[slot] = {{n, s, u}}}, boardAt}
	local results={}           -- [k] = cleaned sealed result
	local resultTry={}         -- [k] = os.clock() of the last result read / seal attempt
	local names={}             -- [uid] = display name (online journals)
	local lastEnter={}         -- [UserId] = os.clock()
	local pendingQ={}          -- QC L4: {{uid, k, slot, score, name, low}} queued by forget(), merged by the heartbeat / drain
	local flushAt,mirrorAt=0,0
	local busy=false
	local jitter=Random.new()
	local trophyRng=Random.new() -- trophy rolls: their own stream (never shifts the shared gather rolls)
	-- DataStore helpers (ok, value).
	local function dsGet(key)
		if useMemory or not store then return true,deepCopy(memory[key]) end
		local ok,value=pcall(function() return store:GetAsync(key) end)
		if not ok and RunService:IsStudio() then useMemory=true; return true,deepCopy(memory[key]) end
		return ok,value
	end
	local function dsUpdate(key,transform)
		if useMemory or not store then
			local value=transform(deepCopy(memory[key]))
			if value~=nil then memory[key]=deepCopy(value) end
			return true,if value~=nil then deepCopy(value) else nil
		end
		local ok,value=pcall(function() return store:UpdateAsync(key,transform) end)
		if not ok and RunService:IsStudio() then useMemory=true; return dsUpdate(key,transform) end
		return ok,value
	end
	-- A local stand-in for a MemoryStore SortedMap (no MemoryStoreService, or Studio without access).
	local function localMap()
		local data={}
		return {local_=true,
			GetAsync=function(_,key) local e=data[key] if e then return deepCopy(e.value),e.sortKey end return nil end,
			UpdateAsync=function(_,key,transform)
				local e=data[key]
				local value,sortKey=transform(if e then deepCopy(e.value) else nil,e and e.sortKey)
				if value~=nil then data[key]={value=deepCopy(value),sortKey=sortKey} end
				return if value~=nil then deepCopy(value) else nil
			end,
			RemoveAsync=function(_,key) data[key]=nil end,
			GetRangeAsync=function(_,_,count,lower,upper)
				local lo,hi=lower and lower.sortKey or -math.huge,upper and upper.sortKey or math.huge
				local list={}
				for key,e in pairs(data) do
					if type(e.sortKey)=="number" and e.sortKey>lo and e.sortKey<hi then table.insert(list,{key=key,value=deepCopy(e.value),sortKey=e.sortKey}) end
				end
				table.sort(list,function(a,b) if a.sortKey~=b.sortKey then return a.sortKey>b.sortKey end return a.key<b.key end)
				while #list>count do table.remove(list) end
				return list
			end}
	end
	local function mapOf(name)
		local m=maps[name]
		if m then return m end
		if memoryStore then
			local ok,res=pcall(function() return memoryStore:GetSortedMap(name) end)
			if ok and res then m=res end
		end
		m=m or localMap()
		maps[name]=m
		local n=0
		for _ in pairs(maps) do n+=1 end
		if n>24 then table.clear(maps); maps[name]=m end -- bounded: older contests' maps are fetched again if needed
		return m
	end
	-- ok, value for "get" | "update" | "remove" | "range" on a contest map.
	local function ms(name,method,key,transform,k,a,b,c)
		local m=mapOf(name)
		local ok,value=pcall(function()
			if method=="get" then return m:GetAsync(key) end
			if method=="remove" then return m:RemoveAsync(key) end
			if method=="range" then
				local direction=nil
				pcall(function() direction=Enum.SortDirection.Descending end)
				return m:GetRangeAsync(direction,a,b,c)
			end
			return m:UpdateAsync(key,transform,CT.ttl(k,os.time()))
		end)
		if not ok and not m.local_ and RunService:IsStudio() then
			maps[name]=localMap()
			return ms(name,method,key,transform,k,a,b,c)
		end
		return ok,value
	end
	local function keyReady(name) local st=keyState[name] return st==nil or os.clock()>=st.at end
	local function keyFailed(name)
		local st=keyState[name] or {fails=0,at=0}
		st.fails+=1
		st.at=os.clock()+CT.backoff(st.fails,jitter:NextNumber())
		keyState[name]=st
	end
	local function keyOk(name) keyState[name]=nil end
	-- Journal records.
	local function rec(p)
		local c=p.contests
		if type(c)~="table" or type(c.open)~="table" or type(c.best)~="table" or type(c.history)~="table" then c=CT.migrate(c); p.contests=c end
		return c
	end
	local function trec(p)
		local t=p.trophy
		if type(t)~="table" or type(t.caught)~="table" or type(t.best)~="table" or type(t.pity)~="table" or type(t.claimed)~="table" then t=TF.migrate(t); p.trophy=t end
		return t
	end
	Contests.rec,Contests.trec=rec,trec
	local function applyPerk(p)
		local c=rec(p)
		if type(p.perkStats)~="table" then p.perkStats={} end
		p.perkStats.contests=CT.almanacStats(c.almanac)
	end
	function Contests.migrate(p)
		p.contests=CT.migrate(p.contests)
		p.trophy=TF.migrate(p.trophy)
		applyPerk(p)
	end
	local function itemName(id) return Data.Items[id] and Data.Items[id].name or tostring(id) end
	local function uidOf(player) return tostring(player.UserId) end
	local function nameOf(player)
		local ok,n=pcall(function() return player.DisplayName end)
		if not ok or type(n)~="string" or n=="" then n=type(player.Name)=="string" and player.Name or ("Wayfarer"..tostring(player.UserId)) end
		return string.sub(n,1,20)
	end
	-- Queue ---------------------------------------------------------------------------
	local function enqueue(uid,k,slot,score,name,low)
		local shard=CT.shardOf(tonumber(uid))
		queue[k]=queue[k] or {}
		queue[k][shard]=queue[k][shard] or {}
		queue[k][shard][uid]={c=slot,s=score,l=low or nil}
		board[k]=board[k] or {}
		board[k][uid]={c=slot,s=score,n=name}
		wrote[k]=true
	end
	-- QC L4: forget() never touches the queues (a flush may be iterating them
	-- across a yield); its entries wait in pendingQ until the heartbeat or the
	-- drain merges them.
	local function mergePending()
		if #pendingQ==0 then return end
		local list=pendingQ
		pendingQ={}
		for _,e in ipairs(list) do enqueue(e[1],e[2],e[3],e[4],e[5],e[6]) end
	end
	-- Re-queue a journal's entries the stores have not acknowledged (cur, and
	-- closed entries still inside their write window). sink(uid, k, slot, score,
	-- name, low) defaults to enqueue. low = below CT.QUALIFY_FARMING (QC L9).
	local function requeue(player,p,now,sink)
		sink=sink or enqueue
		local c=rec(p)
		local uid=uidOf(player)
		local low=level(p.xp and p.xp.Farming or 0)<CT.QUALIFY_FARMING
		local function want(e)
			if type(e)~="table" or whole(e.s)<1 then return end
			local w=CT.window(e.k)
			if now>=w.writeDeadline then return end
			local slot=CT.featured(e.k,e.c)
			if not slot then return end
			local done=acked[e.k] and acked[e.k][uid]
			if done and done>=e.s then return end
			local pending=queue[e.k] and queue[e.k][CT.shardOf(tonumber(uid))]
			pending=pending and pending[uid]
			if pending and pending.s>=e.s then return end
			sink(uid,e.k,slot,math.min(whole(e.s),CT.SCORE_CAP),names[uid] or nameOf(player),low)
		end
		want(c.cur)
		for _,e in ipairs(c.open) do want(e) end
	end
	local function ack(k,uid,score)
		acked[k]=acked[k] or {}
		if (acked[k][uid] or 0)<score then acked[k][uid]=score end
	end
	-- One UpdateAsync per pending shard (force: ignore backoff, e.g. at shutdown).
	-- QC L4: every loop below walks a snapshot of the keys (UpdateAsync yields).
	local function keysOf(t)
		local out={}
		for key in pairs(t) do table.insert(out,key) end
		return out
	end
	local function flushQueue(now,force,deadline)
		for _,k in ipairs(keysOf(queue)) do
			local shards=queue[k]
			local name=CT.mapName(k)
			for _,shard in ipairs(if shards then keysOf(shards) else {}) do
				if deadline and os.clock()>=deadline then return end
				local key=CT.shardKey(shard)
				local ops=shards[shard]
				if ops and (force or keyReady(name.."/"..key)) then
					local batch={}
					for uid,op in pairs(ops) do batch[uid]={c=op.c,s=op.s,l=op.l} end
					local verdicts
					local ok,committed=ms(name,"update",key,function(old)
						local item
						item,verdicts=CT.applyScores(old,batch,k,os.time())
						return item
					end,k)
					if ok then
						keyOk(name.."/"..key)
						for uid,op in pairs(batch) do
							local v=verdicts and verdicts[uid]
							if v and (v.v=="ok" or v.v=="stale" or v.v=="late" or v.v=="full" or v.v=="bad") then
								-- refused scores are not retried (the journal keeps its score; cut-offs still apply)
								ack(k,uid,if v.v=="ok" or v.v=="stale" then math.max(op.s,whole(v.s)) else op.s)
								local cur=ops[uid]
								if cur and cur.s<=op.s then ops[uid]=nil end
							end
						end
						if type(committed)=="table" and whole(committed.ver)>0 then
							local g=CT.groupOf(shard)
							mirrorQ[k]=mirrorQ[k] or {}
							mirrorQ[k][g]=mirrorQ[k][g] or {}
							mirrorQ[k][g][tostring(shard)]={ver=whole(committed.ver),h=committed.h}
						end
						if not next(ops) then shards[shard]=nil end
					else
						keyFailed(name.."/"..key)
					end
				end
			end
			if shards and queue[k]==shards and not next(shards) then queue[k]=nil end
		end
		-- Leaderboard entries (bounded per flush).
		local budget=CT.LB_BATCH
		for _,k in ipairs(keysOf(board)) do
			local entries=board[k]
			local name=CT.boardName(k)
			if not entries then continue end
			if os.time()>=CT.window(k).writeDeadline then board[k]=nil
			else
				for _,uid in ipairs(keysOf(entries)) do
					local e=entries[uid]
					if budget<=0 or (deadline and os.clock()>=deadline) then return end
					if e and (force or keyReady(name.."/"..uid)) then
						budget-=1
						local ok=ms(name,"update",uid,function(old)
							if type(old)=="table" and whole(old.s)>=e.s then return nil end
							return {c=e.c,s=e.s,n=e.n},e.c*1e8+e.s
						end,k)
						if ok then keyOk(name.."/"..uid); if entries[uid]==e then entries[uid]=nil end else keyFailed(name.."/"..uid) end
					end
				end
				if board[k]==entries and not next(entries) then board[k]=nil end
			end
		end
	end
	local function flushMirrors(force,deadline)
		for _,k in ipairs(keysOf(mirrorQ)) do
			local groups=mirrorQ[k]
			local name=CT.mapName(k)
			for _,g in ipairs(if groups then keysOf(groups) else {}) do
				if deadline and os.clock()>=deadline then return end
				local key=CT.groupKey(g)
				local entries=groups[g]
				if entries and (force or keyReady(name.."/"..key)) then
					local ok=ms(name,"update",key,function(old) return CT.mirror(old,k,entries) end,k)
					-- a newer mirror queued during the yield stays queued
					if ok then keyOk(name.."/"..key); if groups[g]==entries then groups[g]=nil end else keyFailed(name.."/"..key) end
				end
			end
			if groups and mirrorQ[k]==groups and not next(groups) then mirrorQ[k]=nil end
		end
	end
	-- Live estimate: the CT.GROUPS histogram items and the top entries per crop.
	local function readLive(k)
		local name=CT.mapName(k)
		local groups={}
		for g=1,CT.GROUPS do
			local ok,item=ms(name,"get",CT.groupKey(g))
			if not ok then return false end
			groups[g]=item
		end
		local entry={sum=CT.sumGroups(groups),at=os.time(),board={}}
		for slot=1,CT.FEATURED do
			local ok,list=ms(CT.boardName(k),"range",nil,nil,k,CT.LB_TOP,{sortKey=slot*1e8},{sortKey=(slot+1)*1e8})
			local rows={}
			if ok and type(list)=="table" then
				for _,row in ipairs(list) do
					local v=type(row)=="table" and row.value
					if type(v)=="table" and #rows<CT.LB_TOP then table.insert(rows,{n=type(v.n)=="string" and string.sub(v.n,1,20) or "Wayfarer",s=whole(v.s),u=tostring(row.key)}) end
				end
			end
			entry.board[slot]=rows
		end
		liveEst[k]=entry
		-- bounded: keep the last few contests only
		for old in pairs(liveEst) do if old<k-2 then liveEst[old]=nil end end
		return true
	end
	-- Sealing --------------------------------------------------------------------------
	local function trySeal(k)
		resultTry[k]=os.clock()
		local w=CT.window(k)
		local ok,stored=dsGet(CT.resultKey(k))
		if not ok then return false end
		local final=CT.cleanResult(stored,k)
		if not final then
			-- The score items expire TTL_PAD after the close: past that, never seal from empty items.
			if os.time()>=w.ends+CT.TTL_PAD-300 then return false end
			local name=CT.mapName(k)
			local okClaim,claim=ms(name,"update","seal",function(old)
				if type(old)=="table" and old.by~=uid and (tonumber(old.till) or 0)>os.time() then return nil end
				return {by=uid,till=os.time()+CT.SEAL_LEASE}
			end,k)
			if not okClaim or type(claim)~="table" or claim.by~=uid then return false end
			local shards={}
			for s=1,CT.SHARDS do
				local okRead,item=ms(name,"get",CT.shardKey(s))
				if not okRead then return false end
				if type(item)=="table" then shards[s]=CT.cleanShard(item,k) end
			end
			local result=CT.seal(k,shards)
			-- Names of the top three per crop (from the leaderboard map).
			for slot=1,CT.FEATURED do
				for _,e in ipairs(result.slots[slot].top) do
					local okName,v=ms(CT.boardName(k),"get",e.u)
					if okName and type(v)=="table" and type(v.n)=="string" then e.n=string.sub(v.n,1,20) end
				end
			end
			local okWrite,written=dsUpdate(CT.resultKey(k),function(old)
				if type(old)=="table" and whole(old.k)==k then return nil end
				return result
			end)
			if not okWrite then return false end
			if written==nil then
				local okAgain,again=dsGet(CT.resultKey(k))
				if not okAgain then return false end
				written=again
			end
			final=CT.cleanResult(written,k)
		end
		if final then results[k]=final; return true end
		return false
	end
	-- Journal settlement ------------------------------------------------------------------
	local function announce(p,entry) if Features.announce then Features.announce(p,entry) end end
	-- Close the current entry once its contest has ended (keeps it pending for the result).
	local function closeEntry(p,now)
		local c=rec(p)
		local e=c.cur
		if not e then return false end
		local w=CT.window(e.k)
		if now<w.ends then return false end
		c.cur=nil
		if whole(e.s)<1 then return false end
		c.entries+=1
		if whole(e.s)>whole(c.best[e.c]) then
			local first=c.best[e.c]==nil
			c.best[e.c]=whole(e.s)
			if not first then announce(p,{kind="contest",phase="best",crop=e.c,score=e.s}) end
		end
		table.insert(c.open,{k=e.k,c=e.c,s=whole(e.s)})
		while #c.open>CT.OPEN_MAX do table.remove(c.open,1) end
		return true
	end
	local function pay(player,p,e,result)
		local c=rec(p)
		local slot=CT.featured(e.k,e.c)
		local def=CT.CropById[e.c]
		local placed=def~=nil and whole(e.s)>=def.min
		local bracket=result and slot and CT.bracketOf(result,slot,e.s,e.c) or nil
		local medals,xp=CT.reward(e.c,bracket,placed)
		c.medals+=medals
		c.earned+=medals
		if placed then c.placed+=1 end
		if bracket then c.brackets[bracket]=whole(c.brackets[bracket])+1 end
		if xp>0 then grantXp(p,"Farming",xp) end
		table.insert(c.history,1,{k=e.k,c=e.c,s=whole(e.s),b=bracket,m=medals})
		while #c.history>CT.HISTORY do table.remove(c.history) end
		announce(p,{kind="contest",phase="result",crop=e.c,score=e.s,bracket=bracket,medals=medals})
		note(p,"Harvest Contest result • "..itemName(e.c).." "..whole(e.s)..(if bracket then " • "..bracket.." bracket, +"..medals.." Harvest Medals" elseif placed then " • no bracket" else " • below the "..(def and def.min or 0).." minimum")
			..(if xp>0 then " • +"..xp.." Farming XP" else ""))
		p.started=true
	end
	-- Pays every pending entry whose result is known; expires entries whose result can no longer be sealed.
	local function settleOpen(player,p,now)
		local c=rec(p)
		local changed=false
		local i=1
		while i<=#c.open do
			local e=c.open[i]
			local w=CT.window(e.k)
			local result=results[e.k]
			if result then
				table.remove(c.open,i); pay(player,p,e,result); changed=true
			elseif now>=w.ends+CT.TTL_PAD+CT.RESULT_SLOTS*CT.PERIOD//2 then
				-- No sealed result exists any more (no server could seal in time): participation only.
				table.remove(c.open,i); pay(player,p,e,nil); changed=true
			else
				i+=1
			end
		end
		return changed
	end
	-- Snapshot hook: roll / pay / announce; returns true when anything changed.
	function Contests.refresh(player,p)
		local now=os.time()
		local c=rec(p)
		names[uidOf(player)]=nameOf(player)
		-- QC L3: only a live journal (lease held, or a preview) closes or is paid;
		-- a snapshot built while the lease lapses never pays a journal that won't save.
		local changed=false
		if live(player) then
			changed=closeEntry(p,now)
			if settleOpen(player,p,now) then changed=true end
		end
		local at=CT.at(now)
		if at.active and c.ann<at.k then
			c.ann=at.k
			-- QC L11: the bell toast only for Farming 5+ or a recent entrant.
			if CT.wantsStartToast(level(p.xp and p.xp.Farming or 0),c,at.k) then
				announce(p,{kind="contest",phase="start",crops=at.crops})
				changed=true
			end
		end
		if p.perkStats==nil or (p.perkStats.contests==nil)~=(c.almanac<=0) then applyPerk(p) end
		return changed
	end
	-- Harvest credit (field gathers and Verdant Garden plots). Returns the entry's score or nil.
	function Contests.harvest(p,crop,n)
		n=whole(n)
		if n<1 or not CT.CropById[crop] then return nil end
		local now=os.time()
		local at=CT.at(now)
		if not at.active then return nil end
		local slot=CT.featured(at.k,crop)
		if not slot then return nil end
		local c=rec(p)
		closeEntry(p,now)
		local e=c.cur
		if e and e.k==at.k then
			if e.c~=crop then
				if whole(e.s)>0 then return nil end
				e.c=crop -- an entry chosen but not yet scored follows the first featured harvest
			end
		else
			e={k=at.k,c=crop,s=0,at=now}
			c.cur=e
		end
		e.s=math.min(whole(e.s)+n,CT.SCORE_CAP)
		return e.s
	end
	-- QC L8: the running contest's entry crop (nil without an entry), so a
	-- garden harvest-all credits the entered crop's plots first.
	function Contests.entryCrop(p)
		local at=CT.at(os.time())
		local e=rec(p).cur
		if at.active and e and e.k==at.k then return e.c end
		return nil
	end
	-- Heartbeat --------------------------------------------------------------------------
	function Contests.tick()
		local now=os.time()
		for userId,at in pairs(lastEnter) do if os.clock()-at>CT.ENTER_COOLDOWN then lastEnter[userId]=nil end end
		if busy then return end
		busy=true
		local pushes={}
		local okRun,err=pcall(function()
			local wanted={}
			mergePending()
			for player,p in pairs(profiles) do
				if live(player) then
					if Contests.refresh(player,p) then pushes[player]=true end
					-- QC M4: a preview (failed-load) journal never writes scores or waits on a seal.
					if not preview[player] then
						requeue(player,p,now)
						for _,e in ipairs(rec(p).open) do wanted[e.k]=true end
					end
				end
			end
			if next(queue) or next(board) then
				if os.clock()>=flushAt then flushAt=os.clock()+CT.FLUSH; flushQueue(now,false) end
			end
			if next(mirrorQ) and os.clock()>=mirrorAt then mirrorAt=os.clock()+CT.MIRROR; flushMirrors(false) end
			-- Live estimate for the running contest (only while someone here has an entry in it).
			local at=CT.at(now)
			if at.active then
				local entrants=false
				for player,p in pairs(profiles) do
					local e=rec(p).cur
					if e and e.k==at.k and whole(e.s)>0 and not preview[player] then entrants=true end -- QC M4
				end
				local l=liveEst[at.k]
				if entrants and (not l or os.clock()>=l.clock+CT.READ) then
					if readLive(at.k) then liveEst[at.k].clock=os.clock()
					elseif l then l.clock=os.clock() -- failed read: keep the last estimate, try again after CT.READ
					else liveEst[at.k]={sum=CT.sumGroups({}),at=0,board={},clock=os.clock()} end
				end
			end
			-- Seal / read results: contests this server wrote for, or journals here are waiting on.
			for k in pairs(wrote) do
				if now>=CT.window(k).ends+CT.TTL_PAD then wrote[k]=nil else wanted[k]=true end
			end
			-- QC M2: every live server helps seal the latest closed contest (the seal
			-- lease keeps it to one shard reader), so a contest is sealed even when
			-- every server its entrants scored on has closed.
			local last=CT.indexAt(now)
			if now<CT.window(last).sealAt then last-=1 end
			if now<CT.window(last).ends+CT.TTL_PAD-300 then wanted[last]=true end
			for k in pairs(wanted) do
				local w=CT.window(k)
				if not results[k] and now>=w.sealAt and os.clock()-(resultTry[k] or -math.huge)>=CT.SEAL_RETRY then trySeal(k) end
			end
			for k in pairs(results) do if now>=CT.window(k).ends+CT.RESULT_SLOTS*CT.PERIOD then results[k]=nil end end
			for k in pairs(acked) do if now>=CT.window(k).writeDeadline+60 then acked[k]=nil end end
			CT.prune(mirrorQ,keyState,now) -- QC L5 / L10: mirror queues and key backoff past the write deadline
			for k in pairs(resultTry) do if results[k] or now>=CT.window(k).ends+CT.RESULT_SLOTS*CT.PERIOD then resultTry[k]=nil end end
			-- Pay journals whose results just arrived.
			for player,p in pairs(profiles) do
				if live(player) and settleOpen(player,p,now) then pushes[player]=true end
			end
		end)
		busy=false
		for player in pairs(pushes) do if player.Parent and profiles[player] then update:FireClient(player,snapshot(player,nil)) end end
		if not okRun then error(err,0) end
	end
	-- Shutdown: write queued scores and mirrors (ignoring backoff) before the journals save.
	function Contests.drain(budget)
		local deadline=os.clock()+(budget or 6)
		while busy and os.clock()<deadline do task.wait(0.1) end
		if busy then return end
		busy=true
		pcall(function()
			local now=os.time()
			mergePending()
			for player,p in pairs(profiles) do if not preview[player] then requeue(player,p,now) end end -- QC M4
			for _=1,2 do
				if not (next(queue) or next(board)) or os.clock()>=deadline then break end
				flushQueue(now,true,deadline)
			end
			if next(mirrorQ) and os.clock()<deadline then flushMirrors(true,deadline) end
		end)
		busy=false
	end
	local function loop()
		pcall(Contests.tick)
		task.delay(CT.TICK,loop)
	end
	task.delay(CT.TICK,loop)
	-- A leaving journal's unacknowledged score waits in pendingQ (QC L4): the
	-- next heartbeat merges it and a flush writes it.
	function Contests.forget(player)
		local p=profiles[player]
		if p and not preview[player] then
			pcall(requeue,player,p,os.time(),function(...) table.insert(pendingQ,{...}) end)
		end
		names[uidOf(player)]=nil
		lastEnter[player.UserId]=nil
	end
	-- Snapshot key `contests`.
	function Contests.state(player,p)
		local now=os.time()
		local c=rec(p)
		local at=CT.at(now)
		local out={now=now,k=at.k,active=at.active,starts=at.starts,ends=at.ends,crops=at.crops,
			next={k=at.k+1,starts=at.nextWindow.starts,crops=at.nextWindow.crops},
			medals=c.medals,earned=c.earned,entries=c.entries,placed=c.placed,best=c.best,brackets=c.brackets,almanac=c.almanac,
			titles=c.titles,title=c.title,pending=#c.open,history={}}
		for i=1,math.min(6,#c.history) do out.history[i]=c.history[i] end
		local e=c.cur
		if e and e.k==at.k then
			local slot=CT.featured(e.k,e.c)
			out.entry={c=e.c,s=whole(e.s),slot=slot,min=CT.CropById[e.c].min}
			local l=liveEst[at.k]
			if l and l.at>0 and slot and whole(e.s)>0 then
				local bracket,rank,n=CT.estimate(l.sum[slot],e.s,e.c)
				out.estimate={bracket=bracket,rank=rank,n=n,at=l.at}
			end
		end
		local l=liveEst[at.k]
		if l and l.at>0 then
			out.board={}
			local me=uidOf(player)
			for slot=1,CT.FEATURED do
				local rows={}
				for i,row in ipairs(l.board[slot] or {}) do rows[i]={n=row.n,s=row.s,me=row.u==me or nil} end
				out.board[slot]=rows
			end
			out.boardAt=l.at
		end
		return out
	end
	-- Snapshot key `trophies`.
	function Contests.trophyState(player,p)
		local t=trec(p)
		local now=os.time()
		local cal=Data.calendarAt(now)
		local ev=Data.eventState(workspace,now)
		return {total=t.total,diamonds=t.diamonds,casts=t.casts,caught=t.caught,best=t.best,pity=t.pity,bait=t.bait,
			baitHave=t.bait and (p.items[t.bait] or 0) or 0,claimed=t.claimed,title=t.title,
			hour=TF.hourAt(now),season=cal.season,event=ev.event,hood=p.equipment and p.equipment.helmet=="GillwardHood" or false}
	end
	-- Trophy Angling ------------------------------------------------------------------
	local function glintgillLevel(p)
		local pet=Progression.activePet(p)
		return if pet and pet.id==TF.PET then whole(pet.level) else 0
	end
	function Contests.trophyCast(player,p,toolId,region)
		local water=TF.waterOf(region)
		if not water or not TF.waterHasFish(water) then return "" end
		local t=trec(p)
		t.casts=math.min(whole(t.casts)+1,1e9)
		local now=os.time()
		local bait=nil
		if t.bait then
			if (p.items[t.bait] or 0)>0 then
				bait=t.bait
				p.items[bait]-=1
				if p.items[bait]<=0 then p.items[bait]=nil end
			else
				note(p,"Out of "..itemName(t.bait).." • bait unloaded")
				t.bait=nil
			end
		end
		local rod=toolId and Data.Items[toolId]
		local ctx={water=water,hour=TF.hourAt(now),season=Data.calendarAt(now).season,event=Data.eventState(workspace,now).event,
			rod=rod and whole(rod.toolTier) or 0,fishing=level(p.xp.Fishing),bait=bait,
			hood=p.equipment and p.equipment.helmet=="GillwardHood",petLevel=glintgillLevel(p)}
		local fish,tier=TF.roll(ctx,function(id) return t.pity[id] end,trophyRng:NextNumber(),trophyRng:NextNumber(),trophyRng:NextNumber())
		if not fish then return "" end
		local new=TF.record(t,fish.id,tier)
		local xp=TF.xp(fish,tier)
		grantXp(p,"Fishing",xp)
		p.started=true
		if tier=="Gold" or tier=="Diamond" or new then announce(p,{kind="trophy",fish=fish.id,tier=tier,new=new or nil}) end
		if tier=="Diamond" and Features.announce then
			local who=nameOf(player)
			for other,op in pairs(profiles) do
				if other~=player and live(other) then
					Features.announce(op,{kind="trophyWorld",fish=fish.id,tier=tier,who=who})
					-- QC L1: a toast-only push (no full snapshot per player per Diamond).
					if other.Parent and Features.toastPayload then update:FireClient(other,Features.toastPayload(other,op)) end
				end
			end
		end
		-- A ledger tier newly within reach: one toast per tier.
		t.ledgerAnn=type(t.ledgerAnn)=="table" and t.ledgerAnn or {}
		for _,l in ipairs(TF.Ledger) do
			if not t.claimed[l.id] and not t.ledgerAnn[l.id] and TF.ledgerDone(t.best,l) then
				t.ledgerAnn[l.id]=true
				announce(p,{kind="trophyLedger",ledger=l.id})
			end
		end
		return "   ·   "..tier.." trophy: "..fish.name.."! +"..xp.." Fishing XP"
	end
	-- Verbs ----------------------------------------------------------------------------
	local function lots(item)
		local id,n=nil,1
		if validId(item) then
			id=string.match(item,"^(%w+)$")
			if not id then
				local a,b=string.match(item,"^(%w+):(%d+)$")
				id,n=a,tonumber(b)
			end
		end
		return id,n
	end
	local function buy(player,p,item)
		local c=rec(p)
		local id,n=lots(item)
		local e=id and CT.ShopById[id]
		if not e then return "The Medal Exchange does not stock that." end
		if not n or n<1 or n>16 or n%1~=0 then return "Choose 1 to 16." end
		if e.kind~="item" or e.unique then n=1 end
		local cost=CT.offerCost(e,c.almanac)
		if not cost then return "Your Furrow Almanac is complete." end
		cost*=n
		if e.kind=="title" and c.titles[e.title] then return "You already hold that title." end
		if e.kind=="item" then
			if e.level and level(p.xp.Farming)<e.level then return itemName(e.item).." requires Farming "..e.level.."." end
			if e.unique and ((p.items[e.item] or 0)>0 or table.find(p.accessoryBag or {},e.item)) then return "You already own a "..itemName(e.item).."." end
			-- QC M1: never a second copy of a base you already upgraded (owned or bagged).
			if e.unique then
				for _,up in ipairs(CT.upgradesOf(e.item)) do
					if (p.items[up] or 0)>0 or table.find(p.accessoryBag or {},up) then return "You already own a "..itemName(up)..", the upgrade of the "..itemName(e.item).."." end
				end
			end
			-- QC M5: the garden-level gate of the Verdant Garden shop's own offer.
			if e.gardenLevel and Data.Garden.level(type(p.garden)=="table" and tonumber(p.garden.xp) or 0)<e.gardenLevel then
				return itemName(e.item).." requires garden level "..e.gardenLevel.."."
			end
			if e.upgrade and (p.items[e.upgrade] or 0)<1 and not table.find(p.accessoryBag or {},e.upgrade) then return "Bring your "..itemName(e.upgrade).." to upgrade it." end
		end
		if c.medals<cost then return "You need "..cost.." Harvest Medals (you have "..c.medals..")." end
		c.medals-=cost
		c.spent+=cost
		p.started=true
		if e.kind=="almanac" then
			c.almanac+=1
			applyPerk(p)
			return "Furrow Almanac volume "..c.almanac.." • +"..CT.ALMANAC[c.almanac].." Farming Fortune (permanent) • -"..cost.." Harvest Medals"
		elseif e.kind=="title" then
			c.titles[e.title]=true
			return "Title unlocked: "..CT.TitleById[e.title].title.." • wear it from Workshop › Contests • -"..cost.." Harvest Medals"
		end
		if e.upgrade then
			if (p.items[e.upgrade] or 0)>0 then
				p.items[e.upgrade]-=1
				if p.items[e.upgrade]<=0 then p.items[e.upgrade]=nil end
				-- An equipped copy stays equipped: the bag entry moves to the upgrade.
				local i=table.find(p.accessoryBag or {},e.upgrade)
				if i and (p.items[e.upgrade] or 0)<=0 then p.accessoryBag[i]=e.item end
			end
		end
		p.items[e.item]=(p.items[e.item] or 0)+e.amount*n -- shop purchases go straight to the satchel (never collect())
		return "Bought "..(e.amount*n).."× "..itemName(e.item).." • -"..cost.." Harvest Medals"
	end
	function Contests.action(player,p,verb,item,prompt)
		local now=os.time()
		if verb=="contestEnter" then
			local at=CT.at(now)
			if not at.active then return "No Harvest Contest is running. The next opens in "..CT.span(at.nextWindow.starts-now).."." end
			if not (validId(item) and CT.featured(at.k,item)) then return "Choose one of this contest's featured crops." end
			local c=rec(p)
			closeEntry(p,now)
			local e=c.cur
			if e and e.k==at.k and whole(e.s)>0 then
				return if e.c==item then "You are already competing with "..itemName(item).."." else "You are competing with "..itemName(e.c).." this contest; entries are locked once you score."
			end
			local wait=(lastEnter[player.UserId] or -math.huge)+CT.ENTER_COOLDOWN-os.clock()
			if wait>0 then return "One moment…" end
			lastEnter[player.UserId]=os.clock()
			c.cur={k=at.k,c=item,s=0,at=now}
			return "Entered with "..itemName(item).." • harvest it before the bell in "..CT.span(at.ends-now).."."
		elseif verb=="contestBuy" then
			return buy(player,p,item)
		elseif verb=="contestTitle" then
			local c=rec(p)
			if item=="none" then c.title=nil; player:SetAttribute("ContestTitle",""); return "Contest title hidden." end
			if not (validId(item) and c.titles[item]) then return "Unlock that title at the Medal Exchange first." end
			c.title=item
			player:SetAttribute("ContestTitle",CT.TitleById[item].title)
			return "Now wearing: "..CT.TitleById[item].title.."."
		elseif verb=="trophyBait" then
			local t=trec(p)
			if item=="none" then t.bait=nil; return "Bait unloaded." end
			if not (validId(item) and TF.Baits[item]) then return "Choose a trophy bait." end
			if (p.items[item] or 0)<1 then return "You have no "..itemName(item)..". Cook some at a Hearth (Cooking "..TF.Baits[item].level..")." end
			t.bait=item
			return itemName(item).." loaded • one is used per cast in trophy waters."
		elseif verb=="trophyClaim" then
			local t=trec(p)
			local l=validId(item) and TF.LedgerById[item]
			if not l then return "Choose a ledger tier." end
			if t.claimed[l.id] then return "You already claimed the "..l.name.."." end
			if not TF.ledgerDone(t.best,l) then
				return "The "..l.name.." needs "..TF.ledgerNeed(l).." trophy fish at "..l.need.tier.." or better (you have "..TF.countAt(t.best,l.need.tier)..")."
			end
			t.claimed[l.id]=true
			local parts={}
			if l.item then p.items[l.item]=(p.items[l.item] or 0)+1; table.insert(parts,"+1 "..itemName(l.item)) end
			if l.title then table.insert(parts,"title "..l.title) end
			if l.xp then grantXp(p,"Fishing",l.xp); table.insert(parts,"+"..l.xp.." Fishing XP") end
			p.started=true
			return "The Trophy Keeper signs your "..l.name.."! "..table.concat(parts,", ")
		elseif verb=="trophyTitle" then
			local t=trec(p)
			if item=="none" then t.title=nil; player:SetAttribute("TrophyTitle",""); return "Trophy title hidden." end
			local l=validId(item) and TF.LedgerById[item]
			if not (l and l.title and t.claimed[l.id]) then return "Claim that ledger tier from the Trophy Keeper first." end
			t.title=l.id
			player:SetAttribute("TrophyTitle",l.title)
			return "Now wearing: "..l.title.."."
		end
		return "Unknown action."
	end
	-- Titles back on join (server-set attributes).
	function Contests.publish(player,p)
		local c,t=rec(p),trec(p)
		player:SetAttribute("ContestTitle",c.title and CT.TitleById[c.title] and CT.TitleById[c.title].title or "")
		local l=t.title and TF.LedgerById[t.title]
		player:SetAttribute("TrophyTitle",l and l.title or "")
	end
end
-- <<< END Contests & Trophy Angling <<<
------------------------------------------------------------------------------
-- >>> BEGIN Sky Surges (Surges team; docs/DEPTH-CONTRACT.md §63) >>>
-- Hourly server-wide skill events. Data and every pure rule: the "Sky Surges"
-- section of shared/GameData.lua (Data.Surges = SG).
-- * Schedule: SG.at(os.time()) names the surge (k, event, window), identical on
--   every server; one 20-minute surge an hour, eight events in rotation.
-- * Contribution comes only from validated actions: a §42 struck-node break of
--   the event's skill (Surges.harvest, from Strike.harvest) or a credited kill
--   with a real damage share (Surges.kill, from bridge "kill"). Presence alone
--   never scores; SG.addPoints caps each event minute and the total; repeat
--   breaks of one node key fade (SG.nodePoints); identical reel timings stop
--   scoring; tiers need points in several distinct minutes (anti-AFK).
-- * The journal is the source of truth for a contribution (p.surges.cur): it
--   follows the journal through a leave, a rejoin or a server hop, and is paid
--   exactly once per surge key (p.surges.paid) by whichever server holds the
--   journal's lease once the surge has ended (online at the bell: right away,
--   with this server's top-3 rank; otherwise on the next load, without a rank).
-- * This server's board (boards[k]) keeps a departed contributor's points
--   scored HERE until the surge ends here; ranks (finals[k]) are drawn on those
--   points among journals present at the bell, only with enough qualifying
--   contributors (SG.RANK_MIN) and never on a private server (QC M3). Shared
--   progress / goal / waves / the Champion live in shared[k] and are published
--   as the workspace attribute IsleSurge (SG.encode) for the client HUD and
--   combat.server.lua (event-only incursion spawns, the Champion).
-- * BindToClose settles ended entries of live journals; a surge still running
--   simply saves with the journal (paid after its bell, anywhere).
------------------------------------------------------------------------------
do
	local SG=Data.Surges
	local whole=SG.whole
	local function itemName(id) return Data.Items[id] and Data.Items[id].name or tostring(id) end
	local boards={}   -- [k] = {[uid] = {s (journal), m, here (points scored on this server), n}}
	local shared={}   -- [k] = {progress, goal, n, champion, won}
	local finals={}   -- [k] = {[uid] = rank}: drawn at the bell among present contributors
	local reels={}    -- [uid] = ring of recent cast→reel timings (QC M7; session only)
	local published=nil
	local rng=nil      -- own stream (created on first use; never shifts the shared gather rolls)
	local function roll()
		rng=rng or Random.new()
		return rng:NextNumber()
	end
	local function rec(p)
		local r=p.surges
		if type(r)~="table" or r.v~=SG.VERSION or type(r.paid)~="table" or type(r.titles)~="table" or type(r.bought)~="table" or type(r.brews)~="table" then
			r=SG.migrate(r); p.surges=r
		end
		return r
	end
	local function uidOf(player) return tonumber(player.UserId) or 0 end
	local function nameOf(player)
		local ok,n=pcall(function() return player.DisplayName end)
		if ok and type(n)=="string" and n~="" then return string.sub(n,1,20) end
		ok,n=pcall(function() return player.Name end)
		return if ok and type(n)=="string" then string.sub(n,1,20) else "Wayfarer"
	end
	local function announce(p,entry) if Features.announce then Features.announce(p,entry) end end
	local function boardOf(k) local b=boards[k]; if not b then b={}; boards[k]=b end return b end
	local function sharedOf(w)
		local s=shared[w.k]
		if not s then s={progress=0,goal=SG.goalFor(w.event,1),n=0}; shared[w.k]=s end
		return s
	end
	-- QC M3: no top-3 ranks on a private (reserved / VIP) server.
	local function privateServer()
		local ok,id=pcall(function() return game.PrivateServerId end)
		return ok and type(id)=="string" and id~=""
	end
	Surges.privateServer=privateServer
	local function present()
		local here={}
		for player in pairs(profiles) do if player.Parent then here[uidOf(player)]=player end end
		return here
	end
	-- Ranks at the bell (idempotent): present, qualifying journals, by points scored on
	-- this server; rank r needs SG.RANK_MIN[r] qualifying contributors present.
	local function finalize(k)
		if finals[k] then return finals[k] end
		local f={}
		finals[k]=f
		if privateServer() then return f end
		local here=present()
		local list={}
		for uid,e in pairs(boards[k] or {}) do
			if here[uid] and e.here>0 and SG.tierFor(e.s,SG.activeMinutes(e.m),e.d) then table.insert(list,{uid=uid,s=e.here}) end
		end
		table.sort(list,function(a,b) if a.s~=b.s then return a.s>b.s end return a.uid<b.uid end)
		for i=1,math.min(#list,#SG.TOP_BONUS) do
			if #list>=(SG.RANK_MIN[i] or math.huge) then f[list[i].uid]=i end
		end
		return f
	end
	-- Pays a closed entry once (only while the journal's lease is held). Returns true when it changed the journal.
	local function settle(player,p,now)
		local r=rec(p)
		local cur=r.cur
		if not cur then return false end
		local w=SG.window(cur.k)
		if now<w.ends or not live(player) then return false end
		r.cur=nil
		if SG.isPaid(r,cur.k) then return true end
		local rank=boards[cur.k] and finalize(cur.k)[uidOf(player)] or nil
		local skill=w.event.skill
		local out=SG.settle(cur,{uid=uidOf(player),rank=rank,skillLevel=level(p.xp and p.xp[skill] or 0)})
		SG.markPaid(r,cur.k)
		r.events+=1
		r.best=math.max(r.best,whole(cur.s))
		if out.tier then
			r.tiers[out.tier]=(r.tiers[out.tier] or 0)+1
			r.tokens+=out.tokens
			r.earned+=out.tokens
			if out.rank then r.tops+=1 end
			for id,n in pairs(out.items) do if Data.Items[id] and n>0 then pickup(p,id,n) end end
			p.started=true
		end
		table.insert(r.history,1,{k=cur.k,e=cur.e,s=whole(cur.s),t=out.tier,tk=out.tokens})
		while #r.history>SG.HISTORY do table.remove(r.history) end
		if whole(cur.s)>0 then
			announce(p,{kind="surge",phase="reward",event=cur.e,tier=out.tier,tokens=out.tokens,rank=out.rank})
			if out.tier then
				local parts={"+"..out.tokens.." Surge Tokens"}
				for id,n in pairs(out.items) do table.insert(parts,"+"..n.." "..itemName(id)) end
				if #out.prizes>0 then table.insert(parts,#out.prizes.." raffle ticket"..(if #out.prizes==1 then "" else "s").." drawn") end
				note(p,w.event.name..": "..SG.TierById[out.tier].name.." • "..table.concat(parts,", "))
			end
		end
		return true
	end
	Surges.settle=settle
	-- The goal is reached (or the Champion fell): every contributor present shares it.
	local function win(w,s)
		if s.won then return end
		s.won=true
		for other,op in pairs(profiles) do
			local oc=live(other) and rec(op).cur
			if oc and oc.k==w.k and whole(oc.s)>0 then oc.goal=true; announce(op,{kind="surge",phase="goal",event=w.id}) end
		end
	end
	-- The running entry for surge w (settles an older one first); nil when it cannot score.
	local function entryFor(player,p,w,now)
		local r=rec(p)
		if r.cur and r.cur.k~=w.k then settle(player,p,now) end
		if r.cur and r.cur.k~=w.k then return nil end -- an older entry still waits for its lease (never mixed)
		if SG.isPaid(r,w.k) then return nil end
		if not r.cur then r.cur=SG.newEntry(w) end
		return r.cur
	end
	-- Credits points to the running surge (validated action only). Returns the points added.
	local function credit(player,p,w,pts,now,free)
		local cur=entryFor(player,p,w,now)
		if not cur then return 0 end
		local add=SG.addPoints(cur,w,pts,now,free)
		if add<=0 then return 0 end
		local uid=uidOf(player)
		local b=boardOf(w.k)
		local e=b[uid]
		if not e then e={here=0}; b[uid]=e end
		e.s,e.m,e.d,e.n=cur.s,cur.m,SG.distinctOf(cur),nameOf(player)
		e.here+=add -- QC M3: ranks count only what was scored on this server
		local s=sharedOf(w)
		local n=0
		for _ in pairs(b) do n+=1 end
		s.n=n
		s.goal=math.max(s.goal,SG.goalFor(w.event,n))
		if w.event.kind=="incursion" then
			s.progress=math.min(s.goal,s.progress+add)
			if not s.champion and s.progress>=s.goal then
				s.champion=true
				local where=Data.RegionArt and Data.RegionArt.Regions and Data.RegionArt.Regions[w.region]
				for other,op in pairs(profiles) do
					if live(other) then announce(op,{kind="surge",phase="champion",event=w.id,where=where and where.name or w.region}) end
				end
			end
		else
			s.progress+=add
			if s.progress>=s.goal then win(w,s) end
		end
		if s.won then cur.goal=true end
		p.started=true
		return add
	end
	local function nodeXZ(node)
		local ok,pos=pcall(function() return node.Position end)
		if ok and typeof(pos)=="Vector3" then return pos.X,pos.Z end
		return nil
	end
	-- QC M7: a fishing reel scores only while the journal's cast→reel timings vary
	-- (SG.REEL_RING identical timings in a row stop scoring). Bite delays are server
	-- random, so this only catches a fixed-timer client; the minute cap and node
	-- fading are the real limits.
	local function reelOk(uid,elapsed)
		if type(elapsed)~="number" then return true end
		local ring=reels[uid]
		if not ring then ring={}; reels[uid]=ring end
		table.insert(ring,math.floor(elapsed*20+0.5))
		while #ring>SG.REEL_RING do table.remove(ring,1) end
		if #ring<SG.REEL_RING then return true end
		for i=2,#ring do if ring[i]~=ring[1] then return true end end
		return false
	end
	Surges.reelOk=reelOk
	-- §42 Strike.harvest hook (a validated break that succeeded). xpRaw = the harvest's
	-- XP before the festival multiplier, fest = that multiplier. Returns nil outside a
	-- surge of this skill, else {xp (one stochastic rounding, QC L3), extra = {[item] = n}
	-- (≤ 1 surge item), text}.
	function Surges.harvest(player,p,resource,node,xpRaw,fest,elapsed,toolId)
		local now=os.time()
		local w=SG.at(now)
		if not w.active or type(resource)~="table" or resource.skill~=w.event.skill then return nil end
		local e=w.event
		local x,z=nodeXZ(node)
		local key=tostring(if x then SG.nodeKey(x,z) else 0)
		local lit=e.kind=="lit" and x~=nil and SG.lit(w.k,SG.nodeKey(x,z),now,e)
		local gust=e.kind=="gust" and SG.gust(now)
		local cur=entryFor(player,p,w,now)
		-- QC M1: festival × council × mastery × pet; the surge only fills the gap to +25 %.
		local base=math.max(1,tonumber(resource.xp) or 1)
		local mastery=math.max(1,(tonumber(xpRaw) or base)/base)
		local council=if Council.xpMult then math.max(1,tonumber(Council.xpMult(resource.skill)) or 1) else 1
		local pet=math.max(1,tonumber(Progression.petSkillXpMult(p,resource.skill)) or 1)
		local mult=SG.xpMult(e,(tonumber(fest) or 1)*council*mastery*pet)
		local xp=SG.round((tonumber(xpRaw) or 0)*(tonumber(fest) or 1)*mult,roll())
		if not cur then return {xp=xp,extra={},text=""} end
		-- QC M5: the lit / gust bonus once per node key per slot / gust.
		local bonusOk=SG.bonusAllowed(cur,key,lit,gust,now)
		local o=SG.breakOutcome(e,resource,lit and bonusOk,gust and bonusOk,roll,{level=level(p.xp.Fishing or 0),rod=whole(validId(toolId) and Data.Items[toolId] and Data.Items[toolId].toolTier)})
		if lit and bonusOk then SG.mapSet(cur.lb,key,SG.litSlot(now)) end
		if gust and bonusOk and next(o.extra) then SG.mapSet(cur.gb,key,SG.gustIndex(now)) end
		-- QC M7: repeat breaks of one node fade; identical reel timings stop scoring.
		local hits=(cur.nk[key] or 0)+1
		if not SG.mapSet(cur.nk,key,hits) then hits=1 end
		local pts=SG.nodePoints(o.points,hits)
		if resource.skill=="Fishing" and not reelOk(uidOf(player),elapsed) then pts=0 end
		local add=credit(player,p,w,pts,now)
		if o.lantern and add>0 then cur.l=math.min(999,whole(cur.l)+1) end
		local bits={}
		if lit then table.insert(bits,if bonusOk then "surge-lit" else "lit (bonus taken)") end
		for id,n in pairs(o.extra) do table.insert(bits,"+"..n.." "..itemName(id)) end
		if o.lantern and add>0 then table.insert(bits,"a lantern") end
		table.insert(bits,"+"..add.." surge pts")
		return {xp=xp,extra=o.extra,points=add,lit=lit,text="   ·   "..table.concat(bits," · ")}
	end
	-- Bridge "kill" hook: only a credited kill with a real damage share (payload.task) scores.
	-- payload.surge (an event-only incursion spawn, QC M4) pays surge points only.
	function Surges.kill(player,p,monsterId,monster,payload)
		local now=os.time()
		local w=SG.at(now)
		if not w.active or w.event.family~="Combat" or type(payload)~="table" then return 0 end
		if payload.champion==true then
			local s=shared[w.k]
			if w.event.kind~="incursion" or not s or not s.champion then return 0 end
			win(w,s) -- QC L5: any credited Champion kill wins the surge
			local cur=entryFor(player,p,w,now)
			if not cur or cur.ch then return 0 end
			-- QC L5: points by the real damage share vs the creature's base health.
			local baseHp=math.max(1,tonumber(monster and monster.hp) or 1)
			local share=math.clamp((tonumber(payload.damage) or 0)/baseHp,0,1)
			local pts=math.floor(SG.killPoints(w,monsterId,monster,true)*share)
			if pts<=0 then return 0 end
			cur.ch=true
			cur.kc=whole(cur.kc)+1
			local add=credit(player,p,w,pts,now,true)
			if s.won then cur.goal=true end
			return add
		end
		if payload.task~=true then return 0 end
		local pts=SG.killPoints(w,monsterId,monster,false)
		if pts<=0 then return 0 end
		local cur=entryFor(player,p,w,now)
		if not cur then return 0 end
		local add=credit(player,p,w,pts,now)
		if add>0 then cur.kc=math.min(9999,whole(cur.kc)+1) end
		return add
	end
	-- Snapshot / heartbeat hook: pay an ended entry, the "soon" and "start" toasts.
	-- Returns "full" (journal changed), "toast" (toast only) or nil.
	function Surges.refresh(player,p)
		local now=os.time()
		local r=rec(p)
		local changed=nil
		if r.cur and settle(player,p,now) then changed="full" end
		local at=SG.at(now)
		if at.soon and r.soon~=at.k+1 then
			r.soon=at.k+1
			announce(p,{kind="surge",phase="soon",event=at.id,left=at.starts-now})
			changed=changed or "toast"
		elseif at.active and r.ann~=at.k+1 then
			r.ann,r.soon=at.k+1,at.k+1
			announce(p,{kind="surge",phase="start",event=at.id})
			changed=changed or "toast"
		end
		return changed
	end
	local function liveState(now,at)
		if at.active then
			local s=shared[at.k]
			local phase=if s and s.won then "won" elseif s and s.champion then "champion" else "active"
			local goal=s and s.goal or SG.goalFor(at.event,1)
			local progress=s and s.progress or 0
			return {k=at.k,e=at.id,phase=phase,progress=progress,goal=goal,wave=if at.event.kind=="incursion" then SG.waveOf(at.event,progress,goal) else 0,
				n=s and s.n or 0,region=at.region,bounty=at.bounty}
		elseif at.soon then
			return {k=at.k,e=at.id,phase="soon",progress=0,goal=SG.goalFor(at.event,1),wave=0,n=0,region=at.region,bounty=at.bounty}
		end
		return {k=at.k,e=at.id,phase="idle",progress=0,goal=1,wave=0,n=0}
	end
	function Surges.publish(now)
		local text=SG.encode(liveState(now,SG.at(now)))
		if text~=published then
			published=text
			pcall(function() workspace:SetAttribute(SG.ATTR,text) end)
		end
		return text
	end
	function Surges.live(now) return liveState(now or os.time(),SG.at(now or os.time())) end
	-- Heartbeat: bells, payouts, toasts, the live attribute, pruning.
	function Surges.tick()
		local now=os.time()
		local at=SG.at(now)
		for k in pairs(boards) do if now>=SG.window(k).ends then finalize(k) end end
		for player,p in pairs(profiles) do
			if live(player) then
				local ok,changed=pcall(Surges.refresh,player,p)
				if ok and changed and player.Parent then
					if changed=="full" then update:FireClient(player,snapshot(player))
					elseif Features.toastPayload then update:FireClient(player,Features.toastPayload(player,p)) end
				end
			end
		end
		local keep=at.k-2
		for _,t in ipairs({boards,shared,finals}) do
			for k in pairs(t) do if k<keep then t[k]=nil end end
		end
		Surges.publish(now)
	end
	-- Shutdown: ended entries of live journals settle before the journals save
	-- (a surge still running saves with the journal and pays after its bell, anywhere).
	function Surges.drain()
		local now=os.time()
		for player,p in pairs(profiles) do if live(player) then pcall(settle,player,p,now) end end
	end
	function Surges.forget(player) reels[uidOf(player)]=nil end
	local function loop()
		pcall(Surges.tick)
		task.delay(SG.TICK,loop)
	end
	task.delay(SG.TICK,loop)
	function Surges.migrate(p) p.surges=SG.migrate(p.surges) end
	function Surges.publishTitle(player,p)
		local r=rec(p)
		local t=r.title and SG.TitleById[r.title]
		pcall(function() player:SetAttribute(SG.TITLE_ATTR,t and t.title or "") end)
	end
	function Surges.state(player,p)
		local now=os.time()
		local at=SG.at(now)
		local r=rec(p)
		local w=if at.active or at.soon then at else at.next
		local rows={}
		local uid=uidOf(player)
		for id,e in pairs(boards[w.k] or {}) do table.insert(rows,{n=e.n,s=e.here,me=id==uid or nil,uid=id}) end
		table.sort(rows,function(a,b) if a.s~=b.s then return a.s>b.s end return a.uid<b.uid end)
		while #rows>SG.BOARD_TOP do table.remove(rows) end
		for _,row in ipairs(rows) do row.uid=nil end
		local cur=r.cur
		return {now=now,k=w.k,e=w.id,active=at.active,soon=at.soon,starts=w.starts,ends=w.ends,region=w.region,bounty=w.bounty,
			next={e=at.next.id,starts=at.next.starts},
			cur=cur and {k=cur.k,e=cur.e,s=cur.s,m=cur.m,l=cur.l,goal=cur.goal,d=SG.distinctOf(cur)} or nil,
			tokens=r.tokens,earned=r.earned,spent=r.spent,events=r.events,best=r.best,tops=r.tops,tiers=table.clone(r.tiers),
			titles=table.clone(r.titles),title=r.title,history=table.clone(r.history),board=rows,
			bought=table.clone(r.bought),brewsLeft=math.max(0,SG.BREW_CAP-(if r.brews.c==SG.cycleNow(now) then r.brews.n else 0))}
	end
	-- Verbs ----------------------------------------------------------------------------
	-- QC L2: the Event Exchange trades only beside the Surge Warden (Workspace.Townsfolk).
	local function nearWarden(player)
		local root=player.Character and player.Character:FindFirstChild("HumanoidRootPart")
		local folder=workspace:FindFirstChild("Townsfolk")
		if not root or not folder then return false end
		local radius=(Data.RegionArt and Data.RegionArt.TALK_RADIUS) or 14
		for _,model in ipairs(folder:GetChildren()) do
			if model:GetAttribute("TownsfolkRole")==SG.NPC then
				local npcRoot=model:FindFirstChild("HumanoidRootPart")
				if npcRoot and (npcRoot.Position-root.Position).Magnitude<=radius then return true end
			end
		end
		return false
	end
	local function buy(player,p,item)
		local r=rec(p)
		local e=validId(item) and SG.ShopById[item]
		if not e then return "The Event Exchange does not stock that." end
		if not nearWarden(player) then return "Find Corvina Galewright, the Surge Warden, in Compass Quay to trade." end
		if e.kind=="title" and r.titles[e.title] then return "You already hold that title." end
		local now=os.time()
		local cycle=SG.cycleNow(now)
		if e.kind=="item" then
			local def=Data.Items[e.item]
			if not def then return "The Event Exchange does not stock that." end
			-- QC H1: one per journal, tracked on the journal (never by scanning holdings).
			if e.unique and r.bought[e.id] then return "You already bought a "..def.name.." (one per journal)." end
			if e.group=="consumables" and r.brews.c==cycle and r.brews.n>=SG.BREW_CAP then
				return "The Warden's brew stock is spent for this cycle ("..SG.BREW_CAP.." per 8 surges). Come back after the next cycle."
			end
			if def.kind=="tool" then -- a tool keeps its tier's skill gate (brews are drunk without Alchemy, as everywhere)
				for skill,lvl in pairs(def.requires or {}) do
					if level(p.xp[skill] or 0)<lvl then return def.name.." requires "..skill.." "..lvl.."." end
				end
			end
		end
		if r.tokens<e.tokens then return "You need "..e.tokens.." Surge Tokens (you have "..r.tokens..")." end
		r.tokens-=e.tokens
		r.spent+=e.tokens
		p.started=true
		if e.kind=="title" then
			r.titles[e.title]=true
			return "Title unlocked: "..SG.TitleById[e.title].title.." • wear it from the Surge Warden • -"..e.tokens.." Surge Tokens"
		end
		if e.unique then r.bought[e.id]=true end
		if e.group=="consumables" then
			if r.brews.c~=cycle then r.brews.c,r.brews.n=cycle,0 end
			r.brews.n+=1
		end
		p.items[e.item]=(p.items[e.item] or 0)+e.amount -- shop purchases go straight to the satchel (never collect())
		return "Bought "..e.amount.."× "..itemName(e.item).." • -"..e.tokens.." Surge Tokens"
	end
	function Surges.action(player,p,verb,item,prompt)
		local now=os.time()
		if verb=="surgeBuy" then
			return buy(player,p,item)
		elseif verb=="surgeTitle" then
			local r=rec(p)
			if item=="none" then r.title=nil; Surges.publishTitle(player,p); return "Surge title hidden." end
			if not (validId(item) and r.titles[item]) then return "Buy that title at the Event Exchange first." end
			r.title=item
			Surges.publishTitle(player,p)
			return "Now wearing: "..SG.TitleById[item].title.."."
		elseif verb=="surgeInfo" then
			local at=SG.at(now)
			local r=rec(p)
			local tokens=" • You hold "..r.tokens.." Surge Token"..(if r.tokens==1 then "" else "s").."."
			if at.active then
				local c=r.cur
				local mine=if c and c.k==at.k then " Your score: "..whole(c.s).." over "..SG.activeMinutes(c.m).." active minutes." else " You have not scored yet."
				return at.event.name.." is running: "..SG.span(at.ends-now).." left."..mine..tokens
			end
			return "Next: "..at.event.name.." ("..at.event.family..") in "..SG.span(at.starts-now).."."..tokens
		end
		return "Unknown action."
	end
	if __SurgesHarness then __SurgesHarness(Surges) end -- headless tests only (nil in Roblox)
end
-- <<< END Sky Surges <<<
------------------------------------------------------------------------------
------------------------------------------------------------------------------
-- >>> QoL Depth (§41) >>>
-- QoL Depth team; docs/DEPTH-CONTRACT.md §41. Rules in the "QoL Depth"
-- section of shared/GameData.lua (Data.QoL = Q).
-- * Lumen Lectern (Q.Lectern): lecternVisit (world prompt) opens a 10-minute
--   window (player attribute LecternUntil); lecternStart "game:tier" spends a
--   daily attempt (UTC day, rolls forward only) and saves the session in
--   p.lectern.s, so a rejoin resumes it; lecternAnswer "<answer>" (seq: glyph
--   digits, recall: cell characters), lecternFlip "<card>" (pairs) and
--   lecternEnd (stop and keep what you won). Rewards are paid as each round /
--   pair is cleared; the bonus reveals for today's Mirror Pairs when a run ends.
--   The snapshot shows a round's glyphs / stars only during its reveal window
--   and never an unflipped card.
-- * Wardrobe (Q.Wardrobe): wardrobeSave / wardrobeWear / wardrobeClear "<slot>".
--   Wearing checks every piece first and then swaps armour and the accessory
--   bag together (all or nothing); refused within W.HURT_GRACE s of a hit
--   (bridge "damage", even fully absorbed, and any lost health: watchHealth)
--   and W.COOLDOWN s after the last swap. The same fight lockout holds the
--   armour slots and the accessory bag on equip / unequip / accessory
--   (armourLock; weapon and ammo swaps stay free); those verbs clear w.worn.
-- * Vault Charters (Q.Vault): vaultUpgrade buys the next charter from the purse;
--   interest is paid on the first refresh of each new UTC day (V.roll), on the
--   lowest vault balance since the last payment (p.vault.low).
-- * Roost tethers (Q.Tether): petTether "index:species" toggles pet.kin; a
--   tethered roster pet earns K.SHARE of the summoned pet's pet XP (grantXp),
--   or of what a max-level summoned pet would have earned. The summoned pet
--   never takes a tether slot; a pet sent to the Roost is untethered.
-- Profile: p.lectern, p.wardrobe, p.vault, pet.kin. Snapshot key qol.
------------------------------------------------------------------------------
do
	local Q=Data.QoL
	local A,W,V,K=Q.Lectern,Q.Wardrobe,Q.Vault,Q.Tether
	local whole=Q.whole
	QoL.verbs={lecternVisit=true,lecternStart=true,lecternAnswer=true,lecternFlip=true,lecternEnd=true,
		wardrobeSave=true,wardrobeWear=true,wardrobeClear=true,vaultUpgrade=true,petTether=true}
	QoL.hurtAt=QoL.hurtAt or {}
	QoL.swapAt=QoL.swapAt or {}
	local function itemName(id) return Data.Items[id] and Data.Items[id].name or tostring(id) end
	local function fmtNum(n)
		local s=tostring(math.floor(n))
		local out=s:reverse():gsub("(%d%d%d)","%1,"):reverse()
		return (out:gsub("^,",""))
	end
	-- Records ------------------------------------------------------------------
	local function lrec(p)
		if type(p.lectern)~="table" then p.lectern={used={},bonus=0,best={},runs=0} end
		return p.lectern
	end
	local function wrec(p)
		if type(p.wardrobe)~="table" then p.wardrobe={sets={}} end
		if type(p.wardrobe.sets)~="table" then p.wardrobe.sets={} end
		return p.wardrobe
	end
	local function vrec(p)
		if type(p.vault)~="table" then p.vault={tier=1,paid=0} end
		return p.vault
	end
	local function enchantLevel(p) return level(p.xp[A.SKILL]) end
	-- Lectern sessions ------------------------------------------------------------
	local function bankBonus(rec,n)
		if n>0 then rec.bonus=math.min(A.BONUS_CAP,(tonumber(rec.bonus) or 0)+n) end
	end
	-- Ends the running trial: best record and (seq / recall) today's bonus reveals.
	local function finish(p,rec,why)
		local s=rec.s
		if not s then return "" end
		rec.s=nil
		local t=A.tier(s.t)
		local cleared=if s.g=="pairs" then #(s.m or {})//2 else math.max(0,(s.r or 1)-1)
		rec.best[s.g]=math.max(tonumber(rec.best[s.g]) or 0,cleared)
		local extra=""
		if s.g~="pairs" and t then
			local before=rec.bonus or 0
			bankBonus(rec,A.bonusFor(s.g,cleared,t))
			local gained=(rec.bonus or 0)-before
			if gained>0 then extra=" · +"..gained.." Mirror Pairs reveal"..(if gained==1 then "" else "s").." today" end
		end
		return why..extra
	end
	-- Closes a trial whose time ran out (also on every refresh / rejoin).
	local function expire(p,rec,now)
		if rec.s and now>(tonumber(rec.s.ends) or 0) then
			note(p,finish(p,rec,"The lectern dims: your "..A.Games[rec.s.g].name.." timed out."))
		end
	end
	local function startRound(s,t,now)
		local n=if s.g=="seq" then s.r else A.recallCount(t,s.r)
		local reveal=math.ceil(A.revealSeconds(s.g,n))
		if s.g=="recall" then s.cells=A.makeRecall(t,s.r,roll) end
		s.shown=now
		s.reveal=reveal
		s.ends=now+reveal+A.ANSWER_SECONDS
	end
	local function grantReward(p,rw)
		if rw.k=="xp" then grantXp(p,A.SKILL,rw.n,"lectern") return "+"..fmtNum(rw.n).." Enchanting XP"
		elseif rw.k=="item" then collect(p,rw.id,rw.n) return "+"..rw.n.." "..itemName(rw.id)
		end
		return "+"..rw.n.." reveals"
	end
	function QoL.lecternAction(player,p,verb,item)
		local rec=lrec(p)
		local now=os.time()
		A.roll(rec,Q.dayOf(now))
		expire(p,rec,now)
		if verb=="lecternStart" then
			if rec.s then return "Finish your "..A.Games[rec.s.g].name.." first (or stop it)." end
			if (tonumber(player:GetAttribute("LecternUntil")) or 0)<now then return "Touch the "..A.NAME.." in the Aether Museum to begin a trial." end
			local g,ti=nil,nil
			if validId(item) then g,ti=string.match(item,"^(%a+):(%d)$") end
			local game=g and A.Games[g]
			local t=ti and A.tier(tonumber(ti))
			if not game or not t then return "Choose a trial and a tier." end
			if enchantLevel(p)<t.level then return t.id.." trials require Enchanting "..t.level.."." end
			if A.left(rec,g)<1 then return "No "..game.name.." attempts left today. The lectern renews at the UTC day." end
			rec.used[g]=(tonumber(rec.used[g]) or 0)+1
			rec.runs=(tonumber(rec.runs) or 0)+1
			local s={g=g,t=t.index}
			if g=="seq" then
				s.seq=A.makeSequence(t,roll); s.r=1
				startRound(s,t,now)
			elseif g=="recall" then
				s.r=1
				startRound(s,t,now)
			else
				local cards,rewards=A.makeBoard(t,roll)
				s.cards,s.rw,s.m,s.won=cards,rewards,{},{}
				s.left=A.reveals(t,rec.bonus)
				rec.bonus=0 -- the day's bonus reveals go into this board
				s.ends=now+A.PAIRS_SECONDS
			end
			rec.s=s
			p.started=true
			return t.id.." "..game.name.." begins. "..game.text
		elseif verb=="lecternEnd" then
			if not rec.s then return "No trial is running." end
			return finish(p,rec,"You step back from the lectern and keep what you won.")
		elseif verb=="lecternAnswer" then
			local s=rec.s
			if not s or s.g=="pairs" then return "No trial is waiting for an answer." end
			if type(item)~="string" or #item>25 then return "That answer does not fit this round." end
			local t=A.tier(s.t)
			if not t then rec.s=nil return "The lectern resets." end
			local right=if s.g=="seq" then A.checkSequence(s.seq,s.r,item) else A.checkRecall(s.cells,item)
			if not right then return finish(p,rec,"The glyphs scatter: round "..s.r.." missed. "..A.Games[s.g].name.." ends.") end
			local xp=A.roundXp(t,s.r)
			grantXp(p,A.SKILL,xp,"lectern")
			local cleared=s.r
			if cleared>=A.rounds(t,s.g) then
				s.r=cleared+1
				return finish(p,rec,"Perfect "..A.Games[s.g].name.."! Round "..cleared.." cleared · +"..fmtNum(xp).." Enchanting XP")
			end
			s.r=cleared+1
			startRound(s,t,now)
			return "Round "..cleared.." cleared · +"..fmtNum(xp).." Enchanting XP. Watch closely…"
		elseif verb=="lecternFlip" then
			local s=rec.s
			if not s or s.g~="pairs" then return "No Mirror Pairs board is open." end
			local i=whole(item)
			local card=i and i==tonumber(item) and tostring(i)==item and s.cards[i]
			if not card then return "Choose a card." end
			if table.find(s.m,i) then return "That pair is already matched." end
			if s.open==i then return "That card is already turned." end
			if (s.left or 0)<1 then return finish(p,rec,"Your lights are spent.") end
			s.left-=1
			local msg
			if not s.open then
				s.open,s.miss=i,nil
				msg="You turn a "..A.GLYPHS[card.g].id.." glyph."
			else
				local other=s.cards[s.open]
				if other.p==card.p then
					table.insert(s.m,s.open); table.insert(s.m,i)
					local rw=s.rw[card.p]
					if rw.k=="reveal" then s.left+=rw.n end
					table.insert(s.won,card.p)
					s.open,s.miss=nil,nil
					msg="Matched "..A.GLYPHS[card.g].id.."! "..grantReward(p,rw)
				else
					s.miss={s.open,i}
					s.open=nil
					msg="No match."
				end
			end
			if #s.m>=#s.cards then return finish(p,rec,msg.." · Every pair matched!") end
			if s.left<1 then return finish(p,rec,msg.." · Your lights are spent.") end
			return msg
		end
		return "Unknown action."
	end
	local function lecternView(player,p,now)
		local rec=lrec(p)
		A.roll(rec,Q.dayOf(now))
		local left={}
		for _,g in ipairs(A.GameOrder) do left[g]=A.left(rec,g) end
		local view={tier=A.bestTier(enchantLevel(p)),level=enchantLevel(p),left=left,bonus=rec.bonus or 0,best=rec.best or {},runs=rec.runs or 0,
			resetIn=(Q.dayOf(now)+1)*Q.DAY-now,visitIn=math.max(0,(tonumber(player:GetAttribute("LecternUntil")) or 0)-now)}
		local s=rec.s
		if s then
			local t=A.tier(s.t)
			local v={g=s.g,t=s.t,endsIn=math.max(0,(tonumber(s.ends) or now)-now)}
			if s.g=="seq" or s.g=="recall" then
				v.r,v.rounds=s.r,A.rounds(t,s.g)
				v.reveal=s.reveal
				local showing=now<(s.shown or 0)+(s.reveal or 0)
				v.showing=showing
				-- QC L6: the remaining reveal window (a resume shows only what is left).
				v.revealIn=if showing then (s.shown or 0)+(s.reveal or 0)-now else 0
				if s.g=="seq" then
					v.glyphs=t.glyphs
					if showing then v.show=table.move(s.seq,1,s.r,1,{}) end
				else
					v.cols,v.rows,v.n=t.grid[1],t.grid[2],#(s.cells or {})
					if showing then v.show=table.clone(s.cells) end
				end
			else
				v.n,v.cols,v.left=#s.cards,math.ceil(math.sqrt(#s.cards)),s.left
				local face={}
				for _,i in ipairs(s.m) do face[tostring(i)]={g=s.cards[i].g,m=true,rw=s.rw[s.cards[i].p]} end
				if s.open then face[tostring(s.open)]={g=s.cards[s.open].g} end
				if s.miss then for _,i in ipairs(s.miss) do face[tostring(i)]={g=s.cards[i].g,miss=true} end end
				v.face=face
				local won={}
				for _,pi in ipairs(s.won) do table.insert(won,s.rw[pi]) end
				v.won=won
			end
			view.session=v
		end
		return view
	end
	-- Wardrobe -----------------------------------------------------------------
	local function hurtLeft(player)
		local hurt=QoL.hurtAt[player]
		return if hurt then W.HURT_GRACE-(os.clock()-hurt) else 0
	end
	-- QC L1: the fight lockout also holds the armour slots and the accessory bag
	-- ("bag") on equip / unequip / accessory. Weapon (and ammo) swaps stay free.
	function QoL.armourLock(player,slot)
		if slot~="bag" and not table.find(W.SLOTS,slot) then return nil end
		if hurtLeft(player)>0 then return "You can't change "..(if slot=="bag" then "accessories" else "armour").." mid-fight. Catch your breath first." end
		return nil
	end
	-- QC L7: armour or the bag changed outside the wardrobe: no loadout is "worn".
	function QoL.gearChanged(p,slot)
		if slot~="bag" and not table.find(W.SLOTS,slot) then return end
		if type(p.wardrobe)=="table" then p.wardrobe.worn=nil end
	end
	-- QC L1: lost health from any source counts as a hit. Compared as a share
	-- of MaxHealth: applyStats keeps the health fraction when gear or stats
	-- change MaxHealth, so a stat change is never read as a hit.
	function QoL.watchHealth(player,humanoid)
		local changed=humanoid.HealthChanged
		if not changed then return end
		local function frac() local m=tonumber(humanoid.MaxHealth) or 0 return if m>0 then (tonumber(humanoid.Health) or 0)/m else 0 end
		local last=frac()
		changed:Connect(function()
			local now=frac()
			if now<last-1e-3 then QoL.hurtAt[player]=os.clock() end
			last=now
		end)
	end
	function QoL.wardrobeAction(player,p,verb,item)
		local w=wrec(p)
		local slots=W.slotsFor(level(p.xp.Combat))
		local i=validId(item) and whole(item)
		if not i or tostring(i)~=item or i<1 or i>W.MAX then return "Choose a wardrobe slot." end
		if i>slots then return "Wardrobe slot "..i.." opens at Combat "..W.UNLOCKS[math.ceil((i-3)/2)].."." end
		local key=tostring(i)
		if verb=="wardrobeSave" then
			local set=W.clean(W.capture(p.equipment,p.accessoryBag))
			if not set then return "Wear some armour or accessories first, then save the loadout." end
			w.sets[key]=set
			w.worn=i
			return "Loadout "..i.." saved."
		elseif verb=="wardrobeClear" then
			if not w.sets[key] then return "Wardrobe slot "..i.." is already empty." end
			w.sets[key]=nil
			if w.worn==i then w.worn=nil end
			return "Loadout "..i.." cleared. Your gear stays where it is."
		end
		-- wardrobeWear
		local set=w.sets[key]
		if not set then return "Wardrobe slot "..i.." is empty." end
		if hurtLeft(player)>0 then return "You can't change loadouts mid-fight. Catch your breath first." end
		local last=QoL.swapAt[player]
		if last and os.clock()-last<W.COOLDOWN then return "Your wardrobe is still settling ("..math.ceil(W.COOLDOWN-(os.clock()-last)).."s)." end
		local ok,why=W.check(set,p.items,Progression.accessorySlots(p),function(req) return Progression.meetsRequirements(p,req) end)
		if not ok then return why end
		-- §60 QC M1: the shared crypt equip rule (spent pieces, spent meters).
		for _,s in ipairs(W.SLOTS) do
			local refuse=set[s] and Crypts.equipBlock and Crypts.equipBlock(p,set[s])
			if refuse then return refuse end
		end
		-- All checks passed: swap armour and the accessory bag together.
		for _,s in ipairs(W.SLOTS) do p.equipment[s]=set[s] end
		p.accessoryBag=table.clone(set.acc or {})
		w.worn=i
		QoL.swapAt[player]=os.clock()
		return "Loadout "..i.." on: "..#(set.acc or {}).." accessories."
	end
	local function wardrobeView(player,p)
		local w=wrec(p)
		local sets={}
		for i=1,W.MAX do
			local set=w.sets[tostring(i)]
			sets[i]=if set then set else false
		end
		local last=QoL.swapAt[player]
		local wait=math.max(0,if last then W.COOLDOWN-(os.clock()-last) else 0,hurtLeft(player))
		return {slots=W.slotsFor(level(p.xp.Combat)),max=W.MAX,worn=w.worn,sets=sets,wait=math.ceil(wait),accSlots=Progression.accessorySlots(p)}
	end
	-- Vault Charters -------------------------------------------------------------
	-- QC L5: interest pays on the lowest balance since the last payment.
	local function low(p,v)
		local bank=tonumber(p.bank) or 0
		local l=tonumber(v.low)
		if not l or l~=l or l>bank then l=bank end
		return math.max(0,l)
	end
	function QoL.bankLowered(p)
		local v=vrec(p)
		v.low=low(p,v)
	end
	function QoL.vaultRefresh(p,now)
		local v=vrec(p)
		local seen=v.day
		local due=V.roll(v,Q.dayOf(now),low(p,v))
		if due>0 then
			p.bank+=due
			v.paid=(tonumber(v.paid) or 0)+due
			v.last=due
			p.bankRevision=(p.bankRevision or 0)+1
			note(p,"Vault interest: +"..fmtNum(due).." coins ("..V.tier(v.tier).name..")")
		end
		-- A new day: the count restarts at the balance after the payment, so a
		-- later deposit only counts once it has stayed through a whole day.
		if v.day~=seen then v.low=math.max(0,math.floor(tonumber(p.bank) or 0)) end
	end
	local function vaultUpgrade(p)
		local v=vrec(p)
		local nextTier=V.Tiers[(v.tier or 1)+1]
		if not nextTier then return "Your vault already holds the "..V.tier(v.tier).name.."." end
		for id,tier in pairs(nextTier.needs) do
			if Progression.collectionTier(p,id)<tier then return nextTier.name.." needs "..itemName(id).." collection tier "..tier.."." end
		end
		if p.coins<nextTier.cost then return nextTier.name.." costs "..fmtNum(nextTier.cost).." coins from your purse." end
		p.coins=p.coins-nextTier.cost -- (verify-council scans the blocks before perform for coin changes)
		v.tier=nextTier.index
		return "Odile seals your "..nextTier.name..": interest on up to "..fmtNum(nextTier.cap).." vault coins, at most "..fmtNum(V.maxDaily(nextTier)).." a day."
	end
	local function vaultView(p,now)
		local v=vrec(p)
		local t=V.tier(v.tier)
		local n=V.Tiers[t.index+1]
		local need
		if n then
			need={}
			for _,id in ipairs((function() local ids={} for id in pairs(n.needs) do table.insert(ids,id) end table.sort(ids) return ids end)()) do
				table.insert(need,{id=id,tier=n.needs[id],have=Progression.collectionTier(p,id)})
			end
		end
		return {tier=t.index,rate=t.rate,cap=t.cap,maxDaily=V.maxDaily(t),next=V.interest(t,low(p,v)),paid=tonumber(v.paid) or 0,last=tonumber(v.last) or 0,
			nextIn=(Q.dayOf(now)+1)*Q.DAY-now,upgrade=n and {tier=n.index,cost=n.cost,need=need} or nil}
	end
	-- Roost tethers --------------------------------------------------------------
	-- QC L4: the summoned pet never takes a tether slot.
	local function tetherCount(p)
		local n=0
		for index,pet in ipairs(p.pets) do if type(pet)=="table" and pet.kin and index~=p.activePet then n+=1 end end
		return n
	end
	-- gain: the summoned pet's pet XP (or, at max level, what it would have earned).
	function QoL.tetherShare(p,gain)
		if type(gain)~="number" or gain<=0 or gain~=gain or gain==math.huge then return end
		local slots=K.slotsFor(Progression.tamingLevel(p))
		local used=0
		for index,pet in ipairs(p.pets) do
			if used>=slots then break end
			if type(pet)=="table" and pet.kin and index~=p.activePet and Data.PetById[pet.id] then
				used+=1
				if pet.level<Data.PET_MAX_LEVEL then Progression.addXpToPet(pet,gain*K.SHARE) end
			end
		end
	end
	local function tether(p,item)
		local raw,species=nil,nil
		if validId(item) then raw,species=string.match(item,"^(%d+):(%w+)$") end
		local index=raw and tonumber(raw)
		local pet=index and p.pets[index]
		if type(pet)~="table" or pet.id~=species or not Data.PetById[pet.id] then return "Choose one of your pets." end
		local name=Data.PetById[pet.id].name
		if pet.kin then pet.kin=nil return name.." is untethered." end
		local slots=K.slotsFor(Progression.tamingLevel(p))
		if slots<1 then return "Tethers open at Taming "..K.UNLOCKS[1].."." end
		if tetherCount(p)>=slots then return "All "..slots.." tether"..(if slots==1 then " is" else "s are").." in use. Untether a pet first." end
		pet.kin=true
		return name.." is tethered: it earns "..math.floor(K.SHARE*100).."% of your summoned pet's XP."
	end
	local function tetherView(p)
		local slots=K.slotsFor(Progression.tamingLevel(p))
		local rows={}
		local used=0
		for index,pet in ipairs(p.pets) do
			if type(pet)=="table" and pet.kin and Data.PetById[pet.id] then
				local lvl=Progression.petLevel(pet)
				local maxed=lvl>=Data.PET_MAX_LEVEL
				local need=if not maxed then math.max(0,Data.petXpToNext(lvl,Progression.petRarity(pet))-(pet.xp or 0)) else 0
				local active=p.activePet==index
				local sharing=not active and used<slots
				if not active then used+=1 end
				table.insert(rows,{index=index,id=pet.id,level=lvl,need=math.ceil(need),activeXp=K.activeXpFor(need),active=active,
					sharing=sharing,max=maxed or nil})
			end
		end
		return {slots=slots,used=used,share=K.SHARE,unlocks=K.UNLOCKS,taming=Progression.tamingLevel(p),pets=rows}
	end
	-- Dispatch -----------------------------------------------------------------
	function QoL.action(player,p,verb,item,prompt)
		if verb=="lecternVisit" then
			if not prompt then return "Touch the "..A.NAME.." in the Aether Museum." end
			player:SetAttribute("LecternUntil",os.time()+A.VISIT_SECONDS)
			player:SetAttribute("IsleStation","Lectern")
			player:SetAttribute("IsleStationVisit",(player:GetAttribute("IsleStationVisit") or 0)+1)
			return "The "..A.NAME.." hums awake • choose a trial in your atlas."
		elseif verb=="lecternStart" or verb=="lecternAnswer" or verb=="lecternFlip" or verb=="lecternEnd" then
			return QoL.lecternAction(player,p,verb,item)
		elseif verb=="wardrobeSave" or verb=="wardrobeWear" or verb=="wardrobeClear" then
			return QoL.wardrobeAction(player,p,verb,item)
		elseif verb=="vaultUpgrade" then
			return vaultUpgrade(p)
		elseif verb=="petTether" then
			return tether(p,item)
		end
		return "Unknown action."
	end
	function QoL.refresh(player,p)
		local now=os.time()
		local rec=lrec(p)
		A.roll(rec,Q.dayOf(now))
		expire(p,rec,now)
		QoL.vaultRefresh(p,now)
	end
	function QoL.state(player,p)
		local now=os.time()
		return {lectern=lecternView(player,p,now),wardrobe=wardrobeView(player,p),vault=vaultView(p,now),tether=tetherView(p)}
	end
	-- Migration: bounded, well-formed records; never pays anything.
	function QoL.migrate(p)
		local rec=lrec(p)
		rec.day=whole(rec.day,0)
		local used={}
		for _,g in ipairs(A.GameOrder) do
			local n=whole(type(rec.used)=="table" and rec.used[g],0)
			if n and n>0 then used[g]=math.min(n,A.Games[g].attempts) end
		end
		rec.used=used
		rec.bonus=math.clamp(whole(rec.bonus,0) or 0,0,A.BONUS_CAP)
		local best={}
		for _,g in ipairs(A.GameOrder) do
			local n=whole(type(rec.best)=="table" and rec.best[g],0,64)
			if n and n>0 then best[g]=n end
		end
		rec.best=best
		rec.runs=whole(rec.runs,0) or 0
		local s=rec.s
		if s~=nil then
			local t=type(s)=="table" and A.tier(s.t)
			local okSession=t and A.Games[s.g]~=nil and whole(s.ends)~=nil
			if okSession and s.g=="seq" then okSession=type(s.seq)=="table" and #s.seq==t.seqRounds and whole(s.r,1,t.seqRounds)~=nil
			elseif okSession and s.g=="recall" then okSession=type(s.cells)=="table" and #s.cells<=t.cells and whole(s.r,1,t.recallRounds)~=nil
			elseif okSession then okSession=type(s.cards)=="table" and #s.cards==2*t.pairs and type(s.rw)=="table" and type(s.m)=="table" and type(s.won)=="table" and whole(s.left,0,64)~=nil end
			if not okSession then rec.s=nil end
		end
		local w=wrec(p)
		local sets={}
		for i=1,W.MAX do
			local set=W.clean(w.sets[tostring(i)])
			if set then sets[tostring(i)]=set end
		end
		w.sets=sets
		w.worn=whole(w.worn,1,W.MAX)
		local v=vrec(p)
		v.tier=whole(v.tier,1,#V.Tiers) or 1
		v.day=whole(v.day,0)
		v.paid=whole(v.paid,0) or 0
		v.last=whole(v.last,0)
		v.low=whole(v.low,0) or math.max(0,math.floor(tonumber(p.bank) or 0))
		for _,pet in ipairs(p.pets or {}) do if type(pet)=="table" and pet.kin~=nil and pet.kin~=true then pet.kin=nil end end
		-- QC L3: a pet at the Roost is never tethered.
		if type(p.petUpgrade)=="table" and type(p.petUpgrade.pet)=="table" then p.petUpgrade.pet.kin=nil end
	end
	function QoL.forget(player)
		QoL.hurtAt[player]=nil
		QoL.swapAt[player]=nil
	end
end
-- <<< END QoL Depth <<<
------------------------------------------------------------------------------
------------------------------------------------------------------------------
-- >>> Gathering Feel (§42): struck nodes >>>
-- Gathering nodes (ore, trees, crops, fishing spots) have no prompt: the client
-- swings the held tool and invokes IsleAction("strike", <node host part>). The
-- server validates everything (a real tagged node in the workspace, owner,
-- region, ~10 studs, level and tool tier, the player's own swing cadence) and
-- applies its own damage (Data.Strike.damage: tool tier, Mining Speed / tool
-- Efficiency, levels over the requirement). Progress is per player per node
-- (no kill-stealing; another player's hits never touch yours); abandoned
-- progress heals after Data.Strike.DECAY_AFTER s. The break runs the old
-- gather harvest (Strike.harvest) exactly once, then the existing per-player
-- regrowth. Fishing: a strike casts, the fish bites after a server-chosen
-- delay (sent to the client), a strike inside the bite window reels it in.
-- Replies are compact ({strike = true, ok, reason?, hp, max, dmg, broken,
-- regrow, cast, bite, window, message}); a break also pushes a snapshot.
-- State is session-only (Strike.forget on leave).
do
	local ST=Data.Strike
	function Strike.ok(message,regrow) return message,true,regrow end
	-- The harvest a break runs exactly once (formerly the `gather` prompt branch):
	-- yield, fortune, festival, mastery, collections, contests, pickup feed, XP,
	-- gem rolls, commissions, Trails, journal counts, per-player regrowth, sea
	-- creatures and trophy fish. `elapsed`: seconds from the first strike / cast
	-- to the break (QC M5). Returns message, ok, regrowth seconds (QC L6).
	function Strike.harvest(player,p,item,node,region,elapsed)
		local resource=Progression.resource(item)
		local skill=resource.skill
		local regrowth=nodeRegrowth[node]
		local readyAt=regrowth and regrowth[player]
		if readyAt and os.clock()<readyAt then return "This node is regrowing ("..math.ceil(readyAt-os.clock()).."s)." end
		-- Legacy bonuses stack into the harvest base before fortune.
		local bonus=0
		if resource.index==1 and level(p.xp[skill])>=3 then bonus+=1 end
		local reinforced=(p.items.ReinforcedPickaxe or 0)>0
		if item=="Ore" then bonus+=if reinforced then 2 elseif (p.items.Pickaxe or 0)>0 then 1 else 0 end
		if item=="Aetherite" and reinforced then bonus+=1 end
		if region=="Skyreach" then bonus+=1 end
		if workspace:GetAttribute("FestivalResource")==item then bonus+=1 end
		-- Events hook: Skyward Calendar season/event effects (state published by festival.server.lua).
		local event=Data.eventGather(item,Data.eventState(workspace,os.time()),roll)
		bonus+=event.bonus
		Logs.prime(p) -- Commissions & Logs: Forgeheart fortune within the budget Mastery leaves
		local stats=Progression.computeStats(p,os.time())
		if Hearts.fortune then Hearts.fortune(p,skill,stats) end -- §46: tree fortune perks + Bountiful Reaping (capped)
		local ok,result=Progression.harvest(p,item,stats,roll,bonus,os.time())
		if not ok then
			if item=="Aetherite" then return result.." Train on Ore in Brassfall Cay." end
			return result
		end
		-- Events hook: festival yield/XP multipliers apply exactly once, after fortune; festival-only catches.
		local xpRaw=result.xp
		result.amount*=event.mult; result.xp=math.floor(result.xp*event.xpMult)
		-- §63 Sky Surges: contribution for this validated break, the capped XP uplift (festival × council ×
		-- mastery × pet ≤ +25 %, one stochastic rounding) and at most one surge bonus item.
		local surge=Surges.harvest and Surges.harvest(player,p,resource,node,xpRaw,event.xpMult,elapsed,result.tool)
		if surge then result.xp=surge.xp end
		-- QC L4: the per-player regrowth is set before any reward is granted, so a
		-- hook that throws mid-harvest can never leave the node harvestable again.
		-- Skill Mastery / Steadfast Pick shorten the base timer (Progression.regrowthTime,
		-- never to zero; Logs.regrow runs first so Mastery's text reports the combined
		-- timer); §42 then hands back the old hold minus the time this break took
		-- (Data.Strike.regrowth, QC M5).
		Logs.regrow(p,result,resource) -- Commissions & Logs: Steadfast Pick joins the Mastery regrowth text
		if not regrowth then regrowth={}; nodeRegrowth[node]=regrowth; watchPrompt(node) end
		local baseRegrow=tonumber(result.regrowth) or tonumber(resource.respawn) or 3
		if Hearts.regrowth then baseRegrow=Hearts.regrowth(p,skill,resource,baseRegrow) end -- §46: tree regrowth perks inside the shared passive cap (QC M2)
		local regrow=Data.Strike.regrowth(resource,baseRegrow,elapsed)
		regrowth[player]=os.clock()+regrow
		for id,n in pairs(event.extra) do pickup(p,id,n); note(p,"Festival catch • +"..n.." "..Data.Items[id].name) end
		-- Pets depth: the doubled-harvest ability is one more yield candidate inside
		-- Progression.gatherYieldMult (never stacks with mastery procs/surges).
		local petDouble=result.petDouble==true
		local mastered0=""
		pickup(p,item,result.amount)
		if surge then for id,n in pairs(surge.extra) do pickup(p,id,n) end; mastered0=surge.text end
		if skill=="Farming" and Contests.harvest then Contests.harvest(p,item,result.amount) end -- §39: Harvest Contest entry score
		grantXp(p,skill,result.xp)
		if Hearts.gather then Hearts.gather(player,p,resource) end -- §46: tree XP + Deepdust / Rootsap / Loamglow (never a coin or item)
		Held.gather(player,p,skill) -- Held items: the node's tool is in hand (auto switch, returns when idle)
		if skill=="Farming" and Garden.fieldSeed then Garden.fieldSeed(p,item) end -- Verdant Garden seed pouch
		Trails.event(p,"gather",item) -- Treasure Trails: scroll drops + trail tasks (Fishing counts as "fish")
		local mastered=mastered0..Mastery.gather(p,result) -- Skill Mastery: bonus ingots, coins, regrowth skip (§63: the surge line first)
		mastered..=Logs.gather(p,item,result,resource) -- Commissions & Logs: commission progress, Gemseeker
		mastered..=Crafting.gather(p,resource) -- Crafting: rare rough gem roll on Mining harvests
		if region then Journal.count(p,"gathers",region,1) end
		p.started=true
		local hooked,spent="",false
		if skill=="Fishing" then hooked,spent=Sea.cast(player,p,stats,result.tool,region,node) end
		-- §39: a cast that raised no sea creature (nor would have, at the cap: QC L6) may land a trophy fish (never both).
		if skill=="Fishing" and hooked=="" and not spent and Contests.trophyCast then hooked=Contests.trophyCast(player,p,result.tool,region) end
		return Strike.ok("+"..result.amount.." "..resource.name..(if petDouble then " (pet ×2)" else "").."   ·   +"..result.xp.." "..skill.." XP"..mastered..hooked,regrow)
	end

	local RATE,BURST=8,12 -- requests a second (any outcome), before any other work
	local function stateOf(player)
		local s=Strike.state[player]
		if not s then
			s={next=0,nodes={},order={},casts=0,castGap=0,tokens=BURST,tokenAt=os.clock()}
			Strike.state[player]=s
		end
		return s
	end
	function Strike.forget(player) Strike.state[player]=nil end
	local function reply(t) t.strike=true return t end
	-- A refusal with a message also arrives as a snapshot (the chat router and
	-- toasts show it, as the prompt's refusals did), at most once a second.
	local function refuse(player,s,t)
		local now=os.clock()
		if t.message and profiles[player] and now>=(s.pushAt or 0) then
			s.pushAt=now+1
			update:FireClient(player,snapshot(player,t.message))
			t.pushed=true
		end
		return reply(t)
	end
	-- A live node host: an Instance (never a client table), a BasePart in the
	-- Workspace (QC L8: a GatherNode part parked in ReplicatedStorage or other
	-- storage is refused; there is one Workspace, so "under a Workspace" is
	-- IsDescendantOf(workspace)), carrying the server-set GatherNode attribute
	-- (client attribute writes never replicate, so only real nodes pass).
	local function isNode(node)
		if typeof(node)~="Instance" then return false end
		local ok,good=pcall(function()
			return node:IsA("BasePart") and node.Parent~=nil and node:FindFirstAncestorWhichIsA("Workspace")~=nil and type(node:GetAttribute("GatherNode"))=="string"
		end)
		return ok and good==true
	end
	-- Range to the node's edge: root to centre minus half its footprint (≤ 6).
	local function gap(root,node)
		local size=node.Size
		local half=if typeof(size)=="Vector3" then math.min(6,math.max(size.X,size.Z)/2) else 0
		return (root.Position-Strike.where(node)).Magnitude-half
	end
	-- Mining Speed from the sheet (cached 3 s) + the pickaxe; every tool adds its Efficiency.
	function Strike.speed(p,s,r,toolId,tool)
		local speed=0
		if tool then
			local ench=Progression.enchantStats(p,toolId,"tool",r.skill)
			speed+=tonumber(ench.miningSpeed) or 0
			if r.skill=="Mining" then speed+=tonumber(tool.stats and tool.stats.miningSpeed) or 0 end
		end
		if r.skill=="Mining" then
			local now=os.clock()
			if not s.stats or now-(s.statsAt or 0)>3 then s.stats,s.statsAt=Progression.computeStats(p,os.time()),now end
			speed+=tonumber(s.stats.miningSpeed) or 0
		end
		if Hearts.speed then speed+=Hearts.speed(p,r.skill) end -- §46: tree speed perks (capped) + Deepcall Surge
		return speed
	end
	local function track(s,node,ns)
		s.nodes[node]=ns
		table.insert(s.order,node)
		while #s.order>ST.MAX_TRACKED do
			local old=table.remove(s.order,1)
			if old~=node then s.nodes[old]=nil end
		end
	end
	local function untrack(s,node)
		s.nodes[node]=nil
		local i=table.find(s.order,node)
		if i then table.remove(s.order,i) end
	end
	-- §42 (owner decision): special strike nodes (world.server.lua Node.special).
	-- The strike itself is the ordinary one (reach, cadence, token bucket, one
	-- clock, HP); only the break differs. Each kind: check(player, p, node) ->
	-- ok, message (no side effects) and run(player, p, node) -> message, ok,
	-- regrowth seconds. Nothing here grants a personal resource.
	local function special(node)
		local kind=node:GetAttribute("StrikeKind")
		return if type(kind)=="string" then Strike.kinds[kind] else nil
	end
	Strike.kinds={}
	-- Crew Haven stores: coop.server.lua (IsleCoopStrike) credits the crew store
	-- exactly as its retired supply prompt did (membership, hourly cap, storage, regrowth).
	local function coopHook()
		local ok,hook=pcall(function() return ServerStorage:FindFirstChild("IsleCoopStrike") end)
		return if ok and hook then hook else nil
	end
	Strike.kinds.crew={
		check=function(player,p,node)
			local hook=coopHook()
			if not hook then return false,"Crew stores are unavailable right now." end
			local ok,message=hook:Invoke("check",player,node)
			return ok==true,message
		end,
		run=function(player,p,node)
			local hook=coopHook()
			if not hook then return "Crew stores are unavailable right now.",false end
			local ok,message,regrow=hook:Invoke("credit",player,node)
			return message,ok==true,tonumber(regrow) or ST.REGROW_FLOOR
		end,
	}
	-- Raid resource rooms (§38): the break runs the retired prompt's "act".
	Strike.kinds.raid={
		check=function(player,p,node)
			if type(node:GetAttribute("RaidTarget"))~="string" then return false,"That does nothing." end
			return true
		end,
		run=function(player,p,node)
			local message,done=Raids.strikeNode(player,node)
			return message,done,Data.Raids.GATHER_COOLDOWN
		end,
	}
	-- Verdant Garden: a ripe plot (GardenHarvest = plot index, owner only)
	-- harvests through the Garden verb, the same as the ledger's Harvest.
	Strike.kinds.garden={
		check=function(player,p,node)
			local i=node:GetAttribute("GardenHarvest")
			if type(i)~="number" then return false,"That plot is not ripe." end
			return true
		end,
		run=function(player,p,node)
			local message=Garden.action(player,p,"harvestPlot",tostring(node:GetAttribute("GardenHarvest")))
			local done=type(message)=="string" and string.sub(message,1,1)=="+"
			if done then p.started=true end
			return message,done,ST.REGROW_FLOOR
		end,
	}
	-- The break: the harvest runs once (busy, a timestamp that lapses after
	-- BUSY_FOR s (QC L5), guards a re-entrant strike), then a snapshot. A refused
	-- harvest leaves a struck node at 1 HP (QC L3), so the next strike retries the
	-- break instead of starting the node over.
	local BUSY_FOR=5
	function Strike.finish(player,p,s,item,node,region,out,elapsed,ns)
		s.busy=os.clock()+BUSY_FOR
		local kind=special(node)
		local ok,message,done,regrow
		if kind then
			ok,message,done,regrow=pcall(kind.run,player,p,node)
			if ok and done then
				local regrowth=nodeRegrowth[node]
				if not regrowth then regrowth={}; nodeRegrowth[node]=regrowth; watchPrompt(node) end
				regrowth[player]=os.clock()+regrow
			end
		else
			ok,message,done,regrow=pcall(Strike.harvest,player,p,item,node,region,elapsed)
		end
		s.busy=nil
		if not ok then warn("Strike harvest failed: "..tostring(message)); message,done="That node crumbled oddly. Try again.",false end
		out.message=message
		if done then out.regrow=regrow
		else
			out.ok,out.broken,out.reason=false,nil,"harvest"
			if ns and out.max then ns.hp=1; ns.at=os.clock(); track(s,node,ns); out.hp=1 end
		end
		update:FireClient(player,snapshot(player,message))
		return reply(out)
	end
	-- QC L3: would the break's harvest be accepted? Checked before the breaking
	-- damage lands, with no side effects (the harvest's own refusals: per-player
	-- regrowth, level and tool gates). Returns ok, message.
	function Strike.accepts(player,p,item,node)
		local kind=special(node)
		if kind then return kind.check(player,p,node) end
		local readyAt=nodeRegrowth[node] and nodeRegrowth[node][player]
		if readyAt and os.clock()<readyAt then return false,"This node is regrowing ("..math.ceil(readyAt-os.clock()).."s)." end
		local r=Progression.resource(item)
		if not r then return false,"That node crumbled oddly. Try again." end
		if level(p.xp[r.skill])<r.level then return false,r.name.." requires "..r.skill.." "..r.level.."." end
		local _,tool=Progression.bestTool(p,r.skill)
		if (tool and tool.toolTier or 0)<r.tool then return false,r.name.." requires a tier "..r.tool.." "..string.lower(Data.ToolKind[r.skill]).."." end
		return true -- (the satchel has no cap today; a future "satchel full" refusal belongs here)
	end
	-- QC L1: the bite is pushed when it happens (IsleStrike:FireClient(player,
	-- "bite", node, window)), never sent with the cast, so a client cannot read
	-- the bite time ahead and reel blind.
	local biteRemote=Instance.new("RemoteEvent")
	biteRemote.Name="IsleStrike"
	biteRemote.Parent=ReplicatedStorage
	Strike.biteRemote=biteRemote
	-- §46 Rootquake: one validated shockwave into this player's own progress on
	-- every tree (Woodcutting node, not special) within `radius` studs that the
	-- player could strike now (owner, region, regrowth, level, tool). Each takes
	-- pct % of its max HP but never the last blow (floored at 1 HP), so every
	-- harvest still comes from a real strike; the progress is held from decay
	-- for `hold` s. At most `cap` trees. Returns the number of trees whose HP
	-- actually dropped (QC L3: a tree already at 1 HP does not count).
	-- QC M1: a hit node moves to the end of the tracking order (untrack +
	-- track) and a new node is only tracked while there is room, so the quake
	-- never evicts another node's progress (MAX_TRACKED is cap + 4).
	-- QC L4: the skill level and best tool are read once; cheap checks first.
	-- Candidates: AetherNode-tagged hosts (Strike.tagged overrides it in suites).
	function Strike.quake(player,p,radius,pct,cap,hold)
		local character=player.Character
		local root=character and character:FindFirstChild("HumanoidRootPart")
		if not root then return 0 end
		local hosts=Strike.tagged and Strike.tagged() or {}
		if not Strike.tagged then
			pcall(function() hosts=game:GetService("CollectionService"):GetTagged("AetherNode") end)
		end
		local s=stateOf(player)
		local now=os.clock()
		local lvl=level(p.xp.Woodcutting)
		local _,tool=Progression.bestTool(p,"Woodcutting")
		local tier=tool and tool.toolTier or 0
		local regrowths=nodeRegrowth
		local hit=0
		for _,node in ipairs(hosts) do
			if hit>=cap then break end
			if isNode(node) and gap(root,node)<=radius then
				local r=ST.resource(node:GetAttribute("GatherNode"))
				if r and r.skill=="Woodcutting" and lvl>=r.level and tier>=r.tool and not special(node) then
					local owner=node:GetAttribute("OwnerUserId")
					local region=node:GetAttribute("IsleRegion")
					local readyAt=regrowths[node] and regrowths[node][player]
					if (owner==nil or owner==player.UserId) and not (readyAt and now<readyAt) and (type(region)~="string" or regionAllowed(p,region)) then
						local maxHp=ST.maxHp(r)
						local ns=s.nodes[node]
						if ns then
							ns.hp=ST.decayed(ns.hp,maxHp,now-ns.at)
							if ns.hp>=maxHp then untrack(s,node); ns=nil end
						end
						local fresh=ns==nil
						if fresh and #s.order>=ST.MAX_TRACKED then continue end -- no room: never evict
						local before=if ns then ns.hp else maxHp
						local after=math.max(1,before-math.floor(maxHp*pct/100))
						if after<before then
							if fresh then ns={hp=maxHp,at=now,first=now} else untrack(s,node) end
							track(s,node,ns)
							ns.hp=after
							ns.at=now+hold -- decay waits until the hold is over
							hit+=1
						end
					end
				end
			end
		end
		return hit
	end
	-- §46: a node's own progress for this player (suites, hp only).
	function Strike.progress(player,node)
		local s=Strike.state[player]
		local ns=s and s.nodes[node]
		return ns and ns.hp
	end
	function Strike.action(player,node)
		-- QC L7: no journal, no state (a strike racing the leave never recreates it).
		if not profiles[player] then return reply({ok=false,reason="sync"}) end
		-- §58 QC L2: no gathering from inside the Sky Colosseum.
		local okDuel,duel=pcall(function() return player:GetAttribute("DuelArena") end)
		if okDuel and type(duel)=="string" and duel~="" then return reply({ok=false,reason="busy",message="Not from inside the Colosseum."}) end
		local s=stateOf(player)
		local now=os.clock()
		s.tokens=math.min(BURST,s.tokens+(now-s.tokenAt)*RATE)
		s.tokenAt=now
		if s.tokens<1 then return nil end
		s.tokens-=1
		if s.busy and now<s.busy then return refuse(player,s,{ok=false,reason="busy"}) end
		local p=profiles[player]
		if not p or (not preview[player] and os.time()>=(leaseEnd[player] or 0)) then return refuse(player,s,{ok=false,reason="sync",message="Waiting for journal sync."}) end
		local character=player.Character
		local humanoid=character and character:FindFirstChildOfClass("Humanoid")
		local root=character and character:FindFirstChild("HumanoidRootPart")
		if not humanoid or humanoid.Health<=0 or not root then return refuse(player,s,{ok=false,reason="dead",message="Return to your island first."}) end
		if not isNode(node) then return refuse(player,s,{ok=false,reason="node"}) end
		local item=node:GetAttribute("GatherNode")
		local r=ST.resource(item)
		if not r then return refuse(player,s,{ok=false,reason="node"}) end
		local owner=node:GetAttribute("OwnerUserId")
		if owner and owner~=player.UserId then return refuse(player,s,{ok=false,reason="owner",message="That node belongs to another island."}) end
		local region=node:GetAttribute("IsleRegion")
		if type(region)~="string" then region=nil end
		if region and not regionAllowed(p,region) then return refuse(player,s,{ok=false,reason="region",message=regionDenied(region)}) end
		if gap(root,node)>(if r.skill=="Fishing" then ST.FISH_REACH else ST.REACH) then
			return refuse(player,s,{ok=false,reason="range",message="Move closer to strike it."})
		end
		local regrowth=nodeRegrowth[node]
		local readyAt=regrowth and regrowth[player]
		if readyAt and now<readyAt then
			return refuse(player,s,{ok=false,reason="regrowing",regrow=readyAt-now,message="This node is regrowing ("..math.ceil(readyAt-now).."s)."})
		end
		-- Level and tool gates come first: no damage on a node you cannot harvest.
		local lvl=level(p.xp[r.skill])
		if lvl<r.level then
			return refuse(player,s,{ok=false,reason="level",message=r.name.." requires "..r.skill.." "..r.level.."."..(if item=="Aetherite" then " Train on Ore in Brassfall Cay." else "")})
		end
		local toolId,tool=Progression.bestTool(p,r.skill)
		local tier=tool and tool.toolTier or 0
		if tier<r.tool then
			return refuse(player,s,{ok=false,reason="tool",message=r.name.." requires a tier "..r.tool.." "..string.lower(Data.ToolKind[r.skill]).."."})
		end
		-- QC H1: one gathering clock. A cast and a strike share the schedule (a
		-- cast pushes s.next, a strike pushes s.castGap and drops any cast), and
		-- every accepted strike / cast also holds the action cooldown, so prompt
		-- actions never stack on a swing.
		local function occupy(untilAt) cooldown[player]=math.max(cooldown[player] or 0,untilAt) end
		if r.skill=="Fishing" then
			local F,c=ST.FISH,s.cast
			if c and c.node==node and now<=c.at+c.bite+F.window+F.late then
				s.cast=nil
				if now<c.at+c.bite-F.early then
					return refuse(player,s,{ok=false,reason="early",message="Too early: the fish slipped the hook."})
				end
				return Strike.finish(player,p,s,item,node,region,{ok=true,broken=true,reeled=true},now-c.at)
			end
			local ready=math.max(s.castGap,s.next-ST.TOLERANCE)
			if now<ready then return refuse(player,s,{ok=false,reason="cadence",wait=ready-now}) end
			s.casts+=1
			local bite=ST.biteDelay(player.UserId,s.casts)
			local cast={node=node,at=now,bite=bite}
			s.cast=cast
			s.castGap=now+F.gap
			s.next=math.max(s.next,s.castGap)
			occupy(s.castGap)
			Held.gather(player,p,r.skill)
			task.delay(bite,function()
				if s.cast~=cast or Strike.state[player]~=s or not node.Parent then return end
				pcall(function() biteRemote:FireClient(player,"bite",node,F.window) end)
			end)
			return reply({ok=true,cast=true,window=F.window})
		end
		-- Cadence: one strike a swing; the schedule never runs ahead of real time
		-- (QC L2: at most TOLERANCE behind it), so an auto-clicker gains nothing
		-- beyond TOLERANCE of jitter.
		if now<s.next-ST.TOLERANCE then return refuse(player,s,{ok=false,reason="cadence",wait=s.next-now}) end
		s.next=math.max(now-ST.TOLERANCE,s.next)+(ST.SWING[r.skill] or 0.7)
		s.cast=nil
		s.castGap=math.max(s.castGap,s.next)
		occupy(s.next-ST.TOLERANCE)
		Held.gather(player,p,r.skill) -- the node's tool is in hand (auto switch, returns when idle)
		local maxHp=ST.maxHp(r)
		local ns=s.nodes[node]
		if ns then
			ns.hp=ST.decayed(ns.hp,maxHp,now-ns.at)
			if ns.hp>=maxHp then untrack(s,node); ns=nil end
		end
		if not ns then
			-- A special node refuses before any damage (e.g. another crew's store).
			local kind=special(node)
			if kind then
				local fine,why=kind.check(player,p,node)
				if not fine then return refuse(player,s,{ok=false,reason="harvest",message=why}) end
			end
			ns={hp=maxHp,at=now,first=now} -- first: the break's start (QC M5 regrowth)
			track(s,node,ns)
		end
		local dmg=ST.damage(r,tier,Strike.speed(p,s,r,toolId,tool),lvl)
		ns.at=now
		if ns.hp-dmg>0 then
			ns.hp-=dmg
			return reply({ok=true,hp=ns.hp,max=maxHp,dmg=dmg})
		end
		-- QC L3: the breaking blow lands only if the harvest will be accepted.
		local accepted,why=Strike.accepts(player,p,item,node)
		if not accepted then
			ns.hp=1
			return refuse(player,s,{ok=false,reason="harvest",hp=1,max=maxHp,dmg=dmg,message=why})
		end
		ns.hp=0
		untrack(s,node)
		return Strike.finish(player,p,s,item,node,region,{ok=true,broken=true,hp=0,max=maxHp,dmg=dmg},now-ns.first,ns)
	end
end
-- <<< END Gathering Feel <<<
------------------------------------------------------------------------------
-- >>> Gathering Hearts (§46): Heart of the Deep, Rootheart, Loamheart >>>
-- Rules: Data.Hearts (shared/GameData.lua). Profile p.hearts (Hearts.migrate,
-- Data.Hearts.sanitize). Hooks into §42 (Strike.speed, Strike.harvest):
--   Hearts.speed(p, skill)            strike speed (perks + Deepcall Surge)
--   Hearts.fortune(p, skill, stats)   adds the tree fortune to the harvest's stat sheet, only
--                                     into the progression fortune budget's headroom (QC M3)
--   Hearts.regrowth(p, skill, r, base) the regrowth from resource.respawn with Mastery +
--                                     Steadfast + heart inside the shared passive cap (QC M2)
--   Hearts.gather(player, p, r)       tree XP + currency per break (after the XP grant)
-- Verbs (dispatched before the action cooldown, own 0.25 s throttle, alive +
-- lease checked by perform):
--   heartPerk "Tree:PerkId"   one level (tier, link and currency checked)
--   heartRespec "Tree"        refunds 75 % of the spent currency for coins
--   heartAbility "Tree"       the tree's ability (server cooldown, persisted)
-- Player attribute HeartAbility = "Tree:seq:duration:hits:radius" after each
-- activation (hearts.client.lua plays the gesture + VFX once per seq; QC L5
-- radius = the Rootquake reach for every viewer's ring).
------------------------------------------------------------------------------
do
	local HT=Data.Hearts
	local THROTTLE=0.25
	function Hearts.migrate(p) p.hearts=HT.sanitize(p.hearts,p.xp,os.time()) end
	local function hearts(p)
		if type(p.hearts)~="table" or p.hearts.v~=HT.VERSION then Hearts.migrate(p) end
		return p.hearts
	end
	function Hearts.speed(p,skill) return HT.speedFor(hearts(p),skill,os.time()) end
	-- The progression fortune already on the sheet for this skill: Skill
	-- Mastery's (nodes, capstone, mantle) and, for Mining, Forgeheart's (already
	-- trimmed to the budget by Logs.prime).
	function Hearts.fortuneUsed(p,skill)
		local stat=Data.FortuneStat[skill]
		local used=0
		if type(p.mastery)=="table" then used+=tonumber(Progression.masteryStats(p,os.time())[stat]) or 0 end
		local forge=type(p.perkStats)=="table" and p.perkStats.forgeheart
		if type(forge)=="table" then used+=tonumber(forge[stat]) or 0 end
		return used
	end
	function Hearts.fortune(p,skill,stats)
		local stat=Data.FortuneStat[skill]
		if not stat or type(stats)~="table" then return end
		local add=HT.fortuneFor(hearts(p),skill,os.time(),Hearts.fortuneUsed(p,skill))
		if add>0 then stats[stat]=(tonumber(stats[stat]) or 0)+add end
	end
	function Hearts.regrowth(p,skill,resource,base)
		local pct=HT.regrowthFor(hearts(p),skill)
		if pct<=0 then return base end
		local treeId=Data.Mastery.TreeOfSkill[skill]
		local mastery=treeId and type(p.mastery)=="table" and tonumber(Progression.masteryPerks(p,treeId,os.time()).respawnSkip) or 0
		local forge=if skill=="Mining" and type(p.commissions)=="table" then Data.CommissionsLogs.forgeSkip(p.commissions.forge) else 0
		local skip=HT.regrowthSkip(mastery,forge,pct,Data.Mastery.PASSIVE_CAPS.respawnSkip)
		return Progression.regrowthTime(tonumber(resource.respawn) or base,skip)
	end
	function Hearts.gather(player,p,r)
		local tree,ts=HT.treeState(hearts(p),r.skill)
		if not tree then return end
		local before=HT.tierFor(ts.xp)
		HT.earn(tree,ts,r,os.time())
		local after=HT.tierFor(ts.xp)
		if after>before then note(p,tree.name.." tier "..after.." reached: new perks open.") end
	end
	function Hearts.state(p) return HT.view(hearts(p),os.time()) end
	function Hearts.forget(player) Hearts.next[player],Hearts.seq[player]=nil,nil end
	local function treeOf(item)
		local tree=validId(item) and HT.Trees[item]
		return tree
	end
	function Hearts.action(player,p,verb,item)
		local now=os.clock()
		if now<(Hearts.next[player] or 0) then return "One moment…" end
		Hearts.next[player]=now+THROTTLE
		local h=hearts(p)
		if verb=="heartPerk" then
			local treeId,perkId
			if validId(item) then treeId,perkId=string.match(item,"^(%a+):(%w+)$") end
			local tree=treeOf(treeId)
			if not tree then return "Choose a heart perk." end
			local ts=h.trees[tree.id]
			local ok,result=HT.levelUp(tree,ts,perkId)
			if not ok then return result end
			local perk=tree.PerkById[perkId]
			p.started=true
			local lvl=ts.perks[perkId]
			return perk.name.." "..(if perk.max>1 then lvl.." / "..perk.max else "unlocked").."   ·   -"..result.." "..tree.currency.."   ·   "..ts.dust.." left"
		elseif verb=="heartRespec" then
			local tree=treeOf(item)
			if not tree then return "Choose a heart to reset." end
			local ok,refund,fee=HT.respecProfile(p,tree.id,os.time()) -- the fee leaves p.coins inside Data.Hearts (like Progression.masteryRespec)
			if not ok then return refund end
			p.bankRevision=(p.bankRevision or 0)+1
			return tree.name.." reset for "..fee.." coins   ·   +"..refund.." "..tree.currency.." refunded ("..math.floor(HT.RESPEC.refund*100).."%)"
		elseif verb=="heartAbility" then
			local tree=treeOf(item)
			if not tree then return "Choose a heart ability." end
			local ts=h.trees[tree.id]
			local stamp=os.time()
			local a=HT.abilityStats(tree,ts)
			if not a.unlocked then return "Unlock "..tree.ability.name.." in the "..tree.name.." first." end
			if stamp<ts.readyAt then return tree.ability.name.." recharges in "..(ts.readyAt-stamp).."s." end
			local hits=0
			if a.kind=="quake" then
				-- Nothing in reach: refused before the cooldown is spent.
				hits=Strike.quake(player,p,a.radius,a.amount,a.maxNodes,a.hold)
				if hits<=0 then return "No trees you can fell within "..a.radius.." studs." end
			end
			local ok=HT.activate(tree,ts,stamp)
			if not ok then return "That ability is not ready." end
			Hearts.seq[player]=(Hearts.seq[player] or 0)+1
			player:SetAttribute("HeartAbility",tree.id..":"..Hearts.seq[player]..":"..a.duration..":"..hits..":"..(if a.kind=="quake" then a.radius else 0))
			p.started=true
			if a.kind=="quake" then
				return a.name.."! "..hits.." tree"..(if hits==1 then "" else "s").." split for "..a.amount.."% of their health. Recharges in "..a.cooldown.."s."
			end
			return a.name.."! "..HT.abilityText(tree,ts).." Recharges in "..a.cooldown.."s."
		end
		return "Unknown action."
	end
end
-- <<< END Gathering Hearts <<<
------------------------------------------------------------------------------
-- >>> Tutorial (§43) >>>
-- Tutorial team; docs/DEPTH-CONTRACT.md §43. Rules in the "Tutorial" section of
-- shared/GameData.lua (Data.Tutorial). Coach cards over the Wayfarer's Path
-- (§31) and the first starter quests (§33 quest helper), drawn by
-- tutorial.client.lua.
-- * p.tutorial = {v, seen = {[card] = true}, tips = {[tip] = true}, card,
--   skipped, off, vet, done} (sanitised on load). The current card is derived
--   from real progress every snapshot (TU.current: Path step flags, contracts
--   claimed, quests done) and saved as `card`, so a rejoin resumes it.
-- * Verb `tutorial "<arg>"` (TU.parse whitelist): next:<card> finishes only the
--   intro / finale cards (ack) and only the current one; dismiss:<card> marks
--   the current card read (collapsed); skip; replay (clears seen / tips / skip);
--   tip:<id> records a first-encounter tip once; tips:on / tips:off. It never
--   grants anything, never sets p.started, dispatches right after the lease
--   check (no living character needed; before the 0.24 s action cooldown, the
--   0.08 s read throttle bounds it) so dismissing a card never delays a swing,
--   and replies compactly: {tutorial = state, message} (QC L3 / L4). skip
--   also turns tips off.
-- * Veterans: a first load whose Path is complete (skipped or walked), total
--   level >= 60 or >= 2 contracts never sees the tutorial or its tips (vet)
--   unless they choose Replay in Settings (QC M3).
------------------------------------------------------------------------------
do
	local TU=Data.Tutorial
	local HP=Data.Systems.Helper
	local whole=TU.whole
	local function tut(p)
		local t=p.tutorial
		if type(t)~="table" or t.v~=TU.VERSION or type(t.seen)~="table" or type(t.tips)~="table" then
			t=TU.sanitize(t)
			p.tutorial=t
		end
		return t
	end
	function Tutorial.migrate(p)
		local first=type(p.tutorial)~="table"
		local t=TU.sanitize(p.tutorial)
		p.tutorial=t
		-- A veteran's first load completes the Path unpaid (§31): no tutorial, no tips.
		-- §43 QC M3: so does any journal that already finished the Path (live or
		-- skipped), has total level >= G.VETERAN_TOTAL_LEVEL or >= G.VETERAN_CONTRACTS
		-- contracts; one already past the starter quests is simply done.
		if first then
			local g=type(p.guide)=="table" and p.guide or {}
			local total=0
			for _,skill in ipairs(Data.SkillOrder) do total+=level(type(p.xp)=="table" and p.xp[skill] or 0) end
			local GD=Data.Features.Guide
			if TU.current(p,{seen={welcome=true},tips={}})=="complete" then t.done=true
			elseif g.skipped==true or g.complete==true or total>=GD.VETERAN_TOTAL_LEVEL or whole(p.questCompleted)>=GD.VETERAN_CONTRACTS then t.vet=true; t.off=true end
		end
		t.card=TU.current(p,t)
	end
	-- The §33 helper guide for a starter quest card ("contract" or a quest id).
	local function guideFor(p,quest)
		if quest=="contract" then return HP.contractGuide(questState(p)) end
		local q=Data.QuestById[quest]
		if not q then return nil end
		local accepted=type(p.regionQuests)=="table" and type(p.regionQuests.accepted)=="table" and p.regionQuests.accepted[q.id]==true
		local done=type(p.questsDone)=="table" and p.questsDone[q.id]==true
		return HP.questGuide(q,{done=done,requires=Journal.progress(p,q.requires),objectives=Journal.progress(p,q.objectives)},
			{accepted=accepted,access=Systems.accessOf and Systems.accessOf(p) or nil})
	end
	Tutorial.guideFor=guideFor
	-- Every snapshot (after §31 has marked this snapshot's Path steps).
	function Tutorial.refresh(player,p)
		local t=tut(p)
		t.card=TU.current(p,t)
	end
	function Tutorial.state(player,p)
		local t=tut(p)
		local id=t.card
		local tips={}
		for _,tip in ipairs(TU.Tips) do if t.tips[tip.id] then table.insert(tips,tip.id) end end
		local out={card=id,read=id~=nil and t.seen[id]==true or nil,skipped=t.skipped,off=t.off,vet=t.vet,done=t.done,tips=tips}
		if id then
			local card=TU.CardById[id]
			out.dots=TU.dots(id)
			if card.quest then
				local g=guideFor(p,card.quest)
				if g then
					local s=g.steps[g.current] or {}
					out.next={text=HP.objective(g),specs=s.specs,blocked=s.blocked,status=g.status,step=g.current,total=g.total,pin=g.id,
						pinned=p.helperPin==(if card.quest=="contract" then "contract" else g.id)}
				end
			elseif card.step then
				out.next={specs=TU.specsFor(id)}
			end
			if id=="complete" then
				local g=type(p.guide)=="table" and p.guide or {}
				out.owed=whole(g.owed)
				-- §43 QC L1: Path coins earned = paid to date + still owed (nil before tracking: "up to 770").
				out.rewards=TU.rewardSummary(if g.paid~=nil then whole(g.paid)+whole(g.owed) else nil)
			end
		end
		return out
	end
	function Tutorial.action(player,p,verb,item)
		local t=tut(p)
		local kind,arg=TU.parse(item)
		if not kind then return "That tutorial request isn't valid." end
		if kind=="skip" then
			if t.skipped then return "" end
			t.skipped=true
			t.off=true -- §43 QC L7: skipping the tutorial turns its tips off too
			t.card=nil
			return "Tutorial skipped (tips off too). Replay it any time from Menu › Settings."
		elseif kind=="replay" then
			t.seen,t.tips,t.skipped,t.vet,t.done,t.off={},{},nil,nil,nil,nil
			t.card=TU.current(p,t)
			return "Tutorial restarted. Its cards follow your real progress."
		elseif kind=="tips" then
			t.off=(not arg) or nil
			return if arg then "Tutorial tips on." else "Tutorial tips off."
		elseif kind=="tip" then
			if not t.off then t.tips[arg]=true end
			return ""
		end
		-- next / dismiss: only the current card (a stale tap after progress is ignored).
		local current=TU.current(p,t)
		if arg~=current then return "" end
		if kind=="next" then
			-- Step cards advance only with real progress; only intro / finale cards finish on a tap.
			if not TU.CardById[arg].ack then return "" end
			t.seen[arg]=true
			if arg=="complete" then t.done=true end
		else
			t.seen[arg]=true
		end
		t.card=TU.current(p,t)
		return ""
	end
end
-- <<< END Tutorial <<<

-- >>> Combat Feats (§45) >>>
-- Feats team; docs/DEPTH-CONTRACT.md §45. Rules in the "Combat Feats" section
-- of shared/GameData.lua (Data.Feats, alias FT).
-- * p.feats = {v, done = {[taskId] = os.time()}, kc = {[counterKey] = n},
--   claimed = {[tierId] = true}, tele = {day, used}, seen = {"source:id"...},
--   retro} (FT.migrate sanitises; a journal without one is seeded once from
--   its lair / raid / Observatory / world boss kill records, silently).
-- * Feats.record(player, p, event) is called ONLY from this server's own
--   validated reward paths, after they paid: bridge "lair" kill, bridge "raid"
--   complete, bridge "worldBoss", bridge "slayerBoss" win and the Observatory
--   grant. Times are server clocks (combat / raids / expedition); perfection
--   and restriction read combat's per-UserId fight record. Each event id
--   (fight, run, run id, boss:fight) credits once (FT.SEEN_MAX ring) on top of
--   the reward paths' own once-only rules, so a resend or rejoin never
--   double-credits.
-- * Verbs: featClaim "<tier>" (the tier's hilt, once; value 1, no coins);
--   featTeleport "<dest>" (daily charges from the reached tier; region gate,
--   IsleTravelGate, not in a lair / raid / minigame / dungeon run, 30 s
--   cooldown; sets FastTravelAt).
-- * Perks (Feats.perks): Magic Find on boss loot rolls only (lair kill, world
--   boss, slayer boss) and Slayer boss XP; never perkStats, coins, Health or
--   Defense. Snapshot key `feats`.
do
	local FT=Data.Feats
	-- QC L5: the done / kc maps go out only when this revision has not been sent
	-- to the player yet (verb featsSync forces a resend on a client cache miss).
	-- The revision lives on the state (session counter; FT.migrate drops it at load).
	Feats.sent={}
	function Feats.bump(p) if type(p.feats)=="table" then p.feats.rev=(tonumber(p.feats.rev) or 0)+1 end end
	function Feats.migrate(p)
		local s,retro=FT.migrate(p.feats,p,os.time())
		p.feats=s
		Feats.bump(p)
		if #retro>0 then note(p,"Combat Feats: "..#retro.." task"..(if #retro==1 then "" else "s").." credited from your existing kill counts.") end
	end
	function Feats.of(p)
		local s=p.feats
		if type(s)~="table" or s.v~=FT.VERSION or type(s.done)~="table" or type(s.kc)~="table" or type(s.claimed)~="table" or type(s.seen)~="table" then Feats.migrate(p) end
		return p.feats
	end
	function Feats.perks(p) local s=Feats.of(p) return FT.perks(FT.points(s),s) end -- §60 QC M4: the reached high-water tier
	function Feats.bossMagicFind(p) return Feats.perks(p).bossMagicFind end
	function Feats.armorCount(p)
		local n=0
		for _,slot in ipairs({"helmet","chest","legs","boots"}) do
			local id=type(p.equipment)=="table" and p.equipment[slot]
			if type(id)=="string" and Data.Items[id] then n+=1 end
		end
		return n
	end
	-- One validated server event (see the header); announces each new task and tier.
	-- QC M1: event ids are scoped by this server's JobId (fight counters restart per server).
	function Feats.jobId()
		local ok,id=pcall(function() return game.JobId end)
		return if ok and type(id)=="string" then id:sub(1,12) else ""
	end
	function Feats.record(player,p,event)
		local s=Feats.of(p)
		if type(event)=="table" and event.id~=nil then event.id=Feats.jobId()..":"..tostring(event.id) end
		local okRecord,res=pcall(FT.record,s,event,os.time()) -- QC L1: a feat bug never breaks a payout
		if not okRecord or type(res)~="table" then warn("[Feats] record failed: "..tostring(res)) return {done={},tiers={}} end
		if #res.done>0 or res.refused==nil then Feats.bump(p) end
		if Features.announce then
			for _,id in ipairs(res.done) do Features.announce(p,{kind="feat",task=id}) end
			for _,tier in ipairs(res.tiers) do Features.announce(p,{kind="featTier",tier=tier}) end
		end
		for _,id in ipairs(res.done) do
			local t=FT.TaskById[id]
			note(p,"Combat Feat: "..t.name.." ("..FT.TierById[t.tier].name..", +"..FT.TierById[t.tier].points..")")
		end
		return res
	end
	local function busy(player)
		for _,key in ipairs({"MinigameGame","LairBoss","RaidRun","RaidLobby",Data.Story.FIGHT_FLAG}) do -- §53 QC M1: story encounters too
			local v=player:GetAttribute(key)
			if type(v)=="string" and v~="" then return true end
		end
		return player:GetAttribute("DungeonInRun")==true
	end
	function Feats.action(player,p,verb,item)
		local s=Feats.of(p)
		local points=FT.points(s)
		if verb=="featsSync" then Feats.sent[player]=nil; return "" end
		if verb=="featClaim" then
			local tier=type(item)=="string" and FT.TierById[item]
			if not tier then return "Choose a Combat Feats tier." end
			if FT.reachedTier(s,points)<tier.index then return "The "..tier.name.." tier needs "..FT.Thresholds[tier.index].." feat points (you have "..points..")." end
			if s.claimed[tier.id] then return "You already claimed the "..tier.name.." tier reward." end
			local hilt=FT.Rewards[tier.id].hilt
			s.claimed[tier.id]=true
			Feats.bump(p)
			p.items[hilt]=(p.items[hilt] or 0)+1 -- a trophy, not a collection drop
			p.started=true
			return tier.name.." tier claimed • "..Data.Items[hilt].name.."."
		elseif verb=="featTeleport" then
			local dest=type(item)=="string" and FT.TeleportById[item]
			if not dest then return "Choose a feat teleport." end
			local now=os.time()
			local tele=FT.teleportState(s,points,now)
			if tele.max<=0 then return "Feat teleports unlock at the Medium tier of Combat Feats." end
			if tele.left<=0 then return "No feat teleports left today (refills in "..FT.formatWait(tele.resetIn)..")." end
			if dest.region and not regionAllowed(p,dest.region) then return regionDenied(dest.region) end
			if busy(player) then return "Finish your lair, raid, minigame or dungeon run first." end
			local clock=os.clock()
			local ready=Feats.tpAt[player.UserId]
			if ready and clock<ready then return "The feat teleport is still settling ("..math.ceil(ready-clock).."s)." end
			local gate=ServerStorage:FindFirstChild("IsleTravelGate")
			if not gate then return "The feat teleport will not open right now." end
			local okGate,verdict=pcall(gate.Invoke,gate,player)
			if not okGate or verdict~=true then return if okGate and type(verdict)=="string" then verdict else "The feat teleport will not open right now." end
			local a=Trails.anchor(dest.anchor)
			local character=player.Character
			local root=character and character:FindFirstChild("HumanoidRootPart")
			if not a or not root then return "The feat teleport will not open right now." end
			s.tele={day=tele.day,used=tele.used+1}
			Feats.tpAt[player.UserId]=clock+FT.TELEPORT_COOLDOWN
			player:SetAttribute("FastTravelAt",os.clock()) -- known fast travel (Aether Mote pickup checks)
			character:PivotTo(CFrame.new(a.CFrame.Position+Vector3.new(0,4,0)))
			root.AssemblyLinearVelocity=Vector3.zero
			return "Feat teleport • "..dest.name.." ("..(tele.left-1).." left today)."
		end
		return "Unknown action."
	end
	function Feats.state(player,p)
		local s=Feats.of(p)
		local points=FT.points(s)
		local tele=FT.teleportState(s,points,os.time())
		local ready=Feats.tpAt[player.UserId]
		if not s.rev then Feats.bump(p) end
		local rev=s.rev
		local out={rev=rev,points=points,total=FT.TOTAL_POINTS,tier=FT.reachedTier(s,points),claimed=s.claimed,claimable=FT.claimable(s,points),
			perks=FT.perks(points,s),teleports={left=tele.left,max=tele.max,resetIn=tele.resetIn,readyIn=if ready then math.max(0,math.ceil(ready-os.clock())) else 0}}
		if Feats.sent[player]==rev then out.compact=true return out end
		Feats.sent[player]=rev
		out.done,out.kc=s.done,s.kc
		return out
	end
	-- Leaving prunes expired teleport cooldowns (an unexpired one stays, so a quick rejoin cannot skip it).
	Players.PlayerRemoving:Connect(function(player)
		Feats.sent[player]=nil
		local clock=os.clock()
		for id,ready in pairs(Feats.tpAt) do if ready<=clock then Feats.tpAt[id]=nil end end
	end)
end
-- <<< END Combat Feats <<<

local function perform(player,verb,item,prompt)
	local p=profiles[player]
	if not p or (not preview[player] and os.time()>=(leaseEnd[player] or 0)) then return "Waiting for journal sync." end
	-- §43 QC L3: coach card taps need no living character (a tap while respawning still lands).
	if Tutorial.verbs[verb] and not prompt then return Tutorial.action(player,p,verb,item) end
	-- §58: inside the Sky Colosseum only duel verbs (and the duel's allowed supplies) pass.
	if Duel.locked then local why=Duel.locked(player,p,verb,item,prompt) if why then return why end end
	local character=player.Character
	local humanoid=character and character:FindFirstChildOfClass("Humanoid")
	if not humanoid or humanoid.Health<=0 then return "Return to your island first." end
	if Held.verbs[verb] and not prompt then return Held.action(player,p,verb,item) end -- Held items: own bucket, no cooldown
	if Hearts.verbs[verb] and not prompt then return Hearts.action(player,p,verb,item) end -- §46: own 0.25 s throttle (an ability mid-swing is never "One moment…")
	-- §29: satchelMove / satchelSort only reorder the display list, so the 0.08 s
	-- read throttle bounds them, not the 0.24 s action cooldown (a drag queued
	-- behind a sell must not be refused, nor push the next action back).
	-- §33 QC M3: priceCheck is a read with its own budget, so it skips the cooldown too.
	if prompt or (verb~="satchelMove" and verb~="satchelSort" and verb~="priceCheck") then -- (§43 tutorial taps dispatch above, before it)
		if os.clock()<(cooldown[player] or 0) then return "One moment…" end
		cooldown[player]=os.clock()+(if prompt then 0.65 else 0.24)
	end
	local region=prompt and prompt:GetAttribute("IsleRegion")
	if region and not regionAllowed(p,region) then return regionDenied(region) end
	if Duel.verbs[verb] and not prompt then
		return Duel.action(player,p,verb,item) -- §58: Sky Colosseum challenges, rules screen, forfeit, spectating, ladder
	elseif Trade.verbs[verb] and not prompt then
		return Trade.action(player,p,verb,item) -- §57: direct player trade (request, window, two-step accept, two-phase commit, log)
	elseif Features.verbs[verb] then
		return Features.action(player,p,verb,item,prompt) -- §31: Wayfarer's Path talk, Resonance
	elseif Council.verbs[verb] then
		return Council.action(player,p,verb,item,prompt) -- §36: Isle Council ballot, view, clerk
	elseif QoL.verbs[verb] then
		return QoL.action(player,p,verb,item,prompt) -- §41: Lumen Lectern, Wardrobe, Vault Charters, Roost tethers
	elseif Surges.verbs[verb] then
		return Surges.action(player,p,verb,item,prompt) -- §63: Event Exchange, surge titles, the schedule
	elseif Contests.verbs[verb] then
		return Contests.action(player,p,verb,item,prompt) -- §39: contest entry, Medal Exchange, titles, trophy bait / ledger
	elseif Systems.verbs[verb] then
		return Systems.action(player,p,verb,item) -- §33: quest helper pin, goal board, price check
	elseif Regions.verbs[verb] then
		return Regions.action(player,p,verb,item,prompt) -- World Art & Regions: regional quests, shops, warps
	elseif Skills.verbs[verb] then
		return Skills.action(player,p,verb,item,prompt,humanoid) -- Agility & Hunter
	elseif Prayer.claims(verb,item) then
		return Prayer.action(player,p,verb,item,prompt,humanoid) -- Prayer & Thieving
	elseif SlayerTasks.verbs[verb] then
		return SlayerTasks.action(player,p,verb,item) -- Slayer tasks
	elseif Minigames.verbs[verb] then
		return Minigames.action(player,p,verb,item) -- Minigames: Commendation shop, cache rolls, titles
	elseif Logs.verbs[verb] then
		return Logs.action(player,p,verb,item,prompt) -- Commissions & Logs
	elseif Explore.verbs[verb] then
		return Explore.action(player,p,verb,item,prompt) -- Exploration & Factions: motes, shrines, Wayglass, factions
	elseif Crafting.verbs[verb] then
		return Crafting.action(player,p,verb,item,prompt) -- Crafting: stations, batches
	elseif Beaconry.verbs[verb] then
		return Beaconry.action(player,p,verb,item,prompt) -- Beaconry (§37): kindle, campfire cooking, beacons, weekly claim
	elseif Runebinding.verbs[verb] then
		return Runebinding.action(player,p,verb,item,prompt) -- Runebinding (§49): altars, waygates, pouches, combinations, the Glyph Rift
	elseif Crypts.verbs[verb] then
		return Crypts.action(player,p,verb,item,prompt) -- The Hollow Crypts (§60): travel, dig, doors / puzzles, the chest, leave, repairs
	elseif Story.verbs[verb] then
		return Story.action(player,p,verb,item,prompt) -- The Sundered Sky (§53): story talks, set pieces, puzzles, encounters, lamps, the Loomheart
	elseif Skysailing.verbs[verb] then
		return Skysailing.action(player,p,verb,item,prompt) -- Skysailing (§51): shipwright, launch / dock, crew, trim, cannons, salvage, reef fishing, contracts
	elseif Mastery.verbs[verb] then
		return Mastery.action(player,p,verb,item) -- Skill Mastery
	elseif Garden.verbs[verb] then
		return Garden.action(player,p,verb,item,prompt) -- Verdant Garden
	elseif Workers.verbs[verb] then
		return Workers.action(player,p,verb,item) -- Workers depth
	elseif Pets.verbs[verb] then
		return Pets.action(player,p,verb,item) -- Pets depth
	elseif Classes.verbs[verb] then
		return Classes.action(player,p,verb,item) -- Dungeon classes
	elseif Delve.verbs[verb] then
		return Delve.action(player,p,verb,item) -- Dungeon endgame
	elseif Trails.verbs[verb] then
		return Trails.action(player,p,verb,item) -- Treasure Trails
	elseif Lairs.verbs[verb] then
		return Lairs.action(player,p,verb,item,prompt) -- Lairs: altars and the arena exit
	elseif Raids.verbs[verb] then
		return Raids.action(player,p,verb,item,prompt) -- Raids (§38): portal party board, vault rooms, supplies, titles
	elseif Feats.verbs[verb] and not prompt then
		return Feats.action(player,p,verb,item) -- Combat Feats (§45): tier reward claims, feat teleports
	elseif Endgame.verbs[verb] and prompt then
		return Endgame.action(player,p,verb,item) -- Endgame: Sovereign Altar
	elseif Econ.verbs and Econ.verbs[verb] then
		return Econ.action(player,verb,item or "")
	elseif verb=="market" or verb=="list" or verb=="buy" or verb=="proceeds" or verb=="cancel" then
		return exchangeAction(player,verb,item or "Ore")
	elseif verb=="station" and prompt then
		local stations={Forge="Forge open • smelt ingots and forge gear.",Hearth="Hearth lit • cook meals and feasts.",
			Cauldron="Cauldron bubbling • brew potions.",Workbench="Workbench ready • craft accessories.",Slayer="The Slayer master awaits your contract."}
		return stations[item] or "Station ready."
	elseif verb=="gather" and prompt then
		-- §42: gathering nodes are struck with the held tool (`strike`); a lingering
		-- hold prompt (none exist) never harvests.
		return "Gathering nodes are struck now: left-click the node to swing your tool."
	elseif verb=="explore" and prompt and item=="Skyreach" and region=="Skyreach" then
		if p.skyreachVisited then return "Skyreach is already charted. Gather rich Aetherite or continue your guild contracts." end
		p.skyreachVisited=true
		p.started=true
		return "Skyreach charted. Claim your survey reward in the journal."
	elseif verb=="slayerStart" then
		if p.huntActive then return "Finish your current Warden hunt first." end
		p.huntActive=true
		p.huntProgress=0
		p.started=true
		return "Warden hunt accepted. Defeat "..slayerState(p).target.." Wardens, then claim your reward."
	elseif verb=="slayerClaim" then
		local hunt=slayerState(p)
		if not hunt.ready then return "Complete your active Warden hunt first." end
		p.huntActive=false
		p.huntProgress=0
		p.huntsCompleted=(p.huntsCompleted or 0)+1
		p.coins+=hunt.coins
		grantXp(p,"Combat",hunt.xp)
		return "Hunt complete • +"..hunt.coins.." coins and +"..hunt.xp.." Combat XP."
	elseif verb=="quest" and item~=nil then
		return Journal.claimQuest(p,item)
	elseif verb=="diary" then
		return Journal.claimDiary(p,item)
	elseif verb=="build" then
		return Journal.build(player,p,item)
	elseif verb=="remove" then
		return Journal.remove(player,p,item)
	elseif verb=="portal" then
		return Journal.attune(player,p,item)
	elseif verb=="place" then
		return Journal.isle.place(player,p,item)
	elseif verb=="pickup" then
		return Journal.isle.pickup(player,p,item)
	elseif verb=="homeExpand" then
		return Journal.isle.expand(player,p)
	elseif verb=="quest" then
		local state=questState(p)
		if not state.ready then return "Complete the current guild contract first." end
		local quest=quests[state.stage]
		p.questCompleted=state.stage
		p.started=true
		p.coins+=quest.coins or 0
		grantXp(p,"Smithing",quest.xp or 0)
		if quest.tonics then collect(p,"Tonic",quest.tonics) end
		return "Contract complete • "..quest.title
	elseif verb=="decorate" and decorations[item] then
		if p.decorations[item] then return "Already built on your island." end
		if not spend(p,decorations[item]) then return "Gather the supplies shown on your island sign." end
		p.decorations[item]=true
		p.started=true
		player:SetAttribute("Home"..item,true)
		return item.." added to your home."
	elseif verb=="feed" then
		if (p.companionBond or 0)>=5 then return "Your Tidewing companion is fully bonded." end
		if not spend(p,{Fish=2}) then return "Feed your Tidewing 2 Fish to build its bond." end
		p.companionBond=(p.companionBond or 0)+1
		grantXp(p,"Taming",20)
		p.started=true
		return "Tidewing bond "..p.companionBond.."/5 • +20 Taming XP and +2 maximum health."
	elseif verb=="enchant" then
		if (p.items.Blade or 0)<1 and (p.items.Stormblade or 0)<1 then return "Craft a Blade before enchanting." end
		if (p.enchantRank or 0)>=3 then return "Your weapon enchantment is at maximum rank." end
		if not spend(p,{Shard=2,Herb=4}) then return "Each enchantment needs 2 Shard and 4 Herb." end
		p.enchantRank=(p.enchantRank or 0)+1
		grantXp(p,"Enchanting",30)
		return "Weapon enchantment rank "..p.enchantRank.." • +30 Enchanting XP."
	elseif verb=="craft" and recipes[item] then
		local skill=if consumables[item] then "Alchemy" else "Smithing"
		if level(p.xp[skill])<(recipeLevels[item] or 1) then return item.." requires "..skill.." "..recipeLevels[item]..". Refine Alloy Ingots to train Smithing." end
		for material,required in pairs(recipeGates[item]) do
			if (p.collection[material] or 0)<required then return "Recipe unlocks at "..required.." lifetime "..material.."." end
		end
		if not repeatableRecipes[item] and ((p.items[item] or 0)>0 or (item=="Pickaxe" and (p.items.ReinforcedPickaxe or 0)>0)) then return "Already equipped." end
		if not spend(p,recipes[item]) then return "Gather the ingredients in your recipe journal." end
		collect(p,item,1)
		Journal.count(p,"crafts",item,1)
		local experience=if item=="AlloyIngot" then 16 else 24
		grantXp(p,skill,experience)
		p.started=true
		return item.." crafted   ·   +"..experience.." "..skill.." XP"
	elseif verb=="craft" and validId(item) and Data.Recipes[item] then
		local recipe=Data.Recipes[item]
		local ok,why=Progression.canCraft(p,item)
		if not ok then return why end
		if not spend(p,recipe.costs) then return "Gather the ingredients in your recipe journal." end
		collect(p,recipe.output,recipe.amount)
		Journal.count(p,"crafts",recipe.output,recipe.amount)
		grantXp(p,recipe.skill,recipe.xp)
		p.started=true
		-- Pets depth: an extra-craft ability may add one more batch of a stackable
		-- output (no extra XP; gear and other one-of-a-kind outputs never roll).
		local bonus=if Pets.craftExtra(p,recipe) then recipe.amount else 0
		if bonus>0 then collect(p,recipe.output,bonus) end
		return Data.Items[recipe.output].name.." crafted"..(if bonus>0 then " (+"..bonus.." from your pet)" else "").."   ·   +"..recipe.xp.." "..recipe.skill.." XP"
	elseif verb=="equip" then
		local def=validId(item) and Data.Items[item]
		if not def or not gearSlots[def.slot] then return "Choose a weapon or armor piece to equip. Tools are used automatically." end
		if (p.items[item] or 0)<1 then return "You do not own "..def.name.."." end
		local allowed,missing=Progression.meetsRequirements(p,def.requires)
		if not allowed then return def.name.." requires "..missing.."." end
		if p.equipment[def.slot]==item then return def.name.." is already equipped." end
		local spent=Crypts.equipBlock and Crypts.equipBlock(p,item) -- §60: a spent crypt piece waits for the Barrowsmith
		if spent then return spent end
		local locked=QoL.armourLock and QoL.armourLock(player,def.slot) -- §41 QC L1: armour waits out a fight
		if locked then return locked end
		if QoL.gearChanged and def.slot~="weapon" then QoL.gearChanged(p,def.slot) end -- §41 QC L7
		-- Held items: hotbar slot 1 follows the new weapon. p.held is the explicit choice
		-- even during an auto switch (Held.auto keeps the temporary id), so the return
		-- lands on the new weapon, never the old one.
		if def.slot=="weapon" and p.held~=nil and p.held==p.equipment.weapon then p.held=nil end
		p.equipment[def.slot]=item
		return "Equipped "..def.name.."."
	elseif verb=="unequip" then
		if type(item)~="string" or not gearSlots[item] then return "Choose weapon, helmet, chest, legs, boots or ammo." end
		local id=p.equipment[item]
		if not id then return "Nothing is equipped in that slot." end
		local locked=QoL.armourLock and QoL.armourLock(player,item) -- §41 QC L1
		if locked then return locked end
		if QoL.gearChanged then QoL.gearChanged(p,item) end -- §41 QC L7
		p.equipment[item]=nil
		return "Unequipped "..(Data.Items[id] and Data.Items[id].name or id).."."
	elseif verb=="autocast" then
		-- Combat styles: choose the spell ("cast" with no spell id) or clear it with "" / "none".
		if item==nil or item=="" or item=="none" then p.autocast=nil; return "Autocast cleared." end
		local spell=validId(item) and Data.Spells[item]
		if not spell or not spell.autocast then return "Choose a combat spell to autocast." end
		if level(p.xp.Magic)<spell.level then return spell.name.." requires Magic "..spell.level.."." end
		p.autocast=item
		return "Autocasting "..spell.name.."."
	elseif verb=="consume" then
		local def=validId(item) and Data.Items[item]
		if not def or def.kind~="consumable" then return "Choose food, a potion or a feast." end
		if consumables[item] then return provision(p,humanoid,item) end
		if (p.items[item] or 0)<1 then return "You have no "..def.name.."." end
		if def.buff then
			spend(p,{[item]=1})
			p.buffs[item]={expires=os.time()+def.buff.duration,stats=table.clone(def.buff.stats)}
			return def.name.." active for "..(def.buff.duration//60).." minutes."
		end
		if not def.heal then return "Nothing happens." end
		if humanoid.Health>=humanoid.MaxHealth then return "Already at full health." end
		if os.time()<(p.mealReadyAt or 0) then return "Wait "..(p.mealReadyAt-os.time()).." seconds before eating again." end
		spend(p,{[item]=1})
		if def.recovery then p.mealReadyAt=os.time()+def.recovery end
		humanoid.Health=math.min(humanoid.MaxHealth,humanoid.Health+def.heal)
		return def.name.." restored up to "..def.heal.." health."
	elseif verb=="accessory" then
		local def=validId(item) and Data.Items[item]
		if not def or def.kind~="accessory" then return "Choose an accessory." end
		local locked=QoL.armourLock and QoL.armourLock(player,"bag") -- §41 QC L1: the bag waits out a fight
		if locked then return locked end
		local index=table.find(p.accessoryBag,item)
		if index and QoL.gearChanged then QoL.gearChanged(p,"bag") end -- §41 QC L7
		if index then
			table.remove(p.accessoryBag,index)
			return def.name.." removed from your accessory bag."
		end
		if (p.items[item] or 0)<1 then return "You do not own "..def.name.."." end
		local slots=Progression.accessorySlots(p)
		if #p.accessoryBag>=slots then return "Accessory bag full ("..slots.." slots). Raise Combat to unlock more." end
		if QoL.gearChanged then QoL.gearChanged(p,"bag") end -- §41 QC L7
		table.insert(p.accessoryBag,item)
		return def.name.." added to your accessory bag."
	elseif verb=="petSummon" then
		local index=type(item)=="string" and #item<=3 and string.match(item,"^%d+$") and tonumber(item)
		if not index then return "Choose a pet to summon." end
		if index==0 then
			if not p.activePet then return "No pet is summoned." end
			Pets.gardenSync(p) -- Pets depth: growth so far used the dismissed pet
			p.activePet=nil
			return "Pet dismissed."
		end
		local pet=p.pets[index]
		local petDef=type(pet)=="table" and Data.PetById[pet.id]
		if not petDef then return "Choose a pet you have adopted." end
		if p.activePet==index then return "That pet is already summoned." end
		Pets.gardenSync(p) -- Pets depth: growth so far used the previous pet
		p.activePet=index
		return petDef.name.." summoned."
	elseif verb=="petAdopt" then
		local def=validId(item) and Data.Items[item]
		local petDef=def and def.kind=="pet" and Data.PetById[def.pet]
		if not petDef then return "Choose a pet item to adopt." end
		if (p.items[item] or 0)<1 then return "You do not own "..def.name.."." end
		if #p.pets>=MAX_PETS then return "Your pet menu is full." end
		spend(p,{[item]=1})
		table.insert(p.pets,{id=petDef.id,level=1,xp=0})
		grantXp(p,"Taming",25*Data.Rarity[petDef.rarity].rank)
		p.started=true
		return petDef.name.." adopted. Summon it from your pet menu."
	elseif verb=="enchantItem" then
		local target,enchantId
		if validId(item) then target,enchantId=string.match(item,"^(%w+):(%w+)$") end
		local def=target and Data.Items[target]
		local enchant=enchantId and Data.Enchants[enchantId]
		if not def or not enchant then return "Choose an item and an enchantment." end
		if (p.items[target] or 0)<1 then return "You do not own "..def.name.."." end
		if def.cryptWorn then return "Repair "..def.name.." first: its enchantments live on the pristine piece." end -- §60 QC M3
		if enchant.appliesTo~=def.kind then return enchant.name.." cannot be applied to "..def.name.."." end
		local current=p.enchants[target] and p.enchants[target][enchantId] or 0
		local nextLevel=current+1
		if nextLevel>enchant.maxLevel then return enchant.name.." is already at maximum level." end
		local need=Data.enchantSkillLevel(enchant,nextLevel)
		if level(p.xp.Enchanting)<need then return enchant.name.." "..nextLevel.." requires Enchanting "..need.."." end
		local cost=Data.enchantCost(nextLevel)
		local materials={}
		for material,n in pairs(cost) do if material~="coins" then materials[material]=n end end
		if p.coins<(cost.coins or 0) then return enchant.name.." "..nextLevel.." costs "..(cost.coins or 0).." coins." end
		if not spend(p,materials) then return enchant.name.." "..nextLevel.." needs "..(cost.ArcaneDust or 0).." Arcane Dust." end
		p.coins-=cost.coins or 0
		p.enchants[target]=p.enchants[target] or {}
		p.enchants[target][enchantId]=nextLevel
		local xp=Data.enchantXp(nextLevel)
		grantXp(p,"Enchanting",xp)
		p.started=true
		return def.name.." enchanted with "..enchant.name.." "..nextLevel.." • +"..xp.." Enchanting XP."
	elseif Gear.verbs[verb] then
		return Gear.verbs[verb](p,item) -- Gear depth: reforge, reforgeStone, star, tome
	elseif verb=="slayerBegin" then
		local lineId,raw
		if validId(item) then lineId,raw=string.match(item,"^(%a+):(%d)$") end
		local line=lineId and Data.Slayers[lineId]
		local tierIndex=raw and tonumber(raw)
		local tier=line and tierIndex and line.tiers[tierIndex]
		if not tier then return "Choose a slayer line and tier." end
		if p.slayerQuest then return "Finish or abandon your current slayer quest first." end
		local need=math.max(line.requires.Combat or 1,tier.combatLevel)
		if level(p.xp.Combat)<need then return line.name.." tier "..tierIndex.." requires Combat "..need.."." end
		if p.coins<tier.cost then return "Starting this quest costs "..tier.cost.." coins." end
		p.coins-=tier.cost
		p.slayerQuest={line=lineId,tier=tierIndex,progress=0,needed=tier.spawnXp,bossReady=false}
		p.started=true
		return "Slayer quest started: slay "..tier.spawnXp.." XP of "..line.line.." creatures to summon the "..line.name.."."
	elseif verb=="slayerAbandon" then
		if not p.slayerQuest then return "You have no slayer quest." end
		p.slayerQuest=nil
		return "Slayer quest abandoned. The fee is not refunded."
	elseif verb=="satchelMove" then
		return Satchel.move(p,item) -- §29: display order only
	elseif verb=="satchelSort" then
		return Satchel.sort(p,item)
	elseif verb=="drop" then
		-- §29: destroy a whole stack (the satchel asks twice first). Equipped,
		-- bagged, summoned-pet and quiver items must be taken off first.
		local def=validId(item) and Data.Items[item]
		if not def then return "Choose an item to drop." end
		local count=p.items[item] or 0
		if count<1 then return "You have no "..def.name.." to drop." end
		-- The bag check first: isEquipped also counts bagged accessories.
		if table.find(p.accessoryBag,item) then return "Take "..def.name.." out of your accessory bag first." end
		if isEquipped(p,item) then return "Unequip "..def.name.." before dropping it." end
		if def.untradeable then return def.name.." is bound to your journal: it cannot be dropped." end -- §49 QC M3
		-- The last copy of an upgraded item stays (Gear.upgraded); spares go.
		local keep=if Gear.upgraded(p,item) then 1 else 0
		if count<=keep then return def.name.." carries upgrades; it cannot be dropped (only spare copies can)." end
		p.items[item]=keep
		return "Dropped "..(count-keep).." "..def.name..(if keep>0 then " (kept your upgraded copy)." else ".")
	elseif verb=="sell" then
		-- Polish: an optional quantity "<id>:<n>" (Data.Features.splitSell) sells n of
		-- the stack (n <= held - the kept upgraded copy); without one the whole stack goes.
		local qty
		if type(item)=="string" and string.find(item,":",1,true) then
			local base,n=Data.Features.splitSell(item)
			if not base then return "Choose how many to sell (a whole number)." end
			item,qty=base,n
		end
		if item==nil or prices[item] then
			local total=0
			for raw,price in pairs(prices) do
				if not item or raw==item then
					local have=p.items[raw] or 0
					local keep=if Gear.upgraded(p,raw) then math.min(1,have) else 0
					local sold=have-keep
					if qty then
						if qty>sold then return "You can sell at most "..math.max(0,sold).." "..Data.Items[raw].name.."." end
						sold=qty
					end
					total+=sold*price; p.items[raw]=have-sold
				end
			end
			p.coins+=total
			if total>0 and Features.flag then Features.flag(p,"sell") end -- §31 Wayfarer's Path
			return "Merchant paid "..total.." coins."
		end
		local def=validId(item) and Data.Items[item]
		if not def then return "The merchant does not buy that." end
		local count=p.items[item] or 0
		if count<1 then return "You have no "..def.name.." to sell." end
		if def.untradeable then return def.name.." is bound to your journal: the merchant will not buy it." end -- §49 QC M3
		-- The bag check first: isEquipped also counts bagged accessories.
		if table.find(p.accessoryBag,item) then return "Take "..def.name.." out of your accessory bag first." end
		if isEquipped(p,item) then return "Unequip "..def.name.." before selling it." end
		-- The last copy of an upgraded item stays (Gear.upgraded); spares sell.
		local keep=if Gear.upgraded(p,item) then 1 else 0
		if count<=keep then return def.name.." carries upgrades; the merchant only buys spare copies." end
		local sold=count-keep
		if qty then
			if qty>sold then return "You can sell at most "..sold.." "..def.name..(if keep>0 then " (your upgraded copy stays)." else ".") end
			sold=qty
		end
		local total=sold*(def.value or 1)
		p.items[item]=count-sold
		p.coins+=total
		if Features.flag then Features.flag(p,"sell") end -- §31 Wayfarer's Path
		return "Merchant paid "..total.." coins for "..sold.." "..def.name..(if keep>0 and count-sold==keep then " (kept your upgraded copy)." else ".")
	elseif verb=="deposit" or verb=="bank" or verb=="withdraw" then
		local source=if verb=="withdraw" then "bank" else "coins"
		local destination=if source=="bank" then "coins" else "bank"
		local mode="all"
		if item~=nil then
			if #item>32 then return "Choose all, half, or a whole coin amount up to 1000000000." end
			local revision
			mode,revision=item:match("^([%a%d]+):(%d+)$")
			if not mode or #revision>16 or tonumber(revision)~=(p.bankRevision or 0) then return "Ledger changed. Refresh and choose the amount again." end
		end
		local amount
		if mode=="all" then amount=p[source]
		elseif mode=="half" then amount=math.floor(p[source]/2)
		elseif mode:match("^[1-9]%d*$") and #mode<=10 then amount=tonumber(mode)
		end
		if not amount or (mode~="all" and mode~="half" and amount>1000000000) then return "Choose all, half, or a whole coin amount up to 1000000000." end
		if amount<1 then return "No coins to transfer with that amount." end
		if amount>p[source] then return "Not enough coins in the "..(if source=="bank" then "vault." else "purse.") end
		p[source]-=amount
		p[destination]+=amount
		if source=="bank" and QoL.bankLowered then QoL.bankLowered(p) end -- §41 QC L5: interest on the lowest balance
		p.bankRevision=(p.bankRevision or 0)+1
		return (if source=="bank" then "Withdrew " else "Deposited ")..amount.." coins."
	elseif verb=="eventGift" or verb=="eventTrade" then
		-- Events hook: Starfall gift / Festival Vendor trade; rules and persisted claims in Data.eventAction.
		return Data.eventAction(p,verb,item,Data.eventState(workspace,os.time()),os.time(),collect,(player:GetAttribute("EventVendorUntil") or 0)>os.time())
	elseif verb=="eventVendor" and prompt then
		-- Events hook: the hub Festival Vendor opens trading for a few minutes and the Calendar page.
		player:SetAttribute("EventVendorUntil",os.time()+Data.EVENT_VENDOR_SECONDS)
		player:SetAttribute("IsleStation","Calendar"); player:SetAttribute("IsleStationVisit",(player:GetAttribute("IsleStationVisit") or 0)+1)
		return "The Festival Vendor spreads out this season's wares."
	elseif verb=="recall" then
		-- Townsfolk hook (npc.server.lua): recall charm to "Hub"/"Home". IsleRecall validates the
		-- target, enforces its cooldown and recent-damage gate, and picks the destination server-side.
		local recall=ServerStorage:FindFirstChild("IsleRecall")
		if not recall then return "The recall charm is still being charted. Use a beacon for now." end
		local ok,message=pcall(recall.Invoke,recall,player,item)
		return if ok and type(message)=="string" then message else "The recall charm flickers. Try again shortly."
	elseif verb=="ironman" then
		if p.started then return "Choose Ironman before starting progression, construction, hunts or trading." end
		if Features.inCrew and Features.inCrew(player) then return "Ironman can't be sealed while you are in a crew. Leave your crew first." end -- Polish QC L1
		p.ironman=true
		p.accountMode="ironman" -- Polish: also completes the Path's journal-mode step
		return "Ironman journal sealed. Your Warden hunts are solo."
	elseif verb=="heal" then
		return provision(p,humanoid,item or "Tonic")
	elseif verb=="fight" and prompt then
		p.started=true
		local now=os.clock()
		local arena=enemies[prompt] or {}
		if not enemies[prompt] then enemies[prompt]=arena; watchPrompt(prompt) end
		local key=if p.ironman then player.UserId else "party"
		local boss=arena[key]
		if not boss or now-boss.last>30 then boss={hp=50,hits={},last=now}; arena[key]=boss end
		if boss.hp<=0 then return "The Warden is reforming." end
		boss.last=now
		-- Depth damage formula, scaled to the 50-health starter Warden.
		local melee=Progression.meleeDamage(Progression.computeStats(p,os.time()),roll)
		boss.hp-=8+level(p.xp.Combat)+math.floor(melee/4)
		boss.hits[player]=true
		if boss.hp>0 then
			humanoid:TakeDamage(math.max(1,9-(player:GetAttribute("SkillDefense") or 0)))
			return "Warden • "..boss.hp.."/50 health • strike again"
		end
		for ally in pairs(boss.hits) do
			local q=profiles[ally]
			local allyHumanoid=ally.Character and ally.Character:FindFirstChildOfClass("Humanoid")
			local allyRoot=ally.Character and ally.Character:FindFirstChild("HumanoidRootPart")
			local arenaPart=prompt:FindFirstAncestorWhichIsA("BasePart")
			if q and (preview[ally] or os.time()<(leaseEnd[ally] or 0)) and allyHumanoid and allyHumanoid.Health>0
				and allyRoot and arenaPart and (allyRoot.Position-arenaPart.Position).Magnitude<=40 then
				grantXp(q,"Combat",40)
				q.coins+=15
				q.kills+=1
				if q.huntActive then q.huntProgress=math.min(slayerState(q).target,(q.huntProgress or 0)+1) end
				collect(q,"Shard",1)
				update:FireClient(ally,snapshot(ally,"Warden defeated • +1 Shard, +15 coins, +40 Combat XP"))
			end
		end
		task.delay(8,function() if arena[key]==boss then arena[key]=nil end end)
		return "Warden defeated • +1 Shard, +15 coins, +40 Combat XP"
	end
	return "Unknown action."
end
action.OnServerInvoke=function(player,verb,item)
	-- §42: a strike names the node Instance itself (validated server-side); it
	-- has its own cadence and reply, never a snapshot (the break pushes one).
	if verb=="strike" then return Strike.action(player,item) end
	if type(verb)~="string" or #verb>32 or (item~=nil and type(item)~="string") then return nil end
	if os.clock()<(lastRead[player] or 0) then return nil end
	lastRead[player]=os.clock()+0.08
	if verb=="state" then
		-- Full snapshots are expensive (stats + every builder); poll at most twice a second.
		if os.clock()<(stateRead[player] or 0) then return nil end
		stateRead[player]=os.clock()+STATE_INTERVAL
		return snapshot(player)
	end
	if verb=="setting" then
		-- §35 QC L6: save one whitelisted Settings value ("Attr=value") on the
		-- profile; no snapshot, no toast, no action cooldown (the 0.08 s read
		-- throttle above bounds it). The client already applied it locally.
		local p=live(player)
		local attr,value=Data.PlayerSettings.parse(item)
		if not p or not attr then return {setting=true,ok=false} end
		p.settings=Data.PlayerSettings.sanitize(p.settings)
		p.settings[attr]=value
		return {setting=true,ok=true}
	end
	if item~=nil and #item>70 then return snapshot(player,"That request is too long.") end
	-- Held items: hotbar keys and scrolls get a compact reply, never a full snapshot.
	if Held.verbs[verb] then
		local message,done=perform(player,verb,item,nil)
		return {held=true,ok=done==true,message=message,heldItem=player:GetAttribute("HeldItem") or ""}
	end
	if item~=nil and #item>64 then return snapshot(player,"That request is too long.") end
	-- §43 QC L4: coach card taps get a compact reply (no full snapshot): the
	-- tutorial state and the message (empty = no toast).
	if Tutorial.verbs[verb] then
		local message=perform(player,verb,item,nil)
		local p=profiles[player]
		return {tutorial=p and Tutorial.state(player,p) or nil,message=message}
	end
	local message=perform(player,verb,item,nil)
	if verb=="priceCheck" then
		-- §34: price-check replies are silent (tooltips and the Ledger read them;
		-- the chat router and the atlas toast skip them). The reply text rides in
		-- `reply` so an explicit Ledger refresh can still show a refusal.
		local snap=snapshot(player,nil)
		snap.silent,snap.reply=true,message
		return snap
	end
	return snapshot(player,message)
end
action.Parent=ReplicatedStorage
------------------------------------------------------------------------------
-- >>> BEGIN Direct Trade (Trade team; docs/DEPTH-CONTRACT.md §57) >>>
-- A secure two-player trade (rules: Data.Trade). Verbs (IsleAction, no prompt):
--   tradeRequest <UserId>   ask a nearby player (both opted in, alive, out of combat,
--                           not busy, not Ironman); a mutual request opens the window
--   tradeAccept <UserId>    accept a pending request: opens the trade window
--   tradeDecline <UserId>   decline it (the requester waits TR.DECLINE_COOLDOWN)
--   tradeCancel             close the window (or withdraw your outgoing request)
--   tradeOffer <id>:<n>     set how many of a satchel item you offer (0 removes it)
--   tradeCoins <n>          set the purse coins you offer
--   tradeReady <rev>        first accept of revision <rev> (after TR.ACCEPT_DELAY)
--   tradeConfirm <rev>      second accept on the confirmation screen (after TR.CONFIRM_DELAY)
--   tradeLog                the next snapshot carries the full trade log (last 50)
-- Any edit on either side bumps the revision, clears both accepts and returns
-- to the offer screen; an accept names the revision it saw, so a stale accept
-- never counts. Sessions are session-only (never saved); nothing moves until
-- the commit.
--
-- Commit (two-phase, crash- and rejoin-safe; see §57 for the walkthrough):
--   0. Re-validate everything (presence, range, alive, combat, busy, leases,
--      Ironman / journal mode, opt-in, ownership incl. equipped / bagged /
--      upgraded last copies, untradeables, space, purse).
--   1. PREPARE: debit both offers from both journals in one non-yielding step and
--      write p.tradePending {id, partner, give, get} on each; save both
--      journals under their leases (persist). Escrowed goods are out of both
--      satchels, so a sell / Bazaar listing / second trade during the commit
--      can never spend them.
--   2. DECIDE: write the decision record trade_v1_<id> = {state = "commit"}
--      with UpdateAsync, first writer wins (a record already there is kept).
--      This one write is the commit point.
--   3. APPLY: credit each journal its `get` (commit) or refund its `give`
--      (abort), clear tradePending, log it, save both.
-- Recovery (open, the 30 s loop and every trade verb): a journal holding
-- tradePending resolves it through the same record, writing "abort" when none
-- exists yet, so a trade that never reached step 2 can never commit later;
-- applying is idempotent (the pending record is cleared in the same journal).
------------------------------------------------------------------------------
do
	local TR=Data.Trade
	for _,verb in ipairs({"tradeRequest","tradeAccept","tradeDecline","tradeCancel","tradeOffer","tradeCoins","tradeReady","tradeConfirm","tradeLog"}) do Trade.verbs[verb]=true end
	Trade.sessions={}  -- [player] = session (both players point at the same table); session-only
	Trade.requests={} -- [target] = {[from] = os.clock() expiry}
	Trade.blocked={}   -- ["<fromUid>:<toUid>"] = os.clock() until which <from> may not ask <to>
	Trade.buckets={}   -- [UserId] = {req = {tokens, at}, edit = {tokens, at}} (survive a rejoin)
	-- Trade.busy[player] = true while a commit holds the journal; Trade.resolving[player]
	-- while a pending record is resolved (close() waits for both; declared with Trade).
	Trade.lastCommit={} -- [UserId] = os.clock() of the last commit (QC M1: survives a rejoin)
	Trade.desk={tokens=TR.SERVER_COMMIT_BURST,at=os.clock()} -- per-server commit bucket (QC M1)
	Trade.wantLog={}   -- [player] = true: the next snapshot carries the full log
	Trade.seq=0
	-- QC L5: the display name with the account @Name beside it whenever they differ.
	local function nameOf(player)
		local ok,display=pcall(function() return player.DisplayName end)
		local name=tostring(player.Name or ("Traveller "..tostring(player.UserId)))
		if ok and type(display)=="string" and display~="" and display~=name then
			return string.sub(display,1,20).." (@"..string.sub(name,1,20)..")"
		end
		return string.sub(name,1,44)
	end
	local function rootPos(player)
		local c=player.Character
		local r=c and c:FindFirstChild("HumanoidRootPart")
		return r and r.Position
	end
	local function alive(player)
		local c=player.Character
		local h=c and c:FindFirstChildOfClass("Humanoid")
		return h~=nil and h.Health>0
	end
	local function near(a,b)
		local pa,pb=rootPos(a),rootPos(b)
		return pa~=nil and pb~=nil and (pa-pb).Magnitude<=TR.RANGE
	end
	local function bucket(player,kind)
		local burst,rate=TR.EDIT_BURST,TR.EDIT_RATE
		if kind=="req" then burst,rate=TR.REQUEST_BURST,TR.REQUEST_RATE end
		local b=Trade.buckets[player.UserId] or {}
		Trade.buckets[player.UserId]=b
		local now=os.clock()
		local t=b[kind] or {tokens=burst,at=now}
		t.tokens=math.min(burst,t.tokens+(now-t.at)*rate); t.at=now
		b[kind]=t
		if t.tokens<1 then return false,math.max(1,math.ceil((1-t.tokens)/rate)) end
		t.tokens-=1
		return true
	end
	local function push(player,message)
		if player.Parent and profiles[player] then update:FireClient(player,snapshot(player,message)) end
	end
	local function playerById(id)
		for pl in pairs(profiles) do if pl.UserId==id and pl.Parent then return pl end end
		return nil
	end
	local function other(s,player) return if s.a==player then s.b else s.a end
	-- Why `player` cannot trade right now, or nil. self: "you" wording.
	local function blocker(player,self)
		local who=nameOf(player)
		-- QC H1: a shutting-down server or a leaving journal never starts, accepts or commits a trade.
		if Trade.shuttingDown then return "This island is closing: trading is paused." end
		if Trade.closing[player] then return if self then "Your journal is closing." else who.." is leaving." end
		local p=live(player)
		if not p then return if self then "Waiting for journal sync." else who.." is not ready to trade." end
		if preview[player] then return "Trading needs a saved journal (this is a practice session)." end
		-- QC L4: the opt-in first, so a journal that does not trade reveals nothing else.
		if not (type(p.settings)=="table" and p.settings[TR.SETTING]==true) then
			return if self then "Turn on Trade requests in Settings first." else who.." is not accepting trades (Settings › Trade requests)."
		end
		if p.ironman or p.accountMode=="ironman" then return if self then "Ironman journals cannot trade with other players." else who.." keeps an Ironman journal and cannot trade." end
		if p.accountMode~="standard" and not p.started then return if self then "Choose your journal mode first (the Wayfarer's Path)." else who.." has not chosen a journal mode yet." end
		if not alive(player) then return if self then "You cannot trade while down." else who.." cannot trade right now." end
		local hurt=QoL.hurtAt and QoL.hurtAt[player]
		if hurt and os.clock()-hurt<TR.COMBAT_GRACE then return if self then "You are in combat. Catch your breath first." else who.." is in combat." end
		local ok,busy=pcall(TR.busyAttr,function(k) return player:GetAttribute(k) end)
		if not ok or busy then return if self then "Finish your current activity first (dungeon, raid, lair, minigame, voyage or course)." else who.." is busy with another activity." end
		if p.tradePending then return if self then "Your last trade is still being finalised. Try again in a moment." else who.."'s last trade is still being finalised." end
		-- QC M1: one commit per journal every TR.COMMIT_COOLDOWN seconds (by UserId, so a rejoin keeps it).
		local last=Trade.lastCommit[player.UserId]
		if last and os.clock()-last<TR.COMMIT_COOLDOWN then
			local wait=math.ceil(TR.COMMIT_COOLDOWN-(os.clock()-last))
			return if self then "You traded moments ago. Trade again in "..wait.."s." else who.." traded moments ago. Try again in "..wait.."s."
		end
		return nil
	end
	-- QC M1: the per-server commit bucket (every commit is up to five DataStore writes).
	local function deskAllows()
		local d=Trade.desk
		local now=os.clock()
		d.tokens=math.min(TR.SERVER_COMMIT_BURST,d.tokens+(now-d.at)*TR.SERVER_COMMIT_RATE); d.at=now
		if d.tokens<1 then return false,math.max(1,math.ceil((1-d.tokens)/TR.SERVER_COMMIT_RATE)) end
		d.tokens-=1
		return true
	end
	-- Why `player` (journal p) cannot give offer o now, or nil (satchel and purse re-read).
	local function offerProblem(p,o)
		local n=0
		for id,c in pairs(o.items) do
			n+=1
			local why=TR.itemRefusal(id)
			if why then return why end
			local def=Data.Items[id]
			if table.find(p.accessoryBag,id) then return "Take "..def.name.." out of the accessory bag first." end
			if isEquipped(p,id) then return "Unequip "..def.name.." before trading it." end
			local keep=if Gear.upgraded(p,id) then 1 else 0
			local have=(p.items[id] or 0)-keep
			if c>have then
				if keep>0 and (p.items[id] or 0)>=c then return def.name.." carries upgrades: only spare copies can be traded." end
				return "only "..math.max(0,have).." "..def.name.." left in the satchel."
			end
		end
		if n>TR.MAX_ITEMS then return "at most "..TR.MAX_ITEMS.." different items per side." end
		if o.coins>p.coins then return "only "..p.coins.." coins left in the purse." end
		return nil
	end
	-- Hard problems end the window: a player left, cannot trade, or walked away.
	local function hardProblem(s)
		for _,pl in ipairs({s.a,s.b}) do
			if not pl.Parent or not profiles[pl] then return nameOf(pl).." left." end
			local why=blocker(pl,false)
			if why then return why end
		end
		if not near(s.a,s.b) then return "You moved too far apart (trades need "..TR.RANGE.." studs or less)." end
		return nil
	end
	-- Soft problems refuse an accept (both accepts reset): offers, room, purses.
	local function softProblem(s)
		for _,pl in ipairs({s.a,s.b}) do
			local why=offerProblem(profiles[pl],s.offers[pl])
			if why then return nameOf(pl).."'s offer is no longer available: "..why end
		end
		for _,pl in ipairs({s.a,s.b}) do
			local p,give,get=profiles[pl],s.offers[pl],s.offers[other(s,pl)]
			local ok,why=TR.space(p.items,give.items,get.items)
			if not ok then
				return nameOf(pl)..(if why=="stack" then " cannot hold that many of one item." else " has no room in the satchel for that many different items ("..TR.SATCHEL_DISTINCT.." stacks).")
			end
			if p.coins-give.coins+get.coins>TR.MAX_PURSE then return nameOf(pl).."'s purse cannot hold that many coins." end
		end
		if TR.isEmpty(s.offers[s.a]) and TR.isEmpty(s.offers[s.b]) then return "Add something to the trade first." end
		return nil
	end
	local function changed(s)
		s.rev+=1
		s.ready,s.confirmed={},{}
		s.stage="offer"
		s.changedAt=os.clock()
		s.touchedAt=os.clock()
	end
	local function endSession(s,reason,by)
		if s.closed then return end
		s.closed=true
		for _,pl in ipairs({s.a,s.b}) do
			if Trade.sessions[pl]==s then Trade.sessions[pl]=nil end
			if pl~=by and reason then push(pl,reason) end
		end
		Trade.blocked[s.a.UserId..":"..s.b.UserId]=os.clock()+TR.CANCEL_COOLDOWN
		Trade.blocked[s.b.UserId..":"..s.a.UserId]=os.clock()+TR.CANCEL_COOLDOWN
	end
	local function openSession(a,b)
		local now=os.clock()
		local s={a=a,b=b,offers={[a]={items={},coins=0},[b]={items={},coins=0}},ready={},confirmed={},stage="offer",rev=1,changedAt=now,touchedAt=now}
		Trade.sessions[a],Trade.sessions[b]=s,s
		for _,pair in ipairs({{a,b},{b,a}}) do
			local box=Trade.requests[pair[1]]
			if box then box[pair[2]]=nil end
		end
		return s
	end
	-- Unit price for the value estimate: the newest cached Bazaar / Auction
	-- history (§33; never a read of its own), else the merchant value.
	local function priceOf(id)
		local PR=Data.Systems and Data.Systems.Prices
		if PR then
			local okKey,key,kind=pcall(PR.keyFor,id)
			local entry=okKey and key and browseCache[key]
			if entry and type(entry.book)=="table" then
				local hist=entry.book.history
				local list=if kind=="bazaar" then hist else (type(hist)=="table" and hist[id] or nil)
				if type(list)=="table" then
					local ok,s=pcall(PR.summary,list,os.time(),id)
					if ok and type(s)=="table" and (s.avg24 or s.avg7 or s.last) then return s.avg24 or s.avg7 or s.last,kind end
				end
			end
		end
		return TR.merchantPrice(id),"merchant"
	end
	Trade.priceOf=priceOf
	------------------------------------------------------------------------
	-- Two-phase commit.
	------------------------------------------------------------------------
	local function debit(p,o)
		for id,c in pairs(o.items) do
			local left=(p.items[id] or 0)-c
			p.items[id]=if left>0 then left else nil -- QC L2: no zero-count stacks left behind
		end
		p.coins-=o.coins
	end
	-- QC L3: credits are never clamped. Space and purse caps are checked at every
	-- accept and right before the escrow; a recovery much later may push a
	-- satchel past its order cap or a stack past TR.MAX_STACK rather than destroy goods.
	local function credit(p,o)
		for id,c in pairs(o.items) do p.items[id]=(p.items[id] or 0)+c end
		p.coins+=o.coins
	end
	-- The decision record (first writer wins). Returns "commit" | "abort", or nil
	-- when the store could not be reached (the caller retries later).
	-- QC L8: the record holds no UserIds ({state, at}); who traded lives only in the two journals' logs.
	local function decide(id,state)
		local seen
		local ok=pcall(function()
			local stored=store:UpdateAsync(TR.KEY_PREFIX..id,function(old)
				if type(old)=="table" and (old.state=="commit" or old.state=="abort") then seen=old.state; return old end
				seen=state
				return {state=state,at=os.time()}
			end)
			if type(stored)=="table" and (stored.state=="commit" or stored.state=="abort") then seen=stored.state end
		end)
		return if ok then seen else nil
	end
	Trade.decide=decide
	-- Applies a decided pending record once (idempotent: the record is cleared here).
	local function finish(p,rec,state,how)
		if p.tradePending~=rec then return false end
		credit(p,if state=="commit" then rec.get else rec.give)
		p.tradePending=nil
		if state=="commit" then
			p.tradeLog=TR.pushLog(p.tradeLog,{id=rec.id,t=os.time(),with=rec.partner,name=rec.name,gave=rec.give,got=rec.get,how=how})
		end
		return true
	end
	local function newId()
		Trade.seq+=1
		local guid=string.gsub(tostring(HttpService:GenerateGUID(false)),"[^%w]","")
		return string.sub(guid,1,32).."-"..Trade.seq
	end
	local function commit(s)
		local a,b=s.a,s.b
		local pa,pb=profiles[a],profiles[b]
		local oa,ob=TR.cleanOffer(s.offers[a]),TR.cleanOffer(s.offers[b])
		local id=newId()
		s.stage="commit"
		Trade.busy[a],Trade.busy[b]=true,true
		-- 1. Prepare: escrow both sides in one non-yielding step, then save both.
		debit(pa,oa); debit(pb,ob)
		local ra={id=id,partner=b.UserId,name=nameOf(b),give=oa,get=ob,at=os.time()}
		local rb={id=id,partner=a.UserId,name=nameOf(a),give=ob,get=oa,at=os.time()}
		pa.tradePending,pb.tradePending=ra,rb
		pa.started,pb.started=true,true
		Trade.lastCommit[a.UserId],Trade.lastCommit[b.UserId]=os.clock(),os.clock()
		-- QC H1: a journal that vanished or was replaced (closed, forgotten) is a FAILED
		-- prepare: strict saves, and the same profile tables before and after each save.
		local function same() return profiles[a]==pa and profiles[b]==pb end
		local prepared=same() and persist(a,false,true) and same()
		prepared=prepared and persist(b,false,true) and same()
		-- 2. Decide (the commit point). A failed prepare aborts (best effort: a
		--    missing record is read as abort by every recovery anyway).
		local state
		if prepared then
			for _=1,3 do
				state=decide(id,"commit")
				if state then break end
			end
		else
			state=decide(id,"abort") or "abort"
		end
		-- 3. Apply to both journals (or leave both escrowed when undecided).
		if state then
			finish(pa,ra,state,"trade")
			finish(pb,rb,state,"trade")
			-- QC M1: the apply saves are skipped for a leaving journal or a closing server
			-- (close() saves it next; recovery covers a crash before that).
			for _,pl in ipairs({a,b}) do
				if not Trade.shuttingDown and not Trade.closing[pl] and profiles[pl]~=nil then persist(pl,false) end
			end
		end
		Trade.busy[a],Trade.busy[b]=nil,nil
		endSession(s,nil,nil)
		Trade.blocked[a.UserId..":"..b.UserId]=nil
		Trade.blocked[b.UserId..":"..a.UserId]=nil
		return state,oa,ob
	end
	Trade.commit=commit
	-- Resolves a journal's pending record through the decision record.
	function Trade.resolve(player)
		local p=profiles[player]
		local rec=p and p.tradePending
		if not rec or Trade.busy[player] or Trade.resolving[player] or preview[player] then return nil end
		if not live(player) then return nil end
		Trade.resolving[player]=true
		local ok,state=pcall(decide,rec.id,"abort")
		Trade.resolving[player]=nil
		if not ok or not state or profiles[player]~=p or p.tradePending~=rec then return nil end
		finish(p,rec,state,"recovered")
		persist(player,false)
		local text=if state=="commit" then "Your trade with "..rec.name.." completed: you received "..TR.describe(rec.get).."."
			else "Your unfinished trade with "..rec.name.." was cancelled: "..TR.describe(rec.give).." returned."
		return text
	end
	function Trade.resume(player)
		local text=Trade.resolve(player)
		if text then push(player,text) end
	end
	function Trade.migrate(p)
		p.tradePending=TR.cleanPending(p.tradePending)
		p.tradeLog=TR.cleanLog(p.tradeLog)
	end
	------------------------------------------------------------------------
	-- Housekeeping: expiry, distance, idle windows, departures, shutdown.
	------------------------------------------------------------------------
	function Trade.tick()
		local now=os.clock()
		for target,box in pairs(Trade.requests) do
			for from,expires in pairs(box) do if now>expires or not from.Parent then box[from]=nil end end
			if not next(box) or not target.Parent then Trade.requests[target]=nil end
		end
		for key,untilAt in pairs(Trade.blocked) do if now>untilAt then Trade.blocked[key]=nil end end
		-- QC L7: idle rate buckets (refilled long ago) and spent commit cooldowns are pruned.
		for id,b in pairs(Trade.buckets) do
			local newest=-math.huge
			for _,t in pairs(b) do newest=math.max(newest,t.at) end
			if now-newest>TR.BUCKET_TTL then Trade.buckets[id]=nil end
		end
		for id,at in pairs(Trade.lastCommit) do if now-at>=TR.COMMIT_COOLDOWN then Trade.lastCommit[id]=nil end end
		local seen={}
		for _,s in pairs(Trade.sessions) do
			if not seen[s] and s.stage~="commit" then
				seen[s]=true
				local why=hardProblem(s)
				if why then endSession(s,"Trade cancelled: "..why,nil)
				elseif now-s.touchedAt>TR.IDLE then endSession(s,"Trade window closed (idle).",nil) end
			end
		end
	end
	function Trade.depart(player)
		local s=Trade.sessions[player]
		if s and s.stage~="commit" then endSession(s,"Trade cancelled: "..nameOf(player).." left.",player) end
		Trade.requests[player]=nil
		for _,box in pairs(Trade.requests) do box[player]=nil end
	end
	function Trade.forget(player)
		Trade.requests[player]=nil
		for _,box in pairs(Trade.requests) do box[player]=nil end
		Trade.wantLog[player],Trade.resolving[player],Trade.closing[player]=nil,nil,nil
		local s=Trade.sessions[player]
		if s and s.stage~="commit" then endSession(s,"Trade cancelled: "..nameOf(player).." left.",player) end
		if Trade.sessions[player] and Trade.sessions[player].stage~="commit" then Trade.sessions[player]=nil end
	end
	function Trade.drain()
		local seen={}
		for _,s in pairs(Trade.sessions) do
			if not seen[s] and s.stage~="commit" then seen[s]=true; endSession(s,"Trade cancelled: the server is shutting down.",nil) end
		end
	end
	------------------------------------------------------------------------
	-- Snapshot (snapshot.trade).
	------------------------------------------------------------------------
	local function offerView(o)
		local list={}
		for id,n in pairs(o.items) do table.insert(list,{id=id,n=n}) end
		table.sort(list,function(x,y) return x.id<y.id end)
		local total,rows=TR.estimate(o,priceOf)
		-- QC L6: a conservative value (each unit at min(market, merchant)) for the warning.
		local safe=TR.estimate(o,function(id) local each=priceOf(id) return math.min(each,TR.merchantPrice(id)),"merchant" end)
		return {items=list,coins=o.coins,value=total,safe=safe,rows=rows}
	end
	function Trade.state(player,p)
		local now=os.clock()
		local out={opted=type(p.settings)=="table" and p.settings[TR.SETTING]==true,pending=p.tradePending~=nil,
			logCount=if type(p.tradeLog)=="table" then #p.tradeLog else 0,incoming={},outgoing={},range=TR.RANGE}
		for from,expires in pairs(Trade.requests[player] or {}) do
			if now<=expires and from.Parent then table.insert(out.incoming,{uid=from.UserId,name=nameOf(from),expiresIn=math.ceil(expires-now)}) end
		end
		for target,box in pairs(Trade.requests) do
			local expires=box[player]
			if expires and now<=expires then table.insert(out.outgoing,{uid=target.UserId,name=nameOf(target),expiresIn=math.ceil(expires-now)}) end
		end
		local s=Trade.sessions[player]
		if s and not s.closed then
			local them=other(s,player)
			local mine,theirs=offerView(s.offers[player]),offerView(s.offers[them])
			out.session={partner={uid=them.UserId,name=nameOf(them)},stage=s.stage,rev=s.rev,mine=mine,theirs=theirs,
				ready={me=s.ready[player]==true,them=s.ready[them]==true},confirmed={me=s.confirmed[player]==true,them=s.confirmed[them]==true},
				readyIn=math.max(0,math.ceil(s.changedAt+TR.ACCEPT_DELAY-now)),
				confirmIn=if s.stage=="confirm" then math.max(0,math.ceil((s.confirmAt or now)+TR.CONFIRM_DELAY-now)) else nil,
				lopsided=mine.value>=1000 and mine.value>=4*math.max(1,theirs.safe)}
		end
		if Trade.wantLog[player] then
			Trade.wantLog[player]=nil
			out.log=deepCopy(TR.cleanLog(p.tradeLog))
		end
		return out
	end
	------------------------------------------------------------------------
	-- Verbs.
	------------------------------------------------------------------------
	local function startable(player,target)
		if target==player then return "You cannot trade with yourself." end
		local why=blocker(player,true) or blocker(target,false)
		if why then return why end
		if Trade.sessions[player] then return "You are already trading. Finish or cancel that trade first." end
		if Trade.sessions[target] then return nameOf(target).." is already trading with someone." end
		if not near(player,target) then return "Get closer to "..nameOf(target).." (within "..TR.RANGE.." studs) to trade." end
		return nil
	end
	function Trade.action(player,p,verb,item)
		-- A journal still holding an escrowed trade resolves it before anything else.
		if p.tradePending and not Trade.busy[player] then
			local text=Trade.resolve(player)
			if p.tradePending then return "Your last trade is still being finalised. Try again in a moment." end
			if text and verb~="tradeLog" then return text end
		end
		if verb=="tradeLog" then
			Trade.wantLog[player]=true
			return ""
		end
		if verb=="tradeRequest" or verb=="tradeAccept" or verb=="tradeDecline" then
			local id=TR.whole(item,1,1e15)
			local target=id and playerById(id)
			if not target or not profiles[target] then return "That player is not on this island." end
			local box=Trade.requests[player]
			local asked=box and box[target]
			if asked and os.clock()>asked then box[target]=nil; asked=nil end
			if verb=="tradeDecline" then
				if not asked then return "No trade request from "..nameOf(target).."." end
				box[target]=nil
				Trade.blocked[target.UserId..":"..player.UserId]=os.clock()+TR.DECLINE_COOLDOWN
				push(target,nameOf(player).." declined your trade request.")
				return "Declined "..nameOf(target).."'s trade request."
			end
			if verb=="tradeAccept" then
				if not asked then return "That trade request has expired. Ask "..nameOf(target).." to send another." end
				local why=startable(player,target)
				if why then return why end
				local allowed,wait=bucket(player,"req") -- QC M1: accepts share the request bucket
				if not allowed then return "Too many trade requests. Try again in "..wait.."s." end
				openSession(target,player)
				push(target,nameOf(player).." accepted your trade request.")
				return "Trading with "..nameOf(target)..". Add items and coins, then Accept."
			end
			-- tradeRequest
			local blockedUntil=Trade.blocked[player.UserId..":"..target.UserId]
			if blockedUntil and os.clock()<blockedUntil then
				return "Wait "..math.ceil(blockedUntil-os.clock()).."s before asking "..nameOf(target).." again."
			end
			local why=startable(player,target)
			if why then return why end
			local tbox=Trade.requests[target]
			if tbox and tbox[player] and os.clock()<=tbox[player] then return "Your request to "..nameOf(target).." is still waiting." end
			local allowed,wait=bucket(player,"req")
			if not allowed then return "Too many trade requests. Try again in "..wait.."s." end
			if asked then -- they asked first: a mutual request opens the window (OSRS)
				openSession(target,player)
				push(target,nameOf(player).." accepted your trade request.")
				return "Trading with "..nameOf(target)..". Add items and coins, then Accept."
			end
			tbox=tbox or {}
			Trade.requests[target]=tbox
			tbox[player]=os.clock()+TR.REQUEST_TTL
			push(target,nameOf(player).." wants to trade with you.")
			return "Trade request sent to "..nameOf(target).."."
		end
		local s=Trade.sessions[player]
		if verb=="tradeCancel" then
			if s then
				if s.stage=="commit" then return "The trade is already completing." end
				endSession(s,"Trade cancelled by "..nameOf(player)..".",player)
				return "Trade cancelled."
			end
			local withdrawn=false
			for target,box in pairs(Trade.requests) do
				if box[player] then box[player]=nil; withdrawn=true; push(target,"") end
			end
			return if withdrawn then "Trade request withdrawn." else "You are not trading."
		end
		if not s or s.closed then return "You are not trading." end
		if s.stage=="commit" then return "The trade is already completing." end
		local them=other(s,player)
		local hard=hardProblem(s)
		if hard then endSession(s,"Trade cancelled: "..hard,player); return "Trade cancelled: "..hard end
		s.touchedAt=os.clock()
		if verb=="tradeOffer" or verb=="tradeCoins" then
			local allowed,wait=bucket(player,"edit")
			if not allowed then return "Slow down: try again in "..wait.."s." end
			local mine=s.offers[player]
			if verb=="tradeCoins" then
				local n=TR.parseCoins(item)
				if not n then return "Offer a whole number of coins (0 to "..TR.MAX_COINS..")." end
				if n>p.coins then return "You only have "..p.coins.." coins in your purse." end
				if n==mine.coins then return "" end
				mine.coins=n
			else
				local id,n=TR.parseOffer(item)
				if not id then return "Choose an item and how many to offer." end
				local why=TR.itemRefusal(id)
				if why then return why end
				local def=Data.Items[id]
				if n>0 then
					if table.find(p.accessoryBag,id) then return "Take "..def.name.." out of the accessory bag first." end
					if isEquipped(p,id) then return "Unequip "..def.name.." before trading it." end
					local keep=if Gear.upgraded(p,id) then 1 else 0
					local have=(p.items[id] or 0)-keep
					if n>have then
						if keep>0 and (p.items[id] or 0)>=n then return def.name.." carries upgrades: only spare copies can be traded." end
						return "You only have "..math.max(0,have).." "..def.name.." to offer."
					end
					if not mine.items[id] and TR.distinct(mine.items)>=TR.MAX_ITEMS then return "At most "..TR.MAX_ITEMS.." different items per side." end
				end
				if (mine.items[id] or 0)==n then return "" end
				mine.items[id]=if n>0 then n else nil
			end
			changed(s)
			push(them,nameOf(player).." changed their offer. Both accepts were reset.")
			return "Offer updated."
		end
		if verb=="tradeReady" or verb=="tradeConfirm" then
			local rev=TR.parseRev(item)
			if rev~=s.rev then return "The offer changed. Review it again before accepting." end
			local soft=softProblem(s)
			if soft then
				changed(s)
				push(them,soft)
				return soft
			end
			local now=os.clock()
			if verb=="tradeReady" then
				if s.stage~="offer" then return "Confirm the trade on the confirmation screen." end
				if now<s.changedAt+TR.ACCEPT_DELAY then return "The offer just changed. Check it, then accept in "..math.ceil(s.changedAt+TR.ACCEPT_DELAY-now).."s." end
				s.ready[player]=true
				if not s.ready[them] then
					push(them,nameOf(player).." accepted the offer.")
					return "Accepted. Waiting for "..nameOf(them).."."
				end
				s.stage="confirm"
				s.confirmed={}
				s.confirmAt=now
				push(them,"Both accepted. Check the confirmation screen carefully.")
				return "Both accepted. Check the confirmation screen carefully."
			end
			if s.stage~="confirm" then return "Both players must accept the offer first." end
			if now<(s.confirmAt or now)+TR.CONFIRM_DELAY then return "Read the confirmation screen first: confirm in "..math.ceil(s.confirmAt+TR.CONFIRM_DELAY-now).."s." end
			if s.confirmed[player] then return "Waiting for "..nameOf(them).." to confirm." end
			if s.confirmed[them] then
				local allowed,wait=deskAllows()
				if not allowed then return "The trade desk is busy. Confirm again in "..wait.."s." end
			end
			s.confirmed[player]=true
			if not s.confirmed[them] then
				push(them,nameOf(player).." confirmed the trade.")
				return "Confirmed. Waiting for "..nameOf(them).."."
			end
			local state,give,get
			local okCommit,err=pcall(function() state,give,get=commit(s) end)
			if not okCommit then
				Trade.busy[s.a],Trade.busy[s.b]=nil,nil
				endSession(s,nil,nil)
				warn("Trade commit failed: "..tostring(err))
				state=nil
			end
			local mineGive=if player==s.a then give else get
			local mineGet=if player==s.a then get else give
			if state=="commit" then
				push(them,"Trade complete with "..nameOf(player)..": you gave "..TR.describe(mineGet).." and received "..TR.describe(mineGive)..".")
				return "Trade complete with "..nameOf(them)..": you gave "..TR.describe(mineGive).." and received "..TR.describe(mineGet).."."
			elseif state=="abort" then
				push(them,"The trade could not be saved. Nothing changed hands.")
				return "The trade could not be saved. Nothing changed hands."
			end
			push(them,"The trade is being finalised. Your items are safe; they will arrive or return shortly.")
			return "The trade is being finalised. Your items are safe; they will arrive or return shortly."
		end
		return "Unknown trade action."
	end
	-- Server-only inspection (verify-trade; never replicated): counts, and the two save modes.
	local debug=Instance.new("BindableFunction")
	debug.Name="IsleTradeDebug"
	debug.OnInvoke=function(op,player)
		if op=="stats" then
			local n,c,w=0,0,0
			for _ in pairs(Trade.buckets) do n+=1 end
			for _ in pairs(Trade.lastCommit) do c+=1 end
			for _ in pairs(Trade.sessions) do w+=1 end
			return {buckets=n,cooldowns=c,sessions=w,desk=Trade.desk.tokens}
		elseif op=="strictSave" then
			return persist(player,false,true)
		elseif op=="looseSave" then
			return persist(player,false)
		end
		return nil
	end
	debug.Parent=ServerStorage
	-- Requests expire, windows close on distance / idle, and stuck pending
	-- records retry (every 30 s) without any client action.
	task.spawn(function()
		local tick=0
		while task.wait(1) do
			pcall(Trade.tick)
			tick+=1
			if tick%30==0 then
				for player,p in pairs(profiles) do
					if p.tradePending and not Trade.busy[player] then task.spawn(Trade.resume,player) end
				end
			end
		end
	end)
end
-- <<< END Direct Trade <<<
------------------------------------------------------------------------------
-- >>> BEGIN Sky Colosseum (Colosseum team; docs/DEPTH-CONTRACT.md §58) >>>
-- Opt-in, stakeless PvP duels (rules: Data.Duel). Nothing is ever staked,
-- dropped or paid: no item, coin or XP moves because of a duel. Verbs
-- (IsleAction, never from a prompt):
--   duelRequest <UserId>    challenge a nearby player (both opted in, alive, out of
--                           combat, not busy / trading / aboard / seated); a mutual
--                           challenge opens the rules screen
--   duelAccept <UserId>     accept a challenge: opens the rules screen
--   duelDecline <UserId>    decline (the challenger waits DU.DECLINE_COOLDOWN)
--   duelCancel              close the rules screen / withdraw your challenge
--   duelRule <key>=<value>  style=any|melee|magic, prayer / food / normalized / ranked = 0|1
--                           (any change bumps the revision and clears both accepts)
--   duelReady <rev>         accept the rules of revision <rev> (after DU.ACCEPT_DELAY);
--                           both accepted: both are carried into a free arena slot
--   duelForfeit             concede (the opponent wins)
--   duelSpectate <UserId>   watch that duellist's fight from the stands
--   duelLeave               leave the stands (back to where you stood)
--   duelLadder              the next snapshot carries the (cached) season leaderboard
--   duelTitle <tier|none>   wear a season title / banner colour you earned
-- Inside the Colosseum (fighters and spectators) every other verb and every
-- prompt is refused (Duel.locked): no gear swaps, no outside healing, no travel.
-- Fights are resolved here: combat.server.lua asks IsleBridge "duelCheck" before
-- spending ammo / mana and reports "duelHit"; the damage is computed here from
-- DU.hitDamage (separate PvP multipliers) against a duel health pool, so no
-- player can ever hurt another outside an active duel, nobody dies, nothing drops.
------------------------------------------------------------------------------
do
	local DU=Data.Duel
	for _,verb in ipairs({"duelRequest","duelAccept","duelDecline","duelCancel","duelRule","duelReady","duelForfeit","duelSpectate","duelLeave","duelLadder","duelTitle"}) do Duel.verbs[verb]=true end
	Duel.requests={}  -- [target] = {[from] = os.clock() expiry}
	Duel.blocked={}   -- ["<fromUid>:<toUid>"] = os.clock() until which <from> may not challenge <to>
	Duel.buckets={}   -- [UserId] = {req, edit} token buckets (survive a rejoin)
	Duel.setups={}    -- [player] = rules screen (both players share it)
	Duel.fights={}    -- [player] = fight (both fighters share it)
	Duel.slots={}     -- [slot] = fight
	Duel.watching={}  -- [spectator] = fight
	Duel.board={season=0,at=-math.huge,rows={}}
	Duel.dirty={}     -- [UserId] = {season, rating}: leaderboard writes waiting for the flush
	Duel.wroteAt={}   -- [UserId] = os.clock() of the last leaderboard write
	Duel.wantBoard={}
	Duel.flushedAt=os.clock()
	Duel.stats={boardWrites=0,boardReads=0,returns=0}
	Duel.seq=0
	local function nameOf(player)
		local ok,display=pcall(function() return player.DisplayName end)
		local name=tostring(player.Name or ("Traveller "..tostring(player.UserId)))
		if ok and type(display)=="string" and display~="" and display~=name then
			return string.sub(display,1,20).." (@"..string.sub(name,1,20)..")"
		end
		return string.sub(name,1,44)
	end
	local function rootOf(player)
		local c=player.Character
		return c and c:FindFirstChild("HumanoidRootPart")
	end
	local function humanoidOf(player)
		local c=player.Character
		return c and c:FindFirstChildOfClass("Humanoid")
	end
	local function alive(player)
		local h=humanoidOf(player)
		return h~=nil and h.Health>0
	end
	local function v3(t) return Vector3.new(t.x,t.y,t.z) end
	local function push(player,message)
		if player and player.Parent and profiles[player] then update:FireClient(player,snapshot(player,message)) end
	end
	local function playerById(id)
		for pl in pairs(profiles) do if pl.UserId==id and pl.Parent then return pl end end
		return nil
	end
	local function other(t,player) return if t.a==player then t.b else t.a end
	local function bucket(player,kind)
		local burst,rate=DU.EDIT_BURST,DU.EDIT_RATE
		if kind=="req" then burst,rate=DU.REQUEST_BURST,DU.REQUEST_RATE end
		local b=Duel.buckets[player.UserId] or {}
		Duel.buckets[player.UserId]=b
		local now=os.clock()
		local t=b[kind] or {tokens=burst,at=now}
		t.tokens=math.min(burst,t.tokens+(now-t.at)*rate); t.at=now
		b[kind]=t
		if t.tokens<1 then return false,math.max(1,math.ceil((1-t.tokens)/rate)) end
		t.tokens-=1
		return true
	end
	local function season() return DU.seasonAt(os.time()) end
	-- The journal's ladder record for the current season (a season rollover
	-- archives the old one: cosmetic reward once, rating reset).
	local function record(player,p)
		local rec=p.duel
		if type(rec)~="table" or rec.v~=DU.VERSION or rec.season~=season() then
			local granted
			rec,granted=DU.migrate(rec,season(),os.time())
			p.duel=rec
			if granted and player then task.defer(push,player,"Season reward: the title "..granted.title.." is yours (Menu › Colosseum).") end
		end
		return rec
	end
	function Duel.migrate(p) p.duel=(DU.migrate(p.duel,season(),os.time())) end
	-- Ranked needs an established account and some combat (alt-farming guard).
	local function eligible(player,p)
		if not p or preview[player] then return false,"practice session" end
		local okAge,age=pcall(function() return player.AccountAge end)
		if not okAge or type(age)~="number" or age<DU.MIN_ACCOUNT_DAYS then return false,"accounts under "..DU.MIN_ACCOUNT_DAYS.." days old duel unranked" end
		if level(p.xp.Combat)<DU.MIN_COMBAT then return false,"ranked duels need Combat "..DU.MIN_COMBAT end
		return true,nil
	end
	-- Why `player` cannot start a duel right now, or nil. self: "you" wording.
	local function blocker(player,self)
		local who=nameOf(player)
		if Duel.shuttingDown then return "The Colosseum is closing." end
		if Duel.closing[player] then return if self then "Your journal is closing." else who.." is leaving." end
		local p=live(player)
		if not p then return if self then "Waiting for journal sync." else who.." is not ready to duel." end
		if preview[player] then return "Duels need a saved journal (this is a practice session)." end
		if not (type(p.settings)=="table" and p.settings[DU.SETTING]==true) then
			return if self then "Turn on Duel challenges in Settings first." else who.." is not accepting duels (Settings › Duel challenges)."
		end
		if not alive(player) then return if self then "You cannot duel while down." else who.." cannot duel right now." end
		local hurt=QoL.hurtAt and QoL.hurtAt[player]
		if hurt and os.clock()-hurt<DU.COMBAT_GRACE then return if self then "You are in combat. Catch your breath first." else who.." is in combat." end
		if Duel.fights[player] or Duel.watching[player] then return if self then "You are already in the Colosseum." else who.." is already in the Colosseum." end
		local okBusy,busy=pcall(DU.busyAttr,function(k) return player:GetAttribute(k) end)
		if not okBusy or busy then return if self then "Finish your current activity first." else who.." is busy right now." end
		if Trade.sessions and Trade.sessions[player] then return if self then "Finish your trade first." else who.." is trading." end
		local block=Data.Story.travelBlock(player) -- §51 / §53 travel guards: ships, seats, encounters
		if block then return if self then block else who.." cannot travel right now." end
		return nil
	end
	-- ServerStorage.IsleTravelGate (npc.server.lua: alive, not hurt, not in an expedition, §53 guards) when present.
	local function gate(player)
		local okFind,g=pcall(function() return ServerStorage:FindFirstChild("IsleTravelGate") end)
		if not okFind or not g then return nil end
		local okGate,verdict=pcall(g.Invoke,g,player)
		if not okGate then return "The Colosseum gate will not open right now." end
		return if verdict==true then nil elseif type(verdict)=="string" then verdict else "The Colosseum gate will not open right now."
	end
	local function near(a,b)
		local ra,rb=rootOf(a),rootOf(b)
		return ra~=nil and rb~=nil and (ra.Position-rb.Position).Magnitude<=DU.RANGE
	end
	-- Puts a player on solid ground: unseat, pivot facing `look`, mark server travel.
	local function land(player,at,look)
		local character=player.Character
		local root=rootOf(player)
		if not character or not root or not at then return false end
		pcall(function() local h=humanoidOf(player); if h then h.Sit=false end end)
		local cf=if look then CFrame.lookAt(at,Vector3.new(look.X,at.Y,look.Z)) else CFrame.new(at)
		local ok=pcall(function() character:PivotTo(cf) end)
		if ok then
			pcall(function() player:SetAttribute("FastTravelAt",os.clock()) end)
			pcall(function() root.AssemblyLinearVelocity=Vector3.zero end)
		end
		return ok
	end
	local FIGHT_ATTRS={"DuelFoe","DuelLive","DuelHp","DuelMaxHp","DuelFoeHp","DuelFoeMaxHp","DuelSlot"}
	local function clearAttrs(player)
		pcall(function()
			player:SetAttribute(DU.FLAG,"")
			for _,k in ipairs(FIGHT_ATTRS) do player:SetAttribute(k,nil) end
		end)
	end
	Duel.returnedAt={} -- [player] = os.clock() of the last return home (QC H1: no purse penalty right after)
	Duel.entry={}      -- [player] = {frac, walk}: health fraction and walk speed at entry (QC M3 / M6)
	-- QC H1: the stored origin counts only while archipelago ground (workspace.Islands;
	-- never a ship, a temporary model or a crew haven) lies within DU.RETURN_PROBE below it.
	local TEMP_ATTRS={"Temporary","VesselId","SailVessel","CrewHaven","Haven"}
	local function solidGround(pos)
		if typeof(pos)~="Vector3" then return nil end
		local okI,islands=pcall(function() return workspace:FindFirstChild("Islands") end)
		if not okI or not islands then return nil end
		local params=nil
		pcall(function()
			params=RaycastParams.new()
			params.FilterType=Enum.RaycastFilterType.Include
			params.FilterDescendantsInstances={islands}
		end)
		local ok,hit=pcall(function() return workspace:Raycast(pos+Vector3.new(0,3,0),Vector3.new(0,-(DU.RETURN_PROBE+3),0),params) end)
		if not ok or not hit or not hit.Instance then return nil end
		local part=hit.Instance
		local okD,inside=pcall(function() return part.Parent~=nil and part:IsDescendantOf(islands) end)
		if not okD or not inside then return nil end
		local node=part
		while node and node~=islands do
			for _,a in ipairs(TEMP_ATTRS) do
				local okA,v=pcall(function() return node:GetAttribute(a) end)
				if okA and v~=nil and v~=false and v~="" then return nil end
			end
			node=node.Parent
		end
		return hit.Position
	end
	-- Where a player goes when the stored origin is no longer safe: their own home
	-- landing (RespawnLocation, else the island centre's ground), else the Hub
	-- spawn anchor. nil: nothing safe was found (the caller respawns them).
	local function fallbackHome(player)
		local okS,spawn=pcall(function() return player.RespawnLocation end)
		if okS and spawn then
			local okP,at=pcall(function() return if spawn.Parent then spawn.Position+Vector3.new(0,spawn.Size.Y/2,0) else nil end)
			if okP and at then return at,"home" end
		end
		local c=player:GetAttribute("IslandCenter")
		if typeof(c)=="Vector3" then
			local g=solidGround(c+Vector3.new(0,DU.RETURN_PROBE-4,0))
			if g then return g,"home" end
		end
		local a=Trails.anchor and Trails.anchor("Spawn")
		if a then
			local okA,at=pcall(function() return a.CFrame.Position end)
			if okA and at then return at,"hub" end
		end
		return nil,nil
	end
	function Duel.destination(player,origin)
		local g=solidGround(origin)
		if g then return origin,"origin" end
		return fallbackHome(player)
	end
	-- QC L5: the duel's own health mirroring never counts as a hit (wardrobe, trade, duel gates).
	local function setHealth(pl,h,value)
		local before=QoL.hurtAt and QoL.hurtAt[pl]
		pcall(function() h.Health=value end)
		if QoL.hurtAt then QoL.hurtAt[pl]=before end
	end
	-- Mirrors the duel health onto the attributes (HUD) and the humanoid (bars).
	local function mirror(d)
		for _,pl in ipairs({d.a,d.b}) do
			local foe=other(d,pl)
			pcall(function()
				pl:SetAttribute("DuelHp",d.hp[pl]); pl:SetAttribute("DuelMaxHp",d.max[pl])
				pl:SetAttribute("DuelFoeHp",d.hp[foe]); pl:SetAttribute("DuelFoeMaxHp",d.max[foe])
				pl:SetAttribute("DuelLive",d.stage=="live")
			end)
			local h=humanoidOf(pl)
			if h and h.Health>0 and d.max[pl]>0 then setHealth(pl,h,math.max(1,h.MaxHealth*d.hp[pl]/d.max[pl])) end
		end
	end
	-- Back to where they stood (QC H1: only onto archipelago ground, else home / the
	-- Hub), with the health fraction and walk speed they had at entry (QC M3 / M6).
	local function sendHome(player,origin)
		clearAttrs(player)
		local entry=Duel.entry[player]
		Duel.entry[player]=nil
		if not player.Parent then return false end
		local h=humanoidOf(player)
		if not h or h.Health<=0 then return false end -- a fallen character respawns at home on its own
		Duel.returnedAt[player]=os.clock()
		local at,kind=Duel.destination(player,origin)
		local ok=false
		if at then ok=land(player,at+Vector3.new(0,if kind=="origin" then 0 else 3,0))
		else ok=pcall(function() player:LoadCharacter() end) end
		local frac=entry and entry.frac or 1
		setHealth(player,h,math.clamp(frac,0.01,1)*h.MaxHealth)
		if entry and entry.walk then pcall(function() h.WalkSpeed=entry.walk end) end
		if QoL.hurtAt then QoL.hurtAt[player]=nil end
		if ok then Duel.stats.returns+=1 end
		Duel.stats.lastReturn=kind or "respawn"
		return ok
	end
	-- Entry state for the exit restore.
	local function remember(player)
		local h=humanoidOf(player)
		local frac=1
		if h then
			local okF,f=pcall(function() return h.Health/math.max(1,h.MaxHealth) end)
			if okF and f==f then frac=math.clamp(f,0,1) end
		end
		Duel.entry[player]={frac=frac,walk=h and h.WalkSpeed or nil}
	end
	-- QC M6: a normalized duel walks at the template's speed while it runs.
	function Duel.walkSpeed(player)
		local d=Duel.fights[player]
		if d and d.stage~="done" and d.rules.normalized then return Progression.walkSpeed(DU.TEMPLATE.speed) end
		return nil
	end
	------------------------------------------------------------------------
	-- Rules screen.
	------------------------------------------------------------------------
	local function openSetup(a,b)
		local pa,pb=profiles[a],profiles[b]
		local okA,whyA=eligible(a,pa)
		local okB,whyB=eligible(b,pb)
		local s={a=a,b=b,rules=DU.cleanRules(nil),rev=1,accepted={},changedAt=os.clock(),touchedAt=os.clock(),
			eligible=okA and okB,why=whyA or whyB}
		if not s.eligible then s.rules.ranked=false end
		Duel.setups[a],Duel.setups[b]=s,s
		if Duel.requests[a] then Duel.requests[a][b]=nil end
		if Duel.requests[b] then Duel.requests[b][a]=nil end
		return s
	end
	local function endSetup(s,message,by)
		if s.closed then return end
		s.closed=true
		if Duel.setups[s.a]==s then Duel.setups[s.a]=nil end
		if Duel.setups[s.b]==s then Duel.setups[s.b]=nil end
		local until_=os.clock()+DU.CANCEL_COOLDOWN
		Duel.blocked[s.a.UserId..":"..s.b.UserId]=until_
		Duel.blocked[s.b.UserId..":"..s.a.UserId]=until_
		for _,pl in ipairs({s.a,s.b}) do if pl~=by and message then push(pl,message) end end
	end
	local function setupProblem(s)
		for _,pl in ipairs({s.a,s.b}) do
			if not pl.Parent or not profiles[pl] then return nameOf(pl).." left." end
			local why=blocker(pl,false)
			if why then return why end
		end
		if not near(s.a,s.b) then return "you walked too far apart." end
		return nil
	end
	------------------------------------------------------------------------
	-- Fights.
	------------------------------------------------------------------------
	local function promote(d)
		if d.stage=="countdown" and os.clock()>=d.liveAt then
			d.stage="live"
			mirror(d)
			for _,pl in ipairs({d.a,d.b}) do push(pl,"Fight!") end
		end
	end
	local function freeSlot()
		for i=1,DU.SLOTS do if not Duel.slots[i] then return i end end
		return nil
	end
	local function start(s)
		for _,pl in ipairs({s.a,s.b}) do
			local why=blocker(pl,false) or gate(pl)
			if why then return "Cannot start: "..why end
		end
		if not near(s.a,s.b) then return "Cannot start: you walked too far apart." end
		-- QC L6: both characters must be whole before anything changes.
		for _,pl in ipairs({s.a,s.b}) do
			if not rootOf(pl) or not humanoidOf(pl) then return "Cannot start: "..nameOf(pl).." is not ready." end
		end
		local slot=freeSlot()
		if not slot then return "All "..DU.SLOTS.." arenas are in use. Accept again in a moment." end
		Duel.seq+=1
		local now=os.clock()
		local d={id="D"..Duel.seq.."-"..os.time()%100000,a=s.a,b=s.b,slot=slot,rules=DU.cleanRules(s.rules),stage="countdown",
			at=now,liveAt=now+DU.COUNTDOWN,hp={},max={},def={},origin={},dealt={},hits={},air={},spectators={},warned={}}
		d.endsAt=d.liveAt+DU.FIGHT_SECONDS
		d.ranked=d.rules.ranked and s.eligible
		for side,pl in ipairs({s.a,s.b}) do
			local p=profiles[pl]
			local stats=Progression.computeStats(p,os.time())
			d.max[pl]=math.max(1,math.floor(if d.rules.normalized then DU.TEMPLATE.health else stats.health))
			d.hp[pl]=d.max[pl]
			d.def[pl]=if d.rules.normalized then DU.TEMPLATE.defense else stats.defense
			d.origin[pl]=rootOf(pl).Position
			d.dealt[pl]=0
			d.hits[pl]=0
			remember(pl)
			d.side=d.side or {}
			d.side[pl]=side
			-- No-prayer duels start with every prayer off (and Duel.locked keeps them off).
			if not d.rules.prayer and type(p.prayer)=="table" and type(p.prayer.active)=="table" and next(p.prayer.active) then
				p.prayer.active,p.prayer.credit,p.prayer.since={},{},nil
				pcall(Prayer.publish,pl,p)
			end
		end
		endSetup(s,nil,nil)
		Duel.blocked[s.a.UserId..":"..s.b.UserId],Duel.blocked[s.b.UserId..":"..s.a.UserId]=nil,nil
		Duel.slots[slot]=d
		Duel.fights[s.a],Duel.fights[s.b]=d,d
		local centre=v3(DU.slotCenter(slot))
		for side,pl in ipairs({s.a,s.b}) do
			pl:SetAttribute(DU.FLAG,d.id..":fighter")
			pl:SetAttribute("DuelFoe",other(d,pl).UserId)
			pl:SetAttribute("DuelSlot",slot)
			land(pl,v3(DU.spawnFor(slot,side))+Vector3.new(0,3,0),centre)
			if d.rules.normalized then local h=humanoidOf(pl); if h then pcall(function() h.WalkSpeed=Progression.walkSpeed(DU.TEMPLATE.speed) end) end end
		end
		mirror(d)
		return nil,d
	end
	-- Applies a result (winner nil = draw) and returns everyone home.
	local function finish(d,winner,how)
		if d.stage=="done" then return end
		local elapsed=math.max(0,os.clock()-d.liveAt)
		if d.stage~="live" then elapsed=0 end
		d.stage="done"
		local a,b=d.a,d.b
		local pa,pb=profiles[a],profiles[b]
		local note=""
		if how~="shutdown" and pa and pb then
			local ra,rb=record(a,pa),record(b,pb)
			local t=os.time()
			-- QC M1 / M7 (lead): who the result counts for.
			--   defeat (health to 0): both, whatever the time;
			--   forfeit / disconnect / down (a quit): always the quitter's loss; the
			--     winner gains only after DU.MIN_FIGHT s or DU.MIN_HITS landed blows,
			--     and never against an opponent with < DU.PROVISIONAL ranked games;
			--   timeout: both (a draw). Every case needs the hourly and the season
			--   pair caps on both journals. Shutdown: nobody.
			local base=d.ranked
			if base and not (DU.pairOk(ra.pairs[tostring(b.UserId)],t) and DU.pairOk(rb.pairs[tostring(a.UserId)],t)) then
				base=false; note=" (pair limit: "..DU.PAIR_CAP.." ranked duels per hour)"
			end
			if base and not (DU.seasonPairOk(ra,b.UserId) and DU.seasonPairOk(rb,a.UserId)) then
				base=false; note=" (season limit: "..DU.SEASON_PAIR_CAP.." ranked duels against one opponent)"
			end
			local counts={[a]=base,[b]=base}
			local quit=how=="forfeit" or how=="disconnect" or how=="down"
			if base and quit and winner then
				local loser=other(d,winner)
				local loserRec=if loser==a then ra else rb
				if not (elapsed>=DU.MIN_FIGHT or (d.hits[winner] or 0)>=DU.MIN_HITS) then
					counts[winner]=false; note=" (too short for ladder points)"
				elseif loserRec.games<DU.PROVISIONAL then
					counts[winner]=false; note=" (no points for a quit by a provisional opponent)"
				end
			end
			local ranked=counts[a] or counts[b]
			local sa=if winner==a then 1 elseif winner==b then 0 else 0.5
			local before={[a]=ra.rating,[b]=rb.rating}
			local deltas={}
			deltas[a]=DU.apply(ra,before[b],sa,counts[a],t,b.UserId,nameOf(b),how)
			deltas[b]=DU.apply(rb,before[a],1-sa,counts[b],t,a.UserId,nameOf(a),how)
			d.result={winner=winner,how=how,ranked=ranked,counts=counts,deltas=deltas,elapsed=elapsed}
			local s=season()
			Duel.seq+=1
			if counts[a] then Duel.dirty[a.UserId]={season=s,rating=ra.rating,seq=Duel.seq} end
			if counts[b] then Duel.dirty[b.UserId]={season=s,rating=rb.rating,seq=Duel.seq} end
			for _,pl in ipairs({a,b}) do
				local foe=other(d,pl)
				local head=if winner==pl then "Victory over " elseif winner==foe then "Defeat by " else "Draw with "
				local why=if how=="forfeit" then (if winner==pl then " (forfeit)" else " (you forfeited)")
					elseif how=="disconnect" then " (they left)" elseif how=="timeout" then " (time ran out)" elseif how=="down" then " (fell)" else ""
				local points=if counts[pl] then string.format("  ·  %+d ladder points",deltas[pl]) elseif d.ranked then "  ·  no ladder points"..note else "  ·  friendly"
				d.result[pl]=head..nameOf(foe)..why..points.."."
			end
		elseif how=="shutdown" then
			d.result={how="shutdown"}
		end
		if Duel.slots[d.slot]==d then Duel.slots[d.slot]=nil end
		for _,pl in ipairs({a,b}) do
			if Duel.fights[pl]==d then Duel.fights[pl]=nil end
			sendHome(pl,d.origin[pl])
		end
		for spectator in pairs(d.spectators) do
			Duel.watching[spectator]=nil
			sendHome(spectator,d.spectators[spectator].origin)
			push(spectator,"The duel is over: back to where you stood.")
		end
		d.spectators={}
		for _,pl in ipairs({a,b}) do
			push(pl,if d.result and d.result[pl] then d.result[pl] else "The duel ended with no result (the island is closing).")
		end
	end
	Duel.finish=finish
	------------------------------------------------------------------------
	-- Bridge: combat.server.lua asks before a PvP blow and reports it.
	------------------------------------------------------------------------
	local STYLE_OK={melee=true,ranged=true,magic=true}
	function Duel.bridge(op,player,payload)
		local d=Duel.fights[player]
		if not d or d.stage=="done" then return {ok=false,reason="duel"} end
		promote(d)
		if d.stage~="live" then return {ok=false,reason="countdown"} end
		local victim=other(d,player)
		if type(payload.victim)~="number" or payload.victim~=victim.UserId or Duel.fights[victim]~=d then return {ok=false,reason="target"} end
		local style=payload.style
		if not STYLE_OK[style] or not DU.styleAllowed(d.rules,style) then return {ok=false,reason="rules"} end
		if not alive(player) or not alive(victim) then return {ok=false,reason="target"} end
		local ra,rv=rootOf(player),rootOf(victim)
		if not ra or not rv or not DU.onFloor(d.slot,ra.Position) or not DU.onFloor(d.slot,rv.Position) then return {ok=false,reason="arena"} end
		-- QC M2: no blows from a fighter airborne for more than DU.AIR_LIMIT seconds.
		local h=humanoidOf(player)
		local okAir,inAir=pcall(function() return tostring(h.FloorMaterial)=="Enum.Material.Air" end)
		if okAir and inAir then
			d.air[player]=d.air[player] or os.clock()
			if os.clock()-d.air[player]>DU.AIR_LIMIT then return {ok=false,reason="arena"} end
		else
			d.air[player]=nil
		end
		if op=="duelCheck" then return {ok=true,defense=d.def[victim],level=level(profiles[victim] and profiles[victim].xp.Combat or 0),normalized=d.rules.normalized==true} end
		local raw
		if d.rules.normalized then raw=DU.normalRaw(style,payload.crit==true)
		else
			raw=tonumber(payload.raw) or 0
			if raw~=raw then raw=0 end
		end
		local protect=nil
		if d.rules.prayer then
			local pv=profiles[victim]
			local pc=pv and Prayer.combat(pv)
			protect=pc and pc.protect
		end
		local amount=DU.hitDamage(raw,style,d.def[victim],protect,d.max[victim])
		if amount<=0 then return {ok=true,amount=0,hp=d.hp[victim],max=d.max[victim]} end
		amount=math.min(amount,d.hp[victim])
		d.hp[victim]-=amount
		d.dealt[player]+=amount
		d.hits[player]+=1
		mirror(d)
		local ended=false
		if d.hp[victim]<=0 then finish(d,player,"defeat"); ended=true end
		return {ok=true,amount=amount,hp=d.hp[victim],max=d.max[victim],ended=ended}
	end
	-- Fighters and spectators take no damage from anything but the duel.
	function Duel.shielded(player) return Duel.fights[player]~=nil or Duel.watching[player]~=nil end
	-- Bridge "stats" for a fighter: the normalized sheet, no lifesteal, prayer only with the rule.
	function Duel.adjustStats(player,reply)
		local d=Duel.fights[player]
		if not d or type(reply)~="table" then return reply end
		reply.stats=if d.rules.normalized then table.clone(DU.TEMPLATE) else table.clone(reply.stats)
		reply.stats.lifesteal=0
		-- QC L7: offence / defence / mana prayers never apply in PvP; protection is
		-- applied by Duel.bridge itself (DU.PRAYER_PROTECT) when the prayer rule is on.
		reply.prayer=nil
		reply.mastery=nil
		return reply
	end
	-- A character that falls inside the Colosseum loses the duel (spectators just
	-- go home); never the §29 purse penalty: no item or coin loss on death.
	function Duel.died(player)
		local d=Duel.fights[player]
		if d and d.stage~="done" then
			task.defer(function() finish(d,other(d,player),"down") end)
			return true
		end
		local w=Duel.watching[player]
		if w then
			w.spectators[player]=nil
			Duel.watching[player]=nil
			clearAttrs(player)
			Duel.entry[player]=nil
			return true
		end
		-- QC H1: a death right after the return home (a bad landing) costs nothing either.
		local back=Duel.returnedAt[player]
		if back and os.clock()-back<=DU.RETURN_GRACE then return true end
		return false
	end
	------------------------------------------------------------------------
	-- The Colosseum lock: inside, only duel verbs (and the allowed supplies).
	------------------------------------------------------------------------
	local FREE={snapshot=true,satchelMove=true,satchelSort=true,priceCheck=true,autocast=true}
	local function eat(player,p,d,item)
		local def=validId(item) and Data.Items[item]
		if not def or def.kind~="consumable" then return "Choose food." end
		if def.buff then return "Potions and buffs are not allowed in the Colosseum." end
		if not def.heal then return "Only food heals in a duel." end
		if not d.rules.food then return "Food is off in this duel." end
		if d.stage~="live" then return "Wait for the fight to begin." end
		if (p.items[item] or 0)<1 then return "You have no "..def.name.."." end
		if d.hp[player]>=d.max[player] then return "Already at full health." end
		if os.time()<(p.mealReadyAt or 0) then return "Wait "..(p.mealReadyAt-os.time()).." seconds before eating again." end
		spend(p,{[item]=1})
		if def.recovery then p.mealReadyAt=os.time()+def.recovery end
		local healed=math.min(def.heal,d.max[player]-d.hp[player])
		d.hp[player]+=healed
		mirror(d)
		return def.name.." restored "..healed.." health."
	end
	function Duel.locked(player,p,verb,item,prompt)
		local d=Duel.fights[player]
		local w=Duel.watching[player]
		if not d and not w then return nil end
		if d then promote(d) end
		if prompt then return "Not from inside the Colosseum." end
		if Duel.verbs[verb] or FREE[verb] then return nil end
		if w then return "You are watching a duel: leave the stands first." end
		if verb=="prayerOff" then return nil end
		if verb=="prayer" or verb=="prayerQuick" or verb=="prayerQuickToggle" then
			return if d.rules.prayer then nil else "Prayer is off in this duel."
		end
		if verb=="consume" then
			if Prayer.isRestore(item) then return if d.rules.prayer then nil else "Prayer is off in this duel." end
			return eat(player,p,d,item)
		end
		return "You are in a duel: forfeit to leave the arena."
	end
	------------------------------------------------------------------------
	-- Spectators.
	------------------------------------------------------------------------
	local function spectate(player,p,target)
		local d=target and Duel.fights[target]
		if not d or d.stage=="done" then return "That player is not fighting right now." end
		if Duel.fights[player] or Duel.watching[player] then return "You are already in the Colosseum." end
		if Duel.setups[player] then return "Finish or cancel your duel rules first." end
		if preview[player] then return "Spectating needs a saved journal (this is a practice session)." end
		if not alive(player) then return "You cannot travel while down." end
		local hurt=QoL.hurtAt and QoL.hurtAt[player]
		if hurt and os.clock()-hurt<DU.COMBAT_GRACE then return "You are in combat. Catch your breath first." end
		local okBusy,busy=pcall(DU.busyAttr,function(k) return player:GetAttribute(k) end)
		if not okBusy or busy then return "Finish your current activity first." end
		if Trade.sessions and Trade.sessions[player] then return "Finish your trade first." end
		local block=Data.Story.travelBlock(player) or gate(player)
		if block then return block end
		local used={}
		local n=0
		for _,seat in pairs(d.spectators) do used[seat.k]=true; n+=1 end
		if n>=DU.SPECTATE_MAX then return "The stands are full." end
		local k=1
		while used[k] do k+=1 end
		local allowed,wait=bucket(player,"req")
		if not allowed then return "Too many requests. Try again in "..wait.."s." end
		local root=rootOf(player)
		if not root then return "You cannot travel right now." end
		remember(player)
		d.spectators[player]={k=k,origin=root.Position}
		Duel.watching[player]=d
		player:SetAttribute(DU.FLAG,d.id..":spectator")
		land(player,v3(DU.galleryFor(d.slot,k))+Vector3.new(0,3,0),v3(DU.slotCenter(d.slot)))
		return "Watching "..nameOf(d.a).." vs "..nameOf(d.b)..". Leave the stands any time."
	end
	local function unwatch(player)
		local d=Duel.watching[player]
		if not d then return false end
		local seat=d.spectators[player]
		d.spectators[player]=nil
		Duel.watching[player]=nil
		sendHome(player,seat and seat.origin)
		return true
	end
	------------------------------------------------------------------------
	-- Leaderboard: OrderedDataStore per season, throttled writes and cached reads.
	------------------------------------------------------------------------
	local function boardStore(s)
		local ok,store=pcall(function() return game:GetService("DataStoreService"):GetOrderedDataStore(DU.boardName(s)) end)
		return if ok then store else nil
	end
	-- Writes at most DU.BOARD.PER_FLUSH entries, each player at most once per DU.BOARD.PLAYER_GAP.
	-- QC M4 / L4: take a snapshot of at most DU.BOARD.PER_FLUSH entries (each player
	-- at most once per DU.BOARD.PLAYER_GAP unless `only` / `force`), then write them in
	-- one spawned writer while an in-flight guard stops a second flush. A write is
	-- skipped when a newer entry for that player was queued meanwhile; a failed
	-- write is requeued unless a newer one exists. Returns the number taken.
	Duel.flushing=false
	function Duel.flushBoard(force,only)
		if Duel.flushing then return 0 end
		Duel.flushedAt=os.clock()
		local now=os.clock()
		local batch={}
		for uid,entry in pairs(Duel.dirty) do
			if #batch>=DU.BOARD.PER_FLUSH then break end
			if (only==nil or only==uid) and (force or now-(Duel.wroteAt[uid] or -math.huge)>=DU.BOARD.PLAYER_GAP) then
				table.insert(batch,{uid=uid,entry=entry})
			end
		end
		if #batch==0 then return 0 end
		for _,job in ipairs(batch) do Duel.dirty[job.uid]=nil; Duel.wroteAt[job.uid]=now end
		Duel.flushing=true
		task.spawn(function()
			for _,job in ipairs(batch) do
				local uid,entry=job.uid,job.entry
				local newer=Duel.dirty[uid]
				if not (newer and (newer.seq or 0)>(entry.seq or 0)) then
					local store=boardStore(entry.season)
					local ok=store~=nil and pcall(function() store:SetAsync(tostring(uid),math.floor(entry.rating)) end)
					Duel.stats.boardWrites+=1
					if not ok and not Duel.dirty[uid] then Duel.dirty[uid]=entry end -- retried after the gap
				end
			end
			Duel.flushing=false
		end)
		return #batch
	end
	-- Reads the top DU.BOARD.SIZE at most once per DU.BOARD.CACHE seconds per server.
	function Duel.refreshBoard()
		local s=season()
		if Duel.board.loading then return Duel.board end
		if Duel.board.season==s and os.clock()-Duel.board.at<DU.BOARD.CACHE then return Duel.board end
		Duel.board.loading=true
		local rows={}
		local store=boardStore(s)
		if store then
			pcall(function()
				local pages=store:GetSortedAsync(false,DU.BOARD.SIZE)
				for i,e in ipairs(pages:GetCurrentPage()) do
					local uid=tonumber(e.key)
					if uid and i<=DU.BOARD.SIZE then table.insert(rows,{rank=i,uid=uid,rating=math.floor(tonumber(e.value) or 0)}) end
				end
			end)
			Duel.stats.boardReads+=1
		end
		Duel.board={season=s,at=os.clock(),rows=rows}
		return Duel.board
	end
	------------------------------------------------------------------------
	-- Housekeeping: expiry, the rules screen, countdowns, timeouts, bounds.
	------------------------------------------------------------------------
	function Duel.tick()
		local now=os.clock()
		for target,box in pairs(Duel.requests) do
			for from,expires in pairs(box) do if now>expires or not from.Parent then box[from]=nil end end
			if not next(box) or not target.Parent then Duel.requests[target]=nil end
		end
		for key,untilAt in pairs(Duel.blocked) do if now>untilAt then Duel.blocked[key]=nil end end
		for id,b in pairs(Duel.buckets) do
			local newest=-math.huge
			for _,t in pairs(b) do newest=math.max(newest,t.at) end
			if now-newest>600 then Duel.buckets[id]=nil end
		end
		local seen={}
		for _,s in pairs(Duel.setups) do
			if not seen[s] then
				seen[s]=true
				local why=setupProblem(s)
				if why then endSetup(s,"Duel cancelled: "..why,nil)
				elseif now-s.touchedAt>DU.SETUP_IDLE then endSetup(s,"Duel rules closed (idle).",nil) end
			end
		end
		for slot=1,DU.SLOTS do
			local d=Duel.slots[slot]
			if d and d.stage~="done" then
				promote(d)
				for side,pl in ipairs({d.a,d.b}) do
					if d.stage~="done" and pl.Parent then
						if not alive(pl) then finish(d,other(d,pl),"down")
						else
							local root=rootOf(pl)
							if root and not DU.onFloor(slot,root.Position) then
								land(pl,v3(DU.spawnFor(slot,side))+Vector3.new(0,3,0),v3(DU.slotCenter(slot)))
								push(pl,"Stay inside the arena.")
							end
						end
					end
				end
				if d.stage=="live" and now>=d.endsAt then finish(d,nil,"timeout") end
				for spectator,seat in pairs(d.spectators) do
					local root=rootOf(spectator)
					if not spectator.Parent then d.spectators[spectator]=nil; Duel.watching[spectator]=nil
					elseif root and not DU.inStands(slot,root.Position) then
						land(spectator,v3(DU.galleryFor(slot,seat.k))+Vector3.new(0,3,0),v3(DU.slotCenter(slot)))
					end
				end
			end
		end
		if now-Duel.flushedAt>=DU.BOARD.FLUSH and next(Duel.dirty) then Duel.flushBoard() end
		-- QC L4: write times past the gap and stale return marks are pruned.
		for uid,at in pairs(Duel.wroteAt) do if now-at>=DU.BOARD.PLAYER_GAP then Duel.wroteAt[uid]=nil end end
		for pl,at in pairs(Duel.returnedAt) do if now-at>DU.RETURN_GRACE then Duel.returnedAt[pl]=nil end end
	end
	-- Disconnect = forfeit (settled while the journal is still live, before the final save).
	function Duel.depart(player)
		Duel.closing[player]=true
		local d=Duel.fights[player]
		if d and d.stage~="done" then finish(d,other(d,player),"disconnect") end
		-- QC L4: the leaver's board entry is written now (their journal is about to go).
		if Duel.dirty[player.UserId] then pcall(Duel.flushBoard,true,player.UserId) end
		unwatch(player)
		local s=Duel.setups[player]
		if s then endSetup(s,"Duel cancelled: "..nameOf(player).." left.",player) end
		Duel.requests[player]=nil
		for _,box in pairs(Duel.requests) do box[player]=nil end
	end
	function Duel.forget(player)
		Duel.requests[player]=nil
		for _,box in pairs(Duel.requests) do box[player]=nil end
		Duel.wantBoard[player],Duel.closing[player]=nil,nil
		local s=Duel.setups[player]
		if s then endSetup(s,nil,player) end
		Duel.setups[player]=nil
		local d=Duel.fights[player]
		if d and d.stage~="done" then finish(d,other(d,player),"disconnect") end
		Duel.fights[player]=nil
		local w=Duel.watching[player]
		if w then w.spectators[player]=nil end
		Duel.watching[player]=nil
	end
	-- Shutdown: every fight ends with no result (no ladder change) and everyone goes home.
	function Duel.drain()
		Duel.shuttingDown=true
		for slot=1,DU.SLOTS do
			local d=Duel.slots[slot]
			if d then finish(d,nil,"shutdown") end
		end
		local seen={}
		for _,s in pairs(Duel.setups) do if not seen[s] then seen[s]=true; endSetup(s,"Duel cancelled: the island is closing.",nil) end end
		-- QC M4 / L4: one spawned flush, ignoring the per-player gap; shutdown never waits on it.
		Duel.flushing=false
		pcall(Duel.flushBoard,true)
	end
	------------------------------------------------------------------------
	-- Snapshot (snapshot.duel).
	------------------------------------------------------------------------
	function Duel.publish(player,p)
		local rec=record(player,p)
		local tier=rec.title and DU.TierById[rec.title]
		pcall(function()
			player:SetAttribute("DuelTitle",if tier then tier.title else "")
			player:SetAttribute("DuelBanner",if tier then tier.banner else "")
		end)
	end
	function Duel.state(player,p)
		local now=os.clock()
		local rec=record(player,p)
		Duel.publish(player,p)
		local ok,why=eligible(player,p)
		local s=season()
		local projected=DU.tierFor(rec.rating,rec.games)
		local out={opted=type(p.settings)=="table" and p.settings[DU.SETTING]==true,range=DU.RANGE,season=s,seasonEndsIn=math.max(0,DU.seasonEnds(s)-os.time()),
			rating=rec.rating,games=rec.games,wins=rec.wins,losses=rec.losses,draws=rec.draws,peak=rec.peak,provisional=rec.games<DU.PROVISIONAL,
			tier=projected and projected.id or nil,rewards=deepCopy(rec.rewards),title=rec.title,recent=deepCopy(rec.recent),
			eligible=ok,why=why,incoming={},outgoing={},live={}}
		for from,expires in pairs(Duel.requests[player] or {}) do
			if now<=expires and from.Parent then table.insert(out.incoming,{uid=from.UserId,name=nameOf(from),expiresIn=math.ceil(expires-now)}) end
		end
		for target,box in pairs(Duel.requests) do
			local expires=box[player]
			if expires and now<=expires then table.insert(out.outgoing,{uid=target.UserId,name=nameOf(target),expiresIn=math.ceil(expires-now)}) end
		end
		local st=Duel.setups[player]
		if st and not st.closed then
			local them=other(st,player)
			out.setup={partner={uid=them.UserId,name=nameOf(them)},rules=table.clone(st.rules),rev=st.rev,
				accepted={me=st.accepted[player]==true,them=st.accepted[them]==true},readyIn=math.max(0,math.ceil(st.changedAt+DU.ACCEPT_DELAY-now)),
				rankedAllowed=st.eligible,why=st.why,text=DU.describeRules(st.rules)}
		end
		local d=Duel.fights[player]
		if d and d.stage~="done" then
			promote(d)
			local foe=other(d,player)
			out.fight={id=d.id,slot=d.slot,stage=d.stage,partner={uid=foe.UserId,name=nameOf(foe)},rules=table.clone(d.rules),text=DU.describeRules(d.rules),
				ranked=d.ranked,liveIn=math.max(0,math.ceil(d.liveAt-now)),endsIn=math.max(0,math.ceil(d.endsAt-now)),
				hp=d.hp[player],max=d.max[player],foeHp=d.hp[foe],foeMax=d.max[foe]}
		end
		local w=Duel.watching[player]
		if w and w.stage~="done" then
			out.watching={id=w.id,a={uid=w.a.UserId,name=nameOf(w.a),hp=w.hp[w.a],max=w.max[w.a]},b={uid=w.b.UserId,name=nameOf(w.b),hp=w.hp[w.b],max=w.max[w.b]},
				stage=w.stage,endsIn=math.max(0,math.ceil(w.endsAt-now)),text=DU.describeRules(w.rules)}
		end
		for slot=1,DU.SLOTS do
			local f=Duel.slots[slot]
			if f and f.stage~="done" then table.insert(out.live,{slot=slot,a={uid=f.a.UserId,name=nameOf(f.a)},b={uid=f.b.UserId,name=nameOf(f.b)},stage=f.stage}) end
		end
		if Duel.wantBoard[player] then
			Duel.wantBoard[player]=nil
			local b=Duel.board
			out.board={season=b.season,age=math.floor(now-b.at),rows=deepCopy(b.rows)}
		end
		return out
	end
	------------------------------------------------------------------------
	-- Verbs.
	------------------------------------------------------------------------
	local function startable(player,target)
		if target==player then return "You cannot duel yourself." end
		local why=blocker(player,true) or blocker(target,false)
		if why then return why end
		if Duel.setups[player] then return "You are already setting up a duel. Finish or cancel it first." end
		if Duel.setups[target] then return nameOf(target).." is already setting up a duel." end
		if not near(player,target) then return "Get closer to "..nameOf(target).." (within "..DU.RANGE.." studs) to duel." end
		return nil
	end
	local STARTS={duelRequest=true,duelAccept=true,duelReady=true,duelSpectate=true}
	function Duel.action(player,p,verb,item)
		record(player,p)
		if (Duel.shuttingDown or Duel.closing[player]) and STARTS[verb] then return "The Colosseum is closing." end
		if verb=="duelLadder" then
			Duel.refreshBoard()
			Duel.wantBoard[player]=true
			return ""
		end
		if verb=="duelTitle" then
			local rec=record(player,p)
			if item=="none" or item=="" or item==nil then rec.title=nil; Duel.publish(player,p) return "Season title hidden." end
			if not DU.TierById[item] or not DU.owns(rec,item) then return "Earn that title in a season first." end
			rec.title=item
			Duel.publish(player,p)
			return "Wearing the title "..DU.TierById[item].title.."."
		end
		if verb=="duelSpectate" then
			local id=DU.whole(item,1,1e15)
			return spectate(player,p,id and playerById(id))
		end
		if verb=="duelLeave" then
			if unwatch(player) then return "You leave the stands." end
			return if Duel.fights[player] then "Forfeit to leave the arena." else "You are not in the stands."
		end
		if verb=="duelForfeit" then
			local d=Duel.fights[player]
			if not d or d.stage=="done" then return "You are not duelling." end
			finish(d,other(d,player),"forfeit")
			return ""
		end
		if verb=="duelRequest" or verb=="duelAccept" or verb=="duelDecline" then
			local id=DU.whole(item,1,1e15)
			local target=id and playerById(id)
			if not target or not profiles[target] then return "That player is not on this island." end
			local box=Duel.requests[player]
			local asked=box and box[target]
			if asked and os.clock()>asked then box[target]=nil; asked=nil end
			if verb=="duelDecline" then
				if not asked then return "No duel challenge from "..nameOf(target).."." end
				box[target]=nil
				Duel.blocked[target.UserId..":"..player.UserId]=os.clock()+DU.DECLINE_COOLDOWN
				push(target,nameOf(player).." declined your duel challenge.")
				return "Declined "..nameOf(target).."'s challenge."
			end
			if verb=="duelAccept" then
				if not asked then return "That challenge has expired. Ask "..nameOf(target).." to send another." end
				local why=startable(player,target)
				if why then return why end
				local allowed,wait=bucket(player,"req")
				if not allowed then return "Too many duel requests. Try again in "..wait.."s." end
				openSetup(target,player)
				push(target,nameOf(player).." accepted your duel challenge. Choose the rules.")
				return "Duel with "..nameOf(target)..": choose the rules, then Accept."
			end
			local blockedUntil=Duel.blocked[player.UserId..":"..target.UserId]
			if blockedUntil and os.clock()<blockedUntil then
				return "Wait "..math.ceil(blockedUntil-os.clock()).."s before challenging "..nameOf(target).." again."
			end
			local why=startable(player,target)
			if why then return why end
			local tbox=Duel.requests[target]
			if tbox and tbox[player] and os.clock()<=tbox[player] then return "Your challenge to "..nameOf(target).." is still waiting." end
			local allowed,wait=bucket(player,"req")
			if not allowed then return "Too many duel requests. Try again in "..wait.."s." end
			if asked then
				openSetup(target,player)
				push(target,nameOf(player).." accepted your duel challenge. Choose the rules.")
				return "Duel with "..nameOf(target)..": choose the rules, then Accept."
			end
			tbox=tbox or {}
			Duel.requests[target]=tbox
			tbox[player]=os.clock()+DU.REQUEST_TTL
			push(target,nameOf(player).." challenges you to a duel (no stakes).")
			return "Duel challenge sent to "..nameOf(target).."."
		end
		local s=Duel.setups[player]
		if verb=="duelCancel" then
			if Duel.fights[player] then return "Use Forfeit to leave a fight." end
			if s then
				endSetup(s,"Duel cancelled by "..nameOf(player)..".",player)
				return "Duel cancelled."
			end
			local withdrawn=false
			for target,box in pairs(Duel.requests) do
				if box[player] then box[player]=nil; withdrawn=true; push(target,"") end
			end
			return if withdrawn then "Duel challenge withdrawn." else "You have no duel to cancel."
		end
		if not s or s.closed then return "You are not setting up a duel." end
		local them=other(s,player)
		local problem=setupProblem(s)
		if problem then endSetup(s,"Duel cancelled: "..problem,player); return "Duel cancelled: "..problem end
		s.touchedAt=os.clock()
		if verb=="duelRule" then
			local allowed,wait=bucket(player,"edit")
			if not allowed then return "Slow down: try again in "..wait.."s." end
			local key,value=DU.parseRule(item)
			if not key then return "Unknown duel rule." end
			if key=="ranked" and value==true and not s.eligible then return "This duel can only be friendly: "..tostring(s.why).."." end
			if s.rules[key]==value then return "" end
			s.rules[key]=value
			s.rev+=1
			s.accepted={}
			s.changedAt=os.clock()
			push(them,nameOf(player).." changed the rules: "..DU.describeRules(s.rules)..". Both accepts were reset.")
			return "Rules: "..DU.describeRules(s.rules).."."
		end
		if verb=="duelReady" then
			local rev=DU.whole(item,1,1e9)
			if rev~=s.rev then return "The rules changed. Review them again before accepting." end
			local now=os.clock()
			if now<s.changedAt+DU.ACCEPT_DELAY then return "The rules just changed. Check them, then accept in "..math.ceil(s.changedAt+DU.ACCEPT_DELAY-now).."s." end
			s.accepted[player]=true
			if not s.accepted[them] then
				push(them,nameOf(player).." accepted the rules.")
				return "Accepted. Waiting for "..nameOf(them).."."
			end
			local why,d=start(s)
			if why then
				s.accepted={}
				push(them,why)
				return why
			end
			push(them,"To the Sky Colosseum! The fight begins in "..DU.COUNTDOWN.."s.")
			return "To the Sky Colosseum! The fight begins in "..DU.COUNTDOWN.."s ("..DU.describeRules(d.rules)..")."
		end
		return "Unknown duel action."
	end
	-- Server-only inspection (verify-duels; never replicated). QC L8: only in Studio or
	-- under the test harness (__IsleDuelTest), never on a live server.
	local okStudio,studio=pcall(function() return RunService:IsStudio() end)
	if (okStudio and studio) or __IsleDuelTest==true then
		local debug=Instance.new("BindableFunction")
		debug.Name="IsleDuelDebug"
		debug.OnInvoke=function(op,player)
			if op=="stats" then
				local fights,slots,watching=0,0,0
				for _ in pairs(Duel.fights) do fights+=1 end
				for _ in pairs(Duel.slots) do slots+=1 end
				for _ in pairs(Duel.watching) do watching+=1 end
				local dirty=0
				for _ in pairs(Duel.dirty) do dirty+=1 end
				return {fights=fights,slots=slots,watching=watching,dirty=dirty,boardWrites=Duel.stats.boardWrites,boardReads=Duel.stats.boardReads,returns=Duel.stats.returns}
			elseif op=="fight" then
				local d=Duel.fights[player]
				return d and {id=d.id,slot=d.slot,stage=d.stage,hp=d.hp[player],max=d.max[player],liveAt=d.liveAt,endsAt=d.endsAt,ranked=d.ranked}
			elseif op=="flush" then
				return Duel.flushBoard()
			elseif op=="markDirty" then
				for i=1,math.clamp(tonumber(player) or 0,0,100) do Duel.dirty[900000+i]={season=season(),rating=DU.START+i,seq=0} end
				return true
			elseif op=="dirty" and type(player)=="table" then
			Duel.dirty[player.uid]={season=season(),rating=player.rating,seq=player.seq}
			return true
		elseif op=="isDirty" then
			local e=Duel.dirty[player]
			return e and {rating=e.rating,seq=e.seq}
		elseif op=="wroteAt" then
				local n=0
				for _ in pairs(Duel.wroteAt) do n+=1 end
				return n
			elseif op=="lastReturn" then
				return Duel.stats.lastReturn
			elseif op=="flushing" then
				return Duel.flushing
			end
			return nil
		end
		debug.Parent=ServerStorage
	end
	task.spawn(function()
		while task.wait(1) do pcall(Duel.tick) end
	end)
end
-- <<< END Sky Colosseum <<<
------------------------------------------------------------------------------

------------------------------------------------------------------------------
-- >>> BEGIN Runebinding (Runebinding team; docs/DEPTH-CONTRACT.md §49) >>>
-- Rules and data: Data.Runebinding (shared/GameData.lua). Verbs (IsleAction):
--   rbIntro                 the Runebinder teaches you (p.rbIntro; opens the Shardhollow)
--   rbGate        (prompt)  the Shardgate on Compass Quay -> the Shardhollow
--   rbWaygate     (prompt)  the Shardhollow Waygate: opens the altar picker (attribute RuneWaygate)
--   rbTravel <altar>        from the picker, within RB.WAYGATE_RANGE of the Waygate
--   rbTravel Field|Quay (prompt) back to the Shardhollow (altars) / to Compass Quay (the field)
--   runeAltar <altar> (prompt) bind the shards the altar binds (satchel + pouches), or the
--                          chosen combination (rbCombo) at its altar while you carry its input rune
--   rbCombo <combo>|none|lucent|aether  at the Runebinder: the combination to bind; whether it may spend Lucent
--   pouchRepair             at the Runebinder: mend worn pouches (1 Astral Rune each, else RB.REPAIR_COINS)
--   riftJoin / riftShape / riftCharge <portal> (prompts), riftLeave, riftBuy <item> (at the Runebinder)
-- Shard outcrops are §42 struck nodes (StrikeKind "shard", ShardKind <shard id>);
-- Rift fragment heaps are StrikeKind "riftFragment". Shards fill the satchel
-- (RB.SATCHEL) then the pouches (p.runebinding.pouch); a full carry refuses
-- the strike before any damage. Pouches wear once per trip: a bind that empties
-- pouches which received shards since the last wear (p.runebinding.filled).
-- The Glyph Rift runs on os.clock (Rift.tick: a 1 s loop, and lazily on every
-- rift verb and snapshot); round state is session-only; rewards go to members
-- present and active at the end with at least RB.Rift.MIN_CONTRIB. A shutdown
-- (Runebinding.drain, BindToClose) settles a running round as a loss. Fails
-- closed: a missing anchor or travel gate refuses the action.
-- Published: workspace GlyphRift "phase:secondsLeft:power:goal:low,high:members:round",
-- player attributes RiftState "frags:essence:contrib" (members), RuneBind
-- "seq:altar:runes" (VFX for every client), RuneWaygate "<seq>" (picker).
------------------------------------------------------------------------------
do
	local RB=Data.Runebinding
	local R=RB.Rift
	local ANCHOR_RETRY=10
	local function lvl(p) return level(p.xp.Runebinding) end
	local function setWorld(key,value)
		pcall(function() if workspace:GetAttribute(key)~=value then workspace:SetAttribute(key,value) end end)
	end
	local function push(player,message)
		if player and player.Parent and profiles[player] then update:FireClient(player,snapshot(player,message)) end
	end
	local function rootOf(player)
		local character=player.Character
		return character and character:FindFirstChild("HumanoidRootPart")
	end
	function Runebinding.migrate(p)
		p.runebinding=RB.migrate(p.runebinding)
		for _,flag in ipairs({"rbIntro","rbMined","rbBound","rbCombo","rbRiftWin"}) do
			if p[flag]~=nil and p[flag]~=true then p[flag]=nil end
		end
	end
	local function journal(p)
		if type(p.runebinding)~="table" or p.runebinding.v~=RB.VERSION then Runebinding.migrate(p) end
		return p.runebinding
	end
	-- Anchors: altars live under Workspace.Islands (Trails.anchor); the
	-- Shardhollow is its own model under Workspace.AetherIsles. Hits are kept
	-- while parented; misses are cached for ANCHOR_RETRY s (QC L1).
	Runebinding.anchors={}
	function Runebinding.anchor(name)
		local hit=Trails.anchor(name)
		if hit then return hit end
		local now=os.clock()
		local cached=Runebinding.anchors[name]
		if cached then
			if cached.part and cached.part.Parent then return cached.part end
			if not cached.part and now<cached.retry then return nil end
		end
		local ok,found=pcall(function()
			local root=workspace:FindFirstChild("AetherIsles")
			local field=root and root:FindFirstChild(RB.FIELD)
			return field and field:FindFirstChild("Anchor_"..name,true)
		end)
		found=if ok then found else nil
		Runebinding.anchors[name]={part=found,retry=now+ANCHOR_RETRY}
		return found
	end
	-- true inside `range` of the anchor; false when away OR the anchor is missing (QC L1: fail closed).
	local function near(player,name,range)
		local a=Runebinding.anchor(name)
		local root=rootOf(player)
		if not a or not root then return false end
		local okPos,at=pcall(function() return a.CFrame.Position end)
		if not okPos then return false end
		return (root.Position-at).Magnitude<=range
	end
	local function atMentor(player) return near(player,"NPC_"..RB.MENTOR,RB.MENTOR_RANGE) end
	local AWAY="Speak to the Runebinder on Compass Quay."
	local function gesture(player,altar,runes)
		Runebinding.gseq[player]=(Runebinding.gseq[player] or 0)+1
		player:SetAttribute("RuneBind",Runebinding.gseq[player]..":"..altar..":"..runes)
	end

	-- Carrying shards --------------------------------------------------------------
	function Runebinding.capacity(p)
		local c=journal(p)
		return RB.pouchCapacity(p.items,lvl(p),c.wear)
	end
	function Runebinding.room(p)
		local c=journal(p)
		return math.max(0,RB.SATCHEL-RB.shardsCarried(p.items))+math.max(0,Runebinding.capacity(p)-RB.pouchHeld(c.pouch))
	end
	-- Adds up to n shards: the satchel first, then the pouches. Returns satchel, pouched.
	function Runebinding.addShards(p,id,n)
		local c=journal(p)
		local toSatchel=math.min(n,math.max(0,RB.SATCHEL-RB.shardsCarried(p.items)))
		local toPouch=math.min(n-toSatchel,math.max(0,Runebinding.capacity(p)-RB.pouchHeld(c.pouch)))
		if toSatchel>0 then pickup(p,id,toSatchel) end
		if toPouch>0 then
			c.pouch[id]=(c.pouch[id] or 0)+toPouch
			c.filled=true
			HudFeed.push(p,id,toPouch)
		end
		c.mined[id]=math.min(RB.MAX_COUNT,(c.mined[id] or 0)+toSatchel+toPouch)
		return toSatchel,toPouch
	end
	-- Takes up to `max` shards of `id` (satchel first, then the pouches).
	local function takeShards(p,id,max)
		local c=journal(p)
		local fromSatchel=math.min(max,math.max(0,p.items[id] or 0))
		if fromSatchel>0 then p.items[id]-=fromSatchel end
		local fromPouch=math.min(max-fromSatchel,math.max(0,c.pouch[id] or 0))
		if fromPouch>0 then
			c.pouch[id]-=fromPouch
			if c.pouch[id]<=0 then c.pouch[id]=nil end
		end
		return fromSatchel+fromPouch
	end
	-- QC M2: one trip = pouches that received shards were emptied (held > 0 -> 0).
	-- Each wearing pouch in use wears by one; mixed carries (Lucent kept in a
	-- pouch at a low altar) wear nothing until the pouches are empty.
	local function settleWear(p,heldBefore)
		local c=journal(p)
		if heldBefore<=0 or RB.pouchHeld(c.pouch)>0 or not c.filled then return "" end
		c.filled=nil
		local newlyWorn={}
		for _,e in ipairs(RB.activePouches(p.items,lvl(p),c.wear)) do
			if e.wear then
				local before=c.wear[e.id] or 0
				c.wear[e.id]=math.min(10000,before+1)
				if before<e.wear and before+1>=e.wear then table.insert(newlyWorn,Data.Items[e.id].name) end
			end
		end
		return if #newlyWorn>0 then "   ·   Worn out: "..table.concat(newlyWorn,", ").." (half capacity; the Runebinder repairs pouches)" else ""
	end

	-- Struck nodes ---------------------------------------------------------------------
	Strike.kinds.shard={
		check=function(player,p,node)
			if p.rbIntro~=true then return false,"Speak to the Runebinder on Compass Quay before you mine shards." end
			local s=RB.Shards[node:GetAttribute("ShardKind")]
			if not s then return false,"That outcrop is dull." end
			if level(p.xp.Mining)<s.level then return false,s.name.." requires Mining "..s.level.."." end
			if Runebinding.room(p)<=0 then return false,"Your satchel and pouches are full of shards. Step on the Waygate and bind them at an altar." end
			return true
		end,
		run=function(player,p,node)
			local id=node:GetAttribute("ShardKind")
			local s=RB.Shards[id]
			if not s then return "That outcrop is dull.",false end
			local yield=s.yield+(if RB.lanternOn(p.accessoryBag) then 1 else 0)
			local satchel,pouched=Runebinding.addShards(p,id,yield)
			local got=satchel+pouched
			if got<=0 then return "Your satchel and pouches are full of shards.",false end
			local xp=s.miningXp*got
			grantXp(p,"Mining",xp)
			p.rbMined=true
			p.started=true
			return "+"..got.." "..s.name..(if pouched>0 then " ("..pouched.." into pouches)" else "").."   ·   +"..xp.." Mining XP",true,RB.SHARD_REGROW
		end,
	}

	-- The Glyph Rift ---------------------------------------------------------------------
	local Rift={phase="idle",round=0,members={},count=0,endsAt=0,startedAt=0,power=0}
	Runebinding.rift=Rift
	local function present(player)
		if not player.Parent or not profiles[player] then return false end
		local humanoid=player.Character and player.Character:FindFirstChildOfClass("Humanoid")
		if not humanoid or humanoid.Health<=0 then return false end
		return near(player,"Waypoint_Rift",R.RANGE) -- QC L1: no anchor, nobody present
	end
	local function memberAttr(player,m)
		pcall(function() player:SetAttribute("RiftState",if m then m.frags..":"..m.essence..":"..m.contrib else "") end)
	end
	function Rift.portals(now)
		if Rift.phase~="active" then return nil,nil end
		return RB.riftPortals(Rift.round,(now or os.clock())-Rift.startedAt)
	end
	function Rift.publish(now)
		local lo,hi=Rift.portals(now)
		setWorld("GlyphRift",Rift.phase..":"..math.max(0,math.ceil(Rift.endsAt-now))..":"..math.floor(Rift.power)..":"..R.GOAL..":"
			..(lo or "")..","..(hi or "")..":"..Rift.count..":"..Rift.round)
	end
	-- QC M4: Guardian power is shared among members active within R.IDLE.
	function Rift.activeCount(now)
		local at=math.min(now,Rift.endsAt)
		local n=0
		for _,m in pairs(Rift.members) do if at-m.lastAct<=R.IDLE then n+=1 end end
		return math.max(1,n)
	end
	-- QC L3: the others hear when someone leaves.
	local function drop(player,why,tellOthers)
		local m=Rift.members[player]
		if not m then return end
		Rift.members[player]=nil
		Rift.count-=1
		memberAttr(player,nil)
		if why then push(player,why) end
		if tellOthers then
			local name=tostring(player.Name or "A binder")
			for other in pairs(Rift.members) do push(other,name.." left the Glyph Rift.") end
		end
	end
	Rift.drop=drop
	local function finish(now,won)
		local lines={}
		for player,m in pairs(Rift.members) do
			local p=profiles[player]
			local active=present(player) and math.min(now,Rift.endsAt)-m.lastAct<=R.IDLE -- idleness is judged at the round's end
			local reward=p and active and RB.riftReward(m.contrib,won,lvl(p)) or nil
			local message
			if reward then
				local c=journal(p)
				c.points=math.min(RB.MAX_COUNT,c.points+reward.points)
				c.earned=math.min(RB.MAX_COUNT,c.earned+reward.points)
				c.rift.rounds+=1
				if won then c.rift.wins+=1; p.rbRiftWin=true end
				c.rift.best=math.max(c.rift.best,m.contrib)
				local caches={}
				local open={}
				for _,a in ipairs(RB.Altars) do if lvl(p)>=a.level then table.insert(open,a) end end
				for _=1,reward.caches do
					local a=open[math.clamp(math.floor(roll()*#open)+1,1,#open)]
					local n=math.clamp(R.CACHE_MIN+math.floor(roll()*(R.CACHE_MAX-R.CACHE_MIN+1)),R.CACHE_MIN,R.CACHE_MAX)
					collect(p,a.rune,n)
					caches[a.rune]=(caches[a.rune] or 0)+n
				end
				if reward.xp>0 then grantXp(p,"Runebinding",reward.xp) end
				p.started=true
				local parts={}
				for id,n in pairs(caches) do table.insert(parts,n.." "..Data.Items[id].name) end
				table.sort(parts)
				message=(if won then "The Guardian is sated! " else "The Rift closes. ").."+"..reward.points.." Rift Points"
					..(if #parts>0 then ", "..table.concat(parts,", ") else "")..(if reward.xp>0 then ", +"..reward.xp.." Runebinding XP" else "")
			else
				message=(if won then "The Guardian is sated, " else "The Rift closes, ").."but you gave too little (or wandered off) to share the reward."
			end
			m.frags,m.essence,m.contrib=0,0,0
			memberAttr(player,m)
			table.insert(lines,{player,message})
		end
		Rift.phase="rest"
		Rift.endsAt=now+R.REST
		for _,e in ipairs(lines) do push(e[1],e[2]) end
	end
	function Rift.tick(now)
		-- A drop / finish pushes snapshots, whose state reads tick again: never re-enter.
		if Rift.ticking then return end
		Rift.ticking=true
		local ok,err=pcall(Rift.step,now or os.clock())
		Rift.ticking=false
		if not ok then error(err,0) end
	end
	function Rift.step(now)
		-- QC M4: absent members leave in every phase (lobby and rest too).
		for player in pairs(Rift.members) do
			if not present(player) then drop(player,"You left the Glyph Rift.",true) end
		end
		if Rift.phase=="lobby" and now>=Rift.endsAt then
			if Rift.count==0 then Rift.phase="idle"
			else
				Rift.phase,Rift.round,Rift.startedAt,Rift.endsAt,Rift.power="active",Rift.round+1,now,now+R.ROUND,0
				for player,m in pairs(Rift.members) do
					m.frags,m.essence,m.contrib,m.lastAct=0,0,0,now
					memberAttr(player,m)
					push(player,"The Glyph Rift opens! Mine fragments, shape them at the workbench and charge the open portals.")
				end
			end
		elseif Rift.phase=="active" then
			-- A late tick (lazy, or a slow server) judges idleness at the round's end, never after it.
			local at=math.min(now,Rift.endsAt)
			for player,m in pairs(Rift.members) do
				if at-m.lastAct>R.IDLE then drop(player,"The Rift let you go: you stood idle too long.",true) end
			end
			if Rift.power>=R.GOAL then finish(now,true)
			elseif now>=Rift.endsAt then finish(now,false) end
		elseif Rift.phase=="rest" and now>=Rift.endsAt then
			if Rift.count>0 then Rift.phase,Rift.endsAt="lobby",now+R.LOBBY else Rift.phase="idle" end
		end
		Rift.publish(now)
	end
	-- QC L3: a shutdown settles a running round as a loss for present members (before the journals save).
	function Runebinding.drain()
		if Rift.phase=="active" then
			local now=os.clock()
			Rift.endsAt=math.min(Rift.endsAt,now)
			finish(now,false)
			Rift.publish(now)
		end
	end
	local function member(player)
		Rift.tick(os.clock())
		return Rift.members[player]
	end
	Strike.kinds.riftFragment={
		check=function(player,p,node)
			local m=member(player)
			if not m or Rift.phase~="active" then return false,"Fragment heaps only crack while you are in a Glyph Rift round." end
			if m.frags>=R.FRAG_CAP then return false,"Your hands are full of fragments: shape them at the workbench." end
			return true
		end,
		run=function(player,p,node)
			local m=member(player)
			if not m or Rift.phase~="active" then return "The Rift is closed.",false end
			local got=math.min(R.FRAG_PER_BREAK,R.FRAG_CAP-m.frags)
			if got<=0 then return "Your hands are full of fragments.",false end
			m.frags+=got
			m.lastAct=os.clock()
			memberAttr(player,m)
			grantXp(p,"Mining",got)
			return "+"..got.." Rift fragments ("..m.frags..")   ·   +"..got.." Mining XP",true,1
		end,
	}
	local function crewOf(player)
		local ok,id=pcall(function() return player:GetAttribute("CoopId") end)
		return if ok and (type(id)=="string" or type(id)=="number") and id~="" then id else nil
	end
	local function riftJoin(player,p)
		if p.rbIntro~=true then return "Speak to the Runebinder on Compass Quay first." end
		if lvl(p)<R.LEVEL then return "The Glyph Rift needs Runebinding "..R.LEVEL.."." end
		local now=os.clock()
		Rift.tick(now)
		if Rift.members[player] then return "You are already in the Glyph Rift." end
		-- QC M4: one member per account (a second session of the same UserId is refused) and per-crew cap.
		local crew=crewOf(player)
		local crewCount=0
		for other in pairs(Rift.members) do
			if other.UserId==player.UserId then return "You are already in the Glyph Rift." end
			if crew and crewOf(other)==crew then crewCount+=1 end
		end
		if crew and crewCount>=R.CREW_CAP then return "Your crew already has "..R.CREW_CAP.." binders in this Rift." end
		if Rift.count>=R.MAX_MEMBERS then return "The Rift is full. Wait for the next round." end
		if Rift.phase=="active" and now-Rift.startedAt>R.ROUND*R.LATE_JOIN then return "This round is too far along; wait for the next one." end
		if not present(player) then return "Stand inside the Glyph Rift to join." end
		Rift.members[player]={frags=0,essence=0,contrib=0,lastAct=now,joined=now}
		Rift.count+=1
		memberAttr(player,Rift.members[player])
		if Rift.phase=="idle" then Rift.phase,Rift.endsAt="lobby",now+R.LOBBY end
		Rift.publish(now)
		p.started=true
		return if Rift.phase=="active" then "You join the Glyph Rift mid-round. Fragments first!"
			elseif Rift.phase=="rest" then "You join the Glyph Rift. The next round gathers shortly."
			else "You join the Glyph Rift. The round opens in "..math.max(0,math.ceil(Rift.endsAt-now)).."s."
	end
	local function riftShape(player,p)
		local m=member(player)
		if not m then return "Join the Glyph Rift first." end
		if Rift.phase~="active" then return "The workbench only shapes essence during a round." end
		if m.frags<=0 then return "Mine fragments from the heaps first." end
		local moved=math.min(m.frags,R.ESSENCE_CAP-m.essence)
		if moved<=0 then return "You carry all the essence you can ("..R.ESSENCE_CAP.."). Charge a portal." end
		m.frags-=moved
		m.essence+=moved
		m.lastAct=os.clock()
		memberAttr(player,m)
		local xp=math.floor(moved*R.SHAPE_XP)
		grantXp(p,"Runebinding",xp)
		return "Shaped "..moved.." charged essence ("..m.essence.."/"..R.ESSENCE_CAP..")   ·   +"..xp.." Runebinding XP"
	end
	local function riftCharge(player,p,portal)
		local m=member(player)
		if not m then return "Join the Glyph Rift first." end
		if Rift.phase~="active" then return "The portals are dark between rounds." end
		local a=type(portal)=="string" and RB.AltarById[portal]
		if not a or not table.find(R.PORTALS,portal) then return "That portal is not part of the Rift." end
		local now=os.clock()
		local lo,hi=Rift.portals(now)
		if portal~=lo and portal~=hi then return "The "..a.name.." portal is closed. Open now: "..lo.." and "..hi.."." end
		if lvl(p)<a.level then return "The "..a.name.." portal needs Runebinding "..a.level.."." end
		if m.essence<=0 then return "Shape charged essence at the workbench first." end
		local n=m.essence
		m.essence=0
		m.lastAct=now
		local xp=RB.bindXp(n,a.xp*R.CHARGE_XP,RB.outfitBonus(p.equipment))
		grantXp(p,"Runebinding",xp)
		Rift.power=math.min(R.GOAL,Rift.power+n*RB.riftPowerPer(Rift.activeCount(now)))
		m.contrib+=n*RB.riftWeight(portal)
		memberAttr(player,m)
		gesture(player,portal,n)
		if Rift.power>=R.GOAL then finish(now,true) end
		Rift.publish(now)
		return "Charged the "..a.id.." portal with "..n.." essence (Guardian "..math.floor(Rift.power).."%)   ·   +"..xp.." Runebinding XP"
	end

	-- Binding ---------------------------------------------------------------------------
	Runebinding.bindAt={}
	local function carriedOf(p,ids)
		local c=journal(p)
		local n=0
		for _,id in ipairs(ids) do n+=(p.items[id] or 0)+(c.pouch[id] or 0) end
		return n
	end
	local function bindCombo(player,p,a,combo,L)
		local c=journal(p)
		local kinds=RB.comboShards(c.comboLucent==true)
		local inputs=math.max(0,p.items[combo.input] or 0)
		local carried=carriedOf(p,kinds)
		if carried<=0 then
			return if carriedOf(p,{"LucentShard"})>0 then "Combinations bind Aether Shards (ask the Runebinder to allow Lucent)." else "Bring shards from the Shardhollow to bind "..combo.name.."s."
		end
		local heldBefore=RB.pouchHeld(c.pouch)
		local want=math.min(carried,inputs)
		local n=0
		for _,id in ipairs(kinds) do if n<want then n+=takeShards(p,id,want-n) end end
		local chance=RB.comboChance(L,combo)
		local made=0
		for _=1,n do if roll()<chance then made+=1 end end
		if made>0 then
			p.items[combo.input]-=made
			collect(p,combo.id,made)
		end
		local xp=RB.bindXp(made,combo.xp,RB.outfitBonus(p.equipment))
		if xp>0 then grantXp(p,"Runebinding",xp) end
		c.combos[combo.id]=math.min(RB.MAX_COUNT,(c.combos[combo.id] or 0)+made)
		c.failed=math.min(RB.MAX_COUNT,c.failed+(n-made))
		if made>0 then p.rbCombo=true end
		p.rbBound=true
		p.started=true
		local worn=settleWear(p,heldBefore)
		gesture(player,a.id,made)
		return "Bound "..made.." "..combo.name..(if made==1 then "" else "s").." from "..n.." shards ("..math.floor(chance*100+.5).."% hold)"
			.."   ·   +"..xp.." Runebinding XP"..worn
	end
	function Runebinding.bind(player,p,altarId,prompt)
		if not prompt then return "Bind runes at a Binding Altar." end
		local a=type(altarId)=="string" and RB.AltarById[altarId]
		if not a then return "That altar is silent." end
		local L=lvl(p)
		if L<a.level then return "The "..a.name.." requires Runebinding "..a.level.."." end
		local now=os.clock()
		if now<(Runebinding.bindAt[player] or 0) then return "The altar is still humming…" end
		local c=journal(p)
		local combo=c.combo and RB.ComboById[c.combo]
		-- QC L4: the chosen combination binds only while you carry its input rune; otherwise a plain bind.
		if combo and combo.altar==a.id and L>=combo.level and (p.items[combo.input] or 0)>0 then
			Runebinding.bindAt[player]=now+RB.BIND_SECONDS
			return bindCombo(player,p,a,combo,L)
		end
		local kinds=RB.shardsFor(a)
		if carriedOf(p,kinds)<=0 then
			if a.shard=="Lucent" then return "The "..a.name.." only takes Lucent Shards (Mining 30, the Shardhollow)." end
			if carriedOf(p,{"LucentShard"})>0 then return "Lucent Shards are worth more at the Void altar and above; the "..a.name.." takes Aether Shards." end
			return "Bring Aether Shards from the Shardhollow to bind them here."
		end
		local heldBefore=RB.pouchHeld(c.pouch)
		local id=kinds[1]
		local n=takeShards(p,id,RB.SATCHEL+500)
		local per=RB.runesPerShard(L,a)
		local runes=n*per
		collect(p,a.rune,runes)
		local xp=RB.bindXp(n,a.xp,RB.outfitBonus(p.equipment))
		grantXp(p,"Runebinding",xp)
		c.bound[a.id]=math.min(RB.MAX_COUNT,(c.bound[a.id] or 0)+n)
		p.rbBound=true
		p.started=true
		Runebinding.bindAt[player]=now+RB.BIND_SECONDS
		local worn=settleWear(p,heldBefore)
		gesture(player,a.id,runes)
		local kept=carriedOf(p,{"LucentShard"})
		return "Bound "..n.." "..Data.Items[id].name..(if n==1 then "" else "s").." into "..runes.." "..a.runeName..(if runes==1 then "" else "s")
			..(if per>1 then " (×"..per..")" else "").."   ·   +"..xp.." Runebinding XP"..worn
			..(if kept>0 and id~="LucentShard" then "   ·   "..kept.." Lucent kept for the high altars" else "")
	end

	-- Travel ---------------------------------------------------------------------------
	Runebinding.travelAt={}
	-- QC L1: every jump needs the travel gate and the anchor; a missing one refuses.
	local function jump(player,anchorName,label)
		local now=os.clock()
		local ready=Runebinding.travelAt[player.UserId]
		if ready and now<ready then return "The waygate is still settling ("..math.ceil(ready-now).."s)." end
		local okFind,gate=pcall(function() return ServerStorage:FindFirstChild("IsleTravelGate") end)
		if not okFind or not gate then return "The waygate will not open right now." end
		local okGate,verdict=pcall(gate.Invoke,gate,player)
		if not okGate or verdict~=true then return if okGate and type(verdict)=="string" then verdict else "The waygate will not open right now." end
		local a=Runebinding.anchor(anchorName)
		local character=player.Character
		local root=rootOf(player)
		if not a or not root then return "The waygate will not open right now." end
		local moved=pcall(function() character:PivotTo(CFrame.new(a.CFrame.Position+Vector3.new(0,4,0))) end)
		if not moved then return "The waygate will not open right now." end
		Runebinding.travelAt[player.UserId]=now+RB.TRAVEL_COOLDOWN
		player:SetAttribute("FastTravelAt",os.clock()) -- known fast travel (Aether Mote pickup checks)
		pcall(function() root.AssemblyLinearVelocity=Vector3.zero end)
		return "The waygate carries you to "..label.."."
	end
	local function travel(player,p,item,prompt)
		if item=="Field" or item=="Quay" then
			if not prompt then return "Step onto a waygate to travel." end
			if item=="Field" then
				if p.rbIntro~=true then return "Speak to the Runebinder on Compass Quay first." end
				return jump(player,"Waypoint_Shardhollow","the Shardhollow")
			end
			return jump(player,"Waypoint_Shardgate","Compass Quay")
		end
		local a=type(item)=="string" and RB.AltarById[item]
		if not a then return "Choose a Binding Altar." end
		if not near(player,"Waypoint_Waygate",RB.WAYGATE_RANGE) then return "Stand on the Shardhollow Waygate to choose an altar." end
		if lvl(p)<a.level then return "The "..a.name.." requires Runebinding "..a.level.."." end
		if not regionAllowed(p,a.region) then return regionDenied(a.region) end
		return jump(player,"Waypoint_Altar_"..a.id,"the "..a.name)
	end
	-- QC L6: a fall from the Shardhollow is caught back to its landing.
	local function catchFall(player)
		local root=rootOf(player)
		local landing=Runebinding.anchor("Waypoint_Shardhollow")
		if not root or not landing then return false end
		local F=RB.FIELD_POS
		local pos=root.Position
		local dx,dz=pos.X-F.x,pos.Z-F.z
		if dx*dx+dz*dz>RB.FIELD_NEAR*RB.FIELD_NEAR or pos.Y>F.y-RB.FALL_DEPTH or pos.Y<F.y-RB.FALL_DEPTH-400 then return false end
		local ok=pcall(function() player.Character:PivotTo(CFrame.new(landing.CFrame.Position+Vector3.new(0,4,0))) end)
		if ok then
			player:SetAttribute("FastTravelAt",os.clock())
			pcall(function() root.AssemblyLinearVelocity=Vector3.zero end)
		end
		return ok
	end
	Runebinding.catchFall=catchFall

	-- Shops and services -------------------------------------------------------------------
	local function owns(p,id)
		if (p.items[id] or 0)>0 then return true end
		for _,v in pairs(p.equipment or {}) do if v==id then return true end end
		return table.find(p.accessoryBag or {},id)~=nil
	end
	-- QC M3: one of each Rift reward for life. A re-buy is allowed only when a
	-- defined loss path owes one (p.runebinding.lost[id]; no gameplay path loses
	-- them today: they are untradeable, unsellable and cannot be dropped).
	local function riftBuy(player,p,item)
		local e=type(item)=="string" and RB.RiftShopById[item]
		if not e then return "That is not a Rift reward." end
		if not atMentor(player) then return AWAY end
		local def=Data.Items[e.id]
		local c=journal(p)
		if lvl(p)<e.level then return def.name.." needs Runebinding "..e.level.."." end
		if owns(p,e.id) then return "You already own a "..def.name.."." end
		local owed=(c.lost[e.id] or 0)>0
		if (c.bought[e.id] or 0)>0 and not owed then return "You already claimed a "..def.name..". The Rift gives one of each." end
		if c.points<e.points then return def.name.." costs "..e.points.." Rift Points (you have "..c.points..")." end
		c.points-=e.points
		c.bought[e.id]=math.min(1000,(c.bought[e.id] or 0)+1)
		if owed then c.lost[e.id]-=1; if c.lost[e.id]<=0 then c.lost[e.id]=nil end end
		p.items[e.id]=(p.items[e.id] or 0)+1 -- shop purchases go straight to the satchel (never collect())
		p.started=true
		return "Bought "..def.name.." for "..e.points.." Rift Points."
	end
	-- QC M1: nothing worn -> report the trips left and change nothing; only the
	-- pouches actually charged for are reset.
	local function repair(player,p)
		if not atMentor(player) then return AWAY.." She repairs pouches." end
		local c=journal(p)
		local worn,left={},{}
		for _,e in ipairs(RB.activePouches(p.items,lvl(p),c.wear)) do
			if e.wear then
				if e.worn then table.insert(worn,e.id) else table.insert(left,Data.Items[e.id].name.." "..(e.wear-e.uses).." trips") end
			end
		end
		if #worn==0 then
			return if #left>0 then "Your pouches are sound: "..table.concat(left,", ").." left." else "Your pouches never wear out."
		end
		local astral=math.min(#worn,math.max(0,p.items[RB.ASTRAL] or 0))
		local coins=(#worn-astral)*RB.REPAIR_COINS
		if (p.coins or 0)<coins then return "Repairing "..#worn.." pouch"..(if #worn==1 then "" else "es").." costs "..coins.." coins (or an Astral Rune each)." end
		if astral>0 then p.items[RB.ASTRAL]-=astral end
		p.coins-=coins
		for _,id in ipairs(worn) do c.wear[id]=nil end
		return "Pouches repaired ("..#worn..")"..(if astral>0 then "   ·   -"..astral.." Astral Rune"..(if astral==1 then "" else "s") else "")
			..(if coins>0 then "   ·   -"..coins.." coins" else "").."."
	end

	function Runebinding.action(player,p,verb,item,prompt)
		if verb=="runeAltar" then return Runebinding.bind(player,p,item,prompt)
		elseif verb=="rbIntro" then
			if p.rbIntro==true then return "You know the way already: the Shardgate stands beside me. Mine, carry, bind." end
			p.rbIntro=true
			p.started=true
			return "Maelis teaches you to hear the shards. The Shardgate on Compass Quay is open to you: mine Aether Shards, then bind them at the Gale Altar."
		elseif verb=="rbGate" then
			if not prompt then return "Step onto the Shardgate to travel." end
			if p.rbIntro~=true then return "The Shardgate stays shut. Speak to the Runebinder beside it first." end
			return jump(player,"Waypoint_Shardhollow","the Shardhollow")
		elseif verb=="rbWaygate" then
			if not prompt then return "Step onto the Waygate." end
			Runebinding.wseq=(Runebinding.wseq or 0)+1
			player:SetAttribute("RuneWaygate",Runebinding.wseq)
			return "The Waygate hums. Choose an altar."
		elseif verb=="rbTravel" then return travel(player,p,item,prompt)
		elseif verb=="rbCombo" then
			if not atMentor(player) then return AWAY end -- QC L2
			local c=journal(p)
			if item=="lucent" then c.comboLucent=true return "Combinations may now spend Lucent Shards too." end
			if item=="aether" then c.comboLucent=nil return "Combinations will spend Aether Shards only." end
			if item=="none" or item==nil or item=="" then c.combo=nil return "You'll bind plain runes." end
			local combo=type(item)=="string" and RB.ComboById[item]
			if not combo then return "Choose a combination rune." end
			if lvl(p)<combo.level then return combo.name.."s need Runebinding "..combo.level.."." end
			c.combo=combo.id
			return "At the "..RB.AltarById[combo.altar].name..", you'll bind "..combo.name.."s while you carry "..Data.Items[combo.input].name.."s."
		elseif verb=="pouchRepair" then return repair(player,p)
		elseif verb=="riftJoin" then
			if not prompt then return "Enter the Glyph Rift at its barrier." end
			return riftJoin(player,p)
		elseif verb=="riftLeave" then
			if not Rift.members[player] then return "You are not in the Glyph Rift." end
			drop(player,nil,true)
			Rift.publish(os.clock())
			return "You leave the Glyph Rift."
		elseif verb=="riftShape" then
			if not prompt then return "Shape essence at the Rift workbench." end
			return riftShape(player,p)
		elseif verb=="riftCharge" then
			if not prompt then return "Charge a portal in the Rift." end
			return riftCharge(player,p,item)
		elseif verb=="riftBuy" then return riftBuy(player,p,item)
		end
		return "Unknown action."
	end
	function Runebinding.state(player,p)
		Rift.tick(os.clock())
		pcall(catchFall,player) -- QC L6 (also every second in the loop)
		local c=journal(p)
		local L=lvl(p)
		local pouches=RB.activePouches(p.items,L,c.wear)
		local cap=0
		for _,e in ipairs(pouches) do cap+=e.cap end
		local m=Rift.members[player]
		local lo,hi=Rift.portals(os.clock())
		local bonus,pieces=RB.outfitBonus(p.equipment)
		return {level=L,intro=p.rbIntro==true,carried=RB.shardsCarried(p.items),satchel=RB.SATCHEL,pouch=table.clone(c.pouch),pouchHeld=RB.pouchHeld(c.pouch),
			pouchCap=cap,pouches=pouches,points=c.points,earned=c.earned,combo=c.combo,comboLucent=c.comboLucent==true,bound=table.clone(c.bound),combos=table.clone(c.combos),
			mined=table.clone(c.mined),bought=table.clone(c.bought),outfit=pieces,outfitBonus=bonus,lantern=RB.lanternOn(p.accessoryBag),
			rift={phase=Rift.phase,left=math.max(0,math.ceil(Rift.endsAt-os.clock())),power=math.floor(Rift.power),goal=R.GOAL,portals={lo,hi},members=Rift.count,
				round=Rift.round,member=m~=nil,frags=m and m.frags or 0,essence=m and m.essence or 0,contrib=m and m.contrib or 0,
				rounds=c.rift.rounds,wins=c.rift.wins,best=c.rift.best}}
	end
	function Runebinding.forget(player)
		if Rift.members[player] then drop(player,nil,true) end
		Runebinding.bindAt[player]=nil
		Runebinding.gseq[player]=nil
		local now=os.clock()
		for id,ready in pairs(Runebinding.travelAt) do if ready<=now then Runebinding.travelAt[id]=nil end end
	end
	-- The 1 s loop: the Rift clock and the Shardhollow fall catch.
	function Runebinding.loop()
		Rift.tick(os.clock())
		for player in pairs(profiles) do pcall(catchFall,player) end
	end
	Rift.publish(os.clock())
	task.spawn(function()
		while task.wait(1) do
			local ok,err=pcall(Runebinding.loop)
			if not ok then (warn or print)("Runebinding loop failed: "..tostring(err)) end
		end
	end)
end
-- <<< END Runebinding <<<
------------------------------------------------------------------------------
-- >>> BEGIN Skysailing (Skysailing team; docs/DEPTH-CONTRACT.md §51) >>>
-- Rules and data: Data.Skysailing (shared/GameData.lua). The vessels' physical
-- models live in sailing.server.lua (ServerStorage.IsleVesselHost, a
-- BindableFunction: spawn / despawn / pose / reset / seat / unseat / own /
-- state / fire); this block owns every rule, the journal and the in-memory
-- vessel records. Verbs (IsleAction):
--   shipwright        (prompt, your home slip)  opens the build panel (SailShipwright attribute)
--   shipBuild <id>    near your home slip       install the next component of a slot
--   sailLaunch <port|Home> (prompt)             spawn your ship at a free berth slot and take the helm
--   sailDock                                    captain: dock at a berth in range you may enter (delivers cargo)
--   sailBoard <captain UserId> (prompt on a hull) board a ship as crew (open policy, free seat)
--   sailRole sails|cannons                      crew: take a free seat of that role
--   sailLeave                                   crew: step off onto the dock in range (one you may enter)
--   sailJump                                    abandon ship: land at the nearest port you may enter (QC M4)
--   sailTrim <0-100>                            captain / sails crew: sail trim
--   sailFire <yaw degrees>                      gunner (or a captain with no gunner aboard): fire a broadside
--   sailSalvage / sailFish                      anyone aboard, heaved to over a wreck / reef
--   harbourBoard <port> (prompt)                opens the contract picker (SailBoardPort attribute)
--   sailContract "<from>:<to>"                  at the origin dock: accept (bond held)
--   sailAbandon                                 drop the contract (bond forfeit)
--   sailRepair                                  at a dock or your slip, not sailing: mend the hull
--   sailCrew open|closed                        captain: who may board
-- QC H2: the pose check runs ONLY in the fixed SS.TICK loop (Skysailing.loop):
-- a token bucket (SS.accrue: allowedSpeed x dt, capped at ALLOW_CAP s) with a
-- ping-scaled grace (SS.graceFor), plus the attitude check (QC H3: spin, tilt).
-- A violation snaps the hull back to the last good pose; STRIKES_MAX tow it in.
-- Snapshots and verbs only refresh the vessel's position and speed
-- (Skysailing.refresh), never banking allowance or validating travel. The
-- loop also charts points, applies storm turbulence and corsair damage
-- (corsairs within PIRATE_REACH only), rolls encounters, expires contracts,
-- re-seats crew who left their seat mid-sky, catches falls and keeps the
-- captain as the network owner. A despawn lands each sailor at the dock in
-- range if they may enter it, else at the nearest port they may enter (the
-- captain's own home slip on the home grid), then removes the model.
------------------------------------------------------------------------------
do
	local SS=Data.Skysailing
	local function lvl(p) return level(p.xp.Skysailing) end
	local function push(player,message)
		if player and player.Parent and profiles[player] then update:FireClient(player,snapshot(player,message)) end
	end
	local function live(player)
		local p=profiles[player]
		if not p or not player.Parent then return nil end
		if not preview[player] and os.time()>=(leaseEnd[player] or 0) then return nil end
		return p
	end
	local function rootOf(player)
		local character=player.Character
		return character and character:FindFirstChild("HumanoidRootPart")
	end
	local function v3(t) return Vector3.new(t.x,t.y,t.z) end
	local function journal(p)
		if type(p.skysailing)~="table" or p.skysailing.v~=SS.VERSION then p.skysailing=SS.migrate(p.skysailing) end
		return p.skysailing
	end
	function Skysailing.migrate(p) p.skysailing=SS.migrate(p.skysailing) end
	local function host()
		local ok,fn=pcall(function() return ServerStorage:FindFirstChild("IsleVesselHost") end)
		return if ok then fn else nil
	end
	local function call(op,payload)
		local fn=host()
		if not fn then return nil end
		local ok,reply=pcall(fn.Invoke,fn,op,payload)
		return if ok then reply else nil
	end
	-- QC H1: a port this player may enter (its region gate and its level).
	local function portOpen(p,port)
		return p~=nil and port~=nil and regionAllowed(p,port.region) and lvl(p)>=port.level
	end

	-- Vessels ------------------------------------------------------------------------
	local V={byCaptain={},byId={},aboard={},seq=0,launchAt={},fireAt={},fishAt={},salvageAt={},wrecks={},jumpAt={},slots={},pending={}}
	Skysailing.vessels=V
	local function vesselOf(player)
		local ref=V.aboard[player]
		return ref and V.byId[ref.id] or nil,ref
	end
	local function attr(player,v,role)
		pcall(function() player:SetAttribute("SailVessel",if v then v.id..":"..v.captain.UserId..":"..role else "") end)
	end
	local function crewCount(v) local n=0 for _ in pairs(v.crew) do n+=1 end return n end
	local function publish(v)
		call("state",{id=v.id,text=SS.encodeState(v.hp,v.spec.hp,v.trim,SS.maxSpeed(v.spec),crewCount(v),v.policy),trim=v.trim,captain=v.captain.UserId})
	end
	-- QC L4: hull damage is written to the journal as it happens.
	local function setHp(v,hp)
		v.hp=math.max(0,hp)
		local p=profiles[v.captain]
		if p then journal(p).hullHp=math.max(0,math.floor(v.hp)) end
	end
	-- Roles: "helm", "sails1".."sails2", "cannon1".."cannon4".
	local function freeSeat(v,kind)
		local n=if kind=="sails" then v.spec.seats.sails else v.spec.seats.cannons
		local prefix=if kind=="sails" then "sails" else "cannon"
		for i=1,n do
			local role=prefix..i
			local taken=false
			for _,c in pairs(v.crew) do if c.role==role then taken=true break end end
			if not taken then return role end
		end
		return nil
	end
	local function portLanding(port)
		local a=Trails.anchor("Dock_"..port.id)
		if a then
			local ok,at=pcall(function() return a.CFrame.Position end)
			if ok then return at end
		end
		return v3(port.landing)
	end
	local function homeCentre(player)
		local c=player:GetAttribute("IslandCenter")
		if typeof and typeof(c)=="Vector3" then return {x=c.X,y=c.Y,z=c.Z} end
		return nil
	end
	local function homeLevel(player) return tonumber(player:GetAttribute("HomesteadLevel")) or 1 end
	-- The berth in range of a point: {kind="port"|"home", port, landing}; port berths
	-- count only when `p` may enter the port (QC H1).
	local function berthNear(pos,captain,p)
		local here={x=pos.X,y=pos.Y,z=pos.Z}
		local port,d=SS.nearestPort(here,p and function(x) return portOpen(p,x) end or nil)
		if port and d<=SS.DOCK_RANGE then return {kind="port",port=port,landing=portLanding(port)} end
		local centre=captain and homeCentre(captain)
		if centre then
			local berth=SS.homeBerth(centre,homeLevel(captain))
			if berth and SS.distance(berth,here)<=SS.DOCK_RANGE then return {kind="home",landing=v3(SS.slipAt(centre))} end
		end
		return nil
	end
	-- QC H1: where a sailor goes ashore: the berth in range if they may enter it,
	-- else the nearest port they may enter; the captain on the home grid goes to
	-- their own slip; the Quay (level 1, Hub) is the last resort.
	local function landingFor(player,pos,v)
		local p=profiles[player]
		local here=pos and {x=pos.X,y=pos.Y,z=pos.Z} or {x=0,y=0,z=0}
		if v and player==v.captain and pos and pos.Z>2000 then
			local centre=homeCentre(player)
			if centre then return v3(SS.slipAt(centre)) end
		end
		local port=SS.nearestPort(here,p and function(x) return portOpen(p,x) end or nil)
		return portLanding(port or SS.PortById.Quay)
	end
	Skysailing.landingFor=landingFor
	-- Puts a player on solid ground (never the void): unseat, pivot, mark fast travel.
	local function land(player,at)
		local character=player.Character
		local root=rootOf(player)
		if not character or not root or not at then return false end
		pcall(function() local h=character:FindFirstChildOfClass("Humanoid"); if h then h.Sit=false end end)
		local ok=pcall(function() character:PivotTo(CFrame.new(at+Vector3.new(0,4,0))) end)
		if ok then
			pcall(function() player:SetAttribute("FastTravelAt",os.clock()) end)
			pcall(function() root.AssemblyLinearVelocity=Vector3.zero end)
		end
		return ok
	end
	Skysailing.land=land
	local function disembark(player,v,at)
		call("unseat",{id=v.id,player=player})
		v.crew[player]=nil
		V.aboard[player]=nil
		attr(player,nil)
		if at then land(player,at) end
	end
	-- QC H4: a point inside the hull's own box (local frame), for unseated deck standers.
	local function onDeck(v,pos)
		if not v.pos then return false end
		local look=v.look or {x=0,z=-1}
		local dx,dy,dz=pos.X-v.pos.x,pos.Y-v.pos.y,pos.Z-v.pos.z
		local along=dx*look.x+dz*look.z
		local across=dx*-look.z+dz*look.x
		return math.abs(along)<=v.spec.length/2+2 and math.abs(across)<=v.spec.beam/2+2 and dy>=-2 and dy<=v.spec.deck+8
	end
	local function freeSlot(v)
		if v.slot then
			local list=V.slots[v.slot.port]
			if list and list[v.slot.k]==v.id then list[v.slot.k]=nil end
			v.slot=nil
		end
	end
	-- Despawn with every sailor landed first. `at` (optional) is the berth's dock the
	-- captain docked at; each sailor still lands only where they may enter (QC H1).
	local function despawn(v,reason,berth)
		if not V.byId[v.id] then return end
		local pos=v.pos and v3(v.pos)
		local aboard={}
		for player in pairs(v.crew) do table.insert(aboard,player) end
		-- Unseated deck standers, never sailors of another ship (QC H4).
		if pos then
			for player in pairs(profiles) do
				if not v.crew[player] and not V.aboard[player] then
					local root=rootOf(player)
					if root and onDeck(v,root.Position) then table.insert(aboard,player) end
				end
			end
		end
		for _,player in ipairs(aboard) do
			local at
			if berth and berth.kind=="port" and portOpen(profiles[player],berth.port) then at=berth.landing
			elseif berth and berth.kind=="home" and player==v.captain then at=berth.landing
			else at=landingFor(player,pos,v) end
			disembark(player,v,at)
		end
		-- Corsairs of this ship leave with it (QC M6).
		local book=Sea.tickets[v.captain]
		if book then for seq,t in pairs(book.live) do if t.vessel==v.id then book.live[seq]=nil end end end
		V.byId[v.id]=nil
		if V.byCaptain[v.captain]==v then V.byCaptain[v.captain]=nil end
		freeSlot(v)
		local p=profiles[v.captain]
		if p then
			local j=journal(p)
			j.hullHp=math.max(0,math.floor(v.hp))
			-- Cargo aboard goes back to the origin warehouse (relaunch from there to reload).
			if j.contract and j.contract.loaded==v.id then j.contract.loaded=nil; j.contract.sailed=nil end
		end
		-- QC L3: a failed host despawn is kept and retried every loop tick.
		if call("despawn",{id=v.id})~=true then V.pending[v.id]=true end
		if reason then for _,player in ipairs(aboard) do push(player,reason) end end
	end
	Skysailing.despawn=despawn

	-- XP sharing (QC M1): the actor earns xp; the other active crew within
	-- CREW_RANGE split one pool of CREW_SHARE x xp.
	local function present(v,player)
		local root=rootOf(player)
		if not root or not v.pos then return false end
		return (root.Position-v3(v.pos)).Magnitude<=SS.CREW_RANGE
	end
	local function share(v,actor,skill,xp)
		local p=live(actor)
		if p and xp>0 then grantXp(p,skill,xp) end
		if not v then return end
		local now=os.clock()
		local mates={}
		for player,c in pairs(v.crew) do
			if player~=actor and now-(c.active or -math.huge)<=SS.ACTIVE_WINDOW and present(v,player) and live(player) then table.insert(mates,player) end
		end
		local part=SS.crewShare(xp,#mates)
		if part<=0 then return end
		for _,player in ipairs(mates) do grantXp(profiles[player],skill,part) end
	end
	Skysailing.share=share
	-- QC M1: only a successful, contributing role action keeps a sailor active.
	local function contributed(player)
		local v=vesselOf(player)
		if v and v.crew[player] then v.crew[player].active=os.clock() end
	end

	-- Positions: refresh (snapshots, verbs) and the fixed-tick check (loop) -------------
	local function readPose(v)
		local pose=call("pose",{id=v.id})
		if type(pose)~="table" or pose.position==nil then return nil end
		return pose
	end
	-- QC H2: refreshes the position / speed used by verbs; never validates travel,
	-- never accrues allowance and ignores a pose outside the current budget.
	function Skysailing.refresh(v,now)
		local pose=readPose(v)
		if not pose then return end
		local pos=pose.position
		local here={x=pos.X,y=pos.Y,z=pos.Z}
		local okS=SS.checkStep(v.good,here,now-v.good.t,v.spec,SS.accrue(v.allow,v.spec,now-v.good.t),v.grace or SS.STEP_GRACE)
		if not okS then return end
		local s=v.sample
		if s and now-s.t>=0.1 then v.speed=SS.distance(s,here)/(now-s.t) end
		if not s or now-s.t>=0.1 then v.sample={x=here.x,y=here.y,z=here.z,t=now} end
		if pose.look then v.look={x=pose.look.X,z=pose.look.Z} end
		v.pos=here
	end
	local function refreshFor(player)
		local v=vesselOf(player)
		if v and V.byId[v.id] then pcall(Skysailing.refresh,v,os.clock()) end
	end

	-- Shipwright --------------------------------------------------------------------
	local function nearSlip(player)
		local centre=homeCentre(player)
		local root=rootOf(player)
		if not centre or not root then return false end
		return (root.Position-v3(SS.slipAt(centre))).Magnitude<=SS.MENTOR_RANGE
	end
	local function build(player,p,id)
		if V.aboard[player] then return "Dock your ship before the shipwrights can work on it." end
		if not nearSlip(player) then return "Stand at the Shipwright's Slip on your home island." end
		local j=journal(p)
		local okB,why=SS.canBuild(j.ship,id,lvl(p),p.items)
		if not okB then return why end
		local c=SS.ComponentById[id]
		if not spend(p,c.costs) then return c.name.." needs its materials." end -- QC L7
		local before=SS.spec(j.ship)
		j.ship[c.slot]=c.id
		j.ship=SS.cleanShip(j.ship)
		local after=SS.spec(j.ship)
		if after then
			if not before or j.hullHp==nil then j.hullHp=after.hp
			else j.hullHp=math.clamp(math.floor((j.hullHp/math.max(1,before.hp))*after.hp+0.5),0,after.hp) end
		end
		j.stats.built=(j.stats.built or 0)+1
		grantXp(p,"Skysailing",c.xp)
		p.started=true
		return "The shipwrights fit your "..c.name.."   ·   +"..c.xp.." Skysailing XP"
	end

	-- Launch, dock, board ------------------------------------------------------------
	local function launch(player,p,item,prompt)
		if not prompt then return "Step onto a skydock to sail out." end
		if V.aboard[player] or V.byCaptain[player] then return "You are already aboard a ship." end -- QC H4
		local j=journal(p)
		local okS,why=SS.seaworthy(j.ship)
		if not okS then return why end
		local spec=SS.spec(j.ship)
		if (j.hullHp or spec.hp)<=0 then return "Your hull is wrecked. Repair it at a dock or your slip first (sailRepair)." end
		local now=os.clock()
		if now<(V.launchAt[player.UserId] or 0) then return "The dockhands are still casting off ("..math.ceil(V.launchAt[player.UserId]-now).."s)." end
		local berth,dir,port,slotK
		if item=="Home" then
			if prompt:GetAttribute("OwnerUserId")~=player.UserId then return "Only the owner launches from this slip." end
			local centre=homeCentre(player)
			if not centre then return "Your home island is not ready." end
			berth,dir=SS.homeBerth(centre,homeLevel(player))
		else
			port=type(item)=="string" and SS.PortById[item]
			if not port then return "That is not a skydock." end
			if lvl(p)<port.level then return "The "..port.name.." takes captains of Skysailing "..port.level.."." end
			if not regionAllowed(p,port.region) then return regionDenied(port.region) end
			-- QC H5: a free berth slot along the rim.
			local list=V.slots[port.id] or {}
			V.slots[port.id]=list
			for k,b in ipairs(port.berths) do
				if not list[k] or not V.byId[list[k]] then berth,slotK=b,k break end
			end
			if not berth then return "Every berth at the "..port.name.." is taken. Wait for a ship to sail." end
			dir=port.dir
		end
		if not host() then return "The skydock is closed right now." end
		V.seq+=1
		local id=V.seq
		local at=v3(berth)
		local cf=CFrame.lookAt(at,at+Vector3.new(dir.x,0,dir.z))
		local reply=call("spawn",{id=id,owner=player,spec=spec,cf=cf})
		if type(reply)~="table" or reply.ok~=true then return "The skydock is closed right now." end
		local v={id=id,captain=player,spec=spec,hp=math.min(spec.hp,j.hullHp or spec.hp),trim=0.5,policy=j.crew,crew={},
			pos={x=at.X,y=at.Y,z=at.Z},good={x=at.X,y=at.Y,z=at.Z,t=now},allow=0,grace=SS.STEP_GRACE,speed=0,strikes={},pirateAt=now,touched=now,
			look={x=dir.x,z=dir.z},from=port and port.id or "Home"}
		if port then V.slots[port.id][slotK]=id; v.slot={port=port.id,k=slotK} end
		V.byId[id],V.byCaptain[player]=v,v
		v.crew[player]={role="helm",joined=now,active=now}
		V.aboard[player]={id=id,role="helm"}
		V.launchAt[player.UserId]=now+SS.LAUNCH_COOLDOWN
		call("seat",{id=id,player=player,role="helm"})
		attr(player,v,"helm")
		publish(v)
		j.stats.launches=(j.stats.launches or 0)+1
		local loaded=""
		local c=j.contract
		if c and port and SS.RouteById[c.route].from==port.id and os.time()<=c.deadline then
			c.loaded,c.sailed=id,0
			loaded="   ·   "..c.crates.." crates loaded for the "..SS.PortById[SS.RouteById[c.route].to].name
		end
		p.started=true
		return "You take the helm of your "..spec.name..". W/S trims speed, A/D steers, Q/E climbs."..loaded
	end
	local function deliver(player,p,v,b)
		local j=journal(p)
		local c=j.contract
		if not c or b.kind~="port" then return "" end
		local route=SS.RouteById[c.route]
		if route.to~=b.port.id or c.loaded~=v.id then return "" end
		if os.time()>c.deadline then return "" end -- expiry settles it
		if (c.sailed or 0)<route.distance*SS.MIN_SAILED then return "   ·   The harbourmaster wants the crates sailed in, not ferried." end
		local day=SS.dayOf(os.time())
		if j.purse.day~=day then j.purse.day,j.purse.paid=day,0 end
		local coins=math.min(c.coins,math.max(0,SS.purseDaily(lvl(p))-j.purse.paid))
		j.purse.paid+=coins
		p.coins+=coins+c.bond
		HudFeed.coins(p,coins+c.bond)
		j.contract=nil
		j.stats.contracts=(j.stats.contracts or 0)+1
		share(v,player,"Skysailing",c.xp)
		return "   ·   Delivered "..c.crates.." crates: +"..c.xp.." Skysailing XP, "..(if coins>0 then "+"..coins.." coins from the Harbour Purse, " else "the Harbour Purse is spent for today, ").."bond "..c.bond.." returned"
	end
	local function dock(player,p)
		local v=V.byCaptain[player]
		if not v then return "You are not captaining a ship." end
		local pos=v.pos and v3(v.pos)
		local b=pos and berthNear(pos,player,p) -- QC H1: only ports this captain may enter
		if not b then return "Sail within "..SS.DOCK_RANGE.." studs of a skydock you may enter (or your home berth) to dock." end
		if v.speed>SS.SLOW*2 then return "Slow down to dock." end
		local extra=deliver(player,p,v,b)
		if b.kind=="port" and Story.onDock then Story.onDock(player,p,b.port.id,v.from) end -- §53: a story "sail" step (QC L2: from another port)
		despawn(v,nil,b)
		return "You dock "..(if b.kind=="port" then "at the "..b.port.name else "at your Shipwright's Slip").." and step ashore."..extra
	end
	local function board(player,p,item,prompt)
		if not prompt then return "Walk up to a ship's gangway to board." end
		if V.aboard[player] or V.byCaptain[player] then return "You are already aboard a ship." end
		local captainId=tonumber(item)
		local v
		for _,x in pairs(V.byId) do if x.captain.UserId==captainId then v=x end end
		if not v then return "That ship has sailed." end
		if v.policy=="closed" then return "The captain is not taking crew." end
		pcall(Skysailing.refresh,v,os.clock()) -- the ship's own freshest speed
		local root=rootOf(player)
		if not root or not v.pos or (root.Position-v3(v.pos)).Magnitude>SS.BOARD_RANGE+v.spec.length/2 then return "Get closer to the gangway." end
		if v.speed>SS.SLOW then return "The ship must be heaved to (slow) to take crew aboard." end
		local role=freeSeat(v,"sails") or freeSeat(v,"cannons")
		if not role then return "Every seat aboard is taken." end
		local now=os.clock()
		v.crew[player]={role=role,joined=now} -- QC M1: active only after a contributing action
		V.aboard[player]={id=v.id,role=role}
		call("seat",{id=v.id,player=player,role=role})
		attr(player,v,role)
		publish(v)
		journal(p)
		push(v.captain,(player.DisplayName or player.Name or "A sailor").." boards as crew ("..role..").")
		return "You board as crew: "..(if string.sub(role,1,5)=="sails" then "on the sails (trim them with the wind)" else "at a deck cannon").."."
	end
	local function leave(player,p)
		local v=vesselOf(player)
		if not v then return "You are not aboard a ship." end
		if v.captain==player then return "Dock the ship to go ashore (you are the captain)." end
		local pos=v.pos and v3(v.pos)
		local b=pos and berthNear(pos,v.captain,p) -- QC H1
		if not b or b.kind=="home" then return "There's no dock here you may step onto. Wait for a port you may enter, or abandon ship." end
		disembark(player,v,b.landing)
		publish(v)
		return "You step ashore."
	end
	-- QC M4: abandon ship: the nearest port this sailor may enter (a captain takes the crew too).
	local function jump(player)
		local v=vesselOf(player)
		if not v then return "You are not aboard a ship." end
		local now=os.clock()
		if now<(V.jumpAt[player] or 0) then return "Catch your breath first." end
		V.jumpAt[player]=now+SS.ABANDON_COOLDOWN
		if v.captain==player then
			despawn(v,"Your captain abandons ship; the skiffs set you ashore.")
			return "You abandon ship; the harbour skiffs bring you ashore."
		end
		disembark(player,v,landingFor(player,v.pos and v3(v.pos),v))
		publish(v)
		return "You abandon ship; a harbour skiff brings you ashore."
	end

	-- Contracts -----------------------------------------------------------------------
	local function nearDock(player,portId)
		local port=SS.PortById[portId]
		local root=rootOf(player)
		if not port or not root then return false end
		if (root.Position-portLanding(port)).Magnitude<=30 then return true end
		local v=V.byCaptain[player]
		if not v or not v.pos then return false end
		for _,b in ipairs(port.berths) do if SS.distance(b,v.pos)<=SS.DOCK_RANGE then return true end end
		return false
	end
	local function settleExpiry(player,p,now)
		local j=journal(p)
		local c=j.contract
		if c and now>c.deadline then
			j.contract=nil
			j.stats.failed=(j.stats.failed or 0)+1
			return "Your cargo contract expired: the bond of "..c.bond.." coins is forfeit."
		end
		return nil
	end
	local function contract(player,p,item)
		local route=type(item)=="string" and SS.RouteById[item]
		if not route then return "Choose a cargo contract." end
		local j=journal(p)
		local expired=settleExpiry(player,p,os.time())
		if j.contract then return "Finish or abandon your current contract first." end
		if lvl(p)<route.level then return "That route needs Skysailing "..route.level.."." end
		local dest=SS.PortById[route.to]
		if not regionAllowed(p,dest.region) then return regionDenied(dest.region) end -- QC H1
		if not nearDock(player,route.from) then return "Accept contracts at the "..SS.PortById[route.from].name.."." end
		local spec=SS.spec(j.ship)
		if not spec then return "Build a ship at your home slip first." end
		local crates=spec.cargo
		local coins=SS.contractCoins(route,crates)
		local bond=SS.bondFor(coins)
		if (p.coins or 0)<bond then return "The harbourmaster holds a bond of "..bond.." coins." end
		p.coins-=bond
		local now=os.time()
		j.contract={route=route.id,crates=crates,bond=bond,coins=coins,xp=SS.contractXp(route,crates,lvl(p)),deadline=now+SS.contractLimit(route),accepted=now}
		local v=V.byCaptain[player]
		if v and v.pos then
			for _,b in ipairs(SS.PortById[route.from].berths) do
				if SS.distance(b,v.pos)<=SS.DOCK_RANGE then j.contract.loaded,j.contract.sailed=v.id,0 break end
			end
		end
		p.started=true
		return (if expired then expired.."   ·   " else "").."Contract: "..crates.." crates to the "..dest.name.." within "..SS.contractLimit(route).."s (bond "..bond..")"
			..(if j.contract.loaded then ". Loaded aboard." else ". Sail out from here to load them.")
	end

	-- Deck activities -------------------------------------------------------------------
	local function heaveTo(v)
		if v.speed>SS.SLOW then return false,"Heave to (slow below "..SS.knots(SS.SLOW).." knots) first." end
		return true
	end
	-- QC M3: charts, reefs and wrecks over a gated region need that region.
	local function chartOpen(p,ch)
		local key=SS.regionAt(ch.x,ch.z)
		return Data.RegionById[key]==nil or regionAllowed(p,key),key
	end
	local function salvage(player,p)
		local v=vesselOf(player)
		if not v then return "You need to be aboard a ship." end
		local okH,why=heaveTo(v)
		if not okH then return why end
		local near=SS.chartsNear(v.pos,SS.SALVAGE_RANGE,"wreck")[1]
		if not near then return "No wreck within grapple reach." end
		local ch=near.chart
		if v.spec.grapple<ch.wreck then return ch.name.." needs a tier "..ch.wreck.." grapple aboard." end
		if lvl(p)<ch.level then return ch.name.." needs Skysailing "..ch.level.."." end
		local okR,key=chartOpen(p,ch)
		if not okR then return regionDenied(key) end
		local now=os.clock()
		if now<(V.salvageAt[player] or 0) then return "Still hauling the grapple in…" end
		V.wrecks[player]=V.wrecks[player] or {}
		local w=V.wrecks[player][ch.id]
		if w and now<w.regrow and w.hauls>=SS.WRECK_HAULS then return ch.name.." is picked clean for now ("..math.ceil(w.regrow-now).."s)." end
		if not w or now>=w.regrow then w={hauls=0,regrow=now+SS.WRECK_REGROW}; V.wrecks[player][ch.id]=w end
		w.hauls+=1
		V.salvageAt[player]=now+SS.SALVAGE_SECONDS
		local drops=SS.rollSalvage(ch.wreck,roll)
		local parts={}
		for id,n in pairs(drops) do pickup(p,id,n); table.insert(parts,"+"..n.." "..Data.Items[id].name) end
		table.sort(parts)
		local j=journal(p)
		j.stats.hauls=(j.stats.hauls or 0)+1
		local xp=SS.SalvageXp[ch.wreck]
		contributed(player)
		share(v,player,"Skysailing",xp)
		p.started=true
		return "Grapple haul from "..ch.name..": "..(if #parts>0 then table.concat(parts,", ") else "nothing but splinters").."   ·   +"..xp.." Skysailing XP"
	end
	local function fish(player,p)
		local v=vesselOf(player)
		if not v then return "You need to be aboard a ship." end
		local okH,why=heaveTo(v)
		if not okH then return why end
		local near=SS.chartsNear(v.pos,SS.FISH_RANGE,"reef")[1]
		if not near then return "No sky reef below the hull." end
		local ch=near.chart
		local tier=SS.ReefFishing[ch.reef]
		if level(p.xp.Fishing)<tier.fishing then return ch.name.." needs Fishing "..tier.fishing.."." end
		local okR,key=chartOpen(p,ch)
		if not okR then return regionDenied(key) end
		local now=os.clock()
		if now<(V.fishAt[player] or 0) then return "Your line is still out…" end
		V.fishAt[player]=now+SS.FISH_SECONDS
		local c=SS.rollReef(ch.reef,roll)
		pickup(p,c.item,1)
		grantXp(p,"Fishing",c.fishingXp)
		contributed(player)
		share(v,player,"Skysailing",tier.sail)
		local j=journal(p)
		j.stats.fished=(j.stats.fished or 0)+1
		p.started=true
		return "+1 "..Data.Items[c.item].name.." from "..ch.name.."   ·   +"..c.fishingXp.." Fishing XP, +"..tier.sail.." Skysailing XP"
	end
	local function fire(player,p,item)
		local v,ref=vesselOf(player)
		if not v then return "You need to be aboard a ship." end
		if v.spec.cannon<=0 then return "Your ship carries no deck cannons." end
		local gunner=string.sub(ref.role,1,6)=="cannon"
		if not gunner then
			if ref.role~="helm" then return "Take a cannon seat to fire." end
			for _,c in pairs(v.crew) do if string.sub(c.role,1,6)=="cannon" then return "Your gunners have the cannons." end end
		end
		local now=os.clock()
		if now<(V.fireAt[player] or 0) then return "Reloading…" end
		V.fireAt[player]=now+SS.FIRE_COOLDOWN
		local yaw=math.rad(math.clamp(tonumber(item) or 0,-360,360))
		local dir=Vector3.new(math.sin(yaw),0,-math.cos(yaw))
		local origin=v3(v.pos)+Vector3.new(0,v.spec.deck,0)
		-- QC L5: only this ship's corsairs (the captain's and the crew's tickets).
		local owners={}
		for member in pairs(v.crew) do owners[member.UserId]=true end
		local okF,cannon=pcall(function() return ServerStorage:FindFirstChild("IsleCannon") end)
		local reply
		if okF and cannon then
			local okI,r=pcall(cannon.Invoke,cannon,"fire",player,{origin=origin,dir=dir,range=SS.CANNON_RANGE,cone=SS.CANNON_CONE,damage=SS.cannonDamage(v.spec,lvl(p)),owners=owners})
			if okI then reply=r end
		end
		call("fire",{id=v.id,gunner=player,dir=dir})
		contributed(player)
		if type(reply)=="table" and reply.hit then
			return "Broadside! "..tostring(reply.name).." takes "..tostring(reply.damage)..(if reply.killed then " and goes down." else ".")
		end
		return "Broadside! The shot whistles off into the clouds."
	end
	local function trim(player,item)
		local v,ref=vesselOf(player)
		if not v then return "You need to be aboard a ship." end
		if ref.role~="helm" and string.sub(ref.role,1,5)~="sails" then return "Only the helm and the sails crew trim the sails." end
		local t=tonumber(item)
		if not t or t~=t then return "Trim 0-100." end
		local before=v.trim
		v.trim=math.clamp(math.floor(t+0.5),0,100)/100
		if v.trim~=before then contributed(player) end -- QC M1: a real change only
		publish(v)
		return "Sails trimmed to "..math.floor(v.trim*100).."%."
	end
	local function repair(player,p)
		if V.aboard[player] then return "Dock first: the hull is mended ashore." end
		local j=journal(p)
		local spec=SS.spec(j.ship)
		if not spec then return "You have no ship yet." end
		local atDock=nearSlip(player)
		if not atDock then for _,port in ipairs(SS.Ports) do if nearDock(player,port.id) then atDock=true break end end end
		if not atDock then return "Repairs are done at a skydock or your Shipwright's Slip." end
		local missing=spec.hp-(j.hullHp or spec.hp)
		if missing<=0 then return "Your hull is sound ("..spec.hp.."/"..spec.hp..")." end
		local wood=math.min(math.ceil(missing/25),math.max(0,p.items.SkyDriftwood or 0))
		local left=math.max(0,missing-wood*25)
		local coins=math.ceil(left/2)
		if (p.coins or 0)<coins then return "Mending "..missing.." hull points needs "..math.ceil(missing/25).." Sky Driftwood or "..math.ceil(missing/2).." coins." end
		if wood>0 and not spend(p,{SkyDriftwood=wood}) then return "Your driftwood went missing." end
		p.coins-=coins
		j.hullHp=spec.hp
		return "Hull mended to "..spec.hp.."/"..spec.hp..(if wood>0 then "   ·   -"..wood.." Sky Driftwood" else "")..(if coins>0 then "   ·   -"..coins.." coins" else "").."."
	end

	-- Corsairs ----------------------------------------------------------------------------
	local function issuePirate(v,id)
		local player=v.captain
		local book=Sea.book(player)
		if Sea.count(book)>=Data.SeaCreatureCap then return false end
		local side=if roll()<0.5 then -1 else 1
		local look=v.look or {x=0,z=-1}
		local at=v3(v.pos)+Vector3.new(-look.z*side*22,v.spec.deck+2,look.x*side*22)
		book.seq+=1
		book.live[book.seq]={id=id,expires=os.clock()+Data.SeaCreatureLifetime+Sea.GRACE,region="Skyways",pirate=true,vessel=v.id,at={x=at.X,y=at.Y,z=at.Z}}
		pcall(function() player:SetAttribute("SeaCreatureAt",at) end)
		pcall(function() player:SetAttribute("SeaCreatureSpawn",id..":"..book.seq) end)
		return true
	end
	-- QC M6: only corsairs of this ship within PIRATE_REACH batter its hull.
	local function livePirates(v)
		local book=Sea.tickets[v.captain]
		local n=0
		if book and v.pos then
			for _,t in pairs(book.live) do
				if t.pirate and t.vessel==v.id and os.clock()<=t.expires and t.at and SS.distance(t.at,v.pos)<=SS.PIRATE_REACH then n+=1 end
			end
		end
		return n
	end
	function Skysailing.onCorsair(player,p,monster)
		local v=V.byCaptain[player]
		local j=journal(p)
		j.stats.corsairs=(j.stats.corsairs or 0)+1
		share(v,player,"Skysailing",monster.sailingXp or 0)
		return "   ·   +"..(monster.sailingXp or 0).." Skysailing XP"
	end
	local function openSky(pos)
		if pos.z>2000 then return false end
		for _,port in ipairs(SS.Ports) do if SS.distance(port.berth,pos)<SS.PIRATE_CLEAR then return false end end
		return true
	end

	-- The fixed loop ----------------------------------------------------------------------
	local function wreck(v,why)
		local captain=v.captain
		setHp(v,0)
		despawn(v,why)
		local p=profiles[captain]
		if p then journal(p).hullHp=0 end
	end
	local function strike(v,now,reason)
		table.insert(v.strikes,now)
		while v.strikes[1] and now-v.strikes[1]>SS.STRIKE_WINDOW do table.remove(v.strikes,1) end
		if #v.strikes>=SS.STRIKES_MAX then despawn(v,"The harbour wardens tow your ship in ("..reason..").") return true end
		local g=v.good
		local look=v.look or {x=0,z=-1}
		call("reset",{id=v.id,cf=CFrame.lookAt(v3(g),v3(g)+Vector3.new(look.x,0,look.z))})
		v.pos={x=g.x,y=g.y,z=g.z}
		v.allow=0
		return false
	end
	local function chart(v,player,p,pos)
		local j=journal(p)
		local L=lvl(p)
		local out={}
		for _,hit in ipairs(SS.chartsNear(pos,nil)) do
			local ch=hit.chart
			if not j.charted[ch.id] and L>=ch.level and chartOpen(p,ch) then
				j.charted[ch.id]=true
				grantXp(p,"Skysailing",ch.xp)
				table.insert(out,"Charted "..ch.name.."   ·   +"..ch.xp.." Skysailing XP")
			end
		end
		return out
	end
	local function pingOf(player)
		local ok,ping=pcall(function() return player:GetNetworkPing() end)
		return if ok and type(ping)=="number" then ping else 0
	end
	local function stepVessel(v,now)
		local captain=v.captain
		local p=profiles[captain]
		if not p or not captain.Parent then despawn(v,"Your captain has gone. You are set ashore.") return end
		local pose=readPose(v)
		if not pose then despawn(v,"The ship is lost in the clouds. You are set ashore.") return end
		local dt=math.clamp(now-v.good.t,0,SS.ALLOW_CAP)
		if pose.look then v.look={x=pose.look.X,z=pose.look.Z} end
		local pos=pose.position
		local here={x=pos.X,y=pos.Y,z=pos.Z}
		v.allow=SS.accrue(v.allow,v.spec,dt)
		v.grace=SS.graceFor(v.spec,pingOf(captain))
		local okM,reason,flat=SS.checkStep(v.good,here,dt,v.spec,v.allow,v.grace)
		local okA,why=SS.checkAttitude(pose.upY,pose.spin)
		if not okM or not okA then
			if strike(v,now,reason or why) then return end
			v.good.t=now
		else
			v.allow=math.max(0,v.allow-flat)
			v.speed=flat/math.max(0.05,dt)
			if flat>0.5 then v.touched=now end
			local j=journal(p)
			if j.contract and j.contract.loaded==v.id then j.contract.sailed=(j.contract.sailed or 0)+flat end
			v.good={x=here.x,y=here.y,z=here.z,t=now}
			v.pos=here
			v.sample={x=here.x,y=here.y,z=here.z,t=now}
		end
		-- QC M2: the captain stays the network owner (outside a reset hold).
		if pose.owner~=nil and pose.owner~=captain and not pose.holding then call("own",{id=v.id}) end
		-- Crew: re-seat anyone who slipped their seat mid-sky; catch falls.
		local seated=type(pose.seated)=="table" and pose.seated or {}
		for player,c in pairs(v.crew) do
			if not player.Parent or not profiles[player] then
				v.crew[player]=nil; V.aboard[player]=nil
			elseif seated[player]~=c.role then
				local root=rootOf(player)
				local deckY=v.pos.y+v.spec.deck
				if root and (root.Position.Y<deckY-SS.FALL_DEPTH or SS.distance(v.pos,{x=root.Position.X,z=root.Position.Z})>v.spec.length) then
					land(player,v3(v.pos)+Vector3.new(0,v.spec.deck,0))
				end
				call("seat",{id=v.id,player=player,role=c.role})
			end
		end
		for player in pairs(v.crew) do
			local q=live(player)
			if q then
				local lines=chart(v,player,q,v.pos)
				if #lines>0 then push(player,table.concat(lines,"\n")) end
			end
		end
		local region=SS.regionAt(v.pos.x,v.pos.z)
		local weather=SS.weatherFor(workspace:GetAttribute("IsleWeather"),region)
		local dps=SS.weatherDps(weather,v.spec.armour)+SS.PIRATE_HULL_DPS*livePirates(v)*(1-v.spec.armour)
		if dps>0 then
			setHp(v,v.hp-dps*math.min(dt,SS.TICK*2))
			publish(v)
			if v.hp<=0 then wreck(v,"Your hull gives out! The crew is pulled to safety at the nearest dock.") return end
		end
		if lvl(p)>=SS.PIRATE_LEVEL and openSky(v.pos) and now-v.pirateAt>=SS.PIRATE_COOLDOWN and live(captain) then
			if roll()<SS.pirateChance(region,weather)*SS.TICK then
				v.pirateAt=now
				local spawned=0
				for _=1,math.max(1,v.spec.class) do if issuePirate(v,SS.pirateFor(lvl(p),roll)) then spawned+=1 end end
				if spawned>0 then for player in pairs(v.crew) do push(player,"Sky corsairs! "..spawned.." boarding skiff"..(if spawned==1 then "" else "s").." swoop in off the beam.") end end
			end
		end
		local msg=settleExpiry(captain,p,os.time())
		if msg then push(captain,msg) end
		if now-v.touched>SS.IDLE_DESPAWN then despawn(v,"Your ship idled at anchor too long; the dockhands brought it in.") end
	end
	-- One fixed tick (QC H2): the only place travel is validated.
	function Skysailing.loop(now)
		for id in pairs(V.pending) do if call("despawn",{id=id})==true then V.pending[id]=nil end end
		local list={}
		for _,v in pairs(V.byId) do table.insert(list,v) end
		table.sort(list,function(a,b) return a.id<b.id end)
		for _,v in ipairs(list) do
			if V.byId[v.id] then
				local ok,err=pcall(stepVessel,v,now)
				if not ok then (warn or print)("Skysailing vessel "..v.id.." failed: "..tostring(err)) end
			end
		end
	end
	function Skysailing.depart(player)
		local v=V.byCaptain[player]
		if v then despawn(v,"Your captain has left the isles. You are set ashore.") end
		local w=vesselOf(player)
		if w then
			call("unseat",{id=w.id,player=player})
			w.crew[player]=nil
			publish(w)
		end
		V.aboard[player]=nil
	end
	function Skysailing.forget(player)
		Skysailing.depart(player)
		V.fireAt[player],V.fishAt[player],V.salvageAt[player],V.wrecks[player],V.jumpAt[player]=nil,nil,nil,nil,nil
		local now=os.clock()
		for id,ready in pairs(V.launchAt) do if ready<=now then V.launchAt[id]=nil end end
	end
	function Skysailing.drain()
		for _,v in pairs(V.byId) do despawn(v,"The isles are closing; you are set ashore.") end
	end

	function Skysailing.action(player,p,verb,item,prompt)
		refreshFor(player) -- QC H2: the freshest position (never validation)
		if verb=="shipwright" then
			if not prompt then return "Visit the Shipwright's Slip on your home island." end
			if prompt:GetAttribute("OwnerUserId")~=player.UserId then return "Only the owner may commission work here." end
			V.wseq=(V.wseq or 0)+1
			player:SetAttribute("SailShipwright",V.wseq)
			journal(p)
			return "The shipwrights unroll your plans."
		elseif verb=="shipBuild" then return build(player,p,item)
		elseif verb=="sailLaunch" then return launch(player,p,item,prompt)
		elseif verb=="sailDock" then return dock(player,p)
		elseif verb=="sailBoard" then return board(player,p,item,prompt)
		elseif verb=="sailLeave" then return leave(player,p)
		elseif verb=="sailJump" then return jump(player)
		elseif verb=="sailRole" then
			local v,ref=vesselOf(player)
			if not v then return "You are not aboard a ship." end
			if ref.role=="helm" then return "The captain keeps the helm." end
			if item~="sails" and item~="cannons" then return "Choose sails or cannons." end
			if string.sub(ref.role,1,5)==(if item=="sails" then "sails" else "canno") then return "You already work the "..item.."." end
			local role=freeSeat(v,item)
			if not role then return "No free "..item.." seat." end
			call("unseat",{id=v.id,player=player}) -- QC L1: out of the old seat first
			v.crew[player].role,ref.role=role,role
			call("seat",{id=v.id,player=player,role=role})
			attr(player,v,role)
			return "You move to the "..item.."."
		elseif verb=="sailTrim" then return trim(player,item)
		elseif verb=="sailFire" then return fire(player,p,item)
		elseif verb=="sailSalvage" then return salvage(player,p)
		elseif verb=="sailFish" then return fish(player,p)
		elseif verb=="harbourBoard" then
			if not prompt then return "Read the harbour board at a skydock." end
			local port=type(item)=="string" and SS.PortById[item]
			if not port then return "That board is blank." end
			V.bseq=(V.bseq or 0)+1
			player:SetAttribute("SailBoardPort",port.id..":"..V.bseq)
			journal(p)
			return "Cargo contracts at the "..port.name.."."
		elseif verb=="sailContract" then return contract(player,p,item)
		elseif verb=="sailAbandon" then
			local j=journal(p)
			if not j.contract then return "You have no cargo contract." end
			local c=j.contract
			j.contract=nil
			j.stats.failed=(j.stats.failed or 0)+1
			return "Contract abandoned; the bond of "..c.bond.." coins is forfeit."
		elseif verb=="sailRepair" then return repair(player,p)
		elseif verb=="sailCrew" then
			local v=V.byCaptain[player]
			local j=journal(p)
			if item~="open" and item~="closed" then return "Crew policy: open or closed." end
			j.crew=item
			if v then v.policy=item; publish(v) end
			return if item=="open" then "Your gangway is open to crew." else "Your gangway is closed."
		end
		return "Unknown action."
	end
	function Skysailing.state(player,p)
		refreshFor(player)
		local j=journal(p)
		local expired=settleExpiry(player,p,os.time())
		if expired then note(p,expired) end
		local spec=SS.spec(j.ship)
		local nextBy={}
		for _,slot in ipairs(SS.SLOTS) do
			local c=SS.nextFor(j.ship,slot)
			if c then
				local okB,why=SS.canBuild(j.ship,c.id,lvl(p),p.items)
				nextBy[slot]={id=c.id,ok=okB,why=why}
			end
		end
		local c=j.contract
		local v,ref=vesselOf(player)
		local charted={}
		for id in pairs(j.charted) do table.insert(charted,id) end
		table.sort(charted)
		local day=SS.dayOf(os.time())
		local open={}
		for _,port in ipairs(SS.Ports) do open[port.id]=portOpen(p,port) end
		return {level=lvl(p),ship=table.clone(j.ship),spec=spec,hullHp=if v and v.captain==player then math.floor(v.hp) else j.hullHp,next=nextBy,
			charted=charted,stats=table.clone(j.stats),crew=j.crew,ports=open,
			purse={paid=if j.purse.day==day then j.purse.paid else 0,cap=SS.purseDaily(lvl(p))},
			contract=c and {route=c.route,crates=c.crates,bond=c.bond,coins=c.coins,xp=c.xp,left=math.max(0,c.deadline-os.time()),loaded=c.loaded~=nil,
				sailed=math.floor(c.sailed or 0)} or nil,
			sailing=v and {id=v.id,captain=v.captain.UserId,role=ref.role,trim=v.trim,hp=math.floor(v.hp),max=v.spec.hp,speed=math.floor(v.speed*10)/10,
				class=v.spec.class,cannon=v.spec.cannon>0} or nil}
	end
	task.spawn(function()
		while task.wait(SS.TICK) do
			local ok,err=pcall(Skysailing.loop,os.clock())
			if not ok then (warn or print)("Skysailing loop failed: "..tostring(err)) end
		end
	end)
end
-- <<< END Skysailing <<<
------------------------------------------------------------------------------
-- >>> BEGIN Story (Story team; docs/DEPTH-CONTRACT.md §53) >>>
-- "The Sundered Sky" (Data.Story = ST): eight chapters, each advanced only by
-- the current step's own validated event. Profile p.story (ST.migrate):
-- {v, ch, step, base, marks, puzzle, lamps, cut, seq, lockUntil, tries}. The
-- chapter index only moves forward, so every reward is granted once. Verbs:
--   storyTalk <role>        beside that cast NPC (ST.TALK_RADIUS); the first
--                           talk of a chapter checks its requirements
--   storyInspect <piece>    prompt only (story.server.lua set pieces)
--   storyPuzzle <move>      within ST.PUZZLE_RANGE of the puzzle's set piece;
--                           the puzzle state lives here (ST.parseMove whitelist)
--   storyBoss <boss>        prompt only, at the encounter's gate: IsleStoryHost
--                           "open" builds an arena; after ST.WARMUP the boss rises
--                           through IsleStoryCombat "spawn"; the fight is polled
--                           (snapshot + the ST.TICK loop) and ends on a win, a
--                           death, ST.AWAY_SECONDS outside, a timeout, storyLeave
--                           or a disconnect (Story.depart settles a win first).
--   storyLeave              leave the encounter (no penalty; the step stays)
--   storyLamp <Skill>       rub the oldest lamp (ST.lampXp at the skill's level)
--   storyWarp <id>          the Loomheart fast-travel node (story complete;
--                           IsleTravelGate, region access, cooldown, FastTravelAt)
-- Counting steps (collect / kills / craft) compare lifetime totals with the
-- base stored when the step began. beacon / sail steps are marked by hooks in
-- Beaconry.beacon and the Skysailing dock. Quest Points: Journal.questPoints
-- adds ST.points. The helper pin "story" (§33) reads Story.guide.
------------------------------------------------------------------------------
do
	local ST=Data.Story
	local whole=ST.whole
	local function journal(p)
		if type(p.story)~="table" or p.story.v~=ST.VERSION then p.story=ST.migrate(p.story) end
		return p.story
	end
	function Story.migrate(p) p.story=ST.migrate(p.story) end
	local function rootOf(player)
		local character=player.Character
		return character and character:FindFirstChild("HumanoidRootPart")
	end
	local function alive(player)
		local character=player.Character
		local humanoid=character and character:FindFirstChildOfClass("Humanoid")
		return humanoid~=nil and humanoid.Health>0
	end
	local function push(player,message)
		if player and player.Parent and profiles[player] then update:FireClient(player,snapshot(player,message)) end
	end
	-- Fails closed: a missing anchor refuses the action.
	local function nearAnchor(player,name,range)
		local a=Trails.anchor(name)
		local root=rootOf(player)
		if not a or not root then return false end
		local d=root.Position-a.CFrame.Position
		return Vector3.new(d.X,0,d.Z).Magnitude<=range and math.abs(d.Y)<=range
	end
	local function npcNear(player,role)
		local root=rootOf(player)
		if not root then return false end
		local okFind,folder=pcall(function() return workspace:FindFirstChild("Townsfolk") end)
		if not okFind or not folder then return false end
		for _,model in ipairs(folder:GetChildren()) do
			if model:GetAttribute("TownsfolkRole")==role then
				local npcRoot=model:FindFirstChild("HumanoidRootPart")
				if npcRoot and (npcRoot.Position-root.Position).Magnitude<=ST.TALK_RADIUS then return true end
			end
		end
		return false
	end
	local function busy(player)
		for _,key in ipairs({"MinigameGame","LairBoss","RaidRun","RaidLobby",ST.FIGHT_FLAG}) do
			local v=player:GetAttribute(key)
			if type(v)=="string" and v~="" then return true end
		end
		return player:GetAttribute("DungeonInRun")==true
	end
	local function lifetime(p,step)
		if step.kind=="collect" then return whole(p.collection[step.item])
		elseif step.kind=="kills" then return whole(p.bestiary[step.monster])
		elseif step.kind=="craft" then return whole(Journal.counters(p).crafts[step.item]) end
		return 0
	end
	local COUNTED={collect=true,kills=true,craft=true}
	-- have, need for the current step.
	local function measure(p,s,step)
		if COUNTED[step.kind] then return math.max(0,lifetime(p,step)-s.base),step.count end
		if step.kind=="inspect" then
			local n=0
			for _,piece in ipairs(step.pieces) do if s.marks[piece] then n+=1 end end
			return n,#step.pieces
		end
		return 0,1
	end
	local function reqs(p,ch)
		local out,all={},true
		for _,o in ipairs(ch.requires) do
			local have,need=Journal.measure(p,o)
			local met=have>=need
			if not met then all=false end
			table.insert(out,{text=Data.describeCheck(o),met=met,have=math.min(have,need),need=need})
		end
		return out,all
	end
	Story.reqs=reqs
	-- A new current step: counting base, marks, puzzle state, its cutscene.
	local function enterStep(player,p)
		local s=journal(p)
		local _,step=ST.current(s)
		s.marks={}
		s.puzzle=nil
		s.base=0
		if not step then return end
		if COUNTED[step.kind] then s.base=lifetime(p,step) end
		if step.kind=="puzzle" then s.puzzle=ST.puzzleStart(step.puzzle,ST.seedOf(player.UserId)) end
		if step.cut then
			s.seq+=1
			s.cut={id=step.cut,seq=s.seq}
		end
	end
	local function complete(player,p)
		local s=journal(p)
		local ch=ST.Chapters[s.ch]
		local r=ch.rewards
		for id,n in pairs(r.items or {}) do p.items[id]=(p.items[id] or 0)+n end -- unique, untradeable; never collection
		for _,lamp in ipairs(r.lamps or {}) do
			if #s.lamps<ST.MAX_LAMPS then table.insert(s.lamps,{rate=lamp.rate}) end
		end
		s.ch+=1
		s.step=1
		p.started=true
		enterStep(player,p)
		Journal.refresh(p)
		if Features.announce then Features.announce(p,{kind="story",title=ch.index..". "..ch.title,points=r.points}) end
		local parts={"Chapter complete • "..ch.title,"+"..(r.points or 0).." Quest Points"}
		local lamps=#(r.lamps or {})
		if lamps>0 then table.insert(parts,lamps.." XP lamp"..(if lamps==1 then "" else "s").." (rub in Journal › Story)") end
		for id,n in pairs(r.items or {}) do table.insert(parts,(if n>1 then n.."× " else "")..Data.Items[id].name) end
		if r.unlock and r.unlock.warp then table.insert(parts,"fast travel unlocked: "..ST.Warps[r.unlock.warp].name) end
		if ST.done(s) then table.insert(parts,"THE SUNDERED SKY IS COMPLETE") end
		return table.concat(parts,"   ·   ")
	end
	-- Moves past the current step (the only way a step ever changes).
	local function advance(player,p)
		local s=journal(p)
		local ch=ST.Chapters[s.ch]
		if not ch then return nil end
		if s.step>=#ch.steps then return complete(player,p) end
		s.step+=1
		enterStep(player,p)
		p.started=true
		local _,step=ST.current(s)
		return "New objective: "..step.text
	end
	Story.advance=advance
	-- Counting steps finish on their own (strikes, kills, crafts).
	local function settle(player,p)
		local s=journal(p)
		local out
		for _=1,4 do
			local _,step=ST.current(s)
			if not step or not COUNTED[step.kind] then break end
			local have,need=measure(p,s,step)
			if have<need then break end
			out=advance(player,p)
		end
		return out
	end
	Story.settle=settle

	------------------------------------------------------------------------
	-- Encounters.
	------------------------------------------------------------------------
	Story.fights={}
	Story.warpAt={}
	local function bindable(name)
		local fn=ServerStorage:FindFirstChild(name)
		return fn
	end
	local function call(name,op,payload)
		local fn=bindable(name)
		if not fn then return nil end
		local okCall,r=pcall(fn.Invoke,fn,op,payload)
		return if okCall then r else nil
	end
	local function gateOf(boss)
		for _,piece in ipairs(ST.Pieces) do if piece.boss==boss then return piece end end
		return nil
	end
	local function teardown(player,f)
		Story.fights[player]=nil
		call("IsleStoryCombat","despawn",{fight=f.fight})
		call("IsleStoryHost","close",{fight=f.fight})
		pcall(function() player:SetAttribute(ST.FIGHT_FLAG,"") end)
	end
	local function inside(player,f)
		local root=rootOf(player)
		return root~=nil and Vector3.new(root.Position.X-f.center.X,0,root.Position.Z-f.center.Z).Magnitude<=ST.ARENA_RANGE
	end
	-- QC M1: never a move while another instanced activity holds the player.
	local function heldElsewhere(player)
		for _,key in ipairs(ST.BUSY_KEYS) do
			local v=player:GetAttribute(key)
			if type(v)=="string" and v~="" then return true end
		end
		return player:GetAttribute("DungeonInRun")==true
	end
	Story.heldElsewhere=heldElsewhere
	local function returnToGate(player,f)
		local gate=gateOf(f.boss)
		local a=gate and Trails.anchor("Story_"..gate.id)
		local character=player.Character
		local root=rootOf(player)
		if not a or not root or not alive(player) or heldElsewhere(player) then return false end
		player:SetAttribute("FastTravelAt",os.clock()) -- server-driven movement (Aether Mote pickup checks)
		pcall(function() character:PivotTo(CFrame.new(a.CFrame.Position+Vector3.new(0,4,0))) end)
		return true
	end
	local ENDINGS={died="You were struck down. The gate will open again whenever you are ready.",
		left="You left the encounter. The gate will open again whenever you are ready.",
		away="You strayed from the encounter and it collapsed. The gate will open again whenever you are ready.",
		timeout="The encounter collapsed: time ran out. Try again at the gate.",
		error="The encounter could not hold. Try again at the gate."}
	local function finish(player,p,result)
		local f=Story.fights[player]
		if not f then return nil end
		-- QC M1: back to the gate only from inside the arena or by storyLeave; never after an away timeout or a death.
		local back=result=="left" or (result~="died" and result~="away" and inside(player,f))
		teardown(player,f)
		if back then returnToGate(player,f) end
		return ENDINGS[result]
	end
	-- Did the boss fall to this member? Advances the boss step once.
	local function checkWin(player,p,f)
		local status=call("IsleStoryCombat","status",{fight=f.fight})
		if type(status)~="table" or status.alive~=false then return false,status end
		local outcome=type(status.outcome)=="table" and status.outcome or nil
		local credit=outcome and type(outcome.credit)=="table" and outcome.credit[player.UserId]
		if status.result=="win" and type(credit)=="table" and credit.ok==true then
			local s=journal(p)
			local _,step=ST.current(s)
			if s.ch==f.ch and s.step==f.step and step and step.kind=="boss" and step.boss==f.boss then
				return true,status
			end
		end
		return false,status
	end
	-- One fight step for one member; returns a message when something happened.
	-- QC L5: the member is returned to the gate before the step advances (and
	-- its cutscene is named), so the client never sees the move mid-cutscene.
	local function win(player,p,f)
		finish(player,p,"win")
		local msg=ST.Bosses[f.boss].name.." is defeated!   ·   "..(advance(player,p) or "")
		if Crypts.wear then Crypts.wear(player,p,Data.Crypts.WEAR.boss) end -- §60 QC L3: story bosses wear crypt gear too
		return msg
	end
	function Story.tick(player,p)
		local f=Story.fights[player]
		if not f then return nil end
		local now=os.clock()
		-- QC L1: a kill that already happened is settled before the death / away checks.
		if f.state=="live" then
			local won,status=checkWin(player,p,f)
			if won then return win(player,p,f) end
			f.status=status
		end
		if not alive(player) then return finish(player,p,"died") end
		local root=rootOf(player)
		local away=not root or Vector3.new(root.Position.X-f.center.X,0,root.Position.Z-f.center.Z).Magnitude>ST.ARENA_RANGE
		if away then
			f.awayAt=f.awayAt or now
			if now-f.awayAt>=ST.AWAY_SECONDS then return finish(player,p,"away") end
		else
			f.awayAt=nil
		end
		if f.state=="warmup" then
			if now<f.riseAt then return nil end
			local r=call("IsleStoryCombat","spawn",{fight=f.fight,boss=f.boss,center=f.center,members={player.UserId},party=1,
				seed=f.seed,lanterns=f.lanterns})
			if type(r)~="table" or not r.ok then return finish(player,p,"error") end
			f.state="live"
			return ST.Bosses[f.boss].short.." rises!"
		end
		local status=f.status
		if type(status)=="table" and status.alive==false then return finish(player,p,if status.result=="timeout" then "timeout" else "error") end
		if status==nil then return finish(player,p,"error") end
		return nil
	end
	-- Disconnect: settle a kill that already happened, then tear the arena down.
	function Story.depart(player)
		local f=Story.fights[player]
		if not f then return end
		local p=profiles[player]
		if p and f.state=="live" then
			local okW,won=pcall(checkWin,player,p,f)
			if okW and won then teardown(player,f); advance(player,p) return end
		end
		teardown(player,f)
	end
	function Story.forget(player)
		local f=Story.fights[player]
		if f then teardown(player,f) end
		Story.cache[player]=nil
		-- QC L10: expired warp cooldowns go; an unexpired one outlives a quick rejoin.
		local now=os.clock()
		for id,ready in pairs(Story.warpAt) do if ready<=now then Story.warpAt[id]=nil end end
	end
	function Story.drain()
		local list={}
		for player in pairs(Story.fights) do table.insert(list,player) end
		for _,player in ipairs(list) do Story.depart(player) end
	end
	task.spawn(function()
		while true do
			task.wait(ST.TICK)
			local list={}
			for player in pairs(Story.fights) do table.insert(list,player) end
			for _,player in ipairs(list) do
				local p=profiles[player]
				if p then
					local okTick,msg=pcall(Story.tick,player,p)
					if okTick and msg then push(player,msg) end
				else
					Story.forget(player)
				end
			end
		end
	end)

	------------------------------------------------------------------------
	-- Hooks: beacon and dock steps, Quest Points.
	------------------------------------------------------------------------
	function Story.mark(player,p,kind,key)
		local s=journal(p)
		local _,step=ST.current(s)
		if not step or step.kind~=kind then return nil end
		if (kind=="beacon" and step.beacon~=key) or (kind=="sail" and step.port~=key) then return nil end
		local msg=advance(player,p)
		note(p,msg)
		return msg
	end
	if Beaconry.beacon then
		local beacon=Beaconry.beacon
		function Beaconry.beacon(player,p,item,prompt)
			local result=beacon(player,p,item,prompt)
			local state=type(item)=="string" and Beaconry.beacons[item]
			-- QC L3: credit only while standing at the pyre.
			local base=prompt and prompt:FindFirstAncestorWhichIsA("BasePart")
			local root=rootOf(player)
			local near=base and root and (root.Position-base.CFrame.Position).Magnitude<=Data.Beaconry.BEACON_RANGE
			if near and state and state.untilAt and state.untilAt>os.time() then pcall(Story.mark,player,p,"beacon",item) end
			return result
		end
	end
	-- QC L2: the voyage must start at another port (or the home slip).
	function Story.onDock(player,p,port,from)
		if from==port then return end
		pcall(Story.mark,player,p,"sail",port)
	end
	local questPoints=Journal.questPoints
	function Journal.questPoints(p) return questPoints(p)+ST.points(p.story) end

	------------------------------------------------------------------------
	-- Snapshot, guide, refresh.
	------------------------------------------------------------------------
	local function curState(player,p)
		local s=journal(p)
		local ch,step=ST.current(s)
		if not ch then return nil end
		local list,all=reqs(p,ch)
		local have,need=measure(p,s,step)
		return {ch=ch.index,step=s.step,kind=step.kind,npc=step.npc,ready=all,reqs=list,have=have,need=need,
			marks=table.clone(s.marks),text=ST.stepText(step,have,need)}
	end
	function Story.guide(player,p)
		local cur=curState(player,p)
		if not cur then return nil end
		return ST.guide(cur,{access=Systems.accessOf and Systems.accessOf(p) or nil})
	end
	function Story.refresh(player,p)
		local f=Story.fights[player]
		if f then
			local okTick,msg=pcall(Story.tick,player,p)
			if okTick and msg then note(p,msg) end
		end
		local msg=settle(player,p)
		if msg then note(p,msg) end
		if ST.done(journal(p)) and p.helperPin=="story" then p.helperPin=nil end
	end
	-- QC L12: the chapter rows depend only on (chapter, step) and what the
	-- requirements read (XP, quests, contracts); cached on that key.
	Story.cache={} -- [player]; cleared in Story.forget (no weak Instance-keyed tables)
	function Story.rev(p,s)
		local xp=0
		for _,v in pairs(p.xp) do xp+=tonumber(v) or 0 end
		local q=0
		for _ in pairs(p.questsDone or {}) do q+=1 end
		return s.ch..":"..s.step..":"..xp..":"..q..":"..(p.questCompleted or 0)
	end
	function Story.state(player,p)
		local s=journal(p)
		local key=Story.rev(p,s)
		local cached=Story.cache[player]
		local chapters
		if cached and cached.key==key and cached.p==p then chapters=cached.rows
		else
			chapters={}
			for i,ch in ipairs(ST.Chapters) do
				local list,all=reqs(p,ch)
				local status=if i<s.ch then "done" elseif i==s.ch then (if s.step>1 then "active" elseif all then "available" else "locked") else "locked"
				chapters[i]={id=ch.id,status=status,reqs=list}
			end
			Story.cache[player]={key=key,p=p,rows=chapters,builds=((cached and cached.builds) or 0)+1}
		end
		local lamps={}
		for i,l in ipairs(s.lamps) do lamps[i]={rate=l.rate} end
		local puzzle
		local _,stepNow=ST.current(s)
		if stepNow and stepNow.kind=="puzzle" and (not s.puzzle or s.puzzle.id~=stepNow.puzzle) then s.puzzle=ST.puzzleStart(stepNow.puzzle,ST.seedOf(player.UserId)) end -- QC L4
		if s.puzzle then
			puzzle={id=s.puzzle.id,s=table.clone(s.puzzle.s)}
			if s.puzzle.id=="runelock" then
				local sol=ST.runeSolution(ST.seedOf(player.UserId))
				puzzle.clue=sol -- every glyph stone was rubbed to reach the lock
				puzzle.lockIn=math.max(0,s.lockUntil-os.time())
			elseif s.puzzle.id=="mirrors" then
				local lit,path=ST.traceBeam(s.puzzle.s)
				puzzle.lit,puzzle.path=lit,path
			end
		end
		local f=Story.fights[player]
		local cur=curState(player,p)
		if cur then
			local _,step=ST.current(s)
			cur.specs=ST.specsFor(step,{marks=s.marks,access=Systems.accessOf and Systems.accessOf(p) or nil})
		end
		return {cur=cur,chapters=chapters,qp=ST.points(s),qpMax=ST.maxPoints(),lamps=lamps,puzzle=puzzle,cut=s.cut,
			unlocked=ST.unlockedCutscenes(s),done=ST.done(s),warps=if ST.done(s) then {Loomheart=true,Quay=true} else nil,
			fight=f and {boss=f.boss,state=f.state,riseIn=math.max(0,math.ceil(f.riseAt-os.clock()))} or nil,
			pinned=p.helperPin=="story"}
	end

	------------------------------------------------------------------------
	-- Verbs.
	------------------------------------------------------------------------
	local function lampTake(p,skill)
		local s=journal(p)
		if #s.lamps==0 then return "You have no story XP lamps to rub." end
		if type(skill)~="string" or not Data.Skills[skill] or not table.find(Data.SkillOrder,skill) then return "Choose a skill for the lamp." end
		if ST.LAMP_EXCLUDE[skill] then return "A story lamp cannot train "..skill..": earn it through its own activity." end
		local lamp=table.remove(s.lamps,1)
		local xp=ST.lampXp(lamp.rate,level(p.xp[skill]))
		local before=p.xp[skill] or 0
		grantXp(p,skill,xp,"lectern") -- QC M4: flat XP (no pet / council multipliers, no pet XP or rolls)
		xp=math.max(0,(p.xp[skill] or 0)-before)
		return "The lamp flares   ·   +"..xp.." "..skill.." XP"..(if #s.lamps>0 then "   ·   "..#s.lamps.." lamp"..(if #s.lamps==1 then "" else "s").." left" else "")
	end
	local function puzzleMove(player,p,item)
		local s=journal(p)
		local _,step=ST.current(s)
		local mv=ST.parseMove(item)
		if not mv then return "That is not a move this puzzle allows." end
		if not step or step.kind~="puzzle" or step.puzzle~=mv.id then return "That puzzle is not part of your story right now." end
		-- QC L4: a puzzle step whose state went missing starts afresh.
		if not s.puzzle or s.puzzle.id~=mv.id then s.puzzle=ST.puzzleStart(mv.id,ST.seedOf(player.UserId)) end
		local def=ST.Puzzles[mv.id]
		if not nearAnchor(player,"Story_"..def.piece,ST.PUZZLE_RANGE) then return "Stand at the "..def.name.." to work it." end
		local seed=ST.seedOf(player.UserId)
		if mv.op=="reset" then
			s.puzzle=ST.puzzleStart(mv.id,seed)
			return def.name.." is back as you found it."
		end
		if mv.id=="runelock" then
			if mv.op=="set" then
				s.puzzle.s[mv.dial]=mv.rune
				return "Dial "..mv.dial.." set"..(if mv.rune~="" then " to the "..Data.Items[mv.rune].name.." glyph." else " clear.")
			end
			local now=os.time()
			if now<s.lockUntil then return "The dials are still spinning back ("..(s.lockUntil-now).."s)." end
			local need={}
			for i=1,ST.DIALS do
				local r=s.puzzle.s[i]
				if r=="" then return "Set all four dials first." end
				need[r]=(need[r] or 0)+1
			end
			for r,n in pairs(need) do
				if (p.items[r] or 0)<n then return "Each dial takes a bound rune: carry "..n.." "..Data.Items[r].name.."." end
			end
			if not ST.puzzleSolved(s.puzzle,seed) then
				s.lockUntil=now+ST.LOCK_LOCKOUT
				s.tries+=1
				return "The runes spark and the dials grind back. Wrong order: check your rubbings."
			end
			spend(p,need)
			return "The lock sighs open.   ·   "..advance(player,p)
		end
		if mv.id=="stars" then ST.starTurn(s.puzzle.s,mv.ring)
		else s.puzzle.s[mv.mirror]=1-s.puzzle.s[mv.mirror] end
		if ST.puzzleSolved(s.puzzle,seed) then
			return def.name.." clicks into place!   ·   "..advance(player,p)
		end
		return if mv.id=="stars" then "Ring "..mv.ring.." turns, and its neighbour with it." else "The mirror swings on its pivot."
	end
	local function enter(player,p,item,prompt)
		local s=journal(p)
		local _,step=ST.current(s)
		local def=ST.boss(item)
		if not prompt then return "Enter an encounter at its gate." end
		if not def then return "Nothing stirs beyond this gate." end
		if not step or step.kind~="boss" or step.boss~=item then return "The gate is sealed. Your story has not led you here yet." end
		if Story.fights[player] then return "You are already inside an encounter." end
		if busy(player) then return "Finish your lair, raid, minigame or dungeon run first." end
		local block=ST.travelBlock(player) -- QC M3: not aboard a ship nor seated
		if block then return block end
		local r=call("IsleStoryHost","open",{uid=player.UserId,boss=item})
		if type(r)~="table" or not r.ok or typeof(r.spawn)~="CFrame" then return "Every encounter hall is in use. Try again in a moment." end
		local character=player.Character
		if not character then call("IsleStoryHost","close",{fight=r.fight}) return "Return to your island first." end
		-- QC L7: the fight seed mixes the journal, a server counter and the clock.
		Story.fightSeq=(Story.fightSeq or 0)+1
		local seed=(ST.seedOf(player.UserId)+s.seq*7919+Story.fightSeq*104729+math.floor(os.clock()*1000))%2147483647
		Story.fights[player]={fight=r.fight,boss=item,ch=s.ch,step=s.step,state="warmup",riseAt=os.clock()+ST.WARMUP,center=r.center,lanterns=r.lanterns,seed=seed}
		player:SetAttribute(ST.FIGHT_FLAG,item)
		player:SetAttribute("FastTravelAt",os.clock()) -- server-driven movement (Aether Mote pickup checks)
		pcall(function() character:PivotTo(r.spawn) end)
		return "You step into "..def.name.."'s domain. It stirs…"
	end
	local function warp(player,p,item)
		local s=journal(p)
		local w=type(item)=="string" and ST.Warps[item]
		if not w then return "Choose a destination." end
		if not ST.done(s) then return "The Loomheart opens to those who finish The Sundered Sky." end
		if not regionAllowed(p,w.region) then return regionDenied(w.region) end
		if busy(player) then return "Finish your encounter, lair, raid, minigame or dungeon run first." end
		local block=ST.travelBlock(player) -- QC M3
		if block then return block end
		-- QC L8 (lead decision): only from a Loomheart / Loomstone dais.
		if not (nearAnchor(player,ST.Warps.Loomheart.anchor,ST.LOOM_RANGE) or nearAnchor(player,ST.Warps.Quay.anchor,ST.LOOM_RANGE)) then
			return "Stand at the Loomheart or the Loomstone to travel the thread."
		end
		local now=os.clock()
		local ready=Story.warpAt[player.UserId]
		if ready and now<ready then return "The thread is still settling ("..math.ceil(ready-now).."s)." end
		local gate=ServerStorage:FindFirstChild("IsleTravelGate")
		if not gate then return "The Loomheart will not open right now." end
		local okGate,verdict=pcall(gate.Invoke,gate,player)
		if not okGate or verdict~=true then return if okGate and type(verdict)=="string" then verdict else "The Loomheart will not open right now." end
		local a=Trails.anchor(w.anchor)
		local character=player.Character
		local root=rootOf(player)
		if not a or not root then return "The Loomheart will not open right now." end
		Story.warpAt[player.UserId]=now+ST.WARP_COOLDOWN
		player:SetAttribute("FastTravelAt",os.clock()) -- known fast travel (Aether Mote pickup checks)
		character:PivotTo(CFrame.new(a.CFrame.Position+Vector3.new(0,4,0)))
		root.AssemblyLinearVelocity=Vector3.zero
		return "The thread carries you to "..w.name.."."
	end
	function Story.action(player,p,verb,item,prompt)
		local s=journal(p)
		if verb=="storyLamp" then return lampTake(p,item)
		elseif verb=="storyWarp" then return warp(player,p,item)
		elseif verb=="storyLeave" then
			if not Story.fights[player] then return "You are not inside an encounter." end
			return finish(player,p,"left")
		end
		if ST.done(s) and verb~="storyTalk" then return "The Sundered Sky is complete." end
		local ch,step=ST.current(s)
		if verb=="storyTalk" then
			local c=type(item)=="string" and ST.CastByRole[item]
			if not c then return "There is no one by that name here." end
			if not npcNear(player,item) then return "Find "..c.name.." to do that." end
			if not step or step.kind~="talk" or step.npc~=item then return c.name..": \""..c.greet.."\"" end
			if s.step==1 then
				local _,all=reqs(p,ch)
				if not all then
					for _,r in ipairs((reqs(p,ch))) do if not r.met then return ch.title.." requires: "..r.text.."." end end
				end
			end
			local reply=c.name..": \""..step.lines.."\""
			return reply.."   ·   "..advance(player,p)
		elseif verb=="storyInspect" then
			local piece=type(item)=="string" and ST.PieceById[item]
			if not prompt or not piece then return "Inspect it in person." end
			if not step or step.kind~="inspect" or not table.find(step.pieces,item) then return "Nothing here speaks to you yet." end
			if s.marks[item] then return "You have already studied this." end
			s.marks[item]=true
			local text="You study the "..piece.prompt[2].."."
			local dial=tonumber(string.match(item,"^GlyphStone(%d)$"))
			if dial then
				local rune=ST.runeSolution(ST.seedOf(player.UserId))[dial]
				text="Your rubbing shows the "..Data.Items[rune].name.." glyph, cut beside "..dial.." notch"..(if dial==1 then "" else "es").."."
			elseif string.sub(item,1,10)=="LoomThread" then
				text="You knot the frayed thread back to itself. It holds."
			end
			local have,need=measure(p,s,step)
			if have>=need then return text.."   ·   "..advance(player,p) end
			return text.."   ·   "..have.."/"..need
		elseif verb=="storyPuzzle" then
			return puzzleMove(player,p,item)
		elseif verb=="storyBoss" then
			return enter(player,p,item,prompt)
		end
		return "Unknown action."
	end
end
-- <<< END Story <<<

-- >>> BEGIN Hollow Crypts (Crypts team; docs/DEPTH-CONTRACT.md §60) >>>
-- The Hollow Crypts (Data.Crypts = CR). Profile p.crypts (CR.migrate):
-- {v, kc, pb, chests, deaths, log, wear, seq, run?}. Verbs:
--   cryptTravel <Barrows|Reach>  prompt only, at the Barrowgate (Warden Reach)
--                                or the Hollowmere return dais (travel guards,
--                                busy states, FastTravelAt)
--   cryptDig <warden>            prompt only, at the mound (Combat CR.COMBAT):
--                                starts a run if none; the hidden Warden's mound
--                                opens the tunnel, any other summons its Warden
--                                into an instanced chamber after CR.WARMUP (a
--                                crewmate may join by digging the same mound);
--                                a Warden credited this run refuses the dig
--   cryptDoor <dir>[:<option>]   inside the tunnel: walk through a door; a sealed
--                                door answers with its rune puzzle, an option
--                                solves it (wrong: CR.WRONG_DAMAGE, a new riddle)
--   cryptChest                   prompt only, in the chest room: wakes the hidden
--                                Warden, then (once it is credited) pays the chest
--   cryptLeave                   leave the chamber / tunnel (the run is kept)
--   cryptRepair [<piece>|all]    at the Barrowsmith: worn pieces -> pristine for
--                                coins + Gravedust (CR.repairCost; a coin sink)
-- Fights end on a win (credit settled per member: CR.credit), a death, CR.AWAY_SECONDS
-- outside, a timeout, cryptLeave or a disconnect (Crypts.depart settles a win
-- first); shutdown (Crypts.drain) settles wins and tears every instance down.
-- Everything a run earns lives in the journal, so the lease saves it whole.
------------------------------------------------------------------------------
do
	local CR=Data.Crypts
	local whole=CR.whole
	local function journal(p)
		if type(p.crypts)~="table" or p.crypts.v~=CR.VERSION then p.crypts=CR.migrate(p.crypts) end
		return p.crypts
	end
	Crypts.of=journal
	function Crypts.migrate(p) p.crypts=CR.migrate(p.crypts) end
	local function rootOf(player)
		local character=player.Character
		return character and character:FindFirstChild("HumanoidRootPart")
	end
	local function humanoidOf(player)
		local character=player.Character
		return character and character:FindFirstChildOfClass("Humanoid")
	end
	local function alive(player)
		local humanoid=humanoidOf(player)
		return humanoid~=nil and humanoid.Health>0
	end
	-- QC L8: messages raised while an instance steps are queued and sent after
	-- the step (a push builds a snapshot, which polls the instance again).
	local function send(player,message)
		if player and player.Parent and profiles[player] then update:FireClient(player,snapshot(player,message)) end
	end
	local function push(player,message)
		if Crypts.queue then table.insert(Crypts.queue,{player,message}) return end
		send(player,message)
	end
	local function invoke(name,op,payload)
		local fn=ServerStorage:FindFirstChild(name)
		if not fn then return nil end
		local okCall,r=pcall(fn.Invoke,fn,op,payload)
		return if okCall then r else nil
	end
	local function host(op,payload) return invoke("IsleCryptHost",op,payload) end
	local function combat(op,payload) return invoke("IsleCryptCombat",op,payload) end
	-- Anchors: Warden Reach (Islands: the Barrowgate, the Barrowsmith) and the pocket isle (AetherIsles).
	function Crypts.anchor(name)
		local found
		pcall(function()
			local islands=workspace:FindFirstChild("Islands")
			found=islands and islands:FindFirstChild("Anchor_"..name,true)
			if not found then
				local root=workspace:FindFirstChild("AetherIsles")
				local isle=root and root:FindFirstChild(CR.ISLE.name)
				found=isle and isle:FindFirstChild("Anchor_"..name,true)
			end
		end)
		return found
	end
	-- Fails closed: a missing anchor refuses.
	local function near(player,name,range)
		local a=Crypts.anchor(name)
		local root=rootOf(player)
		if not a or not root then return false end
		local okPos,at=pcall(function() return a.CFrame.Position end)
		if not okPos then return false end
		local d=root.Position-at
		return Vector3.new(d.X,0,d.Z).Magnitude<=range and math.abs(d.Y)<=range
	end
	local function move(player,cf)
		local character=player.Character
		local root=rootOf(player)
		if not character or not root then return false end
		player:SetAttribute("FastTravelAt",os.clock()) -- server-driven movement (Aether Mote pickup checks)
		pcall(function() character:PivotTo(cf) end)
		pcall(function() root.AssemblyLinearVelocity=Vector3.zero end)
		return true
	end
	local function toAnchor(player,name)
		local a=Crypts.anchor(name)
		if not a then return false end
		return move(player,CFrame.new(a.CFrame.Position+Vector3.new(0,4,0)))
	end

	------------------------------------------------------------------------
	-- Instances: chambers (a Warden fight) and tunnels (the maze + the chest).
	------------------------------------------------------------------------
	Crypts.fights={}   -- [id] = {id, kind, warden, members = {[uid] = Player}, runIds, host, center, spawn, lanterns, state, riseAt, seed, settled, awayAt, puzzle?, lockUntil?}
	Crypts.at={}       -- [Player] = instance id
	Crypts.reward={}   -- [Player] = the last chest (sent once in the snapshot)
	Crypts.seq=0
	local function count(t) local n=0 for _ in pairs(t) do n+=1 end return n end
	local function setFlag(player,id)
		pcall(function() player:SetAttribute(CR.FLAG,id or "") end)
	end
	local function hudOf(player)
		local id=Crypts.at[player]
		local f=id and Crypts.fights[id]
		if not f then pcall(function() player:SetAttribute(CR.HUD,"") end) return end
		local t={kind=f.kind,state=f.state,warden=f.warden}
		pcall(function() player:SetAttribute(CR.HUD,CR.hudText(t)) end)
	end
	local function inside(player,f)
		local root=rootOf(player)
		return root~=nil and Vector3.new(root.Position.X-f.center.X,0,root.Position.Z-f.center.Z).Magnitude<=CR.ARENA_RANGE
	end
	local function heldElsewhere(player)
		return CR.busy(function(k) return player:GetAttribute(k) end)~=nil
	end
	-- Back to the barrows (the return landing on Hollowmere), only when alive and free.
	local function returnHome(player)
		if not player.Parent or not alive(player) or heldElsewhere(player) then return false end
		return toAnchor(player,"Waypoint_Hollowmere")
	end
	local function teardown(f)
		Crypts.fights[f.id]=nil
		combat("despawn",{fight=f.id})
		host("close",{id=f.id})
		for uid,player in pairs(f.members) do
			f.members[uid]=nil
			if Crypts.at[player]==f.id then Crypts.at[player]=nil end
			setFlag(player,nil)
			hudOf(player)
		end
	end
	local ENDINGS={died="You fell in the crypts. Your run is kept: dig again when you are ready.",
		left="You climb out of the crypt. Your run is kept.",
		away="You strayed from the crypt and it sealed behind you. Your run is kept.",
		timeout="The Warden sinks back into its grave: time ran out. Dig again to retry.",
		error="The crypt could not hold. Dig again to retry.",
		idle="The tunnel collapses behind you after too long without a step. Your run is kept: dig the mound again.",
		expired="Your crypt run crumbles to dust: too long has passed since it began."}
	-- Removes one member (no credit). back = return them to the barrows.
	local function removeMember(f,uid,reason)
		local player=f.members[uid]
		if not player then return nil end
		f.members[uid]=nil
		if Crypts.at[player]==f.id then Crypts.at[player]=nil end
		setFlag(player,nil)
		hudOf(player)
		local p=profiles[player]
		if reason=="died" and p then local s=journal(p); s.deaths=math.min(CR.MAX_KC,s.deaths+1) end
		if reason=="left" or reason=="win" or reason=="chest" or reason=="idle" or reason=="expired" or ((reason=="timeout" or reason=="error") and inside(player,f)) then returnHome(player) end
		if next(f.members)==nil then teardown(f) end
		return ENDINGS[reason]
	end
	local function finishAll(f,reason)
		local msgs={}
		for uid,player in pairs(f.members) do msgs[player]=removeMember(f,uid,reason) end
		if Crypts.fights[f.id] then teardown(f) end
		for player,msg in pairs(msgs) do if msg then push(player,msg) end end
	end
	local function enter(player,f)
		Crypts.at[player]=f.id
		setFlag(player,f.id)
		hudOf(player)
		move(player,f.spawn)
	end
	-- The tunnel room re-dresses for the run's current cell.
	local function redress(f,run)
		local maze=CR.maze(run.seed)
		local cell=run.tunnel.cell
		host("room",{id=f.id,cell=cell,doors=CR.roomDoors(maze,cell,run.tunnel.solved),chest=cell==maze.chest})
	end

	------------------------------------------------------------------------
	-- Credit and the per-player run.
	------------------------------------------------------------------------
	local REASON={alive="you were down",damage="you dealt no damage",share="your share was under "..math.floor(CR.MIN_SHARE*100).."%"}
	local function creditMember(player,p,f,c,outcome)
		local def=CR.Wardens[f.warden]
		if type(c)~="table" or c.ok~=true then
			return def.short.." falls, but you earned no credit ("..(REASON[type(c)=="table" and c.reason or "damage"] or "no credit")..")."
		end
		local s=journal(p)
		local run=s.run
		if not run or run.id~=f.runIds[player.UserId] then return def.short.." falls, but your run had already ended." end
		if CR.expired(run,os.time()) then s.run=nil return def.short.." falls, but your run had already crumbled." end -- QC M5
		if run.credited[f.warden] then return def.short.." already rested this run." end
		run.credited[f.warden]=true
		run.damage=math.min(CR.MAX_DAMAGE,run.damage+whole(c.damage))
		local seconds=math.clamp(math.floor(tonumber(outcome.seconds) or def.duration),1,def.duration)
		local pb=CR.recordKill(s,f.warden,seconds)
		Logs.event(p,"kill",f.warden)
		-- §45: solo / party tasks use the fight's participants.
		if Feats.record then Feats.record(player,p,{source="crypt",id=f.id,boss=f.warden,seconds=seconds,party=tonumber(outcome.members),feat=c.feat}) end
		Crypts.wear(player,p,CR.WEAR.boss)
		p.started=true
		local n=CR.creditedCount(run)
		return def.short.." is laid to rest in "..CR.formatTime(seconds)..(if pb then " (personal best!)" else "").."   ·   Wardens this run "..n.."/"..#CR.Order
			..(if f.kind=="tunnel" then "   ·   The chest is unsealed." elseif n==#CR.Order-1 then "   ·   One Warden still waits below: find the tunnel." else "")
	end
	-- Settles a won fight for every member still inside (once each).
	local function settleWin(f,status)
		local outcome=type(status.outcome)=="table" and status.outcome or {}
		local credit=type(outcome.credit)=="table" and outcome.credit or {}
		local msgs={}
		for uid,player in pairs(f.members) do
			if not f.settled[uid] then
				f.settled[uid]=true
				local p=profiles[player]
				if p then msgs[player]=creditMember(player,p,f,credit[uid],outcome) end
			end
		end
		return msgs
	end
	local function checkWin(f)
		local status=combat("status",{fight=f.id})
		if type(status)~="table" then return nil,nil end
		if status.alive==false and status.result=="win" then return true,status end
		return false,status
	end
	local function rise(f)
		local list={}
		for uid in pairs(f.members) do table.insert(list,uid) end
		table.sort(list)
		local r=combat("spawn",{fight=f.id,warden=f.warden,center=f.center,members=list,party=#list,seed=f.seed,lanterns=f.lanterns})
		if type(r)~="table" or not r.ok then return false end
		f.state="live"
		return true
	end

	------------------------------------------------------------------------
	-- The loop: one step per instance.
	------------------------------------------------------------------------
	function Crypts.step(f)
		local now=os.clock()
		-- QC M5: a tunnel whose run crumbled, or idle CR.TUNNEL_IDLE without a door /
		-- chest verb, collapses (the run is kept unless it expired).
		if f.kind=="tunnel" then
			local hostPlayer=f.members[f.host]
			local hp=hostPlayer and profiles[hostPlayer]
			local run=hp and journal(hp).run
			if hp and (not run or CR.expired(run,os.time())) then
				if run then journal(hp).run=nil end
				finishAll(f,"expired")
				return
			end
			if f.state=="tunnel" and now-(f.lastAction or now)>=CR.TUNNEL_IDLE then finishAll(f,"idle") return end
		end
		if f.state=="live" then
			local won,status=checkWin(f)
			if won then
				local msgs=settleWin(f,status)
				if f.kind=="tunnel" then
					f.state="tunnel"
					f.status=nil
					for _,player in pairs(f.members) do hudOf(player) end
					for player,msg in pairs(msgs) do push(player,msg) end
				else
					for player,msg in pairs(msgs) do push(player,msg) end
					finishAll(f,"win")
				end
				return
			end
			f.status=status
			if status==nil then finishAll(f,"error") return end
			if status.alive==false then finishAll(f,if status.result=="timeout" then "timeout" else "error") return end
		end
		for uid,player in pairs(f.members) do
			if not player.Parent then
				removeMember(f,uid,"left")
			elseif not alive(player) then
				local msg=removeMember(f,uid,"died")
				if msg then push(player,msg) end
			elseif not inside(player,f) then
				f.awayAt[uid]=f.awayAt[uid] or now
				if now-f.awayAt[uid]>=CR.AWAY_SECONDS then
					local msg=removeMember(f,uid,"away")
					if msg then push(player,msg) end
				end
			else
				f.awayAt[uid]=nil
			end
		end
		if not Crypts.fights[f.id] then return end
		if f.state=="warmup" and now>=f.riseAt then
			if rise(f) then
				for _,player in pairs(f.members) do hudOf(player); push(player,CR.Wardens[f.warden].short.." rises from the grave!") end
			else
				finishAll(f,"error")
			end
		end
	end
	-- Disconnect: settle a kill that already happened, then leave (no penalty beyond the death rule).
	function Crypts.depart(player)
		local id=Crypts.at[player]
		local f=id and Crypts.fights[id]
		if not f then Crypts.at[player]=nil return end
		if f.state=="live" then
			local okW,won,status=pcall(checkWin,f)
			if okW and won and not f.settled[player.UserId] then
				f.settled[player.UserId]=true
				local p=profiles[player]
				local outcome=type(status.outcome)=="table" and status.outcome or {}
				if p then pcall(creditMember,player,p,f,(outcome.credit or {})[player.UserId],outcome) end
			end
		end
		removeMember(f,player.UserId,"left")
	end
	function Crypts.forget(player)
		local id=Crypts.at[player]
		local f=id and Crypts.fights[id]
		if f then removeMember(f,player.UserId,"left") end
		Crypts.at[player]=nil
		Crypts.reward[player]=nil
	end
	-- QC L8: one guarded step; pushes raised by it go out afterwards.
	function Crypts.poll(f)
		if Crypts.queue then return end
		Crypts.queue={}
		local okStep,err=pcall(Crypts.step,f)
		local q=Crypts.queue
		Crypts.queue=nil
		for _,e in ipairs(q) do send(e[1],e[2]) end
		if not okStep then warn("[Crypts] step failed: "..tostring(err)) end
	end
	function Crypts.drain()
		local list={}
		for _,f in pairs(Crypts.fights) do table.insert(list,f) end
		for _,f in ipairs(list) do
			if f.state=="live" then
				local okW,won,status=pcall(checkWin,f)
				if okW and won then pcall(settleWin,f,status) end
			end
			teardown(f)
		end
	end
	task.spawn(function()
		while true do
			task.wait(CR.TICK)
			local list={}
			for _,f in pairs(Crypts.fights) do table.insert(list,f) end
			for _,f in ipairs(list) do
				if Crypts.fights[f.id] then Crypts.poll(f) end
			end
		end
	end)

	------------------------------------------------------------------------
	-- Wear and repair.
	------------------------------------------------------------------------
	-- Wears every equipped crypt piece by `amount` charges: a pristine copy turns
	-- into its worn twin first (untradeable); a spent piece is unequipped.
	-- QC L6: references to an id that has no copies left follow it to its twin
	-- (equipped slots, the held weapon, hotbar slots, wardrobe loadouts).
	function Crypts.rename(p,from,to,slot)
		if slot then p.equipment[slot]=to end
		if whole(p.items[from])>0 then return end
		for k,v in pairs(p.equipment) do if v==from then p.equipment[k]=to end end
		if p.held==from then p.held=to end
		if type(p.hotbar)=="table" then for k,v in pairs(p.hotbar) do if v==from then p.hotbar[k]=to end end end
		local w=type(p.wardrobe)=="table" and p.wardrobe
		if w and type(w.sets)=="table" then
			for _,set in pairs(w.sets) do
				if type(set)=="table" then for k,v in pairs(set) do if v==from then set[k]=to end end end
			end
		end
	end
	function Crypts.wear(player,p,amount)
		local s=journal(p)
		local spent={}
		for _,slot in ipairs(CR.SLOTS) do
			local id=p.equipment and p.equipment[slot]
			local info=type(id)=="string" and CR.PieceOf[id]
			if info and (p.items[id] or 0)>0 then
				local worn=info.worn
				if id==info.pristine then
					-- QC M2: a fresh conversion with no other worn copy starts a new meter.
					if whole(p.items[worn])==0 then s.wear[worn]=0 end
					p.items[id]-=1
					if p.items[id]<=0 then p.items[id]=nil end
					p.items[worn]=(p.items[worn] or 0)+1
					Crypts.rename(p,id,worn,slot)
					s.wear[worn]=s.wear[worn] or 0
				end
				s.wear[worn]=math.min(CR.MAX_WEAR,whole(s.wear[worn])+whole(amount))
				if s.wear[worn]>=CR.MAX_WEAR then
					p.equipment[slot]=nil
					table.insert(spent,Data.Items[worn].name)
				end
			end
		end
		if #spent>0 then note(p,table.concat(spent,", ").." "..(if #spent>1 then "are" else "is").." spent. The Barrowsmith on Warden Reach can repair "..(if #spent>1 then "them" else "it")..".") end
		return spent
	end
	-- QC M1: every equip path asks the one shared rule (Data.Crypts.canEquip).
	function Crypts.equipBlock(p,id)
		journal(p)
		return CR.canEquip(p,id)
	end
	-- The repair quote for every worn piece held: {{id, count, wear, coins, dust}}, totals.
	function Crypts.quote(p,only)
		local s=journal(p)
		local rows,coins,dust={},0,0
		for _,pristine in ipairs(CR.Pieces) do
			local worn=CR.PieceOf[pristine].worn
			local n=whole(p.items[worn])
			if n>0 and (only==nil or only==worn or only==pristine) then
				local c,d=CR.repairCost(worn,s.wear[worn],n)
				table.insert(rows,{id=worn,count=n,wear=whole(s.wear[worn]),coins=c,dust=d,each=c//n,eachDust=d//n})
				coins+=c; dust+=d
			end
		end
		return rows,coins,dust
	end
	local function repair(player,p,item)
		if not near(player,"NPC_"..CR.SMITH,CR.REPAIR_RANGE) then return "Find the Barrowsmith beside the Barrowgate on Warden Reach." end
		local only=if type(item)=="string" and item~="" and item~="all" then item else nil
		if only and not CR.PieceOf[only] then return "That is not a crypt piece." end
		local rows,coins,dust=Crypts.quote(p,only)
		if #rows==0 then return "Nothing of yours needs mending." end
		if p.coins<coins then return "Repairs cost "..coins.." coins and "..dust.." Gravedust; your purse holds "..math.floor(p.coins).."." end
		if (p.items.Gravedust or 0)<dust then return "Repairs need "..dust.." Gravedust; you carry "..whole(p.items.Gravedust).."." end
		p.coins-=coins
		p.items.Gravedust-=dust
		if p.items.Gravedust<=0 then p.items.Gravedust=nil end
		local s=journal(p)
		for _,row in ipairs(rows) do
			local pristine=CR.PieceOf[row.id].pristine
			p.items[row.id]=nil
			p.items[pristine]=(p.items[pristine] or 0)+row.count
			s.wear[row.id]=nil
			Crypts.rename(p,row.id,pristine) -- QC L6: equipped slots, held weapon, hotbar and wardrobe follow
		end
		p.bankRevision=(p.bankRevision or 0)+1
		local copies=0
		for _,row in ipairs(rows) do copies+=row.count end
		return "The Barrowsmith mends "..#rows.." piece"..(if #rows>1 then "s" else "").." ("..copies.." cop"..(if copies>1 then "ies" else "y")..", priced per copy) for "..coins.." coins and "..dust.." Gravedust. Pristine again (and tradeable)."
	end

	------------------------------------------------------------------------
	-- Verbs.
	------------------------------------------------------------------------
	local function startRun(player,s)
		local now=os.time()
		local msg
		if s.run and CR.expired(s.run,now) then s.run=nil; msg="Your last crypt run crumbled to dust." end
		if not s.run then
			s.seq+=1
			s.run=CR.newRun(CR.seedOf(player.UserId,s.seq,math.floor(os.clock()*1000)),now,s.seq)
		end
		return s.run,msg
	end
	local function nextSeed(run)
		Crypts.seq+=1
		return (whole(run.seed)*31+Crypts.seq*7919+math.floor(os.clock()*1000))%2147483646+1
	end
	local function enterTunnel(player,p,s)
		local run=s.run
		local maze=CR.maze(run.seed)
		if run.tunnel.cell<1 then run.tunnel.cell=maze.entry end
		local r=host("open",{uid=player.UserId,warden=run.hidden,kind="tunnel"})
		if type(r)~="table" or not r.ok then return if type(r)=="table" and r.reason=="capacity" then "The tunnels are crowded; try again shortly." else "The ground will not give." end
		local f={id=r.id,kind="tunnel",warden=run.hidden,members={[player.UserId]=player},runIds={[player.UserId]=run.id},host=player.UserId,
			center=r.center,spawn=r.spawn,lanterns=r.lanterns,state="tunnel",seed=nextSeed(run),settled={},awayAt={},lastAction=os.clock()}
		Crypts.fights[f.id]=f
		redress(f,run)
		enter(player,f)
		local def=CR.Wardens[run.hidden]
		return "The mound gives way beneath your spade: a tunnel! "..def.short.."'s barrow hides the way to the chest."
	end
	local function dig(player,p,item,prompt)
		if not prompt then return "Dig at the mound itself." end
		local def=CR.warden(item)
		if not def then return "There is no barrow by that name." end
		if level(p.xp.Combat)<CR.COMBAT then return "The barrows only open for Combat "..CR.COMBAT.."." end
		if Crypts.at[player] then return "You are already inside the crypts." end
		local busy=CR.busy(function(k) return player:GetAttribute(k) end) or Data.Story.travelBlock(player)
		if busy then return busy end
		if not near(player,"Mound_"..item,CR.DIG_RANGE) then return "Stand at "..def.short.."'s mound to dig." end
		local s=journal(p)
		local run,crumbled=startRun(player,s)
		local outcome=CR.digOutcome(run,item)
		if outcome=="tunnel" then return enterTunnel(player,p,s) end
		if outcome~="fight" then return outcome end
		-- A crewmate digging the same mound during the warmup joins the fight (duo).
		local coop=player:GetAttribute("CoopId")
		if type(coop)=="string" and coop~="" then
			for _,f in pairs(Crypts.fights) do
				if f.kind=="chamber" and f.warden==item and f.state=="warmup" and count(f.members)<CR.MAX_PARTY then
					local hostPlayer=f.members[f.host]
					if hostPlayer and hostPlayer:GetAttribute("CoopId")==coop then
						f.members[player.UserId]=player
						f.runIds[player.UserId]=run.id
						run.attempts[item]=math.min(999,whole(run.attempts[item])+1)
						enter(player,f)
						return "You join "..tostring(hostPlayer.Name or "your crewmate").." in "..def.short.."'s crypt."
					end
				end
			end
		end
		local r=host("open",{uid=player.UserId,warden=item,kind="chamber"})
		if type(r)~="table" or not r.ok then return if type(r)=="table" and r.reason=="capacity" then "The crypts are crowded; try again shortly." else "The mound will not open." end
		local f={id=r.id,kind="chamber",warden=item,members={[player.UserId]=player},runIds={[player.UserId]=run.id},host=player.UserId,
			center=r.center,spawn=r.spawn,lanterns=r.lanterns,state="warmup",riseAt=os.clock()+CR.WARMUP,seed=nextSeed(run),settled={},awayAt={}}
		Crypts.fights[f.id]=f
		run.attempts[item]=math.min(999,whole(run.attempts[item])+1)
		enter(player,f)
		return (if crumbled then crumbled.."   ·   " else "").."Your spade bites into "..def.short.."'s mound... the barrow opens. "..def.name.." stirs!"
	end
	local function myTunnel(player,p)
		local id=Crypts.at[player]
		local f=id and Crypts.fights[id]
		if not f or f.kind~="tunnel" then return nil,"You are not in the tunnels." end
		local run=journal(p).run
		if not run or run.id~=f.runIds[player.UserId] then return nil,"Your run has ended." end
		return f,run
	end
	local function door(player,p,item)
		local f,run=myTunnel(player,p)
		if not f then return run end
		if f.state~="tunnel" then return "Not while a Warden stands before you." end
		if not inside(player,f) then return "Step back into the room first." end
		f.lastAction=os.clock() -- QC M5
		local dir,opt=CR.parseDoor(item)
		if not dir then return "Choose a door." end
		local maze=CR.maze(run.seed)
		local cell=run.tunnel.cell
		local nb=CR.neighbour(cell,dir)
		if not nb or not maze.open[cell][dir] then return "A solid wall." end
		local key=CR.doorKey(cell,nb)
		if maze.seals[key] and not run.tunnel.solved[key] then
			local tries=whole(run.tunnel.tries[key])
			local pz=CR.puzzle(run.seed,key,tries)
			if not opt then
				f.puzzle={dir=dir,key=key,tries=tries}
				return "The door is sealed: "..pz.prompt
			end
			if os.time()<whole(run.tunnel.lockUntil) then return "The seal is still crackling. Wait a moment." end -- QC L5: on the run
			if opt~=pz.answer then
				run.tunnel.tries[key]=math.min(999,tries+1)
				run.tunnel.lockUntil=os.time()+CR.WRONG_LOCK
				f.puzzle={dir=dir,key=key,tries=tries+1}
				local humanoid=humanoidOf(player)
				if humanoid then humanoid.Health=math.max(1,humanoid.Health-humanoid.MaxHealth*CR.WRONG_DAMAGE) end
				return "Wrong rune! The seal lashes out, and its riddle shifts."
			end
			run.tunnel.solved[key]=true
		end
		f.puzzle=nil
		run.tunnel.cell=nb
		redress(f,run)
		move(player,f.spawn)
		if nb==maze.chest then return "You reach the heart of the barrows. The chest waits." end
		return "You pass through the "..({N="north",E="east",S="south",W="west"})[dir].." door."
	end
	local function chest(player,p,prompt)
		if not prompt then return "Open the chest itself." end
		local f,run=myTunnel(player,p)
		if not f then return run end
		local maze=CR.maze(run.seed)
		if run.tunnel.cell~=maze.chest then return "The chest is not in this room." end
		f.lastAction=os.clock() -- QC M5
		if CR.expired(run,os.time()) then journal(p).run=nil; removeMember(f,player.UserId,"expired") return ENDINGS.expired end
		local def=CR.Wardens[run.hidden]
		if not run.credited[run.hidden] then
			if f.state~="tunnel" then return "Defeat "..def.short.." first." end
			f.state="warmup"
			f.riseAt=os.clock()+2
			hudOf(player)
			return "The chest is bound by "..def.name.."! The Warden rises from the shadows."
		end
		if f.state~="tunnel" then return "Not yet." end
		local s=journal(p)
		local res=CR.rollChest(run,roll)
		for id,n in pairs(res.items) do pickup(p,id,n) end
		local credited=CR.creditedCount(run)
		s.chests=math.min(CR.MAX_KC,s.chests+1)
		table.insert(s.log,1,{t=os.time(),rolls=res.rolls,credited=credited,unique=res.unique})
		while #s.log>CR.KEEP_LOG do table.remove(s.log) end
		local reward={items=res.items,rolls=res.rolls,credited=credited,damage=run.damage,unique=res.unique,points=CR.points(credited,run.damage),seconds=math.max(0,os.time()-run.started)}
		s.run=nil -- the run is spent with the chest (same synchronous step: one save holds both)
		Crypts.reward[player]=reward
		p.started=true
		removeMember(f,player.UserId,"chest")
		local parts={}
		for id,n in pairs(res.items) do if id~=res.unique then table.insert(parts,n.."× "..Data.Items[id].name) end end
		table.sort(parts)
		return "The barrow chest opens ("..res.rolls.." roll"..(if res.rolls==1 then "" else "s")..", "..credited.."/"..#CR.Order.." Wardens): "..table.concat(parts,", ")
			..(if res.unique then "   ·   RARE DROP! "..Data.Items[res.unique].name else "")
	end
	local function leave(player,p)
		local id=Crypts.at[player]
		local f=id and Crypts.fights[id]
		if not f then return "You are not inside the crypts." end
		return removeMember(f,player.UserId,"left")
	end
	local function travel(player,p,item,prompt)
		if not prompt then return "Use the gate itself." end
		if Crypts.at[player] then return "Leave the crypt first." end
		local block=Data.Story.travelBlock(player,true) or CR.busy(function(k) return player:GetAttribute(k) end)
		if block then return block end
		if item=="Barrows" then
			if not near(player,"Waypoint_Barrowgate",CR.TRAVEL_RANGE) then return "Stand on the Barrowgate." end
			if not toAnchor(player,"Waypoint_Hollowmere") then return "The Barrowgate is dark." end
			return "The Barrowgate carries you to "..CR.ISLE.name.."."
		elseif item=="Reach" then
			if not near(player,"Waypoint_Hollowmere",CR.TRAVEL_RANGE) then return "Stand on the return dais." end
			if not toAnchor(player,"Waypoint_Barrowgate") then return "The return dais is dark." end
			return "Back to Warden Reach."
		end
		return "Unknown destination."
	end
	function Crypts.action(player,p,verb,item,prompt)
		if verb=="cryptDig" then return dig(player,p,item,prompt)
		elseif verb=="cryptDoor" then return door(player,p,item)
		elseif verb=="cryptChest" then return chest(player,p,prompt)
		elseif verb=="cryptLeave" then return leave(player,p) or ""
		elseif verb=="cryptRepair" then return repair(player,p,item)
		elseif verb=="cryptTravel" then return travel(player,p,item,prompt) end
		return "Unknown action."
	end

	------------------------------------------------------------------------
	-- Snapshot: crypts = {combat, kc, pb, chests, deaths, log, run?, here?, worn, reward?}.
	-- The hidden Warden is named only once its tunnel has been found.
	------------------------------------------------------------------------
	function Crypts.state(player,p)
		local s=journal(p)
		local now=os.time()
		-- The fight is polled by the snapshot too (like §53 encounters), not only by the CR.TICK loop.
		local polled=Crypts.at[player] and Crypts.fights[Crypts.at[player]]
		if polled and not Crypts.queue then Crypts.poll(polled) end
		local out={combat=CR.COMBAT,kc=s.kc,pb=s.pb,chests=s.chests,deaths=s.deaths,log=s.log,worn={}}
		local run=s.run
		if run and CR.expired(run,now) then run=nil end
		if run then
			local credited={}
			for _,id in ipairs(CR.Order) do if run.credited[id] then table.insert(credited,id) end end
			local n=#credited
			out.run={id=run.id,started=run.started,elapsed=math.max(0,now-run.started),expiresIn=math.max(0,CR.RUN_TTL-(now-run.started)),credited=credited,
				count=n,damage=run.damage,points=CR.points(n,run.damage),rolls=CR.rolls(n,run.damage),found=run.tunnel.cell>0,
				hidden=if run.tunnel.cell>0 then run.hidden else nil}
		end
		local id=Crypts.at[player]
		local f=id and Crypts.fights[id]
		if f then
			local here={id=f.id,kind=f.kind,warden=f.warden,state=f.state,members=count(f.members),riseIn=if f.state=="warmup" then math.max(0,math.ceil((f.riseAt or 0)-os.clock())) else nil}
			local st=f.status
			if type(st)=="table" and st.alive then here.hp,here.maxHp,here.phase,here.style,here.alert=st.hp,st.maxHp,st.phaseName,st.style,st.alert end
			if f.kind=="tunnel" and run then
				local maze=CR.maze(run.seed)
				here.cell,here.grid,here.chest=run.tunnel.cell,CR.GRID,run.tunnel.cell==maze.chest
				here.doors=CR.roomDoors(maze,run.tunnel.cell,run.tunnel.solved)
				if f.puzzle and not run.tunnel.solved[f.puzzle.key] then
					local pub=CR.publicPuzzle(CR.puzzle(run.seed,f.puzzle.key,f.puzzle.tries))
					pub.dir=f.puzzle.dir
					here.puzzle=pub
				end
			end
			out.here=here
		end
		for _,row in ipairs((Crypts.quote(p))) do
			out.worn[row.id]={count=row.count,wear=row.wear,condition=CR.conditionText(row.wear),coins=row.coins,dust=row.dust,each=row.each,eachDust=row.eachDust,spent=row.wear>=CR.MAX_WEAR}
		end
		local reward=Crypts.reward[player]
		if reward then out.reward=reward; Crypts.reward[player]=nil end
		return out
	end
end
-- <<< END Hollow Crypts <<<
------------------------------------------------------------------------------
prompts.PromptTriggered:Connect(function(prompt,player)
	local verb=prompt:GetAttribute("IsleAction")
	if not verb or not prompt.Enabled then return end
	local owner=prompt:GetAttribute("OwnerUserId")
	if owner and owner~=player.UserId then return end
	local base=prompt:FindFirstAncestorWhichIsA("BasePart")
	local root=player.Character and player.Character:FindFirstChild("HumanoidRootPart")
	if not base or not root or (root.Position-base.Position).Magnitude>prompt.MaxActivationDistance+3 then return end
	update:FireClient(player,snapshot(player,perform(player,verb,prompt:GetAttribute("IsleItem"),prompt)))
end)
Players.PlayerAdded:Connect(open)
for _,player in ipairs(Players:GetPlayers()) do task.spawn(open,player) end
local function close(player)
	-- §57 QC H1: from here on the journal is leaving: no new trade window, accept or commit.
	Trade.closing[player]=true
	-- Still loading: open() notices the departure, releases the lease and forgets.
	if opening[player] then return end
	while exchangeBusy[player] do task.wait(0.1) end
	-- §57: an open trade window closes; a commit in flight (or a pending-trade
	-- resolve) finishes first (both journals or neither).
	if Trade.depart then pcall(Trade.depart,player) end
	while Trade.busy[player] or Trade.resolving[player] do task.wait(0.1) end
	-- §58: a disconnect mid-duel is a forfeit, settled on both journals before the final save.
	if Duel.depart then pcall(Duel.depart,player) end
	-- Lairs: a disconnect dodging a death is settled while the journal is live (lairs.server.lua "depart").
	pcall(function() local lairs=ServerStorage:FindFirstChild("IsleLairs"); if lairs then lairs:Invoke("depart",player) end end)
	-- Raids (§38): a disconnect dodging a death is a raid death; the member is held for a rejoin.
	pcall(function() local raids=ServerStorage:FindFirstChild("IsleRaids"); if raids then raids:Invoke("depart",player) end end)
	-- Minigames: settle in-match XP before the final save (see minigames.server.lua).
	pcall(function() local mgLeave=ServerStorage:FindFirstChild("IsleMinigameLeave"); if mgLeave then mgLeave:Invoke(player) end end)
	Held.forget(player) -- Held items: drop the auto-return timer before the final save
	if Story.depart then pcall(Story.depart,player) end -- §53: settle an encounter kill before the final save
	if Crypts.depart then pcall(Crypts.depart,player) end -- §60: settle a Warden kill before the final save
	if Skysailing.depart then pcall(Skysailing.depart,player) end -- Skysailing (§51): land the crew, save the hull before the final save
	for _=1,3 do if persist(player,true) then break end; task.wait(1) end
	forget(player)
	for _,arena in pairs(enemies) do
		arena[player.UserId]=nil
		for _,boss in pairs(arena) do boss.hits[player]=nil end
	end
end
Players.PlayerRemoving:Connect(close)
task.spawn(function()
	while task.wait(55) do for player in pairs(profiles) do task.spawn(persist,player,false) end end
end)
-- Held items: auto-held tools go back to the explicit choice once idle.
task.spawn(function()
	while task.wait(1) do Held.tick(os.clock()) end
end)
-- Timed buffs: drop expired entries and re-apply stats so Health/Speed settle.
task.spawn(function()
	while task.wait(5) do
		local now=os.time()
		for player,p in pairs(profiles) do
			local expired={}
			for id,buff in pairs(p.buffs or {}) do
				if not buff.expires or buff.expires<=now then table.insert(expired,id) end
			end
			if #expired>0 then
				for _,id in ipairs(expired) do p.buffs[id]=nil end
				local names={}
				for _,id in ipairs(expired) do table.insert(names,Data.Items[id] and Data.Items[id].name or id) end
				update:FireClient(player,snapshot(player,table.concat(names,", ").." wore off."))
			end
		end
	end
end)
game:BindToClose(function()
	-- §57 QC H1 / L1: no trade may start from here on; open windows close before any other drain.
	Trade.shuttingDown=true
	if Trade.drain then pcall(Trade.drain) end
	if Duel.drain then pcall(Duel.drain) end -- §58: running duels end with no result; everyone goes home
	-- §39 QC L7: the contest drain runs beside the council drain and the journal
	-- saves (a journal is its own score's source of truth), so it never spends their budget.
	local contestsDrained=Contests.drain==nil
	if Contests.drain then task.spawn(function() pcall(Contests.drain,6); contestsDrained=true end) end
	if Council.drain then Council.drain(8) end -- §36 QC M2: write queued ballots (journals then save their acknowledgements)
	if Econ.flushHistory then pcall(Econ.flushHistory) end -- §33: pending auction price history (best effort)
	Endgame.drain() -- Endgame: refund unspent altar sigils before the journals save
	if Lairs.drain then Lairs.drain() end -- Lairs: refund unfinished fights' fees before the journals save
	if Raids.drain then Raids.drain() end -- Raids (§38): tear the vaults down (no fees to refund)
	if Beaconry.flush then pcall(Beaconry.flush,true) end -- §37 QC L1: pending beacon lightings reach the weekly total
	if Runebinding.drain then pcall(Runebinding.drain) end -- §49 QC L3: a running Glyph Rift round settles as a loss for present members
	if Skysailing.drain then pcall(Skysailing.drain) end -- §51: every ship docks (crews landed, hulls saved) before the journals save
	if Story.drain then pcall(Story.drain) end -- §53: settle won encounters and tear the arenas down before the journals save
	if Surges.drain then pcall(Surges.drain) end -- §63: ended surge entries settle before the journals save
	if Crypts.drain then pcall(Crypts.drain) end -- §60: settle won Warden fights and tear the crypts down before the journals save
	local pending=0
	for player in pairs(profiles) do
		pending+=1
		task.spawn(function() close(player); pending-=1 end)
	end
	while pending>0 or not contestsDrained do task.wait(0.1) end
end)
-- Dungeon classes (Dungeon Classes team): p.dungeonClasses (Data.DungeonClasses.migrate),
-- verbs dungeonClass "<classId>|none" and dungeonMaster "on|off" (refused while
-- the player is inside a run: attribute DungeonInRun), snapshot field dungeonClasses,
-- attributes DungeonClass / DungeonMasterOn / DungeonClassLevel. grantExpedition
-- below pays class XP, secrets and Master Mode rolls and records best scores.
do
	local DC=Data.DungeonClasses
	for _,verb in ipairs({"dungeonClass","dungeonMaster"}) do Classes.verbs[verb]=true end
	function Classes.migrate(p) p.dungeonClasses=DC.migrate(p.dungeonClasses) end
	function Classes.of(p)
		if type(p.dungeonClasses)~="table" or type(p.dungeonClasses.xp)~="table" or type(p.dungeonClasses.secrets)~="table" then Classes.migrate(p) end
		return p.dungeonClasses
	end
	function Classes.publish(player,p)
		local c=Classes.of(p)
		player:SetAttribute("DungeonClass",c.selected or "")
		player:SetAttribute("DungeonMasterOn",c.master==true)
		player:SetAttribute("DungeonClassLevel",if c.selected then DC.levelForXp(c.xp[c.selected]) else 0)
	end
	-- Normal-mode best score per floor index (p.dungeons.best is keyed by "floor").
	function Classes.best(p)
		local out={}
		local best=type(p.dungeons)=="table" and type(p.dungeons.best)=="table" and p.dungeons.best or {}
		for i=1,#Data.DungeonFloors do out[i]=tonumber(best[tostring(i)]) or 0 end
		return out
	end
	function Classes.state(p)
		local c=Classes.of(p)
		local best=Classes.best(p)
		local clears=type(p.dungeons)=="table" and type(p.dungeons.clears)=="table" and p.dungeons.clears or {}
		local classes={}
		for _,id in ipairs(DC.order) do
			local row=DC.progress(c.xp[id])
			row.milestones=DC.milestoneState(row.level)
			row.bonus=DC.levelBonus(id,row.level)
			row.cooldown=DC.cooldown(id,row.level)
			classes[id]=row
		end
		local floors={}
		for i=1,#Data.DungeonFloors do
			local key=tostring(i)
			floors[i]={secrets=c.secrets[key] or 0,secretsTotal=DC.secretCount(i),best=best[i],clears=tonumber(clears[key]) or 0,
				master=i<=DC.MASTER_FLOORS,masterUnlocked=DC.masterUnlocked(i,best[i]),masterBest=c.masterBest[key] or 0,masterClears=c.masterClears[key] or 0}
		end
		return {selected=c.selected,master=c.master==true,classes=classes,floors=floors}
	end
	-- Returns nil on success or a refusal message.
	function Classes.choose(player,p,class)
		local c=Classes.of(p)
		if player:GetAttribute("DungeonInRun")==true then return "Your class is locked until this Observatory run ends." end
		if class=="none" then c.selected=nil
		elseif DC.valid(class) then c.selected=class
		else return "Choose Aegis, Mender, Riftblade, Starshot or Arcanist." end
		Classes.publish(player,p)
		return nil
	end
	function Classes.action(player,p,verb,item)
		local c=Classes.of(p)
		if verb=="dungeonClass" then
			local refused=Classes.choose(player,p,item)
			if refused then return refused end
			if not c.selected then return "Class cleared • you delve unclassed." end
			local def=DC.defs[c.selected]
			return def.name.." ("..def.role..") chosen • class level "..DC.levelForXp(c.xp[c.selected]).."."
		elseif verb=="dungeonMaster" then
			if player:GetAttribute("DungeonInRun")==true then return "Master Mode is locked until this Observatory run ends." end
			if item~="on" and item~="off" then return "Choose on or off." end
			if item=="on" then
				local any=false
				for i,score in ipairs(Classes.best(p)) do if DC.masterUnlocked(i,score) then any=true end end
				if not any then return "Master Mode unlocks after a grade S clear of an Observatory floor (I-VII)." end
			end
			c.master=item=="on"
			Classes.publish(player,p)
			return "Master Mode "..item.." for the runs you open."
		end
		return "Unknown dungeon class action."
	end
end
-- Dungeon endgame (Dungeon Depth team): p.dungeonEndgame (Data.DungeonEndgame.migrate)
-- and p.masterStars. grantExpedition (below) refuses a repeated run id and a gear
-- score under the floor's gate, then Delve.afterClear records the run log, weekly
-- best, personal best and weekly bounty, and rolls the bonus chest once (contents
-- saved in the journal, so rejoining or leaving never rerolls it). Verbs:
--   dungeonChest "open" (coins) | "key" (one Lodestar Key) | "skip"
--   masterStar "<itemId>" (Master star ✪ k+1: essence + Eclipsed Starcores + coins)
--   essenceBuy "<exchangeId>" (Essence Exchange: Lodestar Key)
-- Snapshot field dungeonEndgame = {gearScore, gates, chest, log, week, pb, keys, cores, essence, masterStars}.
do
	local EG=Data.DungeonEndgame
	for _,verb in ipairs({"dungeonChest","masterStar","essenceBuy"}) do Delve.verbs[verb]=true end
	function Delve.migrate(p)
		p.dungeonEndgame=EG.migrate(p.dungeonEndgame,os.time())
		if type(p.masterStars)~="table" then p.masterStars={} end
		for id,n in pairs(p.masterStars) do
			local v=tonumber(n)
			if type(id)~="string" or not EG.canMasterStar(Data.Items[id]) or not v or v~=v or v<1 then p.masterStars[id]=nil
			else p.masterStars[id]=math.clamp(math.floor(v),1,EG.MASTER_STAR_MAX) end
		end
	end
	function Delve.of(p)
		local d=p.dungeonEndgame
		if type(d)~="table" or type(d.log)~="table" or type(d.week)~="table" or type(d.pb)~="table" or type(d.runs)~="table" then Delve.migrate(p) d=p.dungeonEndgame end
		if type(p.masterStars)~="table" then p.masterStars={} end
		-- Weekly rollover (forward only: a server whose clock is behind keeps the newer
		-- saved week, so it can never re-grant a claimed bounty) and chest expiry on read.
		local now=os.time()
		EG.rollWeek(d,now)
		if d.chest and (tonumber(d.chest.expires) or 0)<=now then d.chest=nil end
		return d
	end
	function Delve.state(p)
		local d=Delve.of(p)
		local now=os.time()
		local gates={}
		for i=1,#Data.DungeonFloors do gates[i]={normal=EG.gearGate(i,false),master=EG.gearGate(i,true)} end
		local chest=nil
		if d.chest then
			chest={floor=d.chest.floor,master=d.chest.master,grade=d.chest.grade,items=table.clone(d.chest.items),cost=d.chest.cost,expiresIn=math.max(0,d.chest.expires-now)}
		end
		local log={}
		for i,e in ipairs(d.log) do log[i]=table.clone(e) end
		local pb={}
		for k,v in pairs(d.pb) do pb[k]=table.clone(v) end
		return {gearScore=EG.gearScore(p),gates=gates,chest=chest,log=log,
			week={id=d.week.id,best=table.clone(d.week.best),bounty=table.clone(d.week.bounty),resetIn=math.max(0,(d.week.id+1)*EG.WEEK-now)},
			pb=pb,keys=p.items.LodestarKey or 0,cores=p.items.EclipsedStarcore or 0,essence=p.items.ObservatoryEssence or 0,masterStars=table.clone(p.masterStars)}
	end
	local function chestText(items)
		local t=string.gsub(dropText(items)," • ","",1)
		return if t~="" then t else "nothing"
	end
	-- After a credited clear: log, bests, weekly bounty, bonus chest. Returns message text.
	function Delve.afterClear(player,p,c)
		local d=Delve.of(p)
		local seconds=math.max(1,math.floor(tonumber(c.seconds) or 0))
		local deaths=math.clamp(math.floor(tonumber(c.deaths) or 0),0,99)
		local rec=EG.record(d,c.floor,c.master,c.grade,c.score,seconds,deaths,c.now)
		local text=""
		if rec.bounty>0 then
			collect(p,"ObservatoryEssence",rec.bounty)
			text..=" • weekly first clear: +"..rec.bounty.." Observatory Essence"
		end
		if rec.pb then text..=" • new personal best" end
		local plan=EG.bonusPlan(c.floor,c.grade,c.master)
		local items=Progression.rollDrops(plan.drops,c.stats.magicFind,roll,c.stats.petLuck)
		-- The fee is priced on the contents the player will see (EG.chestFee), not blind EV.
		local fresh={floor=c.floor,master=c.master==true,grade=c.grade,items=items,cost=EG.chestFee(c.floor,c.master,items),expires=c.now+EG.CHEST_SECONDS}
		if d.chest and EG.keepOldChest(d.chest,fresh) then
			-- Never silently overwrite an unopened chest holding a Master-only item or a unique.
			text..=" • your unopened bonus chest ("..chestText(d.chest.items)..") was kept; this clear's chest ("..chestText(items)..") was left behind"
			return text
		end
		if d.chest then text..=" • the unopened bonus chest ("..chestText(d.chest.items)..") was left behind" end
		d.chest=fresh
		text..=" • bonus chest waiting ("..fresh.cost.." coins or a Lodestar Key)"
		return text
	end
	function Delve.action(player,p,verb,item)
		local d=Delve.of(p)
		if verb=="dungeonChest" then
			local chest=d.chest
			if not chest then return "No Observatory bonus chest is waiting. Clear a floor to earn one." end
			if item=="skip" then
				d.chest=nil
				return "Bonus chest left sealed."
			elseif item~="open" and item~="key" then
				return "Open the bonus chest with coins or a key, or skip it."
			end
			if item=="key" then
				if (p.items.LodestarKey or 0)<1 then return "You have no Lodestar Key." end
				spend(p,{LodestarKey=1})
			else
				if p.coins<chest.cost then return "The bonus chest costs "..chest.cost.." coins." end
				p.coins-=chest.cost
			end
			d.chest=nil
			for id,n in pairs(chest.items) do collect(p,id,n) end
			p.started=true
			return "Bonus chest opened"..(if item=="key" then " with a Lodestar Key" else " • -"..chest.cost.." coins")..dropText(chest.items)
		elseif verb=="masterStar" then
			if not validId(item) or not Data.Items[item] then return "Choose a dungeon weapon or armor piece." end
			local def=Data.Items[item]
			if (p.items[item] or 0)<1 then return "You do not own "..def.name.."." end
			local ok,why=EG.masterStarCheck(p,item)
			if not ok then return why end
			local k=EG.masterStarsOf(p,item)+1
			local cost=EG.masterStarCost(def,k)
			if (p.items.ObservatoryEssence or 0)<cost.amount then return "Master star "..k.." needs "..cost.amount.." Observatory Essence." end
			if (p.items.EclipsedStarcore or 0)<cost.cores then return "Master star "..k.." needs "..cost.cores.." Eclipsed Starcore"..(if cost.cores>1 then "s" else "").." (Master Mode chests)." end
			if p.coins<cost.coins then return "Master star "..k.." costs "..cost.coins.." coins." end
			spend(p,{ObservatoryEssence=cost.amount,EclipsedStarcore=cost.cores})
			p.coins-=cost.coins
			p.masterStars[item]=k
			p.started=true
			return def.name.." gains Master star "..string.rep("✪",k).." • -"..cost.amount.." essence, -"..cost.cores.." Starcore, -"..cost.coins.." coins."
		elseif verb=="essenceBuy" then
			local e=type(item)=="string" and EG.ExchangeById[item]
			if not e then return "Choose an Essence Exchange item." end
			if (p.items.ObservatoryEssence or 0)<e.essence then return Data.Items[e.id].name.." costs "..e.essence.." Observatory Essence." end
			if p.coins<e.coins then return Data.Items[e.id].name.." costs "..e.coins.." coins." end
			spend(p,{ObservatoryEssence=e.essence})
			p.coins-=e.coins
			collect(p,e.id,1)
			return "Exchanged "..e.essence.." Observatory Essence for a "..Data.Items[e.id].name.."."
		end
		return "Unknown Observatory action."
	end
end
local expedition = Instance.new("BindableEvent")
expedition.Name = "IsleExpeditionReward"
-- Dungeons: result {floor, grade, score, partySize, damageShare} from expedition.server.lua
-- (+ Dungeon classes: class, master, secrets, teamMult; a bare Fire(player) is a
-- legacy Floor I, grade B clear). The profile re-checks the floor's Dungeoneering
-- gate, the Master Mode unlock, the 90 s clear cooldown and the Ironman rule.
-- grantExpedition returns {ok=true} or {ok=false,reason}; the IsleExpeditionGrant
-- BindableFunction exposes it so the Observatory only announces accepted chests.
local function grantExpedition(player,result)
	local p=profiles[player]
	if not p or (not preview[player] and os.time()>=(leaseEnd[player] or 0)) then return {ok=false,reason="Your journal is syncing, so the Observatory chest could not be credited."} end
	result=if type(result)=="table" then result else {}
	local DC=Data.DungeonClasses
	local floorIndex=if type(result.floor)=="number" and Data.DungeonFloors[result.floor] then result.floor else 1
	local floor=Data.DungeonFloors[floorIndex]
	local grade=if type(result.grade)=="string" and Data.DungeonGradeById[result.grade] then result.grade else "B"
	local score=if type(result.score)=="number" and result.score==result.score then math.clamp(math.floor(result.score),0,300) else 0
	local partySize=if type(result.partySize)=="number" then result.partySize else 1
	local share=if type(result.damageShare)=="number" and result.damageShare==result.damageShare then result.damageShare else 1
	local master=result.master==true and floorIndex<=DC.MASTER_FLOORS
	local class=if DC.valid(result.class) then result.class else nil
	local secrets=if type(result.secrets)=="number" and result.secrets==result.secrets then math.clamp(math.floor(result.secrets),0,DC.secretCount(floorIndex)) else 0
	local teamMult=if type(result.teamMult)=="number" and result.teamMult==result.teamMult then result.teamMult else 1
	local now=os.time()
	local dungeons=type(p.dungeons)=="table" and p.dungeons or {lastClear=0,clears={},best={}}
	p.dungeons=dungeons
	dungeons.clears=dungeons.clears or {}
	dungeons.best=dungeons.best or {}
	local c=Classes.of(p)
	if level(p.xp.Dungeoneering)<floor.level then return {ok=false,reason=floor.name.." requires Dungeoneering "..floor.level.."."} end
	if master and not DC.masterUnlocked(floorIndex,Classes.best(p)[floorIndex]) then
		return {ok=false,reason="Master Mode "..floor.name.." needs a grade S clear of the floor first."}
	end
	-- Dungeon endgame: gear-score gate (recomputed from the journal) and one credit per run id.
	local EG=Data.DungeonEndgame
	local gearScore=EG.gearScore(p)
	if gearScore<EG.gearGate(floorIndex,master) then
		return {ok=false,reason=EG.accessText(floorIndex,master,"gear").." Yours is "..gearScore.."."}
	end
	local delve=Delve.of(p)
	local runId=if type(result.runId)=="string" and #result.runId<=64 then result.runId else nil
	if runId and table.find(delve.runs,runId) then return {ok=false,reason="This Observatory run was already credited to your journal."} end
	if not Data.dungeonCooldownReady(dungeons.lastClear,now) then
		local message="Observatory chest cooling down • wait "..(Data.Dungeons.clearCooldown-(now-dungeons.lastClear)).."s between credited clears."
		update:FireClient(player,snapshot(player,message))
		return {ok=false,reason=message}
	end
	if not Data.dungeonIronmanCredit(p.ironman==true,partySize,share) then
		local message="Ironman journals need a solo clear or 30% of the party's damage for Observatory credit."
		update:FireClient(player,snapshot(player,message))
		return {ok=false,reason=message}
	end
	dungeons.lastClear=now
	if runId then EG.rememberRun(delve,runId) end
	local key=tostring(floorIndex)
	if master then
		c.masterClears[key]=(c.masterClears[key] or 0)+1
		if score>(c.masterBest[key] or 0) then c.masterBest[key]=score end
	else
		dungeons.clears[key]=(dungeons.clears[key] or 0)+1
		if score>(dungeons.best[key] or 0) then dungeons.best[key]=score end
	end
	if secrets>(c.secrets[key] or 0) then c.secrets[key]=secrets end
	local reward=DC.runRewards(floorIndex,grade,{master=master,secrets=secrets,class=class,teamMult=teamMult})
	p.started=true
	grantXp(p,"Combat",reward.combatXp)
	grantXp(p,"Dungeoneering",reward.dungeoneeringXp)
	p.coins+=reward.coins
	for item,n in pairs(reward.items) do collect(p,item,n) end
	local classText=""
	if class and reward.classXp>0 then
		local before=DC.levelForXp(c.xp[class])
		c.xp[class]=math.min(DC.MAX_XP,(c.xp[class] or 0)+reward.classXp)
		local after=DC.levelForXp(c.xp[class])
		classText=", +"..reward.classXp.." "..DC.defs[class].name.." XP"
		if after>before then note(p,DC.defs[class].name.." class level "..after.."!") end
		Classes.publish(player,p)
	end
	local stats=Progression.computeStats(p,now)
	local drops={}
	for _=1,reward.rolls+(if Council.dungeonRolls then Council.dungeonRolls() else 0) do -- §36 council perk: +1 chest roll
		for item,n in pairs(Progression.rollDrops(reward.chest,stats.magicFind,roll,stats.petLuck)) do drops[item]=(drops[item] or 0)+n end
	end
	for item,n in pairs(drops) do pickup(p,item,n) end
	local endText=Delve.afterClear(player,p,{floor=floorIndex,master=master,grade=grade,score=score,deaths=result.deaths,seconds=result.seconds,stats=stats,now=now})
	if Crypts.wear then Crypts.wear(player,p,Data.Crypts.WEAR.boss) end -- §60 QC L3
	if Feats.record then Feats.record(player,p,{source="dungeon",id=runId,boss=floorIndex,master=master,grade=grade,seconds=result.seconds,deaths=result.deaths,
		mistakes=result.mistakes,party=partySize,secrets=secrets,secretsTotal=DC.secretCount(floorIndex)}) end -- §45: the run's server-timed result
	update:FireClient(player,snapshot(player,(if master then "Master " else "")..floor.name.." cleared • Grade "..grade.." • +"..reward.coins.." coins, +"..reward.combatXp.." Combat and +"
		..reward.dungeoneeringXp.." Dungeoneering XP"..classText..", "..reward.items.Stormglass.." Stormglass"..(if secrets>0 then " • "..secrets.." secrets found" else "")..dropText(drops)..endText))
	return {ok=true}
end
expedition.Event:Connect(function(player,result) grantExpedition(player,result) end)
expedition.Parent=ServerStorage
local expeditionGrant=Instance.new("BindableFunction")
expeditionGrant.Name="IsleExpeditionGrant"
expeditionGrant.OnInvoke=grantExpedition
expeditionGrant.Parent=ServerStorage

-- World transit uses the same authoritative unlock as region resource prompts.
local regionAccess=Instance.new("BindableFunction")
regionAccess.Name="IsleRegionAccess"
regionAccess.OnInvoke=function(player,region)
	local p=profiles[player]
	if not p or (not preview[player] and os.time()>=(leaseEnd[player] or 0)) then return {allowed=false,message="Waiting for journal sync."} end
	local humanoid=player.Character and player.Character:FindFirstChildOfClass("Humanoid")
	if not humanoid or humanoid.Health<=0 then return {allowed=false,message="Return to your island first."} end
	local allowed=regionAllowed(p,region)
	if region=="Skyreach" then
		return {allowed=allowed,message=if allowed then "Skyreach charter accepted." else "Claim the Skyreach charter in your journal: Mining 3 and 3 lifetime Alloy Ingots."}
	end
	if not allowed then return {allowed=false,message=regionDenied(region)} end
	return {allowed=true,message="Welcome to "..Data.RegionById[region].name.."."}
end
regionAccess.Parent=ServerStorage

-- Combat styles bridge helpers (combat.server.lua). "consume" pays arrows,
-- glyphs and tablets atomically: every listed id must be a combatUse item,
-- 1..50 each, all owned, else nothing is taken. "combatXp" routes style XP:
-- damage XP from Progression.styleXp (fractions carried per session) plus a
-- spell's cast XP (Data.Spells[id].xp) for magic.
local CombatStyles={carry=setmetatable({},{__mode="k"})}
function CombatStyles.consume(p,payload)
	local items=payload.items
	if type(items)~="table" then return {ok=false,reason="invalid"} end
	local cost,count={},0
	for id,n in pairs(items) do
		local def=validId(id) and Data.Items[id]
		if not def or not def.combatUse or type(n)~="number" or n%1~=0 or n<1 or n>50 then return {ok=false,reason="invalid"} end
		cost[id]=n
		count+=1
		if count>12 then return {ok=false,reason="invalid"} end -- §49: a rune pay plan may name up to 12 ids
	end
	if count==0 then return {ok=false,reason="invalid"} end
	for id,n in pairs(cost) do if (p.items[id] or 0)<n then return {ok=false,reason="missing"} end end
	local saved=Mastery.thrift(p,cost) -- Skill Mastery: Quiver/Ink Thrift keep some supplies
	if not spend(p,cost) then return {ok=false,reason="missing"} end
	local remaining={}
	for id in pairs(cost) do remaining[id]=p.items[id] end
	for id in pairs(saved) do remaining[id]=p.items[id] end
	return {ok=true,remaining=remaining,saved=if next(saved) then saved else nil}
end
-- "refund" returns supplies a cast paid for but could not use (a Hubward
-- tablet that failed to teleport). Same validation as "consume". The caller
-- refunds only what was actually spent (costs minus "saved"); supplies go
-- straight back to the satchel and never count toward collections/tokens.
function CombatStyles.refund(p,payload)
	local items=payload.items
	if type(items)~="table" then return {ok=false,reason="invalid"} end
	local back,count={},0
	for id,n in pairs(items) do
		local def=validId(id) and Data.Items[id]
		if not def or not def.combatUse or type(n)~="number" or n%1~=0 or n<1 or n>50 then return {ok=false,reason="invalid"} end
		back[id]=n
		count+=1
		if count>12 then return {ok=false,reason="invalid"} end -- §49: a rune pay plan may name up to 12 ids
	end
	if count==0 then return {ok=false,reason="invalid"} end
	for id,n in pairs(back) do p.items[id]=(p.items[id] or 0)+n end
	return {ok=true}
end
function CombatStyles.xpRate(monsterId,tier,maxHp)
	if type(monsterId)~="string" then return nil end
	local line=string.match(monsterId,"^Boss:(%a+)$")
	if line then
		local t=Data.Slayers[line] and Data.Slayers[line].tiers[tonumber(tier) or 0]
		if not t then return nil end
		return t.spawnXp*Data.CombatStyles.bossXpShare,t.hp
	end
	local monster=validId(monsterId) and Data.Monsters[monsterId]
	if not monster then return nil end
	-- Lairs: a boss's health scales with its party; damage XP caps at the scaled
	-- health (combat sends maxHp, clamped to the largest party) at the same rate.
	if monster.lair and not monster.lairAdd and Data.Lairs then
		local cap=math.clamp(tonumber(maxHp) or monster.hp,monster.hp,Data.Lairs.partyHp(monster,Data.Lairs.MAX_PARTY))
		if cap~=cap then cap=monster.hp end
		return monster.xp*cap/monster.hp,cap
	end
	return monster.xp,monster.hp
end
function CombatStyles.xp(p,payload)
	local style=payload.style
	if style~="melee" and style~="ranged" and style~="magic" then return {ok=false,reason="invalid"} end
	local gains={}
	local damage=payload.damage
	if type(damage)=="number" and damage==damage and damage>0 then
		local xp,hp=CombatStyles.xpRate(payload.monster,payload.tier,payload.maxHp)
		if xp then gains=Progression.styleXp(style,damage,xp,hp) end
	end
	local spell=style=="magic" and validId(payload.spell) and Data.Spells[payload.spell]
	if spell and spell.xp then gains.Magic=(gains.Magic or 0)+spell.xp end
	-- Skill Mastery: Weapon Lore / Longwatch / Studious raise that style's XP.
	local lore=type(p.mastery)=="table" and Progression.masteryCombat(p,os.time())[style].xpBoost or 0
	if lore>0 then for skill,amount in pairs(gains) do gains[skill]=amount*(1+lore/100) end end
	local carry=CombatStyles.carry[p] or {}
	CombatStyles.carry[p]=carry
	local granted,levelled={},false
	for skill,amount in pairs(gains) do
		local total=amount+(carry[skill] or 0)
		local whole=math.floor(total)
		carry[skill]=total-whole
		if whole>0 then
			local before=level(p.xp[skill])
			grantXp(p,skill,whole)
			granted[skill]=whole
			if level(p.xp[skill])>before then levelled=true end
		end
	end
	if next(granted) then p.started=true end
	return {ok=true,xp=granted,levelled=levelled}
end

-- Server-to-server bridge consumed by Combat (docs/DEPTH-CONTRACT.md §4).
local bridge=Instance.new("BindableFunction")
bridge.Name="IsleBridge"
local function notify(player,message)
	if player.Parent then update:FireClient(player,snapshot(player,message)) end
end
bridge.OnInvoke=function(op,player,payload)
	if type(op)~="string" or player==nil then return nil end
	if type(payload)~="table" then payload={} end
	if op=="worldBossRefund" then
		-- Endgame: unspent altar sigils; the placer may be offline (player = UserId).
		return Endgame.refund(payload)
	end
	if op=="lair" and type(player)=="number" then
		-- Lairs: a member removed while offline (player = UserId).
		return Lairs.offline(player,payload)
	end
	if op=="duelCheck" or op=="duelHit" then
		-- §58: player-on-player blows (combat.server.lua); only inside an active duel.
		if not profiles[player] or not Duel.bridge then return {ok=false,reason="duel"} end
		return Duel.bridge(op,player,payload)
	end
	if op=="damage" then
		if Duel.shielded and Duel.shielded(player) then return 0 end -- §58: nothing but the duel hurts fighters and spectators
		local raw=payload.amount
		if type(raw)~="number" or raw~=raw or raw<=0 then return 0 end
		local humanoid=player.Character and player.Character:FindFirstChildOfClass("Humanoid")
		if not humanoid or humanoid.Health<=0 then return 0 end
		local p=profiles[player]
		local defense=if p then Progression.computeStats(p,os.time()).defense else 0
		if p and type(p.prayer)=="table" then raw,defense=Prayer.incoming(p,raw,defense,payload) end -- Prayer: protection + wards
		local amount=Progression.damageTaken(math.min(raw,1e9),defense)
		if Raids.wardMult then amount=math.floor(amount*Raids.wardMult(player)+0.5) end -- Raids (§38): a brewed ward
		humanoid:TakeDamage(amount)
		QoL.hurtAt[player]=os.clock() -- §41: the Wardrobe waits out a fight (QC L1: even a fully absorbed hit)
		return amount
	end
	local p=live(player)
	if not p then
		-- Combat re-arms the boss / resends the sea creature kill (ticket kept)
		-- when its report could not be applied; Endgame: combat resends world boss rewards.
		return if op=="slayerBoss" or op=="seaCreature" or op=="worldBoss" or op=="slayerSuperior" or op=="lair" or op=="raid" then {ok=false,reason="sync"} else nil
	end
	if op=="stats" then
		local reply={stats=Progression.computeStats(p,os.time()),combatLevel=level(p.xp.Combat),ironman=p.ironman==true,
			loadout=Progression.combatLoadout(p), -- Combat styles: weapon style, quiver, supplies, autocast
			mastery=Progression.masteryCombat(p,os.time()), -- Skill Mastery perks combat applies (see Mastery block)
			prayer=Prayer.combat(p), -- Prayer: protection / offence / sap / mana (see Prayer & Thieving block)
			slayer=SlayerTasks.combat(p), -- Slayer tasks: Slayer level, task family, visor bonus
			armor=Feats.armorCount and Feats.armorCount(p) or nil} -- Combat Feats (§45): armour pieces worn (restriction tasks)
		if Duel.adjustStats then reply=Duel.adjustStats(player,reply) end -- §58: a fighter's sheet (normalized template, no lifesteal / mastery, prayer per the rules)
		return reply
	elseif op=="consume" then
		return CombatStyles.consume(p,payload)
	elseif op=="refund" then
		return CombatStyles.refund(p,payload)
	elseif op=="combatXp" then
		local reply=CombatStyles.xp(p,payload)
		if reply.levelled then notify(player,"") end
		return reply
	elseif op=="dungeon" then
		-- Dungeons: floor gate + Ironman flag for expedition.server.lua;
		-- Dungeon classes: selected class, class XP, normal-mode best scores, Master Mode preference.
		local c=Classes.of(p)
		return {level=level(p.xp.Dungeoneering),ironman=p.ironman==true,class=c.selected,classXp=table.clone(c.xp),best=Classes.best(p),master=c.master==true,
			gearScore=Data.DungeonEndgame.gearScore(p)} -- Dungeon endgame: gear-score gate
	elseif op=="dungeonClass" then
		-- Dungeon classes: the pad pedestals persist the chosen class.
		return {ok=Classes.choose(player,p,payload.class)==nil}
	elseif op=="kill" then
		local monsterId=payload.monster
		local monster=validId(monsterId) and Data.Monsters[monsterId]
		-- Sea creatures pay only through their owner's ticket (op "seaCreature").
		if not monster or monster.seaCreature or monster.worldBoss or monster.superior or monster.lair then return nil end -- Lairs: paid only through op "lair"
		-- §63 QC M4: an event-only incursion spawn pays surge points only (no coins, drops, bestiary or tasks).
		if payload.surge==true then
			local add=Surges.kill and Surges.kill(player,p,monsterId,monster,payload) or 0
			return {drops={},surge=add}
		end
		local stats=Progression.computeStats(p,os.time())
		p.started=true
		-- Pets depth: family abilities add % coins, Magic Find and slayer progress vs that line.
		local family=Pets.familyBonus(p,monster)
		local coins=monster.coins+math.floor(monster.coins*family/100+0.5)
		-- No flat Combat XP here: the damage XP accrued on the monster is paid
		-- through "combatXp" when it dies (monster.xp in total for melee).
		p.coins+=coins; HudFeed.coins(p,coins)
		local council=if Council.magicFind then Council.magicFind(monster) else 0 -- §36 council perk: Magic Find vs one region's creatures
		local drops=Progression.rollDrops(monster.drops,stats.magicFind+family+council,roll,stats.petLuck)
		for item,n in pairs(drops) do pickup(p,item,n) end
		-- Events hook: Hollow Night event-only drops (Data.eventKillDrops).
		for item,n in pairs(Data.eventKillDrops(monsterId,Data.eventState(workspace,os.time()),roll)) do drops[item]=(drops[item] or 0)+n; pickup(p,item,n) end
		p.bestiary[monsterId]=(p.bestiary[monsterId] or 0)+1
		if Crypts.wear then Crypts.wear(player,p,Data.Crypts.WEAR.kill) end -- §60: worn crypt pieces degrade with use
		Trails.event(p,"kill",monsterId) -- Treasure Trails: scroll drops + trail tasks
		Logs.event(p,"kill",monsterId) -- Commissions & Logs: kill commissions
		if Surges.kill and payload.surge~=true then pcall(Surges.kill,player,p,monsterId,monster,payload) end -- §63: incursion / bounty contribution (credited, real damage share)
		local quest=p.slayerQuest
		if quest and not quest.bossReady and monster.slayer==quest.line then
			quest.progress=math.min(quest.needed,quest.progress+math.floor(monster.xp*(1+family/100)))
			if quest.progress>=quest.needed then
				quest.bossReady=true
				note(p,"The "..Data.Slayers[quest.line].name.." stirs! Defeat it to finish your slayer quest.")
			end
		end
		-- Slayer tasks: task credit, Slayer XP, superior roll. Combat sets task=true only for a killer
		-- with a real damage share (Data.SlayerTasks.taskEligible); tag-alongs keep normal kill rewards.
		local superior=if payload.task==true then SlayerTasks.onKill(player,p,monsterId,monster) else nil
		notify(player,monster.name.." slain • +"..coins.." coins"..dropText(drops))
		return {drops=drops,bossReady=quest~=nil and quest.bossReady==true,superior=superior}
	elseif op=="raid" then
		-- Raids (§38): clear rewards and run closes from raids.server.lua.
		local reply=Raids.bridge(player,p,payload)
		if reply.message then notify(player,reply.message); reply.message=nil end
		return reply
	elseif op=="lair" then
		-- Lairs: kill rewards, entry closes and fee refunds from lairs.server.lua.
		local reply=Lairs.bridge(player,p,payload)
		if reply.message then notify(player,reply.message); reply.message=nil end
		return reply
	elseif op=="worldBoss" then
		local reply=Endgame.reward(player,p,payload)
		if reply.message then notify(player,reply.message); reply.message=nil end
		return reply
	elseif op=="seaCreature" then
		local reply=Sea.report(player,p,payload)
		if reply.message then notify(player,reply.message..dropText(reply.drops)); reply.message=nil end
		return reply
	elseif op=="slayerSuperior" or op=="slayerDenied" then
		-- Slayer tasks: superior settlement (owner ticket) and slayer-level refusals.
		if op=="slayerDenied" then local text=SlayerTasks.denied(player,p,payload); if text then notify(player,text) end return nil end
		local reply=SlayerTasks.superiorReport(player,p,payload)
		if reply.message then notify(player,reply.message); reply.message=nil end
		return reply
	elseif op=="minigame" then
		-- Minigames: lobby info, barricade Timber, match settlement (see the Minigames block).
		local reply=Minigames.bridge(player,p,payload)
		if type(reply)=="table" and reply.message then notify(player,reply.message); reply.message=nil end
		return reply
	elseif op=="slayerBoss" then
		local quest=p.slayerQuest
		local result=payload.result
		if not quest or not quest.bossReady or (result~="win" and result~="fail") then return {ok=false,reason="invalid"} end
		p.slayerQuest=nil
		local line=Data.Slayers[quest.line]
		if result=="fail" then
			notify(player,"The "..line.name.." escaped. Your slayer quest failed.")
			return {ok=true}
		end
		local tier=line.tiers[quest.tier]
		local stats=Progression.computeStats(p,os.time())
		local perks=if Feats.perks then Feats.perks(p) else {bossMagicFind=0,slayerXp=0} -- §45: slayer boss XP and boss-loot perks
		local lineXp=math.floor(tier.xp*(1+perks.slayerXp)+0.5)
		p.slayerXp[quest.line]=(p.slayerXp[quest.line] or 0)+lineXp
		local skillXp=math.floor(Data.SlayerTasks.bossXp(quest.line,quest.tier)*(1+perks.slayerXp)+0.5) -- Slayer tasks: boss lines also train the Slayer skill
		grantXp(p,"Slayer",skillXp)
		local drops=Progression.rollDrops(tier.drops,stats.magicFind+perks.bossMagicFind,roll,stats.petLuck)
		for item,n in pairs(drops) do pickup(p,item,n) end
		if Crypts.wear then Crypts.wear(player,p,Data.Crypts.WEAR.boss) end -- §60 QC L3
		if Feats.record then Feats.record(player,p,{source="slayer",boss=quest.line,tier=quest.tier,seconds=tonumber(payload.seconds),hits=tonumber(payload.hits)}) end -- §45
		notify(player,line.name.." defeated • +"..lineXp.." "..quest.line.." Slayer XP, +"..skillXp.." Slayer skill XP"..dropText(drops))
		return {ok=true,drops=drops}
	end
	return nil
end
bridge.Parent=ServerStorage

-- Only server co-op code can seal mode selection; personal inventory stays private.
local coopProfile=Instance.new("BindableFunction")
coopProfile.Name="IsleCoopProfile"
-- request (coop.server.lua only): perk = crew stat perk table or false (stored
-- in p.perkStats.coop); deposit/settle = journal outbox of satchel->crew moves
-- (sequence numbered, debited and saved before the crew is credited); credit =
-- crew->satchel delivery, idempotent by token. See coop.server.lua header.
coopProfile.OnInvoke=function(player,seal,request)
	local p=profiles[player]
	if not p or (not preview[player] and os.time()>=(leaseEnd[player] or 0)) then return {ready=false} end
	if seal then
		p.started=true
		if not persist(player,false) then return {ready=false} end
	end
	local box=if type(p.coopBox)=="table" then p.coopBox else {seq=0,pending={},delivered={}}
	p.coopBox=box
	local result
	if type(request)=="table" then
		if request.perk~=nil then
			p.perkStats=if type(p.perkStats)=="table" then p.perkStats else {}
			p.perkStats.coop=if type(request.perk)=="table" then table.clone(request.perk) else nil
		end
		local d,s,c=request.deposit,request.settle,request.credit
		if type(d)=="table" and type(d.resource)=="string" and type(d.amount)=="number" and d.amount>=1 then
			if (p.items[d.resource] or 0)<d.amount then result={ok=false} else
				box.seq+=1
				local key=tostring(box.seq)
				p.items[d.resource]-=d.amount
				box.pending[key]={seq=box.seq,resource=d.resource,amount=d.amount,groupId=d.groupId}
				if persist(player,false) then result={ok=true,seq=box.seq} else
					p.items[d.resource]=(p.items[d.resource] or 0)+d.amount
					box.pending[key]=nil
					result={ok=false}
				end
			end
		elseif type(s)=="table" then
			local entry=box.pending[tostring(s.seq)]
			if entry and s.refund then p.items[entry.resource]=(p.items[entry.resource] or 0)+entry.amount end
			box.pending[tostring(s.seq)]=nil
			result={ok=true}
		elseif type(c)=="table" and type(c.token)=="string" and type(c.resource)=="string" and type(c.amount)=="number" then
			if table.find(box.delivered,c.token) then result={ok=true} else
				p.items[c.resource]=(p.items[c.resource] or 0)+c.amount
				table.insert(box.delivered,c.token)
				if #box.delivered>32 then table.remove(box.delivered,1) end
				if persist(player,false) then result={ok=true} else
					p.items[c.resource]-=c.amount
					table.remove(box.delivered,table.find(box.delivered,c.token))
					result={ok=false}
				end
			end
		end
		if result and result.ok and (d or c or (s and s.refund)) and player.Parent then update:FireClient(player,snapshot(player,"")) end
	end
	local outbox={}
	for _,entry in pairs(box.pending) do table.insert(outbox,table.clone(entry)) end
	return {ready=true,ironman=p.ironman==true,preview=preview[player]==true,coopOutbox=outbox,result=result}
end
coopProfile.Parent=ServerStorage



-- The player journal reserves the payment before the market is touched. A receipt
-- keyed by sequence makes replay safe if a server crashes between the two writes.
local marketPrices={Ore=15,Timber=12,Herb=9,Fish=18}
local previewBooks={}
local function normalizeBook(book,item)
	book=book or {orders={},proceeds={},receipts={},accounts=0}
	book.pricedOrders=book.pricedOrders or {}
	book.pricedReceipts=book.pricedReceipts or {}
	book.pricedAccounts=book.pricedAccounts or 0
	book.nextPricedOrder=book.nextPricedOrder or 0
	book.revision=book.revision or 0
	book.version=2
	return book
end
local function quote(book,item,trader)
	book=normalizeBook(book,item)
	local best,own=nil,0
	for _,seller in ipairs(book.orders) do
		if seller==trader then own+=1 elseif not best or marketPrices[item]<best then best=marketPrices[item] end
	end
	for _,lot in ipairs(book.pricedOrders) do
		if lot.seller==trader then own+=1 elseif not best or lot.price<best then best=lot.price end
	end
	return {item=item,bestAsk=best,ownLots=own,openLots=#book.orders+#book.pricedOrders,proceeds=book.proceeds[trader] or 0,
		lotSize=3,minPrice=1,maxPrice=10000,defaultPrice=marketPrices[item],fetchedAt=os.time(),revision=book.revision,
		matchingPolicy="Lowest ask; legacy lots first on equal price, then oldest within each queue."}
end
local function trade(book,trader,order)
	book=normalizeBook(book,order.item)
	local priced=order.protocol==2
	local receipts=if priced then book.pricedReceipts else book.receipts
	local receipt=receipts[trader]
	if receipt and receipt.seq>=order.seq then return book end
	-- Reserve membership in the legacy account registry too. Old servers see a
	-- harmless sequence-zero receipt, so both versions enforce one 4000-user cap.
	-- Existing legacy sellers can always acquire a priced receipt and recover funds.
	if not book.receipts[trader] then
		if book.accounts>=4000 then return nil end
		book.accounts+=1
		if priced then book.receipts[trader]={seq=0,coins=0,units=0,text=""} end
	end
	if priced and not receipt then book.pricedAccounts+=1 end
	local price=order.price or marketPrices[order.item]
	local result={seq=order.seq,coins=0,units=0,text=""}
	local verb=order.verb
	if verb=="list" then
		if #book.orders+#book.pricedOrders>=300 then
			result.units=3
			result.text="Order board full. Your goods were returned."
		else
			if priced then
				book.nextPricedOrder+=1
				table.insert(book.pricedOrders,{seller=trader,price=price,sequence=book.nextPricedOrder})
			else table.insert(book.orders,trader) end
			result.text="Listed 3 "..order.item.." for "..price.." coins."
		end
	elseif verb=="buy" or verb=="cancel" then
		local index,legacyIndex,bestPrice
		for i,seller in ipairs(book.orders) do
			if (verb=="cancel" and seller==trader) or (verb=="buy" and seller~=trader and marketPrices[order.item]<=price) then
				legacyIndex=i;bestPrice=marketPrices[order.item];break
			end
		end
		for i,lot in ipairs(book.pricedOrders) do
			if verb=="cancel" and lot.seller==trader then
				if not legacyIndex and (not index or lot.sequence<book.pricedOrders[index].sequence) then index=i end
			elseif verb=="buy" and lot.seller~=trader and lot.price<=price then
				local best=index and book.pricedOrders[index]
				if not bestPrice or lot.price<bestPrice or (not legacyIndex and best and lot.price==bestPrice and lot.sequence<best.sequence) then
					index=i;legacyIndex=nil;bestPrice=lot.price
				end
			end
		end
		if index or legacyIndex then
			local lot=if legacyIndex then {seller=table.remove(book.orders,legacyIndex),price=marketPrices[order.item]} else table.remove(book.pricedOrders,index)
			if verb=="buy" then
				book.proceeds[lot.seller]=(book.proceeds[lot.seller] or 0)+lot.price
				result.coins=price-lot.price
			end
			result.units=3
			result.text=if verb=="buy" then "Bought 3 "..order.item.." for "..lot.price.." coins; "..result.coins.." reserved coins returned." else "Listing cancelled. Goods returned; legacy lots are cancelled before priced lots."
		else
			result.coins=if verb=="buy" then price else 0
			result.text=if verb=="buy" then "No other player's lot is at or below your limit. Reserved coins returned." else "You have no open listing here."
		end
	else
		result.coins=book.proceeds[trader] or 0
		book.proceeds[trader]=nil
		result.text="Collected "..result.coins.." coins from "..order.item.." sales."
	end
	receipts[trader]=result
	book.revision+=1
	return book
end
local function settle(player)
	local p=profiles[player]
	local order=p.pricedPending or p.pending
	if not persist(player,false) then return "Market waiting for a journal save. Try again." end
	local trader=tostring(player.UserId)
	local result,committed
	local function apply(old)
		local nextBook=trade(old,trader,order)
		return nextBook
	end
	local key="market_v1_"..order.item
	local ok=pcall(function()
		if preview[player] then committed=apply(previewBooks[key]);previewBooks[key]=committed or previewBooks[key]
		else committed=store:UpdateAsync(key,apply) end
	end)
	if not ok then return "Order pending. The exchange will retry safely." end
	result=committed and (if order.protocol==2 then committed.pricedReceipts[trader] else committed.receipts[trader]) or nil
	if committed then
		marketViews[player]=quote(committed,order.item,trader)
		if not preview[player] then rememberBook(key,committed) end
	end
	if not result then
		result={units=if order.verb=="list" then 3 else 0,coins=if order.verb=="buy" then (order.price or marketPrices[order.item]) else 0,
			text="This exchange is at capacity. Your reservation was returned."}
	end
	p.items[order.item]=(p.items[order.item] or 0)+result.units
	p.coins+=result.coins
	if order.protocol==2 then p.pricedPending=nil else p.pending=nil end
	return result.text
end
exchangeAction=function(player,verb,item,resume)
	local p=profiles[player]
	local price
	if verb=="list" or verb=="buy" then
		local commodity,raw=string.match(item,"^(%a+):(%d+)$")
		if commodity then
			price=tonumber(raw)
			if #raw>5 or not price or price<1 or price>10000 or price%1~=0 then return "Use a whole lot price from 1 to 10000 coins." end
			item=commodity
		elseif string.find(item,":",1,true) then return "Use a whole lot price from 1 to 10000 coins." end
	end
	if not marketPrices[item] then return "Choose a market commodity." end
	if p.ironman then return "Ironman journals cannot use the player exchange." end
	if exchangeBusy[player] then return "An order is already being processed." end
	if verb=="market" then
		if os.clock()<(marketReads[player] or 0) then return "Quote refreshed recently. Prices can change; purchases use your limit." end
		marketReads[player]=os.clock()+3
		local ok,book
		if preview[player] then ok,book=true,previewBooks["market_v1_"..item] else ok,book=cachedBook(player,"market_v1_"..item) end
		if not ok then return book or "Market quote unavailable. Your previous quote may be stale." end
		marketViews[player]=quote(book,item,tostring(player.UserId))
		return "Market quote refreshed. Three units per lot; buy uses your maximum total price."
	end
	price=price or marketPrices[item]
	local idle=not p.pending and not p.pricedPending
	-- The cached view is exact for own lots: they only grow through this session's
	-- own listings, each of which refreshes the view when it commits. Proceeds grow
	-- through other players' purchases, so collecting them always reads the DataStore.
	local view=marketViews[player]
	if idle and verb=="cancel" and view and view.item==item and view.ownLots==0 then return "You have no open listing here." end
	-- Every writing verb touches the player key and the shared market key; pace them.
	if not resume and os.clock()<(exchangeReady[player] or 0) then
		return "The exchange is still recording your last order. Try again in "..math.ceil(exchangeReady[player]-os.clock()).."s."
	end
	if idle and verb=="list" and (p.items[item] or 0)<3 then return "A market lot needs 3 "..item.."." end
	if idle and verb=="buy" and p.coins<price then return "You need "..price.." purse coins to reserve this buy limit." end
	if not resume then
		local allowed,wait=spendMarketBudget(player,2)
		if not allowed then return marketBusy(wait) end
	end
	if idle then
		if verb=="list" and not spend(p,{[item]=3}) then return "A market lot needs 3 "..item.."." end
		if verb=="buy" then p.coins-=price end
		p.started=true
		p.pricedSeq=(p.pricedSeq or 0)+1
		p.pricedPending={seq=p.pricedSeq,verb=verb,item=item,price=price,protocol=2}
	end
	exchangeReady[player]=os.clock()+EXCHANGE_COOLDOWN
	exchangeBusy[player]=true
	local ok,message=pcall(settle,player)
	exchangeBusy[player]=nil
	return if ok then message else "Exchange delayed. Retry to recover your order."
end
resumeExchange=function(player)
	local p=profiles[player]
	for _=1,2 do
		if not p or not (p.pending or p.pricedPending) then break end
		local order=p.pricedPending or p.pending
		local message=exchangeAction(player,order.verb,order.item,true)
		if player.Parent then update:FireClient(player,snapshot(player,message)) end
		if (p.pricedPending or p.pending)==order then break end
	end
	if Econ.resume then Econ.resume(player) end
end

------------------------------------------------------------------------------
-- Economy: Bazaar standing orders (commodities) and the Auction House (gear).
-- Same durability pattern as the exchange above: escrow is taken into the
-- profile (p.econPending, with a random nonce) and saved before the shared key
-- is written. Keys: bazaar_v1_<item>, auction_v1_<kind> (auction price history:
-- hist:auction:<kind>, written after the sale commits; see Prices.mergeAuction).
--
-- Receipts (one per trader, {n=nonce, coins, items, at, text}; seq only for legacy
-- nonce-less orders) make a
-- replayed order apply exactly once: an order applies only when its nonce differs
-- from the trader's receipt, and settles only against the receipt with its nonce.
-- Keys stay small and bounded:
--   * zero-effect orders (nothing filled, rested, cancelled or collected) never
--     write: the transform cancels and the server refunds the escrow locally;
--     claims with nothing to collect are answered from a read, without any write;
--   * only the newest receipt keeps its text; a trader's receipt is replaced by
--     their next order (which proves the old one was applied);
--   * receipts of traders with no open orders/listings and nothing to collect
--     ("inert") expire after RECEIPT_TTL; at capacity the oldest inert receipt
--     older than RECEIPT_EVICT_AGE gives up its slot to a newcomer;
--   * capacity counts live receipts (traders with state), never lifetime traders.
------------------------------------------------------------------------------
do
local Rules=Data.Economy
local previewEcon={}
local READ_INTERVAL=2
local RECEIPT_TTL=14*86400
local RECEIPT_EVICT_AGE=3600
-- Live trader slots per key, so the worst-case value stays far below the
-- DataStore per-key budget (see the size fixtures in verify-gameplay: every
-- economy key stays <= 480 KB). Auction keys hold up to 10 returned items per
-- trader, so they take fewer traders (500) than Bazaar keys.
local LIVE_CAP={bazaar=1500,auction=500}
local categorySet={}
for _,kind in ipairs(Rules.auctionCategories) do categorySet[kind]=true end
local bazaarVerbs={bid=true,offer=true,buyNow=true,sellToBid=true,bidCancel=true,bidClaim=true}
Econ.verbs={bazaar=true,ahBrowse=true,ahList=true,ahBuy=true,ahCancel=true,ahClaim=true}
for verb in pairs(bazaarVerbs) do Econ.verbs[verb]=true end
Econ.limits={receiptTtl=RECEIPT_TTL,evictAge=RECEIPT_EVICT_AGE,liveCap=LIVE_CAP}
local function liveCap(kind) return math.min(Rules.accountCap,LIVE_CAP[kind]) end
local function whole(raw,digits,low,high)
	if type(raw)~="string" or not string.match(raw,"^%d+$") or #raw>digits then return nil end
	local n=tonumber(raw)
	if not n or n<low or n>high or n%1~=0 then return nil end
	return n
end
local function itemName(id) return Data.Items[id] and Data.Items[id].name or id end
local function mirror(p)
	if type(p.econOrders)~="table" then p.econOrders={} end
	if type(p.econListings)~="table" then p.econListings={} end
	return p.econOrders,p.econListings
end
local function normalizeBazaar(book)
	book=book or {}
	book.bids=book.bids or {}
	book.asks=book.asks or {}
	book.claims=book.claims or {}
	book.receipts=book.receipts or {}
	book.accounts=book.accounts or 0
	book.nextId=book.nextId or 0
	book.revision=book.revision or 0
	book.version=1
	return book
end
local function normalizeAuction(book)
	book=book or {}
	book.listings=book.listings or {}
	book.proceeds=book.proceeds or {}
	book.returns=book.returns or {}
	book.receipts=book.receipts or {}
	book.accounts=book.accounts or 0
	book.nextId=book.nextId or 0
	book.revision=book.revision or 0
	book.version=1
	return book
end
-- Traders that still hold state in a book (open orders/listings or something to collect).
local function busyTraders(book,kind)
	local busy={}
	if kind=="bazaar" then
		for _,side in ipairs({"bids","asks"}) do for _,o in ipairs(book[side]) do busy[o.owner]=true end end
		for id,c in pairs(book.claims) do
			if type(c)=="table" and ((c.units or 0)>0 or (c.coins or 0)>0) then busy[id]=true else book.claims[id]=nil end
		end
	else
		for _,l in ipairs(book.listings) do busy[l.seller]=true end
		for id,n in pairs(book.proceeds) do if (tonumber(n) or 0)>0 then busy[id]=true else book.proceeds[id]=nil end end
		for id,back in pairs(book.returns) do if type(back)=="table" and next(back) then busy[id]=true else book.returns[id]=nil end end
	end
	return busy
end
-- The receipt proves this exact order was applied. Orders written before nonces
-- existed fall back to the sequence number (legacy receipts have no nonce).
local function receiptMatches(receipt,order)
	if type(receipt)~="table" then return false end
	if order.nonce then return receipt.n==order.nonce end
	return receipt.n==nil and receipt.seq==order.seq
end
local function alreadyApplied(receipt,order)
	if type(receipt)~="table" then return false end
	if order.nonce then return receipt.n==order.nonce end
	return receipt.n==nil and (tonumber(receipt.seq) or 0)>=order.seq
end
-- Can uid hold a receipt? Returns admitted, and the inert receipt to evict (if any).
local function admission(book,kind,uid,now,busy)
	if book.receipts[uid] then return true,nil end
	local live=0
	for _ in pairs(book.receipts) do live+=1 end
	if live<liveCap(kind) then return true,nil end
	local oldest,oldestAt
	for id,r in pairs(book.receipts) do
		local at=tonumber(type(r)=="table" and r.at) or now
		if not busy[id] and now-at>=RECEIPT_EVICT_AGE and (not oldestAt or at<oldestAt) then oldest,oldestAt=id,at end
	end
	return oldest~=nil,oldest
end
-- Runs on every write: strips old receipt text, stamps legacy receipts and
-- expires inert receipts past their TTL. Keeps book.accounts = live receipts.
local function prune(book,kind,uid,now,busy)
	local live=0
	for id,r in pairs(book.receipts) do
		if type(r)~="table" then
			book.receipts[id]=nil
		else
			r.at=tonumber(r.at) or now
			if r.n~=nil then r.seq=nil end -- a nonce receipt never needs its sequence number
			if id~=uid then r.text=nil;r.open=nil end
			if id~=uid and not busy[id] and now-r.at>RECEIPT_TTL then book.receipts[id]=nil else live+=1 end
		end
	end
	book.accounts=live
end
-- Bids are kept highest price first, asks lowest first; equal prices keep
-- arrival order (FIFO), so the head of each list is always next to fill.
local function insertOrder(list,order,descending)
	local at=#list+1
	for i,o in ipairs(list) do
		if (descending and order.price>o.price) or (not descending and order.price<o.price) then at=i;break end
	end
	table.insert(list,at,order)
end
-- A taker crosses the opposite side at each maker's price, skipping its own orders.
local function take(book,uid,side,qty,limit,fills)
	local orders=if side=="buy" then book.asks else book.bids
	local filled,value,i=0,0,1
	while qty>0 and i<=#orders do
		local o=orders[i]
		if (side=="buy" and o.price>limit) or (side=="sell" and o.price<limit) then break end
		if o.owner==uid then
			i+=1
		else
			local n=math.min(qty,o.qty)
			o.qty-=n
			qty-=n
			filled+=n
			value+=n*o.price
			if fills then table.insert(fills,{o.price,n,o.owner,uid}) end -- §33 price history (maker's price; maker / taker for pair caps)
			local claim=book.claims[o.owner] or {units=0,coins=0}
			book.claims[o.owner]=claim
			if side=="buy" then claim.coins+=n*o.price else claim.units+=n end
			if o.qty==0 then table.remove(orders,i) else i+=1 end
		end
	end
	return filled,value
end
local function ownOrders(book,uid,compact)
	local open={}
	for _,side in ipairs({"bids","asks"}) do
		for _,o in ipairs(book[side]) do
			if o.owner==uid then
				table.insert(open,if compact then {o.id,o.price,o.qty,if side=="bids" then 1 else 2} else {id=o.id,side=if side=="bids" then "bid" else "ask",price=o.price,qty=o.qty})
			end
		end
	end
	return open
end
local function joined(text,more) return if text~="" then text.." "..more else more end
-- Applies one order to a normalized book. Returns {coins, items, text, changed};
-- changed=false means the book is untouched and the result is a pure refund.
local function bazaarTrade(book,uid,order)
	local verb,qty,price,name=order.verb,order.qty or 0,order.price or 0,itemName(order.item)
	local coins,units,text,changed=0,0,"",false
	local fills={}
	local room=#book.bids+#book.asks<Rules.bookCap
	if verb=="bid" or verb=="buyNow" then
		local filled,cost=take(book,uid,"buy",qty,price,fills)
		units=filled
		coins=filled*price-cost
		local rest=qty-filled
		if filled>0 then changed=true;text="Bought "..filled.." "..name.." for "..cost.." coins." end
		if rest>0 and verb=="bid" and room then
			book.nextId+=1
			insertOrder(book.bids,{id=book.nextId,owner=uid,price=price,qty=rest},true)
			changed=true
			text=joined(text,"Buy order #"..book.nextId..": "..rest.." "..name.." at "..price.." each, coins escrowed.")
		elseif rest>0 then
			coins+=rest*price
			text=joined(text,(if verb=="bid" then "The order book is full; " else "No sell offer at or below "..price.."; ")..rest.." unfilled, coins returned.")
		end
	elseif verb=="offer" or verb=="sellToBid" then
		local filled,value=take(book,uid,"sell",qty,price,fills)
		coins=value
		local rest=qty-filled
		if filled>0 then changed=true;text="Sold "..filled.." "..name.." for "..value.." coins." end
		if rest>0 and verb=="offer" and room then
			book.nextId+=1
			insertOrder(book.asks,{id=book.nextId,owner=uid,price=price,qty=rest},false)
			changed=true
			text=joined(text,"Sell offer #"..book.nextId..": "..rest.." "..name.." at "..price.." each, goods escrowed.")
		elseif rest>0 then
			units+=rest
			text=joined(text,(if verb=="offer" then "The order book is full; " else "No buy order at or above "..price.."; ")..rest.." unsold returned.")
		end
	elseif verb=="bidCancel" then
		local found,side
		for _,list in ipairs({"bids","asks"}) do
			for i,o in ipairs(book[list]) do
				if o.id==order.id and o.owner==uid then found=table.remove(book[list],i);side=list;break end
			end
			if found then break end
		end
		if found then changed=true end
		if found and side=="bids" then
			coins+=found.qty*found.price
			text="Buy order #"..found.id.." cancelled; "..found.qty*found.price.." escrowed coins refunded."
		elseif found then
			units+=found.qty
			text="Sell offer #"..found.id.." cancelled; "..found.qty.." "..name.." returned."
		else
			text="Order #"..order.id.." is no longer open; it may have filled."
		end
	end
	-- Every write also collects this trader's filled goods and sale coins.
	local claim=book.claims[uid]
	book.claims[uid]=nil
	if claim and (claim.units>0 or claim.coins>0) then
		changed=true
		units+=claim.units
		coins+=claim.coins
		text=joined(text,"Collected "..claim.units.." "..name.." and "..claim.coins.." coins from filled orders.")
	elseif verb=="bidClaim" then
		text="Nothing to collect yet."
	end
	return {coins=coins,items=if units>0 then {[order.item]=units} else {},text=text,changed=changed,fills=fills}
end
-- Expired listings leave the board; the item waits for its seller's claim.
local function purgeExpired(book,now)
	local i=1
	while i<=#book.listings do
		local l=book.listings[i]
		if l.expires<=now then
			local back=book.returns[l.seller] or {}
			back[l.item]=(back[l.item] or 0)+1
			book.returns[l.seller]=back
			table.remove(book.listings,i)
		else
			i+=1
		end
	end
end
local function ownListings(book,uid)
	local open={}
	for _,l in ipairs(book.listings) do
		if l.seller==uid then table.insert(open,{l.id,l.item,l.price,l.expires}) end
	end
	return open
end
local function auctionTrade(book,uid,order,now)
	purgeExpired(book,now)
	local coins,items,text,changed=0,{},"",false
	local sale -- §33 price history: {item, price} of a completed sale
	local function give(id,n) items[id]=(items[id] or 0)+n end
	local verb=order.verb
	local index
	for i,l in ipairs(book.listings) do if l.id==order.id then index=i;break end end
	local listing=index and book.listings[index]
	if verb=="ahList" then
		if #book.listings>=Rules.auctionCap then
			give(order.item,1)
			coins+=order.fee
			text="The Auction House is full. Your item and listing fee were returned."
		else
			book.nextId+=1
			table.insert(book.listings,{id=book.nextId,seller=uid,item=order.item,price=order.price,expires=now+Rules.auctionDuration})
			changed=true
			text="Listed "..itemName(order.item).." for "..order.price.." coins (listing #"..book.nextId..", fee "..order.fee.." coins). It expires in 24 hours."
		end
	elseif verb=="ahBuy" then
		if not listing then
			coins+=order.price
			text="That listing is gone (sold, cancelled or expired). Your coins were returned."
		elseif listing.seller==uid then
			coins+=order.price
			text="You cannot buy your own listing. Your coins were returned."
		elseif listing.price>order.price then
			coins+=order.price
			text="That listing costs more than you offered. Your coins were returned."
		else
			table.remove(book.listings,index)
			book.proceeds[listing.seller]=(book.proceeds[listing.seller] or 0)+listing.price
			give(listing.item,1)
			coins+=order.price-listing.price
			sale={id=listing.id,item=listing.item,price=listing.price,seller=listing.seller,buyer=uid}
			changed=true
			text="Bought "..itemName(listing.item).." for "..listing.price.." coins."
		end
	elseif verb=="ahCancel" then
		if listing and listing.seller==uid then
			table.remove(book.listings,index)
			give(listing.item,1)
			changed=true
			text="Listing #"..listing.id.." cancelled; "..itemName(listing.item).." returned. The listing fee is not refunded."
		else
			text="That listing is no longer open; it may have sold or expired."
		end
	end
	-- Every write also collects this seller's proceeds and expired items.
	local proceeds=book.proceeds[uid] or 0
	local back=book.returns[uid]
	book.proceeds[uid],book.returns[uid]=nil,nil
	local returned=0
	for id,n in pairs(back or {}) do give(id,n);returned+=n end
	if proceeds>0 or returned>0 then
		changed=true
		coins+=proceeds
		text=joined(text,"Collected "..proceeds.." coins of sales and "..returned.." expired item"..(if returned==1 then "" else "s")..".")
	elseif verb=="ahClaim" then
		text="Nothing to collect in this category yet."
	end
	return {coins=coins,items=items,text=text,changed=changed,sale=sale}
end
-- Has uid anything to collect in this book right now?
local function collectable(book,kind,uid,now)
	if kind=="bazaar" then
		local claim=book.claims[uid]
		return claim~=nil and ((claim.units or 0)>0 or (claim.coins or 0)>0)
	end
	if (book.proceeds[uid] or 0)>0 then return true end
	if type(book.returns[uid])=="table" and next(book.returns[uid]) then return true end
	for _,l in ipairs(book.listings) do if l.seller==uid and l.expires<=now then return true end end
	return false
end
-- One write transform for both books. outcome.kind: "applied" (receipt written),
-- "replay" (this order's receipt already exists), "noop" (no effect: refund locally),
-- "full" (no slot for a new trader) or "stale" (a legacy order superseded by its receipt).
local function transact(old,kind,uid,order,now)
	local book=if kind=="bazaar" then normalizeBazaar(old) else normalizeAuction(old)
	local receipt=book.receipts[uid]
	if alreadyApplied(receipt,order) then
		return nil,{kind=if receiptMatches(receipt,order) then "replay" else "stale",book=book,receipt=receipt}
	end
	local busy=busyTraders(book,kind)
	local admitted,evict=admission(book,kind,uid,now,busy)
	local result=if kind=="bazaar" then bazaarTrade(book,uid,order) else auctionTrade(book,uid,order,now)
	if not result.changed then return nil,{kind="noop",book=book,text=result.text} end
	if not admitted then return nil,{kind="full",book=book} end
	if evict then book.receipts[evict]=nil end
	-- §33 price history: Bazaar fills are recorded in the same atomic write as the
	-- trade (cross-server; replays never reach here). Auction sales and any legacy
	-- in-key auction history (moved out on this write) go to hist:auction:<cat>.
	if Systems.recordTrade then Systems.recordTrade(book,kind,order,result,now) end
	local moved
	if kind~="bazaar" and book.history~=nil then
		moved=if type(book.history)=="table" and next(book.history) then book.history else nil
		book.history=nil
	end
	-- Nonce orders match on n alone; seq is kept only for legacy (nonce-less) orders.
	receipt={seq=if order.nonce then nil else order.seq,n=order.nonce,coins=result.coins,items=result.items,at=now,text=result.text}
	book.receipts[uid]=receipt
	prune(book,kind,uid,now,busyTraders(book,kind))
	book.revision+=1
	return book,{kind="applied",book=book,receipt=receipt,sale=result.sale,moved=moved}
end
Econ.transact=transact
local function depthOf(list)
	local levels={}
	for _,o in ipairs(list) do
		local last=levels[#levels]
		if last and last.price==o.price then
			last.qty+=o.qty
			last.orders+=1
		elseif #levels<Rules.depth then
			table.insert(levels,{price=o.price,qty=o.qty,orders=1})
		else
			break
		end
	end
	return levels
end
local function bestOther(list,uid)
	for _,o in ipairs(list) do if o.owner~=uid then return o.price end end
	return nil
end
local function bazaarView(book,item,uid,now)
	book=normalizeBazaar(book)
	local bestBid,bestAsk=bestOther(book.bids,uid),bestOther(book.asks,uid)
	local claim=book.claims[uid]
	return {item=item,bids=depthOf(book.bids),asks=depthOf(book.asks),bestBid=bestBid,bestAsk=bestAsk,
		spread=if bestBid and bestAsk then bestAsk-bestBid else nil,openOrders=#book.bids+#book.asks,mine=ownOrders(book,uid),
		claimUnits=claim and claim.units or 0,claimCoins=claim and claim.coins or 0,fetchedAt=now,revision=book.revision,
		history=Data.Systems.Prices.summary(book.history,now,item), -- §33 hourly price history (7 days)
		matchingPolicy="Highest bid and lowest offer fill first; equal prices fill oldest first. Your own orders never match each other."}
end
local function auctionView(book,cat,uid,page,now)
	book=normalizeAuction(book)
	local active,expired={},0
	for _,l in ipairs(book.listings) do
		if l.expires>now then table.insert(active,l) elseif l.seller==uid then expired+=1 end
	end
	table.sort(active,function(a,b) if a.price~=b.price then return a.price<b.price end return a.id<b.id end)
	local pages=math.max(1,math.ceil(#active/Rules.pageSize))
	page=math.clamp(page,1,pages)
	local rows={}
	for i=(page-1)*Rules.pageSize+1,math.min(#active,page*Rules.pageSize) do
		local l=active[i]
		table.insert(rows,{id=l.id,item=l.item,price=l.price,remaining=l.expires-now,own=l.seller==uid})
	end
	for _,n in pairs(book.returns[uid] or {}) do expired+=n end
	return {category=cat,page=page,pages=pages,total=#active,listings=rows,proceeds=book.proceeds[uid] or 0,returns=expired,fetchedAt=now,revision=book.revision}
end
-- Validates a request without changing the profile. Returns the order or a message.
local function prepare(p,verb,item)
	local orders,listings=mirror(p)
	if bazaarVerbs[verb] then
		local id,a,b
		if verb=="bidClaim" then id=string.match(item,"^(%w+)$")
		elseif verb=="bidCancel" then id,a=string.match(item,"^(%w+):(%d+)$")
		else
			id,a,b=string.match(item,"^(%w+):(%d+):(%d+)$")
			if not id and verb=="sellToBid" then id,a=string.match(item,"^(%w+):(%d+)$") end
		end
		if not id or not Rules.isCommodity(id) then return nil,"Choose a Bazaar commodity (a resource or material) and a valid order." end
		local order={kind="bazaar",verb=verb,item=id,key="bazaar_v1_"..id,coins=0,units=0}
		if verb=="bidCancel" then
			order.id=whole(a,9,1,999999999)
			if not order.id then return nil,"Choose one of your order numbers." end
		elseif verb~="bidClaim" then
			order.qty=whole(a,3,1,Rules.maxQuantity)
			if not order.qty then return nil,"Choose a whole quantity from 1 to "..Rules.maxQuantity.."." end
			order.price=if verb=="sellToBid" and b==nil then Rules.minPrice else whole(b,7,Rules.minPrice,Rules.maxPrice)
			if not order.price then return nil,"Use a whole unit price from 1 to 1,000,000 coins." end
			if (verb=="bid" or verb=="offer") and #orders>=Rules.orderCap then return nil,"You already have "..Rules.orderCap.." open Bazaar orders. Claim or cancel one first." end
			if verb=="bid" or verb=="buyNow" then
				order.coins=order.qty*order.price
				if p.coins<order.coins then return nil,"You need "..order.coins.." purse coins to escrow this order." end
			else
				order.units=order.qty
				if (p.items[id] or 0)<order.qty then return nil,"You need "..order.qty.." "..itemName(id).." in your satchel." end
			end
		end
		return order
	end
	if verb=="ahList" then
		local id,raw=string.match(item,"^(%w+):(%d+)$")
		local cat=id and Rules.auctionCategory(id)
		if not cat then return nil,"Choose a weapon, armor piece, tool, accessory or pet item to auction." end
		local price=whole(raw,7,Rules.minPrice,Rules.maxPrice)
		if not price then return nil,"Use a whole buy-it-now price from 1 to 1,000,000 coins." end
		if (p.items[id] or 0)<1 then return nil,"You do not have "..itemName(id).."." end
		if isEquipped(p,id) then return nil,"Unequip "..itemName(id).." (or take it out of your accessory bag) before listing it." end
		if type(p.enchants[id])=="table" and next(p.enchants[id]) then return nil,"Enchanted gear cannot be auctioned: enchants stay bound to your journal." end
		if Progression.isUpgraded(p,id) then return nil,"Upgraded gear cannot be auctioned: reforges, stars and tomes stay bound to your journal." end
		if #listings>=Rules.listingCap then return nil,"You already have "..Rules.listingCap.." auction listings. Claim or cancel one first." end
		local fee=if Council.auctionFee then Council.auctionFee(price) else Rules.auctionFee(price) -- §36 council perk: cheaper listing fee
		if p.coins<fee then return nil,"The listing fee is "..fee.." purse coins." end
		return {kind="auction",verb=verb,cat=cat,key="auction_v1_"..cat,item=id,price=price,fee=fee,coins=fee,units=1}
	end
	local cat,a,b
	if verb=="ahBuy" then cat,a,b=string.match(item,"^(%a+):(%d+):(%d+)$")
	elseif verb=="ahCancel" then cat,a=string.match(item,"^(%a+):(%d+)$")
	else cat=string.match(item,"^(%a+)$") end
	if not cat or not categorySet[cat] then return nil,"Choose an auction category and listing." end
	local order={kind="auction",verb=verb,cat=cat,key="auction_v1_"..cat,coins=0,units=0}
	if verb~="ahClaim" then
		order.id=whole(a,9,1,999999999)
		if not order.id then return nil,"Choose a listing." end
	end
	if verb=="ahBuy" then
		order.price=whole(b,7,Rules.minPrice,Rules.maxPrice)
		if not order.price then return nil,"Use the listing's whole coin price." end
		if p.coins<order.price then return nil,"You need "..order.price.." purse coins to buy this listing." end
		order.coins=order.price
	end
	return order
end
local function refund(p,order)
	p.coins+=order.coins
	if order.units>0 then p.items[order.item]=(p.items[order.item] or 0)+order.units end
end
local function remember(player,order,book,uid,now)
	local views=Econ.views[player] or {}
	Econ.views[player]=views
	if order.kind=="bazaar" then
		views.bazaar=bazaarView(book,order.item,uid,now)
	else
		local page=if views.auction and views.auction.category==order.cat then views.auction.page else 1
		views.auction=auctionView(book,order.cat,uid,page,now)
	end
end
-- Rebuilds this journal's mirror of its open orders/listings in one book.
local function remirror(p,order,book,uid)
	local orders,listings=mirror(p)
	local kept={}
	if order.kind=="bazaar" then
		for _,o in ipairs(orders) do if o.item~=order.item then table.insert(kept,o) end end
		for _,o in ipairs(ownOrders(book,uid,true)) do table.insert(kept,{item=order.item,id=o[1],price=o[2],qty=o[3],side=if o[4]==1 then "bid" else "ask"}) end
		p.econOrders=kept
	else
		for _,l in ipairs(listings) do if l.cat~=order.cat then table.insert(kept,l) end end
		for _,l in ipairs(ownListings(book,uid)) do table.insert(kept,{cat=order.cat,id=l[1],item=l[2],price=l[3],expires=l[4]}) end
		p.econListings=kept
	end
end
-- §33 auction price history: its own key per category (Prices.histKey), off the
-- trade's atomic write so the auction key keeps its size budget. Committed
-- sales (and legacy in-key history moved out by a write) are queued per server
-- and merged by one best-effort UpdateAsync per category every Prices.FLUSH
-- seconds (DataStore: one write per key per 6 s); a failed flush retries up to
-- Prices.ATTEMPTS times. Entries carry ids ("s<listing>", "m<revision>") and
-- Prices.mergeAuction skips ids already merged, so a retried flush whose
-- acknowledgement was lost counts nothing twice. Reads (priceCheck) go through
-- the shared read cache, refreshed by this server's own flushes.
local HP=Data.Systems.Prices
local histQueue,histStash,histStashed,histScheduled,histFlushing={},{},0,false,false
local flushHistory
local function scheduleFlush()
	if histScheduled then return end
	histScheduled=true
	task.delay(HP.FLUSH,function() flushHistory() end)
end
flushHistory=function()
	histScheduled=false
	if not store then return end
	if histFlushing then scheduleFlush() return end
	histFlushing=true
	local cats={}
	for cat in pairs(histQueue) do table.insert(cats,cat) end
	for _,cat in ipairs(cats) do
		local q=histQueue[cat]
		if q and #q>0 then
			local batch=table.clone(q)
			local key=HP.histKey(cat)
			local ok,committed=pcall(function()
				return store:UpdateAsync(key,function(old)
					local book,added=HP.mergeAuction(old,batch,HP.hour(os.time()))
					if added==0 then return nil end
					return book
				end)
			end)
			for _,e in ipairs(batch) do
				local at=table.find(q,e)
				if at and (ok or (e.tries or 0)+1>=HP.ATTEMPTS) then table.remove(q,at) elseif at then e.tries=(e.tries or 0)+1 end
			end
			if ok and type(committed)=="table" then rememberBook(key,committed) end
		end
	end
	histFlushing=false
	for _,cat in ipairs(cats) do if histQueue[cat] and #histQueue[cat]==0 then histQueue[cat]=nil end end
	if next(histQueue) then scheduleFlush() end
end
Econ.flushHistory=function() if next(histQueue) then flushHistory() end end
local function queueHistory(cat,entries,local_)
	if local_ then
		-- Studio preview: the in-memory books merge at once.
		local key=HP.histKey(cat)
		local book,added=HP.mergeAuction(deepCopy(previewEcon[key]),entries,HP.hour(os.time()))
		if added>0 then previewEcon[key]=book end
		return
	end
	local q=histQueue[cat] or {}
	histQueue[cat]=q
	for _,e in ipairs(entries) do table.insert(q,e) end
	while #q>HP.QUEUE do table.remove(q,1) end
	scheduleFlush()
end
-- History entries of an applied auction write (nil when it had none).
local function historyEntries(outcome,now)
	local entries={}
	if type(outcome.moved)=="table" then table.insert(entries,{id="m"..tostring(outcome.book.revision),moved=outcome.moved}) end
	local sale=outcome.sale
	if type(sale)=="table" then
		table.insert(entries,{id="s"..tostring(sale.id),item=sale.item,h=HP.hour(now),price=sale.price,seller=sale.seller,buyer=sale.buyer})
	end
	return if #entries>0 then entries else nil
end
local function settle(player)
	local p=profiles[player]
	local order=p.econPending
	if not persist(player,false) then return "Market waiting for a journal save. Try again." end
	local uid=tostring(player.UserId)
	local now=os.time()
	local outcome
	local function apply(old)
		outcome=nil
		local book,result=transact(old,order.kind,uid,order,now)
		outcome=result
		return book
	end
	local ok=pcall(function()
		if preview[player] then
			local committed=apply(deepCopy(previewEcon[order.key]))
			if committed then previewEcon[order.key]=deepCopy(committed) end
		else
			store:UpdateAsync(order.key,apply)
		end
	end)
	-- §33 auction history: queued once the write is known to have committed. An
	-- ambiguous write (acknowledgement lost) keeps its entries by nonce; the
	-- replay that proves the commit queues them.
	local entries=if order.kind=="auction" and outcome and outcome.kind=="applied" then historyEntries(outcome,now) else nil
	if not ok or not outcome then
		if entries and order.nonce then
			if not histStash[order.nonce] then histStashed+=1 end
			if histStashed>64 then histStash,histStashed={},1 end
			histStash[order.nonce]=entries
		end
		return "Order pending. The exchange will retry safely."
	end
	if order.kind=="auction" and order.nonce then
		local stashed=histStash[order.nonce]
		if stashed then histStash[order.nonce]=nil; histStashed-=1 end
		if outcome.kind=="replay" then entries=stashed end
		if entries then queueHistory(order.cat,entries,preview[player]) end
	end
	if not preview[player] then rememberBook(order.key,outcome.book) end
	if outcome.kind=="noop" then
		refund(p,order)
		p.econPending=nil
		remirror(p,order,outcome.book,uid)
		remember(player,order,outcome.book,uid,now)
		return outcome.text
	elseif outcome.kind~="applied" and outcome.kind~="replay" then
		refund(p,order)
		p.econPending=nil
		return "This market is at capacity. Your escrow was returned."
	end
	local receipt=outcome.receipt
	p.coins+=tonumber(receipt.coins) or 0
	for id,n in pairs(receipt.items or {}) do
		if Data.Items[id] and n>0 then p.items[id]=(p.items[id] or 0)+n end
	end
	remirror(p,order,outcome.book,uid)
	p.econPending=nil
	remember(player,order,outcome.book,uid,now)
	return receipt.text or "Recovered order settled."
end
local function read(player,verb,item)
	if os.clock()<(Econ.reads[player] or 0) then return "Prices were refreshed moments ago. Try again shortly." end
	local key,id,cat,page
	if verb=="bazaar" then
		id=string.match(item,"^(%w+)$")
		if not id or not Rules.isCommodity(id) then return "Choose a Bazaar commodity (a resource or material)." end
		key="bazaar_v1_"..id
	else
		local raw
		cat,raw=string.match(item,"^(%a+):(%d+)$")
		if not cat then cat=string.match(item,"^(%a+)$") end
		page=if raw then whole(raw,2,1,Rules.maxPage) else 1
		if not cat or not categorySet[cat] or not page then return "Choose an auction category and page." end
		key="auction_v1_"..cat
	end
	local ok,book
	if preview[player] then ok,book=true,deepCopy(previewEcon[key]) else ok,book=cachedBook(player,key) end
	if not ok then return book or "The ledger could not be read. Your previous view may be stale." end
	Econ.reads[player]=os.clock()+READ_INTERVAL
	local views=Econ.views[player] or {}
	Econ.views[player]=views
	local uid=tostring(player.UserId)
	if verb=="bazaar" then
		views.bazaar=bazaarView(book,id,uid,os.time())
		return itemName(id).." order book refreshed. Prices are per unit."
	end
	views.auction=auctionView(book,cat,uid,page,os.time())
	return Rules.categoryNames[cat].." auctions refreshed (page "..views.auction.page.." of "..views.auction.pages..")."
end
-- Orders carry a random nonce so a rolled-back journal (whose econSeq restarts)
-- can never settle against, or be skipped because of, an older receipt.
local function newNonce()
	local guid=string.gsub(HttpService:GenerateGUID(false),"[^%w]","")
	return string.sub(guid,1,16)
end
Econ.action=function(player,verb,item,resume)
	local p=profiles[player]
	if p.ironman then return "Ironman journals cannot use the Bazaar or Auction House." end
	if exchangeBusy[player] then return "An order is already being processed." end
	if type(item)~="string" then item="" end
	if verb=="bazaar" or verb=="ahBrowse" then return read(player,verb,item) end
	local pending=p.econPending
	local order
	if not pending then
		local problem
		order,problem=prepare(p,verb,item)
		if not order then return problem end
	end
	-- Every writing verb touches the player key and a shared key; pace them.
	if not resume and os.clock()<(exchangeReady[player] or 0) then
		return "The exchange is still recording your last order. Try again in "..math.ceil(exchangeReady[player]-os.clock()).."s."
	end
	-- A claim with nothing to collect never writes: answer it from the shared
	-- read cache (or one GetAsync), and refresh the trader's view.
	if not pending and (verb=="bidClaim" or verb=="ahClaim") then
		local ok,book
		if preview[player] then ok,book=true,deepCopy(previewEcon[order.key]) else ok,book=cachedBook(player,order.key) end
		if not ok then return book or "The ledger could not be read. Try again shortly." end
		local now=os.time()
		local kind=order.kind
		book=if kind=="bazaar" then normalizeBazaar(book) else normalizeAuction(book)
		if not collectable(book,kind,tostring(player.UserId),now) then
			remember(player,order,book,tostring(player.UserId),now)
			return if kind=="bazaar" then "Nothing to collect yet." else "Nothing to collect in this category yet."
		end
	end
	if not resume then
		local allowed,wait=spendMarketBudget(player,2)
		if not allowed then return marketBusy(wait) end
	end
	if not pending then
		p.coins-=order.coins
		if order.units>0 then p.items[order.item]-=order.units end
		p.started=true
		p.econSeq=(tonumber(p.econSeq) or 0)+1
		order.seq=p.econSeq
		order.nonce=newNonce()
		order.at=os.time()
		p.econPending=order
	end
	exchangeReady[player]=os.clock()+EXCHANGE_COOLDOWN
	exchangeBusy[player]=true
	local ok,message=pcall(settle,player)
	exchangeBusy[player]=nil
	if not ok then message="Exchange delayed. Retry to recover your order." end
	if p.econPending and not preview[player] then
		-- Retry an ambiguous order soon, so its receipt is consumed while it is fresh.
		local stuck=p.econPending
		task.delay(30,function()
			if player.Parent and profiles[player]==p and p.econPending==stuck and Econ.resume then Econ.resume(player) end
		end)
	end
	if ok and pending and not resume and not p.econPending then message="Recovered your earlier order first: "..message end
	return message
end
Econ.resume=function(player)
	local p=profiles[player]
	if not p or not p.econPending or p.ironman then return end
	local message=Econ.action(player,p.econPending.verb,"",true)
	if player.Parent then update:FireClient(player,snapshot(player,message)) end
end
-- Snapshot data (Ledger → Orders / Auctions). Mirrors list this journal's
-- open orders and listings as of its last write; views are the last read.
-- §33 price check: one item's 7-day history from its shared key (per-server
-- read cache shared by every player; uncached reads spend the market budget).
Econ.priceCheck=function(player,id)
	local PR=Data.Systems.Prices
	local key,kind=PR.keyFor(id) -- auction items: hist:auction:<cat>
	if not key then return nil,"That item is not traded on the Bazaar or the Auction House." end
	local ok,book
	if preview[player] then ok,book=true,deepCopy(previewEcon[key]) else ok,book=cachedBook(player,key,"price") end
	if not ok then return nil,book or "The ledger could not be read. Try again shortly." end
	local hist=type(book)=="table" and book.history or nil
	local list=if kind=="bazaar" then hist else (type(hist)=="table" and hist[id] or nil)
	return PR.summary(type(list)=="table" and list or {},os.time(),id)
end
Econ.view=function(player,p)
	local views=Econ.views[player] or {}
	return {bazaar=views.bazaar,auction=views.auction,
		orders=if type(p.econOrders)=="table" then deepCopy(p.econOrders) else {},
		listings=if type(p.econListings)=="table" then deepCopy(p.econListings) else {},
		pending=p.econPending~=nil,readyIn=math.max(0,math.ceil((exchangeReady[player] or 0)-os.clock())),serverTime=os.time()}
end
end
