--!strict
-- In-run HUD (phase "Running"): health / mana / potions / XP, the skill bar,
-- arena progress, boss bar and loot toasts. Reads ClientState only and never
-- sends remotes: taps fire ClientState.castRequested / dashRequested.
-- In combat nothing else is on screen; the bag button (InventoryController)
-- slides in when `ClientState.combatChanged` reports out-of-combat. This
-- controller is the single source of that flag (see updateCombat).
-- Roblox-facing: cannot run under Lune.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Client: any = (script.Parent :: Instance).Parent
local ClientState: any = require(Client.ClientState)
local Kit = require(Client.UI.Kit)
local Theme = require(Client.UI.Theme)

local Shared: any = ReplicatedStorage:WaitForChild("Shared")
local Config = require(ReplicatedStorage.Shared.Config)
local Leveling = require(ReplicatedStorage.Shared.Logic.Leveling)
local Protocol = require(ReplicatedStorage.Shared.Net.Protocol)
local SimTypes = require(ReplicatedStorage.Shared.Sim.SimTypes)
local StatText = require(ReplicatedStorage.Shared.Logic.StatText)
local Types = require(ReplicatedStorage.Shared.Types)

local Enemies = (require :: any)(Shared.Data.Enemies) :: { [string]: Types.EnemyDef }
local Potions = (require :: any)(Shared.Data.Potions) :: { [string]: Types.PotionDef }
local Skills = (require :: any)(Shared.Data.Skills) :: { [string]: Types.SkillDef }
local SignalModule = (require :: any)(Shared.Util.Signal) :: { new: () -> any }

local colors = Theme.colors

-- Presentation tuning (client only).
local COMBAT_RANGE = 40 -- studs: an awake enemy this close means "in combat"
local COMBAT_LINGER = 4 -- seconds after the last hit dealt or taken
local MAX_TOASTS = 5
local TOAST_SECONDS = 3.2
local TOAST_HEIGHT = 26
local KEY_HINTS = { "RMB", "Q", "E", "R" }
local DASH_HINT = "Space"
local WARNING_REPEAT = 2 -- seconds between identical warning toasts

type Toast = {
	frame: Frame,
	label: TextLabel,
	token: number,
	key: string?,
	total: number,
}

type Cleanup = () -> ()

local HudController = {}

local gui: ScreenGui
local root: Frame
local cleanups: { Cleanup } = {}

local topLeft: Frame
local healthBar: Kit.Bar
local manaBar: Kit.Bar
local xpBar: Kit.Bar
local levelLabel: TextLabel
local potionSlots: { Kit.IconSlot } = {}

local arenaChip: Frame
local arenaLabel: TextLabel
local bossFrame: Frame
local bossBar: Kit.Bar

local skillContainer: Frame
local skillSlots: { Kit.IconSlot } = {}
local dashSlot: Kit.IconSlot

local toastArea: Frame
local toastPool: Kit.Pool<Toast>
local toastOrder = 0

-- Cached loadout facts (rebuilt on profileChanged, read at 10 Hz).
local skillDefs: { Types.SkillDef? } = {}
local skillLocked: { boolean } = {}
local potionDefs: { Types.PotionDef? } = {}
local charLevel = 1
local charXp = 0

local touchLayout = false
local running = false
local inCombat = false
local lastHitAt = -math.huge
local lastWarningAt = -math.huge
local bossIds: { [string]: boolean } = {}
local bossName = ""
local bossPhase = 1

----------------------------------------------------------------------
-- Helpers
----------------------------------------------------------------------

local function activeCharacter(): Types.CharacterData?
	local sync = ClientState.profileSync :: Protocol.ProfileSync?
	if sync == nil then
		return nil
	end
	return sync.profile.characters[sync.profile.activeCharacter]
end

local function ensureCombatSignal(): any
	if ClientState.combatChanged == nil then
		ClientState.combatChanged = SignalModule.new()
	end
	return ClientState.combatChanged
end

