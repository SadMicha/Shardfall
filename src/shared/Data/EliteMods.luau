--!strict
local Types = require("../Types")

local defs: { [string]: Types.EliteModDef } = {
	Volatile = {
		id = "Volatile",
		name = "Volatile",
		description = "Explodes on death after a short delay.",
		healthMult = 1,
		damageMult = 1,
		params = { radius = 8, damagePctOfMaxHealth = 0.2, delay = 1 },
	},
	Hasted = {
		id = "Hasted",
		name = "Hasted",
		description = "Moves and attacks faster.",
		healthMult = 1,
		damageMult = 1,
		params = { moveSpeedMult = 1.4, attackSpeedMult = 1.3 },
	},
	Armored = {
		id = "Armored",
		name = "Armored",
		description = "Takes much less damage but is slower.",
		healthMult = 1.5,
		damageMult = 1,
		params = { damageReductionPct = 30, moveSpeedMult = 0.85 },
	},
	Frostbound = {
		id = "Frostbound",
		name = "Frostbound",
		description = "Its hits chill you.",
		healthMult = 1.2,
		damageMult = 1.1,
		params = { chillChance = 1, chillDuration = 2, chillMagnitude = 0.3 },
	},
}

return table.freeze(defs)
