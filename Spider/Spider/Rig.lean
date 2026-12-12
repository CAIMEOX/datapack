module

public import Spider.Math
public meta import Spider.Math

namespace Spider.Rig

open Oria Oria.Std Oria.Std.Command.Arg Spider.Math

/-- Row coordinates before mirroring and the length of a full link. -/
structure Row where
  restX : Float
  restZ : Float
  rootZ : Float
  length : Float

public inductive Plan where
  | hex
  | oct
  deriving DecidableEq

public def Plan.count : Plan → Nat
  | .hex => 6
  | .oct => 8

public inductive Style where
  | robot
  | bare
  deriving DecidableEq

private def Plan.rows (plan : Plan) (style : Style) : Vector Row (plan.count / 2) :=
  match plan, style with
  | .hex, .robot => #v[⟨1.3,1.3,0.2,0.77⟩, ⟨1.56,-0.1,0,0.77⟩, ⟨1.43,-1.6,-0.2,0.91⟩]
  | .oct, .robot => #v[⟨1.3,1.3,0.3,0.77⟩, ⟨1.56,0.5,0.1,0.70⟩,
                       ⟨1.56,-0.7,0.1,0.77⟩, ⟨1.43,-1.6,-0.3,0.91⟩]
  | .hex, .bare => #v[⟨1.0,1.1,0.1,1.1⟩, ⟨1.3,-0.3,0,1.1⟩, ⟨1.2,-2.0,-0.1,1.6⟩]
  | .oct, .bare => #v[⟨1.0,1.6,0.1,1.1⟩, ⟨1.3,0.4,0,1.0⟩,
                      ⟨1.3,-0.9,-0.1,1.1⟩, ⟨1.1,-2.5,-0.2,1.6⟩]

-- Even and odd indices are left and right. Adjacent rows alternate the lead side.
public def lead (index : Nat) : Bool := index / 2 % 2 == index % 2

public def Plan.order (plan : Plan) : List Nat :=
  let (first, second) := (List.range plan.count).partition lead
  first ++ second

private structure Leg where
  ax : Float32
  ay : Float32
  az : Float32
  rx : Float32
  rz : Float32
  ox : Float32
  oy : Float32
  oz : Float32
  ow : Float32
  s : Float32
  x : Float32 := 0
  y : Float32 := 0
  z : Float32 := 0
  tx : Float32 := 0
  ty : Float32 := 0
  tz : Float32 := 0
  bx : Float32 := 0
  «by» : Float32 := 0
  bz : Float32 := 0
  gx : Float32 := 0
  gy : Float32 := 0
  gz : Float32 := 0
  valid : Float32 := 0
  grounded : Float32 := 0
  contact : Float32 := 0
  touching : Float32 := 0
  disabled : Float32 := 0
  moving : Float32 := 0
  uncomfortable : Float32 := 0
  progress : Float32 := 0
  started : Float32 := 0
  stopped : Float32 := 0
  deriving Nbt.Repr

private def makeLeg (style : Style) (scale sign : Float) (row : Row) : Leg :=
  let (rootX, rootY, hip) : Float × Float × Float := match style with
    | .robot => (0.2, -0.35, 0.6981317007977318) -- 40°
    | .bare => (0, 0, -0.3490658503988659) -- -20°
  let dx := sign * (row.restX - rootX)
  let dz := row.restZ - row.rootZ
  let yaw := Float.atan2 dx dz / 2
  let pitch := (Float.atan2 rootY (Float.sqrt (dx * dx + dz * dz)) + hip) / 2
  let scaled (value : Float) := (value * scale).toFloat32
  { ax := scaled (sign * rootX), ay := scaled rootY, az := scaled row.rootZ,
    rx := scaled (sign * row.restX), rz := scaled row.restZ,
    ox := (yaw.cos * pitch.sin).toFloat32, oy := (yaw.sin * pitch.cos).toFloat32,
    oz := (-yaw.sin * pitch.sin).toFloat32, ow := (yaw.cos * pitch.cos).toFloat32,
    s := scaled row.length }

private structure Dimensions where
  bare : Float32
  scale : Float32
  y : Float32
  height : Float32
  radius : Float32
  x : Float32 := 0.5
  z : Float32 := 0.5
  deriving Nbt.Repr

private def initialPose : Style → Nbt.Value .compound
  | .robot => nbt% {x: 0f, y: 0f, t: 0f, a: -0.035f, b: 0.035f, c: 0.035f}
  | .bare => nbt% {x: 0f, y: 0f, t: 0f, a: 0.035f, b: 0.035f, c: 0f}

public def setup (plan : Plan) (scale : Float) (style : Style) := show Prog _ Unit from do
  let legs := (plan.rows style).toList.flatMap fun row =>
    [makeLeg style scale 1 row, makeLeg style scale (-1) row]
  let pose := initialPose style
  (Data.modify state (.key "legs") .set (.ofNbt legs)).ignore
  (Data.modify state (.key "poses") .set (.ofNbt (List.replicate plan.count pose))).ignore
  (Data.modify state (.key "count") .set (.ofNbt (Int32.ofNat plan.count))).ignore
  let h := (scale * 1.1).toFloat32
  let dimensions : Dimensions := {
    bare := if style == .bare then 1 else 0
    scale := scale.toFloat32, y := h, height := h, radius := (scale * 0.25).toFloat32 }
  (Data.modify state (.key "body") .merge (.ofNbt dimensions)).ignore

end Spider.Rig
