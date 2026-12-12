module

public import Oria
public import Oria.Datapack
public import Oria.NumberProvider
public meta import Oria
public meta import Oria.Datapack
public meta import Oria.NumberProvider

/-!
Float providers read the walker's state from command storage on each evaluation.
NumberProvider.Calc orders the assignments within a group. Temporary values occupy
the group's reserved _t fields alongside its named outputs.
-/

namespace Spider.Math

open Oria Oria.Std Oria.Std.Command.Arg Oria.Datapack
open Oria.NumberProvider (Number Ref)

public abbrev F := Number .float
public abbrev Calc := NumberProvider.Calc .float Empty String
public abbrev Formulas := List (String × F)
export Oria.NumberProvider.Calc (output publish)

@[expose] public def stateId : ResourceId := "spider:state"
@[expose] public def state : DataTarget := .storage stateId
@[expose] public def computeGrade : Grade := ⟨Req.all, Eff.world ||| Eff.random ||| Eff.scoreboardRead⟩
@[expose] public def solveGrade : Grade := ⟨Req.all, Eff.world ||| Eff.random ||| Eff.scoreboardRead ||| Eff.failure⟩
@[expose] public def simGrade : Grade :=
  ⟨Req.all, Eff.world ||| Eff.random ||| Eff.scoreboardRead ||| Eff.scoreboardWrite ||| Eff.failure⟩

public def resource (name : String) : ResourceId :=
  letI : Inhabited ResourceId := ⟨"spider:invalid"⟩
  (ResourceId.parse s!"spider:{name}").toOption.get!

public def field (group name : String) : F :=
  Number.storage stateId ((Nbt.Path.key group).field name)

public def fieldAt (group : String) (index : Nat) (name : String) : F :=
  Number.storage stateId (((Nbt.Path.key group).at (Int32.ofNat index)).field name)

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
  let (result, values) := body.run fun slot =>
    Ref.storage stateId ((Nbt.Path.key group.render).field (slotName slot))
  ⟨group, values.toList.map (fun (slot, value) => (slotName slot, value)), result⟩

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
    numberProvider path formula

public def Batch.emit {α} (b : Batch α) (label : String := "") : Prog computeGrade Unit :=
  Math.emit b.group.render b.steps label

public def Batch.register {α} (b : Batch α) (label : String := "") : Builder Unit :=
  Math.register b.group.render b.steps label

public def copy (dst : DataTarget) (out : Nbt.Query) (src : DataTarget) (path : Nbt.Query) :=
  (Data.modify dst out .set (.from src (some path))).ignore

public def sq (x : F) : F := x * x
public def clamp (x lo hi : F) := min hi (max lo x)

end Spider.Math
