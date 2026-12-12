module

public import Spider.Geometry
public import Spider.Terrain
meta import Spider.Geometry
meta import Spider.Terrain

/-!
SpiderBody integrates the previous frame's contacts, then Locomotion steers the next
frame after the feet have moved. All world points use the marker's integer origin.
The persistent body and leg fields are FloatTags. Only terrain queries cross the
fixed-point boundary. The scratch compound `physics` is rebuilt on each step.
-/

set_option maxHeartbeats 4000000
set_option maxRecDepth 8000

namespace Spider.Body

open Oria Oria.Std Oria.Std.Command.Arg Oria.Datapack Spider.Math
open Oria.NumberProvider (Number)
open scoped Oria.NumberProvider.Calc

/-- q is the body rotation, p the preferred rotation, s the scan rotation and u its up
axis. v and a are linear and angular velocities. w and f are walk and face inputs.
Scan modes 0, 1 and 2 use world up, body up and preferred up, respectively. -/
public def initial : Nbt.Value .compound := nbt% {
  x: 0f, y: 1.1f, z: 0f, scale: 1f,
  qx: 0f, qy: 0f, qz: 0f, qw: 1f, px: 0f, py: 0f, pz: 0f, pw: 1f,
  sx: 0f, sy: 0f, sz: 0f, sw: 1f, ux: 0f, uy: 1f, uz: 0f,
  vx: 0f, vy: 0f, vz: 0f, ax: 0f, ay: 0f, az: 0f,
  wx: 0f, wy: 0f, wz: 0f, fx: 0f, fy: 0f, fz: 0f,
  pitch: 0f, roll: 0f, height: 1.1f, radius: 0.25f,
  walking: 0f, rotating: 0f, onground: 0f, hit: 0f, stable: 0f, fraction: 0f,
  run: 0f, grip: 0f, mode: 0f, control: 0f
}

private def b := field "body"
private def t := field "physics"
private def vec (key : String) := V3.read "physics" key
private def pos := V3.read "body"
private def vel := V3.read "body" "v"
private def omega := V3.read "body" "a"
private def orientation := Quat.read "body" "q"
private def preferred := Quat.read "body" "p"
private def scan := Quat.read "body" "s"
private def scanUp := V3.read "body" "u"
private def up := vec "up"

private def length (v : V3) : F := Number.length v.x [v.y, v.z]
private def motionThreshold := sq 0.0001
private def epsilon := sq 0.000001
private def positive (x : F) : F := Number.ceil (clamp x 0 1)
private def sign (x : F) : F := 1 - 2 * positive (-x)
private def choose (flag x y : F) : F := flag * x + (1 - flag) * y
private def selectRotation (flag : F) (a c : Quat) : Quat :=
  ⟨choose flag a.x c.x, choose flag a.y c.y, choose flag a.z c.z, choose flag a.w c.w⟩

private def normalized (q : Quat) : Quat :=
  let d := max epsilon (Number.length q.x [q.y, q.z, q.w])
  ⟨q.x / d, q.y / d, q.z / d, q.w / d⟩

-- DP121 has sin, cos and sqrt, but no atan2. For x ≥ 0, two half-angle
-- reductions bound |u| by √2−1. The first omitted term in 4 atan(u) is < 1.2e−8.
private def inclination (y x : F) : Calc F := do
  let h : F ← y / max epsilon (Number.length y [x] + x)
  let u : F ← h / (1 + Number.sqrt (1 + sq h))
  let series ← ([3, 5, 7, 9, 11, 13, 15, 17].foldr
    (fun n rest => 1 / (n : F) - sq u * rest) 0 : F)
  let angle : F ← 4 * u * (1 - sq u * series)
  return angle

