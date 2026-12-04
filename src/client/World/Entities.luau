--!strict
-- Draws the run: players, enemies, projectiles, ground areas, red enemy
-- telegraphs, drops and the portal, as flat greybox Parts with a soft
-- ground shadow under everything that stands. Inputs:
--   onSnapshot(snapshot, serverTime)  ~10 Hz, positions for interpolation
--   onEvent(event, now)               SimEvents, one at a time, in order
--   update(now, dt, renderTime)       once per frame
-- Remote entities are drawn at `renderTime` (server clock, ~100 ms in the
-- past) between their last two snapshot samples; the local player is drawn
-- at its predicted position (LocalPlayer). Every Part comes from the pools.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Classes = require(ReplicatedStorage.Shared.Data.Classes)
local Config = require(ReplicatedStorage.Shared.Config)
local EnemyDefs = require(ReplicatedStorage.Shared.Data.Enemies)
local Interp = require(ReplicatedStorage.Shared.Logic.Interp)
local Potions = require(ReplicatedStorage.Shared.Data.Potions)
local Rarities = require(ReplicatedStorage.Shared.Data.Rarities)
local SimTypes = require(ReplicatedStorage.Shared.Sim.SimTypes)
local SkillDefs = require(ReplicatedStorage.Shared.Data.Skills)
local Types = require(ReplicatedStorage.Shared.Types)

local Effects = require(script.Parent.Effects)
local LocalPlayer = require(script.Parent.LocalPlayer)
local Palette = require(script.Parent.Palette)
local Plane = require(script.Parent.Plane)
local Pool = require(script.Parent.Pool)
local View = require(script.Parent.View)

type Snapshot = SimTypes.Snapshot
type SimEvent = SimTypes.SimEvent
type PartPool = Pool.PartPool
type Pools = Effects.Pools

local TUNING = table.freeze({
	THICKNESS = 0.08,
	ENEMY_HEIGHT_RATIO = 1.35, -- sprite height / width
	ELITE_SIZE = 1.3,
	ELITE_TINT = 0.45, -- share of void violet in an elite's colour
	BOSS_TINT = 0.25,
	DORMANT_DIM = 0.45, -- share of black in a dormant enemy's colour
	DORMANT_TRANSPARENCY = 0.25,
	PLAYER_WIDTH = 2.4,
	PLAYER_HEIGHT = 4.2,
	STAFF_SIZE = Vector3.new(0.35, 2.8, 0.08),
	SHADOW_SCALE = 1.1, -- shadow radius / body half width
	SHADOW_TRANSPARENCY = 0.55,
	EXTRAPOLATE = 0.5, -- max fraction of a snapshot interval drawn past the latest sample
	FLASH_TIME = 0.08,
	TINT_SHARE = 0.6,
	KNOCKBACK = 0.6, -- studs nudged per hit
	KNOCKBACK_BOSS = 0.15,
	KNOCKBACK_RATE = 14, -- 1/s decay of the nudge
	HP_BAR_HEIGHT = 0.35,
	HP_BAR_MIN_WIDTH = 2.6,
	HP_BAR_GAP = 0.6,
	PROJECTILE_LIFT = 1.6,
	PROJECTILE_MIN_SIZE = 0.7,
	PROJECTILE_RECONCILE = 1.0, -- studs off the predicted line before re-anchoring
	PROJECTILE_GRACE = 1.0, -- seconds past its range before a lost projectile is dropped
	AREA_TRANSPARENCY = 0.72,
	AREA_ACTIVE_TRANSPARENCY = 0.6,
	AREA_FILL_TRANSPARENCY = 0.45,
	TELEGRAPH_TRANSPARENCY = 0.65,
	TELEGRAPH_FILL_TRANSPARENCY = 0.35,
	MARKER_GRACE = 0.6, -- seconds an area / telegraph may outlive its expected end
	DROP_SIZE = 1.1,
	DROP_LIFT = 0.8,
	DROP_BOB = 0.25,
	DROP_BOB_SPEED = 3,
	DROP_BEAM = Vector3.new(0.3, 9, 0.05),
	DROP_FLY_TIME = 0.3,
	PORTAL_SIZE = Vector3.new(3.4, 6.4, 0.08),
	PORTAL_CORE = Vector3.new(1.8, 4.4, 0.08),
	PORTAL_RADIUS = 4,
	MUZZLE_OFFSET = 1.2,
	NUMBER_LIFT = 0.6,
	CRIT_SHAKE = 0.25,
	BOSS_DEATH_SHAKE = 0.6,
	LOCAL_DEATH_SHAKE = 0.4,
	BOSS_PHASE_SHAKE = 0.5,
})

----------------------------------------------------------------------
-- Static lookups
----------------------------------------------------------------------

type ProjectileInfo = { color: Color3, radius: number, speed: number, range: number }

local PROJECTILES: { [string]: ProjectileInfo } = {}
local AREA_COLORS: { [string]: Color3 } = {}
for id, def in SkillDefs do
	local color = Palette.damage[def.damageType]
	AREA_COLORS[id] = color
	PROJECTILES[id] = {
		color = color,
		radius = def.radius,
		speed = def.projectileSpeed or 50,
		range = def.range,
	}
end
for _, def in EnemyDefs do
	for _, attack in def.attacks do
		PROJECTILES[attack.id] = {
			color = Palette.damage[attack.damageType],
			radius = attack.radius,
			speed = attack.projectileSpeed or 30,
			range = attack.range * 1.3,
		}
	end
end
local DEFAULT_PROJECTILE: ProjectileInfo =
	{ color = Palette.damage.Physical, radius = 1, speed = 40, range = 40 }
local DEFAULT_AREA_COLOR = Palette.damage.Cold -- "Linger" and unknown kinds

local TINT_KEYS: { [Types.StatusKind]: number } = { Chill = 3, Burn = 4, Poison = 5, Shock = 6, Freeze = 2 }
local KEY_TINTS: { [number]: Types.StatusKind } = { [3] = "Chill", [4] = "Burn", [5] = "Poison", [6] = "Shock" }
local KEY_BASE, KEY_FLASH, KEY_FREEZE, KEY_DEAD = 0, 1, 2, 7

