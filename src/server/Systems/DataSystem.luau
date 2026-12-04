--!strict
-- Player-data persistence. The ONLY module that talks to DataStoreService.
-- Gameplay reads and mutates the in-memory profile from getProfile() and
-- calls markDirty(); this module loads, autosaves and releases it.
--
-- Guarantees, in priority order:
--  1. Never overwrite stored data with a default or stale profile. A failed,
--     locked, corrupt or too-new load kicks the player and writes nothing.
--  2. One server owns a profile at a time (session lock inside the record,
--     claimed and checked atomically in UpdateAsync). A save that finds the
--     lock gone or taken writes nothing and kicks the player.
--  3. Progress is flushed on autosave, on leave and on shutdown.
--
-- Record layout per key "player_<UserId>":
--   { data = PlayerProfile | nil, meta = { lock = Lock?, saves = number } }
-- `data == nil` means the key was claimed but no profile has been saved yet
-- (treated as a new player).

local DataStoreService = game:GetService("DataStoreService")
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Config = require(ReplicatedStorage.Shared.Config)
local Profile = require(ReplicatedStorage.Shared.Logic.Profile)
local Types = require(ReplicatedStorage.Shared.Types)

type PlayerProfile = Types.PlayerProfile
type ClassDef = Types.ClassDef

type ProfileSignal = {
	connect: (self: ProfileSignal, fn: (Player, PlayerProfile) -> ()) -> any,
	fire: (self: ProfileSignal, Player, PlayerProfile) -> (),
}
local SignalModule = (require :: any)(ReplicatedStorage.Shared.Util.Signal) :: {
	new: () -> any,
}
local Classes = (require :: any)(ReplicatedStorage.Shared.Data.Classes) :: { [string]: ClassDef }

----------------------------------------------------------------------
-- Tunables (persistence internals; not gameplay balance)
----------------------------------------------------------------------

local DEFAULT_CLASS = "Arcanist"
local KEY_PREFIX = "player_"
-- A lock younger than this held by another session blocks loading. Must be
-- far above AUTOSAVE_INTERVAL because autosaves refresh it.
local LOCK_TIMEOUT = math.max(600, Config.AUTOSAVE_INTERVAL * 5)
-- A clean profile still rewrites its lock timestamp at least this often.
local LOCK_REFRESH = LOCK_TIMEOUT / 4
local CALL_ATTEMPTS = 5 -- per DataStore call
local RELEASE_ATTEMPTS = 7 -- final save on leave gets longer persistence
local SHUTDOWN_ATTEMPTS = 3 -- BindToClose has ~30 s in total
local BACKOFF_BASE = 1
local BACKOFF_MAX = 16
local LOCK_WAIT_ATTEMPTS = 5 -- load attempts while another server holds the lock
local LOCK_WAIT_BASE = 2 -- seconds; doubles per attempt (2, 4, 8, 8)
local LOCAL_RELEASE_WAIT = 30 -- wait for this server's own pending release on rejoin
local SHUTDOWN_WAIT = 25
local MIN_AUTOSAVE_BUDGET = 10 -- UpdateAsync budget kept for leave/shutdown saves
local BUDGET_RETRY_DELAY = 5
local WAIT_FOR_PROFILE_DEFAULT = 30

local KICK_LOAD_FAILED = "Your Shardfall save could not be loaded right now, so nothing was "
	.. "changed. Please rejoin in a minute."
local KICK_LOCKED = "Your Shardfall save is still open on another server (it may still be "
	.. "saving). Please rejoin in a minute."
local KICK_NEWER = "Your save was made by a newer version of Shardfall. Please rejoin to get "
	.. "an up-to-date server."
local KICK_CORRUPT = "Your Shardfall save could not be read. Nothing was changed; please "
	.. "contact support."
local KICK_SAVE_INVALID = "Shardfall hit an error while saving, so your last good save was "
	.. "kept. Please rejoin."
local KICK_LOCK_LOST = "Your Shardfall save was opened on another server. Please rejoin."
local KICK_NOT_READY = "This Shardfall server is not ready to create new characters, so "
	.. "nothing was saved. Please rejoin in a minute."

