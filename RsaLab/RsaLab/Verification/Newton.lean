module

public import RsaLab.Montgomery
public import RsaLab.Verification.Work
meta import Oria.Verification.Tactics

set_option doc.verso true
set_option linter.missingDocs true

namespace RsaLab.Verification

open Oria Oria.Verification Std.Do

private abbrev B : Int := 32768
private def digit (v : Int) : Prop := 0 ≤ v ∧ v < B
private def narrow (v : Int) : Prop := -2^31 ≤ v ∧ v < 2^31
private def precision (k : Nat) : Nat := min 15 (2^k)
private def inverseAt (n x : Int) (k : Nat) : Prop := (2 : Int)^precision k ∣ n*x - 1

private theorem powDvd {p q : Nat} (h : p ≤ q) : (2 : Int)^p ∣ (2 : Int)^q := by
  refine ⟨(2 : Int)^(q-p), ?_⟩
  rw [← Int.pow_add]
  congr 1
  omega

private theorem precision_step (k : Nat) : precision (k+1) ≤ precision k + precision k := by
  unfold precision
  by_cases h : 2^k ≤ 15
  · rw [Nat.min_eq_right h, Nat.pow_succ, Nat.mul_two]
    exact Nat.min_le_right _ _
  · rw [Nat.min_eq_left (a := 15) (b := 2^k) (by omega)]
    exact Nat.le_trans (Nat.min_le_left _ _) (by decide)

private theorem improve_inv {n x : Int} {k : Nat} (h : inverseAt n x k) :
    inverseAt n ((x * (2 - (n*x) % B)) % B) (k+1) := by
  let r := (n*x) % B
  let p := x*(2-r)
  have qr : r = n*x - ((n*x)/B)*B := by
    have := Int.emod_add_ediv_mul (n*x) B
    omega
  have qp : p % B = p - (p/B)*B := by
    have := Int.emod_add_ediv_mul p B
    omega
  have eq : n*(p%B)-1 = -(n*x-1)^2 + B*(n*x*((n*x)/B)-n*(p/B)) := by
    grind
  let q := precision (k+1)
  have radix : (2 : Int)^q ∣ B := powDvd (Nat.min_le_left _ _)
  obtain ⟨w, hw⟩ := h
  have sq : (2 : Int)^(precision k + precision k) ∣ -(n*x-1)^2 := by
    refine ⟨-(w*w), ?_⟩
    rw [hw, Int.pow_add]
    grind
  have sq' := Int.dvd_trans (powDvd (precision_step k)) sq
  obtain ⟨t, ht⟩ := radix
  have product : (2 : Int)^q ∣ B*(n*x*((n*x)/B)-n*(p/B)) :=
    ⟨t*(n*x*((n*x)/B)-n*(p/B)), by rw [ht, Int.mul_assoc]⟩
  change (2 : Int)^q ∣ n*(p%B)-1
  rw [eq]
  exact Int.dvd_add sq' product

private theorem product_fit {n x : Int} (hn : digit n) (hx : digit x) : narrow (n*x) := by
  change 0 ≤ n ∧ n < 32768 at hn
  change 0 ≤ x ∧ x < 32768 at hx
  have low := Int.mul_nonneg hn.1 hx.1
  have upper := Int.le_trans (Int.mul_le_mul_of_nonneg_right (show n ≤ 32767 by omega) hx.1)
    (Int.mul_le_mul_of_nonneg_left (show x ≤ 32767 by omega) (by decide) : 32767*x ≤ 1073676289)
  exact ⟨by omega, by omega⟩