----------------------------------------------------------------------
-- Records
----------------------------------------------------------------------

-- A standing thing: enemy or player.
type Actor = {
	id: number,
	isPlayer: boolean,
	isLocal: boolean,
	def: string,
	body: BasePart,
	shadow: BasePart,
	staff: BasePart?,
	hpBack: BasePart?,
	hpFill: BasePart?,
	width: number,
	height: number,
	baseColor: Color3,
	colorKey: number,
	flashUntil: number,
	tintKind: Types.StatusKind?,
	tintUntil: number,
	frozen: boolean,
	chilled: boolean,
	dead: boolean,
	elite: boolean,
	dormant: boolean,
	boss: boolean,
	health: number,
	shownHealth: number,
	aimX: number,
	knockX: number,
	knockY: number,
	x0: number,
	y0: number,
	t0: number,
	x1: number,
	y1: number,
	t1: number,
	rx: number,
	ry: number,
	serial: number,
}

type Projectile = {
	body: BasePart,
	shadow: BasePart,
	x0: number,
	y0: number,
	dx: number,
	dy: number,
	speed: number,
	range: number,
	t0: number,
	fromSnapshot: boolean,
	serial: number,
	rx: number,
	ry: number,
}

type Marker = {
	outer: BasePart,
	inner: BasePart,
	outerPool: PartPool,
	innerPool: PartPool,
	isTelegraph: boolean,
	shape: SimTypes.TelegraphShape,
	x: number,
	y: number,
	dirX: number,
	dirY: number,
	radius: number,
	length: number,
	delay: number, -- areas: seconds until the first hit; telegraphs: windup
	duration: number, -- areas: lingering time after the delay
	t0: number,
	color: Color3,
	fromSnapshot: boolean,
	serial: number,
	activeShown: boolean,
}

type Drop = {
	body: BasePart,
	shadow: BasePart,
	beam: BasePart?,
	x: number,
	y: number,
	t0: number,
	flying: boolean,
	flyT: number,
	fromX: number,
	fromY: number,
}

----------------------------------------------------------------------
-- State
----------------------------------------------------------------------

local Entities = {}

local pools: Pools? = nil
local localId = 0
local localColor = Palette.rgb(Classes.Arcanist and Classes.Arcanist.color or 0x4FD8FF)
local otherColor = localColor:Lerp(Palette.white, 0.25)
local serial = 0
local now = 0

local enemies: { [number]: Actor } = {}
local players: { [number]: Actor } = {}
local projectiles: { [number]: Projectile } = {}
local areas: { [number]: Marker } = {}
local telegraphs: { [number]: Marker } = {}
local drops: { [number]: Drop } = {}
-- Ids that ended through an event; a stale snapshot must not revive them.
-- Value = serial of the last snapshot that still listed the id (-1 = none yet).
local killedEnemies: { [number]: number } = {}
local endedProjectiles: { [number]: number } = {}
local endedAreas: { [number]: number } = {}
local endedTelegraphs: { [number]: number } = {}

local portal: { body: BasePart, core: BasePart, ring: BasePart }? = nil
local portalOpen = false
local portalX, portalY = 0, 0

local function P(): Pools
	return pools :: Pools
end

function Entities.init(p: Pools)
	pools = p
end

-- Local player id and class colour (from the profile).
function Entities.setLocal(id: number, classId: string?)
	localId = id
	local def = if classId then Classes[classId] else nil
	if def then
		localColor = Palette.rgb(def.color)
		otherColor = localColor:Lerp(Palette.white, 0.25)
	end
	local me = players[id]
	if me then
		me.isLocal = true
		me.baseColor = localColor
		me.colorKey = -1
	end
end

----------------------------------------------------------------------
-- Actors
----------------------------------------------------------------------

local function enemyBaseColor(a: Actor): Color3
	local color = Palette.enemy[a.def] or Palette.enemyDefault
	if a.boss then
		color = color:Lerp(Palette.void, TUNING.BOSS_TINT)
	elseif a.elite then
		color = color:Lerp(Palette.void, TUNING.ELITE_TINT)
	end
	if a.dormant then
		color = color:Lerp(Palette.black, TUNING.DORMANT_DIM)
	end
	return color
end

local function newActor(id: number, isPlayer: boolean, def: string, x: number, y: number, t: number): Actor
	local p = P()
	local width, height, radius
	local boss, elite = false, false
	if isPlayer then
		width, height, radius = TUNING.PLAYER_WIDTH, TUNING.PLAYER_HEIGHT, Config.PLAYER_RADIUS
	else
		local enemyDef = EnemyDefs[def]
		radius = if enemyDef then enemyDef.radius else 1.5
		boss = enemyDef ~= nil and enemyDef.isBoss
		width = 2 * radius
		height = width * TUNING.ENEMY_HEIGHT_RATIO
	end
	local body = Pool.acquire(p.block, Palette.white, Vector3.new(width, height, TUNING.THICKNESS), 0)
	local shadow = Pool.acquire(
		p.ellipse,
		Palette.shadow,
		Plane.ellipseSize(math.max(radius, width / 2) * TUNING.SHADOW_SCALE, TUNING.THICKNESS),
		TUNING.SHADOW_TRANSPARENCY
	)
	local a: Actor = {
		id = id,
		isPlayer = isPlayer,
		isLocal = isPlayer and id == localId,
		def = def,
		body = body,
		shadow = shadow,
		staff = nil,
		hpBack = nil,
		hpFill = nil,
		width = width,
		height = height,
		baseColor = Palette.white,
		colorKey = -1,
		flashUntil = 0,
		tintKind = nil,
		tintUntil = 0,
		frozen = false,
		chilled = false,
		dead = false,
		elite = elite,
		dormant = false,
		boss = boss,
		health = 1,
		shownHealth = 1,
		aimX = 1,
		knockX = 0,
		knockY = 0,
		x0 = x,
		y0 = y,
		t0 = t,
		x1 = x,
		y1 = y,
		t1 = t,
		rx = x,
		ry = y,
		serial = serial,
	}
	if isPlayer then
		a.baseColor = if a.isLocal then localColor else otherColor
		a.staff = Pool.acquire(p.block, Palette.portalCore, TUNING.STAFF_SIZE, 0)
	else
		a.baseColor = enemyBaseColor(a)
	end
	return a
