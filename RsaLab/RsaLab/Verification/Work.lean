module

public import RsaLab.Big
public import Oria.Verification.Nbt
public import Oria.Verification.Score
public import Oria.Verification.Recursion
meta import Oria.Verification.Tactics

set_option doc.verso true
set_option linter.missingDocs true

namespace RsaLab.Verification

open Oria Oria.Verification Std.Do

/-- The little-endian magnitude using the first {lit}`width` digits. -/
@[expose] public def magnitude (digits : Nat → Nat) : (width : Nat) → Nat
  | 0 => 0
  | k + 1 => magnitude digits k + digits k * Limb.radix ^ k

/-- Only the digits in the active prefix contribute to its magnitude. -/
public theorem magnitude_congr {a b : Nat → Nat} {n : Nat} (same : ∀ i, i < n → a i = b i) :
    magnitude a n = magnitude b n := by
  induction n with
  | zero => rfl
  | succ k ih =>
    simp only [magnitude]
    rw [ih (fun i hi => same i (Nat.lt_succ_of_lt hi)), same k (Nat.lt_succ_self k)]

/-- Decode an I32 buffer as nonnegative digits, padding absent elements with zero. -/
@[expose] public def digits (xs : Array Int32) (i : Nat) : Nat := (xs[i]?.getD 0).toInt.toNat

/-- A normalized word buffer including the lower bound, which matters for signed division. -/
@[expose] public def LimbsOK (xs : Array Int32) : Prop :=
  ∀ i (h : i < xs.size), 0 ≤ xs[i].toInt ∧ xs[i].toInt < Limb.radix

/-- Shapes used by CIOS. The active width leaves room for both extra carry positions. -/
public structure ShapeOK (w : Work) (width : Nat) : Prop where
  /-- This kernel accepts a positive width of at most eighteen limbs. -/
  widthOK : 0 < width ∧ width ≤ 18
  /-- All three operands have enough active digits. -/
  operands : width ≤ w.a.size ∧ width ≤ w.b.size ∧ width ≤ w.n.size
  /-- The private carry buffer has its declared shape. -/
  carry : w.t.size = 20
  /-- Result publication copies eighteen digits. -/
  result : w.r.size = 18

/-- Preconditions for CIOS after preparing its modulus. The radix inverse relates
the low modulus limb to the actual {lean}`Work.np` word. -/
@[expose] public def ModPrepared (w : Work) (width : Nat) : Prop :=
  let n := magnitude (digits w.n) width
  ShapeOK w width ∧ LimbsOK w.n ∧ 1 < n ∧ 2 * n < Limb.radix ^ width ∧
    0 ≤ w.np.toInt ∧ w.np.toInt < Limb.radix ∧
    (digits w.n 0 * w.np.toInt.toNat + 1) % Limb.radix = 0

/-- Replacing the accumulator with another array of the same size preserves modulus preparation. -/
public theorem ModPrepared.with_t {w : Work} {width : Nat} (h : ModPrepared w width)
    {out : Array Int32} (size : out.size = w.t.size) : ModPrepared {w with t := out} width := by
  rcases h with ⟨shape, n, pos, pad, np, hi, inverse⟩
  exact ⟨⟨shape.widthOK, shape.operands, size.trans shape.carry, shape.result⟩, n, pos, pad, np, hi, inverse⟩

/-- Publishing into the given result array preserves the prepared modulus. -/
public theorem ModPrepared.with_r {w : Work} {width : Nat} (h : ModPrepared w width)
    {out : Array Int32} (size : out.size = w.r.size) : ModPrepared {w with r := out} width := by
  rcases h with ⟨shape, n, pos, pad, np, hi, inverse⟩
  exact ⟨⟨shape.widthOK, shape.operands, shape.carry, size.trans shape.result⟩, n, pos, pad, np, hi, inverse⟩

/-- The publication counter must remain an IntTag, independently of other output fields. -/
@[expose] public def CounterPresent {W : Type} (s : Store W) : Prop :=
  ∃ n : Int32, s.select (.ofGlobal output) [.key Output.Nbt.multiplications.focus.key] = some ⟨.int, .int n⟩

/-- The public counter and private workspace are registered in different physical storage. -/
public theorem output_ne_work : StorageKey.ofGlobal output ≠ .ofGlobal work := by
  intro aliases
  have storage := congrArg (fun k : StorageKey => k.storage.render) aliases
  simp [output, work, StorageKey.ofGlobal, Nbt.Global.init_ref,
    Datapack.ResourcePath.ofString, Datapack.ResourcePath.render] at storage

