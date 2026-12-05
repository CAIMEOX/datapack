module

public import Chip8.CabinetState
public import Chip8.Cartridges
public import Chip8.Input
meta import Oria
meta import Oria.Datapack
meta import Chip8.CabinetState
meta import Chip8.Cartridges
meta import Chip8.Input

namespace Chip8.Cabinet

open Oria Oria.Std Oria.Std.Command.Arg
open CabinetState (state)

set_option maxHeartbeats 3500000

private def player : Oria.Command.Selector := .self {
  entityType := some (.include (.id "minecraft:player")) }

private def sceneReady := Score.scalar "scene_ready" 0

private def nearby : Oria.Command.Selector := .allPlayers {distance := some (.atMost 8)}

-- The bounds cover the scene's entity positions, including both armor stands.
private def ready := [
  Execute.Step.when (.loaded (.relative (-2) 0 (-1))),
  Execute.Step.when (.loaded (.relative 2 0 (-1))),
  Execute.Step.when (.loaded (.relative (-2) 0 3)),
  Execute.Step.when (.loaded (.relative 2 0 3))]

@[mcfunction]
private def menu := show Prog _ Unit from do
  (Scoreboard.enable .self Input.objective).ignore
  Input.showMenu

@[mcfunction]
private def build := show Prog _ Unit from do
  if (← state.placed) != 0 then
    (Tellraw.text .self "A CHIP-8 cabinet is already placed.").ignore
    return Val.unit
  let _ ← Summon.at "minecraft:marker" (.relative 0 0 0)
    (some (.value (nbt% {Tags: ["chip8.part", "chip8.cabinet"]})))
  CabinetState.rememberAnchor.call
  (Nbt.set state CabinetState.Session.Nbt.placed (.i32 1)).ignore
  View.resetSeats.call
  View.build.call
  sceneReady.write 0 (I32.lit 1)
  Cartridges.load.call 1
  View.setCartridge.call 1
  CabinetState.pause.call
  View.flush.call
  menu.call

/-- Place the shared cabinet at the executing player's feet, facing south. -/
@[mcfunction]
public def place := show Prog _ Unit from do
  Execute.forEach [.when (.entity player), .at .self,
      .when (.data (.entity .self) CabinetState.dimensionField)] do
    Execute.forEach ready do
      build.call

/-- Open the same menu as the cabinet's physical right-click target. -/
@[mcfunction]
public def openMenu := show Prog _ Unit from do
  Execute.forEach [.when (.entity player), .at .self, .when (.entity (View.cabinet true))] do
    menu.call

@[mcfunction]
private def erase := show Prog _ Unit from do
  (Scoreboard.Group.reset ⟨.all, Input.objective⟩).ignore
  (Kill.run (.selector View.parts)).ignore
  View.resetSeats.call
  CabinetState.forget.call 1
  CabinetState.forget.call 2
  CabinetState.pause.call
  (Nbt.set state CabinetState.Session.Nbt.placed (.i32 0)).ignore
  sceneReady.write 0 (I32.lit 0)

private def nearSaved : Oria.Command.Selector := .self {distance := some (.atMost 7)}

private def clearPhysical (tag : String) := show Prog _ Unit from do
  Execute.forEach [.as (View.seat tag), Execute.Step.on .passengers] do
    (Ride.dismount .self).ignore

@[mcfunction]
private def clearSession := show Prog _ Unit from do
  Execute.forEach [.at (View.cabinet false)] do
    View.discardStaleSeats.call
    clearPhysical "chip8.seat1"
    clearPhysical "chip8.seat2"
  CabinetState.forget.call 1
  CabinetState.forget.call 2
  CabinetState.pause.call

@[mcfunction]
private def boot := show Prog _ Unit from do
  (Scoreboard.Objectives.add Input.objective .trigger).ignore
  (Scoreboard.Objectives.add "chip.row" .dummy).ignore
  (Scoreboard.Objectives.add "chip.emit" .dummy).ignore
  (Scoreboard.Group.reset ⟨.all, Input.objective⟩).ignore
  Execute.forEach [.as .allPlayers] do
    (Advancement.revoke .self (.only Input.click none)).ignore
  View.refreshTitles.call
  clearSession.call
  sceneReady.write 0 (I32.lit 0)

@[mcfunction]
private def mount (role : Val Int32) := show Prog _ Unit from do
  let cart ← Cartridges.current.read 0
  if cart > 50 then
    let installed ← Cartridges.position.call cart
    if installed < 0 then
      (Tellraw.text .self "Choose an installed cartridge before taking a seat.").ignore
      return Val.unit
  if role == 2 && cart != 2 then
    (Tellraw.text .self "Seat 2 is available for Pong 2.").ignore
    return Val.unit
  let occupied ← CabinetState.occupied.call role
  if occupied then
    (Tellraw.text .self "That seat is occupied.").ignore
    return Val.unit
  if role == 1 then
    let _ ← Ride.mount .self (.selector (View.seat "chip8.seat1"))
    CabinetState.remember.call 1
    (Rotate.run .self (.angles ⟨.absolute (-167), .absolute 0⟩)).ignore
  else
    let _ ← Ride.mount .self (.selector (View.seat "chip8.seat2"))
    CabinetState.remember.call 2
    (Rotate.run .self (.angles ⟨.absolute 167, .absolute 0⟩)).ignore
  let first ← CabinetState.occupied.call 1
  let fault ← VM.cpu.fault
  if first && fault == 0 then CabinetState.setPaused 0
  (Dialog.clear .self).ignore

