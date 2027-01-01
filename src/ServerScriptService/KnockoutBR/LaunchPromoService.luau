--[[
	SHOVE OFF! - LaunchPromoService (ModuleScript, server only)
	Location: ServerScriptService.KnockoutBR.LaunchPromoService

	Launch-day promo (Config.LaunchPromo):
	  The first N real players (100 by default) to join the game receive the
	  Season 1 Premium Pass for free.

	Guarantees:
	  * Shared across all servers via a single DataStore record updated with
	    DataStore:UpdateAsync ({ count = number, claimed = { [uidStr] = true } }).
	  * Strictly capped at Config.LaunchPromo.Limit (never exceeds 100 even when
	    many servers claim at the same time).
	  * Real players only (UserId > 0), never bots, once per player.
	  * Players who already own Premium (GamePass OR saved gift) do NOT consume
	    a spot.
	  * Granted through the exact same saved gift path as gifted Premium
	    (Economy.grantGift with purchaseId "launch_s1_first100"), so all perks
	    (+25% coins, +20% XP), rewards, and persistence work identically without
	    touching Config.BattlePass.PremiumGamePassId or the purchase flow.
	  * If the promo counter or save fails transiently, players are never blocked
	    from playing; the service retries safely on the periodic refresh loop or
	    next join.
]]

local DataStoreService = game:GetService("DataStoreService")
local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Config = require(ReplicatedStorage:WaitForChild("KnockoutBR"):WaitForChild("Shared"):WaitForChild("Config"))
local Arena = require(script.Parent:WaitForChild("Arena"))
local BattlePass = require(script.Parent:WaitForChild("BattlePass"))
local Economy = require(script.Parent:WaitForChild("Economy"))

local PROMO = Config.LaunchPromo or {}
local BP = Config.BattlePass or {}

local GRANT_RECEIPT_ID = "launch_s1_first100"
local CLAIM_ATTEMPTS = 3
local CLAIM_BACKOFF = { 0.4, 0.8 }
local OWNERSHIP_ATTEMPTS = 3
local OWNERSHIP_BACKOFF = { 0.4, 0.8 }
local GRANT_ATTEMPTS = 3
local GRANT_BACKOFF = { 0.8, 1.6 }
local RETRY_POLL_INTERVAL = 5 -- seconds between retries for unsettled online players

local LaunchPromoService = {}

local gameFx = nil
local promoStore = nil
local remainingCache = nil -- nil until DataStore responds at least once
local promoFull = false
local claiming = {} -- [Player] = true while claiming
local settled = {} -- [Player] = true once handled (won, full, or already Premium)
local hooks = {
	refreshShop = function(_) end,
}

local function promoLimit()
	return math.max(1, math.floor(tonumber(PROMO.Limit) or 100))
end

local function isEnabled()
	return PROMO.Enabled == true and type(PROMO.DataStoreName) == "string" and PROMO.DataStoreName ~= ""
end

local function getPromoStore()
	if promoStore then
		return promoStore
	end
	if not isEnabled() then
		return nil
	end
	local ok, store = pcall(function()
		return DataStoreService:GetDataStore(PROMO.DataStoreName)
	end)
	if ok and store then
		promoStore = store
		return promoStore
	end
	-- Never latch storeFailed permanently: transient blips retry on the next call.
	return nil
end

local function countMapKeys(tbl)
	local n = 0
	for _, v in tbl do
		if v then
			n += 1
		end
	end
	return n
end

local function publishRemaining(remaining)
	local limit = promoLimit()
	if type(remaining) ~= "number" then
		return
	end
	local clamped = math.clamp(math.floor(remaining), 0, limit)
	remainingCache = clamped
	if clamped == 0 then
		promoFull = true
	end
	Workspace:SetAttribute("LaunchGiftLimit", limit)
	Workspace:SetAttribute("LaunchGiftRemaining", clamped)
	pcall(Arena.updateLaunchGiftBoard, limit - clamped, limit)
end

