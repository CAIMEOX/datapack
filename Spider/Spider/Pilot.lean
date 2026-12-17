module

public import Spider.Geometry
meta import Spider.Geometry
import Lean.Data.Json

/-!
Controls are sampled in the current spider's marker frame. Only an attached
player can override autonomous movement, including when no keys are pressed.
The active ID belongs to the marker and is copied to its invisible seat.
-/

namespace Spider.Pilot

open Oria Oria.Std Oria.Std.Command.Arg Oria.Datapack Spider.Math
open Oria.NumberProvider (Number)
open scoped Oria.NumberProvider.Calc

set_option maxHeartbeats 4000000
set_option maxRecDepth 8000

private def b := field "body"
private def p := field "pilot"
private def pos := V3.read "body"
private def velocity := V3.read "body" "v"
private def speed := b "scale" * (0.15 + 0.25 * b "run")
private def positive (x : F) := Number.ceil (clamp x 0 1)
private def scratch (key : String) : Nbt.Query := (Nbt.Path.key "pilot").field key
private def coordinate (i : Int32) : Nbt.Query := (Nbt.Path.key "Pos").at i

private def owner : Execute.Condition :=
  .compare ⟨.self, "spider.id"⟩ .eq ⟨.named "#active", "spider.id"⟩

-- A distance clause keeps selection within the active dimension.
private def seats : Oria.Command.Selector := .allEntities {
  entityType := some (.include (.id "minecraft:armor_stand")),
  distance := some (.atLeast 0), tags := [.include "spider.seat"] }

private def player : Oria.Command.Selector := .self {
  entityType := some (.include (.id "minecraft:player")), gameMode := some (.exclude .spectator) }

private def nearest : Oria.Command.Selector := .nearestPlayer {
  distance := some (.atLeast 0), gameMode := some (.exclude .spectator) }

private def goals : Oria.Command.Selector := .allEntities {
  entityType := some (.include (.id "minecraft:marker")),
  distance := some (.atLeast 0), tags := [.include "spider.goal"] }

private def neighbors : Oria.Command.Selector := .allEntities {
  entityType := some (.include (.id "minecraft:marker")),
  distance := some (.atMost 12), tags := [.include "spider.root"] }

private def input (name : String) : Lean.Json := json% {
  type: "minecraft:entity_properties", entity: "this",
  predicate: {"minecraft:type_specific/player": {input: $(Lean.Json.mkObj [(name, .bool true)])}} }

private def key (name : String) (predicate : ResourceId) := show Prog _ Unit from do
  Execute.forEach [.when (.predicate (.named predicate))] do
    (Data.modify state (scratch name) .set (.ofNbt (nbt% 1f))).ignore

-- Positive local X is left when looking south. Minecraft yaw turns in the
-- opposite direction from JOML yaw. Camera pitch affects facing only.
private def controls : Formulas :=
  let yaw := p "yaw" * 0.01745329252
  let pitch := p "pitch" * 0.01745329252
  let x := p "left" - p "right"
  let z := p "forward" - p "backward"
  let scale := speed / max 1 (Number.length x [z])
  let sin := Number.sin yaw
  let cos := Number.cos yaw
  [("wx", (x * cos - z * sin) * scale), ("wy", 0), ("wz", (z * cos + x * sin) * scale),
   ("fx", -sin * Number.cos pitch), ("fy", -Number.sin pitch), ("fz", cos * Number.cos pitch)]

@[mcfunction] private def ride := show Prog _ Unit from do
  (Data.modify state (scratch "rider") .set (.ofNbt (nbt% 1))).ignore
  copy state (scratch "yaw") (.entity .self) ((Nbt.Path.key "Rotation").at 0)
  copy state (scratch "pitch") (.entity .self) ((Nbt.Path.key "Rotation").at 1)
  key "forward" "spider:input/forward"
  key "backward" "spider:input/backward"
  key "left" "spider:input/left"
  key "right" "spider:input/right"
  emit "body" controls "rider"

private def forward : Formulas :=
  -- A zero face input lets the body follow the slope without a camera override.
  ((Quat.read "body" "q").forward.scale speed).formulas "w" ++
    [("fx", 0), ("fy", 0), ("fz", 0)]

