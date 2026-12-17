module

public import Typesetting.Workflow
public import Typesetting.Editor
public import Typesetting.Scene
import Lean.Data.Json
meta import Oria
meta import Oria.Datapack
meta import Typesetting.Workflow
meta import Typesetting.Editor
meta import Typesetting.Scene

namespace Typesetting.Press

open Oria Oria.Std Oria.Std.Command.Arg
open Typesetting.Workflow (input control)

private def clickId : ResourceId := "typesetting:press_click"

private def click : Lean.Json := json% {
  criteria: {"open": {
    trigger: "minecraft:player_interacted_with_entity",
    conditions: {entity: {
      type: "minecraft:entity_properties", entity: "this",
      predicate: {
        "minecraft:entity_type": "minecraft:interaction",
        "minecraft:entity_tags": {all_of: ["typesetting.part", "typesetting.control"]} } }} }} }

private def player : Oria.Command.Selector :=
  .self {entityType := some (.include (.id "minecraft:player"))}

private def explainDistance := Execute.forEach [.unless (.entity Scene.near)]
  (Tellraw.text .self "请在主世界靠近印刷台操作。首次安装可用 /trigger type.action set 1。").ignore

/-- The ticket routes a completed book or dialog to its submitting player across ticks. -/
@[mcfunction]
public def applyDraft := show Prog _ Unit from do
  let revision ← Workflow.submit.call
  Execute.forEach [.when (.entity player)] do
    (Scoreboard.set .self "type.ticket" (.dynamic revision)).ignore
  Execute.forEach [.unless (.entity player)] do
    let target ← input.target
    let status ← control.status
    if status == 1 && (target == 1 || target == 2) then
      (Nbt.set control Workflow.Control.Nbt.status (.i32 4)).ignore

private def selectOption (field : Nbt.Access (Val Int32) Workflow.Input Int32)
    (value : Val Int32) := show Prog _ Unit from do
  (Nbt.set input field (.i32 value)).ignore
  applyDraft.call

/-- The five public destination buttons share this submission operation. -/
@[mcfunction]
public def output (target : Val Int32) := selectOption Workflow.Input.Nbt.target target

@[mcfunction, expose] public def wall := output.call 0
@[mcfunction, expose] public def book := output.call 1
@[mcfunction, expose] public def dialog := output.call 2
@[mcfunction, expose] public def sign := output.call 3
@[mcfunction, expose] public def hanging := output.call 4

@[mcfunction]
public def document := selectOption Workflow.Input.Nbt.manuscript 6

@[mcfunction]
public def illustrated := selectOption Workflow.Input.Nbt.manuscript 7

/-- Submit the native measured boxes from typesetting:layout custom to the chosen output. -/
@[mcfunction]
public def custom := show Prog _ Unit from do
  (Nbt.set input Workflow.Input.Nbt.manuscript (.i32 4)).ignore
  applyDraft.call

@[mcfunction]
private def plainDraft := show Prog _ Unit from do
  (Nbt.set input Workflow.Input.Nbt.manuscript (.i32 5)).ignore
  applyDraft.call
  Execute.forEach [.when (.entity player)] (Tellraw.text .self "已收稿，正在分词和排版。").ignore

/-- Snapshot the map author's plain StringTag into the normal submission pipeline. -/
@[mcfunction]
public def text := show Prog _ Unit from do
  Editor.useText.call
  plainDraft.call

@[mcfunction]
public def fromBook := show Prog _ Unit from do
  let ok ← Editor.readBook.call
  if ok then plainDraft.call
  else (Tellraw.text .self "请在主手拿着有正文的书与笔，编辑后选“完成”，然后再排印。").ignore

@[mcfunction]
public def place := show Prog _ Unit from do
  let installed ← Scene.place.call
  if installed then
    wall.call
    (Tellraw.text .self "印刷所在北面。右键印刷台可选稿件、改栏宽或领取书。").ignore

private def setInset (pixels rows : Int32) := show Prog _ Unit from do
  (Nbt.set input Workflow.Input.Nbt.inset (.literal pixels)).ignore
  (Nbt.set input Workflow.Input.Nbt.insetLines (.literal rows)).ignore
  applyDraft.call

private def turnPage (step : Int32) :=
  Execute.forEach [.at Scene.anchor] (Render.turnPage.call (I32.lit step))

private def menuGrade : Grade :=
  ⟨Req.all, Eff.world ||| Eff.scoreboardRead ||| Eff.scoreboardWrite ||| Eff.random |||
    Eff.memoryRead ||| Eff.memoryWrite ||| Eff.chat ||| Eff.dialog ||| Eff.failure⟩

private structure MenuChoice where
  code : Int32
  label : String
  run : Prog menuGrade Unit

