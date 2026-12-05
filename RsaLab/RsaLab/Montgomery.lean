module

public import RsaLab.Big
meta import Oria
meta import RsaLab.Big

namespace RsaLab.Montgomery
open Oria

/-- Access a statically specialized word. Width-dependent kernels use Failure for an
out-of-domain host index; each supported specialization has an in-range index. -/
@[expose] public def get {n : Nat} (table : Score.Table .mutable n) (i : Nat) : Prog memory Int32 :=
  if h : i < n then (table.read ⟨i,h⟩).weaken else Prog.fail.weaken

/-- Store one statically specialized word from an active kernel. -/
@[expose] public def put {n : Nat} (table : Score.Table .mutable n) (i : Nat) (v : Val Int32) : Prog memory Unit :=
  if h : i < n then (table.write ⟨i,h⟩ v).weaken else Prog.fail.weaken

/-- Stage the active prefixes of the read-only operands once per product. -/
@[expose] public def stage : Nat → Prog memory Unit
  | 0 => (Prog.pure Val.unit).weaken
  | i+1 => do
    stage i
    let a ← Big.read Work.Nbt.a i
    put Words.a i a
    let n ← Big.read Work.Nbt.n i
    put Words.n i n

/-- Zero all carry and padding words before the first CIOS row. -/
@[expose] public def clear : Nat → Prog memory Unit
  | 0 => (Prog.pure Val.unit).weaken
  | i+1 => do
    clear i
    put Words.t i 0

/-- Publish the final carry words to the document used by comparison and public
result copying. Dynamic schoolbook multiplication owns this document in its own phase. -/
@[expose] public def flush : Nat → Prog memory Unit
  | 0 => (Prog.pure Val.unit).weaken
  | i+1 => do
    flush i
    let v ← get Words.t i
    Big.put Work.Nbt.t i v

/-- Establish the score representation before the row loop can suspend. -/
@[expose] public def beginProduct (width : Nat) : Prog memory Unit := do
  stage width
  let np ← Nbt.readI32 work Work.Nbt.np
  Words.np.write 0 np
  clear 20

/-- Accumulate one radix-scaled input limb into the active CIOS prefix. -/
@[expose] public def multiplyScan (bi : Val Int32) : Nat → Prog memory Int32
  | 0 => (Prog.pure (I32.lit 0)).weaken
  | j + 1 => do
    let carry ← multiplyScan bi j
    let a ← get Words.a j
    let t ← get Words.t j
    let s ← Limb.mac a bi t carry
    put Words.t j s.digit
    return s.carry

/-- Accumulate a modulus multiple, discarding the low digit and shifting the rest. -/
@[expose] public def reduceScan (m : Val Int32) : Nat → Prog memory Int32
  | 0 => (Prog.pure (I32.lit 0)).weaken
  | j + 1 => do
    let carry ← reduceScan m j
    let n ← get Words.n j
    let t ← get Words.t j
    let s ← Limb.mac n m t carry
    if j > 0 then put Words.t (j - 1) s.digit
    return s.carry

/-- Publish the first limbs of the carry buffer into the fixed result buffer. -/
@[expose] public def copyResult : Nat → Prog memory Unit
  | 0 => (Prog.pure Val.unit).weaken
  | n + 1 => do
    copyResult n
    let x ← Big.read Work.Nbt.t n
    Big.put Work.Nbt.r n x

/-- One integrated Montgomery multiplication and reduction row. -/
@[expose] public def row (width : Nat) (i : Val Int32) : Prog memory Unit := do
  let bi ← work.b[i]
  let carry ← multiplyScan bi width
  let high ← get Words.t width
  let s := high + carry
  let q ← s / 32768
  let digit ← s % 32768
  put Words.t width digit
  put Words.t (width + 1) q
  let low ← get Words.t 0
  let np ← Words.np.read 0
  let product := low * np
  let m ← product % 32768
  let carry ← reduceScan m width
  let high ← get Words.t width
  let s := high + carry
  let q ← s / 32768
  let digit ← s % 32768
  put Words.t (width - 1) digit
  let top ← get Words.t (width + 1)
  put Words.t width (top + q)
  put Words.t (width + 1) 0

