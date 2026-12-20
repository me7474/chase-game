--!strict
--[[
	MovementCamera (LocalScript in StarterPlayerScripts)

	Camera feel layered on top of Roblox's default camera, applied right after
	it each frame (so nothing accumulates):
	  * Field of view widens as you go faster than run speed.
	  * The camera rolls slightly during wall runs, the same way the body
	    leans (away from the wall).
	  * Hard landings dip the camera and spring it back.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Config = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("MovementConfig"))

local BASE_FOV = 70
-- Extra FOV at slide speed (SlideStartSpeed) and above.
local SPEED_FOV = 12
local FOV_RESPONSE = 6
-- Camera roll at full wall contact, in degrees.
local WALL_ROLL = 6
local ROLL_RESPONSE = 8
-- Landing dip.
local LANDING_MIN_SPEED = 30
local LANDING_FULL_SPEED = 100
local LANDING_DIP_VELOCITY = 6 -- studs/s of downward kick at full strength
local LANDING_FREQUENCY = 5
local LANDING_DAMPING = 0.5

local localPlayer = Players.LocalPlayer

local fov = BASE_FOV
local roll = 0
local dip = 0
local dipVelocity = 0
local lastVerticalSpeed = 0
local wasGrounded = true

local function flatSpeed(v: Vector3): number
	return Vector3.new(v.X, 0, v.Z).Magnitude
end

RunService:BindToRenderStep("MovementCamera", Enum.RenderPriority.Camera.Value + 1, function(dt: number)
	local camera = workspace.CurrentCamera
	local character = localPlayer.Character
	if not camera or not character then
		return
	end
	local root = character:FindFirstChild("HumanoidRootPart")
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if not (root and root:IsA("BasePart") and humanoid) then
		return
	end
	local velocity = root.AssemblyLinearVelocity

	-- Speed FOV.
	local overspeed = math.clamp(
		(flatSpeed(velocity) - Config.WalkSpeed) / math.max(1, Config.SlideStartSpeed - Config.WalkSpeed),
		0,
		1
	)
	fov += (BASE_FOV + SPEED_FOV * overspeed - fov) * (1 - math.exp(-FOV_RESPONSE * dt))
	camera.FieldOfView = fov

	-- Wall roll.
	local wallAmount = character:GetAttribute("WallAmount")
	local variant = character:GetAttribute("MoveVariant")
	local side = if variant == "Right" then 1 elseif variant == "Left" then -1 else 0
	local targetRoll = if typeof(wallAmount) == "number" then side * WALL_ROLL * wallAmount else 0
	roll += (targetRoll - roll) * (1 - math.exp(-ROLL_RESPONSE * dt))

	-- Landing dip (damped spring).
	local grounded = humanoid.FloorMaterial ~= Enum.Material.Air
	if grounded and not wasGrounded and lastVerticalSpeed < -LANDING_MIN_SPEED then
		local strength = math.clamp(
			(-lastVerticalSpeed - LANDING_MIN_SPEED) / (LANDING_FULL_SPEED - LANDING_MIN_SPEED),
			0.3,
			1
		)
		dipVelocity -= LANDING_DIP_VELOCITY * strength
	end
	local omega = 2 * math.pi * LANDING_FREQUENCY
	dipVelocity += (-dip * omega * omega - dipVelocity * 2 * LANDING_DAMPING * omega) * dt
	dip += dipVelocity * dt
	wasGrounded = grounded
	lastVerticalSpeed = velocity.Y

	if math.abs(roll) > 1e-3 or math.abs(dip) > 1e-3 then
		camera.CFrame = camera.CFrame * CFrame.new(0, dip, 0) * CFrame.Angles(0, 0, math.rad(roll))
	end
end)
