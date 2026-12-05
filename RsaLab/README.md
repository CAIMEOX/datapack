# RSA Lab

RSA Lab is a 256-bit educational RSA implementation compiled from Oria to Minecraft
Java 26.3 / DP121. Multiplication, modular exponentiation, candidate generation,
probable-prime testing, key construction, encryption, and decryption execute inside
the datapack. Host big integers are used for verification, not runtime key generation.

The arithmetic uses radix 32768, with eighteen little-endian I32 digits for public
numbers. A 256-bit value has only one significant bit in its last digit. Products
and Montgomery reduction use explicit extra carry words in private scratch storage.
Lean's host `Nat` and the Java test oracle already support big integers, but neither
is an Oria runtime arithmetic type. The target therefore uses a small fixed-width
kernel over Oria I32, fixed scoreboard tables, native NBT buffers and checkpointed tasks.

This is a mathematics demonstration. A 256-bit modulus, a 31-bit reproducible random
state, fixed Miller–Rabin bases, and variable-time raw RSA do not provide cryptographic
security. It has no OAEP or PSS encoding. Private material is visible to the server
operator and remains in the world's native storage.

## Build

This standalone Lake project requires the local `../../oria` checkout and the pinned
Lean toolchain.

```bash
lake update
lake build rsaZip
```

Install `.lake/build/datapacks/rsa-lab.zip` directly under the world's `datapacks/`
directory and reload. The `rsaZip` target runs the native driver and uses Oria's
`Artifact.writeZip`; archive export requires Python 3. To inspect loose commands,
run `lake exe rsa-lab output/rsa-lab` with a new or empty destination. Both formats
support the six-register configuration, for example
`lake exe rsa-lab output/rsa-lab-stack.zip stack`. To deploy the same program under
a different namespace, use `lake exe rsa-lab --namespace rsa_moved output/rsa-moved.zip`;
its public entries, mailbox, text codec and scratch storage all follow that namespace.
Install one variant at a time.

### Quick-start Minecraft

```bash
./scripts/play
```

The launcher builds `rsaZip`, installs it in a dedicated Minecraft 26.3 development client,
and creates or reopens the creative, peaceful `RSA Lab` flat world under `.lake/play`.
Press **T** for clickable keygen, edit-text, encrypt, copy-ciphertext, decrypt, read, and
status commands. Wait for both statuses to be `2` between jobs. Keys and world data survive
relaunches; the launcher refuses to replace the datapack while this world is open.
The helper mod only configures the development client; all RSA calculations run in the
compiled vanilla datapack.

Fabric Loom reuses the Gradle cache, following the LinkTiles playground. Use `--online` on
the first launch if dependencies need downloading. Set `RSA_JAVA_HOME` to a JDK 25
installation when needed.

```bash
./scripts/play --prepare-only  # Build the pack and client without opening a window
./scripts/play --smoke         # Verify a two-block text roundtrip, save a screenshot, and exit
```

The smoke run reuses the world's key, or generates one when absent. It writes a demonstration
message and ciphertext to the normal input/output mailboxes. Its status is recorded in
`.lake/play/play-status.json`, screenshot in `.lake/play/screenshots/rsa-lab.png`, and launch
log in `.lake/play/launcher.log`. Ordinary launches leave the client open for experimentation.

## Encrypt a string in game

Run these commands in Java Edition chat with command privileges. Submit one job at a time.
After each `/function`, wait for **both** status queries to return `2` before the next step:

```mcfunction
/scoreboard players get #task.status rsa_lab.oria
/data get storage rsa_lab:state output.status
```

1. Generate a teaching key. The seed makes the demonstration reproducible.

   ```mcfunction
   /data modify storage rsa_lab:state input.seed set value 1
   /function rsa_lab:keygen
   ```

2. Write an NBT string and encrypt it. The ciphertext is published as one compound.

   ```mcfunction
   /data modify storage rsa_lab:state input.text set value "Hello from Minecraft!"
   /function rsa_lab:encrypt-text
   ```

3. Copy that compound unchanged and decrypt it using the same key.

   ```mcfunction
   /data modify storage rsa_lab:state input.ciphertext set from storage rsa_lab:state output.ciphertext
   /function rsa_lab:decrypt-text
   ```

   After completion, `/data get storage rsa_lab:state output.text` returns the NBT string
   `"Hello from Minecraft!"`. Application status `3` means failure; the preceding successful
   ciphertext or plaintext remains published. The server operator can read these storage paths.

