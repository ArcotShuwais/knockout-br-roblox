--[[
	SHOVE OFF! - ActionFx (LocalScript)
	Location: StarterPlayer.StarterPlayerScripts.KnockoutBR.ActionFx

	Everything you see and hear from the Chaos Actions (Config.Robux.Actions):
	  * the server-wide banner, for example "Ana triggered METEOR SHOWER!"
	  * the small REVIVE quick-buy button above the spectate bar
	  * the 2x COINS timer beside the coin pill (Config.Boosts.DoubleCoins)
	  * the effects: nuke blast, meteors with their warning rings, the tornado

	Drawing only. ActionService on the server decides what fires, who gets hit and
	which tiles break; this script can only ask for the Roblox purchase prompt.
]]

local Debris = game:GetService("Debris")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local StarterGui = game:GetService("StarterGui")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local Config = require(ReplicatedStorage:WaitForChild("KnockoutBR"):WaitForChild("Shared"):WaitForChild("Config"))
local ClientFx = require(script.Parent:WaitForChild("ClientFx"))

local player = Players.LocalPlayer
local remotes = ReplicatedStorage:WaitForChild("Remotes")
local hud = player:WaitForChild("PlayerGui"):WaitForChild("KnockoutHUD")
local spectateBar = hud:WaitForChild("SpectateBar")

local defs = {}
for _, list in { Config.Robux.Actions, Config.Robux.Boosts, Config.Robux.Gifts } do
	for _, def in list do
		defs[def.Id] = def
	end
end
defs.vip = Config.Vip

-- ============================================================================
-- Banner
-- ============================================================================

local banner = Instance.new("TextLabel")
banner.Name = "ActionBanner"
banner.AnchorPoint = Vector2.new(0.5, 0)
banner.BackgroundColor3 = Color3.fromRGB(18, 14, 34)
banner.BackgroundTransparency = 0.12
banner.BorderSizePixel = 0
banner.Font = Enum.Font.FredokaOne
banner.TextColor3 = Color3.new(1, 1, 1)
banner.TextScaled = true
banner.Visible = false
banner.ZIndex = 40 -- over an open panel too
banner.Parent = hud
local bannerCorner = Instance.new("UICorner")
bannerCorner.CornerRadius = UDim.new(0.5, 0)
bannerCorner.Parent = banner
local bannerStroke = Instance.new("UIStroke")
bannerStroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
bannerStroke.Thickness = 2
bannerStroke.Parent = banner
local bannerPad = Instance.new("UIPadding")
bannerPad.PaddingLeft = UDim.new(0, 14)
bannerPad.PaddingRight = UDim.new(0, 14)
bannerPad.PaddingTop = UDim.new(0, 5)
bannerPad.PaddingBottom = UDim.new(0, 5)
bannerPad.Parent = banner

local bannerToken = 0
local function showBanner(text, color, duration, wide)
	local viewport = Workspace.CurrentCamera.ViewportSize
	local compact = viewport.Y < 450 or viewport.X < 900 -- same rule as the HUD
	banner.Position = UDim2.new(0.5, 0, 0, if compact then 116 else 158)
	if wide then
		banner.Size = if compact then UDim2.fromOffset(340, 46) else UDim2.fromOffset(580, 56)
		banner.TextWrapped = true
	else
		banner.Size = if compact then UDim2.fromOffset(330, 30) else UDim2.fromOffset(560, 46)
		banner.TextWrapped = false
	end
	banner.Text = text
	bannerStroke.Color = color
	banner.Visible = true
	bannerToken += 1
	local token = bannerToken
	task.delay(duration, function()
		if bannerToken == token then
			banner.Visible = false
		end
	end)
end

local function sendSystemChat(text, color)
	task.spawn(function()
		for _ = 1, 6 do
			local ok = pcall(function()
				StarterGui:SetCore("ChatMakeSystemMessage", {
					Text = text,
					Color = color,
					Font = Enum.Font.FredokaOne,
				})
			end)
			if ok then
				return
			end
			task.wait(0.5)
		end
	end)
end

-- ============================================================================
-- Quick-buy: Revive Now, while you are out of a running round
-- ============================================================================

