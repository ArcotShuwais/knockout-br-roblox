--[[
	SHOVE OFF! - RobuxService (ModuleScript, server only)
	Location: ServerScriptService.KnockoutBR.RobuxService

	The Robux shop: one-time GamePass bundles and repeatable Developer Product
	coin packs. Every ID lives in Config.Robux (0 = not for sale yet).

	Bundles (GamePasses):
	  * Ownership is checked on join with UserOwnsGamePassAsync, the same way
	    BattlePass checks the Premium pass.
	  * An owned bundle puts its cosmetic Ids into shopOwned, so they can be
	    equipped from the Equip tab like any other cosmetic.
	  * PromptGamePassPurchaseFinished unlocks the bundle straight after a
	    purchase.

	Coin packs (Developer Products):
	  * PromptProductPurchase opens the Roblox prompt.
	  * ProcessReceipt pays the coins through Economy.grantPurchase, which saves
	    the coins and the receipt id in one DataStore record before this module
	    returns PurchaseGranted. A receipt can never pay twice or get lost.

	Chaos Actions (Developer Products):
	  * Same prompt and the same ProcessReceipt. ActionService saves the receipt
	    and then fires the effect, or holds it until it can do something.

	Boosts (Developer Products):
	  * Same prompt and the same ProcessReceipt. BoostService makes the change and
	    saves it together with the receipt.

	Gifts (Developer Products):
	  * Same prompt and the same ProcessReceipt. GiftService grants the Premium
	    Pass or Bundle to the chosen receiver via saved flags, or holds it on
	    the buyer if the target is unavailable.

	ShopService calls:
		RobuxService.promptBundle(player, bundleId)
		RobuxService.promptCoinPack(player, packId)
		RobuxService.promptAction(player, actionId)
		RobuxService.promptBoost(player, boostId)
		RobuxService.promptGift(player, giftId, targetUserId)
		RobuxService.getOwnedBundles(player) -> { [bundleId] = true }
		RobuxService.hasBundle(userId, bundleId) -> boolean
]]

local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage:WaitForChild("KnockoutBR"):WaitForChild("Shared"):WaitForChild("Config"))
local ActionService = require(script.Parent:WaitForChild("ActionService"))
local BoostService = require(script.Parent:WaitForChild("BoostService"))
local Economy = require(script.Parent:WaitForChild("Economy"))
local GiftService = require(script.Parent:WaitForChild("GiftService"))

local Robux = Config.Robux or { Bundles = {}, CoinPacks = {} }

local RobuxService = {}

RobuxService.onChange = nil -- optional callback(player), set by ShopService

local ownedBundles = {} -- [Player] = { [bundleId] = true }
local bundleById = {}
local packById = {}
local packByProductId = {}
local actionById = {}
local actionByProductId = {}
local boostById = {}
local boostByProductId = {}
local giftById = {}
local giftByProductId = {}
local promptOpen = {} -- [Player] = true while a Developer Product window is on their screen

for _, bundle in Robux.Bundles or {} do
	bundleById[bundle.Id] = bundle
end
for _, pack in Robux.CoinPacks or {} do
	packById[pack.Id] = pack
	if pack.ProductId and pack.ProductId ~= 0 then
		packByProductId[pack.ProductId] = pack
	end
end

for _, action in Robux.Actions or {} do
	actionById[action.Id] = action
	if action.ProductId and action.ProductId ~= 0 then
		actionByProductId[action.ProductId] = action
	end
end

for _, boost in Robux.Boosts or {} do
	boostById[boost.Id] = boost
	if boost.ProductId and boost.ProductId ~= 0 then
		boostByProductId[boost.ProductId] = boost
	end
end

for _, gift in Robux.Gifts or {} do
	giftById[gift.Id] = gift
	if gift.ProductId and gift.ProductId ~= 0 then
		giftByProductId[gift.ProductId] = gift
	end
end

local function notify(player)
	if RobuxService.onChange then
		pcall(RobuxService.onChange, player)
	end
end

local function grantBundleCosmetics(player, bundle)
	local owned = Economy.getShopOwned(player)
	if not owned then
		return false
	end
	local changed = false
	for _, item in bundle.Items or {} do
		if type(item.Id) == "string" and not owned[item.Id] then
			owned[item.Id] = true
			changed = true
		end
	end
	return changed