The text interface accepts **0 through 4096 ASCII bytes**, including NUL, newlines, quotes,
and backslashes. Non-ASCII input fails. Each run splits the string into consecutive blocks of
up to 31 bytes and prepares the key modulus once. A block is a big-endian unsigned integer;
every 31-byte block fits below a generated 256-bit modulus. Each encrypted integer is stored
as the same 18 little-endian limbs as the numeric interface. The wire format is
`{length: <byte count>, blocks: [<cipher block>, ...]}`; the length restores leading NULs,
and the empty string is `{length: 0, blocks: []}`. This raw RSA format exposes the length
and equal blocks and does not authenticate the message.

Conversion is linear in the byte count. A fixed ASCII table maps a one-character NBT
compound to its code; a bit buffer emits 15-bit limbs without multiplying a whole large
integer per character. The inverse reads each limb once. It assembles decoded pieces in
three 16-way passes using the game's [SNBT hexadecimal escapes](https://feedback.minecraft.net/hc/en-us/articles/35298208390797-Minecraft-Java-Edition-1-21-5-Spring-to-Life).
Only table-generated escape sequences are joined; a quote, backslash, NUL or newline in
the message becomes output data. Both text tasks publish once, after the last block.

## Native interface

Public documents share the storage ID `rsa_lab:state`:

| Path | Contract |
| --- | --- |
| `input.modulus` | Odd integer greater than one, at most 256 bits |
| `input.left`, `input.right` | Eighteen digits, each in 0..32767; operands below the modulus |
| `input.exponent` | Unsigned exponent of at most 256 bits |
| `input.message` | Integer representative below the generated modulus |
| `input.text`, `output.text` | Plaintext NBT String for text encryption and decryption |
| `input.ciphertext`, `output.ciphertext` | Framed text ciphertext, copied whole |
| `input.seed` | Reproducible keygen seed in 1..2147483646 |
| `output.value` | Last successfully published numeric result |
| `output.status` | 0 initial, 1 running, 2 completed, 3 application failure |
| `output.candidates`, `output.rounds` | Keygen progress counters |
| `output.multiplications` | Number of completed Montgomery multiplications |
| `key.n`, `key.p`, `key.q`, `key.d` | Generated key components |
| `key.ready` | One after successful key publication; public exponent is always 65537 |

Each RSA representative is a native list of exactly eighteen Int tags, lowest digit first.
For example, the integer 42 is `[42,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]`.
The input mailbox is copied into private storage when the task starts. Changing it
after that point does not affect the current computation. A queued task begins on
the next tick; submission itself is not an input-snapshot boundary.

Exported functions submit asynchronous tasks:

| Function | Operation |
| --- | --- |
| `rsa_lab:montgomery` | `left * right * R^-1 mod modulus`, where `R = 32768^18` |
| `rsa_lab:modpow` | `left ^ exponent mod modulus` |
| `rsa_lab:public-power` | `left ^ 65537 mod modulus` |
| `rsa_lab:prepare` | Compute `R^2 mod modulus`, for measuring modulus setup |
| `rsa_lab:prime` | Find one 128-bit probable prime from `input.seed` |
| `rsa_lab:keygen` | Generate two 128-bit probable primes and construct a 256-bit key |
| `rsa_lab:encrypt` | `message ^ 65537 mod key.n` |
| `rsa_lab:decrypt` | `message ^ key.d mod key.n` |
| `rsa_lab:encrypt-text` | `input.text` → `output.ciphertext` |
| `rsa_lab:decrypt-text` | `input.ciphertext` → `output.text` |

Example:

```mcfunction
data modify storage rsa_lab:state input.seed set value 1
function rsa_lab:keygen
scoreboard players get #task.status rsa_lab.oria
data get storage rsa_lab:state output
data get storage rsa_lab:state key
```

After keygen finishes, set `input.message` and call `rsa_lab:encrypt`. Copy the resulting
`output.value` into `input.message` and call `rsa_lab:decrypt` for a roundtrip.

```mcfunction
data modify storage rsa_lab:state input.message set value [42,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
function rsa_lab:encrypt
```

Wait until `#task.status` is 2 and `output.status` is 2, then run:

```mcfunction
data modify storage rsa_lab:state input.message set from storage rsa_lab:state output.value
function rsa_lab:decrypt
```

