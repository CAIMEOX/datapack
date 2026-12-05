module

public import RsaLab.Keygen
meta import Oria.Verification.Tactics
public import Oria.Verification

set_option doc.verso true
set_option linter.missingDocs true

namespace RsaLab.Verification

open Oria Oria.Verification Std.Do

private abbrev E : Int := 65537
private abbrev base : Int := 256

private def folded (a b : Int) : Int :=
  (a % base) * (b % base) + base * ((a % base) * (b / base) + (a / base) * (b % base)) -
    (a / base) * (b / base)

private theorem product_range (x y : Int) (hx : 0 ≤ x ∧ x < 256) (hy : 0 ≤ y ∧ y < 256) :
    0 ≤ x * y ∧ x * y ≤ 65025 := by
  refine ⟨Int.mul_nonneg hx.1 hy.1, ?_⟩
  exact Int.le_trans (Int.mul_le_mul_of_nonneg_right (show x ≤ 255 by omega) hy.1)
    (Int.mul_le_mul_of_nonneg_left (show y ≤ 255 by omega) (by decide) : 255 * y ≤ 65025)

private theorem folded_range {a b : Int} (ha : 0 ≤ a ∧ a < 65536) (hb : 0 ≤ b ∧ b < 65536) :
    -2^31 ≤ folded a b ∧ folded a b < 2^31 := by
  have ha0 : 0 ≤ a % base ∧ a % base < 256 := by simp only [base]; omega
  have ha1 : 0 ≤ a / base ∧ a / base < 256 := by simp only [base]; omega
  have hb0 : 0 ≤ b % base ∧ b % base < 256 := by simp only [base]; omega
  have hb1 : 0 ≤ b / base ∧ b / base < 256 := by simp only [base]; omega
  have h00 := product_range _ _ ha0 hb0
  have h01 := product_range _ _ ha0 hb1
  have h10 := product_range _ _ ha1 hb0
  have h11 := product_range _ _ ha1 hb1
  simp only [folded, base] at *
  omega

private theorem folded_mod (a b : Int) : folded a b % E = (a * b) % E := by
  have decomposeA : a = a % base + base * (a / base) := by simp only [base]; omega
  have decomposeB : b = b % base + base * (b / base) := by simp only [base]; omega
  have same : a * b = folded a b + (a / base * (b / base)) * E := by
    conv => lhs; rw [decomposeA, decomposeB]
    simp only [folded, base, E]
    grind
  conv => rhs; rw [same, Int.add_mul_emod_self_right]

private theorem edge_mod (x : Int) (h : 0 ≤ x ∧ x ≤ 65536) :
    ((65536 : Int) * x) % E = if x = 0 then 0 else E - x := by
  calc
    ((65536 : Int) * x) % E = (-x + x * E) % E := by simp only [E]; congr 1 <;> omega
    _ = (-x) % E := Int.add_mul_emod_self_right ..
    _ = _ := by simp only [E]; split <;> omega

private theorem quotient (x : Int) (d : Int32) (hd : 0 < d.toInt)
    (hx : -2^31 ≤ x ∧ x < 2^31) :
    I32.divide (Int32.ofInt x) d = some (Int32.ofInt (x / d.toInt)) := by
  rw [I32.divide_pos _ _ hd, Int32.toInt_ofInt_of_le hx.1 hx.2]

private theorem byte (x : Int) :
    Int32.ofInt x - Int32.ofInt (x / base) * (256 : Int32) = Int32.ofInt (x % base) := by
  change Int32.ofInt x - Int32.ofInt (x / base) * Int32.ofInt base = _
  rw [← Int32.ofInt_mul, ← Int32.ofInt_sub]
  congr 1
  simp only [base]
  omega

private theorem inputWord (a : Int) (h : 0 ≤ a ∧ a ≤ 65536) : (Int32.ofInt a).toInt = a :=
  Int32.toInt_ofInt_of_le (by omega) (by omega)

private theorem observe_eq_input {σ : Type} (ctx : Context σ) {x y : Int}
    {a : Val Int32} (av : observe ctx a = some (.i32 (.ofInt x)))
    (hx : 0 ≤ x ∧ x ≤ 65536) (hy : 0 ≤ y ∧ y ≤ 65536) :
    observe ctx (I32.eq a (I32.lit (.ofInt y))) = some (.bool (decide (x = y))) := by
  rw [observe_eq, av, observe_i32]
  change some (Value.bool ((Int32.ofInt x) == (Int32.ofInt y))) = _
  by_cases h : x = y
  · subst y; simp
  · have word : Int32.ofInt x ≠ Int32.ofInt y := by
      intro eq
      apply h
      rw [← inputWord x hx, ← inputWord y hy, eq]
    simp [h, word]

