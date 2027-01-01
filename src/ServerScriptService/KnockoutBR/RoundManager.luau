--[[
	SHOVE OFF! - RoundManager (ModuleScript)
	Location: ServerScriptService.KnockoutBR.RoundManager

	The boss of the game. It runs the round loop and owns every fighter.

	States:
	  Waiting      -> no real players online. The arena is empty and ready.
	  Intermission -> 3 second countdown. Arena is reset, 12 fighters are placed.
	  Active       -> round is on. Rings crumble. Last fighter standing wins.
	  Podium       -> 3 second winner celebration, then back to Intermission.

	Round flow:
	  Waiting -> Intermission (3s) -> Active -> Podium (3s) -> reset -> Intermission ...

	Fighters are plain tables (players and bots use the same kind of table):
	  id, userId (nil for bots), name, isBot, character, humanoid, root,
	  alive, eliminations, walkSpeed, cooldown, lastHitBy, lastHitTime
]]

local Debris = game:GetService("Debris")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Config = require(ReplicatedStorage:WaitForChild("KnockoutBR"):WaitForChild("Shared"):WaitForChild("Config"))
local Arena = require(script.Parent:WaitForChild("Arena"))
local Abilities = require(script.Parent:WaitForChild("Abilities"))
local BattlePass = require(script.Parent:WaitForChild("BattlePass"))
local BotService = require(script.Parent:WaitForChild("BotService"))
local Economy = require(script.Parent:WaitForChild("Economy"))
local OrbService = require(script.Parent:WaitForChild("OrbService"))
local RobuxService = require(script.Parent:WaitForChild("RobuxService"))
local ShopService = require(script.Parent:WaitForChild("ShopService"))
local ShoveService = require(script.Parent:WaitForChild("ShoveService"))

local RoundManager = {}

local Remotes = nil

-- Round state
local phase = "Waiting"
local roundNumber = 0
local roundToken = 0 -- bumped at the start of every round; old delayed tasks check it
local intermissionEndsAt = 0
local roundDeadline = 0
local podiumEndsAt = 0
local suddenDeath = false
local winner = nil -- fighter record of the current winner (nil = draw)

-- Fighters of the current round
local fighters = {} -- list of every fighter (players + bots)
local fighterByPlayer = {} -- [Player] = fighter

-- Forward declarations (these functions call each other)
local broadcastState
local eliminate
local finishRound
local performShove
local performAbility
local onOrbPickup

-- ============================================================================
-- Small helpers
-- ============================================================================

local function countAlive()
	local count = 0
	for _, fighter in fighters do
		if fighter.alive then
			count += 1
		end
	end
	return count
end

local function sendFx(message)
	if Remotes then
		Remotes.GameFx:FireAllClients(message)
	end
end

-- Tell every real player what is going on (the HUD listens to this).
broadcastState = function()
	local now = os.clock()
	local alive = countAlive()

	local timeLeft = 0
	if phase == "Intermission" then
		timeLeft = math.max(0, intermissionEndsAt - now)
	elseif phase == "Active" then
		timeLeft = math.max(0, roundDeadline - now)
	elseif phase == "Podium" then
		timeLeft = math.max(0, podiumEndsAt - now)
	end

	for _, player in Players:GetPlayers() do
		local fighter = fighterByPlayer[player]
		local rewards = Economy.buildState(player)
		Remotes.RoundState:FireClient(player, {
			state = phase,
			coinsTotal = rewards.coinsTotal,
			coinsRound = rewards.coinsRound,
			quests = rewards.quests,
			round = roundNumber,
			alive = alive,
			total = #fighters,
			timeLeft = timeLeft,
			youAreFighter = fighter ~= nil,
			youAlive = fighter ~= nil and fighter.alive,
			ability = fighter and fighter.ability or nil,
			shoveCooldownLeft = if fighter then ShoveService.getCooldownLeft(fighter) else 0,
			abilityCooldownLeft = if fighter then Abilities.getCooldownLeft(fighter) else 0,
			winnerName = winner and winner.name or nil,
			winnerUserId = winner and winner.userId or nil,
			suddenDeath = suddenDeath,
		})
	end
