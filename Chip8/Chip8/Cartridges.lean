module

public import Chip8.VM
import Lean.Data.Json
meta import Oria
meta import Oria.Datapack
meta import Chip8.VM

namespace Chip8.Cartridges
open Oria

private inductive Profile where
  | chip8 | chip48 | schip
  deriving Lean.FromJson

/-- CHIP-8 hex keys assigned to the first player's Minecraft actions. -/
public structure Keymap where
  forward? : Option Nat := none
  backward? : Option Nat := none
  left? : Option Nat := none
  right? : Option Nat := none
  jump? : Option Nat := none
  sprint? : Option Nat := none
  deriving Lean.FromJson, BEq

/-- Text colors for the two states of a pixel in the original framebuffer. -/
public structure Palette where
  foreground : String
  background : String
  deriving Lean.FromJson

private structure Cartridge where
  selection : Nat
  title : String
  profile : Profile
  -- An explicit empty mapping selects the keypad. Diagnostics can omit the mapping.
  keys? : Option Keymap := none
  palette? : Option Palette := none
  logicReset? : Option Bool := none
  vblank? : Option Bool := none
  bytes : Array Nat
  deriving Lean.FromJson

private structure Library where
  lowMemory : Array Nat
  cartridges : Array Cartridge
  deriving Lean.FromJson

private def bundled : Option Library :=
  ((Lean.Json.parse (include_str ".." / ".lake" / "roms" / "images.json")).bind Lean.fromJson?).toOption

private def library : Library := bundled.get (by native_decide)

/-- Stable action codes keep existing selections valid when the local library changes. -/
public def choices : Array (Nat × String) := library.cartridges.map fun c => (c.selection, c.title)

public def movementControls : Array (Nat × Keymap) :=
  library.cartridges.filterMap fun c => do
    let keys ← c.keys?
    if keys == {} then none else some (c.selection, keys)

public def palettes : Array (Nat × Palette) :=
  library.cartridges.filterMap fun c => c.palette?.map fun palette => (c.selection, palette)

/-- A cartridge with an empty keymap uses the latched keys from the hex panel. -/
public def usesKeypad (id : Val Int32) : Val Bool :=
  library.cartridges.foldl (init := Oria.Bool.lit false) fun found c =>
    if c.keys? == some {} then found || (id == I32.lit (Int32.ofNat c.selection)) else found

/-- Translate a saved selection to the current menu's display order. -/
@[mcfunction]
public def position (id : Val Int32) : Prog .pure Int32 := do
  library.cartridges.zipIdx.foldr (init := Prog.pure (I32.lit (-1))) fun (cart, i) rest =>
    show Prog .pure Int32 from do
      if id == I32.lit (Int32.ofNat cart.selection) then return I32.lit (Int32.ofNat i)
      else rest

/-- One pack-owned selection shared by the cabinet and its two seats. -/
public def current := Score.scalar "cartridge" 0

public def register : Datapack.Builder Unit := do
  Datapack.score current
  Datapack.json "credits" "cartridges" (Lean.Json.mkObj [
    ("sources", Lean.toJson (include_str ".." / "NOTICE.md")),
    ("Octo", Lean.toJson (include_str ".." / "assets" / "Octo-LICENSE.txt")),
    ("Timendus", Lean.toJson (include_str ".." / "assets" / "Timendus-LICENSE.txt"))])

private def boot (cart : Cartridge) : Prog VM.memory Unit :=
  let loaded := library.lowMemory ++ cart.bytes
  let ram := (loaded.map Int32.ofNat) ++ Array.replicate (4096 - loaded.size) 0
  let (shiftX, bulk, jumpX) : Int32 × Int32 × Int32 := match cart.profile with
    | .chip8 => (0, 1, 0)
    | .chip48 => (1, 2, 1)
    | .schip => (1, 0, 1)
  (show Prog _ Unit from do
    (Nbt.set VM.cpu VM.Image.Nbt.ram (.literal ram)).ignore
    VM.reset.call (I32.lit shiftX) (I32.lit bulk) (I32.lit jumpX)
      (I32.lit (if cart.logicReset?.getD false then 1 else 0))
      (I32.lit (if cart.vblank?.getD false then 1 else 0))).weaken

private def select (id : Val Int32) : Prog VM.memory Unit :=
  library.cartridges.foldr (init := Prog.fail.weaken) fun cart rest =>
    show Prog VM.memory Unit from do
      if id == I32.lit (Int32.ofNat cart.selection) then boot cart else rest

/-- Install an unmodified cartridge at guest address 0x200 and reset its CPU profile. -/
@[mcfunction]
public def load (id : Val Int32) := show Prog _ Unit from do
  select id
  current.write 0 id

end Chip8.Cartridges
