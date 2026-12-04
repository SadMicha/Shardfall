--!strict
-- Projectiles (both teams) and player ground areas, including the
-- on-hit behaviour of the Split, Linger and Siphon runes and chaining.
-- Forks, chain jumps and Linger areas never spawn further forks / lingers,
-- so rune combinations cannot recurse.

local Combat = require("./Combat")
local Config = require("../Config")
local Core = require("./Core")
local Runes = require("../Data/Runes")
local SimTypes = require("./SimTypes")
local StateTypes = require("./StateTypes")
local Tuning = require("./Tuning")

type State = StateTypes.State
type HitSpec = StateTypes.HitSpec
type ProjectileState = StateTypes.ProjectileState
type AreaState = StateTypes.AreaState
type EnemyState = StateTypes.EnemyState

local SPLIT = Runes.Split.params
local LINGER = Runes.Linger.params

local Projectiles = {}

function Projectiles.spawn(
	state: State,
	team: SimTypes.Team,
	kind: string,
	owner: number,
	x: number,
	y: number,
	dx: number,
	dy: number,
	speed: number,
	radius: number,
	range: number
): ProjectileState
	local proj: ProjectileState = {
		id = Core.nextId(state),
		team = team,
		kind = kind,
		owner = owner,
		x = x,
		y = y,
		dx = dx,
		dy = dy,
		speed = speed,
		radius = radius,
		travelled = 0,
		range = range,
		pierce = 0,
		chain = 0,
		canSplit = false,
		primary = false,
		lingered = false,
		hits = {},
		spec = nil,
		enemyHit = nil,
		done = false,
	}
	table.insert(state.projectiles, proj)
	Core.emit(state, {
		kind = "ProjectileSpawn",
		id = proj.id,
		projectile = kind,
		team = team,
		x = x,
		y = y,
		dx = dx,
		dy = dy,
		speed = speed,
		range = range,
	})
	return proj
end

local function finish(state: State, proj: ProjectileState)
	proj.done = true
	Core.emit(state, { kind = "ProjectileEnd", id = proj.id, x = proj.x, y = proj.y })
end

----------------------------------------------------------------------
-- Areas
----------------------------------------------------------------------

function Projectiles.spawnArea(
	state: State,
	kind: string,
	spec: HitSpec,
	x: number,
	y: number,
	radius: number,
	delay: number,
	duration: number,
	tickInterval: number
): AreaState
	x, y = Core.clampToArena(state, x, y)
	local area: AreaState = {
		id = Core.nextId(state),
		kind = kind,
		owner = spec.owner,
		castId = spec.castId,
		x = x,
		y = y,
		radius = radius,
		delay = math.max(0, delay),
		remaining = math.max(0, duration),
		tickInterval = if tickInterval > 0 then tickInterval else math.huge,
		tickTimer = 0,
		spec = spec,
		done = false,
	}
	table.insert(state.areas, area)
	Core.emit(state, {
		kind = "AreaSpawn",
		id = area.id,
		area = kind,
		owner = spec.owner,
		x = x,
		y = y,
		radius = radius,
		delay = area.delay,
		duration = area.remaining,
	})
	return area
end

-- Linger rune: a damaging area where the skill hit. Skipped when an area of
-- the same cast already covers most of the spot.
function Projectiles.spawnLinger(state: State, spec: HitSpec, x: number, y: number)
	local merge = LINGER.radius * Tuning.LINGER_MERGE_FRACTION
	for _, area in state.areas do
		if
			not area.done
			and area.kind == "Linger"
			and area.castId == spec.castId
			and Core.dist2(area.x, area.y, x, y) < merge * merge
		then
			return
		end
	end
	local child = table.clone(spec)
	child.scale = spec.scale * LINGER.damageMult
	child.split, child.echo, child.linger = false, false, false
	Projectiles.spawnArea(
		state,
		"Linger",
		child,
		x,
		y,
		LINGER.radius,
		0,
		LINGER.duration,
		LINGER.tickInterval
	)
end

local function hitArea(state: State, area: AreaState)
	for _, enemy in state.enemies do
		if enemy.life ~= "Dead" then
			local reach = area.radius + enemy.radius
			if Core.dist2(area.x, area.y, enemy.x, enemy.y) <= reach * reach then
				Combat.hitEnemy(state, enemy, area.spec)
			end
		end
	end
end

local function endArea(state: State, area: AreaState)
	area.done = true
	Core.emit(state, { kind = "AreaEnd", id = area.id })
end

function Projectiles.updateAreas(state: State, dt: number)
	for _, area in state.areas do
		if not area.done then
			local waiting = false
			if area.delay > 0 then
				area.delay -= dt
				waiting = area.delay > 0
			end
			if not waiting then
				if area.tickTimer <= 1e-6 then
					hitArea(state, area)
					area.tickTimer += area.tickInterval
					if area.remaining <= 1e-6 then
						endArea(state, area)
					end
				end
				if not area.done then
					area.remaining -= dt
					area.tickTimer -= dt
					if area.remaining <= 1e-6 then
						endArea(state, area)
					end
				end
			end
		end
	end
end

----------------------------------------------------------------------
-- Player projectile hits
----------------------------------------------------------------------

local function nearestUnhit(
	state: State,
	proj: ProjectileState,
	x: number,
	y: number,
	range: number
): EnemyState?
	local best: EnemyState? = nil
	local bestD2 = range * range
	for _, enemy in state.enemies do
		if enemy.life ~= "Dead" and not proj.hits[enemy.id] then
			local d2 = Core.dist2(x, y, enemy.x, enemy.y)
			if d2 <= bestD2 then
				best, bestD2 = enemy, d2
			end
		end
	end
	return best
