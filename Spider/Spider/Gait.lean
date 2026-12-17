module

public import Spider.Rig
public import Spider.Contact
public import Spider.IK
meta import Spider.Rig
meta import Spider.Contact
meta import Spider.IK

/-!
The support state is committed in diagonal order. A leg sees the admissions already
made this tick, but every rest point comes from the same integrated body frame.
Coordinates ending in x/y/z are local to the current integer marker origin.
-/

namespace Spider.Gait

open Oria Oria.Std Oria.Std.Command.Arg Oria.Datapack Spider.Math
open Oria.NumberProvider (Number)
open scoped Oria.NumberProvider.Calc

set_option maxHeartbeats 6000000
set_option maxRecDepth 8000

private def b := field "body"
private def l := field "leg"
private def t := field "trace"
private def foot := V3.read "leg"
private def start := V3.read "leg" "b"
private def target := V3.read "leg" "t"
private def pos := V3.read "body"
private def velocity := V3.read "body" "v"
private def up := V3.read "body" "u"
private def orientation := Quat.read "body" "q"
private def scan := Quat.read "body" "s"
private def hitPoint := V3.read "trace" "h"
private def positive (x : F) := Number.ceil (clamp x 0 1)
private def distSq (d : V3) := d.dot d
private def mix (a c : V3) (fraction : F) := a.scale (1 - fraction) + c.scale fraction
private def aroundY (d : V3) (angle : F) : V3 :=
  ⟨d.x * Number.cos angle + d.z * Number.sin angle, d.y,
   d.z * Number.cos angle - d.x * Number.sin angle⟩

private structure Stride where
  comfort : F
  rate : F
  lead : V3
  forward : V3

private def frame : Batch Stride := batch "trace" do
  let speed : F ← Number.length velocity.x [velocity.y, velocity.z]
  let forward : V3 ← orientation.forward
  let direction : V3 ← velocity.scale (1 / max 0.000001 speed) + forward.scale (1 - positive speed)
  let comfort : F ← sq (1.2 * b "scale")
  let rate : F ← (0.375 + 0.125 * b "run") * b "scale"
  let lead : V3 ← direction.scale (0.6 * b "radius" * b "walking")
  (up.scale (-2.5 * b "height")).output "d"
  return ⟨comfort, rate, lead, forward⟩

private structure ScanPoints where
  rest : V3
  look : V3

private def trace : Batch ScanPoints := batch "trace" do
  let rest ← (pos + scan.rotate ⟨l "rx", -b "height", l "rz"⟩).publish "r"
  let look ← (pos + aroundY (rest - pos + frame.result.lead) (b "ay" * b "walking")).publish "l"
  (look + up.scale (1.6 * b "height")).output "s"
  (look + frame.result.forward).output "f"
  return ⟨rest, look⟩

-- The trigger and comfort capsules share the non-anticipating scan line.
private def capsule (point : V3) : F :=
  let diff := point - trace.result.rest
  let along := clamp (diff.dot up) (-0.9 * b "height") (1.6 * b "height")
  distSq (diff - up.scale along)

private structure Foothold where
  valid : F
  grounded : F
  next : V3
  reset : F

private def chooseTarget : Batch Foothold := batch "foothold" do
  let inside : F ← 1 - positive (capsule hitPoint - frame.result.comfort)
  let valid ← (max (t "central") (t "found" * inside) : F)
  let hold : V3 ← mix target hitPoint valid
  let grounded : F ← (1 - disabled) * max valid (l "grounded") *
    (1 - positive (capsule hold - frame.result.comfort))
  let lifted : V3 ← look + orientation.up.scale (0.5 * b "height")
  let floorY : F ← hitPoint.y + 0.1 * b "height" - (1 - valid) * 100
  let raised ← ({lifted with y := max lifted.y floorY} : V3)
  let next : V3 ← mix (mix look hold grounded) raised disabled
  let reset : F ← positive (distSq (target - next) - 0.000001)
  return ⟨valid, grounded, next, reset⟩
where
  look := trace.result.look
  disabled := l "disabled"

private def saveTarget : Formulas :=
  let goal := chooseTarget.result
  (mix trace.result.rest hitPoint goal.valid).formulas "g" ++ goal.next.formulas "t" ++
    [("valid", goal.valid), ("grounded", goal.grounded),
     ("started", min 1000 (l "started" + 1)), ("stopped", min 1000 (l "stopped" + 1))]

