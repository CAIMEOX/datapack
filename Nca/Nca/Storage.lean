module

public import Oria
public import Oria.Datapack
public import Oria.NumberProvider
public meta import Oria
public meta import Oria.Datapack
public meta import Oria.NumberProvider
import Lean.Data.Json

/-!
Oria's Calc supplies the ordered, shared expressions. Its consumers choose how to
store slots. Here the named slots are NBT paths, so an assignment can also write
an adjacent cell, a weight or an Adam moment. Each RHS is a DP121 float provider.
-/

namespace Nca

open Oria Oria.Std Oria.Std.Command.Arg Oria.Datapack
open Oria.NumberProvider (Number Ref)

public abbrev F := Number .float
public abbrev Path := Nbt.Path Int32
public abbrev Calc := NumberProvider.Calc .float Empty Path
export Oria.NumberProvider.Calc (output publish)

@[expose] public def idLab : ResourceId := "nca:lab"
@[expose] public def lab : DataTarget := .storage idLab
@[expose] public def arithmetic : Grade := ⟨Req.all, Eff.world ||| Eff.random ||| Eff.scoreboardRead⟩
@[expose] public def work : Grade := ⟨Req.all, arithmetic.eff ||| Eff.failure ||| Eff.scoreboardWrite⟩

public def q (p : Path) : Nbt.Query := p.bimap Scalar.static Empty.elim
public def key (s : String) : Path := .key s
public def read (p : Path) : F := Number.storage idLab p
public def put {α : Type} [Nbt.ToNbt α] (p : Path) (v : α) :=
  (Data.modify lab (q p) .set (.ofNbt v)).ignore
public def putInt (p : Path) (v : Val Int32) :=
  (Data.modify lab (q p) .set (.value (.hole .i32 v))).ignore
public def getInt (p : Path) := Data.get lab (some (q p))
public def copy (dst src : Path) :=
  (Data.modify lab (q dst) .set (.from lab (some (q src)))).ignore
public def append (dst src : Path) :=
  (Data.modify lab (q dst) .append (.from lab (some (q src)))).ignore
public def erase (p : Path) := (Data.remove lab (q p)).ignore

public def t (s : String) := (key "t").field s
public def cell (i : Int32 := 0) := (key "g").at i
public def here (s : String) := (cell 0).field s
public def atCell (i : Int32) (s : String) := read ((cell i).field s)
public def model (s : String) := (key "model").field s
public def param (s : String) (i : Nat) := (model s).at (Int32.ofNat i)
public def weight (i : Nat) := read (param "w" i)
public def hidden := List.range 6
public def base (h : Nat) := 1 + 5*h

public def total (xs : List F) : F := match xs with
  | [] => 0
  | x :: rest => Number.add x rest
public def largest (xs : List F) : F := Number.maximum 0 xs
public def unitClamp (x : F) : F := min 1 (max 0 x)
public def positive (x : F) : F := Number.ceil (unitClamp x)
public def expF (x : F) : F := Number.pow 2.71828183 x

private def dest : NumberProvider.Calc.Slot Path → Path
  | .temp i => t s!"a{i}"
  | .named p => p

public structure Kernel where
  name : String
  steps : List (Path × F)

public def kernel (name : String) (body : Calc Unit) : Kernel :=
  let (_, writes) := body.run (fun slot => Ref.storage idLab (dest slot))
  ⟨name, writes.toList.map fun (slot, rhs) => (dest slot, rhs)⟩

private def Kernel.path (k : Kernel) (i : Nat) : ResourcePath :=
  letI : Inhabited ResourcePath := ⟨"invalid"⟩
  (ResourcePath.parse s!"{k.name}/{i}").toOption.get!

public def Kernel.register (k : Kernel) : Builder Unit := do
  for ((_, rhs), i) in k.steps.zipIdx do numberProvider (k.path i) rhs

public def Kernel.emit (k : Kernel) : Prog arithmetic Unit :=
  k.steps.zipIdx.foldr (fun ((dst, _), i) rest => do
    letI : Inhabited ResourceId := ⟨"nca:invalid"⟩
    let src := (ResourceId.parse s!"nca:{(k.path i).render}").toOption.get!
    (Data.modify lab (q dst) .set (.compute .default (.float (.named src)))).ignore
    rest) ((Prog.pure Val.unit).weaken)

private structure Asset where
  initial : Array Float
  pretrained : Array Float
  deriving Lean.FromJson

private def asset : Option (Vector Float32 31 × Vector Float32 31) := do
  let a : Asset ← ((Lean.Json.parse (include_str ".." / "assets" / "weights.json")).bind Lean.fromJson?).toOption
  if hi : a.initial.size = 31 then
    if hp : a.pretrained.size = 31 then
      return ((⟨a.initial, hi⟩ : Vector Float 31).map Float.toFloat32,
              (⟨a.pretrained, hp⟩ : Vector Float 31).map Float.toFloat32)
    else none
  else none

public def zeros := Array.replicate 31 (0 : Float32)

public def checkpoint (pretrained : Bool) : Nbt.Value .compound :=
  let weights := asset.get (by native_decide)
  let w := if pretrained then weights.2 else weights.1
  nbt% {w: $(w.toArray), m: $(zeros), v: $(zeros), b1: 1f, b2: 1f, updates: 0,
    origin: $(if pretrained then "pretrained" else "seed 24"), loss: 0f, norm: 0f}

end Nca
