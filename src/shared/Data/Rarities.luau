--!strict
-- Item rarities. The vertical slice drops Common, Magic and Rare only;
-- Legendary and Ancient exist so saved data never needs a migration.

local Types = require("../Types")

local defs: { [string]: Types.RarityDef } = {
	Common = {
		id = "Common",
		order = 1,
		affixes = { min = 0, max = 0 },
		dropWeight = 64,
		color = 0xD8D2C4,
		stability = 24,
		salvageDust = 1,
	},
	Magic = {
		id = "Magic",
		order = 2,
		affixes = { min = 1, max = 2 },
		dropWeight = 28,
		color = 0x4F8FFF,
		stability = 20,
		salvageDust = 3,
	},
	Rare = {
		id = "Rare",
		order = 3,
		affixes = { min = 3, max = 4 },
		dropWeight = 8,
		color = 0xF2C94C,
		stability = 16,
		salvageDust = 8,
	},
	Legendary = {
		id = "Legendary",
		order = 4,
		affixes = { min = 4, max = 4 }, -- plus one unique power (later phase)
		dropWeight = 0,
		color = 0xFF8A2B,
		stability = 12,
		salvageDust = 25,
	},
	Ancient = {
		id = "Ancient",
		order = 5,
		affixes = { min = 4, max = 4 }, -- one of them boosted (later phase)
		dropWeight = 0,
		color = 0xD13F3F,
		stability = 8,
		salvageDust = 60,
	},
}

return table.freeze(defs)
