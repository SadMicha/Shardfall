--!strict
-- Damage formulas, mitigation, statuses, and the death of enemies and players.
-- All rolls use state.combatRng.

local Config = require("../Config")
local Core = require("./Core")
local Runes = require("../Data/Runes")
local SimTypes = require("./SimTypes")
local StateTypes = require("./StateTypes")
local Tuning = require("./Tuning")
local Types = require("../Types")

type State = StateTypes.State
type HitSpec = StateTypes.HitSpec
type EnemyState = StateTypes.EnemyState
type PlayerState = StateTypes.PlayerState
type StatusSet = StateTypes.StatusSet

local ELEMENT_DAMAGE_STAT: { [Types.DamageType]: Types.StatId } = {
	Fire = "FireDamagePct",
	Cold = "ColdDamagePct",
	Lightning = "LightningDamagePct",
}

local RESIST_STAT: { [Types.DamageType]: Types.StatId } = {
	Fire = "FireResPct",
	Cold = "ColdResPct",
	Lightning = "LightningResPct",
	Poison = "PoisonResPct",
}

local SIPHON = Runes.Siphon.params

local Combat = {}

----------------------------------------------------------------------
-- Formulas
----------------------------------------------------------------------

-- Everything a hit of `def` at skill `level` needs, from the caster's stats.
-- damage = (roll(min..max) * (1 + damagePerLevel * (level - 1)) + SpellDamageFlat)
--          * (1 + (DamagePct + element pct) / 100) * scale, then crit.
function Combat.skillSpec(
	stats: Types.StatBlock,
	owner: number,
	def: Types.SkillDef,
	level: number,
	castId: number
): HitSpec
	local dmg = def.damage
	local levelMult = 1 + def.damagePerLevel * (math.max(1, level) - 1)
	local elementStat = ELEMENT_DAMAGE_STAT[def.damageType]
	local elementPct = if elementStat then stats[elementStat] or 0 else 0
	return {
		owner = owner,
		skill = def.id,
		castId = castId,
		damageType = def.damageType,
		min = if dmg then dmg.min * levelMult else 0,
		max = if dmg then dmg.max * levelMult else 0,
		flat = if dmg then stats.SpellDamageFlat or 0 else 0,
		mult = 1 + ((stats.DamagePct or 0) + elementPct) / 100,
		critChance = math.clamp((stats.CritChancePct or 0) / 100, 0, 1),
		critMult = Config.BASE_CRIT_MULTIPLIER + (stats.CritDamagePct or 0) / 100,
		scale = 1,
		status = def.status,
		split = false,
		echo = false,
		linger = false,
		siphon = false,
	}
end

-- Raw (unmitigated) damage of one hit and whether it crit.
function Combat.rollSkillHit(state: State, spec: HitSpec): (number, boolean)
	local base = state.combatRng:nextRange(spec.min, spec.max)
	local amount = (base + spec.flat) * spec.mult * spec.scale
	local crit = state.combatRng:chance(spec.critChance)
	if crit then
		amount *= spec.critMult
	end
	return amount, crit
end

-- Damage an enemy takes from `amount` of `damageType`.
function Combat.enemyMitigation(
	enemy: EnemyState,
	damageType: Types.DamageType,
	amount: number
): number
	local resist = enemy.def.resist
	local res = if resist then resist[damageType] or 0 else 0
	local out = amount
		* (1 - math.min(res, Config.RESISTANCE_CAP) / 100)
		* (1 - enemy.damageReduction)
	if enemy.statuses.shock > 0 then
		out *= 1 + enemy.statuses.shockMag
	end
	return out
end

-- Damage a player takes: armour vs Physical, capped resistances vs elements.
function Combat.playerMitigation(
	state: State,
	p: PlayerState,
	damageType: Types.DamageType,
	amount: number
): number
	local out = amount
	if damageType == "Physical" then
		local armor = math.max(0, p.stats.Armor or 0)
		local areaLevel = math.max(1, state.runDef.areaLevel)
		out *= 1 - armor / (armor + Config.ARMOR_CONSTANT * areaLevel)
	else
		local stat = RESIST_STAT[damageType]
		if stat then
			out *= 1 - math.min(p.stats[stat] or 0, Config.RESISTANCE_CAP) / 100
		end
	end
	if p.statuses.shock > 0 then
		out *= 1 + p.statuses.shockMag
	end
	return out
end

----------------------------------------------------------------------
-- Statuses
----------------------------------------------------------------------

