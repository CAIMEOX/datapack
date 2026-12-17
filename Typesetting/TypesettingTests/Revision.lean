module

public import Typesetting
public import Oria.Verification.EntryPoints
public import Oria.Verification.Nbt
import all Typesetting.Press
import all Typesetting.Figures
meta import Typesetting
meta import Oria.Verification.Storage
meta import Oria.Verification.Tactics

namespace Typesetting.Verification

open Oria Oria.Verification Oria.Verification.Datapack Std.Do Workflow

/-- State visible to the press when a completed layout is eligible for delivery. -/
@[expose] public def PublishedCurrent {W : Type} (s : Store W) : Prop :=
  ∃ c, s.view control = some c ∧ (c.status = 2 →
    s.select (.ofGlobal published) [.key Job.Nbt.revision.focus.key] = some ⟨.int, .int c.revision⟩)

/-- Every registration of the shipping pack, with the actual attributed entry bodies. -/
public def entries : Plan Typesetting.game := entry_plan% Typesetting.game

/-- The work task is the only shipping registration whose grade admits suspension. -/
public theorem suspending_registrations :
    ((inventory Typesetting.game).filter (fun h => h.grade.canSuspend)).map Header.role = [.task "work"] := by
  native_decide

/-- A well-formed inactive initial control document establishes the invariant for
any previous contents of the publication slot. -/
public theorem initial {W : Type} (s : Store W) : PublishedCurrent (s.initialize control) := by
  refine ⟨({} : Control), ?_, fun impossible => False.elim ((by decide : (0 : Int32) ≠ 2) impossible)⟩
  rw [Store.view_initialize]
  native_decide

/-- Peers writing outside the two physical roots automatically preserve the
publication invariant. Peers changing either root have their own source WP. -/
public theorem disjoint_stable {W : Type} :
    Stable (Store.Preserves (W := W) (fun k => k = .ofGlobal control ∨ k = .ofGlobal published))
      PublishedCurrent := by
  intro s t inv frame
  obtain ⟨c, typed, ready⟩ := inv
  refine ⟨c, (frame.view_eq (Or.inl rfl)).trans typed, fun active => ?_⟩
  exact (Store.select_eq_of_docs (frame _ (Or.inr rfl)) _).trans (ready active)

/-- At either kind of source suspension, arbitrarily many disjoint peer writes
preserve the published stamp. A peer that writes control needs its own proof. -/
public theorem disjoint_pause {W : Type} (forced : Bool) (ctx : Context (Store W)) (s : Store W)
    (inv : PublishedCurrent s) :
    let step := Store.Preserves (W := W) (fun k => k = .ofGlobal control ∨ k = .ofGlobal published)
    let between := fun s t => s = t ∨ Relation.TransGen step s t
    Satisfies (denote (Store.model (atSuspension PublishedCurrent between)) ctx
      (if forced then Task.yield else Task.checkpoint)) (boundary PublishedCurrent) s := by
  dsimp only
  apply (suspension_conditions forced (Store.model_resume _ forced)).mpr
  exact ⟨inv, ⟨s, Or.inl rfl⟩, fun t h => disjoint_stable.interleaving s t inv h⟩

private theorem published_ne_control : StorageKey.ofGlobal published ≠ .ofGlobal control := by
  intro eq
  have path := congrArg StorageKey.root eq
  have keys : (Nbt.Path.key "published" : Nbt.Path) = Nbt.Path.key "control" := by
    simpa only [StorageKey.ofGlobal, Typesetting.published, Workflow.control, Nbt.Global.init_ref] using path
  have names := congrArg Nbt.Key.text (Nbt.PathSegment.key.inj (congrArg Nbt.Path.head keys))
  exact (by decide : "published" ≠ "control") names

/-- Contract for the status write following a successful layout copy. -/
@[expose] public def MarksReady {W : Type} (m : Model (Store W)) : Prop :=
  ∀ ctx s (c : Control), s.view control = some c →
    s.select (.ofGlobal published) [.key Job.Nbt.revision.focus.key] = some ⟨.int, .int c.revision⟩ →
    Satisfies (denote m ctx (Nbt.set control Control.Nbt.status (.i32 (I32.lit 2))).ignore)
      (boundary PublishedCurrent) s

