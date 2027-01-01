--[[
	SHOVE OFF! - DashGuard (LocalScript)
	Location: StarterPlayer.StarterPlayerScripts.KnockoutBR.DashGuard

	Stops your own Dash Strike at the arena edge. The server plans every dash,
	but it sees a player's position late, so on a slow connection its stop could
	come too far out. Your own device moves your character and knows exactly where
	it is, so it holds the line too.

	The server writes the limit on the dash push (LaunchVelocity attribute
	"MaxRadius", studs from the arena centre). While the dash runs, and for
	EdgeBrake seconds after it, any OUTWARD speed at that line is removed.
	Moving inward or along the edge is never touched.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Config = require(ReplicatedStorage:WaitForChild("KnockoutBR"):WaitForChild("Shared"):WaitForChild("Config"))
local CENTER = Config.Arena.Center
local EDGE_BRAKE = Config.Abilities.DashStrike.EdgeBrake

local player = Players.LocalPlayer
local maxRadius = nil
local guardUntil = 0
local recoveringSince = nil

local FALLEN_STATES = {
	[Enum.HumanoidStateType.FallingDown] = true,
	[Enum.HumanoidStateType.GettingUp] = true,
	[Enum.HumanoidStateType.Ragdoll] = true,
	[Enum.HumanoidStateType.Physics] = true,
}

local function isFallen(humanoid, root)
	if not humanoid or humanoid.Health <= 0 then
		return false
	end
	if humanoid.PlatformStand or FALLEN_STATES[humanoid:GetState()] then
		return true
	end
	if root and root.CFrame.UpVector.Y < 0.72 then
		return true
	end
	return false
end

local function withoutOutward(velocity, outward)
	local speed = velocity:Dot(outward)
	return if speed > 0 then velocity - outward * speed else velocity
end

RunService.PreSimulation:Connect(function(dt)
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	if not root then
		return
	end

	local push = root:FindFirstChild("LaunchVelocity")
	local limit = push and push:GetAttribute("MaxRadius")
	if limit then
		maxRadius = limit
		guardUntil = os.clock() + EDGE_BRAKE
		-- Safety net: never let a dash push a fallen/tilted body into the arena floor.
		if isFallen(humanoid, root) then
			if push.VelocityConstraintMode == Enum.VelocityConstraintMode.Plane then
				push.PlaneVelocity = Vector2.zero
			else
				push.VectorVelocity = Vector3.zero
			end
			local v = root.AssemblyLinearVelocity
			if v.Y < 0 then
				root.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
			end
			maxRadius = nil
			guardUntil = 0
			return
		end
	elseif push then
		guardUntil = 0 -- hit by a rival: knockback must work normally
	end

	-- Shorten sluggish automatic Roblox FallingDown/GettingUp tails once PlatformStand ends.
	if humanoid and not humanoid.PlatformStand and not push and FALLEN_STATES[humanoid:GetState()] then
		if not recoveringSince then
			recoveringSince = os.clock()
		elseif os.clock() - recoveringSince >= 0.2 then
			recoveringSince = nil
			humanoid.Jump = false
			root.AssemblyAngularVelocity = Vector3.zero
			local v = root.AssemblyLinearVelocity
			if v.Y > 0 then
				root.AssemblyLinearVelocity = Vector3.new(v.X, 0, v.Z)
			end
			if root.CFrame.UpVector.Y < 0.72 then
				local look = root.CFrame.LookVector
				local flatLook = Vector3.new(look.X, 0, look.Z)
				if flatLook.Magnitude < 0.05 then
					flatLook = Vector3.new(0, 0, -1)
				end
				local standY = (if humanoid.HipHeight > 0 then humanoid.HipHeight else 2) + root.Size.Y / 2
				local pos = root.Position + Vector3.new(0, 0.4, 0)
				local params = RaycastParams.new()
				params.FilterType = Enum.RaycastFilterType.Exclude
				params.FilterDescendantsInstances = { character }
				local floorHit = Workspace:Raycast(root.Position + Vector3.new(0, 3, 0), Vector3.new(0, -8, 0), params)
				if floorHit then
					pos = Vector3.new(pos.X, math.max(pos.Y, floorHit.Position.Y + standY + 0.05), pos.Z)
				end
				root.CFrame = CFrame.lookAt(pos, pos + flatLook.Unit)
				root.AssemblyLinearVelocity = Vector3.new(v.X, 0, v.Z)
			end
			pcall(function()
				humanoid:ChangeState(Enum.HumanoidStateType.Running)
			end)
		end
	else
		recoveringSince = nil
	end

	if not maxRadius or os.clock() > guardUntil then
		maxRadius = nil
		return
	end

	local flat = (root.Position - CENTER) * Vector3.new(1, 0, 1)
	if flat.Magnitude < 0.1 then
		return
	end
	local outward = flat.Unit
	local velocity = root.AssemblyLinearVelocity
	local isPlane = limit and push.VelocityConstraintMode == Enum.VelocityConstraintMode.Plane
	local pushVec = if not limit
		then Vector3.zero
		elseif isPlane then Vector3.new(push.PlaneVelocity.X, 0, push.PlaneVelocity.Y)
		else push.VectorVelocity
	local speed = math.max(velocity:Dot(outward), if limit then pushVec:Dot(outward) else 0)
	-- Look two frames ahead, so the line is not crossed between two checks.
	if speed > 0 and flat.Magnitude + speed * dt * 2 >= maxRadius then
		if limit then
			local clamped = withoutOutward(pushVec, outward)
			if isPlane then
				push.PlaneVelocity = Vector2.new(clamped.X, clamped.Z)
			else
				push.VectorVelocity = clamped
			end
		end
		root.AssemblyLinearVelocity = withoutOutward(velocity, outward)
	end
end)
