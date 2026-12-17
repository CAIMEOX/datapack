module

public import Typesetting.Document
public import Typesetting.RichText
meta import Typesetting.Document
meta import Typesetting.RichText
public import Typesetting.Manuscript
public import Typesetting.Plain
public import Typesetting.Render
public import Typesetting.Solver
public import Oria.Std.Manifest
meta import Oria
meta import Oria.Datapack
meta import Typesetting.Manuscript
meta import Typesetting.Plain
meta import Typesetting.Render
meta import Typesetting.Solver

namespace Typesetting.Workflow

open Oria Oria.Std Oria.Std.Command.Arg

/-- Editable production parameters in typesetting:layout input. Width is the inner measure. -/
public structure Input where
  hyphenation : Int32 := 1
  manuscript : Int32 := 0
  quantity : Int32 := 16
  profile : Int32 := 0
  width : Int32 := 114
  target : Int32 := 0
  inset : Int32 := 0
  insetLines : Int32 := 0
  deriving Nbt.Repr, Inhabited

/-- Revision equality is checked again immediately before publication and delivery. -/
public structure Control where
  revision : Int32 := 0
  status : Int32 := 0
  delivered : Int32 := 0
  failedAt : Int32 := -1
  problem : Int32 := 0
  deriving Nbt.Repr, Inhabited, DecidableEq

@[expose] public def input : Nbt.Global Input := Nbt.Global.init "layout" (.key "input") {}
@[expose] public def control : Nbt.Global Control := Nbt.Global.init "layout" (.key "control") {}
private def custom : Nbt.Global (Array Box) := Nbt.Global.init "layout" (.key "custom") #[]
private def pending : Nbt.Global Job := Nbt.Global.init "layout" (.key "pending") {}