end

local function unfreezeFighter(fighter)
	local humanoid, root = fighter.humanoid, fighter.root
	if root and root.Parent then
		root.Anchored = false
	end
	if humanoid and humanoid.Parent then
		humanoid.PlatformStand = false
		humanoid.WalkSpeed = fighter.walkSpeed
		humanoid.JumpPower = 50
		humanoid.JumpHeight = 7.2
	end
end

-- ============================================================================
-- Spawning
-- ============================================================================

-- Put a knocked-out player into the spectator spot: a frozen character high
-- above the arena. The HUD camera follows the fight, so they can watch until
-- the next round. It uses the character the player already has; it never loads
-- a new one. A player who joined while a round was running has no character:
-- the HUD spectator camera follows the fight by itself, and the next round
-- spawns them on a start pad like every other fighter.
local function putInSpectator(player, fighter)
	if fighter then
		fighter.spectating = true
	end
	if not player or not player.Parent then
		return
	end

	local character = player.Character
	if not character then
		return
	end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	local root = character:FindFirstChild("HumanoidRootPart")
	if not humanoid or not root then
		return
	end

	humanoid:SetStateEnabled(Enum.HumanoidStateType.Jumping, false)
	humanoid.WalkSpeed = 0
	humanoid.JumpPower = 0
	humanoid.JumpHeight = 0
	character:PivotTo(CFrame.new(Config.Round.SpectatePosition))
	root.Anchored = true
end

-- Spawn a real player as a fighter on a start pad. Returns the fighter record.
local function spawnPlayerFighter(player, padCFrame)
	if not player.Parent then
		return nil
	end

	local ok, err = pcall(function()
		player:LoadCharacter()
	end)
	if not ok then
		warn("[SHOVE OFF!] Could not load character for " .. player.Name .. ": " .. tostring(err))
		return nil
	end

	local character = player.Character
	if not character then
		return nil
	end
	local humanoid = character:WaitForChild("Humanoid", 5)
	local root = character:WaitForChild("HumanoidRootPart", 5)
	if not humanoid or not root then
		return nil
	end

	character:PivotTo(padCFrame)
	root.Anchored = false

	-- Jumping is switched off: the right thumb is free for the big SHOVE button,
	-- and nobody can jump-spam away from knockback.
	humanoid:SetStateEnabled(Enum.HumanoidStateType.Jumping, false)
	humanoid.WalkSpeed = 0 -- frozen until the round goes active
	humanoid.JumpPower = 0
	humanoid.JumpHeight = 0
	humanoid.BreakJointsOnDeath = false

	return {
		id = "P" .. tostring(player.UserId),
		userId = player.UserId,
		name = player.DisplayName,
		isBot = false,
		player = player,
		character = character,
		humanoid = humanoid,
		root = root,
		alive = true,
		eliminations = 0,
		walkSpeed = Config.Player.WalkSpeed,
		cooldown = Config.Shove.Cooldown,
		lastHitBy = nil,
		lastHitTime = 0,
		spectating = false,
	}
end

-- ============================================================================
-- Shove (shared by real players and bots)
-- ============================================================================

performShove = function(fighter)
	if phase ~= "Active" then
		return false, {}
	end

	local ok, hits = ShoveService.tryShove(fighter, fighters)
	if not ok then
		return false, {}
	end

	-- Tell the HUDs who shoved and who got hit (for sounds, screen shake, toasts).
	local hitUserIds = {}
	for _, victim in hits do
		if victim.userId then
			table.insert(hitUserIds, victim.userId)
		end
	end

	sendFx({
		kind = "Shove",
		userId = fighter.userId,
		attackerName = fighter.name,
		hitUserIds = hitUserIds,
		hitCount = #hits,
		origin = fighter.root and fighter.root.Position or Config.Arena.Center,
	})

	-- Battle Pass Shove Trail / Shove Skin visuals for real players.
	pcall(BattlePass.onShove, fighter)

	return true, hits
