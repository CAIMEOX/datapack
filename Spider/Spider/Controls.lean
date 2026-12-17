module

public import Spider.Learning
meta import Spider.Learning

namespace Spider.Controls

open Oria Oria.Std Oria.Std.Command.Arg Oria.Datapack Oria.NumberProvider Spider.Math

set_option maxHeartbeats 3000000

private def body : Nbt.Query := (Nbt.Path.key "data").field "body"
private def control (mode : Float32) :=
  (Data.modify (.entity .self) (body.field "control") .set (.ofNbt mode)).ignore

private def drive (mode : Float32) := show Prog _ Unit from do
  Execute.forEach [.as Scene.nearest] do
    Scene.activate
    Scene.clearGoal
    if Oria.Bool.lit (mode == 4) then Learning.procedural.call
    control mode

private def configure (settings : Nbt.Value .compound) := show Prog _ Unit from do
  Execute.forEach [.as Scene.nearest] do
    Learning.procedural.call
    (Data.modify (.entity .self) body .merge (.ofNbt settings)).ignore

@[mcfunction] private def stop := drive 0
@[mcfunction] private def follow := drive 1
@[mcfunction] private def forward := drive 2
@[mcfunction] private def flee := drive 4
@[mcfunction] private def walk := configure (nbt% {run: 0f})
@[mcfunction] private def gallop := configure (nbt% {run: 1f})
@[mcfunction] private def grip := configure (nbt% {grip: 1f, mode: 2f})
@[mcfunction] private def release := configure (nbt% {grip: 0f, mode: 0f})

private def toggle (i : Int32) := show Prog _ Unit from do
  let leg : Nbt.Query := ((Nbt.Path.key "data").field "legs").at i
  Execute.forEach [.as Scene.nearest, .when (.data (.entity .self) leg)] do
    if (← Data.get (.entity .self) (some (leg.field "disabled"))) == 1 then
      (Data.modify (.entity .self) (leg.field "disabled") .set (.ofNbt (nbt% 0f))).ignore
    else
      (Data.modify (.entity .self) leg .merge
        (.ofNbt (nbt% {disabled: 1f, contact: 0f, grounded: 0f, touching: 0f}))).ignore

@[mcfunction] private def leg1 := toggle 0
@[mcfunction] private def leg2 := toggle 1
@[mcfunction] private def leg3 := toggle 2
@[mcfunction] private def leg4 := toggle 3
@[mcfunction] private def leg5 := toggle 4
@[mcfunction] private def leg6 := toggle 5
@[mcfunction] private def leg7 := toggle 6
@[mcfunction] private def leg8 := toggle 7

private def seats : Oria.Command.Selector.Filters := {
  entityType := some (.include (.id "minecraft:armor_stand")),
  tags := [.include "spider.seat"], distance := some (.atMost 12) }

@[mcfunction] private def ride := show Prog _ Unit from do
  let chosen := Oria.Command.Selector.allEntities {
    seats with tags := .include "spider.board" :: seats.tags, limit := some 1 }
  Execute.forEach [.when (.entity Scene.nearest)] do
    Execute.forEach [.as Scene.nearest] do
      Learning.procedural.call
      Scene.activate
    Execute.forEach [.as (.allEntities seats), .when Scene.owned] do
      (Tag.add .self "spider.board").ignore
    (Ride.mount .self (.selector chosen)).ignore
    (Tag.remove (.selector chosen) "spider.board").ignore

private def selectGoal := show Prog _ Unit from do
  Execute.forEach [.as Scene.nearest] do
    Learning.procedural.call
    Scene.activate
    Scene.clearGoal
    control 3

private def ownGoal := show Prog _ Unit from do
  (Tag.add .self "spider.goal").ignore
  (Scoreboard.operation ⟨.self, "spider.id"⟩ .assign ⟨.named "#active", "spider.id"⟩).ignore

/-- Set the waypoint at the caller's exact execution position. -/
@[mcfunction] private def goal := show Prog _ Unit from do
  Execute.forEach [.when (.entity Scene.nearest)] do
    selectGoal
    Execute.forEach [.summon "minecraft:marker"] do ownGoal

-- Split a viewing ray into the same short, block-aligned casts the feet use.
private def aim : Formulas :=
  let yaw := field "aim" "yaw" * 0.01745329252
  let pitch := field "aim" "pitch" * 0.01745329252
  [("x", -4 * Number.sin yaw * Number.cos pitch),
   ("y", -4 * Number.sin pitch), ("z", 4 * Number.cos yaw * Number.cos pitch)]

