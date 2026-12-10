module

public import Typesetting.Model
meta import Typesetting.Model
meta import Oria

namespace Typesetting

open Oria

/-- The natural advance in both font settings, plus the line's internal glue.
Advances are in half pixels. Stretch and shrink are in whole pixels. -/
@[value_type]
public structure Measures where
  normal2 : Int32
  uniform2 : Int32
  stretch : Int32
  shrink : Int32
  deriving Oria.Object

namespace Measures

public def zero : Prog .pure Measures := do
  return {normal2 := 0, uniform2 := 0, stretch := 0, shrink := 0}

/-- Add one box to a candidate line, discarding its leading glue at the line start. -/
public def addBox (job : Val (Nbt.Ref Job)) (i : Val Int32)
    (first : Val Bool) (line : Val Measures) : Prog IR.Nbt.readGrade Measures := do
  let n ← job.boxes[i].normal2
  let u ← job.boxes[i].uniform2
  let normal2 := line.normal2 + n
  let uniform2 := line.uniform2 + u
  if first then
    return {line with normal2 := normal2, uniform2 := uniform2}
  else
    let gap ← job.boxes[i].gap
    let stretch ← job.boxes[i].stretch
    let shrink ← job.boxes[i].shrink
    let gap2 := 2 * gap
    return {
      normal2 := normal2 + gap2
      uniform2 := uniform2 + gap2
      stretch := line.stretch + stretch
      shrink := line.shrink + shrink }

/-- Measure a break at the exclusive end of the range. The suffix contributes
only at an internal break. The caller can still extend the original line. -/
public def atBreak (job : Val (Nbt.Ref Job)) (stop count : Val Int32)
    (line : Val Measures) : Prog IR.Nbt.readGrade Measures := do
  if stop < count then
    let n ← job.boxes[stop - 1].suffixNormal2
    let u ← job.boxes[stop - 1].suffixUniform2
    return {line with normal2 := line.normal2 + n, uniform2 := line.uniform2 + u}
  else return line

/-- Round a natural advance up to the whole-pixel units used by the line shape. -/
public def ceilPixels (advance2 : Val Int32) : Prog .failure Int32 := (advance2 + 1) / 2

end Measures
end Typesetting
