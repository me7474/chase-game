--!strict
--[[
	MovementAnimator (LocalScript in StarterPlayerScripts)

	Animates every R6 character in the game on top of the default Roblox
	animations, in two layers:

	1. Move poses (Shared.MovementPoses) for wall run, wall jump, slide, dive
	   and belly slide. Every joint is a spring chasing the pose's target, so
	   switching poses overshoots and settles instead of snapping, and the
	   whole layer eases in/out over the default animations.

	2. A body-feel layer that's always on: the torso leans into acceleration
	   and turns, and hard landings dip and spring back.

	Your own character is driven by the local MoveState / MoveVariant
	attributes (instant); other players by NetMoveState / NetMoveVariant from
	the server relay. Everything is written to Motor6D.Transform in
	PreSimulation, after Roblox's Animator has run for the frame.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("MovementConfig"))
local Poses = require(Shared:WaitForChild("MovementPoses"))

local localPlayer = Players.LocalPlayer

-- Body-feel layer ---------------------------------------------------------
-- Torso pitch (degrees) per stud/s^2 of forward acceleration, and its limit.
-- Only forward/back: rolling into turns looked wrong, so there is none.
local LEAN_PER_ACCEL = 0.06
local LEAN_MAX_PITCH = 8
-- Extra forward lean at full run speed, and more on top at slide speed.
local RUN_LEAN = 5
local OVERSPEED_LEAN = 6
local LEAN_FREQUENCY = 3.5
local LEAN_DAMPING = 0.7
-- Landings faster than this (studs/s downward) dip the body.
local LANDING_MIN_SPEED = 25
local LANDING_FULL_SPEED = 90
local LANDING_DIP_VELOCITY = 9 -- studs/s of downward kick at full strength
local LANDING_PITCH_VELOCITY = 160 -- deg/s of forward nod at full strength
local LANDING_FREQUENCY = 4.5
local LANDING_DAMPING = 0.45

-- R6 Motor6D name -> pose key.
local JOINTS: { [string]: string } = {
	RootJoint = "Root",
	Neck = "Neck",
	["Left Shoulder"] = "LeftShoulder",
	["Right Shoulder"] = "RightShoulder",
	["Left Hip"] = "LeftHip",
	["Right Hip"] = "RightHip",
}

type Spring = { x: Vector3, v: Vector3 }

type Rig = {
	character: Model,
	humanoid: Humanoid,
	root: BasePart,
	isLocal: boolean,
	motors: { [string]: Motor6D },

	-- Pose layer.
	springs: { [string]: Spring },
	targets: { [string]: Vector3 },
	poseKey: string?,
	poseDef: Poses.PoseDefinition?,
	poseStart: number,
	weight: number,
	-- Extra multiplier on the pose weight. Your own wall run follows the
	-- controller's WallAmount, so it eases in and out with wall contact.
	scale: number,

	-- Body-feel layer.
	lean: Spring,
	landing: Spring, -- x = (pitch deg, drop studs, unused)
	lastVelocity: Vector3,
	wasGrounded: boolean,

	-- What we wrote to each motor last frame, and what it held before that.
	-- If the Animator didn't overwrite a joint this frame (R6's default
	-- animations never touch RootJoint), we start from the stored base
	-- instead of our own output, so layers don't stack up frame after frame.
	lastWritten: { [string]: CFrame },
	lastBase: { [string]: CFrame },

	savedCollision: { [BasePart]: boolean }?,
	connections: { RBXScriptConnection },
}

local rigs: { [Model]: Rig } = {}

local function newSpring(): Spring
	return { x = Vector3.zero, v = Vector3.zero }
end

-- Damped spring toward `target`. Sub-stepped so it stays stable at low FPS.
local function stepSpring(spring: Spring, target: Vector3, frequency: number, damping: number, dt: number)
	local omega = 2 * math.pi * frequency
	local steps = math.max(1, math.ceil(dt * 240))
	local h = dt / steps
	for _ = 1, steps do
		local accel = (target - spring.x) * (omega * omega) - spring.v * (2 * damping * omega)
		spring.v += accel * h
		spring.x += spring.v * h
	end
end

local function smoothstep(t: number): number
	return t * t * (3 - 2 * t)
end

local function degrees(angles: Vector3): CFrame
	return CFrame.Angles(math.rad(angles.X), math.rad(angles.Y), math.rad(angles.Z))
end

-- Convert a body-space joint rotation into the motor's own Transform space
-- (R6 joint C0s are rotated relative to the body).
local function toTransform(motor: Motor6D, body: CFrame): CFrame
	local c0 = motor.C0.Rotation
	return c0:Inverse() * body * c0
end

local function flat(vec: Vector3): Vector3
	return Vector3.new(vec.X, 0, vec.Z)
end

--------------------------------------------------------------------------------
-- Rig setup
--------------------------------------------------------------------------------

local function addMotor(rig: Rig, inst: Instance)
	if inst:IsA("Motor6D") then
		local key = JOINTS[inst.Name]
		if key then
			rig.motors[key] = inst
		end
	end
end

-- While posed, the tilted Torso/Head stop colliding and the upright
-- HumanoidRootPart (same size and spot as the R6 torso) collides instead,
-- so a leaning body can't hit the floor and bounce the character.
local function setPosedCollision(rig: Rig, posed: boolean)
	if posed then
		if rig.savedCollision == nil then
			local saved: { [BasePart]: boolean } = {}
			for _, name in { "Torso", "Head", "HumanoidRootPart" } do
				local part = rig.character:FindFirstChild(name)
				if part and part:IsA("BasePart") then
					saved[part] = part.CanCollide
				end
			end
			rig.savedCollision = saved
		end
		local saved = rig.savedCollision :: { [BasePart]: boolean }
		for part in saved do
			-- Re-applied every frame in case anything else resets it.
			part.CanCollide = part == rig.root
		end
	elseif rig.savedCollision then
		for part, canCollide in rig.savedCollision do
			part.CanCollide = canCollide
		end
		rig.savedCollision = nil
	end
end

local function removeRig(character: Model)
	local rig = rigs[character]
	if not rig then
		return
	end
	for _, connection in rig.connections do
		connection:Disconnect()
	end
	rigs[character] = nil
end

local function addRig(player: Player, character: Model)
	local humanoid = character:WaitForChild("Humanoid", 10)
	local root = character:WaitForChild("HumanoidRootPart", 10)
	if not (humanoid and humanoid:IsA("Humanoid") and root and root:IsA("BasePart")) then
		return
	end
	if humanoid.RigType ~= Enum.HumanoidRigType.R6 then
		if player == localPlayer then
			warn("[MovementAnimator] Movement poses are built for R6 characters.")
		end
		return
	end
	if not character.Parent then
		return
	end

	local rig: Rig = {
		character = character,
		humanoid = humanoid,
		root = root,
		isLocal = player == localPlayer,
		motors = {},
		springs = {},
		targets = {},
		poseKey = nil,
		poseDef = nil,
		poseStart = 0,
		weight = 0,
		scale = 1,
		lean = newSpring(),
		landing = newSpring(),
		lastVelocity = Vector3.zero,
		wasGrounded = true,
		lastWritten = {},
		lastBase = {},
		savedCollision = nil,
		connections = {},
	}
	for _, inst in character:GetDescendants() do
		addMotor(rig, inst)
	end
	-- Body parts can stream in or be swapped (appearance loading).
	table.insert(
		rig.connections,
		character.DescendantAdded:Connect(function(inst)
			addMotor(rig, inst)
		end)
	)
	table.insert(
		rig.connections,
		character.AncestryChanged:Connect(function(_, parent)
			if parent == nil then
				removeRig(character)
			end
		end)
	)
	rigs[character] = rig
end

local function onPlayer(player: Player)
	player.CharacterAdded:Connect(function(character)
		addRig(player, character)
	end)
	if player.Character then
		task.spawn(addRig, player, player.Character)
	end
end

Players.PlayerAdded:Connect(onPlayer)
for _, player in Players:GetPlayers() do
	onPlayer(player)
end

--------------------------------------------------------------------------------
-- Per-frame update
--------------------------------------------------------------------------------

local function poseKeyFor(rig: Rig): (string?, number)
	local stateAttr = if rig.isLocal then "MoveState" else "NetMoveState"
	local variantAttr = if rig.isLocal then "MoveVariant" else "NetMoveVariant"
	local state = rig.character:GetAttribute(stateAttr)
	local variant = rig.character:GetAttribute(variantAttr)

	local side = if variant == "Right" then 1 elseif variant == "Left" then -1 else 0
	if state == "Slide" then
		return if variant == "Belly" then "BellySlide" else "Slide", side
	elseif state == "WallRun" or state == "WallJump" or state == "Dive" then
		return state, side
	end
	return nil, side
end

-- Height of the torso center above the floor when standing.
local function pivotHeight(rig: Rig): number
	local leg = rig.character:FindFirstChild("Right Leg")
	local legHeight = if leg and leg:IsA("BasePart") then leg.Size.Y else 2
	return rig.root.Size.Y / 2 + legHeight + rig.humanoid.HipHeight
end

local function updatePoseLayer(rig: Rig, dt: number, now: number, velocity: Vector3)
	local key, side = poseKeyFor(rig)

	if key ~= rig.poseKey then
		rig.poseKey = key
		if key then
			rig.poseDef = Poses[key]
			rig.poseStart = now
			if rig.weight <= 0 then
				-- Starting fresh: springs begin from the rest pose.
				for _, spring in rig.springs do
					spring.x = Vector3.zero
					spring.v = Vector3.zero
				end
				-- Own wall runs ease in with wall contact; everything else
				-- uses its blendIn.
				rig.scale = if key == "WallRun" and rig.isLocal then 0 else 1
			end
		end
		-- With no pose, poseDef stays as the last one so its blendOut and
		-- spring settings carry the fade-out; targets stay frozen.
	end

	local def = rig.poseDef
	if not def then
		return
	end

	if key then
		local speed = flat(velocity).Magnitude
		local range = math.max(1, Config.SlideStartSpeed - Config.SlideGetUpSpeed)
		rig.targets = def.evaluate(now - rig.poseStart, {
			side = side,
			pivotHeight = pivotHeight(rig),
			speed = speed,
			verticalSpeed = velocity.Y,
			slideAmount = math.clamp((speed - Config.SlideGetUpSpeed) / range, 0, 1),
		})
		rig.weight = math.min(1, rig.weight + dt / math.max(def.blendIn, 1e-3))
	else
		rig.weight = math.max(0, rig.weight - dt / math.max(def.blendOut, 1e-3))
	end

	for jointKey in rig.motors do
		local spring = rig.springs[jointKey]
		if not spring then
			spring = newSpring()
			rig.springs[jointKey] = spring
		end
		stepSpring(spring, rig.targets[jointKey] or Vector3.zero, def.frequency, def.damping, dt)
	end
	local offset = rig.springs.RootOffset
	if not offset then
		offset = newSpring()
		rig.springs.RootOffset = offset
	end
	stepSpring(offset, rig.targets.RootOffset or Vector3.zero, def.frequency, def.damping, dt)
end

local function updateFeelLayer(rig: Rig, dt: number, velocity: Vector3)
	local grounded = rig.humanoid.FloorMaterial ~= Enum.Material.Air

	-- Lean into acceleration, in the character's own frame.
	local accel = flat(velocity - rig.lastVelocity) / math.max(dt, 1e-3)
	local localAccel = rig.root.CFrame:VectorToObjectSpace(accel)
	local horizontalSpeed = flat(velocity).Magnitude
	local runFraction = math.clamp(horizontalSpeed / Config.WalkSpeed, 0, 1)
	local overspeedFraction = math.clamp(
		(horizontalSpeed - Config.WalkSpeed) / math.max(1, Config.SlideStartSpeed - Config.WalkSpeed),
		0,
		1
	)
	local leanTarget = Vector3.zero
	if grounded then
		-- Forward is -Z: speeding up leans forward (negative pitch).
		leanTarget = Vector3.new(
			math.clamp(localAccel.Z * LEAN_PER_ACCEL, -LEAN_MAX_PITCH, LEAN_MAX_PITCH) - RUN_LEAN * runFraction - OVERSPEED_LEAN * overspeedFraction,
			0,
			0
		)
	end
	stepSpring(rig.lean, leanTarget, LEAN_FREQUENCY, LEAN_DAMPING, dt)

	-- Hard landing: kick the landing spring and let it bounce back.
	if grounded and not rig.wasGrounded and rig.lastVelocity.Y < -LANDING_MIN_SPEED then
		local strength = math.clamp(
			(-rig.lastVelocity.Y - LANDING_MIN_SPEED) / (LANDING_FULL_SPEED - LANDING_MIN_SPEED),
			0.25,
			1
		)
		rig.landing.v += Vector3.new(-LANDING_PITCH_VELOCITY, -LANDING_DIP_VELOCITY, 0) * strength
	end
	stepSpring(rig.landing, Vector3.zero, LANDING_FREQUENCY, LANDING_DAMPING, dt)

	rig.wasGrounded = grounded
	rig.lastVelocity = velocity
end

local function updateRig(rig: Rig, dt: number, now: number)
	if rig.humanoid.Health <= 0 then
		if rig.isLocal then
			setPosedCollision(rig, false)
		end
		return
	end

	local velocity = rig.root.AssemblyLinearVelocity
	updatePoseLayer(rig, dt, now, velocity)
	updateFeelLayer(rig, dt, velocity)

	if rig.isLocal then
		setPosedCollision(rig, rig.weight > 0)
	end

	-- Wall run strength follows wall contact (own character only; other
	-- players don't send it). With no pose, keep the last scale for the fade.
	local scaleTarget: number? = nil
	if rig.poseKey == "WallRun" and rig.isLocal then
		local amount = rig.character:GetAttribute("WallAmount")
		scaleTarget = if typeof(amount) == "number" then math.clamp((amount - 0.1) / 0.5, 0, 1) else 1
	elseif rig.poseKey then
		scaleTarget = 1
	end
	if scaleTarget then
		rig.scale += (scaleTarget - rig.scale) * (1 - math.exp(-12 * dt))
	end
	local w = smoothstep(rig.weight) * rig.scale

	for jointKey, motor in rig.motors do
		local current = motor.Transform
		local base = if current == rig.lastWritten[jointKey] then rig.lastBase[jointKey] or current else current
		rig.lastBase[jointKey] = base
		local transform = base

		-- Layer 1: pose, blended over the default animation.
		if w > 0 then
			local spring = rig.springs[jointKey]
			if spring then
				local body = degrees(spring.x)
				if jointKey == "Root" then
					local offset = rig.springs.RootOffset
					if offset then
						body = CFrame.new(offset.x) * body
					end
				end
				local posed = toTransform(motor, body)
				transform = if w >= 1 then posed else transform:Lerp(posed, w)
			end
		end

		-- Layer 2: body feel, added on top. Lean fades out while posed.
		if jointKey == "Root" then
			local lean = rig.lean.x * (1 - w)
			local land = rig.landing.x
			local feel = CFrame.new(0, land.Y, 0) * degrees(Vector3.new(lean.X + land.X, 0, lean.Z))
			transform = toTransform(motor, feel) * transform
		elseif jointKey == "Neck" then
			-- Keep the head roughly level against the lean.
			local lean = rig.lean.x * (1 - w)
			transform = toTransform(motor, degrees(Vector3.new(-lean.X * 0.5, 0, -lean.Z * 0.5))) * transform
		end

		motor.Transform = transform
		rig.lastWritten[jointKey] = transform
	end
end

RunService.PreSimulation:Connect(function(dt: number)
	local now = os.clock()
	for _, rig in rigs do
		updateRig(rig, dt, now)
	end
end)
