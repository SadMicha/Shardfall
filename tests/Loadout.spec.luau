--!strict
local Classes = require("../src/shared/Data/Classes")
local Config = require("../src/shared/Config")
local Loadout = require("../src/shared/Logic/Loadout")
local Profile = require("../src/shared/Logic/Profile")
local TestKit = require("./lib/TestKit")
local Types = require("../src/shared/Types")

-- A fresh Arcanist: Frostbolt in slot 1, FrostNova in slot 2, Life potion in slot 1.
local function newChar(level: number?): Types.CharacterData
	local char = Profile.newCharacter(Classes.Arcanist)
	char.level = level or 1
	return char
end

return function(t: TestKit.T)
	t.test("setSkillSlot puts an owned class skill into an unlocked slot", function()
		local char = newChar(4)
		table.insert(char.ownedSkills, "Meteor")
		local ok, err = Loadout.setSkillSlot(char, 3, "Meteor")
		t.expect(ok and err == nil, `expected success, got {tostring(err)}`)
		t.equal(char.skills[3].skill, "Meteor")
		t.equal(char.skills[3].level, 1)
		t.equal(#char.skills[3].runes, 0)
	end)

	t.test("setSkillSlot rejects locked slots and bad slot numbers", function()
		local char = newChar(1)
		table.insert(char.ownedSkills, "Meteor")
		local ok, err = Loadout.setSkillSlot(char, 3, "Meteor")
		t.equal(ok, false)
		t.equal(err, "SlotLocked")
		t.equal(char.skills[3].skill, "", "unchanged")
		for _, slot in { 0, Config.SKILL_SLOTS + 1, 1.5, 0 / 0 } do
			ok, err = Loadout.setSkillSlot(char, slot, "")
			t.equal(err, "BadSlot", `slot {slot}`)
		end
	end)

	t.test("setSkillSlot rejects unknown, unowned, basic and dash skills", function()
		local char = newChar(8)
		local _, err = Loadout.setSkillSlot(char, 3, "Nope")
		t.equal(err, "UnknownSkill")
		_, err = Loadout.setSkillSlot(char, 3, "Meteor")
		t.equal(err, "NotOwned")
		table.insert(char.ownedSkills, "ArcaneBolt")
		table.insert(char.ownedSkills, "Blink")
		_, err = Loadout.setSkillSlot(char, 3, "ArcaneBolt")
		t.equal(err, "NotSlottable")
		_, err = Loadout.setSkillSlot(char, 3, "Blink")
		t.equal(err, "NotSlottable")
		t.equal(char.skills[3].skill, "")
	end)

	t.test("setSkillSlot rejects a skill of another class", function()
		local char = newChar(8)
		char.class = "Warden"
		local _, err = Loadout.setSkillSlot(char, 3, "Meteor")
		t.equal(err, "WrongClass")
	end)

	t.test("setSkillSlot rejects duplicates across slots and clears with empty string", function()
		local char = newChar(4)
		local ok, err = Loadout.setSkillSlot(char, 3, "Frostbolt")
		t.equal(ok, false)
		t.equal(err, "Duplicate")
		ok = Loadout.setSkillSlot(char, 1, "Frostbolt")
		t.expect(ok, "same skill in its own slot is a no-op success")
		ok = Loadout.setSkillSlot(char, 1, "")
		t.expect(ok, "clear")
		t.equal(char.skills[1].skill, "")
		ok = Loadout.setSkillSlot(char, 3, "Frostbolt")
		t.expect(ok, "free to move once cleared")
		t.equal(char.skills[3].skill, "Frostbolt")
	end)

	t.test("changing a skill clears its runes", function()
		local char = newChar(4)
		char.ownedRunes.Echo = 1
		t.expect(Loadout.setRune(char, 1, 1, "Echo"), "socket")
		table.insert(char.ownedSkills, "Meteor")
		t.expect(Loadout.setSkillSlot(char, 1, "Meteor"), "swap")
		t.equal(#char.skills[1].runes, 0)
	end)

	t.test("setRune sockets an owned fitting rune", function()
		local char = newChar()
		char.ownedRunes.Split = 1
		local ok, err = Loadout.setRune(char, 1, 1, "Split")
		t.expect(ok and err == nil, `expected success, got {tostring(err)}`)
		t.equal(char.skills[1].runes[1], "Split")
	end)

	t.test("setRune enforces delivery fit, ownership counts and duplicates", function()
		local char = newChar(4)
		table.insert(char.ownedSkills, "Meteor")
		t.expect(Loadout.setSkillSlot(char, 3, "Meteor"), "slot 3")
		char.ownedRunes.Split = 1
		char.ownedRunes.Echo = 2
		-- FrostNova (slot 2) is a Nova: Split only fits projectiles.
		local _, err = Loadout.setRune(char, 2, 1, "Split")
		t.equal(err, "RuneDoesNotFit")
		_, err = Loadout.setRune(char, 1, 1, "Nope")
		t.equal(err, "UnknownRune")
		_, err = Loadout.setRune(char, 1, 1, "Linger")
		t.equal(err, "NoRuneLeft", "not owned")
		t.expect(Loadout.setRune(char, 1, 1, "Echo"), "first Echo")
		_, err = Loadout.setRune(char, 1, 2, "Echo")
		t.equal(err, "Duplicate", "same rune twice in one skill")
		t.expect(Loadout.setRune(char, 2, 1, "Echo"), "second Echo in another skill")
		_, err = Loadout.setRune(char, 3, 1, "Echo")
		t.equal(err, "NoRuneLeft", "both Echoes already socketed")
		t.equal(#char.skills[3].runes, 0, "unchanged on failure")
	end)

	t.test("setRune replaces in place without counting the replaced rune", function()
		local char = newChar()
		char.ownedRunes.Echo = 1
		char.ownedRunes.Siphon = 1
		t.expect(Loadout.setRune(char, 1, 1, "Echo"), "Echo")
		t.expect(Loadout.setRune(char, 1, 1, "Echo"), "same rune again is a no-op")
		t.expect(Loadout.setRune(char, 1, 1, "Siphon"), "replace")
		t.equal(#char.skills[1].runes, 1)
		t.equal(char.skills[1].runes[1], "Siphon")
		t.expect(Loadout.setRune(char, 2, 1, "Echo"), "Echo is free again")
	end)

	t.test("setRune keeps the rune list dense", function()
		local char = newChar()
		char.ownedRunes.Echo = 1
		char.ownedRunes.Split = 1
		char.ownedRunes.Siphon = 1
		t.expect(Loadout.setRune(char, 1, 3, "Echo"), "socket 3 on an empty skill appends")
		t.equal(char.skills[1].runes[1], "Echo")
		t.expect(Loadout.setRune(char, 1, 3, "Split"), "append")
		t.expect(Loadout.setRune(char, 1, 3, "Siphon"), "append")
		t.equal(#char.skills[1].runes, 3)
		t.expect(Loadout.setRune(char, 1, 1, ""), "clear socket 1")
		t.equal(#char.skills[1].runes, 2)
		t.equal(char.skills[1].runes[1], "Split")
		t.equal(char.skills[1].runes[2], "Siphon")
		local _, err = Loadout.setRune(char, 1, 3, "")
		t.equal(err, "BadSocket", "clearing an empty socket")
	end)

	t.test("setRune rejects bad sockets, empty and locked slots", function()
		local char = newChar()
		char.ownedRunes.Echo = 1
		local _, err = Loadout.setRune(char, 1, 0, "Echo")
		t.equal(err, "BadSocket")
		_, err = Loadout.setRune(char, 1, 4, "Echo")
		t.equal(err, "BadSocket", "Frostbolt has 3 sockets")
		_, err = Loadout.setRune(char, 3, 1, "Echo")
		t.equal(err, "SlotLocked")
		char.level = 4
		_, err = Loadout.setRune(char, 3, 1, "Echo")
		t.equal(err, "EmptySlot")
		_, err = Loadout.setRune(char, 9, 1, "Echo")
		t.equal(err, "BadSlot")
	end)

	t.test("setPotion validates slot unlock, potion and threshold", function()
		local char = newChar(1)
		local ok, err = Loadout.setPotion(char, 1, "Mana", 0.3)
		t.expect(ok and err == nil, `expected success, got {tostring(err)}`)
		t.equal(char.potions[1].potion, "Mana")
		t.equal(char.potions[1].threshold, 0.3)
		_, err = Loadout.setPotion(char, 2, "Life", 0.5)
		t.equal(err, "SlotLocked", "slot 2 unlocks at level 10")
		char.level = 10
		_, err = Loadout.setPotion(char, 2, "Nope", 0.5)
		t.equal(err, "UnknownPotion")
		_, err = Loadout.setPotion(char, 2, "Mana", 0.5)
		t.equal(err, "Duplicate")
		for _, bad in { 0, 0.04, 0.96, 1, 0 / 0 } do
			_, err = Loadout.setPotion(char, 2, "Life", bad)
			t.equal(err, "BadThreshold", `threshold {bad}`)
		end
		t.expect(Loadout.setPotion(char, 2, "Life", 0.05), "lower bound")
		t.expect(Loadout.setPotion(char, 2, "Life", 0.95), "upper bound")
		t.expect(Loadout.setPotion(char, 1, "", 0.5), "clear")
		t.equal(char.potions[1].potion, "")
		_, err = Loadout.setPotion(char, 3, "Life", 0.5)
		t.equal(err, "BadSlot")
	end)
end
