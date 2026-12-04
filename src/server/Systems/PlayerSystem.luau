--!strict
-- Player glue: starter items for new profiles, server-wide item uids,
-- ProfileSync (coalesced per frame), Notify, and the loadout / inventory
-- remotes. Roblox-facing: cannot run under Lune.
--
-- MID-RUN POLICY: equipment and loadout changes (EquipItem, UnequipItem,
-- SalvageItem, SetSkillSlot, SetRune, SetPotion) are only accepted while
-- the player's phase is Menu, Completed or Failed; during "Running" they are
-- rejected with a Warning Notify. SetLootFilter is always accepted (the
-- simulation reads the same settings table, so it applies immediately).
-- After a successful change in Completed/Failed the live world re-reads the
-- character (RunSystem.refreshPlayer).
--
-- Every handler: RemoteGuard (rate limit + type/range validation) -> profile
-- loaded? -> phase allowed? -> pure rule (Inventory / Loadout) -> markDirty,
-- refresh, sync. No client value is written to the profile without passing
-- through a pure rule that checks it against server data.

local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Shared

local Classes = require(Shared.Data.Classes)
local Config = require(Shared.Config)
local Inventory = require(Shared.Logic.Inventory)
local ItemBases = require(Shared.Data.ItemBases)
local Leveling = require(Shared.Logic.Leveling)
local Loadout = require(Shared.Logic.Loadout)
local Profile = require(Shared.Logic.Profile)
local Protocol = require(Shared.Net.Protocol)
local Rarities = require(Shared.Data.Rarities)
local Stats = require(Shared.Logic.Stats)
local Types = require(Shared.Types)
local Validate = require(Shared.Logic.Validate)

local DataSystem = require(script.Parent.DataSystem)
local RemoteGuard = require(script.Parent.Parent.Net.RemoteGuard)

type PlayerProfile = Types.PlayerProfile
type CharacterData = Types.CharacterData

-- The part of RunSystem this module uses (required in init(): RunSystem
-- requires this module too).
type RunSystemApi = {
	getPhase: (player: Player) -> Protocol.RunPhase,
	refreshPlayer: (player: Player) -> (),
	sendRunState: (player: Player) -> (),
}

local MAX_UID_LENGTH = 64
local MAX_ID_LENGTH = 64
-- The same Notify text is not repeated to a player more often than this.
local NOTIFY_REPEAT_SECONDS = 1.5
-- syncSoon() sends at most one ProfileSync per player this often.
local SYNC_THROTTLE_SECONDS = 2

-- Mirrors of Types.GearSlot / Types.LootFilter for runtime checks.
local GEAR_SLOTS: { Types.GearSlot } =
	{ "Weapon", "OffHand", "Helmet", "Chest", "Gloves", "Boots", "Amulet", "Ring1", "Ring2" }
local LOOT_FILTERS: { Types.LootFilter } = { "All", "MagicUp", "RareUp", "UpgradesOnly" }

local MESSAGES: { [string]: string } = {
	Running = "You can't change your gear or skills during a run.",
	InventoryFull = "Your inventory is full.",
	LevelTooLow = "Your level is too low for that item.",
	WrongSlot = "That item doesn't fit there.",
	Equipped = "Unequip that item first.",
	SlotLocked = "That slot isn't unlocked yet.",
	NotOwned = "You don't own that skill.",
	WrongClass = "Your class can't use that skill.",
	NotSlottable = "That skill can't be put on the skill bar.",
	Duplicate = "That is already in another slot.",
	RuneDoesNotFit = "That rune doesn't fit this skill.",
	NoRuneLeft = "You have no free copy of that rune.",
	EmptySlot = "Put a skill in that slot first.",
}

local PlayerSystem = {}

local RunSystem: RunSystemApi? = nil
local readyPlayers: { [Player]: boolean } = {}
local pendingSync: { [Player]: boolean } = {}
local syncScheduled = false
local lastSyncAt: { [Player]: number } = {}
local throttledSync: { [Player]: boolean } = {}
local lastNotify: { [Player]: { [string]: number } } = {}

----------------------------------------------------------------------
-- Helpers
----------------------------------------------------------------------

function PlayerSystem.mintUid(): string
	return HttpService:GenerateGUID(false)
end

function PlayerSystem.isReady(player: Player): boolean
	return readyPlayers[player] == true
end

-- Notify (message, kind). The same message to the same player is dropped
-- if it was sent less than NOTIFY_REPEAT_SECONDS ago.
function PlayerSystem.notify(player: Player, message: string, kind: Protocol.NotifyKind)
	if player.Parent == nil then
		return
	end
	local now = os.clock()
	local sent = lastNotify[player]
	if sent == nil then
		sent = {}
		lastNotify[player] = sent
	end
	local last = sent[message]
	if last and now - last < NOTIFY_REPEAT_SECONDS then
		return
	end
	sent[message] = now
	RemoteGuard.fire("Notify", player, message, kind)
end

local function warnPlayer(player: Player, err: string?)
	local message = if err then MESSAGES[err] else nil
	if message then
		PlayerSystem.notify(player, message, "Warning")
	end
