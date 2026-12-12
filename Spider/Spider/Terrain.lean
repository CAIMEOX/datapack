module

public import Spider.Math
public meta import Spider.Math
import Lean.Data.Json

/-!
Oria's native block predicates test IDs and properties. A foot also needs the
first point and face of a short segment against the individual collision boxes.
The shape data comes from the pinned server's empty collision context
(see scripts/CollisionShapes.java). A native number dispatcher selects
the shape at the execution position by block tag and state properties.
-/

namespace Spider.Terrain

open Oria Oria.Std Oria.Std.Command.Arg Oria.Datapack Spider.Math

set_option maxHeartbeats 6000000
set_option maxRecDepth 8000

@[expose] public def hit := Score.scalar "ray/hit" 0
@[expose] public def hx := Score.scalar "ray/hx" 0
@[expose] public def hy := Score.scalar "ray/hy" 0
@[expose] public def hz := Score.scalar "ray/hz" 0
@[expose] public def nx := Score.scalar "ray/nx" 0
@[expose] public def ny := Score.scalar "ray/ny" 0
@[expose] public def nz := Score.scalar "ray/nz" 0

/-- Estimate of terrain command cost since the caller last reset this score.
The gait can skip optional probes while leaving room for mandatory work. -/
@[expose] public def cost := Score.scalar "ray/cost" 0

private def origin := Score.table "ray/local" #v[0,0,0]
private def delta := Score.table "ray/delta" #v[0,0,0]
private def kind := Score.scalar "ray/kind" 0
private def vertical := Score.scalar "ray/vertical" 0
private def baseY := Score.scalar "ray/base" 0
private def best := Score.scalar "ray/best" 0
private def clipGrade : Grade :=
  ⟨Req.none, Eff.scoreboardRead ||| Eff.scoreboardWrite ||| Eff.failure⟩

-- Calibrated with the DP121 execution quota. Account for the visited cells
-- and the boxes actually processed by the narrow phase.
private def charge (n : Val Int32) := show Prog _ Unit from do
  cost.write 0 ((← cost.read 0) + n)

private def normal (a b c : Val Int32) := show Prog _ Unit from do
  nx.write 0 a
  ny.write 0 b
  nz.write 0 c

private def sign (a : Val Int32) := I32.max (I32.lit (-1)) (I32.min (I32.lit 1) a)
private def magnitude (a : Val Int32) := I32.max a (-a)

-- Time is a fraction of the entire segment in units of 1/32768. A stationary
-- coordinate belongs to one half-open interval, including on a stair seam.
private def enter (p d lo hi : Val Int32) : Prog .failure Int32 := do
  if d < 0 then return ← (hi - p) * 32768 / d
  if d > 0 then return ← (lo - p) * 32768 / d
  if p < lo || p >= hi then return 32769
  return (-2147483647)

private def leave (p d lo hi : Val Int32) : Prog .failure Int32 := do
  if d < 0 then return ← (lo - p) * 32768 / d
  if d > 0 then return ← (hi - p) * 32768 / d
  return 2147483647

-- A projected interval per axis gives the first contact even for slanted
-- sweeps over thin shapes. Ties keep the earliest box in the profile.
@[mcfunction]
private def clip (x0 y0 z0 x1 y1 z1 : Val Int32) : Prog clipGrade Unit := do
  let x ← origin.read 0
  let z ← origin.read 2
  if (← vertical.read 0) == 1 then
    if x < x0 || x >= x1 || z < z0 || z >= z1 then return Val.unit
    let y ← origin.read 1
    let floorY ← baseY.read 0
    if y <= floorY + y0 then return Val.unit
    let h := I32.min y (floorY + y1)
    if h >= (← hy.read 0) then
      hy.write 0 h
      hit.write 0 (I32.lit 1)
    return Val.unit
  let y ← origin.read 1
  let dx ← delta.read 0
  let dy ← delta.read 1
  let dz ← delta.read 2
  let a ← enter x dx x0 x1
  let b ← enter y dy y0 y1
  let c ← enter z dz z0 z1
  let t := I32.max (I32.lit 0) (I32.max a (I32.max b c))
  if t >= (← best.read 0) then return Val.unit
  if t >= (← leave x dx x0 x1) then return Val.unit
  if t >= (← leave y dy y0 y1) then return Val.unit
  if t >= (← leave z dz z0 z1) then return Val.unit
  best.write 0 t
  hit.write 0 (I32.lit 1)
  if t == a then normal (-sign dx) 0 0
  else if t == b then normal 0 (-sign dy) 0
  else if t == c then normal 0 0 (-sign dz)
  else if magnitude dy >= I32.max (magnitude dx) (magnitude dz) then normal 0 (-sign dy) 0
  else if magnitude dx >= magnitude dz then normal (-sign dx) 0 0
  else normal 0 0 (-sign dz)

