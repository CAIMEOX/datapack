module

public import RsaLab.Verification.Scan
meta import Oria.Verification.Tactics

set_option doc.verso true
set_option linter.missingDocs true

namespace RsaLab.Verification

open Oria Oria.Verification Std.Do

private abbrev B := Limb.radix
private abbrev mag (xs : Array Int32) := magnitude (digits xs)

private theorem plus {σ : Type} {c : Context σ} {x y : Val Int32} {a b : Nat}
    (hx : observe c x = some (.i32 (.ofNat a))) (hy : observe c y = some (.i32 (.ofNat b))) :
    observe c (x+y) = some (.i32 (.ofNat (a+b))) := by
  simp [HAdd.hAdd, seq_eq_bind_map, hx, hy, Value.word]
  exact (Int32.ofNat_add _ _).symm

private theorem times {σ : Type} {c : Context σ} {x y : Val Int32} {a b : Nat}
    (hx : observe c x = some (.i32 (.ofNat a))) (hy : observe c y = some (.i32 (.ofNat b))) :
    observe c (x*y) = some (.i32 (.ofNat (a*b))) := by
  simp [HMul.hMul, seq_eq_bind_map, hx, hy, Value.word]
  exact (Int32.ofNat_mul _ _).symm

private theorem mod_radix (a : Nat) (fit : a < 2147483648) :
    I32.modulo (.ofNat a) 32768 = some (.ofNat (a%B)) :=
  (splitWord (.ofNat a) a (Int32.toInt_ofNat_of_lt fit)).2

private theorem div_radix (a : Nat) (fit : a < 2147483648) :
    I32.divide (.ofNat a) 32768 = some (.ofNat (a / B)) :=
  (splitWord (.ofNat a) a (Int32.toInt_ofNat_of_lt fit)).1

private theorem sum_carry {a b : Nat} (ha : a < B) (hb : b < B) : (a+b)/B ≤ 1 := by
  change a < 32768 at ha
  change b < 32768 at hb
  change (a+b)/32768 ≤ 1
  omega

private theorem PrefixUpdate.chain {a b c : Array Int32} {i j : Nat}
    (u : PrefixUpdate a b i) (v : PrefixUpdate b c j) (ji : j ≤ i) : PrefixUpdate a c i :=
  ⟨v.size.trans u.size, v.valid, fun k hk => (v.suffix k (Nat.le_trans ji hk)).trans (u.suffix k hk)⟩

private theorem PrefixUpdate.digit {old out : Array Int32} {i j : Nat}
    (u : PrefixUpdate old out i) (ij : i ≤ j) : digits out j = digits old j :=
  by simp only [digits, u.suffix j ij]

private theorem putT_wp {W : Type} {rely : Store W → Store W → Prop} {ctx : Context (Store W)}
    {s : Store W} {w : Work} {x : Val Int32} {v i k : Nat} {cold : Array Int32}
    (view : Resident cold k s w) (small : i < 20)
    (seen : observe ctx x = some (.i32 (.ofNat v))) {Q : PostCond (Value .unit) (Shape (Store W))}
    (next : ∀ u, Resident cold k u {w with t := w.t.setIfInBounds i (.ofNat v)} →
      ScratchFrame s u → (Q.1 .unit u).down) :
    Satisfies (denote (Store.model rely) ctx (Montgomery.put Words.t i x)) Q s :=
  resident_put_wp view small seen next

private theorem readIndex_wp {W : Type} {rely : Store W → Store W → Prop} {ctx : Context (Store W)}
    {s : Store W} {w : Work} {p : Nbt.Access (Val Int32) Work Int32} (f : LimbField) {i : Nat}
    (view : s.view work = some w) (small : i < 20) (bound : i < (f.get w).size) (norm : LimbsOK (f.get w))
    (atPath : selectedPath ctx p = some (limbPath f.key i))
    {Q : PostCond (Value .i32) (Shape (Store W))} (next : (Q.1 (.i32 (.ofNat (digits (f.get w) i))) s).down) :
    Satisfies (denote (Store.model rely) ctx (Nbt.readI32 work p)) Q s := by
  apply readI32_view_wp _ next
  have prior := limb_view ctx f view i (by omega)
  rw [Store.viewAt, limb_address ctx f i (by omega), Array.getElem?_eq_getElem bound, ← word_of_digit norm bound] at prior
  rw [Store.viewAt, atPath]
  exact prior

