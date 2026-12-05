--!strict
-- Player state: stats, loadout timers, validated movement, dash, regen,
-- potions, death and revive.

local Config = require("../Config")
local Core = require("./Core")
local Potions = require("../Data/Potions")
local SimTypes = require("./SimTypes")
local StateTypes = require("./StateTypes")
local Skills = require("../Data/Skills")
local Stats = require("../Logic/Stats")
local Tuning = require("./Tuning")
local Types = require("../Types")

type State = StateTypes.State
type PlayerState = StateTypes.PlayerState
type SlotState = StateTypes.SlotState

local Players = {}

----------------------------------------------------------------------
-- Stats and loadout
----------------------------------------------------------------------

-- Seconds per charge of `def` for this player (CooldownRecoveryPct speeds it up).
function Players.cooldownOf(p: PlayerState, def: Types.SkillDef?): number
	if def == nil then
		return 0
	end
	return def.cooldown / math.max(0.1, 1 + (p.stats.CooldownRecoveryPct or 0) / 100)
end

-- Recomputes stats from the character (+ active potion stats); clamps pools.
function Players.recompute(p: PlayerState)
	local extra: { Types.StatBlock } = {}
	for _, potion in p.potions do
		local def = potion.def
		if def and def.stats and potion.active > 0 then
			table.insert(extra, def.stats)
		end
	end
	local character = p.character
	p.stats = Stats.compute(p.classDef, character.level, character.equipment, extra)
	p.maxHealth = math.max(1, p.stats.MaxHealth or 1)
	p.maxMana = math.max(0, p.stats.MaxMana or 0)
	p.moveSpeed = Config.BASE_MOVE_SPEED * math.max(0.1, 1 + (p.stats.MoveSpeedPct or 0) / 100)
	p.health = math.min(p.health, p.maxHealth)
	p.mana = math.min(p.mana, p.maxMana)
end

local function newSlot(id: string, full: boolean, p: PlayerState): SlotState
	local def = Skills[id]
	local maxCharges = if def then math.max(1, def.charges) else 1
	return {
		skill = id,
		charges = if full then maxCharges else 0,
		maxCharges = maxCharges,
		timer = if full then 0 else Players.cooldownOf(p, def),
	}
end

-- Rebuilds skill-slot and potion state from the character. Slots whose
-- skill / potion is unchanged keep their timers and charges; changed ones
-- start empty unless `initial` (a fresh player starts ready and full).
function Players.syncLoadout(p: PlayerState, initial: boolean)
	local character = p.character
	for i = 1, Config.SKILL_SLOTS do
		local loadout = character.skills[i]
		local id = if loadout then loadout.skill else ""
		local existing = p.slots[i]
		if existing == nil or existing.skill ~= id then
			p.slots[i] = newSlot(id, initial or id == "", p)
		end
	end
	if p.dash.skill ~= p.classDef.dashSkill then
		p.dash = newSlot(p.classDef.dashSkill, initial, p)
	end
	for i = 1, Config.POTION_SLOTS do
		local loadout = character.potions[i]
		local def = if loadout then Potions[loadout.potion] else nil
		local threshold = if def
			then (if loadout and loadout.threshold > 0
				then loadout.threshold
				else def.defaultThreshold)
			else 0
		local existing = p.potions[i]
		if existing ~= nil and existing.def == def then
			existing.threshold = threshold
		else
			p.potions[i] = {
				def = def,
				threshold = threshold,
				charges = if def and initial then def.maxCharges else 0,
				active = 0,
				healthRate = 0,
				manaRate = 0,
			}
		end
	end
end

function Players.create(id: number, info: SimTypes.PlayerInfo): PlayerState
	local p: PlayerState = {
		id = id,
		character = info.character,
		classDef = info.classDef,
		settings = info.settings,
		stats = {},
		maxHealth = 1,
		maxMana = 0,
		moveSpeed = Config.BASE_MOVE_SPEED,
		x = 0,
		y = 0,
		aimX = 1,
		aimY = 0,
		health = math.huge,
		mana = math.huge,
		dead = false,
		reviveTimer = -1,
		moveBudget = 0,
		dashAllowance = 0,
		dashTimer = 0,
		invulnerable = 0,
		slots = {},
		dash = { skill = "", charges = 0, maxCharges = 1, timer = 0 },
		basicTimer = 0,
		potions = {},
		hitByEliteOrBoss = false,
		elementalHit = false,
		statuses = Core.newStatuses(),
		nextInventoryFull = 0,
		kills = 0,
		deaths = 0,
	}
	Players.syncLoadout(p, true)
	Players.recompute(p)
	p.health, p.mana = p.maxHealth, p.maxMana
	p.moveBudget = Players.budgetCap(p)
	return p