end

-- The HUD asks for the held Power Orb ability (the round button above SHOVE).
performAbility = function(fighter)
	if phase ~= "Active" then
		return false
	end

	local ok, abilityId, reason = Abilities.use(fighter, fighters)
	if not ok or not abilityId then
		if reason == "noTarget" and abilityId then
			-- Nobody in range: the charge is kept, tell the player.
			sendFx({
				kind = "AbilityNoTarget",
				userId = fighter.userId,
				ability = abilityId,
			})
		end
		return false
	end

	sendFx({
		kind = "Ability",
		userId = fighter.userId,
		attackerName = fighter.name,
		ability = abilityId,
		aim = fighter.abilityAim, -- the caster's own client turns to face this way
	})

	-- Battle Pass Dash Trail / Ability Skin visuals for real players.
	pcall(BattlePass.onAbility, fighter, abilityId)

	return true
end

-- A fighter (player or bot) touched a Power Orb. OrbService already gave them
-- that pedestal's ability; here we tell the HUD so it can show it right away.
-- Real players also earn coins and quest progress. Bots earn nothing.
onOrbPickup = function(fighter, abilityId, orb)
	sendFx({
		kind = "OrbPickup",
		userId = fighter.userId,
		ability = abilityId,
		ring = orb and orb.ring or nil,
	})

	if not fighter.isBot and fighter.player then
		Economy.addCoins(fighter.player, Config.Coins.OrbPickup, "orb")
		Economy.addProgress(fighter.player, "OrbPickups", 1)
	end
end

-- ============================================================================
-- Eliminations and round end
-- ============================================================================

eliminate = function(fighter, now)
	if not fighter.alive then
		return
	end
	fighter.alive = false

	-- Ring-out credit: the last fighter who hit this one within the credit window.
	local credit = nil
	if fighter.lastHitBy and (now - fighter.lastHitTime) <= Config.Round.KillCreditWindow then
		credit = fighter.lastHitBy
	end
	if credit then
		credit.eliminations += 1
		-- Ring-out coins and quest progress for the real player who got the credit.
		if not credit.isBot and credit.player then
			Economy.addCoins(credit.player, Config.Coins.Elimination, "elimination")
			Economy.addProgress(credit.player, "Eliminations", 1)
			BattlePass.addXp(credit.player, Config.BattlePass.XP.Knockout, "knockout")
		end
	end

	sendFx({
		kind = "Eliminated",
		userId = fighter.userId,
		name = fighter.name,
		byUserId = credit and credit.userId or nil,
		byName = credit and credit.name or nil,
		isBot = fighter.isBot,
	})

	-- Ring-out effect of the real player who got credit for this knock-out.
	pcall(BattlePass.onEliminated, fighter, credit)

	-- Cancel any launch that is still pushing this fighter.
	ShoveService.cancel(fighter)

	if fighter.isBot then
		-- Bots keep falling, then disappear.
		Debris:AddItem(fighter.character, 6)
	else
		-- Real players watch their fall for a moment, then go to the spectator spot.
		local player = fighter.player
		local token = roundToken
		task.delay(Config.Round.SpectateDelay, function()
			if roundToken == token and not fighter.spectating and player and player.Parent then
				putInSpectator(player, fighter)
			end
		end)
	end
end