/-- The standard store proves the status write, including an unchanged native write,
by framing the distinct publication document. -/
public theorem store_marksReady {W : Type} (R : Store W → Store W → Prop) : MarksReady (Store.model R) := by
  intro ctx s c typed stamp
  apply setI32_field_ignore_wp Control.Nbt.status.focus (word := 2)
    (by simp [Control.Nbt.status.access]) typed (observe_i32 ctx 2)
  intro t after frame
  refine ⟨{c with status := 2}, ?_, fun _ => ?_⟩
  · simpa only [Control.Nbt.status.set] using after
  · exact (frame.selections _ _ (.inl published_ne_control)).trans stamp

/-- On the success branch the copy has to establish the revision of the actual bytes
in the publication slot and frame the control state. The subsequent ready write is
then justified by the global-store rule. -/
public theorem successful_result_wp {W : Type} {m : Model (Store W)} {ctx : Context (Store W)}
    {s : Store W} {job : Val (Nbt.Ref Job)} {ok : Val Bool} {c : Control}
    (yes : observe ctx ok = some (.bool true)) (ready : MarksReady m)
    (copy : Satisfies (denote m ctx (Nbt.copy published Nbt.Access.root job Nbt.Access.root).ignore)
      (post (fun _ t => t.view control = some c ∧
        t.select (.ofGlobal published) [.key Job.Nbt.revision.focus.key] = some ⟨.int, .int c.revision⟩)
        PublishedCurrent) s) :
    Satisfies (denote m ctx (recordLayoutResult job ok)) (boundary PublishedCurrent) s := by
  unfold recordLayoutResult
  apply branch_wp yes
  simp only [↓reduceIte]
  apply bind_boundary_wp copy
  rintro _ t ⟨typed, stamp⟩ k _ _ _
  exact ready k t c typed stamp

/-- The two source reads use the decoded global document. Other model operations
may implement native scheduling, the task arena and calls. -/
@[expose] public def ReadsControl {W : Type} (m : Model (Store W)) : Prop :=
  ∀ (ctx : Context (Store W)) (s : Store W) (c : Control) (field : Nbt.Field Control Int32)
    (Q : PostCond (Value .i32) (Shape (Store W))), s.view control = some c →
    (Q.1 (.i32 (field.get c)) s).down →
    Satisfies (denote m ctx (Nbt.readI32 control (Nbt.Access.field field))) Q s

/-- The standard source storage model discharges the typed-read contracts for any rely. -/
public theorem store_readsControl {W : Type} (R : Store W → Store W → Prop) : ReadsControl (Store.model R) :=
  fun ctx s _ f _ typed next => readI32_view_wp (s.viewAt_field (ctx := ctx) f typed) next

/-- Strong rule for the guard used by `finish`. Each continuation sees the live
control document and the captured ticket. No relation to the submitting tick is needed. -/
public theorem withCurrentRevision_wp {W : Type} {m : Model (Store W)}
    {ctx : Context (Store W)} {s : Store W} {c : Control} {rev : Val Int32} {ticket : Int32}
    {g h : Grade} {stale : Prog g Unit} {current : Prog h Unit}
    {Q : PostCond (Value .unit) (Shape (Store W))}
    (reads : ReadsControl m) (typed : s.view control = some c) (saved : observe ctx rev = some (.i32 ticket))
    (idle : c.status ≠ 1 → (Q.1 .unit s).down)
    (replaced : c.status = 1 → c.revision ≠ ticket → ∀ k : Context (Store W), k.Extends ctx →
      Satisfies (denote m k stale) Q s)
    (matching : c.status = 1 → c.revision = ticket → ∀ k : Context (Store W), k.Extends ctx →
      Satisfies (denote m k current) Q s) :
    Satisfies (denote m ctx (withCurrentRevision rev stale current)) Q s := by
  unfold withCurrentRevision
  prog_bind
  simp only [Control.Nbt.revision.access]
  apply reads ctx s c Control.Nbt.revision.focus _ typed
  simp only [Control.Nbt.revision.get]
  prog_intro k newest hnew carrying [saved]
  rename_i first
  prog_bind
  simp only [Control.Nbt.status.access]
  apply reads k s c Control.Nbt.status.focus _ typed
  simp only [Control.Nbt.status.get]
  prog_intro k' status hstatus carrying [saved, hnew]
  rename_i second
  apply branch_wp (b := c.status == 1)
  · rw [observe_eq, hstatus, observe_i32]; rfl
  by_cases active : c.status = 1
  · simp only [active, beq_self_eq_true, ↓reduceIte]
    apply branch_wp (b := c.revision == ticket)
    · rw [observe_eq, hnew, saved]; rfl
    by_cases same : c.revision = ticket
    · simpa [same] using matching active same k' (second.trans first)
    · simpa [same] using replaced active same k' (second.trans first)
  · simpa [active, denote_pure, observe_unit, satisfies_value] using idle active

