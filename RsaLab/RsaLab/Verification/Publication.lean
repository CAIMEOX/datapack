module

public import RsaLab.Montgomery
public import RsaLab.Verification.Work
meta import Oria.Verification.Tactics

set_option doc.verso true
set_option linter.missingDocs true

namespace RsaLab.Verification

open Oria Oria.Verification Std.Do

/-- The actual result publisher copies the requested prefix and preserves the other
workspace fields. At width eighteen the pre-existing result's contents are immaterial. -/
public theorem copyResult_wp {W : Type} {rely : Store W → Store W → Prop} {ctx : Context (Store W)}
    {s : Store W} {w : Work} {width : Nat} {Q : PostCond (Value .unit) (Shape (Store W))}
    (decoded : s.view work = some w) (small : width ≤ 18) (src : width ≤ w.t.size) (dst : width ≤ w.r.size)
    (next : ∀ u out, u.view work = some {w with r := out} → out.size = w.r.size →
      (∀ i : Nat, i < width → out[i]? = w.t[i]?) → ScratchFrame s u → (Q.1 .unit u).down) :
    Satisfies (denote (Store.model rely) ctx (Montgomery.copyResult width)) Q s := by
  induction width generalizing ctx Q with
  | zero =>
    rw [Montgomery.copyResult, denote_weaken, denote_pure, observe_unit, satisfies_value]
    exact next s w.r decoded rfl (by intro i hi; omega) (.refl _ _)
  | succ i ih =>
    rw [Montgomery.copyResult]
    prog_bind
    apply ih (by omega) (by omega) (by omega)
    intro u out view len first frame
    prog_intro c _ _
    prog_bind
    simp only [Work.Nbt.t.access]
    have inSource : i < w.t.size := by omega
    apply read_limb_wp Work.Nbt.t.focus view (by omega) (by simpa only [Work.Nbt.t.get] using inSource)
    prog_intro c' x seen
    simp only [Work.Nbt.r.access]
    have inDest : i < out.size := by rw [len]; omega
    apply write_limb_wp Work.Nbt.r.focus view (by omega) (by simpa only [Work.Nbt.r.get] using inDest) seen
    intro v final framed
    let out' := out.setIfInBounds i w.t[i]
    apply next v out' (by simpa only [Work.Nbt.r.set, Work.Nbt.r.get, Work.Nbt.t.get] using final)
      (by simp [out', len]) _ (frame.trans (.write framed))
    intro j hj
    by_cases same : j = i
    · subst j
      rw [show out' = out.setIfInBounds i w.t[i] from rfl,
        Array.getElem?_setIfInBounds_self_of_lt inDest, Array.getElem?_eq_getElem inSource]
    · rw [show out' = out.setIfInBounds i w.t[i] from rfl, Array.getElem?_setIfInBounds_ne (Ne.symm same)]
      exact first j (by omega)

/-- Read the publication counter from its IntTag, independently of the other output fields. -/
public theorem readCounter_wp {W : Type} {ctx : Context (Store W)} {s : Store W}
    {p : Nbt.Access (Val Int32) Output Int32} {Q : PostCond (Value .i32) (Shape (Store W))}
    (atPath : selectedPath ctx p = some [.key Output.Nbt.multiplications.focus.key]) (present : CounterPresent s)
    (next : ∀ n, s.select (.ofGlobal output) [.key Output.Nbt.multiplications.focus.key] = some ⟨.int, .int n⟩ →
      (Q.1 (.i32 n) s).down) : Satisfies (denote (Store.model JobRely) ctx (Nbt.readI32 output p)) Q s := by
  obtain ⟨n, found⟩ := present
  exact readI32_wp atPath found (next n found)

/-- Incrementing an IntTag is a changed native write, including at signed wraparound.
This publication preserves the complete private workspace. -/
public theorem incrementCounter_wp {W : Type} {ctx : Context (Store W)} {s : Store W}
    {p : Nbt.Access (Val Int32) Output Int32} {x : Val Int32} {n : Int32} {Q : PostCond (Value .unit) (Shape (Store W))}
    (atPath : selectedPath ctx p = some [.key Output.Nbt.multiplications.focus.key])
    (known : s.select (.ofGlobal output) [.key Output.Nbt.multiplications.focus.key] = some ⟨.int, .int n⟩)
    (seen : observe ctx x = some (.i32 (n+1)))
    (next : ∀ u, u.view work = s.view work → CounterPresent u → (Q.1 .unit u).down) :
    Satisfies (denote (Store.model JobRely) ctx (Nbt.set output p (.i32 x))) Q s := by
  let tag : Nbt.Any := ⟨.int, .int (n+1)⟩
  obtain ⟨u, changeState⟩ := Store.replace_of_select known tag
  rw [denote_set _ _ _ _ _ (tag := tag) atPath (by simp [writeTag, seen, Value.word, tag]),
    Store.satisfies_write, nativeTag_int, changeState]
  refine ⟨?_, fun _ => next u ?_ ⟨n+1, Store.select_replace_self changeState⟩⟩
  · rintro ⟨old, found, eq⟩
    rw [known] at found
    cases found
    have stuck : n = n+1 := (sameTagValue_int _ _).mp eq
    have no : (0 : Int32) ≠ 1 := by decide
    apply False.elim (no _)
    calc
      0 = n-n := (Int32.sub_self n).symm
      _ = n+1-n := congrArg (·-n) stuck
      _ = 1 := by rw [Int32.add_comm n 1, Int32.add_sub_cancel]
  · have frame := Store.frames_replace changeState
    have kept : u.docs (.ofGlobal work) = s.docs (.ofGlobal work) := by
      simpa only [Store.select_root] using frame.2 _ [] (.inl (Ne.symm output_ne_work))
    simp only [Store.view, kept]

end RsaLab.Verification