private def choice {g : Grade} (code : Int32) (label : String) (run : Prog g Unit)
    (fits : g.Below menuGrade := by decide) : MenuChoice :=
  ⟨code, label, run.weaken fits⟩

private def widthChoice (code : Int32) (label : String) (pixels : Int32) : MenuChoice :=
  choice code s!"{label} {pixels} px" (selectOption Workflow.Input.Nbt.width (I32.lit pixels))

private def countChoice (code count : Int32) : MenuChoice :=
  choice code s!"{count} 支火把" (selectOption Workflow.Input.Nbt.quantity (I32.lit count))

-- The same choices produce the dialog and the generated trigger handler.
private def menuChoices : Array MenuChoice := #[
  choice 20 "英文指引" (selectOption Workflow.Input.Nbt.manuscript 0),
  choice 21 "中英交接簿" (selectOption Workflow.Input.Nbt.manuscript 1),
  choice 22 "路牌短稿" (selectOption Workflow.Input.Nbt.manuscript 2),
  choice 23 "英文断词" (selectOption Workflow.Input.Nbt.manuscript 3),
  widthChoice 30 "窄栏" 75, widthChoice 31 "书宽" 114, widthChoice 32 "宽栏" 192,
  choice 61 "三行缩进" (setInset 32 3),
  countChoice 40 9, countChoice 41 16, countChoice 42 128,
  choice 60 "通栏" (setInset 0 0),
  choice 50 "默认字体" (selectOption Workflow.Input.Nbt.profile 0),
  choice 51 "统一字体" (selectOption Workflow.Input.Nbt.profile 1),
  choice 52 "兼容两种字体" (selectOption Workflow.Input.Nbt.profile 2),
  choice 10 "公告墙" wall.call, choice 11 "印成书" book.call, choice 12 "对话框" dialog.call,
  choice 13 "普通牌" sign.call, choice 14 "悬挂牌" hanging.call,
  choice 70 "输入纯文本" Editor.openForm.call, choice 72 "排印手稿" fromBook.call,
  choice 24 "图文示例" illustrated.call,
  choice 80 "公告上一页" (turnPage (-1)), choice 81 "公告下一页" (turnPage 1)]

private theorem menuCodesDistinct : (menuChoices.toList.map (·.code)).Nodup := by decide

private def actions : Oria.Command.Inline :=
  let buttons := menuChoices.map fun item => json% {
    label: $(item.label), width: 90,
    action: {type: "minecraft:run_command", command: $(s!"trigger type.action set {item.code}")} }
  (Oria.Command.Inline.parse (Lean.Json.arr buttons).compress).toOption.get (by native_decide)

private def description : Nbt.Global TextLine := Nbt.Global.init "ui" (.key "pressDescription") {
  extra := #[{text := "当前自定栏宽 "}, {text := "114"}, {text := " px，火把 "}, {text := "16"},
    {text := " 支。公告页 "}, {text := "0"}, {text := " / "}, {text := "0"}] }

private def valueLabel (index : Nat) (storage : ResourceId) (root key : String) := (Data.modify (.storage "typesetting:ui")
  ((((Nbt.Path.key "pressDescription").field "extra").at (.static (Int32.ofNat index))).field "text") .set
  (.string (.storage storage) ((Nbt.Path.key root).field key) .all)).ignore

/-- A dialog receives already-resolved text. Stringify the live scalar values on the server. -/
@[mcfunction]
private def showMenu := show Prog _ Unit from do
  valueLabel 1 "typesetting:layout" "input" "width"
  valueLabel 3 "typesetting:layout" "input" "quantity"
  valueLabel 5 "typesetting:wall" "edition" "page"
  valueLabel 7 "typesetting:wall" "edition" "pageCount"
  let value ← Nbt.snapshot description Nbt.Access.root
  let content : Compound := .dynamic (Nbt.asData value)
  (Dialog.show .self <| .inline <| .nbtCompound [
    (⟨"type"⟩, .nbt (.string "minecraft:multi_action")), (⟨"title"⟩, .nbt (.string "村庄印刷所")),
    (⟨"pause"⟩, .nbt (.byte 0)), (⟨"after_action"⟩, .nbt (.string "close")), (⟨"columns"⟩, .i32 4),
    (⟨"body"⟩, .nbtCompound [(⟨"type"⟩, .nbt (.string "minecraft:plain_message")), (⟨"width"⟩, .i32 260),
      (⟨"contents"⟩, (Oria.Command.encode content).fragment)]),
    (⟨"actions"⟩, .inline actions)]).ignore

@[mcfunction]
public def menu := show Prog _ Unit from do
  Execute.forEach [.at .self] do
    Execute.forEach [.when (.dimension "minecraft:overworld"), .when (.entity Scene.near)] showMenu.call
    explainDistance