@[mcfunction]
private def watch := show Prog _ Unit from do
  let first ← CabinetState.owns.call 1
  let second ← CabinetState.owns.call 2
  if first || second then
    (Ride.dismount .self).ignore
    if first then CabinetState.forget.call 1
    else CabinetState.forget.call 2
    CabinetState.pause.call
  (Dialog.clear .self).ignore

@[mcfunction]
private def canControl := show Prog _ Bool from do
  let first ← CabinetState.occupied.call 1
  let second ← CabinetState.occupied.call 2
  if !first && !second then return Oria.Bool.lit true
  let a ← CabinetState.owns.call 1
  let b ← CabinetState.owns.call 2
  return a || b

@[mcfunction]
private def select (cart : Val Int32) := show Prog _ Unit from do
  let index ← Cartridges.position.call cart
  if index < 0 then
    (Tellraw.text .self "This cartridge is unavailable. Choose another game or reinstall the ROM.").ignore
    return Val.unit
  if cart != 2 then
    clearPhysical "chip8.seat2"
    CabinetState.forget.call 2
  Cartridges.load.call cart
  View.setCartridge.call cart
  let first ← CabinetState.occupied.call 1
  if first || (cart >= 5 && cart <= 7) then CabinetState.setPaused 0
  else CabinetState.setPaused 1

@[mcfunction]
private def action (code : Val Int32) := show Prog _ Unit from do
  if code == 10 || code == 11 then
    mount.call (code - 9)
    return Val.unit
  if code == 12 then
    watch.call
    return Val.unit
  if code == 50 then
    menu.call
    return Val.unit
  let control ← canControl.call
  if !control then
    (Tellraw.text .self "The seated players control this cartridge.").ignore
    return Val.unit
  let cart ← Cartridges.current.read 0
  if (code >= 1 && code <= 7) || code > 50 then
    select.call code
    return Val.unit
  if code == 13 then
    select.call cart
    return Val.unit
  if code == 14 then
    let paused ← state.paused
    if paused == 0 then
      CabinetState.pause.call
      (Tellraw.text .self "CHIP-8 paused.").ignore
    else
      let fault ← VM.cpu.fault
      if fault != 0 then
        (Tellraw.text .self "Reset or select a cartridge before resuming.").ignore
        return Val.unit
      let first ← CabinetState.occupied.call 1
      if first || (cart >= 5 && cart <= 7) then
        CabinetState.setPaused 0
        (Tellraw.text .self "CHIP-8 resumed.").ignore
      else
        (Tellraw.text .self "Take seat 1 to resume.").ignore
    return Val.unit
  if !(Cartridges.usesKeypad cart) then
    (Tellraw.text .self "Choose a cartridge with hex keypad controls to use this panel.").ignore
    return Val.unit
  if code == 15 then
    (Dialog.show .self (.named "chip8:key_down")).ignore
  else if code == 49 then
    (Dialog.show .self (.named "chip8:key_up")).ignore
  else if code == 48 then
    (Nbt.set VM.cpu VM.Image.Nbt.keys (.literal (Array.replicate 16 (0 : Int32)))).ignore
  else if code >= 16 && code < 32 then
    (Nbt.set VM.cpu (VM.Image.Nbt.keys.at (code - 16)) (.i32 1)).ignore
  else if code >= 32 && code < 48 then
    (Nbt.set VM.cpu (VM.Image.Nbt.keys.at (code - 32)) (.i32 0)).ignore

@[mcfunction]
private def receive := show Prog _ Unit from do
  let code ← Scoreboard.get .self Input.objective
  (Scoreboard.set .self Input.objective 0).ignore
  Execute.forEach [.at .self, .at (View.cabinet true)] do
    Execute.forEach [.when (.entity CabinetState.participant)] do
      action.call code
    Execute.forEach [.unless (.entity CabinetState.participant)] do
      if code == 12 then (Dialog.clear .self).ignore
      else if code == 50 then menu.call
      else (Tellraw.text .self "Spectators can watch this cabinet.").ignore
  Execute.forEach [.at .self, .when (.entity (View.cabinet true))] do
    (Scoreboard.enable .self Input.objective).ignore

private def quiet := Score.scalar "sound_gap" 0

