module

import LinkTiles
import Oria.Datapack.Export

public def main (args : List String) : IO Unit := do
  match args with
  | [directory] => (← Oria.Datapack.compileModule `LinkTiles LinkTiles.game).writeTo directory
  | _ => throw (.userError "usage: lake exe link-tiles <empty-directory>")
