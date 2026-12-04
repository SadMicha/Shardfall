--!strict
-- Movement prediction and player intents.
--  * Move vector from keyboard (WASD / arrows), gamepad left stick or the
--    on-screen touch stick (Input/Thumbstick).
--  * Predicted local position integrated every frame at the player's real
--    move speed, clamped to the arena, reported with `Input` at
--    Config.INPUT_HZ. Correction / ArenaChanged / PlayerRevived adopt the
--    server position (small corrections are eased visually).
--  * Aim: mouse on the game plane (PC), right stick (gamepad), otherwise
--    auto-aim at the nearest enemy in range, else the move direction.
--  * Skills (right mouse, Q, E, R / face buttons) and dash (Space / left
--    bumper), plus ClientState.castRequested / dashRequested from the HUD.
--    Client pre-checks only avoid pointless remotes; the server decides.
-- Publishes the predicted position and aim through World/LocalPlayer.

local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local StarterGui = game:GetService("StarterGui")
local UserInputService = game:GetService("UserInputService")

local Classes = require(ReplicatedStorage.Shared.Data.Classes)
local Config = require(ReplicatedStorage.Shared.Config)
local Interp = require(ReplicatedStorage.Shared.Logic.Interp)
local Protocol = require(ReplicatedStorage.Shared.Net.Protocol)
local Remotes = require(ReplicatedStorage.Shared.Net.Remotes)
local SimTypes = require(ReplicatedStorage.Shared.Sim.SimTypes)
local Skills = require(ReplicatedStorage.Shared.Data.Skills)
local Types = require(ReplicatedStorage.Shared.Types)

local ClientState = require(script.Parent.Parent.ClientState)
local LocalPlayer = require(script.Parent.Parent.World.LocalPlayer)
local Plane = require(script.Parent.Parent.World.Plane)
local Thumbstick = require(script.Parent.Parent.Input.Thumbstick)

type RunState = Protocol.RunState
type ProfileSync = Protocol.ProfileSync
type Snapshot = SimTypes.Snapshot
type SnapshotPlayer = SimTypes.SnapshotPlayer
type SimEvent = SimTypes.SimEvent
type AimMode = "Mouse" | "Stick" | "Auto"

local TUNING = table.freeze({
	RENDER_STEP = "ShardfallInput",
	STICK_DEADZONE = 0.2,
	AIM_DEADZONE = 0.35,
	SNAP_DEGREES = 10, -- analog moves snap to the 8 directions within this angle
	CHILL_SLOW = 0.5, -- conservative: the snapshot only says "chilled", not how much
	DASH_TIME = 0.15, -- seconds the predicted dash takes
	DASH_PENDING_WINDOW = 0.4, -- dashes this recent are not yet in the snapshot's charges
	DASH_LOCKOUT = 0.2,
	CAST_LOCKOUT = 0.3, -- per slot, until the snapshot shows the cooldown
	COOLDOWN_EPSILON = 0.05,
	CORRECTION_SNAP = 6, -- studs; bigger corrections snap instead of easing
	CORRECTION_EASE_RATE = 12,
	SEND_EPSILON = 0.02, -- studs / aim change worth a report
	HEARTBEAT = 0.5, -- seconds between reports when nothing changed
	AUTO_AIM_RANGE = Config.BASIC_ATTACK_RANGE,
	MOUSE_MIN_DIST = 0.05,
	MENU_CLOSE_GRACE = 0.2, -- presses this soon after a menu closed belong to the menu
	CORE_GUI_RETRIES = 10,
	CORE_GUI_RETRY_DELAY = 0.5,
	REMOTE_RETRY_START = 2, -- seconds, doubled per failed attempt
	REMOTE_RETRY_MAX = 30,
})

-- CoreGui pieces that make no sense without a character (Chat stays).
local CORE_GUI_OFF: { Enum.CoreGuiType } =
	{ Enum.CoreGuiType.PlayerList, Enum.CoreGuiType.Backpack, Enum.CoreGuiType.Health }

-- Gamepad buttons we act on even when the engine marked them processed
-- (the default ControlModule may sink ButtonA for jumping), as long as no
-- GUI object is selected for gamepad navigation.
local GAMEPAD_ACTION_KEYS: { [Enum.KeyCode]: boolean } = {
	[Enum.KeyCode.ButtonA] = true,
	[Enum.KeyCode.ButtonB] = true,
	[Enum.KeyCode.ButtonX] = true,
	[Enum.KeyCode.ButtonY] = true,
	[Enum.KeyCode.ButtonL1] = true,
}