-- Rolls `apply.chance` and applies the status. `hitAmount` sizes burn/poison.
-- Bosses cannot be frozen; they are chilled instead. Returns true if applied.
function Combat.applyStatus(
	state: State,
	targetKind: SimTypes.TargetKind,
	target: number,
	s: StatusSet,
	apply: Types.StatusApply,
	hitAmount: number,
	source: number,
	isBoss: boolean
): boolean
	if not state.combatRng:chance(apply.chance) then
		return false
	end
	local kind: Types.StatusKind = apply.kind
	local duration = apply.duration
	if kind == "Freeze" and isBoss then
		kind = "Chill"
		s.chillMag = if s.chill > 0
			then math.max(s.chillMag, Tuning.BOSS_FREEZE_CHILL)
			else Tuning.BOSS_FREEZE_CHILL
		s.chill = math.max(s.chill, duration)
	elseif kind == "Chill" then
		s.chillMag = if s.chill > 0 then math.max(s.chillMag, apply.magnitude) else apply.magnitude
		s.chill = math.max(s.chill, duration)
	elseif kind == "Freeze" then
		s.freeze = math.max(s.freeze, duration)
	elseif kind == "Burn" then
		local dps = apply.magnitude * hitAmount
		s.burnDps = if s.burn > 0 then math.max(s.burnDps, dps) else dps
		s.burn = math.max(s.burn, duration)
		s.burnSource = source
	elseif kind == "Poison" then
		local dps = apply.magnitude * hitAmount
		s.poisonDps = if s.poison > 0 then math.max(s.poisonDps, dps) else dps
		s.poison = math.max(s.poison, duration)
		s.poisonSource = source
	elseif kind == "Shock" then
		s.shockMag = if s.shock > 0 then math.max(s.shockMag, apply.magnitude) else apply.magnitude
		s.shock = math.max(s.shock, duration)
	end
	Core.emit(state, {
		kind = "StatusApplied",
		targetKind = targetKind,
		target = target,
		status = kind,
		duration = duration,
	})
	return true
end

----------------------------------------------------------------------
-- Enemies
----------------------------------------------------------------------

function Combat.cancelTelegraph(state: State, enemy: EnemyState)
	local tele = enemy.telegraph
	if tele then
		tele.done = true
		enemy.telegraph = nil
		Core.emit(state, { kind = "TelegraphEnd", id = tele.id, cancelled = true })
	end
end

-- Marks the enemy dead, emits Death and queues the kill for rewards.
function Combat.killEnemy(state: State, enemy: EnemyState, rewards: boolean, selfDestruct: boolean)
	if enemy.life == "Dead" then
		return
	end
	Combat.cancelTelegraph(state, enemy)
	enemy.life = "Dead"
	enemy.health = 0
	enemy.chargeTimer = 0
	Core.emit(state, {
		kind = "Death",
		enemy = enemy.id,
		def = enemy.def.id,
		x = enemy.x,
		y = enemy.y,
		elite = enemy.elite,
		boss = enemy.def.isBoss,
		selfDestruct = selfDestruct,
	})
	table.insert(state.kills, { enemy = enemy, rewards = rewards })
end

-- Applies already-rolled raw damage to an enemy. Wakes its pack.
function Combat.damageEnemy(
	state: State,
	enemy: EnemyState,
	raw: number,
	damageType: Types.DamageType,
	crit: boolean,
	dot: boolean,
	source: number
): (number, boolean)
	if enemy.life == "Dead" then
		return 0, false
	end
	local pack = state.packs[enemy.pack]
	if pack then
		pack.aggroed = true
	end
	local amount = Core.roundDamage(Combat.enemyMitigation(enemy, damageType, raw))
	enemy.health -= amount
	local killed = enemy.health <= 0
	Core.emit(state, {
		kind = "Hit",
		targetKind = "Enemy",
		target = enemy.id,
		amount = amount,
		crit = crit,
		damageType = damageType,
		killed = killed,
		dot = dot,
		source = if source ~= 0 then source else nil,
	})
	if killed then
		Combat.killEnemy(state, enemy, true, false)
	end
	return amount, killed
end

-- One hit of a player skill on an enemy: roll, mitigate, siphon, status.
function Combat.hitEnemy(state: State, enemy: EnemyState, spec: HitSpec): (number, boolean)
	if enemy.life == "Dead" or spec.max <= 0 then
		return 0, false
	end
	local raw, crit = Combat.rollSkillHit(state, spec)
	local amount, killed =
		Combat.damageEnemy(state, enemy, raw, spec.damageType, crit, false, spec.owner)
	if spec.siphon then
		local owner = state.players[spec.owner]
		if owner and not owner.dead then
			owner.health =
				math.min(owner.maxHealth, owner.health + amount * SIPHON.healthPctOfDamage)
			owner.mana = math.min(owner.maxMana, owner.mana + SIPHON.manaOnHit)
		end
	end
	local status = spec.status
	if not killed and status then
		local applied = Combat.applyStatus(
			state,
			"Enemy",
			enemy.id,
			enemy.statuses,
			status,
			amount,
			spec.owner,
			enemy.def.isBoss
		)
		if applied and enemy.statuses.freeze > 0 then
			Combat.cancelTelegraph(state, enemy)
			enemy.chargeTimer = 0
		end
	end
	return amount, killed
end

----------------------------------------------------------------------
-- Players
----------------------------------------------------------------------

