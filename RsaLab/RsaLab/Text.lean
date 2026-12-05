module

public import RsaLab.Jobs
public import Oria.Datapack.Spec
meta import Oria
meta import RsaLab.Jobs

namespace RsaLab.Text

open Oria

public abbrev blockBytes : Nat := 31
private abbrev fanout : Nat := 16
private abbrev levels : Nat := 3
private abbrev capacity : Nat := fanout ^ levels

-- OS2IP of at most 31 bytes is below every generated 256-bit modulus.
public theorem block_bound {m : Nat} (h : m < 256 ^ blockBytes) : m < 2 ^ 255 :=
  Nat.lt_trans h (by decide)

/-- The low bits and the next byte/limb both fit in an I32 during radix conversion. -/
public theorem reservoir_bound {low scale digit : Nat} (hl : low < scale)
    (hs : scale ≤ 16384) (hd : digit < 32768) : low + digit * scale < 2147483648 := by
  have h := Nat.mul_le_mul (show digit ≤ 32767 by omega) hs
  omega

private structure Letter where
  ch : String
  code : Int32
  escaped : String
  deriving Nbt.Repr

private structure Needle where
  ch : String := ""
  deriving Nbt.Repr

private structure Buffers where
  needle : Needle := {}
  text : String := ""
  cipher : Ciphertext := {}
  chunk : Array String := #[]
  parts : Array String := #[]
  joined : Array String := #[]
  deriving Nbt.Repr

private def letters : Nbt.Global (Array Letter) := Nbt.Global.init "codec" (.key "letters") <|
  (Array.range 128).map fun i =>
    ⟨String.singleton (Char.ofNat i), Int32.ofNat i,
     String.ofList (List.replicate (2 ^ (levels - 1)) '\\') ++ "x" ++ hexDigitRepr (i / 16) ++ hexDigitRepr (i % 16)⟩

private def buf : Nbt.Global Buffers := Nbt.Global.init "codec" (.key "buf") {}
public def register : Datapack.Builder Unit := do
  Datapack.global letters
  Datapack.global buf

private def ordinal (needle : Val (Nbt.Snapshot Needle)) :=
  Nbt.getAt letters Nbt.Access.root
    ⟨.matching (.dynamic (Nbt.asData needle)), [.key ⟨"code"⟩]⟩

@[mcfunction]
private def byteAt (i : Val Int32) := show Prog _ Int32 from do
  let ch := Buffers.Nbt.needle.then Needle.Nbt.ch
  -- A one-unit slice changes the empty string, including after repeated characters.
  (Nbt.set buf ch (.literal "")).ignore
  Nbt.sliceString buf ch buf Buffers.Nbt.text (.between i (i + 1))
  let needle ← Nbt.snapshot buf Buffers.Nbt.needle
  ordinal needle

private def textLength := show Prog _ Int32 from do
  let src := Work.Nbt.inbox.then Input.Nbt.text
  let n ← Nbt.stringLength work src
  if n > Big.index capacity then Prog.fail
  (Nbt.set buf Buffers.Nbt.text (.literal "")).ignore
  (Nbt.sliceString buf Buffers.Nbt.text work src .all).ignore
  -- Native string extraction also accepts numbers. Copying the StringTag back to
  -- the private input snapshot changes exactly the malformed cases, including 0.
  let coerced ← (Nbt.copy work src buf Buffers.Nbt.text).isSuccess
  if coerced then Prog.fail
  return n

-- Read the big-endian bytes backwards. `low < scale` holds on entry; each full group of
-- 15 bits is written exactly once. The last partial limb is zero-padded at the high end.
@[mcfunction]
private def packBlock (start stop : Val Int32) : Prog job Unit := do
  (Nbt.set work Work.Nbt.base (.literal zero)).ignore
  let rec next (pos j low scale : Val Int32) : Prog job Unit := do
    if pos < start then
      Prog.ignore do work.base[j] := low
      return Val.unit
    Task.checkpoint
    let c ← byteAt.call pos
    let x := low + c * scale
    let s := scale * 256
    if s >= 32768 then
      let hi ← x / 32768
      Prog.ignore do work.base[j] := x - hi * 32768
      let tailScale ← s / 32768
      next (pos - 1) (j + 1) hi tailScale
    else next (pos - 1) j x s
  next (stop - 1) 0 0 1

@[mcfunction]
public def encrypt := show Prog _ Unit from do
  Jobs.reset
  try
    Jobs.selectKey false
    let n ← textLength
    (Nbt.set buf Buffers.Nbt.cipher (.literal ({} : Ciphertext))).ignore
    Prog.ignore do buf.cipher.length := n
    if n > 0 then Montgomery.prepare256.call
    let rec blocks (i : Val Int32) : Prog job Unit := do
      if i >= n then return Val.unit
      Task.checkpoint
      let k := I32.min (n - i) (Big.index blockBytes)
      packBlock.call i (i + k)
      Jobs.cryptBlock false
      Nbt.appendFrom buf (Buffers.Nbt.cipher.then Ciphertext.Nbt.blocks) work Work.Nbt.r
      blocks (i + k)
    blocks 0
    (Nbt.copy output Output.Nbt.ciphertext buf Buffers.Nbt.cipher).ignore
    Prog.ignore do output.status := 2
  catch _ => Prog.ignore do output.status := 3

