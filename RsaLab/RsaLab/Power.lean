module

public import RsaLab.Montgomery
meta import Oria
meta import RsaLab.Montgomery

namespace RsaLab.Power
open Oria

private def mul (width : Nat) : Prog job Unit :=
  if width == 9 then Montgomery.mul128.call else Montgomery.mul256.call

private def square (width : Nat) : Prog job Unit := do
  (Nbt.copy work Work.Nbt.a work Work.Nbt.acc).ignore
  (Nbt.copy work Work.Nbt.b work Work.Nbt.acc).ignore
  mul width
  (Nbt.copy work Work.Nbt.acc work Work.Nbt.r).ignore

private def timesBase (width : Nat) : Prog job Unit := do
  (Nbt.copy work Work.Nbt.a work Work.Nbt.acc).ignore
  (Nbt.copy work Work.Nbt.b work Work.Nbt.power).ignore
  mul width
  (Nbt.copy work Work.Nbt.acc work Work.Nbt.r).ignore

private def enter (width : Nat) : Prog job Unit := do
  (Nbt.copy work Work.Nbt.a work Work.Nbt.base).ignore
  (Nbt.copy work Work.Nbt.b work Work.Nbt.r2).ignore
  mul width
  (Nbt.copy work Work.Nbt.power work Work.Nbt.r).ignore
  (Nbt.copy work Work.Nbt.acc work Work.Nbt.oneR).ignore

/-- Binary exponentiation in Montgomery space. Leading zero bits do not perform
modular squares. Private arithmetic is educational and variable-time. -/
public def binary (width : Nat) : Prog job Unit := do
  enter width
  let rec words (i started : Val Int32) : Prog job Unit := do
    if i < 0 then return Val.unit
    Task.checkpoint
    let e ← work.exp[i]
    let rec bits (v mask started : Val Int32) : Prog job Int32 := do
      if mask == 0 then return started
      Task.checkpoint
      let nextMask ← mask / 2
      if v >= mask then
        if started == 0 then (Nbt.copy work Work.Nbt.acc work Work.Nbt.power).ignore
        else
          square width
          timesBase width
        bits (v - mask) nextMask 1
      else
        if started != 0 then square width
        bits v nextMask started
    let next ← bits e 16384 started
    words (i - 1) next
  words (Big.index (width - 1)) 0
  (Nbt.copy work Work.Nbt.r work Work.Nbt.acc).ignore

@[mcfunction]
public def binary128 : Prog job Unit := binary 9

@[mcfunction]
public def binary256 : Prog job Unit := binary 18

/-- Leave Montgomery space by multiplying by the ordinary integer one. -/
public def finish (width : Nat) : Prog job Unit := do
  (Nbt.copy work Work.Nbt.a work Work.Nbt.acc).ignore
  (Nbt.set work Work.Nbt.b (.literal one)).ignore
  mul width

/-- Public exponent 65537 uses sixteen squares and one multiplication, plus two
representation conversions. It does not traverse a 256-bit exponent buffer. -/
@[mcfunction]
public def public256 : Prog job Unit := do
  enter 18
  (Nbt.copy work Work.Nbt.acc work Work.Nbt.power).ignore
  let rec squares (i : Val Int32) : Prog job Unit := do
    if i >= 16 then return Val.unit
    Task.checkpoint
    square 18
    squares (i + 1)
  squares 0
  timesBase 18
  finish 18

end RsaLab.Power
