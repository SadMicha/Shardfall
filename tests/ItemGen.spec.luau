--!strict
local Affixes = require("../src/shared/Data/Affixes")
local Config = require("../src/shared/Config")
local ItemBases = require("../src/shared/Data/ItemBases")
local ItemGen = require("../src/shared/Logic/ItemGen")
local Rarities = require("../src/shared/Data/Rarities")
local Rng = require("../src/shared/Logic/Rng")
local TestKit = require("./lib/TestKit")
local Types = require("../src/shared/Types")

local KINDS: { Types.ItemKind } =
	{ "Weapon", "OffHand", "Helmet", "Chest", "Gloves", "Boots", "Amulet", "Ring" }

local DROPPING: { Types.Rarity } = { "Common", "Magic", "Rare" }

type Overrides =
	{ areaLevel: number?, class: string?, rarity: Types.Rarity?, kind: Types.ItemKind? }

local function rollMany(seed: number, n: number, opts: Overrides?): { Types.ItemInstance }
	local rng = Rng.new(seed)
	local out: { Types.ItemInstance } = {}
	for i = 1, n do
		local o: Overrides = opts or {}
		out[i] = ItemGen.roll(rng, {
			areaLevel = o.areaLevel or 20,
			class = o.class,
			rarity = o.rarity,
			kind = o.kind,
			uid = `u{i}`,
		})
	end
	return out
end

