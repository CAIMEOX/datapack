module

public import Spider.Geometry
public meta import Spider.Geometry
import Lean.Data.Json

/-!
TheCymaera's minecraft-spider, revision 56a3f21, supplies the FLAT torso and
BASE, FEMUR, TIBIA and TIP display pieces. The bundled geometry was read with
Minecraft's TagParser and Transformation.EXTENDED_CODEC. Each JOML matrix is
premultiplied by the torso scale (0.8) or the segment's Z scale before Minecraft's
SVD. The right rotation matters on the sloping, non-uniformly scaled shin panels.

Each frame builds one rigid transform per bone. Only the translation and left
rotation of a piece depend on the pose. The torso-free presets take the length
of all three links from the current leg and taper the cross section toward the tip.
The display's own position is the integer anchor, so the float calculations stay
local even far from the world origin.
-/

namespace Spider.Render

open Oria Oria.Std Oria.Std.Command.Arg Oria.Datapack Spider.Math
open Oria.NumberProvider (Number)
open scoped Oria.NumberProvider.Calc

set_option maxHeartbeats 4000000

private instance {α : Type} [Lean.FromJson α] {n : Nat} : Lean.FromJson (Vector α n) where
  fromJson? json := do
    let values : Array α ← Lean.fromJson? json
    if h : values.size = n then return ⟨values, h⟩
    throw s!"Expected {n} entries in the robot model, got {values.size}"

private structure Piece where
  bone : String
  block : String
  properties : List (String × String)
  tags : List String
  translation : Vector Float 3
  left : Vector Float 4
  scale : Vector Float 3
  right : Vector Float 4
  deriving Lean.FromJson

private structure Model where
  torso : Vector Piece 34
  standard : Vector Piece 16
  shortLeg : Vector Piece 16
  longLeg : Vector Piece 16
  deriving Lean.FromJson

private def asset : Option Model :=
  ((Lean.Json.parse (include_str ".." / "assets" / "robot.json")).bind Lean.fromJson?).toOption

private def robot := asset.get (by native_decide)
private def variants : List (String × List Piece) :=
  [("torso", robot.torso.toList), ("standard", robot.standard.toList),
   ("short", robot.shortLeg.toList), ("long", robot.longLeg.toList)]

private def model : DataTarget := .storage "spider:model"

private def bare :=
  (Data.get state (some ((Nbt.Path.key "body").field "bare"))).getD (I32.lit 0)

