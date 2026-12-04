--!strict
-- Predicted state of the local player, written by InputController and read
-- by the renderer and the camera. Client-local; not part of ClientState
-- because only these three controllers use it.

export type LocalPlayerState = {
	hasPosition: boolean, -- false until the server told us where we are
	x: number, -- predicted game position
	y: number,
	offsetX: number, -- visual correction offset (decays to 0); draw at x + offsetX
	offsetY: number,
	aimX: number, -- unit aim direction
	aimY: number,
	moveX: number, -- current move intent (magnitude <= 1)
	moveY: number,
	dead: boolean,
	dashSerial: number, -- increments on every locally predicted dash
	dashFromX: number,
	dashFromY: number,
	dashDirX: number,
	dashDirY: number,
	dashDistance: number,
	arenaWidth: number,
	arenaDepth: number,
}

local LocalPlayer: LocalPlayerState = {
	hasPosition = false,
	x = 0,
	y = 0,
	offsetX = 0,
	offsetY = 0,
	aimX = 1,
	aimY = 0,
	moveX = 0,
	moveY = 0,
	dead = false,
	dashSerial = 0,
	dashFromX = 0,
	dashFromY = 0,
	dashDirX = 1,
	dashDirY = 0,
	dashDistance = 0,
	arenaWidth = 0,
	arenaDepth = 0,
}

return LocalPlayer
