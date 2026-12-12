module

public import Oria

namespace Typesetting.Fitness

open Oria

-- The low two bits break ties in the original source order. The sentinel and
-- the largest fitness penalty both fit after scaling (see TypesettingTests.Fitness).
public abbrev unreachable : Int32 := 520000000
public abbrev jumpCost : Int32 := 1000
public abbrev consecutiveCost : Int32 := 10000

@[expose] public def pack (cost : Val Int32) (previous : Fin 4) : Val Int32 :=
  I32.add (I32.mul cost (I32.lit 4)) (I32.lit (Int32.ofNat previous.val))

/-- The two classes are fixed when the four minima are staged. The first
boundary supplies a zero surcharge because it has no preceding line. -/
@[expose] public def adjusted (previous next : Fin 4) (key surcharge : Val Int32) : Val Int32 :=
  if previous.val + 1 < next.val ∨ next.val + 1 < previous.val then I32.add key surcharge
  else key

/-- Minimum packed predecessor for a possible next line, shared by all its endpoints. -/
@[expose] public def best (next : Fin 4) (a b c d surcharge : Val Int32) : Val Int32 :=
  I32.min (I32.min (adjusted 0 next a surcharge) (adjusted 1 next b surcharge))
    (I32.min (adjusted 2 next c surcharge) (adjusted 3 next d surcharge))

end Typesetting.Fitness