end

local function releaseHpBar(a: Actor)
	local p = P()
	if a.hpBack then
		Pool.release(p.block, a.hpBack)
		a.hpBack = nil
	end
	if a.hpFill then
		Pool.release(p.block, a.hpFill)
		a.hpFill = nil
	end
end

local function releaseActor(a: Actor)
	local p = P()
	Pool.release(p.block, a.body)
	Pool.release(p.ellipse, a.shadow)
	if a.staff then
		Pool.release(p.block, a.staff)
		a.staff = nil
	end
	releaseHpBar(a)
end

-- Elite enemies are drawn larger.
local function setElite(a: Actor, elite: boolean)
	if a.elite == elite then
		return
	end
	a.elite = elite
	local mult = if elite then TUNING.ELITE_SIZE else 1 / TUNING.ELITE_SIZE
	a.width *= mult
	a.height *= mult
	a.body.Size = Vector3.new(a.width, a.height, TUNING.THICKNESS)
	a.shadow.Size = Plane.ellipseSize(a.width / 2 * TUNING.SHADOW_SCALE, TUNING.THICKNESS)
	a.baseColor = enemyBaseColor(a)
	a.colorKey = -1
end

local function pushSample(a: Actor, x: number, y: number, t: number)
	if t <= a.t1 then
		-- Same or older server time: just replace the latest sample.
		a.x1, a.y1 = x, y
		return
	end
	a.x0, a.y0, a.t0 = a.x1, a.y1, a.t1
	a.x1, a.y1, a.t1 = x, y, t
end

local function colorFor(a: Actor, key: number): Color3
	if key == KEY_FLASH then
		return Palette.white
	elseif key == KEY_FREEZE then
		return Palette.status.Freeze
	elseif key == KEY_DEAD then
		return Palette.dead
	end
	local kind = KEY_TINTS[key]
	if kind then
		return a.baseColor:Lerp(Palette.status[kind], TUNING.TINT_SHARE)
	end
	return a.baseColor
end

local function updateColor(a: Actor)
	local key = KEY_BASE
	local tinted = a.tintKind ~= nil and now < a.tintUntil
	if now < a.flashUntil then
		key = KEY_FLASH
	elseif a.dead then
		key = KEY_DEAD
	elseif a.frozen or (tinted and a.tintKind == "Freeze") then
		key = KEY_FREEZE
	elseif tinted then
		key = TINT_KEYS[a.tintKind :: Types.StatusKind]
	elseif a.chilled then
		key = TINT_KEYS.Chill
	end
	if key ~= a.colorKey then
		a.colorKey = key
		a.body.Color = colorFor(a, key)
	end
end

local function updateHpBar(a: Actor)
	if a.isPlayer or a.boss or a.health >= 0.999 then
		if a.hpBack then
			releaseHpBar(a)
		end
		return
	end
	local p = P()
	local width = math.max(TUNING.HP_BAR_MIN_WIDTH, a.width)
	local back, fill = a.hpBack, a.hpFill
	if back == nil or fill == nil then
		back = Pool.acquire(p.block, Palette.hpBack, Vector3.new(width, TUNING.HP_BAR_HEIGHT, TUNING.THICKNESS), 0.15)
		fill = Pool.acquire(
			p.block,
			if a.elite then Palette.hpFillElite else Palette.hpFill,
			Vector3.new(width, TUNING.HP_BAR_HEIGHT * 0.7, TUNING.THICKNESS),
			0
		)
		a.hpBack, a.hpFill = back, fill
		a.shownHealth = -1
	end
	assert(back and fill, "unreachable")
	local fillWidth = math.max(0.05, width * a.health)
	if a.shownHealth ~= a.health then
		a.shownHealth = a.health
		fill.Size = Vector3.new(fillWidth, TUNING.HP_BAR_HEIGHT * 0.7, TUNING.THICKNESS)
	end
	local lift = a.height + TUNING.HP_BAR_GAP
	Pool.move(back, Plane.sprite(a.rx, a.ry, lift, 0.02))
	Pool.move(fill, Plane.sprite(a.rx - (width - fillWidth) / 2, a.ry, lift, 0.03))
end

local function drawActor(a: Actor, x: number, y: number)
	a.rx, a.ry = x, y
	updateColor(a)
	if a.dead then
		Pool.move(a.body, Plane.spriteRotated(x, y, a.width / 2, math.pi / 2))
	else
		Pool.move(a.body, Plane.sprite(x, y, a.height / 2))
	end
	Pool.move(a.shadow, Plane.ground(x, y, Plane.Z.shadows))
	local staff = a.staff
	if staff then
		if a.dead then
			staff.Transparency = 1
		else
			staff.Transparency = 0
			local side = if a.aimX >= 0 then 1 else -1
			Pool.move(staff, Plane.sprite(x + side * (a.width / 2 + 0.25), y, a.height * 0.55, 0.01))
		end
	end
	updateHpBar(a)
end

local function removeEnemy(id: number)
	local a = enemies[id]
	if a then
		releaseActor(a)
		enemies[id] = nil
	end
end

local function removePlayer(id: number)
	local a = players[id]
	if a then
		releaseActor(a)
		players[id] = nil
	end
end

-- Current drawn position of a player (predicted for the local player).
local function playerPosition(id: number, fallbackX: number, fallbackY: number): (number, number)
	if id == localId and LocalPlayer.hasPosition then
		return LocalPlayer.x + LocalPlayer.offsetX, LocalPlayer.y + LocalPlayer.offsetY
	end
	local a = players[id]
	if a then
		return a.rx, a.ry
	end
	return fallbackX, fallbackY
