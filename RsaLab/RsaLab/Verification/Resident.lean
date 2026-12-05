module

public import RsaLab.Montgomery
public import RsaLab.Verification.Work
meta import Oria.Verification.Tactics

set_option doc.verso true
set_option linter.missingDocs true

namespace RsaLab.Verification
open Oria Oria.Verification Std.Do

/-- The first k staged words agree with the corresponding source array, even when
the document has additional inactive words. -/
@[expose] public def Cached (xs input : Array Int32) (k : Nat) : Prop :=
  ∀ i, i < k → xs[i]? = input[i]?

private theorem Cached.extend {xs input : Array Int32} {k : Nat} (h : Cached xs input k)
    (dest : k < xs.size) (src : k < input.size) : Cached (xs.setIfInBounds k input[k]) input (k+1) := by
  intro i hi
  by_cases eq : k = i
  · subst i
    rw [Array.getElem?_setIfInBounds_self_of_lt dest, Array.getElem?_eq_getElem src]
  · rw [Array.getElem?_setIfInBounds_ne eq, h i (by omega)]

/-- Immutable operand snapshots at multiplication entry. The NBT document stays
available for dynamic selection of b and for final publication. -/
public structure Staged {W : Type} (s : Store W) (w : Work) (width : Nat) : Prop where
  /-- The original native workspace, including the pre-product carry field. -/
  native : s.view work = some w
  /-- All statically addressed operand words have score locations. -/
  capacity : width ≤ 18
  /-- Active multiplicand prefix. -/
  left : Cached (s.words Words.a) w.a width
  /-- Active modulus prefix. -/
  modulus : Cached (s.words Words.n) w.n width
  /-- Inverse used in every row. -/
  inverse : s.score Words.np 0 = w.np

/-- During the row loop the scores own the current accumulator. The native carry
array is the entry snapshot until the loop publishes its twenty words. -/
public structure Resident {W : Type} (cold : Array Int32) (width : Nat) (s : Store W) (w : Work) : Prop where
  /-- The frozen native state and staged input limbs. -/
  input : Staged s {w with t := cold} width
  /-- All live carry and padding words have their exact score values. -/
  carry : s.words Words.t = w.t

private theorem distinct_a_t : Words.a.name ≠ Words.t.name := by decide
private theorem distinct_n_t : Words.n.name ≠ Words.t.name := by decide
private theorem distinct_np_t : Words.np.name ≠ Words.t.name := by decide
private theorem distinct_a_n : Words.a.name ≠ Words.n.name := by decide
private theorem distinct_a_np : Words.a.name ≠ Words.np.name := by decide
private theorem distinct_n_np : Words.n.name ≠ Words.np.name := by decide

private theorem Staged.writeT {W : Type} {s : Store W} {w : Work} {k : Nat}
    (h : Staged s w k) (i : Fin 20) (v : Int32) : Staged (s.setScore Words.t i v) w k := by
  exact ⟨(Store.view_setScore _ _ _ _ _).trans h.native, h.capacity,
    by simpa only [Store.words_setScore_other _ _ _ _ _ distinct_a_t] using h.left,
    by simpa only [Store.words_setScore_other _ _ _ _ _ distinct_n_t] using h.modulus,
    by simpa only [Store.score_setScore_other _ _ _ _ _ _ distinct_np_t] using h.inverse⟩

/-- A row resumption preserves the frozen document, the two staged prefixes, its inverse
and the live carry scores. Shared world state can change independently. -/
public theorem Resident.resume {W : Type} {cold : Array Int32} {k : Nat} {s u : Store W} {w : Work}
    (h : Resident cold k s w) (step : JobRely s u) : Resident cold k u w := by
  have owned := step.2.2
  have left := owned.words_eq (g := Words.a) (privateScore_cell (by simp [Words.tables]))
  have mod := owned.words_eq (g := Words.n) (privateScore_cell (by simp [Words.tables]))
  have carry := owned.words_eq (g := Words.t) (privateScore_cell (by simp [Words.tables]))
  have inv := owned.score_eq (g := Words.np) (i := 0) (privateScore_cell (by simp [Words.tables]) _)
  exact ⟨⟨step.work_view.trans h.input.native, h.input.capacity, by rw [left]; exact h.input.left,
    by rw [mod]; exact h.input.modulus, inv.trans h.input.inverse⟩, carry.trans h.carry⟩

