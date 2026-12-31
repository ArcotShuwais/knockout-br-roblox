--[[
	SHOVE OFF! - BattlePass (ModuleScript, server only)
	Location: ServerScriptService.KnockoutBR.BattlePass

	Battle Pass Season 1: SHOVE OFF! (10 tiers, Free and Premium tracks).
	The tier list, XP amounts and GamePass IDs live in Config.BattlePass.

	Progress:
	  * Pass XP is granted by the server only: knockouts (ring-out credit),
	    round wins and finished quests. Bots earn nothing.
	  * The pass data (xp, premium, claimed, equipped) lives in the player's
	    Economy record and is saved in the SAME DataStore record as coins.

	Claiming:
	  * The client only asks: PassAction:FireServer("claim", tier, "Free"|"Premium").
	  * The server checks the tier is reached and, for Premium, that the player
	    owns Premium. Reward keys are "<tier>_<track>_<index>_<rewardId>", so the
	    two "coins_50" rewards (tiers 5 and 7) never clash.
	  * Coins go through Economy.addCoins. Every other reward is equipped as the
	    newest claimed reward of its Type (for example the last ShoveTrail).

	Visual rewards are light and self-contained (server-made particle bursts and
	a looping aura ring), so they show to every player and need no extra assets.

	RoundManager calls:
		BattlePass.init(remotes)          -- in RoundManager.init
		BattlePass.start()                -- in RoundManager.start (after Economy.init)
		BattlePass.addXp(player, amount, reason)
		BattlePass.onShove(fighter)
		BattlePass.onAbility(fighter, abilityId)
		BattlePass.onEliminated(fighter)
		BattlePass.onVictory(fighter)
]]

local Debris = game:GetService("Debris")
local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Config = require(ReplicatedStorage:WaitForChild("KnockoutBR"):WaitForChild("Shared"):WaitForChild("Config"))
local Economy = require(script.Parent:WaitForChild("Economy"))

local BP = Config.BattlePass

local BattlePass = {}

local passState = nil -- RemoteEvent, server -> client: { xp, claimed, premium, equipped, premiumActive }
local passAction = nil -- RemoteEvent, client -> server: ("claim", tier, track) / ("buyPremium")
local gameFx = nil -- RemoteEvent GameFx, for the "PassXp" toast
local thresholds = {} -- thresholds[tier] = total XP needed to reach that tier
local selected = {} -- [Player] = tier number shown in the panel (kept for later; unused by claims)

local AURA_COLOR = Color3.fromRGB(170, 110, 255) -- Galaxy Pulse Aura

-- ============================================================================
-- Small helpers
-- ============================================================================

local function rewardKey(tierNumber, track, index, reward)
	return string.format("%d_%s_%d_%s", tierNumber, track, index, tostring(reward.Id))
end

local function xpForTier(tierNumber)
	return thresholds[tierNumber] or math.huge
end

local function currentTier(xp)
	local reached = 0
	for number in pairs(thresholds) do
		if xp >= thresholds[number] and number > reached then
			reached = number
		end
	end
	return reached
end

-- A short-lived particle burst at a position. Visible to every player.
local function burst(position, color, size)
	local part = Instance.new("Part")
	part.Name = "PassBurst"
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.Transparency = 1
	part.Size = Vector3.new(1, 1, 1)
	part.Position = position
	local root = Workspace:FindFirstChild("KnockoutBR")
	part.Parent = root or Workspace

	local emitter = Instance.new("ParticleEmitter")
	emitter.Color = ColorSequence.new(color)
	emitter.LightEmission = 1
	emitter.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, size or 1),
		NumberSequenceKeypoint.new(1, 0),
	})
	emitter.Lifetime = NumberRange.new(0.35, 0.75)
	emitter.Speed = NumberRange.new(8, 22)
	emitter.SpreadAngle = Vector2.new(180, 180)
	emitter.Rate = 0
	emitter.Parent = part
	emitter:Emit(26)
	Debris:AddItem(part, 1.2)
end

local function findShopItem(itemType, itemId)
	local shop = Config.Shop
	if type(shop) ~= "table" or type(shop.Items) ~= "table" then
		return nil
	end
	for _, item in shop.Items do
		if item.Type == itemType and item.Id == itemId then
			return item
		end
	end
	return nil
end

