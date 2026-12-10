module

public import Typesetting.Model
meta import Oria
meta import Oria.Datapack

namespace Typesetting.Scene

open Oria Oria.Std Oria.Std.Command.Arg

set_option maxHeartbeats 6000000

private structure Installation where
  placed : Int32 := 0
  origin : Array Float := #[0, 0, 0]
  deriving Nbt.Repr

private def installation : Nbt.Global Installation :=
  Nbt.Global.init "scene" (.key "installation") {}

@[mcfunction]
public def installed := Nbt.readI32 installation Installation.Nbt.placed

private def storage : DataTarget := .storage "typesetting:scene"
private def originPath : Nbt.Query := (Nbt.Path.key "installation").field "origin"
private def result := Score.scalar "placed_here" 0

/-- Locate the loaded shared press in the execution dimension. -/
@[expose] public def anchor : Oria.Command.Selector := .allEntities {
  entityType := some (.include (.id "minecraft:marker")),
  tags := [.include "typesetting.anchor"], limit := some 1 }

/-- Locate the press from the player's standing position. -/
@[expose] public def near : Oria.Command.Selector := .allEntities {
  entityType := some (.include (.id "minecraft:marker")),
  tags := [.include "typesetting.anchor"], distance := some (.atMost 6), limit := some 1 }

private def player : Oria.Command.Selector := .self {
  entityType := some (.include (.id "minecraft:player")) }

private def spawned (tag : String) : Oria.Command.Selector := .allEntities {
  tags := [.include "typesetting.part", .include tag], distance := some (.atMost 5) }

private def parts : Oria.Command.Selector := .allEntities {
  tags := [.include "typesetting.part"], distance := some (.atMost 5) }

private def clearAt (whereAt : BlockPos) : Execute.Step EncodedVal :=
  .when (.block whereAt {id := .id "minecraft:air"})

private def loaded := [
  Execute.Step.when (.loaded (.relative (-2) 0 0)),
  Execute.Step.when (.loaded (.relative 2 0 1))]

private def free := [
  clearAt (.relative (-2) 0 0), clearAt (.relative (-2) 1 0),
  clearAt (.relative (-2) 2 0), clearAt (.relative (-2) 3 0),
  clearAt (.relative 2 0 0), clearAt (.relative 2 1 0),
  clearAt (.relative 2 2 0), clearAt (.relative 2 3 0),
  clearAt (.relative (-1) 0 0), clearAt (.relative (-1) 1 0),
  clearAt (.relative (-1) 2 0), clearAt (.relative (-1) 3 0),
  clearAt (.relative 0 0 0), clearAt (.relative 0 1 0),
  clearAt (.relative 0 2 0), clearAt (.relative 0 3 0),
  clearAt (.relative 1 0 0), clearAt (.relative 1 1 0),
  clearAt (.relative 1 2 0), clearAt (.relative 1 3 0),
  clearAt (.relative 0 0 1), clearAt (.relative 0 1 1)]

private def display (block : String) (x y z sx sy sz : Float32) := show Prog _ Unit from do
  (Summon.at "minecraft:block_display" (.relative 0 0 0)
    (some (.value (nbt% {
      Tags: ["typesetting.part"], block_state: {id: $(block)},
      transformation: {translation: [$(x), $(y), $(z)], scale: [$(sx), $(sy), $(sz)],
        left_rotation: [0f, 0f, 0f, 1f], right_rotation: [0f, 0f, 0f, 1f]}
    })))).ignore