local SKILL_KEYS: { [Enum.KeyCode]: number } = {
	[Enum.KeyCode.Q] = 2,
	[Enum.KeyCode.E] = 3,
	[Enum.KeyCode.R] = 4,
	[Enum.KeyCode.ButtonX] = 1,
	[Enum.KeyCode.ButtonY] = 2,
	[Enum.KeyCode.ButtonB] = 3,
	[Enum.KeyCode.ButtonA] = 4,
}
local DASH_KEYS: { [Enum.KeyCode]: boolean } = {
	[Enum.KeyCode.Space] = true,
	[Enum.KeyCode.ButtonL1] = true,
}

local InputController = {}

local inputRemote: UnreliableRemoteEvent? = nil
local castRemote: RemoteEvent? = nil
local dashRemote: RemoteEvent? = nil

local running = false
local localSnap: SnapshotPlayer? = nil
local aimMode: AimMode = "Mouse"
local stick1X, stick1Y = 0, 0
local stick2X, stick2Y = 0, 0
local held: { [number]: boolean } = {}
local lockUntil: { [number]: number } = {}
local dashTimes: { number } = {}
local dashLockUntil = 0
local dashLeft = 0
local dashSpeed = 0
local sendAccum = 0
local lastSentX, lastSentY, lastSentAimX, lastSentAimY = math.huge, math.huge, 0, 0
local lastSentAt = 0
local menuClosedAt = -math.huge
local aimEnemies: { SimTypes.SnapshotEnemy } = {}

-- Auto-aim ignores sleeping packs (and anything not alive).
local function skipEnemy(index: number): boolean
	local e = aimEnemies[index]
	return e == nil or e.dormant or e.health <= 0
end

----------------------------------------------------------------------
-- Profile / snapshot helpers
----------------------------------------------------------------------

local function sync(): ProfileSync?
	return ClientState.profileSync :: ProfileSync?
end

local function character(): Types.CharacterData?
	local s = sync()
	if s == nil or s.profile == nil then
		return nil
	end
	return s.profile.characters[s.profile.activeCharacter]
end

local function moveSpeedPct(): number
	local s = sync()
	return if s and s.stats then s.stats.MoveSpeedPct or 0 else 0
end

local function isDead(): boolean
	local sp = localSnap
	return LocalPlayer.dead or (sp ~= nil and sp.dead)
end

local function isFrozen(): boolean
	local sp = localSnap
	return sp ~= nil and sp.frozen
end

local function canAct(): boolean
	return running
		and LocalPlayer.hasPosition
		and not ClientState.menuOpen
		and not isDead()
		and not isFrozen()
end

local function typing(): boolean
	return UserInputService:GetFocusedTextBox() ~= nil
end

----------------------------------------------------------------------
-- Position
----------------------------------------------------------------------

-- Adopts a server position. Small differences are eased on screen.
local function adopt(x: number, y: number, snap: boolean)
	if LocalPlayer.hasPosition and not snap then
		local drawnX = LocalPlayer.x + LocalPlayer.offsetX
		local drawnY = LocalPlayer.y + LocalPlayer.offsetY
		local dx, dy = drawnX - x, drawnY - y
		if dx * dx + dy * dy <= TUNING.CORRECTION_SNAP * TUNING.CORRECTION_SNAP then
			LocalPlayer.offsetX, LocalPlayer.offsetY = dx, dy
		else
			LocalPlayer.offsetX, LocalPlayer.offsetY = 0, 0
		end
	else
		LocalPlayer.offsetX, LocalPlayer.offsetY = 0, 0
	end
	LocalPlayer.x, LocalPlayer.y = x, y
	LocalPlayer.hasPosition = true
	dashLeft = 0
	lastSentX, lastSentY = math.huge, math.huge -- report again soon
end

local function resetLocal()
	LocalPlayer.hasPosition = false
	LocalPlayer.dead = false
	LocalPlayer.offsetX, LocalPlayer.offsetY = 0, 0
	LocalPlayer.moveX, LocalPlayer.moveY = 0, 0
	localSnap = nil
	dashLeft = 0
	table.clear(held)
	table.clear(lockUntil)
	table.clear(dashTimes)