private theorem get_wp {W : Type} {rely : Store W → Store W → Prop} {c : Context (Store W)}
    {s : Store W} {n : Nat} (tab : Score.Table .mutable n) {i : Nat} (fit : i < n)
    {Q : PostCond (Value .i32) (Shape (Store W))}
    (next : (Q.1 (.i32 (s.score tab ⟨i,fit⟩)) s).down) :
    Satisfies (denote (Store.model rely) c (Montgomery.get tab i)) Q s := by
  rw [Montgomery.get, dite_eq_left fit, denote_weaken]
  exact readScore_wp next

private theorem put_wp {W : Type} {rely : Store W → Store W → Prop} {c : Context (Store W)}
    {s : Store W} {n : Nat} (tab : Score.Table .mutable n) {i : Nat} (fit : i < n)
    {x : Val Int32} {v : Int32} (seen : observe c x = some (.i32 v))
    {Q : PostCond (Value .unit) (Shape (Store W))} (next : (Q.1 .unit (s.setScore tab ⟨i,fit⟩ v)).down) :
    Satisfies (denote (Store.model rely) c (Montgomery.put tab i x)) Q s := by
  rw [Montgomery.put, dite_eq_left fit, denote_weaken]
  exact writeScore_wp seen next

/-- Read one normalized score word using its abstract array's observation. -/
public theorem resident_digit_wp {W : Type} {rely : Store W → Store W → Prop} {c : Context (Store W)}
    {s : Store W} {n : Nat} (tab : Score.Table .mutable n) {i : Nat} (fit : i < n)
    {xs : Array Int32} (word : (s.words tab)[i]? = xs[i]?) (atWord : i < xs.size) (norm : LimbsOK xs)
    {Q : PostCond (Value .i32) (Shape (Store W))}
    (next : (Q.1 (.i32 (.ofNat (digits xs i))) s).down) :
    Satisfies (denote (Store.model rely) c (Montgomery.get tab i)) Q s := by
  have within : i < (s.words tab).size := by simpa using fit
  rw [Array.getElem?_eq_getElem within, Array.getElem?_eq_getElem atWord] at word
  apply get_wp tab fit
  rwa [word_of_digit norm atWord, ← Option.some.inj word, Store.getElem_words] at next

/-- A score carry write updates exactly one logical limb; all native documents retain
their contents. The other staged inputs keep their snapshots. -/
public theorem resident_put_wp {W : Type} {rely : Store W → Store W → Prop} {c : Context (Store W)}
    {s : Store W} {w : Work} {cold : Array Int32} {k i : Nat} (view : Resident cold k s w)
    (fit : i < 20) {x : Val Int32} {v : Int32} (seen : observe c x = some (.i32 v))
    {Q : PostCond (Value .unit) (Shape (Store W))}
    (next : ∀ u, Resident cold k u {w with t := w.t.setIfInBounds i v} →
      ScratchFrame s u → (Q.1 .unit u).down) :
    Satisfies (denote (Store.model rely) c (Montgomery.put Words.t i x)) Q s := by
  apply put_wp Words.t fit seen
  apply next
  · exact ⟨view.input.writeT _ _, by rw [Store.words_setScore_self, view.carry]⟩
  · intro p _
    rw [Store.docs_setScore]

