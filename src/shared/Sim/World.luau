--!strict
-- The run simulation: a pure, headless, deterministic world stepped by the
-- server at a fixed dt (Config.SIM_HZ). Runs under Lune; no Roblox globals,
-- no wall clock: time only advances through World:step(dt).
--
-- PERSISTENCE CONTRACT: the simulation mutates only `character.xp`,
-- `character.level` and `character.inventory` of the CharacterData passed to
-- addPlayer. Everything else that persists (gold, shard dust, kill / death
-- stats) leaves the simulation as events (`Gold`, `Salvaged`, `Death`,
-- `PlayerDied`, `RunCompleted` ...) for the server to apply to the profile.
--
-- Determinism: same seed + same sequence of calls => identical events and
-- snapshots. Separate Rng streams (forked from the seed in a fixed order)
-- drive run generation, AI, combat and loot.

local Combat = require("./Combat")
local Core = require("./Core")
local Enemies = require("./Enemies")
local Loot = require("./Loot")
local Players = require("./Players")
local Projectiles = require("./Projectiles")
local Rng = require("../Logic/Rng")
local RunGen = require("./RunGen")
local SimTypes = require("./SimTypes")
local StateTypes = require("./StateTypes")
local Skills = require("./Skills")
local Tuning = require("./Tuning")
local Types = require("../Types")

type State = StateTypes.State

local World = {}
World.__index = World

export type World = typeof(setmetatable({} :: { state: State }, World))

----------------------------------------------------------------------
-- Construction
----------------------------------------------------------------------

function World.new(opts: SimTypes.WorldOptions): World
	local master = Rng.new(opts.seed)
	local genRng = master:fork()
	local aiRng = master:fork()
	local combatRng = master:fork()
	local lootRng = master:fork()
	local plan = RunGen.build(opts.runDef, genRng)
	local state: State = {
		runDef = opts.runDef,
		mintUid = opts.mintUid,
		plan = plan,
		arenaIndex = 1,
		arena = plan[1].def,
		runState = "Running",
		time = 0,
		tick = 0,
		nextId = 0,
		revivesLeft = opts.runDef.revives,
		portalOpen = false,
		portalX = 0,
		portalY = 0,
		cleared = false,
		aiRng = aiRng,
		combatRng = combatRng,
		lootRng = lootRng,
		players = {},
		playerList = {},
		enemies = {},
		packs = {},
		activeCount = 0,
		projectiles = {},
		areas = {},
		telegraphs = {},
		drops = {},
		pending = {},
		kills = {},
		events = {},
		totalKills = 0,
	}
	Enemies.loadArena(state, plan[1])
	return setmetatable({ state = state }, World)
end

----------------------------------------------------------------------
-- Players
----------------------------------------------------------------------

