module

public import Spider.Geometry
public import Spider.Terrain
public meta import Spider.Geometry
public meta import Spider.Terrain

/-!
The scan starts above the predicted foot and follows the current support frame.
A failed centre test expands to the eight neighbouring grid margins. Each ray
origin is relative to the integer anchor, so distant worlds retain sub-block detail.
-/

namespace Spider.Contact

open Oria Oria.Std Oria.Std.Command.Arg Oria.Datapack Spider.Math

set_option maxHeartbeats 4000000

private def closest := Score.scalar "foot/closest" 0
private def selected := Score.table "foot/selected" #v[0,0,0]
private def obstacle := Score.scalar "foot/obstacle" 0
public def extraRays := Score.scalar "foot/extra" 0

public def read (name : String) :=
  Data.getScaled state ((Nbt.Path.key "trace").field name) 4096.0

private def store (key : String) (p : Prog ⟨Req.none, Eff.scoreboardRead⟩ Int32) :=
  Execute.forEach [.storeResult (.nbt state ((Nbt.Path.key "trace").field key)
    .float (.decimal 0.000244140625))] p

private def square (n : Val Int32) := n * n

private def publish := show Prog _ Unit from do
  store "hx" (selected.read 0)
  store "hy" (selected.read 1)
  store "hz" (selected.read 2)

private def record (x y z : Val Int32) := show Prog _ Unit from do
  selected.write 0 x
  selected.write 1 y
  selected.write 2 z

-- Distances are in 1/4096 block units. Differences are bounded by the local
-- scan length and the neighbouring margins for both supported sizes.
@[mcfunction]
private def candidate (x y z dx dy dz px py pz : Val Int32) : Prog simGrade Unit := do
  -- Leave room for every remaining primary cast, foot sweep and render pass.
  if (← Terrain.cost.read 0) >= 16000 then return Val.unit
  let best ← closest.read 0
  if dx == 0 && dz == 0 && square (x - px) + square (z - pz) >= best then
    return Val.unit
  let count ← extraRays.read 0
  extraRays.write 0 (count + 1)
  Terrain.cast.call x y z dx dy dz
  if (← Terrain.hit.read 0) == 1 then
    let hx ← Terrain.hx.read 0
    let hy ← Terrain.hy.read 0
    let hz ← Terrain.hz.read 0
    let cost := square (hx - px) + square (hy - py) + square (hz - pz)
    if cost < best then
      closest.write 0 cost
      record hx hy hz

@[mcfunction]
private def alternatives (x y z dx dy dz : Val Int32) : Prog simGrade Int32 := do
  let px ← read "lx"
  let ly ← read "ly"
  let pz ← read "lz"
  let fx ← Data.get state (some ((Nbt.Path.key "trace").field "fx"))
  let fy ← Data.get state (some ((Nbt.Path.key "trace").field "fy"))
  let fz ← Data.get state (some ((Nbt.Path.key "trace").field "fz"))
  let bias ← Data.getScaled state ((Nbt.Path.key "body").field "scale") 2048.0
  obstacle.write 0 (I32.lit 0)
  Execute.forEach [.unless (.block (.relative (.dynamic fx) (.dynamic fy) (.dynamic fz))
      {id := .tag "spider:ray/passable"})] do
    obstacle.write 0 bias
  let py := ly + (← obstacle.read 0)
  let left ← x / 4096
  let right ← (-x) / 4096
  let back ← z / 4096
  let front ← (-z) / 4096
  let x0 := left * 4096 - 512
  let x1 := -right * 4096 + 512
  let z0 := back * 4096 - 512
  let z1 := -front * 4096 + 512
  closest.write 0 (I32.lit 2147483647)
  let center ← Terrain.hit.read 0
  let cx ← Terrain.hx.read 0
  let cy ← Terrain.hy.read 0
  let cz ← Terrain.hz.read 0
  candidate.call x0 y z0 dx dy dz px py pz
  candidate.call x0 y z dx dy dz px py pz
  candidate.call x0 y z1 dx dy dz px py pz
  candidate.call x y z0 dx dy dz px py pz
  if center == 1 then
    let cost := square (cx - px) + square (cy - py) + square (cz - pz)
    if cost < (← closest.read 0) then
      closest.write 0 cost
      record cx cy cz
  candidate.call x y z1 dx dy dz px py pz
  candidate.call x1 y z0 dx dy dz px py pz
  candidate.call x1 y z dx dy dz px py pz
  candidate.call x1 y z1 dx dy dz px py pz
  if (← closest.read 0) == 2147483647 then return 0
  publish
  return 1

/-- 0 is a miss, 1 a neighbourhood result, 2 a centre hit within the height window. -/
@[mcfunction]
public def scan : Prog simGrade Int32 := do
  let x ← read "sx"
  let y ← read "sy"
  let z ← read "sz"
  let dx ← read "dx"
  let dy ← read "dy"
  let dz ← read "dz"
  Terrain.cast.call x y z dx dy dz
  if (← Terrain.hit.read 0) == 1 then
    let height ← Terrain.hy.read 0
    let expected ← read "ly"
    if height >= expected - 983 && height <= expected + 6144 then
      store "hx" (Terrain.hx.read 0)
      store "hy" (Terrain.hy.read 0)
      store "hz" (Terrain.hz.read 0)
      return 2
  alternatives.call x y z dx dy dz

/-- Sweep back along the support axis, allowing 1/1024 block for contact rounding. -/
@[mcfunction]
public def sweep : Prog simGrade Int32 := do
  let x ← Data.getScaled state ((Nbt.Path.key "leg").field "x") 4096.0
  let y ← Data.getScaled state ((Nbt.Path.key "leg").field "y") 4096.0
  let z ← Data.getScaled state ((Nbt.Path.key "leg").field "z") 4096.0
  let ux ← Data.getScaled state ((Nbt.Path.key "body").field "ux") 4096.0
  let uy ← Data.getScaled state ((Nbt.Path.key "body").field "uy") 4096.0
  let uz ← Data.getScaled state ((Nbt.Path.key "body").field "uz") 4096.0
  let ex ← (ux + 512) / 1024
  let ey ← (uy + 512) / 1024
  let ez ← (uz + 512) / 1024
  Terrain.cast.call (x + ux) (y + uy) (z + uz) (-ux - ex) (-uy - ey) (-uz - ez)
  if (← Terrain.hit.read 0) == 0 then return 0
  store "hx" (Terrain.hx.read 0)
  store "hy" (Terrain.hy.read 0)
  store "hz" (Terrain.hz.read 0)
  return 1

public def register : Builder Unit := do
  score closest
  score selected
  score obstacle
  score extraRays

end Spider.Contact
