--!strict
local Config = require("../src/shared/Config")
local Inventory = require("../src/shared/Logic/Inventory")
local Rarities = require("../src/shared/Data/Rarities")
local TestKit = require("./lib/TestKit")
local Types = require("../src/shared/Types")

local CLASS: Types.ClassDef = {
	id = "Arcanist",
	name = "Arcanist",
	color = 0x8866FF,
	baseStats = {},
	statsPerLevel = {},
	basicAttack = "ArcaneBolt",
	dashSkill = "Blink",
	starterSkills = {},
	starterWeapon = "ApprenticeWand",
}

local function newChar(level: number?): Types.CharacterData
	return {
		class = "Arcanist",
		level = level or 1,
		xp = 0,
		equipment = {},
		inventory = {},
		skills = {},
		ownedSkills = {},
		ownedRunes = {},
		potions = {},
	}
end

local function item(
	uid: string,
	base: string,
	rarity: Types.Rarity?,
	affixes: { Types.AffixRoll }?
): Types.ItemInstance
	return {
		uid = uid,
		base = base,
		ilvl = 1,
		rarity = rarity or "Common",
		affixes = affixes or {},
		stability = 24,
	}
end

local function fill(char: Types.CharacterData)
	while #char.inventory < Config.INVENTORY_SIZE do
		local ok = Inventory.add(char, item(`fill{#char.inventory}`, "LeatherCap"))
		assert(ok, "fill")
	end
end

