--!strict
-- Inventory + Skills screen (one window, two tabs) and the out-of-combat bag
-- button. Everything is re-rendered from ClientState.profileSync; the server
-- is the source of truth, nothing is changed locally. Equipment and loadout
-- buttons are hidden / disabled while the run phase is "Running" (the server
-- rejects those changes then).
-- Remotes sent: EquipItem(uid, slot?), UnequipItem(slot), SalvageItem(uid),
-- SetSkillSlot(slot, skillId|""), SetRune(slot, socket, runeId|""),
-- SetPotion(slot, potionId|"", threshold), SetLootFilter(filter).
-- Roblox-facing: cannot run under Lune.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local ClientState = require(script.Parent.Parent.ClientState)
local Kit = require(script.Parent.Parent.UI.Kit)
local Theme = require(script.Parent.Parent.UI.Theme)

local Shared: any = ReplicatedStorage:WaitForChild("Shared")
local Inventory = require(ReplicatedStorage.Shared.Logic.Inventory)
local Loadout = require(ReplicatedStorage.Shared.Logic.Loadout)
local Protocol = require(ReplicatedStorage.Shared.Net.Protocol)
local Remotes = require(ReplicatedStorage.Shared.Net.Remotes)
local StatText = require(ReplicatedStorage.Shared.Logic.StatText)
local Stats = require(ReplicatedStorage.Shared.Logic.Stats)
local Types = require(ReplicatedStorage.Shared.Types)

local Classes = (require :: any)(Shared.Data.Classes) :: { [string]: Types.ClassDef }
local Config = (require :: any)(Shared.Config) :: {
	INVENTORY_SIZE: number,
	SKILL_SLOTS: number,
	POTION_SLOTS: number,
	SKILL_SLOT_LEVELS: { number },
	POTION_SLOT_LEVELS: { number },
}
local ItemBases = (require :: any)(Shared.Data.ItemBases) :: { [string]: Types.ItemBaseDef }
local Potions = (require :: any)(Shared.Data.Potions) :: { [string]: Types.PotionDef }
local Rarities = (require :: any)(Shared.Data.Rarities) :: { [string]: Types.RarityDef }
local Runes = (require :: any)(Shared.Data.Runes) :: { [string]: Types.RuneDef }
local Skills = (require :: any)(Shared.Data.Skills) :: { [string]: Types.SkillDef }

local colors = Theme.colors

local WINDOW_WIDTH = 840
local WINDOW_HEIGHT = 372
local WINDOW_MARGIN = 16
local DETAIL_X = 164 + 8 * 50 + 7 * 4 + 8 -- right of the grid
local CELL = 50
local GRID_COLUMNS = 8
local MAX_SOCKETS = 3
local CONFIRM_SECONDS = 3
local CONFIRM_MIN_RARITY_ORDER = 3 -- Rare and above ask before salvaging
local PAPER_DOLL: { Types.GearSlot } =
	{ "Amulet", "Helmet", "Ring1", "Weapon", "Chest", "OffHand", "Gloves", "Boots", "Ring2" }
local FILTERS: { Kit.SegmentOption } = {
	{ id = "All", text = "All" },
	{ id = "MagicUp", text = "Magic+" },
	{ id = "RareUp", text = "Rare+" },
	{ id = "UpgradesOnly", text = "Upgrades" },
}
local BAG_SHOWN = UDim2.new(1, -8, 0, 8)
local BAG_HIDDEN = UDim2.new(1, 80, 0, 8)

type Tab = "Gear" | "Skills"

type Picker = {
	kind: "skill" | "rune" | "potion",
	slot: number,
	socket: number,
}

type OptionRow = {
	button: Kit.Button,
	title: TextLabel,
	sub: TextLabel,
	onPick: (() -> ())?,
}

type SkillRow = {
	frame: Frame,
	icon: Kit.IconSlot,
	name: TextLabel,
	sub: TextLabel,
	sockets: { Kit.IconSlot },
}

type PotionRow = {
	frame: Frame,
	icon: Kit.IconSlot,
	name: TextLabel,
	sub: TextLabel,
	slider: Kit.Slider,
}

type ButtonSpec = {
	text: string,
	enabled: boolean,
	accent: Color3?,
	action: () -> (),
}

local InventoryController = {}

local cleanups: { () -> () } = {}

local window: Kit.Window
local uiRoot: Frame
local narrow = false
local detailPanel: Frame
local detailBack: Kit.Button
local pickerPanel: Frame
local pickerBack: Kit.Button
local tabButtons: { [string]: Kit.Button } = {}
local gearPage: Frame
local skillsPage: Frame

-- Gear tab widgets
local dollSlots: { [string]: Kit.IconSlot } = {}
local gridSlots: { Kit.IconSlot } = {}
local filterControl: Kit.Segmented
local infoLabel: TextLabel
local detailScroller: ScrollingFrame
local detailPool: Kit.Pool<TextLabel>
local detailButtons: { Kit.Button } = {}
local detailActions: { () -> () } = {}

-- Skills tab widgets
local skillRows: { SkillRow } = {}
local potionRows: { PotionRow } = {}
local pickerTitle: TextLabel
local pickerScroller: ScrollingFrame
local pickerPool: Kit.Pool<OptionRow>

