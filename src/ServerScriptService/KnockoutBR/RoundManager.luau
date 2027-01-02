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
local ActionService = require(script.Parent:WaitForChild("ActionService"))
local BattlePass = require(script.Parent:WaitForChild("BattlePass"))
local BoostService = require(script.Parent:WaitForChild("BoostService"))
local BotService = require(script.Parent:WaitForChild("BotService"))
local Economy = require(script.Parent:WaitForChild("Economy"))
local GiftService = require(script.Parent:WaitForChild("GiftService"))
local LaunchPromoService = require(script.Parent:WaitForChild("LaunchPromoService"))
local OrbService = require(script.Parent:WaitForChild("OrbService"))
local RobuxService = require(script.Parent:WaitForChild("RobuxService"))
local ShopService = require(script.Parent:WaitForChild("ShopService"))
local ShoveService = require(script.Parent:WaitForChild("ShoveService"))
local VipService = require(script.Parent:WaitForChild("VipService"))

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

-- Dead-player lobby state (server is the single source of truth)
local lobbyModeByPlayer = {} -- [Player] = "lobby" | "spectate" (nil while alive in round)
local lobbyPadCooldown = {} -- [Player] = os.clock() when pad can be triggered again
-- Revive Now (Chaos Action)
local reviving = {} -- [Player] = true while their new character is being placed
local reviveReserved = {} -- [Player] = os.clock() time until which the round waits for them
local activeSince = 0 -- os.clock() when the current round went active

local lobbyDiedConns = {} -- [Player] = RBXScriptConnection while in lobby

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

-- Is a revive on its way that the round must wait for?
local function revivePending()
	local now = os.clock()
	for player, deadline in reviveReserved do
		if player.Parent and now < deadline then
			return true
		end
	end
	return false
end

