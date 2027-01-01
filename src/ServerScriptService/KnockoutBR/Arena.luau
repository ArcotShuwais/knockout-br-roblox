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
local ringColor = {} -- [ringIndex] = original Color3
local ringCenters = {} -- [ringIndex] = { Vector3 }: top-surface centre of each tile
local remainingOuter = A.RingCount -- outermost ring that still exists
local crumbleRunning = false
local crumbleToken = 0 -- bumped to stop an old crumble loop
local warning = nil -- state of the ring that is turning red right now

-- ============================================================================
-- Building
-- ============================================================================

-- Decoration only: a glowing haze far below and a few floating rocks far away.
local function buildBackdrop()
	local backdrop = Instance.new("Folder")
	backdrop.Name = "Backdrop"
	backdrop.Parent = root

	local void = Instance.new("Part")
	void.Name = "VoidGlow"
	void.Anchored = true
	void.CanCollide = false
	void.CastShadow = false
	void.Size = Vector3.new(4000, 1, 4000)
	void.Position = A.Center + Vector3.new(0, -160, 0)
	void.Material = Enum.Material.Neon
	void.Color = A.VoidColor
	void.Transparency = 0.1
	void.TopSurface = Enum.SurfaceType.Smooth
	void.BottomSurface = Enum.SurfaceType.Smooth
	void.Parent = backdrop

	local haze = void:Clone()
	haze.Name = "VoidHaze"
	haze.Position = A.Center + Vector3.new(0, -120, 0)
	haze.Color = A.VoidHazeColor
	haze.Transparency = 0.72
	haze.Parent = backdrop

	-- Floating rock islands give the arena a sense of height and depth.
	local rng = Random.new(20261229)
	local rockMaterials = { Enum.Material.Slate, Enum.Material.Basalt, Enum.Material.Rock }
	local rockColors = {
		Color3.fromRGB(40, 34, 78),
		Color3.fromRGB(52, 38, 92),
		Color3.fromRGB(34, 30, 66),
		Color3.fromRGB(60, 44, 102),
	}
	local crystalColors = {
		Color3.fromRGB(90, 225, 255),
		Color3.fromRGB(175, 110, 255),
		Color3.fromRGB(255, 110, 190),
	}

	local function makeDecorPart(className, name, size, cframe, material, color, parent)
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
		p.TopSurface = Enum.SurfaceType.Smooth
		p.BottomSurface = Enum.SurfaceType.Smooth
		p.Parent = parent
		return p
	end

	for i = 1, 14 do
		local w = rng:NextNumber(24, 62)
		local h = rng:NextNumber(10, 20)
		local d = rng:NextNumber(24, 62)
		local angle = (i - 1) * (math.pi * 2 / 14) + rng:NextNumber(-0.18, 0.18)
		local distance = rng:NextNumber(240, 500)
		local position = A.Center + Vector3.new(math.cos(angle) * distance, rng:NextNumber(-100, 36), math.sin(angle) * distance)
		local baseCF = CFrame.new(position) * CFrame.Angles(rng:NextNumber(-0.18, 0.18), rng:NextNumber(0, math.pi * 2), rng:NextNumber(-0.18, 0.18))
		local mat = rockMaterials[rng:NextInteger(1, #rockMaterials)]
		local col = rockColors[rng:NextInteger(1, #rockColors)]

		local cluster = Instance.new("Model")
		cluster.Name = "FloatingRock"
		cluster.Parent = backdrop

		-- Main cap slab
		makeDecorPart("Part", "Cap", Vector3.new(w, h, d), baseCF, mat, col, cluster)

		-- Tapered wedge crag underneath so the island reads jagged instead of boxy
		local cragH = rng:NextNumber(16, 36)
		makeDecorPart(
			"WedgePart",
			"Underside",
			Vector3.new(w * 0.65, cragH, d * 0.72),
			baseCF * CFrame.new(0, -(h * 0.5 + cragH * 0.45), 0) * CFrame.Angles(math.pi, rng:NextNumber(-0.4, 0.4), 0),
			mat,
			Color3.new(col.R * 0.78, col.G * 0.78, col.B * 0.85),
			cluster
		)

		-- 1-2 jagged side shards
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

		-- Every third island gets a small glowing crystal accent
		if i % 3 == 0 then
			local glowCol = crystalColors[(i // 3 - 1) % #crystalColors + 1]
			makeDecorPart(
				"WedgePart",
				"Crystal",
				Vector3.new(rng:NextNumber(4, 7), rng:NextNumber(12, 22), rng:NextNumber(4, 7)),
				baseCF * CFrame.new(rng:NextNumber(-w * 0.22, w * 0.22), h * 0.75, rng:NextNumber(-d * 0.22, d * 0.22)) * CFrame.Angles(rng:NextNumber(-0.25, 0.25), rng:NextNumber(0, math.pi), rng:NextNumber(-0.25, 0.25)),
				Enum.Material.Neon,
				glowCol,
				cluster
			)
		end
	end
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

	return core
end

-- One ring of separate tiles. Returns the list of tile parts.
local function buildTileRing(ringIndex)
	local parts = {}
	local centers = {}
	local radius = A.CoreRadius + (ringIndex - 0.5) * A.TileDepth
	local outerRadius = radius + A.TileDepth / 2
	local count = math.max(3, math.floor((2 * math.pi * radius) / A.TileDepth))
	-- Size tiles to the OUTER ring chord so no wedge/V-shaped gaps appear.
	local outerWidth = 2 * outerRadius * math.sin(math.pi / count) + 0.2
	local color = A.RingColors[(ringIndex - 1) % #A.RingColors + 1]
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
		local shade = 0.92 + rng:NextNumber() * 0.16
		tile.Color = Color3.new(math.min(color.R * shade, 1), math.min(color.G * shade, 1), math.min(color.B * shade, 1))
		tile.TopSurface = Enum.SurfaceType.Smooth
		tile.BottomSurface = Enum.SurfaceType.Smooth
		tile.CastShadow = false -- cheaper on phones
		tile:SetAttribute("Ring", ringIndex)
		tile.Parent = tileFolder

		table.insert(parts, tile)
		table.insert(centers, A.Center + direction * radius) -- y = arena top surface
	end

	ringColor[ringIndex] = color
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
	warning = nil
end

-- Turn one ring bright red and shake it for C.WarningTime seconds.
local function startWarning(ringIndex)
	local parts = tilesByRing[ringIndex]
	if not parts or #parts == 0 then
		return
	end
	cancelWarning(true)

	local baseCFrames = {}
	local tweenInfo = TweenInfo.new(A.WarningTweenTime, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	for _, part in parts do
		baseCFrames[part] = part.CFrame
		TweenService:Create(part, tweenInfo, { Color = A.WarningColor }):Play()
	end

	local state = {
		ring = ringIndex,
		parts = parts,
		baseCFrames = baseCFrames,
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
		for _, part in parts do
			local base = baseCFrames[part]
			if base and part.Parent then
				local offset = CFrame.new((math.random() - 0.5) * 2 * amp, (math.random() - 0.5) * 2 * amp, (math.random() - 0.5) * 2 * amp)
				local tilt = CFrame.Angles((math.random() - 0.5) * 0.03, 0, (math.random() - 0.5) * 0.03)
				part.CFrame = base * offset * tilt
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

	local baseCFrames = nil
	if warning and warning.ring == ringIndex then
		baseCFrames = warning.baseCFrames
		if warning.connection then
			warning.connection:Disconnect()
		end
		warning = nil
	end
	tilesByRing[ringIndex] = nil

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
	table.clear(tilesByRing)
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
