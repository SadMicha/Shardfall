--!strict
-- Pure maths of the client renderer and movement prediction (runs under
-- Lune): interpolation, clock sync, projectile extrapolation, predicted
-- movement and stick handling. Plain numbers only.

local Interp = {}

function Interp.lerp(a: number, b: number, t: number): number
	return a + (b - a) * t
end

-- Interpolation factor of time `t` between samples at t0 and t1, clamped to
-- 0..1 + maxExtrapolate (fraction of the interval allowed past t1).
function Interp.alpha(t0: number, t1: number, t: number, maxExtrapolate: number?): number
	if t1 <= t0 then
		return 1
	end
	return math.clamp((t - t0) / (t1 - t0), 0, 1 + (maxExtrapolate or 0))
end

-- Fraction to move towards a target this frame for exponential smoothing
-- with `rate` (1/s); frame-rate independent.
function Interp.smoothing(rate: number, dt: number): number
	return 1 - math.exp(-rate * dt)
end

function Interp.approach(current: number, target: number, rate: number, dt: number): number
	return current + (target - current) * Interp.smoothing(rate, dt)
end

-- Clock sync for snapshot interpolation. `sample` = local receive time minus
-- server time of a snapshot. The offset follows the smallest sample at once
-- (the least delayed packet) and drifts up slowly by `upBlend` so a lagging
-- server clock is followed too.
function Interp.syncOffset(current: number?, sample: number, upBlend: number): number
	if current == nil or sample < current then
		return sample
	end
	return current + (sample - current) * upBlend
end

-- Position of a straight projectile `elapsed` seconds after it left (x, y)
-- along unit (dx, dy). Returns x, y and whether it reached `range`.
function Interp.projectile(
	x: number,
	y: number,
	dx: number,
	dy: number,
	speed: number,
	range: number,
	elapsed: number
): (number, number, boolean)
	local travelled = math.max(0, speed * elapsed)
	local done = travelled >= range
	if done then
		travelled = range
	end
	return x + dx * travelled, y + dy * travelled, done
end

-- Splits the offset of point (px, py) from (x0, y0) into the part along unit
-- (dx, dy) and the unsigned distance across it.
function Interp.lateral(
	x0: number,
	y0: number,
	dx: number,
	dy: number,
	px: number,
	py: number
): (number, number)
	local ox, oy = px - x0, py - y0
	local along = ox * dx + oy * dy
	local across = math.abs(ox * dy - oy * dx)
	return along, across
end

-- Unit vector, or (fallbackX, fallbackY) for a zero vector.
function Interp.normalize(
	x: number,
	y: number,
	fallbackX: number,
	fallbackY: number
): (number, number)
	local m = math.sqrt(x * x + y * y)
	if m < 1e-6 then
		return fallbackX, fallbackY
	end
	return x / m, y / m
end

-- Move vector from digital keys (1 = held): diagonals normalised.
function Interp.keyVector(right: number, left: number, up: number, down: number): (number, number)
	local x, y = right - left, up - down
	if x ~= 0 and y ~= 0 then
		local inv = 1 / math.sqrt(2)
		return x * inv, y * inv
	end
	return x, y
end

-- Radial dead zone for an analog stick: magnitudes below `deadzone` give
-- zero, the rest is rescaled to 0..1 (never above 1).
function Interp.deadzone(x: number, y: number, deadzone: number): (number, number)
	local m = math.sqrt(x * x + y * y)
	if m <= deadzone then
		return 0, 0
	end
	local scaled = math.min(1, (m - deadzone) / (1 - deadzone))
	return x / m * scaled, y / m * scaled
end

-- Snaps a direction onto the nearest of the 8 compass directions when it is
-- within `snapDegrees` of it (keeps the magnitude): an 8-direction feel that
-- still allows free analog angles.
function Interp.snapDirection(x: number, y: number, snapDegrees: number): (number, number)
	local m = math.sqrt(x * x + y * y)
	if m < 1e-6 then
		return 0, 0
	end
	local angle = math.atan2(y, x)
	local step = math.pi / 4
	local nearest = math.floor(angle / step + 0.5) * step
	if math.abs(angle - nearest) <= math.rad(snapDegrees) then
		return math.cos(nearest) * m, math.sin(nearest) * m
	end
	return x, y
end

-- One step of predicted movement: (mx, my) is the move intent (magnitude
-- <= 1), clamped into the arena 0..width x 0..depth.
function Interp.moveStep(
	x: number,
	y: number,
	mx: number,
	my: number,
	speed: number,
	dt: number,
	width: number,
	depth: number
): (number, number)
	local m = math.sqrt(mx * mx + my * my)
	if m > 1 then
		mx, my = mx / m, my / m
	end
	return math.clamp(x + mx * speed * dt, 0, width), math.clamp(y + my * speed * dt, 0, depth)
end

-- Predicted movement speed: base * (1 + MoveSpeedPct / 100), slowed while
-- chilled, zero while it cannot move.
function Interp.moveSpeed(
	base: number,
	moveSpeedPct: number,
	chillSlow: number,
	chilled: boolean,
	blocked: boolean
): number
	if blocked then
		return 0
	end
	local speed = base * math.max(0, 1 + moveSpeedPct / 100)
	if chilled then
		speed *= math.max(0, 1 - chillSlow)
	end
	return speed
end

export type Point = { x: number, y: number }

-- Index of the point in `points` nearest to (px, py) within `range`, skipping
-- those for which `skip(i)` returns true; nil when none.
function Interp.nearest(
	px: number,
	py: number,
	points: { Point },
	range: number,
	skip: ((index: number) -> boolean)?
): number?
	local best: number? = nil
	local bestD2 = range * range
	for i, p in points do
		if skip == nil or not skip(i) then
			local dx, dy = p.x - px, p.y - py
			local d2 = dx * dx + dy * dy
			if d2 <= bestD2 then
				best, bestD2 = i, d2
			end
		end
	end
	return best
end

return table.freeze(Interp)
