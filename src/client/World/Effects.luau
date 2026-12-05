--!strict
-- Short-lived visual effects: pulses (flashes, rings, puffs), shards,
-- dash ghosts and floating numbers. Everything comes from the shared pools;
-- the number of live effects is capped by settings.effectsQuality (1..3)
-- and new effects past the cap are skipped. Effect records are recycled.

local Plane = require(script.Parent.Plane)
local Pool = require(script.Parent.Pool)

type PartPool = Pool.PartPool
type Label = Pool.Label
type LabelPool = Pool.LabelPool

export type Pools = { block: PartPool, ellipse: PartPool, labels: LabelPool }

local TUNING = table.freeze({
	PART_CAP = { 40, 90, 160 }, -- live effect parts per quality level
	LABEL_CAP = { 10, 20, 32 }, -- live floating numbers per quality level
	SHARD_MULT = { 0.5, 0.8, 1 }, -- shards per death, scaled
	SHARD_GRAVITY = 40,
	SHARD_LIFE = 0.65,
	NUMBER_LIFE = 0.8,
	NUMBER_RISE = 3, -- studs
	NUMBER_POP = 0.12, -- seconds of the size pop
	NUMBER_SIZE = Vector2.new(6, 2.2), -- studs
	THICKNESS = 0.05,
})

local KIND_PULSE = 1
local KIND_SHARD = 2
local KIND_NUMBER = 3

type Effect = {
	kind: number,
	part: BasePart?,
	pool: PartPool?,
	label: Label?,
	t: number,
	life: number,
	x: number,
	y: number,
	z: number,
	vx: number,
	vy: number,
	rot: number,
	spin: number,
	w0: number,
	h0: number,
	w1: number,
	h1: number,
	a0: number,
	a1: number,
	scale: number,
}

local Effects = {}

local pools: Pools? = nil
local quality = 2
local active: { Effect } = {}
local spare: { Effect } = {}
local liveParts = 0
local liveLabels = 0
local rng = Random.new()
-- World position of the part that carries the labels (moved every frame to
-- the camera's look-at point so the labels are never far from their
-- adornee); label offsets are relative to it.
local anchorX, anchorY, anchorZ = 0, 0, 0

function Effects.init(p: Pools)
	pools = p
end

function Effects.setAnchor(x: number, y: number, z: number)
	anchorX, anchorY, anchorZ = x, y, z
end

function Effects.setQuality(q: number)
	quality = math.clamp(math.floor(q), 1, 3)
end

function Effects.quality(): number
	return quality
end

local function newEffect(kind: number, life: number): Effect
	local e = table.remove(spare)
	if e == nil then
		e = {
			kind = kind,
			part = nil,
			pool = nil,
			label = nil,
			t = 0,
			life = life,
			x = 0,
			y = 0,
			z = 0,
			vx = 0,
			vy = 0,
			rot = 0,
			spin = 0,
			w0 = 1,
			h0 = 1,
			w1 = 1,
			h1 = 1,
			a0 = 0,
			a1 = 1,
			scale = 1,
		}
	end
	assert(e, "unreachable")
	e.kind, e.t, e.life = kind, 0, life
	e.vx, e.vy, e.rot, e.spin, e.scale = 0, 0, 0, 0, 1
	table.insert(active, e)
	return e
end

local function canSpawnParts(n: number): boolean
	return pools ~= nil and liveParts + n <= TUNING.PART_CAP[quality]
end

-- A flat ellipse at world (x, y, z) growing from w0 x h0 to w1 x h1 while
-- its transparency goes from a0 to a1 over `life` seconds.
function Effects.pulse(
	x: number,
	y: number,
	z: number,
	color: Color3,
	w0: number,
	h0: number,
	w1: number,
	h1: number,
	life: number,
	a0: number,
	a1: number,
	neon: boolean?
)
	local p = pools
	if p == nil or not canSpawnParts(1) then
		return
	end
	local part = Pool.acquire(
		p.ellipse,
		color,
		Vector3.new(w0, h0, TUNING.THICKNESS),
		a0,
		if neon then Enum.Material.Neon else nil
	)
	local e = newEffect(KIND_PULSE, life)
	e.part, e.pool = part, p.ellipse
	e.x, e.y, e.z = x, y, z
	e.w0, e.h0, e.w1, e.h1, e.a0, e.a1 = w0, h0, w1, h1, a0, a1
	liveParts += 1
	part.CFrame = CFrame.new(x, y, z)
end

-- A ring on the ground around game (x, y) growing from radius r0 to r1.
function Effects.groundPulse(
	x: number,
	y: number,
	r0: number,
	r1: number,
	color: Color3,
	life: number,
	a0: number
)
	local wx, wy, wz = Plane.math.toWorld(x, y)
	local w0, h0 = Plane.math.ellipse(r0)
	local w1, h1 = Plane.math.ellipse(r1)
	Effects.pulse(wx, wy, wz + Plane.Z.shadows + 0.1, color, w0, h0, w1, h1, life, a0, 1, true)
end

