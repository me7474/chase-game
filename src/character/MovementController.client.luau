--!strict
--[[
	MovementController (LocalScript in StarterCharacterScripts)

	Prototype movement for the tag game:
	  * Run at Config.WalkSpeed (20).
	  * Jump next to a wall -> short wall run along it.
	  * Press jump during the wall run -> one wall jump (2/3 the height of a
	    normal jump) that kicks you away from the wall.
	  * E on the ground -> slide. E in the air -> dive (lands into a slide).

	The character is client-owned, so driving it locally replicates to the
	server automatically. All forced movement goes through a single
	LinearVelocity constraint on the HumanoidRootPart so the Humanoid's own
	controller can't fight it.

	The current state is mirrored to the character attribute "MoveState"
	("Default" | "WallRun" | "WallJump" | "Slide" | "Dive") so animation,
	sound or tag-hitbox scripts can react to it later.
]]

local ContextActionService = game:GetService("ContextActionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local Config = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("MovementConfig"))

local character = (script.Parent :: any) :: Model
local humanoid = character:WaitForChild("Humanoid") :: Humanoid
local root = character:WaitForChild("HumanoidRootPart") :: BasePart

humanoid.WalkSpeed = Config.WalkSpeed

--------------------------------------------------------------------------------
-- Velocity mover
--------------------------------------------------------------------------------

local attachment = Instance.new("Attachment")
attachment.Name = "MovementAttachment"
attachment.Parent = root

local mover = Instance.new("LinearVelocity")
mover.Name = "MovementMover"
mover.Attachment0 = attachment
mover.RelativeTo = Enum.ActuatorRelativeTo.World
mover.VelocityConstraintMode = Enum.VelocityConstraintMode.Vector
mover.ForceLimitMode = Enum.ForceLimitMode.PerAxis
mover.MaxAxesForce = Vector3.zero
mover.Enabled = false
mover.Parent = root

-- Drive the root toward `velocity`. If `controlVertical` is false, gravity and
-- jumps keep full control of the Y axis.
local function drive(velocity: Vector3, controlVertical: boolean)
	local force = root.AssemblyMass * Config.MoverAcceleration
	mover.MaxAxesForce = Vector3.new(force, if controlVertical then force else 0, force)
	mover.VectorVelocity = velocity
	mover.Enabled = true
end

local function release()
	mover.Enabled = false
end

--------------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------------

local function flat(v: Vector3): Vector3
	return Vector3.new(v.X, 0, v.Z)
end

local function safeUnit(v: Vector3, fallback: Vector3): Vector3
	if v.Magnitude > 1e-3 then
		return v.Unit
	end
	return fallback
end

local function lerp(a: number, b: number, t: number): number
	return a + (b - a) * t
end

local function isGrounded(): boolean
	return humanoid.FloorMaterial ~= Enum.Material.Air
end

local function facingDirection(): Vector3
	return safeUnit(flat(root.CFrame.LookVector), Vector3.new(0, 0, -1))
end

-- Direction the player wants to go: stick/WASD if held, otherwise facing.
local function inputDirection(): Vector3
	local move = flat(humanoid.MoveDirection)
	if move.Magnitude > 0.1 then
		return move.Unit
	end
	return facingDirection()
end

local function faceDirection(dir: Vector3)
	if dir.Magnitude < 1e-3 then
		return
	end
	local pos = root.Position
	root.CFrame = CFrame.lookAt(pos, pos + dir)
end

-- Initial upward velocity of a normal jump for this humanoid.
local function baseJumpVelocity(): number
	if humanoid.UseJumpPower then
		return humanoid.JumpPower
	end
	return math.sqrt(2 * workspace.Gravity * humanoid.JumpHeight)
end

--------------------------------------------------------------------------------
-- Wall detection
--------------------------------------------------------------------------------

local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude
rayParams.FilterDescendantsInstances = { character }
rayParams.IgnoreWater = true
rayParams.RespectCanCollide = true

local function isCharacterPart(inst: Instance): boolean
	local model = inst:FindFirstAncestorOfClass("Model")
	return model ~= nil and model:FindFirstChildOfClass("Humanoid") ~= nil
end

local function isWallHit(result: RaycastResult?): boolean
	return result ~= nil
		and math.abs(result.Normal.Y) <= Config.WallMaxNormalY
		and not isCharacterPart(result.Instance)
end

-- Look to the sides and front (relative to travel direction) for a wall.
local function findWall(): RaycastResult?
	local forward = safeUnit(flat(root.AssemblyLinearVelocity), facingDirection())
	local right = forward:Cross(Vector3.yAxis)
	local directions = {
		right,
		-right,
		forward,
		(forward + right).Unit,
		(forward - right).Unit,
	}

	local best: RaycastResult? = nil
	for _, dir in directions do
		local result = workspace:Raycast(root.Position, dir * Config.WallDetectDistance, rayParams)
		if result and isWallHit(result) and (best == nil or result.Distance < best.Distance) then
			best = result
		end
	end
	return best
end

--------------------------------------------------------------------------------
-- State
--------------------------------------------------------------------------------

type MoveState = "Default" | "WallRun" | "WallJump" | "Slide" | "Dive"

local state: MoveState = "Default"
local stateStart = os.clock()

-- Per-airtime flags, reset on landing.
local jumpedThisAir = false
local wallRunUsed = false
local wallJumpUsed = false
local diveUsed = false

-- Wall run data.
local wallNormal = Vector3.zero
local wallAlongDir = Vector3.zero
local wallAlongSpeed = 0
local lastWallRunEnd = -math.huge

-- Slide / dive data.
local slideDir = Vector3.zero
local slideStartSpeed = 0
local slideDuration = Config.SlideDuration
local lastSlideEnd = -math.huge
local diveDir = Vector3.zero
local diveSpeed = 0

local cameraOffsetY = 0

local function setState(newState: MoveState)
	state = newState
	stateStart = os.clock()
	character:SetAttribute("MoveState", newState)

	-- Slides and dives lock facing to their travel direction.
	humanoid.AutoRotate = not (newState == "Slide" or newState == "Dive")

	if newState == "Default" then
		release()
	end
end

local function resetAirFlags()
	jumpedThisAir = false
	wallRunUsed = false
	wallJumpUsed = false
	diveUsed = false
end

--------------------------------------------------------------------------------
-- Wall run / wall jump
--------------------------------------------------------------------------------

local function canStartWallRun(): boolean
	if wallRunUsed then
		return false
	end
	if Config.WallRunRequiresJump and not jumpedThisAir then
		return false
	end
	-- Must be actively steering, so just brushing a wall doesn't trigger it.
	return flat(humanoid.MoveDirection).Magnitude > 0.1
end

local function startWallRun(wall: RaycastResult)
	local normal = safeUnit(flat(wall.Normal), -facingDirection())
	local velocity = flat(root.AssemblyLinearVelocity)

	-- Moving away from the wall? Don't grab it.
	if velocity:Dot(normal) > 2 then
		return
	end

	-- Run along the wall in whatever direction we were already going. If we
	-- hit it head-on, fall back to where the player is facing / steering.
	local along = velocity - normal * velocity:Dot(normal)
	local fallback = inputDirection()
	fallback -= normal * fallback:Dot(normal)

	wallNormal = normal
	wallAlongDir = if along.Magnitude > 1 then along.Unit else safeUnit(fallback, Vector3.zero)
	wallAlongSpeed = math.clamp(along.Magnitude, Config.WallRunMinSpeed, Config.WallRunMaxSpeed)
	wallRunUsed = true
	setState("WallRun")
end

local function endWallRun()
	lastWallRunEnd = os.clock()
	setState("Default")
end

local function updateWallRun(elapsed: number, grounded: boolean)
	if grounded or elapsed >= Config.WallRunDuration then
		endWallRun()
		return
	end

	-- Make sure the wall is still there (ran off the end / around a corner).
	local result = workspace:Raycast(root.Position, -wallNormal * (Config.WallDetectDistance + 0.5), rayParams)
	if not isWallHit(result) then
		endWallRun()
		return
	end
	assert(result, "checked by isWallHit")

	-- Follow gently curved walls.
	wallNormal = safeUnit(flat(result.Normal), wallNormal)
	local along = wallAlongDir - wallNormal * wallAlongDir:Dot(wallNormal)
	wallAlongDir = safeUnit(along, Vector3.zero)

	local alpha = elapsed / Config.WallRunDuration
	local vertical = lerp(Config.WallRunStartUpVelocity, Config.WallRunEndUpVelocity, alpha)
	drive(
		wallAlongDir * wallAlongSpeed - wallNormal * Config.WallRunStickVelocity + Vector3.new(0, vertical, 0),
		true
	)
end

local function canWallJump(): boolean
	if wallJumpUsed then
		return false
	end
	if state == "WallRun" then
		return true
	end
	-- Coyote-time: just slid off the end of the wall.
	return state == "Default"
		and not isGrounded()
		and os.clock() - lastWallRunEnd <= Config.WallJumpGraceTime
end

local function wallJump()
	wallJumpUsed = true

	local upVelocity = baseJumpVelocity() * math.sqrt(Config.WallJumpHeightRatio)
	local horizontal = wallNormal * Config.WallJumpPushOff
		+ wallAlongDir * wallAlongSpeed * Config.WallJumpAlongCarry

	setState("WallJump")
	-- Lock horizontal velocity for a moment; Y is left to gravity.
	drive(horizontal, false)
	root.AssemblyLinearVelocity = horizontal + Vector3.new(0, upVelocity, 0)
end

local function updateWallJump(elapsed: number, grounded: boolean)
	if grounded or elapsed >= Config.WallJumpControlLockTime then
		setState("Default")
	end
end

--------------------------------------------------------------------------------
-- Slide
--------------------------------------------------------------------------------

local function startSlide(direction: Vector3, startSpeed: number, duration: number)
	slideDir = direction
	slideStartSpeed = startSpeed
	slideDuration = duration
	setState("Slide")
	faceDirection(slideDir)
	drive(slideDir * slideStartSpeed, false)
end

local function endSlide()
	lastSlideEnd = os.clock()
	setState("Default")
end

local function updateSlide(dt: number, elapsed: number, grounded: boolean)
	-- Slid off a ledge, or slide finished.
	if not grounded or elapsed >= slideDuration then
		endSlide()
		return
	end

	-- Light steering toward movement input.
	local move = flat(humanoid.MoveDirection)
	if Config.SlideSteerRate > 0 and move.Magnitude > 0.1 then
		local bent = slideDir:Lerp(move.Unit, math.min(1, Config.SlideSteerRate * dt))
		slideDir = safeUnit(bent, slideDir)
	end

	-- Ease out from the burst speed down to run speed.
	local alpha = elapsed / slideDuration
	local eased = 1 - (1 - alpha) * (1 - alpha)
	local speed = lerp(slideStartSpeed, Config.SlideEndSpeed, eased)

	faceDirection(slideDir)
	drive(slideDir * speed, false)
end

--------------------------------------------------------------------------------
-- Dive
--------------------------------------------------------------------------------

local function startDive()
	diveUsed = true
	diveDir = inputDirection()
	diveSpeed = math.max(Config.DiveSpeed, flat(root.AssemblyLinearVelocity).Magnitude)

	setState("Dive")
	faceDirection(diveDir)
	drive(diveDir * diveSpeed, false)

	local v = root.AssemblyLinearVelocity
	root.AssemblyLinearVelocity = Vector3.new(v.X, Config.DiveUpVelocity, v.Z)
end

local function updateDive(grounded: boolean)
	if grounded then
		if Config.DiveLandIntoSlide then
			startSlide(diveDir, diveSpeed, Config.DiveLandSlideDuration)
		else
			setState("Default")
		end
		return
	end
	drive(diveDir * diveSpeed, false)
end

--------------------------------------------------------------------------------
-- Input
--------------------------------------------------------------------------------

local function onJumpPressed()
	if humanoid.Health <= 0 then
		return
	end
	if canWallJump() then
		wallJump()
	end
	-- Ground jumps are handled by the Humanoid as usual.
end

local function onSlideDivePressed()
	if humanoid.Health <= 0 then
		return
	end

	if isGrounded() then
		if state == "Default" and os.clock() - lastSlideEnd >= Config.SlideCooldown then
			startSlide(inputDirection(), math.max(Config.SlideSpeed, flat(root.AssemblyLinearVelocity).Magnitude), Config.SlideDuration)
		end
	elseif not diveUsed and (state == "Default" or state == "WallRun" or state == "WallJump") then
		startDive()
	end
end

local connections: { RBXScriptConnection } = {}

-- Keyboard / gamepad: real key-down edges, so holding jump from the ground
-- jump doesn't instantly spend the wall jump.
table.insert(
	connections,
	UserInputService.InputBegan:Connect(function(input: InputObject)
		if UserInputService:GetFocusedTextBox() then
			return
		end
		if input.KeyCode == Enum.KeyCode.Space or input.KeyCode == Enum.KeyCode.ButtonA then
			onJumpPressed()
		end
	end)
)

-- Touch: the on-screen jump button only exposes JumpRequest, which repeats
-- while held, so treat it as a fresh press only after a short gap.
local lastTouchJumpRequest = -math.huge
table.insert(
	connections,
	UserInputService.JumpRequest:Connect(function()
		local now = os.clock()
		local isFreshPress = now - lastTouchJumpRequest > 0.2
		lastTouchJumpRequest = now
		if isFreshPress and UserInputService:GetLastInputType() == Enum.UserInputType.Touch then
			onJumpPressed()
		end
	end)
)

local SLIDE_DIVE_ACTION = "SlideDive"
ContextActionService:BindAction(SLIDE_DIVE_ACTION, function(_, inputState: Enum.UserInputState)
	if inputState == Enum.UserInputState.Begin then
		onSlideDivePressed()
	end
	return Enum.ContextActionResult.Sink
end, true, Enum.KeyCode.E, Enum.KeyCode.ButtonX)
ContextActionService:SetTitle(SLIDE_DIVE_ACTION, "Slide")

--------------------------------------------------------------------------------
-- Humanoid state tracking
--------------------------------------------------------------------------------

table.insert(
	connections,
	humanoid.StateChanged:Connect(function(_, newState: Enum.HumanoidStateType)
		if newState == Enum.HumanoidStateType.Jumping then
			jumpedThisAir = true
			-- Jumping out of a slide cancels it.
			if state == "Slide" then
				endSlide()
			end
		elseif
			newState == Enum.HumanoidStateType.Landed
			or newState == Enum.HumanoidStateType.Running
			or newState == Enum.HumanoidStateType.Climbing
			or newState == Enum.HumanoidStateType.Swimming
		then
			resetAirFlags()
		end
	end)
)

--------------------------------------------------------------------------------
-- Main loop
--------------------------------------------------------------------------------

table.insert(
	connections,
	RunService.PreSimulation:Connect(function(dt: number)
		if humanoid.Health <= 0 then
			return
		end

		local grounded = isGrounded()
		local elapsed = os.clock() - stateStart

		if state == "Default" then
			if not grounded and canStartWallRun() then
				local wall = findWall()
				if wall then
					startWallRun(wall)
				end
			end
		elseif state == "WallRun" then
			updateWallRun(elapsed, grounded)
		elseif state == "WallJump" then
			updateWallJump(elapsed, grounded)
		elseif state == "Slide" then
			updateSlide(dt, elapsed, grounded)
		elseif state == "Dive" then
			updateDive(grounded)
		end

		-- Lower the camera while sliding.
		local targetOffset = if state == "Slide" then -Config.SlideCameraDrop else 0
		cameraOffsetY = lerp(cameraOffsetY, targetOffset, math.min(1, dt * 12))
		humanoid.CameraOffset = Vector3.new(0, cameraOffsetY, 0)
	end)
)

--------------------------------------------------------------------------------
-- Cleanup
--------------------------------------------------------------------------------

local function cleanup()
	for _, connection in connections do
		connection:Disconnect()
	end
	table.clear(connections)
	ContextActionService:UnbindAction(SLIDE_DIVE_ACTION)
	release()
end

humanoid.Died:Connect(cleanup)
script.Destroying:Connect(cleanup)

setState("Default")
