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

-- Cosmic starry sky (procedural, no external skybox image upload needed)
local sky = Lighting:FindFirstChildOfClass("Sky")
if not sky then
	sky = Instance.new("Sky")
	sky.Name = "CosmicSky"
	sky.Parent = Lighting
end
sky.StarCount = look.StarCount or 3500
sky.CelestialBodiesShown = false
sky.SunAngularSize = 0
sky.MoonAngularSize = 0

-- Atmospheric horizon haze fading deep violet into cosmic black
local atmosphere = Lighting:FindFirstChildOfClass("Atmosphere")
if not atmosphere then
	atmosphere = Instance.new("Atmosphere")
	atmosphere.Name = "VoidAtmosphere"
	atmosphere.Parent = Lighting
end
atmosphere.Density = look.AtmosphereDensity or 0.28
atmosphere.Offset = look.AtmosphereOffset or 0.1
atmosphere.Color = look.AtmosphereColor or Color3.fromRGB(36, 14, 72)
atmosphere.Decay = look.AtmosphereDecay or Color3.fromRGB(8, 3, 20)
atmosphere.Haze = look.AtmosphereHaze or 1.6
atmosphere.Glare = look.AtmosphereGlare or 0.15

-- Soft neon bloom and punchy arcade colour grading
local bloom = Lighting:FindFirstChildOfClass("BloomEffect")
if not bloom then
	bloom = Instance.new("BloomEffect")
	bloom.Name = "ArenaBloom"
	bloom.Parent = Lighting
end
bloom.Enabled = true
bloom.Intensity = look.BloomIntensity or 0.42
bloom.Size = look.BloomSize or 22
bloom.Threshold = look.BloomThreshold or 1.05

local colorGrade = Lighting:FindFirstChildOfClass("ColorCorrectionEffect")
if not colorGrade then
	colorGrade = Instance.new("ColorCorrectionEffect")
	colorGrade.Name = "ArenaColor"
	colorGrade.Parent = Lighting
end
colorGrade.Enabled = true
colorGrade.Contrast = look.ColorContrast or 0.12
colorGrade.Saturation = look.ColorSaturation or 0.18
colorGrade.TintColor = look.ColorTint or Color3.fromRGB(240, 234, 255)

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
	RequestGetUp = makeRemoteEvent(remotesFolder, "RequestGetUp"), -- phone/PC -> server: jump input while fallen stands up immediately
	RoundState = makeRemoteEvent(remotesFolder, "RoundState"), -- server -> phone: timer, alive count, state
	GameFx = makeRemoteEvent(remotesFolder, "GameFx"), -- server -> phone: hits, knockouts, ring warnings
	ToggleSpectate = makeRemoteEvent(remotesFolder, "ToggleSpectate"), -- phone -> server: toggle between lobby and arena spectate view
	LeaderboardState = makeRemoteEvent(remotesFolder, "LeaderboardState"), -- server -> phone: Top Wins and Top KOs for the lobby board
	DailyState = makeRemoteEvent(remotesFolder, "DailyState"), -- server -> phone: 7-day login streak & daily first win bonus popups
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
