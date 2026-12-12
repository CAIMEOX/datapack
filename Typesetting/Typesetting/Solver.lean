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
  frontier : Int32 := 4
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

private def excessRatio (x joints : Val Int32) : Val Int32 :=
  I32.min (x * 2 + 100 - I32.min x joints) (I32.lit 215)

/-- The first 100 points consume the word glue. Each extra half pixel
costs one point within the tracking budget and two in the ragged margin.
A terminal line that fits incurs no stretch, including in the second face. -/
private def ratio (slack2 delta stretch shrink joints mode : Val Int32) : Prog .failure Int32 := do
  if mode == 1 then
    let margin ← slack2 * 50 / 24
    return I32.min margin (I32.lit 215)
  else if mode == 3 && slack2 >= 0 then return 0
  else if slack2 < 0 - 2 * shrink then
    return I32.max (slack2 + 2 * shrink - 100) (I32.lit (-215))
  else if slack2 > 2 * stretch + 1 then
    let extra := slack2 - 2 * stretch
    return excessRatio extra joints
  else if delta > 0 then delta * 100 / stretch
  else if delta < 0 then
    let magnitude ← (0 - delta) * 100 / shrink
    return 0 - magnitude
  else return 0

private def lineCost (r : Val Int32) : Prog .failure Int32 := do
  let magnitude := I32.max r (0 - r)
  let badness ← magnitude * magnitude * magnitude / 10000
  return (10 + badness) * (10 + badness)

private def fitness (r : Val Int32) : Prog .pure Int32 := do
  if r < -50 then return 0
  else if r <= 50 then return 1
  else if r <= 100 then return 2
  else return 3

private def writeBest (s : Val (Nbt.Ref Arena))
    (source target total delta old : Val Int32) : Prog IR.Nbt.writeGrade.handled Unit := do
  if total < old then
    (Nbt.set s ((cell target).then Cell.Nbt.cost) (.i32 total)).ignore
    (Nbt.set s ((cell target).then Cell.Nbt.previous) (.i32 source)).ignore
    (Nbt.set s ((cell target).then Cell.Nbt.delta) (.i32 delta)).ignore

/-- The tighter face governs overflow, fitness and the regular-pass fit.
The other face may have a ragged edge even in that pass. Score the actual
glue, tracking and residual in both faces, keeping a single breakpoint plan. -/
private def offer (s : Val (Nbt.Ref Arena)) (preds : Val Predecessors)
    (base targetBase slack2 other2 stretch shrink joints mode pen flagged : Val Int32) :
    Prog IR.Nbt.copyGrade Unit := do
  let delta ← (do
    if mode == 1 then return (0 : Val Int32)
    else Measures.glue slack2 stretch shrink (mode == 3) : Prog .failure Int32)
  let r ← ratio slack2 delta stretch shrink joints mode
  let primary ← lineCost r
  let charge ← (do
    if other2 == slack2 || r == 215 then return primary
    else
      let otherDelta ← Measures.glue other2 stretch shrink (mode == 3)
      let otherRatio ← ratio other2 otherDelta stretch shrink joints mode
      let secondary ← lineCost otherRatio
      (7 * primary + secondary) / 8 : Prog .failure Int32)
  let currentFitness ← fitness r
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
  let old ← s.cells[targetBase + currentFitness].cost
  writeBest s (base + previousFitness) (targetBase + currentFitness) total delta old

-- Both faces have exhausted their stretch. Their ratios exceed 100, so
-- fitness = 3 and both deltas equal stretch. The narrower face cannot
-- improve the primary charge. Check the incumbent before scoring it.
private def loose (s : Val (Nbt.Ref Arena))
    (key base target extra other stretch joints penalty prior : Val Int32) : Prog IR.Nbt.copyGrade Unit := do
  let dest := target + 3
  let old ← s.cells[dest].cost
  let price ← key / 4
  let r := excessRatio extra joints
  let primary ← lineCost r
  let lower := price + primary + penalty * penalty
  if lower >= old then return Val.unit
  let extraCost ← (do
    if other == extra || r == 215 then return (0 : Val Int32)
    else
      let secondary ← lineCost (excessRatio other joints)
      (secondary - primary) / 8 : Prog .failure Int32)
  let pair ← (do
    if prior != 0 && penalty > 0 then return I32.lit Fitness.consecutiveCost
    else return (0 : Val Int32) : Prog .pure Int32)
  let prev ← key % 4
  writeBest s (base + prev) dest (lower + pair + extraCost) stretch old

