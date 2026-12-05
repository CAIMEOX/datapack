import Lake
open Lake DSL

package chip8

require oria from "../../oria"
require oriaJson from "../../OriaJson"

input_file romManifest where
  path := "assets/roms.lock.json"

input_file font where
  path := "assets/font.hex"

input_file romTool where
  path := "scripts/roms"

input_dir localRoms where
  path := "roms"
  filter := .extension (.ofFn fun ext => ext.toLower == "ch8" || ext == "json")

input_file credits where
  path := "NOTICE.md"

input_file octoLicense where
  path := "assets/Octo-LICENSE.txt"

input_file suiteLicense where
  path := "assets/Timendus-LICENSE.txt"

/-- Prepare verified ROM bytes before elaborating their typed Minecraft storage declarations. -/
target cartridgeImages pkg : System.FilePath := do
  let inputs := (← romManifest.fetch).mix (← font.fetch) |>.mix (← romTool.fetch)
  let localFiles ← (← localRoms.fetch).mapM fun files => do
    addPureTrace (files.map (·.fileName)) "cartridge filenames"
  buildFileAfterDep (pkg.dir / ".lake/roms/images.json") (inputs.mix localFiles) fun _ =>
    proc {cmd := "python3", args := #[(pkg.dir / "scripts/roms").toString]}

@[default_target]
lean_lib Chip8 where
  needs := #[cartridgeImages, credits, octoLicense, suiteLicense]

lean_lib Chip8Tests where
  roots := #[`Chip8Tests.Pack]
