module

public import RsaLab.Verification.Keygen
public import Oria.Verification.Recursion
meta import Oria.Verification.Tactics

set_option doc.verso true
set_option linter.missingDocs true

namespace RsaLab.Verification
open Oria Oria.Verification Std.Do

/-- The field recurrence used by each square-and-multiply round when inverting a word. -/
@[expose] public def inverseFold (base : Int) : Nat → Int → Int
  | 0, x => x
  | n+1, x => inverseFold base n (((x*x % 65537)*base) % 65537)

/-- The real two-parameter inverse loop returns the exact iterated field operation.
It resumes at each checkpoint and preserves any assertion stable under that rely relation. -/
public theorem inverseRounds_wp {σ : Type} {m : Model σ} {ctx : Context σ} {s : σ}
    {base i r : Val Int32} {b x : Int} {j : Nat}
    (hb : observe ctx base = some (.i32 (.ofInt b))) (hi : observe ctx i = some (.i32 (.ofNat j)))
    (hr : observe ctx r = some (.i32 (.ofInt x))) (bb : 0 ≤ b ∧ b ≤ 65536) (bx : 0 ≤ x ∧ x ≤ 65536)
    (hj : j ≤ 15) (fuel : 15-j < ctx.recursionDepth)
    (P : σ → Prop) (initial : P s) (progress : ∀ t, P t → ∃ u, m.resume false t u)
    (stable : ∀ t u, P t → m.resume false t u → P u) :
    Satisfies (denote m ctx (Keygen.inverseRounds base i r)) (returning fun v t =>
      v = .i32 (.ofInt (inverseFold b (15-j) x)) ∧ P t) s := by
  let out := inverseFold b (15-j) x
  let inv (n : Nat) (index acc : Value .i32) (t : σ) : Prop := ∃ (k : Nat) (v : Int),
    k ≤ 15 ∧ 15-k < n ∧ 0 ≤ v ∧ v ≤ 65536 ∧ index = .i32 (.ofNat k) ∧ acc = .i32 (.ofInt v) ∧
    inverseFold b (15-k) v = out ∧ P t
  rw [Keygen.inverseRounds]
  apply fix2_wp inv hi hr ⟨j, x, hj, fuel, bx.1, bx.2, rfl, rfl, rfl, initial⟩
  · intro _ _ _ h
    obtain ⟨_, _, _, bad, _⟩ := h
    omega
  · intro n c again i r vi vr t ext iv rv h ih
    obtain ⟨k, v, bound, room, vlo, vhi, rfl, rfl, answer, kept⟩ := h
    have bv := observe_extends ext hb
    erw [denote_castGrade]
    have test : observe c (I32.le (15 : Val Int32) i) = some (.bool (decide (15 ≤ k))) := by
      rw [observe_le, observe_nat, iv]
      change some (Value.bool (decide ((Int32.ofNat 15) ≤ Int32.ofNat k))) = _
      have exactWord : (Int32.ofNat k).toInt = (k : Int) := by
        rw [← Int32.ofInt_eq_ofNat]; apply Int32.toInt_ofInt_of_le <;> omega
      have eq : Int32.ofNat 15 ≤ Int32.ofNat k ↔ 15 ≤ k := by
        rw [Int32.le_iff_toInt_le, exactWord]
        change (15 : Int) ≤ (k : Int) ↔ _; omega
      exact congrArg (fun p => some (Value.bool p)) (decide_eq_decide.mpr eq)
    by_cases done : 15 ≤ k
    · apply branch_wp (b := true) (by simpa [done] using test)
      change Satisfies (denote m c (Prog.pure r)) _ t
      rw [denote_pure, rv, satisfies_value]
      have stop : 15-k = 0 := by omega
      exact ⟨congrArg (fun z => Value.i32 (.ofInt z)) (by simpa only [stop, inverseFold] using answer), kept⟩
    · apply branch_wp (b := false) (by simpa [done] using test)
      simp only [Bool.false_eq_true, ↓reduceIte]
      prog_bind
      apply checkpoint_wp (progress t kept)
      intro u resumes
      have kept := stable t u kept resumes
      prog_intro c1 _ _ carrying [rv, bv, iv]
      have ext1 : c1.Extends c := by assumption
      prog_bind
      apply multiplyE_wp rv rv ⟨vlo,vhi⟩ ⟨vlo,vhi⟩
      prog_intro c2 square sq carrying [bv, iv]
      have ext2 : c2.Extends c1 := by assumption
      prog_bind
      have squareBound : 0 ≤ v*v%65537 ∧ v*v%65537 ≤ 65536 := by omega
      apply multiplyE_wp sq bv squareBound bb
      intro c3 acc grows av
      try simp only [denote_castGrade]
      have iv := observe_extends grows iv
      have next : observe c3 (i+1) = some (.i32 (.ofNat (k+1))) := by
        change observe c3 (I32.add i (I32.lit (.ofNat 1))) = _
        rw [observe_add, iv, observe_i32]
        exact congrArg (fun v => some (Value.i32 v)) (Int32.ofNat_add k 1).symm
      apply ih c3 (i+1) acc _ _ u (grows.trans (ext2.trans ext1)) next av
      · refine ⟨k+1, _, by omega, by omega, by omega, by omega, rfl, rfl, ?_, kept⟩
        have eq : 15-k = (15-(k+1))+1 := by omega
        simpa only [eq, inverseFold] using answer