-- On a plain strict pass with the same or a larger width, dropping the first fragment
-- cannot increase either natural advance or the available stretch. All
-- earlier endpoints that were provably too short stay too short.
@[value_type]
public structure Window where
  stop : Int32
  line : Measures
  deriving Oria.Object

@[value_type]
public structure Active where
  first : Int32
  priorFlag : Int32
  targetOffset : Int32
  width2 : Int32
  preds : Predecessors
  deriving Oria.Object

private def group (job : Val (Nbt.Ref Job)) (base stride width inset a b c d : Val Int32) :
    Prog IR.Nbt.readGrade Active := do
  let preds ← predecessors base a b c d
  let first ← base / stride
  let phaseOffset ← base % stride
  let priorFlag ← (do
    if first == 0 then return (0 : Val Int32)
    else
      let flag ← job.boxes[first - 1].flagged
      return flag : Prog IR.Nbt.readGrade Int32)
  let last := stride - 4
  let offset := I32.min (phaseOffset + 4) last
  let width2 ← (do
    if phaseOffset < last then return ((width - inset) * 2)
    else return (width * 2) : Prog .pure Int32)
  return {first := first, priorFlag := priorFlag, targetOffset := offset, width2 := width2, preds := preds}

@[mcfunction]
private def forward (job : Val (Nbt.Ref Job)) (s : Val (Nbt.Ref Arena))
    (n phases width inset profile policy : Val Int32) : Prog grade Int32 := do
  let stride := phases * 4
  init.call s ((n + 1) * stride)
  let tracking ← Measures.trackingEnabled job
  let empty ← Measures.zero
  let reset ← (do
    return {stop := 0, line := empty} : Prog .pure Window)
  let zero ← (do return {tight := 0, normal := 0, loose := 0, veryLoose := 0} : Prog .pure Predecessors)
  let idle ← (do
    return {first := 0, priorFlag := 0, targetOffset := 0, width2 := 0,
            preds := zero} : Prog .pure Active)
  -- A single tail loop keeps the group and its prefix in registers. Index
  -- -1 enters the next group. A nonnegative index extends its candidate.
  -- All edges go strictly forward, so no group at or beyond frontier is
  -- reachable once the outer scan catches up.
  -- Store the final frontier once. A Unit tail loop lets Oria reuse the
  -- activation on every edge, including when the next group is unreachable.
  let rec loop (base frontier i : Val Int32) (g : Val Active) (line : Val Measures)
      (skipped : Val Window) : Prog grade Unit := do
    if i < 0 then
      Task.checkpoint
      if base >= n * stride || base >= frontier then
        (Nbt.set s Arena.Nbt.frontier (.i32 frontier)).ignore
      else
        let a ← s.cells[base].cost
        let b ← s.cells[base + 1].cost
        let c ← s.cells[base + 2].cost
        let d ← s.cells[base + 3].cost
        if I32.min (I32.min a b) (I32.min c d) >= I32.lit Fitness.unreachable then
          loop (base + 4) frontier (-1) g skipped.line skipped
        else
          let active ← group job base stride width inset a b c d
          -- Inset phases may share a start. Keep the last reachable
          -- prefix through empty groups, but reset on a narrower measure
          -- or a jump of more than one box.
          let reuse := tracking && policy == 0 && skipped.stop > active.first && g.width2 <= active.width2
          if reuse && g.first == active.first then
            loop base frontier skipped.stop active skipped.line skipped
          else if reuse && g.first + 1 == active.first then
            let outgoing ← Fragment.read (active.first - 1)
            let head ← Fragment.read active.first
            let tail ← Measures.dropFirst outgoing skipped.line
            let start ← Measures.dropGlue head tail
            let carry ← Window.Obj.Ctor.mk skipped.stop start
            loop base frontier skipped.stop active start carry
          else
            let start ← Measures.zero
            let fresh ← Window.Obj.Ctor.mk active.first start
            loop base frontier active.first active start fresh
    else
      Task.checkpoint
      let next ← Measures.addBox job i (i == g.first) tracking line
      let penalty := next.penalty
      let natural ← advance profile next
      let stop := i + 1
      -- The minimum advance without the optional suffix is monotone.
      if natural - next.joints - 2 * next.shrink > g.width2 ||
          (policy == 1 && natural > g.width2) then
        loop (base + 4) frontier (-1) g skipped.line skipped
      else if penalty >= 10000 && stop < n then loop base frontier stop g next skipped
      else
        let finished ← (do
          if !tracking then Measures.atBreak job stop n next
          else if stop < n && penalty == I32.lit Plain.hyphen.penalty then
            return {next with
              normal2 := next.normal2 + I32.lit Plain.hyphen.suffixNormal2
              uniform2 := next.uniform2 + I32.lit Plain.hyphen.suffixUniform2}
          else return next : Prog IR.Nbt.readGrade Measures)
        let required ← advance profile finished
        let slack2 := g.width2 - required
        let hardEnd ← (do
          if penalty <= -10000 then
            (Nbt.readI32 job ((Job.Nbt.boxes.at i).then Box.Nbt.paragraphEnd)).getD (I32.lit 0)
          else return (0 : Val Int32) : Prog IR.Nbt.readGrade.handled Int32)
        let mode ← (do
          if (stop == n || hardEnd != 0) && policy != 1 then return (3 : Val Int32)
          else return policy : Prog .pure Int32)
        let done := penalty <= -10000 || stop == n
        let short := mode == 0 && slack2 > 2 * next.stretch + I32.max next.joints (I32.lit 1)
        if short || slack2 < 0 - 2 * next.shrink - next.joints || (mode == 1 && slack2 < 0) then
          -- Remember only a contiguous prefix of short endpoints. Its measures
          -- exclude the optional suffix, which is fixed at each endpoint.
          if done then loop (base + 4) frontier (-1) g skipped.line skipped
          else if tracking && short && skipped.stop == i then
            let carry ← Window.Obj.Ctor.mk stop next
            loop base frontier stop g next carry
          else loop base frontier stop g next skipped
        else
          Task.checkpoint
          let extra := slack2 - 2 * next.stretch
          let target := stop * stride + g.targetOffset
          let limit := I32.max frontier (target + 4)
          let other2 ← (do
            if profile == 2 then return (g.width2 - I32.min finished.normal2 finished.uniform2)
            else return slack2 : Prog .pure Int32)
          if mode == 2 && tracking && extra > 1 then
            loose s g.preds.veryLoose base target extra (other2 - 2 * next.stretch)
              next.stretch next.joints penalty g.priorFlag
            loop base limit stop g next skipped
          else
            let p ← (do if done then return (0 : Val Int32) else return penalty : Prog .pure Int32)
            let flagCost ← (do
              if g.priorFlag != 0 && stop < n && hardEnd == 0 then
                let flagged ← job.boxes[stop - 1].flagged
                if flagged != 0 then return I32.lit Fitness.consecutiveCost
              return (0 : Val Int32) : Prog IR.Nbt.readGrade Int32)
            offer s g.preds base target slack2 other2 next.stretch next.shrink next.joints mode p flagCost
            if done then loop (base + 4) limit (-1) g skipped.line skipped
            else loop base limit stop g next skipped
  loop 0 4 (-1) idle empty reset
  let limit ← s.frontier
  let farthest ← (limit - 4) / stride
  if farthest < n then return (0 - (farthest + 1))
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
    -- Plain.prepare checked the variable metrics when emitting each word.
    -- Cache hits reuse only a successfully published set of fragments.
    let source ← job.manuscript
    let invalid ← (do
      if source == 5 then return (-1 : Val Int32)
      else validate.call job n : Prog _ Int32)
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
