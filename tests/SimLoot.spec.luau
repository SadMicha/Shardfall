--!strict
local Combat = require("../src/shared/Sim/Combat")
local Config = require("../src/shared/Config")
local Enemies = require("../src/shared/Sim/Enemies")
local Fixtures = require("./lib/SimFixtures")
local ItemGen = require("../src/shared/Logic/ItemGen")
local Leveling = require("../src/shared/Logic/Leveling")
local Loot = require("../src/shared/Sim/Loot")
local Rarities = require("../src/shared/Data/Rarities")
local Rng = require("../src/shared/Logic/Rng")
local SimTypes = require("../src/shared/Sim/SimTypes")
local StateTypes = require("../src/shared/Sim/StateTypes")
local TestKit = require("./lib/TestKit")
local Tuning = require("../src/shared/Sim/Tuning")
local Types = require("../src/shared/Types")

type World = Fixtures.World

local function item(rarity: Types.Rarity, uid: string): Types.ItemInstance
	return ItemGen.roll(Rng.new(#uid), { areaLevel = 1, rarity = rarity, uid = uid })
end

local function setup(seed: number, settings: Types.PlayerSettings?): (World, StateTypes.PlayerState)
	local w = Fixtures.emptyWorld(seed)
	local p = Fixtures.addArcanist(w, 1, nil, settings)
	Fixtures.place(p, 10, 15)
	p.basicTimer = math.huge
	w:drainEvents()
	return w, p
end

local function privateTo(events: { SimTypes.SimEvent }, kind: string, id: number): { any }
	local out = {}
	for _, e in Fixtures.ofKind(events, kind) do
		if e.to == id then
			table.insert(out, e)
		end
	end
	return out
end

return function(t: TestKit.T)
	t.test("loot is personal: separate rolls, private events, owner-only pickup", function()
		local w, p1 = setup(1)
		local p2 = Fixtures.addArcanist(w, 2)
		p2.basicTimer = math.huge
		Fixtures.place(p2, 10, 20)
		w:drainEvents()
		local elite = Enemies.spawn(w.state, "Cinderling", 60, 15, { "Hasted" })
		Combat.killEnemy(w.state, elite, true, false)
		w:step(0.05)
		local events = w:drainEvents()
		local d1, d2 = privateTo(events, "DropSpawned", 1), privateTo(events, "DropSpawned", 2)
		t.expect(#d1 >= 1 and #d2 >= 1, "an elite always drops for each player")
		t.equal(#d1 + #d2, #Fixtures.ofKind(events, "DropSpawned"), "every drop is private")
		t.expect(d1[1].uid ~= d2[1].uid, "separate items")
		t.equal(#privateTo(events, "Gold", 1), 1, "gold for player 1")
		t.equal(#privateTo(events, "Gold", 2), 1, "gold for player 2")
		t.equal(#privateTo(events, "XpGained", 2), 1, "xp for player 2")

		-- Player 1 stands on player 2's drop: nothing happens.
		local drop2 = d2[1]
		Fixtures.place(p1, drop2.x, drop2.y)
		Fixtures.place(p2, 100, 5)
		w:step(0.05)
		for _, e in Fixtures.ofKind(w:drainEvents(), "ItemPickedUp") do
			t.expect(e.item.uid ~= drop2.uid and e.to == 1, "never someone else's")
		end
		Fixtures.place(p2, drop2.x, drop2.y)
		w:step(0.05)
		local picked = privateTo(w:drainEvents(), "ItemPickedUp", 2)
		local found = false
		for _, e in picked do
			found = found or e.item.uid == drop2.uid
		end
		t.expect(found, "owner picks it up")
		t.expect(#p2.character.inventory >= 1, "in the inventory")
	end)

	t.test("auto-salvage Commons, loot filter leaves items on the ground", function()
		local settings = Fixtures.settings()
		settings.autoSalvageCommon = true
		settings.lootFilter = "RareUp"
		local w, p = setup(2, settings)
		Loot.spawnDrop(w.state, p, item("Common", "c1"), 40, 15)
		Loot.spawnDrop(w.state, p, item("Magic", "m1"), 40, 15)
		Loot.spawnDrop(w.state, p, item("Rare", "r1"), 40, 15)
		Fixtures.place(p, 40, 15)
		w:step(0.05)
		local events = w:drainEvents()
		local salvaged = privateTo(events, "Salvaged", 1)
		t.equal(#salvaged, 1)
		t.equal(salvaged[1].dust, Rarities.Common.salvageDust)
		local picked = privateTo(events, "ItemPickedUp", 1)
		t.equal(#picked, 1)
		t.equal(picked[1].item.uid, "r1")
		t.equal(#w.state.drops, 1, "the magic item stays on the ground")
		t.equal(#p.character.inventory, 1)
	end)

	t.test("full inventory: the drop stays, InventoryFull at most every few seconds", function()
		local w, p = setup(3)
		for i = 1, Config.INVENTORY_SIZE do
			table.insert(p.character.inventory, item("Magic", `inv{i}`))
		end
		Loot.spawnDrop(w.state, p, item("Rare", "late"), 40, 15)
		Fixtures.place(p, 40, 15)
		Fixtures.run(w, Tuning.INVENTORY_FULL_INTERVAL - 0.5)
		t.equal(#privateTo(w:drainEvents(), "InventoryFull", 1), 1, "once")
		t.equal(#w.state.drops, 1, "still on the ground")
		Fixtures.run(w, 1)
		t.equal(#privateTo(w:drainEvents(), "InventoryFull", 1), 1, "again after the interval")
		table.remove(p.character.inventory, 1)
		w:step(0.05)
		t.equal(#privateTo(w:drainEvents(), "ItemPickedUp", 1), 1, "picked up once there is room")
	end)

	t.test("xp for every party member, level-up recomputes and refills", function()
		local w, p = setup(4)
		local q = Fixtures.addArcanist(w, 2)
		Combat.damagePlayer(w.state, q, 1e6, "Void", false)
		w:drainEvents()
		local maxHealth = p.maxHealth
		p.health = 10
		Loot.grantXp(w.state, p, Leveling.xpForLevel(1) + 5)
		t.equal(p.character.level, 2)
		t.equal(p.character.xp, 5)
		t.expect(p.maxHealth > maxHealth, "stats recomputed")
		t.equal(p.health, p.maxHealth, "refilled")
		local levelUps = Fixtures.ofKind(w:drainEvents(), "LevelUp")
		t.equal(#levelUps, 1)
		t.equal(levelUps[1].level, 2)

		local e = Enemies.spawn(w.state, "Cinderling", 60, 15)
		Combat.killEnemy(w.state, e, true, false)
		w:step(0.05)
		t.equal(q.character.xp, 6, "the dead party member gets xp too")
	end)

	t.test("party size raises item quantity", function()
		local w = setup(5)
		t.near(Loot.quantityMult(w.state), 1, 1e-9)
		Fixtures.addArcanist(w, 2)
		Fixtures.addArcanist(w, 3)
		t.near(Loot.quantityMult(w.state), 1 + 2 * Config.PARTY_QUANTITY_PER_EXTRA_PLAYER, 1e-9)
	end)
end
