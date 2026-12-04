--!strict
-- Player skills: validation, execution by delivery, the automatic basic
-- attack and the Echo rune's delayed repeat. Echo repeats are cast with
-- `echo = false` on their spec, so they never echo again.

local Combat = require("./Combat")
local Config = require("../Config")
local Core = require("./Core")
local Players = require("./Players")
local Projectiles = require("./Projectiles")
local Runes = require("../Data/Runes")
local StateTypes = require("./StateTypes")
local SkillDefs = require("../Data/Skills")
local Tuning = require("./Tuning")
local Types = require("../Types")

type State = StateTypes.State
type PlayerState = StateTypes.PlayerState
type HitSpec = StateTypes.HitSpec

local ECHO = Runes.Echo.params

local Skills = {}

-- Rune flags from the slot's runes: only the first `runeSockets` count,
-- unknown runes and runes that do not apply to the delivery are ignored.
function Skills.applyRunes(spec: HitSpec, def: Types.SkillDef, runes: { string })
	for i, runeId in runes do
		if i > def.runeSockets then
			break
		end
		local rune = Runes[runeId]
		if rune and table.find(rune.appliesTo, def.delivery) ~= nil then
			if runeId == "Split" then
				spec.split = true
			elseif runeId == "Echo" then
				spec.echo = true
			elseif runeId == "Linger" then
				spec.linger = true
			elseif runeId == "Siphon" then
				spec.siphon = true
			end
		end
	end
end

-- Performs a skill. (aimX, aimY) is a unit vector; (tx, ty) the GroundArea target.
function Skills.execute(
	state: State,
	p: PlayerState,
	def: Types.SkillDef,
	spec: HitSpec,
	slot: number,
	aimX: number,
	aimY: number,
	tx: number,
	ty: number,
	isEcho: boolean
)
	Core.emit(state, {
		kind = "Cast",
		player = p.id,
		slot = slot,
		skill = def.id,
		x = p.x,
		y = p.y,
		aimX = aimX,
		aimY = aimY,
		echo = isEcho,
	})
	local delivery = def.delivery
	if delivery == "Projectile" then
		local count = math.max(1, def.projectileCount or 1)
		local spread = math.rad(def.spreadDegrees or 0)
		local offset = Tuning.PROJECTILE_SPAWN_OFFSET
		for i = 1, count do
			local angle = if count > 1 then -spread / 2 + spread * (i - 1) / (count - 1) else 0
			local dx, dy = Core.rotate(aimX, aimY, angle)
			local proj = Projectiles.spawn(
				state,
				"Player",
				def.id,
				p.id,
				p.x + dx * offset,
				p.y + dy * offset,
				dx,
				dy,
				def.projectileSpeed or 40,
				def.radius,
				def.range
			)
			proj.spec = spec
			proj.pierce = def.pierce or 0
			proj.chain = def.chain or 0
			proj.canSplit = spec.split
			proj.primary = true
		end
	elseif delivery == "Nova" then
		for _, enemy in state.enemies do
			if enemy.life ~= "Dead" then
				local reach = def.radius + enemy.radius
				if Core.dist2(p.x, p.y, enemy.x, enemy.y) <= reach * reach then
					Combat.hitEnemy(state, enemy, spec)
				end
			end
		end
		if spec.linger then
			Projectiles.spawnLinger(state, spec, p.x, p.y)
		end
	elseif delivery == "GroundArea" then
		Projectiles.spawnArea(
			state,
			def.id,
			spec,
			tx,
			ty,
			def.radius,
			def.delay or 0,
			def.duration or 0,
			def.tickInterval or 0
		)
	end
	if spec.echo and not isEcho then
		local echoSpec = table.clone(spec)
		echoSpec.echo = false
		echoSpec.scale = spec.scale * ECHO.damageMult
		table.insert(state.pending, {
			time = state.time + ECHO.delay,
			player = p.id,
			slot = slot,
			skill = def,
			spec = echoSpec,
			aimX = aimX,
			aimY = aimY,
			targetX = tx,
			targetY = ty,
		})
	end
end

