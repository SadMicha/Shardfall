--!strict
-- Run structure, portals, determinism, an end-to-end bot run and the
-- step-time / snapshot-size budget.

local Bot = require("./lib/SimBot")
local Combat = require("../src/shared/Sim/Combat")
local Config = require("../src/shared/Config")
local Enemies = require("../src/shared/Sim/Enemies")
local Fixtures = require("./lib/SimFixtures")
local Projectiles = require("../src/shared/Sim/Projectiles")
local Runs = require("../src/shared/Data/Runs")
local SimTypes = require("../src/shared/Sim/SimTypes")
local SnapshotCodec = require("../src/shared/Net/SnapshotCodec")
local Skills = require("../src/shared/Data/Skills")
local TestKit = require("./lib/TestKit")
local Tuning = require("../src/shared/Sim/Tuning")

local DT = 1 / Config.SIM_HZ

type World = Fixtures.World

type RunResult = {
	outcome: string,
	minutes: number,
	kills: number,
	deaths: number,
	items: number,
	salvaged: number,
	level: number,
	arenas: number,
	events: { SimTypes.SimEvent }?,
}

-- Plays AshenFields1 with the bot until the run ends or `maxMinutes` pass.
local function botRun(
	seed: number,
	maxMinutes: number,
	keepEvents: boolean,
	skill: Bot.Skill?
): RunResult
	local w = Fixtures.world(seed)
	local settings = Fixtures.settings()
	settings.autoSalvageCommon = true
	local p = Fixtures.addArcanist(w, 1, nil, settings)
	local deaths, items, salvaged = 0, 0, 0
	local all: { SimTypes.SimEvent } = {}
	local steps = math.floor(maxMinutes * 60 / DT)
	for _ = 1, steps do
		Bot.act(w, 1, DT, skill)
		w:step(DT)
		for _, e in w:drainEvents() do
			if e.kind == "PlayerDied" then
				deaths += 1
			elseif e.kind == "ItemPickedUp" then
				items += 1
			elseif e.kind == "Salvaged" then
				salvaged += 1
			end
			if keepEvents then
				table.insert(all, e)
			end
		end
		if w:getState() ~= "Running" then
			break
		end
	end
	return {
		outcome = w:getState(),
		minutes = w:getTime() / 60,
		kills = w:getCounts().kills,
		deaths = deaths,
		items = items,
		salvaged = salvaged,
		level = p.character.level,
		arenas = w:getArenaIndex(),
		events = if keepEvents then all else nil,
	}
end

