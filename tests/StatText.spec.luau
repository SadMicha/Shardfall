--!strict
local ItemBases = require("../src/shared/Data/ItemBases")
local StatText = require("../src/shared/Logic/StatText")
local TestKit = require("./lib/TestKit")
local Types = require("../src/shared/Types")

local function item(base: string, affixes: { Types.AffixRoll }): Types.ItemInstance
	return { uid = "u", base = base, ilvl = 10, rarity = "Magic", affixes = affixes, stability = 20 }
end

return function(t: TestKit.T)
	t.test("statLine formats flat, percent, regen and negative values", function()
		t.equal(StatText.statLine("MaxHealth", 12), "+12 Max Health")
		t.equal(StatText.statLine("FireDamagePct", 8), "+8% Fire Damage")
		t.equal(StatText.statLine("HealthRegen", 1.25), "+1.3 Health Regen/s")
		t.equal(StatText.statLine("MoveSpeedPct", -5), "-5% Move Speed")
		t.equal(StatText.statLine("Armor", 120, false), "120 Armor")
	end)

	t.test("every StatId has a display name and order entry", function()
		for _, stat in StatText.STAT_ORDER do
			t.expect(
				string.find(StatText.statName(stat), "Pct", 1, true) == nil,
				`no name for {stat}`
			)
		end
		t.equal(#StatText.STAT_ORDER, 20)
	end)

	t.test("formatNumber and formatInt", function()
		t.equal(StatText.formatNumber(12), "12")
		t.equal(StatText.formatNumber(2.04), "2")
		t.equal(StatText.formatNumber(-0.01), "0")
		t.equal(StatText.formatInt(1234567), "1,234,567")
		t.equal(StatText.formatInt(999), "999")
		t.equal(StatText.formatInt(0), "0")
	end)

	t.test("formatTime", function()
		t.equal(StatText.formatTime(0), "0:00")
		t.equal(StatText.formatTime(75.4), "1:15")
		t.equal(StatText.formatTime(3725), "1:02:05")
	end)

	t.test("itemLines lists the implicit first, then affixes with tiers", function()
		local base = ItemBases["ApprenticeWand"]
		t.expect(base ~= nil and base.implicit ~= nil)
		local wand = item("ApprenticeWand", {
			{ id = "Sturdy", tier = 2, value = 15 },
			{ id = "NoSuchAffix", tier = 1, value = 1 },
		})
		local lines = StatText.itemLines(wand)
		t.equal(#lines, 2)
		t.equal(lines[1].text, "+2 Spell Damage")
		t.equal(lines[1].implicit, true)
		t.equal(lines[2].text, "+15 Max Health")
		t.equal(lines[2].tier, 2)
		t.equal(StatText.itemName(wand), "Apprentice Wand")
		t.equal(StatText.itemName(item("Ghost", {})), "Ghost")
	end)

	t.test("compareLines gives arrows and a stable order", function()
		local equipped = item("ApprenticeWand", {})
		local better = item("ApprenticeWand", { { id = "Sturdy", tier = 1, value = 10 } })
		local lines = StatText.compareItems(better, equipped)
		t.equal(#lines, 1)
		t.equal(lines[1].text, "+10 Max Health")
		t.equal(lines[1].arrow, StatText.ARROW_UP)
		t.equal(lines[1].better, true)

		local down = StatText.compareItems(equipped, better)
		t.equal(down[1].text, "-10 Max Health")
		t.equal(down[1].arrow, StatText.ARROW_DOWN)
		t.equal(down[1].better, false)

		local mixed = StatText.compareLines({ FireResPct = -4, MaxHealth = 6, Armor = 2 })
		t.equal(mixed[1].stat, "MaxHealth")
		t.equal(mixed[2].stat, "Armor")
		t.equal(mixed[3].stat, "FireResPct")
	end)

	t.test("abbreviation", function()
		t.equal(StatText.abbreviation("Frost Nova"), "FN")
		t.equal(StatText.abbreviation("Frostbolt"), "Fr")
		t.equal(StatText.abbreviation(""), "")
	end)

	t.test("slotName", function()
		t.equal(StatText.slotName("Ring1"), "Ring 1")
		t.equal(StatText.slotName("OffHand"), "Off-hand")
	end)
end
