module

public import Spider.Rig
public import Spider.Geometry
public meta import Spider.Rig
public meta import Spider.Geometry

/-!
A leg has a swing cone, a twist joint and two or three parallel hinges.
The foot constrains three coordinates. For the free columns of the tip Jacobian
solve the equivalent three-dimensional damped system, retaining each joint limit.
-/

namespace Spider.IK

open Oria Oria.Std Oria.Std.Command.Arg Oria.Datapack Spider.Math
open Oria.NumberProvider (Number)
open scoped Oria.NumberProvider.Calc
set_option maxHeartbeats 4000000

-- Shared across the legs of a single body. Charge the pieces of work that actually
-- run, including the extra linear solves at limits and the rejected trial poses.
private def fuel := Score.scalar "ik/budget" 0

private def charge (units : Int32) := show Prog _ Unit from do
  let left ← fuel.read 0
  fuel.write 0 (left - I32.lit units)

-- Only the stored pose and the active set need stable field names.
private inductive Joint where
  | swingX | swingY | twist | first | second | third
  deriving DecidableEq

private def Joint.key : Joint → String
  | .swingX => "x"
  | .swingY => "y"
  | .twist => "t"
  | .first => "a"
  | .second => "b"
  | .third => "c"

private def q (j : Joint) := field "q" j.key
private def best (j : Joint) := field "best" j.key
private def active (j : Joint) := field "active" j.key
private def damping := field "v" "lambda"
private def stepScale := field "v" "scale"

-- For u = swingX² + swingY² ≤ (0.3π)², use the regular series at the origin.
private def sinc (u : F) : F :=
  1 - u * (1 / 6 - u * (1 / 120 - u * (1 / 5040 - u / 362880)))
private def cosc (u : F) : F :=
  0.5 - u * (1 / 24 - u * (1 / 720 - u * (1 / 40320 - u / 3628800)))

-- Each parallel hinge rotates the suffix below it in the local YZ plane.
private structure Lever where
  y : F
  z : F

private structure Chain where
  tip : Lever
  hinges : List (Joint × Lever)

private def links (style : Rig.Style) : Calc Chain := do
  let ab : F ← q .first + q .second
  let (second, tail) ← match style with
    | .robot => do
      let y3 : F ← -length * Number.sin (ab + q .third)
      let z3 : F ← length * Number.cos (ab + q .third)
      let y2 : F ← y3 - length * Number.sin ab
      let z2 : F ← z3 + length * Number.cos ab
      pure (Lever.mk y2 z2, [(Joint.third, Lever.mk y3 z3)])
    | .bare => do
      let y2 : F ← -length * Number.sin ab
      let z2 : F ← length * Number.cos ab
      pure (Lever.mk y2 z2, [])
  let y1 : F ← second.y - inner * Number.sin (q .first)
  let z1 : F ← second.z + inner * Number.cos (q .first)
  let z0 : F ← z1 + base
  return ⟨⟨y1, z0⟩, (.first, ⟨y1, z1⟩) :: (.second, second) :: tail⟩
where
  length := field "goal" "s"
  base := if style == .bare then length else 0.5 * length
  inner := if style == .bare then length else 0.8 * length

private structure Kinematics where
  chain : Chain
  sinTwist : F
  cosTwist : F
  right : V3
  up : V3
  forward : V3
  residual : V3

private def forwardPose (style : Rig.Style) : Batch Kinematics := batch "fk" do
  let chain ← links style
  let st : F ← Number.sin (q .twist)
  let ct : F ← Number.cos (q .twist)
  let u : F ← sq x + sq y
  let s : F ← sinc u
  let k : F ← cosc u
  let mx : F ← x * st - y * ct
  let my : F ← x * ct + y * st
  let right : V3 ← V3.mk (ct + y * mx * k) (st - x * mx * k) (mx * s)
  let up : V3 ← V3.mk (y * my * k - st) (ct - x * my * k) (my * s)
  let forward : V3 ← V3.mk (y * s) (-x * s) (1 - k * u)
  let residual : V3 ← V3.read "goal" - (up.scale chain.tip.y + forward.scale chain.tip.z)
  output "error" (residual.dot residual)
  return ⟨chain, st, ct, right, up, forward, residual⟩
where
  x := q .swingX
  y := q .swingY

-- Box bounds for one parameter with the other swing coordinate frozen.
private def swingLimit (other : F) := Number.sqrt (max 0 (sq 0.942477796 - sq other))

private def limits (style : Rig.Style) : Joint → F × F
  | .swingX => let r := swingLimit (best .swingY); (-r, r)
  | .swingY => let r := swingLimit (best .swingX); (-r, r)
  | .twist => (-0.235619449, 0.235619449)
  | .first => if style == .bare then (0, 2.042035225) else (-2.042035225, 0)
  | .second | .third => (0, 2.042035225)

private structure Column where
  joint : Joint
  lower : F
  upper : F
  derivative : V3

