import Lake
open Lake DSL

package typesetting

require oria from "../../oria"

input_dir patterns where
  path := "assets/hyphenation"

input_file figureCatalog where
  path := "assets/illustrations/glyphs.json"

input_file patternCompiler where
  path := "scripts/patterns.py"

target patternTable pkg : System.FilePath := do
  let deps := (← patterns.fetch).mix (← patternCompiler.fetch)
  let output := pkg.buildDir / "hyphenation.json"
  buildFileAfterDep output deps fun _ => do
    proc {cmd := "python3", args := #[(pkg.dir / "scripts/patterns.py").toString,
      (pkg.dir / "assets/hyphenation").toString, output.toString]}

@[default_target]
lean_lib Typesetting where
  needs := #[patternTable, figureCatalog]

lean_lib TypesettingTests where
  roots := #[`TypesettingTests.Solver, `TypesettingTests.Fitness, `TypesettingTests.Revision]

input_dir fontPack where
  path := "resourcepack"

/-- Package the same spacing font that the local playground loads from the source directory. -/
target resourcePackZip pkg : System.FilePath := do
  let outputDir := pkg.buildDir / "resourcepacks"
  let destination := outputDir / "Typesetting.spaces.zip"
  buildFileAfterDep destination (← fontPack.fetch) fun _ => do
    IO.FS.createDirAll outputDir
    let folder ← IO.FS.realPath outputDir
    proc {
      cmd := "python3"
      cwd := some (pkg.dir / "resourcepack")
      args := #["-m", "zipfile", "-c", (folder / "Typesetting.spaces.zip").toString,
        "pack.mcmeta", "assets"]}
