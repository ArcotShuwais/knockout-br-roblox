--[[
	Knockout BR - Economy (ModuleScript, server only)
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
local Q = Config.Quests

local Economy = {}

local store = nil -- DataStore, or nil if it could not be opened
local storeTried = false
local gameFx = nil -- RemoteEvent, set by init
local playerData = {} -- [Player] = data (see newData)
local runningSaves = {} -- threads of leaver saves that are still running

-- The default save record. It is used when the DataStore has no entry for a
-- player (new player), when a load fails, and when API access is off in
-- Studio. The game runs normally on this default: coins start at 0.
local DEFAULT_SAVE = {
	coins = 0,
}

-- ============================================================================
-- Data helpers
-- ============================================================================

-- Turn whatever the DataStore returned (nil, a table, or a plain number from an
-- older build) into a clean save record. Anything missing or bad uses
-- DEFAULT_SAVE. Never changes the argument.
local function toSaveRecord(value)
	local coins = nil
	if type(value) == "table" then
		coins = value.coins
	elseif type(value) == "number" then
		coins = value
	end

	if type(coins) ~= "number" or coins ~= coins or coins < 0 or coins >= 1e12 then
		coins = DEFAULT_SAVE.coins
	end

	return { coins = math.floor(coins) }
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

local function keyFor(player)
	return "u_" .. tostring(player.UserId)
end

local function copyQuest(quest)
	return {
		id = quest.id,
		kind = quest.kind,
		label = quest.label,
		goal = math.max(1, math.floor(quest.goal or 1)),
		reward = math.max(0, math.floor(quest.reward or 0)),
		progress = 0,
	}
end

-- Pick a random quest from the pool that is not already active.
local function pickQuest(excludedIds)
	local pool = Q.Pool
	if type(pool) ~= "table" or #pool == 0 then
		return nil
	end

	local available = {}
	for _, quest in pool do
		local taken = false
		for _, id in excludedIds do
			if id == quest.id then
				taken = true
				break
			end
		end
		if not taken then
			table.insert(available, quest)
		end
	end

	-- The pool has fewer quests than active slots: allow a repeat.
	if #available == 0 then
		return copyQuest(pool[math.random(1, #pool)])
	end
	return copyQuest(available[math.random(1, #available)])
end

local function activeQuestIds(data)
	local ids = {}
	for _, quest in data.quests do
		table.insert(ids, quest.id)
	end
	return ids
end

-- Fill up to ActiveCount active quests.
local function fillQuests(data)
	local wanted = math.clamp(math.floor(Q.ActiveCount or 3), 1, 10)
	local guard = 0
	while #data.quests < wanted and guard < 20 do
		guard += 1
		local quest = pickQuest(activeQuestIds(data))
		if not quest then
			break
		end
		table.insert(data.quests, quest)
	end
end

local function newData()
	local data = {
		coinsTotal = 0, -- every coin this player has (session + loaded from DataStore)
		coinsRound = 0, -- coins earned in the current round
		quests = {}, -- active quests with progress
		loaded = false, -- true once the DataStore load has finished (or failed)
		lastSavedAt = -math.huge,
		lastSavedValue = -1,
	}
	fillQuests(data)
	return data
end

-- ============================================================================
-- DataStore load and save (every call wrapped in pcall, quiet on failure)
-- ============================================================================

local function loadCoins(player, data)
	local dataStore = getStore()
	if not dataStore then
		data.loaded = true
		return
	end

	-- GetAsync is inside pcall.
	local ok, value = pcall(function()
		return dataStore:GetAsync(keyFor(player))
	end)

	-- Add the saved coins to whatever was already earned in this session.
	-- No entry, a failed load, or API access off: use DEFAULT_SAVE (0 coins).
	if ok then
		data.coinsTotal += toSaveRecord(value).coins
	end
	data.loaded = true
end

-- Save one player's total. Throttled unless force is true. Yields, so call
-- inside task.spawn when not already in a yielded thread.
local function saveNow(player, data, force)
	if not data or not data.loaded then
		return
	end
	local dataStore = getStore()
	if not dataStore then
		return
	end

	local now = os.clock()
	if not force and (now - data.lastSavedAt) < (C.SaveMinInterval or 6) then
		return
	end

	local value = math.floor(data.coinsTotal)
	if value == data.lastSavedValue then
		return -- nothing new to write
	end

	data.lastSavedAt = now
	local record = { coins = value }
	-- SetAsync is inside pcall.
	local ok = pcall(function()
		dataStore:SetAsync(keyFor(player), record)
	end)
	if ok then
		data.lastSavedValue = value
	end
	-- On failure: keep the in-memory total and try again on the next save.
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
			data.loaded = true
			warn("[KnockoutBR] Coin load skipped for " .. player.Name .. ": " .. tostring(err))
		end
	end)
end

local function onPlayerRemoving(player)
	local data = playerData[player]
	playerData[player] = nil
	if not data then
		return
	end

	-- Final save, never throttled. If the load is still running, wait a short
	-- time for it first, so this save cannot overwrite saved coins with zero.
	local thread = task.spawn(function()
		local deadline = os.clock() + 5
		while not data.loaded and os.clock() < deadline do
			task.wait(0.05)
		end
		saveNow(player, data, true)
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
			warn("[KnockoutBR] Shutdown coin save skipped: " .. tostring(err))
		end
	end)
end

local function addCoinsTo(player, data, amount, reason)
	amount = math.floor(amount or 0)
	if amount <= 0 then
		return
	end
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

-- Add quest progress for one kind ("Eliminations", "RoundWins", "OrbPickups").
-- Every quest of that kind moves forward. Finished quests pay out and rotate.
function Economy.addProgress(player, kind, amount)
	if not player or not kind then
		return
	end
	local data = playerData[player]
	if not data then
		return
	end

	amount = math.floor(amount or 1)
	if amount <= 0 then
		return
	end

	-- Find finished quests first, then pay and replace them.
	local finished = {}
	for index, quest in data.quests do
		if quest.kind == kind then
			quest.progress = math.min(quest.goal, quest.progress + amount)
			if quest.progress >= quest.goal then
				table.insert(finished, index)
			end
		end
	end

	-- Remove from the end so earlier indices stay valid.
	for i = #finished, 1, -1 do
		local index = finished[i]
		local quest = data.quests[index]
		table.remove(data.quests, index)
		if quest then
			addCoinsTo(player, data, quest.reward, "quest")
			if gameFx then
				gameFx:FireClient(player, {
					kind = "QuestComplete",
					questId = quest.id,
					label = quest.label,
					goal = quest.goal,
					reward = quest.reward,
					total = data.coinsTotal,
				})
			end
		end
	end

	if #finished > 0 then
		fillQuests(data)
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
		saveNow(player, data, false)
	end
end

-- The coin and quest part of the RoundState message for one player.
function Economy.buildState(player)
	local data = playerData[player]
	if not data then
		return { coinsTotal = 0, coinsRound = 0, quests = {} }
	end

	local quests = {}
	for _, quest in data.quests do
		table.insert(quests, {
			id = quest.id,
			kind = quest.kind,
			label = quest.label,
			progress = quest.progress,
			goal = quest.goal,
			reward = quest.reward,
		})
	end

	return {
		coinsTotal = data.coinsTotal,
		coinsRound = data.coinsRound,
		quests = quests,
	}
end

return Economy