/-- CIOS, following Koç/Acar/Kaliski (1996). Inputs a,b<n; n odd; np=-n[0]^-1 mod B.
The inner scan is generated once with static digit paths. Each row is a budget boundary. -/
@[expose] public def multiply (width : Nat) : Prog job Unit := do
  beginProduct width
  let rec rows (i : Val Int32) : Prog job Unit := do
    if i >= Big.index width then return Val.unit
    Task.checkpoint
    row width i
    rows (i + 1)
  rows 0
  flush 20
  let top ← Big.read Work.Nbt.t width
  let comparison ← Big.compare Work.Nbt.t Work.Nbt.n width
  if top > 0 || comparison >= 0 then
    Big.subtract Work.Nbt.t Work.Nbt.n Work.Nbt.t width
    Big.put Work.Nbt.t width 0
  copyResult 18
  let n ← output.multiplications
  output.multiplications := n + 1

@[mcfunction]
public def mul128 : Prog job Unit := multiply 9

@[mcfunction, expose]
public def mul256 : Prog job Unit := multiply 18

/-- Four Newton refinements invert an odd digit modulo 2^15. Reduction before the
second multiplication prevents an accidental 45-bit intermediate. -/
@[expose] public def newton (n : Val Int32) : Nat → Val Int32 → Prog .failure Int32
  | 0, x => (Prog.pure x).weaken
  | k + 1, x => do
    let product := n * x
    let low ← product % 32768
    let correction := 2 - low
    let product := x * correction
    let residue ← product % 32768
    newton n k residue

@[mcfunction, expose]
public def inverseDigit := show Prog _ Unit from do
  let n ← work.n[0]
  let x ← newton n 4 1
  Prog.ignore do work.np := 32768 - x

/-- Snapshot the active prefix of an NBT input into a statically indexed bank. -/
public def stagePrefix (src : Big.Buffer) (dst : Score.Table .mutable n) : Nat → Prog memory Unit
  | 0 => (Prog.pure Val.unit).weaken
  | i+1 => do
    stagePrefix src dst i
    let x ← Big.read src i
    put dst i x

private def doublingSeed : Nat → Prog memory Unit
  | 0 => (Prog.pure Val.unit).weaken
  | i+1 => do
    doublingSeed i
    put Words.r2 i (Big.index (if i == 0 then 1 else 0))

private def publishRadix (dst : Big.Buffer) : Nat → Prog memory Unit
  | 0 => (Nbt.set work dst (.literal zero)).ignore.weaken
  | i+1 => do
    publishRadix dst i
    let x ← get Words.r2 i
    Big.put dst i x

private def doubleScan : Nat → Prog memory Int32
  | 0 => (Prog.pure (I32.lit 0)).weaken
  | n + 1 => do
    let carry ← doubleScan n
    let x ← get Words.r2 n
    let s := x * 2 + carry
    let q ← s / 32768
    let digit ← s % 32768
    put Words.r2 n digit
    return q

/-- Compute R and R² with modular doubling once per modulus. The supported modulus
widths leave padding bits, so 2*n fits within the active digit count. -/
public def prepare (width : Nat) : Prog job Unit := do
  inverseDigit.call
  stagePrefix Work.Nbt.n Words.n width
  doublingSeed width
  let rec next (i : Val Int32) : Prog job Unit := do
    if i >= Big.index (30 * width) then return Val.unit
    Task.checkpoint
    doubleScan width
    let cmp ← Big.compareWith (get Words.r2) (get Words.n) width
    if cmp >= 0 then Big.subtractWith (get Words.r2) (get Words.n) (put Words.r2) width
    if i + 1 == Big.index (15 * width) then
      publishRadix Work.Nbt.oneR width
    next (i + 1)
  next 0
  publishRadix Work.Nbt.r2 width
  Big.subtract Work.Nbt.n Work.Nbt.oneR Work.Nbt.minusR width

@[mcfunction]
public def prepare128 : Prog job Unit := prepare 9

@[mcfunction]
public def prepare256 : Prog job Unit := prepare 18

end RsaLab.Montgomery
