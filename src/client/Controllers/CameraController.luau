--!strict
-- Scriptable camera, straight on (looking along -Z at the game plane), far
-- away with a narrow field of view so the scene reads as 2D. It never
-- rotates or zooms: it scrolls sideways only, following the predicted local
-- player with light smoothing, clamped to the arena width. Screen shake
-- comes from View.kick() (renderer, on crits), scaled by effectsQuality.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Interp = require(ReplicatedStorage.Shared.Logic.Interp)
local Protocol = require(ReplicatedStorage.Shared.Net.Protocol)
local SimTypes = require(ReplicatedStorage.Shared.Sim.SimTypes)

local ClientState = require(script.Parent.Parent.ClientState)
local LocalPlayer = require(script.Parent.Parent.World.LocalPlayer)
local Plane = require(script.Parent.Parent.World.Plane)
local View = require(script.Parent.Parent.World.View)

type RunState = Protocol.RunState
type ProfileSync = Protocol.ProfileSync

local TUNING = table.freeze({
	RENDER_STEP = "ShardfallCamera",
	-- Vertical degrees. Narrow enough to read as 2D, wide enough that the
	-- camera stays ~88 studs from the plane (far layer ~96) so low graphics
	-- quality on phones does not clip the backdrop.
	FOV = 22,
	VIEW_HEIGHT = 34, -- studs visible vertically at Z = 0 (fixed: never zooms)
	FOLLOW_RATE = 7, -- 1/s exponential follow
	LOOK_AHEAD = 4, -- studs the view leads in the move direction
	LOOK_AHEAD_RATE = 3,
	CENTER_LIFT = 3, -- view centre above the middle of the depth band
	MENU_CENTER_Y = 10,
	SHAKE_MAX = 0.6, -- studs at full trauma
	SHAKE_DECAY = 2.2, -- trauma per second
	SHAKE_FREQ = 28,
	SHAKE_BY_QUALITY = { 0, 0.6, 1 }, -- effectsQuality 1..3
})

local DISTANCE = Plane.math.cameraDistance(TUNING.VIEW_HEIGHT, TUNING.FOV)

local CameraController = {}

local arenaWidth = 0
local arenaDepth = 0
local running = false
local camX = 0
local lead = 0
local snapNext = true
local shakeTime = 0

local function currentCamera(): Camera?
	return workspace.CurrentCamera
end

local function setArena(width: number, depth: number)
	arenaWidth, arenaDepth = width, depth
	snapNext = true
end

local function onRunState(state: RunState)
	running = state.phase == "Running"
	if running and state.width > 0 then
		if state.width ~= arenaWidth or state.depth ~= arenaDepth then
			setArena(state.width, state.depth)
		end
	elseif not running then
		setArena(0, 0)
	end
end

local function onProfile(sync: ProfileSync?)
	local q = 2
	if sync and sync.profile and sync.profile.settings then
		q = math.clamp(math.floor(sync.profile.settings.effectsQuality or 2), 1, 3)
	end
	View.shakeScale = TUNING.SHAKE_BY_QUALITY[q]
	if View.shakeScale <= 0 then
		View.trauma = 0
	end
end

local function step(dt: number)
	local camera = currentCamera()
	if camera == nil then
		return
	end
	if camera.CameraType ~= Enum.CameraType.Scriptable then
		camera.CameraType = Enum.CameraType.Scriptable
	end
	if camera.FieldOfView ~= TUNING.FOV then
		camera.FieldOfView = TUNING.FOV
	end

	local viewport = camera.ViewportSize
	local aspect = if viewport.Y > 0 then viewport.X / viewport.Y else 16 / 9
	local halfWidth = TUNING.VIEW_HEIGHT / 2 * aspect
	View.halfWidth = halfWidth

	local centerY = TUNING.MENU_CENTER_Y
	if running and arenaWidth > 0 then
		centerY = arenaDepth * Plane.DEPTH_SCALE / 2 + TUNING.CENTER_LIFT
		local targetX = arenaWidth / 2
		if LocalPlayer.hasPosition then
			lead = Interp.approach(
				lead,
				LocalPlayer.moveX * TUNING.LOOK_AHEAD,
				TUNING.LOOK_AHEAD_RATE,
				dt
			)
			targetX = LocalPlayer.x + LocalPlayer.offsetX + lead
		end
		targetX = Plane.math.clampCamera(targetX, halfWidth, arenaWidth)
		if snapNext then
			camX = targetX
			snapNext = not LocalPlayer.hasPosition
		else
			camX = Interp.approach(camX, targetX, TUNING.FOLLOW_RATE, dt)
		end
	else
		camX, lead = 0, 0
	end
	View.cameraX, View.cameraY = camX, centerY

	-- Shake: trauma^2 scaled, smooth noise, decays.
	local ox, oy = 0, 0
	if View.trauma > 0 then
		shakeTime += dt
		local amount = View.trauma * View.trauma * TUNING.SHAKE_MAX * View.shakeScale
		ox = amount * math.noise(shakeTime * TUNING.SHAKE_FREQ, 0.5, 0)
		oy = amount * math.noise(0, shakeTime * TUNING.SHAKE_FREQ, 0.5)
		View.trauma = math.max(0, View.trauma - TUNING.SHAKE_DECAY * dt)
	end

	camera.CFrame = CFrame.new(camX + ox, centerY + oy, DISTANCE)
	-- Streaming / level of detail centre on the look-at point on the plane.
	camera.Focus = CFrame.new(camX, centerY, 0)
end

function CameraController.init()
	View.cameraY = TUNING.MENU_CENTER_Y
end

function CameraController.start()
	onProfile(ClientState.profileSync :: ProfileSync?)
	local runState = ClientState.runState :: RunState?
	if runState then
		onRunState(runState)
	end
	ClientState.profileChanged:connect(function(sync: ProfileSync)
		onProfile(sync)
	end)
	ClientState.runStateChanged:connect(function(state: RunState)
		onRunState(state)
	end)
	ClientState.simEvent:connect(function(ev: SimTypes.SimEvent)
		if ev.kind == "ArenaChanged" then
			setArena(ev.width, ev.depth)
		end
	end)
	-- The camera runs every frame (menu included): it is cheap and keeps the
	-- default camera scripts from taking over.
	RunService:BindToRenderStep(TUNING.RENDER_STEP, Enum.RenderPriority.Camera.Value, step)
end

return CameraController
