# CHIP-8 Arcade

A two-seat arcade cabinet for Minecraft Java 26.3, datapack format 121. The Oria program fetches the original ROM bytes, executes the instructions on the server, and draws a 64×32 monochrome screen in the world. Players can share the cabinet with the standard client and its built-in font.

![Space Invaders running on the cabinet in Minecraft](docs/space-invaders.png)

## Play

From this directory, build the pack using the pinned Lean toolchain, Python 3, curl and the [sibling Oria checkout](../README.md#play-from-source).

```sh
./scripts/build
```

Copy `.lake/build/datapack-zips/Chip8/Chip8.game.zip` into the world's `datapacks` directory and run `/reload`. As an operator, stand on level ground with room around you and run `/function chip8:place`. The screen sits at your position and faces south. The seats are about three blocks south of it.

Right-click the cabinet to open its menu. Choose a cartridge, then **Seat 1**. In Pong 2 the second player chooses **Seat 2**. Each player can use their own Minecraft key bindings. The default controls are below.

| Cartridge | Controls |
|---|---|
| Pong | W and S move the paddle. |
| Pong 2 | Each player uses W and S for their own paddle. |
| Space Invaders | A and D steer. Space starts the game and fires. Movement and fire can be held together. |
| Tetris | A and D move the piece, Space rotates it, and S speeds its fall. |
| Cave Explorer | W, A, S and D move. Space carries or drops crates. Left Ctrl restarts the current puzzle. |
| Mini Lights Out | Open **Keypad controls**. Each position on the 4×4 pad corresponds to a lamp. Press and release the key for a lit lamp to toggle it and its neighbors. |
| Dino Run | Space starts the game and jumps over obstacles. |
| Corax+ and Flags | Select a diagnostic to run it and read the result screen. |
| Keypad | Open **Keypad controls**. The 4×4 pad can hold several hex keys at once. Switch to **Key up** to release one or **Release all** to return to neutral. |

Sneak to leave your seat. Losing a rider pauses the game and clears the held keys. Seated players control pause, resume and reset. Spectators can watch the same screen. A resource reload preserves the current cartridge, guest memory and picture, then leaves the game paused. Near its saved position, an operator can run `/function chip8:repair` to rebuild a damaged cabinet or `/function chip8:remove` to take it down. There is one cabinet per installed pack.

Cave Explorer and Mini Lights Out use amber pixels on an ochre background. Dino Run uses dark green pixels on a mint background. The screen applies these two-color palettes when you select a game.

For a dedicated local playground with the pack already installed, run `./scripts/play`. The optional development client uses JDK 25 and Fabric Loom, opens a flat world and places the cabinet. `--offline` uses the local Gradle cache. Ordinary multiplayer installations only need the ZIP.

## Add a downloaded ROM

To add a game called `MyGame.ch8`, run these commands from the project directory.

```sh
cp "$HOME/Downloads/MyGame.ch8" roms/
./scripts/build
```

Replace the world's `datapacks/Chip8.game.zip` with the newly built `.lake/build/datapack-zips/Chip8/Chip8.game.zip` and run `/reload`. Right-click the existing cabinet, choose **MyGame**, then **Seat 1**. If you use the dedicated playground, `./scripts/play` builds and installs the pack when you launch it.

Each `.ch8` file adds a menu button. By default, right-click the cabinet from your seat and use **Keypad controls** to press and release any of the sixteen hex keys. For movement controls, put a JSON file with the same stem beside the ROM. For example, `roms/MyGame.json` below maps left, right, and jump (usually A, D, and Space) to guest keys 4, 6, and 5. Use the key numbers from the game's instructions.

```json
{
  "title": "My Game",
  "profile": "chip8",
  "keys": {"left": 4, "right": 6, "jump": 5}
}
```

`title`, `profile`, and `keys` are optional. The available actions are `forward`, `backward`, `left`, `right`, `jump`, and `sprint`. Hex A–F are written as JSON numbers 10–15. An empty mapping selects the full on-screen keypad. Rebuild after changing a ROM or its settings. A filename identifies the local cartridge across additions and menu reordering. Reset or reselect a cartridge to boot an updated image.

Use a 64×32 CHIP-8 program that loads at `0x200` and fits in 3,584 bytes. The `chip48` and `schip` profiles change CPU quirks for compatible low-resolution programs. High-resolution drawing and extension opcodes such as scrolling require a different interpreter.

## Execution

Lake verifies the ten bundled cartridges against their SHA-256 digests and embeds their bytes and any local ROMs in the loader. Selecting a cartridge loads its fonts into low memory, places its bytes at `0x200` and resets the VM. The same decoder handles every cartridge. For example, the first opcode in David Winter's Space Invaders is `1225`, so the next fetch begins at byte address `0x225`. The compatibility profiles select shift operands, the jump-offset register and index advancement for bulk transfers. Guest faults retain the offending program counter. [VM](Chip8/VM.lean) · [Cartridge manifest](assets/roms.lock.json) · [Sources and credits](NOTICE.md)

One active Minecraft tick samples the two seats and advances three virtual timer frames. The CPU can retire up to 48 instructions and request up to 48 sprite rows per tick. A draw that exceeds the remaining row budget resumes at its original PC. Delay and sound timers continue while `Fx0A` waits for a new press and release.

The framebuffer uses 256 bytes. A sprite row touches at most two bytes. Drawing marks rows for the renderer, which compares them with the last displayed bytes and publishes changed rows to fixed text displays. A byte selects an eight-pixel span from the active display palette. A palette change redraws the entire screen. The rendered screen, seats, controls and case use vanilla entities. [Renderer](Chip8/View.lean) · [Input and menus](Chip8/Input.lean)

## Reproduce the compiler measurements

```sh
./scripts/gametest
./scripts/gametest --stack
lake build +Chip8:datapackReport
./scripts/play --smoke --offline
```

The native suites require JDK 25, jq, ripgrep and the server JAR in `minecraft-26.3.lock.json`. They use the sibling Oria server cache by default. Set `CHIP8_JAVA` or `CHIP8_SERVER_JAR` to select another local installation of the pinned version. The graphical smoke accepts `CHIP8_JAVA_HOME` and uses a fresh world on each run.

The cabinet suite installs the playable ZIP. It checks actual menu packets, player input, independent seat ownership, disconnect and rejoin, reload and scene repair. It reads all 2,048 pixels from the world entities and checks that palette changes redraw even a blank frame. It exercises a walk in Cave Explorer, a legal move in Mini Lights Out, and a jump in Dino Run. Corax+ and Flags must match their upstream final screens, and Keypad must pass its down, up and wait-for-release paths. A separate test pack exposes single-step entries for comparison with 67 independent Octo checkpoints over 27,887 guest instructions. The GUI smoke captures the menu, Space Invaders and both Pong seats in the real client, and measures the rendered aspect ratio from its screenshots.

| Measured quantity | 128 registers | 6 registers, ordinary values spilled |
|---|---:|---:|
| Command lines in the generated pack | 2,390 | 3,696 |
| Highest tick quota in the measured replay | 19,405 | 42,020 |
| Active tick with one changed row | 4,134 | 9,018 |
| Active tick with unchanged pixels | 3,201 | 7,093 |
| Paused tick with players present | 313 | 643 |

The native server limit in these runs was 65,536 quota units. These peaks describe the exercised traces. Each run retains its packs, server logs and XML reports under `.lake/gametest.*/`. The VM suite also writes `vm/opcode-costs.json` with execution counts, total quota and maximum step quota for each ROM and opcode family. Those measurements include the single-step entry wrapper. The cabinet measurements include input, scheduling and rendering.

In the 128-register Space Invaders replay, 873 of 12,288 instructions were sprite draws. They used 370,872 of 1,266,476 single-step quota units. That gives changes to `VM.draw` and dynamically indexed NBT access a repeatable workload independent of the display entities.
