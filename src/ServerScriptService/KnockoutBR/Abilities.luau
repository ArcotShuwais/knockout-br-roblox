--[[
	Knockout BR - Abilities (ModuleScript)
	Location: ServerScriptService.KnockoutBR.Abilities

	The four Power Orb abilities. A fighter holds at most ONE ability at a time
	(fighter.ability). Picking up another orb swaps it.

	  1. DashStrike  - fly forward and knock aside anyone in the path.
	  2. GroundSlam  - hop up, smash down, blast everyone nearby outward.
	  3. TornadoPush - send a wide wind wall forward that sweeps everyone it touches.
	  4. MagnetPull  - yank the nearest rival in front of you to your feet, then SHOVE.

	The server runs every ability. It checks the fighter, the cool-down and the
	stun state, and it does every hit check. Knockback always goes through
	ShoveService.launch / push, so it behaves exactly like a basic SHOVE.

	RoundManager calls:
		Abilities.configure({ isActive = fn, onHit = fn(attacker, victim, abilityId), onImpact = fn(fighter, abilityId) })
		Abilities.reset()
		Abilities.giveRandom(fighter) -> abilityId
		Abilities.use(fighter, fighters) -> ok, abilityId
		Abilities.getCooldownLeft(fighter) -> seconds
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Config = require(ReplicatedStorage:WaitForChild("KnockoutBR"):WaitForChild("Shared"):WaitForChild("Config"))
local ShoveService = require(script.Parent:WaitForChild("ShoveService"))

local A = Config.Abilities
local Shove = Config.Shove
local Workspace = game:GetService("Workspace")

local Abilities = {}

local readyAt = {} -- [fighter.id] = os.clock() time when the held ability is ready again
local hooks = nil -- { isActive = fn, onHit = fn, onImpact = fn }
local rng = Random.new()

-- ============================================================================
-- Setup and bookkeeping
-- ============================================================================

function Abilities.configure(newHooks)
	hooks = newHooks
end

-- Forget every ability cool-down (call at the start of each round).
function Abilities.reset()
	table.clear(readyAt)
end

-- Seconds until this fighter's held ability is ready (0 = ready now).
function Abilities.getCooldownLeft(fighter)
	if not fighter.ability then
		return 0
	end
	local left = (readyAt[fighter.id] or 0) - os.clock()
	if left < 0 then
		return 0
	end
	return left
end

local function isRoundActive()
	return hooks ~= nil and hooks.isActive ~= nil and hooks.isActive() == true
end

local function reportHit(attacker, victim, abilityId)
	if hooks and hooks.onHit then
		hooks.onHit(attacker, victim, abilityId)
	end
end

local function reportImpact(fighter, abilityId)
	if hooks and hooks.onImpact then
		hooks.onImpact(fighter, abilityId)
	end
end

-- One shared "you got hit" step: credit, knockback, spark, HUD message.
local function hitVictim(attacker, victim, abilityId, direction, power, upward, stunTime, sparkColor)
	local now = os.clock()
	ShoveService.credit(attacker, victim, now)
	ShoveService.push(victim, direction, power, upward, stunTime)
	if victim.root and victim.root.Parent then
		ShoveService.createBlast(victim.root.Position + Vector3.new(0, 1, 0), sparkColor or Color3.fromRGB(255, 255, 255), 1.2, 6, 0.2)
	end
	reportHit(attacker, victim, abilityId)
end

-- Give a fighter a random ability. By default the new orb never gives the
-- same ability the fighter already holds, so every pickup feels like a swap.
function Abilities.giveRandom(fighter)
	local choices = {}
	for _, abilityId in A.Order do
		if not (Config.Orbs.AvoidSameAbility and fighter.ability == abilityId) then
			table.insert(choices, abilityId)
		end
	end
	if #choices == 0 then
		for _, abilityId in A.Order do
			table.insert(choices, abilityId)
		end
	end
	local previous = fighter.ability
	fighter.ability = choices[rng:NextInteger(1, #choices)]
	if fighter.ability ~= previous then
		readyAt[fighter.id] = 0 -- a fresh orb is ready to use right away
	end
	return fighter.ability
end

-- ============================================================================
-- 1. Dash Strike
-- ============================================================================

local function startDashStrike(fighter, fighters, now)
	local cfg = A.DashStrike
	local root = fighter.root
	local direction = ShoveService.flatDirection(root.CFrame.LookVector, Vector3.new(1, 0, 0))

	readyAt[fighter.id] = now + cfg.Cooldown

	-- Fly forward with the same LinearVelocity helper that knockback uses.
	local speed = cfg.Distance / math.max(cfg.Duration, 0.05)
	local velocity = direction * speed + Vector3.new(0, cfg.Lift, 0)
	if not ShoveService.launch(fighter, velocity, cfg.Duration, 0.05) then
		readyAt[fighter.id] = 0
		return false
	end
	local token = fighter.knockToken

	task.spawn(function()
		local startedAt = os.clock()
		local lastTrailPosition = root.Position
		local hitSet = {} -- every fighter is knocked aside only once per dash
		local side = Vector3.new(-direction.Z, 0, direction.X)

		while isRoundActive() and fighter.alive and fighter.knockToken == token do
			local currentRoot = fighter.root
			if not currentRoot or not currentRoot.Parent then
				break
			end
			local position = currentRoot.Position

			-- Leave a short streak behind us every few studs.
			if (position - lastTrailPosition).Magnitude >= 4 then
				ShoveService.createBeam(
					lastTrailPosition + Vector3.new(0, 3, 0),
					position + Vector3.new(0, 3, 0),
					cfg.Color,
					3,
					0.22,
					0.3
				)
				lastTrailPosition = position
			end

			-- Knock aside anyone we pass.
			for _, target in fighters do
				if target ~= fighter and not hitSet[target] and ShoveService.isTargetable(target) then
					local offset = target.root.Position - position
					local flat = Vector3.new(offset.X, 0, offset.Z)
					if flat.Magnitude <= cfg.HitRadius + Shove.TargetRadius and math.abs(offset.Y) <= cfg.HitHeight then
						hitSet[target] = true
						-- Push them out to the side of the dash line. If they are
						-- dead centre in the path, push them straight ahead instead.
						local pushDirection = direction
						local sideways = side:Dot(flat)
						if math.abs(sideways) >= 1 then
							pushDirection = side * (if sideways > 0 then 1 else -1)
						end
						hitVictim(fighter, target, "DashStrike", pushDirection, cfg.Knockback, cfg.Upward, cfg.StunTime, cfg.Color)
					end
				end
			end

			if os.clock() - startedAt >= cfg.Duration then
				break
			end
			RunService.Heartbeat:Wait()
		end
	end)

	return true
end

-- ============================================================================
-- 2. Ground Slam
-- ============================================================================

local function startGroundSlam(fighter, fighters, now)
	local cfg = A.GroundSlam
	local root = fighter.root
	local startPosition = root.Position

	readyAt[fighter.id] = now + cfg.Cooldown

	-- Hop up. PlatformStand stays on until after the smash.
	if not ShoveService.launch(fighter, Vector3.new(0, cfg.JumpSpeed, 0), cfg.RiseTime, cfg.FallTime + 0.25) then
		readyAt[fighter.id] = 0
		return false
	end

	task.spawn(function()
		task.wait(cfg.RiseTime)
		if not isRoundActive() or not fighter.alive then
			return
		end
		local currentRoot = fighter.root
		if not currentRoot or not currentRoot.Parent then
			return
		end

		-- Smash down. The downward push is short and gentle (gravity does the
		-- rest), so the feet never get a chance to clip through the floor.
		if not ShoveService.launch(fighter, Vector3.new(0, -cfg.SlamSpeed, 0), cfg.FallTime, 0.3) then
			return
		end
		local token = fighter.knockToken

		-- Wait until we are back at floor height (or give up after a moment).
		local deadline = os.clock() + cfg.LandTimeout
		local landed = false
		while os.clock() < deadline do
			if not isRoundActive() or not fighter.alive or fighter.knockToken ~= token then
				return -- got hit away, or the round ended
			end
			local r = fighter.root
			if not r or not r.Parent then
				return
			end
			if r.Position.Y <= startPosition.Y + 1.5 then
				landed = true
				break
			end
			task.wait(0.02)
		end
		if not landed then
			return -- the floor under us is gone
		end

		-- Shockwave! Launch everyone around the landing spot outward.
		local landRoot = fighter.root
		if not landRoot or not landRoot.Parent then
			return
		end
		local center = landRoot.Position
		local floorCenter = Vector3.new(center.X, startPosition.Y, center.Z)
		ShoveService.createRing(floorCenter + Vector3.new(0, 0.4, 0), cfg.Color, 2, cfg.Radius, 0.35, 0.8)
		ShoveService.createBlast(floorCenter + Vector3.new(0, 1.2, 0), Color3.fromRGB(255, 240, 200), 2, cfg.Radius * 0.75, 0.25)
		reportImpact(fighter, "GroundSlam")

		local fallbackDirection = ShoveService.flatDirection(landRoot.CFrame.LookVector, Vector3.new(1, 0, 0))
		for _, target in fighters do
			if target ~= fighter and ShoveService.isTargetable(target) then
				local offset = target.root.Position - center
				local flat = Vector3.new(offset.X, 0, offset.Z)
				if flat.Magnitude <= cfg.Radius + Shove.TargetRadius and math.abs(offset.Y) <= cfg.Height then
					local direction = ShoveService.flatDirection(flat, fallbackDirection)
					hitVictim(fighter, target, "GroundSlam", direction, cfg.Knockback, cfg.Upward, cfg.StunTime, cfg.Color)
				end
			end
		end
	end)

	return true
end

-- ============================================================================
-- 3. Tornado Push
-- ============================================================================

local function newWallPart(name, size, color, transparency, folder)
	local part = Instance.new("Part")
	part.Name = name
	part.Anchored = true
	part.CanCollide = false
	part.CastShadow = false
	part.Massless = true
	part.Material = Enum.Material.Neon
	part.Color = color
	part.Size = size
	part.Transparency = transparency
	part.Parent = folder
	return part
end

local function startTornadoPush(fighter, fighters, now)
	local cfg = A.TornadoPush
	local root = fighter.root
	local direction = ShoveService.flatDirection(root.CFrame.LookVector, Vector3.new(1, 0, 0))
	local floorY = root.Position.Y - 3 -- roughly the floor height under the caster
	local startPosition = Vector3.new(root.Position.X, floorY, root.Position.Z) + direction * cfg.StartOffset

	readyAt[fighter.id] = now + cfg.Cooldown

	-- Two see-through walls: a wide coloured one and a bright thin core,
	-- so the wall reads clearly on a small phone screen.
	local wallFolder = Instance.new("Folder")
	wallFolder.Name = "TornadoWall"
	wallFolder.Parent = Workspace

	local wall = newWallPart("Wall", Vector3.new(cfg.HalfWidth * 2, cfg.WallHeight, 1.0), cfg.Color, 0.45, wallFolder)
	local core = newWallPart(
		"WallCore",
		Vector3.new(cfg.HalfWidth * 2 - 3, cfg.WallHeight - 2.5, 0.5),
		Color3.fromRGB(240, 255, 250),
		0.2,
		wallFolder
	)

	-- Put the wall in its starting place right away, so it never flashes at (0, 0, 0).
	local firstMid = startPosition + Vector3.new(0, cfg.WallHeight / 2, 0)
	local firstCFrame = CFrame.lookAt(firstMid, firstMid + direction)
	wall.CFrame = firstCFrame
	core.CFrame = firstCFrame

	local hitSet = {} -- every fighter is swept only once by this wall

	task.spawn(function()
		local lastTick = os.clock()
		local traveled = 0

		while traveled < cfg.Distance and isRoundActive() do
			task.wait(0.04)
			local current = os.clock()
			local dt = math.min(current - lastTick, 0.1) -- never jump far after a lag spike
			lastTick = current
			traveled += cfg.Speed * dt

			local center = startPosition + direction * traveled
			local mid = center + Vector3.new(0, cfg.WallHeight / 2, 0)
			local wallCFrame = CFrame.lookAt(mid, mid + direction) -- wall faces the way it travels
			wall.CFrame = wallCFrame
			core.CFrame = wallCFrame

			-- Sweep: anyone inside the wall gets pushed along with it.
			for _, target in fighters do
				if target ~= fighter and not hitSet[target] and ShoveService.isTargetable(target) then
					local offset = target.root.Position - center
					local along = offset.X * direction.X + offset.Z * direction.Z
					local sideVector = Vector3.new(offset.X, 0, offset.Z) - direction * along
					if
						math.abs(along) <= cfg.Depth + 2
						and sideVector.Magnitude <= cfg.HalfWidth + 2
						and math.abs(offset.Y) <= cfg.WallHeight
					then
						hitSet[target] = true
						hitVictim(fighter, target, "TornadoPush", direction, cfg.Knockback, cfg.Upward, cfg.StunTime, cfg.Color)
					end
				end
			end
		end

		if wallFolder.Parent then
			wallFolder:Destroy()
		end
	end)

	return true
end

-- ============================================================================
-- 4. Magnet Pull
-- ============================================================================

local function startMagnetPull(fighter, fighters, now)
	local cfg = A.MagnetPull
	local root = fighter.root
	local origin = root.Position
	local forward = ShoveService.flatDirection(root.CFrame.LookVector, Vector3.new(1, 0, 0))

	-- Nearest rival inside the forward arc.
	local hits = ShoveService.findTargets(fighters, origin, forward, {
		range = cfg.Range,
		coneDegrees = cfg.ConeDegrees,
		verticalRange = cfg.VerticalRange,
		targetRadius = cfg.TargetRadius,
		maxTargets = 1,
	}, fighter)
	local target = hits[1] and hits[1].fighter
	if not target then
		return false -- nothing in reach: no cool-down, the button stays ready
	end

	readyAt[fighter.id] = now + cfg.Cooldown
	ShoveService.credit(fighter, target, now)

	local targetRoot = target.root
	local delta = origin - targetRoot.Position
	local flat = Vector3.new(delta.X, 0, delta.Z)
	local distance = flat.Magnitude
	local direction = ShoveService.flatDirection(flat, -forward) -- from the victim toward the caster

	-- How far the victim flies, and how long the pull lasts.
	local travel = math.max(0, distance - cfg.StopDistance)
	local hold = math.clamp(travel / cfg.PullSpeed, cfg.MinHold, cfg.MaxHold)
	local speed = math.min(cfg.PullSpeed, travel / hold)
	local lift = cfg.Lift * math.clamp(travel / 6, 0, 1)

	-- 1. Yank them in (this replaces any knockback already running on them).
	if ShoveService.launch(target, direction * speed + Vector3.new(0, lift, 0), hold, 0) then
		local token = target.knockToken
		-- Visual: a bright beam from chest to chest and a small flash on the victim.
		ShoveService.createBeam(origin + Vector3.new(0, 3, 0), targetRoot.Position + Vector3.new(0, 3, 0), cfg.Color, 2.2, 0.3, 0.1)
		ShoveService.createBlast(targetRoot.Position + Vector3.new(0, 2, 0), cfg.Color, 1.5, 5.5, 0.25)
		reportHit(fighter, target, "MagnetPull")

		-- 2. Brake them at your feet, then hold them still for the SHOVE combo.
		task.delay(hold, function()
			if not isRoundActive() or not ShoveService.isTargetable(target) then
				return
			end
			if target.knockToken ~= token then
				return -- they got hit by something else in the meantime
			end
			ShoveService.launch(target, Vector3.zero, 0.05, cfg.StunTime)
		end)
	end

	return true
end

-- ============================================================================
-- Use the held ability
-- ============================================================================

-- Try to use "fighter"'s held ability. Returns: success (boolean), abilityId
function Abilities.use(fighter, fighters)
	if not ShoveService.isTargetable(fighter) then
		return false, nil
	end
	if not isRoundActive() then
		return false, nil
	end
	if ShoveService.isStunned(fighter) then
		return false, nil -- in the air / stunned / in the middle of another ability
	end

	local abilityId = fighter.ability
	if not abilityId or abilityId == "Order" or type(A[abilityId]) ~= "table" then
		return false, nil
	end

	local now = os.clock()
	if (readyAt[fighter.id] or 0) > now then
		return false, nil -- still on cool-down
	end

	local started = false
	if abilityId == "DashStrike" then
		started = startDashStrike(fighter, fighters, now)
	elseif abilityId == "GroundSlam" then
		started = startGroundSlam(fighter, fighters, now)
	elseif abilityId == "TornadoPush" then
		started = startTornadoPush(fighter, fighters, now)
	elseif abilityId == "MagnetPull" then
		started = startMagnetPull(fighter, fighters, now)
	end

	if not started then
		return false, nil
	end
	return true, abilityId
end

return Abilities
