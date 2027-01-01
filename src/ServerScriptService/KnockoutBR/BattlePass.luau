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
-- Total XP needed for each tier = the sum of XPRequired up to that tier.
do
	local sum = 0
	for _, tier in BP.Tiers do
		sum += math.floor(tier.XPRequired or 0)
		thresholds[tier.Tier] = sum
	end
end
local selected = {} -- [Player] = tier number shown in the panel (kept for later; unused by claims)
local isVipFn = function(_)
	return false
end

function BattlePass.setVipCheck(fn)
	if type(fn) == "function" then
		isVipFn = fn
	end
end

-- Overhead title colours { top, bottom, outline, optional lower edge accent }, matching each title's logo.
local TITLE_STYLES = {
	default = { Color3.fromRGB(255, 236, 150), Color3.fromRGB(255, 196, 60), Color3.fromRGB(18, 12, 40) },
	title_rookie = { Color3.fromRGB(255, 214, 178), Color3.fromRGB(214, 138, 92), Color3.fromRGB(50, 26, 14) },
	title_unstoppable = { Color3.fromRGB(255, 206, 84), Color3.fromRGB(255, 110, 24), Color3.fromRGB(44, 16, 8) },
	title_ring_king = { Color3.fromRGB(255, 240, 150), Color3.fromRGB(240, 172, 32), Color3.fromRGB(66, 24, 110) },
	title_brawler = { Color3.fromRGB(250, 252, 255), Color3.fromRGB(158, 168, 182), Color3.fromRGB(34, 37, 45), Color3.fromRGB(255, 112, 24) }, -- steel, hot orange lower edge
	title_gilded_legend = { Color3.fromRGB(255, 255, 225), Color3.fromRGB(255, 190, 20), Color3.fromRGB(96, 54, 0) },
}

local RING_OUT_FX_HEIGHT = 7 -- studs above the floor where ring-out effects play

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

-- Studs from the root up to where the title sits: above the head and above
-- any tall hat or accessory (capped so a huge one cannot push it off screen).
local function titleHeight(root, head)
	local headTop = root.CFrame:PointToObjectSpace(head.Position).Y + 1.7
	local top = headTop
	for _, accessory in root.Parent:GetChildren() do
		local handle = accessory:IsA("Accessory") and accessory:FindFirstChild("Handle")
		if handle and handle:IsA("BasePart") then
			local cframe, half = root.CFrame:ToObjectSpace(handle.CFrame), handle.Size / 2
			local reach = math.abs(cframe.RightVector.Y) * half.X + math.abs(cframe.UpVector.Y) * half.Y + math.abs(cframe.LookVector.Y) * half.Z
			top = math.max(top, cframe.Y + reach + 0.3)
		end
	end
	return math.min(top, headTop + 4)
end