end

----------------------------------------------------------------------
-- Projectiles
----------------------------------------------------------------------

local function newProjectile(kind: string, x: number, y: number, dx: number, dy: number, speed: number?, range: number?): Projectile
	local p = P()
	local info = PROJECTILES[kind] or DEFAULT_PROJECTILE
	local d = math.max(TUNING.PROJECTILE_MIN_SIZE, info.radius * 1.6)
	local body = Pool.acquire(p.ellipse, info.color, Vector3.new(d, d, TUNING.THICKNESS), 0, Enum.Material.Neon)
	local shadow = Pool.acquire(
		p.ellipse,
		Palette.shadow,
		Plane.ellipseSize(d * 0.4, TUNING.THICKNESS),
		TUNING.SHADOW_TRANSPARENCY + 0.15
	)
	return {
		body = body,
		shadow = shadow,
		x0 = x,
		y0 = y,
		dx = dx,
		dy = dy,
		speed = speed or info.speed,
		range = range or info.range,
		t0 = now,
		fromSnapshot = false,
		serial = serial,
		rx = x,
		ry = y,
	}
end

local function removeProjectile(id: number)
	local v = projectiles[id]
	if v then
		local p = P()
		Pool.release(p.ellipse, v.body)
		Pool.release(p.ellipse, v.shadow)
		projectiles[id] = nil
	end
end

----------------------------------------------------------------------
-- Areas and telegraphs
----------------------------------------------------------------------

local function newMarker(
	isTelegraph: boolean,
	shape: SimTypes.TelegraphShape,
	x: number,
	y: number,
	dirX: number,
	dirY: number,
	radius: number,
	length: number,
	delay: number,
	duration: number,
	color: Color3
): Marker
	local p = P()
	local circle = shape == "Circle"
	local pool = if circle then p.ellipse else p.block
	local outerT = if isTelegraph then TUNING.TELEGRAPH_TRANSPARENCY else TUNING.AREA_TRANSPARENCY
	local innerT = if isTelegraph then TUNING.TELEGRAPH_FILL_TRANSPARENCY else TUNING.AREA_FILL_TRANSPARENCY
	local z = if isTelegraph then Plane.Z.telegraphs else Plane.Z.areas
	local outer, inner
	if circle then
		outer = Pool.acquire(pool, color, Plane.ellipseSize(radius, TUNING.THICKNESS), outerT)
		inner = Pool.acquire(pool, color, Plane.ellipseSize(0.01, TUNING.THICKNESS), innerT)
		outer.CFrame = Plane.ground(x, y, z)
		inner.CFrame = Plane.ground(x, y, z + 0.05)
	else
		local cx, cy, len, wid, angle = Plane.math.segment(x, y, dirX, dirY, length, radius)
		outer = Pool.acquire(pool, color, Vector3.new(len, wid, TUNING.THICKNESS), outerT)
		inner = Pool.acquire(pool, color, Vector3.new(0.01, wid, TUNING.THICKNESS), innerT)
		outer.CFrame = Plane.groundRotated(cx, cy, z, angle)
		inner.CFrame = Plane.groundRotated(x, y, z + 0.05, angle)
	end
	return {
		outer = outer,
		inner = inner,
		outerPool = pool,
		innerPool = pool,
		isTelegraph = isTelegraph,
		shape = shape,
		x = x,
		y = y,
		dirX = dirX,
		dirY = dirY,
		radius = radius,
		length = length,
		delay = delay,
		duration = duration,
		t0 = now,
		color = color,
		fromSnapshot = false,
		serial = serial,
		activeShown = false,
	}
end

local function releaseMarker(m: Marker)
	Pool.release(m.outerPool, m.outer)
	Pool.release(m.innerPool, m.inner)
end

local function removeArea(id: number)
	local m = areas[id]
	if m then
		releaseMarker(m)
		areas[id] = nil
	end
end

local function removeTelegraph(id: number)
	local m = telegraphs[id]
	if m then
		releaseMarker(m)
		telegraphs[id] = nil
	end
end

-- Fill of a marker: grows from nothing to full over `delay` seconds.
local function drawMarker(m: Marker)
	local elapsed = now - m.t0
	if not m.isTelegraph and elapsed >= m.delay then
		-- An active area: steady disc with a slow shimmer, fill hidden.
		if not m.activeShown then
			m.activeShown = true
			m.inner.Transparency = 1
		end
		m.outer.Transparency = TUNING.AREA_ACTIVE_TRANSPARENCY + 0.08 * math.sin(now * 6)
		return
	end
	local k = if m.delay > 0 then math.clamp(elapsed / m.delay, 0, 1) else 1
	local z = (if m.isTelegraph then Plane.Z.telegraphs else Plane.Z.areas) + 0.05
	if m.shape == "Circle" then
		m.inner.Size = Plane.ellipseSize(math.max(0.01, m.radius * k), TUNING.THICKNESS)
	else
		local cx, cy, len, wid, angle =
			Plane.math.segment(m.x, m.y, m.dirX, m.dirY, math.max(0.01, m.length * k), m.radius)
		m.inner.Size = Vector3.new(len, wid, TUNING.THICKNESS)
		Pool.move(m.inner, Plane.groundRotated(cx, cy, z, angle))
	end
end

----------------------------------------------------------------------
-- Drops and portal
----------------------------------------------------------------------

local function removeDrop(id: number)
	local d = drops[id]
	if d then
		local p = P()
		Pool.release(p.block, d.body)
		Pool.release(p.ellipse, d.shadow)
		if d.beam then
			Pool.release(p.block, d.beam)
		end
		drops[id] = nil
	end
end

