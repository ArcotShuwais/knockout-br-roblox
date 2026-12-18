--[[
	SHOVE OFF! - HUD (LocalScript, runs on each player's device)
	Location: StarterPlayer.StarterPlayerScripts.KnockoutBR.HUD

	Builds the whole phone HUD in code (no UI objects to add in Studio):
	  * Top bar:  ALIVE count, ROUND number, round timer.
	  * Coin pill under the top bar: total coins and coins earned this round.
	  * Quest panel on the left: the active quests with progress, for example
	    "KNOCK OUTS 1/3". A finished quest is swapped for a new one.
	  * Big round SHOVE button in the bottom-right corner, with a cooldown
	    fill and countdown number. (Desktop test key: E.)
	  * A second round button right above it for the Power Orb ability you
	    hold (DASH / SLAM / TORNADO / MAGNET), in the ability's colour, with
	    its own cooldown fill. It is hidden until you pick up an orb.
	    (Desktop test key: Q.)
	  * Big centre banner for the 3-2-1 countdown, "SHOVE!", and the winner.
	  * "FLOOR CRUMBLING!" warning when a ring turns red.
	  * Small toasts for hits, knockouts, ability pickups and finished quests.
	  * A small "+N" popup next to the coin pill when you earn coins.
	  * Spectator camera: when you are out, the camera follows the fight
	    until the next round starts.

	The server is the boss for cool-downs: every RoundState message carries
	the real cool-down left for SHOVE and for the held ability. The buttons
	start counting down on the tap for instant feedback, then snap to the
	server value (so a rejected tap, like using Magnet Pull with nobody in
	range, does not leave the button stuck on cool-down).

	It also turns server messages into sounds and screen shake (see ClientFx).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Config = require(ReplicatedStorage:WaitForChild("KnockoutBR"):WaitForChild("Shared"):WaitForChild("Config"))
local ClientFx = require(script.Parent:WaitForChild("ClientFx"))

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

local remotes = ReplicatedStorage:WaitForChild("Remotes")
local requestShove = remotes:WaitForChild("RequestShove")
local requestAbility = remotes:WaitForChild("RequestAbility")
local roundStateEvent = remotes:WaitForChild("RoundState")
local gameFxEvent = remotes:WaitForChild("GameFx")

ClientFx.start()

-- ============================================================================
-- Colours and helpers
-- ============================================================================

local COLOR_WHITE = Color3.fromRGB(255, 255, 255)
local COLOR_GOLD = Color3.fromRGB(255, 214, 80)
local COLOR_GAIN = Color3.fromRGB(120, 235, 160) -- green: coins earned this round
local COLOR_RED = Color3.fromRGB(255, 90, 100)
local COLOR_SOFT = Color3.fromRGB(210, 212, 240)
local COLOR_STROKE = Color3.fromRGB(18, 12, 40)
local COLOR_PANEL = Color3.fromRGB(16, 16, 36)

local COLOR_BUTTON_READY = Color3.fromRGB(255, 110, 70)
local COLOR_BUTTON_COOLING = Color3.fromRGB(105, 80, 110)
local COLOR_BUTTON_OFF = Color3.fromRGB(95, 95, 120)
local COLOR_COOL_DARK = Color3.fromRGB(30, 30, 52)

local FONT = Enum.Font.FredokaOne

local function newLabel(parent, name, text, textSize, color, position, size, anchorPoint, alignment)
	local label = Instance.new("TextLabel")
	label.Name = name
	label.Text = text
	label.Font = FONT
	label.TextSize = textSize
	label.TextColor3 = color
	label.BackgroundTransparency = 1
	label.BorderSizePixel = 0
	label.Position = position
	label.Size = size
	label.AnchorPoint = anchorPoint or Vector2.new(0, 0)
	label.TextXAlignment = alignment or Enum.TextXAlignment.Center
	label.Parent = parent
	return label
end

local function addCorner(guiObject, radiusScale)
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(radiusScale, 0)
	corner.Parent = guiObject
	return corner
end

-- Sets the vertical fill fraction (0 = empty/ready, 1 = full) on a round button's
-- UIGradient cooldown overlay. Always stays a crisp circle on every device.
local function setRoundFill(gradient, fillDarkness, progress)
	if progress <= 0.002 then
		gradient.Transparency = NumberSequence.new(1)
	elseif progress >= 0.998 then
		gradient.Transparency = NumberSequence.new(fillDarkness)
	else
		local edge = math.clamp(progress, 0.002, 0.997)
		gradient.Transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0, fillDarkness),
			NumberSequenceKeypoint.new(edge, fillDarkness),
			NumberSequenceKeypoint.new(edge + 0.001, 1),
			NumberSequenceKeypoint.new(1, 1),
		})
	end
end

-- Makes a round, thumb-friendly button with a dark cool-down fill and a label.
-- Returns the button, the fill gradient, the label and the UIStroke.
local function newRoundButton(parent, name, fillDarkness)
	local button = Instance.new("TextButton")
	button.Name = name
	button.Text = ""
	button.AutoButtonColor = true
	button.BackgroundColor3 = COLOR_BUTTON_READY
	button.BorderSizePixel = 0
	button.AnchorPoint = Vector2.new(1, 1)
	button.Parent = parent
	addCorner(button, 0.5) -- exact circle

	local stroke = Instance.new("UIStroke")
	stroke.Thickness = 4
	stroke.Color = COLOR_WHITE
	stroke.Transparency = 0.35
	stroke.Parent = button

	-- Circular overlay with a bottom-to-top UIGradient step so the cooldown fill
	-- never pokes out as a square (ClipsDescendants and CanvasGroup do not
	-- reliably mask rounded shapes on all renderers).
	local fill = Instance.new("Frame")
	fill.Name = "CooldownFill"
	fill.BackgroundColor3 = Color3.fromRGB(10, 10, 25)
	fill.BackgroundTransparency = 0
	fill.BorderSizePixel = 0
	fill.Size = UDim2.fromScale(1, 1)
	fill.ZIndex = 2
	fill.Parent = button
	addCorner(fill, 0.5)

	local fillGradient = Instance.new("UIGradient")
	fillGradient.Rotation = -90 -- 0 at bottom, 1 at top
	fillGradient.Parent = fill
	setRoundFill(fillGradient, fillDarkness, 0)

	local label = newLabel(
		button,
		"ButtonLabel",
		"",
		30,
		COLOR_WHITE,
		UDim2.fromScale(0.5, 0.5),
		UDim2.fromScale(1, 1),
		Vector2.new(0.5, 0.5)
	)
	label.ZIndex = 3
	label.TextStrokeColor3 = Color3.fromRGB(0, 0, 0)
	label.TextStrokeTransparency = 0.55

	return button, fillGradient, label, stroke
end

-- ============================================================================
-- Screen GUI
-- ============================================================================

local screenGui = Instance.new("ScreenGui")
screenGui.Name = "KnockoutHUD"
screenGui.ResetOnSpawn = false -- this script builds it once; keep it across respawns
screenGui.DisplayOrder = 5
screenGui.Parent = playerGui

-- Top bar: ALIVE count | ROUND number | timer
local topBar = Instance.new("Frame")
topBar.Name = "TopBar"
topBar.AnchorPoint = Vector2.new(0.5, 0)
topBar.Position = UDim2.new(0.5, 0, 0, 8)
topBar.Size = UDim2.fromOffset(430, 50)
topBar.BackgroundColor3 = COLOR_PANEL
topBar.BackgroundTransparency = 0.15
topBar.BorderSizePixel = 0
topBar.Parent = screenGui
addCorner(topBar, 0.5)
local topBarStroke = Instance.new("UIStroke")
topBarStroke.Color = COLOR_WHITE
topBarStroke.Transparency = 0.8
topBarStroke.Thickness = 2
topBarStroke.Parent = topBar

local aliveLabel = newLabel(
	topBar,
	"AliveLabel",
	"ALIVE 12/12",
	23,
	COLOR_GOLD,
	UDim2.new(0, 22, 0.5, 0),
	UDim2.fromOffset(132, 40),
	Vector2.new(0, 0.5),
	Enum.TextXAlignment.Left
)

local roundLabel = newLabel(
	topBar,
	"RoundLabel",
	"ROUND 1",
	14,
	COLOR_SOFT,
	UDim2.new(0.5, 0, 0.5, 0),
	UDim2.fromOffset(96, 30),
	Vector2.new(0.5, 0.5)
)

local timerLabel = newLabel(
	topBar,
	"TimerLabel",
	"--:--",
	23,
	COLOR_WHITE,
	UDim2.new(1, -22, 0.5, 0),
	UDim2.fromOffset(110, 40),
	Vector2.new(1, 0.5),
	Enum.TextXAlignment.Right
)