end

----------------------------------------------------------------------
-- Movement
----------------------------------------------------------------------

function Players.currentSpeed(p: PlayerState): number
	if p.dead or p.statuses.freeze > 0 then
		return 0
	end
	return p.moveSpeed * Core.slowFactor(p.statuses)
end

function Players.budgetCap(p: PlayerState): number
	return p.moveSpeed * Config.MOVE_TOLERANCE * Tuning.MOVE_BUDGET_WINDOW
end

-- Entrance position of the index-th of `count` players.
function Players.spawnPoint(state: State, index: number, count: number): (number, number)
	local y = state.arena.depth / 2 + (index - (count + 1) / 2) * Tuning.SPAWN_SPREAD
	return Tuning.SPAWN_X, math.clamp(y, 1, state.arena.depth - 1)
end

function Players.teleport(state: State, p: PlayerState, x: number, y: number)
	p.x, p.y = x, y
	p.moveBudget = Players.budgetCap(p)
	p.dashAllowance = 0
	Core.emit(state, { kind = "Correction", to = p.id, x = x, y = y })
end

local function correct(state: State, p: PlayerState)
	Core.emit(state, { kind = "Correction", to = p.id, x = p.x, y = p.y })
end

-- Client-reported position + aim. Accepted when inside the arena and
-- within the movement budget (accumulated with sim time) plus the dash
-- allowance; otherwise the server position stands and a Correction is sent.
function Players.setInput(
	state: State,
	p: PlayerState,
	x: number,
	y: number,
	aimX: number,
	aimY: number
)
	p.aimX, p.aimY = Core.normalize(aimX, aimY, p.aimX, p.aimY)
	if not (Core.isFinite(x) and Core.isFinite(y)) then
		correct(state, p)
		return
	end
	local d = Core.dist(p.x, p.y, x, y)
	if d <= Tuning.POSITION_EPSILON then
		return
	end
	if p.dead or p.statuses.freeze > 0 then
		correct(state, p)
		return
	end
	local inside = x >= 0 and x <= state.arena.width and y >= 0 and y <= state.arena.depth
	if not inside or d > p.moveBudget + p.dashAllowance + 1e-6 then
		correct(state, p)
		return
	end
	local fromBudget = math.min(d, p.moveBudget)
	p.moveBudget -= fromBudget
	p.dashAllowance = math.max(0, p.dashAllowance - (d - fromBudget))
	p.x, p.y = x, y
end

local function spendCharge(slot: SlotState, cooldown: number)
	if slot.charges >= slot.maxCharges then
		slot.timer = cooldown
	end
	slot.charges -= 1
end
Players.spendCharge = spendCharge

-- Dash: spends a charge, grants a movement allowance of the dash range for
-- a short window and brief invulnerability. The client moves the character.
function Players.dash(state: State, p: PlayerState, dirX: number, dirY: number): (boolean, string?)
	if p.dead then
		return false, "Dead"
	end
	if p.statuses.freeze > 0 then
		return false, "Frozen"
	end
	local def = Skills[p.classDef.dashSkill]
	if def == nil then
		return false, "UnknownSkill"
	end
	if p.dash.charges < 1 then
		return false, "Cooldown"
	end
	local dx, dy = Core.normalize(dirX, dirY, p.aimX, p.aimY)
	spendCharge(p.dash, Players.cooldownOf(p, def))
	p.dashAllowance = def.range * Tuning.DASH_ALLOWANCE_MULT
	p.dashTimer = Tuning.DASH_WINDOW
	p.invulnerable = Tuning.DASH_INVULNERABLE
	Core.emit(state, { kind = "Dash", player = p.id, dirX = dx, dirY = dy, distance = def.range })
	return true, nil
end

----------------------------------------------------------------------
-- Potions
----------------------------------------------------------------------

local function eliteOrBossNearby(state: State, p: PlayerState): boolean
	local r2 = Tuning.ELITE_NEARBY_RADIUS * Tuning.ELITE_NEARBY_RADIUS
	for _, enemy in state.enemies do
		if
			enemy.life == "Active"
			and (enemy.elite or enemy.def.isBoss)
			and Core.dist2(p.x, p.y, enemy.x, enemy.y) <= r2
		then
			return true
		end
	end
	return false
end