-- Pure helper around a DataStore-like object ({ UpdateAsync, GetAsync }).
-- Exposed so automated QA can run the exact production 100-player cap logic
-- against an isolated or in-memory store without hitting per-key write limits.
function LaunchPromoService.claimSpotInStore(store, userId, limitArg)
	if not store or type(userId) ~= "number" or userId <= 0 then
		return "error", nil, nil
	end
	local limit = math.max(1, math.floor(tonumber(limitArg) or promoLimit()))
	local key = PROMO.Key or "season1_first100"
	local uidKey = tostring(math.floor(userId))

	local outcome = "error"
	local outCount = nil

	local ok = false
	for attempt = 1, CLAIM_ATTEMPTS do
		outcome = "error"
		outCount = nil
		ok = pcall(function()
			store:UpdateAsync(key, function(old)
				-- Reset locals on every transform invocation (UpdateAsync may retry on contention).
				outcome = "error"
				outCount = nil

				local record = if type(old) == "table" then old else {}
				local claimed = if type(record.claimed) == "table" then record.claimed else {}
				local cleanClaimed = {}
				for k, v in claimed do
					if v == true and type(k) == "string" then
						cleanClaimed[k] = true
					end
				end

				local actualCount = math.max(math.floor(tonumber(record.count) or 0), countMapKeys(cleanClaimed))

				if cleanClaimed[uidKey] then
					outcome = "already_claimed"
					outCount = actualCount
					return nil -- no write needed
				end

				if actualCount >= limit then
					outcome = "full"
					outCount = actualCount
					return nil -- promo sold out; never exceed limit
				end

				cleanClaimed[uidKey] = true
				actualCount += 1
				outcome = "claimed"
				outCount = actualCount
				return {
					count = actualCount,
					claimed = cleanClaimed,
				}
			end)
		end)
		if ok then
			break
		end
		if attempt < CLAIM_ATTEMPTS then
			task.wait(CLAIM_BACKOFF[attempt] or 2)
		end
	end

	if not ok or outCount == nil then
		return "error", nil, nil
	end
	local remaining = math.max(0, limit - outCount)
	return outcome, remaining, outCount
end

local function readRemainingFromStore(store)
	if not store then
		return nil
	end
	local key = PROMO.Key or "season1_first100"
	local ok, value = pcall(function()
		return store:GetAsync(key)
	end)
	if not ok then
		return nil
	end
	local limit = promoLimit()
	if type(value) ~= "table" then
		return limit
	end
	local claimed = if type(value.claimed) == "table" then value.claimed else {}
	local actualCount = math.max(math.floor(tonumber(value.count) or 0), countMapKeys(claimed))
	return math.max(0, limit - actualCount)
end

function LaunchPromoService.refreshCount()
	if not isEnabled() then
		return nil
	end
	local store = getPromoStore()
	if not store then
		return nil
	end
	local remaining = readRemainingFromStore(store)
	if remaining ~= nil then
		publishRemaining(remaining)
	end
	return remainingCache
end

function LaunchPromoService.getRemaining()
	return remainingCache
end

function LaunchPromoService.configure(cfg)
	if type(cfg) ~= "table" then
		return
	end
	for key, fn in cfg do
		if hooks[key] ~= nil and type(fn) == "function" then
			hooks[key] = fn
		end
	end
end

function LaunchPromoService.init(remotes)
	gameFx = remotes and remotes.GameFx or nil
end

local function announceWinner(player, remaining)
	local limit = promoLimit()
	local spot = math.clamp(limit - math.max(0, math.floor(tonumber(remaining) or 0)), 1, limit)
	BattlePass.sendState(player)
	hooks.refreshShop(player)
	-- Also set a player attribute so even a client whose ActionFx finishes loading
	-- slightly after GameFx fires still shows the once-only popup immediately.
	if player.Parent then
		player:SetAttribute("LaunchGiftClaimedSpot", spot)
	end
	if gameFx and player.Parent then
		gameFx:FireClient(player, {
			kind = "LaunchGift",
			title = "FREE PREMIUM PASS RECEIVED!",
			text = PROMO.BannerText or "FREE PREMIUM PASS - LAUNCH GIFT: one of the first 100 players!",
			chatText = PROMO.ChatText or "[LAUNCH GIFT] You claimed a FREE Season 1 Premium Pass (one of the first 100 players)!",
			spot = spot,
			remaining = remaining,
			limit = limit,
		})
	end
end

local function checkOwnsGamePassWithRetry(userId, passId)
	for attempt = 1, OWNERSHIP_ATTEMPTS do
		local okOwn, owns = pcall(function()
			return MarketplaceService:UserOwnsGamePassAsync(userId, passId)
		end)
		if okOwn then
			return true, owns == true
		end
		if attempt < OWNERSHIP_ATTEMPTS then
			task.wait(OWNERSHIP_BACKOFF[attempt] or 0.8)
		end
	end
	return false, false
end

