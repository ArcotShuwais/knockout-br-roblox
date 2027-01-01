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

	-- The first board: on the north edge, facing inward.
	makeBoard({
		name = "LeaderboardBoard",
		size = Vector3.new(21, 10.6, 0.7),
		cframe = CFrame.new(center + Vector3.new(-1, 6.4, -halfZ + 0.9)),
		postX = { -8.5, 8.5 },
		rows = 10, rowHeight = 24, rowInset = 8, textSize = 15, rankWidth = 38, valueWidth = 52,
		titleHeight = 50, headerHeight = 32, headerText = 20, margin = 10.5,
	})

	-- The second board: in the front corner, facing the seats and the spot where
	-- knocked-out players arrive. Fewer, bigger rows, so a phone can read it.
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

	-- VIP Lounge corner: roped-off south-east deck corner with gold rug/trim,
	-- small sign, and 3 VIP-only seats facing the arena. Clear of the spectate
	-- pad (-10, 11), spawn (0, 0), steps (+7.5), and both leaderboards.
	table.clear(vipSeats)
	local vipCfg = Config.Vip or {}
	local vipGold = vipCfg.Color or Color3.fromRGB(255, 214, 80)
	local vipCenter = center + (vipCfg.LoungeCenter or Vector3.new(2, 0.04, 16.5))
	local vipFolder = Instance.new("Folder")
	vipFolder.Name = "VipLounge"
	vipFolder.Parent = lobbyFolder

	local rugW, rugD = 9.4, 8.2
	makePart("VipRug", Vector3.new(rugW, 0.08, rugD), CFrame.new(vipCenter), Enum.Material.Fabric, Color3.fromRGB(58, 28, 72), false, 0, vipFolder)
	makePart("VipTrimN", Vector3.new(rugW + 0.2, 0.11, 0.24), CFrame.new(vipCenter + Vector3.new(0, 0.02, -rugD / 2)), Enum.Material.Neon, vipGold, false, 0.1, vipFolder)
	makePart("VipTrimS", Vector3.new(rugW + 0.2, 0.11, 0.24), CFrame.new(vipCenter + Vector3.new(0, 0.02, rugD / 2)), Enum.Material.Neon, vipGold, false, 0.1, vipFolder)
	makePart("VipTrimE", Vector3.new(0.24, 0.11, rugD + 0.2), CFrame.new(vipCenter + Vector3.new(rugW / 2, 0.02, 0)), Enum.Material.Neon, vipGold, false, 0.1, vipFolder)
	makePart("VipTrimW", Vector3.new(0.24, 0.11, rugD + 0.2), CFrame.new(vipCenter + Vector3.new(-rugW / 2, 0.02, 0)), Enum.Material.Neon, vipGold, false, 0.1, vipFolder)

	-- Gold stanchions and velvet-gold ropes (open entry on the west/north corner).
	local postH = 2.3
	local postOffsets = {
		Vector3.new(-rugW / 2, postH / 2, -rugD / 2),
		Vector3.new(-rugW / 2, postH / 2, rugD / 2),
		Vector3.new(rugW / 2, postH / 2, -rugD / 2),
		Vector3.new(rugW / 2, postH / 2, rugD / 2),
		Vector3.new(-0.4, postH / 2, -rugD / 2),
	}
	for _, off in postOffsets do
		local post = makePart("VipPost", Vector3.new(0.32, postH, 0.32), CFrame.new(vipCenter + off), Enum.Material.Metal, Color3.fromRGB(228, 178, 42), true, 0, vipFolder)
		post.CanQuery = true
		local cap = makePart("VipPostCap", Vector3.new(0.42, 0.42, 0.42), CFrame.new(vipCenter + off + Vector3.new(0, postH / 2 + 0.08, 0)), Enum.Material.Neon, vipGold, false, 0, vipFolder)
		cap.Shape = Enum.PartType.Ball
	end
	local function addRope(a, b)
		local pA, pB = vipCenter + a, vipCenter + b
		local mid = (pA + pB) / 2
		local len = (pB - pA).Magnitude
		makePart("VipRope", Vector3.new(0.14, 0.14, len), CFrame.lookAt(mid, pB), Enum.Material.Neon, vipGold, false, 0.15, vipFolder)
	end
	local ropeY = 1.65
	addRope(Vector3.new(-rugW / 2, ropeY, rugD / 2), Vector3.new(rugW / 2, ropeY, rugD / 2)) -- south rope
	addRope(Vector3.new(rugW / 2, ropeY, -rugD / 2), Vector3.new(rugW / 2, ropeY, rugD / 2)) -- east rope
	addRope(Vector3.new(-0.4, ropeY, -rugD / 2), Vector3.new(rugW / 2, ropeY, -rugD / 2)) -- north rope (leaves west gap to enter)

	-- 3 plush VIP seats facing the arena (-X).
	for i, zOff in { -2.4, 0, 2.4 } do
		local seatPos = vipCenter + Vector3.new(2.2, 0.85, zOff)
		local seatCf = CFrame.lookAt(seatPos, seatPos + Vector3.new(-1, 0, 0))
		local seat = Instance.new("Seat")
		seat.Name = "VipSeat_" .. tostring(i)
		seat.Anchored = true
		seat.CanCollide = true
		seat.Size = Vector3.new(2.1, 0.6, 2.1)
		seat.CFrame = seatCf
		seat.Material = Enum.Material.Fabric
		seat.Color = Color3.fromRGB(78, 32, 92)
		seat.TopSurface = Enum.SurfaceType.Smooth
		seat.BottomSurface = Enum.SurfaceType.Smooth
		seat.Parent = vipFolder
		table.insert(vipSeats, seat)
		-- Gold seat frame and backrest facing -X
		makePart("VipSeatBack_" .. i, Vector3.new(2.1, 1.5, 0.35), seatCf * CFrame.new(0, 0.9, 0.92), Enum.Material.Fabric, Color3.fromRGB(78, 32, 92), true, 0, vipFolder)
		makePart("VipSeatTrim_" .. i, Vector3.new(2.16, 0.16, 0.4), seatCf * CFrame.new(0, 1.7, 0.92), Enum.Material.Neon, vipGold, false, 0, vipFolder)
	end

	-- Compact readable VIP LOUNGE sign above the east rope.
	local signAnchor = makePart("VipSignAnchor", Vector3.new(0.2, 0.2, 0.2), CFrame.new(vipCenter + Vector3.new(2.4, 4.6, 0)), Enum.Material.SmoothPlastic, Color3.new(0, 0, 0), false, 1, vipFolder)
	local vGui = Instance.new("BillboardGui")
	vGui.Name = "VipLoungeLabel"
	vGui.Adornee = signAnchor
	vGui.Size = UDim2.fromOffset(124, 28)
	vGui.MaxDistance = 75
	vGui.AlwaysOnTop = false
	vGui.LightInfluence = 0
	vGui.ResetOnSpawn = false
	vGui.Parent = signAnchor
	local vPill = Instance.new("Frame")
	vPill.Size = UDim2.fromScale(1, 1)
	vPill.BackgroundColor3 = Color3.fromRGB(22, 16, 36)
	vPill.BackgroundTransparency = 0.08
	vPill.BorderSizePixel = 0
	vPill.Parent = vGui
	local vCorner = Instance.new("UICorner")
	vCorner.CornerRadius = UDim.new(0.5, 0)
	vCorner.Parent = vPill
	local vStroke = Instance.new("UIStroke")
	vStroke.Color = vipGold
	vStroke.Thickness = 2
	vStroke.Parent = vPill
	local vText = Instance.new("TextLabel")
	vText.Size = UDim2.fromScale(1, 1)
	vText.BackgroundTransparency = 1
	vText.Font = Enum.Font.GothamBlack
	vText.Text = "VIP LOUNGE"
	vText.TextColor3 = vipGold
	vText.TextSize = 14
	vText.Parent = vPill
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

return Arena