private theorem productCongr {a b c d : Int} (ac : a % 65537 = c % 65537) (bd : b % 65537 = d % 65537) :
    a*b % 65537 = c*d % 65537 := by
  calc
    _ = ((a%65537)*(b%65537))%65537 := Int.mul_emod ..
    _ = ((c%65537)*(d%65537))%65537 := by rw [ac, bd]
    _ = _ := (Int.mul_emod ..).symm

private theorem foldExponent (b : Int) (k e : Nat) (x : Int) (known : x % 65537 = b^e % 65537) :
    inverseFold b k x % 65537 = b^((e+1)*2^k-1) % 65537 := by
  induction k generalizing e x with
  | zero => simpa [inverseFold] using known
  | succ k ih =>
    have step : ((x*x%65537*b)%65537)%65537 = b^(2*e+1)%65537 := by
      rw [Int.emod_emod, Int.pow_succ, show 2*e = e+e by omega, Int.pow_add]
      apply productCongr _ rfl
      simpa using productCongr known known
    rw [inverseFold, ih (2*e+1) _ step]
    have double : 2*e+1+1 = (e+1)*2 := by omega
    rw [double, Nat.pow_succ]
    simp only [Nat.mul_assoc, Nat.mul_comm 2 (2^k)]

private theorem normalizedFold (b : Int) (k : Nat) (x : Int) (h : 0 ≤ x ∧ x < 65537) :
    0 ≤ inverseFold b k x ∧ inverseFold b k x < 65537 := by
  induction k generalizing x with
  | zero => exact h
  | succ k ih => exact ih _ ⟨Int.emod_nonneg _ (by decide), Int.emod_lt_of_pos _ (by decide)⟩

/-- Fifteen verified key-inversion rounds compute the exact field power b^65535.
The private accumulator is the normalized representative and the checkpoint-stable
assertion still holds on return. -/
public theorem inversePower_correct {σ : Type} {m : Model σ} {ctx : Context σ} {s : σ}
    {base : Val Int32} {b : Int} (hb : observe ctx base = some (.i32 (.ofInt b)))
    (bound : 0 ≤ b ∧ b ≤ 65536) (fuel : 15 < ctx.recursionDepth)
    (P : σ → Prop) (initial : P s) (progress : ∀ t, P t → ∃ u, m.resume false t u)
    (stable : ∀ t u, P t → m.resume false t u → P u) :
    Satisfies (denote m ctx (Keygen.inverseRounds base (I32.lit 0) base))
      (returning fun v t => v = .i32 (.ofInt (b^65535 % 65537)) ∧ P t) s := by
  have raw := foldExponent b 15 1 b (by rw [Int.pow_one])
  have h := normalizedFold b 15 b ⟨bound.1, by omega⟩
  rw [Int.emod_eq_of_lt h.1 h.2] at raw
  change inverseFold b 15 b = b^65535 % 65537 at raw
  rw [← raw]
  exact inverseRounds_wp (j := 0) hb (observe_i32 _ _) hb bound bound (by decide) fuel P initial progress stable

end RsaLab.Verification