local reviveDef = defs.revive
local reviveButton = Instance.new("TextButton")
reviveButton.Name = "QuickReviveButton"
reviveButton.AnchorPoint = Vector2.new(0.5, 1)
reviveButton.Position = UDim2.new(0.5, 0, 0, -5)
reviveButton.Size = UDim2.fromOffset(150, 28)
reviveButton.BackgroundColor3 = Color3.fromRGB(0, 158, 84)
reviveButton.BorderSizePixel = 0
reviveButton.Font = Enum.Font.GothamBlack
reviveButton.Text = string.format("REVIVE  •  %d R$", reviveDef.RobuxPrice)
reviveButton.TextColor3 = Color3.new(1, 1, 1)
reviveButton.TextSize = 13
reviveButton.Visible = false
reviveButton.Parent = spectateBar -- shows and hides with the spectate bar
local reviveCorner = Instance.new("UICorner")
reviveCorner.CornerRadius = UDim.new(0.5, 0)
reviveCorner.Parent = reviveButton

reviveButton.Activated:Connect(function()
	remotes.ShopAction:FireServer("buyAction", "revive")
end)

remotes:WaitForChild("RoundState").OnClientEvent:Connect(function(info)
	local held = info.heldActions and info.heldActions.revive
	reviveButton.Visible = info.canRevive == true and not held and reviveDef.ProductId ~= 0
end)

-- ============================================================================
-- 2x Coins Server Boost timer. The server sets one Workspace attribute; this
-- counts down from it once a second and sleeps when no boost is running.
-- ============================================================================

local boostPill = Instance.new("TextLabel")
boostPill.Name = "CoinBoostTimer"
boostPill.AnchorPoint = Vector2.new(1, 0.5)
boostPill.Position = UDim2.new(0, -6, 0.5, 0)
boostPill.Size = UDim2.new(0, 84, 1, 0)
boostPill.BackgroundColor3 = defs.coins2x.Color
boostPill.BorderSizePixel = 0
boostPill.Font = Enum.Font.GothamBlack
boostPill.TextColor3 = Color3.fromRGB(44, 28, 0)
boostPill.TextSize = 14
boostPill.Visible = false
boostPill.Parent = hud:WaitForChild("CoinBar")
local boostCorner = Instance.new("UICorner")
boostCorner.CornerRadius = UDim.new(0.5, 0)
boostCorner.Parent = boostPill

