# Spider neural locomotion

A shared neural controller drives the six- and eight-leg Spider rigs in Minecraft Java 26.3. Both inference and evolutionary training run on the vanilla server. The same `Spider.game.zip` includes the [procedural walkers](README.md). Use the ZIP built from this revision.

![Untrained, transferred and in-game trained policies on the flat course](docs/learning.gif)

The animation uses body and joint transforms from the shipping ZIP's GameTest runs. The camera tracks each walker. The counter measures displacement along world +Z. Green marks load-bearing tips in the trace. The roaming walker keeps its original materials.

## First walk

Install the ZIP in the world's `datapacks/` folder, run `/reload`, and find a flat area with at least 35 clear blocks to the south. Face south (+Z) and run `/function spider:neural/help` for clickable controls. Functions require command permission.

1. Run `/function spider:neural/spawn`. A six-leg walker appears four blocks ahead, using the Python flat-ground checkpoint.
2. Run `/function spider:leg/1` to lift the left front leg. The other legs continue to run the network. Toggle the same leg again to restore it.
3. With the leg still disabled, run `/function spider:neural/adapt`. The walker holds its pose while the server tries new weights on a virtual flat floor. Nearby players see the round, best score and number of improvements in the action bar.
4. After 48 pairs, the walker resumes using the best weights. Use `/function spider:neural/save` to keep them in the world's checkpoint slot.
5. Use `/function spider:remove` to remove the closest walker. The separate save slot survives removal.

## Watch a search

Face south (+Z) in an open area and run these commands. The second one tells the spider how to move after training.

```mcfunction
/function spider:neural/spawn
/function spider:follow
/function spider:neural/train_live
```

Leave a level 7 × 7 area clear around the walker. Stand about six blocks north of its centre, face south and look down. A slightly elevated viewpoint makes it easier to compare foot placement. The full-size model hides while the two miniatures run side by side. The readouts face north from the far end.

![Two miniature spiders running on the horizontal deepslate track](docs/live.gif)

Each 3 × 6 lane alternates polished deepslate with deepslate tiles. Colored inlays mark the start and the edges. Sea lanterns mark the far end. These are temporary block displays, so they leave your world untouched and have no collision. The two rear plates, sensor and hood come from the [existing robot model](assets/robot.json). All three axes use the same scale, with the simulated floor at the top of the tiles. Long or sideways runs stay within the display bounds while scoring uses the full trajectory.

The first second measures the baseline on both sides. After that, blue **BEST** on the left runs the current best weights while pink **TRIAL** on the right runs a new candidate. Both start at the same pose and restart every 40 simulated steps. Green tips carry weight, yellow tips swing, and red tips belong to disabled legs. The numbers behind each lane show the score so far, horizontal speed in simulated blocks per second, and the number of supporting feet.

The top line reports completed pairs, the best final score and the number of pairs that improved it. Each bar in **GAIN** shows the best improvement over the initial score after one pair, quantized to eight heights. The graph saturates near a score of eight for a fresh search. The optimizer always uses the full score.

Use `/function spider:neural/adapt_live` to test a change such as disabling a leg. Use `/function spider:neural/cancel` to discard a search. Finishing, cancelling, replacing a search, changing controllers and removing a walker clear its track. The real walker holds still during training and reappears in its selected movement mode when the search ends. The animation above samples six trials from the server's display data. The replay uses an external camera, illustrative stone patterns and repositioned labels. Minecraft supplies the actual block textures in game.

## Follow a player

![An evolved spider turns back towards a player and follows a moving target](docs/follow.gif)

`/function spider:follow` keeps the active neural model, including a newly evolved or restored model. The nearest non-spectator player in the same dimension supplies the horizontal target. The walker slows as it approaches, stops near 2.3 blocks, and starts again beyond 2.9 blocks at normal scale. Without a target it settles. A procedural walker keeps its procedural follow behavior.

The yellow dot is the player. The replay starts with the player six blocks directly behind the spider. The player then changes sides and walks south. The blue trace follows the body of the model trained in Minecraft. The arrow shows its heading. The replay runs at twice the simulated speed.

The network supplies the foot strokes. A programmed steering layer expresses velocity in the body frame, scales stride length and redirects part of each stroke tangentially for turning. Only loaded feet supply propulsion and yaw torque. With zero friction a stationary walker cannot turn or approach. Following has no path planning, obstacle avoidance or special handling for a player on a different floor.