private def initial : Formulas :=
  target.formulas ++ target.formulas "b" ++
    [("touching", l "grounded"), ("contact", l "grounded")]

private structure PendingStep where
  foot : V3
  start : V3
  stretch : F
  wants : F
  far : F

private def prepare : Batch PendingStep := batch "stride" do
  let inheritPoint (p : V3) := pos + aroundY (p + velocity - pos) (b "ay")
  let movingStart : V3 ← mix start foot chooseTarget.result.reset
  let predicted : V3 ← foot - (pos + velocity + orientation.rotate (V3.read "leg" "a"))
  let extended : F ← distSq predicted - sq ((3.3 - 0.3 * b "bare") * l "s")
  -- The forward-only knees can also fold against their limit on the inside
  -- of a stride. Anticipate crossing the comfort capsule by one tick.
  let folded : F ← b "bare" * (capsule (foot - velocity) - frame.result.comfort)
  let point : V3 ← mix (inheritPoint foot) foot (l "contact" * (1 - l "disabled"))
  let beginAt : V3 ← inheritPoint movingStart
  let stretch : F ← positive (max extended folded) * l "contact"
  let wants ← (max (1 - l "touching") (positive (capsule point - sq (b "radius"))) : F)
  let far : F ← 1 - positive (0.01 - distSq (point - target))
  return ⟨point, beginAt, stretch, wants, far⟩

-- Expand the adjacency graph once at construction time for each topology.
private def policy (plan : Rig.Plan) (i : Nat) : Formulas :=
  let step := prepare.result
  let mate := i ^^^ 1
  let other := fieldAt "legs"
  let run := b "run"
  let crossDelay := 1 + 3 * run
  let sameDelay := 1 + run
  let pair := other mate
  let peers := List.range plan.count
  let adjacent := peers.filter fun j => j == mate || j + 2 == i || i + 2 == j
  let diagonals := peers.filter fun j => j + 2 == mate || mate + 2 == j
  let blocked := Number.maximum 0 (adjacent.map fun j =>
    other j "grounded" * max ((1 - other j "contact") * (1 - other j "disabled"))
      (positive (crossDelay - other j "stopped")))
  let recent := Number.maximum 0 (diagonals.map fun j =>
    other j "grounded" * positive (sameDelay - other j "started"))
  let supports := Number.add 0 (peers.map fun j => other j "contact")
  let support := max (b "onground") (positive supports)
  let walk := (1 - max blocked recent) * step.wants * step.far
  let primary := if Rig.lead i then (1 : F) else max (pair "disabled") (1 - pair "grounded")
  let ready := if i < 2 then (1 : F) else 1 - positive (crossDelay - l "started")
  -- A short stride can land on the very tick the follower's delay expires.
  -- Keep that beat eligible, and recover a missed beat at the comfort boundary.
  let beat := max (pair "moving") (1 - positive (pair "stopped"))
  let follow := max beat (l "uncomfortable") * (1 - positive (sameDelay - pair "started"))
  let gallop := primary * ready * step.wants + (1 - primary) * follow
  let fast := run * b "walking"
  -- Release a planted foot one frame before the body outruns the whole chain,
  -- provided at least two other contacts will still carry the body.
  let recover := step.stretch * step.far * positive (supports - 2)
  [("admit", max (max recover (1 - l "grounded")) (support * ((1 - fast) * walk + fast * gallop)))]

private def move : Batch Formulas := batch "swing" do
  let step := prepare.result
  let beginStep : F ← (1 - moving) * t "admit"
  let span : F ← Number.length (target.x - step.start.x) [target.z - step.start.z]
  let progress : F ←
    (min 1 (l "progress" * (1 - chooseTarget.result.reset) + frame.result.rate / max 0.0001 span) : F)
  let land ← publish "land" (moving * Number.floor progress)
  let raised : V3 ← mix step.start target progress
  let lift : F ← 1.4 * b "scale" * progress * (1 - progress)
  let point : V3 ← mix step.foot {raised with y := raised.y + lift} moving
  let arc : V3 ← mix step.foot step.start moving
  return point.formulas ++ arc.formulas "b" ++
    [("progress", progress * moving), ("started", l "started" * (1 - beginStep)),
     ("stopped", l "stopped" * (1 - land)), ("moving", moving + beginStep - land)]
where
  moving := l "moving"