/-- Score tables owned by the single RSA job across cooperative suspension. -/
@[expose] public def privateScore (k : ScoreKey) : Prop :=
  ∃ bank ∈ Words.tables, k.name = bank.2.name ∧ k.index < bank.1

/-- Every statically bounded access to a registered bank is a private job word. -/
public theorem privateScore_cell {n : Nat} {bank : Score.Table .mutable n} (member : ⟨n, bank⟩ ∈ Words.tables)
    (i : Fin n) : privateScore (.ofTable bank i) := ⟨_, member, rfl, i.isLt⟩

/-- A job owns the scratch document and its private score words. Other code may change the shared counter's value
while retaining its integer tag, and may change unrelated shared storage arbitrarily. -/
@[expose] public def JobRely {W : Type} (s t : Store W) : Prop :=
  s.Preserves (· = .ofGlobal work) t ∧ (CounterPresent s → CounterPresent t) ∧ s.PreservesScores privateScore t

/-- The scheduler may continue in the same state. -/
public theorem JobRely.refl {W : Type} (s : Store W) : JobRely s s := ⟨.refl _ _, id, fun _ _ => rfl⟩

/-- A legal job resumption retains the complete typed scratch view. -/
public theorem JobRely.work_view {W : Type} {s t : Store W} (h : JobRely s t) : t.view work = s.view work :=
  h.1.view_eq rfl

