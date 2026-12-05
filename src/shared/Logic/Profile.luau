--!strict
-- Profile schema: defaults, versioned migration, structural validation and
-- reconciliation of saved player data. PURE (runs under Lune): no Roblox
-- globals, no DataStore access. DataSystem owns all I/O and calls, in order:
--
--   Profile.migrate(raw) -> Profile.sanitize(profile) -> Profile.reconcile(profile, classDef)
--
-- Every function here either returns a usable value or (nil, reason). None of
-- them ever "repairs" data by inventing a fresh profile: the caller must treat
-- a nil result as "refuse to load", never as "new player".

local Config = require("../Config")
local Types = require("../Types")

type ClassDef = Types.ClassDef
type CharacterData = Types.CharacterData
type PlayerProfile = Types.PlayerProfile
type PlayerSettings = Types.PlayerSettings
type ItemInstance = Types.ItemInstance
type SkillLoadout = Types.SkillLoadout
type PotionLoadout = Types.PotionLoadout

-- Untyped table shape used only at the raw-data boundary.
type Raw = { [any]: any }

local Profile = {}

-- Starter loadout. Kept here rather than in Config because it is part of the
-- profile schema (a PotionDef id), not a balance number.
local STARTER_POTION = "Life"
local STARTER_POTION_THRESHOLD = 0.5

local DEFAULT_SETTINGS: PlayerSettings = {
	lootFilter = "All",
	autoSalvageCommon = true,
	effectsQuality = 2,
}

-- Mirrors of the string unions in Types (Luau has no runtime reflection).
-- Keep in sync with Types.GearSlot / Types.Rarity / Types.LootFilter.
local GEAR_SLOTS: { Types.GearSlot } = {
	"Weapon",
	"OffHand",
	"Helmet",
	"Chest",
	"Gloves",
	"Boots",
	"Amulet",
	"Ring1",
	"Ring2",
}
local GEAR_SLOT_SET: { [string]: boolean } = {}
for _, slot in GEAR_SLOTS do
	GEAR_SLOT_SET[slot] = true
end

local RARITY_SET: { [string]: boolean } = table.freeze({
	Common = true,
	Magic = true,
	Rare = true,
	Legendary = true,
	Ancient = true,
})

local LOOT_FILTER_SET: { [string]: boolean } = table.freeze({
	All = true,
	MagicUp = true,
	RareUp = true,
	UpgradesOnly = true,
})

----------------------------------------------------------------------
-- Helpers
----------------------------------------------------------------------

-- Deep copy of plain data. Not cycle-safe (saved data never has cycles);
-- metatables and frozen state are not copied, so the result is mutable.
local function deepCopyAny(value: any): any
	if type(value) ~= "table" then
		return value
	end
	local copy = {}
	for k, v in value do
		copy[deepCopyAny(k)] = deepCopyAny(v)
	end
	return copy
end

function Profile.deepCopy<T>(value: T): T
	return deepCopyAny(value)
end

local function emptySkillSlot(): SkillLoadout
	return { skill = "", level = 1, runes = {} }
end

local function emptyPotionSlot(): PotionLoadout
	return { potion = "", threshold = STARTER_POTION_THRESHOLD }
end

local function isFiniteNumber(v: any): boolean
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

local function isNonNegative(v: any): boolean
	return isFiniteNumber(v) and v >= 0
end

local function isInteger(v: any): boolean
	return isFiniteNumber(v) and math.floor(v) == v
end

-- A proper array: only keys 1..n, no holes (JSON truncates at the first hole).
local function isArray(v: any): boolean
	if type(v) ~= "table" then
		return false
	end
	local count = 0
	for k in v do
		if type(k) ~= "number" or not isInteger(k) or k < 1 then
			return false
		end
		count += 1
	end
	-- `#` can report a border below a hole (e.g. keys 1, 3, 5 -> 3), so
	-- verify every index 1..count really holds a value.
	for i = 1, count do
		if v[i] == nil then
			return false
		end
	end
	return true
end

-- A dictionary with string keys only (or empty).
local function isStringKeyed(v: any): boolean
	if type(v) ~= "table" then
		return false
	end
	for k in v do
		if type(k) ~= "string" then
			return false
		end
	end
	return true
end

----------------------------------------------------------------------
-- Defaults
----------------------------------------------------------------------

