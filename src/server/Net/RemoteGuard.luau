--!strict
-- Server-only remote hardening: per-player rate limit, argument validation
-- (inside pcall), handler errors contained. Rejected calls are dropped
-- silently and counted. Roblox-facing: cannot run under Lune.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Remotes = require(ReplicatedStorage.Shared.Net.Remotes)
local RateLimiter = require(ReplicatedStorage.Shared.Logic.RateLimiter)

type RemoteName = Remotes.RemoteName
type RateLimiterT = RateLimiter.RateLimiter

-- Abuse response. Deliberately loose: a laggy honest client that flushes a
-- burst of queued Input packets drops tens per window, not hundreds.
local ABUSE = table.freeze({
	WINDOW = 10, -- seconds
	WARN_DROPS = 200, -- drops in one window -> one warning per window
	KICK_DROPS = 1000, -- drops in one window -> kick
})
local KICK_MESSAGE = "Disconnected: too many invalid requests."

type DropWindow = { start: number, count: number, warned: boolean, kicked: boolean }

local limiters: { [string]: RateLimiterT } = {}
local dropCounts: { [Player]: number } = {}
local dropWindows: { [Player]: DropWindow } = {}
local cleanupConnected = false

local function ensureCleanup()
	if cleanupConnected then
		return
	end
	cleanupConnected = true
	Players.PlayerRemoving:Connect(function(player)
		dropCounts[player] = nil
		dropWindows[player] = nil
		for _, limiter in limiters do
			limiter:forget(player)
		end
	end)
end

local function drop(player: Player, name: string)
	dropCounts[player] = (dropCounts[player] or 0) + 1
	local now = os.clock()
	local window = dropWindows[player]
	if window == nil then
		window = { start = now, count = 0, warned = false, kicked = false }
		dropWindows[player] = window
	elseif now - window.start > ABUSE.WINDOW then
		window.start, window.count, window.warned = now, 0, false
	end
	window.count += 1
	if window.count >= ABUSE.KICK_DROPS then
		if not window.kicked then
			window.kicked = true
			warn(
				`[RemoteGuard] kicking {player.Name} ({player.UserId}): {window.count} dropped `
					.. `requests in {ABUSE.WINDOW}s (last: {name})`
			)
			player:Kick(KICK_MESSAGE)
		end
	elseif window.count >= ABUSE.WARN_DROPS and not window.warned then
		window.warned = true
		warn(
			`[RemoteGuard] {player.Name} ({player.UserId}): {window.count} dropped requests `
				.. `in {ABUSE.WINDOW}s (last: {name})`
		)
	end
end

local RemoteGuard = {}

function RemoteGuard.on(
	name: RemoteName,
	validate: (...any) -> boolean,
	handler: (player: Player, ...any) -> ()
): RBXScriptConnection
	assert(RunService:IsServer(), "RemoteGuard is server-only")
	local d = Remotes.Defs[name]
	assert(d, `Unknown remote "{name}"`)
	assert(d.kind ~= "Function", `RemoteGuard.on does not support RemoteFunction "{name}"`)
	assert(d.rate and d.burst, `Remote "{name}" has no rate/burst: it is not client -> server`)
	-- One handler per remote: a second registration would get a second limiter
	-- and silently double the allowed rate.
	assert(limiters[name] == nil, `RemoteGuard.on("{name}") called twice`)
	ensureCleanup()

	local limiter = RateLimiter.new(d.rate, d.burst)
	limiters[name] = limiter
	local remote = Remotes.get(name) :: RemoteEvent

	return remote.OnServerEvent:Connect(function(player: Player, ...: any)
		-- Events can still arrive after PlayerRemoving; ignoring them keeps the
		-- limiter from recreating a bucket that cleanup already forgot.
		if player.Parent == nil then
			return
		end
		if not limiter:allow(player, os.clock()) then
			drop(player, name)
			return
		end
		local okValidate, valid = pcall(validate, ...)
		if not okValidate or valid ~= true then
			drop(player, name)
			return
		end
		local okHandler, err = xpcall(handler, debug.traceback, player, ...)
		if not okHandler then
			warn(`[RemoteGuard] handler for {name} errored: {tostring(err)}`)
		end
	end)
end

function RemoteGuard.getDropCount(player: Player): number
	return dropCounts[player] or 0
end

function RemoteGuard.fire(name: RemoteName, player: Player, ...: any)
	local remote = Remotes.get(name) :: RemoteEvent
	remote:FireClient(player, ...)
end

function RemoteGuard.fireAll(name: RemoteName, ...: any)
	local remote = Remotes.get(name) :: RemoteEvent
	remote:FireAllClients(...)
end

return RemoteGuard
