--!strict
-- Object pools for the renderer: anchored, non-colliding, non-queryable
-- flat Parts (blocks and ellipses) and BillboardGui labels. Everything is
-- created up front (warm-up) under one Folder; acquire/release only toggle
-- visibility. A pool that runs dry grows (logged once) instead of failing.

local Pool = {}

-- Parked parts sit far behind the camera (the camera is on +Z).
local PARK = CFrame.new(0, 0, 5000)

export type PartPool = {
	name: string,
	template: BasePart,
	parent: Instance,
	free: { BasePart },
	live: number,
	created: number,
	warned: boolean,
}

export type Label = {
	gui: BillboardGui,
	label: TextLabel,
}

export type LabelPool = {
	template: BillboardGui,
	parent: Instance,
	free: { Label },
	live: number,
	created: number,
	warned: boolean,
}

local function basePart(name: string): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	part.Locked = true
	part.Material = Enum.Material.SmoothPlastic
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	part.Size = Vector3.new(1, 1, 0.1)
	part.Transparency = 1
	part.CFrame = PARK
	return part
end

-- Flat rectangle facing the camera.
function Pool.blockTemplate(): BasePart
	return basePart("Block")
end

-- Flat ellipse facing the camera: a SpecialMesh sphere stretched to the
-- part's size (primitive mesh types scale with Part.Size).
function Pool.ellipseTemplate(): BasePart
	local part = basePart("Ellipse")
	local mesh = Instance.new("SpecialMesh")
	mesh.MeshType = Enum.MeshType.Sphere
	mesh.Parent = part
	return part
end

function Pool.newParts(name: string, template: BasePart, parent: Instance, warm: number): PartPool
	local pool: PartPool = {
		name = name,
		template = template,
		parent = parent,
		free = table.create(warm),
		live = 0,
		created = 0,
		warned = false,
	}
	for i = 1, warm do
		local part = template:Clone()
		part.Parent = parent
		pool.free[i] = part
	end
	pool.created = warm
	return pool
end

-- A visible part with the given look. Caller positions it.
function Pool.acquire(
	pool: PartPool,
	color: Color3,
	size: Vector3,
	transparency: number,
	material: Enum.Material?
): BasePart
	local part = table.remove(pool.free)
	if part == nil then
		if not pool.warned then
			pool.warned = true
			warn(`[Shardfall] part pool "{pool.name}" grew past {pool.created} parts`)
		end
		local created = pool.template:Clone()
		created.Parent = pool.parent
		pool.created += 1
		part = created
	end
	assert(part, "unreachable")
	part.Color = color
	part.Size = size
	part.Transparency = transparency
	part.Material = material or Enum.Material.SmoothPlastic
	pool.live += 1
	return part
end

function Pool.release(pool: PartPool, part: BasePart)
	part.Transparency = 1
	part.CFrame = PARK
	pool.live -= 1
	table.insert(pool.free, part)
end

----------------------------------------------------------------------
-- Labels (floating damage numbers, short texts)
----------------------------------------------------------------------

-- Labels are BillboardGuis parented to `anchor`, an invisible part at the
-- world origin; their world position is StudsOffsetWorldSpace.
function Pool.newLabels(anchor: BasePart, warm: number): LabelPool
	local gui = Instance.new("BillboardGui")
	gui.Name = "Label"
	gui.AlwaysOnTop = true
	gui.LightInfluence = 0
	gui.Size = UDim2.fromScale(6, 2.2) -- studs
	gui.Enabled = false
	gui.MaxDistance = 1000
	local label = Instance.new("TextLabel")
	label.Name = "Text"
	label.BackgroundTransparency = 1
	label.Size = UDim2.fromScale(1, 1)
	label.Font = Enum.Font.GothamBlack
	label.TextScaled = true
	label.TextStrokeTransparency = 0.2
	label.TextStrokeColor3 = Color3.new(0, 0, 0)
	label.TextColor3 = Color3.new(1, 1, 1)
	label.Text = ""
	label.Parent = gui

	local pool: LabelPool = {
		template = gui,
		parent = anchor,
		free = table.create(warm),
		live = 0,
		created = 0,
		warned = false,
	}
	for i = 1, warm do
		local copy = gui:Clone()
		copy.Parent = anchor
		pool.free[i] = { gui = copy, label = (copy:FindFirstChild("Text") :: any) :: TextLabel }
	end
	pool.created = warm
	return pool
end

function Pool.acquireLabel(pool: LabelPool): Label
	local item = table.remove(pool.free)
	if item == nil then
		if not pool.warned then
			pool.warned = true
			warn(`[Shardfall] label pool grew past {pool.created} labels`)
		end
		local copy = pool.template:Clone()
		copy.Parent = pool.parent
		pool.created += 1
		item = { gui = copy, label = (copy:FindFirstChild("Text") :: any) :: TextLabel }
	end
	assert(item, "unreachable")
	item.gui.Enabled = true
	pool.live += 1
	return item
end

function Pool.releaseLabel(pool: LabelPool, item: Label)
	item.gui.Enabled = false
	pool.live -= 1
	table.insert(pool.free, item)
end

----------------------------------------------------------------------
-- Bulk CFrame updates (one workspace:BulkMoveTo per frame)
----------------------------------------------------------------------

local bulkParts: { BasePart } = {}
local bulkCFrames: { CFrame } = {}
local bulkCount = 0

function Pool.move(part: BasePart, cframe: CFrame)
	bulkCount += 1
	bulkParts[bulkCount] = part
	bulkCFrames[bulkCount] = cframe
end

function Pool.flush()
	if bulkCount == 0 then
		return
	end
	workspace:BulkMoveTo(bulkParts, bulkCFrames, Enum.BulkMoveMode.FireCFrameChanged)
	table.clear(bulkParts)
	table.clear(bulkCFrames)
	bulkCount = 0
end

return Pool
