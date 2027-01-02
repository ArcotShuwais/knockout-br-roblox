--[[
	SHOVE OFF! - Arena (ModuleScript)
	Location: ServerScriptService.KnockoutBR.Arena

	Builds the floating arena, runs the ring crumble cycle, and resets the
	arena between rounds.

	How the crumble works:
	  * Every ring is a table of separate, anchored parts.
	  * The outermost ring that is still there turns red and shakes for
	    "WarningTime" seconds, then its tiles fall into the void.
	  * After the last tile ring (ring 1), the centre core (ring 0) is next.
	  * Reset rebuilds every tile, so each round starts with a full arena.
]]

local Debris = game:GetService("Debris")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Config = require(ReplicatedStorage:WaitForChild("KnockoutBR"):WaitForChild("Shared"):WaitForChild("Config"))
local A = Config.Arena
local C = Config.Crumble

local Arena = {}

-- The round manager can set these two callbacks to react to crumble events.
Arena.onWarning = nil -- function(ringIndex: number, warningTime: number)
Arena.onDrop = nil -- function(ringIndex: number)
Arena.onTileDrop = nil -- function(position: Vector3): one tile broken by a meteor

local root -- Folder "KnockoutBR" in Workspace
local tileFolder -- Folder "Arena" that holds every tile
local lobbyFolder -- Folder "Lobby" beside the arena (never crumbled or reset)
local lobbyPad -- glowing teleport pad on the lobby deck
local vipSeats = {} -- VIP-only seats in the lobby's VIP Lounge corner
local launchGiftLabels = {} -- TextLabel refs on LaunchGiftBoard (updated live by LaunchPromoService)
local podiumFolder -- only exists while the winner podium is shown
local tilesByRing = {} -- [ringIndex] = { parts }. Ring 0 is the centre core.
local rimsByRing = {} -- [ringIndex] = { outer Neon rim parts }. Moved/dropped with tiles.
local ringColor = {} -- [ringIndex] = original Color3
local ringCenters = {} -- [ringIndex] = { Vector3 }: top-surface centre of each tile
local remainingOuter = A.RingCount -- outermost ring that still exists
local crumbleRunning = false
local crumbleToken = 0 -- bumped to stop an old crumble loop
local forcedDrops = {} -- bought "Collapse Outer Ring" callbacks waiting for their ring
local activeForced = nil -- the callback of the forced ring that is flashing red now
local warning = nil -- state of the ring that is turning red right now

-- ============================================================================
-- Building
-- ============================================================================