local function applyOverheadTitle(player)
	local pass = Economy.getPass(player)
	local character = player.Character
	if not character then
		return
	end
	local head = character:FindFirstChild("Head") or character:WaitForChild("Head", 3) or character:FindFirstChild("HumanoidRootPart")
	if not head then
		return
	end
	local old = head:FindFirstChild("PassTitleTag")
	if old then
		old:Destroy()
	end
	local titleId = pass and pass.equipped and pass.equipped.Title
	local isVip = isVipFn(player)
	local titleText = nil
	if titleId then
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
	end
	if not titleText and not isVip then
		return
	end

	-- Titles with an uploaded logo show that badge above the name.
	-- VIP stacks a crisp gold [VIP] tag cleanly above the badge/title so nothing overlaps.
	local logo = titleText and Config.ItemIcons and Config.ItemIcons[titleId]
	local style = (titleText and TITLE_STYLES[titleId]) or TITLE_STYLES.default
	local vipHeight = if isVip then 22 else 0
	local titleHeightPx = if titleText then (if logo then 74 else 26) else 0

	local gui = Instance.new("BillboardGui")
	gui.Name = "PassTitleTag"
	gui.Size = UDim2.fromOffset(180, vipHeight + titleHeightPx)
	gui.SizeOffset = Vector2.new(0, 0.5) -- grows upward, never over the face
	-- Hung from the root, which stays upright, so a bow never swings it into the face.
	local root = character:FindFirstChild("HumanoidRootPart")
	gui.StudsOffsetWorldSpace = Vector3.new(0, if root then titleHeight(root, head) else 1.7, 0)
	gui.AlwaysOnTop = false
	gui.MaxDistance = 180
	gui.LightInfluence = 0
	gui.ResetOnSpawn = false
	gui.Adornee = root or head

	if isVip then
		local vipCfg = Config.Vip or {}
		local vipLabel = Instance.new("TextLabel")
		vipLabel.Name = "VipTag"
		vipLabel.BackgroundTransparency = 1
		vipLabel.AnchorPoint = Vector2.new(0.5, 0)
		vipLabel.Position = UDim2.fromScale(0.5, 0)
		vipLabel.Size = UDim2.new(1, 0, 0, 20)
		vipLabel.Font = Enum.Font.FredokaOne
		vipLabel.Text = vipCfg.TagText or "[VIP]"
		vipLabel.TextSize = 15
		vipLabel.TextColor3 = vipCfg.Color or Color3.fromRGB(255, 214, 80)
		vipLabel.Parent = gui
		local vipStroke = Instance.new("UIStroke")
		vipStroke.Color = vipCfg.OutlineColor or Color3.fromRGB(22, 14, 4)
		vipStroke.Thickness = 2
		vipStroke.Parent = vipLabel
	end

	if titleText then
		if logo then
			local badge = Instance.new("ImageLabel")
			badge.Name = "Badge"
			badge.BackgroundTransparency = 1
			badge.AnchorPoint = Vector2.new(0.5, 0)
			badge.Position = UDim2.new(0.5, 0, 0, vipHeight)
			badge.Size = UDim2.fromOffset(52, 50)
			badge.ScaleType = Enum.ScaleType.Fit
			badge.Image = logo
			badge.Parent = gui
		end

		local label = Instance.new("TextLabel")
		label.Name = "Title"
		label.BackgroundTransparency = 1
		label.AnchorPoint = Vector2.new(0.5, 1)
		label.Position = UDim2.fromScale(0.5, 1)
		label.Size = UDim2.new(1, 0, 0, 24)
		label.Font = Enum.Font.FredokaOne
		label.Text = titleText
		label.TextSize = 19
		label.TextColor3 = Color3.new(1, 1, 1)
		label.Parent = gui
		local gradient = Instance.new("UIGradient")
		gradient.Color = if style[4]
			then ColorSequence.new({
				ColorSequenceKeypoint.new(0, style[1]),
				ColorSequenceKeypoint.new(0.6, style[2]),
				ColorSequenceKeypoint.new(0.68, style[4]),
				ColorSequenceKeypoint.new(1, style[4]),
			})
			else ColorSequence.new(style[1], style[2])
		gradient.Rotation = 90
		gradient.Parent = label
		local stroke = Instance.new("UIStroke")
		stroke.Color = style[3]
		stroke.Thickness = 2
		stroke.Parent = label
	end
	gui.Parent = head
end

function BattlePass.refreshOverhead(player)
	pcall(applyOverheadTitle, player)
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

-- The character attribute tells every client which pose to draw
-- (see PoseClient.client.luau). No attribute = normal animations.
local function clearPose(character)
	if character then
		character:SetAttribute("Pose", nil)
	end
end

-- mode = "idle" (drawn while standing still) or "podium" (after a win).
local function setCharacterPose(player, mode)
	local character = player and player.Character
	if not character then
		return
	end
	local pass = Economy.getPass(player)
	local poseId = pass and pass.equipped and pass.equipped.Pose
	if poseId and type(Config.Poses) == "table" and Config.Poses[poseId] then
		character:SetAttribute("Pose", poseId .. "/" .. mode)
	else
		clearPose(character)
	end
