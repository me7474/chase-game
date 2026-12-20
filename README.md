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
| Space / A | during the wall run (or 0.1 s after it ends) | Wall jump: kicks you away from the wall at 2/3 the height of a normal jump. Once per airtime. |
| E / X (gamepad) / on-screen button (mobile) | ground | Slide: burst to 34 studs/s that eases back to 20. Jump to cancel. |
| E / X | air | Dive: forward lunge with a small upward pop, rolls into a slide on landing. Once per airtime. |

Wall run, wall jump and dive all reset when you land.

All tuning numbers are in `src/shared/MovementConfig.luau`.

The controller writes the current state to the character attribute `MoveState`
(`Default`, `WallRun`, `WallJump`, `Slide`, `Dive`), so animation, sound or tag
logic can read it without touching the movement code.

## Layout

```
src/shared/MovementConfig.luau                  -> ReplicatedStorage.Shared.MovementConfig (ModuleScript)
src/character/MovementController.client.luau    -> StarterPlayer.StarterCharacterScripts.MovementController (LocalScript)
src/server/TestCourse.server.luau               -> ServerScriptService.Server.TestCourse (Script)
```

`TestCourse` builds a small sandbox (a long wall to wall-run on, a platform you can
only reach with a wall jump, a gap you need a dive to clear, a slide lane).
Delete it when you have a real map.

## Getting it into Studio

**With Rojo:** install [Rojo](https://rojo.space), run `rojo serve` in this folder, and
connect from the Rojo Studio plugin.

**Without Rojo:** recreate the three scripts by hand in the places listed above
(make a Folder named `Shared` in ReplicatedStorage for the config) and paste in the
file contents.
