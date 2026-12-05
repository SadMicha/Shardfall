--!strict
-- Pure text formatting for stats and items (tooltips, stat lists, results).
-- No Roblox types: everything returns strings or plain tables so it runs
-- under Lune and is covered by tests/StatText.spec.luau.

local Affixes = require("../Data/Affixes")
local ItemBases = require("../Data/ItemBases")
local Stats = require("./Stats")
local Types = require("../Types")

export type ItemLine = {
	stat: Types.StatId,
	text: string, -- "+12 Max Health"
	implicit: boolean, -- true for the base's implicit, false for rolled affixes
	tier: number?, -- affix tier (1 = weakest); nil for implicits
}

export type DeltaLine = {
	stat: Types.StatId,
	text: string, -- signed change, e.g. "+12 Max Health" or "-3% Crit Chance"
	delta: number,
	better: boolean, -- true = green up arrow, false = red down arrow
	arrow: string, -- "▲" or "▼"
}

local ARROW_UP = "▲"
local ARROW_DOWN = "▼"

-- Display order of stats in lists and comparisons.
local STAT_ORDER: { Types.StatId } = {
	"MaxHealth",
	"MaxMana",
	"HealthRegen",
	"ManaRegen",
	"Armor",
	"SpellDamageFlat",
	"DamagePct",
	"FireDamagePct",
	"ColdDamagePct",
	"LightningDamagePct",
	"CritChancePct",
	"CritDamagePct",
	"AttackSpeedPct",
	"CooldownRecoveryPct",
	"MoveSpeedPct",
	"FireResPct",
	"ColdResPct",
	"LightningResPct",
	"PoisonResPct",
	"PotionChargesPct",
}

local STAT_NAMES: { [Types.StatId]: string } = {
	MaxHealth = "Max Health",
	MaxMana = "Max Mana",
	HealthRegen = "Health Regen",
	ManaRegen = "Mana Regen",
	Armor = "Armor",
	MoveSpeedPct = "Move Speed",
	AttackSpeedPct = "Attack Speed",
	CooldownRecoveryPct = "Cooldown Recovery",
	SpellDamageFlat = "Spell Damage",
	DamagePct = "Damage",
	FireDamagePct = "Fire Damage",
	ColdDamagePct = "Cold Damage",
	LightningDamagePct = "Lightning Damage",
	CritChancePct = "Crit Chance",
	CritDamagePct = "Crit Damage",
	FireResPct = "Fire Resistance",
	ColdResPct = "Cold Resistance",
	LightningResPct = "Lightning Resistance",
	PoisonResPct = "Poison Resistance",
	PotionChargesPct = "Potion Charges",
}

local PER_SECOND: { [Types.StatId]: boolean } = {
	HealthRegen = true,
	ManaRegen = true,
}

local SLOT_NAMES: { [Types.GearSlot]: string } = {
	Weapon = "Weapon",
	OffHand = "Off-hand",
	Helmet = "Helmet",
	Chest = "Chest",
	Gloves = "Gloves",
	Boots = "Boots",
	Amulet = "Amulet",
	Ring1 = "Ring 1",
	Ring2 = "Ring 2",
}

local StatText = {}

StatText.STAT_ORDER = STAT_ORDER
StatText.ARROW_UP = ARROW_UP
StatText.ARROW_DOWN = ARROW_DOWN

-- One decimal at most, no trailing ".0": 12 -> "12", 1.25 -> "1.3", 0.04 -> "0".
function StatText.formatNumber(value: number): string
	local rounded = math.floor(math.abs(value) * 10 + 0.5) / 10
	local text = string.format("%.1f", rounded)
	text = string.gsub(text, "%.0$", "")
	if value < 0 and rounded > 0 then
		return "-" .. text
	end
	return text
end

-- Integer with thousands separators: 12345 -> "12,345".
function StatText.formatInt(value: number): string
	local n = math.floor(math.abs(value) + 0.5)
	local text = tostring(n)
	local out = text
	repeat
		local replaced
		out, replaced = string.gsub(out, "^(%d+)(%d%d%d)", "%1,%2")
	until replaced == 0
	if value < 0 and n > 0 then
		return "-" .. out
	end
	return out
end

