# chase-game

A 1v1 Roblox tag game inspired by Ultimate Chicken Horse: one tagger, one runner,
players place props between rounds to change the map, then swap roles.

This repo currently holds the **movement prototype**.

## Movement

| Input | Where | What happens |
|---|---|---|
| WASD / stick | anywhere | Run at 20 studs/s |
| Space / A | ground | Normal jump |
| (automatic) | in the air after a jump, near a wall, while moving | Short wall run along the wall (~0.45 s) |
| Space / A | during the wall run (or 0.1 s after it ends) | Wall jump: kicks you away from the wall at 0.8x the height of a normal jump. Once per airtime. |
| E / X (gamepad) / on-screen button (mobile) | ground | Slide: burst to 44 studs/s (or your current speed if faster) that bleeds speed (friction + drag), carrying ~22 studs; below 10 studs/s you get back up and walk speed ramps back to 20 over 0.3 s. Jump to cancel. |
| E / X | air | Dive: 44 studs/s lunge with a small upward pop that slows in the air, then rolls into a slide that keeps its speed. Once per airtime. |

Wall run, wall jump and dive all reset when you land.

All tuning numbers are in `src/shared/MovementConfig.luau`.

The controller writes the current state to the character attributes `MoveState`
(`Default`, `WallRun`, `WallJump`, `Slide`, `Dive`) and `MoveVariant` (`Left`/`Right`/`Cling`
for wall moves, `Feet`/`Belly` for slides), so sound or tag logic can read it without
touching the movement code.

## Animations

The game uses **R6** characters. Animations are built in code, so there are no assets to
upload. Running, jumping and falling use Roblox's defaults, with two layers on top:

1. **Move poses** for wall run, wall jump, slide, dive and belly slide. Every joint is a
   spring that chases its pose, so poses overshoot a little and settle instead of
   snapping, and each pose eases in and out over the default animations. The poses react
   to motion:
   - The wall run's cadence and lean scale with speed.
   - The wall jump pops into a tuck, then opens out.
   - The dive's pitch follows its arc.
   - Both slides stay low while fast and rise as they slow down. The feet slide rises
     to a crouch; the belly slide becomes a push-up lunge. So the end of a slide flows
     into standing up.
2. **Body feel**, always on. The torso leans into acceleration and corners, and hard
   landings dip the body and spring back.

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
src/server/MovementReplication.server.luau      -> ServerScriptService.Server.MovementReplication (Script)
src/server/TestCourse.server.luau               -> ServerScriptService.Server.TestCourse (Script)
```

`TestCourse` builds a small sandbox (a long wall to wall-run on, a platform you can
only reach with a wall jump, a gap you need a dive to clear, a slide lane).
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
