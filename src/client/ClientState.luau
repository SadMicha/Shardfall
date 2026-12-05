--!strict
-- The one place client controllers share state and talk to each other.
-- NetController writes it; every other controller reads it and listens to
-- its signals. Controllers never require each other.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Signal = (require :: any)(Shared.Util.Signal)

local ClientState = {
	-- Latest values (nil until first received). Typed loosely here; cast to
	-- Protocol.ProfileSync / Protocol.RunState / SimTypes.Snapshot at use.
	profileSync = nil :: any,
	runState = nil :: any,
	snapshot = nil :: any, -- most recent decoded snapshot
	localPlayerId = 0, -- Players.LocalPlayer.UserId

	-- Server -> client (fired by NetController)
	profileChanged = Signal.new(), -- (sync: Protocol.ProfileSync)
	runStateChanged = Signal.new(), -- (state: Protocol.RunState)
	snapshotReceived = Signal.new(), -- (snapshot: SimTypes.Snapshot, receivedAt: number)
	simEvent = Signal.new(), -- (event: SimTypes.SimEvent) one fire per event, in order
	notified = Signal.new(), -- (message: string, kind: Protocol.NotifyKind)

	-- Client intents (fired by UI or input; handled by InputController, which
	-- owns aiming and sends the remote)
	castRequested = Signal.new(), -- (slot: number)
	dashRequested = Signal.new(), -- ()

	-- UI navigation and combat state (owned by the UI controllers)
	openPanelRequested = Signal.new(), -- (panel: "Inventory" | "Skills")
	combatChanged = Signal.new(), -- (inCombat: boolean) set by HudController
	inCombat = false,

	-- Client-only presentation state
	menuOpenChanged = Signal.new(), -- (open: boolean) true while a full-screen menu covers play
	menuOpen = false,
}

function ClientState.setMenuOpen(open: boolean)
	if ClientState.menuOpen ~= open then
		ClientState.menuOpen = open
		ClientState.menuOpenChanged:fire(open)
	end
end

return ClientState
