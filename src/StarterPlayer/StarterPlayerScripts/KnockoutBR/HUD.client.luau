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
local syncingPanels = false -- true while one panel is closing the other
local setPanelVisible = nil -- assigned once both panels exist; the only modal switch
local refreshShopUi = nil -- assigned with the Cosmetics panel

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
-- Roblox-style tabbed panels: Battle Pass (Rewards / Premium) & Cosmetics (Shop / Equip)
-- The server owns all XP, claims, coin balance, ownership and equipping.
-- ============================================================================

local RBX_PANEL_BG = Color3.fromRGB(40, 40, 44)
local RBX_PANEL_TRANSP = 0.06
local RBX_CARD_BG = Color3.fromRGB(46, 46, 52)
local RBX_TAB_TEXT_IDLE = Color3.fromRGB(206, 210, 218)
local RBX_STROKE = Color3.fromRGB(255, 255, 255)
local RBX_ACCENT = Color3.fromRGB(0, 162, 255)
local RBX_FONT = Enum.Font.GothamMedium
local RBX_FONT_BOLD = Enum.Font.GothamBold

-- Per-panel colour themes in the Roblox tab style: warm gold for Battle Pass,
-- cool teal for the Cosmetics shop. Panel background is a near-white base so
-- the UIGradient wash tints it without breaking text contrast.
local PASS_THEME = {
	panelBase = Color3.fromRGB(48, 42, 36),
	accent = Color3.fromRGB(255, 178, 62),
	accentDeep = Color3.fromRGB(122, 72, 16),
	headerTop = Color3.fromRGB(150, 96, 28),
	headerBottom = Color3.fromRGB(68, 46, 20),
	tintTop = Color3.fromRGB(255, 238, 208),
	tintBottom = Color3.fromRGB(255, 250, 240),
	tabIdle = Color3.fromRGB(62, 50, 34),
	activeText = Color3.fromRGB(36, 24, 6),
	stroke = Color3.fromRGB(255, 196, 96),
}
local SHOP_THEME = {
	panelBase = Color3.fromRGB(34, 46, 48),
	accent = Color3.fromRGB(46, 214, 208),
	accentDeep = Color3.fromRGB(12, 92, 100),
	headerTop = Color3.fromRGB(16, 122, 128),
	headerBottom = Color3.fromRGB(16, 52, 58),
	tintTop = Color3.fromRGB(212, 248, 246),
	tintBottom = Color3.fromRGB(240, 252, 251),
	tabIdle = Color3.fromRGB(30, 58, 62),
	activeText = Color3.fromRGB(6, 30, 34),
	stroke = Color3.fromRGB(96, 232, 228),
}

local function addPixelCorner(guiObject, px)
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, px)
	corner.Parent = guiObject
	return corner
end

local function addLightStroke(guiObject, transparency, thickness, color)
	local stroke = Instance.new("UIStroke")
	stroke.Color = color or RBX_STROKE
	stroke.Transparency = transparency or 0.82
	stroke.Thickness = thickness or 1
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.Parent = guiObject
	return stroke
end

local function makeRbxPanel(name, theme)
	local panel = Instance.new("Frame")
	panel.Name = name
	panel.AnchorPoint = Vector2.new(0.5, 0.5)
	panel.Position = UDim2.new(0.5, 0, 0.5, 0)
	panel.Size = UDim2.new(0.90, 0, 0.82, 0)
	panel.BackgroundColor3 = theme.panelBase
	panel.BackgroundTransparency = RBX_PANEL_TRANSP
	panel.BorderSizePixel = 0
	panel.Visible = false
	panel.ZIndex = 20
	panel.Parent = screenGui
	addPixelCorner(panel, 12)
	local stroke = addLightStroke(panel, 0.35, 1.5, theme.stroke)

	-- Subtle colour wash over the dark translucent panel body.
	local wash = Instance.new("UIGradient")
	wash.Name = "PanelWash"
	wash.Rotation = 90
	wash.Color = ColorSequence.new(theme.tintTop, theme.tintBottom)
	wash.Parent = panel

	-- Coloured header band behind the tab row.
	local header = Instance.new("Frame")
	header.Name = "HeaderBand"
	header.Position = UDim2.new(0, 0, 0, 0)
	header.Size = UDim2.new(1, 0, 0, 45)
	header.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
	header.BackgroundTransparency = 0
	header.BorderSizePixel = 0
	header.ZIndex = 21
	header.Parent = panel
	addPixelCorner(header, 12)
	local headerGrad = Instance.new("UIGradient")
	headerGrad.Rotation = 90
	headerGrad.Color = ColorSequence.new(theme.headerTop, theme.headerBottom)
	headerGrad.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.28),
		NumberSequenceKeypoint.new(1, 0.1),
	})
	headerGrad.Parent = header

	return panel, stroke
end

local function makeRbxTab(parent, name, text, posX, width, theme)
	local tab = Instance.new("TextButton")
	tab.Name = name
	tab.Text = text
	tab.Font = RBX_FONT
	tab.TextSize = 14
	tab.TextColor3 = RBX_TAB_TEXT_IDLE
	tab.BackgroundColor3 = theme.tabIdle
	tab.BorderSizePixel = 0
	tab.Position = UDim2.new(0, posX, 0, 10)
	tab.Size = UDim2.fromOffset(width, 30)
	tab.ZIndex = 22
	tab.Parent = parent
	addPixelCorner(tab, 8)
	local tabStroke = addLightStroke(tab, 0.65, 1, theme.stroke)
	tab:SetAttribute("TabTheme", 0)
	return tab, tabStroke
end

local function setTabActive(tab, active, theme)
	tab.BackgroundColor3 = if active then theme.accent else theme.tabIdle
	tab.TextColor3 = if active then theme.activeText else RBX_TAB_TEXT_IDLE
	tab.Font = if active then RBX_FONT_BOLD else RBX_FONT
end

local function makeRbxClose(parent, name, theme)
	local btn = Instance.new("TextButton")
	btn.Name = name
	btn.Text = "X"
	btn.Font = RBX_FONT_BOLD
	btn.TextSize = 15
	btn.TextColor3 = COLOR_WHITE
	btn.BackgroundColor3 = theme.accentDeep
	btn.BorderSizePixel = 0
	btn.AnchorPoint = Vector2.new(1, 0)
	btn.Position = UDim2.new(1, -10, 0, 10)
	btn.Size = UDim2.fromOffset(32, 30)
	btn.ZIndex = 22
	btn.Parent = parent
	addPixelCorner(btn, 8)
	addLightStroke(btn, 0.55, 1, theme.stroke)
	return btn
end

local function setTrackButton(button, text, enabled, color)
	button.Text = text
	button.Font = RBX_FONT
	button.BackgroundColor3 = color or (if enabled then RBX_ACCENT else Color3.fromRGB(52, 52, 52))
	button.TextColor3 = if enabled then COLOR_WHITE else Color3.fromRGB(170, 170, 170)
end

-- ============================================================================
-- Battle Pass panel (tabs: Rewards | Premium)
-- ============================================================================

local passAction = remotes:WaitForChild("PassAction")
local passStateEvent = remotes:WaitForChild("PassState")
local BP = Config.BattlePass