-- Decoration only: deep cosmic void vortex, aurora/nebula bands, 3D star field,
-- floating bobbing rock islands, under-arena glow and light ambient sparks.
local function buildBackdrop()
	local backdrop = Instance.new("Folder")
	backdrop.Name = "Backdrop"
	backdrop.Parent = root

	local function makeDecorPart(className, name, size, cframe, material, color, parent, transparency)
		local p = Instance.new(className)
		p.Name = name
		p.Anchored = true
		p.CanCollide = false
		p.CanQuery = false
		p.CanTouch = false
		p.CastShadow = false
		p.Size = size
		p.CFrame = cframe
		p.Material = material
		p.Color = color
		p.Transparency = transparency or 0
		p.TopSurface = Enum.SurfaceType.Smooth
		p.BottomSurface = Enum.SurfaceType.Smooth
		p.Parent = parent
		return p
	end

	-- 1. Soft radial under-glow directly beneath the arena using a built-in soft
	-- radial particle texture (zero hard polygon edges; the deep starry sky +
	-- dark atmosphere form the infinite void fading to black).
	local function makeSoftGlow(name, pos, size, color, transPeak, rate, life, parent)
		local anchor = makeDecorPart(
			"Part",
			name,
			Vector3.new(2, 2, 2),
			CFrame.new(pos),
			Enum.Material.SmoothPlastic,
			Color3.new(0, 0, 0),
			parent,
			1
		)
		local em = Instance.new("ParticleEmitter")
		em.Texture = "rbxasset://textures/particles/smoke_main.dds"
		em.Color = ColorSequence.new(color)
		em.Rate = rate
		em.Lifetime = NumberRange.new(life, life + 4)
		em.Speed = NumberRange.new(0.2, 0.8)
		em.SpreadAngle = Vector2.new(180, 180)
		em.Rotation = NumberRange.new(0, 360)
		em.RotSpeed = NumberRange.new(-3, 3)
		em.LightEmission = 1
		em.LightInfluence = 0
		em.LockedToPart = true
		em.Size = NumberSequence.new(size)
		em.Transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 1),
			NumberSequenceKeypoint.new(0.25, transPeak),
			NumberSequenceKeypoint.new(0.75, transPeak),
			NumberSequenceKeypoint.new(1, 1),
		})
		em.Parent = anchor
		em:Emit(2)
		return anchor
	end

	makeSoftGlow("UnderGlow_Core", A.Center + Vector3.new(0, -24, 0), 150, Color3.fromRGB(48, 195, 255), 0.72, 0.4, 16, backdrop)
	makeSoftGlow("UnderGlow_Outer", A.Center + Vector3.new(0, -48, 0), 260, A.VoidHazeColor, 0.76, 0.35, 18, backdrop)

	-- One cheap soft point light below the core so falling tiles catch cool glow.
	local lightAnchor = makeDecorPart(
		"Part",
		"UnderGlowLight",
		Vector3.new(1, 1, 1),
		CFrame.new(A.Center + Vector3.new(0, -24, 0)),
		Enum.Material.SmoothPlastic,
		Color3.new(0, 0, 0),
		backdrop,
		1
	)
	local underLight = Instance.new("PointLight")
	underLight.Color = Color3.fromRGB(110, 155, 255)
	underLight.Brightness = 2.2
	underLight.Range = 60
	underLight.Shadows = false
	underLight.Parent = lightAnchor

	-- 3. Concentric swirling cosmic vortex rings below the arena (rotated by ClientFx).
	local vortexFolder = Instance.new("Folder")
	vortexFolder.Name = "VortexRings"
	vortexFolder.Parent = backdrop

	local vortexDefs = {
		{ y = -68, radius = 92, segs = 16, gapRatio = 0.24, thick = 3.2, h = 1.0, color = Color3.fromRGB(42, 210, 255), trans = 0.50, speed = 0.12 },
		{ y = -94, radius = 152, segs = 18, gapRatio = 0.24, thick = 4.6, h = 1.2, color = Color3.fromRGB(72, 118, 255), trans = 0.60, speed = -0.09 },
		{ y = -124, radius = 225, segs = 20, gapRatio = 0.26, thick = 6.5, h = 1.4, color = Color3.fromRGB(152, 70, 255), trans = 0.68, speed = 0.065 },
		{ y = -158, radius = 315, segs = 22, gapRatio = 0.24, thick = 9.0, h = 1.6, color = Color3.fromRGB(220, 62, 195), trans = 0.76, speed = -0.048 },
		{ y = -196, radius = 430, segs = 24, gapRatio = 0.28, thick = 13.0, h = 1.8, color = Color3.fromRGB(110, 42, 195), trans = 0.84, speed = 0.032 },
		{ y = -236, radius = 580, segs = 24, gapRatio = 0.30, thick = 18.0, h = 2.0, color = Color3.fromRGB(48, 18, 92), trans = 0.90, speed = -0.02 },
	}
	for rIdx, def in vortexDefs do
		local ringModel = Instance.new("Model")
		ringModel.Name = "VortexRing_" .. rIdx
		ringModel.Parent = vortexFolder

		local pivot = makeDecorPart(
			"Part",
			"Pivot",
			Vector3.new(1, 1, 1),
			CFrame.new(A.Center + Vector3.new(0, def.y, 0)),
			Enum.Material.SmoothPlastic,
			Color3.new(0, 0, 0),
			ringModel,
			1
		)
		ringModel.PrimaryPart = pivot
		ringModel:SetAttribute("SpinSpeed", def.speed)

		local arcLen = (2 * math.pi * def.radius / def.segs) * (1 - def.gapRatio)
		for s = 0, def.segs - 1 do
			local angle = (s / def.segs) * math.pi * 2
			local pos = A.Center + Vector3.new(math.cos(angle) * def.radius, def.y, math.sin(angle) * def.radius)
			local dir = Vector3.new(math.cos(angle), 0, math.sin(angle))
			makeDecorPart(
				"Part",
				"Arc_" .. s,
				Vector3.new(arcLen, def.h, def.thick),
				CFrame.lookAt(pos, pos + dir),
				Enum.Material.Neon,
				def.color,
				ringModel,
				def.trans
			)
		end
	end

	-- 4. Soft cosmic nebula clouds high across the dark sky (particle puffs,
	-- zero hard polygon edges, ultra-low rate for mobile).
	local nebulaFolder = Instance.new("Folder")
	nebulaFolder.Name = "NebulaBands"
	nebulaFolder.Parent = backdrop

	local rng = Random.new(20261229)
	local nebulaColors = {
		Color3.fromRGB(52, 205, 255),
		Color3.fromRGB(130, 74, 255),
		Color3.fromRGB(225, 62, 188),
		Color3.fromRGB(68, 122, 255),
	}
	for i = 1, 8 do
		local angle = (i - 1) * (math.pi * 2 / 8) + rng:NextNumber(-0.2, 0.2)
		local dist = rng:NextNumber(520, 760)
		local y = rng:NextNumber(120, 260)
		local pos = A.Center + Vector3.new(math.cos(angle) * dist, y, math.sin(angle) * dist)
		local col = nebulaColors[(i - 1) % #nebulaColors + 1]
		makeSoftGlow("Nebula_" .. i, pos, rng:NextNumber(220, 320), col, 0.80, 0.22, 22, nebulaFolder)
	end

	-- 5. 3D Star field dome around and beneath the arena (parallax depth).
	local starFolder = Instance.new("Folder")
	starFolder.Name = "StarField"
	starFolder.Parent = backdrop

	local starColors = {
		Color3.fromRGB(255, 255, 255),
		Color3.fromRGB(165, 232, 255),
		Color3.fromRGB(215, 185, 255),
		Color3.fromRGB(255, 226, 175),
	}
	for i = 1, 110 do
		local theta = rng:NextNumber(0, math.pi * 2)
		local dist = rng:NextNumber(250, 860)
		local y = rng:NextNumber(-190, 340)
		-- Keep stars out of the arena combat cylinder.
		if dist < 170 and y > -60 and y < 80 then
			dist = 240
		end
		local s = rng:NextNumber(1.4, 3.4)
		local star = makeDecorPart(
			"Part",
			"Star_" .. i,
			Vector3.new(s, s, s),
			CFrame.new(A.Center + Vector3.new(math.cos(theta) * dist, y, math.sin(theta) * dist)),
			Enum.Material.Neon,
			starColors[rng:NextInteger(1, #starColors)],
			starFolder,
			rng:NextNumber(0.05, 0.35)
		)
		star.Shape = Enum.PartType.Ball
	end

	-- 6. Animated floating rock islands, smaller shards and deep monolith pillars.
	local debrisFolder = Instance.new("Folder")
	debrisFolder.Name = "AnimatedDebris"
	debrisFolder.Parent = backdrop

	local rockMaterials = { Enum.Material.Slate, Enum.Material.Basalt, Enum.Material.Rock }
	local rockColors = {
		Color3.fromRGB(56, 46, 108),
		Color3.fromRGB(70, 50, 126),
		Color3.fromRGB(46, 38, 88),
		Color3.fromRGB(80, 58, 138),
	}
	local crystalColors = {
		Color3.fromRGB(65, 232, 255),
		Color3.fromRGB(178, 92, 255),
		Color3.fromRGB(255, 86, 185),
	}

	local function tagAnimated(cluster, cap, bobAmp, bobSpeed, spinSpeed)
		cluster.PrimaryPart = cap
		cluster:SetAttribute("BobAmp", bobAmp)
		cluster:SetAttribute("BobSpeed", bobSpeed)
		cluster:SetAttribute("BobPhase", rng:NextNumber(0, math.pi * 2))
		cluster:SetAttribute("SpinSpeed", spinSpeed)
	end

	-- 14 outer floating crystal islands
	for i = 1, 14 do
		local w = rng:NextNumber(24, 62)
		local h = rng:NextNumber(10, 20)
		local d = rng:NextNumber(24, 62)
		local angle = (i - 1) * (math.pi * 2 / 14) + rng:NextNumber(-0.18, 0.18)
		local distance = rng:NextNumber(240, 480)
		local position = A.Center + Vector3.new(math.cos(angle) * distance, rng:NextNumber(-95, 34), math.sin(angle) * distance)
		local baseCF = CFrame.new(position) * CFrame.Angles(rng:NextNumber(-0.16, 0.16), rng:NextNumber(0, math.pi * 2), rng:NextNumber(-0.16, 0.16))
		local mat = rockMaterials[rng:NextInteger(1, #rockMaterials)]
		local col = rockColors[rng:NextInteger(1, #rockColors)]

		local cluster = Instance.new("Model")
		cluster.Name = "FloatingRock"
		cluster.Parent = debrisFolder

		local cap = makeDecorPart("Part", "Cap", Vector3.new(w, h, d), baseCF, mat, col, cluster)

		local cragH = rng:NextNumber(16, 36)
		makeDecorPart(
			"WedgePart",
			"Underside",
			Vector3.new(w * 0.65, cragH, d * 0.72),
			baseCF * CFrame.new(0, -(h * 0.5 + cragH * 0.45), 0) * CFrame.Angles(math.pi, rng:NextNumber(-0.4, 0.4), 0),
			mat,
			Color3.new(col.R * 0.75, col.G * 0.75, col.B * 0.85),
			cluster
		)

		local shardCount = rng:NextInteger(1, 2)
		for s = 1, shardCount do
			local sa = rng:NextNumber(0, math.pi * 2)
			local sw = w * rng:NextNumber(0.32, 0.55)
			local sh = h * rng:NextNumber(0.6, 1.35)
			local sd = d * rng:NextNumber(0.32, 0.55)
			makeDecorPart(
				"WedgePart",
				"Shard" .. s,
				Vector3.new(sw, sh, sd),
				baseCF
					* CFrame.new(math.cos(sa) * w * 0.42, rng:NextNumber(-h * 0.35, h * 0.2), math.sin(sa) * d * 0.42)
					* CFrame.Angles(rng:NextNumber(-0.35, 0.35), sa, rng:NextNumber(-0.35, 0.35)),
				rockMaterials[rng:NextInteger(1, #rockMaterials)],
				rockColors[rng:NextInteger(1, #rockColors)],
				cluster
			)
		end

		if i % 2 == 0 then
			local glowCol = crystalColors[(i // 2 - 1) % #crystalColors + 1]
			makeDecorPart(
				"WedgePart",
				"Crystal",
				Vector3.new(rng:NextNumber(4, 7), rng:NextNumber(14, 24), rng:NextNumber(4, 7)),
				baseCF * CFrame.new(rng:NextNumber(-w * 0.22, w * 0.22), h * 0.75, rng:NextNumber(-d * 0.22, d * 0.22)) * CFrame.Angles(rng:NextNumber(-0.25, 0.25), rng:NextNumber(0, math.pi), rng:NextNumber(-0.25, 0.25)),
				Enum.Material.Neon,
				glowCol,
				cluster
			)
		end

		tagAnimated(cluster, cap, rng:NextNumber(1.6, 3.8), rng:NextNumber(0.35, 0.65), rng:NextNumber(-0.08, 0.08))
	end

	-- 8 smaller near-rim drifting platforms/rocks for close foreground depth
	for i = 1, 8 do
		local w = rng:NextNumber(8, 16)
		local h = rng:NextNumber(3.5, 6.5)
		local d = rng:NextNumber(8, 16)
		local angle = (i - 1) * (math.pi * 2 / 8) + rng:NextNumber(-0.25, 0.25)
		local dist = rng:NextNumber(138, 215)
		local y = rng:NextNumber(-58, 12)
		local baseCF = CFrame.new(A.Center + Vector3.new(math.cos(angle) * dist, y, math.sin(angle) * dist))
			* CFrame.Angles(rng:NextNumber(-0.18, 0.18), rng:NextNumber(0, math.pi * 2), rng:NextNumber(-0.18, 0.18))
		local mat = rockMaterials[rng:NextInteger(1, #rockMaterials)]
		local col = rockColors[rng:NextInteger(1, #rockColors)]

		local cluster = Instance.new("Model")
		cluster.Name = "NearDebris"
		cluster.Parent = debrisFolder

		local cap = makeDecorPart("Part", "Cap", Vector3.new(w, h, d), baseCF, mat, col, cluster)
		makeDecorPart(
			"WedgePart",
			"Crystal",
			Vector3.new(rng:NextNumber(2.2, 3.6), rng:NextNumber(5.5, 9.5), rng:NextNumber(2.2, 3.6)),
			baseCF * CFrame.new(0, h * 0.5 + 2.2, 0) * CFrame.Angles(rng:NextNumber(-0.2, 0.2), rng:NextNumber(0, math.pi), rng:NextNumber(-0.2, 0.2)),
			Enum.Material.Neon,
			crystalColors[(i - 1) % #crystalColors + 1],
			cluster,
			0.15
		)
		tagAnimated(cluster, cap, rng:NextNumber(1.2, 2.8), rng:NextNumber(0.55, 0.95), rng:NextNumber(-0.22, 0.22))
	end

	-- 6 deeper monolith pillars with glowing rune strips
	for i = 1, 6 do
		local w = rng:NextNumber(14, 22)
		local h = rng:NextNumber(52, 88)
		local d = rng:NextNumber(14, 22)
		local angle = (i - 1) * (math.pi * 2 / 6) + rng:NextNumber(-0.2, 0.2)
		local dist = rng:NextNumber(195, 340)
		local y = rng:NextNumber(-128, -42)
		local baseCF = CFrame.new(A.Center + Vector3.new(math.cos(angle) * dist, y, math.sin(angle) * dist))
			* CFrame.Angles(rng:NextNumber(-0.12, 0.12), rng:NextNumber(0, math.pi * 2), rng:NextNumber(-0.12, 0.12))

		local cluster = Instance.new("Model")
		cluster.Name = "Monolith"
		cluster.Parent = debrisFolder

		local cap = makeDecorPart("Part", "Cap", Vector3.new(w, h, d), baseCF, Enum.Material.Basalt, Color3.fromRGB(26, 22, 54), cluster)
		makeDecorPart(
			"Part",
			"Rune",
			Vector3.new(1.4, h * 0.72, d + 0.5),
			baseCF,
			Enum.Material.Neon,
			crystalColors[(i - 1) % #crystalColors + 1],
			cluster,
			0.2
		)
		tagAnimated(cluster, cap, rng:NextNumber(2.0, 4.2), rng:NextNumber(0.28, 0.45), rng:NextNumber(-0.05, 0.05))
	end

	-- 7. Light drifting particles (void sparks & subtle under-arena mist; low rate for phones).
	local fxFolder = Instance.new("Folder")
	fxFolder.Name = "AmbientFx"
	fxFolder.Parent = backdrop

	local function makeSparkEmitter(pos, boxSize, rate, colors, speedMin, speedMax, lifeMin, lifeMax, sizeStart, sizeEnd)
		local holder = makeDecorPart(
			"Part",
			"SparkEmitter",
			boxSize,
			CFrame.new(pos),
			Enum.Material.SmoothPlastic,
			Color3.new(0, 0, 0),
			fxFolder,
			1
		)
		local em = Instance.new("ParticleEmitter")
		em.Color = colors
		em.Rate = rate
		em.Lifetime = NumberRange.new(lifeMin, lifeMax)
		em.Speed = NumberRange.new(speedMin, speedMax)
		em.SpreadAngle = Vector2.new(35, 35)
		em.EmissionDirection = Enum.NormalId.Top
		em.LightEmission = 1
		em.LightInfluence = 0
		em.Size = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0),
			NumberSequenceKeypoint.new(0.2, sizeStart),
			NumberSequenceKeypoint.new(0.85, sizeEnd),
			NumberSequenceKeypoint.new(1, 0),
		})
		em.Transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 1),
			NumberSequenceKeypoint.new(0.18, 0.15),
			NumberSequenceKeypoint.new(0.75, 0.3),
			NumberSequenceKeypoint.new(1, 1),
		})
		em.Parent = holder
	end

	local sparkColors = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(90, 235, 255)),
		ColorSequenceKeypoint.new(0.5, Color3.fromRGB(178, 105, 255)),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(255, 92, 185)),
	})
	for i = 0, 3 do
		local angle = i * math.pi / 2 + math.pi / 4
		makeSparkEmitter(
			A.Center + Vector3.new(math.cos(angle) * 92, -16, math.sin(angle) * 92),
			Vector3.new(65, 6, 65),
			5,
			sparkColors,
			3.5, 7.5,
			4.0, 6.0,
			0.45, 0.22
		)
	end
	makeSparkEmitter(
		A.Center + Vector3.new(0, -24, 0),
		Vector3.new(90, 8, 90),
		5,
		sparkColors,
		2.5, 5.5,
		4.5, 7.0,
		0.5, 0.28
	)
end

-- Separate floating viewing island beside the arena (same Y height, clear of TotalRadius).
-- Never crumbled and never reset between rounds. Players can walk, jump up the viewing
-- steps, chat, watch the live arena, and step on the pad to toggle spectate mode.
local function buildLobby()
	local L = Config.Lobby
	lobbyFolder = Instance.new("Folder")
	lobbyFolder.Name = "Lobby"
	lobbyFolder.Parent = root

	local center = L.Center
	local sx, sy, sz = L.Size.X, L.Size.Y, L.Size.Z
	local halfX, halfZ = sx / 2, sz / 2

	local function makePart(name, size, cframe, material, color, canCollide, transparency, parent)
		local p = Instance.new("Part")
		p.Name = name
		p.Anchored = true
		p.CanCollide = canCollide
		p.CanQuery = canCollide
		p.CanTouch = false
		p.CastShadow = false
		p.Size = size
		p.CFrame = cframe
		p.Material = material
		p.Color = color
		p.Transparency = transparency or 0
		p.TopSurface = Enum.SurfaceType.Smooth
		p.BottomSurface = Enum.SurfaceType.Smooth
		p.Parent = parent or lobbyFolder
		return p
	end

	local deckColor = Color3.fromRGB(24, 28, 68)
	local stepColor = Color3.fromRGB(36, 40, 88)
	local cyanTrim = Color3.fromRGB(48, 220, 255)
	local violetTrim = Color3.fromRGB(168, 76, 255)
	local glassColor = Color3.fromRGB(70, 195, 255)

	-- Main floor deck (top sits at Y = 0, exact same height as the arena).
	makePart("LobbyFloor", Vector3.new(sx, sy, sz), CFrame.new(center + Vector3.new(0, -sy / 2, 0)), Enum.Material.SmoothPlastic, deckColor, true, 0)

	-- Subtle inlay glowing strip down the viewing side of the floor.
	makePart("DeckInlay", Vector3.new(0.45, 0.08, sz - 4), CFrame.new(center + Vector3.new(-halfX + 2.6, 0.03, 0)), Enum.Material.Neon, cyanTrim, false, 0.15)

	-- Neon perimeter edge trim around the main deck.
	makePart("TrimFront", Vector3.new(0.65, 0.42, sz + 0.4), CFrame.new(center + Vector3.new(-halfX, -0.02, 0)), Enum.Material.Neon, cyanTrim, false, 0)
	makePart("TrimBack", Vector3.new(0.65, 0.42, sz + 0.4), CFrame.new(center + Vector3.new(halfX, -0.02, 0)), Enum.Material.Neon, violetTrim, false, 0)
	makePart("TrimNorth", Vector3.new(sx + 0.4, 0.42, 0.65), CFrame.new(center + Vector3.new(0, -0.02, -halfZ)), Enum.Material.Neon, violetTrim, false, 0)
	makePart("TrimSouth", Vector3.new(sx + 0.4, 0.42, 0.65), CFrame.new(center + Vector3.new(0, -0.02, halfZ)), Enum.Material.Neon, violetTrim, false, 0)

	-- Raised viewing tier along the back edge (+2.0 Y, easy 2-stud step/jump).
	makePart("ViewingStep1", Vector3.new(8, 2.0, sz - 2), CFrame.new(center + Vector3.new(halfX - 4.5, 1.0, 0)), Enum.Material.SmoothPlastic, stepColor, true, 0)
	makePart("Step1Trim", Vector3.new(0.45, 0.25, sz - 2), CFrame.new(center + Vector3.new(halfX - 8.5, 1.98, 0)), Enum.Material.Neon, cyanTrim, false, 0.1)

	-- Two elevated corner lookout decks (+4.2 Y) for high angled views of the arena.
	for _, zSign in { -1, 1 } do
		local zPos = zSign * (halfZ - 5.5)
		makePart(
			if zSign < 0 then "LookoutNorth" else "LookoutSouth",
			Vector3.new(8, 2.2, 9),
			CFrame.new(center + Vector3.new(halfX - 4.5, 3.1, zPos)),
			Enum.Material.SmoothPlastic,
			Color3.fromRGB(44, 46, 102),
			true,
			0
		)
		makePart(
			if zSign < 0 then "LookoutTrimN" else "LookoutTrimS",
			Vector3.new(0.45, 0.25, 9.2),
			CFrame.new(center + Vector3.new(halfX - 8.5, 4.18, zPos)),
			Enum.Material.Neon,
			violetTrim,
			false,
			0.1
		)
		makePart(
			if zSign < 0 then "LookoutTrimNSide" else "LookoutTrimSSide",
			Vector3.new(8.2, 0.25, 0.45),
			CFrame.new(center + Vector3.new(halfX - 4.5, 4.18, zPos - zSign * 4.5)),
			Enum.Material.Neon,
			violetTrim,
			false,
			0.1
		)
	end

	-- Low glowing safety rail (visible) + tall invisible barriers (keeps everyone safe).
	local railH = 2.8
	local frontRail = makePart("RailFront", Vector3.new(0.35, 0.26, sz), CFrame.new(center + Vector3.new(-halfX + 0.35, railH, 0)), Enum.Material.Neon, cyanTrim, true, 0.2)
	frontRail.CanQuery = true
	makePart("RailGlassFront", Vector3.new(0.2, railH - 0.3, sz - 0.8), CFrame.new(center + Vector3.new(-halfX + 0.35, (railH - 0.3) / 2, 0)), Enum.Material.Glass, glassColor, true, 0.78)
	makePart("RailBack", Vector3.new(0.35, 0.26, sz), CFrame.new(center + Vector3.new(halfX - 0.35, 4.2 + railH, 0)), Enum.Material.Neon, violetTrim, true, 0.2)
	makePart("RailNorth", Vector3.new(sx, 0.26, 0.35), CFrame.new(center + Vector3.new(0, railH, -halfZ + 0.35)), Enum.Material.Neon, violetTrim, true, 0.2)
	makePart("RailSouth", Vector3.new(sx, 0.26, 0.35), CFrame.new(center + Vector3.new(0, railH, halfZ - 0.35)), Enum.Material.Neon, violetTrim, true, 0.2)

	-- Corner posts along the arena-facing rail.
	for _, zPos in { -halfZ + 0.4, -halfZ * 0.35, halfZ * 0.35, halfZ - 0.4 } do
		makePart("RailPost", Vector3.new(0.7, railH + 0.5, 0.7), CFrame.new(center + Vector3.new(-halfX + 0.35, (railH + 0.5) / 2, zPos)), Enum.Material.SmoothPlastic, Color3.fromRGB(48, 52, 108), false, 0)
		makePart("PostCap", Vector3.new(0.85, 0.28, 0.85), CFrame.new(center + Vector3.new(-halfX + 0.35, railH + 0.55, zPos)), Enum.Material.Neon, cyanTrim, false, 0)
	end

	-- Invisible full-height barrier walls around all 4 edges so jumping players
	-- can never escape into the void or leap toward the live arena.
	local wallH = L.WallHeight
	local wallY = wallH / 2 - 1
	makePart("BarrierFront", Vector3.new(1, wallH, sz + 2), CFrame.new(center + Vector3.new(-halfX - 0.2, wallY, 0)), Enum.Material.SmoothPlastic, Color3.new(1, 1, 1), true, 1)
	makePart("BarrierBack", Vector3.new(1, wallH, sz + 2), CFrame.new(center + Vector3.new(halfX + 0.2, wallY, 0)), Enum.Material.SmoothPlastic, Color3.new(1, 1, 1), true, 1)
	makePart("BarrierNorth", Vector3.new(sx + 2, wallH, 1), CFrame.new(center + Vector3.new(0, wallY, -halfZ - 0.2)), Enum.Material.SmoothPlastic, Color3.new(1, 1, 1), true, 1)
	makePart("BarrierSouth", Vector3.new(sx + 2, wallH, 1), CFrame.new(center + Vector3.new(0, wallY, halfZ + 0.2)), Enum.Material.SmoothPlastic, Color3.new(1, 1, 1), true, 1)

	-- Back-edge sign arch (keeps the arena view toward -X completely clear).
	local signBoard = makePart("LobbySign", Vector3.new(0.7, 3.4, 15), CFrame.new(center + Vector3.new(halfX - 1.2, 8.8, 0)), Enum.Material.SmoothPlastic, Color3.fromRGB(20, 22, 54), false, 0)
	makePart("SignPostL", Vector3.new(0.8, 6.2, 0.8), CFrame.new(center + Vector3.new(halfX - 1.2, 4.9, -6.5)), Enum.Material.SmoothPlastic, Color3.fromRGB(48, 52, 108), false, 0)
	makePart("SignPostR", Vector3.new(0.8, 6.2, 0.8), CFrame.new(center + Vector3.new(halfX - 1.2, 4.9, 6.5)), Enum.Material.SmoothPlastic, Color3.fromRGB(48, 52, 108), false, 0)
	makePart("SignTrimTop", Vector3.new(0.82, 0.25, 15.2), CFrame.new(center + Vector3.new(halfX - 1.2, 10.55, 0)), Enum.Material.Neon, cyanTrim, false, 0)
	makePart("SignTrimBot", Vector3.new(0.82, 0.25, 15.2), CFrame.new(center + Vector3.new(halfX - 1.2, 7.05, 0)), Enum.Material.Neon, violetTrim, false, 0)
	local sGui = Instance.new("SurfaceGui")
	sGui.Face = Enum.NormalId.Left -- faces -X (toward players on the lobby looking toward the back)
	sGui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	sGui.PixelsPerStud = 36
	sGui.LightInfluence = 0
	sGui.Parent = signBoard
	local sText = Instance.new("TextLabel")
	sText.Size = UDim2.fromScale(1, 1)
	sText.BackgroundTransparency = 1
	sText.Font = Enum.Font.GothamBlack
	sText.Text = "SPECTATOR LOBBY"
	sText.TextColor3 = Color3.fromRGB(160, 240, 255)
	sText.TextScaled = true
	sText.Parent = sGui

	-- Sister floating-island underside matching the cosmic arena look (tapered crags, not a box).
	local rockColor = Color3.fromRGB(48, 38, 92)
	local cragDefs = {
		{ Vector3.new(sx * 0.78, 14, sz * 0.76), Vector3.new(0, -8, 0), 0 },
		{ Vector3.new(sx * 0.56, 20, sz * 0.56), Vector3.new(-2, -19, 3), 24 },
		{ Vector3.new(sx * 0.42, 16, sz * 0.44), Vector3.new(6, -16, -8), -32 },
		{ Vector3.new(sx * 0.36, 14, sz * 0.36), Vector3.new(-7, -14, -10), 40 },
	}
	for idx, def in cragDefs do
		local crag = Instance.new("WedgePart")
		crag.Name = "UnderCrag_" .. idx
		crag.Anchored = true
		crag.CanCollide = false
		crag.CanQuery = false
		crag.CanTouch = false
		crag.CastShadow = false
		crag.Size = def[1]
		crag.CFrame = CFrame.new(center + def[2]) * CFrame.Angles(math.pi, math.rad(def[3]), 0)
		crag.Material = if idx % 2 == 0 then Enum.Material.Slate else Enum.Material.Basalt
		crag.Color = if idx % 2 == 0 then Color3.fromRGB(38, 30, 76) else rockColor
		crag.Parent = lobbyFolder
	end

	for _, side in { -1, 1 } do
		local cry = Instance.new("WedgePart")
		cry.Name = "LobbyCrystal"
		cry.Anchored = true
		cry.CanCollide = false
		cry.CanQuery = false
		cry.CanTouch = false
		cry.CastShadow = false
		cry.Size = Vector3.new(2.8, 10, 2.8)
		cry.CFrame = CFrame.new(center + Vector3.new(side * 9, -11, side * 14)) * CFrame.Angles(math.pi + 0.25 * side, 0.5 * side, 0.2)
		cry.Material = Enum.Material.Neon
		cry.Color = if side < 0 then cyanTrim else violetTrim
		cry.Parent = lobbyFolder
	end

	local lobbyLightHolder = makePart("LobbyLight", Vector3.new(1, 1, 1), CFrame.new(center + Vector3.new(0, 12, 0)), Enum.Material.SmoothPlastic, Color3.new(0, 0, 0), false, 1)
	local light = Instance.new("PointLight")
	light.Color = Color3.fromRGB(165, 200, 255)
	light.Brightness = 1.6
	light.Range = 54
	light.Shadows = false
	light.Parent = lobbyLightHolder

	-- Light ambient sparks beneath the lobby (very low rate for phones).
	local sparkHolder = makePart("LobbySparks", Vector3.new(sx - 4, 2, sz - 4), CFrame.new(center + Vector3.new(0, -4, 0)), Enum.Material.SmoothPlastic, Color3.new(0, 0, 0), false, 1)
	local em = Instance.new("ParticleEmitter")
	em.Color = ColorSequence.new(cyanTrim, violetTrim)
	em.Rate = 3
	em.Lifetime = NumberRange.new(3.5, 5.5)
	em.Speed = NumberRange.new(2, 4.5)
	em.EmissionDirection = Enum.NormalId.Top
	em.SpreadAngle = Vector2.new(20, 20)
	em.LightEmission = 1
	em.LightInfluence = 0
	em.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0),
		NumberSequenceKeypoint.new(0.25, 0.35),
		NumberSequenceKeypoint.new(1, 0),
	})
	em.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1),
		NumberSequenceKeypoint.new(0.2, 0.2),
		NumberSequenceKeypoint.new(1, 1),
	})
	em.Parent = sparkHolder

	-- Glowing Spectate Teleport Pad: dark base, outer gold neon ring, inner cyan glowing core.
	local padPos = center + L.PadOffset
	local padBase = makePart("SpectatePadBase", Vector3.new(0.32, L.PadRadius * 2 + 1.6, L.PadRadius * 2 + 1.6), CFrame.new(padPos + Vector3.new(0, 0.02, 0)) * CFrame.Angles(0, 0, math.rad(90)), Enum.Material.SmoothPlastic, Color3.fromRGB(28, 34, 78), false, 0)
	padBase.Shape = Enum.PartType.Cylinder

	local padRing = makePart("SpectatePadRing", Vector3.new(0.36, L.PadRadius * 2 + 0.9, L.PadRadius * 2 + 0.9), CFrame.new(padPos + Vector3.new(0, 0.14, 0)) * CFrame.Angles(0, 0, math.rad(90)), Enum.Material.Neon, Color3.fromRGB(255, 214, 80), false, 0.1)
	padRing.Shape = Enum.PartType.Cylinder

	local pad = makePart("SpectatePad", Vector3.new(0.4, L.PadRadius * 2 - 0.5, L.PadRadius * 2 - 0.5), CFrame.new(padPos + Vector3.new(0, 0.24, 0)) * CFrame.Angles(0, 0, math.rad(90)), Enum.Material.Neon, Color3.fromRGB(48, 220, 255), false, 0.05)
	pad.Shape = Enum.PartType.Cylinder
	pad.CanTouch = true
	lobbyPad = pad

	-- Clean pixel-capped floating label anchored cleanly above the pad (never clips into floor).
	local padLabelAnchor = makePart("PadLabelAnchor", Vector3.new(0.2, 0.2, 0.2), CFrame.new(padPos + Vector3.new(0, 4.2, 0)), Enum.Material.SmoothPlastic, Color3.new(0, 0, 0), false, 1)
	local padGui = Instance.new("BillboardGui")
	padGui.Name = "PadLabel"
	padGui.Adornee = padLabelAnchor
	padGui.Size = UDim2.fromOffset(124, 34)
	padGui.StudsOffset = Vector3.zero
	padGui.StudsOffsetWorldSpace = Vector3.zero
	padGui.MaxDistance = 90
	padGui.AlwaysOnTop = false
	padGui.LightInfluence = 0
	padGui.ResetOnSpawn = false
	padGui.Parent = padLabelAnchor

	local pill = Instance.new("Frame")
	pill.Size = UDim2.fromScale(1, 1)
	pill.BackgroundColor3 = Color3.fromRGB(16, 22, 48)
	pill.BackgroundTransparency = 0.1
	pill.BorderSizePixel = 0
	pill.Parent = padGui
	local pillCorner = Instance.new("UICorner")
	pillCorner.CornerRadius = UDim.new(0.5, 0)
	pillCorner.Parent = pill
	local pillStroke = Instance.new("UIStroke")
	pillStroke.Color = Color3.fromRGB(56, 225, 255)
	pillStroke.Thickness = 2
	pillStroke.Parent = pill
	local padText = Instance.new("TextLabel")
	padText.Size = UDim2.fromScale(1, 1)
	padText.BackgroundTransparency = 1
	padText.Font = Enum.Font.GothamBlack
	padText.Text = "SPECTATE"
	padText.TextColor3 = Color3.fromRGB(255, 225, 110)
	padText.TextSize = 16
	padText.Parent = pill

	-- Two leaderboards with the same data. HUD.client.luau fills the rows from the
	-- server's LeaderboardState event; nothing here runs per frame.
	local function makeBoard(opts)
		local w, h, cf = opts.size.X, opts.size.Y, opts.cframe
		local postColor = Color3.fromRGB(48, 52, 108)
		local board = makePart(opts.name, opts.size, cf, Enum.Material.SmoothPlastic, Color3.fromRGB(16, 20, 46), false, 0)
		for _, x in opts.postX do
			local foot = cf * Vector3.new(x, -h / 2, 0)
			makePart("BoardPost", Vector3.new(0.8, foot.Y, 0.8), CFrame.new(foot.X, foot.Y / 2, foot.Z) * cf.Rotation, Enum.Material.SmoothPlastic, postColor, false, 0)
		end
		makePart("BoardTrimTop", Vector3.new(w + 0.4, 0.3, 0.85), cf * CFrame.new(0, h / 2 + 0.1, 0), Enum.Material.Neon, Color3.fromRGB(255, 214, 80), false, 0)
		makePart("BoardTrimBot", Vector3.new(w + 0.4, 0.3, 0.85), cf * CFrame.new(0, -h / 2 - 0.1, 0), Enum.Material.Neon, cyanTrim, false, 0)
		makePart("BoardTrimL", Vector3.new(0.3, h + 0.3, 0.85), cf * CFrame.new(-w / 2 - 0.05, 0, 0), Enum.Material.Neon, cyanTrim, false, 0)
		makePart("BoardTrimR", Vector3.new(0.3, h + 0.3, 0.85), cf * CFrame.new(w / 2 + 0.05, 0, 0), Enum.Material.Neon, violetTrim, false, 0)

		local bGui = Instance.new("SurfaceGui")
		bGui.Name = "LeaderboardGui"
		bGui.Face = Enum.NormalId.Back -- the +Z face
		bGui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
		bGui.PixelsPerStud = 36
		bGui.LightInfluence = 0
		bGui.MaxDistance = opts.maxDistance or 0 -- 0 = no limit
		bGui.Parent = board

		local bg = Instance.new("Frame")
		bg.Name = "Root"
		bg.Size = UDim2.fromScale(1, 1)
		bg.BackgroundColor3 = Color3.fromRGB(14, 18, 42)
		bg.BorderSizePixel = 0
		bg.Parent = bGui

		if opts.titleHeight > 0 then
			local title = Instance.new("TextLabel")
			title.Name = "Title"
			title.Size = UDim2.new(1, 0, 0, opts.titleHeight)
			title.BackgroundColor3 = Color3.fromRGB(24, 30, 68)
			title.BorderSizePixel = 0
			title.Font = Enum.Font.GothamBlack
			title.Text = "LEADERBOARD"
			title.TextColor3 = Color3.fromRGB(255, 220, 95)
			title.TextSize = 30
			title.Parent = bg
		end

		local rowH, textSize = opts.rowHeight, opts.textSize
		local function makeColumn(colName, headerText, headerColor, posX)
			local col = Instance.new("Frame")
			col.Name = colName
			col.Position = UDim2.new(posX, if posX == 0 then opts.margin else opts.margin / 2, 0, opts.titleHeight + 8)
			col.Size = UDim2.new(0.5, -opts.margin * 1.5, 1, -opts.titleHeight - 16)
			col.BackgroundColor3 = Color3.fromRGB(20, 25, 58)
			col.BorderSizePixel = 0
			col.Parent = bg
			local colCorner = Instance.new("UICorner")
			colCorner.CornerRadius = UDim.new(0, 8)
			colCorner.Parent = col

			local hdr = Instance.new("TextLabel")
			hdr.Name = "Header"
			hdr.Size = UDim2.new(1, 0, 0, opts.headerHeight)
			hdr.BackgroundTransparency = 1
			hdr.Font = Enum.Font.GothamBlack
			hdr.Text = headerText
			hdr.TextColor3 = headerColor
			hdr.TextSize = opts.headerText
			hdr.Parent = col

			local empty = Instance.new("TextLabel")
			empty.Name = "Empty"
			empty.Position = UDim2.fromOffset(10, opts.headerHeight + 12)
			empty.Size = UDim2.new(1, -20, 0, 60)
			empty.BackgroundTransparency = 1
			empty.Font = Enum.Font.GothamBold
			empty.Text = if colName == "WinsColumn" then "No wins yet" else "No KOs yet"
			empty.TextColor3 = Color3.fromRGB(165, 175, 215)
			empty.TextSize = textSize + 3
			empty.Visible = true
			empty.Parent = col

			for i = 1, opts.rows do
				local row = Instance.new("Frame")
				row.Name = "Row_" .. i
				row.Position = UDim2.fromOffset(opts.rowInset, opts.headerHeight + 4 + (i - 1) * (rowH + 3))
				row.Size = UDim2.new(1, -opts.rowInset * 2, 0, rowH)
				row.BackgroundColor3 = if i % 2 == 0 then Color3.fromRGB(26, 32, 70) else Color3.fromRGB(22, 28, 62)
				row.BorderSizePixel = 0
				row.Visible = false
				row.Parent = col
				local rc = Instance.new("UICorner")
				rc.CornerRadius = UDim.new(0, 5)
				rc.Parent = row

				local rank = Instance.new("TextLabel")
				rank.Name = "Rank"
				rank.Position = UDim2.fromOffset(6, 0)
				rank.Size = UDim2.new(0, opts.rankWidth, 1, 0)
				rank.BackgroundTransparency = 1
				rank.Font = Enum.Font.GothamBlack
				rank.Text = if opts.fitNames then tostring(i) else "#" .. i
				rank.TextColor3 = headerColor
				rank.TextSize = textSize
				rank.TextXAlignment = Enum.TextXAlignment.Left
				rank.Parent = row

				local nm = Instance.new("TextLabel")
				nm.Name = "PlayerName"
				nm.Position = UDim2.fromOffset(opts.rankWidth + 6, 0)
				nm.Size = UDim2.new(1, -opts.rankWidth - opts.valueWidth - 12, 1, 0)
				nm.BackgroundTransparency = 1
				nm.Font = Enum.Font.GothamBold
				nm.Text = ""
				nm.TextColor3 = Color3.fromRGB(240, 244, 255)
				nm.TextSize = textSize
				nm.TextXAlignment = Enum.TextXAlignment.Left
				if opts.fitNames then
					-- A long name gets smaller instead of losing its end.
					nm.Font = Enum.Font.SourceSansBold -- narrow, so most names keep full size
					nm.TextScaled = true
					local limit = Instance.new("UITextSizeConstraint")
					limit.MaxTextSize = textSize
					limit.MinTextSize = 8
					limit.Parent = nm
				else
					nm.TextTruncate = Enum.TextTruncate.AtEnd
				end
				nm.Parent = row

				local val = Instance.new("TextLabel")
				val.Name = "Value"
				val.AnchorPoint = Vector2.new(1, 0)
				val.Position = UDim2.new(1, -8, 0, 0)
				val.Size = UDim2.new(0, opts.valueWidth, 1, 0)
				val.BackgroundTransparency = 1
				val.Font = Enum.Font.GothamBlack
				val.Text = "0"
				val.TextColor3 = Color3.fromRGB(255, 255, 255)
				val.TextSize = if opts.fitNames then 25 else textSize + 1
				val.TextXAlignment = Enum.TextXAlignment.Right
				val.Parent = row
			end
		end

		makeColumn("WinsColumn", "TOP WINS", Color3.fromRGB(255, 214, 80), 0)
		makeColumn("KOsColumn", "TOP KOs", Color3.fromRGB(64, 225, 255), 0.5)
	end

	-- Single lobby leaderboard: in the front corner, facing the seats and the spot
	-- where knocked-out players arrive. Bigger rows so a phone can read it.
	local frontPos = center + L.BoardOffset
	makeBoard({
		name = "LeaderboardFront",
		size = L.BoardSize,
		-- The rows are on the +Z face, and lookAt aims -Z, so aim away from the viewer.
		cframe = CFrame.lookAt(frontPos, frontPos - L.BoardTurn),
		postX = { -L.BoardSize.X / 2 + 1, L.BoardSize.X / 2 - 1 },
		rows = 8, rowHeight = 41, rowInset = 4, textSize = 31, rankWidth = 24, valueWidth = 66,
		titleHeight = 0, headerHeight = 46, headerText = 34, margin = 6, fitNames = true,
		maxDistance = 90, -- not drawn for players in the arena
	})

	-- Live Launch Gift counter board on the north side of the lobby, facing spawn (+Z)
	-- and visible across the deck with tall phone-readable text. Clear of the
	-- single LeaderboardFront (-13.5, -15.5), SpectatePad (-10, 11), and VipLounge.
	table.clear(launchGiftLabels)
	local lgFolder = Instance.new("Folder")
	lgFolder.Name = "LaunchGiftBoard"
	lgFolder.Parent = lobbyFolder
	local lgGold = Color3.fromRGB(255, 214, 80)
	local lgDark = Color3.fromRGB(24, 16, 40)
	local lgPos = center + Vector3.new(-0.5, 7.2, -20.6)
	local lgSize = Vector3.new(11.6, 5.4, 0.55)
	for _, px in { -4.4, 4.4 } do
		makePart("LaunchGiftPost", Vector3.new(0.45, 5.0, 0.45), CFrame.new(center + Vector3.new(-0.5 + px, 2.5, -20.6)), Enum.Material.Metal, Color3.fromRGB(218, 168, 46), true, 0, lgFolder)
	end
	local lgBoard = makePart("LaunchGiftPanel", lgSize, CFrame.new(lgPos), Enum.Material.SmoothPlastic, lgDark, true, 0, lgFolder)
	makePart("LaunchGiftTrimTop", Vector3.new(lgSize.X + 0.3, 0.24, lgSize.Z + 0.16), CFrame.new(lgPos + Vector3.new(0, lgSize.Y / 2, 0)), Enum.Material.Neon, lgGold, false, 0, lgFolder)
	makePart("LaunchGiftTrimBot", Vector3.new(lgSize.X + 0.3, 0.24, lgSize.Z + 0.16), CFrame.new(lgPos + Vector3.new(0, -lgSize.Y / 2, 0)), Enum.Material.Neon, lgGold, false, 0, lgFolder)
	makePart("LaunchGiftTrimL", Vector3.new(0.24, lgSize.Y + 0.24, lgSize.Z + 0.16), CFrame.new(lgPos + Vector3.new(-lgSize.X / 2, 0, 0)), Enum.Material.Neon, lgGold, false, 0, lgFolder)
	makePart("LaunchGiftTrimR", Vector3.new(0.24, lgSize.Y + 0.24, lgSize.Z + 0.16), CFrame.new(lgPos + Vector3.new(lgSize.X / 2, 0, 0)), Enum.Material.Neon, lgGold, false, 0, lgFolder)
	for _, face in { Enum.NormalId.Back, Enum.NormalId.Front } do
		local lgGui = Instance.new("SurfaceGui")
		lgGui.Name = "LaunchGiftGui_" .. face.Name
		lgGui.Face = face
		lgGui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
		lgGui.PixelsPerStud = 48
		lgGui.MaxDistance = 110
		lgGui.LightInfluence = 0
		lgGui.Parent = lgBoard

		local header = Instance.new("TextLabel")
		header.Name = "Header"
		header.BackgroundTransparency = 1
		header.Position = UDim2.fromScale(0.04, 0.06)
		header.Size = UDim2.fromScale(0.92, 0.24)
		header.Font = Enum.Font.FredokaOne
		header.Text = "★ LAUNCH GIFT ★"
		header.TextColor3 = lgGold
		header.TextScaled = true
		header.Parent = lgGui

		local countLbl = Instance.new("TextLabel")
		countLbl.Name = "Count"
		countLbl.BackgroundTransparency = 1
		countLbl.Position = UDim2.fromScale(0.04, 0.30)
		countLbl.Size = UDim2.fromScale(0.92, 0.42)
		countLbl.Font = Enum.Font.FredokaOne
		countLbl.Text = "— / 100 CLAIMED"
		countLbl.TextColor3 = Color3.new(1, 1, 1)
		countLbl.TextScaled = true
		countLbl.Parent = lgGui
		local countStroke = Instance.new("UIStroke")
		countStroke.Color = Color3.fromRGB(32, 18, 4)
		countStroke.Thickness = 3
		countStroke.Parent = countLbl

		local subLbl = Instance.new("TextLabel")
		subLbl.Name = "Sub"
		subLbl.BackgroundTransparency = 1
		subLbl.Position = UDim2.fromScale(0.04, 0.72)
		subLbl.Size = UDim2.fromScale(0.92, 0.22)
		subLbl.Font = Enum.Font.GothamBlack
		subLbl.Text = "FREE SEASON 1 PREMIUM PASS"
		subLbl.TextColor3 = Color3.fromRGB(120, 235, 160)
		subLbl.TextScaled = true
		subLbl.Parent = lgGui

		table.insert(launchGiftLabels, { count = countLbl, sub = subLbl })
	end

	-- Grand VIP Lounge: elevated warm-gold south-east terrace (11.4 x 13.6 studs)
	-- with red carpet runner, draped gold ropes, gold "VIP" entrance arch, plush
	-- dark-velvet sofas & armchairs (6 VIP-only seats), round gold-rimmed cocktail
	-- tables with warm lamps, and a tiered gold chandelier with a warm spotlight.
	-- Clear of the spectate pad (-10, 11), single LeaderboardFront, spawn (0, 0),
	-- and back viewing step (+7.5). Non-VIPs can walk through and read the sign.
	table.clear(vipSeats)
	local vipCfg = Config.Vip or {}
	local vipGold = vipCfg.Color or Color3.fromRGB(255, 214, 80)
	local brass = Color3.fromRGB(218, 168, 46)
	local darkMarble = Color3.fromRGB(26, 17, 28)
	local crimson = Color3.fromRGB(148, 22, 34)
	local deepVelvet = Color3.fromRGB(52, 20, 34)
	local espresso = Color3.fromRGB(36, 16, 24)
	local warmBulb = Color3.fromRGB(255, 228, 145)
	local vipBase = center + (vipCfg.LoungeCenter or Vector3.new(1.5, 0, 14.3))
	local vipFolder = Instance.new("Folder")
	vipFolder.Name = "VipLounge"
	vipFolder.Parent = lobbyFolder

	local lw, ld, platH = 11.4, 13.6, 0.55
	local floorY = platH
	local topCenter = vipBase + Vector3.new(0, floorY, 0)

	-- Elevated dark-marble terrace with thick gold trim and warm underglow.
	makePart("VipPlatform", Vector3.new(lw, platH, ld), CFrame.new(vipBase + Vector3.new(0, platH / 2, 0)), Enum.Material.Marble, darkMarble, true, 0, vipFolder)
	local trimT, trimH = 0.28, 0.16
	makePart("VipTrimN", Vector3.new(lw + trimT * 2, trimH, trimT), CFrame.new(vipBase + Vector3.new(0, platH - 0.04, -ld / 2)), Enum.Material.Neon, vipGold, false, 0.05, vipFolder)
	makePart("VipTrimS", Vector3.new(lw + trimT * 2, trimH, trimT), CFrame.new(vipBase + Vector3.new(0, platH - 0.04, ld / 2)), Enum.Material.Neon, vipGold, false, 0.05, vipFolder)
	makePart("VipTrimE", Vector3.new(trimT, trimH, ld + trimT * 2), CFrame.new(vipBase + Vector3.new(lw / 2, platH - 0.04, 0)), Enum.Material.Neon, vipGold, false, 0.05, vipFolder)
	makePart("VipTrimW", Vector3.new(trimT, trimH, ld + trimT * 2), CFrame.new(vipBase + Vector3.new(-lw / 2, platH - 0.04, 0)), Enum.Material.Neon, vipGold, false, 0.05, vipFolder)

	-- Subtle thin brass skirt below the neon rim so the platform reads solid & expensive.
	makePart("VipBaseRimN", Vector3.new(lw + 0.18, 0.22, 0.18), CFrame.new(vipBase + Vector3.new(0, 0.11, -ld / 2)), Enum.Material.Metal, brass, false, 0, vipFolder)
	makePart("VipBaseRimS", Vector3.new(lw + 0.18, 0.22, 0.18), CFrame.new(vipBase + Vector3.new(0, 0.11, ld / 2)), Enum.Material.Metal, brass, false, 0, vipFolder)
	makePart("VipBaseRimE", Vector3.new(0.18, 0.22, ld + 0.18), CFrame.new(vipBase + Vector3.new(lw / 2, 0.11, 0)), Enum.Material.Metal, brass, false, 0, vipFolder)
	makePart("VipBaseRimW", Vector3.new(0.18, 0.22, ld + 0.18), CFrame.new(vipBase + Vector3.new(-lw / 2, 0.11, 0)), Enum.Material.Metal, brass, false, 0, vipFolder)

	-- Entry step + grand red carpet runner leading out toward the lobby center.
	local entryX = -1.2 -- centered slightly west inside the lounge
	makePart("VipStep", Vector3.new(4.4, platH * 0.5, 1.3), CFrame.new(vipBase + Vector3.new(entryX, platH * 0.25, -ld / 2 - 0.6)), Enum.Material.Marble, darkMarble, true, 0, vipFolder)
	makePart("VipStepTrim", Vector3.new(4.5, 0.1, 0.18), CFrame.new(vipBase + Vector3.new(entryX, platH * 0.5 - 0.02, -ld / 2 - 1.25)), Enum.Material.Neon, vipGold, false, 0.05, vipFolder)

	-- Inner crimson velvet rug across the terrace.
	makePart("VipInnerRug", Vector3.new(lw - 1.6, 0.06, ld - 1.6), CFrame.new(topCenter + Vector3.new(0, 0.03, 0)), Enum.Material.Fabric, crimson, false, 0, vipFolder)
	makePart("VipRugTrimN", Vector3.new(lw - 1.5, 0.07, 0.16), CFrame.new(topCenter + Vector3.new(0, 0.035, -(ld - 1.6) / 2)), Enum.Material.Metal, brass, false, 0, vipFolder)
	makePart("VipRugTrimS", Vector3.new(lw - 1.5, 0.07, 0.16), CFrame.new(topCenter + Vector3.new(0, 0.035, (ld - 1.6) / 2)), Enum.Material.Metal, brass, false, 0, vipFolder)
	makePart("VipRugTrimE", Vector3.new(0.16, 0.07, ld - 1.5), CFrame.new(topCenter + Vector3.new((lw - 1.6) / 2, 0.035, 0)), Enum.Material.Metal, brass, false, 0, vipFolder)
	makePart("VipRugTrimW", Vector3.new(0.16, 0.07, ld - 1.5), CFrame.new(topCenter + Vector3.new(-(lw - 1.6) / 2, 0.035, 0)), Enum.Material.Metal, brass, false, 0, vipFolder)

	-- Red carpet runner rolling out onto the main lobby floor toward spawn (0, 0).
	local runnerLen = 7.4
	local runnerZ = -ld / 2 - 1.25 - runnerLen / 2
	makePart("VipCarpetRunner", Vector3.new(3.6, 0.06, runnerLen), CFrame.new(vipBase + Vector3.new(entryX, 0.03, runnerZ)), Enum.Material.Fabric, crimson, false, 0, vipFolder)
	makePart("VipRunnerTrimL", Vector3.new(0.18, 0.075, runnerLen + 0.1), CFrame.new(vipBase + Vector3.new(entryX - 1.85, 0.035, runnerZ)), Enum.Material.Neon, vipGold, false, 0.15, vipFolder)
	makePart("VipRunnerTrimR", Vector3.new(0.18, 0.075, runnerLen + 0.1), CFrame.new(vipBase + Vector3.new(entryX + 1.85, 0.035, runnerZ)), Enum.Material.Neon, vipGold, false, 0.15, vipFolder)
	makePart("VipRunnerEnd", Vector3.new(3.88, 0.075, 0.18), CFrame.new(vipBase + Vector3.new(entryX, 0.035, runnerZ - runnerLen / 2)), Enum.Material.Neon, vipGold, false, 0.15, vipFolder)

	-- Gold entrance arch with double-sided dark-velvet & gold "VIP" sign.
	local archZ = -ld / 2 + 0.25
	local archLeftX, archRightX = entryX - 2.35, entryX + 2.35
	local archH = 4.9
	local beamBotY = archH - 0.4
	local pillarH = beamBotY - 0.36 -- stops cleanly under the bottom sign beam (no face clipping)
	for _, ax in { archLeftX, archRightX } do
		makePart("VipArchBase", Vector3.new(0.78, 0.36, 0.78), CFrame.new(topCenter + Vector3.new(ax, 0.18, archZ)), Enum.Material.Metal, brass, true, 0, vipFolder)
		makePart("VipArchPillar", Vector3.new(0.46, pillarH, 0.46), CFrame.new(topCenter + Vector3.new(ax, 0.36 + pillarH / 2, archZ)), Enum.Material.Metal, Color3.fromRGB(48, 30, 26), true, 0, vipFolder)
		makePart("VipArchStrip", Vector3.new(0.5, pillarH - 0.16, 0.12), CFrame.new(topCenter + Vector3.new(ax, 0.36 + pillarH / 2, archZ - 0.22)), Enum.Material.Neon, vipGold, false, 0.1, vipFolder)
		local orb = makePart("VipArchFinial", Vector3.new(0.55, 0.55, 0.55), CFrame.new(topCenter + Vector3.new(ax, archH + 1.06, archZ)), Enum.Material.Neon, warmBulb, false, 0, vipFolder)
		orb.Shape = Enum.PartType.Ball
	end
	local signW = (archRightX - archLeftX) + 0.6
	local signPart = makePart("VipArchSign", Vector3.new(signW, 1.15, 0.48), CFrame.new(topCenter + Vector3.new(entryX, archH + 0.22, archZ)), Enum.Material.SmoothPlastic, Color3.fromRGB(26, 14, 24), false, 0, vipFolder)
	makePart("VipArchBeamTop", Vector3.new(signW + 0.2, 0.16, 0.56), CFrame.new(topCenter + Vector3.new(entryX, archH + 0.84, archZ)), Enum.Material.Neon, vipGold, false, 0, vipFolder)
	makePart("VipArchBeamBot", Vector3.new(signW + 0.2, 0.14, 0.56), CFrame.new(topCenter + Vector3.new(entryX, beamBotY, archZ)), Enum.Material.Neon, vipGold, false, 0, vipFolder)
	for _, face in { Enum.NormalId.Front, Enum.NormalId.Back } do
		local signGui = Instance.new("SurfaceGui")
		signGui.Name = "VipSignGui_" .. face.Name
		signGui.Face = face
		signGui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
		signGui.PixelsPerStud = 48
		signGui.LightInfluence = 0
		signGui.Parent = signPart
		local signPad = Instance.new("UIPadding")
		signPad.PaddingLeft = UDim.new(0, 14)
		signPad.PaddingRight = UDim.new(0, 14)
		signPad.PaddingTop = UDim.new(0, 4)
		signPad.PaddingBottom = UDim.new(0, 4)
		signPad.Parent = signGui
		local lbl = Instance.new("TextLabel")
		lbl.Size = UDim2.fromScale(1, 1)
		lbl.BackgroundTransparency = 1
		lbl.Font = Enum.Font.FredokaOne
		lbl.Text = "★ VIP LOUNGE ★"
		lbl.TextColor3 = vipGold
		lbl.TextScaled = true
		lbl.Parent = signGui
		local st = Instance.new("UIStroke")
		st.Color = Color3.fromRGB(28, 16, 4)
		st.Thickness = 2
		st.Parent = lbl
	end

	-- Brass stanchions with heavy bases & slightly draped gold ropes.
	local postH = 2.15
	local halfW, halfD = lw / 2 - 0.25, ld / 2 - 0.25
	local function addPost(off)
		local base = makePart("VipPostBase", Vector3.new(0.2, 0.72, 0.72), CFrame.new(topCenter + off + Vector3.new(0, 0.1, 0)) * CFrame.Angles(0, 0, math.rad(90)), Enum.Material.Metal, brass, false, 0, vipFolder)
		base.Shape = Enum.PartType.Cylinder
		local post = makePart("VipPost", Vector3.new(0.24, postH, 0.24), CFrame.new(topCenter + off + Vector3.new(0, postH / 2 + 0.1, 0)), Enum.Material.Metal, brass, true, 0, vipFolder)
		post.CanQuery = true
		local cap = makePart("VipPostCap", Vector3.new(0.36, 0.36, 0.36), CFrame.new(topCenter + off + Vector3.new(0, postH + 0.24, 0)), Enum.Material.Neon, vipGold, false, 0, vipFolder)
		cap.Shape = Enum.PartType.Ball
	end
	local function addDrapedRope(a, b)
		local segs, sag = 3, 0.28
		local pA, pB = topCenter + a, topCenter + b
		for i = 0, segs - 1 do
			local t0, t1 = i / segs, (i + 1) / segs
			local s0 = pA:Lerp(pB, t0) - Vector3.new(0, sag * math.sin(t0 * math.pi), 0)
			local s1 = pA:Lerp(pB, t1) - Vector3.new(0, sag * math.sin(t1 * math.pi), 0)
			local mid = (s0 + s1) / 2
			makePart("VipRope", Vector3.new(0.14, 0.14, (s1 - s0).Magnitude + 0.04), CFrame.lookAt(mid, s1), Enum.Material.Neon, vipGold, false, 0.12, vipFolder)
		end
	end
	local pNW = Vector3.new(-halfW, 0, -halfD)
	local pSW = Vector3.new(-halfW, 0, halfD)
	local pWM = Vector3.new(-halfW, 0, 0)
	local pNE = Vector3.new(halfW, 0, -halfD)
	local pSE = Vector3.new(halfW, 0, halfD)
	local pEM = Vector3.new(halfW, 0, 0)
	local pSM = Vector3.new(0, 0, halfD)
	for _, off in { pNW, pWM, pSW, pSM, pSE, pEM, pNE } do
		addPost(off)
	end
	local ry = 1.75
	local ropeH = Vector3.new(0, ry, 0)
	addDrapedRope(pNW + ropeH, pWM + ropeH)
	addDrapedRope(pWM + ropeH, pSW + ropeH)
	addDrapedRope(pSW + ropeH, pSM + ropeH)
	addDrapedRope(pSM + ropeH, pSE + ropeH)
	addDrapedRope(pSE + ropeH, pEM + ropeH)
	addDrapedRope(pEM + ropeH, pNE + ropeH)
	-- North shoulder ropes flanking the entrance arch.
	addDrapedRope(pNW + ropeH, Vector3.new(archLeftX, ry, -halfD))
	addDrapedRope(Vector3.new(archRightX, ry, -halfD), pNE + ropeH)

	-- Helper to build a plush dark-leather/velvet VIP seat (armrests + gold trim).
	local seatIdx = 0
	local function addPlushSeat(localPos, lookDir, armLeft, armRight)
		seatIdx += 1
		local seatWorld = topCenter + localPos
		local seatCf = CFrame.lookAt(seatWorld, seatWorld + lookDir)
		-- Dark espresso base plinth + gold rim sitting flush on the rug/platform
		makePart("VipSeatBase_" .. seatIdx, Vector3.new(2.3, 0.5, 2.2), seatCf * CFrame.new(0, -0.49, 0), Enum.Material.SmoothPlastic, espresso, true, 0, vipFolder)
		makePart("VipSeatGoldBase_" .. seatIdx, Vector3.new(2.4, 0.1, 2.3), seatCf * CFrame.new(0, -0.77, 0), Enum.Material.Metal, brass, false, 0, vipFolder)
		-- Real Roblox Seat cushion
		local seat = Instance.new("Seat")
		seat.Name = "VipSeat_" .. tostring(seatIdx)
		seat.Anchored = true
		seat.CanCollide = true
		seat.Size = Vector3.new(2.2, 0.48, 2.05)
		seat.CFrame = seatCf
		seat.Material = Enum.Material.Fabric
		seat.Color = deepVelvet
		seat.TopSurface = Enum.SurfaceType.Smooth
		seat.BottomSurface = Enum.SurfaceType.Smooth
		seat.Parent = vipFolder
		table.insert(vipSeats, seat)
		-- Tufted backrest + gold crest trim
		makePart("VipSeatBack_" .. seatIdx, Vector3.new(2.26, 1.55, 0.46), seatCf * CFrame.new(0, 0.85, 0.92), Enum.Material.Fabric, deepVelvet, true, 0, vipFolder)
		makePart("VipSeatCrest_" .. seatIdx, Vector3.new(2.34, 0.16, 0.52), seatCf * CFrame.new(0, 1.66, 0.92), Enum.Material.Neon, vipGold, false, 0.1, vipFolder)
		if armLeft then
			makePart("VipArmL_" .. seatIdx, Vector3.new(0.42, 0.72, 2.15), seatCf * CFrame.new(-1.2, 0.25, 0.05), Enum.Material.Fabric, espresso, true, 0, vipFolder)
			makePart("VipArmTrimL_" .. seatIdx, Vector3.new(0.46, 0.1, 2.18), seatCf * CFrame.new(-1.2, 0.62, 0.05), Enum.Material.Metal, brass, false, 0, vipFolder)
		end
		if armRight then
			makePart("VipArmR_" .. seatIdx, Vector3.new(0.42, 0.72, 2.15), seatCf * CFrame.new(1.2, 0.25, 0.05), Enum.Material.Fabric, espresso, true, 0, vipFolder)
			makePart("VipArmTrimR_" .. seatIdx, Vector3.new(0.46, 0.1, 2.18), seatCf * CFrame.new(1.2, 0.62, 0.05), Enum.Material.Metal, brass, false, 0, vipFolder)
		end
	end

	-- 6 plush VIP seats: two 2-seat velvet sofas along the east side facing the
	-- arena (-X), plus two club armchairs along the south side facing north (-Z).
	-- For lookDir (-1,0,0), seat-local +X is -Z (north) and -X is +Z (south).
	local sofaBackX = halfW - 1.55
	addPlushSeat(Vector3.new(sofaBackX, 0.82, -3.6), Vector3.new(-1, 0, 0), false, true) -- Sofa 1 north outer arm
	addPlushSeat(Vector3.new(sofaBackX, 0.82, -1.4), Vector3.new(-1, 0, 0), true, false) -- Sofa 1 south outer arm
	addPlushSeat(Vector3.new(sofaBackX, 0.82, 1.0), Vector3.new(-1, 0, 0), false, true) -- Sofa 2 north outer arm
	addPlushSeat(Vector3.new(sofaBackX, 0.82, 3.2), Vector3.new(-1, 0, 0), true, false) -- Sofa 2 south outer arm
	addPlushSeat(Vector3.new(-3.3, 0.82, halfD - 1.4), Vector3.new(0, 0, -1), true, true) -- Club chair south-west
	addPlushSeat(Vector3.new(-0.1, 0.82, halfD - 1.4), Vector3.new(0, 0, -1), true, true) -- Club chair south-east

	-- Two round dark-marble cocktail tables with gold rims + glowing table lamps.
	for idx, tOff in { Vector3.new(0.85, 0, -2.5), Vector3.new(0.5, 0, 2.0) } do
		local tBase = topCenter + tOff
		local ped = makePart("VipTablePed_" .. idx, Vector3.new(1.3, 0.34, 0.34), CFrame.new(tBase + Vector3.new(0, 0.65, 0)) * CFrame.Angles(0, 0, math.rad(90)), Enum.Material.Metal, brass, true, 0, vipFolder)
		ped.Shape = Enum.PartType.Cylinder
		local foot = makePart("VipTableFoot_" .. idx, Vector3.new(0.14, 1.35, 1.35), CFrame.new(tBase + Vector3.new(0, 0.08, 0)) * CFrame.Angles(0, 0, math.rad(90)), Enum.Material.Metal, brass, false, 0, vipFolder)
		foot.Shape = Enum.PartType.Cylinder
		local rim = makePart("VipTableRim_" .. idx, Vector3.new(0.16, 2.35, 2.35), CFrame.new(tBase + Vector3.new(0, 1.3, 0)) * CFrame.Angles(0, 0, math.rad(90)), Enum.Material.Neon, vipGold, false, 0.1, vipFolder)
		rim.Shape = Enum.PartType.Cylinder
		local top = makePart("VipTableTop_" .. idx, Vector3.new(0.2, 2.15, 2.15), CFrame.new(tBase + Vector3.new(0, 1.32, 0)) * CFrame.Angles(0, 0, math.rad(90)), Enum.Material.Marble, darkMarble, true, 0, vipFolder)
		top.Shape = Enum.PartType.Cylinder
		-- Warm gold tabletop lamp
		local stem = makePart("VipLampStem_" .. idx, Vector3.new(0.55, 0.12, 0.12), CFrame.new(tBase + Vector3.new(0, 1.66, 0)) * CFrame.Angles(0, 0, math.rad(90)), Enum.Material.Metal, brass, false, 0, vipFolder)
		stem.Shape = Enum.PartType.Cylinder
		local shade = makePart("VipLampShade_" .. idx, Vector3.new(0.42, 0.62, 0.62), CFrame.new(tBase + Vector3.new(0, 2.02, 0)) * CFrame.Angles(0, 0, math.rad(90)), Enum.Material.Neon, warmBulb, false, 0.1, vipFolder)
		shade.Shape = Enum.PartType.Cylinder
		local tLight = Instance.new("PointLight")
		tLight.Color = warmBulb
		tLight.Brightness = 1.8
		tLight.Range = 9
		tLight.Shadows = false
		tLight.Parent = shade
	end

	-- Overhead hollow two-tier gold chandelier with 8 warm bulbs + warm spotlight.
	local chanPos = topCenter + Vector3.new(0.3, 9.4, 0.2)
	local chanCenter = makePart("VipChandelierHub", Vector3.new(0.5, 0.85, 0.85), CFrame.new(chanPos + Vector3.new(0, 0.35, 0)) * CFrame.Angles(0, 0, math.rad(90)), Enum.Material.Metal, brass, false, 0, vipFolder)
	chanCenter.Shape = Enum.PartType.Cylinder
	local chanStem = makePart("VipChandelierStem", Vector3.new(1.1, 0.16, 0.16), CFrame.new(chanPos + Vector3.new(0, -0.05, 0)) * CFrame.Angles(0, 0, math.rad(90)), Enum.Material.Metal, brass, false, 0, vipFolder)
	chanStem.Shape = Enum.PartType.Cylinder
	local chanFinial = makePart("VipChandelierFinial", Vector3.new(0.42, 0.42, 0.42), CFrame.new(chanPos + Vector3.new(0, -0.72, 0)), Enum.Material.Neon, warmBulb, false, 0, vipFolder)
	chanFinial.Shape = Enum.PartType.Ball
	local function addChandelierRing(radius, yOff, segs, thick, mat, col, prefix)
		for i = 0, segs - 1 do
			local a0 = i * (2 * math.pi / segs)
			local a1 = (i + 1) * (2 * math.pi / segs)
			local p0 = chanPos + Vector3.new(math.cos(a0) * radius, yOff, math.sin(a0) * radius)
			local p1 = chanPos + Vector3.new(math.cos(a1) * radius, yOff, math.sin(a1) * radius)
			makePart(prefix .. i, Vector3.new(thick, thick, (p1 - p0).Magnitude + thick * 0.6), CFrame.lookAt((p0 + p1) / 2, p1), mat, col, false, 0.05, vipFolder)
		end
	end
	addChandelierRing(2.65, -0.35, 16, 0.18, Enum.Material.Neon, vipGold, "VipChanOuter_")
	addChandelierRing(1.35, 0.0, 12, 0.14, Enum.Material.Metal, brass, "VipChanInner_")
	for k = 0, 7 do
		local a = k * (math.pi / 4)
		local bPos = chanPos + Vector3.new(math.cos(a) * 2.65, -0.68, math.sin(a) * 2.65)
		local bulb = makePart("VipBulb_" .. k, Vector3.new(0.36, 0.44, 0.36), CFrame.new(bPos), Enum.Material.Neon, warmBulb, false, 0.05, vipFolder)
		bulb.Shape = Enum.PartType.Ball
		if k % 2 == 0 then
			local spokeTop = chanPos + Vector3.new(0, 0.35, 0)
			local spokeEnd = chanPos + Vector3.new(math.cos(a) * 2.65, -0.35, math.sin(a) * 2.65)
			makePart("VipChanSpoke_" .. k, Vector3.new(0.08, 0.08, (spokeEnd - spokeTop).Magnitude), CFrame.lookAt((spokeTop + spokeEnd) / 2, spokeEnd), Enum.Material.Metal, brass, false, 0, vipFolder)
		end
	end
	local spotHolder = makePart("VipSpotlight", Vector3.new(0.3, 0.3, 0.3), CFrame.new(chanPos + Vector3.new(0, -0.6, 0)), Enum.Material.SmoothPlastic, Color3.new(0, 0, 0), false, 1, vipFolder)
	local spot = Instance.new("SpotLight")
	spot.Face = Enum.NormalId.Bottom
	spot.Angle = 110
	spot.Range = 22
	spot.Brightness = 3.2
	spot.Color = Color3.fromRGB(255, 212, 120)
	spot.Shadows = false
	spot.Parent = spotHolder

	-- Subtle warm gold ambient sparkle drift (very low rate, phone-friendly).
	local sparkleHost = makePart("VipSparkles", Vector3.new(lw - 2, 0.2, ld - 2), CFrame.new(topCenter + Vector3.new(0, 1.5, 0)), Enum.Material.SmoothPlastic, Color3.new(0, 0, 0), false, 1, vipFolder)
	local sp = Instance.new("ParticleEmitter")
	sp.Color = ColorSequence.new(vipGold, warmBulb)
	sp.Rate = 4
	sp.Lifetime = NumberRange.new(2.2, 3.8)
	sp.Speed = NumberRange.new(0.8, 1.8)
	sp.EmissionDirection = Enum.NormalId.Top
	sp.SpreadAngle = Vector2.new(12, 12)
	sp.LightEmission = 1
	sp.LightInfluence = 0
	sp.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0),
		NumberSequenceKeypoint.new(0.3, 0.2),
		NumberSequenceKeypoint.new(1, 0),
	})
	sp.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1),
		NumberSequenceKeypoint.new(0.25, 0.25),
		NumberSequenceKeypoint.new(1, 1),
	})
	sp.Parent = sparkleHost