local function localPlayer(snapshot: SimTypes.Snapshot): SimTypes.SnapshotPlayer?
	local id = ClientState.localPlayerId
	for _, player in snapshot.players do
		if player.id == id then
			return player
		end
	end
	return nil
end

local function connect(signal: any, handler: (...any) -> ())
	local connection = signal:connect(handler)
	table.insert(cleanups, function()
		connection:disconnect()
	end)
end

local function connectRbx(signal: RBXScriptSignal, handler: (...any) -> ())
	local connection = signal:Connect(handler)
	table.insert(cleanups, function()
		connection:Disconnect()
	end)
end

----------------------------------------------------------------------
-- Toasts (pooled, capped)
----------------------------------------------------------------------

local function createToast(): Toast
	local frame = Kit.panel({
		name = "Toast",
		size = UDim2.new(1, 0, 0, TOAST_HEIGHT),
		color = colors.panel,
		visible = false,
		parent = toastArea,
	})
	frame.BackgroundTransparency = 0.15
	local label = Kit.label({
		name = "Text",
		textSize = Theme.textSize.body,
		bold = true,
		alignX = Enum.TextXAlignment.Center,
		truncate = true,
		parent = frame,
	})
	return { frame = frame, label = label, token = 0, key = nil, total = 0 }
end

local function releaseToast(toast: Toast)
	toast.key = nil
	toast.total = 0
	toast.frame.Visible = false
end

local function showToast(text: string, color: Color3, key: string?): Toast
	-- Cap: recycle the oldest visible toast when the pool is exhausted.
	local active = toastPool.active()
	if #active >= MAX_TOASTS then
		toastPool.release(active[1])
	end
	local toast = toastPool.acquire()
	toast.token += 1
	toast.key = key
	toast.label.Text = text
	toast.label.TextColor3 = color
	toastOrder += 1
	toast.frame.LayoutOrder = toastOrder
	toast.frame.Visible = true
	toast.frame.BackgroundTransparency = 1
	toast.label.TextTransparency = 1
	Kit.tween(toast.frame, Kit.FAST, { BackgroundTransparency = 0.15 })
	Kit.tween(toast.label, Kit.FAST, { TextTransparency = 0 })

	local token = toast.token
	task.delay(TOAST_SECONDS, function()
		if toast.token ~= token then
			return
		end
		Kit.tween(toast.frame, Kit.MEDIUM, { BackgroundTransparency = 1 })
		Kit.tween(toast.label, Kit.MEDIUM, { TextTransparency = 1 }).Completed:Once(function()
			if toast.token == token then
				toastPool.release(toast)
			end
		end)
	end)
	return toast
end

-- One toast per `key` that keeps counting up ("+120 gold") while it is
-- visible, instead of one toast per pickup.
local accumulating: { [string]: Toast } = {}
local function accumulateToast(
	key: string,
	amount: number,
	format: (total: number) -> string,
	color: Color3
)
	local toast = accumulating[key]
	local total = amount
	if toast and toast.key == key and toast.frame.Visible then
		total += toast.total
	end
	local shown = showToast(format(total), color, key)
	shown.total = total
	accumulating[key] = shown
	if toast and toast ~= shown and toast.key == key then
		toastPool.release(toast)
	end
end

local function warnOnce(text: string)
	local now = os.clock()
	if now - lastWarningAt < WARNING_REPEAT then
		return
	end
	lastWarningAt = now
	showToast(text, colors.warning, nil)
end

----------------------------------------------------------------------
-- Layout (touch arc vs PC row)
----------------------------------------------------------------------

local SKILL_SIZE = 56
local DASH_SIZE = 68
local ARC_RADIUS = 112
local ARC_START = 185 -- degrees, counter-clockwise from "right"
local ARC_END = 90

