--[[
	SHOVE OFF! - BoostService (ModuleScript, server only)
	Location: ServerScriptService.KnockoutBR.BoostService

	The four Boosts (Config.Robux.Boosts), repeatable Developer Products:
	  * tier    - Skip 1 Battle Pass Tier: pass XP for exactly one tier.
	  * streak  - Streak Saver: puts a broken login streak back.
	  * quests  - Quest Reroll: 3 other daily quests for the same UTC day.
	  * coins2x - 2x Coins Server Boost: everyone here earns double for 15 minutes.

	One purchase, step by step:
	  1. RobuxService.ProcessReceipt calls BoostService.onReceipt.
	  2. Economy.commitBoost makes the change and records the receipt in ONE save.
	     A receipt that was already saved does nothing again. If the save fails,
	     everything is undone and Roblox retries the receipt later.
	  3. The prompt is refused when a boost cannot be used (top tier reached, streak
	     not broken). If it is paid anyway, the purchase is kept in the save and used
	     by itself on a later join, as soon as it can do something.

	There is no remote for the effects: a client can only ask for the Roblox
	purchase prompt (ShopService "buyBoost").
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Config = require(ReplicatedStorage:WaitForChild("KnockoutBR"):WaitForChild("Shared"):WaitForChild("Config"))
local BattlePass = require(script.Parent:WaitForChild("BattlePass"))
local Economy = require(script.Parent:WaitForChild("Economy"))

local BoostService = {}

local gameFx = nil -- RemoteEvent GameFx, set by init

local function banner(player, boostId, text)
	local message = { kind = "ActionHeld", action = boostId, text = text }
	if not gameFx then
		return
	elseif player == nil then
		gameFx:FireAllClients(message)
	elseif player.Parent then
		gameFx:FireClient(player, message)
	end
end

-- apply(player, data) changes the record and returns an undo function, or nil when
-- it cannot do anything now. It must not yield.
-- done(player) runs once, after the save. whyNot is shown when it cannot be used.
local boosts = {
	tier = {
		apply = function(_, data)
			return BattlePass.skipTier(data.pass)
		end,
		done = function(player)
			BattlePass.sendState(player)
			banner(player, "tier", string.format("TIER %d UNLOCKED! Claim it in PASS", BattlePass.getTier(player)))
		end,
		canUse = function(player)
			return BattlePass.canSkipTier(player)
		end,
		whyNot = "YOU ALREADY HAVE THE TOP TIER",
		kept = "TIER SKIP SAVED for a later season",
	},
	alltiers = {
		apply = function(_, data)
			return BattlePass.skipAllTiers(data.pass)
		end,
		done = function(player)
			BattlePass.sendState(player)
			banner(player, "alltiers", string.format("ALL %d TIERS UNLOCKED! Claim them in PASS", BattlePass.getTier(player)))
		end,
		canUse = function(player)
			return BattlePass.canSkipTier(player)
		end,
		whyNot = "All tiers unlocked",
		kept = "SKIP ALL TIERS SAVED for a later season",
	},
	streak = {
		apply = Economy.restoreStreak,
		done = function(player)
			local day, paid = Economy.announceStreakRestored(player)
			banner(player, "streak", string.format("STREAK SAVED! Day %d, +%d COINS", day, paid))
		end,
		canUse = function(player)
			return Economy.getBrokenStreak(player) > 0
		end,
		whyNot = "NOT NEEDED: your streak is not broken",
		kept = "STREAK SAVER SAVED for your next broken streak",
	},
	quests = {
		apply = Economy.rerollQuests,
		done = function(player)
			banner(player, "quests", "3 NEW DAILY QUESTS!")
		end,
	},
	coins2x = {
		apply = function()
			return function() end -- only the receipt is saved; the boost belongs to the server
		end,
		done = function(player)
			local cfg = Config.Boosts.DoubleCoins
			-- A second purchase adds time. It never multiplies again.
			local left = Economy.addCoinBoost(cfg.Duration, cfg.Multiplier)
			Workspace:SetAttribute("CoinBoostEnds", Workspace:GetServerTimeNow() + left)
			banner(nil, "coins2x", string.format("%s: 2x COINS for all, %d min!", player.DisplayName, math.ceil(left / 60)))
		end,
	},
}

-- The shop reads this to offer the Streak Saver only while it can do something.
local function refreshPlayer(player)
	if player.Parent then
		local day = Economy.getBrokenStreak(player)
		player:SetAttribute("BrokenStreak", if day > 0 then day else nil)
	end
end

-- May the Roblox prompt open? If not, tell the player why.
function BoostService.canBuy(player, boostId)
	local boost = boosts[boostId]
	if not boost then
		return false
	end
	if boost.canUse and not boost.canUse(player) then
		refreshPlayer(player)
		banner(player, boostId, boost.whyNot)
		return false
	end
	return true
end

-- A paid Developer Product receipt. Returns true only when it is durably saved,
-- so RobuxService can answer PurchaseGranted. Yields.
function BoostService.onReceipt(player, purchaseId, boostId)
	local boost = boosts[boostId]
	if not boost then
		return false
	end
	local result = Economy.commitBoost(player, purchaseId, boostId, boost.apply)
	if result == "new" then
		boost.done(player)
		refreshPlayer(player)
	elseif result == "held" then
		banner(player, boostId, boost.kept)
	end
	return result ~= false
end

-- Purchases that could not do anything when they were paid: try them again.
local function useHeld(player)
	for _, entry in table.clone(Economy.getHeldActions(player)) do
		local boost = boosts[entry.action]
		if boost and Economy.useHeldBoost(player, entry.id, boost.apply) then
			boost.done(player)
		end
	end
	refreshPlayer(player)
end

function BoostService.init(remotes)
	gameFx = remotes and remotes.GameFx or nil
	-- Set before Economy.init, so it runs after every join's daily login.
	Economy.onLoginReady = function(player)
		local ok, err = pcall(useHeld, player)
		if not ok then
			warn("[SHOVE OFF!] Held boost skipped for " .. player.Name .. ": " .. tostring(err))
		end
	end
end

return BoostService