/-- The actual submit operation reuses ticket one after the maximum signed revision. -/
public theorem nextRevision_wp {σ : Type} (m : Model σ) (ctx : Context σ) (old : Val Int32)
    (n : Int32) (seen : observe ctx old = some (.i32 n)) (s : σ) :
    Satisfies (denote m ctx (nextRevision old))
      (returning fun v t => v = .i32 (if n = 2147483647 then 1 else n + 1) ∧ t = s) s := by
  unfold nextRevision
  apply branch_wp (b := n == 2147483647)
  · rw [observe_eq, seen, observe_i32]; rfl
  by_cases wrap : n = 2147483647
  · simp [wrap, denote_pure, observe_i32, returning]
  · simp only [beq_eq_false_iff_ne.mpr wrap, Bool.false_eq_true, ↓reduceIte, wrap, denote_pure]
    rw [observe_add, seen, observe_i32]
    change Satisfies (valueAction (some (Value.i32 (n + 1)))) _ _
    rw [satisfies_value]
    exact And.intro rfl rfl

/-- Number of distinct positive tickets. Generation zero denotes the first submission. -/
public abbrev period : Nat := 2147483647

/-- Numeric ticket of a mathematical submission generation. -/
@[expose] public def ticketWord (generation : Nat) : Int32 := Int32.ofNat (generation % period + 1)

/-- The initial control revision zero issues the first generation's ticket. -/
public theorem first_generation_wp {σ : Type} (m : Model σ) (ctx : Context σ) (s : σ) :
    Satisfies (denote m ctx (nextRevision (I32.lit 0)))
      (returning fun v t => v = .i32 (ticketWord 0) ∧ t = s) s := by
  have first := nextRevision_wp m ctx (I32.lit 0) 0 (observe_i32 ctx 0) s
  simpa [ticketWord, period] using first

private theorem ticket_toInt (g : Nat) : (ticketWord g).toInt = ((g % period + 1 : Nat) : Int) := by
  apply Int32.toInt_ofNat_of_lt
  have := Nat.mod_lt g (by decide : 0 < period)
  simp only [period] at *
  omega

private theorem ticket_step (g : Nat) :
    ticketWord (g + 1) = if ticketWord g = 2147483647 then 1 else ticketWord g + 1 := by
  have bound := Nat.mod_lt g (by decide : 0 < period)
  have addmod : (g + 1) % period = (g % period + 1) % period := Nat.add_mod g 1 period
  by_cases top : g % period + 1 = period
  · have full : ticketWord g = 2147483647 := by unfold ticketWord; rw [top]; rfl
    rw [ite_eq_left full]
    unfold ticketWord
    rw [addmod, top, Nat.mod_self]
    rfl
  · have small : g % period + 1 < period := by omega
    have valid : ticketWord g ≠ 2147483647 := by
      intro eq
      have hx := congrArg Int32.toInt eq
      rw [ticket_toInt] at hx
      change ((g % period + 1 : Nat) : Int) = 2147483647 at hx
      simp only [period] at *
      omega
    rw [ite_eq_right valid]
    unfold ticketWord
    rw [addmod, Nat.mod_eq_of_lt small, Int32.ofNat_add]
    rfl

/-- The generation model follows the exact allocator used by the shipping submit function. -/
public theorem next_generation_wp {σ : Type} (m : Model σ) (ctx : Context σ) (x : Val Int32)
    (g : Nat) (seen : observe ctx x = some (.i32 (ticketWord g))) (s : σ) :
    Satisfies (denote m ctx (nextRevision x)) (returning fun v t => v = .i32 (ticketWord (g + 1)) ∧ t = s) s := by
  rw [ticket_step]
  exact nextRevision_wp m ctx x _ seen s

