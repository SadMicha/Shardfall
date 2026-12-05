--!strict
-- Tunable gameplay values. NOTE: replicated to clients — nothing secret here,
-- and the server never trusts a client-reported value from this file.

return table.freeze({
	-- Simulation
	SIM_HZ = 20, -- server simulation steps per second
	SNAPSHOT_HZ = 10, -- world snapshots sent to clients per second
	MAX_ACTIVE_ENEMIES = 60, -- per arena (concept target)
	MAX_PARTY_SIZE = 4,

	-- Character
	MAX_LEVEL = 60,
	SKILL_SLOTS = 4,
	POTION_SLOTS = 2,
	POTION_SLOT_LEVELS = table.freeze({ 1, 10 }),
	SKILL_SLOT_LEVELS = table.freeze({ 1, 1, 4, 8 }), -- two slots from the start, matching the two starter skills
	INVENTORY_SIZE = 40,
	PLAYER_RADIUS = 1.5,
	BASE_MOVE_SPEED = 16, -- studs per second
	BASIC_ATTACK_RANGE = 28,
	PICKUP_RADIUS = 6,
	DASH_CHARGES = 2,

	-- Combat
	BASE_CRIT_MULTIPLIER = 1.5,
	CHAIN_DAMAGE_FALLOFF = 0.2, -- damage lost per chain jump
	RESISTANCE_CAP = 75,
	ARMOR_CONSTANT = 200, -- physical reduction = armor / (armor + constant * areaLevel)
	ENEMY_HEALTH_PER_LEVEL = 0.18, -- compound growth per area level
	ENEMY_DAMAGE_PER_LEVEL = 0.12,
	PARTY_HEALTH_PER_EXTRA_PLAYER = 0.6,
	PARTY_QUANTITY_PER_EXTRA_PLAYER = 0.1,
	ELITE_MODS = table.freeze({ min = 1, max = 2 }),

	-- Loot
	CLASS_BIAS = 0.7, -- share of drops that suit the current class
	AFFIX_TIERS = 6,

	-- Movement validation (server)
	MOVE_TOLERANCE = 1.35, -- allowed speed factor before a position is rejected
	INPUT_HZ = 20, -- client position/aim reports per second

	-- Persistence
	PROFILE_VERSION = 1,
	AUTOSAVE_INTERVAL = 60,
	DATASTORE_NAME = "ShardfallProfiles_v1",
})
