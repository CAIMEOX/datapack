module

public import Typesetting.Model
public meta import Typesetting.Model
meta import Oria

namespace Typesetting.Fragment

open Oria Oria.Std

/- Oria can forward repeated reads within one continuation. Overlapping
candidate scans cross task checkpoints, so a typed box still needs a separate
dynamic NBT selection per field. Only the plain tokenizer has three glue kinds
and five endings. Store its hot fields in one word in the disposable page cache.
Authored boxes keep their arbitrary glue, flags, penalties and suffixes.

The two advances and the joint count are each in 0..512. The low digit
is the ending, so a newline or page join can repair the preceding fragment
without touching its measurement. -/
@[expose] public def path : Nbt.Query := .key "fragments"
public abbrev hard : Int32 := 3
public abbrev forbidden : Int32 := 4

@[expose] public def pack (n u pairs before ending : Val Int32) : Val Int32 :=
  ((((n * 513 + u) * 513 + pairs) * 3 + before) * 5 + ending)

/-- The representation fits a signed score and recovers all five fields. -/
public theorem roundtrip (n u pairs before ending : Int)
    (hn : 0 ≤ n ∧ n ≤ 512) (hu : 0 ≤ u ∧ u ≤ 512) (hj : 0 ≤ pairs ∧ pairs ≤ 512)
    (hg : 0 ≤ before ∧ before < 3) (he : 0 ≤ ending ∧ ending < 5) :
    let w := (((n * 513 + u) * 513 + pairs) * 3 + before) * 5 + ending
    0 ≤ w ∧ w < 2^31 ∧ w % 5 = ending ∧ w / 5 % 3 = before ∧
      w / 15 % 513 = pairs ∧ w / 15 / 513 % 513 = u ∧ w / 15 / 513 / 513 = n := by
  dsimp
  omega

public def setEnding (words : Val (Nbt.Ref (Array Int32))) (ending : Val Int32) :
    Prog IR.Nbt.copyGrade Unit := do
  let last := Nbt.Access.root.at (I32.lit (-1))
  let word ← Nbt.readI32 words last
  let old ← word % 5
  (Nbt.set words last (.i32 (word - old + ending))).ignore

public def read (i : Val Int32) := Data.get Plain.cache (some (path.at (.dynamic i)))

public def joints (word : Val Int32) : Prog .failure Int32 := do
  let metrics ← word / 15
  metrics % 513

-- 0 = ordinary, 1 = discretionary hyphen, 2 = printed hyphen.
public def penalty (word : Val Int32) : Prog .failure Int32 := do
  let ending ← word % 5
  if ending == 0 then return 0
  else if ending == 1 then return I32.lit Plain.hyphen.penalty
  else if ending == 2 then return 25
  else if ending == I32.lit hard then return (-10000)
  else return 10000

end Typesetting.Fragment