end

----------------------------------------------------------------------
-- Move vector and aim
----------------------------------------------------------------------

local function key(code: Enum.KeyCode): number
	return if UserInputService:IsKeyDown(code) then 1 else 0
end

local function moveVector(): (number, number)
	if ClientState.menuOpen then
		return 0, 0
	end
	if Thumbstick.active() then
		local x, y = Thumbstick.vector()
		return Interp.snapDirection(x, y, TUNING.SNAP_DEGREES)
	end
	local sx, sy = Interp.deadzone(stick1X, stick1Y, TUNING.STICK_DEADZONE)
	if sx ~= 0 or sy ~= 0 then
		return Interp.snapDirection(sx, sy, TUNING.SNAP_DEGREES)
	end
	if typing() then
		return 0, 0
	end
	return Interp.keyVector(
		math.max(key(Enum.KeyCode.D), key(Enum.KeyCode.Right)),
		math.max(key(Enum.KeyCode.A), key(Enum.KeyCode.Left)),
		math.max(key(Enum.KeyCode.W), key(Enum.KeyCode.Up)),
		math.max(key(Enum.KeyCode.S), key(Enum.KeyCode.Down))
	)
end

-- Aim direction for an action with `range`; the third value is the
-- distance to the aimed point (mouse) or auto-aim target, else nil.
local function computeAim(range: number): (number, number, number?)
	local px, py = LocalPlayer.x, LocalPlayer.y
	if aimMode == "Mouse" then
		local camera = workspace.CurrentCamera
		if camera then
			local m = UserInputService:GetMouseLocation()
			local gx, gy = Plane.fromViewport(camera, m.X, m.Y)
			if gx and gy then
				local dx, dy = gx - px, gy - py
				local d = math.sqrt(dx * dx + dy * dy)
				if d > TUNING.MOUSE_MIN_DIST then
					return dx / d, dy / d, d
				end
			end
		end
	elseif aimMode == "Stick" then
		local sx, sy = Interp.deadzone(stick2X, stick2Y, TUNING.AIM_DEADZONE)
		if sx ~= 0 or sy ~= 0 then
			local ax, ay = Interp.normalize(sx, sy, LocalPlayer.aimX, LocalPlayer.aimY)
			return ax, ay, nil
		end
	end
	-- Auto-aim: nearest enemy in range, else the move direction.
	local snap = ClientState.snapshot :: Snapshot?
	if snap then
		local enemies = snap.enemies
		aimEnemies = enemies
		local index = Interp.nearest(px, py, enemies :: any, range, skipEnemy)
		if index then
			local e = enemies[index]
			local dx, dy = e.x - px, e.y - py
			local d = math.sqrt(dx * dx + dy * dy)
			local ax, ay = Interp.normalize(dx, dy, LocalPlayer.aimX, LocalPlayer.aimY)
			return ax, ay, d
		end
	end
	local ax, ay =
		Interp.normalize(LocalPlayer.moveX, LocalPlayer.moveY, LocalPlayer.aimX, LocalPlayer.aimY)
	return ax, ay, nil
end

----------------------------------------------------------------------
-- Actions
----------------------------------------------------------------------

local function predictDash(dirX: number, dirY: number, distance: number)
	LocalPlayer.dashSerial += 1
	LocalPlayer.dashFromX, LocalPlayer.dashFromY = LocalPlayer.x, LocalPlayer.y
	LocalPlayer.dashDirX, LocalPlayer.dashDirY = dirX, dirY
	LocalPlayer.dashDistance = distance
	dashLeft = distance
	dashSpeed = distance / TUNING.DASH_TIME
	table.insert(dashTimes, os.clock())
end

local function pendingDashes(now: number): number
	local i = 1
	while i <= #dashTimes do
		if now - dashTimes[i] > TUNING.DASH_PENDING_WINDOW then
			table.remove(dashTimes, i)
		else
			i += 1
		end
	end
	return #dashTimes
end