private theorem readT_wp {W : Type} {rely : Store W → Store W → Prop} {ctx : Context (Store W)}
    {s : Store W} {w : Work} {i k : Nat} {cold : Array Int32}
    (view : Resident cold k s w) (small : i < 20) (norm : LimbsOK w.t)
    {Q : PostCond (Value .i32) (Shape (Store W))}
    (next : (Q.1 (.i32 (.ofNat (digits w.t i))) s).down) :
    Satisfies (denote (Store.model rely) ctx (Montgomery.get Words.t i)) Q s :=
  resident_digit_wp Words.t small (by rw [view.carry]) (by simpa only [← view.carry, Store.size_words] using small) norm next

private theorem mag_write_prefix {xs : Array Int32} {i d width : Nat} (bound : i < xs.size)
    (dOk : d < B) (above : width ≤ i) : mag (xs.setIfInBounds i (.ofNat d)) width = mag xs width := by
  apply magnitude_congr
  intro j hj
  simp [digits_write bound dOk, show j ≠ i by omega]

private theorem mag_snoc_word {xs : Array Int32} {i d : Nat} (bound : i < xs.size) (dOk : d < B) :
    mag (xs.setIfInBounds i (.ofNat d)) (i+1) = mag xs i + d * B^i := by
  change magnitude (digits (xs.setIfInBounds i (.ofNat d))) (i+1) = _
  rw [digits_write bound dOk]
  exact magnitude_snoc

private theorem mag_mod {xs : Array Int32} {w : Nat} (pos : 0 < w) : (mag xs w) % B = digits xs 0 % B := by
  induction w with
  | zero => omega
  | succ j ih =>
    cases j with
    | zero => simp [magnitude]
    | succ j =>
      change (mag xs (j+1) + digits xs (j+1)*B^(j+1))%B = _
      rw [Nat.add_mod, ih (by omega), Nat.pow_succ, ← Nat.mul_assoc]
      simp

private theorem factor_cancel {T N low n0 np : Nat} (ht : T % B = low) (hn : N % B = n0)
    (prepared : (n0 * np + 1) % B = 0) : (((low*np) % B) * N + T) % B = 0 := by
  rw [Nat.add_mod, ht, Nat.mod_mul_mod, ← Nat.mul_mod_mod (low*np) N B, hn, Nat.mod_add_mod]
  rw [show low * np * n0 + low = low * (n0*np + 1) by grind,
    ← Nat.mul_mod_mod low (n0*np + 1) B, prepared, Nat.mul_zero, Nat.zero_mod]

private theorem shift_pow {w : Nat} (pos : 0 < w) : B^(w-1)*B = B^w := by
  have eq : (w-1).succ = w := by omega
  rw [← Nat.pow_succ, eq]

private theorem join_row {T high a digit n m l c r q1 shifted c2 d q2 P K : Nat}
    (product : digit*a + T = l + c*P) (split1 : r + B*q1 = high+c)
    (reduced : m*n + l = B*shifted + c2*P) (split2 : d+B*q2 = r+c2) (power : K*B = P) :
    B*(shifted + d*K + (q1+q2)*P) = T + high*P + digit*a + m*n := by
  grind

