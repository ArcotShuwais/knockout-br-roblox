--[[
	SHOVE OFF! - ShopService (ModuleScript, server only)
	Location: ServerScriptService.KnockoutBR.ShopService

	Coin Cosmetic Shop, unified Equip/Unequip service and Robux prompts:
	  * ShopAction:FireServer("buy", itemId)       -- buy a Config.Shop item with coins
	  * ShopAction:FireServer("equip", itemId)     -- equip any owned cosmetic (Shop, Pass, bundle or pose)
	  * ShopAction:FireServer("unequip", itemType) -- clear the equipped cosmetic for one Type
	  * ShopAction:FireServer("buyBundle", id)     -- open the GamePass prompt for a bundle
	  * ShopAction:FireServer("buyCoins", id)      -- open the Developer Product prompt for a coin pack
	  * ShopAction:FireServer("buyAction", id)     -- open the Developer Product prompt for a Chaos Action
	  * ShopAction:FireServer("buyBoost", id)      -- open the Developer Product prompt for a Boost
	  * ShopAction:FireServer("giftList", giftId)  -- send list of players eligible for a gift
	  * ShopAction:FireServer("buyGift", giftId, targetUserId) -- send a held gift or open the purchase prompt
	  * ShopAction:FireServer("buyVip")            -- open the GamePass prompt for VIP Status
	  * ShopAction:FireServer("refresh")           -- send current ShopState

	Owned shop item IDs live in Economy's DataStore record (shopOwned), Battle Pass
	claims live in pass.claimed, and equipped items share pass.equipped so all HUD
titles, overhead tags, trails, poses, auras, and ring-out effects stay in sync.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage:WaitForChild("KnockoutBR"):WaitForChild("Shared"):WaitForChild("Config"))
local BattlePass = require(script.Parent:WaitForChild("BattlePass"))
local Economy = require(script.Parent:WaitForChild("Economy"))
local GiftService = require(script.Parent:WaitForChild("GiftService"))
local RobuxService = require(script.Parent:WaitForChild("RobuxService"))
local VipService = require(script.Parent:WaitForChild("VipService"))

local Shop = Config.Shop
local BP = Config.BattlePass

local ShopService = {}

local shopAction = nil -- RemoteEvent, client -> server
local shopState = nil -- RemoteEvent, server -> client
local shopItemsById = {} -- [itemId] = Config.Shop item (buyable)
local allCosmeticsById = {} -- [itemId] = { Id, Type, Name, Source } (Shop + BattlePass)
local allowedTypes = {} -- [Type] = true

local function buildCatalog()
	table.clear(shopItemsById)
	table.clear(allCosmeticsById)
	table.clear(allowedTypes)

	for _, item in (Shop and Shop.Items or {}) do
		if type(item) == "table" and type(item.Id) == "string" and type(item.Type) == "string" then
			shopItemsById[item.Id] = item
			allCosmeticsById[item.Id] = {
				Id = item.Id,
				Type = item.Type,
				Name = item.Name,
				Source = "Shop",
			}
			allowedTypes[item.Type] = true
		end
	end

	for _, tier in (BP and BP.Tiers or {}) do
		for _, track in { "Free", "Premium" } do
			for _, reward in tier[track] or {} do
				if type(reward) == "table" and reward.Type ~= "Coins" and type(reward.Id) == "string" and type(reward.Type) == "string" then
					if not allCosmeticsById[reward.Id] then
						allCosmeticsById[reward.Id] = {
							Id = reward.Id,
							Type = reward.Type,
							Name = reward.Name,
							Source = "Pass",
						}
					end
					allowedTypes[reward.Type] = true
				end
			end
		end
	end

	-- Cosmetics unlocked by Robux bundles (they land in shopOwned like a purchase).
	for _, bundle in (Config.Robux and Config.Robux.Bundles or {}) do
		for _, item in bundle.Items or {} do
			if type(item) == "table" and type(item.Id) == "string" and type(item.Type) == "string" then
				if not allCosmeticsById[item.Id] then
					allCosmeticsById[item.Id] = {
						Id = item.Id,
						Type = item.Type,
						Name = item.Name,
						Source = "Bundle",
					}
				end
				allowedTypes[item.Type] = true
			end
		end
	end
end

-- True if the player owns this cosmetic from either the Shop or a claimed Battle Pass reward.
local function playerOwnsCosmetic(pass, owned, itemId)
	if owned and owned[itemId] == true then
		return true
	end
	if pass and type(pass.claimed) == "table" then
		local suffix = "_" .. itemId
		for key, value in pass.claimed do
			if value == true and type(key) == "string" then
				if string.sub(key, -#suffix) == suffix then
					return true
				end
			end
		end
	end
	return false
end

local function sendState(player)
	local pass = Economy.getPass(player)
	local owned = Economy.getShopOwned(player)
	if not pass or not owned or not shopState then
		return
	end
	shopState:FireClient(player, {
		coins = Economy.getCoins(player),
		owned = owned,
		passClaimed = pass.claimed,
		equipped = pass.equipped,
		bundlesOwned = RobuxService.getOwnedBundles(player),
		heldGifts = GiftService.getHeldCounts(player),
		vipOwned = VipService.isVip(player),
		vipActive = (Config.Robux and Config.Robux.VipGamePassId or 0) ~= 0,
	})
end

local pendingSaves = {} -- [Player] = true while a debounced save is waiting

local function saveSoon(player)
	if pendingSaves[player] then
		return
	end
	pendingSaves[player] = true
	task.delay(2, function()
		pendingSaves[player] = nil
		if not player.Parent then
			return
		end
		local ok, err = pcall(Economy.savePlayer, player, true)
		if not ok then
			warn("[SHOVE OFF!] Shop save skipped for " .. player.Name .. ": " .. tostring(err))
		end
	end)
end

local function handleBuy(player, itemId)
	if type(itemId) ~= "string" then
		return
	end
	local item = shopItemsById[itemId]
	if not item then
		return
	end
	local pass = Economy.getPass(player)
	local owned = Economy.getShopOwned(player)
	if not pass or not owned then
		return
	end
	if playerOwnsCosmetic(pass, owned, itemId) then
		return -- already owned (bought, or claimed from the Battle Pass)
	end
	local price = math.max(0, math.floor(tonumber(item.Price) or 0))
	if not Economy.spendCoins(player, price) then
		return -- not enough coins
	end

	owned[itemId] = true
	pass.equipped[item.Type] = item.Id
	BattlePass.applyEquipped(player, item.Type)
	sendState(player)
	BattlePass.sendState(player)
	saveSoon(player)
end

local function handleEquip(player, itemId)
	if type(itemId) ~= "string" then
		return
	end
	local meta = allCosmeticsById[itemId]
	if not meta then
		return
	end
	local pass = Economy.getPass(player)
	local owned = Economy.getShopOwned(player)
	if not pass or not owned or not playerOwnsCosmetic(pass, owned, itemId) then
		return -- must own item via Shop or claimed Battle Pass tier
	end

	pass.equipped[meta.Type] = meta.Id
	BattlePass.applyEquipped(player, meta.Type)
	sendState(player)
	BattlePass.sendState(player)
	saveSoon(player)
end

local function handleUnequip(player, itemType)
	if type(itemType) ~= "string" or not allowedTypes[itemType] then
		return
	end
	local pass = Economy.getPass(player)
	if not pass then
		return
	end
	if pass.equipped[itemType] == nil then
		return
	end

	pass.equipped[itemType] = nil
	BattlePass.applyEquipped(player, itemType)
	sendState(player)
	BattlePass.sendState(player)
	saveSoon(player)
end

function ShopService.sendState(player)
	sendState(player)
end

function ShopService.init(remotes)
	buildCatalog()
	shopAction = remotes and remotes.ShopAction or nil
	shopState = remotes and remotes.ShopState or nil

	-- RobuxService tells the shop when a bundle turns owned or coins arrive.
	RobuxService.onChange = function(player)
		sendState(player)
	end

	if shopAction then
		shopAction.OnServerEvent:Connect(function(player, action, arg, arg2)
			if action == "buy" then
				pcall(handleBuy, player, arg)
			elseif action == "equip" then
				pcall(handleEquip, player, arg)
			elseif action == "unequip" then
				pcall(handleUnequip, player, arg)
			elseif action == "buyBundle" then
				if type(arg) == "string" then
					pcall(RobuxService.promptBundle, player, arg)
				end
			elseif action == "buyCoins" then
				if type(arg) == "string" then
					pcall(RobuxService.promptCoinPack, player, arg)
				end
			elseif action == "buyAction" then
				-- Only opens the Roblox prompt. The effect runs from the paid receipt.
				if type(arg) == "string" then
					pcall(RobuxService.promptAction, player, arg)
				end
			elseif action == "buyBoost" then
				-- Only opens the Roblox prompt, like buyAction.
				if type(arg) == "string" then
					pcall(RobuxService.promptBoost, player, arg)
				end
			elseif action == "giftList" then
				if type(arg) == "string" then
					pcall(GiftService.sendPlayerList, player, arg)
				end
			elseif action == "buyGift" then
				if type(arg) == "string" then
					pcall(RobuxService.promptGift, player, arg, arg2)
				end
			elseif action == "buyVip" then
				pcall(VipService.promptVip, player)
			elseif action == "refresh" then
				sendState(player)
			end
		end)
	end
end

function ShopService.start()
	local function setupPlayer(player)
		task.spawn(function()
			sendState(player)
			task.delay(1.5, function()
				if player.Parent then
					sendState(player)
				end
			end)
			task.delay(4, function()
				if player.Parent then
					sendState(player)
				end
			end)
		end)
	end

	for _, player in Players:GetPlayers() do
		setupPlayer(player)
	end
	Players.PlayerAdded:Connect(setupPlayer)
end

return ShopService
