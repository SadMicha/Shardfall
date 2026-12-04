--!strict
-- The ONE mapping from game space (x, y) to the workspace. Everything that
-- places something in the world (renderer, camera, mouse aiming) goes
-- through here; the numeric core is shared/Logic/PlaneMath (unit-tested).
--
-- Layout (camera on +Z looking along -Z, see PlaneMath for the formulas):
--   world X = x, world Y = y * DEPTH_SCALE (+ lift for things standing on
--   the ground), world Z = -y * Z_PER_DEPTH for sprites; flat ground
--   markers and the backdrop layers use the fixed Z values in Plane.Z.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local PlaneMath = require(ReplicatedStorage.Shared.Logic.PlaneMath)

local Plane = {}

Plane.DEPTH_SCALE = PlaneMath.DEPTH_SCALE
Plane.Z_PER_DEPTH = PlaneMath.Z_PER_DEPTH
Plane.math = PlaneMath

-- Fixed world Z of the layers. Sprites live in [-depth * Z_PER_DEPTH, 0]
-- (depth <= 40 stays in front of the ground markers).
Plane.Z = table.freeze({
	far = -12, -- far backdrop (parallax)
	back = -4, -- play-area ground panel
	areas = -2.6, -- player ground areas
	telegraphs = -2.4, -- red enemy markers (above areas)
	shadows = -2.0, -- ground shadows
	-- sprites: -y * Z_PER_DEPTH  (-1.6 .. 0)
	fx = 0.6, -- flashes, shards and numbers in front of sprites
	front = 4, -- foreground layer
})

-- Sprite standing at (x, y): its pivot is `lift` studs above the ground
-- point; `zBias` nudges it in front of (positive) / behind its own depth.
function Plane.sprite(x: number, y: number, lift: number, zBias: number?): CFrame
	local wx, wy, wz = PlaneMath.toWorld(x, y)
	return CFrame.new(wx, wy + lift, wz + (zBias or 0))
end

-- Same with a rotation about the view axis (radians).
function Plane.spriteRotated(
	x: number,
	y: number,
	lift: number,
	angle: number,
	zBias: number?
): CFrame
	local wx, wy, wz = PlaneMath.toWorld(x, y)
	return CFrame.new(wx, wy + lift, wz + (zBias or 0)) * CFrame.Angles(0, 0, angle)
end

-- Flat ground marker centred on (x, y) at layer depth `z` (one of Plane.Z).
function Plane.ground(x: number, y: number, z: number): CFrame
	local wx, wy = PlaneMath.toWorld(x, y)
	return CFrame.new(wx, wy, z)
end

function Plane.groundRotated(x: number, y: number, z: number, angle: number): CFrame
	local wx, wy = PlaneMath.toWorld(x, y)
	return CFrame.new(wx, wy, z) * CFrame.Angles(0, 0, angle)
end

-- World position of a sprite point (for effects that keep world coordinates).
function Plane.worldPoint(x: number, y: number, lift: number): (number, number, number)
	local wx, wy, wz = PlaneMath.toWorld(x, y)
	return wx, wy + lift, wz
end

-- World size of the ellipse drawn for a ground circle of `radius`.
function Plane.ellipseSize(radius: number, thickness: number): Vector3
	local w, h = PlaneMath.ellipse(radius)
	return Vector3.new(w, h, thickness)
end

-- Game (x, y) under a viewport point (mouse / touch), or nil.
function Plane.fromViewport(camera: Camera, px: number, py: number): (number?, number?)
	local ray = camera:ViewportPointToRay(px, py)
	local o, d = ray.Origin, ray.Direction
	return PlaneMath.rayToGame(o.X, o.Y, o.Z, d.X, d.Y, d.Z)
end

return table.freeze(Plane)
