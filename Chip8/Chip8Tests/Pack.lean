module

import Chip8
public import Oria.Datapack
meta import Oria
meta import Oria.Datapack
meta import Chip8

namespace Chip8Tests
open Oria Oria.Std

@[mcfunction]
private def load := show Prog _ Unit from do
  let id ← Scoreboard.get (.named "#diagnostic") "chip8.test"
  Chip8.Cartridges.load.call id

/-- The playable pack with single-step controls for the native reference harness. -/
@[datapack_spec]
public def pack : Datapack.Spec := (do
  Datapack.entry "diagnostic/load" load.ref
  Datapack.entry "diagnostic/step" Chip8.VM.step.ref
  Datapack.entry "diagnostic/clock" Chip8.VM.clock60.ref
  Datapack.entry "diagnostic/sample" Chip8.VM.sampleKeys.ref : Datapack.Builder Unit).run Chip8.game |>.2

end Chip8Tests
