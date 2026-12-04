--!strict
-- Out-of-run screens: main menu (phase "Menu") and the results panel
-- (phase "Completed" / "Failed"). Sends StartRun / LeaveRun; opens the
-- Inventory / Skills panels through ClientState.openPanelRequested (created
-- here or by InventoryController, whichever starts first).
-- Roblox-facing: cannot run under Lune.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Client: any = (script.Parent :: Instance).Parent
local ClientState: any = require(Client.ClientState)
local Kit = require(Client.UI.Kit)
local Theme = require(Client.UI.Theme)

local Shared: any = ReplicatedStorage:WaitForChild("Shared")
local Protocol = require(ReplicatedStorage.Shared.Net.Protocol)
local Remotes = require(ReplicatedStorage.Shared.Net.Remotes)
local StatText = require(ReplicatedStorage.Shared.Logic.StatText)
local Types = require(ReplicatedStorage.Shared.Types)

local Classes = (require :: any)(Shared.Data.Classes) :: { [string]: Types.ClassDef }
local Runs = (require :: any)(Shared.Data.Runs) :: { [string]: Types.RunDef }
local SignalModule = (require :: any)(Shared.Util.Signal) :: { new: () -> any }

local colors = Theme.colors

local DEFAULT_RUN_ID = "AshenFields1"
local REENABLE_SECONDS = 3 -- failsafe if the server never answers

local MenuController = {}

local gui: ScreenGui
local root: Frame
local cleanups: { () -> () } = {}

local menuWindow: Kit.Window
local resultsWindow: Kit.Window
local classLabel: TextLabel
local statsLabel: TextLabel
local runLabel: TextLabel
local enterButton: Kit.Button
local againButton: Kit.Button
local backButton: Kit.Button
local resultTitle: TextLabel
local resultRows: { [string]: TextLabel } = {}

local phase: Protocol.RunPhase = "Menu"
local pendingToken = 0

local function openPanelSignal(): any
	if ClientState.openPanelRequested == nil then
		ClientState.openPanelRequested = SignalModule.new()
	end
	return ClientState.openPanelRequested
end

local function activeCharacter(): Types.CharacterData?
	local sync = ClientState.profileSync :: Protocol.ProfileSync?
	if sync == nil then
		return nil
	end
	return sync.profile.characters[sync.profile.activeCharacter]
end

-- The run offered by the main button: looked up from Data/Runs.
local function defaultRun(): Types.RunDef?
	local run = Runs[DEFAULT_RUN_ID]
	if run then
		return run
	end
	local ids: { string } = {}
	for id in Runs do
		table.insert(ids, id)
	end
	table.sort(ids)
	return if ids[1] then Runs[ids[1]] else nil
end

local function fire(name: Remotes.RemoteName, ...: any)
	(Remotes.get(name) :: RemoteEvent):FireServer(...)
end

-- Disables the run buttons until the server answers with a RunState.
local function lockButtons()
	pendingToken += 1
	local token = pendingToken
	enterButton.setEnabled(false)
	againButton.setEnabled(false)
	backButton.setEnabled(false)
	task.delay(REENABLE_SECONDS, function()
		if token == pendingToken then
			enterButton.setEnabled(true)
			againButton.setEnabled(true)
			backButton.setEnabled(true)
		end
	end)
end

local function unlockButtons()
	pendingToken += 1
	enterButton.setEnabled(true)
	againButton.setEnabled(true)
	backButton.setEnabled(true)
end

local function startRun()
	local run = defaultRun()
	if run == nil then
		return
	end
	lockButtons()
	fire("StartRun", run.id)
end

----------------------------------------------------------------------
-- Build
----------------------------------------------------------------------

