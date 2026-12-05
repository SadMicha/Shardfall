--!strict
local Types = require("../Types")

local defs: { [string]: Types.ArenaDef } = {
	BurntFarmstead = {
		id = "BurntFarmstead",
		biome = "Ashen Fields",
		name = "Burnt Farmstead",
		width = 110,
		depth = 30,
		packs = { min = 3, max = 4 },
		enemyPool = {
			{ enemy = "Cinderling", weight = 6 },
			{ enemy = "HuskArcher", weight = 3 },
			{ enemy = "BlastHusk", weight = 2 },
		},
		isBossRoom = false,
	},
	ScarecrowRows = {
		id = "ScarecrowRows",
		biome = "Ashen Fields",
		name = "Scarecrow Rows",
		width = 160,
		depth = 32,
		packs = { min = 3, max = 5 },
		enemyPool = {
			{ enemy = "Cinderling", weight = 4 },
			{ enemy = "HuskArcher", weight = 4 },
			{ enemy = "Cinderseer", weight = 2 },
			{ enemy = "EmberHound", weight = 2 },
		},
		isBossRoom = false,
	},
	CinderRoad = {
		id = "CinderRoad",
		biome = "Ashen Fields",
		name = "Cinder Road",
		width = 200,
		depth = 28,
		packs = { min = 4, max = 5 },
		enemyPool = {
			{ enemy = "Cinderling", weight = 3 },
			{ enemy = "EmberHound", weight = 4 },
			{ enemy = "BlastHusk", weight = 4 },
			{ enemy = "HuskArcher", weight = 2 },
		},
		isBossRoom = false,
	},
	CollapsedBarn = {
		id = "CollapsedBarn",
		biome = "Ashen Fields",
		name = "Collapsed Barn",
		width = 90,
		depth = 34,
		packs = { min = 3, max = 4 },
		enemyPool = {
			{ enemy = "BlastHusk", weight = 5 },
			{ enemy = "Cinderseer", weight = 3 },
			{ enemy = "Cinderling", weight = 3 },
		},
		isBossRoom = false,
	},
	AshenOrchard = {
		id = "AshenOrchard",
		biome = "Ashen Fields",
		name = "Ashen Orchard",
		width = 220,
		depth = 32,
		packs = { min = 4, max = 5 },
		enemyPool = {
			{ enemy = "HuskArcher", weight = 4 },
			{ enemy = "Cinderseer", weight = 4 },
			{ enemy = "EmberHound", weight = 2 },
			{ enemy = "Cinderling", weight = 3 },
			{ enemy = "BlastHusk", weight = 2 },
		},
		isBossRoom = false,
	},
	ScarecrowThrone = {
		id = "ScarecrowThrone",
		biome = "Ashen Fields",
		name = "Scarecrow Throne",
		width = 120,
		depth = 34,
		packs = { min = 0, max = 0 },
		enemyPool = {},
		isBossRoom = true,
		boss = "ScarecrowKing",
	},
}

return table.freeze(defs)
