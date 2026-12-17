module

public import Spider.Render
public meta import Spider.Render

/-!
The live trainer projects two independent sets of solved joints onto a level
block-display course. All pieces share the real walker's anchor chunk and
owner. The track is static, has no collisions and never changes world blocks.
-/

namespace Spider.TrainingView

open Oria Oria.Std Oria.Std.Command.Arg Oria.Datapack Spider.Math
open Oria.NumberProvider (Number)
open scoped Oria.NumberProvider.Calc

set_option maxHeartbeats 8000000
set_option maxRecDepth 8000

private def owner : Execute.Condition :=
  .compare ⟨.self, "spider.id"⟩ .eq ⟨.named "#active", "spider.id"⟩

private def own :=
  (Scoreboard.operation ⟨.self,"spider.id"⟩ .assign ⟨.named "#active","spider.id"⟩).ignore

private def objects (tag : String) : Oria.Command.Selector := .allEntities {
  tags := [.include "spider.preview", .include tag], distance := some (.atMost 1) }

@[mcfunction] public def clear := show Prog _ Unit from do
  Execute.forEach [.as (.allEntities {tags := [.include "spider.preview"]}), .when owner] do
    (Kill.run .self).ignore
  Render.unpark.call

private def bodyTag (left : Bool) := if left then "spider.incumbent" else "spider.challenger"
private def statsTag (left : Bool) := if left then "spider.left" else "spider.right"
private def center (left : Bool) : Float32 := if left then 2.15 else -1.15
private def accent (left : Bool) := if left then "minecraft:light_blue_concrete" else "minecraft:magenta_concrete"
private def surface : Float32 := 0.25
private def startZ : Float32 := -1

private def blockPiece (block : String) (x y z width height depth : Float32) :=
    show Prog _ Unit from do
  Execute.forEach [.summon "minecraft:block_display"] do
    (Data.merge (.entity .self) (nbt% {
      Tags:["spider.preview","spider.track"], block_state:{id:$(block)},
      brightness:{block:15,sky:15}, transformation:{
        translation:[$(x),$(y),$(z)], scale:[$(width),$(height),$(depth)],
        left_rotation:[0f,0f,0f,1f], right_rotation:[0f,0f,0f,1f]}})).ignore
    own

-- Tile each lane at one block per texture. Only the foundation and lane
-- markings stretch. The recessed joints reveal the dark foundation below.
private def lane (left : Bool) := show Prog _ Unit from do
  let edge := center left - 1.5
  for i in List.range 18 do
    let tile := if i % 2 == 0 then "minecraft:polished_deepslate" else "minecraft:deepslate_tiles"
    let x := edge + (Float.ofNat (i % 3)).toFloat32
    let z := (Float.ofNat (i / 3)).toFloat32 - 2.5
    blockPiece tile (x+0.005) 0 (z+0.005) 0.99 surface 0.99
  for x in [edge-0.12,edge+3.03] do
    blockPiece (accent left) x 0.22 (-2.5) 0.09 0.03 6
  blockPiece (accent left) edge surface (startZ-0.02) 3 0.004 0.04
  for x in [edge,edge+2.75] do
    blockPiece "minecraft:sea_lantern" x 0.22 3.51 0.25 0.03 0.12

@[mcfunction] private def track := show Prog _ Unit from do
  blockPiece "minecraft:gray_concrete" (-2.8) 0 (-2.65) 6.6 0.22 6.3
  lane true
  lane false

-- The labels face north behind the finish, clear of the runners.
private def label (tag : String) (x y size : Float32) := show Prog _ Unit from do
  Execute.forEach [.summon "minecraft:text_display"] do
    (Data.merge (.entity .self) (nbt% {
      Tags:["spider.preview",$(tag)], text:{text:" "}, background:-938470358,
      shadow:true, line_width:800, brightness:{block:15,sky:15},
      transformation:{translation:[$(x),$(y),3.55f], scale:[$(size),$(size),$(size)],
        left_rotation:[0f,1f,0f,0f], right_rotation:[0f,0f,0f,1f]}})).ignore
    own