private theorem return_wp {σ B : Type} {b : ObjTy} [Object B b]
    {m : Model σ} {ctx : Context σ} {s : σ} {w : Val Int32} {v : Value .i32}
    {target : Control.Internal.Target Int32 .any} {R : Value b → Assertion (Shape σ)}
    {Q : PostCond (Value .i32) (Shape σ)}
    (known : observe ctx w = some v) (hq : (Q.1 v s).down) :
    Satisfies (denote m ctx ((Prog.pure w).bind (fun x => (Control.Internal.leave target x : Prog .pure B))))
      (R, (onLeave target Q).2) s := by
  prog_let _ _ hx := known
  exact leave_wp hx hq

private theorem edge_wp {σ : Type} {m : Model σ} {ctx : Context σ} {s : σ}
    {target : Control.Internal.Target Int32 .any} {R : Value .unit → Assertion (Shape σ)}
    {Q : PostCond (Value .i32) (Shape σ)} (a : Val Int32) (x : Int) (av : observe ctx a = some (.i32 (.ofInt x))) (hx : 0 ≤ x ∧ x ≤ 65536)
    (post : (Q.1 (.i32 (Int32.ofInt (65536 * x % E))) s).down) :
    Satisfies (denote m ctx (Prog.branch (I32.eq a (I32.lit 0))
        ((Prog.pure (0 : Val Int32)).bind fun x => (Control.Internal.leave target x : Prog .pure Unit))
        ((Prog.pure ((65537 : Val Int32) - a)).bind fun x =>
          (Control.Internal.leave target x : Prog .pure Unit)))) (R, (onLeave target Q).2) s := by
  have test := observe_eq_input ctx av hx (y := 0) (by decide)
  change observe ctx (I32.eq (a) (I32.lit 0)) = _ at test
  rw [edge_mod _ hx] at post
  by_cases zero : x = 0
  · apply branch_wp (b := true) (by simpa only [zero, decide_true] using test)
    change Satisfies (denote m ctx ((Prog.pure (0 : Val Int32)).bind fun v =>
      (Control.Internal.leave target v : Prog .pure Unit))) _ s
    apply return_wp (observe_nat ctx 0)
    rw [ite_eq_left zero] at post
    exact post
  · apply branch_wp (b := false) (by simpa only [zero, decide_false] using test)
    change Satisfies (denote m ctx ((Prog.pure ((65537 : Val Int32) - a)).bind fun v =>
      (Control.Internal.leave target v : Prog .pure Unit))) _ s
    have literal := observe_nat ctx 65537
    apply return_wp (v := .i32 (.ofInt (E - x)))
    · simp [HSub.hSub, literal, av, Value.word, seq_eq_bind_map, E]
      change Int32.ofInt 65537 - Int32.ofInt x = Int32.ofInt (65537 - x)
      exact (Int32.ofInt_sub _ _).symm
    · simpa only [ite_eq_right zero] using post