-- Seconds as "m:ss" (or "h:mm:ss" from one hour).
function StatText.formatTime(seconds: number): string
	local total = math.max(0, math.floor(seconds + 0.5))
	local h = total // 3600
	local m = (total % 3600) // 60
	local s = total % 60
	if h > 0 then
		return string.format("%d:%02d:%02d", h, m, s)
	end
	return string.format("%d:%02d", m, s)
end

function StatText.isPercent(stat: Types.StatId): boolean
	return string.sub(stat, -3) == "Pct"
end

function StatText.statName(stat: Types.StatId): string
	return STAT_NAMES[stat] or tostring(stat)
end

function StatText.slotName(slot: Types.GearSlot): string
	return SLOT_NAMES[slot] or tostring(slot)
end

-- "+12 Max Health", "+8% Fire Damage", "+1.2 Health Regen/s".
-- Negative values read "-5% Move Speed". `signed = false` drops the sign
-- (for totals such as "Armor 120").
function StatText.statLine(stat: Types.StatId, value: number, signed: boolean?): string
	local number = StatText.formatNumber(value)
	if signed ~= false and string.sub(number, 1, 1) ~= "-" then
		number = "+" .. number
	end
	local unit = if StatText.isPercent(stat) then "%" else ""
	local suffix = if PER_SECOND[stat] then "/s" else ""
	return `{number}{unit} {StatText.statName(stat)}{suffix}`
end

-- The base name of an item ("Apprentice Wand"); the id when the base is unknown.
function StatText.itemName(item: Types.ItemInstance): string
	local base = ItemBases[item.base]
	return if base then base.name else item.base
end

-- Level an item needs to be worn (0 when the base is unknown).
function StatText.requiredLevel(item: Types.ItemInstance): number
	local base = ItemBases[item.base]
	return if base then base.minLevel else 0
end

local function orderIndex(stat: Types.StatId): number
	return table.find(STAT_ORDER, stat) or (#STAT_ORDER + 1)
end

-- Implicit lines first (display order), then affixes in roll order.
function StatText.itemLines(item: Types.ItemInstance): { ItemLine }
	local lines: { ItemLine } = {}
	local base = ItemBases[item.base]
	if base and base.implicit then
		local implicit: { ItemLine } = {}
		for stat, value in base.implicit do
			table.insert(
				implicit,
				{ stat = stat, text = StatText.statLine(stat, value), implicit = true, tier = nil }
			)
		end
		table.sort(implicit, function(a, b)
			return orderIndex(a.stat) < orderIndex(b.stat)
		end)
		table.move(implicit, 1, #implicit, #lines + 1, lines)
	end
	for _, roll in item.affixes do
		local def = Affixes[roll.id]
		if def then
			table.insert(lines, {
				stat = def.stat,
				text = StatText.statLine(def.stat, roll.value),
				implicit = false,
				tier = roll.tier,
			})
		end
	end
	return lines
end

-- Per-stat differences (Stats.compare output) as signed lines with an arrow.
function StatText.compareLines(deltas: { [Types.StatId]: number }): { DeltaLine }
	local lines: { DeltaLine } = {}
	for stat, delta in deltas do
		local better = delta > 0
		table.insert(lines, {
			stat = stat,
			text = StatText.statLine(stat, delta),
			delta = delta,
			better = better,
			arrow = if better then ARROW_UP else ARROW_DOWN,
		})
	end
	table.sort(lines, function(a, b)
		return orderIndex(a.stat) < orderIndex(b.stat)
	end)
	return lines
end

-- Convenience: compare a candidate against what is worn and format it.
function StatText.compareItems(
	candidate: Types.ItemInstance,
	equipped: Types.ItemInstance?
): { DeltaLine }
	return StatText.compareLines(Stats.compare(candidate, equipped))
end

-- Short label for a button: "Frost Nova" -> "FN", "Frostbolt" -> "Fr".
function StatText.abbreviation(name: string): string
	local words: { string } = {}
	for word in string.gmatch(name, "%S+") do
		table.insert(words, word)
	end
	if #words == 0 then
		return ""
	end
	if #words == 1 then
		return string.upper(string.sub(words[1], 1, 1)) .. string.lower(string.sub(words[1], 2, 2))
	end
	return string.upper(string.sub(words[1], 1, 1)) .. string.upper(string.sub(words[2], 1, 1))
end

return table.freeze(StatText)