/-- One real CIOS row returns a normalized accumulator and a reduction factor. The
radix identity uses the row's native division and the modulus inverse in scratch. -/
public theorem row_wp {W : Type} {rely : Store W → Store W → Prop} {ctx : Context (Store W)}
    {s : Store W} {w : Work} {wi : Val Int32} {i width : Nat}
    {Q : PostCond (Value .unit) (Shape (Store W))}
    {cold : Array Int32} (view : Resident cold width s w) (prepared : ModPrepared w width)
    (aOK : LimbsOK w.a) (bOK : LimbsOK w.b) (tOK : LimbsOK w.t)
    (iOK : i < width) (iSeen : observe ctx wi = some (.i32 (.ofNat i)))
    (next : ∀ u out (factor : Nat), Resident cold width u {w with t := out} → factor < Limb.radix →
      PrefixUpdate w.t out (width+2) → digits out (width+1) = 0 →
      Limb.radix * magnitude (digits out) (width+1) =
        magnitude (digits w.t) (width+1) + digits w.b i * magnitude (digits w.a) width + factor * magnitude (digits w.n) width →
      ScratchFrame s u → (Q.1 .unit u).down) :
    Satisfies (denote (Store.model rely) ctx (Montgomery.row width wi)) Q s := by
  rcases prepared with ⟨shape, nOK, _, _, npLo, npHi, inverse⟩
  obtain ⟨pos, cap⟩ := shape.widthOK
  obtain ⟨aSize, bSize, nSize⟩ := shape.operands
  have tSize := shape.carry
  let bi := digits w.b i
  let np := w.np.toInt.toNat
  have iFit : (Int32.ofNat i).toInt = Int.ofNat i := Int32.toInt_ofNat_of_lt (by omega)
  have npFit : Int32.ofNat np = w.np := by
    rw [← Int32.ofInt_eq_ofNat, show (np : Int) = w.np.toInt from Int.toNat_of_nonneg npLo, Int32.ofInt_toInt]
  have npOk : np < B := by
    change w.np.toInt < 32768 at npHi
    change w.np.toInt.toNat < 32768
    omega
  rw [Montgomery.row]
  prog_bind
  apply readIndex_wp Work.Nbt.b.focus (i := i) view.input.native (by omega) (by simp only [Work.Nbt.b.get]; omega)
    (by simpa only [Work.Nbt.b.get] using bOK) (by simp [iSeen, iFit, Value.word, limbPath])
  prog_intro c b bSeen
  prog_bind
  simp only [Work.Nbt.b.get] at bSeen
  apply multiplyScan_wp view (Nat.le_refl _) aSize (by omega) aOK tOK bSeen (digit_bound bOK (by omega))
  intro u out carry got cOk updated sumEq frame
  prog_intro c1 carryVal carrySeen
  prog_bind
  have len : out.size = 20 := updated.size.trans tSize
  apply readT_wp (w := {w with t := out}) (i := width) got (by omega) updated.valid
  prog_intro c2 high highSeen carrying [carrySeen]
  let h1 := digits out width + carry
  have h1Fit : h1 < 2147483648 := by
    have := digit_bound updated.valid (i := width) (by omega)
    simp only [h1, Limb.radix] at *
    omega
  prog_let c3 total totalSeen := plus highSeen carrySeen
  prog_div c4 q1 q1Seen := totalSeen, observe_i32 c3 32768, div_radix h1 h1Fit carrying [totalSeen]
  prog_mod lo1 digit1 low1 := totalSeen, observe_i32 c4 32768, mod_radix h1 h1Fit carrying [q1Seen]
  prog_bind
  have h1Mod : h1 % B < B := Nat.mod_lt _ (by decide)
  have q1Small : h1/B ≤ 1 := sum_carry (digit_bound updated.valid (by omega)) cOk
  have h1Quo : h1/B < B := by change h1/32768 < 32768; change h1/32768 ≤ 1 at q1Small; omega
  apply putT_wp (w := {w with t := out}) (i := width) got (by omega)
    low1
  intro u1 got1 frame1
  prog_intro c5 _ _ carrying [q1Seen]
  prog_bind
  let out1 := out.setIfInBounds width (.ofNat (h1%B))
  have p1 : PrefixUpdate w.t out1 (width+1) := updated.snoc (by omega) h1Mod
  apply putT_wp (w := {w with t := out1}) (i := width+1) got1 (by omega) q1Seen
  intro u2 got2 frame2
  prog_intro c6 _ _
  prog_bind
  let out2 := out1.setIfInBounds (width+1) (.ofNat (h1/B))
  have p2 : PrefixUpdate w.t out2 (width+2) := p1.snoc (by simp [out1, len]; omega) h1Quo
  have len2 : out2.size = 20 := p2.size.trans tSize
  apply readT_wp (w := {w with t := out2}) (i := 0) got2 (by decide) p2.valid
  prog_intro c7 low lowSeen
  prog_bind
  apply readScore_wp
  prog_intro c8 npVal npSeen carrying [lowSeen]
  rw [got2.input.inverse] at npSeen
  rw [← npFit] at npSeen
  let product := digits out2 0 * np
  have lowOK : digits out2 0 < B := digit_bound p2.valid (by omega)
  have prodFit : product < 2147483648 := (Limb.mac_bound lowOK npOk (by decide : 0 < B) (by decide : 0 < B)).2
  prog_let c9 p pSeen := times lowSeen npSeen
  let factor := product % B
  have factorOK : factor < B := Nat.mod_lt _ (by decide)
  have modWord : I32.modulo (.ofNat product) 32768 = some (.ofNat factor) := by
    rw [I32.modulo_pos _ _ (by decide), Int32.toInt_ofNat_of_lt prodFit]
    change some (Int32.ofInt ((product : Int) % (B : Int))) = _
    rw [← Int.natCast_emod, Int32.ofInt_eq_ofNat]
  prog_mod cFactor m mSeen := pSeen, observe_i32 c9 (32768 : Int32), modWord
  prog_bind
  apply reduceScan_wp (w := {w with t := out2}) got2 (Nat.le_refl _) nSize (show width ≤ out2.size by omega) nOK p2.valid mSeen factorOK
  intro u3 out3 last lost got3 lastOk lostOk p3 reduceEq frame3
  prog_intro c11 lastVal lastSeen
  prog_bind
  have len3 : out3.size = 20 := p3.size.trans len2
  apply readT_wp (w := {w with t := out3}) (i := width) got3 (by omega) p3.valid
  prog_intro c12 upper upperSeen carrying [lastSeen]
  let h2 := digits out3 width + last
  have d3 := digit_bound p3.valid (i := width) (by omega)
  have h2Fit : h2 < 2147483648 := by simp only [h2, Limb.radix] at *; omega
  prog_let c13 s2 sSeen := plus upperSeen lastSeen
  prog_div c14 q2 q2Seen := sSeen, observe_i32 c13 32768, div_radix h2 h2Fit carrying [sSeen]
  prog_mod lo2 digit2 low2 := sSeen, observe_i32 c14 32768, mod_radix h2 h2Fit carrying [q2Seen]
  prog_bind
  have h2Mod : h2 % B < B := Nat.mod_lt _ (by decide)
  have q2Small : h2/B ≤ 1 := sum_carry d3 lastOk
  apply putT_wp (w := {w with t := out3}) (i := width-1) got3 (by omega)
    low2
  intro u4 got4 frame4
  prog_intro c15 _ _ carrying [q2Seen]
  prog_bind
  let out4 := out3.setIfInBounds (width-1) (.ofNat (h2%B))
  have at4 : width-1 < out3.size := by omega
  have len4 : out4.size = 20 := by simp [out4, len3]
  have p4 : PrefixUpdate out2 out4 width := by simpa only [Nat.sub_add_cancel (by omega : 1 ≤ width)] using p3.snoc at4 h2Mod
  apply readT_wp (w := {w with t := out4}) (i := width+1) got4 (by omega) p4.valid
  prog_intro c16 top topSeen carrying [q2Seen]
  prog_bind
  have topEq : digits out4 (width+1) = h1/B := by
    rw [p4.digit (by omega)]
    change digits (out1.setIfInBounds (width+1) (.ofNat (h1/B))) (width+1) = _
    have bound : width+1 < out1.size := by simp [out1, len]; omega
    rw [digits_write bound h1Quo]
    simp
  rw [topEq] at topSeen
  have topOk : h1/B + h2/B < B := by
    change h1/32768 ≤ 1 at q1Small
    change h2/32768 ≤ 1 at q2Small
    change h1/32768 + h2/32768 < 32768
    omega
  apply putT_wp (w := {w with t := out4}) (i := width) got4 (by omega)
    (plus topSeen q2Seen)
  intro u5 got5 frame5
  prog_intro c17 _ _
  let out5 := out4.setIfInBounds width (.ofNat (h1/B + h2/B))
  have len5 : out5.size = 20 := by simp [out5, len4]
  have p5 := p4.snoc (by omega : width < out4.size) topOk
  apply putT_wp (w := {w with t := out5}) (i := width+1) got5 (by omega)
    (observe_nat c17 0)
  intro u6 got6 frame6
  let result := out5.setIfInBounds (width+1) 0
  have zeroOk : 0 < B := by decide
  have p6 := p5.snoc (by omega : width+1 < out5.size) zeroOk
  have doneFrame := frame.trans (frame1.trans (frame2.trans (frame3.trans (frame4.trans (frame5.trans frame6)))))
  apply next u6 result factor got6 factorOK (p2.chain p6 (Nat.le_refl _)) _ _ doneFrame
  · change digits (out5.setIfInBounds (width+1) (.ofNat 0)) (width+1) = 0
    rw [digits_write (show width+1 < out5.size by omega) zeroOk]
    simp
  · have hOut2 : mag out2 width = mag out width := by
      exact (mag_write_prefix (xs := out1) (i := width+1) (by simp [out1, len]; omega) h1Quo (by omega)).trans
        (mag_write_prefix (xs := out) (i := width) (by omega) h1Mod (Nat.le_refl _))
    have normN : digits w.n 0 < B := digit_bound nOK (by omega)
    have cancel := factor_cancel (T := mag out2 width) (N := mag w.n width) (np := np)
      (by rw [mag_mod pos, Nat.mod_eq_of_lt lowOK]) (by rw [mag_mod pos, Nat.mod_eq_of_lt normN]) inverse
    change factor * mag w.n width + mag out2 width = _ at reduceEq
    have scale := shift_pow pos
    have zeroLoss : lost = 0 := by
      have mod := congrArg (· % B) reduceEq
      rw [cancel, ← scale, ← Nat.mul_assoc] at mod
      simpa [Nat.add_mod, Nat.mod_eq_of_lt lostOk] using mod.symm
    have upper0 := updated.digit (i := width) (j := width) (Nat.le_refl _)
    have hi2 : digits out3 width = h1%B := by
      rw [p3.digit (by omega)]
      change digits (out1.setIfInBounds (width+1) (.ofNat (h1/B))) width = _
      rw [digits_write (show width+1 < out1.size by simp [out1, len]; omega) h1Quo]
      change (if width = width+1 then h1/B else digits out1 width) = _
      rw [ite_eq_right (by omega)]
      change digits (out.setIfInBounds width (.ofNat (h1%B))) width = _
      rw [digits_write (show width < out.size by omega) h1Mod]
      simp
    have eq4 : mag out4 width = mag out3 (width-1) + (h2%B)*B^(width-1) := by
      simpa only [Nat.sub_add_cancel (by omega : 1 ≤ width)] using mag_snoc_word at4 h2Mod
    have eq5 : mag out5 (width+1) = mag out4 width + (h1/B+h2/B)*B^width := mag_snoc_word (by omega) topOk
    have eq6 : mag result (width+1) = mag out5 (width+1) := mag_write_prefix (by omega) zeroOk (Nat.le_refl _)
    change B * mag result (width+1) = mag w.t (width+1) + bi*mag w.a width + factor*mag w.n width
    rw [eq6, eq5, eq4]
    change _ = mag w.t width + digits w.t width * B^width + bi*mag w.a width + factor*mag w.n width
    rw [hOut2, zeroLoss] at reduceEq
    have split1 := Nat.mod_add_div h1 B
    have split2 := Nat.mod_add_div h2 B
    change h1%B + B*(h1/B) = digits out width + carry at split1
    change h2%B + B*(h2/B) = digits out3 width + last at split2
    rw [upper0] at split1
    rw [hi2] at split2
    exact join_row sumEq split1 (by simpa only [Nat.zero_add] using reduceEq) split2 scale

end RsaLab.Verification