/-- Equality in a live worker identifies its generation if fewer than one full
ticket cycle elapsed since capture. The bound counts submissions, not ticks. -/
public theorem same_generation {a b : Nat} (order : a ≤ b) (window : b - a < period)
    (same : ticketWord a = ticketWord b) : a = b := by
  have hx := congrArg Int32.toInt same
  rw [ticket_toInt, ticket_toInt] at hx
  have ha := Nat.mod_add_div a period
  have hb := Nat.mod_add_div b period
  simp only [period] at *
  omega

/-- Two different generations produce the same ticket at the excluded endpoint. -/
public theorem reuse : (0 : Nat) ≠ period ∧ ticketWord 0 = ticketWord period := by decide

/-- A suspended worker may resume after a different request. A stale worker can
only requeue; the result publisher needs a contract solely for a matching pending
request. The scheduler and native operation contracts are explicit premises. -/
public theorem finish_after_yield {W : Type} {m : Model (Store W)} {ctx : Context (Store W)}
    {s : Store W} {job : Val (Nbt.Ref Job)} {rev : Val Int32} {ok : Val Bool}
    {ticket : Int32} (reads : ReadsControl m) (saved : observe ctx rev = some (.i32 ticket))
    (inv : PublishedCurrent s) (resumes : ∃ t, m.resume true s t)
    (stable : Stable (m.resume true) PublishedCurrent)
    (wakeFrame : ∀ t (c : Control), m.resume true s t → t.view control = some c →
      c.status = 1 → c.revision ≠ ticket → ∀ k : Context (Store W), k.Extends ctx →
      Satisfies (denote m k wake) (boundary PublishedCurrent) t)
    (writeResult : ∀ t (c : Control), m.resume true s t → t.view control = some c →
      c.status = 1 → c.revision = ticket → ∀ k : Context (Store W), k.Extends ctx →
      Satisfies (denote m k (recordLayoutResult job ok)) (boundary PublishedCurrent) t) :
    Satisfies (denote m ctx (Task.yield.bind fun _ => finish job rev ok)) (boundary PublishedCurrent) s := by
  apply bind_wp
  apply yield_wp resumes
  intro t moved k _ ext _
  have kept := stable s t inv moved
  obtain ⟨c, typed, _⟩ := kept
  apply withCurrentRevision_wp reads typed (observe_extends ext saved)
  · exact fun _ => stable s t inv moved
  · exact fun active stale k' more => wakeFrame t c moved typed active stale k' (more.trans ext)
  · exact fun active same k' more => writeResult t c moved typed active same k' (more.trans ext)

/-- The private arena belongs to the supplied world model. The three contracts
describe snapshot creation, reading its ticket and solving it across any number of
ticks. Each recoverable failure retains the public invariant. -/
public structure LayoutStages {W : Type} (m : Model (Store W))
    (stamp : Nat → Int32 → Store W → Prop) : Prop where
  snapshot : ∀ ctx s, PublishedCurrent s → Satisfies (denote m ctx snapshotPending)
    (post (fun v t => PublishedCurrent t ∧ ∃ i n, v = .nbtRef i ∧ stamp i n t) PublishedCurrent) s
  ticket : ∀ ctx s (job : Val (Nbt.Ref Job)) i n, observe ctx job = some (.nbtRef i) →
    PublishedCurrent s → stamp i n s → Satisfies (denote m ctx (Nbt.readI32 job Job.Nbt.revision))
      (post (fun v t => v = .i32 n ∧ PublishedCurrent t ∧ stamp i n t) PublishedCurrent) s
  layout : ∀ ctx s (job : Val (Nbt.Ref Job)) i n, observe ctx job = some (.nbtRef i) →
    PublishedCurrent s → stamp i n s → Satisfies (denote m ctx (layoutSnapshot job))
      (post (fun _ t => PublishedCurrent t ∧ stamp i n t) PublishedCurrent) s

/-- Contract of the named, synchronous finish call in the worker's link environment. -/
@[expose] public def Finishes {W : Type} (m : Model (Store W)) (stamp : Nat → Int32 → Store W → Prop) :=
  ∀ i n (b : Value .bool) s, PublishedCurrent s → stamp i n s → Satisfies
    (m.call finish.ref (.cons (.nbtRef i) (.cons (.i32 n) (.cons b .nil)))) (boundary PublishedCurrent) s

