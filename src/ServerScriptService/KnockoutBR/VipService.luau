--[[
	SHOVE OFF! - VipService (ModuleScript, server only)
	Location: ServerScriptService.KnockoutBR.VipService

	VIP Status GamePass (Config.Robux.VipGamePassId):
	  * Gold [VIP] tag over the head, visible to everyone (stacked cleanly with
	    the floating title inside PassTitleTag so nothing overlaps).
	  * Gold chat text (and [VIP] chat tag) on LegacyChatService, server-side only.
	  * Access to the roped-off VIP Lounge seats in the dead-player lobby.
	  * NO coin bonus and NO XP bonus (Premium already gives +25% coins / +20% XP).

	While VipGamePassId is 0, all VIP features stay off and the shop button shows
	"Coming soon". Ownership is checked with UserOwnsGamePassAsync, cached per
	session, and re-checked on rejoin.
]]

local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerScriptService = game:GetService("ServerScriptService")

local Config = require(ReplicatedStorage:WaitForChild("KnockoutBR"):WaitForChild("Shared"):WaitForChild("Config"))
local VIP = Config.Vip or {}
local ROBUX = Config.Robux or {}

local VipService = {}

local gameFx = nil
local vipOwned = {} -- [Player] = boolean (cached per session)
local studioVip = {} -- [Player] = boolean (Studio test override only)
local hooks = {
	refreshOverhead = function(_) end,
	refreshShop = function(_) end,
	getSeats = function()
		return {}
	end,
}

local function notify(player, text)
	if gameFx and player and player.Parent then
		gameFx:FireClient(player, {
			kind = "ActionHeld",
			action = "vip",
			text = text,
		})
	end
end

function VipService.configure(cfg)
	if type(cfg) ~= "table" then
		return
	end
	for key, fn in cfg do
		if hooks[key] ~= nil and type(fn) == "function" then
			hooks[key] = fn
		end
	end
end

-- Server-side ownership check (cached per session; false while GamePass ID is 0
-- unless explicitly overridden in Studio via setStudioVip).
function VipService.isVip(player)
	if not player then
		return false
	end
	if RunService:IsStudio() and studioVip[player] ~= nil then
		return studioVip[player] == true
	end
	if not ROBUX.VipGamePassId or ROBUX.VipGamePassId == 0 then
		return false
	end
	return vipOwned[player] == true
end

-- LegacyChatService: apply gold chat color + VIP tag server-side only.
local chatService = nil
local function getChatService()
	if chatService then
		return chatService
	end
	local runner = ServerScriptService:FindFirstChild("ChatServiceRunner") or ServerScriptService:WaitForChild("ChatServiceRunner", 5)
	if not runner then
		return nil
	end
	local mod = runner:FindFirstChild("ChatService") or runner:WaitForChild("ChatService", 5)
	if not mod then
		return nil
	end
	local ok, svc = pcall(require, mod)
	if ok and svc then
		chatService = svc
	end
	return chatService
end

local function applyChatForPlayer(player)
	if not player or not player.Parent then
		return
	end
	local svc = getChatService()
	if not svc then
		return
	end
	local speaker = svc:GetSpeaker(player.Name)
	if not speaker then
		return
	end
	if VipService.isVip(player) then
		local gold = VIP.ChatColor or Color3.fromRGB(255, 220, 95)
		local tagColor = VIP.Color or Color3.fromRGB(255, 214, 80)
		pcall(function()
			speaker:SetExtraData("ChatColor", gold)
			speaker:SetExtraData("NameColor", tagColor)
			speaker:SetExtraData("Tags", { { TagText = "VIP", TagColor = tagColor } })
		end)
	else
		pcall(function()
			speaker:SetExtraData("ChatColor", nil)
			speaker:SetExtraData("NameColor", nil)
			speaker:SetExtraData("Tags", nil)
		end)
	end
end

local function applyVipEffects(player)
	hooks.refreshOverhead(player)
	task.spawn(applyChatForPlayer, player)
	hooks.refreshShop(player)
end

