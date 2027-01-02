--[[
	SHOVE OFF! - Economy (ModuleScript, server only)
	Location: ServerScriptService.KnockoutBR.Economy

	Coins and quests for real players. Bots never earn or keep coins.

	Coins:
	  * Earned from eliminations (ring-out credited to you), winning a round,
	    and grabbing Power Orbs. Amounts live in Config.Coins.
	  * The in-memory total is the truth. It is saved per player with
	    DataStoreService when the round ends (throttled), when the player
	    leaves, and when the server shuts down (game:BindToClose, with a short
	    wait so the writes can finish). Every DataStore call is wrapped in
	    pcall. If saving is not available (Studio with API access off), the
	    game works normally on DEFAULT_SAVE and coins last for the session
	    only. A failed save never touches the in-memory total.
	  * Saved shape: one table per player, { coins = <total> }. A missing
	    entry, a bad entry, or a failed load all fall back to DEFAULT_SAVE.
	    A plain number from an older build is still read as the coin total.

	Quests:
	  * Config.Quests.ActiveCount quests per player, picked from
	    Config.Quests.Pool when the player joins.
	  * Progress comes only from server events: "Eliminations", "RoundWins",
	    "OrbPickups".
	  * A finished quest pays its coin reward and is replaced by a new quest.
	  * Quest progress lives in memory for the session; it is not saved.

	RoundManager calls:
		Economy.init(remotes)
		Economy.addCoins(player, amount, reason)
		Economy.addProgress(player, kind, amount)
		Economy.resetRound()      -- at the start of every round (coinsRound = 0)
		Economy.saveAll()         -- at round end (throttled); call inside task.spawn
		Economy.buildState(player) -> { coinsTotal, coinsRound, quests }
]]

local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage:WaitForChild("KnockoutBR"):WaitForChild("Shared"):WaitForChild("Config"))

local C = Config.Coins
local D = Config.Daily or { StreakRewards = { 25, 50, 75, 100, 125, 150, 200 }, FirstWinBonus = 50 }
local Q = Config.Quests
local PREMIUM_PERKS = (Config.BattlePass and Config.BattlePass.PremiumPerks) or {}

local function utcDayNow()
	return math.floor(os.time() / 86400)
end

-- Premium earns +CoinMultiplier on these coin sources only (not on Battle Pass
-- coin claims or Robux coin packs). Uses the Premium flag already tracked in the
-- player's pass data, so no extra ownership check or web call is made.
local PERK_COIN_REASONS = { elimination = true, win = true, orb = true, quest = true }

local function hasPremiumData(data)
	return data ~= nil and ((data.pass and data.pass.premium == true) or data.giftedPremium == true)
end

local function applyCoinPerk(data, amount, reason)
	local mult = tonumber(PREMIUM_PERKS.CoinMultiplier) or 1
	if mult == 1 or not PERK_COIN_REASONS[reason] then
		return amount
	end
	if hasPremiumData(data) then
		local boosted = math.round(amount * mult)
		if reason == "orb" and boosted <= amount then
			-- 1 orb coin * 1.25 rounds back to 1. Pay a minimum +1 so the
			-- "+25% COINS" promise is true for orb pickups too (1 -> 2).
			boosted = amount + 1
		end
		return boosted
	end
	return amount
end

-- 2x Coins Server Boost: one flag for the whole server, so it cannot stack.
local coinBoostUntil = 0 -- os.clock() time
local coinBoostMultiplier = 1

local function applyCoinBoost(amount, reason)
	if PERK_COIN_REASONS[reason] and os.clock() < coinBoostUntil then
		return math.floor(amount * coinBoostMultiplier)
	end
	return amount
end

local Economy = {}

local store = nil -- DataStore, or nil if it could not be opened
local storeTried = false
local winsOrderedStore = nil
local kosOrderedStore = nil
local orderedTried = false
local gameFx = nil -- RemoteEvent, set by init
local dailyStateEvent = nil -- RemoteEvent, set by init
local playerData = {} -- [Player] = data (see newData)
local firstWinLock = {} -- [Player] = true while saving first-win bonus
local pendingSaves = {} -- [Player] = true while a debounced quest/reward save is waiting
local runningSaves = {} -- threads of leaver saves that are still running
local topWinsCache = {} -- { { userId = n, name = s, value = n }, ... }
local topKOsCache = {}
local nameCache = {} -- [userId] = display/user name
local lastLeaderboardRefresh = -math.huge
local LEADERBOARD_TOP_COUNT = 10
local LEADERBOARD_REFRESH_INTERVAL = 60

-- The default save record. It is used when the DataStore has no entry for a
-- player (new player), when a load fails, and when API access is off in
-- Studio. The game runs normally on this default: coins and pass XP start at 0.
-- Coins and the Battle Pass live in the SAME record so one save can never
-- overwrite the other. Old records with only { coins = n } still load fine:
-- the missing pass fields fall back to 0 / false / empty.
local DEFAULT_SAVE = {
	coins = 0,
	passXp = 0,
	passClaimed = {},
	passPremium = false,
	passEquipped = {},
	shopOwned = {},
	-- Robux purchase ids (Developer Product receipts) that were already paid
	-- out. Stored in the SAME record as coins so crediting coins and marking
	-- the receipt happen in one atomic save.
	receipts = {},
	-- Chaos Actions that are paid for but have not fired yet: { { id, action } }.
	heldActions = {},
	-- Bundle Ids whose one-time coin bonus was already paid (GamePass bundles).
	bundleGrants = {},
	-- Saved gift ownership (Roblox cannot grant a GamePass to another account).
	giftedPremium = false,
	giftedBundles = {},
	-- Gifts paid for while no eligible target was available: { { id, action } }.
	heldGifts = {},
	-- Lifetime match stats for the lobby leaderboard (server-authoritative).
	wins = 0,
	kos = 0,
	gamesPlayed = 0, -- completed matches (persisted for Launch Gift 5-game rule)
	-- Daily retention fields (UTC calendar days, server-authoritative).
	lastLoginDay = 0,
	streakDay = 0,
	lastFirstWinDay = 0,
	-- The streak day lost by missing a day, and the UTC day that was noticed (Streak Saver).
	brokenStreak = 0,
	brokenStreakOn = 0,
	-- Daily quests + repeatable grind quest progress (UTC calendar day).
	dailyQuests = nil,
}

local function isBadNumber(n, tooBig)
	return type(n) ~= "number" or n ~= n or n < 0 or n >= tooBig
end

-- A list of claimed reward keys (strings), cleaned.
local function cleanKeys(value)
	local list = {}
	if type(value) == "table" then
		for _, key in value do
			if type(key) == "string" and #key > 0 and #key <= 80 then
				table.insert(list, key)
			end
		end
	end
	return list
end

-- The list of held Chaos Actions, oldest first, cleaned.
local function cleanHeldActions(value)
	local list = {}
	if type(value) == "table" then
		for _, entry in value do
			if type(entry) == "table" and type(entry.id) == "string" and type(entry.action) == "string" and #entry.id > 0 and #entry.id <= 80 and #entry.action <= 40 then
				table.insert(list, { id = entry.id, action = entry.action })
			end
		end
	end
	return list
end

-- A { [rewardType] = rewardId } map (the equipped reward per type), cleaned.
local function cleanMap(value)
	local map = {}
	if type(value) == "table" then
		for kind, id in value do
			if type(kind) == "string" and type(id) == "string" and #kind <= 40 and #id <= 80 then
				map[kind] = id
			end
		end
	end
	return map
end

-- Flat list of claimed keys and a text signature of the equipped cosmetics,
-- used both for saving and to skip a save when nothing changed.
local function passSnapshot(pass)
	local claimed = {}
	for key in pass.claimed do
		table.insert(claimed, key)
	end
	table.sort(claimed)
	local kinds = {}
	for kind in pass.equipped do
		table.insert(kinds, kind)
	end
	table.sort(kinds)
	local equippedText = {}
	for _, kind in kinds do
		table.insert(equippedText, kind .. "=" .. tostring(pass.equipped[kind]))
	end
	return claimed, table.concat(equippedText, ";")
end

-- ============================================================================
-- Data helpers
-- ============================================================================

