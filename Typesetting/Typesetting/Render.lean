module

public import Typesetting.Model
import Typesetting.Measures
meta import Typesetting.Model
public meta import Typesetting.Measures
meta import Oria
meta import Oria.Datapack

namespace Typesetting.Render

open Oria Oria.Std Oria.Std.Command.Arg

set_option maxHeartbeats 4000000

-- Four positive glyphs cover every integer gap. A small native palette gives each
-- adjusted word gap or line inset a single styled span, including repeated 8px glyphs.
private def spacing : Nbt.Global (Array Span) :=
  Nbt.Global.init "layout" (.key "spacing") <| (Array.range 257).map fun pixels =>
    let glyph (power : Nat) := Char.ofNat (0xE000 + power)
    let wide := List.replicate (pixels / 8) (glyph 3)
    let tail := [2, 1, 0].filterMap fun bit =>
      if pixels.testBit bit then some (glyph bit) else none
    { text := String.ofList (wide ++ tail), font := "typesetting:gap" }

private def spans (box : Val Int32) := (Job.Nbt.boxes.at box).then Box.Nbt.spans
private def suffix (box : Val Int32) := (Job.Nbt.boxes.at box).then Box.Nbt.suffix
private def extra (row : Val Int32) := (Job.Nbt.rendered.at row).then TextLine.Nbt.extra

/-- An unbreakable, exactly measured spacer on the physical output row. -/
public def pad (job : Val (Nbt.Ref Job)) (row pixels : Val Int32) : Prog IR.Nbt.copyGrade Unit := do
  if pixels > 0 then Nbt.appendFrom job (extra row) spacing (Nbt.Access.root.at pixels)

-- Both fonts use the same two banks of private-use characters. Their providers
-- activate exactly one bank for the viewing client's font setting. Each bit is
-- a nonnegative power of two, starting at half a logical pixel.
private structure Steps where
  normal : String
  uniform : String
  deriving Nbt.Repr

private def steps : Nbt.Global (Array Steps) := Nbt.Global.init "layout" (.key "half_steps") <|
  (Array.range 513).map fun units =>
    let encode (base : Nat) := String.ofList <| (List.range 10).filterMap fun bit =>
      if units.testBit bit then some (Char.ofNat (base + bit)) else none
    {normal := encode 0xE010, uniform := encode 0xE020}

-- The strings come exclusively from the two private glyph banks above.
private def addAdvance (job : Val (Nbt.Ref Job)) (row normal uniform : Val Int32) (font : String) :
    Prog IR.Nbt.copyGrade Unit := do
  if normal < 0 || normal > 512 || uniform < 0 || uniform > 512 then Prog.fail
  if normal != 0 || uniform != 0 then
    let n ← Nbt.snapshot steps ((Nbt.Access.root.at normal).then Steps.Nbt.normal)
    let u ← Nbt.snapshot steps ((Nbt.Access.root.at uniform).then Steps.Nbt.uniform)
    Nbt.append job (extra row) (.literal {font})
    Nbt.set job (((extra row).at (-1)).then Span.Nbt.text) (.quoted [Nbt.asData n, Nbt.asData u])

-- Measure just the selected boxes, including a suffix only at a taken break.
@[mcfunction]
private def measures (job : Val (Nbt.Ref Job)) (first stop n : Val Int32)
    (tracking : Val Bool) := show Prog _ Measures from do
  let empty ← Measures.zero
  let line ← Task.foldRange first stop empty fun i line => Measures.addBox job i (i == first) tracking line
  Measures.atBreak job stop n line

private def addGap (job : Val (Nbt.Ref Job)) (row natural pixels : Val Int32) :
    Prog grade Unit :=
  (show Prog _ Unit from do
    if natural > 0 && pixels == 4 then
      Nbt.append job (extra row) (.literal {text := " "})
    else
      -- U+0020 is the native word-break opportunity. Adjusted spaces use a
      -- zero-advance U+0020 followed by their measured spacer glyphs.
      if natural > 0 then
        Nbt.append job (extra row) (.literal {text := " ", font := "typesetting:gap"})
      if pixels > 0 then
        Nbt.appendFrom job (extra row) spacing (Nbt.Access.root.at pixels)).weaken

