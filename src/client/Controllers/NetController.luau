--!strict
-- Connects the server -> client remotes, decodes them, stores the latest
-- values in ClientState and fires its signals; tells the server the client
-- is ready once everything is connected. Values arriving before other
-- controllers listen are kept in ClientState (they read them in start()).

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Protocol = require(ReplicatedStorage.Shared.Net.Protocol)
local Remotes = require(ReplicatedStorage.Shared.Net.Remotes)
local SimTypes = require(ReplicatedStorage.Shared.Sim.SimTypes)
local SnapshotCodec = require(ReplicatedStorage.Shared.Net.SnapshotCodec)

local ClientState = require(script.Parent.Parent.ClientState)

type Snapshot = SimTypes.Snapshot
type SimEvent = SimTypes.SimEvent

local NetController = {}

local warnedDecode = false

local RETRY_START = 2 -- seconds, doubled per failed attempt
local RETRY_MAX = 30

-- Remotes.get errors after its 15 s timeout; a slow-loading client keeps
-- retrying with backoff instead of never connecting.
local function event(name: Remotes.RemoteName): RemoteEvent
	local backoff = RETRY_START
	while true do
		local ok, result = pcall(Remotes.get, name)
		if ok then
			local remote = result :: Instance
			assert(remote:IsA("RemoteEvent"), `Remote {name} is not a RemoteEvent`)
			return remote :: RemoteEvent
		end
		warn(`[Shardfall] remote {name} not available yet, retrying in {backoff}s: {result}`)
		task.wait(backoff)
		backoff = math.min(backoff * 2, RETRY_MAX)
	end
end

local function onSnapshot(data: unknown)
	if typeof(data) ~= "buffer" then
		return
	end
	local ok, result = pcall(SnapshotCodec.decode, data :: buffer)
	if not ok then
		if not warnedDecode then
			warnedDecode = true
			warn(`[Shardfall] snapshot decode failed: {result}`)
		end
		return
	end
	local snap = result :: Snapshot
	ClientState.snapshot = snap
	ClientState.snapshotReceived:fire(snap, os.clock())
end

local function onSimEvents(events: unknown)
	if type(events) ~= "table" then
		return
	end
	for _, ev in events :: { SimEvent } do
		if type(ev) == "table" and type(ev.kind) == "string" then
			ClientState.simEvent:fire(ev)
		end
	end
end

local function onRunState(state: unknown)
	if type(state) ~= "table" then
		return
	end
	local runState = state :: Protocol.RunState
	ClientState.runState = runState
	ClientState.runStateChanged:fire(runState)
end

local function onProfileSync(sync: unknown)
	if type(sync) ~= "table" then
		return
	end
	local profileSync = sync :: Protocol.ProfileSync
	ClientState.profileSync = profileSync
	ClientState.profileChanged:fire(profileSync)
end

local function onNotify(message: unknown, kind: unknown)
	if type(message) ~= "string" then
		return
	end
	local notifyKind: Protocol.NotifyKind = "Info"
	if kind == "Warning" then
		notifyKind = "Warning"
	elseif kind == "Loot" then
		notifyKind = "Loot"
	end
	ClientState.notified:fire(message, notifyKind)
end

function NetController.init()
	ClientState.localPlayerId = Players.LocalPlayer.UserId
end

function NetController.start()
	-- Remotes.get may yield until the server created the remotes.
	event("ProfileSync").OnClientEvent:Connect(onProfileSync)
	event("RunState").OnClientEvent:Connect(onRunState)
	event("Snapshot").OnClientEvent:Connect(onSnapshot)
	event("SimEvents").OnClientEvent:Connect(onSimEvents)
	event("Notify").OnClientEvent:Connect(onNotify)
	event("ClientReady"):FireServer()
end

return NetController
