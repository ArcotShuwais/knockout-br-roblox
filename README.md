# SHOVE OFF! — Phases 1–3 (core loop, Power Orbs + abilities, coins + quests)

A mobile-first arcade **knockback battle royale** for Roblox. No guns, no building, no slow lobbies.

12 fighters drop onto a floating arena made of rings of tiles. The outer ring turns red, shakes, then drops into the void. You get **SHOVE** (a short forward blast) and, if you grab a **Power Orb**, one extra ability. Launch rivals off the edge. Last one standing wins. Rounds last about 2–3 minutes, and the first round starts 3 seconds after the first player joins. Real players earn **coins** and finish **quests** along the way.

**Repo:** <https://github.com/ArcotShuwais/shove-off-roblox>

| In the game now | Not built yet (on purpose) |
| --- | --- |
| Circular tile arena over a void (edge to edge = 20 s at walk speed 16) | Battle pass, shop, spending coins, Robux products |
| Ring crumble: red warning + shake + tick, 3 s, then the ring drops | Extra abilities beyond the four below, guns, building |
| SHOVE: forward cone, low knockback, 2.5 s cooldown, server-checked | Emotes, skins, settings screens, leaderboards |
| LinearVelocity knockback shared by SHOVE and all abilities (tunable in one file) | |
| **Power Orbs:** 10 glowing pedestals on the inner rings (2 / 4 / 4 on rings 1–3). Walk through an orb to get a random ability. Each orb comes back 6 s after pickup. Orbs rebuild every round and fall with their ring. | |
| **Dash Strike:** fly 34 studs forward and knock aside anyone in the path. Also works as a recovery dash across a gap. | |
| **Ground Slam:** hop up, smash down, blast everyone within 15 studs outward with a shockwave ring. | |
| **Tornado Push:** send a 16-stud-wide wind wall forward 46 studs that sweeps everyone it touches toward the edge. | |
| **Magnet Pull:** yank the nearest rival in front of you to your feet and stun them briefly, so your SHOVE finishes the job. | |
| Ring-out detection, 5-second elimination credit for SHOVE and abilities | |
| Round manager: Waiting → Intermission (3 s) → Active → Podium (3 s) → reset → next round | |
| Bot fill to 12 fighters, random names + avatars, safe-tile AI, bots can grab orbs and use the abilities | |
| Phone HUD: big SHOVE button, a second round ability button above it with its own cooldown, timer, alive count | |
| **Coins:** real players earn 5 per ring-out, 25 for a round win and 2 per Power Orb. The total is shown under the top bar and saved per player with DataStore (the game still runs if saving is off). | |
| **Quests:** 3 active quests per player, picked from a pool of 6, with progress lines on the left of the HUD (for example `KNOCK OUTS 1/3`). A finished quest pays its coins and is swapped for a new one. | |
| Screen shake, loud hit sounds, ability sound cues, coin chime, quest sting, fall whoosh, victory fanfare | |

---

## 1. File map

```
KnockoutBR.rbxlx                 the whole game pre-built as a Roblox place file (open this in Studio)
default.project.json             Rojo project file (maps src/ into the Roblox services)
README.md                        this file
.github/workflows/build-place.yml  rebuilds KnockoutBR.rbxlx from src/ with Rojo on every push
src/
├── ReplicatedStorage/
│   └── KnockoutBR/
│       └── Shared/
│           └── Config.luau      (ModuleScript)  every tunable number, colours, sound IDs, bot names
├── ServerScriptService/
│   └── KnockoutBR/
│       ├── Main.server.luau     (Script)        server entry point: lighting, remotes, arena start
│       ├── Arena.luau           (ModuleScript)  builds the arena, warning + crumble, reset, podium, spawn pads
│       ├── ShoveService.luau    (ModuleScript)  SHOVE + the shared knockback toolbox (launch / push / hit tests / FX parts)
│       ├── Abilities.luau       (ModuleScript)  the 4 Power Orb abilities (server-side hits and knockback)
│       ├── OrbService.luau      (ModuleScript)  Power Orb pedestals, pickup, respawn timer, ring-drop cleanup
│       ├── BotService.luau      (ModuleScript)  bot models (name + avatar), bot AI, bot animations
│       ├── Economy.luau         (ModuleScript)  coins, quests, DataStore load/save (all pcall wrapped)
│       └── RoundManager.luau    (ModuleScript)  round states, fighters, spawning, ring-outs, credit, winner, HUD messages
└── StarterPlayer/
    └── StarterPlayerScripts/
        └── KnockoutBR/
            ├── HUD.client.luau    (LocalScript)  phone HUD, SHOVE + ability buttons, banners, spectator camera
            └── ClientFx.luau      (ModuleScript) screen shake + local 2D sounds
```

In Studio, the game tree looks like this (Rojo creates it for you):

```
ReplicatedStorage
└── KnockoutBR (Folder)
    └── Shared (Folder)
        └── Config (ModuleScript)
ServerScriptService
└── KnockoutBR (Folder)
    ├── Main (Script)
    ├── Arena (ModuleScript)
    ├── ShoveService (ModuleScript)
    ├── Abilities (ModuleScript)
    ├── OrbService (ModuleScript)
    ├── BotService (ModuleScript)
    ├── Economy (ModuleScript)
    └── RoundManager (ModuleScript)
StarterPlayer
└── StarterPlayerScripts
    └── KnockoutBR (Folder)
        ├── HUD (LocalScript)
        └── ClientFx (ModuleScript)
```

You do **not** need to add RemoteEvents, a SpawnLocation, a Baseplate, or any model by hand. The server creates the arena, the remotes, the orbs and the bots in code at runtime. (`Main` also deletes a default `Baseplate` / `SpawnLocation` if the place has them.)

---

## 2. Get it into Roblox Studio (pick ONE option)