end

-- The centre core is one big solid cylinder. It is treated as ring 0.
local function buildCore()
	local core = Instance.new("Part")
	core.Name = "Core"
	core.Shape = Enum.PartType.Cylinder
	core.Anchored = true
	core.Size = Vector3.new(A.TileThickness, A.CoreRadius * 2, A.CoreRadius * 2)
	-- A Cylinder's flat faces are on its X axis. Rotate it so the axis is vertical.
	-- Slight +0.02 Y lift keeps Ring 1's inner tile corners cleanly tucked beneath the core circle.
	core.CFrame = CFrame.new(A.Center + Vector3.new(0, -A.TileThickness / 2 + 0.02, 0)) * CFrame.Angles(0, 0, math.rad(90))
	core.Material = Enum.Material.SmoothPlastic
	core.Color = A.CoreColor
	core.TopSurface = Enum.SurfaceType.Smooth
	core.BottomSurface = Enum.SurfaceType.Smooth
	core.CastShadow = false
	core.Parent = tileFolder
	ringColor[0] = A.CoreColor

	-- A glowing disc on top. It is welded to the core, so it falls with it.
	local emblem = Instance.new("Part")
	emblem.Name = "CoreEmblem"
	emblem.Shape = Enum.PartType.Cylinder
	emblem.Anchored = false
	emblem.CanCollide = false
	emblem.Massless = true
	emblem.CastShadow = false
	emblem.Size = Vector3.new(0.12, A.CoreRadius * 1.3, A.CoreRadius * 1.3)
	emblem.CFrame = CFrame.new(A.Center + Vector3.new(0, 0.04, 0)) * CFrame.Angles(0, 0, math.rad(90))
	emblem.Material = Enum.Material.Neon
	emblem.Color = A.EmblemColor
	emblem.Parent = core

	local weld = Instance.new("WeldConstraint")
	weld.Part0 = core
	weld.Part1 = emblem
	weld.Parent = core

	-- Glowing cyan neon halo ring around the edge of the safe core.
	local rimSegments = 16
	local rimRadius = A.CoreRadius - 0.35
	local segLen = 2 * rimRadius * math.sin(math.pi / rimSegments) + 0.18
	for i = 0, rimSegments - 1 do
		local angle = (i + 0.5) * (2 * math.pi / rimSegments)
		local dir = Vector3.new(math.cos(angle), 0, math.sin(angle))
		local rim = Instance.new("Part")
		rim.Name = "CoreRim"
		rim.Anchored = false
		rim.CanCollide = false
		rim.CanQuery = false
		rim.CanTouch = false
		rim.Massless = true
		rim.CastShadow = false
		rim.Size = Vector3.new(segLen, 0.28, 0.62)
		rim.CFrame = CFrame.lookAt(A.Center + dir * rimRadius + Vector3.new(0, 0.05, 0), A.Center + dir * (rimRadius + 1) + Vector3.new(0, 0.05, 0))
		rim.Material = Enum.Material.Neon
		rim.Color = A.EmblemColor
		rim.Parent = core
		local rw = Instance.new("WeldConstraint")
		rw.Part0 = core
		rw.Part1 = rim
		rw.Parent = core
	end

	return core
