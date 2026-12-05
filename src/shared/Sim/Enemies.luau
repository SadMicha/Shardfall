--!strict
-- Enemies: spawning from the run plan, scaling, elites, pack activation
-- (capped at Config.MAX_ACTIVE_ENEMIES), steering AI per behaviour and
-- telegraphed attacks. Every attack with a windup emits a Telegraph and
-- resolves at the position locked when it started.

local Combat = require("./Combat")
local Config = require("../Config")
local Core = require("./Core")
local EliteMods = require("../Data/EliteMods")
local EnemyDefs = require("../Data/Enemies")
local Projectiles = require("./Projectiles")
local StateTypes = require("./StateTypes")
local Tuning = require("./Tuning")
local Types = require("../Types")

type State = StateTypes.State
type EnemyState = StateTypes.EnemyState
type PlayerState = StateTypes.PlayerState
type TelegraphState = StateTypes.TelegraphState

local Enemies = {}

----------------------------------------------------------------------
-- Spawning
----------------------------------------------------------------------

-- Creates a dormant enemy (health before party scaling, which is applied
-- on activation). `mods` = EliteModDef ids; any mod makes it an elite.
function Enemies.create(
	state: State,
	defId: string,
	x: number,
	y: number,
	mods: { string },
	pack: number
): EnemyState
	local def = EnemyDefs[defId]
	assert(def ~= nil, `Enemies: unknown enemy {defId}`)
	local levels = math.max(1, state.runDef.areaLevel) - 1
	local healthMult = (1 + Config.ENEMY_HEALTH_PER_LEVEL) ^ levels
	local damageMult = (1 + Config.ENEMY_DAMAGE_PER_LEVEL) ^ levels
	local moveMult, attackSpeed, reductionPct = 1, 1, 0
	local extraStatus: Types.StatusApply? = nil
	local volatile: Types.EliteModDef? = nil
	local elite = #mods > 0
	if elite then
		healthMult *= Tuning.ELITE_HEALTH_MULT
		damageMult *= Tuning.ELITE_DAMAGE_MULT
	end
	for _, modId in mods do
		local mod = EliteMods[modId]
		assert(mod ~= nil, `Enemies: unknown elite mod {modId}`)
		healthMult *= mod.healthMult
		damageMult *= mod.damageMult
		local params = mod.params
		moveMult *= params.moveSpeedMult or 1
		attackSpeed *= params.attackSpeedMult or 1
		reductionPct += params.damageReductionPct or 0
		if params.chillChance then
			extraStatus = {
				kind = "Chill",
				chance = params.chillChance,
				duration = params.chillDuration or 1,
				magnitude = params.chillMagnitude or 0.3,
			}
		end
		if modId == "Volatile" then
			volatile = mod
		end
	end
	local cooldowns: { number } = {}
	for i in def.attacks do
		cooldowns[i] = 0
	end
	local maxHealth = def.maxHealth * healthMult
	return {
		id = Core.nextId(state),
		def = def,
		pack = pack,
		x = x,
		y = y,
		radius = def.radius,
		maxHealth = maxHealth,
		health = maxHealth,
		damageMult = damageMult,
		moveSpeed = def.moveSpeed * moveMult,
		attackSpeed = math.max(0.1, attackSpeed),
		damageReduction = math.clamp(reductionPct / 100, 0, 0.9),
		elite = elite,
		mods = table.clone(mods),
		extraStatus = extraStatus,
		volatile = volatile,
		life = "Dormant",
		cooldowns = cooldowns,
		attackIndex = 1,
		gap = 0,
		phase = 1,
		telegraph = nil,
		chargeTimer = 0,
		chargeVx = 0,
		chargeVy = 0,
		statuses = Core.newStatuses(),
		vx = 0,
		vy = 0,
	}
end

-- A single-enemy dormant pack (tests and scripted spawns).
function Enemies.spawn(
	state: State,
	defId: string,
	x: number,
	y: number,
	mods: { string }?
): EnemyState
	local packIndex = #state.packs + 1
	local enemy = Enemies.create(state, defId, x, y, mods or {}, packIndex)
	local radius = if enemy.def.isBoss then Tuning.BOSS_AGGRO_RADIUS else Tuning.AGGRO_RADIUS
	table.insert(
		state.packs,
		{ x = x, y = y, radius = radius, members = { enemy }, aggroed = false }
	)
	table.insert(state.enemies, enemy)
	return enemy
end

