--!strict
-- Numeric core of the client's 2D -> workspace mapping (pure; runs under Lune).
-- The Roblox wrapper is client/World/Plane; nothing else hardcodes the layout.
--
-- Game space: x sideways (0..arena width), y = depth band (0..arena depth,
-- bigger y = farther from the viewer). The world is drawn on a flat vertical
-- plane viewed straight on from +Z:
--   world X = x
--   world Y = y * DEPTH_SCALE            (the band looks foreshortened)
--   world Z = -y * Z_PER_DEPTH           (farther things sort behind)
-- A circle of radius r on the ground becomes an ellipse 2r wide and
-- 2r * DEPTH_SCALE tall.

local DEPTH_SCALE = 0.55
local Z_PER_DEPTH = 0.04

local PlaneMath = {}

PlaneMath.DEPTH_SCALE = DEPTH_SCALE
PlaneMath.Z_PER_DEPTH = Z_PER_DEPTH

-- Game (x, y) -> world (X, Y, Z) of the ground point.
function PlaneMath.toWorld(x: number, y: number): (number, number, number)
	return x, y * DEPTH_SCALE, -y * Z_PER_DEPTH
end

-- World (X, Y) of a ground point -> game (x, y).
function PlaneMath.toGame(wx: number, wy: number): (number, number)
	return wx, wy / DEPTH_SCALE
end

-- Intersects a world ray (origin o, direction d) with the slanted ground
-- surface Z = -(Z_PER_DEPTH / DEPTH_SCALE) * Y and returns game (x, y), or
-- nil when the ray is parallel to it or points away.
function PlaneMath.rayToGame(
	ox: number,
	oy: number,
	oz: number,
	dx: number,
	dy: number,
	dz: number
): (number?, number?)
	local k = Z_PER_DEPTH / DEPTH_SCALE
	local denom = dz + k * dy
	if math.abs(denom) < 1e-9 then
		return nil, nil
	end
	local t = -(oz + k * oy) / denom
	if t < 0 then
		return nil, nil
	end
	return ox + t * dx, (oy + t * dy) / DEPTH_SCALE
end

-- World size (width, height) of the ellipse drawn for a ground circle.
function PlaneMath.ellipse(radius: number): (number, number)
	return 2 * radius, 2 * radius * DEPTH_SCALE
end

-- A ground segment from (x, y) along unit (dirX, dirY) for `length` with
-- half-width `halfWidth`, as the rectangle that covers it on screen.
-- Returns the game-space centre (cx, cy), the world length and width of the
-- rectangle, and its rotation about world Z (radians).
function PlaneMath.segment(
	x: number,
	y: number,
	dirX: number,
	dirY: number,
	length: number,
	halfWidth: number
): (number, number, number, number, number)
	local m = math.sqrt(dirX * dirX + dirY * dirY)
	if m < 1e-9 then
		dirX, dirY = 1, 0
	else
		dirX, dirY = dirX / m, dirY / m
	end
	local projected = math.sqrt(dirX * dirX + DEPTH_SCALE * DEPTH_SCALE * dirY * dirY)
	local cx = x + dirX * length / 2
	local cy = y + dirY * length / 2
	local worldLength = length * projected
	local worldWidth = 2 * halfWidth * DEPTH_SCALE / projected
	local angle = math.atan2(DEPTH_SCALE * dirY, dirX)
	return cx, cy, worldLength, worldWidth, angle
end

-- Camera x that follows `target` but keeps the view (half width `halfView`)
-- inside an arena of width `width`; centred when the arena is narrower.
function PlaneMath.clampCamera(target: number, halfView: number, width: number): number
	if width <= 2 * halfView then
		return width / 2
	end
	return math.clamp(target, halfView, width - halfView)
end

-- Camera distance that shows `viewHeight` studs vertically at Z = 0 with a
-- vertical field of view of `fovDegrees`.
function PlaneMath.cameraDistance(viewHeight: number, fovDegrees: number): number
	return viewHeight / 2 / math.tan(math.rad(fovDegrees) / 2)
end

-- Horizontal offset of a parallax layer: factor 0 = moves with the play
-- area, positive = lags behind the camera (far), negative = runs ahead (near).
function PlaneMath.parallax(cameraX: number, anchorX: number, factor: number): number
	return (cameraX - anchorX) * factor
end

return table.freeze(PlaneMath)