-- Checks every rule a rolled item must satisfy.
local function checkItem(t: TestKit.T, item: Types.ItemInstance)
	local base = ItemBases[item.base]
	t.expect(base ~= nil, `unknown base {item.base}`)
	t.expect(base.minLevel <= item.ilvl, "base above item level")
	local rarity = Rarities[item.rarity]
	t.expect(
		#item.affixes >= rarity.affixes.min and #item.affixes <= rarity.affixes.max,
		"affix count"
	)
	t.equal(item.stability, rarity.stability, "stability")
	local seen: { [string]: boolean } = {}
	local prefixes, suffixes = 0, 0
	for _, roll in item.affixes do
		local def = Affixes[roll.id]
		t.expect(def ~= nil, `unknown affix {roll.id}`)
		t.expect(not seen[roll.id], `duplicate affix {roll.id}`)
		seen[roll.id] = true
		t.expect(table.find(def.kinds, base.kind) ~= nil, `{roll.id} not valid on {base.kind}`)
		local tier = def.tiers[roll.tier]
		t.expect(
			tier ~= nil and tier.minLevel <= item.ilvl,
			`tier {roll.tier} above ilvl {item.ilvl}`
		)
		t.expect(
			roll.value >= tier.min and roll.value <= tier.max,
			`{roll.id} value {roll.value} outside tier`
		)
		if def.integer then
			t.equal(roll.value, math.floor(roll.value), "integer affix")
		end
		if def.kind == "Prefix" then
			prefixes += 1
		else
			suffixes += 1
		end
	end
	local cap = math.ceil(#item.affixes / 2)
	t.expect(prefixes <= cap and suffixes <= cap, "prefix/suffix split")
end

return function(t: TestKit.T)
	t.test("data tables: key == id", function()
		for key, def in ItemBases do
			t.equal(def.id, key)
		end
		for key, def in Affixes do
			t.equal(def.id, key)
		end
		for key, def in Rarities do
			t.equal(def.id, key)
		end
	end)

	t.test("affixes have 6 ascending tiers starting at level 1", function()
		for id, def in Affixes do
			t.equal(#def.tiers, Config.AFFIX_TIERS, `{id} tier count`)
			t.equal(def.tiers[1].minLevel, 1, `{id} tier 1 level`)
			t.expect(def.tiers[6].minLevel >= 40, `{id} tier 6 level`)
			for i, tier in def.tiers do
				t.expect(tier.min <= tier.max, `{id} tier {i} min > max`)
				if i > 1 then
					t.expect(tier.minLevel > def.tiers[i - 1].minLevel, `{id} tier levels ascend`)
					t.expect(tier.max >= def.tiers[i - 1].max, `{id} tiers grow`)
				end
			end
			t.expect(def.weight > 0 and #def.kinds > 0, `{id} weight/kinds`)
		end
	end)

	t.test("every kind has 2+ prefixes, 2+ suffixes and a level-1 base", function()
		for _, kind in KINDS do
			local p, s, level1 = 0, 0, false
			for _, def in Affixes do
				if table.find(def.kinds, kind) then
					if def.kind == "Prefix" then
						p += 1
					else
						s += 1
					end
				end
			end
			for _, base in ItemBases do
				if base.kind == kind and base.minLevel == 1 then
					level1 = true
				end
			end
			t.expect(p >= 2 and s >= 2, `{kind}: {p} prefixes, {s} suffixes`)
			t.expect(level1, `{kind} has a level 1 base`)
		end
	end)

	t.test("rarity data matches the concept", function()
		t.equal(Rarities.Common.affixes, { min = 0, max = 0 })
		t.equal(Rarities.Magic.affixes, { min = 1, max = 2 })
		t.equal(Rarities.Rare.affixes, { min = 3, max = 4 })
		t.equal(Rarities.Legendary.dropWeight, 0)
		t.equal(Rarities.Ancient.dropWeight, 0)
		local wand = ItemBases.ApprenticeWand
		t.expect(
			wand and wand.kind == "Weapon" and wand.class == "Arcanist" and wand.minLevel == 1,
			"ApprenticeWand"
		)
	end)

	t.test("same seed rolls identical items", function()
		local a = rollMany(31337, 100, { class = "Arcanist" })
		local b = rollMany(31337, 100, { class = "Arcanist" })
		t.equal(a, b)
		local c = rollMany(31338, 100, { class = "Arcanist" })
		local differs = false
		for i, item in c do
			differs = differs or item.base ~= a[i].base or item.rarity ~= a[i].rarity
		end
		t.expect(differs, "another seed rolls other items")
	end)

	t.test("thousands of rolls obey every item rule", function()
		for _, level in { 1, 5, 12, 20, 35, 60 } do
			for _, item in rollMany(level, 1500, { areaLevel = level, class = "Arcanist" }) do
				checkItem(t, item)
			end
		end
	end)

	t.test("rarity proportions follow dropWeight", function()
		local counts: { [string]: number } = {}
		local n = 10000
		for _, item in rollMany(1, n) do
			counts[item.rarity] = (counts[item.rarity] or 0) + 1
		end
		local total = 0
		for _, def in Rarities do
			total += def.dropWeight
		end
		for _, id in DROPPING do
			t.near((counts[id] or 0) / n, Rarities[id].dropWeight / total, 0.02, id)
		end
		t.equal(counts.Legendary, nil)
		t.equal(counts.Ancient, nil)
	end)

	t.test("about 70% of drops suit the class", function()
		local n = 6000
		local suits = 0
		for _, item in rollMany(2, n, { class = "Arcanist" }) do
			if ItemGen.suitsClass(ItemBases[item.base], "Arcanist") then
				suits += 1
			end
		end
		t.near(suits / n, Config.CLASS_BIAS, 0.03, "class share")
	end)

	t.test("a forced kind keeps the bias where both sides exist", function()
		local n = 4000
		local suits = 0
		for _, item in rollMany(3, n, { class = "Arcanist", kind = "Weapon" }) do
			t.equal(ItemBases[item.base].kind, "Weapon")
			if ItemBases[item.base].class == "Arcanist" then
				suits += 1
			end
		end
		t.near(suits / n, Config.CLASS_BIAS, 0.03, "weapon class share")
		-- Helmets are class-less: forcing the kind always succeeds.
		for _, item in rollMany(4, 200, { class = "Arcanist", kind = "Helmet" }) do
			t.equal(ItemBases[item.base].kind, "Helmet")
		end
	end)

	t.test("forced rarity sets the affix count", function()
		for _, rarity in DROPPING do
			local seen: { [number]: boolean } = {}
			for _, item in rollMany(5, 500, { rarity = rarity }) do
				t.equal(item.rarity, rarity)
				seen[#item.affixes] = true
				checkItem(t, item)
			end
			local def = Rarities[rarity]
			for c = def.affixes.min, def.affixes.max do
				t.expect(seen[c], `{rarity} never rolled {c} affixes`)
			end
		end
	end)

	t.test("highest unlocked base band is preferred", function()
		local counts: { [string]: number } = {}
		for _, item in rollMany(6, 3000, { kind = "Helmet", areaLevel = 20 }) do
			counts[item.base] = (counts[item.base] or 0) + 1
		end
		t.expect((counts.ShardCirclet or 0) > (counts.IronHelm or 0), "top band most common")
		t.expect(
			(counts.IronHelm or 0) > 0 and (counts.LeatherCap or 0) > 0,
			"lower bands still drop"
		)
		for _, item in rollMany(7, 500, { kind = "Helmet", areaLevel = 3 }) do
			t.equal(item.base, "LeatherCap", "bands above area level never drop")
		end
	end)

	t.test("tiers are gated by ilvl and favour the highest", function()
		local rng = Rng.new(8)
		local def = Affixes.Sturdy
		local low: { [number]: number } = {}
		local high: { [number]: number } = {}
		for _ = 1, 3000 do
			local r1 = ItemGen.rollAffix(rng, def, 1)
			low[r1.tier] = (low[r1.tier] or 0) + 1
			local r2 = ItemGen.rollAffix(rng, def, 60)
			high[r2.tier] = (high[r2.tier] or 0) + 1
			t.expect(
				r2.value >= def.tiers[r2.tier].min and r2.value <= def.tiers[r2.tier].max,
				"value in tier"
			)
		end
		t.equal(low[1], 3000, "ilvl 1 only rolls tier 1")
		t.expect(
			(high[6] or 0) > (high[5] or 0) and (high[5] or 0) > (high[1] or 0),
			"higher tiers favoured"
		)
		t.expect((high[1] or 0) > 0, "low tiers still possible")
	end)

	t.test("normal enemies rarely drop items", function()
		local rng = Rng.new(9)
		local n, items = 20000, 0
		local uid = 0
		local opts = {
			areaLevel = 5,
			class = "Arcanist",
			quantityMult = 1,
			isElite = false,
			isBoss = false,
			mintUid = function()
				uid += 1
				return `d{uid}`
			end,
		}
		for _ = 1, n do
			items += #ItemGen.rollDrops(rng, opts)
		end
		t.near(items / n, ItemGen.LOOT.normalDropChance, 0.006, "drop rate")
		opts.quantityMult = 0
		for _ = 1, 500 do
			t.equal(#ItemGen.rollDrops(rng, opts), 0)
		end
	end)

	t.test("elites always drop 1-2 boosted items, bosses 3-5 with a Rare", function()
		local rng = Rng.new(10)
		local uid = 0
		local uids: { [string]: boolean } = {}
		local function mint(): string
			uid += 1
			return `e{uid}`
		end
		local eliteRare, eliteTotal = 0, 0
		for _ = 1, 2000 do
			local drops = ItemGen.rollDrops(rng, {
				areaLevel = 10,
				class = "Arcanist",
				quantityMult = 1,
				isElite = true,
				isBoss = false,
				mintUid = mint,
			})
			t.expect(#drops >= 1 and #drops <= 2, `elite dropped {#drops}`)
			for _, item in drops do
				t.expect(not uids[item.uid], "uids are unique")
				uids[item.uid] = true
				eliteTotal += 1
				if item.rarity == "Rare" then
					eliteRare += 1
				end
				checkItem(t, item)
			end
		end
		t.expect(eliteRare / eliteTotal > 0.15, "elite rarity is boosted")

		for _ = 1, 500 do
			local drops = ItemGen.rollDrops(rng, {
				areaLevel = 10,
				class = "Arcanist",
				quantityMult = 1,
				isElite = false,
				isBoss = true,
				mintUid = mint,
			})
			t.expect(#drops >= 3 and #drops <= 5, `boss dropped {#drops}`)
			local hasRare = false
			for _, item in drops do
				hasRare = hasRare or item.rarity == "Rare"
				checkItem(t, item)
			end
			t.expect(hasRare, "boss drops at least one Rare")
		end
	end)

	t.test("quantityMult scales elite drops", function()
		local rng = Rng.new(12)
		local total = 0
		for _ = 1, 2000 do
			total += #ItemGen.rollDrops(rng, {
				areaLevel = 10,
				quantityMult = 2,
				isElite = true,
				isBoss = false,
				mintUid = function()
					return "x"
				end,
			})
		end
		t.near(total / 2000, 3, 0.15, "1-2 doubled averages 3")
	end)

	t.test("gold scales with area level and enemy type", function()
		local rng = Rng.new(13)
		local function avg(level: number, elite: boolean, boss: boolean): number
			local sum = 0
			for _ = 1, 2000 do
				local g = ItemGen.goldFor(rng, level, elite, boss)
				t.expect(g >= 1 and g == math.floor(g), "gold is a positive integer")
				sum += g
			end
			return sum / 2000
		end
		local normal1, normal20 = avg(1, false, false), avg(20, false, false)
		t.expect(normal20 > normal1 * 3, "higher areas give more gold")
		t.expect(avg(5, true, false) > avg(5, false, false) * 2, "elites give more")
		t.expect(avg(5, false, true) > avg(5, true, false) * 2, "bosses give more")
	end)
end
