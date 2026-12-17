# Neural cellular growth

Train a 31-parameter neural cellular automaton in vanilla Minecraft Java 26.3, then grow branches around obstacles in a plane or a volume. The server runs both training and inference using Oria-generated functions and float providers. The ZIP includes a ready-to-use model.

![Two projections of native GameTest traces after training for 64 updates](docs/growth.gif)

These are visualizations of the two server runs after **in-game training**. The animation aligns generation numbers and colors disconnected tissue gray for analysis. At step 51 a barrier cuts all six routes in each board. Both boards subsequently reconnect. The in-game view uses block displays, with emerald blocks for all tissue, a redstone block for each root, yellow froglights for the sources, and polished deepslate for obstacles.

## Play

Install `Nca.game.zip` in a world's `datapacks/` folder, run `/reload`, and stand on open ground facing south (+Z). Use an account with permission to run functions. The board starts six blocks south and one block above your feet. Move back to see the whole structure.

1. Open the clickable controls with `/function nca:help`.
2. Run `/function nca:infer` for a 13 × 10 plane, or `/function nca:infer3d` for a 7 × 8 × 7 volume. Wait for the branches to reach the six lights.
3. Run `/function nca:wall`. The barrier stays in place while the branches find new routes. Try `/function nca:clear_wall`, then `/function nca:cut` to watch regrowth through the gap.
4. Run `/function nca:stop` to remove the displays and free the session. World blocks stay untouched.

There is one shared session and one named checkpoint per world. Keep the anchor and the display area loaded. A board outside loaded chunks waits for the player to return. Stop the session before disabling the pack. Commands use the `nca.anchor` and `nca.cell` entity tags.

## Train and reuse a model

Use `/function nca:save` first if you want to keep the current model. The following sequence starts from untrained weights.

```mcfunction
/function nca:train
```

Stay near the starting position. The action bar shows the number of completed updates, the last normalized loss and the remaining updates. Each update needs seven server ticks. A full run takes 448 ticks, about 22.4 seconds at 20 TPS. When the remaining count reaches zero, run these commands separately.

```mcfunction
/function nca:save
/function nca:infer3d
```

The active model lives in command storage. Inference reads its current weights and leaves the optimizer intact. Starting another mode during an update discards the incomplete rollout and uses the last completed model. The load hook initializes only a new installation.

| Function under `nca:` | Effect |
| --- | --- |
| `train` | Reset to the seed-24 initialization, reset the pack's lesson random sequence, train 64 updates |
| `train_more` | Start another 64 updates from the active weights and moments |
| `initial` / `pretrained` | Stop and select the untrained or bundled Python checkpoint, with zeroed Adam state |
| `save` / `restore` | Copy the current model into the single save slot, or stop and restore its weights, moments, bias corrections and update counter |
| `pause` / `resume` | Freeze a partial sweep, or continue it. A completed run gets a new budget. |
| `step` | Finish one optimizer update or one board generation, then pause |
| `status` | Read training progress or board state. Modes 0, 1, 2 and 3 mean idle, training, plane and volume. |
| `stop` | Clear the active session while keeping the model and save slot |

Inspect the last complete model with `/data get storage nca:lab model`. The save slot excludes the partial tape, board and random sequence. Training loss varies with the sampled layout. The root flux is instantaneous flow and can briefly exceed the number of lights.

### Edit individual cells

Stand inside a display cell and run `/function nca:light`, `nca:root`, `nca:rock` or `nca:erase`. A second root uses the same local rule. The board's lower corner is a marker, so an operator can also address cells from it. For example, place a light at X=2, Y=6, Z=0.

```mcfunction
/execute at @e[type=minecraft:marker,tag=nca.anchor,limit=1] positioned ~2 ~6 ~ run function nca:light
```

Edits resume growth and commit at generation boundaries, up to four queued operations at once. The default budget is 96 generations. The plane advances every tick and the volume takes four ticks per generation. An edit during a partial volume pass waits for the next pass.

