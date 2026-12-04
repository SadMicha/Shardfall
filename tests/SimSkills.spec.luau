--!strict
local Enemies = require("../src/shared/Sim/Enemies")
local Fixtures = require("./lib/SimFixtures")
local Runes = require("../src/shared/Data/Runes")
local SimTypes = require("../src/shared/Sim/SimTypes")
local StateTypes = require("../src/shared/Sim/StateTypes")
local Skills = require("../src/shared/Data/Skills")
local TestKit = require("./lib/TestKit")

type World = Fixtures.World

-- A stationary, very tough target.
local function dummy(w: World, x: number, y: number): StateTypes.EnemyState
	local e = Enemies.spawn(w.state, "Cinderling", x, y)
	e.moveSpeed = 0
	e.maxHealth, e.health = 1e5, 1e5
	return e
end

-- A player at (10, 15) facing right, with no crits and no basic attack.
local function setup(seed: number): (World, StateTypes.PlayerState)
	local w = Fixtures.emptyWorld(seed)
	local p = Fixtures.addArcanist(w, 1)
	p.character.level = 10 -- all four skill slots unlocked
	w:refreshPlayer(1)
	p.health, p.mana = p.maxHealth, p.maxMana
	Fixtures.place(p, 10, 15)
	p.stats.CritChancePct = 0
	p.basicTimer = math.huge
	w:drainEvents()
	return w, p
end

local function hitsOn(events: { SimTypes.SimEvent }, id: number): { any }
	local out = {}
	for _, h in Fixtures.ofKind(events, "Hit") do
		if h.target == id and h.targetKind == "Enemy" and not h.dot then
			table.insert(out, h)
		end
	end
	return out
end

