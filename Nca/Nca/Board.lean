module

public import Nca.Rule
public meta import Nca.Rule

/-!
A board is a marker and a sparse set of tagged block displays. Interventions
enter a queue and commit before the next send pass at canonical grid alignment.
No entity is needed for a cell's hidden state.
-/

namespace Nca.Board

open Oria Oria.Std Oria.Std.Command.Arg Oria.Datapack
set_option maxHeartbeats 7000000
set_option maxRecDepth 8000

@[expose] public def anchors : Oria.Command.Selector.Filters := {
  entityType := some (.include (.id "minecraft:marker")), tags := [.include "nca.anchor"], limit := some 1 }
private def displays : Oria.Command.Selector.Filters := {
  entityType := some (.include (.id "minecraft:block_display")), tags := [.include "nca.cell"] }

@[expose] public def marker := Oria.Command.Selector.allEntities anchors
@[expose] public def ready := [
  Execute.Step.when (.loaded .here), .when (.loaded (.relative 12 0 0)),
  .when (.loaded (.relative 0 0 6)), .when (.loaded (.relative 12 0 6))]

-- Kind 0 is ordinary space, 1 is the visible tissue, 2 is a root,
-- 3 is a light, 4 is a rock, and -1 is a wraparound guard.
private def kindAt (g : Grid) (x y z : Nat) : Int32 :=
  if x >= g.width || y >= g.height || z >= g.depth then -1
  else if g == .plane then
    if (x,y) == (6,0) then 2
    else if [(0,7),(3,5),(4,9),(7,7),(10,9),(12,6)].contains (x,y) then 3
    else 0
  else
    if (x,y,z) == (3,0,3) then 2
    else if [(0,6,1),(1,7,5),(3,5,0),(4,7,3),(6,6,5),(5,4,6)].contains (x,y,z) then 3
    else 0

private def contents (kind : Int32) : Nbt.Value .compound :=
  let root : Float32 := if kind == 2 then 1 else 0
  let light : Float32 := if kind == 3 then 1 else 0
  let free : Float32 := if kind == 4 then 0 else 1
  nbt% {k: $(kind), r: $(root), l: $(light), s: $(root), f: $(light), w: $(root), o: $(free)}

private def initial (g : Grid) : List (Nbt.Value .compound) :=
  (List.range g.size).map fun i =>
    let x := i % (g.width+1)
    let y := i % g.layer / (g.width+1)
    let z := i / g.layer
    let kind := kindAt g x y z
    if kind == -1 then nbt% {k: -1, o: 0f}
    else
      let .compound fields := contents kind
      .compound (.cons ⟨"x"⟩ (.int (Int32.ofNat x))
        (.cons ⟨"y"⟩ (.int (Int32.ofNat y))
        (.cons ⟨"z"⟩ (.int (Int32.ofNat z))
        (.cons ⟨"shown"⟩ (.int 0) fields))))

private def showBlock (id : String) :=
  (Summon.at "minecraft:block_display" (.relative 0 0 0) (some (.value (nbt% {
    Tags: ["nca.cell"], block_state: {id: $(id)}, brightness: {sky: 15, block: 12},
    transformation: {translation: [0.025f,0.025f,0.025f], scale: [0.95f,0.95f,0.95f],
      left_rotation: [0f,0f,0f,1f], right_rotation: [0f,0f,0f,1f]}})))).ignore

@[mcfunction] private def draw (old next : Val Int32) := show Prog _ Unit from do
  let x ← getInt (here "x")
  let y ← getInt (here "y")
  let z ← getInt (here "z")
  Execute.forEach [.positioned (.relative (.dynamic x) (.dynamic y) (.dynamic z))] do
    if old > 0 then
      (Kill.run (.selector (.allEntities {displays with distance := some (.atMost 0.1)}))).ignore
    if next == 1 then showBlock "minecraft:emerald_block"
    else if next == 2 then showBlock "minecraft:redstone_block"
    else if next == 3 then showBlock "minecraft:ochre_froglight"
    else if next == 4 then showBlock "minecraft:polished_deepslate"
  putInt (here "shown") next

private def commit (g : Grid) := show Prog _ Unit from do
  let kind ← getInt (here "k")
  if kind >= 0 then
    if kind != 4 then receiveOne g
    let old ← getInt (here "shown")
    if kind == 0 then
      let next ← getInt (here "w")
      if next != old then draw.call old next
    else if old != kind then draw.call old kind
  rotate (key "g")

@[mcfunction] private def receivePlane := commit .plane
@[mcfunction] private def receiveCube := commit .cube

-- Preserve the display's previous value until the next render pass. Remove
-- old messages separately because a compound merge retains omitted subkeys.
private def change (index : Val Int32) (kind : Int32) := show Prog _ Unit from do
  let dst : Nbt.Query := (Nbt.Path.key "g").at (.dynamic index)
  (Data.modify lab dst .merge (.ofNbt (contents kind))).ignore
  (Data.remove lab (dst.field "e")).ignore

@[mcfunction] private def applyEdit (kind index : Val Int32) := show Prog _ Unit from do
  if kind == 2 then change index 2
  else if kind == 3 then change index 3
  else if kind == 4 then change index 4
  else change index 0

@[mcfunction] private def applyBand (kind index : Val Int32) := show Prog _ Unit from do
  let k ← Data.get lab (some (((Nbt.Path.key "g").at (.dynamic index)).field "k"))
  if kind == 4 && k == 0 then change index 4
  else if (kind == 5 && k == 0) || (kind == 0 && k == 4) then change index 0

