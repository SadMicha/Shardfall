--!strict
-- Run lifecycle: one simulation World per run, stepped on one Heartbeat
-- loop at a fixed Config.SIM_HZ, its events routed to players and applied to
-- profiles, snapshots sent at Config.SNAPSHOT_HZ. Roblox-facing: cannot run
-- under Lune.
--
-- Phases per player: "Menu" (no run) -> StartRun -> "Running" ->
-- "Completed" | "Failed" -> LeaveRun (Menu) or StartRun (new run).
-- LeaveRun during "Running" abandons the run (progress already gained is
-- kept); a new run can then only start after TUNING.RESTART_COOLDOWN, so
-- abandoning is not a free full heal / reroll. Restarting from Completed or
-- Failed is instant. A Completed run keeps simulating for
-- TUNING.COMPLETED_GRACE seconds (to collect boss drops), then freezes until
-- the player leaves or restarts.
--
-- Runs are keyed by a Run object holding a list of members, not by player:
-- a party is "add more members to the same Run". The vertical slice puts
-- every player alone into their own Run.
--
-- Persistence: the World mutates only xp / level / inventory of the
-- character it was given (the live profile table). Everything else is
-- applied here from server-produced events (Gold, Salvaged, Death,
-- PlayerDied, RunCompleted); nothing a client sends reaches the profile.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage.Shared

local Classes = require(Shared.Data.Classes)
local Config = require(Shared.Config)
local Protocol = require(Shared.Net.Protocol)
local Runs = require(Shared.Data.Runs)
local SimTypes = require(Shared.Sim.SimTypes)
local SnapshotCodec = require(Shared.Net.SnapshotCodec)
local Types = require(Shared.Types)
local Validate = require(Shared.Logic.Validate)
local World = require(Shared.Sim.World)

local DataSystem = require(script.Parent.DataSystem)
local RemoteGuard = require(script.Parent.Parent.Net.RemoteGuard)

type World = World.World
type SimEvent = SimTypes.SimEvent
type RunPhase = Protocol.RunPhase
type PlayerProfile = Types.PlayerProfile

-- The part of PlayerSystem this module uses (required in init(): PlayerSystem
-- requires this module too).
type PlayerSystemApi = {
	mintUid: () -> string,
	sync: (player: Player) -> (),
	syncSoon: (player: Player) -> (),
	notify: (player: Player, message: string, kind: Protocol.NotifyKind) -> (),
	isReady: (player: Player) -> boolean,
}

type Member = {
	player: Player,
	id: number, -- simulation player id (UserId)
	profile: PlayerProfile, -- live profile table; never re-fetched mid-run
	summary: Protocol.RunSummary,
	outbox: { SimEvent }, -- this frame's events; cleared after each fire
}

type Run = {
	runId: string,
	world: World,
	phase: RunPhase,
	members: { Member },
	byId: { [number]: Member },
	broken: boolean, -- the world errored; never stepped again
	endTime: number?, -- world time when the run ended (summary seconds)
}

local TUNING = table.freeze({
	MAX_STEPS_PER_FRAME = 5, -- catch-up cap; the rest of a backlog is dropped
	RESTART_COOLDOWN = 10, -- seconds after abandoning a Running run
	COMPLETED_GRACE = 20, -- seconds a Completed run keeps simulating
	-- Generous bounds for client-reported numbers; the sim checks the arena.
	COORD_BOUND = 4096,
	MAX_TARGET_DIST = 512,
	MAX_RUN_ID_LENGTH = 64,
})

local STEP = 1 / Config.SIM_HZ
local SNAPSHOT_INTERVAL = 1 / Config.SNAPSHOT_HZ
local SEED_MAX = 2 ^ 31 - 1

-- Skill / dash failures worth telling the player about (others are silent:
-- cooldowns and client-side slips).
local CAST_MESSAGES: { [string]: string } = {
	Mana = "Not enough mana.",
	SlotLocked = "That skill slot isn't unlocked yet.",
}

local RunSystem = {}

local PlayerSystem: PlayerSystemApi? = nil
local runs: { Run } = {}
local runByPlayer: { [Player]: Run } = {}
local abandonedAt: { [Player]: number } = {}
local seedRandom = Random.new()
local accumulator = 0
local snapshotTimer = 0

