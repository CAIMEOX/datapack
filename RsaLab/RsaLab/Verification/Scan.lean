module

public import RsaLab.Montgomery
public import RsaLab.Verification.Limb
public import RsaLab.Verification.Resident
meta import Oria.Verification.Tactics

set_option doc.verso true
set_option linter.missingDocs true

namespace RsaLab.Verification

open Oria Oria.Verification Std.Do

private abbrev B := Limb.radix

private theorem mul_step {a t r : Nat → Nat} {j b c : Nat}
    (prior : b * magnitude a j + magnitude t j = magnitude r j + c * B^j) :
    let sum := Limb.sum (a j) b (t j) c
    let ds := fun i => if i = j then sum % B else r i
    b * magnitude a (j+1) + magnitude t (j+1) = magnitude ds (j+1) + (sum / B) * B^(j+1) := by
  dsimp only
  rw [magnitude_snoc, Nat.pow_succ]
  simp only [magnitude]
  have equation := Limb.reconstruct (a j) b (t j) c
  change Limb.sum (a j) b (t j) c % B + B * (Limb.sum (a j) b (t j) c / B) =
    a j * b + t j + c at equation
  grind

private theorem mac_digit {σ : Type} {ctx : Context σ} {x : Val Limb.Carry} {d n : Nat}
    (h : observe ctx x = some (carryValue (.ofNat d) (.ofNat n))) :
    observe ctx x.digit = some (.i32 (.ofNat d)) := by
  refine (Limb.Carry.Obj.Field.digit.observe σ ctx x).trans ?_
  rw [h]
  change (Value.data _ _).field (.data _) _ = _
  rw [Value.field_data]
  rfl

private theorem mac_carry {σ : Type} {ctx : Context σ} {x : Val Limb.Carry} {d n : Nat}
    (h : observe ctx x = some (carryValue (.ofNat d) (.ofNat n))) :
    observe ctx x.carry = some (.i32 (.ofNat n)) := by
  refine (Limb.Carry.Obj.Field.carry.observe σ ctx x).trans ?_
  rw [h]
  change (Value.data _ _).field (.data _) _ = _
  rw [Value.field_data]
  rfl

/-- The product scan preserves the decoded workspace except for the written prefix
of the accumulator. The carry and normalized written digits reconstruct the sum. -/
public theorem multiplyScan_wp {W : Type} {rely : Store W → Store W → Prop} {ctx : Context (Store W)}
    {s : Store W} {w : Work} {bi : Val Int32} {b width : Nat}
    {Q : PostCond (Value .i32) (Shape (Store W))}
    {cold : Array Int32} {lanes : Nat} (view : Resident cold lanes s w) (small : width ≤ lanes) (aSize : width ≤ w.a.size) (tSize : width ≤ w.t.size)
    (as : LimbsOK w.a) (ts : LimbsOK w.t)
    (bSeen : observe ctx bi = some (.i32 (.ofNat b))) (bOk : b < Limb.radix)
    (next : ∀ u out (c : Nat), Resident cold lanes u { w with t := out } → c < Limb.radix →
      PrefixUpdate w.t out width →
      b * magnitude (digits w.a) width + magnitude (digits w.t) width =
        magnitude (digits out) width + c * Limb.radix^width →
      ScratchFrame s u → (Q.1 (.i32 (.ofNat c)) u).down) :
    Satisfies (denote (Store.model rely) ctx (Montgomery.multiplyScan bi width)) Q s := by
  induction width generalizing ctx Q with
  | zero =>
    rw [Montgomery.multiplyScan, denote_weaken, denote_pure, observe_i32, satisfies_value]
    exact next s w.t 0 view (by decide) (.refl ts _) (by simp [magnitude]) (.refl _ _)
  | succ j ih =>
    rw [Montgomery.multiplyScan]
    prog_bind
    apply ih (by omega) (by omega) (by omega) bSeen
    intro u out c decoded cOk region sumEq frame
    prog_intro cc carry cSeen carrying [bSeen]
    prog_bind
    apply resident_digit_wp Words.a (by have := decoded.input.capacity; omega) (decoded.input.left j (by omega))
      (show j < w.a.size by omega) as
    prog_intro ca a aSeen carrying [bSeen, cSeen]
    prog_bind
    have inRange : j < out.size := by rw [region.size]; omega
    apply resident_digit_wp Words.t (by have := decoded.input.capacity; omega) (by rw [decoded.carry]) inRange region.valid
    prog_intro ct t tSeen carrying [aSeen, bSeen, cSeen]
    have oldDigit : digits out j = digits w.t j := by simp [digits, region.suffix j (by omega)]
    rw [oldDigit] at tSeen
    prog_bind
    have aOk := digit_bound as (i := j) (by omega)
    have tOk := digit_bound ts (i := j) (by omega)
    apply mac_wp aSeen bSeen tSeen cSeen aOk bOk tOk cOk
    prog_intro cm mac macSeen
    prog_bind
    let sum := Limb.sum (digits w.a j) b (digits w.t j) c
    obtain ⟨low, high⟩ := Limb.carry_closed aOk bOk tOk cOk
    apply resident_put_wp decoded (by have := decoded.input.capacity; omega) (mac_digit macSeen)
    intro v written framed
    prog_intro done _ _ carrying [macSeen]
    erw [denote_pure, mac_carry macSeen, satisfies_value]
    apply next v (out.setIfInBounds j (.ofNat (sum % B))) (sum / B)
    · exact written
    · exact high
    · exact region.snoc inRange low
    · rw [digits_write inRange low]
      exact mul_step sumEq
    · exact frame.trans framed