## Model

[Rule.lean](Nca/Rule.lean) implements the local update. Each cell stores signal, flow and visible occupancy. The network scores each open face with a shared 3 → 6 → 1 ReLU model and normalizes the scores with a masked softmax. The three inputs are relative neighbor signal, clamped neighbor flow and relative self signal. A learned sigmoid coefficient interpolates between mean and peak signal, followed by 0.77 attenuation. Each light injects one unit per generation. A cell grows from adjacent tissue when incoming flow exceeds 0.32. The imposed contact and threshold rules are separate from the differentiable objective.

[Storage.lean](Nca/Storage.lean) uses Oria's `NumberProvider.Calc` and typed NBT paths. Number providers need static indices. Rotating a padded list brings each cell to index zero with fixed positive and negative offsets to its neighbors. Every sender finishes before any flow is replaced. Both passes restore the canonical order. [Board.lean](Nca/Board.lean) publishes only changed displays.

[Train.lean](Nca/Train.lean) specializes differentiation for this recurrence. Each update samples one new 5 × 5 problem with a root and three lights. It unfolds 14 steps, records the activations and softmax shares, then sweeps backward for 14 steps. Signal depends only on the mixing parameter, so its derivative travels forward alongside the signal. The flow adjoints travel backward through time. The cost rewards root delivery, with a non-root penalty of `0.055q + 0.025(1 − exp(−4q))` at flow `q`. Normalize by 42, clip the global gradient norm to one, and apply bias-corrected Adam with learning rate 0.06. The small lessons keep the tape and tick cost bounded. The bundled weights came from the larger Python experiment using batches of five 10 × 13 boards and 42 steps.

## Build and test

With the [sibling Oria checkout](../README.md#play-from-source), Lean and JDK 25 installed, run from this directory.

```sh
lake build +Nca:datapackZip
scripts/gametest
python3 ../play.py ./ --offline
```

The standalone archive is `.lake/build/datapack-zips/Nca/Nca.game.zip`. From the examples root, `scripts/ci Nca` runs the shipping ZIP on the pinned server and stages it in `dist/Nca/`.

[GameTest](integration/Acceptance.java) checks the first loss, all 31 gradients and the first Adam update against [PyTorch fixtures](integration/reference.json). It verifies the display positions and materials, edits, pausing, single stepping, checkpoint restoration, automatic tick delivery and cleanup. It also trains 64 updates on the server and checks face connectivity before, immediately after and well after inserting a barrier. In 3D, symmetric detours can differ with Float32 reduction order. The test requires all nine sampled grids to match one consistent reference trajectory among the six permutations of spatial axes, with root flux within 0.0002.

A local arm64 Java 26.3 run measured these times for the pack's tick function, including command dispatch. World simulation and client rendering are outside the interval.

| Workload | Tick calls | Median | P95 | Peak quota |
| --- | ---: | ---: | ---: | ---: |
| 64 training updates including two paused calls | 450 | 7.37 ms | 10.40 ms | 11,481 |
| Plane using those weights | 98 | 7.92 ms | 9.31 ms | 12,675 |
| Volume using those weights | 392 | 3.90 ms | 17.16 ms | 15,022 |

The maximum absolute gradient difference on the first lesson was 5.96e-8 before normalization. The maximum first-update weight difference was 4.18e-7. At generation 50, root flow on the plane rose from 0.145 with the initial weights to 6.000 after training. This experiment covers the supplied layouts. Long detours can attenuate the signal below Float32's normal range.

The optional [reference exporter](scripts/reference.py) accepts the original Python experiment directory containing `experiment.py` and `results/rule.json` and refreshes the two JSON fixtures. The optional [preview renderer](scripts/preview.py) takes the GameTest run's `native.json` and writes the animation above. The server needs neither Python nor a client mod.