local function tryDash()
	local remote = dashRemote
	if remote == nil or not canAct() then
		return
	end
	local now = os.clock()
	if now < dashLockUntil or dashLeft > 0 then
		return
	end
	local sp = localSnap
	local charges = if sp then sp.dashCharges else 1
	if charges - pendingDashes(now) < 1 then
		return
	end
	local ch = character()
	local class = if ch then Classes[ch.class] else nil
	local def = if class then Skills[class.dashSkill] else nil
	if def == nil then
		return
	end
	local dx, dy = LocalPlayer.moveX, LocalPlayer.moveY
	if dx * dx + dy * dy < 0.01 then
		dx, dy = LocalPlayer.aimX, LocalPlayer.aimY
	end
	dx, dy = Interp.normalize(dx, dy, 1, 0)
	remote:FireServer(dx, dy)
	dashLockUntil = now + TUNING.DASH_LOCKOUT
	predictDash(dx, dy, def.range)
end

local function tryCast(slot: number)
	local remote = castRemote
	if remote == nil or not canAct() then
		return
	end
	local now = os.clock()
	if now < (lockUntil[slot] or 0) then
		return
	end
	local ch = character()
	if ch == nil or ch.level < (Config.SKILL_SLOT_LEVELS[slot] or 1) then
		return
	end
	local loadout = ch.skills[slot]
	if loadout == nil or loadout.skill == "" then
		return
	end
	local def = Skills[loadout.skill]
	if def == nil then
		return
	end
	local sp = localSnap
	if sp then
		if (sp.cooldowns[slot] or 0) > TUNING.COOLDOWN_EPSILON or sp.mana < def.manaCost then
			return
		end
	end
	local range = if def.range > 0 then def.range else TUNING.AUTO_AIM_RANGE
	local ax, ay, dist = computeAim(range)
	local targetDist: number? = nil
	if def.delivery == "GroundArea" and dist then
		targetDist = math.clamp(dist, 0, def.range)
	end
	remote:FireServer(slot, ax, ay, targetDist)
	lockUntil[slot] = now + TUNING.CAST_LOCKOUT
	LocalPlayer.aimX, LocalPlayer.aimY = ax, ay
	if def.delivery == "Dash" then
		predictDash(ax, ay, def.range)
	end
end

----------------------------------------------------------------------
-- Frame
----------------------------------------------------------------------

local function step(dt: number)
	dt = math.min(dt, 0.1)
	if not (running and LocalPlayer.hasPosition) then
		LocalPlayer.moveX, LocalPlayer.moveY = 0, 0
		return
	end
	local width, depth = LocalPlayer.arenaWidth, LocalPlayer.arenaDepth

	local blocked = ClientState.menuOpen or isDead() or isFrozen()
	local mx, my = 0, 0
	if not blocked then
		mx, my = moveVector()
	end
	LocalPlayer.moveX, LocalPlayer.moveY = mx, my
	local sp = localSnap
	local speed = Interp.moveSpeed(
		Config.BASE_MOVE_SPEED,
		moveSpeedPct(),
		TUNING.CHILL_SLOW,
		sp ~= nil and sp.chilled,
		blocked
	)
	local x, y = Interp.moveStep(LocalPlayer.x, LocalPlayer.y, mx, my, speed, dt, width, depth)

	if dashLeft > 0 then
		if blocked then
			dashLeft = 0
		else
			local d = math.min(dashLeft, dashSpeed * dt)
			dashLeft -= d
			x = math.clamp(x + LocalPlayer.dashDirX * d, 0, width)
			y = math.clamp(y + LocalPlayer.dashDirY * d, 0, depth)
		end
	end
	LocalPlayer.x, LocalPlayer.y = x, y
	LocalPlayer.offsetX = Interp.approach(LocalPlayer.offsetX, 0, TUNING.CORRECTION_EASE_RATE, dt)
	LocalPlayer.offsetY = Interp.approach(LocalPlayer.offsetY, 0, TUNING.CORRECTION_EASE_RATE, dt)

	-- Aim (for facing and the Input report).
	if not blocked then
		local ax, ay = computeAim(TUNING.AUTO_AIM_RANGE)
		LocalPlayer.aimX, LocalPlayer.aimY = ax, ay
		for slot, isHeld in held do
			if isHeld then
				tryCast(slot)
			end
		end
	end

	-- Report at INPUT_HZ. Paused while the dash plays so the reliable Dash
	-- remote (which grants the server-side allowance) arrives first.
	local interval = 1 / Config.INPUT_HZ
	sendAccum = math.min(sendAccum + dt, interval * 2)
	local remote = inputRemote
	if sendAccum >= interval and remote and dashLeft <= 0 then
		sendAccum -= interval
		local now = os.clock()
		local eps = TUNING.SEND_EPSILON
		if
			math.abs(x - lastSentX) > eps
			or math.abs(y - lastSentY) > eps
			or math.abs(LocalPlayer.aimX - lastSentAimX) > eps
			or math.abs(LocalPlayer.aimY - lastSentAimY) > eps
			or now - lastSentAt > TUNING.HEARTBEAT
		then
			remote:FireServer(x, y, LocalPlayer.aimX, LocalPlayer.aimY)
			lastSentX, lastSentY = x, y
			lastSentAimX, lastSentAimY = LocalPlayer.aimX, LocalPlayer.aimY
			lastSentAt = now
		end
	end
