--!strict
local TestKit = require("./lib/TestKit")
local Signal = require("../src/shared/Util/Signal")

return function(t: TestKit.T)
	t.test("fires handlers in order with args", function()
		local s = Signal.new() :: Signal.Signal<number, string>
		local log: { string } = {}
		s:connect(function(n, str)
			table.insert(log, `a{n}{str}`)
		end)
		s:connect(function(n, str)
			table.insert(log, `b{n}{str}`)
		end)
		s:fire(1, "x")
		t.equal(log, { "a1x", "b1x" })
	end)

	t.test("disconnect stops calls and is idempotent", function()
		local s = Signal.new() :: Signal.Signal<>
		local n = 0
		local c = s:connect(function()
			n += 1
		end)
		s:fire()
		c:disconnect()
		c:disconnect()
		s:fire()
		t.equal(n, 1)
		t.expect(not c.connected)
	end)

	t.test("once fires a single time", function()
		local s = Signal.new() :: Signal.Signal<number>
		local got: { number } = {}
		s:once(function(v)
			table.insert(got, v)
		end)
		s:fire(1)
		s:fire(2)
		t.equal(got, { 1 })
	end)

	t.test("handler disconnecting itself during fire is safe", function()
		local s = Signal.new() :: Signal.Signal<>
		local calls: { string } = {}
		local c1: Signal.Connection
		c1 = s:connect(function()
			table.insert(calls, "1")
			c1:disconnect()
		end)
		s:connect(function()
			table.insert(calls, "2")
		end)
		s:fire()
		s:fire()
		t.equal(calls, { "1", "2", "2" })
	end)

	t.test("handler disconnecting a later handler prevents its call", function()
		local s = Signal.new() :: Signal.Signal<>
		local calls: { string } = {}
		local c2: Signal.Connection
		s:connect(function()
			table.insert(calls, "1")
			c2:disconnect()
		end)
		c2 = s:connect(function()
			table.insert(calls, "2")
		end)
		s:connect(function()
			table.insert(calls, "3")
		end)
		s:fire()
		t.equal(calls, { "1", "3" })
	end)

	t.test("handler connected during fire runs next fire only", function()
		local s = Signal.new() :: Signal.Signal<>
		local late = 0
		local added = false
		s:connect(function()
			if not added then
				added = true
				s:connect(function()
					late += 1
				end)
			end
		end)
		s:fire()
		t.equal(late, 0)
		s:fire()
		t.equal(late, 1)
	end)

	t.test("destroy disconnects everything and ignores new connects", function()
		local s = Signal.new() :: Signal.Signal<>
		local n = 0
		local c = s:connect(function()
			n += 1
		end)
		s:destroy()
		s:fire()
		local c2 = s:connect(function()
			n += 1
		end)
		s:fire()
		t.equal(n, 0)
		t.expect(not c.connected)
		t.expect(not c2.connected)
	end)
end
