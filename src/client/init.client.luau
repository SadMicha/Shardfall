--!strict
-- Shardfall client entry point. Same two-phase bootstrap as the server:
-- a controller that fails is logged and skipped.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

-- Report signal handler errors as warnings instead of plain prints.
local Signal = (require :: any)(
	ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Util"):WaitForChild("Signal")
)
Signal.onError = warn

local Controllers = script:FindFirstChild("Controllers")

local names: { string } = {}
local loaded: { [string]: any } = {}

if Controllers then
	for _, child in Controllers:GetChildren() do
		if child:IsA("ModuleScript") then
			local ok, result = xpcall(require :: any, debug.traceback, child)
			if ok and type(result) == "table" then
				loaded[child.Name] = result
				table.insert(names, child.Name)
			else
				warn(`[Shardfall] controller {child.Name} failed to load: {result}`)
			end
		end
	end
end

table.sort(names)

for _, name in names do
	local controller = loaded[name]
	if type(controller.init) == "function" then
		local ok, err = xpcall(controller.init, debug.traceback)
		if not ok then
			warn(`[Shardfall] controller {name} failed in init: {err}`)
			loaded[name] = nil
		end
	end
end

for _, name in names do
	local controller = loaded[name]
	if controller and type(controller.start) == "function" then
		task.spawn(function()
			local ok, err = xpcall(controller.start, debug.traceback)
			if not ok then
				warn(`[Shardfall] controller {name} failed in start: {err}`)
			end
		end)
	end
end

print("[Shardfall] client started")
