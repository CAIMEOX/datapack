module

public import RsaLab.State
meta import Oria
meta import RsaLab.State

namespace RsaLab.Random
open Oria

/-- Park–Miller with Schrage's overflow-avoiding decomposition. Reproducible teaching
generator with only 31 bits of state; never a cryptographic random source. -/
@[mcfunction]
public def digit := show Prog _ Int32 from do
  let seed ← Words.seed.read 0
  let hi ← seed / 127773
  let lo := seed - hi * 127773
  let x := lo * 16807 - hi * 2836
  let next ← (show Prog .pure Int32 from do
    if x <= 0 then return x + 2147483647 else return x)
  Words.seed.write 0 next
  let q ← next / 32768
  return next - q * 32768

public theorem schrage_bound {hi lo : Int}
    (hh : 0 ≤ hi ∧ hi ≤ 16807) (hl : 0 ≤ lo ∧ lo < 127773) :
    -2147483648 < lo * 16807 - hi * 2836 ∧
    lo * 16807 - hi * 2836 < 2147483648 := by omega

end RsaLab.Random
