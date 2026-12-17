# Play an Oria example

Download a ZIP from [Releases](https://github.com/CAIMEOX/datapack/releases), put it in
the `datapacks/` directory of a Minecraft Java 26.3 world and run `/reload`.
For Typesetting, also enable `Typesetting.spaces.zip` in the client's resource packs.

| Example | Datapack | Start in-game |
|---|---|---|
| [RsaLab](RsaLab/README.md) | `rsa-lab.zip` | `/function rsa_lab:keygen` |
| [LinkTiles](LinkTiles/README.md) | `LinkTiles.game.zip` | `/trigger link.action set 1` |
| [Chip8](Chip8/README.md) | `Chip8.game.zip` | `/function chip8:place` |
| [Nca](Nca/README.md) | `Nca.game.zip` | `/function nca:help` |
| [Spider](Spider/README.md) | `Spider.game.zip` | `/function spider:spawn` |
| [Spider neural locomotion](Spider/NEURAL.md) | `Spider.game.zip` | `/function spider:neural/help` |
| [Typesetting](Typesetting/README.md) | `Typesetting.game.zip` | `/trigger type.action set 1` |

## Play from source

Clone [OpenOria](https://github.com/CAIMEOX/OpenOria) as `../oria` next to this repository.
The [build workflow](.github/workflows/ci.yml) pins the compiler revision used for releases.
Run the shared launcher from this directory and pass the Lake project you want to try.

```sh
python3 play.py ./Chip8
```

The launcher builds the project's datapack ZIP with Lake and starts a fresh Minecraft Java 26.3 client. It opens a peaceful superflat world in Creative mode with cheats enabled. Closing the client deletes that run's temporary game directory and world. Later runs create fresh worlds.

The launcher accepts an absolute or relative path to a Lake project directory or its lakefile. For another Oria project, use `--module` to select a module and `--spec` to choose between multiple exported datapacks.

```sh
python3 play.py /path/to/project --module Game --spec Game.pack
```

A project's `resourcepack/`, `resourcepack.zip` and packs directly inside `resourcepacks/` are enabled automatically. Repeat `--resource-pack PATH` to choose an explicit list of ZIPs or directories.

The launcher uses Python 3.9+, Lake, JDK 25 and the sibling Oria checkout. Set `ORIA_PLAY_JAVA_HOME` to select a JDK. The first launch may download dependencies. Use `--offline` to reuse Gradle's Minecraft cache. `--smoke` closes the client after verifying the world, cheats and packs with the live game.

## Build and release

[Build and test](.github/workflows/ci.yml) runs every project in parallel on each push.
Each job builds the shipping archives, runs its Lean checks and Minecraft GameTests,
and keeps the ZIPs as a workflow artifact for seven days.

To run one job locally, put JDK 25 on `PATH` and install the pinned Lean toolchain,
Python 3, curl, jq, ripgrep, shasum and unzip. Set `ORIA_SERVER_JAR` to the absolute
path of the server from `../oria/minecraft-26.3.lock.json` or put it at
`../oria/.lake/minecraft/server-26.3.jar`. Run `scripts/ci Spider` from this directory
to test procedural walking, neural locomotion, training and terrain, and stage the shipping ZIP in `dist/Spider/`.

To publish, open **Actions → Release datapacks → Run workflow**, select the branch,
enter a new tag such as `v1.0.0` and optionally select **Mark as a pre-release**.
The [release workflow](.github/workflows/release.yml) runs the same checks at the selected
commit. Once all projects pass, it tags that commit and publishes the tested ZIPs
as individual assets. Only the publishing job has write access.

## Native backend comparison

The baseline uses Oria `acf2525` with address reuse, reachability pruning and branch fuel credits. The second build adds synchronous leaf inlining and short-lived snapshot placement. Typesetting also batches table initialization, and RsaLab batches text padding. Both builds ran on Java 26.3 with 128 registers and the same per-pack slice budgets.

| Shipping pack | Functions | Command lines | Native workload | Command quota consumed |
| --- | ---: | ---: | --- | ---: |
| Chip8 | 349 → 349 | 2,390 → 2,396 | 32 menu-action ticks in the cabinet test | 293,427 → 293,236 |
| LinkTiles | 410 → 409 | 3,808 → 3,798 | 100 click ticks clearing the seed-42 board | 295,535 → 294,996 |
| RsaLab | 1,550 → 1,542 | 19,020 → 18,903 | Ten jobs in `scripts/gametest --cost` | 23,725,111 → 23,723,387 |
| Typesetting | 1,200 → 1,219 | 9,923 → 9,855 | Latin sample at 114 px, task callbacks | 453,096 → 416,736 |
| Typesetting | 1,200 → 1,219 | 9,923 → 9,855 | Latin sample at 75 px, task callbacks | 848,499 → 764,611 |

Quota measures the server's command budget. Each workload is comparable across its row. The CHIP-8 framebuffer redraw stayed at 3,961 units. LinkTiles built the board in 75 ticks in both builds. RsaLab spent 684 fewer units encrypting and 1,014 fewer decrypting the 31-byte text sample, with the same slice counts. [Typesetting](Typesetting/README.md#verification) delivered the 114 px and 75 px layouts in 49 and 86 ticks, down from 55 and 97. Its uncompressed content shrank by 4,335 bytes while the ZIP grew by 6,989 bytes.

| Test pack | Functions | Command lines | Native result |
| --- | ---: | ---: | --- |
| `Chip8Tests.pack` | 355 → 355 | 2,437 → 2,443 | Six VM traces consumed 2,889,731 units in both builds and produced identical frame hashes. |
| `LinkTilesTests.specimen` | 418 → 417 | 3,892 → 3,882 | Peak click quota fell from 7,370 to 7,359. All 401 routing checks passed. |
| `TypesettingTests.Solver.regressionPack` | 330 → 354 | 2,943 → 3,075 | Six solver checks passed in 16 ticks, down from 17. |