local function setPortal(open: boolean, x: number, y: number)
	portalX, portalY = x, y
	if open == portalOpen then
		return
	end
	portalOpen = open
	local p = P()
	if open then
		portal = {
			ring = Pool.acquire(p.ellipse, Palette.portal, Plane.ellipseSize(TUNING.PORTAL_RADIUS, TUNING.THICKNESS), 0.6, Enum.Material.Neon),
			body = Pool.acquire(p.ellipse, Palette.portal, TUNING.PORTAL_SIZE, 0.15, Enum.Material.Neon),
			core = Pool.acquire(p.ellipse, Palette.portalCore, TUNING.PORTAL_CORE, 0.1, Enum.Material.Neon),
		}
	else
		local v = portal
		if v then
			Pool.release(p.ellipse, v.ring)
			Pool.release(p.ellipse, v.body)
			Pool.release(p.ellipse, v.core)
			portal = nil
		end
	end
end

----------------------------------------------------------------------
-- Snapshot
----------------------------------------------------------------------

local function pruneEnded(set: { [number]: number })
	for id, seen in set do
		if seen ~= serial then
			set[id] = nil
		end
	end
end

function Entities.onSnapshot(snap: Snapshot, serverTime: number, receivedAt: number)
	if pools == nil then
		return
	end
	now = receivedAt
	serial += 1

	for _, e in snap.enemies do
		if killedEnemies[e.id] then
			killedEnemies[e.id] = serial
			continue
		end
		local a = enemies[e.id]
		if a and a.def ~= e.def then
			removeEnemy(e.id)
			a = nil
		end
		if a == nil then
			a = newActor(e.id, false, e.def, e.x, e.y, serverTime)
			enemies[e.id] = a
		end
		assert(a, "unreachable")
		pushSample(a, e.x, e.y, serverTime)
		setElite(a, e.elite)
		if a.dormant ~= e.dormant then
			a.dormant = e.dormant
			a.baseColor = enemyBaseColor(a)
			a.colorKey = -1
			a.body.Transparency = if e.dormant then TUNING.DORMANT_TRANSPARENCY else 0
		end
		a.health = e.health
		a.frozen, a.chilled = e.frozen, e.chilled
		a.serial = serial
	end
	for id, a in enemies do
		if a.serial ~= serial then
			removeEnemy(id)
		end
	end
	pruneEnded(killedEnemies)

	for _, sp in snap.players do
		local a = players[sp.id]
		if a == nil then
			a = newActor(sp.id, true, "", sp.x, sp.y, serverTime)
			players[sp.id] = a
		end
		assert(a, "unreachable")
		pushSample(a, sp.x, sp.y, serverTime)
		a.dead = sp.dead
		a.frozen, a.chilled = sp.frozen, sp.chilled
		a.aimX = sp.aimX
		a.serial = serial
	end
	for id, a in players do
		if a.serial ~= serial then
			removePlayer(id)
		end
	end

	for _, sp in snap.projectiles do
		if endedProjectiles[sp.id] then
			endedProjectiles[sp.id] = serial
			continue
		end
		local v = projectiles[sp.id]
		if v == nil then
			local created = newProjectile(sp.kind, sp.x, sp.y, sp.dx, sp.dy, nil, nil)
			created.fromSnapshot = true
			projectiles[sp.id] = created
			v = created
		else
			local along, across = Interp.lateral(v.x0, v.y0, v.dx, v.dy, sp.x, sp.y)
			if across > TUNING.PROJECTILE_RECONCILE then
				-- Off the predicted line (chain jump, missed spawn): re-anchor.
				v.range = math.max(0, v.range - math.max(0, along))
				v.x0, v.y0, v.dx, v.dy, v.t0 = sp.x, sp.y, sp.dx, sp.dy, now
			end
		end
		assert(v, "unreachable")
		v.serial = serial
	end
	for id, v in projectiles do
		if v.fromSnapshot and v.serial ~= serial then
			removeProjectile(id)
		end
	end
	pruneEnded(endedProjectiles)

	for _, sa in snap.areas do
		if endedAreas[sa.id] then
			endedAreas[sa.id] = serial
			continue
		end
		local m = areas[sa.id]
		if m == nil then
			local created = newMarker(
				false,
				"Circle",
				sa.x,
				sa.y,
				1,
				0,
				sa.radius,
				0,
				if sa.active then 0 else 0.5,
				math.huge,
				AREA_COLORS[sa.kind] or DEFAULT_AREA_COLOR
			)
			created.fromSnapshot = true
			areas[sa.id] = created
			m = created
		end
		assert(m, "unreachable")
		m.serial = serial
	end
	for id, m in areas do
		if m.fromSnapshot and m.serial ~= serial then
			removeArea(id)
		end
	end
	pruneEnded(endedAreas)

	for _, st in snap.telegraphs do
		if endedTelegraphs[st.id] then
			endedTelegraphs[st.id] = serial
			continue
		end
		local m = telegraphs[st.id]
		if m == nil then
			local created = newMarker(
				true,
				st.shape,
				st.x,
				st.y,
				st.dirX,
				st.dirY,
				st.radius,
				st.length,
				st.remaining,
				0,
				Palette.telegraph
			)
			created.fromSnapshot = true
			telegraphs[st.id] = created
			m = created
		end
		assert(m, "unreachable")
		m.serial = serial
	end
	for id, m in telegraphs do
		if m.fromSnapshot and m.serial ~= serial then
			removeTelegraph(id)
		end
	end
	pruneEnded(endedTelegraphs)

	setPortal(snap.portalOpen, snap.portalX, snap.portalY)
end

----------------------------------------------------------------------
-- Events
----------------------------------------------------------------------

local function damageNumber(x: number, y: number, lift: number, ev: SimTypes.HitEvent, isLocalTarget: boolean)
	if ev.dot and Effects.quality() <= 1 then
		return
	end
	local wx, wy, wz = Plane.worldPoint(x, y, lift + TUNING.NUMBER_LIFT)
	local color, scale
	if isLocalTarget then
		color, scale = Palette.playerDamage, 0.9
	elseif ev.crit then
		color, scale = Palette.crit, 1.45
	elseif ev.dot then
		color, scale = Palette.damage[ev.damageType]:Lerp(Palette.white, 0.3), 0.7
	else
		color, scale = Palette.white, 1
	end
	Effects.number(wx, wy, wz, if ev.crit then `{ev.amount}!` else tostring(ev.amount), color, scale)
