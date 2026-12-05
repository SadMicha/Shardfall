--!strict
-- Arena backdrop: three flat layers (far, play area, foreground) built from
-- a fixed set of Parts that is resized per arena (no Instance churn).
-- Each layer has one `panel` Part meant to take the painted image later
-- (a Decal / Texture on its Front face, which faces the camera); the
-- greybox props on top of it are placeholders that disappear with art.
--
--   far        sky panel + hill silhouettes, scrolls slower (parallax)
--   play       ground band 0..depth with a horizon edge and arena walls
--   foreground dark tufts below the near edge, scrolls faster

local Palette = require(script.Parent.Palette)
local Plane = require(script.Parent.Plane)
local Pool = require(script.Parent.Pool)

local TUNING = table.freeze({
	FAR_PARALLAX = 0.6, -- share of the camera movement the far layer follows
	FRONT_PARALLAX = -0.35, -- negative = runs ahead of the play area
	SKY_HEIGHT = 140,
	SKY_MARGIN = 400, -- extra sky width beyond the arena on each side
	HILLS = 12,
	HILL_MARGIN = 80,
	GROUND_MARGIN = 60, -- ground panel extends past the walls
	GROUND_BELOW = 8, -- studs of ground drawn below the near edge (y = 0)
	EDGE_HEIGHT = 0.5,
	WALL_WIDTH = 1.2,
	DETAILS = 14,
	TUFTS = 16,
	TUFT_MARGIN = 60,
	PANEL_THICKNESS = 0.2,
})

local Backdrop = {}

type Prop = { part: BasePart, baseX: number, y: number, z: number }

local folder: Instance? = nil
local sky: BasePart? = nil
local ground: BasePart? = nil
local groundEdge: BasePart? = nil
local groundFront: BasePart? = nil
local walls: { BasePart } = {}
local hills: { Prop } = {}
local details: { BasePart } = {}
local tufts: { Prop } = {}
local anchorX = 0
local active = false
local playVisible = false

local function newPart(): BasePart
	local part = Pool.blockTemplate()
	part.Parent = folder
	return part
end

function Backdrop.init(parent: Instance)
	local f = Instance.new("Folder")
	f.Name = "Backdrop"
	f.Parent = parent
	folder = f
	sky = newPart()
	ground = newPart()
	groundEdge = newPart()
	groundFront = newPart()
	for i = 1, 2 do
		walls[i] = newPart()
	end
	for i = 1, TUNING.HILLS do
		hills[i] = { part = newPart(), baseX = 0, y = 0, z = Plane.Z.far + 0.5 }
	end
	for i = 1, TUNING.DETAILS do
		details[i] = newPart()
	end
	for i = 1, TUNING.TUFTS do
		tufts[i] = { part = newPart(), baseX = 0, y = 0, z = Plane.Z.front }
	end
end

local function show(
	part: BasePart,
	color: Color3,
	size: Vector3,
	cframe: CFrame,
	transparency: number?
)
	part.Color = color
	part.Size = size
	part.CFrame = cframe
	part.Transparency = transparency or 0
end

local function hide(part: BasePart)
	part.Transparency = 1
end

local function hidePlay()
	for _, part in { ground, groundEdge, groundFront } do
		if part then
			hide(part)
		end
	end
	for _, part in walls do
		hide(part)
	end
	for _, prop in hills do
		hide(prop.part)
	end
	for _, part in details do
		hide(part)
	end
	for _, prop in tufts do
		hide(prop.part)
	end
	playVisible = false
end

-- Dark sky only (menu, or between runs).
function Backdrop.showEmpty(centerX: number, centerY: number)
	hidePlay()
	local s = sky
	if s then
		show(
			s,
			Palette.backdrop.sky,
			Vector3.new(2 * TUNING.SKY_MARGIN, TUNING.SKY_HEIGHT, TUNING.PANEL_THICKNESS),
			CFrame.new(centerX, centerY, Plane.Z.far)
		)
	end
	anchorX = centerX
	active = true
end

