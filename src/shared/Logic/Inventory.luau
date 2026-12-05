--!strict
-- Pure inventory / equipment operations on Types.CharacterData.
-- Every operation validates first and mutates `char` only on success.
-- Error strings: "InventoryFull", "DuplicateUid", "NotFound", "Equipped",
-- "UnknownBase", "WrongSlot", "LevelTooLow", "SlotEmpty".

local Config = require("../Config")
local ItemBases = require("../Data/ItemBases")
local Rarities = require("../Data/Rarities")
local Stats = require("./Stats")
local Types = require("../Types")

local SLOTS_FOR_KIND: { [Types.ItemKind]: { Types.GearSlot } } = {
	Weapon = { "Weapon" },
	OffHand = { "OffHand" },
	Helmet = { "Helmet" },
	Chest = { "Chest" },
	Gloves = { "Gloves" },
	Boots = { "Boots" },
	Amulet = { "Amulet" },
	Ring = { "Ring1", "Ring2" },
}

local Inventory = {}

-- Gear slots an item kind can be worn in.
function Inventory.slotsFor(kind: Types.ItemKind): { Types.GearSlot }
	return SLOTS_FOR_KIND[kind]
end

-- Looks an item up by uid: returns it plus its inventory index, or the
-- gear slot it is equipped in.
function Inventory.find(
	char: Types.CharacterData,
	uid: string
): (Types.ItemInstance?, number?, Types.GearSlot?)
	for index, item in char.inventory do
		if item.uid == uid then
			return item, index, nil
		end
	end
	for slot, item in char.equipment do
		if item.uid == uid then
			return item, nil, slot
		end
	end
	return nil, nil, nil
end

function Inventory.isFull(char: Types.CharacterData): boolean
	return #char.inventory >= Config.INVENTORY_SIZE
end

function Inventory.add(char: Types.CharacterData, item: Types.ItemInstance): (boolean, string?)
	if Inventory.isFull(char) then
		return false, "InventoryFull"
	end
	if Inventory.find(char, item.uid) ~= nil then
		return false, "DuplicateUid"
	end
	table.insert(char.inventory, item)
	return true, nil
end

-- Removes an item from the inventory (equipped items must be unequipped first).
function Inventory.remove(char: Types.CharacterData, uid: string): (boolean, string?)
	local _, index, slot = Inventory.find(char, uid)
	if index == nil then
		return false, if slot then "Equipped" else "NotFound"
	end
	table.remove(char.inventory, index)
	return true, nil
end

-- Equips an inventory item. Without `slot` a ring goes to the empty ring
-- slot (Ring1 when both or neither are free). The previously worn item
-- takes the new item's place in the inventory, so a swap never needs space.
function Inventory.equip(
	char: Types.CharacterData,
	uid: string,
	slot: Types.GearSlot?
): (boolean, string?)
	local item, index, equippedSlot = Inventory.find(char, uid)
	if item == nil or index == nil then
		return false, if equippedSlot then "Equipped" else "NotFound"
	end
	local base = ItemBases[item.base]
	if base == nil then
		return false, "UnknownBase"
	end
	local slots = SLOTS_FOR_KIND[base.kind]
	local target: Types.GearSlot
	if slot ~= nil then
		if table.find(slots, slot) == nil then
			return false, "WrongSlot"
		end
		target = slot
	else
		target = slots[1]
		for _, candidate in slots do
			if char.equipment[candidate] == nil then
				target = candidate
				break
			end
		end
	end
	if base.minLevel > char.level then
		return false, "LevelTooLow"
	end

	local previous = char.equipment[target]
	char.equipment[target] = item
	if previous then
		char.inventory[index] = previous
	else
		table.remove(char.inventory, index)
	end
	return true, nil
end

function Inventory.unequip(char: Types.CharacterData, slot: Types.GearSlot): (boolean, string?)
	local item = char.equipment[slot]
	if item == nil then
		return false, "SlotEmpty"
	end
	if Inventory.isFull(char) then
		return false, "InventoryFull"
	end
	char.equipment[slot] = nil
	table.insert(char.inventory, item)
	return true, nil
end

-- Destroys an inventory item for Shard Dust. Returns (ok, dust, err);
-- the caller credits the dust to the profile.
function Inventory.salvage(char: Types.CharacterData, uid: string): (boolean, number, string?)
	local item, index, slot = Inventory.find(char, uid)
	if item == nil or index == nil then
		return false, 0, if slot then "Equipped" else "NotFound"
	end
	local rarity = Rarities[item.rarity]
	local dust = if rarity then rarity.salvageDust else 0
	table.remove(char.inventory, index)
	return true, dust, nil
end

-- Loot filter. "UpgradesOnly" shows items for this class (or any class)
-- that beat what is worn in their slot by Stats.isUpgrade; for rings the
-- weaker ring is the reference, and an empty slot always counts as an upgrade.
-- Items above the character's level are still shown (they become wearable soon).
function Inventory.passesFilter(
	item: Types.ItemInstance,
	filter: Types.LootFilter,
	char: Types.CharacterData,
	classDef: Types.ClassDef
): boolean
	if filter == "All" then
		return true
	end
	local rarity = Rarities[item.rarity]
	local order = if rarity then rarity.order else 0
	if filter == "MagicUp" then
		return order >= 2
	elseif filter == "RareUp" then
		return order >= 3
	end

	-- UpgradesOnly
	local base = ItemBases[item.base]
	if base == nil or (base.class ~= nil and base.class ~= classDef.id) then
		return false
	end
	local weakest: Types.ItemInstance? = nil
	local weakestScore = math.huge
	for _, slot in SLOTS_FOR_KIND[base.kind] do
		local worn = char.equipment[slot]
		if worn == nil then
			return true
		end
		local score = Stats.itemScore(worn)
		if score < weakestScore then
			weakest, weakestScore = worn, score
		end
	end
	return Stats.isUpgrade(item, weakest)
end

return table.freeze(Inventory)