-- One glyph encodes the pair of half-step changes. The active provider
-- selects the row (normal) or column (uniform) of this 3×3 table.
private def trackingGlyph (text : String) : Span := {text, font := "typesetting:tracking"}

@[mcfunction]
private def addTracking (job : Val (Nbt.Ref Job)) (row normal uniform : Val Int32) :
    Prog IR.Nbt.writeGrade Unit := do
  let code := (normal + 1) * 3 + uniform + 1
  if code == 0 then Nbt.append job (extra row) (.literal (trackingGlyph "\uE030"))
  else if code == 1 then Nbt.append job (extra row) (.literal (trackingGlyph "\uE031"))
  else if code == 2 then Nbt.append job (extra row) (.literal (trackingGlyph "\uE032"))
  else if code == 3 then Nbt.append job (extra row) (.literal (trackingGlyph "\uE033"))
  else if code == 5 then Nbt.append job (extra row) (.literal (trackingGlyph "\uE035"))
  else if code == 6 then Nbt.append job (extra row) (.literal (trackingGlyph "\uE036"))
  else if code == 7 then Nbt.append job (extra row) (.literal (trackingGlyph "\uE037"))
  else Nbt.append job (extra row) (.literal (trackingGlyph "\uE038"))

-- The plain tokenizer certifies an alphabetic prefix of the single literal
-- span. Split that span only where the cumulative adjustment actually changes.
@[mcfunction]
private def trackedBox (job : Val (Nbt.Ref Job)) (row i offset total tn tu : Val Int32) :
    Prog grade Int32 := do
  let count ← Measures.jointCount i
  if count == 0 then
    (Nbt.appendAll job (extra row) job (spans i)).ignore
    return offset
  let source := ((spans i).at 0).then Span.Nbt.text
  let dest := ((extra row).at (-1)).then Span.Nbt.text
  let half ← total / 2
  let rec scan (j start prevN prevU : Val Int32) : Prog grade Unit := do
    Task.checkpoint
    if j > count then
      Nbt.append job (extra row) (.literal ({} : Span))
      Nbt.sliceString job dest job source (.from start)
    else
      let pn ← ((offset + j) * tn + half) / total
      let pu ← ((offset + j) * tu + half) / total
      if pn == prevN && pu == prevU then scan (j + 1) start pn pu
      else
        Nbt.append job (extra row) (.literal ({} : Span))
        Nbt.sliceString job dest job source (.between start j)
        addTracking.call job row (pn - prevN) (pu - prevU)
        scan (j + 1) j pn pu
  let n0 ← (offset * tn + half) / total
  let u0 ← (offset * tu + half) / total
  scan 1 0 n0 u0
  return offset + count

-- Avoid a suspending call for whole runs on lines that need no tracking.
private def addBox (job : Val (Nbt.Ref Job)) (row i offset total tn tu : Val Int32) :
    Prog grade Int32 := do
  if tn == 0 && tu == 0 then
    (Nbt.appendAll job (extra row) job (spans i)).ignore
    return offset
  else trackedBox.call job row i offset total tn tu

-- Round cumulative shares so the differences sum to the signed line delta.
@[mcfunction]
private def share (delta plus minus stretch shrink : Val Int32) : Prog .failure Int32 := do
  if delta == 0 then return 0
  else if delta < 0 then
    let half ← shrink / 2
    let px ← ((0 - delta) * minus + half) / shrink
    return 0 - px
  else
    let half ← stretch / 2
    (delta * plus + half) / stretch

