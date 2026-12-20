# chase-game

A 1v1 Roblox tag game inspired by Ultimate Chicken Horse: one tagger, one runner,
players place props between rounds to change the map, then swap roles.

This repo currently holds the **movement prototype**.

## Movement

Movement is one continuous model rather than separate modes. Your horizontal motion is a
**speed** and a **direction**, tracked separately:

- **Running:** you reach 20 studs/s in about 0.2 s, then running straight keeps building
  to a 28 studs/s sprint over the next second. You stop in about 0.1 s. Your direction
  follows the stick quickly; asking for a big change (more than 120°) plants your feet,
  brakes and goes the new way.
- **Momentum:** anything above sprint speed is overspeed. It comes from slopes and drops
  (moves keep speed but don't create it on flat ground), carries through jumps, and drains slowly. A plain landing costs 40% of it;
  landing into a slide keeps it. Gentle curves keep your speed; hard cuts drop you back
  to 20, sprint included. You can always juke, but it costs your momentum.

| Input | Where | What happens |
|---|---|---|
| WASD / stick | anywhere | Run (see above). In the air you steer more slowly and keep your speed. |
| Space / A | ground | Normal jump. Jumping out of a slide keeps the slide's speed. |
| (automatic) | in the air after a jump, near a wall | Wall contact. The closer you are and the faster you move along the wall, the more it holds you up and keeps you on it. Steer away or slow down and you peel off. Each wall holds you for up to 0.8 s. |
| Space / A | in the air, near a wall | Wall jump: kicks you away at 0.8x a normal jump's height, keeping most of your speed along the wall. Each wall works once per airtime, so two facing walls let you climb. |
| Hold E / X (gamepad) / on-screen button (mobile) | ground | Slide: keeps the speed you had (needs at least 16 studs/s) and never adds any on flat ground, where friction makes it slower than running. Slopes speed it up. Release to stand; ends below 12 studs/s. 0.5 s cooldown. |
| E / X | air | Dive: +8 studs/s toward the stick and a small hop, for crossing gaps. Lands in a belly slide that drains speed fast, then a 0.3 s slow get-up, so it never pays off on flat ground. Once per airtime. |
| Hold E | landing | Land straight into a slide: keeps all your speed (a plain landing loses some), and turns part of a drop bigger than a normal jump into forward speed. |

All tuning numbers are in `src/shared/MovementConfig.luau`, with notes on what each one does.

The controller writes its state to character attributes that sound or tag logic can read:
- `MoveState`: `Default`, `WallRun`, `WallJump`, `Slide` or `Dive`.
- `MoveVariant`: `Left`/`Right`/`Cling` for wall moves, `Feet`/`Belly` for slides.
- `WallAmount`: wall contact strength, from 0 to 1.

## Camera and effects

- The field of view widens as you go faster than run speed.
- The camera tilts slightly during wall runs.
- Hard landings dip the camera and spring it back.
- A speed trail shows above run speed, dust kicks up while sliding and on hard landings,
  and the wall scuffs while you wall run.

These use only built-in textures, so there's nothing to upload. The numbers are constants
at the top of `src/player/MovementCamera.client.luau` and
`src/player/MovementEffects.client.luau`.

## Animations

The game uses **R6** characters. Animations are built in code, so there are no assets to
upload. Running, jumping and falling use Roblox's defaults, with two layers on top:

1. **Move poses** for wall run, wall jump, slide, dive and belly slide. Every joint is a
   spring that chases its pose, so poses overshoot a little and settle instead of
   snapping, and each pose eases in and out over the default animations. The poses react
   to motion:
   - The wall run's cadence and lean scale with speed, and on your own character its
     strength follows how hard the wall is holding you.
   - The wall jump pops into a tuck, then opens out.
   - The dive's pitch follows its arc.
   - Both slides stay low until the very end, then pop up quickly (the belly slide
     through a short lunge).
2. **Body feel**, always on. The torso leans slightly forward when running and speeding
   up, a bit more above run speed, and hard landings dip the body and spring back.

The character also turns smoothly to face a slide, dive or wall run instead of snapping.

![Pose keyframes](docs/poses.png)

- Pose shapes and spring settings (`frequency`, `damping`, `blendIn`, `blendOut`) are in
  `src/shared/MovementPoses.luau`. The header explains the angle conventions.
- The body-feel numbers (lean strength, landing dip) are the constants at the top of
  `src/player/MovementAnimator.client.luau`.
- Other players' states reach you through the `ReplicatedStorage.MovementState`
  RemoteEvent and `src/server/MovementReplication.server.luau`.

## Layout

```
src/shared/MovementConfig.luau                  -> ReplicatedStorage.Shared.MovementConfig (ModuleScript)
src/shared/MovementPoses.luau                   -> ReplicatedStorage.Shared.MovementPoses (ModuleScript)
(project file)                                  -> ReplicatedStorage.MovementState (RemoteEvent)
src/character/MovementController.client.luau    -> StarterPlayer.StarterCharacterScripts.MovementController (LocalScript)
src/player/MovementAnimator.client.luau         -> StarterPlayer.StarterPlayerScripts.MovementAnimator (LocalScript)
src/player/MovementCamera.client.luau           -> StarterPlayer.StarterPlayerScripts.MovementCamera (LocalScript)
src/player/MovementEffects.client.luau          -> StarterPlayer.StarterPlayerScripts.MovementEffects (LocalScript)
src/server/MovementReplication.server.luau      -> ServerScriptService.Server.MovementReplication (Script)
src/server/TestCourse.server.luau               -> ServerScriptService.Server.TestCourse (Script)
```

`TestCourse` builds a small sandbox (it has no floor of its own, so use a place with a
baseplate): a long wall to wall-run on, a platform you can
only reach with a wall jump, a gap you need a dive to clear, a slide lane, a ramp to
slide down, and two facing walls to climb between.
Delete it when you have a real map.

## Getting it into Studio (Rojo)

The project file is `default.project.json`, pinned to **Rojo 7.8.1**.

1. **Install Rojo** (once). Pick one:
   - [Rokit](https://github.com/rojo-rbx/rokit) (recommended): run `rokit install` in this folder.
   - [Aftman](https://github.com/LPGhatguy/aftman): run `aftman install` in this folder.
   - Or download Rojo 7.8.1 from the [releases page](https://github.com/rojo-rbx/rojo/releases/tag/v7.8.1) and put it on your PATH.
   - Or use the VS Code "Rojo" extension, which installs and starts it for you.
2. **Install the Studio plugin** (once): run `rojo plugin install`, or get "Rojo" from the
   Creator Store. Restart Studio afterwards.
3. **Serve:** in this folder, run `rojo serve`. It listens on `localhost:34872`.
4. **Connect:** open a place in Studio (the Baseplate template is fine), open the Rojo
   plugin from the Plugins tab, and click **Connect**. The scripts appear in
   ReplicatedStorage, ServerScriptService and StarterCharacterScripts.
5. Press **Play**. Edits you save in `src/` sync into Studio live.

To get a place file without a live sync, run `rojo build -o chase-game.rbxlx` and open
the result in Studio.

**Without Rojo:** recreate the scripts by hand in the places listed above (make a
Folder named `Shared` and a RemoteEvent named `MovementState` in ReplicatedStorage) and
paste in the file contents.
