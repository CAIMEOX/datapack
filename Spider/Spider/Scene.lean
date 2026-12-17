module

public import Spider.Gait
public import Spider.Body
public import Spider.Render
public import Spider.Pilot
public import Spider.Evolution
meta import Spider.Gait
meta import Spider.Body
meta import Spider.Render
meta import Spider.Pilot
meta import Spider.Evolution

/-!
Each root is an integer anchor. Only its persistent state travels with it. Solver,
terrain and drawing scratch are shared by synchronous invocations. The frame is
published back to the marker in a single NBT assignment.
-/

namespace Spider.Scene

open Oria Oria.Std Oria.Std.Command.Arg Oria.Datapack Oria.NumberProvider Spider.Math
set_option maxHeartbeats 6000000

@[expose] public def roots : Oria.Command.Selector.Filters := {
  entityType := some (.include (.id "minecraft:marker")), tags := [.include "spider.root"] }

@[expose] public def nearest : Oria.Command.Selector := .allEntities {
  roots with distance := some (.atMost 96), sort := some .nearest, limit := some 1 }

@[expose] public def owned : Execute.Condition :=
  .compare ⟨.self, "spider.id"⟩ .eq ⟨.named "#active", "spider.id"⟩

public def activate :=
  (Scoreboard.operation ⟨.named "#active", "spider.id"⟩ .assign ⟨.self, "spider.id"⟩).ignore

private def persistent := ["body", "count", "legs", "poses"]
private def data : Nbt.Query := .key "data"

private def restore := show Prog _ Unit from do
  activate
  copy state (.key "saved") (.entity .self) data
  for name in persistent do
    copy state (.key name) state ((Nbt.Path.key "saved").field name)
  -- Walkers created before the three-link presets used the robot rig.
  let style : Nbt.Query := (Nbt.Path.key "body").field "bare"
  Execute.forEach [.unless (.data state style)] do
    (Data.modify state style .set (.ofNbt (nbt% 0f))).ignore

private def save := show Prog _ Unit from do
  for name in persistent do
    copy state ((Nbt.Path.key "saved").field name) state (.key name)
  copy (.entity .self) data state (.key "saved")

private def offset := V3.read "shift"
private def anchor : Formulas :=
  let body := V3.read "body"
  [("x", Number.floor body.x), ("y", Number.floor (body.y - 1.1 * field "body" "scale" + 0.5)),
   ("z", Number.floor body.z)]

private def shiftBody := (V3.read "body" - offset).formulas
private def shiftLeg := ["", "t", "g", "b"].flatMap fun name =>
  (V3.read "leg" name - offset).formulas name

private def shiftOne (n : Nat) := show Prog _ Unit from do
  let slot : Nbt.Query := (Nbt.Path.key "legs").at (Int32.ofNat n)
  copy state (.key "leg") state slot
  emit "leg" shiftLeg "shift"
  copy state slot state (.key "leg")

@[mcfunction] private def rebase := show Prog _ Unit from do
  emit "shift" anchor
  let x ← Data.get state (some ((Nbt.Path.key "shift").field "x"))
  let y ← Data.get state (some ((Nbt.Path.key "shift").field "y"))
  let z ← Data.get state (some ((Nbt.Path.key "shift").field "z"))
  if x != 0 || y != 0 || z != 0 then
    let _ ← Teleport.to .self (.relative (.dynamic x) (.dynamic y) (.dynamic z))
    emit "body" shiftBody "shift"
    for i in List.range 6 do shiftOne i
    if (← Data.get state (some (.key "count"))) == 8 then
      shiftOne 6
      shiftOne 7

private def changed (name : String) :=
  (Data.modify state ((Nbt.Path.key "saved").field name) .set
    (.from state (some (.key name)))).getD (I32.lit 0)

private def effects := show Prog _ Unit from do
  if (← Gait.landing.read 0) == 1 then
    let x ← Gait.landing.read 1
    let y ← Gait.landing.read 2
    let z ← Gait.landing.read 3
    Execute.forEach [.positioned (.relative (.dynamic x) (.dynamic y) (.dynamic z))] do
      (Sound.play .all "minecraft:block.netherite_block.step" .neutral
        {volume := 0.2, pitch := 1.1}).ignore
      Execute.forEach [.when (.block .here {id := .id "minecraft:water"})] do
        (Particle.send {id := "minecraft:splash"} {count := 6, speed := 0.08}).ignore
        (Sound.play .all "minecraft:entity.player.splash" .neutral {volume := 0.25}).ignore
  if (← Data.get state (some ((Nbt.Path.key "body").field "hit"))) == 1 then
    (Sound.play .all "minecraft:block.netherite_block.fall" .neutral {volume := 0.6}).ignore

