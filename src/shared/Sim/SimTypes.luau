--!strict
-- Types of the run simulation (src/shared/Sim).
--
-- PUBLIC (server glue + client renderer): WorldOptions, PlayerInfo, RunState,
-- the SimEvent tagged union and Snapshot. Coordinates are plain numbers:
-- x = 0..arena.width (sideways), y = 0..arena.depth (walkable depth band).
-- Every event has `kind` and `to`: when `to` is set only that player (id as
-- passed to World:addPlayer) may receive the event; nil = broadcast.
--
-- INTERNAL (Sim modules and tests only): see Sim/StateTypes.

local Types = require("../Types")

----------------------------------------------------------------------
-- Public: setup
----------------------------------------------------------------------

export type WorldOptions = {
	runDef: Types.RunDef,
	seed: number,
	mintUid: () -> string, -- unique item uids for drops
}

export type PlayerInfo = {
	character: Types.CharacterData, -- mutated by the sim: xp, level, inventory only
	classDef: Types.ClassDef,
	settings: Types.PlayerSettings,
}

export type RunState = "Running" | "Completed" | "Failed"
export type TargetKind = "Enemy" | "Player"
export type Team = "Player" | "Enemy"
export type TelegraphShape = Types.EnemyAttackShape -- "Circle" | "Line" | "Projectile"

----------------------------------------------------------------------
-- Public: events
----------------------------------------------------------------------

-- A player used a skill. slot 0 = automatic basic attack, 1..4 = skill bar,
-- 5 = dash. (x, y) = caster position, (aimX, aimY) = unit direction.
-- echo = this is the delayed repeat of an Echo rune (no cost was paid).
export type CastEvent = {
	kind: "Cast",
	to: number?,
	player: number,
	slot: number,
	skill: string,
	x: number,
	y: number,
	aimX: number,
	aimY: number,
	echo: boolean,
}

-- A projectile left (x, y) along unit (dx, dy) at `speed` for at most `range`
-- studs. It flies straight until ProjectileEnd; the client can draw it from
-- this event alone. kind = SkillDef id (team Player) or EnemyAttack id (team Enemy).
export type ProjectileSpawnEvent = {
	kind: "ProjectileSpawn",
	to: number?,
	id: number,
	projectile: string,
	team: Team,
	x: number,
	y: number,
	dx: number,
	dy: number,
	speed: number,
	range: number,
}

-- The projectile stopped at (x, y) (hit, max range, or left the arena).
export type ProjectileEndEvent = {
	kind: "ProjectileEnd",
	to: number?,
	id: number,
	x: number,
	y: number,
}

-- Damage dealt. amount is an integer >= 1 after mitigation. source = player id
-- for damage dealt by a player (nil for enemy damage). dot = burn/poison tick.
export type HitEvent = {
	kind: "Hit",
	to: number?,
	targetKind: TargetKind,
	target: number,
	amount: number,
	crit: boolean,
	damageType: Types.DamageType,
	killed: boolean,
	dot: boolean,
	source: number?,
}

-- An enemy died at (x, y). selfDestruct = an Exploder detonated (no rewards).
export type DeathEvent = {
	kind: "Death",
	to: number?,
	enemy: number,
	def: string,
	x: number,
	y: number,
	elite: boolean,
	boss: boolean,
	selfDestruct: boolean,
}

export type StatusAppliedEvent = {
	kind: "StatusApplied",
	to: number?,
	targetKind: TargetKind,
	target: number,
	status: Types.StatusKind,
	duration: number,
}

