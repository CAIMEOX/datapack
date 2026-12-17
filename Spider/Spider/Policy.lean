module

public import Spider.Rig
public import Spider.Geometry
public meta import Spider.Rig
public meta import Spider.Geometry
import Lean.Data.Json

/-!
The 12 → 6 → 3 actor follows the Python experiment's row-major layout. The
extra eight parameters are the six phase offsets, frequency and touch gain.
The stored clock is phase minus offset, so an edge sees the two clock errors
directly. A snapshot gives every oscillator the same previous contact graph.
-/

namespace Spider.Policy

open Oria Oria.Std Oria.Std.Command.Arg Oria.Datapack Spider.Math
open Oria.NumberProvider (Number)
open scoped Oria.NumberProvider.Calc

set_option maxHeartbeats 4000000
set_option maxRecDepth 8000

private structure Asset where
  initial : Array Float
  flat : Array Float
  deriving Lean.FromJson

private def asset : Option (Vector Float 107 × Vector Float 107) := do
  let m : Asset ← ((Lean.Json.parse (include_str ".." / "assets" / "policy.json")).bind Lean.fromJson?).toOption
  if a : m.initial.size = 107 then
    if b : m.flat.size = 107 then return (⟨m.initial, a⟩, ⟨m.flat, b⟩)
    else none
  else none

public def slot (i : Nat) := s!"w{i}"
public def checkpoint (trained : Bool) : Nbt.Any :=
  let pair := asset.get (by native_decide)
  let values := if trained then pair.2 else pair.1
  Nbt.Encode.record (values.toList.zipIdx.map fun (v, i) => (slot i, Nbt.ToNbt.toNbt v.toFloat32))

public def positive (x : F) := Number.ceil (clamp x 0 1)
private def tanh (x : F) : F := 2 / (1 + Number.pow 2.71828183 (clamp (-2*x) (-20) 20)) - 1

private def w (i : Nat) := field "weights" (slot i)
private def b := field "body"
private def l := field "leg"
private def env := field "rhythm"
private def sensor := field "sensor"
private def piF : F := 3.14159265

private def frame : Formulas :=
  [("omega", 2 * piF * 1.55 + 4 * tanh (w 105)),
   ("reset", 2.5 * tanh (w 106)),
   ("sin", Number.sin (b "yaw")), ("cos", Number.cos (b "yaw")),
   ("drive", positive (b "control")), ("pace",1), ("curve",0),
   ("heading",env "sin"), ("lateral", b "vx"), ("forward", b "vz"),
   ("damping",0.78), ("inertia",0.013)]

-- A steering layer modulates the direction and length of each stride.
-- The horizontal integrator receives only impulses from loaded feet. A
-- target exactly behind the body breaks the left/right tie toward +X.
private def pursuit := batch "rhythm" do
  let x : F ← field "pilot" "targetx" - b "x"
  let z : F ← field "pilot" "targetz" - b "z"
  let distance : F ← Number.length x [z]
  let norm : F ← (max 0.001 distance : F)
  let c := env "cos"
  let s := env "sin"
  let ahead : F ← (s*x+c*z)/norm
  let side : F ← (c*x-s*z)/norm
  let behind : F ← positive (-ahead)
  let scale := b "scale"
  let braking : F ← (sq (b "vx")+sq (b "vz")) / (0.15*scale)
  let moving ← publish "drive" (field "pilot" "found" *
    positive (distance - (2.9 - 0.6*b "seeking")*scale - braking))
  let bend : F ← behind*(1-2*positive (-side)) + (1-behind)*clamp (1.9*side) (-1) 1
  let stride : F ← sq (max 0 ahead) * clamp ((distance/scale-1.8)*0.5) 0 1
  let gain : F ← moving / max 1 (stride + Number.abs bend)
  output "pace" (gain*stride)
  output "curve" (gain*bend)
  -- The policy's trained forward axis now coincides with the body frame.
  output "heading" 0
  output "forward" (b "vz"*c + b "vx"*s)
  output "lateral" (b "vx"*c - b "vz"*s)
  output "damping" 0.58
  -- Return to the normal resting yaw response once all feet settle.
  output "inertia" (0.013 + 0.437*moving)

