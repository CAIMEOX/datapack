module

public import Typesetting.Fitness
public import Typesetting.Model
public import Oria.Verification

namespace Typesetting.Verification.Fitness

open Oria Oria.Verification Typesetting.Fitness

-- One group is the four consecutive cells at a fixed break and shape phase.
-- Its line measurements, discretionary suffix and flag cost are independent of
-- the incoming class. The class is the low-order index in the original table.
public abbrev limit : Int := unreachable.toInt
public abbrev jump : Int := jumpCost.toInt
public abbrev bound : Int := (maxBoxes : Int) * 2017009

public abbrev lineCost (r : Int) : Int := Int.ofNat ((10 + r.natAbs ^ 3 / 10000) ^ 2)

/-- For a fixed endpoint and measure, removing ink, glue and letter pairs
cannot rescue a short candidate. The advances already include the same
conditional suffix, even if the wider face changes. -/
public theorem stays_short (n u stretch joints n' u' stretch' joints' width2 : Int)
    (inkN : n' ≤ n) (inkU : u' ≤ u) (glue : stretch' ≤ stretch) (pairs : joints' ≤ joints)
    (short : width2 - max n u - 2 * stretch > max joints 1) :
    width2 - max n' u' - 2 * stretch' > max joints' 1 := by
  omega

@[expose] public def excess (x joints : Int) : Int := min (2 * x + 100 - min x joints) 215

/-- Once both faces exhaust their stretch, their fitness class is 3.
The cheaper face's cost bounds the joint charge from below. The extra
charge is exactly the truncated difference, even when either ratio caps. -/
public theorem loose_bound (x y joints : Int) (over : 1 < x) (order : x ≤ y) :
    let a := excess x joints
    let b := excess y joints
    let charge := (7 * lineCost a + lineCost b) / 8
    100 < a ∧ a ≤ b ∧ b ≤ 215 ∧ lineCost a ≤ charge ∧
      charge = lineCost a + (lineCost b - lineCost a) / 8 := by
  have ratios : 100 < excess x joints ∧ excess x joints ≤ excess y joints ∧
      excess y joints ≤ 215 := by unfold excess; omega
  have abs : (excess x joints).natAbs ≤ (excess y joints).natAbs := by omega
  have bad : (excess x joints).natAbs ^ 3 / 10000 ≤ (excess y joints).natAbs ^ 3 / 10000 :=
    Nat.div_le_div_right (Nat.pow_le_pow_left abs 3)
  have mono : lineCost (excess x joints) ≤ lineCost (excess y joints) :=
    Int.ofNat_le.mpr (Nat.pow_le_pow_left (Nat.add_le_add_left bad 10) 2)
  dsimp only
  omega

private theorem line_bound (r : Int) (ratio : r.natAbs ≤ 215) : 0 ≤ lineCost r ∧ lineCost r ≤ 1006009 := by
  have bad : r.natAbs ^ 3 / 10000 ≤ 993 := by
    have cube := Nat.pow_le_pow_left ratio 3
    omega
  have line := Nat.pow_le_pow_left (Nat.add_le_add_left bad 10) 2
  exact ⟨Int.natCast_nonneg _, Int.ofNat_le.mpr line⟩

/-- The narrower face contributes one eighth of the joint demerits.
A pinned face uses the same ratio twice, leaving the original charge unchanged. -/
public theorem edge_bound (r other p adjacency flags : Int)
    (ratio : r.natAbs ≤ 215) (second : other.natAbs ≤ 215)
    (penalty : p.natAbs ≤ 1000) (adj : 0 ≤ adjacency ∧ adjacency ≤ jump)
    (flag : 0 ≤ flags ∧ flags ≤ consecutiveCost.toInt) :
    let line := (7 * lineCost r + lineCost other) / 8
    let signed := if p < 0 then -(p * p) else p * p
    (line + signed + adjacency + flags).natAbs ≤ 2017009 := by
  have a := line_bound r ratio
  have b := line_bound other second
  have square := Nat.mul_le_mul penalty penalty
  have sq : (p * p).natAbs ≤ 1000000 := by rw [Int.natAbs_mul]; exact square
  have fee : jump = 1000 := by decide
  have pair : consecutiveCost.toInt = 10000 := by decide
  dsimp only
  split <;> omega

