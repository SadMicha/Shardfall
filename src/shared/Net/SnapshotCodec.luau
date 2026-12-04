--!strict
-- Compact binary codec for Sim snapshots (pure; runs under Lune).
--
-- Layout (little endian, as written by the `buffer` library):
--   header   u8 version, u32 tick, u8 arenaIndex, u8 flags(1 = portal open),
--            u16 portalX, u16 portalY, u16 counts x5 (players, enemies,
--            projectiles, areas, telegraphs)
--   player   f64 id, u16 x, u16 y, i8 aimX, i8 aimY, u16 health, u16 maxHealth,
--            u16 mana, u16 maxMana, u8 level, u8 flags, u8 dashCharges,
--            u8 potion count, u8 charges each, u8 potion-active bits,
--            u8 cooldown count, u16 centiseconds each
--   enemy    u16 id, u8 def, u16 x, u16 y, u8 health (1/255), u8 flags      = 9 bytes
--   proj.    u16 id, u8 kind, u8 team, u16 x, u16 y, i8 dx, i8 dy            = 10 bytes
--   area     u16 id, u8 kind, u16 x, u16 y, u16 radius, u8 active           = 10 bytes
--   tele.    u16 id, u8 shape, u16 x, u16 y, i8 dirX, i8 dirY, u16 radius,
--            u16 length, u16 remaining (centiseconds)                       = 15 bytes
-- Positions / radii are quantised to 1/16 stud (0..4095.9), directions to
-- 1/127, an enemy's health fraction to 1/255 (never 0 while alive).
-- Entity ids are u16: the simulation wraps its ids at 65535 (Sim/Core).

local Enemies = require("../Data/Enemies")
local SimTypes = require("../Sim/SimTypes")
local Skills = require("../Data/Skills")

type Snapshot = SimTypes.Snapshot

local VERSION = 1
local POS_SCALE = 16
local DIR_SCALE = 127
local TIME_SCALE = 100

local HEADER_SIZE = 1 + 4 + 1 + 1 + 2 + 2 + 2 * 5
local ENEMY_SIZE = 9
local PROJECTILE_SIZE = 10
local AREA_SIZE = 10
local TELEGRAPH_SIZE = 15

local function sortedKeys<T>(map: { [string]: T }): { string }
	local out: { string } = {}
	for key in map do
		table.insert(out, key)
	end
	table.sort(out)
	return out
end

-- Enemy definition ids (index 0 = unknown).
local ENEMY_IDS = sortedKeys(Enemies)

-- Projectile / area kinds: skill ids, "Linger", enemy attack ids, "Volatile".
local KIND_IDS: { string } = sortedKeys(Skills)
table.insert(KIND_IDS, "Linger")
do
	local attackSet: { [string]: boolean } = {}
	for _, def in Enemies do
		for _, attack in def.attacks do
			attackSet[attack.id] = true
		end
	end
	for _, id in sortedKeys(attackSet) do
		table.insert(KIND_IDS, id)
	end
end
table.insert(KIND_IDS, "Volatile")

local SHAPES: { SimTypes.TelegraphShape } = { "Circle", "Line", "Projectile" }
local TEAMS: { SimTypes.Team } = { "Player", "Enemy" }

local function indexMap(list: { string }): { [string]: number }
	local out: { [string]: number } = {}
	for i, id in list do
		out[id] = i
	end
	return out
end

local ENEMY_INDEX = indexMap(ENEMY_IDS)
local KIND_INDEX = indexMap(KIND_IDS)
local SHAPE_INDEX = indexMap(SHAPES)
local TEAM_INDEX = indexMap(TEAMS)

local function u16(n: number): number
	return math.clamp(math.floor(n + 0.5), 0, 65535)
end

local function pos(n: number): number
	return u16(n * POS_SCALE)
end

local function dir(n: number): number
	return math.clamp(math.floor(n * DIR_SCALE + 0.5), -127, 127)
end

local function playerSize(p: SimTypes.SnapshotPlayer): number
	return 8 + 2 + 2 + 1 + 1 + 2 * 4 + 1 + 1 + 1 + 1 + #p.potionCharges + 1 + 1 + 2 * #p.cooldowns
end

local function bits(flags: { boolean }): number
	local out = 0
	for i, flag in flags do
		if flag then
			out += bit32.lshift(1, i - 1)
		end
	end
	return out
end

