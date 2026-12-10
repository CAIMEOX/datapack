module

public import Typesetting.Plain
public meta import Typesetting.Plain
meta import Oria
meta import Oria.Datapack

namespace Typesetting.Editor

open Oria Oria.Std Oria.Std.Command.Arg

public structure Submission where
  ticket : Int32 := 0
  text : String := ""
  language : Int32 := 1
  deriving Nbt.Repr

@[expose] public def inbox : Nbt.Global (Array Submission) := Nbt.Global.init "editor" (.key "incoming") #[]
private def serial := Score.scalar "editor_id" 0
private def imported : Nbt.Global (Array String) := Nbt.Global.init "editor" (.key "imported") #[]
private def store : DataTarget := .storage "typesetting:editor"

@[mcfunction]
public def useText := show Prog _ Unit from do
  (Nbt.clear Plain.pages Nbt.Access.root).ignore
  (Nbt.appendFrom Plain.pages Nbt.Access.root Plain.text Nbt.Access.root).ignore

@[mcfunction]
public def sample := (Nbt.set Plain.pages Nbt.Access.root
  (.literal #[(include_str ".." / "assets" / "lorem.txt").trimAscii.toString])).ignore

@[mcfunction]
public def quill := show Prog _ Unit from do
  let _ ← Give.to .self {id := "minecraft:writable_book"}
  (Tellraw.text .self "用主手打开书与笔，粘贴正文后选“完成”。拿着未署名书，回到印刷台点“排印手稿”。").ignore

private def importGrade : Grade := ⟨Req.none, Eff.world ||| Eff.scoreboardRead ||| Eff.random ||| Eff.failure⟩

-- Filterable book pages use a string or a {raw,filtered} compound. Prefer the
-- filtered spelling when present because the press may publish to a public wall.
@[mcfunction]
private def importPages (count : Val Int32) : Prog importGrade Unit := do
  Oria.Std.forRange 0 count fun i => do
    let page := (Nbt.Path.key "book").at (.dynamic i)
    let copyPage := fun (path : Nbt.Query) =>
      (Data.modify store (.key "imported") .append (.from store (some path))).discard
    (copyPage (page.field "filtered")).orElse ((copyPage (page.field "raw")).orElse (copyPage page))

@[mcfunction]
public def readBook := show Prog _ Bool from do
  (Data.remove store (.key "book")).ignore
  let src := (((Nbt.Path.key "SelectedItem").field "components").field "minecraft:writable_book_content").field "pages"
  let found ← (Data.modify store (.key "book") .set (.from (.entity .self) (some src))).isSuccess
  if !found then return Oria.Bool.lit false
  let n ← Data.get store (some (.key "book"))
  if n < 1 || n > 100 then return Oria.Bool.lit false
  (Nbt.clear imported Nbt.Access.root).ignore
  let ok ← (importPages.call n).isSuccess
  (Data.remove store (.key "book")).ignore
  if ok then (Nbt.copy Plain.pages Nbt.Access.root imported Nbt.Access.root).ignore
  (Nbt.clear imported Nbt.Access.root).ignore
  return ok

-- The native text control SNBT-escapes its template substitution. Only the
-- server-issued integer goes into this outer template. The typed text is stored
-- as one quoted StringTag and never expanded again by a datapack function.
private def postTemplate (ticket : Val Int32) : Oria.Command.Fragment EncodedVal :=
  (Oria.Command.Fragment.inline (Oria.Command.Inline.ofString
    "\"data modify storage typesetting:editor incoming append value {ticket:")).append <|
    (Oria.Command.Fragment.hole .i32 ticket).append <|
    .inline (Oria.Command.Inline.ofString ",language:\\u0024(lang),text:'\\u0024(body)'}\"")

@[mcfunction]
public def openForm := show Prog _ Unit from do
  let old ← serial.read 0
  let id ← (do if old == 2147483647 then return (1 : Val Int32) else return old + 1 : Prog .pure Int32)
  serial.write 0 id
  (Scoreboard.set .self "type.editor" (.dynamic id)).ignore
  let inputs := nbt% [
    {key:"body", type:"minecraft:text", label:"正文", max_length:4096, width:270, multiline:{height:46}},
    {key:"lang", type:"minecraft:single_option", label:"断词规则",
      options:[{id:"1",display:"美式英语",initial:true},{id:"2",display:"拉丁语"},{id:"0",display:"只按词分行"}]}]
  let submit := Oria.Command.Fragment.nbtCompound [
    (⟨"label"⟩, .nbt (.string "提交正文（管理员）")),
    (⟨"action"⟩, .nbtCompound [(⟨"type"⟩,.nbt (.string "minecraft:dynamic/run_command")),
      (⟨"template"⟩, postTemplate id)])]
  let printBook := Oria.Command.Fragment.nbtCompound [
    (⟨"label"⟩, .nbt (.string "排印手稿")), (⟨"action"⟩, .nbtCompound [
      (⟨"type"⟩, .nbt (.string "minecraft:dynamic/run_command")),
      (⟨"template"⟩, .inline (Oria.Command.Inline.ofString "\"trigger type.action set 9\\u0024(lang)\""))])]
  (Dialog.show .self <| .inline <| .nbtCompound [
    (⟨"type"⟩,.nbt (.string "minecraft:multi_action")), (⟨"title"⟩,.nbt (.string "纯文本投稿")),
    (⟨"pause"⟩,.nbt (.byte 0)), (⟨"columns"⟩,.i32 2), (⟨"after_action"⟩,.nbt (.string "close")),
    (⟨"body"⟩,.nbt (nbt% {type:"minecraft:plain_message",width:270,
      contents:"可直接粘贴正文。普通玩家请领取书与笔，编辑后手持书稿提交。"})),
    (⟨"inputs"⟩,.nbt inputs), (⟨"actions"⟩,.nbtList [submit,
      .nbt (nbt% {label:"试排 Lorem ipsum",action:{type:"minecraft:run_command",command:"trigger type.action set 73"}}),
      .nbt (nbt% {label:"领取书与笔",action:{type:"minecraft:run_command",command:"trigger type.action set 71"}}),
      printBook])]).ignore

public def register : Datapack.Builder Unit := do
  Datapack.global inbox
  Datapack.global imported
  Datapack.score serial

end Typesetting.Editor