local function playerSystem(): PlayerSystemApi
	local ps = PlayerSystem
	assert(ps, "RunSystem used before init()")
	return ps
end

local function newSummary(): Protocol.RunSummary
	return {
		seconds = 0,
		kills = 0,
		deaths = 0,
		gold = 0,
		xp = 0,
		itemsFound = 0,
		itemsSalvaged = 0,
	}
end

-- Whether the world still advances: not errored, not Failed, and not a
-- Completed run past its grace period.
local function isLive(run: Run): boolean
	if run.broken or run.phase == "Failed" then
		return false
	end
	if run.phase == "Completed" then
		local endTime = run.endTime or 0
		return run.world:getTime() - endTime < TUNING.COMPLETED_GRACE
	end
	return true
end

----------------------------------------------------------------------
-- RunState
----------------------------------------------------------------------

local function menuState(): Protocol.RunState
	return {
		phase = "Menu",
		runId = nil,
		arenaIndex = 0,
		arenaCount = 0,
		arenaId = nil,
		width = 0,
		depth = 0,
		revivesLeft = 0,
		summary = nil,
	}
end

local function runState(run: Run, member: Member): Protocol.RunState
	local world = run.world
	local arena = world:getArenaDef()
	local summary: Protocol.RunSummary? = nil
	if run.phase == "Completed" or run.phase == "Failed" then
		member.summary.seconds = run.endTime or world:getTime()
		summary = table.clone(member.summary)
	end
	return {
		phase = run.phase,
		runId = run.runId,
		arenaIndex = world:getArenaIndex(),
		arenaCount = world:getArenaCount(),
		arenaId = arena.id,
		width = arena.width,
		depth = arena.depth,
		revivesLeft = world:getRevivesLeft(),
		summary = summary,
	}
end

function RunSystem.sendRunState(player: Player)
	if player.Parent == nil or not playerSystem().isReady(player) then
		return
	end
	local run = runByPlayer[player]
	local member = if run then run.byId[player.UserId] else nil
	local state = if run and member then runState(run, member) else menuState()
	RemoteGuard.fire("RunState", player, state)
end

local function broadcastRunState(run: Run)
	for _, member in run.members do
		RunSystem.sendRunState(member.player)
	end
end

----------------------------------------------------------------------
-- Event routing and persistence
----------------------------------------------------------------------

-- Inventory / level changes: the client needs the full profile now.
local function markChanged(member: Member)
	DataSystem.markDirty(member.player)
	playerSystem().sync(member.player)
end

-- Gold / xp: the client already has the numbers from its private events;
-- the full ProfileSync follows throttled.
local function markChangedSoon(member: Member)
	DataSystem.markDirty(member.player)
	playerSystem().syncSoon(member.player)
end

local function memberOf(run: Run, id: any): Member?
	if type(id) ~= "number" then
		return nil
	end
	return run.byId[id]
end

-- Applies the persistent side effects of one event. Values come from the
-- simulation only.
local function applyEvent(run: Run, event: SimEvent)
	if event.kind == "Gold" then
		local member = memberOf(run, event.to)
		if member and Validate.isNumberInRange(event.amount, 0, math.huge) then
			member.profile.gold += event.amount
			member.summary.gold += event.amount
			markChangedSoon(member)
		end
	elseif event.kind == "Salvaged" then
		local member = memberOf(run, event.to)
		if member and Validate.isNumberInRange(event.dust, 0, math.huge) then
			member.profile.shardDust += event.dust
			member.summary.itemsSalvaged += 1
			markChanged(member)
		end
	elseif event.kind == "ItemPickedUp" then
		local member = memberOf(run, event.to)
		if member then
			member.summary.itemsFound += 1
			markChanged(member)
		end
	elseif event.kind == "XpGained" then
		local member = memberOf(run, event.to)
		if member and Validate.isNumberInRange(event.amount, 0, math.huge) then
			member.summary.xp += event.amount
			markChangedSoon(member)
		end
	elseif event.kind == "LevelUp" then
		local member = memberOf(run, event.player)
		if member then
			markChanged(member)
		end
	elseif event.kind == "Death" then
		if not event.selfDestruct then
			-- Every party member is credited with every kill (as in the sim).
			for _, member in run.members do
				member.profile.stats.kills += 1
				member.summary.kills += 1
				DataSystem.markDirty(member.player)
			end
		end
	elseif event.kind == "PlayerDied" then
		local member = memberOf(run, event.player)
		if member then
			member.profile.stats.deaths += 1
			member.summary.deaths += 1
			DataSystem.markDirty(member.player)
		end
	elseif event.kind == "RunCompleted" then
		for _, member in run.members do
			member.profile.stats.runsCompleted += 1
			DataSystem.markDirty(member.player)
			-- A cleared run is a milestone: save it now (yields; own thread).
			task.spawn(DataSystem.saveNow, member.player)
		end
	end