-- Choose the larger half-angle component before normalizing. This avoids
-- cancellation both near the forward direction and through a 180° turn.
private def yaw (x z : F) : Calc (F × Quat) := do
  let r : F ← Number.length x [z]
  let h : F ← r + Number.abs z
  let d ← (max epsilon (Number.length x [h]) : F)
  let back : F ← positive (-z)
  let sin : F ← choose back (sign x * h) x / d
  let cos : F ← choose (positive r) (choose back (Number.abs x) h / d) 1
  return (r, ⟨0, sin, 0, cos⟩)

-- Vanilla sin/cos sample a 65536-entry table. Query the centre of a positive
-- bin, then rotate by the small residual so tiny angular velocities accumulate.
private def sincos (angle : F) : Calc (F × F) := do
  let k : F ← Number.round (Number.abs angle * scale)
  let sample : F ← (k + 0.5) / scale
  let residual : F ← Number.abs angle - k / scale
  let sin : F ← sign angle * (Number.sin sample + residual * Number.cos sample)
  let cos : F ← Number.cos sample - residual * Number.sin sample
  return (sin, cos)
where
  scale : F := 10430.378350470453

private def scanFrame (horizontal : Quat) : Quat :=
  selectRotation (positive (b "mode" - 1)) preferred
    (selectRotation (positive (b "mode")) orientation horizontal)

-- Recompute these spans twice, first from the previous footholds then from the
-- new terrain contacts. A missing candidate already contains the leg's rest point.
private def stance (n : Nat) : Batch Unit := batch "physics" do
  let foot (i : Nat) := V3.readAt "legs" i "g"
  let legs := List.range n
  ((foot 0 - foot (n - 2)) + (foot 1 - foot (n - 1))).output "long"
  ((List.range (n / 2)).foldl
    (fun sum i => sum + (foot (2 * i + 1) - foot (2 * i))) (⟨0, 0, 0⟩ : V3)).output "side"
  let contacts ← publish "contacts" (Number.add 0 (legs.map fun i => fieldAt "legs" i "contact"))
  output "fraction" (contacts / (n : F))
  output "blocked" (Number.maximum 0 (legs.map fun i =>
    fieldAt "legs" i "uncomfortable" * (1 - fieldAt "legs" i "moving")))

private def slope (basis : Quat) (v : V3) (previous : F) : Calc F := do
  let angle ← inclination (-(basis.up.dot v)) (Number.length (basis.right.dot v) [basis.forward.dot v])
  let smoothed : F ← angle * 0.7 + previous * 0.3
  return smoothed

private def preferredFrame : Batch Formulas := batch "attitude" do
  let basis : Quat ← scanFrame ⟨0, 0, 0, 1⟩
  let aim : V3 ← basis.conj.rotate orientation.forward
  let (horizontal, turn) ← yaw aim.x aim.z
  let heading : Quat ← selectRotation (positive (horizontal - 0.0001)) (basis.mul turn) orientation
  let pitch ← slope basis (vec "long") (b "pitch")
  let roll ← slope basis (vec "side") (b "roll")
  let (sp, cp) ← sincos (pitch * 0.5)
  let (sr, cr) ← sincos (roll * 0.5)
  let tilt : Quat ← Quat.mk (sp * cr) (-sp * sr) (cp * sr) (cp * cr)
  let rotation : Quat ← heading.mul tilt
  return (normalized rotation).formulas "p" ++ [("pitch", pitch), ("roll", roll)]

@[mcfunction] private def updatePreferred : Prog solveGrade Unit := do
  let n ← Data.get state (some (.key "count"))
  if n == 8 then (stance 8).emit "oct" else (stance 6).emit "hex"
  preferredFrame.emit
  emit "body" preferredFrame.result
  emit "physics" (preferred.up.formulas "up")

private def integrateRotation : Batch Quat := batch "rotation" do
  let angle : F ← length omega
  let (sin, cos) ← sincos (0.5 * angle)
  let v : V3 ← omega.scale (sin / max motionThreshold angle)
  let delta : Quat ← Quat.mk v.x v.y v.z cos
  let integrated : Quat ← delta.mul orientation
  return integrated