Everything below happens on a PC or Mac with Roblox Studio. Nothing needs to be done on the phone.

### Option A — Open the ready-made place (fastest, no tools)

1. Install Roblox Studio from <https://create.roblox.com/docs/studio/setup> and sign in.
2. Download `KnockoutBR.rbxlx` from this repo and open it (**File → Open from File…**, or double-click the file).
3. Press **Play (F5)**. That is it.

`KnockoutBR.rbxlx` is built from the same `src/` files with Rojo 7.5.1. GitHub rebuilds it on every push, or run `rojo build -o KnockoutBR.rbxlx` yourself (Option B).

### Option B — Live sync with Rojo (best while editing code on the PC)

1. Install Rojo 7.5 or newer. Easiest ways:
   - Install **Rokit** (or Aftman) and run `rokit add rojo-rbx/rojo`, **or**
   - Download the Rojo binary from <https://github.com/rojo-rbx/rojo/releases> and put it on your PATH.
2. Install the **Rojo** plugin in Studio: Studio → **Plugins → Manage Plugins → Creator Store** → search "Rojo" (by rojo-rbx) → Install.
3. Clone the repo, then in a terminal inside the project folder run:

   ```bash
   rojo serve
   ```

   It prints `Rojo server listening on localhost:34872`.
4. In Studio, create a new **Baseplate** place (or open `KnockoutBR.rbxlx`).
5. In Studio: **Plugins → Rojo → Connect**. The Explorer fills with the tree above.
6. Press **Play**. The old `Baseplate` and `SpawnLocation` are removed automatically by `Main`.

Notes:
- `rojo serve` only syncs. To save a place file, run `rojo build -o KnockoutBR.rbxlx`.
- If you sync into a place that was saved with old copies, **Plugins → Rojo → Disconnect** then **Connect** again.

### Option C — Paste the scripts by hand (no Rojo at all)

Create these folders and scripts in Studio's Explorer. **Names must match exactly** (they are case-sensitive).

| Step | In Explorer, create | Class | Name | Paste the contents of |
| --- | --- | --- | --- | --- |
| 1 | `ReplicatedStorage` → Folder | Folder | `KnockoutBR` | – |
| 2 | inside `KnockoutBR` → Folder | Folder | `Shared` | – |
| 3 | inside `Shared` | ModuleScript | `Config` | `src/ReplicatedStorage/KnockoutBR/Shared/Config.luau` |
| 4 | `ServerScriptService` → Folder | Folder | `KnockoutBR` | – |
| 5 | inside that folder | Script | `Main` | `src/ServerScriptService/KnockoutBR/Main.server.luau` |
| 6 | inside the same folder | ModuleScript | `Arena` | `src/ServerScriptService/KnockoutBR/Arena.luau` |
| 7 | inside the same folder | ModuleScript | `ShoveService` | `src/ServerScriptService/KnockoutBR/ShoveService.luau` |
| 8 | inside the same folder | ModuleScript | `Abilities` | `src/ServerScriptService/KnockoutBR/Abilities.luau` |
| 9 | inside the same folder | ModuleScript | `OrbService` | `src/ServerScriptService/KnockoutBR/OrbService.luau` |
| 10 | inside the same folder | ModuleScript | `BotService` | `src/ServerScriptService/KnockoutBR/BotService.luau` |
| 11 | inside the same folder | ModuleScript | `RoundManager` | `src/ServerScriptService/KnockoutBR/RoundManager.luau` |
| 12 | inside the same folder | ModuleScript | `Economy` | `src/ServerScriptService/KnockoutBR/Economy.luau` |
| 13 | `StarterPlayer` → `StarterPlayerScripts` → Folder | Folder | `KnockoutBR` | – |
| 14 | inside that folder | LocalScript | `HUD` | `src/StarterPlayer/StarterPlayerScripts/KnockoutBR/HUD.client.luau` |
| 15 | inside the same folder | ModuleScript | `ClientFx` | `src/StarterPlayer/StarterPlayerScripts/KnockoutBR/ClientFx.luau` |

Do **not** paste a script into a different place — the `require` paths in the code expect exactly the tree above. Delete any default `Baseplate` and `SpawnLocation` (or leave them; `Main` deletes them). You do not need to create any RemoteEvents.

---

## 3. Controls

| Action | Phone | PC (Studio test) |
| --- | --- | --- |
| SHOVE (always available) | Big round button, bottom-right corner | **E** or the button |
| Held Power Orb ability | Second round button right above SHOVE (only shows while you hold an ability) | **Q** or the button |
| Move | Left thumbstick (Roblox default) | WASD |

Jumping is switched off for fighters, which also hides the mobile jump button, so the right thumb belongs to the two action buttons.

---

## 4. Test it in Studio

1. Press **Play (F5)**. With one player you get **you + 11 bots**.
2. Watch the Output window. You should see `[KnockoutBR] Server ready. Phase 1: core fun loop.` and no red errors.

What to check, in order:

