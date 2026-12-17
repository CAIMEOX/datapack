module

public import Spider.Locomotion
public import Spider.TrainingView
public meta import Spider.Locomotion
public meta import Spider.TrainingView

/-!
A mirrored (1+2) evolution strategy for a saved spider. A full covariance
matrix for 107 parameters would cost 11,449 scalar slots. Oria has scalar
float providers and native random sequences but no trajectory optimizer.
Each generation here retains the parent, one perturbation and the best trial.
The actor and contact integrator are shared with the visible walker. Only
the training floor is synthetic. The optional preview solves joints after
stepping the contact model. Its output never enters the network or fitness.
-/

namespace Spider.Evolution

open Oria Oria.Std Oria.Std.Command.Arg Oria.Datapack Spider.Math
open Oria.NumberProvider (Number)
set_option maxHeartbeats 9000000
set_option maxRecDepth 8000

@[expose] public def data : Nbt.Query := .key "data"
@[expose] public def brain := data.field "brain"
@[expose] public def study := data.field "study"
private def localKey (name : String) : Nbt.Query := (Nbt.Path.key "search").field name
private def value (name : String) := Data.get state (some (localKey name))
private def write (name : String) (n : Val Int32) :=
  (Data.modify state (localKey name) .set (.value (.hole .i32 n))).ignore

public def preset (trained : Bool) : Nbt.Value .compound :=
  nbt% {w: $(Policy.checkpoint trained), rounds: 0, source: $(if trained then "flat73" else "seed73")}

private def origin (name : String) : F :=
  Number.storage stateId (((Nbt.Path.key "search").field "origin").field name)
private def stand : Formulas := [("starty", 1.1 * origin "scale")]

-- Fresh search starts at rest. Adaptation starts each candidate from exactly
-- the same live pose, contact state, clocks and momentum, including damage.
public def start (fresh live : Bool) := show Prog _ Unit from do
  (Data.modify state (.key "search") .set (.ofNbt (nbt% {
    part: 0, trial: 0, rounds: 0, accepted: 0, best: -100000000, noise: {},
    live: $(if live then (1 : Int32) else 0),
    radius: $(if fresh then (0.39 : Float32) else 0.13) }))).ignore
  copy state (localKey "rig") (.entity .self) (data.field "legs")
  if Oria.Bool.lit fresh then
    (Data.modify state (localKey "bestW") .set (.ofNbt (Policy.checkpoint false))).ignore
    (Data.modify state (localKey "origin") .set (.ofNbt (nbt% {
      x:0f, z:0f, vx:0f, vy:0f, vz:0f, ay:0f, yaw:0f, pitch:0f, roll:0f, primed:0f }))).ignore
    for key in ["scale","friction","bare"] do
      copy state ((localKey "origin").field key) (.entity .self) ((data.field "body").field key)
    emit "search" stand "boot"
    copy state ((localKey "origin").field "y") state (localKey "starty")
  else
    copy state (localKey "bestW") (.entity .self) (brain.field "w")
    copy state (localKey "origin") (.entity .self) (data.field "body")
  if Oria.Bool.lit live then
    copy state (.key "count") (.entity .self) (data.field "count")
    TrainingView.spawn.call
  copy (.entity .self) study state (.key "search")

private def search := field "search"

private def adjust : Formulas :=
  let vector (name : String) (key : String) : F :=
    Number.storage stateId (((Nbt.Path.key "search").field name).field key)
  (List.range 107).map fun i =>
    let key := Policy.slot i
    (key, clamp (vector "parent" key + search "sign" * search "radius" * vector "noise" key) (-4) 4)

private def fit : Formulas :=
  let b := field "body"
  [("score", (b "z" - origin "z" - 0.8 * Number.abs (b "x" - origin "x")) / b "scale" - b "cost")]

private def decay : Formulas := [("radius", max 0.045 (search "radius" * 0.96))]

private def direction (k : Nat) := show Prog _ Unit from do
  let dst := (localKey "noise").field (Policy.slot k)
  Execute.forEach [.storeResult (.nbt state dst .float (.decimal 0.0001))] do
    Random.value (.between (-10000) 10000) (some "spider:es")

@[mcfunction] private def perturb := show Prog _ Unit from do
  -- All draws for a direction occur in the same callback. Interleaving
  -- different students leaves their sequence of perturbations unchanged.
  let round ← value "rounds"
  (Random.reset (.one "spider:es")
    (some {value := .dynamic (round + 73), includeWorldSeed := false, includeSequenceId := false})).ignore
  for i in List.range 107 do direction i

private def resetPose := show Prog _ Unit from do
  copy state (.key "body") state (localKey "origin")
  (Data.modify state (.key "body") .merge (.ofNbt (nbt% {cost:0f, control:2f}))).ignore
  copy state (.key "legs") state (localKey "rig")

@[mcfunction] private def beginTrial := show Prog _ Unit from do
  resetPose
  let trial ← value "trial"
  if trial == 0 then copy state (.key "weights") state (localKey "bestW")
  else
    if trial == 1 then
      copy state (localKey "parent") state (localKey "bestW")
      perturb.call
      (Data.modify state (localKey "sign") .set (.ofNbt (nbt% 1f))).ignore
    else (Data.modify state (localKey "sign") .set (.ofNbt (nbt% -1f))).ignore
    emit "weights" adjust "candidate"

