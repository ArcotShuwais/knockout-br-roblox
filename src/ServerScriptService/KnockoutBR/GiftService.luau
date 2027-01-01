--[[
	SHOVE OFF! - GiftService (ModuleScript, server only)
	Location: ServerScriptService.KnockoutBR.GiftService

	Gifting (Config.Robux.Gifts): four repeatable Developer Products that grant
	the Premium Pass or a Bundle to another player via saved grants (Roblox does
	not allow granting a GamePass to another account).

	Flow:
	  1. Buyer picks a gift and an eligible player in the server (cannot pick
	     self, cannot pick someone who already owns it).
	  2. If the buyer already has a saved gift of that kind (heldGifts), it is
	     sent immediately without opening a purchase prompt.
	  3. Otherwise RobuxService opens PromptProductPurchase(buyer, gift.ProductId).
	  4. On ProcessReceipt, the receiver's gift is saved FIRST (idempotent via
	     "gift:" .. purchaseId in their receipts), then the buyer's receipt is
	     saved. The receiver gets a banner "<BUYER> gifted you the <NAME>!" and
	     the buyer gets a confirmation banner.
	  5. Fallback when no target was picked, the target left before the receipt
	     arrived, or the target already owns it: the gift is saved on the buyer's
	     record (heldGifts) and the receipt returns PurchaseGranted so Robux is
	     never eaten or left pending. The buyer can send it later for free.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage:WaitForChild("KnockoutBR"):WaitForChild("Shared"):WaitForChild("Config"))
local BattlePass = require(script.Parent:WaitForChild("BattlePass"))
local Economy = require(script.Parent:WaitForChild("Economy"))

local GiftService = {}

local gameFx = nil -- RemoteEvent GameFx, set by init
local hooks = {
	hasBundle = function(_, _)
		return false
	end,
	onBundleGranted = function(_, _) end,
	refreshShop = function(_) end,
}

local giftById = {}
local bundleById = {}
local pendingGift = {} -- [buyer Player] = { giftId = string, targetUserId = number }

for _, gift in (Config.Robux and Config.Robux.Gifts or {}) do
	giftById[gift.Id] = gift
end
for _, bundle in (Config.Robux and Config.Robux.Bundles or {}) do
	bundleById[bundle.Id] = bundle
end

local function banner(player, giftId, text)
	if gameFx and player and player.Parent then
		gameFx:FireClient(player, {
			kind = "ActionHeld",
			action = giftId,
			text = text,
		})
	end
end

function GiftService.configure(cfg)
	if type(cfg) ~= "table" then
		return
	end
	for key, fn in cfg do
		if hooks[key] ~= nil and type(fn) == "function" then
			hooks[key] = fn
		end
	end
end

function GiftService.init(remotes)
	gameFx = remotes and remotes.GameFx or nil
	Players.PlayerRemoving:Connect(function(player)
		pendingGift[player] = nil
	end)
end

-- Does this player already own what this gift grants (via GamePass OR gift)?
function GiftService.playerHasGift(userId, gift)
	if type(userId) ~= "number" or not gift then
		return false
	end
	if gift.Kind == "premium" then
		return BattlePass.HasPremium(userId)
	elseif gift.Kind == "bundle" and gift.BundleId then
		return hooks.hasBundle(userId, gift.BundleId)
	end
	return false
end

-- Send the list of other players in this server with their ownership status.
function GiftService.sendPlayerList(buyer, giftId)
	local gift = giftById[giftId]
	if not buyer or not gift or not gameFx then
		return
	end
	local list = {}
	for _, other in Players:GetPlayers() do
		if other ~= buyer then
			table.insert(list, {
				userId = other.UserId,
				name = other.Name,
				displayName = other.DisplayName,
				hasIt = GiftService.playerHasGift(other.UserId, gift),
			})
		end
	end
	table.sort(list, function(a, b)
		if a.hasIt ~= b.hasIt then
			return not a.hasIt
		end
		return a.displayName:lower() < b.displayName:lower()
	end)
	local heldCounts = Economy.getHeldGiftCounts(buyer)
	gameFx:FireClient(buyer, {
		kind = "GiftList",
		giftId = giftId,
		title = gift.Name,
		held = heldCounts[giftId] or 0,
		players = list,
	})
end

function GiftService.getHeldCounts(player)
	return Economy.getHeldGiftCounts(player)
end

function GiftService.clearPending(player)
	pendingGift[player] = nil
end

