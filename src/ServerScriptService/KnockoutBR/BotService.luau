--[[
	SHOVE OFF! - BotService (ModuleScript)
	Location: ServerScriptService.KnockoutBR.BotService

	Bots fill the empty fighter slots so a round always has 12 fighters.
	Each bot gets a random name and a random look (skin, shirt, trousers, size).

	Bot brain (runs 10 times a second while a round is active):
	  1. If a rival is close, chase them. When close enough, face them and
	     shove after a random reaction delay.
	  2. If nobody is close, walk between safe spots near the middle.
	  3. If the bot is near a ring that is about to fall, run for the centre.
	     (The safe radius comes from Arena.getSafeRadius(), which already
	     leaves out the red warning ring.)

	Bots use the same ShoveService as real players, with a slightly longer
	and slightly random cool-down, so they are fun to beat.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Config = require(ReplicatedStorage:WaitForChild("KnockoutBR"):WaitForChild("Shared"):WaitForChild("Config"))
local Abilities = require(script.Parent:WaitForChild("Abilities"))
local B = Config.Bot
local A = Config.Abilities
local Shove = Config.Shove
local ARENA_CENTER = Config.Arena.Center

local BotService = {}

local bots = {} -- list of bot fighters (the same tables the round manager uses)
local botsFolder = nil -- Workspace.KnockoutBR.Bots
local aiConnection = nil -- Heartbeat connection while a round is active
local fighters = {} -- live list of every fighter in the round
local performShove = nil -- function(fighter) set by the round manager
local performAbility = nil -- function(fighter) set by the round manager
local getSafeRadius = nil -- function() set by the round manager
local getOrbPoint = nil -- function(position, safeRadius) set by the round manager
local rng = Random.new()
local botSerial = 0

-- ============================================================================
-- Looks: random HumanoidDescription
-- ============================================================================

local function pick(list)
	return list[rng:NextInteger(1, #list)]
end

local function buildDescription()
	local description = Instance.new("HumanoidDescription")
	local skin = pick(B.SkinTones)
	local shirt = pick(B.ShirtColors)
	local pants = pick(B.PantsColors)

	description.HeadColor = skin
	description.TorsoColor = shirt
	description.LeftArmColor = shirt
	description.RightArmColor = shirt
	description.LeftLegColor = pants
	description.RightLegColor = pants

	-- A little body variety so no two bots look the same.
	description.HeightScale = rng:NextNumber(0.9, 1.08)
	description.WidthScale = rng:NextNumber(0.85, 1.05)
	description.DepthScale = rng:NextNumber(0.85, 1.05)
	description.HeadScale = rng:NextNumber(0.9, 1.15)
	description.BodyTypeScale = rng:NextNumber(0, 0.25)
	return description
end

-- Backup plan: if Roblox cannot build a rig from a description, copy the
-- first real player's character and recolour it.
local function clonePlayerCharacter()
	for _, player in Players:GetPlayers() do
		local character = player.Character
		if character and character:FindFirstChild("Humanoid") and character:FindFirstChild("HumanoidRootPart") then
			local clone = character:Clone()

			-- Remove scripts and tools so nothing player-only runs in the bot.
			for _, descendant in clone:GetDescendants() do
				if descendant:IsA("LuaSourceContainer") or descendant:IsA("Tool") then
					descendant:Destroy()
				end
			end

			-- Make sure the clone is awake and free to move.
			local root = clone:FindFirstChild("HumanoidRootPart")
			if root then
				root.Anchored = false
			end

			-- Recolour the body parts.
			for _, descendant in clone:GetDescendants() do
				if descendant:IsA("BasePart") and descendant.Name ~= "HumanoidRootPart" then
					descendant.Color = pick(B.ShirtColors)
				end
			end

			return clone
		end
	end
	return nil
end

local function createBotModel()
	-- Roblox has two versions of this call. Try the newer one first,
	-- then the older one, then fall back to a recoloured clone.
	local ok, model = pcall(function()
		local description = buildDescription()
		local newModel = Players:CreateHumanoidModelFromDescriptionAsync(description, Enum.HumanoidRigType.R15)
		description:Destroy()
		return newModel
	end)

	if (not ok or not model) and Players.CreateHumanoidModelFromDescription then
		ok, model = pcall(function()
			local description = buildDescription()
			local newModel = Players:CreateHumanoidModelFromDescription(description, Enum.HumanoidRigType.R15)
			description:Destroy()
			return newModel
		end)
	end

	if not ok or not model then
		warn("[SHOVE OFF!] Could not build a bot from a HumanoidDescription (" .. tostring(model) .. "). Using a recoloured clone instead.")
		model = clonePlayerCharacter()
	end

	return model
end

-- ============================================================================
-- Simple R15 idle / run animation for bots
-- (A bot rig has no Animate script, so we play two default Roblox animations.)
-- ============================================================================

local function loadAnimationTracks(humanoid)
	local ok, idleTrack, runTrack = pcall(function()
		local animator = humanoid:FindFirstChildOfClass("Animator")
		if not animator then
			animator = Instance.new("Animator")
			animator.Parent = humanoid
		end

		local idleAnimation = Instance.new("Animation")
		idleAnimation.AnimationId = B.AnimationIdle
		local runAnimation = Instance.new("Animation")
		runAnimation.AnimationId = B.AnimationRun

		local idle = animator:LoadAnimation(idleAnimation)
		local run = animator:LoadAnimation(runAnimation)
		idle.Priority = Enum.AnimationPriority.Idle
		run.Priority = Enum.AnimationPriority.Movement
		idle.Looped = true
		run.Looped = true
		return idle, run
	end)

	if ok then
		return idleTrack, runTrack
	end
	return nil, nil
end

-- ============================================================================
-- AI helpers
-- ============================================================================

-- "Run", "Idle" or "None": cross-fade the bot's animation tracks.
local function setAnimation(ai, state)
	if ai.animation == state then
		return
	end
	ai.animation = state

	local idle, run = ai.idleTrack, ai.runTrack
	if run then
		if state == "Run" then
			pcall(function()
				run:Play(0.15)
			end)
		else
			run:Stop(0.15)
		end
	end
	if idle then
		if state == "Idle" then
			pcall(function()
				idle:Play(0.2)
			end)
		else
			idle:Stop(0.2)
		end
	end
end

-- Turn the bot smoothly toward a point. Shove uses the bot's facing,
-- so this has to happen before the shove is fired.
local function faceToward(root, targetPosition)
	local delta = Vector3.new(targetPosition.X - root.Position.X, 0, targetPosition.Z - root.Position.Z)
	if delta.Magnitude < 0.01 then
		return
	end

	local current = root.CFrame.LookVector
	local flatCurrent = Vector3.new(current.X, 0, current.Z)
	local desired = delta.Unit
	local blended = desired
	if flatCurrent.Magnitude > 0.01 then
		blended = flatCurrent.Unit:Lerp(desired, 0.55)
		if blended.Magnitude < 0.01 then
			blended = desired
		else
			blended = blended.Unit
		end
	end
	root.CFrame = CFrame.lookAt(root.Position, root.Position + blended)
end

-- A random spot inside the safe part of the arena, near the bot's own "lane".
-- Sometimes the bot heads for a free Power Orb instead.
local function pickSafePoint(position, safeRadius, personalAngle)
	if getOrbPoint and safeRadius > 8 and rng:NextNumber() < Config.Orbs.BotSeekChance then
		local orbPoint = getOrbPoint(position, safeRadius)
		if orbPoint then
			return orbPoint
		end
	end
	local innerRadius = math.max(3, safeRadius * B.SafeZoneRatio)
	local radius = math.sqrt(rng:NextNumber()) * innerRadius
	local angle = personalAngle + rng:NextNumber(-1.1, 1.1)
	return ARENA_CENTER + Vector3.new(math.cos(angle) * radius, 0, math.sin(angle) * radius)
end

-- One AI step for one bot.
local function updateBot(ai, now, safeRadius)
	local fighter = ai.fighter
	local root = fighter.root
	local humanoid = fighter.humanoid
	local position = root.Position

	local fromCenter = Vector3.new(position.X - ARENA_CENTER.X, 0, position.Z - ARENA_CENTER.Z)
	local distanceFromCenter = fromCenter.Magnitude
	local retreating = distanceFromCenter > safeRadius * B.RetreatRatio

	-- 1. Look for the nearest rival.
	local prey = nil
	local preyDistance = B.AggroRange
	for _, other in fighters do
		if other ~= fighter and other.alive and other.root and other.root.Parent then
			local delta = other.root.Position - position
			local flatDistance = Vector3.new(delta.X, 0, delta.Z).Magnitude
			if flatDistance < preyDistance and math.abs(delta.Y) < B.AggroHeight then
				prey = other
				preyDistance = flatDistance
			end
		end
	end

	-- Guard timer fields so a missing field can never crash the AI tick.
	ai.nextAttackTime = ai.nextAttackTime or 0
	ai.nextAbilityTime = ai.nextAbilityTime or 0
	ai.nextPointTime = ai.nextPointTime or 0

	-- New target? Then wait a human-like reaction time before attacking.
	if prey ~= ai.prey then
		ai.prey = prey
		if prey then
			ai.nextAttackTime = math.max(ai.nextAttackTime, now + rng:NextNumber(B.ReactionMin, B.ReactionMax))
		end
	end

	-- 2. Too close to the danger edge? Run straight for the middle.
	if retreating then
		ai.targetPoint = nil
		local inward = -fromCenter
		if inward.Magnitude > 0.1 then
			humanoid:MoveTo(position + inward.Unit * 12)
		else
			humanoid:MoveTo(ARENA_CENTER)
		end
	end

	-- 2b. Holding a Power Orb ability? Use it on the rival when the time is right.
	local abilityId = fighter.ability
	if abilityId and performAbility and prey and now >= ai.nextAbilityTime then
		local abilityConfig = A[abilityId]
		local useRange = 0
		if type(abilityConfig) == "table" and type(abilityConfig.BotRange) == "number" then
			useRange = abilityConfig.BotRange
		end
		if useRange > 0 and preyDistance <= useRange and Abilities.getCooldownLeft(fighter) <= 0 then
			faceToward(root, prey.root.Position) -- most abilities fire "forward"
			local used = performAbility(fighter)
			if used then
				-- The ability takes over now (dash, slam, ...). The next tick will see
				-- PlatformStand and wait quietly until it has finished.
				ai.nextAbilityTime = now + rng:NextNumber(B.ReactionMin, B.ReactionMax + 0.4)
				return
			end
			ai.nextAbilityTime = now + 0.35 -- nothing in reach? try again shortly
		end
	end

	-- 3. Act on the rival (or wander).
	if prey and preyDistance <= Shove.Range then
		-- Close enough: turn to face them and shove after the reaction delay.
		faceToward(root, prey.root.Position)
		if not retreating then
			humanoid:MoveTo(position) -- stop walking
		end
		if now >= ai.nextAttackTime and preyDistance <= Shove.Range - 0.6 then
			ai.nextAttackTime = now + rng:NextNumber(B.ReactionMin + 0.2, B.ReactionMax + 0.8)
			if performShove then
				performShove(fighter)
			end
		end
	elseif prey and not retreating then
		-- Chase the rival, but never follow them onto a doomed ring.
		local preyPosition = prey.root.Position
		local preyFromCenter = Vector3.new(preyPosition.X - ARENA_CENTER.X, 0, preyPosition.Z - ARENA_CENTER.Z)
		local chaseLimit = safeRadius * 0.88
		if chaseLimit > 1 and preyFromCenter.Magnitude > chaseLimit then
			preyPosition = ARENA_CENTER + preyFromCenter.Unit * chaseLimit
		end
		ai.targetPoint = nil
		humanoid:MoveTo(preyPosition)
	elseif not retreating then
		-- Nobody close: walk between safe spots near the middle.
		local arrived = false
		if ai.targetPoint then
			local toPoint = Vector3.new(position.X - ai.targetPoint.X, 0, position.Z - ai.targetPoint.Z)
			arrived = toPoint.Magnitude < 2.5
		end
		if not ai.targetPoint or arrived or now >= ai.nextPointTime then
			ai.targetPoint = pickSafePoint(position, safeRadius, ai.personalAngle)
			ai.nextPointTime = now + rng:NextNumber(B.WanderMin, B.WanderMax)
		end
		humanoid:MoveTo(ai.targetPoint)
	end

	-- 4. Pick the animation from how fast the bot is actually moving.
	local velocity = root.AssemblyLinearVelocity
	local speed = Vector3.new(velocity.X, 0, velocity.Z).Magnitude
	setAnimation(ai, speed > 0.8 and "Run" or "Idle")
end

-- One AI step for every bot.
local function think(now)
	local safeRadius = getSafeRadius and getSafeRadius() or Config.Arena.TotalRadius
	for _, fighter in bots do
		if fighter.alive then
			local root = fighter.root
			local humanoid = fighter.humanoid
			local ai = fighter.ai
			if root and root.Parent and humanoid and humanoid.Health > 0 and ai then
				if humanoid.PlatformStand then
					-- Knocked into the air: no steering, no thinking.
					setAnimation(ai, "None")
					ai.prey = nil
				else
					updateBot(ai, now, safeRadius)
				end
			end
		end
	end
end

local function nextBotName()
	local used = {}
	for _, fighter in bots do
		used[fighter.name] = true
	end
	for _ = 1, 40 do
		local name = B.Names[rng:NextInteger(1, #B.Names)]
		if rng:NextNumber() < 0.45 then
			name = name .. " " .. tostring(rng:NextInteger(10, 99))
		end
		if not used[name] then
			return name
		end
	end
	return "Bot " .. tostring(botSerial)
end

-- ============================================================================
-- Public functions
-- ============================================================================

-- Build one bot and put it on a start pad. Returns the bot's fighter record,
-- or nil if Roblox could not create the model.
function BotService.spawnBot(padCFrame)
	botSerial += 1

	if not botsFolder or not botsFolder.Parent then
		local root = Workspace:FindFirstChild("KnockoutBR")
		if not root then
			root = Instance.new("Folder")
			root.Name = "KnockoutBR"
			root.Parent = Workspace
		end
		botsFolder = root:FindFirstChild("Bots")
		if not botsFolder then
			botsFolder = Instance.new("Folder")
			botsFolder.Name = "Bots"
			botsFolder.Parent = root
		end
	end

	local displayName = nextBotName()
	local model = createBotModel()
	if not model then
		return nil
	end

	local humanoid = model:FindFirstChildOfClass("Humanoid")
	local root = model:FindFirstChild("HumanoidRootPart")
	if not humanoid or not root then
		model:Destroy()
		return nil
	end

	model.Name = "Bot_" .. displayName
	model:PivotTo(padCFrame)
	root.Anchored = false

	humanoid.DisplayName = displayName
	humanoid.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.Subject
	humanoid.NameDisplayDistance = B.NameDisplayDistance
	humanoid.HealthDisplayDistance = 0
	humanoid.WalkSpeed = 0 -- frozen until the round goes active
	humanoid.JumpPower = 0
	humanoid.JumpHeight = 0
	humanoid:SetStateEnabled(Enum.HumanoidStateType.Jumping, false)
	humanoid.BreakJointsOnDeath = false

	model.Parent = botsFolder

	local fighter = {
		id = "B" .. botSerial,
		userId = nil, -- bots are not real players
		name = displayName,
		isBot = true,
		character = model,
		humanoid = humanoid,
		root = root,
		alive = true,
		eliminations = 0,
		walkSpeed = rng:NextNumber(B.WalkSpeedMin, B.WalkSpeedMax),
		cooldown = rng:NextNumber(B.ShoveCooldownMin, B.ShoveCooldownMax),
		lastHitBy = nil,
		lastHitTime = 0,
		spectating = false,
	}

	local idleTrack, runTrack = loadAnimationTracks(humanoid)
	if idleTrack then
		pcall(function()
			idleTrack:Play(0.2)
		end)
	end

	fighter.ai = {
		fighter = fighter,
		prey = nil,
		targetPoint = nil,
		nextPointTime = 0,
		nextAttackTime = os.clock() + rng:NextNumber(B.FirstReactionMin, B.FirstReactionMax),
		nextAbilityTime = os.clock() + rng:NextNumber(B.FirstReactionMin, B.FirstReactionMax),
		personalAngle = rng:NextNumber(0, math.pi * 2),
		idleTrack = idleTrack,
		runTrack = runTrack,
		animation = idleTrack and "Idle" or "None",
	}

	table.insert(bots, fighter)
	return fighter
end

-- Start thinking. Called when the round becomes active.
--   fighterList:        live list of all fighters in the round
--   shoveFunction:      function(fighter) -> runs the same shove as a player
--   safeRadiusFunction: function() -> radius that is safe from the next drop
--   abilityFunction:    function(fighter) -> runs the held Power Orb ability (optional)
--   orbPointFunction:   function(position, safeRadius) -> nearest free orb or nil (optional)
function BotService.startAI(fighterList, shoveFunction, safeRadiusFunction, abilityFunction, orbPointFunction)
	fighters = fighterList
	performShove = shoveFunction
	getSafeRadius = safeRadiusFunction
	performAbility = abilityFunction
	getOrbPoint = orbPointFunction

	if aiConnection then
		aiConnection:Disconnect()
	end

	local accumulator = 0
	aiConnection = RunService.Heartbeat:Connect(function(dt)
		accumulator += dt
		if accumulator < B.ThinkInterval then
			return
		end
		accumulator = 0
		think(os.clock())
	end)
end

-- Stop thinking (round over, or waiting for players).
function BotService.stopAI()
	if aiConnection then
		aiConnection:Disconnect()
		aiConnection = nil
	end
end

-- Remove every bot. Called at the start of each round.
function BotService.clear()
	BotService.stopAI()
	for _, fighter in bots do
		if fighter.character and fighter.character.Parent then
			fighter.character:Destroy()
		end
	end
	table.clear(bots)
end

return BotService
