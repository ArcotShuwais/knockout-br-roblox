--[[
	SHOVE OFF! - OrbService (ModuleScript)
	Location: ServerScriptService.KnockoutBR.OrbService

	Power Orbs: glowing pedestals on the inner rings of the arena (rings 1-3).
	Walk into an orb and you get one of the four abilities at random. The orb
	disappears for Config.Orbs.RespawnTime seconds, then comes back.

	* Reset: build every pedestal and orb again (start of a round).
	* Start: watch for fighters (players AND bots) touching an orb, bob the orbs.
	  A fighter can grab an orb only while standing on the floor and not stunned.
	* onRingDrop: when a ring crumbles, the pedestals on that ring fall too.
	* Clear: remove everything (no players online).

	RoundManager calls:
		OrbService.reset()
		OrbService.start(fighters, onPickup)   onPickup(fighter, abilityId, orb)
		OrbService.stop()
		OrbService.clear()
		OrbService.onRingDrop(ringIndex)
		OrbService.getSeekPoint(position, safeRadius)  -> Vector3 or nil (for bots)
]]

local Debris = game:GetService("Debris")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Config = require(ReplicatedStorage:WaitForChild("KnockoutBR"):WaitForChild("Shared"):WaitForChild("Config"))
local Abilities = require(script.Parent:WaitForChild("Abilities"))
local Arena = require(script.Parent:WaitForChild("Arena"))
local ShoveService = require(script.Parent:WaitForChild("ShoveService"))

local O = Config.Orbs

local OrbService = {}

local orbFolder = nil -- Workspace.KnockoutBR.Orbs
local orbs = {} -- list of orb entries (see buildOrb)
local connection = nil -- Heartbeat connection while a round is active
local fighters = {} -- live list of every fighter in the round
local onPickup = nil -- callback set by RoundManager
local runTime = 0

-- ============================================================================
-- Building
-- ============================================================================

local function buildOrb(base, ringIndex, index)
	-- The pedestal is a low, dark cylinder you can walk straight through.
	local pedestal = Instance.new("Part")
	pedestal.Name = "OrbPedestal_R" .. ringIndex
	pedestal.Anchored = true
	pedestal.CanCollide = false
	pedestal.CastShadow = false
	pedestal.Shape = Enum.PartType.Cylinder
	pedestal.Size = Vector3.new(1.2, 3.4, 3.4)
	-- A Cylinder lies along X. Turn it so the flat faces are up and down.
	pedestal.CFrame = CFrame.new(base + Vector3.new(0, 0.6, 0)) * CFrame.Angles(0, 0, math.rad(90))
	pedestal.Material = Enum.Material.SmoothPlastic
	pedestal.Color = O.BaseColor
	pedestal.Parent = orbFolder

	-- The floating, glowing orb.
	local orb = Instance.new("Part")
	orb.Name = "PowerOrb"
	orb.Anchored = true
	orb.CanCollide = false
	orb.CastShadow = false
	orb.Shape = Enum.PartType.Ball
	orb.Size = Vector3.new(O.OrbSize, O.OrbSize, O.OrbSize)
	orb.Material = Enum.Material.Neon
	orb.Color = O.OrbColor
	orb.Position = base + Vector3.new(0, O.OrbHeight, 0)
	orb.Parent = orbFolder

	local light = Instance.new("PointLight")
	light.Color = O.OrbColor
	light.Brightness = O.LightBrightness
	light.Range = O.LightRange
	light.Shadows = false
	light.Parent = orb

	return {
		ring = ringIndex,
		base = base, -- top-surface centre of the tile the pedestal stands on
		pedestal = pedestal,
		orb = orb,
		light = light,
		active = true, -- false while it is respawning or after its ring fell
		dropped = false, -- true once its ring has crumbled
		respawnAt = 0,
		phase = index * 1.7, -- makes neighbouring orbs bob out of step
	}
end

local function makeFall(part, lifetime)
	part.Anchored = false
	part.CanCollide = false
	part.AssemblyLinearVelocity = Vector3.new((math.random() - 0.5) * 6, -20, (math.random() - 0.5) * 6)
	part.AssemblyAngularVelocity = Vector3.new((math.random() - 0.5) * 2, 0, (math.random() - 0.5) * 2)
	Debris:AddItem(part, lifetime)
end

-- Can this fighter grab an orb right now? Only while standing on the floor and
-- not stunned. A hit-stunned or launched fighter (PlatformStand is true during
-- shoves and ability motion) and a fighter still in the air after a shove are
-- not allowed to scoop up an orb. The check runs on the server.
local function canGrabOrb(fighter)
	if ShoveService.isStunned(fighter) then
		return false
	end
	local humanoid = fighter.humanoid
	if not humanoid or not humanoid.Parent or humanoid.Health <= 0 then
		return false
	end
	return humanoid.FloorMaterial ~= Enum.Material.Air -- Air = feet are not on the floor
end

-- ============================================================================
-- Public functions
-- ============================================================================

