--!strict
-- Shared contracts: everything that crosses a module boundary between data
-- tables, pure logic, the simulation, persistence and the network lives here.
-- Simulation-internal types (entities, events, snapshots) live in Sim/SimTypes.

----------------------------------------------------------------------
-- Basics
----------------------------------------------------------------------

export type DamageType = "Physical" | "Fire" | "Cold" | "Lightning" | "Poison" | "Void"

-- Legendary and Ancient exist in the type so saved data never needs a
-- migration when they arrive; the vertical slice only drops the first three.
export type Rarity = "Common" | "Magic" | "Rare" | "Legendary" | "Ancient"

-- What an item base is.
export type ItemKind =
	"Weapon"
	| "OffHand"
	| "Helmet"
	| "Chest"
	| "Gloves"
	| "Boots"
	| "Amulet"
	| "Ring"

-- Where an item is worn. A "Ring" base fits Ring1 or Ring2.
export type GearSlot =
	"Weapon"
	| "OffHand"
	| "Helmet"
	| "Chest"
	| "Gloves"
	| "Boots"
	| "Amulet"
	| "Ring1"
	| "Ring2"

-- Every stat a character can have. "Pct" stats are additive percentages
-- (10 = +10%); resistances are percentages capped by Config.RESISTANCE_CAP.
export type StatId =
	"MaxHealth"
	| "MaxMana"
	| "HealthRegen" -- per second
	| "ManaRegen" -- per second
	| "Armor"
	| "MoveSpeedPct"
	| "AttackSpeedPct" -- basic attack rate
	| "CooldownRecoveryPct"
	| "SpellDamageFlat" -- added to every skill hit before multipliers
	| "DamagePct" -- all damage
	| "FireDamagePct"
	| "ColdDamagePct"
	| "LightningDamagePct"
	| "CritChancePct"
	| "CritDamagePct" -- bonus on top of the base crit multiplier
	| "FireResPct"
	| "ColdResPct"
	| "LightningResPct"
	| "PoisonResPct"
	| "PotionChargesPct" -- charges gained from kills

export type StatBlock = { [StatId]: number }

export type Range = { min: number, max: number }

----------------------------------------------------------------------
-- Static data definitions (src/shared/Data)
----------------------------------------------------------------------

export type ClassDef = {
	id: string,
	name: string,
	color: number, -- 0xRRGGBB (plain number so data loads outside Roblox)
	baseStats: StatBlock,
	statsPerLevel: StatBlock,
	basicAttack: string, -- SkillDef id; fired automatically
	dashSkill: string, -- SkillDef id of the dash
	starterSkills: { string }, -- SkillDef ids owned at level 1
	starterWeapon: string, -- ItemBaseDef id
}

export type SkillDelivery =
	"Projectile" -- travels along the aim direction
	| "Nova" -- instant circle around the caster
	| "GroundArea" -- circle at a target point, optionally delayed / lingering
	| "Dash" -- moves the caster; no damage unless `damage` is set

export type StatusKind = "Chill" | "Freeze" | "Burn" | "Shock" | "Poison"

export type StatusApply = {
	kind: StatusKind,
	chance: number, -- 0..1
	duration: number, -- seconds
	magnitude: number, -- Chill: slow fraction; Burn/Poison: fraction of hit per second; Shock: extra damage taken fraction
}

export type SkillDef = {
	id: string,
	name: string,
	description: string,
	class: string, -- ClassDef id
	delivery: SkillDelivery,
	damageType: DamageType,
	damage: Range?, -- base hit at skill level 1; nil for pure utility
	damagePerLevel: number, -- fraction added per skill level above 1
	manaCost: number,
	cooldown: number, -- seconds; for basic attacks, seconds between attacks
	charges: number, -- 1 for normal skills, 2 for the dash
	range: number, -- max cast / travel distance in studs (for Dash: the dash distance)
	radius: number, -- projectile hit radius or area radius
	-- Projectile only
	projectileSpeed: number?,
	projectileCount: number?,
	spreadDegrees: number?,
	pierce: number?, -- extra enemies a projectile passes through
	chain: number?, -- extra enemies it jumps to (falloff per jump: Config.CHAIN_DAMAGE_FALLOFF)
	-- GroundArea only
	delay: number?, -- seconds before the first hit
	duration: number?, -- seconds the area persists (0 = single hit)
	tickInterval: number?,
	status: StatusApply?,
	runeSockets: number, -- max sockets (0 for basic attack and dash)
}

export type RuneDef = {
	id: string,
	name: string,
	description: string,
	-- Deliveries the rune can be socketed into. Behaviour is implemented in
	-- the simulation, keyed by `id`; `params` holds its tunable numbers.
	appliesTo: { SkillDelivery },
	params: { [string]: number },
}

export type EnemyBehavior =
	"Melee" -- walks up and swings
	| "Ranged" -- keeps distance, fires projectiles
	| "Charger" -- telegraphed line dash
	| "Exploder" -- runs in and detonates
	| "Caster" -- drops telegraphed ground areas on the player
	| "Boss" -- scripted pattern, see EnemyDef.bossPattern

export type EnemyAttackShape = "Circle" | "Line" | "Projectile"