@[mcfunction]
private def line (job : Val (Nbt.Ref Job)) (row boxCount profile target : Val Int32) :
    Prog grade Unit := do
  let start ← job.lines[row].first
  let stop ← job.lines[row].stop
  let delta ← job.lines[row].delta
  let width ← job.lines[row].width
  let framed := target == 0 || target == 2
  let shared := target <= 2 && profile == 2
  let tracking ← Measures.trackingEnabled job
  let m ← (do
    if framed || shared || tracking || delta != 0 then measures.call job start stop boxCount tracking
    else Measures.zero : Prog _ Measures)
  let hard ← (Nbt.readI32 job ((Job.Nbt.boxes.at (stop-1)).then Box.Nbt.paragraphEnd)).getD (I32.lit 0)
  let last := stop == boxCount || hard == 1
  -- Pinned faces use the same pair of adjustments under both client settings.
  let n ← (do if profile == 1 then return m.uniform2 else return m.normal2 : Prog .pure Int32)
  let u ← (do if profile == 0 then return m.normal2 else return m.uniform2 : Prog .pure Int32)
  let sn := 2 * width - n
  let su := 2 * width - u
  let dn ← (do
    if shared then Measures.glue sn m.stretch m.shrink last else return delta : Prog .failure Int32)
  let du ← (do
    if shared then Measures.glue su m.stretch m.shrink last else return delta : Prog .failure Int32)

  let tn ← Measures.tracking sn dn m.joints last
  let tu ← Measures.tracking su du m.joints last
  Nbt.append job Job.Nbt.rendered (.literal ({} : TextLine))
  let used ← addBox job row start 0 m.joints tn tu
  let rec scan (i plus minus prevN prevU offset : Val Int32) : Prog grade Unit := do
    if i >= stop then return Val.unit
    else
      Task.checkpoint
      let gap ← job.boxes[i].gap
      if dn == 0 && du == 0 then
        addGap job row gap gap
        let next ← addBox job row i offset m.joints tn tu
        scan (i + 1) plus minus prevN prevU next
      else
        let s ← job.boxes[i].stretch
        if gap == 0 && s == 0 then
          -- No glue between two fragments of the same word. Validation
          -- guarantees zero shrink whenever the natural gap is zero.
          let next ← addBox job row i offset m.joints tn tu
          return ← scan (i + 1) plus minus prevN prevU next
        let h ← job.boxes[i].shrink
        let pn ← share.call dn (plus + s) (minus + h) m.stretch m.shrink
        let pu ← (do
          if dn == du then return pn else share.call du (plus + s) (minus + h) m.stretch m.shrink : Prog .failure Int32)
        let gn := gap + pn - prevN
        let gu := gap + pu - prevU
        let common := I32.min gn gu
        addGap job row gap common
        if gn != gu then addAdvance job row (2 * (gn - common)) (2 * (gu - common)) "typesetting:profile_space"
        let next ← addBox job row i offset m.joints tn tu
        scan (i + 1) (plus + s) (minus + h) pn pu next
  scan (start + 1) 0 0 0 0 used
  if stop < boxCount then
    (Nbt.appendAll job (extra row) job (suffix (stop - 1))).ignore
  if framed then
    -- The frame receives only the remainder after visible adjustments.
    addAdvance job row (sn - 2 * dn - tn) (su - 2 * du - tu) "typesetting:line_end"

/-- Pin inherited/default runs to the face used by a single-profile solve. Comparing via
native changed-value success also recognizes an omitted font on a custom literal span. -/
@[mcfunction]
private def bindLineFont (job : Val (Nbt.Ref Job)) (probe : Val (Nbt.Ref String))
    (row profile : Val Int32) : Prog grade Unit := do
  let count ← Nbt.length job (extra row)
  let rec bindRun (i : Val Int32) : Prog grade Unit := do
    if i >= count then return Val.unit
    else
      Task.checkpoint
      let field := ((extra row).at i).then Span.Nbt.font
      (Nbt.set probe Nbt.Access.root (.literal "minecraft:default")).ignore
      let named ← (Nbt.copy probe Nbt.Access.root job field).isSuccess
      let override ← (do
        if !named then return Oria.Bool.lit false
        else (Nbt.set probe Nbt.Access.root (.literal "default")).isSuccess : Prog _ Bool)
      if !override then
        if profile == 1 then
          (Nbt.set job field (.literal "minecraft:uniform")).ignore
        else
          (Nbt.set job field (.literal "typesetting:normal")).ignore
      bindRun (i + 1)
  bindRun 0