finishRound = function()
	if phase ~= "Active" then
		return
	end
	phase = "Podium"
	podiumEndsAt = os.clock() + Config.Round.PodiumTime

	Arena.stopCrumble()
	BotService.stopAI()
	OrbService.stop()

	-- Last one standing wins. Nobody left = draw.
	winner = nil
	for _, fighter in fighters do
		if fighter.alive then
			winner = fighter
			break
		end
	end

	-- Put the winner on the podium.
	local podiumCFrame = Arena.showPodium()
	if winner then
		-- Stop any launch still running on the winner and give control back first.
		ShoveService.cancel(winner)
		local root, humanoid = winner.root, winner.humanoid
		if root and root.Parent then
			if humanoid and humanoid.Parent then
				humanoid.PlatformStand = false
				humanoid.WalkSpeed = 0
				humanoid.JumpPower = 0
				humanoid.JumpHeight = 0
			end
			root.Anchored = true
			root.CFrame = podiumCFrame
		end
	end

	-- Anyone still falling goes to the spectator spot right away.
	for _, fighter in fighters do
		if not fighter.isBot and not fighter.alive and not fighter.spectating and fighter.player and fighter.player.Parent then
			putInSpectator(fighter.player, fighter)
		end
	end

	-- Round win coins, quest progress and pass XP for a real winner.
	if winner and not winner.isBot and winner.player and winner.player.Parent then
		Economy.addCoins(winner.player, Config.Coins.RoundWin, "win")
		Economy.addProgress(winner.player, "RoundWins", 1)
		BattlePass.addXp(winner.player, Config.BattlePass.XP.RoundWin, "win")
		pcall(BattlePass.onVictory, winner)
	end

	sendFx({
		kind = "Victory",
		hasWinner = winner ~= nil,
		userId = winner and winner.userId or nil,
		isBot = winner ~= nil and winner.isBot or false,
	})

	-- Save coins at round end. Throttled inside Economy; the task keeps the
	-- round loop from waiting on DataStore.
	task.spawn(function()
		local ok, err = xpcall(Economy.saveAll, debug.traceback)
		if not ok then
			warn("[SHOVE OFF!] Economy.saveAll failed: " .. tostring(err))
		end
	end)

	broadcastState()
end

-- ============================================================================
-- Phase changes
-- ============================================================================

-- No real players in the game: keep a clean, empty arena ready for the next join.
local function enterWaiting()
	phase = "Waiting"
	roundToken += 1
	roundDeadline = 0
	podiumEndsAt = 0
	suddenDeath = false
	winner = nil

	BotService.clear()
	OrbService.clear()
	table.clear(fighters)
	table.clear(fighterByPlayer)
	ShoveService.reset()
	Abilities.reset()
	Arena.reset()
	Arena.hidePodium()
	pcall(BattlePass.setGroundPose, false)

	broadcastState()
end

