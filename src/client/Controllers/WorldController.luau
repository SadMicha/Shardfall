--!strict
-- Draws the world: arena backdrop, entities and effects (see World/*).
-- Listens to ClientState; owns the one render loop of the renderer, bound
-- only while a run is Running. Everything is pooled under
-- workspace.ShardfallWorld and cleaned on ArenaChanged and when the run
-- leaves Running. In the Menu phase only a dark backdrop is shown.

local Lighting = game:GetService("Lighting")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Config = require(ReplicatedStorage.Shared.Config)
local Interp = require(ReplicatedStorage.Shared.Logic.Interp)
local Protocol = require(ReplicatedStorage.Shared.Net.Protocol)
local SimTypes = require(ReplicatedStorage.Shared.Sim.SimTypes)

local ClientState = require(script.Parent.Parent.ClientState)
local World = script.Parent.Parent.World
local Backdrop = require(World.Backdrop)
local Effects = require(World.Effects)
local Entities = require(World.Entities)
local LocalPlayer = require(World.LocalPlayer)
local Pool = require(World.Pool)
local View = require(World.View)

type RunState = Protocol.RunState
type ProfileSync = Protocol.ProfileSync
type Snapshot = SimTypes.Snapshot
type SimEvent = SimTypes.SimEvent

local TUNING = table.freeze({
	RENDER_STEP = "ShardfallWorld",
	-- Runs after the camera so parallax uses this frame's camera position.
	RENDER_PRIORITY = Enum.RenderPriority.Camera.Value + 1,
	INTERP_DELAY = 1 / Config.SNAPSHOT_HZ, -- remote entities are drawn this far in the past
	CLOCK_UP_BLEND = 0.02, -- how fast the clock offset follows a slower server
	WARM_BLOCKS = 420,
	WARM_ELLIPSES = 260,
	WARM_LABELS = 32,
	MAX_DT = 0.1,
})

local WorldController = {}

local bound = false
local phase: Protocol.RunPhase = "Menu"
local arenaKey = "" -- arenaId:index of the backdrop that is built
local clockOffset: number? = nil
local lastDashSerial = 0
local labelAnchor: BasePart? = nil

-- Flat, unshaded look: no sun, no shadows, no fog, white ambient, so every
-- Part shows its palette colour identically wherever it is. Client-only.
local function setupLighting()
	Lighting.Brightness = 0
	Lighting.GlobalShadows = false
	Lighting.Ambient = Color3.new(1, 1, 1)
	Lighting.OutdoorAmbient = Color3.new(1, 1, 1)
	Lighting.ColorShift_Top = Color3.new(0, 0, 0)
	Lighting.ColorShift_Bottom = Color3.new(0, 0, 0)
	Lighting.EnvironmentDiffuseScale = 0
	Lighting.EnvironmentSpecularScale = 0
	Lighting.ExposureCompensation = 0
	Lighting.ClockTime = 14
	Lighting.FogStart = 0
	Lighting.FogEnd = 100000
	for _, child in Lighting:GetChildren() do
		if child:IsA("Atmosphere") then
			child.Density = 0
			child.Haze = 0
			child.Glare = 0
		elseif child:IsA("PostEffect") then
			child.Enabled = false
		end
	end
end

local function quality(): number
	local sync = ClientState.profileSync :: ProfileSync?
	if sync and sync.profile and sync.profile.settings then
		return sync.profile.settings.effectsQuality or 2
	end
	return 2
end

local function applyProfile()
	local sync = ClientState.profileSync :: ProfileSync?
	Effects.setQuality(quality())
	if sync and sync.profile then
		local character = sync.profile.characters[sync.profile.activeCharacter]
		Entities.setLocal(ClientState.localPlayerId, if character then character.class else nil)
	else
		Entities.setLocal(ClientState.localPlayerId, nil)
	end
end

local function clearRun()
	Entities.clear()
	Effects.clear()
	Pool.flush()
	clockOffset = nil
end

local function frame(dt: number)
	dt = math.min(dt, TUNING.MAX_DT)
	local now = os.clock()
	local renderTime = now - (clockOffset or now) - TUNING.INTERP_DELAY
	if LocalPlayer.dashSerial ~= lastDashSerial then
		lastDashSerial = LocalPlayer.dashSerial
		Entities.onLocalDash()
	end
	Backdrop.update(View.cameraX)
	-- Labels hang off one part kept at the camera's look-at point.
	local anchor = labelAnchor
	if anchor then
		Pool.move(anchor, CFrame.new(View.cameraX, View.cameraY, 0))
		Effects.setAnchor(View.cameraX, View.cameraY, 0)
	end
	Entities.update(now, dt, renderTime)
	Effects.update(dt)
	Pool.flush()
end

local function bindLoop(on: boolean)
	if on == bound then
		return
	end
	bound = on
	if on then
		lastDashSerial = LocalPlayer.dashSerial
		RunService:BindToRenderStep(TUNING.RENDER_STEP, TUNING.RENDER_PRIORITY, frame)
	else
		RunService:UnbindFromRenderStep(TUNING.RENDER_STEP)
	end
end

local function buildArena(arenaId: string, index: number, width: number, depth: number)
	local key = `{arenaId}:{index}`
	if key == arenaKey then
		return
	end
	arenaKey = key
	clearRun()
	-- A stable seed per arena so its greybox props do not jump on rebuilds.
	local seed = index * 7919
	for i = 1, #arenaId do
		seed = (seed * 31 + string.byte(arenaId, i)) % 2147483647
	end
	Backdrop.build(width, depth, seed)
end

local function onRunState(state: RunState)
	local previous = phase
	phase = state.phase
	if phase == "Running" then
		if state.arenaId and state.width > 0 then
			buildArena(state.arenaId, state.arenaIndex, state.width, state.depth)
		end
		bindLoop(true)
	else
		if previous == "Running" or bound then
			bindLoop(false)
			clearRun()
		end
		arenaKey = ""
		if phase == "Menu" then
			Backdrop.showEmpty(View.cameraX, View.cameraY)
		end
		-- Completed / Failed keep the (now empty) arena backdrop behind the summary.
	end
end

local function onSnapshot(snap: Snapshot, receivedAt: number)
	if phase ~= "Running" then
		return
	end
	local serverTime = snap.tick / Config.SIM_HZ
	clockOffset = Interp.syncOffset(clockOffset, receivedAt - serverTime, TUNING.CLOCK_UP_BLEND)
	Entities.onSnapshot(snap, serverTime, receivedAt)
end

local function onEvent(ev: SimEvent)
	if ev.kind == "ArenaChanged" then
		buildArena(ev.arenaId, ev.index, ev.width, ev.depth)
		return
	elseif ev.kind == "RunCompleted" or ev.kind == "RunFailed" then
		return -- the RunState that follows does the cleanup
	end
	if phase ~= "Running" then
		return
	end
	Entities.onEvent(ev, os.clock())
end

function WorldController.init()
	pcall(setupLighting)
	local f = Instance.new("Folder")
	f.Name = "ShardfallWorld"
	f.Parent = workspace

	-- Invisible origin part that carries the floating labels.
	local anchor = Pool.blockTemplate()
	anchor.Name = "LabelAnchor"
	anchor.CFrame = CFrame.new(0, 0, 0)
	anchor.Parent = f
	labelAnchor = anchor

	local partsFolder = Instance.new("Folder")
	partsFolder.Name = "Pool"
	partsFolder.Parent = f

	local pools: Effects.Pools = {
		block = Pool.newParts("block", Pool.blockTemplate(), partsFolder, TUNING.WARM_BLOCKS),
		ellipse = Pool.newParts(
			"ellipse",
			Pool.ellipseTemplate(),
			partsFolder,
			TUNING.WARM_ELLIPSES
		),
		labels = Pool.newLabels(anchor, TUNING.WARM_LABELS),
	}
	Backdrop.init(f)
	Effects.init(pools)
	Entities.init(pools)
	Backdrop.showEmpty(0, 10)
end

function WorldController.start()
	applyProfile()
	ClientState.profileChanged:connect(function()
		applyProfile()
	end)
	ClientState.runStateChanged:connect(function(state: RunState)
		onRunState(state)
	end)
	ClientState.snapshotReceived:connect(function(snap: Snapshot, receivedAt: number)
		onSnapshot(snap, receivedAt)
	end)
	ClientState.simEvent:connect(function(ev: SimEvent)
		onEvent(ev)
	end)
	-- Values that arrived before this controller started.
	local runState = ClientState.runState :: RunState?
	if runState then
		onRunState(runState)
	end
end

return WorldController
