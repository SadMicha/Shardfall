--!strict
local Combat = require("../src/shared/Sim/Combat")
local Config = require("../src/shared/Config")
local EliteMods = require("../src/shared/Data/EliteMods")
local Enemies = require("../src/shared/Sim/Enemies")
local EnemyDefs = require("../src/shared/Data/Enemies")
local Fixtures = require("./lib/SimFixtures")
local Runs = require("../src/shared/Data/Runs")
local SimTypes = require("../src/shared/Sim/SimTypes")
local StateTypes = require("../src/shared/Sim/StateTypes")
local TestKit = require("./lib/TestKit")
local Tuning = require("../src/shared/Sim/Tuning")
local Types = require("../src/shared/Types")

type World = Fixtures.World

local function setup(seed: number, runDef: Types.RunDef?): (World, StateTypes.PlayerState)
	local w = Fixtures.emptyWorld(seed, runDef)
	local p = Fixtures.addArcanist(w, 1)
	Fixtures.place(p, 30, 15)
	p.basicTimer = math.huge
	p.potions[1].charges = 0
	w:drainEvents()
	return w, p
end

local function playerHits(events: { SimTypes.SimEvent }): number
	local n = 0
	for _, h in Fixtures.ofKind(events, "Hit") do
		if h.targetKind == "Player" then
			n += 1
		end
	end
	return n
end

-- Spawns an active enemy whose first attack is ready.
local function ready(
	w: World,
	defId: string,
	x: number,
	y: number,
	mods: { string }?
): StateTypes.EnemyState
	local e = Enemies.spawn(w.state, defId, x, y, mods)
	Enemies.activate(w.state, e)
	for i in e.cooldowns do
		e.cooldowns[i] = 0
	end
	return e
end

