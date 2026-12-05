--!strict
-- Experience and levels. `CharacterData.xp` is progress inside the current
-- level: it runs from 0 to xpForLevel(level) and resets on each level-up.

local Config = require("../Config")
local Types = require("../Types")

local XP = table.freeze({
	-- xp to go from level L to L+1 = base * L ^ exponent + flat, rounded to 10.
	-- Cumulative: level 5 ~ 1.4k, level 9 ~ 7.5k; at ~1.5-2k xp per slice run
	-- that is level 8-10 after a handful of runs.
	base = 60,
	exponent = 1.7,
	flat = 40,
	-- Enemy xp grows this much per area level above 1.
	perAreaLevel = 0.15,
	-- Over-levelled penalty: none up to `freeLevels` above the area, then
	-- -`penaltyPerLevel` per further level, never below `minMult`.
	freeLevels = 5,
	penaltyPerLevel = 0.1,
	minMult = 0.25,
})

local Leveling = {}

Leveling.XP = XP

-- Xp needed to go from `level` to `level + 1`.
function Leveling.xpForLevel(level: number): number
	local l = math.max(1, math.floor(level))
	return math.floor((XP.base * l ^ XP.exponent + XP.flat) / 10 + 0.5) * 10
end

-- Total xp from level 1 to reach `level`.
function Leveling.totalXpForLevel(level: number): number
	local total = 0
	for l = 1, math.floor(level) - 1 do
		total += Leveling.xpForLevel(l)
	end
	return total
end

-- Adds xp, levelling up as often as it covers. Returns levels gained.
-- At Config.MAX_LEVEL the xp bar stays at 0.
function Leveling.addXp(char: Types.CharacterData, amount: number): number
	if char.level >= Config.MAX_LEVEL then
		char.level = Config.MAX_LEVEL
		char.xp = 0
		return 0
	end
	char.xp += math.max(0, amount)
	local gained = 0
	while char.level < Config.MAX_LEVEL and char.xp >= Leveling.xpForLevel(char.level) do
		char.xp -= Leveling.xpForLevel(char.level)
		char.level += 1
		gained += 1
	end
	if char.level >= Config.MAX_LEVEL then
		char.xp = 0
	end
	return gained
end

-- Xp for one kill: grows with area level, reduced when the player is far
-- above the area. Always at least 1 for an enemy worth any xp.
function Leveling.enemyXp(baseXp: number, areaLevel: number, playerLevel: number): number
	if baseXp <= 0 then
		return 0
	end
	local scaled = baseXp * (1 + XP.perAreaLevel * (math.max(1, areaLevel) - 1))
	local over = playerLevel - areaLevel - XP.freeLevels
	local mult = if over > 0 then math.max(XP.minMult, 1 - XP.penaltyPerLevel * over) else 1
	return math.max(1, math.floor(scaled * mult + 0.5))
end

return table.freeze(Leveling)
