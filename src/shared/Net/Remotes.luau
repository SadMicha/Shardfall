--!strict
-- Single source of truth for every remote. The server calls `setupServer()`
-- once at boot; both sides fetch instances with `get(name)`. Rate and burst
-- (client -> server remotes only) are read by the server's RemoteGuard.
-- Roblox-facing: uses instance APIs, cannot run under Lune.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Config = require(script.Parent.Parent.Config)

export type RemoteKind = "Event" | "Unreliable" | "Function"

export type RemoteDef = {
	kind: RemoteKind,
	rate: number?, -- allowed calls per second (client -> server only)
	burst: number?, -- bucket size (client -> server only)
}

export type RemoteName =
	"Input"
	| "CastSkill"
	| "Dash"
	| "EquipItem"
	| "UnequipItem"
	| "SalvageItem"
	| "SetSkillSlot"
	| "SetRune"
	| "SetPotion"
	| "SetLootFilter"
	| "StartRun"
	| "LeaveRun"
	| "ClientReady"
	| "Snapshot"
	| "SimEvents"
	| "RunState"
	| "ProfileSync"
	| "Notify"

local FOLDER_NAME = "Remotes"
local CLIENT_WAIT_TIMEOUT = 15 -- seconds

local function def(kind: RemoteKind, rate: number?, burst: number?): RemoteDef
	return table.freeze({ kind = kind, rate = rate, burst = burst })
end

local Defs: { [RemoteName]: RemoteDef } = table.freeze({
	-- client -> server
	Input = def("Unreliable", Config.INPUT_HZ * 1.5, 10), -- (x, y, aimX, aimY)
	CastSkill = def("Event", 12, 6), -- (slot, aimX, aimY, targetDist?)
	Dash = def("Event", 4, 3), -- (dirX, dirY)
	EquipItem = def("Event", 5, 5), -- (uid, slot?)
	UnequipItem = def("Event", 5, 5), -- (slot)
	SalvageItem = def("Event", 10, 10), -- (uid)
	SetSkillSlot = def("Event", 5, 5), -- (slot, skillId)
	SetRune = def("Event", 5, 5), -- (slot, socket, runeId)
	SetPotion = def("Event", 5, 5), -- (slot, potionId, threshold)
	SetLootFilter = def("Event", 2, 2), -- (filter)
	StartRun = def("Event", 1, 2), -- (runId)
	LeaveRun = def("Event", 1, 2),
	ClientReady = def("Event", 1, 2),
	-- server -> client
	Snapshot = def("Event"), -- (buffer)
	SimEvents = def("Event"), -- ({ event })
	RunState = def("Event"), -- (state table)
	ProfileSync = def("Event"), -- (profile view)
	Notify = def("Event"), -- (message, kind)
})

local Remotes = {}
Remotes.Defs = Defs

local cache: { [string]: Instance } = {}

local function classFor(kind: RemoteKind): string
	if kind == "Unreliable" then
		return "UnreliableRemoteEvent"
	elseif kind == "Function" then
		return "RemoteFunction"
	end
	return "RemoteEvent"
end

-- Creates the Remotes folder and one instance per definition. Idempotent.
function Remotes.setupServer(): Folder
	if not RunService:IsServer() then
		error("Remotes.setupServer() may only be called on the server", 2)
	end
	local folder = ReplicatedStorage:FindFirstChild(FOLDER_NAME)
	if folder == nil then
		local created = Instance.new("Folder")
		created.Name = FOLDER_NAME
		created.Parent = ReplicatedStorage
		folder = created
	end
	assert(folder and folder:IsA("Folder"), "ReplicatedStorage.Remotes exists but is not a Folder")
	for name, d in Defs do
		local className = classFor(d.kind)
		local existing = folder:FindFirstChild(name)
		if existing == nil then
			local remote = Instance.new(className)
			remote.Name = name
			remote.Parent = folder
		elseif existing.ClassName ~= className then
			error(
				`ReplicatedStorage.{FOLDER_NAME}.{name} is a {existing.ClassName}, expected {className}`,
				2
			)
		end
	end
	return folder
end

function Remotes.get(name: RemoteName): Instance
	local d = Defs[name]
	if d == nil then
		error(`Unknown remote "{tostring(name)}"`, 2)
	end
	local cached = cache[name]
	if cached and cached.Parent then
		return cached
	end
	local folder: Instance?
	if RunService:IsServer() then
		folder = ReplicatedStorage:FindFirstChild(FOLDER_NAME)
		if folder == nil then
			error("Remotes folder missing: call Remotes.setupServer() first", 2)
		end
	else
		folder = ReplicatedStorage:WaitForChild(FOLDER_NAME, CLIENT_WAIT_TIMEOUT)
		if folder == nil then
			error(`Timed out waiting for ReplicatedStorage.{FOLDER_NAME}`, 2)
		end
	end
	assert(folder, "unreachable")
	local remote: Instance?
	if RunService:IsServer() then
		remote = folder:FindFirstChild(name)
	else
		remote = folder:WaitForChild(name, CLIENT_WAIT_TIMEOUT)
	end
	if remote == nil then
		error(`Remote "{name}" not found (timed out or setupServer() not run)`, 2)
	end
	cache[name] = remote
	return remote
end

return Remotes