-- Coin pill under the top bar: COINS total | +N THIS ROUND
local coinBar = Instance.new("Frame")
coinBar.Name = "CoinBar"
coinBar.AnchorPoint = Vector2.new(0.5, 0)
coinBar.Position = UDim2.new(0.5, 0, 0, 62)
coinBar.Size = UDim2.fromOffset(320, 30)
coinBar.BackgroundColor3 = COLOR_PANEL
coinBar.BackgroundTransparency = 0.25
coinBar.BorderSizePixel = 0
coinBar.Parent = screenGui
addCorner(coinBar, 0.5)
local coinBarStroke = Instance.new("UIStroke")
coinBarStroke.Color = COLOR_WHITE
coinBarStroke.Transparency = 0.85
coinBarStroke.Thickness = 1.5
coinBarStroke.Parent = coinBar

local coinTotalLabel = newLabel(
	coinBar,
	"CoinTotalLabel",
	"COINS 0",
	18,
	COLOR_GOLD,
	UDim2.new(0, 14, 0.5, 0),
	UDim2.fromOffset(135, 26),
	Vector2.new(0, 0.5),
	Enum.TextXAlignment.Left
)

local coinRoundLabel = newLabel(
	coinBar,
	"CoinRoundLabel",
	"+0 THIS ROUND",
	15,
	COLOR_GAIN,
	UDim2.new(1, -14, 0.5, 0),
	UDim2.fromOffset(155, 26),
	Vector2.new(1, 0.5),
	Enum.TextXAlignment.Right
)

-- Short "+5" popup that floats up beside the coin pill.
local coinPopup = newLabel(
	screenGui,
	"CoinPopup",
	"",
	26,
	COLOR_GOLD,
	UDim2.new(0.5, 172, 0, 62),
	UDim2.fromOffset(120, 32),
	Vector2.new(0, 0.5),
	Enum.TextXAlignment.Left
)
coinPopup.TextStrokeColor3 = COLOR_STROKE
coinPopup.TextStrokeTransparency = 0
coinPopup.Visible = false

-- Quest panel on the left: active quests with progress, e.g. "KNOCK OUTS 1/3".
local questPanel = Instance.new("Frame")
questPanel.Name = "QuestPanel"
questPanel.AnchorPoint = Vector2.new(0, 0.5)
questPanel.Position = UDim2.new(0, 10, 0.5, 12)
questPanel.Size = UDim2.fromOffset(204, 94)
questPanel.BackgroundColor3 = COLOR_PANEL
questPanel.BackgroundTransparency = 0.3
questPanel.BorderSizePixel = 0
questPanel.Parent = screenGui
addCorner(questPanel, 0.2)

local questHeader = newLabel(
	questPanel,
	"QuestHeader",
	"QUESTS",
	13,
	COLOR_GOLD,
	UDim2.new(0, 12, 0, 5),
	UDim2.fromOffset(140, 16),
	Vector2.new(0, 0),
	Enum.TextXAlignment.Left
)

local questRows = {}
local questRowCount = math.clamp(math.floor(Config.Quests.ActiveCount or 3), 1, 10)
for i = 1, questRowCount do
	local row = newLabel(
		questPanel,
		"QuestRow" .. i,
		"",
		16,
		COLOR_WHITE,
		UDim2.new(0, 12, 0, 24 + (i - 1) * 22),
		UDim2.new(1, -20, 0, 20),
		Vector2.new(0, 0),
		Enum.TextXAlignment.Left
	)
	row.Visible = false
	questRows[i] = row
end
questPanel.Visible = false -- shown once the server sends quests

-- "FLOOR CRUMBLING!" label, shown under the coin pill during a ring warning.
local warningLabel = newLabel(
	screenGui,
	"WarningLabel",
	"FLOOR CRUMBLING!",
	26,
	COLOR_RED,
	UDim2.new(0.5, 0, 0, 120),
	UDim2.fromOffset(440, 34),
	Vector2.new(0.5, 0)
)
warningLabel.TextStrokeColor3 = COLOR_STROKE
warningLabel.TextStrokeTransparency = 0
warningLabel.Visible = false

-- Big centre banner (countdown, SHOVE!, winner)
local banner = newLabel(
	screenGui,
	"Banner",
	Config.GameName,
	84,
	COLOR_WHITE,
	UDim2.new(0.5, 0, 0.34, 0),
	UDim2.new(0.92, 0, 0.3, 0),
	Vector2.new(0.5, 0.5)
)
banner.TextScaled = true
banner.TextStrokeColor3 = COLOR_STROKE
banner.TextStrokeTransparency = 0
local bannerSizeLimit = Instance.new("UITextSizeConstraint")
bannerSizeLimit.MaxTextSize = 110
bannerSizeLimit.MinTextSize = 26
bannerSizeLimit.Parent = banner

local subtitle = newLabel(
	screenGui,
	"Subtitle",
	"",
	24,
	COLOR_SOFT,
	UDim2.new(0.5, 0, 0.54, 0),
	UDim2.new(0.9, 0, 0, 36),
	Vector2.new(0.5, 0.5)
)
subtitle.TextStrokeColor3 = COLOR_STROKE
subtitle.TextStrokeTransparency = 0

-- Small toast for hits, knockouts and orb pickups
local toast = newLabel(
	screenGui,
	"Toast",
	"",
	28,
	COLOR_GOLD,
	UDim2.new(0.5, 0, 0.66, 0),
	UDim2.new(0.56, 0, 0, 40),
	Vector2.new(0.5, 0.5)
)
toast.TextScaled = true
toast.TextStrokeColor3 = COLOR_STROKE
toast.TextStrokeTransparency = 0
toast.Visible = false
local toastSizeLimit = Instance.new("UITextSizeConstraint")
toastSizeLimit.MaxTextSize = 28
toastSizeLimit.MinTextSize = 14
toastSizeLimit.Parent = toast

-- "SPECTATING" pill along the bottom edge
local spectateLabel = newLabel(
	screenGui,
	"SpectateLabel",
	"SPECTATING  -  YOU JOIN NEXT ROUND",
	20,
	COLOR_SOFT,
	UDim2.new(0.5, 0, 1, -16),
	UDim2.fromOffset(450, 34),
	Vector2.new(0.5, 1)
)
spectateLabel.BackgroundTransparency = 0.2
spectateLabel.BackgroundColor3 = COLOR_PANEL
spectateLabel.Visible = false
addCorner(spectateLabel, 0.5)

-- ============================================================================
-- Buttons: SHOVE (bottom-right corner) and the Power Orb ability above it
-- ============================================================================

local SHOVE_FILL_DARKNESS = 0.35
local ABILITY_FILL_DARKNESS = 0.3
local shoveButton, cooldownFill, shoveLabel, shoveStroke = newRoundButton(screenGui, "ShoveButton", SHOVE_FILL_DARKNESS)

local abilityButton, abilityCooldownFill, abilityLabel, abilityStroke = newRoundButton(screenGui, "AbilityButton", ABILITY_FILL_DARKNESS)
abilityButton.Visible = false -- shown only while you hold an ability
abilityLabel.Text = ""
abilityLabel.TextScaled = true
local abilityLabelLimit = Instance.new("UITextSizeConstraint")
abilityLabelLimit.MaxTextSize = 26
abilityLabelLimit.MinTextSize = 10
abilityLabelLimit.Parent = abilityLabel

-- Responsive HUD sizing: fits compact Android landscape phones (e.g. 705x338)
-- without overlapping TopBar, PlayerList, QuestPanel, thumbstick, or ability buttons.
local isCompactHud = false
local currentQuestCount = 0
local coinPopupBaseX = 172
local coinPopupBaseY = 62
local passButton = nil -- created right below; layoutHud guards nil
local shopButton = nil -- created right below; layoutHud guards nil
local passTitleLabel = nil -- created right below; layoutHud guards nil
local shopPanel = nil -- created right below; passPanel Visible guard checks nil

local function updateQuestPanelSize()
	if currentQuestCount <= 0 then
		questPanel.Visible = false
		return
	end
	local rowStep = if isCompactHud then 16 else 22
	local rowTop = if isCompactHud then 18 else 24
	local panelW = if isCompactHud then 154 else 204
	local rowTextSize = if isCompactHud then 12 else 16
	questHeader.TextSize = if isCompactHud then 10 else 13
	questHeader.Position = UDim2.new(0, 10, 0, if isCompactHud then 4 else 5)
	for i, row in questRows do
		row.TextSize = rowTextSize
		row.Position = UDim2.new(0, 10, 0, rowTop + (i - 1) * rowStep)
		row.Size = UDim2.new(1, -16, 0, if isCompactHud then 15 else 20)
	end
	questPanel.Size = UDim2.fromOffset(panelW, rowTop + currentQuestCount * rowStep + 4)
	questPanel.Visible = true