end

local function buildSync(profile: PlayerProfile): Protocol.ProfileSync?
	local char = profile.characters[profile.activeCharacter]
	local classDef = if char then Classes[char.class] else nil
	if char == nil or classDef == nil then
		return nil
	end
	return {
		profile = Profile.clientView(profile),
		stats = Stats.compute(classDef, char.level, char.equipment),
		xpToNext = Leveling.xpForLevel(char.level),
	}
end

local function flushSyncs()
	syncScheduled = false
	for player in pendingSync do
		pendingSync[player] = nil
		if player.Parent ~= nil and readyPlayers[player] then
			local profile = DataSystem.getProfile(player)
			if profile then
				local sync = buildSync(profile)
				if sync then
					RemoteGuard.fire("ProfileSync", player, sync)
					lastSyncAt[player] = os.clock()
					-- This sync covers any throttled one still waiting.
					throttledSync[player] = nil
				end
			end
		end
	end
end

-- Queues a ProfileSync for `player`; all calls in one frame send one sync
-- (deferred to the end of the current resumption cycle).
function PlayerSystem.sync(player: Player)
	pendingSync[player] = true
	if not syncScheduled then
		syncScheduled = true
		task.defer(flushSyncs)
	end
end

-- Throttled sync for frequent, low-value changes (gold, xp): the client
-- already sees those numbers in its private SimEvents. Sends at most one
-- ProfileSync per SYNC_THROTTLE_SECONDS per player; one delayed thread per
-- player at most.
function PlayerSystem.syncSoon(player: Player)
	if throttledSync[player] then
		return
	end
	throttledSync[player] = true
	local wait = math.max(0, (lastSyncAt[player] or 0) + SYNC_THROTTLE_SECONDS - os.clock())
	task.delay(wait, function()
		if throttledSync[player] then
			throttledSync[player] = nil
			PlayerSystem.sync(player)
		end
	end)
end

local function runSystem(): RunSystemApi
	local rs = RunSystem
	assert(rs, "PlayerSystem used before init()")
	return rs
end

-- Profile + active character of a player whose profile is loaded.
local function loaded(player: Player): (PlayerProfile?, CharacterData?)
	local profile = DataSystem.getProfile(player)
	if profile == nil then
		return nil, nil
	end
	return profile, profile.characters[profile.activeCharacter]
end

-- True when gear / loadout may change now; otherwise notifies.
local function canEditLoadout(player: Player): boolean
	if runSystem().getPhase(player) == "Running" then
		warnPlayer(player, "Running")
		return false
	end
	return true
end

local function applied(player: Player)
	DataSystem.markDirty(player)
	runSystem().refreshPlayer(player)
	PlayerSystem.sync(player)
end

----------------------------------------------------------------------
-- Starter items
----------------------------------------------------------------------

-- A Common, affix-less copy of `baseId`. ItemGen.roll can force a kind but
-- not a specific base, so the starter weapon is built directly.
local function starterItem(baseId: string): Types.ItemInstance
	local base = ItemBases[baseId]
	assert(base, `starter weapon base "{baseId}" does not exist`)
	local common = Rarities.Common
	return {
		uid = PlayerSystem.mintUid(),
		base = base.id,
		ilvl = math.max(1, base.minLevel),
		rarity = "Common",
		affixes = {},
		stability = common.stability,
	}
end

-- DataSystem.onNewProfile: equips the class starter weapon on every
-- character without a weapon. Builds everything first and only then writes,
-- so an error leaves the profile untouched (DataSystem then kicks and saves
-- nothing).
local function onNewProfile(_player: Player, profile: PlayerProfile)
	local grants: { { char: CharacterData, slot: Types.GearSlot, item: Types.ItemInstance } } = {}
	for _, char in profile.characters do
		if char.equipment.Weapon == nil then
			local classDef = Classes[char.class]
			assert(classDef, `unknown class "{char.class}"`)
			local item = starterItem(classDef.starterWeapon)
			local base = ItemBases[item.base]
			local slots = Inventory.slotsFor(base.kind)
			assert(slots and slots[1] == "Weapon", "starter weapon is not a Weapon")
			table.insert(grants, { char = char, slot = slots[1], item = item })
		end
	end
	for _, grant in grants do
		grant.char.equipment[grant.slot] = grant.item
	end
end

----------------------------------------------------------------------
-- Validators (pure, receive the raw remote arguments)
----------------------------------------------------------------------

local function isId(v: any): boolean
	return Validate.isString(v, MAX_ID_LENGTH)
end

local function validEquip(uid: any, slot: any): boolean
	return Validate.isString(uid, MAX_UID_LENGTH)
		and uid ~= ""
		and (slot == nil or Validate.isOneOf(slot, GEAR_SLOTS))
end

local function validUnequip(slot: any): boolean
	return Validate.isOneOf(slot, GEAR_SLOTS)
end

local function validSalvage(uid: any): boolean
	return Validate.isString(uid, MAX_UID_LENGTH) and uid ~= ""
end

local function validSkillSlot(slot: any, skillId: any): boolean
	return Validate.isInteger(slot, 1, Config.SKILL_SLOTS) and isId(skillId)