-- A fresh level-1 character for `classDef`. Starter skills fill the first
-- skill slots (extra starters beyond Config.SKILL_SLOTS are owned but not
-- slotted); the remaining slots are empty. Potion slot 1 holds the starter
-- Life potion; the rest are empty.
--
-- NOTE: this does NOT create the starter weapon. Items must be minted by the
-- server's item roller (unique uid, rolled affixes); DataSystem exposes the
-- `onNewProfile` hook for that.
local function buildCharacter(classId: string, starterSkills: { string }): CharacterData
	local skills: { SkillLoadout } = {}
	for i = 1, Config.SKILL_SLOTS do
		local starter = starterSkills[i]
		if starter then
			skills[i] = { skill = starter, level = 1, runes = {} }
		else
			skills[i] = emptySkillSlot()
		end
	end

	local potions: { PotionLoadout } = {}
	for i = 1, Config.POTION_SLOTS do
		if i == 1 then
			potions[i] = { potion = STARTER_POTION, threshold = STARTER_POTION_THRESHOLD }
		else
			potions[i] = emptyPotionSlot()
		end
	end

	-- table.clone returns an unfrozen copy even of a frozen class def list.
	local ownedSkills = table.clone(starterSkills)

	return {
		class = classId,
		level = 1,
		xp = 0,
		equipment = {},
		inventory = {},
		skills = skills,
		ownedSkills = ownedSkills,
		ownedRunes = {},
		potions = potions,
	}
end

function Profile.newCharacter(classDef: ClassDef): CharacterData
	return buildCharacter(classDef.id, classDef.starterSkills)
end

local function newSettings(): PlayerSettings
	return {
		lootFilter = DEFAULT_SETTINGS.lootFilter,
		autoSalvageCommon = DEFAULT_SETTINGS.autoSalvageCommon,
		effectsQuality = DEFAULT_SETTINGS.effectsQuality,
	}
end

-- A brand-new profile with one character of `classDef`.
function Profile.new(classDef: ClassDef): PlayerProfile
	return {
		version = Config.PROFILE_VERSION,
		gold = 0,
		shardDust = 0,
		characters = { Profile.newCharacter(classDef) },
		activeCharacter = 1,
		settings = newSettings(),
		stats = { runsCompleted = 0, kills = 0, deaths = 0 },
	}
end

----------------------------------------------------------------------
-- Migration
----------------------------------------------------------------------

-- MIGRATIONS[v] turns a version-v profile into a version-(v+1) profile. It
-- receives a private deep copy and may mutate and return it; it must not set
-- `version` (the chain does). To ship v2: bump Config.PROFILE_VERSION to 2
-- and add `[1] = function(data) ... return data end`.
local MIGRATIONS: { [number]: (data: Raw) -> Raw } = {}

-- Brings raw stored data up to Config.PROFILE_VERSION. Returns (nil, reason)
-- for anything it cannot safely migrate, including data written by a NEWER
-- version of the game: the server must refuse to load (and never save) such
-- a profile, otherwise an old server would destroy fields it does not know.
-- The result is a fresh copy; `raw` is never mutated.
function Profile.migrate(raw: any): (PlayerProfile?, string?)
	if type(raw) ~= "table" then
		return nil, `profile is a {type(raw)}, expected a table`
	end
	local version = raw.version
	if not isInteger(version) or version < 1 then
		return nil, `profile has invalid version {tostring(version)}`
	end
	if version > Config.PROFILE_VERSION then
		return nil, `profile version {version} is newer than this server's {Config.PROFILE_VERSION}`
	end

	local okCopy, copied = pcall(deepCopyAny, raw)
	if not okCopy then
		return nil, `profile could not be copied: {tostring(copied)}`
	end
	local data: Raw = copied
	while data.version < Config.PROFILE_VERSION do
		local from: number = data.version
		local step = MIGRATIONS[from]
		if not step then
			return nil, `no migration from profile version {from}`
		end
		local ok, result = pcall(step, data)
		if not ok then
			return nil, `migration from v{from} failed: {tostring(result)}`
		end
		if type(result) ~= "table" then
			return nil, `migration from v{from} returned a {type(result)}`
		end
		data = result
		data.version = from + 1
	end
	return data :: any, nil
end

----------------------------------------------------------------------
-- Validation
----------------------------------------------------------------------

-- Thrown (as a table) by `fail`; anything else caught by sanitize's pcall is
-- an internal bug and is also reported as a refusal.
type SanitizeError = { sanitizeError: string }

local function fail(path: string, message: string): never
	local err: SanitizeError = { sanitizeError = `{path}: {message}` }
	error(err, 0)