-- Turn whatever the DataStore returned (nil, a table, or a plain number from an
-- older build) into a clean save record. Anything missing or bad uses
-- DEFAULT_SAVE. Never changes the argument.
local function cleanDailyQuests(value)
	if type(value) ~= "table" then
		return nil
	end
	if isBadNumber(value.day, 1e7) or value.day == 0 then
		return nil
	end
	local slots = {}
	if type(value.slots) == "table" then
		for _, s in value.slots do
			if type(s) == "table" and type(s.id) == "string" and #s.id > 0 and #s.id <= 60 then
				local prog = if isBadNumber(s.progress, 1e6) then 0 else math.floor(s.progress)
				table.insert(slots, {
					id = s.id,
					progress = prog,
					claimed = s.claimed == true,
				})
			end
		end
	end
	local rProg = if isBadNumber(value.repeatProgress, 1e6) then 0 else math.floor(value.repeatProgress)
	local rClaims = if isBadNumber(value.repeatClaims, 1e6) then 0 else math.floor(value.repeatClaims)
	return {
		day = math.floor(value.day),
		slots = slots,
		repeatProgress = rProg,
		repeatClaims = rClaims,
	}
end

local function questSnapshotText(dq)
	if type(dq) ~= "table" then
		return "none"
	end
	local parts = { tostring(dq.day), tostring(dq.repeatProgress or 0), tostring(dq.repeatClaims or 0) }
	for _, s in dq.slots or {} do
		table.insert(parts, tostring(s.id) .. ":" .. tostring(s.progress or 0) .. ":" .. (if s.claimed then "1" else "0"))
	end
	return table.concat(parts, ";")
end

local function toSaveRecord(value)
	local coins = nil
	local record = {
		coins = DEFAULT_SAVE.coins,
		passXp = DEFAULT_SAVE.passXp,
		passClaimed = {},
		passPremium = false,
		passEquipped = {},
		shopOwned = {},
		receipts = {},
		heldActions = {},
		bundleGrants = {},
		giftedPremium = false,
		giftedBundles = {},
		heldGifts = {},
		wins = 0,
		kos = 0,
		gamesPlayed = 0,
		lastLoginDay = 0,
		streakDay = 0,
		lastFirstWinDay = 0,
		brokenStreak = 0,
		brokenStreakOn = 0,
		dailyQuests = nil,
	}
	if type(value) == "table" then
		coins = value.coins
		if not isBadNumber(value.passXp, 1e9) then
			record.passXp = math.floor(value.passXp)
		end
		record.passClaimed = cleanKeys(value.passClaimed)
		record.passPremium = value.passPremium == true
		record.passEquipped = cleanMap(value.passEquipped)
		record.shopOwned = cleanKeys(value.shopOwned)
		record.receipts = cleanKeys(value.receipts)
		record.heldActions = cleanHeldActions(value.heldActions)
		record.bundleGrants = cleanKeys(value.bundleGrants)
		record.giftedPremium = value.giftedPremium == true
		record.giftedBundles = cleanKeys(value.giftedBundles)
		record.heldGifts = cleanHeldActions(value.heldGifts)
		if not isBadNumber(value.wins, 1e9) then
			record.wins = math.floor(value.wins)
		end
		if not isBadNumber(value.kos, 1e9) then
			record.kos = math.floor(value.kos)
		end
		if not isBadNumber(value.gamesPlayed, 1e9) then
			record.gamesPlayed = math.floor(value.gamesPlayed)
		end
		if not isBadNumber(value.lastLoginDay, 1e7) then
			record.lastLoginDay = math.floor(value.lastLoginDay)
		end
		if not isBadNumber(value.streakDay, 100) then
			record.streakDay = math.floor(value.streakDay)
		end
		if not isBadNumber(value.lastFirstWinDay, 1e7) then
			record.lastFirstWinDay = math.floor(value.lastFirstWinDay)
		end
		if not isBadNumber(value.brokenStreak, 100) then
			record.brokenStreak = math.floor(value.brokenStreak)
		end
		if not isBadNumber(value.brokenStreakOn, 1e7) then
			record.brokenStreakOn = math.floor(value.brokenStreakOn)
		end
		record.dailyQuests = cleanDailyQuests(value.dailyQuests)
	elseif type(value) == "number" then
		coins = value
	end

	if not isBadNumber(coins, 1e12) then
		record.coins = math.floor(coins)
	end

	return record
end

local function getStore()
	if storeTried then
		return store
	end
	storeTried = true
	local ok, result = pcall(function()
		return DataStoreService:GetDataStore(C.DataStoreName)
	end)
	if ok and result then
		store = result
	end
	return store
end

local function getOrderedStores()
	if orderedTried then
		return winsOrderedStore, kosOrderedStore
	end
	orderedTried = true
	local okW, wStore = pcall(function()
		return DataStoreService:GetOrderedDataStore("KnockoutBR_TopWins_v1")
	end)
	if okW and wStore then
		winsOrderedStore = wStore
	end
	local okK, kStore = pcall(function()
		return DataStoreService:GetOrderedDataStore("KnockoutBR_TopKOs_v1")
	end)
	if okK and kStore then
		kosOrderedStore = kStore
	end
	return winsOrderedStore, kosOrderedStore
end

local function resolvePlayerName(userId)
	if nameCache[userId] then
		return nameCache[userId]
	end
	local online = Players:GetPlayerByUserId(userId)
	if online then
		nameCache[userId] = online.DisplayName
		return nameCache[userId]
	end
	if userId <= 0 then
		return "Player " .. tostring(userId)
	end
	local ok, result = pcall(function()
		return Players:GetNameFromUserIdAsync(userId)
	end)
	if ok and type(result) == "string" and #result > 0 then
		nameCache[userId] = result
		return result
	end
	return "Player " .. tostring(userId)
end

local function keyFor(player)
	return "u_" .. tostring(player.UserId)
end

local function questById(id)
	for _, quest in Q.Pool or {} do
		if quest.id == id then
			return quest
		end
	end
	return nil
end

local function copyQuest(quest, progress, claimed)
	return {
		id = quest.id,
		kind = quest.kind,
		label = quest.label,
		goal = math.max(1, math.floor(quest.goal or 1)),
		reward = math.max(0, math.floor(quest.reward or 0)),
		xp = math.max(0, math.floor(quest.xp or 40)),
		progress = math.max(0, math.floor(progress or 0)),
		claimed = claimed == true,
		repeatable = quest.repeatable == true,
	}
end

