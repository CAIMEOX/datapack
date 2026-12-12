module

public import Oria
public import Oria.Datapack
public import Oria.NumberProvider
import Lean.Data.Json
public meta import Oria
public meta import Oria.Datapack
public meta import Oria.NumberProvider

/-!
Native storage operands for 26.3 context float providers. Oria's input holes carry I32
values. The walker also needs FloatTag operands that change every tick without reparsing
a command macro. Resource references below bind those operands during provider encoding.

NumberProvider.Calc orders the assignments. The walker stores temporary values in
the group's reserved _t fields and publishes named outputs alongside them.
-/

namespace Spider.Math

open Oria Oria.Std Oria.Std.Command.Arg Oria.Datapack
open Oria.NumberProvider (Number Ref Encoding)

public abbrev F := Number .float
public abbrev Calc := NumberProvider.Calc .float Empty String
public abbrev Formulas := List (String × F)
export Oria.NumberProvider.Calc (output publish)

@[expose] public def state : DataTarget := .storage "spider:state"
@[expose] public def computeGrade : Grade := ⟨Req.all, Eff.world ||| Eff.random ||| Eff.scoreboardRead⟩
@[expose] public def solveGrade : Grade := ⟨Req.all, Eff.world ||| Eff.random ||| Eff.scoreboardRead ||| Eff.failure⟩
@[expose] public def simGrade : Grade :=
  ⟨Req.all, Eff.world ||| Eff.random ||| Eff.scoreboardRead ||| Eff.scoreboardWrite ||| Eff.failure⟩

public def resource (name : String) : ResourceId :=
  letI : Inhabited ResourceId := ⟨"spider:invalid"⟩
  (ResourceId.parse s!"spider:{name}").toOption.get!

private def fieldRef (group name : String) : Ref .float :=
  .named (resource s!"{group}/{name}")

public def field (group name : String) : F :=
  Number.reference (fieldRef group name)

public def fieldAt (group : String) (index : Nat) (name : String) : F :=
  Number.reference (.named (resource s!"{group}/{index}/{name}"))

private def slotName : NumberProvider.Calc.Slot String → String
  | .temp index => s!"_t{index}"
  | .named name => name

/-- References in the result can also be consumed by a later calculation. -/
public structure Batch (α : Type) where
  private mk ::
  private group : ResourceNamespace
  private steps : Formulas
  result : α

public def batch {α : Type} (group : ResourceNamespace) (body : Calc α) : Batch α :=
  let (result, values) := body.run fun slot => fieldRef group.render (slotName slot)
  ⟨group, values.toList.map (fun (slot, value) => (slotName slot, value)), result⟩

private def operand (id : ResourceId) : Lean.Json :=
  letI : Inhabited ResourcePath := ⟨"invalid"⟩
  let key := (id.text.dropPrefix "spider:").toString
  let path : Nbt.Path := match ResourcePath.segments (ResourcePath.parse key).toOption.get! with
    | [group, name] => (Nbt.Path.key group).field name
    | [group, index, name] => ((Nbt.Path.key group).at index.toInt?.get!).field name
    | _ => .key key
  Lean.Json.mkObj [
    ("type", .str "minecraft:storage"), ("storage", .str "spider:state"),
    ("path", .str (path.format.pretty 120))]

public def fields : Encoding Empty Lean.Json := {
  input := Empty.elim
  integer := fun n => (Number.intConstant n).toJson
  -- Preserve sub-micro tolerances and the coefficients of rotation series.
  floating := fun n =>
    (Lean.Json.parse ((Nbt.formatDecimal n.toFloat).pretty 120)).mapError
      fun _ => .nonFiniteFloatConstant (toString n)
  reference := operand
  string := .str
  list := fun xs => .arr xs.toArray
  object := Lean.Json.mkObj
}

private def providerName (group name label : String) :=
  if label.isEmpty then s!"{group}/{name}" else s!"{group}/{label}/{name}"

/-- Assignment order matters. Later expressions can depend on earlier outputs. -/
public def emit (group : String) (formulas : Formulas) (label : String := "") : Prog computeGrade Unit :=
  formulas.foldr (fun (name, _) rest => do
    let source := resource (providerName group name label)
    (Data.modify state ((Nbt.Path.key group).field name) .set
      (.compute .default (.float (.named source)))).ignore
    rest) ((Prog.pure Val.unit).weaken)

public def register (group : String) (formulas : Formulas) (label : String := "") : Builder Unit := do
  letI : Inhabited ResourcePath := ⟨"invalid"⟩
  for (name, formula) in formulas do
    let path := (ResourcePath.parse (providerName group name label)).toOption.get!
    json "context_float_provider" path (formula.encode fields).toOption.get!

public def Batch.emit {α} (b : Batch α) (label : String := "") : Prog computeGrade Unit :=
  Math.emit b.group.render b.steps label

public def Batch.register {α} (b : Batch α) (label : String := "") : Builder Unit :=
  Math.register b.group.render b.steps label

public def copy (dst : DataTarget) (out : Nbt.Query) (src : DataTarget) (path : Nbt.Query) :=
  (Data.modify dst out .set (.from src (some path))).ignore

public def sq (x : F) : F := x * x
public def clamp (x lo hi : F) := min hi (max lo x)

end Spider.Math
