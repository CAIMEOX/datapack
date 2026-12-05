module

public import RsaLab.State
meta import Oria
meta import RsaLab.State

namespace RsaLab.Big
open Oria

public abbrev Buffer := Nbt.Access (Val Int32) Work (Array Int32)
@[expose] public def index (i : Nat) : Val Int32 := I32.lit (Int32.ofNat i)

@[expose] public def read (b : Buffer) (i : Nat) := Nbt.readI32 work (b.at (index i))
@[expose] public def put (b : Buffer) (i : Nat) (x : Val Int32) := (Nbt.set work (b.at (index i)) (.i32 x)).ignore

/-- Compare two statically addressed word sequences, most significant digit first. -/
@[expose] public def compareWith {g : Grade} (a b : Nat → Prog g Int32) : Nat → Prog g Int32
  | 0 => (Prog.pure (I32.lit 0)).weaken (Grade.pure_below _)
  | n + 1 => do
    let x ← a n
    let y ← b n
    if x > y then return 1
    if x < y then return -1
    compareWith a b n

/-- Compare two native little-endian buffers. -/
@[expose] public def compare (a b : Buffer) := compareWith (read a) (read b)

/-- Borrow is 0 or 1; each difference lies in [-radix, radix). -/
@[expose] public def subtractWith {g : Grade} (a b : Nat → Prog g Int32)
    (dst : Nat → Val Int32 → Prog g Unit) : Nat → Prog g Int32
  | 0 => (Prog.pure (I32.lit 0)).weaken (Grade.pure_below _)
  | n + 1 => do
    let carry ← subtractWith a b dst n
    let x ← a n
    let y ← b n
    let d := x - y - carry
    if d < 0 then
      dst n (d + 32768)
      return 1
    else
      dst n d
      return 0

/-- Subtract native word buffers, allowing the destination to alias either input. -/
@[expose] public def subtract (a b dst : Buffer) :=
  subtractWith (g := memory) (fun i => (read a i).weaken) (fun i => (read b i).weaken)
    (fun i x => (put dst i x).weaken)

/-- Shift a normalized buffer right by one bit, with a scalar carry passed downward. -/
public def half (b : Buffer) : Nat → Val Int32 → Prog memory Unit
  | 0, _ => (Prog.pure Val.unit).weaken
  | n + 1, carry => do
    let x ← read b n
    let q ← x / 2
    put b n (q + carry * 16384)
    half b n (x - q * 2)

/-- Remainder for a small divisor below 32768. Horner intermediates fit below 2^30. -/
public def smallRemainder (readWord : Nat → Prog memory Int32) (d : Val Int32) : Nat → Val Int32 → Prog memory Int32
  | 0, r => (Prog.pure r).weaken
  | n + 1, r => do
    let x ← readWord n
    let s := r * 32768 + x
    let residue ← s % d
    smallRemainder readWord d n residue

/-- Division by 65537 in radix 128 then 256 keeps every partial dividend below 2^25. -/
public def divideE (src dst : Buffer) : Nat → Val Int32 → Prog memory Int32
  | 0, r => (Prog.pure r).weaken
  | n + 1, r => do
    let x ← read src n
    let hi ← x / 256
    let lo := x - hi * 256
    let s := r * 128 + hi
    let qhi ← s / 65537
    let s' := (s - qhi * 65537) * 256 + lo
    let qlo ← s' / 65537
    put dst n (qhi * 256 + qlo)
    divideE src dst n (s' - qlo * 65537)

end RsaLab.Big
