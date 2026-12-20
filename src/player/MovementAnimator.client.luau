--!strict
--[[
	MovementAnimator (LocalScript in StarterPlayerScripts)

	Plays the procedural poses from Shared.MovementPoses on every R6
	character in the game, driven by its movement state:
	  * your own character: the local MoveState / MoveVariant attributes
	    (instant, no network delay)
	  * other players: NetMoveState / NetMoveVariant, set by the server relay

	Poses are written to Motor6D.Transform in PreSimulation, which runs after
	Roblox's Animator, so they blend on top of the default run/jump/fall
	animations. Leaving a slide fades out over Config.GetUpTime, which reads
	as getting back up.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("MovementConfig"))
local Poses = require(Shared:WaitForChild("MovementPoses"))

local localPlayer = Players.LocalPlayer

local FADE_IN_TIME = 0.08
local FADE_OUT_TIME = 0.15
-- How quickly joints chase their target pose (higher = snappier).
local POSE_FOLLOW_RATE = 18

-- R6 Motor6D name -> pose key.
local JOINTS: { [string]: string } = {
	RootJoint = "Root",
	Neck = "Neck",
	["Left Shoulder"] = "LeftShoulder",
	["Right Shoulder"] = "RightShoulder",
	["Left Hip"] = "LeftHip",
	["Right Hip"] = "RightHip",
}

type Rig = {
	character: Model,
	humanoid: Humanoid,
	root: BasePart,
	isLocal: boolean,
	motors: { [string]: Motor6D },
	-- Current blended pose per joint, in body space.
	current: { [string]: CFrame },
	weight: number,
	poseKey: string?,
	poseStart: number,
	fadeOutTime: number,
	savedCollision: { [BasePart]: boolean }?,
	connections: { RBXScriptConnection },
}

local rigs: { [Model]: Rig } = {}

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
		current = {},
		weight = 0,
		poseKey = nil,
		poseStart = 0,
		fadeOutTime = FADE_OUT_TIME,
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

-- Convert a body-space joint pose into the motor's own Transform space
-- (R6 joint C0s are rotated relative to the body).
local function toTransform(motor: Motor6D, body: CFrame): CFrame
	local c0 = motor.C0.Rotation
	return c0:Inverse() * body * c0
end

local function updateRig(rig: Rig, dt: number, now: number)
	if rig.humanoid.Health <= 0 then
		if rig.isLocal then
			setPosedCollision(rig, false)
		end
		return
	end

	local key, side = poseKeyFor(rig)

	if key ~= rig.poseKey then
		if key then
			rig.poseStart = now
		else
			-- Leaving a slide on the ground: stand up over the get-up time.
			local wasSlide = rig.poseKey == "Slide" or rig.poseKey == "BellySlide"
			local grounded = rig.humanoid.FloorMaterial ~= Enum.Material.Air
			rig.fadeOutTime = if wasSlide and grounded then Config.GetUpTime else FADE_OUT_TIME
		end
		rig.poseKey = key
	end

	if key then
		local pose = Poses[key](now - rig.poseStart, {
			side = side,
			pivotHeight = pivotHeight(rig),
		})
		local follow = 1 - math.exp(-POSE_FOLLOW_RATE * dt)
		for jointKey in rig.motors do
			local target = pose[jointKey] or CFrame.identity
			local current = rig.current[jointKey]
			if current == nil or rig.weight == 0 then
				rig.current[jointKey] = target
			else
				rig.current[jointKey] = current:Lerp(target, follow)
			end
		end
		rig.weight = math.min(1, rig.weight + dt / FADE_IN_TIME)
	else
		rig.weight = math.max(0, rig.weight - dt / math.max(rig.fadeOutTime, 1e-3))
	end

	if rig.isLocal then
		setPosedCollision(rig, rig.weight > 0)
	end

	if rig.weight <= 0 then
		return
	end
	-- Ease the blend so fades start and end softly.
	local w = rig.weight * rig.weight * (3 - 2 * rig.weight)
	for jointKey, motor in rig.motors do
		local body = rig.current[jointKey]
		if body then
			local posed = toTransform(motor, body)
			motor.Transform = if w >= 1 then posed else motor.Transform:Lerp(posed, w)
		end
	end
end

RunService.PreSimulation:Connect(function(dt: number)
	local now = os.clock()
	for _, rig in rigs do
		updateRig(rig, dt, now)
	end
end)