private def piece (left : Bool) (index : Val Int32) (block : String) := show Prog _ Unit from do
  Execute.forEach [.summon "minecraft:block_display"] do
    (Data.merge (.entity .self) (nbt% {
      Tags:["spider.preview",$(bodyTag left)], brightness:{block:15,sky:15},
      interpolation_duration:1, block_state:{id:$(block)},
      transformation:{translation:[$(center left),$(surface),$(startZ)],scale:[0.001f,0.001f,0.001f],
        left_rotation:[0f,0f,0f,1f],right_rotation:[0f,0f,0f,1f]}})).ignore
    (Scoreboard.set .self "spider.part" (.dynamic index)).ignore
    own

private def search (name : String) : Nbt.Query := (Nbt.Path.key "search").field name
private def stage (name : String) : Nbt.Query := (Nbt.Path.key "stage").field name
private def span := show Prog _ Int32 from do
  let bare ← Data.get (.entity .self) (some (((Nbt.Path.key "data").field "body").field "bare"))
  return 4 - bare

@[mcfunction] public def spawn := show Prog _ Unit from do
  (Data.modify state (stage "colors") .set (.ofNbt (nbt% [
    {id:"minecraft:yellow_concrete"},{id:"minecraft:lime_concrete"},{id:"minecraft:red_concrete"}]))).ignore
  Render.park.call
  track.call
  label "spider.legend" 0.5 1.68 0.72
  Execute.forEach [.as (objects "spider.legend"), .when owner] do
    (Data.merge (.entity .self) (nbt% {text:{text:"SUPPORT",color:"#a4ed59",extra:[
      {text:"     SWING",color:"#ffda50"},{text:"     DISABLED",color:"#ff6565"}]}})).ignore
  label "spider.chart" 0.5 1.98 0.54
  label "spider.round" 0.5 2.25 0.83
  Execute.forEach [.as (objects "spider.round"), .when owner] do
    (Data.merge (.entity .self) (nbt% {text:{text:"ES    /    BASELINE",color:"#74e6cc"}})).ignore
  for left in [true, false] do
    label (statsTag left) (center left) 1.18 0.72
    for item in (accent left :: Render.shellBlocks).zipIdx do
      piece left (I32.lit (Int32.ofNat item.2)) item.1
  let count ← Data.get state (some (.key "count"))
  let size ← span
  let shell := I32.lit (Int32.ofNat Render.shellBlocks.length)
  let rec add (i : Val Int32) : Prog Render.spawnGrade Unit := do
    if i <= count * size then
      piece true (shell+i) "minecraft:light_gray_concrete"
      piece false (shell+i) "minecraft:light_gray_concrete"
      add (i+1)
  add 1
  (Data.modify state (search "track") .set (.ofNbt (nbt% 1b))).ignore

-- One uniform world-to-miniature scale for the body, stride and joints.
-- The simulation's y=0 is exactly the tile surface. Only the on-screen
-- centre is bounded for trials that stray beyond the platform.
private def layout := batch "stage" do
  let b := field "body"
  let o (key : String) := Number.storage stateId (((Nbt.Path.key "search").field "origin").field key)
  let zoom ← publish "zoom" (Number.floatConstant Render.miniatureScale / b "scale")
  output "x" (field "stage" "lane" + clamp ((b "x" - o "x") * zoom) (-0.55) 0.55)
  output "y" (Number.floatConstant surface + b "y"*zoom)
  output "z" (Number.floatConstant startZ + clamp ((b "z" - o "z") * zoom) (-0.4) 3.4)
  output "speed" (Number.floor (200 * Number.length (b "vx") [b "vz"] + 0.5) / 10)
  output "score" (Number.floor (100 * field "search" "score" + 0.5) / 100)

