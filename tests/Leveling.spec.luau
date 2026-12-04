--!strict
local Config = require("../src/shared/Config")
local Leveling = require("../src/shared/Logic/Leveling")
local TestKit = require("./lib/TestKit")
local Types = require("../src/shared/Types")

local function newChar(level: number, xp: number): Types.CharacterData
	return {
		class = "Arcanist",
		level = level,
		xp = xp,
		equipment = {},
		inventory = {},
		skills = {},
		ownedSkills = {},
		ownedRunes = {},
		potions = {},
	}
end

return function(t: TestKit.T)
	t.test("xp curve is smooth and increasing", function()
		local prev = 0
		for level = 1, Config.MAX_LEVEL do
			local need = Leveling.xpForLevel(level)
			t.expect(need > prev, `level {level} needs more than the previous`)
			t.expect(need == math.floor(need), "whole numbers")
			if level > 2 then
				t.expect(need / prev < 2, "no sudden jumps")
			end
			prev = need
		end
	end)

	t.test("level 8-10 is a handful of slice runs away", function()
		-- A slice run: ~200 kills of ~8 base xp at area level ~3.
		local perRun = 200 * Leveling.enemyXp(8, 3, 5)
		local runsTo9 = Leveling.totalXpForLevel(9) / perRun
		t.expect(runsTo9 >= 3 and runsTo9 <= 8, `runs to level 9: {runsTo9}`)
		t.equal(Leveling.totalXpForLevel(1), 0)
		t.equal(Leveling.totalXpForLevel(3), Leveling.xpForLevel(1) + Leveling.xpForLevel(2))
	end)

	t.test("addXp levels up across several levels and keeps the remainder", function()
		local char = newChar(1, 0)
		t.equal(Leveling.addXp(char, Leveling.xpForLevel(1) - 1), 0)
		t.equal(char.level, 1)
		t.equal(Leveling.addXp(char, 1), 1)
		t.equal(char.level, 2)
		t.equal(char.xp, 0)

		local amount = Leveling.xpForLevel(2) + Leveling.xpForLevel(3) + Leveling.xpForLevel(4) + 7
		t.equal(Leveling.addXp(char, amount), 3)
		t.equal(char.level, 5)
		t.equal(char.xp, 7)
		t.equal(Leveling.addXp(char, -50), 0, "negative xp is ignored")
		t.equal(char.xp, 7)
	end)

	t.test("addXp caps at MAX_LEVEL", function()
		local char = newChar(Config.MAX_LEVEL - 1, 0)
		t.equal(Leveling.addXp(char, 10 ^ 9), 1)
		t.equal(char.level, Config.MAX_LEVEL)
		t.equal(char.xp, 0)
		t.equal(Leveling.addXp(char, 1000), 0)
		t.equal(char.level, Config.MAX_LEVEL)
		t.equal(char.xp, 0)
	end)

	t.test("enemyXp scales with area level and penalises over-levelling", function()
		t.equal(Leveling.enemyXp(10, 1, 1), 10)
		t.expect(
			Leveling.enemyXp(10, 10, 10) > Leveling.enemyXp(10, 1, 1),
			"higher areas give more"
		)
		t.equal(
			Leveling.enemyXp(10, 5, 10),
			Leveling.enemyXp(10, 5, 1),
			"no penalty within 5 levels"
		)
		t.expect(Leveling.enemyXp(10, 5, 12) < Leveling.enemyXp(10, 5, 10), "penalty when far over")
		local floor = Leveling.enemyXp(100, 1, 60)
		t.equal(floor, math.floor(100 * Leveling.XP.minMult + 0.5), "penalty floor")
		t.equal(Leveling.enemyXp(0, 5, 5), 0)
		t.equal(Leveling.enemyXp(1, 1, 60), 1, "at least 1")
	end)
end