local function applyLayout()
	-- Health / mana block.
	if touchLayout then
		topLeft.AnchorPoint = Vector2.new(0, 0)
		topLeft.Position = UDim2.fromOffset(8, 8)
	else
		topLeft.AnchorPoint = Vector2.new(0, 1)
		topLeft.Position = UDim2.new(0, 12, 1, -12)
	end

	-- Skill bar.
	if touchLayout then
		skillContainer.Size = UDim2.fromOffset(240, 240)
		skillContainer.Position = UDim2.new(1, -8, 1, -8)
		local cx = 240 - DASH_SIZE / 2
		local cy = 240 - DASH_SIZE / 2
		dashSlot.frame.Size = UDim2.fromOffset(DASH_SIZE, DASH_SIZE)
		dashSlot.frame.Position = UDim2.fromOffset(cx, cy)
		local count = #skillSlots
		for i, slot in skillSlots do
			local t = if count > 1 then (i - 1) / (count - 1) else 0
			local angle = math.rad(ARC_START + (ARC_END - ARC_START) * t)
			slot.frame.Size = UDim2.fromOffset(SKILL_SIZE, SKILL_SIZE)
			slot.frame.Position = UDim2.fromOffset(
				cx + ARC_RADIUS * math.cos(angle),
				cy - ARC_RADIUS * math.sin(angle)
			)
			slot.setHint(nil)
		end
		dashSlot.setHint(nil)
	else
		local step = SKILL_SIZE + Theme.spacing.sm
		skillContainer.Size = UDim2.fromOffset(step * 5 - Theme.spacing.sm, SKILL_SIZE)
		skillContainer.Position = UDim2.new(1, -12, 1, -12)
		for i, slot in skillSlots do
			slot.frame.Size = UDim2.fromOffset(SKILL_SIZE, SKILL_SIZE)
			slot.frame.Position = UDim2.fromOffset(SKILL_SIZE / 2 + (i - 1) * step, SKILL_SIZE / 2)
			slot.setHint(KEY_HINTS[i])
		end
		dashSlot.frame.Size = UDim2.fromOffset(SKILL_SIZE, SKILL_SIZE)
		dashSlot.frame.Position = UDim2.fromOffset(SKILL_SIZE / 2 + 4 * step, SKILL_SIZE / 2)
		dashSlot.setHint(DASH_HINT)
	end
	-- Toasts sit bottom-centre, clear of both thumbs.
	toastArea.Position = UDim2.new(0.5, 0, 1, -16)
end

local function refreshInputMode()
	local touch = Kit.isTouchLayout()
	if touch ~= touchLayout then
		touchLayout = touch
		applyLayout()
	end
end

----------------------------------------------------------------------
-- Build
----------------------------------------------------------------------

local function buildTopLeft()
	topLeft = Kit.container({
		name = "Vitals",
		size = UDim2.fromOffset(232, 66),
		parent = root,
	})

	healthBar = Kit.bar({
		name = "Health",
		fillColor = colors.health,
		size = UDim2.fromOffset(168, 24),
		text = true,
		parent = topLeft,
	})
	for i = 1, Config.POTION_SLOTS do
		local slot = Kit.iconSlot({
			name = `Potion{i}`,
			size = UDim2.fromOffset(28, 28),
			position = UDim2.fromOffset(172 + (i - 1) * 32, -2),
			parent = topLeft,
		})
		slot.label.TextSize = Theme.textSize.body
		potionSlots[i] = slot
	end

	manaBar = Kit.bar({
		name = "Mana",
		fillColor = colors.mana,
		size = UDim2.fromOffset(168, 16),
		position = UDim2.fromOffset(0, 30),
		text = true,
		textSize = 11,
		parent = topLeft,
	})

	levelLabel = Kit.label({
		name = "Level",
		text = "Lv 1",
		textSize = Theme.textSize.small,
		bold = true,
		color = colors.textDim,
		size = UDim2.fromOffset(46, 14),
		position = UDim2.fromOffset(0, 52),
		parent = topLeft,
	})
	xpBar = Kit.bar({
		name = "Xp",
		fillColor = colors.xp,
		size = UDim2.fromOffset(180, 8),
		position = UDim2.fromOffset(46, 55),
		text = false,
		parent = topLeft,
	})