end

----------------------------------------------------------------------
-- State listeners
----------------------------------------------------------------------

local function onRunState(state: RunState)
	local wasRunning = running
	running = state.phase == "Running"
	if running then
		if state.width > 0 then
			LocalPlayer.arenaWidth, LocalPlayer.arenaDepth = state.width, state.depth
		end
	elseif wasRunning then
		resetLocal()
	end
	Thumbstick.setEnabled(running and not ClientState.menuOpen)
end

local function onSnapshot(snap: Snapshot)
	local me = ClientState.localPlayerId
	local found: SnapshotPlayer? = nil
	for _, p in snap.players do
		if p.id == me then
			found = p
			break
		end
	end
	localSnap = found
	if found and running and not LocalPlayer.hasPosition then
		adopt(found.x, found.y, true)
	end
end

local function onEvent(ev: SimEvent)
	local me = ClientState.localPlayerId
	if ev.kind == "Correction" then
		adopt(ev.x, ev.y, false)
	elseif ev.kind == "ArenaChanged" then
		LocalPlayer.arenaWidth, LocalPlayer.arenaDepth = ev.width, ev.depth
		LocalPlayer.hasPosition = false -- the server's Correction follows
		dashLeft = 0
	elseif ev.kind == "PlayerRevived" then
		if ev.player == me then
			LocalPlayer.dead = false
			adopt(ev.x, ev.y, true)
		end
	elseif ev.kind == "PlayerDied" then
		if ev.player == me then
			LocalPlayer.dead = true
			dashLeft = 0
		end
	end
end

local function aimModeFor(inputType: Enum.UserInputType): AimMode?
	if inputType == Enum.UserInputType.Touch then
		return "Auto"
	elseif string.sub(inputType.Name, 1, 7) == "Gamepad" then
		return "Stick"
	elseif
		inputType == Enum.UserInputType.MouseMovement
		or inputType == Enum.UserInputType.MouseButton1
		or inputType == Enum.UserInputType.MouseButton2
		or inputType == Enum.UserInputType.MouseWheel
		or inputType == Enum.UserInputType.Keyboard
	then
		return "Mouse"
	end
	return nil
end

local function onInputBegan(input: InputObject, processed: boolean)
	if processed then
		local sunkGamepadKey = GAMEPAD_ACTION_KEYS[input.KeyCode] == true
			and GuiService.SelectedObject == nil
		if not sunkGamepadKey then
			return
		end
	end
	-- Presses while a menu is open, or the press that closed it, never cast;
	-- a key already down when the menu closed needs a fresh press.
	if not canAct() or os.clock() - menuClosedAt < TUNING.MENU_CLOSE_GRACE then
		return
	end
	local slot: number? = nil
	if input.UserInputType == Enum.UserInputType.MouseButton2 then
		slot = 1
	else
		slot = SKILL_KEYS[input.KeyCode]
	end
	if slot then
		held[slot] = true
		tryCast(slot)
	elseif DASH_KEYS[input.KeyCode] then
		tryDash()
	end
end

local function onInputEnded(input: InputObject)
	if input.UserInputType == Enum.UserInputType.MouseButton2 then
		held[1] = nil
	else
		local slot = SKILL_KEYS[input.KeyCode]
		if slot then
			held[slot] = nil
		end
	end
	if input.KeyCode == Enum.KeyCode.Thumbstick1 then
		stick1X, stick1Y = 0, 0
	elseif input.KeyCode == Enum.KeyCode.Thumbstick2 then
		stick2X, stick2Y = 0, 0
	end
end