/-- Every reachable path fits the cost interval required by the packed comparison. -/
public theorem path_bound (charges : List Int) (length : charges.length ≤ maxBoxes)
    (edges : ∀ c ∈ charges, c.natAbs ≤ 2017009) : -bound ≤ charges.sum ∧ charges.sum ≤ bound := by
  have h : charges.sum.natAbs ≤ charges.length * 2017009 := by
    clear length
    induction charges with
    | nil => simp
    | cons c cs ih =>
      rw [List.sum_cons, List.length_cons]
      have head := edges c (by simp)
      have tail := ih (fun x member => edges x (by simp [member]))
      have := Int.natAbs_add_le c cs.sum
      omega
  unfold bound
  omega

public structure Group where
  base : Nat
  cost : Fin 4 → Int
  valid : ∀ f, cost f = limit ∨ (-bound ≤ cost f ∧ cost f ≤ bound)

public structure Edge where
  fitness : Fin 4
  charge : Int
  delta : Int

public structure Cell where
  cost : Int
  previous : Nat
  delta : Int

@[expose] public def surcharge (g : Group) : Int := if g.base = 0 then 0 else jump

@[expose] public def price (g : Group) (k f : Fin 4) : Int :=
  g.cost f + if f.val + 1 < k.val ∨ k.val + 1 < f.val then surcharge g else 0

@[expose] public def key (g : Group) (k f : Fin 4) : Int := 4 * price g k f + f.val

@[expose] public def minimum (g : Group) (k : Fin 4) : Int :=
  min (min (key g k 0) (key g k 1)) (min (key g k 2) (key g k 3))

private theorem bounds (g : Group) (k f : Fin 4) :
    -517000000 ≤ price g k f ∧ price g k f ≤ 520001000 ∧
    (price g k f < limit ↔ g.cost f < limit) := by
  have h := g.valid f
  have inf : limit = 520000000 := by decide
  have penalty : jump = 1000 := by decide
  have size : bound = 516354304 := by decide
  unfold price surcharge
  split
  · split <;> omega
  · omega

private theorem key_bounds (g : Group) (k f : Fin 4) :
    -2 ^ 31 ≤ key g k f ∧ key g k f < 2 ^ 31 := by
  have h := bounds g k f
  unfold key
  omega

private theorem minimum_bounds (g : Group) (k : Fin 4) :
    -2 ^ 31 ≤ minimum g k ∧ minimum g k < 2 ^ 31 := by
  have a := key_bounds g k 0
  have b := key_bounds g k 1
  have c := key_bounds g k 2
  have d := key_bounds g k 3
  unfold minimum
  omega

-- Model the four strict relaxations, including an earlier tied destination.
@[expose] public def visit (g : Group) (edge : Edge) (old : Cell) (f : Fin 4) : Cell :=
  let total := price g edge.fitness f + edge.charge
  if g.cost f < limit ∧ total < old.cost then ⟨total, g.base + f.val, edge.delta⟩ else old

@[expose] public def relax (base : Nat) (edge : Edge) (old : Cell) (word : Int) : Cell :=
  let total := word / 4 + edge.charge
  if word / 4 < limit ∧ total < old.cost then ⟨total, base + (word % 4).toNat, edge.delta⟩ else old

private theorem visit_key (g : Group) (e : Edge) (old : Cell) (f : Fin 4) :
    visit g e old f = relax g.base e old (key g e.fitness f) := by
  have div : key g e.fitness f / 4 = price g e.fitness f := by unfold key; omega
  have rem : key g e.fitness f % 4 = f.val := by unfold key; omega
  simp only [visit, relax, div, rem, Int.toNat_natCast, (bounds g e.fitness f).2.2]

-- At equal demerits the earlier source wins, including for negative demerits.
private theorem fuse (base : Nat) (e : Edge) (old : Cell) (a b : Int)
    (ordered : a % 4 < b % 4) :
    relax base e (relax base e old a) b = relax base e old (min a b) := by
  by_cases win : a / 4 < limit ∧ a / 4 + e.charge < old.cost
  · have left : relax base e old a = ⟨a / 4 + e.charge, base + (a % 4).toNat, e.delta⟩ :=
      ite_eq_left win
    by_cases h : a ≤ b
    · rw [Int.min_eq_left h, left]
      simp only [relax]
      exact ite_eq_right (by omega)
    · rw [Int.min_eq_right (by omega), left]
      simp only [relax]
      rw [ite_eq_left (by omega), ite_eq_left (by omega)]
  · have left : relax base e old a = old := ite_eq_right win
    rw [left]
    by_cases h : a ≤ b
    · rw [Int.min_eq_left h, left]
      exact ite_eq_right (by omega)
    · rw [Int.min_eq_right (by omega)]