end

local function onHit(ev: SimTypes.HitEvent)
	local target: Actor? = if ev.targetKind == "Enemy" then enemies[ev.target] else players[ev.target]
	if target == nil then
		return
	end
	if not ev.dot then
		target.flashUntil = now + TUNING.FLASH_TIME
	end
	local tx, ty = target.rx, target.ry
	if target.isPlayer and target.isLocal and LocalPlayer.hasPosition then
		tx, ty = LocalPlayer.x + LocalPlayer.offsetX, LocalPlayer.y + LocalPlayer.offsetY
	end
	if not target.isPlayer and not ev.dot then
		local sx, sy = playerPosition(ev.source or localId, tx - 1, ty)
		local dx, dy = Interp.normalize(tx - sx, ty - sy, 1, 0)
		local push = if target.boss then TUNING.KNOCKBACK_BOSS else TUNING.KNOCKBACK
		target.knockX += dx * push
		target.knockY += dy * push
	end
	damageNumber(tx, ty, target.height, ev, target.isPlayer and target.isLocal)
	if ev.crit and not ev.dot and (ev.source == localId or ev.targetKind == "Player") then
		View.kick(TUNING.CRIT_SHAKE)
	end
end

local function onDeath(ev: SimTypes.DeathEvent)
	local a = enemies[ev.enemy]
	local x, y = ev.x, ev.y
	local color = Palette.enemy[ev.def] or Palette.enemyDefault
	local size = 2
	local z = -y * Plane.Z_PER_DEPTH
	if a then
		x, y, color, size = a.rx, a.ry, a.baseColor, a.width
		z = -y * Plane.Z_PER_DEPTH
		removeEnemy(ev.enemy)
	end
	killedEnemies[ev.enemy] = -1
	local wx, wy = Plane.math.toWorld(x, y)
	local count = if ev.boss then 14 elseif ev.elite then 9 else 5
	Effects.shatter(wx, wy, z, color, size, count)
	if ev.elite or ev.boss then
		Effects.groundPulse(x, y, size / 2, size * 2, Palette.void, 0.4, 0.3)
	end
	if ev.selfDestruct then
		Effects.groundPulse(x, y, 0.5, 8, Palette.damage.Fire, 0.35, 0.3)
	end
	if ev.boss then
		View.kick(TUNING.BOSS_DEATH_SHAKE)
	end
end

local function onCast(ev: SimTypes.CastEvent)
	local def = SkillDefs[ev.skill]
	local color = if def then Palette.damage[def.damageType] else Palette.white
	local x, y = playerPosition(ev.player, ev.x, ev.y)
	if def and def.delivery == "Nova" then
		Effects.groundPulse(x, y, 1, def.radius, color, 0.3, 0.3)
		return
	end
	if def and def.delivery == "Dash" then
		return
	end
	local wx, wy, wz = Plane.worldPoint(
		x + ev.aimX * TUNING.MUZZLE_OFFSET,
		y + ev.aimY * TUNING.MUZZLE_OFFSET,
		TUNING.PROJECTILE_LIFT
	)
	local s = if ev.slot == 0 then 1.2 else 1.8
	Effects.pulse(wx, wy, wz + Plane.Z.fx, color, 0.4, 0.4, s, s, 0.12, 0.1, 1, true)
end

-- Afterimages along a dash from (x, y) along (dirX, dirY) for `distance`.
local function dashGhosts(x: number, y: number, dirX: number, dirY: number, distance: number, color: Color3)
	for i = 0, 2 do
		local k = i / 3
		local wx, wy, wz = Plane.worldPoint(x + dirX * distance * k, y + dirY * distance * k, TUNING.PLAYER_HEIGHT / 2)
		Effects.ghost(wx, wy, wz - 0.01, TUNING.PLAYER_WIDTH, TUNING.PLAYER_HEIGHT, color, 0.25 + 0.05 * i, 0.55)
	end
end

function Entities.onLocalDash()
	dashGhosts(
		LocalPlayer.dashFromX,
		LocalPlayer.dashFromY,
		LocalPlayer.dashDirX,
		LocalPlayer.dashDirY,
		LocalPlayer.dashDistance,
		localColor
	)
end

local function onDropSpawned(ev: SimTypes.DropSpawnedEvent)
	removeDrop(ev.drop)
	local p = P()
	local rarity = Rarities[ev.rarity]
	local color = if rarity then Palette.rgb(rarity.color) else Palette.white
	local order = if rarity then rarity.order else 1
	local s = TUNING.DROP_SIZE
	local d: Drop = {
		body = Pool.acquire(
			p.block,
			color,
			Vector3.new(s, s, TUNING.THICKNESS),
			0,
			if order >= 2 then Enum.Material.Neon else nil
		),
		shadow = Pool.acquire(
			p.ellipse,
			Palette.shadow,
			Plane.ellipseSize(s * 0.5, TUNING.THICKNESS),
			TUNING.SHADOW_TRANSPARENCY
		),
		beam = if order >= 3
			then Pool.acquire(p.block, color, TUNING.DROP_BEAM, 0.65, Enum.Material.Neon)
			else nil,
		x = ev.x,
		y = ev.y,
		t0 = now,
		flying = false,
		flyT = 0,
		fromX = ev.x,
		fromY = ev.y,
	}
	drops[ev.drop] = d
	Effects.groundPulse(ev.x, ev.y, 0.3, 1.8, color, 0.3, 0.4)
end