end

-- Remember that the player owns this bundle, grant its cosmetics and pay its
-- one-time coin bonus. Safe to call again: cosmetics are skipped when owned and
-- Economy.grantBundleBonus never pays the same bundle twice.
local function unlockBundle(player, bundle)
	ownedBundles[player] = ownedBundles[player] or {}
	ownedBundles[player][bundle.Id] = true
	local changed = grantBundleCosmetics(player, bundle)
	local bonus = math.floor(tonumber(bundle.CoinBonus) or 0)
	local bonusSaved = true
	if bonus > 0 then
		local ok, granted = pcall(Economy.grantBundleBonus, player, bundle.Id, bonus)
		bonusSaved = ok and granted == true
	end
	if changed and (not bonusSaved or bonus <= 0) then
		-- No coin bonus (or its save failed): save the cosmetics on their own.
		local ok, err = pcall(Economy.savePlayer, player, true)
		if not ok then
			warn("[SHOVE OFF!] Bundle save skipped for " .. player.Name .. ": " .. tostring(err))
		end
	end
end

-- Wait for the player record, then ask Roblox which bundles this player owns.
local function checkBundles(player)
	local deadline = os.clock() + 5
	while not Economy.getPass(player) and player.Parent and os.clock() < deadline do
		task.wait(0.1)
	end
	if not Economy.getPass(player) or not player.Parent then
		return
	end
	ownedBundles[player] = ownedBundles[player] or {}
	-- Gifted bundles count identically to GamePass ownership.
	for bundleId, owned in Economy.getGiftedBundles(player) do
		if owned and bundleById[bundleId] then
			ownedBundles[player][bundleId] = true
			unlockBundle(player, bundleById[bundleId])
		end
	end
	for _, bundle in Robux.Bundles or {} do
		local gamePassId = bundle.GamePassId
		if gamePassId and gamePassId ~= 0 then
			local ok, owns = pcall(function()
				return MarketplaceService:UserOwnsGamePassAsync(player.UserId, gamePassId)
			end)
			if ok and owns and player.Parent then
				unlockBundle(player, bundle)
			end
		end
	end
	notify(player)
end

function RobuxService.getOwnedBundles(player)
	local result = {}
	for id, owned in (ownedBundles[player] or {}) do
		if owned then
			result[id] = true
		end
	end
	for id, owned in Economy.getGiftedBundles(player) do
		if owned then
			result[id] = true
		end
	end
	return result
end

-- Single source of truth for bundle ownership (GamePass OR saved gift).
function RobuxService.hasBundle(userId, bundleId)
	local player = if type(userId) == "number" then Players:GetPlayerByUserId(userId) else nil
	if player and ownedBundles[player] and ownedBundles[player][bundleId] then
		return true
	end
	return Economy.hasGiftedBundle(userId, bundleId)
end

function RobuxService.onBundleGranted(player, bundleId)
	if not player or not bundleById[bundleId] then
		return
	end
	ownedBundles[player] = ownedBundles[player] or {}
	ownedBundles[player][bundleId] = true
	notify(player)
end

function RobuxService.promptBundle(player, bundleId)
	local bundle = bundleById[bundleId]
	if not bundle or not bundle.GamePassId or bundle.GamePassId == 0 then
		return
	end
	pcall(function()
		MarketplaceService:PromptGamePassPurchase(player, bundle.GamePassId)
	end)
end

local function promptProduct(player, productId)
	promptOpen[player] = true
	local ok = pcall(function()
		MarketplaceService:PromptProductPurchase(player, productId)
	end)
	if not ok then
		promptOpen[player] = nil
	end
end

-- Is Roblox's purchase window (also the "Purchase completed" page) still open?
function RobuxService.isPromptOpen(player)
	return promptOpen[player] == true
end

function RobuxService.promptCoinPack(player, packId)
	local pack = packById[packId]
	if not pack or not pack.ProductId or pack.ProductId == 0 then
		return
	end
	promptProduct(player, pack.ProductId)
end

function RobuxService.promptAction(player, actionId)
	local action = actionById[actionId]
	if not action or not action.ProductId or action.ProductId == 0 then
		return
	end
	promptProduct(player, action.ProductId)
end

