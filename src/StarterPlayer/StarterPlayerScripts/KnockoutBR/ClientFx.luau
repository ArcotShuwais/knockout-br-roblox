--[[
	SHOVE OFF! - ClientFx (ModuleScript, runs on each player's device)
	Location: StarterPlayer.StarterPlayerScripts.KnockoutBR.ClientFx

	Two jobs:
	  1. Screen shake.  Camera shake is done on the device, after the normal
	     camera has moved for the frame, so it never fights Roblox's camera.
	  2. Loud 2D sounds.  Every cue from Config.Sounds is played locally with
	     SoundService:PlayLocalSound, so it is clear even on a phone speaker.

	Usage:
		ClientFx.start()
		ClientFx.shake(1.0, 0.3)          -- strength in studs, seconds
		ClientFx.play("Hit", 1.0, 1.05)   -- cue name, volume scale, pitch scale
]]

local Debris = game:GetService("Debris")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local SoundService = game:GetService("SoundService")
local Workspace = game:GetService("Workspace")

local Config = require(ReplicatedStorage:WaitForChild("KnockoutBR"):WaitForChild("Shared"):WaitForChild("Config"))

local ClientFx = {}

local SHAKE_BINDING = "KnockoutBR_Shake"
local started = false
local shakeEndsAt = 0
local shakeDuration = 0.001
local shakeStrength = 0

local function startArenaVisuals()
	local startedAt = os.clock()
	local lastRimTick = 0
	local vortexCache = {} -- { model, baseCF, speed }
	local nebulaCache = {} -- { model, baseCF, speed }
	local debrisCache = {} -- { model, baseCF, bobAmp, bobSpeed, bobPhase, spinSpeed }
	local cachedBackdrop = nil
	local cachedArena = nil
	local rimCache = {} -- list of OuterRim parts
	local rimConns = {}

	local function clearRimConns()
		for _, c in rimConns do
			c:Disconnect()
		end
		table.clear(rimConns)
		table.clear(rimCache)
	end

	local function rebuildBackdropCache(backdrop)
		cachedBackdrop = backdrop
		table.clear(vortexCache)
		table.clear(nebulaCache)
		table.clear(debrisCache)

		local vortex = backdrop:FindFirstChild("VortexRings")
		if vortex then
			for _, m in vortex:GetChildren() do
				if m:IsA("Model") and m.PrimaryPart then
					table.insert(vortexCache, {
						model = m,
						baseCF = m:GetPivot(),
						speed = m:GetAttribute("SpinSpeed") or 0.05,
					})
				end
			end
		end

		local nebula = backdrop:FindFirstChild("NebulaBands")
		if nebula then
			for _, m in nebula:GetChildren() do
				if m:IsA("Model") and m.PrimaryPart then
					table.insert(nebulaCache, {
						model = m,
						baseCF = m:GetPivot(),
						speed = m:GetAttribute("SpinSpeed") or 0.008,
					})
				end
			end
		end

		local debris = backdrop:FindFirstChild("AnimatedDebris")
		if debris then
			for _, m in debris:GetChildren() do
				if m:IsA("Model") and m.PrimaryPart then
					table.insert(debrisCache, {
						model = m,
						baseCF = m:GetPivot(),
						bobAmp = m:GetAttribute("BobAmp") or 2,
						bobSpeed = m:GetAttribute("BobSpeed") or 0.5,
						bobPhase = m:GetAttribute("BobPhase") or 0,
						spinSpeed = m:GetAttribute("SpinSpeed") or 0.05,
					})
				end
			end
		end
	end

	local function bindArenaRims(arenaFolder)
		if cachedArena == arenaFolder then
			return
		end
		clearRimConns()
		cachedArena = arenaFolder
		if not arenaFolder then
			return
		end
		for _, child in arenaFolder:GetChildren() do
			if child.Name == "OuterRim" and child:IsA("BasePart") then
				table.insert(rimCache, child)
			end
		end
		table.insert(rimConns, arenaFolder.ChildAdded:Connect(function(child)
			if child.Name == "OuterRim" and child:IsA("BasePart") then
				table.insert(rimCache, child)
			end
		end))
		table.insert(rimConns, arenaFolder.ChildRemoved:Connect(function(child)
			if child.Name == "OuterRim" then
				local idx = table.find(rimCache, child)
				if idx then
					table.remove(rimCache, idx)
				end
			end
		end))
	end

	local dangerHot = Color3.fromRGB(255, 110, 80)
	RunService.Heartbeat:Connect(function()
		local ko = Workspace:FindFirstChild("KnockoutBR")
		if not ko then
			return
		end
		local now = os.clock()
		local t = now - startedAt

		local backdrop = ko:FindFirstChild("Backdrop")
		if backdrop and backdrop ~= cachedBackdrop then
			rebuildBackdropCache(backdrop)
		end

		for _, v in vortexCache do
			if v.model.Parent then
				v.model:PivotTo(v.baseCF * CFrame.Angles(0, t * v.speed, 0))
			end
		end
		for _, n in nebulaCache do
			if n.model.Parent then
				n.model:PivotTo(n.baseCF * CFrame.Angles(0, t * n.speed, 0))
			end
		end
		for _, d in debrisCache do
			if d.model.Parent then
				local bob = math.sin(t * d.bobSpeed + d.bobPhase) * d.bobAmp
				d.model:PivotTo(d.baseCF * CFrame.new(0, bob, 0) * CFrame.Angles(0, t * d.spinSpeed, 0))
			end
		end

		-- Subtle pulsing ring edges + faster glow on the upcoming crumble ring (~15 Hz).
		local arenaFolder = ko:FindFirstChild("Arena")
		if arenaFolder ~= cachedArena then
			bindArenaRims(arenaFolder)
		end
		if arenaFolder and now - lastRimTick >= 0.066 then
			lastRimTick = now
			local nextDrop = arenaFolder:GetAttribute("NextDropRing")
			local dangerPulse = 0.5 + 0.5 * math.sin(t * 6.0)
			for _, rim in rimCache do
				if rim.Parent and rim:GetAttribute("Warning") ~= true then
					local base = rim:GetAttribute("BaseColor")
					if typeof(base) == "Color3" then
						local ring = rim:GetAttribute("Ring") or 0
						if nextDrop and ring == nextDrop then
							rim.Color = base:Lerp(dangerHot, 0.20 + 0.45 * dangerPulse)
						else
							local wave = 0.5 + 0.5 * math.sin(t * 2.2 - ring * 0.55)
							rim.Color = base:Lerp(Color3.new(1, 1, 1), 0.08 * wave)
						end
					end
				end
			end
		end
	end)
end

-- Start the camera shake loop and cosmic arena animations. Safe to call more than once.
function ClientFx.start()
	if started then
		return
	end
	started = true
	startArenaVisuals()

	RunService:BindToRenderStep(SHAKE_BINDING, Enum.RenderPriority.Camera.Value + 2, function()
		local now = os.clock()
		if now >= shakeEndsAt then
			return
		end
		local camera = Workspace.CurrentCamera
		if not camera then
			return
		end

		-- Fade the shake out quickly so it feels like a punch, not a wobble.
		local fade = (shakeEndsAt - now) / shakeDuration
		local strength = shakeStrength * fade * fade

		local offset = Vector3.new(
			(math.random() - 0.5) * 2 * strength,
			(math.random() - 0.5) * 2 * strength,
			0
		)
		local roll = (math.random() - 0.5) * math.rad(3.5) * strength
		camera.CFrame = camera.CFrame * CFrame.new(offset) * CFrame.Angles(0, 0, roll)
	end)
end

-- Shake the screen. "strength" is the max offset in studs, "duration" in seconds.
function ClientFx.shake(strength, duration)
	shakeStrength = strength
	shakeDuration = math.max(duration, 0.01)
	shakeEndsAt = os.clock() + shakeDuration
end

-- Play one of the sounds in Config.Sounds, only on this player's device.
function ClientFx.play(cueName, volumeScale, pitchScale)
	local cue = Config.Sounds[cueName]
	if not cue then
		return
	end

	local sound = Instance.new("Sound")
	sound.SoundId = cue.id
	sound.Volume = cue.volume * (volumeScale or 1)
	sound.PlaybackSpeed = cue.pitch * (pitchScale or 1)
	sound.Parent = SoundService

	SoundService:PlayLocalSound(sound)
	Debris:AddItem(sound, 5)
end

return ClientFx