private structure Box where
  x0 : Int
  y0 : Int
  z0 : Int
  x1 : Int
  y1 : Int
  z1 : Int
  deriving Lean.FromJson

private structure Part where
  state : List (String × String)
  index : Nat
  deriving Lean.FromJson

private structure Family where
  ids : List String
  parts : List Part
  deriving Lean.FromJson

private structure Face where
  index : Nat
  boxes : List Box
  deriving Lean.FromJson

private structure Catalog where
  passable : List String
  families : List Family
  shapes : Array (Array Box)
  faces : List Face
  deriving Lean.FromJson

private def bundled : Option Catalog :=
  ((Lean.Json.parse (include_str ".." / "assets" / "collision.json")).bind Lean.fromJson?).toOption

private def catalog := bundled.get (by native_decide)

private def tagName (f : Family) := "ray/family/" ++ (f.ids.head!.dropPrefix "minecraft:").toString

private def batches :=
  (catalog.families.zipIdx.splitBy (fun a b => a.2 / 8 == b.2 / 8)).zipIdx.map
    fun pair => (s!"ray/group/{pair.2}", pair.1.map Prod.fst)

private def dispatch (cases : List Lean.Json) :=
  Lean.Json.mkObj [("type", .str "minecraft:number_dispatcher"), ("cases", .arr cases.toArray)]

private def rule (test : Lean.Json) (value : Lean.Json) :=
  Lean.Json.mkObj [("condition", Lean.Json.mkObj [("type", .str "minecraft:location_check"),
    ("predicate", Lean.Json.mkObj [("block", test)])]), ("value", value)]

private def tagRule (name : String) := rule (Lean.Json.mkObj [("blocks", .str s!"#spider:{name}")])

-- A straight stair fills either half of Y and either half of X or Z.
-- Retain its shape index in the low bits for casts starting inside it.
private def stairs : List Part :=
  (catalog.families.filter (·.ids.contains "minecraft:stone_stairs")).flatMap Family.parts
    |>.filter (fun part => part.state.lookup "shape" == some "straight")

private def stairCode (index : Nat) : Nat := Id.run do
  let some p := stairs.find? (·.index == index) | return index
  let face := match p.state.lookup "facing" with
    | some "west" => 0 | some "east" => 1 | some "north" => 2 | _ => 3
  let up := if p.state.lookup "half" == some "top" then 4 else 0
  return (up + face + 1) * 1024 + index

-- Negative results carry two 13-bit heights for ordinary flat shapes
-- such as slabs, snow and farmland. Other shapes index the NBT table.
private def code (index : Nat) : Int :=
  match catalog.shapes[index]?.map Array.toList with
  | some [b] =>
    if index > 1 && b.x0 == 0 && b.z0 == 0 && b.x1 == 4096 && b.z1 == 4096 &&
        b.y0 >= 0 && b.y1 <= 4096 then
      -(8192 * b.y0 + b.y1)
    else index
  | _ => stairCode index

