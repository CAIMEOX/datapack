import Lake
open Lake DSL

package nca

require oria from "../../oria"

input_file weights where
  path := "assets/weights.json"

@[default_target]
lean_lib Nca where
  needs := #[weights]