private def saveRotation := (normalized integrateRotation.result).formulas "q"

private def horizontalYaw : Batch Quat := batch "heading" do
  let (_, turn) ← yaw orientation.forward.x orientation.forward.z
  return turn

private def saveScan := batch "body" do
  let frame ← (scanFrame horizontalYaw.result).publish "s"
  frame.up.output "u"

private def posture : Formulas :=
  let speed := (0.15 + 0.25 * b "run") * b "scale"
  -- Falling can be much faster than the intended stride. Keep the posture
  -- within the configured scan length even during an extended free fall.
  let blend := choose (b "rotating") 1 (min 1 (length vel / speed))
  [("height", (1.1 + 0.5 * b "run" * blend) * b "scale"),
   ("radius", (0.25 + 0.55 * blend) * b "scale")]

-- Project into the scan plane with the centre of mass at the origin. The mean
-- support height uses planted tips, while spring height uses grounded targets.
private def contactFrame (n : Nat) : Batch Unit :=
  let legs := List.range n
  let sum (f : Nat → V3) := legs.foldl (fun acc i => acc + f i) (⟨0, 0, 0⟩ : V3)
  let tip (i : Nat) := V3.readAt "legs" i
  let feet := sum fun i => (tip i).scale (fieldAt "legs" i "contact")
  let goals := sum fun i => (V3.readAt "legs" i "t").scale (fieldAt "legs" i "grounded")
  batch "physics" do
    (((sum tip).scale (1 / (n : F)) + pos).scale 0.5 + scanUp.scale 0.01).output "mass"
    (feet.scale (1 / max 1 (t "contacts"))).output "feet"
    let targets ← publish "targets" (Number.add 0 (legs.map fun i => fieldAt "legs" i "grounded"))
    (goals.scale (1 / max 1 targets)).output "goals"
    scan.right.output "right"
    scan.forward.output "forward"

private def project (i : Nat) : Formulas :=
  let d := V3.readAt "legs" i - vec "mass"
  [("bx", d.dot (vec "right")), ("bz", d.dot (vec "forward"))]

private def firstPoint : Formulas :=
  [("started", 1), ("firstx", t "bx"), ("firstz", t "bz"),
   ("ax", t "bx"), ("az", t "bz"), ("closestx", t "bx"), ("closestz", t "bz"),
   ("best", sq (t "bx") + sq (t "bz")), ("crossings", 0)]

-- Crossings of the negative X half-line use a half-open Z interval. Multiplying
-- the determinant by dz avoids dividing by a horizontal edge. The distance
-- comparison is strict, so ties preserve the first point in polygon order.
private def edge : Batch Unit := batch "physics" do
  let dx : F ← nextX - x
  let dz : F ← nextZ - z
  let crosses : F ← Number.abs (positive z - positive nextZ)
  let left : F ← positive ((nextX * z - nextZ * x) * dz)
  output "crossings" (t "crossings" + crosses * left)
  let along : F ← clamp (-(x * dx + z * dz) / max epsilon (sq dx + sq dz)) 0 1
  let nearX : F ← x + dx * along
  let nearZ : F ← z + dz * along
  let distance : F ← sq nearX + sq nearZ
  let nearer : F ← positive (t "best" - distance)
  output "closestx" (choose nearer nearX (t "closestx"))
  output "closestz" (choose nearer nearZ (t "closestz"))
  output "best" (min distance (t "best"))
  output "ax" nextX
  output "az" nextZ
where
  x := t "ax"
  z := t "az"
  nextX := t "bx"
  nextZ := t "bz"

private def closeEdge : Formulas := [("bx", t "firstx"), ("bz", t "firstz")]

