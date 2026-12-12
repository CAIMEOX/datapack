module

public import Typesetting.Model
public import Typesetting.Fragment
public meta import Typesetting.Fragment
meta import Typesetting.Model
meta import Oria

namespace Typesetting

open Oria Oria.Std

/-- The natural advance in both font settings, plus the line's internal glue.
Advances are in half pixels. Stretch and shrink are in whole pixels. -/
@[value_type]
public structure Measures where
  normal2 : Int32
  uniform2 : Int32
  stretch : Int32
  shrink : Int32
  joints : Int32
  penalty : Int32
  deriving Oria.Object

namespace Measures

public def zero : Prog .pure Measures := do
  return {normal2 := 0, uniform2 := 0, stretch := 0, shrink := 0, joints := 0, penalty := 0}

/-- Only automatic plain-text fragments have certified internal letter pairs.
Signs retain natural spacing. Authored and styled runs remain indivisible. -/
public def trackingEnabled (job : Val (Nbt.Ref Job)) : Prog IR.Nbt.readGrade Bool := do
  let source ← job.manuscript
  let centered ← job.centered
  return source == 5 && centered == 0

public def jointCount (i : Val Int32) := (Fragment.read i).bind Fragment.joints

/-- Decode the plain tokenizer's three glue choices. The first fragment
loses its entire leading glue, including the elasticity at a Han joint. -/
public def addFragment (word : Val Int32) (first : Val Bool) (line : Val Measures) :
    Prog .failure Measures := do
  let metrics ← word / 15
  let joints ← metrics % 513
  let widths ← metrics / 513
  let n ← widths / 513
  let u ← widths % 513
  let penalty ← Fragment.penalty word
  let before ← (do
    if first then return (0 : Val Int32)
    else
      let metadata ← word / 5
      metadata % 3 : Prog .failure Int32)
  let space ← before % 2
  let east ← before / 2
  return {
    normal2 := line.normal2 + n + 8 * space
    uniform2 := line.uniform2 + u + 8 * space
    stretch := line.stretch + 5 * space + east
    shrink := line.shrink + 2 * space
    joints := line.joints + joints
    penalty := penalty }

/-- A rolling prefix retains the next fragment's leading glue. Remove it
only when the next fragment actually becomes the first one on the line. -/
public def dropGlue (word : Val Int32) (line : Val Measures) : Prog .failure Measures := do
  let metadata ← word / 5
  let before ← metadata % 3
  let space ← before % 2
  let east ← before / 2
  return {line with
    normal2 := line.normal2 - 8 * space
    uniform2 := line.uniform2 - 8 * space
    stretch := line.stretch - 5 * space - east
    shrink := line.shrink - 2 * space}

/-- Subtract only the outgoing ink and letter pairs. Its leading glue was
already discarded when we started this line. -/
public def dropFirst (word : Val Int32) (line : Val Measures) : Prog .failure Measures := do
  let metrics ← word / 15
  let joints ← metrics % 513
  let widths ← metrics / 513
  let n ← widths / 513
  let u ← widths % 513
  return {line with
    normal2 := line.normal2 - n
    uniform2 := line.uniform2 - u
    joints := line.joints - joints}

/-- Add one box to a candidate line, discarding its leading glue at the line start. -/
public def addBox (job : Val (Nbt.Ref Job)) (i : Val Int32)
    (first tracking : Val Bool) (line : Val Measures) := show Prog _ Measures from do
  if tracking then
    let word ← Fragment.read i
    return ← addFragment word first line
  let n ← job.boxes[i].normal2
  let u ← job.boxes[i].uniform2
  let penalty ← job.boxes[i].penalty
  if first then
    return {line with normal2 := n, uniform2 := u, penalty := penalty}
  else
    let gap ← job.boxes[i].gap
    let stretch ← job.boxes[i].stretch
    let shrink ← job.boxes[i].shrink
    return {
      normal2 := line.normal2 + n + 2 * gap
      uniform2 := line.uniform2 + u + 2 * gap
      stretch := line.stretch + stretch
      shrink := line.shrink + shrink
      joints := 0
      penalty := penalty }

/-- Measure a break at the exclusive end of the range. The suffix contributes
only at an internal break. The caller can still extend the original line. -/
public def atBreak (job : Val (Nbt.Ref Job)) (stop count : Val Int32)
    (line : Val Measures) : Prog IR.Nbt.readGrade Measures := do
  if stop < count then
    let n ← job.boxes[stop - 1].suffixNormal2
    let u ← job.boxes[stop - 1].suffixUniform2
    return {line with normal2 := line.normal2 + n, uniform2 := line.uniform2 + u}
  else return line

/-- Use whole word spaces first. Floor division of a negative half-pixel
slack agrees with rounding the measured width up. -/
public def glue (slack2 stretch shrink : Val Int32) (last : Val Bool) : Prog .failure Int32 := do
  if last && slack2 >= 0 then return 0
  let whole ← slack2 / 2
  return I32.max (0 - shrink) (I32.min whole stretch)

/-- Distribute at most one half-step per eligible joint. -/
public def tracking (slack2 delta joints : Val Int32) (last : Val Bool) : Prog .pure Int32 := do
  if last && slack2 >= 0 then return 0
  else return I32.min joints (I32.max (0 - joints) (slack2 - 2 * delta))

end Measures
end Typesetting
