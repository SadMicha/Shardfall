--!strict
-- Rolls items and kill drops. Pure: every random choice goes through the
-- Rng passed in, so the same seed always gives the same items.

local Affixes = require("../Data/Affixes")
local Config = require("../Config")
local ItemBases = require("../Data/ItemBases")
local Rarities = require("../Data/Rarities")
local Rng = require("./Rng")
local Types = require("../Types")

type Rng = Rng.Rng

-- Loot tunables. "Fewer drops, more of them interesting."
local LOOT = table.freeze({
	-- Chance that a normal enemy drops an item (before quantityMult).
	normalDropChance = 0.06,
	-- Item count ranges (scaled by quantityMult, never below 1).
	eliteDrops = { min = 1, max = 2 },
	bossDrops = { min = 3, max = 5 },
	-- Multipliers on RarityDef.dropWeight; rarities not listed keep x1.
	eliteRarityBoost = { Magic = 2.5, Rare = 4 } :: { [Types.Rarity]: number },
	bossRarityBoost = { Magic = 3, Rare = 6 } :: { [Types.Rarity]: number },
	bossGuaranteedRare = true, -- the first boss drop is always Rare
	-- Relative weight of the highest unlocked base band (lower bands weigh 1).
	highestBandWeight = 3,
	-- Unlocked affix tier i is picked with weight i ^ exponent (favours high tiers).
	tierBiasExponent = 1.5,
	-- Relative chance of each item kind when the kind is not forced.
	kindWeights = {
		Weapon = 1,
		OffHand = 1,
		Helmet = 1,
		Chest = 1,
		Gloves = 1,
		Boots = 1,
		Amulet = 0.6,
		Ring = 1.2,
	} :: { [Types.ItemKind]: number },
	-- Gold per kill: (base + perLevel * (areaLevel - 1)) * random(1 +- spread) * mult.
	gold = { base = 3, perLevel = 1.5, spread = 0.3, eliteMult = 3, bossMult = 12 },
})

local KIND_ORDER: { Types.ItemKind } =
	{ "Weapon", "OffHand", "Helmet", "Chest", "Gloves", "Boots", "Amulet", "Ring" }

export type RollOpts = {
	areaLevel: number,
	class: string?,
	rarity: Types.Rarity?, -- forced rarity
	kind: Types.ItemKind?, -- forced kind
	uid: string,
}

export type DropOpts = {
	areaLevel: number,
	class: string?,
	quantityMult: number,
	isElite: boolean,
	isBoss: boolean,
	mintUid: () -> string,
}

-- Data tables are dictionaries; iterate them in a fixed order so a seed
-- always produces the same item regardless of hash order.
local function sortedValues<T>(map: { [string]: T }): { T }
	local ids: { string } = {}
	for id in map do
		table.insert(ids, id)
	end
	table.sort(ids)
	local out: { T } = {}
	for i, id in ids do
		out[i] = map[id]
	end
	return out
end

local BASE_LIST = sortedValues(ItemBases)
local AFFIX_LIST = sortedValues(Affixes)
local RARITY_LIST = sortedValues(Rarities)
table.sort(RARITY_LIST, function(a, b)
	return a.order < b.order
end)

local ItemGen = {}

ItemGen.LOOT = LOOT

-- True when a base suits `class` (class-specific for it, or class-less).
function ItemGen.suitsClass(base: Types.ItemBaseDef, class: string): boolean
	return base.class == nil or base.class == class
end

-- Rarity by RarityDef.dropWeight, optionally multiplied per rarity.
function ItemGen.rollRarity(rng: Rng, boost: { [Types.Rarity]: number }?): Types.Rarity
	local def = rng:weighted(RARITY_LIST, function(r: Types.RarityDef): number
		local mult = if boost then boost[r.id] else nil
		return r.dropWeight * (mult or 1)
	end)
	return def.id
end

