module

import LinkTilesTests.Fixtures
import Oria.Datapack.Export

private def fixture (stack := false) : IO Oria.Datapack.Artifact := do
  let base := LinkTilesTests.specimen
  let spec := if stack then {base with settings := {base.settings with registerBudget := 6}} else base
  Oria.Datapack.compileModule `LinkTilesTests.Fixtures spec

public def main (args : List String) : IO Unit := do
  match args with
  | [directory] => (← fixture).writeTo directory
  | [directory, "playable"] => (← Oria.Datapack.compileModule `LinkTiles LinkTiles.game).writeTo directory
  | [directory, "stack"] => (← fixture true).writeTo directory
  | [] =>
    let playable ← Oria.Datapack.compileModule `LinkTiles LinkTiles.game
    for artifact in [playable, ← fixture] do
      for path in ["data/link_tiles/function/new.mcfunction",
          "data/link_tiles/function/hint.mcfunction", "data/link_tiles/function/replay.mcfunction"] do
        unless artifact.files.any (·.path.toString == path) do
          throw (.userError s!"missing game artifact: {path}")
      IO.FS.withTempDir fun dir => do
        artifact.writeTo (dir / "pack")
        unless (← IO.FS.readFile (dir / "pack" / "data" / "link_tiles" / "advancement" / "click.json")) ==
            LinkTiles.Input.advancement.pretty 120 ++ "\n" do
          throw (.userError "missing click event resource")
  | _ => throw (.userError "usage: lake exe link-tiles-test [directory [playable|stack]]")
