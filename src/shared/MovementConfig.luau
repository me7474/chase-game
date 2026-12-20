--[[
	MovementConfig
	All of the tuning numbers for the movement prototype live here so you can
	tweak feel without touching the controller logic.

	Speeds are in studs/second, times are in seconds.
]]

local MovementConfig = {
	-- Base running ----------------------------------------------------------
	WalkSpeed = 20,

	-- Wall run ---------------------------------------------------------------
	-- Only start a wall run if the player actually jumped (walking off a ledge
	-- next to a wall won't trigger it).
	WallRunRequiresJump = true,
	-- How far from the center of the HumanoidRootPart we look for a wall.
	-- The root part is 2 studs wide, so 3 means "within ~2 studs of your side".
	WallDetectDistance = 3,
	-- Surfaces steeper than this count as walls (0 = perfectly vertical).
	WallMaxNormalY = 0.3,
	-- How long the "run along the wall" lasts.
	WallRunDuration = 0.45,
	-- Speed along the wall is your incoming speed, clamped to this range.
	WallRunMinSpeed = 14,
	WallRunMaxSpeed = 28,
	-- Vertical velocity during the wall run: starts slightly rising, ends
	-- slightly falling, so it reads as a short arc along the wall.
	WallRunStartUpVelocity = 6,
	WallRunEndUpVelocity = -8,
	-- Small push into the wall so you don't drift off it.
	WallRunStickVelocity = 1.5,

	-- Wall jump --------------------------------------------------------------
	-- Height of the wall jump relative to a normal jump. Height scales with
	-- velocity squared, so the launch velocity is sqrt(ratio) of a normal jump.
	WallJumpHeightRatio = 0.8,
	-- Horizontal kick away from the wall.
	WallJumpPushOff = 16,
	-- How much of the wall-run speed is kept along the wall when jumping off.
	WallJumpAlongCarry = 0.6,
	-- Briefly override air control after a wall jump so the push-off isn't
	-- instantly cancelled by the player holding toward the wall.
	WallJumpControlLockTime = 0.2,
	-- Grace window after a wall run ends (you slid off the end of the wall)
	-- where a jump press still counts as a wall jump.
	WallJumpGraceTime = 0.1,

	-- Slide (E on the ground) -----------------------------------------------
	-- Slides and dives lose speed every frame by:
	--   Friction        (a constant, studs/s per second)
	-- + Drag * speed    (so you bleed speed fastest right at the start)
	-- and you get back up once you drop below SlideGetUpSpeed.
	SlideStartSpeed = 44, -- minimum burst; faster incoming speed is kept
	SlideFriction = 14,
	SlideDrag = 1.0,
	SlideGetUpSpeed = 14,
	SlideCooldown = 0.35,
	-- How quickly the slide direction bends toward your movement input
	-- (0 = no steering).
	SlideSteerRate = 2.5,
	-- Camera drops by this much while sliding, to sell the "low" feel.
	SlideCameraDrop = 1.5,

	-- Getting back up --------------------------------------------------------
	-- After a slide ends, walk speed ramps from your slide speed back up to
	-- WalkSpeed over this long, instead of snapping straight to full speed.
	GetUpTime = 0.15,

	-- Dive (E in the air) ----------------------------------------------------
	DiveStartSpeed = 44, -- minimum burst; faster incoming speed is kept
	-- Air slowdown during the dive (same model as the slide, but gentler).
	DiveFriction = 8,
	DiveDrag = 0.6,
	-- Little upward pop when you start the dive.
	DiveUpVelocity = 14,
	-- When a dive lands, roll straight into a slide that keeps the dive's speed.
	DiveLandIntoSlide = true,

	-- Facing -----------------------------------------------------------------
	-- How fast the character turns to face its slide / dive / wall-run
	-- direction (higher = snappier; ~14 turns most of the way in 0.15 s).
	FacingTurnRate = 14,

	-- Internals --------------------------------------------------------------
	-- Acceleration (studs/s^2) the velocity mover is allowed to apply.
	-- Higher = snappier, lower = floatier.
	MoverAcceleration = 2000,
}

return MovementConfig