local passInfo = {
	xp = 0,
	claimed = {},
	premium = false,
	equipped = {},
	premiumActive = BP.PremiumGamePassId ~= 0,
	premiumPrice = BP.PremiumPriceRobux or 249,
}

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

local function resolveTitleName(titleId)
	if not titleId then
		return nil
	end
	for _, tier in BP.Tiers do
		for _, list in { tier.Free, tier.Premium } do
			for _, reward in list do
				if reward.Type == "Title" and reward.Id == titleId then
					return reward.Name
				end
			end
		end
	end
	if Config.Shop and type(Config.Shop.Items) == "table" then
		for _, item in Config.Shop.Items do
			if item.Type == "Title" and item.Id == titleId then
				return item.Name
			end
		end
	end
	return nil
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
passButton.BackgroundColor3 = Color3.fromRGB(196, 124, 24)
passButton.BorderSizePixel = 0
passButton.AnchorPoint = Vector2.new(0, 0)
passButton.Position = UDim2.new(0, 12, 0, 12)
passButton.Size = UDim2.fromOffset(90, 36)
passButton.Parent = screenGui
addCorner(passButton, 0.5)
layoutHud()

local passPanel = makeRbxPanel("PassPanel", PASS_THEME)
local passTabRewards = makeRbxTab(passPanel, "TabRewards", "Rewards", 12, 92, PASS_THEME)
local passTabPremium = makeRbxTab(passPanel, "TabPremium", "Premium", 110, 92, PASS_THEME)
local passClose = makeRbxClose(passPanel, "PassClose", PASS_THEME)


local passXpLabel = newLabel(passPanel, "PassXp", "XP 0 / 3300 (0%)", 13, COLOR_SOFT, UDim2.new(0, 214, 0, 14), UDim2.new(1, -264, 0, 22), Vector2.new(0, 0), Enum.TextXAlignment.Right)
passXpLabel.Font = RBX_FONT
passXpLabel.ZIndex = 22

local passDivider = Instance.new("Frame")
passDivider.Position = UDim2.new(0, 12, 0, 48)
passDivider.Size = UDim2.new(1, -24, 0, 1)
passDivider.BackgroundColor3 = PASS_THEME.accent
passDivider.BackgroundTransparency = 0.55
passDivider.BorderSizePixel = 0
passDivider.ZIndex = 21
passDivider.Parent = passPanel

-- Procedural 36x36 code-drawn icon badge for each Battle Pass reward (no uploaded assets).
local function iconColorForReward(reward)
	local id = tostring(reward and reward.Id or "")
	local t = tostring(reward and reward.Type or "")
	if t == "Coins" then
		return Color3.fromRGB(255, 200, 60)
	elseif t == "Title" then
		return if id == "title_unstoppable" then Color3.fromRGB(255, 115, 70) else Color3.fromRGB(115, 205, 255)
	elseif t == "ShoveTrail" then
		return Color3.fromRGB(60, 225, 255)
	elseif t == "DashTrail" then
		return Color3.fromRGB(255, 235, 95)
	elseif t == "AbilitySkin" then
		return if id == "skin_slam_lava_ring" then Color3.fromRGB(255, 110, 45) else Color3.fromRGB(120, 215, 255)
	elseif t == "ShoveSkin" then
		return Color3.fromRGB(235, 80, 85)
	elseif t == "RingOutEffect" then
		if id == "ko_confetti_pop" then
			return Color3.fromRGB(255, 115, 195)
		elseif id == "ko_lightning_strike" then
			return Color3.fromRGB(255, 230, 80)
		else
			return Color3.fromRGB(165, 95, 255)
		end
	elseif t == "Aura" then
		return Color3.fromRGB(175, 110, 255)
	elseif t == "VictoryEmote" then
		return Color3.fromRGB(100, 220, 145)
	elseif t == "VictoryPose" then
		return Color3.fromRGB(225, 230, 245)
	end
	return Color3.fromRGB(150, 150, 165)
end

local function makeIconShape(parent, size, pos, rot, color, cornerPx, transp)
	local f = Instance.new("Frame")
	f.Size = size
	f.Position = pos
	f.AnchorPoint = Vector2.new(0.5, 0.5)
	f.Rotation = rot or 0
	f.BackgroundColor3 = color
	f.BackgroundTransparency = transp or 0
	f.BorderSizePixel = 0
	f.ZIndex = 24
	f.Parent = parent
	if cornerPx then
		addPixelCorner(f, cornerPx)
	end
	return f
end

