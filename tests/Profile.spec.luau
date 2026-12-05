--!strict
local Config = require("../src/shared/Config")
local Profile = require("../src/shared/Logic/Profile")
local Types = require("../src/shared/Types")

local CLASS: Types.ClassDef = {
	id = "TestClass",
	name = "Test Class",
	color = 0xffffff,
	baseStats = { MaxHealth = 100 },
	statsPerLevel = { MaxHealth = 10 },
	basicAttack = "TestBolt",
	dashSkill = "TestDash",
	starterSkills = { "SkillA", "SkillB" },
	starterWeapon = "TestWand",
}

local function item(uid: string): Types.ItemInstance
	return {
		uid = uid,
		base = "TestWand",
		ilvl = 3,
		rarity = "Magic",
		affixes = { { id = "Flat", tier = 1, value = 4 } },
		stability = 100,
	}
end

local function validProfile(): Types.PlayerProfile
	local p = Profile.new(CLASS)
	p.gold = 250
	local char = p.characters[1]
	char.equipment.Weapon = item("u1")
	char.inventory = { item("u2"), item("u3") }
	char.ownedRunes = { RuneX = 2 }
	return p
end

return function(t)
	t.test("new profile matches Config slot counts and defaults", function()
		local p = Profile.new(CLASS)
		t.equal(p.version, Config.PROFILE_VERSION, "version")
		t.equal(#p.characters, 1, "one character")
		t.equal(p.activeCharacter, 1)
		t.equal(p.settings, { lootFilter = "All", autoSalvageCommon = true, effectsQuality = 2 })
		local char = p.characters[1]
		t.equal(char.class, "TestClass")
		t.equal(char.level, 1)
		t.equal(#char.skills, Config.SKILL_SLOTS, "skill slots")
		t.equal(char.skills[1], { skill = "SkillA", level = 1, runes = {} })
		t.equal(char.skills[2], { skill = "SkillB", level = 1, runes = {} })
		for i = 3, Config.SKILL_SLOTS do
			t.equal(char.skills[i], { skill = "", level = 1, runes = {} }, `empty slot {i}`)
		end
		t.equal(char.ownedSkills, { "SkillA", "SkillB" })
		t.equal(#char.potions, Config.POTION_SLOTS, "potion slots")
		t.equal(char.potions[1].potion, "Life")
		t.equal(char.potions[1].threshold, 0.5)
		t.equal(char.potions[2].potion, "")
		t.equal(#char.inventory, 0)
		t.equal(next(char.equipment), nil, "no starter weapon is minted here")
	end)

	t.test("new characters do not share tables with the class def", function()
		local a = Profile.newCharacter(CLASS)
		table.insert(a.ownedSkills, "Extra")
		t.equal(#CLASS.starterSkills, 2)
		t.expect(Profile.newCharacter(CLASS).skills[1] ~= a.skills[1])
	end)

	t.test("migrate rejects newer versions and non-tables", function()
		local newer = Profile.new(CLASS) :: any
		newer.version = Config.PROFILE_VERSION + 1
		local p, err = Profile.migrate(newer)
		t.equal(p, nil)
		t.expect(err and string.find(err, "newer"), "reason mentions newer version")

		t.equal(Profile.migrate(nil), nil, "nil")
		for _, bad in { 5 :: any, "x", true } do
			local q, e = Profile.migrate(bad)
			t.equal(q, nil)
			t.expect(type(e) == "string")
		end
		local q, e = Profile.migrate({ gold = 1 })
		t.equal(q, nil, "missing version")
		t.expect(e ~= nil)
	end)

	t.test("migrate passes a current profile through as a copy", function()
		local raw = validProfile()
		local p, err = Profile.migrate(raw)
		t.equal(err, nil)
		t.equal(p, raw)
		t.expect(p ~= raw, "returns a copy")
	end)

	t.test("sanitize passes a valid profile through unchanged", function()
		local raw = validProfile()
		local p, err, warnings = Profile.sanitize(raw)
		t.equal(err, nil)
		t.equal(#warnings, 0)
		t.equal(p, raw)
	end)

	t.test("sanitize rejects garbage", function()
		local cases: { [string]: (any) -> () } = {
			["NaN gold"] = function(p)
				p.gold = 0 / 0
			end,
			["infinite dust"] = function(p)
				p.shardDust = math.huge
			end,
			["negative gold"] = function(p)
				p.gold = -1
			end,
			["negative level"] = function(p)
				p.characters[1].level = -3
			end,
			["level above max"] = function(p)
				p.characters[1].level = Config.MAX_LEVEL + 1
			end,
			["string level"] = function(p)
				p.characters[1].level = "10"
			end,
			["characters not array"] = function(p)
				p.characters = { foo = 1 }
			end,
			["inventory too large"] = function(p)
				local inv = {}
				for i = 1, Config.INVENTORY_SIZE + 1 do
					inv[i] = item(`big{i}`)
				end
				p.characters[1].inventory = inv
			end,
			["item uid wrong type"] = function(p)
				p.characters[1].inventory[1].uid = 7
			end,
			["item bad rarity"] = function(p)
				p.characters[1].inventory[1].rarity = "Mythic"
			end,
			["affix value NaN"] = function(p)
				p.characters[1].inventory[1].affixes[1].value = 0 / 0
			end,
			["affixes not array"] = function(p)
				p.characters[1].inventory[1].affixes = "none"
			end,
			["unknown gear slot"] = function(p)
				p.characters[1].equipment.Tail = item("tail")
			end,
			["settings wrong type"] = function(p)
				p.settings.autoSalvageCommon = "yes"
			end,
			["activeCharacter out of range"] = function(p)
				p.activeCharacter = 2
			end,
		}
		for name, mutate in cases do
			local raw = validProfile() :: any
			mutate(raw)
			local p, err = Profile.sanitize(raw)
			t.equal(p, nil, name)
			t.expect(type(err) == "string", `{name}: has a reason`)
		end
		local p, err = Profile.sanitize("garbage")
		t.equal(p, nil)
		t.expect(err ~= nil)
	end)

	t.test("sanitize drops duplicate uids with a warning, keeping the worn copy", function()
		local raw = validProfile()
		local second = Profile.newCharacter(CLASS)
		second.inventory = { item("u2"), item("u9") }
		table.insert(raw.characters, second)
		table.insert(raw.characters[1].inventory, 1, item("u1"))

		local p, err, warnings = Profile.sanitize(raw)
		t.equal(err, nil)
		assert(p, "profile")
		t.equal(#warnings, 2, "two duplicates reported")
		t.equal(p.characters[1].equipment.Weapon.uid, "u1", "equipped copy kept")
		local uids = {}
		for _, it in p.characters[1].inventory do
			table.insert(uids, it.uid)
		end
		t.equal(uids, { "u2", "u3" })
		t.equal(#p.characters[2].inventory, 1)
		t.equal(p.characters[2].inventory[1].uid, "u9")
		t.equal(#raw.characters[1].inventory, 3, "input not mutated")
	end)

	t.test("reconcile fills missing fields and keeps unknown ones", function()
		local raw = validProfile() :: any
		raw.settings.effectsQuality = nil
		raw.stats = nil
		raw.characters[1].potions = nil
		table.remove(raw.characters[1].skills)
		raw.futureField = { keep = true }

		local p, err = Profile.sanitize(raw)
		t.equal(err, nil)
		assert(p, "profile")
		Profile.reconcile(p, CLASS)
		t.equal(p.settings.effectsQuality, 2)
		t.equal(p.stats, { runsCompleted = 0, kills = 0, deaths = 0 })
		t.equal(#p.characters[1].potions, Config.POTION_SLOTS)
		t.equal(#p.characters[1].skills, Config.SKILL_SLOTS)
		t.equal((p :: any).futureField, { keep = true })
		t.equal(p.gold, 250, "existing values kept")

		local empty = Profile.reconcile({ version = Config.PROFILE_VERSION } :: any, CLASS)
		t.equal(empty, Profile.new(CLASS), "empty profile reconciles to a new one")
	end)

	t.test("clientView is a deep copy", function()
		local p = validProfile()
		local view = Profile.clientView(p)
		t.equal(view, p)
		view.characters[1].inventory[1].uid = "changed"
		view.settings.lootFilter = "RareUp"
		t.equal(p.characters[1].inventory[1].uid, "u2")
		t.equal(p.settings.lootFilter, "All")
	end)

	t.test("sanitize rejects arrays with holes", function()
		local raw = validProfile() :: any
		-- Keys 1, 3, 5: `#` may report 3 == key count although 2 and 4 are missing.
		raw.characters[1].inventory = { [1] = item("h1"), [3] = item("h3"), [5] = item("h5") }
		local p, err = Profile.sanitize(raw)
		t.equal(p, nil)
		t.expect(err and string.find(err, "inventory", 1, true), "path names the inventory")

		local raw2 = validProfile() :: any
		raw2.characters[1].ownedSkills = { [1] = "A", [3] = "C", [5] = "E" }
		t.equal((Profile.sanitize(raw2)), nil, "string array with holes")
	end)

	t.test("sanitize refuses unknown fields that cannot be saved", function()
		local cases: { [string]: (any) -> () } = {
			["NaN in unknown field"] = function(p)
				p.extra = { score = 0 / 0 }
			end,
			["function value"] = function(p)
				p.characters[1].note = function() end
			end,
			["mixed keys"] = function(p)
				local mixed: { [any]: any } = { 1, 2 }
				mixed.named = true
				p.settings.custom = mixed
			end,
			["non-string key"] = function(p)
				p.stats.byKey = { [true] = 1 }
			end,
			["invalid utf8"] = function(p)
				p.characters[1].inventory[1].label = string.char(0xff, 0xfe)
			end,
			["cycle"] = function(p)
				local loop = {}
				loop.self = loop
				p.extra = loop
			end,
		}
		for name, mutate in cases do
			local raw = validProfile() :: any
			mutate(raw)
			local p, err = Profile.sanitize(raw)
			t.equal(p, nil, name)
			t.expect(err and string.find(err, "profile", 1, true), `{name}: error has a path`)
		end

		local ok = validProfile() :: any
		ok.extra = { nested = { list = { 1, 2, "three" }, flag = false } }
		local p, err = Profile.sanitize(ok)
		t.equal(err, nil, "json-safe unknown field accepted")
		t.equal(p, ok)
	end)
end
