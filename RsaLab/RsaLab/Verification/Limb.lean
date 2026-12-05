module

public import RsaLab.Limb
public import Oria.Verification
meta import Oria.Verification.Tactics

set_option doc.verso true
set_option linter.missingDocs true

namespace RsaLab.Verification

open Oria Oria.Verification Std.Do

/-- The two logical fields of the real {name}`Limb.Carry` constructor. -/
@[expose] public def carryValue (digit carry : Int32) : Value Limb.Carry.Oria.code :=
  .data ⟨``Limb.Carry.mk⟩ (.cons (.i32 digit) (.cons (.i32 carry) .nil))

/-- A nonnegative signed word divides into its exact radix quotient and remainder. -/
public theorem splitWord (s : Int32) (n : Nat) (he : s.toInt = n) :
    I32.divide s 32768 = some (Int32.ofNat (n / Limb.radix)) ∧
      I32.modulo s 32768 = some (Int32.ofNat (n % Limb.radix)) := by
  constructor
  · rw [I32.divide_pos _ _ (by decide), he]
    change some (Int32.ofInt ((n : Int) / (32768 : Int))) = _
    change some (Int32.ofInt ((n : Int) / (↑Limb.radix : Int))) = _
    rw [← Int.natCast_ediv, Int32.ofInt_eq_ofNat]
  · rw [I32.modulo_pos _ _ (by decide), he]
    change some (Int32.ofInt ((n : Int) % (↑Limb.radix : Int))) = _
    rw [← Int.natCast_emod, Int32.ofInt_eq_ofNat]

/-- The real MAC uses native quotient and remainder, leaves state untouched, and returns
the exact low digit and carry for four normalized inputs. The postcondition is arbitrary
so clients can use this proof directly in a memory loop without opening the helper. -/
public theorem mac_wp {σ : Type} {m : Model σ} {ctx : Context σ} {a b x c : Val Int32}
    {A B X C : Nat} {s : σ} {Q : PostCond (Value Limb.Carry.Oria.code) (Shape σ)}
    (aVal : observe ctx a = some (.i32 (.ofNat A))) (bVal : observe ctx b = some (.i32 (.ofNat B)))
    (xVal : observe ctx x = some (.i32 (.ofNat X))) (cVal : observe ctx c = some (.i32 (.ofNat C)))
    (aBound : A < Limb.radix) (bBound : B < Limb.radix)
    (xBound : X < Limb.radix) (cBound : C < Limb.radix)
    (post : (Q.1 (carryValue (Int32.ofNat (Limb.sum A B X C % Limb.radix))
      (Int32.ofNat (Limb.sum A B X C / Limb.radix))) s).down) :
    Satisfies (denote m ctx (Limb.mac a b x c)) Q s := by
  let w := Int32.ofNat A * Int32.ofNat B + Int32.ofNat X + Int32.ofNat C
  obtain ⟨quo, low⟩ := splitWord w _ (Limb.i32_sum_exact aBound bBound xBound cBound)
  rw [Limb.mac]
  have hw : observe ctx (a * b + x + c) = some (.i32 w) := by
    simp [HAdd.hAdd, HMul.hMul, aVal, bVal, xVal, cVal, w, Value.word, seq_eq_bind_map]
  prog_let after sum sumVal := hw
  prog_div next result qVal := sumVal, observe_i32 after (32768 : Int32), quo carrying [sumVal]
  prog_mod lo digit hd := sumVal, observe_i32 next (32768 : Int32), low carrying [qVal]
  prog_bind
  simp only [Limb.Carry.Obj.Ctor.mk.denote, hd, qVal]
  let d := Int32.ofNat (Limb.sum A B X C % Limb.radix)
  let c := Int32.ofNat (Limb.sum A B X C / Limb.radix)
  let ctor : IR.CtorRef Limb.Carry.Oria.id [.i32, .i32] := ⟨``Limb.Carry.mk⟩
  have known : (constructorAction (.data ctor) (.cons (some (.i32 d)) (.cons (some (.i32 c)) .nil)) :
      Action σ _) = valueAction (some (carryValue d c)) :=
    constructorAction_known ctor (.cons (.i32 d) (.cons (.i32 c) .nil))
  rw [known, satisfies_value]
  prog_intro final out outVal
  rw [denote_pure, outVal, satisfies_value]
  exact post

/-- A standard total-correctness triple for the real MAC builder, with no permitted
Failure or lexical exit and an unchanged state. -/
public theorem mac_correct {σ : Type} (m : Model σ) (s : σ) (a b x c : Nat)
    (ha : a < Limb.radix) (hb : b < Limb.radix) (hx : x < Limb.radix) (hc : c < Limb.radix) :
    Triple (denote m (Context.empty σ)
      (Limb.mac (I32.lit (.ofNat a)) (I32.lit (.ofNat b)) (I32.lit (.ofNat x)) (I32.lit (.ofNat c))))
      (assertion (· = s)) (returning fun v t =>
        v = carryValue (.ofNat (Limb.sum a b x c % Limb.radix)) (.ofNat (Limb.sum a b x c / Limb.radix)) ∧ t = s) := by
  intro t ht
  subst t
  exact mac_wp (observe_i32 _ _) (observe_i32 _ _) (observe_i32 _ _) (observe_i32 _ _)
    ha hb hx hc ⟨rfl, rfl⟩

end RsaLab.Verification