private structure Jacobian where
  rhs : V3
  columns : List Column

private def column (style : Rig.Style) (joint : Joint)
    (differentiate : F → F → F → Calc V3) : Calc Column := do
  let (lo, hi) := limits style joint
  let lower : F ← lo - best joint
  let upper : F ← hi - best joint
  let plus ← (min 0.3 upper : F)
  let minus ← (max (-0.3) lower : F)
  let span ← (max 0.000001 (plus - minus) : F)
  let derivative ← differentiate plus minus span
  return ⟨joint, lower, upper, derivative⟩

-- Perturbing the swing rotates only the cached tip in the hip frame.
private def swingSample (tip : V3) (x y : F) : Calc V3 := do
  let u : F ← sq x + sq y
  let s : F ← sinc u
  let k : F ← cosc u
  let m : F ← x * tip.y - y * tip.x
  let w : F ← s * tip.z + k * m
  let rotated : V3 ← V3.mk (tip.x + y * w) (tip.y - x * w) ((1 - k * u) * tip.z + s * m)
  return rotated

private def swingColumn (sample : F → Calc V3) (plus minus span : F) : Calc V3 := do
  let hi ← sample plus
  let lo ← sample minus
  let d : V3 ← V3.mk ((hi.x - lo.x) / span) ((hi.y - lo.y) / span) ((hi.z - lo.z) / span)
  return d

-- Subtract the rotated suffixes. This also covers one-sided differences.
private def axialColumn (pose : Kinematics) (lever : Lever) (twist : Bool)
    (plus minus span : F) : Calc V3 := do
  let difference (f : F → F) := (f plus - f minus) / span
  let sin : F ← difference Number.sin
  let cos : F ← difference Number.cos
  if twist then
    let x : F ← -sin * lever.y
    let y : F ← cos * lever.y
    let derivative : V3 ← pose.right.scale x + pose.up.scale y
    return derivative
  let y : F ← cos * lever.y - sin * lever.z
  let z : F ← sin * lever.y + cos * lever.z
  let derivative : V3 ← pose.up.scale y + pose.forward.scale z
  return derivative

private def jacobian (style : Rig.Style) (pose : Kinematics) : Batch Jacobian := batch "jacobian" do
  -- A line search overwrites the forward pose. Preserve the original residual
  -- along with the columns for retries at higher damping.
  let rhs : V3 ← pose.residual
  let tipX : F ← -pose.sinTwist * pose.chain.tip.y
  let tipY : F ← pose.cosTwist * pose.chain.tip.y
  let sample := swingSample ⟨tipX, tipY, pose.chain.tip.z⟩
  let x ← column style .swingX (swingColumn fun d => sample (best .swingX + d) (best .swingY))
  let y ← column style .swingY (swingColumn fun d => sample (best .swingX) (best .swingY + d))
  let twist ← column style .twist (axialColumn pose pose.chain.tip true)
  let hinges ← pose.chain.hinges.mapM fun (joint, lever) =>
    column style joint (axialColumn pose lever false)
  return ⟨rhs, x :: y :: twist :: hinges⟩

-- Solve (J_active J_activeᵀ + λ²I) u = target - tip by symmetric elimination.
private def linear (jac : Jacobian) : Calc V3 := do
  let gram (a b : V3 → F) (bias : F := 0) :=
    Number.add bias (jac.columns.map fun col =>
      active col.joint * a col.derivative * b col.derivative)
  let diagonal (axis : V3 → F) := gram axis axis (sq damping)
  let a00 : F ← diagonal V3.x
  let a01 : F ← gram V3.x V3.y
  let a02 : F ← gram V3.x V3.z
  let a11 : F ← diagonal V3.y
  let a12 : F ← gram V3.y V3.z
  let a22 : F ← diagonal V3.z
  let l10 : F ← a01 / a00
  let l20 : F ← a02 / a00
  let d1 : F ← a11 - l10 * a01
  let b12 : F ← a12 - l10 * a02
  let l21 : F ← b12 / d1
  let d2 : F ← a22 - l20 * a02 - l21 * b12
  let b1 : F ← jac.rhs.y - l10 * jac.rhs.x
  let uz : F ← (jac.rhs.z - l20 * jac.rhs.x - l21 * b1) / d2
  let uy : F ← b1 / d1 - l21 * uz
  let ux : F ← jac.rhs.x / a00 - l10 * uy - l20 * uz
  return ⟨ux, uy, uz⟩

private structure Step where
  joint : Joint
  delta : F
  pinned : F