/-- Native scheduling and result-publication contracts at the synchronous guard. -/
public structure FinishEffects {W : Type} (m : Model (Store W)) (stamp : Nat → Int32 → Store W → Prop) : Prop where
  wakeFrame : ∀ ctx s, PublishedCurrent s → Satisfies (denote m ctx wake) (boundary PublishedCurrent) s
  result : ∀ ctx s (c : Control) (job : Val (Nbt.Ref Job)) (ok : Val Bool) i,
      s.view control = some c → c.status = 1 → stamp i c.revision s → observe ctx job = some (.nbtRef i) →
      Satisfies (denote m ctx (recordLayoutResult job ok)) (boundary PublishedCurrent) s

/-- Install the actual finish recipe. A native result write needs to preserve the
invariant only when the live document authorizes the captured ticket. -/
public theorem linked_finish {W : Type} {m : Model (Store W)} {stamp : Nat → Int32 → Store W → Prop}
    (depth : Nat) (reads : ReadsControl m) (effects : FinishEffects m stamp) :
    Finishes (m.withDefinition finish.recipe depth) stamp := by
  intro i n b s inv privateJob
  apply m.withDefinition_wp depth finish.defined _
  intro ctx _
  apply (bodyWP_param (sig := ⟨[.i32, .bool], .unit, finish.signature.grade⟩) m ctx finish
    (.nbtRef i) (.cons (.i32 n) (.cons b .nil)) _ _).mpr
  intro job hj
  apply (bodyWP_param (sig := ⟨[.bool], .unit, finish.signature.grade⟩) m ctx (finish job)
    (.i32 n) (.cons b .nil) _ _).mpr
  intro rev hr
  apply (bodyWP_param (sig := ⟨[], .unit, finish.signature.grade⟩) m ctx (finish job rev)
    b .nil _ _).mpr
  intro ok _
  apply (bodyWP_result ..).mpr
  obtain ⟨c, typed, ready⟩ := inv
  apply withCurrentRevision_wp reads typed hr
  · exact fun _ => ⟨c, typed, ready⟩
  · exact fun _ _ k _ => effects.wakeFrame k s ⟨c, typed, ready⟩
  · intro active same k ext
    exact effects.result k s c job ok i typed active (same.symm ▸ privateJob) (observe_extends ext hj)