-- Replaces the arena's enemies with the planned packs (all dormant).
function Enemies.loadArena(state: State, plan: StateTypes.ArenaPlan)
	state.enemies = {}
	state.packs = {}
	state.activeCount = 0
	for packIndex, packPlan in plan.packs do
		local members: { EnemyState } = {}
		local boss = false
		for _, m in packPlan.members do
			local enemy = Enemies.create(state, m.def, m.x, m.y, m.mods, packIndex)
			boss = boss or enemy.def.isBoss
			table.insert(members, enemy)
			table.insert(state.enemies, enemy)
		end
		table.insert(state.packs, {
			x = packPlan.x,
			y = packPlan.y,
			radius = if boss then Tuning.BOSS_AGGRO_RADIUS else Tuning.AGGRO_RADIUS,
			members = members,
			aggroed = false,
		})
	end
end

local function partyHealthMult(state: State): number
	return 1 + Config.PARTY_HEALTH_PER_EXTRA_PLAYER * math.max(0, #state.playerList - 1)
end

-- Dormant -> Active: applies party health scaling (keeping the health fraction).
function Enemies.activate(state: State, enemy: EnemyState)
	if enemy.life ~= "Dormant" then
		return
	end
	local mult = partyHealthMult(state)
	enemy.maxHealth *= mult
	enemy.health *= mult
	enemy.life = "Active"
	state.activeCount += 1
	for i, attack in enemy.def.attacks do
		enemy.cooldowns[i] = state.aiRng:nextRange(0, attack.cooldown * 0.5)
	end
	if enemy.elite then
		Core.emit(
			state,
			{ kind = "EliteActivated", enemy = enemy.id, mods = table.clone(enemy.mods) }
		)
	end
end

local function updateActivation(state: State)
	local active = 0
	for _, enemy in state.enemies do
		if enemy.life == "Active" then
			active += 1
		end
	end
	state.activeCount = active
	for _, pack in state.packs do
		if not pack.aggroed then
			local r2 = pack.radius * pack.radius
			for _, p in state.playerList do
				if not p.dead and Core.dist2(p.x, p.y, pack.x, pack.y) <= r2 then
					pack.aggroed = true
					break
				end
			end
		end
		if pack.aggroed then
			for _, enemy in pack.members do
				if state.activeCount >= Config.MAX_ACTIVE_ENEMIES then
					return
				end
				if enemy.life == "Dormant" then
					Enemies.activate(state, enemy)
				end
			end
		end
	end
end

----------------------------------------------------------------------
-- Attacks
----------------------------------------------------------------------

local function reachOf(enemy: EnemyState, attack: Types.EnemyAttack): number
	return attack.range + enemy.radius + Config.PLAYER_RADIUS
end

local function resolveTelegraph(state: State, tele: TelegraphState)
	tele.done = true
	local owner = tele.owner
	if owner and owner.telegraph == tele then
		owner.telegraph = nil
	end
	Core.emit(state, { kind = "TelegraphEnd", id = tele.id, cancelled = false })
	local shape = tele.shape
	if shape == "Projectile" then
		local count = math.max(1, tele.projectileCount)
		local spread = math.rad(tele.spreadDegrees)
		for i = 1, count do
			local angle = if count > 1 then -spread / 2 + spread * (i - 1) / (count - 1) else 0
			local dx, dy = Core.rotate(tele.dirX, tele.dirY, angle)
			local proj = Projectiles.spawn(
				state,
				"Enemy",
				tele.attack,
				tele.source,
				tele.x,
				tele.y,
				dx,
				dy,
				tele.projectileSpeed,
				tele.radius,
				tele.length
			)
			proj.enemyHit = tele.hit
		end
	else
		local ex, ey = tele.x + tele.dirX * tele.length, tele.y + tele.dirY * tele.length
		for _, p in state.playerList do
			if not p.dead then
				local reach = tele.radius + Config.PLAYER_RADIUS
				local d = if shape == "Line"
					then Core.segmentDistance(tele.x, tele.y, ex, ey, p.x, p.y)
					else Core.dist(tele.x, tele.y, p.x, p.y)
				if d < reach then
					Combat.hitPlayer(state, p, tele.hit)
				end
			end
		end
		if
			owner
			and owner.life == "Active"
			and shape == "Line"
			and owner.def.behavior == "Charger"
		then
			owner.chargeTimer = Tuning.CHARGE_DURATION
			owner.chargeVx = tele.dirX * tele.length / Tuning.CHARGE_DURATION
			owner.chargeVy = tele.dirY * tele.length / Tuning.CHARGE_DURATION
		end
	end
	if owner and owner.def.behavior == "Exploder" then
		Combat.killEnemy(state, owner, false, true)
	end
end

local function addTelegraph(state: State, tele: TelegraphState)
	if tele.timer <= 0 then
		resolveTelegraph(state, tele)
		return
	end
	table.insert(state.telegraphs, tele)
	if tele.owner then
		tele.owner.telegraph = tele
	end
	Core.emit(state, {
		kind = "Telegraph",
		id = tele.id,
		source = tele.source,
		attack = tele.attack,
		shape = tele.shape,
		x = tele.x,
		y = tele.y,
		dirX = tele.dirX,
		dirY = tele.dirY,
		radius = tele.radius,
		length = tele.length,
		duration = tele.timer,
	})
end

local function startAttack(state: State, enemy: EnemyState, index: number, target: PlayerState)
	local attack = enemy.def.attacks[index]
	enemy.cooldowns[index] = attack.cooldown / enemy.attackSpeed
	local dirX, dirY = Core.normalize(target.x - enemy.x, target.y - enemy.y, 1, 0)
	local x, y, length = enemy.x, enemy.y, 0
	if attack.shape == "Circle" then
		if attack.radius < attack.range then
			local maxD = attack.range + enemy.radius
			local d = math.min(Core.dist(enemy.x, enemy.y, target.x, target.y), maxD)
			x, y = enemy.x + dirX * d, enemy.y + dirY * d
		end
	elseif attack.shape == "Line" then
		length = attack.length or attack.range
	else
		length = attack.range * Tuning.ENEMY_PROJECTILE_RANGE_MULT
	end
	addTelegraph(state, {
		id = Core.nextId(state),
		source = enemy.id,
		owner = enemy,
		attack = attack.id,
		shape = attack.shape,
		x = x,
		y = y,
		dirX = dirX,
		dirY = dirY,
		radius = attack.radius,
		length = length,
		timer = attack.windup,
		duration = attack.windup,
		hit = {
			source = enemy.id,
			min = attack.damage.min * enemy.damageMult,
			max = attack.damage.max * enemy.damageMult,
			damageType = attack.damageType,
			status = attack.status,
			extraStatus = enemy.extraStatus,
			eliteOrBoss = enemy.elite or enemy.def.isBoss,
		},
		projectileSpeed = attack.projectileSpeed or 30,
		projectileCount = attack.projectileCount or 1,
		spreadDegrees = attack.spreadDegrees or 0,
		done = false,
	})
end

-- Volatile elites leave a telegraphed blast where they died.
function Enemies.onDeath(state: State, enemy: EnemyState)
	local mod = enemy.volatile
	if mod == nil then
		return
	end
	local params = mod.params
	local damage = (params.damagePctOfMaxHealth or 0) * enemy.maxHealth
	addTelegraph(state, {
		id = Core.nextId(state),
		source = 0,
		owner = nil,
		attack = "Volatile",
		shape = "Circle",
		x = enemy.x,
		y = enemy.y,
		dirX = 1,
		dirY = 0,
		radius = params.radius or 6,
		length = 0,
		timer = params.delay or 1,
		duration = params.delay or 1,
		hit = { source = 0, min = damage, max = damage, damageType = "Fire", eliteOrBoss = true },
		projectileSpeed = 0,
		projectileCount = 0,
		spreadDegrees = 0,
		done = false,
	})
end

----------------------------------------------------------------------
-- AI
----------------------------------------------------------------------

local function nearestPlayer(state: State, x: number, y: number): (PlayerState?, number)
	local best: PlayerState? = nil
	local bestD2 = math.huge
	for _, p in state.playerList do
		if not p.dead then
			local d2 = Core.dist2(x, y, p.x, p.y)
			if d2 < bestD2 then
				best, bestD2 = p, d2
			end
		end
	end
	return best, math.sqrt(bestD2)
end

-- Boss: the phase follows the health fraction (emits BossPhase on change).
local function updateBossPhase(state: State, enemy: EnemyState)
	local pattern = enemy.def.bossPattern
	if pattern == nil or #pattern == 0 then
		return
	end
	local frac = enemy.health / enemy.maxHealth
	local phase = #pattern
	for i, entry in pattern do
		if frac > entry.healthAbove then
			phase = i
			break
		end
	end
	if phase ~= enemy.phase then
		enemy.phase = phase
		enemy.attackIndex = 1
		Core.emit(state, { kind = "BossPhase", enemy = enemy.id, phase = phase })
	end
end

-- Boss: index (into def.attacks) of the next attack of the phase's cycle.
local function bossAttackIndex(enemy: EnemyState): number?
	local pattern = enemy.def.bossPattern
	if pattern == nil or #pattern == 0 then
		return 1
	end
	local ids = pattern[enemy.phase].attacks
	local id = ids[((enemy.attackIndex - 1) % #ids) + 1]
	for i, attack in enemy.def.attacks do
		if attack.id == id then
			return i
		end
	end
	return nil
end

-- Sets enemy.vx / vy (desired velocity) and may start an attack.
local function think(state: State, enemy: EnemyState, dt: number)
	enemy.vx, enemy.vy = 0, 0
	local s = enemy.statuses
	if s.freeze > 0 then
		return
	end
	local slow = Core.slowFactor(s)
	for i, cd in enemy.cooldowns do
		enemy.cooldowns[i] = math.max(0, cd - dt * slow)
	end
	enemy.gap = math.max(0, enemy.gap - dt)
	local isBoss = enemy.def.behavior == "Boss"
	if isBoss then
		updateBossPhase(state, enemy)
	end
	if enemy.telegraph ~= nil or enemy.chargeTimer > 0 then
		return
	end
	local target, dist = nearestPlayer(state, enemy.x, enemy.y)
	if target == nil then
		return
	end
	local index = if isBoss then bossAttackIndex(enemy) else 1
	local attack = if index then enemy.def.attacks[index] else nil
	if attack == nil or index == nil then
		return
	end
	local reach = reachOf(enemy, attack)
	if dist <= reach and enemy.cooldowns[index] <= 0 and (not isBoss or enemy.gap <= 0) then
		startAttack(state, enemy, index, target)
		if isBoss then
			enemy.gap = Tuning.BOSS_ATTACK_GAP
			enemy.attackIndex += 1
		end
		return
	end
	local behavior = enemy.def.behavior
	local dirX, dirY = Core.normalize(target.x - enemy.x, target.y - enemy.y, 1, 0)
	local speed = enemy.moveSpeed * slow
	if behavior == "Ranged" or behavior == "Caster" then
		local minD = attack.range * Tuning.KEEP_DISTANCE_MIN
		local maxD = attack.range * Tuning.KEEP_DISTANCE_MAX
		if dist < minD then
			enemy.vx, enemy.vy = -dirX * speed, -dirY * speed
		elseif dist > maxD then
			enemy.vx, enemy.vy = dirX * speed, dirY * speed
		end
	elseif dist > reach * 0.8 then
		enemy.vx, enemy.vy = dirX * speed, dirY * speed
	end
end

local function separate(state: State)
	local list = state.enemies
	local n = #list
	local pad = Tuning.SEPARATION_PADDING
	for i = 1, n do
		local a = list[i]
		if a.life == "Active" then
			for j = i + 1, n do
				local b = list[j]
				if b.life == "Active" then
					local minD = a.radius + b.radius + pad
					local dx, dy = b.x - a.x, b.y - a.y
					local d2 = dx * dx + dy * dy
					if d2 < minD * minD then
						local d = math.sqrt(d2)
						local nx, ny = 1, 0
						if d > 1e-4 then
							nx, ny = dx / d, dy / d
						end
						local push = (minD - d) / minD * Tuning.SEPARATION_WEIGHT
						a.vx -= nx * push * a.moveSpeed
						a.vy -= ny * push * a.moveSpeed
						b.vx += nx * push * b.moveSpeed
						b.vy += ny * push * b.moveSpeed
					end
				end
			end
		end
	end
end

function Enemies.update(state: State, dt: number)
	updateActivation(state)
	for _, enemy in state.enemies do
		if enemy.life == "Active" then
			think(state, enemy, dt)
		end
	end
	separate(state)
	local width, depth = state.arena.width, state.arena.depth
	for _, enemy in state.enemies do
		if enemy.life == "Active" and enemy.statuses.freeze <= 0 then
			local vx, vy = enemy.vx, enemy.vy
			if enemy.chargeTimer > 0 then
				vx, vy = enemy.chargeVx, enemy.chargeVy
				enemy.chargeTimer = math.max(0, enemy.chargeTimer - dt)
			elseif enemy.telegraph ~= nil then
				vx, vy = 0, 0
			end
			local r = enemy.radius
			enemy.x = math.clamp(enemy.x + vx * dt, r, math.max(r, width - r))
			enemy.y = math.clamp(enemy.y + vy * dt, 0, depth)
		end
	end
	for _, tele in state.telegraphs do
		if not tele.done then
			tele.timer -= dt
			if tele.timer <= 1e-6 then
				resolveTelegraph(state, tele)
			end
		end
	end
end

return table.freeze(Enemies)
