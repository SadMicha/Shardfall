--!strict
-- Greybox UI kit: small factory functions every controller builds from, so
-- all panels share one frame, spacing, corner and font rule (UI/Theme).
-- Roblox-facing (cannot run under Lune). No external packages.
--
-- Scaling: Kit.screenGui returns the ScreenGui plus a `root` Frame. The root
-- carries a UIScale, so children are laid out in "design pixels" and look the
-- same on a phone and on a 4K monitor. The scale is clamped to
-- Theme.scale.min..max, so the design area is only ~Theme.scale.reference
-- (880 x 400) on typical screens: below ~750 px viewport width it gets
-- narrower. Wide panels must read Kit.designSize(root) and adapt.
-- ScreenInsets keeps everything out of notches / the top bar.

local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local Theme = require(script.Parent.Theme)

local colors = Theme.colors

local BAR_EPSILON = 0.004

----------------------------------------------------------------------
-- Types
----------------------------------------------------------------------

export type ButtonStyle = "primary" | "secondary" | "ghost"

export type Common = {
	name: string?,
	parent: Instance?,
	size: UDim2?,
	position: UDim2?,
	anchor: Vector2?,
	layoutOrder: number?,
	zIndex: number?,
	visible: boolean?,
}

export type PanelOptions = Common & {
	color: Color3?,
	strokeColor: Color3?,
	padding: number?,
	transparency: number?,
}

export type LabelOptions = Common & {
	text: string?,
	textSize: number?,
	color: Color3?,
	bold: boolean?,
	alignX: Enum.TextXAlignment?,
	alignY: Enum.TextYAlignment?,
	wrap: boolean?,
	autoHeight: boolean?, -- grow vertically with wrapped text (size.Y.Offset must be 0)
	richText: boolean?,
	truncate: boolean?,
}

export type ButtonOptions = Common & {
	text: string?,
	style: ButtonStyle?,
	textSize: number?,
	onActivated: (() -> ())?,
}

export type Button = {
	frame: TextButton,
	setText: (text: string) -> (),
	setEnabled: (enabled: boolean) -> (),
	setStyle: (style: ButtonStyle) -> (),
	setAccent: (color: Color3?) -> (), -- tint fill (e.g. warning confirm) or nil to reset
	isEnabled: () -> boolean,
}

export type BarOptions = Common & {
	fillColor: Color3,
	text: boolean?, -- add a centred value label
	textSize: number?,
}

export type Bar = {
	frame: Frame,
	fill: Frame,
	label: TextLabel,
	setValue: (fraction: number, instant: boolean?) -> (),
	setText: (text: string) -> (),
	setFillColor: (color: Color3) -> (),
}

export type SlotOptions = Common & {
	onActivated: (() -> ())?,
}

export type IconSlot = {
	frame: TextButton,
	icon: Frame, -- drop-in area: parent an ImageLabel here once art exists
	label: TextLabel, -- placeholder text shown inside the icon area
	setBorder: (color: Color3?) -> (),
	setLabel: (text: string, color: Color3?) -> (),
	setCount: (text: string?) -> (),
	setBadge: (text: string?, color: Color3?) -> (),
	setHint: (text: string?) -> (),
	setCooldown: (remaining: number, total: number) -> (),
	setDim: (dim: boolean) -> (),
	setSelected: (selected: boolean) -> (),
	setGlow: (color: Color3?) -> (),
}

export type ListOptions = {
	direction: ("Vertical" | "Horizontal")?,
	padding: number?,
	hAlign: Enum.HorizontalAlignment?,
	vAlign: Enum.VerticalAlignment?,
}

export type WindowOptions = {
	name: string,
	parent: Instance,
	title: string,
	size: UDim2,
	onClose: (() -> ())?,
}

export type Window = {
	group: CanvasGroup,
	header: Frame,
	body: Frame,
	title: TextLabel,
	close: Button,
	show: (visible: boolean) -> (),
	isShown: () -> boolean,
}

export type SliderOptions = Common & {
	min: number,
	max: number,
	step: number,
	value: number,
	fillColor: Color3?,
	onChange: ((value: number) -> ())?, -- while dragging
	onCommit: ((value: number) -> ())?, -- on release / tap
}

