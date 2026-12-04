--!strict
local Rng = require("../src/shared/Logic/Rng")
local TestKit = require("./lib/TestKit")

return function(t: TestKit.T)
	t.test("same seed gives the same stream", function()
		local a, b = Rng.new(1234), Rng.new(1234)
		for _ = 1, 200 do
			t.equal(a:nextU32(), b:nextU32())
		end
	end)

	t.test("nearby seeds give different streams", function()
		local a, b = Rng.new(1), Rng.new(2)
		local same = 0
		for _ = 1, 100 do
			if a:nextU32() == b:nextU32() then
				same += 1
			end
		end
		t.expect(same < 3, "streams should differ")
	end)

	t.test("seed 0, negative, fractional and huge seeds work", function()
		for _, seed in { 0, -1, -987654321, 3.7, 2 ^ 40 + 17, 2 ^ 52 } do
			local rng = Rng.new(seed)
			local f = rng:nextFloat()
			t.expect(f >= 0 and f < 1, `seed {seed} gave {f}`)
			t.expect(rng.state ~= 0, "state must never be 0")
		end
	end)

	t.test("nextFloat is in [0, 1) with mean ~0.5", function()
		local rng = Rng.new(42)
		local sum = 0
		local n = 20000
		for _ = 1, n do
			local f = rng:nextFloat()
			t.expect(f >= 0 and f < 1, "out of range")
			sum += f
		end
		t.near(sum / n, 0.5, 0.01, "mean")
	end)

	t.test("nextInt is inclusive and roughly uniform", function()
		local rng = Rng.new(7)
		local counts: { [number]: number } = {}
		local n = 30000
		for _ = 1, n do
			local v = rng:nextInt(-2, 3)
			t.expect(v >= -2 and v <= 3 and v == math.floor(v), `bad value {v}`)
			counts[v] = (counts[v] or 0) + 1
		end
		for v = -2, 3 do
			t.near((counts[v] or 0) / n, 1 / 6, 0.015, `share of {v}`)
		end
		t.equal(rng:nextInt(5, 5), 5)
		t.throws(function()
			rng:nextInt(3, 2)
		end)
	end)

	t.test("nextRange stays within bounds", function()
		local rng = Rng.new(99)
		for _ = 1, 5000 do
			local v = rng:nextRange(2.5, 4)
			t.expect(v >= 2.5 and v < 4, `bad value {v}`)
		end
	end)

	t.test("chance matches its probability", function()
		local rng = Rng.new(5)
		local hits = 0
		local n = 20000
		for _ = 1, n do
			if rng:chance(0.3) then
				hits += 1
			end
		end
		t.near(hits / n, 0.3, 0.015)
		t.expect(not rng:chance(0), "chance(0)")
		t.expect(rng:chance(1), "chance(1)")
	end)

	t.test("pick and weighted", function()
		local rng = Rng.new(11)
		local list = { "a", "b", "c" }
		local seen: { [string]: number } = {}
		for _ = 1, 3000 do
			local v = rng:pick(list)
			seen[v] = (seen[v] or 0) + 1
		end
		t.expect(seen.a and seen.b and seen.c, "pick hits every entry")

		local entries = { { id = "x", w = 1 }, { id = "y", w = 3 }, { id = "z", w = 0 } }
		local counts: { [string]: number } = {}
		local n = 20000
		for _ = 1, n do
			local picked = rng:weighted(entries, function(entry)
				return entry.w
			end)
			counts[picked.id] = (counts[picked.id] or 0) + 1
		end
		t.near((counts.y or 0) / n, 0.75, 0.015, "weighted share")
		t.equal(counts.z, nil, "zero weight is never picked")
		t.throws(function()
			rng:pick({})
		end)
		t.throws(function()
			rng:weighted({ 1 }, function()
				return 0
			end)
		end)
	end)

	t.test("fork gives an independent, deterministic child", function()
		local a, b = Rng.new(77), Rng.new(77)
		local childA, childB = a:fork(), b:fork()
		for _ = 1, 50 do
			t.equal(childA:nextU32(), childB:nextU32(), "forks are deterministic")
		end
		-- The child stream is not the parent's continuation.
		local same = 0
		for _ = 1, 50 do
			if childA:nextU32() == a:nextU32() then
				same += 1
			end
		end
		t.expect(same < 3, "child differs from parent")
	end)

	t.test("state can be saved and restored", function()
		local rng = Rng.new(2024)
		for _ = 1, 10 do
			rng:nextU32()
		end
		local saved = rng:getState()
		local copy = Rng.fromState(saved)
		for _ = 1, 50 do
			t.equal(copy:nextFloat(), rng:nextFloat())
		end
	end)
end
