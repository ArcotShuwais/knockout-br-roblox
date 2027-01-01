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

local Config = require(ReplicatedStorage:WaitForChild("KnockoutBR"):WaitForChild("Shared"):WaitForChild("Config"))
local CENTER = Config.Arena.Center
local EDGE_BRAKE = Config.Abilities.DashStrike.EdgeBrake

local player = Players.LocalPlayer
local maxRadius = nil
local guardUntil = 0

local function withoutOutward(velocity, outward)
	local speed = velocity:Dot(outward)
	return if speed > 0 then velocity - outward * speed else velocity
end

RunService.PreSimulation:Connect(function(dt)
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if not root then
		return
	end

	local push = root:FindFirstChild("LaunchVelocity")
	local limit = push and push:GetAttribute("MaxRadius")
	if limit then
		maxRadius = limit
		guardUntil = os.clock() + EDGE_BRAKE
	elseif push then
		guardUntil = 0 -- hit by a rival: knockback must work normally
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
	local speed = math.max(velocity:Dot(outward), if limit then push.VectorVelocity:Dot(outward) else 0)
	-- Look two frames ahead, so the line is not crossed between two checks.
	if speed > 0 and flat.Magnitude + speed * dt * 2 >= maxRadius then
		if limit then
			push.VectorVelocity = withoutOutward(push.VectorVelocity, outward)
		end
		root.AssemblyLinearVelocity = withoutOutward(velocity, outward)
	end
end)