## Commands

All commands in this table share the prefix `/function spider:neural/`. Actions target the nearest loaded Spider within 96 blocks. The marker must stay in ticking chunks. Each walker owns its weights, controller memory, and any in-progress search. Multiple walkers share the existing round-robin scheduler.

| Suffix | Effect |
| --- | --- |
| `spawn`, `octopod`, `robot` | Spawn a six-leg or eight-leg bare walker, or the six-leg robot, with the transferred model |
| `enable` | Enable the learned gait on an existing walker and reset its clocks. A walker without a model gets the flat checkpoint. |
| `disable` | Cancel training and hand control back to the procedural gait, retaining the model |
| `initial`, `pretrained` | Load the untrained seed-73 weights or the selected Phase 2 checkpoint and start walking |
| `train` | Start a seeded, 48-pair search from the random weights and a resting stance |
| `adapt` | Search around the current weights from the current posture, velocity, phase, contact pattern and leg mask |
| `train_live`, `adapt_live` | Run the corresponding search with two miniature walkers, a horizontal track and a fitness history |
| `cancel` | Discard the pending search. Only a completed search replaces the active model. |
| `save`, `restore` | Save the active model to the single world slot, or apply that checkpoint to the nearest walker. This can transfer a model between leg counts. |
| `ice`, `dry`, `frictionless` | Select tangential friction 0.18, 0.95 or 0. Use a fresh, stationary walker for the zero-friction control. |
| `status` | Show model source, controller flag, search progress, supports and +Z speed of the full-size walker |

Use `spider:stop` to settle the feet, `spider:forward` for straight walking or `spider:follow` for pursuit. Selecting a procedural gait, surface grip, rider control, fleeing or a waypoint switches back to the procedural controller. Use `neural/enable` to resume learned walking. Model selection and restoration initialize dry friction. Set the leg mask and friction before starting a search. The search captures those settings when it starts.

## Implementation

[Policy.lean](Spider/Policy.lean) imports two length-checked vectors from [weights.json](assets/policy.json). The selected six-leg policy was trained in MuJoCo using CMA-ES with seed 73. The first 99 parameters describe a shared 12 → 6 → 3 ReLU network with bounded outputs. Six phase offsets, one frequency parameter and one contact correction gain complete the oscillator controller. The eight-leg rig interpolates the two inner rows. Disabled legs leave the contact and coupling graph. The actor reads one snapshot of all legs before updating any of them.

The inputs are row, side, contact, neighbor contact average, estimated hip sweep, heading sine, two velocity components, two tilt components and oscillator sine and cosine. The game maps world +Z to forward and +X to left. It approximates hip sweep from the previous local target and uses 20 Hz oscillator steps. The target filter coefficient 0.7084 equals two applications of the Python 40 Hz filter with a fixed command.

[Locomotion.lean](Spider/Locomotion.lean) maps the outputs to forward, outward and vertical strokes. Each foot samples the existing [terrain clipper](Spider/Terrain.lean). A bounded height correction lets feet on different levels keep cycling. Vertical springs supply support. The tangential displacement from the previous foot anchor supplies a horizontal impulse capped by friction times load. The body integrates those impulses, drag, gravity and attitude reactions. A body-segment cast checks obstructions, and Spider's existing IK and display code realize the pose. This branch skips the procedural target-velocity controller.

This is a reduced contact model. The actor commands compliant feet and IK follows those targets. The game does not integrate MuJoCo's individual joint torques, link masses or self-collisions. A disabled leg folds and ceases to transmit forces. The height correction is programmed. The learned policy has no terrain camera, navigation objective or wall-climbing training.

### Evolution in the datapack

[Evolution.lean](Spider/Evolution.lean) uses a mirrored (1+2) evolution strategy. This keeps storage linear in the 107 parameters. The server first measures a baseline, then evaluates a positive and negative perturbation of the same parent. Both candidates start from the same captured state. Each round retains the highest-scoring candidate including the parent. The native random sequence is reset per round so concurrent searches cannot consume one another's draws. Training is deterministic for a given initial state on the tested server.

