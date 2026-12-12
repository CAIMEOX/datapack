module

public import Typesetting.Model
public meta import Typesetting.Model
public import Typesetting.Fitness
public meta import Typesetting.Fitness
import Typesetting.Measures
public meta import Typesetting.Measures
meta import Oria

namespace Typesetting.Solver

open Oria

/- The table is indexed by (break boundary, next line's geometry phase, previous fitness).
The previous break's flagged status is a property of the boundary itself. -/
private structure Cell where
  cost : Int32 := Fitness.unreachable
  previous : Int32 := -1
  delta : Int32 := 0
  deriving Nbt.Repr

private structure Arena where
  cells : Array Cell := #[]
  line : Line := ⟨0, 0, 0, 0, 0⟩
  deriving Nbt.Repr

private def cell (i : Val Int32) := Arena.Nbt.cells.at i

@[value_type]
public structure Predecessors where
  tight : Int32
  normal : Int32
  loose : Int32
  veryLoose : Int32
  deriving Oria.Object

private def predecessors (base a b c d : Val Int32) := show Prog _ Predecessors from do
  let surcharge ← (do
    if base == 0 then return (0 : Val Int32)
    else return I32.lit (4 * Fitness.jumpCost) : Prog _ Int32)
  let k0 := Fitness.pack a 0
  let k1 := Fitness.pack b 1
  let k2 := Fitness.pack c 2
  let k3 := Fitness.pack d 3
  return {
    tight := Fitness.best 0 k0 k1 k2 k3 surcharge
    normal := Fitness.best 1 k0 k1 k2 k3 surcharge
    loose := Fitness.best 2 k0 k1 k2 k3 surcharge
    veryLoose := Fitness.best 3 k0 k1 k2 k3 surcharge }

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
private def init (s : Val (Nbt.Ref Arena)) (size : Val Int32) :
    Prog (Grade.suspension.seq IR.Nbt.copyGrade) Unit := do
  (Nbt.clear s Arena.Nbt.cells).ignore
  Nbt.appendReplicate s Arena.Nbt.cells size ({} : Cell)
  (Nbt.set s ((cell 1).then Cell.Nbt.cost) (.i32 0)).ignore

private def advance (profile : Val Int32) (line : Val Measures) : Prog .pure Int32 := do
  if profile == 1 then return line.uniform2
  else if profile == 2 then return I32.max line.normal2 line.uniform2
  else return line.normal2

/-- The first 100 points consume the word glue. Each extra half pixel
costs one point within the tracking budget and two in the ragged margin.
A terminal line that fits incurs no stretch, including in the second face. -/
@[mcfunction]
private def ratio (slack2 delta stretch shrink joints mode : Val Int32) : Prog .failure Int32 := do
  if mode == 1 then
    let margin ← slack2 * 50 / 24
    return I32.min margin (I32.lit 215)
  else if mode == 3 && slack2 >= 0 then return 0
  else if slack2 < 0 - 2 * shrink then
    return I32.max (slack2 + 2 * shrink - 100) (I32.lit (-215))
  else if slack2 > 2 * stretch + 1 then
    let extra := slack2 - 2 * stretch
    return I32.min (extra * 2 + 100 - I32.min extra joints) (I32.lit 215)
  else if delta > 0 then delta * 100 / stretch
  else if delta < 0 then
    let magnitude ← (0 - delta) * 100 / shrink
    return 0 - magnitude
  else return 0

private def lineCost (r : Val Int32) : Prog .failure Int32 := do
  let magnitude := I32.max r (0 - r)
  let badness ← magnitude * magnitude * magnitude / 10000
  return (10 + badness) * (10 + badness)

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

/-- The tighter face governs overflow, fitness and the regular-pass fit.
The other face may have a ragged edge even in that pass. Score the actual
glue, tracking and residual in both faces, keeping a single breakpoint plan. -/
@[mcfunction]
private def offer (s : Val (Nbt.Ref Arena)) (preds : Val Predecessors)
    (base targetBase slack2 other2 stretch shrink joints mode pen flagged : Val Int32) :
    Prog IR.Nbt.copyGrade Unit := do
  let delta ← (do
    if mode == 1 then return (0 : Val Int32)
    else Measures.glue slack2 stretch shrink (mode == 3) : Prog .failure Int32)
  let r ← ratio.call slack2 delta stretch shrink joints mode
  let primary ← lineCost r
  let charge ← (do
    if other2 == slack2 || r == 215 then return primary
    else
      let otherDelta ← Measures.glue other2 stretch shrink (mode == 3)
      let otherRatio ← ratio.call other2 otherDelta stretch shrink joints mode
      let secondary ← lineCost otherRatio
      (7 * primary + secondary) / 8 : Prog .failure Int32)
  let currentFitness ← fitness.call r
  let key ← (do
    if currentFitness == 0 then return preds.tight
    else if currentFitness == 1 then return preds.normal
    else if currentFitness == 2 then return preds.loose
    else return preds.veryLoose : Prog _ Int32)
  let baseCost ← key / 4
  let previousFitness ← key % 4
  -- Validation limits scored penalties to ±1,000. Forced and terminal breaks
  -- pass zero. At |r| ≤ 215, badness ≤ 993, so one edge costs at most
  -- 1,006,009 + 1,000,000 + 1,000 + 10,000. The weighted mean preserves
  -- that bound. Even 256 edges fit below the 520-million sentinel.
  let penaltyCost ← (do
    if pen < 0 then return (0 - pen * pen) else return (pen * pen) : Prog .pure Int32)
  let total := baseCost + charge + penaltyCost + flagged
  relax.call s (base + previousFitness) (targetBase + currentFitness) total delta

@[mcfunction]
private def scan (job : Val (Nbt.Ref Job)) (s : Val (Nbt.Ref Arena))
    (preds : Val Predecessors) (tracking : Val Bool)
    (first n base targetPhase stride width profile policy priorFlag : Val Int32) : Prog grade Unit := do
  let rec loop (i : Val Int32) (line : Val Measures) : Prog grade Unit := do
    if i >= n then return Val.unit
    else
      Task.checkpoint
      let next ← Measures.addBox job i (i == first) tracking line
      let penalty ← job.boxes[i].penalty
      let natural ← advance profile next
      -- A plain fragment adds at least one half pixel per letter, and the
      -- declared glue never shrinks below zero. The minimum width is monotone.
      if natural - next.joints - 2 * next.shrink > 2 * width ||
          (policy == 1 && natural > 2 * width) then return Val.unit
      else
        let stop := i + 1
        if penalty < 10000 || stop == n then
          -- Plain text uses the same measured hyphen at every discretionary
          -- break. Avoid two indexed NBT reads on every candidate in that case.
          let finished ← (do
            if !tracking then Measures.atBreak job stop n next
            else if stop < n && penalty == I32.lit Plain.hyphen.penalty then
              return {next with
                normal2 := next.normal2 + I32.lit Plain.hyphen.suffixNormal2
                uniform2 := next.uniform2 + I32.lit Plain.hyphen.suffixUniform2}
            else return next : Prog IR.Nbt.readGrade Measures)
          let required ← advance profile finished
          let slack2 := 2 * width - required
          let hardEnd ← (do
            if penalty <= -10000 then
              (Nbt.readI32 job ((Job.Nbt.boxes.at i).then Box.Nbt.paragraphEnd)).getD (I32.lit 0)
            else return (0 : Val Int32) : Prog IR.Nbt.readGrade.handled Int32)
          let mode ← (do
            if (stop == n || hardEnd != 0) && policy != 1 then return (3 : Val Int32)
            else return policy : Prog .pure Int32)
          -- Reject just this break before entering the scoring region. A later
          -- break may fit because its predecessor's hyphen will disappear.
          let fits := slack2 >= 0 - 2 * next.shrink - next.joints && (mode != 1 || slack2 >= 0)
          let fills := mode != 0 || slack2 <= 2 * next.stretch + I32.max next.joints (I32.lit 1)
          if fits && fills then
            Task.checkpoint
            let other2 ← (do
              if profile == 2 then return (2 * width - I32.min finished.normal2 finished.uniform2)
              else return slack2 : Prog .pure Int32)
            let p ← (do
              if stop == n || penalty <= -10000 then return (0 : Val Int32)
              else return penalty : Prog .pure Int32)
            let flagCost ← (do
              if priorFlag != 0 && stop < n && hardEnd == 0 then
                let flagged ← job.boxes[i].flagged
                if flagged != 0 then return I32.lit Fitness.consecutiveCost
              return (0 : Val Int32) : Prog IR.Nbt.readGrade Int32)
            offer.call s preds base (stop * stride + targetPhase * 4)
              slack2 other2 next.stretch next.shrink next.joints mode p flagCost
        if penalty <= -10000 then return Val.unit
        else loop stop next
  let empty ← Measures.zero
  loop first empty

@[mcfunction]
private def forward (job : Val (Nbt.Ref Job)) (s : Val (Nbt.Ref Arena))
    (n phases width inset profile policy : Val Int32) : Prog grade Int32 := do
  let stride := phases * 4
  init.call s ((n + 1) * stride)
  let tracking ← Measures.trackingEnabled job
  -- Feasibility, measures, flagged breaks and target phase are common to the
  -- four previous fitness classes. Traverse the candidate lines once per group.
  let rec loop (base farthest : Val Int32) : Prog grade Int32 := do
    if base >= n * stride then return farthest
    else
      Task.checkpoint
      let a ← s.cells[base].cost
      let b ← s.cells[base + 1].cost
      let c ← s.cells[base + 2].cost
      let d ← s.cells[base + 3].cost
      if I32.min (I32.min a b) (I32.min c d) < I32.lit Fitness.unreachable then
        let preds ← predecessors base a b c d
        let first ← base / stride
        let phaseOffset ← base % stride
        let phase ← phaseOffset / 4
        let priorFlag ← (do
          if first == 0 then return (0 : Val Int32) else
            let flag ← job.boxes[first - 1].flagged
            return flag : Prog IR.Nbt.readGrade Int32)
        let nextPhase ← (do
          if phase + 1 < phases then return (phase + 1) else return phase : Prog .pure Int32)
        let lineWidth ← (do
          if phase + 1 < phases then return (width - inset) else return width : Prog .pure Int32)
        scan.call job s preds tracking first n base nextPhase stride lineWidth profile policy priorFlag
        loop (base + 4) first
      else loop (base + 4) farthest
  let farthest ← loop 0 0
  let rec best (i selected minimum : Val Int32) : Prog grade Int32 := do
    if i >= (n + 1) * stride then return selected
    else
      Task.checkpoint
      let cost ← s.cells[i].cost
      if cost < minimum then best (i + 1) i cost
      else best (i + 1) selected minimum
  best (n * stride) (0 - (farthest + 1)) (I32.lit Fitness.unreachable)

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
