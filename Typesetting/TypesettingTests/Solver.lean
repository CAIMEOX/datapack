module

public import Typesetting.Solver
public meta import Typesetting.Model
public meta import Typesetting.Solver
meta import Oria
meta import Oria.Datapack

namespace TypesettingTests.Solver

open Oria Oria.Datapack Typesetting

private def positions : Nbt.Global (Array Int32) :=
  Nbt.Global.init "results" (.key "checks") #[]

private def word (normal uniform : Int32) : Box :=
  {normal2 := normal * 2, uniform2 := uniform * 2}

private def scored : Job := {width := 10, boxes := #[
  word 3 3,
  {word 3 3 with stretch := 4},
  {word 3 3 with stretch := 4, penalty := 200},
  {word 3 3 with stretch := 4}
]}

-- Exhaust every breakpoint subset for the scored fixture. The fixture has zero
-- natural glue and shrink, a 4 px stretch for each included internal glue, and
-- a single nonzero penalty. The terminal line may leave slack.
private def scoredCost (stops : List Nat) : Option Nat := do
  let mut total := 0
  let mut first := 0
  let mut previousFitness := 1
  for stop in stops do
    let natural := 3 * (stop - first)
    if natural > 10 then return ← none
    let slack := 10 - natural
    let stretch := 4 * (stop - first - 1)
    if stop != 4 && slack > stretch then return ← none
    let ratio := if stop == 4 then 0 else 100 * slack / stretch
    let badness := ratio ^ 3 / 10000
    let fitness := if ratio <= 50 then 1 else 2
    let jump := if first > 0 && (fitness > previousFitness + 1 || previousFitness > fitness + 1)
      then 1000 else 0
    total := total + (10 + badness) ^ 2 + (if stop == 3 then 200 ^ 2 else 0) + jump
    first := stop
    previousFitness := fitness
  return total

private def candidates : List (List Nat) :=
  (List.range 8).map fun mask => (([1, 2, 3] : List Nat).filter fun i =>
    mask.testBit (i - 1)) ++ [4]

#guard (candidates.filterMap fun path => (scoredCost path).map fun cost => (path, cost)) ==
  [([2, 4], 12200), ([3, 4], 40200)]

private def forced : Job := {width := 10, boxes := #[
  {word 4 4 with penalty := 10000},
  {word 4 4 with
    penalty := -10000
    suffixNormal2 := 2
    suffixUniform2 := 2
    suffix := #[{text := "-"}]
    stretch := 2},
  word 1 1,
  word 1 1
]}

private def forbidden : Job := {width := 10, boxes := #[
  {word 8 8 with penalty := 10000}, word 8 8
]}

