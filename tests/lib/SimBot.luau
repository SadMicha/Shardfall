--!strict
-- A simple scripted player for end-to-end runs: steps out of telegraphs
-- (dashing when walking is too slow), walks into open portals, kites the
-- nearest enemy at range and casts skills off cooldown. Deterministic.

local Config = require("../../src/shared/Config")
local Players = require("../../src/shared/Sim/Players")
local StateTypes = require("../../src/shared/Sim/StateTypes")
local Skills = require("../../src/shared/Data/Skills")
local World = require("../../src/shared/Sim/World")

type World = World.World

local KITE_MIN = 13
local KITE_MAX = 22
local SAFETY = 1.0

local Bot = {}

-- Skill model. `reaction`: seconds a marker must be visible before the bot
-- reacts; `ignoreEvery`: the bot overlooks every n-th marker (0 = none).
export type Skill = { reaction: number, ignoreEvery: number }

Bot.EXPERT = table.freeze({ reaction = 0, ignoreEvery = 0 }) :: Skill
Bot.NOVICE = table.freeze({ reaction = 0.35, ignoreEvery = 3 }) :: Skill

-- Direction out of the most urgent telegraph that would hit (x, y), the
-- distance still to cover and the time left; nil when safe.
local function danger(
	state: StateTypes.State,
	x: number,
	y: number,
	skill: Skill
): (number?, number, number, number)
	local bestTime = math.huge
	local outX, outY, need = 0, 0, 0
	local found = false
	for _, tele in state.telegraphs do
		local seen = tele.duration - tele.timer >= skill.reaction
		local overlooked = skill.ignoreEvery > 0 and tele.id % skill.ignoreEvery == 0
		if not tele.done and seen and not overlooked then
			local reach = tele.radius + Config.PLAYER_RADIUS + SAFETY
			local dx, dy, d
			if tele.shape == "Circle" then
				dx, dy = x - tele.x, y - tele.y
				d = math.sqrt(dx * dx + dy * dy)
			else
				local ex, ey = tele.x + tele.dirX * tele.length, tele.y + tele.dirY * tele.length
				local sx, sy = ex - tele.x, ey - tele.y
				local len2 = sx * sx + sy * sy
				local t = if len2 > 0
					then math.clamp(((x - tele.x) * sx + (y - tele.y) * sy) / len2, 0, 1)
					else 0
				local cx, cy = tele.x + sx * t, tele.y + sy * t
				dx, dy = x - cx, y - cy
				d = math.sqrt(dx * dx + dy * dy)
				if d < 1e-3 then
					dx, dy = -tele.dirY, tele.dirX
				end
			end
			if d < reach and tele.timer < bestTime then
				local len = math.sqrt(dx * dx + dy * dy)
				if len < 1e-3 then
					dx, dy, len = 0, 1, 1
				end
				bestTime = tele.timer
				outX, outY, need = dx / len, dy / len, reach - d
				found = true
			end
		end
	end
	if not found then
		return nil, 0, 0, 0
	end
	return outX, outY, need, bestTime
end

local function nearestEnemy(
	state: StateTypes.State,
	x: number,
	y: number,
	active: boolean
): (StateTypes.EnemyState?, number)
	local best: StateTypes.EnemyState? = nil
	local bestD = math.huge
	for _, e in state.enemies do
		if (e.life == "Active") == active and e.life ~= "Dead" then
			local d = math.sqrt((e.x - x) ^ 2 + (e.y - y) ^ 2)
			if d < bestD then
				best, bestD = e, d
			end
		end
	end
	return best, bestD
end

local function countNear(state: StateTypes.State, x: number, y: number, r: number): number
	local n = 0
	for _, e in state.enemies do
		if e.life == "Active" and (e.x - x) ^ 2 + (e.y - y) ^ 2 <= r * r then
			n += 1
		end
	end
	return n
end

-- One decision; call once per sim step before World:step(dt).
function Bot.act(w: World, id: number, dt: number, skill: Skill?)
	local state = w.state
	local p = state.players[id]
	if p == nil or p.dead then
		return
	end
	local arena = state.arena
	local speed = Players.currentSpeed(p)
	local mx, my = 0, 0
	local aimX, aimY = p.aimX, p.aimY

	local target, dist = nearestEnemy(state, p.x, p.y, true)
	if target then
		local len = math.max(dist, 1e-3)
		aimX, aimY = (target.x - p.x) / len, (target.y - p.y) / len
	end

	local ox, oy, need, timeLeft = danger(state, p.x, p.y, skill or Bot.EXPERT)
	if ox ~= nil then
		mx, my = ox, oy
		if need > speed * timeLeft * 0.9 and p.dash.charges > 0 then
			if w:dash(id, mx, my) then
				local range = Skills[p.classDef.dashSkill].range
				local nx = math.clamp(p.x + mx * range, 0.5, arena.width - 0.5)
				local ny = math.clamp(p.y + my * range, 0.5, arena.depth - 0.5)
				w:setInput(id, nx, ny, aimX, aimY)
				return
			end
		end
	elseif state.portalOpen then
		local dx, dy = state.portalX - p.x, state.portalY - p.y
		local len = math.max(1e-3, math.sqrt(dx * dx + dy * dy))
		mx, my = dx / len, dy / len
	elseif target then
		if dist < KITE_MIN then
			mx, my = -aimX, -aimY
			-- Drift toward the middle of the band so the bot is not cornered.
			my += (arena.depth / 2 - p.y) / arena.depth
			if p.x < 8 then
				mx, my = 0.3, if p.y < arena.depth / 2 then 1 else -1
			end
		elseif dist > KITE_MAX then
			mx, my = aimX, aimY
		end
	else
		local dormant = nearestEnemy(state, p.x, p.y, false)
		if dormant then
			local dx, dy = dormant.x - p.x, dormant.y - p.y
			local len = math.max(1e-3, math.sqrt(dx * dx + dy * dy))
			mx, my = dx / len, dy / len
		else
			mx, my = 1, 0
		end
	end

	-- Skills: Frostbolt at the target, Frost Nova when crowded.
	if target and dist <= 34 then
		w:castSkill(id, 1, aimX, aimY)
	end
	if countNear(state, p.x, p.y, 10) >= 3 then
		w:castSkill(id, 2, aimX, aimY)
	end

	local len = math.sqrt(mx * mx + my * my)
	if len > 1e-3 then
		local step = speed * dt * 0.98
		local nx = math.clamp(p.x + mx / len * step, 0.5, arena.width - 0.5)
		local ny = math.clamp(p.y + my / len * step, 0.5, arena.depth - 0.5)
		w:setInput(id, nx, ny, aimX, aimY)
	else
		w:setInput(id, p.x, p.y, aimX, aimY)
	end
end

return Bot