@[mcfunction]
private def configure (code : Val Int32) := show Prog _ Unit from do
  if code == 71 then Editor.quill.call
  else if code == 73 then
    Editor.sample.call
    (Nbt.set input Workflow.Input.Nbt.hyphenation (.i32 2)).ignore
    plainDraft.call
  else if code >= 90 && code <= 92 then
    (Nbt.set input Workflow.Input.Nbt.hyphenation (.i32 (code - 90))).ignore
    fromBook.call
  else
    for item in menuChoices do
      if code == I32.lit item.code then
        item.run
        break

@[mcfunction]
private def receive := show Prog _ Unit from do
  let code ← Scoreboard.get .self "type.action"
  (Scoreboard.set .self "type.action" 0).ignore
  if code == 1 then place.call
  else if code == 2 then menu.call
  else
    Execute.forEach [.when (.dimension "minecraft:overworld"), .when (.entity Scene.near)] (configure.call code)
    explainDistance

private def active (objective : Oria.Command.Objective) : Oria.Command.Selector :=
  .allPlayers {scores := [(objective, .atLeast 1)]}

@[mcfunction]
private def receiveSubmission := show Prog _ Unit from do
  let first := Nbt.Access.root.at (I32.lit 0)
  let ticket ← (Nbt.readI32 Editor.inbox (first.then Editor.Submission.Nbt.ticket)).getD (I32.lit 0)
  let language ← (Nbt.readI32 Editor.inbox (first.then Editor.Submission.Nbt.language)).getD (I32.lit 1)
  Execute.forEach [.as (active "type.editor"), .at .self] do
    let issued ← Scoreboard.get .self "type.editor"
    if ticket == issued then
      (Scoreboard.reset .self "type.editor").ignore
      explainDistance
      Execute.forEach [.when (.dimension "minecraft:overworld"), .when (.entity Scene.near)] do
        (Nbt.clear Plain.pages Nbt.Access.root).ignore
        let found ← (Nbt.appendFrom Plain.pages Nbt.Access.root Editor.inbox
          (first.then Editor.Submission.Nbt.text)).isSuccess
        if found then
          (Nbt.set input Workflow.Input.Nbt.hyphenation (.i32 language)).ignore
          plainDraft.call
  (Data.remove (.storage "typesetting:editor") ((Nbt.Path.key "incoming").at 0)).ignore

@[mcfunction]
private def numbers := show Prog _ Unit from do
  Execute.forEach [.as (active "type.count"), .at .self] do
    let count ← Scoreboard.get .self "type.count"
    (Scoreboard.set .self "type.count" 0).ignore
    explainDistance
    Execute.forEach [.when (.dimension "minecraft:overworld"), .when (.entity Scene.near)] do
      if count <= 999 then
        (Nbt.set input Workflow.Input.Nbt.quantity (.i32 count)).ignore
        applyDraft.call
      else (Tellraw.text .self "火把数量可设为 1 到 999。").ignore
  Execute.forEach [.as (active "type.width"), .at .self] do
    let width ← Scoreboard.get .self "type.width"
    (Scoreboard.set .self "type.width" 0).ignore
    explainDistance
    Execute.forEach [.when (.dimension "minecraft:overworld"), .when (.entity Scene.near)] do
      if width <= 256 then
        (Nbt.set input Workflow.Input.Nbt.width (.i32 width)).ignore
        applyDraft.call
      else (Tellraw.text .self "栏宽可设为 1 到 256 个逻辑像素。").ignore

@[mcfunction]
private def recordOutput (rev : Val Int32) (ok : Val Bool) := show Prog _ Unit from do
  if ok then (Nbt.set control Workflow.Control.Nbt.delivered (.i32 rev)).ignore
  else (Nbt.set control Workflow.Control.Nbt.status (.i32 4)).ignore

@[mcfunction]
private def deliverWorld (rev t : Val Int32) := show Prog _ Unit from do
  let placed ← Scene.installed.call
  if placed == 0 then
    recordOutput.call rev (Oria.Bool.lit false)
    return Val.unit
  -- An installed station outside the loaded chunks remains pending.
  Execute.forEach [.in "minecraft:overworld", .at Scene.anchor] do
    if t == 0 then
      let ok ← Render.wall.call.getD (Oria.Bool.lit false)
      recordOutput.call rev ok
    else if t == 3 then
      Execute.forEach [.when (.loaded (.relative (-2) 1 0))] do
        let ok ← Render.sign.call.getD (Oria.Bool.lit false)
        recordOutput.call rev ok
    else
      Execute.forEach [.when (.loaded (.relative 2 2 0))] do
        let ok ← Render.hanging.call.getD (Oria.Bool.lit false)
        recordOutput.call rev ok

