--!strict
-- Small shared helpers for the simulation: ids, events, geometry, statuses.

local SimTypes = require("./SimTypes")
local StateTypes = require("./StateTypes")

type State = StateTypes.State

local Core = {}

-- Entity ids wrap at 65535 so they fit the snapshot codec's u16 (an id is
-- only reused after 65535 newer entities, far longer than any entity lives).
function Core.nextId(state: State): number
	state.nextId = state.nextId % 65535 + 1
	return state.nextId
end

function Core.emit(state: State, event: SimTypes.SimEvent)
	table.insert(state.events, event)
end

function Core.isFinite(n: number): boolean
	return n == n and n ~= math.huge and n ~= -math.huge
end

-- Unit vector of (x, y); falls back to (fx, fy) for a zero / invalid vector.
function Core.normalize(x: number, y: number, fx: number, fy: number): (number, number)
	if not (Core.isFinite(x) and Core.isFinite(y)) then
		return fx, fy
	end
	local len = math.sqrt(x * x + y * y)
	if len < 1e-6 then
		return fx, fy
	end
	return x / len, y / len
end

function Core.dist(ax: number, ay: number, bx: number, by: number): number
	local dx, dy = bx - ax, by - ay
	return math.sqrt(dx * dx + dy * dy)
end

function Core.dist2(ax: number, ay: number, bx: number, by: number): number
	local dx, dy = bx - ax, by - ay
	return dx * dx + dy * dy
end

-- Distance from point (px, py) to the segment a -> b, and the segment
-- parameter t (0..1) of the closest point.
function Core.segmentDistance(
	ax: number,
	ay: number,
	bx: number,
	by: number,
	px: number,
	py: number
): (number, number)
	local sx, sy = bx - ax, by - ay
	local len2 = sx * sx + sy * sy
	local t = 0
	if len2 > 1e-9 then
		t = math.clamp(((px - ax) * sx + (py - ay) * sy) / len2, 0, 1)
	end
	local cx, cy = ax + sx * t, ay + sy * t
	return Core.dist(cx, cy, px, py), t
end

-- Rotates a unit vector by `angle` radians.
function Core.rotate(x: number, y: number, angle: number): (number, number)
	local c, s = math.cos(angle), math.sin(angle)
	return x * c - y * s, x * s + y * c
end

function Core.clampToArena(state: State, x: number, y: number): (number, number)
	return math.clamp(x, 0, state.arena.width), math.clamp(y, 0, state.arena.depth)
end

function Core.newStatuses(): StateTypes.StatusSet
	return {
		chill = 0,
		chillMag = 0,
		freeze = 0,
		burn = 0,
		burnDps = 0,
		burnSource = 0,
		poison = 0,
		poisonDps = 0,
		poisonSource = 0,
		shock = 0,
		shockMag = 0,
		dotTimer = 0,
	}
end

function Core.clearStatuses(s: StateTypes.StatusSet)
	s.chill, s.chillMag, s.freeze = 0, 0, 0
	s.burn, s.burnDps, s.burnSource = 0, 0, 0
	s.poison, s.poisonDps, s.poisonSource = 0, 0, 0
	s.shock, s.shockMag, s.dotTimer = 0, 0, 0
end

-- Movement multiplier from chill (frozen is handled by callers).
function Core.slowFactor(s: StateTypes.StatusSet): number
	return if s.chill > 0 then math.max(0, 1 - s.chillMag) else 1
end

-- Integer damage for display and health: rounded, at least 1.
function Core.roundDamage(amount: number): number
	return math.max(1, math.floor(amount + 0.5))
end

return table.freeze(Core)
