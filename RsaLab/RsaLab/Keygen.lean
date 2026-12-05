module

public import RsaLab.Prime
meta import Oria
meta import RsaLab.Prime

namespace RsaLab.Keygen
open Oria

private def productScan (i bi : Val Int32) : Nat → Prog memory Int32
  | 0 => (Prog.pure (I32.lit 0)).weaken
  | n + 1 => do
    let carry ← productScan i bi n
    let a ← Big.read Work.Nbt.a n
    let position := i + Big.index n
    let t ← work.t[position]
    let s ← Limb.mac a bi t carry
    Prog.ignore do work.t[position] := s.digit
    return s.carry

private def copyLow (src dst : Big.Buffer) : Nat → Prog memory Unit
  | 0 => (Prog.pure Val.unit).weaken
  | n + 1 => do
    copyLow src dst n
    let x ← Big.read src n
    Big.put dst n x

@[mcfunction]
private def product : Prog job Unit := do
  (Nbt.set work Work.Nbt.t (.literal (Array.replicate 20 (0 : Int32)))).ignore
  let rec next (i : Val Int32) : Prog job Unit := do
    if i >= 9 then return Val.unit
    Task.checkpoint
    let b ← work.b[i]
    let carry ← productScan i b 9
    Prog.ignore do work.t[i + 9] := carry
    next (i + 1)
  next 0
  copyLow Work.Nbt.t Work.Nbt.product 18

/-- Multiplication modulo 65537 using two bytes and 2^16=-1. Every intermediate
fits in signed I32, including the two special representatives equal to 65536. -/
@[expose] public def multiplyE (a b : Val Int32) := show Prog _ Int32 from do
  if a == 65536 then
    if b == 0 then return 0 else return 65537 - b
  if b == 65536 then
    if a == 0 then return 0 else return 65537 - a
  let ah ← a / 256
  let bh ← b / 256
  let al := a - ah * 256
  let bl := b - bh * 256
  let s := al * bl + 256 * (al * bh + ah * bl) - ah * bh
  let residue ← s % 65537
  return residue

/-- The two-argument key inversion loop. Round i squares the accumulator and multiplies
by the fixed input word in the field of residues modulo 65537. -/
@[expose] public def inverseRounds (s : Val Int32) : Val Int32 → Val Int32 → Prog job Int32 :=
  Prog.fix fun next i r => do
    if i >= 15 then return r
    else
      Task.checkpoint
      let r ← multiplyE r r
      let r ← multiplyE r s
      next (i + 1) r

@[mcfunction]
private def inverseE (s : Val Int32) : Prog job Int32 := do
  if s == 0 then Prog.fail
  let r ← inverseRounds s 0 s
  let check ← multiplyE r s
  if check != 1 then Prog.fail
  return r

private def scale (k : Val Int32) : Nat → Prog memory Int32
  | 0 => (Prog.pure (I32.lit 1)).weaken
  | n + 1 => do
    let carry ← scale k n
    let x ← Big.read Work.Nbt.product n
    let s := x * k + carry
    let q ← s / 32768
    Big.put Work.Nbt.wide n (s - q * 32768)
    return q

/-- Construct d=(1+k*phi)/65537 with k=-phi^-1 mod 65537. The public key is
published only after all components have been constructed successfully. -/
@[mcfunction]
public def generate : Prog job Unit := do
  let seed ← work.inbox.seed
  if seed <= 0 || seed >= 2147483647 then Prog.fail
  Words.seed.write 0 seed
  Prime.search.call
  (Nbt.copy work Work.Nbt.p work Work.Nbt.candidate).ignore
  let rec other : Val Int32 → Prog job Unit := fun tries => do
    if tries >= 32 then Prog.fail
    Task.checkpoint
    Prime.search.call
    let cmp ← Big.compare Work.Nbt.p Work.Nbt.candidate 9
    if cmp != 0 then return Val.unit
    other (tries + 1)
  other 0
  (Nbt.copy work Work.Nbt.q work Work.Nbt.candidate).ignore
  (Nbt.copy work (Work.Nbt.savedKey.then Key.Nbt.p) work Work.Nbt.p).ignore
  (Nbt.copy work (Work.Nbt.savedKey.then Key.Nbt.q) work Work.Nbt.q).ignore
  (Nbt.copy work Work.Nbt.a work Work.Nbt.p).ignore
  (Nbt.copy work Work.Nbt.b work Work.Nbt.q).ignore
  product.call
  (Nbt.copy work (Work.Nbt.savedKey.then Key.Nbt.n) work Work.Nbt.product).ignore
  (Nbt.set work Work.Nbt.base (.literal one)).ignore
  Big.subtract Work.Nbt.p Work.Nbt.base Work.Nbt.a 9
  Big.subtract Work.Nbt.q Work.Nbt.base Work.Nbt.b 9
  product.call
  let remainder ← Big.divideE Work.Nbt.product Work.Nbt.wide 18 0
  let inv ← inverseE.call remainder
  let k := 65537 - inv
  let top ← scale k 18
  Big.put Work.Nbt.wide 18 top
  (Nbt.set work Work.Nbt.a (.literal (Array.replicate 19 (0 : Int32)))).ignore
  let remainder ← Big.divideE Work.Nbt.wide Work.Nbt.a 19 0
  let top ← work.a[18]
  if remainder != 0 || top != 0 then Prog.fail
  copyLow Work.Nbt.a (Work.Nbt.savedKey.then Key.Nbt.d) 18
  Prog.ignore do work.savedKey.ready := 1
  (Nbt.copy key Nbt.Access.root work Work.Nbt.savedKey).ignore

end RsaLab.Keygen
