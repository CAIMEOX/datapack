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
remain in NBT. Score tables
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

Use `--cost` to measure the command budget consumed by each callback and
`--realtime` to measure elapsed time. Set `RSA_TEST_TEXT_BYTES` to compare
different message lengths. Larger inputs require more 31-byte blocks and
can take many ticks to finish.