-- Bag button
local bagButton: Kit.Button

-- State
local currentTab: Tab = "Gear"
local phase: Protocol.RunPhase = "Menu"
local selectedUid: string? = nil
local selectedSlot: Types.GearSlot? = nil
local picker: Picker? = nil
local salvageArmedUid: string? = nil
local salvageToken = 0
local rowOrder = 0
local pickerOrder = 0
local renderAll: () -> ()

----------------------------------------------------------------------
-- Helpers
----------------------------------------------------------------------

local function fire(name: Remotes.RemoteName, ...: any)
	(Remotes.get(name) :: RemoteEvent):FireServer(...)
end

local function activeCharacter(): Types.CharacterData?
	local s = ClientState.profileSync :: Protocol.ProfileSync?
	if s == nil then
		return nil
	end
	return s.profile.characters[s.profile.activeCharacter]
end

local function canEdit(): boolean
	return phase ~= "Running"
end

local function rarityOrder(rarity: string): number
	local def = Rarities[rarity]
	return if def then def.order else 1
end

local function itemOf(char: Types.CharacterData, uid: string): Types.ItemInstance?
	for _, item in char.inventory do
		if item.uid == uid then
			return item
		end
	end
	return nil
end

-- What an inventory item would replace: the empty slot (nil) or, for rings
-- with both slots full, the weaker worn ring.
local function referenceFor(
	char: Types.CharacterData,
	item: Types.ItemInstance
): Types.ItemInstance?
	local base = ItemBases[item.base]
	if base == nil then
		return nil
	end
	local weakest: Types.ItemInstance? = nil
	local weakestScore = math.huge
	for _, slot in Inventory.slotsFor(base.kind) do
		local worn = char.equipment[slot]
		if worn == nil then
			return nil
		end
		local score = Stats.itemScore(worn)
		if score < weakestScore then
			weakest, weakestScore = worn, score
		end
	end
	return weakest
end

local function percent(fraction: number): number
	return math.floor(fraction * 100 + 0.5)
end

local function track(signal: any, handler: (...any) -> ())
	local connection = signal:connect(handler)
	table.insert(cleanups, function()
		connection:disconnect()
	end)
end

----------------------------------------------------------------------
-- Gear tab: detail panel
----------------------------------------------------------------------

local function addRow(text: string, color: Color3, textSize: number?, bold: boolean?)
	local label = detailPool.acquire()
	rowOrder += 1
	label.LayoutOrder = rowOrder
	label.Text = text
	label.TextColor3 = color
	label.TextSize = textSize or Theme.textSize.body
	label.Font = if bold then Theme.fontBold else Theme.font
	label.Visible = true
end

local function setDetailButtons(specs: { ButtonSpec })
	local count = #specs
	for i, button in detailButtons do
		local spec = specs[i]
		button.frame.Visible = spec ~= nil
		if spec then
			button.setText(spec.text)
			button.setEnabled(spec.enabled)
			button.setAccent(spec.accent)
			detailActions[i] = spec.action
			button.frame.Size = UDim2.new(1 / count, -Theme.spacing.xs * (count - 1) / count, 1, 0)
		end
	end
end

local function disarmSalvage()
	salvageArmedUid = nil
	salvageToken += 1
end

local function renderDetail(char: Types.CharacterData)
	detailPool.releaseAll()
	rowOrder = 0
	setDetailButtons({})

	local item: Types.ItemInstance? = nil
	local slot = selectedSlot
	if selectedUid then
		item = itemOf(char, selectedUid)
	elseif slot then
		item = char.equipment[slot]
	end
	if item == nil then
		selectedUid = nil
		selectedSlot = nil
		addRow("Tap an item to see its stats.", colors.textDim)
		return
	end
	local equipped = selectedUid == nil

	addRow(StatText.itemName(item), Theme.rarityColor(item.rarity), Theme.textSize.label, true)
	addRow(`{item.rarity}  -  item level {item.ilvl}`, colors.textDim, Theme.textSize.small)
	local required = StatText.requiredLevel(item)
	local tooLow = required > char.level
	if required > 1 then
		addRow(
			`Requires level {required}`,
			if tooLow then colors.warning else colors.textDim,
			Theme.textSize.small
		)
	end
	for _, line in StatText.itemLines(item) do
		addRow(line.text, if line.implicit then colors.textDim else colors.text)
	end

	if not equipped then
		local reference = referenceFor(char, item)
		addRow(
			if reference then "Compared to worn" else "Nothing worn here",
			colors.textDim,
			Theme.textSize.small,
			true
		)
		local deltas = StatText.compareItems(item, reference)
		if #deltas == 0 then
			addRow("Same stats", colors.textDim)
		end
		for _, delta in deltas do
			addRow(
				`{delta.arrow} {delta.text}`,
				if delta.better then colors.good else colors.bad,
				Theme.textSize.body,
				true
			)
		end
	end

	if not canEdit() then
		addRow("Change gear between runs.", colors.textDim, Theme.textSize.small)
		return
	end

	local uid = item.uid
	if equipped and slot then
		setDetailButtons({
			{
				text = "Unequip",
				enabled = true,
				accent = nil,
				action = function()
					fire("UnequipItem", slot)
				end,
			},
		})
		return
	end

	local needsConfirm = rarityOrder(item.rarity) >= CONFIRM_MIN_RARITY_ORDER
	local armed = needsConfirm and salvageArmedUid == uid
	local salvage: ButtonSpec = {
		text = if armed then "Confirm?" else "Salvage",
		enabled = true,
		accent = if armed then colors.warning else nil,
		action = function()
			if needsConfirm and salvageArmedUid ~= uid then
				salvageArmedUid = uid
				salvageToken += 1
				local token = salvageToken
				task.delay(CONFIRM_SECONDS, function()
					if token == salvageToken then
						salvageArmedUid = nil
						renderAll()
					end
				end)
				renderAll()
				return
			end
			disarmSalvage()
			selectedUid = nil
			fire("SalvageItem", uid)
		end,
	}

	local base = ItemBases[item.base]
	if base ~= nil and base.kind == "Ring" then
		setDetailButtons({
			{
				text = "Ring 1",
				enabled = not tooLow,
				accent = nil,
				action = function()
					fire("EquipItem", uid, "Ring1")
				end,
			},
			{
				text = "Ring 2",
				enabled = not tooLow,
				accent = nil,
				action = function()
					fire("EquipItem", uid, "Ring2")
				end,
			},
			salvage,
		})
	else
		setDetailButtons({
			{
				text = "Equip",
				enabled = not tooLow,
				accent = nil,
				action = function()
					fire("EquipItem", uid)
				end,
			},
			salvage,
		})
	end