After completion, `output.value` represents 42 again.

The task runtime status is distinct from application status: `#task.status` is 1 while
active, 2 after completion, 3 after an unhandled runtime failure, 4 for an insufficient
slice budget, and 5 after cancellation. Each entry has a `/cancel` function, for example
`rsa_lab:keygen/cancel`. Cancellation releases the task's VM workspace; the previous
published output and key remain available. Private arithmetic scratch is reused by the
next job. Only one task runs at a time in this datapack.

## Arithmetic and proof boundaries

`RsaLab.Limb` proves the arithmetic interface with Lean's kernel:

* A product plus a normalized digit and carry is at most `2^30 - 1`.
* Both the low digit and quotient carry remain below `2^15`.
* Recombining the digit and carry recovers the original sum.
* The corresponding signed-I32 expression agrees with the natural-number specification.
* Borrow subtraction, modular doubling, top-word addition, scaling by at most 65536,
  and partial division by 65537 stay within their stated bounds.

`lake build` also checks `RsaLab.Verification`, which uses Oria's source denotation
on the actual builders: `mac_correct` specifies both `Carry` fields and the unchanged
state, `multiplyE_wp` works on observed words modulo 65537, and `inverseRounds_wp`
proves every square-and-multiply step of the live two-argument loop while preserving
any assertion stable across checkpoints. `inversePower_correct` identifies the final
word with the normalized residue of `b^65535` modulo 65537. `compare_wp`
specifies the numeric order of normalized prefixes, and `subtract_wp` specifies the
in-place difference and final borrow. `newton4_correct` verifies four modular inverse
refinements; `inverseDigit_wp` connects them to the actual native reads and writes.
The scan and row theorems track a `Resident` relation between the decoded `Work`
record and its active scoreboard words. `beginProduct_wp` establishes it from the
NBT input alone, and `flush_wp` publishes the accumulator back to the document. `multiply_wp` and `mul256_correct` cover the checkpoint loop,
the conditional subtraction, the eighteen-word result copy, and counter publication.
With a prepared modulus, normalized inputs and the stated operand bound, the result
is less than the modulus and `T * R ≡ A * B (mod N)`, with `R = 32768^width`.
`ProductOK` preserves the prepared modulus and all workspace fields except the two
result arrays. The job rely protects `work` and the private scoreboard cells across
checkpoints while allowing shared code to change the counter's value and retain its IntTag. These are source-level results; compiler
and scheduler preservation are separate obligations.

`Montgomery` follows CIOS and maintains a
normalized low-word array plus extra high words. Its row step consists of a product
scan, a reduction scan, and an integrated one-word shift. Each row is a task checkpoint.
The inner scans are host-generated at fixed digit positions. Each product imports
its left operand, modulus and low-word inverse once and clears the twenty-word
score accumulator. Each outer row loads one dynamically indexed right-operand
digit from NBT; the inner loops operate on scores. The result is copied back at
publication. Of the eight private tables (86 words), the other four hold the
keygen seed, factor count, modular-doubling workspace and nine sieve digits. The
single job slot protects them. Whole-buffer copies and the input/key snapshots
remain in NBT. The public `input`, `key` and `output` protocol and the saved NBT
global schema are identical across the three builds measured below. Score tables
use a separate first-install manifest.

Modulus preparation computes the low-word inverse with four Newton refinements and
computes `R` and `R²` with modular doubling. Each modulus is prepared once for a modular
exponentiation or primality test. Generic binary exponentiation skips leading zero
bits. The specialized public exponent performs sixteen squares and one multiplication,
plus conversion into and out of Montgomery space.

Keygen uses the Park–Miller/Schrage generator to produce 128-bit odd candidates with
their two high bits set. Candidates pass small-prime screening and eight strong
probable-prime tests with bases 2, 3, 5, 7, 11, 13, 17, and 19. The factors must differ
and neither `p-1` nor `q-1` may be divisible by 65537. Let `phi=(p-1)(q-1)`; the
private exponent is constructed using `k=-phi^-1 mod 65537` and
`d=(1+k*phi)/65537`. Small modular arithmetic uses base-256 parts to avoid an overflowing
32-bit product. This private exponent is inverse modulo phi; it is not a claim of
FIPS key-generation conformance. Decryption uses the generic exponentiation kernel.