/-- The real registered worker preserves the invariant given its arena/solver contracts
and the verified finish call. The captured ticket can differ from the live revision
at the end of the solver. -/
public theorem work_wp {W : Type} {m : Model (Store W)} {stamp : Nat → Int32 → Store W → Prop}
    (reads : ReadsControl m) (stages : LayoutStages m stamp) (finishCall : Finishes m stamp)
    (ctx : Context (Store W)) (s : Store W) (inv : PublishedCurrent s) :
    Satisfies (denote m ctx work) (boundary PublishedCurrent) s := by
  obtain ⟨c, typed, ready⟩ := inv
  have start : PublishedCurrent s := ⟨c, typed, ready⟩
  unfold work
  prog_bind
  simp only [Control.Nbt.status.access]
  apply reads ctx s c Control.Nbt.status.focus _ typed
  simp only [Control.Nbt.status.get]
  prog_intro k status seen
  apply branch_wp (b := c.status == 1)
  · rw [observe_eq, seen, observe_i32]; rfl
  by_cases active : c.status = 1
  · simp only [active, beq_self_eq_true, ↓reduceIte]
    apply bind_boundary_wp (stages.snapshot k s start)
    rintro _ u ⟨iu, i, n, rfl, privateJob⟩ k' job _ hj
    apply bind_boundary_wp (stages.ticket k' u job i n hj iu privateJob)
    rintro _ t ⟨rfl, it, ticketStillPrivate⟩ k'' rev ext hr
    have hj' := observe_extends ext hj
    apply bind_boundary_wp (stages.layout k'' t job i n hj' it ticketStillPrivate)
    rintro b t' ⟨it', kept⟩ last ok ext' hb
    let vs : Args Value finish.signature.args := .cons (.nbtRef i) (.cons (.i32 n) (.cons b .nil))
    have args : Args.cons (f := fun a : ObjTy => Option (Value a)) (observe last job)
        (.cons (observe last rev) (.cons (observe last ok) .nil)) =
        vs.map (fun v => some v) := by
      rw [observe_extends ext' hj', observe_extends ext' hr, hb]
      rfl
    have call := (finish.call.denote (Store W) m last job rev ok).trans
      ((congrArg (m.callAction finish.ref) args).trans (m.callAction_known finish.ref vs))
    exact call.symm ▸ finishCall i n b t' it' kept
  · simpa [active, denote_pure, observe_unit, satisfies_value, boundary, post] using start

/-- The worker and the five public buttons covered by the task and dispatch proofs. -/
@[expose] public def revisionGroup : Role → Bool
  | .task p => p == "work"
  | .entry p => ["wall", "book", "dialog", "sign", "hanging"].contains p
  | _ => false

private theorem outputCall {σ : Type} {m : Model σ} {ctx : Context σ} {x : Val Int32}
    {n : Int32} {s : σ} {I : σ → Prop} (seen : observe ctx x = some (.i32 n))
    (contract : Satisfies (m.call Press.output.ref (.cons (.i32 n) .nil)) (boundary I) s) :
    Satisfies (denote m ctx (Press.output.call x)) (boundary I) s := by
  erw [Press.output.call.denote σ m ctx x, seen]
  exact (m.callAction_known Press.output.ref (.cons (.i32 n) .nil)).symm ▸ contract

/-- The work task uses its snapshot, solver and finish contracts. Five destination
entries inherit the submission contract for targets zero through four. The remaining
source WPs are the exact complement in the shipping registration table. -/
public theorem registered_revision {W : Type} {base : Model (Store W)} {depth : Nat}
    {stamp : Nat → Int32 → Store W → Prop} (reads : ReadsControl base) (effects : FinishEffects base stamp)
    (stages : LayoutStages (base.withDefinition finish.recipe depth) stamp)
    (submitOutput : ∀ n : Int32, 0 ≤ n → n ≤ 4 → ∀ s, PublishedCurrent s →
      Satisfies ((base.withDefinition finish.recipe depth).call Press.output.ref (.cons (.i32 n) .nil))
        (boundary PublishedCurrent) s)
    (remaining : entries.PreservesWhere (fun role => !(revisionGroup role))
      (base.withDefinition finish.recipe depth) PublishedCurrent depth) :
    entries.Preserves (base.withDefinition finish.recipe depth) PublishedCurrent depth := by
  apply Plan.combine (select := revisionGroup) (remaining := remaining)
  entry_cases
  case task_work_0 =>
    intro s hs ctx _
    apply work_wp _ stages (linked_finish depth reads effects) ctx s hs
    intro k t c f Q typed next
    rw [readI32_withDefinition]
    exact reads k t c f Q typed next
  all_goals
    intro s before ctx _
    first | unfold Press.wall | unfold Press.book | unfold Press.dialog | unfold Press.sign | unfold Press.hanging
    apply outputCall (observe_nat ctx _)
    exact submitOutput _ (by decide) (by decide) s before

section
open Typesetting.Figures

/-- With no occupied rows the staged geometry function satisfies every
postcondition of the full-width slot at x = 0, at every valid row. -/
public theorem no_figure {σ : Type} (m : Model σ) (ctx : Context σ) (s : σ)
    (width row : Val Int32) (shape : Val Typesetting.Figures.Shape) (i : Int32)
    (empty : observe ctx (Typesetting.Figures.Shape.Obj.Field.rows shape) = some (.i32 0))
    (current : observe ctx row = some (.i32 i)) (valid : 0 ≤ i) :
    ∀ Q, Satisfies (denote m ctx ((LineSlot.Obj.Ctor.mk 0 width 0).bind fun v => Prog.pure v)) Q s →
      Satisfies (denote m ctx (slot width shape row)) Q s := by
  intro Q full
  unfold slot
  erw [denote_castGrade]
  apply branch_wp (b := true)
  · rw [observe_le, empty, current]
    change some (Value.bool (decide ((0 : Int32) ≤ i))) = some (.bool true)
    simp [valid]
  · exact full

end

end Typesetting.Verification
