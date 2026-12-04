--!strict
local Combat = require("../src/shared/Sim/Combat")
local Config = require("../src/shared/Config")
local Enemies = require("../src/shared/Sim/Enemies")
local Fixtures = require("./lib/SimFixtures")
local Potions = require("../src/shared/Data/Potions")
local Runs = require("../src/shared/Data/Runs")
local SimTypes = require("../src/shared/Sim/SimTypes")
local StateTypes = require("../src/shared/Sim/StateTypes")
local Skills = require("../src/shared/Data/Skills")
local TestKit = require("./lib/TestKit")
local Tuning = require("../src/shared/Sim/Tuning")
local Types = require("../src/shared/Types")

type World = Fixtures.World

local function setup(seed: number, runDef: Types.RunDef?): (World, StateTypes.PlayerState)
	local w = Fixtures.emptyWorld(seed, runDef)
	local p = Fixtures.addArcanist(w, 1)
	Fixtures.place(p, 20, 15)
	w:drainEvents()
	return w, p
end

local function withRevives(revives: number): Types.RunDef
	local def = table.clone(Runs.AshenFields1)
	def.revives = revives
	return def
end

local function potionDef(trigger: Types.PotionTrigger, stats: Types.StatBlock?): Types.PotionDef
	return {
		id = `Test{trigger}`,
		name = trigger,
		description = "",
		color = 0,
		trigger = trigger,
		defaultThreshold = 0,
		maxCharges = 40,
		chargesPerUse = 20,
		chargesPerKill = 2,
		duration = 2,
		restoreHealthPct = 0,
		restoreManaPct = 0,
		stats = stats,
	}
end

local function usedPotions(events: { SimTypes.SimEvent }): number
	return #Fixtures.ofKind(events, "PotionUsed")
end

