module

public import Nca.Rule
public meta import Nca.Rule

/-!
Reverse through the transport recurrence using the recorded softmax shares.
The signal is independent of flow. Its single-parameter forward sensitivity
lets the reverse sweep carry just one flow adjoint per cell. The hard wood
readout never appears in the objective, exactly as in the reference model.
-/

namespace Nca.Train

open Oria Oria.Std Oria.Std.Command.Arg Oria.Datapack
open Oria.NumberProvider (Number)
open scoped Oria.NumberProvider.Calc

set_option maxHeartbeats 6000000
set_option maxRecDepth 8000

private def directions := Grid.lesson.faces
private def grad (k : Nat) := (key "grad").at (Int32.ofNat k)
private def accumulate (path : Path) (delta : F) := output path (read path + delta)
private def upstream (i : Int32) := read ((key "adj").at i)
private def errorKey (j h : Nat) := t s!"d{j}_{h}"
private def errorAt (j h : Nat) := read (errorKey j h)

-- Each receiver differentiates its sum with coefficient one. The derivative
-- of softmax subtracts the share-weighted mean of the downstream adjoints.
private def backward := kernel "learn/backward" do
  let mean : F ← total (directions.map fun (i,j) => cached s!"p{j}" * upstream i)
  accumulate (here "d") mean
  for (i,j) in directions do
    let delta ← publish (t s!"delta{j}") (cached s!"out{j}" * (upstream i - mean))
    for h in hidden do
      output (errorKey j h) (delta * weight (base h+4) * positive (cached (routeKey j h)))
  for h in hidden do
    let k := base h
    let sumOver (factor : Nat → F) := total (directions.map fun (_,j) => errorAt j h * factor j)
    accumulate (grad k) (sumOver fun j => cached s!"x{j}")
    accumulate (grad (k+1)) (sumOver fun j => cached s!"y{j}")
    let db : F ← total (directions.map fun (_,j) => errorAt j h)
    accumulate (grad (k+2)) (db * cached "own")
    accumulate (grad (k+3)) db
    accumulate (grad (k+4)) (total (directions.map fun (_,j) =>
      read (t s!"delta{j}") * cached (routeKey j h)))
  let input (j k : Nat) := total (hidden.map fun h => errorAt j h * weight (base h+k))
  for (i,j) in directions do
    accumulate ((cell i).field "d") ((1 - positive (atCell i "f" - 1)) * input j 1)
  accumulate (grad 0) (total (directions.map fun (_,j) =>
    input j 0 * cached s!"dx{j}" + input j 2 * cached "down"))

-- Three emitters, fourteen time steps. Normalize before global norm clipping.
private def horizon : Nat := 14
private def samples : F := Number.floatConstant (Float32.ofNat (3 * horizon))
private def adam := kernel "learn/adam" do
  let params := List.range 31
  let norm : F ← Number.length (read (grad 0)) ((params.drop 1).map fun k => read (grad k))
  let divisor : F ← (max samples norm : F)
  let b1 ← publish (model "b1") (read (model "b1") * 0.9)
  let b2 ← publish (model "b2") (read (model "b2") * 0.999)
  for k in params do
    let g : F ← read (grad k) / divisor
    let m ← publish (param "m" k) (0.9 * read (param "m" k) + 0.1 * g)
    let v ← publish (param "v" k) (0.999 * read (param "v" k) + 0.001 * g * g)
    output (param "w" k) (weight k - 0.06 * (m / (1-b1)) / (Number.sqrt (v / (1-b2)) + 0.00000001))
  output (model "loss") (read (key "loss") / samples)
  output (model "norm") (norm / samples)

private def emptyLesson : List (Nbt.Value .compound) :=
  (List.range Grid.lesson.size).map fun i =>
    if i % 6 == 5 || i / 6 == 5 then nbt% {o:0f, d:0f, on:0f}
    else nbt% {o:1f, d:0f, r:0f, l:0f, s:0f, f:0f, z:0f}

private def plant (lo hi : Int32) (value : Nbt.Value .compound) := show Prog _ Unit from do
  let i ← Random.value (.between (.static lo) (.static hi)) (some "nca:lesson")
  (Data.modify lab ((Nbt.Path.key "g").at (.dynamic i)) .merge (.ofNbt value)).ignore

@[mcfunction] private def sample := show Prog _ Unit from do
  put (key "g") emptyLesson
  plant 25 27 (nbt% {r:1f, s:1f})
  plant 0 1 (nbt% {l:1f, f:1f})
  plant 3 4 (nbt% {l:1f, f:1f})
  plant 7 9 (nbt% {l:1f, f:1f})
  put (key "grad") zeros
  put (key "loss") (nbt% 0f)
  put (key "tape") (nbt% [])
  put (key "edge") (nbt% {})
  mixKernel.emit

@[mcfunction] private def advance := show Prog _ Unit from do
  let rec send (n : Val Int32) : Prog work Unit := do
    sendLesson.call
    if n > 1 then send (n-1)
  let rec receive (n : Val Int32) : Prog work Unit := do
    if (← getInt (here "o")) == 1 then
      receiveOne .lesson
      copy (here "z") (here "nz")
    rotate (key "g")
    if n > 1 then receive (n-1)
  send (I32.lit (Int32.ofNat Grid.lesson.size))
  append (key "tape") (key "g")
  receive (I32.lit (Int32.ofNat Grid.lesson.size))

@[mcfunction] private def reverseTime := show Prog _ Unit from do
  -- Freeze incoming adjoints before accumulating contributions into the old frame.
  put (key "adj") (nbt% [])
  append (key "adj") ((key "g").all.field "d")
  copy (key "g") ((key "tape").at (-1))
  erase ((key "tape").at (-1))
  let rec sweep (n : Val Int32) : Prog work Unit := do
    if (← getInt (here "on")) == 1 then backward.emit
    rotate (key "g")
    rotate (key "adj")
    if n > 1 then sweep (n-1)
  sweep (I32.lit (Int32.ofNat Grid.lesson.size))

@[mcfunction] private def update := show Prog _ Unit from do
  adam.emit
  putInt (model "updates") ((← getInt (model "updates")) + 1)
  mixKernel.emit

-- One rollout or reverse step per call. The model is unchanged until a complete sweep.
@[mcfunction] public def tick := show Prog _ Unit from do
  let time ← getInt (key "time")
  if time == 0 then sample.call
  if time < I32.lit (Int32.ofNat horizon) then advance.call
  else reverseTime.call
  if time+1 == I32.lit (Int32.ofNat (2*horizon)) then
    update.call
    putInt (key "time") 0
    let left ← getInt (key "remaining")
    putInt (key "remaining") (left-1)
    if left <= 1 then putInt (key "running") 0
  else putInt (key "time") (time+1)

public def register : Builder Unit := do
  backward.register
  adam.register

end Nca.Train