-- Builds the three layers for an arena of `width` x `depth` (game studs).
-- `seed` varies the greybox props per arena.
function Backdrop.build(width: number, depth: number, seed: number)
	local S = Plane.DEPTH_SCALE
	local rng = Random.new(seed)
	local bandTop = depth * S
	anchorX = width / 2
	local T = TUNING.PANEL_THICKNESS

	-- Far layer
	local s = sky
	if s then
		show(
			s,
			Palette.backdrop.sky,
			Vector3.new(width + 2 * TUNING.SKY_MARGIN, TUNING.SKY_HEIGHT, T),
			CFrame.new(width / 2, bandTop, Plane.Z.far)
		)
	end
	local span = width + 2 * TUNING.HILL_MARGIN
	for i, prop in hills do
		local w = rng:NextNumber(18, 40)
		local h = rng:NextNumber(6, 16)
		prop.baseX = -TUNING.HILL_MARGIN + (i - 0.5) / #hills * span + rng:NextNumber(-6, 6)
		prop.y = bandTop + h / 2 - 1
		prop.part.Color = if i % 2 == 0
			then Palette.backdrop.farHills
			else Palette.backdrop.farHillsAlt
		prop.part.Size = Vector3.new(w, h, T)
		prop.part.Transparency = 0
	end

	-- Play layer
	local g = ground
	if g then
		local h = bandTop + TUNING.GROUND_BELOW
		show(
			g,
			Palette.backdrop.ground,
			Vector3.new(width + 2 * TUNING.GROUND_MARGIN, h, T),
			CFrame.new(width / 2, bandTop - h / 2, Plane.Z.back)
		)
	end
	local edge = groundEdge
	if edge then
		show(
			edge,
			Palette.backdrop.groundEdge,
			Vector3.new(width + 2 * TUNING.GROUND_MARGIN, TUNING.EDGE_HEIGHT, T),
			CFrame.new(width / 2, bandTop + TUNING.EDGE_HEIGHT / 2, Plane.Z.back + 0.1)
		)
	end
	local front = groundFront
	if front then
		show(
			front,
			Palette.backdrop.groundFront,
			Vector3.new(width + 2 * TUNING.GROUND_MARGIN, TUNING.GROUND_BELOW, T),
			CFrame.new(width / 2, -TUNING.GROUND_BELOW / 2 - 0.3, Plane.Z.back + 0.1)
		)
	end
	for i, wall in walls do
		local x = if i == 1 then -TUNING.WALL_WIDTH / 2 else width + TUNING.WALL_WIDTH / 2
		show(
			wall,
			Palette.backdrop.groundFront,
			Vector3.new(TUNING.WALL_WIDTH, bandTop + TUNING.GROUND_BELOW, T),
			CFrame.new(x, (bandTop - TUNING.GROUND_BELOW) / 2, Plane.Z.back + 0.15)
		)
	end
	for _, part in details do
		local x, y = rng:NextNumber(2, width - 2), rng:NextNumber(1, depth - 1)
		local w = rng:NextNumber(1.5, 5)
		show(
			part,
			Palette.backdrop.groundDetail,
			Vector3.new(w, w * S * 0.35, T),
			CFrame.new(x, y * S, Plane.Z.back + 0.2)
		)
	end

	-- Foreground layer
	local fspan = width + 2 * TUNING.TUFT_MARGIN
	for i, prop in tufts do
		local w = rng:NextNumber(3, 9)
		local h = rng:NextNumber(2.5, 6)
		prop.baseX = -TUNING.TUFT_MARGIN + (i - 0.5) / #tufts * fspan + rng:NextNumber(-4, 4)
		prop.y = -TUNING.GROUND_BELOW + h / 2 - 1
		prop.part.Color = if i % 3 == 0
			then Palette.backdrop.foregroundAlt
			else Palette.backdrop.foreground
		prop.part.Size = Vector3.new(w, h, T)
		prop.part.Transparency = 0
	end

	active = true
	playVisible = true
	Backdrop.update(width / 2)
end

-- Per frame: moves the parallax layers for the camera at `cameraX`.
function Backdrop.update(cameraX: number)
	if not (active and playVisible) then
		return
	end
	local farOffset = Plane.math.parallax(cameraX, anchorX, TUNING.FAR_PARALLAX)
	for _, prop in hills do
		Pool.move(prop.part, CFrame.new(prop.baseX + farOffset, prop.y, prop.z))
	end
	local s = sky
	if s then
		Pool.move(s, CFrame.new(anchorX + farOffset, s.Position.Y, Plane.Z.far))
	end
	local frontOffset = Plane.math.parallax(cameraX, anchorX, TUNING.FRONT_PARALLAX)
	for _, prop in tufts do
		Pool.move(prop.part, CFrame.new(prop.baseX + frontOffset, prop.y, prop.z))
	end
end

-- Layer panels for future art (Decal / Texture on Enum.NormalId.Back).
function Backdrop.panels(): { far: BasePart?, play: BasePart?, front: BasePart? }
	return { far = sky, play = ground, front = groundFront }
end

return Backdrop
