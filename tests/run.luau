--!strict
-- Runs every tests/*.spec.luau with Lune:  lune run tests/run
-- Optional filter:                          lune run tests/run Loot

local fs = require("@lune/fs")
local process = require("@lune/process")

local TestKit = require("./lib/TestKit")

local filter: string? = process.args[1]
if filter == "--" then
	filter = process.args[2]
end
local passed, failed = 0, 0
local failures: { string } = {}

local files = fs.readDir("tests")
table.sort(files)

for _, file in files do
	local name = string.match(file, "^(.+)%.spec%.luau$")
	if name and (not filter or string.find(name, filter, 1, true)) then
		local t, result = TestKit.new(name)
		local ok, err = pcall(function()
			local spec = (require :: any)(`./{name}.spec`)
			spec(t)
		end)
		if not ok then
			result.failed += 1
			table.insert(result.failures, `{name} > (load)\n{tostring(err)}`)
		end
		print(
			`{if result.failed == 0 then "ok  " else "FAIL"} {name} ({result.passed} passed, {result.failed} failed)`
		)
		passed += result.passed
		failed += result.failed
		table.move(result.failures, 1, #result.failures, #failures + 1, failures)
	end
end

for _, failure in failures do
	print("\n" .. failure)
end
print(`\n{passed} passed, {failed} failed`)
process.exit(if failed > 0 then 1 else 0)
