# Shardfall

A hand-drawn 2D loot ARPG for Roblox, built with [Rojo](https://rojo.space).

## Development

1. Install the toolchain: `rokit install`
2. Start syncing: `rojo serve`
3. In Roblox Studio, connect with the Rojo plugin and press Play.

## Structure

- `src/shared` → ReplicatedStorage/Shared — types, data, pure rules, the simulation
- `src/server` → ServerScriptService/Server — authoritative systems
- `src/client` → StarterPlayerScripts/Client — input, drawing, UI
- `tests` — unit tests for everything pure, run with Lune

See `CLAUDE.md` for architecture and conventions.

## Checks

```sh
stylua --check src tests
selene src
lune run tests/run
```