end

local function buildTopCenter()
	arenaChip = Kit.panel({
		name = "ArenaChip",
		size = UDim2.fromOffset(250, 28),
		position = UDim2.new(0.5, 0, 0, 8),
		anchor = Vector2.new(0.5, 0),
		parent = root,
	})
	arenaLabel = Kit.label({
		name = "Progress",
		text = "",
		textSize = Theme.textSize.small,
		bold = true,
		alignX = Enum.TextXAlignment.Center,
		parent = arenaChip,
	})

	bossFrame = Kit.container({
		name = "Boss",
		size = UDim2.fromOffset(360, 22),
		position = UDim2.new(0.5, 0, 0, 42),
		anchor = Vector2.new(0.5, 0),
		visible = false,
		parent = root,
	})
	bossBar = Kit.bar({
		name = "BossHealth",
		fillColor = colors.health,
		size = UDim2.fromScale(1, 1),
		text = true,
		textSize = Theme.textSize.small,
		parent = bossFrame,
	})
end

local function buildSkillBar()
	skillContainer = Kit.container({
		name = "SkillBar",
		size = UDim2.fromOffset(240, 240),
		anchor = Vector2.new(1, 1),
		parent = root,
	})
	for i = 1, Config.SKILL_SLOTS do
		local slotIndex = i
		local slot = Kit.iconSlot({
			name = `Skill{i}`,
			anchor = Vector2.new(0.5, 0.5),
			onActivated = function()
				local def = skillDefs[slotIndex]
				if def ~= nil and not skillLocked[slotIndex] then
					ClientState.castRequested:fire(slotIndex)
				end
			end,
			parent = skillContainer,
		})
		skillSlots[i] = slot
	end
	dashSlot = Kit.iconSlot({
		name = "Dash",
		anchor = Vector2.new(0.5, 0.5),
		onActivated = function()
			ClientState.dashRequested:fire()
		end,
		parent = skillContainer,
	})
	dashSlot.setLabel("Dash", colors.text)
	dashSlot.label.TextSize = Theme.textSize.small
	dashSlot.setBorder(Theme.damageTypeColor("Physical"))
end

local function buildToasts()
	toastArea = Kit.container({
		name = "Toasts",
		size = UDim2.fromOffset(280, MAX_TOASTS * (TOAST_HEIGHT + 4)),
		anchor = Vector2.new(0.5, 1),
		parent = root,
	})
	Kit.list(toastArea, {
		padding = 4,
		vAlign = Enum.VerticalAlignment.Bottom,
		hAlign = Enum.HorizontalAlignment.Center,
	})
	toastPool = Kit.pool(createToast, nil, releaseToast)
	-- Warm up so no Instance is created while playing.
	local warm: { Toast } = {}
	for _ = 1, MAX_TOASTS do
		table.insert(warm, toastPool.acquire())
	end
	for _, toast in warm do
		toastPool.release(toast)
	end
end

----------------------------------------------------------------------
-- State -> widgets
----------------------------------------------------------------------

local function refreshXp()
	local maxed = charLevel >= Config.MAX_LEVEL
	local needed = Leveling.xpForLevel(charLevel)
	xpBar.setValue(if maxed or needed <= 0 then 1 else charXp / needed)
	levelLabel.Text = `Lv {charLevel}`
end