-- Studio-only helper so automated tests can simulate owning/losing VIP without
-- buying a real GamePass. Does nothing on live servers.
function VipService.setStudioVip(player, owned)
	if not RunService:IsStudio() or not player then
		return
	end
	studioVip[player] = owned == true
	applyVipEffects(player)
end

function VipService.checkVip(player)
	if not player or not player.Parent then
		return
	end
	local passId = ROBUX.VipGamePassId or 0
	if passId == 0 then
		vipOwned[player] = false
		return
	end
	local ok, owns = pcall(function()
		return MarketplaceService:UserOwnsGamePassAsync(player.UserId, passId)
	end)
	if ok and player.Parent then
		vipOwned[player] = owns == true
		if owns then
			applyVipEffects(player)
		end
	end
end

function VipService.promptVip(player)
	local passId = ROBUX.VipGamePassId or 0
	if not player or passId == 0 or VipService.isVip(player) then
		return
	end
	pcall(function()
		MarketplaceService:PromptGamePassPurchase(player, passId)
	end)
end

local function ejectFromSeat(seat, homeCf, occupant, character)
	-- Defer one tick so Roblox finishes parenting SeatWeld before we destroy it,
	-- and destroy it BEFORE nudging the character so the seat never moves.
	task.wait()
	local weld = seat:FindFirstChild("SeatWeld")
	if weld then
		weld:Destroy()
	end
	occupant.Sit = false
	occupant:ChangeState(Enum.HumanoidStateType.Jumping)
	task.wait()
	if seat.Occupant == occupant then
		local lateWeld = seat:FindFirstChild("SeatWeld")
		if lateWeld then
			lateWeld:Destroy()
		end
		occupant.Sit = false
	end
	seat.CFrame = homeCf
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if root and root.Parent and (root.Position - homeCf.Position).Magnitude < 3.5 then
		root.AssemblyLinearVelocity = Vector3.zero
		root.CFrame = homeCf * CFrame.new(0, 2.6, -3.8)
	end
end

local function bindLoungeSeats()
	for _, seat in hooks.getSeats() do
		if seat:IsA("Seat") then
			local homeCf = seat.CFrame
			seat:GetPropertyChangedSignal("Occupant"):Connect(function()
				local occupant = seat.Occupant
				if not occupant then
					return
				end
				local character = occupant.Parent
				local player = character and Players:GetPlayerFromCharacter(character)
				if player and VipService.isVip(player) then
					return -- VIP players may sit freely
				end
				-- Block non-VIPs (and everyone while VipGamePassId is 0).
				task.spawn(ejectFromSeat, seat, homeCf, occupant, character)
				if player then
					local msg = if (ROBUX.VipGamePassId or 0) == 0
						then "VIP Lounge — coming soon!"
						else "VIP Lounge is for VIP members only!"
					notify(player, msg)
				end
			end)
		end
	end
end

function VipService.init(remotes)
	gameFx = remotes and remotes.GameFx or nil
end

function VipService.start()
	bindLoungeSeats()

	task.spawn(function()
		local svc = getChatService()
		if svc and svc.SpeakerAdded then
			svc.SpeakerAdded:Connect(function(speakerName)
				local player = Players:FindFirstChild(speakerName)
				if player then
					applyChatForPlayer(player)
				end
			end)
		end
	end)

	pcall(function()
		MarketplaceService.PromptGamePassPurchaseFinished:Connect(function(player, gamePassId, wasPurchased)
			local passId = ROBUX.VipGamePassId or 0
			if wasPurchased and passId ~= 0 and gamePassId == passId then
				vipOwned[player] = true
				applyVipEffects(player)
				notify(player, "VIP Status unlocked! Gold [VIP] tag, chat & lounge are yours!")
			end
		end)
	end)

	local function setupPlayer(player)
		vipOwned[player] = false
		task.spawn(function()
			VipService.checkVip(player)
		end)
	end

	for _, player in Players:GetPlayers() do
		setupPlayer(player)
	end
	Players.PlayerAdded:Connect(setupPlayer)
	Players.PlayerRemoving:Connect(function(player)
		vipOwned[player] = nil
		studioVip[player] = nil
	end)
end

return VipService