private def support : Batch Unit := batch "physics" do
  let height : F ← scanUp.dot (vec "mass" - vec "feet")
  let nearest : V3 ← (vec "right").scale (t "closestx") + (vec "forward").scale (t "closestz")
  let stable ← publish "stable" (positive (t "contacts" - 2) * (t "crossings" % 2))
  let lever ← (scanUp.scale height - nearest.scale (1 - stable)).publish "lever"
  (scanUp.scale stable + lever.scale ((1 - stable) / max epsilon (length lever))).output "normal"

private def scratch (key : String) : Nbt.Query := (Nbt.Path.key "physics").field key

@[mcfunction] private def addVertex : Prog solveGrade Unit := do
  let started ← Data.get state (some (scratch "started"))
  if started == 0 then emit "physics" firstPoint "first" else edge.emit "edge"

private def polygon (n : Nat) : Prog solveGrade Unit :=
  let (left, right) := (List.range n).partition (fun i => i % 2 == 0)
  (left ++ right.reverse).foldr (fun i rest => do
    let leg : Nbt.Query := (Nbt.Path.key "legs").at (.static (Int32.ofNat i))
    let contact ← Data.get state (some (leg.field "contact"))
    if contact > 0 then
      emit "physics" (project i) s!"leg{i}"
      addVertex.call
    rest) ((Prog.pure Val.unit).weaken)

@[mcfunction] private def contactPolygon : Prog solveGrade Unit := do
  let count ← Data.get state (some (.key "count"))
  if count == 8 then
    (contactFrame 8).emit "oct"
    polygon 8
  else
    (contactFrame 6).emit "hex"
    polygon 6
  emit "physics" closeEdge "close"
  edge.emit "edge"
  support.emit

-- Quantize segment endpoints together. A zero or tiny velocity cannot acquire
-- an extra step across a voxel face from independent flooring of its offset.
private def ray (origin offset : V3) : Batch Unit := batch "physics" do
  let coordinate (x : F) := Number.round (x * 4096)
  let fixed (v : V3) : V3 := ⟨coordinate v.x, coordinate v.y, coordinate v.z⟩
  let start ← (fixed origin).publish "ray"
  (fixed (origin + offset) - start).output "dir"

private def heightRay := ray (pos + vel) (up.scale (-(b "height" + 0.25 * b "scale")))
private def collisionRay :=
  let movement := scanUp.scale (scanUp.dot vel)
  ray (pos - movement) movement
private def groundRay := ray pos (scanUp.scale (-0.001))

@[mcfunction] private def castRay : Prog simGrade Unit := do
  let x ← Data.get state (some (scratch "rayx"))
  let y ← Data.get state (some (scratch "rayy"))
  let z ← Data.get state (some (scratch "rayz"))
  let dx ← Data.get state (some (scratch "dirx"))
  let dy ← Data.get state (some (scratch "diry"))
  let dz ← Data.get state (some (scratch "dirz"))
  if dx == 0 && dy == 0 && dz == 0 then
    Terrain.hit.write 0 (I32.lit 0)
  else
    Terrain.cast.call x y z dx dy dz

private def storeScore (path : Nbt.Query) (value : Score.Table .mutable 1) (factor : Float := 1) :=
  Execute.forEach [.storeResult (.nbt state path .float (.decimal factor))] (value.read 0)

private def readPoint := show Prog _ Unit from do
  storeScore (scratch "hitx") Terrain.hx (1 / 4096)
  storeScore (scratch "hity") Terrain.hy (1 / 4096)
  storeScore (scratch "hitz") Terrain.hz (1 / 4096)

-- The higher of the look-ahead hit and the mean target sets the spring rest
-- position. A missing sample contributes no height, even with inverted gravity.
private def heightError : Batch Unit := batch "physics" do
  let goals : F ← positive (t "targets")
  let hit : F ← t "sampled"
  let feetHeight : F ← up.dot (vec "goals" - pos)
  let hitHeight : F ← up.dot (vec "hit" - pos)
  let level : F ← choose hit (choose goals (max feetHeight hitHeight) hitHeight) feetHeight
  output "error" (max goals hit * 0.25 * (level + b "height") * up.dot (vec "normal"))

