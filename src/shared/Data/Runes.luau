--!strict
local Types = require("../Types")

local defs: { [string]: Types.RuneDef } = {
	Split = {
		id = "Split",
		name = "Split",
		description = "Projectiles fork into 3 on their first hit, each for 60% damage.",
		appliesTo = { "Projectile" },
		params = { count = 3, damageMult = 0.6 },
	},
	Echo = {
		id = "Echo",
		name = "Echo",
		description = "The skill repeats once after a short delay at 60% damage.",
		appliesTo = { "Projectile", "Nova", "GroundArea" },
		params = { delay = 0.4, damageMult = 0.6 },
	},
	Linger = {
		id = "Linger",
		name = "Linger",
		description = "Leaves a damaging area on the ground where the skill hit.",
		appliesTo = { "Projectile", "Nova" },
		params = { duration = 3, radius = 6, damageMult = 0.25, tickInterval = 0.5 },
	},
	Siphon = {
		id = "Siphon",
		name = "Siphon",
		description = "Hits restore health and mana.",
		appliesTo = { "Projectile", "Nova", "GroundArea" },
		params = { healthPctOfDamage = 0.04, manaOnHit = 2 },
	},
}

return table.freeze(defs)