private def collision : Batch Formulas := batch "collision" do
  let snap : F ← 1 - positive (distSq (hitPoint - target) - distSq (foot - target) - 0.000001)
  let point : V3 ← mix foot hitPoint snap
  return point.formulas ++ [("touching", max snap (l "touching" * (1 - l "moving")))]

private def status : Formulas :=
  [("contact", l "touching" * (1 - l "moving") * (1 - l "disabled")),
   ("uncomfortable", positive (capsule foot - frame.result.comfort))]

private def toHip : Batch Formulas := batch "hip" do
  let position : V3 ← orientation.conj.rotate (foot - pos) - V3.read "leg" "a"
  return ((Quat.read "leg" "o").conj.rotate position).formulas ++ [("s", l "s")]

private def setFlag (key : String) (n : Float32) :=
  (Data.modify state ((Nbt.Path.key "trace").field key) .set (.ofNbt n)).ignore

@[mcfunction] private def locate : Prog simGrade Unit := do
  trace.emit
  let found ← Contact.scan.call
  if found == 0 then
    setFlag "found" 0
    emit "trace" (trace.result.rest.formulas "h") "miss"
  else setFlag "found" 1
  if found == 2 then setFlag "central" 1 else setFlag "central" 0
  chooseTarget.emit
  emit "leg" saveTarget

public def landing := Score.table "foot/landing" #v[0,0,0,0]

@[mcfunction] private def finish : Prog simGrade Unit := do
  move.emit
  emit "leg" move.result "move"
  let touched ← Contact.sweep.call
  if touched == 1 then
    collision.emit
    emit "leg" collision.result "sweep"
  else
    (Data.modify state ((Nbt.Path.key "leg").field "touching") .set (.ofNbt (nbt% 0f))).ignore
  emit "leg" status
  if (← Data.get state (some ((Nbt.Path.key "swing").field "land"))) == 1 &&
      (← Data.get state (some ((Nbt.Path.key "leg").field "contact"))) == 1 then
    landing.write 0 (I32.lit 1)
    landing.write 1 (← Data.get state (some ((Nbt.Path.key "leg").field "x")))
    landing.write 2 (← Data.get state (some ((Nbt.Path.key "leg").field "y")))
    landing.write 3 (← Data.get state (some ((Nbt.Path.key "leg").field "z")))

private def key (plan : Rig.Plan) (i : Nat) := s!"admit{plan.count}_{i}"

-- Both gait controllers use the same joint constraints and pose warm start.
public def fitPose (pose : Nbt.Query) : Prog simGrade Unit := do
  toHip.emit
  emit "goal" toHip.result
  copy state (.key "best") state pose
  IK.solve.call
  copy state pose state (.key "best")

private def updateLeg (plan : Rig.Plan) (i : Nat) (fresh : Val Int32) : Prog simGrade Unit := do
  let leg : Nbt.Query := (Nbt.Path.key "legs").at (Int32.ofNat i)
  let pose : Nbt.Query := (Nbt.Path.key "poses").at (Int32.ofNat i)
  copy state (.key "leg") state leg
  locate.call
  if fresh == 1 then
    emit "leg" initial "init"
    emit "leg" status
  else
    prepare.emit
    emit "trace" (policy plan i) (key plan i)
    finish.call
  copy state leg state (.key "leg")
  fitPose pose

private def update (plan : Rig.Plan) (fresh : Val Int32) : Prog simGrade Unit := do
  for i in plan.order do
    updateLeg plan i fresh

@[mcfunction] public def step (fresh budget : Val Int32) : Prog simGrade Unit := do
  landing.write 0 (I32.lit 0)
  Contact.extraRays.write 0 (I32.lit 0)
  IK.beginFrame budget
  frame.emit
  if (← Data.get state (some (.key "count"))) == 6 then update .hex fresh
  else update .oct fresh

public def register : Builder Unit := do
  score landing
  frame.register
  trace.register
  chooseTarget.register
  prepare.register
  move.register
  toHip.register
  Math.register "trace" (trace.result.rest.formulas "h") "miss"
  collision.register
  Math.register "leg" (saveTarget ++ status)
  Math.register "leg" move.result "move"
  Math.register "leg" initial "init"
  Math.register "leg" collision.result "sweep"
  Math.register "goal" toHip.result
  for plan in [Rig.Plan.hex, .oct] do
    for i in plan.order do
      Math.register "trace" (policy plan i) (key plan i)

end Spider.Gait
