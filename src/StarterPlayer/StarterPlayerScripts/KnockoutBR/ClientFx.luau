--[[
	Knockout BR - ClientFx (ModuleScript, runs on each player's device)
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

-- Start the camera shake loop. Safe to call more than once.
function ClientFx.start()
	if started then
		return
	end
	started = true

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
