--!strict
local SimTypes = require("../src/shared/Sim/SimTypes")
local SnapshotCodec = require("../src/shared/Net/SnapshotCodec")
local TestKit = require("./lib/TestKit")

local POS_ERR = 0.5 / SnapshotCodec.POS_SCALE + 1e-9
local DIR_ERR = 0.5 / 127 + 1e-9

local ENEMY_DEFS =
	{ "Cinderling", "HuskArcher", "EmberHound", "BlastHusk", "Cinderseer", "ScarecrowKing" }
local PROJECTILE_KINDS =
	{ "ArcaneBolt", "Frostbolt", "ChainBolt", "ArcShards", "CinderArrow", "EmberVolley" }

-- A busy snapshot: 4 players, 60 enemies, 40 projectiles, areas, telegraphs.
local function busy(): SimTypes.Snapshot
	local players: { SimTypes.SnapshotPlayer } = {}
	for i = 1, 4 do
		local angle = i * 0.7
		table.insert(players, {
			id = 1000000000 + i * 12345,
			x = 10.37 * i,
			y = 3.141 * i,
			aimX = math.cos(angle),
			aimY = math.sin(angle),
			health = 100 + i,
			maxHealth = 180,
			mana = 37,
			maxMana = 112,
			level = 7,
			dead = i == 2,
			dashing = i == 3,
			frozen = i == 4,
			chilled = i == 1,
			dashCharges = i % 3,
			potionCharges = { 60, i * 3 },
			potionActive = { i % 2 == 0, true },
			cooldowns = { 0, 1.234, 4.99, 9.5 },
		})
	end
	local enemies: { SimTypes.SnapshotEnemy } = {}
	for i = 1, 60 do
		table.insert(enemies, {
			id = 60000 + i,
			def = ENEMY_DEFS[(i % #ENEMY_DEFS) + 1],
			x = (i * 3.71) % 220,
			y = (i * 1.93) % 34,
			health = (i % 10) / 9.5 + 0.001,
			elite = i % 7 == 0,
			windingUp = i % 3 == 0,
			frozen = i % 5 == 0,
			chilled = i % 4 == 0,
			dormant = i > 50,
		})
	end
	local projectiles: { SimTypes.SnapshotProjectile } = {}
	for i = 1, 40 do
		local angle = i * 0.37
		table.insert(projectiles, {
			id = i * 1000,
			kind = PROJECTILE_KINDS[(i % #PROJECTILE_KINDS) + 1],
			team = if i % 2 == 0 then "Player" else "Enemy",
			x = (i * 5.13) % 220,
			y = (i * 0.77) % 34,
			dx = math.cos(angle),
			dy = math.sin(angle),
		})
	end
	return {
		tick = 123456,
		arenaIndex = 4,
		portalOpen = true,
		portalX = 215,
		portalY = 16,
		players = players,
		enemies = enemies,
		projectiles = projectiles,
		areas = {
			{ id = 77, kind = "Linger", x = 50.5, y = 12.25, radius = 6, active = true },
			{ id = 78, kind = "Meteor", x = 80, y = 20, radius = 8, active = false },
		},
		telegraphs = {
			{
				id = 90,
				shape = "Line",
				x = 30,
				y = 10,
				dirX = 0.6,
				dirY = 0.8,
				radius = 3,
				length = 60,
				remaining = 0.73,
			},
			{
				id = 91,
				shape = "Circle",
				x = 40,
				y = 11,
				dirX = 1,
				dirY = 0,
				radius = 22,
				length = 0,
				remaining = 1.3,
			},
		},
	}
end

return function(t: TestKit.T)
	t.test("round trip within quantisation error", function()
		local snap = busy()
		local out = SnapshotCodec.decode(SnapshotCodec.encode(snap))
		t.equal(out.tick, snap.tick)
		t.equal(out.arenaIndex, snap.arenaIndex)
		t.equal(out.portalOpen, true)
		t.near(out.portalX, snap.portalX, POS_ERR)
		t.equal(#out.players, 4)
		for i, p in snap.players do
			local q = out.players[i]
			t.equal(q.id, p.id, "full player id")
			t.near(q.x, p.x, POS_ERR)
			t.near(q.y, p.y, POS_ERR)
			t.near(q.aimX, p.aimX, DIR_ERR)
			t.near(q.aimY, p.aimY, DIR_ERR)
			t.equal(q.health, p.health)
			t.equal(q.maxHealth, p.maxHealth)
			t.equal(q.mana, p.mana)
			t.equal(q.maxMana, p.maxMana)
			t.equal(q.level, p.level)
			t.equal(
				{ q.dead, q.dashing, q.frozen, q.chilled },
				{ p.dead, p.dashing, p.frozen, p.chilled }
			)
			t.equal(q.dashCharges, p.dashCharges)
			t.equal(q.potionCharges, p.potionCharges)
			t.equal(q.potionActive, p.potionActive)
			for j, cd in p.cooldowns do
				t.near(q.cooldowns[j], cd, 0.005 + 1e-9)
			end
		end
		t.equal(#out.enemies, 60)
		for i, e in snap.enemies do
			local f = out.enemies[i]
			t.equal(f.id, e.id % 65536)
			t.equal(f.def, e.def)
			t.near(f.x, e.x, POS_ERR)
			t.near(f.y, e.y, POS_ERR)
			t.near(
				f.health,
				math.min(1, e.health),
				1 / 255 + 1e-9,
				"1/255 (tiny health reads as 1/255)"
			)
			t.expect(f.health > 0, "alive enemies never read as 0 health")
			t.equal(
				{ f.elite, f.windingUp, f.frozen, f.chilled, f.dormant },
				{ e.elite, e.windingUp, e.frozen, e.chilled, e.dormant }
			)
		end
		for i, proj in snap.projectiles do
			local r = out.projectiles[i]
			t.equal(r.id, proj.id % 65536)
			t.equal(r.kind, proj.kind)
			t.equal(r.team, proj.team)
			t.near(r.x, proj.x, POS_ERR)
			t.near(r.dx, proj.dx, DIR_ERR)
			t.near(r.dy, proj.dy, DIR_ERR)
		end
		for i, area in snap.areas do
			local r = out.areas[i]
			t.equal({ r.id, r.kind, r.active }, { area.id, area.kind, area.active })
			t.near(r.radius, area.radius, POS_ERR)
		end
		for i, tele in snap.telegraphs do
			local r = out.telegraphs[i]
			t.equal({ r.id, r.shape }, { tele.id, tele.shape })
			t.near(r.dirX, tele.dirX, DIR_ERR)
			t.near(r.length, tele.length, POS_ERR)
			t.near(r.remaining, tele.remaining, 0.005 + 1e-9)
		end
	end)

	t.test("a 60-enemy, 4-player, 40-projectile snapshot is well under 2 KB", function()
		local size = buffer.len(SnapshotCodec.encode(busy()))
		t.expect(size < 1400, `size {size}`)
	end)

	t.test("empty snapshot and out-of-range values are safe", function()
		local snap: SimTypes.Snapshot = {
			tick = 0,
			arenaIndex = 1,
			portalOpen = false,
			portalX = -5,
			portalY = 99999,
			players = {},
			enemies = {},
			projectiles = {},
			areas = {},
			telegraphs = {},
		}
		local out = SnapshotCodec.decode(SnapshotCodec.encode(snap))
		t.equal(out.portalX, 0, "clamped low")
		t.near(out.portalY, 65535 / SnapshotCodec.POS_SCALE, 1e-9, "clamped high")
		t.equal(#out.players + #out.enemies + #out.projectiles, 0)
		t.equal(buffer.len(SnapshotCodec.encode(snap)), 21, "header only")
	end)
end
