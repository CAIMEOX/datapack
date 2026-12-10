# Play an Oria example

Run the shared launcher from this directory and pass the Lake project you want to try.

```sh
python3 play.py ./Chip8
```

The launcher builds the project's datapack ZIP with Lake and starts a fresh Minecraft Java 26.3 client. It opens a peaceful superflat world in Creative mode with cheats enabled. Closing the client deletes that run's temporary game directory and world. Later runs create fresh worlds.

| Example | Start in-game |
|---|---|
| [RsaLab](RsaLab/README.md) | `/function rsa_lab:keygen` |
| [LinkTiles](LinkTiles/README.md) | `/trigger link.action set 1` |
| [Chip8](Chip8/README.md) | `/function chip8:place` |
| [Typesetting](Typesetting/README.md) | `/trigger type.action set 1` |

Accepts an absolute or relative path to a Lake project directory or its lakefile. For another Oria project, use `--module` to select a module and `--spec` to choose between multiple exported datapacks.

```sh
python3 play.py /path/to/project --module Game --spec Game.pack
```

A project's `resourcepack/`, `resourcepack.zip` and packs directly inside `resourcepacks/` are enabled automatically. Repeat `--resource-pack PATH` to choose an explicit list of ZIPs or directories.

The launcher uses Python 3.9+, Lake, JDK 25 and the sibling Oria checkout. Set `ORIA_PLAY_JAVA_HOME` to select a JDK. The first launch may download dependencies. Use `--offline` to reuse Gradle's Minecraft cache. `--smoke` closes the client after verifying the world, cheats and packs with the live game.