end

-- Keeps the podium pose if the winner changes items while standing on it.
local function applyPose(player)
	local character = player and player.Character
	local current = character and character:GetAttribute("Pose")
	local onPodium = type(current) == "string" and string.sub(current, -7) == "/podium"
	setCharacterPose(player, if onPodium then "podium" else "idle")
end

-- New round: everyone's stance goes back to idle (called by RoundManager).
function BattlePass.resetPoses()
	for _, player in Players:GetPlayers() do
		pcall(setCharacterPose, player, "idle")
	end
end

-- ============================================================================
-- State to the client
-- ============================================================================

-- Single source of truth for Premium ownership (GamePass OR saved gift).
function BattlePass.HasPremium(userId)
	return Economy.hasPremium(userId)
end

local function sendState(player)
	local pass = Economy.getPass(player)
	if not pass or not passState then
		return
	end
	passState:FireClient(player, {
		xp = pass.xp,
		claimed = pass.claimed,
		premium = Economy.hasPremium(player.UserId),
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
	-- Permanent Premium perk: +XpMultiplier pass XP from every source.
	local xpMult = tonumber(BP.PremiumPerks and BP.PremiumPerks.XpMultiplier) or 1
	if Economy.hasPremium(player.UserId) and xpMult ~= 1 then
		amount = math.round(amount * xpMult)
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

function BattlePass.getTier(player)
	local pass = Economy.getPass(player)
	return if pass then currentTier(pass.xp) else 0
end

function BattlePass.canSkipTier(player)
	local pass = Economy.getPass(player)
	return pass ~= nil and thresholds[currentTier(pass.xp) + 1] ~= nil
end

-- Skip 1 Battle Pass Tier (BoostService): add the XP of the next tier, without the
-- Premium bonus, so the progress inside the tier stays and exactly one tier is
-- reached. Claims and Premium are not touched. Returns an undo function, or nil at
-- the top tier. Does not save or yield.
function BattlePass.skipTier(pass)
	local tier = currentTier(pass.xp)
	local goal = thresholds[tier + 1]
	if not goal then
		return nil
	end
	local amount = goal - (thresholds[tier] or 0)
	local afterThat = thresholds[tier + 2]
	if afterThat then
		amount = math.min(amount, afterThat - 1 - pass.xp) -- never two tiers
	end
	pass.xp += amount
	return function()
		pass.xp -= amount
	end
end

-- Skip All Tiers (BoostService): add exactly the XP needed to reach the top
-- tier, without the Premium bonus. Claims and Premium are never touched.
-- Returns an undo function, or nil when already at the top tier.
function BattlePass.skipAllTiers(pass)
	local top = #BP.Tiers
	local goal = thresholds[top]
	if not goal or pass.xp >= goal then
		return nil
	end
	local amount = goal - pass.xp
	pass.xp += amount
	return function()
		pass.xp -= amount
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
	-- Already owned (an old shop purchase or a bundle): pay the fixed coins instead.
	local duplicateCoins = BP.DuplicateCoins and BP.DuplicateCoins[reward.Id]
	local owned = Economy.getShopOwned(player)
	if duplicateCoins and owned and owned[reward.Id] then
		Economy.addCoins(player, duplicateCoins, "pass")
		return
	end
	-- Every other reward is a cosmetic / title: the newest claim is equipped.
	pass.equipped[reward.Type] = reward.Id
	if reward.Type == "Aura" then
		applyAura(player)
	elseif reward.Type == "Title" then
		applyOverheadTitle(player)
	elseif reward.Type == "Pose" then
		pcall(applyPose, player)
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
	if track == "Premium" and not Economy.hasPremium(player.UserId) then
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
		pcall(applyPose, player)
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

-- Ask every client to draw a cosmetic (see CosmeticFx.client.luau).
local function showCosmetic(itemId, position, direction, character)
	if itemId and gameFx then
		gameFx:FireAllClients({
			kind = "Cosmetic",
			id = itemId,
			position = position,
			direction = direction,
			character = character,
		})
	end
end

-- A player shoved: show their equipped Shove Trail / Striped Glove burst.
function BattlePass.onShove(fighter)
	local pass = fighter and fighter.player and Economy.getPass(fighter.player)
	local root = fighter and fighter.root
	if not pass or not root or not root.Parent then
		return
	end
	local look = root.CFrame.LookVector
	showCosmetic(pass.equipped.ShoveTrail, root.Position, look, fighter.character)
	if pass.equipped.ShoveSkin == "skin_shove_striped_glove" then
		burst(root.Position + look * 5, Color3.fromRGB(255, 90, 90), 1.0)
	end
end

-- A player used a Power Orb ability: show Dash Trail / Ability Skin visuals.
function BattlePass.onAbility(fighter, abilityId)
	local pass = fighter and fighter.player and Economy.getPass(fighter.player)
	local root = fighter and fighter.root
	if not pass or not root or not root.Parent then
		return
	end
	if abilityId == "DashStrike" then
		showCosmetic(pass.equipped.DashTrail, root.Position, fighter.abilityAim or root.CFrame.LookVector, fighter.character)
	end
	local skin = pass.equipped.AbilitySkin
	if skin == "skin_dash_frostbite" and abilityId == "DashStrike" then
		burst(root.Position, Color3.fromRGB(140, 220, 255), 1.6)
	elseif skin == "skin_slam_lava_ring" and abilityId == "GroundSlam" then
		burst(root.Position, Color3.fromRGB(255, 120, 40), 2.2)
	end
end

-- A ring-out just happened. The ring-out effect belongs to the KNOCKER (the
-- real player who got credit), and it plays where the victim went out. When a
-- bot or nobody gets credit, the victim's own effect still shows if they are a
-- real player, so an equipped effect is never silent.
function BattlePass.onEliminated(victim, credit)
	local owner = nil
	if credit and not credit.isBot and credit.player then
		owner = credit.player
	elseif victim and not victim.isBot and victim.player then
		owner = victim.player
	end
	local pass = owner and Economy.getPass(owner)
	if not pass then
		return
	end
	local root = victim and victim.root
	local center = Config.Arena.Center
	local position = if root and root.Parent then root.Position else center
	-- The victim counts as out far below the floor; lift the effect back up to
	-- arena height so the players still fighting can see it.
	position = Vector3.new(position.X, math.max(position.Y, center.Y + RING_OUT_FX_HEIGHT), position.Z)
	showCosmetic(pass.equipped.RingOutEffect, position)
end

-- The winner is on the podium: the equipped Pose plays its podium stance,
-- plus the older Victory Emote / Mic Drop effects if they are equipped.
function BattlePass.onVictory(fighter)
	local pass = fighter and fighter.player and Economy.getPass(fighter.player)
	if not pass then
		return
	end
	local root, humanoid = fighter.root, fighter.humanoid
	pcall(applyOverheadTitle, fighter.player)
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
		pass.premium = Economy.hasGiftedPremium(player) -- never wipe a gifted Premium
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
	Economy.onQuestComplete = function(player, quest)
		local xp = if quest and tonumber(quest.xp) then math.floor(quest.xp) else BP.XP.Quest
		BattlePass.addXp(player, xp, "quest")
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
	local function setupPlayer(player)
		selected[player] = 1
		player.CharacterAdded:Connect(function()
			task.wait(0.3)
			pcall(applyAura, player)
			pcall(applyOverheadTitle, player)
			pcall(applyPose, player)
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
					pcall(applyPose, player)
				end
			end)
			task.delay(4, function()
				if player.Parent then
					sendState(player)
					pcall(applyAura, player)
					pcall(applyOverheadTitle, player)
					pcall(applyPose, player)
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