-- Static look of the skill / potion widgets; runs on profile changes only.
local function refreshLoadout()
	local char = activeCharacter()
	if char == nil then
		return
	end
	charLevel = char.level
	charXp = char.xp
	for i = 1, Config.SKILL_SLOTS do
		local slot = skillSlots[i]
		local loadout = char.skills[i]
		local unlock = Config.SKILL_SLOT_LEVELS[i] or math.huge
		local def: Types.SkillDef? = if loadout and loadout.skill ~= ""
			then Skills[loadout.skill]
			else nil
		skillDefs[i] = def
		skillLocked[i] = char.level < unlock
		if skillLocked[i] then
			slot.setLabel(`Lv {unlock}`, colors.textDisabled)
			slot.label.TextSize = Theme.textSize.small
			slot.setBorder(nil)
			slot.setDim(true)
		elseif def == nil then
			slot.setLabel("+", colors.textDisabled)
			slot.label.TextSize = Theme.textSize.label
			slot.setBorder(nil)
			slot.setDim(true)
		else
			local tint = Theme.damageTypeColor(def.damageType)
			slot.setLabel(StatText.abbreviation(def.name), tint)
			slot.label.TextSize = Theme.textSize.label
			slot.setBorder(tint)
		end
		if skillLocked[i] or def == nil then
			slot.setCooldown(0, 1)
		end
	end
	for i = 1, Config.POTION_SLOTS do
		local slot = potionSlots[i]
		local loadout = char.potions[i]
		local def: Types.PotionDef? = if loadout and loadout.potion ~= ""
			then Potions[loadout.potion]
			else nil
		potionDefs[i] = def
		if def then
			local tint = Theme.color(def.color)
			slot.setLabel(string.sub(def.name, 1, 1), tint)
			slot.setBorder(tint)
		else
			slot.setLabel("", colors.textDisabled)
			slot.setBorder(nil)
			slot.setCount(nil)
			slot.setDim(true)
		end
	end
	refreshXp()
end

local function updateCombat(snapshot: SimTypes.Snapshot, me: SimTypes.SnapshotPlayer)
	local value = false
	if not snapshot.portalOpen and not me.dead then
		if os.clock() - lastHitAt < COMBAT_LINGER then
			value = true
		else
			local rangeSq = COMBAT_RANGE * COMBAT_RANGE
			for _, enemy in snapshot.enemies do
				if not enemy.dormant then
					local dx = enemy.x - me.x
					local dy = enemy.y - me.y
					if dx * dx + dy * dy <= rangeSq then
						value = true
						break
					end
				end
			end
		end
	end
	if value ~= inCombat then
		inCombat = value
		ClientState.inCombat = value
		ensureCombatSignal():fire(value)
	end
end

local function updateBoss(snapshot: SimTypes.Snapshot)
	local found: SimTypes.SnapshotEnemy? = nil
	for _, enemy in snapshot.enemies do
		if bossIds[enemy.def] and not enemy.dormant then
			found = enemy
			break
		end
	end
	if found == nil then
		if bossFrame.Visible then
			bossFrame.Visible = false
		end
		return
	end
	local def = Enemies[found.def]
	bossName = if def then def.name else found.def
	bossFrame.Visible = true
	bossBar.setValue(found.health)
	bossBar.setText(`{bossName}  -  Phase {bossPhase}`)
end

local function onSnapshot(snapshot: SimTypes.Snapshot, _receivedAt: number)
	if not running then
		return
	end
	local me = localPlayer(snapshot)
	if me == nil then
		return
	end

	healthBar.setValue(me.health / math.max(me.maxHealth, 1))
	healthBar.setText(`{math.ceil(me.health)} / {math.ceil(me.maxHealth)}`)
	manaBar.setValue(me.mana / math.max(me.maxMana, 1))
	manaBar.setText(`{math.floor(me.mana)} / {math.floor(me.maxMana)}`)

	for i, slot in potionSlots do
		local def = potionDefs[i]
		if def then
			local charges = me.potionCharges[i] or 0
			local uses = math.floor(charges / math.max(def.chargesPerUse, 1))
			slot.setCount(tostring(uses))
			slot.setDim(uses == 0)
			slot.setGlow(if me.potionActive[i] then Theme.color(def.color) else nil)
		end
	end

	for i, slot in skillSlots do
		local def = skillDefs[i]
		if def ~= nil and not skillLocked[i] then
			slot.setCooldown(me.cooldowns[i] or 0, def.cooldown)
			slot.setDim(me.dead or me.mana < def.manaCost)
		end
	end

	dashSlot.setCount(tostring(me.dashCharges))
	dashSlot.setDim(me.dashCharges <= 0 or me.dead)

	updateBoss(snapshot)
	updateCombat(snapshot, me)
