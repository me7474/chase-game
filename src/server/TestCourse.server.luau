--!strict
--[[
	Builds a small obstacle course for trying out the movement prototype.
	Delete this script (or the "MovementTestCourse" model) once you have a real map.
]]

if workspace:FindFirstChild("MovementTestCourse") then
	return
end

local course = Instance.new("Model")
course.Name = "MovementTestCourse"

local function part(name: string, size: Vector3, cframe: CFrame, color: Color3)
	local p = Instance.new("Part")
	p.Name = name
	p.Anchored = true
	p.Size = size
	p.CFrame = cframe
	p.Color = color
	p.Material = Enum.Material.SmoothPlastic
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Parent = course
	return p
end

local WALL = Color3.fromRGB(120, 130, 150)
local PLATFORM = Color3.fromRGB(230, 170, 70)
local ORIGIN = Vector3.new(0, 0, -40)

-- Floor, in case the place has no baseplate.
part("Floor", Vector3.new(200, 2, 200), CFrame.new(ORIGIN + Vector3.new(0, -1, 0)), Color3.fromRGB(90, 160, 90))

-- 1) Long wall: sprint alongside it, jump, and you'll run along it briefly.
part("LongWall", Vector3.new(2, 18, 70), CFrame.new(ORIGIN + Vector3.new(-30, 9, 10)), WALL)

-- 2) Ledge too high for a normal jump (top at 9 studs, normal jump ~7.2):
--    run along the wall toward the platform, jump, wall run, then wall jump
--    off it onto the platform.
part("ClimbWall", Vector3.new(2, 20, 44), CFrame.new(ORIGIN + Vector3.new(-1, 10, -28)), WALL)
part("HighPlatform", Vector3.new(12, 9, 12), CFrame.new(ORIGIN + Vector3.new(8, 4.5, -44)), PLATFORM)

-- 3) Gap: too wide to jump, but jump + dive (E in the air) clears it.
part("GapStart", Vector3.new(14, 6, 14), CFrame.new(ORIGIN + Vector3.new(30, 3, 10)), PLATFORM)
part("GapEnd", Vector3.new(14, 6, 14), CFrame.new(ORIGIN + Vector3.new(30, 3, -18)), PLATFORM)

-- 4) Open runway for slides.
part("SlideLane", Vector3.new(10, 0.2, 60), CFrame.new(ORIGIN + Vector3.new(55, 0.1, 0)), Color3.fromRGB(200, 200, 210))

-- 5) Ramp: slide down it to build speed (slides speed up downhill), then
--    carry that momentum with a jump or dive.
local ramp = Instance.new("WedgePart")
ramp.Name = "SlideRamp"
ramp.Anchored = true
ramp.Size = Vector3.new(12, 12, 40)
-- A wedge's tall side is its back (+Z), against RampTop; the low end
-- (-Z) meets the slide lane.
ramp.CFrame = CFrame.new(ORIGIN + Vector3.new(55, 6, 50))
ramp.Color = PLATFORM
ramp.Material = Enum.Material.SmoothPlastic
ramp.Parent = course
part("RampTop", Vector3.new(12, 12, 10), CFrame.new(ORIGIN + Vector3.new(55, 6, 75)), WALL)

-- 6) Chimney: two facing walls. Jump in, wall jump off one, then the other.
--    Each wall works once per airtime.
part("ChimneyLeft", Vector3.new(2, 30, 16), CFrame.new(ORIGIN + Vector3.new(-60, 15, -20)), WALL)
part("ChimneyRight", Vector3.new(2, 30, 16), CFrame.new(ORIGIN + Vector3.new(-50, 15, -20)), WALL)

course.Parent = workspace