-- Consume low limbs first. Prepending to a block of at most 31 pieces restores source
-- order. A representative must fit the declared byte width and decode entirely to ASCII.
@[mcfunction]
private def unpackBlock (size : Val Int32) : Prog job Unit := do
  (Nbt.clear buf Buffers.Nbt.chunk).ignore
  let rec next (left j low scale : Val Int32) : Prog job Unit := do
    Task.checkpoint
    if left == 0 then
      if low != 0 then Prog.fail
      let rec high (p : Val Int32) : Prog job Unit := do
        if p >= 18 then return Val.unit
        Task.checkpoint
        let x ← work.r[p]
        if x != 0 then Prog.fail
        high (p + 1)
      high j
    else if scale < 256 then
      let x ← work.r[j]
      next left (j + 1) (low + scale * x) (scale * 32768)
    else
      let q ← low / 256
      let c := low - q * 256
      if c >= 128 then Prog.fail
      Nbt.prependFrom buf Buffers.Nbt.chunk letters ((Nbt.Access.root.at c).then Letter.Nbt.escaped)
      let s ← scale / 256
      next (left - 1) j q s
  next size 0 0 1
  Nbt.appendAll buf Buffers.Nbt.parts buf Buffers.Nbt.chunk

-- Each merge removes one level of SNBT escaping. All holes come only from the ASCII
-- table or an earlier merge. Only the last merge produces arbitrary text, as data.
private def joinGroup : Nat → Val Int32 → List (Val (Nbt.Data (some .string))) → Prog job Unit
  | 0, _, rev => (Nbt.append buf Buffers.Nbt.joined (.quoted rev.reverse)).weaken
  | k + 1, start, rev => do
    let s ← Nbt.snapshot buf (Buffers.Nbt.parts.at (start + Big.index (fanout - (k + 1))))
    joinGroup k start (Nbt.asData s :: rev)

@[mcfunction]
private def mergeLevel : Prog job Unit := do
  let n ← Nbt.length buf Buffers.Nbt.parts
  (Nbt.clear buf Buffers.Nbt.joined).ignore
  -- One trailing group of empty strings pads only the final read.
  let rec pad (k : Val Int32) : Prog job Unit := do
    if k >= Big.index (fanout - 1) then return Val.unit
    Task.checkpoint
    Nbt.append buf Buffers.Nbt.parts (.literal "")
    pad (k + 1)
  pad 0
  let rec groups (i : Val Int32) : Prog job Unit := do
    if i >= n then return Val.unit
    Task.checkpoint
    joinGroup fanout i []
    groups (i + Big.index fanout)
  groups 0
  (Nbt.copy buf Buffers.Nbt.parts buf Buffers.Nbt.joined).ignore

private def renderText (n : Val Int32) : Prog job Unit := do
  if n == 0 then (Nbt.set output Output.Nbt.text (.literal "")).ignore
  else
    let rec passes (i : Val Int32) : Prog job Unit := do
      if i >= Big.index levels then return Val.unit
      Task.checkpoint
      mergeLevel.call
      passes (i + 1)
    passes 0
    (Nbt.copy output Output.Nbt.text buf (Buffers.Nbt.parts.at (I32.lit 0))).ignore

@[mcfunction]
public def decrypt := show Prog _ Unit from do
  Jobs.reset
  try
    Jobs.selectKey true
    let n ← work.inbox.ciphertext.length
    if n < 0 || n > Big.index capacity then Prog.fail
    let frame := Work.Nbt.inbox.then Input.Nbt.ciphertext
    let path := frame.then Ciphertext.Nbt.blocks
    let count ← Nbt.length work path
    let expected ← (n + Big.index (blockBytes - 1)) / Big.index blockBytes
    if count != expected then Prog.fail
    -- Data.get measures many native tag kinds. Compare against canonical tags in
    -- private storage: set-from succeeds on a difference, including a tag mismatch.
    (Nbt.set buf Buffers.Nbt.cipher (.literal ({} : Ciphertext))).ignore
    Prog.ignore do buf.cipher.length := n
    let different ← (Nbt.copy buf (Buffers.Nbt.cipher.then Ciphertext.Nbt.length) work
      (frame.then Ciphertext.Nbt.length)).isSuccess
    if different then Prog.fail
    if count == 0 then
      let different ← (Nbt.copy buf (Buffers.Nbt.cipher.then Ciphertext.Nbt.blocks) work path).isSuccess
      if different then Prog.fail
    (Nbt.clear buf Buffers.Nbt.parts).ignore
    if n > 0 then Montgomery.prepare256.call
    let rec blocks (i : Val Int32) : Prog job Unit := do
      if i >= count then return Val.unit
      Task.checkpoint
      Jobs.loadDigits (path.at i) Work.Nbt.base
      let different ← (Nbt.copy work Work.Nbt.base work (path.at i)).isSuccess
      if different then Prog.fail
      let cmp ← Big.compare Work.Nbt.base Work.Nbt.n 18
      if cmp >= 0 then Prog.fail
      Jobs.cryptBlock true
      let k := I32.min (n - i * Big.index blockBytes) (Big.index blockBytes)
      unpackBlock.call k
      blocks (i + 1)
    blocks 0
    renderText n
    Prog.ignore do output.status := 2
  catch _ => Prog.ignore do output.status := 3

end RsaLab.Text