end

-- Deepest nesting allowed in saved data (the schema itself needs ~6 levels).
-- Also stops a cyclic table from recursing forever.
local MAX_DEPTH = 16

local function keyPath(path: string, key: any): string
	return if type(key) == "number" then `{path}[{key}]` else `{path}.{tostring(key)}`
end

-- Everything a DataStore can encode: finite numbers, valid UTF-8 strings,
-- booleans, and tables that are either pure arrays or string-keyed. Run over
-- the whole profile (known and unknown fields alike) so no field, including
-- ones this module does not know, can make every later UpdateAsync throw.
local function checkJsonSafe(value: any, path: string, depth: number)
	local kind = type(value)
	if kind == "number" then
		if not isFiniteNumber(value) then
			fail(path, `number {tostring(value)} cannot be saved`)
		end
	elseif kind == "string" then
		if utf8.len(value) == nil then
			fail(path, "string is not valid UTF-8")
		end
	elseif kind == "table" then
		if depth >= MAX_DEPTH then
			fail(path, `nested deeper than {MAX_DEPTH} levels (or cyclic)`)
		end
		if not isArray(value) and not isStringKeyed(value) then
			fail(path, "table mixes key types or is a sparse array")
		end
		for k, v in value do
			if type(k) == "string" and utf8.len(k) == nil then
				fail(path, "key is not valid UTF-8")
			end
			checkJsonSafe(v, keyPath(path, k), depth + 1)
		end
	elseif kind ~= "boolean" then
		fail(path, `a {kind} cannot be saved`)
	end
end

local function checkType(value: any, expected: string, path: string)
	if type(value) ~= expected then
		fail(path, `expected {expected}, got {type(value)}`)
	end
end

local function checkNonNegative(value: any, path: string)
	if not isNonNegative(value) then
		fail(path, `expected a finite number >= 0, got {tostring(value)}`)
	end
end

local function checkInteger(value: any, min: number, max: number, path: string)
	if not isInteger(value) or value < min or value > max then
		fail(path, `expected an integer in {min}..{max}, got {tostring(value)}`)
	end
end

local function checkArray(value: any, path: string)
	if not isArray(value) then
		fail(path, "expected an array")
	end
end

local function checkStringArray(value: any, path: string)
	checkArray(value, path)
	for i, v in value do
		checkType(v, "string", `{path}[{i}]`)
	end
end

local function checkItem(item: any, path: string)
	checkType(item, "table", path)
	checkType(item.uid, "string", `{path}.uid`)
	if item.uid == "" then
		fail(`{path}.uid`, "empty uid")
	end
	checkType(item.base, "string", `{path}.base`)
	checkInteger(item.ilvl, 0, math.huge, `{path}.ilvl`)
	if type(item.rarity) ~= "string" or not RARITY_SET[item.rarity] then
		fail(`{path}.rarity`, `unknown rarity {tostring(item.rarity)}`)
	end
	checkNonNegative(item.stability, `{path}.stability`)
	checkArray(item.affixes, `{path}.affixes`)
	for i, affix in item.affixes do
		local ap = `{path}.affixes[{i}]`
		checkType(affix, "table", ap)
		checkType(affix.id, "string", `{ap}.id`)
		checkInteger(affix.tier, 1, math.huge, `{ap}.tier`)
		-- Affix values may legitimately be negative in future (drawbacks), so
		-- only finiteness is enforced.
		if not isFiniteNumber(affix.value) then
			fail(`{ap}.value`, `expected a finite number, got {tostring(affix.value)}`)
		end
	end
end