private def stats (left : Bool) := nbt% {
  text:$(if left then "BEST    " else "TRIAL    "), color:$(if left then "#69dbff" else "#fc99ff"),
  extra:[{nbt:"stage.score",storage:"spider:state",interpret:true},
    {text:"\n",color:"white"}, {nbt:"stage.speed",storage:"spider:state",interpret:true,color:"white"},
    {text:" b/s    Feet ",color:"gray"}, {nbt:"stage.feet",storage:"spider:state",color:"#a4ed59"}]}

-- Numeric NBT components include their SNBT suffix. Slice it from the
-- rounded display copy only, so the optimizer keeps its full precision.
private def decimal (path : Nbt.Query) :=
  (Data.modify state path .set (.string state path (.between (.static 0) (.static (-1))))).ignore

private def paint (left : Bool) := show Prog _ Unit from do
  (Data.modify state (stage "lane") .set (.ofNbt (center left))).ignore
  layout.emit
  decimal (stage "speed")
  decimal (stage "score")
  Execute.forEach [.storeResult (.nbt state (stage "feet") .int 1)] do
    Data.get state (some ((Nbt.Path.key "body").field "contacts"))
  Render.skeleton.call
  let size ← span
  Execute.forEach [.as (objects (bodyTag left)), .when owner] do
    let index ← Scoreboard.get .self "spider.part"
    Render.copyPiece index
    (Data.merge (.entity .self) (nbt% {start_interpolation:0})).ignore
    let link := index - I32.lit (Int32.ofNat Render.shellBlocks.length)
    let part ← link % size
    if link > 0 && part == 0 then
      let joint ← link / size
      let leg : Nbt.Query := (Nbt.Path.key "legs").at (.dynamic (joint - 1))
      let contact ← Data.get state (some (leg.field "contact"))
      let disabled ← Data.get state (some (leg.field "disabled"))
      let color := contact + 2 * disabled
      copy (.entity .self) (.key "block_state") state ((stage "colors").at (.dynamic color))
  Execute.forEach [.as (objects (statsTag left)), .when owner] do
    (Data.modify (.entity .self) (.key "text") .set (.ofNbt (stats left))).ignore

@[mcfunction] public def incumbent := paint true
@[mcfunction] public def challenger := paint false

private def meter := field "search"
private def graph : Formulas :=
  let gain := meter "fitness" - meter "initial"
  [("level",clamp (Number.floor (8 * gain / max 1 (8 - meter "initial"))) 0 7),
   ("shown",Number.floor (100 * meter "fitness" + 0.5) / 100)]

-- Text display components are resolved by vanilla when written. Keep a
-- bounded history with one sample per pair and a fixed scale for the run.
@[mcfunction] public def record := show Prog _ Unit from do
  emit "search" graph "history"
  decimal (search "shown")
  let rounds ← Data.get state (some (search "rounds"))
  if rounds == 0 then
    (Data.modify state (search "chart") .set
      (.ofNbt (nbt% {text:"GAIN   ",color:"#74e6cc",extra:[]}))).ignore
  else
    let level ← Data.get state (some (search "level"))
    (Data.modify state (stage "bars") .set
      (.ofNbt (nbt% [{text:"▁"},{text:"▂"},{text:"▃"},{text:"▄"},{text:"▅"},{text:"▆"},{text:"▇"},{text:"█"}]))).ignore
    (Data.modify state ((search "chart").field "extra") .append
      (.from state (some ((stage "bars").at level)))).ignore
    Execute.forEach [.as (objects "spider.chart"), .when owner] do
      copy (.entity .self) (.key "text") state (search "chart")
  Execute.forEach [.as (objects "spider.round"), .when owner] do
    (Data.merge (.entity .self) (nbt% {text:{text:"ES  ",color:"#74e6cc",extra:[
      {nbt:"search.rounds",storage:"spider:state"},{text:" / 48     BEST  ",color:"white"},
      {nbt:"search.shown",storage:"spider:state",interpret:true},{text:"     WINS  ",color:"white"},
      {nbt:"search.accepted",storage:"spider:state"}]}})).ignore

public def register : Builder Unit := do
  layout.register
  Math.register "search" graph "history"

end Spider.TrainingView
