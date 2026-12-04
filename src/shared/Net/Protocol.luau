--!strict
-- Payload shapes of the server -> client remotes that are not simulation
-- events. Client -> server payloads are documented next to Remotes.Defs.
--
--   Snapshot   (data: buffer)                 decode with Net/SnapshotCodec
--   SimEvents  (events: { SimTypes.SimEvent }) already filtered for the receiver
--   RunState   (state: RunState)
--   ProfileSync(sync: ProfileSync)
--   Notify     (message: string, kind: NotifyKind)

local Types = require("../Types")

export type RunPhase = "Menu" | "Running" | "Completed" | "Failed"

export type RunState = {
	phase: RunPhase,
	runId: string?, -- RunDef id while a run exists
	arenaIndex: number,
	arenaCount: number,
	arenaId: string?, -- ArenaDef id
	width: number, -- current arena size in studs
	depth: number,
	revivesLeft: number, -- -1 = unlimited
	-- Filled when phase is Completed or Failed.
	summary: RunSummary?,
}

export type RunSummary = {
	seconds: number,
	kills: number,
	deaths: number,
	gold: number,
	xp: number,
	itemsFound: number,
	itemsSalvaged: number,
}

export type ProfileSync = {
	profile: Types.PlayerProfile, -- Profile.clientView
	stats: Types.StatBlock, -- computed stats of the active character
	xpToNext: number,
}

export type NotifyKind = "Info" | "Warning" | "Loot"

return {}
