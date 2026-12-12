module

public import Typesetting.Model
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
  deriving Oria.Object

namespace Measures

public def zero : Prog .pure Measures := do
  return {normal2 := 0, uniform2 := 0, stretch := 0, shrink := 0, joints := 0}

/-- Only automatic plain-text fragments have certified internal letter pairs.
Signs retain natural spacing. Authored and styled runs remain indivisible. -/
public def trackingEnabled (job : Val (Nbt.Ref Job)) : Prog IR.Nbt.readGrade Bool := do
  let source ← job.manuscript
  let centered ← job.centered
  return source == 5 && centered == 0

public def jointCount (i : Val Int32) :=
  Data.get Plain.cache (some (Plain.jointsPath.at (.dynamic i)))

/-- Add one box to a candidate line, discarding its leading glue at the line start. -/
public def addBox (job : Val (Nbt.Ref Job)) (i : Val Int32)
    (first tracking : Val Bool) (line : Val Measures) := show Prog _ Measures from do
  let joints ← (do
    if tracking then jointCount i else return (0 : Val Int32) : Prog _ Int32)
  let n ← job.boxes[i].normal2
  let u ← job.boxes[i].uniform2
  let normal2 := line.normal2 + n
  let uniform2 := line.uniform2 + u
  if first then
    return {line with normal2 := normal2, uniform2 := uniform2, joints := joints}
  else
    let gap ← job.boxes[i].gap
    let stretch ← job.boxes[i].stretch
    let shrink ← job.boxes[i].shrink
    let gap2 := 2 * gap
    return {
      normal2 := normal2 + gap2
      uniform2 := uniform2 + gap2
      stretch := line.stretch + stretch
      shrink := line.shrink + shrink
      joints := line.joints + joints }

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
