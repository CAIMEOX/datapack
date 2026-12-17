module

public import Typesetting.Figures
public meta import Typesetting.Figures
public import Typesetting.Plain
public meta import Typesetting.Plain
public import Typesetting.Render
public meta import Typesetting.Render
public import Typesetting.Solver
public meta import Typesetting.Solver
meta import Oria

namespace Typesetting.Document

open Oria Oria.Std Figures
set_option maxHeartbeats 6000000

-- Incoming paragraphs travel in the frozen box list. Use native NBT copies
-- throughout so that color, italic and object contents survive. Publication
-- replaces that input with measured boxes and a physical line plan.
private abbrev Runs := Array Span
private def firstRun : Nbt.Access (Val Int32) Runs Span := Nbt.Access.root.at (I32.lit 0)
private def has (runs : Val (Nbt.Ref Runs)) (pattern : Nbt.Value .compound) :=
  (Nbt.getAt runs .root ⟨.matching (.static pattern), []⟩).isSuccess

@[mcfunction]
private def face (runs : Val (Nbt.Ref Runs)) := show Prog _ Int32 from do
  let named ← (Nbt.snapshot runs (firstRun.then Span.Nbt.font)).isSuccess
  if !named then return (0 : Val Int32)
  let normal ← has runs (nbt% {font:"minecraft:default"})
  if normal then return (0 : Val Int32)
  let uniform ← has runs (nbt% {font:"minecraft:uniform"})
  if uniform then return (1 : Val Int32)
  let pinned ← has runs (nbt% {font:"typesetting:normal"})
  if pinned then return (2 : Val Int32)
  return (-1)

private def prop (runs : Val (Nbt.Ref Runs)) (name : String) :=
  (Nbt.getAt runs firstRun (.key name)).isSuccess

-- Numeric options use native scale-one conversion. A string's UTF-16
-- length must never silently select a figure or become a margin.
private def option (value : Val (Nbt.Data (some .compound))) (key : String)
    (fallback : Val Int32) : Prog .failure Int32 := do
  let present ← (Nbt.measure value (some (.key key))).isSuccess
  if present then Nbt.numberAt value (.key key)
  else return fallback

@[mcfunction]
private def appendObject (part : Val (Nbt.Ref Job)) (runs : Val (Nbt.Ref Runs))
    (lib : Val (Nbt.Ref Library)) (prior icon : Val Int32) : Prog IR.Nbt.copyGrade Unit := do
  let i ← Nbt.length part Job.Nbt.boxes
  if i >= I32.lit (Int32.ofNat maxBoxes) then Prog.fail
  let glue ← Plain.runGlue.call part prior 1
  if icon > 0 then
    Nbt.appendFrom part Job.Nbt.boxes lib (Library.Nbt.icons.at (icon-1))
  else
    let atlas ← has runs (nbt% {type:"object",object:"atlas"})
    let player ← has runs (nbt% {type:"object",object:"player"})
    let sprite ← prop runs "sprite"
    let head ← prop runs "player"
    if !(atlas && sprite || player && head) then Prog.fail
    Nbt.append part Job.Nbt.boxes (.literal {normal2 := 16, uniform2 := 16})
    Nbt.copy part ((Job.Nbt.boxes.at i).then Box.Nbt.spans) runs .root
  let b := Job.Nbt.boxes.at i
  if glue == 1 then
    (Nbt.set part (b.then Box.Nbt.gap) (.i32 4)).ignore
    (Nbt.set part (b.then Box.Nbt.stretch) (.i32 5)).ignore
    (Nbt.set part (b.then Box.Nbt.shrink) (.i32 2)).ignore
  else if glue == 2 then (Nbt.set part (b.then Box.Nbt.stretch) (.i32 1)).ignore