function Entities.onEvent(ev: SimEvent, at: number)
	if pools == nil then
		return
	end
	now = at
	local kind = ev.kind
	if kind == "Hit" then
		onHit(ev :: SimTypes.HitEvent)
	elseif kind == "Death" then
		onDeath(ev :: SimTypes.DeathEvent)
	elseif kind == "StatusApplied" then
		local e = ev :: SimTypes.StatusAppliedEvent
		local a = if e.targetKind == "Enemy" then enemies[e.target] else players[e.target]
		if a then
			a.tintKind = e.status
			a.tintUntil = now + e.duration
		end
	elseif kind == "Cast" then
		onCast(ev :: SimTypes.CastEvent)
	elseif kind == "ProjectileSpawn" then
		local e = ev :: SimTypes.ProjectileSpawnEvent
		removeProjectile(e.id)
		endedProjectiles[e.id] = nil
		projectiles[e.id] = newProjectile(e.projectile, e.x, e.y, e.dx, e.dy, e.speed, e.range)
	elseif kind == "ProjectileEnd" then
		local e = ev :: SimTypes.ProjectileEndEvent
		local v = projectiles[e.id]
		if v then
			local wx, wy, wz = Plane.worldPoint(e.x, e.y, TUNING.PROJECTILE_LIFT)
			local c = v.body.Color
			Effects.pulse(wx, wy, wz + Plane.Z.fx, c, 0.5, 0.5, 1.8, 1.8, 0.15, 0.2, 1, true)
		end
		removeProjectile(e.id)
		endedProjectiles[e.id] = -1
	elseif kind == "Telegraph" then
		local e = ev :: SimTypes.TelegraphEvent
		removeTelegraph(e.id)
		endedTelegraphs[e.id] = nil
		telegraphs[e.id] = newMarker(
			true,
			e.shape,
			e.x,
			e.y,
			e.dirX,
			e.dirY,
			e.radius,
			e.length,
			e.duration,
			0,
			Palette.telegraph
		)
	elseif kind == "TelegraphEnd" then
		local e = ev :: SimTypes.TelegraphEndEvent
		removeTelegraph(e.id)
		endedTelegraphs[e.id] = -1
	elseif kind == "AreaSpawn" then
		local e = ev :: SimTypes.AreaSpawnEvent
		removeArea(e.id)
		endedAreas[e.id] = nil
		areas[e.id] = newMarker(
			false,
			"Circle",
			e.x,
			e.y,
			1,
			0,
			e.radius,
			0,
			e.delay,
			e.duration,
			AREA_COLORS[e.area] or DEFAULT_AREA_COLOR
		)
	elseif kind == "AreaEnd" then
		local e = ev :: SimTypes.AreaEndEvent
		local m = areas[e.id]
		if m and m.duration <= 0 then
			-- Single-hit area (e.g. Meteor): impact flash where it landed.
			Effects.groundPulse(m.x, m.y, m.radius * 0.5, m.radius * 1.1, m.color, 0.3, 0.2)
		end
		removeArea(e.id)
		endedAreas[e.id] = -1
	elseif kind == "Dash" then
		local e = ev :: SimTypes.DashEvent
		if e.player ~= localId then
			local a = players[e.player]
			if a then
				dashGhosts(a.rx, a.ry, e.dirX, e.dirY, e.distance, a.baseColor)
			end
		end
	elseif kind == "PotionUsed" then
		local e = ev :: SimTypes.PotionUsedEvent
		local def = Potions[e.potion]
		local color = if def then Palette.rgb(def.color) else Palette.heal
		local x, y = playerPosition(e.player, 0, 0)
		local wx, wy, wz = Plane.worldPoint(x, y, TUNING.PLAYER_HEIGHT * 0.6)
		Effects.pulse(wx, wy, wz + Plane.Z.fx, color, 1.5, 1.5, 5, 5, 0.45, 0.35, 1, true)
	elseif kind == "LevelUp" then
		local e = ev :: SimTypes.LevelUpEvent
		local x, y = playerPosition(e.player, 0, 0)
		Effects.groundPulse(x, y, 1, 7, Palette.levelUp, 0.6, 0.2)
		if e.player == localId then
			local wx, wy, wz = Plane.worldPoint(x, y, TUNING.PLAYER_HEIGHT + 1.5)
			Effects.number(wx, wy, wz, "LEVEL UP", Palette.levelUp, 1.5)
		end
	elseif kind == "PlayerDied" then
		local e = ev :: SimTypes.PlayerDiedEvent
		local a = players[e.player]
		if a then
			a.dead = true
		end
		local x, y = playerPosition(e.player, e.x, e.y)
		Effects.groundPulse(x, y, 1, 5, Palette.dead, 0.5, 0.3)
		if e.player == localId then
			View.kick(TUNING.LOCAL_DEATH_SHAKE)
		end
	elseif kind == "PlayerRevived" then
		local e = ev :: SimTypes.PlayerRevivedEvent
		local a = players[e.player]
		if a then
			a.dead = false
			-- Jump straight to the revive point instead of sliding there.
			a.x0, a.y0, a.x1, a.y1 = e.x, e.y, e.x, e.y
		end
		Effects.groundPulse(e.x, e.y, 0.5, 5, Palette.white, 0.5, 0.2)
		local wx, wy, wz = Plane.worldPoint(e.x, e.y, TUNING.PLAYER_HEIGHT / 2)
		Effects.pulse(wx, wy, wz + Plane.Z.fx, Palette.white, 1, 6, 3, 9, 0.4, 0.3, 1, true)
	elseif kind == "DropSpawned" then
		onDropSpawned(ev :: SimTypes.DropSpawnedEvent)
	elseif kind == "ItemPickedUp" then
		local e = ev :: SimTypes.ItemPickedUpEvent
		local d = drops[e.drop]
		if d and not d.flying then
			d.flying, d.flyT, d.fromX, d.fromY = true, 0, d.x, d.y
			if d.beam then
				Pool.release(P().block, d.beam)
				d.beam = nil
			end
		end
	elseif kind == "Salvaged" then
		local e = ev :: SimTypes.SalvagedEvent
		local d = drops[e.drop]
		if d then
			local wx, wy, wz = Plane.worldPoint(d.x, d.y, TUNING.DROP_LIFT)
			Effects.pulse(wx, wy, wz + Plane.Z.fx, Palette.dust, 0.5, 0.5, 2.2, 2.2, 0.3, 0.2, 1, true)
		end
		removeDrop(e.drop)
	elseif kind == "EliteActivated" then
		local e = ev :: SimTypes.EliteActivatedEvent
		local a = enemies[e.enemy]
		if a then
			Effects.groundPulse(a.rx, a.ry, a.width / 2, a.width * 2.5, Palette.void, 0.5, 0.25)
		end
	elseif kind == "BossPhase" then
		local e = ev :: SimTypes.BossPhaseEvent
		local a = enemies[e.enemy]
		if a then
			Effects.groundPulse(a.rx, a.ry, a.width / 2, 14, Palette.void, 0.6, 0.2)
		end
		View.kick(TUNING.BOSS_PHASE_SHAKE)
	elseif kind == "ArenaCleared" then
		local e = ev :: SimTypes.ArenaClearedEvent
		Effects.groundPulse(e.portalX, e.portalY, 1, 10, Palette.portal, 0.7, 0.2)
	end