private def progress := nbt% {text: "Spider ES  ", color: "aqua", extra: [
  {nbt:"search.rounds",storage:"spider:state"}, {text:" / 48    best ", color:"white"},
  {nbt:"search.fitness",storage:"spider:state"}, {text:"    accepted ",color:"white"},
  {nbt:"search.accepted",storage:"spider:state"}]}

@[mcfunction] private def finish (live : Val Int32) := show Prog _ Unit from do
  emit "search" fit
  let score ← Data.getScaled state (localKey "score") 100000.0
  let trial ← value "trial"
  if trial == 0 then copy state (localKey "initial") state (localKey "score")
  if trial == 0 || score > (← value "best") then
    write "best" score
    copy state (localKey "fitness") state (localKey "score")
    copy state (localKey "bestW") state (.key "weights")
  if live == 1 && trial == 0 then TrainingView.record.call
  write "part" 0
  if trial == 2 then
    let rounds := (← value "rounds") + 1
    write "rounds" rounds
    let old ← value "parentScore"
    if (← value "best") > old then write "accepted" ((← value "accepted")+1)
    if live == 1 then TrainingView.record.call
    emit "search" decay
    (Title.show (.selector (.allPlayers {distance := some (.atMost 32)}))
      (.ofNbt progress) .actionbar).ignore
    if rounds >= 48 then
      copy (.entity .self) (brain.field "w") state (localKey "bestW")
      for key in ["fitness","initial","rounds","accepted"] do
        copy (.entity .self) (brain.field key) state (localKey key)
      (Data.modify (.entity .self) (brain.field "source") .set (.ofNbt "evolved")).ignore
      copy (.entity .self) ((data.field "body").field "primed") state ((localKey "origin").field "primed")
      -- Preserve the live follow/hold/forward selection, including changes
      -- made while the isolated trials were running.
      if live == 1 then TrainingView.clear.call
      (Data.remove (.entity .self) study).ignore
      return Val.unit
  if trial != 1 then
    copy state (localKey "parentScore") state (localKey "best")
    write "trial" 1
  else write "trial" 2
  copy (.entity .self) study state (.key "search")

-- Keep only the two current simulations. Re-running the incumbent with its
-- own clocks costs two steps per frame and avoids copying a tape of matrices
-- through every marker update. Both lanes restart at the same instant.
@[mcfunction] private def preview := show Prog _ Unit from do
  Locomotion.step.call 0
  Locomotion.step.call 0
  emit "search" fit
  Locomotion.pose.call 9400
  IK.beginFrame 0

@[mcfunction] private def reference (part : Val Int32) := show Prog _ Unit from do
  let buffer := localKey "reference"
  if part == 0 then
    resetPose
    copy state (.key "poses") (.entity .self) (data.field "poses")
  else
    for name in ["body","legs","poses"] do
      copy state (.key name) state (buffer.field name)
  copy state (.key "weights") state (localKey "bestW")
  preview.call
  TrainingView.incumbent.call
  for name in ["body","legs","poses"] do
    copy state (buffer.field name) state (.key name)

-- 40 steps per trial, in four fast slices or twenty live frames. The
-- candidate and RNG stream are independent of the number of callbacks.
@[mcfunction] public def tick := show Prog _ Unit from do
  IK.beginFrame 0
  copy state (.key "search") (.entity .self) study
  copy state (.key "count") (.entity .self) (data.field "count")
  (Data.modify state (.key "sole") .set (.ofNbt (nbt% {floor:0f,found:1f}))).ignore
  let part ← value "part"
  let live ← (value "live").getD (I32.lit 0)
  if live == 1 then
    -- A reload can resume a saved trial that still owns the upright display.
    -- Replace just the display and continue from its saved clocks and weights.
    Execute.forEach [.unless (.data state (localKey "track"))] do
      TrainingView.clear.call
      TrainingView.spawn.call
    reference.call part
  if part == 0 then beginTrial.call
  else
    for name in ["body", "legs", "weights"] do
      copy state (.key name) state (localKey name)
  if live == 1 then
    if part == 0 then copy state (.key "poses") (.entity .self) (data.field "poses")
    else copy state (.key "poses") state (localKey "poses")
    preview.call
    TrainingView.challenger.call
    copy state (localKey "poses") state (.key "poses")
  else
    for _ in List.range 10 do Locomotion.step.call 0
  if (live == 1 && part == 19) || (live == 0 && part == 3) then finish.call live
  else
    for name in ["body", "legs", "weights"] do
      copy state (localKey name) state (.key name)
    write "part" (part+1)
    copy (.entity .self) study state (.key "search")

public def register : Builder Unit := do
  Locomotion.register
  TrainingView.register
  Math.register "weights" adjust "candidate"
  Math.register "search" stand "boot"
  Math.register "search" (fit ++ decay)

end Spider.Evolution