@[mcfunction]
private def processTicket (rev : Val Int32) := show Prog _ Unit from do
  let ticket ← Scoreboard.get .self "type.ticket"
  if ticket != rev then
    (Scoreboard.reset .self "type.ticket").ignore
    return Val.unit
  let status ← control.status
  if status == 1 then return Val.unit
  let delivered ← control.delivered
  if status == 2 && delivered != rev then
    let t ← published.target
    if t == 1 then
      let ok ← Render.book.call.getD (Oria.Bool.lit false)
      recordOutput.call rev ok
    else if t == 2 then
      let ok ← Render.dialog.call.getD (Oria.Bool.lit false)
      recordOutput.call rev ok
    else return Val.unit
  let outcome ← control.status
  if outcome == 3 then
    let problem ← (Nbt.readI32 control Workflow.Control.Nbt.problem).getD (I32.lit 0)
    if problem == 1 then (Tellraw.send .self (nbt% {text:"字宽表未收录此处的字符，正文 UTF-16 偏移为 ",
      extra:[{nbt:"control.failedAt",storage:"typesetting:layout"},{text:"。可换字或提交自定字宽。"}]})).ignore
    else if problem == 2 then (Tellraw.text .self "稿件超过 256 个断行片段，请分次排印。").ignore
    else if problem == 3 then (Tellraw.text .self "请提交至少含一个可见字符的纯文本。").ignore
    else if problem == 4 then (Tellraw.text .self "正文超过 4096 个 UTF-16 单元，请分次排印。").ignore
    else if problem == 5 then (Tellraw.send .self (nbt% {text:"图文稿无法排印。请检查段落编号 ",
      extra:[{nbt:"control.failedAt",storage:"typesetting:layout"},{text:" 的文字、图号和栏宽。告示牌只支持行内图标。"}]})).ignore
    else (Tellraw.text .self "文字块无法放入当前栏宽，或稿件参数无效。请检查字宽、缩进或断词设置。").ignore
  else if outcome == 4 then
    (Tellraw.text .self "排版未送达。墙和牌需要已安装的印刷台及可用位置，书和对话框需要接收玩家。").ignore
  (Scoreboard.reset .self "type.ticket").ignore

@[mcfunction]
private def deliver := show Prog _ Unit from do
  let status ← control.status
  if status == 0 then return Val.unit
  let rev ← control.revision
  let doneRev ← control.delivered
  if status == 2 && doneRev != rev then
    let t ← published.target
    if t == 0 || t == 3 || t == 4 then deliverWorld.call rev t
  Execute.forEach [.as (active "type.ticket"), .at .self] (processTicket.call rev)

@[mcfunction]
private def load := show Prog _ Unit from do
  (Scoreboard.Objectives.add "type.action" .trigger).ignore
  (Scoreboard.Objectives.add "type.width" .trigger).ignore
  (Scoreboard.Objectives.add "type.count" .trigger).ignore
  (Scoreboard.Objectives.add "type.ticket" .dummy).ignore
  (Scoreboard.Objectives.add "type.editor" .dummy).ignore

@[mcfunction]
private def tick := show Prog _ Unit from do
  Execute.forEach [.as .allPlayers] do
    (Scoreboard.enable .self "type.action").ignore
    (Scoreboard.enable .self "type.width").ignore
    (Scoreboard.enable .self "type.count").ignore
  Execute.forEach [.as (active "type.action"), .at .self] receive.call
  numbers.call
  Execute.forEach [.when (.data (.storage "typesetting:editor") ((Nbt.Path.key "incoming").at 0))] receiveSubmission.call
  Execute.forEach [.as (.allPlayers {advancements := [(clickId, .completed true)]}), .at .self] do
    (Advancement.revoke .self (.only clickId none)).ignore
    Execute.forEach [.when (.dimension "minecraft:overworld"), .when (.entity Scene.near)] showMenu.call
  deliver.call

public def register : Datapack.Builder Unit := do
  Datapack.global description
  Datapack.json "advancement" "press_click" click
  Datapack.onLoad load.ref
  Datapack.onTick tick.ref
  Datapack.entry "press" place.ref
  Datapack.entry "menu" menu.ref
  Datapack.entry "remove" Scene.remove.ref
  Datapack.entry "apply" applyDraft.ref
  Datapack.entry "custom" custom.ref
  Datapack.entry "document" document.ref
  Datapack.entry "illustrated" illustrated.ref
  Datapack.entry "text" text.ref
  Datapack.entry "from_book" fromBook.ref
  Datapack.entry "wall" wall.ref
  Datapack.entry "book" book.ref
  Datapack.entry "dialog" dialog.ref
  Datapack.entry "sign" sign.ref
  Datapack.entry "hanging" hanging.ref

end Typesetting.Press