-- Optional fields (nil) are allowed everywhere: reconcile fills them. A field
-- that is present must have the right shape.
local function checkCharacter(char: any, path: string)
	checkType(char, "table", path)
	if char.class ~= nil then
		checkType(char.class, "string", `{path}.class`)
	end
	if char.level ~= nil then
		checkInteger(char.level, 1, Config.MAX_LEVEL, `{path}.level`)
	end
	if char.xp ~= nil then
		checkNonNegative(char.xp, `{path}.xp`)
	end
	if char.equipment ~= nil then
		if not isStringKeyed(char.equipment) then
			fail(`{path}.equipment`, "expected a table keyed by gear slot")
		end
		for slot, item in char.equipment do
			if not GEAR_SLOT_SET[slot] then
				fail(`{path}.equipment`, `unknown gear slot {tostring(slot)}`)
			end
			checkItem(item, `{path}.equipment.{slot}`)
		end
	end
	if char.inventory ~= nil then
		checkArray(char.inventory, `{path}.inventory`)
		if #char.inventory > Config.INVENTORY_SIZE then
			fail(
				`{path}.inventory`,
				`{#char.inventory} items exceed INVENTORY_SIZE {Config.INVENTORY_SIZE}`
			)
		end
		for i, item in char.inventory do
			checkItem(item, `{path}.inventory[{i}]`)
		end
	end
	if char.skills ~= nil then
		checkArray(char.skills, `{path}.skills`)
		if #char.skills > Config.SKILL_SLOTS then
			fail(`{path}.skills`, `{#char.skills} entries exceed SKILL_SLOTS`)
		end
		for i, slot in char.skills do
			local sp = `{path}.skills[{i}]`
			checkType(slot, "table", sp)
			checkType(slot.skill, "string", `{sp}.skill`)
			checkInteger(slot.level, 1, math.huge, `{sp}.level`)
			checkStringArray(slot.runes, `{sp}.runes`)
		end
	end
	if char.ownedSkills ~= nil then
		checkStringArray(char.ownedSkills, `{path}.ownedSkills`)
	end
	if char.ownedRunes ~= nil then
		if not isStringKeyed(char.ownedRunes) then
			fail(`{path}.ownedRunes`, "expected a table keyed by rune id")
		end
		for id, count in char.ownedRunes do
			checkInteger(count, 0, math.huge, `{path}.ownedRunes.{id}`)
		end
	end
	if char.potions ~= nil then
		checkArray(char.potions, `{path}.potions`)
		if #char.potions > Config.POTION_SLOTS then
			fail(`{path}.potions`, `{#char.potions} entries exceed POTION_SLOTS`)
		end
		for i, slot in char.potions do
			local pp = `{path}.potions[{i}]`
			checkType(slot, "table", pp)
			checkType(slot.potion, "string", `{pp}.potion`)
			if not isFiniteNumber(slot.threshold) or slot.threshold < 0 or slot.threshold > 1 then
				fail(`{pp}.threshold`, `expected 0..1, got {tostring(slot.threshold)}`)
			end
		end
	end
end

local function checkProfile(p: Raw)
	checkInteger(p.version, 1, Config.PROFILE_VERSION, "version")
	if p.gold ~= nil then
		checkNonNegative(p.gold, "gold")
	end
	if p.shardDust ~= nil then
		checkNonNegative(p.shardDust, "shardDust")
	end
	if p.characters ~= nil then
		checkArray(p.characters, "characters")
		for i, char in p.characters do
			checkCharacter(char, `characters[{i}]`)
		end
	end
	if p.activeCharacter ~= nil then
		local count = if type(p.characters) == "table" then #p.characters else 0
		checkInteger(p.activeCharacter, 1, math.max(count, 1), "activeCharacter")
	end
	if p.settings ~= nil then
		checkType(p.settings, "table", "settings")
		local s = p.settings
		if s.lootFilter ~= nil and not LOOT_FILTER_SET[s.lootFilter] then
			fail("settings.lootFilter", `unknown filter {tostring(s.lootFilter)}`)
		end
		if s.autoSalvageCommon ~= nil then
			checkType(s.autoSalvageCommon, "boolean", "settings.autoSalvageCommon")
		end
		if s.effectsQuality ~= nil then
			checkInteger(s.effectsQuality, 1, 3, "settings.effectsQuality")
		end
	end
	if p.stats ~= nil then
		checkType(p.stats, "table", "stats")
		for _, key in { "runsCompleted", "kills", "deaths" } do
			if p.stats[key] ~= nil then
				checkNonNegative(p.stats[key], `stats.{key}`)
			end
		end
	end
end

-- Removes items whose uid was already seen. Equipment is scanned before
-- inventory (and characters in order) so a worn item is the copy that stays.
local function dropDuplicateUids(p: Raw, warnings: { string })
	if type(p.characters) ~= "table" then
		return
	end
	local seen: { [string]: string } = {}
	for ci, char in p.characters do
		if type(char.equipment) == "table" then
			for _, slot in GEAR_SLOTS do
				local item = char.equipment[slot]
				if item then
					local where = `characters[{ci}].equipment.{slot}`
					if seen[item.uid] then
						table.insert(
							warnings,
							`dropped duplicate item {item.uid} at {where} (first at {seen[item.uid]})`
						)
						char.equipment[slot] = nil
					else
						seen[item.uid] = where
					end
				end
			end
		end
		if type(char.inventory) == "table" then
			local kept: { any } = {}
			for ii, item in char.inventory do
				local where = `characters[{ci}].inventory[{ii}]`
				if seen[item.uid] then
					table.insert(
						warnings,
						`dropped duplicate item {item.uid} at {where} (first at {seen[item.uid]})`
					)
				else
					seen[item.uid] = where
					table.insert(kept, item)
				end
			end
			char.inventory = kept
		end
	end