@[mcfunction]
private def advance := show Prog _ Unit from do
  let paused ← state.paused
  if paused != 0 then return Val.unit
  let cart ← Cartridges.current.read 0
  if !(Cartridges.usesKeypad cart) then
    (Nbt.set VM.cpu VM.Image.Nbt.keys (.literal (Array.replicate 16 (0 : Int32)))).ignore
    Execute.forEach [.as (View.seat "chip8.seat1"), Execute.Step.on .passengers,
        .when (.entity CabinetState.participant)] do
      Input.sample.call cart 1
    Execute.forEach [.as (View.seat "chip8.seat2"), Execute.Step.on .passengers,
        .when (.entity CabinetState.participant)] do
      Input.sample.call cart 2
  VM.sampleKeys.call
  VM.runTick.call 48
  let fault ← VM.cpu.fault
  if fault != 0 then
    CabinetState.pause.call
    (Tellraw.text (.selector nearby)
      "CHIP-8 stopped on a guest fault. Open the cabinet menu to reset or select a cartridge.").ignore
  let sounding ← VM.cpu.sound
  let gap ← quiet.read 0
  if sounding == 0 then quiet.write 0 (I32.lit 0)
  else if gap > 0 then quiet.write 0 (gap - 1)
  else
    (Sound.play (.selector nearby) "minecraft:block.note_block.bit" .block
      {volume := .decimal 0.35, pitch := .decimal 1.5}).ignore
    quiet.write 0 (I32.lit 2)

@[mcfunction]
private def restore := show Prog _ Unit from do
  let damaged ← View.needsRepair.call
  if damaged then
    CabinetState.forget.call 1
    CabinetState.forget.call 2
    CabinetState.pause.call
    View.rebuild.call
  let cart ← Cartridges.current.read 0
  View.setCartridge.call cart
  sceneReady.write 0 (I32.lit 1)

@[mcfunction]
private def rebuild := show Prog _ Unit from do
  Execute.forEach [.unless (.entity (View.cabinet true)), Execute.Step.summon "minecraft:marker"] do
    CabinetState.restorePosition.call
    (Tag.add .self "chip8.part").ignore
    (Tag.add .self "chip8.cabinet").ignore
  clearSession.call
  Execute.forEach [.at (View.cabinet true)] do
    View.rebuild.call
    let cart ← Cartridges.current.read 0
    View.setCartridge.call cart
    View.flush.call
    sceneReady.write 0 (I32.lit 1)

@[mcfunction]
private def maintain (restoring : Val Bool) := show Prog _ Unit from do
  Execute.forEach [.when (.entity player), .at .self,
      .when (.data (.entity .self) CabinetState.dimensionField)] do
    let placed ← state.placed
    if placed == 0 then return Val.unit
    let same ← CabinetState.sameDimension.call
    if !same then return Val.unit
    let x ← CabinetState.originWord 0
    let y ← CabinetState.originWord 1
    let z ← CabinetState.originWord 2
    Execute.forEach ([Execute.Step.positioned (.absolute (.dynamic x) (.dynamic y) (.dynamic z)),
        .when (.entity nearSaved)] ++ ready) do
      if restoring then rebuild.call
      else erase.call

/-- Remove the shared cabinet near its saved origin, even if its marker has been lost. -/
@[mcfunction]
public def remove := maintain.call (Oria.Bool.lit false)

/-- Repair at the saved origin, recreating a missing anchor and preserving the cartridge. -/
@[mcfunction]
public def repair := maintain.call (Oria.Bool.lit true)

@[mcfunction]
private def tick := show Prog _ Unit from do
  View.discardStaleMounts.call
  let placed ← state.placed
  if placed == 0 then return Val.unit
  Execute.forEach [.at (View.cabinet false)] do
    View.discardStaleSeats.call
    Execute.forEach ready do
      View.ensureSeats.call
      let prepared ← sceneReady.read 0
      if prepared == 0 then restore.call
    CabinetState.reconcile.call
  Execute.forEach [.unless (.entity (View.cabinet false))] do
    sceneReady.write 0 (I32.lit 0)
    let first ← CabinetState.occupied.call 1
    let second ← CabinetState.occupied.call 2
    if first || second then clearSession.call
  Execute.forEach [.as (.allPlayers {scores := [(Input.objective, .atLeast 1)]})] do
    receive.call
  Execute.forEach [.as (.allPlayers {advancements := [(Input.click, .completed true)]})] do
    (Advancement.revoke .self (.only Input.click none)).ignore
    openMenu.call
  Execute.forEach [.at (View.cabinet false)] do
    Execute.forEach [.as nearby] do
      (Scoreboard.enable .self Input.objective).ignore
    Execute.forEach [.when (.entity nearby)] do
      advance.call
    View.flush.call

public def register : Datapack.Builder Unit := do
  CabinetState.register
  CabinetState.registerScratch
  View.register
  View.registerScratch
  Input.register
  Datapack.score quiet
  Datapack.score sceneReady
  Datapack.onLoad boot.ref
  Datapack.onTick tick.ref
  Datapack.entry "place" place.ref
  Datapack.entry "open" openMenu.ref
  Datapack.entry "remove" remove.ref
  Datapack.entry "repair" repair.ref

end Chip8.Cabinet