@[mcfunction]
private def prepare (part : Val (Nbt.Ref Job)) (source : Val (Nbt.Ref Box))
    (lib : Val (Nbt.Ref Library)) (offset : Val Int32) : Prog grade Int32 := do
  let count ← Nbt.length source Box.Nbt.spans
  if count > 256 then Prog.fail
  let runs ← Nbt.alloc (#[] : Runs)
  let rec loop (i prior used : Val Int32) : Prog grade Int32 := do
    if i >= count then return used
    else
      Task.checkpoint
      (Nbt.clear runs .root).ignore
      Nbt.appendFrom runs .root source (Box.Nbt.spans.at i)
      let nested ← prop runs "extra"
      if nested then Prog.fail
      let obj ← prop runs "object"
      let raw ← Nbt.snapshot runs firstRun
      let icon ← option (Nbt.asData raw) "icon" 0
      let typed ← prop runs "type"
      let text ← prop runs "text"
      if icon < 0 || (obj && icon > 0) || (!obj && typed) ||
          ((obj || icon > 0) && text) then Prog.fail
      if obj || icon > 0 then
        appendObject.call part runs lib prior icon
        loop (i+1) 1 used
      else
        let size ← Nbt.stringLength runs (firstRun.then Span.Nbt.text)
        if used + size > 4096 then Prog.fail
        let font ← face.call runs
        let strong ← has runs (nbt% {bold:true})
        let regular ← has runs (nbt% {bold:false})
        let styled ← prop runs "bold"
        let italic ← has runs (nbt% {italic:true})
        let upright ← has runs (nbt% {italic:false})
        let slant ← prop runs "italic"
        if font < 0 || (styled && !strong && !regular) || (slant && !italic && !upright) then Prog.fail
        let bold ← (do if strong then return (1 : Val Int32) else return 0 : Prog .pure Int32)
        let last ← Plain.appendRun.call part runs prior font bold used
        if last < 0 then Prog.fail
        loop (i+1) last (used + size)
  loop 0 (-1) offset

@[mcfunction]
private def shapeFor (source : Val (Nbt.Ref Box)) (lib : Val (Nbt.Ref Library))
    (target width : Val Int32) : Prog IR.Nbt.readGrade Shape := do
  let raw ← Nbt.snapshot source .root
  let id ← option (Nbt.asData raw) "image" 0
  if id == 0 then return {image := 0, width := 0, rows := 0, gap := 0, side := 0}
  if id < 1 || target > 2 then Prog.fail
  let w ← lib.figures[id-1].width
  let h ← lib.figures[id-1].height
  let gap ← option (Nbt.asData raw) "gap" 4
  let bottom ← option (Nbt.asData raw) "bottom" 2
  let side ← option (Nbt.asData raw) "side" 1
  if w > width || gap < 0 || gap > 32 || side < 1 || side > 3 || bottom < 0 || bottom > 32 then Prog.fail
  let pitch ← (do if target == 0 then return (10 : Val Int32) else return 9 : Prog .pure Int32)
  let rows ← (h + bottom + pitch - 1) / pitch
  if (target == 0 && rows > I32.lit Render.rowsPerPanel) || rows > I32.lit Render.rowsPerPage then Prog.fail
  let placement ← (do
    if w + gap >= width || rows > 8 then return I32.lit block
    else return side : Prog .pure Int32)
  return {image := id, width := w, rows := rows, gap := gap, side := placement}

-- A float has the same reduced measure on either edge. If even the
-- ragged pass fails, put the image above the paragraph and try full width.
@[mcfunction]
private def plan (part : Val (Nbt.Ref Job)) (request : Val Shape) : Prog grade Shape := do
  let count ← Nbt.length part Job.Nbt.boxes
  if count == 0 then return {request with side := I32.lit block}
  if request.rows > 0 && request.side != I32.lit block then
    (Nbt.set part Job.Nbt.inset (.i32 (request.width + request.gap))).ignore
    (Nbt.set part Job.Nbt.insetLines (.i32 request.rows)).ignore
    let ok ← Solver.solve.call part
    if ok then return request
    (Nbt.set part Job.Nbt.inset (.i32 0)).ignore
    (Nbt.set part Job.Nbt.insetLines (.i32 0)).ignore
  let ok ← Solver.solve.call part
  if !ok then Prog.fail
  if request.rows == 0 then return request
  else return {request with side := I32.lit block}

private def extra (row : Val Int32) := (Job.Nbt.rendered.at row).then TextLine.Nbt.extra

@[mcfunction]
private def strip (out : Val (Nbt.Ref Job)) (lib : Val (Nbt.Ref Library)) (shape : Val Shape)
    (target row i : Val Int32) : Prog IR.Nbt.copyGrade Unit := do
  let asset := Library.Nbt.figures.at (shape.image - 1)
  let ok ← (do
    if target == 0 then
      (Nbt.appendFrom out (extra row) lib (asset.then (Asset.Nbt.wall.at i))).isSuccess
    else (Nbt.appendFrom out (extra row) lib (asset.then (Asset.Nbt.page.at i))).isSuccess
    : Prog _ Bool)
  -- Bottom clearance can require an extra empty strip.
  if !ok then Render.pad out row shape.width

@[mcfunction]
private def emptyLine (out : Val (Nbt.Ref Job)) (cursor : Val Int32) : Prog IR.Nbt.writeGrade Unit := do
  Nbt.append out Job.Nbt.lines (.literal ⟨0, 0, 0, 0, 0⟩)
  let last := Job.Nbt.lines.at (-1)
  (Nbt.set out (last.then Line.Nbt.first) (.i32 cursor)).ignore
  (Nbt.set out (last.then Line.Nbt.stop) (.i32 cursor)).ignore
  Nbt.append out Job.Nbt.rendered (.literal ({} : TextLine))

/-- Merge the solver's local breakpoints into one physical page plan. A
reserved row has an empty box interval. A short paragraph still occupies
the full figure band, including its final clearance. -/
@[mcfunction]
private def place (out part : Val (Nbt.Ref Job)) (lib : Val (Nbt.Ref Library))
    (shape : Val Shape) (width target : Val Int32) : Prog grade Unit := do
  let base ← Nbt.length out Job.Nbt.boxes
  let cursor ← Nbt.length out Job.Nbt.lines
  let count ← Nbt.length part Job.Nbt.lines
  let boxes ← Nbt.length part Job.Nbt.boxes
  let capacity ← (do
    if target == 0 then return I32.lit Render.rowsPerPanel
    else if target == 1 then return I32.lit Render.rowsPerPage
    else return (0 : Val Int32) : Prog .pure Int32)
  let pad ← padding cursor shape.rows capacity
  let top ← (do if shape.side == I32.lit block then return shape.rows else return (0 : Val Int32) : Prog .pure Int32)
  let height := I32.max (I32.lit 1) (I32.max shape.rows (top + count))
  if base + boxes > 256 || cursor + height + pad > 256 then Prog.fail
  (Nbt.appendAll out Job.Nbt.boxes part Job.Nbt.boxes).ignore
  Task.forRange 0 pad fun i => do
    emptyLine.call out base
    Render.pad out (cursor + i) width
  let rec row (i : Val Int32) : Prog grade Unit := do
    if i >= height then return Val.unit
    else
      Task.checkpoint
      let line := i - top
      let dest := cursor + pad + i
      let geometry ← slot width shape i
      let hasText := line >= 0 && line < count
      if hasText then
        let a ← part.lines[line].first
        let b ← part.lines[line].stop
        Nbt.appendFrom out Job.Nbt.lines part (Job.Nbt.lines.at line)
        let plan := Job.Nbt.lines.at dest
        (Nbt.set out (plan.then Line.Nbt.first) (.i32 (base + a))).ignore
        (Nbt.set out (plan.then Line.Nbt.stop) (.i32 (base + b))).ignore
        (Nbt.set out (plan.then Line.Nbt.indent) (.i32 geometry.x)).ignore
        Nbt.append out Job.Nbt.rendered (.literal ({} : TextLine))
      else if line < 0 then emptyLine.call out base
      else emptyLine.call out (base + boxes)
      if i < shape.rows && shape.side != I32.lit right then
        Render.pad out dest geometry.imageX
        strip.call out lib shape target dest i
        if shape.side == I32.lit block then Render.pad out dest (width - geometry.imageX - shape.width)
        else Render.pad out dest shape.gap
      if hasText then (Nbt.appendAll out (extra dest) part (extra line)).ignore
      else Render.pad out dest geometry.width
      if i < shape.rows && shape.side == I32.lit right then
        -- The ragged margin precedes visible ink here. It is an internal
        -- two-face spacer, not the trailing frame of the physical row.
        let padded ← (Nbt.getAt out (extra dest)
          ⟨.matching (.static (nbt% {font:"typesetting:line_end"})), []⟩).isSuccess
        if padded then
          Nbt.set out (((extra dest).at (-1)).then Span.Nbt.font) (.literal "typesetting:profile_space")
        Render.pad out dest shape.gap
        strip.call out lib shape target dest i
      row (i+1)
  row 0

@[mcfunction]
public def compose (out : Val (Nbt.Ref Job)) : Prog grade Bool := do
  let source ← Nbt.alloc (#[] : Array Box)
  Nbt.copy source .root out Job.Nbt.boxes
  (Nbt.clear out Job.Nbt.boxes).ignore
  (Nbt.clear out Job.Nbt.lines).ignore
  (Nbt.clear out Job.Nbt.rendered).ignore
  let count ← Nbt.length source .root
  let target ← out.target
  let width ← out.width
  let lib ← Nbt.alloc library
  let rec loop (i offset : Val Int32) : Prog grade Bool := do
    if i >= count then return Oria.Bool.lit true
    else
      Task.checkpoint
      (Nbt.set out Job.Nbt.failedAt (.i32 i)).ignore
      let paragraph ← Nbt.alloc ({} : Box)
      (Nbt.copy paragraph .root source (Nbt.Access.root.at i)).ignore
      let request ← shapeFor.call paragraph lib target width
      -- Book floats need a complete frame before a right-hand strip too.
      let part ← Nbt.alloc ({manuscript := 6, target := 2} : Job)
      (Nbt.copy part Job.Nbt.width out Job.Nbt.width).ignore
      (Nbt.copy part Job.Nbt.profile out Job.Nbt.profile).ignore
      (Nbt.copy part Job.Nbt.hyphenation out Job.Nbt.hyphenation).ignore
      (Nbt.copy part Job.Nbt.centered out Job.Nbt.centered).ignore
      if target >= 3 then (Nbt.set part Job.Nbt.target (.i32 target)).ignore
      let next ← prepare.call part paragraph lib offset
      let shape ← plan.call part request
      Render.compose.call part
      place.call out part lib shape width target
      loop (i+1) next
  let ok ← loop 0 0
  (Nbt.set out Job.Nbt.failedAt (.i32 (-1))).ignore
  return ok

end Typesetting.Document
