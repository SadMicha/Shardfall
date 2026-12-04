--!strict
-- Kill rewards and personal loot. Every party member gets their own XP,
-- their own item roll and their own gold; items lie on the ground for
-- their owner only and are picked up automatically.

local Config = require("../Config")
local Core = require("./Core")
local Inventory = require("../Logic/Inventory")
local ItemGen = require("../Logic/ItemGen")
local Leveling = require("../Logic/Leveling")
local Players = require("./Players")
local Rarities = require("../Data/Rarities")
local StateTypes = require("./StateTypes")
local Tuning = require("./Tuning")
local Types = require("../Types")

type State = StateTypes.State
type PlayerState = StateTypes.PlayerState

local Loot = {}

function Loot.quantityMult(state: State): number
	return 1 + Config.PARTY_QUANTITY_PER_EXTRA_PLAYER * math.max(0, #state.playerList - 1)
end

function Loot.spawnDrop(
	state: State,
	p: PlayerState,
	item: Types.ItemInstance,
	x: number,
	y: number
)
	local angle = state.lootRng:nextRange(0, 2 * math.pi)
	local r = Tuning.DROP_SCATTER * math.sqrt(state.lootRng:nextFloat())
	local dx, dy = Core.clampToArena(state, x + math.cos(angle) * r, y + math.sin(angle) * r)
	local drop: StateTypes.DropState =
		{ id = Core.nextId(state), owner = p.id, item = item, x = dx, y = dy, done = false }
	table.insert(state.drops, drop)
	Core.emit(state, {
		kind = "DropSpawned",
		to = p.id,
		drop = drop.id,
		x = dx,
		y = dy,
		uid = item.uid,
		base = item.base,
		rarity = item.rarity,
	})
end

-- XP for one player; level-ups recompute stats and refill health and mana.
function Loot.grantXp(state: State, p: PlayerState, baseXp: number)
	local character = p.character
	local amount = Leveling.enemyXp(baseXp, state.runDef.areaLevel, character.level)
	if amount <= 0 then
		return
	end
	local gained = Leveling.addXp(character, amount)
	local xp, level = character.xp, character.level
	Core.emit(state, { kind = "XpGained", to = p.id, amount = amount, xp = xp, level = level })
	if gained > 0 then
		Players.recompute(p)
		if not p.dead then
			p.health, p.mana = p.maxHealth, p.maxMana
		end
		Core.emit(state, { kind = "LevelUp", player = p.id, level = character.level })
	end
end

-- Rewards for one kill, for every party member (alive or dead).
function Loot.onKill(state: State, enemy: StateTypes.EnemyState)
	local def = enemy.def
	local areaLevel = state.runDef.areaLevel
	local baseXp = def.xp * (if enemy.elite then Tuning.ELITE_XP_MULT else 1)
	local quantity = Loot.quantityMult(state)
	for _, p in state.playerList do
		Loot.grantXp(state, p, baseXp)
		local items = ItemGen.rollDrops(state.lootRng, {
			areaLevel = areaLevel,
			class = p.classDef.id,
			quantityMult = quantity,
			isElite = enemy.elite,
			isBoss = def.isBoss,
			mintUid = state.mintUid,
		})
		for _, item in items do
			Loot.spawnDrop(state, p, item, enemy.x, enemy.y)
		end
		local gold = ItemGen.goldFor(state.lootRng, areaLevel, enemy.elite, def.isBoss)
		Core.emit(state, { kind = "Gold", to = p.id, amount = gold })
	end
end

-- Auto-pickup: salvage Commons (setting), skip filtered items, add the rest.
function Loot.updatePickup(state: State)
	local r2 = Config.PICKUP_RADIUS * Config.PICKUP_RADIUS
	for _, drop in state.drops do
		if not drop.done then
			local p = state.players[drop.owner]
			if p == nil then
				drop.done = true
			elseif not p.dead and Core.dist2(p.x, p.y, drop.x, drop.y) <= r2 then
				local item = drop.item
				if p.settings.autoSalvageCommon and item.rarity == "Common" then
					drop.done = true
					local rarity = Rarities[item.rarity]
					Core.emit(state, {
						kind = "Salvaged",
						to = p.id,
						drop = drop.id,
						uid = item.uid,
						dust = if rarity then rarity.salvageDust else 0,
					})
				elseif
					Inventory.passesFilter(item, p.settings.lootFilter, p.character, p.classDef)
				then
					local ok, err = Inventory.add(p.character, item)
					if ok then
						drop.done = true
						Core.emit(
							state,
							{ kind = "ItemPickedUp", to = p.id, drop = drop.id, item = item }
						)
					elseif err == "InventoryFull" then
						if state.time >= p.nextInventoryFull then
							p.nextInventoryFull = state.time + Tuning.INVENTORY_FULL_INTERVAL
							Core.emit(state, { kind = "InventoryFull", to = p.id })
						end
					else
						drop.done = true -- duplicate uid: never give the same item twice
					end
				end
			end
		end
	end
end

return table.freeze(Loot)
