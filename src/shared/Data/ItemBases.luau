--!strict
-- Item bases: what an item is before affixes. Level bands start at 1, 8 and 16.
-- `class` = the class the base suits (drives the 70% class bias); nil = any.

local Types = require("../Types")

local defs: { [string]: Types.ItemBaseDef } = {
	-- Weapons: Arcanist
	ApprenticeWand = {
		id = "ApprenticeWand",
		name = "Apprentice Wand",
		kind = "Weapon",
		class = "Arcanist",
		minLevel = 1,
		implicit = { SpellDamageFlat = 2 },
	},
	ShardWand = {
		id = "ShardWand",
		name = "Shard Wand",
		kind = "Weapon",
		class = "Arcanist",
		minLevel = 8,
		implicit = { SpellDamageFlat = 5, CritChancePct = 2 },
	},
	StormStaff = {
		id = "StormStaff",
		name = "Storm Staff",
		kind = "Weapon",
		class = "Arcanist",
		minLevel = 16,
		implicit = { SpellDamageFlat = 9, DamagePct = 8 },
	},
	-- Weapons: Warden
	IronSword = {
		id = "IronSword",
		name = "Iron Sword",
		kind = "Weapon",
		class = "Warden",
		minLevel = 1,
		implicit = { SpellDamageFlat = 3 },
	},
	WardenAxe = {
		id = "WardenAxe",
		name = "Warden Axe",
		kind = "Weapon",
		class = "Warden",
		minLevel = 10,
		implicit = { SpellDamageFlat = 7, CritDamagePct = 10 },
	},
	-- Weapons: Ranger
	ShortBow = {
		id = "ShortBow",
		name = "Short Bow",
		kind = "Weapon",
		class = "Ranger",
		minLevel = 1,
		implicit = { SpellDamageFlat = 2, AttackSpeedPct = 5 },
	},
	Longbow = {
		id = "Longbow",
		name = "Longbow",
		kind = "Weapon",
		class = "Ranger",
		minLevel = 12,
		implicit = { SpellDamageFlat = 7, AttackSpeedPct = 8 },
	},

	-- Off-hands: Arcanist
	ChippedOrb = {
		id = "ChippedOrb",
		name = "Chipped Orb",
		kind = "OffHand",
		class = "Arcanist",
		minLevel = 1,
		implicit = { MaxMana = 10 },
	},
	RunedTome = {
		id = "RunedTome",
		name = "Runed Tome",
		kind = "OffHand",
		class = "Arcanist",
		minLevel = 8,
		implicit = { MaxMana = 15, CooldownRecoveryPct = 4 },
	},
	StarOrb = {
		id = "StarOrb",
		name = "Star Orb",
		kind = "OffHand",
		class = "Arcanist",
		minLevel = 16,
		implicit = { MaxMana = 25, SpellDamageFlat = 3 },
	},
	-- Off-hands: Warden / Ranger
	Buckler = {
		id = "Buckler",
		name = "Buckler",
		kind = "OffHand",
		class = "Warden",
		minLevel = 1,
		implicit = { Armor = 12 },
	},
	KiteShield = {
		id = "KiteShield",
		name = "Kite Shield",
		kind = "OffHand",
		class = "Warden",
		minLevel = 10,
		implicit = { Armor = 30, MaxHealth = 10 },
	},
	Quiver = {
		id = "Quiver",
		name = "Quiver",
		kind = "OffHand",
		class = "Ranger",
		minLevel = 1,
		implicit = { AttackSpeedPct = 4 },
	},

	-- Helmets
	LeatherCap = {
		id = "LeatherCap",
		name = "Leather Cap",
		kind = "Helmet",
		minLevel = 1,
		implicit = { Armor = 6 },
	},
	IronHelm = {
		id = "IronHelm",
		name = "Iron Helm",
		kind = "Helmet",
		minLevel = 8,
		implicit = { Armor = 16 },
	},
	ShardCirclet = {
		id = "ShardCirclet",
		name = "Shard Circlet",
		kind = "Helmet",
		minLevel = 16,
		implicit = { Armor = 18, MaxMana = 12 },
	},

	-- Chests
	QuiltedRobe = {
		id = "QuiltedRobe",
		name = "Quilted Robe",
		kind = "Chest",
		minLevel = 1,
		implicit = { Armor = 10, MaxMana = 5 },
	},
	ChainVest = {
		id = "ChainVest",
		name = "Chain Vest",
		kind = "Chest",
		minLevel = 8,
		implicit = { Armor = 28 },
	},
	GlyphwovenRobe = {
		id = "GlyphwovenRobe",
		name = "Glyphwoven Robe",
		kind = "Chest",
		class = "Arcanist",
		minLevel = 16,
		implicit = { Armor = 30, MaxMana = 20 },
	},

	-- Gloves
	ClothWraps = {
		id = "ClothWraps",
		name = "Cloth Wraps",
		kind = "Gloves",
		minLevel = 1,
		implicit = { Armor = 4 },
	},
	StuddedGloves = {
		id = "StuddedGloves",
		name = "Studded Gloves",
		kind = "Gloves",
		minLevel = 8,
		implicit = { Armor = 12 },
	},
	SilkGauntlets = {
		id = "SilkGauntlets",
		name = "Silk Gauntlets",
		kind = "Gloves",
		minLevel = 16,
		implicit = { Armor = 14, AttackSpeedPct = 3 },
	},

	-- Boots
	SoftBoots = {
		id = "SoftBoots",
		name = "Soft Boots",
		kind = "Boots",
		minLevel = 1,
		implicit = { Armor = 4 },
	},
	TravelerBoots = {
		id = "TravelerBoots",
		name = "Traveler Boots",
		kind = "Boots",
		minLevel = 8,
		implicit = { Armor = 10, MoveSpeedPct = 3 },
	},
	RiftStriders = {
		id = "RiftStriders",
		name = "Rift Striders",
		kind = "Boots",
		minLevel = 16,
		implicit = { Armor = 16, MoveSpeedPct = 5 },
	},

	-- Amulets
	CopperPendant = {
		id = "CopperPendant",
		name = "Copper Pendant",
		kind = "Amulet",
		minLevel = 1,
		implicit = { MaxHealth = 8 },
	},
	JadeAmulet = {
		id = "JadeAmulet",
		name = "Jade Amulet",
		kind = "Amulet",
		minLevel = 8,
		implicit = { MaxMana = 12 },
	},
	ShardTalisman = {
		id = "ShardTalisman",
		name = "Shard Talisman",
		kind = "Amulet",
		minLevel = 16,
		implicit = { DamagePct = 6 },
	},

	-- Rings
	IronBand = {
		id = "IronBand",
		name = "Iron Band",
		kind = "Ring",
		minLevel = 1,
		implicit = { MaxHealth = 5 },
	},
	OpalRing = {
		id = "OpalRing",
		name = "Opal Ring",
		kind = "Ring",
		minLevel = 8,
		implicit = { ManaRegen = 0.5 },
	},
	PrismRing = {
		id = "PrismRing",
		name = "Prism Ring",
		kind = "Ring",
		minLevel = 16,
		implicit = { FireResPct = 5, ColdResPct = 5, LightningResPct = 5 },
	},
}

return table.freeze(defs)
