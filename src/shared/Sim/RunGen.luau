--!strict
-- Seeded run layout: the arena sequence and the packs of every arena,
-- decided once when the World is created (pure data, no entities yet).

local Arenas = require("../Data/Arenas")
local Config = require("../Config")
local EliteMods = require("../Data/EliteMods")
local Enemies = require("../Data/Enemies")
local Rng = require("../Logic/Rng")
local StateTypes = require("./StateTypes")
local Tuning = require("./Tuning")
local Types = require("../Types")

type ArenaPlan = StateTypes.ArenaPlan
type PackPlan = StateTypes.PackPlan

local ELITE_MOD_IDS: { string } = {}
for id in EliteMods do
	table.insert(ELITE_MOD_IDS, id)
end
table.sort(ELITE_MOD_IDS)

local RunGen = {}

-- `count` distinct elite mod ids in a seeded order.
function RunGen.rollEliteMods(rng: Rng.Rng, count: number): { string }
	local pool = table.clone(ELITE_MOD_IDS)
	local out: { string } = {}
	for _ = 1, math.min(count, #pool) do
		local index = rng:nextInt(1, #pool)
		table.insert(out, pool[index])
		table.remove(pool, index)
	end
	return out
end

local function bossPlan(def: Types.ArenaDef): { PackPlan }
	local bossId = def.boss
	assert(bossId ~= nil and Enemies[bossId] ~= nil, `RunGen: arena {def.id} has no valid boss`)
	local x, y = def.width * Tuning.BOSS_X_FRACTION, def.depth / 2
	return { { x = x, y = y, members = { { def = bossId, x = x, y = y, mods = {} } } } }
end

-- Packs spread evenly along the width (after the entrance), with jitter.
function RunGen.arenaPlan(def: Types.ArenaDef, rng: Rng.Rng, eliteChance: number): ArenaPlan
	if def.isBossRoom then
		return { def = def, packs = bossPlan(def) }
	end
	local packs: { PackPlan } = {}
	local count = if #def.enemyPool > 0 then rng:nextInt(def.packs.min, def.packs.max) else 0
	local xStart = math.max(Tuning.PACK_START_MIN, def.width * Tuning.PACK_START_FRACTION)
	local xEnd = math.max(xStart, def.width - Tuning.PACK_END_INSET)
	for i = 1, count do
		local cx = xStart + (xEnd - xStart) * ((i - 0.5) / count)
		cx = math.clamp(
			cx + rng:nextRange(-Tuning.PACK_JITTER, Tuning.PACK_JITTER),
			2,
			def.width - 2
		)
		local cy = rng:nextRange(def.depth * 0.3, def.depth * 0.7)
		local entry = rng:weighted(
			def.enemyPool,
			function(e: { enemy: string, weight: number }): number
				return e.weight
			end
		)
		local enemyDef = Enemies[entry.enemy]
		assert(enemyDef ~= nil, `RunGen: unknown enemy {entry.enemy} in {def.id}`)
		local size = rng:nextInt(enemyDef.packSize.min, enemyDef.packSize.max)
		local spread = Tuning.PACK_SPREAD_BASE + Tuning.PACK_SPREAD_PER_SQRT * math.sqrt(size)
		local members = {}
		for _ = 1, size do
			local angle = rng:nextRange(0, 2 * math.pi)
			local r = spread * math.sqrt(rng:nextFloat())
			local mx = math.clamp(cx + math.cos(angle) * r, 1, def.width - 1)
			local my = math.clamp(cy + math.sin(angle) * r, 1, def.depth - 1)
			table.insert(members, { def = entry.enemy, x = mx, y = my, mods = {} })
		end
		table.insert(packs, { x = cx, y = cy, members = members })
	end
	if count > 0 and rng:chance(eliteChance) then
		local pack = packs[rng:nextInt(1, count)]
		local modCount = rng:nextInt(Config.ELITE_MODS.min, Config.ELITE_MODS.max)
		pack.members[1].mods = RunGen.rollEliteMods(rng, modCount)
	end
	return { def = def, packs = packs }
end

-- Arena sequence: runDef.arenas (min..max) picks from the pool, repeats
-- allowed, then the boss arena.
function RunGen.build(runDef: Types.RunDef, rng: Rng.Rng): { ArenaPlan }
	local plans: { ArenaPlan } = {}
	local count = rng:nextInt(runDef.arenas.min, runDef.arenas.max)
	for _ = 1, count do
		local id = rng:pick(runDef.arenaPool)
		local def = Arenas[id]
		assert(def ~= nil, `RunGen: unknown arena {id}`)
		table.insert(plans, RunGen.arenaPlan(def, rng, runDef.eliteChancePerArena))
	end
	local boss = Arenas[runDef.bossArena]
	assert(boss ~= nil, `RunGen: unknown boss arena {runDef.bossArena}`)
	table.insert(plans, RunGen.arenaPlan(boss, rng, 0))
	return plans
end

return table.freeze(RunGen)
