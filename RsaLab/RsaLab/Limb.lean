module

public import Oria
meta import Oria

namespace RsaLab.Limb

open Oria

/-- Radix chosen so one product plus a digit and carry fits in a positive I32. -/
public abbrev radix : Nat := 32768

@[value_type]
public structure Carry where
  digit : Int32
  carry : Int32
  deriving Oria.Object

/-- Natural-number specification shared by the arithmetic bounds. -/
@[expose] public def sum (a b x c : Nat) := a * b + x + c

public theorem mac_bound {a b x c : Nat}
    (ha : a < radix) (hb : b < radix) (hx : x < radix) (hc : c < radix) :
    sum a b x c ≤ 1073741823 ∧ sum a b x c < 2147483648 := by
  simp only [radix] at *
  have hab : a * b ≤ 32767 * 32767 := Nat.mul_le_mul (by omega) (by omega)
  simp only [sum]
  omega

public theorem carry_closed {a b x c : Nat}
    (ha : a < radix) (hb : b < radix) (hx : x < radix) (hc : c < radix) :
    sum a b x c % radix < radix ∧ sum a b x c / radix < radix := by
  have h := mac_bound ha hb hx hc
  constructor
  · exact Nat.mod_lt _ (by decide)
  · apply (Nat.div_lt_iff_lt_mul (by decide)).mpr
    simp only [radix]
    omega

public theorem reconstruct (a b x c : Nat) :
    sum a b x c % radix + radix * (sum a b x c / radix) = sum a b x c :=
  Nat.mod_add_div _ _

/-- The actual signed-word expression agrees with the natural specification. -/
public theorem i32_sum_exact {a b x c : Nat}
    (ha : a < radix) (hb : b < radix) (hx : x < radix) (hc : c < radix) :
    (Int32.ofNat a * Int32.ofNat b + Int32.ofNat x + Int32.ofNat c).toInt = sum a b x c := by
  rw [← Int32.ofNat_mul, ← Int32.ofNat_add, ← Int32.ofNat_add]
  apply Int32.toInt_ofNat_of_lt
  exact (mac_bound ha hb hx hc).2

public theorem subtraction_bound {a b borrow : Int}
    (ha : 0 ≤ a ∧ a < 32768) (hb : 0 ≤ b ∧ b < 32768)
    (hc : 0 ≤ borrow ∧ borrow ≤ 1) :
    -32768 ≤ a - b - borrow ∧ a - b - borrow < 32768 := by omega

public theorem double_bound {a carry : Nat} (ha : a < radix) (hc : carry ≤ 1) :
    a * 2 + carry < 65536 := by
  simp only [radix] at *
  omega

public theorem scale_bound {a carry k : Nat}
    (ha : a < radix) (hc : carry < 65536) (hk : k ≤ 65536) :
    a * k + carry ≤ 2147483647 := by
  simp only [radix] at *
  have h := Nat.mul_le_mul (show a ≤ 32767 by omega) hk
  omega

public theorem top_add_bound {top carry : Nat} (ht : top < radix) (hc : carry < radix) :
    top + carry < 65536 := by
  simp only [radix] at *
  omega

/-- Two-stage division by the public exponent never needs an unsigned 32-bit value. -/
public theorem exponent_dividend_bound {r hi lo : Nat}
    (hr : r < 65537) (hh : hi < 128) (hl : lo < 256) :
    r * 128 + hi < 8388736 ∧ r * 256 + lo < 16777472 := by omega

/-- With all four arguments below radix, both output words are normalized and no
intermediate product or sum wraps. The result is an inline two-word value. -/
@[expose] public def mac (a b x c : Val Int32) := show Prog _ Carry from do
  let s := a * b + x + c
  let q ← s / 32768
  let d ← s % 32768
  return {digit := d, carry := q}

end RsaLab.Limb