end

-- Structural validation of loaded (already migrated) data. Returns a cleaned
-- deep copy, or (nil, reason) if the data is unusable; the caller must then
-- refuse to load rather than overwrite it. Missing fields are allowed (see
-- `reconcile`); present fields must be well-typed. Duplicate item uids are the
-- only thing repaired: later copies are dropped and listed in `warnings`.
-- Unknown fields are kept untouched.
function Profile.sanitize(raw: any): (PlayerProfile?, string?, { string })
	local warnings: { string } = {}
	if type(raw) ~= "table" then
		return nil, `profile is a {type(raw)}, expected a table`, warnings
	end
	local copy: Raw = {}
	local ok, err = pcall(function()
		-- First, on the input: bounded depth, so a cycle fails here instead of
		-- overflowing the stack in deepCopy.
		checkJsonSafe(raw, "profile", 0)
		copy = deepCopyAny(raw)
		checkProfile(copy)
		dropDuplicateUids(copy, warnings)
	end)
	if not ok then
		if type(err) == "table" and type(err.sanitizeError) == "string" then
			return nil, err.sanitizeError, warnings
		end
		return nil, `internal sanitize error: {tostring(err)}`, warnings
	end
	return copy :: any, nil, warnings
end

----------------------------------------------------------------------
-- Reconciliation
----------------------------------------------------------------------

local function fillCharacter(char: Raw, classDef: ClassDef)
	-- Class-specific defaults (starter skills) only come from `classDef` when
	-- the character is that class; otherwise missing loadouts start empty.
	if char.class == nil then
		char.class = classDef.id
	end
	local starters: { string } = if char.class == classDef.id then classDef.starterSkills else {}
	local template: { [string]: any } = buildCharacter(char.class, starters) :: any
	for key, value in template do
		if char[key] == nil then
			char[key] = value
		end
	end
	for i = #char.skills + 1, Config.SKILL_SLOTS do
		char.skills[i] = emptySkillSlot()
	end
	for i = #char.potions + 1, Config.POTION_SLOTS do
		char.potions[i] = emptyPotionSlot()
	end
end

-- Fills every missing field with its default, in place, and returns the same
-- table. Never deletes or overwrites existing fields (unknown fields from
-- other code paths survive). If the profile has no characters, one of
-- `classDef` is added; `classDef` also supplies class defaults for existing
-- characters of that class.
function Profile.reconcile(profile: PlayerProfile, classDef: ClassDef): PlayerProfile
	local p = profile :: any
	if p.version == nil then
		p.version = Config.PROFILE_VERSION
	end
	if p.gold == nil then
		p.gold = 0
	end
	if p.shardDust == nil then
		p.shardDust = 0
	end
	if p.characters == nil then
		p.characters = {}
	end
	if #p.characters == 0 then
		table.insert(p.characters, Profile.newCharacter(classDef))
	end
	for _, char in p.characters do
		fillCharacter(char, classDef)
	end
	if
		type(p.activeCharacter) ~= "number"
		or p.activeCharacter < 1
		or p.activeCharacter > #p.characters
	then
		p.activeCharacter = 1
	end
	if p.settings == nil then
		p.settings = {}
	end
	for key, value in DEFAULT_SETTINGS :: any do
		if p.settings[key] == nil then
			p.settings[key] = value
		end
	end
	if p.stats == nil then
		p.stats = {}
	end
	for _, key in { "runsCompleted", "kills", "deaths" } do
		if p.stats[key] == nil then
			p.stats[key] = 0
		end
	end
	return profile
end

----------------------------------------------------------------------
-- Network view
----------------------------------------------------------------------

-- The copy sent to the owning client. A deep copy so the client view can never
-- alias server state. Nothing secret is stored yet; strip such fields here
-- when they appear.
function Profile.clientView(profile: PlayerProfile): any
	return deepCopyAny(profile)
end

return Profile
