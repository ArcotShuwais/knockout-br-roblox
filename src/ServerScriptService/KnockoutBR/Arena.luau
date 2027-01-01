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

local root -- Folder "KnockoutBR" in Workspace
local tileFolder -- Folder "Arena" that holds every tile
local podiumFolder -- only exists while the winner podium is shown
local tilesByRing = {} -- [ringIndex] = { parts }. Ring 0 is the centre core.
local rimsByRing = {} -- [ringIndex] = { outer Neon rim parts }. Moved/dropped with tiles.
local ringColor = {} -- [ringIndex] = original Color3
local ringCenters = {} -- [ringIndex] = { Vector3 }: top-surface centre of each tile
local remainingOuter = A.RingCount -- outermost ring that still exists
local crumbleRunning = false
local crumbleToken = 0 -- bumped to stop an old crumble loop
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
			task.wait(waitTime)
			if not crumbleRunning or crumbleToken ~= token then
				return
			end

			local ringIndex = remainingOuter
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
			waitTime = math.max(0.1, C.Interval - C.WarningTime)
		end
		crumbleRunning = false
	end)
end

-- Freeze the crumble cycle (round over, or waiting for players).
function Arena.stopCrumble()
	crumbleToken += 1
	crumbleRunning = false
	cancelWarning(true)
end

-- Sudden death: drop everything that is still standing, core included.
function Arena.dropAll()
	crumbleToken += 1
	crumbleRunning = false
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

-- Top-surface centres of every tile on one ring. Power Orbs stand on these.
function Arena.getRingTileCenters(ringIndex)
	return ringCenters[ringIndex]
end

-- CFrames for the fighters' start spots. They form one circle near the centre.
function Arena.getSpawnPads(count)
	local pads = {}
	local radius = Config.Round.SpawnRingRadius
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

return Arena
