module

public import Chip8.Cartridges
meta import Oria
meta import Oria.Datapack
meta import Chip8.Cartridges

namespace Chip8.View

open Oria Oria.Std Oria.Std.Command.Arg

set_option maxHeartbeats 3000000

@[expose] public def cabinet (near : Bool := false) : Oria.Command.Selector :=
  .allEntities {
    entityType := some (.include (.id "minecraft:marker")),
    tags := [.include "chip8.cabinet"], limit := some 1,
    distance := if near then some (.atMost 6) else none}

@[expose] public def parts : Oria.Command.Selector := .allEntities {
  tags := [.include "chip8.part"], distance := some (.atMost 8) }

private def pieces : Oria.Command.Selector := .allEntities {
  tags := [.include "chip8.part", .exclude "chip8.cabinet"], distance := some (.atMost 8) }

@[expose] public def seat (tag : String) : Oria.Command.Selector := .allEntities {
  entityType := some (.include (.id "minecraft:armor_stand")), limit := some 1,
  tags := [.include "chip8.part", .include "chip8.seat", .include tag],
  distance := some (.atMost 8) }

private def rows : Oria.Command.Selector := .allEntities {
  entityType := some (.include (.id "minecraft:text_display")),
  tags := [.include "chip8.part", .include "chip8.row"], distance := some (.atMost 8) }

private def rowTarget (row : Nat) : Oria.Command.Selector := .allEntities {
  tags := [.include "chip8.part", .include "chip8.row", .include s!"chip8.r{row}"],
  distance := some (.atMost 8), limit := some 1 }

private structure Pixels where
  text : String
  color : String
  font : String := "minecraft:uniform"
  deriving Nbt.Repr

private structure Span where
  text : String := ""
  extra : Array Pixels := #[]
  deriving Nbt.Repr