end

local function clearOutboxes(run: Run)
	for _, member in run.members do
		table.clear(member.outbox)
	end
end

-- Drains the world's events once: applies persistence (each event isolated,
-- so one error cannot drop the credits of the rest), then sends each member
-- ONE SimEvents batch. Returns true when the RunState should be re-sent
-- (arena, phase or revives changed). The drained table is never mutated.
local function routeEvents(run: Run): boolean
	local events = run.world:drainEvents()
	if #events == 0 then
		return false
	end
	local stateChanged = false
	local members = run.members
	for _, event in events do
		local ok, err = xpcall(applyEvent, debug.traceback, run, event)
		if not ok then
			warn(`[RunSystem] applying {event.kind} in run {run.runId} failed: {err}`)
		end
		local kind = event.kind
		if
			kind == "ArenaChanged"
			or kind == "RunCompleted"
			or kind == "RunFailed"
			or kind == "PlayerDied"
		then
			stateChanged = true
		end
		local to = event.to
		if to ~= nil then
			local member = run.byId[to]
			if member then
				table.insert(member.outbox, event)
			end
		else
			for _, member in members do
				table.insert(member.outbox, event)
			end
		end
	end
	for _, member in members do
		local outbox = member.outbox
		if #outbox > 0 then
			if member.player.Parent ~= nil then
				local ok, err = pcall(RemoteGuard.fire, "SimEvents", member.player, outbox)
				if not ok then
					warn(`[RunSystem] SimEvents to {member.player.Name} failed: {tostring(err)}`)
				end
			end
			-- FireClient serialises its arguments immediately: safe to reuse.
			table.clear(outbox)
		end
	end
	return stateChanged
end

-- Encodes and sends one snapshot of the run to its members.
local function sendSnapshot(run: Run)
	local ok, data = pcall(function(): buffer
		return SnapshotCodec.encode(run.world:snapshot())
	end)
	if not ok then
		warn(`[RunSystem] snapshot of run {run.runId} failed: {tostring(data)}`)
		return
	end
	for _, member in run.members do
		if member.player.Parent ~= nil then
			RemoteGuard.fire("Snapshot", member.player, data)
		end
	end
end

-- The run just ended (Completed / Failed / errored): one full ProfileSync each.
local function onRunEnded(run: Run)
	run.endTime = run.endTime or run.world:getTime()
	for _, member in run.members do
		playerSystem().sync(member.player)
	end
	if run.phase == "Failed" then
		-- Last picture of the killing blow; Failed runs send no more snapshots.
		sendSnapshot(run)
	end
end

-- Copies the world's state into run.phase. Returns true if it changed.
local function syncPhase(run: Run): boolean
	if run.broken then
		return false
	end
	local state = run.world:getState()
	if state == run.phase then
		return false
	end
	run.phase = state
	if state ~= "Running" then
		onRunEnded(run)
	end
	return true
end

----------------------------------------------------------------------
-- Run lifecycle
----------------------------------------------------------------------

local function destroyRun(run: Run)
	local index = table.find(runs, run)
	if index then
		table.remove(runs, index)
	end
end