local function buildRewardIcon(parent, reward, pos, zIndex)
	local accent = iconColorForReward(reward)
	local badge = Instance.new("Frame")
	badge.Name = "Icon_" .. tostring(reward.Id or reward.Type)
	badge.Size = UDim2.fromOffset(36, 36)
	badge.Position = pos
	badge.AnchorPoint = Vector2.new(0.5, 0)
	badge.BackgroundColor3 = Color3.fromRGB(28, 28, 28)
	badge.BorderSizePixel = 0
	badge.ZIndex = zIndex or 23
	badge.Parent = parent
	addPixelCorner(badge, 9)
	addLightStroke(badge, 0.65, 1)

	local t = reward.Type
	local id = tostring(reward.Id or "")
	if t == "Coins" then
		local outer = makeIconShape(badge, UDim2.fromOffset(22, 22), UDim2.fromScale(0.5, 0.5), 0, accent, 11)
		local inner = makeIconShape(outer, UDim2.fromOffset(14, 14), UDim2.fromScale(0.5, 0.5), 0, Color3.fromRGB(215, 150, 25), 7)
		inner.ZIndex = 25
		local lbl = newLabel(badge, "CoinC", "C", 11, Color3.fromRGB(255, 248, 210), UDim2.fromScale(0.5, 0.5), UDim2.fromOffset(14, 14), Vector2.new(0.5, 0.5))
		lbl.Font = RBX_FONT_BOLD
		lbl.ZIndex = 26
	elseif t == "Title" then
		makeIconShape(badge, UDim2.fromOffset(24, 12), UDim2.fromScale(0.5, 0.6), 0, accent, 4)
		makeIconShape(badge, UDim2.fromOffset(6, 7), UDim2.fromScale(0.32, 0.34), -14, COLOR_GOLD, 1)
		makeIconShape(badge, UDim2.fromOffset(6, 9), UDim2.fromScale(0.5, 0.30), 0, COLOR_GOLD, 1)
		makeIconShape(badge, UDim2.fromOffset(6, 7), UDim2.fromScale(0.68, 0.34), 14, COLOR_GOLD, 1)
	elseif t == "ShoveTrail" then
		makeIconShape(badge, UDim2.fromOffset(20, 4), UDim2.fromScale(0.46, 0.33), -10, accent, 2)
		makeIconShape(badge, UDim2.fromOffset(24, 4), UDim2.fromScale(0.52, 0.52), -10, Color3.fromRGB(210, 250, 255), 2)
		makeIconShape(badge, UDim2.fromOffset(16, 4), UDim2.fromScale(0.48, 0.70), -10, accent, 2, 0.25)
	elseif t == "DashTrail" then
		makeIconShape(badge, UDim2.fromOffset(20, 5), UDim2.fromScale(0.44, 0.36), 28, accent, 2)
		makeIconShape(badge, UDim2.fromOffset(18, 5), UDim2.fromScale(0.54, 0.58), -28, Color3.fromRGB(255, 255, 220), 2)
		makeIconShape(badge, UDim2.fromOffset(6, 6), UDim2.fromScale(0.76, 0.32), 0, COLOR_WHITE, 3)
	elseif t == "AbilitySkin" then
		makeIconShape(badge, UDim2.fromOffset(20, 20), UDim2.fromScale(0.5, 0.5), 45, accent, 4)
		makeIconShape(badge, UDim2.fromOffset(10, 10), UDim2.fromScale(0.5, 0.5), 45, COLOR_WHITE, 2)
	elseif t == "ShoveSkin" then
		makeIconShape(badge, UDim2.fromOffset(18, 15), UDim2.fromScale(0.48, 0.44), 0, accent, 6)
		makeIconShape(badge, UDim2.fromOffset(18, 3), UDim2.fromScale(0.48, 0.44), 0, COLOR_WHITE, 1)
		makeIconShape(badge, UDim2.fromOffset(11, 7), UDim2.fromScale(0.48, 0.72), 0, Color3.fromRGB(235, 235, 240), 2)
		makeIconShape(badge, UDim2.fromOffset(8, 8), UDim2.fromScale(0.74, 0.48), 0, accent, 4)
	elseif t == "RingOutEffect" then
		if id == "ko_confetti_pop" then
			makeIconShape(badge, UDim2.fromOffset(6, 6), UDim2.fromScale(0.32, 0.32), 20, Color3.fromRGB(255, 215, 70), 1)
			makeIconShape(badge, UDim2.fromOffset(6, 6), UDim2.fromScale(0.68, 0.30), -18, Color3.fromRGB(90, 220, 255), 1)
			makeIconShape(badge, UDim2.fromOffset(7, 7), UDim2.fromScale(0.50, 0.54), 45, Color3.fromRGB(255, 105, 185), 1)
			makeIconShape(badge, UDim2.fromOffset(5, 5), UDim2.fromScale(0.30, 0.70), 10, Color3.fromRGB(115, 240, 150), 1)
			makeIconShape(badge, UDim2.fromOffset(5, 5), UDim2.fromScale(0.70, 0.68), -30, Color3.fromRGB(255, 165, 70), 1)
		elseif id == "ko_lightning_strike" then
			makeIconShape(badge, UDim2.fromOffset(14, 5), UDim2.fromScale(0.54, 0.28), -35, accent, 1)
			makeIconShape(badge, UDim2.fromOffset(14, 5), UDim2.fromScale(0.50, 0.48), 10, COLOR_WHITE, 1)
			makeIconShape(badge, UDim2.fromOffset(15, 5), UDim2.fromScale(0.46, 0.70), -50, accent, 1)
		else
			local hole = makeIconShape(badge, UDim2.fromOffset(22, 22), UDim2.fromScale(0.5, 0.5), 0, accent, 11)
			makeIconShape(hole, UDim2.fromOffset(12, 12), UDim2.fromScale(0.5, 0.5), 0, Color3.fromRGB(12, 8, 22), 6).ZIndex = 25
		end
	elseif t == "Aura" then
		local ring = makeIconShape(badge, UDim2.fromOffset(24, 24), UDim2.fromScale(0.5, 0.5), 0, accent, 12, 0.15)
		makeIconShape(ring, UDim2.fromOffset(14, 14), UDim2.fromScale(0.5, 0.5), 0, Color3.fromRGB(28, 28, 28), 7).ZIndex = 25
		makeIconShape(badge, UDim2.fromOffset(5, 5), UDim2.fromScale(0.24, 0.24), 0, COLOR_WHITE, 3)
		makeIconShape(badge, UDim2.fromOffset(4, 4), UDim2.fromScale(0.76, 0.72), 0, Color3.fromRGB(220, 190, 255), 2)
	elseif t == "VictoryEmote" then
		makeIconShape(badge, UDim2.fromOffset(10, 10), UDim2.fromScale(0.44, 0.30), 0, accent, 5)
		makeIconShape(badge, UDim2.fromOffset(12, 12), UDim2.fromScale(0.44, 0.62), 0, accent, 4)
		makeIconShape(badge, UDim2.fromOffset(4, 12), UDim2.fromScale(0.70, 0.42), 28, COLOR_WHITE, 2)
	elseif t == "VictoryPose" then
		makeIconShape(badge, UDim2.fromOffset(9, 9), UDim2.fromScale(0.42, 0.34), 0, accent, 5)
		makeIconShape(badge, UDim2.fromOffset(4, 14), UDim2.fromScale(0.52, 0.58), -22, Color3.fromRGB(160, 165, 180), 2)
		makeIconShape(badge, UDim2.fromOffset(5, 5), UDim2.fromScale(0.72, 0.72), 0, COLOR_WHITE, 3)
		makeIconShape(badge, UDim2.fromOffset(4, 4), UDim2.fromScale(0.28, 0.74), 0, COLOR_WHITE, 2)
	end

	return badge
end

-- Rewards tab content: single horizontal track (Premium row on top, Free row below)
local passRewardsPage = Instance.new("Frame")
passRewardsPage.Name = "RewardsPage"
passRewardsPage.Position = UDim2.new(0, 12, 0, 56)
passRewardsPage.Size = UDim2.new(1, -24, 1, -66)
passRewardsPage.BackgroundTransparency = 1
passRewardsPage.ZIndex = 21
passRewardsPage.Parent = passPanel

local passXpBar = Instance.new("Frame")
passXpBar.Name = "PassXpBar"
passXpBar.Position = UDim2.new(0, 0, 0, 0)
passXpBar.Size = UDim2.new(1, 0, 0, 8)
passXpBar.BackgroundColor3 = Color3.fromRGB(50, 50, 50)
passXpBar.BorderSizePixel = 0
passXpBar.ZIndex = 21
passXpBar.Parent = passRewardsPage
addPixelCorner(passXpBar, 4)
local passXpFill = Instance.new("Frame")
passXpFill.Name = "Fill"
passXpFill.Size = UDim2.new(0, 0, 1, 0)
passXpFill.BackgroundColor3 = COLOR_GOLD
passXpFill.BorderSizePixel = 0
passXpFill.ZIndex = 22
passXpFill.Parent = passXpBar
addPixelCorner(passXpFill, 4)

-- Pinned left rail labeling the Premium (top) and Free (bottom) rows
local railWidth = 74
local leftRail = Instance.new("Frame")
leftRail.Name = "TrackRail"
leftRail.Position = UDim2.new(0, 0, 0, 44)
leftRail.Size = UDim2.new(0, railWidth, 1, -54)
leftRail.BackgroundTransparency = 1
leftRail.ZIndex = 22
leftRail.Parent = passRewardsPage

