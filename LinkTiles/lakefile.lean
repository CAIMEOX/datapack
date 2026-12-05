import Lake

open Lake DSL

package linkTiles

require oria from "../../oria"

lean_lib LinkTilesLogic where
  roots := #[]
  globs := #[.submodules `LinkTiles]

@[default_target]
lean_lib LinkTiles where
  roots := #[]
  globs := #[.one `LinkTiles]

lean_lib LinkTilesTests where
  roots := #[`LinkTilesTests.Fixtures]

lean_exe «link-tiles» where
  root := `Main
  supportInterpreter := true
lean_exe «link-tiles-test» where
  root := `tests.Artifact
  supportInterpreter := true