/-- Materialize the chosen lines while keeping each run's native style. -/
@[mcfunction]
public def compose (job : Val (Nbt.Ref Job)) : Prog grade Unit := do
  (Nbt.clear job Job.Nbt.rendered).ignore
  let count ← Nbt.length job Job.Nbt.lines
  let boxCount ← Nbt.length job Job.Nbt.boxes
  let profile ← job.profile
  let target ← job.target
  let probe ← Nbt.alloc "minecraft:default"
  let rec scan (row : Val Int32) : Prog grade Unit := do
    if row >= count then return Val.unit
    Task.checkpoint
    line.call job row boxCount profile target
    if profile != 2 then bindLineFont.call job probe row profile
    scan (row + 1)
  scan 0

private def lineBreak : Span := { text := "\n" }

private def documentGrade : Grade :=
  ⟨Req.none, Eff.memoryRead ||| Eff.memoryWrite ||| Eff.failure ||| Eff.world |||
    Eff.scoreboardRead ||| Eff.random⟩

-- Keep the edition on the wall available while the press prints other outputs.
private structure Edition where
  page : Int32 := 0
  pageCount : Int32 := 0
  width : Int32 := 114
  lines : Array Line := #[]
  rows : Array TextLine := #[]
  deriving Nbt.Repr

private def edition : Nbt.Global Edition := Nbt.Global.init "wall" (.key "edition") {}
public abbrev rowsPerPanel : Int32 := 8
public abbrev rowsPerPage : Int32 := 14

@[mcfunction]
private def document (start stop : Val Int32) (wallMode : Val Int32) :
    Prog documentGrade (Nbt.Ref TextLine) := do
  let doc ← Nbt.alloc ({} : TextLine)
  let rec addRows (i : Val Int32) : Prog documentGrade Unit := do
    if i >= stop then return Val.unit
    if i > start then
      Nbt.append doc TextLine.Nbt.extra (.literal lineBreak)
    if wallMode == 1 || wallMode == 2 then
      let indent ← (do
        if wallMode == 2 then Nbt.readI32 edition ((Edition.Nbt.lines.at i).then Line.Nbt.indent)
        else Nbt.readI32 published ((Job.Nbt.lines.at i).then Line.Nbt.indent) : Prog IR.Nbt.readGrade Int32)
      if indent > 0 then
        Nbt.appendFrom doc TextLine.Nbt.extra spacing (Nbt.Access.root.at indent)
    if wallMode >= 2 then
      (Nbt.appendAll doc TextLine.Nbt.extra edition ((Edition.Nbt.rows.at i).then TextLine.Nbt.extra)).ignore
    else (Nbt.appendAll doc TextLine.Nbt.extra published (extra i)).ignore
    addRows (i + 1)
  addRows start
  return doc

private structure BookContent where
  title : String := "Mine Handover"
  author : String := "Village Press"
  pages : Array TextLine := #[]
  deriving Nbt.Repr

private def titles : Nbt.Global (Array Span) := Nbt.Global.init "ui" (.key "titles")
  #[{text := "Mine Handover"}, {text := "Village Press"}]

@[mcfunction]
private def titleIndex := show Prog _ Int32 from do
  let source ← published.manuscript
  if source >= 4 then return (1 : Val Int32) else return 0

@[mcfunction]
private def pageEnd (first count : Val Int32) : Prog .pure Int32 := do
  if first + I32.lit rowsPerPage < count then return first + I32.lit rowsPerPage else return count

-- The book GUI tints every unstyled glyph black, including atlas sprites.
-- Color only the image runs in the native output. Keep the persisted layout
-- and the author's foreground text unchanged. This adapter never suspends.
private def paper : DataTarget := .storage "typesetting:output"