private theorem reduce_step {a t r : Nat → Nat} {j b c low : Nat} (nonzero : 0 < j)
    (prior : b * magnitude a j + magnitude t j = low + B * magnitude r (j-1) + c * B^j) :
    let sum := Limb.sum (a j) b (t j) c
    let ds := fun i => if i = j-1 then sum % B else r i
    b * magnitude a (j+1) + magnitude t (j+1) =
      low + B * magnitude ds j + (sum / B) * B^(j+1) := by
  dsimp only
  have shift : (j - 1).succ = j := by omega
  have power : B * B^(j-1) = B^j := by rw [Nat.mul_comm, ← Nat.pow_succ, shift]
  have updated : magnitude (fun i => if i = j - 1 then Limb.sum (a j) b (t j) c % B else r i) j =
      magnitude r (j-1) + (Limb.sum (a j) b (t j) c % B) * B^(j-1) := by
    exact (congrArg (magnitude _) shift.symm).trans magnitude_snoc
  rw [updated, Nat.pow_succ]
  simp only [magnitude]
  have equation := Limb.reconstruct (a j) b (t j) c
  change Limb.sum (a j) b (t j) c % B + B * (Limb.sum (a j) b (t j) c / B) =
    a j * b + t j + c at equation
  grind

/-- The reduction scan adds a modulus multiple, drops the low digit and shifts
the written prefix. Its decoded record and discarded digit are available to the caller. -/
public theorem reduceScan_wp {W : Type} {rely : Store W → Store W → Prop} {ctx : Context (Store W)}
    {s : Store W} {w : Work} {operand : Val Int32} {b width : Nat}
    {Q : PostCond (Value .i32) (Shape (Store W))}
    {cold : Array Int32} {lanes : Nat} (view : Resident cold lanes s w) (small : width ≤ lanes) (nSize : width ≤ w.n.size) (tSize : width ≤ w.t.size)
    (ns : LimbsOK w.n) (ts : LimbsOK w.t)
    (bSeen : observe ctx operand = some (.i32 (.ofNat b))) (bOk : b < Limb.radix)
    (next : ∀ u out (c low : Nat), Resident cold lanes u { w with t := out } → c < Limb.radix → low < Limb.radix →
      PrefixUpdate w.t out (width-1) →
      b * magnitude (digits w.n) width + magnitude (digits w.t) width =
        low + Limb.radix * magnitude (digits out) (width-1) + c * Limb.radix^width →
      ScratchFrame s u → (Q.1 (.i32 (.ofNat c)) u).down) :
    Satisfies (denote (Store.model rely) ctx (Montgomery.reduceScan operand width)) Q s := by
  induction width generalizing ctx Q with
  | zero =>
    rw [Montgomery.reduceScan, denote_weaken, denote_pure, observe_i32, satisfies_value]
    exact next s w.t 0 0 view (by decide) (by decide) (.refl ts _) (by simp [magnitude]) (.refl _ _)
  | succ j ih =>
    rw [Montgomery.reduceScan]
    prog_bind
    apply ih (by omega) (by omega) (by omega) bSeen
    intro u out c dropped decoded cOk lowOK region sumEq frame
    prog_intro cc carry cSeen carrying [bSeen]
    prog_bind
    apply resident_digit_wp Words.n (by have := decoded.input.capacity; omega) (decoded.input.modulus j (by omega))
      (show j < w.n.size by omega) ns
    prog_intro cn n nSeen carrying [bSeen, cSeen]
    prog_bind
    have inRange : j < out.size := by rw [region.size]; omega
    apply resident_digit_wp Words.t (by have := decoded.input.capacity; omega) (by rw [decoded.carry]) inRange region.valid
    prog_intro ct t tSeen carrying [nSeen, bSeen, cSeen]
    have oldDigit : digits out j = digits w.t j := by simp [digits, region.suffix j (by omega)]
    rw [oldDigit] at tSeen
    prog_bind
    have nOk := digit_bound ns (i := j) (by omega)
    have tOk := digit_bound ts (i := j) (by omega)
    apply mac_wp nSeen bSeen tSeen cSeen nOk bOk tOk cOk
    prog_intro cm mac macSeen
    prog_bind
    obtain ⟨lo, high⟩ := Limb.carry_closed nOk bOk tOk cOk
    cases j with
    | zero =>
      simp only [Nat.lt_irrefl, ite_false, denote_weaken]
      rw [denote_pure, observe_unit, satisfies_value]
      prog_intro done _ _ carrying [macSeen]
      rw [denote_pure, mac_carry macSeen, satisfies_value]
      have noCarry : c = 0 := by simp [magnitude] at sumEq; omega
      let sum := Limb.sum (digits w.n 0) b (digits w.t 0) c
      apply next u out (sum / B) (sum % B) decoded high lo region _ frame
      have recombine := Limb.reconstruct (digits w.n 0) b (digits w.t 0) c
      simp only [magnitude, Nat.pow_zero, Nat.pow_one, Nat.mul_one, Nat.add_zero, Nat.zero_add, Nat.mul_zero, Nat.reduceSub]
      change b * digits w.n 0 + digits w.t 0 = sum % B + sum / B * B
      change sum % B + B * (sum / B) = _ at recombine
      rw [Nat.mul_comm (sum / B), recombine, noCarry]
      simp [Limb.sum, Nat.mul_comm]
    | succ k =>
      simp only [Nat.zero_lt_succ, ite_true, denote_weaken]
      have atWrite : k < out.size := by omega
      apply resident_put_wp (i := k) decoded (by have := decoded.input.capacity; omega) (mac_digit macSeen)
      intro v written framed
      prog_intro done _ _ carrying [macSeen]
      rw [denote_pure, mac_carry macSeen, satisfies_value]
      let sum := Limb.sum (digits w.n (k + 1)) b (digits w.t (k + 1)) c
      apply next v (out.setIfInBounds k (.ofNat (sum % B))) (sum / B) dropped
      · exact written
      · exact high
      · exact lowOK
      · exact region.snoc atWrite lo
      · rw [digits_write atWrite lo]
        exact reduce_step (Nat.zero_lt_succ k) sumEq
      · exact frame.trans framed

end RsaLab.Verification