export type EnemyAttack = {
	id: string,
	damage: Range, -- at area level 1
	damageType: DamageType,
	shape: EnemyAttackShape,
	range: number, -- how close the enemy must be to start it
	radius: number, -- circle radius / line half-width / projectile radius
	length: number?, -- Line only
	projectileSpeed: number?, -- Projectile only
	projectileCount: number?,
	spreadDegrees: number?,
	windup: number, -- seconds the red marker shows before damage (0 = untelegraphed light hit)
	cooldown: number,
	status: StatusApply?,
}

export type EnemyDef = {
	id: string,
	name: string,
	family: string,
	behavior: EnemyBehavior,
	maxHealth: number, -- at area level 1
	moveSpeed: number, -- studs per second
	radius: number, -- collision / hit radius
	xp: number, -- at area level 1
	packSize: Range, -- how many spawn together
	attacks: { EnemyAttack },
	resist: { [DamageType]: number }?, -- percentage
	isBoss: boolean,
	-- Boss only: attack ids used per health phase, first phase first. A phase is
	-- active while health fraction (0..1) is above `healthAbove`; thresholds
	-- descend and the last one is 0.
	bossPattern: { { healthAbove: number, attacks: { string } } }?,
}

export type EliteModDef = {
	id: string,
	name: string,
	description: string,
	healthMult: number,
	damageMult: number,
	params: { [string]: number },
}

export type ItemBaseDef = {
	id: string,
	name: string,
	kind: ItemKind,
	class: string?, -- ClassDef id the base suits; nil = any class
	minLevel: number,
	implicit: StatBlock?, -- always present, not an affix
}

export type AffixTier = { minLevel: number, min: number, max: number }

export type AffixDef = {
	id: string,
	name: string,
	stat: StatId,
	kind: "Prefix" | "Suffix",
	kinds: { ItemKind }, -- bases it can roll on
	weight: number,
	integer: boolean, -- round rolled values
	tiers: { AffixTier }, -- 6 tiers, tier 1 = weakest, gated by item level
}

export type RarityDef = {
	id: Rarity,
	order: number, -- 1 = Common
	affixes: Range,
	dropWeight: number, -- 0 = does not drop yet
	color: number, -- 0xRRGGBB (plain number so data loads outside Roblox)
	stability: number, -- starting crafting Stability
	salvageDust: number,
}

export type PotionTrigger =
	"HealthBelow" -- threshold = fraction of max health
	| "ManaBelow" -- threshold = fraction of max mana
	| "ChargesFull"
	| "HitByEliteOrBoss"
	| "ElementalDamageTaken"
	| "EliteOrBossNearby"

export type PotionDef = {
	id: string,
	name: string,
	description: string,
	color: number, -- 0xRRGGBB (plain number so data loads outside Roblox)
	trigger: PotionTrigger,
	defaultThreshold: number,
	maxCharges: number,
	chargesPerUse: number,
	chargesPerKill: number,
	duration: number, -- seconds the effect lasts
	restoreHealthPct: number, -- of max, spread over duration
	restoreManaPct: number,
	stats: StatBlock?, -- temporary stats while active
}

export type ArenaDef = {
	id: string,
	biome: string,
	name: string,
	width: number, -- studs, x from 0..width
	depth: number, -- studs, walkable band y from 0..depth
	packs: Range, -- number of packs spawned
	enemyPool: { { enemy: string, weight: number } },
	isBossRoom: boolean,
	boss: string?, -- EnemyDef id
}

export type RunDef = {
	id: string,
	name: string,
	biome: string,
	areaLevel: number,
	arenas: Range, -- arenas before the boss room
	arenaPool: { string }, -- ArenaDef ids (non-boss)
	bossArena: string,
	eliteChancePerArena: number,
	revives: number, -- -1 = unlimited (campaign)
}

----------------------------------------------------------------------
-- Items (rolled, saved, sent over the network)
----------------------------------------------------------------------

export type AffixRoll = {
	id: string, -- AffixDef id
	tier: number,
	value: number,
}

-- Compact on purpose: a base, an item level, affix ids and their rolls.
export type ItemInstance = {
	uid: string, -- unique per item, minted by the server
	base: string, -- ItemBaseDef id
	ilvl: number,
	rarity: Rarity,
	affixes: { AffixRoll },
	stability: number,
}

----------------------------------------------------------------------
-- Saved profile
----------------------------------------------------------------------

export type SkillLoadout = {
	skill: string, -- SkillDef id, "" = empty slot
	level: number,
	runes: { string }, -- RuneDef ids
}

export type PotionLoadout = {
	potion: string, -- PotionDef id, "" = empty slot
	threshold: number,
}

export type LootFilter = "All" | "MagicUp" | "RareUp" | "UpgradesOnly"

export type CharacterData = {
	class: string,
	level: number,
	xp: number, -- progress inside the current level (see Logic/Leveling)
	equipment: { [GearSlot]: ItemInstance },
	inventory: { ItemInstance },
	skills: { SkillLoadout }, -- exactly Config.SKILL_SLOTS entries
	ownedSkills: { string },
	ownedRunes: { [string]: number }, -- RuneDef id -> count
	potions: { PotionLoadout }, -- exactly Config.POTION_SLOTS entries
}

export type PlayerSettings = {
	lootFilter: LootFilter,
	autoSalvageCommon: boolean,
	effectsQuality: number, -- 1 low .. 3 high
}

export type PlayerProfile = {
	version: number,
	gold: number,
	shardDust: number,
	characters: { CharacterData },
	activeCharacter: number, -- index into characters
	settings: PlayerSettings,
	stats: { runsCompleted: number, kills: number, deaths: number },
}

return {}
