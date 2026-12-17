# Spider

[Neural locomotion](NEURAL.md) adds a learned gait and on-server evolution to
the same pack. On open, level ground, face south and run
`/function spider:neural/help` for the training and walking controls. Try
`/function spider:neural/spawn`, `/function spider:follow` and
`/function spider:neural/train_live` to watch two miniature walkers on a
horizontal deepslate track. Stand north of the start line and look down.

Procedural walkers for Minecraft Java 26.3, built with Oria. The datapack includes its collision geometry, inverse kinematics, gait controller, rider controls and block-display models. Install [Spider.game.zip](https://github.com/CAIMEOX/datapack/releases) in a world's `datapacks` directory and run `/reload`. All commands below use vanilla functions.

Stand on an open patch of level ground and run `/function spider:spawn_octopod` for the legs-only spider or `/function spider:spawn` for the robot. The walker appears four blocks ahead and follows the nearest player. Step to one side to watch it turn and replant its feet. Use `/function spider:ride` nearby, steer with the movement keys and look around to turn. Sneak to dismount.

The octopod and hexapod use three equal-length links per leg. The netherite segments narrow from 4.5/16 to 3/16 to 1.5/16 block. The roots lie along the centre line, with a −20° hip offset and two forward-bending hinges. Both presets support walking, galloping, riding, surface grip and individual leg controls.

![Eight netherite legs in the Minecraft 26.3 client](docs/octopod.png)

![An eight-legged robot walking across grass in the Minecraft 26.3 client](docs/spider.png)

## Controls

Movement commands address the closest loaded walker within 96 blocks of the execution position. A rider takes priority over autonomous movement.

| Function | Effect |
| --- | --- |
| `spider:spawn_octopod` / `spider:spawn_hexapod` | Eight or six tapered legs around an invisible centre, each with three articulated links |
| `spider:attach_octopod` / `spider:attach_hexapod` | Place the legs-only walker on the surface under the crosshair, with grip enabled |
| `spider:spawn` / `spider:spawn_hex` | Robot with a torso and eight or six four-link legs |
| `spider:spawn_large` / `spider:spawn_large_hex` | Robot rigs at 1.5× scale |
| `spider:attach` | Aim at a nearby wall, floor or ceiling to place a stationary eight-leg walker with grip enabled |
| `spider:forward` | Walk along the robot's heading. On a newly attached wall walker this is up the wall |
| `spider:stop` | Brake and settle in place |
| `spider:walk` / `spider:gallop` | Select the walking or galloping gait |
| `spider:follow` / `spider:flee` | Follow the nearest player with the current controller, or switch to the procedural gait and flee |
| `spider:point` | Give the robot a waypoint along the player's line of sight, up to 48 blocks |
| `spider:goal` | Set a waypoint at the execution position, e.g. `/execute positioned ~8 ~ ~ run function spider:goal` |
| `spider:ride` | Mount the robot's seat within 12 blocks |
| `spider:grip` / `spider:release` | Track the support plane with adhesion or return to vertical ground scans |
| `spider:leg/1` through `spider:leg/8` | Disable or restore one leg. Pairs run from front to back, left then right. Six-legged rigs use 1–6 |
| `spider:remove` | Dismount the rider and remove this robot, its seat, waypoint and displays |

For a wall trial, stand several blocks from a broad wall, aim at a spot with room for the legs on all sides, then run `/function spider:attach` and `/function spider:forward`. Use `/function spider:release` to let it fall. A waypoint uses the same block shapes as a foot. The sight ray ends at its range limit when it crosses open air.

## Simulation

Spider specializes Oria's `NumberProvider.Calc` to [float expressions stored in named groups](Spider/Math.lean). With `open scoped Oria.NumberProvider.Calc`, a typed bind such as `let l10 : F ← a01 / a00` stores the result once. [The linear solve](Spider/IK.lean) uses that division in four places, each reading the same temporary. Vectors and quaternions store one float per component.

Use `let x := e` to inline an expression at each use. A bind such as `let u ← linear jac` runs a subcalculation and reuses its returned references. Use `output` to write a named field and `publish` to read it back in later expressions. `Number.storage` reads the walker's fields through typed NBT paths, including indices into the leg and pose lists.

- [Scene](Spider/Scene.lean) keeps each body, leg and joint state on its own marker. It rebases all planted positions when the integer anchor moves. A round-robin queue shares the tick budget. One walker runs every tick, and a light frame can admit a second. More loaded walkers share the available updates. Movement pauses at the edge of ticking chunks.
- [Terrain](Spider/Terrain.lean) uses block tags, a static number dispatcher and 336 distinct collision shapes derived from the pinned server. Descending rays take a column path. Oblique rays traverse voxels and clip against the individual boxes. Slabs and straight stairs have direct interval tests. [CollisionShapes.java](scripts/CollisionShapes.java) refreshes the bundled data during development.
- [Contact](Spider/Contact.lean) scans ahead of each leg, expands to eight alternative points at edges and accounts for obstacles. [Gait](Spider/Gait.lean) admits legs in diagonal order, locks planted feet, carries airborne feet with the body and resets a moving foot's arc when its target changes. A short lead stride may release its follower on the landing tick. A foot about to exceed its reach can lift early when two other contacts support the body.
- [Body](Spider/Body.lean) computes slope, support polygon, tipping, height correction, gravity, grip, drag and impact response. [Pilot](Spider/Pilot.lean) handles player input, target braking and separation between walkers.
- [IK](Spider/IK.lean) constrains the swing cone, twist and each hinge. It reuses the previous pose and solves a three-dimensional damped system using up to five Jacobian columns for the legs-only rigs and six for the robots. Each leg has up to 24 iterations. Additional probes and solver retries share estimated work budgets to preserve time for the other legs and drawing.
- [Render](Spider/Render.lean) builds the world transform of every link. The legs-only rigs use 18 or 24 display pieces. The robots use 130 or 162 pieces with baked local transforms. The client interpolates each change over one tick. A stationary robot can update its lights independently.

Collision profiles reflect the server's empty collision context. Position-dependent shapes such as bamboo and pointed dripstone use centered geometry. Moving block entities use static profiles. The walker follows local supports and waypoints. Sharp corners, large gaps and moving surfaces can cause it to lose support. Under high load the solver keeps the best accepted pose, so a foot may momentarily fall short of its target.

## Build and verify

With the [sibling Oria checkout](../README.md#play-from-source), the pinned Lean toolchain and JDK 25 installed, run these commands from this directory.

```sh
lake build +Spider:datapackZip
python3 ../play.py ./ --offline
scripts/gametest
scripts/gametest --terrain
```

Run `lake build +Spider:datapackReport` to inspect expanded formulas in
`.lake/build/datapack-reports/Spider/Spider.game.report.txt`. The JSON report next
to it lists every typed provider. For example, the projection in
[`capsule`](Spider/Gait.lean) occurs six times in a squared vector distance.
The report estimates how many reads and operations a temporary could save in
one evaluation. Each temporary also costs a write. Check the solver's numerical
behavior and measure the full tick before choosing a sharing boundary.

The launcher uses the shared 26.3 client cache. Both test modes run in disposable worlds with the server pinned by Oria. Set `ORIA_SERVER_JAR` and `ORIA_JAVA` to override the local server and Java paths. The walking suite loads the shipping ZIP. The terrain suite uses a test-only entry to compare 2,333 casts against the server clipper and explicit contact-boundary cases.

An arm64 macOS run using OpenJDK 25.0.4 recorded the following results. The timed interval covers one call to the shipping tick function on a headless server, including sensing, body and gait updates, IK and display publication. Samples include JVM warm-up. Client rendering, network delivery and other world work are outside that interval.

| Scenario | Calls | Median ms | P95 ms | Peak command quota | Foot error P95 in blocks |
| --- | ---: | ---: | ---: | ---: | ---: |
| Octopod walking | 48 | 7.12 | 8.70 | 11,319 | 0.0087 |
| Hexapod walking | 48 | 6.19 | 7.90 | 12,514 | 0.0087 |
| Eight-leg robot walking | 48 | 14.19 | 28.62 | 18,566 | 0.0089 |
| Eight-leg robot galloping | 58 | 13.01 | 22.99 | 36,943 | 0.0090 |
| Six-leg robot climbing slabs and a ledge | 94 | 9.82 | 13.09 | 17,434 | 0.0093 |

The test reconstructs each foot from its joint angles with JOML. On the flat course the largest measured foot errors were 0.0101 block for the octopod and 0.0099 for the hexapod. Their planted targets stayed within 0.001 block of the previous world position. In 32 calls the octopod climbed 4.33 blocks up a wall and the hexapod travelled 4.10 blocks along a ceiling. The suite also checks the transform of every netherite segment, rider input, individual leg disablement, mixed ownership, recovery after a fall and automatic tick delivery.

## Credits

The legs-only presets, four-link robot geometry, gait design and constrained solver are adapted from TheCymaera's [minecraft-spider at 56a3f21](https://github.com/TheCymaera/minecraft-spider/tree/56a3f2116c18c70fbddb7afbc9cd0eeb6c95e871). The author permits commercial and noncommercial use and requires substantial changes for resale. [Upstream terms](https://github.com/TheCymaera/minecraft-spider/tree/56a3f2116c18c70fbddb7afbc9cd0eeb6c95e871#license)

The [Bookshelf raycast design](https://docs.mcbookshelf.dev/en/latest/modules/raycast/) informed the voxel traversal approach. The runtime uses the Oria implementation and data shipped in this pack.