local function applyOverheadTitle(player)
	local pass = Economy.getPass(player)
	local character = player.Character
	if not character then
		return
	end
	local head = character:FindFirstChild("Head") or character:FindFirstChild("HumanoidRootPart")
	if not head then
		return
	end
	local old = head:FindFirstChild("PassTitleTag")
	if old then
		old:Destroy()
	end
	local titleId = pass and pass.equipped and pass.equipped.Title
	if not titleId then
		return
	end
	local titleText = nil
	for _, tier in BP.Tiers do
		for _, list in { tier.Free, tier.Premium } do
			for _, reward in list do
				if reward.Type == "Title" and reward.Id == titleId then
					titleText = reward.Name
				end
			end
		end
	end
	if not titleText then
		local shopItem = findShopItem("Title", titleId)
		if shopItem then
			titleText = shopItem.Name
		end
	end
	if not titleText then
		return
	end

	local gui = Instance.new("BillboardGui")
	gui.Name = "PassTitleTag"
	gui.Size = UDim2.fromOffset(180, 24)
	gui.StudsOffset = Vector3.new(0, 2.7, 0)
	gui.AlwaysOnTop = false
	gui.MaxDistance = 80
	gui.Adornee = head
	gui.Parent = head

	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Size = UDim2.fromScale(1, 1)
	label.Font = Enum.Font.FredokaOne
	label.Text = titleText
	label.TextSize = 16
	label.TextColor3 = Color3.fromRGB(255, 214, 80)
	label.TextStrokeColor3 = Color3.fromRGB(18, 12, 40)
	label.TextStrokeTransparency = 0
	label.Parent = gui
end

-- Looping aura ring around the character when an Aura is equipped.
local function applyAura(player)
	local pass = Economy.getPass(player)
	local character = player.Character
	if not character then
		return
	end
	local old = character:FindFirstChild("PassAura")
	if old then
		old:Destroy()
	end
	local auraId = pass and pass.equipped and pass.equipped.Aura
	if not auraId then
		return
	end
	local root = character:FindFirstChild("HumanoidRootPart")
	if not root then
		return
	end

	local attachment = Instance.new("Attachment")
	attachment.Name = "PassAura"
	attachment.Parent = root

	local emitter = Instance.new("ParticleEmitter")
	emitter.Name = "Aura"
	emitter.Color = ColorSequence.new(AURA_COLOR)
	emitter.LightEmission = 0.85
	emitter.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.5),
		NumberSequenceKeypoint.new(0.5, 1.1),
		NumberSequenceKeypoint.new(1, 0),
	})
	emitter.Lifetime = NumberRange.new(0.6, 0.9)
	emitter.Rate = 24
	emitter.Speed = NumberRange.new(1, 2)
	emitter.SpreadAngle = Vector2.new(180, 180)
	emitter.Parent = attachment
end

-- ============================================================================
-- Poses (code-built arm and body poses on the R6/R15 rig, no assets)
-- ============================================================================

local groundPose = false -- true between rounds: equipped poses play their idle stance

local function clearPose(character)
	if not character then
		return
	end
	for _, joint in character:GetDescendants() do
		if joint:IsA("Motor6D") then
			local base = joint:GetAttribute("PoseBaseC0")
			if typeof(base) == "CFrame" then
				joint.C0 = base
			end
		end
	end
end

local function applyPoseTable(character, poseTable)
	clearPose(character)
	if not poseTable then
		return
	end
	for _, joint in character:GetDescendants() do
		if joint:IsA("Motor6D") then
			local angles = poseTable[joint.Name]
			if type(angles) == "table" then
				local base = joint:GetAttribute("PoseBaseC0")
				if typeof(base) ~= "CFrame" then
					base = joint.C0
					joint:SetAttribute("PoseBaseC0", base)
				end
				joint.C0 = base * CFrame.Angles(math.rad(angles[1] or 0), math.rad(angles[2] or 0), math.rad(angles[3] or 0))
			end
		end
	end
end

-- mode = "idle" (on the ground between rounds) or "podium" (after a win).
local function setCharacterPose(player, mode)
	local character = player and player.Character
	if not character then
		return
	end
	local pass = Economy.getPass(player)
	local poseId = pass and pass.equipped and pass.equipped.Pose
	local poses = Config.Poses
	local poseDef = poseId and type(poses) == "table" and poses[poseId] or nil
	local poseTable = poseDef and poseDef[mode] or nil
	applyPoseTable(character, poseTable)
