module

public import RsaLab.Limb
public import Oria.Language.ScoreGlobal
meta import Oria

namespace RsaLab
open Oria

public def zero : Array Int32 := Array.replicate 18 0
public def one : Array Int32 := #[1] ++ Array.replicate 17 0

/-- ASCII byte count and consecutive RSA representatives, in message order. -/
public structure Ciphertext where
  length : Int32 := 0
  blocks : Array (Array Int32) := #[]
  deriving Nbt.Repr

/-- Public input mailbox. Numbers use exactly eighteen little-endian radix-32768 digits. -/
public structure Input where
  modulus : Array Int32 := zero
  left : Array Int32 := zero
  right : Array Int32 := zero
  exponent : Array Int32 := zero
  message : Array Int32 := zero
  text : String := ""
  ciphertext : Ciphertext := {}
  seed : Int32 := 1
  deriving Nbt.Repr

public structure Key where
  n : Array Int32 := zero
  p : Array Int32 := zero
  q : Array Int32 := zero
  d : Array Int32 := zero
  ready : Int32 := 0
  deriving Nbt.Repr

public structure Output where
  value : Array Int32 := zero
  text : String := ""
  ciphertext : Ciphertext := {}
  status : Int32 := 0
  candidates : Int32 := 0
  rounds : Int32 := 0
  multiplications : Int32 := 0
  deriving Nbt.Repr

/-- Private single-job workspace; static field/inner-loop paths avoid pointer macros. -/
public structure Work where
  inbox : Input := {}
  savedKey : Key := {}
  n : Array Int32 := zero
  a : Array Int32 := zero
  b : Array Int32 := zero
  t : Array Int32 := Array.replicate 20 0
  r : Array Int32 := zero
  r2 : Array Int32 := zero
  oneR : Array Int32 := zero
  minusR : Array Int32 := zero
  base : Array Int32 := zero
  power : Array Int32 := zero
  acc : Array Int32 := zero
  exp : Array Int32 := zero
  nm1 : Array Int32 := zero
  candidate : Array Int32 := zero
  p : Array Int32 := zero
  q : Array Int32 := zero
  product : Array Int32 := zero
  wide : Array Int32 := Array.replicate 19 0
  np : Int32 := 0
  seed : Int32 := 1
  factors : Int32 := 0
  deriving Nbt.Repr

public def input : Nbt.Global Input := Nbt.Global.init "state" (.key "input") {}
public def key : Nbt.Global Key := Nbt.Global.init "state" (.key "key") {}
@[expose] public def output : Nbt.Global Output := Nbt.Global.init "state" (.key "output") {}

@[expose] public def work : Nbt.Global Work := Nbt.Global.init "scratch" (.key "work") {}

namespace Words

/-- Multiplicand snapshot of the active CIOS product. -/
@[expose] public def a := Score.table "left" (Vector.replicate 18 (0 : Int32))
/-- Modulus snapshot reused by every integrated reduction row. -/
@[expose] public def n := Score.table "modulus" (Vector.replicate 18 (0 : Int32))
/-- Accumulator and its two high carry positions. -/
@[expose] public def t := Score.table "carry" (Vector.replicate 20 (0 : Int32))
/-- Precomputed low-word inverse for the current product. -/
@[expose] public def np := Score.scalar "inverse" 0
/-- Live Schrage generator state within a prime-search job. -/
@[expose] public def seed := Score.scalar "seed" 1
/-- Two-adic valuation shared by the witnesses for one candidate. -/
@[expose] public def factors := Score.scalar "factors" 0

/-- Working value for modular doubling during Montgomery preparation. -/
@[expose] public def r2 := Score.table "doubling" (Vector.replicate 18 (0 : Int32))
/-- The nine read-only candidate digits scanned by the small-prime sieve. -/
@[expose] public def candidate := Score.table "sieve" (Vector.replicate 9 (0 : Int32))

/-- Score banks owned by the single active job, with their physical widths. This
inventory drives both data-pack registration and the checkpoint frame. -/
@[expose] public def tables : List ((n : Nat) × Score.Table .mutable n) :=
  [⟨_, a⟩, ⟨_, n⟩, ⟨_, t⟩, ⟨_, np⟩, ⟨_, seed⟩, ⟨_, factors⟩, ⟨_, r2⟩, ⟨_, candidate⟩]

end Words

@[expose] public def memory : Grade :=
  ⟨Req.none, Eff.memoryRead ||| Eff.memoryWrite ||| Eff.scoreboardRead ||| Eff.scoreboardWrite ||| Eff.failure⟩
@[expose] public def job : Grade := memory.seq .suspension

end RsaLab