| Time | What should happen |
| --- | --- |
| 0 s | Big gold **3 … 2 … 1** countdown in the middle, tick sound for each number. Top bar shows `ALIVE 12/12`, `ROUND 1`, `--:--`. Under it the coin pill shows `COINS 0` and `+0 THIS ROUND`, and the left side shows three quest lines (for example `KNOCK OUTS 0/3`, `ROUND WINS 0/1`, `ORB GRABS 0/5`). Ten glowing cyan orbs float on pedestals on the three inner rings. |
| 3 s | **"SHOVE!"** flash, round timer starts (3:10 counting down), fighters are released. Bots run at each other and go for orbs. |
| any time | Tap **SHOVE** (or E). A blast ring fires forward. Anyone in the cone gets launched, with a hit sound, screen shake and a white flash. |
| grab an orb | Walk through a floating orb: it vanishes, a chime plays, a toast shows **"GOT DASH STRIKE!"** (or another name) and a second round button appears above SHOVE in that ability's colour with its short name (DASH / SLAM / TORNADO / MAGNET). The orb comes back after 6 s. |
| use the ability | Tap the ability button (or Q). It counts down on the button. Check each one: **DASH** zips you forward through rivals; **SLAM** hops, smashes down, bursts a ring and launches everyone nearby outward with a thud and a big shake; **TORNADO** sends a wide glowing wall forward that carries everyone it touches; **MAGNET** shoots a pink beam to the nearest rival in front, yanks them to your feet, and your SHOVE then sends them flying. |
| grab a second orb | The ability button swaps to a different ability and is ready to use right away. |
| ~10 s | The outer ring turns bright red, shakes, and "FLOOR CRUMBLING!" + three ticks play. |
| ~13 s | That ring drops into the void with a thud and a small shake. The next ring gets its warning ~10 s later, and so on every 13.2 s. When ring 3 drops, the orbs on it fall too. |
| when you fall | The screen shows "KNOCKED OUT!" and you hear a falling whoosh. The camera then follows the fight until the next round. |
| last one standing | Winner is teleported to a gold podium above the centre. Banner shows **"YOU WIN!"** or **"<Name> WINS!"** for 3 s, with a victory fanfare. A real winner gets 25 coins and quest progress toward `ROUND WINS`. |
| earn coins | Grab an orb (2 coins), knock out a rival (5 coins) or win a round (25 coins). A short coin chime plays and a small `+N` floats up beside the coin pill. `COINS` keeps the session total and `+N THIS ROUND` counts only this round. Bots never earn coins. |
| finish a quest | When a quest line reaches its goal (for example `KNOCK OUTS 3/3`), a toast shows `QUEST DONE! +30 COINS`, the reward is added, and that line is swapped for a new quest with 0 progress. |
| +3 s | Arena and orbs reset, new bots, **ROUND 2** countdown. `+N THIS ROUND` goes back to 0. Quests and quest progress carry over to the next round; the `COINS` total never goes down. |

More tests:

- **Two or more players:** Studio → **Test → Local Server** tab → Players: `2` → **Start**. Two Studio windows open. Each player is a fighter; bots fill the remaining 10 slots. A player who joins while a round is running watches as a spectator and takes a bot's slot in the next round. Close one window mid-round: the round keeps going with the rest.
- **Phone layout:** Studio → **Test → Device** tab → pick a phone (for example an iPhone or a small Android in landscape) → **Play**. The SHOVE button is sized from the screen height (86–132 px); the ability button is 80 % of that and sits directly above it.
- **Saved coins (Studio):** saved coins need DataStore access. In Studio, turn on **Game Settings → Security → Allow Studio to access API services** (and API access on the experience). With it off the Output may show a DataStore error from Roblox; the game still runs and coins last for that session only. To test saving: finish one round, stop the play test, press Play again, and check that `COINS` came back. Player data keys are `u_<UserId>` in the `KnockoutBR_Coins_v1` DataStore.
- **Feel and balance:** everything is in `Config` (section 6).

Commands used while building this project (both passed; see "What was checked" at the end):

```bash
rojo build -o KnockoutBR.rbxlx
rojo sourcemap default.project.json -o sourcemap.json
luau-lsp analyze --platform=roblox --definitions=globalTypes.d.luau --sourcemap=sourcemap.json src
```

---

## 5. Connect Roblox Studio to your AI assistant (Studio MCP)

Roblox Studio has a built-in **MCP server**. MCP (Model Context Protocol) lets an AI assistant such as Codex, Claude Code, Cursor or VS Code read and edit the open place, run Luau, and start or stop Play mode. It runs as a **local process on your PC using `stdio`** — there is no port or URL to open in a browser.

