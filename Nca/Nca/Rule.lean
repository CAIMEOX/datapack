module

public import Nca.Storage
public meta import Nca.Storage

/-!
The input list rotates once per pass. A single empty row, column and (in 3D)
plane separate opposite faces, so both positive and negative offsets are static
provider paths. The first pass publishes messages, the second consumes them.
All senders therefore observe exactly the same generation.
-/

namespace Nca

open Oria Oria.Std Oria.Std.Command.Arg Oria.Datapack
open Oria.NumberProvider (Number)
open scoped Oria.NumberProvider.Calc

public inductive Grid where
  | lesson | plane | cube
  deriving BEq

public def Grid.width : Grid → Nat | .lesson => 5 | .plane => 13 | .cube => 7
public def Grid.height : Grid → Nat | .lesson => 5 | .plane => 10 | .cube => 8
public def Grid.depth : Grid → Nat | .cube => 7 | _ => 1
public def Grid.layer (g : Grid) := (g.width+1) * (g.height+1)
public def Grid.size (g : Grid) := g.layer * (if g == .cube then g.depth+1 else 1)
public def Grid.label : Grid → String | .lesson => "learn" | .plane => "plane" | .cube => "cube"

-- Preserve the directional order of the Python plane when reducing messages.
public def Grid.faces (g : Grid) : List (Int32 × Nat) :=
  let row := Int32.ofNat (g.width+1)
  let layer := Int32.ofNat g.layer
  let flat := [(-row, 0), (-1, 1), (1, 2), (row, 3)]
  if g == .cube then flat ++ [(-layer, 4), (layer, 5)] else flat

private def opposite : Nat → Nat
  | 0 => 3 | 1 => 2 | 2 => 1 | 3 => 0 | 4 => 5 | _ => 4

private theorem paired (g : Grid) :
    ∀ p ∈ g.faces, (-p.1, opposite p.2) ∈ g.faces := by
  cases g <;> native_decide

public def edge (name : String) := (key "edge").field name
public def cached (name : String) := read ((here "e").field name)
public def routeKey (i : Nat) (h : Nat) := s!"h{i}_{h}"

public def mixKernel := kernel "mix" do
  output (key "mix") (1 / (1 + expF (-(weight 0))))

private def mix := read (key "mix")
private def epsilon : F := 1.17549435e-38

-- The signal depends only on the diffusion parameter. Propagate its derivative
-- alongside it. At a tied maximum amax divides the derivative among the ties.
private def sense (g : Grid) := kernel (g.label ++ "/sense") do
  let ns := g.faces.map Prod.fst
  let around (name : String) := ns.map fun i => atCell i name
  let peak ← publish (t "peak") (largest (around "s"))
  let degree : F ← (max 1 (total (around "o")) : F)
  let mean : F ← total (around "s") / degree
  let blend (a b : F) := a + mix * (b - a)
  let root := atCell 0 "r"
  output (here "ns") (max root (0.77 * blend mean peak))
  output (here "on") ((1-root) * positive (atCell 0 "f") * positive (peak - epsilon))
  if g == .lesson then
    let ties := ns.map fun i => 1 - positive (peak - atCell i "s")
    let dpeak ← publish (t "dp")
      (total (List.zipWith (· * ·) ties (around "z")) / max 1 (total ties))
    let deriv := blend (total (around "z") / degree) dpeak + mix * (1-mix) * (peak-mean)
    output (here "nz") ((1-root) * 0.77 * deriv)
  else
    output (here "support") (largest (around "w"))

private def activation (h : Nat) (x y z : F) : F :=
  let k := base h
  max 0 (Number.add (weight (k+3)) [x * weight k, y * weight (k+1), z * weight (k+2)])

-- Store activations only for the reverse pass. Inference fuses the hidden layer.
private def route (g : Grid) := kernel (g.label ++ "/route") do
  let peak := read (t "peak")
  let selfSignal := atCell 0 "s"
  let own ← publish (edge "own") (min 1 (selfSignal / peak))
  if g == .lesson then
    output (edge "down") ((1 - positive (selfSignal - peak)) *
      ((atCell 0 "z" - own * read (t "dp")) / peak))
  let logits ← g.faces.mapM fun (i, j) => do
    let rel ← publish (edge s!"x{j}") (atCell i "s" / peak)
    let load ← publish (edge s!"y{j}") (min 1 (atCell i "f"))
    if g == .lesson then
      output (edge s!"dx{j}") ((atCell i "z" - rel * read (t "dp")) / peak)
    let terms ← hidden.mapM fun h => do
      let a := activation h rel load own
      let out := weight (base h+4)
      if g == .lesson then
        let saved ← publish (edge (routeKey j h)) a
        return saved * out
      return a * out
    publish (t s!"logit{j}") (total terms - (1-atCell i "o") * 10000)
  let shift : F ← Number.maximum (-10000) logits
  let numerators ← (g.faces.zip logits).mapM fun ((i,j), v) =>
    publish (t s!"exp{j}") (atCell i "o" * expF (v - shift))
  let denom : F ← total numerators
  for ((_, j), numerator) in g.faces.zip numerators do
    let probability := numerator / denom
    if g == .lesson then output (edge s!"p{j}") probability
    output (edge s!"out{j}") (atCell 0 "f" * probability)

private def receive (g : Grid) := kernel (g.label ++ "/receive") do
  let incoming := g.faces.map fun (i,j) =>
    read (((cell i).field "e").field s!"out{opposite j}")
  let flow ← publish (here "f") (Number.add (atCell 0 "l") incoming)
  let root := atCell 0 "r"
  if g == .lesson then
    let footprint : F ← expF (-4 * flow)
    output (key "loss") (read (key "loss") +
      (1-root) * (0.055*flow + 0.025*(1-footprint)) - root*flow)
    output (here "d") ((1-root) * (0.055 + 0.1*footprint) - root)
  else
    output (here "w") (max root (atCell 0 "support" * positive (flow-0.32)))
    output (key "collect") (read (key "collect") + root * flow)

public def rotate (p : Path) := show Prog _ Unit from do
  append p (p.at 0)
  erase (p.at 0)

private def sendOne (g : Grid) := show Prog _ Unit from do
  if (← getInt (here "o")) == 1 then
    (sense g).emit
    if (← getInt (here "on")) == 1 then
      (route g).emit
      copy (here "e") (key "edge")
    else
      put (here "e") (nbt% {})
  rotate (key "g")

public def receiveOne (g : Grid) := show Prog _ Unit from do
  copy (here "s") (here "ns")
  (receive g).emit

@[mcfunction] public def sendLesson := sendOne .lesson
@[mcfunction] public def sendPlane := sendOne .plane
@[mcfunction] public def sendCube := sendOne .cube

public def registerRule : Builder Unit := do
  mixKernel.register
  for g in [Grid.lesson, .plane, .cube] do
    (sense g).register
    (route g).register
    (receive g).register

end Nca