end

local function layoutHud()
	local camera = Workspace.CurrentCamera
	local viewport = Vector2.new(1280, 720)
	if camera then
		viewport = camera.ViewportSize
	end
	isCompactHud = viewport.Y < 450 or viewport.X < 900

	if isCompactHud then
		topBar.Position = UDim2.new(0.5, 0, 0, 4)
		topBar.Size = UDim2.fromOffset(math.min(310, math.max(240, viewport.X - 200)), 36)
		aliveLabel.TextSize = 16
		aliveLabel.Position = UDim2.new(0, 14, 0.5, 0)
		aliveLabel.Size = UDim2.fromOffset(100, 28)
		roundLabel.TextSize = 11
		roundLabel.Size = UDim2.fromOffset(72, 24)
		timerLabel.TextSize = 16
		timerLabel.Position = UDim2.new(1, -14, 0.5, 0)
		timerLabel.Size = UDim2.fromOffset(72, 28)

		coinBar.Position = UDim2.new(0.5, 0, 0, 44)
		coinBar.Size = UDim2.fromOffset(244, 24)
		coinTotalLabel.TextSize = 14
		coinTotalLabel.Position = UDim2.new(0, 10, 0.5, 0)
		coinTotalLabel.Size = UDim2.fromOffset(102, 20)
		coinRoundLabel.TextSize = 12
		coinRoundLabel.Position = UDim2.new(1, -10, 0.5, 0)
		coinRoundLabel.Size = UDim2.fromOffset(120, 20)
		coinPopupBaseX = 128
		coinPopupBaseY = 44
		coinPopup.TextSize = 19

		if passTitleLabel then
			passTitleLabel.Position = UDim2.new(0.5, 0, 0, 70)
			passTitleLabel.Size = UDim2.fromOffset(260, 18)
			passTitleLabel.TextSize = 14
		end

		warningLabel.Position = UDim2.new(0.5, 0, 0, 90)
		warningLabel.Size = UDim2.fromOffset(280, 24)
		warningLabel.TextSize = 18

		-- Left column: PASS button at top-left, quests cleanly below it & above thumbstick.
		if passButton then
			passButton.AnchorPoint = Vector2.new(0, 0)
			passButton.Position = UDim2.new(0, 8, 0, 6)
			passButton.Size = UDim2.fromOffset(72, 28)
			passButton.TextSize = 15
		end
		if shopButton then
			shopButton.AnchorPoint = Vector2.new(0, 0)
			shopButton.Position = UDim2.new(0, 8, 0, 38)
			shopButton.Size = UDim2.fromOffset(72, 28)
			shopButton.TextSize = 15
		end
		questPanel.AnchorPoint = Vector2.new(0, 0)
		questPanel.Position = UDim2.new(0, 8, 0, 72)

		spectateLabel.Size = UDim2.fromOffset(math.max(220, math.min(360, viewport.X - 240)), 28)
		spectateLabel.TextSize = 14
		toast.Size = UDim2.new(0.52, 0, 0, 28)
		toastSizeLimit.MaxTextSize = 20

		local shoveSize = math.clamp(math.floor(viewport.Y * 0.25), 74, 88)
		local abilitySize = math.floor(shoveSize * 0.78)
		shoveButton.Size = UDim2.fromOffset(shoveSize, shoveSize)
		shoveButton.Position = UDim2.new(1, -16, 1, -14)
		shoveLabel.TextSize = math.floor(shoveSize * 0.24)
		abilityButton.Size = UDim2.fromOffset(abilitySize, abilitySize)
		abilityButton.Position = UDim2.new(1, -16, 1, -(14 + shoveSize + 10))
		abilityLabelLimit.MaxTextSize = math.max(11, math.floor(abilitySize * 0.24))
	else
		topBar.Position = UDim2.new(0.5, 0, 0, 8)
		topBar.Size = UDim2.fromOffset(430, 50)
		aliveLabel.TextSize = 23
		aliveLabel.Position = UDim2.new(0, 22, 0.5, 0)
		aliveLabel.Size = UDim2.fromOffset(132, 40)
		roundLabel.TextSize = 14
		roundLabel.Size = UDim2.fromOffset(96, 30)
		timerLabel.TextSize = 23
		timerLabel.Position = UDim2.new(1, -22, 0.5, 0)
		timerLabel.Size = UDim2.fromOffset(110, 40)

		coinBar.Position = UDim2.new(0.5, 0, 0, 62)
		coinBar.Size = UDim2.fromOffset(320, 30)
		coinTotalLabel.TextSize = 18
		coinTotalLabel.Position = UDim2.new(0, 14, 0.5, 0)
		coinTotalLabel.Size = UDim2.fromOffset(135, 26)
		coinRoundLabel.TextSize = 15
		coinRoundLabel.Position = UDim2.new(1, -14, 0.5, 0)
		coinRoundLabel.Size = UDim2.fromOffset(155, 26)
		coinPopupBaseX = 172
		coinPopupBaseY = 62
		coinPopup.TextSize = 26

		if passTitleLabel then
			passTitleLabel.Position = UDim2.new(0.5, 0, 0, 96)
			passTitleLabel.Size = UDim2.fromOffset(360, 22)
			passTitleLabel.TextSize = 19
		end

		warningLabel.Position = UDim2.new(0.5, 0, 0, 120)
		warningLabel.Size = UDim2.fromOffset(440, 34)
		warningLabel.TextSize = 26

		if passButton then
			passButton.AnchorPoint = Vector2.new(0, 0)
			passButton.Position = UDim2.new(0, 12, 0, 12)
			passButton.Size = UDim2.fromOffset(90, 36)
			passButton.TextSize = 20
		end
		if shopButton then
			shopButton.AnchorPoint = Vector2.new(0, 0)
			shopButton.Position = UDim2.new(0, 12, 0, 54)
			shopButton.Size = UDim2.fromOffset(90, 36)
			shopButton.TextSize = 20
		end
		questPanel.AnchorPoint = Vector2.new(0, 0.5)
		questPanel.Position = UDim2.new(0, 10, 0.5, 12)

		spectateLabel.Size = UDim2.fromOffset(450, 34)
		spectateLabel.TextSize = 20
		toast.Size = UDim2.new(0.56, 0, 0, 40)
		toastSizeLimit.MaxTextSize = 28

		local shoveSize = math.clamp(math.floor(viewport.Y * 0.27), 86, 132)
		local abilitySize = math.floor(shoveSize * 0.8)
		local margin = 22
		shoveButton.Size = UDim2.fromOffset(shoveSize, shoveSize)
		shoveButton.Position = UDim2.new(1, -24, 1, -margin)
		shoveLabel.TextSize = math.floor(shoveSize * 0.24)
		abilityButton.Size = UDim2.fromOffset(abilitySize, abilitySize)
		abilityButton.Position = UDim2.new(1, -24, 1, -(margin + shoveSize + 14))
		abilityLabelLimit.MaxTextSize = math.max(12, math.floor(abilitySize * 0.24))
	end
	updateQuestPanelSize()
end

local viewportConnection = nil

local function watchViewport()
	if viewportConnection then
		viewportConnection:Disconnect()
		viewportConnection = nil
	end
	local camera = Workspace.CurrentCamera
	if camera then
		viewportConnection = camera:GetPropertyChangedSignal("ViewportSize"):Connect(layoutHud)
	end
end

watchViewport()
Workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(function()
	watchViewport()
	layoutHud()
end)
layoutHud()

-- ============================================================================
-- Battle Pass panel (button, XP bar, 10 tier rows with Free / Premium claim)
-- The server owns all pass data; this panel only shows it and asks to claim.
-- ============================================================================

local passAction = remotes:WaitForChild("PassAction")
local passStateEvent = remotes:WaitForChild("PassState")
local BP = Config.BattlePass

local passInfo = { xp = 0, claimed = {}, premium = false, equipped = {}, premiumActive = false }

local passThresholds = {}
do
	local sum = 0
	for _, tier in BP.Tiers do
		sum += math.floor(tier.XPRequired or 0)
		passThresholds[tier.Tier] = sum
	end
end

local function rewardKey(tierNumber, track, index, reward)
	return string.format("%d_%s_%d_%s", tierNumber, track, index, tostring(reward.Id))
end

local function rewardNames(list)
	local names = {}
	for _, reward in list or {} do
		table.insert(names, tostring(reward.Name or reward.Id))
	end
	if #names == 0 then
		return "-"
	end
	return table.concat(names, ", ")