----------------------------------------------------------------------
-- Store abstraction (real DataStore or in-memory Studio mock)
----------------------------------------------------------------------

type Lock = { jobId: string, placeId: number, time: number, session: string }
-- `releasedBy`: session id of the last clean release, so a release whose
-- UpdateAsync committed but reported an error is recognised on retry.
type Meta = { lock: Lock?, saves: number, releasedBy: string? }
type Record = { data: any, meta: Meta }
-- Transform for UpdateAsync: receives the stored value (raw, untrusted) and
-- returns the new record, or nil to abort the write. Must not yield.
type Transform = (old: any) -> Record?

type Store = {
	update: (key: string, userId: number, transform: Transform) -> (),
	isMock: boolean,
}

local function realStore(dataStore: DataStore): Store
	return {
		isMock = false,
		update = function(key: string, userId: number, transform: Transform)
			dataStore:UpdateAsync(key, function(old: any): (Record?, { number }?)
				local new = transform(old)
				if new == nil then
					return nil, nil
				end
				-- userIds tag the key for GDPR erasure requests.
				return new, { userId }
			end)
		end,
	}
end

local function mockStore(): Store
	local values: { [string]: string } = {}
	return {
		isMock = true,
		update = function(key: string, _userId: number, transform: Transform)
			local stored = values[key]
			local old = if stored then HttpService:JSONDecode(stored) else nil
			local new = transform(old)
			if new ~= nil then
				-- JSON round-trip, like the real store, so serialisation bugs show up in Studio.
				values[key] = HttpService:JSONEncode(new)
			end
		end,
	}
end

----------------------------------------------------------------------
-- State
----------------------------------------------------------------------

type SessionState = "loading" | "active" | "releasing" | "released" | "lost"

type Session = {
	player: Player,
	userId: number,
	key: string,
	id: string, -- lock session id (unique per load attempt chain)
	state: SessionState,
	leaving: boolean, -- PlayerRemoving fired
	lockHeld: boolean,
	profile: PlayerProfile?, -- set while still "loading"; exposed only once "active"
	announced: boolean, -- profileLoaded fired (profileReleasing only fires if so)
	dirty: boolean,
	busy: boolean, -- a store call for this session is in flight
	lastLockWrite: number,
	nextAutosave: number,
}

local DataSystem = {}

DataSystem.profileLoaded = SignalModule.new() :: ProfileSignal
-- Fired just before the final save on leave/shutdown. Handlers must apply
-- their last changes synchronously (no yielding).
DataSystem.profileReleasing = SignalModule.new() :: ProfileSignal
-- Set by the item system: mints the starter weapon etc. into a brand-new
-- profile. Called once, before the profile's first save, while the session is
-- still loading. May yield briefly. If it errors, the player is kicked and
-- nothing is saved (they stay a new player).
DataSystem.onNewProfile = nil :: ((player: Player, profile: PlayerProfile) -> ())?

local store: Store? = nil
local storeReady = false
local shuttingDown = false
local sessions: { [Player]: Session } = {}
-- Releases in flight, by UserId (a rejoin on this server waits for them).
-- A counter: two sessions of one user can be releasing at once.
local releasing: { [number]: number } = {}
local pendingReleases = 0
local rng = Random.new()

local serverId = if game.JobId ~= "" then game.JobId else `studio-{HttpService:GenerateGUID(false)}`

----------------------------------------------------------------------
-- Helpers
----------------------------------------------------------------------

local function now(): number
	return os.time()
end

local function log(message: string)
	warn(`[DataSystem] {message}`)
end

-- pcall with exponential backoff + jitter. Returns ok, error message.
local function withRetry(label: string, attempts: number, fn: () -> ()): (boolean, string?)
	local delay = BACKOFF_BASE
	local lastError: string? = nil
	for attempt = 1, attempts do
		local ok, err = pcall(fn)
		if ok then
			return true, nil
		end
		lastError = tostring(err)
		log(`{label} attempt {attempt}/{attempts} failed: {lastError}`)
		if attempt < attempts then
			task.wait(delay + rng:NextNumber() * delay * 0.5)
			delay = math.min(delay * 2, BACKOFF_MAX)
		end
	end
	return false, lastError
