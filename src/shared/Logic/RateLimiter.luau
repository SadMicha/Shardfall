--!strict
-- Pure per-key token bucket. The clock is injected (`now` in seconds) so it is
-- deterministic in tests. A fresh key starts with a full bucket (`burst`).

type Bucket = { tokens: number, last: number }

export type RateLimiter = {
	allow: (self: RateLimiter, key: any, now: number) -> boolean,
	forget: (self: RateLimiter, key: any) -> (),
}

type Impl = {
	_rate: number,
	_burst: number,
	_buckets: { [any]: Bucket },
}

local RateLimiter = {}
RateLimiter.__index = RateLimiter

function RateLimiter.new(ratePerSecond: number, burst: number): RateLimiter
	local self: Impl = {
		_rate = ratePerSecond,
		_burst = burst,
		_buckets = {},
	}
	return (setmetatable(self, RateLimiter) :: any) :: RateLimiter
end

function RateLimiter.allow(self: Impl, key: any, now: number): boolean
	if key == nil or now ~= now then
		return false
	end
	local bucket = self._buckets[key]
	if bucket == nil then
		self._buckets[key] = { tokens = self._burst - 1, last = now }
		return self._burst >= 1
	end
	local elapsed = now - bucket.last
	if elapsed > 0 then
		bucket.tokens = math.min(self._burst, bucket.tokens + elapsed * self._rate)
		bucket.last = now
	end
	if bucket.tokens >= 1 then
		bucket.tokens -= 1
		return true
	end
	return false
end

function RateLimiter.forget(self: Impl, key: any)
	if key ~= nil then
		self._buckets[key] = nil
	end
end

return RateLimiter