-- An enemy attack started its windup: draw a red marker for `duration`.
-- Circle: centre (x, y), radius. Line: from (x, y) along (dirX, dirY) for
-- `length`, half-width `radius`. Projectile: projectiles will leave (x, y)
-- along (dirX, dirY), `length` = their range. source = enemy id (0 = none,
-- e.g. a Volatile elite's death blast); attack = EnemyAttack id or "Volatile".
export type TelegraphEvent = {
	kind: "Telegraph",
	to: number?,
	id: number,
	source: number,
	attack: string,
	shape: TelegraphShape,
	x: number,
	y: number,
	dirX: number,
	dirY: number,
	radius: number,
	length: number,
	duration: number,
}

-- The marker is gone: resolved (damage dealt) or cancelled (the source was
-- frozen or killed during the windup).
export type TelegraphEndEvent =
	{ kind: "TelegraphEnd", to: number?, id: number, cancelled: boolean }

-- A player ground area appeared. kind = SkillDef id or "Linger". It deals its
-- first hit after `delay`, then ticks until `delay + duration` (0 = single hit).
export type AreaSpawnEvent = {
	kind: "AreaSpawn",
	to: number?,
	id: number,
	area: string,
	owner: number,
	x: number,
	y: number,
	radius: number,
	delay: number,
	duration: number,
}

export type AreaEndEvent = { kind: "AreaEnd", to: number?, id: number }

export type DashEvent = {
	kind: "Dash",
	to: number?,
	player: number,
	dirX: number,
	dirY: number,
	distance: number,
}

export type PotionUsedEvent = {
	kind: "PotionUsed",
	to: number?,
	player: number,
	slot: number,
	potion: string,
	duration: number,
}

-- reviveIn = seconds until the revive, -1 = no revive left.
export type PlayerDiedEvent = {
	kind: "PlayerDied",
	to: number?,
	player: number,
	x: number,
	y: number,
	reviveIn: number,
}

export type PlayerRevivedEvent = {
	kind: "PlayerRevived",
	to: number?,
	player: number,
	x: number,
	y: number,
}

export type LevelUpEvent = { kind: "LevelUp", to: number?, player: number, level: number }

-- Private. xp = progress inside `level` after the gain.
export type XpGainedEvent = {
	kind: "XpGained",
	to: number?,
	amount: number,
	xp: number,
	level: number,
}

-- Private: a ground drop only its owner sees. Drops are not in the snapshot.
export type DropSpawnedEvent = {
	kind: "DropSpawned",
	to: number?,
	drop: number,
	x: number,
	y: number,
	uid: string,
	base: string,
	rarity: Types.Rarity,
}

-- Private: the drop went into the inventory (already added to CharacterData).
export type ItemPickedUpEvent = {
	kind: "ItemPickedUp",
	to: number?,
	drop: number,
	item: Types.ItemInstance,
}

-- Private: a Common drop was auto-salvaged; the server credits `dust`.
export type SalvagedEvent =
	{ kind: "Salvaged", to: number?, drop: number, uid: string, dust: number }

-- Private: the server credits `amount` gold to the profile.
export type GoldEvent = { kind: "Gold", to: number?, amount: number }

export type InventoryFullEvent = { kind: "InventoryFull", to: number? }

-- Private: the server rejected a reported position (or teleported the
-- player); the client must snap to (x, y).
export type CorrectionEvent = { kind: "Correction", to: number?, x: number, y: number }

-- An elite woke up; mods = EliteModDef ids (for its name plate).
export type EliteActivatedEvent = {
	kind: "EliteActivated",
	to: number?,
	enemy: number,
	mods: { string },
}

export type BossPhaseEvent = { kind: "BossPhase", to: number?, enemy: number, phase: number }

-- Every enemy of the arena is dead; the portal opened at (portalX, portalY).
export type ArenaClearedEvent = {
	kind: "ArenaCleared",
	to: number?,
	index: number,
	portalX: number,
	portalY: number,
}

-- The party moved to arena `index` (1-based; the last one is the boss room).
-- Clients drop all drops, areas, projectiles and telegraphs of the old arena.
export type ArenaChangedEvent = {
	kind: "ArenaChanged",
	to: number?,
	index: number,
	arenaId: string,
	width: number,
	depth: number,
}

export type RunCompletedEvent = { kind: "RunCompleted", to: number? }
export type RunFailedEvent = { kind: "RunFailed", to: number? }

export type SimEvent =
	CastEvent
	| ProjectileSpawnEvent
	| ProjectileEndEvent
	| HitEvent
	| DeathEvent
	| StatusAppliedEvent
	| TelegraphEvent
	| TelegraphEndEvent
	| AreaSpawnEvent
	| AreaEndEvent
	| DashEvent
	| PotionUsedEvent
	| PlayerDiedEvent
	| PlayerRevivedEvent
	| LevelUpEvent
	| XpGainedEvent
	| DropSpawnedEvent
	| ItemPickedUpEvent
	| SalvagedEvent
	| GoldEvent
	| InventoryFullEvent
	| CorrectionEvent
	| EliteActivatedEvent
	| BossPhaseEvent
	| ArenaClearedEvent
	| ArenaChangedEvent
	| RunCompletedEvent
	| RunFailedEvent

----------------------------------------------------------------------
-- Public: snapshot (drawable state; drops are NOT included)
----------------------------------------------------------------------

export type SnapshotPlayer = {
	id: number,
	x: number,
	y: number,
	aimX: number, -- unit facing
	aimY: number,
	health: number, -- integers
	maxHealth: number,
	mana: number,
	maxMana: number,
	level: number,
	dead: boolean,
	dashing: boolean,
	frozen: boolean,
	chilled: boolean,
	dashCharges: number,
	potionCharges: { number }, -- per potion slot (0 for an empty slot)
	potionActive: { boolean },
	cooldowns: { number }, -- seconds until slot 1..4 can be used again (0 = ready)
}

export type SnapshotEnemy = {
	id: number,
	def: string, -- EnemyDef id
	x: number,
	y: number,
	health: number, -- fraction 0..1
	elite: boolean,
	windingUp: boolean,
	frozen: boolean,
	chilled: boolean,
	dormant: boolean,
}

export type SnapshotProjectile = {
	id: number,
	kind: string, -- SkillDef id or EnemyAttack id
	team: Team,
	x: number,
	y: number,
	dx: number,
	dy: number,
}

export type SnapshotArea = {
	id: number,
	kind: string, -- SkillDef id or "Linger"
	x: number,
	y: number,
	radius: number,
	active: boolean, -- false while waiting for its delay
}

export type SnapshotTelegraph = {
	id: number,
	shape: TelegraphShape,
	x: number,
	y: number,
	dirX: number,
	dirY: number,
	radius: number,
	length: number,
	remaining: number, -- seconds until it resolves
}

export type Snapshot = {
	tick: number,
	arenaIndex: number,
	portalOpen: boolean,
	portalX: number,
	portalY: number,
	players: { SnapshotPlayer },
	enemies: { SnapshotEnemy },
	projectiles: { SnapshotProjectile },
	areas: { SnapshotArea },
	telegraphs: { SnapshotTelegraph },
}

return {}