-- Leave a one-cell route around a horizontal bar or shelf.
@[mcfunction] private def band (kind : Val Int32) := show Prog _ Unit from do
  if (← getInt (key "mode")) == 2 then
    for x in List.range 11 do
      applyBand.call kind (I32.lit (Int32.ofNat (2*14 + x+1)))
  else
    for z in List.range 5 do
      for x in List.range 5 do
        applyBand.call kind (I32.lit (Int32.ofNat ((z+1)*72 + 8 + x+1)))

private def enqueue (kind index : Val Int32) := show Prog _ Unit from do
  putInt ((key "brush").field "kind") kind
  putInt ((key "brush").field "index") index
  append (key "edits") (key "brush")
  putInt (key "remaining") 96
  putInt (key "running") 1

@[mcfunction] private def edits := show Prog _ Unit from do
  let first := (key "edits").at 0
  let rec loop (n : Val Int32) : Prog work Unit := do
    if n > 0 then
      let kind ← getInt (first.field "kind")
      let index ← getInt (first.field "index")
      if index < 0 then band.call kind
      else applyEdit.call kind index
      erase first
      loop (n-1)
  let count ← getInt (key "edits")
  if count > 4 then loop 4 else loop count

private def bandEdit (kind : Val Int32) := show Prog _ Unit from do
  if (← getInt (key "mode")) >= 2 then enqueue kind (-1)

@[mcfunction] private def wall := bandEdit 4
@[mcfunction] private def cut := bandEdit 5
@[mcfunction] private def clearWall := bandEdit 0

private def delta (i : Int32) := show Prog _ Int32 from do
  let path : Nbt.Query := (Nbt.Path.key "Pos").at i
  let anchor := Oria.Command.Selector.allEntities {anchors with distance := some (.atMost 32)}
  let a ← Data.get (.entity (.selector anchor)) (some path)
  let b ← Data.get (.entity .self) (some path)
  return b - a

private def brushAt (kind : Val Int32) := show Prog _ Unit from do
  let x ← delta 0
  let y ← delta 1
  let z ← delta 2
  let mode ← getInt (key "mode")
  if x >= 0 && y >= 0 && z >= 0 then
    if mode == 2 && x < 13 && y < 10 && z == 0 then
      enqueue kind (x + 14*y)
    else if mode == 3 && x < 7 && y < 8 && z < 7 then
      enqueue kind (x + 8*y + 72*z)

@[mcfunction] private def brush (kind : Val Int32) := show Prog _ Unit from do
  if (← getInt (key "mode")) >= 2 then
    let before ← getInt (key "edits")
    Execute.forEach [.when (.entity (.allEntities {anchors with distance := some (.atMost 32)})),
        .summon "minecraft:marker"] do
      brushAt kind
      (Kill.run .self).ignore
    if (← getInt (key "edits")) == before then
      (Tellraw.text .self "NCA · Stand inside a board cell to edit it.").ignore

@[mcfunction] private def root := brush.call 2
@[mcfunction] private def light := brush.call 3
@[mcfunction] private def stone := brush.call 4
@[mcfunction] private def clear := brush.call 0

private def slices (g : Grid) : Nat := if g == .cube then 2 else 1

-- A completed pass restores the exact list orientation used by external edits.
private theorem aligned (g : Grid) : g.size / slices g * slices g = g.size := by
  cases g <;> native_decide

private def slice (g : Grid) (send receive : Prog work Unit) := show Prog _ Unit from do
  let part ← getInt (key "part")
  let parts := I32.lit (Int32.ofNat (slices g))
  let amount := I32.lit (Int32.ofNat (g.size / slices g))
  if part == 0 then
    edits.call
    put (key "collect") (nbt% 0f)
  if part < parts then
    let rec sendMore (n : Val Int32) : Prog work Unit := do
      send
      if n > 1 then sendMore (n-1)
    sendMore amount
  else
    let rec receiveMore (n : Val Int32) : Prog work Unit := do
      receive
      if n > 1 then receiveMore (n-1)
    receiveMore amount
  if part+1 == 2*parts then
    copy (key "flux") (key "collect")
    putInt (key "part") 0
    putInt (key "time") ((← getInt (key "time"))+1)
    let left ← getInt (key "remaining")
    putInt (key "remaining") (left-1)
    if left <= 1 then putInt (key "running") 0
  else putInt (key "part") (part+1)

@[mcfunction] public def plane := slice .plane sendPlane.call.weaken receivePlane.call.weaken
@[mcfunction] public def cube := slice .cube sendCube.call.weaken receiveCube.call.weaken

public def remove := show Prog _ Unit from do
  (Kill.run (.selector (.allEntities {displays with distance := some (.atMost 24)}))).ignore
  (Kill.run .self).ignore

public def spawn (g : Grid) := show Prog _ Unit from do
  let left := Int32.ofNat (g.width / 2)
  Execute.forEach [.align .xyz, .positioned (.relative (.static (-left)) 1 6)] do
    Execute.forEach ready do
      let _ ← Summon.at "minecraft:marker" (.relative 0 0 0)
        (some (.value (nbt% {Tags: ["nca.anchor"]})))
      put (key "g") (initial g)
      put (key "edits") (nbt% [])
      put (key "edge") (nbt% {})
      putInt (key "mode") (I32.lit (if g == .cube then 3 else 2))
      putInt (key "remaining") 96
      putInt (key "part") 0
      putInt (key "time") 0
      putInt (key "running") 1
      mixKernel.emit

public def register : Builder Unit := do
  entry "wall" wall.ref
  entry "cut" cut.ref
  entry "clear_wall" clearWall.ref
  entry "root" root.ref
  entry "light" light.ref
  entry "rock" stone.ref
  entry "erase" clear.ref

end Nca.Board
