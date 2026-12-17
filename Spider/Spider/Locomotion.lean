module

public import Spider.Policy
public import Spider.Gait
public import Spider.Pilot
public meta import Spider.Policy
public meta import Spider.Gait
public meta import Spider.Pilot

/-!
Body.steerLinear tracks a requested velocity. For a locomotion experiment the
tangential impulse must come solely from loaded feet. The native provider catalog
has no rigid-body solver. This reduced model integrates unilateral damped springs
and friction-limited, world-space foot anchors at 20 Hz. Live walking and the
headless fitness trials share the same policy, contact law and integration step.
-/

namespace Spider.Locomotion

open Oria Oria.Std Oria.Std.Command.Arg Oria.Datapack Spider.Math
open Oria.NumberProvider (Number)
open scoped Oria.NumberProvider.Calc

set_option maxHeartbeats 6000000
set_option maxRecDepth 8000

private def b := field "body"
private def l := field "leg"
private def a := field "action"
private def f := field "sole"
private def pos := V3.read "body"
private def positive := Policy.positive
private def scale := b "scale"
private def sole (key : String) : Nbt.Query := (Nbt.Path.key "sole").field key
private def clearance := b "primed"*b "clearance" + (1-b "primed")*pos.y

-- The actor uses forward, outward and up. The world uses +Z forward, +X left.
private def command := batch "sole" do
  let pace := field "rhythm" "pace"
  let stroke : F ← 0.48*scale*a "cz"
  let tangent : F ← stroke * field "rhythm" "curve" /
    max 0.01 (Number.length (l "rx") [l "rz"])
  let u ← publish "u" (l "rx" + 0.19*scale*a "cx"*field "sensor" "side"*pace + tangent*l "rz")
  let v ← publish "v" (l "rz" + stroke*pace - tangent*l "rx")
  let c := field "rhythm" "cos"
  let s := field "rhythm" "sin"
  let dx ← publish "dx" (c*u+s*v)
  let dz ← publish "dz" (c*v-s*u)
  output "x" (pos.x + dx)
  output "z" (pos.z + dz)
  output "low" (pos.y + scale * (-1.1 + 0.345*a "cy") + b "roll"*u + b "pitch"*v)
  output "origin" (pos.y + 0.35*scale)

@[mcfunction] private def sample := show Prog _ Unit from do
  let x ← Data.getScaled state (sole "x") 4096
  let z ← Data.getScaled state (sole "z") 4096
  let y ← Data.getScaled state (sole "origin") 4096
  Terrain.cast.call x y z 0 (-16384) 0
  Execute.forEach [.storeResult (.nbt state (sole "found") .float 1)] do Terrain.hit.read 0
  Execute.forEach [.storeResult (.nbt state (sole "floor") .float 0.000244140625)] do Terrain.hy.read 0

private def reaction := batch "leg" do
  let enabled : F ← (1-l "disabled") * f "found" * positive (pos.y - f "floor" - 0.18*scale)
  -- A local height reflex lets the front feet lift onto slabs while the
  -- back feet are still on the previous level. Keep the adjustment bounded
  -- and measure it against a slow, rebase-invariant terrain estimate.
  let dh : F ← f "floor" - pos.y + clearance
  let rise : F ← enabled * positive (Number.abs dh - 0.0001) * clamp dh (-0.55*scale) (0.55*scale)
  let low : F ← f "low" + rise
  output "ground_distance" (enabled * (pos.y - f "floor"))
  let gap : F ← (low - f "floor") / scale
  let load ← publish "load" (enabled * positive (0.07 - gap) *
    clamp (0.015 - 0.15*gap - 0.17*b "vy"/scale) 0 0.075)
  let touch : F ← positive load
  let ex : F ← b "primed" * (l "x" - f "x") / scale
  let ez : F ← b "primed" * (l "z" - f "z") / scale
  let travel : F ← Number.length ex [ez]
  -- In a hold, let planted soles relax part of their anchor error each
  -- step. Six or eight fully stiff springs can otherwise ring after braking.
  let stiffness := 0.125 * (1 + field "rhythm" "drive")
  let gain : F ← (min stiffness (b "friction" * load / max 0.000001 travel) : F)
  let ix ← publish "ix" (gain * ex)
  let iz ← publish "iz" (gain * ez)
  output "twist" ((f "dz"*ix-f "dx"*iz) / scale)
  output "bank" (f "u"*load / scale)
  output "nose" (f "v"*load / scale)
  output "slide" (touch*l "contact"*b "primed"*travel*(1-4*gain))
  output "effort" (Number.add 0 (["cx","cy","cz"].map fun k => sq (a k - b "primed"*l k)))
  output "x" (f "x" + 4*scale*ix)
  output "z" (f "z" + 4*scale*iz)
  -- A compressed sole stays on the sampled surface, including small gaps
  -- inside the compliant pad's contact tolerance.
  let vertical := low - enabled * min 0 (low - f "floor")
  output "y" (max (touch*f "floor" + (1-touch)*vertical)
    (pos.y - (2.5 - 2.15*l "disabled") * scale))
  output "contact" touch
  output "touching" touch
  output "moving" (1-touch)
  output "grounded" enabled
  for k in ["cx","cy","cz","clock"] do output k (a k)