end

----------------------------------------------------------------------
-- Frame
----------------------------------------------------------------------

function Entities.update(at: number, dt: number, renderTime: number)
	if pools == nil then
		return
	end
	now = at
	local decay = Interp.smoothing(TUNING.KNOCKBACK_RATE, dt)

	for _, a in enemies do
		local k = Interp.alpha(a.t0, a.t1, renderTime, TUNING.EXTRAPOLATE)
		a.knockX -= a.knockX * decay
		a.knockY -= a.knockY * decay
		drawActor(a, Interp.lerp(a.x0, a.x1, k) + a.knockX, Interp.lerp(a.y0, a.y1, k) + a.knockY)
	end

	for _, a in players do
		if a.isLocal and LocalPlayer.hasPosition then
			a.aimX = LocalPlayer.aimX
			a.dead = a.dead or LocalPlayer.dead
			drawActor(a, LocalPlayer.x + LocalPlayer.offsetX, LocalPlayer.y + LocalPlayer.offsetY)
		else
			local k = Interp.alpha(a.t0, a.t1, renderTime, TUNING.EXTRAPOLATE)
			drawActor(a, Interp.lerp(a.x0, a.x1, k), Interp.lerp(a.y0, a.y1, k))
		end
	end

	for id, v in projectiles do
		local x, y, done = Interp.projectile(v.x0, v.y0, v.dx, v.dy, v.speed, v.range, now - v.t0)
		v.rx, v.ry = x, y
		if done then
			v.body.Transparency = 1
			v.shadow.Transparency = 1
			if v.speed <= 0 or now - v.t0 > v.range / v.speed + TUNING.PROJECTILE_GRACE then
				removeProjectile(id)
			end
		else
			Pool.move(v.body, Plane.sprite(x, y, TUNING.PROJECTILE_LIFT, 0.05))
			Pool.move(v.shadow, Plane.ground(x, y, Plane.Z.shadows))
		end
	end

	for id, m in areas do
		if not m.fromSnapshot and now - m.t0 > m.delay + m.duration + TUNING.MARKER_GRACE then
			removeArea(id)
		else
			drawMarker(m)
		end
	end
	for id, m in telegraphs do
		if not m.fromSnapshot and now - m.t0 > m.delay + TUNING.MARKER_GRACE then
			removeTelegraph(id)
		else
			drawMarker(m)
		end
	end

	for id, d in drops do
		if d.flying then
			d.flyT += dt
			local k = math.clamp(d.flyT / TUNING.DROP_FLY_TIME, 0, 1)
			local tx, ty = playerPosition(localId, d.fromX, d.fromY)
			d.x = Interp.lerp(d.fromX, tx, k * k)
			d.y = Interp.lerp(d.fromY, ty, k * k)
			if k >= 1 then
				removeDrop(id)
				continue
			end
			local lift = TUNING.DROP_LIFT + math.sin(k * math.pi) * 2.5
			Pool.move(d.body, Plane.spriteRotated(d.x, d.y, lift, math.pi / 4 + k * 6, 0.05))
		else
			local bob = math.sin((now - d.t0) * TUNING.DROP_BOB_SPEED) * TUNING.DROP_BOB
			Pool.move(d.body, Plane.spriteRotated(d.x, d.y, TUNING.DROP_LIFT + bob, math.pi / 4))
			local beam = d.beam
			if beam then
				Pool.move(beam, Plane.sprite(d.x, d.y, TUNING.DROP_BEAM.Y / 2, -0.02))
			end
		end
		Pool.move(d.shadow, Plane.ground(d.x, d.y, Plane.Z.shadows))
	end

	local v = portal
	if v then
		local pulse = 0.1 * math.sin(now * 4)
		v.body.Transparency = 0.15 + pulse
		Pool.move(v.ring, Plane.ground(portalX, portalY, Plane.Z.shadows + 0.05))
		Pool.move(v.body, Plane.sprite(portalX, portalY, TUNING.PORTAL_SIZE.Y / 2))
		Pool.move(v.core, Plane.sprite(portalX, portalY, TUNING.PORTAL_SIZE.Y / 2, 0.02))
	end
end

-- Drops everything (arena change, run end).
function Entities.clear()
	if pools == nil then
		return
	end
	for id in enemies do
		removeEnemy(id)
	end
	for id in players do
		removePlayer(id)
	end
	for id in projectiles do
		removeProjectile(id)
	end
	for id in areas do
		removeArea(id)
	end
	for id in telegraphs do
		removeTelegraph(id)
	end
	for id in drops do
		removeDrop(id)
	end
	setPortal(false, 0, 0)
	table.clear(killedEnemies)
	table.clear(endedProjectiles)
	table.clear(endedAreas)
	table.clear(endedTelegraphs)
end

-- Arena change: players stay (they are re-sampled from the next snapshot)
-- but everything else of the old arena goes.
function Entities.clearArena()
	local keepPlayers = players
	players = {}
	Entities.clear()
	players = keepPlayers
	for _, a in players do
		a.knockX, a.knockY = 0, 0
		a.t0, a.t1 = -math.huge, -math.huge
	end
end

return Entities
