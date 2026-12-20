--!strict
--[[
	MovementPoses
	Procedural R6 poses for the movement moves. MovementAnimator puts every
	joint on a spring that chases these targets, so poses overshoot and settle
	instead of snapping, and blends them over the default Roblox animations.

	Joints (R6): Root (torso), Neck, LeftShoulder, RightShoulder, LeftHip, RightHip.
	A pose maps joint -> Vector3 of angles in DEGREES, in BODY space (the
	animator converts to R6's rotated joint axes):
	  X: + swings an arm/leg FORWARD (90 = straight ahead, 180 = overhead).
	     On Root, + leans the torso BACK. On Neck, + tilts the head back.
	  Z: + rolls the torso so the head goes to the character's LEFT.
	     On arms/legs, + swings toward the character's RIGHT
	     (outward for right limbs, inward for left limbs).
	  Y: twist.
	The special key RootOffset is a body-space offset in studs for the whole
	body (used to drop slides to the floor; see `atHeight`).

	Each definition also sets how its springs behave:
	  frequency: how fast joints chase the pose (Hz). Higher = tighter.
	  damping:   1 = no overshoot, lower = bouncier follow-through.
	  blendIn / blendOut: seconds to fade the pose in over / out to the
	             default animations.
]]

export type PoseContext = {
	-- Wall side for wall moves: 1 = wall on the right, -1 = left, 0 = facing it.
	side: number,
	-- Height of the torso center above the floor when standing (3 for R6).
	pivotHeight: number,
	-- Horizontal speed, studs/s.
	speed: number,
	-- Vertical velocity, studs/s (+ = rising).
	verticalSpeed: number,
	-- Slides: 1 at full slide speed, falling to 0 as you slow to get-up speed.
	slideAmount: number,
}

export type Pose = { [string]: Vector3 }

export type PoseDefinition = {
	frequency: number,
	damping: number,
	blendIn: number,
	blendOut: number,
	evaluate: (t: number, ctx: PoseContext) -> Pose,
}

local function v(x: number, y: number, z: number): Vector3
	return Vector3.new(x, y, z)
end

-- RootOffset that puts the torso center `height` studs above the floor.
local function atHeight(height: number, ctx: PoseContext): Vector3
	return Vector3.new(0, -math.max(0, ctx.pivotHeight - height), 0)
end

local function smoothstep(edge0: number, edge1: number, x: number): number
	local t = math.clamp((x - edge0) / (edge1 - edge0), 0, 1)
	return t * t * (3 - 2 * t)
end

-- Blend two poses (t = 0 -> a, 1 -> b).
local function mix(a: Pose, b: Pose, t: number): Pose
	local out: Pose = {}
	for key, value in a do
		out[key] = value:Lerp(b[key] or Vector3.zero, t)
	end
	for key, value in b do
		if out[key] == nil then
			out[key] = Vector3.zero:Lerp(value, t)
		end
	end
	return out
end

local Poses: { [string]: PoseDefinition } = {}

-- Sprinting along the wall: body rolled away from it, cadence and lean scale
-- with speed, a little bounce on every step.
Poses.WallRun = {
	frequency = 12,
	damping = 0.7,
	blendIn = 0.1,
	blendOut = 0.22,
	evaluate = function(t: number, ctx: PoseContext): Pose
		local cadence = 3.4 * math.clamp(ctx.speed / 20, 0.8, 1.4)
		local phase = t * math.pi * 2 * cadence
		local s = math.sin(phase)
		local lean = ctx.side * (18 + 12 * math.clamp(ctx.speed / 28, 0, 1))
		return {
			Root = v(-14, 0, lean),
			RootOffset = v(0, 0.15 * math.abs(math.cos(phase)), 0),
			Neck = v(10, 0, -lean * 0.5),
			LeftHip = v(60 * s, 0, 0),
			RightHip = v(-60 * s, 0, 0),
			-- Arms pump opposite the legs; the wall-side arm reaches toward it.
			LeftShoulder = v(-55 * s, 0, if ctx.side < 0 then -45 else -10),
			RightShoulder = v(55 * s, 0, if ctx.side > 0 then 45 else 10),
		}
	end,
}

-- Kick off the wall: snap into a tuck, then open up into a falling pose.
-- Low damping gives it a springy pop.
local wallJumpTuck: Pose = {
	Root = v(-22, 0, 0),
	Neck = v(22, 0, 0),
	LeftHip = v(85, 0, -12),
	RightHip = v(55, 0, 12),
	LeftShoulder = v(160, 0, -30),
	RightShoulder = v(160, 0, 30),
}
local wallJumpOpen: Pose = {
	Root = v(6, 0, 0),
	Neck = v(5, 0, 0),
	LeftHip = v(20, 0, -14),
	RightHip = v(-15, 0, 14),
	LeftShoulder = v(95, 0, -65),
	RightShoulder = v(95, 0, 65),
}
Poses.WallJump = {
	frequency = 7,
	damping = 0.5,
	blendIn = 0.06,
	blendOut = 0.35,
	evaluate = function(t: number, ctx: PoseContext): Pose
		local pose = mix(wallJumpTuck, wallJumpOpen, smoothstep(0.08, 0.4, t))
		-- Roll away from the wall, unwinding as you leave it.
		local unwind = 1 - smoothstep(0, 0.3, t)
		pose.Root += v(0, 0, 28 * ctx.side * unwind)
		return pose
	end,
}

-- Feet-first slide. Low and leaning back at full speed; as speed bleeds off
-- the body rises, so the end of the slide flows into standing up.
local slideLow: Pose = {
	Root = v(62, 0, 0),
	Neck = v(-38, 0, 0),
	RightHip = v(28, 0, 4),
	LeftHip = v(20, 0, -12),
	LeftShoulder = v(-25, 0, -45),
	RightShoulder = v(85, 0, 25),
}
local slideRising: Pose = {
	Root = v(22, 0, 0),
	Neck = v(-12, 0, 0),
	RightHip = v(40, 0, 4),
	LeftHip = v(-12, 0, -6),
	LeftShoulder = v(-15, 0, -25),
	RightShoulder = v(45, 0, 15),
}
Poses.Slide = {
	frequency = 10,
	damping = 0.65,
	blendIn = 0.1,
	-- Short: getting up should be a quick pop, not a slow rise.
	blendOut = 0.12,
	evaluate = function(t: number, ctx: PoseContext): Pose
		-- Stay fully low until the last bit of speed, then start rising.
		local low = smoothstep(0, 0.2, ctx.slideAmount)
		local pose = mix(slideRising, slideLow, low)
		pose.RootOffset = atHeight(1.25, ctx):Lerp(atHeight(2.8, ctx), 1 - low)
		-- Ground chatter while fast.
		local chatter = math.sin(t * 34) * 2 * low
		pose.Neck += v(chatter, 0, 0)
		pose.RightHip += v(chatter, 0, 0)
		return pose
	end,
}

-- Superman dive: body pitch follows the arc (nose up while rising, nose down
-- while falling), arms reaching ahead, legs fluttering.
Poses.Dive = {
	frequency = 7,
	damping = 0.55,
	blendIn = 0.08,
	blendOut = 0.2,
	evaluate = function(t: number, ctx: PoseContext): Pose
		local arc = math.clamp(ctx.verticalSpeed * 0.4, -18, 15)
		local kick = math.sin(t * 16) * 10
		return {
			Root = v(-72 + arc, 0, 0),
			-- Keep looking where you're going.
			Neck = v(55 - arc * 0.5, 0, 0),
			LeftShoulder = v(170, 0, -6),
			RightShoulder = v(170, 0, 6),
			LeftHip = v(-6 + kick, 0, -6),
			RightHip = v(-6 - kick, 0, 6),
		}
	end,
}

-- Belly slide after a dive lands: flat on the ground with arms forward, then
-- as it slows the arms come back under the chest and push you up.
local bellyFlat: Pose = {
	Root = v(-88, 0, 0),
	Neck = v(65, 0, 0),
	LeftShoulder = v(165, 0, -15),
	RightShoulder = v(165, 0, 15),
	LeftHip = v(-2, 0, -8),
	RightHip = v(-2, 0, 8),
}
-- R6 has no knees, so "getting up" is a lunge: one leg steps forward under
-- the chest while the other trails behind.
local bellyPushUp: Pose = {
	Root = v(-45, 0, 0),
	Neck = v(35, 0, 0),
	LeftShoulder = v(70, 0, -10),
	RightShoulder = v(70, 0, 10),
	LeftHip = v(105, 0, -6),
	RightHip = v(-30, 0, 8),
}
Poses.BellySlide = {
	frequency = 10,
	damping = 0.6,
	blendIn = 0.1,
	blendOut = 0.15,
	evaluate = function(t: number, ctx: PoseContext): Pose
		local flat = smoothstep(0, 0.2, ctx.slideAmount)
		local pose = mix(bellyPushUp, bellyFlat, flat)
		pose.RootOffset = atHeight(0.7, ctx):Lerp(atHeight(1.9, ctx), 1 - flat)
		local chatter = math.sin(t * 34) * 2 * flat
		pose.Neck += v(chatter, 0, 0)
		return pose
	end,
}

return Poses
