# Cartridge credits

The build reads each ROM as bytes and checks its SHA-256 digest before compiling the cartridge loader. The source locations and identifiers live in [assets/roms.lock.json](assets/roms.lock.json).

- The single-player Pong image is the [Pong (1 player) copy in dmatlack/chip8](https://github.com/dmatlack/chip8/blob/master/roms/games/Pong%20%281%20player%29.ch8).
- Pong 2 and Space Invaders 0.91 are David Winter's versions. Tetris is Fran Dachille's 1991 version. The three images come from [David Winter's CHIP-8 2.2.0 collection](https://www.pong-story.com/chip8/).
- Timendus supplies the Corax+, Flags and Keypad diagnostic programs under GPLv3. The original Octo programs, includes, and build instructions are in the [v4.2 source release](https://github.com/Timendus/chip8-test-suite/tree/v4.2). See [Timendus-LICENSE.txt](assets/Timendus-LICENSE.txt).
- Cave Explorer by John Earnest, Mini Lights Out by tobiasvl, and Dino Run by André Moreira (Andrezinrc) come from the [CC0 CHIP-8 Community Archive](https://github.com/JohnEarnest/chip8Archive/blob/761e3ffc63f43e6a849e80714122feff2afca208/Readme.md#licensing). Cave Explorer and Dino Run use the archive's display colors. Mini Lights Out uses Octo's default colors.
- The guest fonts come from John Earnest's [Octo emulator](https://github.com/JohnEarnest/Octo/blob/9996bc9efc72bc2ef816f342a384a4d31efb15a2/js/emulator.js). The same pinned emulator supplies the independent test traces. See [Octo-LICENSE.txt](assets/Octo-LICENSE.txt).
