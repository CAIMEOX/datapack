module

public import Oria
public import Oria.Datapack
public import Typesetting.FontMetrics

namespace Typesetting

open Oria Oria.Std

/-- Maximum paragraph input size admitted by the bounded score arithmetic. -/
public abbrev maxBoxes : Nat := 256

/-- The original text and style of a run within an indivisible box. -/
public structure Span where
  text : String := ""
  font : String := "minecraft:default"
  bold : Bool := false
  deriving Nbt.Repr, Inhabited

/-- Advances for the normal and Force Uniform font settings use half pixels. Glue before a
box uses whole pixels. A penalty and its conditional suffix belong to the break after it. -/
public structure Box where
  spans : Array Span := #[]
  normal2 : Int32 := 0
  uniform2 : Int32 := 0
  gap : Int32 := 0
  stretch : Int32 := 0
  shrink : Int32 := 0
  penalty : Int32 := 0
  paragraphEnd : Int32 := 0
  flagged : Int32 := 0
  suffix : Array Span := #[]
  suffixNormal2 : Int32 := 0
  suffixUniform2 : Int32 := 0
  deriving Nbt.Repr, Inhabited

/-- A half-open box range and the integer change to its total internal glue. Width and
indent are expressed in logical Minecraft pixels. -/
public structure Line where
  first : Int32 := 0
  stop : Int32 := 0
  indent : Int32 := 0
  width : Int32 := 0
  delta : Int32 := 0
  deriving Nbt.Repr, Inhabited

/-- A native Minecraft text component whose children carry the chosen fonts and advances. -/
public structure TextLine where
  text : String := ""
  extra : Array Span := #[]
  deriving Nbt.Repr, Inhabited

/-- A task owns this snapshot until every line is ready to publish. -/
public structure Job where
  manuscript : Int32 := 0
  quantity : Int32 := 16
  profile : Int32 := 0
  width : Int32 := 114
  centered : Int32 := 0
  inset : Int32 := 0
  insetLines : Int32 := 0
  target : Int32 := 0
  revision : Int32 := 0
  failedAt : Int32 := -1
  problem : Int32 := 0
  hyphenation : Int32 := 1
  sourcePages : Array String := #[]
  boxes : Array Box := #[]
  lines : Array Line := #[]
  rendered : Array TextLine := #[]
  deriving Nbt.Repr, Inhabited

/-- Effects used by the cooperative typesetting task. -/
@[expose] public def grade : Grade :=
  ⟨Req.none, Eff.world ||| Eff.scoreboardRead ||| Eff.scoreboardWrite ||| Eff.random ||| Eff.failure |||
    Eff.suspend ||| Eff.memoryRead ||| Eff.memoryWrite⟩

namespace Plain

-- Plain input has exactly one conditional suffix. The tokenizer and the
-- candidate scan share its literal and measurements. An authored break
-- may have an arbitrary suffix, even when its penalty is identical.
@[expose] public def hyphen : Box :=
  let w := (FontMetrics.glyph '-').get (by decide)
  {spans := #[{}], penalty := 50, flagged := 1, suffix := #[{text := "-"}],
    suffixNormal2 := Int32.ofNat w.1, suffixUniform2 := Int32.ofNat w.2.2.1}

-- Disposable per-fragment letter counts live beside the measured page cache.
-- Keep them out of the persisted author box and publication schemas.
@[expose] public def cache : Oria.Std.Command.Arg.DataTarget := .storage "typesetting:cache"
@[expose] public def jointsPath : Nbt.Query := .key "joints"

end Plain

/-- The most recently completed layout, at `typesetting:layout published`. -/
@[expose] public def published : Nbt.Global Job := Nbt.Global.init "layout" (.key "published") {}

end Typesetting
