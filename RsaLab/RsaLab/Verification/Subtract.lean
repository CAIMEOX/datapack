module

public import RsaLab.Verification.Work
meta import Oria.Verification.Tactics

set_option doc.verso true
set_option linter.missingDocs true

namespace RsaLab.Verification

open Oria Oria.Verification Std.Do

private abbrev B : Int := 32768

private def difference (x y carry : Nat) : Int := (x : Int) - y - carry

private theorem diffRange {x y carry : Nat} (hx : x < Limb.radix) (hy : y < Limb.radix)
    (hc : carry < 2) : -32768 ≤ difference x y carry ∧ difference x y carry < 32768 := by
  simp only [Limb.radix] at hx hy
  unfold difference
  omega

private theorem observeDiff {σ : Type} {ctx : Context σ} {v w c : Val Int32} {x y borrow : Nat}
    (hv : observe ctx v = some (.i32 (.ofNat x))) (hw : observe ctx w = some (.i32 (.ofNat y)))
    (hc : observe ctx c = some (.i32 (.ofNat borrow))) :
    observe ctx (v - w - c) = some (.i32 (.ofInt (difference x y borrow))) := by
  simp [HSub.hSub, seq_eq_bind_map, hv, hw, hc, Value.word]
  change Int32.ofInt (Int.ofNat x) - Int32.ofInt (Int.ofNat y) - Int32.ofInt (Int.ofNat borrow) = _
  rw [← Int32.ofInt_sub, ← Int32.ofInt_sub]
  rfl

private theorem numeric_next {n borrow carry nd : Nat} {dst a b : Nat → Nat}
    (lower : (magnitude a n : Int) - magnitude b n = (magnitude dst n : Int) - borrow * (Limb.radix^n : Nat))
    (digit : difference (a n) (b n) borrow = (nd : Int) - carry * B) :
    let out := fun i => if i = n then nd else dst i
    (magnitude a (n+1) : Int) - magnitude b (n+1) = (magnitude out (n+1) : Int) - carry * (Limb.radix^(n+1) : Nat) := by
  dsimp only
  rw [magnitude_snoc]
  simp only [magnitude, Int.natCast_add, Int.natCast_mul, Nat.pow_succ]
  change (magnitude a n : Int) + (a n : Int) * (Limb.radix ^ n : Nat) -
      ((magnitude b n : Int) + (b n : Int) * (Limb.radix ^ n : Nat)) =
    (magnitude dst n : Int) + (nd : Int) * (Limb.radix ^ n : Nat) - (carry : Int) * ((Limb.radix ^ n : Nat) * B)
  unfold difference at digit
  grind

private theorem framed_digit_wp {W : Type} {rely : Store W → Store W → Prop} {ctx : Context (Store W)}
    {s t : Store W} {w : Work} {key : Nbt.Key} {n i : Nat} (f : LimbField)
    (view : s.view work = some w) (frame : PrefixFrame s t key n) (above : n ≤ i)
    (small : i < 2147483648) (bound : i < (f.get w).size) (norm : LimbsOK (f.get w))
    {Q : PostCond (Value .i32) (Shape (Store W))}
    (next : (Q.1 (.i32 (.ofNat (digits (f.get w) i))) t).down) :
    Satisfies (denote (Store.model rely) ctx (Big.read (Nbt.Access.field f) i)) Q t := by
  rw [Big.read]
  apply readI32_view_wp (word := .ofNat (digits (f.get w) i)) _ next
  have addr := limb_address ctx f i small
  rw [Store.viewAt_int_iff addr, frame.2 _ _ (.inr fun j hj => limb_disjoint (by omega))]
  exact (Store.viewAt_int_iff addr).mp (by
    rw [limb_view ctx f view i small, Array.getElem?_eq_getElem bound, word_of_digit norm bound])