private def invalidPenalty : Job := {width := 10, boxes := #[{word 8 8 with penalty := 1001}]}

private def shaped : Job := {
  width := 6
  profile := 2
  centered := 1
  inset := 1
  insetLines := 1
  boxes := #[word 4 1, {word 1 4 with penalty := -10000}, word 6 5]}

private def sharedOverflow : Job := {width := 5, profile := 2, centered := 1, boxes := #[word 5 6]}

-- Stopping at two gives 10/6 px. Stopping at three gives 11/10 px,
-- adjustable to 10/10. Only the joint score sees the first break's shortfall.
private def joint : Job := {width := 10, profile := 2, boxes := #[
  word 4 2, {word 4 2 with gap := 2, shrink := 2}, word 1 4, word 5 5]}

private def reversedJoint : Job := {joint with boxes := joint.boxes.map fun b =>
  {b with normal2 := b.uniform2, uniform2 := b.normal2}}

-- The second line can end exactly at the second flagged break, or shrink
-- one pixel and pay 60². The old pair charge of 1,000 preferred the former.
private def consecutive : Job := {width := 10, boxes := #[
  {word 10 10 with flagged := 1}, word 5 5, {word 3 3 with gap := 2, shrink := 2, flagged := 1},
  {word 1 1 with penalty := 60}, word 6 6]}

private def ragged : Job := {width := 7, boxes := #[word 6 6, word 6 6]}

-- At box five the normal and loose predecessors tie at -77,416. The last
-- edge must use the earlier class and decode the negative packed word exactly.
private def tied : Job := {width := 10, boxes := #[1, 3, 4, 2, 2, 5].mapIdx fun i w =>
  {word w w with gap := 2, stretch := 4, shrink := 2, penalty := if i == 4 then -300 else 0}}

@[mcfunction]
private def row (job : Val (Nbt.Ref Job)) (i first stop indent width delta : Val Int32) :
    Prog IR.Nbt.readGrade Bool := do
  let actualFirst ← job.lines[i].first
  let actualStop ← job.lines[i].stop
  let actualIndent ← job.lines[i].indent
  let actualWidth ← job.lines[i].width
  let actualDelta ← job.lines[i].delta
  return actualFirst == first && actualStop == stop && actualIndent == indent &&
    actualWidth == width && actualDelta == delta

@[mcfunction]
private def twoLines (job : Val (Nbt.Ref Job))
    (stop total width inset delta : Val Int32) : Prog grade Bool := do
  let success ← Typesetting.Solver.solve.call job
  if !success then return Bool.lit false
  let count ← Nbt.length job Job.Nbt.lines
  if count != 2 then return Bool.lit false
  let left ← row.call job 0 0 stop inset (width - inset) delta
  let right ← row.call job 1 stop total 0 width 0
  return left && right

@[mcfunction]
private def infeasible (job : Val (Nbt.Ref Job)) : Prog grade Bool := do
  let success ← Typesetting.Solver.solve.call job
  let invalid ← job.failedAt
  let count ← Nbt.length job Job.Nbt.lines
  return !success && invalid == 0 && count == 0

@[mcfunction]
private def record (ok : Val Bool) : Prog IR.Nbt.writeGrade Unit := do
  if ok then Nbt.append positions Nbt.Access.root (.i32 1)
  else Nbt.append positions Nbt.Access.root (.i32 0)

@[mcfunction]
private def run : Prog grade Unit := do
  (Nbt.clear positions Nbt.Access.root).ignore
  let scoredJob ← Nbt.alloc scored
  let scoreOk ← twoLines.call scoredJob 2 4 10 0 4
  record.call scoreOk
  let forcedJob ← Nbt.alloc forced
  let forcedOk ← twoLines.call forcedJob 2 4 10 0 1
  record.call forcedOk
  let forbiddenJob ← Nbt.alloc forbidden
  let forbiddenOk ← infeasible.call forbiddenJob
  let invalidJob ← Nbt.alloc invalidPenalty
  let penaltyOk ← infeasible.call invalidJob
  record.call (forbiddenOk && penaltyOk)
  let shapedJob ← Nbt.alloc shaped
  let shapedOk ← twoLines.call shapedJob 2 3 6 1 0
  record.call shapedOk
  let sharedJob ← Nbt.alloc sharedOverflow
  let sharedOk ← infeasible.call sharedJob
  record.call sharedOk
  let raggedJob ← Nbt.alloc ragged
  let raggedOk ← twoLines.call raggedJob 1 2 7 0 0
  record.call raggedOk
  let tiedJob ← Nbt.alloc tied
  let solved ← Typesetting.Solver.solve.call tiedJob
  let size ← Nbt.length tiedJob Job.Nbt.lines
  let first ← row.call tiedJob 0 0 2 0 10 4
  let middle ← row.call tiedJob 1 2 5 0 10 (-2)
  let last ← row.call tiedJob 2 5 6 0 10 0
  record.call (solved && size == 3 && first && middle && last)
  let pinnedJob ← Nbt.alloc {joint with profile := 0}
  let pinnedOk ← twoLines.call pinnedJob 2 4 10 0 0
  let jointJob ← Nbt.alloc joint
  let jointOk ← twoLines.call jointJob 3 4 10 0 (-1)
  let reversed ← Nbt.alloc reversedJoint
  let reversedOk ← twoLines.call reversed 3 4 10 0 (-1)
  record.call (pinnedOk && jointOk && reversedOk)
  let pair ← Nbt.alloc consecutive
  let pairOk ← Typesetting.Solver.solve.call pair
  let changed ← row.call pair 1 1 4 0 10 (-1)
  record.call (pairOk && changed)

/-- Runtime checks report 1 for pass and 0 for fail, in fixture order. -/
@[datapack]
public def regressionPack : Spec := build {ns := "solver_test", sliceBudget := 2048} do
  Datapack.global positions
  task "test" run.ref

end TypesettingTests.Solver
