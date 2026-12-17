module

public import Typesetting.Hyphenation
import Typesetting.Fragment
meta import Typesetting.Fragment
public meta import Typesetting.Model
public import Typesetting.FontMetrics
meta import Oria
meta import Oria.Datapack
meta import Typesetting.Hyphenation
meta import Typesetting.FontMetrics

namespace Typesetting.Plain

open Oria Oria.Std Oria.Std.Command.Arg

/-- Plain map-author input. The initial draft is a complete 69-word paragraph. -/
@[expose] public def text : Nbt.Global String :=
  Nbt.Global.init "layout" (.key "text") (include_str ".." / "assets" / "lorem.txt").trimAscii.toString

/-- Last plain source selected at the press. Each element is a separate book page. -/
@[expose] public def pages : Nbt.Global (Array String) :=
  Nbt.Global.init "layout" (.key "draftPages") #[(include_str ".." / "assets" / "lorem.txt").trimAscii.toString]

private structure Needle where
  ch : String := ""
  deriving Nbt.Repr
private structure Glyph where
  ch : String
  info : Int32
  deriving Nbt.Repr
private structure Members where
  letters : Array String := #[""]
  deriving Nbt.Repr
private structure Group where
  letters : Array String
  info : Int32
  deriving Nbt.Repr

private def han (c : Char) : Bool :=
  (c.toNat >= 0x3400 && c.toNat < 0x4dc0) || (c.toNat >= 0x4e00 && c.toNat < 0xa000)

-- Word, ideograph, East Asian opener/closer, Western opener/closer,
-- horizontal space, LF, CR, discretionary hyphen, printed hyphen.
private def category (c : Char) : Nat :=
  if c == '\n' then 7 else if c == '\r' then 8
  else if " \t　".contains c then 6 else if c.toNat == 0xad then 9
  else if han c then 1 else if "（《「『【〈〔［｛".contains c then 2
  else if "，。！？、：；）》」』】〉〕］｝".contains c then 3
  else if "([{“‘«".contains c then 4 else if ".,!?:;)]}”’»…".contains c then 5
  else if "-‐".contains c then 10 else 0

private def alphabet (c : Char) : Nat :=
  let a := c.toLower.toNat
  if a >= 97 && a <= 122 then a - 96
  else if "æÆ".contains c then 27 else if "œŒ".contains c then 28 else 0

-- The native NBT matcher returns a scalar. Pack the class, pattern alphabet index
-- and both measured half-pixel advances into that one lookup.
private def pack (kind letter n u : Nat) : Int32 :=
  Int32.ofNat (((kind * 32 + letter) * 64 + n) * 64 + u)

private def glyphs : Nbt.Global (Array Glyph) :=
  let chars := FontMetrics.repertoire.toList ++ ['\t', '\n', '\r', Char.ofNat 0xad, '　']
  Nbt.Global.init "glyphs" (.key "fast") <| chars.toArray.map fun ch =>
    let (n, _, u, _) := (FontMetrics.glyph ch).getD (0, 0, 0, 0)
    {ch := String.singleton ch, info := pack (category ch) (alphabet ch) n u}

private def hanGroups : Nbt.Global (Array Group) :=
  let block (low length : Nat) := (Array.range length).map fun i => String.singleton (Char.ofNat (low+i))
  Nbt.Global.init "han" (.key "groups") #[{
    letters := block 0x3400 (0x4dc0-0x3400) ++ block 0x4e00 (0xa000-0x4e00)
    info := pack 1 0 18 18 }]

private structure Metrics where
  kinds : Array Int32 := #[]
  normal : Array Int32 := #[0]
  uniform : Array Int32 := #[0]
  letters : Array Int32 := #[]
  deriving Nbt.Repr

private structure Scratch where
  page : String := ""
  needle : Needle := {}
  member : Members := {}
  metrics : Metrics := {}
  ink : Int32 := 0
  deriving Nbt.Repr

