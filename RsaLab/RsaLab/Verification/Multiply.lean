module

public import RsaLab.Verification.Row
public import RsaLab.Verification.Subtract
public import RsaLab.Verification.Publication
meta import Oria.Verification.Tactics

set_option doc.verso true
set_option linter.missingDocs true

namespace RsaLab.Verification

open Oria Oria.Verification Std.Do

private abbrev B := Limb.radix
private abbrev mag (xs : Array Int32) := magnitude (digits xs)
private abbrev zeros : Array Int32 := Array.replicate 20 0

private theorem accum_bound {a n old new d f : Nat} (aOK : a < n) (oldOK : old < 2*n)
    (dOK : d < B) (fOK : f < B) (step : B*new = old + d*a + f*n) : new < 2*n := by
  change d < 32768 at dOK
  change f < 32768 at fOK
  have lower := Nat.mul_le_mul (show d ≤ 32767 by omega) (show a ≤ n-1 by omega)
  have modulus := Nat.mul_le_mul_right n (show f ≤ 32767 by omega)
  change 32768*new = old + d*a + f*n at step
  omega

private theorem accum_mod {a n old new d f j pref : Nat} (step : B*new = old + d*a + f*n)
    (prior : (old*B^j)%n = (a*pref)%n) :
    (new*B^(j+1))%n = (a*(pref+d*B^j))%n := by
  have eq : new*B^(j+1) = old*B^j + a*(d*B^j) + (f*B^j)*n := by
    calc
      _ = (B*new)*B^j := by rw [Nat.pow_succ]; ac_rfl
      _ = _ := by rw [step]; grind
  rw [eq, Nat.add_mul_mod_self_right, ← Nat.mod_add_mod (old*B^j) n, prior, Nat.mod_add_mod, Nat.mul_add]

private theorem no_top {xs : Array Int32} {w : Nat} (short : mag xs (w+1) < B^w) :
    digits xs w = 0 ∧ mag xs (w+1) = mag xs w := by
  change mag xs w + digits xs w * B^w < B^w at short
  have zero : digits xs w = 0 := by
    by_cases h : digits xs w = 0
    · exact h
    · have lower := Nat.mul_le_mul_right (B^w) (show 1 ≤ digits xs w by omega)
      simp only [Nat.one_mul] at lower
      omega
  refine ⟨zero, ?_⟩
  change mag xs w + digits xs w * B^w = mag xs w
  simp [zero]

private theorem zeros_ok : LimbsOK zeros := by
  intro i hi
  have eq : zeros[i] = (0 : Int32) := by simp [zeros]
  rw [eq]
  decide

private theorem zeros_mag (k : Nat) : mag zeros k = 0 := by
  have each (i : Nat) : digits zeros i = 0 := by
    by_cases hi : i < 20 <;> simp [zeros, digits, hi]
  induction k with
  | zero => rfl
  | succ i ih =>
    change mag zeros i + digits zeros i * B^i = 0
    simp [each, ih]

private theorem check_exit {W : Type} {c : Context (Store W)} {index : Val Int32} {i w : Nat}
    (known : observe c index = some (.i32 (.ofNat i))) (hi : i ≤ w) (small : w ≤ 18) :
    observe c (I32.le (Big.index w) index) = some (.bool (decide (w ≤ i))) := by
  rw [observe_le, Big.index, observe_i32, known]
  change some (Value.bool (decide (Int32.ofNat w ≤ Int32.ofNat i))) = _
  simp [Int32.le_iff_toInt_le, Int32.toInt_ofNat_of_lt (show w < 2147483648 by omega),
    Int32.toInt_ofNat_of_lt (show i < 2147483648 by omega)]

private theorem add_index {W : Type} {c : Context (Store W)} {index : Val Int32} {i : Nat}
    (known : observe c index = some (.i32 (.ofNat i))) : observe c (index+1) = some (.i32 (.ofNat (i+1))) := by
  simp [HAdd.hAdd, seq_eq_bind_map, known, Value.word]
  exact (Int32.ofNat_add _ _).symm