-- Manual cast of skill slot 1..Config.SKILL_SLOTS. `targetDist` (optional)
-- places a GroundArea closer than its full range along the aim.
-- Errors: "BadSlot", "SlotLocked", "EmptySlot", "UnknownSkill", "NotOwned",
-- "Dead", "Frozen", "Cooldown", "Mana" (plus dash errors for Dash skills).
function Skills.cast(
	state: State,
	p: PlayerState,
	slot: number,
	aimX: number,
	aimY: number,
	targetDist: number?
): (boolean, string?)
	if
		type(slot) ~= "number"
		or slot ~= math.floor(slot)
		or slot < 1
		or slot > Config.SKILL_SLOTS
	then
		return false, "BadSlot"
	end
	local character = p.character
	if character.level < (Config.SKILL_SLOT_LEVELS[slot] or 1) then
		return false, "SlotLocked"
	end
	local loadout = character.skills[slot]
	if loadout == nil or loadout.skill == "" then
		return false, "EmptySlot"
	end
	local def = SkillDefs[loadout.skill]
	if def == nil then
		return false, "UnknownSkill"
	end
	if def.class ~= p.classDef.id or table.find(character.ownedSkills, def.id) == nil then
		return false, "NotOwned"
	end
	if p.dead then
		return false, "Dead"
	end
	if p.statuses.freeze > 0 then
		return false, "Frozen"
	end
	local ax, ay = Core.normalize(aimX, aimY, p.aimX, p.aimY)
	if def.delivery == "Dash" then
		return Players.dash(state, p, ax, ay)
	end
	local slotState = p.slots[slot]
	if slotState == nil or slotState.skill ~= def.id then
		Players.syncLoadout(p, false)
		slotState = p.slots[slot]
	end
	if slotState.charges < 1 then
		return false, "Cooldown"
	end
	if p.mana < def.manaCost then
		return false, "Mana"
	end
	Players.spendCharge(slotState, Players.cooldownOf(p, def))
	p.mana -= def.manaCost
	p.aimX, p.aimY = ax, ay

	local spec = Combat.skillSpec(p.stats, p.id, def, loadout.level, Core.nextId(state))
	Skills.applyRunes(spec, def, loadout.runes)
	local dist = def.range
	if targetDist ~= nil and Core.isFinite(targetDist) then
		dist = math.clamp(targetDist, 0, def.range)
	end
	local tx, ty = Core.clampToArena(state, p.x + ax * dist, p.y + ay * dist)
	Skills.execute(state, p, def, spec, slot, ax, ay, tx, ty, false)
	return true, nil
end

-- Echo repeats that are due. A repeat from a dead or departed caster is dropped.
function Skills.updatePending(state: State)
	if #state.pending == 0 then
		return
	end
	local keep: { StateTypes.PendingCast } = {}
	local due: { StateTypes.PendingCast } = {}
	for _, cast in state.pending do
		table.insert(if cast.time <= state.time + 1e-9 then due else keep, cast)
	end
	state.pending = keep
	for _, cast in due do
		local p = state.players[cast.player]
		if p and not p.dead then
			local tx, ty = cast.targetX, cast.targetY
			Skills.execute(
				state,
				p,
				cast.skill,
				cast.spec,
				cast.slot,
				cast.aimX,
				cast.aimY,
				tx,
				ty,
				true
			)
		end
	end
end

-- Automatic basic attack at the nearest living enemy in range.
function Skills.updateBasic(state: State)
	for _, p in state.playerList do
		if not p.dead and p.statuses.freeze <= 0 and p.basicTimer <= 1e-6 then
			local def = SkillDefs[p.classDef.basicAttack]
			local best: StateTypes.EnemyState? = nil
			local bestD2 = Config.BASIC_ATTACK_RANGE * Config.BASIC_ATTACK_RANGE
			for _, enemy in state.enemies do
				if enemy.life ~= "Dead" then
					local d2 = Core.dist2(p.x, p.y, enemy.x, enemy.y)
					if d2 <= bestD2 then
						best, bestD2 = enemy, d2
					end
				end
			end
			if def and best then
				local ax, ay = Core.normalize(best.x - p.x, best.y - p.y, p.aimX, p.aimY)
				local spec = Combat.skillSpec(p.stats, p.id, def, 1, Core.nextId(state))
				Skills.execute(state, p, def, spec, 0, ax, ay, best.x, best.y, false)
				p.basicTimer = math.max(0, p.basicTimer)
					+ def.cooldown / math.max(0.1, 1 + (p.stats.AttackSpeedPct or 0) / 100)
			end
		end
	end
end

return table.freeze(Skills)