-- applyLineLegModel scales the unit block before offsetting its centre line to +Z.
private def link (name : String) (width : Float) : Piece := {
  bone := name, block := "minecraft:netherite_block", properties := [], tags := ["cloak"]
  translation := #v[-width / 2, -width / 2, 0], scale := #v[width, width, 1]
  left := #v[0, 0, 0, 1], right := #v[0, 0, 0, 1] }

private def links := [link "base" (4.5 / 16), link "femur" (3 / 16), link "tip" (1.5 / 16)]

private def initial (size : Float32) (p : Piece) := nbt% {
  translation: [0f,0f,0f], left_rotation: [0f,0f,0f,1f],
  scale: $(p.scale.toList.map (fun n => n.toFloat32 * size)),
  right_rotation: $(p.right.toList.map Float.toFloat32)}

private def template (size : Float32) : Nbt.Any :=
  Nbt.Encode.record (variants.map fun (name, pieces) =>
    (name, Nbt.ToNbt.toNbt (pieces.map (initial size))))

private structure Bone where
  origin : V3
  rotation : Quat
  right : V3
  up : V3
  forward : V3

private def Bone.rotate (b : Bone) (v : V3) : V3 :=
  b.right.scale v.x + b.up.scale v.y + b.forward.scale v.z

-- The asset identifies the parent of each piece by name.
private def Bone.read (name : String) : Bone :=
  ⟨V3.read "bone" (name ++ "p"), Quat.read "bone" (name ++ "q"),
   V3.read "bone" (name ++ "r"), V3.read "bone" (name ++ "u"), V3.read "bone" (name ++ "f")⟩

private def bone (name : String) (p : V3) (q : Quat) : Calc Bone := do
  let origin ← p.publish (name ++ "p")
  let rotation ← q.publish (name ++ "q")
  let right ← rotation.right.publish (name ++ "r")
  let up ← rotation.up.publish (name ++ "u")
  let forward ← rotation.forward.publish (name ++ "f")
  return ⟨origin, rotation, right, up, forward⟩

private def torso := batch "bone" (bone "torso" (V3.read "body") (Quat.read "body" "q"))
private def pose := field "modelpose"

-- The hip swings about the axis (x,y,0), then twists about local Z.
-- sin(sqrt(u)/2)/sqrt(u) has a removable singularity at zero swing.
private def hip : Batch Bone := batch "bone" do
  let u : F ← sq (pose "x") + sq (pose "y")
  let k : F ← 0.5 - u * (1 / 48 - u * (1 / 3840 - u / 645120))
  let twist : F ← 0.5 * pose "t"
  let swing : Quat ← Quat.mk (k * pose "x") (k * pose "y") 0 (Number.cos (0.5 * Number.sqrt u))
  let joint : Quat ← swing.mul ⟨0, 0, Number.sin twist, Number.cos twist⟩
  let rest : Quat ← torso.result.rotation.mul (Quat.read "modelleg" "o")
  bone "base" (torso.result.origin + torso.result.rotate (V3.read "modelleg" "a")) (rest.mul joint)

private def hinge (parent : Bone) (name : String) (angle length : F) : Calc Bone :=
  let half := 0.5 * angle
  let p := parent.origin + parent.forward.scale (length * field "modelleg" "s")
  let q := parent.rotation.mul ⟨Number.sin half, 0, 0, Number.cos half⟩
  bone name p q

private def robotHinges : Batch Bone := batch "bone" do
  let femur ← hinge hip.result "femur" (pose "a") 0.5
  let tibia ← hinge femur "tibia" (pose "b") 0.8
  hinge tibia "tip" (pose "c") 1

private def equalHinges : Batch Bone := batch "bone" do
  let femur ← hinge hip.result "femur" (pose "a") 1
  hinge femur "tip" (pose "b") 1

private def constant (x : Float) : F := Number.floatConstant x.toFloat32

-- The same ordered component list defines the registered providers and their
-- destinations in the display transformation compound.
private def updates (name : String) (pieces : List Piece)
    (size : F := field "body" "scale") : List (Nbt.Query × String × F) :=
  pieces.zipIdx.flatMap fun (piece, i) =>
    let t := piece.translation.map constant
    let l := piece.left.map constant
    let parent := Bone.read piece.bone
    let p := parent.origin +
      (parent.rotate ⟨t[0], t[1], t[2]⟩).scale size
    let q := parent.rotation.mul ⟨l[0], l[1], l[2], l[3]⟩
    let target : Nbt.Query := ((Nbt.Path.key "batch").field name).at (Int32.ofNat i)
    let components (key : String) (values : List F) : List (Nbt.Query × String × F) :=
      values.zipIdx.map fun (value, j) =>
        ((target.field key).at (Int32.ofNat j), s!"{name}/{i}/{key}/{j}", value)
    components "translation" [p.x, p.y, p.z] ++ components "left_rotation" [q.x, q.y, q.z, q.w]

private def project (name : String) (pieces : List Piece) : Prog computeGrade Unit := do
  (updates name pieces).foldr (fun (path, key, _) rest => do
    (Data.modify model path .set
      (.compute .default (.float (.named (resource s!"project/{key}"))))).ignore
    rest) ((Prog.pure Val.unit).weaken (h := computeGrade))
  (Data.modify model (.key "view") .append
    (.from model (some (((Nbt.Path.key "batch").field name).all)))).ignore

@[mcfunction] private def forward := show Prog _ Unit from do
  hip.emit
  robotHinges.emit

private def panelled (name : String) (pieces : List Piece) := show Prog _ Unit from do
  forward.call
  project name pieces

@[mcfunction] private def standard := panelled "standard" robot.standard.toList
@[mcfunction] private def shortLeg := panelled "short" robot.shortLeg.toList
@[mcfunction] private def longLeg := panelled "long" robot.longLeg.toList

@[mcfunction] private def bareLeg := show Prog _ Unit from do
  hip.emit
  equalHinges.emit "bare"
  let scales : Nbt.Query := (((Nbt.Path.key "batch").field "bare").all.field "scale").at 2
  copy model scales state ((Nbt.Path.key "modelleg").field "s")
  project "bare" links

private def drawLeg (i : Int32) (paint : Prog computeGrade Unit) : Prog computeGrade Unit := do
  copy state (.key "modelleg") state ((Nbt.Path.key "legs").at i)
  copy state (.key "modelpose") state ((Nbt.Path.key "poses").at i)
  paint

@[mcfunction] private def bareFrame : Prog solveGrade Unit := do
  (Data.modify model (.key "batch") .set (.ofNbt (nbt% {bare: $(links.map (initial 1))}))).ignore
  for i in List.range 6 do drawLeg (Int32.ofNat i) bareLeg.call
  if (← Data.get state (some (.key "count"))) == 8 then
    drawLeg 6 bareLeg.call
    drawLeg 7 bareLeg.call

@[mcfunction] private def robotFrame : Prog solveGrade Unit := do
  let scale ← Data.getScaled state ((Nbt.Path.key "body").field "scale") 10.0
  if scale == 15 then copy model (.key "batch") model (.key "large")
  else copy model (.key "batch") model (.key "normal")
  project "torso" robot.torso.toList
  drawLeg 0 standard.call
  drawLeg 1 standard.call
  let count ← Data.get state (some (.key "count"))
  if count == 8 then
    drawLeg 2 shortLeg.call
    drawLeg 3 shortLeg.call
    drawLeg 4 standard.call
    drawLeg 5 standard.call
    drawLeg 6 longLeg.call
    drawLeg 7 longLeg.call
  else
    drawLeg 2 standard.call
    drawLeg 3 standard.call
    drawLeg 4 longLeg.call
    drawLeg 5 longLeg.call

/- Keep the miniature's legs exposed. The two rear plates, sensor and hood
   use the same geometry and materials as the full robot. The middle block
   carries the lane color. Resize only the renderer's scratch copies. -/
private def shell := [robot.torso[23], robot.torso[32], robot.torso[25], robot.torso[15]]
public def shellBlocks : List String := shell.map (·.block)
private def chest := {link "torso" 0.78 with
  translation := #v[-0.39,-0.25,-0.66], scale := #v[0.78,0.50,1.32]} :: shell
private def simple := [link "base" 0.25, link "femur" 0.19, link "tip" 0.17]
private def jointed := [link "base" 0.25, link "femur" 0.21, link "tibia" 0.19, link "tip" 0.17]
private def skeletonPieces := [("chest",chest), ("simple",simple), ("jointed",jointed)]
private def miniTorso := batch "bone" (bone "torso" (V3.read "stage") (Quat.read "body" "q"))
private def resize : Formulas :=
  let factor := field "stage" "zoom"
  let length := field "modelleg" "s" * factor
  (V3.read "modelleg" "a" |>.scale factor).formulas "a" ++
    [("base", 0.5*length), ("inner", 0.8*length), ("s", length)]

@[mcfunction] private def skeletonLeg := show Prog _ Unit from do
  emit "modelleg" resize
  hip.emit
  let resized (name : String) (i : Int32) (key : String) :=
    copy model (((((Nbt.Path.key "batch").field name).at (.static i)).field "scale").at 2)
      state ((Nbt.Path.key "modelleg").field key)
  if (← bare) == 1 then
    equalHinges.emit "bare"
    for i in List.range 3 do resized "simple" (Int32.ofNat i) "s"
    project "simple" simple
  else
    robotHinges.emit
    resized "jointed" 0 "base"
    resized "jointed" 1 "inner"
    resized "jointed" 2 "s"
    resized "jointed" 3 "s"
    project "jointed" jointed

@[expose] public def miniatureScale : Float32 := 0.32

/-- Fill spider:model view with the colored core, shell, then each leg's links.
    The caller supplies the lane origin and zoom in spider:state stage. -/
@[mcfunction] public def skeleton := show Prog _ Unit from do
  let batches := Nbt.Encode.record (skeletonPieces.map fun (name,pieces) =>
    (name,Nbt.ToNbt.toNbt (pieces.map (initial miniatureScale))))
  (Data.modify model (.key "batch") .set (.ofNbt batches)).ignore
  (Data.modify model (.key "view") .set (.ofNbt (nbt% []))).ignore
  miniTorso.emit "mini"
  project "chest" chest
  let count ← Data.get state (some (.key "count"))
  let rec paint (i : Val Int32) : Prog simGrade Unit := do
    if i < count then
      copy state (.key "modelleg") state ((Nbt.Path.key "legs").at i)
      copy state (.key "modelpose") state ((Nbt.Path.key "poses").at i)
      skeletonLeg.call
      paint (i+1)
  paint 0

public def copyPiece (index : Val Int32) := show Prog _ Unit from do
  copy (.entity .self) (.key "transformation") model ((Nbt.Path.key "view").at index)

private def parts : Oria.Command.Selector.Filters := {
  entityType := some (.include (.id "minecraft:block_display"))
  tags := [.include "spider.part"]
  distance := some (.atMost 16) }

private def owner : Execute.Condition :=
  .compare ⟨.self, "spider.id"⟩ .eq ⟨.named "#active", "spider.id"⟩

-- A live course occupies the same floor as its walker. Keep all full-size
-- display transforms and materials intact until the preview is removed.
@[mcfunction] public def park := show Prog _ Unit from do
  Execute.forEach [.as (.allEntities parts), .when owner] do
    (Data.merge (.entity .self) (nbt% {view_range:0f})).ignore
    (Tag.add .self "spider.parked").ignore

@[mcfunction] public def unpark := show Prog _ Unit from do
  Execute.forEach [.at .self, .as (.allEntities {parts with
      tags := .include "spider.parked" :: parts.tags}), .when owner] do
    (Data.merge (.entity .self) (nbt% {view_range:1f})).ignore
    (Tag.remove .self "spider.parked").ignore

private def publish := show Prog _ Unit from do
  Execute.forEach [.as (.allEntities {parts with distance := some (.between 0.01 16)}), .when owner] do
    (Teleport.to .self (.relative 0 0 0)).ignore
  Execute.forEach [.as (.allEntities parts), .when owner] do
    let index ← Scoreboard.get .self "spider.part"
    copyPiece index
    (Data.merge (.entity .self) (nbt% {start_interpolation: 0})).ignore

private def eyePalette := ["cyan_shulker_box", "cyan_shulker_box", "cyan_shulker_box",
  "cyan_concrete", "cyan_concrete_powder", "light_blue_shulker_box",
  "light_blue_concrete", "light_blue_concrete_powder"]

private def lampPalette := ["black_shulker_box", "black_shulker_box", "black_shulker_box",
  "verdant_froglight", "verdant_froglight", "verdant_froglight", "light_blue_shulker_box",
  "light_blue_concrete", "light_blue_concrete_powder"]

private def palette (blocks : List String) := blocks.map fun id => nbt% {id: $("minecraft:" ++ id)}

private def color (tag : String) (blocks : List String) := show Prog _ Unit from do
  let targets := {parts with tags := .include ("spider." ++ tag) :: parts.tags}
  Execute.forEach [.as (.allEntities targets), .when owner] do
    let index ← Random.value (.between 0 (.static (Int32.ofNat (blocks.length - 1))))
    copy (.entity .self) (.key "block_state") model ((Nbt.Path.key tag).at index)
    if index < 3 && Oria.Bool.lit (tag == "blinking_lights") then
      (Data.merge (.entity .self) (nbt% {brightness: {sky: 15, block: 0}})).ignore
    else
      (Data.merge (.entity .self) (nbt% {brightness: {sky: 15, block: 15}})).ignore

@[mcfunction] private def eyes := color "eye" eyePalette
@[mcfunction] private def lamps := color "blinking_lights" lampPalette

@[mcfunction] public def blink := show Prog _ Unit from do
  if (← bare) == 1 then return Val.unit
  let age ← Scoreboard.add (.one .self) "spider.part" 1
  if age == 5 || age >= 10 then
    let change ← Random.value (.between 0 1)
    if change == 1 then lamps.call
  if age >= 10 then
    (Scoreboard.set .self "spider.part" 0).ignore
    let change ← Random.value (.between 0 1)
    if change == 1 then eyes.call

/-- Publish the current body and solved poses, relative to the active marker. -/
@[mcfunction] public def draw : Prog simGrade Unit := do
  (Data.modify model (.key "view") .set (.ofNbt (nbt% []))).ignore
  torso.emit
  if (← bare) == 1 then bareFrame.call
  else robotFrame.call
  publish
  blink.call

@[expose] public def spawnGrade : Grade := ⟨Req.all, simGrade.eff ||| Eff.sound ||| Eff.hud⟩

private def display (piece : Piece) (skyLight : Bool) : Nbt.Value .compound :=
  let tags := "spider.part" :: (piece.bone :: piece.tags).map ("spider." ++ ·)
  let props := Nbt.Encode.record (piece.properties.map fun (k, v) => (k, Nbt.ToNbt.toNbt v))
  let data := nbt% {
    Tags: $(tags), block_state: {id: $(piece.block), properties: $(props)},
    interpolation_duration: 1, teleport_duration: 1}
  let .compound fields := data
  if skyLight then .compound (.cons ⟨"brightness"⟩ (nbt% {block: 0, sky: 15}) fields)
  else data

private def spawnPieces (start : Val Int32) (pieces : List Piece) (skyLight := false) :
    Prog spawnGrade Unit :=
  pieces.zipIdx.foldr (fun (piece, i) rest => do
    Execute.forEach [.summon "minecraft:block_display"] do
      (Data.merge (.entity .self) (display piece skyLight)).ignore
      (Scoreboard.set .self "spider.part" (.dynamic (start + I32.lit (Int32.ofNat i)))).ignore
      (Scoreboard.operation ⟨.self, "spider.id"⟩ .assign ⟨.named "#active", "spider.id"⟩).ignore
    rest) ((Prog.pure Val.unit).weaken)

@[mcfunction] private def spawnLeg (start : Val Int32) := spawnPieces start robot.standard.toList
@[mcfunction] private def spawnLinks (start : Val Int32) := spawnPieces start links true

/-- Part numbers follow the same order as the per-frame transformation list. -/
@[mcfunction] public def spawn : Prog spawnGrade Unit := do
  (Scoreboard.Objectives.add "spider.part" .dummy).ignore
  let simple ← bare
  if simple != 1 then
    (Scoreboard.set .self "spider.part" 0).ignore
    (Data.modify model (.key "normal") .set (.ofNbt (template 1))).ignore
    (Data.modify model (.key "large") .set (.ofNbt (template 1.5))).ignore
    (Data.modify model (.key "eye") .set (.ofNbt (palette eyePalette))).ignore
    (Data.modify model (.key "blinking_lights") .set (.ofNbt (palette lampPalette))).ignore
    spawnPieces 0 robot.torso.toList
  let count ← Data.get state (some (.key "count"))
  let rec legs (i : Val Int32) : Prog spawnGrade Unit := do
    if i < count then
      if simple == 1 then spawnLinks.call (i * 3)
      else spawnLeg.call (34 + i * 16)
      legs (i + 1)
  legs 0
  if simple != 1 then
    eyes.call
    lamps.call

/-- Remove only the active spider's displays. -/
@[mcfunction] public def clear := show Prog _ Unit from do
  Execute.forEach [.as (.allEntities {parts with distance := none}), .when owner] do
    (Kill.run .self).ignore

public def register : Builder Unit := do
  miniTorso.register "mini"
  Math.register "modelleg" resize
  for (name,pieces) in skeletonPieces do
    Math.register "project" ((updates name pieces (Number.floatConstant miniatureScale)).map Prod.snd)
  torso.register
  hip.register
  robotHinges.register
  equalHinges.register "bare"
  for (name, pieces) in ("bare", links) :: variants do
    Math.register "project" ((updates name pieces).map Prod.snd)

end Spider.Render