private def coordinate (i : Int32) : Nbt.Query := (Nbt.Path.key "Pos").at i
private def position : Nbt.Query := (Nbt.Path.key "aim").field "pos"

private def moveAxis (i : Int32) (base localPos : Val Int32) := show Prog _ Unit from do
  let rounded ← (localPos + 32) / 64
  Execute.forEach [.storeResult (.nbt state (position.at i) .double 0.015625)] do
    return base * 64 + rounded

@[mcfunction] private def sight : Prog simGrade Unit := do
  emit "aim" aim
  let dx ← Data.getScaled state ((Nbt.Path.key "aim").field "x") 4096.0
  let dy ← Data.getScaled state ((Nbt.Path.key "aim").field "y") 4096.0
  let dz ← Data.getScaled state ((Nbt.Path.key "aim").field "z") 4096.0
  copy state position (.entity .self) (.key "Pos")
  let rec march (steps : Val Int32) : Prog simGrade Unit := do
    let x ← Data.get (.entity .self) (some (coordinate 0))
    let y ← Data.get (.entity .self) (some (coordinate 1))
    let z ← Data.get (.entity .self) (some (coordinate 2))
    let fx ← Data.getScaled (.entity .self) (coordinate 0) 64.0
    let fy ← Data.getScaled (.entity .self) (coordinate 1) 64.0
    let fz ← Data.getScaled (.entity .self) (coordinate 2) 64.0
    let lx := (fx - x * 64) * 64
    let ly := (fy - y * 64) * 64
    let lz := (fz - z * 64) * 64
    Terrain.hit.write 0 (I32.lit 0)
    Execute.forEach [.at .self, .align .xyz, .when (.loaded .here)] do
      Terrain.cast.call lx ly lz dx dy dz
    if (← Terrain.hit.read 0) == 1 then
      moveAxis 0 x (← Terrain.hx.read 0)
      moveAxis 1 y (← Terrain.hy.read 0)
      moveAxis 2 z (← Terrain.hz.read 0)
      copy (.entity .self) (.key "Pos") state position
    else
      moveAxis 0 x (lx + dx)
      moveAxis 1 y (ly + dy)
      moveAxis 2 z (lz + dz)
      copy (.entity .self) (.key "Pos") state position
      if steps > 1 then march (steps - 1)
  march 12

private def player : Execute.Condition :=
  .entity (.self {entityType := some (.include (.id "minecraft:player"))})

private def look := show Prog _ Unit from do
  copy state ((Nbt.Path.key "aim").field "yaw") (.entity .self) ((Nbt.Path.key "Rotation").at 0)
  copy state ((Nbt.Path.key "aim").field "pitch") (.entity .self) ((Nbt.Path.key "Rotation").at 1)
  Terrain.cost.write 0 (I32.lit 0)

@[mcfunction] private def point := show Prog _ Unit from do
  Execute.forEach [.when (.entity Scene.nearest), .when player] do
    selectGoal
    look
    Execute.forEach [.anchored .eyes, .positioned (.local 0 0 0), .summon "minecraft:marker"] do
      ownGoal
      sight.call

@[mcfunction] private def attachAtSight (bareLegs : Val Int32) := show Prog _ Unit from do
  Execute.forEach [.when player] do
    look
    Execute.forEach [.anchored .eyes, .positioned (.local 0 0 0), .summon "minecraft:marker"] do
      sight.call
      if (← Terrain.hit.read 0) == 1 then Scene.attach.call bareLegs
      else (Kill.run .self).ignore

@[mcfunction] private def attach := attachAtSight.call 0
@[mcfunction] private def attachOctopod := attachAtSight.call 8
@[mcfunction] private def attachHexapod := attachAtSight.call 6

public def register : Builder Unit := do
  Math.register "aim" aim
  entry "stop" stop.ref
  entry "follow" follow.ref
  entry "forward" forward.ref
  entry "flee" flee.ref
  entry "walk" walk.ref
  entry "gallop" gallop.ref
  entry "grip" grip.ref
  entry "release" release.ref
  entry "ride" ride.ref
  entry "goal" goal.ref
  entry "point" point.ref
  entry "attach" attach.ref
  entry "attach_octopod" attachOctopod.ref
  entry "attach_hexapod" attachHexapod.ref
  entry "leg/1" leg1.ref
  entry "leg/2" leg2.ref
  entry "leg/3" leg3.ref
  entry "leg/4" leg4.ref
  entry "leg/5" leg5.ref
  entry "leg/6" leg6.ref
  entry "leg/7" leg7.ref
  entry "leg/8" leg8.ref

end Spider.Controls
