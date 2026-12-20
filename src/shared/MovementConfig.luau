--[[
	MovementConfig
	All of the tuning numbers for movement live here so you can tweak feel
	without touching the controller logic.

	Speeds are in studs/second, accelerations in studs/second^2, times in
	seconds, angles in degrees unless noted.

	Design rule: moves never CREATE speed on flat ground, they only keep it.
	Speed comes from running (up to SprintSpeed) and from the map (slopes,
	drops). Tech is how you keep and redirect that speed through obstacles;
	using it in the wrong place is slower than just running.

	How the model works, in one paragraph:
	Horizontal motion is a SPEED and a DIRECTION, tracked separately. Steering
	turns the direction at a limited rate. Holding a direction gets you to
	WalkSpeed quickly, then running straight keeps building to SprintSpeed.
	Anything above SprintSpeed is "overspeed" (from slides, dives, downhill):
	it drains slowly and carries through jumps, but plain landings cost some
	of it. Hard turns drop you back to WalkSpeed, so juking is always possible
	but costs your momentum.
]]

local MovementConfig = {
	-- Running -----------------------------------------------------------------
	WalkSpeed = 20,
	-- Time to reach WalkSpeed from standing, and to stop with no input.
	GroundAccelTime = 0.2,
	GroundDecelTime = 0.1,
	-- How fast your direction follows the stick on the ground (degrees/s).
	GroundTurnRate = 800,
	-- Asking for a direction more than this far from where you're going
	-- plants your feet and brakes (then you go the new way), instead of
	-- arcing around. This is what makes cuts and jukes crisp.
	ReverseAngle = 120,

	-- Sprint: keep running straight (full stick, gentle turns) and speed keeps
	-- building from WalkSpeed up to SprintSpeed over SprintBuildTime.
	SprintSpeed = 28,
	SprintBuildTime = 1.0,

	-- Momentum ------------------------------------------------------------------
	-- Overspeed (speed above SprintSpeed) drains at these rates.
	GroundOverspeedDecay = 10,
	AirOverspeedDecay = 3,
	-- Share of overspeed lost on a plain landing (landing into a slide or
	-- belly slide keeps it all). Stops jump chains from holding speed forever.
	LandingOverspeedLoss = 0.4,
	-- Turning faster than this (degrees/s) burns speed above WalkSpeed:
	-- gentle curves keep it, hard cuts lose it (sprint included).
	CutTurnRate = 170,
	-- Fraction of speed above WalkSpeed lost per radian turned beyond CutTurnRate.
	CutPenalty = 1.5,
	-- Hard cap on horizontal speed.
	MaxSpeed = 60,

	-- Air -------------------------------------------------------------------------
	-- Acceleration toward WalkSpeed while airborne and holding a direction
	-- (also the braking rate when you pull back).
	AirAccel = 60,
	AirTurnRate = 290,

	-- Slide (hold E on the ground) -----------------------------------------
	-- A slide keeps the speed you had; it never adds any on flat ground, and
	-- friction makes it slower than running there. Slopes are where it pays:
	-- sliding downhill gains speed. Hold E to keep sliding, release to stand.
	SlideMinSpeed = 16, -- can't start a slide slower than this
	SlideMinTime = 0.25, -- a tap still slides at least this long
	-- Minimum time from the end of one slide to the start of the next.
	SlideCooldown = 0.5,
	-- Speed loss per second: SlideFriction + SlideDrag * speed.
	SlideFriction = 8,
	SlideDrag = 0.25,
	-- The slide ends when you drop below this.
	SlideGetUpSpeed = 12,
	SlideTurnRate = 145,
	-- How strongly slopes speed up / slow down a slide (1 = full gravity).
	SlideSlopeAccel = 0.6,
	-- Camera drops by this much while sliding.
	SlideCameraDrop = 1.5,
	-- Holding E as you land turns the landing into a slide, keeping all your
	-- speed (a plain landing loses some), and converting part of the fall into
	-- forward speed: this share of how much faster you were falling than a
	-- normal jump lands. Normal jumps convert nothing, so this only pays off
	-- when dropping from height.
	SlideOnLandWhenHeld = true,
	SlideLandConversion = 0.35,

	-- Dive (E in the air) --------------------------------------------------------
	-- A dive adds a little speed and a small hop for crossing gaps, but you
	-- land in a belly slide that drains speed fast and then takes a moment to
	-- get up from. So it's for distance, never for flat-ground speed.
	DiveBoost = 8,
	DiveUpVelocity = 12,
	DiveTurnRate = 85,
	-- Dive speed above SprintSpeed drains at this rate in the air.
	DiveDecay = 4,
	DiveLandIntoSlide = true,
	-- Belly slide: harsher than a normal slide, then a recovery where you can
	-- only move at RecoverySpeedFactor * WalkSpeed.
	BellyFriction = 30,
	BellyDrag = 0.5,
	BellyGetUpSpeed = 12,
	BellyRecoveryTime = 0.3,
	RecoverySpeedFactor = 0.4,

	-- Speed treated as "very fast" by the camera and animations.
	FastSpeed = 44,

	-- Walls ---------------------------------------------------------------------
	-- There's no wall "state": in the air, being near a wall gives you a
	-- contact strength (0-1) from how close you are, how fast you're moving
	-- along it, and whether you're steering away. Strength cancels gravity
	-- and holds you to the wall; steering away or slowing down lets go.
	WallRequiresJump = true, -- walking off a ledge next to a wall does nothing
	WallDetectDistance = 3, -- from the root's center (the root is 2 wide)
	WallFullDistance = 1.6, -- full strength at or closer than this
	WallMaxNormalY = 0.3, -- steeper surfaces than this count as walls
	-- Speed along the wall needed to start getting strength / for full strength.
	WallMinAlongSpeed = 6,
	WallFullAlongSpeed = 14,
	-- Input pointing away from the wall (dot product, 0-1) between these
	-- values fades strength out; past the second you let go entirely.
	WallReleaseStart = 0.1,
	WallReleaseInput = 0.5,
	-- Each wall gives this much run time once it starts holding you;
	-- strength fades out over it.
	WallRunTime = 0.8,
	-- Share of gravity cancelled at full strength. Only applies once you're
	-- rising slower than WallMaxRiseSpeed, so walls never add jump height.
	WallGravityCancel = 0.9,
	WallMaxRiseSpeed = 6,
	-- How quickly falling speed is damped at full strength.
	WallFallDamping = 10,
	-- Pull toward the wall at full strength, to keep you on it.
	WallStick = 12,

	-- Wall jump -----------------------------------------------------------------
	-- Jump while near a wall (in the air). Each wall works once per airtime,
	-- so two facing walls let you climb by bouncing between them.
	WallJumpHeightRatio = 0.8, -- of a normal jump's height
	WallJumpPushOff = 16,
	-- Share of your speed along the wall that you keep.
	WallJumpAlongCarry = 0.8,
	-- Walls count as the same wall if they're the same part with normals
	-- closer than this (dot product).
	WallSameNormalDot = 0.9,

	-- Facing --------------------------------------------------------------------
	-- How fast the character's body turns toward where it's going.
	FacingTurnRate = 20,

	-- Internals -----------------------------------------------------------------
	-- Acceleration the velocity mover may use to enforce our velocity.
	MoverAcceleration = 4000,
	-- If the real velocity differs from what we asked for by more than this,
	-- something (a wall, a player, a prop) got in the way: adopt the real one.
	BlockTolerance = 6,
}

return MovementConfig
