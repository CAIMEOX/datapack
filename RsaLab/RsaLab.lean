module

public import RsaLab.Text
public import Oria.Datapack
meta import Oria
meta import Oria.Datapack
meta import RsaLab.Text

namespace RsaLab
open Oria

@[datapack_spec]
public def pack : Datapack.Spec := Datapack.build {
    ns := "rsa_lab", description := "256-bit educational RSA", sliceBudget := 48000 } do
  Datapack.global input
  Datapack.global key
  Datapack.global output
  Datapack.global work
  for bank in Words.tables do Datapack.score bank.2
  Text.register
  Datapack.task "montgomery" Jobs.montgomery.ref
  Datapack.task "modpow" Jobs.modpow.ref
  Datapack.task "public-power" Jobs.publicPower.ref
  Datapack.task "prepare" Jobs.prepare.ref
  Datapack.task "prime" Jobs.prime.ref
  Datapack.task "keygen" Jobs.generateKey.ref
  Datapack.task "encrypt" Jobs.encrypt.ref
  Datapack.task "decrypt" Jobs.decrypt.ref
  Datapack.task "encrypt-text" Text.encrypt.ref
  Datapack.task "decrypt-text" Text.decrypt.ref

end RsaLab
