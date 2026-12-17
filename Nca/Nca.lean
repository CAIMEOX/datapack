module

public import Nca.Train
public import Nca.Board
meta import Nca.Train
meta import Nca.Board

namespace Nca

open Oria Oria.Std Oria.Std.Command.Arg Oria.Datapack

set_option maxHeartbeats 6000000
set_option maxRecDepth 8000

private def resetSession := show Prog _ Unit from do
  (Data.merge lab (nbt% {mode: 0, running: 0, part: 0, time: 0, remaining: 0, flux: 0f})).ignore
  for name in ["g","adj","tape","edge","grad","t","edits","brush","loss","collect","mix"] do erase (key name)

@[mcfunction] private def load := show Prog _ Unit from do
  Execute.forEach [.unless (.data lab (.key "model"))] do
    put (key "model") (checkpoint true)
    resetSession

private def progress := nbt% {
  text: "NCA  ", color: "aqua",
  extra: [
    {text: "Adam ", color: "white"}, {nbt: "model.updates", storage: "nca:lab"},
    {text: "   loss ", color: "white"}, {nbt: "model.loss", storage: "nca:lab"},
    {text: "   remaining ", color: "white"}, {nbt: "remaining", storage: "nca:lab"}]}

@[mcfunction] private def tick := show Prog _ Unit from do
  if (← getInt (key "running")) == 0 then return Val.unit
  Execute.forEach [.as Board.marker, .at .self] do
    let mode ← getInt (key "mode")
    if mode == 1 then
      for _ in List.range 4 do
        if (← getInt (key "running")) == 1 then Train.tick.call
      if (← getInt (key "time")) == 0 then
        (Title.show (.selector (.allPlayers {distance := some (.atMost 32)}))
          (.ofNbt progress) .actionbar).ignore
    else
      Execute.forEach Board.ready do
        if mode == 2 then
          Board.plane.call
          if (← getInt (key "running")) == 1 then Board.plane.call
        else if mode == 3 then Board.cube.call

@[mcfunction] private def help := show Prog _ Unit from do
  (Tellraw.send .self (nbt% {text: "NCA · Look south (+Z) for growth.\n", color: "white", extra: [
    {text: "[Grow 2D] ", color: "green", click_event: {action: "run_command", command: "function nca:infer"}},
    {text: "[Grow 3D] ", color: "green", click_event: {action: "run_command", command: "function nca:infer3d"}},
    {text: "[Wall] ", click_event: {action: "run_command", command: "function nca:wall"}},
    {text: "[Clear wall] ", click_event: {action: "run_command", command: "function nca:clear_wall"}},
    {text: "[Cut]\n", click_event: {action: "run_command", command: "function nca:cut"}},
    {text: "[Train fresh] ", color: "gold", click_event: {action: "run_command", command: "function nca:train"}},
    {text: "[Train more] ", color: "gold", click_event: {action: "run_command", command: "function nca:train_more"}},
    {text: "[Save] ", click_event: {action: "run_command", command: "function nca:save"}},
    {text: "[Restore]\n", click_event: {action: "run_command", command: "function nca:restore"}},
    {text: "[Pause] ", color: "aqua", click_event: {action: "run_command", command: "function nca:pause"}},
    {text: "[Step] ", color: "aqua", click_event: {action: "run_command", command: "function nca:step"}},
    {text: "[Resume] ", color: "aqua", click_event: {action: "run_command", command: "function nca:resume"}},
    {text: "[Status] ", click_event: {action: "run_command", command: "function nca:status"}},
    {text: "[Stop]", color: "red", click_event: {action: "run_command", command: "function nca:stop"}}]})).ignore

@[mcfunction] private def pause := putInt (key "running") 0

@[mcfunction] private def resume := show Prog _ Unit from do
  let mode ← getInt (key "mode")
  if mode == 0 then return Val.unit
  if (← getInt (key "remaining")) <= 0 then
    if mode == 1 then putInt (key "remaining") 64
    else putInt (key "remaining") 96
  putInt (key "running") 1

@[mcfunction] private def step := show Prog _ Unit from do
  if (← getInt (key "mode")) != 0 then
    putInt (key "remaining") 1
    putInt (key "running") 1