end

local function applyIdlePose(player)
	if groundPose then
		setCharacterPose(player, "idle")
	else
		clearPose(player and player.Character)
	end
end

-- Called by RoundManager when the phase changes to or from the ground
-- (Intermission = fighters waiting on the pads, Podium/Active = not on the ground).
function BattlePass.setGroundPose(enabled)
	groundPose = enabled == true
	for _, player in Players:GetPlayers() do
		pcall(applyIdlePose, player)
	end
end

-- ============================================================================
-- State to the client
-- ============================================================================

local function sendState(player)
	local pass = Economy.getPass(player)
	if not pass or not passState then
		return
	end
	passState:FireClient(player, {
		xp = pass.xp,
		claimed = pass.claimed,
		premium = pass.premium,
		equipped = pass.equipped,
		premiumActive = BP.PremiumGamePassId ~= 0,
		premiumPrice = BP.PremiumPriceRobux,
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
			warn("[SHOVE OFF!] Pass save skipped for " .. player.Name .. ": " .. tostring(err))
		end
	end)
end

-- ============================================================================
-- XP
-- ============================================================================

function BattlePass.addXp(player, amount, reason)
	if not player then
		return
	end
	local pass = Economy.getPass(player)
	if not pass then
		return
	end
	amount = math.floor(tonumber(amount) or 0)
	if amount <= 0 then
		return
	end

	local before = currentTier(pass.xp)
	pass.xp += amount
	local after = currentTier(pass.xp)

	sendState(player)
	if gameFx then
		gameFx:FireClient(player, {
			kind = "PassXp",
			amount = amount,
			xp = pass.xp,
			reason = reason,
			tierUp = after > before and after or nil,
		})
	end
end

-- ============================================================================
-- Claiming and rewards
-- ============================================================================

local function applyReward(player, pass, reward)
	if reward.Type == "Coins" then
		Economy.addCoins(player, reward.Amount or 0, "pass")
		return
	end
	-- Already bought in the coin shop: pay its price back so the tier is never empty.
	local shopItem = findShopItem(reward.Type, reward.Id)
	local owned = Economy.getShopOwned(player)
	if shopItem and owned and owned[reward.Id] then
		Economy.addCoins(player, shopItem.Price or 0, "pass")
		return
	end
	-- Every other reward is a cosmetic / title: the newest claim is equipped.
	pass.equipped[reward.Type] = reward.Id
	if reward.Type == "Aura" then
		applyAura(player)
	elseif reward.Type == "Title" then
		applyOverheadTitle(player)
	elseif reward.Type == "Pose" then
		pcall(applyIdlePose, player)
	end
end

local function handleClaim(player, tierArg, track)
	local pass = Economy.getPass(player)
	if not pass then
		return
	end
	local tierNumber = math.floor(tonumber(tierArg) or 0)
	local tier = BP.Tiers[tierNumber]
	if not tier or (track ~= "Free" and track ~= "Premium") then
		return
	end
	if pass.xp < xpForTier(tierNumber) then
		return -- tier not reached yet
	end
	if track == "Premium" and not pass.premium then
		return -- Premium not owned (or not for sale yet)
	end

	local list = if track == "Free" then tier.Free else tier.Premium
	local changed = false
	for index, reward in list or {} do
		local key = rewardKey(tierNumber, track, index, reward)
		if not pass.claimed[key] then
			pass.claimed[key] = true
			applyReward(player, pass, reward)
			changed = true
		end
	end

	if changed then
		sendState(player)
		saveSoon(player)
	end
end

-- ============================================================================
-- Round hooks (called by RoundManager)
-- ============================================================================

function BattlePass.sendState(player)
	sendState(player)
end

function BattlePass.applyEquipped(player, itemType)
	if itemType == "Aura" then
		pcall(applyAura, player)
	elseif itemType == "Title" then
		pcall(applyOverheadTitle, player)
	elseif itemType == "Pose" then
		pcall(applyIdlePose, player)
	end
end

-- Studio-only helper so local tests can verify the Premium track unlock flow
-- while Config.BattlePass.PremiumGamePassId is still 0. Ignored in live servers.
function BattlePass.setStudioPremium(player, owned)
	if not RunService:IsStudio() then
		return false
	end
	local pass = Economy.getPass(player)
	if not pass then
		return false
	end
	pass.premium = owned == true
	sendState(player)
	return true
end

-- A player shoved: show their equipped Shove Trail / Striped Glove burst.
function BattlePass.onShove(fighter)
	local pass = fighter and fighter.player and Economy.getPass(fighter.player)
	if not pass then
		return
	end
	local root = fighter.root
	if not root or not root.Parent then
		return
	end
	local origin = root.Position + root.CFrame.LookVector * 5
	pcall(function()
		local trailId = pass.equipped.ShoveTrail
		if trailId == "trail_shove_neon_cyan" then
			burst(origin, Color3.fromRGB(60, 230, 255), 1.3)
		elseif trailId then
			local shopItem = findShopItem("ShoveTrail", trailId)
			if shopItem and shopItem.Color then
				burst(origin, shopItem.Color, 1.3)
			end
		end
		if pass.equipped.ShoveSkin == "skin_shove_striped_glove" then
			burst(origin, Color3.fromRGB(255, 90, 90), 1.0)
		end
	end)
end

-- A player used a Power Orb ability: show Dash Trail / Ability Skin bursts.
function BattlePass.onAbility(fighter, abilityId)
	local pass = fighter and fighter.player and Economy.getPass(fighter.player)
	if not pass then
		return
	end
	local root = fighter.root
	if not root or not root.Parent then
		return
	end
	local position = root.Position
	pcall(function()
		local dashTrailId = pass.equipped.DashTrail
		if dashTrailId == "trail_dash_electric_spark" and abilityId == "DashStrike" then
			burst(position, Color3.fromRGB(255, 240, 120), 1.2)
		elseif dashTrailId and abilityId == "DashStrike" then
			local shopItem = findShopItem("DashTrail", dashTrailId)
			if shopItem and shopItem.Color then
				burst(position, shopItem.Color, 1.2)
			end
		end
		local skin = pass.equipped.AbilitySkin
		if skin == "skin_dash_frostbite" and abilityId == "DashStrike" then
			burst(position, Color3.fromRGB(140, 220, 255), 1.6)
		elseif skin == "skin_slam_lava_ring" and abilityId == "GroundSlam" then
			burst(position, Color3.fromRGB(255, 120, 40), 2.2)
		end
	end)
end

-- A ring-out just happened. The ring-out effect belongs to the KNOCKER (the
-- real player who got credit), and it fires at the victim's position. When a
-- bot or nobody gets credit, the victim's own effect still shows if they are a
-- real player, so an equipped effect is never silent.
function BattlePass.onEliminated(victim, credit)
	local owner = nil
	if credit and not credit.isBot and credit.player then
		owner = credit.player
	elseif victim and not victim.isBot and victim.player then
		owner = victim.player
	end
	if not owner then
		return
	end
	local pass = Economy.getPass(owner)
	if not pass then
		return
	end
	local kind = pass.equipped.RingOutEffect
	if not kind then
		return
	end
	local root = victim and victim.root
	local position = (root and root.Parent) and root.Position or Vector3.new(0, Config.Round.FallKillY, 0)
	pcall(function()
		if kind == "ko_confetti_pop" then
			burst(position, Color3.fromRGB(255, 220, 90), 1.0)
			burst(position, Color3.fromRGB(90, 220, 255), 1.0)
		elseif kind == "ko_lightning_strike" then
			burst(position, Color3.fromRGB(255, 240, 120), 1.7)
		elseif kind == "ko_black_hole" then
			burst(position, Color3.fromRGB(150, 90, 255), 2.1)
		else
			local shopItem = findShopItem("RingOutEffect", kind)
			if shopItem and shopItem.Color then
				burst(position, shopItem.Color, 1.6)
			end
		end
	end)
end

-- The winner is on the podium: the equipped Pose plays its podium stance,
-- plus the older Victory Emote / Mic Drop effects if they are equipped.
function BattlePass.onVictory(fighter)
	local pass = fighter and fighter.player and Economy.getPass(fighter.player)
	if not pass then
		return
	end
	local root, humanoid = fighter.root, fighter.humanoid
	pcall(setCharacterPose, fighter.player, "podium")
	pcall(function()
		if pass.equipped.VictoryEmote == "emote_wave" and humanoid and humanoid.Parent then
			local animator = humanoid:FindFirstChildOfClass("Animator")
			if animator then
				local anim = Instance.new("Animation")
				anim.AnimationId = "rbxassetid://128777973" -- Roblox "Wave" emote animation
				local track = animator:LoadAnimation(anim)
				track:Play()
			end
		end
		if pass.equipped.VictoryPose == "pose_mic_drop" and root and root.Parent then
			-- Mic Drop: a white burst drops from above the winner.
			burst(root.Position + Vector3.new(0, 8, 0), Color3.fromRGB(255, 255, 255), 1.5)
		end
	end)
end

-- ============================================================================
-- Premium (GamePass) and events
-- ============================================================================

function BattlePass.checkPremium(player)
	-- Wait briefly for Economy to initialize this player's record on join
	-- (avoids missing ownership if PlayerAdded fires before Economy.onPlayerAdded).
	local deadline = os.clock() + 5
	local pass = Economy.getPass(player)
	while not pass and player.Parent and os.clock() < deadline do
		task.wait(0.1)
		pass = Economy.getPass(player)
	end
	if not pass then
		return
	end
	if BP.PremiumGamePassId == 0 then
		pass.premium = false -- not for sale yet: nobody owns Premium
		return
	end
	local ok, owns = pcall(function()
		return MarketplaceService:UserOwnsGamePassAsync(player.UserId, BP.PremiumGamePassId)
	end)
	if ok and owns and not pass.premium then
		pass.premium = true
		sendState(player)
		saveSoon(player)
	end
end

function BattlePass.init(remotes)
	passState = remotes and remotes.PassState or nil
	passAction = remotes and remotes.PassAction or nil
	gameFx = remotes and remotes.GameFx or nil

	-- Finished quests give pass XP too (Economy calls this hook).
	Economy.onQuestComplete = function(player)
		BattlePass.addXp(player, BP.XP.Quest, "quest")
	end

	if passAction then
		passAction.OnServerEvent:Connect(function(player, action, tierArg, track)
			if action == "claim" then
				pcall(handleClaim, player, tierArg, track)
			elseif action == "buyPremium" then
				if BP.PremiumGamePassId ~= 0 then
					pcall(function()
						MarketplaceService:PromptGamePassPurchase(player, BP.PremiumGamePassId)
					end)
				end
			elseif action == "refresh" then
				sendState(player)
			end
		end)
	end
end

function BattlePass.start()
	-- Total XP needed for each tier = the sum of XPRequired up to that tier.
	local sum = 0
	for _, tier in BP.Tiers do
		sum += math.floor(tier.XPRequired or 0)
		thresholds[tier.Tier] = sum
	end

	local function setupPlayer(player)
		selected[player] = 1
		player.CharacterAdded:Connect(function()
			task.wait(0.3)
			pcall(applyAura, player)
			pcall(applyOverheadTitle, player)
			pcall(applyIdlePose, player)
		end)
		task.spawn(function()
			BattlePass.checkPremium(player)
			-- The DataStore load is async: send the state now and once more after it lands.
			sendState(player)
			task.delay(1.5, function()
				if player.Parent then
					sendState(player)
					pcall(applyAura, player)
					pcall(applyOverheadTitle, player)
					pcall(applyIdlePose, player)
				end
			end)
			task.delay(4, function()
				if player.Parent then
					sendState(player)
					pcall(applyAura, player)
					pcall(applyOverheadTitle, player)
					pcall(applyIdlePose, player)
				end
			end)
		end)
	end

	for _, player in Players:GetPlayers() do
		setupPlayer(player)
	end
	Players.PlayerAdded:Connect(setupPlayer)

	Players.PlayerRemoving:Connect(function(player)
		selected[player] = nil
	end)

	-- The purchase just finished in the Roblox prompt: unlock Premium.
	pcall(function()
		MarketplaceService.PromptGamePassPurchaseFinished:Connect(function(player, gamePassId, wasPurchased)
			if wasPurchased and BP.PremiumGamePassId ~= 0 and gamePassId == BP.PremiumGamePassId then
				local pass = Economy.getPass(player)
				if pass then
					pass.premium = true
					sendState(player)
					saveSoon(player)
				end
			end
		end)
	end)
end

return BattlePass