private def pursuit : Batch Formulas := batch "pursuit" do
  let delta : V3 ← V3.read "pilot" "target" - pos
  let distance : F ← Number.length delta.x [delta.y, delta.z]
  let away : F ← positive (b "control" - 3)
  let braking : F ← velocity.dot velocity / (0.075 * b "scale")
  let stop : F ← 2.2 * b "scale" + braking
  let gap : F ← Number.length delta.x [delta.z, delta.y * positive (b "mode")]
  let move ← (max away (positive (gap - stop)) : F)
  let direction : V3 ← delta.scale ((1 - 2 * away) / max 0.000001 distance)
  return (direction.scale (speed * move)).formulas "w" ++ direction.formulas "f"

-- Keep both absolute measurements and their difference in signed scores until
-- subtraction. Even opposite world borders fit at 32 units per block.
private def relativeTo (i : Int32) (key : String) (origin : Val Int32) := show Prog _ Unit from do
  let point ← Data.getScaled (.entity .self) (coordinate i) 32.0
  Execute.forEach [.storeResult (.nbt state (scratch key) .float 0.03125)] do
    return point - origin * 32

private def relativePosition (x y z : Val Int32) := show Prog _ Unit from do
  relativeTo 0 "targetx" x
  relativeTo 1 "targety" y
  relativeTo 2 "targetz" z

/-- Horizontal pursuit input for the neural gait. A missing player clears
the target immediately, including when a different walker previously ran. -/
@[mcfunction] public def neuralTarget := show Prog _ Unit from do
  (Data.modify state (.key "pilot") .set
    (.ofNbt (nbt% {found:0f,targetx:0f,targetz:0f}))).ignore
  let x ← Data.get (.entity .self) (some (coordinate 0))
  let z ← Data.get (.entity .self) (some (coordinate 2))
  Execute.forEach [.as nearest] do
    relativeTo 0 "targetx" x
    relativeTo 2 "targetz" z
    (Data.modify state (scratch "found") .set (.ofNbt (nbt% 1f))).ignore

@[mcfunction] private def track (x y z : Val Int32) := show Prog _ Unit from do
  relativePosition x y z
  pursuit.emit
  emit "body" pursuit.result "seek"

-- Every preset has its largest horizontal radius at the rear pair. The
-- saved rest coordinates already include each walker's size.
-- Use 3D overlap to determine strength and a planar unit vector for direction.
-- The active IDs break ties deterministically when anchors share a column.
private def spacing : Batch Formulas := batch "separation" do
  let d : V3 ← pos - (V3.read "pilot" "target" + V3.read "pilot" "other")
  let separation : F ← 1.2 * (Number.length (p "rx") [p "rz"] +
    Number.length (p "otherrx") [p "otherrz"])
  let overlap ← (max 0 (1 - Number.length d.x [d.y, d.z] / separation) : F)
  let aligned : F ← positive (sq 0.0001 - sq d.x - sq d.z)
  let sideX : F ← (1 - aligned) * d.x + aligned * p "side"
  let push : F ← 3 * speed * overlap / max 0.000001 (Number.length sideX [d.z])
  return [("wx", b "wx" + sideX * push), ("wz", b "wz" + d.z * push)]

@[mcfunction] private def separate (x y z : Val Int32) := show Prog _ Unit from do
  relativePosition x y z
  for name in ["x", "y", "z"] do
    copy state (scratch ("other" ++ name)) (.entity .self)
      (((Nbt.Path.key "data").field "body").field name)
  for name in ["rx", "rz"] do
    copy state (scratch name) state (((Nbt.Path.key "legs").at (-1)).field name)
    copy state (scratch ("other" ++ name)) (.entity .self)
      ((((Nbt.Path.key "data").field "legs").at (-1)).field name)
  (Data.modify state (scratch "side") .set (.ofNbt (nbt% -1f))).ignore
  Execute.forEach [.when (.compare ⟨.self, "spider.id"⟩ .lt ⟨.named "#active", "spider.id"⟩)] do
    (Data.modify state (scratch "side") .set (.ofNbt (nbt% 1f))).ignore
  spacing.emit
  emit "body" spacing.result "repel"

private def autonomous (x y z : Val Int32) := show Prog _ Unit from do
  let control ← Data.get state (some ((Nbt.Path.key "body").field "control"))
  if control == 2 then
    emit "body" forward "forward"
    return Val.unit
  (Data.modify state (.key "body") .merge (.ofNbt (nbt% {
    wx: 0f, wy: 0f, wz: 0f, fx: 0f, fy: 0f, fz: 0f }))).ignore
  if control == 0 then return Val.unit
  if control == 3 then
    Execute.forEach [.as goals, .when owner] do track.call x y z
  else
    Execute.forEach [.as nearest] do track.call x y z

