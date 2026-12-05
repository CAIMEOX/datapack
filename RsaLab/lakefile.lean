import Lake
open Lake DSL

package rsaLab

require oria from "../../oria"

@[default_target]
lean_lib RsaLab

@[default_target]
lean_lib RsaLabVerification where
  roots := #[`RsaLab.Verification]

lean_exe «rsa-lab» where
  root := `Main
  supportInterpreter := true

/-- Build the release archive using the native RSA compiler driver. -/
target rsaZip pkg : System.FilePath := do
  let tool ← «rsa-lab».fetch
  let some mod := pkg.findModule? `RsaLab | error "missing RsaLab module"
  let source ← mod.irArts.fetch
  tool.bindM fun exe => source.mapM fun _ => do
    let out := pkg.buildDir / "datapacks" / "rsa-lab.zip"
    addPureTrace ((← IO.getEnv "ORIA_ZIP_COMPRESSION").getD "deflate") "ZIP compression"
    buildUnlessUpToDate out (← getTrace) (out.addExtension "trace") do
      proc {cmd := exe.toString, args := #[out.toString], env := ← getAugmentedEnv}
    return out