end

local function kick(player: Player, message: string)
	if player.Parent ~= nil then
		player:Kick(message)
	end
end

local function lockIsOurs(record: any, session: Session): boolean
	if type(record) ~= "table" or type(record.meta) ~= "table" then
		return false
	end
	local lock = record.meta.lock
	return type(lock) == "table" and lock.session == session.id and lock.jobId == serverId
end

local function newLock(session: Session): Lock
	return { jobId = serverId, placeId = game.PlaceId, time = now(), session = session.id }
end

local function classFor(profile: any): ClassDef
	local classId = DEFAULT_CLASS
	if type(profile) == "table" and type(profile.characters) == "table" then
		local active = profile.characters[profile.activeCharacter or 1]
		if type(active) == "table" and type(active.class) == "string" then
			classId = active.class
		end
	end
	return Classes[classId] or Classes[DEFAULT_CLASS]
end

-- Serialises store calls per session so a save never races another save.
local function acquire(session: Session)
	while session.busy do
		task.wait(0.1)
	end
	session.busy = true
end

local function releaseBusy(session: Session)
	session.busy = false
end

local function getStore(): Store
	while not storeReady do
		task.wait(0.1)
	end
	return store :: Store
end

----------------------------------------------------------------------
-- Load
----------------------------------------------------------------------

type ClaimOutcome = "ok" | "locked" | "newer" | "corrupt"

-- One atomic claim. On "ok" returns the validated, reconciled profile (or nil
-- for a new player). The claim writes only meta (the lock); data is untouched.
local function claim(
	session: Session
): (boolean, ClaimOutcome?, PlayerProfile?, boolean, string?, { string })
	local outcome: ClaimOutcome? = nil
	local loaded: PlayerProfile? = nil
	local isNew = false
	local reason: string? = nil
	local warnings: { string } = {}

	local ok, err = withRetry(`load {session.key}`, CALL_ATTEMPTS, function()
		getStore().update(session.key, session.userId, function(old: any): Record?
			-- Reset captures: UpdateAsync may run the transform more than once.
			outcome, loaded, isNew, reason, warnings = nil, nil, false, nil, {}

			if old ~= nil and (type(old) ~= "table" or type(old.meta) ~= "table") then
				outcome, reason = "corrupt", "record is not { data, meta }"
				return nil
			end
			local meta: any = if old then old.meta else { saves = 0 }
			local lock = meta.lock
			if
				type(lock) == "table"
				and lock.session ~= session.id
				and type(lock.time) == "number"
				and now() - lock.time < LOCK_TIMEOUT
			then
				outcome, reason = "locked", `held by job {tostring(lock.jobId)}`
				return nil
			end

			local raw = if old then old.data else nil
			if raw == nil then
				isNew = true
			else
				local migrated, migrateErr = Profile.migrate(raw)
				if not migrated then
					local newer = type(raw) == "table"
						and type(raw.version) == "number"
						and raw.version > Config.PROFILE_VERSION
					outcome = if newer then "newer" else "corrupt"
					reason = migrateErr
					return nil
				end
				local clean, sanitizeErr, sanitizeWarnings = Profile.sanitize(migrated)
				if not clean then
					outcome, reason = "corrupt", sanitizeErr
					return nil
				end
				warnings = sanitizeWarnings
				loaded = clean
			end

			outcome = "ok"
			if type(lock) == "table" and lock.session ~= session.id then
				-- Only reached for stale locks (fresh ones returned above).
				table.insert(warnings, `stole stale lock from job {tostring(lock.jobId)}`)
			end
			-- Write back the stored data untouched; only the lock changes.
			return {
				data = raw,
				meta = {
					lock = newLock(session),
					saves = if type(meta.saves) == "number" then meta.saves else 0,
				},
			}
		end)
	end)
	return ok, outcome, loaded, isNew, reason or err, warnings