## Source layout and references

| Module | Responsibility |
| --- | --- |
| `Limb` | Inline digit/carry result and checked arithmetic theorems |
| `State` | Typed public mailboxes, key, counters, private document and score tables |
| `Big` | Comparison, borrow, halving, small remainders and division |
| `Montgomery` | Static inner scans, CIOS reduction, modulus preparation |
| `Power` | Generic binary and specialized 65537 exponentiation |
| `Random` | Reproducible teaching generator and its intermediate bounds |
| `Prime` | Candidate generation, screening, strong probable-prime tests |
| `Keygen` | Factor search, products and private exponent construction |
| `Jobs` | Snapshot, validation, task failure handling, and result publication |
| `Text` | ASCII lookup, streaming byte/limb conversion, block validation, and string publication |

The arithmetic follows
[Koç, Acar and Kaliski, *Analyzing and Comparing Montgomery Multiplication Algorithms*](https://www.microsoft.com/en-us/research/wp-content/uploads/1996/01/j37acmon.pdf)
and the representation tradeoffs documented by [BearSSL](https://www.bearssl.org/bigint.html).
The teaching PRNG uses Park and Miller's
[*Random Number Generators: Good Ones Are Hard to Find*](https://doi.org/10.1145/63039.63042).
The integer RSA primitives are described in [RFC 8017](https://www.rfc-editor.org/rfc/rfc8017.html).

## Validation

```bash
lake build
./scripts/gametest
./scripts/gametest --stack
RSA_TEST_NAMESPACE=rsa_moved ./scripts/gametest
./scripts/gametest --cost
./scripts/gametest --realtime
RSA_TEST_TEXT_BYTES=4096 ./scripts/gametest --cost
```

GameTest requires JDK 25 and the server pinned in `minecraft-26.3.lock.json`. Set
`RSA_JAVA`, `RSA_JAVAC`, and `RSA_SERVER_JAR` as needed. Set `RSA_PACK` to an existing
exported datapack directory or ZIP to test those exact files without compiling the pack again. The default server bundle
and unpacked libraries reuse the sibling Oria checkout's native-test cache.
Each run retains the final datapack, isolated world, native log and XML report in
`.lake/gametest.*`. The oracle is Java `BigInteger`, including primality checks,
Montgomery inverses, modular powers, key equations and encryption/decryption roundtrips.
The acceptance run checks 27 boundary/random arithmetic vectors, a generated key and
roundtrip, snapshot isolation after task start, busy submission, failure preserving the
previous publication, cancellation, resubmission, and temporary-stack cleanup. Text
acceptance checks every ciphertext block against `BigInteger.modPow`, covers all 128 ASCII
characters, empty input and block boundaries, and rejects malformed input without replacing
the last successful text or ciphertext. The `--stack` variant repeats these checks with all
ordinary scalar words spilled. Set `RSA_TEST_NAMESPACE` to build and exercise the same
program under a second namespace; the suite also checks that the original namespace's
storage remains untouched.

## Measured cost

### Typed text operations

The text codec uses pack-relative typed documents for the character table, UTF-16
slices and block assembly. On the same seed-1, 31-byte input as the storage
ablation below, the current text workloads use:

| Registers | Encrypt text: quota / slices | Decrypt text: quota / slices |
| ---: | ---: | ---: |
| 128 | 231,366 / 9 | 2,512,691 / 62 |
| 6 | 833,505 / 27 | 9,801,175 / 228 |

Relative to build B below, the changes are +30 / +35 units at 128 registers and
−6 / +2 at six. The other eight workloads retain their quota and slice counts.
The release contains 18,655 commands with registers and 32,212 with all ordinary
words spilled. The namespace relocation test compiles the same specification
again under the alternate namespace and exercises the complete text protocol.

### Compiler and storage ablation

All columns use Minecraft Java 26.3, the same 48,000-unit callback budget,
18 little-endian radix-32768 digits and seed 1. Baseline is the inter-block
register allocator build. A runs the **same RSA source** with pooled score
operands and callback-aware capture. B additionally moves the private fixed-index
working set onto package-owned scoreboard words. The native driver checks the
same key and host big-integer answers in both register configurations.
All six keygen runs used 67 candidates, 27 primality rounds and 5,147 Montgomery
products.

| Registers | Build | Commands / functions | Largest region / minimum budget | Keygen quota / slices | Cumulative callback s | P99 slice ms | At 20 TPS, s |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 128 | Baseline | 24,681 / 1,555 | 1,121 / 1,197 | 22,405,282 / 542 | 3.724 | 9.27 | 27.10 |
| 128 | A: compiler | 18,628 / 1,555 | 803 / 879 | 16,264,663 / 402 | 3.821 | 53.23 | 20.10 |
| 128 | B: resident words | 18,649 / 1,553 | 803 / 879 | 10,740,819 / 279 | 2.125 | 9.83 | 13.95 |
| 6 | Baseline | 40,459 / 1,548 | 3,329 / 3,395 | 62,646,849 / 1,458 | 11.081 | 12.06 | 72.90 |
| 6 | A: compiler | 34,370 / 1,548 | 3,011 / 3,077 | 56,502,988 / 1,318 | 9.648 | 8.63 | 65.90 |
| 6 | B: resident words | 32,213 / 1,546 | 3,011 / 3,077 | 38,230,223 / 918 | 6.131 | 7.75 | 45.90 |

The region and minimum are compiler bounds. In B, `Keygen.generate` contains
the most expensive region in both configurations. The observed keygen peak was
40,349 units at 128 registers and 43,472 at six. The small A-to-B increase of
21 static commands at 128 registers includes the table initialization, reload
checks, and transfers at the NBT boundary. The change halves the baseline's hot
keygen quota at 128 registers. B contains 46 macros at either budget;
both packs initialize 63 distinct literal score operands once per load. Counting whole
command lines, the 128-register sequence contains 1,646 / 0 / 0 literal sets to
`#s0`, and 4,992 / 522 / 676 sets of any score to zero (baseline / A / B). At six
registers these counts are 1,657 / 0 / 0 and 4,842 / 367 / 521. The latter includes
actual initialization of mutable state in B as well as protective clears.

**Native command quota / slices by workload.** The text rows use one 31-byte block.

| Workload | Baseline 128 | A 128 | B 128 | Baseline 6 | A 6 | B 6 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| montgomery | 16,494 / 1 | 12,165 / 1 | 7,927 / 1 | 46,159 / 2 | 41,775 / 1 | 28,024 / 1 |
| prepare | 163,007 / 11 | 112,007 / 8 | 78,371 / 6 | 449,318 / 27 | 398,316 / 24 | 272,716 / 16 |
| public-power | 446,520 / 17 | 315,866 / 13 | 201,618 / 9 | 1,276,202 / 46 | 1,145,469 / 40 | 758,395 / 27 |
| modpow | 5,835,741 / 138 | 4,191,705 / 100 | 2,546,065 / 63 | 16,980,126 / 389 | 15,336,318 / 353 | 9,980,746 / 233 |
| prime | 9,799,933 / 237 | 7,113,864 / 175 | 4,695,264 / 122 | 27,416,410 / 636 | 24,729,657 / 575 | 16,726,066 / 401 |
| keygen | 22,405,282 / 542 | 16,264,663 / 402 | 10,740,819 / 279 | 62,646,849 / 1,458 | 56,502,988 / 1,318 | 38,230,223 / 918 |
| encrypt | 501,432 / 17 | 359,934 / 13 | 229,222 / 9 | 1,399,377 / 46 | 1,257,799 / 40 | 829,579 / 27 |
| decrypt | 5,740,220 / 134 | 4,127,539 / 98 | 2,507,845 / 62 | 16,665,243 / 380 | 15,052,810 / 344 | 9,793,725 / 227 |
| encrypt-text | 503,868 / 17 | 362,064 / 13 | 231,336 / 9 | 1,403,631 / 46 | 1,261,772 / 41 | 833,511 / 27 |
| decrypt-text | 5,745,735 / 135 | 4,132,349 / 98 | 2,512,656 / 62 | 16,673,275 / 380 | 15,060,215 / 344 | 9,801,173 / 228 |

**B timing by workload.** Cumulative time adds measured callback durations in
one JVM run. Paced time counts ticks at 20 TPS; a callback finishing early does
not advance the game clock. JVM warm-up and concurrent host activity affect
timing. A at 128 registers used less quota but did not improve cumulative time
in this sample.

| Workload | 128: cumulative ms | 128: paced s | 6: cumulative ms | 6: paced s |
| --- | ---: | ---: | ---: | ---: |
| montgomery | 6.493 | 0.050 | 13.286 | 0.050 |
| prepare | 27.070 | 0.300 | 96.313 | 0.800 |
| public-power | 46.830 | 0.450 | 152.571 | 1.350 |
| modpow | 520.982 | 3.150 | 1664.092 | 11.650 |
| prime | 939.008 | 6.100 | 2722.586 | 20.050 |
| keygen | 2124.823 | 13.950 | 6131.387 | 45.900 |
| encrypt | 40.426 | 0.450 | 130.149 | 1.350 |
| decrypt | 449.598 | 3.100 | 1517.198 | 11.350 |
| encrypt-text | 51.617 | 0.450 | 146.002 | 1.350 |
| decrypt-text | 453.631 | 3.100 | 1524.989 | 11.400 |

Reproduce the physical inventory with `lake build :datapackReport`. For six
registers run `lake env oria-export RsaLab .lake/report-6 --report --register-budget 6`.
The task section of each report lists the charged regions and minimum admissible
budget. Run `./scripts/gametest --cost` and `./scripts/gametest --stack --cost` for
the server counters. `./scripts/gametest` and `./scripts/gametest --stack` exercise
the complete input, publication, cancellation and round-trip contracts.

### Historical: scoreboard arithmetic and transfers

The table reports **native command quota / task slices** from the Minecraft Java 26.3
server. Both configurations use the same 48,000-unit budget, numeric vectors, key seed 1
and 31-byte text workload. The comparison builds RsaLab `ee30afa` with Oria `41249c0`.
The register configuration has 128 physical scores; the six-register configuration spills
all allocatable words. Each run checks the numeric outputs against host big integers.

| Stage | 128: baseline | 128: native arithmetic | 6: baseline | 6: native arithmetic |
|---|---:|---:|---:|---:|
| montgomery | 18,130 / 1 | 16,568 / 1 | 51,190 / 2 | 46,159 / 2 |
| prepare | 210,623 / 12 | 172,189 / 11 | 520,813 / 29 | 449,318 / 27 |
| public-power | 524,261 / 19 | 457,099 / 18 | 1,440,763 / 49 | 1,276,202 / 46 |
| modpow | 6,486,762 / 151 | 5,872,690 / 138 | 18,913,785 / 432 | 16,980,126 / 389 |
| prime | 10,935,980 / 259 | 9,893,854 / 238 | 30,527,526 / 707 | 27,416,410 / 636 |
| keygen | 25,013,314 / 594 | 22,621,890 / 546 | 69,772,117 / 1618 | 62,646,849 / 1458 |
| encrypt | 579,173 / 19 | 512,011 / 18 | 1,563,937 / 49 | 1,399,377 / 46 |
| decrypt | 6,375,343 / 148 | 5,776,389 / 135 | 18,549,898 / 422 | 16,665,243 / 380 |
| encrypt-text | 581,831 / 19 | 514,670 / 18 | 1,568,190 / 49 | 1,403,631 / 46 |
| decrypt-text | 6,380,968 / 148 | 5,781,887 / 135 | 18,557,928 / 422 | 16,673,275 / 380 |

Counting nonblank command lines in every generated `.mcfunction`, including macros,
gives **27,210 → 24,822** commands (1,554 → 1,551 files) with registers and
**44,881 → 40,459** (1,552 → 1,548 files) with spilling. The register pack contains
102 native score swaps; the all-spill pack uses stack transfers instead.

The MAC choice was measured separately. With single-remainder sites already converted,
keeping `digit = s - q * 32768` used 17,900 units for one Montgomery product and
24,458,328 units / 585 slices for key generation. Computing both the native quotient
and the native remainder takes 16,640 units and 22,880,980 / 551 respectively.
At the two high-word splits in each CIOS row and the doubling step in modulus
preparation, using the same native pair reduced preparation from 193,293 / 12 to
172,189 / 11 with registers and from 520,678 / 29 to 449,318 / 27 with spills.
All ten stages used less quota in both configurations. `splitWord` and `mac_correct`
prove that the native pair returns the exact radix decomposition.
Use `./scripts/gametest --cost` and `./scripts/gametest --stack --cost` to repeat the
measurements. At 20 TPS, 546 key-generation slices correspond to 27.30 seconds of
game ticks (1,458 all-spill slices correspond to 72.90 seconds). In the measured
final runs, cumulative keygen callback time changed from 4.20 to 3.60 seconds at
128 registers and from 11.70 to 9.85 seconds at six. Server load and per-tick time
affect elapsed wall time.

Two interleaved all-spill trials isolating the MAC change (before the three high-word
splits), run in MAC / baseline / baseline / MAC order in fresh server processes, measured
cumulative keygen callback times of 11.44 and 11.71 seconds for the baseline and 10.51
and 10.28 seconds for that MAC build. The key, candidate count, quota, and slice count were the same in both trials
of each pack. These timings describe this machine; the table above records quota.

### Historical measurements

Numeric teaching baseline (`66a6eb8`): Minecraft Java 26.3 / DP121, OpenJDK 25.0.4, macOS 26.6.2, Apple M3 Max,
128 registers and a 48,000-unit slice budget. These are single-run measurements.
Four Montgomery warmups precede the cost run. Prime search and keygen use seed 1.

| Job | Native quota | Slices | Cumulative execution (ms) | P99 slice (ms) | Paced elapsed (s) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Montgomery product, 256 bits | 18,130 | 1 | 12.520 | 12.434 | 0.093 |
| Modulus preparation | 210,623 | 12 | 92.471 | 11.776 | 0.602 |
| Public exponent 65537 | 524,287 | 19 | 123.282 | 8.539 | 0.951 |
| Generic 256-bit exponent | 6,486,885 | 151 | 1,130.687 | 11.628 | — |
| One 128-bit probable prime | 10,935,700 | 259 | 1,870.843 | 10.087 | — |
| Complete 256-bit keygen | 25,012,670 | 594 | 4,335.718 | 10.979 | 29.705 |
| Encryption | 579,198 | 19 | 93.664 | 7.954 | 0.952 |
| Decryption | 6,375,484 | 148 | 1,054.069 | 10.755 | 7.405 |

`--cost` counts Minecraft's `ExecutionContext.commandQuota` for submission and every
generated callback. It clears scheduled wakeups and invokes the same resume function
without waiting. Cumulative time is the sum of these synchronous wall times; P95/P99
are computed over callbacks only. `--realtime` leaves the generated scheduler intact
in a test world paced to 20 TPS; its observed elapsed times are in the last column.
The generic exponent and standalone prime were quota-tested only: at 20 TPS their
slice counts imply 7.55 s and 12.95 s respectively. World load and JVM warmup affect
timings independently of command counts.

The release budget favors completion latency. In a separate same-JVM comparison,
alternating the two keygens after warmup (four measured runs each), both compiled from
the same source with a 48,000-unit budget:

| Keygen | Native quota | Slices | Median cumulative time | Median of per-run P99 |
| --- | ---: | ---: | ---: | ---: |
| Oria `0a7ddc8` | 27,089,600 | 754 | 4.411 s | 7.22 ms |
| Late tail calls, literal frames and callee-specific returns | 25,012,670 | 594 | 4.065 s | 8.97 ms |

All runs produced the same key after 67 candidates, 27 Miller–Rabin witnesses and
5,147 Montgomery products. The new slices are denser: keygen used 87.73% of its
effective budget on average and peaked at 43,841 units. To experiment with a lower
per-tick load in the isolated server, use `RSA_TEST_COMMAND_LIMIT=40000` with the cost
or realtime test. In a second interleaved trial that cap took 715 slices (35.75 s at
20 TPS), with a median per-run P99 of 6.91 ms. The budget bounds native quota; JVM
and world load determine elapsed time.

For the text build, `--cost` also compares the numeric and text interfaces on the same
key and message. With 31 bytes the numeric/text quota was 579,173/581,831 for encryption
(19 slices each), and 6,375,343/6,380,968 for decryption (148 slices each). Set
`RSA_TEST_TEXT_BYTES` to measure a different length; for multi-block inputs the numeric
baseline measures the first block. The cost harness checks the native quota of each callback.

At the 4096-byte limit (133 blocks, seed 1), encryption used 42,311,388 native quota in
943 slices; decryption used 813,285,613 in 18,049 slices. The cumulative callback times were
6.60 s and 126.24 s. At 20 TPS the slice counts imply about 47 s and 15 min 2 s of elapsed
time respectively. Every block matched the host oracle and the full decrypted string was identical.

The release contains 1,554 mcfunctions and 27,210 command lines in one 685,563-byte
Deflate ZIP.
