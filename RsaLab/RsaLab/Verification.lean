module

public import RsaLab.Verification.Limb
public import RsaLab.Verification.Inverse
public import RsaLab.Verification.Newton
public import RsaLab.Verification.Multiply
-- The audit reads private lemmas and generated equations as well as exported contracts.
import all RsaLab.Verification.Inverse
import all RsaLab.Verification.Keygen
import all RsaLab.Verification.Limb
import all RsaLab.Verification.Multiply
import all RsaLab.Verification.Newton
import all RsaLab.Verification.Publication
import all RsaLab.Verification.Resident
import all RsaLab.Verification.Row
import all RsaLab.Verification.Scan
import all RsaLab.Verification.Subtract
import all RsaLab.Verification.Work
meta import Lean.Elab.Command
meta import Lean.Util.CollectAxioms

open Lean in
run_cmd do
  let env ← getEnv
  let owns := (`RsaLab.Verification).isPrefixOf
  for mod in env.header.moduleNames.filter owns do
    unless env.header.imports.any (fun i => i.module == mod && i.importAll) do
      throwError "axiom audit needs the private declarations of {mod}"
  let mut checked : Nat := 0
  for (name, info) in env.constants do
    unless info.isTheorem do continue
    let some idx := env.getModuleIdxFor? name | continue
    unless owns env.header.moduleNames[idx.toNat]! do continue
    checked := checked + 1
    let axioms ← collectAxioms name
    unless axioms.all (#[``propext, ``Classical.choice, ``Quot.sound].contains ·) do
      throwError "unexpected axiom in RSA proof `{name}`: {axioms}"
  logInfo m!"Audited {checked} RSA theorem declarations (including private lemmas and generated equations)."