/-- The real RSA task checkpoint preserves every predicate on its owned scratch copy.
The caller must separately establish that the game environment respects that ownership. -/
public theorem work_checkpoint {W : Type} {owns : StorageKey → Prop} {ctx : Context (Store W)}
    {s : Store W} {w : Work} {P : Work → Prop}
    (ownership : owns (.ofGlobal work)) (view : s.view work = some w) (invariant : P w) :
    Satisfies (denote (Store.model (Store.Preserves owns)) ctx Task.checkpoint)
      (returning fun _ t => ∃ w', t.view work = some w' ∧ P w') s := by
  apply checkpoint_view_wp (g := work) ⟨s, .refl _ _⟩ (fun _ step => step.view_eq ownership)
  intro t _ preserved
  exact ⟨w, preserved.trans view, invariant⟩

/-- An interference step may delete the shared output while preserving the entire
scratch view. A postcondition that needs the output counter must protect its shape
separately from the private CIOS invariant. -/
public theorem output_may_disappear {W : Type} (s : Store W) {owns : StorageKey → Prop}
    (scratch : owns (.ofGlobal work)) (shared : ¬ owns (.ofGlobal output)) :
    ∃ t, (Store.model (Store.Preserves owns)).resume false s t ∧ t.view work = s.view work ∧ t.view output = none := by
  let t : Store W := { s with docs := fun k => if k = .ofGlobal output then none else s.docs k }
  have frame : s.Preserves owns t := by
    intro k owned
    have different : k ≠ .ofGlobal output := fun eq => shared (eq ▸ owned)
    simp [t, different]
  exact ⟨t, (Store.model_resume (Store.Preserves owns) false s t).mpr frame, frame.view_eq scratch, by simp [Store.view, t]⟩

/-- The native path of a limb in a field of the registered arithmetic workspace. -/
@[expose] public def limbPath (field : Nbt.Key) (i : Nat) : Selection := [.key field, .index (Int.ofNat i)]

/-- A lens into one of the scratch record's limb arrays. -/
public abbrev LimbField := Nbt.Field Work (Array Int32)

/-- A static limb address resolves from the field certificate and signed index bound. -/
public theorem limb_address {W : Type} (ctx : Context (Store W)) (f : LimbField) (i : Nat) (small : i < 2147483648) :
    selectedPath ctx ((Nbt.Access.field f).at (Big.index i)) = some (limbPath f.key i) := by
  simp [selectedPath_at, Big.index, limbPath, Value.word, Int32.toInt_ofNat_of_lt small]

/-- Convert an array view into the limb word seen by the real typed read. -/
public theorem limb_view {W : Type} {s : Store W} {w : Work} (ctx : Context (Store W))
    (f : LimbField) (view : s.view work = some w) (i : Nat) (small : i < 2147483648) :
    s.viewAt ctx work ((Nbt.Access.field f).at (Big.index i)) = (f.get w)[i]? :=
  Store.viewAt_at (Store.viewAt_field f view) (show observe ctx (Big.index i) = some (.i32 (.ofNat i)) from
    observe_i32 ctx (.ofNat i)) (Int32.toInt_ofNat_of_lt small)

/-- An in-range observed limb reads the exact word from the whole decoded workspace. -/
public theorem read_limb_wp {W : Type} {rely : Store W → Store W → Prop} {ctx : Context (Store W)}
    {s : Store W} {w : Work} (f : LimbField) {i : Nat} (view : s.view work = some w)
    (small : i < 2147483648) (bound : i < (f.get w).size)
    {Q : PostCond (Value .i32) (Shape (Store W))} (next : (Q.1 (.i32 (f.get w)[i]) s).down) :
    Satisfies (denote (Store.model rely) ctx (Big.read (Nbt.Access.field f) i)) Q s := by
  rw [Big.read]
  apply readI32_view_wp ((limb_view ctx f view i small).trans (Array.getElem?_eq_getElem bound)) next

/-- An in-range limb write returns the exact updated decoded workspace and native frame. -/
public theorem write_limb_wp {W : Type} {rely : Store W → Store W → Prop} {ctx : Context (Store W)}
    {s : Store W} {w : Work} (f : LimbField) {i : Nat} {x : Val Int32} {v : Int32}
    (view : s.view work = some w) (small : i < 2147483648) (bound : i < (f.get w).size)
    (seen : observe ctx x = some (.i32 v)) {Q : PostCond (Value .unit) (Shape (Store W))}
    (next : ∀ t, t.view work = some (f.set w ((f.get w).setIfInBounds i v)) →
      s.Frames t (.ofGlobal work) (limbPath f.key i) → (Q.1 .unit t).down) :
    Satisfies (denote (Store.model rely) ctx (Big.put (Nbt.Access.field f) i x)) Q s := by
  rw [Big.put]
  exact setI32_index_ignore_wp f (limb_address ctx f i small) view bound seen next

/-- A normalized stored word is recovered from its unsigned limb magnitude. -/
public theorem word_of_digit {xs : Array Int32} (known : LimbsOK xs) {i : Nat} (h : i < xs.size) :
    Int32.ofNat (digits xs i) = xs[i] := by
  have nonneg := (known i h).1
  simp only [digits, Array.getElem?_eq_getElem h, Option.getD_some, ← Int32.ofInt_eq_ofNat]
  have cast : (xs[i].toInt.toNat : Int) = xs[i].toInt := Int.toNat_of_nonneg nonneg
  rw [cast, Int32.ofInt_toInt]

/-- Every valid limb is below the radix, in the natural-number model as well as I32. -/
public theorem digit_bound {xs : Array Int32} (known : LimbsOK xs) {i : Nat} (h : i < xs.size) :
    digits xs i < Limb.radix := by
  have fits := known i h
  simp only [digits, Array.getElem?_eq_getElem h, Option.getD_some]
  omega

/-- The normalized read shares the natural-number representation used by the arithmetic proofs. -/
public theorem read_digit_wp {W : Type} {rely : Store W → Store W → Prop} {ctx : Context (Store W)}
    {s : Store W} {w : Work} (f : LimbField) {i : Nat} (view : s.view work = some w)
    (small : i < 2147483648) (bound : i < (f.get w).size) (norm : LimbsOK (f.get w))
    {Q : PostCond (Value .i32) (Shape (Store W))}
    (next : (Q.1 (.i32 (.ofNat (digits (f.get w) i))) s).down) :
    Satisfies (denote (Store.model rely) ctx (Big.read (Nbt.Access.field f) i)) Q s := by
  apply read_limb_wp f view small bound
  simpa only [word_of_digit norm bound] using next

/-- A sequence of scratch writes leaves every other registered document alone. -/
public abbrev ScratchFrame {W : Type} (s t : Store W) : Prop := s.Preserves (· ≠ .ofGlobal work) t

/-- One verified write frames all documents except the scratch document. -/
public theorem ScratchFrame.write {W : Type} {s t : Store W} {p : Selection}
    (h : s.Frames t (.ofGlobal work) p) : ScratchFrame s t := by
  intro k different
  simpa only [Store.select_root] using h.2 k [] (.inl different)

/-- A concatenation of scratch-only updates is scratch-only. -/
public theorem ScratchFrame.trans {W : Type} {s t u : Store W}
    (st : ScratchFrame s t) (tu : ScratchFrame t u) : ScratchFrame s u :=
  fun k other => (tu k other).trans (st k other)

/-- The shared publication counter is stable under a scratch-only write. -/
public theorem ScratchFrame.counter {W : Type} {s t : Store W} (h : ScratchFrame s t)
    (present : CounterPresent s) : CounterPresent t := by
  obtain ⟨n, hread⟩ := present
  refine ⟨n, ?_⟩
  rwa [Store.select_eq_of_docs (h _ output_ne_work)]

/-- A changed prefix has normalized digits, the original size, and the original suffix. -/
public structure PrefixUpdate (old new : Array Int32) (width : Nat) : Prop where
  /-- The array did not change size. -/
  size : new.size = old.size
  /-- All updated words fit in one limb. -/
  valid : LimbsOK new
  /-- Words after the updated prefix remain unchanged. -/
  suffix (i : Nat) (after : width ≤ i) : new[i]? = old[i]?

/-- An untouched normalized array satisfies the prefix invariant. -/
public theorem PrefixUpdate.refl {xs : Array Int32} (norm : LimbsOK xs) (width : Nat) : PrefixUpdate xs xs width :=
  ⟨rfl, norm, fun _ _ => rfl⟩

/-- Writing the next normalized digit extends the prefix invariant. -/
public theorem PrefixUpdate.snoc {old xs : Array Int32} {i d : Nat}
    (h : PrefixUpdate old xs i) (bound : i < xs.size) (digit : d < Limb.radix) :
    PrefixUpdate old (xs.setIfInBounds i (.ofNat d)) (i + 1) := by
  refine ⟨by simpa using h.size, ?_, ?_⟩
  · intro j hj
    by_cases same : j = i
    · subst j
      have view : (xs.setIfInBounds i (Int32.ofNat d))[i]'hj = .ofNat d := by
        apply Option.some.inj
        rw [← Array.getElem?_eq_getElem hj, Array.getElem?_setIfInBounds_self_of_lt bound]
      rw [view, Int32.toInt_ofNat_of_lt (by simp [Limb.radix] at digit; omega)]
      omega
    · have oldBound : j < xs.size := by simpa using hj
      have view : (xs.setIfInBounds i (Int32.ofNat d))[j]'hj = xs[j]'oldBound := by
        apply Option.some.inj
        rw [← Array.getElem?_eq_getElem hj, Array.getElem?_setIfInBounds_ne (Ne.symm same),
          Array.getElem?_eq_getElem oldBound]
      simpa only [view] using h.valid j oldBound
  · intro j after
    rw [Array.getElem?_setIfInBounds_ne (show i ≠ j by omega), h.suffix j (by omega)]

/-- A native in-range limb write is a point update on the natural digits. -/
public theorem digits_write {xs : Array Int32} {i d : Nat} (bound : i < xs.size) (digit : d < Limb.radix) :
    digits (xs.setIfInBounds i (.ofNat d)) = fun j => if j = i then d else digits xs j := by
  funext j
  by_cases same : j = i
  · subst j
    simp [digits, Array.getElem?_setIfInBounds_self_of_lt bound,
      Int32.toInt_ofNat_of_lt (show d < 2147483648 from by simp [Limb.radix] at digit; omega)]
  · simp [digits, same, Array.getElem?_setIfInBounds_ne (Ne.symm same)]

/-- This state transition changes only the first {lean}`width` limbs of one field. -/
@[expose] public def PrefixFrame {W : Type} (s t : Store W) (field : Nbt.Key) (width : Nat) : Prop :=
  t.world = s.world ∧ ∀ k p, (k ≠ .ofGlobal work ∨ ∀ i, i < width → Disjoint p (limbPath field i)) →
    t.select k p = s.select k p

/-- An unchanged state satisfies any prefix frame. -/
public theorem PrefixFrame.refl {W : Type} (s : Store W) (field : Nbt.Key) (width : Nat) : PrefixFrame s s field width :=
  ⟨rfl, fun _ _ _ => rfl⟩

/-- Two distinct nonnegative indices in workspace arrays never select the same tag. -/
public theorem limb_disjoint {a b : Nbt.Key} {i j : Nat} (h : i ≠ j) : Disjoint (limbPath a i) (limbPath b j) := by
  by_cases key : a = b
  · subst b
    exact .nested (.indices (Int.natCast_nonneg _) (Int.natCast_nonneg _) (h ∘ Int.ofNat.inj))
  · exact .keys key

/-- Extend the frame by appending one write at the next index. -/
public theorem PrefixFrame.snoc {W : Type} {s t u : Store W} {key : Nbt.Key} {n : Nat}
    (first : PrefixFrame s t key n) (last : t.Frames u (.ofGlobal work) (limbPath key n)) :
    PrefixFrame s u key (n+1) := by
  refine ⟨last.1.trans first.1, ?_⟩
  intro k p h
  rw [last.2 k p (h.imp id fun hi => hi n (by omega)), first.2 k p (h.imp id fun hi i hb => hi i (by omega))]

/-- A framed prefix write preserves all documents outside the workspace. -/
public theorem PrefixFrame.scratch {W : Type} {s t : Store W} {key : Nbt.Key} {n : Nat}
    (h : PrefixFrame s t key n) : ScratchFrame s t := by
  intro k other
  simpa only [Store.select_root] using h.2 k [] (.inl other)

/-- The next digit extends the prefix without affecting its lower normalized digits. -/
public theorem magnitude_snoc {ds : Nat → Nat} {n x : Nat} :
    magnitude (fun i => if i = n then x else ds i) (n+1) = magnitude ds n + x * Limb.radix^n := by
  have same (k : Nat) (hk : k ≤ n) : magnitude (fun i => if i = n then x else ds i) k = magnitude ds k := by
    induction k with
    | zero => rfl
    | succ k ih => simp [magnitude, ite_eq_right (show k ≠ n by omega), ih (by omega)]
  simp [magnitude, same n (Nat.le_refl _)]

private theorem bounded (ds : Nat → Nat) (n : Nat) (h : ∀ i, i < n → ds i < Limb.radix) :
    magnitude ds n < Limb.radix ^ n := by
  induction n with
  | zero => simp [magnitude]
  | succ n ih =>
    have low := ih (fun i hi => h i (by omega))
    have hi := h n (by omega)
    have high := Nat.mul_le_mul_right (Limb.radix ^ n) (show ds n + 1 ≤ Limb.radix by omega)
    simp only [magnitude, Nat.pow_succ]
    rw [Nat.add_mul, Nat.one_mul] at high
    rw [Nat.mul_comm (Limb.radix ^ n) Limb.radix]
    omega

/-- A normalized active prefix fits below its radix power. -/
public theorem magnitude_bound {xs : Array Int32} {n : Nat} (ok : LimbsOK xs) (size : n ≤ xs.size) :
    magnitude (digits xs) n < Limb.radix^n :=
  bounded _ _ fun _ hi => digit_bound ok (Nat.lt_of_lt_of_le hi size)

private theorem lt_at_high {ds es : Nat → Nat} {n : Nat}
    (bound : magnitude ds n < Limb.radix ^ n) (lt : ds n < es n) :
    magnitude ds (n + 1) < magnitude es (n + 1) := by
  have step := Nat.mul_le_mul_right (Limb.radix ^ n) (show ds n + 1 ≤ es n by omega)
  rw [Nat.add_mul, Nat.one_mul] at step
  simp only [magnitude]
  omega

/-- Signed result of comparing two unsigned, normalized magnitudes. -/
@[expose] public def ordering (x y : Nat) : Int32 := if x < y then -1 else if x = y then 0 else 1

private theorem observe_lt_digits {σ : Type} {ctx : Context σ} {a b : Val Int32} {n k : Nat}
    (x : observe ctx a = some (.i32 (.ofNat n))) (y : observe ctx b = some (.i32 (.ofNat k)))
    (hn : n < Limb.radix) (hk : k < Limb.radix) :
    observe ctx (I32.lt a b) = some (.bool (decide (n < k))) := by
  rw [observe_lt, x, y]
  change some (Value.bool (decide (Int32.ofNat n < Int32.ofNat k))) = _
  have na := Int32.toInt_ofNat_of_lt (n := n) (by simp [Limb.radix] at hn; omega)
  have nb := Int32.toInt_ofNat_of_lt (n := k) (by simp [Limb.radix] at hk; omega)
  simp [Int32.lt_iff_toInt_lt, na, nb]

private theorem exitWord {σ : Type} {m : Model σ} {ctx : Context σ} {s : σ}
    {w : Val Int32} {a : Int32} {target : Control.Internal.Target Int32 .any}
    {Q : PostCond (Value .i32) (Shape σ)} {K : Value .unit → Assertion (Shape σ)}
    (known : observe ctx w = some (.i32 a)) (result : (Q.1 (.i32 a) s).down) :
    Satisfies (denote m ctx ((Prog.pure w).bind fun x => (Control.Internal.leave target x : Prog .pure Unit)))
      (K, (onLeave target Q).2) s := by
  prog_let _ _ observed := known
  exact leave_wp observed result

/-- Compare two normalized arrays in the decoded workspace through the actual
{name}`Big.compare` builder. The operation leaves the entire state unchanged. -/
public theorem compare_wp {W : Type} {rely : Store W → Store W → Prop} {ctx : Context (Store W)}
    {s : Store W} {w : Work} {width : Nat} {Q : PostCond (Value .i32) (Shape (Store W))}
    (a b : LimbField) (view : s.view work = some w) (small : width ≤ 2147483648)
    (aBound : width ≤ (a.get w).size) (bBound : width ≤ (b.get w).size)
    (aNorm : LimbsOK (a.get w)) (bNorm : LimbsOK (b.get w))
    (next : (Q.1 (.i32 (ordering (magnitude (digits (a.get w)) width) (magnitude (digits (b.get w)) width))) s).down) :
    Satisfies (denote (Store.model rely) ctx (Big.compare (Nbt.Access.field a) (Nbt.Access.field b) width)) Q s := by
  induction width generalizing ctx Q with
  | zero =>
    rw [Big.compare, Big.compareWith, denote_weaken, denote_pure, observe_i32, satisfies_value]
    simpa [magnitude, ordering] using next
  | succ n ih =>
    rw [Big.compare, Big.compareWith, denote_castGrade]
    apply block_wp
    intro ca target _
    prog_bind
    apply read_digit_wp a view (by omega) (by omega) aNorm
    prog_intro cb x xSeen
    prog_bind
    apply read_digit_wp b view (by omega) (by omega) bNorm
    prog_intro cc y ySeen carrying [xSeen]
    prog_bind
    have da := digit_bound aNorm (show n < (a.get w).size by omega)
    have db := digit_bound bNorm (show n < (b.get w).size by omega)
    have gt := observe_lt_digits ySeen xSeen db da
    by_cases gtHigh : digits (b.get w) n < digits (a.get w) n
    · apply branch_wp (b := true) (by simpa only [gtHigh, decide_true] using gt)
      apply exitWord (observe_nat cc 1)
      have numeric := lt_at_high (magnitude_bound bNorm (by omega : n ≤ (b.get w).size)) gtHigh
      simpa [ordering, show ¬magnitude (digits (a.get w)) (n + 1) < magnitude (digits (b.get w)) (n + 1) by omega,
        show magnitude (digits (a.get w)) (n + 1) ≠ magnitude (digits (b.get w)) (n + 1) by omega] using next
    · apply branch_wp (b := false) (by simpa only [gtHigh, decide_false] using gt)
      prog_skip cd carrying [xSeen, ySeen]
      prog_bind
      have lt := observe_lt_digits xSeen ySeen da db
      by_cases ltHigh : digits (a.get w) n < digits (b.get w) n
      · apply branch_wp (b := true) (by simpa only [ltHigh, decide_true] using lt)
        apply exitWord (a := -1)
        · simp [Neg.neg, Value.word, observe_nat cd 1]
        · have numeric := lt_at_high (magnitude_bound aNorm (by omega : n ≤ (a.get w).size)) ltHigh
          simpa [ordering, numeric] using next
      · apply branch_wp (b := false) (by simpa only [ltHigh, decide_false] using lt)
        prog_skip ce
        have hiEqual : digits (a.get w) n = digits (b.get w) n := by omega
        have less : magnitude (digits (a.get w)) (n + 1) < magnitude (digits (b.get w)) (n + 1) ↔
            magnitude (digits (a.get w)) n < magnitude (digits (b.get w)) n := by
          simp only [magnitude, hiEqual]; omega
        have same : magnitude (digits (a.get w)) (n + 1) = magnitude (digits (b.get w)) (n + 1) ↔
            magnitude (digits (a.get w)) n = magnitude (digits (b.get w)) n := by
          simp only [magnitude, hiEqual]; omega
        apply ih (by omega) (by omega) (by omega)
        rw [onLeave_return]
        simpa [ordering, less, same] using next

end RsaLab.Verification