return function(t: TestKit.T)
	t.test("add respects the inventory size and unique uids", function()
		local char = newChar()
		local ok, err = Inventory.add(char, item("a", "LeatherCap"))
		t.expect(ok and err == nil, "add")
		ok, err = Inventory.add(char, item("a", "IronBand"))
		t.equal(ok, false)
		t.equal(err, "DuplicateUid")
		fill(char)
		t.equal(#char.inventory, Config.INVENTORY_SIZE)
		ok, err = Inventory.add(char, item("z", "IronBand"))
		t.equal(ok, false)
		t.equal(err, "InventoryFull")
		t.equal(#char.inventory, Config.INVENTORY_SIZE, "unchanged on failure")
	end)

	t.test("find and remove", function()
		local char = newChar()
		Inventory.add(char, item("a", "LeatherCap"))
		Inventory.add(char, item("b", "IronBand"))
		local found, index, slot = Inventory.find(char, "b")
		t.equal(found and found.uid, "b")
		t.equal(index, 2)
		t.equal(slot, nil)
		t.equal(Inventory.find(char, "nope"), nil)
		t.expect((Inventory.remove(char, "a")), "remove")
		t.equal(#char.inventory, 1)
		local ok, err = Inventory.remove(char, "a")
		t.expect(not ok and err == "NotFound", "remove missing")
	end)

	t.test("equip moves an item from the inventory to its slot", function()
		local char = newChar()
		Inventory.add(char, item("wand", "ApprenticeWand"))
		t.expect((Inventory.equip(char, "wand")), "equip")
		t.equal(char.equipment.Weapon and char.equipment.Weapon.uid, "wand")
		t.equal(#char.inventory, 0)
		local _, index, slot = Inventory.find(char, "wand")
		t.equal(index, nil)
		t.equal(slot, "Weapon")
		local ok, err = Inventory.equip(char, "wand")
		t.expect(not ok and err == "Equipped", "already equipped")
	end)

	t.test("equip swaps with the worn item in place, even when full", function()
		local char = newChar(20)
		Inventory.add(char, item("old", "LeatherCap"))
		Inventory.equip(char, "old")
		Inventory.add(char, item("new", "IronHelm"))
		fill(char)
		local _, newIndex = Inventory.find(char, "new")
		local ok, err = Inventory.equip(char, "new")
		t.expect(ok, `swap failed: {err}`)
		t.equal(char.equipment.Helmet.uid, "new")
		t.equal(char.inventory[newIndex :: number].uid, "old", "old item takes the new one's place")
		t.equal(#char.inventory, Config.INVENTORY_SIZE)
	end)

	t.test("equip validates slot and level", function()
		local char = newChar(1)
		Inventory.add(char, item("helm", "LeatherCap"))
		Inventory.add(char, item("wand8", "ShardWand")) -- minLevel 8
		Inventory.add(char, item("ghost", "NoSuchBase"))
		local ok, err = Inventory.equip(char, "helm", "Chest")
		t.expect(not ok and err == "WrongSlot", "wrong slot")
		ok, err = Inventory.equip(char, "wand8")
		t.expect(not ok and err == "LevelTooLow", "level too low")
		ok, err = Inventory.equip(char, "ghost")
		t.expect(not ok and err == "UnknownBase", "unknown base")
		ok, err = Inventory.equip(char, "missing")
		t.expect(not ok and err == "NotFound", "missing")
		t.equal(#char.inventory, 3, "nothing changed")
		t.equal(next(char.equipment), nil, "nothing equipped")
		char.level = 8
		t.expect((Inventory.equip(char, "wand8")), "equips at level 8")
	end)

	t.test("rings fill the empty ring slot, then replace Ring1", function()
		local char = newChar()
		for _, uid in { "r1", "r2", "r3", "r4" } do
			Inventory.add(char, item(uid, "IronBand"))
		end
		Inventory.equip(char, "r1")
		t.equal(char.equipment.Ring1.uid, "r1")
		Inventory.equip(char, "r2")
		t.equal(char.equipment.Ring2.uid, "r2")
		Inventory.equip(char, "r3")
		t.equal(char.equipment.Ring1.uid, "r3", "both full: Ring1 by default")
		t.expect(Inventory.find(char, "r1") ~= nil, "r1 back in the inventory")
		Inventory.equip(char, "r4", "Ring2")
		t.equal(char.equipment.Ring2.uid, "r4", "explicit ring slot")
		local ok, err = Inventory.equip(char, "r1", "Amulet")
		t.expect(not ok and err == "WrongSlot", "ring in amulet slot")
		-- Ring2 free while Ring1 is worn: the free slot is chosen.
		Inventory.unequip(char, "Ring2")
		Inventory.equip(char, "r1")
		t.equal(char.equipment.Ring2.uid, "r1")
	end)

	t.test("unequip fails on an empty slot or a full inventory", function()
		local char = newChar()
		local ok, err = Inventory.unequip(char, "Helmet")
		t.expect(not ok and err == "SlotEmpty", "empty slot")
		Inventory.add(char, item("helm", "LeatherCap"))
		Inventory.equip(char, "helm")
		fill(char)
		ok, err = Inventory.unequip(char, "Helmet")
		t.expect(not ok and err == "InventoryFull", "full")
		t.equal(char.equipment.Helmet.uid, "helm", "still worn")
		Inventory.remove(char, "fill0")
		t.expect((Inventory.unequip(char, "Helmet")), "unequip with space")
		t.equal(char.equipment.Helmet, nil)
		t.equal(char.inventory[#char.inventory].uid, "helm")
	end)

	t.test("salvage gives dust and refuses equipped items", function()
		local char = newChar()
		Inventory.add(char, item("rare", "IronBand", "Rare"))
		Inventory.add(char, item("worn", "LeatherCap"))
		Inventory.equip(char, "worn")
		local ok, dust, err = Inventory.salvage(char, "worn")
		t.expect(not ok and dust == 0 and err == "Equipped", "equipped")
		ok, dust, err = Inventory.salvage(char, "rare")
		t.expect(ok and err == nil, "salvage")
		t.equal(dust, Rarities.Rare.salvageDust)
		t.equal(#char.inventory, 0)
		ok, dust, err = Inventory.salvage(char, "rare")
		t.expect(not ok and dust == 0 and err == "NotFound", "gone")
	end)

	t.test("loot filter", function()
		local char = newChar(20)
		local common = item("c", "LeatherCap", "Common")
		local magic = item("m", "LeatherCap", "Magic")
		local rare = item("r", "LeatherCap", "Rare")
		t.expect(Inventory.passesFilter(common, "All", char, CLASS), "All")
		t.expect(not Inventory.passesFilter(common, "MagicUp", char, CLASS), "MagicUp common")
		t.expect(Inventory.passesFilter(magic, "MagicUp", char, CLASS), "MagicUp magic")
		t.expect(not Inventory.passesFilter(magic, "RareUp", char, CLASS), "RareUp magic")
		t.expect(Inventory.passesFilter(rare, "RareUp", char, CLASS), "RareUp rare")

		-- Upgrades only
		t.expect(Inventory.passesFilter(common, "UpgradesOnly", char, CLASS), "empty slot")
		char.equipment.Helmet = item("worn", "IronHelm")
		t.expect(not Inventory.passesFilter(rare, "UpgradesOnly", char, CLASS), "worse than worn")
		t.expect(
			Inventory.passesFilter(item("better", "ShardCirclet"), "UpgradesOnly", char, CLASS),
			"better"
		)
		t.expect(
			not Inventory.passesFilter(
				item("sword", "IronSword", "Rare"),
				"UpgradesOnly",
				char,
				CLASS
			),
			"other-class base"
		)

		-- Rings compare against the weaker ring.
		local strongRing =
			item("s", "IronBand", "Magic", { { id = "Sturdy", tier = 3, value = 30 } })
		local midRing = item("mid", "IronBand", "Magic", { { id = "Sturdy", tier = 1, value = 8 } })
		char.equipment.Ring1 = strongRing
		t.expect(
			Inventory.passesFilter(item("plain", "IronBand"), "UpgradesOnly", char, CLASS),
			"Ring2 empty"
		)
		char.equipment.Ring2 = item("weak", "IronBand")
		t.expect(
			Inventory.passesFilter(midRing, "UpgradesOnly", char, CLASS),
			"beats the weaker ring"
		)
		t.expect(
			not Inventory.passesFilter(item("plain", "IronBand"), "UpgradesOnly", char, CLASS),
			"equal to weaker ring"
		)
	end)
end