return function(t: TestKit.T)
	t.test("valid moves are accepted, teleports and leaving the arena are not", function()
		local w, p = setup(1)
		w:step(0.05)
		w:setInput(1, 20.7, 15, 1, 0)
		t.equal(p.x, 20.7, "small move accepted")
		w:setInput(1, 60, 15, 1, 0)
		t.equal(p.x, 20.7, "teleport rejected")
		local corrections = Fixtures.ofKind(w:drainEvents(), "Correction")
		t.equal(#corrections, 1)
		t.equal(corrections[1].to, 1, "private")
		t.equal(corrections[1].x, 20.7)
		Fixtures.place(p, 0.3, 15)
		w:setInput(1, -0.3, 15, 1, 0)
		t.equal(p.x, 0.3, "outside the arena rejected")
		w:setInput(1, 0 / 0, 15, 1, 0)
		t.equal(p.x, 0.3, "NaN rejected")
	end)

	t.test("movement budget grows with sim time, not with input count", function()
		local w, p = setup(2)
		local startX = p.x
		local speed = p.moveSpeed
		for _ = 1, 20 do
			for _ = 1, 10 do
				w:setInput(1, p.x + speed * 0.05, p.y, 1, 0)
			end
			w:step(0.05)
		end
		local moved = p.x - startX
		local limit = speed * Config.MOVE_TOLERANCE * (1 + Tuning.MOVE_BUDGET_WINDOW)
		t.expect(moved <= limit + 1e-6, `spam gained nothing: moved {moved}, limit {limit}`)
		t.expect(moved >= speed * 0.9, "honest movement still works")
	end)

	t.test("dash: allowance, charges and recharge", function()
		local w, p = setup(3)
		local range = Skills.Blink.range
		w:setInput(1, p.x + range, p.y, 1, 0)
		t.equal(p.x, 20, "a dash-length jump is rejected without a dash")
		t.expect((w:dash(1, 1, 0)), "dash 1")
		w:setInput(1, p.x + range, p.y, 1, 0)
		t.equal(p.x, 20 + range, "dash allowance")
		t.expect(p.invulnerable > 0, "invulnerable")
		t.expect(w:snapshot().players[1].dashing, "dashing flag")
		t.expect((w:dash(1, 1, 0)), "dash 2")
		local ok, err = w:dash(1, 1, 0)
		t.expect(not ok and err == "Cooldown", "only two charges")
		Fixtures.run(w, 1)
		w:setInput(1, p.x + range, p.y, 1, 0)
		t.equal(p.x, 20 + range, "allowance expires")
		Fixtures.run(w, Skills.Blink.cooldown - 1 + 0.05)
		t.equal(p.dash.charges, 1, "one charge back")
		Fixtures.run(w, Skills.Blink.cooldown)
		t.equal(p.dash.charges, 2, "both back, one at a time")
	end)

	t.test("dash invulnerability lets enemy attacks pass", function()
		local w, p = setup(4)
		local hit: StateTypes.EnemyHit =
			{ source = 0, min = 10, max = 10, damageType = "Fire", eliteOrBoss = false }
		w:dash(1, 1, 0)
		t.equal(Combat.hitPlayer(w.state, p, hit), 0)
		Fixtures.run(w, Tuning.DASH_INVULNERABLE + 0.05)
		t.expect(Combat.hitPlayer(w.state, p, hit) > 0, "hit after the window")
	end)

	t.test("Life potion triggers below its threshold and heals over time", function()
		local w, p = setup(5)
		local life = Potions.Life
		p.stats.HealthRegen = 0
		p.health = p.maxHealth * 0.6
		w:step(0.05)
		t.equal(usedPotions(w:drainEvents()), 0, "above threshold")
		p.health = p.maxHealth * 0.4
		w:step(0.05)
		local events = w:drainEvents()
		t.equal(usedPotions(events), 1)
		t.equal(p.potions[1].charges, life.maxCharges - life.chargesPerUse)
		local before = p.health
		Fixtures.run(w, life.duration)
		t.near(
			p.health - before,
			life.restoreHealthPct * p.maxHealth,
			1,
			"restores over the duration"
		)
		t.equal(usedPotions(w:drainEvents()), 0, "not while active")
		p.health = 1
		w:step(0.05)
		t.equal(usedPotions(w:drainEvents()), 1, "second use")
		p.potions[1].active = 0
		p.health = 1
		w:step(0.05)
		t.equal(usedPotions(w:drainEvents()), 0, "out of charges")
		local mult = 1 + (p.stats.PotionChargesPct or 0) / 100
		p.health = p.maxHealth
		for _ = 1, 10 do
			Combat.killEnemy(w.state, Enemies.spawn(w.state, "Cinderling", 100, 15), true, false)
		end
		w:step(0.05)
		t.near(
			p.potions[1].charges,
			math.min(life.maxCharges, 10 * life.chargesPerKill * mult),
			1e-9,
			"kills refill"
		)
	end)

	t.test("Mana potion from the loadout; slot 2 opens at level 10", function()
		local w, p = setup(6)
		p.character.potions[2] = { potion = "Mana", threshold = 0 }
		w:refreshPlayer(1)
		p.potions[2].charges = Potions.Mana.maxCharges
		p.mana = 1
		p.stats.ManaRegen = 0
		w:step(0.05)
		t.equal(usedPotions(w:drainEvents()), 0, "slot 2 locked at level 1")
		p.character.level = 10
		w:refreshPlayer(1)
		p.mana = 1
		w:step(0.05)
		local used = Fixtures.ofKind(w:drainEvents(), "PotionUsed")
		t.equal(#used, 1)
		t.equal(used[1].potion, "Mana")
		t.equal(used[1].slot, 2)
	end)

	t.test("every potion trigger works; potion stats apply while active", function()
		local w, p = setup(7)
		local function install(def: Types.PotionDef, charges: number)
			p.potions[1] = {
				def = def,
				threshold = 0,
				charges = charges,
				active = 0,
				healthRate = 0,
				manaRate = 0,
			}
		end

		install(potionDef("ChargesFull", { MoveSpeedPct = 50 }), 39)
		local speed = p.moveSpeed
		w:step(0.05)
		t.equal(usedPotions(w:drainEvents()), 0, "not full")
		p.potions[1].charges = 40
		w:step(0.05)
		t.equal(usedPotions(w:drainEvents()), 1, "full")
		t.near(p.moveSpeed, speed * 1.5, 1e-9, "stats while active")
		Fixtures.run(w, 2.1)
		t.near(p.moveSpeed, speed, 1e-9, "stats removed")

		install(potionDef("HitByEliteOrBoss"), 40)
		Combat.hitPlayer(
			w.state,
			p,
			{ source = 0, min = 1, max = 1, damageType = "Physical", eliteOrBoss = false }
		)
		w:step(0.05)
		t.equal(usedPotions(w:drainEvents()), 0, "normal hit")
		Combat.hitPlayer(
			w.state,
			p,
			{ source = 0, min = 1, max = 1, damageType = "Physical", eliteOrBoss = true }
		)
		w:step(0.05)
		t.equal(usedPotions(w:drainEvents()), 1, "elite hit")

		install(potionDef("ElementalDamageTaken"), 40)
		Combat.hitPlayer(
			w.state,
			p,
			{ source = 0, min = 1, max = 1, damageType = "Physical", eliteOrBoss = false }
		)
		w:step(0.05)
		t.equal(usedPotions(w:drainEvents()), 0, "physical")
		Combat.hitPlayer(
			w.state,
			p,
			{ source = 0, min = 1, max = 1, damageType = "Cold", eliteOrBoss = false }
		)
		w:step(0.05)
		t.equal(usedPotions(w:drainEvents()), 1, "elemental")

		install(potionDef("EliteOrBossNearby"), 40)
		local elite = Enemies.spawn(
			w.state,
			"Cinderling",
			20 + Tuning.ELITE_NEARBY_RADIUS + 10,
			15,
			{ "Hasted" }
		)
		elite.moveSpeed = 0
		Enemies.activate(w.state, elite)
		w:step(0.05)
		t.equal(usedPotions(w:drainEvents()), 0, "elite far")
		elite.x = 30
		w:step(0.05)
		t.equal(usedPotions(w:drainEvents()), 1, "elite near")
	end)

	t.test("death, revive at the entrance, enemies keep their damage", function()
		local w, p = setup(8)
		local e = Enemies.spawn(w.state, "Cinderling", 80, 15)
		e.health = 10
		Combat.damagePlayer(w.state, p, 1e6, "Void", false)
		t.expect(p.dead, "dead")
		local died = Fixtures.ofKind(w:drainEvents(), "PlayerDied")
		t.equal(#died, 1)
		t.equal(died[1].reviveIn, Tuning.REVIVE_DELAY)
		local ok, err = w:castSkill(1, 1, 1, 0)
		t.expect(not ok and err == "Dead", "cannot cast dead")
		w:setInput(1, p.x + 0.5, p.y, 1, 0)
		t.equal(p.x, 20, "cannot move dead")
		Fixtures.run(w, Tuning.REVIVE_DELAY + 0.05)
		t.expect(not p.dead, "revived")
		t.equal(p.health, p.maxHealth)
		t.equal(p.x, Tuning.SPAWN_X, "at the entrance")
		local events = w:drainEvents()
		t.equal(#Fixtures.ofKind(events, "PlayerRevived"), 1)
		t.equal(e.health, 10, "enemy not reset")
		t.equal(w:getState(), "Running")
	end)

	t.test("the run fails when everyone is dead and no revive is left", function()
		local w, p = setup(9, withRevives(1))
		Combat.damagePlayer(w.state, p, 1e6, "Void", false)
		Fixtures.run(w, Tuning.REVIVE_DELAY + 0.1)
		t.expect(not p.dead, "the one revive was used")
		t.equal(w:getRevivesLeft(), 0)
		w:drainEvents()
		Combat.damagePlayer(w.state, p, 1e6, "Void", false)
		w:step(0.05)
		t.equal(w:getState(), "Failed")
		local events = w:drainEvents()
		t.equal(Fixtures.ofKind(events, "PlayerDied")[1].reviveIn, -1)
		t.equal(#Fixtures.ofKind(events, "RunFailed"), 1)
		local tick = w.state.tick
		w:step(0.05)
		t.equal(w.state.tick, tick, "a failed run does not step")
	end)

	t.test("a party survives while one member lives", function()
		local w, p = setup(10, withRevives(0))
		local q = Fixtures.addArcanist(w, 2)
		Combat.damagePlayer(w.state, p, 1e6, "Void", false)
		w:step(0.05)
		t.equal(w:getState(), "Running")
		Combat.damagePlayer(w.state, q, 1e6, "Void", false)
		w:step(0.05)
		t.equal(w:getState(), "Failed")
	end)
end