-- Takes `player` out of their run (routing pending events first, so nothing
-- mutates the profile afterwards). Destroys the run when it is empty. Never
-- yields: called from DataSystem.profileReleasing.
local function removeFromRun(player: Player)
	local run = runByPlayer[player]
	if run == nil then
		return
	end
	runByPlayer[player] = nil
	if not pcall(routeEvents, run) then
		clearOutboxes(run)
	end
	local member = run.byId[player.UserId]
	if member then
		run.byId[player.UserId] = nil
		local index = table.find(run.members, member)
		if index then
			table.remove(run.members, index)
		end
		pcall(run.world.removePlayer, run.world, member.id)
	end
	if #run.members == 0 then
		destroyRun(run)
	end
end

local function endBroken(run: Run, err: string)
	warn(`[RunSystem] world of run {run.runId} errored; ending it as Failed:\n{err}`)
	run.broken = true
	run.phase = "Failed"
	onRunEnded(run)
	broadcastRunState(run)
end

local function startRun(player: Player, runId: string)
	local runDef = Runs[runId]
	if runDef == nil then
		return
	end
	local profile = DataSystem.getProfile(player)
	if profile == nil then
		return
	end
	local current = runByPlayer[player]
	if current and current.phase == "Running" then
		playerSystem().notify(player, "You are already in a run.", "Warning")
		return
	end
	local abandoned = abandonedAt[player]
	if abandoned then
		local left = TUNING.RESTART_COOLDOWN - (os.clock() - abandoned)
		if left > 0 then
			playerSystem().notify(
				player,
				`You left a run. You can start a new one in {math.ceil(left)} s.`,
				"Warning"
			)
			return
		end
		abandonedAt[player] = nil
	end
	local character = profile.characters[profile.activeCharacter]
	local classDef = if character then Classes[character.class] else nil
	if character == nil or classDef == nil then
		return
	end

	-- Build the new world before leaving the old run: on failure the player
	-- stays where they were and gets their current RunState again.
	local ok, worldOrErr = xpcall(function(): World
		local world = World.new({
			runDef = runDef,
			seed = seedRandom:NextInteger(1, SEED_MAX),
			mintUid = playerSystem().mintUid,
		})
		world:addPlayer(player.UserId, {
			character = character,
			classDef = classDef,
			settings = profile.settings,
		})
		return world
	end, debug.traceback)
	if not ok then
		warn(`[RunSystem] could not start run {runId}: {worldOrErr}`)
		playerSystem().notify(player, "The run could not be started.", "Warning")
		RunSystem.sendRunState(player)
		return
	end
	if current then
		removeFromRun(player)
	end

	local member: Member = {
		player = player,
		id = player.UserId,
		profile = profile,
		summary = newSummary(),
		outbox = {},
	}
	local run: Run = {
		runId = runId,
		world = worldOrErr,
		phase = "Running",
		members = { member },
		byId = { [member.id] = member },
		broken = false,
		endTime = nil,
	}
	table.insert(runs, run)
	runByPlayer[player] = run
	RunSystem.sendRunState(player)
	-- Deliver the spawn Correction right away.
	routeEvents(run)
end

----------------------------------------------------------------------
-- Heartbeat
----------------------------------------------------------------------

local function stepRuns()
	-- Nothing called from here adds or removes runs, so `runs` is iterated
	-- directly (no per-step copy).
	for _, run in runs do
		if isLive(run) then
			local ok, err = xpcall(run.world.step, debug.traceback, run.world, STEP)
			if not ok then
				if not pcall(routeEvents, run) then
					clearOutboxes(run)
				end
				endBroken(run, tostring(err))
			end
		end
	end
end

local function onHeartbeat(dt: number)
	accumulator += dt
	local steps = 0
	while accumulator >= STEP and steps < TUNING.MAX_STEPS_PER_FRAME do
		accumulator -= STEP
		steps += 1
		stepRuns()
	end
	if accumulator >= STEP then
		-- Too far behind: drop the backlog instead of spiralling.
		accumulator %= STEP
	end

	for _, run in runs do
		if not run.broken then
			local okRoute, routeResult = xpcall(routeEvents, debug.traceback, run)
			if not okRoute then
				warn(`[RunSystem] routing for run {run.runId} failed: {routeResult}`)
				clearOutboxes(run)
			end
			local phaseChanged = syncPhase(run)
			if (okRoute and routeResult) or phaseChanged then
				broadcastRunState(run)
			end
		end
	end

	snapshotTimer += dt
	if snapshotTimer >= SNAPSHOT_INTERVAL then
		snapshotTimer %= SNAPSHOT_INTERVAL
		for _, run in runs do
			if isLive(run) then
				sendSnapshot(run)
			end
		end
	end