private structure Row where
  text : String := ""
  extra : Array Span := Array.replicate 8 {extra := #[]}
  deriving Nbt.Repr

private def defaultColors : Cartridges.Palette := ⟨"#b7f58b", "#101910"⟩

private def palette (colors : Cartridges.Palette) : Array Span := (Array.range 256).map fun byte =>
  {extra := (Array.range 8).map fun bit =>
    {text := "█", color := if byte.testBit (7 - bit) then colors.foreground else colors.background}}

private def invalid : Array Int32 := Array.replicate 256 (-1)

private structure Screen where
  palette : Array Span := View.palette defaultColors
  row : Row := {}
  shown : Array Int32 := invalid
  deriving Nbt.Repr

private def screen : Nbt.Global Screen := Nbt.Global.init "ui" (.key "screen") {}

private def memoryGrade : Grade := ⟨Req.none, Eff.memoryRead ||| Eff.memoryWrite ||| Eff.failure⟩

private def invalidateRows := show Prog _ Unit from do
  (Nbt.set screen Screen.Nbt.shown (.literal invalid)).ignore
  (Nbt.set VM.cpu VM.Image.Nbt.dirty (.literal VM.allDirty)).ignore
  (Nbt.set VM.cpu VM.Image.Nbt.dirtyCount (.i32 32)).ignore

private def useColors (colors : Cartridges.Palette) : Prog memoryGrade Bool :=
  (Nbt.set screen Screen.Nbt.palette (.literal (palette colors))).isSuccess.weaken

@[mcfunction]
private def updatePalette (id : Val Int32) : Prog memoryGrade Unit := do
  let updated ← Cartridges.palettes.foldr (init := useColors defaultColors) fun (code, colors) rest =>
    show Prog memoryGrade Bool from do
      if id == I32.lit (Int32.ofNat code) then useColors colors else rest
  if updated then invalidateRows

private structure Marquee where
  text : String
  color : String := "#b7f58b"
  deriving Nbt.Repr

private def titles (values : Array Marquee := #[]) : Nbt.Global (Array Marquee) :=
  Nbt.Global.init "ui" (.key "titles") values

private def marquees : Array Marquee :=
  Cartridges.choices.map fun (_, title) => {text := s!"{title}  |  Right-click for menu"}

public def register : Datapack.Builder Unit := do
  Datapack.global screen
  Datapack.global (titles marquees)

@[mcfunction]
public def refreshTitles := (Nbt.set (titles #[]) Nbt.Access.root (.literal marquees)).ignore

/-- Apply the cartridge's display palette and update its world-space label. -/
@[mcfunction]
public def setCartridge (cart : Val Int32) := show Prog _ Unit from do
  let index ← Cartridges.position.call cart
  if index < 0 then return Val.unit
  updatePalette.call cart
  let target : Target := .selector (.allEntities {
    tags := [.include "chip8.marquee"], limit := some 1, distance := some (.atMost 8) })
  (Nbt.store (titles #[]) (Nbt.Access.root.at index) (.entity target) (.key "text")).ignore

private def seatStorage : DataTarget := .storage "chip8:ui"

private def ensureSeat (tag : String) (uuid : Nbt.Query) (x : Float) := show Prog _ Unit from do
  Execute.forEach [.unless (.entity (seat tag))] do
    let _ ← Summon.at "minecraft:armor_stand" (.relative (.decimal x) (.decimal 0.70) (.decimal 2.6))
      (some (.value (nbt% {Tags: ["chip8.part", "chip8.seat", $(tag)],
        Invisible: true, Marker: true, NoGravity: true, Invulnerable: true, Silent: true,
        Rotation: [180f, 0f]})))
    Execute.forEach [.as (seat tag)] do
      (Data.modify seatStorage uuid .set (.from (.entity .self) (some (.key "UUID")))).ignore

/-- Minecraft saves a player's sole carrier at logout. Give any replacement a fresh UUID so
vanilla can load the saved vehicle on reconnect without colliding with the replacement. -/
@[mcfunction]
public def ensureSeats := show Prog _ Unit from do
  ensureSeat "chip8.seat1" (.key "seat1Uuid") (-0.61)
  ensureSeat "chip8.seat2" (.key "seat2Uuid") 0.61

private def ejectStale := show Prog _ Unit from do
  Execute.forEach [Execute.Step.on .passengers] do
    (Ride.dismount .self).ignore
  (Kill.run .self).ignore

private def discardIfStale (uuid : Nbt.Query) := show Prog _ Unit from do
  Execute.forEach [.unless (.data seatStorage uuid)] do
    ejectStale
  Execute.forEach [.when (.data seatStorage uuid)] do
    (Data.modify seatStorage (.key "seatUuidProbe") .set (.from seatStorage (some uuid))).ignore
    let outdated ← (Data.modify seatStorage (.key "seatUuidProbe") .set
      (.from (.entity .self) (some (.key "UUID")))).isSuccess
    if outdated then ejectStale

private def carrier (tag : String) : Oria.Command.Selector.Filters := {
  entityType := some (.include (.id "minecraft:armor_stand")),
  tags := [.include "chip8.part", .include "chip8.seat", .include tag] }

private def discardStaleSeat (tag : String) (uuid : Nbt.Query) := show Prog _ Unit from do
  Execute.forEach [.as (.allEntities {carrier tag with distance := some (.atMost 8)})] do
    discardIfStale uuid

/-- Remove old saved carriers near the anchor before reconciling passengers or sampling keys. -/
@[mcfunction]
public def discardStaleSeats := show Prog _ Unit from do
  discardStaleSeat "chip8.seat1" (.key "seat1Uuid")
  discardStaleSeat "chip8.seat2" (.key "seat2Uuid")

/-- A saved mount can return after a cabinet is removed or moved to another dimension.
Check only the vehicles currently carrying an online player. -/
@[mcfunction]
public def discardStaleMounts := show Prog _ Unit from do
  Execute.forEach [.as .allPlayers, Execute.Step.on .vehicle] do
    Execute.forEach [.when (.entity (.self (carrier "chip8.seat1")))] do
      discardIfStale (.key "seat1Uuid")
    Execute.forEach [.when (.entity (.self (carrier "chip8.seat2")))] do
      discardIfStale (.key "seat2Uuid")

@[mcfunction]
public def resetSeats := show Prog _ Unit from do
  (Data.remove seatStorage (.key "seat1Uuid")).ignore
  (Data.remove seatStorage (.key "seat2Uuid")).ignore

private def spawnRow (row : Nat) := show Prog _ Unit from do
  -- The uniform full-block glyph advances five font units and has an eight-unit ink height.
  -- At 0.025 blocks per font unit, these scales give a 0.05 pitch on both screen axes.
  let y := 2.51 - Float.ofNat row * 0.05
  (Summon.at "minecraft:text_display" (.relative 0 (.decimal y) 0)
    (some (.value (nbt% {
      Tags: ["chip8.part", "chip8.row", $(s!"chip8.r{row}")],
      text: {text: " "}, billboard: "fixed", line_width: 800, background: 0,
      brightness: {block: 15, sky: 15}, view_range: 0.5f,
      transformation: {translation: [0f, 0f, 0f],
        left_rotation: [0f, 0f, 0f, 1f], scale: [0.4f, 0.2f, 1f],
        right_rotation: [0f, 0f, 0f, 1f]}
    })))).ignore
  Execute.forEach [.as (rowTarget row)] do
    (Scoreboard.set .self "chip.row" (.static (Int32.ofNat row))).ignore
    (Scoreboard.set .self "chip.emit" 0).ignore

private def casing (block : String) (position : Vec3) (scale : Array Float32) :=
  (Summon.at "minecraft:block_display" position
    (some (.value (nbt% {Tags: ["chip8.part"], block_state: {id: $(block)},
      transformation: {translation: [0f, 0f, 0f], left_rotation: [0f, 0f, 0f, 1f],
        scale: $(scale), right_rotation: [0f, 0f, 0f, 1f]}})))).ignore

private def spawnGrade : Grade := (Summon.grade (some (.relative 0 0 0))).handled

private def spawnRows : Nat → Prog spawnGrade Unit
  | 0 => (Prog.pure Val.unit).weaken
  | count + 1 => do
    spawnRows count
    spawnRow count

@[mcfunction]
public def build := show Prog _ Unit from do
  invalidateRows
  casing "minecraft:polished_blackstone" (.relative (.decimal (-1.73)) (.decimal 0.72) (.decimal (-0.21)))
    #[3.46, 2.16, 0.17]
  casing "minecraft:black_concrete" (.relative (.decimal (-1.6)) (.decimal 0.9) (.decimal (-0.04)))
    #[3.2, 1.63, 0.03]
  casing "minecraft:gray_concrete" (.relative (.decimal (-1.48)) 0 (.decimal (-0.46)))
    #[2.96, 0.8, 0.54]
  casing "minecraft:cyan_terracotta" (.relative (.decimal (-1.74)) (.decimal 0.72) (.decimal (-0.23)))
    #[3.48, 0.18, 0.59]
  casing "minecraft:cyan_terracotta" (.relative (.decimal (-1.74)) (.decimal 0.9) (.decimal (-0.23)))
    #[0.11, 1.98, 0.28]
  casing "minecraft:cyan_terracotta" (.relative (.decimal 1.63) (.decimal 0.9) (.decimal (-0.23)))
    #[0.11, 1.98, 0.28]
  (Summon.at "minecraft:text_display" (.relative 0 (.decimal 2.69) 0)
    (some (.value (nbt% {Tags: ["chip8.part", "chip8.marquee"],
      text: {text: "CHIP-8   ·   Right-click for menu", color: "#b7f58b"},
      billboard: "fixed", background: 0, brightness: {block: 15, sky: 15},
      transformation: {translation: [0f, 0f, 0f], left_rotation: [0f, 0f, 0f, 1f],
        scale: [0.55f, 0.55f, 1f], right_rotation: [0f, 0f, 0f, 1f]}})))).ignore
  (Summon.at "minecraft:interaction" (.relative 0 (.decimal 0.72) 0)
    (some (.value (nbt% {Tags: ["chip8.part", "chip8.control"],
      width: 3.4f, height: 2.17f, response: true})))).ignore
  discardStaleSeats.call
  ensureSeats.call
  spawnRows 32

private def pieceCount := Score.scalar "piece_count" 0

public def registerScratch : Datapack.Builder Unit := Datapack.score pieceCount

/-- Check for absent scene entities only when the anchor becomes available. -/
@[mcfunction]
public def needsRepair := show Prog _ Bool from do
  pieceCount.write 0 (I32.lit 0)
  Execute.forEach [.as pieces] do
    let count ← pieceCount.read 0
    pieceCount.write 0 (count + 1)
  let count ← pieceCount.read 0
  return count != 42

/-- Recreate the cabinet about its existing anchor without resetting the CPU. -/
@[mcfunction]
public def rebuild := show Prog _ Unit from do
  (Kill.run (.selector pieces)).ignore
  build.call

private def changed (base : Val Int32) := show Prog memoryGrade Bool from do
  let rec compare (column : Val Int32) : Prog memoryGrade Bool := do
    if column == 8 then return Oria.Bool.lit false
    let byte ← VM.cpu.frame[base + column]
    let shown ← screen.shown[base + column]
    if byte != shown then return Oria.Bool.lit true
    compare (column + 1)
  compare 0

@[mcfunction]
private def publish := show Prog _ Unit from do
  let row ← Scoreboard.get .self "chip.row"
  let dirty ← VM.cpu.dirty[row]
  if dirty == 0 then return Val.unit
  let base := row * 8
  let different ← changed base
  if different then
    let rec assemble (column : Val Int32) : Prog memoryGrade Unit := do
      if column == 8 then return Val.unit
      let byte ← VM.cpu.frame[base + column]
      (Nbt.copy screen ((Screen.Nbt.row.then Row.Nbt.extra).at column)
        screen (Screen.Nbt.palette.at byte)).ignore
      (Nbt.set screen (Screen.Nbt.shown.at (base + column)) (.i32 byte)).ignore
      assemble (column + 1)
    assemble 0
    (Nbt.store screen Screen.Nbt.row (.entity .self) (.key "text")).ignore
    (Scoreboard.add (.one .self) "chip.emit" 1).ignore
  (Nbt.set VM.cpu (VM.Image.Nbt.dirty.at row) (.i32 0)).ignore
  let pending ← VM.cpu.dirtyCount
  (Nbt.set VM.cpu VM.Image.Nbt.dirtyCount (.i32 (pending - 1))).ignore

/-- Visit the row entities only when the VM has drawn or explicitly invalidated its frame. -/
@[mcfunction]
public def flush := show Prog _ Unit from do
  let pending ← VM.cpu.dirtyCount
  if pending > 0 then
    Execute.forEach [.as rows] do
      publish.call

end Chip8.View