-- Interpolate the two middle rows of the octopod between the trained hip rows.
private def offset (plan : Rig.Plan) (i : Nat) : F :=
  let trained (row : Nat) := w (99 + row*2 + i%2)
  let row := i/2
  piF * (match plan with
    | .hex => trained row
    | .oct => match row with
      | 0 => trained 0
      | 1 => (trained 0 + 2*trained 1)/3
      | 2 => (trained 2 + 2*trained 1)/3
      | _ => trained 2)

private def topology (plan : Rig.Plan) (i : Nat) : Formulas :=
  let row : F := ((1 : Float) - 2 * Float.ofNat (i/2) / Float.ofNat (plan.count/2-1)).toFloat32
  let peers := (List.range plan.count).filter fun j =>
    j == (i ^^^ 1) || i+2 == j || j+2 == i
  let peer := fieldAt "observed"
  let enabled (j : Nat) := 1 - peer j "disabled"
  let degree := max 1 (Number.add 0 (peers.map enabled))
  let average (f : Nat → F) := Number.add 0 (peers.map fun j => enabled j * f j) / degree
  [("row", row), ("side", if i%2 == 0 then 1 else -1),
   ("offset", offset plan i),
   ("support", average fun j => 1 - b "primed" * (1 - peer j "contact")),
   ("couple", average fun j => Number.sin (b "primed" * (peer j "clock" - l "clock")))]

private def actor := batch "action" do
  let enabled : F ← 1 - l "disabled"
  let clock : F ← b "primed" * l "clock"
  let angle : F ← clock + sensor "offset"
  let sn : F ← Number.sin angle
  let cs : F ← Number.cos angle
  let contact : F ← enabled * (1 - b "primed" * (1 - l "contact"))
  let speed : F ← env "omega" + 5 * sensor "couple" + env "reset" * contact * cs
  let next : F ← clock + 0.05 * speed * env "drive"
  output "clock" (next - 2*piF * Number.floor (next / (2*piF)))
  -- Small-angle horizontal hip sweep from the last commanded tip displacement.
  let rx := l "rx"
  let rz := l "rz" - l "az"
  let hip : F ← b "primed" * (0.48*l "cz"*Number.abs rx - 0.19*l "cx"*rz) /
    max 0.01 (sq rx + sq rz)
  let input : Vector F 12 := #v[sensor "row", sensor "side", contact, sensor "support",
    hip, env "heading", 3.7*env "forward", 3.7*env "lateral", b "pitch", b "roll", sn, cs]
  let hidden ← (List.range 6).mapM fun j => do
    let dot := Number.add (w (72+j)) (input.toList.zipIdx.map fun (x,i) => x*w (6*i+j))
    publish s!"h{j}" (max 0 dot)
  for (key, k) in ["cz","cx","cy"].zipIdx do
    let dot := Number.add (w (96+k)) (hidden.zipIdx.map fun (x,j) => x*w (78+3*j+k))
    output key (0.2916*b "primed"*l key + 0.7084*enabled*env "drive"*tanh dot)

private def label (p : Rig.Plan) (i : Nat) := s!"input{p.count}_{i}"

public def observe (p : Rig.Plan) (i : Nat) :=
  emit "sensor" (topology p i) (label p i)

public def start := show Prog _ Unit from do
  copy state (.key "observed") state (.key "legs")
  emit "rhythm" frame

public def follow := pursuit.emit "follow"

@[mcfunction] public def evaluate := actor.emit

public def register : Builder Unit := do
  Math.register "rhythm" frame
  pursuit.register "follow"
  actor.register
  for p in [Rig.Plan.hex,.oct] do
    for i in List.range p.count do
      Math.register "sensor" (topology p i) (label p i)

end Spider.Policy
