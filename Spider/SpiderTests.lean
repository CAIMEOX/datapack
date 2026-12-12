module

public import Spider.Terrain
import Spider.Geometry
meta import Spider.Terrain

namespace SpiderTests
open Oria Oria.Datapack Spider

section
open Spider.Math
open Oria.NumberProvider.Calc (Shareable)
open scoped Oria.NumberProvider.Calc

example (v : V3) (q : Quat) :
    (do
      let r : Quat ← q.conj
      let p : V3 ← r.rotate v
      return p.dot p : Calc F) =
    (Shareable.share q.conj >>= fun r =>
      Shareable.share (r.rotate v) >>= fun p => pure (p.dot p)) := rfl

example (xs : List V3) :
    (do
      xs.mapM fun col => do
        let y : V3 ← col.scale col.x
        return y + y : Calc (List V3)) =
    xs.mapM (fun col => Shareable.share (col.scale col.x) >>= fun y => pure (y + y)) := rfl

end

private def ray := Score.table "input" #v[0, 0, 0, 0, 0, 0]

@[mcfunction] private def query : Prog Math.simGrade Unit := do
  let x ← ray.read 0
  let y ← ray.read 1
  let z ← ray.read 2
  let dx ← ray.read 3
  let dy ← ray.read 4
  let dz ← ray.read 5
  Terrain.cast.call x y z dx dy dz

/-- Test the production raycast with the native level clipper as the oracle. -/
@[datapack_spec] public def terrain : Spec := build {ns := "spider"} do
  Terrain.register
  score ray
  entry "query" query.ref

end SpiderTests
