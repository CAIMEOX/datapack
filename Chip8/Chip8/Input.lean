module

public import Chip8.Cartridges
import Lean.Data.Json
meta import Oria
meta import Oria.Datapack
meta import Chip8.Cartridges

namespace Chip8.Input

open Oria Oria.Std

public def objective : Oria.Command.Objective := "chip.action"
public def click : ResourceId := "chip8:control_click"

private def inputCondition (key : String) : Lean.Json := json% {
  type: "minecraft:entity_properties", entity: "this",
  predicate: {"minecraft:type_specific/player": {input: $(Lean.Json.mkObj [(key, .bool true)])}} }

private def clickAdvancement : Lean.Json := json% {
  criteria: {click: {
    trigger: "minecraft:player_interacted_with_entity",
    conditions: {entity: {
      type: "minecraft:entity_properties", entity: "this",
      predicate: {
        "minecraft:entity_type": "minecraft:interaction",
        "minecraft:entity_tags": {all_of: ["chip8.part", "chip8.control"]} } }} }} }

private def button (label : String) (code : Nat) (width : Nat := 99) : Lean.Json := json% {
  label: $label, width: $width,
  action: {type: "minecraft:run_command", command: $(s!"trigger {objective.token.text} set {code}")} }

private def panel (title : String) (contents : Lean.Json) (columns : Nat)
    (actions : Array Lean.Json) : Lean.Json := json% {
  type: "minecraft:multi_action", title: $title, pause: false, after_action: "none",
  body: {type: "minecraft:plain_message", contents: $contents, width: 300},
  can_close_with_escape: true, actions: $actions, columns: $columns }

private def keybind (name : String) : Lean.Json := json% {type: "keybind", keybind: $name}

private def controls : Lean.Json := json% [
  "Choose a cartridge, then take a seat. ", $(keybind "key.sneak"), " dismounts.\n",
  "Pong paddles use ", $(keybind "key.forward"), " and ", $(keybind "key.back"), ".\n",
  "Invaders and Tetris move with ", $(keybind "key.left"), " and ", $(keybind "key.right"),
  ". ", $(keybind "key.jump"), " fires or rotates. ", $(keybind "key.back"),
  " drops a Tetris piece.\nDino Run uses ", $(keybind "key.jump"),
  " to start or jump.\nIn Cave Explorer, move in four directions, use ",
  $(keybind "key.jump"), " to carry crates or put them down, and ", $(keybind "key.sprint"),
  " to restart a puzzle.\nOpen Keypad controls for Mini Lights Out and local games with a hex keypad." ]

private def mainMenu (choices : Array (Nat × String)) : Lean.Json :=
  panel "CHIP-8 Arcade" controls 3
    ((choices.map fun (code, title) => button title code) ++ #[
      button "Seat 1" 10, button "Seat 2" 11, button "Watch / leave" 12,
      button "Reset cartridge" 13, button "Pause / resume" 14, button "Keypad controls" 15])

-- Function bodies reload in a running world. A named dialog can still refer to the
-- registry installed at world startup. Send the current catalogue with the command.
private def cabinetDialog : Lean.Json := mainMenu Cartridges.choices

private def cabinetLine : String :=
  cabinetDialog.compress |>.replace "$(" "\\u0024(" |>.replace "\x7f" "\\u007f"

private def inlineMenu : Oria.Command.Inline :=
  (Oria.Command.Inline.parse cabinetLine).toOption.get (by native_decide)

public def showMenu : Prog (Dialog.grade .self Req.all).handled Unit :=
  (Dialog.show .self (.inline (.inline inlineMenu))).ignore

private def keypadMenu (release : Bool) : Lean.Json :=
  let keypad : Array (String × Nat) := #[
    ("1", 1), ("2", 2), ("3", 3), ("C", 12),
    ("4", 4), ("5", 5), ("6", 6), ("D", 13),
    ("7", 7), ("8", 8), ("9", 9), ("E", 14),
    ("A", 10), ("0", 0), ("B", 11), ("F", 15)]
  let state := if release then "up" else "down"
  let start := if release then 32 else 16
  panel s!"Keypad | Key {state}"
    (.str "A key stays down until you release it on the Key up panel.") 4
    ((keypad.map fun (label, key) => button label (start + key) 72) ++ #[
      button (if release then "Key down…" else "Key up…") (if release then 15 else 49) 72,
      button "Release all" 48 72, button "Back" 50 72])

public def register : Datapack.Builder Unit := do
  Datapack.json "advancement" "control_click" clickAdvancement
  Datapack.json "dialog" "cabinet" cabinetDialog
  Datapack.json "dialog" "key_down" (keypadMenu false)
  Datapack.json "dialog" "key_up" (keypadMenu true)
  for (path, input) in ([
      ("input/forward", "forward"), ("input/backward", "backward"),
      ("input/left", "left"), ("input/right", "right"),
      ("input/jump", "jump"), ("input/sprint", "sprint")] :
      List (Datapack.ResourcePath × String)) do
    Datapack.json "predicate" path (inputCondition input)

private def inputGrade : Grade :=
  ⟨Req.all, Eff.world ||| Eff.scoreboardRead ||| Eff.random ||| Eff.memoryWrite⟩

private def bind (predicate : ResourceId) (key : Val Int32) : Prog inputGrade Unit := do
  Execute.forEach [.when (.predicate (.named predicate))] do
    (Nbt.set VM.cpu (VM.Image.Nbt.keys.at (key)) (.i32 1)).ignore

private def bindings (keys : Cartridges.Keymap) : List (ResourceId × Nat) :=
  ([("chip8:input/forward", keys.forward?), ("chip8:input/backward", keys.backward?),
    ("chip8:input/left", keys.left?), ("chip8:input/right", keys.right?),
    ("chip8:input/jump", keys.jump?), ("chip8:input/sprint", keys.sprint?)] :
      List (ResourceId × Option Nat)).filterMap
    fun (predicate, key) => key.map fun k => (predicate, k)

private def sampleMovement (cart : Val Int32) : Prog inputGrade Unit := do
  for entry in Cartridges.movementControls do
    if cart == I32.lit (Int32.ofNat entry.1) then
      for binding in bindings entry.2 do
        bind binding.1 (I32.lit (Int32.ofNat binding.2))
      return Val.unit

/-- Read the mounted player's held movement for this Minecraft tick. -/
@[mcfunction]
public def sample (cart role : Val Int32) := show Prog _ Unit from do
  if role == 2 then
    if cart == 2 then
      bind "chip8:input/forward" 12
      bind "chip8:input/backward" 13
    return Val.unit
  sampleMovement cart

end Chip8.Input