@[mcfunction] private def springTarget : Prog simGrade Unit := do
  heightRay.emit "height"
  castRay.call
  storeScore (scratch "sampled") Terrain.hit
  let hit ← Terrain.hit.read 0
  if hit > 0 then readPoint
  heightError.emit "height_error"

-- The spring acts along the support axis. Grip can pull toward the surface
-- and independently oppose the tangential component of gravity.
private def forces : Batch V3 := batch "forces" do
  let limit : F ← 0.32 * fraction
  let grip : F ← limit * b "grip"
  let into : F ← gravity.dot n
  let spring : F ← clamp (t "error" - vel.dot n) (-limit) limit
  let pull : F ← (1 - positive (-into)) * min 0 spring - max 0 into
  let push : F ← max 0 (spring - into * fraction) + clamp pull (-grip) 0
  let traction : V3 ← n.scale into - gravity
  let opposing : V3 ← traction.scale (min 1 (grip / max epsilon (length traction)))
  let reaction : V3 ← n.scale push + opposing
  let accelerated : V3 ← vel + gravity + reaction
  return accelerated
where
  gravity : V3 := ⟨0, -0.08, 0⟩
  n := vec "normal"
  fraction := t "fraction"

private def motion : Batch Unit :=
  let v := forces.result
  let impactDrag := 1 - 0.5 * b "onground"
  let legDrag := 1 - 0.2 * t "fraction"
  let drag := impactDrag * choose (b "walking") 1 legDrag
  -- The normalized toppling axis times the overhang reduces to lever × down.
  let lever := vec "lever"
  let overhang := positive (sq lever.x + sq lever.z - epsilon)
  let torque : V3 := ⟨lever.z, 0, -lever.x⟩
  let angular := omega + torque.scale (0.02 * (1 - t "stable") * overhang)
  batch "body" do
    output "stable" (t "stable")
    output "fraction" (t "fraction")
    let velocity ← ((v.scale drag + up.scale ((1 - drag) * v.dot up)).scale 0.98).publish "v"
    (angular.scale (legDrag * impactDrag)).output "a"
    (pos + velocity).output

private def bounce : Formulas :=
  let normal := vec "face"
  let point := vec "hit"
  [("onground", 1), ("hit", positive (length (point - pos) - 0.1568))] ++
    (vel - normal.scale (1.5 * min 0 (vel.dot normal))).formulas "v" ++ point.formulas

@[mcfunction] private def collide : Prog simGrade Unit := do
  collisionRay.emit "collision"
  castRay.call
  let hit ← Terrain.hit.read 0
  if hit > 0 then
    readPoint
    storeScore (scratch "facex") Terrain.nx
    storeScore (scratch "facey") Terrain.ny
    storeScore (scratch "facez") Terrain.nz
    emit "body" bounce "bounce"
  else
    groundRay.emit "ground"
    castRay.call
    storeScore ((Nbt.Path.key "body").field "onground") Terrain.hit
    (Data.modify state ((Nbt.Path.key "body").field "hit") .set (.ofNbt (nbt% 0f))).ignore

/-- Integrate this tick and publish the scan frame and posture for all legs. -/
@[mcfunction] public def step : Prog simGrade Unit := do
  (Data.modify state (.key "physics") .set (.ofNbt (nbt% {
    started: 0f, stable: 0f, leverx: 0f, levery: 0f, leverz: 0f, error: 0f,
    normalx: 0f, normaly: 0f, normalz: 0f, hitx: 0f, hity: 0f, hitz: 0f
  }))).ignore
  updatePreferred.call
  integrateRotation.emit
  emit "body" saveRotation
  horizontalYaw.emit
  saveScan.emit
  let count ← Data.get state (some (scratch "contacts"))
  if count > 0 then
    contactPolygon.call
    emit "body" posture
    springTarget.call
  forces.emit
  motion.emit
  collide.call
  emit "body" posture