private def bookInk (content : Val (Nbt.Ref BookContent)) := show Prog _ Nbt.Data from do
  let key : Nbt.Query := .key "book"
  (Data.remove paper key).ignore
  Nbt.store content .root paper key
  let count ← Nbt.length content BookContent.Nbt.pages
  -- A modifying filter can create a new matching compound. Guard each
  -- page independently to avoid inserting an empty object on text pages.
  Oria.Std.forRange 0 count fun i => do
    let runs := ((key.field "pages").at (.dynamic i)).field "extra"
    for pattern in [nbt% {font:"typesetting:illustration"}, nbt% {type:"object"}] do
      let art := runs.child (.matching (.static pattern))
      Execute.forEach [.when (.data paper art)] do
        (Data.modify paper (art.field "color") .set (.ofNbt "white")).ignore
  let snapshot ← Data.readOne paper (some key)
  (Data.remove paper key).ignore
  return snapshot

/-- Give the requesting player a book containing the complete layout. -/
@[mcfunction]
public def book := show Prog _ Bool from do
  let content ← Nbt.alloc ({} : BookContent)
  let title ← titleIndex.call
  (Nbt.copy content BookContent.Nbt.title titles ((Nbt.Access.root.at title).then Span.Nbt.text)).ignore
  let count ← Nbt.length published Job.Nbt.rendered
  let rec pages (first : Val Int32) : Prog documentGrade Unit := do
    if first >= count then return Val.unit
    let stop ← pageEnd.call first count
    let page ← document.call first stop 0
    Nbt.appendFrom content BookContent.Nbt.pages page Nbt.Access.root
    pages stop
  pages 0
  let source ← published.manuscript
  let payload ← (do
    if source >= 6 then bookInk content
    else
      let snapshot ← Nbt.snapshot content .root
      Nbt.forget (Nbt.asData snapshot) : Prog _ Nbt.Data)
  (Give.to .self { id := "minecraft:written_book", components :=
    [.set "minecraft:written_book_content" (Nbt.native payload)] }).isSuccess

/-- The client centers each complete line frame. Explicit newlines separate frames.
The widget adds four logical pixels on each side of the solver's inner measure. -/
@[mcfunction]
public def dialog := show Prog _ Bool from do
  let count ← Nbt.length published Job.Nbt.rendered
  let width ← published.width
  let doc ← document.call 0 count 0
  let snapshot ← Nbt.snapshot doc Nbt.Access.root
  let payload : Compound := .dynamic (Nbt.asData snapshot)
  let index ← titleIndex.call
  let label ← Nbt.snapshot titles (Nbt.Access.root.at index)
  let outerWidth : Val Int32 := width + 8
  (Dialog.show .self <| .inline <| .nbtCompound [
    (⟨"type"⟩, .nbt (.string "minecraft:notice")),
    (⟨"title"⟩, (Oria.Command.encode (Compound.dynamic (Nbt.asData label))).fragment),
    (⟨"body"⟩, .nbtCompound [
      (⟨"type"⟩, .nbt (.string "minecraft:plain_message")),
      (⟨"width"⟩, .hole .i32 outerWidth),
      (⟨"contents"⟩, (Oria.Command.encode payload).fragment)])]).isSuccess

private def panel (one : Bool := false) : Oria.Command.Selector := .allEntities {
  entityType := some (.include (.id "minecraft:text_display")),
  tags := [.include "typesetting.part", .include "typesetting.row"],
  distance := some (.atMost 5), limit := if one then some 1 else none }

-- The native renderer uses 40 text pixels per block at scale 1, with a
-- 10-pixel line pitch. Use scale hundredths to leave a margin on the backing face.
@[mcfunction]
private def wallScale (width : Val Int32) : Prog .failure Int32 := do
  if width <= 137 then return (80 : Val Int32)
  else 11000 / width

