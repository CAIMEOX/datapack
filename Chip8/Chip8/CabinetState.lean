module

public import Chip8.View
meta import Oria
meta import Oria.Datapack
meta import Chip8.View

namespace Chip8.CabinetState

open Oria Oria.Std Oria.Std.Command.Arg

public def empty : Array Int32 := #[0, 0, 0, 0]

public structure Session where
  placed : Int32 := 0
  origin : Array Float := #[0.0, 0.0, 0.0]
  dimension : String := ""
  dimensionProbe : String := ""
  paused : Int32 := 1
  seat1 : Array Int32 := empty
  seat2 : Array Int32 := empty
  deriving Nbt.Repr

public def state : Nbt.Global Session := Nbt.Global.init "state" (.key "cabinet") {}
public def register : Datapack.Builder Unit := Datapack.global state

@[expose] public def participant : Oria.Command.Selector := .self {
  entityType := some (.include (.id "minecraft:player")), gameMode := some (.exclude .spectator) }

private def saved : DataTarget := .storage "chip8:state"
private def originPath : Nbt.Query := (Nbt.Path.key "cabinet").field "origin"
private def dimensionPath : Nbt.Query := (Nbt.Path.key "cabinet").field "dimension"
private def dimensionProbePath : Nbt.Query := (Nbt.Path.key "cabinet").field "dimensionProbe"

public def dimensionField : Nbt.Query := .key "Dimension"

/-- Remember the player's precise placement before the cabinet begins ticking. -/
@[mcfunction]
public def rememberAnchor := show Prog _ Unit from do
  (Data.modify saved originPath .set (.from (.entity .self) (some (.key "Pos")))).ignore
  (Data.modify saved dimensionPath .set (.from (.entity .self) (some dimensionField))).ignore

public def originWord (i : Int32) := Data.get (.storage "chip8:state") (some (originPath.at i))

/-- Native data modify succeeds only on a change, so a probe reports a mismatched dimension. -/
@[mcfunction]
public def sameDimension := show Prog _ Bool from do
  (Data.modify saved dimensionProbePath .set (.from saved (some dimensionPath))).ignore
  let changed ← (Data.modify saved dimensionProbePath .set
    (.from (.entity .self) (some dimensionField))).isSuccess
  return !changed

/-- Restore the full NBT position on the newly summoned marker before building any pieces. -/
@[mcfunction]
public def restorePosition := show Prog _ Unit from do
  (Data.modify (.entity .self) (.key "Pos") .set (.from saved (some originPath))).ignore

private def uuid (word : Int32) := Data.get (.entity .self) (some ((Nbt.Path.key "UUID").at word))

/-- Read identity from the native player even if its profile name has changed. -/
@[mcfunction]
public def owns (role : Val Int32) := show Prog _ Bool from do
  let a ← uuid 0
  let b ← uuid 1
  let c ← uuid 2
  let d ← uuid 3
  if role == 1 then
    let x ← state.seat1[0]
    let y ← state.seat1[1]
    let z ← state.seat1[2]
    let w ← state.seat1[3]
    return a == x && b == y && c == z && d == w
  let x ← state.seat2[0]
  let y ← state.seat2[1]
  let z ← state.seat2[2]
  let w ← state.seat2[3]
  return a == x && b == y && c == z && d == w

@[mcfunction]
public def remember (role : Val Int32) := show Prog _ Unit from do
  let a ← uuid 0
  let b ← uuid 1
  let c ← uuid 2
  let d ← uuid 3
  if role == 1 then
    (Nbt.set state (Session.Nbt.seat1.at 0) (.i32 a)).ignore
    (Nbt.set state (Session.Nbt.seat1.at 1) (.i32 b)).ignore
    (Nbt.set state (Session.Nbt.seat1.at 2) (.i32 c)).ignore
    (Nbt.set state (Session.Nbt.seat1.at 3) (.i32 d)).ignore
  else
    (Nbt.set state (Session.Nbt.seat2.at 0) (.i32 a)).ignore
    (Nbt.set state (Session.Nbt.seat2.at 1) (.i32 b)).ignore
    (Nbt.set state (Session.Nbt.seat2.at 2) (.i32 c)).ignore
    (Nbt.set state (Session.Nbt.seat2.at 3) (.i32 d)).ignore

@[mcfunction]
public def occupied (role : Val Int32) := show Prog _ Bool from do
  if role == 1 then
    let a ← state.seat1[0]
    let b ← state.seat1[1]
    let c ← state.seat1[2]
    let d ← state.seat1[3]
    return a != 0 || b != 0 || c != 0 || d != 0
  let a ← state.seat2[0]
  let b ← state.seat2[1]
  let c ← state.seat2[2]
  let d ← state.seat2[3]
  return a != 0 || b != 0 || c != 0 || d != 0

@[mcfunction]
public def forget (role : Val Int32) := show Prog _ Unit from do
  if role == 1 then
    (Nbt.set state Session.Nbt.seat1 (.literal empty)).ignore
  else
    (Nbt.set state Session.Nbt.seat2 (.literal empty)).ignore

public def setPaused (value : Val Int32) := (Nbt.set state Session.Nbt.paused (.i32 value)).ignore

@[mcfunction]
public def pause := show Prog _ Unit from do
  setPaused 1
  VM.clearKeys.call

private def seen1 := Score.scalar "seat1_seen" 0
private def seen2 := Score.scalar "seat2_seen" 0

/-- Validate the authoritative UUID against the passengers actually present on each seat. -/
@[mcfunction]
public def reconcile := show Prog _ Unit from do
  seen1.write 0 (I32.lit 0)
  seen2.write 0 (I32.lit 0)
  Execute.forEach [.as (View.seat "chip8.seat1"), Execute.Step.on .passengers] do
    Execute.forEach [.when (.entity participant)] do
      let owner ← owns.call 1
      if owner then seen1.write 0 (I32.lit 1)
      else (Ride.dismount .self).ignore
    Execute.forEach [.unless (.entity participant)] do
      (Ride.dismount .self).ignore
  Execute.forEach [.as (View.seat "chip8.seat2"), Execute.Step.on .passengers] do
    Execute.forEach [.when (.entity participant)] do
      let owner ← owns.call 2
      if owner then seen2.write 0 (I32.lit 1)
      else (Ride.dismount .self).ignore
    Execute.forEach [.unless (.entity participant)] do
      (Ride.dismount .self).ignore
  let first ← occupied.call 1
  let second ← occupied.call 2
  let p1 ← seen1.read 0
  let p2 ← seen2.read 0
  if first && p1 == 0 then
    forget.call 1
  if second && p2 == 0 then
    forget.call 2
  if (first && p1 == 0) || (second && p2 == 0) then
    pause.call

public def registerScratch : Datapack.Builder Unit := do
  Datapack.score seen1
  Datapack.score seen2

end Chip8.CabinetState