/-- Multiply two observed input words with native floor arithmetic. The caller selects its
postcondition, so this contract also composes inside recursive calls and checkpoints. -/
public theorem multiplyE_wp {σ : Type} {m : Model σ} {scope : Context σ} {s : σ} {x y : Val Int32}
    {a b : Int} (xv : observe scope x = some (.i32 (.ofInt a))) (yv : observe scope y = some (.i32 (.ofInt b)))
    (ha : 0 ≤ a ∧ a ≤ 65536) (hb : 0 ≤ b ∧ b ≤ 65536) {Q : PostCond (Value .i32) (Shape σ)}
    (post : (Q.1 (.i32 (.ofInt ((a*b)%65537))) s).down) :
    Satisfies (denote m scope (Keygen.multiplyE x y)) Q s := by
  rw [Keygen.multiplyE, denote_castGrade]
  apply block_wp
  intro ctx target ext
  replace xv := observe_extends ext xv
  replace yv := observe_extends ext yv
  apply bind_wp
  have da := observe_eq_input ctx xv ha (y := 65536) (by decide)
  change observe ctx (I32.eq (x) (65536 : Val Int32)) = _ at da
  by_cases edgeA : a = 65536
  · apply branch_wp (b := true) (by simpa only [edgeA, decide_true] using da)
    apply edge_wp y b yv hb
    simpa only [edgeA] using post
  · apply branch_wp (b := false) (by simpa only [edgeA, decide_false] using da)
    prog_skip ctx1 carrying [xv, yv]
    prog_bind
    have db := observe_eq_input ctx1 yv hb (y := 65536) (by decide)
    change observe ctx1 (I32.eq (y) (65536 : Val Int32)) = _ at db
    by_cases edgeB : b = 65536
    · apply branch_wp (b := true) (by simpa only [edgeB, decide_true] using db)
      apply edge_wp x a xv ha
      simpa only [edgeB, Int.mul_comm] using post
    · apply branch_wp (b := false) (by simpa only [edgeB, decide_false] using db)
      prog_skip ctx2 carrying [xv, yv]
      prog_div ca ah vah := xv, observe_i32 ctx2 (256 : Int32), quotient a 256 (by decide) (by omega) carrying [xv, yv]
      prog_div cb bh vbh := yv, observe_i32 ca (256 : Int32), quotient b 256 (by decide) (by omega)
        carrying [vah, xv, yv]
      have caByte : observe cb (x - ah * (256 : Val Int32)) = some (.i32 (.ofInt (a % base))) := by
        simpa [HSub.hSub, HMul.hMul, observe_nat cb 256, xv, vah, Value.word, seq_eq_bind_map] using
          congrArg (fun n => some (Value.i32 n)) (byte a)
      prog_let cc al val := caByte carrying [vah, vbh, yv]
      have cbByte : observe cc (y - bh * (256 : Val Int32)) = some (.i32 (.ofInt (b % base))) := by
        simpa [HSub.hSub, HMul.hMul, observe_nat cc 256, yv, vbh, Value.word, seq_eq_bind_map] using
          congrArg (fun n => some (Value.i32 n)) (byte b)
      prog_let cd bl vbl := cbByte carrying [vah, vbh, val]
      have vp : observe cd (al * bl + (256 : Val Int32) * (al * bh + ah * bl) - ah * bh) =
          some (.i32 (.ofInt (folded a b))) := by
        simp [HSub.hSub, HMul.hMul, HAdd.hAdd, seq_eq_bind_map, Value.word,
          observe_nat cd 256, vah, vbh, val, vbl, folded, base]
        change Int32.ofInt (a % 256) * Int32.ofInt (b % 256) + Int32.ofInt 256 *
          (Int32.ofInt (a % 256) * Int32.ofInt (b / 256) + Int32.ofInt (a / 256) * Int32.ofInt (b % 256)) -
          Int32.ofInt (a / 256) * Int32.ofInt (b / 256) = Int32.ofInt (folded a b)
        simp only [folded, base, Int32.ofInt_sub, Int32.ofInt_add, Int32.ofInt_mul]
      prog_let ce p pVal := vp
      have fit := folded_range (a := a) (b := b) (by omega) (by omega)
      have rem : I32.modulo (.ofInt (folded a b)) 65537 = some (.ofInt ((a*b)%E)) := by
        rw [I32.modulo_pos _ _ (by decide), Int32.toInt_ofInt_of_le fit.1 fit.2]
        exact congrArg (some ∘ Int32.ofInt) (folded_mod a b)
      prog_mod cf residue vq := pVal, observe_i32 ce (65537 : Int32), rem
      apply return_wp vq
      · exact post

/-- The exact source builder implements multiplication modulo 65537. This covers both
special representatives and the signed folded product, including its negative branch.
Neither exit may fail or modify the state. -/
public theorem multiplyE_correct {σ : Type} (m : Model σ) (s : σ) (a b : Int)
    (ha : 0 ≤ a ∧ a ≤ 65536) (hb : 0 ≤ b ∧ b ≤ 65536) :
    Triple (denote m (Context.empty σ) (Keygen.multiplyE (I32.lit (.ofInt a)) (I32.lit (.ofInt b))))
      (assertion (· = s)) (returning fun v t => v = .i32 (Int32.ofInt ((a * b) % 65537)) ∧ t = s) := by
  intro t ht
  subst t
  exact multiplyE_wp (observe_i32 _ _) (observe_i32 _ _) ha hb ⟨rfl, rfl⟩

end RsaLab.Verification