end

local function validRune(slot: any, socket: any, runeId: any): boolean
	return Validate.isInteger(slot, 1, Config.SKILL_SLOTS)
		and Validate.isInteger(socket, 1, 16)
		and isId(runeId)
end

local function validPotion(slot: any, potionId: any, threshold: any): boolean
	return Validate.isInteger(slot, 1, Config.POTION_SLOTS)
		and isId(potionId)
		and Validate.isNumberInRange(threshold, Loadout.MIN_THRESHOLD, Loadout.MAX_THRESHOLD)
end

local function validFilter(filter: any): boolean
	return Validate.isOneOf(filter, LOOT_FILTERS)
end

local function noArgs(): boolean
	return true
end

----------------------------------------------------------------------
-- Handlers (arguments already validated)
----------------------------------------------------------------------

local function onClientReady(player: Player)
	readyPlayers[player] = true
	if DataSystem.getProfile(player) then
		PlayerSystem.sync(player)
		runSystem().sendRunState(player)
	end
	-- Otherwise profileLoaded sends both.
end

local function onEquip(player: Player, uid: string, slot: Types.GearSlot?)
	local _, char = loaded(player)
	if char == nil or not canEditLoadout(player) then
		return
	end
	local ok, err = Inventory.equip(char, uid, slot)
	if not ok then
		warnPlayer(player, err)
		return
	end
	applied(player)
end

local function onUnequip(player: Player, slot: Types.GearSlot)
	local _, char = loaded(player)
	if char == nil or not canEditLoadout(player) then
		return
	end
	local ok, err = Inventory.unequip(char, slot)
	if not ok then
		warnPlayer(player, err)
		return
	end
	applied(player)
end

local function onSalvage(player: Player, uid: string)
	local profile, char = loaded(player)
	if profile == nil or char == nil or not canEditLoadout(player) then
		return
	end
	local ok, dust, err = Inventory.salvage(char, uid)
	if not ok then
		warnPlayer(player, err)
		return
	end
	if Validate.isNumberInRange(dust, 0, math.huge) then
		profile.shardDust += dust
	end
	applied(player)
end

local function onSetSkillSlot(player: Player, slot: number, skillId: string)
	local _, char = loaded(player)
	if char == nil or not canEditLoadout(player) then
		return
	end
	local ok, err = Loadout.setSkillSlot(char, slot, skillId)
	if not ok then
		warnPlayer(player, err)
		return
	end
	applied(player)
end

local function onSetRune(player: Player, slot: number, socket: number, runeId: string)
	local _, char = loaded(player)
	if char == nil or not canEditLoadout(player) then
		return
	end
	local ok, err = Loadout.setRune(char, slot, socket, runeId)
	if not ok then
		warnPlayer(player, err)
		return
	end
	applied(player)
end

local function onSetPotion(player: Player, slot: number, potionId: string, threshold: number)
	local _, char = loaded(player)
	if char == nil or not canEditLoadout(player) then
		return
	end
	local ok, err = Loadout.setPotion(char, slot, potionId, threshold)
	if not ok then
		warnPlayer(player, err)
		return
	end
	applied(player)
end

local function onSetLootFilter(player: Player, filter: Types.LootFilter)
	local profile = DataSystem.getProfile(player)
	if profile == nil or profile.settings.lootFilter == filter then
		return
	end
	-- The world holds this same settings table: no refresh needed.
	profile.settings.lootFilter = filter
	DataSystem.markDirty(player)
	PlayerSystem.sync(player)
end

----------------------------------------------------------------------
-- Lifecycle
----------------------------------------------------------------------

function PlayerSystem.init()
	Players.CharacterAutoLoads = false
	-- The hook first: nothing below may keep new profiles from getting their
	-- starter weapon (DataSystem also refuses new profiles without a hook).
	DataSystem.onNewProfile = onNewProfile
	RunSystem = (require :: any)(script.Parent.RunSystem) :: RunSystemApi
end

function PlayerSystem.start()
	RemoteGuard.on("ClientReady", noArgs, onClientReady)
	RemoteGuard.on("EquipItem", validEquip, onEquip)
	RemoteGuard.on("UnequipItem", validUnequip, onUnequip)
	RemoteGuard.on("SalvageItem", validSalvage, onSalvage)
	RemoteGuard.on("SetSkillSlot", validSkillSlot, onSetSkillSlot)
	RemoteGuard.on("SetRune", validRune, onSetRune)
	RemoteGuard.on("SetPotion", validPotion, onSetPotion)
	RemoteGuard.on("SetLootFilter", validFilter, onSetLootFilter)

	DataSystem.profileLoaded:connect(function(player: Player, _profile: PlayerProfile)
		if readyPlayers[player] then
			PlayerSystem.sync(player)
			runSystem().sendRunState(player)
		end
	end)

	Players.PlayerRemoving:Connect(function(player: Player)
		readyPlayers[player] = nil
		pendingSync[player] = nil
		lastNotify[player] = nil
		lastSyncAt[player] = nil
		throttledSync[player] = nil
	end)
end

return PlayerSystem
