--!strict
local Types = require("../Types")

local defs: { [string]: Types.PotionDef } = {
	Life = {
		id = "Life",
		name = "Life Potion",
		description = "Restores health over a few seconds when your health runs low.",
		color = 0xE0443E,
		trigger = "HealthBelow",
		defaultThreshold = 0.5,
		maxCharges = 60,
		chargesPerUse = 30,
		chargesPerKill = 3,
		duration = 3,
		restoreHealthPct = 0.35,
		restoreManaPct = 0,
	},
	Mana = {
		id = "Mana",
		name = "Mana Potion",
		description = "Restores mana when it runs low.",
		color = 0x3E7BE0,
		trigger = "ManaBelow",
		defaultThreshold = 0.3,
		maxCharges = 60,
		chargesPerUse = 30,
		chargesPerKill = 3,
		duration = 2,
		restoreHealthPct = 0,
		restoreManaPct = 0.5,
	},
}

return table.freeze(defs)
