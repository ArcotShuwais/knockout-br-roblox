--[[
	SHOVE OFF! - Main (Script, server only)
	Location: ServerScriptService.KnockoutBR.Main

	The server entry point. It:
	  1. Sets up lighting and the game look.
	  2. Removes the default Studio Baseplate / SpawnLocation, if present.
	  3. Creates the three RemoteEvents the HUD needs.
	  4. Builds the arena and starts the round manager.

	Nothing else needs to be placed in Workspace by hand.
]]

local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Config = require(ReplicatedStorage:WaitForChild("KnockoutBR"):WaitForChild("Shared"):WaitForChild("Config"))
local Arena = require(script.Parent:WaitForChild("Arena"))
local RoundManager = require(script.Parent:WaitForChild("RoundManager"))

-- We spawn every character ourselves, at the right time and place.
-- This stops Roblox from dropping players on a SpawnLocation or at the origin.
Players.CharacterAutoLoads = false

-- ============================================================================
-- Clean up a default Studio place
-- ============================================================================

for _, name in { "Baseplate", "SpawnLocation" } do
	local existing = Workspace:FindFirstChild(name)
	if existing then
		existing:Destroy()
	end
end

-- ============================================================================
-- Look: dark sky, glowing void, light fog so the arena feels high up
-- ============================================================================

local look = Config.Look
Lighting.Ambient = look.Ambient
Lighting.OutdoorAmbient = look.OutdoorAmbient
Lighting.Brightness = look.Brightness
Lighting.ClockTime = look.ClockTime
Lighting.FogColor = look.FogColor
Lighting.FogStart = look.FogStart
Lighting.FogEnd = look.FogEnd
Lighting.GlobalShadows = true

-- ============================================================================
-- Remotes (created by code, so nothing has to be added by hand in Studio)
-- ============================================================================

local function makeRemoteEvent(folder, name)
	local remote = Instance.new("RemoteEvent")
	remote.Name = name
	remote.Parent = folder
	return remote
end

local remotesFolder = Instance.new("Folder")
remotesFolder.Name = "Remotes"
remotesFolder.Parent = ReplicatedStorage

local Remotes = {
	RequestShove = makeRemoteEvent(remotesFolder, "RequestShove"), -- phone -> server: "I tapped SHOVE"
	RequestAbility = makeRemoteEvent(remotesFolder, "RequestAbility"), -- phone -> server: "I tapped my Power Orb ability"
	RoundState = makeRemoteEvent(remotesFolder, "RoundState"), -- server -> phone: timer, alive count, state
	GameFx = makeRemoteEvent(remotesFolder, "GameFx"), -- server -> phone: hits, knockouts, ring warnings
	PassAction = makeRemoteEvent(remotesFolder, "PassAction"), -- phone -> server: claim a Battle Pass reward ("claim", tier, track) or ("buyPremium")
	PassState = makeRemoteEvent(remotesFolder, "PassState"), -- server -> phone: pass XP, claimed keys, premium flag, equipped rewards
	ShopAction = makeRemoteEvent(remotesFolder, "ShopAction"), -- phone -> server: ("buy", itemId) / ("equip", itemId) / ("refresh")
	ShopState = makeRemoteEvent(remotesFolder, "ShopState"), -- server -> phone: coins, owned shop item ids, equipped map
}

-- ============================================================================
-- Start the game
-- ============================================================================

Arena.init()
RoundManager.init(Remotes)
RoundManager.start()

print("[SHOVE OFF!] Server ready. Phase 1: core fun loop.")