/-- Control 0 holds still, 1 follows a player, 2 walks forward, 3 seeks the
owned marker and 4 flees the nearest player. An occupied seat has priority.
Neighbor repulsion adds to either controller's velocity. -/
@[mcfunction] public def sample : Prog solveGrade Unit := do
  (Data.modify state (.key "pilot") .set (.ofNbt (nbt% {
    rider: 0, forward: 0f, backward: 0f, left: 0f, right: 0f }))).ignore
  let x ← Data.get (.entity .self) (some (coordinate 0))
  let y ← Data.get (.entity .self) (some (coordinate 1))
  let z ← Data.get (.entity .self) (some (coordinate 2))
  Execute.forEach [.as seats, .when owner, .on .passengers, .when (.entity player)] do
    ride.call
  if (← Data.get state (some (scratch "rider"))) == 0 then autonomous x y z
  Execute.forEach [.as neighbors, .unless owner] do
    separate.call x y z

-- A rider sees the pose one tick ahead, matching the display interpolation.
-- Stage a complete DoubleTag position before updating the vehicle once, so its
-- passenger never sees three intermediate, partially moved positions.
private def seat : Formulas :=
  (pos + velocity + (⟨0, 0.3, 0⟩ : V3)).formulas "seat"

private def seatWord (i scale : Int32) (base raw : Val Int32) := show Prog _ Unit from do
  let unit := I32.lit (8192 / scale)
  let offset ← (raw + I32.lit (4096 / scale)) / unit
  Execute.forEach [.storeResult (.nbt state ((scratch "position").at i)
      .double (.decimal (1 / scale.toFloat)))] do
    return base * I32.lit scale + offset

-- Round to the nearest 1/4096 block on a typical map. At large world
-- coordinates reserve enough headroom for the signed absolute score.
private def seatAxis (key : String) (i : Int32) := show Prog _ Unit from do
  let base ← Data.get (.entity .self) (some (coordinate i))
  let raw ← Data.getScaled state (scratch key) 8192.0
  if base > -524000 && base < 524000 then seatWord i 4096 base raw
  else if base > -16777000 && base < 16777000 then seatWord i 128 base raw
  else seatWord i 64 base raw

private def prepareSeat := show Prog _ Unit from do
  emit "pilot" seat
  (Data.modify state (scratch "position") .set (.ofNbt (nbt% [0d, 0d, 0d]))).ignore
  seatAxis "seatx" 0
  seatAxis "seaty" 1
  seatAxis "seatz" 2

private def place := copy (.entity .self) (.key "Pos") state (scratch "position")

private def createSeat := show Prog _ Unit from do
  Execute.forEach [.summon "minecraft:armor_stand"] do
    (Data.merge (.entity .self) (nbt% {
      Tags: ["spider.seat"], Invisible: true, Marker: true, NoGravity: true,
      Invulnerable: true, Silent: true })).ignore
    (Scoreboard.operation ⟨.self, "spider.id"⟩ .assign ⟨.named "#active", "spider.id"⟩).ignore
    place

private def found := Score.scalar "pilot/seat" 0

/-- Recreate a missing vehicle and reconcile extra seats restored on player login. -/
@[mcfunction] public def draw := show Prog _ Unit from do
  prepareSeat
  found.write 0 (I32.lit 0)
  Execute.forEach [.as seats, .when owner] do
    if (← found.read 0) == 0 then
      found.write 0 (I32.lit 1)
      place
    else
      (Kill.run .self).ignore
  if (← found.read 0) == 0 then createSeat

@[mcfunction] public def spawn := show Prog _ Unit from do
  prepareSeat
  createSeat

@[mcfunction] public def clear := show Prog _ Unit from do
  Execute.forEach [.as seats, .when owner] do
    (Kill.run .self).ignore

public def register : Builder Unit := do
  score found
  json "predicate" "input/forward" (input "forward")
  json "predicate" "input/backward" (input "backward")
  json "predicate" "input/left" (input "left")
  json "predicate" "input/right" (input "right")
  pursuit.register
  spacing.register
  Math.register "pilot" seat
  Math.register "body" controls "rider"
  Math.register "body" forward "forward"
  Math.register "body" pursuit.result "seek"
  Math.register "body" spacing.result "repel"

end Spider.Pilot
