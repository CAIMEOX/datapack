module

public import Typesetting.Model

namespace Typesetting.RichText

open Oria

public inductive Face where
  | inheritClient | normal | uniform

public structure TextRun where
  text : String
  bold : Bool := false
  italic : Bool := false
  color : Option String := none
  face : Face := .inheritClient

public inductive InlineSprite where
  | atlas (atlas sprite : String)
  | player (name : String)

/-- A baseline-aligned entry from the icon section of the resource catalog. -/
public structure InlineImage where
  id : Nat

public inductive Inline where
  | text (run : TextRun)
  | sprite (value : InlineSprite)
  | icon (value : InlineImage)

public inductive Placement where
  | left | right | block

public structure Figure where
  id : Nat
  placement : Placement := .left
  gap : Nat := 4
  bottom : Nat := 2

public structure Paragraph where
  spans : Array Inline
  figure : Option Figure := none

private def inlineData : Inline → Nbt.Value .compound
  | .text r =>
    let font := match r.face with
      | .inheritClient => "minecraft:default"
      | .uniform => "minecraft:uniform"
      | .normal => "typesetting:normal"
    match r.color with
    | none => nbt% {text: $(r.text), font: $(font), bold: $(r.bold), italic: $(r.italic)}
    | some c => nbt% {text: $(r.text), font: $(font), bold: $(r.bold), italic: $(r.italic), color: $(c)}
  | .sprite (.atlas a s) => nbt% {type:"object", object:"atlas", atlas: $(a), sprite: $(s)}
  | .sprite (.player name) => nbt% {type:"object", object:"player", player: $(name)}
  | .icon i => nbt% {icon: $(Int32.ofNat i.id)}

/-- Encode the same list accepted by the in-game document entry. -/
public def encode (paragraphs : Array Paragraph) : Array (Nbt.Value .compound) :=
  paragraphs.map fun p =>
    let spans := p.spans.map inlineData
    match p.figure with
    | none => nbt% {spans: $(spans)}
    | some f =>
      let side : Int32 := match f.placement with
        | .left => 1
        | .right => 2
        | .block => 3
      nbt% {image: $(Int32.ofNat f.id), side: $(side), gap: $(Int32.ofNat f.gap),
            bottom: $(Int32.ofNat f.bottom), spans: $(spans)}

public def sample := encode #[
  {figure := some {id := 1}, spans := #[
    .text {text := "East Gate", bold := true, color := some "dark_aqua"},
    .text {text := " Take the bridge by the river. Follow the rail to the "},
    .text {text := "mine", italic := true}, .text {text := ". Bring a "},
    .sprite (.atlas "minecraft:items" "minecraft:item/diamond"), .text {text := " for the guard."}]},
  {figure := some {id := 4, placement := .right}, spans := #[
    .text {text := "归途 ", bold := true, color := some "gold"}, .icon ⟨1⟩,
    .text {text := " 沿铁轨返回，把地图交给守夜人。"},
    .text {text := " North Gate", face := .uniform, italic := true}]},
  {figure := some {id := 5, placement := .block}, spans := #[
    .text {text := "Village Press", italic := true}]}]

end Typesetting.RichText