Each rollout measures 40 simulation steps. The score is progress along +Z minus lateral error, posture, height, loss of support, foot sliding and action-change costs. Trials run on a synthetic level floor using the walker's scale, friction and disabled legs. Training in a stairwell still optimizes the flat-floor task. Both modes run one baseline and 96 candidates.

| Mode | Steps per candidate update | Updates | Time with one walker at 20 TPS |
| --- | ---: | ---: | ---: |
| `train`, `adapt` | 10 | 388 | 19.4 s |
| `train_live`, `adapt_live` | 2 | 1,940 | 97 s |

Fast training skips raycasts, IK and drawing. [TrainingView](Spider/TrainingView.lean) advances a separate copy of the incumbent alongside the challenger. The two lanes use the walker's joint solver and [bone transforms](Spider/Render.lean) after each pair of physics steps. This keeps rendering independent of the score. Only the current states of the two lanes are retained.

Weights live at `data.brain.w` on the root marker. The pending search is stored at `data.study`. The world checkpoint is `storage spider:learning checkpoint`. For example, inspect the final training score with `/data get entity @e[tag=spider.root,sort=nearest,limit=1] data.brain.fitness`.

## Native results

![Matched left-front leg intervention with and without adaptation](docs/adaptation.gif)

These are paired trials on the pinned Java 26.3 GameTest server. After 40 identical warm-up steps, the left front leg was disabled at the same pose. The right-hand trial ran the 48-pair search before continuing. The animation omits the training interval. Both views use solved server poses. The lifted leg is highlighted in coral.

| Trial | Walker steps | Forward travel | Lateral drift |
| --- | ---: | ---: | ---: |
| Random initialization | 100 | −0.22 blocks | +0.15 |
| Transferred six-leg model | 100 | 13.28 blocks | −0.37 |
| Trained in game from the random initialization | 100 | 23.57 blocks | −0.07 |
| Left front disabled, frozen | 70 | 8.67 blocks | −0.18 |
| Left front disabled, adapted | 70 | 15.33 blocks | −0.35 |
| Transferred eight-leg model | 64 | 4.53 blocks | −0.14 |
| Transferred six-leg robot | 64 | 8.45 blocks | −0.25 |

The transferred model climbed a half slab and the following ledge, gaining 0.96 block in 120 steps. Holding still for 40 steps and walking without friction for 60 steps both produced zero horizontal travel to five decimal places. These are seeded demonstrations on specific courses. The faster flat-ground result gives no guarantee about other terrain, initial poses or physical efficiency.

The first 24 clock and motor values agreed with the Python policy within 0.000018. Fast and live training from scratch produced identical 107-parameter checkpoints. Fitness rose from −0.94823 to 7.13370 with 23 accepted improvements in 48 pairs. The trained walker had three airborne frames in the 100-step straight walk. The 95th percentile IK residual was 0.00876 block.

On the two-stage pursuit course, the transferred and in-game trained six-leg walkers settled 2.24–2.31 blocks from the target. The eight-leg walker and the robot settled 2.27–2.33 blocks away. The zero-friction test measured no horizontal movement or yaw from rest. The spectator-only test verified that the walker stopped seeking.

One arm64 macOS run measured the shipping tick function on a single six-leg walker. These timings exclude other server work and client rendering.

| Workload | Peak command quota used | 95th percentile per update |
| --- | ---: | ---: |
| Fast training from scratch | 6,837 | 6.58 ms |
| Live training from scratch | 13,690 | 11.03 ms |
| Walking with the evolved model | 6,179 | 4.54 ms |

## Reproduce

Use the [Spider build prerequisites](README.md#build-and-verify). From this directory run `scripts/gametest --neural`. The suite checks the Python action fixture, joint limits, display transforms, the contact controls, non-decreasing fitness, training isolation, damage adaptation, model persistence across walkers, cancellation, live ticks and the terrain course. The examples repository's `scripts/ci Spider` also runs the original walking and terrain suites and stages `dist/Spider/Spider.game.zip`.

The test prints a disposable directory containing `learned.json`, `preview.json` and `pursuit.json`. Use `python scripts/preview_policy.py <directory>/learned.json` for the flat and damage comparisons, and `python scripts/preview_live.py <directory>` for the live track and pursuit replays. They use NumPy, Matplotlib and Pillow. To regenerate the policy and first-step fixture, run `python scripts/policy.py ../../neural_demo/spider` using the Phase 2 Python environment. Python is optional for playing and training.