private def LoopState {W : Type} (w : Work) (width i : Nat) (s : Store W) : Prop :=
  ∃ t, Resident w.t width s {w with t := t} ∧ t.size = 20 ∧ LimbsOK t ∧
    mag t (width+1) < 2 * mag w.n width ∧
    (mag t (width+1) * B^i) % mag w.n width = (mag w.a width * mag w.b i) % mag w.n width ∧ CounterPresent s

/-- The published Montgomery result, including the unchanged workspace fields and
the exact prefix copied into the result buffer. -/
public structure ProductOK (before after : Work) (width : Nat) : Prop where
  /-- Only the accumulator and result arrays differ from the input. -/
  frame : after = {before with t := after.t, r := after.r}
  /-- The prepared modulus can be used by another multiplication. -/
  prepared : ModPrepared after width
  /-- The accumulator is a normalized limb array. -/
  normalized : LimbsOK after.t
  /-- The accumulator represents an integer below the modulus. -/
  reduced : magnitude (digits after.t) width < magnitude (digits before.n) width
  /-- The returned accumulator times the radix power is the input product modulo the modulus. -/
  congruence : (magnitude (digits after.t) width * Limb.radix^width) % magnitude (digits before.n) width =
    (magnitude (digits before.a) width * magnitude (digits before.b) width) % magnitude (digits before.n) width
  /-- Publication copies all eighteen result words in little-endian order. -/
  published (i : Nat) (h : i < 18) : after.r[i]? = after.t[i]?

/-- The published result prefix has the same magnitude as the reduced accumulator. -/
public theorem ProductOK.result_matches {before after : Work} {width : Nat} (h : ProductOK before after width) :
    magnitude (digits after.r) width = magnitude (digits after.t) width := by
  apply magnitude_congr
  intro i hi
  have small := h.prepared.1.widthOK.2
  simp only [digits, h.published i (Nat.lt_of_lt_of_le hi small)]

private theorem sub_value {a n result borrow radix : Nat} (comp : n ≤ a) (bounded : result < radix)
    (b : borrow < 2) (h : (a : Int) - n = (result : Int) - borrow * radix) : result = a-n := by
  have zero : borrow = 0 := by
    by_cases h0 : borrow = 0
    · exact h0
    · have one : borrow = 1 := by omega
      rw [one] at h
      simp at h
      omega
  rw [zero] at h
  simp at h
  omega

private theorem obs_guard {W : Type} {c : Context (Store W)} {top cmp : Val Int32} {T N : Nat}
    (ht : observe c top = some (.i32 0)) (hc : observe c cmp = some (.i32 (ordering T N))) :
    observe c (Oria.Bool.or (I32.lt (0 : Val Int32) top) (I32.le (0 : Val Int32) cmp)) =
      some (.bool (decide (N ≤ T))) := by
  rw [observe_or, observe_lt, observe_le, observe_nat c 0, ht, hc]
  by_cases lt : T < N
  · simp [ordering, lt, Nat.not_le_of_gt lt, Value.flag, Value.word, seq_eq_bind_map]
  · by_cases eq : T = N <;> simp [ordering, lt, eq, Nat.le_of_not_gt lt, Value.flag, Value.word, seq_eq_bind_map]

