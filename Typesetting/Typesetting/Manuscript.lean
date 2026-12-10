module

public import Typesetting.Model
import Typesetting.FontMetrics
meta import Typesetting.FontMetrics
meta import Oria
meta import Typesetting.Model

namespace Typesetting.Manuscript

open Oria Oria.Std

private def advance? (span : Span) : Option (Int32 × Int32) := do
  if span.font != "minecraft:default" && span.font != "minecraft:uniform" then none
  else
    span.text.toList.foldlM (fun (normal, forced) ch => do
      let (n, nb, u, ub) ← FontMetrics.glyph ch
      let width (plain bold : Nat) := Int32.ofNat (plain + if span.bold then bold else 0)
      let uniform := width u ub
      return (normal + if span.font == "minecraft:uniform" then uniform else width n nb,
        forced + uniform)) (0, 0)

private def measure? (spans : Array Span) : Option (Int32 × Int32) :=
  spans.foldlM (fun (normal, forced) span => do
    let (n, u) ← advance? span
    return (normal + n, forced + u)) (0, 0)

private def box (spans : Array Span) (gap : Int32 := 0)
    (covered : measure? spans ≠ none := by decide) : Box :=
  let (normal, forced) := (measure? spans).get (Option.isSome_iff_ne_none.mpr covered)
  { spans, normal2 := normal, uniform2 := forced, gap,
    stretch := if gap == 0 then 0 else 3, shrink := if gap == 0 then 0 else 2 }

private def word (text : String) (gap : Int32 := 0)
    (covered : measure? #[{ text }] ≠ none := by decide) : Box :=
  box #[{ text }] gap covered

-- The leading glue at a permitted CJK joint is naturally zero. The authored span
-- keeps punctuation and multi-character groups together even when this glue stretches.
private def cjk (text : String) (bold : Bool := false)
    (covered : measure? #[{ text, bold }] ≠ none := by decide) : Box :=
  { (box #[{ text, bold }] 0 covered) with stretch := 1 }

private def signWords : Array Box :=
  #[word "Bring", word "a" 4, word "torch" 4, word "and" 4, word "a" 4, word "map" 4,
    word "to" 4, word "the" 4, word "old" 4, word "mine." 4]

private def englishLead : Array Box :=
  signWords ++ #[word "Mark" 4, word "the" 4, word "east" 4, word "gate" 4]

private def englishTail : Array Box :=
  #[word "the" 4, word "next" 4, word "cart" 4, word "arrives." 4]

private def english : Array Box := englishLead ++ #[word "before" 4] ++ englishTail

private def discretionary : Array Box :=
  let hyphen := word "-"
  let firstPart := { (word "be" 4) with
    penalty := 30
    flagged := 1
    suffix := hyphen.spans
    suffixNormal2 := hyphen.normal2
    suffixUniform2 := hyphen.uniform2 }
  englishLead ++ #[firstPart, word "fore"] ++ englishTail

private def mixedLead : Array Box :=
  #[word "旧矿道", cjk "沿", cjk "河", cjk "向", cjk "东。", cjk "到",
    box #[{ text := "North " }, { text := "Gate", font := "minecraft:uniform" }] 4,
    word "领" 4, cjk "取"]

private def mixed : Array Box :=
  mixedLead ++ #[box #[{ text := " 支火把。" }] 4, cjk "把", cjk "地图", cjk "交",
    cjk "给", cjk "守夜人。" true, cjk "天黑前", cjk "沿", cjk "铁轨", cjk "返回。"]

private def decimal : Nbt.Global (Array Box) :=
  Nbt.Global.init "manuscript" (.key "digits") <|
    #[word "0", word "1", word "2", word "3", word "4",
      word "5", word "6", word "7", word "8", word "9"]

-- All decimal digits share their native width except uniform 1. The runtime reads
-- both measured advances from the digit it actually inserts.
private def digitAt (digit : Val Int32) : Nbt.Access (Val Int32) (Array Box) Box :=
  Nbt.Access.root.at digit

@[mcfunction]
private def putQuantity (job : Val (Nbt.Ref Job)) (quantity : Val Int32) : Prog grade Unit := do
  if quantity < 1 || quantity > 999 then Prog.fail
  let index := I32.lit (Int32.ofNat mixedLead.size)
  let slot := Job.Nbt.boxes.at index
  let span := Box.Nbt.spans.at (I32.lit 0)
  let startNormal ← job.boxes[index].normal2
  let startUniform ← job.boxes[index].uniform2
  let rec digits (remaining normal uniform : Val Int32) : Prog grade Unit := do
    if remaining == 0 then
      (Nbt.set job (slot.then Box.Nbt.normal2) (.i32 normal)).ignore
      (Nbt.set job (slot.then Box.Nbt.uniform2) (.i32 uniform)).ignore
    else
      Task.checkpoint
      let next ← remaining / 10
      let digit := remaining - next * 10
      let metric := digitAt digit
      let n ← decimal[digit].normal2
      let u ← decimal[digit].uniform2
      Nbt.prependFrom job (slot.then Box.Nbt.spans) decimal (metric.then span)
      digits next (normal + n) (uniform + u)
  digits quantity startNormal startUniform

/-- Populate a private runtime job with measured boxes and expand its chosen quantity. -/
@[mcfunction]
public def prepare (job : Val (Nbt.Ref Job)) : Prog grade Unit := do
  let selected ← job.manuscript
  if selected == 0 then (Nbt.set job Job.Nbt.boxes (.literal english)).ignore
  else if selected == 1 then
    (Nbt.set job Job.Nbt.boxes (.literal mixed)).ignore
    let quantity ← job.quantity
    putQuantity.call job quantity
  else if selected == 2 then (Nbt.set job Job.Nbt.boxes (.literal signWords)).ignore
  else if selected == 3 then (Nbt.set job Job.Nbt.boxes (.literal discretionary)).ignore
  else Prog.fail

/-- Install the lookup table for runtime decimal expansion. -/
public def register : Datapack.Builder Unit := Datapack.global decimal

end Typesetting.Manuscript
