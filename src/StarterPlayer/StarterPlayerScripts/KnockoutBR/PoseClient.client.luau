--[[
	SHOVE OFF! - PoseClient (LocalScript)
	Location: StarterPlayer.StarterPlayerScripts.KnockoutBR.PoseClient

	Draws the equipped poses from Config.Poses. The server (BattlePass) sets the
	character attribute "Pose" to "<poseId>/<mode>"; every client then turns the
	joints each frame, after the normal animations were applied. Joints
	that a pose does not list stay straight, so a pose always looks the same.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Config = require(ReplicatedStorage:WaitForChild("KnockoutBR"):WaitForChild("Shared"):WaitForChild("Config"))

local active = {} -- [character] = { pose = attribute text, joints = { [joint] = CFrame } }

local function buildJoints(character, pose)
	local joints = {}
	local poseId, mode = string.match(pose, "^(.-)/(.+)$")
	local def = poseId and Config.Poses[poseId]
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if not def or not humanoid then
		return joints
	end
	local isR15 = humanoid.RigType == Enum.HumanoidRigType.R15
	local angles = def[if isR15 then mode .. "R15" else mode] or {}
	for _, joint in character:GetDescendants() do
		-- New avatars use AnimationConstraint joints, older rigs and R6 use Motor6D.
		if joint:IsA("Motor6D") or joint:IsA("AnimationConstraint") then
			local a = angles[joint.Name] or { 0, 0, 0 }
			joints[joint] = CFrame.Angles(math.rad(a[1]), math.rad(a[2]), math.rad(a[3]))
		end
	end
	return joints
end

-- PreSimulation runs after the Animator, so these transforms win the frame.
RunService.PreSimulation:Connect(function()
	for character in active do
		if not character.Parent or not character:GetAttribute("Pose") then
			active[character] = nil
		end
	end
	for _, player in Players:GetPlayers() do
		local character = player.Character
		local pose = character and character:GetAttribute("Pose")
		if type(pose) == "string" then
			local entry = active[character]
			if not entry or entry.pose ~= pose then
				entry = { pose = pose, joints = buildJoints(character, pose) }
				active[character] = entry
			end
			for joint, transform in entry.joints do
				joint.Transform = transform
			end
		end
	end
end)