@[mcfunction]
private def build := show Prog _ Unit from do
  let installed ← (Summon.at "minecraft:marker" (.relative 0 0 0)
    (some (.value (nbt% {Tags: ["typesetting.part", "typesetting.anchor"]})))).isSuccess
  if !installed then return Val.unit
  (Data.modify storage originPath .set
    (.from (.entity (.selector anchor)) (some (.key "Pos")))).ignore
  (Nbt.set installation Installation.Nbt.placed (.i32 1)).ignore
  (Setblock.set (.relative (-2) 0 0) {id := "minecraft:oak_planks"} .keep).ignore
  (Setblock.set (.relative 2 3 0) {id := "minecraft:spruce_planks"} .keep).ignore
  display "minecraft:stripped_dark_oak_wood" (-1.6) 0.1 (-0.40) 3.2 3.68 0.24
  display "minecraft:black_concrete" (-1.46) 0.96 (-0.16) 2.92 2.35 0.08
  display "minecraft:polished_blackstone" (-1.71) 0 (-0.37) 3.42 0.18 0.62
  display "minecraft:polished_blackstone" (-1.71) 3.66 (-0.37) 3.42 0.16 0.62
  display "minecraft:chiseled_bookshelf" (-1.46) 0.20 (-0.12) 0.72 0.72 0.36
  display "minecraft:chiseled_bookshelf" 0.74 0.20 (-0.12) 0.72 0.72 0.36
  display "minecraft:lectern" (-0.48) 0.19 (-0.16) 0.96 0.96 0.75
  (Summon.at "minecraft:text_display" (.relative 0 (.decimal 3.39) 0)
    (some (.value (nbt% {
      Tags: ["typesetting.part"], text: {text: "Village Press", color: "#efc98b", bold: true},
      billboard: "fixed", shadow: true, background: 0, brightness: {block: 15, sky: 15},
      transformation: {scale: [0.62f, 0.62f, 1f], translation: [0f, 0f, 0f],
        left_rotation: [0f, 0f, 0f, 1f], right_rotation: [0f, 0f, 0f, 1f]}
    })))).ignore
  (Summon.at "minecraft:interaction" (.relative 0 (.decimal 0.25) (.decimal 0.45))
    (some (.value (nbt% {Tags: ["typesetting.part", "typesetting.control"],
      width: 3.08f, height: 3.35f, response: true})))).ignore
  result.write 0 (I32.lit 1)
  (Tellraw.text .self "Village Press installed. Look north and right-click the press.").ignore

/-- Open the shared press from nearby, or install it three blocks north in clear space. -/
@[mcfunction]
public def place := show Prog _ Bool from do
  result.write 0 (I32.lit 0)
  Execute.forEach [.when (.entity player), .at .self, .when (.dimension "minecraft:overworld")] do
    Execute.forEach [.when (.entity near)] do
      result.write 0 (I32.lit 1)
    Execute.forEach [.unless (.entity near)] do
      let placed ← installation.placed
      if placed == 0 then
        Execute.forEach ([.align .xyz, .positioned (.relative (.decimal 0.5) 0 (.decimal (-2.5)))] ++
          loaded ++ free) do
          build.call
  let success ← result.read 0
  if success == 0 then
    (Tellraw.text .self "Use the existing press, or stand in the Overworld with clear space three blocks north.").ignore
  return success == 1

@[mcfunction]
private def prune := show Prog _ Unit from do
  Execute.forEach [.when (.entity (spawned "typesetting.sign")),
    .when (.block (.relative (-2) 1 0) {
      id := .id "minecraft:oak_sign", data := some (.value (nbt% {is_waxed: true})) })] do
    (Setblock.set (.relative (-2) 1 0) {id := "minecraft:air"} .strict).ignore
  Execute.forEach [.when (.entity (spawned "typesetting.hanging")),
    .when (.block (.relative 2 2 0) {
      id := .id "minecraft:spruce_hanging_sign", data := some (.value (nbt% {is_waxed: true})) })] do
    (Setblock.set (.relative 2 2 0) {id := "minecraft:air"} .strict).ignore
  Execute.forEach [.when (.block (.relative (-2) 0 0) {id := .id "minecraft:oak_planks"})] do
    (Setblock.set (.relative (-2) 0 0) {id := "minecraft:air"} .strict).ignore
  Execute.forEach [.when (.block (.relative 2 3 0) {id := .id "minecraft:spruce_planks"})] do
    (Setblock.set (.relative 2 3 0) {id := "minecraft:air"} .strict).ignore
  (Kill.run (.selector parts)).ignore
  (Nbt.set installation Installation.Nbt.placed (.i32 0)).ignore
  (Tellraw.text .self "Village Press removed.").ignore

/-- Remove the station near its saved origin, including a station with a missing anchor. -/
@[mcfunction]
public def remove := show Prog _ Unit from do
  Execute.forEach [.when (.entity player), .at .self, .when (.dimension "minecraft:overworld")] do
    let placed ← installation.placed
    if placed != 0 then
      let x ← Data.get storage (some (originPath.at 0))
      let y ← Data.get storage (some (originPath.at 1))
      let z ← Data.get storage (some (originPath.at 2))
      Execute.forEach [.positioned (.absolute (.dynamic x) (.dynamic y) (.dynamic z)),
        .when (.entity (.self {distance := some (.atMost 6)}))] do
        Execute.forEach loaded do
          prune.call

/-- Register the press location and synchronous placement result. -/
public def register : Datapack.Builder Unit := do
  Datapack.global installation
  Datapack.score result

end Typesetting.Scene
