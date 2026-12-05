--!strict
-- Dynamic on-screen movement stick for touch devices. A touch that starts
-- in the lower-left part of the screen (and not on a GUI button) places the
-- stick under the thumb; dragging past the rim drags the base along.
-- Independent of the default PlayerModule (there is no character).

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Interp = require(ReplicatedStorage.Shared.Logic.Interp)

local TUNING = table.freeze({
	ZONE_MAX_X = 0.45, -- share of the screen width where a stick may start
	ZONE_MIN_Y = 0.3, -- share of the screen height below which it may start
	RADIUS_SHARE = 0.12, -- of the short screen side
	RADIUS_MIN = 48, -- px
	RADIUS_MAX = 90,
	KNOB_SHARE = 0.45, -- knob diameter / base diameter
	DEADZONE = 0.12,
	BASE_TRANSPARENCY = 0.55,
	KNOB_TRANSPARENCY = 0.2,
	DISPLAY_ORDER = 2,
})

local Thumbstick = {}

local gui: ScreenGui? = nil
local base: Frame? = nil
local knob: Frame? = nil
local enabled = false
local activeTouch: InputObject? = nil
local centerX, centerY = 0, 0
local radius = 64
local vecX, vecY = 0, 0
local connections: { RBXScriptConnection } = {}

local function circle(name: string, color: Color3, transparency: number): Frame
	local frame = Instance.new("Frame")
	frame.Name = name
	frame.AnchorPoint = Vector2.new(0.5, 0.5)
	frame.BackgroundColor3 = color
	frame.BackgroundTransparency = transparency
	frame.BorderSizePixel = 0
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0.5, 0)
	corner.Parent = frame
	return frame
end

local function reset()
	activeTouch = nil
	vecX, vecY = 0, 0
	if base then
		base.Visible = false
	end
end

local function layout(px: number, py: number, kx: number, ky: number)
	local b, k = base, knob
	if b == nil or k == nil then
		return
	end
	b.Size = UDim2.fromOffset(radius * 2, radius * 2)
	b.Position = UDim2.fromOffset(px, py)
	local kd = radius * 2 * TUNING.KNOB_SHARE
	k.Size = UDim2.fromOffset(kd, kd)
	-- Knob position is relative to the base's top-left corner.
	k.Position = UDim2.fromOffset(radius + kx, radius + ky)
	b.Visible = true
end

local function screenSize(): Vector2
	local camera = workspace.CurrentCamera
	return if camera then camera.ViewportSize else Vector2.new(1280, 720)
end

local function onStarted(input: InputObject, processed: boolean)
	if processed or not enabled or activeTouch ~= nil then
		return
	end
	local size = screenSize()
	local p = input.Position
	if p.X > size.X * TUNING.ZONE_MAX_X or p.Y < size.Y * TUNING.ZONE_MIN_Y then
		return
	end
	radius = math.clamp(
		math.min(size.X, size.Y) * TUNING.RADIUS_SHARE,
		TUNING.RADIUS_MIN,
		TUNING.RADIUS_MAX
	)
	activeTouch = input
	centerX, centerY = p.X, p.Y
	vecX, vecY = 0, 0
	layout(centerX, centerY, 0, 0)
end

local function onMoved(input: InputObject)
	if input ~= activeTouch then
		return
	end
	local p = input.Position
	local dx, dy = p.X - centerX, p.Y - centerY
	local d = math.sqrt(dx * dx + dy * dy)
	if d > radius then
		-- Drag the base so the thumb stays on the rim.
		centerX += dx / d * (d - radius)
		centerY += dy / d * (d - radius)
		dx, dy = p.X - centerX, p.Y - centerY
	end
	-- Screen y grows downwards; game y (depth) grows up the screen.
	vecX, vecY = Interp.deadzone(dx / radius, -dy / radius, TUNING.DEADZONE)
	layout(centerX, centerY, dx, dy)
end

local function onEnded(input: InputObject)
	if input == activeTouch then
		reset()
	end
end

function Thumbstick.init()
	local playerGui = Players.LocalPlayer:WaitForChild("PlayerGui")
	local screen = Instance.new("ScreenGui")
	screen.Name = "ShardfallThumbstick"
	screen.ResetOnSpawn = false
	-- Touch InputObject positions exclude the top-bar inset, like this GUI.
	screen.IgnoreGuiInset = false
	screen.DisplayOrder = TUNING.DISPLAY_ORDER
	screen.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	local b = circle("Base", Color3.fromRGB(20, 22, 40), TUNING.BASE_TRANSPARENCY)
	b.Visible = false
	local k = circle("Knob", Color3.fromRGB(200, 230, 255), TUNING.KNOB_TRANSPARENCY)
	k.Parent = b
	b.Parent = screen
	screen.Parent = playerGui
	gui, base, knob = screen, b, k

	table.insert(connections, UserInputService.TouchStarted:Connect(onStarted))
	table.insert(
		connections,
		UserInputService.TouchMoved:Connect(function(input: InputObject)
			onMoved(input)
		end)
	)
	table.insert(
		connections,
		UserInputService.TouchEnded:Connect(function(input: InputObject)
			onEnded(input)
		end)
	)
end

-- Active only while playing on a touch screen.
function Thumbstick.setEnabled(on: boolean)
	on = on and UserInputService.TouchEnabled
	if on == enabled then
		return
	end
	enabled = on
	if not on then
		reset()
	end
	local screen = gui
	if screen then
		screen.Enabled = on
	end
end

-- Current stick vector (magnitude 0..1, y = up the screen = farther).
function Thumbstick.vector(): (number, number)
	return vecX, vecY
end

function Thumbstick.active(): boolean
	return activeTouch ~= nil
end

function Thumbstick.destroy()
	for _, c in connections do
		c:Disconnect()
	end
	table.clear(connections)
	if gui then
		gui:Destroy()
		gui = nil
	end
end

return Thumbstick