end

-- Equipped title, shown under the coin pill.
passTitleLabel = newLabel(screenGui, "PlayerTitleLabel", "", 19, COLOR_GOLD, UDim2.new(0.5, 0, 0, 96), UDim2.fromOffset(360, 22), Vector2.new(0.5, 0))
passTitleLabel.TextStrokeColor3 = COLOR_STROKE
passTitleLabel.TextStrokeTransparency = 0
passTitleLabel.Visible = false

passButton = Instance.new("TextButton")
passButton.Name = "PassButton"
passButton.Text = "PASS"
passButton.Font = FONT
passButton.TextSize = 20
passButton.TextColor3 = COLOR_WHITE
passButton.BackgroundColor3 = Color3.fromRGB(150, 80, 255)
passButton.BorderSizePixel = 0
passButton.AnchorPoint = Vector2.new(0, 0)
passButton.Position = UDim2.new(0, 12, 0, 12)
passButton.Size = UDim2.fromOffset(90, 36)
passButton.Parent = screenGui
addCorner(passButton, 0.5)
layoutHud()

local passPanel = Instance.new("Frame")
passPanel.Name = "PassPanel"
passPanel.AnchorPoint = Vector2.new(0.5, 0.5)
passPanel.Position = UDim2.new(0.5, 0, 0.5, 0)
passPanel.Size = UDim2.new(0.90, 0, 0.80, 0)
passPanel.BackgroundColor3 = COLOR_PANEL
passPanel.BackgroundTransparency = 0.02
passPanel.BorderSizePixel = 0
passPanel.Visible = false
passPanel.ZIndex = 20
passPanel.Parent = screenGui
addCorner(passPanel, 0.06)
local passPanelStroke = Instance.new("UIStroke")
passPanelStroke.Color = COLOR_WHITE
passPanelStroke.Transparency = 0.6
passPanelStroke.Thickness = 2
passPanelStroke.Parent = passPanel

local function passLabel(name, text, size, color, position, labelSize, zIndex)
	local label = newLabel(passPanel, name, text, size, color, position, labelSize, Vector2.new(0, 0), Enum.TextXAlignment.Left)
	label.ZIndex = zIndex or 21
	label.TextStrokeColor3 = COLOR_STROKE
	label.TextStrokeTransparency = 0.4
	return label
end

passLabel("PassHeader", "BATTLE PASS  -  " .. tostring(BP.SeasonName), 20, COLOR_GOLD, UDim2.new(0, 12, 0, 8), UDim2.new(1, -66, 0, 26))
local passXpLabel = passLabel("PassXp", "XP 0", 16, COLOR_WHITE, UDim2.new(0, 12, 0, 36), UDim2.new(1, -66, 0, 20))

local passXpBar = Instance.new("Frame")
passXpBar.Name = "PassXpBar"
passXpBar.Position = UDim2.new(0, 12, 0, 60)
passXpBar.Size = UDim2.new(1, -24, 0, 12)
passXpBar.BackgroundColor3 = Color3.fromRGB(40, 40, 70)
passXpBar.BorderSizePixel = 0
passXpBar.ZIndex = 21
passXpBar.Parent = passPanel
addCorner(passXpBar, 0.5)
local passXpFill = Instance.new("Frame")
passXpFill.Name = "Fill"
passXpFill.Size = UDim2.new(0, 0, 1, 0)
passXpFill.BackgroundColor3 = COLOR_GOLD
passXpFill.BorderSizePixel = 0
passXpFill.ZIndex = 22
passXpFill.Parent = passXpBar
addCorner(passXpFill, 0.5)

local passClose = Instance.new("TextButton")
passClose.Name = "PassClose"
passClose.Text = "X"
passClose.Font = FONT
passClose.TextSize = 20
passClose.TextColor3 = COLOR_WHITE
passClose.BackgroundColor3 = COLOR_BUTTON_READY
passClose.BorderSizePixel = 0
passClose.AnchorPoint = Vector2.new(1, 0)
passClose.Position = UDim2.new(1, -10, 0, 8)
passClose.Size = UDim2.fromOffset(40, 32)
passClose.ZIndex = 22
passClose.Parent = passPanel
addCorner(passClose, 0.5)

