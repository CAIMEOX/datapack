module

public import Typesetting.Model
public meta import Typesetting.Model
import Lean.Data.Json
meta import Oria
meta import Oria.Datapack

namespace Typesetting.Hyphenation

open Oria

private structure RawNode where
  base : Nat
  next : Array Nat
  weights : Array Nat
  deriving Lean.FromJson

private structure Node where
  base : Int32
  next : Array Int32
  weights : Array Int32
  deriving Nbt.Repr

private def compiled : Option (Array RawNode) :=
  ((Lean.Json.parse (include_str ".." / ".lake" / "build" / "hyphenation.json")).bind Lean.fromJson?).toOption

private def trie : Nbt.Global (Array Node) :=
  Nbt.Global.init "patterns" (.key "nodes") <|
    (compiled.get (by native_decide)).map fun n =>
      ⟨Int32.ofNat n.base, n.next.map Int32.ofNat, n.weights.map Int32.ofNat⟩

/-- One alphabet index per input unit and one Liang weight per word boundary. -/
public structure Breaks where
  letters : Array Int32 := #[]
  weights : Array Int32 := #[0]
  deriving Nbt.Repr

private def node (i : Val Int32) : Nbt.Access (Val Int32) (Array Node) Node := Nbt.Access.root.at i

@[mcfunction]
private def overlay (page : Val (Nbt.Ref Breaks)) (state origin left right : Val Int32) : Prog grade Unit := do
  let values := (node state).then Node.Nbt.weights
  let n ← Nbt.length trie values
  let rec loop (i : Val Int32) : Prog grade Unit := do
    if i >= n then return Val.unit
    else
      Task.checkpoint
      let packed ← Nbt.readI32 trie (values.at i)
      let off ← packed / 16
      let atPos := origin + off
      if atPos >= left && atPos <= right then
        let weight ← packed % 16
        let old ← page.weights[atPos]
        if weight > old then (Nbt.set page (Breaks.Nbt.weights.at atPos) (.i32 weight)).ignore
      loop (i + 1)
  loop 0

@[mcfunction]
private def patternsAt (page : Val (Nbt.Ref Breaks)) (first stop origin root rightMin : Val Int32) :
    Prog grade Unit := do
  let rec descend (i state : Val Int32) : Prog grade Unit := do
    if i > stop then return Val.unit
    else
      Task.checkpoint
      let letter ← (do
        if i < first || i == stop then return (0 : Val Int32)
        else Nbt.readI32 page (Breaks.Nbt.letters.at i) : Prog IR.Nbt.readGrade Int32)
      let base ← trie[state].base
      let slot := letter - base
      if slot < 0 then return Val.unit
      let child ← (Nbt.readI32 trie (((node state).then Node.Nbt.next).at slot)).getD (I32.lit 0)
      if child == 0 then return Val.unit
      overlay.call page child origin (first + 2) (stop - rightMin)
      descend (i + 1) child
  descend origin root

@[mcfunction]
private def word (page : Val (Nbt.Ref Breaks)) (start stop language : Val Int32) : Prog grade Unit := do
  let rightMin ← (do if language == 2 then return (2 : Val Int32) else return 3 : Prog .pure Int32)
  if stop - start < 2 + rightMin then return Val.unit
  let rec scan (origin : Val Int32) : Prog grade Unit := do
    if origin >= stop then return Val.unit
    else
      Task.checkpoint
      patternsAt.call page start stop origin language rightMin
      scan (origin + 1)
  scan (start - 1)

/-- Overlay the selected TeX language's patterns on each contiguous alphabetic run.
The output retains the largest matching weight. Odd weights admit a discretionary break. -/
@[mcfunction]
public def mark (page : Val (Nbt.Ref Breaks)) (language : Val Int32) : Prog grade Unit := do
  if language == 0 then return Val.unit
  let n ← Nbt.length page Breaks.Nbt.letters
  let rec scan (i start : Val Int32) : Prog grade Unit := do
    if i >= n then
      if start < n then word.call page start n language
    else
      Task.checkpoint
      let letter ← page.letters[i]
      if letter == 0 then
        if start < i then word.call page start i language
        scan (i + 1) (i + 1)
      else scan (i + 1) start
  scan 0 0

public def register : Datapack.Builder Unit := do
  Datapack.global trie
  Datapack.json "credits" "hyphenation" (Lean.Json.mkObj [
    ("en-US", Lean.toJson (include_str ".." / "assets" / "hyphenation" / "en-us-NOTICE.txt")),
    ("la", Lean.toJson (include_str ".." / "assets" / "hyphenation" / "la-NOTICE.txt"))])

end Typesetting.Hyphenation
