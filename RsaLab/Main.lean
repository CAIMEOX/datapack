module

import RsaLab
import Oria.Datapack.Export

public def main (args : List String) : IO Unit := do
  let base := RsaLab.pack
  let (ns, args) ← match args with
    | "--namespace" :: name :: rest => do
      let ns ← IO.ofExcept ((Oria.Datapack.ResourceNamespace.parse name).mapError reprStr)
      pure (ns, rest)
    | _ => pure (base.settings.ns, args)
  let (out, stack) ← match args with
    | [path] => pure (System.FilePath.mk path, false)
    | [path, "stack"] => pure (System.FilePath.mk path, true)
    | _ => throw (.userError "usage: lake exe rsa-lab [--namespace NAME] <empty-directory|pack.zip> [stack]")
  let spec := {base with settings := {base.settings with
    ns, registerBudget := if stack then 6 else base.settings.registerBudget}}
  let artifact ← Oria.Datapack.compileModule `RsaLab spec
  if out.extension == some "zip" then artifact.writeZip out (← Oria.Datapack.ZipCompression.configured)
  else artifact.writeTo out