local function triggered(
	state: State,
	p: PlayerState,
	potion: StateTypes.PotionState,
	def: Types.PotionDef
): boolean
	local trigger: Types.PotionTrigger = def.trigger
	if trigger == "HealthBelow" then
		return p.health < potion.threshold * p.maxHealth
	elseif trigger == "ManaBelow" then
		return p.mana < potion.threshold * p.maxMana
	elseif trigger == "ChargesFull" then
		return potion.charges >= def.maxCharges
	elseif trigger == "HitByEliteOrBoss" then
		return p.hitByEliteOrBoss
	elseif trigger == "ElementalDamageTaken" then
		return p.elementalHit
	elseif trigger == "EliteOrBossNearby" then
		return eliteOrBossNearby(state, p)
	end
	return false
end

local function updatePotions(state: State, p: PlayerState, dt: number)
	local changed = false
	for i, potion in p.potions do
		local def = potion.def
		if def and potion.active > 0 then
			local step = math.min(dt, potion.active)
			p.health = math.min(p.maxHealth, p.health + potion.healthRate * step)
			p.mana = math.min(p.maxMana, p.mana + potion.manaRate * step)
			potion.active -= dt
			if potion.active <= Tuning.POTION_ACTIVE_EPSILON then
				potion.active = 0
				changed = changed or def.stats ~= nil
			end
		elseif
			def
			and p.character.level >= (Config.POTION_SLOT_LEVELS[i] or 1)
			and potion.charges >= def.chargesPerUse
			and triggered(state, p, potion, def)
		then
			potion.charges -= def.chargesPerUse
			local healthTotal = def.restoreHealthPct * p.maxHealth
			local manaTotal = def.restoreManaPct * p.maxMana
			if def.duration > 0 then
				potion.active = def.duration
				potion.healthRate = healthTotal / def.duration
				potion.manaRate = manaTotal / def.duration
			else
				p.health = math.min(p.maxHealth, p.health + healthTotal)
				p.mana = math.min(p.maxMana, p.mana + manaTotal)
			end
			changed = changed or def.stats ~= nil
			Core.emit(state, {
				kind = "PotionUsed",
				player = p.id,
				slot = i,
				potion = def.id,
				duration = def.duration,
			})
		end
	end
	if changed then
		Players.recompute(p)
	end
end

-- Kill refill: every living party member gains chargesPerKill (x PotionChargesPct).
function Players.onKill(state: State)
	for _, p in state.playerList do
		if not p.dead then
			local mult = 1 + (p.stats.PotionChargesPct or 0) / 100
			for _, potion in p.potions do
				local def = potion.def
				if def then
					potion.charges =
						math.min(def.maxCharges, potion.charges + def.chargesPerKill * mult)
				end
			end
		end
	end
end

----------------------------------------------------------------------
-- Per step
----------------------------------------------------------------------

local function recharge(slot: SlotState, dt: number, cooldown: number)
	if slot.charges < slot.maxCharges then
		slot.timer -= dt
		while slot.timer <= 1e-6 and slot.charges < slot.maxCharges do
			slot.charges += 1
			slot.timer = if slot.charges < slot.maxCharges then slot.timer + cooldown else 0
		end
	else
		slot.timer = 0
	end
end

function Players.revive(state: State, p: PlayerState)
	local index = table.find(state.playerList, p) or 1
	local x, y = Players.spawnPoint(state, index, #state.playerList)
	p.dead = false
	p.reviveTimer = -1
	p.health, p.mana = p.maxHealth, p.maxMana
	Core.emit(state, { kind = "PlayerRevived", player = p.id, x = x, y = y })
	Players.teleport(state, p, x, y)
end

function Players.update(state: State, dt: number)
	for _, p in state.playerList do
		if p.dead then
			if p.reviveTimer >= 0 then
				p.reviveTimer -= dt
				if p.reviveTimer <= 0 then
					Players.revive(state, p)
				end
			end
		else
			local speed = Players.currentSpeed(p)
			p.moveBudget =
				math.min(Players.budgetCap(p), p.moveBudget + speed * Config.MOVE_TOLERANCE * dt)
			if p.dashTimer > 0 then
				p.dashTimer -= dt
				if p.dashTimer <= 0 then
					p.dashTimer, p.dashAllowance = 0, 0
				end
			end
			p.invulnerable = math.max(0, p.invulnerable - dt)
			for _, slot in p.slots do
				recharge(slot, dt, Players.cooldownOf(p, Skills[slot.skill]))
			end
			recharge(p.dash, dt, Players.cooldownOf(p, Skills[p.dash.skill]))
			p.basicTimer = math.max(0, p.basicTimer - dt)
			p.health = math.min(p.maxHealth, p.health + (p.stats.HealthRegen or 0) * dt)
			p.mana = math.min(p.maxMana, p.mana + (p.stats.ManaRegen or 0) * dt)
			updatePotions(state, p, dt)
		end
		p.hitByEliteOrBoss = false
		p.elementalHit = false
	end
end

return table.freeze(Players)
