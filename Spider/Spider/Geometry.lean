module

public import Spider.Math
public meta import Spider.Math

/-!
Oria's coordinate arguments describe command positions. The solver and renderer need
vectors and unit quaternion products whose components are float provider expressions.
Local axes and quaternion order follow JOML, with the leg extending along positive Z.
-/

namespace Spider

open Spider.Math
open Oria.NumberProvider.Calc (Shareable)
open scoped Oria.NumberProvider.Calc

public structure V3 where
  x : F
  y : F
  z : F

namespace V3

public def read (group : String) (prefixName : String := "") : V3 :=
  ⟨field group (prefixName ++ "x"), field group (prefixName ++ "y"),
   field group (prefixName ++ "z")⟩

public def readAt (group : String) (index : Nat) (prefixName : String := "") : V3 :=
  ⟨fieldAt group index (prefixName ++ "x"), fieldAt group index (prefixName ++ "y"),
   fieldAt group index (prefixName ++ "z")⟩

public def formulas (v : V3) (prefixName : String := "") : Formulas :=
  [(prefixName ++ "x", v.x), (prefixName ++ "y", v.y), (prefixName ++ "z", v.z)]

public instance : Add V3 := ⟨fun a b => ⟨a.x + b.x, a.y + b.y, a.z + b.z⟩⟩
public instance : Sub V3 := ⟨fun a b => ⟨a.x - b.x, a.y - b.y, a.z - b.z⟩⟩

public def scale (a : V3) (s : F) : V3 := ⟨a.x * s, a.y * s, a.z * s⟩

public def dot (a b : V3) : F := a.x * b.x + a.y * b.y + a.z * b.z

public instance {key : Type} : Shareable .float Empty key V3 where
  share v := do
    return ⟨← v.x, ← v.y, ← v.z⟩

public def output (v : V3) (key : String := "") : Calc Unit := do
  for (name, expr) in v.formulas key do Math.output name expr

public def publish (v : V3) (key : String) : Calc V3 := do
  return ⟨← Math.publish (key ++ "x") v.x, ← Math.publish (key ++ "y") v.y,
    ← Math.publish (key ++ "z") v.z⟩

end V3

public structure Quat where
  x : F
  y : F
  z : F
  w : F

namespace Quat

public def read (group : String) (prefixName : String := "") : Quat :=
  ⟨field group (prefixName ++ "x"), field group (prefixName ++ "y"),
   field group (prefixName ++ "z"), field group (prefixName ++ "w")⟩

public def readAt (group : String) (index : Nat) (prefixName : String := "") : Quat :=
  ⟨fieldAt group index (prefixName ++ "x"), fieldAt group index (prefixName ++ "y"),
   fieldAt group index (prefixName ++ "z"), fieldAt group index (prefixName ++ "w")⟩

public def formulas (q : Quat) (prefixName : String := "") : Formulas :=
  [(prefixName ++ "x", q.x), (prefixName ++ "y", q.y),
   (prefixName ++ "z", q.z), (prefixName ++ "w", q.w)]

public def mul (a b : Quat) : Quat :=
  ⟨a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
   a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
   a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
   a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z⟩

public def conj (q : Quat) : Quat := ⟨-q.x, -q.y, -q.z, q.w⟩

public def right (q : Quat) : V3 :=
  ⟨1 - 2 * (sq q.y + sq q.z), 2 * (q.x * q.y + q.w * q.z), 2 * (q.x * q.z - q.w * q.y)⟩

public def up (q : Quat) : V3 :=
  ⟨2 * (q.x * q.y - q.w * q.z), 1 - 2 * (sq q.x + sq q.z), 2 * (q.y * q.z + q.w * q.x)⟩

public def forward (q : Quat) : V3 :=
  ⟨2 * (q.x * q.z + q.w * q.y), 2 * (q.y * q.z - q.w * q.x), 1 - 2 * (sq q.x + sq q.y)⟩

public def rotate (q : Quat) (p : V3) : V3 :=
  q.right.scale p.x + q.up.scale p.y + q.forward.scale p.z

public instance {key : Type} : Shareable .float Empty key Quat where
  share q := do
    return ⟨← q.x, ← q.y, ← q.z, ← q.w⟩

public def publish (q : Quat) (key : String) : Calc Quat := do
  return ⟨← Math.publish (key ++ "x") q.x, ← Math.publish (key ++ "y") q.y,
    ← Math.publish (key ++ "z") q.z, ← Math.publish (key ++ "w") q.w⟩

end Quat

end Spider