local function bit(value: number, index: number): boolean
	return bit32.band(value, bit32.lshift(1, index - 1)) ~= 0
end

local SnapshotCodec = {}

SnapshotCodec.ENEMY_IDS = ENEMY_IDS
SnapshotCodec.KIND_IDS = KIND_IDS
SnapshotCodec.POS_SCALE = POS_SCALE

function SnapshotCodec.encode(snap: Snapshot): buffer
	local size = HEADER_SIZE
		+ ENEMY_SIZE * #snap.enemies
		+ PROJECTILE_SIZE * #snap.projectiles
		+ AREA_SIZE * #snap.areas
		+ TELEGRAPH_SIZE * #snap.telegraphs
	for _, p in snap.players do
		size += playerSize(p)
	end
	local b = buffer.create(size)
	local o = 0
	local function w8(v: number)
		buffer.writeu8(b, o, v)
		o += 1
	end
	local function wi8(v: number)
		buffer.writei8(b, o, v)
		o += 1
	end
	local function w16(v: number)
		buffer.writeu16(b, o, v)
		o += 2
	end

	w8(VERSION)
	buffer.writeu32(b, o, snap.tick % 4294967296)
	o += 4
	w8(math.clamp(snap.arenaIndex, 0, 255))
	w8(if snap.portalOpen then 1 else 0)
	w16(pos(snap.portalX))
	w16(pos(snap.portalY))
	w16(#snap.players)
	w16(#snap.enemies)
	w16(#snap.projectiles)
	w16(#snap.areas)
	w16(#snap.telegraphs)

	for _, p in snap.players do
		buffer.writef64(b, o, p.id)
		o += 8
		w16(pos(p.x))
		w16(pos(p.y))
		wi8(dir(p.aimX))
		wi8(dir(p.aimY))
		w16(u16(p.health))
		w16(u16(p.maxHealth))
		w16(u16(p.mana))
		w16(u16(p.maxMana))
		w8(math.clamp(p.level, 0, 255))
		w8(bits({ p.dead, p.dashing, p.frozen, p.chilled }))
		w8(math.clamp(p.dashCharges, 0, 255))
		w8(#p.potionCharges)
		for _, charges in p.potionCharges do
			w8(math.clamp(math.floor(charges), 0, 255))
		end
		w8(bits(p.potionActive))
		w8(#p.cooldowns)
		for _, cd in p.cooldowns do
			w16(u16(cd * TIME_SCALE))
		end
	end
	for _, e in snap.enemies do
		w16(e.id % 65536)
		w8(ENEMY_INDEX[e.def] or 0)
		w16(pos(e.x))
		w16(pos(e.y))
		local health = math.clamp(math.floor(e.health * 255 + 0.5), 0, 255)
		if health == 0 and e.health > 0 then
			health = 1
		end
		w8(health)
		w8(bits({ e.elite, e.windingUp, e.frozen, e.chilled, e.dormant }))
	end
	for _, proj in snap.projectiles do
		w16(proj.id % 65536)
		w8(KIND_INDEX[proj.kind] or 0)
		w8(TEAM_INDEX[proj.team] or 1)
		w16(pos(proj.x))
		w16(pos(proj.y))
		wi8(dir(proj.dx))
		wi8(dir(proj.dy))
	end
	for _, area in snap.areas do
		w16(area.id % 65536)
		w8(KIND_INDEX[area.kind] or 0)
		w16(pos(area.x))
		w16(pos(area.y))
		w16(pos(area.radius))
		w8(if area.active then 1 else 0)
	end
	for _, tele in snap.telegraphs do
		w16(tele.id % 65536)
		w8(SHAPE_INDEX[tele.shape] or 1)
		w16(pos(tele.x))
		w16(pos(tele.y))
		wi8(dir(tele.dirX))
		wi8(dir(tele.dirY))
		w16(pos(tele.radius))
		w16(pos(tele.length))
		w16(u16(tele.remaining * TIME_SCALE))
	end
	assert(o == size, "SnapshotCodec: size mismatch")
	return b
end

function SnapshotCodec.decode(b: buffer): Snapshot
	local o = 0
	local function r8(): number
		local v = buffer.readu8(b, o)
		o += 1
		return v
	end
	local function ri8(): number
		local v = buffer.readi8(b, o)
		o += 1
		return v
	end
	local function r16(): number
		local v = buffer.readu16(b, o)
		o += 2
		return v
	end
	local function rpos(): number
		return r16() / POS_SCALE
	end
	local function rdir(): number
		return ri8() / DIR_SCALE
	end

	local version = r8()
	assert(version == VERSION, `SnapshotCodec: unsupported version {version}`)
	local tick = buffer.readu32(b, o)
	o += 4
	local arenaIndex = r8()
	local portalOpen = r8() == 1
	local portalX = rpos()
	local portalY = rpos()
	local nPlayers, nEnemies, nProjectiles, nAreas, nTelegraphs = r16(), r16(), r16(), r16(), r16()

	local players: { SimTypes.SnapshotPlayer } = table.create(nPlayers)
	for i = 1, nPlayers do
		local id = buffer.readf64(b, o)
		o += 8
		local x, y = rpos(), rpos()
		local aimX, aimY = rdir(), rdir()
		local health, maxHealth, mana, maxMana = r16(), r16(), r16(), r16()
		local level = r8()
		local flags = r8()
		local dashCharges = r8()
		local potionCharges: { number } = {}
		for j = 1, r8() do
			potionCharges[j] = r8()
		end
		local activeBits = r8()
		local potionActive: { boolean } = {}
		for j = 1, #potionCharges do
			potionActive[j] = bit(activeBits, j)
		end
		local cooldowns: { number } = {}
		for j = 1, r8() do
			cooldowns[j] = r16() / TIME_SCALE
		end
		players[i] = {
			id = id,
			x = x,
			y = y,
			aimX = aimX,
			aimY = aimY,
			health = health,
			maxHealth = maxHealth,
			mana = mana,
			maxMana = maxMana,
			level = level,
			dead = bit(flags, 1),
			dashing = bit(flags, 2),
			frozen = bit(flags, 3),
			chilled = bit(flags, 4),
			dashCharges = dashCharges,
			potionCharges = potionCharges,
			potionActive = potionActive,
			cooldowns = cooldowns,
		}
	end

	local enemies: { SimTypes.SnapshotEnemy } = table.create(nEnemies)
	for i = 1, nEnemies do
		local id = r16()
		local def = ENEMY_IDS[r8()] or ""
		local x, y = rpos(), rpos()
		local health = r8() / 255
		local flags = r8()
		enemies[i] = {
			id = id,
			def = def,
			x = x,
			y = y,
			health = health,
			elite = bit(flags, 1),
			windingUp = bit(flags, 2),
			frozen = bit(flags, 3),
			chilled = bit(flags, 4),
			dormant = bit(flags, 5),
		}
	end

	local projectiles: { SimTypes.SnapshotProjectile } = table.create(nProjectiles)
	for i = 1, nProjectiles do
		local id = r16()
		local kind = KIND_IDS[r8()] or ""
		local team = TEAMS[r8()] or "Player"
		local x, y = rpos(), rpos()
		local dx, dy = rdir(), rdir()
		projectiles[i] = { id = id, kind = kind, team = team, x = x, y = y, dx = dx, dy = dy }
	end

	local areas: { SimTypes.SnapshotArea } = table.create(nAreas)
	for i = 1, nAreas do
		local id = r16()
		local kind = KIND_IDS[r8()] or ""
		local x, y = rpos(), rpos()
		local radius = rpos()
		local active = r8() == 1
		areas[i] = { id = id, kind = kind, x = x, y = y, radius = radius, active = active }
	end

	local telegraphs: { SimTypes.SnapshotTelegraph } = table.create(nTelegraphs)
	for i = 1, nTelegraphs do
		local id = r16()
		local shape = SHAPES[r8()] or "Circle"
		local x, y = rpos(), rpos()
		local dirX, dirY = rdir(), rdir()
		local radius, length = rpos(), rpos()
		local remaining = r16() / TIME_SCALE
		telegraphs[i] = {
			id = id,
			shape = shape,
			x = x,
			y = y,
			dirX = dirX,
			dirY = dirY,
			radius = radius,
			length = length,
			remaining = remaining,
		}
	end

	return {
		tick = tick,
		arenaIndex = arenaIndex,
		portalOpen = portalOpen,
		portalX = portalX,
		portalY = portalY,
		players = players,
		enemies = enemies,
		projectiles = projectiles,
		areas = areas,
		telegraphs = telegraphs,
	}
end

return table.freeze(SnapshotCodec)