local passScroll = Instance.new("ScrollingFrame")
passScroll.Name = "PassTiers"
passScroll.Position = UDim2.new(0, 8, 0, 80)
passScroll.Size = UDim2.new(1, -16, 1, -88)
passScroll.BackgroundTransparency = 1
passScroll.BorderSizePixel = 0
passScroll.ScrollBarThickness = 8
passScroll.CanvasSize = UDim2.new(0, 0, 0, #BP.Tiers * 104)
passScroll.ZIndex = 21
passScroll.Parent = passPanel

local passRows = {}

for index, tier in BP.Tiers do
	local row = Instance.new("Frame")
	row.Name = "Tier" .. tostring(tier.Tier)
	row.Position = UDim2.new(0, 0, 0, (index - 1) * 104)
	row.Size = UDim2.new(1, -8, 0, 100)
	row.BackgroundColor3 = Color3.fromRGB(28, 28, 58)
	row.BackgroundTransparency = 0.15
	row.BorderSizePixel = 0
	row.ZIndex = 22
	row.Parent = passScroll
	addCorner(row, 0.12)

	local tierLabel = newLabel(row, "TierLabel", "TIER " .. tostring(tier.Tier), 18, COLOR_GOLD, UDim2.new(0, 8, 0, 4), UDim2.new(0, 150, 0, 24), Vector2.new(0, 0), Enum.TextXAlignment.Left)
	tierLabel.ZIndex = 23

	local freeLabel = newLabel(row, "Free", "FREE: " .. rewardNames(tier.Free), 15, COLOR_GAIN, UDim2.new(0, 8, 0, 30), UDim2.new(1, -114, 0, 32), Vector2.new(0, 0), Enum.TextXAlignment.Left)
	freeLabel.ZIndex = 23
	freeLabel.TextWrapped = true
	freeLabel.TextYAlignment = Enum.TextYAlignment.Top

	local premLabel = newLabel(row, "Premium", "PREMIUM: " .. rewardNames(tier.Premium), 15, COLOR_GOLD, UDim2.new(0, 8, 0, 64), UDim2.new(1, -114, 0, 32), Vector2.new(0, 0), Enum.TextXAlignment.Left)
	premLabel.ZIndex = 23
	premLabel.TextWrapped = true
	premLabel.TextYAlignment = Enum.TextYAlignment.Top

	local function makeButton(name, position)
		local button = Instance.new("TextButton")
		button.Name = name
		button.Text = ""
		button.Font = FONT
		button.TextSize = 15
		button.TextColor3 = COLOR_WHITE
		button.BackgroundColor3 = COLOR_BUTTON_OFF
		button.BorderSizePixel = 0
		button.Position = position
		button.Size = UDim2.fromOffset(98, 30)
		button.ZIndex = 23
		button.Parent = row
		addCorner(button, 0.5)
		return button
	end

	local freeButton = makeButton("FreeButton", UDim2.new(1, -104, 0, 4))
	local premButton = makeButton("PremiumButton", UDim2.new(1, -104, 0, 42))

	passRows[index] = {
		tier = tier,
		freeLabel = freeLabel,
		premLabel = premLabel,
		freeButton = freeButton,
		premButton = premButton,
	}
end

local function setTrackButton(button, text, enabled, color)
	button.Text = text
	button.BackgroundColor3 = color or (if enabled then COLOR_BUTTON_READY else COLOR_BUTTON_OFF)
	button.TextColor3 = if enabled then COLOR_WHITE else COLOR_SOFT
end

local function hasUnclaimed(tierNumber, track, list, claimed)
	for index, reward in list or {} do
		if not claimed[rewardKey(tierNumber, track, index, reward)] then
			return true
		end
	end
	return false
end

local function refreshPassUi()
	local xp = math.floor(tonumber(passInfo.xp) or 0)
	local maxXp = passThresholds[#BP.Tiers] or 0
	local percent = if maxXp > 0 then math.clamp(xp / maxXp, 0, 1) else 0
	passXpLabel.Text = string.format("XP %d / %d  (%d%%)", xp, maxXp, math.floor(percent * 100))
	passXpFill.Size = UDim2.new(percent, 0, 1, 0)

	local claimed = passInfo.claimed or {}
	for _, row in passRows do
		local tier = row.tier
		local number = tier.Tier
		local reached = xp >= (passThresholds[number] or math.huge)

		-- Free track
		if #(tier.Free or {}) == 0 then
			setTrackButton(row.freeButton, "-", false, COLOR_BUTTON_OFF)
		elseif not reached then
			setTrackButton(row.freeButton, "LOCKED", false, COLOR_BUTTON_OFF)
		elseif hasUnclaimed(number, "Free", tier.Free, claimed) then
			setTrackButton(row.freeButton, "CLAIM", true, COLOR_BUTTON_READY)
		else
			setTrackButton(row.freeButton, "CLAIMED", false, COLOR_BUTTON_OFF)
		end

		-- Premium track
		if #(tier.Premium or {}) == 0 then
			setTrackButton(row.premButton, "-", false, COLOR_BUTTON_OFF)
		elseif not passInfo.premiumActive then
			setTrackButton(row.premButton, "SOON", false, COLOR_BUTTON_OFF)
		elseif not passInfo.premium then
			setTrackButton(row.premButton, "BUY", true, Color3.fromRGB(150, 80, 255))
		elseif not reached then
			setTrackButton(row.premButton, "LOCKED", false, COLOR_BUTTON_OFF)
		elseif hasUnclaimed(number, "Premium", tier.Premium, claimed) then
			setTrackButton(row.premButton, "CLAIM", true, COLOR_BUTTON_READY)
		else
			setTrackButton(row.premButton, "CLAIMED", false, COLOR_BUTTON_OFF)
		end
	end

	-- Equipped title, shown under the coin pill (checks Battle Pass and Shop).
	local titleId = passInfo.equipped and passInfo.equipped.Title
	local titleText = nil
	if titleId then
		for _, tier in BP.Tiers do
			for _, list in { tier.Free, tier.Premium } do
				for _, reward in list do
					if reward.Type == "Title" and reward.Id == titleId then
						titleText = reward.Name
					end
				end
			end
		end
		if not titleText and Config.Shop and type(Config.Shop.Items) == "table" then
			for _, item in Config.Shop.Items do
				if item.Type == "Title" and item.Id == titleId then
					titleText = item.Name
				end
			end
		end
	end
	passTitleLabel.Visible = titleText ~= nil
	passTitleLabel.Text = if titleText then "TITLE: " .. titleText else ""
end

for _, row in passRows do
	row.freeButton.Activated:Connect(function()
		if row.freeButton.Text == "CLAIM" then
			passAction:FireServer("claim", row.tier.Tier, "Free")
		end
	end)
	row.premButton.Activated:Connect(function()
		if row.premButton.Text == "CLAIM" then
			passAction:FireServer("claim", row.tier.Tier, "Premium")
		elseif row.premButton.Text == "BUY" then
			passAction:FireServer("buyPremium")
		end
	end)
end

passPanel:GetPropertyChangedSignal("Visible"):Connect(function()
	if passPanel.Visible then
		if shopPanel then
			shopPanel.Visible = false
		end
		refreshPassUi()
	end
end)

passButton.Activated:Connect(function()
	passPanel.Visible = not passPanel.Visible
end)
passClose.Activated:Connect(function()
	passPanel.Visible = false
end)

passStateEvent.OnClientEvent:Connect(function(state)
	if type(state) ~= "table" then
		return
	end
	passInfo.xp = tonumber(state.xp) or 0
	passInfo.claimed = state.claimed or {}
	passInfo.premium = state.premium == true
	passInfo.equipped = state.equipped or {}
	passInfo.premiumActive = state.premiumActive == true
	refreshPassUi()
end)

refreshPassUi()

-- ============================================================================
-- Coin Cosmetic Shop panel (buy titles, trails and ring-out effects with coins)
-- The server owns coin balance, ownership and equipping.
-- ============================================================================

local shopAction = remotes:WaitForChild("ShopAction")
local shopStateEvent = remotes:WaitForChild("ShopState")
local SHOP_ITEMS = (Config.Shop and Config.Shop.Items) or {}

local shopInfo = { coins = 0, owned = {}, equipped = {} }

shopButton = Instance.new("TextButton")
shopButton.Name = "ShopButton"
shopButton.Text = "SHOP"
shopButton.Font = FONT
shopButton.TextSize = 20
shopButton.TextColor3 = COLOR_WHITE
shopButton.BackgroundColor3 = Color3.fromRGB(240, 165, 50)
shopButton.BorderSizePixel = 0
shopButton.AnchorPoint = Vector2.new(0, 0)
shopButton.Position = UDim2.new(0, 12, 0, 54)
shopButton.Size = UDim2.fromOffset(90, 36)
shopButton.Parent = screenGui
addCorner(shopButton, 0.5)
layoutHud()

shopPanel = Instance.new("Frame")
shopPanel.Name = "ShopPanel"
shopPanel.AnchorPoint = Vector2.new(0.5, 0.5)
shopPanel.Position = UDim2.new(0.5, 0, 0.5, 0)
shopPanel.Size = UDim2.new(0.90, 0, 0.80, 0)
shopPanel.BackgroundColor3 = COLOR_PANEL
shopPanel.BackgroundTransparency = 0.02
shopPanel.BorderSizePixel = 0
shopPanel.Visible = false
shopPanel.ZIndex = 20
shopPanel.Parent = screenGui
addCorner(shopPanel, 0.06)
local shopPanelStroke = Instance.new("UIStroke")
shopPanelStroke.Color = COLOR_GOLD
shopPanelStroke.Transparency = 0.5
shopPanelStroke.Thickness = 2
shopPanelStroke.Parent = shopPanel

local shopHeader = newLabel(shopPanel, "ShopHeader", "COSMETIC SHOP", 20, COLOR_GOLD, UDim2.new(0, 12, 0, 8), UDim2.new(1, -66, 0, 26), Vector2.new(0, 0), Enum.TextXAlignment.Left)
shopHeader.ZIndex = 21
shopHeader.TextStrokeColor3 = COLOR_STROKE
shopHeader.TextStrokeTransparency = 0.4

local shopCoinsLabel = newLabel(shopPanel, "ShopCoins", "COINS: 0", 16, COLOR_GAIN, UDim2.new(0, 12, 0, 36), UDim2.new(1, -66, 0, 20), Vector2.new(0, 0), Enum.TextXAlignment.Left)
shopCoinsLabel.ZIndex = 21
shopCoinsLabel.TextStrokeColor3 = COLOR_STROKE
shopCoinsLabel.TextStrokeTransparency = 0.4

local shopClose = Instance.new("TextButton")
shopClose.Name = "ShopClose"
shopClose.Text = "X"
shopClose.Font = FONT
shopClose.TextSize = 20
shopClose.TextColor3 = COLOR_WHITE
shopClose.BackgroundColor3 = COLOR_BUTTON_READY
shopClose.BorderSizePixel = 0
shopClose.AnchorPoint = Vector2.new(1, 0)
shopClose.Position = UDim2.new(1, -10, 0, 8)
shopClose.Size = UDim2.fromOffset(40, 32)
shopClose.ZIndex = 22
shopClose.Parent = shopPanel
addCorner(shopClose, 0.5)

local shopScroll = Instance.new("ScrollingFrame")
shopScroll.Name = "ShopItems"
shopScroll.Position = UDim2.new(0, 8, 0, 66)
shopScroll.Size = UDim2.new(1, -16, 1, -74)
shopScroll.BackgroundTransparency = 1
shopScroll.BorderSizePixel = 0
shopScroll.ScrollBarThickness = 8
shopScroll.CanvasSize = UDim2.new(0, 0, 0, #SHOP_ITEMS * 66)
shopScroll.ZIndex = 21
shopScroll.Parent = shopPanel

local shopTypeLabels = {
	Title = "TITLE",
	ShoveTrail = "SHOVE TRAIL",
	DashTrail = "DASH TRAIL",
	RingOutEffect = "RING-OUT FX",
}

local shopRows = {}
for index, item in SHOP_ITEMS do
	local row = Instance.new("Frame")
	row.Name = "Item_" .. tostring(item.Id)
	row.Position = UDim2.new(0, 0, 0, (index - 1) * 66)
	row.Size = UDim2.new(1, -8, 0, 60)
	row.BackgroundColor3 = Color3.fromRGB(28, 28, 58)
	row.BackgroundTransparency = 0.15
	row.BorderSizePixel = 0
	row.ZIndex = 22
	row.Parent = shopScroll
	addCorner(row, 0.16)

	local swatch = Instance.new("Frame")
	swatch.Name = "Swatch"
	swatch.Position = UDim2.new(0, 10, 0.5, 0)
	swatch.AnchorPoint = Vector2.new(0, 0.5)
	swatch.Size = UDim2.fromOffset(24, 24)
	swatch.BackgroundColor3 = item.Color or COLOR_GOLD
	swatch.BorderSizePixel = 0
	swatch.ZIndex = 23
	swatch.Parent = row
	addCorner(swatch, 0.5)

	local typeLbl = newLabel(row, "TypeLabel", shopTypeLabels[item.Type] or string.upper(tostring(item.Type)), 12, COLOR_SOFT, UDim2.new(0, 44, 0, 8), UDim2.new(1, -162, 0, 16), Vector2.new(0, 0), Enum.TextXAlignment.Left)
	typeLbl.ZIndex = 23

	local nameLbl = newLabel(row, "NameLabel", tostring(item.Name), 18, COLOR_WHITE, UDim2.new(0, 44, 0, 26), UDim2.new(1, -162, 0, 24), Vector2.new(0, 0), Enum.TextXAlignment.Left)
	nameLbl.ZIndex = 23

	local actionBtn = Instance.new("TextButton")
	actionBtn.Name = "ActionButton"
	actionBtn.Text = tostring(item.Price) .. " C"
	actionBtn.Font = FONT
	actionBtn.TextSize = 15
	actionBtn.TextColor3 = COLOR_WHITE
	actionBtn.BackgroundColor3 = COLOR_BUTTON_READY
	actionBtn.BorderSizePixel = 0
	actionBtn.AnchorPoint = Vector2.new(1, 0.5)
	actionBtn.Position = UDim2.new(1, -10, 0.5, 0)
	actionBtn.Size = UDim2.fromOffset(108, 34)
	actionBtn.ZIndex = 23
	actionBtn.Parent = row
	addCorner(actionBtn, 0.5)

	shopRows[index] = {
		item = item,
		button = actionBtn,
	}
end

local function refreshShopUi()
	local coins = math.floor(tonumber(shopInfo.coins) or 0)
	shopCoinsLabel.Text = string.format("COINS: %d", coins)
	local owned = shopInfo.owned or {}
	local equipped = shopInfo.equipped or {}

	for _, row in shopRows do
		local item = row.item
		local isOwned = owned[item.Id] == true
		local isEquipped = equipped[item.Type] == item.Id
		if isEquipped then
			setTrackButton(row.button, "EQUIPPED", false, COLOR_BUTTON_OFF)
		elseif isOwned then
			setTrackButton(row.button, "EQUIP", true, Color3.fromRGB(90, 180, 255))
		elseif coins >= (item.Price or 0) then
			setTrackButton(row.button, tostring(item.Price) .. " COINS", true, Color3.fromRGB(240, 165, 50))
		else
			setTrackButton(row.button, tostring(item.Price) .. " COINS", false, COLOR_BUTTON_OFF)
		end
	end
end

for _, row in shopRows do
	row.button.Activated:Connect(function()
		local txt = row.button.Text
		if txt == "EQUIP" then
			shopAction:FireServer("equip", row.item.Id)
		elseif row.button.BackgroundColor3 ~= COLOR_BUTTON_OFF and string.find(txt, "COINS", 1, true) then
			shopAction:FireServer("buy", row.item.Id)
		end
	end)
end

shopPanel:GetPropertyChangedSignal("Visible"):Connect(function()
	if shopPanel.Visible then
		passPanel.Visible = false
		refreshShopUi()
	end
end)

shopButton.Activated:Connect(function()
	local opening = not shopPanel.Visible
	shopPanel.Visible = opening
	if opening then
		shopAction:FireServer("refresh")
	end
end)
shopClose.Activated:Connect(function()
	shopPanel.Visible = false
end)

shopStateEvent.OnClientEvent:Connect(function(state)
	if type(state) ~= "table" then
		return
	end
	shopInfo.coins = tonumber(state.coins) or 0
	shopInfo.owned = state.owned or {}
	shopInfo.equipped = state.equipped or {}
	refreshShopUi()
end)

refreshShopUi()

-- ============================================================================
-- Local state
-- ============================================================================

local roundInfo = {
	state = "Waiting",
	round = 0,
	alive = 0,
	total = 0,
	timeLeft = 0,
	youAreFighter = false,
	youAlive = false,
	ability = nil,
	shoveCooldownLeft = 0,
	abilityCooldownLeft = 0,
	winnerName = nil,
	winnerUserId = nil,
	suddenDeath = false,
	coinsTotal = 0,
	coinsRound = 0,
	quests = {},
}

-- Local cool-down clocks for the two buttons. They start on the tap (instant
-- feedback) and are snapped to the server value on every RoundState message.
local shoveCooldownEndsAt = 0
local abilityCooldownEndsAt = 0
local lastShoveRequestAt = 0
local lastAbilityRequestAt = 0
local heldAbility = nil -- ability id from the server, e.g. "DashStrike"

local goFlashUntil = 0 -- "SHOVE!" flash after the countdown
local toastUntil = 0
local warningUntil = 0
local lastCountdownNumber = nil

-- Coin popup state
local COIN_POPUP_TIME = 0.9 -- seconds the "+N" popup floats up
local coinPopupAmount = 0
local coinPopupStartedAt = 0
local coinPopupUntil = 0

local function showToast(text, color, duration)
	toast.Text = text
	toast.TextColor3 = color
	toast.Visible = true
	toastUntil = os.clock() + (duration or 1.7)
end

-- Show "+N" beside the coin pill. Gains that arrive together (for example an
-- orb pickup that also finishes a quest) add up into one popup.
local function showCoinPopup(amount)
	amount = math.floor(tonumber(amount) or 0)
	if amount <= 0 then
		return
	end
	local now = os.clock()
	if now < coinPopupUntil then
		coinPopupAmount += amount
	else
		coinPopupAmount = amount
	end
	coinPopupStartedAt = now
	coinPopupUntil = now + COIN_POPUP_TIME
	coinPopup.Text = "+" .. tostring(coinPopupAmount)
	coinPopup.Position = UDim2.new(0.5, coinPopupBaseX, 0, coinPopupBaseY)
	coinPopup.TextTransparency = 0
	coinPopup.TextStrokeTransparency = 0
	coinPopup.Visible = true
end

-- Coin total, coins this round, and the active quest lines from the server.
local function refreshRewards(info)
	coinTotalLabel.Text = "COINS " .. tostring(info.coinsTotal or 0)
	coinRoundLabel.Text = "+" .. tostring(info.coinsRound or 0) .. " THIS ROUND"
	local liveCoins = math.floor(tonumber(info.coinsTotal) or 0)
	if shopInfo.coins ~= liveCoins then
		shopInfo.coins = liveCoins
		refreshShopUi()
	end

	local quests = info.quests or {}
	local shown = 0
	for i, row in questRows do
		local quest = quests[i]
		if quest then
			row.Text = string.format(
				"%s  %d/%d",
				tostring(quest.label or "QUEST"),
				math.floor(tonumber(quest.progress) or 0),
				math.max(1, math.floor(tonumber(quest.goal) or 1))
			)
			row.Visible = true
			shown = i
		else
			row.Visible = false
		end
	end
	currentQuestCount = shown
	updateQuestPanelSize()
end

local function showFloorWarning(duration)
	warningLabel.Visible = true
	warningUntil = os.clock() + duration
end

local function abilityConfigFor(abilityId)
	if not abilityId or abilityId == "Order" then
		return nil
	end
	local abilityConfig = Config.Abilities[abilityId]
	if type(abilityConfig) ~= "table" then
		return nil
	end
	return abilityConfig
end

-- ============================================================================
-- Tapping the buttons
-- ============================================================================

local function tryShove()
	if roundInfo.state ~= "Active" or not roundInfo.youAlive then
		return
	end
	local now = os.clock()
	if now < shoveCooldownEndsAt then
		return
	end

	-- Start the cool-down right away, so the button reacts on the same frame.
	lastShoveRequestAt = now
	shoveCooldownEndsAt = now + Config.Shove.Cooldown
	requestShove:FireServer()
	ClientFx.play("Shove", 0.6, 0.95 + math.random() * 0.1)
end

local function tryAbility()
	if roundInfo.state ~= "Active" or not roundInfo.youAlive then
		return
	end
	local abilityConfig = abilityConfigFor(heldAbility)
	if not abilityConfig then
		return
	end
	local now = os.clock()
	if now < abilityCooldownEndsAt then
		return
	end

	-- Start the cool-down right away. The server confirms it (or cancels it,
	-- for example when Magnet Pull finds nobody in range).
	lastAbilityRequestAt = now
	abilityCooldownEndsAt = now + abilityConfig.Cooldown
	requestAbility:FireServer()
end

shoveButton.Activated:Connect(tryShove)
abilityButton.Activated:Connect(tryAbility)

-- Desktop test shortcuts: E = SHOVE, Q = held ability (gamepad: X / Y).
UserInputService.InputBegan:Connect(function(input, gameProcessed)
	if gameProcessed then
		return
	end
	if input.KeyCode == Enum.KeyCode.E or input.KeyCode == Enum.KeyCode.ButtonX then
		tryShove()
	elseif input.KeyCode == Enum.KeyCode.Q or input.KeyCode == Enum.KeyCode.ButtonY then
		tryAbility()
	end
end)

-- ============================================================================
-- Spectator camera: follow the fight while you are out
-- ============================================================================

local spectating = false
local spectateTarget = nil -- HumanoidRootPart of the fighter we watch
local spectateCFrame = nil -- smoothed camera CFrame
local nextTargetScan = 0

local function findSpectateTarget()
	local center = Config.Arena.Center
	local bestRoot = nil
	local bestDistance = math.huge

	local function consider(character)
		if not character or character == player.Character then
			return
		end
		local humanoid = character:FindFirstChildOfClass("Humanoid")
		local root = character:FindFirstChild("HumanoidRootPart")
		-- The height window skips other spectators (they float at SpectatePosition)
		-- and players who already fell into the void. It keeps real fighters and
		-- the winner standing on the podium.
		local maxHeight = Config.Round.SpectatePosition.Y - 20
		if humanoid and root and humanoid.Health > 0 and root.Position.Y > Config.Round.FallKillY and root.Position.Y < maxHeight then
			local distance = (root.Position - center).Magnitude
			if distance < bestDistance then
				bestRoot = root
				bestDistance = distance
			end
		end
	end

	for _, other in Players:GetPlayers() do
		consider(other.Character)
	end

	local gameFolder = Workspace:FindFirstChild("KnockoutBR")
	local botsFolder = gameFolder and gameFolder:FindFirstChild("Bots")
	if botsFolder then
		for _, model in botsFolder:GetChildren() do
			if model:IsA("Model") then
				consider(model)
			end
		end
	end

	return bestRoot
end

local function setSpectating(value)
	if spectating == value then
		return
	end
	spectating = value
	local camera = Workspace.CurrentCamera

	if value then
		spectateTarget = nil
		spectateCFrame = nil
		nextTargetScan = 0
		if camera then
			camera.CameraType = Enum.CameraType.Scriptable
		end
	else
		if camera then
			camera.CameraType = Enum.CameraType.Custom
			local character = player.Character
			local humanoid = character and character:FindFirstChildOfClass("Humanoid")
			if humanoid then
				camera.CameraSubject = humanoid
			end
		end
	end
end

RunService:BindToRenderStep("KnockoutBR_Spectate", Enum.RenderPriority.Camera.Value + 1, function(dt)
	if not spectating then
		return
	end
	local camera = Workspace.CurrentCamera
	if not camera then
		return
	end

	local now = os.clock()
	if now >= nextTargetScan or (spectateTarget and not spectateTarget.Parent) then
		local newTarget = findSpectateTarget()
		if newTarget ~= spectateTarget then
			spectateTarget = newTarget
			spectateCFrame = nil -- snap to the new fighter
		end
		nextTargetScan = now + 1
	end

	local focus = Config.Arena.Center + Vector3.new(0, 4, 0)
	if spectateTarget and spectateTarget.Parent then
		focus = spectateTarget.Position
	end

	local desired = CFrame.lookAt(focus + Vector3.new(0, 26, 34), focus + Vector3.new(0, 0, -2))
	if spectateCFrame then
		spectateCFrame = spectateCFrame:Lerp(desired, math.clamp(dt * 5, 0, 1))
	else
		spectateCFrame = desired
	end
	camera.CameraType = Enum.CameraType.Scriptable
	camera.CFrame = spectateCFrame
end)

-- When we get a fresh character, make sure the normal camera follows it again.
player.CharacterAdded:Connect(function(character)
	local humanoid = character:WaitForChild("Humanoid", 10)
	if humanoid and not spectating then
		local camera = Workspace.CurrentCamera
		if camera then
			camera.CameraType = Enum.CameraType.Custom
			camera.CameraSubject = humanoid
		end
	end
end)

-- ============================================================================
-- Round state from the server (5 messages a second)
-- ============================================================================

roundStateEvent.OnClientEvent:Connect(function(info)
	local now = os.clock()
	local previousState = roundInfo.state
	roundInfo = info

	-- Top bar
	aliveLabel.Text = string.format("ALIVE %d/%d", info.alive, info.total)
	roundLabel.Text = "ROUND " .. tostring(info.round)

	-- Coins (session total, this round) and quest progress
	refreshRewards(info)

	if info.state == "Active" then
		local seconds = math.max(0, math.ceil(info.timeLeft))
		timerLabel.Text = string.format("%d:%02d", math.floor(seconds / 60), seconds % 60)
		timerLabel.TextColor3 = info.suddenDeath and COLOR_RED or COLOR_WHITE
	else
		timerLabel.Text = "--:--"
		timerLabel.TextColor3 = COLOR_WHITE
	end

	-- Held Power Orb ability and cool-downs come straight from the server.
	heldAbility = info.ability
	if info.state == "Active" then
		-- Only snap when the server says "on cool-down", or when our own tap is
		-- older than 0.45 s (so a tap that arrived after this message is not lost).
		local shoveLeft = info.shoveCooldownLeft or 0
		if shoveLeft > 0 or now - lastShoveRequestAt > 0.45 then
			shoveCooldownEndsAt = now + shoveLeft
		end
		local abilityLeft = info.abilityCooldownLeft or 0
		if abilityLeft > 0 or now - lastAbilityRequestAt > 0.45 then
			abilityCooldownEndsAt = now + abilityLeft
		end
	else
		shoveCooldownEndsAt = 0
		abilityCooldownEndsAt = 0
		lastShoveRequestAt = 0
		lastAbilityRequestAt = 0
	end

	-- Centre banner
	if info.state == "Intermission" then
		-- 3 ... 2 ... 1 countdown, with a rising tick for each number.
		local number = math.max(1, math.ceil(info.timeLeft))
		if number ~= lastCountdownNumber then
			lastCountdownNumber = number
			ClientFx.play("Tick", 0.55, 1.15 - (math.min(number, 3) - 1) * 0.15)
		end
		banner.Visible = true
		banner.Text = tostring(number)
		banner.TextColor3 = COLOR_GOLD
		subtitle.Visible = true
		subtitle.Text = "ROUND " .. tostring(info.round) .. "  -  GET READY"
	elseif info.state == "Active" then
		lastCountdownNumber = nil
		if previousState ~= "Active" then
			goFlashUntil = os.clock() + 0.75
			ClientFx.play("Tick", 0.9, 1.45)
		end
		if os.clock() < goFlashUntil then
			banner.Visible = true
			banner.Text = "SHOVE!"
			banner.TextColor3 = COLOR_GOLD
		else
			banner.Visible = false
		end
		subtitle.Visible = false
	elseif info.state == "Podium" then
		lastCountdownNumber = nil
		banner.Visible = true
		subtitle.Visible = true
		if info.winnerName == nil then
			banner.Text = "DRAW!"
			banner.TextColor3 = COLOR_SOFT
			subtitle.Text = "NOBODY SURVIVED"
		elseif info.winnerUserId == player.UserId then
			banner.Text = "YOU WIN!"
			banner.TextColor3 = COLOR_GOLD
			subtitle.Text = "LAST ONE STANDING"
		else
			banner.Text = info.winnerName .. " WINS!"
			banner.TextColor3 = COLOR_GOLD
			subtitle.Text = "NEXT ROUND STARTING SOON"
		end
	else
		-- Waiting for players
		lastCountdownNumber = nil
		banner.Visible = true
		banner.Text = Config.GameName
		banner.TextColor3 = COLOR_WHITE
		subtitle.Visible = false
	end

	-- Spectating (out of the round, or joined while a round is running)
	local isSpectating = not info.youAlive
	setSpectating(isSpectating)
	spectateLabel.Visible = isSpectating and info.state == "Active"
end)

-- ============================================================================
-- Effects from the server (hits, abilities, orbs, knockouts, crumbling rings)
-- ============================================================================

gameFxEvent.OnClientEvent:Connect(function(message)
	local kind = message.kind

	if kind == "Shove" then
		local iWasHit = false
		for _, userId in message.hitUserIds or {} do
			if userId == player.UserId then
				iWasHit = true
			end
		end

		if iWasHit then
			-- You got launched: loud hit, big shake.
			ClientFx.play("Hurt", 1.0, 0.92 + math.random() * 0.12)
			ClientFx.shake(1.3, 0.45)
			showToast("HIT BY " .. tostring(message.attackerName or "?") .. "!", COLOR_RED)
		elseif message.userId == player.UserId and (message.hitCount or 0) > 0 then
			-- Your shove landed: punchy hit sound and a quick shake.
			ClientFx.play("Hit", 1.0, 0.95 + math.random() * 0.15)
			ClientFx.shake(0.55, 0.22)
			if message.hitCount >= 2 then
				showToast("MULTI HIT x" .. tostring(message.hitCount) .. "!", COLOR_GOLD)
			else
				showToast("SMASH!", COLOR_WHITE, 1.0)
			end
		end
	elseif kind == "OrbPickup" then
		if message.userId == player.UserId then
			-- You grabbed a Power Orb: show and announce the new ability at once.
			local abilityConfig = abilityConfigFor(message.ability)
			heldAbility = message.ability
			abilityCooldownEndsAt = 0 -- a fresh orb is ready to use right away
			lastAbilityRequestAt = 0
			ClientFx.play("Orb", 1.0, 1.0)
			ClientFx.shake(0.25, 0.18)
			showToast("GOT " .. (abilityConfig and abilityConfig.DisplayName or "ABILITY") .. "!", abilityConfig and abilityConfig.Color or COLOR_GOLD, 2.0)
		end
	elseif kind == "Ability" then
		if message.userId == player.UserId then
			-- Your ability started: play its own sound cue.
			local abilityConfig = abilityConfigFor(message.ability)
			if abilityConfig then
				ClientFx.play(abilityConfig.Sound or "Shove", 1.0, 1.0)
				if message.ability == "GroundSlam" then
					ClientFx.shake(0.3, 0.22)
				end
			end
		end
	elseif kind == "AbilityImpact" then
		if message.userId == player.UserId and message.ability == "GroundSlam" then
			-- Your Ground Slam hit the floor: heavy thud and a big shake.
			ClientFx.play("Drop", 0.95, 0.85)
			ClientFx.shake(0.95, 0.38)
		end
	elseif kind == "AbilityHit" then
		if message.victimUserId == player.UserId then
			-- An ability launched you.
			ClientFx.play("Hurt", 1.0, 0.92 + math.random() * 0.12)
			ClientFx.shake(1.3, 0.45)
			showToast("HIT BY " .. tostring(message.attackerName or "?") .. "!", COLOR_RED)
		elseif message.byUserId == player.UserId then
			-- Your ability landed on someone.
			ClientFx.play("Hit", 0.9, 0.95 + math.random() * 0.15)
			ClientFx.shake(0.5, 0.22)
			showToast("SMASH!", COLOR_WHITE, 0.9)
		end
	elseif kind == "Coins" then
		-- Sent only to the player who earned the coins.
		ClientFx.play("Coin", 1.0, 1.0 + math.random() * 0.08)
		showCoinPopup(message.amount or 0)
	elseif kind == "QuestComplete" then
		ClientFx.play("QuestDone", 0.9, 1.0)
		showToast("QUEST DONE!  +" .. tostring(math.floor(tonumber(message.reward) or 0)) .. " COINS", COLOR_GOLD, 2.4)
	elseif kind == "PassXp" then
		local amount = math.floor(tonumber(message.amount) or 0)
		if amount > 0 then
			if message.tierUp then
				showToast("BATTLE PASS +" .. tostring(amount) .. " XP  -  TIER " .. tostring(message.tierUp) .. "!", COLOR_GOLD, 2.4)
			else
				showToast("BATTLE PASS +" .. tostring(amount) .. " XP", COLOR_GOLD, 1.6)
			end
		end
	elseif kind == "Eliminated" then
		if message.userId == player.UserId then
			-- You fell: the fall whoosh and a shake.
			ClientFx.play("Fall", 1.0, 0.8)
			ClientFx.shake(0.8, 0.6)
			if message.byName then
				showToast("KNOCKED OUT BY " .. message.byName .. "!", COLOR_RED, 2.2)
			else
				showToast("KNOCKED OUT!", COLOR_RED, 2.2)
			end
		elseif message.byUserId == player.UserId then
			showToast("KNOCKED OUT " .. tostring(message.name) .. "!", COLOR_GOLD, 2.0)
		end
	elseif kind == "RingWarning" then
		local duration = message.duration or Config.Crumble.WarningTime
		showFloorWarning(duration)
		local ticks = message.ticks or Config.Crumble.WarningTicks
		for i = 0, ticks - 1 do
			task.delay(i, function()
				ClientFx.play("Tick", 0.6, 0.9 + i * 0.15)
			end)
		end
	elseif kind == "RingDrop" then
		ClientFx.play("Drop", 0.75, 0.75)
		ClientFx.shake(0.3, 0.25)
	elseif kind == "Victory" then
		if message.hasWinner ~= false then
			ClientFx.play("Victory", 0.8, 1.0)
		end
	end
end)

-- ============================================================================
-- Per-frame HUD updates (button cool-downs, pulses, timed labels)
-- ============================================================================

RunService.RenderStepped:Connect(function()
	local now = os.clock()
	local canAct = roundInfo.state == "Active" and roundInfo.youAlive

	-- SHOVE button
	local shoveRemaining = shoveCooldownEndsAt - now
	if shoveRemaining > 0 then
		local progress = math.clamp(shoveRemaining / Config.Shove.Cooldown, 0, 1)
		setRoundFill(cooldownFill, SHOVE_FILL_DARKNESS, progress)
		shoveLabel.Text = string.format("%.1f", shoveRemaining)
	else
		setRoundFill(cooldownFill, SHOVE_FILL_DARKNESS, 0)
		shoveLabel.Text = "SHOVE"
	end

	if not canAct then
		shoveButton.BackgroundColor3 = COLOR_BUTTON_OFF
		shoveButton.BackgroundTransparency = 0.35
		shoveStroke.Transparency = 0.6
	elseif shoveRemaining > 0 then
		shoveButton.BackgroundColor3 = COLOR_BUTTON_COOLING
		shoveButton.BackgroundTransparency = 0
		shoveStroke.Transparency = 0.6
	else
		shoveButton.BackgroundColor3 = COLOR_BUTTON_READY
		shoveButton.BackgroundTransparency = 0
		shoveStroke.Transparency = 0.3 + 0.25 * math.sin(now * 6) -- ready pulse
	end

	-- Power Orb ability button (hidden when no ability is held)
	local abilityConfig = abilityConfigFor(heldAbility)
	if abilityConfig then
		abilityButton.Visible = true
		local abilityRemaining = abilityCooldownEndsAt - now
		if abilityRemaining > 0 then
			local progress = math.clamp(abilityRemaining / abilityConfig.Cooldown, 0, 1)
			setRoundFill(abilityCooldownFill, ABILITY_FILL_DARKNESS, progress)
			abilityLabel.Text = string.format("%.1f", abilityRemaining)
		else
			setRoundFill(abilityCooldownFill, ABILITY_FILL_DARKNESS, 0)
			abilityLabel.Text = abilityConfig.ShortName
		end

		if not canAct then
			abilityButton.BackgroundColor3 = COLOR_BUTTON_OFF
			abilityButton.BackgroundTransparency = 0.35
			abilityStroke.Transparency = 0.6
		elseif abilityRemaining > 0 then
			-- Dimmed in the ability's own colour while cooling down.
			abilityButton.BackgroundColor3 = abilityConfig.Color:Lerp(COLOR_COOL_DARK, 0.6)
			abilityButton.BackgroundTransparency = 0
			abilityStroke.Transparency = 0.6
		else
			abilityButton.BackgroundColor3 = abilityConfig.Color
			abilityButton.BackgroundTransparency = 0
			abilityStroke.Transparency = 0.3 + 0.25 * math.sin(now * 6 + 1.5) -- ready pulse
		end
	else
		abilityButton.Visible = false
	end

	-- Timed labels
	if toast.Visible and now >= toastUntil then
		toast.Visible = false
	end
	if warningLabel.Visible and now >= warningUntil then
		warningLabel.Visible = false
	end

	-- Coin popup: float up and fade out
	if coinPopup.Visible then
		local elapsed = now - coinPopupStartedAt
		if now >= coinPopupUntil then
			coinPopup.Visible = false
		else
			local t = math.clamp(elapsed / COIN_POPUP_TIME, 0, 1)
			coinPopup.Position = UDim2.new(0.5, coinPopupBaseX, 0, coinPopupBaseY - math.floor(26 * t))
			local fade = math.clamp((t - 0.55) / 0.45, 0, 1)
			coinPopup.TextTransparency = fade
			coinPopup.TextStrokeTransparency = fade
		end
	end
end)
