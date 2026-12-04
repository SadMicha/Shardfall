--!strict
-- Deterministic seeded PRNG for every random rule (loot, packs, crits ...).
--
-- State is a single non-zero 32-bit integer stepped with xorshift32; each
-- output is passed through the murmur3 finaliser so low bits are well mixed.
-- The whole generator is just `rng.state`, so it can be saved and restored
-- with `Rng.fromState(rng:getState())` to continue the exact same stream.

local TWO_32 = 4294967296
local FORK_SALT = 0x6A09E667
local ZERO_STATE_REPLACEMENT = 0x9E3779B9

export type Rng = {
	state: number,
	nextU32: (self: Rng) -> number,
	nextFloat: (self: Rng) -> number,
	nextInt: (self: Rng, min: number, max: number) -> number,
	nextRange: (self: Rng, min: number, max: number) -> number,
	chance: (self: Rng, p: number) -> boolean,
	pick: <T>(self: Rng, list: { T }) -> T,
	weighted: <T>(self: Rng, list: { T }, weightOf: (T) -> number) -> T,
	fork: (self: Rng) -> Rng,
	getState: (self: Rng) -> number,
}

-- (a * b) mod 2^32 without losing precision in a double.
local function mul32(a: number, b: number): number
	local aLo, aHi = bit32.band(a, 0xFFFF), bit32.rshift(a, 16)
	local bLo, bHi = bit32.band(b, 0xFFFF), bit32.rshift(b, 16)
	local mid = (aHi * bLo + aLo * bHi) % 65536
	return (aLo * bLo + mid * 65536) % TWO_32
end

-- murmur3 fmix32: a bijective 32-bit avalanche.
local function mix(h: number): number
	h = bit32.bxor(h, bit32.rshift(h, 16))
	h = mul32(h, 0x85EBCA6B)
	h = bit32.bxor(h, bit32.rshift(h, 13))
	h = mul32(h, 0xC2B2AE35)
	h = bit32.bxor(h, bit32.rshift(h, 16))
	return h
end

local function nonZero(state: number): number
	return if state == 0 then ZERO_STATE_REPLACEMENT else state
end

local Rng = {}

local function nextU32(self: Rng): number
	local x = self.state
	x = bit32.bxor(x, bit32.lshift(x, 13))
	x = bit32.bxor(x, bit32.rshift(x, 17))
	x = bit32.bxor(x, bit32.lshift(x, 5))
	self.state = x
	return mix(x)
end

local function nextFloat(self: Rng): number
	return nextU32(self) / TWO_32
end

local function nextInt(self: Rng, min: number, max: number): number
	assert(max >= min, "Rng:nextInt max < min")
	min, max = math.ceil(min), math.floor(max)
	return min + math.floor(nextFloat(self) * (max - min + 1))
end

local function nextRange(self: Rng, min: number, max: number): number
	return min + nextFloat(self) * (max - min)
end

-- Always consumes one value so the stream does not depend on `p`.
local function chance(self: Rng, p: number): boolean
	return nextFloat(self) < p
end

local function pick<T>(self: Rng, list: { T }): T
	assert(#list > 0, "Rng:pick on an empty list")
	return list[nextInt(self, 1, #list)]
end

-- Picks one entry with probability proportional to weightOf(entry).
-- Entries with a weight <= 0 are never chosen.
local function weighted<T>(self: Rng, list: { T }, weightOf: (T) -> number): T
	local total = 0
	for _, entry in list do
		local w = weightOf(entry)
		if w > 0 then
			total += w
		end
	end
	assert(total > 0, "Rng:weighted needs at least one positive weight")
	local roll = nextFloat(self) * total
	local last: T? = nil
	for _, entry in list do
		local w = weightOf(entry)
		if w > 0 then
			roll -= w
			last = entry
			if roll < 0 then
				return entry
			end
		end
	end
	-- Floating-point slack: fall back to the last positive entry.
	assert(last ~= nil, "unreachable")
	return last
end

local function getState(self: Rng): number
	return self.state
end

-- Forward declaration: fork needs fromState and fromState stores fork.
local fromState: (state: number) -> Rng

-- An independent child stream; advances the parent by one value.
local function fork(self: Rng): Rng
	return fromState(mix(bit32.bxor(nextU32(self), FORK_SALT)))
end

-- Restores a generator from a saved state (any 32-bit integer).
fromState = function(state: number): Rng
	return {
		state = nonZero(math.floor(state) % TWO_32),
		nextU32 = nextU32,
		nextFloat = nextFloat,
		nextInt = nextInt,
		nextRange = nextRange,
		chance = chance,
		pick = pick,
		weighted = weighted,
		fork = fork,
		getState = getState,
	}
end

Rng.fromState = fromState

-- Creates a generator from any number. Seeds are hashed, so nearby seeds
-- (1, 2, 3 ...) still give unrelated streams.
function Rng.new(seed: number): Rng
	local s = math.floor(seed)
	local lo = s % TWO_32
	local hi = math.floor(s / TWO_32) % TWO_32
	return fromState(mix(bit32.bxor(lo, mix(hi))))
end

return table.freeze(Rng)
