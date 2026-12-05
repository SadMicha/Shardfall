--!strict
-- Affixes: one stat each, 6 tiers gated by item level (tier 1 = weakest).
-- Prefixes carry life, mana, armour and damage; suffixes carry speed,
-- regeneration, crit chance, resistances and utility.

local Types = require("../Types")

-- Item level needed for tiers 1..6 (matches the base bands 1 / 8 / 16).
local TIER_LEVELS = { 1, 8, 16, 26, 38, 50 }

-- Builds the 6 tiers from {min, max} pairs, weakest first.
local function tiers(rolls: { { number } }): { Types.AffixTier }
	assert(#rolls == #TIER_LEVELS, "an affix needs exactly 6 tiers")
	local out: { Types.AffixTier } = {}
	for i, roll in rolls do
		out[i] = table.freeze({ minLevel = TIER_LEVELS[i], min = roll[1], max = roll[2] })
	end
	return table.freeze(out)
end

local ARMOUR: { Types.ItemKind } = { "Helmet", "Chest", "Gloves", "Boots", "OffHand" }
local RESIST_KINDS: { Types.ItemKind } =
	{ "Helmet", "Chest", "Gloves", "Boots", "OffHand", "Amulet", "Ring" }
local ELEMENT_KINDS: { Types.ItemKind } = { "Weapon", "OffHand", "Gloves", "Amulet", "Ring" }

local defs: { [string]: Types.AffixDef } = {
	----------------------------------------------------------------------
	-- Prefixes
	----------------------------------------------------------------------
	Sturdy = {
		id = "Sturdy",
		name = "Sturdy",
		stat = "MaxHealth",
		kind = "Prefix",
		kinds = { "Helmet", "Chest", "Gloves", "Boots", "OffHand", "Amulet", "Ring" },
		weight = 100,
		integer = true,
		tiers = tiers({ { 5, 10 }, { 11, 20 }, { 21, 32 }, { 33, 46 }, { 47, 62 }, { 63, 80 } }),
	},
	Mystic = {
		id = "Mystic",
		name = "Mystic",
		stat = "MaxMana",
		kind = "Prefix",
		kinds = { "Weapon", "OffHand", "Helmet", "Amulet", "Ring" },
		weight = 80,
		integer = true,
		tiers = tiers({ { 4, 8 }, { 9, 15 }, { 16, 24 }, { 25, 34 }, { 35, 46 }, { 47, 60 } }),
	},
	Reinforced = {
		id = "Reinforced",
		name = "Reinforced",
		stat = "Armor",
		kind = "Prefix",
		kinds = ARMOUR,
		weight = 100,
		integer = true,
		tiers = tiers({ { 6, 12 }, { 13, 24 }, { 25, 40 }, { 41, 60 }, { 61, 85 }, { 86, 115 } }),
	},
	Arcane = {
		id = "Arcane",
		name = "Arcane",
		stat = "SpellDamageFlat",
		kind = "Prefix",
		kinds = { "Weapon", "OffHand", "Gloves", "Amulet", "Ring" },
		weight = 90,
		integer = true,
		tiers = tiers({ { 1, 2 }, { 3, 4 }, { 5, 7 }, { 8, 10 }, { 11, 14 }, { 15, 19 } }),
	},
	Empowered = {
		id = "Empowered",
		name = "Empowered",
		stat = "DamagePct",
		kind = "Prefix",
		kinds = { "Weapon", "OffHand", "Amulet" },
		weight = 70,
		integer = true,
		tiers = tiers({ { 4, 8 }, { 9, 14 }, { 15, 20 }, { 21, 27 }, { 28, 35 }, { 36, 45 } }),
	},
	Blazing = {
		id = "Blazing",
		name = "Blazing",
		stat = "FireDamagePct",
		kind = "Prefix",
		kinds = ELEMENT_KINDS,
		weight = 60,
		integer = true,
		tiers = tiers({ { 5, 9 }, { 10, 15 }, { 16, 22 }, { 23, 30 }, { 31, 40 }, { 41, 52 } }),
	},
	Frozen = {
		id = "Frozen",
		name = "Frozen",
		stat = "ColdDamagePct",
		kind = "Prefix",
		kinds = ELEMENT_KINDS,
		weight = 60,
		integer = true,
		tiers = tiers({ { 5, 9 }, { 10, 15 }, { 16, 22 }, { 23, 30 }, { 31, 40 }, { 41, 52 } }),
	},
	Charged = {
		id = "Charged",
		name = "Charged",
		stat = "LightningDamagePct",
		kind = "Prefix",
		kinds = ELEMENT_KINDS,
		weight = 60,
		integer = true,
		tiers = tiers({ { 5, 9 }, { 10, 15 }, { 16, 22 }, { 23, 30 }, { 31, 40 }, { 41, 52 } }),
	},
	Brutal = {
		id = "Brutal",
		name = "Brutal",
		stat = "CritDamagePct",
		kind = "Prefix",
		kinds = { "Weapon", "Gloves", "Amulet" },
		weight = 50,
		integer = true,
		tiers = tiers({ { 6, 10 }, { 11, 16 }, { 17, 23 }, { 24, 31 }, { 32, 40 }, { 41, 50 } }),
	},

	----------------------------------------------------------------------
	-- Suffixes
	----------------------------------------------------------------------
	OfMending = {
		id = "OfMending",
		name = "of Mending",
		stat = "HealthRegen",
		kind = "Suffix",
		kinds = { "Helmet", "Chest", "Amulet", "Ring" },
		weight = 70,
		integer = false,
		tiers = tiers({
			{ 0.3, 0.6 },
			{ 0.7, 1.2 },
			{ 1.3, 2 },
			{ 2.1, 3 },
			{ 3.1, 4.2 },
			{ 4.3, 5.6 },
		}),
	},
	OfClarity = {
		id = "OfClarity",
		name = "of Clarity",
		stat = "ManaRegen",
		kind = "Suffix",
		kinds = { "Weapon", "OffHand", "Helmet", "Amulet", "Ring" },
		weight = 80,
		integer = false,
		tiers = tiers({
			{ 0.4, 0.8 },
			{ 0.9, 1.4 },
			{ 1.5, 2.2 },
			{ 2.3, 3.1 },
			{ 3.2, 4.2 },
			{ 4.3, 5.5 },
		}),
	},
	OfHaste = {
		id = "OfHaste",
		name = "of Haste",
		stat = "AttackSpeedPct",
		kind = "Suffix",
		kinds = { "Weapon", "Gloves", "Ring" },
		weight = 60,
		integer = true,
		tiers = tiers({ { 3, 5 }, { 6, 8 }, { 9, 11 }, { 12, 14 }, { 15, 17 }, { 18, 21 } }),
	},
	OfSwiftness = {
		id = "OfSwiftness",
		name = "of Swiftness",
		stat = "MoveSpeedPct",
		kind = "Suffix",
		kinds = { "Boots" },
		weight = 80,
		integer = true,
		tiers = tiers({ { 3, 5 }, { 6, 8 }, { 9, 11 }, { 12, 14 }, { 15, 17 }, { 18, 20 } }),
	},
	OfFocus = {
		id = "OfFocus",
		name = "of Focus",
		stat = "CooldownRecoveryPct",
		kind = "Suffix",
		kinds = { "OffHand", "Helmet", "Amulet", "Ring" },
		weight = 50,
		integer = true,
		tiers = tiers({ { 2, 3 }, { 4, 5 }, { 6, 7 }, { 8, 10 }, { 11, 13 }, { 14, 16 } }),
	},
	OfPrecision = {
		id = "OfPrecision",
		name = "of Precision",
		stat = "CritChancePct",
		kind = "Suffix",
		kinds = { "Weapon", "Gloves", "Amulet", "Ring" },
		weight = 60,
		integer = true,
		tiers = tiers({ { 1, 2 }, { 2, 3 }, { 3, 4 }, { 4, 5 }, { 5, 6 }, { 6, 8 } }),
	},
	OfTheEmber = {
		id = "OfTheEmber",
		name = "of the Ember",
		stat = "FireResPct",
		kind = "Suffix",
		kinds = RESIST_KINDS,
		weight = 80,
		integer = true,
		tiers = tiers({ { 4, 8 }, { 9, 14 }, { 15, 20 }, { 21, 27 }, { 28, 34 }, { 35, 42 } }),
	},
	OfTheGlacier = {
		id = "OfTheGlacier",
		name = "of the Glacier",
		stat = "ColdResPct",
		kind = "Suffix",
		kinds = RESIST_KINDS,
		weight = 80,
		integer = true,
		tiers = tiers({ { 4, 8 }, { 9, 14 }, { 15, 20 }, { 21, 27 }, { 28, 34 }, { 35, 42 } }),
	},
	OfTheStorm = {
		id = "OfTheStorm",
		name = "of the Storm",
		stat = "LightningResPct",
		kind = "Suffix",
		kinds = RESIST_KINDS,
		weight = 80,
		integer = true,
		tiers = tiers({ { 4, 8 }, { 9, 14 }, { 15, 20 }, { 21, 27 }, { 28, 34 }, { 35, 42 } }),
	},
	OfTheAntidote = {
		id = "OfTheAntidote",
		name = "of the Antidote",
		stat = "PoisonResPct",
		kind = "Suffix",
		kinds = RESIST_KINDS,
		weight = 60,
		integer = true,
		tiers = tiers({ { 4, 8 }, { 9, 14 }, { 15, 20 }, { 21, 27 }, { 28, 34 }, { 35, 42 } }),
	},
	OfTheFlask = {
		id = "OfTheFlask",
		name = "of the Flask",
		stat = "PotionChargesPct",
		kind = "Suffix",
		kinds = { "Chest", "Boots", "Amulet", "Ring" },
		weight = 40,
		integer = true,
		tiers = tiers({ { 5, 9 }, { 10, 15 }, { 16, 22 }, { 23, 30 }, { 31, 40 }, { 41, 50 } }),
	},
}

return table.freeze(defs)