/-- The merged transition gives the same cost, absolute predecessor and glue
adjustment as visiting the four reachable sources in table order. This includes
the initial group, an entirely unreachable group and a tied incumbent. -/
public theorem merge_eq (g : Group) (e : Edge) (old : Cell) :
    relax g.base e old (minimum g e.fitness) =
      [0, 1, 2, 3].foldl (visit g e) old := by
  simp only [List.foldl_cons, List.foldl_nil, visit_key, minimum]
  rw [fuse g.base e old (key g e.fitness 0) (key g e.fitness 1) (by unfold key; omega)]
  rw [fuse g.base e _ (key g e.fitness 2) (key g e.fitness 3) (by unfold key; omega)]
  apply Eq.symm
  apply fuse
  simp only [Int.min_def]
  split <;> split <;> unfold key <;> omega

-- The old table used 10^9 for an unreachable cell. Under the solver bounds,
-- every live price plus the remaining edge charge beats either encoding.
public theorem sentinel (g : Group) (e : Edge) (f : Fin 4) (live : g.cost f < limit)
    (charge : e.charge.natAbs ≤ 2017009) :
    let total := price g e.fitness f + e.charge
    (-2 ^ 31 ≤ total) ∧ total < limit ∧ limit < 1000000000 ∧ total < 2 ^ 31 := by
  have h := g.valid f
  have inf : limit = 520000000 := by decide
  have fee : jump = 1000 := by decide
  have size : bound = 516354304 := by decide
  dsimp only [price, surcharge]
  split
  · split <;> omega
  · omega

private theorem observed_adjusted {σ : Type} (ctx : Context σ) (g : Group) (k f : Fin 4)
    (raw extra : Val Int32) (cost : observe ctx raw = some (.i32 (.ofInt (g.cost f))))
    (fee : observe ctx extra = some (.i32 (.ofInt (4 * surcharge g)))) :
    observe ctx (adjusted f k (pack raw f) extra) = some (.i32 (.ofInt (key g k f))) := by
  have packed : observe ctx (pack raw f) = some (.i32 (.ofInt (4 * g.cost f + f.val))) := by
    unfold pack
    rw [observe_add, observe_mul, cost, observe_i32, observe_i32, Int.mul_comm,
      Int32.ofInt_add, Int32.ofInt_mul, Int32.ofInt_eq_ofNat]
    rfl
  unfold adjusted key price
  split
  · rw [observe_add, packed, fee, show 4 * (g.cost f + surcharge g) + f.val =
        4 * g.cost f + f.val + 4 * surcharge g by omega,
        Int32.ofInt_add (4 * g.cost f + f.val) (4 * surcharge g)]
    rfl
  · rw [Int.add_zero, packed]

private theorem observed_min {σ : Type} {ctx : Context σ}
    {a b : Val Int32} {x y : Int} (hx : -2 ^ 31 ≤ x ∧ x < 2 ^ 31) (hy : -2 ^ 31 ≤ y ∧ y < 2 ^ 31)
    (left : observe ctx a = some (.i32 (.ofInt x))) (right : observe ctx b = some (.i32 (.ofInt y))) :
    observe ctx (I32.min a b) = some (.i32 (.ofInt (min x y))) := by
  rw [observe_min, left, right]
  change some (Value.i32 (min (Int32.ofInt x) (Int32.ofInt y))) = _
  simp only [Int32.min_def, Int32.le_iff_toInt_le, Int32.toInt_ofInt_of_le hx.1 hx.2,
    Int32.toInt_ofInt_of_le hy.1 hy.2, Int.min_def]
  split <;> rfl

/-- Interpretation of the actual Oria expression shared by the four staged
columns. Every signed comparison is in range, including unreachable cells. -/
public theorem observe_best {σ : Type} (ctx : Context σ) (g : Group) (k : Fin 4)
    (raw : Fin 4 → Val Int32) (extra : Val Int32)
    (cost : ∀ f, observe ctx (raw f) = some (.i32 (.ofInt (g.cost f))))
    (fee : observe ctx extra = some (.i32 (.ofInt (4 * surcharge g)))) :
    observe ctx (best k (pack (raw 0) 0) (pack (raw 1) 1) (pack (raw 2) 2) (pack (raw 3) 3) extra) =
      some (.i32 (.ofInt (minimum g k))) := by
  have pair (a b : Fin 4) := observed_min (key_bounds g k a) (key_bounds g k b)
    (observed_adjusted ctx g k a (raw a) extra (cost a) fee)
    (observed_adjusted ctx g k b (raw b) extra (cost b) fee)
  have range (a b : Fin 4) :
      -2 ^ 31 ≤ min (key g k a) (key g k b) ∧ min (key g k a) (key g k b) < 2 ^ 31 := by
    have := key_bounds g k a
    have := key_bounds g k b
    omega
  exact observed_min (range 0 1) (range 2 3) (pair 0 1) (pair 2 3)