private theorem correction_fit {n x : Int} (hx : digit x) : narrow (x*(2-(n*x)%B)) := by
  change 0 ≤ x ∧ x < 32768 at hx
  have low : -32765 ≤ 2-(n*x)%B := by change -32765 ≤ 2-(n*x)%32768; omega
  have hi : 2-(n*x)%B ≤ 2 := by change 2-(n*x)%32768 ≤ 2; omega
  have h₁ := Int.mul_le_mul_of_nonneg_left low hx.1
  have h₂ := Int.mul_le_mul_of_nonneg_left hi hx.1
  have h : x * -32765 = -32765*x := Int.mul_comm ..
  have h' : x * 2 = 2*x := Int.mul_comm ..
  rw [h] at h₁
  rw [h'] at h₂
  exact ⟨by omega, by omega⟩

private theorem remB (v : Int) (fit : narrow v) : I32.modulo (.ofInt v) 32768 = some (.ofInt (v%B)) := by
  rw [I32.modulo_pos _ _ (by decide), Int32.toInt_ofInt_of_le fit.1 fit.2]
  rfl

private theorem verifyNewton {σ : Type} {m : Model σ} {ctx : Context σ} {s : σ}
    {n x : Val Int32} {N X : Int} {stage count : Nat} {Q : PostCond (Value .i32) (Shape σ)}
    (nSeen : observe ctx n = some (.i32 (.ofInt N))) (xSeen : observe ctx x = some (.i32 (.ofInt X)))
    (nBound : digit N) (xBound : digit X) (inverse : inverseAt N X stage)
    (out : ∀ y, digit y → inverseAt N y (stage + count) → (Q.1 (.i32 (.ofInt y)) s).down) :
    Satisfies (denote m ctx (Montgomery.newton n count x)) Q s := by
  induction count generalizing ctx x X stage with
  | zero =>
    rw [Montgomery.newton, denote_weaken, denote_pure, xSeen, satisfies_value]
    exact out X xBound (by simpa using inverse)
  | succ k ih =>
    rw [Montgomery.newton]
    have productSeen : observe ctx (n * x) = some (.i32 (.ofInt (N * X))) := by
      simp [HMul.hMul, Seq.seq, nSeen, xSeen, Value.word]
      exact (Int32.ofInt_mul _ _).symm
    prog_let c1 prod prodSeen := productSeen carrying [xSeen, nSeen]
    prog_mod c2 low lowSeen := prodSeen, observe_i32 c1 (32768 : Int32), remB _ (product_fit nBound xBound)
      carrying [xSeen, nSeen]
    let corr := 2 - (N * X) % B
    have corrSeen : observe c2 ((2 : Val Int32) - low) = some (.i32 (.ofInt corr)) := by
      simp [HSub.hSub, seq_eq_bind_map, Value.word, lowSeen, observe_nat c2 2]
      exact (Int32.ofInt_sub 2 _).symm
    prog_let c3 correction corSeen := corrSeen carrying [xSeen, nSeen]
    have pSeen : observe c3 (x * correction) = some (.i32 (.ofInt (X * corr))) := by
      simp [HMul.hMul, seq_eq_bind_map, xSeen, corSeen, Value.word]
      exact (Int32.ofInt_mul _ _).symm
    prog_let c4 p pSeen := pSeen carrying [nSeen]
    prog_mod c5 residue modSeen := pSeen, observe_i32 c4 (32768 : Int32), remB (X * corr) (correction_fit (n := N) xBound)
      carrying [nSeen]
    apply ih nSeen modSeen (stage := stage + 1)
    · unfold digit; simp only [B]; omega
    · exact improve_inv inverse
    · intro y h inv
      exact out y h (by simpa [show stage + 1 + k = stage + (k + 1) by omega] using inv)

/-- Four real Newton steps return the inverse of an odd normalized limb modulo 32768.
Both products fit in signed I32 and each native division has a nonzero divisor. -/
public theorem newton4_correct {σ : Type} (m : Model σ) (s : σ) (n : Int)
    (hn : 0 ≤ n ∧ n < 32768) (odd : n % 2 = 1) :
    Triple (denote m (Context.empty σ) (Montgomery.newton (I32.lit (.ofInt n)) 4 (I32.lit 1)))
      (assertion (· = s)) (returning fun v t =>
        (0 ≤ v.word.toInt ∧ v.word.toInt < 32768) ∧ (n*v.word.toInt-1)%32768 = 0 ∧ t = s) := by
  intro t ht
  subst t
  apply verifyNewton (stage := 0) (observe_i32 _ _) (observe_i32 _ (Int32.ofInt 1)) hn
  · unfold digit
    simp only [B]
    decide
  · change (2:Int) ∣ n*1-1
    rw [Int.dvd_iff_emod_eq_zero]
    omega
  · intro y hy inv
    change 0 ≤ y ∧ y < 32768 at hy
    have fit : narrow y := ⟨by have := hy.1; omega, by have := hy.2; omega⟩
    have word : (Int32.ofInt y).toInt = y := Int32.toInt_ofInt_of_le fit.1 fit.2
    change (0 ≤ (Int32.ofInt y).toInt ∧ (Int32.ofInt y).toInt < 32768) ∧
      (n*(Int32.ofInt y).toInt-1)%32768 = 0 ∧ s = s
    rw [word]
    exact ⟨hy, Int.dvd_iff_emod_eq_zero.mp inv, rfl⟩

/-- The actual {name}`Montgomery.inverseDigit` fills the normalized negative inverse
at {name}`Work.np`, preserving the remaining decoded workspace and the native frame. -/
public theorem inverseDigit_wp {W : Type} {rely : Store W → Store W → Prop} {ctx : Context (Store W)}
    {s : Store W} {w : Work} {Q : PostCond (Value .unit) (Shape (Store W))}
    (before : s.view work = some w) (hasLow : 0 < w.n.size) (normal : LimbsOK w.n) (odd : w.n[0].toInt % 2 = 1)
    (next : ∀ t (word : Int32), t.view work = some { w with np := word } →
      (0 ≤ word.toInt ∧ word.toInt < 32768) → (w.n[0].toInt * word.toInt + 1) % 32768 = 0 →
      s.Frames t (.ofGlobal work) [.key Work.Nbt.np.focus.key] → (Q.1 .unit t).down) :
    Satisfies (denote (Store.model rely) ctx Montgomery.inverseDigit) Q s := by
  rw [Montgomery.inverseDigit]
  prog_bind
  let n := w.n[0].toInt
  have path : selectedPath ctx ((Nbt.Access.root.then Work.Nbt.n).at (I32.lit 0)) = some (limbPath ⟨"n"⟩ 0) := by
    simp [limbPath, Value.word]
  have low : s.viewAt ctx work ((Nbt.Access.root.then Work.Nbt.n).at (I32.lit 0)) = some (.ofInt n) := by
    have field := limb_view ctx Work.Nbt.n.focus before 0 (by decide)
    rw [Store.viewAt, limb_address ctx Work.Nbt.n.focus 0 (by decide)] at field
    rw [Store.viewAt, path, Int32.ofInt_toInt]
    simpa [n, Array.getElem?_eq_getElem hasLow] using field
  apply readI32_view_wp low
  prog_intro c a seen
  prog_bind
  change Satisfies (denote (Store.model rely) c (Montgomery.newton a 4 (1 : Val Int32))) _ s
  have hn : 0 ≤ n ∧ n < 32768 := normal 0 hasLow
  apply verifyNewton (stage := 0) (X := 1) seen (observe_nat c 1) hn
  · unfold digit; simp only [B]; decide
  · change (2:Int) ∣ n*1-1
    rw [Int.dvd_iff_emod_eq_zero]
    omega
  · intro y bound inv
    prog_intro atWrite x seenX
    change Satisfies (denote (Store.model rely) atWrite
      (Nbt.set work (Nbt.Access.root.then Work.Nbt.np) (.i32 ((32768 : Val Int32) - x))).ignore) Q s
    let z := 32768 - y
    have complement : observe atWrite ((32768 : Val Int32) - x) = some (.i32 (.ofInt z)) := by
      simp [HSub.hSub, seq_eq_bind_map, seenX, Value.word, observe_nat atWrite 32768]
      change Int32.ofInt 32768 - Int32.ofInt y = _
      exact (Int32.ofInt_sub _ _).symm
    apply setI32_field_ignore_wp Work.Nbt.np.focus (by simp) before complement
    intro t wrote frame
    have congruence : (n*y - 1)%32768 = 0 := Int.dvd_iff_emod_eq_zero.mp inv
    change 0 ≤ y ∧ y < 32768 at bound
    have zBounds : 0 ≤ z ∧ z < 32768 := by
      have pos : 0 < y := by
        by_cases h : y = 0
        · simp [h] at congruence
        · omega
      dsimp [z]; omega
    have toWord : (Int32.ofInt z).toInt = z := Int32.toInt_ofInt_of_le (by omega) (by omega)
    apply next t (.ofInt z) _ _ _ frame
    · simpa only [Work.Nbt.np.set] using wrote
    · simpa only [toWord] using zBounds
    · rw [toWord, show n * z + 1 = n*32768 - (n*y-1) by simp [z, Int.mul_sub]; omega]
      omega

end RsaLab.Verification