/-- Total source correctness for the actual CIOS multiplication. The scheduler may
interfere at every row, subject to the workspace and counter rely relation. -/
public theorem multiply_wp {W : Type} {ctx : Context (Store W)} {s : Store W} {w : Work} {width : Nat}
    (view : s.view work = some w) (ready : ModPrepared w width) (aOK : LimbsOK w.a) (bOK : LimbsOK w.b)
    (aLess : magnitude (digits w.a) width < magnitude (digits w.n) width)
    (meter : CounterPresent s) (bound : width < ctx.recursionDepth) :
    Satisfies (denote (Store.model JobRely) ctx (Montgomery.multiply width))
      (returning fun _ u => ∃ w', u.view work = some w' ∧ ProductOK w w' width ∧ CounterPresent u) s := by
  have prepared := ready
  obtain ⟨shape, nOK, nPos, padded, _, _, _⟩ := prepared
  obtain ⟨pos, cap⟩ := shape.widthOK
  obtain ⟨aSize, bSize, nSize⟩ := shape.operands
  rw [Montgomery.multiply]
  prog_bind
  apply beginProduct_wp view cap aSize nSize
  intro initial seen framed
  have firstMeter := framed.counter meter
  intro start unit ext unused
  have fuelEnough : width < start.recursionDepth := by rw [ext.recursionDepth]; exact bound
  try simp only [denote_castGrade]
  apply bind_normal_wp (fun _ t => LoopState w width width t)
  · try simp only [denote_castGrade]
    let inv (fuel : Nat) (v : Value .i32) (t : Store W) :=
      ∃ i : Nat, i ≤ width ∧ width-i < fuel ∧ v.word = Int32.ofNat i ∧ LoopState w width i t
    apply fix1_wp inv (observe_nat start 0)
    · refine ⟨0, by omega, by omega, rfl, zeros, seen, rfl, zeros_ok, ?_, ?_, firstMeter⟩
      · change mag zeros (width+1) < 2 * mag w.n width
        rw [zeros_mag]
        exact Nat.mul_pos (by decide) (Nat.lt_trans (by decide) nPos)
      · simp [zeros_mag, magnitude]
    · rintro _ _ ⟨i, _, impossible, _, _⟩
      omega
    · intro fuel scope recur index value state _ observed invariant ih
      obtain ⟨i, le, remaining, valueIs, acc, atEntry, len, norm, accum, congruence, counter⟩ := invariant
      cases value with | i32 v =>
        change v = Int32.ofNat i at valueIs
        subst v
        try simp only [denote_castGrade]
        apply block_wp
        intro inside target opened
        have seen := observe_extends opened observed
        prog_bind
        have cond := check_exit seen le cap
        by_cases last : width ≤ i
        · apply branch_wp (b := true) (by simpa only [last, decide_true] using cond)
          prog_let atReturn result resultSeen := observe_unit inside
          apply leave_wp resultSeen
          have endIndex : i = width := by omega
          exact ⟨acc, atEntry, len, norm, accum, by simpa only [endIndex] using congruence, counter⟩
        · apply branch_wp (b := false) (by simpa only [last, decide_false] using cond)
          change Satisfies (denote (Store.model JobRely) inside (Prog.pure Val.unit)) _ state
          rw [denote_pure, observe_unit, satisfies_value]
          intro beforePause _ e1 _
          prog_bind
          apply checkpoint_wp ⟨state, (Store.model_resume JobRely false state state).mpr (.refl _)⟩
          intro resumed step
          have interference := (Store.model_resume JobRely false state resumed).mp step
          have atResume := atEntry.resume interference
          have stableMeter := interference.2.1 counter
          intro beforeRow _ e2 _
          prog_bind
          have indexSeen := observe_extends (e2.trans e1) seen
          apply row_wp atResume (ready.with_t (len.trans shape.carry.symm)) aOK bOK norm (by omega) indexSeen
          intro advanced out factor atNext fOK footprint _ rowEquation fr
          intro atTail _ e3 _
          try simp only [denote_castGrade]
          apply within_block target
          apply ih atTail (index+1) (.i32 (.ofNat (i+1))) advanced (e3.trans (e2.trans (e1.trans opened)))
            (add_index (observe_extends e3 indexSeen))
          refine ⟨i+1, by omega, by omega, rfl, out, atNext, footprint.size.trans len, footprint.valid, ?_, ?_,
            fr.counter stableMeter⟩
          · exact accum_bound aLess accum (digit_bound bOK (by omega : i < w.b.size)) fOK rowEquation
          · apply accum_mod rowEquation congruence
  · intro _ state looped afterLoop skipped ext skippedSeen
    obtain ⟨acc, resident, len, norm, accum, congruence, oldCounter⟩ := looped
    prog_bind
    apply flush_wp resident shape.carry
    intro flushed decoded frame
    have counter := frame.counter oldCounter
    prog_intro afterFlush _ _
    let T := mag acc width
    let N := mag w.n width
    have ⟨top0, lowOnly⟩ := no_top (Nat.lt_trans accum padded)
    have short : T < 2*N := by
      change mag acc (width+1) < 2*N at accum
      rwa [lowOnly] at accum
    change (mag acc (width+1)*B^width)%N = (mag w.a width*mag w.b width)%N at congruence
    rw [lowOnly] at congruence
    have slot : width < acc.size := by omega
    prog_bind
    simp only [Work.Nbt.t.access]
    apply read_digit_wp Work.Nbt.t.focus decoded (by omega) (by simpa only [Work.Nbt.t.get] using slot)
      (by simpa only [Work.Nbt.t.get] using norm)
    prog_intro c top topSeen
    simp only [Work.Nbt.t.get, top0] at topSeen
    prog_bind
    simp only [Work.Nbt.n.access]
    apply compare_wp Work.Nbt.t.focus Work.Nbt.n.focus decoded (by omega)
      (by simp only [Work.Nbt.t.get]; omega) (by simpa only [Work.Nbt.n.get] using nSize)
      (by simpa only [Work.Nbt.t.get] using norm) (by simpa only [Work.Nbt.n.get] using nOK)
    prog_intro cc cmp cmpSeen carrying [topSeen]
    simp only [Work.Nbt.n.get, Work.Nbt.t.get] at cmpSeen
    let Reduced (_ : Value .unit) (u : Store W) : Prop :=
      ∃ out, u.view work = some {w with t := out} ∧ out.size = 20 ∧ LimbsOK out ∧
        mag out width = T % N ∧ CounterPresent u
    apply bind_normal_wp Reduced
    · try simp only [denote_castGrade]
      have cond : observe cc (Oria.Bool.or (I32.lt (0 : Val Int32) top) (I32.le (0 : Val Int32) cmp)) =
          some (.bool (decide (N ≤ T))) := obs_guard topSeen cmpSeen
      by_cases subtract : N ≤ T
      · apply branch_wp (b := true) (by simpa only [subtract, decide_true] using cond)
        prog_bind
        apply subtract_wp Work.Nbt.t.focus Work.Nbt.n.focus Work.Nbt.t.focus decoded (by omega)
          (by simp only [Work.Nbt.t.get]; omega) (by simpa only [Work.Nbt.n.get] using nSize)
          (by simp only [Work.Nbt.t.get]; omega)
          (by simpa only [Work.Nbt.t.get] using norm) (by simpa only [Work.Nbt.n.get] using nOK)
          (by simpa only [Work.Nbt.t.get] using norm)
        intro u out borrow borrowOK cut region difference frame
        simp only [Work.Nbt.n.get, Work.Nbt.t.get] at region difference
        simp only [Work.Nbt.t.set] at cut
        have outLen := region.size.trans len
        have outBound := magnitude_bound region.valid (show width ≤ out.size by omega)
        have delta := sub_value subtract outBound borrowOK difference
        have modEq : mag out width = T % N := by
          have reduced := (Nat.mod_eq_sub_mod subtract).trans (Nat.mod_eq_of_lt (by omega : T-N < N))
          exact delta.trans reduced.symm
        prog_intro afterSub _ _
        have outSlot : width < out.size := by omega
        apply write_limb_wp Work.Nbt.t.focus cut (by omega) (by simpa only [Work.Nbt.t.get] using outSlot)
          (observe_nat afterSub 0)
        intro done written framed
        have high : out[width]? = some (0 : Int32) := by
          rw [region.suffix width (Nat.le_refl _), Array.getElem?_eq_getElem slot, ← word_of_digit norm slot, top0]
          rfl
        have same : out.setIfInBounds width (Int32.ofNat 0) = out := by
          rw [Array.setIfInBounds, dite_eq_left outSlot]
          have value : out[width] = Int32.ofNat 0 := Option.some.inj ((Array.getElem?_eq_getElem outSlot).symm.trans high)
          rw [← value, Array.set_getElem_self]
        exact ⟨out, by simpa only [Work.Nbt.t.get, Work.Nbt.t.set, same] using written,
          outLen, region.valid, modEq, (ScratchFrame.write framed).counter (frame.scratch.counter counter)⟩
      · apply branch_wp (b := false) (by simpa only [subtract, decide_false] using cond)
        change Satisfies (denote (Store.model JobRely) cc (Prog.pure Val.unit)) (returning Reduced) flushed
        rw [denote_pure, observe_unit, satisfies_value]
        exact ⟨acc, decoded, len, norm, (Nat.mod_eq_of_lt (by omega : T < N)).symm, counter⟩
    · intro _ reduced ⟨out, atReduction, size, outNorm, exactMod, countOK⟩ afterCond _ _ _
      prog_bind
      apply copyResult_wp atReduction (by decide) (show 18 ≤ out.size by omega)
        (show 18 ≤ w.r.size by rw [shape.result]; exact Nat.le_refl _)
      intro copied result atCopy resultLen copiedPrefix copyFrame
      prog_intro afterCopy _ _
      prog_bind
      apply readCounter_wp (by simp) (copyFrame.counter countOK)
      intro n present
      prog_intro afterRead counter readSeen
      have inc : observe afterRead (counter+1) = some (.i32 (n+1)) := by
        simp [HAdd.hAdd, seq_eq_bind_map, readSeen, Value.word]
      apply incrementCounter_wp (by simp) present inc
      intro done sameWork keptMeter
      refine ⟨{w with t := out, r := result}, sameWork.trans atCopy, ⟨rfl, ?_, outNorm, ?_, ?_, copiedPrefix⟩, keptMeter⟩
      · exact (ready.with_t (size.trans shape.carry.symm)).with_r resultLen
      · change mag out width < N
        rw [exactMod]
        exact Nat.mod_lt _ (Nat.lt_trans (by decide) nPos)
      · change (mag out width * B^width)%N = (mag w.a width * mag w.b width)%N
        rw [exactMod, Nat.mod_mul_mod]
        exact congruence

/-- Closed source contract for the registered 256-bit Montgomery entry point. -/
public theorem mul256_correct {W : Type} {s : Store W} {w : Work}
    (view : s.view work = some w) (ready : ModPrepared w 18) (aOK : LimbsOK w.a) (bOK : LimbsOK w.b)
    (aLess : magnitude (digits w.a) 18 < magnitude (digits w.n) 18) (meter : CounterPresent s) :
    Triple (denote (Store.model JobRely) (Context.empty (Store W)) Montgomery.mul256)
      (assertion (· = s)) (returning fun _ u => ∃ w', u.view work = some w' ∧ ProductOK w w' 18 ∧ CounterPresent u) := by
  intro before eq
  subst before
  rw [Montgomery.mul256]
  exact multiply_wp view ready aOK bOK aLess meter (by simp)

/-- A caller using the installed compiler recipe obtains the same closed source contract. -/
public theorem mul256_call_correct {W : Type} {s : Store W} {w : Work}
    (view : s.view work = some w) (ready : ModPrepared w 18) (aOK : LimbsOK w.a) (bOK : LimbsOK w.b)
    (aLess : magnitude (digits w.a) 18 < magnitude (digits w.n) 18) (meter : CounterPresent s) :
    Triple (denote ((Store.model JobRely).withDefinition Montgomery.mul256.recipe)
      (Context.empty (Store W)) Montgomery.mul256.call)
      (assertion (· = s)) (returning fun _ u => ∃ w', u.view work = some w' ∧ ProductOK w w' 18 ∧ CounterPresent u) := by
  intro before eq
  subst before
  let m : Model (Store W) := Store.model JobRely
  let installed := m.withDefinition Montgomery.mul256.recipe
  have call := Montgomery.mul256.call.denote (Store W) installed (Context.empty (Store W))
  refine call.symm ▸ ?_
  have applied := installed.callAction_known Montgomery.mul256.ref (.nil : Args Value Montgomery.mul256.signature.args)
  change installed.callAction Montgomery.mul256.ref .nil = _ at applied
  refine applied.symm ▸ ?_
  apply Model.withDefinition_closed_wp m 1024 Montgomery.mul256.defined
  exact (mul256_correct view ready aOK bOK aLess meter) s rfl

end RsaLab.Verification