/-- Scoreboard division and remainder decode the winning price and source class,
including when an encouraged break makes the accumulated price negative. -/
public theorem decode (g : Group) (k : Fin 4) :
    let x := minimum g k
    I32.divide (.ofInt x) 4 = some (.ofInt (x / 4)) ∧
    I32.modulo (.ofInt x) 4 = some (.ofInt (x % 4)) := by
  have h := minimum_bounds g k
  dsimp only
  rw [I32.divide_pos _ _ (by decide), I32.modulo_pos _ _ (by decide),
    Int32.toInt_ofInt_of_le h.1 h.2]
  exact ⟨rfl, rfl⟩

-- The loop tests reachability once before entering the shared scan.
@[expose] public def cheapest (g : Group) : Int :=
  min (min (g.cost 0) (g.cost 1)) (min (g.cost 2) (g.cost 3))

private theorem reachable (g : Group) (k : Fin 4) :
    cheapest g < limit ↔ minimum g k / 4 < limit := by
  have a := (bounds g k 0).2.2
  have b := (bounds g k 1).2.2
  have c := (bounds g k 2).2.2
  have d := (bounds g k 3).2.2
  unfold cheapest minimum key
  omega

/-- Starting at the observed input words, the emitted minimum and native
division/remainder choose exactly the cell produced by the original source loop. -/
public theorem observed_transition {σ : Type} (ctx : Context σ) (g : Group) (e : Edge) (old : Cell)
    (raw : Fin 4 → Val Int32) (extra : Val Int32)
    (cost : ∀ f, observe ctx (raw f) = some (.i32 (.ofInt (g.cost f))))
    (fee : observe ctx extra = some (.i32 (.ofInt (4 * surcharge g)))) :
    ∃ w q f : Int32,
      observe ctx (best e.fitness (pack (raw 0) 0) (pack (raw 1) 1)
        (pack (raw 2) 2) (pack (raw 3) 3) extra) = some (.i32 w) ∧
      I32.divide w 4 = some q ∧ I32.modulo w 4 = some f ∧
      (if cheapest g < limit ∧ q.toInt + e.charge < old.cost then
        Cell.mk (q.toInt + e.charge) (g.base + f.toInt.toNat) e.delta else old) =
        [0, 1, 2, 3].foldl (visit g e) old := by
  have range := minimum_bounds g e.fitness
  obtain ⟨div, rem⟩ := decode g e.fitness
  refine ⟨_, _, _, observe_best ctx g e.fitness raw extra cost fee, div, rem, ?_⟩
  rw [Int32.toInt_ofInt_of_le (by omega) (by omega), Int32.toInt_ofInt_of_le (by omega) (by omega)]
  simp only [reachable g e.fitness, ← merge_eq, relax]

/-- A shared scan only visits live groups. An equal cost retains the old cell. -/
@[expose] public def merged (g : Group) (e : Edge) (old : Cell) : Cell :=
  let word := minimum g e.fitness
  let total := word / 4 + e.charge
  if cheapest g < limit ∧ total < old.cost then ⟨total, g.base + (word % 4).toNat, e.delta⟩ else old

/-- A destination has at most one candidate from a particular line start and
shape phase. A missing edge covers both infeasible and forbidden breaks. The
next group reads the updated table, so the conclusion includes backpointers. -/
public structure Scan where
  read : (Nat → Cell) → Group
  candidate : Nat → Option Edge

@[expose] public def forward (update : Group → Edge → Cell → Cell)
    (initial : Nat → Cell) (scans : List Scan) : Nat → Cell :=
  scans.foldl (fun table scan dest =>
    match scan.candidate dest with
    | none => table dest
    | some e => update (scan.read table) e (table dest)) initial

/-- For any sequence of bounded groups, both passes produce identical tables,
including costs, chosen predecessor indices and signed spacing adjustments. -/
public theorem forward_eq (initial : Nat → Cell) (scans : List Scan) :
    forward merged initial scans =
    forward (fun g e old => [0, 1, 2, 3].foldl (visit g e) old) initial scans := by
  have update : merged = fun g e old => [0, 1, 2, 3].foldl (visit g e) old := by
    funext g e old
    rw [← merge_eq]
    simp only [merged, relax, reachable g e.fitness]
  rw [update]

end Typesetting.Verification.Fitness