-- A disposable cache has no place in the persistent document schema. The worker
-- stores complete columns together and only reads them for the matching edition.
private def revisionPath : Nbt.Query := .key "revision"
private def metricsPath : Nbt.Query := .key "metrics"

public def invalidate := show Prog _ Unit from do
  (Data.remove cache revisionPath).ignore
  (Data.remove cache metricsPath).ignore
  (Data.remove cache Fragment.path).ignore
  (Data.remove cache (.key "joints")).ignore

-- A pending, rejected or superseded job cannot authorize its columns for a
-- different publication. The frozen page sequence also includes page boundaries.
@[mcfunction]
public def sameSource (job : Val (Nbt.Ref Job)) := show Prog _ Bool from do
  let prior ← published.manuscript
  if prior != 5 then return Oria.Bool.lit false
  let revision ← published.revision
  let cachedRevision ← Data.get cache (some revisionPath)
  if revision != cachedRevision then return Oria.Bool.lit false
  let fragmentCount ← Data.get cache (some Fragment.path)
  let boxCount ← Nbt.length published Job.Nbt.boxes
  if fragmentCount != boxCount then return Oria.Bool.lit false
  let source ← Nbt.snapshot job Job.Nbt.sourcePages
  let cached ← Nbt.snapshot published Job.Nbt.sourcePages
  Nbt.sameValue (Nbt.asData source) (Nbt.asData cached)

public def stamp (job : Val (Nbt.Ref Job)) := show Prog _ Unit from do
  (Nbt.store job Job.Nbt.revision cache revisionPath).ignore

private def memChar := Scratch.Nbt.member.then (Members.Nbt.letters.at (I32.lit 0))
private def chField : Nbt.Access (Val Int32) Scratch String := Scratch.Nbt.needle.then Needle.Nbt.ch

@[mcfunction]
private def lookup (s : Val (Nbt.Ref Scratch)) (i : Val Int32) := show Prog _ Int32 from do
  (Nbt.sliceString s chField s Scratch.Nbt.page (.between i (i + 1))).ignore
  let needle ← Nbt.snapshot s Scratch.Nbt.needle
  let exact ← (Nbt.getAt glyphs Nbt.Access.root
    ⟨.matching (.dynamic (Nbt.asData needle)), [.key ⟨"info"⟩]⟩).getD (I32.lit (-1))
  if exact >= 0 then return exact
  (Nbt.copy s memChar s chField).ignore
  let one ← Nbt.snapshot s Scratch.Nbt.member
  (Nbt.getAt hanGroups Nbt.Access.root
    ⟨.matching (.dynamic (Nbt.asData one)), [.key ⟨"info"⟩]⟩).getD (I32.lit (-1))

private def failAt (job : Val (Nbt.Ref Job)) (reason atPos : Val Int32) := show Prog _ Bool from do
  (Nbt.set job Job.Nbt.problem (.i32 reason)).ignore
  (Nbt.set job Job.Nbt.failedAt (.i32 atPos)).ignore
  return Oria.Bool.lit false

@[mcfunction]
private def measure (job : Val (Nbt.Ref Job)) (s : Val (Nbt.Ref Scratch))
    (length offset : Val Int32) : Prog grade Bool := do
  let rec scan (i normal uniform : Val Int32) : Prog grade Bool := do
    if i >= length then return Oria.Bool.lit true
    else
      Task.checkpoint
      let code ← lookup.call s i
      if code < 0 then return ← failAt job 1 (offset + i)
      let forced ← code % 64
      let info ← code / 64
      let width ← info % 64
      let flags ← info / 64
      let letter ← flags % 32
      let kind ← flags / 32
      Nbt.append s (Scratch.Nbt.metrics.then Metrics.Nbt.normal) (.i32 (normal + width))
      Nbt.append s (Scratch.Nbt.metrics.then Metrics.Nbt.uniform) (.i32 (uniform + forced))
      Nbt.append s (Scratch.Nbt.metrics.then Metrics.Nbt.kinds) (.i32 kind)
      Nbt.append s (Scratch.Nbt.metrics.then Metrics.Nbt.letters) (.i32 letter)
      scan (i + 1) (normal + width) (uniform + forced)
  scan 0 0 0