Steps (from Roblox's official page: <https://create.roblox.com/docs/studio/mcp>):

1. Update **Roblox Studio** to the latest version, sign in, and open a place (for example `KnockoutBR.rbxlx`). Save a copy first (or rely on Version History) before letting an assistant edit it.
2. In Studio, open the **Assistant** window (top-right corner).
3. Click **⋯** → **Manage MCP Servers**.
4. Turn on **Enable Studio as MCP server**.
5. In the same panel, open **Quick connect** and turn on your AI client (the list only shows clients installed on this PC; supported: **Codex CLI, Claude Code, Claude Desktop, Cursor, VS Code, Gemini CLI, Antigravity**). If your client is not listed, install it, restart Studio, and look again.
6. **Restart your AI client** so it loads the new MCP setting. Studio's MCP panel shows a **green indicator with the number of connected clients** when it worked.
7. Check it from the assistant: ask *"List my open Roblox Studio windows."* It should name the place you have open.

If Quick connect is not available, set it up by hand:

- **JSON config** (Claude Desktop, Cursor, and most MCP clients; for VS Code use the top-level key `servers` instead of `mcpServers`):

  ```json
  {
    "mcpServers": {
      "Roblox_Studio": {
        "command": "cmd.exe",
        "args": ["/c", "%LOCALAPPDATA%\\Roblox\\mcp.bat"]
      }
    }
  }
  ```

  On macOS:

  ```json
  {
    "mcpServers": {
      "Roblox_Studio": {
        "command": "/Applications/RobloxStudio.app/Contents/MacOS/StudioMCP"
      }
    }
  }
  ```

- **CLI clients** use the same command: Windows `cmd.exe /c %LOCALAPPDATA%\Roblox\mcp.bat`, macOS `/Applications/RobloxStudio.app/Contents/MacOS/StudioMCP`.

Useful things to ask the assistant once it is connected (examples):

- *"Open KnockoutBR.rbxlx in Studio, start a play test, read the Output for errors, and stop it."*
- *"Use `execute_luau` to tell me how many Power Orbs are in `workspace.KnockoutBR.Orbs`."*
- *"Read `ServerScriptService.KnockoutBR.Abilities` and explain Ground Slam."*

Safety notes from Roblox: an MCP client can read and change **any place you can open** in Studio, not only the one on screen, so only connect clients you trust. If tools do not appear, restart both Studio and the client and check the command/path.

---

## 6. Tuning guide (all in `Config.luau`)

| Want to change | Edit this in `Config` |
| --- | --- |
| SHOVE knockback (the main feel knob) | `Shove.Knockback` (68) and `Shove.Upward` (32). Try 55–90 and 24–45. |
| How long a push lasts / the stun | `Shove.HoldTime` (0.16 s), `Shove.StunTime` (0.35 s) |
| SHOVE reach and forgiveness | `Shove.Range` (11), `Shove.ConeDegrees` (70), `Shove.TargetRadius` (2.5), `Shove.MaxTargets` (3) |
| SHOVE cooldown | `Shove.Cooldown` (2.5 s). Bot cooldowns: `Bot.ShoveCooldownMin/Max`. |
| How many orbs and where | `Orbs.SpotsPerRing` = `{ [1] = 2, [2] = 4, [3] = 4 }` → 10 orbs. Keep the total between 8 and 12. |
| Orb respawn time | `Orbs.RespawnTime` (6 s) |
| Orb pickup reach / look | `Orbs.PickupRadius` (4), `Orbs.PickupHeight` (9), `Orbs.OrbHeight`, `Orbs.OrbSize`, `Orbs.OrbColor`, `Orbs.LightBrightness`, `Orbs.LightRange` |
| Can an orb give the ability you already hold? | `Orbs.AvoidSameAbility` (true = it never does) |
| Do bots go for orbs? | `Orbs.BotSeekChance` (0.4; set 0 to switch off) |
| **Dash Strike** | `Abilities.DashStrike`: `Distance` (34), `Duration` (0.22 s), `Lift` (14), `HitRadius` (5), `Knockback` (62), `Upward` (28), `Cooldown` (6), `StunTime` (0.38) |
| **Ground Slam** | `Abilities.GroundSlam`: `Radius` (15), `Knockback` (80), `Upward` (42), `Cooldown` (8), `JumpSpeed` (70), `RiseTime` (0.2 s), `SlamSpeed` (68), `FallTime` (0.09 s), `StunTime` (0.45) |
| **Tornado Push** | `Abilities.TornadoPush`: `HalfWidth` (8), `Distance` (46), `Speed` (36), `Knockback` (62), `Upward` (24), `Cooldown` (9), `StunTime` (0.4) |
| **Magnet Pull** | `Abilities.MagnetPull`: `Range` (26), `ConeDegrees` (130), `PullSpeed` (95), `StopDistance` (4.5), `StunTime` (0.38 — your combo window), `Cooldown` (5) |
| Ability button name / colour / sound | `Abilities.<Ability>.ShortName`, `.Color`, `.Sound`, `.DisplayName` |
| When bots try an ability | `Abilities.<Ability>.BotRange` |
| Crumbles per round | `Crumble.Interval` (13.2 s, keep 12–15), `Crumble.WarningTime` (3 s) |
| Arena size | `Arena.CoreRadius`, `Arena.RingCount`, `Arena.TileDepth` — keep `CoreRadius + RingCount * TileDepth == TotalRadius` (the game checks this on start) |
| Fighter count | `Round.Fighters` (12) |
| Coins per elimination / round win / orb | `Coins.Elimination` (5), `Coins.RoundWin` (25), `Coins.OrbPickup` (2) |
| Coin save throttle / DataStore name | `Coins.SaveMinInterval` (6 s between round-end saves), `Coins.DataStoreName` (`"KnockoutBR_Coins_v1"`; change it to start everyone from zero). The default save record `DEFAULT_SAVE = { coins = 0 }` is at the top of `Economy.luau`. |
| Quests active at once | `Quests.ActiveCount` (3). Keep it at or below the number of quests in the pool. |
| Quest pool and rewards | `Quests.Pool` — `Knockouts3` (knock out 3 → 30), `Knockouts6` (6 → 60), `Wins1` (win 1 round → 40), `Wins2` (win 2 rounds → 90), `Orbs5` (grab 5 orbs → 20), `Orbs10` (10 → 45). Add or edit entries freely; `label` is the HUD text and `kind` must be `Eliminations`, `RoundWins` or `OrbPickups`. |
| Countdown / podium length | `Round.IntermissionTime` (3), `Round.PodiumTime` (3) |
| Credit window | `Round.KillCreditWindow` (5 s) |
| Bot difficulty | `Bot.AggroRange`, `Bot.ReactionMin/Max`, `Bot.FirstReactionMin/Max`, `Bot.WalkSpeedMin/Max`, `Bot.RetreatRatio` |
| Bot names / colours | `Bot.Names`, `Bot.SkinTones`, `Bot.ShirtColors`, `Bot.PantsColors` |
| Ring colours, warning red, void colour | `Arena.RingColors`, `Arena.WarningColor`, `Arena.VoidColor` |
| Sounds | `Sounds.<Cue>.id / volume / pitch` (see note below) |

How the numbers fit together, so rounds stay 2–3 minutes:

- 12 tile rings + the centre core = 13 drops × 13.2 s = **171.6 s** (2 min 52 s) until the whole arena is gone.
- Ring geometry: ring 1 starts at radius 16, each ring is 12 studs deep, ring 12 ends at radius 160 → **320 studs edge to edge**.
- Orbs live on rings 1–3 (radius 22–46 studs). Ring 3 falls at drop 9 (about 119 s), ring 2 at drop 10, so orbs are around for most of the round.
- `Round.MaxDuration` (190 s) is only a safety net: at that time everything left drops at once.

---

## 7. How it works (short tour for beginners)

**Server (`ServerScriptService.KnockoutBR`)**

- `Main` — turns off Roblox auto-spawn (`Players.CharacterAutoLoads = false`), sets the look, makes the Remotes folder (`RequestShove`, `RequestAbility`, `RoundState`, `GameFx`), then calls `Arena.init()` and `RoundManager.init/start`.
- `Arena` — builds ~550 separate tile parts in 12 rings plus a solid core, a glowing void and floating rocks. `startCrumble()` warns the outer ring, then drops it. `getSafeRadius()` tells the bots how far from the centre is still safe. `getRingTileCenters(ring)` gives `OrbService` the spots for its pedestals. `reset()` rebuilds the floor; `showPodium()` puts up the winner's podium.
- `ShoveService` — the basic SHOVE plus the shared knockback toolbox:
  - `launch(target, velocity, holdTime, stunTime)` puts a `LinearVelocity` on the victim's `HumanoidRootPart` for a split second, then lets physics take over. `Humanoid.PlatformStand` stays on during the flight and stun, so the victim cannot steer. Every push in the game goes through this one function.
  - `push(target, direction, power, upward, stunTime)` is `launch` along a flat direction. The upward part is never negative, so no push can drive anyone down into the floor.
  - `findTargets(...)` is the forward-cone hit test (used by SHOVE and by Magnet Pull). `credit(...)` records the last hitter for the 5-second ring-out credit. `cancel(fighter)` stops a launch and gives control back (ring-out, podium).
  - `tryShove(attacker, fighters)` checks the fighter is alive, not stunned and off cooldown, then hits up to 3 fighters in the cone. Cool-downs are kept on the server.
- `Abilities` — the four orb abilities. `Abilities.use(fighter, fighters)` checks the fighter, the round, the stun state and the ability cool-down, then runs one of:
  - **Dash Strike** — a forward `launch` at `Distance / Duration` for `Duration`, with a loop that knocks aside anyone passed (once per dash) and leaves a short streak.
  - **Ground Slam** — a short upward `launch`, then a short, gentle downward `launch` (gravity finishes the fall, so the feet cannot clip the floor). When the feet are back at floor height it draws the shockwave ring and pushes everyone inside `Radius` outward.
  - **Tornado Push** — two see-through wall parts move forward 46 studs at 36 studs/s. Any fighter inside the wall is pushed along with it (once per wall).
  - **Magnet Pull** — finds the nearest rival in the forward arc, launches them toward you, brakes them at `StopDistance` and stuns them for `StunTime`. If nobody is in reach it does not start the cooldown.
  - `giveRandom(fighter)` picks a random ability, avoids repeating the one you hold, and makes the new one ready to use.
- `OrbService` — builds a dark pedestal and a glowing, bobbing orb on tile centres of rings 1–3. While the round is active a Heartbeat loop checks every fighter (players and bots) against every active orb, hides a grabbed orb for `RespawnTime` seconds, and calls back to the round manager. `onRingDrop` lets pedestals on a crumbled ring fall too. `getSeekPoint` gives bots the nearest safe orb.
- `BotService` — builds each bot from a random `HumanoidDescription`, gives it a random name, and runs its AI 10 times a second: chase and shove the nearest rival; use a held ability when a rival is inside that ability's `BotRange`; walk between safe spots inside `safeRadius × 0.6` (sometimes toward a free orb); retreat to the centre past `safeRadius × 0.8`; never chase onto a doomed ring.
- `Economy` — coins and quests for real players only. `addCoins` and `addProgress` are called from the same three server events: ring-out credit (`eliminate`), orb pickup (`onOrbPickup`) and round win (`finishRound`). It sends `Coins` and `QuestComplete` messages to that one player. On join it loads the saved total with `GetAsync`, then adds it to anything already earned; at round end it saves every player (throttled by `Coins.SaveMinInterval`); on leaving it saves once more, waiting briefly for a load that is still running so a fresh save cannot overwrite saved coins with zero. Every DataStore call is in `pcall`: with API access off the game runs on session coins, and a failed save never changes the in-memory total. `resetRound()` sets "coins this round" back to 0; quest progress carries over between rounds.
- `RoundManager` — one loop runs `Waiting → Intermission → Active → Podium → back to Intermission`. It spawns real players, fills empty slots with bots, runs the ring-out check, handles credit, the podium, and sends HUD state 5 times a second (including the real SHOVE and ability cool-downs, the coin totals and the active quests). Phase changes run through a small `safeCall` wrapper so an unexpected error is logged instead of freezing the round loop.

**Client (`StarterPlayerScripts.KnockoutBR`)**

- `HUD` — builds the whole ScreenGui in code: top bar (alive/timer/round), a coin pill under it (`COINS <total>` and `+<n> THIS ROUND`), a quest panel on the left with one line per active quest (`KNOCK OUTS 1/3`), a small `+N` popup that floats up beside the coin pill, big round SHOVE button with a dark cooldown fill and countdown number, a second round button above it for the held ability (hidden until you grab an orb; shows the ability's short name and colour), a centre banner (3-2-1, SHOVE!, winner), a "FLOOR CRUMBLING!" warning, toasts (hits, knockouts, "GOT GROUND SLAM!", "QUEST DONE! +30 COINS"), and a spectator camera that follows the fight while you are out. Cooldowns start on the tap for instant feedback, then snap to the server's value, so a rejected tap (for example Magnet Pull with nobody in range) does not leave the button stuck.
- `ClientFx` — screen shake (applied after Roblox's camera step, fading out fast) and local 2D sounds (`SoundService:PlayLocalSound`), so hits are loud on a phone speaker.

**Design choices worth knowing**

- **One extra button, not a replacement.** Picking up an orb keeps your SHOVE and adds the ability. That is what makes Magnet Pull → SHOVE work, and it keeps every pickup a clear upgrade or swap.
- **No jumping.** Jumping is disabled for fighters, which also hides the mobile jump button, so the right thumb belongs to the action buttons, and nobody can jump-spam out of knockback.
- **Joining late.** Roblox servers start as soon as they are created. With zero players the game sits in `Waiting`; the first player joining starts the 3-second countdown right away. A player who joins while a round is already being set up or played watches as a spectator and takes a bot's slot in the next round.
- **Sounds** are public Creator Store assets from Roblox's licensed libraries (Pro Sound Effects, APMOfficial) plus a public UI click, played through `Config.Sounds`. If a sound ever goes quiet, paste another `rbxassetid://` ID there; the game runs without sound if an ID fails. The ability cues have not been listened to yet (no Studio here) — swap them freely to taste.

---

## 8. Coins and quests (Phase 3)

**Coins (real players only — bots never earn or keep coins)**

| Event (server side) | Coins | Quest kind it moves | Config key |
| --- | --- | --- | --- |
| Your hit causes a ring-out (within `Round.KillCreditWindow`) | 5 | `Eliminations` | `Coins.Elimination` |
| You win the round (last one standing) | 25 | `RoundWins` | `Coins.RoundWin` |
| You grab a Power Orb | 2 | `OrbPickups` | `Coins.OrbPickup` |
| You finish a quest | its `reward` | – | `Quests.Pool[i].reward` |

- The HUD shows `COINS <session total>` and `+<n> THIS ROUND` in a small pill under the top bar. Every gain plays the `Coin` sound, and a short `+N` popup floats up beside the pill.
- Coins only add up. There is no shop, no spending, no battle pass and no Robux product.

**Quests**

- Each real player has `Quests.ActiveCount` (3) active quests, picked at random from `Quests.Pool` (6 entries) when they join.
- Progress moves only on the server, from the same three events as coins. The client never reports progress or coins.
- The HUD shows one line per active quest on the left: `KNOCK OUTS 1/3`, `ROUND WINS 0/1`, `ORB GRABS 2/5`.
- When a quest reaches its goal, its reward is paid as coins, a toast shows `QUEST DONE! +30 COINS`, the `QuestDone` sound plays, and the quest is replaced by a new one from the pool (never one that is already active, as long as the pool has a free entry).
- Quest progress and the coin total carry across rounds in one session; they do not reset between rounds. `+<n> THIS ROUND` resets to 0 when the next round is built (`enterIntermission`). A new session starts with new random quests at 0 progress.

**Saving (DataStoreService)**

- One DataStore, `Coins.DataStoreName` (`KnockoutBR_Coins_v1`), one key per player: `u_<UserId>`, value = one table per player: `{ coins = <total> }` (a whole number). A plain number from an older build is still read as the coin total.
- Default save record: `DEFAULT_SAVE = { coins = 0 }` in `Economy.luau`. It is used when the DataStore has no entry for a player (new player), when a load fails, and when API access is off in Studio. The game runs normally on it.
- Load: on join (`GetAsync`), added to anything already earned in the session.
- Save: at round end (all players, throttled to one write per player per `Coins.SaveMinInterval` = 6 s), on `PlayerRemoving` (final, not throttled; waits up to 5 s for a load that is still running so it cannot overwrite saved coins with 0), and on server shutdown through `game:BindToClose` (every online player, not throttled, with a short wait of up to 12 s so the writes can finish). A write is skipped when the total did not change.
- Every DataStore call (`GetAsync` and `SetAsync`; there is no `UpdateAsync`) is inside `pcall`. With API access off (the Studio default) the calls fail quietly: no error screens, and the game runs on the session total. A failed save never changes the in-memory total; the next save tries again.
- Quest progress is not saved. Bots have no data.

**What is not built (on purpose):** shop, spending, inventory, battle pass, Robux products, quest screens, leaderboards.

---

## 9. Review pass (Phase 2, step 2)

Every script was read through line by line after the new features were added. Fixed in this pass:

Server and round flow
- **Round loop could die on an unexpected error.** Phase changes and `finishRound` now run inside `xpcall` (`safeCall`); a failure is logged with `warn` and the loop resets to `Waiting` instead of freezing in one state.
- **Being stunned no longer lets you act.** SHOVE and all abilities are rejected while `Humanoid.PlatformStand` is true (hit-stun, dash, slam, magnet pull), so nobody can trade hits mid-air or break their own ability motion.
- **Duplicate `enterWaiting` calls** (heartbeat and main loop both noticing zero players) are avoided, so the arena is not rebuilt twice.
- **Sudden death sent 13 ring-drop thuds** (one per ring). Now only the single "everything drops" sound plays.
- **Stale objects in a saved place:** `Arena.init` now rebuilds the `Bots` folder and removes any old `Orbs` folder, so no old bot or orb can be left over.
- **Knockback through the floor:** the shared `launch` keeps every push's upward part at zero or more, Ground Slam's downward push is short and gentle before gravity takes over, and all powers are capped in `Config`.
- **Frozen fighters:** `ShoveService.cancel` is now the single place that stops a launch and clears `PlatformStand` (ring-out and podium). Every launch also restores control on a token check, so an old timer can never clear a new stun early or leave someone limp.
- **Ring-out credit** is set by `ShoveService.credit` for SHOVE and every ability hit, so combos keep the credit for 5 seconds.

Power Orbs and abilities
- **Tornado wall** is placed at its start position immediately (it used to show at `(0, 0, 0)` for one frame), and its parts are destroyed when the wall ends or the round stops.
- **A fresh orb resets the ability cooldown**, so a swapped-in ability is ready at once (the HUD and the server agree).
- **Rejected ability taps** (stunned, nobody in range for Magnet Pull) are corrected within 0.5 s because the HUD takes cool-downs from the server.
- **Magnet Pull whiff** does not start a cooldown.
- **Bot ability use** is gated by the same server checks as players (alive, not stunned, cooldown, round active).
- **Orbs fall with their ring** and stop respawning; bots only seek orbs inside the safe radius.

Client
- **Spectator camera could lock onto another spectator** floating at `SpectatePosition`. Targets are now limited to the arena height band, so it follows real fighters (and the winner on the podium).
- **Viewport listener** is reconnected cleanly when the camera changes (no piling up of connections).
- **Victory fanfare** no longer plays on a draw.

Not changed, on purpose: `BotService` keeps the old `CreateHumanoidModelFromDescription` as a fallback after the newer `CreateHumanoidModelFromDescriptionAsync`; the type checker notes it as deprecated (two warnings, no errors).

---

## 10. Troubleshooting

| Problem | Fix |
| --- | --- |
| Nothing happens on Play, Output is empty | Make sure `Main` is a **Script** (not a LocalScript/ModuleScript) inside `ServerScriptService.KnockoutBR`, and that the folder is named `KnockoutBR`. |
| `Infinite yield possible on 'ReplicatedStorage:WaitForChild("KnockoutBR")'` | `Config` is not in `ReplicatedStorage.KnockoutBR.Shared` with that exact name. |
| `RequestAbility is not a valid member of Folder "Remotes"` | An old client script is still cached. Stop the play test and start it again; in Studio use **Plugins → Rojo → Disconnect / Connect** if you sync. |
| No orbs appear | They are placed on rings 1–3. Check `Config.Orbs.SpotsPerRing` and that the Output has no `[KnockoutBR]` warning. The `Orbs` folder is in `Workspace.KnockoutBR`. |
| Coins do not save between sessions | DataStores need API access. In Studio: **Game Settings → Security → Allow Studio to access API services**; in a published game, the experience must allow DataStores. Until then coins last for the session only. The game does not break; Output may show a Roblox DataStore error from the blocked call. |
| A new quest list every time I rejoin | Quests are kept in memory on purpose: each session starts with new random quests at 0 progress. Only the coin total is saved. |
| A quest line shows a strange label or the same quest twice | Check `Config.Quests.Pool` (each entry needs `id`, `kind`, `label`, `goal`, `reward`) and keep `Quests.ActiveCount` at or below the pool size. `kind` must be `Eliminations`, `RoundWins` or `OrbPickups`. |
| Orbs appear but cannot be grabbed | Pickup only runs while the round is **Active**. Walk through the floating orb (pickup radius 4 studs). |
| A player lands on a Baseplate instead of the arena | Delete `Baseplate` from Workspace, or let `Main` do it (it removes children named exactly `Baseplate` and `SpawnLocation`). |
| Bots stand still / slide with no animation | Roblox could not build a bot rig from `HumanoidDescription` (Output shows a `[KnockoutBR]` warning). The code then copies the first player's character instead. Animation IDs are in `Config.Bot.AnimationIdle/AnimationRun`. |
| Players fall through at spawn, or the game errors on start about the arena | You edited `Config.Arena`: keep `CoreRadius + RingCount * TileDepth == TotalRadius`, and keep `SpawnRingRadius` smaller than `CoreRadius`. |
| The default jump button still shows on a phone | Jumping is disabled with `SetStateEnabled(Jumping, false)`. If a device still shows the button, ignore it; SHOVE sits in the bottom-right corner and the ability button above it. |
| GitHub Actions did not rebuild `KnockoutBR.rbxlx` | Actions may be switched off for the repo. Open the **Actions** tab and enable workflows, or run `rojo build -o KnockoutBR.rbxlx` on a PC and commit the file. |

---

## 11. What was checked (honest status)

Done without Roblox Studio (none was available):

- `rojo build -o KnockoutBR.rbxlx` — builds the place from `src/` with Rojo 7.5.1. The output contains the tree in section 1 (11 scripts, including `Abilities`, `OrbService` and `Economy`).
- `luau-lsp analyze` with Roblox type definitions and a Rojo sourcemap — **0 errors** across all 11 Luau files. Two "deprecated API" notes remain for the deliberate fallback call in `BotService`.
- The phase 3 work is on GitHub at <https://github.com/ArcotShuwais/shove-off-roblox> (branch `main`). Pushes happen only after Kitler approves them.

Not done (needs Roblox Studio):

- The game has **not been run in Roblox yet**, in any phase. Untested in particular: the feel of every push (SHOVE and all four abilities), Ground Slam's hop/landing and its floor contact, Dash Strike's travel and hit timing, the Tornado wall sweep, Magnet Pull's arrival distance and combo timing, orb visuals and pickup radius, bot orb seeking and bot ability use, all sound IDs (especially the Orb / Dash / Slam / Tornado / Magnet / Coin / QuestDone cues), and the phone layout with two stacked buttons.
- Phase 3 specifically: DataStore coin save and load (with API access on and off), the `DEFAULT_SAVE` fallback for new players and failed loads, the `BindToClose` shutdown save (and its short wait), the 5-second wait for a load that is still running when a player leaves, coin awards on ring-outs / wins / orb pickups with real players and bots, quest completion and swapping to a new quest, the coin pill and quest panel on a small phone screen, the `+N` popup and its overlap with the other toasts, and the round reset with 1 real player and with 12.
- Section 4 lists exactly what to check on the first Play test; expect to tune `Shove.Knockback`, the ability `Knockback` values and the cooldowns after that test.

---

## 12. Battle Pass - Season 1: SHOVE OFF!

A 10-tier pass with a **Free** track and a **Premium** track. Everything is
driven by `Config.BattlePass` (`Tiers`, `XP`, `PremiumGamePassId`,
`TierSkipProductId`), and the server module is
`src/ServerScriptService/KnockoutBR/BattlePass.luau`.

- **XP (server only):** 20 per knockout (ring-out credit), 100 per round win,
  40 per finished quest. A tier unlocks when total XP reaches the sum of every
  `XPRequired` up to it (the full pass is 3300 XP). The HUD shows a toast for
  each XP gain and a `PASS` button opens the panel with the XP bar and tiers.
- **Saving:** coins and pass data share one DataStore record
  (`KnockoutBR_Coins_v1`, key `u_<UserId>`):
  `{ coins, passXp, passClaimed, passPremium, passEquipped }`. Old records with
  only `{ coins = n }` still load; missing pass fields become 0 / false / empty.
- **Claiming:** the client only asks (`PassAction` remote). The server checks
  the tier is reached and, for Premium, that the player owns Premium. Reward
  keys are `<tier>_<track>_<index>_<rewardId>`, so the two `coins_50` rewards
  (tiers 5 and 7) never clash. Coins go through `Economy.addCoins`.
- **Equipping:** the newest claimed reward of each Type is equipped and saved
  (for example the last Shove Trail claimed). Titles show under the coin pill
  in the HUD.
- **Visual rewards (simple, server-made):**
  - `ShoveTrail` - cyan neon burst on the shove blast.
  - `ShoveSkin` - red burst on the shove blast.
  - `DashTrail` - yellow-white burst when you use Dash Strike.
  - `AbilitySkin` - frost-blue burst for Dash Strike, lava-orange burst for Ground Slam.
  - `RingOutEffect` - particle burst where you fall when knocked out.
  - `Aura` - looping purple particle ring around your character.
  - `VictoryEmote` "Wave" - plays the Roblox Wave animation on the podium.
  - `VictoryPose` "Mic Drop" - white burst above the winner on the podium.

### Tier list

| Tier | XP needed (total) | Free | Premium |
|------|-------------------|------|---------|
| 1 | 100 | 25 Coins | Neon Cyan Shove Blast Trail |
| 2 | 250 | Title: Rookie | 100 Coins, Electric Spark Dash Trail |
| 3 | 450 | 30 Coins | Confetti Pop (ring-out) |
| 4 | 700 | - | 150 Coins, Wave Victory Emote |
| 5 | 1000 | 50 Coins | Lightning Strike (ring-out) |
| 6 | 1350 | - | Frostbite Dash Strike Trail (DashStrike skin) |
| 7 | 1750 | 50 Coins | 200 Coins, Title: Unstoppable |
| 8 | 2200 | - | Lava Ring Ground Slam (GroundSlam skin) |
| 9 | 2700 | 75 Coins | Mic Drop (victory pose) |
| 10 | 3300 | Striped Glove (shove skin) | Galaxy Pulse Aura, Black Hole Ring-Out |

### IDs to fill in later (in `Config.BattlePass`)

| Setting | What it is | Now |
|---------|------------|-----|
| `PremiumGamePassId` | GamePass for the Premium track (about 399 Robux) | `0` = not for sale: Premium shows "SOON" and nobody owns it |
| `TierSkipProductId` | Optional Developer Product for a tier skip (reserved, not used yet) | `0` |

When you create the GamePass in the Roblox Creator Dashboard, paste its ID
into `PremiumGamePassId`. The server then checks ownership on join
(`UserOwnsGamePassAsync`), listens to `PromptGamePassPurchaseFinished`, and
the `BUY` button in the pass panel opens the Roblox purchase prompt.

### Notes / limits of this MVP

- No equip toggle yet: the newest claimed reward of each Type is used
  automatically.
- `TierSkipProductId` is reserved for a later update.
- `VictoryPose` "Mic Drop" is a particle burst only (no arm-joint animation).
- Premium cannot be tested until `PremiumGamePassId` is a real GamePass ID.

---

## 13. Playtest on a PC

Short steps to open, sync, and test the game on Windows:

1. **Open the place in Roblox Studio**
   - Double-click `KnockoutBR.rbxlx` inside `D:\Projects\shove-off-roblox` (or in Studio click **File → Open from File…** and pick it).
2. **Start Rojo (optional, for live code sync while editing)**
   - Open PowerShell inside the repo folder (`cd D:\Projects\shove-off-roblox`) and run:

     ```powershell
     rojo serve
     ```

   - Leave that terminal open. It should print `Rojo server listening: Address: localhost Port: 34872`.
3. **Connect the Rojo Studio plugin**
   - Make sure `Rojo.rbxm` is installed in `%LOCALAPPDATA%\Roblox\Plugins\` (restart Studio once after installing it).
   - In Studio, go to **Plugins → Rojo → Connect** (default `localhost:34872`) so edits in `src/` sync straight into Studio.
4. **Press Play (F5)**
   - Click **Play** (or press **F5**) for a local test: you + 11 bots spawn on the arena.
   - Move with **WASD**, shove with **E** (or the **SHOVE** button), and use a picked-up Power Orb ability with **Q** (or the ability button).
   - Click **Stop** when done.
5. **Where to look for errors**
   - Open **View → Output** in Studio.
   - Startup should show `[SHOVE OFF!] Server ready. Phase 1: core fun loop.`
   - Any red lines show the exact script name, line number, and error text (for example `ServerScriptService.KnockoutBR.BotService:285: ...`).
6. **Connect Studio MCP to Antigravity**
   - In Studio, open **Assistant** (top-right) → **⋯** → **Manage MCP Servers**.
   - Turn on **Enable Studio as MCP server**.
   - Under **Quick connect**, turn on **Antigravity**.
   - Restart Antigravity if the Roblox Studio tools do not show up yet. Once connected, you can ask it to open `KnockoutBR.rbxlx`, press Play, take screenshots, and read the Output log for you.