-- Destroy every pedestal and orb, then build a fresh set on the inner rings.
function OrbService.reset()
	OrbService.stop()

	if orbFolder then
		orbFolder:Destroy()
		orbFolder = nil
	end
	table.clear(orbs)

	local root = Workspace:FindFirstChild("KnockoutBR")
	if not root then
		root = Instance.new("Folder")
		root.Name = "KnockoutBR"
		root.Parent = Workspace
	end

	-- Remove an old Orbs folder if one was left behind (for example in a saved place).
	local oldFolder = root:FindFirstChild("Orbs")
	if oldFolder then
		oldFolder:Destroy()
	end

	orbFolder = Instance.new("Folder")
	orbFolder.Name = "Orbs"
	orbFolder.Parent = root

	local index = 0
	for ringIndex = 1, Config.Arena.RingCount do
		local wanted = O.SpotsPerRing[ringIndex]
		if wanted and wanted > 0 then
			local centers = Arena.getRingTileCenters(ringIndex)
			if centers and #centers > 0 then
				local count = math.clamp(wanted, 1, #centers)
				-- Spread the pedestals evenly around the ring, one per tile centre.
				for j = 0, count - 1 do
					local tileIndex = math.floor((j + 0.5) * #centers / count) + 1
					index += 1
					table.insert(orbs, buildOrb(centers[tileIndex], ringIndex, index))
				end
			end
		end
	end
end

-- Start watching for pickups and bobbing the orbs. Call when the round goes active.
function OrbService.start(fighterList, pickupCallback)
	OrbService.stop()
	fighters = fighterList
	onPickup = pickupCallback
	runTime = 0

	connection = RunService.Heartbeat:Connect(function(dt)
		runTime += dt
		local now = os.clock()

		-- Bring orbs back after their respawn time, and bob the glowing ball.
		for _, entry in orbs do
			if not entry.active then
				if entry.respawnAt > 0 and now >= entry.respawnAt then
					entry.active = true
					entry.respawnAt = 0
					if entry.orb.Parent then
						entry.orb.Transparency = 0
					end
					if entry.light.Parent then
						entry.light.Enabled = true
					end
				end
			elseif entry.orb.Parent then
				local bob = math.sin(runTime * O.BobSpeed + entry.phase) * O.BobHeight
				entry.orb.Position = entry.base + Vector3.new(0, O.OrbHeight + bob, 0)
			end
		end

		-- Pickup check: any standing fighter that touches an active orb.
		-- Grounded and not stunned only (see canGrabOrb).
		for _, entry in orbs do
			if entry.active then
				for _, fighter in fighters do
					if fighter.alive and fighter.root and fighter.root.Parent and canGrabOrb(fighter) then
						local offset = fighter.root.Position - entry.base
						local flat = Vector3.new(offset.X, 0, offset.Z)
						if flat.Magnitude <= O.PickupRadius and math.abs(offset.Y) <= O.PickupHeight then
							-- Grab it!
							entry.active = false
							entry.respawnAt = now + O.RespawnTime
							entry.orb.Transparency = 1
							entry.light.Enabled = false

							local abilityId = Abilities.giveRandom(fighter)
							if onPickup then
								onPickup(fighter, abilityId, entry)
							end
							break -- this orb is gone, move on to the next orb
						end
					end
				end
			end
		end
	end)
end

-- Stop watching for pickups (round over, or waiting for players). Orbs stay visible.
function OrbService.stop()
	if connection then
		connection:Disconnect()
		connection = nil
	end
	onPickup = nil
end

-- Remove every pedestal and orb.
function OrbService.clear()
	OrbService.stop()
	if orbFolder then
		orbFolder:Destroy()
		orbFolder = nil
	end
	table.clear(orbs)
end

-- A ring crumbled: its pedestals and any orbs on it fall into the void.
function OrbService.onRingDrop(ringIndex)
	for _, entry in orbs do
		if entry.ring == ringIndex and not entry.dropped then
			entry.dropped = true
			entry.active = false
			entry.respawnAt = 0
			if entry.light.Parent then
				entry.light.Enabled = false
			end
			if entry.pedestal.Parent then
				makeFall(entry.pedestal, 4)
			end
			if entry.orb.Parent then
				makeFall(entry.orb, 4)
			end
		end
	end
end

-- For bots: the closest free orb that is safely inside the arena, or nil.
function OrbService.getSeekPoint(position, safeRadius)
	local center = Config.Arena.Center
	local best = nil
	local bestDistance = math.huge
	for _, entry in orbs do
		if entry.active and not entry.dropped then
			local fromCenter = Vector3.new(entry.base.X - center.X, 0, entry.base.Z - center.Z).Magnitude
			if fromCenter <= safeRadius - 4 then
				local distance = (entry.base - position).Magnitude
				if distance < bestDistance then
					best = entry.base
					bestDistance = distance
				end
			end
		end
	end
	return best
end

return OrbService
