--!strict
-- Shared helpers for the Sim specs: worlds, characters, stepping, events.

local Classes = require("../../src/shared/Data/Classes")
local ItemGen = require("../../src/shared/Logic/ItemGen")
local Profile = require("../../src/shared/Logic/Profile")
local Rng = require("../../src/shared/Logic/Rng")
local Runs = require("../../src/shared/Data/Runs")
local SimTypes = require("../../src/shared/Sim/SimTypes")
local StateTypes = require("../../src/shared/Sim/StateTypes")
local Types = require("../../src/shared/Types")
local World = require("../../src/shared/Sim/World")

local Fixtures = {}

export type World = World.World

-- A world on AshenFields1 (or `runDef`) with a deterministic uid counter.
function Fixtures.world(seed: number, runDef: Types.RunDef?): World
	local counter = 0
	return World.new({
		runDef = runDef or Runs.AshenFields1,
		seed = seed,
		mintUid = function(): string
			counter += 1
			return `item{counter}`
		end,
	})
end

-- Same as `world` but with the first arena emptied (unit tests place enemies).
function Fixtures.emptyWorld(seed: number, runDef: Types.RunDef?): World
	local w = Fixtures.world(seed, runDef)
	w.state.enemies = {}
	w.state.packs = {}
	w.state.cleared = true -- no portal in unit tests unless asked for
	return w
end

function Fixtures.settings(): Types.PlayerSettings
	return { lootFilter = "All", autoSalvageCommon = false, effectsQuality = 2 }
end

-- A rolled ApprenticeWand (the Arcanist starter weapon).
function Fixtures.wand(uid: string): Types.ItemInstance
	local rng = Rng.new(7)
	for _ = 1, 500 do
		local item =
			ItemGen.roll(rng, { areaLevel = 1, class = "Arcanist", kind = "Weapon", uid = uid })
		if item.base == "ApprenticeWand" then
			return item
		end
	end
	error("could not roll an ApprenticeWand")
end

-- Level-1 Arcanist from Profile.newCharacter with a wand equipped.
function Fixtures.character(): Types.CharacterData
	local char = Profile.newCharacter(Classes.Arcanist)
	char.equipment.Weapon = Fixtures.wand("wand")
	return char
end

function Fixtures.addArcanist(
	w: World,
	id: number,
	char: Types.CharacterData?,
	settings: Types.PlayerSettings?
): StateTypes.PlayerState
	w:addPlayer(id, {
		character = char or Fixtures.character(),
		classDef = Classes.Arcanist,
		settings = settings or Fixtures.settings(),
	})
	local p = w:getPlayer(id)
	assert(p ~= nil, "player missing")
	return p
end

function Fixtures.run(w: World, seconds: number, dt: number?)
	local step = dt or 0.05
	for _ = 1, math.floor(seconds / step + 0.5) do
		w:step(step)
	end
end

-- Events of one kind from a drained list.
function Fixtures.ofKind(events: { SimTypes.SimEvent }, kind: string): { any }
	local out = {}
	for _, e in events do
		if e.kind == kind then
			table.insert(out, e)
		end
	end
	return out
end

-- Keeps a player in place and away from potions / regen surprises.
function Fixtures.place(p: StateTypes.PlayerState, x: number, y: number)
	p.x, p.y = x, y
end

return Fixtures