local function statRow(parent: Instance, order: number, caption: string): TextLabel
	local row = Kit.container({
		name = caption,
		size = UDim2.new(1, 0, 0, 24),
		layoutOrder = order,
		parent = parent,
	})
	Kit.label({
		text = caption,
		color = colors.textDim,
		size = UDim2.fromScale(0.6, 1),
		parent = row,
	})
	return Kit.label({
		name = "Value",
		text = "-",
		bold = true,
		alignX = Enum.TextXAlignment.Right,
		size = UDim2.fromScale(0.4, 1),
		position = UDim2.fromScale(0.6, 0),
		parent = row,
	})
end

local function buildMenu()
	menuWindow = Kit.window({
		name = "MainMenu",
		parent = root,
		title = "SHARDFALL",
		size = UDim2.fromOffset(460, 320),
	})
	menuWindow.close.frame.Visible = false

	local body = menuWindow.body
	Kit.list(body, { padding = Theme.spacing.sm })

	local summary = Kit.panel({
		name = "Character",
		size = UDim2.new(1, 0, 0, 78),
		color = colors.panelRaised,
		padding = Theme.spacing.md,
		layoutOrder = 1,
		parent = body,
	})
	classLabel = Kit.label({
		text = "",
		textSize = Theme.textSize.label,
		bold = true,
		size = UDim2.new(1, 0, 0, 26),
		parent = summary,
	})
	statsLabel = Kit.label({
		text = "",
		color = colors.textDim,
		size = UDim2.new(1, 0, 0, 24),
		position = UDim2.fromOffset(0, 32),
		parent = summary,
	})

	enterButton = Kit.button({
		name = "EnterRift",
		text = "Enter Rift",
		style = "primary",
		textSize = Theme.textSize.label,
		size = UDim2.new(1, 0, 0, 60),
		layoutOrder = 2,
		onActivated = startRun,
		parent = body,
	})
	runLabel = Kit.label({
		name = "RunName",
		text = "",
		color = colors.textDim,
		alignX = Enum.TextXAlignment.Center,
		size = UDim2.new(1, 0, 0, 20),
		layoutOrder = 3,
		parent = body,
	})

	local row = Kit.container({
		name = "Shortcuts",
		size = UDim2.new(1, 0, 0, Theme.minTouch),
		layoutOrder = 4,
		parent = body,
	})
	Kit.list(row, { direction = "Horizontal", padding = Theme.spacing.sm })
	local half = UDim2.new(0.5, -Theme.spacing.sm / 2, 1, 0)
	Kit.button({
		name = "Inventory",
		text = "Inventory",
		size = half,
		layoutOrder = 1,
		onActivated = function()
			openPanelSignal():fire("Inventory")
		end,
		parent = row,
	})
	Kit.button({
		name = "Skills",
		text = "Skills",
		size = half,
		layoutOrder = 2,
		onActivated = function()
			openPanelSignal():fire("Skills")
		end,
		parent = row,
	})
end

local RESULT_FIELDS = {
	{ "time", "Time" },
	{ "kills", "Kills" },
	{ "deaths", "Deaths" },
	{ "gold", "Gold" },
	{ "xp", "Experience" },
	{ "itemsFound", "Items found" },
	{ "itemsSalvaged", "Items salvaged" },
}

local function buildResults()
	resultsWindow = Kit.window({
		name = "Results",
		parent = root,
		title = "Run complete",
		size = UDim2.fromOffset(420, 372),
	})
	resultsWindow.close.frame.Visible = false
	resultTitle = resultsWindow.title

	local body = resultsWindow.body
	local rows = Kit.panel({
		name = "Rows",
		size = UDim2.new(1, 0, 0, 7 * 24 + 2 * Theme.spacing.md),
		color = colors.panelRaised,
		padding = Theme.spacing.md,
		parent = body,
	})
	Kit.list(rows, { padding = 0 })
	for index, field in RESULT_FIELDS do
		resultRows[field[1]] = statRow(rows, index, field[2])
	end

	local buttons = Kit.container({
		name = "Buttons",
		size = UDim2.new(1, 0, 0, Theme.minTouch),
		position = UDim2.new(0, 0, 1, -Theme.minTouch),
		parent = body,
	})
	againButton = Kit.button({
		name = "RunAgain",
		text = "Run again",
		style = "primary",
		size = UDim2.new(0.5, -Theme.spacing.sm / 2, 1, 0),
		onActivated = startRun,
		parent = buttons,
	})
	backButton = Kit.button({
		name = "Back",
		text = "Back",
		size = UDim2.new(0.5, -Theme.spacing.sm / 2, 1, 0),
		position = UDim2.new(0.5, Theme.spacing.sm / 2, 0, 0),
		onActivated = function()
			lockButtons()
			fire("LeaveRun")
		end,
		parent = buttons,
	})