end

-- One ring of separate tiles plus a bright neon outer rim per tile.
local function buildTileRing(ringIndex)
	local parts = {}
	local rims = {}
	local centers = {}
	local radius = A.CoreRadius + (ringIndex - 0.5) * A.TileDepth
	local outerRadius = radius + A.TileDepth / 2
	local count = math.max(3, math.floor((2 * math.pi * radius) / A.TileDepth))
	-- Size tiles to the OUTER ring chord so no wedge/V-shaped gaps appear.
	local outerWidth = 2 * outerRadius * math.sin(math.pi / count) + 0.2
	local color = A.RingColors[(ringIndex - 1) % #A.RingColors + 1]
	local rimColor = color:Lerp(Color3.new(1, 1, 1), 0.08)
	local rng = Random.new(ringIndex * 7919)

	for i = 0, count - 1 do
		local angle = (i + 0.5) * (2 * math.pi / count)
		local direction = Vector3.new(math.cos(angle), 0, math.sin(angle))
		-- Tiny alternating height bias prevents Z-fighting where inner corners overlap.
		local yBias = (i % 2) * 0.004
		local position = A.Center + direction * radius + Vector3.new(0, -A.TileThickness / 2 + yBias, 0)

		local tile = Instance.new("Part")
		tile.Name = "Tile_R" .. ringIndex
		tile.Anchored = true
		-- X runs along the ring (outer arc width closes V-gaps), Z runs across the ring (depth).
		tile.Size = Vector3.new(outerWidth, A.TileThickness, A.TileDepth - 0.12)
		tile.CFrame = CFrame.lookAt(position, position + direction)
		tile.Material = Enum.Material.SmoothPlastic
		-- A small brightness change per tile stops the floor from looking flat.
		local shade = 0.88 + rng:NextNumber() * 0.18
		tile.Color = Color3.new(math.min(color.R * shade, 1), math.min(color.G * shade, 1), math.min(color.B * shade, 1))
		tile.TopSurface = Enum.SurfaceType.Smooth
		tile.BottomSurface = Enum.SurfaceType.Smooth
		tile.CastShadow = false -- cheaper on phones
		tile:SetAttribute("Ring", ringIndex)
		tile.Parent = tileFolder

		-- Crisp glowing neon trim along the outer edge of the ring.
		-- Local -Z points outward along "direction".
		local rim = Instance.new("Part")
		rim.Name = "OuterRim"
		rim.Anchored = true
		rim.CanCollide = false
		rim.CanQuery = false
		rim.CanTouch = false
		rim.CastShadow = false
		rim.Size = Vector3.new(outerWidth + 0.08, 0.28, 0.5)
		rim.CFrame = tile.CFrame * CFrame.new(0, A.TileThickness / 2 - 0.1, -(A.TileDepth - 0.12) / 2 + 0.18)
		rim.Material = Enum.Material.Neon
		rim.Color = rimColor
		rim:SetAttribute("Ring", ringIndex)
		rim:SetAttribute("BaseColor", rimColor)
		rim.Parent = tileFolder

		table.insert(parts, tile)
		table.insert(rims, rim)
		table.insert(centers, A.Center + direction * radius) -- y = arena top surface
	end

	ringColor[ringIndex] = color
	rimsByRing[ringIndex] = rims
	ringCenters[ringIndex] = centers
	return parts
end

-- ============================================================================
-- Warning and drop
-- ============================================================================

-- Stop the warning that is running now (if any).
-- restoreColor = true puts the tiles back to their normal ring colour.
local function cancelWarning(restoreColor)
	if not warning then
		return
	end
	if warning.connection then
		warning.connection:Disconnect()
	end
	for _, part in warning.parts do
		if part.Parent then
			local base = warning.baseCFrames[part]
			if base then
				part.CFrame = base
			end
			if restoreColor then
				part.Color = ringColor[warning.ring] or part.Color
			end
		end
	end
	if warning.rims then
		for _, rim in warning.rims do
			if rim.Parent then
				rim:SetAttribute("Warning", nil)
				local base = warning.rimBaseCFrames and warning.rimBaseCFrames[rim]
				if base then
					rim.CFrame = base
				end
				if restoreColor then
					local orig = rim:GetAttribute("BaseColor")
					if typeof(orig) == "Color3" then
						rim.Color = orig
					end
				end
			end
		end
	end
	warning = nil
end

-- Turn one ring bright red and shake it for C.WarningTime seconds.
local function startWarning(ringIndex)
	local parts = tilesByRing[ringIndex]
	if not parts or #parts == 0 then
		return
	end
	cancelWarning(true)

	local rims = rimsByRing[ringIndex] or {}
	local baseCFrames = {}
	local rimBaseCFrames = {}
	local tweenInfo = TweenInfo.new(A.WarningTweenTime, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	local hotRimColor = A.WarningColor:Lerp(Color3.new(1, 1, 1), 0.35)
	for _, part in parts do
		baseCFrames[part] = part.CFrame
		TweenService:Create(part, tweenInfo, { Color = A.WarningColor }):Play()
	end
	for _, rim in rims do
		rim:SetAttribute("Warning", true)
		rimBaseCFrames[rim] = rim.CFrame
		TweenService:Create(rim, tweenInfo, { Color = hotRimColor }):Play()
	end

	local state = {
		ring = ringIndex,
		parts = parts,
		rims = rims,
		baseCFrames = baseCFrames,
		rimBaseCFrames = rimBaseCFrames,
		lastShake = 0,
	}
	warning = state

	state.connection = RunService.Heartbeat:Connect(function()
		if warning ~= state then
			return
		end
		local now = os.clock()
		if now - state.lastShake < 1 / A.ShakeFrequency then
			return
		end
		state.lastShake = now
		local amp = A.ShakeAmplitude
		for i, part in parts do
			local base = baseCFrames[part]
			if base and part.Parent then
				local offset = CFrame.new((math.random() - 0.5) * 2 * amp, (math.random() - 0.5) * 2 * amp, (math.random() - 0.5) * 2 * amp)
				local tilt = CFrame.Angles((math.random() - 0.5) * 0.03, 0, (math.random() - 0.5) * 0.03)
				part.CFrame = base * offset * tilt
				local rim = rims[i]
				local rimBase = rim and rimBaseCFrames[rim]
				if rimBase and rim.Parent then
					rim.CFrame = rimBase * offset * tilt
				end
			end
		end
	end)

	if Arena.onWarning then
		Arena.onWarning(ringIndex, C.WarningTime)
	end
end

-- Let one ring fall into the void.
local function dropRing(ringIndex)
	local parts = tilesByRing[ringIndex]
	if not parts then
		return
	end
	local rims = rimsByRing[ringIndex]

	local baseCFrames = nil
	local rimBaseCFrames = nil
	if warning and warning.ring == ringIndex then
		baseCFrames = warning.baseCFrames
		rimBaseCFrames = warning.rimBaseCFrames
		if warning.connection then
			warning.connection:Disconnect()
		end
		warning = nil
	end
	tilesByRing[ringIndex] = nil
	rimsByRing[ringIndex] = nil

	for _, part in parts do
		if part.Parent then
			if baseCFrames and baseCFrames[part] then
				part.CFrame = baseCFrames[part]
			end
			-- Unanchor and switch off collision, then give it a shove and a spin.
			part.Anchored = false
			part.CanCollide = false
			part.AssemblyLinearVelocity = Vector3.new((math.random() - 0.5) * 8, -25 - math.random() * 15, (math.random() - 0.5) * 8)
			part.AssemblyAngularVelocity = Vector3.new((math.random() - 0.5) * 2, (math.random() - 0.5) * 0.6, (math.random() - 0.5) * 2)
			Debris:AddItem(part, C.TileFallLifetime)
		end
	end
	if rims then
		for _, rim in rims do
			if rim.Parent then
				rim:SetAttribute("Warning", nil)
				if rimBaseCFrames and rimBaseCFrames[rim] then
					rim.CFrame = rimBaseCFrames[rim]
				end
				rim.Anchored = false
				rim.CanCollide = false
				rim.AssemblyLinearVelocity = Vector3.new((math.random() - 0.5) * 8, -25 - math.random() * 15, (math.random() - 0.5) * 8)
				rim.AssemblyAngularVelocity = Vector3.new((math.random() - 0.5) * 2, (math.random() - 0.5) * 0.6, (math.random() - 0.5) * 2)
				Debris:AddItem(rim, C.TileFallLifetime)
			end
		end
	end

	if Arena.onDrop then
		Arena.onDrop(ringIndex)
	end
end

-- ============================================================================
-- Public functions
-- ============================================================================

-- Call once when the server starts. Builds the first full arena.
function Arena.init()
	assert(
		A.CoreRadius + A.RingCount * A.TileDepth == A.TotalRadius,
		"Config.Arena: CoreRadius + RingCount * TileDepth must equal TotalRadius"
	)

	root = Workspace:FindFirstChild("KnockoutBR")
	if not root then
		root = Instance.new("Folder")
		root.Name = "KnockoutBR"
		root.Parent = Workspace
	end

	local oldArena = root:FindFirstChild("Arena")
	if oldArena then
		oldArena:Destroy()
	end
	local oldBackdrop = root:FindFirstChild("Backdrop")
	if oldBackdrop then
		oldBackdrop:Destroy()
	end
	local oldPodium = root:FindFirstChild("Podium")
	if oldPodium then
		oldPodium:Destroy()
	end
	local oldOrbs = root:FindFirstChild("Orbs")
	if oldOrbs then
		oldOrbs:Destroy()
	end
	local oldLobby = root:FindFirstChild("Lobby")
	if oldLobby then
		oldLobby:Destroy()
	end

	tileFolder = Instance.new("Folder")
	tileFolder.Name = "Arena"
	tileFolder.Parent = root

	-- A fresh Bots folder, so no old bot model can be left behind in a saved place.
	local oldBots = root:FindFirstChild("Bots")
	if oldBots then
		oldBots:Destroy()
	end
	local bots = Instance.new("Folder")
	bots.Name = "Bots"
	bots.Parent = root

	buildBackdrop()
	buildLobby()
	Arena.reset()
end

-- Destroy every tile and build a fresh, full arena. Used between rounds.
function Arena.reset()
	Arena.stopCrumble()

	for _, parts in tilesByRing do
		for _, part in parts do
			if part then
				part:Destroy()
			end
		end
	end
	for _, rims in rimsByRing do
		for _, rim in rims do
			if rim then
				rim:Destroy()
			end
		end
	end
	table.clear(tilesByRing)
	table.clear(rimsByRing)
	table.clear(ringColor)
	table.clear(ringCenters)

	-- Also remove tiles that are still falling from the last round.
	for _, child in tileFolder:GetChildren() do
		child:Destroy()
	end

	tilesByRing[0] = { buildCore() }
	for ringIndex = 1, A.RingCount do
		tilesByRing[ringIndex] = buildTileRing(ringIndex)
	end

	remainingOuter = A.RingCount
	tileFolder:SetAttribute("NextDropRing", remainingOuter)
	crumbleRunning = false
end

-- Start the crumble cycle. Call this when the round becomes active.
function Arena.startCrumble()
	if crumbleRunning then
		return
	end
	crumbleRunning = true
	crumbleToken += 1
	local token = crumbleToken

	task.spawn(function()
		-- The first ring drops Interval seconds from now, so its warning
		-- starts (Interval - WarningTime) seconds from now.
		local waitTime = math.max(0.1, C.Interval - C.WarningTime)
		while crumbleRunning and crumbleToken == token and remainingOuter >= 0 do
			-- A bought collapse cuts this wait short; the next wait is normal again.
			local nextAt = os.clock() + waitTime
			while os.clock() < nextAt and #forcedDrops == 0 and crumbleToken == token do
				task.wait(math.min(0.1, nextAt - os.clock()))
			end
			if not crumbleRunning or crumbleToken ~= token then
				return
			end

			local ringIndex = remainingOuter
			activeForced = table.remove(forcedDrops, 1)
			startWarning(ringIndex)

			task.wait(C.WarningTime)
			if not crumbleRunning or crumbleToken ~= token then
				return
			end

			dropRing(ringIndex)
			remainingOuter -= 1
			if tileFolder then
				tileFolder:SetAttribute("NextDropRing", remainingOuter)
			end
			if activeForced then
				local done = activeForced
				activeForced = nil
				done(true)
			end
			waitTime = math.max(0.1, C.Interval - C.WarningTime)
		end
		crumbleRunning = false
	end)
end

-- The crumble stopped before these bought collapses happened: report them as not done.
local function cancelForced()
	local cancelled = forcedDrops
	forcedDrops = {}
	if activeForced then
		table.insert(cancelled, 1, activeForced)
		activeForced = nil
	end
	for _, done in cancelled do
		task.spawn(done, false)
	end
end

-- Freeze the crumble cycle (round over, or waiting for players).
function Arena.stopCrumble()
	crumbleToken += 1
	crumbleRunning = false
	cancelForced()
	cancelWarning(true)
end

-- Sudden death: drop everything that is still standing, core included.
function Arena.dropAll()
	crumbleToken += 1
	crumbleRunning = false
	cancelForced()
	cancelWarning(false)
	for ringIndex = remainingOuter, 0, -1 do
		dropRing(ringIndex)
	end
	remainingOuter = -1
	if tileFolder then
		tileFolder:SetAttribute("NextDropRing", -1)
	end
end

-- Radius (from the centre) that is safe from the next drop.
-- Bots use this to stay away from red tiles and from the edge.
function Arena.getSafeRadius()
	if remainingOuter < 0 then
		return 0
	end
	if remainingOuter == 0 then
		return A.CoreRadius
	end
	if not crumbleRunning then
		return A.TotalRadius
	end
	return A.CoreRadius + (remainingOuter - 1) * A.TileDepth
end

-- Radius (from the centre) of the floor that is still standing right now.
-- Dash Strike uses this to stop before the real edge, also after rings fell.
function Arena.getFloorRadius()
	if remainingOuter < 0 then
		return 0
	end
	return A.CoreRadius + remainingOuter * A.TileDepth
end

-- Inner radius of the ring that is flashing red right now, or nil if none is.
function Arena.getWarnedRingRadius()
	if not warning or warning.ring < 1 then
		return nil
	end
	return A.CoreRadius + (warning.ring - 1) * A.TileDepth
end

-- ============================================================================
-- Chaos Actions
-- ============================================================================

-- Is there a whole ring left that is not already on its way down? (Never the core.)
function Arena.canCollapse()
	return crumbleRunning and remainingOuter - (if warning then 1 else 0) - #forcedDrops >= 1
end

-- Crumble the outermost intact ring now: normal red warning, then the normal drop.
-- If a ring is already flashing, the next one follows right behind it.
-- done(true) when the ring fell, done(false) if the round ended first.
function Arena.collapseOuter(done)
	if not Arena.canCollapse() then
		done(false)
		return
	end
	table.insert(forcedDrops, done)
end

-- A random intact tile (not the core, not a ring that is flashing red), or nil.
-- near/nearRadius: only tiles this close to a point. avoid/avoidRadius: none this
-- close to a point. taken: set of tiles to skip.
function Arena.pickTile(near, nearRadius, avoid, avoidRadius, taken)
	local function flatDistance(a, b)
		return Vector3.new(a.X - b.X, 0, a.Z - b.Z).Magnitude
	end
	local list = {}
	for ringIndex, parts in tilesByRing do
		if ringIndex >= 1 and not (warning and warning.ring == ringIndex) then
			for _, part in parts do
				if
					not (taken and taken[part])
					and (not near or flatDistance(part.Position, near) <= nearRadius)
					and (not avoid or flatDistance(part.Position, avoid) > avoidRadius)
				then
					table.insert(list, part)
				end
			end
		end
	end
	return if #list > 0 then list[math.random(#list)] else nil
end

-- Break one tile out of the floor right now. Returns false if it is already gone.
function Arena.dropTile(tile)
	local ringIndex = tile:GetAttribute("Ring")
	local parts = tilesByRing[ringIndex]
	local index = parts and table.find(parts, tile)
	if not index then
		return false
	end
	local position = tile.Position
	local rims = rimsByRing[ringIndex]
	-- Tiles and rims share one index, so take both out together.
	for _, part in { table.remove(parts, index), rims and table.remove(rims, index) } do
		part:SetAttribute("Warning", nil)
		part.Anchored = false
		part.CanCollide = false
		part.AssemblyLinearVelocity = Vector3.new((math.random() - 0.5) * 12, -45, (math.random() - 0.5) * 12)
		part.AssemblyAngularVelocity = Vector3.new((math.random() - 0.5) * 6, 0, (math.random() - 0.5) * 6)
		Debris:AddItem(part, C.TileFallLifetime)
	end
	if Arena.onTileDrop then
		Arena.onTileDrop(position)
	end
	return true
end

-- Where a revived player lands: a random intact tile on the inner half of the
-- floor, or the core. nil when there is no floor left that is worth landing on.
function Arena.getReviveSpot()
	local solid = remainingOuter - (if warning then 1 else 0)
	if solid < 0 then
		return nil
	end
	local innerRadius = A.CoreRadius + math.ceil(solid / 2) * A.TileDepth
	local tile = if solid >= 1 then Arena.pickTile(A.Center, innerRadius, nil, 0) else nil
	local position = (if tile then Vector3.new(tile.Position.X, A.Center.Y, tile.Position.Z) else A.Center) + Vector3.new(0, 4, 0)
	local look = Vector3.new(A.Center.X, position.Y, A.Center.Z)
	if (look - position).Magnitude < 1 then
		look += Vector3.xAxis
	end
	return CFrame.lookAt(position, look)
end

-- Top-surface centres of every tile on one ring. Power Orbs stand on these.
function Arena.getRingTileCenters(ringIndex)
	return ringCenters[ringIndex]
end

-- CFrames for the fighters' start spots: evenly spaced around 360° on the safe
-- outer ring (Ring 7, just inside Ring 8 which crumbles first), facing centre.
function Arena.getSpawnPads(count)
	local pads = {}
	local radius = Config.Round.SpawnRingRadius
	local maxSafeRadius = A.CoreRadius + math.max(0, A.RingCount - 1.5) * A.TileDepth
	if radius > maxSafeRadius then
		radius = maxSafeRadius
	end
	for i = 1, count do
		local angle = (i - 1) / count * math.pi * 2
		local direction = Vector3.new(math.cos(angle), 0, math.sin(angle))
		local position = A.Center + direction * radius + Vector3.new(0, 4, 0)
		pads[i] = CFrame.lookAt(position, Vector3.new(A.Center.X, position.Y, A.Center.Z))
	end
	return pads
end

-- Build the winner podium just above the arena centre. Returns the CFrame of
-- the spot where the winner should stand.
function Arena.showPodium()
	Arena.hidePodium()

	podiumFolder = Instance.new("Folder")
	podiumFolder.Name = "Podium"
	if root then
		podiumFolder.Parent = root
	else
		podiumFolder.Parent = Workspace
	end

	local topY = A.Center.Y + Config.Podium.Height

	local deck = Instance.new("Part")
	deck.Name = "PodiumDeck"
	deck.Anchored = true
	deck.CanCollide = true
	deck.Size = Vector3.new(Config.Podium.Size, 2, Config.Podium.Size)
	deck.Position = Vector3.new(A.Center.X, topY - 1, A.Center.Z)
	deck.Material = Enum.Material.Neon
	deck.Color = Config.Podium.Color
	deck.Parent = podiumFolder

	-- Four glow posts around the deck.
	for i = 0, 3 do
		local angle = i * math.pi / 2 + math.pi / 4
		local post = Instance.new("Part")
		post.Name = "PodiumPost"
		post.Anchored = true
		post.CanCollide = false
		post.CastShadow = false
		post.Size = Vector3.new(1.2, 10, 1.2)
		post.Position = Vector3.new(
			A.Center.X + math.cos(angle) * (Config.Podium.Size / 2 + 1),
			topY + 3,
			A.Center.Z + math.sin(angle) * (Config.Podium.Size / 2 + 1)
		)
		post.Material = Enum.Material.Neon
		post.Color = Color3.fromRGB(255, 250, 220)
		post.Parent = podiumFolder
	end

	local standPosition = Vector3.new(A.Center.X, topY, A.Center.Z)
	return CFrame.lookAt(standPosition + Vector3.new(0, 3, 0), standPosition + Vector3.new(0, 3, 0) + Config.Podium.Facing)
end

-- Remove the podium (start of a new round).
function Arena.hidePodium()
	if podiumFolder then
		podiumFolder:Destroy()
		podiumFolder = nil
	end
end

-- Spawn CFrame on the dead-player lobby, facing directly toward the arena centre.
function Arena.getLobbySpawnCFrame()
	local L = Config.Lobby
	local spawnPos = L.Center + L.SpawnOffset
	local lookAtPos = Vector3.new(A.Center.X, spawnPos.Y, A.Center.Z)
	return CFrame.lookAt(spawnPos, lookAtPos)
end

-- Glowing teleport pad part on the lobby platform (used by RoundManager).
function Arena.getLobbyPad()
	return lobbyPad
end

-- VIP-only lounge seats in the dead-player lobby (used by VipService).
function Arena.getVipSeats()
	return vipSeats
end

-- Update the live Launch Gift counter board in the dead-player lobby.
function Arena.updateLaunchGiftBoard(claimed, limit, gamesRequired)
	limit = math.max(1, math.floor(tonumber(limit) or 100))
	claimed = math.clamp(math.floor(tonumber(claimed) or 0), 0, limit)
	local req = math.max(1, math.floor(tonumber(gamesRequired) or (Config.LaunchPromo and Config.LaunchPromo.GamesRequired) or 5))
	local left = math.max(0, limit - claimed)
	for _, pair in launchGiftLabels do
		if pair.count and pair.count.Parent then
			pair.count.Text = string.format("%d / %d CLAIMED", claimed, limit)
		end
		if pair.sub and pair.sub.Parent then
			if left > 0 then
				pair.sub.Text = string.format("%d / %d LEFT  •  PLAY %d GAMES FOR FREE PASS", left, limit, req)
				pair.sub.TextColor3 = Color3.fromRGB(120, 235, 160)
			else
				pair.sub.Text = string.format("SOLD OUT  •  ALL %d CLAIMED", limit)
				pair.sub.TextColor3 = Color3.fromRGB(255, 110, 100)
			end
		end
	end
end

return Arena