private def integrate (count : Nat) := batch "body" do
  let sum (key : String) := Number.add 0 ((List.range count).map fun i => fieldAt "legs" i key)
  let contacts ← publish "contacts" (sum "contact")
  let vx ← publish "vx" (0.96 * (b "vx" + scale * sum "ix"))
  let vz ← publish "vz" (0.96 * (b "vz" + scale * sum "iz"))
  let vy ← publish "vy" (clamp (0.95*(b "vy"+scale*(sum "load" - 0.06))) (-0.5) 0.35)
  let turn ← publish "ay" (field "rhythm" "damping"*b "ay" + field "rhythm" "inertia"*sum "twist")
  let yaw ← publish "yaw" (b "yaw" + turn)
  let pitch ← publish "pitch" (clamp (0.82*b "pitch" + 0.085*sum "nose") (-0.35) 0.35)
  let roll ← publish "roll" (clamp (0.82*b "roll" + 0.085*sum "bank") (-0.35) 0.35)
  let scanned : F ← sum "grounded"
  let height : F ← clearance
  output "clearance" (height + vy + 0.25*positive scanned*(sum "ground_distance" / max 1 scanned - height))
  output "x" (pos.x + vx)
  output "y" (pos.y + vy)
  output "z" (pos.z + vz)
  output "primed" 1
  output "seeking" (field "rhythm" "drive")
  output "cost" (b "cost" + 0.1*Number.abs (pos.y / scale - 1.1) +
    0.2*(Number.abs pitch + Number.abs roll) + 0.1*Number.abs yaw +
    0.10*(1-positive contacts) + 0.028*sum "slide" + 0.012*sum "effort")

private def orient := batch "body" do
  let yaw : Quat := ⟨0, Number.sin (b "yaw"/2), 0, Number.cos (b "yaw"/2)⟩
  let pitch : Quat := ⟨-Number.sin (b "pitch"/2), 0, 0, Number.cos (b "pitch"/2)⟩
  let roll : Quat := ⟨0, 0, Number.sin (b "roll"/2), Number.cos (b "roll"/2)⟩
  let partialRotation : Quat ← yaw.mul pitch
  let _ ← (partialRotation.mul roll).publish "q"

private def reject := (pos - V3.read "body" "v").formulas ++
  [("vx", (0:F)),("vy",0),("vz",0)]

-- Check the integrated body segment too, including free fall beyond leg reach.
@[mcfunction] private def collide := show Prog _ Unit from do
  let get (k : String) := Data.getScaled state ((Nbt.Path.key "body").field k) 4096
  let x ← get "x"
  let y ← get "y"
  let z ← get "z"
  let u ← get "vx"
  let v ← get "vy"
  let w ← get "vz"
  if u != 0 || v != 0 || w != 0 then
    Terrain.cast.call (x-u) (y-v) (z-w) u v w
    if (← Terrain.hit.read 0) == 1 then emit "body" reject "reject"

@[mcfunction] private def drive (live : Val Int32) := show Prog _ Unit from do
  Policy.evaluate.call
  command.emit
  if live == 1 then sample.call
  reaction.emit "motor"

private def legs (plan : Rig.Plan) (live : Val Int32) : Prog simGrade Unit := do
  for i in List.range plan.count do
    let slot : Nbt.Query := (Nbt.Path.key "legs").at (Int32.ofNat i)
    copy state (.key "leg") state slot
    Policy.observe plan i
    drive.call live
    copy state slot state (.key "leg")
  (integrate plan.count).emit (if plan == .hex then "drive6" else "drive8")

@[mcfunction] public def step (live : Val Int32) : Prog simGrade Unit := do
  Policy.start
  if live == 1 && (← Data.get state (some ((Nbt.Path.key "body").field "control"))) == 1 then
    Pilot.neuralTarget.call
    Policy.follow
  if (← Data.get state (some (.key "count"))) == 6 then legs .hex live
  else legs .oct live

private def solve (i : Int32) := show Prog _ Unit from do
  copy state (.key "leg") state ((Nbt.Path.key "legs").at i)
  Gait.fitPose ((Nbt.Path.key "poses").at i)

-- The live viewer fits the same joint chains after each pair of trial steps.
-- Only orientation and pose buffers are written here, never the foot targets.
@[mcfunction] public def pose (budget : Val Int32) : Prog simGrade Unit := do
  IK.beginFrame budget
  orient.emit "motor"
  for i in List.range 6 do solve (Int32.ofNat i)
  if (← Data.get state (some (.key "count"))) == 8 then
    solve 6
    solve 7

@[mcfunction] public def walk (budget : Val Int32) : Prog simGrade Unit := do
  Contact.extraRays.write 0 (I32.lit 0)
  step.call 1
  collide.call
  pose.call budget

public def register : Builder Unit := do
  Policy.register
  command.register
  reaction.register "motor"
  (integrate 6).register "drive6"
  (integrate 8).register "drive8"
  orient.register "motor"
  Math.register "body" reject "reject"

end Spider.Locomotion
