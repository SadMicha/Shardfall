--!strict
-- Greybox colours of the renderer. Colour has a job (concept "Camera and
-- art style"): ember orange = fire, frost cyan = cold, storm yellow =
-- lightning, venom green = poison/DoT, void violet = elites/bosses,
-- red ground markers = incoming enemy attack, always and only.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Types = require(ReplicatedStorage.Shared.Types)

local function rgb(hex: number): Color3
	return Color3.fromRGB(
		bit32.band(bit32.rshift(hex, 16), 255),
		bit32.band(bit32.rshift(hex, 8), 255),
		bit32.band(hex, 255)
	)
end

local Palette = {}

Palette.rgb = rgb

Palette.damage = table.freeze({
	Physical = rgb(0xE8E2D4),
	Fire = rgb(0xFF7A2E), -- ember orange
	Cold = rgb(0x4FD8FF), -- frost cyan
	Lightning = rgb(0xFFE04A), -- storm yellow
	Poison = rgb(0x6CE04A), -- venom green
	Void = rgb(0x9B5CFF), -- void violet
} :: { [Types.DamageType]: Color3 })

Palette.status = table.freeze({
	Chill = rgb(0x8FE6FF),
	Freeze = rgb(0x4FD8FF),
	Burn = rgb(0xFF7A2E),
	Poison = rgb(0x6CE04A),
	Shock = rgb(0xFFE04A),
} :: { [Types.StatusKind]: Color3 })

Palette.telegraph = rgb(0xE0302A) -- the ONLY use of this red
Palette.void = rgb(0x9B5CFF)
Palette.white = Color3.new(1, 1, 1)
Palette.black = Color3.new(0, 0, 0)
Palette.shadow = rgb(0x05060C)
Palette.dead = rgb(0x5A5E6E)
Palette.crit = rgb(0xFFD84A)
Palette.playerDamage = rgb(0xFF5A5A)
Palette.heal = rgb(0x6CE04A)
Palette.levelUp = rgb(0xFFD84A)
Palette.portal = rgb(0xB48CFF)
Palette.portalCore = rgb(0xE6DCFF)
Palette.hpBack = rgb(0x1A1622)
Palette.hpFill = rgb(0xE24B4B)
Palette.hpFillElite = rgb(0xB07CFF)
Palette.dust = rgb(0xB48CFF)

-- Backdrop: deep navy, slate and violet; everything important glows.
Palette.backdrop = table.freeze({
	sky = rgb(0x0B0E1F),
	farHills = rgb(0x171B36),
	farHillsAlt = rgb(0x221D44),
	ground = rgb(0x262B40),
	groundEdge = rgb(0x3A4060),
	groundFront = rgb(0x1B1F31),
	groundDetail = rgb(0x2E3450),
	foreground = rgb(0x08080F),
	foregroundAlt = rgb(0x120E22),
})

-- Enemy body colours by EnemyDef id (no art yet); unknown ids use `default`.
Palette.enemy = table.freeze({
	Cinderling = rgb(0xB0532E),
	HuskArcher = rgb(0x9C8A5A),
	EmberHound = rgb(0xC4612C),
	BlastHusk = rgb(0xA8783A),
	Cinderseer = rgb(0x8E4A3A),
	ScarecrowKing = rgb(0x7A5A44),
} :: { [string]: Color3 })
Palette.enemyDefault = rgb(0x8A8070)

return table.freeze(Palette)