end

-- Clears our lock without touching data (used when a load completes after
-- the player already left, before any profile was handed out).
local function releaseLockOnly(session: Session)
	withRetry(`unlock {session.key}`, RELEASE_ATTEMPTS, function()
		getStore().update(session.key, session.userId, function(old: any): Record?
			if not lockIsOurs(old, session) then
				return nil
			end
			old.meta.lock = nil
			return old
		end)
	end)
	session.lockHeld = false
end

local saveSession: (session: Session, release: boolean, attempts: number) -> boolean

local function load(session: Session)
	local player = session.player

	-- A rejoin on this server waits for the previous session's release.
	local waitUntil = os.clock() + LOCAL_RELEASE_WAIT
	while (releasing[session.userId] or 0) > 0 and os.clock() < waitUntil do
		task.wait(0.25)
	end

	local claimed = false
	local loaded: PlayerProfile? = nil
	local isNew = false
	local lockDelay = LOCK_WAIT_BASE
	for attempt = 1, LOCK_WAIT_ATTEMPTS do
		if session.leaving or shuttingDown then
			break
		end
		local ok, outcome, profile, newPlayer, reason, warnings = claim(session)
		for _, w in warnings do
			log(`{session.key}: {w}`)
		end
		if not ok then
			log(`{session.key}: load failed after retries: {tostring(reason)}`)
			kick(player, KICK_LOAD_FAILED)
			-- The claim may have landed even though the call reported failure;
			-- clear it if so (only touches a lock carrying our session id).
			releaseLockOnly(session)
			break
		elseif outcome == "ok" then
			claimed, loaded, isNew = true, profile, newPlayer
			break
		elseif outcome == "locked" then
			log(`{session.key}: locked ({tostring(reason)}), attempt {attempt}`)
			if attempt == LOCK_WAIT_ATTEMPTS then
				kick(player, KICK_LOCKED)
			else
				task.wait(lockDelay)
				lockDelay = math.min(lockDelay * 2, 8)
			end
		elseif outcome == "newer" then
			log(`{session.key}: refused: {tostring(reason)}`)
			kick(player, KICK_NEWER)
			break
		else
			log(`{session.key}: refused corrupt data: {tostring(reason)}`)
			kick(player, KICK_CORRUPT)
			break
		end
	end

	if not claimed then
		session.state = "released"
		return
	end
	session.lockHeld = true
	session.lastLockWrite = now()

	if session.leaving or shuttingDown then
		-- Nothing was handed out, so there is nothing new to save.
		releaseLockOnly(session)
		session.state = "released"
		return
	end

	local profile: PlayerProfile
	if isNew then
		profile = Profile.new(Classes[DEFAULT_CLASS])
	elseif loaded then
		profile = Profile.reconcile(loaded, classFor(loaded))
	else
		-- Unreachable by construction; never fall back to a fresh profile.
		log(`{session.key}: claimed without data; refusing to load`)
		kick(player, KICK_LOAD_FAILED)
		releaseLockOnly(session)
		session.state = "released"
		return
	end
	-- Still "loading": getProfile/waitForProfile do not expose it yet.
	session.profile = profile
	-- Migrated/sanitised/reconciled data differs from storage: write it back.
	session.dirty = true

	if isNew then
		local hook = DataSystem.onNewProfile
		if hook then
			local ok, err = xpcall(hook, debug.traceback, player, profile)
			if not ok then
				-- Never save a new profile without its starter items: the player
				-- stays "new" and gets a fresh attempt on rejoin.
				log(`{session.key}: onNewProfile failed; nothing saved: {tostring(err)}`)
				kick(player, KICK_LOAD_FAILED)
				releaseLockOnly(session)
				session.state = "released"
				return
			end
		else
			-- Same as a hook error: saving now would store a profile without its
			-- starter items forever. The player stays "new" and retries on rejoin.
			log(
				`{session.key}: ERROR onNewProfile is not set (did PlayerSystem.init fail?); `
					.. "refusing to create the profile; nothing saved."
			)
			kick(player, KICK_NOT_READY)
			releaseLockOnly(session)
			session.state = "released"
			return
		end
		if session.leaving or shuttingDown then
			-- The hook may have yielded while the player left: write nothing, so
			-- the next join starts a complete new profile again.
			releaseLockOnly(session)
			session.state = "released"
			return
		end
	end

	session.state = "active"
	if isNew then
		-- First save right away so the starter items exist in storage.
		saveSession(session, false, CALL_ATTEMPTS)
		if session.state ~= "active" then
			-- Lost the lock or the player left during the save; releaseSession
			-- (if any) saw announced == false and fired nothing.
			return
		end
	end

	-- Stagger: each player's autosave phase depends on their UserId.
	session.nextAutosave = os.clock()
		+ (session.userId % Config.AUTOSAVE_INTERVAL)
		+ rng:NextNumber()
	session.announced = true
	-- Signal isolates and reports handler errors itself; this is a safety net.
	local ok, err = xpcall(
		DataSystem.profileLoaded.fire,
		debug.traceback,
		DataSystem.profileLoaded,
		player,
		profile
	)
	if not ok then
		log(`profileLoaded fire failed: {tostring(err)}`)
	end