private def moveTowards (v delta : V3) (limit : F) : V3 :=
  v + delta.scale (min 1 (limit / max epsilon (length delta)))

private def steerLinear : Batch Formulas := batch "steering" do
  let intent : V3 ← request - up.scale (request.dot up)
  let factor : F ← choose (t "blocked") (0.6 * b "run") 1
  let target : V3 ← (intent + up.scale (vel.dot up)).scale factor
  let change : V3 ← target - vel
  let next : V3 ← moveTowards vel change (0.0375 * b "scale")
  let motion : V3 ← next - up.scale (next.dot up)
  let speedSq : F ← choose (t "blocked") (intent.dot intent) (motion.dot motion)
  return next.formulas "v" ++ [("walking", positive (speedSq - motionThreshold))]
where
  request := V3.read "body" "w"

-- The local forward vector directly gives YXZ yaw and pitch. Roll is zero,
-- pitch has ten degrees of leeway, and an uncomfortable stance locks yaw.
private def facing : Calc Quat := do
  let face : V3 ← preferred.conj.rotate (V3.read "body" "f")
  let (horizontal, heading) ← yaw face.x face.z
  let turn : Quat ← selectRotation (t "blocked") ⟨0, 0, 0, 1⟩ heading
  let elevation ← inclination (-face.y) horizontal
  let (sin, cos) ← sincos (clamp elevation (-0.1745329252) 0.1745329252 * 0.5)
  let aim : Quat ← turn.mul ⟨sin, 0, 0, cos⟩
  let target : Quat ← preferred.mul aim
  let difference : Quat ← target.mul orientation.conj
  return difference

-- Shortest-arc slerp followed by a world-space axis-angle difference is the
-- logarithm of target * inverse(current), scaled by the interpolation fraction.
private def steerAngular : Batch Formulas := batch "turning" do
  let difference ← facing
  let axis : V3 ← V3.mk difference.x difference.y difference.z
  let sine : F ← length axis
  let halfAngle ← inclination sine (Number.abs difference.w)
  let factor : F ← 1.4 * sign difference.w * halfAngle / max epsilon sine
  let acceleration : F ← (0.0375 + 0.025 * b "run") * t "fraction"
  let desired : V3 ← axis.scale factor
  let change : V3 ← desired - omega
  let spin : V3 ← moveTowards omega change acceleration
  return spin.formulas "a" ++ [("rotating", positive (desired.dot desired - 0.000001))]

/-- Consume walk and facing inputs after the legs finish. Store velocities for the next tick. -/
@[mcfunction] public def steer : Prog simGrade Unit := do
  updatePreferred.call
  steerLinear.emit
  emit "body" steerLinear.result "steer"
  steerAngular.emit
  (emit "body" steerAngular.result "steer").weaken (h := simGrade)

public def register : Builder Unit := do
  for (count, label) in [(6, "hex"), (8, "oct")] do
    (stance count).register label
    (contactFrame count).register label
  Math.register "physics" (preferred.up.formulas "up")
  support.register
  preferredFrame.register
  integrateRotation.register
  horizontalYaw.register
  heightError.register "height_error"
  forces.register
  steerLinear.register
  steerAngular.register
  Math.register "body" (preferredFrame.result ++ saveRotation ++ posture)
  saveScan.register
  motion.register
  for i in List.range 8 do Math.register "physics" (project i) s!"leg{i}"
  Math.register "physics" firstPoint "first"
  edge.register "edge"
  Math.register "physics" closeEdge "close"
  heightRay.register "height"
  collisionRay.register "collision"
  groundRay.register "ground"
  Math.register "body" bounce "bounce"
  Math.register "body" (steerLinear.result ++ steerAngular.result) "steer"

end Spider.Body
