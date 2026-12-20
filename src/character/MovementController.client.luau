--!strict
--[[
	MovementController (LocalScript in StarterCharacterScripts)

	One continuous movement model instead of separate modes. Every frame we
	work out a horizontal SPEED and DIRECTION and enforce them with a
	LinearVelocity on the HumanoidRootPart (horizontal axes only; gravity and
	jumps keep the vertical axis). The Humanoid still handles standing,
	stairs, slopes and ground jumps.

	  * Running: speed eases up to WalkSpeed, then keeps building to
	    SprintSpeed while you run straight. Direction follows the stick at a
	    turn rate. Big direction changes plant and brake (crisp jukes).
	  * Momentum: speed above SprintSpeed ("overspeed") drains slowly and
	    carries through jumps; plain landings cost some of it. Hard turns burn
	    everything above WalkSpeed; gentle curves keep it.
	  * Slide (hold E on the ground): keeps your speed, never adds any on flat
	    ground; friction slows it, slopes speed it up. Holding E as you land
	    keeps your speed and turns part of a big drop into forward speed.
	  * Dive (E in the air): a little speed and a small hop for crossing gaps,
	    then a belly slide and a short recovery on landing.
	  * Walls: in the air, nearby walls you're moving along give a contact
	    strength that cancels gravity and holds you on. Steer away or slow
	    down and you peel off.
	  * Wall jump: jump near a wall in the air. Each wall works once per
	    airtime.

	Published for the animator / other systems:
	  MoveState   "Default" | "WallRun" | "WallJump" | "Slide" | "Dive"
	  MoveVariant "" | "Left" | "Right" | "Cling" | "Feet" | "Belly"
	  WallAmount  0-1 wall contact strength (local only, every frame)
	MoveState/MoveVariant also go to the server (ReplicatedStorage.MovementState)
	so other players' clients can animate this character.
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
-- We turn the body ourselves.
humanoid.AutoRotate = false

--------------------------------------------------------------------------------
-- Velocity mover (horizontal only)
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
mover.Enabled = true
mover.Parent = root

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

local function smoothstep(edge0: number, edge1: number, x: number): number
	local t = math.clamp((x - edge0) / (edge1 - edge0), 0, 1)
	return t * t * (3 - 2 * t)
end

local function isGrounded(): boolean
	return humanoid.FloorMaterial ~= Enum.Material.Air
end

local function facingDirection(): Vector3
	return safeUnit(flat(root.CFrame.LookVector), Vector3.new(0, 0, -1))
end

-- Rotate unit vector `from` toward `to` around Y by at most `maxAngle`
-- radians. Returns the new direction and the angle actually turned.
local function rotateToward(from: Vector3, to: Vector3, maxAngle: number): (Vector3, number)
	local angle = math.acos(math.clamp(from:Dot(to), -1, 1))
	if angle <= maxAngle then
		return to, angle
	end
	local sign = if from:Cross(to).Y >= 0 then 1 else -1
	local rotated = CFrame.Angles(0, sign * maxAngle, 0):VectorToWorldSpace(from)
	return safeUnit(flat(rotated), from), maxAngle
end

local function angleBetween(a: Vector3, b: Vector3): number
	return math.acos(math.clamp(a:Dot(b), -1, 1))
end

-- Initial upward velocity of a normal jump for this humanoid.
local function baseJumpVelocity(): number
	if humanoid.UseJumpPower then
		return humanoid.JumpPower
	end
	return math.sqrt(2 * workspace.Gravity * humanoid.JumpHeight)
end

local function setVerticalVelocity(y: number)
	local v = root.AssemblyLinearVelocity
	root.AssemblyLinearVelocity = Vector3.new(v.X, y, v.Z)
end

--------------------------------------------------------------------------------
-- Raycasts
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

local function floorNormal(): Vector3
	local result = workspace:Raycast(root.Position, Vector3.new(0, -6, 0), rayParams)
	return if result then result.Normal else Vector3.yAxis
end

--------------------------------------------------------------------------------
-- Movement state
--------------------------------------------------------------------------------

-- Horizontal motion we enforce.
local speed = 0
local direction = facingDirection()
local lastCommanded = Vector3.zero

-- Modifiers.
local sliding = false
local slideKind = "Feet"
local lastSlideEnd = -math.huge
local slideStart = -math.huge
-- After a belly slide you can only move slowly until this time.
local recoverUntil = -math.huge
-- Vertical velocity last frame (for landing impacts).
local lastVerticalSpeed = 0
local airborneSince = -math.huge
local diving = false

-- Per-airtime flags, reset on landing.
local jumpedThisAir = false
local diveUsed = false
type UsedWall = { part: Instance, normal: Vector3 }
local usedWalls: { UsedWall } = {}

-- Wall contact.
local currentWall: UsedWall? = nil
local wallContactTime = 0
local wallStrength = 0
local wallNormal = Vector3.zero
local wallSide = "Cling"
local lastWallJump = -math.huge
local wallJumpSide = "Cling"

-- Input.
local slideHeld = false
local wasGrounded = isGrounded()
local cameraOffsetY = 0

-- What we're showing (for the animator and the server).
local shownState = ""
local shownVariant = ""

local function resetAirFlags()
	jumpedThisAir = false
	diveUsed = false
	table.clear(usedWalls)
	currentWall = nil
	wallContactTime = 0
end

--------------------------------------------------------------------------------
-- Momentum
--------------------------------------------------------------------------------

-- Turning `turned` radians this frame: anything beyond the gentle-curve rate
-- burns overspeed.
local function applyCutPenalty(turned: number, dt: number)
	if speed <= Config.WalkSpeed then
		return
	end
	local excess = turned - math.rad(Config.CutTurnRate) * dt
	if excess > 0 then
		local overspeed = speed - Config.WalkSpeed
		speed = Config.WalkSpeed + overspeed * math.max(0, 1 - Config.CutPenalty * excess)
	end
end

-- Drain speed above SprintSpeed at `rate`.
local function drainOverspeed(rate: number, dt: number)
	if speed > Config.SprintSpeed then
		speed = math.max(Config.SprintSpeed, speed - rate * dt)
	end
end

-- Shared steering for ground and air. Returns the direction the body should
-- face while braking for a reversal (nil otherwise).
-- `sprintBuild` is how fast speed builds from WalkSpeed toward SprintSpeed
-- while running straight (0 in the air).
local function steer(
	input: Vector3,
	turnRate: number,
	accel: number,
	brake: number,
	sprintBuild: number,
	dt: number
): Vector3?
	local inputAmount = math.min(1, input.Magnitude)
	if inputAmount < 0.05 then
		return nil
	end
	local want = input.Unit

	if speed < 0.5 then
		direction = want
	elseif angleBetween(direction, want) > math.rad(Config.ReverseAngle) then
		-- Plant and brake, then go the new way.
		speed = math.max(0, speed - brake * dt)
		if speed < 0.5 then
			direction = want
		end
		return want
	end

	local turned = 0
	if speed >= 0.5 then
		direction, turned = rotateToward(direction, want, math.rad(turnRate) * dt)
		applyCutPenalty(turned, dt)
	end

	local target = Config.WalkSpeed * inputAmount
	local fullStick = inputAmount > 0.9
	if speed < target then
		speed = math.min(target, speed + accel * dt)
	elseif not fullStick and speed > target and speed <= Config.SprintSpeed then
		-- Partial stick: settle down to the slower target.
		speed = math.max(target, speed - brake * dt)
	elseif
		fullStick
		and sprintBuild > 0
		and speed >= Config.WalkSpeed * 0.98
		and speed < Config.SprintSpeed
		and turned <= math.rad(Config.CutTurnRate) * dt
	then
		-- Running straight: build toward sprint speed.
		speed = math.min(Config.SprintSpeed, speed + sprintBuild * dt)
	end
	return nil
end

--------------------------------------------------------------------------------
-- Slide and dive
--------------------------------------------------------------------------------

local function startSlide(kind: string)
	sliding = true
	slideKind = kind
	diving = false

	slideStart = os.clock()
	if speed < 2 then
		direction = safeUnit(flat(humanoid.MoveDirection), facingDirection())
	end
end

local function endSlide()
	sliding = false
	lastSlideEnd = os.clock()
	if slideKind == "Belly" then
		recoverUntil = lastSlideEnd + Config.BellyRecoveryTime
	end
end

-- Forward speed gained from landing into a slide: part of how much harder
-- you hit the ground than a normal jump does.
local function landingBonus(): number
	local excess = -lastVerticalSpeed - baseJumpVelocity() * 1.05
	return math.max(0, excess) * Config.SlideLandConversion
end

local function updateSlide(input: Vector3, dt: number)
	-- Slopes: gravity along the floor, horizontal part only.
	local normal = floorNormal()
	local downhill = flat(Vector3.new(0, -1, 0) + normal * normal.Y)
	local velocity = direction * speed + downhill * workspace.Gravity * Config.SlideSlopeAccel * dt
	speed = velocity.Magnitude
	direction = safeUnit(velocity, direction)

	-- Friction and drag.
	local belly = slideKind == "Belly"
	local friction = if belly then Config.BellyFriction else Config.SlideFriction
	local drag = if belly then Config.BellyDrag else Config.SlideDrag
	speed = math.max(0, speed - (friction + drag * speed) * dt)

	-- Light steering.
	if input.Magnitude > 0.05 then
		direction = rotateToward(direction, input.Unit, math.rad(Config.SlideTurnRate) * dt)
	end

	local getUpSpeed = if belly then Config.BellyGetUpSpeed else Config.SlideGetUpSpeed
	local released = not belly and not slideHeld and os.clock() - slideStart >= Config.SlideMinTime
	if speed < getUpSpeed or released then
		endSlide()
	end
end

local function startDive()
	diveUsed = true
	diving = true
	local input = flat(humanoid.MoveDirection)
	if input.Magnitude > 0.05 then
		direction = input.Unit
	elseif speed < 1 then
		direction = facingDirection()
	end
	speed += Config.DiveBoost
	setVerticalVelocity(Config.DiveUpVelocity)
end

local function updateDive(input: Vector3, dt: number)
	if input.Magnitude > 0.05 then
		direction = rotateToward(direction, input.Unit, math.rad(Config.DiveTurnRate) * dt)
	end
	drainOverspeed(Config.DiveDecay, dt)
end

--------------------------------------------------------------------------------
-- Walls
--------------------------------------------------------------------------------

local function isUsedWall(part: Instance, normal: Vector3): boolean
	for _, used in usedWalls do
		if used.part == part and used.normal:Dot(normal) > Config.WallSameNormalDot then
			return true
		end
	end
	return false
end

local function sameWall(a: UsedWall?, part: Instance, normal: Vector3): boolean
	return a ~= nil and a.part == part and a.normal:Dot(normal) > Config.WallSameNormalDot
end

-- Nearest usable wall around us (sides and front, relative to travel).
local function findWall(input: Vector3): RaycastResult?
	local forward = if speed > 1 then direction else facingDirection()
	local right = forward:Cross(Vector3.yAxis)
	local directions = { right, -right, forward, (forward + right).Unit, (forward - right).Unit }
	if input.Magnitude > 0.05 then
		table.insert(directions, input.Unit)
	end

	local best: RaycastResult? = nil
	for _, dir in directions do
		local result = workspace:Raycast(root.Position, dir * Config.WallDetectDistance, rayParams)
		if
			result
			and isWallHit(result)
			and not isUsedWall(result.Instance, flat(result.Normal).Unit)
			and (best == nil or result.Distance < best.Distance)
		then
			best = result
		end
	end
	return best
end

local function sideOfWall(normal: Vector3): string
	local along = direction - normal * direction:Dot(normal)
	if along.Magnitude < 0.2 then
		return "Cling"
	end
	local right = along.Unit:Cross(Vector3.yAxis)
	return if -normal:Dot(right) > 0 then "Right" else "Left"
end

local function leaveCurrentWall()
	if currentWall and wallContactTime > 0.15 then
		-- Spent: it won't hold you again this airtime.
		table.insert(usedWalls, currentWall)
	end
	currentWall = nil
	wallContactTime = 0
end

-- Returns the wall we're touching (if any) so jump presses can use it.
local function updateWall(input: Vector3, dt: number): RaycastResult?
	local canUseWalls = jumpedThisAir or not Config.WallRequiresJump
	local wall = if canUseWalls and not diving then findWall(input) else nil
	local target = 0

	if wall then
		local normal = flat(wall.Normal).Unit
		if not sameWall(currentWall, wall.Instance, normal) then
			leaveCurrentWall()
			currentWall = { part = wall.Instance, normal = normal }
		end
		-- The run-time budget only counts down once the wall is holding you
		-- (not while you're still rising from the jump).
		if root.AssemblyLinearVelocity.Y < Config.WallMaxRiseSpeed then
			wallContactTime += dt
		end
		wallNormal = normal

		local velocity = direction * speed
		local alongSpeed = (velocity - normal * velocity:Dot(normal)).Magnitude
		local alongAmount = smoothstep(Config.WallMinAlongSpeed, Config.WallFullAlongSpeed, alongSpeed)
		local closeAmount = 1 - smoothstep(Config.WallFullDistance, Config.WallDetectDistance, wall.Distance)
		local away = if input.Magnitude > 0.05 then input.Unit:Dot(normal) else 0
		local holdAmount = 1 - smoothstep(Config.WallReleaseStart, Config.WallReleaseInput, away)
		local timeLeft = 1 - math.clamp(wallContactTime / Config.WallRunTime, 0, 1)
		target = alongAmount * closeAmount * holdAmount * timeLeft
	else
		leaveCurrentWall()
	end

	-- Smooth so contact eases in and out.
	wallStrength = lerp(wallStrength, target, 1 - math.exp(-14 * dt))
	if wallStrength < 0.01 then
		wallStrength = 0
	end

	if wallStrength > 0 then
		local v = root.AssemblyLinearVelocity
		local y = v.Y
		-- Gravity works as normal while you're still rising fast, so walls
		-- can't add height to a jump; they hold you near the top of it.
		if y < Config.WallMaxRiseSpeed then
			y += workspace.Gravity * Config.WallGravityCancel * wallStrength * dt
		end
		if y < 0 then
			y *= math.exp(-Config.WallFallDamping * wallStrength * dt)
		end
		setVerticalVelocity(y)

		-- Run along the wall instead of into it, and stay close to it.
		local intoWall = direction:Dot(wallNormal)
		if intoWall < 0 then
			local along = direction - wallNormal * intoWall
			direction = safeUnit(direction:Lerp(safeUnit(along, direction), wallStrength), direction)
		end
		local pull = -wallNormal * Config.WallStick * wallStrength * dt
		local velocity = direction * speed + pull
		speed = velocity.Magnitude
		direction = safeUnit(velocity, direction)
		wallSide = sideOfWall(wallNormal)
	end

	return wall
end

local function wallJump(wall: RaycastResult)
	local normal = flat(wall.Normal).Unit
	table.insert(usedWalls, { part = wall.Instance, normal = normal })
	currentWall = nil
	wallContactTime = 0
	wallStrength = 0

	local velocity = direction * speed
	local along = velocity - normal * velocity:Dot(normal)
	local horizontal = along * Config.WallJumpAlongCarry + normal * Config.WallJumpPushOff
	speed = horizontal.Magnitude
	direction = safeUnit(horizontal, normal)

	local up = baseJumpVelocity() * math.sqrt(Config.WallJumpHeightRatio)
	root.AssemblyLinearVelocity = Vector3.new(horizontal.X, up, horizontal.Z)
	lastCommanded = horizontal

	lastWallJump = os.clock()
	wallJumpSide = sideOfWall(normal)
	diving = false
end

--------------------------------------------------------------------------------
-- Publishing state
--------------------------------------------------------------------------------

local function publish(state: string, variant: string)
	character:SetAttribute("WallAmount", wallStrength)
	if state == shownState and variant == shownVariant then
		return
	end
	shownState = state
	shownVariant = variant
	character:SetAttribute("MoveState", state)
	character:SetAttribute("MoveVariant", variant)
	stateRemote:FireServer(state, variant)
end

local function currentDisplayState(): (string, string)
	if sliding then
		return "Slide", slideKind
	elseif diving then
		return "Dive", ""
	elseif os.clock() - lastWallJump < 0.35 then
		return "WallJump", wallJumpSide
	elseif wallStrength > 0.2 then
		return "WallRun", wallSide
	end
	return "Default", ""
end

--------------------------------------------------------------------------------
-- Facing
--------------------------------------------------------------------------------

local function updateFacing(override: Vector3?, dt: number)
	local target: Vector3? = nil
	if UserInputService.MouseBehavior == Enum.MouseBehavior.LockCenter then
		-- Shift lock / first person: face the camera.
		local camera = workspace.CurrentCamera
		if camera then
			target = flat(camera.CFrame.LookVector)
		end
	elseif override then
		target = override
	elseif wallStrength > 0.3 then
		target = direction - wallNormal * direction:Dot(wallNormal)
	elseif speed > 1 then
		target = direction
	end
	if not target or target.Magnitude < 1e-3 then
		return
	end

	local alpha = 1 - math.exp(-Config.FacingTurnRate * dt)
	local facing = safeUnit(facingDirection():Lerp(target.Unit, alpha), target.Unit)
	local pos = root.Position
	root.CFrame = CFrame.lookAt(pos, pos + facing)
end

--------------------------------------------------------------------------------
-- Input
--------------------------------------------------------------------------------

local touchingWall: RaycastResult? = nil

local function onJumpPressed()
	if humanoid.Health <= 0 or isGrounded() then
		-- Ground jumps are the Humanoid's.
		return
	end
	if touchingWall then
		sliding = false
		wallJump(touchingWall)
		touchingWall = nil
	end
end

local function onSlideDivePressed()
	if humanoid.Health <= 0 then
		return
	end
	if isGrounded() then
		local now = os.clock()
		if
			not sliding
			and speed >= Config.SlideMinSpeed
			and now - lastSlideEnd >= Config.SlideCooldown
			and now >= recoverUntil
		then
			startSlide("Feet")
		end
	elseif not diveUsed then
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
		slideHeld = true
		onSlideDivePressed()
	elseif inputState == Enum.UserInputState.End or inputState == Enum.UserInputState.Cancel then
		slideHeld = false
	end
	return Enum.ContextActionResult.Sink
end, true, Enum.KeyCode.E, Enum.KeyCode.ButtonX)
ContextActionService:SetTitle(SLIDE_DIVE_ACTION, "Slide")

table.insert(
	connections,
	humanoid.StateChanged:Connect(function(_, newState: Enum.HumanoidStateType)
		if newState == Enum.HumanoidStateType.Jumping then
			jumpedThisAir = true
			-- Jumping out of a slide keeps all its speed.
			if sliding then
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
		local now = os.clock()

		-- If something blocked or pushed us, adopt the real velocity.
		local actual = flat(root.AssemblyLinearVelocity)
		if (actual - lastCommanded).Magnitude > Config.BlockTolerance then
			speed = actual.Magnitude
			direction = safeUnit(actual, direction)
		end

		local grounded = isGrounded()
		local input = flat(humanoid.MoveDirection)
		local faceOverride: Vector3? = nil

		-- Landing / takeoff.
		if grounded and not wasGrounded then
			if diving then
				diving = false
				if Config.DiveLandIntoSlide then
					speed += landingBonus()
					startSlide("Belly")
				end
			elseif Config.SlideOnLandWhenHeld and slideHeld and not sliding and speed >= Config.SlideMinSpeed then
				-- Landing into a slide keeps all your speed, and turns part of
				-- a big drop into more.
				speed += landingBonus()
				startSlide("Feet")
			elseif speed > Config.SprintSpeed then
				-- A plain landing costs part of your overspeed.
				speed = Config.SprintSpeed + (speed - Config.SprintSpeed) * (1 - Config.LandingOverspeedLoss)
			end
		elseif not grounded and wasGrounded then
			airborneSince = now
		end
		wasGrounded = grounded

		if sliding then
			-- Slid off a ledge: keep the speed, stop sliding.
			if not grounded and now - airborneSince > 0.15 then
				endSlide()
			else
				updateSlide(input, dt)
			end
		end

		touchingWall = nil
		if not sliding then
			if diving then
				updateDive(input, dt)
				wallStrength = 0
			elseif grounded then
				faceOverride = steer(
					input,
					Config.GroundTurnRate,
					Config.WalkSpeed / Config.GroundAccelTime,
					Config.WalkSpeed / Config.GroundDecelTime,
					(Config.SprintSpeed - Config.WalkSpeed) / Config.SprintBuildTime,
					dt
				)
				if input.Magnitude < 0.05 then
					speed = math.max(0, speed - (Config.WalkSpeed / Config.GroundDecelTime) * dt)
				end
				drainOverspeed(Config.GroundOverspeedDecay, dt)
				if now < recoverUntil then
					-- Getting up from a belly slide.
					speed = math.min(speed, Config.WalkSpeed * Config.RecoverySpeedFactor)
				end
				wallStrength = 0
			else
				faceOverride = steer(input, Config.AirTurnRate, Config.AirAccel, Config.AirAccel, 0, dt)
				drainOverspeed(Config.AirOverspeedDecay, dt)
				touchingWall = updateWall(input, dt)
			end
		else
			wallStrength = 0
		end

		speed = math.min(speed, Config.MaxSpeed)
		local horizontal = direction * speed
		local force = root.AssemblyMass * Config.MoverAcceleration
		mover.MaxAxesForce = Vector3.new(force, 0, force)
		mover.VectorVelocity = horizontal
		lastCommanded = horizontal

		updateFacing(faceOverride, dt)

		local state, variant = currentDisplayState()
		publish(state, variant)

		-- Lower the camera while sliding.
		local targetOffset = if sliding then -Config.SlideCameraDrop else 0
		cameraOffsetY = lerp(cameraOffsetY, targetOffset, math.min(1, dt * 12))
		humanoid.CameraOffset = Vector3.new(0, cameraOffsetY, 0)

		-- For next frame's landing check.
		lastVerticalSpeed = root.AssemblyLinearVelocity.Y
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
	mover.Enabled = false
end

humanoid.Died:Connect(cleanup)
script.Destroying:Connect(cleanup)

publish("Default", "")
