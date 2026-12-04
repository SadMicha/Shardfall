--!strict
local Combat = require("../src/shared/Sim/Combat")
local Config = require("../src/shared/Config")
local Enemies = require("../src/shared/Sim/Enemies")
local Fixtures = require("./lib/SimFixtures")
local Skills = require("../src/shared/Data/Skills")
local TestKit = require("./lib/TestKit")
local Tuning = require("../src/shared/Sim/Tuning")
local Types = require("../src/shared/Types")

return function(t: TestKit.T)
	t.test("skill spec follows the damage formula", function()
		local stats: Types.StatBlock = {
			SpellDamageFlat = 4,
			DamagePct = 10,
			ColdDamagePct = 20,
			FireDamagePct = 50,
			CritChancePct = 25,
			CritDamagePct = 40,
		}
		local spec = Combat.skillSpec(stats, 1, Skills.Frostbolt, 3, 99)
		local levelMult = 1 + Skills.Frostbolt.damagePerLevel * 2
		t.near(spec.min, 26 * levelMult, 1e-9, "min")
		t.near(spec.max, 34 * levelMult, 1e-9, "max")
		t.equal(spec.flat, 4)
		t.near(spec.mult, 1.3, 1e-9, "DamagePct + ColdDamagePct only")
		t.near(spec.critChance, 0.25, 1e-9)
		t.near(spec.critMult, Config.BASE_CRIT_MULTIPLIER + 0.4, 1e-9)
		t.equal(spec.status, Skills.Frostbolt.status)
	end)

	t.test("rolled hits stay inside the formula bounds and crit multiplies", function()
		local w = Fixtures.emptyWorld(1)
		local spec =
			Combat.skillSpec({ SpellDamageFlat = 2, CritChancePct = 0 }, 1, Skills.ArcaneBolt, 1, 1)
		for _ = 1, 200 do
			local amount, crit = Combat.rollSkillHit(w.state, spec)
			t.expect(not crit, "no crit at 0%")
			t.expect(amount >= 13 - 1e-9 and amount <= 17 + 1e-9, `out of range: {amount}`)
		end
		local critSpec = Combat.skillSpec({ CritChancePct = 100 }, 1, Skills.ArcaneBolt, 1, 1)
		local amount, crit = Combat.rollSkillHit(w.state, critSpec)
		t.expect(crit, "100% crit")
		t.expect(amount >= 11 * 1.5 - 1e-9 and amount <= 15 * 1.5 + 1e-9, "crit x1.5")
	end)

	t.test("player mitigation: armour vs physical, capped resistances vs elements", function()
		local w = Fixtures.emptyWorld(1)
		local p = Fixtures.addArcanist(w, 1)
		p.stats = { Armor = 200, FireResPct = 90, ColdResPct = 30 }
		t.near(
			Combat.playerMitigation(w.state, p, "Physical", 100),
			50,
			1e-9,
			"armour halves at 200"
		)
		t.near(
			Combat.playerMitigation(w.state, p, "Fire", 100),
			100 * (1 - Config.RESISTANCE_CAP / 100),
			1e-9,
			"res capped"
		)
		t.near(Combat.playerMitigation(w.state, p, "Cold", 100), 70, 1e-9)
		t.near(Combat.playerMitigation(w.state, p, "Void", 100), 100, 1e-9)
	end)

	t.test("enemy damage is integer, reduced by Armored, raised by Shock", function()
		local w = Fixtures.emptyWorld(1)
		local plain = Enemies.spawn(w.state, "Cinderling", 50, 10)
		local armored = Enemies.spawn(w.state, "Cinderling", 60, 10, { "Armored" })
		t.near(Combat.enemyMitigation(plain, "Cold", 10), 10, 1e-9)
		t.near(Combat.enemyMitigation(armored, "Cold", 10), 7, 1e-9)
		plain.statuses.shock, plain.statuses.shockMag = 2, 0.15
		t.near(Combat.enemyMitigation(plain, "Cold", 10), 11.5, 1e-9)
		local amount = Combat.damageEnemy(w.state, plain, 10.4, "Cold", false, false, 1)
		t.equal(amount, 12, "11.96 rounds to 12")
		t.near(plain.health, 30 - 12, 1e-9)
	end)

	t.test("Chill slows enemy movement", function()
		local w = Fixtures.emptyWorld(2)
		local p = Fixtures.addArcanist(w, 1)
		p.basicTimer = math.huge
		local a = Enemies.spawn(w.state, "Cinderling", 60, 5)
		local b = Enemies.spawn(w.state, "Cinderling", 60, 25)
		Enemies.activate(w.state, a)
		Enemies.activate(w.state, b)
		Fixtures.place(p, 20, 15)
		local apply: Types.StatusApply =
			{ kind = "Chill", chance = 1, duration = 5, magnitude = 0.5 }
		t.expect(
			Combat.applyStatus(w.state, "Enemy", a.id, a.statuses, apply, 10, 1, false),
			"applied"
		)
		w:step(0.5)
		local movedA, movedB = 60 - a.x, 60 - b.x
		t.expect(movedB > 0, "b moves")
		t.near(movedA / movedB, 0.5, 0.05, "half speed")
	end)

	t.test("Freeze stops an enemy and cancels its windup; bosses are chilled instead", function()
		local w = Fixtures.emptyWorld(3)
		local p = Fixtures.addArcanist(w, 1)
		p.basicTimer = math.huge
		Fixtures.place(p, 50, 15)
		local e = Enemies.spawn(w.state, "Cinderseer", 70, 15)
		Enemies.activate(w.state, e)
		e.cooldowns[1] = 0
		w:step(0.05)
		t.expect(e.telegraph ~= nil, "winding up")
		w:drainEvents()
		local spec = Combat.skillSpec({}, 1, Skills.FrostNova, 1, 1)
		spec.status = { kind = "Freeze", chance = 1, duration = 1, magnitude = 1 }
		e.health = 1e6
		Combat.hitEnemy(w.state, e, spec)
		t.expect(e.telegraph == nil, "windup cancelled")
		local ends = Fixtures.ofKind(w:drainEvents(), "TelegraphEnd")
		t.equal(#ends, 1)
		t.expect(ends[1].cancelled, "cancelled flag")
		local x = e.x
		e.cooldowns[1] = 0
		w:step(0.5)
		t.equal(e.x, x, "frozen in place")
		t.expect(e.telegraph == nil, "no attack while frozen")

		local boss = Enemies.spawn(w.state, "ScarecrowKing", 90, 15)
		local s = boss.statuses
		Combat.applyStatus(
			w.state,
			"Enemy",
			boss.id,
			s,
			spec.status :: Types.StatusApply,
			10,
			1,
			true
		)
		t.equal(s.freeze, 0, "boss not frozen")
		t.near(s.chillMag, Tuning.BOSS_FREEZE_CHILL, 1e-9, "boss chilled")
	end)

	t.test("Burn and Poison deal damage over time and can kill", function()
		local w = Fixtures.emptyWorld(4)
		local p = Fixtures.addArcanist(w, 1)
		p.basicTimer = math.huge
		local e = Enemies.spawn(w.state, "Cinderling", 80, 15)
		Combat.applyStatus(
			w.state,
			"Enemy",
			e.id,
			e.statuses,
			{ kind = "Burn", chance = 1, duration = 2, magnitude = 1 },
			4,
			1,
			false
		)
		Combat.applyStatus(
			w.state,
			"Enemy",
			e.id,
			e.statuses,
			{ kind = "Poison", chance = 1, duration = 2, magnitude = 1 },
			2,
			1,
			false
		)
		w:drainEvents()
		Fixtures.run(w, 2.05)
		local hits = Fixtures.ofKind(w:drainEvents(), "Hit")
		local fire, poison = 0, 0
		for _, h in hits do
			t.expect(h.dot, "dot flag")
			if h.damageType == "Fire" then
				fire += h.amount
			elseif h.damageType == "Poison" then
				poison += h.amount
			end
		end
		t.equal(fire, 8, "4 dps for 2 s")
		t.equal(poison, 4, "2 dps for 2 s")
		t.near(e.health, 30 - 12, 1e-9)
		Combat.applyStatus(
			w.state,
			"Enemy",
			e.id,
			e.statuses,
			{ kind = "Burn", chance = 1, duration = 10, magnitude = 1 },
			20,
			1,
			false
		)
		Fixtures.run(w, 2)
		t.equal(e.life, "Dead", "burned to death")
	end)

	t.test("statuses on players: chill slows the move budget, freeze blocks acting", function()
		local w = Fixtures.emptyWorld(5)
		local p = Fixtures.addArcanist(w, 1)
		p.statuses.freeze = 1
		local ok, err = w:castSkill(1, 1, 1, 0)
		t.expect(not ok and err == "Frozen", "cannot cast frozen")
		local dashOk = w:dash(1, 1, 0)
		t.expect(not dashOk, "cannot dash frozen")
		local x = p.x
		w:setInput(1, x + 0.5, p.y, 1, 0)
		t.equal(p.x, x, "cannot move frozen")
	end)
end
