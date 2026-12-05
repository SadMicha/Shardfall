# Shardfall

Hand-drawn 2D loot ARPG for Roblox. The game concept is the Docs artifact
"Shardfall – 2D ARPG Concept for Roblox"; it is the source of truth for design.
Current target: **Phase 1, vertical slice** (Arcanist, 1 biome, 5 enemies, 1 boss,
3 rarities, 2 potions, inventory, saving).

## How work is split

- **Lead (Fable)**: plans, owns `src/shared/Types.luau`, `Config.luau` and this file,
  writes work-package briefs, reviews and integrates. Commits and pushes.
- **Sonnet subagents**: generic code — data tables, config, utilities, simple UI, docs.
- **Opus subagents**: complex code — simulation, combat, loot and crafting rules,
  persistence, networking, client prediction and rendering.
- Subagents edit only the files named in their brief and never commit.

## Architecture

The server decides everything that matters; the client only draws it.

| Path | Runs on | Contains |
| --- | --- | --- |
| `src/shared/Types.luau` | both | Contracts between modules |
| `src/shared/Data/` | both | Static definitions (skills, enemies, affixes …), frozen tables |
| `src/shared/Logic/` | both | Pure rules: RNG, item rolling, stats, inventory, profile schema |
| `src/shared/Sim/` | server (pure) | The whole run simulation as plain data: `World.step(dt)` |
| `src/shared/Net/` | both | Remote names, snapshot codec |
| `src/server/Systems/` | server | Roblox glue: remotes, DataStores, run lifecycle |
| `src/client/Controllers/` | client | Input, camera, sprite drawing, HUD, menus |
| `tests/` | Lune | `*.spec.luau` for everything pure |

- **2D model**: game logic uses plain numbers. `x` runs sideways (0..arena width),
  `y` is the walkable depth band (0..arena depth). No `Vector3`, no Humanoids, no
  physics in gameplay. The client maps (x, y) onto a flat plane in the workspace.
- **Enemies, projectiles and drops are plain data** in the simulation; clients draw them
  from snapshots (10 Hz, interpolated) plus an event stream (hits, deaths, drops).
- **Player movement** is client-predicted and server-validated (speed and bounds).
  Damage, cooldowns, mana, loot, XP and saving are server-only.
- **Every remote** is validated (types, ranges, ownership) and rate-limited on the server.

## Rules for code

- Every file starts with `--!strict`.
- **Pure modules** (`shared/Data`, `shared/Logic`, `shared/Sim`, codecs) must run under
  Lune: no Roblox globals (`game`, `Instance`, `Vector3`, `Color3`, `task`, `workspace`),
  only relative string requires (`require("./Rng")`, `require("../Types")`), never an
  `init.luau`. Colours in data are `0xRRGGBB` numbers.
- **Roblox-facing modules** (`server/Systems`, `client/Controllers`) require by instance
  path, expose optional `init()` and `start()`, and are loaded by the bootstrap scripts.
- Randomness in rules goes through `Logic/Rng` with an explicit seed so results are
  reproducible in tests. Never `math.random` in pure modules.
- Tunable numbers go in `Config.luau` or a `Data/` table, not inline.
- No new packages without a concrete need.

## Checks (all must pass before a commit)

```sh
stylua --check src tests   # format: stylua src tests
selene src                 # CI uses the Roblox std, which also flags e.g. hand-written table copies (use table.clone)
lune run tests/run         # optional filter: lune run tests/run Loot
rojo build -o /tmp/Shardfall.rbxl
```

Roblox-facing code cannot be executed outside Studio; say so plainly when reporting
on it instead of calling it tested.