@[mcfunction] private def simulate (budget : Val Int32) := show Prog _ Unit from do
  if (← (Data.get (.entity .self) (some Evolution.study)).getD (I32.lit 0)) > 0 then
    activate
    Evolution.tick.call
    return Val.unit
  restore
  Terrain.cost.write 0 (I32.lit 0)
  if (← (Data.get state (some ((Nbt.Path.key "body").field "neural"))).getD (I32.lit 0)) == 1 then
    copy state (.key "weights") state (((Nbt.Path.key "saved").field "brain").field "w")
    Locomotion.walk.call budget
    -- The learned controller spends its remaining frame on IK and drawing.
    IK.beginFrame 0
  else
    Body.step.call
    Gait.step.call 0 budget
    Pilot.sample.call
    Body.steer.call
    effects
  rebase.call
  let bodyMoved ← changed "body"
  let jointsMoved ← changed "poses"
  copy state ((Nbt.Path.key "saved").field "legs") state (.key "legs")
  copy (.entity .self) data state (.key "saved")
  Execute.forEach [.at .self] do
    Pilot.draw.call
    if bodyMoved > 0 || jointsMoved > 0 then Render.draw.call
    else Render.blink.call

private def ready := [
  Execute.Step.when (.loaded (.relative (-5) 0 (-5))),
  Execute.Step.when (.loaded (.relative (-5) 0 5)),
  Execute.Step.when (.loaded (.relative 5 0 (-5))),
  Execute.Step.when (.loaded (.relative 5 0 5))]

private def prepare (plan : Rig.Plan) (scale : Float) (style : Rig.Style) := show Prog _ Unit from do
  (Data.modify state (.key "saved") .set (.ofNbt (nbt% {}))).ignore
  (Data.modify state (.key "body") .set (.ofNbt Body.initial)).ignore
  Rig.setup plan scale style

@[mcfunction] private def assemble := show Prog _ Unit from do
  let id ← Scoreboard.add (.one (.named "#next")) "spider.id" 1
  let _ ← Scoreboard.set .self "spider.id" (.dynamic id)
  activate
  Terrain.cost.write 0 (I32.lit 0)
  Gait.step.call 1 22500
  save
  Pilot.spawn.call
  Render.spawn.call
  Render.draw.call
  (Tag.add .self "spider.root").ignore

public def neuralStart := nbt% {neural:1f, control:2f, friction:0.95f, primed:0f, seeking:0f,
  pitch:0f, roll:0f, ay:0f, yaw:0f, cost:0f, grip:0f, mode:0f}

private def spawn (plan : Rig.Plan) (scale : Float) (style : Rig.Style := .robot)
    (learned : Bool := false) :=
    show Prog _ Unit from do
  Execute.forEach [.rotated (.relative 0) (.absolute 0), .positioned (.local 0 0 4), .align .xyz] do
    Execute.forEach ready do
      prepare plan scale style
      if Oria.Bool.lit learned then
        (Data.modify state (.key "body") .merge (.ofNbt neuralStart)).ignore
        (Data.modify state ((Nbt.Path.key "saved").field "brain") .set
          (.ofNbt (Evolution.preset true))).ignore
      else
        (Data.modify state ((Nbt.Path.key "body").field "control") .set (.ofNbt (nbt% 1f))).ignore
      Execute.forEach [.summon "minecraft:marker"] do assemble.call

-- Wall frames map local +Z to world +Y. The underside keeps +Z forward.
private def placeFrame (x y z w : Float32) :=
  (Data.modify state (.key "body") .merge (.ofNbt (nbt% {
    qx: $(x), qy: $(y), qz: $(z), qw: $(w), px: $(x), py: $(y), pz: $(z), pw: $(w),
    sx: $(x), sy: $(y), sz: $(z), sw: $(w), grip: 1f, mode: 2f, control: 0f }))).ignore

private def surfaceAxis (i : Int32) (key : String) (normal : Val Int32) := show Prog _ Unit from do
  let coordinate ← Data.getScaled (.entity .self) (somePath i) 64.0
  let fraction ← coordinate % 64
  Execute.forEach [.storeResult (.nbt state ((Nbt.Path.key "body").field key)
      .float (.decimal 0.000244140625))] do
    return fraction * 64 + normal * 4506
  Execute.forEach [.storeResult (.nbt state ((Nbt.Path.key "body").field ("u" ++ key))
      .float 1)] do
    return normal
