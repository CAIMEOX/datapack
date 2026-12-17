module

public import Typesetting.Model
public meta import Typesetting.Model
import Lean.Data.Json
meta import Oria

namespace Typesetting.Figures

open Oria

-- A single bitmap can't reserve several text baselines. Each entry contains
-- the same illustration sliced at the native pitch of its destination.
private structure Picture where
  width : Nat
  height : Nat
  wall : Array String
  page : Array String
  deriving Lean.FromJson

private structure Icon where
  width : Nat
  glyph : String
  deriving Lean.FromJson

private structure Catalog where
  figures : Array Picture
  icons : Array Icon
  deriving Lean.FromJson

-- Lake tracks this generated catalog alongside the font pack.
private def loaded : Option Catalog :=
  ((Lean.Json.parse (include_str ".." / "assets" / "illustrations" / "glyphs.json")).bind Lean.fromJson?).toOption

private def catalog := loaded.get (by native_decide)

public structure Asset where
  width : Int32
  height : Int32
  wall : Array Span
  page : Array Span
  deriving Nbt.Repr

public structure Library where
  figures : Array Asset
  icons : Array Box
  deriving Nbt.Repr

private def glyph (text : String) : Span := {text, font := "typesetting:illustration"}

public def library : Library := {
  figures := catalog.figures.map fun f =>
    ⟨Int32.ofNat f.width, Int32.ofNat f.height, f.wall.map glyph, f.page.map glyph⟩
  icons := catalog.icons.map fun f =>
    {spans := #[glyph f.glyph], normal2 := Int32.ofNat (2*f.width), uniform2 := Int32.ofNat (2*f.width)} }

#guard catalog.figures.all fun f => f.width > 0 && f.width <= 256 && f.height > 0 &&
  f.wall.size == (f.height+9)/10 && f.page.size == (f.height+8)/9

public abbrev left : Int32 := 1
public abbrev right : Int32 := 2
public abbrev block : Int32 := 3

/-- One rectangular exclusion, anchored at the first physical row of
a paragraph. The line solver only needs the width of the exclusion and
the number of consecutive rows it covers. -/
@[value_type]
public structure Shape where
  image : Int32
  width : Int32
  rows : Int32
  gap : Int32
  side : Int32
  deriving Oria.Object

/-- Body and artwork coordinates within one physical row. A zero body
measure means that the row consumes vertical space without consuming text. -/
@[value_type]
public structure LineSlot where
  x : Int32
  width : Int32
  imageX : Int32
  deriving Oria.Object

public def slot (width : Val Int32) (shape : Val Shape) (row : Val Int32) : Prog .failure LineSlot := do
  if row >= shape.rows then return {x := 0, width := width, imageX := 0}
  else if shape.side == I32.lit block then
    let x ← (width - shape.width) / 2
    return {x := 0, width := 0, imageX := x}
  else
    let rest := width - shape.width - shape.gap
    if shape.side == I32.lit left then
      return {x := shape.width + shape.gap, width := rest, imageX := 0}
    else return {x := 0, width := rest, imageX := width - shape.width}

/-- The two floating arrangements fit the column and leave the requested gap. -/
public theorem float_bounds (column image gap : Nat) (fits : image + gap ≤ column) :
    let body := column - image - gap
    image + gap + body = column ∧ body + gap ≤ column - image ∧ column - image + image = column := by
  omega

public theorem block_bounds (column image : Nat) (fits : image ≤ column) :
    (column - image) / 2 + image ≤ column := by omega

/-- Move the figure intact when its row band would cross the bottom edge. -/
public def padding (used rows page : Val Int32) : Prog .failure Int32 := do
  if page == 0 then return 0
  let offset ← used % page
  if offset + rows > page then return (page - offset)
  else return 0

public theorem page_bounds (offset rows capacity : Nat)
    (start : offset < capacity) (fits : rows ≤ capacity) :
    let skip := if offset + rows > capacity then capacity - offset else 0
    (skip = 0 ∧ offset + rows ≤ capacity) ∨ (offset + skip = capacity ∧ rows ≤ capacity) := by
  dsimp
  split <;> omega

end Typesetting.Figures