end

----------------------------------------------------------------------
-- Public API
----------------------------------------------------------------------

function RunSystem.getPhase(player: Player): RunPhase
	local run = runByPlayer[player]
	return if run then run.phase else "Menu"
end

-- Re-reads the player's character in their world after a loadout change.
function RunSystem.refreshPlayer(player: Player)
	local run = runByPlayer[player]
	if run and not run.broken then
		local ok, err = pcall(run.world.refreshPlayer, run.world, player.UserId)
		if not ok then
			warn(`[RunSystem] refreshPlayer failed: {tostring(err)}`)
		end
	end
end

----------------------------------------------------------------------
-- Remotes
----------------------------------------------------------------------

local function activeWorld(player: Player): World?
	local run = runByPlayer[player]
	if run == nil or not isLive(run) then
		return nil
	end
	return run.world
end

local function validStartRun(runId: any): boolean
	return Validate.isString(runId, TUNING.MAX_RUN_ID_LENGTH)
end

local function validInput(x: any, y: any, aimX: any, aimY: any): boolean
	return Validate.isNumberInRange(x, -TUNING.COORD_BOUND, TUNING.COORD_BOUND)
		and Validate.isNumberInRange(y, -TUNING.COORD_BOUND, TUNING.COORD_BOUND)
		and Validate.isUnitVectorish(aimX, aimY)
end

local function validCast(slot: any, aimX: any, aimY: any, targetDist: any): boolean
	return Validate.isInteger(slot, 1, Config.SKILL_SLOTS)
		and Validate.isUnitVectorish(aimX, aimY)
		and (targetDist == nil or Validate.isNumberInRange(targetDist, 0, TUNING.MAX_TARGET_DIST))
end

local function validDash(dirX: any, dirY: any): boolean
	return Validate.isUnitVectorish(dirX, dirY)
end

local function noArgs(): boolean
	return true
end

local function onInput(player: Player, x: number, y: number, aimX: number, aimY: number)
	local world = activeWorld(player)
	if world then
		world:setInput(player.UserId, x, y, aimX, aimY)
	end
end

local function onCast(player: Player, slot: number, aimX: number, aimY: number, targetDist: number?)
	local world = activeWorld(player)
	if world == nil then
		return
	end
	local ok, reason = world:castSkill(player.UserId, slot, aimX, aimY, targetDist)
	local message = if not ok and reason then CAST_MESSAGES[reason] else nil
	if message then
		playerSystem().notify(player, message, "Info")
	end
end

local function onDash(player: Player, dirX: number, dirY: number)
	local world = activeWorld(player)
	if world then
		world:dash(player.UserId, dirX, dirY)
	end
end

local function onLeaveRun(player: Player)
	local run = runByPlayer[player]
	if run and run.phase == "Running" and not run.broken then
		abandonedAt[player] = os.clock()
	end
	removeFromRun(player)
	RunSystem.sendRunState(player)
end

local function onPlayerRemoving(player: Player)
	removeFromRun(player)
	abandonedAt[player] = nil
end

----------------------------------------------------------------------
-- Lifecycle
----------------------------------------------------------------------

function RunSystem.init()
	PlayerSystem = (require :: any)(script.Parent.PlayerSystem) :: PlayerSystemApi
end

function RunSystem.start()
	RemoteGuard.on("StartRun", validStartRun, startRun)
	RemoteGuard.on("LeaveRun", noArgs, onLeaveRun)
	RemoteGuard.on("Input", validInput, onInput)
	RemoteGuard.on("CastSkill", validCast, onCast)
	RemoteGuard.on("Dash", validDash, onDash)

	-- Fired synchronously before the final save: leave the world first so
	-- nothing mutates the profile afterwards.
	DataSystem.profileReleasing:connect(function(player: Player, _profile: PlayerProfile)
		removeFromRun(player)
	end)
	Players.PlayerRemoving:Connect(onPlayerRemoving)

	RunService.Heartbeat:Connect(onHeartbeat)
end

return RunSystem