-- Joins a player at the arena entrance with full health, mana and potion
-- charges. Sends them a Correction with the start position.
function World.addPlayer(self: World, playerId: number, info: SimTypes.PlayerInfo)
	local s = self.state
	assert(s.players[playerId] == nil, `World: player {playerId} already added`)
	assert(info.character.class == info.classDef.id, "World: classDef does not match the character")
	local p = Players.create(playerId, info)
	s.players[playerId] = p
	table.insert(s.playerList, p)
	local x, y = Players.spawnPoint(s, #s.playerList, #s.playerList)
	Players.teleport(s, p, x, y)
end

function World.removePlayer(self: World, playerId: number)
	local s = self.state
	local p = s.players[playerId]
	if p == nil then
		return
	end
	s.players[playerId] = nil
	local index = table.find(s.playerList, p)
	if index then
		table.remove(s.playerList, index)
	end
	for _, drop in s.drops do
		if drop.owner == playerId then
			drop.done = true
		end
	end
end

-- Client-reported position and aim (unit vector). See Players.setInput.
function World.setInput(
	self: World,
	playerId: number,
	x: number,
	y: number,
	aimX: number,
	aimY: number
)
	local s = self.state
	local p = s.players[playerId]
	if p and s.runState ~= "Failed" then
		Players.setInput(s, p, x, y, aimX, aimY)
	end
end

-- Skill slot 1..Config.SKILL_SLOTS along (aimX, aimY). Optional `targetDist`
-- (studs) places a GroundArea skill closer than its full range.
function World.castSkill(
	self: World,
	playerId: number,
	slot: number,
	aimX: number,
	aimY: number,
	targetDist: number?
): (boolean, string?)
	local s = self.state
	local p = s.players[playerId]
	if p == nil then
		return false, "NoPlayer"
	end
	if s.runState == "Failed" then
		return false, "RunOver"
	end
	return Skills.cast(s, p, slot, aimX, aimY, targetDist)
end

function World.dash(self: World, playerId: number, dirX: number, dirY: number): (boolean, string?)
	local s = self.state
	local p = s.players[playerId]
	if p == nil then
		return false, "NoPlayer"
	end
	if s.runState == "Failed" then
		return false, "RunOver"
	end
	return Players.dash(s, p, dirX, dirY)
end

-- Re-reads the character (after equip / loadout change). Changed skill or
-- potion slots start on cooldown / empty; unchanged ones keep their state.
function World.refreshPlayer(self: World, playerId: number)
	local p = self.state.players[playerId]
	if p then
		Players.syncLoadout(p, false)
		Players.recompute(p)
	end
end

----------------------------------------------------------------------
-- Stepping
----------------------------------------------------------------------

local function processKills(s: State)
	if #s.kills == 0 then
		return
	end
	local kills = s.kills
	s.kills = {}
	for _, record in kills do
		local enemy = record.enemy
		if record.rewards then
			s.totalKills += 1
			for _, p in s.playerList do
				p.kills += 1
			end
			Loot.onKill(s, enemy)
			Players.onKill(s)
		end
		Enemies.onDeath(s, enemy)
		if enemy.def.isBoss and s.runState == "Running" then
			s.runState = "Completed"
			Core.emit(s, { kind = "RunCompleted" })
		end
	end
end

local function enterArena(s: State, index: number)
	local plan = s.plan[index]
	s.arenaIndex = index
	s.arena = plan.def
	s.portalOpen, s.cleared = false, false
	s.projectiles, s.areas, s.telegraphs, s.drops, s.pending = {}, {}, {}, {}, {}
	Enemies.loadArena(s, plan)
	Core.emit(s, {
		kind = "ArenaChanged",
		index = index,
		arenaId = plan.def.id,
		width = plan.def.width,
		depth = plan.def.depth,
	})
	local count = #s.playerList
	for i, p in s.playerList do
		local x, y = Players.spawnPoint(s, i, count)
		Players.teleport(s, p, x, y)
	end
end

local function updateProgress(s: State)
	if s.runState ~= "Running" then
		return
	end
	if not s.cleared and #s.enemies == 0 then
		s.cleared = true
		if not s.arena.isBossRoom then
			s.portalOpen = true
			s.portalX = s.arena.width - Tuning.PORTAL_INSET
			s.portalY = s.arena.depth / 2
			Core.emit(s, {
				kind = "ArenaCleared",
				index = s.arenaIndex,
				portalX = s.portalX,
				portalY = s.portalY,
			})
		end
	end
	if s.portalOpen and s.arenaIndex < #s.plan then
		local r2 = Tuning.PORTAL_RADIUS * Tuning.PORTAL_RADIUS
		for _, p in s.playerList do
			if not p.dead and Core.dist2(p.x, p.y, s.portalX, s.portalY) <= r2 then
				enterArena(s, s.arenaIndex + 1)
				break
			end
		end
	end
	if #s.playerList > 0 then
		for _, p in s.playerList do
			if not p.dead or p.reviveTimer >= 0 then
				return
			end
		end
		s.runState = "Failed"
		Core.emit(s, { kind = "RunFailed" })
	end
end

-- In-place removal without per-step allocation.
local function compact<T>(list: { T }, isDone: (T) -> boolean)
	local j = 0
	local n = #list
	for i = 1, n do
		local v = list[i]
		if not isDone(v) then
			j += 1
			list[j] = v
		end
	end
	for i = n, j + 1, -1 do
		list[i] = nil
	end
end

local function enemyDone(e: StateTypes.EnemyState): boolean
	return e.life == "Dead"
end
local function projectileDone(p: StateTypes.ProjectileState): boolean
	return p.done
end
local function areaDone(a: StateTypes.AreaState): boolean
	return a.done
end
local function telegraphDone(t: StateTypes.TelegraphState): boolean
	return t.done
end
local function dropDone(d: StateTypes.DropState): boolean
	return d.done
end

-- Advances the world by dt seconds (fixed dt from the caller). A Failed run
-- no longer changes; a Completed run keeps stepping so drops can be collected.
function World.step(self: World, dt: number)
	local s = self.state
	if s.runState == "Failed" or not (dt > 0) then
		return
	end
	s.time += dt
	s.tick += 1
	processKills(s)
	Players.update(s, dt)
	Combat.tickStatuses(s, dt)
	Skills.updatePending(s)
	Skills.updateBasic(s)
	Projectiles.update(s, dt)
	Projectiles.updateAreas(s, dt)
	Enemies.update(s, dt)
	processKills(s)
	Loot.updatePickup(s)
	compact(s.enemies, enemyDone)
	updateProgress(s)
	compact(s.projectiles, projectileDone)
	compact(s.areas, areaDone)
	compact(s.telegraphs, telegraphDone)
	compact(s.drops, dropDone)
end

-- Shared (frozen) result when nothing happened, so idle worlds allocate
-- nothing per frame.
local NO_EVENTS: { SimTypes.SimEvent } = table.freeze({}) :: any

-- Returns the events since the last drain. Callers must treat the result as
-- read-only: when empty it is a shared frozen table.
function World.drainEvents(self: World): { SimTypes.SimEvent }
	local events = self.state.events
	if #events == 0 then
		return NO_EVENTS
	end
	self.state.events = {}
	return events
end

----------------------------------------------------------------------
-- Read access
----------------------------------------------------------------------

function World.getState(self: World): SimTypes.RunState
	return self.state.runState
end

function World.getArenaIndex(self: World): number
	return self.state.arenaIndex
end

function World.getArenaCount(self: World): number
	return #self.state.plan
end

function World.getArenaDef(self: World): Types.ArenaDef
	return self.state.arena
end

function World.getTime(self: World): number
	return self.state.time
end

function World.getRevivesLeft(self: World): number
	return self.state.revivesLeft
end

-- Read-only view of a player's live state (do not mutate).
function World.getPlayer(self: World, playerId: number): StateTypes.PlayerState?
	return self.state.players[playerId]
end

function World.getCounts(self: World): {
	players: number,
	enemies: number,
	active: number,
	projectiles: number,
	areas: number,
	kills: number,
}
	local s = self.state
	return {
		players = #s.playerList,
		enemies = #s.enemies,
		active = s.activeCount,
		projectiles = #s.projectiles,
		areas = #s.areas,
		kills = s.totalKills,
	}
end

----------------------------------------------------------------------
-- Snapshot
----------------------------------------------------------------------

function World.snapshot(self: World): SimTypes.Snapshot
	local s = self.state
	local players: { SimTypes.SnapshotPlayer } = {}
	for _, p in s.playerList do
		local charges: { number } = {}
		local active: { boolean } = {}
		for i, potion in p.potions do
			charges[i] = math.floor(potion.charges)
			active[i] = potion.active > 0
		end
		local cooldowns: { number } = {}
		for i, slot in p.slots do
			cooldowns[i] = if slot.charges > 0 then 0 else math.max(0, slot.timer)
		end
		table.insert(players, {
			id = p.id,
			x = p.x,
			y = p.y,
			aimX = p.aimX,
			aimY = p.aimY,
			health = math.ceil(math.max(0, p.health)),
			maxHealth = math.ceil(p.maxHealth),
			mana = math.floor(math.max(0, p.mana)),
			maxMana = math.ceil(p.maxMana),
			level = p.character.level,
			dead = p.dead,
			dashing = p.dashTimer > 0,
			frozen = p.statuses.freeze > 0,
			chilled = p.statuses.chill > 0,
			dashCharges = p.dash.charges,
			potionCharges = charges,
			potionActive = active,
			cooldowns = cooldowns,
		})
	end
	local enemies: { SimTypes.SnapshotEnemy } = {}
	for _, e in s.enemies do
		if e.life ~= "Dead" then
			table.insert(enemies, {
				id = e.id,
				def = e.def.id,
				x = e.x,
				y = e.y,
				health = math.clamp(e.health / e.maxHealth, 0, 1),
				elite = e.elite,
				windingUp = e.telegraph ~= nil,
				frozen = e.statuses.freeze > 0,
				chilled = e.statuses.chill > 0,
				dormant = e.life == "Dormant",
			})
		end
	end
	local projectiles: { SimTypes.SnapshotProjectile } = {}
	for _, proj in s.projectiles do
		if not proj.done then
			table.insert(projectiles, {
				id = proj.id,
				kind = proj.kind,
				team = proj.team,
				x = proj.x,
				y = proj.y,
				dx = proj.dx,
				dy = proj.dy,
			})
		end
	end
	local areas: { SimTypes.SnapshotArea } = {}
	for _, area in s.areas do
		if not area.done then
			table.insert(areas, {
				id = area.id,
				kind = area.kind,
				x = area.x,
				y = area.y,
				radius = area.radius,
				active = area.delay <= 0,
			})
		end
	end
	local telegraphs: { SimTypes.SnapshotTelegraph } = {}
	for _, tele in s.telegraphs do
		if not tele.done then
			table.insert(telegraphs, {
				id = tele.id,
				shape = tele.shape,
				x = tele.x,
				y = tele.y,
				dirX = tele.dirX,
				dirY = tele.dirY,
				radius = tele.radius,
				length = tele.length,
				remaining = math.max(0, tele.timer),
			})
		end
	end
	return {
		tick = s.tick,
		arenaIndex = s.arenaIndex,
		portalOpen = s.portalOpen,
		portalX = s.portalX,
		portalY = s.portalY,
		players = players,
		enemies = enemies,
		projectiles = projectiles,
		areas = areas,
		telegraphs = telegraphs,
	}
end

return table.freeze(World)