end

----------------------------------------------------------------------
-- Gear tab: paper doll, grid, filter
----------------------------------------------------------------------

local function selectInventory(uid: string)
	disarmSalvage()
	selectedUid = uid
	selectedSlot = nil
	renderAll()
end

local function selectEquipped(slot: Types.GearSlot)
	disarmSalvage()
	selectedUid = nil
	selectedSlot = slot
	renderAll()
end

local function renderGear(char: Types.CharacterData, profile: Types.PlayerProfile)
	local classDef = Classes[char.class]

	for _, slotId in PAPER_DOLL do
		local slot = dollSlots[slotId]
		local item = char.equipment[slotId]
		if item then
			slot.setLabel(
				StatText.abbreviation(StatText.itemName(item)),
				Theme.rarityColor(item.rarity)
			)
			slot.label.TextSize = Theme.textSize.label
			slot.setBorder(Theme.rarityColor(item.rarity))
			slot.setCount(nil)
		else
			slot.setLabel(StatText.slotName(slotId), colors.textDisabled)
			slot.label.TextSize = 11
			slot.setBorder(nil)
			slot.setCount(nil)
		end
		slot.setSelected(selectedSlot == slotId)
	end

	for index = 1, Config.INVENTORY_SIZE do
		local slot = gridSlots[index]
		local item = char.inventory[index]
		if item then
			local color = Theme.rarityColor(item.rarity)
			slot.setLabel(StatText.abbreviation(StatText.itemName(item)), color)
			slot.setBorder(color)
			slot.setCount(tostring(item.ilvl))
			local upgrade = classDef ~= nil
				and Inventory.passesFilter(item, "UpgradesOnly", char, classDef)
			slot.setBadge(if upgrade then StatText.ARROW_UP else nil, colors.good)
			slot.setSelected(selectedUid == item.uid)
		else
			slot.setLabel("", colors.text)
			slot.setBorder(nil)
			slot.setCount(nil)
			slot.setBadge(nil)
			slot.setSelected(false)
		end
	end

	filterControl.setSelected(profile.settings.lootFilter)
	infoLabel.Text =
		`Level {char.level}\nGold {StatText.formatInt(profile.gold)}\nShard dust {StatText.formatInt(
			profile.shardDust
		)}`
	renderDetail(char)
end

----------------------------------------------------------------------
-- Skills tab
----------------------------------------------------------------------

local function closePicker()
	picker = nil
end

local function pickerRow(): OptionRow
	local row: OptionRow
	local button = Kit.button({
		name = "Option",
		size = UDim2.new(1, -6, 0, 46),
		onActivated = function()
			if row.onPick then
				row.onPick()
			end
		end,
		parent = pickerScroller,
	})
	button.frame.Text = ""
	local title = Kit.label({
		name = "Title",
		bold = true,
		size = UDim2.new(1, -16, 0, 20),
		position = UDim2.fromOffset(8, 4),
		truncate = true,
		parent = button.frame,
	})
	local sub = Kit.label({
		name = "Sub",
		textSize = Theme.textSize.small,
		color = colors.textDim,
		size = UDim2.new(1, -16, 0, 18),
		position = UDim2.fromOffset(8, 24),
		truncate = true,
		parent = button.frame,
	})
	row = { button = button, title = title, sub = sub, onPick = nil }
	return row
end

local function addOption(title: string, sub: string, color: Color3, onPick: () -> ())
	local row = pickerPool.acquire()
	pickerOrder += 1
	row.button.frame.LayoutOrder = pickerOrder
	row.button.frame.Visible = true
	row.title.Text = title
	row.title.TextColor3 = color
	row.sub.Text = sub
	row.onPick = function()
		closePicker()
		onPick()
		renderAll()
	end