-- A flat rectangle (dash afterimage, body flash) that fades in place.
function Effects.ghost(
	x: number,
	y: number,
	z: number,
	w: number,
	h: number,
	color: Color3,
	life: number,
	a0: number
)
	local p = pools
	if p == nil or not canSpawnParts(1) then
		return
	end
	local part = Pool.acquire(p.block, color, Vector3.new(w, h, TUNING.THICKNESS), a0)
	local e = newEffect(KIND_PULSE, life)
	e.part, e.pool = part, p.block
	e.x, e.y, e.z = x, y, z
	e.w0, e.h0, e.w1, e.h1, e.a0, e.a1 = w, h, w, h, a0, 1
	liveParts += 1
	part.CFrame = CFrame.new(x, y, z)
end

-- Stylised death: `count` shards burst out of world (x, y, z) and fade.
function Effects.shatter(
	x: number,
	y: number,
	z: number,
	color: Color3,
	size: number,
	count: number
)
	local p = pools
	if p == nil then
		return
	end
	local n = math.max(1, math.floor(count * TUNING.SHARD_MULT[quality] + 0.5))
	n = math.min(n, TUNING.PART_CAP[quality] - liveParts)
	for _ = 1, n do
		local s = size * rng:NextNumber(0.25, 0.5)
		local part = Pool.acquire(
			p.block,
			color,
			Vector3.new(s, s * rng:NextNumber(0.8, 1.6), TUNING.THICKNESS),
			0
		)
		local e = newEffect(KIND_SHARD, TUNING.SHARD_LIFE * rng:NextNumber(0.8, 1.2))
		e.part, e.pool = part, p.block
		e.x = x + rng:NextNumber(-0.3, 0.3) * size
		e.y = y + rng:NextNumber(0.2, 0.8) * size
		e.z = z + Plane.Z.fx
		local angle = rng:NextNumber(0, 2 * math.pi)
		local speed = rng:NextNumber(6, 14)
		e.vx, e.vy = math.cos(angle) * speed, math.abs(math.sin(angle)) * speed + 4
		e.spin = rng:NextNumber(-12, 12)
		e.a0, e.a1 = 0, 1
		liveParts += 1
		part.CFrame = CFrame.new(e.x, e.y, e.z)
	end
end

-- Floating text (damage numbers, "LEVEL UP") at world (x, y, z).
function Effects.number(x: number, y: number, z: number, text: string, color: Color3, scale: number)
	local p = pools
	if p == nil or liveLabels >= TUNING.LABEL_CAP[quality] then
		return
	end
	local item = Pool.acquireLabel(p.labels)
	item.label.Text = text
	item.label.TextColor3 = color
	item.label.TextTransparency = 0
	item.label.TextStrokeTransparency = 0.2
	local e = newEffect(KIND_NUMBER, TUNING.NUMBER_LIFE)
	e.label = item
	e.x, e.y, e.z = x + rng:NextNumber(-0.6, 0.6), y, z + Plane.Z.fx
	e.scale = scale
	liveLabels += 1
	item.gui.StudsOffsetWorldSpace = Vector3.new(e.x - anchorX, e.y - anchorY, e.z - anchorZ)
end

local function finish(e: Effect)
	local p = pools
	local part, pool = e.part, e.pool
	if part and pool then
		Pool.release(pool, part)
		liveParts -= 1
	end
	local label = e.label
	if label and p then
		Pool.releaseLabel(p.labels, label)
		liveLabels -= 1
	end
	e.part, e.pool, e.label = nil, nil, nil
	table.insert(spare, e)
end

function Effects.update(dt: number)
	local i = 1
	while i <= #active do
		local e = active[i]
		e.t += dt
		if e.t >= e.life then
			finish(e)
			active[i] = active[#active]
			active[#active] = nil
		else
			local k = e.t / e.life
			if e.kind == KIND_PULSE then
				local part = e.part :: BasePart
				part.Size = Vector3.new(
					e.w0 + (e.w1 - e.w0) * k,
					e.h0 + (e.h1 - e.h0) * k,
					TUNING.THICKNESS
				)
				part.Transparency = e.a0 + (e.a1 - e.a0) * k
				Pool.move(part, CFrame.new(e.x, e.y, e.z))
			elseif e.kind == KIND_SHARD then
				local part = e.part :: BasePart
				e.vy -= TUNING.SHARD_GRAVITY * dt
				e.x += e.vx * dt
				e.y += e.vy * dt
				e.rot += e.spin * dt
				part.Transparency = e.a0 + (e.a1 - e.a0) * k * k
				Pool.move(part, CFrame.new(e.x, e.y, e.z) * CFrame.Angles(0, 0, e.rot))
			else
				local item = e.label :: Label
				local pop = if e.t < TUNING.NUMBER_POP
					then 1 + 0.5 * (1 - e.t / TUNING.NUMBER_POP)
					else 1
				local s = e.scale * pop
				item.gui.Size = UDim2.fromScale(TUNING.NUMBER_SIZE.X * s, TUNING.NUMBER_SIZE.Y * s)
				item.gui.StudsOffsetWorldSpace = Vector3.new(
					e.x - anchorX,
					e.y + TUNING.NUMBER_RISE * math.sqrt(k) - anchorY,
					e.z - anchorZ
				)
				local fade = math.clamp((k - 0.6) / 0.4, 0, 1)
				item.label.TextTransparency = fade
				item.label.TextStrokeTransparency = 0.2 + 0.8 * fade
			end
			i += 1
		end
	end
end

function Effects.clear()
	for _, e in active do
		finish(e)
	end
	table.clear(active)
end

return Effects