-- Group common state tests in the number provider. A staircase dispatches
-- on facing, half, then corner shape instead of enumerating forty states.
private def byState : Nat → List Part → Lean.Json
  | 0, parts => Lean.toJson (code ((parts.head?.map Part.index).getD 0))
  | depth + 1, parts =>
    dispatch <| (parts.groupByKey (·.state.head?)).toList.filterMap fun (key, rows) => do
      let some (k,v) := key | none
      let test := Lean.Json.mkObj [("state", Lean.Json.mkObj [(k, .str v)])]
      return rule test (byState depth (rows.map fun row => {row with state := row.state.tail}))

private def shapeIndex :=
  dispatch <| batches.map fun (name, families) => tagRule name <|
    dispatch <| families.map fun f =>
      tagRule (tagName f) (byState (f.parts.foldl (fun n p => max n p.state.length) 0) f.parts)

private def library : DataTarget := .storage "spider:collisions"
private def work : DataTarget := .storage "spider:ray"

private def geometry : Nbt.Value .list :=
  .list <| .ofArray <| catalog.shapes.map fun boxes =>
    Nbt.Value.list <| .ofArray <| boxes.map fun b =>
      Nbt.Value.intArray (#[b.x0,b.y0,b.z0,b.x1,b.y1,b.z1].map Int32.ofInt)

@[mcfunction] private def install :=
  (Data.modify library (.key "shapes") .set (.ofNbt geometry)).ignore

private def bound (i : Int32) := Data.get work (some ((Nbt.Path.key "box").at i))

private def fixed (i : Int) := I32.lit (Int32.ofInt i)

-- BlockGetter.clipWithInteractionOverride preserves the actual collision
-- point but may take its face from a nearer interaction shape (e.g. a hopper).
private def overrideFace (index : Val Int32) : Prog clipGrade Unit := do
  for entry in catalog.faces do
    if index == I32.lit (Int32.ofNat entry.index) then
      let collision ← best.read 0
      for box in entry.boxes do
        charge 120
        clip.call (fixed box.x0) (fixed box.y0) (fixed box.z0)
          (fixed box.x1) (fixed box.y1) (fixed box.z1)
      best.write 0 collision
      return Val.unit

@[mcfunction] private def shapes (index : Val Int32) : Prog simGrade Unit := do
  let shape : Nbt.Query := (Nbt.Path.key "shapes").at index
  let count ← Data.get library (some shape)
  if (← vertical.read 0) == 1 then charge (38 + 64 * count) else charge (110 + 155 * count)
  let rec each (i : Val Int32) : Prog simGrade Unit := do
    if i < count then
      copy work (.key "box") library (shape.at i)
      clip.call (← bound 0) (← bound 1) (← bound 2) (← bound 3) (← bound 4) (← bound 5)
      each (i + 1)
  each 0
  if (← vertical.read 0) == 0 && (← hit.read 0) == 1 then
    overrideFace index

private def passable : BlockPredicate := {id := .tag "spider:ray/passable"}
private def partialBlock : BlockPredicate := {id := .tag "spider:ray/partial"}

private def localize (x y z : Val Int32) := show Prog _ Unit from do
  origin.write 0 x
  origin.write 1 y
  origin.write 2 z

-- The execution context only carries a position. Keeping all ray operands
-- in the caller avoids saving a closure for every empty cell in the column.
private def identify := show Prog _ Unit from do
  Execute.forEach [.unless (.block .here partialBlock)] do
    kind.write 0 (I32.lit 1)
  Execute.forEach [.when (.block .here partialBlock)] do
    charge 30
    let index ← Compute.run .default (.integer (.named "spider:ray/shape"))
    kind.write 0 index

private def layer := show Prog _ Unit from do
  kind.write 0 (I32.lit 0)
  identify
  let index ← kind.read 0
  if index == 1 then
    let top := (← baseY.read 0) + 4096
    if top >= (← hy.read 0) then
      hit.write 0 (I32.lit 1)
      hy.write 0 (I32.min (← origin.read 1) top)
  else if index < 0 then
    let floorY ← baseY.read 0
    let start ← origin.read 1
    let bottom ← (-index) / 8192
    let top ← (-index) % 8192
    if start > floorY + bottom && floorY + top >= (← hy.read 0) then
      hit.write 0 (I32.lit 1)
      hy.write 0 (I32.min start (floorY + top))
  else if index > 1 then shapes.call (← index % 1024)

-- The usual descending ray resolves X/Z once. Only blocks with a partial
-- collision shape need shape dispatch. Walls may extend half a block up.
@[mcfunction]
private def column (x y z dy : Val Int32) : Prog simGrade Unit := do
  charge 84
  let ix ← x / 4096
  let iy ← (y - 1) / 4096
  let iz ← z / 4096
  hx.write 0 x
  hy.write 0 (y + dy)
  hz.write 0 z
  vertical.write 0 (I32.lit 1)
  baseY.write 0 (iy * 4096)
  localize (x - ix * 4096) y (z - iz * 4096)
  Execute.forEach [.positioned (.relative ix iy iz)] do
    for depth in [0,1,2,3,4,5,6,7] do
      charge 14
      let offset := Int32.ofNat depth
      Execute.forEach [.positioned (.relative 0 (-offset) 0), .unless (.block .here passable)] layer
      if (← hit.read 0) == 1 then return Val.unit
      let base ← baseY.read 0
      if base + 2048 < (← hy.read 0) then return Val.unit
      baseY.write 0 (base - 4096)
  (normal 0 (← hit.read 0) 0).weaken (h := simGrade)

-- Recompute the crossing from the original ray, so rounding never accumulates
-- as the DDA advances. A parallel axis cannot win a crossing.
private def crossing (p d cell : Val Int32) : Prog .failure Int32 := do
  if d == 0 then return 2147483647
  let edge ← (do if d < 0 then return cell else return cell + 1 : Prog .pure Int32)
  return ← (edge * 4096 - p) * 32768 / d

-- Only the winning axis advances, so its direction is nonzero. Select
-- the next face algebraically and avoid rechecking the sign or zero case.
private def advance (p d step cell : Val Int32) : Prog .failure Int32 :=
  (cell * 4096 + 2048 + step * 2048 - p) * 32768 / d

-- A slab only restricts the Y interval. The DDA has already clipped X/Z.
-- The half-open exit rejects a graze at a voxel corner.
private def slabTime (p d lower upper start : Val Int32) : Prog .failure Int32 := do
  let a ← enter p d lower upper
  let b ← leave p d lower upper
  let candidate := I32.max start a
  if candidate >= b then return 32769
  return candidate

private def halfTime (p d high start : Val Int32) : Prog .failure Int32 := do
  if d == 0 then
    if (high == 1 && p >= 2048) || (high == 0 && p < 2048) then return start
    return 32769
  let split ← (2048 - p) * 32768 / d
  if (high == 1 && d > 0) || (high == 0 && d < 0) then return I32.max start split
  if start < split then return start
  return 32769

private def accept (time axis sx sy sz : Val Int32) := show Prog _ Unit from do
  hit.write 0 (I32.lit 1)
  best.write 0 time
  if axis == 1 then normal (-sx) 0 0
  else if axis == 2 then normal 0 (-sy) 0
  else normal 0 0 (-sz)

@[mcfunction]
private def traverse (x y z dx dy dz : Val Int32) : Prog simGrade Unit := do
  charge 180
  vertical.write 0 (I32.lit 0)
  best.write 0 (I32.lit 32769)
  delta.write 0 dx
  delta.write 1 dy
  delta.write 2 dz
  let sx := sign dx
  let sy := sign dy
  let sz := sign dz
  let ix ← (x + I32.min (I32.lit 0) sx) / 4096
  let iy ← (y + I32.min (I32.lit 0) sy) / 4096
  let iz ← (z + I32.min (I32.lit 0) sz) / 4096
  let rec walk (i j k tx ty tz previous face : Val Int32) : Prog simGrade Unit := do
    charge 61
    kind.write 0 (I32.lit 0)
    Execute.forEach [.positioned (.relative i j k), .unless (.block .here passable)] identify
    let index ← kind.read 0
    let t := I32.min tx (I32.min ty tz)
    if index != 0 then
      if index == 1 && previous > 0 then
        -- The entry face is already known for a full block. Ignore cells
        -- touched only at a corner while two grid crossings coincide.
        if previous < t then
          accept previous face sx sy sz
          return Val.unit
      else if index < 0 && previous > 0 then
        charge 42
        let contact ← slabTime (y - j * 4096) dy (← (-index) / 8192) (← (-index) % 8192) previous
        if contact < t && contact <= 32768 then
          if contact == previous then accept contact face sx sy sz
          else accept contact 2 sx sy sz
          return Val.unit
      else if index >= 1024 && previous > 0 then
        charge 70
        let flags := (← index / 1024) - 1
        let axis ← flags % 4
        let high ← flags % 2
        let base ← halfTime (y - j * 4096) dy (← flags / 4) previous
        let side ← (do
          if axis < 2 then return ← halfTime (x - i * 4096) dx high previous
          return ← halfTime (z - k * 4096) dz high previous : Prog .failure Int32)
        let contact := I32.min base side
        if contact < t && contact <= 32768 then
          if contact == previous then accept contact face sx sy sz
          else if contact == base then accept contact 2 sx sy sz
          else if axis < 2 then accept contact 1 sx sy sz
          else accept contact 3 sx sy sz
          return Val.unit
      else
        localize (x - i * 4096) (y - j * 4096) (z - k * 4096)
        if index == 1 then
          charge 180
          clip.call 0 0 0 4096 4096 4096
        else if index < 0 then
          charge 190
          clip.call 0 (← (-index) / 8192) 0 4096 (← (-index) % 8192) 4096
        else shapes.call (← index % 1024)
        if (← hit.read 0) == 1 then return Val.unit
    if t > 32768 then return Val.unit
    if t == tx then return ← walk (i + sx) j k (← advance x dx sx (i + sx)) ty tz t 1
    if t == ty then return ← walk i (j + sy) k tx (← advance y dy sy (j + sy)) tz t 2
    walk i j (k + sz) tx ty (← advance z dz sz (k + sz)) t 3
  walk ix iy iz (← crossing x dx ix) (← crossing y dy iy) (← crossing z dz iz) 0 0
  let t := I32.min (I32.lit 32768) (← best.read 0)
  hx.write 0 (x + (← (dx * t + 16384) / 32768))
  hy.write 0 (y + (← (dy * t + 16384) / 32768))
  hz.write 0 (z + (← (dz * t + 16384) / 32768))
  if (← hit.read 0) == 0 then normal 0 0 0

/-- Trace a segment up to six blocks long relative to the integer execution
origin. Start and displacement use 4096 units per block. The endpoint counts
as contact. A hit writes a signed unit face normal. A miss writes the endpoint
and a zero normal. Zero-length segments count as misses. -/
@[mcfunction]
public def cast (x y z dx dy dz : Val Int32) : Prog simGrade Unit := do
  hit.write 0 (I32.lit 0)
  if dx == 0 && dz == 0 then
    if dy < 0 && dy >= -24576 then return ← column.call x y z dy
    if dy == 0 then
      charge 40
      hx.write 0 x
      hy.write 0 y
      hz.write 0 z
      normal 0 0 0
      return Val.unit
  traverse.call x y z dx dy dz

private def tag (key : String) (ids : List String) : Builder Unit := do
  letI : Inhabited ResourcePath := ⟨"invalid"⟩
  json "tags/block" (ResourcePath.parse key).toOption.get!
    (Lean.Json.mkObj [("values", Lean.toJson ids)])

public def register : Builder Unit := do
  for t in [hit, hx, hy, hz, nx, ny, nz, vertical, baseY, best, kind, cost] do score t
  score origin
  score delta
  onLoad install.ref
  json "context_int_provider" "ray/shape" shapeIndex
  tag "ray/passable" catalog.passable
  tag "ray/partial" (catalog.families.flatMap (·.ids))
  for batch in batches do
    tag batch.1 (batch.2.flatMap (·.ids))
    for family in batch.2 do
      tag (tagName family) family.ids

end Spider.Terrain