private theorem stage_wp {W : Type} {rely : Store W → Store W → Prop} {ctx : Context (Store W)}
    {s : Store W} {w : Work} {k : Nat} (view : s.view work = some w)
    (cap : k ≤ 18) (left : k ≤ w.a.size) (modulus : k ≤ w.n.size)
    {Q : PostCond (Value .unit) (Shape (Store W))}
    (next : ∀ u, u.docs = s.docs → Cached (u.words Words.a) w.a k → Cached (u.words Words.n) w.n k →
      (Q.1 .unit u).down) : Satisfies (denote (Store.model rely) ctx (Montgomery.stage k)) Q s := by
  induction k generalizing ctx Q with
  | zero =>
    rw [Montgomery.stage, denote_weaken, denote_pure, observe_unit, satisfies_value]
    exact next s rfl (by intro _ hi; omega) (by intro _ hi; omega)
  | succ i ih =>
    rw [Montgomery.stage]
    prog_bind
    apply ih (by omega) (by omega) (by omega)
    intro u docs a n
    have atNative : u.view work = some w := by simpa only [Store.view, docs] using view
    prog_intro c1 _ _
    prog_bind
    simp only [Work.Nbt.a.access]
    apply read_limb_wp Work.Nbt.a.focus atNative (by omega) (by simp only [Work.Nbt.a.get]; omega)
    prog_intro c2 x seen
    simp only [Work.Nbt.a.get] at seen
    prog_bind
    apply put_wp Words.a (by omega) seen
    prog_intro c3 _ _
    prog_bind
    let ua := u.setScore Words.a ⟨i, by omega⟩ w.a[i]
    have atA : ua.view work = some w := (Store.view_setScore _ _ _ _ _).trans atNative
    simp only [Work.Nbt.n.access]
    apply read_limb_wp Work.Nbt.n.focus atA (by omega) (by simp only [Work.Nbt.n.get]; omega)
    prog_intro c4 v word
    simp only [Work.Nbt.n.get] at word
    apply put_wp Words.n (by omega) word
    apply next
    · simp only [Store.docs_setScore, ua, docs]
    · rw [Store.words_setScore_other _ _ _ _ _ distinct_a_n, Store.words_setScore_self]
      exact a.extend (by simp; omega) (by omega)
    · rw [Store.words_setScore_self, Store.words_setScore_other _ _ _ _ _ (Ne.symm distinct_a_n)]
      exact n.extend (by simp; omega) (by omega)

private theorem clear_wp {W : Type} {rely : Store W → Store W → Prop} {ctx : Context (Store W)}
    {s : Store W} {w : Work} {k count : Nat} (staged : Staged s w k) (cap : count ≤ 20)
    {Q : PostCond (Value .unit) (Shape (Store W))}
    (next : ∀ u, u.docs = s.docs → Staged u w k → Cached (u.words Words.t) (Array.replicate 20 0) count →
      (Q.1 .unit u).down) : Satisfies (denote (Store.model rely) ctx (Montgomery.clear count)) Q s := by
  induction count generalizing ctx Q with
  | zero =>
    rw [Montgomery.clear, denote_weaken, denote_pure, observe_unit, satisfies_value]
    exact next s rfl staged (by intro _ impossible; omega)
  | succ i ih =>
    rw [Montgomery.clear]
    prog_bind
    apply ih (by omega)
    intro u docs input known
    prog_intro c _ _
    apply put_wp Words.t (by omega) (observe_nat c 0)
    apply next
    · simpa only [Store.docs_setScore] using docs
    · exact input.writeT _ _
    · rw [Store.words_setScore_self]
      have dst : i < (u.words Words.t).size := by simp; omega
      have src : i < (Array.replicate 20 (0 : Int32)).size := by simp; omega
      have extended := known.extend dst src
      rw [Array.getElem_replicate src] at extended
      exact extended

private theorem all_eq {xs ys : Array Int32} (eq : Cached xs ys xs.size) (len : xs.size = ys.size) : xs = ys :=
  Array.ext len fun i a b => Option.some.inj (by simpa only [Array.getElem?_eq_getElem a, Array.getElem?_eq_getElem b] using eq i a)