-- Reset the arena, place every real player, fill the rest with bots, freeze them.
local function enterIntermission()
	roundNumber += 1
	roundToken += 1
	phase = "Intermission"
	intermissionEndsAt = os.clock() + Config.Round.IntermissionTime
	roundDeadline = 0
	podiumEndsAt = 0
	suddenDeath = false
	winner = nil

	BotService.clear()
	table.clear(fighters)
	table.clear(fighterByPlayer)
	ShoveService.reset()
	Abilities.reset()
	Economy.resetRound() -- "coins this round" starts from zero; quests carry over
	Arena.reset()
	OrbService.reset() -- fresh Power Orbs on the new tiles
	Arena.hidePodium()

	local realPlayers = Players:GetPlayers()
	local totalSlots = math.max(#realPlayers, Config.Round.Fighters)
	local pads = Arena.getSpawnPads(totalSlots)

	-- Shuffle the pads so players and bots do not always start in the same spot.
	for i = #pads, 2, -1 do
		local j = math.random(i)
		pads[i], pads[j] = pads[j], pads[i]
	end

	local padIndex = 0
	local function nextPad()
		padIndex = (padIndex % totalSlots) + 1
		return pads[padIndex]
	end

	-- Real players first.
	local realCount = 0
	for _, player in realPlayers do
		local fighter = spawnPlayerFighter(player, nextPad())
		if fighter then
			table.insert(fighters, fighter)
			fighterByPlayer[player] = fighter
			realCount += 1
		end
	end

	-- Fill every empty slot with a bot.
	-- Next round, realCount is counted again, so each new real player takes a bot's slot.
	for _ = realCount + 1, totalSlots do
		local bot = BotService.spawnBot(nextPad())
		if bot then
			table.insert(fighters, bot)
		end
	end

	-- Between rounds, real players on the pads play their equipped idle stance.
	pcall(BattlePass.setGroundPose, true)

	broadcastState()
end

-- The countdown is over: let them fight.
local function enterActive()
	phase = "Active"
	suddenDeath = false
	roundDeadline = os.clock() + Config.Round.MaxDuration

	for _, fighter in fighters do
		fighter.lastHitBy = nil
		fighter.lastHitTime = 0
		if fighter.alive then
			unfreezeFighter(fighter)
		end
	end

	-- The round is live: clear the idle stance so everyone can move freely.
	pcall(BattlePass.setGroundPose, false)

	Arena.startCrumble()
	OrbService.start(fighters, onOrbPickup)
	BotService.startAI(fighters, performShove, Arena.getSafeRadius, performAbility, OrbService.getSeekPoint)
	broadcastState()
end

-- ============================================================================
-- Public functions
-- ============================================================================

-- Call once from Main. "remotes" holds the RemoteEvents (RequestShove, RoundState, GameFx).
function RoundManager.init(remotes)
	Remotes = remotes

	-- Battle Pass: claim remote, XP hook for quests, round events.
	BattlePass.init(Remotes)
	ShopService.init(Remotes)

	-- Hook the ability module up to the round state and to the HUD messages.
	Abilities.configure({
		isActive = function()
			return phase == "Active"
		end,
		onHit = function(attacker, victim, abilityId)
			sendFx({
				kind = "AbilityHit",
				ability = abilityId,
				victimUserId = victim.userId,
				byUserId = attacker.userId,
				attackerName = attacker.name,
			})
		end,
		onImpact = function(fighter, abilityId)
			sendFx({
				kind = "AbilityImpact",
				ability = abilityId,
				userId = fighter.userId,
			})
		end,
	})

	-- Crumble events -> HUD sounds and shake.
	Arena.onWarning = function(ringIndex, warningTime)
		if phase == "Active" then
			sendFx({
				kind = "RingWarning",
				ring = ringIndex,
				duration = warningTime,
				ticks = Config.Crumble.WarningTicks,
			})
		end
	end
	Arena.onDrop = function(ringIndex)
		OrbService.onRingDrop(ringIndex) -- pedestals on that ring fall too
		-- During sudden death every ring drops at once; the HUD already got one
		-- "RingDrop" message, so do not send a thud for each ring.
		if phase == "Active" and not suddenDeath then
			sendFx({ kind = "RingDrop", ring = ringIndex })
		end
	end

	-- A player tapped the SHOVE button. The server decides if it counts.
	Remotes.RequestShove.OnServerEvent:Connect(function(player)
		if phase ~= "Active" then
			return
		end
		local fighter = fighterByPlayer[player]
		if not fighter or not fighter.alive then
			return
		end
		performShove(fighter)
	end)

	-- A player tapped the Power Orb ability button. The server decides if it counts.
	Remotes.RequestAbility.OnServerEvent:Connect(function(player)
		if phase ~= "Active" then
			return
		end
		local fighter = fighterByPlayer[player]
		if not fighter or not fighter.alive then
			return
		end
		performAbility(fighter)
	end)
end

-- Run a phase-change function safely. If something unexpected errors, log it and
-- keep the round loop alive instead of freezing the whole game.
local function safeCall(fn, label)
	local ok, err = xpcall(fn, debug.traceback)
	if not ok then
		warn("[SHOVE OFF!] " .. label .. " failed: " .. tostring(err))
	end
	return ok
end

-- Call once from Main, after RoundManager.init.
function RoundManager.start()
	-- Coins (DataStore save/load) and per-player quests. Economy listens to
	-- PlayerAdded / PlayerRemoving itself.
	Economy.init(Remotes)
	BattlePass.start()
	ShopService.start()
	RobuxService.start()

	-- A player who joins while a round is already being set up or played is too
	-- late for that round, so they only watch it. They have no character for
	-- now: the HUD shows the spectator camera on its own. The next round is
	-- built with every online player, so they spawn on a start pad like the
	-- rest, with their coins and quests from Economy. Nothing to set up here.
	-- (During "Waiting" the round loop below starts a round for them right away.)
	Players.PlayerAdded:Connect(function(player)
		if phase == "Waiting" then
			return
		end
		putInSpectator(player, nil)
	end)

	Players.PlayerRemoving:Connect(function(player)
		local fighter = fighterByPlayer[player]
		if fighter then
			fighter.player = nil
			fighterByPlayer[player] = nil
			if fighter.alive then
				-- The last hitter still gets credit if they hit within the credit window.
				eliminate(fighter, os.clock())
			end
		end
	end)

	-- Round monitor: ring-outs and the "one fighter left" check.
	RunService.Heartbeat:Connect(function()
		if phase ~= "Active" then
			return
		end
		local now = os.clock()

		-- Nobody real is left: stop the round and wait for the next player.
		if #Players:GetPlayers() == 0 then
			safeCall(enterWaiting, "enterWaiting")
			return
		end

		-- Safety net: when the round clock runs out, drop everything that is left.
		if not suddenDeath and now >= roundDeadline then
			suddenDeath = true
			Arena.dropAll()
			sendFx({ kind = "RingDrop", ring = 0 })
		end

		-- Ring-out detection: fell below the arena, or died for any reason.
		for _, fighter in fighters do
			if fighter.alive then
				local root, humanoid = fighter.root, fighter.humanoid
				local isGone = not root or not root.Parent
				local fellOff = isGone or root.Position.Y < Config.Round.FallKillY
				local died = not humanoid or not humanoid.Parent or humanoid.Health <= 0
				if fellOff or died then
					eliminate(fighter, now)
				end
			end
		end

		if countAlive() <= 1 then
			safeCall(finishRound, "finishRound")
		end
	end)

	-- Send the HUD state 5 times a second.
	task.spawn(function()
		while true do
			broadcastState()
			task.wait(0.2)
		end
	end)

	-- The main round loop.
	task.spawn(function()
		safeCall(enterWaiting, "enterWaiting")

		while true do
			-- WAITING: do nothing until at least one real player is online.
			while #Players:GetPlayers() == 0 do
				task.wait(0.2)
			end

			if not safeCall(enterIntermission, "enterIntermission") then
				-- Something went wrong while building the round: clean up and retry.
				safeCall(enterWaiting, "enterWaiting")
				task.wait(1)
				continue
			end

			-- INTERMISSION: 3 second countdown.
			while phase == "Intermission" and os.clock() < intermissionEndsAt do
				if #Players:GetPlayers() == 0 then
					break
				end
				task.wait(0.05)
			end
			if phase == "Intermission" and #Players:GetPlayers() == 0 then
				safeCall(enterWaiting, "enterWaiting")
				continue
			end
			if phase ~= "Intermission" then
				continue
			end

			-- ACTIVE: the monitor above calls finishRound() when the round ends.
			if not safeCall(enterActive, "enterActive") then
				safeCall(enterWaiting, "enterWaiting")
				task.wait(1)
				continue
			end
			while phase == "Active" do
				task.wait(0.05)
			end

			-- PODIUM: 3 second celebration.
			while phase == "Podium" and os.clock() < podiumEndsAt do
				if #Players:GetPlayers() == 0 then
					break
				end
				task.wait(0.05)
			end

			-- Back to the top: the next intermission resets the arena.
			if phase ~= "Waiting" and #Players:GetPlayers() == 0 then
				safeCall(enterWaiting, "enterWaiting")
			end
		end
	end)
end

return RoundManager
