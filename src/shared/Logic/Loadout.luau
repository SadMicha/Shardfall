--!strict
-- Pure loadout rules for skill slots, runes and potion slots on
-- Types.CharacterData. Every function validates first and mutates `char`
-- only on success, returning (true, nil) or (false, err).
--
-- Error strings: "BadSlot", "SlotLocked", "UnknownSkill", "WrongClass",
-- "NotOwned", "NotSlottable", "Duplicate", "EmptySlot", "BadSocket",
-- "UnknownRune", "RuneDoesNotFit", "NoRuneLeft", "UnknownPotion",
-- "BadThreshold".
--
-- Invariants kept for persistence: `skills[i].runes` stays a dense array
-- (Profile.sanitize refuses sparse arrays), so runes fill sockets from the
-- front; setting a socket past the last rune appends, clearing a socket
-- shifts the later runes down. Socketing does not consume runes: a rune
-- id can be socketed as often in total as `ownedRunes[id]`.

local Classes = require("../Data/Classes")
local Config = require("../Config")
local Potions = require("../Data/Potions")
local Runes = require("../Data/Runes")
local Skills = require("../Data/Skills")
local Types = require("../Types")

type CharacterData = Types.CharacterData

local Loadout = {}

-- Potion trigger threshold bounds (fraction of max health / mana).
Loadout.MIN_THRESHOLD = 0.05
Loadout.MAX_THRESHOLD = 0.95

local function isInt(v: number, min: number, max: number): boolean
	return v == v and v == math.floor(v) and v >= min and v <= max
end

-- Character level needed to use skill slot `slot` (1-based).
function Loadout.skillSlotUnlocked(char: CharacterData, slot: number): boolean
	return char.level >= (Config.SKILL_SLOT_LEVELS[slot] or math.huge)
end

function Loadout.potionSlotUnlocked(char: CharacterData, slot: number): boolean
	return char.level >= (Config.POTION_SLOT_LEVELS[slot] or math.huge)
end

-- How many sockets across all skill slots hold `runeId`, optionally ignoring
-- one (slot, socket) position (the one about to be replaced).
function Loadout.runesInUse(
	char: CharacterData,
	runeId: string,
	ignoreSlot: number?,
	ignoreSocket: number?
): number
	local count = 0
	for slotIndex, loadout in char.skills do
		for socket, id in loadout.runes do
			if id == runeId and not (slotIndex == ignoreSlot and socket == ignoreSocket) then
				count += 1
			end
		end
	end
	return count
end

-- Puts `skillId` into skill slot `slot`, or clears the slot with "". The
-- skill must be owned, of the character's class, not its basic attack or
-- dash, and not already in another slot. Changing the skill resets the
-- slot's runes and level; setting the same skill again is a no-op.
function Loadout.setSkillSlot(
	char: CharacterData,
	slot: number,
	skillId: string
): (boolean, string?)
	if not isInt(slot, 1, Config.SKILL_SLOTS) then
		return false, "BadSlot"
	end
	if not Loadout.skillSlotUnlocked(char, slot) then
		return false, "SlotLocked"
	end
	local current = char.skills[slot]
	if current == nil then
		return false, "BadSlot"
	end
	if skillId == "" then
		current.skill = ""
		current.level = 1
		current.runes = {}
		return true, nil
	end
	local def = Skills[skillId]
	if def == nil then
		return false, "UnknownSkill"
	end
	if def.class ~= char.class then
		return false, "WrongClass"
	end
	local classDef = Classes[char.class]
	if
		def.delivery == "Dash"
		or (classDef ~= nil and (classDef.basicAttack == skillId or classDef.dashSkill == skillId))
	then
		return false, "NotSlottable"
	end
	if table.find(char.ownedSkills, skillId) == nil then
		return false, "NotOwned"
	end
	if current.skill == skillId then
		return true, nil
	end
	for i, other in char.skills do
		if i ~= slot and other.skill == skillId then
			return false, "Duplicate"
		end
	end
	current.skill = skillId
	current.level = 1
	current.runes = {}
	return true, nil
end

-- Sockets `runeId` into socket `socket` of skill slot `slot`, or clears the
-- socket with "". See the header for the dense-array rule.
function Loadout.setRune(
	char: CharacterData,
	slot: number,
	socket: number,
	runeId: string
): (boolean, string?)
	if not isInt(slot, 1, Config.SKILL_SLOTS) then
		return false, "BadSlot"
	end
	if not Loadout.skillSlotUnlocked(char, slot) then
		return false, "SlotLocked"
	end
	local loadout = char.skills[slot]
	if loadout == nil then
		return false, "BadSlot"
	end
	if loadout.skill == "" then
		return false, "EmptySlot"
	end
	local def = Skills[loadout.skill]
	if def == nil then
		return false, "UnknownSkill"
	end
	if not isInt(socket, 1, def.runeSockets) then
		return false, "BadSocket"
	end
	local runes = loadout.runes

	if runeId == "" then
		if socket > #runes then
			return false, "BadSocket"
		end
		table.remove(runes, socket)
		return true, nil
	end

	local rune = Runes[runeId]
	if rune == nil then
		return false, "UnknownRune"
	end
	if table.find(rune.appliesTo, def.delivery) == nil then
		return false, "RuneDoesNotFit"
	end
	local target = math.min(socket, #runes + 1)
	if runes[target] == runeId then
		return true, nil
	end
	for i, id in runes do
		if i ~= target and id == runeId then
			return false, "Duplicate"
		end
	end
	local owned = char.ownedRunes[runeId] or 0
	if owned <= Loadout.runesInUse(char, runeId, slot, target) then
		return false, "NoRuneLeft"
	end
	runes[target] = runeId
	return true, nil
end

-- Puts `potionId` into potion slot `slot` with trigger `threshold`, or clears
-- the slot with "" (threshold still has to be valid). A potion may sit in
-- only one slot.
function Loadout.setPotion(
	char: CharacterData,
	slot: number,
	potionId: string,
	threshold: number
): (boolean, string?)
	if not isInt(slot, 1, Config.POTION_SLOTS) then
		return false, "BadSlot"
	end
	if not Loadout.potionSlotUnlocked(char, slot) then
		return false, "SlotLocked"
	end
	local loadout = char.potions[slot]
	if loadout == nil then
		return false, "BadSlot"
	end
	if
		not (threshold == threshold)
		or threshold < Loadout.MIN_THRESHOLD
		or threshold > Loadout.MAX_THRESHOLD
	then
		return false, "BadThreshold"
	end
	if potionId ~= "" then
		if Potions[potionId] == nil then
			return false, "UnknownPotion"
		end
		for i, other in char.potions do
			if i ~= slot and other.potion == potionId then
				return false, "Duplicate"
			end
		end
	end
	loadout.potion = potionId
	loadout.threshold = threshold
	return true, nil
end

return table.freeze(Loadout)