-- Deterministically pick ActiveCount distinct quests for (userId, utcDay),
-- preferring distinct kinds so one event rarely finishes all 3 at once.
-- Different players get different picks; rejoining before the first save
-- finishes still gives the same 3 quests for that day.
function Economy.pickDailySlots(userId, today)
	local pool = Q.Pool or {}
	local wanted = math.clamp(math.floor(Q.ActiveCount or 3), 1, math.max(1, #pool))
	local seed = math.floor(today or utcDayNow()) * 100003 + (math.abs(math.floor(userId or 0)) % 100000)
	local rng = Random.new(seed)

	-- Fisher-Yates shuffle copy
	local shuffled = {}
	for _, quest in pool do
		table.insert(shuffled, quest)
	end
	for i = #shuffled, 2, -1 do
		local j = rng:NextInteger(1, i)
		shuffled[i], shuffled[j] = shuffled[j], shuffled[i]
	end

	local slots = {}
	local usedIds = {}
	local usedKinds = {}
	for _, quest in shuffled do
		if #slots >= wanted then
			break
		end
		if not usedIds[quest.id] and not usedKinds[quest.kind] then
			usedIds[quest.id] = true
			usedKinds[quest.kind] = true
			table.insert(slots, { id = quest.id, progress = 0, claimed = false })
		end
	end
	if #slots < wanted then
		for _, quest in shuffled do
			if #slots >= wanted then
				break
			end
			if not usedIds[quest.id] then
				usedIds[quest.id] = true
				table.insert(slots, { id = quest.id, progress = 0, claimed = false })
			end
		end
	end
	return slots
end

local function allDailiesClaimed(dq)
	if not dq or not dq.slots or #dq.slots == 0 then
		return false
	end
	for _, slot in dq.slots do
		if not slot.claimed then
			return false
		end
	end
	return true
end

local function ensureDailyQuests(player, data, today)
	today = math.floor(today or utcDayNow())
	local dq = data.dailyQuests
	local wanted = math.clamp(math.floor(Q.ActiveCount or 3), 1, math.max(1, #(Q.Pool or {})))
	local valid = type(dq) == "table" and dq.day == today and type(dq.slots) == "table" and #dq.slots == wanted
	if valid then
		for _, slot in dq.slots do
			if not questById(slot.id) then
				valid = false
				break
			end
		end
	end
	if not valid then
		local uid = if player then player.UserId else 0
		data.dailyQuests = {
			day = today,
			slots = Economy.pickDailySlots(uid, today),
			repeatProgress = 0,
			repeatClaims = 0,
		}
		return true
	end
	return false
end

local function fillQuests(data)
	data.quests = {}
end

local function newData()
	local data = {
		coinsTotal = 0, -- every coin this player has (session + loaded from DataStore)
		coinsRound = 0, -- coins earned in the current round
		quests = {}, -- active quests with progress
		-- loaded is true ONLY after a GetAsync call actually succeeded. A new
		-- player (GetAsync succeeded, no key yet) counts as loaded.
		loaded = false,
		loadFailed = false, -- true when all load attempts failed: never save this record
		lastSavedAt = -math.huge,
		lastSavedSig = "",
		-- Battle Pass part of the save (see BattlePass.luau).
		pass = {
			xp = 0, -- total pass XP
			premium = false, -- Premium track unlocked
			claimed = {}, -- [reward key] = true
			equipped = {}, -- [reward Type] = reward Id (newest claim wins)
		},
		-- Shop owned cosmetic IDs (see ShopService.luau).
		shopOwned = {}, -- [itemId] = true
		receipts = {}, -- [purchaseId] = true (paid Developer Product receipts)
		heldActions = {}, -- list of { id, action }: paid Chaos Actions waiting to fire
		heldGifts = {}, -- list of { id, action }: paid Gifts waiting to be sent
		committing = {}, -- [purchaseId] = true while that receipt is being saved
		bundleGrants = {}, -- [bundleId] = true (bundle coin bonus already paid)
		giftedPremium = false, -- true if Premium Pass was received as a gift
		giftedBundles = {}, -- [bundleId] = true (bundles received as a gift)
		wins = 0, -- lifetime round wins (server-authoritative)
		kos = 0, -- lifetime ring-out credits (server-authoritative)
		gamesPlayed = 0, -- lifetime completed matches (Launch Gift promo)
		lastLoginDay = 0, -- UTC day number of last claimed daily login streak
		streakDay = 0, -- 1..7 current streak day
		lastFirstWinDay = 0, -- UTC day number of last claimed daily first-win bonus
		brokenStreak = 0, -- streak day lost by missing a day (0 = nothing to save)
		brokenStreakOn = 0, -- UTC day number of the join that lost it
		loginBusy = false, -- true while the daily login is being saved
		dailyQuests = nil, -- UTC daily 3-quest slots + repeatable quest progress
		lastSavedStatsSig = "",
	}
	fillQuests(data)
	return data
end

-- ============================================================================
-- DataStore load and save (every call wrapped in pcall, quiet on failure)
-- ============================================================================

local LOAD_ATTEMPTS = 3
local LOAD_BACKOFF = { 1, 2 } -- seconds to wait after attempt 1 and attempt 2

-- Load one player's record. GetAsync runs inside pcall up to LOAD_ATTEMPTS times
-- with a short backoff. data.loaded becomes true ONLY when a GetAsync call
-- succeeded (a missing key is a success: that is a brand new player).
-- When every attempt fails, data.loadFailed stays true and data.loaded false,
-- so this player's record is never written over.
local function loadCoins(player, data)
	local dataStore = getStore()
	if not dataStore then
		data.loadFailed = true
		return
	end

	local ok = false
	local value = nil
	for attempt = 1, LOAD_ATTEMPTS do
		if not player.Parent then
			return
		end
		ok, value = pcall(function()
			return dataStore:GetAsync(keyFor(player))
		end)
		if ok then
			break
		end
		if attempt < LOAD_ATTEMPTS then
			task.wait(LOAD_BACKOFF[attempt] or 2)
		end
	end

	if not ok then
		data.loadFailed = true
		return
	end

	-- Add the saved values to whatever was already earned in this session.
	-- No entry yet (new player): use DEFAULT_SAVE (zeros) and mark loaded.
	local record = toSaveRecord(value)
	data.coinsTotal += record.coins
	data.pass.xp += record.passXp
	if record.passPremium or record.giftedPremium then
		data.pass.premium = true
	end
	if record.giftedPremium then
		data.giftedPremium = true
	end
	for _, key in record.passClaimed do
		data.pass.claimed[key] = true
	end
	for kind, id in record.passEquipped do
		if data.pass.equipped[kind] == nil then
			data.pass.equipped[kind] = id
		end
	end
	for _, id in record.shopOwned do
		data.shopOwned[id] = true
	end
	for _, id in record.receipts do
		data.receipts[id] = true
	end
	for _, entry in record.heldActions do
		table.insert(data.heldActions, entry)
	end
	for _, id in record.bundleGrants do
		data.bundleGrants[id] = true
	end
	for _, id in record.giftedBundles do
		data.giftedBundles[id] = true
	end
	for _, entry in record.heldGifts do
		table.insert(data.heldGifts, entry)
	end
	data.wins += record.wins
	data.kos += record.kos
	data.gamesPlayed += record.gamesPlayed
	data.lastLoginDay = math.max(data.lastLoginDay, record.lastLoginDay)
	data.streakDay = record.streakDay
	data.lastFirstWinDay = math.max(data.lastFirstWinDay, record.lastFirstWinDay)
	data.brokenStreak = record.brokenStreak
	data.brokenStreakOn = record.brokenStreakOn
	data.dailyQuests = record.dailyQuests
	ensureDailyQuests(player, data, utcDayNow())
	data.loaded = true
	if player.Parent then
		player:SetAttribute("LaunchGiftGames", math.floor(data.gamesPlayed))
		if hasPremiumData(data) then
			player:SetAttribute("HasPremiumPass", true)
		end
	end
end

-- Save one player's total. Throttled unless force is true. Yields, so call
-- inside task.spawn when not already in a yielded thread.
-- Returns true when the record is safely written (or was already up to date).
-- Yields, so call inside task.spawn when not already in a yielded thread.
local function saveNow(player, data, force)
	if not data or not data.loaded or data.loadFailed then
		return false -- never write a record that was not loaded
	end
	local dataStore = getStore()
	if not dataStore then
		return false
	end

	local now = os.clock()
	if not force and (now - data.lastSavedAt) < (C.SaveMinInterval or 6) then
		return true -- throttled on purpose, nothing failed
	end

	local value = math.floor(data.coinsTotal)
	local claimed, equippedText = passSnapshot(data.pass)
	local owned = {}
	for id in data.shopOwned do
		table.insert(owned, id)
	end
	table.sort(owned)
	local receipts = {}
	for id in data.receipts do
		table.insert(receipts, id)
	end
	table.sort(receipts)
	local bundleGrants = {}
	for id in data.bundleGrants do
		table.insert(bundleGrants, id)
	end
	table.sort(bundleGrants)
	local giftedBundles = {}
	for id in data.giftedBundles do
		table.insert(giftedBundles, id)
	end
	table.sort(giftedBundles)
	local heldActions = cleanHeldActions(data.heldActions)
	local heldIds = {}
	for _, entry in heldActions do
		table.insert(heldIds, entry.id)
	end
	local heldGifts = cleanHeldActions(data.heldGifts)
	local heldGiftIds = {}
	for _, entry in heldGifts do
		table.insert(heldGiftIds, entry.id)
	end
	local signature = table.concat({
		tostring(value),
		tostring(data.pass.xp),
		tostring(data.pass.premium),
		table.concat(claimed, ","),
		equippedText,
		table.concat(owned, ","),
		table.concat(receipts, ","),
		table.concat(heldIds, ","),
		table.concat(heldGiftIds, ","),
		table.concat(bundleGrants, ","),
		tostring(data.giftedPremium),
		table.concat(giftedBundles, ","),
		tostring(data.wins),
		tostring(data.kos),
		tostring(data.gamesPlayed),
		tostring(data.lastLoginDay),
		tostring(data.streakDay),
		tostring(data.lastFirstWinDay),
		tostring(data.brokenStreak) .. "@" .. tostring(data.brokenStreakOn),
		questSnapshotText(data.dailyQuests),
	}, "|")
	if signature == data.lastSavedSig then
		return true -- nothing new to write
	end

	-- Coins, pass fields, shop ownership, paid receipts, stats and daily retention
	-- all go out together in one atomic record.
	local record = {
		coins = value,
		passXp = data.pass.xp,
		passClaimed = claimed,
		passPremium = data.pass.premium,
		passEquipped = cleanMap(data.pass.equipped),
		shopOwned = owned,
		receipts = receipts,
		heldActions = heldActions,
		heldGifts = heldGifts,
		bundleGrants = bundleGrants,
		giftedPremium = data.giftedPremium == true,
		giftedBundles = giftedBundles,
		wins = math.floor(data.wins),
		kos = math.floor(data.kos),
		gamesPlayed = math.floor(data.gamesPlayed),
		lastLoginDay = math.floor(data.lastLoginDay),
		streakDay = math.floor(data.streakDay),
		lastFirstWinDay = math.floor(data.lastFirstWinDay),
		brokenStreak = math.floor(data.brokenStreak),
		brokenStreakOn = math.floor(data.brokenStreakOn),
		dailyQuests = cleanDailyQuests(data.dailyQuests),
	}
	-- SetAsync is inside pcall. Only stamp lastSavedAt/lastSavedSig after success,
	-- so a failed save retries promptly on the next cycle.
	local ok = pcall(function()
		dataStore:SetAsync(keyFor(player), record)
	end)
	if ok then
		data.lastSavedAt = now
		data.lastSavedSig = signature
		-- Mirror lifetime wins/KOs to OrderedDataStores for the global lobby board.
		-- Never blocks or fails the main save record; only mark mirrored if every
		-- required write succeeded so transient blips retry on the next save.
		local statsSig = tostring(record.wins) .. ":" .. tostring(record.kos)
		if statsSig ~= data.lastSavedStatsSig and player.UserId > 0 then
			local wStore, kStore = getOrderedStores()
			local uidKey = tostring(player.UserId)
			local allStatsOk = true
			if record.wins > 0 then
				if wStore then
					local wOk = pcall(function()
						wStore:SetAsync(uidKey, record.wins)
					end)
					if not wOk then
						allStatsOk = false
					end
				else
					allStatsOk = false
				end
			end
			if record.kos > 0 then
				if kStore then
					local kOk = pcall(function()
						kStore:SetAsync(uidKey, record.kos)
					end)
					if not kOk then
						allStatsOk = false
					end
				else
					allStatsOk = false
				end
			end
			if allStatsOk then
				data.lastSavedStatsSig = statsSig
			end
		end
		return true
	end
	-- On failure: keep the in-memory values and try again on the next save.
	return false
end

-- Debounced save: coalesces several rapid quest/reward updates for the same
-- player into one clean DataStore write. Leave/shutdown saves always flush
-- immediately via saveNow(player, data, true).
local function scheduleSave(player, data, delaySec)
	if not player or not data or not data.loaded or data.loadFailed then
		return
	end
	if pendingSaves[player] then
		return
	end
	pendingSaves[player] = true
	task.delay(delaySec or 1.5, function()
		pendingSaves[player] = nil
		if playerData[player] ~= data or not player.Parent then
			return
		end
		saveNow(player, data, true)
	end)
end

local LOAD_FAIL_MESSAGE = "Could not load your data, please rejoin."

-- Pure helper: compute the next streak day and reward given the player's saved
-- lastLoginDay/streakDay and today's UTC day number.
function Economy.computeNextStreak(lastLoginDay, streakDay, today)
	local rewards = D.StreakRewards or { 25, 50, 75, 100, 125, 150, 200 }
	local maxDays = #rewards
	lastLoginDay = math.floor(tonumber(lastLoginDay) or 0)
	streakDay = math.floor(tonumber(streakDay) or 0)
	today = math.floor(tonumber(today) or utcDayNow())

	if lastLoginDay >= today then
		local clamped = math.clamp(streakDay, 1, maxDays)
		return clamped, rewards[clamped] or 0, false -- already claimed today
	end

	local nextDay = 1
	if lastLoginDay == today - 1 and streakDay >= 1 and streakDay < maxDays then
		nextDay = streakDay + 1
	end
	return nextDay, math.floor(rewards[nextDay] or 25), true
end

local function buildDailyPayload(data, justClaimed, rewardAmount)
	local rewards = D.StreakRewards or { 25, 50, 75, 100, 125, 150, 200 }
	local today = utcDayNow()
	local day = math.clamp(math.floor(data.streakDay or 0), 1, #rewards)
	return {
		kind = "Streak",
		day = day,
		reward = rewardAmount or math.floor(rewards[day] or 0),
		claimedToday = data.lastLoginDay >= today,
		justClaimed = justClaimed == true,
		rewards = rewards,
		firstWinClaimed = data.lastFirstWinDay >= today,
		firstWinBonus = math.floor(D.FirstWinBonus or 50),
	}
end

local function processDailyLogin(player, data)
	if not data or not data.loaded or data.loadFailed or not player.Parent then
		return
	end
	local today = utcDayNow()
	local nextDay, reward, shouldPay = Economy.computeNextStreak(data.lastLoginDay, data.streakDay, today)
	if not shouldPay then
		if dailyStateEvent then
			dailyStateEvent:FireClient(player, buildDailyPayload(data, false, reward))
		end
		return
	end

	local prevLast = data.lastLoginDay
	local prevStreak = data.streakDay
	local prevBroken, prevBrokenOn = data.brokenStreak, data.brokenStreakOn
	-- A missed day sends the streak back to day 1. Remember what was lost, so the
	-- Streak Saver can bring it back today. A finished week is not a broken streak.
	local maxDays = #(D.StreakRewards or { 25, 50, 75, 100, 125, 150, 200 })
	local missedDay = prevLast > 0 and prevLast < today - 1
	data.brokenStreak = if missedDay and prevStreak >= 1 and prevStreak < maxDays then prevStreak else 0
	data.brokenStreakOn = if data.brokenStreak > 0 then today else 0
	data.lastLoginDay = today
	data.streakDay = nextDay
	data.coinsTotal += reward -- login bonus, not counted in "coins this round"

	data.loginBusy = true
	local ok = saveNow(player, data, true)
	data.loginBusy = false
	if ok then
		if gameFx and player.Parent then
			gameFx:FireClient(player, {
				kind = "Coins",
				amount = reward,
				total = data.coinsTotal,
				round = data.coinsRound,
				reason = "streak",
			})
		end
		if dailyStateEvent and player.Parent then
			dailyStateEvent:FireClient(player, buildDailyPayload(data, true, reward))
		end
	else
		-- Save failed: roll back atomically so a later retry never double-pays or drops coins.
		data.lastLoginDay = prevLast
		data.streakDay = prevStreak
		data.brokenStreak, data.brokenStreakOn = prevBroken, prevBrokenOn
		data.coinsTotal -= reward
	end
end

-- Daily First Win Bonus: pays Config.Daily.FirstWinBonus ONCE per UTC day when
-- a real player wins a round. Saved atomically with coins so a rejoin or fast
-- round restart can never pay twice. Returns the bonus paid (0 if already claimed).
function Economy.tryClaimFirstWinBonus(player)
	if not player or firstWinLock[player] then
		return 0
	end
	local data = playerData[player]
	if not data or not data.loaded or data.loadFailed then
		return 0
	end
	local today = utcDayNow()
	if data.lastFirstWinDay >= today then
		return 0
	end
	local bonus = math.floor(D.FirstWinBonus or 50)
	if bonus <= 0 then
		return 0
	end

	firstWinLock[player] = true
	local prevDay = data.lastFirstWinDay
	data.lastFirstWinDay = today
	data.coinsTotal += bonus

	local ok = saveNow(player, data, true)
	firstWinLock[player] = nil
	if ok then
		if gameFx and player.Parent then
			gameFx:FireClient(player, {
				kind = "Coins",
				amount = bonus,
				total = data.coinsTotal,
				round = data.coinsRound,
				reason = "firstWin",
			})
		end
		if dailyStateEvent and player.Parent then
			dailyStateEvent:FireClient(player, {
				kind = "FirstWinBonus",
				amount = bonus,
				total = data.coinsTotal,
				firstWinClaimed = true,
			})
		end
		return bonus
	end

	-- Save failed: roll back so the player can retry on their next win.
	data.lastFirstWinDay = prevDay
	data.coinsTotal -= bonus
	return 0
end

local function onPlayerAdded(player)
	if playerData[player] then
		return
	end
	local data = newData()
	playerData[player] = data

	task.spawn(function()
		local ok, err = pcall(loadCoins, player, data)
		if not ok then
			data.loaded = false
			data.loadFailed = true
			warn("[SHOVE OFF!] Coin load failed for " .. player.Name .. ": " .. tostring(err))
		end
		if data.loadFailed then
			-- Tell the player plainly, then kick. The record stays untouched.
			if player.Parent then
				task.wait(0.5)
				if player.Parent then
					pcall(function()
						player:Kick(LOAD_FAIL_MESSAGE)
					end)
				end
			end
		elseif data.loaded then
			pcall(processDailyLogin, player, data)
			if Economy.onLoginReady and player.Parent then
				Economy.onLoginReady(player) -- BoostService: purchases that waited for this
			end
		end
	end)
end

local function onPlayerRemoving(player)
	local data = playerData[player]
	playerData[player] = nil
	firstWinLock[player] = nil
	pendingSaves[player] = nil
	if not data then
		return
	end
	if data.loadFailed then
		return -- the record never loaded: leave the saved data alone
	end

	-- Final save, never throttled. If the load is still running, wait a short
	-- time for it first; saveNow refuses to write if data.loaded is still false.
	local thread = task.spawn(function()
		local deadline = os.clock() + 5
		while not data.loaded and not data.loadFailed and os.clock() < deadline do
			task.wait(0.05)
		end
		if data.loaded and not data.loadFailed then
			saveNow(player, data, true)
		end
	end)
	table.insert(runningSaves, thread)
end

-- Server shutdown (game:BindToClose). Save every player who is still online,
-- then wait a short time so the writes can finish before the server stops.
local function onGameClose()
	local deadline = os.clock() + 12 -- total wait, well inside Roblox's 30 s limit

	for player, data in playerData do
		if os.clock() >= deadline then
			break
		end
		if data.loadFailed then
			continue -- never write a record that could not be loaded
		end
		-- Not throttled: a shutdown save always writes the latest total.
		pcall(function()
			local loadDeadline = os.clock() + 5
			while not data.loaded and os.clock() < loadDeadline do
				task.wait(0.05)
			end
			saveNow(player, data, true)
		end)
	end

	-- Also wait for leaver saves that were still running when the server closed.
	for i = #runningSaves, 1, -1 do
		local thread = runningSaves[i]
		if coroutine.status(thread) == "dead" then
			table.remove(runningSaves, i)
		end
	end
	for _, thread in runningSaves do
		while coroutine.status(thread) ~= "dead" and os.clock() < deadline do
			task.wait(0.05)
		end
	end
	table.clear(runningSaves)
end

-- ============================================================================
-- Public functions
-- ============================================================================

function Economy.init(remotes)
	gameFx = remotes and remotes.GameFx or nil
	dailyStateEvent = remotes and remotes.DailyState or nil

	for _, player in Players:GetPlayers() do
		onPlayerAdded(player)
	end
	Players.PlayerAdded:Connect(onPlayerAdded)
	Players.PlayerRemoving:Connect(onPlayerRemoving)

	-- Save every online player's coins when the server shuts down. Wrapped in
	-- pcall like the rest, so a failure can never block the shutdown.
	game:BindToClose(function()
		local ok, err = pcall(onGameClose)
		if not ok then
			warn("[SHOVE OFF!] Shutdown coin save skipped: " .. tostring(err))
		end
	end)
end

-- Returns the coins really paid (after the Premium perk and the 2x boost).
local function addCoinsTo(player, data, amount, reason)
	amount = math.floor(amount or 0)
	if amount <= 0 or not data.loaded or data.loadFailed then
		return 0 -- a player whose data is not safely loaded earns nothing
	end
	amount = applyCoinBoost(applyCoinPerk(data, amount, reason), reason)
	data.coinsTotal += amount
	data.coinsRound += amount

	if gameFx then
		gameFx:FireClient(player, {
			kind = "Coins",
			amount = amount,
			total = data.coinsTotal,
			round = data.coinsRound,
			reason = reason,
		})
	end
	return amount
end

-- Pay the one-time coin bonus of a GamePass bundle. The bundle Id flag and the
-- coins are written in ONE save, so a rejoin or a second purchase event never
-- pays twice. Returns true only when the coins are durably saved (or were
-- already granted before). Yields, so call it inside a pcall.
function Economy.grantBundleBonus(player, bundleId, coins)
	if not player or type(bundleId) ~= "string" or #bundleId == 0 or #bundleId > 80 then
		return false
	end
	local data = playerData[player]
	if not data then
		return false
	end
	local deadline = os.clock() + 5
	while not data.loaded and not data.loadFailed and os.clock() < deadline do
		task.wait(0.05)
	end
	if not data.loaded or data.loadFailed then
		return false
	end
	if data.bundleGrants[bundleId] then
		return true -- bonus already paid and saved
	end
	coins = math.floor(tonumber(coins) or 0)
	if coins <= 0 then
		return false
	end
	if not getStore() then
		return false -- no DataStore: never grant coins we cannot record
	end

	data.bundleGrants[bundleId] = true
	data.coinsTotal += coins -- not counted in "coins this round"
	local ok = saveNow(player, data, true)
	if ok then
		if gameFx then
			gameFx:FireClient(player, {
				kind = "Coins",
				amount = coins,
				total = data.coinsTotal,
				round = data.coinsRound,
				reason = "bundle",
			})
		end
		return true
	end

	-- Save failed: undo, so a later retry pays out once and only once.
	data.bundleGrants[bundleId] = nil
	data.coinsTotal -= coins
	return false
end

-- Add coins to a real player. Ignored for bots, players who left, and bad amounts.
function Economy.addCoins(player, amount, reason)
	if not player then
		return
	end
	local data = playerData[player]
	if not data then
		return
	end
	addCoinsTo(player, data, amount, reason)
end

-- Add quest progress for one server-validated event kind.
-- Daily quests advance first; once all 3 daily quests for the current UTC day
-- are claimed, the repeatable quest unlocks and can be earned repeatedly.
function Economy.addProgress(player, kind, amount)
	if not player or not kind then
		return
	end
	local data = playerData[player]
	if not data or not data.loaded or data.loadFailed then
		return
	end

	amount = math.floor(amount or 1)
	if amount <= 0 then
		return
	end

	ensureDailyQuests(player, data, utcDayNow())
	local dq = data.dailyQuests
	if not dq then
		return
	end

	local completedAny = false
	local allWereDone = allDailiesClaimed(dq)

	-- 1) Advance matching unclaimed daily quest slots.
	if not allWereDone then
		for _, slot in dq.slots do
			if not slot.claimed then
				local def = questById(slot.id)
				if def and def.kind == kind then
					local goal = math.max(1, math.floor(def.goal or 1))
					slot.progress = math.min(goal, math.floor(slot.progress or 0) + amount)
					if slot.progress >= goal then
						slot.claimed = true
						completedAny = true
						local questObj = copyQuest(def, goal, true)
						local paid = addCoinsTo(player, data, questObj.reward, "quest")
						if gameFx then
							gameFx:FireClient(player, {
								kind = "QuestComplete",
								questId = questObj.id,
								label = questObj.label,
								goal = questObj.goal,
								reward = paid,
								xp = questObj.xp,
								repeatable = false,
								total = data.coinsTotal,
							})
						end
						if Economy.onQuestComplete then
							Economy.onQuestComplete(player, questObj)
						end
					end
				end
			end
		end
	else
		-- 2) All 3 dailies are already claimed today: advance the repeatable quest.
		local rep = Q.Repeatable
		if rep and rep.kind == kind then
			local goal = math.max(1, math.floor(rep.goal or 1))
			dq.repeatProgress = math.min(goal, math.floor(dq.repeatProgress or 0) + amount)
			if dq.repeatProgress >= goal then
				-- Reset to 0 (no overflow burst farming) and immediately keep available.
				dq.repeatProgress = 0
				dq.repeatClaims = math.floor(dq.repeatClaims or 0) + 1
				completedAny = true
				local questObj = copyQuest(rep, goal, true)
				local paid = addCoinsTo(player, data, questObj.reward, "quest")
				if gameFx then
					gameFx:FireClient(player, {
						kind = "QuestComplete",
						questId = questObj.id,
						label = questObj.label,
						goal = questObj.goal,
						reward = paid,
						xp = questObj.xp,
						repeatable = true,
						total = data.coinsTotal,
					})
				end
				if Economy.onQuestComplete then
					Economy.onQuestComplete(player, questObj)
				end
			end
		end
	end

	-- Coalesce rapid quest completions into one clean DataStore write.
	if completedAny then
		scheduleSave(player, data, 1.5)
	end
end

-- Start of a new round: clear the "earned this round" counter.
-- Quest progress carries over from round to round.
function Economy.resetRound()
	for _, data in playerData do
		data.coinsRound = 0
	end
end

-- Round end: save every player. Throttled inside saveNow, so a player who was
-- saved less than SaveMinInterval seconds ago is skipped. Yields.
function Economy.saveAll()
	for player, data in playerData do
		if not data.loadFailed then
			saveNow(player, data, false)
		end
	end
end

-- Read a player's current coin total (0 if not loaded).
function Economy.getCoins(player)
	local data = playerData[player]
	if not data then
		return 0
	end
	return math.floor(data.coinsTotal)
end

-- Server-authoritative lifetime win counter (for the lobby leaderboard).
function Economy.recordWin(player)
	if not player then
		return
	end
	local data = playerData[player]
	if not data or not data.loaded or data.loadFailed then
		return
	end
	data.wins += 1
end

-- Server-authoritative lifetime KO counter (for the lobby leaderboard).
function Economy.recordKO(player)
	if not player then
		return
	end
	local data = playerData[player]
	if not data or not data.loaded or data.loadFailed then
		return
	end
	data.kos += 1
end

-- Server-authoritative completed-match counter (persisted in player save).
-- Returns the new total completed games (0 if not safely loaded).
function Economy.recordGamePlayed(player)
	if not player then
		return 0
	end
	local data = playerData[player]
	if not data or not data.loaded or data.loadFailed then
		return 0
	end
	data.gamesPlayed += 1
	local total = math.floor(data.gamesPlayed)
	if player.Parent then
		player:SetAttribute("LaunchGiftGames", total)
	end
	return total
end

function Economy.getGamesPlayed(player)
	local data = player and playerData[player]
	if not data or not data.loaded or data.loadFailed then
		return 0
	end
	return math.floor(data.gamesPlayed)
end

-- Read a player's lifetime stats { wins, kos }.
function Economy.getStats(player)
	local data = playerData[player]
	if not data then
		return { wins = 0, kos = 0 }
	end
	return { wins = math.floor(data.wins), kos = math.floor(data.kos) }
end

local function fetchTopList(orderedStore)
	if not orderedStore then
		return nil
	end
	local ok, pages = pcall(function()
		return orderedStore:GetSortedAsync(false, LEADERBOARD_TOP_COUNT)
	end)
	if not ok or not pages then
		return nil
	end
	local okPage, page = pcall(function()
		return pages:GetCurrentPage()
	end)
	if not okPage or type(page) ~= "table" then
		return nil
	end
	local list = {}
	for _, entry in page do
		local uid = tonumber(entry.key)
		local val = math.floor(tonumber(entry.value) or 0)
		if uid and val > 0 then
			table.insert(list, {
				userId = uid,
				name = resolvePlayerName(uid),
				value = val,
			})
		end
	end
	return list
end

-- Refresh global Top Wins / Top KOs from OrderedDataStores (throttled). Yields.
function Economy.refreshLeaderboards(force)
	local now = os.clock()
	if not force and (now - lastLeaderboardRefresh) < LEADERBOARD_REFRESH_INTERVAL then
		return
	end
	lastLeaderboardRefresh = now
	local wStore, kStore = getOrderedStores()
	local fetchedWins = fetchTopList(wStore)
	if fetchedWins then
		topWinsCache = fetchedWins
	end
	local fetchedKOs = fetchTopList(kStore)
	if fetchedKOs then
		topKOsCache = fetchedKOs
	end
end

local function mergeLiveTop(cacheList, field)
	local byUser = {}
	for _, row in cacheList do
		byUser[row.userId] = {
			userId = row.userId,
			name = row.name,
			value = row.value,
		}
	end
	for player, data in playerData do
		if player.Parent and not data.loadFailed then
			local val = math.floor(data[field] or 0)
			if val > 0 then
				local uid = player.UserId
				nameCache[uid] = player.DisplayName
				local existing = byUser[uid]
				if not existing or val > existing.value then
					byUser[uid] = {
						userId = uid,
						name = player.DisplayName,
						value = val,
					}
				end
			end
		end
	end
	local merged = {}
	for _, row in byUser do
		table.insert(merged, row)
	end
	table.sort(merged, function(a, b)
		if a.value ~= b.value then
			return a.value > b.value
		end
		return a.userId < b.userId
	end)
	while #merged > LEADERBOARD_TOP_COUNT do
		table.remove(merged)
	end
	return merged
end

-- Snapshot of Top Wins and Top KOs (global cache merged with live players).
function Economy.getLeaderboards()
	return {
		wins = mergeLiveTop(topWinsCache, "wins"),
		kos = mergeLiveTop(topKOsCache, "kos"),
	}
end

-- Deduct coins on the server if the player can afford it. Returns true on success.
function Economy.spendCoins(player, amount)
	if not player then
		return false
	end
	local data = playerData[player]
	if not data or not data.loaded or data.loadFailed then
		return false -- cannot spend before the saved record loaded, or after a failed load
	end
	amount = math.floor(tonumber(amount) or 0)
	if amount < 0 or data.coinsTotal < amount then
		return false
	end
	data.coinsTotal -= amount
	return true
end

-- Map of [itemId] = true for cosmetics bought in the shop.
function Economy.getShopOwned(player)
	local data = playerData[player]
	if not data or not data.loaded or data.loadFailed then
		return nil
	end
	return data.shopOwned
end

-- The Battle Pass part of one player's data: { xp, premium, claimed, equipped }.
-- Server modules only. Returns nil for bots and for a player whose data is not safely loaded.
function Economy.getPass(player)
	local data = playerData[player]
	if not data or not data.loaded or data.loadFailed then
		return nil
	end
	return data.pass
end

-- Save one player now (coins + pass together). force = true skips the throttle.
-- Yields, so call it inside task.spawn. Safe to wrap in pcall.
-- Returns true when the record is written (or already up to date).
function Economy.savePlayer(player, force)
	local data = playerData[player]
	if not data then
		return false
	end
	return saveNow(player, data, force == true)
end

-- Pay out a Robux Developer Product receipt exactly once. The purchase id and
-- the coin credit are written in ONE save: if the save fails nothing changes
-- and the caller returns NotProcessedYet, so Roblox retries the receipt later.
-- Returns true only when the coins are durably saved (or were saved before).
-- Yields, so call it inside a pcall from ProcessReceipt.
function Economy.grantPurchase(player, purchaseId, coins)
	if not player or type(purchaseId) ~= "string" or #purchaseId == 0 or #purchaseId > 80 then
		return false
	end
	local data = playerData[player]
	if not data then
		return false
	end
	local deadline = os.clock() + 5
	while not data.loaded and not data.loadFailed and os.clock() < deadline do
		task.wait(0.05)
	end
	if not data.loaded or data.loadFailed then
		return false
	end
	if data.receipts[purchaseId] then
		return true -- already paid out and saved
	end
	coins = math.floor(tonumber(coins) or 0)
	if coins <= 0 then
		return false
	end
	if not getStore() then
		return false -- no DataStore: never grant coins we cannot record
	end

	data.receipts[purchaseId] = true
	data.coinsTotal += coins -- not counted in "coins this round"
	local ok = saveNow(player, data, true)
	if ok then
		if gameFx then
			gameFx:FireClient(player, {
				kind = "Coins",
				amount = coins,
				total = data.coinsTotal,
				round = data.coinsRound,
				reason = "robux",
			})
		end
		return true
	end

	-- Save failed: undo, so a later retry pays out once and only once.
	data.receipts[purchaseId] = nil
	data.coinsTotal -= coins
	return false
end

-- ============================================================================
-- Chaos Actions (see ActionService.luau)
-- ============================================================================

-- Every record of this session, also of players who just left, so an action
-- that was about to fire when its buyer left still goes back into their save.
local sessionData = setmetatable({}, { __mode = "k" })

-- Record a paid action receipt in the save. hold = true also stores the action
-- as "paid, not fired yet" in the SAME write.
-- Returns "new" (saved now), "done" (this receipt was handled before, or the
-- buyer left and the action is held for their next visit) or false (not saved:
-- nothing changed, Roblox retries the receipt later). Yields.
function Economy.commitAction(player, purchaseId, actionId, hold)
	if not player or type(purchaseId) ~= "string" or #purchaseId == 0 or #purchaseId > 80 then
		return false
	end
	local data = playerData[player]
	if not data then
		return false
	end
	local deadline = os.clock() + 5
	while not data.loaded and not data.loadFailed and os.clock() < deadline do
		task.wait(0.05)
	end
	if not data.loaded or data.loadFailed or not getStore() then
		return false
	end
	if data.committing[purchaseId] then
		return false -- the first call is still saving it
	end
	if data.receipts[purchaseId] then
		return "done"
	end

	sessionData[player] = data
	data.committing[purchaseId] = true
	data.receipts[purchaseId] = true
	local entry = { id = purchaseId, action = actionId }
	if hold then
		table.insert(data.heldActions, entry)
	end
	local ok = saveNow(player, data, true)
	data.committing[purchaseId] = nil
	if not ok then
		data.receipts[purchaseId] = nil
		local index = table.find(data.heldActions, entry)
		if index then
			table.remove(data.heldActions, index)
		end
		return false
	end
	if playerData[player] ~= data and not hold then
		Economy.holdAction(player, purchaseId, actionId)
		return "done"
	end
	return "new"
end

-- Put a paid action (back) into the save, to fire later. Returns true when saved.
function Economy.holdAction(player, purchaseId, actionId)
	local data = playerData[player] or sessionData[player]
	if not data then
		return false
	end
	for _, entry in data.heldActions do
		if entry.id == purchaseId then
			return true
		end
	end
	table.insert(data.heldActions, { id = purchaseId, action = actionId })
	return saveNow(player, data, true)
end

-- Take one held action out of the save, right before it fires. Returns true
-- only when the removal is saved, so it can never fire a second time. Yields.
function Economy.takeHeldAction(player, purchaseId)
	local data = playerData[player]
	if not data or not data.loaded then
		return false
	end
	sessionData[player] = data
	for index, entry in data.heldActions do
		if entry.id == purchaseId then
			table.remove(data.heldActions, index)
			if saveNow(player, data, true) then
				return true
			end
			table.insert(data.heldActions, 1, entry)
			return false
		end
	end
	return false
end

-- Paid actions that still have to fire, oldest first. Read only.
function Economy.getHeldActions(player)
	local data = playerData[player]
	return if data and data.loaded then data.heldActions else {}
end

-- ============================================================================
-- Boosts (see BoostService.luau)
-- ============================================================================

-- Make a paid change and record its receipt in ONE save. apply(player, data) makes
-- the change and returns how to undo it, or nil when it cannot do anything now; the
-- purchase is then kept in the save (heldActions) instead.
-- Returns "new", "held", "done" (this receipt was handled before) or false (not
-- saved: nothing changed, Roblox retries the receipt later). Yields.
function Economy.commitBoost(player, purchaseId, boostId, apply)
	if not player or type(purchaseId) ~= "string" or #purchaseId == 0 or #purchaseId > 80 then
		return false
	end
	local data = playerData[player]
	if not data then
		return false
	end
	local deadline = os.clock() + 5
	while (not data.loaded or data.loginBusy) and not data.loadFailed and os.clock() < deadline do
		task.wait(0.05)
	end
	if not data.loaded or data.loadFailed or data.loginBusy or not getStore() then
		return false
	end
	if data.committing[purchaseId] then
		return false -- the first call is still saving it
	end
	if data.receipts[purchaseId] then
		return "done"
	end

	local undo = apply(player, data)
	local entry = nil
	if not undo then
		entry = { id = purchaseId, action = boostId }
		table.insert(data.heldActions, entry)
	end
	data.committing[purchaseId] = true
	data.receipts[purchaseId] = true
	local ok = saveNow(player, data, true)
	data.committing[purchaseId] = nil
	if ok then
		return if undo then "new" else "held"
	end
	data.receipts[purchaseId] = nil
	if undo then
		undo()
	else
		local index = table.find(data.heldActions, entry)
		if index then
			table.remove(data.heldActions, index)
		end
	end
	return false
end

-- Use a kept boost: the change and its removal from the save are ONE write.
-- Returns true when it was used. Yields.
function Economy.useHeldBoost(player, purchaseId, apply)
	local data = playerData[player]
	if not data or not data.loaded or data.loginBusy then
		return false
	end
	for index, entry in data.heldActions do
		if entry.id == purchaseId then
			local undo = apply(player, data)
			if not undo then
				return false
			end
			table.remove(data.heldActions, index)
			if saveNow(player, data, true) then
				return true
			end
			undo()
			table.insert(data.heldActions, 1, entry)
			return false
		end
	end
	return false
end

-- The streak day a Streak Saver can bring back today (0 = not needed).
function Economy.getBrokenStreak(player)
	local data = playerData[player]
	if not data or not data.loaded then
		return 0
	end
	local today = utcDayNow()
	return if data.brokenStreakOn == today and data.lastLoginDay == today then data.brokenStreak else 0
end

-- Streak Saver: put the lost streak back and let today's claim count as its next
-- day. Day 1 was already paid at the join, so only the difference is added: today
-- pays exactly what it would have paid without the break.
function Economy.restoreStreak(player, data)
	local lost = Economy.getBrokenStreak(player)
	if lost <= 0 then
		return nil
	end
	local rewards = D.StreakRewards or { 25, 50, 75, 100, 125, 150, 200 }
	local before, on = data.streakDay, data.brokenStreakOn
	local day = math.min(lost + 1, #rewards)
	local extra = math.max(0, math.floor(rewards[day] or 0) - math.floor(rewards[before] or 0))
	data.streakDay = day
	data.brokenStreak, data.brokenStreakOn = 0, 0
	data.coinsTotal += extra
	data.streakExtra = extra
	return function()
		data.streakDay = before
		data.brokenStreak, data.brokenStreakOn = lost, on
		data.coinsTotal -= extra
	end
end

-- Tell the player about the saved streak. Returns the streak day and the coins added.
function Economy.announceStreakRestored(player)
	local data = playerData[player]
	if not data then
		return 0, 0
	end
	local extra = data.streakExtra or 0
	if gameFx and player.Parent and extra > 0 then
		gameFx:FireClient(player, { kind = "Coins", amount = extra, total = data.coinsTotal, round = data.coinsRound, reason = "streak" })
	end
	if dailyStateEvent and player.Parent then
		dailyStateEvent:FireClient(player, buildDailyPayload(data, true))
	end
	return data.streakDay, extra
end

-- Quest Reroll: 3 quests from the pool that are not in the current set, at 0
-- progress, for the same UTC day. The repeatable quest's progress stays.
function Economy.rerollQuests(player, data)
	ensureDailyQuests(player, data, utcDayNow())
	local old = data.dailyQuests
	local current = {}
	for _, slot in old.slots do
		current[slot.id] = true
	end
	local choices = {}
	for _, quest in Q.Pool do
		if not current[quest.id] then
			table.insert(choices, quest)
		end
	end
	if #choices < #old.slots then
		return nil -- the pool is too small for a full new set
	end
	Random.new():Shuffle(choices)
	local slots, usedKinds = {}, {}
	for _, sameKindOk in { false, true } do -- different kinds first, like the daily pick
		for _, quest in choices do
			if #slots < #old.slots and not current[quest.id] and (sameKindOk or not usedKinds[quest.kind]) then
				current[quest.id] = true
				usedKinds[quest.kind] = true
				table.insert(slots, { id = quest.id, progress = 0, claimed = false })
			end
		end
	end
	local new = { day = old.day, slots = slots, repeatProgress = old.repeatProgress, repeatClaims = old.repeatClaims }
	data.dailyQuests = new
	return function()
		if data.dailyQuests == new then
			data.dailyQuests = old
		end
	end
end

-- 2x Coins Server Boost: start it, or add time when it is already running.
-- Returns the seconds left.
function Economy.addCoinBoost(seconds, multiplier)
	local now = os.clock()
	coinBoostUntil = math.max(now, coinBoostUntil) + seconds
	coinBoostMultiplier = multiplier
	return coinBoostUntil - now
end

-- ============================================================================
-- Gifting (see GiftService.luau)
-- ============================================================================

local function resolveData(playerOrUserId)
	local player = if typeof(playerOrUserId) == "Instance"
		then playerOrUserId
		elseif type(playerOrUserId) == "number" then Players:GetPlayerByUserId(playerOrUserId)
		else nil
	if not player then
		return nil, nil
	end
	return player, playerData[player]
end

-- Single source of truth for Premium ownership: true if the player owns the
-- GamePass OR received Premium as a saved gift.
function Economy.hasPremium(playerOrUserId)
	local _, data = resolveData(playerOrUserId)
	return data ~= nil and data.loaded and hasPremiumData(data)
end

function Economy.hasGiftedPremium(playerOrUserId)
	local _, data = resolveData(playerOrUserId)
	return data ~= nil and data.loaded and data.giftedPremium == true
end

function Economy.hasGiftedBundle(playerOrUserId, bundleId)
	local _, data = resolveData(playerOrUserId)
	return data ~= nil and data.loaded and data.giftedBundles[bundleId] == true
end

function Economy.getGiftedBundles(playerOrUserId)
	local _, data = resolveData(playerOrUserId)
	return if data and data.loaded then data.giftedBundles else {}
end

function Economy.hasReceipt(player, purchaseId)
	local data = player and playerData[player]
	return data ~= nil and data.loaded and data.receipts[purchaseId] == true
end

-- Record a paid receipt id on the buyer's save (after the receiver's gift is saved).
function Economy.recordReceipt(player, purchaseId)
	if not player or type(purchaseId) ~= "string" or #purchaseId == 0 or #purchaseId > 80 then
		return false
	end
	local data = playerData[player]
	if not data then
		return false
	end
	local deadline = os.clock() + 5
	while not data.loaded and not data.loadFailed and os.clock() < deadline do
		task.wait(0.05)
	end
	if not data.loaded or data.loadFailed or not getStore() then
		return false
	end
	if data.receipts[purchaseId] then
		return true
	end
	data.receipts[purchaseId] = true
	if saveNow(player, data, true) then
		return true
	end
	data.receipts[purchaseId] = nil
	return false
end

-- Hold a paid gift on the buyer's save (used when no eligible target was present
-- or the target left before the receipt arrived). Writes receipt + held gift in ONE save.
-- Returns "new", "done" (receipt already saved) or false (save failed, retry later).
function Economy.holdGift(player, purchaseId, giftId)
	if not player or type(purchaseId) ~= "string" or #purchaseId == 0 or #purchaseId > 80 then
		return false
	end
	local data = playerData[player]
	if not data then
		return false
	end
	local deadline = os.clock() + 5
	while not data.loaded and not data.loadFailed and os.clock() < deadline do
		task.wait(0.05)
	end
	if not data.loaded or data.loadFailed or not getStore() then
		return false
	end
	if data.committing[purchaseId] then
		return false
	end
	if data.receipts[purchaseId] then
		return "done"
	end
	data.committing[purchaseId] = true
	data.receipts[purchaseId] = true
	local entry = { id = purchaseId, action = giftId }
	table.insert(data.heldGifts, entry)
	local ok = saveNow(player, data, true)
	data.committing[purchaseId] = nil
	if ok then
		return "new"
	end
	data.receipts[purchaseId] = nil
	local index = table.find(data.heldGifts, entry)
	if index then
		table.remove(data.heldGifts, index)
	end
	return false
end

function Economy.getHeldGifts(player)
	local data = player and playerData[player]
	return if data and data.loaded then data.heldGifts else {}
end

function Economy.getHeldGiftCounts(player)
	local counts = {}
	for _, entry in Economy.getHeldGifts(player) do
		counts[entry.action] = (counts[entry.action] or 0) + 1
	end
	return counts
end

function Economy.takeHeldGift(player, purchaseId)
	local data = player and playerData[player]
	if not data or not data.loaded then
		return false
	end
	for index, entry in data.heldGifts do
		if entry.id == purchaseId then
			table.remove(data.heldGifts, index)
			if saveNow(player, data, true) then
				return true
			end
			table.insert(data.heldGifts, 1, entry)
			return false
		end
	end
	return false
end

-- Grant a gifted Premium Pass or Bundle to the receiver atomically in ONE save.
-- Using purchaseId in the receiver's receipts guarantees the same receipt can never
-- grant twice even if the buyer's follow-up save fails and Roblox retries.
-- Returns true when durably saved (or already applied for this purchaseId). Yields.
function Economy.grantGift(receiver, purchaseId, gift, bundleDef)
	if not receiver or type(purchaseId) ~= "string" or #purchaseId == 0 or #purchaseId > 80 then
		return false, 0
	end
	local data = playerData[receiver]
	if not data then
		return false, 0
	end
	local deadline = os.clock() + 5
	while not data.loaded and not data.loadFailed and os.clock() < deadline do
		task.wait(0.05)
	end
	if not data.loaded or data.loadFailed or not getStore() then
		return false, 0
	end
	local giftKey = "gift:" .. purchaseId
	if data.committing[giftKey] then
		return false, 0
	end
	if data.receipts[giftKey] then
		return true, 0 -- already delivered for this receipt
	end

	local prevPremium = data.pass.premium
	local prevGiftedPremium = data.giftedPremium
	local addedOwned = {}
	local addedBonus = 0
	local setBundleGrant = false
	local setGiftedBundle = false

	if gift.Kind == "premium" then
		data.pass.premium = true
		data.giftedPremium = true
	elseif gift.Kind == "bundle" and bundleDef then
		if not data.giftedBundles[bundleDef.Id] then
			data.giftedBundles[bundleDef.Id] = true
			setGiftedBundle = true
		end
		for _, item in bundleDef.Items or {} do
			if type(item.Id) == "string" and not data.shopOwned[item.Id] then
				data.shopOwned[item.Id] = true
				table.insert(addedOwned, item.Id)
			end
		end
		local bonus = math.floor(tonumber(bundleDef.CoinBonus) or 0)
		if bonus > 0 and not data.bundleGrants[bundleDef.Id] then
			data.bundleGrants[bundleDef.Id] = true
			data.coinsTotal += bonus
			addedBonus = bonus
			setBundleGrant = true
		end
	else
		return false, 0
	end

	data.committing[giftKey] = true
	data.receipts[giftKey] = true
	local ok = saveNow(receiver, data, true)
	data.committing[giftKey] = nil
	if ok then
		if gift.Kind == "premium" and receiver.Parent then
			receiver:SetAttribute("HasPremiumPass", true)
		end
		if addedBonus > 0 and gameFx and receiver.Parent then
			gameFx:FireClient(receiver, {
				kind = "Coins",
				amount = addedBonus,
				total = data.coinsTotal,
				round = data.coinsRound,
				reason = "bundle",
			})
		end
		return true, addedBonus
	end

	-- Save failed: roll back everything atomically.
	data.receipts[giftKey] = nil
	data.pass.premium = prevPremium
	data.giftedPremium = prevGiftedPremium
	if setGiftedBundle and bundleDef then
		data.giftedBundles[bundleDef.Id] = nil
	end
	for _, id in addedOwned do
		data.shopOwned[id] = nil
	end
	if setBundleGrant and bundleDef then
		data.bundleGrants[bundleDef.Id] = nil
		data.coinsTotal -= addedBonus
	end
	return false, 0
end

-- The coin and quest part of the RoundState message for one player.
function Economy.buildState(player)
	local data = playerData[player]
	if not data or not data.loaded then
		return { coinsTotal = 0, coinsRound = 0, quests = {}, dailiesDone = false }
	end

	ensureDailyQuests(player, data, utcDayNow())
	local dq = data.dailyQuests
	local quests = {}
	local dailiesDone = allDailiesClaimed(dq)
	if dailiesDone and Q.Repeatable then
		table.insert(quests, copyQuest(Q.Repeatable, dq.repeatProgress or 0, false))
	elseif dq then
		for _, slot in dq.slots do
			local def = questById(slot.id)
			if def then
				table.insert(quests, copyQuest(def, slot.progress or 0, slot.claimed == true))
			end
		end
	end

	return {
		coinsTotal = math.floor(data.coinsTotal),
		coinsRound = math.floor(data.coinsRound),
		quests = quests,
		dailiesDone = dailiesDone,
		repeatClaims = dq and math.floor(dq.repeatClaims or 0) or 0,
	}
end

return Economy