/-- The task launcher must run outside the ordinary entry's execution phase. Std has no
schedule wrapper, so declare this single, fixed, one-tick vanilla command in its catalog. -/
@[expose] public def schedule : Oria.Command.Ref {schema := [], req := Req.none, eff := Eff.world} :=
  {key := `typesetting.scheduleWork, template := .positional ["schedule", "function", "typesetting:work", "1t", "replace"]}

/-- Schedule the single deferred launcher for the pending request. -/
@[expose] public def wake := (Oria.Command.emit (schedule.call .nil)).ignore

private def captureGrade : Grade :=
  ⟨Req.none, Eff.memoryRead ||| Eff.memoryWrite ||| Eff.world ||| Eff.scoreboardRead ||| Eff.random ||| Eff.failure⟩

/-- Supply the optional glue, penalty and suffix fields while freezing the author's boxes.
Missing required advances are carried as invalid widths for the solver's diagnostic. -/
@[mcfunction]
private def captureBoxes (count : Val Int32) : Prog captureGrade Unit := do
  let source : DataTarget := .storage "typesetting:layout"
  let rec loop (i : Val Int32) : Prog captureGrade Unit := do
    if i >= count then return Val.unit
    else
      let suffix := ((Nbt.Access.root.at i).then Box.Nbt.suffix).at (I32.lit 0)
      let discretionary ← (Nbt.snapshot custom suffix).isSuccess
      if discretionary then
        Nbt.append pending Job.Nbt.boxes (.literal {
          normal2 := -1, uniform2 := -1, suffixNormal2 := -1, suffixUniform2 := -1})
      else Nbt.append pending Job.Nbt.boxes (.literal {normal2 := -1, uniform2 := -1})
      (Data.modify source (((Nbt.Path.key "pending").field "boxes").at (.dynamic i)) .merge
        (.from source (some ((Nbt.Path.key "custom").at (.dynamic i))))).ignore
      (Nbt.set pending ((Job.Nbt.boxes.at i).then Box.Nbt.paragraphEnd) (.i32 0)).ignore
      loop (i + 1)
  loop 0

/-- Advance the request number, reserving zero for the initial state. -/
@[expose] public def nextRevision (old : Val Int32) : Prog .pure Int32 :=
  Prog.branch (I32.eq old (I32.lit 2147483647)) (Prog.pure (I32.lit 1))
    (Prog.pure (I32.add old (I32.lit 1)))

/-- Snapshot the draft synchronously. A subsequent request replaces the pending revision. -/
@[mcfunction]
public def submit := show Prog _ Int32 from do
  let old ← control.revision
  let rev ← nextRevision old
  let invalid := I32.lit (-1)
  let id ← (Nbt.readI32 input Input.Nbt.manuscript).getD invalid
  let qty ← (Nbt.readI32 input Input.Nbt.quantity).getD invalid
  let font ← (Nbt.readI32 input Input.Nbt.profile).getD invalid
  let t ← (Nbt.readI32 input Input.Nbt.target).getD invalid
  let width ← (Nbt.readI32 input Input.Nbt.width).getD invalid
  let indent ← (Nbt.readI32 input Input.Nbt.inset).getD invalid
  let rows ← (Nbt.readI32 input Input.Nbt.insetLines).getD invalid
  let language ← (Nbt.readI32 input Input.Nbt.hyphenation).getD (I32.lit 1)
  (Nbt.set pending Job.Nbt.revision (.i32 rev)).ignore
  (Nbt.set pending Job.Nbt.target (.i32 t)).ignore
  (Nbt.set pending Job.Nbt.manuscript (.i32 id)).ignore
  (Nbt.set pending Job.Nbt.quantity (.i32 qty)).ignore
  (Nbt.set pending Job.Nbt.profile (.i32 font)).ignore
  (Nbt.set pending Job.Nbt.hyphenation (.i32 language)).ignore
  let w ← (do
    if t == 1 then return (114 : Val Int32)
    else if t == 3 then return (90 : Val Int32)
    else if t == 4 then return (60 : Val Int32)
    else return width : Prog .pure Int32)
  (Nbt.set pending Job.Nbt.width (.i32 w)).ignore
  let centered ← (do
    if t == 3 || t == 4 then return (1 : Val Int32) else return 0 : Prog .pure Int32)
  (Nbt.set pending Job.Nbt.centered (.i32 centered)).ignore
  if t == 0 && id < 6 then
    (Nbt.set pending Job.Nbt.inset (.i32 indent)).ignore
    (Nbt.set pending Job.Nbt.insetLines (.i32 rows)).ignore
  else
    (Nbt.set pending Job.Nbt.inset (.i32 0)).ignore
    (Nbt.set pending Job.Nbt.insetLines (.i32 0)).ignore
  (Nbt.set control Control.Nbt.revision (.i32 rev)).ignore
  (Nbt.set control Control.Nbt.failedAt (.i32 (-1))).ignore
  (Nbt.set control Control.Nbt.problem (.i32 0)).ignore
  (Nbt.clear pending Job.Nbt.boxes).ignore
  (Nbt.clear pending Job.Nbt.sourcePages).ignore
  if t < 0 || t > 4 || id < 0 || id > 7 || qty < 1 || qty > 999 || font < 0 || font > 2 ||
      (id >= 5 && (language < 0 || language > 2)) ||
      w < 1 || w > 256 || (t == 0 && id < 6 && (indent < 0 || indent >= w || rows < 0 || rows > 8)) then
    (Nbt.set control Control.Nbt.status (.i32 3)).ignore
  else
    if id == 4 then
      let n ← (Nbt.length custom Nbt.Access.root).orElse (Prog.pure (I32.lit 0))
      if n < 1 || n > I32.lit (Int32.ofNat maxBoxes) then
        (Nbt.set control Control.Nbt.status (.i32 3)).ignore
        return rev
      captureBoxes.call n
    else if id == 5 then (Nbt.copy pending Job.Nbt.sourcePages Plain.pages Nbt.Access.root).ignore
    else if id >= 6 then
      -- The worker must never consult a mutable document after submission.
      let target : DataTarget := .storage "typesetting:layout"
      let path := (Nbt.Path.key "pending").field "boxes"
      if id == 7 then
        (Data.modify target path .set (.ofNbt RichText.sample)).ignore
      else (Data.modify target path .set (.from target (some (.key "document")))).ignore
      let n ← (Nbt.length pending Job.Nbt.boxes).getD (I32.lit 0)
      if n < 1 || n > 256 then
        (Nbt.set control Control.Nbt.status (.i32 3)).ignore
        return rev
    (Nbt.set control Control.Nbt.status (.i32 1)).ignore
    wake
  return rev

-- A custom draft comes from external NBT. Typed accessors describe the intended
-- representation; native "data get" also returns a length for strings and compounds.
private structure RunCheck where
  runs : Array Span := #[]
  scalar : String := ""
  character : String := ""
  deriving Nbt.Repr

private def isString (buf : Val (Nbt.Ref RunCheck)) (field : Nbt.Access (Val Int32) RunCheck String) :=
  show Prog _ Bool from do
    let present ← (Nbt.snapshot buf field).isSuccess
    if !present then return Oria.Bool.lit false
    -- Convert to a native StringTag, then compare it to the original tag.
    -- A number may stringify successfully but is still a different NBT type.
    (Nbt.set buf RunCheck.Nbt.scalar (.literal "")).ignore
    (Nbt.sliceString buf RunCheck.Nbt.scalar buf field .all).ignore
    let differs ← (Nbt.copy buf RunCheck.Nbt.scalar buf field).isSuccess
    return !differs

@[mcfunction]
private def singleLine (buf : Val (Nbt.Ref RunCheck)) (idx : Val Int32) : Prog grade Bool := do
  let text := (RunCheck.Nbt.runs.at idx).then Span.Nbt.text
  let size ← Nbt.stringLength buf text
  let rec scan (i : Val Int32) : Prog grade Bool := do
    if i >= size then return Oria.Bool.lit true
    else
      Task.checkpoint
      (Nbt.set buf RunCheck.Nbt.character (.literal "\n")).ignore
      let other ← (Nbt.sliceString buf RunCheck.Nbt.character buf text (.between i (i + 1))).isSuccess
      if !other then return Oria.Bool.lit false
      else scan (i + 1)
  scan 0

@[mcfunction]
private def validateRuns (buf : Val (Nbt.Ref RunCheck)) (allowEmpty : Val Bool) : Prog grade Bool := do
  let count ← Nbt.length buf RunCheck.Nbt.runs
  if count <= 0 then
    let different ← (Nbt.clear buf RunCheck.Nbt.runs).isSuccess
    return allowEmpty && !different
  let rec inspect (i : Val Int32) : Prog grade Bool := do
    if i >= count then return Oria.Bool.lit true
    else
      Task.checkpoint
      let run := RunCheck.Nbt.runs.at i
      let validText ← isString buf (run.then Span.Nbt.text)
      if !validText then return Oria.Bool.lit false
      let children ← (Nbt.getAt buf run (.key "extra")).isSuccess
      if children then return Oria.Bool.lit false
      let oneLine ← singleLine.call buf i
      if !oneLine then return Oria.Bool.lit false
      let font := run.then Span.Nbt.font
      let named ← (Nbt.snapshot buf font).isSuccess
      if named then
        let validFont ← isString buf font
        if !validFont then return Oria.Bool.lit false
      let bold := run.then Span.Nbt.bold
      let styled ← (Nbt.snapshot buf bold).isSuccess
      if styled then
        let raw ← Nbt.snapshot buf bold
        let flag ← (Nbt.toI32 (Nbt.asData raw)).getD (I32.lit (-1))
        if flag < 0 || flag > 1 then return Oria.Bool.lit false
      inspect (i + 1)
  inspect 0

private def checkList (buf : Val (Nbt.Ref RunCheck)) (job : Val (Nbt.Ref Job))
    (field : Nbt.Access (Val Int32) Job (Array Span)) (allowEmpty : Bool) : Prog grade Bool := do
  (Nbt.clear buf RunCheck.Nbt.runs).ignore
  (Nbt.copy buf RunCheck.Nbt.runs job field).ignore
  validateRuns.call buf (Oria.Bool.lit allowEmpty)

@[mcfunction]
private def checkSpans (job : Val (Nbt.Ref Job)) : Prog grade Bool := do
  let n ← Nbt.length job Job.Nbt.boxes
  let buf ← Nbt.alloc ({} : RunCheck)
  let rec loop (i : Val Int32) : Prog grade Bool := do
    if i >= n then return Oria.Bool.lit true
    else
      Task.checkpoint
      let box := Job.Nbt.boxes.at i
      let body ← checkList buf job (box.then Box.Nbt.spans) false
      let suffix ← checkList buf job (box.then Box.Nbt.suffix) true
      if !body || !suffix then
        (Nbt.set job Job.Nbt.failedAt (.i32 i)).ignore
        return Oria.Bool.lit false
      let suffixCount ← Nbt.length job (box.then Box.Nbt.suffix)
      if suffixCount == 0 then
        let normal ← job.boxes[i].suffixNormal2
        let uniform ← job.boxes[i].suffixUniform2
        if normal != 0 || uniform != 0 then
          (Nbt.set job Job.Nbt.failedAt (.i32 i)).ignore
          return Oria.Bool.lit false
      loop (i + 1)
  loop 0

-- Output adapters with identical geometry can share a plan. A change of
-- target still requires new components, including dialog and wall padding.
@[mcfunction]
private def reuseLines (job : Val (Nbt.Ref Job)) := show Prog _ Bool from do
  let width ← job.width
  let oldWidth ← published.width
  let profile ← job.profile
  let oldProfile ← published.profile
  let centered ← job.centered
  let oldCentered ← published.centered
  let inset ← job.inset
  let oldInset ← published.inset
  let rows ← job.insetLines
  let oldRows ← published.insetLines
  if width != oldWidth || profile != oldProfile || centered != oldCentered ||
      inset != oldInset || rows != oldRows then return Oria.Bool.lit false
  (Nbt.copy job Job.Nbt.lines published Job.Nbt.lines).isSuccess

@[mcfunction]
private def solveAndRender (job : Val (Nbt.Ref Job)) : Prog grade Bool := do
  let ok ← Solver.solve.call job
  if ok then Render.compose.call job
  return ok

-- All hits copy into the new task's private snapshot. Even an identical
-- reprint must publish its own request number and go through normal delivery.
@[mcfunction]
private def plainLayout (job : Val (Nbt.Ref Job)) : Prog grade Bool := do
  let same ← (Plain.sameSource.call job).getD (Oria.Bool.lit false)
  if same then
    Task.checkpoint
    let language ← job.hyphenation
    let priorLanguage ← published.hyphenation
    if language != priorLanguage then
      let valid ← Plain.rehyphenate.call job
      if !valid then return Oria.Bool.lit false
      return ← solveAndRender.call job
    -- The frozen plain draft starts with empty boxes, lines and rows.
    let hit ← (Nbt.copy job Job.Nbt.boxes published Job.Nbt.boxes).isSuccess
    if hit then
      let ready ← (reuseLines.call job).getD (Oria.Bool.lit false)
      if !ready then return ← solveAndRender.call job
      let target ← job.target
      let priorTarget ← published.target
      if target == priorTarget then
        let copied ← (Nbt.copy job Job.Nbt.rendered published Job.Nbt.rendered).isSuccess
        if copied then return Oria.Bool.lit true
      Render.compose.call job
      return Oria.Bool.lit true
  let valid ← Plain.prepare.call job
  if !valid then return Oria.Bool.lit false
  solveAndRender.call job

@[mcfunction]
private def typeset (job : Val (Nbt.Ref Job)) : Prog grade Bool := do
  let id ← job.manuscript
  if id >= 6 then
    (Nbt.set job Job.Nbt.problem (.i32 5)).ignore
    let ok ← Document.compose.call job
    if ok then (Nbt.set job Job.Nbt.problem (.i32 0)).ignore
    return ok
  if id == 5 then
    let ok ← plainLayout.call job
    if ok then Plain.stamp job
    return ok
  if id == 4 then
    let valid ← checkSpans.call job
    if !valid then return Oria.Bool.lit false
  else Manuscript.prepare.call job
  solveAndRender.call job

/-- Read the live request at publication time. A pending request with a different number
requeues work; a matching pending request may publish its result. -/
@[expose] public def withCurrentRevision {g h : Grade} (rev : Val Int32)
    (stale : Prog g Unit) (current : Prog h Unit) :=
  (Nbt.readI32 control Control.Nbt.revision).bind fun newest =>
    (Nbt.readI32 control Control.Nbt.status).bind fun status =>
      Prog.branch (I32.eq status (I32.lit 1))
        (Prog.branch (I32.eq newest rev) current stale)
        (Prog.pure Val.unit)

/-- Copy the completed layout and publish status two, or record the layout diagnostic. -/
@[expose] public def recordLayoutResult (job : Val (Nbt.Ref Job)) (ok : Val Bool) := show Prog _ Unit from do
  if ok then
    (Nbt.copy published Nbt.Access.root job Nbt.Access.root).ignore
    (Nbt.set control Control.Nbt.status (.i32 2)).ignore
  else
    let pos ← job.failedAt
    let problem ← (Nbt.readI32 job Job.Nbt.problem).getD (I32.lit 0)
    (Nbt.set control Control.Nbt.problem (.i32 problem)).ignore
    (Nbt.set control Control.Nbt.failedAt (.i32 pos)).ignore
    (Nbt.set control Control.Nbt.status (.i32 3)).ignore

/-- The revision check and the result update share one synchronous invocation. -/
@[mcfunction, expose]
public def finish (job : Val (Nbt.Ref Job)) (rev : Val Int32) (ok : Val Bool) :=
  withCurrentRevision rev wake (recordLayoutResult job ok)

/-- The compiler-inferred effect row excludes suspension throughout the whole finish helper. -/
public theorem finish_synchronous : finish.signature.grade.canSuspend = false := by decide

/-- Take a task-owned copy of the pending layout before the solver can park. -/
public def snapshotPending := show Prog _ (Nbt.Ref Job) from do
  let job ← Nbt.alloc ({} : Job)
  (Nbt.copy job Nbt.Access.root pending Nbt.Access.root).ignore
  return job

/-- Run the possibly suspending layout solver and capture layout failure. -/
public def layoutSnapshot (job : Val (Nbt.Ref Job)) :=
  (typeset.call job).orElse (Prog.pure (Oria.Bool.lit false))

/-- Public cooperative runner, resumed in server context with its own arena. -/
@[mcfunction, expose]
public def work : Prog grade Unit := do
  let status ← Nbt.readI32 control Control.Nbt.status
  if I32.eq status (I32.lit 1) then
    let job ← snapshotPending
    let rev ← Nbt.readI32 job Job.Nbt.revision
    let ok ← layoutSnapshot job
    finish.call job rev ok

/-- A reload retires the old task pool. Resume an outstanding request using its snapshot. -/
@[mcfunction]
public def resume := show Prog _ Unit from do
  Plain.invalidate
  let status ← control.status
  if status != 1 && status != 2 then return Val.unit
  if status == 2 then
    let rev ← control.revision
    let doneRev ← control.delivered
    if doneRev == rev then return Val.unit
  -- A dialog pending across an upgrade may still carry the old sign alignment policy.
  let target ← pending.target
  let centered ← pending.centered
  if target == 2 && centered != 0 then
    (Nbt.set pending Job.Nbt.centered (.i32 0)).ignore
    (Nbt.set control Control.Nbt.status (.i32 1)).ignore
    wake
  else if status == 1 then wake

public def register : Datapack.Builder Unit := do
  Datapack.global input
  Datapack.global control
  Datapack.global custom
  Datapack.global pending
  Datapack.global published
  Datapack.task "work" work.ref
  Datapack.onLoad resume.ref

end Typesetting.Workflow
