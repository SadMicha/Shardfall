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

local Client: any = (script.Parent :: Instance).Parent
local ClientState: any = require(Client.ClientState)
local Kit = require(Client.UI.Kit)
local Theme = require(Client.UI.Theme)

local Shared: any = ReplicatedStorage:WaitForChild("Shared")
local Config = require(ReplicatedStorage.Shared.Config)
local Inventory = require(ReplicatedStorage.Shared.Logic.Inventory)
local ItemBases = (require :: any)(Shared.Data.ItemBases) :: { [string]: Types.ItemBaseDef }
local Loadout = require(ReplicatedStorage.Shared.Logic.Loadout)
local Protocol = require(ReplicatedStorage.Shared.Net.Protocol)
local Remotes = require(ReplicatedStorage.Shared.Net.Remotes)
local StatText = require(ReplicatedStorage.Shared.Logic.StatText)
local Stats = require(ReplicatedStorage.Shared.Logic.Stats)
local Types = require(ReplicatedStorage.Shared.Types)

local Classes = (require :: any)(Shared.Data.Classes) :: { [string]: Types.ClassDef }
local Potions = (require :: any)(Shared.Data.Potions) :: { [string]: Types.PotionDef }
local Rarities = (require :: any)(Shared.Data.Rarities) :: { [string]: Types.RarityDef }
local Runes = (require :: any)(Shared.Data.Runes) :: { [string]: Types.RuneDef }
local Skills = (require :: any)(Shared.Data.Skills) :: { [string]: Types.SkillDef }
local SignalModule = (require :: any)(Shared.Util.Signal) :: { new: () -> any }

local colors = Theme.colors

local WINDOW_SIZE = UDim2.fromOffset(840, 372)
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

local InventoryController = {}

local cleanups: { () -> () } = {}

local gui: ScreenGui
local root: Frame
local window: Kit.Window
local tabButtons: { [string]: Kit.Button } = {}
local gearPage: Frame
local skillsPage: Frame

-- Gear tab widgets
local dollSlots: { [string]: Kit.IconSlot } = {}
local gridSlots: { Kit.IconSlot } = {}
local filterControl: Kit.Segmented
local infoLabel: TextLabel
local hintLabel: TextLabel
local detailScroller: ScrollingFrame
local detailPool: Kit.Pool<TextLabel>
local detailButtons: { Kit.Button } = {}
local detailButtonRow: Frame

-- Skills tab widgets
local skillRows: { SkillRow } = {}
local potionRows: { PotionRow } = {}
local pickerTitle: TextLabel
local pickerScroller: ScrollingFrame
local pickerPool: Kit.Pool<OptionRow>

-- Bag button
local bagGui: ScreenGui
local bagRoot: Frame
local bagButton: Kit.Button

-- State
local currentTab: Tab = "Gear"
local phase: Protocol.RunPhase = "Menu"
local selectedUid: string? = nil
local selectedSlot: Types.GearSlot? = nil
local picker: Picker? = nil
local salvageArmedUid: string? = nil
local salvageToken = 0
local sliderDragging = false
local rowOrder = 0

----------------------------------------------------------------------
-- Helpers
----------------------------------------------------------------------

local function openPanelSignal(): any
	if ClientState.openPanelRequested == nil then
		ClientState.openPanelRequested = SignalModule.new()
	end
	return ClientState.openPanelRequested
end

local function combatSignal(): any
	if ClientState.combatChanged == nil then
		ClientState.combatChanged = SignalModule.new()
	end
	return ClientState.combatChanged
end

local function fire(name: Remotes.RemoteName, ...: any)
	(Remotes.get(name) :: RemoteEvent):FireServer(...)
end

local function sync(): Protocol.ProfileSync?
	return ClientState.profileSync :: Protocol.ProfileSync?
end

local function activeCharacter(): Types.CharacterData?
	local s = sync()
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
local function referenceFor(char: Types.CharacterData, item: Types.ItemInstance): Types.ItemInstance?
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

local function setTextIfChanged(label: TextLabel, text: string)
	if label.Text ~= text then
		label.Text = text
	end
end

local function percent(fraction: number): number
	return math.floor(fraction * 100 + 0.5)
end

----------------------------------------------------------------------
-- Detail panel (Gear tab)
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

local function layoutDetailButtons(count: number)
	for i, button in detailButtons do
		button.frame.Visible = i <= count
		if i <= count then
			button.frame.Size =
				UDim2.new(1 / count, -Theme.spacing.xs * (count - 1) / count, 1, 0)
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
	layoutDetailButtons(0)

	local item: Types.ItemInstance? = nil
	local equipped = false
	if selectedUid then
		item = itemOf(char, selectedUid)
	elseif selectedSlot then
		item = char.equipment[selectedSlot]
		equipped = item ~= nil
	end
	if item == nil then
		selectedUid = nil
		selectedSlot = nil
		addRow("Tap an item to see its stats.", colors.textDim)
		return
	end

	local rarityColor = Theme.rarityColor(item.rarity)
	addRow(StatText.itemName(item), rarityColor, Theme.textSize.label, true)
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

	local base = ItemBases[item.base]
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

	-- Action buttons.
	local uid = item.uid
	local needsConfirm = rarityOrder(item.rarity) >= CONFIRM_MIN_RARITY_ORDER
	local salvageButton = detailButtons[3]
	salvageButton.setAccent(nil)
	if needsConfirm and salvageArmedUid == uid then
		salvageButton.setText("Confirm?")
		salvageButton.setAccent(colors.warning)
	else
		salvageButton.setText("Salvage")
	end
	local salvageAction = function()
		if needsConfirm and salvageArmedUid ~= uid then
			salvageArmedUid = uid
			salvageToken += 1
			local token = salvageToken
			task.delay(CONFIRM_SECONDS, function()
				if token == salvageToken then
					salvageArmedUid = nil
					local c = activeCharacter()
					if c then
						renderDetail(c)
					end
				end
			end)
			renderDetail(char)
			return
		end
		disarmSalvage()
		selectedUid = nil
		fire("SalvageItem", uid)
	end

	if equipped then
		local slot = selectedSlot :: Types.GearSlot
		detailButtons[1].setText("Unequip")
		detailButtons[1].setEnabled(true)
		detailButtons[1].frame:SetAttribute("Action", "unequip")
		layoutDetailButtons(1)
		detailActions[1] = function()
			fire("UnequipItem", slot)
		end
		return
	end

	local isRing = base ~= nil and base.kind == "Ring"
	if isRing then
		detailButtons[1].setText("Ring 1")
		detailButtons[2].setText("Ring 2")
		detailActions[1] = function()
			fire("EquipItem", uid, "Ring1")
		end
		detailActions[2] = function()
			fire("EquipItem", uid, "Ring2")
		end
		detailButtons[1].setEnabled(not tooLow)
		detailButtons[2].setEnabled(not tooLow)
		detailActions[3] = salvageAction
		layoutDetailButtons(3)
	else
		detailButtons[1].setText("Equip")
		detailButtons[1].setEnabled(not tooLow)
		detailActions[1] = function()
			fire("EquipItem", uid)
		end
		-- Salvage takes the second position when there is no second equip.
		detailButtons[2].setText(salvageButton.frame.Text)
		detailButtons[2].setAccent(if needsConfirm and salvageArmedUid == uid then colors.warning else nil)
		detailButtons[2].setEnabled(true)
		detailActions[2] = salvageAction
		layoutDetailButtons(2)
	end
end

