module

public import Spider.Scene
meta import Spider.Scene

namespace Spider.Learning

open Oria Oria.Std Oria.Std.Command.Arg Oria.Datapack Spider.Math
open Spider.Evolution (brain study)

set_option maxHeartbeats 4000000

private def root := DataTarget.entity .self
private def body := Evolution.data.field "body"
private def bank : DataTarget := .storage "spider:learning"

private def cancel := show Prog _ Unit from do
  Execute.forEach [.when (.data root study)] do
    Scene.activate
    TrainingView.clear.call
    (Data.remove root study).ignore

private def activate := show Prog _ Unit from do
  Execute.forEach [.unless (.data root brain)] do
    (Data.modify root brain .set (.ofNbt (Evolution.preset true))).ignore
  (Data.modify root body .merge (.ofNbt Scene.neuralStart)).ignore

private def selectPolicy (trained : Bool) := show Prog _ Unit from do
  Execute.forEach [.as Scene.nearest] do
    cancel
    (Data.modify root brain .set (.ofNbt (Evolution.preset trained))).ignore
    activate

@[mcfunction] private def initial := selectPolicy false
@[mcfunction] private def pretrained := selectPolicy true

@[mcfunction] private def enable := show Prog _ Unit from do
  Execute.forEach [.as Scene.nearest] do
    cancel
    activate

-- Mode changes happen on the selected marker and retain its learned weights.
-- Remove neural swing flags before handing the feet back to procedural gait.
@[mcfunction] public def procedural := show Prog _ Unit from do
  if (← (Data.get root (some (body.field "neural"))).getD (I32.lit 0)) == 1 then
    cancel
    (Data.modify root body .merge (.ofNbt (nbt% {
      neural:0f, control:0f, walking:0f, rotating:0f, ay:0f, wx:0f, wy:0f, wz:0f}))).ignore
    for name in ["moving","progress"] do
      (Data.modify root ((Evolution.data.field "legs").all.field name) .set (.ofNbt (nbt% 0f))).ignore
    return Val.unit

@[mcfunction] private def disable := show Prog _ Unit from do
  Execute.forEach [.as Scene.nearest] do procedural.call

private def train (fresh live : Bool) := show Prog _ Unit from do
  Execute.forEach [.unless (.entity Scene.nearest)] do
    (Tellraw.text .self "Spawn a walker first with /function spider:neural/spawn").ignore
  Execute.forEach [.as Scene.nearest, .at .self] do
    cancel
    Scene.activate
    if (← (Data.get root (some (body.field "neural"))).getD (I32.lit 0)) == 0 then activate
    Evolution.start fresh live
  Execute.forEach [.when (.entity Scene.nearest)] do
    if Oria.Bool.lit live then
      (Tellraw.text .self "Spider ES · Face south (+Z) and look down at the track. Blue on the left is best, pink on the right is the trial. /function spider:neural/cancel keeps the previous model.").ignore
    else
      (Tellraw.text .self "Spider ES · 48 paired trials. Stay nearby. Use /function spider:neural/cancel to keep the previous model.").ignore

@[mcfunction] private def scratch := train true false
@[mcfunction] private def adapt := train false false
@[mcfunction] private def scratchLive := train true true
@[mcfunction] private def adaptLive := train false true

@[mcfunction] private def discard := show Prog _ Unit from do
  Execute.forEach [.as Scene.nearest] do cancel

@[mcfunction] private def save := show Prog _ Unit from do
  Execute.forEach [.as Scene.nearest, .when (.data root brain)] do
    copy bank (.key "checkpoint") root brain

@[mcfunction] private def restore := show Prog _ Unit from do
  Execute.forEach [.unless (.data bank (.key "checkpoint"))] do
    (Tellraw.text .self "Spider · No checkpoint yet.").ignore
  Execute.forEach [.when (.data bank (.key "checkpoint")), .as Scene.nearest] do
    cancel
    copy root brain bank (.key "checkpoint")
    activate

private def friction (mu : Float32) := show Prog _ Unit from do
  Execute.forEach [.as Scene.nearest, .when (.data root brain)] do
    (Data.modify root (body.field "friction") .set (.ofNbt mu)).ignore

@[mcfunction] private def ice := friction 0.18
@[mcfunction] private def dry := friction 0.95
@[mcfunction] private def frictionless := friction 0