end

----------------------------------------------------------------------
-- State -> widgets
----------------------------------------------------------------------

local function refreshCharacter()
	local sync = ClientState.profileSync :: Protocol.ProfileSync?
	local char = activeCharacter()
	if sync == nil or char == nil then
		classLabel.Text = "Loading..."
		statsLabel.Text = ""
		return
	end
	local classDef = Classes[char.class]
	classLabel.Text = `{if classDef then classDef.name else char.class}  -  Level {char.level}`
	if classDef then
		classLabel.TextColor3 = Theme.color(classDef.color)
	end
	statsLabel.Text =
		`Gold {StatText.formatInt(sync.profile.gold)}   Shard dust {StatText.formatInt(
			sync.profile.shardDust
		)}`
end

local function refreshResults(state: Protocol.RunState)
	local failed = state.phase == "Failed"
	resultTitle.Text = if failed then "Run failed" else "Rift cleared"
	local summary = state.summary
	if summary == nil then
		for _, label in resultRows do
			label.Text = "-"
		end
		return
	end
	resultRows.time.Text = StatText.formatTime(summary.seconds)
	resultRows.kills.Text = StatText.formatInt(summary.kills)
	resultRows.deaths.Text = StatText.formatInt(summary.deaths)
	resultRows.gold.Text = StatText.formatInt(summary.gold)
	resultRows.xp.Text = StatText.formatInt(summary.xp)
	resultRows.itemsFound.Text = StatText.formatInt(summary.itemsFound)
	resultRows.itemsSalvaged.Text = StatText.formatInt(summary.itemsSalvaged)
end

local function onRunState(state: Protocol.RunState)
	phase = state.phase
	unlockButtons()
	local run = defaultRun()
	runLabel.Text = if run then `{run.name}  -  area level {run.areaLevel}` else ""
	if phase == "Menu" then
		menuWindow.show(true)
		resultsWindow.show(false)
		ClientState.setMenuOpen(true)
	elseif phase == "Completed" or phase == "Failed" then
		refreshResults(state)
		menuWindow.show(false)
		resultsWindow.show(true)
		ClientState.setMenuOpen(true)
	else
		menuWindow.show(false)
		resultsWindow.show(false)
		ClientState.setMenuOpen(false)
	end
end

----------------------------------------------------------------------
-- Lifecycle
----------------------------------------------------------------------

function MenuController.init()
	openPanelSignal()
end

function MenuController.start()
	gui, root = Kit.screenGui("Menu", 20)

	buildMenu()
	buildResults()

	local function track(signal: any, handler: (...any) -> ())
		local connection = signal:connect(handler)
		table.insert(cleanups, function()
			connection:disconnect()
		end)
	end
	track(ClientState.profileChanged, refreshCharacter)
	track(ClientState.runStateChanged, onRunState)

	refreshCharacter()
	if ClientState.runState then
		onRunState(ClientState.runState)
	else
		-- Before the first RunState the player is in the menu.
		menuWindow.show(true)
		ClientState.setMenuOpen(true)
	end
end

function MenuController.destroy()
	for _, cleanup in cleanups do
		cleanup()
	end
	table.clear(cleanups)
	if gui then
		gui:Destroy()
	end
end

return MenuController