private def solveSystem (jac : Jacobian) : Batch (List Step) := batch "v" do
  let u ← linear jac
  let nonzero (x : F) : F := Number.ceil (min 1 (max 0 (Number.abs x - 0.000001)))
  let steps ← jac.columns.mapM fun (col : Column) => do
    let raw : F ← active col.joint * col.derivative.dot u
    let delta : F ← clamp raw col.lower col.upper
    let pinned : F ← nonzero raw * (1 - nonzero delta)
    return Step.mk col.joint delta pinned
  output "blocked" (Number.maximum 0 (steps.map (·.pinned)))
  output "scale" (1 / Number.maximum 1 (steps.map fun step => Number.abs step.delta))
  return steps

private def freeze (steps : List Step) : Batch Unit := batch "active" do
  for step in steps do
    output step.joint.key (active step.joint - step.pinned)

-- Swing X is committed first, so the cone for swing Y uses its updated value.
private def propose (step : Step) : F :=
  let angle := best step.joint + stepScale * step.delta
  if step.joint == .swingY then
    clamp angle (-swingLimit (q .swingX)) (swingLimit (q .swingX))
  else angle

private def candidate (steps : List Step) : Batch Unit := batch "q" do
  for step in steps do output step.joint.key (propose step)

private structure Solver where
  pose : Batch Kinematics
  columns : Batch Jacobian
  system : Batch (List Step)
  freeze : Batch Unit
  trial : Batch Unit

private def solver (style : Rig.Style) : Solver :=
  let pose := forwardPose style
  let columns := jacobian style pose.result
  let system := solveSystem columns.result
  ⟨pose, columns, system, freeze system.result, candidate system.result⟩

private def robot := solver .robot
private def bare := solver .bare

private def assign (name : String) (provider : ResourceId) :=
  (Data.modify state ((Nbt.Path.key "v").field name) .set (.compute .default (.float (.named provider)))).ignore

private def scalar (name : String) : Nbt.Query := (Nbt.Path.key "v").field name
private def errorScore := Data.getScaled state ((Nbt.Path.key "fk").field "error") 10000000.0

private def stage {α} (select : Solver → Batch α) : Prog solveGrade Unit := do
  if (← Data.get state (some ((Nbt.Path.key "body").field "bare"))) == 1 then
    (select bare).emit "bare"
  else (select robot).emit "robot"

@[mcfunction] private def forward := stage Solver.pose
@[mcfunction] private def columns := stage Solver.columns
@[mcfunction] private def systemStep := stage Solver.system

@[mcfunction] private def restricted : Prog simGrade Unit := do
  (Data.modify state (.key "active") .set (.ofNbt (nbt% {x: 1f, y: 1f, t: 1f, a: 1f, b: 1f, c: 1f}))).ignore
  let rec solve (left : Val Int32) : Prog simGrade Unit := do
    charge 64
    systemStep.call
    let pinned ← Data.get state (some (scalar "blocked"))
    if pinned > 0 && left > 0 then
      stage Solver.freeze
      solve (left - 1)
  solve 5

@[mcfunction] private def improve (before : Val Int32) : Prog simGrade Int32 := do
  let rec search (left : Val Int32) : Prog simGrade Int32 := do
    charge 60
    stage Solver.trial
    forward.call
    let after ← errorScore
    if after + 10 < before then
      copy state (.key "best") state (.key "q")
      assign "lambda" "spider:less"
      return after
    if left > 0 then
      assign "scale" "spider:half"
      search (left - 1)
    else
      return before
  search 6

@[mcfunction] public def solve : Prog simGrade Unit := do
  (Data.modify state (scalar "lambda") .set (.ofNbt (nbt% 0.1f))).ignore
  copy state (.key "q") state (.key "best")
  forward.call
  let initial ← errorScore
  let rec iterate (left error : Val Int32) (changed : Val Bool) : Prog simGrade Unit := do
    let available ← fuel.read 0
    if left > 0 && error > 1000 && (available > 0 || left == 24) then
      charge 34
      if changed then
        charge 105
        columns.call
      restricted.call
      let next ← improve.call error
      if next < error then
        iterate (left - 1) next (Oria.Bool.lit true)
      else
        -- A failed line search preserves both J and its right-hand side.
        -- At maximum damping another attempt repeats the same seven trials.
        let damping ← Data.get state (some (scalar "lambda"))
        if damping < 8 then
          assign "lambda" "spider:more"
          iterate (left - 1) error (Oria.Bool.lit false)
  iterate 24 initial (Oria.Bool.lit true)

public def beginFrame (budget : Val Int32) := fuel.write 0 budget

public def remaining := fuel.read 0

public def register : Builder Unit := do
  score fuel
  for (plan, label) in [(robot, "robot"), (bare, "bare")] do
    plan.pose.register label
    plan.columns.register label
    plan.system.register label
    plan.trial.register label
    plan.freeze.register label
  json "context_float_provider" "less" ((max 0.02 (damping / 2.5)).encode fields).toOption.get!
  json "context_float_provider" "more" ((min 8 (damping * 2.5)).encode fields).toOption.get!
  json "context_float_provider" "half" ((stepScale * 0.5).encode fields).toOption.get!

end Spider.IK
