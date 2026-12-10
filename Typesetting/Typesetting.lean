module

public import Typesetting.Press
meta import Oria
meta import Oria.Datapack
meta import Oria.Std.Manifest
meta import Typesetting.Press

namespace Typesetting
open Oria

/-- A single village press typesets each snapshot on the Java 26.3 server. -/
@[datapack_spec]
public def game : Datapack.Spec := Datapack.build {
    ns := "typesetting", description := "Village Press — Knuth–Plass typesetting in Minecraft",
    sliceBudget := 12000, commands := some (Workflow.schedule.declaration :: Oria.Std.Manifest.commandDeclarations) } do
  Manuscript.register
  Plain.register
  Editor.register
  Render.register
  Scene.register
  Workflow.register
  Press.register

end Typesetting
