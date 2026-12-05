--!strict
local TestKit = require("./lib/TestKit")
local Arenas = require("../src/shared/Data/Arenas")
local Classes = require("../src/shared/Data/Classes")
local EliteMods = require("../src/shared/Data/EliteMods")
local Enemies = require("../src/shared/Data/Enemies")
local Potions = require("../src/shared/Data/Potions")
local Runes = require("../src/shared/Data/Runes")
local Runs = require("../src/shared/Data/Runs")
local Skills = require("../src/shared/Data/Skills")

local LIGHT_HIT_MAX_DAMAGE = 10 -- hits above this must be telegraphed
local MIN_TELEGRAPH = 0.6

local function count(tbl: { [string]: any }): number
	local n = 0
	for _ in tbl do
		n += 1
	end
	return n
end

local function keysMatchIds(t: TestKit.T, tbl: { [string]: any })
	for key, def in tbl do
		t.equal(def.id, key, `key {key} must equal id`)
	end
end

return function(t: TestKit.T)
	t.test("table keys equal ids", function()
		keysMatchIds(t, Arenas)
		keysMatchIds(t, Classes)
		keysMatchIds(t, EliteMods)
		keysMatchIds(t, Enemies)
		keysMatchIds(t, Potions)
		keysMatchIds(t, Runes)
		keysMatchIds(t, Runs)
		keysMatchIds(t, Skills)
	end)

	t.test("required counts", function()
		t.equal(count(Classes), 1)
		t.equal(count(Skills), 8, "basic + dash + 6 actives")
		t.equal(count(Runes), 4)
		t.equal(count(Enemies), 6, "5 regular + 1 boss")
		t.equal(count(EliteMods), 4)
		t.equal(count(Potions), 2)
		t.equal(count(Arenas), 6, "5 arenas + boss room")
		t.equal(count(Runs), 1)
		local actives, bosses = 0, 0
		for _, skill in Skills do
			if skill.runeSockets == 3 then
				actives += 1
			end
		end
		for _, enemy in Enemies do
			if enemy.isBoss then
				bosses += 1
			end
		end
		t.equal(actives, 6)
		t.equal(bosses, 1)
	end)

	t.test("regular enemies cover every behaviour once", function()
		local seen: { [string]: number } = {}
		for _, enemy in Enemies do
			if not enemy.isBoss then
				seen[enemy.behavior] = (seen[enemy.behavior] or 0) + 1
			end
		end
		for _, behavior in { "Melee", "Ranged", "Charger", "Exploder", "Caster" } do
			t.equal(seen[behavior], 1, behavior)
		end
	end)

	t.test("class references resolve", function()
		for _, class in Classes do
			local basic = Skills[class.basicAttack]
			t.expect(basic ~= nil, "basicAttack missing")
			t.equal(basic.delivery, "Projectile")
			t.equal(basic.manaCost, 0)
			t.equal(basic.runeSockets, 0)
			local dash = Skills[class.dashSkill]
			t.expect(dash ~= nil, "dashSkill missing")
			t.equal(dash.delivery, "Dash")
			t.equal(dash.charges, 2)
			t.expect(#class.starterSkills >= 1 and #class.starterSkills <= 2, "1-2 starter skills")
			for _, id in class.starterSkills do
				t.expect(Skills[id] ~= nil, `starter skill {id} missing`)
				t.equal(Skills[id].runeSockets, 3)
			end
			t.expect(class.starterWeapon ~= "", "starterWeapon set")
			t.expect(class.baseStats.MaxHealth ~= nil and class.baseStats.MaxMana ~= nil)
		end
	end)

	t.test("skills are consistent with their delivery", function()
		for id, s in Skills do
			t.equal(s.class, "Arcanist", id)
			t.expect(Classes[s.class] ~= nil, `{id}: class resolves`)
			t.expect(s.cooldown > 0 and s.charges >= 1 and s.manaCost >= 0, id)
			t.expect(s.runeSockets == 0 or s.runeSockets == 3, id)
			if s.damage then
				t.expect(s.damage.min <= s.damage.max and s.damage.min > 0, `{id}: damage range`)
			end
			if s.delivery == "Projectile" then
				t.expect(s.damage ~= nil, `{id}: damage`)
				t.expect(s.projectileSpeed ~= nil and s.projectileSpeed > 0, `{id}: speed`)
				t.expect(s.projectileCount ~= nil and s.projectileCount >= 1, `{id}: count`)
				t.expect(s.range > 0 and s.radius > 0, id)
				if s.projectileCount and s.projectileCount > 1 then
					t.expect(s.spreadDegrees ~= nil and s.spreadDegrees > 0, `{id}: spread`)
				end
			elseif s.delivery == "GroundArea" then
				t.expect(s.damage ~= nil, `{id}: damage`)
				t.expect(s.delay ~= nil and s.delay >= 0, `{id}: delay`)
				t.expect(s.duration ~= nil and s.duration >= 0, `{id}: duration`)
				t.expect(s.radius > 0 and s.range > 0, id)
				if s.duration and s.duration > 0 then
					t.expect(s.tickInterval ~= nil and s.tickInterval > 0, `{id}: tickInterval`)
				end
			elseif s.delivery == "Nova" then
				t.expect(s.damage ~= nil and s.radius > 0, id)
			elseif s.delivery == "Dash" then
				t.expect(s.range > 0, id)
			end
			if s.status then
				t.expect(s.status.chance > 0 and s.status.chance <= 1, `{id}: status chance`)
				t.expect(s.status.duration > 0, `{id}: status duration`)
			end
		end
		-- every delivery is exercised
		local used: { [string]: boolean } = {}
		for _, s in Skills do
			used[s.delivery] = true
		end
		for _, d in { "Projectile", "Nova", "GroundArea", "Dash" } do
			t.expect(used[d] == true, `delivery {d} unused`)
		end
	end)

	t.test("runes", function()
		for id, r in Runes do
			t.expect(#r.appliesTo >= 1, id)
			t.expect(next(r.params) ~= nil, id)
		end
		t.expect(Runes.Split.params.count == 3)
		t.expect(Runes.Echo.params.delay ~= nil)
	end)

	t.test("enemy ranges and numbers", function()
		for id, e in Enemies do
			t.expect(e.maxHealth > 0 and e.moveSpeed > 0 and e.radius > 0 and e.xp > 0, id)
			t.expect(e.packSize.min >= 1 and e.packSize.min <= e.packSize.max, `{id}: packSize`)
			t.expect(#e.attacks >= 1, id)
			if e.isBoss then
				t.equal(e.behavior, "Boss")
			else
				t.expect(e.maxHealth >= 20 and e.maxHealth <= 60, `{id}: level-1 health`)
				t.expect(e.packSize.max <= 14, `{id}: pack size`)
				t.expect(e.bossPattern == nil, id)
			end
			local ids: { [string]: boolean } = {}
			for _, a in e.attacks do
				t.expect(not ids[a.id], `{id}: duplicate attack {a.id}`)
				ids[a.id] = true
				t.expect(a.damage.min <= a.damage.max and a.damage.min > 0, `{a.id}: damage range`)
				t.expect(a.damage.max <= 20, `{a.id}: hits are survivable vs 120 health`)
				t.expect(a.radius > 0 and a.range > 0 and a.cooldown > 0, a.id)
				if a.damage.max > LIGHT_HIT_MAX_DAMAGE then
					t.expect(
						a.windup >= MIN_TELEGRAPH,
						`{id}/{a.id}: dangerous attack needs windup`
					)
				else
					t.expect(a.windup >= 0.2, `{id}/{a.id}: windup`)
				end
				if a.shape == "Line" then
					t.expect(a.length ~= nil and a.length > 0, `{a.id}: length`)
				elseif a.shape == "Projectile" then
					t.expect(a.projectileSpeed ~= nil and a.projectileSpeed > 0, `{a.id}: speed`)
					t.expect(a.windup >= MIN_TELEGRAPH, `{a.id}: projectile windup`)
				end
			end
		end
	end)

	t.test("boss pattern", function()
		local shapes: { [string]: boolean } = {}
		for id, e in Enemies do
			if e.isBoss then
				t.expect(e.maxHealth >= 1000, id)
				t.equal(e.packSize.min, 1)
				t.equal(e.packSize.max, 1)
				t.expect(#e.attacks >= 3 and #e.attacks <= 4, `{id}: 3-4 attacks`)
				for _, a in e.attacks do
					shapes[a.shape] = true
					t.expect(a.windup >= MIN_TELEGRAPH, `{a.id}: boss windup`)
				end
				local pattern = e.bossPattern
				t.expect(pattern ~= nil, `{id}: bossPattern`)
				if pattern then
					t.equal(#pattern, 3, "3 phases")
					local own: { [string]: boolean } = {}
					for _, a in e.attacks do
						own[a.id] = true
					end
					local prevAbove = 2
					local prevCount = 0
					for _, phase in pattern do
						t.expect(phase.healthAbove < prevAbove, "phases descend")
						t.expect(#phase.attacks >= prevCount, "phases get more dangerous")
						prevAbove, prevCount = phase.healthAbove, #phase.attacks
						for _, aid in phase.attacks do
							t.expect(own[aid] == true, `{id}: unknown attack {aid}`)
						end
					end
					t.equal(pattern[#pattern].healthAbove, 0)
				end
			end
		end
		for _, shape in { "Circle", "Line", "Projectile" } do
			t.expect(shapes[shape] == true, `boss lacks {shape}`)
		end
	end)

	t.test("elite mods", function()
		for id, m in EliteMods do
			t.expect(m.healthMult > 0 and m.damageMult > 0, id)
			t.expect(next(m.params) ~= nil, id)
		end
		for _, key in { "radius", "damagePctOfMaxHealth", "delay" } do
			t.expect(EliteMods.Volatile.params[key] ~= nil, key)
		end
	end)

	t.test("potions", function()
		t.equal(Potions.Life.trigger, "HealthBelow")
		t.equal(Potions.Life.defaultThreshold, 0.5)
		t.equal(Potions.Mana.trigger, "ManaBelow")
		t.equal(Potions.Mana.defaultThreshold, 0.3)
		for id, p in Potions do
			t.expect(p.chargesPerUse <= p.maxCharges and p.chargesPerKill > 0, id)
			t.expect(p.duration > 0, id)
			t.expect(p.defaultThreshold > 0 and p.defaultThreshold <= 1, id)
		end
		t.near(Potions.Life.restoreHealthPct, 0.35)
	end)

	t.test("arenas", function()
		for id, a in Arenas do
			t.equal(a.biome, "Ashen Fields", id)
			t.expect(a.width >= 90 and a.width <= 220, `{id}: width`)
			t.expect(a.depth >= 28 and a.depth <= 34, `{id}: depth`)
			t.expect(a.packs.min <= a.packs.max, id)
			if a.isBossRoom then
				t.expect(a.boss ~= nil and Enemies[a.boss] ~= nil, `{id}: boss resolves`)
				if a.boss then
					t.expect(Enemies[a.boss].isBoss, `{id}: boss is a boss`)
				end
			else
				t.expect(a.boss == nil, id)
				t.expect(a.packs.min >= 3 and a.packs.max <= 5, `{id}: packs`)
				t.expect(#a.enemyPool >= 3, `{id}: pool mix`)
				for _, entry in a.enemyPool do
					t.expect(Enemies[entry.enemy] ~= nil, `{id}: unknown enemy {entry.enemy}`)
					t.expect(not Enemies[entry.enemy].isBoss, `{id}: boss in pool`)
					t.expect(entry.weight > 0, id)
				end
			end
		end
	end)

	t.test("runs", function()
		for id, run in Runs do
			t.equal(run.areaLevel, 1)
			t.expect(
				run.arenas.min >= 5 and run.arenas.max <= 7 and run.arenas.min <= run.arenas.max,
				id
			)
			t.expect(#run.arenaPool >= 1, id)
			for _, aid in run.arenaPool do
				local arena = Arenas[aid]
				t.expect(arena ~= nil and not arena.isBossRoom, `{id}: arena {aid}`)
				if arena then
					t.equal(arena.biome, run.biome)
				end
			end
			local boss = Arenas[run.bossArena]
			t.expect(boss ~= nil and boss.isBossRoom, `{id}: bossArena`)
			t.expect(run.eliteChancePerArena >= 0 and run.eliteChancePerArena <= 1, id)
		end
	end)
end