/-- Staging and zeroing create the exact row-loop representation from the native
boundary view. No initial score contents are assumed. -/
public theorem beginProduct_wp {W : Type} {rely : Store W → Store W → Prop} {ctx : Context (Store W)}
    {s : Store W} {w : Work} {k : Nat} (view : s.view work = some w)
    (cap : k ≤ 18) (left : k ≤ w.a.size) (modulus : k ≤ w.n.size)
    {Q : PostCond (Value .unit) (Shape (Store W))}
    (next : ∀ u, Resident w.t k u {w with t := Array.replicate 20 0} → ScratchFrame s u →
      (Q.1 .unit u).down) : Satisfies (denote (Store.model rely) ctx (Montgomery.beginProduct k)) Q s := by
  rw [Montgomery.beginProduct]
  prog_bind
  apply stage_wp view cap left modulus
  intro u docs a n
  prog_intro c1 _ _
  prog_bind
  have atNative : u.view work = some w := by simpa only [Store.view, docs] using view
  apply readI32_view_wp (g := work) (word := w.np)
  · have fact := Store.viewAt_field (ctx := c1) Work.Nbt.np.focus atNative
    simpa [Store.viewAt, selectedPath_then, Work.Nbt.np.access, Work.Nbt.np.get] using fact
  prog_intro c2 np observed
  prog_bind
  apply writeScore_wp observed
  prog_intro c3 _ _
  let named := u.setScore Words.np 0 w.np
  have input : Staged named w k := ⟨(Store.view_setScore _ _ _ _ _).trans atNative, cap,
    by simpa only [named, Store.words_setScore_other _ _ _ _ _ distinct_a_np] using a,
    by simpa only [named, Store.words_setScore_other _ _ _ _ _ distinct_n_np] using n,
    by simp [named]⟩
  apply clear_wp input (by decide)
  intro v vdocs ready zeros
  apply next
  · exact ⟨ready, all_eq (by simpa using zeros) (by simp)⟩
  · intro key _
    rw [vdocs, Store.docs_setScore, docs]

private theorem flush_prefix_wp {W : Type} {rely : Store W → Store W → Prop} {ctx : Context (Store W)}
    {s : Store W} {w : Work} {count : Nat} (decoded : s.view work = some w)
    (src : count ≤ 20) (dst : count ≤ w.t.size)
    {Q : PostCond (Value .unit) (Shape (Store W))}
    (next : ∀ u out, u.view work = some {w with t := out} → out.size = w.t.size →
      Cached out (s.words Words.t) count → u.scores = s.scores → ScratchFrame s u → (Q.1 .unit u).down) :
    Satisfies (denote (Store.model rely) ctx (Montgomery.flush count)) Q s := by
  induction count generalizing ctx Q with
  | zero =>
    rw [Montgomery.flush, denote_weaken, denote_pure, observe_unit, satisfies_value]
    exact next s w.t decoded rfl (by intro _ impossible; omega) rfl (.refl _ _)
  | succ i ih =>
    rw [Montgomery.flush]
    prog_bind
    apply ih (by omega) (by omega)
    intro u out view len synced scores frame
    prog_intro c1 _ _
    prog_bind
    apply get_wp Words.t (by omega)
    prog_intro c2 x seen
    simp only [Work.Nbt.t.access]
    have inDest : i < out.size := by omega
    apply write_limb_wp Work.Nbt.t.focus view (by omega) (by simpa only [Work.Nbt.t.get] using inDest) seen
    intro v updated wrote
    apply next v (out.setIfInBounds i (u.score Words.t ⟨i,by omega⟩))
    · simpa only [Work.Nbt.t.set, Work.Nbt.t.get] using updated
    · simpa only [Array.size_setIfInBounds] using len
    · have same : u.score Words.t ⟨i,by omega⟩ = (s.words Words.t)[i]'(by simp; omega) := by
        rw [Store.getElem_words]; change u.scores _ = s.scores _; rw [scores]
      rw [same]
      exact synced.extend inDest (by simp; omega)
    · exact wrote.scores.trans scores
    · exact frame.trans (.write wrote)

/-- Publishing all twenty score words restores the full decoded NBT workspace.
Unrelated native documents keep their pre-publication values. -/
public theorem flush_wp {W : Type} {rely : Store W → Store W → Prop} {ctx : Context (Store W)}
    {s : Store W} {w : Work} {cold : Array Int32} {k : Nat} (view : Resident cold k s w)
    (length : cold.size = 20) {Q : PostCond (Value .unit) (Shape (Store W))}
    (next : ∀ u, u.view work = some w → ScratchFrame s u → (Q.1 .unit u).down) :
    Satisfies (denote (Store.model rely) ctx (Montgomery.flush 20)) Q s := by
  apply flush_prefix_wp view.input.native (by decide) (by simpa only using Nat.le_of_eq length.symm)
  intro u out decoded len synced _ frame
  have outSize : out.size = 20 := len.trans length
  have eq : out = w.t := (all_eq (by simpa only [outSize] using synced) (by simp [outSize])).trans view.carry
  subst out
  exact next u decoded frame

end RsaLab.Verification