function Combat.killPlayer(state: State, p: PlayerState)
	if p.dead then
		return
	end
	p.dead = true
	p.health = 0
	p.deaths += 1
	p.dashAllowance, p.dashTimer, p.invulnerable = 0, 0, 0
	Core.clearStatuses(p.statuses)
	for _, potion in p.potions do
		potion.active = 0
	end
	if state.revivesLeft ~= 0 then
		if state.revivesLeft > 0 then
			state.revivesLeft -= 1
		end
		p.reviveTimer = Tuning.REVIVE_DELAY
	else
		p.reviveTimer = -1
	end
	Core.emit(state, {
		kind = "PlayerDied",
		player = p.id,
		x = p.x,
		y = p.y,
		reviveIn = p.reviveTimer,
	})
end

-- Direct damage to a player (already rolled, before mitigation).
function Combat.damagePlayer(
	state: State,
	p: PlayerState,
	raw: number,
	damageType: Types.DamageType,
	dot: boolean
): number
	if p.dead or (p.invulnerable > 0 and not dot) then
		return 0
	end
	local amount = Core.roundDamage(Combat.playerMitigation(state, p, damageType, raw))
	p.health -= amount
	if damageType ~= "Physical" then
		p.elementalHit = true
	end
	local killed = p.health <= 0
	Core.emit(state, {
		kind = "Hit",
		targetKind = "Player",
		target = p.id,
		amount = amount,
		crit = false,
		damageType = damageType,
		killed = killed,
		dot = dot,
		source = nil,
	})
	if killed then
		Combat.killPlayer(state, p)
	end
	return amount
end

-- An enemy attack lands on a player.
function Combat.hitPlayer(state: State, p: PlayerState, hit: StateTypes.EnemyHit): number
	if p.dead or p.invulnerable > 0 then
		return 0
	end
	local raw = state.combatRng:nextRange(hit.min, hit.max)
	if hit.eliteOrBoss then
		p.hitByEliteOrBoss = true
	end
	local amount = Combat.damagePlayer(state, p, raw, hit.damageType, false)
	if not p.dead then
		local status = hit.status
		if status then
			Combat.applyStatus(state, "Player", p.id, p.statuses, status, amount, 0, false)
		end
		local extra = hit.extraStatus
		if extra then
			Combat.applyStatus(state, "Player", p.id, p.statuses, extra, amount, 0, false)
		end
	end
	return amount
end

----------------------------------------------------------------------
-- Status ticking
----------------------------------------------------------------------

-- Advances timers; returns burn and poison damage due this step (0 if none).
local function tickSet(s: StatusSet, dt: number): (number, number)
	local burnDue, poisonDue = 0, 0
	if s.burn > 0 or s.poison > 0 then
		s.dotTimer += dt
		if s.dotTimer >= Tuning.DOT_TICK - 1e-6 then
			s.dotTimer -= Tuning.DOT_TICK
			if s.burn > 0 then
				burnDue = s.burnDps * Tuning.DOT_TICK
			end
			if s.poison > 0 then
				poisonDue = s.poisonDps * Tuning.DOT_TICK
			end
		end
	else
		s.dotTimer = 0
	end
	s.chill = math.max(0, s.chill - dt)
	s.freeze = math.max(0, s.freeze - dt)
	s.burn = math.max(0, s.burn - dt)
	s.poison = math.max(0, s.poison - dt)
	s.shock = math.max(0, s.shock - dt)
	return burnDue, poisonDue
end

function Combat.tickStatuses(state: State, dt: number)
	for _, enemy in state.enemies do
		if enemy.life ~= "Dead" then
			local s = enemy.statuses
			local burnSource, poisonSource = s.burnSource, s.poisonSource
			local burnDue, poisonDue = tickSet(s, dt)
			if burnDue > 0 then
				Combat.damageEnemy(state, enemy, burnDue, "Fire", false, true, burnSource)
			end
			if poisonDue > 0 and enemy.life ~= "Dead" then
				Combat.damageEnemy(state, enemy, poisonDue, "Poison", false, true, poisonSource)
			end
		end
	end
	for _, p in state.playerList do
		if not p.dead then
			local burnDue, poisonDue = tickSet(p.statuses, dt)
			-- Player DoT magnitudes are sized from already-mitigated hits.
			if burnDue > 0 then
				p.health -= burnDue
				Core.emit(state, {
					kind = "Hit",
					targetKind = "Player",
					target = p.id,
					amount = Core.roundDamage(burnDue),
					crit = false,
					damageType = "Fire",
					killed = p.health <= 0,
					dot = true,
					source = nil,
				})
			end
			if poisonDue > 0 then
				p.health -= poisonDue
				Core.emit(state, {
					kind = "Hit",
					targetKind = "Player",
					target = p.id,
					amount = Core.roundDamage(poisonDue),
					crit = false,
					damageType = "Poison",
					killed = p.health <= 0,
					dot = true,
					source = nil,
				})
			end
			if p.health <= 0 then
				Combat.killPlayer(state, p)
			end
		end
	end
end

return table.freeze(Combat)
