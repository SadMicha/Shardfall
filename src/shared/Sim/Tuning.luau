--!strict
-- Simulation tunables that are not in Config.luau (the lead owns Config).
-- Distances are studs, times are seconds. Candidates to move into Config.

return table.freeze({
	-- World layout
	SPAWN_X = 5, -- x where the party enters an arena
	SPAWN_SPREAD = 3, -- y distance between party members at the entrance
	PORTAL_INSET = 5, -- portal x = arena width - inset, y = depth / 2
	PORTAL_RADIUS = 4, -- a living player inside this radius takes the party through

	-- Run generation / packs
	PACK_START_FRACTION = 0.3, -- first pack no closer than this share of the width ...
	PACK_START_MIN = 36, -- ... and no closer than this x (outside the entrance aggro)
	PACK_END_INSET = 14, -- last pack at most width - inset
	PACK_JITTER = 5, -- random x offset of a pack centre
	PACK_SPREAD_BASE = 2.5, -- member scatter radius = base + perSqrt * sqrt(size)
	PACK_SPREAD_PER_SQRT = 1.4,
	AGGRO_RADIUS = 26, -- a player this close to a dormant pack centre wakes it
	BOSS_AGGRO_RADIUS = 45,
	BOSS_X_FRACTION = 0.7, -- boss spawn x as share of the arena width

	-- Elites (on top of their EliteModDef multipliers)
	ELITE_HEALTH_MULT = 2.5,
	ELITE_DAMAGE_MULT = 1.25,
	ELITE_XP_MULT = 3,

	-- Player
	MOVE_BUDGET_WINDOW = 0.5, -- seconds of movement a client may bank (jitter allowance)
	POSITION_EPSILON = 0.05, -- distance treated as "did not move"
	DASH_WINDOW = 0.4, -- seconds the dash movement allowance lasts
	DASH_ALLOWANCE_MULT = 1.15, -- allowance = dash range * this
	DASH_INVULNERABLE = 0.3, -- seconds of invulnerability after a dash starts
	REVIVE_DELAY = 4,
	INVENTORY_FULL_INTERVAL = 5, -- min seconds between InventoryFull events per player
	ELITE_NEARBY_RADIUS = 25, -- EliteOrBossNearby potion trigger
	POTION_ACTIVE_EPSILON = 1e-6,

	-- Statuses
	DOT_TICK = 0.5, -- burn / poison damage interval
	BOSS_FREEZE_CHILL = 0.5, -- slow applied instead of a freeze on bosses

	-- Skills
	CHAIN_RANGE = 16, -- max jump distance of a chaining projectile
	SPLIT_SPREAD_DEGREES = 60, -- fan of the Split rune forks
	SPLIT_RANGE = 16, -- travel distance of a fork
	LINGER_MERGE_FRACTION = 0.75, -- skip a Linger area this close (x radius) to one of the same cast
	PROJECTILE_SPAWN_OFFSET = 1, -- projectiles start this far in front of the caster

	-- Enemies
	SEPARATION_PADDING = 0.4,
	SEPARATION_WEIGHT = 1.6,
	KEEP_DISTANCE_MIN = 0.55, -- Ranged / Caster preferred band, share of attack range
	KEEP_DISTANCE_MAX = 0.85,
	CHARGE_DURATION = 0.25, -- seconds a Charger takes to travel its line
	BOSS_ATTACK_GAP = 1.0, -- min seconds between two boss attacks
	ENEMY_PROJECTILE_RANGE_MULT = 1.3, -- enemy projectiles fly attack.range * this
	DROP_SCATTER = 2.5, -- drops land this far around the kill
})
