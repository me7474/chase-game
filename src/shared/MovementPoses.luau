--!strict
--[[
	MovementPoses
	Procedural R6 poses for the movement moves. Each pose is a function of
	time-in-pose that returns a rotation (and for Root, an offset) per joint.
	MovementAnimator blends these on top of the default Roblox animations.

	Joints (R6): Root (torso), Neck, LeftShoulder, RightShoulder, LeftHip, RightHip.

	Everything is in BODY space, in degrees, so you don't have to think about
	R6's rotated joint axes (the animator converts):
	  X: + swings an arm/leg FORWARD (90 = straight ahead, 180 = overhead).
	     On Root, + leans the torso BACK. On Neck, + tilts the head back.
	  Z: + rolls the torso so the head goes to the character's LEFT.
	     On arms/legs, + swings toward the character's RIGHT
	     (outward for right limbs, inward for left limbs).
	  Y: twist.

	Root pivots around the torso's center. Use `atHeight` to lower the
	whole body so the torso center sits that many studs above the floor.
]]

export type PoseContext = {
	-- Wall side for wall moves: 1 = wall on the right, -1 = left, 0 = facing it.
	side: number,
	-- Height of the torso center above the floor when standing (3 for R6).
	pivotHeight: number,
}

export type Pose = { [string]: CFrame }
export type PoseFunction = (t: number, ctx: PoseContext) -> Pose

local function rot(x: number, y: number, z: number): CFrame
	return CFrame.Angles(math.rad(x), math.rad(y), math.rad(z))
end

-- Lower the body so the torso center sits `height` studs above the floor.
local function atHeight(height: number, ctx: PoseContext): CFrame
	return CFrame.new(0, -math.max(0, ctx.pivotHeight - height), 0)
end

local Poses: { [string]: PoseFunction } = {}

-- Fast run cycle along the wall, body rolled away from it.
Poses.WallRun = function(t: number, ctx: PoseContext): Pose
	local s = math.sin(t * math.pi * 2 * 3.2)
	local lean = 25 * ctx.side
	return {
		Root = rot(-12, 0, lean),
		Neck = rot(8, 0, -lean * 0.5),
		LeftHip = rot(55 * s, 0, 0),
		RightHip = rot(-55 * s, 0, 0),
		-- Arms pump opposite the legs; the wall-side arm reaches toward it.
		LeftShoulder = rot(-50 * s, 0, if ctx.side < 0 then -40 else -8),
		RightShoulder = rot(50 * s, 0, if ctx.side > 0 then 40 else 8),
	}
end

-- Kick off the wall: legs tucked up, arms flung overhead, roll unwinding.
Poses.WallJump = function(t: number, ctx: PoseContext): Pose
	local unwind = math.max(0, 1 - t / 0.25)
	local lean = 25 * ctx.side * unwind
	return {
		Root = rot(-8, 0, lean),
		Neck = rot(20, 0, 0),
		LeftHip = rot(70, 0, -12),
		RightHip = rot(45, 0, 12),
		LeftShoulder = rot(155, 0, -30),
		RightShoulder = rot(155, 0, 30),
	}
end

-- Feet-first slide: leaning way back, legs out in front along the ground,
-- one hand trailing behind, the other up for balance.
Poses.Slide = function(t: number, ctx: PoseContext): Pose
	local wobble = math.sin(t * 30) * 1.5
	return {
		Root = atHeight(1.25, ctx) * rot(60, 0, 0),
		Neck = rot(-35 + wobble, 0, 0),
		RightHip = rot(28, 0, 4),
		LeftHip = rot(22, 0, -10),
		LeftShoulder = rot(-25, 0, -40),
		RightShoulder = rot(80, 0, 25),
	}
end

-- Superman dive: body pitched forward, arms reaching ahead, legs trailing.
Poses.Dive = function(t: number, _ctx: PoseContext): Pose
	local kick = math.sin(t * 18) * 8
	return {
		Root = rot(-75, 0, 0),
		Neck = rot(55, 0, 0),
		LeftShoulder = rot(170, 0, -6),
		RightShoulder = rot(170, 0, 6),
		LeftHip = rot(-5 + kick, 0, -6),
		RightHip = rot(-5 - kick, 0, 6),
	}
end

-- Belly slide after a dive lands: flat on the ground, arms still forward.
Poses.BellySlide = function(t: number, ctx: PoseContext): Pose
	local wobble = math.sin(t * 30) * 1.5
	return {
		Root = atHeight(0.7, ctx) * rot(-88, 0, 0),
		Neck = rot(65 + wobble, 0, 0),
		LeftShoulder = rot(165, 0, -15),
		RightShoulder = rot(165, 0, 15),
		LeftHip = rot(-2, 0, -8),
		RightHip = rot(-2, 0, 8),
	}
end

return Poses
