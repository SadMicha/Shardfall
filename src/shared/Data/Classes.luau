--!strict
local Types = require("../Types")

local defs: { [string]: Types.ClassDef } = {
	Arcanist = {
		id = "Arcanist",
		name = "Arcanist",
		color = 0x4FD8FF, -- Frost cyan
		baseStats = {
			MaxHealth = 120,
			MaxMana = 100,
			HealthRegen = 1,
			ManaRegen = 6,
			Armor = 0,
			MoveSpeedPct = 0,
			CritChancePct = 5,
			CritDamagePct = 0,
		},
		statsPerLevel = {
			MaxHealth = 12,
			MaxMana = 6,
			ManaRegen = 0.2,
			Armor = 2,
			SpellDamageFlat = 0.5,
		},
		basicAttack = "ArcaneBolt",
		dashSkill = "Blink",
		starterSkills = { "Frostbolt", "FrostNova" },
		starterWeapon = "ApprenticeWand",
	},
}

return table.freeze(defs)