return function(t: TestKit.T)
	t.test("cast validation: slot, lock, ownership, dead", function()
		local w, p = setup(1)
		local char = p.character
		for _, slot in { 0, 5, 1.5 } do
			local ok, err = w:castSkill(1, slot, 1, 0)
			t.expect(not ok and err == "BadSlot", `slot {slot}: {err}`)
		end
		char.level = 5
		local ok, err = w:castSkill(1, 4, 1, 0)
		t.expect(not ok and err == "SlotLocked", `locked: {err}`)
		char.level = 10
		ok, err = w:castSkill(1, 3, 1, 0)
		t.expect(not ok and err == "EmptySlot", `empty: {err}`)
		char.skills[3] = { skill = "Meteor", level = 1, runes = {} }
		ok, err = w:castSkill(1, 3, 1, 0)
		t.expect(not ok and err == "NotOwned", `not owned: {err}`)
		table.insert(char.ownedSkills, "Meteor")
		w:refreshPlayer(1)
		ok, err = w:castSkill(1, 3, 1, 0)
		t.expect(not ok and err == "Cooldown", `new skill starts on cooldown: {err}`)
		p.dead = true
		ok, err = w:castSkill(1, 1, 1, 0)
		t.expect(not ok and err == "Dead", `dead: {err}`)
		ok, err = w:castSkill(99, 1, 1, 0)
		t.expect(not ok and err == "NoPlayer", "unknown player")
	end)

	t.test("cooldown, cooldown recovery and mana", function()
		local w, p = setup(2)
		local mana = p.mana
		t.expect((w:castSkill(1, 1, 1, 0)), "first cast")
		t.near(p.mana, mana - Skills.Frostbolt.manaCost, 1e-9, "mana spent")
		local ok, err = w:castSkill(1, 1, 1, 0)
		t.expect(not ok and err == "Cooldown", "on cooldown")
		Fixtures.run(w, 1.4)
		t.expect(not (w:castSkill(1, 1, 1, 0)), "still cooling at 1.4 s")
		Fixtures.run(w, 0.15)
		t.expect((w:castSkill(1, 1, 1, 0)), "ready after 1.5 s")
		Fixtures.run(w, 1.6)
		p.stats.CooldownRecoveryPct = 100
		t.expect((w:castSkill(1, 1, 1, 0)), "ready again")
		Fixtures.run(w, 0.8)
		t.expect((w:castSkill(1, 1, 1, 0)), "double recovery: ready after 0.75 s")
		p.mana = 5
		Fixtures.run(w, 2)
		p.mana = 5
		ok, err = w:castSkill(1, 1, 1, 0)
		t.expect(not ok and err == "Mana", `no mana: {err}`)
	end)

	t.test("snapshot reports the remaining cooldown per slot", function()
		local w = setup(3)
		w:castSkill(1, 2, 1, 0)
		w:step(0.05)
		local cds = w:snapshot().players[1].cooldowns
		t.equal(cds[1], 0, "slot 1 ready")
		t.near(cds[2], Skills.FrostNova.cooldown - 0.05, 1e-6, "slot 2 cooling")
	end)

	t.test("projectile hits the first enemy in line and applies its status", function()
		local w = setup(4)
		local near, far = dummy(w, 25, 15), dummy(w, 30, 15)
		w:castSkill(1, 1, 1, 0)
		Fixtures.run(w, 1)
		local events = w:drainEvents()
		t.equal(#hitsOn(events, near.id), 1, "near hit")
		t.equal(#hitsOn(events, far.id), 0, "no pierce")
		t.expect(near.statuses.chill > 0, "chilled")
		t.equal(#Fixtures.ofKind(events, "ProjectileEnd"), 1)
	end)

	t.test("pierce passes through", function()
		local w = setup(5)
		local a, b = dummy(w, 25, 15), dummy(w, 30, 15)
		w:castSkill(1, 1, 1, 0)
		w.state.projectiles[1].pierce = 1
		Fixtures.run(w, 1)
		local events = w:drainEvents()
		t.equal(#hitsOn(events, a.id), 1)
		t.equal(#hitsOn(events, b.id), 1, "pierced into the second")
	end)

	t.test("chain jumps to up to `chain` more enemies with falloff", function()
		local w, p = setup(15)
		table.insert(p.character.ownedSkills, "ChainBolt")
		p.character.skills[1] = { skill = "ChainBolt", level = 1, runes = {} }
		w:refreshPlayer(1)
		p.slots[1].charges = 1
		local chainTargets = {}
		for i = 0, 4 do
			table.insert(chainTargets, dummy(w, 20 + i * 10, 15))
		end
		t.expect((w:castSkill(1, 1, 1, 0)), "cast chain bolt")
		Fixtures.run(w, 2)
		local events = w:drainEvents()
		for i = 1, 4 do
			t.equal(#hitsOn(events, chainTargets[i].id), 1, `target {i} hit`)
		end
		t.equal(#hitsOn(events, chainTargets[5].id), 0, "chain stops after 3 jumps")
		t.equal(#Fixtures.ofKind(events, "ProjectileSpawn"), 4, "one projectile per jump")
	end)

	t.test("nova hits everything inside its radius only", function()
		local w = setup(6)
		local inside, outside = dummy(w, 18, 15), dummy(w, 30, 15)
		w:castSkill(1, 2, 1, 0)
		local events = w:drainEvents()
		t.equal(#hitsOn(events, inside.id), 1)
		t.equal(#hitsOn(events, outside.id), 0)
	end)

	t.test("ground areas: delayed single hit and lingering ticks", function()
		local w, p = setup(7)
		local char = p.character
		char.level = 10
		table.insert(char.ownedSkills, "Meteor")
		table.insert(char.ownedSkills, "Blizzard")
		char.skills[3] = { skill = "Meteor", level = 1, runes = {} }
		char.skills[4] = { skill = "Blizzard", level = 1, runes = {} }
		w:refreshPlayer(1)
		p.slots[3].charges, p.slots[4].charges = 1, 1
		local target = dummy(w, 30, 15)
		t.expect((w:castSkill(1, 3, 1, 0, 20)), "meteor at 20 studs")
		Fixtures.run(w, 0.85)
		t.equal(#hitsOn(w:drainEvents(), target.id), 0, "not before the delay")
		Fixtures.run(w, 0.1)
		local events = w:drainEvents()
		t.equal(#hitsOn(events, target.id), 1, "single hit")
		t.equal(#Fixtures.ofKind(events, "AreaEnd"), 1)

		t.expect((w:castSkill(1, 4, 1, 0, 20)), "blizzard")
		Fixtures.run(w, 5)
		local ticks = #hitsOn(w:drainEvents(), target.id)
		t.expect(ticks >= 8 and ticks <= 9, `blizzard ticks: {ticks}`)
	end)

	t.test("Split rune forks on the first hit, forks skip the first target", function()
		local w, p = setup(8)
		p.character.skills[1].runes = { "Split" }
		local a = dummy(w, 20, 15)
		local b, c, d = dummy(w, 32, 15), dummy(w, 30, 22), dummy(w, 30, 8)
		w:castSkill(1, 1, 1, 0)
		Fixtures.run(w, 1.5)
		local events = w:drainEvents()
		t.equal(#Fixtures.ofKind(events, "ProjectileSpawn"), 1 + Runes.Split.params.count)
		t.equal(#hitsOn(events, a.id), 1, "first target hit once")
		local forkHits = #hitsOn(events, b.id) + #hitsOn(events, c.id) + #hitsOn(events, d.id)
		t.expect(forkHits >= 2, `forks hit others: {forkHits}`)
	end)

	t.test("Echo rune repeats once at reduced damage without extra cost", function()
		local w, p = setup(9)
		p.character.skills[2].runes = { "Echo" }
		local e = dummy(w, 15, 15)
		local mana = p.mana
		w:castSkill(1, 2, 1, 0)
		local manaAfter = p.mana
		Fixtures.run(w, 1)
		local events = w:drainEvents()
		local casts = Fixtures.ofKind(events, "Cast")
		t.equal(#casts, 2, "cast + echo")
		t.expect(not casts[1].echo and casts[2].echo, "echo flag")
		t.near(manaAfter, mana - Skills.FrostNova.manaCost, 1e-9, "paid once")
		local hits = hitsOn(events, e.id)
		t.equal(#hits, 2)
		local flat = p.stats.SpellDamageFlat or 0
		t.expect(
			hits[2].amount <= math.ceil((38 + flat) * Runes.Echo.params.damageMult) + 1,
			"echo is weaker"
		)
	end)

	t.test("Linger rune leaves a damaging area where the projectile hit", function()
		local w, p = setup(10)
		p.character.skills[1].runes = { "Linger" }
		local e = dummy(w, 25, 15)
		w:castSkill(1, 1, 1, 0)
		Fixtures.run(w, 3.5)
		local events = w:drainEvents()
		local spawns = Fixtures.ofKind(events, "AreaSpawn")
		t.equal(#spawns, 1)
		t.equal(spawns[1].area, "Linger")
		t.near(spawns[1].x, 25 - 1.4 - 1.5, 2.6, "at the hit point (within one step)")
		local hits = #hitsOn(events, e.id)
		t.expect(hits >= 6, `direct hit + linger ticks: {hits}`)
	end)

	t.test("Siphon rune restores health and mana on hit", function()
		local w, p = setup(11)
		p.character.skills[2].runes = { "Siphon" }
		dummy(w, 15, 15)
		dummy(w, 12, 18)
		p.health, p.mana = 50, 60
		p.stats.HealthRegen, p.stats.ManaRegen = 0, 0
		w:castSkill(1, 2, 1, 0)
		local manaGain = p.mana - (60 - Skills.FrostNova.manaCost)
		t.near(manaGain, 2 * Runes.Siphon.params.manaOnHit, 1e-9, "mana per hit")
		t.expect(p.health > 50, "healed")
	end)

	t.test("Split + Echo + Linger compose without recursion", function()
		local w, p = setup(12)
		p.character.skills[1].runes = { "Split", "Echo", "Linger" }
		for i = 0, 6 do
			dummy(w, 22 + i * 3, 9 + i * 2)
		end
		w:castSkill(1, 1, 1, 0)
		Fixtures.run(w, 5)
		local events = w:drainEvents()
		local spawns = #Fixtures.ofKind(events, "ProjectileSpawn")
		t.equal(spawns, 2 * (1 + Runes.Split.params.count), "cast + echo, each forking once")
		local lingers = 0
		for _, a in Fixtures.ofKind(events, "AreaSpawn") do
			if a.area == "Linger" then
				lingers += 1
			end
		end
		t.expect(lingers >= 1 and lingers <= 2, `one linger per primary hit: {lingers}`)
		t.equal(#Fixtures.ofKind(events, "Cast"), 2)
		t.equal(#w.state.projectiles, 0, "all projectiles finished")
		t.equal(#w.state.pending, 0, "no pending echoes")
	end)

	t.test("runes over the socket limit or for another delivery are ignored", function()
		local w, p = setup(13)
		p.character.skills[2].runes = { "Split" } -- Split does not apply to Nova
		dummy(w, 15, 15)
		w:castSkill(1, 2, 1, 0)
		Fixtures.run(w, 1)
		t.equal(#Fixtures.ofKind(w:drainEvents(), "ProjectileSpawn"), 0)
	end)

	t.test("basic attack fires automatically at the nearest enemy in range", function()
		local w, p = setup(14)
		local far = dummy(w, 10 + 40, 15)
		p.basicTimer = 0
		Fixtures.run(w, 1)
		t.equal(#Fixtures.ofKind(w:drainEvents(), "Cast"), 0, "nothing in range")
		local near = dummy(w, 30, 15)
		Fixtures.run(w, 3)
		local events = w:drainEvents()
		local casts = Fixtures.ofKind(events, "Cast")
		t.expect(#casts >= 4 and #casts <= 6, `0.6 s rate over 3 s: {#casts}`)
		t.equal(casts[1].slot, 0)
		t.expect(#hitsOn(events, near.id) >= 4, "hits the near one")
		t.equal(#hitsOn(events, far.id), 0)
		p.stats.AttackSpeedPct = 100
		w:drainEvents()
		Fixtures.run(w, 3)
		local faster = #Fixtures.ofKind(w:drainEvents(), "Cast")
		t.expect(faster >= 9 and faster <= 11, `+100% attack speed doubles the rate: {faster}`)
	end)
end