return function(t: TestKit.T)
	t.test("every telegraphed attack emits a Telegraph when it starts", function()
		for defId, def in EnemyDefs do
			if not def.isBoss then
				local w, p = setup(1)
				local attack = def.attacks[1]
				local dist = math.min(attack.range, 8)
				ready(w, defId, p.x + dist, p.y)
				w:step(0.05)
				local teles = Fixtures.ofKind(w:drainEvents(), "Telegraph")
				t.equal(#teles, 1, `{defId} telegraphs`)
				t.equal(teles[1].shape, attack.shape, `{defId} shape`)
				t.near(teles[1].duration, attack.windup, 1e-9, `{defId} duration`)
			end
		end
	end)

	t.test("telegraph dodge: leaving the marker avoids the damage", function()
		for _, stay in { true, false } do
			local w, p = setup(2)
			local e = ready(w, "Cinderseer", 50, 15)
			w:step(0.05)
			local tele = e.telegraph
			assert(tele ~= nil, "winding up")
			t.near(tele.x, p.x, 1e-9, "marker under the player")
			if not stay then
				Fixtures.place(p, p.x - tele.radius - Config.PLAYER_RADIUS - 0.5, p.y)
			end
			Fixtures.run(w, 1.2)
			local hits = playerHits(w:drainEvents())
			t.equal(hits, if stay then 1 else 0, if stay then "stayed: hit" else "left: no damage")
		end
	end)

	t.test("line attacks hit along the locked line; chargers dash along it", function()
		local w, p = setup(3)
		local e = ready(w, "EmberHound", 50, 15)
		w:step(0.05)
		t.expect(e.telegraph ~= nil, "pounce windup")
		Fixtures.place(p, 30, 15 + 6) -- step out sideways
		Fixtures.run(w, 1)
		t.equal(playerHits(w:drainEvents()), 0, "sidestepped")
		t.expect(e.x < 40, `charged along the line: {e.x}`)
	end)

	t.test("ranged attacks spawn enemy projectiles that hit players", function()
		local w = setup(4)
		ready(w, "HuskArcher", 50, 15)
		Fixtures.run(w, 2)
		local events = w:drainEvents()
		local spawns = Fixtures.ofKind(events, "ProjectileSpawn")
		t.expect(#spawns >= 1 and spawns[1].team == "Enemy", "enemy projectile")
		t.expect(playerHits(events) >= 1, "arrow hits")
	end)

	t.test("exploders detonate and die without rewards", function()
		local w, p = setup(5)
		local e = ready(w, "BlastHusk", 34, 15)
		local xp = p.character.xp
		Fixtures.run(w, 1.2)
		t.equal(e.life, "Dead")
		local events = w:drainEvents()
		local deaths = Fixtures.ofKind(events, "Death")
		t.equal(#deaths, 1)
		t.expect(deaths[1].selfDestruct, "self destruct")
		t.equal(#Fixtures.ofKind(events, "Gold"), 0, "no gold")
		t.equal(p.character.xp, xp, "no xp")
		t.equal(playerHits(events), 1, "blast hit the player")
	end)

	t.test("packs wake on proximity and never exceed the active cap", function()
		local w, p = setup(6)
		Fixtures.place(p, 5, 15)
		local pack = {}
		w.state.packs =
			{ { x = 100, y = 15, radius = Tuning.AGGRO_RADIUS, members = pack, aggroed = false } }
		for i = 1, 80 do
			local e = Enemies.create(w.state, "Cinderling", 90 + (i % 10), 5 + (i % 20), {}, 1)
			table.insert(pack, e)
			table.insert(w.state.enemies, e)
		end
		w:step(0.05)
		t.equal(w:getCounts().active, 0, "dormant while far")
		Fixtures.place(p, 100 - Tuning.AGGRO_RADIUS + 1, 15)
		w:step(0.05)
		t.equal(w:getCounts().active, Config.MAX_ACTIVE_ENEMIES, "capped")
		for i = 1, 10 do
			Combat.killEnemy(w.state, pack[i], true, false)
		end
		w:step(0.05)
		w:step(0.05)
		t.equal(w:getCounts().active, Config.MAX_ACTIVE_ENEMIES, "refilled from the dormant rest")
		t.equal(w:getCounts().enemies, 70)
	end)

	t.test("hitting a dormant enemy wakes its pack", function()
		local w = setup(7)
		local e = Enemies.spawn(w.state, "Cinderling", 120, 15)
		e.health = 1000
		Combat.damageEnemy(w.state, e, 1, "Cold", false, false, 1)
		w:step(0.05)
		t.equal(e.life, "Active")
	end)

	t.test("health and damage scale with area level, health with party size", function()
		local def = table.clone(Runs.AshenFields1)
		def.areaLevel = 5
		local w = setup(8, def)
		local e = Enemies.spawn(w.state, "Cinderling", 100, 15)
		t.near(e.maxHealth, 30 * (1 + Config.ENEMY_HEALTH_PER_LEVEL) ^ 4, 1e-6)
		t.near(e.damageMult, (1 + Config.ENEMY_DAMAGE_PER_LEVEL) ^ 4, 1e-9)
		Fixtures.addArcanist(w, 2)
		Enemies.activate(w.state, e)
		t.near(
			e.maxHealth,
			30
				* (1 + Config.ENEMY_HEALTH_PER_LEVEL) ^ 4
				* (1 + Config.PARTY_HEALTH_PER_EXTRA_PLAYER),
			1e-6
		)
		t.near(e.health, e.maxHealth, 1e-9)
	end)

	t.test("elite mods apply their multipliers and params", function()
		local w, p = setup(9)
		local hasted = Enemies.spawn(w.state, "Cinderling", 100, 10, { "Hasted", "Armored" })
		local h, a = EliteMods.Hasted, EliteMods.Armored
		t.expect(hasted.elite, "elite")
		t.near(hasted.maxHealth, 30 * Tuning.ELITE_HEALTH_MULT * h.healthMult * a.healthMult, 1e-6)
		t.near(hasted.moveSpeed, 11 * h.params.moveSpeedMult * a.params.moveSpeedMult, 1e-9)
		t.near(hasted.attackSpeed, h.params.attackSpeedMult, 1e-9)
		t.near(hasted.damageReduction, a.params.damageReductionPct / 100, 1e-9)
		Enemies.activate(w.state, hasted)
		t.equal(Fixtures.ofKind(w:drainEvents(), "EliteActivated")[1].mods[1], "Hasted")

		local frost = ready(w, "Cinderling", p.x + 3, p.y, { "Frostbound" })
		Fixtures.run(w, 0.5)
		t.expect(p.statuses.chill > 0, "Frostbound hit chills")
		frost.life = "Dead"

		local volatile = Enemies.spawn(w.state, "Cinderling", 60, 15, { "Volatile" })
		Combat.killEnemy(w.state, volatile, true, false)
		w:drainEvents()
		w:step(0.05)
		local teles = Fixtures.ofKind(w:drainEvents(), "Telegraph")
		t.equal(#teles, 1, "death blast telegraphed")
		t.equal(teles[1].attack, "Volatile")
		t.equal(teles[1].radius, EliteMods.Volatile.params.radius)
	end)

	t.test("boss cycles its phase attacks and changes phase by health", function()
		local w, p = setup(10)
		local boss = ready(w, "ScarecrowKing", 40, 15)
		Fixtures.place(p, 34, 15)
		local seen: { [string]: boolean } = {}
		for _ = 1, 200 do
			w:step(0.05)
			p.health = p.maxHealth
			p.dead = false
			for _, ev in Fixtures.ofKind(w:drainEvents(), "Telegraph") do
				seen[ev.attack] = true
			end
		end
		t.expect(seen.StrawSlam and seen.PyreLine, "phase 1 attacks")
		t.expect(not seen.EmberVolley and not seen.InfernoRing, "no later attacks in phase 1")
		boss.health = boss.maxHealth * 0.2
		w:step(0.05)
		local phases = Fixtures.ofKind(w:drainEvents(), "BossPhase")
		t.equal(#phases, 1)
		t.equal(phases[1].phase, 3)
		for _ = 1, 400 do
			w:step(0.05)
			p.health = p.maxHealth
			for _, ev in Fixtures.ofKind(w:drainEvents(), "Telegraph") do
				seen[ev.attack] = true
			end
		end
		t.expect(seen.EmberVolley and seen.InfernoRing, "phase 3 attacks")
	end)

	t.test("steering: ranged keep distance, packs separate, all stay in the arena", function()
		local w, p = setup(11)
		Fixtures.place(p, 40, 15)
		p.invulnerable = math.huge
		local archer = ready(w, "HuskArcher", 45, 15)
		local pack = {}
		for i = 1, 12 do
			table.insert(pack, ready(w, "Cinderling", 70, 15 + (i % 3) * 0.01))
		end
		Fixtures.run(w, 4)
		local d = math.sqrt((archer.x - p.x) ^ 2 + (archer.y - p.y) ^ 2)
		local band = EnemyDefs.HuskArcher.attacks[1].range
		t.expect(d >= band * Tuning.KEEP_DISTANCE_MIN - 1, `archer kept away: {d}`)
		local minGap = math.huge
		for i = 1, #pack do
			for j = i + 1, #pack do
				local a, b = pack[i], pack[j]
				minGap = math.min(minGap, math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2))
			end
			local e = pack[i]
			t.expect(
				e.x >= 0
					and e.x <= w:getArenaDef().width
					and e.y >= 0
					and e.y <= w:getArenaDef().depth,
				"inside"
			)
		end
		t.expect(minGap > 1.4, `separated: {minGap}`)
	end)
end
