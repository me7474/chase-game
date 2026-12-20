--!strict
--[[
	MovementController (LocalScript in StarterCharacterScripts)

	Prototype movement for the tag game:
	  * Run at Config.WalkSpeed (20).
	  * Jump next to a wall -> short wall run along it.
	  * Press jump during the wall run -> one wall jump (2/3 the height of a
	    normal jump) that kicks you away from the wall.
	  * E on the ground -> slide. E in the air -> dive (lands into a slide).
	    Both start fast and bleed speed; once slow enough you get back up and
	    walk speed ramps back to full.

	The character is client-owned, so driving it locally replicates to the
	server automatically. All forced movement goes through a single
	LinearVelocity constraint on the HumanoidRootPart so the Humanoid's own
	controller can't fight it.

	The current state is mirrored to the character attributes "MoveState"
	("Default" | "WallRun" | "WallJump" | "Slide" | "Dive") and "MoveVariant"
	("" | "Left" | "Right" | "Cling" for wall moves, "Feet" | "Belly" for
	slides), and sent to the server (ReplicatedStorage.MovementState) so other
	players' clients can animate this character too.
]]

local ContextActionService = game:GetService("ContextActionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local Config = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("MovementConfig"))
local stateRemote = ReplicatedStorage:WaitForChild("MovementState") :: RemoteEvent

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

-- Turn smoothly toward `dir` instead of snapping.
local function faceDirection(dir: Vector3, dt: number)
	local target = flat(dir)
	if target.Magnitude < 1e-3 then
		return
	end
	target = target.Unit
	local alpha = 1 - math.exp(-Config.FacingTurnRate * dt)
	local facing = safeUnit(facingDirection():Lerp(target, alpha), target)
	local pos = root.Position
	root.CFrame = CFrame.lookAt(pos, pos + facing)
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
local wallVariant = "Cling"

-- Slide / dive data.
local slideDir = Vector3.zero
local slideSpeed = 0
local lastSlideEnd = -math.huge
local diveDir = Vector3.zero
local diveSpeed = 0

-- Get-up walk speed ramp after a slide.
local getUpFromSpeed = Config.WalkSpeed
local getUpStart = -math.huge

local cameraOffsetY = 0

local function setState(newState: MoveState, variant: string?)
	state = newState
	stateStart = os.clock()
	local moveVariant = variant or ""
	character:SetAttribute("MoveState", newState)
	character:SetAttribute("MoveVariant", moveVariant)
	stateRemote:FireServer(newState, moveVariant)

	-- Wall runs, slides and dives lock facing to their travel direction.
	humanoid.AutoRotate = not (newState == "WallRun" or newState == "Slide" or newState == "Dive")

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

	-- Which side the wall is on, relative to the direction we're running.
	if wallAlongDir.Magnitude < 1e-3 then
		wallVariant = "Cling"
	else
		local right = wallAlongDir:Cross(Vector3.yAxis)
		wallVariant = if -wallNormal:Dot(right) > 0 then "Right" else "Left"
	end
	setState("WallRun", wallVariant)
end

local function endWallRun()
	lastWallRunEnd = os.clock()
	setState("Default")
end

local function updateWallRun(dt: number, elapsed: number, grounded: boolean)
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

	if wallAlongDir.Magnitude > 1e-3 then
		faceDirection(wallAlongDir, dt)
	else
		faceDirection(-wallNormal, dt)
	end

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

	setState("WallJump", wallVariant)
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
-- Momentum helpers
--------------------------------------------------------------------------------

-- Bleed speed: constant friction plus drag proportional to speed.
local function decelerate(speed: number, friction: number, drag: number, dt: number): number
	return math.max(0, speed - (friction + drag * speed) * dt)
end

-- If something (a wall, a prop) stopped us, don't keep pushing at the old
-- speed. Skipped for the first moments of a move, while the mover is still
-- getting up to speed.
local function clampToActualSpeed(speed: number, elapsed: number): number
	if elapsed < 0.1 then
		return speed
	end
	return math.min(speed, flat(root.AssemblyLinearVelocity).Magnitude + 4)
end

local function startGetUp(fromSpeed: number)
	getUpFromSpeed = math.clamp(fromSpeed, 0, Config.WalkSpeed)
	getUpStart = os.clock()
end

local function updateWalkSpeed()
	local t = if Config.GetUpTime > 0 then (os.clock() - getUpStart) / Config.GetUpTime else 1
	if t >= 1 then
		humanoid.WalkSpeed = Config.WalkSpeed
	else
		humanoid.WalkSpeed = lerp(getUpFromSpeed, Config.WalkSpeed, t)
	end
end

--------------------------------------------------------------------------------
-- Slide
--------------------------------------------------------------------------------

-- kind: "Feet" for a normal slide, "Belly" when landing out of a dive.
local function startSlide(direction: Vector3, startSpeed: number, kind: string)
	slideDir = direction
	slideSpeed = startSpeed
	setState("Slide", kind)
	drive(slideDir * slideSpeed, false)
end

-- `getUp`: ramp walk speed back up from the slide speed. Not wanted when the
-- slide ends by jumping or running off a ledge.
local function endSlide(getUp: boolean)
	lastSlideEnd = os.clock()
	if getUp then
		startGetUp(slideSpeed)
	end
	setState("Default")
end

local function updateSlide(dt: number, elapsed: number, grounded: boolean)
	-- Slid off a ledge.
	if not grounded then
		endSlide(false)
		return
	end

	slideSpeed = decelerate(slideSpeed, Config.SlideFriction, Config.SlideDrag, dt)
	slideSpeed = clampToActualSpeed(slideSpeed, elapsed)

	-- Slowed down enough: get back up.
	if slideSpeed <= Config.SlideGetUpSpeed then
		endSlide(true)
		return
	end

	-- Light steering toward movement input.
	local move = flat(humanoid.MoveDirection)
	if Config.SlideSteerRate > 0 and move.Magnitude > 0.1 then
		local bent = slideDir:Lerp(move.Unit, math.min(1, Config.SlideSteerRate * dt))
		slideDir = safeUnit(bent, slideDir)
	end

	faceDirection(slideDir, dt)
	drive(slideDir * slideSpeed, false)
end

--------------------------------------------------------------------------------
-- Dive
--------------------------------------------------------------------------------

local function startDive()
	diveUsed = true
	diveDir = inputDirection()
	diveSpeed = math.max(Config.DiveStartSpeed, flat(root.AssemblyLinearVelocity).Magnitude)

	setState("Dive")
	drive(diveDir * diveSpeed, false)

	local v = root.AssemblyLinearVelocity
	root.AssemblyLinearVelocity = Vector3.new(v.X, Config.DiveUpVelocity, v.Z)
end

local function updateDive(dt: number, elapsed: number, grounded: boolean)
	diveSpeed = decelerate(diveSpeed, Config.DiveFriction, Config.DiveDrag, dt)
	diveSpeed = clampToActualSpeed(diveSpeed, elapsed)

	if grounded then
		if Config.DiveLandIntoSlide and diveSpeed > Config.SlideGetUpSpeed then
			-- Keep the dive's momentum into the slide.
			startSlide(diveDir, diveSpeed, "Belly")
		else
			startGetUp(diveSpeed)
			setState("Default")
		end
		return
	end
	faceDirection(diveDir, dt)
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
			startSlide(inputDirection(), math.max(Config.SlideStartSpeed, flat(root.AssemblyLinearVelocity).Magnitude), "Feet")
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
				endSlide(false)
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
			updateWallRun(dt, elapsed, grounded)
		elseif state == "WallJump" then
			updateWallJump(elapsed, grounded)
		elseif state == "Slide" then
			updateSlide(dt, elapsed, grounded)
		elseif state == "Dive" then
			updateDive(dt, elapsed, grounded)
		end

		updateWalkSpeed()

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
