--!strict
-- Minimal test kit for Lune. A spec file returns `function(t: TestKit.T)`.

export type T = {
	test: (name: string, fn: () -> ()) -> (),
	expect: (condition: any, message: string?) -> (),
	equal: (actual: any, expected: any, message: string?) -> (),
	near: (actual: number, expected: number, epsilon: number?, message: string?) -> (),
	throws: (fn: () -> (), message: string?) -> (),
}

export type Result = { passed: number, failed: number, failures: { string } }

local TestKit = {}

local function deepEqual(a: any, b: any): boolean
	if a == b then
		return true
	end
	if type(a) ~= "table" or type(b) ~= "table" then
		return false
	end
	for k, v in a do
		if not deepEqual(v, b[k]) then
			return false
		end
	end
	for k in b do
		if a[k] == nil then
			return false
		end
	end
	return true
end

function TestKit.new(specName: string): (T, Result)
	local result: Result = { passed = 0, failed = 0, failures = {} }

	local t: T = {
		test = function(name, fn)
			local ok, err = xpcall(fn, function(e)
				return debug.traceback(tostring(e), 2)
			end)
			if ok then
				result.passed += 1
			else
				result.failed += 1
				table.insert(result.failures, `{specName} > {name}\n{err}`)
			end
		end,
		expect = function(condition, message)
			if not condition then
				error(message or "expectation failed", 2)
			end
		end,
		equal = function(actual, expected, message)
			if not deepEqual(actual, expected) then
				error(
					`{message or "values differ"}: expected {tostring(expected)}, got {tostring(
						actual
					)}`,
					2
				)
			end
		end,
		near = function(actual, expected, epsilon, message)
			if math.abs(actual - expected) > (epsilon or 1e-6) then
				error(`{message or "not near"}: expected {expected}, got {actual}`, 2)
			end
		end,
		throws = function(fn, message)
			if pcall(fn) then
				error(message or "expected an error", 2)
			end
		end,
	}

	return t, result
end

return TestKit
