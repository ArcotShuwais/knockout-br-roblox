--[[
	SHOVE OFF! - PoseClient (LocalScript)
	Location: StarterPlayer.StarterPlayerScripts.KnockoutBR.PoseClient

	Draws the equipped poses from Config.Poses. The server (BattlePass) sets the
	character attribute "Pose" to "<poseId>/<mode>"; every client then turns the
	joints each frame, after the normal animations were applied. Joints
	that a pose does not list stay straight, so a pose always looks the same.

	"idle" only shows while the character stands still on its feet and blends
	away as soon as it moves or is hit. "podium" always shows, with the pose's
	optional trophy, sparkles and arm motion.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Config = require(ReplicatedStorage:WaitForChild("KnockoutBR"):WaitForChild("Shared"):WaitForChild("Config"))

local BLEND_SPEED = 9 -- how fast the idle stance fades in and out (per second)
local MOTION_SPEED = 9 -- radians per second of the podium arm wave

local active = {} -- [character] = { pose, joints = { [joint] = { base, motion } }, weight, extras }

local function toAngles(a)
	return CFrame.Angles(math.rad(a[1]), math.rad(a[2]), math.rad(a[3]))
end

-- Gold cup held in the right hand (local decoration, welded to the hand).
local function buildTrophy(character, extras)
	local hand = character:FindFirstChild("RightHand")
	local reach = 0.35
	if not hand then
		hand = character:FindFirstChild("Right Arm")
		reach = 1.1
	end
	if not hand then
		return
	end
	-- Arms up means the hand's -Y points at the sky, so the cup is built downwards.
	local pieces = {
		{ "Cylinder", Vector3.new(0.3, 0.95, 0.95), 0.05 }, -- base
		{ "Cylinder", Vector3.new(0.6, 0.3, 0.3), 0.45 }, -- stem
		{ "Ball", Vector3.new(1.15, 1.15, 1.15), 1.05 }, -- bowl
		{ "Cylinder", Vector3.new(0.65, 1.3, 1.3), 1.45 }, -- rim
	}
	for side = -1, 1, 2 do -- handles
		table.insert(pieces, { "Block", Vector3.new(0.18, 0.7, 0.2), 1.35, side * 0.9 })
		table.insert(pieces, { "Block", Vector3.new(0.4, 0.18, 0.2), 1.05, side * 0.7 })
		table.insert(pieces, { "Block", Vector3.new(0.4, 0.18, 0.2), 1.65, side * 0.7 })
	end
	for _, piece in pieces do
		local part = Instance.new("Part")
		part.Name = "Trophy"
		part.Shape = Enum.PartType[piece[1]]
		part.Size = piece[2]
		part.Color = Color3.fromRGB(255, 196, 40)
		part.Material = Enum.Material.SmoothPlastic
		part.Reflectance = 0.15
		part.CanCollide = false
		part.CanQuery = false
		part.CanTouch = false
		part.CastShadow = false
		part.Massless = true
		local offset = CFrame.new(piece[4] or 0, -reach - piece[3], 0)
		if piece[1] == "Cylinder" then
			offset *= CFrame.Angles(0, 0, math.pi / 2)
		end
		part.CFrame = hand.CFrame * offset
		local weld = Instance.new("Weld")
		weld.Part0 = hand
		weld.Part1 = part
		weld.C0 = offset
		weld.Parent = part
		part.Parent = character
		table.insert(extras, part)
	end
end

local function buildSparkle(character, colors, extras)
	local rootPart = character:FindFirstChild("HumanoidRootPart")
	if not rootPart then
		return
	end
	for _, color in colors do
		local emitter = Instance.new("ParticleEmitter")
		emitter.Name = "PoseSparkle"
		emitter.Color = ColorSequence.new(color)
		emitter.LightEmission = 0.7
		emitter.LightInfluence = 0
		emitter.Size = NumberSequence.new(0.7, 0)
		emitter.Lifetime = NumberRange.new(0.6, 1.1)
		emitter.Speed = NumberRange.new(5, 11)
		emitter.SpreadAngle = Vector2.new(180, 180)
		emitter.Rate = 40 / #colors
		emitter.Parent = rootPart
		table.insert(extras, emitter)
	end
end

-- Gold cape: loose anchored strips placed behind the torso every frame. They are
-- never joined to the character and never collide, so they cannot affect the rig.
-- Returns update(dt, onPodium).
local CAPE_ROWS, CAPE_COLUMNS = 6, 5
local CAPE_GOLD, CAPE_SHADE = Color3.fromRGB(255, 200, 50), Color3.fromRGB(222, 146, 20)

local function buildCape(character, extras)
	local torso = character:FindFirstChild("UpperTorso") or character:FindFirstChild("Torso")
	local rootPart = character:FindFirstChild("HumanoidRootPart")
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if not torso or not rootPart or not humanoid then
		return nil
	end
	local folder = Instance.new("Folder")
	folder.Name = "PoseCape"
	folder.Parent = workspace
	table.insert(extras, folder)

	local function newPart(shape, size, color)
		local part = Instance.new("Part")
		part.Shape = shape
		part.Size = size
		part.Color = color
		part.Material = Enum.Material.SmoothPlastic
		part.TopSurface = Enum.SurfaceType.Smooth
		part.BottomSurface = Enum.SurfaceType.Smooth
		part.Anchored = true
		part.CanCollide = false
		part.CanQuery = false
		part.CanTouch = false
		part.CastShadow = false
		part.Parent = folder
		return part
	end

	local size = torso.Size
	local legs = if humanoid.RigType == Enum.HumanoidRigType.R15 then humanoid.HipHeight else 2
	local length = (size.Y + legs) * 0.88
	-- Sit on the real shoulders: some avatars have a torso mesh taller than them.
	local joint = torso:FindFirstChild("RightShoulderRigAttachment")
	local shoulderX = if joint then math.abs(joint.Position.X) * 0.72 else size.X * 0.34
	local shoulderY = if joint then math.min(joint.Position.Y + size.Y * 0.14, size.Y / 2) else size.Y / 2
	local top, back = shoulderY + 0.05, size.Z / 2 + 0.12
	local strips = {}
	for column = 1, CAPE_COLUMNS do
		strips[column] = {}
		for row = 1, CAPE_ROWS do
			strips[column][row] = newPart(Enum.PartType.Block, Vector3.one, if column % 2 == 1 then CAPE_GOLD else CAPE_SHADE)
		end
	end
	local drape = {} -- cloth over each shoulder with a round clasp in front
	for side = -1, 1, 2 do
		table.insert(drape, {
			part = newPart(Enum.PartType.Block, Vector3.new(size.X * 0.26, 0.12, size.Z + 0.3), CAPE_GOLD),
			offset = CFrame.new(side * shoulderX, shoulderY + 0.05, 0.03) * CFrame.Angles(0, 0, -side * 0.2),
		})
		table.insert(drape, {
			part = newPart(Enum.PartType.Ball, Vector3.one * 0.28, CAPE_GOLD),
			offset = CFrame.new(side * shoulderX, shoulderY - 0.04, -size.Z / 2 - 0.1),
		})
	end

	local velocity = Vector3.zero -- smoothed, so the cloth lags behind the body
	return function(dt, onPodium)
		local frame = torso.CFrame
		local moving = rootPart.CFrame:VectorToObjectSpace(rootPart.AssemblyLinearVelocity)
		velocity = velocity:Lerp(moving, math.clamp(dt * 6, 0, 1))
		local now = os.clock()
		local speed = math.clamp(-velocity.Z / 22, -0.1, 1)
		local lift = math.rad((if onPodium then 20 else 13) + 48 * speed)
		local flow = (if onPodium then -1.3 else -0.35) - math.clamp(velocity.X / 22, -1, 1) * 1.2
		local flutter = 0.1 + 0.12 * math.abs(speed)

		local function node(column, row)
			local s = row / CAPE_ROWS
			local across = (column - 0.5) / CAPE_COLUMNS - 0.5
			local wave = math.sin(now * (2.4 + 5 * math.abs(speed)) - s * 4 + column * 0.9) * flutter * s
			local fold = if column % 2 == 1 then 0.1 * s else 0
			return frame * Vector3.new(
				across * size.X * (0.95 + 0.85 * s) + flow * s ^ 1.6 + wave * 0.5,
				top - length * s * math.cos(lift),
				back + length * s * math.sin(lift) + fold + wave
			)
		end

		for column, rows in strips do
			local from = node(column, 0)
			for row, part in rows do
				local to = node(column, row)
				local width = size.X * (0.95 + 0.85 * (row - 0.5) / CAPE_ROWS) / CAPE_COLUMNS * 1.18
				part.Size = Vector3.new(width, (to - from).Magnitude + 0.1, 0.09)
				local up = (from - to).Unit
				local right = frame.RightVector
				part.CFrame = CFrame.fromMatrix((from + to) / 2, (right - up * right:Dot(up)).Unit, up)
				from = to
			end
		end
		for _, item in drape do
			item.part.CFrame = frame * item.offset
		end
	end
end

local function clearEntry(character)
	local entry = active[character]
	if entry then
		entry.added:Disconnect()
		for _, item in entry.extras do
			item:Destroy()
		end
		active[character] = nil
	end
end

-- Standing still on the ground and in control (not walking, falling or stunned).
local function isStill(character)
	local rootPart = character:FindFirstChild("HumanoidRootPart")
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if not rootPart or not humanoid or humanoid.PlatformStand or humanoid.Health <= 0 then
		return false
	end
	local velocity = rootPart.AssemblyLinearVelocity
	return math.abs(velocity.Y) < 4 and Vector3.new(velocity.X, 0, velocity.Z).Magnitude < 1.5
end

-- Returns nil until the avatar's Humanoid has arrived on this client.
local function buildEntry(character, pose)
	local joints, extras = {}, {}
	local poseId, mode = string.match(pose, "^(.-)/(.+)$")
	local def = poseId and Config.Poses[poseId]
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if not humanoid then
		return nil
	end
	def = def or {}
	local isR15 = humanoid.RigType == Enum.HumanoidRigType.R15
	local angles = def[if isR15 then mode .. "R15" else mode] or {}
	local motion = mode == "podium" and def[if isR15 then "MotionR15" else "Motion"] or {}
	local function addJoint(joint)
		-- New avatars use AnimationConstraint joints, older rigs and R6 use Motor6D.
		if joint:IsA("Motor6D") or joint:IsA("AnimationConstraint") then
			joints[joint] = { base = toAngles(angles[joint.Name] or { 0, 0, 0 }), motion = motion[joint.Name] }
		end
	end
	for _, item in character:GetDescendants() do
		addJoint(item)
	end
	-- After a respawn or a join the avatar's joints keep arriving for a while.
	local added = character.DescendantAdded:Connect(addJoint)
	if mode == "podium" then
		if def.Trophy then
			buildTrophy(character, extras)
		end
		if def.Sparkle then
			buildSparkle(character, def.Sparkle, extras)
		end
	end
	return { pose = pose, joints = joints, extras = extras, added = added, weight = 0, wantsCape = def.Cape == true }
end

-- PreSimulation runs after the Animator, so these transforms win the frame.
RunService.PreSimulation:Connect(function(dt)
	for character in active do
		if not character.Parent or not character:GetAttribute("Pose") then
			clearEntry(character)
		end
	end
	local wave = math.sin(os.clock() * MOTION_SPEED)
	for _, player in Players:GetPlayers() do
		local character = player.Character
		local pose = character and character:GetAttribute("Pose")
		if type(pose) == "string" then
			local entry = active[character]
			if not entry or entry.pose ~= pose then
				clearEntry(character)
				entry = buildEntry(character, pose)
				active[character] = entry
			end
			if not entry then
				continue
			end
			if string.sub(pose, -7) == "/podium" then
				entry.weight = 1
			else
				local goal = if isStill(character) then 1 else 0
				local step = dt * BLEND_SPEED
				entry.weight += math.clamp(goal - entry.weight, -step, step)
			end
			if entry.weight > 0 then
				for joint, item in entry.joints do
					local transform = item.base
					if item.motion then
						transform *= toAngles({ item.motion[1] * wave, item.motion[2] * wave, item.motion[3] * wave })
					end
					joint.Transform = if entry.weight >= 1 then transform else joint.Transform:Lerp(transform, entry.weight)
				end
			end
		end
	end
end)

-- Capes follow the finished pose, so they move after the physics step.
RunService.PreRender:Connect(function(dt)
	for character, entry in active do
		if entry.wantsCape and character.Parent then
			if not entry.cape then -- retried until the torso has loaded
				entry.cape = buildCape(character, entry.extras)
			end
			if entry.cape then
				entry.cape(dt, string.sub(entry.pose, -7) == "/podium")
			end
		end
	end
end)