@[mcfunction] private def status := show Prog _ Unit from do
  (Data.remove bank (.key "report")).ignore
  Execute.forEach [.as Scene.nearest, .when (.data root brain)] do
    copy bank (.key "report") root brain
    copy bank ((Nbt.Path.key "report").field "active") root (body.field "neural")
    copy bank ((Nbt.Path.key "report").field "contacts") root (body.field "contacts")
    copy bank ((Nbt.Path.key "report").field "speed") root (body.field "vz")
    Execute.forEach [.when (.data root study)] do
      copy bank ((Nbt.Path.key "report").field "rounds") root (study.field "rounds")
      copy bank ((Nbt.Path.key "report").field "fitness") root (study.field "fitness")
  Execute.forEach [.when (.data bank (.key "report"))] do
    (Tellraw.send .self (nbt% {text:"Spider  ",color:"aqua",extra:[
      {nbt:"report.source",storage:"spider:learning"},
      {text:"    active ",color:"white"},{nbt:"report.active",storage:"spider:learning"},
      {text:"    rounds ",color:"white"},{nbt:"report.rounds",storage:"spider:learning"},
      {text:"    best ",color:"white"},{nbt:"report.fitness",storage:"spider:learning"},
      {text:"    supports ",color:"white"},{nbt:"report.contacts",storage:"spider:learning"},
      {text:"    +Z/tick ",color:"white"},{nbt:"report.speed",storage:"spider:learning"}]})).ignore
  Execute.forEach [.unless (.data bank (.key "report"))] do
    (Tellraw.text .self "Select a neural spider within 96 blocks.").ignore

@[mcfunction] private def help := (Tellraw.send .self (nbt% {
  text:"Neural Spider · level ground, face south (+Z)\n",color:"aqua",extra:[
  {text:"[Six legs] ",color:"green",click_event:{action:"run_command",command:"function spider:neural/spawn"}},
  {text:"[Eight legs] ",color:"green",click_event:{action:"run_command",command:"function spider:neural/octopod"}},
  {text:"[Robot]\n",color:"green",click_event:{action:"run_command",command:"function spider:neural/robot"}},
  {text:"[Initial] ",color:"white",click_event:{action:"run_command",command:"function spider:neural/initial"}},
  {text:"[Pretrained] ",color:"white",click_event:{action:"run_command",command:"function spider:neural/pretrained"}},
  {text:"[Procedural]\n",color:"white",click_event:{action:"run_command",command:"function spider:neural/disable"}},
  {text:"[Train live] ",color:"gold",click_event:{action:"run_command",command:"function spider:neural/train_live"}},
  {text:"[Adapt live]\n",color:"gold",click_event:{action:"run_command",command:"function spider:neural/adapt_live"}},
  {text:"[Train fast] ",color:"white",click_event:{action:"run_command",command:"function spider:neural/train"}},
  {text:"[Adapt fast] ",color:"white",click_event:{action:"run_command",command:"function spider:neural/adapt"}},
  {text:"[Cancel] ",click_event:{action:"run_command",command:"function spider:neural/cancel"}},
  {text:"[Save] ",click_event:{action:"run_command",command:"function spider:neural/save"}},
  {text:"[Restore]\n",click_event:{action:"run_command",command:"function spider:neural/restore"}},
  {text:"[Toggle L1] ",click_event:{action:"run_command",command:"function spider:leg/1"}},
  {text:"[Follow] ",color:"green",click_event:{action:"run_command",command:"function spider:follow"}},
  {text:"[Walk] ",click_event:{action:"run_command",command:"function spider:forward"}},
  {text:"[Stop] ",click_event:{action:"run_command",command:"function spider:stop"}},
  {text:"[Status] ",click_event:{action:"run_command",command:"function spider:neural/status"}},
  {text:"[Remove]",color:"red",click_event:{action:"run_command",command:"function spider:remove"}}]})).ignore

public def register : Builder Unit := do
  entry "neural/help" help.ref
  entry "neural/enable" enable.ref
  entry "neural/disable" disable.ref
  entry "neural/initial" initial.ref
  entry "neural/pretrained" pretrained.ref
  entry "neural/train" scratch.ref
  entry "neural/adapt" adapt.ref
  entry "neural/train_live" scratchLive.ref
  entry "neural/adapt_live" adaptLive.ref
  entry "neural/cancel" discard.ref
  entry "neural/save" save.ref
  entry "neural/restore" restore.ref
  entry "neural/ice" ice.ref
  entry "neural/dry" dry.ref
  entry "neural/frictionless" frictionless.ref
  entry "neural/status" status.ref

end Spider.Learning
