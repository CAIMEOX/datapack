module

public import Typesetting.Model
public meta import Typesetting.Model
import Typesetting.Measures
public meta import Typesetting.Measures
meta import Oria

namespace Typesetting.Solver

open Oria

/- The table is indexed by (break boundary, next line's geometry phase, previous fitness).
The previous break's flagged status is a property of the boundary itself. -/
private structure Cell where
  cost : Int32 := 1000000000
  previous : Int32 := -1
  delta : Int32 := 0
  deriving Nbt.Repr

private structure Arena where
  cells : Array Cell := #[]
  line : Line := ⟨0, 0, 0, 0, 0⟩
  deriving Nbt.Repr

private def cell (i : Val Int32) := Arena.Nbt.cells.at i

@[mcfunction]
private def validate (job : Val (Nbt.Ref Job)) (n : Val Int32) := show Prog _ Int32 from do
  let .some invalid ← Task.findRange 0 n (fun i => do
    let normal ← job.boxes[i].normal2
    let uniform ← job.boxes[i].uniform2
    let suffixNormal ← job.boxes[i].suffixNormal2
    let suffixUniform ← job.boxes[i].suffixUniform2
    let gap ← job.boxes[i].gap
    let stretch ← job.boxes[i].stretch
    let shrink ← job.boxes[i].shrink
    let penalty ← job.boxes[i].penalty
    return normal < 0 || normal > 512 || uniform < 0 || uniform > 512 ||
      suffixNormal < 0 || suffixNormal > 512 || suffixUniform < 0 || suffixUniform > 512 ||
      gap < 0 || gap > 32 || stretch < 0 || stretch > 32 ||
      shrink < 0 || shrink > gap ||
      ((penalty < -1000 || penalty > 1000) && penalty != -10000 && penalty != 10000)) | return (-1)
  return invalid

@[mcfunction]
private def init (s : Val (Nbt.Ref Arena)) (size : Val Int32) : Prog grade Unit := do
  (Nbt.clear s Arena.Nbt.cells).ignore
  let rec loop (i : Val Int32) : Prog grade Unit := do
    if i >= size then return Val.unit
    else
      Task.checkpoint
      Nbt.append s Arena.Nbt.cells (.literal ({} : Cell))
      loop (i + 1)
  loop 0
  (Nbt.set s ((cell 1).then Cell.Nbt.cost) (.i32 0)).ignore

@[mcfunction]
private def pixelWidth (profile : Val Int32) (line : Val Measures) : Prog .failure Int32 := do
  if profile == 1 || (profile == 2 && line.uniform2 > line.normal2) then Measures.ceilPixels line.uniform2
  else Measures.ceilPixels line.normal2

/-- Signed percentage of available elasticity, quantized downward in magnitude. -/
@[mcfunction]
private def ratio (delta stretch shrink : Val Int32) : Prog .failure Int32 := do
  if delta > 0 then delta * 100 / stretch
  else if delta < 0 then
    let magnitude ← (0 - delta) * 100 / shrink
    return 0 - magnitude
  else return 0

@[mcfunction]
private def fitness (r : Val Int32) : Prog .pure Int32 := do
  if r < -50 then return 0
  else if r <= 50 then return 1
  else if r <= 100 then return 2
  else return 3

@[mcfunction]
private def relax (s : Val (Nbt.Ref Arena))
    (source target total delta : Val Int32) : Prog IR.Nbt.copyGrade Unit := do
  let old ← s.cells[target].cost
  if total < old then
    (Nbt.set s ((cell target).then Cell.Nbt.cost) (.i32 total)).ignore
    (Nbt.set s ((cell target).then Cell.Nbt.previous) (.i32 source)).ignore
    (Nbt.set s ((cell target).then Cell.Nbt.delta) (.i32 delta)).ignore

/-- The regular pass fills intermediate lines using their declared elasticity.
A terminal line may leave a ragged margin. On retry, intermediate lines can also leave
a ragged margin. Centered lines preserve every natural gap and score both margins. -/
@[mcfunction]
private def offer (s : Val (Nbt.Ref Arena))
    (source targetBase baseCost available stretch shrink mode pen flagged : Val Int32) :
    Prog IR.Nbt.copyGrade Unit := do
  if available < 0 - shrink || (mode == 1 && available < 0) ||
      (mode == 0 && available > stretch) then return Val.unit
  else
    -- Modes 0 and 3 use internal stretch and shrink. Mode 3 permits terminal slack.
    -- Mode 1 uses 24 px of virtual margin stretch. Mode 2 permits ragged intermediate slack.
    -- Consume the available elasticity before charging the remaining right margin.
    let ragged := mode == 2 && available > stretch
    let delta ← (do
      if mode == 1 || (mode == 3 && available >= 0) then return (0 : Val Int32)
        else if ragged then return stretch
        else return available : Prog .pure Int32)
    let r ← (do
      if mode == 1 || ragged then
          let margin ← (do if mode == 1 then return (24 : Val Int32) else return (30 : Val Int32) : Prog .pure Int32)
          let percent ← (do
            if ragged then
              let excess ← (available - stretch) * 100 / margin
              return 100 + excess
            else available * 100 / margin : Prog .failure Int32)
          if percent > 215 then return (215 : Val Int32) else return percent
        else ratio.call delta stretch shrink : Prog .failure Int32)
    let magnitude ← (do
      if r < 0 then return (0 - r) else return r : Prog .pure Int32)
    let badness ← magnitude * magnitude * magnitude / 10000
    let currentFitness ← fitness.call r
    let previousFitness ← source % 4
    let fitnessJump := currentFitness - previousFitness
    let fitnessCost ← (do
      if source >= 4 && (fitnessJump > 1 || fitnessJump < -1) then
          return (1000 : Val Int32)
        else return (0 : Val Int32) : Prog .pure Int32)
    -- Validation limits scored penalties to ±1,000. Forced and terminal breaks
    -- pass zero. At |r| ≤ 215, badness ≤ 993, so one edge costs at most
    -- 1,006,009 + 1,000,000 + 2,000. At 256 edges the absolute sum stays
    -- below 515 million and below the unreachable sentinel.
    let penaltyCost ← (do
      if pen < 0 then return (0 - pen * pen) else return (pen * pen) : Prog .pure Int32)
    let total := baseCost + (10 + badness) * (10 + badness) + penaltyCost + fitnessCost + flagged
    relax.call s source (targetBase + currentFitness) total delta

@[mcfunction]
private def scan (job : Val (Nbt.Ref Job)) (s : Val (Nbt.Ref Arena))
    (first n source targetPhase stride width profile policy baseCost priorFlag : Val Int32) :
    Prog grade Unit := do
  let rec loop (i : Val Int32) (line : Val Measures) : Prog grade Unit := do
    if i >= n then return Val.unit
    else
      Task.checkpoint
      let next ← Measures.addBox job i (i == first) line
      let penalty ← job.boxes[i].penalty
      let natural ← pixelWidth.call profile next
      if (policy == 1 && natural > width) || (policy != 1 && natural - next.shrink > width) then return Val.unit
      else
        let stop := i + 1
        if penalty < 10000 || stop == n then
          let finished ← Measures.atBreak job stop n next
          let required ← pixelWidth.call profile finished
          let hardEnd ← (do
            if penalty <= -10000 then
              (Nbt.readI32 job ((Job.Nbt.boxes.at i).then Box.Nbt.paragraphEnd)).getD (I32.lit 0)
            else return (0 : Val Int32) : Prog IR.Nbt.readGrade.handled Int32)
          let mode ← (do
            if (stop == n || hardEnd != 0) && policy != 1 then return (3 : Val Int32) else return policy : Prog .pure Int32)
          let p ← (do
            if stop == n || penalty <= -10000 then return (0 : Val Int32) else return penalty : Prog .pure Int32)
          let flagged ← job.boxes[i].flagged
          let flagCost ← (do
            if priorFlag != 0 && flagged != 0 && stop < n then
                return (1000 : Val Int32)
              else return (0 : Val Int32) : Prog .pure Int32)
          offer.call s source (stop * stride + targetPhase * 4) baseCost
            (width - required) next.stretch next.shrink mode p flagCost
        if penalty <= -10000 then return Val.unit
        else loop stop next
  let empty ← Measures.zero
  loop first empty

@[mcfunction]
private def forward (job : Val (Nbt.Ref Job)) (s : Val (Nbt.Ref Arena))
    (n phases width inset profile policy : Val Int32) : Prog grade Int32 := do
  let stride := phases * 4
  init.call s ((n + 1) * stride)
  let rec loop (source farthest : Val Int32) : Prog grade Int32 := do
    if source >= n * stride then return farthest
    else
      Task.checkpoint
      let cost ← s.cells[source].cost
      if cost < 1000000000 then
        let first ← source / stride
        let phaseOffset ← source % stride
        let phase ← phaseOffset / 4
        let priorFlag ← (do
          if first == 0 then return (0 : Val Int32) else
            let flag ← job.boxes[first - 1].flagged
            return flag : Prog IR.Nbt.readGrade Int32)
        let nextPhase ← (do
          if phase + 1 < phases then return (phase + 1) else return phase : Prog .pure Int32)
        let lineWidth ← (do
          if phase + 1 < phases then return (width - inset) else return width : Prog .pure Int32)
        scan.call job s first n source nextPhase stride lineWidth profile policy cost priorFlag
        loop (source + 1) first
      else loop (source + 1) farthest
  let farthest ← loop 0 0
  let rec best (i selected minimum : Val Int32) : Prog grade Int32 := do
    if i >= (n + 1) * stride then return selected
    else
      Task.checkpoint
      let cost ← s.cells[i].cost
      if cost < minimum then best (i + 1) i cost
      else best (i + 1) selected minimum
  best (n * stride) (0 - (farthest + 1)) 1000000000

@[mcfunction]
private def backtrack (job : Val (Nbt.Ref Job)) (s : Val (Nbt.Ref Arena))
    (terminal phases width inset : Val Int32) : Prog grade Unit := do
  let stride := phases * 4
  let rec loop (current : Val Int32) : Prog grade Unit := do
    if current < stride then return Val.unit
    else
      Task.checkpoint
      let previous ← s.cells[current].previous
      let delta ← s.cells[current].delta
      let phaseOffset ← previous % stride
      let phase ← phaseOffset / 4
      let indent ← (do
        if phase + 1 < phases then return inset else return (0 : Val Int32) : Prog .pure Int32)
      let first ← previous / stride
      let stop ← current / stride
      (Nbt.set s (Arena.Nbt.line.then Line.Nbt.first) (.i32 first)).ignore
      (Nbt.set s (Arena.Nbt.line.then Line.Nbt.stop) (.i32 stop)).ignore
      (Nbt.set s (Arena.Nbt.line.then Line.Nbt.indent) (.i32 indent)).ignore
      (Nbt.set s (Arena.Nbt.line.then Line.Nbt.width) (.i32 (width - indent))).ignore
      (Nbt.set s (Arena.Nbt.line.then Line.Nbt.delta) (.i32 delta)).ignore
      Nbt.prependFrom job Job.Nbt.lines s Arena.Nbt.line
      loop previous
  loop terminal

/-- Solve one bounded input and write the selected lines in document order.
Ordinary penalties range from −1,000 to +1,000. Use −10,000 for a mandatory
break or +10,000 for a prohibited one. Out-of-range metrics or penalties fail
with the offending box index in `Job.failedAt`. -/
@[mcfunction]
public def solve (job : Val (Nbt.Ref Job)) : Prog grade Bool := do
  (Nbt.clear job Job.Nbt.lines).ignore
  (Nbt.set job Job.Nbt.failedAt (.i32 (-1))).ignore
  let n ← Nbt.length job Job.Nbt.boxes
  let width ← job.width
  let inset ← job.inset
  let insetLines ← job.insetLines
  let profile ← job.profile
  let centered ← job.centered
  if n < 1 || n > I32.lit (Int32.ofNat maxBoxes) || width < 1 || width > 256 || insetLines < 0 || insetLines > 8 ||
      inset < 0 || inset >= width || profile < 0 || profile > 2 then return Bool.lit false
  else
    let invalid ← validate.call job n
    if invalid >= 0 then
      (Nbt.set job Job.Nbt.failedAt (.i32 invalid)).ignore
      return Bool.lit false
    else
      let s ← Nbt.alloc ({} : Arena)
      let phases := insetLines + 1
      let policy ← (do
        if centered == 0 then return (0 : Val Int32) else return (1 : Val Int32) : Prog .pure Int32)
      let regular ← forward.call job s n phases width inset profile policy
      let terminal ← (do
        if regular < 0 && policy == 0 then
            forward.call job s n phases width inset profile 2
          else return regular : Prog grade Int32)
      if terminal < 0 then
        (Nbt.set job Job.Nbt.failedAt (.i32 (0 - terminal - 1))).ignore
        return Bool.lit false
      else
        backtrack.call job s terminal phases width inset
        return Bool.lit true

end Typesetting.Solver