end

----------------------------------------------------------------------
-- Save
----------------------------------------------------------------------

local function onLockLost(session: Session, detail: string)
	if session.state == "lost" then
		return
	end
	log(`{session.key}: lock lost ({detail}); write abandoned`)
	session.state = "lost"
	session.lockHeld = false
	kick(session.player, KICK_LOCK_LOST)
end

-- Writes the profile (if dirty) and refreshes or releases the lock, inside one
-- UpdateAsync that first verifies this session still owns the lock.
saveSession = function(session: Session, release: boolean, attempts: number): boolean
	acquire(session)
	local writable = session.state == "active" or session.state == "releasing"
	if not writable or not session.lockHeld then
		releaseBusy(session)
		return false
	end
	local profile = session.profile
	if profile == nil then
		releaseBusy(session)
		return false
	end

	local writeData = session.dirty
	if not writeData and not release and now() - session.lastLockWrite < LOCK_REFRESH then
		releaseBusy(session)
		return true -- clean and lock fresh: nothing to do
	end
	-- Cleared before the call; markDirty during the yield sets it again.
	session.dirty = false

	local lost = false
	local alreadyReleased = false
	local invalid: string? = nil
	local warnings: { string } = {}
	local ok, err = withRetry(`save {session.key}`, attempts, function()
		getStore().update(session.key, session.userId, function(old: any): Record?
			lost, alreadyReleased, invalid, warnings = false, false, nil, {}
			if not lockIsOurs(old, session) then
				if
					release
					and type(old) == "table"
					and type(old.meta) == "table"
					and old.meta.lock == nil
					and old.meta.releasedBy == session.id
				then
					-- An earlier attempt of this release committed but its call
					-- reported an error: the release is done.
					alreadyReleased = true
				else
					lost = true
				end
				return nil
			end
			local record = old :: Record
			if writeData then
				-- Validate the live profile before it can reach storage. A bad
				-- in-memory state must never replace good stored data; the
				-- stored data stays as it is, but the lock is still handled.
				local snapshot, sanitizeErr, sanitizeWarnings = Profile.sanitize(profile)
				if snapshot then
					warnings = sanitizeWarnings
					record.data = snapshot
					record.meta.saves = (record.meta.saves or 0) + 1
				else
					invalid = sanitizeErr
				end
			end
			if release then
				record.meta.lock = nil
				record.meta.releasedBy = session.id
			else
				record.meta.lock = newLock(session)
			end
			return record
		end)
	end)
	releaseBusy(session)

	for _, w in warnings do
		-- Duplicate uids in live state mean a dupe bug in gameplay code.
		log(`{session.key}: saved without duplicate: {w}`)
	end
	if lost then
		onLockLost(session, "lock missing or owned by another session")
		return false
	end
	if alreadyReleased then
		session.lockHeld = false
		return true
	end
	if ok and invalid then
		-- The lock was refreshed/released, the data was not written.
		session.lastLockWrite = now()
		session.dirty = true
		log(`{session.key}: refused to save invalid profile (stored data kept): {invalid}`)
		if release then
			session.lockHeld = false
		else
			-- Stop the session now so at most one interval of progress is lost;
			-- the release on leave keeps the stored data and frees the lock.
			kick(session.player, KICK_SAVE_INVALID)
		end
		return false
	end
	if not ok then
		log(`{session.key}: save failed after retries: {tostring(err)}`)
		if writeData then
			session.dirty = true
		end
		return false
	end
	session.lastLockWrite = now()
	if release then
		session.lockHeld = false
	end
	return true