-- Language changes need new pattern weights, but the glyph measurements and
-- alphabet indices are independent of the selected dictionary.
@[mcfunction]
private def restore (s : Val (Nbt.Ref Scratch)) (page n : Val Int32) := show Prog _ Unit from do
  let src := metricsPath.at (.dynamic page)
  let column := fun (field : Nbt.Field Metrics (Array Int32)) (i : Val Int32) =>
    Data.get cache (some ((src.field field.key.text).at (.dynamic i)))
  Task.forRange 0 n fun i => do
    let normal ← column Metrics.Nbt.normal.focus (i+1)
    let uniform ← column Metrics.Nbt.uniform.focus (i+1)
    let kind ← column Metrics.Nbt.kinds.focus i
    let letter ← column Metrics.Nbt.letters.focus i
    Nbt.append s (Scratch.Nbt.metrics.then Metrics.Nbt.normal) (.i32 normal)
    Nbt.append s (Scratch.Nbt.metrics.then Metrics.Nbt.uniform) (.i32 uniform)
    Nbt.append s (Scratch.Nbt.metrics.then Metrics.Nbt.kinds) (.i32 kind)
    Nbt.append s (Scratch.Nbt.metrics.then Metrics.Nbt.letters) (.i32 letter)

-- before: 0 = joined, 1 = interword glue, 2 = East Asian joint.
-- ending: 1 = discretionary, 2 = an already printed hyphen.
@[mcfunction]
private def emitBox (job : Val (Nbt.Ref Job)) (s : Val (Nbt.Ref Scratch))
    (words : Val (Nbt.Ref (Array Int32))) (letters first stop before ending offset : Val Int32) :
    Prog IR.Nbt.copyGrade Bool := do
  let index ← Nbt.length job Job.Nbt.boxes
  if index >= I32.lit (Int32.ofNat maxBoxes) then return ← failAt job 2 (offset + first)
  if ending == 1 then Nbt.append job Job.Nbt.boxes (.literal hyphen)
  else Nbt.append job Job.Nbt.boxes (.literal {spans := #[{}]})
  let b := Job.Nbt.boxes.at index
  let n ← s.metrics.normal[stop]
  let n0 ← s.metrics.normal[first]
  let u ← s.metrics.uniform[stop]
  let u0 ← s.metrics.uniform[first]
  let pairs := I32.max (I32.lit 0) (letters - 1)
  -- Plain glue, suffixes and penalties are fixed by this tokenizer. Check
  -- the variable widths once, before packing. Defer the first bad box until
  -- after tokenization to preserve the priority of source errors.
  if n - n0 > 512 || u - u0 > 512 || pairs > 512 then
    let invalid ← job.failedAt
    if invalid < 0 then (Nbt.set job Job.Nbt.failedAt (.i32 index)).ignore
    Nbt.append words .root (.i32 0)
  else Nbt.append words .root (.i32 (Fragment.pack (n-n0) (u-u0) pairs before ending))
  (Nbt.set job (b.then Box.Nbt.normal2) (.i32 (n-n0))).ignore
  (Nbt.set job (b.then Box.Nbt.uniform2) (.i32 (u-u0))).ignore
  (Nbt.sliceString job ((b.then (Box.Nbt.spans.at 0)).then Span.Nbt.text)
    s Scratch.Nbt.page (.between first stop)).ignore
  if before == 1 then
    (Nbt.set job (b.then Box.Nbt.gap) (.i32 4)).ignore
    (Nbt.set job (b.then Box.Nbt.stretch) (.i32 5)).ignore
    (Nbt.set job (b.then Box.Nbt.shrink) (.i32 2)).ignore
  else if before == 2 then (Nbt.set job (b.then Box.Nbt.stretch) (.i32 1)).ignore
  if ending == 2 then
    (Nbt.set job (b.then Box.Nbt.penalty) (.i32 25)).ignore
    (Nbt.set job (b.then Box.Nbt.flagged) (.i32 1)).ignore
  (Nbt.set s Scratch.Nbt.ink (.i32 1)).ignore
  return Oria.Bool.lit true

@[mcfunction]
private def endParagraph (job : Val (Nbt.Ref Job)) (words : Val (Nbt.Ref (Array Int32)))
    (offset : Val Int32) : Prog IR.Nbt.copyGrade Bool := do
  let n ← Nbt.length job Job.Nbt.boxes
  let previous ← (do
    if n == 0 then return (1 : Val Int32) else Nbt.readI32 job ((Job.Nbt.boxes.at (n-1)).then Box.Nbt.paragraphEnd)
    : Prog IR.Nbt.readGrade Int32)
  if previous != 0 then
    if n >= I32.lit (Int32.ofNat maxBoxes) then return ← failAt job 2 offset
    Nbt.append words .root (.i32 (I32.lit Fragment.hard))
    Nbt.append job Job.Nbt.boxes (.literal {spans := #[{}], paragraphEnd := 1, penalty := -10000})
  else
    let b := Job.Nbt.boxes.at (n-1)
    Fragment.setEnding words (I32.lit Fragment.hard)
    (Nbt.set job (b.then Box.Nbt.paragraphEnd) (.i32 1)).ignore
    (Nbt.set job (b.then Box.Nbt.flagged) (.i32 0)).ignore
    (Nbt.set job (b.then Box.Nbt.penalty) (.i32 (-10000))).ignore
  return Oria.Bool.lit true

@[mcfunction]
private def tokenize (job : Val (Nbt.Ref Job)) (s : Val (Nbt.Ref Scratch))
    (map : Val (Nbt.Ref Hyphenation.Breaks)) (words : Val (Nbt.Ref (Array Int32)))
    (n offset initialGlue : Val Int32) : Prog grade Bool := do
  -- Only the initial alphabetic run of a fragment is trackable. Once a
  -- punctuation mark or other non-letter occurs, freeze the prefix length.
  let rec scan (i start before prior letters : Val Int32) : Prog grade Bool := do
    if i >= n then
      if start < 0 then return Oria.Bool.lit true
      else emitBox.call job s words letters start n before 0 offset
    else
      Task.checkpoint
      let kind ← s.metrics.kinds[i]
      let letter ← s.metrics.letters[i]
      let initial ← (do
        if letter == 0 then return (0 : Val Int32) else return 1 : Prog .pure Int32)
      if kind == 6 || kind == 7 || kind == 8 then
        if start >= 0 then
          let ok ← emitBox.call job s words letters start i before 0 offset
          if !ok then return Oria.Bool.lit false
        if kind == 7 || kind == 8 then
          if !(kind == 7 && prior == 8) then
            Task.checkpoint
            let ok ← endParagraph.call job words (offset+i)
            if !ok then return Oria.Bool.lit false
          scan (i+1) (-1) 0 kind 0
        else if start >= 0 then scan (i+1) (-1) 1 kind 0
        else scan (i+1) (-1) before kind 0
      else if kind == 9 then
        if start < 0 then scan (i+1) (-1) before kind 0
        else
          let suffix ← (do
            if i+1 < n then
              let next ← s.metrics.kinds[i+1]
              if next < 6 then return (1 : Val Int32) else return 0
            else return 0 : Prog IR.Nbt.readGrade Int32)
          let ok ← emitBox.call job s words letters start i before suffix offset
          if !ok then return Oria.Bool.lit false
          scan (i+1) (-1) 0 kind 0
      else if start < 0 then scan (i+1) i before kind initial
      else
        let weight ← map.weights[i]
        let odd ← weight % 2
        let east := (prior >= 1 && prior <= 3) || (kind >= 1 && kind <= 3)
        let joint := east && prior != 2 && prior != 4 && kind != 3 && kind != 5
        if odd != 0 || joint || prior == 10 then
          let ending ← (do
            if prior == 10 then return (2 : Val Int32)
            else if odd != 0 then return (1 : Val Int32) else return 0 : Prog .pure Int32)
          let ok ← emitBox.call job s words letters start i before ending offset
          if !ok then return Oria.Bool.lit false
          let glue ← (do if joint then return (2 : Val Int32) else return 0 : Prog .pure Int32)
          scan (i+1) i glue kind initial
        else if start + letters == i then scan (i+1) start before kind (letters + initial)
        else scan (i+1) start before kind letters
  scan 0 (-1) initialGlue 0 0

-- A writable book's physical page can end in the middle of a paragraph. Join
-- pages at a word space or a CJK joint, respecting punctuation on either side.
@[mcfunction]
private def pageGlue (job : Val (Nbt.Ref Job)) (words : Val (Nbt.Ref (Array Int32)))
    (prior first : Val Int32) : Prog IR.Nbt.copyGrade Int32 := do
  let count ← Nbt.length job Job.Nbt.boxes
  if count == 0 || prior < 0 || first < 0 || prior == 7 || prior == 8 || first == 7 || first == 8 then
    return 0
  let last := Job.Nbt.boxes.at (count-1)
  let hard ← Nbt.readI32 job (last.then Box.Nbt.paragraphEnd)
  if hard != 0 then return 0
  if prior == 6 || first == 6 then return 1
  if prior == 2 || prior == 4 || first == 3 || first == 5 then
    Fragment.setEnding words (I32.lit Fragment.forbidden)
    (Nbt.set job (last.then Box.Nbt.penalty) (.i32 10000)).ignore
    return 0
  if (prior >= 1 && prior <= 3) || (first >= 1 && first <= 3) then return 2
  return 1

/-- Turn the frozen string pages into boxes on the game server. All user text is copied by
native substring operations. The font matcher takes a native compound snapshot, as in RsaLab. -/
@[mcfunction]
private def build (job : Val (Nbt.Ref Job)) (reuse : Val Bool) : Prog grade Bool := do
  (Nbt.clear job Job.Nbt.boxes).ignore
  (Nbt.set job Job.Nbt.failedAt (.i32 (-1))).ignore
  let count ← Nbt.length job Job.Nbt.sourcePages
  let language ← job.hyphenation
  let words ← Nbt.alloc (#[] : Array Int32)
  let columns ← Nbt.alloc (#[] : Array Metrics)
  let rec page (i offset ink prior : Val Int32) : Prog grade Bool := do
    if i >= count then
      if ink == 0 then failAt job 3 0 else return Oria.Bool.lit true
    else
      Task.checkpoint
      let s ← Nbt.alloc ({} : Scratch)
      let breaks ← Nbt.alloc ({} : Hyphenation.Breaks)
      let source := Job.Nbt.sourcePages.at i
      (Nbt.sliceString s Scratch.Nbt.page job source .all).ignore
      let changed ← (Nbt.copy job source s Scratch.Nbt.page).isSuccess
      if changed then return ← failAt job 3 offset
      let n ← Nbt.stringLength s Scratch.Nbt.page
      if n > 4096 - offset then return ← failAt job 4 4096
      if reuse then restore.call s i n
      else
        let ok ← measure.call job s n offset
        if !ok then return Oria.Bool.lit false
        Nbt.appendFrom columns .root s Scratch.Nbt.metrics
      if n > 0 then
        Nbt.copy breaks Hyphenation.Breaks.Nbt.letters s (Scratch.Nbt.metrics.then Metrics.Nbt.letters)
        Nbt.appendReplicate breaks Hyphenation.Breaks.Nbt.weights n (0 : Int32)
      Hyphenation.mark.call breaks language
      let first ← (do
        if n > 0 then Nbt.readI32 s (Scratch.Nbt.metrics.then (Metrics.Nbt.kinds.at 0))
        else return (-1 : Val Int32) : Prog IR.Nbt.readGrade Int32)
      let initialGlue ← (do
        if i == 0 then return (0 : Val Int32) else pageGlue.call job words prior first : Prog IR.Nbt.copyGrade Int32)
      let donePage ← tokenize.call job s breaks words n offset initialGlue
      if !donePage then return Oria.Bool.lit false
      let seen ← s.ink
      let tail ← (do
        if n > 0 then Nbt.readI32 s (Scratch.Nbt.metrics.then (Metrics.Nbt.kinds.at (n-1)))
        else return prior : Prog IR.Nbt.readGrade Int32)
      page (i+1) (offset+n+1) (ink+seen) tail
  let valid ← page 0 0 0 (-1)
  if valid then
    let invalid ← job.failedAt
    if invalid >= 0 then return Oria.Bool.lit false
    -- A new dictionary can change the fragment boundaries without changing
    -- the page metrics. Revoke the old stamp before replacing either vector.
    (Data.remove cache revisionPath).ignore
    if !reuse then (Nbt.store columns .root cache metricsPath).ignore
    (Nbt.store words .root cache Fragment.path).ignore
  return valid

@[mcfunction]
public def prepare (job : Val (Nbt.Ref Job)) : Prog grade Bool :=
  build.call job (Oria.Bool.lit false)

@[mcfunction]
public def rehyphenate (job : Val (Nbt.Ref Job)) : Prog grade Bool :=
  (build.call job (Oria.Bool.lit true)).orElse (prepare.call job)

-- A style boundary inside a word introduces no new break. A whitespace
-- run contributes just one ordinary gap, even when two runs meet there.
@[mcfunction]
public def runGlue (job : Val (Nbt.Ref Job)) (prior first : Val Int32) :
    Prog IR.Nbt.copyGrade Int32 := do
  let count ← Nbt.length job Job.Nbt.boxes
  if count == 0 then return 0
  if prior == 6 || first == 6 then return 1
  if prior == 10 then return 0
  let east := (prior >= 1 && prior <= 3) || (first >= 1 && first <= 3)
  if east && prior != 2 && prior != 4 && first != 3 && first != 5 then return 2
  (Nbt.set job ((Job.Nbt.boxes.at (count-1)).then Box.Nbt.penalty) (.i32 10000)).ignore
  return 0

-- The supported Latin glyphs use a full pixel for bitmap bold, all
-- ideographs and Unifont use half. Spaces are normalized separately.
#guard FontMetrics.repertoire.toList.all fun c =>
  match FontMetrics.glyph c with
  | some (n, b, u, f) => c == ' ' || (f == 1 && b == if n == 18 && u == 18 then 1 else 2)
  | none => false

-- Prefix advances must be changed before slicing at dictionary breaks.
-- Face 0 follows the client, 1 pins Unifont and 2 pins the normal face.
@[mcfunction]
private def styleMetrics (s : Val (Nbt.Ref Scratch)) (size face bold : Val Int32) : Prog grade Unit := do
  let rec loop (i oldN oldU inc : Val Int32) : Prog grade Unit := do
    if i >= size then return Val.unit
    else
      Task.checkpoint
      let kind ← s.metrics.kinds[i]
      if kind == 7 || kind == 8 then Prog.fail
      let n ← s.metrics.normal[i+1]
      let u ← s.metrics.uniform[i+1]
      let step ← (do
        if n - oldN == 18 && u - oldU == 18 then return bold
        else return (bold * 2) : Prog .pure Int32)
      let a := n + inc + step
      let b := u + (i+1) * bold
      let left ← (do if face == 1 then return b else return a : Prog .pure Int32)
      let right ← (do if face == 2 then return a else return b : Prog .pure Int32)
      (Nbt.set s (Scratch.Nbt.metrics.then (Metrics.Nbt.normal.at (i+1))) (.i32 left)).ignore
      (Nbt.set s (Scratch.Nbt.metrics.then (Metrics.Nbt.uniform.at (i+1))) (.i32 right)).ignore
      loop (i+1) n u (inc + step)
  loop 0 0 0 0

/-- Reuse the plain glyph matcher, pattern trie and tokenizer for an
authored text run. Preserve its native style on every fragment and suffix. -/
@[mcfunction]
public def appendRun (job : Val (Nbt.Ref Job)) (runs : Val (Nbt.Ref (Array Span)))
    (prior face bold offset : Val Int32) : Prog grade Int32 := do
  let s ← Nbt.alloc ({} : Scratch)
  let input := (Nbt.Access.root.at (I32.lit 0)).then Span.Nbt.text
  (Nbt.sliceString s Scratch.Nbt.page runs input .all).ignore
  let changed ← (Nbt.copy runs input s Scratch.Nbt.page).isSuccess
  if changed then Prog.fail
  let size ← Nbt.stringLength s Scratch.Nbt.page
  if size == 0 then return prior
  let valid ← measure.call job s size offset
  if !valid then return (-1)
  styleMetrics.call s size face bold
  let breaks ← Nbt.alloc ({} : Hyphenation.Breaks)
  Nbt.copy breaks Hyphenation.Breaks.Nbt.letters s (Scratch.Nbt.metrics.then Metrics.Nbt.letters)
  Nbt.appendReplicate breaks Hyphenation.Breaks.Nbt.weights size (0 : Int32)
  let language ← job.hyphenation
  Hyphenation.mark.call breaks language
  let first ← s.metrics.kinds[0]
  let before ← runGlue.call job prior first
  let start ← Nbt.length job Job.Nbt.boxes
  let scratch ← Nbt.alloc (#[] : Array Int32)
  let ok ← tokenize.call job s breaks scratch size offset before
  if !ok then return (-1)
  let count ← Nbt.length job Job.Nbt.boxes
  Task.forRange start count fun i => do
    let box := Job.Nbt.boxes.at i
    let body := box.then (Box.Nbt.spans.at 0)
    let text ← Nbt.snapshot job (body.then Span.Nbt.text)
    (Nbt.copy job body runs (Nbt.Access.root.at 0)).ignore
    (Nbt.set job (body.then Span.Nbt.text) (.snapshot text)).ignore
    let flag ← job.boxes[i].flagged
    let suffix ← Nbt.length job (box.then Box.Nbt.suffix)
    if flag != 0 && suffix != 0 then
      let ending := box.then (Box.Nbt.suffix.at 0)
      (Nbt.copy job ending runs (Nbt.Access.root.at 0)).ignore
      (Nbt.set job (ending.then Span.Nbt.text) (.literal "-")).ignore
      let n := I32.lit hyphen.suffixNormal2 + 2 * bold
      let u := I32.lit hyphen.suffixUniform2 + bold
      let left ← (do if face == 1 then return u else return n : Prog .pure Int32)
      let right ← (do if face == 2 then return n else return u : Prog .pure Int32)
      (Nbt.set job (box.then Box.Nbt.suffixNormal2) (.i32 left)).ignore
      (Nbt.set job (box.then Box.Nbt.suffixUniform2) (.i32 right)).ignore
  let tail ← s.metrics.kinds[size-1]
  return tail

public def register : Datapack.Builder Unit := do
  Datapack.global text
  Datapack.global pages
  Datapack.global glyphs
  Datapack.global hanGroups
  Hyphenation.register

end Typesetting.Plain