local boostTicking = false
local function tickBoost()
	if boostTicking then
		return -- already counting; it reads the new end time by itself
	end
	boostTicking = true
	while true do
		local left = (Workspace:GetAttribute("CoinBoostEnds") or 0) - Workspace:GetServerTimeNow()
		if left <= 0 then
			break
		end
		local seconds = math.ceil(left)
		boostPill.Text = string.format("2x  %d:%02d", seconds // 60, seconds % 60)
		boostPill.Visible = true
		task.wait(math.min(1, left))
	end
	boostPill.Visible = false
	boostTicking = false
end
Workspace:GetAttributeChangedSignal("CoinBoostEnds"):Connect(tickBoost)
task.spawn(tickBoost)

-- ============================================================================
-- Launch Gift remaining spots pill (top-right, clear of all HUD controls)
-- ============================================================================

local launchPill = Instance.new("TextLabel")
launchPill.Name = "LaunchGiftPill"
launchPill.AnchorPoint = Vector2.new(1, 0)
launchPill.BackgroundColor3 = Color3.fromRGB(22, 16, 40)
launchPill.BackgroundTransparency = 0.2
launchPill.BorderSizePixel = 0
launchPill.Font = Enum.Font.FredokaOne
launchPill.TextColor3 = Color3.fromRGB(255, 218, 90)
launchPill.Text = ""
launchPill.Visible = false
launchPill.ZIndex = 12
launchPill.Parent = hud
local launchCorner = Instance.new("UICorner")
launchCorner.CornerRadius = UDim.new(0.5, 0)
launchCorner.Parent = launchPill
local launchStroke = Instance.new("UIStroke")
launchStroke.Color = Color3.fromRGB(255, 214, 80)
launchStroke.Transparency = 0.35
launchStroke.Thickness = 1.5
launchStroke.Parent = launchPill

local function updateLaunchPill()
	local remaining = Workspace:GetAttribute("LaunchGiftRemaining")
	if type(remaining) ~= "number" then
		launchPill.Visible = false
		return
	end
	local limit = Workspace:GetAttribute("LaunchGiftLimit")
	if type(limit) ~= "number" or limit < 1 then
		limit = (Config.LaunchPromo and Config.LaunchPromo.Limit) or 100
	end
	local viewport = Workspace.CurrentCamera.ViewportSize
	local compact = viewport.Y < 450 or viewport.X < 900
	launchPill.Position = if compact then UDim2.new(1, -8, 0, 8) else UDim2.new(1, -12, 0, 12)
	launchPill.Size = if compact then UDim2.fromOffset(146, 22) else UDim2.fromOffset(186, 28)
	launchPill.TextSize = if compact then 11 else 14
	launchPill.Text = string.format("Launch gift: %d/%d left", math.max(0, math.floor(remaining)), math.floor(limit))
	launchPill.Visible = true
end

Workspace:GetAttributeChangedSignal("LaunchGiftRemaining"):Connect(updateLaunchPill)
Workspace:GetAttributeChangedSignal("LaunchGiftLimit"):Connect(updateLaunchPill)
Workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"):Connect(updateLaunchPill)
updateLaunchPill()

-- ============================================================================
-- World effects
-- ============================================================================

local function newPart(name, shape, size, cframe, color, transparency, material)
	local part = Instance.new("Part")
	part.Name = name
	part.Shape = shape
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	part.Size = size
	part.CFrame = cframe
	part.Color = color
	part.Transparency = transparency
	part.Material = material or Enum.Material.Neon
	part.Parent = Workspace
	return part
end

-- A flat disc on the floor. Cylinders lie along X, so turn it upright.
local function newDisc(name, position, radius, color, transparency)
	return newPart(
		name,
		Enum.PartType.Cylinder,
		Vector3.new(0.15, radius * 2, radius * 2),
		CFrame.new(position + Vector3.new(0, 0.15, 0)) * CFrame.Angles(0, 0, math.rad(90)),
		color,
		transparency
	)
end

local function play(part, duration, goal, style)
	TweenService:Create(part, TweenInfo.new(duration, style or Enum.EasingStyle.Quad, Enum.EasingDirection.Out), goal):Play()
	Debris:AddItem(part, duration + 0.05)
end

-- Shake harder when it happens close to you.
local function shakeNear(position, strength, duration)
	local camera = Workspace.CurrentCamera
	local distance = (camera.CFrame.Position - position).Magnitude
	ClientFx.shake(strength * math.clamp(1 - distance / 220, 0.25, 1), duration)
end

local function burst(position, color, count, speed, size)
	local holder = newPart("ActionBurst", Enum.PartType.Ball, Vector3.one, CFrame.new(position), color, 1)
	local emitter = Instance.new("ParticleEmitter")
	emitter.Color = ColorSequence.new(Color3.new(1, 1, 1), color)
	emitter.Size = NumberSequence.new(size, 0)
	emitter.Lifetime = NumberRange.new(0.5, 1)
	emitter.Speed = NumberRange.new(speed * 0.5, speed)
	emitter.SpreadAngle = Vector2.new(180, 180)
	emitter.LightEmission = 0.8
	emitter.Drag = 2
	emitter.Rate = 0
	emitter.Parent = holder
	emitter:Emit(count)
	Debris:AddItem(holder, 1.2)
end

local worldFx = {}

function worldFx.nuke(message)
	local color = defs.nuke.Color
	local floor = Vector3.new(message.position.X, Config.Arena.Center.Y, message.position.Z)
	for i, tint in { Color3.new(1, 1, 1), color, Color3.fromRGB(255, 120, 40) } do
		task.delay((i - 1) * 0.07, function()
			local ring = newDisc("NukeRing", floor + Vector3.new(0, i * 0.1, 0), 3, tint, 0.25)
			play(ring, 0.55, { Size = Vector3.new(0.15, message.radius * 2, message.radius * 2), Transparency = 1 })
		end)
	end
	local ball = newPart("NukeBall", Enum.PartType.Ball, Vector3.one * 4, CFrame.new(message.position), color, 0.1)
	play(ball, 0.5, { Size = Vector3.one * message.radius * 1.1, Transparency = 1 })
	burst(message.position, color, 60, 70, 3)
	ClientFx.play("Slam", 1.0, 0.7)
	shakeNear(message.position, 2, 0.6)
end

function worldFx.meteor(message)
	local color = defs.meteor.Color
	local spot, warn = message.position, message.warn
	-- Fair warning first: a dark shadow that fills up inside a bright ring.
	local edge = newDisc("MeteorRing", spot, message.radius, Color3.fromRGB(255, 60, 40), 0.35)
	local shadow = newDisc("MeteorShadow", spot + Vector3.new(0, 0.08, 0), message.radius - 1, Color3.fromRGB(15, 5, 10), 0.35)
	shadow.Material = Enum.Material.SmoothPlastic
	local core = newDisc("MeteorCore", spot + Vector3.new(0, 0.16, 0), 0.5, color, 0.2)
	TweenService:Create(core, TweenInfo.new(warn, Enum.EasingStyle.Linear), { Size = Vector3.new(0.15, message.radius * 2 - 3, message.radius * 2 - 3) }):Play()

	local drop = Vector3.new(22, 85, 14)
	local rock = newPart("Meteor", Enum.PartType.Ball, Vector3.one * 7, CFrame.new(spot + drop), Color3.fromRGB(95, 45, 35), 0, Enum.Material.Slate)
	local fire = Instance.new("ParticleEmitter")
	fire.Color = ColorSequence.new(Color3.fromRGB(255, 220, 120), color)
	fire.Size = NumberSequence.new(6, 0)
	fire.Lifetime = NumberRange.new(0.35, 0.5)
	fire.Speed = NumberRange.new(2, 6)
	fire.LightEmission = 1
	fire.Rate = 70
	fire.Parent = rock
	TweenService:Create(rock, TweenInfo.new(warn, Enum.EasingStyle.Quad, Enum.EasingDirection.In), { Position = spot }):Play()
	ClientFx.play("Fall", 0.5, 1.3)

	task.wait(warn)
	for _, part in { edge, shadow, core, rock } do
		part:Destroy()
	end
	local ring = newDisc("MeteorBlast", spot, 2, color, 0.1)
	play(ring, 0.4, { Size = Vector3.new(0.15, message.radius * 3, message.radius * 3), Transparency = 1 })
	burst(spot + Vector3.new(0, 2, 0), color, 35, 45, 2.5)
	ClientFx.play("Drop", 0.9, 1.1)
	shakeNear(spot, 1.1, 0.35)
end

function worldFx.tornado(message)
	local color = defs.tornado.Color
	local path, radius = message.path, message.radius
	local offsetAt = Config.Actions.tornadoOffset
	local center = Config.Arena.Center
	local white = Color3.new(1, 1, 1)

	-- A funnel of see-through discs, each a little wider and wobbling on its own,
	-- with bright streaks running around it.
	local model = Instance.new("Model")
	model.Name = "MegaTornado"
	local layers, streaks = {}, {}
	local LAYERS = 12
	for i = 1, LAYERS do
		local r = radius * (0.35 + 1.05 * (i - 1) / (LAYERS - 1))
		local disc = newPart("Layer", Enum.PartType.Cylinder, Vector3.new(4.6, r * 2, r * 2), CFrame.new(), color:Lerp(white, i / LAYERS * 0.4), 0.45 + 0.3 * i / LAYERS)
		disc.Parent = model
		layers[i] = disc
		for s = 1, 2 do
			local streak = newPart("Streak", Enum.PartType.Block, Vector3.new(r * 1.1, 0.9, 0.6), CFrame.new(), white, 0.15)
			streak.Parent = model
			table.insert(streaks, { part = streak, height = (i - 0.5) * 4, radius = r, phase = s * math.pi + i * 0.7 })
		end
	end
	-- Dust kicked up where it touches the floor.
	local dust = Instance.new("ParticleEmitter")
	dust.Color = ColorSequence.new(white, color)
	dust.Size = NumberSequence.new(3, 8)
	dust.Transparency = NumberSequence.new(0.35, 1)
	dust.Lifetime = NumberRange.new(0.5, 0.9)
	dust.Speed = NumberRange.new(14, 26)
	dust.SpreadAngle = Vector2.new(180, 180)
	dust.Rate = 60
	dust.Parent = layers[1]
	local marker = newDisc("TornadoShadow", center, radius, Color3.fromRGB(10, 25, 30), 0.45)
	marker.Material = Enum.Material.SmoothPlastic
	marker.Parent = model
	model.Parent = Workspace
	ClientFx.play("Tornado", 1.0, 0.7)

	local startedAt = os.clock()
	local connection
	connection = RunService.RenderStepped:Connect(function()
		local t = os.clock() - startedAt
		-- The round ended or the path is done: shrink away.
		local state = Workspace:FindFirstChild("KnockoutBR")
		if t >= path.duration or (state and state:FindFirstChild("Podium")) then
			connection:Disconnect()
			dust.Enabled = false
			for _, part in model:GetDescendants() do
				if part:IsA("BasePart") then
					TweenService:Create(part, TweenInfo.new(0.4), { Transparency = 1 }):Play()
				end
			end
			Debris:AddItem(model, 0.45)
			return
		end
		local eye = center + offsetAt(path, t)
		marker.CFrame = CFrame.new(eye + Vector3.new(0, 0.2, 0)) * CFrame.Angles(0, 0, math.rad(90))
		for i, disc in layers do
			local wobble = Vector3.new(math.cos(t * 5 + i * 0.6), 0, math.sin(t * 5 + i * 0.6)) * (i * 0.25)
			disc.CFrame = CFrame.new(eye + wobble + Vector3.new(0, (i - 0.5) * 4, 0)) * CFrame.Angles(0, 0, math.rad(90))
		end
		for _, streak in streaks do
			local a = streak.phase + t * 11
			local out = Vector3.new(math.cos(a), 0, math.sin(a))
			local position = eye + out * streak.radius + Vector3.new(0, streak.height, 0)
			streak.part.CFrame = CFrame.lookAt(position, position + out)
		end
	end)
	for i = 1, 3 do
		task.delay(i * path.duration / 4, function()
			ClientFx.play("Tornado", 0.8, 0.75)
			shakeNear(center + offsetAt(path, i * path.duration / 4), 0.8, 0.5)
		end)
	end
end

function worldFx.revive(message)
	local color = defs.revive.Color
	local ring = newDisc("ReviveRing", message.position, 1, color, 0.1)
	play(ring, 0.6, { Size = Vector3.new(0.15, message.radius * 2, message.radius * 2), Transparency = 1 })
	local beam = newPart("ReviveBeam", Enum.PartType.Cylinder, Vector3.new(60, 6, 6), CFrame.new(message.position + Vector3.new(0, 30, 0)) * CFrame.Angles(0, 0, math.rad(90)), color, 0.35)
	play(beam, 0.8, { Size = Vector3.new(60, 0.2, 0.2), Transparency = 1 })
	burst(message.position + Vector3.new(0, 3, 0), color, 30, 25, 1.8)
end

-- ============================================================================
-- Messages from the server
-- ============================================================================

remotes:WaitForChild("GameFx").OnClientEvent:Connect(function(message)
	if type(message) ~= "table" then
		return
	end
	if message.kind == "Action" then
		local def = defs[message.action]
		if not def then
			return
		end
		if message.userId == player.UserId then
			hud.ShopPanel.Visible = false -- you bought it: now watch it
		end
		showBanner(tostring(message.name) .. " triggered " .. message.label .. "!", def.Color, 2.6)
		ClientFx.play("Victory", 0.45, 1.25)
	elseif message.kind == "ActionHeld" then
		local def = defs[message.action]
		showBanner(message.text, if def then def.Color else Color3.new(1, 1, 1), 3)
		ClientFx.play("Orb", 0.8, 0.9)
	elseif message.kind == "LaunchGift" then
		local gold = Color3.fromRGB(255, 214, 80)
		showBanner(tostring(message.text), gold, 6, true)
		if type(message.chatText) == "string" and message.chatText ~= "" then
			sendSystemChat(message.chatText, gold)
		end
		ClientFx.play("Victory", 0.5, 1.15)
	elseif message.kind == "ActionFx" and worldFx[message.fx] then
		worldFx[message.fx](message)
	end
end)
