--!strict
--[[
	MovementEffects (LocalScript in StarterPlayerScripts)

	Visual effects for every character's movement, made locally on each
	client (so everyone sees everyone's):
	  * Speed trail off the torso while above run speed.
	  * Dust kicked up while sliding, and a puff on hard landings.
	  * Scuffs off the wall while wall running.

	Uses only built-in textures, so there's nothing to upload.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Config = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("MovementConfig"))

local SMOKE_TEXTURE = "rbxasset://textures/particles/smoke_main.dds"
-- Trail shows above this speed (a bit over full sprint).
local TRAIL_SPEED = Config.SprintSpeed + 3
-- Slide dust: particles per second per stud/s of speed.
local SLIDE_DUST_RATE = 0.9
local WALL_DUST_RATE = 35
local LANDING_MIN_SPEED = 35

local localPlayer = Players.LocalPlayer

type Fx = {
	character: Model,
	root: BasePart,
	humanoid: Humanoid,
	isLocal: boolean,
	trail: Trail?,
	dust: ParticleEmitter,
	wallLeft: ParticleEmitter,
	wallRight: ParticleEmitter,
	dustCarry: number,
	wallCarry: number,
	lastVerticalSpeed: number,
}

local effects: { [Model]: Fx } = {}

local function makeDust(parent: Attachment, size: number): ParticleEmitter
	local emitter = Instance.new("ParticleEmitter")
	emitter.Name = "MovementDust"
	emitter.Texture = SMOKE_TEXTURE
	emitter.Rate = 0 -- emitted manually
	emitter.Lifetime = NumberRange.new(0.35, 0.7)
	emitter.Speed = NumberRange.new(2, 6)
	emitter.SpreadAngle = Vector2.new(70, 25)
	emitter.EmissionDirection = Enum.NormalId.Top
	emitter.Drag = 4
	emitter.Acceleration = Vector3.new(0, 3, 0)
	emitter.Rotation = NumberRange.new(0, 360)
	emitter.RotSpeed = NumberRange.new(-40, 40)
	emitter.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.5 * size),
		NumberSequenceKeypoint.new(1, 1.8 * size),
	})
	emitter.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.45),
		NumberSequenceKeypoint.new(1, 1),
	})
	emitter.Color = ColorSequence.new(Color3.fromRGB(205, 195, 180))
	emitter.LightInfluence = 1
	emitter.Parent = parent
	return emitter
end

local function attach(parent: BasePart, name: string, position: Vector3): Attachment
	local attachment = Instance.new("Attachment")
	attachment.Name = name
	attachment.Position = position
	attachment.Parent = parent
	return attachment
end

local function addCharacter(player: Player, character: Model)
	local humanoid = character:WaitForChild("Humanoid", 10)
	local root = character:WaitForChild("HumanoidRootPart", 10)
	local torso = character:WaitForChild("Torso", 10)
	if not (humanoid and humanoid:IsA("Humanoid") and root and root:IsA("BasePart")) then
		return
	end
	if not character.Parent then
		return
	end

	-- Feet are ~3 studs below the root on R6.
	local feet = attach(root, "MovementFeetFx", Vector3.new(0, -2.8, 0))
	local left = attach(root, "MovementWallLeftFx", Vector3.new(-1.2, -1, 0))
	local right = attach(root, "MovementWallRightFx", Vector3.new(1.2, -1, 0))

	local trail: Trail? = nil
	if torso and torso:IsA("BasePart") then
		local top = attach(torso, "MovementTrailTop", Vector3.new(0, 0.8, 0.5))
		local bottom = attach(torso, "MovementTrailBottom", Vector3.new(0, -0.8, 0.5))
		local t = Instance.new("Trail")
		t.Name = "MovementSpeedTrail"
		t.Attachment0 = top
		t.Attachment1 = bottom
		t.Lifetime = 0.18
		t.MinLength = 0.05
		t.FaceCamera = true
		t.LightEmission = 0.3
		t.Color = ColorSequence.new(Color3.new(1, 1, 1))
		t.Transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.55),
			NumberSequenceKeypoint.new(1, 1),
		})
		t.WidthScale = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 1),
			NumberSequenceKeypoint.new(1, 0.2),
		})
		t.Enabled = false
		t.Parent = torso
		trail = t
	end

	effects[character] = {
		character = character,
		root = root,
		humanoid = humanoid,
		isLocal = player == localPlayer,
		trail = trail,
		dust = makeDust(feet, 1),
		wallLeft = makeDust(left, 0.6),
		wallRight = makeDust(right, 0.6),
		dustCarry = 0,
		wallCarry = 0,
		lastVerticalSpeed = 0,
	}

	character.AncestryChanged:Connect(function(_, parent)
		if parent == nil then
			effects[character] = nil
		end
	end)
end

local function onPlayer(player: Player)
	player.CharacterAdded:Connect(function(character)
		addCharacter(player, character)
	end)
	if player.Character then
		task.spawn(addCharacter, player, player.Character)
	end
end

Players.PlayerAdded:Connect(onPlayer)
for _, player in Players:GetPlayers() do
	onPlayer(player)
end

-- Emit `rate * dt` particles, carrying the fraction over to the next frame.
local function emitAt(emitter: ParticleEmitter, carry: number, rate: number, dt: number): number
	carry += rate * dt
	local count = math.floor(carry)
	if count > 0 then
		emitter:Emit(count)
	end
	return carry - count
end

RunService.Heartbeat:Connect(function(dt: number)
	for _, fx in effects do
		if fx.humanoid.Health <= 0 then
			continue
		end
		local velocity = fx.root.AssemblyLinearVelocity
		local speed = Vector3.new(velocity.X, 0, velocity.Z).Magnitude
		local state = fx.character:GetAttribute(if fx.isLocal then "MoveState" else "NetMoveState")
		local variant = fx.character:GetAttribute(if fx.isLocal then "MoveVariant" else "NetMoveVariant")

		if fx.trail then
			fx.trail.Enabled = speed > TRAIL_SPEED
		end

		if state == "Slide" and speed > 4 then
			fx.dustCarry = emitAt(fx.dust, fx.dustCarry, speed * SLIDE_DUST_RATE, dt)
		end

		if state == "WallRun" then
			local emitter = if variant == "Left" then fx.wallLeft else fx.wallRight
			fx.wallCarry = emitAt(emitter, fx.wallCarry, WALL_DUST_RATE, dt)
		end

		-- Hard landing: falling fast last frame, stopped now.
		if fx.lastVerticalSpeed < -LANDING_MIN_SPEED and velocity.Y > -5 then
			fx.dust:Emit(math.clamp(math.floor(-fx.lastVerticalSpeed / 8), 4, 16))
		end
		fx.lastVerticalSpeed = velocity.Y
	end
end)
