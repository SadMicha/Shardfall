--!strict
-- Internal state of the run simulation (Sim modules and tests only). The
-- public contract (events, snapshot, options) is in Sim/SimTypes.

local Rng = require("../Logic/Rng")
local SimTypes = require("./SimTypes")
local Types = require("../Types")

type RunState = SimTypes.RunState
type Team = SimTypes.Team
type TelegraphShape = SimTypes.TelegraphShape
type SimEvent = SimTypes.SimEvent

----------------------------------------------------------------------
-- Internal state
----------------------------------------------------------------------

-- Remaining seconds per status (0 = inactive) plus magnitudes.
export type StatusSet = {
	chill: number,
	chillMag: number,
	freeze: number,
	burn: number,
	burnDps: number,
	burnSource: number, -- player id (0 = none)
	poison: number,
	poisonDps: number,
	poisonSource: number,
	shock: number,
	shockMag: number,
	dotTimer: number,
}

-- Everything needed to resolve one hit of a player skill.
export type HitSpec = {
	owner: number, -- player id
	skill: string,
	castId: number,
	damageType: Types.DamageType,
	min: number, -- base roll range, already scaled by skill level
	max: number,
	flat: number, -- SpellDamageFlat
	mult: number, -- 1 + (DamagePct + element pct) / 100
	critChance: number, -- 0..1
	critMult: number,
	scale: number, -- echo / split / chain / linger multiplier
	status: Types.StatusApply?,
	split: boolean, -- runes still active on this spec
	echo: boolean,
	linger: boolean,
	siphon: boolean,
}

-- One enemy hit (telegraph or projectile) against players.
export type EnemyHit = {
	source: number, -- enemy id, 0 = none
	min: number, -- scaled damage range
	max: number,
	damageType: Types.DamageType,
	status: Types.StatusApply?,
	extraStatus: Types.StatusApply?, -- Frostbound chill
	eliteOrBoss: boolean,
}

export type SlotState = {
	skill: string, -- SkillDef id this timer belongs to ("" = empty)
	charges: number,
	maxCharges: number,
	timer: number, -- seconds until the next charge (only while below max)
}

export type PotionState = {
	def: Types.PotionDef?,
	threshold: number,
	charges: number,
	active: number, -- seconds of effect left
	healthRate: number, -- per second while active
	manaRate: number,
}

export type PlayerState = {
	id: number,
	character: Types.CharacterData,
	classDef: Types.ClassDef,
	settings: Types.PlayerSettings,
	stats: Types.StatBlock,
	maxHealth: number,
	maxMana: number,
	moveSpeed: number, -- before chill
	x: number,
	y: number,
	aimX: number,
	aimY: number,
	health: number,
	mana: number,
	dead: boolean,
	reviveTimer: number, -- seconds to revive, -1 = none pending
	moveBudget: number,
	dashAllowance: number,
	dashTimer: number,
	invulnerable: number,
	slots: { SlotState },
	dash: SlotState,
	basicTimer: number,
	potions: { PotionState },
	hitByEliteOrBoss: boolean, -- potion trigger flags, cleared every step
	elementalHit: boolean,
	statuses: StatusSet,
	nextInventoryFull: number, -- sim time
	kills: number,
	deaths: number,
}

export type EnemyLife = "Dormant" | "Active" | "Dead"

export type TelegraphState = {
	id: number,
	source: number, -- enemy id, 0 = independent
	owner: EnemyState?, -- the attacker while it winds up (nil for independent blasts)
	attack: string,
	shape: TelegraphShape,
	x: number,
	y: number,
	dirX: number,
	dirY: number,
	radius: number,
	length: number,
	timer: number,
	duration: number,
	hit: EnemyHit,
	projectileSpeed: number,
	projectileCount: number,
	spreadDegrees: number,
	done: boolean,
}

export type EnemyState = {
	id: number,
	def: Types.EnemyDef,
	pack: number,
	x: number,
	y: number,
	radius: number,
	maxHealth: number,
	health: number,
	damageMult: number,
	moveSpeed: number,
	attackSpeed: number, -- cooldown divisor
	damageReduction: number, -- fraction
	elite: boolean,
	mods: { string },
	extraStatus: Types.StatusApply?,
	volatile: Types.EliteModDef?,
	life: EnemyLife,
	cooldowns: { number }, -- per attack index
	attackIndex: number, -- boss pattern cursor
	gap: number, -- boss: time until the next attack may start
	phase: number,
	telegraph: TelegraphState?, -- windup in progress
	chargeTimer: number,
	chargeVx: number,
	chargeVy: number,
	statuses: StatusSet,
	vx: number, -- scratch: velocity this step
	vy: number,
}

export type PackState = {
	x: number,
	y: number,
	radius: number, -- aggro radius
	members: { EnemyState },
	aggroed: boolean,
}

export type ProjectileState = {
	id: number,
	team: Team,
	kind: string,
	owner: number, -- player id or enemy id
	x: number,
	y: number,
	dx: number,
	dy: number,
	speed: number,
	radius: number,
	travelled: number,
	range: number,
	pierce: number,
	chain: number,
	canSplit: boolean,
	primary: boolean, -- spawned by the cast itself (not a fork / chain jump)
	lingered: boolean,
	hits: { [number]: boolean }, -- enemy ids already hit
	spec: HitSpec?, -- team Player
	enemyHit: EnemyHit?, -- team Enemy
	done: boolean,
}

export type AreaState = {
	id: number,
	kind: string,
	owner: number,
	castId: number,
	x: number,
	y: number,
	radius: number,
	delay: number, -- seconds until the first hit
	remaining: number, -- seconds of ticking after the first hit
	tickInterval: number,
	tickTimer: number,
	spec: HitSpec,
	done: boolean,
}

export type DropState = {
	id: number,
	owner: number,
	item: Types.ItemInstance,
	x: number,
	y: number,
	done: boolean,
}

export type PendingCast = {
	time: number,
	player: number,
	slot: number,
	skill: Types.SkillDef,
	spec: HitSpec,
	aimX: number,
	aimY: number,
	targetX: number, -- GroundArea target point
	targetY: number,
}

export type KillRecord = { enemy: EnemyState, rewards: boolean }

export type MemberPlan = { def: string, x: number, y: number, mods: { string } }
export type PackPlan = { x: number, y: number, members: { MemberPlan } }
export type ArenaPlan = { def: Types.ArenaDef, packs: { PackPlan } }

export type State = {
	runDef: Types.RunDef,
	mintUid: () -> string,
	plan: { ArenaPlan },
	arenaIndex: number,
	arena: Types.ArenaDef,
	runState: RunState,
	time: number,
	tick: number,
	nextId: number,
	revivesLeft: number, -- -1 = unlimited
	portalOpen: boolean,
	portalX: number,
	portalY: number,
	cleared: boolean,
	aiRng: Rng.Rng,
	combatRng: Rng.Rng,
	lootRng: Rng.Rng,
	players: { [number]: PlayerState },
	playerList: { PlayerState }, -- join order; all iteration uses this
	enemies: { EnemyState }, -- living enemies of the current arena
	packs: { PackState },
	activeCount: number,
	projectiles: { ProjectileState },
	areas: { AreaState },
	telegraphs: { TelegraphState },
	drops: { DropState },
	pending: { PendingCast },
	kills: { KillRecord },
	events: { SimEvent },
	totalKills: number,
}

return {}