local function grantGiftWithRetry(player)
	for attempt = 1, GRANT_ATTEMPTS do
		local granted = Economy.grantGift(player, GRANT_RECEIPT_ID, { Kind = "premium", Id = "launch_promo_s1" }, nil)
		if granted then
			return true
		end
		if not player.Parent then
			return false
		end
		if attempt < GRANT_ATTEMPTS then
			task.wait(GRANT_BACKOFF[attempt] or 1.2)
		end
	end
	return false
end

-- Check and attempt to claim one launch-promo spot for a real player.
-- Safe to call multiple times; never blocks gameplay or raises errors.
function LaunchPromoService.tryClaim(player)
	if not isEnabled() or not player then
		return "disabled"
	end
	if not player:IsA("Player") or player.UserId <= 0 then
		return "ignored" -- never bots or negative Studio dummy IDs
	end
	if settled[player] or claiming[player] then
		return "skipped"
	end

	claiming[player] = true
	local okCall, result = pcall(function()
		-- Wait for Economy to load this player's profile (fast 0.05s poll; does not block gameplay).
		local deadline = os.clock() + 12
		local pass = Economy.getPass(player)
		while not pass and player.Parent and os.clock() < deadline do
			task.wait(0.05)
			pass = Economy.getPass(player)
		end
		if not pass then
			return "not_loaded" -- retry on next quick retry cycle or next join
		end

		-- If player already owns Premium (GamePass or saved gift), never consume a spot.
		if Economy.hasPremium(player) then
			settled[player] = true
			return "already_premium"
		end

		-- Double-check live GamePass ownership BEFORE claiming a spot (with quick retries)
		-- so a real buyer never uses up one of the 100 spots during join race conditions,
		-- and a single transient Marketplace blip does not make a new player miss the promo.
		local passId = BP.PremiumGamePassId or 0
		if passId ~= 0 then
			local okOwn, owns = checkOwnsGamePassWithRetry(player.UserId, passId)
			if not okOwn then
				return "ownership_unknown" -- retry shortly; do not consume a spot blindly
			end
			if owns then
				settled[player] = true
				return "already_premium"
			end
		end

		-- Fast path once we know all 100 spots are taken (avoid unnecessary DataStore writes).
		if promoFull then
			settled[player] = true
			return "full"
		end

		local store = getPromoStore()
		if not store then
			return "store_unavailable"
		end

		-- Proceed even if player.Parent just became nil during a brief visit: once their
		-- profile loaded, reserving the spot guarantees they keep it on their next join.
		local outcome, remaining = LaunchPromoService.claimSpotInStore(store, player.UserId, promoLimit())
		if remaining ~= nil then
			publishRemaining(remaining)
		end

		if outcome == "full" then
			settled[player] = true
			return "full"
		elseif outcome == "error" then
			return "store_error" -- retry shortly or on next join
		end

		-- outcome is "claimed" or "already_claimed": grant via the exact same saved gift path,
		-- retrying briefly if processDailyLogin just wrote the same player key.
		local hadPremiumBefore = Economy.hasPremium(player)
		local granted = grantGiftWithRetry(player)
		if not granted then
			return "grant_failed" -- spot stays reserved for this userId; retry shortly/rejoin
		end

		settled[player] = true
		if not hadPremiumBefore and player.Parent then
			announceWinner(player, remainingCache or 0)
		end
		return if outcome == "claimed" then "granted" else "restored"
	end)
	claiming[player] = nil

	if not okCall then
		return "error"
	end
	return result
end

function LaunchPromoService.start()
	if not isEnabled() then
		return
	end

	-- Initial counter fetch + periodic cross-server refresh.
	task.spawn(function()
		pcall(LaunchPromoService.refreshCount)
		local interval = math.max(15, tonumber(PROMO.RefreshInterval) or 30)
		while true do
			task.wait(interval)
			if remainingCache == nil or remainingCache > 0 then
				pcall(LaunchPromoService.refreshCount)
			end
		end
	end)

	-- Fast retry loop for any online player whose initial claim hit a transient error.
	task.spawn(function()
		while true do
			task.wait(RETRY_POLL_INTERVAL)
			for _, player in Players:GetPlayers() do
				if not settled[player] and not claiming[player] then
					task.spawn(LaunchPromoService.tryClaim, player)
				end
			end
		end
	end)

	local function onPlayerAdded(player)
		task.spawn(LaunchPromoService.tryClaim, player)
	end

	for _, player in Players:GetPlayers() do
		onPlayerAdded(player)
	end
	Players.PlayerAdded:Connect(onPlayerAdded)
	Players.PlayerRemoving:Connect(function(player)
		claiming[player] = nil
		settled[player] = nil
	end)
end

return LaunchPromoService
