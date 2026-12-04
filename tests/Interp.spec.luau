--!strict
local Interp = require("../src/shared/Logic/Interp")
local PlaneMath = require("../src/shared/Logic/PlaneMath")
local TestKit = require("./lib/TestKit")

return function(t: TestKit.T)
	-- Interpolation ------------------------------------------------------

	t.test("lerp and alpha", function()
		t.near(Interp.lerp(2, 6, 0.25), 3)
		t.near(Interp.alpha(1, 2, 1.5), 0.5)
		t.near(Interp.alpha(1, 2, 0), 0, nil, "clamped below")
		t.near(Interp.alpha(1, 2, 5), 1, nil, "clamped above")
		t.near(Interp.alpha(1, 2, 2.3, 0.5), 1.3, nil, "limited extrapolation")
		t.near(Interp.alpha(1, 2, 9, 0.5), 1.5)
		t.near(Interp.alpha(2, 2, 0), 1, nil, "degenerate interval")
	end)

	t.test("smoothing is frame-rate independent", function()
		local a = 0
		for _ = 1, 4 do
			a = Interp.approach(a, 10, 8, 0.025)
		end
		local b = Interp.approach(0, 10, 8, 0.1)
		t.near(a, b, 1e-9)
		t.near(Interp.approach(3, 3, 8, 0.1), 3)
		t.expect(Interp.smoothing(8, 0) == 0)
	end)

	t.test("clock offset follows the earliest packet, drifts up slowly", function()
		local o = Interp.syncOffset(nil, 5.2, 0.1)
		t.near(o, 5.2)
		o = Interp.syncOffset(o, 5.0, 0.1)
		t.near(o, 5.0, nil, "drops at once")
		o = Interp.syncOffset(o, 6.0, 0.1)
		t.near(o, 5.1, nil, "rises by the blend")
	end)

	t.test("projectile extrapolation stops at range", function()
		local x, y, done = Interp.projectile(10, 5, 1, 0, 20, 30, 0.5)
		t.near(x, 20)
		t.near(y, 5)
		t.expect(not done)
		x, y, done = Interp.projectile(10, 5, 0.6, 0.8, 20, 30, 5)
		t.near(x, 10 + 0.6 * 30)
		t.near(y, 5 + 0.8 * 30)
		t.expect(done)
		x = Interp.projectile(10, 5, 1, 0, 20, 30, -1)
		t.near(x, 10, nil, "negative time does not go backwards")
	end)

	t.test("lateral splits along / across", function()
		local along, across = Interp.lateral(0, 0, 1, 0, 4, -3)
		t.near(along, 4)
		t.near(across, 3)
		along, across = Interp.lateral(1, 1, 0, 1, 1, 6)
		t.near(along, 5)
		t.near(across, 0)
	end)

	-- Movement ------------------------------------------------------------

	t.test("key vector normalises diagonals", function()
		local x, y = Interp.keyVector(1, 0, 1, 0)
		t.near(x * x + y * y, 1)
		t.expect(x > 0 and y > 0)
		x, y = Interp.keyVector(1, 1, 0, 1)
		t.near(x, 0)
		t.near(y, -1)
		x, y = Interp.keyVector(0, 0, 0, 0)
		t.equal({ x, y }, { 0, 0 })
	end)

	t.test("dead zone rescales and caps at 1", function()
		local x, y = Interp.deadzone(0.1, 0.1, 0.2)
		t.equal({ x, y }, { 0, 0 })
		x, y = Interp.deadzone(0.6, 0, 0.2)
		t.near(x, 0.5)
		t.near(y, 0)
		x, y = Interp.deadzone(1, 1, 0.2)
		t.near(math.sqrt(x * x + y * y), 1)
	end)

	t.test("snapDirection snaps near the 8 directions only", function()
		local a = math.rad(48)
		local x, y = Interp.snapDirection(math.cos(a) * 0.5, math.sin(a) * 0.5, 8)
		t.near(x, math.cos(math.pi / 4) * 0.5, 1e-9)
		t.near(y, math.sin(math.pi / 4) * 0.5, 1e-9)
		a = math.rad(25)
		x, y = Interp.snapDirection(math.cos(a), math.sin(a), 8)
		t.near(x, math.cos(a), 1e-9, "between directions stays free")
		t.near(y, math.sin(a), 1e-9)
		x, y = Interp.snapDirection(0, 0, 8)
		t.equal({ x, y }, { 0, 0 })
	end)

	t.test("moveStep integrates and clamps to the arena", function()
		local x, y = Interp.moveStep(10, 10, 1, 0, 16, 0.5, 100, 30)
		t.near(x, 18)
		t.near(y, 10)
		x, y = Interp.moveStep(99, 29, 1, 1, 16, 1, 100, 30)
		t.near(x, 100)
		t.near(y, 30)
		x, y = Interp.moveStep(1, 1, -3, -4, 10, 0.05, 100, 30)
		t.near(x, 1 - 0.3)
		t.near(y, 1 - 0.4, 1e-9, "over-long intent is normalised")
		x = Interp.moveStep(0.2, 5, -1, 0, 16, 1, 100, 30)
		t.near(x, 0)
	end)

	t.test("moveSpeed: stats, chill and blocked", function()
		t.near(Interp.moveSpeed(16, 0, 0.5, false, false), 16)
		t.near(Interp.moveSpeed(16, 25, 0.5, false, false), 20)
		t.near(Interp.moveSpeed(16, 25, 0.5, true, false), 10)
		t.near(Interp.moveSpeed(16, 25, 0.5, true, true), 0)
		t.near(Interp.moveSpeed(16, -300, 0, false, false), 0, nil, "never negative")
	end)

	t.test("normalize with fallback", function()
		local x, y = Interp.normalize(3, 4, 1, 0)
		t.near(x, 0.6)
		t.near(y, 0.8)
		x, y = Interp.normalize(0, 0, 1, 0)
		t.equal({ x, y }, { 1, 0 })
	end)

	t.test("nearest picks the closest point inside range", function()
		local pts = { { x = 10, y = 0 }, { x = 3, y = 4 }, { x = 50, y = 0 } }
		t.equal(Interp.nearest(0, 0, pts, 28), 2)
		t.equal(Interp.nearest(0, 0, pts, 4), nil)
		t.equal(
			Interp.nearest(0, 0, pts, 28, function(i)
				return i == 2
			end),
			1
		)
		t.equal(Interp.nearest(0, 0, {}, 28), nil)
	end)

	-- Plane mapping ---------------------------------------------------------

	t.test("toWorld / toGame round trip", function()
		local S, Z = PlaneMath.DEPTH_SCALE, PlaneMath.Z_PER_DEPTH
		local wx, wy, wz = PlaneMath.toWorld(12, 20)
		t.near(wx, 12)
		t.near(wy, 20 * S)
		t.near(wz, -20 * Z)
		local x, y = PlaneMath.toGame(wx, wy)
		t.near(x, 12)
		t.near(y, 20)
	end)

	t.test("farther depth sorts behind and higher", function()
		local _, nearY, nearZ = PlaneMath.toWorld(0, 2)
		local _, farY, farZ = PlaneMath.toWorld(0, 30)
		t.expect(farZ < nearZ, "farther is behind (camera looks along -Z)")
		t.expect(farY > nearY, "farther is higher on screen")
	end)

	t.test("rayToGame inverts the projection", function()
		-- A camera on +Z looking at a ground point hits exactly that point.
		local gx, gy = 37.5, 11
		local wx, wy, wz = PlaneMath.toWorld(gx, gy)
		local ox, oy, oz = 40, 12, 150
		local dx, dy, dz = wx - ox, wy - oy, wz - oz
		local m = math.sqrt(dx * dx + dy * dy + dz * dz)
		local x, y = PlaneMath.rayToGame(ox, oy, oz, dx / m, dy / m, dz / m)
		t.near(x :: number, gx, 1e-6)
		t.near(y :: number, gy, 1e-6)
		local nx = PlaneMath.rayToGame(0, 0, 150, 0, 0, 1)
		t.equal(nx, nil, "pointing away")
		local px = PlaneMath.rayToGame(0, 0, 150, 1, 0, 0)
		t.equal(px, nil, "parallel")
	end)

	t.test("ellipse and segment sizes", function()
		local S = PlaneMath.DEPTH_SCALE
		local w, h = PlaneMath.ellipse(4)
		t.near(w, 8)
		t.near(h, 8 * S)
		-- Horizontal line: full length, width foreshortened.
		local cx, cy, len, wid, ang = PlaneMath.segment(10, 5, 1, 0, 20, 2)
		t.near(cx, 20)
		t.near(cy, 5)
		t.near(len, 20)
		t.near(wid, 4 * S)
		t.near(ang, 0)
		-- Vertical (depth) line: length foreshortened, width full.
		cx, cy, len, wid, ang = PlaneMath.segment(10, 5, 0, 1, 20, 2)
		t.near(cx, 10)
		t.near(cy, 15)
		t.near(len, 20 * S)
		t.near(wid, 4, 1e-9)
		t.near(ang, math.pi / 2)
		-- Non-unit and zero directions are handled.
		local _, _, len2 = PlaneMath.segment(0, 0, 3, 0, 10, 1)
		t.near(len2, 10)
		local _, _, len3, _, ang3 = PlaneMath.segment(0, 0, 0, 0, 10, 1)
		t.near(len3, 10)
		t.near(ang3, 0)
	end)

	t.test("segment rectangle area matches the projected strip", function()
		-- The covering rectangle has the same area as the projected
		-- parallelogram: length * 2 * halfWidth * DEPTH_SCALE.
		local S = PlaneMath.DEPTH_SCALE
		local a = math.rad(37)
		local _, _, len, wid = PlaneMath.segment(0, 0, math.cos(a), math.sin(a), 24, 2.5)
		t.near(len * wid, 24 * 5 * S, 1e-9)
	end)

	t.test("camera clamp and distance", function()
		t.near(PlaneMath.clampCamera(5, 30, 200), 30)
		t.near(PlaneMath.clampCamera(100, 30, 200), 100)
		t.near(PlaneMath.clampCamera(199, 30, 200), 170)
		t.near(PlaneMath.clampCamera(10, 60, 90), 45, nil, "narrow arena is centred")
		local d = PlaneMath.cameraDistance(34, 22)
		t.near(2 * d * math.tan(math.rad(11)), 34, 1e-9)
		t.expect(d < 100, "camera stays well inside phone render distance")
	end)

	t.test("parallax offset", function()
		t.near(PlaneMath.parallax(100, 40, 0.5), 30)
		t.near(PlaneMath.parallax(40, 40, 0.5), 0)
		t.near(PlaneMath.parallax(100, 40, -0.25), -15)
	end)
end
