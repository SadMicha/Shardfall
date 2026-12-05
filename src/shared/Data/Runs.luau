--!strict
local Types = require("../Types")

local defs: { [string]: Types.RunDef } = {
	AshenFields1 = {
		id = "AshenFields1",
		name = "Ashen Fields",
		biome = "Ashen Fields",
		areaLevel = 1,
		arenas = { min = 5, max = 7 },
		arenaPool = {
			"BurntFarmstead",
			"ScarecrowRows",
			"CinderRoad",
			"CollapsedBarn",
			"AshenOrchard",
		},
		bossArena = "ScarecrowThrone",
		eliteChancePerArena = 0.3,
		revives = -1,
	},
}

return table.freeze(defs)
