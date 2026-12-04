--!strict
-- Shardfall server entry point. Two-phase bootstrap: init() every system,
-- then start() every system, so systems can reference each other safely.
-- A system that fails to load or initialise is logged and skipped; it never
-- takes the others down with it.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Remotes = (require :: any)(ReplicatedStorage.Shared.Net.Remotes)

-- Report signal handler errors as warnings instead of plain prints.
local Signal = (require :: any)(ReplicatedStorage.Shared.Util.Signal)
Signal.onError = warn

-- Remotes must exist before any system's init() connects to them.
Remotes.setupServer()

local Systems = script:FindFirstChild("Systems")

local names: { string } = {}
local loaded: { [string]: any } = {}

if Systems then
	for _, child in Systems:GetChildren() do
		if child:IsA("ModuleScript") then
			local ok, result = xpcall(require :: any, debug.traceback, child)
			if ok and type(result) == "table" then
				loaded[child.Name] = result
				table.insert(names, child.Name)
			else
				warn(`[Shardfall] system {child.Name} failed to load: {result}`)
			end
		end
	end
end

-- Alphabetical, so the order is the same on every start.
table.sort(names)

for _, name in names do
	local system = loaded[name]
	if type(system.init) == "function" then
		local ok, err = xpcall(system.init, debug.traceback)
		if not ok then
			warn(`[Shardfall] system {name} failed in init: {err}`)
			loaded[name] = nil
		end
	end
end

for _, name in names do
	local system = loaded[name]
	if system and type(system.start) == "function" then
		task.spawn(function()
			local ok, err = xpcall(system.start, debug.traceback)
			if not ok then
				warn(`[Shardfall] system {name} failed in start: {err}`)
			end
		end)
	end
end

print("[Shardfall] server started")