/-- The real little-endian subtraction writes the exact modular difference and returns
the final borrow. The decoded destination update and the native prefix frame hold even
when the destination aliases an input. -/
public theorem subtract_wp {W : Type} {rely : Store W → Store W → Prop} {ctx : Context (Store W)}
    {s : Store W} {w : Work} {width : Nat} {Q : PostCond (Value .i32) (Shape (Store W))}
    (a b dst : LimbField) (view : s.view work = some w) (small : width ≤ 2147483648)
    (aSize : width ≤ (a.get w).size) (bSize : width ≤ (b.get w).size) (dSize : width ≤ (dst.get w).size)
    (aNorm : LimbsOK (a.get w)) (bNorm : LimbsOK (b.get w)) (dNorm : LimbsOK (dst.get w))
    (next : ∀ t out (borrow : Nat), borrow < 2 → t.view work = some (dst.set w out) →
      PrefixUpdate (dst.get w) out width →
      (magnitude (digits (a.get w)) width : Int) - magnitude (digits (b.get w)) width =
        (magnitude (digits out) width : Int) - borrow * (Limb.radix^width : Nat) →
      PrefixFrame s t dst.key width → (Q.1 (.i32 (.ofNat borrow)) t).down) :
    Satisfies (denote (Store.model rely) ctx
      (Big.subtract (Nbt.Access.field a) (Nbt.Access.field b) (Nbt.Access.field dst) width)) Q s := by
  induction width generalizing ctx Q with
  | zero =>
    rw [Big.subtract, Big.subtractWith, denote_weaken, denote_pure, observe_i32, satisfies_value]
    exact next s (dst.get w) 0 (by decide) (by simpa only [dst.set_get] using view)
      (.refl dNorm _) (by simp [magnitude]) (.refl _ _ _)
  | succ n ih =>
    rw [Big.subtract, Big.subtractWith]
    prog_bind
    apply ih (by omega) (by omega) (by omega) (by omega)
    intro t out borrow borrowOK decoded region arithmetic frame
    prog_intro c carry carrySeen
    prog_bind
    apply framed_digit_wp a view frame (Nat.le_refl _) (by omega) (by omega) aNorm
    prog_intro cx x xSeen carrying [carrySeen]
    prog_bind
    apply framed_digit_wp b view frame (Nat.le_refl _) (by omega) (by omega) bNorm
    prog_intro cy y ySeen carrying [xSeen, carrySeen]
    prog_let cd d dSeen := observeDiff xSeen ySeen carrySeen
    let diff := difference (digits (a.get w) n) (digits (b.get w) n) borrow
    have dd : observe cd d = some (.i32 (.ofInt diff)) := dSeen
    have range : -32768 ≤ diff ∧ diff < 32768 :=
      diffRange (digit_bound aNorm (by omega)) (digit_bound bNorm (by omega)) borrowOK
    have fits : (Int32.ofInt diff).toInt = diff := Int32.toInt_ofInt_of_le (by omega) (by omega)
    have test : observe cd (I32.lt d (0 : Val Int32)) = some (.bool (decide (diff < 0))) := by
      rw [observe_lt, dd, observe_nat cd 0]
      change some (Value.bool (decide (Int32.ofInt diff < (0:Int32)))) = _
      simp [Int32.lt_iff_toInt_lt, fits]
    have iBound : n < out.size := by rw [region.size]; omega
    have finish (src : Val Int32) (digit flag : Nat) (obs : observe cd src = some (.i32 (.ofNat digit)))
        (valid : digit < Limb.radix) (flagOK : flag < 2) (relation : diff = (digit : Int) - flag * B)
        {K : PostCond (Value .unit) (Shape (Store W))}
        (ret : ∀ u, (Q.1 (.i32 (.ofNat flag)) u).down → (K.1 .unit u).down) :
        Satisfies (denote (Store.model rely) cd (Big.put (Nbt.Access.field dst) n src)) K t := by
      apply write_limb_wp dst decoded (by omega) (by simpa only [dst.get_set] using iBound) obs
      intro u written h
      simp only [dst.get_set, dst.set_set] at written
      apply ret u
      apply next u _ flag flagOK written (region.snoc iBound valid) _ (frame.snoc h)
      rw [digits_write iBound valid]
      exact numeric_next arithmetic relation
    by_cases neg : diff < 0
    · apply branch_wp (b := true) (by simpa only [neg, decide_true] using test)
      prog_bind
      let digit := (diff + 32768).toNat
      have nd : (digit : Int) = diff + 32768 := Int.toNat_of_nonneg (by omega)
      have obs : observe cd (d + (32768 : Val Int32)) = some (.i32 (.ofNat digit)) := by
        simp [HAdd.hAdd, seq_eq_bind_map, dd, Value.word, observe_nat cd 32768]
        change Int32.ofInt diff + Int32.ofInt 32768 = Int32.ofInt (Int.ofNat digit)
        rw [← Int32.ofInt_add]
        exact congrArg Int32.ofInt nd.symm
      apply finish _ digit 1 obs (by change digit < 32768; omega) (by decide) (by simp [B, nd])
      intro u done
      prog_intro ce v unused
      erw [denote_pure, observe_nat, satisfies_value]
      exact done
    · apply branch_wp (b := false) (by simpa only [neg, decide_false] using test)
      prog_bind
      let digit := diff.toNat
      have nd : (digit : Int) = diff := Int.toNat_of_nonneg (by omega)
      have obs : observe cd d = some (.i32 (.ofNat digit)) := by
        change observe cd d = some (.i32 (.ofInt (digit : Int)))
        rw [nd, dd]
      apply finish d digit 0 obs (by change digit < 32768; omega) (by decide) (by simp [nd])
      intro u done
      prog_intro ce v unused
      erw [denote_pure, observe_nat, satisfies_value]
      exact done

end RsaLab.Verification