private def storeOutput {a : Type} [Nbt.Repr a] (value : Val (Nbt.Ref a))
    (target : DataTarget) (path : Nbt.Query) (single : path.Singular := by simp) :=
  (Nbt.snapshot value Nbt.Access.root).bind fun snapshot =>
    (Data.ensure target path (Nbt.asData snapshot) single).isSuccess

@[mcfunction]
private def drawPanel (page count width mode : Val Int32) := show Prog _ Bool from do
  let first := (page - 1) * I32.lit rowsPerPanel
  let endOfPage := first + I32.lit rowsPerPanel
  let stop ← (do if endOfPage < count then return endOfPage else return count : Prog .pure Int32)
  let doc ← document.call first stop mode
  Execute.forEach [.unless (.entity (panel true))] do
    (Summon.at "minecraft:text_display" (.relative 0 (.decimal 3.08) 0)
      (some (.value (nbt% {
        Tags: ["typesetting.part", "typesetting.row"],
        text: {text: " "}, billboard: "fixed", alignment: "left", line_width: 512,
        shadow: true, background: 0, brightness: {block: 15, sky: 15},
        transformation: {translation: [0f, 0f, 0f], left_rotation: [0f, 0f, 0f, 1f],
          scale: [0.8f, 0.8f, 1f], right_rotation: [0f, 0f, 0f, 1f]}
      })))).ignore
  let display : DataTarget := .entity (.selector (panel true))
  let accepted ← storeOutput doc display (.key "text")
  if !accepted then return Oria.Bool.lit false
  let scale ← wallScale.call width
  let transform := Nbt.Path.key "transformation"
  let scales := transform.field "scale"
  Execute.forEach [
    .storeResult (.nbt display (scales.at 0) .float (.decimal 0.01)),
    .storeResult (.nbt display (scales.at 1) .float (.decimal 0.01))]
    (Prog.pure scale)
  let vertical := (transform.field "translation").at 1
  Execute.forEach [.storeResult (.nbt display vertical .float (.decimal (-0.0025)))]
    (Prog.pure ((stop - first) * scale))
  return Oria.Bool.lit true

/-- A new wall edition opens on page one, reusing the existing display entity. -/
@[mcfunction]
public def wall := show Prog _ Bool from do
  let count ← Nbt.length published Job.Nbt.rendered
  let width ← published.width
  -- Illustrated rows already include the image and both margins. Remember
  -- that fact in the wall edition even when another target is published.
  let id ← published.manuscript
  let mode ← (do if id >= 6 then return (0 : Val Int32) else return 1 : Prog .pure Int32)
  let ok ← drawPanel.call 1 count width mode
  if ok then
    let pages ← (count + I32.lit rowsPerPanel - 1) / I32.lit rowsPerPanel
    if id >= 6 then (Nbt.clear edition Edition.Nbt.lines).ignore
    else (Nbt.copy edition Edition.Nbt.lines published Job.Nbt.lines).ignore
    (Nbt.copy edition Edition.Nbt.rows published Job.Nbt.rendered).ignore
    (Nbt.set edition Edition.Nbt.width (.i32 width)).ignore
    (Nbt.set edition Edition.Nbt.pageCount (.i32 pages)).ignore
    (Nbt.set edition Edition.Nbt.page (.i32 1)).ignore
  return ok

@[mcfunction]
public def turnPage (step : Val Int32) := show Prog _ Unit from do
  let page ← edition.page
  let pages ← edition.pageCount
  let next := page + step
  if next < 1 || next > pages then return Val.unit
  let count ← Nbt.length edition Edition.Nbt.rows
  let width ← edition.width
  let plans ← Nbt.length edition Edition.Nbt.lines
  let mode ← (do if plans == 0 then return (3 : Val Int32) else return 2 : Prog .pure Int32)
  let ok ← drawPanel.call next count width mode
  if ok then (Nbt.set edition Edition.Nbt.page (.i32 next)).ignore