end

-- Final save + lock release. Idempotent per session.
local function releaseSession(session: Session)
	if session.state ~= "active" then
		return
	end
	session.state = "releasing"
	releasing[session.userId] = (releasing[session.userId] or 0) + 1
	pendingReleases += 1

	local profile = session.profile
	if profile and session.announced then
		local ok, err = xpcall(
			DataSystem.profileReleasing.fire,
			debug.traceback,
			DataSystem.profileReleasing,
			session.player,
			profile
		)
		if not ok then
			log(`profileReleasing fire failed: {tostring(err)}`)
		end
	end
	-- Ensure the last changes land even if no system called markDirty.
	session.dirty = true
	local attempts = if shuttingDown then SHUTDOWN_ATTEMPTS else RELEASE_ATTEMPTS
	local saved = saveSession(session, true, attempts)
	if session.state ~= "lost" then
		session.state = "released"
	end
	if not saved then
		log(
			`{session.key}: final save failed; lock expires in {LOCK_TIMEOUT}s and the `
				.. "player loads their last successful save"
		)
	end

	local remaining = (releasing[session.userId] or 1) - 1
	releasing[session.userId] = if remaining > 0 then remaining else nil
	pendingReleases -= 1
end

----------------------------------------------------------------------
-- Player lifecycle
----------------------------------------------------------------------

local function onPlayerAdded(player: Player)
	if sessions[player] or shuttingDown then
		return
	end
	local session: Session = {
		player = player,
		userId = player.UserId,
		key = `{KEY_PREFIX}{player.UserId}`,
		id = HttpService:GenerateGUID(false),
		state = "loading",
		leaving = false,
		lockHeld = false,
		profile = nil,
		announced = false,
		dirty = false,
		busy = false,
		lastLockWrite = 0,
		nextAutosave = math.huge,
	}
	sessions[player] = session
	load(session)
end

local function onPlayerRemoving(player: Player)
	local session = sessions[player]
	if not session then
		return
	end
	session.leaving = true
	-- A session still loading releases itself when the load finishes.
	releaseSession(session)
	if session.state ~= "loading" then
		sessions[player] = nil
	else
		-- Drop the entry once the load notices `leaving` and finishes.
		task.spawn(function()
			while session.state == "loading" do
				task.wait(0.5)
			end
			releaseSession(session)
			if sessions[player] == session then
				sessions[player] = nil
			end
		end)
	end
end

local function autosaveLoop()
	while not shuttingDown do
		task.wait(1)
		local clock = os.clock()
		for _, session in sessions do
			if session.state == "active" and not session.busy and clock >= session.nextAutosave then
				local budget = if getStore().isMock
					then math.huge
					else DataStoreService:GetRequestBudgetForRequestType(
						Enum.DataStoreRequestType.UpdateAsync
					)
				if budget < MIN_AUTOSAVE_BUDGET then
					session.nextAutosave = clock + BUDGET_RETRY_DELAY
				else
					session.nextAutosave = clock + Config.AUTOSAVE_INTERVAL
					task.spawn(saveSession, session, false, CALL_ATTEMPTS)
				end
			end
		end
	end
end

