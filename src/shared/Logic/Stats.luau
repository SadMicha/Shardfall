--!strict
-- Stat blocks: item stats, character totals, comparisons and the
-- "is this an upgrade" heuristic used by the loot filter.
-- The ClassDef is passed in; this module never requires Data/Classes.

local Affixes = require("../Data/Affixes")
local Config = require("../Config")
local ItemBases = require("../Data/ItemBases")
local Types = require("../Types")

local GEAR_SLOTS: { Types.GearSlot } =
	{ "Weapon", "OffHand", "Helmet", "Chest", "Gloves", "Boots", "Amulet", "Ring1", "Ring2" }

local RESISTANCES: { Types.StatId } =
	{ "FireResPct", "ColdResPct", "LightningResPct", "PoisonResPct" }

-- Upgrade heuristic: the rough worth of ONE point of each stat, scaled so
-- that 1 score ~ 1% more damage. An item's score is the weighted sum of its
-- stats; a candidate is an upgrade when it scores higher than what is worn
-- in that slot. Deliberately simple and class-agnostic: good enough to hide
-- obvious junk under "upgrades only", not a build optimiser.
local STAT_WEIGHTS: { [Types.StatId]: number } = {
	MaxHealth = 0.5,
	MaxMana = 0.4,
	HealthRegen = 3,
	ManaRegen = 3,
	Armor = 0.3,
	MoveSpeedPct = 1.5,
	AttackSpeedPct = 1.2,
	CooldownRecoveryPct = 1.5,
	SpellDamageFlat = 2,
	DamagePct = 1,
	FireDamagePct = 0.6,
	ColdDamagePct = 0.6,
	LightningDamagePct = 0.6,
	CritChancePct = 2,
	CritDamagePct = 0.5,
	FireResPct = 0.4,
	ColdResPct = 0.4,
	LightningResPct = 0.4,
	PoisonResPct = 0.4,
	PotionChargesPct = 0.3,
}

local Stats = {}

Stats.GEAR_SLOTS = GEAR_SLOTS
Stats.STAT_WEIGHTS = STAT_WEIGHTS

-- A stat's value; missing stats are 0.
function Stats.get(block: Types.StatBlock, id: Types.StatId): number
	return block[id] or 0
end

-- Adds `source` (times `scale`, default 1) into `target` in place.
function Stats.addInto(target: Types.StatBlock, source: Types.StatBlock, scale: number?)
	local s = scale or 1
	for id, value in source do
		target[id] = (target[id] or 0) + value * s
	end
end

-- Implicit of the base plus every affix roll. Unknown ids are ignored.
function Stats.itemStats(item: Types.ItemInstance): Types.StatBlock
	local out: Types.StatBlock = {}
	local base = ItemBases[item.base]
	if base and base.implicit then
		Stats.addInto(out, base.implicit)
	end
	for _, roll in item.affixes do
		local def = Affixes[roll.id]
		if def then
			out[def.stat] = (out[def.stat] or 0) + roll.value
		end
	end
	return out
end

-- Character totals: class base + per level above 1 + gear + extra blocks
-- (potions, buffs). Resistances are capped at Config.RESISTANCE_CAP.
function Stats.compute(
	classDef: Types.ClassDef,
	level: number,
	equipment: { [Types.GearSlot]: Types.ItemInstance },
	extra: { Types.StatBlock }?
): Types.StatBlock
	local out: Types.StatBlock = {}
	Stats.addInto(out, classDef.baseStats)
	Stats.addInto(out, classDef.statsPerLevel, math.max(0, level - 1))
	-- Fixed slot order keeps floating-point sums identical on every machine.
	for _, slot in GEAR_SLOTS do
		local item = equipment[slot]
		if item then
			Stats.addInto(out, Stats.itemStats(item))
		end
	end
	if extra then
		for _, block in extra do
			Stats.addInto(out, block)
		end
	end
	for _, res in RESISTANCES do
		local value = out[res]
		if value and value > Config.RESISTANCE_CAP then
			out[res] = Config.RESISTANCE_CAP
		end
	end
	return out
end

-- Per-stat change from wearing `candidate` instead of `equipped`
-- (positive = green arrow, negative = red). Unchanged stats are omitted.
function Stats.compare(
	candidate: Types.ItemInstance,
	equipped: Types.ItemInstance?
): { [Types.StatId]: number }
	local deltas: { [Types.StatId]: number } = {}
	local new = Stats.itemStats(candidate)
	local old: Types.StatBlock = if equipped then Stats.itemStats(equipped) else {}
	for id, value in new do
		deltas[id] = value - (old[id] or 0)
	end
	for id, value in old do
		if new[id] == nil then
			deltas[id] = -value
		end
	end
	for id, delta in deltas do
		if math.abs(delta) < 1e-9 then
			deltas[id] = nil
		end
	end
	return deltas
end

-- Weighted sum of a stat block (see STAT_WEIGHTS).
function Stats.score(block: Types.StatBlock): number
	local total = 0
	for id, value in block do
		total += value * (STAT_WEIGHTS[id] or 0)
	end
	return total
end

function Stats.itemScore(item: Types.ItemInstance): number
	return Stats.score(Stats.itemStats(item))
end

-- Upgrade heuristic for the "upgrades only" filter: anything beats an
-- empty slot; otherwise the candidate must score strictly higher.
function Stats.isUpgrade(candidate: Types.ItemInstance, equipped: Types.ItemInstance?): boolean
	if equipped == nil then
		return true
	end
	return Stats.itemScore(candidate) > Stats.itemScore(equipped)
end

return table.freeze(Stats)