local premRailTag = Instance.new("Frame")
premRailTag.Name = "PremiumRail"
premRailTag.Position = UDim2.new(0, 0, 0, 0)
premRailTag.Size = UDim2.new(1, 0, 0.48, -4)
premRailTag.BackgroundColor3 = Color3.fromRGB(92, 64, 22)
premRailTag.BorderSizePixel = 0
premRailTag.ZIndex = 22
premRailTag.Parent = leftRail
addPixelCorner(premRailTag, 8)
addLightStroke(premRailTag, 0.5, 1, PASS_THEME.accent)
local premRailLbl = newLabel(premRailTag, "Label", "Premium", 12, COLOR_GOLD, UDim2.fromScale(0.5, 0.5), UDim2.fromScale(1, 1), Vector2.new(0.5, 0.5))
premRailLbl.Font = RBX_FONT_BOLD
premRailLbl.ZIndex = 23

local freeRailTag = Instance.new("Frame")
freeRailTag.Name = "FreeRail"
freeRailTag.Position = UDim2.new(0, 0, 0.52, 0)
freeRailTag.Size = UDim2.new(1, 0, 0.48, -4)
freeRailTag.BackgroundColor3 = Color3.fromRGB(24, 78, 48)
freeRailTag.BorderSizePixel = 0
freeRailTag.ZIndex = 22
freeRailTag.Parent = leftRail
addPixelCorner(freeRailTag, 8)
addLightStroke(freeRailTag, 0.5, 1, Color3.fromRGB(110, 232, 155))
local freeRailLbl = newLabel(freeRailTag, "Label", "Free", 12, Color3.fromRGB(150, 250, 185), UDim2.fromScale(0.5, 0.5), UDim2.fromScale(1, 1), Vector2.new(0.5, 0.5))
freeRailLbl.Font = RBX_FONT_BOLD
freeRailLbl.ZIndex = 23