end

local function skillSubtitle(def: Types.SkillDef): string
	return `{def.damageType}  -  {def.manaCost} mana  -  {def.cooldown}s`
end

local function renderPicker(char: Types.CharacterData)
	pickerPool.releaseAll()
	pickerOrder = 0
	local p = picker
	if p == nil or not canEdit() then
		picker = nil
		pickerTitle.Text = if canEdit()
			then "Tap a skill, rune socket or potion."
			else "Change loadout between runs."
		return
	end

	local classDef = Classes[char.class]
	if p.kind == "skill" then
		pickerTitle.Text = `Skill for slot {p.slot}`
		local current = char.skills[p.slot]
		if current and current.skill ~= "" then
			addOption("Empty slot", "Remove the skill", colors.textDim, function()
				fire("SetSkillSlot", p.slot, "")
			end)
		end
		for _, id in char.ownedSkills do
			local def = Skills[id]
			local usable = def ~= nil
				and def.class == char.class
				and def.delivery ~= "Dash"
				and not (
					classDef ~= nil and (classDef.basicAttack == id or classDef.dashSkill == id)
				)
			if usable and def then
				local usedElsewhere = false
				for i, other in char.skills do
					if i ~= p.slot and other.skill == id then
						usedElsewhere = true
					end
				end
				if not usedElsewhere and not (current and current.skill == id) then
					addOption(
						def.name,
						skillSubtitle(def),
						Theme.damageTypeColor(def.damageType),
						function()
							fire("SetSkillSlot", p.slot, id)
						end
					)
				end
			end
		end
	elseif p.kind == "rune" then
		pickerTitle.Text = `Rune for slot {p.slot}, socket {p.socket}`
		local loadout = char.skills[p.slot]
		local def = if loadout then Skills[loadout.skill] else nil
		if loadout == nil or def == nil then
			return
		end
		if loadout.runes[p.socket] ~= nil then
			addOption("Remove rune", "Empty this socket", colors.textDim, function()
				fire("SetRune", p.slot, p.socket, "")
			end)
		end
		local target = math.min(p.socket, #loadout.runes + 1)
		local ids: { string } = {}
		for id in Runes do
			table.insert(ids, id)
		end
		table.sort(ids)
		for _, id in ids do
			local rune = Runes[id]
			local fits = table.find(rune.appliesTo, def.delivery) ~= nil
			local duplicate = false
			for i, other in loadout.runes do
				if other == id and i ~= target then
					duplicate = true
				end
			end
			local owned = char.ownedRunes[id] or 0
			local free = owned - Loadout.runesInUse(char, id, p.slot, target)
			if fits and not duplicate and free > 0 and loadout.runes[target] ~= id then
				addOption(`{rune.name}  x{free}`, rune.description, colors.text, function()
					fire("SetRune", p.slot, p.socket, id)
				end)
			end
		end
	else
		pickerTitle.Text = `Potion for slot {p.slot}`
		local loadout = char.potions[p.slot]
		local filled = loadout ~= nil and loadout.potion ~= ""
		-- A filled slot keeps its slider value; an empty one gets the potion's own default.
		local keep = if loadout then loadout.threshold else Loadout.MIN_THRESHOLD
		if filled then
			addOption("Empty slot", "Remove the potion", colors.textDim, function()
				fire("SetPotion", p.slot, "", keep)
			end)
		end
		local ids: { string } = {}
		for id in Potions do
			table.insert(ids, id)
		end
		table.sort(ids)
		for _, id in ids do
			local def = Potions[id]
			local usedElsewhere = false
			for i, other in char.potions do
				if i ~= p.slot and other.potion == id then
					usedElsewhere = true
				end
			end
			if not usedElsewhere and not (loadout and loadout.potion == id) then
				addOption(def.name, def.description, Theme.color(def.color), function()
					local threshold = if filled then keep else def.defaultThreshold
					fire(
						"SetPotion",
						p.slot,
						id,
						math.clamp(threshold, Loadout.MIN_THRESHOLD, Loadout.MAX_THRESHOLD)
					)
				end)
			end
		end
	end
end

local function thresholdText(def: Types.PotionDef, threshold: number): string
	if def.trigger == "HealthBelow" then
		return `Drinks below {percent(threshold)}% health`
	elseif def.trigger == "ManaBelow" then
		return `Drinks below {percent(threshold)}% mana`
	end
	return def.description
end

local function renderSkills(char: Types.CharacterData)
	local editable = canEdit()
	local p = picker

	for i = 1, Config.SKILL_SLOTS do
		local row = skillRows[i]
		local loadout = char.skills[i]
		local unlock = Config.SKILL_SLOT_LEVELS[i] or math.huge
		local locked = char.level < unlock
		local def = if loadout and loadout.skill ~= "" then Skills[loadout.skill] else nil

		row.icon.setSelected(p ~= nil and p.kind ~= "potion" and p.slot == i)
		if locked then
			row.icon.setLabel(`Lv {unlock}`, colors.textDisabled)
			row.icon.label.TextSize = Theme.textSize.small
			row.icon.setBorder(nil)
			row.icon.setDim(true)
			row.name.Text = `Slot {i}`
			row.name.TextColor3 = colors.textDisabled
			row.sub.Text = `Unlocks at level {unlock}`
		elseif def == nil then
			row.icon.setLabel("+", colors.textDim)
			row.icon.label.TextSize = Theme.textSize.title
			row.icon.setBorder(nil)
			row.icon.setDim(false)
			row.name.Text = `Slot {i}  -  empty`
			row.name.TextColor3 = colors.textDim
			row.sub.Text = if editable then "Tap to choose a skill" else ""
		else
			local tint = Theme.damageTypeColor(def.damageType)
			row.icon.setLabel(StatText.abbreviation(def.name), tint)
			row.icon.label.TextSize = Theme.textSize.label
			row.icon.setBorder(tint)
			row.icon.setDim(false)
			row.name.Text = def.name
			row.name.TextColor3 = colors.text
			row.sub.Text = skillSubtitle(def)
		end

		for k = 1, MAX_SOCKETS do
			local socket = row.sockets[k]
			local visible = def ~= nil and not locked and k <= def.runeSockets
			socket.frame.Visible = visible
			if visible and loadout then
				local runeId = loadout.runes[k]
				local rune = if runeId then Runes[runeId] else nil
				socket.setSelected(p ~= nil and p.kind == "rune" and p.slot == i and p.socket == k)
				if rune then
					socket.setLabel(StatText.abbreviation(rune.name), colors.text)
					socket.label.TextSize = Theme.textSize.body
					socket.setBorder(colors.primary)
					socket.setDim(false)
				else
					local reachable = k <= #loadout.runes + 1
					socket.setLabel(if reachable then "+" else "", colors.textDim)
					socket.label.TextSize = Theme.textSize.label
					socket.setBorder(nil)
					socket.setDim(not reachable)
				end
			end
		end
	end

	for i = 1, Config.POTION_SLOTS do
		local row = potionRows[i]
		local loadout = char.potions[i]
		local unlock = Config.POTION_SLOT_LEVELS[i] or math.huge
		local locked = char.level < unlock
		local def = if loadout and loadout.potion ~= "" then Potions[loadout.potion] else nil
		row.icon.setSelected(p ~= nil and p.kind == "potion" and p.slot == i)
		row.slider.frame.Visible = false
		if locked then
			row.icon.setLabel(`Lv {unlock}`, colors.textDisabled)
			row.icon.label.TextSize = Theme.textSize.small
			row.icon.setBorder(nil)
			row.icon.setDim(true)
			row.name.Text = `Potion slot {i}`
			row.name.TextColor3 = colors.textDisabled
			row.sub.Text = `Unlocks at level {unlock}`
		elseif def == nil then
			row.icon.setLabel("+", colors.textDim)
			row.icon.label.TextSize = Theme.textSize.title
			row.icon.setBorder(nil)
			row.icon.setDim(false)
			row.name.Text = `Potion slot {i}  -  empty`
			row.name.TextColor3 = colors.textDim
			row.sub.Text = if editable then "Tap to choose a potion" else ""
		else
			local tint = Theme.color(def.color)
			row.icon.setLabel(string.sub(def.name, 1, 1), tint)
			row.icon.label.TextSize = Theme.textSize.label
			row.icon.setBorder(tint)
			row.icon.setDim(false)
			row.name.Text = def.name
			row.name.TextColor3 = colors.text
			row.sub.Text = thresholdText(def, loadout.threshold)
			local adjustable = def.trigger == "HealthBelow" or def.trigger == "ManaBelow"
			row.slider.frame.Visible = adjustable
			row.slider.setValue(loadout.threshold)
			row.slider.setEnabled(editable)
		end
	end

	renderPicker(char)
end

----------------------------------------------------------------------
-- Rendering
----------------------------------------------------------------------

-- Wide: detail / picker sit beside the lists. Narrow (small phones): the
-- window shrinks to the screen and they cover the lists while in use.
local function updateOverlays()
	local hasSelection = selectedUid ~= nil or selectedSlot ~= nil
	detailPanel.Visible = not narrow or hasSelection
	detailBack.frame.Visible = narrow
	pickerPanel.Visible = not narrow or picker ~= nil
	pickerBack.frame.Visible = narrow
end

local function applyLayout()
	local design = Kit.designSize(uiRoot)
	local width = math.min(WINDOW_WIDTH, design.X - WINDOW_MARGIN)
	local height = math.min(WINDOW_HEIGHT, design.Y - WINDOW_MARGIN)
	window.group.Size = UDim2.fromOffset(width, height)
	narrow = width < WINDOW_WIDTH
	local inner = width - 16
	if narrow then
		detailPanel.Position = UDim2.fromOffset(164, 0)
		detailPanel.Size = UDim2.fromOffset(inner - 164, 309)
		pickerPanel.Position = UDim2.fromOffset(0, 0)
		pickerPanel.Size = UDim2.fromOffset(inner, 309)
	else
		detailPanel.Position = UDim2.fromOffset(DETAIL_X, 0)
		detailPanel.Size = UDim2.fromOffset(224, 309)
		pickerPanel.Position = UDim2.fromOffset(416, 0)
		pickerPanel.Size = UDim2.fromOffset(408, 309)
	end
	local backRoom = if narrow then 36 else 0
	detailScroller.Position = UDim2.fromOffset(0, backRoom)
	detailScroller.Size = UDim2.new(1, 0, 1, -(Theme.minTouch + 6 + backRoom))
	updateOverlays()
end

local function applyTab()
	gearPage.Visible = currentTab == "Gear"
	skillsPage.Visible = currentTab == "Skills"
	for id, button in tabButtons do
		button.setStyle(if id == currentTab then "primary" else "ghost")
	end
end

renderAll = function()
	if not window.isShown() then
		return
	end
	local s = ClientState.profileSync :: Protocol.ProfileSync?
	local char = activeCharacter()
	if s == nil or char == nil then
		return
	end
	if currentTab == "Gear" then
		renderGear(char, s.profile)
	else
		renderSkills(char)
	end
	updateOverlays()
end

----------------------------------------------------------------------
-- Build
----------------------------------------------------------------------

local function buildGearPage(body: Frame)
	gearPage = Kit.container({ name = "Gear", size = UDim2.fromScale(1, 1), parent = body })

	-- Paper doll: 3 x 3 cells.
	local doll = Kit.container({
		name = "PaperDoll",
		size = UDim2.fromOffset(156, 156),
		parent = gearPage,
	})
	Kit.grid(doll, Vector2.new(48, 48), 6)
	for index, slotId in PAPER_DOLL do
		dollSlots[slotId] = Kit.iconSlot({
			name = slotId,
			layoutOrder = index,
			onActivated = function()
				selectEquipped(slotId)
			end,
			parent = doll,
		})
	end
	infoLabel = Kit.label({
		name = "Info",
		textSize = Theme.textSize.small,
		color = colors.textDim,
		alignY = Enum.TextYAlignment.Top,
		size = UDim2.fromOffset(156, 70),
		position = UDim2.fromOffset(0, 168),
		parent = gearPage,
	})

	-- Loot filter + grid.
	local gridWidth = GRID_COLUMNS * CELL + (GRID_COLUMNS - 1) * 4
	filterControl = Kit.segmented({
		name = "LootFilter",
		options = FILTERS,
		size = UDim2.fromOffset(gridWidth, 32),
		position = UDim2.fromOffset(164, 0),
		onSelected = function(id: string)
			fire("SetLootFilter", id)
		end,
		parent = gearPage,
	})
	local grid = Kit.container({
		name = "Grid",
		size = UDim2.fromOffset(gridWidth, 270),
		position = UDim2.fromOffset(164, 40),
		parent = gearPage,
	})
	Kit.grid(grid, Vector2.new(CELL, CELL), 4)
	for index = 1, Config.INVENTORY_SIZE do
		gridSlots[index] = Kit.iconSlot({
			name = `Cell{index}`,
			layoutOrder = index,
			onActivated = function()
				local char = activeCharacter()
				local item = if char then char.inventory[index] else nil
				if item then
					selectInventory(item.uid)
				end
			end,
			parent = grid,
		})
	end

	-- Detail panel.
	local detail = Kit.panel({
		name = "Detail",
		size = UDim2.fromOffset(224, 309),
		position = UDim2.fromOffset(DETAIL_X, 0),
		color = colors.panelRaised,
		padding = Theme.spacing.sm,
		zIndex = 5,
		parent = gearPage,
	})
	detailPanel = detail
	-- Narrow screens show the detail panel over the grid; this goes back.
	detailBack = Kit.button({
		name = "Back",
		text = "< Back",
		textSize = Theme.textSize.small,
		size = UDim2.fromOffset(80, 30),
		position = UDim2.fromScale(1, 0),
		anchor = Vector2.new(1, 0),
		zIndex = 6,
		visible = false,
		onActivated = function()
			selectedUid = nil
			selectedSlot = nil
			disarmSalvage()
			renderAll()
		end,
		parent = detail,
	})
	detailScroller = Kit.scroller({
		size = UDim2.new(1, 0, 1, -(Theme.minTouch + 6)),
		spacing = 3,
		parent = detail,
	})
	detailPool = Kit.pool(
		function(): TextLabel
			return Kit.label({
				size = UDim2.new(1, -6, 0, 0),
				wrap = true,
				autoHeight = true,
				parent = detailScroller,
			})
		end,
		nil,
		function(label: TextLabel)
			label.Visible = false
		end
	)
	local buttonRow = Kit.container({
		name = "Actions",
		size = UDim2.new(1, 0, 0, Theme.minTouch),
		position = UDim2.new(0, 0, 1, -Theme.minTouch),
		parent = detail,
	})
	Kit.list(buttonRow, { direction = "Horizontal", padding = Theme.spacing.xs })
	for i = 1, 3 do
		detailButtons[i] = Kit.button({
			name = `Action{i}`,
			textSize = Theme.textSize.small,
			layoutOrder = i,
			visible = false,
			onActivated = function()
				local action = detailActions[i]
				if action then
					action()
				end
			end,
			parent = buttonRow,
		})
	end
end

local function buildSkillsPage(body: Frame)
	skillsPage = Kit.container({ name = "Skills", size = UDim2.fromScale(1, 1), parent = body })

	local left = Kit.container({
		name = "Loadout",
		size = UDim2.fromOffset(408, 309),
		parent = skillsPage,
	})
	for i = 1, Config.SKILL_SLOTS do
		local frame = Kit.container({
			name = `Skill{i}`,
			size = UDim2.fromOffset(408, 48),
			position = UDim2.fromOffset(0, (i - 1) * 52),
			parent = left,
		})
		local icon = Kit.iconSlot({
			size = UDim2.fromOffset(44, 44),
			position = UDim2.fromOffset(0, 2),
			onActivated = function()
				local char = activeCharacter()
				if char == nil or not canEdit() then
					return
				end
				if char.level < (Config.SKILL_SLOT_LEVELS[i] or math.huge) then
					return
				end
				picker = { kind = "skill", slot = i, socket = 0 }
				renderAll()
			end,
			parent = frame,
		})
		local name = Kit.label({
			bold = true,
			size = UDim2.fromOffset(190, 22),
			position = UDim2.fromOffset(50, 3),
			truncate = true,
			parent = frame,
		})
		local sub = Kit.label({
			textSize = Theme.textSize.small,
			color = colors.textDim,
			size = UDim2.fromOffset(190, 18),
			position = UDim2.fromOffset(50, 25),
			truncate = true,
			parent = frame,
		})
		local sockets: { Kit.IconSlot } = {}
		for k = 1, MAX_SOCKETS do
			sockets[k] = Kit.iconSlot({
				name = `Socket{k}`,
				size = UDim2.fromOffset(44, 44),
				position = UDim2.fromOffset(250 + (k - 1) * 52, 2),
				onActivated = function()
					local char = activeCharacter()
					local loadout = if char then char.skills[i] else nil
					if loadout == nil or not canEdit() or k > #loadout.runes + 1 then
						return
					end
					picker = { kind = "rune", slot = i, socket = k }
					renderAll()
				end,
				parent = frame,
			})
		end
		skillRows[i] = { frame = frame, icon = icon, name = name, sub = sub, sockets = sockets }
	end

	local potionTop = 4 * 52 + 6
	for i = 1, Config.POTION_SLOTS do
		local frame = Kit.container({
			name = `Potion{i}`,
			size = UDim2.fromOffset(408, 46),
			position = UDim2.fromOffset(0, potionTop + (i - 1) * 50),
			parent = left,
		})
		local icon = Kit.iconSlot({
			size = UDim2.fromOffset(44, 44),
			position = UDim2.fromOffset(0, 1),
			onActivated = function()
				local char = activeCharacter()
				if char == nil or not canEdit() then
					return
				end
				if char.level < (Config.POTION_SLOT_LEVELS[i] or math.huge) then
					return
				end
				picker = { kind = "potion", slot = i, socket = 0 }
				renderAll()
			end,
			parent = frame,
		})
		local name = Kit.label({
			bold = true,
			size = UDim2.fromOffset(170, 22),
			position = UDim2.fromOffset(50, 2),
			truncate = true,
			parent = frame,
		})
		local sub = Kit.label({
			textSize = Theme.textSize.small,
			color = colors.textDim,
			size = UDim2.fromOffset(170, 18),
			position = UDim2.fromOffset(50, 24),
			truncate = true,
			parent = frame,
		})
		local slider = Kit.slider({
			size = UDim2.fromOffset(170, 28),
			position = UDim2.fromOffset(232, 9),
			min = Loadout.MIN_THRESHOLD,
			max = Loadout.MAX_THRESHOLD,
			step = 0.05,
			value = 0.5,
			fillColor = colors.primary,
			onChange = function(value: number)
				local char = activeCharacter()
				local loadout = if char then char.potions[i] else nil
				local def = if loadout then Potions[loadout.potion] else nil
				if def then
					sub.Text = thresholdText(def, value)
				end
			end,
			onCommit = function(value: number)
				local char = activeCharacter()
				local loadout = if char then char.potions[i] else nil
				if loadout and loadout.potion ~= "" and canEdit() then
					fire(
						"SetPotion",
						i,
						loadout.potion,
						math.clamp(value, Loadout.MIN_THRESHOLD, Loadout.MAX_THRESHOLD)
					)
				end
			end,
			parent = frame,
		})
		potionRows[i] = { frame = frame, icon = icon, name = name, sub = sub, slider = slider }
	end

	local right = Kit.panel({
		name = "Picker",
		size = UDim2.fromOffset(408, 309),
		position = UDim2.fromOffset(416, 0),
		color = colors.panelRaised,
		padding = Theme.spacing.sm,
		zIndex = 5,
		parent = skillsPage,
	})
	pickerPanel = right
	pickerBack = Kit.button({
		name = "Back",
		text = "< Back",
		textSize = Theme.textSize.small,
		size = UDim2.fromOffset(80, 26),
		position = UDim2.fromScale(1, 0),
		anchor = Vector2.new(1, 0),
		zIndex = 6,
		visible = false,
		onActivated = function()
			picker = nil
			renderAll()
		end,
		parent = right,
	})
	pickerTitle = Kit.label({
		bold = true,
		size = UDim2.new(1, -88, 0, 24),
		truncate = true,
		parent = right,
	})
	pickerScroller = Kit.scroller({
		size = UDim2.new(1, 0, 1, -30),
		position = UDim2.fromOffset(0, 30),
		spacing = 4,
		parent = right,
	})
	pickerPool = Kit.pool(pickerRow, nil, function(row: OptionRow)
		row.onPick = nil
		row.button.frame.Visible = false
	end)
end

local function buildWindow()
	local _, root = Kit.screenGui("Inventory", 30)
	uiRoot = root
	window = Kit.window({
		name = "InventoryWindow",
		parent = root,
		title = "Inventory",
		size = UDim2.fromOffset(WINDOW_WIDTH, WINDOW_HEIGHT),
		onClose = function()
			InventoryController.close()
		end,
	})
	for index, id in { "Gear", "Skills" } do
		tabButtons[id] = Kit.button({
			name = `Tab{id}`,
			text = id,
			style = "ghost",
			size = UDim2.fromOffset(100, Theme.minTouch - 10),
			position = UDim2.new(0, 190 + (index - 1) * 108, 0.5, 0),
			anchor = Vector2.new(0, 0.5),
			onActivated = function()
				currentTab = id :: Tab
				picker = nil
				applyTab()
				renderAll()
			end,
			parent = window.header,
		})
	end
	buildGearPage(window.body)
	buildSkillsPage(window.body)
	applyTab()
	applyLayout()
	local connection = uiRoot:GetAttributeChangedSignal("DesignWidth"):Connect(applyLayout)
	table.insert(cleanups, function()
		connection:Disconnect()
	end)
end

local function buildBag()
	local _, bagRoot = Kit.screenGui("BagButton", 11)
	bagButton = Kit.button({
		name = "Bag",
		text = "Bag",
		size = UDim2.fromOffset(64, Theme.minTouch),
		position = BAG_HIDDEN,
		anchor = Vector2.new(1, 0),
		visible = false,
		onActivated = function()
			InventoryController.open("Gear")
		end,
		parent = bagRoot,
	})
end

local function updateBag()
	local show = phase == "Running" and ClientState.inCombat ~= true and not ClientState.menuOpen
	if show then
		bagButton.frame.Visible = true
		Kit.tween(bagButton.frame, Kit.MEDIUM, { Position = BAG_SHOWN })
	elseif bagButton.frame.Visible then
		Kit.tween(bagButton.frame, Kit.FAST, { Position = BAG_HIDDEN }).Completed:Once(function()
			if
				not (
					phase == "Running"
					and ClientState.inCombat ~= true
					and not ClientState.menuOpen
				)
			then
				bagButton.frame.Visible = false
			end
		end)
	end
end

----------------------------------------------------------------------
-- Open / close
----------------------------------------------------------------------

function InventoryController.open(tab: Tab?)
	-- Gear can only be inspected out of combat during a run.
	if phase == "Running" and ClientState.inCombat == true then
		return
	end
	currentTab = tab or currentTab
	picker = nil
	applyTab()
	window.show(true)
	ClientState.setMenuOpen(true)
	renderAll()
end

function InventoryController.close()
	if not window.isShown() then
		return
	end
	window.show(false)
	disarmSalvage()
	-- Menu screens still cover play outside a run; during a run play resumes.
	ClientState.setMenuOpen(phase ~= "Running")
end

local function onInput(input: InputObject, processed: boolean)
	local key = input.KeyCode
	if key == Enum.KeyCode.ButtonB or key == Enum.KeyCode.Escape then
		-- Escape also opens Roblox's own menu; it is only a secondary close key.
		InventoryController.close()
	elseif key == Enum.KeyCode.DPadUp or key == Enum.KeyCode.ButtonSelect then
		if window.isShown() then
			InventoryController.close()
		else
			InventoryController.open("Gear")
		end
	elseif key == Enum.KeyCode.I and not processed then
		if window.isShown() then
			InventoryController.close()
		else
			InventoryController.open("Gear")
		end
	end
end

----------------------------------------------------------------------
-- Lifecycle
----------------------------------------------------------------------

function InventoryController.init() end

function InventoryController.start()
	buildWindow()
	buildBag()

	track(ClientState.profileChanged, renderAll)
	track(ClientState.runStateChanged, function(state: Protocol.RunState)
		local wasRunning = phase == "Running"
		phase = state.phase
		-- Never leave the window open while play resumes (menuOpen would disagree).
		if phase == "Running" and not wasRunning and window.isShown() then
			InventoryController.close()
		end
		disarmSalvage()
		renderAll()
		updateBag()
	end)
	track(ClientState.combatChanged, function(inCombat: boolean)
		if inCombat and window.isShown() and phase == "Running" then
			InventoryController.close()
		end
		updateBag()
	end)
	track(ClientState.menuOpenChanged, updateBag)
	track(ClientState.openPanelRequested, function(panel: string)
		InventoryController.open(if panel == "Skills" then "Skills" else "Gear")
	end)

	local connection = UserInputService.InputBegan:Connect(onInput)
	table.insert(cleanups, function()
		connection:Disconnect()
	end)

	if ClientState.runState then
		phase = (ClientState.runState :: Protocol.RunState).phase
	end
	updateBag()
end

function InventoryController.destroy()
	for _, cleanup in cleanups do
		cleanup()
	end
	table.clear(cleanups)
end

return InventoryController