return function(t: TestKit.T)
	t.test("run layout: seeded arena chain from the pool, boss room last", function()
		for seed = 1, 20 do
			local w = Fixtures.world(seed)
			local plan = w.state.plan
			local run = Runs.AshenFields1
			t.expect(#plan >= run.arenas.min + 1 and #plan <= run.arenas.max + 1, "arena count")
			t.equal(plan[#plan].def.id, run.bossArena)
			for i = 1, #plan - 1 do
				local def = plan[i].def
				t.expect(table.find(run.arenaPool, def.id) ~= nil, "from the pool")
				t.expect(
					#plan[i].packs >= def.packs.min and #plan[i].packs <= def.packs.max,
					"pack count"
				)
				for _, pack in plan[i].packs do
					t.expect(
						pack.x > Tuning.SPAWN_X + Tuning.AGGRO_RADIUS,
						"no pack awake at the entrance"
					)
					t.expect(#pack.members >= 3, "pack sizes from the enemy defs")
				end
			end
		end
		local a, b = Fixtures.world(5), Fixtures.world(5)
		t.equal(#a.state.plan, #b.state.plan)
		for i, arena in a.state.plan do
			t.equal(arena.def.id, b.state.plan[i].def.id, "same seed, same chain")
		end
	end)

	t.test("elites appear in roughly eliteChancePerArena of arenas", function()
		local arenas, elites = 0, 0
		for seed = 1, 60 do
			local w = Fixtures.world(seed)
			for i = 1, #w.state.plan - 1 do
				arenas += 1
				for _, pack in w.state.plan[i].packs do
					local mods = #pack.members[1].mods
					if mods > 0 then
						elites += 1
						t.expect(
							mods >= Config.ELITE_MODS.min and mods <= Config.ELITE_MODS.max,
							"mod count"
						)
					end
				end
			end
		end
		local share = elites / arenas
		t.expect(share > 0.18 and share < 0.42, `elite share {share}`)
	end)

	t.test("clearing an arena opens the portal; walking in moves the party", function()
		local w = Fixtures.world(3)
		local p = Fixtures.addArcanist(w, 1)
		local q = Fixtures.addArcanist(w, 2)
		for _, e in w.state.enemies do
			Combat.killEnemy(w.state, e, false, false)
		end
		w:step(DT)
		local events = w:drainEvents()
		local cleared = Fixtures.ofKind(events, "ArenaCleared")
		t.equal(#cleared, 1)
		t.expect(w.state.portalOpen, "portal open")
		t.equal(cleared[1].portalX, w:getArenaDef().width - Tuning.PORTAL_INSET)
		Combat.damagePlayer(w.state, q, 1e6, "Void", false)
		Fixtures.place(p, w.state.portalX, w.state.portalY)
		w:step(DT)
		events = w:drainEvents()
		local changed = Fixtures.ofKind(events, "ArenaChanged")
		t.equal(#changed, 1)
		t.equal(changed[1].index, 2)
		t.equal(changed[1].arenaId, w.state.plan[2].def.id)
		t.equal(w:getArenaIndex(), 2)
		t.equal(p.x, Tuning.SPAWN_X, "party at the entrance")
		t.equal(q.x, Tuning.SPAWN_X, "dead members move too")
		t.equal(#Fixtures.ofKind(events, "Correction"), 2, "clients snap")
		t.expect(not w.state.portalOpen, "portal closed in the new arena")
		t.expect(#w.state.enemies > 0, "new packs")
	end)

	t.test("killing the boss completes the run", function()
		local w = Fixtures.world(4)
		local p = Fixtures.addArcanist(w, 1)
		for i = 1, w:getArenaCount() - 1 do
			for _, e in w.state.enemies do
				Combat.killEnemy(w.state, e, false, false)
			end
			w:step(DT)
			Fixtures.place(p, w.state.portalX, w.state.portalY)
			w:step(DT)
			t.equal(w:getArenaIndex(), i + 1)
		end
		t.expect(w:getArenaDef().isBossRoom, "boss room")
		local boss = w.state.enemies[1]
		t.expect(boss.def.isBoss, "boss spawned")
		w:drainEvents()
		Combat.killEnemy(w.state, boss, true, false)
		w:step(DT)
		t.equal(w:getState(), "Completed")
		local events = w:drainEvents()
		t.equal(#Fixtures.ofKind(events, "RunCompleted"), 1)
		t.expect(#Fixtures.ofKind(events, "DropSpawned") >= 3, "boss loot")
		Fixtures.run(w, 1)
		t.equal(w:getState(), "Completed", "stays completed while drops are collected")
	end)

	t.test("determinism: same seed and inputs give identical event streams", function()
		local a = botRun(77, 1.5, true)
		local b = botRun(77, 1.5, true)
		local ea, eb = a.events :: { SimTypes.SimEvent }, b.events :: { SimTypes.SimEvent }
		t.expect(#ea > 500, `plenty of events: {#ea}`)
		t.equal(#ea, #eb, "same event count")
		t.equal(ea, eb, "identical events")
		local c = botRun(78, 1.5, true)
		t.expect(
			#(c.events :: { SimTypes.SimEvent }) ~= #ea or c.kills ~= a.kills,
			"another seed differs"
		)
	end)

	t.test("end-to-end: a level-1 Arcanist bot plays AshenFields1", function()
		local results: { RunResult } = {}
		for _, mode in
			{ { name = "expert", skill = Bot.EXPERT }, { name = "novice", skill = Bot.NOVICE } }
		do
			for _, seed in { 1, 2, 3 } do
				local r = botRun(seed, 30, false, mode.skill)
				table.insert(results, r)
				print(
					string.format(
						"    [bot %s seed %d] outcome=%s minutes=%.2f arenas=%d kills=%d deaths=%d items=%d salvaged=%d level=%d",
						mode.name,
						seed,
						r.outcome,
						r.minutes,
						r.arenas,
						r.kills,
						r.deaths,
						r.items,
						r.salvaged,
						r.level
					)
				)
			end
		end
		for _, r in results do
			t.expect(r.outcome ~= "Failed", "campaign runs have unlimited revives")
			t.expect(r.kills > 50, "the bot fights")
		end
	end)

	t.test("performance: 60 active enemies, 4 players, ~40 projectiles", function()
		local w = Fixtures.emptyWorld(9)
		local arena = w:getArenaDef()
		local players = {}
		for id = 1, 4 do
			local p = Fixtures.addArcanist(w, id)
			Fixtures.place(p, 20, 6 + id * 4)
			p.invulnerable = math.huge
			table.insert(players, p)
		end
		local kinds = { "Cinderling", "HuskArcher", "Cinderseer", "EmberHound" } -- exploders would self-destruct
		for i = 1, 60 do
			local e =
				Enemies.spawn(w.state, kinds[(i % #kinds) + 1], 40 + (i % 12) * 4, 2 + (i % 9) * 3)
			e.maxHealth, e.health = 1e9, 1e9
			Enemies.activate(w.state, e)
		end
		local spec = Combat.skillSpec({}, 1, Skills.Frostbolt, 1, 1)
		local function topUp()
			local i = 0
			while #w.state.projectiles < 40 do
				i += 1
				local p = players[(i % 4) + 1]
				local angle = (i % 7 - 3) * 0.05
				local proj = Projectiles.spawn(
					w.state,
					"Player",
					"Frostbolt",
					p.id,
					p.x,
					p.y,
					math.cos(angle),
					math.sin(angle),
					50,
					1.5,
					arena.width
				)
				proj.spec = spec
				proj.pierce = 1000
			end
		end
		for _ = 1, 20 do
			topUp()
			w:step(DT)
			w:drainEvents()
		end
		local steps = 400
		local total = 0
		local maxEnemies, maxProjectiles = 0, 0
		for _ = 1, steps do
			topUp()
			for _, p in players do
				p.dead, p.health = false, p.maxHealth
			end
			local start = os.clock()
			w:step(DT)
			total += os.clock() - start
			w:drainEvents()
			local counts = w:getCounts()
			maxEnemies = math.max(maxEnemies, counts.active)
			maxProjectiles = math.max(maxProjectiles, counts.projectiles)
		end
		local avgMs = total / steps * 1000
		local snap = w:snapshot()
		local size = buffer.len(SnapshotCodec.encode(snap))
		print(
			string.format(
				"    [perf] avg step %.3f ms over %d steps (%d active enemies, %d players, %d projectiles); snapshot %d bytes (%d enemies, %d projectiles, %d telegraphs)",
				avgMs,
				steps,
				maxEnemies,
				#players,
				maxProjectiles,
				size,
				#snap.enemies,
				#snap.projectiles,
				#snap.telegraphs
			)
		)
		t.equal(maxEnemies, 60)
		t.expect(avgMs < 1, `step under 1 ms: {avgMs}`)
		t.expect(size < 2048, `snapshot under 2 KB: {size}`)
	end)
end