end

local function spawnChild(
	state: State,
	parent: ProjectileState,
	spec: HitSpec,
	x: number,
	y: number,
	dx: number,
	dy: number,
	range: number
): ProjectileState
	local child = Projectiles.spawn(
		state,
		"Player",
		parent.kind,
		parent.owner,
		x,
		y,
		dx,
		dy,
		parent.speed,
		parent.radius,
		range
	)
	child.spec = spec
	child.hits = table.clone(parent.hits)
	return child
end

local function onPlayerHit(
	state: State,
	proj: ProjectileState,
	spec: HitSpec,
	enemy: EnemyState,
	hx: number,
	hy: number
)
	proj.hits[enemy.id] = true
	Combat.hitEnemy(state, enemy, spec)
	if proj.primary and spec.linger and not proj.lingered then
		proj.lingered = true
		Projectiles.spawnLinger(state, spec, hx, hy)
	end
	if proj.canSplit then
		proj.canSplit = false
		local forkSpec = table.clone(spec)
		forkSpec.scale = spec.scale * SPLIT.damageMult
		forkSpec.split, forkSpec.echo, forkSpec.linger = false, false, false
		local count = math.max(1, math.floor(SPLIT.count))
		local spread = math.rad(Tuning.SPLIT_SPREAD_DEGREES)
		for i = 1, count do
			local angle = if count > 1 then -spread / 2 + spread * (i - 1) / (count - 1) else 0
			local dx, dy = Core.rotate(proj.dx, proj.dy, angle)
			spawnChild(state, proj, forkSpec, hx, hy, dx, dy, Tuning.SPLIT_RANGE)
		end
	end
	if proj.chain > 0 then
		local target = nearestUnhit(state, proj, hx, hy, Tuning.CHAIN_RANGE)
		if target then
			local chainSpec = table.clone(spec)
			chainSpec.scale = spec.scale * math.max(0, 1 - Config.CHAIN_DAMAGE_FALLOFF)
			chainSpec.split, chainSpec.echo, chainSpec.linger = false, false, false
			local dx, dy = Core.normalize(target.x - hx, target.y - hy, proj.dx, proj.dy)
			local child =
				spawnChild(state, proj, chainSpec, hx, hy, dx, dy, Tuning.CHAIN_RANGE * 1.25)
			child.chain = proj.chain - 1
		end
		proj.x, proj.y = hx, hy
		finish(state, proj)
	elseif proj.pierce > 0 then
		proj.pierce -= 1
	else
		proj.x, proj.y = hx, hy
		finish(state, proj)
	end
end

----------------------------------------------------------------------
-- Movement
----------------------------------------------------------------------

local function updatePlayerProjectile(
	state: State,
	proj: ProjectileState,
	spec: HitSpec,
	ax: number,
	ay: number,
	bx: number,
	by: number
)
	while not proj.done do
		local best: EnemyState? = nil
		local bestT = math.huge
		for _, enemy in state.enemies do
			if enemy.life ~= "Dead" and not proj.hits[enemy.id] then
				local d, t = Core.segmentDistance(ax, ay, bx, by, enemy.x, enemy.y)
				if d <= proj.radius + enemy.radius and t < bestT then
					best, bestT = enemy, t
				end
			end
		end
		if best == nil then
			return
		end
		onPlayerHit(state, proj, spec, best, ax + (bx - ax) * bestT, ay + (by - ay) * bestT)
	end
end

local function updateEnemyProjectile(
	state: State,
	proj: ProjectileState,
	hit: StateTypes.EnemyHit,
	ax: number,
	ay: number,
	bx: number,
	by: number
)
	local best: StateTypes.PlayerState? = nil
	local bestT = math.huge
	for _, p in state.playerList do
		if not p.dead and p.invulnerable <= 0 then
			local d, t = Core.segmentDistance(ax, ay, bx, by, p.x, p.y)
			if d <= proj.radius + Config.PLAYER_RADIUS and t < bestT then
				best, bestT = p, t
			end
		end
	end
	if best then
		Combat.hitPlayer(state, best, hit)
		proj.x, proj.y = ax + (bx - ax) * bestT, ay + (by - ay) * bestT
		finish(state, proj)
	end
end

function Projectiles.update(state: State, dt: number)
	local width, depth = state.arena.width, state.arena.depth
	-- Children spawned during the loop are appended and first move next step.
	local count = #state.projectiles
	for i = 1, count do
		local proj = state.projectiles[i]
		if not proj.done then
			local step = math.min(proj.speed * dt, proj.range - proj.travelled)
			local ax, ay = proj.x, proj.y
			local bx, by = ax + proj.dx * step, ay + proj.dy * step
			local spec = proj.spec
			local enemyHit = proj.enemyHit
			if spec then
				updatePlayerProjectile(state, proj, spec, ax, ay, bx, by)
			elseif enemyHit then
				updateEnemyProjectile(state, proj, enemyHit, ax, ay, bx, by)
			end
			if not proj.done then
				proj.x, proj.y = bx, by
				proj.travelled += step
				if
					proj.travelled >= proj.range - 1e-6
					or bx < 0
					or bx > width
					or by < 0
					or by > depth
				then
					finish(state, proj)
				end
			end
		end
	end
end

return table.freeze(Projectiles)
