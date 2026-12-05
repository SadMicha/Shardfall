--!strict
-- Greybox look of the whole UI: one place for colours, spacing, corners,
-- fonts and text sizes. Every panel and control is built from these values
-- (via UI/Kit) so nothing looks bolted on. Dark and calm; one accent colour
-- per damage type; red is reserved for the health bar, enemy-attack markers
-- and the "worse" arrow of an item comparison.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared: any = ReplicatedStorage:WaitForChild("Shared")
local Rarities = (require :: any)(Shared.Data.Rarities) :: { [string]: { color: number } }

-- 0xRRGGBB (the format of all colour data) -> Color3.
local function color(hex: number): Color3
	return Color3.fromRGB(
		bit32.band(bit32.rshift(hex, 16), 0xFF),
		bit32.band(bit32.rshift(hex, 8), 0xFF),
		bit32.band(hex, 0xFF)
	)
end

local Theme = {}

Theme.color = color

Theme.colors = table.freeze({
	backdrop = color(0x0B0C10), -- full-screen dimmer (used with transparency)
	panel = color(0x181B22),
	panelRaised = color(0x232733),
	panelSunken = color(0x101217),
	stroke = color(0x3A4154),
	strokeSoft = color(0x2A3040),
	text = color(0xE8E6E0),
	textDim = color(0x9AA1B2),
	textDisabled = color(0x626A7C),
	primary = color(0x4A6FA5), -- main call-to-action fill
	primaryText = color(0xF4F6FA),
	warning = color(0xE0A030), -- amber: warnings, confirm
	good = color(0x6BD44A), -- comparison up arrow (venom green)
	bad = color(0xE0504A), -- comparison down arrow
	health = color(0xC8423C), -- the only red accent
	mana = color(0x3E7BE0),
	xp = color(0x8FA3C7),
	selected = color(0xFFFFFF),
	slotEmpty = color(0x1D2029),
})

-- One accent per damage type (concept: Fire ember, Cold frost, Lightning
-- storm, Poison venom, Void violet). Physical is neutral grey.
local damageTypes: { [string]: Color3 } = {
	Physical = color(0xC8CCD6),
	Fire = color(0xFF7A2E),
	Cold = color(0x4FD8FF),
	Lightning = color(0xFFD84A),
	Poison = color(0x6BD44A),
	Void = color(0x9B5CFF),
}
Theme.damageTypes = table.freeze(table.clone(damageTypes))

Theme.spacing = table.freeze({ xs = 4, sm = 8, md = 12, lg = 16 })

Theme.cornerRadius = 8 -- every panel, button and slot
Theme.strokeThickness = 1
Theme.minTouch = 50 -- design pixels; ~44 real pixels at the smallest UI scale

Theme.font = Enum.Font.GothamMedium
Theme.fontBold = Enum.Font.GothamBold

Theme.textSize = table.freeze({ small = 13, body = 15, label = 17, title = 22, huge = 32 })

-- UIScale rules (see Kit.screenGui): the design area is at least
-- referenceSize big, scaled up for large screens, never below minScale.
Theme.scale = table.freeze({
	reference = Vector2.new(880, 400),
	min = 0.85,
	max = 1.8,
})

local FALLBACK_RARITY = color(0xD8D2C4)
local rarityColors: { [string]: Color3 } = {}
for id, def in Rarities do
	rarityColors[id] = color(def.color)
end

function Theme.rarityColor(rarity: string): Color3
	return rarityColors[rarity] or FALLBACK_RARITY
end

function Theme.damageTypeColor(damageType: string): Color3
	return damageTypes[damageType] or damageTypes.Physical
end

return Theme
