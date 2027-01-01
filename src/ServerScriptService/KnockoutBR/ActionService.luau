--[[
	SHOVE OFF! - ActionService (ModuleScript, server only)
	Location: ServerScriptService.KnockoutBR.ActionService

	The five Robux "Chaos Actions" (Config.Robux.Actions). Each purchase fires ONE
	effect and can be bought again any number of times.

	How a purchase is handled:
	  1. RobuxService.ProcessReceipt calls ActionService.onReceipt.
	  2. The receipt is saved first (Economy.commitAction). A receipt that was
	     already saved never fires again.
	  3. Can it do something right now? Then it fires at once.
	     If not (between rounds, podium, nobody near for a Nuke, buyer still alive
	     for a Revive...), it is HELD in the player's save record and fires by
	     itself at the first good moment, also after a rejoin.
	  4. If the round ends before an effect did anything, it is held again. So no
	     Robux is ever spent with nothing happening.

	There is no remote for the effects: a client can only ask for the Roblox
	purchase prompt (ShopService "buyAction").

	RoundManager calls:
		ActionService.configure(hooks)
		ActionService.start()
		ActionService.armedRevive(player) -> true when a held Revive is about to fire
		ActionService.getHeldCounts(player) -> { [actionId] = count }
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage:WaitForChild("KnockoutBR"):WaitForChild("Shared"):WaitForChild("Config"))
local Arena = require(script.Parent:WaitForChild("Arena"))
local Economy = require(script.Parent:WaitForChild("Economy"))
local ShoveService = require(script.Parent:WaitForChild("ShoveService"))

local T = Config.Actions
local CENTER = Config.Arena.Center

local ActionService = {}

-- { isActive, roundAge, roundToken, getFighters, getFighter, countAlive, sendFx,
--   sendFxTo, canRevive, revive, onReviveSettled }, set by RoundManager
local hooks = nil
local defs = {} -- [actionId] = Config.Robux.Actions entry
local running = {} -- [actionId] = true while a Meteor Shower / Mega Tornado runs
local busy = {} -- [purchaseId] = true while a held purchase is being fired
local retryAt = {} -- [purchaseId] = os.clock() time of the next try after a failed save
local nextHeldFireAt = 0

for _, def in Config.Robux.Actions do
	defs[def.Id] = def
end

-- ============================================================================
-- Can this action do something right now?
-- ============================================================================

-- Living fighters this player may hit, with their flat offset from a point.
local function rivalsNear(buyer, origin, radius, height)
	local list = {}
	for _, fighter in hooks.getFighters() do
		if fighter ~= buyer and ShoveService.canBeHit(fighter) then
			local offset = fighter.root.Position - origin
			local flat = Vector3.new(offset.X, 0, offset.Z)
			if flat.Magnitude <= radius and math.abs(offset.Y) <= height then
				table.insert(list, { fighter = fighter, flat = flat })
			end
		end
	end
	return list
end

local function canFire(player, actionId)
	if not hooks or not hooks.isActive() or not player.Parent or hooks.roundAge() < T.StartDelay then
		return false
	end
	if actionId == "revive" then
		return hooks.canRevive(player)
	elseif actionId == "nuke" then
		local buyer = hooks.getFighter(player)
		if not buyer or not ShoveService.isTargetable(buyer) then
			return false
		end
		local position = buyer.root.Position
		return position.Y > -2 and #rivalsNear(buyer, position, T.Nuke.Radius, T.Nuke.Height) > 0
	elseif running[actionId] or hooks.countAlive() < 2 then
		return false
	elseif actionId == "meteor" or actionId == "tornado" then
		return Arena.getFloorRadius() > Config.Arena.CoreRadius and Arena.pickTile(nil, 0, nil, 0) ~= nil
	elseif actionId == "collapse" then
		return Arena.canCollapse()
	end
	return false
end

-- ============================================================================
-- Hits
-- ============================================================================

local function hit(buyer, victim, actionId, direction, power, upward, stunTime, color)
	if buyer and buyer ~= victim then
		ShoveService.credit(buyer, victim, os.clock())
	end
	-- Same push as every other knockback: server side, and never downward.
	ShoveService.push(victim, direction, power, upward, stunTime)
	ShoveService.createBlast(victim.root.Position + Vector3.new(0, 1, 0), color, 1.2, 7, 0.2)
	hooks.sendFx({
		kind = "AbilityHit",
		ability = actionId,
		victimUserId = victim.userId,
		byUserId = buyer and buyer.userId or nil,
		attackerName = defs[actionId].Name,
	})
end

-- ============================================================================
-- The effects. Each calls done(true) once it really did something, or done(false).
-- ============================================================================

local effects = {}

function effects.revive(player, done)
	hooks.revive(player, done)
end

function effects.nuke(player, done)
	local cfg = T.Nuke
	local buyer = hooks.getFighter(player)
	local origin = buyer.root.Position
	hooks.sendFx({ kind = "ActionFx", fx = "nuke", position = origin, radius = cfg.Radius })
	for _, entry in rivalsNear(buyer, origin, cfg.Radius, cfg.Height) do
		local direction = ShoveService.flatDirection(entry.flat, buyer.root.CFrame.LookVector)
		hit(buyer, entry.fighter, "nuke", direction, cfg.Knockback, cfg.Upward, cfg.StunTime, defs.nuke.Color)
	end
	done(true)
end

function effects.meteor(player, done)
	local cfg = T.Meteor
	local token = hooks.roundToken()
	local gap = (cfg.Duration - cfg.WarnTime) / math.max(cfg.Count - 1, 1)
	local landed, finished = 0, 0
	local taken = {} -- tiles that already have a meteor on the way
	running.meteor = true

	local function live()
		return hooks.isActive() and hooks.roundToken() == token
	end

	local function oneMeteor(index)
		if not live() then
			return
		end
		local buyer = hooks.getFighter(player)
		local buyerRoot = buyer and buyer.alive and buyer.root
		-- Every second meteor picks a random tile close to a random rival, so the
		-- shower is never wasted on empty floor. The others land anywhere.
		local near = nil
		if index % 2 == 0 then
			local rivals = rivalsNear(buyer, CENTER, Config.Arena.TotalRadius, 30)
			if #rivals > 0 then
				near = rivals[math.random(#rivals)].fighter.root.Position
			end
		end
		local tile = Arena.pickTile(near, cfg.NearRadius, buyerRoot and buyerRoot.Position, cfg.BuyerClear, taken)
			or Arena.pickTile(nil, 0, nil, 0, taken)
		if not tile then
			return
		end
		taken[tile] = true
		local spot = Vector3.new(tile.Position.X, CENTER.Y, tile.Position.Z)
		hooks.sendFx({ kind = "ActionFx", fx = "meteor", position = spot, radius = cfg.HitRadius, warn = cfg.WarnTime })
		task.wait(cfg.WarnTime)
		if not live() or not Arena.dropTile(tile) then
			return
		end
		landed += 1
		for _, entry in rivalsNear(nil, spot, cfg.HitRadius, cfg.Height) do
			local outward = ShoveService.flatDirection(spot - CENTER, Vector3.xAxis)
			local direction = if entry.flat.Magnitude > 1 then entry.flat else outward
			hit(buyer, entry.fighter, "meteor", direction, cfg.Knockback, cfg.Upward, cfg.StunTime, defs.meteor.Color)
		end
	end

	for i = 1, cfg.Count do
		task.delay((i - 1) * gap, function()
			local ok, err = pcall(oneMeteor, i)
			if not ok then
				warn("[SHOVE OFF!] Meteor failed: " .. tostring(err))
			end
			finished += 1
			if finished == cfg.Count then
				running.meteor = nil
				done(landed > 0)
			end
		end)
	end
end

function effects.tornado(player, done)
	local cfg = T.Tornado
	local token = hooks.roundToken()
	local angle = math.random() * math.pi * 2
	local path = {
		direction = Vector3.new(math.cos(angle), 0, math.sin(angle)),
		length = Arena.getFloorRadius(),
		sway = (if math.random() < 0.5 then -1 else 1) * cfg.Sway,
		duration = cfg.Duration,
	}
	hooks.sendFx({ kind = "ActionFx", fx = "tornado", path = path, radius = cfg.Radius })

	local pulls = {} -- [fighter] = { force, attachment }
	local hitAgainAt = {}
	local function release(fighter)
		local pull = pulls[fighter]
		if pull then
			pull.force:Destroy()
			pull.attachment:Destroy()
			pulls[fighter] = nil
		end
	end

	running.tornado = true
	task.spawn(function()
		local startedAt = os.clock()
		local touched = false
		local ok, err = pcall(function()
			while os.clock() - startedAt < cfg.Duration and hooks.isActive() and hooks.roundToken() == token do
				local t = os.clock() - startedAt
				local eye = CENTER + T.tornadoOffset(path, t)
				local heading = ShoveService.flatDirection(T.tornadoOffset(path, t + 0.1) - T.tornadoOffset(path, t), path.direction)
				local buyer = hooks.getFighter(player)
				local inside = {}
				for _, entry in rivalsNear(buyer, eye, cfg.PullRadius, cfg.Height) do
					local fighter, distance = entry.fighter, entry.flat.Magnitude
					if distance <= cfg.Radius then
						if os.clock() >= (hitAgainAt[fighter] or 0) then
							-- Caught: thrown along the path, with some of the spin.
							hitAgainAt[fighter] = os.clock() + cfg.HitAgain
							touched = true
							release(fighter)
							local spin = ShoveService.flatDirection(Vector3.new(-entry.flat.Z, 0, entry.flat.X), heading)
							hit(buyer, fighter, "tornado", heading + spin * 0.7, cfg.Knockback, cfg.Upward, cfg.StunTime, defs.tornado.Color)
						end
					elseif not fighter.knockCleanup and not ShoveService.isStunned(fighter) then
						-- Close: dragged toward the eye. Flat force only, so gravity still
						-- works, and walking away still helps.
						inside[fighter] = true
						local pull = pulls[fighter]
						if not pull then
							local attachment = Instance.new("Attachment")
							attachment.Name = "TornadoPullAttachment"
							attachment.Parent = fighter.root
							local force = Instance.new("LinearVelocity")
							force.Name = "TornadoPull"
							force.Attachment0 = attachment
							force.RelativeTo = Enum.ActuatorRelativeTo.World
							force.VelocityConstraintMode = Enum.VelocityConstraintMode.Vector
							force.ForceLimitMode = Enum.ForceLimitMode.PerAxis
							force.MaxAxesForce = Vector3.new(Config.Shove.MaxForce, 0, Config.Shove.MaxForce)
							force.Parent = fighter.root
							pull = { force = force, attachment = attachment }
							pulls[fighter] = pull
						end
						local walk = fighter.humanoid.MoveDirection * fighter.humanoid.WalkSpeed
						pull.force.VectorVelocity = walk - entry.flat.Unit * cfg.PullSpeed
					end
				end
				for fighter in pulls do
					if not inside[fighter] then
						release(fighter)
					end
				end
				task.wait(0.05)
			end
		end)
		for fighter in pulls do
			release(fighter)
		end
		running.tornado = nil
		if not ok then
			warn("[SHOVE OFF!] Mega Tornado failed: " .. tostring(err))
		end
		done(touched or os.clock() - startedAt >= cfg.Duration * 0.5)
	end)
end

function effects.collapse(_player, done)
	Arena.collapseOuter(done) -- normal red warning, then the normal drop
end

-- ============================================================================
-- Fire or hold
-- ============================================================================

local function tellHeld(player, actionId)
	local buyer = hooks.getFighter(player)
	local alive = hooks.isActive() and buyer ~= nil and buyer.alive
	local text = defs[actionId].Name .. " SAVED: fires next round"
	if actionId == "revive" then
		text = "REVIVE ARMED: fires when you get knocked out"
	elseif actionId == "nuke" then
		text = if alive then "NUKE ARMED: fires when a rival is near" else "NUKE SAVED: fires next round"
	elseif running[actionId] then
		text = defs[actionId].Name .. " QUEUED: fires next"
	end
	hooks.sendFxTo(player, { kind = "ActionHeld", action = actionId, text = text })
end

local function hold(player, purchaseId, actionId)
	local ok, saved = pcall(Economy.holdAction, player, purchaseId, actionId)
	if not ok or not saved then
		warn("[SHOVE OFF!] Held action is not saved yet for " .. player.Name)
	end
	if player.Parent then
		tellHeld(player, actionId)
	end
end

local function fireOrHold(player, purchaseId, actionId)
	if not canFire(player, actionId) then
		hold(player, purchaseId, actionId)
		return
	end
	local settled = false
	local function announce()
		hooks.sendFx({
			kind = "Action",
			action = actionId,
			userId = player.UserId,
			name = player.DisplayName,
			label = defs[actionId].Name,
		})
	end
	local function done(worked)
		if settled then
			return
		end
		settled = true
		if not worked then
			hold(player, purchaseId, actionId)
		elseif actionId == "revive" then
			announce() -- only once the player really is back
		end
	end
	if actionId ~= "revive" then
		announce()
	end
	local ok, err = pcall(effects[actionId], player, done)
	if not ok then
		warn("[SHOVE OFF!] Action " .. actionId .. " failed: " .. tostring(err))
		done(false)
	end
end

-- Fire one held purchase: take it out of the save first, so it can never fire twice.
local function fireHeld(player, entry)
	busy[entry.id] = true
	local ok, taken = pcall(Economy.takeHeldAction, player, entry.id)
	if ok and taken then
		nextHeldFireAt = os.clock() + T.HeldGap
		fireOrHold(player, entry.id, entry.action)
	else
		retryAt[entry.id] = os.clock() + 5
	end
	busy[entry.id] = nil
end

local function canTry(entry)
	return defs[entry.action] ~= nil and not busy[entry.id] and os.clock() >= (retryAt[entry.id] or 0)
end

-- ============================================================================
-- Public functions
-- ============================================================================

function ActionService.configure(newHooks)
	hooks = newHooks
end

-- A paid Developer Product receipt. Returns true only when it is durably saved,
-- so RobuxService can answer PurchaseGranted. Yields.
function ActionService.onReceipt(player, purchaseId, actionId)
	if not hooks or not defs[actionId] then
		return false
	end
	local fireNow = canFire(player, actionId)
	local result = Economy.commitAction(player, purchaseId, actionId, not fireNow)
	if result == "new" then
		if fireNow then
			task.spawn(fireOrHold, player, purchaseId, actionId)
		else
			tellHeld(player, actionId)
		end
	end
	return result == "new" or result == "done"
end

-- The player was just knocked out. Fires a held Revive right away, if there is one.
function ActionService.armedRevive(player)
	if not canFire(player, "revive") then
		return false
	end
	for _, entry in Economy.getHeldActions(player) do
		if entry.action == "revive" and canTry(entry) then
			task.spawn(function()
				fireHeld(player, entry)
				hooks.onReviveSettled(player)
			end)
			return true
		end
	end
	return false
end

function ActionService.getHeldCounts(player)
	local counts = {}
	for _, entry in Economy.getHeldActions(player) do
		counts[entry.action] = (counts[entry.action] or 0) + 1
	end
	return counts
end

-- Watch for the first good moment of every held purchase.
function ActionService.start()
	task.spawn(function()
		while true do
			task.wait(0.25)
			if hooks.isActive() and os.clock() >= nextHeldFireAt and next(busy) == nil then
				for _, player in Players:GetPlayers() do
					local fired = false
					for _, entry in Economy.getHeldActions(player) do
						if canTry(entry) and canFire(player, entry.action) then
							task.spawn(fireHeld, player, entry)
							fired = true
							break
						end
					end
					if fired then
						break
					end
				end
			end
		end
	end)
end

return ActionService