local function notifyDelivered(buyer, receiver, gift)
	if gift.Kind == "premium" then
		BattlePass.sendState(receiver)
	elseif gift.Kind == "bundle" and gift.BundleId then
		hooks.onBundleGranted(receiver, gift.BundleId)
	end
	hooks.refreshShop(receiver)
	if buyer and buyer.Parent then
		hooks.refreshShop(buyer)
	end
	local buyerName = buyer and buyer.DisplayName or "Someone"
	local receiverName = receiver and receiver.DisplayName or "your friend"
	banner(receiver, gift.Id, string.format("%s gifted you the %s!", buyerName, gift.Name))
	banner(buyer, gift.Id, string.format("Sent %s to %s!", gift.Name, receiverName))
end

-- Try sending a held gift the buyer already paid for earlier. Returns true if handled.
function GiftService.trySendHeld(buyer, giftId, targetUserId)
	local gift = giftById[giftId]
	if not buyer or not gift then
		return false
	end
	local held = nil
	for _, entry in Economy.getHeldGifts(buyer) do
		if entry.action == giftId then
			held = entry
			break
		end
	end
	if not held then
		return false
	end
	if type(targetUserId) ~= "number" or targetUserId == buyer.UserId then
		banner(buyer, giftId, "You cannot gift to yourself!")
		return true
	end
	local target = Players:GetPlayerByUserId(targetUserId)
	if not target or not target.Parent then
		banner(buyer, giftId, "That player left the server.")
		return true
	end
	if GiftService.playerHasGift(target.UserId, gift) then
		banner(buyer, giftId, target.DisplayName .. " already has it!")
		return true
	end
	local bundleDef = if gift.BundleId then bundleById[gift.BundleId] else nil
	local granted = Economy.grantGift(target, held.id, gift, bundleDef)
	if not granted then
		banner(buyer, giftId, "Could not deliver right now. Try again!")
		return true
	end
	Economy.takeHeldGift(buyer, held.id)
	notifyDelivered(buyer, target, gift)
	return true
end

-- Validate a gift target before opening PromptProductPurchase.
-- Returns true when RobuxService should open the purchase prompt.
function GiftService.preparePurchase(buyer, giftId, targetUserId)
	local gift = giftById[giftId]
	if not buyer or not gift then
		return false
	end
	if not gift.ProductId or gift.ProductId == 0 then
		return false
	end
	if type(targetUserId) ~= "number" or targetUserId == buyer.UserId then
		banner(buyer, giftId, "You cannot gift to yourself!")
		return false
	end
	local target = Players:GetPlayerByUserId(targetUserId)
	if not target or not target.Parent then
		banner(buyer, giftId, "That player left the server.")
		return false
	end
	if GiftService.playerHasGift(target.UserId, gift) then
		banner(buyer, giftId, target.DisplayName .. " already has it!")
		return false
	end
	pendingGift[buyer] = { giftId = giftId, targetUserId = targetUserId }
	return true
end

-- Handle a paid Developer Product receipt for a gift.
-- Returns true only when durably saved so RobuxService answers PurchaseGranted. Yields.
function GiftService.onReceipt(buyer, purchaseId, giftId)
	local gift = giftById[giftId]
	if not buyer or not gift then
		return false
	end
	if Economy.hasReceipt(buyer, purchaseId) then
		pendingGift[buyer] = nil
		return true -- never grant twice for one receipt
	end

	local pending = pendingGift[buyer]
	local targetUserId = if pending and pending.giftId == giftId then pending.targetUserId else nil
	local target = if targetUserId and targetUserId ~= buyer.UserId then Players:GetPlayerByUserId(targetUserId) else nil

	if target and target.Parent and not GiftService.playerHasGift(target.UserId, gift) then
		local bundleDef = if gift.BundleId then bundleById[gift.BundleId] else nil
		local granted = Economy.grantGift(target, purchaseId, gift, bundleDef)
		if not granted then
			return false -- retry later; nothing recorded on buyer yet
		end
		if not Economy.recordReceipt(buyer, purchaseId) then
			return false -- receiver gift is already idempotent via "gift:" .. purchaseId
		end
		pendingGift[buyer] = nil
		notifyDelivered(buyer, target, gift)
		return true
	end

	-- Fallback: no target picked, target left, self, or target already owns it.
	-- Save the gift on the buyer's record so they can send it later for free, and
	-- never leave the receipt pending.
	local heldResult = Economy.holdGift(buyer, purchaseId, giftId)
	if heldResult == false then
		return false
	end
	pendingGift[buyer] = nil
	if heldResult == "new" then
		hooks.refreshShop(buyer)
		banner(buyer, giftId, string.format("%s saved! Pick someone in Gifts to send it.", gift.Name))
	end
	return true
end

return GiftService