where
  somePath (index : Int32) : Nbt.Query := (Nbt.Path.key "Pos").at index

/-- Convert a successful pointer hit to a robot with its feet against the selected face. -/
@[mcfunction] public def attach (bareLegs : Val Int32) := show Prog _ Unit from do
  let x ← Terrain.nx.read 0
  let y ← Terrain.ny.read 0
  let z ← Terrain.nz.read 0
  if bareLegs == 8 then prepare .oct 1 .bare
  else if bareLegs == 6 then prepare .hex 1 .bare
  else prepare .oct 1 .robot
  if x == 1 then placeFrame (-0.5) (-0.5) (-0.5) 0.5
  else if x == -1 then placeFrame (-0.5) 0.5 0.5 0.5
  else if z == -1 then placeFrame (-0.70710678) 0 0 0.70710678
  else if z == 1 then placeFrame 0 0.70710678 0.70710678 0
  else if y == -1 then placeFrame 0 0 1 0
  else placeFrame 0 0 0 1
  surfaceAxis 0 "x" x
  surfaceAxis 1 "y" y
  surfaceAxis 2 "z" z
  Execute.forEach [.at .self, .align .xyz] do
    let _ ← Teleport.to .self (.relative 0 0 0)
    assemble.call

@[mcfunction] private def oct := spawn .oct 1
@[mcfunction] private def hex := spawn .hex 1
@[mcfunction] private def big := spawn .oct 1.5
@[mcfunction] private def bigHex := spawn .hex 1.5
@[mcfunction] private def octopod := spawn .oct 1 .bare
@[mcfunction] private def hexapod := spawn .hex 1 .bare
@[mcfunction] private def neuralHex := spawn .hex 1 .bare true
@[mcfunction] private def neuralOct := spawn .oct 1 .bare true
@[mcfunction] private def neuralRobot := spawn .hex 1 .robot true

@[expose] public def goals : Oria.Command.Selector := .allEntities {
  entityType := some (.include (.id "minecraft:marker")), tags := [.include "spider.goal"] }

public def clearGoal := show Prog _ Unit from do
  Execute.forEach [.as goals, .when owned] do
    (Kill.run .self).ignore

@[mcfunction] private def remove := show Prog _ Unit from do
  Execute.forEach [.as nearest, .at .self] do
    activate
    clearGoal
    TrainingView.clear.call
    Pilot.clear.call
    Render.clear.call
    (Kill.run .self).ignore

@[mcfunction] private def load := show Prog _ Unit from do
  (Scoreboard.Objectives.add "spider.id" .dummy).ignore

private def pending : Oria.Command.Selector := .allEntities {
  roots with limit := some 1, tags := .exclude "spider.done" :: roots.tags }

private def serve (budget : Int32) := show Prog _ Unit from do
  Execute.forEach [.as pending, .at .self] do
    (Tag.add .self "spider.done").ignore
    Execute.forEach ready do
      simulate.call (I32.lit budget)

-- Visit each loaded spider once before beginning a new round. Light frames can
-- also admit a second spider with a smaller pool for extra solver iterations.
@[mcfunction] private def tick := show Prog _ Unit from do
  Execute.forEach [.unless (.entity pending), .when (.entity (.allEntities roots))] do
    (Tag.remove (.selector (.allEntities roots)) "spider.done").ignore
  serve 23500
  if (← IK.remaining) >= 16500 && (← Terrain.cost.read 0) <= 4000 &&
      (← Contact.extraRays.read 0) <= 8 then serve 11500

public def register : Builder Unit := do
  Evolution.register
  Math.register "shift" anchor
  Math.register "leg" shiftLeg "shift"
  Math.register "body" shiftBody "shift"
  onLoad load.ref
  onTick tick.ref
  entry "spawn" oct.ref
  entry "spawn_hex" hex.ref
  entry "spawn_large" big.ref
  entry "spawn_large_hex" bigHex.ref
  entry "spawn_octopod" octopod.ref
  entry "spawn_hexapod" hexapod.ref
  entry "neural/spawn" neuralHex.ref
  entry "neural/octopod" neuralOct.ref
  entry "neural/robot" neuralRobot.ref
  entry "remove" remove.ref

end Spider.Scene