local COL_W = 196
local COL_GAP = 8
local passScroll = Instance.new("ScrollingFrame")
passScroll.Name = "PassTiers"
passScroll.Position = UDim2.new(0, railWidth + 8, 0, 12)
passScroll.Size = UDim2.new(1, -(railWidth + 8), 1, -12)
passScroll.BackgroundTransparency = 1
passScroll.BorderSizePixel = 0
passScroll.ScrollingDirection = Enum.ScrollingDirection.X
passScroll.ScrollBarThickness = 6
passScroll.ScrollBarImageColor3 = Color3.fromRGB(160, 160, 160)
passScroll.CanvasSize = UDim2.new(0, #BP.Tiers * (COL_W + COL_GAP) - COL_GAP, 0, 0)
passScroll.ZIndex = 21
passScroll.Parent = passRewardsPage

local function buildRewardCard(parent, name, track, list, yScale, heightOffset)
	local card = Instance.new("Frame")
	card.Name = name
	card.Position = UDim2.new(0, 0, yScale, 0)
	card.Size = UDim2.new(1, 0, 0.48, heightOffset)
	card.BorderSizePixel = 0
	card.ZIndex = 22
	card.Parent = parent
	addPixelCorner(card, 10)

	local hasRewards = list and #list > 0
	if not hasRewards then
		card.BackgroundColor3 = Color3.fromRGB(46, 46, 52)
		card.BackgroundTransparency = 0.5
		addLightStroke(card, 0.85, 1, if track == "Premium" then Color3.fromRGB(190, 150, 80) else Color3.fromRGB(120, 170, 140))
		local emptyLbl = newLabel(card, "Empty", "—", 16, Color3.fromRGB(120, 120, 120), UDim2.fromScale(0.5, 0.5), UDim2.fromScale(1, 1), Vector2.new(0.5, 0.5))
		emptyLbl.Font = RBX_FONT
		emptyLbl.ZIndex = 23
		local dummyBtn = Instance.new("TextButton")
		dummyBtn.Name = name .. "Button"
		dummyBtn.Visible = false
		dummyBtn.Parent = card
		return card, dummyBtn
	end

	local isPremiumCard = track == "Premium"
	card.BackgroundColor3 = if isPremiumCard then Color3.fromRGB(84, 62, 24) else Color3.fromRGB(28, 74, 48)
	card.BackgroundTransparency = 0.06
	addLightStroke(card, 0.45, 1, if isPremiumCard then Color3.fromRGB(255, 196, 90) else Color3.fromRGB(110, 226, 152))

	-- Side-by-side layout: icon badge(s) on the left, reward name + claim button on the right.
	-- Fits cleanly on compact 705x338 landscape phones through full desktop with zero overlap.
	local leftPad = 50
	if #list == 1 then
		local icon = buildRewardIcon(card, list[1], UDim2.new(0, 26, 0.5, 0), 23)
		icon.AnchorPoint = Vector2.new(0.5, 0.5)
	else
		local i1 = buildRewardIcon(card, list[1], UDim2.new(0, 24, 0.5, -13), 23)
		i1.AnchorPoint = Vector2.new(0.5, 0.5)
		local s1 = Instance.new("UIScale")
		s1.Scale = 0.62
		s1.Parent = i1
		local i2 = buildRewardIcon(card, list[2], UDim2.new(0, 24, 0.5, 13), 23)
		i2.AnchorPoint = Vector2.new(0.5, 0.5)
		local s2 = Instance.new("UIScale")
		s2.Scale = 0.62
		s2.Parent = i2
		leftPad = 44
	end

	local nameLbl = newLabel(card, "RewardName", rewardNames(list), 11, if track == "Premium" then Color3.fromRGB(255, 228, 160) else Color3.fromRGB(214, 255, 232), UDim2.new(0, leftPad, 0, 4), UDim2.new(1, -(leftPad + 8), 1, -34), Vector2.new(0, 0), Enum.TextXAlignment.Left)
	nameLbl.Font = RBX_FONT
	nameLbl.TextWrapped = true
	nameLbl.TextTruncate = Enum.TextTruncate.AtEnd
	nameLbl.TextYAlignment = Enum.TextYAlignment.Center
	nameLbl.ZIndex = 23

	local btn = Instance.new("TextButton")
	btn.Name = name .. "Button"
	btn.Text = ""
	btn.Font = RBX_FONT
	btn.TextSize = 12
	btn.TextColor3 = COLOR_WHITE
	btn.BackgroundColor3 = Color3.fromRGB(52, 52, 52)
	btn.BorderSizePixel = 0
	btn.AnchorPoint = Vector2.new(0, 1)
	btn.Position = UDim2.new(0, leftPad, 1, -5)
	btn.Size = UDim2.new(1, -(leftPad + 8), 0, 22)
	btn.ZIndex = 25
	btn.Parent = card
	addPixelCorner(btn, 6)

	return card, btn
end

local passRows = {}
for index, tier in BP.Tiers do
	local col = Instance.new("Frame")
	col.Name = "Tier" .. tostring(tier.Tier)
	col.Position = UDim2.new(0, (index - 1) * (COL_W + COL_GAP), 0, 0)
	col.Size = UDim2.new(0, COL_W, 1, -10)
	col.BackgroundTransparency = 1
	col.ZIndex = 22
	col.Parent = passScroll

	-- Tier number + total XP required header
	local hdr = Instance.new("Frame")
	hdr.Name = "Header"
	hdr.Position = UDim2.new(0, 0, 0, 0)
	hdr.Size = UDim2.new(1, 0, 0, 26)
	hdr.BackgroundColor3 = RBX_CARD_BG
	hdr.BackgroundTransparency = 0.08
	hdr.BorderSizePixel = 0
	hdr.ZIndex = 22
	hdr.Parent = col
	addPixelCorner(hdr, 7)
	local hdrStroke = addLightStroke(hdr, 0.8, 1, Color3.fromRGB(170, 170, 180))

	local tierLabel = newLabel(hdr, "TierLabel", "Tier " .. tostring(tier.Tier) .. "  •  " .. tostring(passThresholds[tier.Tier] or 0) .. " XP", 12, COLOR_GOLD, UDim2.fromScale(0.5, 0.5), UDim2.new(1, -8, 1, 0), Vector2.new(0.5, 0.5))
	tierLabel.Font = RBX_FONT_BOLD
	tierLabel.ZIndex = 23

	-- Body container aligned with the pinned left rail
	local body = Instance.new("Frame")
	body.Name = "Cards"
	body.Position = UDim2.new(0, 0, 0, 32)
	body.Size = UDim2.new(1, 0, 1, -32)
	body.BackgroundTransparency = 1
	body.ZIndex = 22
	body.Parent = col

	local _, premButton = buildRewardCard(body, "PremiumCard", "Premium", tier.Premium, 0, -3)
	local _, freeButton = buildRewardCard(body, "FreeCard", "Free", tier.Free, 0.52, -3)

	passRows[index] = {
		tier = tier,
		header = hdr,
		headerStroke = hdrStroke,
		tierLabel = tierLabel,
		freeButton = freeButton,
		premButton = premButton,
	}
end

-- Premium tab content
local passPremiumPage = Instance.new("Frame")
passPremiumPage.Name = "PremiumPage"
passPremiumPage.Position = UDim2.new(0, 12, 0, 58)
passPremiumPage.Size = UDim2.new(1, -24, 1, -70)
passPremiumPage.BackgroundColor3 = Color3.fromRGB(78, 58, 24)
passPremiumPage.BackgroundTransparency = 0.05
passPremiumPage.BorderSizePixel = 0
passPremiumPage.Visible = false
passPremiumPage.ZIndex = 21
passPremiumPage.Parent = passPanel
addPixelCorner(passPremiumPage, 10)
addLightStroke(passPremiumPage, 0.5, 1, PASS_THEME.accent)
local premPageWash = Instance.new("UIGradient")
premPageWash.Rotation = 90
premPageWash.Color = ColorSequence.new(Color3.fromRGB(255, 240, 214), Color3.fromRGB(255, 250, 240))
premPageWash.Parent = passPremiumPage

local premTitle = newLabel(passPremiumPage, "PremTitle", "Season 1 Premium Pass", 20, COLOR_GOLD, UDim2.new(0, 18, 0, 12), UDim2.new(1, -36, 0, 26), Vector2.new(0, 0), Enum.TextXAlignment.Left)
premTitle.Font = RBX_FONT_BOLD
premTitle.ZIndex = 22

local premPriceLabel = newLabel(passPremiumPage, "PremPrice", tostring(passInfo.premiumPrice) .. " Robux", 15, COLOR_GAIN, UDim2.new(0, 18, 0, 40), UDim2.new(1, -36, 0, 20), Vector2.new(0, 0), Enum.TextXAlignment.Left)
premPriceLabel.Font = RBX_FONT_BOLD
premPriceLabel.ZIndex = 22

local premDesc = newLabel(
	passPremiumPage,
	"PremDesc",
	"Unlocks the entire Premium track across all 10 tiers: coins, shove & dash trails, ability skins, ring-out effects, titles, Galaxy Pulse aura, Wave emote, and Mic Drop pose.",
	13,
	COLOR_SOFT,
	UDim2.new(0, 18, 0, 64),
	UDim2.new(1, -36, 1, -124),
	Vector2.new(0, 0),
	Enum.TextXAlignment.Left
)
premDesc.Font = RBX_FONT
premDesc.TextWrapped = true
premDesc.TextYAlignment = Enum.TextYAlignment.Top
premDesc.ZIndex = 22

local premBuyButton = Instance.new("TextButton")
premBuyButton.Name = "PremBuyButton"
premBuyButton.Text = "Coming soon"
premBuyButton.Font = RBX_FONT_BOLD
premBuyButton.TextSize = 14
premBuyButton.TextColor3 = COLOR_WHITE
premBuyButton.BackgroundColor3 = Color3.fromRGB(52, 52, 52)
premBuyButton.BorderSizePixel = 0
premBuyButton.AnchorPoint = Vector2.new(0, 1)
premBuyButton.Position = UDim2.new(0, 18, 1, -14)
premBuyButton.Size = UDim2.fromOffset(210, 36)
premBuyButton.ZIndex = 22
premBuyButton.Parent = passPremiumPage
addPixelCorner(premBuyButton, 8)

local premStatusLabel = newLabel(passPremiumPage, "PremStatus", "", 12, COLOR_SOFT, UDim2.new(0, 240, 1, -46), UDim2.new(1, -258, 0, 30), Vector2.new(0, 0), Enum.TextXAlignment.Left)
premStatusLabel.Font = RBX_FONT
premStatusLabel.TextWrapped = true
premStatusLabel.ZIndex = 22

local activePassTab = "Rewards"
local function setPassTab(tabName)
	activePassTab = tabName
	local isRewards = tabName == "Rewards"
	passRewardsPage.Visible = isRewards
	passPremiumPage.Visible = not isRewards
	setTabActive(passTabRewards, isRewards, PASS_THEME)
	setTabActive(passTabPremium, not isRewards, PASS_THEME)
end
setPassTab("Rewards")

passTabRewards.Activated:Connect(function()
	setPassTab("Rewards")
end)
passTabPremium.Activated:Connect(function()
	setPassTab("Premium")
end)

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
	passXpLabel.Text = string.format("XP %d / %d (%d%%)", xp, maxXp, math.floor(percent * 100))
	passXpFill.Size = UDim2.new(percent, 0, 1, 0)

	local price = math.floor(tonumber(passInfo.premiumPrice) or BP.PremiumPriceRobux or 249)
	premPriceLabel.Text = tostring(price) .. " Robux"
	if passInfo.premium then
		setTrackButton(premBuyButton, "Owned", false, Color3.fromRGB(48, 120, 74))
		premBuyButton.TextColor3 = COLOR_WHITE
		premStatusLabel.Text = "Premium unlocked! Claim reached tiers in Rewards."
	elseif passInfo.premiumActive then
		setTrackButton(premBuyButton, "Buy for " .. tostring(price) .. " Robux", true, Color3.fromRGB(214, 138, 34))
		premBuyButton.TextColor3 = Color3.fromRGB(40, 24, 4)
		premStatusLabel.Text = "Opens the Roblox purchase prompt."
	else
		setTrackButton(premBuyButton, "Coming soon", false, Color3.fromRGB(52, 52, 52))
		premStatusLabel.Text = "GamePass ID not configured yet (PremiumGamePassId = 0)."
	end

	local claimed = passInfo.claimed or {}
	for _, row in passRows do
		local tier = row.tier
		local number = tier.Tier
		local reached = xp >= (passThresholds[number] or math.huge)
		if row.header then
			if reached then
				row.header.BackgroundColor3 = Color3.fromRGB(122, 84, 28)
				row.header.BackgroundTransparency = 0.04
				if row.headerStroke then
					row.headerStroke.Color = PASS_THEME.accent
					row.headerStroke.Transparency = 0.35
				end
				row.tierLabel.TextColor3 = Color3.fromRGB(255, 236, 180)
			else
				row.header.BackgroundColor3 = Color3.fromRGB(70, 66, 62)
				row.header.BackgroundTransparency = 0.12
				if row.headerStroke then
					row.headerStroke.Color = Color3.fromRGB(170, 160, 150)
					row.headerStroke.Transparency = 0.75
				end
				row.tierLabel.TextColor3 = Color3.fromRGB(214, 206, 196)
			end
		end

		-- Free track
		if #(tier.Free or {}) == 0 then
			setTrackButton(row.freeButton, "-", false, Color3.fromRGB(48, 48, 48))
		elseif not reached then
			setTrackButton(row.freeButton, "Locked", false, Color3.fromRGB(48, 48, 48))
		elseif hasUnclaimed(number, "Free", tier.Free, claimed) then
			setTrackButton(row.freeButton, "Claim", true, Color3.fromRGB(46, 170, 100))
		else
			setTrackButton(row.freeButton, "Claimed", false, Color3.fromRGB(48, 48, 48))
		end

		-- Premium track
		if #(tier.Premium or {}) == 0 then
			setTrackButton(row.premButton, "-", false, Color3.fromRGB(48, 48, 48))
		elseif not passInfo.premiumActive and not passInfo.premium then
			setTrackButton(row.premButton, "Soon", false, Color3.fromRGB(48, 48, 48))
		elseif not passInfo.premium then
			setTrackButton(row.premButton, "Buy", true, Color3.fromRGB(0, 162, 255))
		elseif not reached then
			setTrackButton(row.premButton, "Locked", false, Color3.fromRGB(48, 48, 48))
		elseif hasUnclaimed(number, "Premium", tier.Premium, claimed) then
			setTrackButton(row.premButton, "Claim", true, Color3.fromRGB(235, 165, 45))
		else
			setTrackButton(row.premButton, "Claimed", false, Color3.fromRGB(48, 48, 48))
		end
	end

	-- Equipped title, shown under the coin pill (checks Battle Pass and Shop).
	local titleText = resolveTitleName(passInfo.equipped and passInfo.equipped.Title)
	passTitleLabel.Visible = titleText ~= nil
	passTitleLabel.Text = if titleText then "TITLE: " .. titleText else ""
end

premBuyButton.Activated:Connect(function()
	if passInfo.premiumActive and not passInfo.premium then
		passAction:FireServer("buyPremium")
	end
end)

for _, row in passRows do
	row.freeButton.Activated:Connect(function()
		if row.freeButton.Text == "Claim" then
			passAction:FireServer("claim", row.tier.Tier, "Free")
		end
	end)
	row.premButton.Activated:Connect(function()
		if row.premButton.Text == "Claim" then
			passAction:FireServer("claim", row.tier.Tier, "Premium")
		elseif row.premButton.Text == "Buy" then
			passAction:FireServer("buyPremium")
		end
	end)
end

passPanel:GetPropertyChangedSignal("Visible"):Connect(function()
	if passPanel.Visible then
		if syncingPanels then
			return
		end
		if shopPanel and shopPanel.Visible then
			syncingPanels = true
			shopPanel.Visible = false
			syncingPanels = false
		end
		refreshPassUi()
	end
end)

passButton.Activated:Connect(function()
	if not setPanelVisible then
		return
	end
	setPanelVisible(if passPanel.Visible then nil else "Pass")
end)
passClose.Activated:Connect(function()
	if setPanelVisible then
		setPanelVisible(nil)
	else
		passPanel.Visible = false
	end
end)

-- ============================================================================
-- Cosmetics panel (tabs: Shop | Equip)
-- ============================================================================

local shopAction = remotes:WaitForChild("ShopAction")
local shopStateEvent = remotes:WaitForChild("ShopState")
local SHOP_ITEMS = (Config.Shop and Config.Shop.Items) or {}

local shopInfo = { coins = 0, owned = {}, passClaimed = {}, equipped = {} }

shopButton = Instance.new("TextButton")
shopButton.Name = "ShopButton"
shopButton.Text = "SHOP"
shopButton.Font = FONT
shopButton.TextSize = 20
shopButton.TextColor3 = COLOR_WHITE
shopButton.BackgroundColor3 = Color3.fromRGB(16, 132, 138)
shopButton.BorderSizePixel = 0
shopButton.AnchorPoint = Vector2.new(0, 0)
shopButton.Position = UDim2.new(0, 12, 0, 54)
shopButton.Size = UDim2.fromOffset(90, 36)
shopButton.Parent = screenGui
addCorner(shopButton, 0.5)
layoutHud()

shopPanel = makeRbxPanel("ShopPanel", SHOP_THEME)
local shopTabShop = makeRbxTab(shopPanel, "TabShop", "Shop", 12, 84, SHOP_THEME)
local shopTabEquip = makeRbxTab(shopPanel, "TabEquip", "Equip", 102, 84, SHOP_THEME)
local shopClose = makeRbxClose(shopPanel, "ShopClose", SHOP_THEME)

local shopCoinsLabel = newLabel(shopPanel, "ShopCoins", "Coins: 0", 14, COLOR_GAIN, UDim2.new(0, 198, 0, 14), UDim2.new(1, -248, 0, 22), Vector2.new(0, 0), Enum.TextXAlignment.Right)
shopCoinsLabel.Font = RBX_FONT_BOLD
shopCoinsLabel.ZIndex = 22

local shopDivider = Instance.new("Frame")
shopDivider.Position = UDim2.new(0, 12, 0, 48)
shopDivider.Size = UDim2.new(1, -24, 0, 1)
shopDivider.BackgroundColor3 = SHOP_THEME.accent
shopDivider.BackgroundTransparency = 0.55
shopDivider.BorderSizePixel = 0
shopDivider.ZIndex = 21
shopDivider.Parent = shopPanel

-- Shop tab content
local shopScroll = Instance.new("ScrollingFrame")
shopScroll.Name = "ShopItems"
shopScroll.Position = UDim2.new(0, 12, 0, 58)
shopScroll.Size = UDim2.new(1, -24, 1, -68)
shopScroll.BackgroundTransparency = 1
shopScroll.BorderSizePixel = 0
shopScroll.ScrollBarThickness = 6
shopScroll.ScrollBarImageColor3 = Color3.fromRGB(160, 160, 160)
shopScroll.CanvasSize = UDim2.new(0, 0, 0, #SHOP_ITEMS * 64)
shopScroll.ZIndex = 21
shopScroll.Parent = shopPanel

-- Equip tab content (rebuilt dynamically from owned Shop + claimed Pass items)
local equipScroll = Instance.new("ScrollingFrame")
equipScroll.Name = "EquipItems"
equipScroll.Position = UDim2.new(0, 12, 0, 58)
equipScroll.Size = UDim2.new(1, -24, 1, -68)
equipScroll.BackgroundTransparency = 1
equipScroll.BorderSizePixel = 0
equipScroll.ScrollBarThickness = 6
equipScroll.ScrollBarImageColor3 = Color3.fromRGB(160, 160, 160)
equipScroll.Visible = false
equipScroll.ZIndex = 21
equipScroll.Parent = shopPanel

local activeShopTab = "Shop"
local function setShopTab(tabName)
	activeShopTab = tabName
	local isShop = tabName == "Shop"
	shopScroll.Visible = isShop
	equipScroll.Visible = not isShop
	setTabActive(shopTabShop, isShop, SHOP_THEME)
	setTabActive(shopTabEquip, not isShop, SHOP_THEME)
end
setShopTab("Shop")

shopTabShop.Activated:Connect(function()
	setShopTab("Shop")
end)
shopTabEquip.Activated:Connect(function()
	setShopTab("Equip")
end)

local cosmeticTypeOrder = {
	"Title",
	"ShoveTrail",
	"DashTrail",
	"AbilitySkin",
	"ShoveSkin",
	"RingOutEffect",
	"Aura",
	"VictoryEmote",
	"VictoryPose",
}

local cosmeticGroupTitles = {
	Title = "Titles",
	ShoveTrail = "Shove trails",
	DashTrail = "Dash trails",
	AbilitySkin = "Ability skins",
	ShoveSkin = "Shove skins",
	RingOutEffect = "Ring-out effects",
	Aura = "Auras",
	VictoryEmote = "Victory emotes",
	VictoryPose = "Victory poses",
}

local shopTypeLabels = {
	Title = "Title",
	ShoveTrail = "Shove trail",
	DashTrail = "Dash trail",
	AbilitySkin = "Ability skin",
	ShoveSkin = "Shove skin",
	RingOutEffect = "Ring-out effect",
	Aura = "Aura",
	VictoryEmote = "Victory emote",
	VictoryPose = "Victory pose",
}

local shopRows = {}
for index, item in SHOP_ITEMS do
	local row = Instance.new("Frame")
	row.Name = "Item_" .. tostring(item.Id)
	row.Position = UDim2.new(0, 0, 0, (index - 1) * 64)
	row.Size = UDim2.new(1, -8, 0, 58)
	row.BackgroundColor3 = Color3.fromRGB(30, 62, 64)
	row.BackgroundTransparency = 0.06
	row.BorderSizePixel = 0
	row.ZIndex = 22
	row.Parent = shopScroll
	addPixelCorner(row, 10)
	addLightStroke(row, 0.72, 1, SHOP_THEME.stroke)

	local swatch = Instance.new("Frame")
	swatch.Name = "Swatch"
	swatch.Position = UDim2.new(0, 12, 0.5, 0)
	swatch.AnchorPoint = Vector2.new(0, 0.5)
	swatch.Size = UDim2.fromOffset(22, 22)
	swatch.BackgroundColor3 = item.Color or COLOR_GOLD
	swatch.BorderSizePixel = 0
	swatch.ZIndex = 23
	swatch.Parent = row
	addCorner(swatch, 0.5)

	local typeLbl = newLabel(row, "TypeLabel", shopTypeLabels[item.Type] or tostring(item.Type), 11, COLOR_SOFT, UDim2.new(0, 44, 0, 8), UDim2.new(1, -168, 0, 16), Vector2.new(0, 0), Enum.TextXAlignment.Left)
	typeLbl.Font = RBX_FONT
	typeLbl.ZIndex = 23

	local nameLbl = newLabel(row, "NameLabel", tostring(item.Name), 16, COLOR_WHITE, UDim2.new(0, 44, 0, 26), UDim2.new(1, -168, 0, 24), Vector2.new(0, 0), Enum.TextXAlignment.Left)
	nameLbl.Font = RBX_FONT_BOLD
	nameLbl.ZIndex = 23

	local actionBtn = Instance.new("TextButton")
	actionBtn.Name = "ActionButton"
	actionBtn.Text = tostring(item.Price) .. " coins"
	actionBtn.Font = RBX_FONT
	actionBtn.TextSize = 13
	actionBtn.TextColor3 = COLOR_WHITE
	actionBtn.BackgroundColor3 = Color3.fromRGB(52, 52, 52)
	actionBtn.BorderSizePixel = 0
	actionBtn.AnchorPoint = Vector2.new(1, 0.5)
	actionBtn.Position = UDim2.new(1, -10, 0.5, 0)
	actionBtn.Size = UDim2.fromOffset(108, 32)
	actionBtn.ZIndex = 23
	actionBtn.Parent = row
	addPixelCorner(actionBtn, 8)

	shopRows[index] = {
		item = item,
		button = actionBtn,
	}
end

local function collectOwnedByType()
	local byType = {}
	local seen = {}
	local owned = shopInfo.owned or {}
	local claimed = shopInfo.passClaimed or passInfo.claimed or {}

	local function addItem(itemType, itemId, name, color, source)
		if seen[itemId] then
			return
		end
		seen[itemId] = true
		byType[itemType] = byType[itemType] or {}
		table.insert(byType[itemType], {
			Id = itemId,
			Type = itemType,
			Name = name,
			Color = color or COLOR_GOLD,
			Source = source,
		})
	end

	-- Battle Pass claimed cosmetics
	for _, tier in BP.Tiers do
		for _, track in { "Free", "Premium" } do
			for idx, reward in tier[track] or {} do
				if reward.Type ~= "Coins" and claimed[rewardKey(tier.Tier, track, idx, reward)] == true then
					addItem(reward.Type, reward.Id, reward.Name, COLOR_GOLD, "Pass")
				end
			end
		end
	end

	-- Shop bought cosmetics
	for _, item in SHOP_ITEMS do
		if owned[item.Id] == true then
			addItem(item.Type, item.Id, item.Name, item.Color, "Shop")
		end
	end

	return byType
end

local function rebuildEquipTab()
	for _, child in equipScroll:GetChildren() do
		child:Destroy()
	end

	local byType = collectOwnedByType()
	local equipped = shopInfo.equipped or passInfo.equipped or {}
	local y = 0

	for _, itemType in cosmeticTypeOrder do
		local list = byType[itemType]
		if list and #list > 0 then
			-- Group header + Unequip button
			local header = Instance.new("Frame")
			header.Name = "Group_" .. itemType
			header.Position = UDim2.new(0, 0, 0, y)
			header.Size = UDim2.new(1, -8, 0, 28)
			header.BackgroundTransparency = 1
			header.ZIndex = 22
			header.Parent = equipScroll

			local titleLbl = newLabel(header, "GroupTitle", cosmeticGroupTitles[itemType] or itemType, 13, COLOR_SOFT, UDim2.new(0, 4, 0, 4), UDim2.new(1, -110, 0, 20), Vector2.new(0, 0), Enum.TextXAlignment.Left)
			titleLbl.Font = RBX_FONT_BOLD
			titleLbl.ZIndex = 23

			local hasEq = equipped[itemType] ~= nil
			local unequipBtn = Instance.new("TextButton")
			unequipBtn.Name = "Unequip_" .. itemType
			unequipBtn.Text = "Unequip"
			unequipBtn.Font = RBX_FONT
			unequipBtn.TextSize = 12
			unequipBtn.AnchorPoint = Vector2.new(1, 0.5)
			unequipBtn.Position = UDim2.new(1, 0, 0.5, 0)
			unequipBtn.Size = UDim2.fromOffset(82, 24)
			unequipBtn.BorderSizePixel = 0
			unequipBtn.ZIndex = 23
			unequipBtn.Parent = header
			addPixelCorner(unequipBtn, 6)
			setTrackButton(unequipBtn, "Unequip", hasEq, if hasEq then Color3.fromRGB(165, 65, 70) else Color3.fromRGB(45, 45, 45))
			if hasEq then
				unequipBtn.Activated:Connect(function()
					shopAction:FireServer("unequip", itemType)
				end)
			end
			y += 32

			for _, item in list do
				local isEq = equipped[itemType] == item.Id
				local row = Instance.new("Frame")
				row.Name = "Owned_" .. item.Id
				row.Position = UDim2.new(0, 0, 0, y)
				row.Size = UDim2.new(1, -8, 0, 46)
				row.BackgroundColor3 = if isEq then Color3.fromRGB(24, 86, 86) else Color3.fromRGB(30, 62, 64)
				row.BackgroundTransparency = 0.06
				row.BorderSizePixel = 0
				row.ZIndex = 22
				row.Parent = equipScroll
				addPixelCorner(row, 8)
				addLightStroke(row, if isEq then 0.2 else 0.72, 1, SHOP_THEME.stroke)

				local swatch = Instance.new("Frame")
				swatch.Position = UDim2.new(0, 10, 0.5, 0)
				swatch.AnchorPoint = Vector2.new(0, 0.5)
				swatch.Size = UDim2.fromOffset(18, 18)
				swatch.BackgroundColor3 = item.Color
				swatch.BorderSizePixel = 0
				swatch.ZIndex = 23
				swatch.Parent = row
				addCorner(swatch, 0.5)

				local nameLbl = newLabel(row, "NameLabel", tostring(item.Name) .. "  (" .. item.Source .. ")", 14, COLOR_WHITE, UDim2.new(0, 38, 0.5, 0), UDim2.new(1, -150, 0, 22), Vector2.new(0, 0.5), Enum.TextXAlignment.Left)
				nameLbl.Font = RBX_FONT
				nameLbl.ZIndex = 23

				local eqBtn = Instance.new("TextButton")
				eqBtn.Name = "EquipBtn"
				eqBtn.Font = RBX_FONT
				eqBtn.TextSize = 12
				eqBtn.AnchorPoint = Vector2.new(1, 0.5)
				eqBtn.Position = UDim2.new(1, -10, 0.5, 0)
				eqBtn.Size = UDim2.fromOffset(92, 28)
				eqBtn.BorderSizePixel = 0
				eqBtn.ZIndex = 23
				eqBtn.Parent = row
				addPixelCorner(eqBtn, 6)
				if isEq then
					setTrackButton(eqBtn, "Equipped", false, Color3.fromRGB(48, 120, 74))
					eqBtn.TextColor3 = COLOR_WHITE
				else
					setTrackButton(eqBtn, "Equip", true, SHOP_THEME.accentDeep)
					eqBtn.Activated:Connect(function()
						shopAction:FireServer("equip", item.Id)
					end)
				end

				y += 52
			end
			y += 8
		end
	end

	if y == 0 then
		local emptyLbl = newLabel(equipScroll, "EmptyLabel", "No cosmetics owned yet. Claim Battle Pass rewards or buy items in the Shop tab!", 14, COLOR_SOFT, UDim2.new(0, 12, 0, 24), UDim2.new(1, -24, 0, 48), Vector2.new(0, 0), Enum.TextXAlignment.Center)
		emptyLbl.Font = RBX_FONT
		emptyLbl.TextWrapped = true
		emptyLbl.ZIndex = 22
		y = 80
	end

	equipScroll.CanvasSize = UDim2.new(0, 0, 0, y)
end

refreshShopUi = function()
	local coins = math.floor(tonumber(shopInfo.coins) or 0)
	shopCoinsLabel.Text = string.format("Coins: %d", coins)
	local owned = shopInfo.owned or {}
	local equipped = shopInfo.equipped or {}

	for _, row in shopRows do
		local item = row.item
		local isOwned = owned[item.Id] == true
		local isEquipped = equipped[item.Type] == item.Id
		if isEquipped then
			setTrackButton(row.button, "Equipped", false, Color3.fromRGB(48, 120, 74))
			row.button.TextColor3 = COLOR_WHITE
		elseif isOwned then
			setTrackButton(row.button, "Equip", true, SHOP_THEME.accentDeep)
		elseif coins >= (item.Price or 0) then
			setTrackButton(row.button, tostring(item.Price) .. " coins", true, Color3.fromRGB(196, 124, 24))
		else
			setTrackButton(row.button, tostring(item.Price) .. " coins", false, Color3.fromRGB(48, 48, 48))
		end
	end

	rebuildEquipTab()
end

for _, row in shopRows do
	row.button.Activated:Connect(function()
		local txt = row.button.Text
		if txt == "Equip" then
			shopAction:FireServer("equip", row.item.Id)
		elseif row.button.BackgroundColor3 ~= Color3.fromRGB(48, 48, 48) and string.find(txt, "coins", 1, true) then
			shopAction:FireServer("buy", row.item.Id)
		end
	end)
end

shopPanel:GetPropertyChangedSignal("Visible"):Connect(function()
	if shopPanel.Visible then
		if syncingPanels then
			return
		end
		if passPanel.Visible then
			syncingPanels = true
			passPanel.Visible = false
			syncingPanels = false
		end
		refreshShopUi()
	end
end)

-- Only one modal panel can ever be visible. Opening one closes and redraws the other.
setPanelVisible = function(target)
	if syncingPanels then
		return
	end
	syncingPanels = true
	local showPass = target == "Pass"
	local showShop = target == "Shop"
	if showPass then
		if shopPanel then
			shopPanel.Visible = false
		end
		passPanel.Visible = true
		refreshPassUi()
	elseif showShop then
		passPanel.Visible = false
		shopPanel.Visible = true
		refreshShopUi()
	else
		passPanel.Visible = false
		shopPanel.Visible = false
	end
	syncingPanels = false
	if showShop then
		shopAction:FireServer("refresh")
	end
end

shopButton.Activated:Connect(function()
	setPanelVisible(if shopPanel.Visible then nil else "Shop")
end)
shopClose.Activated:Connect(function()
	setPanelVisible(nil)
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
	passInfo.premiumPrice = tonumber(state.premiumPrice) or BP.PremiumPriceRobux or 249
	shopInfo.passClaimed = passInfo.claimed
	shopInfo.equipped = passInfo.equipped
	refreshPassUi()
	refreshShopUi()
end)

shopStateEvent.OnClientEvent:Connect(function(state)
	if type(state) ~= "table" then
		return
	end
	shopInfo.coins = tonumber(state.coins) or 0
	shopInfo.owned = state.owned or {}
	if type(state.passClaimed) == "table" then
		shopInfo.passClaimed = state.passClaimed
	end
	shopInfo.equipped = state.equipped or {}
	passInfo.equipped = shopInfo.equipped
	refreshPassUi()
	refreshShopUi()
end)

refreshPassUi()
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