function ItemGen.chooseBase(
	rng: Rng,
	ilvl: number,
	class: string?,
	kind: Types.ItemKind?
): Types.ItemBaseDef
	local eligible: { Types.ItemBaseDef } = {}
	for _, base in BASE_LIST do
		if base.minLevel <= ilvl and (kind == nil or base.kind == kind) then
			table.insert(eligible, base)
		end
	end
	if #eligible == 0 then
		-- Below every band (should not happen with bands starting at 1):
		-- fall back to the lowest band.
		local lowest = math.huge
		for _, base in BASE_LIST do
			if kind == nil or base.kind == kind then
				lowest = math.min(lowest, base.minLevel)
			end
		end
		for _, base in BASE_LIST do
			if (kind == nil or base.kind == kind) and base.minLevel == lowest then
				table.insert(eligible, base)
			end
		end
	end
	assert(#eligible > 0, "ItemGen: no item base for the requested kind")

	-- Class bias: CLASS_BIAS of drops suit the class, the rest do not
	-- (when the requested kind has bases on both sides).
	local pool = eligible
	if class ~= nil then
		local wantSuit = rng:chance(Config.CLASS_BIAS)
		local filtered: { Types.ItemBaseDef } = {}
		for _, base in eligible do
			if ItemGen.suitsClass(base, class) == wantSuit then
				table.insert(filtered, base)
			end
		end
		if #filtered > 0 then
			pool = filtered
		end
	end

	local chosenKind: Types.ItemKind
	if kind ~= nil then
		chosenKind = kind
	else
		local kinds: { Types.ItemKind } = {}
		for _, k in KIND_ORDER do
			for _, base in pool do
				if base.kind == k then
					table.insert(kinds, k)
					break
				end
			end
		end
		chosenKind = rng:weighted(kinds, function(k: Types.ItemKind): number
			return LOOT.kindWeights[k] or 1
		end)
	end

	local ofKind: { Types.ItemBaseDef } = {}
	local top = -math.huge
	for _, base in pool do
		if base.kind == chosenKind then
			table.insert(ofKind, base)
			top = math.max(top, base.minLevel)
		end
	end
	return rng:weighted(ofKind, function(base: Types.ItemBaseDef): number
		return if base.minLevel == top then LOOT.highestBandWeight else 1
	end)
end

-- Rolls one affix: a tier unlocked by ilvl (weighted toward the highest),
-- then a value inside that tier. Integer affixes roll whole numbers; the
-- others are rounded to one decimal.
function ItemGen.rollAffix(rng: Rng, def: Types.AffixDef, ilvl: number): Types.AffixRoll
	local unlocked: { number } = {}
	for i, tier in def.tiers do
		if tier.minLevel <= ilvl then
			table.insert(unlocked, i)
		end
	end
	if #unlocked == 0 then
		unlocked = { 1 }
	end
	local tierIndex = rng:weighted(unlocked, function(i: number): number
		return i ^ LOOT.tierBiasExponent
	end)
	local tier = def.tiers[tierIndex]
	local value: number
	if def.integer then
		value = rng:nextInt(tier.min, tier.max)
	else
		local raw = rng:nextRange(tier.min, tier.max)
		value = math.clamp(math.floor(raw * 10 + 0.5) / 10, tier.min, tier.max)
	end
	return { id = def.id, tier = tierIndex, value = value }
end

-- Rolls `count` distinct affixes valid for `kind`. Prefixes and suffixes
-- are each capped at ceil(count / 2) while the other side still has options.
function ItemGen.rollAffixes(
	rng: Rng,
	kind: Types.ItemKind,
	ilvl: number,
	count: number
): { Types.AffixRoll }
	local out: { Types.AffixRoll } = {}
	local used: { [string]: boolean } = {}
	local cap = math.ceil(count / 2)
	local prefixes, suffixes = 0, 0
	for _ = 1, count do
		local candidates: { Types.AffixDef } = {}
		local fallback: { Types.AffixDef } = {}
		for _, def in AFFIX_LIST do
			if not used[def.id] and table.find(def.kinds, kind) ~= nil then
				table.insert(fallback, def)
				local sideCount = if def.kind == "Prefix" then prefixes else suffixes
				if sideCount < cap then
					table.insert(candidates, def)
				end
			end
		end
		if #candidates == 0 then
			candidates = fallback
		end
		if #candidates == 0 then
			break
		end
		local def = rng:weighted(candidates, function(d: Types.AffixDef): number
			return d.weight
		end)
		used[def.id] = true
		if def.kind == "Prefix" then
			prefixes += 1
		else
			suffixes += 1
		end
		table.insert(out, ItemGen.rollAffix(rng, def, ilvl))
	end
	return out
end

-- Rolls one item. Item level = area level (at least 1).
function ItemGen.roll(rng: Rng, opts: RollOpts): Types.ItemInstance
	local ilvl = math.max(1, math.floor(opts.areaLevel))
	local rarity = opts.rarity or ItemGen.rollRarity(rng)
	local rarityDef = Rarities[rarity]
	assert(rarityDef ~= nil, `ItemGen: unknown rarity {rarity}`)
	local base = ItemGen.chooseBase(rng, ilvl, opts.class, opts.kind)
	local count = rng:nextInt(rarityDef.affixes.min, rarityDef.affixes.max)
	return {
		uid = opts.uid,
		base = base.id,
		ilvl = ilvl,
		rarity = rarity,
		affixes = ItemGen.rollAffixes(rng, base.kind, ilvl, count),
		stability = rarityDef.stability,
	}
end

-- Scales a drop count by quantityMult; the fractional part becomes a chance.
local function scaleCount(rng: Rng, count: number, mult: number): number
	local total = count * math.max(0, mult)
	local n = math.floor(total)
	if rng:chance(total - n) then
		n += 1
	end
	return n
end

-- Items dropped by one kill.
function ItemGen.rollDrops(rng: Rng, opts: DropOpts): { Types.ItemInstance }
	local count: number
	local boost: { [Types.Rarity]: number }? = nil
	if opts.isBoss then
		count = math.max(
			1,
			scaleCount(rng, rng:nextInt(LOOT.bossDrops.min, LOOT.bossDrops.max), opts.quantityMult)
		)
		boost = LOOT.bossRarityBoost
	elseif opts.isElite then
		count = math.max(
			1,
			scaleCount(
				rng,
				rng:nextInt(LOOT.eliteDrops.min, LOOT.eliteDrops.max),
				opts.quantityMult
			)
		)
		boost = LOOT.eliteRarityBoost
	else
		count = if rng:chance(LOOT.normalDropChance * opts.quantityMult) then 1 else 0
	end

	local drops: { Types.ItemInstance } = {}
	for i = 1, count do
		local rarity: Types.Rarity
		if opts.isBoss and LOOT.bossGuaranteedRare and i == 1 then
			rarity = "Rare"
		else
			rarity = ItemGen.rollRarity(rng, boost)
		end
		table.insert(
			drops,
			ItemGen.roll(rng, {
				areaLevel = opts.areaLevel,
				class = opts.class,
				rarity = rarity,
				uid = opts.mintUid(),
			})
		)
	end
	return drops
end

-- Gold dropped by one kill (always at least 1).
function ItemGen.goldFor(rng: Rng, areaLevel: number, isElite: boolean, isBoss: boolean): number
	local g = LOOT.gold
	local amount = (g.base + g.perLevel * (math.max(1, areaLevel) - 1))
		* rng:nextRange(1 - g.spread, 1 + g.spread)
	if isBoss then
		amount *= g.bossMult
	elseif isElite then
		amount *= g.eliteMult
	end
	return math.max(1, math.floor(amount + 0.5))
end

return table.freeze(ItemGen)
