module

public import RsaLab.Power
public import RsaLab.Random
meta import Oria
meta import RsaLab.Power
meta import RsaLab.Random

namespace RsaLab.Prime
open Oria

private def divisors : List Nat :=
  [3,5,7,11,13,17,19,23,29,31,37,41,43,47,53,59,61,67,71,73,79,83,89,97,
   101,103,107,109,113,127,131,137,139,149,151,157,163,167,173,179,181,191,193,197,199,211,223,227,229,233,239,241,251]

private def sieve : List Nat → Prog job Bool
  | [] => (Prog.pure (Bool.lit true)).weaken
  | p :: ps => do
    Task.checkpoint
    let r ← Big.smallRemainder (Montgomery.get Words.candidate) (Big.index p) 9 0
    if r == 0 then return Bool.lit false
    sieve ps

@[mcfunction]
private def factor : Prog job Unit := do
  (Nbt.set work Work.Nbt.a (.literal one)).ignore
  Big.subtract Work.Nbt.n Work.Nbt.a Work.Nbt.nm1 9
  (Nbt.copy work Work.Nbt.exp work Work.Nbt.nm1).ignore
  let rec next (s : Val Int32) : Prog job Int32 := do
    Task.checkpoint
    let x ← work.exp[0]
    let q ← x / 2
    if x != q * 2 then return s
    Big.half Work.Nbt.exp 9 0
    next (s + 1)
  let s ← next 0
  Words.factors.write 0 s

private def witness (base : Nat) : Prog job Bool := do
  Task.checkpoint
  let rounds ← output.rounds
  output.rounds := rounds + 1
  (Nbt.set work Work.Nbt.base (.literal (#[Int32.ofNat base] ++ Array.replicate 17 (0 : Int32)))).ignore
  Power.binary128.call
  let one ← Big.compare Work.Nbt.acc Work.Nbt.oneR 9
  let minus ← Big.compare Work.Nbt.acc Work.Nbt.minusR 9
  if one == 0 || minus == 0 then return Bool.lit true
  let count ← Words.factors.read 0
  let rec squares (j : Val Int32) : Prog job Bool := do
    if j >= count then return Bool.lit false
    Task.checkpoint
    (Nbt.copy work Work.Nbt.a work Work.Nbt.acc).ignore
    (Nbt.copy work Work.Nbt.b work Work.Nbt.acc).ignore
    Montgomery.mul128.call
    (Nbt.copy work Work.Nbt.acc work Work.Nbt.r).ignore
    let minus ← Big.compare Work.Nbt.acc Work.Nbt.minusR 9
    if minus == 0 then return Bool.lit true
    let one ← Big.compare Work.Nbt.acc Work.Nbt.oneR 9
    if one == 0 then return Bool.lit false
    squares (j + 1)
  squares 1

private def witnesses : List Nat → Prog job Bool
  | [] => (Prog.pure (Bool.lit true)).weaken
  | a :: rest => do
    let ok ← witness a
    if !ok then return Bool.lit false
    witnesses rest

/-- Small-prime rejection followed by eight strong probable-prime tests with fixed
teaching bases. This is not a primality certificate or a production keygen policy. -/
@[mcfunction]
public def probable : Prog job Bool := do
  Montgomery.stagePrefix Work.Nbt.candidate Words.candidate 9
  let passed ← sieve divisors
  if !passed then return Bool.lit false
  let r ← Big.divideE Work.Nbt.candidate Work.Nbt.wide 9 0
  if r == 1 then return Bool.lit false
  (Nbt.copy work Work.Nbt.n work Work.Nbt.candidate).ignore
  Montgomery.prepare128.call
  factor.call
  witnesses [2,3,5,7,11,13,17,19]

/-- Generate a 128-bit odd candidate with its top two bits set. Two accepted factors
therefore produce an exactly 256-bit modulus. All digits stay below radix. -/
@[mcfunction]
public def generate : Prog job Unit := do
  (Nbt.set work Work.Nbt.candidate (.literal zero)).ignore
  let rec next (i : Val Int32) : Prog job Unit := do
    if i >= 9 then return Val.unit
    Task.checkpoint
    let x ← Random.digit.call
    let digit ← (show Prog .failure Int32 from do
      if i == 0 then
        let q ← x / 2
        return q * 2 + 1
      if i == 8 then
        let q ← x / 64
        return 192 + x - q * 64
      return x)
    Prog.ignore do work.candidate[i] := digit
    next (i + 1)
  next 0

@[mcfunction]
public def search : Prog job Unit := do
  let rec attempt (i : Val Int32) : Prog job Unit := do
    if i >= 4096 then Prog.fail
    Task.checkpoint
    let n ← output.candidates
    output.candidates := n + 1
    generate.call
    let ok ← probable.call
    if ok then return Val.unit
    attempt (i + 1)
  attempt 0

end RsaLab.Prime