@[mcfunction] private def status := show Prog _ Unit from do
  let mode ← getInt (key "mode")
  if mode == 1 then (Tellraw.send .self progress).ignore
  else
    (Tellraw.send .self (nbt% {text: "NCA  ", color: "aqua", extra: [
      {nbt: "model.origin", storage: "nca:lab"},
      {text: "   updates ", color: "white"}, {nbt: "model.updates", storage: "nca:lab"},
      {text: "   mode ", color: "white"}, {nbt: "mode", storage: "nca:lab"},
      {text: "   frame ", color: "white"}, {nbt: "time", storage: "nca:lab"},
      {text: "   flux ", color: "white"}, {nbt: "flux", storage: "nca:lab"},
      {text: "   running ", color: "white"}, {nbt: "running", storage: "nca:lab"}]})).ignore

-- A session owns one marker. Keep its identity and state until all of the
-- display volume is loaded and the previous board can be retired together.
@[mcfunction] private def stop := show Prog _ Unit from do
  pause.call
  if (← getInt (key "mode")) == 0 then return Val.unit
  Execute.forEach [.as Board.marker, .at .self] do
    if (← getInt (key "mode")) == 1 then
      resetSession
      (Kill.run .self).ignore
    else
      Execute.forEach Board.ready do
        resetSession
        Board.remove
  if (← getInt (key "mode")) != 0 then
    (Tellraw.text .self "NCA · Return to the loaded board before switching modes.").ignore

private def startBoard (g : Grid) := show Prog _ Unit from do
  stop.call
  if (← getInt (key "mode")) == 0 then
    Board.spawn g
    if (← getInt (key "mode")) == 0 then
      (Tellraw.text .self "NCA · Load the build area first.").ignore
    else (Tellraw.text .self "NCA · Look south (+Z). Use nca:wall or nca:cut to interrupt growth.").ignore

@[mcfunction] private def infer := startBoard .plane
@[mcfunction] private def infer3d := startBoard .cube

private def startTraining (fresh : Bool) := show Prog _ Unit from do
  stop.call
  if (← getInt (key "mode")) == 0 then
    let _ ← Summon.at "minecraft:marker" (.relative 0 0 0)
      (some (.value (nbt% {Tags: ["nca.anchor"]})))
    if Oria.Bool.lit fresh then
      put (key "model") (checkpoint false)
      (Random.reset (.one "nca:lesson")
        (some {value := 24, includeWorldSeed := false, includeSequenceId := false})).ignore
    putInt (key "mode") 1
    putInt (key "remaining") 64
    putInt (key "running") 1
    (Tellraw.text .self "NCA · Training 64 updates. Stay nearby. Use nca:infer to grow with the latest weights.").ignore

@[mcfunction] private def train := startTraining true
@[mcfunction] private def trainMore := startTraining false

@[mcfunction] private def save := show Prog _ Unit from do
  copy (key "saved") (key "model")
  (Tellraw.text .self "NCA · Saved weights and Adam state.").ignore

@[mcfunction] private def restore := show Prog _ Unit from do
  Execute.forEach [.unless (.data lab (.key "saved"))] do
    (Tellraw.text .self "NCA · No saved model yet.").ignore
  Execute.forEach [.when (.data lab (.key "saved"))] do
    stop.call
    if (← getInt (key "mode")) == 0 then
      copy (key "model") (key "saved")
      (Tellraw.text .self "NCA · Restored the checkpoint.").ignore

private def selectModel (trained : Bool) := show Prog _ Unit from do
  stop.call
  if (← getInt (key "mode")) == 0 then put (key "model") (checkpoint trained)

@[mcfunction] private def initial := selectModel false
@[mcfunction] private def pretrained := selectModel true

@[datapack_spec]
public def game : Spec := build {ns := "nca", description := "Oria · Neural cellular growth"} do
  registerRule
  Train.register
  Board.register
  onLoad load.ref
  onTick tick.ref
  entry "help" help.ref
  entry "infer" infer.ref
  entry "infer3d" infer3d.ref
  entry "train" train.ref
  entry "train_more" trainMore.ref
  entry "initial" initial.ref
  entry "pretrained" pretrained.ref
  entry "save" save.ref
  entry "restore" restore.ref
  entry "pause" pause.ref
  entry "resume" resume.ref
  entry "step" step.ref
  entry "status" status.ref
  entry "stop" stop.ref

end Nca
