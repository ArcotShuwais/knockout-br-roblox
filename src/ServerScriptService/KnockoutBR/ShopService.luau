--[[
	SHOVE OFF! - ShopService (ModuleScript, server only)
	Location: ServerScriptService.KnockoutBR.ShopService

	Coin Cosmetic Shop: players spend coins earned from matches and quests on
	titles, shove trails, dash trails, and ring-out effects defined in Config.Shop.

	Every purchase and equip is validated on the server:
	  * ShopAction:FireServer("buy", itemId)
	  * ShopAction:FireServer("equip", itemId)
	  * ShopAction:FireServer("refresh")

	Owned item IDs are stored in Economy's DataStore record (shopOwned) and
	equipped items share pass.equipped so BattlePass visuals and HUD titles work
	for both Battle Pass and Shop cosmetics.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage:WaitForChild("KnockoutBR"):WaitForChild("Shared"):WaitForChild("Config"))
local BattlePass = require(script.Parent:WaitForChild("BattlePass"))
local Economy = require(script.Parent:WaitForChild("Economy"))

local Shop = Config.Shop

local ShopService = {}

local shopAction = nil -- RemoteEvent, client -> server
local shopState = nil -- RemoteEvent, server -> client
local itemsById = {} -- [itemId] = item config

local function buildCatalog()
	table.clear(itemsById)
	for _, item in (Shop and Shop.Items or {}) do
		if type(item) == "table" and type(item.Id) == "string" then
			itemsById[item.Id] = item
		end
	end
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
		equipped = pass.equipped,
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
	local item = itemsById[itemId]
	if not item then
		return
	end
	local pass = Economy.getPass(player)
	local owned = Economy.getShopOwned(player)
	if not pass or not owned then
		return
	end
	if owned[itemId] then
		return -- already owned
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
	local item = itemsById[itemId]
	if not item then
		return
	end
	local pass = Economy.getPass(player)
	local owned = Economy.getShopOwned(player)
	if not pass or not owned or not owned[itemId] then
		return -- must own item to equip it
	end

	pass.equipped[item.Type] = item.Id
	BattlePass.applyEquipped(player, item.Type)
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

	if shopAction then
		shopAction.OnServerEvent:Connect(function(player, action, itemId)
			if action == "buy" then
				pcall(handleBuy, player, itemId)
			elseif action == "equip" then
				pcall(handleEquip, player, itemId)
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
