module

public import Chip8.Cabinet
public import Oria.Datapack
meta import Oria
meta import Oria.Datapack
meta import Chip8.Cabinet

namespace Chip8
open Oria

/-- The vanilla two-seat CHIP-8 cabinet and its installed cartridge library. -/
@[datapack_spec]
public def game : Datapack.Spec := Datapack.build {
    ns := "chip8", description := "Oria CHIP-8 Arcade" } do
  VM.register
  Cartridges.register
  Cabinet.register

end Chip8
