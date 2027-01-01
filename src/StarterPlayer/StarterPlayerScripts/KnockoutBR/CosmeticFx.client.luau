--[[
	SHOVE OFF! - CosmeticFx (LocalScript)
	Location: StarterPlayer.StarterPlayerScripts.KnockoutBR.CosmeticFx

	Draws the equipped Shove Trail, Dash Trail and Ring-Out Effect of any player.
	The server (BattlePass) decides who owns what and sends one GameFx message:
	  { kind = "Cosmetic", id = <item Id>, position, direction, character }
	Every item has its own look, built to match its logo card. Everything here is
	local decoration: no collisions, no uploaded assets, gone after about 2 s.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local gameFxEvent = ReplicatedStorage:WaitForChild("Remotes"):WaitForChild("GameFx")

local rgb = Color3.fromRGB
local WHITE = rgb(255, 255, 255)
local NEON = Enum.Material.Neon
local PLASTIC = Enum.Material.SmoothPlastic
local TAU = math.pi * 2
local MAX_LIVE = 14 -- oldest effects are dropped first on a very busy screen

local live = {} -- { folder, startedAt, duration, step }

-- ============================================================================
-- Building blocks
-- ============================================================================

-- Runs step(t, alpha, dt) every frame for "duration" seconds, then cleans up.
local function newEffect(duration)
	local folder = Instance.new("Folder")
	folder.Name = "CosmeticFx"
	folder.Parent = Workspace
	local entry = { folder = folder, startedAt = os.clock(), duration = duration }
	table.insert(live, entry)
	if #live > MAX_LIVE then
		table.remove(live, 1).folder:Destroy()
	end
	return folder, entry
end

local function newPart(parent, shape, size, color, material, transparency)
	local part = Instance.new(if shape == "Wedge" then "WedgePart" else "Part")
	if shape ~= "Wedge" then
		part.Shape = Enum.PartType[shape]
	end
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	part.Size = size
	part.Color = color
	part.Material = material or NEON
	part.Transparency = transparency or 0
	part.Parent = parent
	return part
end

-- A flat pointed crystal / star ray in the YZ plane: tip "up" along +Y, tail
-- "down" along -Y, built from four wedges. Move it with moveShape.
local function newKite(parent, up, down, halfWidth, thickness, color, material, transparency)
	local shape = {}
	local function add(length, offset, rotation)
		local part = newPart(parent, "Wedge", Vector3.new(thickness, length, halfWidth), color, material, transparency)
		table.insert(shape, { part = part, offset = CFrame.new(offset) * rotation })
	end
	add(up, Vector3.new(0, up / 2, -halfWidth / 2), CFrame.identity)
	add(up, Vector3.new(0, up / 2, halfWidth / 2), CFrame.Angles(0, math.pi, 0))
	add(down, Vector3.new(0, -down / 2, halfWidth / 2), CFrame.Angles(math.pi, 0, 0))
	add(down, Vector3.new(0, -down / 2, -halfWidth / 2), CFrame.Angles(0, 0, math.pi))
	return shape
end

-- Four-point star = two crossed kites.
local function newStar(parent, size, color, transparency)
	local shape = newKite(parent, size, size, size * 0.16, 0.12, color, NEON, transparency)
	for _, piece in newKite(parent, size * 0.7, size * 0.7, size * 0.16, 0.16, color, NEON, transparency) do
		piece.offset = CFrame.Angles(math.pi / 2, 0, 0) * piece.offset
		table.insert(shape, piece)
	end
	return shape
end

local function moveShape(shape, cframe)
	for _, piece in shape do
		piece.part.CFrame = cframe * piece.offset
	end
end

local function fadeShape(shape, transparency)
	for _, piece in shape do
		piece.part.Transparency = transparency
	end
end

-- CFrame at "position" whose flat YZ plane faces the camera.
local function faceCamera(position, roll)
	local camera = Workspace.CurrentCamera
	local eye = camera and camera.CFrame.Position or position + Vector3.zAxis
	if (eye - position).Magnitude < 0.1 then
		eye = position + Vector3.zAxis
	end
	return CFrame.lookAt(position, eye) * CFrame.Angles(0, math.pi / 2, 0) * CFrame.Angles(roll or 0, 0, 0)
end

local function newTrail(part, width, lifetime, from, to, transparency)
	local a = Instance.new("Attachment")
	a.Position = Vector3.new(0, width / 2, 0)
	a.Parent = part
	local b = Instance.new("Attachment")
	b.Position = Vector3.new(0, -width / 2, 0)
	b.Parent = part
	local trail = Instance.new("Trail")
	trail.Attachment0 = a
	trail.Attachment1 = b
	trail.FaceCamera = true
	trail.Lifetime = lifetime
	trail.LightEmission = 0.1 -- low, so colours stay true over the bright neon floor
	trail.LightInfluence = 0
	trail.Color = ColorSequence.new(from, to)
	trail.Transparency = NumberSequence.new(transparency or 0.1, 1)
	trail.WidthScale = NumberSequence.new(1, 0.1)
	trail.Parent = part
	return trail
end

local function newEmitter(part, texture, color, size, lifetime, speed, props)
	local emitter = Instance.new("ParticleEmitter")
	emitter.Texture = "rbxasset://textures/particles/" .. texture .. "_main.dds"
	emitter.Color = if typeof(color) == "ColorSequence" then color else ColorSequence.new(color)
	emitter.Size = NumberSequence.new(size, 0)
	emitter.Lifetime = NumberRange.new(lifetime * 0.6, lifetime)
	emitter.Speed = NumberRange.new(speed * 0.5, speed)
	emitter.SpreadAngle = Vector2.new(180, 180)
	emitter.LightEmission = 0.35
	emitter.LightInfluence = 0
	emitter.Rate = 0
	for key, value in props or {} do
		emitter[key] = value
	end
	emitter.Parent = part
	return emitter
end

local function newLight(part, color, range)
	local light = Instance.new("PointLight")
	light.Color = color
	light.Range = range
	light.Brightness = 4
	light.Parent = part
	return light
end

local function newAnchor(parent, position)
	local part = newPart(parent, "Block", Vector3.one, WHITE, PLASTIC, 1)
	part.Position = position
	return part
end

local function randomDirection()
	return Random.new():NextUnitVector()
end

-- Jagged lightning between two points: returns the list of parts.
local function newBolt(parent, from, to, segments, jitter, width, color)
	local parts = {}
	local previous = from
	for i = 1, segments do
		local point = from:Lerp(to, i / segments)
		if i < segments then
			point += randomDirection() * jitter
		end
		local length = (point - previous).Magnitude
		local part = newPart(parent, "Block", Vector3.new(width, width, length + width * 0.6), color, NEON)
		part.CFrame = CFrame.lookAt((previous + point) / 2, point)
		table.insert(parts, part)
		previous = point
	end
	return parts
end

local function setTransparency(parts, value)
	for _, part in parts do
		part.Transparency = value
	end
end

-- Flat neon ring made of short blocks. Rotate it by moving each block.
local function newRing(parent, radius, count, thickness, color)
	local shape = {}
	for i = 1, count do
		local part = newPart(parent, "Block", Vector3.new(thickness, thickness * 0.5, TAU * radius / count * 1.12), color, NEON)
		table.insert(shape, {
			part = part,
			offset = CFrame.Angles(0, i / count * TAU, 0) * CFrame.new(radius, 0, 0),
		})
	end
	return shape
end

local function easeOut(x)
	return 1 - (1 - math.clamp(x, 0, 1)) ^ 3
end

-- ============================================================================
-- Shove trails: a glowing head flies from behind the shover to the front and
-- leaves its streak in the air. buildHead returns move(cframe, t).
-- ============================================================================

local SHOVE_FLIGHT = 0.42
local SHOVE_TIME = 1.05

local function shoveComet(msg, buildHead)
	local direction = msg.direction
	local base = CFrame.lookAt(msg.position, msg.position + direction)
	local from = (base * CFrame.new(1.9, 0.9, 5)).Position
	local to = (base * CFrame.new(1.1, 1.2, -15)).Position
	local folder, entry = newEffect(SHOVE_TIME)
	local move, finish = buildHead(folder, CFrame.lookAt(from, to))
	local done = false
	entry.step = function(t)
		local cframe = CFrame.lookAt(from:Lerp(to, easeOut(t / SHOVE_FLIGHT)), to + direction)
		move(cframe, t)
		if not done and t >= SHOVE_FLIGHT then
			done = true
			if finish then
				finish(cframe)
			end
		end
	end
end

-- Extra thin speed streaks around the head, like the lines on the cards.
local function addStreaks(folder, count, spread, color)
	local streaks = {}
	for i = 1, count do
		local angle = i / count * TAU
		local part = newPart(folder, "Block", Vector3.new(0.1, 0.1, 0.1), color, NEON, 1)
		newTrail(part, 0.4, 0.45, color, color, 0)
		streaks[i] = { part = part, offset = CFrame.new(math.cos(angle) * spread, math.sin(angle) * spread, 0.8 + i % 3) }
	end
	return streaks
end

local FIST_SCALE = 1.5
local builders = {}

-- Neon Cyan: dark glowing-outlined fist with cyan streaks.
function builders.trail_shove_neon_cyan(msg)
	shoveComet(msg, function(folder, start)
		local cyan = rgb(40, 235, 255)
		local fist = Instance.new("Model")
		fist.Parent = folder
		local palm = rgb(0, 125, 175)
		local pieces = {
			{ Vector3.new(2, 1.9, 1.7), CFrame.new(0, 0, 0.5) }, -- palm
			{ Vector3.new(1.1, 1.1, 1.6), CFrame.new(0, -0.1, 2) }, -- wrist
			{ Vector3.new(0.55, 0.6, 1.5), CFrame.new(-1.05, -0.35, -0.3) * CFrame.Angles(0, -0.5, 0), rgb(150, 250, 255) }, -- thumb
		}
		for i = 0, 3 do -- four knuckles
			table.insert(pieces, { Vector3.new(2.15, 0.36, 1.5), CFrame.new(0, 0.74 - i * 0.49, -0.45), rgb(0, 185, 220) })
		end
		local shape = {}
		for _, piece in pieces do
			local offset = CFrame.new(piece[2].Position * FIST_SCALE) * piece[2].Rotation
			table.insert(shape, { part = newPart(fist, "Block", piece[1] * FIST_SCALE, piece[3] or palm), offset = offset })
		end
		local outline = Instance.new("Highlight")
		outline.FillColor = cyan
		outline.FillTransparency = 0.85
		outline.OutlineColor = cyan
		outline.DepthMode = Enum.HighlightDepthMode.Occluded
		outline.Parent = fist
		local core = newPart(folder, "Block", Vector3.new(0.2, 0.2, 0.2), cyan, NEON, 1)
		core.CFrame = start
		newTrail(core, 3, 0.55, rgb(0, 225, 255), rgb(0, 90, 255), 0.05)
		newLight(core, cyan, 14)
		local sparks = newEmitter(core, "sparkles", cyan, 0.8, 0.5, 9)
		sparks.Rate = 60
		local streaks = addStreaks(folder, 6, 2.2, rgb(170, 250, 255))
		return function(cframe, t)
			moveShape(shape, cframe)
			core.CFrame = cframe * CFrame.new(0, 0, 2.2)
			moveShape(streaks, cframe)
			local fade = math.clamp((t - SHOVE_FLIGHT - 0.1) / 0.3, 0, 1)
			fadeShape(shape, fade)
			outline.OutlineTransparency = fade
			outline.FillTransparency = 0.85 + 0.15 * fade
		end, function()
			sparks.Rate = 0
			sparks:Emit(24)
		end
	end)
end

-- Crimson Blast: red-orange fireball with flames and dark smoke behind it.
function builders.trail_shove_crimson(msg)
	shoveComet(msg, function(folder, start)
		local ball = newPart(folder, "Ball", Vector3.new(2.4, 2.4, 2.4), rgb(255, 190, 90))
		ball.CFrame = start
		local shell = newPart(folder, "Ball", Vector3.new(3.2, 3.2, 3.2), rgb(255, 50, 25), NEON, 0.5)
		newTrail(ball, 2.8, 0.55, rgb(255, 60, 30), rgb(170, 0, 25), 0)
		newLight(ball, rgb(255, 70, 40), 16)
		local fire = newEmitter(ball, "fire", ColorSequence.new(rgb(255, 130, 50), rgb(230, 20, 25)), 3.4, 0.6, 5, { LightEmission = 0.75 })
		fire.Rate = 90
		local smoke = newEmitter(ball, "smoke", rgb(70, 50, 55), 2.6, 0.9, 2, { LightEmission = 0, Transparency = NumberSequence.new(0.45, 1) })
		smoke.Rate = 30
		local streaks = addStreaks(folder, 5, 1.4, rgb(220, 15, 35))
		return function(cframe, t)
			ball.CFrame = cframe
			shell.CFrame = cframe
			moveShape(streaks, cframe)
			local fade = math.clamp((t - SHOVE_FLIGHT) / 0.25, 0, 1)
			ball.Transparency = fade
			shell.Transparency = 0.5 + 0.5 * fade
		end, function()
			fire.Rate = 0
			smoke.Rate = 0
			fire:Emit(20)
		end
	end)
end

-- Gold Burst: a big four-point star, golden ribbons and small stars around it.
function builders.trail_shove_gold(msg)
	shoveComet(msg, function(folder, start)
		local gold = rgb(255, 205, 70)
		local star = newStar(folder, 3, rgb(255, 214, 80))
		local core = newPart(folder, "Ball", Vector3.new(0.9, 0.9, 0.9), rgb(255, 250, 220))
		core.CFrame = start
		newLight(core, gold, 14)
		local sparkle = newEmitter(core, "sparkles", gold, 0.9, 0.9, 5)
		sparkle.Rate = 110
		local ribbons = {}
		for i = 1, 3 do
			local part = newPart(folder, "Block", Vector3.new(0.1, 0.1, 0.1), gold, NEON, 1)
			part.CFrame = start
			newTrail(part, 1, 0.65, rgb(255, 205, 50), rgb(225, 130, 0), 0)
			ribbons[i] = part
		end
		local small = {}
		for i = 1, 6 do
			small[i] = { shape = newStar(folder, 0.75, rgb(255, 225, 120)), offset = randomDirection() * 2.6, lag = i * 0.055 }
		end
		local from = start.Position
		return function(cframe, t)
			moveShape(star, faceCamera(cframe.Position, t * 5))
			core.CFrame = cframe
			for i, part in ribbons do
				local wave = math.sin(t * 11 + i * TAU / 3)
				part.CFrame = cframe * CFrame.new(wave * 0.9, math.cos(t * 11 + i * TAU / 3) * 0.9, 0.4)
			end
			for _, item in small do
				local progress = easeOut((t - item.lag) / SHOVE_FLIGHT) * (1 - item.lag)
				moveShape(item.shape, faceCamera(from:Lerp(cframe.Position, progress) + item.offset, t * 4))
				fadeShape(item.shape, math.clamp((t - 0.55) / 0.45, 0, 1))
			end
			local fade = math.clamp((t - SHOVE_FLIGHT - 0.1) / 0.3, 0, 1)
			fadeShape(star, fade)
			core.Transparency = fade
		end, function()
			sparkle.Rate = 0
			sparkle:Emit(26)
		end
	end)
end

-- Lava: three wavy streams of molten rock that drip burning blobs on the floor.
function builders.trail_shove_lava(msg)
	shoveComet(msg, function(folder, start)
		local lava = rgb(255, 96, 16)
		local rock = newPart(folder, "Ball", Vector3.new(2.9, 2.9, 2.9), lava, Enum.Material.CrackedLava)
		rock.CFrame = start
		newLight(rock, lava, 14)
		local embers = newEmitter(rock, "fire", ColorSequence.new(rgb(255, 210, 80), rgb(255, 60, 0)), 1.6, 0.6, 5)
		embers.Rate = 45
		local streams = {}
		for i = 1, 3 do
			local part = newPart(folder, "Block", Vector3.new(0.1, 0.1, 0.1), lava, NEON, 1)
			part.CFrame = start
			newTrail(part, 1.5, 0.8, if i == 2 then rgb(255, 200, 30) else rgb(255, 110, 0), rgb(190, 30, 0), 0)
			streams[i] = part
		end
		local drips = {}
		local floorY = msg.position.Y - 2.6
		local nextDrip = 0
		return function(cframe, t)
			rock.CFrame = cframe * CFrame.Angles(t * -9, 0, 0)
			rock.Transparency = math.clamp((t - SHOVE_FLIGHT) / 0.3, 0, 1)
			for i, part in streams do
				part.CFrame = cframe * CFrame.new((i - 2) * 1.1, math.sin(t * 16 + i * 2) * 0.8, 0.8)
			end
			if t >= nextDrip and t < SHOVE_FLIGHT and #drips < 14 then
				nextDrip = t + 0.03
				local size = 0.9 + math.random() * 0.8
				local blob = newPart(folder, "Ball", Vector3.one * size, if #drips % 2 == 0 then lava else rgb(255, 170, 40))
				table.insert(drips, { part = blob, origin = cframe.Position, drift = randomDirection() * 3, born = t, size = size })
			end
			for _, drip in drips do
				local age = t - drip.born
				local position = drip.origin + Vector3.new(drip.drift.X * age, drip.drift.Y * age - 60 * age * age, drip.drift.Z * age)
				if position.Y <= floorY then
					position = Vector3.new(position.X, floorY, position.Z)
					drip.part.Size = Vector3.new(drip.size * 1.2, drip.size * 1.2, drip.size * 1.2)
				end
				drip.part.Position = position
				drip.part.Transparency = math.clamp((t - 0.7) / 0.35, 0, 1)
			end
		end, function()
			embers.Rate = 0
			embers:Emit(16)
		end
	end)
end

-- ============================================================================
-- Dash trails: follow the dashing character, then fade.
-- ============================================================================

local DASH_FOLLOW = 0.55

local function dashBase(msg)
	local character = msg.character
	local hrp = character and character:FindFirstChild("HumanoidRootPart")
	local last = CFrame.lookAt(msg.position, msg.position + msg.direction)
	return character, function()
		if hrp and hrp.Parent then
			last = CFrame.lookAt(hrp.Position, hrp.Position + msg.direction)
		end
		return last
	end
end

-- Electric Spark: runner outlined in yellow with yellow and blue lightning behind.
function builders.trail_dash_electric_spark(msg)
	local character, follow = dashBase(msg)
	local folder, entry = newEffect(1)
	local yellow, blue = rgb(255, 222, 50), rgb(70, 160, 255)
	local outline = nil
	if character then
		outline = Instance.new("Highlight")
		outline.Adornee = character
		outline.FillColor = rgb(20, 50, 130)
		outline.FillTransparency = 0.35
		outline.OutlineColor = yellow
		outline.DepthMode = Enum.HighlightDepthMode.Occluded
		outline.Parent = folder
	end
	local core = newAnchor(folder, msg.position)
	newLight(core, yellow, 14)
	local sparks = newEmitter(core, "sparkles", yellow, 0.9, 0.5, 14)
	sparks.Rate = 90
	local lines = {}
	for i = 1, 6 do
		local part = newPart(folder, "Block", Vector3.new(0.1, 0.1, 0.1), blue, NEON, 1)
		newTrail(part, 0.5, 0.55, if i % 2 == 0 then yellow else blue, blue, 0)
		lines[i] = { part = part, offset = CFrame.new((i % 3 - 1) * 1.2, i * 0.75 - 2.6, 1) }
	end
	local startPosition = msg.position
	local bolts = {}
	local nextBolts = 0
	entry.step = function(t)
		local base = follow()
		core.CFrame = base
		moveShape(lines, base)
		if t >= nextBolts and t < 0.8 then
			nextBolts = t + 0.07 -- new jagged arcs every few frames = crackle
			for _, part in bolts do
				part:Destroy()
			end
			bolts = {}
			local tail = (base * CFrame.new(0, 0, 9)).Position
			if (startPosition - base.Position).Magnitude > 9 then
				tail = startPosition
			end
			for i = 1, 4 do
				local height = Vector3.new(0, i * 1.3 - 3.2, 0)
				local side = base.RightVector * ((i % 2) * 2.4 - 1.2)
				local color = if i % 2 == 0 then yellow else rgb(120, 200, 255)
				for _, part in newBolt(folder, base.Position + height * 0.7, tail + height + side, 6, 0.9, 0.2, color) do
					table.insert(bolts, part)
				end
			end
		end
		local fade = math.clamp((t - DASH_FOLLOW) / 0.35, 0, 1)
		setTransparency(bolts, fade)
		if outline then
			outline.OutlineTransparency = fade
			outline.FillTransparency = 0.35 + 0.65 * fade
		end
		if t > DASH_FOLLOW then
			sparks.Rate = 0
		end
	end
end

-- Emerald: a big cut gem rides behind the player with green streaks and shards.
function builders.trail_dash_emerald(msg)
	local _, follow = dashBase(msg)
	local folder, entry = newEffect(1.15)
	local green = rgb(50, 235, 120)
	-- Cut gem: bright inner table inside a darker long body, pointed at both ends.
	local gem = {}
	local function addGem(shape, offset)
		for _, piece in shape do
			piece.offset = offset * piece.offset
			table.insert(gem, piece)
		end
	end
	local lay = CFrame.Angles(-math.pi / 2, 0, 0) -- tip points forward
	addGem(newKite(folder, 2.1, 2.1, 1.25, 1.3, rgb(16, 170, 84), Enum.Material.Glass, 0.1), lay)
	addGem(newKite(folder, 1.5, 1.5, 0.85, 1.55, rgb(120, 255, 175), NEON, 0.1), lay)
	addGem(newKite(folder, 2, 2, 1.1, 1.2, rgb(30, 205, 105), Enum.Material.Glass, 0.1), lay * CFrame.Angles(0, math.pi / 2, 0))
	local core = newAnchor(folder, msg.position)
	newLight(core, green, 14)
	local dust = newEmitter(core, "sparkles", rgb(140, 255, 180), 0.8, 0.7, 6)
	dust.Rate = 80
	local lines = {}
	for i = 1, 6 do
		local part = newPart(folder, "Block", Vector3.new(0.1, 0.1, 0.1), green, NEON, 1)
		newTrail(part, 0.9, 0.65, rgb(40, 240, 110), rgb(0, 130, 50), 0)
		lines[i] = { part = part, offset = CFrame.new(math.cos(i) * 1.5, math.sin(i) * 1.5 + 0.4, 2) }
	end
	local shards = {}
	for i = 1, 8 do
		shards[i] = {
			shape = newKite(folder, 0.75, 0.75, 0.32, 0.3, rgb(90, 255, 150), NEON),
			velocity = randomDirection() * 7 - msg.direction * 5 + Vector3.new(0, 3, 0),
			spin = math.random() * 8,
			lag = i * 0.03,
		}
	end
	entry.step = function(t)
		local base = follow()
		core.CFrame = base * CFrame.new(0, 0.4, 3)
		moveShape(gem, base * CFrame.new(1.9, 1.6 + math.sin(t * 9) * 0.2, 2.2) * CFrame.Angles(0, 0, t * 5))
		moveShape(lines, base)
		local fade = math.clamp((t - DASH_FOLLOW - 0.1) / 0.4, 0, 1)
		fadeShape(gem, math.max(0.1, fade))
		for _, shard in shards do
			local age = math.max(0, t - shard.lag)
			if not shard.origin and age > 0 then
				shard.origin = core.Position
			end
			moveShape(shard.shape, CFrame.new((shard.origin or core.Position) + shard.velocity * age) * CFrame.Angles(age * shard.spin, age * 5, 0))
			fadeShape(shard.shape, if age > 0 then math.clamp((t - 0.6) / 0.5, 0, 1) else 1)
		end
		if t > DASH_FOLLOW then
			dust.Rate = 0
		end
	end
end

-- ============================================================================
-- Ring-out effects: big enough to read across the arena.
-- ============================================================================

-- Confetti Pop: striped party popper, colourful paper and curly streamers.
function builders.ko_confetti_pop(msg)
	local folder, entry = newEffect(2.3)
	local colors = { rgb(255, 70, 120), rgb(255, 210, 50), rgb(60, 200, 110), rgb(60, 150, 255), rgb(180, 90, 255) }
	-- Point the popper up and sideways to the camera so its stripes are readable.
	local camera = Workspace.CurrentCamera
	local right = camera and camera.CFrame.RightVector or Vector3.xAxis
	local aim = (right * 0.55 + Vector3.yAxis).Unit
	local base = CFrame.lookAt(msg.position - aim * 3, msg.position + aim)
	local cone = {}
	for i = 1, 8 do
		local radius = 0.35 + i * 0.27
		local disc = newPart(folder, "Cylinder", Vector3.new(0.72, radius * 2, radius * 2), if i % 2 == 0 then rgb(255, 205, 50) else rgb(240, 50, 110), PLASTIC)
		disc.CFrame = base * CFrame.new(0, 0, -i * 0.7) * CFrame.Angles(0, math.pi / 2, 0)
		table.insert(cone, disc)
	end
	local mouth = (base * CFrame.new(0, 0, -6)).Position
	local anchor = newAnchor(folder, mouth)
	newLight(anchor, rgb(255, 200, 120), 22)
	newEmitter(anchor, "sparkles", rgb(255, 235, 150), 1.6, 0.7, 30):Emit(24)
	local pieces = {}
	for i = 1, 46 do
		local streamer = i <= 8
		local color = colors[i % #colors + 1]
		local size = if streamer then Vector3.new(0.3, 0.3, 0.3) else Vector3.new(0.75, 0.1, 0.5)
		local part = newPart(folder, "Block", size, color, PLASTIC)
		if streamer then
			newTrail(part, 0.5, 0.9, color, color, 0).LightEmission = 0.2
		end
		pieces[i] = {
			part = part,
			velocity = (aim + randomDirection() * 0.62) * (if streamer then 30 else 16 + math.random() * 22),
			spin = randomDirection() * 12,
			streamer = streamer,
			phase = i,
		}
	end
	entry.step = function(t)
		for _, item in pieces do
			local drag = (1 - math.exp(-2.2 * t)) / 2.2
			local position = mouth + item.velocity * drag - Vector3.new(0, 5 * t * t, 0)
			if item.streamer then
				position += right * math.sin(t * 16 + item.phase) * 1.1 + Vector3.new(0, math.cos(t * 16 + item.phase) * 1.1, 0)
			end
			item.part.CFrame = CFrame.new(position) * CFrame.Angles(item.spin.X * t, item.spin.Y * t, item.spin.Z * t)
			item.part.Transparency = math.clamp((t - 1.7) / 0.6, 0, 1)
		end
		setTransparency(cone, math.clamp((t - 1.1) / 0.5, 0, 1))
	end
end

-- Lightning Strike: thick sky bolt with side branches that hits and sparks.
function builders.ko_lightning_strike(msg)
	local folder, entry = newEffect(1.3)
	local blue, pale = rgb(70, 170, 255), rgb(215, 245, 255)
	local hit = msg.position - Vector3.new(0, 2, 0)
	local anchor = newAnchor(folder, hit)
	local light = newLight(anchor, rgb(140, 210, 255), 45)
	newEmitter(anchor, "sparkles", pale, 2, 0.7, 34):Emit(40)
	local flash = newPart(folder, "Ball", Vector3.one * 4, pale, NEON, 0.2)
	flash.Position = hit
	local bolts = {}
	local glows = {} -- [index in bolts] = true for the soft blue parts
	local function strike()
		for _, part in bolts do
			part:Destroy()
		end
		bolts = {}
		glows = {}
		local function add(list)
			for _, part in list do
				table.insert(bolts, part)
			end
		end
		local top = hit + Vector3.new(math.random(-8, 8), 62, math.random(-8, 8))
		local main = newBolt(folder, top, hit, 9, 3.2, 1.1, pale)
		add(main)
		for _, core in main do -- blue glow around the white core
			local glow = newPart(folder, "Block", core.Size + Vector3.new(1, 1, 0.3), blue, NEON, 0.55)
			glow.CFrame = core.CFrame
			table.insert(bolts, glow)
			glows[#bolts] = true
		end
		for i = 3, 8, 2 do -- branches in the air
			local from = main[i].Position
			local out = randomDirection()
			add(newBolt(folder, from, from + Vector3.new(out.X * 13, -9, out.Z * 13), 4, 1.5, 0.35, rgb(130, 210, 255)))
		end
		for i = 1, 5 do -- arcs along the ground
			local angle = i / 5 * TAU + math.random()
			add(newBolt(folder, hit, hit + Vector3.new(math.cos(angle) * 9, 1.5, math.sin(angle) * 9), 4, 1, 0.3, rgb(130, 210, 255)))
		end
	end
	local strikes = { 0, 0.16, 0.34 }
	local nextStrike = 1
	entry.step = function(t)
		if strikes[nextStrike] and t >= strikes[nextStrike] then
			nextStrike += 1
			strike()
		end
		local fade = math.clamp((t - 0.65) / 0.55, 0, 1)
		for i, part in bolts do
			part.Transparency = math.max(if glows[i] then 0.55 else 0, fade)
		end
		light.Brightness = 6 * (1 - fade)
		flash.Size = Vector3.one * (4 + t * 9)
		flash.Transparency = math.clamp(0.2 + t * 1.6, 0, 1)
	end
end

-- Ice Shatter: crystals grow into a snowflake, hold, then break apart.
function builders.ko_ice_shatter(msg)
	local folder, entry = newEffect(1.9)
	local anchor = newAnchor(folder, msg.position)
	newLight(anchor, rgb(130, 220, 255), 26)
	local frost = newEmitter(anchor, "sparkles", rgb(200, 245, 255), 1.3, 1, 22)
	frost:Emit(30)
	newEmitter(anchor, "smoke", rgb(190, 235, 255), 5, 0.9, 8, { Transparency = NumberSequence.new(0.75, 1) }):Emit(10)
	local crystals = {}
	for i = 1, 18 do
		local long = i <= 8
		local length = if long then 5.4 else 3
		crystals[i] = {
			shape = newKite(
				folder,
				length,
				length * 0.55,
				length * 0.2,
				0.55,
				if i % 3 == 0 then rgb(225, 250, 255) elseif i % 3 == 1 then rgb(120, 215, 255) else rgb(70, 170, 240),
				if i % 3 == 2 then Enum.Material.Ice else NEON,
				0.05
			),
			roll = if long then i / 8 * TAU else (i + 0.5) / 10 * TAU,
			reach = if long then 4 else 2.3,
			depth = (math.random() - 0.5) * 2.4,
			drift = randomDirection(),
			spin = math.random(-7, 7),
		}
	end
	local shattered = false
	entry.step = function(t)
		local facing = faceCamera(msg.position)
		local grow = easeOut(t / 0.22)
		local burst = math.max(0, t - 0.6)
		if burst > 0 and not shattered then
			shattered = true
			frost:Emit(36)
		end
		for _, item in crystals do
			local cframe = facing * CFrame.Angles(item.roll, 0, 0) * CFrame.new(item.depth, item.reach * grow + burst * 20, 0)
			cframe = CFrame.new(item.drift * burst * 5 - Vector3.new(0, 16 * burst * burst, 0)) * cframe * CFrame.Angles(burst * item.spin, burst * item.spin, 0)
			moveShape(item.shape, cframe)
			fadeShape(item.shape, math.clamp(math.max(0.05, (t - 1.2) / 0.65), 0, 1))
		end
	end
end

-- Starburst: white-gold star with long rays and coloured stars flying out.
function builders.ko_starburst(msg)
	local folder, entry = newEffect(1.7)
	local anchor = newAnchor(folder, msg.position)
	newLight(anchor, rgb(255, 210, 130), 34)
	newEmitter(anchor, "sparkles", ColorSequence.new(rgb(255, 245, 200), rgb(255, 150, 80)), 1.5, 1.1, 26):Emit(36)
	local core = newPart(folder, "Ball", Vector3.one * 2.4, rgb(255, 250, 225))
	core.Position = msg.position
	local big = newStar(folder, 8, rgb(255, 200, 60))
	local cross = newStar(folder, 6, rgb(255, 175, 80))
	local colors = { rgb(80, 160, 255), rgb(190, 100, 255), rgb(70, 225, 205), rgb(255, 160, 60), rgb(255, 110, 190) }
	local small = {}
	for i = 1, 12 do
		small[i] = {
			shape = newStar(folder, if i % 2 == 0 then 1.7 else 1.1, colors[i % #colors + 1]),
			angle = i / 12 * TAU,
			speed = 9 + (i % 3) * 3.5,
		}
	end
	entry.step = function(t)
		local facing = faceCamera(msg.position)
		moveShape(big, facing * CFrame.Angles(t * 0.5, 0, 0))
		moveShape(cross, facing * CFrame.Angles(math.pi / 4 + t * 0.5, 0, 0))
		local fade = math.clamp((t - 0.9) / 0.7, 0, 1)
		local twinkle = 0.18 * (0.5 + 0.5 * math.sin(t * 30))
		fadeShape(big, math.max(twinkle, fade))
		fadeShape(cross, math.max(twinkle, fade))
		core.Transparency = fade
		core.Size = Vector3.one * (2.4 + math.sin(t * 20) * 0.35)
		for _, item in small do
			local distance = 2 + item.speed * easeOut(t / 1.1)
			moveShape(item.shape, facing * CFrame.Angles(item.angle, 0, 0) * CFrame.new(0, distance, 0) * CFrame.Angles(t * 3, 0, 0))
			fadeShape(item.shape, math.clamp((t - 1) / 0.6, 0, 1))
		end
	end
end

-- Dark core in front of a glowing disc, used by Black Hole.
local function newDarkSun(folder, radius, darkColor, glowColor, rimColor)
	local core = newPart(folder, "Ball", Vector3.one, darkColor, PLASTIC)
	core.Reflectance = 0
	local rim = newPart(folder, "Cylinder", Vector3.one, rimColor, NEON)
	local glow = newPart(folder, "Cylinder", Vector3.one, glowColor, NEON, 0.5)
	return function(position, scale, fade, shift)
		local size = math.max(radius * 2 * scale, 0.05)
		local facing = faceCamera(position)
		core.Size = Vector3.one * size
		core.CFrame = facing * CFrame.new(0, 0, shift or 0)
		rim.Size = Vector3.new(0.08, size * 1.16, size * 1.16)
		rim.CFrame = facing
		glow.Size = Vector3.new(0.06, size * 1.45, size * 1.45)
		glow.CFrame = facing
		core.Transparency = fade
		rim.Transparency = fade
		glow.Transparency = 0.5 + 0.5 * fade
	end
end

-- Black Hole: black sphere, bright purple rim and a tilted spinning disc.
function builders.ko_black_hole(msg)
	local folder, entry = newEffect(2)
	local anchor = newAnchor(folder, msg.position)
	newLight(anchor, rgb(170, 90, 255), 30)
	local moveSun = newDarkSun(folder, 3.4, rgb(0, 0, 0), rgb(120, 40, 230), rgb(235, 160, 255))
	local rings = {
		{ shape = newRing(folder, 5.4, 26, 0.55, rgb(255, 190, 255)), speed = 3 },
		{ shape = newRing(folder, 6.6, 28, 0.4, rgb(170, 90, 255)), speed = 2.2 },
		{ shape = newRing(folder, 7.7, 30, 0.25, rgb(110, 90, 255)), speed = 1.6 },
	}
	local sucked = {}
	for i = 1, 14 do
		sucked[i] = {
			part = newPart(folder, "Ball", Vector3.one * 0.45, if i % 2 == 0 then rgb(220, 150, 255) else rgb(120, 130, 255)),
			angle = math.random() * TAU,
			start = 11 + math.random() * 5,
			lag = math.random() * 0.6,
		}
	end
	entry.step = function(t)
		-- Grow, hold, then collapse into itself.
		local scale = easeOut(t / 0.3) * (1 - math.clamp((t - 1.5) / 0.45, 0, 1) ^ 2)
		moveSun(msg.position, scale, if t > 1.9 then 1 else 0)
		local camera = Workspace.CurrentCamera
		local yaw = 0
		if camera then
			local _, y = camera.CFrame:ToOrientation()
			yaw = y
		end
		-- Tilted towards the camera like the card: a wide ellipse crossing the core.
		local tilt = CFrame.new(msg.position) * CFrame.Angles(0, yaw, 0) * CFrame.Angles(math.rad(24), 0, math.rad(16))
		for _, ring in rings do
			for _, piece in ring.shape do
				local offset = piece.offset
				piece.part.CFrame = tilt * CFrame.Angles(0, t * ring.speed, 0) * offset.Rotation * CFrame.new(offset.Position.Magnitude * scale, 0, 0)
				piece.part.Transparency = math.clamp(1.15 - scale, 0, 1)
			end
		end
		for _, item in sucked do
			local p = math.clamp((t - item.lag) / 1, 0, 1)
			local radius = item.start * (1 - p * p)
			local angle = item.angle + p * 6
			item.part.Position = (tilt * CFrame.new(math.cos(angle) * radius, 0, math.sin(angle) * radius)).Position
			item.part.Transparency = if p <= 0 or p >= 0.97 then 1 else 0
		end
	end
end

-- Royal Eclipse: near-black sun with a thin gold rim and gold rays, inside a
-- violet galaxy swirl, crossed by a tilted gold and violet orbit ring.
function builders.ko_royal_eclipse(msg)
	local folder, entry = newEffect(2.2)
	local anchor = newAnchor(folder, msg.position)
	local gold = rgb(255, 120, 12)
	newLight(anchor, rgb(190, 110, 255), 30)
	local dust = newEmitter(anchor, "sparkles", ColorSequence.new(rgb(255, 215, 120), rgb(175, 90, 255)), 1.2, 1.2, 18)
	local radius = 3.5
	local core = newPart(folder, "Ball", Vector3.one, rgb(7, 7, 30))
	local corona = rgb(255, 118, 10) -- deeper than gold: bloom lifts it to a bright gold
	local rim = newPart(folder, "Cylinder", Vector3.one, corona)
	local haze = newPart(folder, "Cylinder", Vector3.one, rgb(95, 25, 190), NEON, 0.45)

	local rays = {}
	for i = 1, 16 do -- four long rays like a compass, short ones between
		local length = if i % 4 == 0 then 3.4 elseif i % 2 == 0 then 1.9 else 1.2
		rays[i] = newKite(folder, length, 0.3, if i % 4 == 0 then 0.5 else 0.36, 0.12, corona, NEON, 1)
	end
	local rings = {
		{ shape = newRing(folder, 6.1, 30, 0.34, gold), radius = 6.1 },
		{ shape = newRing(folder, 7, 30, 0.5, rgb(100, 40, 235)), radius = 7 },
	}
	local swirl = {} -- ribbons that spiral in around the sun, violet to blue
	for i = 1, 6 do
		local part = newPart(folder, "Block", Vector3.one * 0.1, rgb(130, 50, 245), NEON, 1)
		part.Position = msg.position
		local trail = newTrail(part, if i % 2 == 0 then 1.9 else 1, 0.95, rgb(150, 60, 255), rgb(50, 50, 230), 0.1)
		trail.Enabled = false
		swirl[i] = { part = part, trail = trail, angle = i / 6 * TAU, reach = if i % 2 == 0 then 5 else 6.4 }
	end

	local flashed = false
	entry.step = function(t)
		local scale = easeOut(t / 0.35)
		local fade = math.clamp((t - 1.65) / 0.5, 0, 1)
		local facing = faceCamera(msg.position)
		local size = math.max(radius * 2 * scale, 0.05)
		core.Size = Vector3.one * size
		core.CFrame = facing
		core.Transparency = fade
		rim.Size = Vector3.new(0.1, size * 1.1, size * 1.1)
		rim.CFrame = facing
		rim.Transparency = fade
		haze.Size = Vector3.new(0.05, size * 1.75, size * 1.75)
		haze.CFrame = facing * CFrame.new(-0.6, 0, 0) -- behind the rim
		haze.Transparency = 0.45 + 0.55 * fade
		if t > 0.3 and not flashed then
			flashed = true
			dust:Emit(36)
		end

		local pulse = 1 + 0.12 * math.sin(t * 9)
		for i, ray in rays do
			moveShape(ray, facing * CFrame.Angles(i / 16 * TAU, 0, 0) * CFrame.new(0, radius * 1.05 * scale * pulse, 0))
			fadeShape(ray, math.max(1 - scale, fade))
		end
		for _, item in swirl do
			local out = item.reach + 4.5 * (1 - easeOut(t / 1.3))
			item.part.CFrame = facing * CFrame.Angles(item.angle - t * 4.2, 0, 0) * CFrame.new(-1, out, 0)
			item.trail.Enabled = t > 0.03 and t < 1.5
		end
		-- The orbit ring leans like the card: low left, high right, passing in front.
		local tilt = facing * CFrame.Angles(0, math.rad(-90), 0) * CFrame.Angles(0, 0, math.rad(-26)) * CFrame.Angles(math.rad(17), 0, 0)
		for _, ring in rings do
			for _, piece in ring.shape do
				piece.part.CFrame = tilt * CFrame.Angles(0, t * 1.4, 0) * piece.offset.Rotation * CFrame.new(ring.radius * scale, 0, 0)
				piece.part.Transparency = math.max(1 - scale, fade)
			end
		end
	end
end

-- ============================================================================
-- Events
-- ============================================================================

gameFxEvent.OnClientEvent:Connect(function(msg)
	if type(msg) ~= "table" or msg.kind ~= "Cosmetic" or typeof(msg.position) ~= "Vector3" then
		return
	end
	local build = builders[msg.id]
	if not build or not Players.LocalPlayer then
		return
	end
	local direction = msg.direction
	if typeof(direction) ~= "Vector3" or direction.Magnitude < 0.1 then
		msg.direction = -Vector3.zAxis
	end
	build(msg)
end)

RunService.RenderStepped:Connect(function()
	local now = os.clock()
	for i = #live, 1, -1 do
		local entry = live[i]
		local t = now - entry.startedAt
		if t >= entry.duration or not entry.step then
			table.remove(live, i)
			entry.folder:Destroy()
		else
			entry.step(t)
		end
	end
end)