export type Slider = {
	frame: TextButton,
	setValue: (value: number) -> (),
	setEnabled: (enabled: boolean) -> (),
}

export type SegmentOption = { id: string, text: string }

export type Segmented = {
	frame: Frame,
	setSelected: (id: string) -> (),
}

export type Pool<T> = {
	acquire: () -> T,
	release: (item: T) -> (),
	releaseAll: () -> (),
	active: () -> { T },
}

----------------------------------------------------------------------
-- Tweens
----------------------------------------------------------------------

local Kit = {}

Kit.FAST = TweenInfo.new(0.12, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
Kit.MEDIUM = TweenInfo.new(0.22, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
Kit.SLOW = TweenInfo.new(0.35, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
Kit.SPRING = TweenInfo.new(0.28, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
Kit.LINEAR_TICK = TweenInfo.new(0.1, Enum.EasingStyle.Linear)

local activeTweens: { [Instance]: Tween } = setmetatable({}, { __mode = "k" }) :: any

-- Plays a tween and cancels the previous one on the same instance, so rapid
-- state changes never fight each other. Put every property that should move
-- together into one `props` table.
function Kit.tween(instance: Instance, info: TweenInfo, props: { [string]: any }): Tween
	local previous = activeTweens[instance]
	if previous then
		previous:Cancel()
	end
	local tween = TweenService:Create(instance, info, props)
	activeTweens[instance] = tween
	tween.Completed:Once(function()
		if activeTweens[instance] == tween then
			activeTweens[instance] = nil
		end
	end)
	tween:Play()
	return tween
end

----------------------------------------------------------------------
-- Input mode
----------------------------------------------------------------------

-- True when the last thing the player touched was a touch screen (or the
-- device only has one): HUD and menus pick the thumb-friendly layout.
function Kit.isTouchLayout(): boolean
	local last = UserInputService:GetLastInputType()
	if last == Enum.UserInputType.Touch then
		return true
	end
	if
		last == Enum.UserInputType.Keyboard
		or last == Enum.UserInputType.MouseButton1
		or last == Enum.UserInputType.MouseButton2
		or last == Enum.UserInputType.MouseMovement
		or last == Enum.UserInputType.MouseWheel
		or last == Enum.UserInputType.Gamepad1
	then
		return false
	end
	return UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled
end

----------------------------------------------------------------------
-- Pool
----------------------------------------------------------------------

-- Reuses objects instead of creating them per update. `create` runs only
-- when the free list is empty; `reset` runs on release.
function Kit.pool<T>(
	create: () -> T,
	onAcquire: ((item: T) -> ())?,
	onRelease: ((item: T) -> ())?
): Pool<T>
	local free: { T } = {}
	local used: { T } = {}
	local function release(item: T)
		local index = table.find(used, item)
		if index == nil then
			return
		end
		table.remove(used, index)
		if onRelease then
			onRelease(item)
		end
		table.insert(free, item)
	end
	return {
		acquire = function(): T
			local item = table.remove(free) or create()
			table.insert(used, item)
			if onAcquire then
				onAcquire(item)
			end
			return item
		end,
		release = release,
		releaseAll = function()
			while #used > 0 do
				release(used[#used])
			end
		end,
		active = function(): { T }
			return used
		end,
	}
end

----------------------------------------------------------------------
-- Building blocks
----------------------------------------------------------------------

local function applyCommon(instance: GuiObject, opts: Common)
	if opts.name then
		instance.Name = opts.name
	end
	if opts.size then
		instance.Size = opts.size
	end
	if opts.position then
		instance.Position = opts.position
	end
	if opts.anchor then
		instance.AnchorPoint = opts.anchor
	end
	if opts.layoutOrder then
		instance.LayoutOrder = opts.layoutOrder
	end
	if opts.zIndex then
		instance.ZIndex = opts.zIndex
	end
	if opts.visible ~= nil then
		instance.Visible = opts.visible
	end
	if opts.parent then
		instance.Parent = opts.parent
	end
end

function Kit.corner(parent: Instance, radius: number?): UICorner
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, radius or Theme.cornerRadius)
	corner.Parent = parent
	return corner
end

-- Border stroke. ApplyStrokeMode is always Border so text-bearing objects
-- (buttons, labels) do not outline their text instead.
function Kit.stroke(parent: Instance, color: Color3?, thickness: number?): UIStroke
	local stroke = Instance.new("UIStroke")
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.Color = color or colors.stroke
	stroke.Thickness = thickness or Theme.strokeThickness
	stroke.Parent = parent
	return stroke
end

function Kit.padding(parent: Instance, all: number, vertical: number?): UIPadding
	local padding = Instance.new("UIPadding")
	local v = vertical or all
	padding.PaddingLeft = UDim.new(0, all)
	padding.PaddingRight = UDim.new(0, all)
	padding.PaddingTop = UDim.new(0, v)
	padding.PaddingBottom = UDim.new(0, v)
	padding.Parent = parent
	return padding
end

function Kit.list(parent: Instance, opts: ListOptions?): UIListLayout
	local o: ListOptions = opts or {}
	local layout = Instance.new("UIListLayout")
	layout.FillDirection = if o.direction == "Horizontal"
		then Enum.FillDirection.Horizontal
		else Enum.FillDirection.Vertical
	layout.Padding = UDim.new(0, o.padding or Theme.spacing.sm)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.HorizontalAlignment = o.hAlign or Enum.HorizontalAlignment.Left
	layout.VerticalAlignment = o.vAlign or Enum.VerticalAlignment.Top
	layout.Parent = parent
	return layout
end

function Kit.grid(parent: Instance, cell: Vector2, padding: number?): UIGridLayout
	local layout = Instance.new("UIGridLayout")
	layout.CellSize = UDim2.fromOffset(cell.X, cell.Y)
	layout.CellPadding = UDim2.fromOffset(padding or Theme.spacing.xs, padding or Theme.spacing.xs)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = parent
	return layout
end

function Kit.panel(opts: PanelOptions): Frame
	local frame = Instance.new("Frame")
	frame.Name = "Panel"
	frame.BackgroundColor3 = opts.color or colors.panel
	frame.BackgroundTransparency = opts.transparency or 0
	frame.BorderSizePixel = 0
	applyCommon(frame, opts)
	Kit.corner(frame)
	Kit.stroke(frame, opts.strokeColor or colors.stroke)
	if opts.padding then
		Kit.padding(frame, opts.padding)
	end
	return frame
end

-- Plain transparent container (no look of its own).
function Kit.container(opts: Common): Frame
	local frame = Instance.new("Frame")
	frame.Name = "Container"
	frame.BackgroundTransparency = 1
	frame.BorderSizePixel = 0
	applyCommon(frame, opts)
	return frame
end

function Kit.label(opts: LabelOptions): TextLabel
	local label = Instance.new("TextLabel")
	label.Name = "Label"
	label.BackgroundTransparency = 1
	label.BorderSizePixel = 0
	label.Font = if opts.bold then Theme.fontBold else Theme.font
	label.Text = opts.text or ""
	label.TextSize = opts.textSize or Theme.textSize.body
	label.TextColor3 = opts.color or colors.text
	label.TextXAlignment = opts.alignX or Enum.TextXAlignment.Left
	label.TextYAlignment = opts.alignY or Enum.TextYAlignment.Center
	label.TextWrapped = opts.wrap == true
	label.RichText = opts.richText == true
	if opts.truncate then
		label.TextTruncate = Enum.TextTruncate.AtEnd
	end
	if opts.autoHeight then
		label.AutomaticSize = Enum.AutomaticSize.Y
	end
	label.Size = UDim2.fromScale(1, 1)
	applyCommon(label, opts)
	return label
end

-- Pressed feedback shared by buttons and slots: a quick scale pop. Returns
-- the UIScale so callers can read it.
local function attachPress(button: GuiButton, canPress: () -> boolean): UIScale
	local scale = Instance.new("UIScale")
	scale.Name = "PressScale"
	scale.Parent = button
	button.MouseButton1Down:Connect(function()
		if canPress() then
			Kit.tween(scale, Kit.FAST, { Scale = 0.94 })
		end
	end)
	local function release()
		Kit.tween(scale, Kit.FAST, { Scale = 1 })
	end
	button.MouseButton1Up:Connect(release)
	button.MouseLeave:Connect(release)
	button.Activated:Connect(release)
	return scale
end

local function styleColors(style: ButtonStyle, enabled: boolean): (Color3, Color3, Color3)
	-- fill, text, stroke
	if not enabled then
		return colors.panel, colors.textDisabled, colors.strokeSoft
	end
	if style == "primary" then
		return colors.primary, colors.primaryText, colors.primary
	elseif style == "ghost" then
		return colors.panel, colors.text, colors.strokeSoft
	end
	return colors.panelRaised, colors.text, colors.stroke
end

function Kit.button(opts: ButtonOptions): Button
	local button = Instance.new("TextButton")
	button.Name = "Button"
	button.AutoButtonColor = false
	button.BorderSizePixel = 0
	button.Font = Theme.fontBold
	button.Text = opts.text or ""
	button.TextSize = opts.textSize or Theme.textSize.body
	button.TextTruncate = Enum.TextTruncate.AtEnd
	button.Size = UDim2.fromOffset(120, Theme.minTouch)
	applyCommon(button, opts)
	Kit.corner(button)
	local stroke = Kit.stroke(button)

	local style: ButtonStyle = opts.style or "secondary"
	local enabled = true
	local accent: Color3? = nil

	local function refresh()
		local fill, text, line = styleColors(style, enabled)
		if accent and enabled then
			fill = accent
			line = accent
		end
		Kit.tween(button, Kit.FAST, { BackgroundColor3 = fill, TextColor3 = text })
		stroke.Color = line
	end
	do
		local fill, text, line = styleColors(style, true)
		button.BackgroundColor3 = fill
		button.TextColor3 = text
		stroke.Color = line
	end

	attachPress(button, function()
		return enabled
	end)
	local onActivated = opts.onActivated
	if onActivated then
		button.Activated:Connect(function()
			if enabled then
				onActivated()
			end
		end)
	end

	return {
		frame = button,
		setText = function(text: string)
			button.Text = text
		end,
		setEnabled = function(value: boolean)
			if enabled ~= value then
				enabled = value
				button.Active = value
				refresh()
			end
		end,
		setStyle = function(value: ButtonStyle)
			style = value
			refresh()
		end,
		setAccent = function(color: Color3?)
			accent = color
			refresh()
		end,
		isEnabled = function(): boolean
			return enabled
		end,
	}
end

function Kit.bar(opts: BarOptions): Bar
	local frame = Instance.new("Frame")
	frame.Name = "Bar"
	frame.BackgroundColor3 = colors.panelSunken
	frame.BorderSizePixel = 0
	frame.ClipsDescendants = true
	frame.Size = UDim2.fromOffset(200, 16)
	applyCommon(frame, opts)
	Kit.corner(frame, 6)
	Kit.stroke(frame, colors.strokeSoft)

	local fill = Instance.new("Frame")
	fill.Name = "Fill"
	fill.BackgroundColor3 = opts.fillColor
	fill.BorderSizePixel = 0
	fill.Size = UDim2.fromScale(1, 1)
	fill.Parent = frame
	Kit.corner(fill, 6)

	local label = Kit.label({
		name = "Value",
		text = "",
		textSize = opts.textSize or Theme.textSize.small,
		bold = true,
		alignX = Enum.TextXAlignment.Center,
		zIndex = 2,
		visible = opts.text ~= false,
		parent = frame,
	})
	label.TextStrokeTransparency = 0.6

	local last = 1
	return {
		frame = frame,
		fill = fill,
		label = label,
		setValue = function(fraction: number, instant: boolean?)
			local f = math.clamp(fraction, 0, 1)
			-- Ignore tiny changes (10 Hz snapshots) so no tween is created for them.
			if math.abs(f - last) < BAR_EPSILON and not (f == 0 or f == 1) then
				return
			end
			if f == last then
				return
			end
			last = f
			if instant then
				fill.Size = UDim2.fromScale(f, 1)
			else
				Kit.tween(fill, Kit.MEDIUM, { Size = UDim2.fromScale(f, 1) })
			end
		end,
		setText = function(text: string)
			if label.Text ~= text then
				label.Text = text
			end
		end,
		setFillColor = function(color: Color3)
			fill.BackgroundColor3 = color
		end,
	}
end

-- Square slot with a rarity/type border. Art drops into `icon` later; until
-- then `label` shows short placeholder text. Overlays: cooldown sweep (a
-- shrinking shade from the top, plus seconds), dim, count, badge, hint.
function Kit.iconSlot(opts: SlotOptions): IconSlot
	local frame = Instance.new("TextButton")
	frame.Name = "Slot"
	frame.AutoButtonColor = false
	frame.BorderSizePixel = 0
	frame.Text = ""
	frame.BackgroundColor3 = colors.slotEmpty
	frame.Size = UDim2.fromOffset(Theme.minTouch, Theme.minTouch)
	applyCommon(frame, opts)
	Kit.corner(frame)
	local stroke = Kit.stroke(frame, colors.strokeSoft, 1)

	local ratio = Instance.new("UIAspectRatioConstraint")
	ratio.AspectRatio = 1
	ratio.Parent = frame

	local icon = Instance.new("Frame")
	icon.Name = "Icon"
	icon.BackgroundTransparency = 1
	icon.BorderSizePixel = 0
	icon.Size = UDim2.fromScale(1, 1)
	icon.Parent = frame

	local label = Kit.label({
		name = "Placeholder",
		textSize = Theme.textSize.label,
		bold = true,
		alignX = Enum.TextXAlignment.Center,
		parent = icon,
	})

	local function overlayLabel(
		name: string,
		x: Enum.TextXAlignment,
		y: Enum.TextYAlignment
	): TextLabel
		local l = Kit.label({
			name = name,
			textSize = 11,
			bold = true,
			alignX = x,
			alignY = y,
			zIndex = 4,
			visible = false,
			parent = frame,
		})
		l.TextStrokeTransparency = 0.5
		Kit.padding(l, 3)
		return l
	end
	local count = overlayLabel("Count", Enum.TextXAlignment.Right, Enum.TextYAlignment.Bottom)
	local badge = overlayLabel("Badge", Enum.TextXAlignment.Right, Enum.TextYAlignment.Top)
	local hint = overlayLabel("Hint", Enum.TextXAlignment.Left, Enum.TextYAlignment.Top)
	hint.TextColor3 = colors.textDim

	local dimFrame = Instance.new("Frame")
	dimFrame.Name = "Dim"
	dimFrame.BackgroundColor3 = colors.backdrop
	dimFrame.BackgroundTransparency = 0.45
	dimFrame.BorderSizePixel = 0
	dimFrame.Size = UDim2.fromScale(1, 1)
	dimFrame.ZIndex = 3
	dimFrame.Visible = false
	dimFrame.Parent = frame
	Kit.corner(dimFrame)

	local cooldown = Instance.new("Frame")
	cooldown.Name = "Cooldown"
	cooldown.BackgroundColor3 = colors.backdrop
	cooldown.BackgroundTransparency = 0.25
	cooldown.BorderSizePixel = 0
	cooldown.AnchorPoint = Vector2.new(0, 1)
	cooldown.Position = UDim2.fromScale(0, 1)
	cooldown.Size = UDim2.fromScale(1, 0)
	cooldown.ZIndex = 3
	cooldown.Visible = false
	cooldown.Parent = frame
	Kit.corner(cooldown)

	local cooldownText = Kit.label({
		name = "CooldownText",
		textSize = Theme.textSize.label,
		bold = true,
		alignX = Enum.TextXAlignment.Center,
		zIndex = 5,
		visible = false,
		parent = frame,
	})

	attachPress(frame, function()
		return true
	end)
	local onActivated = opts.onActivated
	if onActivated then
		frame.Activated:Connect(onActivated)
	end

	local borderColor: Color3 = colors.strokeSoft
	local selected = false
	local glowColor: Color3? = nil
	local function restyle()
		if selected then
			stroke.Color = colors.selected
			stroke.Thickness = 3
		elseif glowColor then
			stroke.Color = glowColor
			stroke.Thickness = 3
		else
			stroke.Color = borderColor
			stroke.Thickness = if borderColor == colors.strokeSoft then 1 else 2
		end
	end

	local lastCooldownText = ""
	return {
		frame = frame,
		icon = icon,
		label = label,
		setBorder = function(color: Color3?)
			borderColor = color or colors.strokeSoft
			restyle()
		end,
		setLabel = function(text: string, color: Color3?)
			label.Text = text
			label.TextColor3 = color or colors.text
		end,
		setCount = function(text: string?)
			count.Visible = text ~= nil and text ~= ""
			count.Text = text or ""
		end,
		setBadge = function(text: string?, color: Color3?)
			badge.Visible = text ~= nil and text ~= ""
			badge.Text = text or ""
			badge.TextColor3 = color or colors.text
		end,
		setHint = function(text: string?)
			hint.Visible = text ~= nil and text ~= ""
			hint.Text = text or ""
		end,
		setCooldown = function(remaining: number, total: number)
			if remaining <= 0.05 or total <= 0 then
				if cooldown.Visible then
					cooldown.Visible = false
					cooldownText.Visible = false
					lastCooldownText = ""
				end
				return
			end
			cooldown.Visible = true
			cooldownText.Visible = true
			local fraction = math.clamp(remaining / total, 0, 1)
			cooldown.Size = UDim2.fromScale(1, fraction)
			local text = if remaining >= 10
				then string.format("%d", math.ceil(remaining))
				else string.format("%.1f", remaining)
			if text ~= lastCooldownText then
				lastCooldownText = text
				cooldownText.Text = text
			end
		end,
		setDim = function(dim: boolean)
			dimFrame.Visible = dim
		end,
		setSelected = function(value: boolean)
			selected = value
			restyle()
		end,
		setGlow = function(color: Color3?)
			glowColor = color
			restyle()
		end,
	}
end

-- Scroll area with an automatic canvas and a vertical list inside.
function Kit.scroller(opts: Common & { padding: number?, spacing: number? }): ScrollingFrame
	local scroller = Instance.new("ScrollingFrame")
	scroller.Name = "Scroller"
	scroller.BackgroundTransparency = 1
	scroller.BorderSizePixel = 0
	scroller.ScrollBarThickness = 4
	scroller.ScrollBarImageColor3 = colors.stroke
	scroller.ScrollingDirection = Enum.ScrollingDirection.Y
	scroller.AutomaticCanvasSize = Enum.AutomaticSize.Y
	scroller.CanvasSize = UDim2.new()
	scroller.Size = UDim2.fromScale(1, 1)
	applyCommon(scroller, opts)
	Kit.list(scroller, { padding = opts.spacing or Theme.spacing.xs })
	if opts.padding then
		Kit.padding(scroller, opts.padding)
	end
	return scroller
end

-- Full-featured screen: window with header (title + close) and a body.
function Kit.window(opts: WindowOptions): Window
	local group = Instance.new("CanvasGroup")
	group.Name = opts.name
	group.BackgroundColor3 = colors.panel
	group.BorderSizePixel = 0
	group.AnchorPoint = Vector2.new(0.5, 0.5)
	group.Position = UDim2.fromScale(0.5, 0.5)
	group.Size = opts.size
	group.GroupTransparency = 1
	group.Visible = false
	group.Active = true -- sinks input so nothing underneath is clicked
	group.Parent = opts.parent
	Kit.corner(group)
	Kit.stroke(group, colors.stroke)

	local popScale = Instance.new("UIScale")
	popScale.Scale = 0.96
	popScale.Parent = group

	local headerHeight = Theme.minTouch - 4
	local header = Kit.container({
		name = "Header",
		size = UDim2.new(1, 0, 0, headerHeight),
		parent = group,
	})
	Kit.padding(header, Theme.spacing.md, 0)
	local title = Kit.label({
		name = "Title",
		text = opts.title,
		textSize = Theme.textSize.title,
		bold = true,
		size = UDim2.new(0, 200, 1, 0),
		parent = header,
	})

	local rule = Instance.new("Frame")
	rule.Name = "Rule"
	rule.BackgroundColor3 = colors.strokeSoft
	rule.BorderSizePixel = 0
	rule.Position = UDim2.fromOffset(0, headerHeight)
	rule.Size = UDim2.new(1, 0, 0, 1)
	rule.Parent = group

	local close = Kit.button({
		name = "Close",
		text = "X",
		style = "ghost",
		size = UDim2.fromOffset(headerHeight - 6, headerHeight - 6),
		position = UDim2.fromScale(1, 0.5),
		anchor = Vector2.new(1, 0.5),
		onActivated = opts.onClose,
		parent = header,
	})

	local body = Kit.container({
		name = "Body",
		position = UDim2.fromOffset(0, headerHeight + 1),
		size = UDim2.new(1, 0, 1, -(headerHeight + 1)),
		parent = group,
	})
	Kit.padding(body, Theme.spacing.sm)

	local shown = false
	return {
		group = group,
		header = header,
		body = body,
		title = title,
		close = close,
		show = function(visible: boolean)
			if visible == shown then
				return
			end
			shown = visible
			if visible then
				group.Visible = true
				Kit.tween(group, Kit.MEDIUM, { GroupTransparency = 0 })
				Kit.tween(popScale, Kit.SPRING, { Scale = 1 })
			else
				Kit.tween(popScale, Kit.FAST, { Scale = 0.96 })
				Kit.tween(group, Kit.FAST, { GroupTransparency = 1 }).Completed:Once(function()
					if not shown then
						group.Visible = false
					end
				end)
			end
		end,
		isShown = function(): boolean
			return shown
		end,
	}
end

-- Horizontal slider that works with mouse and touch. onChange fires while
-- dragging (cheap local feedback), onCommit once on release (send remotes
-- from here, not from onChange).
function Kit.slider(opts: SliderOptions): Slider
	local track = Instance.new("TextButton")
	track.Name = "Slider"
	track.AutoButtonColor = false
	track.Text = ""
	track.BackgroundColor3 = colors.panelSunken
	track.BorderSizePixel = 0
	track.Size = UDim2.fromOffset(160, 24)
	applyCommon(track, opts)
	Kit.corner(track, 6)
	Kit.stroke(track, colors.strokeSoft)

	local fill = Instance.new("Frame")
	fill.Name = "Fill"
	fill.BackgroundColor3 = opts.fillColor or colors.primary
	fill.BorderSizePixel = 0
	fill.Parent = track
	Kit.corner(fill, 6)

	local range = math.max(opts.max - opts.min, 1e-6)
	local value = opts.value
	local enabled = true

	local function show(v: number)
		fill.Size = UDim2.fromScale(math.clamp((v - opts.min) / range, 0, 1), 1)
	end
	show(value)

	local function valueAt(input: InputObject): number
		local width = math.max(track.AbsoluteSize.X, 1)
		local fraction = math.clamp((input.Position.X - track.AbsolutePosition.X) / width, 0, 1)
		local raw = opts.min + fraction * range
		local snapped = math.floor(raw / opts.step + 0.5) * opts.step
		return math.clamp(snapped, opts.min, opts.max)
	end

	local moveConnection: RBXScriptConnection? = nil
	local endConnection: RBXScriptConnection? = nil
	local function stopDrag()
		if moveConnection then
			moveConnection:Disconnect()
			moveConnection = nil
		end
		if endConnection then
			endConnection:Disconnect()
			endConnection = nil
		end
	end

	local function isPointer(input: InputObject): boolean
		return input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch
	end

	track.InputBegan:Connect(function(input: InputObject)
		if not enabled or not isPointer(input) then
			return
		end
		stopDrag()
		value = valueAt(input)
		show(value)
		if opts.onChange then
			opts.onChange(value)
		end
		moveConnection = UserInputService.InputChanged:Connect(function(changed: InputObject)
			if
				changed.UserInputType == Enum.UserInputType.MouseMovement
				or changed.UserInputType == Enum.UserInputType.Touch
			then
				local v = valueAt(changed)
				if v ~= value then
					value = v
					show(v)
					if opts.onChange then
						opts.onChange(v)
					end
				end
			end
		end)
		endConnection = UserInputService.InputEnded:Connect(function(ended: InputObject)
			if isPointer(ended) then
				stopDrag()
				if opts.onCommit then
					opts.onCommit(value)
				end
			end
		end)
	end)
	track.Destroying:Connect(stopDrag)

	return {
		frame = track,
		setValue = function(v: number)
			value = v
			show(v)
		end,
		setEnabled = function(value2: boolean)
			enabled = value2
			track.BackgroundTransparency = if value2 then 0 else 0.5
			fill.BackgroundTransparency = if value2 then 0 else 0.6
		end,
	}
end

-- Row of equal buttons where exactly one is selected (e.g. loot filter).
function Kit.segmented(
	opts: Common & { options: { SegmentOption }, onSelected: (id: string) -> () }
): Segmented
	local frame = Kit.container(opts)
	Kit.list(frame, { direction = "Horizontal", padding = Theme.spacing.xs })
	local buttons: { [string]: Button } = {}
	local count = #opts.options
	for index, option in opts.options do
		local id = option.id
		buttons[id] = Kit.button({
			name = id,
			text = option.text,
			style = "ghost",
			textSize = Theme.textSize.small,
			size = UDim2.new(1 / count, -Theme.spacing.xs * (count - 1) / count, 1, 0),
			layoutOrder = index,
			onActivated = function()
				opts.onSelected(id)
			end,
			parent = frame,
		})
	end
	return {
		frame = frame,
		setSelected = function(id: string)
			for buttonId, button in buttons do
				button.setStyle(if buttonId == id then "primary" else "ghost")
			end
		end,
	}
end

----------------------------------------------------------------------
-- ScreenGui with scaling and safe areas
----------------------------------------------------------------------

local function computeScale(size: Vector2): number
	local ref = Theme.scale.reference
	local s = math.min(size.X / ref.X, size.Y / ref.Y)
	return math.clamp(s, Theme.scale.min, Theme.scale.max)
end

-- Size of the layout area in design pixels (what children of `root` see).
-- Listen with root:GetAttributeChangedSignal("DesignWidth").
function Kit.designSize(root: Frame): Vector2
	local w = root:GetAttribute("DesignWidth") :: any
	local h = root:GetAttribute("DesignHeight") :: any
	local ref = Theme.scale.reference
	return Vector2.new(
		if type(w) == "number" and w > 0 then w else ref.X,
		if type(h) == "number" and h > 0 then h else ref.Y
	)
end

-- Creates a ScreenGui in PlayerGui and a scaled `root` Frame filling it.
-- `insets`: "Core" (default) keeps content out of the Roblox top bar and
-- device notches / home bar; "None" is full screen (backdrops only).
function Kit.screenGui(
	name: string,
	displayOrder: number,
	insets: ("Core" | "None")?
): (ScreenGui, Frame)
	local player = Players.LocalPlayer
	local playerGui = player:WaitForChild("PlayerGui") :: PlayerGui

	local gui = Instance.new("ScreenGui")
	gui.Name = name
	gui.ResetOnSpawn = false
	gui.DisplayOrder = displayOrder
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	-- Deliberate inset handling: ScreenInsets is the modern property; the
	-- legacy IgnoreGuiInset flag is kept consistent with it.
	if insets == "None" then
		gui.IgnoreGuiInset = true
		gui.ScreenInsets = Enum.ScreenInsets.None
	else
		gui.IgnoreGuiInset = false
		gui.ScreenInsets = Enum.ScreenInsets.CoreUISafeInsets
	end

	local root = Instance.new("Frame")
	root.Name = "Root"
	root.BackgroundTransparency = 1
	root.BorderSizePixel = 0
	root.Parent = gui

	local uiScale = Instance.new("UIScale")
	uiScale.Parent = root

	local function update()
		local s = computeScale(gui.AbsoluteSize)
		uiScale.Scale = s
		root.Size = UDim2.fromScale(1 / s, 1 / s)
		root:SetAttribute("DesignWidth", gui.AbsoluteSize.X / s)
		root:SetAttribute("DesignHeight", gui.AbsoluteSize.Y / s)
	end
	update()
	gui:GetPropertyChangedSignal("AbsoluteSize"):Connect(update)

	gui.Parent = playerGui
	return gui, root
end

return Kit
