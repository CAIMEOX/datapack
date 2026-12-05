module

public import RsaLab.Montgomery
public import RsaLab.Power
public import RsaLab.Keygen
meta import Oria
meta import RsaLab.Montgomery
meta import RsaLab.Power
meta import RsaLab.Keygen

namespace RsaLab.Jobs
open Oria

public def reset := show Prog _ Unit from do
  (Nbt.set work Nbt.Access.root (.literal ({} : Work))).ignore
  (Nbt.copy work Work.Nbt.inbox input Nbt.Access.root).ignore
  (Nbt.copy work Work.Nbt.savedKey key Nbt.Access.root).ignore
  Prog.ignore do output.status := 1
  Prog.ignore do output.multiplications := 0
  Prog.ignore do output.candidates := 0
  Prog.ignore do output.rounds := 0

public def loadDigits (path dst : Big.Buffer) : Prog job Unit := do
  let n ← Nbt.length work path
  if n != 18 then Prog.fail
  let rec next (i : Val Int32) : Prog job Unit := do
    if i >= 18 then return Val.unit
    Task.checkpoint
    let x ← Nbt.readI32 work (path.at i)
    if x < 0 || x >= 32768 then Prog.fail
    if i == 17 && x > 1 then Prog.fail
    (Nbt.set work (dst.at i) (.i32 x)).ignore
    next (i + 1)
  next 0

private def load (src : Nbt.Access (Val Int32) Input (Array Int32)) (dst : Big.Buffer) :=
  loadDigits (Work.Nbt.inbox.then src) dst

public def modulus : Prog job Unit := do
  load Input.Nbt.modulus Work.Nbt.n
  let low ← work.n[0]
  let q ← low / 2
  if low == q * 2 then Prog.fail
  (Nbt.set work Work.Nbt.a (.literal one)).ignore
  let cmp ← Big.compare Work.Nbt.n Work.Nbt.a 18
  if cmp <= 0 then Prog.fail

public def publish := show Prog _ Unit from do
  (Nbt.copy output Output.Nbt.value work Work.Nbt.r).ignore
  Prog.ignore do output.status := 2

@[mcfunction]
public def montgomery := show Prog _ Unit from do
  reset
  try
    modulus
    load Input.Nbt.left Work.Nbt.a
    load Input.Nbt.right Work.Nbt.b
    let a ← Big.compare Work.Nbt.a Work.Nbt.n 18
    let b ← Big.compare Work.Nbt.b Work.Nbt.n 18
    if a >= 0 || b >= 0 then Prog.fail
    Montgomery.inverseDigit.call
    Montgomery.mul256.call
    publish
  catch _ =>
    Prog.ignore do output.status := 3

@[mcfunction]
public def modpow := show Prog _ Unit from do
  reset
  try
    modulus
    load Input.Nbt.left Work.Nbt.base
    load Input.Nbt.exponent Work.Nbt.exp
    let a ← Big.compare Work.Nbt.base Work.Nbt.n 18
    if a >= 0 then Prog.fail
    Montgomery.prepare256.call
    Power.binary256.call
    Power.finish 18
    publish
  catch _ =>
    Prog.ignore do output.status := 3

@[mcfunction]
public def publicPower := show Prog _ Unit from do
  reset
  try
    modulus
    load Input.Nbt.left Work.Nbt.base
    let a ← Big.compare Work.Nbt.base Work.Nbt.n 18
    if a >= 0 then Prog.fail
    Montgomery.prepare256.call
    Power.public256.call
    publish
  catch _ =>
    Prog.ignore do output.status := 3

@[mcfunction]
public def prepare := show Prog _ Unit from do
  reset
  try
    modulus
    Montgomery.prepare256.call
    (Nbt.copy work Work.Nbt.r work Work.Nbt.r2).ignore
    publish
  catch _ =>
    Prog.ignore do output.status := 3

/-- Publish a completed prime search's scalar diagnostics in its private document. -/
private def checkpointPrimeState := show Prog _ Unit from do
  let seed ← Words.seed.read 0
  Prog.ignore do work.seed := seed
  let factors ← Words.factors.read 0
  Prog.ignore do work.factors := factors

@[mcfunction]
public def prime := show Prog _ Unit from do
  reset
  try
    let seed ← work.inbox.seed
    if seed <= 0 || seed >= 2147483647 then Prog.fail
    Words.seed.write 0 seed
    Prime.search.call
    checkpointPrimeState
    (Nbt.copy work Work.Nbt.r work Work.Nbt.candidate).ignore
    publish
  catch _ =>
    Prog.ignore do output.status := 3

@[mcfunction]
public def generateKey := show Prog _ Unit from do
  reset
  try
    Keygen.generate.call
    checkpointPrimeState
    (Nbt.copy work Work.Nbt.r key Key.Nbt.n).ignore
    publish
  catch _ =>
    Prog.ignore do output.status := 3

public def selectKey (decrypt : Bool) := show Prog _ Unit from do
  let ready ← work.savedKey.ready
  if ready != 1 then Prog.fail
  (Nbt.copy work Work.Nbt.n work (Work.Nbt.savedKey.then Key.Nbt.n)).ignore
  if decrypt then (Nbt.copy work Work.Nbt.exp work (Work.Nbt.savedKey.then Key.Nbt.d)).ignore

/-- Exponentiate one ordinary representative with the already prepared key modulus. -/
public def cryptBlock (decrypt : Bool) : Prog job Unit := do
  if decrypt then
    Power.binary256.call
    Power.finish 18
  else Power.public256.call

private def crypt (decrypt : Bool) := show Prog _ Unit from do
  reset
  try
    selectKey decrypt
    load Input.Nbt.message Work.Nbt.base
    let cmp ← Big.compare Work.Nbt.base Work.Nbt.n 18
    if cmp >= 0 then Prog.fail
    Montgomery.prepare256.call
    cryptBlock decrypt
    publish
  catch _ =>
    Prog.ignore do output.status := 3

@[mcfunction]
public def encrypt := crypt false

@[mcfunction]
public def decrypt := crypt true

end RsaLab.Jobs