end

local function updateVisibility()
	gui.Enabled = running and not ClientState.menuOpen
end

local function onRunState(state: Protocol.RunState)
	local wasRunning = running
	running = state.phase == "Running"
	if running then
		arenaLabel.Text = if state.revivesLeft < 0
			then `Arena {state.arenaIndex} / {state.arenaCount}  -  Revives: unlimited`
			else `Arena {state.arenaIndex} / {state.arenaCount}  -  Revives: {state.revivesLeft}`
	end
	if running and not wasRunning then
		bossPhase = 1
		bossFrame.Visible = false
		toastPool.releaseAll()
		table.clear(accumulating)
		refreshLoadout()
	elseif not running and inCombat then
		inCombat = false
		ClientState.inCombat = false
		ensureCombatSignal():fire(false)
	end
	updateVisibility()
end

local function onSimEvent(event: SimTypes.SimEvent)
	local kind = event.kind
	if kind == "Hit" then
		local id = ClientState.localPlayerId
		if (event.targetKind == "Player" and event.target == id) or event.source == id then
			lastHitAt = os.clock()
		end
	elseif kind == "ItemPickedUp" then
		local item = event.item
		local name = StatText.itemName(item)
		local text = if item.rarity == "Common" then name else `{item.rarity} {name}`
		showToast(text, Theme.rarityColor(item.rarity), nil)
	elseif kind == "Gold" then
		accumulateToast("gold", event.amount, function(total: number): string
			return `+{StatText.formatInt(total)} gold`
		end, Theme.rarityColor("Rare"))
	elseif kind == "Salvaged" then
		accumulateToast("dust", event.dust, function(total: number): string
			return `+{StatText.formatInt(total)} dust`
		end, colors.textDim)
	elseif kind == "InventoryFull" then
		warnOnce("Inventory full")
	elseif kind == "XpGained" then
		charLevel = event.level
		charXp = event.xp
		refreshXp()
	elseif kind == "LevelUp" then
		if event.player == ClientState.localPlayerId then
			charLevel = event.level
			charXp = 0
			refreshXp()
			showToast(`Level {event.level}`, colors.text, nil)
		end
	elseif kind == "BossPhase" then
		bossPhase = event.phase
	elseif kind == "Death" then
		if event.boss then
			bossFrame.Visible = false
			showToast("Boss defeated", colors.text, nil)
		end
	end
end

local function onNotified(message: string, kind: Protocol.NotifyKind)
	local color = if kind == "Warning"
		then colors.warning
		elseif kind == "Loot" then Theme.rarityColor("Rare")
		else colors.text
	showToast(message, color, nil)
end

----------------------------------------------------------------------
-- Lifecycle
----------------------------------------------------------------------

function HudController.init()
	for id, def in Enemies do
		if def.isBoss then
			bossIds[id] = true
		end
	end
end

function HudController.start()
	gui, root = Kit.screenGui("Hud", 10)
	gui.Enabled = false

	buildTopLeft()
	buildTopCenter()
	buildSkillBar()
	buildToasts()
	touchLayout = Kit.isTouchLayout()
	applyLayout()
	ensureCombatSignal()
	ClientState.inCombat = false

	connect(ClientState.profileChanged, refreshLoadout)
	connect(ClientState.runStateChanged, onRunState)
	connect(ClientState.snapshotReceived, onSnapshot)
	connect(ClientState.simEvent, onSimEvent)
	connect(ClientState.notified, onNotified)
	connect(ClientState.menuOpenChanged, updateVisibility)
	connectRbx(UserInputService.LastInputTypeChanged, refreshInputMode)

	-- State that arrived before this controller started.
	refreshLoadout()
	if ClientState.runState then
		onRunState(ClientState.runState)
	end
end

function HudController.destroy()
	for _, cleanup in cleanups do
		cleanup()
	end
	table.clear(cleanups)
	if gui then
		gui:Destroy()
	end
end

return HudController