-- Tell every real player what is going on (the HUD listens to this).
broadcastState = function()
	local now = os.clock()
	local alive = countAlive()

	local timeLeft = 0
	local nextRoundIn = 0
	if phase == "Intermission" then
		timeLeft = math.max(0, intermissionEndsAt - now)
		nextRoundIn = math.max(0, math.ceil(timeLeft))
	elseif phase == "Active" then
		timeLeft = math.max(0, roundDeadline - now)
		nextRoundIn = math.max(0, math.ceil(timeLeft))
	elseif phase == "Podium" then
		timeLeft = math.max(0, podiumEndsAt - now)
		nextRoundIn = math.max(0, math.ceil(timeLeft))
	end

	for _, player in Players:GetPlayers() do
		local fighter = fighterByPlayer[player]
		local rewards = Economy.buildState(player)
		Remotes.RoundState:FireClient(player, {
			state = phase,
			coinsTotal = rewards.coinsTotal,
			coinsRound = rewards.coinsRound,
			quests = rewards.quests,
			dailiesDone = rewards.dailiesDone == true,
			repeatClaims = rewards.repeatClaims or 0,
			round = roundNumber,
			alive = alive,
			total = #fighters,
			timeLeft = timeLeft,
			nextRoundIn = nextRoundIn,
			youAreFighter = fighter ~= nil,
			youAlive = fighter ~= nil and fighter.alive,
			inLobby = lobbyModeByPlayer[player] ~= nil,
			spectateView = lobbyModeByPlayer[player] == "spectate",
			ability = fighter and fighter.ability or nil,
			shoveCooldownLeft = if fighter then ShoveService.getCooldownLeft(fighter) else 0,
			abilityCooldownLeft = if fighter then Abilities.getCooldownLeft(fighter) else 0,
			winnerName = winner and winner.name or nil,
			winnerUserId = winner and winner.userId or nil,
			suddenDeath = suddenDeath,
			heldActions = ActionService.getHeldCounts(player),
			canRevive = phase == "Active" and not reviving[player] and not (fighter and fighter.alive) and Arena.getReviveSpot() ~= nil,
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

-- Clear one player's lobby died-listener (called on leave, reset, or round start).
local function clearLobbyDiedConn(player)
	local conn = lobbyDiedConns[player]
	if conn then
		conn:Disconnect()
		lobbyDiedConns[player] = nil
	end
end

local function clearAllLobbyState()
	for player in lobbyDiedConns do
		clearLobbyDiedConn(player)
	end
	table.clear(lobbyModeByPlayer)
	table.clear(lobbyPadCooldown)
	table.clear(reviving)
	table.clear(reviveReserved)
end

-- Place an eliminated (or mid-round-joining) player into the cosmic lobby beside
-- the arena (mode = "lobby") or freeze them safely at the pad while their camera
-- watches the arena fight (mode = "spectate"). Players in "lobby" mode can walk,
-- jump up the viewing decks, chat normally, and never affect the live round.
local function putInLobby(player, fighter, mode)
	mode = if mode == "spectate" then "spectate" else "lobby"
	if fighter then
		fighter.spectating = (mode == "spectate")
	end
	if not player or not player.Parent then
		return
	end

	lobbyModeByPlayer[player] = mode
	clearLobbyDiedConn(player)

	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	local root = character and character:FindFirstChild("HumanoidRootPart")

	-- Missing or dead character (e.g. mid-round joiner or Reset button): load a fresh one.
	if not character or not humanoid or not root or humanoid.Health <= 0 then
		local ok, err = pcall(function()
			player:LoadCharacter()
		end)
		if not ok then
			warn("[SHOVE OFF!] Could not load lobby character for " .. player.Name .. ": " .. tostring(err))
			return
		end
		if not player.Parent or lobbyModeByPlayer[player] ~= mode then
			return -- player left or a new round already reclaimed them
		end
		character = player.Character
		if not character then
			return
		end
		humanoid = character:WaitForChild("Humanoid", 5)
		root = character:WaitForChild("HumanoidRootPart", 5)
		if not humanoid or not root or not player.Parent or lobbyModeByPlayer[player] ~= mode then
			return
		end
		humanoid.BreakJointsOnDeath = false
	end

	-- Tag so the spectator camera and anything else knows this character is in the lobby.
	character:SetAttribute("InLobby", true)

	local spawnCF = Arena.getLobbySpawnCFrame()
	if mode == "spectate" then
		local pad = Arena.getLobbyPad()
		local padPos = if pad then pad.Position + Vector3.new(0, 3.2, 0) else spawnCF.Position
		character:PivotTo(CFrame.lookAt(padPos, Vector3.new(Config.Arena.Center.X, padPos.Y, Config.Arena.Center.Z)))
		humanoid:SetStateEnabled(Enum.HumanoidStateType.Jumping, false)
		humanoid.WalkSpeed = 0
		humanoid.JumpPower = 0
		humanoid.JumpHeight = 0
		root.AssemblyLinearVelocity = Vector3.zero
		root.AssemblyAngularVelocity = Vector3.zero
		root.Anchored = true
	else
		root.Anchored = false
		root.AssemblyLinearVelocity = Vector3.zero
		root.AssemblyAngularVelocity = Vector3.zero
		character:PivotTo(spawnCF)
		humanoid.PlatformStand = false
		humanoid:SetStateEnabled(Enum.HumanoidStateType.Jumping, true)
		humanoid.WalkSpeed = Config.Lobby.WalkSpeed
		humanoid.JumpPower = Config.Lobby.JumpPower
		humanoid.JumpHeight = Config.Lobby.JumpHeight
	end

	-- Deliberate Reset / death while in the lobby: respawn cleanly back onto the lobby.
	local token = roundToken
	lobbyDiedConns[player] = humanoid.Died:Connect(function()
		task.delay(0.5, function()
			if roundToken ~= token or not player or not player.Parent then
				return
			end
			if lobbyModeByPlayer[player] == nil then
				return
			end
			local f = fighterByPlayer[player]
			if f and f.alive then
				return
			end
			putInLobby(player, f, "lobby")
			broadcastState()
		end)
	end)
end

-- Toggle an eliminated player between the lobby platform and arena spectate view.
local function toggleLobbySpectate(player)
	if not player or not player.Parent then
		return
	end
	if phase ~= "Active" and phase ~= "Podium" then
		return
	end
	local fighter = fighterByPlayer[player]
	if fighter and fighter.alive then
		return -- living fighters cannot spectate
	end
	local current = lobbyModeByPlayer[player]
	if not current then
		return
	end
	local nextMode = if current == "spectate" then "lobby" else "spectate"
	putInLobby(player, fighter, nextMode)
	broadcastState()
end

-- Spawn a real player as a fighter on a start pad. Returns the fighter record.
-- stillWanted() is asked again after each wait; it stops a spawn that came too late.
local function spawnPlayerFighter(player, padCFrame, stillWanted)
	stillWanted = stillWanted or function()
		return phase == "Intermission"
	end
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

	if not player.Parent or not stillWanted() then
		return nil
	end
	local character = player.Character
	if not character then
		return nil
	end
	local humanoid = character:WaitForChild("Humanoid", 5)
	local root = character:WaitForChild("HumanoidRootPart", 5)
	if not humanoid or not root or not player.Parent or not stillWanted() then
		return nil
	end

	character:PivotTo(padCFrame)
	character:SetAttribute("InLobby", nil)
	root.Anchored = false
	root.AssemblyLinearVelocity = Vector3.zero
	root.AssemblyAngularVelocity = Vector3.zero
	humanoid.PlatformStand = false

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
-- Revive Now (Chaos Action)
-- ============================================================================

local function canRevive(player)
	local fighter = fighterByPlayer[player]
	return phase == "Active"
		and not suddenDeath
		and not reviving[player]
		and not (fighter and fighter.alive)
		and Arena.getReviveSpot() ~= nil
end

-- The shield is on from the first moment. Its 2 seconds only start counting when
-- Roblox's purchase window is gone, because it covers the screen until then.
local function giveReviveShield(player, fighter)
	local cfg = Config.Actions.Revive
	local shield = Instance.new("ForceField")
	shield.Name = "ReviveShield"
	shield.Parent = fighter.character
	local function countDown()
		fighter.shieldUntil = os.clock() + cfg.ShieldTime
		Debris:AddItem(shield, cfg.ShieldTime)
	end
	if not RobuxService.isPromptOpen(player) then
		countDown() -- an armed revive: that window closed long ago
		return
	end
	local deadline = os.clock() + cfg.MaxWindowWait
	fighter.shieldUntil = deadline + cfg.ShieldTime
	task.spawn(function()
		while RobuxService.isPromptOpen(player) and os.clock() < deadline do
			task.wait(0.1)
		end
		if shield.Parent and shield.Parent == fighter.character then
			countDown()
		end
	end)
end

-- Put a knocked-out player (or one who joined mid-round) back into the running
-- round with a short shield. done(true) once they stand on the floor. Yields.
local function revive(player, done)
	local token = roundToken
	local function stillWanted()
		return phase == "Active" and roundToken == token and not suddenDeath
	end
	reviving[player] = true
	reviveReserved[player] = os.clock() + Config.Actions.Revive.Timeout
	clearLobbyDiedConn(player)
	lobbyModeByPlayer[player] = nil

	local fighter = fighterByPlayer[player]
	local fresh = spawnPlayerFighter(player, Arena.getReviveSpot(), stillWanted)
	local spot = Arena.getReviveSpot() -- again: the floor may have changed meanwhile
	if roundToken ~= token then
		done(false) -- a new round already took over this player
		return
	end
	reviving[player] = nil
	reviveReserved[player] = nil
	if not fresh or not spot or not stillWanted() then
		if player.Parent then
			putInLobby(player, fighter, "lobby")
		end
		done(false)
		return
	end

	fresh.character:PivotTo(spot)
	if fighter then
		-- Same fighter, new body: knockouts and placement of this round stay.
		fighter.character, fighter.humanoid, fighter.root = fresh.character, fresh.humanoid, fresh.root
		fighter.alive = true
		fighter.spectating = false
		fighter.ability = nil
		fighter.lastHitBy = nil
		fighter.lastHitTime = 0
	else
		fighter = fresh
		table.insert(fighters, fighter)
		fighterByPlayer[player] = fighter
	end
	giveReviveShield(player, fighter)
	unfreezeFighter(fighter)
	sendFx({ kind = "ActionFx", fx = "revive", position = spot.Position - Vector3.new(0, 4, 0), radius = 9 })
	done(true)
	broadcastState()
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

	if not fighter.isBot and fighter.player and #hits > 0 then
		Economy.addProgress(fighter.player, "ShoveHits", #hits)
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
		if reason and abilityId then
			-- Nobody in range, or no safe room to dash: the charge is kept, tell the player.
			sendFx({
				kind = "AbilityNoTarget",
				reason = reason,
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

	if not fighter.isBot and fighter.player then
		Economy.addProgress(fighter.player, "AbilitiesUsed", 1)
	end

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

-- A knockout changed the boards: send them once, a second later, so a burst of
-- knockouts is one message. No DataStore is read here.
local leaderboardQueued = false
local function sendLeaderboardsSoon()
	if leaderboardQueued then
		return
	end
	leaderboardQueued = true
	task.delay(1, function()
		leaderboardQueued = false
		if Remotes and Remotes.LeaderboardState then
			Remotes.LeaderboardState:FireAllClients(Economy.getLeaderboards())
		end
	end)
end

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
			Economy.recordKO(credit.player)
			sendLeaderboardsSoon()
			BattlePass.addXp(credit.player, Config.BattlePass.XP.Knockout, "knockout")
		end
	end

	-- Placement milestones (Top 6 = survive quest, Top 3 = top 3 quest), once per round.
	local aliveNow = 0
	for _, f in fighters do
		if f.alive then
			aliveNow += 1
		end
	end
	for _, f in fighters do
		if f.alive and not f.isBot and f.player and f.player.Parent then
			if aliveNow <= 6 and not f.gotSurvive then
				f.gotSurvive = true
				Economy.addProgress(f.player, "RoundsSurvived", 1)
			end
			if aliveNow <= 3 and not f.gotTop3 then
				f.gotTop3 = true
				Economy.addProgress(f.player, "Top3Finishes", 1)
			end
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
		-- Real players watch their fall for a moment (or immediately if dead), then go to the lobby.
		local player = fighter.player
		local token = roundToken
		-- A Revive bought while still alive fires now. The round waits for it.
		if player and player.Parent then
			reviveReserved[player] = os.clock() + Config.Actions.Revive.Timeout
			if not ActionService.armedRevive(player) then
				reviveReserved[player] = nil
			end
		end
		local humanoid = fighter.humanoid
		local delaySec = if (not humanoid or not humanoid.Parent or humanoid.Health <= 0) then 0.25 else Config.Round.SpectateDelay
		task.delay(delaySec, function()
			if roundToken == token and not fighter.alive and not reviving[player] and not lobbyModeByPlayer[player] and player and player.Parent then
				putInLobby(player, fighter, "lobby")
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
			-- showPodium places an R6 root (3 studs up); taller R15 legs need more.
			local lift = 0
			if humanoid and humanoid.RigType == Enum.HumanoidRigType.R15 then
				lift = humanoid.HipHeight + root.Size.Y / 2 - 3
			end
			root.CFrame = podiumCFrame + Vector3.new(0, lift, 0)
		end
	end

	-- Anyone still falling goes to the lobby right away.
	for _, fighter in fighters do
		if not fighter.isBot and not fighter.alive and fighter.player and fighter.player.Parent and not lobbyModeByPlayer[fighter.player] then
			putInLobby(fighter.player, fighter, "lobby")
		end
	end

	-- Round-played and remaining survival/Top 3 progress for real participants.
	for _, fighter in fighters do
		if not fighter.isBot and fighter.player and fighter.player.Parent then
			Economy.addProgress(fighter.player, "RoundsPlayed", 1)
			pcall(LaunchPromoService.onGameCompleted, fighter.player)
			if fighter.alive then
				if not fighter.gotSurvive then
					fighter.gotSurvive = true
					Economy.addProgress(fighter.player, "RoundsSurvived", 1)
				end
				if not fighter.gotTop3 then
					fighter.gotTop3 = true
					Economy.addProgress(fighter.player, "Top3Finishes", 1)
				end
			end
		end
	end

	-- Round win coins, quest progress and pass XP for a real winner.
	if winner and not winner.isBot and winner.player and winner.player.Parent then
		Economy.addCoins(winner.player, Config.Coins.RoundWin, "win")
		Economy.addProgress(winner.player, "RoundWins", 1)
		Economy.recordWin(winner.player)
		BattlePass.addXp(winner.player, Config.BattlePass.XP.RoundWin, "win")
		pcall(BattlePass.onVictory, winner)
		task.spawn(function()
			pcall(Economy.tryClaimFirstWinBonus, winner.player)
		end)
	end

	sendFx({
		kind = "Victory",
		hasWinner = winner ~= nil,
		userId = winner and winner.userId or nil,
		isBot = winner ~= nil and winner.isBot or false,
	})

	-- Save coins/stats at round end, then refresh and broadcast the lobby leaderboard.
	task.spawn(function()
		local ok, err = xpcall(Economy.saveAll, debug.traceback)
		if not ok then
			warn("[SHOVE OFF!] Economy.saveAll failed: " .. tostring(err))
		end
		pcall(Economy.refreshLeaderboards, false)
		if Remotes and Remotes.LeaderboardState then
			Remotes.LeaderboardState:FireAllClients(Economy.getLeaderboards())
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
	clearAllLobbyState()
	table.clear(fighters)
	table.clear(fighterByPlayer)
	ShoveService.reset()
	Abilities.reset()
	Arena.reset()
	Arena.hidePodium()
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
	clearAllLobbyState()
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

	-- Real players show their equipped idle stance whenever they stand still.
	pcall(BattlePass.resetPoses)

	broadcastState()
end

-- The countdown is over: let them fight.
local function enterActive()
	phase = "Active"
	suddenDeath = false
	activeSince = os.clock()
	roundDeadline = activeSince + Config.Round.MaxDuration

	for _, fighter in fighters do
		fighter.lastHitBy = nil
		fighter.lastHitTime = 0
		if fighter.alive then
			unfreezeFighter(fighter)
		end
	end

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
	BoostService.init(Remotes)
	GiftService.configure({
		hasBundle = RobuxService.hasBundle,
		onBundleGranted = RobuxService.onBundleGranted,
		refreshShop = ShopService.sendState,
	})
	GiftService.init(Remotes)
	BattlePass.setVipCheck(VipService.isVip)
	VipService.configure({
		refreshOverhead = BattlePass.refreshOverhead,
		refreshShop = ShopService.sendState,
		getSeats = Arena.getVipSeats,
	})
	VipService.init(Remotes)
	LaunchPromoService.configure({
		refreshShop = ShopService.sendState,
	})
	LaunchPromoService.init(Remotes)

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

	ActionService.configure({
		isActive = function()
			return phase == "Active" and not suddenDeath
		end,
		roundAge = function()
			return os.clock() - activeSince
		end,
		roundToken = function()
			return roundToken
		end,
		getFighters = function()
			return fighters
		end,
		getFighter = function(player)
			return fighterByPlayer[player]
		end,
		countAlive = countAlive,
		sendFx = sendFx,
		sendFxTo = function(player, message)
			Remotes.GameFx:FireClient(player, message)
		end,
		canRevive = canRevive,
		revive = revive,
		onReviveSettled = function(player)
			reviveReserved[player] = nil
		end,
	})
	Arena.onTileDrop = OrbService.onTileDrop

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
	-- "look" is the way the player faces on their own screen (only Dash Strike uses it).
	Remotes.RequestAbility.OnServerEvent:Connect(function(player, look)
		if phase ~= "Active" then
			return
		end
		local fighter = fighterByPlayer[player]
		if not fighter or not fighter.alive then
			return
		end
		-- Only a sane, roughly unit-length direction is accepted (this also drops NaN).
		fighter.requestedAim = nil
		if typeof(look) == "Vector3" and look.Magnitude > 0.5 and look.Magnitude < 1.5 then
			fighter.requestedAim = look
		end
		performAbility(fighter)
		fighter.requestedAim = nil
	end)

	-- Jump input while fallen stands the character up immediately (never jumps or bypasses punch hold).
	Remotes.RequestGetUp.OnServerEvent:Connect(function(player)
		if phase ~= "Active" then
			return
		end
		local fighter = fighterByPlayer[player]
		if not fighter or not fighter.alive then
			return
		end
		ShoveService.tryGetUp(fighter)
	end)

	-- Lobby teleport pad button toggle (works on both phones and desktop).
	Remotes.ToggleSpectate.OnServerEvent:Connect(function(player)
		toggleLobbySpectate(player)
	end)

	-- Physical teleport pad on the lobby platform.
	local pad = Arena.getLobbyPad()
	if pad then
		pad.Touched:Connect(function(hit)
			local char = hit and hit:FindFirstAncestorOfClass("Model")
			local player = char and Players:GetPlayerFromCharacter(char)
			if not player then
				return
			end
			if lobbyModeByPlayer[player] ~= "lobby" then
				return
			end
			local now = os.clock()
			if now < (lobbyPadCooldown[player] or 0) then
				return
			end
			lobbyPadCooldown[player] = now + Config.Lobby.PadCooldown
			toggleLobbySpectate(player)
		end)
	end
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
	VipService.start()
	LaunchPromoService.start()
	ActionService.start()

	-- A player who joins while a round is already being set up or played is too
	-- late for that round, so they only watch it. They have no character for
	-- now: the HUD shows the spectator camera on its own. The next round is
	-- built with every online player, so they spawn on a start pad like the
	-- rest, with their coins and quests from Economy. Nothing to set up here.
	-- (During "Waiting" the round loop below starts a round for them right away.)
	Players.PlayerAdded:Connect(function(player)
		task.delay(1, function()
			if player.Parent and Remotes and Remotes.LeaderboardState then
				Remotes.LeaderboardState:FireClient(player, Economy.getLeaderboards())
			end
		end)
		if phase == "Waiting" then
			return
		end
		putInLobby(player, nil, "lobby")
	end)

	-- Initial global leaderboard fetch + periodic refresh every 60 s.
	task.spawn(function()
		pcall(Economy.refreshLeaderboards, true)
		if Remotes and Remotes.LeaderboardState then
			Remotes.LeaderboardState:FireAllClients(Economy.getLeaderboards())
		end
		while true do
			task.wait(60)
			pcall(Economy.refreshLeaderboards, false)
			if Remotes and Remotes.LeaderboardState then
				Remotes.LeaderboardState:FireAllClients(Economy.getLeaderboards())
			end
		end
	end)

	Players.PlayerRemoving:Connect(function(player)
		clearLobbyDiedConn(player)
		lobbyModeByPlayer[player] = nil
		lobbyPadCooldown[player] = nil
		reviving[player] = nil
		reviveReserved[player] = nil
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

	-- Round monitor: ring-outs, lobby safety net, and the "one fighter left" check.
	RunService.Heartbeat:Connect(function()
		if phase == "Waiting" then
			return
		end

		-- Lobby safety net runs in Intermission, Active and Podium so nobody can
		-- ever end up stuck under the map or outside the lobby platform footprint.
		local lc = Config.Lobby.Center
		local ls = Config.Lobby.Size
		for player, mode in lobbyModeByPlayer do
			if player.Parent then
				local char = player.Character
				local root = char and char:FindFirstChild("HumanoidRootPart")
				if root then
					local outOfBounds = root.Position.Y < Config.Lobby.SafetyMinY
						or math.abs(root.Position.X - lc.X) > (ls.X / 2 + 4)
						or math.abs(root.Position.Z - lc.Z) > (ls.Z / 2 + 4)
					if outOfBounds then
						putInLobby(player, fighterByPlayer[player], mode)
					end
				end
			end
		end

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

		if countAlive() <= 1 and not revivePending() then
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