-- Refused (with a reason on screen) while the boost could not do anything.
function RobuxService.promptBoost(player, boostId)
	local boost = boostById[boostId]
	if not boost or not boost.ProductId or boost.ProductId == 0 then
		return
	end
	if BoostService.canBuy(player, boostId) then
		promptProduct(player, boost.ProductId)
	end
end

-- Send a held gift for free if the buyer already paid for one; otherwise validate
-- the target and open PromptProductPurchase.
function RobuxService.promptGift(player, giftId, targetUserId)
	if GiftService.trySendHeld(player, giftId, targetUserId) then
		return
	end
	local gift = giftById[giftId]
	if not gift or not gift.ProductId or gift.ProductId == 0 then
		return
	end
	if GiftService.preparePurchase(player, giftId, targetUserId) then
		promptProduct(player, gift.ProductId)
	end
end

local function handleReceipt(receiptInfo)
	local player = Players:GetPlayerByUserId(receiptInfo.PlayerId)
	if not player then
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	local action = actionByProductId[receiptInfo.ProductId]
	if action then
		-- Fires (or is held for) the buyer only: the player named on the receipt.
		local ok, saved = pcall(ActionService.onReceipt, player, tostring(receiptInfo.PurchaseId), action.Id)
		if not ok then
			warn("[SHOVE OFF!] Action receipt failed: " .. tostring(saved))
		end
		return if ok and saved then Enum.ProductPurchaseDecision.PurchaseGranted else Enum.ProductPurchaseDecision.NotProcessedYet
	end
	local boost = boostByProductId[receiptInfo.ProductId]
	if boost then
		local ok, saved = pcall(BoostService.onReceipt, player, tostring(receiptInfo.PurchaseId), boost.Id)
		if not ok then
			warn("[SHOVE OFF!] Boost receipt failed: " .. tostring(saved))
		end
		return if ok and saved then Enum.ProductPurchaseDecision.PurchaseGranted else Enum.ProductPurchaseDecision.NotProcessedYet
	end
	local gift = giftByProductId[receiptInfo.ProductId]
	if gift then
		local ok, saved = pcall(GiftService.onReceipt, player, tostring(receiptInfo.PurchaseId), gift.Id)
		if not ok then
			warn("[SHOVE OFF!] Gift receipt failed: " .. tostring(saved))
		end
		return if ok and saved then Enum.ProductPurchaseDecision.PurchaseGranted else Enum.ProductPurchaseDecision.NotProcessedYet
	end
	local pack = packByProductId[receiptInfo.ProductId]
	if not pack then
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	local ok, granted = pcall(Economy.grantPurchase, player, tostring(receiptInfo.PurchaseId), pack.Coins)
	if ok and granted then
		notify(player)
		return Enum.ProductPurchaseDecision.PurchaseGranted
	end
	return Enum.ProductPurchaseDecision.NotProcessedYet
end

function RobuxService.start()
	pcall(function()
		MarketplaceService.ProcessReceipt = handleReceipt
	end)

	-- Fires when the window closes, bought or not.
	pcall(function()
		MarketplaceService.PromptProductPurchaseFinished:Connect(function(userId, _, wasPurchased)
			local player = Players:GetPlayerByUserId(userId)
			if player then
				promptOpen[player] = nil
				if not wasPurchased then
					GiftService.clearPending(player)
				end
			end
		end)
	end)

	pcall(function()
		MarketplaceService.PromptGamePassPurchaseFinished:Connect(function(player, gamePassId, wasPurchased)
			if not wasPurchased then
				return
			end
			for _, bundle in Robux.Bundles or {} do
				if bundle.GamePassId and bundle.GamePassId ~= 0 and bundle.GamePassId == gamePassId then
					unlockBundle(player, bundle)
					notify(player)
					return
				end
			end
		end)
	end)

	local function setupPlayer(player)
		task.spawn(function()
			local ok, err = pcall(checkBundles, player)
			if not ok then
				warn("[SHOVE OFF!] Bundle check skipped for " .. player.Name .. ": " .. tostring(err))
			end
		end)
	end

	for _, player in Players:GetPlayers() do
		setupPlayer(player)
	end
	Players.PlayerAdded:Connect(setupPlayer)
	Players.PlayerRemoving:Connect(function(player)
		ownedBundles[player] = nil
		promptOpen[player] = nil
	end)
end

return RobuxService
