--!strict
local Config = require("../src/shared/Config")
local Stats = require("../src/shared/Logic/Stats")
local TestKit = require("./lib/TestKit")
local Types = require("../src/shared/Types")

-- Stand-in class so the test does not depend on Data/Classes.
local CLASS: Types.ClassDef = {
	id = "Arcanist",
	name = "Arcanist",
	color = 0x8866FF,
	baseStats = { MaxHealth = 100, MaxMana = 80, FireResPct = 10 },
	statsPerLevel = { MaxHealth = 8, MaxMana = 5 },
	basicAttack = "ArcaneBolt",
	dashSkill = "Blink",
	starterSkills = {},
	starterWeapon = "ApprenticeWand",
}

local function item(uid: string, base: string, affixes: { Types.AffixRoll }?): Types.ItemInstance
	return {
		uid = uid,
		base = base,
		ilvl = 10,
		rarity = "Magic",
		affixes = affixes or {},
		stability = 20,
	}
end

return function(t: TestKit.T)
	t.test("get returns 0 for missing stats", function()
		t.equal(Stats.get({}, "Armor"), 0)
		t.equal(Stats.get({ Armor = 5 }, "Armor"), 5)
	end)

	t.test("itemStats = implicit + affixes", function()
		-- ApprenticeWand implicit: SpellDamageFlat 2
		local wand = item("w", "ApprenticeWand", {
			{ id = "Arcane", tier = 1, value = 2 }, -- SpellDamageFlat
			{ id = "OfClarity", tier = 1, value = 0.5 }, -- ManaRegen
		})
		local s = Stats.itemStats(wand)
		t.equal(s.SpellDamageFlat, 4)
		t.equal(s.ManaRegen, 0.5)
		t.equal(
			Stats.itemStats(item("x", "NoSuchBase", { { id = "Nope", tier = 1, value = 3 } })),
			{}
		)
	end)

	t.test("compute adds class, levels, gear and extra blocks", function()
		local equipment: { [Types.GearSlot]: Types.ItemInstance } = {
			Weapon = item("w", "ApprenticeWand"),
			Ring1 = item("r1", "IronBand"), -- MaxHealth 5
			Ring2 = item("r2", "IronBand", { { id = "Sturdy", tier = 1, value = 7 } }),
		}
		local s = Stats.compute(CLASS, 5, equipment, { { MaxMana = 10, MoveSpeedPct = 20 } })
		t.equal(s.MaxHealth, 100 + 8 * 4 + 5 + 5 + 7)
		t.equal(s.MaxMana, 80 + 5 * 4 + 10)
		t.equal(s.SpellDamageFlat, 2)
		t.equal(s.MoveSpeedPct, 20)
		t.equal(Stats.get(s, "Armor"), 0)
		local level1 = Stats.compute(CLASS, 1, {})
		t.equal(level1.MaxHealth, 100)
	end)

	t.test("resistances are capped", function()
		local s = Stats.compute(CLASS, 1, {
			Ring1 = item("r", "PrismRing", { { id = "OfTheEmber", tier = 6, value = 42 } }),
		}, { { FireResPct = 50, ColdResPct = 100 } })
		t.equal(s.FireResPct, Config.RESISTANCE_CAP)
		t.equal(s.ColdResPct, Config.RESISTANCE_CAP)
		t.equal(s.LightningResPct, 5)
	end)

	t.test("compare reports per-stat deltas", function()
		local equipped = item("a", "LeatherCap", { { id = "Sturdy", tier = 1, value = 10 } }) -- Armor 6, MaxHealth 10
		local candidate = item("b", "IronHelm", { { id = "OfTheEmber", tier = 1, value = 5 } }) -- Armor 16, FireRes 5
		local d = Stats.compare(candidate, equipped)
		t.equal(d, { Armor = 10, MaxHealth = -10, FireResPct = 5 })
		t.equal(Stats.compare(candidate, nil), { Armor = 16, FireResPct = 5 })
		t.equal(Stats.compare(equipped, equipped), {}, "no change, no arrows")
	end)

	t.test("isUpgrade uses the weighted score", function()
		local weak = item("a", "LeatherCap")
		local strong = item("b", "IronHelm", { { id = "Sturdy", tier = 2, value = 20 } })
		t.expect(Stats.isUpgrade(strong, weak), "strong beats weak")
		t.expect(not Stats.isUpgrade(weak, strong), "weak does not beat strong")
		t.expect(not Stats.isUpgrade(weak, weak), "equal is not an upgrade")
		t.expect(Stats.isUpgrade(weak, nil), "anything beats an empty slot")
		for _, slot in Stats.GEAR_SLOTS do
			t.expect(type(slot) == "string", "slot list")
		end
		t.near(Stats.score({ DamagePct = 10, Armor = 10 }), 10 + 3)
	end)
end