local function onClose()
	shuttingDown = true
	for _, session in sessions do
		task.spawn(releaseSession, session)
	end
	local deadline = os.clock() + SHUTDOWN_WAIT
	while os.clock() < deadline do
		local busy = pendingReleases > 0
		for _, session in sessions do
			if session.state == "loading" or session.state == "active" then
				busy = true
			end
		end
		if not busy then
			break
		end
		task.wait(0.1)
	end
end

-- Picks the real DataStore, or (Studio only) an in-memory mock when the real
-- one is unreachable. A live server never falls back: there, failures mean
-- retry or kick, never "play with data that is not saved".
local function selectStore()
	local okStore, dataStore = pcall(function()
		return DataStoreService:GetDataStore(Config.DATASTORE_NAME)
	end)
	if okStore then
		if not RunService:IsStudio() then
			store = realStore(dataStore)
			return
		end
		local okProbe = pcall(function()
			dataStore:GetAsync("__studio_probe")
		end)
		if okProbe then
			log("Studio is using the REAL DataStore (API access enabled)")
			store = realStore(dataStore)
			return
		end
	elseif not RunService:IsStudio() then
		-- Live server and GetDataStore itself failed: keep the real path; every
		-- load will fail and kick, which is safe.
		error(`[DataSystem] GetDataStore failed: {tostring(dataStore)}`)
	end
	log("DataStores unavailable in Studio; using an in-memory store. Nothing will persist.")
	store = mockStore()
end

----------------------------------------------------------------------
-- Public API
----------------------------------------------------------------------

function DataSystem.init()
	game:BindToClose(onClose)
end

function DataSystem.start()
	local ok, err = pcall(selectStore)
	if not ok then
		log(tostring(err))
		-- No store: kick anyone who joins rather than letting them play unsaved.
		Players.PlayerAdded:Connect(function(player)
			player:Kick(KICK_LOAD_FAILED)
		end)
		for _, player in Players:GetPlayers() do
			player:Kick(KICK_LOAD_FAILED)
		end
		return
	end
	storeReady = true

	Players.PlayerAdded:Connect(onPlayerAdded)
	Players.PlayerRemoving:Connect(onPlayerRemoving)
	for _, player in Players:GetPlayers() do
		task.spawn(onPlayerAdded, player)
	end
	task.spawn(autosaveLoop)
end

-- The live profile (mutate it, then markDirty). nil until loaded and
-- announced (profileLoaded fired): only then is profileReleasing guaranteed
-- to fire before the final save, so nothing may touch it earlier.
function DataSystem.getProfile(player: Player): PlayerProfile?
	local session = sessions[player]
	if session and session.state == "active" and session.announced then
		return session.profile
	end
	return nil
end

-- The active character of a loaded profile.
function DataSystem.getCharacter(player: Player): Types.CharacterData?
	local profile = DataSystem.getProfile(player)
	if not profile then
		return nil
	end
	return profile.characters[profile.activeCharacter]
end

-- Yields until the profile is loaded, the player leaves, or `timeout` seconds
-- (default 30) pass.
function DataSystem.waitForProfile(player: Player, timeout: number?): PlayerProfile?
	local deadline = os.clock() + (timeout or WAIT_FOR_PROFILE_DEFAULT)
	while os.clock() < deadline do
		local profile = DataSystem.getProfile(player)
		if profile then
			return profile
		end
		local session = sessions[player]
		-- "active" but not yet announced: a new profile's first save is running.
		if
			player.Parent == nil
			or (session and session.state ~= "loading" and session.state ~= "active")
		then
			return nil
		end
		task.wait(0.1)
	end
	return nil
end

function DataSystem.markDirty(player: Player)
	local session = sessions[player]
	if session then
		session.dirty = true
	end
end

-- Saves immediately (yields). Use sparingly, e.g. after a trade or purchase:
-- writes to one key are throttled to about one per 6 s.
function DataSystem.saveNow(player: Player): boolean
	local session = sessions[player]
	if not session or session.state ~= "active" then
		return false
	end
	return saveSession(session, false, CALL_ATTEMPTS)
end

return DataSystem