@[mcfunction]
private def signSlots := show Prog _ (Nbt.Ref (Array TextLine)) from do
  let count ← Nbt.length published Job.Nbt.rendered
  let slots ← Nbt.alloc (Array.replicate 4 ({extra := #[{}]} : TextLine))
  let rec fill (i : Val Int32) : Prog documentGrade Unit := do
    if i >= count || i >= 4 then return Val.unit
    let path := Nbt.Access.root.at i
    if i == 3 && count > 4 then
      (Nbt.set slots path (.literal ({extra := #[{text := "See book"}]} : TextLine))).ignore
    else
      (Nbt.copy slots path published (Job.Nbt.rendered.at i)).ignore
    fill (i + 1)
  fill 0
  return slots

private def boardMarker (tag : String) : Oria.Command.Selector := .allEntities {
  entityType := some (.include (.id "minecraft:marker")),
  tags := [.include "typesetting.part", .include tag], distance := some (.atMost 5), limit := some 1 }

@[mcfunction]
private def printSlots (receipt : Val (Nbt.Ref Int32)) := show Prog _ Unit from do
  let slots ← signSlots.call
  let ok ← storeOutput slots (.block (.relative 0 0 0)) ((Nbt.Path.key "front_text").field "messages")
  if ok then (Nbt.set receipt Nbt.Access.root (.i32 1)).ignore

private def printOwned (steps : List (Execute.Step EncodedVal)) :=
  (Nbt.alloc (0 : Int32)).bind fun receipt =>
    (Execute.forEach steps (printSlots.call receipt)).bind fun _ =>
      (Nbt.readI32 receipt Nbt.Access.root).map fun (result : Val Int32) => result == I32.lit 1

/-- Print only to the press's own standing sign. -/
@[mcfunction]
public def sign := show Prog _ Bool from do
  let pos := BlockPos.relative (-2) 1 0
  let marker := boardMarker "typesetting.sign"
  Execute.forEach [.when (.block pos {id := .id "minecraft:air"})] do
    (Setblock.set (.relative (-2) 0 0) {id := "minecraft:oak_planks"} .keep).ignore
    let placed ← (Setblock.set pos {
      id := "minecraft:oak_sign", properties := [("rotation", .number 0)],
      data := some (.value (nbt% {is_waxed: true}))} .keep).isSuccess
    if placed then
      Execute.forEach [.unless (.entity marker)] do
        (Summon.at "minecraft:marker" (.relative (-2) 1 0)
          (some (.value (nbt% {Tags: ["typesetting.part", "typesetting.sign"]})))).ignore
  printOwned [.when (.entity marker),
    .when (.block pos {id := .id "minecraft:oak_sign", data := some (.value (nbt% {is_waxed: true}))}),
    .positioned (.relative (-2) 1 0)]

/-- Print only to the press's own hanging sign. -/
@[mcfunction]
public def hanging := show Prog _ Bool from do
  let pos := BlockPos.relative 2 2 0
  let marker := boardMarker "typesetting.hanging"
  Execute.forEach [.when (.block pos {id := .id "minecraft:air"})] do
    (Setblock.set (.relative 2 3 0) {id := "minecraft:spruce_planks"} .keep).ignore
    let placed ← (Setblock.set pos {
      id := "minecraft:spruce_hanging_sign",
      properties := [("rotation", .number 0), ("attached", .word "true")],
      data := some (.value (nbt% {is_waxed: true}))} .keep).isSuccess
    if placed then
      Execute.forEach [.unless (.entity marker)] do
        (Summon.at "minecraft:marker" (.relative 2 2 0)
          (some (.value (nbt% {Tags: ["typesetting.part", "typesetting.hanging"]})))).ignore
  printOwned [.when (.entity marker),
    .when (.block pos {id := .id "minecraft:spruce_hanging_sign", data := some (.value (nbt% {is_waxed: true}))}),
    .positioned (.relative 2 2 0)]

/-- Register the storage consumed by the native adapters. -/
public def register : Datapack.Builder Unit := do
  Datapack.global spacing
  Datapack.global steps
  Datapack.global edition
  Datapack.global titles

end Typesetting.Render