local function onInputChanged(input: InputObject)
	if input.KeyCode == Enum.KeyCode.Thumbstick1 then
		stick1X, stick1Y = input.Position.X, input.Position.Y
	elseif input.KeyCode == Enum.KeyCode.Thumbstick2 then
		stick2X, stick2Y = input.Position.X, input.Position.Y
	end
end

----------------------------------------------------------------------
-- Lifecycle
----------------------------------------------------------------------

-- Remotes.get errors after its 15 s timeout: keep retrying with backoff.
local function getRemote(name: Remotes.RemoteName): Instance
	local backoff = TUNING.REMOTE_RETRY_START
	while true do
		local ok, result = pcall(Remotes.get, name)
		if ok then
			return result :: Instance
		end
		warn(`[Shardfall] remote {name} not available yet, retrying in {backoff}s: {result}`)
		task.wait(backoff)
		backoff = math.min(backoff * 2, TUNING.REMOTE_RETRY_MAX)
	end
end

-- There is no character: turn off the Roblox defaults that assume one.
local function disableCharacterDefaults()
	pcall(function()
		GuiService.TouchControlsEnabled = false
	end)
	-- CoreGui may not be registered yet right after join: retry briefly.
	task.spawn(function()
		for _ = 1, TUNING.CORE_GUI_RETRIES do
			local ok = pcall(function()
				for _, coreType in CORE_GUI_OFF do
					StarterGui:SetCoreGuiEnabled(coreType, false)
				end
			end)
			if ok then
				return
			end
			task.wait(TUNING.CORE_GUI_RETRY_DELAY)
		end
	end)
	-- The default ControlModule binds the left stick and ButtonA (jump).
	task.spawn(function()
		pcall(function()
			local playerScripts = Players.LocalPlayer:WaitForChild("PlayerScripts", 10)
			local module = playerScripts and playerScripts:WaitForChild("PlayerModule", 10)
			if module and module:IsA("ModuleScript") then
				local playerModule = (require :: any)(module)
				playerModule:GetControls():Disable()
			end
		end)
	end)
end

function InputController.init()
	disableCharacterDefaults()
	Thumbstick.init()
	Thumbstick.setEnabled(false)
	local fallback: AimMode = "Mouse"
	if UserInputService.TouchEnabled and not UserInputService.MouseEnabled then
		fallback = "Auto"
	end
	aimMode = aimModeFor(UserInputService:GetLastInputType()) or fallback
end

function InputController.start()
	UserInputService.InputBegan:Connect(onInputBegan)
	UserInputService.InputEnded:Connect(function(input: InputObject)
		onInputEnded(input)
	end)
	UserInputService.InputChanged:Connect(function(input: InputObject)
		onInputChanged(input)
	end)
	UserInputService.LastInputTypeChanged:Connect(function(inputType: Enum.UserInputType)
		local mode = aimModeFor(inputType)
		if mode then
			aimMode = mode
		end
	end)
	UserInputService.GamepadDisconnected:Connect(function()
		stick1X, stick1Y, stick2X, stick2Y = 0, 0, 0, 0
	end)
	UserInputService.WindowFocusReleased:Connect(function()
		table.clear(held)
	end)

	ClientState.runStateChanged:connect(function(state: RunState)
		onRunState(state)
	end)
	ClientState.snapshotReceived:connect(function(snap: Snapshot)
		onSnapshot(snap)
	end)
	ClientState.simEvent:connect(function(ev: SimEvent)
		onEvent(ev)
	end)
	ClientState.castRequested:connect(function(slot: number)
		if type(slot) == "number" then
			tryCast(slot)
		end
	end)
	ClientState.dashRequested:connect(function()
		tryDash()
	end)
	ClientState.menuOpenChanged:connect(function(open: boolean)
		table.clear(held)
		if not open then
			menuClosedAt = os.clock()
		end
		Thumbstick.setEnabled(running and not open)
	end)

	local runState = ClientState.runState :: RunState?
	if runState then
		onRunState(runState)
	end
	local snap = ClientState.snapshot :: Snapshot?
	if snap then
		onSnapshot(snap)
	end

	RunService:BindToRenderStep(TUNING.RENDER_STEP, Enum.RenderPriority.Input.Value, step)

	-- Last: these may yield until the server has created the remotes.
	inputRemote = getRemote("Input") :: UnreliableRemoteEvent
	castRemote = getRemote("CastSkill") :: RemoteEvent
	dashRemote = getRemote("Dash") :: RemoteEvent
end

return InputController
