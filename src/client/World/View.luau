--!strict
-- Shared view state: where the camera is (written by CameraController each
-- frame, read by the backdrop for parallax) and the screen-shake hook
-- (kicked by the renderer on crits, applied by the camera).

local View = {
	cameraX = 0, -- world X of the camera (without shake)
	cameraY = 0,
	halfWidth = 30, -- half the visible width at Z = 0, studs
	shakeScale = 1, -- from settings.effectsQuality (0 = off)
	trauma = 0, -- 0..1, decays; offset = trauma^2 * max offset
}

-- Adds screen shake (0..1). Ignored when shake is turned off.
function View.kick(amount: number)
	if View.shakeScale <= 0 then
		return
	end
	View.trauma = math.min(1, View.trauma + amount)
end

return View
