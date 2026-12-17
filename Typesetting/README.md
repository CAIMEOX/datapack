# Village Press

Village Press is a Knuth–Plass paragraph compositor running inside a Minecraft Java 26.3 datapack. Right-click the press, change a column width or a torch count, and the server computes new breakpoints, word spaces and letter spacing. The same compositor prints a wall panel, a signed book, a dialog, a standing sign or a hanging sign.

![Mixed-font route instructions typeset on the Village Press in Minecraft](docs/wall.png)

## Play

Start the shared launcher from the `examples` directory.

~~~sh
python3 play.py Typesetting
~~~

The launcher builds the Oria pack and enables the spacing resource pack in a fresh world. Stand on level ground in the Overworld with a clear five-block-wide, four-block-high space three blocks to the north. Enter `/trigger type.action set 1`, face north, and right-click the lectern-shaped control. Operators can also use `/function typesetting:press`. There is one shared press per installed pack.

The menu lets you try the same typesetting job on different surfaces.

1. Select **英文指引** and **书宽 114 px**, then **公告墙**. The English guide takes four lines. Enter `/trigger type.width set 90` to see the breaks move.
2. Select **中英交接簿** and **兼容两种字体**. Enter `/trigger type.count set 128`. The server inserts the new digits into the protected item name and measures them before laying out the paragraph. **三行缩进** shortens the first three lines on the wall by 32 px.
3. Select **印成书** to receive a signed book, or **对话框** for a justified paragraph with a common left edge. **路牌短稿** lets you compare **普通牌** with **悬挂牌**. **英文断词** adds an authored break between `be` and `fore` with a conditional hyphen.
4. Select **输入纯文本 → 试排 Lorem ipsum** to print the full 69-word sample. Compare **书宽 114 px** and **窄栏 75 px**. Use **公告上一页** and **公告下一页** to read the rest of the wall. The press menu shows the current page and total.

5. Select **图文示例** to try illustrated paragraphs. [Artwork and authoring guide](#illustrated-documents)

### Paste your own text

Any player can select **输入纯文本 → 领取书与笔**, paste text into the writable book, and choose **完成**. For long paragraphs, continue on the next book page at a word or Han-character boundary. The press joins the pages and reflows the whole paragraph. Enter a newline to start a new paragraph. Keep the book in your main hand and select **排印手稿**. For a specific hyphenation language, open **输入纯文本**, select **美式英语**, **拉丁语** or **只按词分行**, then click **排印手稿** in that form. The press keeps the original book in your hand.

Operators can paste directly into the multiline field, select a language, and click **提交正文（管理员）**. This button uses the player's vanilla `data modify storage` permission. The writable-book and sample buttons work through ordinary player triggers. Changing the width, font profile, or output after submission reuses the selected manuscript. Near the press, `/trigger type.action set 70` opens the editor directly. [Plain text form](docs/plain-editor.png)

The panel faces south. Right-click again for another selection, or use `/trigger type.action set 2` nearby. The controls open within six blocks of the station. An operator near the installation can use `/function typesetting:remove` to remove the station. [Press controls](docs/menu.png) · [Mixed-font dialog](docs/dialog.png)

### Install in an existing world

The build uses the pinned Lean toolchain, Python 3 and the [sibling Oria checkout](../README.md#play-from-source).

~~~sh
cd Typesetting
lake build +Typesetting:datapackZip resourcePackZip
~~~

Put `.lake/build/datapack-zips/Typesetting/Typesetting.game.zip` into the world's `datapacks/` and run `/reload`. Enable `.lake/build/resourcepacks/Typesetting.spaces.zip` in each viewing client's resource packs. The targets are data pack 121.0 and resource pack 97.1. Install both ZIPs together when upgrading and request a fresh print. The resource pack supplies word, tracking and line-end spacing glyphs and a named font that references Minecraft's own bitmap and Unifont assets.

## Layout and output

| Output | Inner measure and placement |
|---|---|
| Wall | Configurable 1–256 px, eight rows per panel page. The first 0–8 rows can have a reduced measure and a left inset. Page turns reuse the display and the last wall edition, including after a separate book or dialog print. |
| Signed book | 114 px. Up to 14 rows per page. The submitting player receives the complete paragraph. |
| Dialog | 1–256 px of paragraph text. Full-width line frames share a left edge inside the centered widget. The emitted `plain_message.width` adds the widget's 8 px of padding. |
| Standing sign | 90 px, four centered front slots. |
| Hanging sign | 60 px, four centered front slots. |

Long sign copy uses the first three lines and a fourth-line `See book` cue. Choose **印成书** for the full text. Both sign types retain natural word spaces and use the sign's native centering. A 4 px word gap uses ordinary U+0020. Adjusted word gaps keep a U+0020 break opportunity and encode their exact advance with the spacing font. An inset or a stretchable CJK joint uses only the required invisible advance. Justified layouts distribute the signed integer adjustment across a line's internal glue by its declared stretch or shrink. Rounding cumulative shares makes the individual spaces add up to the selected total.

The **默认字体** profile measures default runs with the vanilla bitmap/Unifont fallback and emits them in `typesetting:normal`. **统一字体** measures and renders those runs with `minecraft:uniform`. Both keep explicit font overrides inside a box or a discretionary suffix. In **兼容两种字体**, default runs follow the viewer's setting. Each candidate must fit under both measurements, and both clients keep the same chosen words on each line. The wall, book and dialog adjust the visible spaces separately for each font setting. The measurements cover vanilla Java 26.3 with Japanese glyph variants disabled. A resource pack that changes body glyph advances needs corresponding measurements. [Measured glyphs](Typesetting/FontMetrics.lean) · [Spacing font](resourcepack/assets/typesetting/font/gap.json)

### How dialog lines meet the margins

A single native `plain_message` carries explicit newlines between the chosen rows. For each font setting, the compositor measures the chosen boxes, the adjusted word spaces, the signed half-pixel tracking steps and any hyphen actually printed. If their total advance is `S` and the inner measure is `W`, the final invisible span advances by `W − S`. The widget measures exactly `W` and places each row at its inner left edge. The final line keeps its natural spacing when it fits. A line that exhausts both glue and letter spacing can leave space on the right. At 114 px the English example's visible advances are **114, 114, 114 and 92 px**. The final 22 px are invisible. [Native dialog](docs/english-dialog.png)

The trailing span uses `typesetting:line_end`. Its two banks encode advances in half-pixel units. The client's font setting activates one bank and gives the other zero advance. The same mechanism allows a word space to contract on one client and expand on another when they share a set of breaks. In a 26.3 native widget, rewinding by `−S` and advancing by `W` produced the same origin as the direct residual for rows that already fit. Reaching exactly `W` still lets the text splitter consider later glyphs and revisit earlier word spaces, so the compositor emits a newline at every chosen internal break. [Spacing providers](resourcepack/assets/typesetting/font/profile_space.json) · [Mojang's space glyph format](https://www.minecraft.net/en-us/article/minecraft-snapshot-22w11a)

## Use from another datapack

The editable settings are in `storage typesetting:layout input`. Set the fields you need and run `/function typesetting:apply`. The shorter entries `typesetting:wall`, `:book`, `:dialog`, `:sign` and `:hanging` select their output and submit. Run personal outputs as the player who should receive them. Wall and sign delivery uses the installed, loaded press.

| Input field | Values |
|---|---|
| `manuscript` | 0 English, 1 mixed dispatch, 2 short sign, 3 discretionary English, 4 custom measured boxes, 5 captured plain text, 6 illustrated document, 7 illustrated sample |
| `hyphenation` | Plain text and illustrated documents. 0 disables automatic word-internal hyphens, 1 uses American English (default), 2 uses Latin. |
| `quantity` | 1–999. Used in the mixed dispatch. |
| `profile` | 0 normal, 1 Force Uniform, 2 compatible |
| `width` | Inner width for the wall or dialog, initially 114 |
| `inset`, `insetLines` | Wall-only inset in whole pixels, smaller than the measure, and the number of initial rows affected |
| `target` | 0 wall, 1 book, 2 dialog, 3 standing sign, 4 hanging sign |

### Supply your own paragraph

Write a string to `storage typesetting:layout text`, then submit it. The initial output is the wall. The same entry uses the currently selected output, width and font profile.

~~~mcfunction
data modify storage typesetting:layout text set value "Lorem ipsum dolor sit amet, consectetur adipiscing elit."
function typesetting:text
~~~

Use `function typesetting:from_book` as a player to submit their main-hand writable book. For either entry, the server measures and segments the original strings when the job runs. Horizontal whitespace collapses to a word gap. Newlines and interior blank lines survive reflow across input pages. Han characters permit breaks without inserted word spaces. Opening and closing Chinese punctuation stay with the adjacent text. TeX hyphenation patterns supply discretionary breaks in alphabetic runs. A soft hyphen (U+00AD) also marks a discretionary break. A hyphen suffix appears only if the solver chooses that break. [Tokenizer](Typesetting/Plain.lean) · [Pattern sources and notices](assets/hyphenation)

Plain input covers printable ASCII, Latin-1 letters, selected additional Latin letters and punctuation, and Han U+3400–4DBF and U+4E00–9FFF. The source limit is 4,096 UTF-16 units including separators between book pages. A job admits up to 256 boxes including discretionary fragments. On a rejected plain draft, `control.problem` distinguishes an unsupported glyph (1), excess boxes (2), missing or empty text (3), and excess source length (4). `control.failedAt` gives the zero-based UTF-16 offset for tokenizer errors. A word with no legal break that fits the measure can still fail in the solver, which reports a box index.

### Illustrated documents

Choose **图文示例** in the press menu or run `/trigger type.action set 24` near the press. The example works on the wall, in a written book and in a dialog. The equivalent operator entry is `/function typesetting:illustrated`. Install the matching resource pack for the bitmap strips and inline icons.

[192 px wall](docs/figure-wide.png) · [75 px wall](docs/figure-narrow.png) · [114 px book](docs/figure-book.png) · [Dialog](docs/figure-dialog.png) · [Force Uniform](docs/figure-uniform.png)

The `document` entry freezes an ordered list of paragraphs. Each paragraph has an array of styled runs and, optionally, one picture at its start. The server measures the runs, applies the selected hyphenation patterns and runs the same line solver on each paragraph. Both client fonts share the breakpoints and image coordinates in profile 2. Whole-pixel word glue remains available. Letter tracking stays disabled for authored spans.

~~~mcfunction
data modify storage typesetting:layout input merge value {target:2,width:114,profile:2,hyphenation:1}
data modify storage typesetting:layout document set value [{image:1,side:1,spans:[{text:"East Gate",bold:true,color:"dark_aqua"},{text:" Take the bridge by the river. Follow the rail to the "},{text:"mine.",italic:true}]}]
data modify storage typesetting:layout document append value {image:4,side:2,spans:[{text:"归途 ",bold:true,color:"gold"},{icon:1},{text:" 沿铁轨返回，把地图交给守夜人。"},{text:" North Gate",font:"minecraft:uniform",italic:true}]}
data modify storage typesetting:layout document append value {image:5,side:3,spans:[{text:"Village Press",italic:true}]}
function typesetting:document
~~~

Use a new paragraph for a hard break. An empty `spans:[]` reserves a blank line or prints a standalone figure. Spaces between text runs are explicit. For example, `{text:"north"}` followed by `{text:"bound",italic:true}` keeps the word together. Dictionary matching is local to each run. The same character repertoire as plain input applies. Each document admits up to 4,096 text UTF-16 units, 256 measured boxes and 256 physical rows including padding. Failure code 5 reports a zero-based paragraph index and preserves the previous publication.

| Run | Native input |
|---|---|
| Text | `{text:"Mine",bold:true,italic:true,color:"gold"}`. Optional font IDs are `minecraft:default`, `minecraft:uniform` and `typesetting:normal`. |
| Item | `{type:"object",object:"atlas",atlas:"minecraft:items",sprite:"minecraft:item/diamond"}` |
| Block | `{type:"object",object:"atlas",atlas:"minecraft:blocks",sprite:"minecraft:block/diamond_block"}` |
| Player | `{type:"object",object:"player",player:"OriaPlayer"}` |
| Inline bitmap | `{icon:1}` or `{icon:2}` for the same 10 px star at two baseline offsets. |

Pass native objects directly without a dummy text field. Use the measured `custom` entry for arbitrary fonts. [Lean authoring types and sample](Typesetting/RichText.lean) · [Document compositor](Typesetting/Document.lean)

#### Picture placement and pagination

`image` is a one-based figure ID. The built-in figures are mountain views at 32×24, 64×48 and 16×12 (IDs 1–3), a 32×24 village (4) and a 48×7 divider (5). Omit `image` for full-width text. Use `side:1` for left, `side:2` for right or `side:3` for a centered block. The optional `gap` and `bottom` settings accept 0–32 logical pixels and default to 4 and 2. Figure geometry replaces manual inset settings for illustrated documents.

A figure reserves `ceil((height + bottom) / pitch)` physical rows. Pitch is 10 px on the wall and 9 px in a book or dialog. A left or right float reduces those rows by `width + gap`. A 64×48 picture in a 192 px wall column leaves 124 px for the first five lines. A paragraph that ends early still reserves the remaining image rows. When the reduced measure cannot fit the paragraph, the solver retries at full width below the figure. Bands longer than eight rows use block placement. An image wider than the column or taller than a page is rejected.

The compositor moves an entire figure to the next page when necessary. Each physical row has a plan and a rendered component, including rows reserved for a block or a page break. Such rows have `first == stop`. Text row indices address the whole document. Their `indent` records the body origin. The rendered rows already include the complete image and margins, so wall paging never adds the indent twice. Both sign types accept inline icons only.

The same bitmap is split at each target's native line pitch. On paper, white foreground on illustration and object components preserves their colors against the book's black default ink. The picture and text share one wall display. [Placement and bounds](Typesetting/Figures.lean) · [Full-width case](TypesettingTests/Revision.lean)

#### Add artwork

Place an original PNG in `assets/illustrations/` and append its entry to [catalog.json](assets/illustrations/catalog.json). The width includes the bitmap font's one-pixel trailing advance. The icon ascent determines the baseline. Keep inline art within seven pixels above and two below the baseline. The compiler uses Pillow for nearest-neighbor sampling and transparent padding. It emits matching font providers, textures and [glyph metadata](assets/illustrations/glyphs.json). These outputs are checked in, so regular builds do not require Pillow.

~~~sh
python3 scripts/illustrations.py
lake build +Typesetting:datapackZip resourcePackZip
~~~

Install both archives and reprint after changing the catalog. Dimensions are compiled into the resource pack. The datapack selects registered artwork at runtime.

### Supply measured and styled runs

For custom fonts, indivisible phrases or individually styled runs, write 1–256 measured boxes into `storage typesetting:layout custom` and run `/function typesetting:custom`. For example, these three commands show a dialog. `North Gate` is one unbreakable box containing two fonts. The full line measures 69 px normally and 60 px under Force Uniform.

~~~mcfunction
data modify storage typesetting:layout custom set value [{spans:[{text:"North "},{text:"Gate",font:"minecraft:uniform"}],normal2:94,uniform2:76},{spans:[{text:"矿道"}],normal2:36,uniform2:36,gap:4,stretch:3,shrink:2}]
data modify storage typesetting:layout input merge value {target:2,width:75,profile:2}
function typesetting:custom
~~~

Each box supplies a nonempty `spans` list of single-line literal components plus `normal2` and `uniform2`, the **total advances in half pixels**, in the corresponding font setting. Measure across style runs before rounding. Normal and forced measurements of the same glyph can differ in either direction. Every run has a string `text` field. Optional `font` is a Minecraft font ID and `bold` is a boolean. Nested `extra` children and embedded line feeds are rejected at the input boundary. Use additional runs for styling and forced breaks for new lines. The caller supplies measurements for its chosen fonts and literal content.

The remaining fields have empty or zero defaults.

- `gap`, `stretch`, `shrink` describe glue **before** the box in whole pixels. This glue is dropped at the beginning of a line. Natural width and stretch are 0–32, and shrink is 0 through the natural gap.
- `penalty` applies **after** the box. Finite penalties range from −1,000 to 1,000. A positive value discourages a break and a negative value encourages one. −10,000 forces a break and 10,000 forbids it. Paragraph end always terminates the paragraph.
- `suffix`, `suffixNormal2`, `suffixUniform2` add measured material only on a chosen internal break. For a discretionary hyphen, give the first part a hyphen suffix and `flagged:1`, and give the second part zero inter-part glue. A nonempty suffix needs both measured advances. An empty suffix has zero advance in both profiles. Each box or suffix advance is bounded to 0–512 half pixels.

Submission snapshots the source. Later edits to `text`, the held book or `custom` do not modify a job already in flight. The latest submission owns the shared press. A superseded task checks its revision before publishing. In `storage typesetting:layout control`, `status` is 0 before submission, 1 while computing, 2 for a valid layout, 3 for a rejected draft, and 4 when the output could not be delivered. `delivered` is the revision last successfully given, shown or written. An invalid draft or an obstructed sign leaves that receipt intact. Remove the obstruction and submit the print again. A loaded station with the requested content already in place can acknowledge an identical reprint. An installed station that is temporarily unloaded waits for its chunks. `published` retains the last successful job, including its revision, original plain `sourcePages`, measured boxes, half-open line ranges and native styled rows. The wall and dialog use trailing `typesetting:line_end` spans to anchor each row. In compatible mode, `lines[].delta` records the adjustment used by the breakpoint search for the wider measured candidate. It only counts whole pixels of word glue. The rendered components carry any additional tracking. Both adjustments can differ between font settings. Native delivery occurs on a subsequent tick. A reload resubmits an outstanding snapshot.

## How the datapack computes the result

The dynamic-programming table is indexed by the next box, the line-width phase and the previous line's fitness class. The previous breakpoint determines whether it was flagged. Each reachable pair of starting position and phase scans the line candidates once. The four previous fitness classes share the same glyph measurements, available stretch and shrink, discretionary suffix and flag penalty. Backtracking yields the chosen lines.

For each possible next fitness class `k`, the solver minimizes `4 × (cost[f] + jump(f,k)) + f` over the four previous classes `f`. The jump costs 1,000 when the classes differ by more than one, and zero at the initial boundary. The low two bits select the first predecessor in the original scan order on a tie. Floor division and remainder by four also recover the correct pair for negative demerits. An earlier destination with the same cost keeps its predecessor.

The Lean proof covers the bounded DP recurrence. `observed_transition` connects the Oria packed minimum and scoreboard arithmetic to four ordered relaxations. `forward_eq` lifts the equality of cost, predecessor and spacing adjustment to any sequence of scans with common feasible edges. `edge_bound`, `path_bound` and `sentinel` justify the cost range and unreachable marker. Run `lake build TypesettingTests.Fitness` to check these theorems. [Packed predecessor selection](Typesetting/Fitness.lean) · [Equivalence proof](TypesettingTests/Fitness.lean)

The line charge is `(10 + floor(|r|³ / 10,000))²`, where `r` is a signed adjustment percentage capped at ±215. The first pass requires the wider face to fill the line within the available adjustment, allowing a half-pixel rounding remainder. If no complete path exists, a second pass permits a ragged right edge. Paragraph-ending lines retain their natural spacing when they fit. Signs use two virtual margins totalling 24 px of stretch, fix the internal spacing and score the last line as well. [Knuth and Plass, *Breaking paragraphs into lines*](https://doi.org/10.1002/spe.4380111102) · [Runtime solver](Typesetting/Solver.lean)

- **Shared breaks.** Measure both faces including the conditional suffix. The wider one determines feasibility and fitness. The other can still leave a margin, so the search also scores its own stretch, shrink and shortfall. The joint charge is `floor((7 × wider + narrower) / 8)` on the two line charges. The larger weight protects the tighter fit when Unifont is much narrower. Either face can be the wider one. Equal advances need only one evaluation.
- **Consecutive hyphens.** Add 10,000 for each adjacent pair of flagged breaks, on top of the signed square of the break penalty. A run of three costs 20,000 extra. This discourages runs without making a narrow column infeasible. The first break in a paragraph has no predecessor.
- **Tracking.** A normal word gap in plain text is 4 px with up to 5 px of stretch or 2 px of shrink. Use this glue first. On the wall, in books and in dialogs, split a literal only at eligible letter pairs in the initial alphabetic run of a plain fragment (A–Z, a–z, Æ, æ, Œ, œ). Each joint can contribute at most ±0.5 px per face. Cumulative rounding spreads the steps across the line. Punctuation, Han joints, discretionary suffixes, signs and author-supplied spans get no tracking. Beyond the ordinary whole-pixel fit, each tracked half pixel adds one point to the magnitude of the ratio, and each remaining half pixel of right margin adds two. [Measurement](Typesetting/Measures.lean) · [Two-face tracking glyphs](resourcepack/assets/typesetting/font/tracking.json)

Oria checkpoints split tokenization, language-pattern matching, table search, backtracking and text assembly across ticks. Every job has a private NBT arena. A synchronous revision check publishes the finished result, and a player ticket routes personal output. Lake compiles the existing hyph-utf8 dictionaries to indexed tables since Minecraft commands have no TeX runtime. The generated functions match those tables against each submission on the server. [Submission and publication](Typesetting/Workflow.lean) · [Pattern matcher](Typesetting/Hyphenation.lean) · [Native renderers](Typesetting/Render.lean)

### Plain-text reflow

The worker checks the frozen sequence of source pages against the last successful plain-text publication. Page boundaries, punctuation and case participate in the comparison. The internal `typesetting:cache` storage holds the matching revision and language-independent character classes, pattern letters and cumulative advances for both fonts. The disposable [fragment cache](Typesetting/Fragment.lean) packs both advances, the eligible letter pairs, the glue kind and the ending of each plain fragment into one signed 32-bit word. The public box and publication schemas stay unchanged. Changing the hyphenation language rebuilds this array with the boxes. Reload clears this temporary state. Each hit creates a new job with its own revision and delivery ticket.

| Change to the current plain manuscript | Work reused |
|---|---|
| Hyphenation language | Character measurements and alphabet indices. Recompute pattern weights and box boundaries. |
| Width, inset, centering policy or font profile | Measured boxes with their discretionary breaks. Recompute line breaks. |
| Different target with the same line geometry and profile | Line plan. Rebuild the target's native components. |
| Same target and all layout inputs | Rendered rows. Deliver the new revision normally. |

An edit, a missing cache or an intervening publication of a different manuscript starts fresh preparation. The custom measured input keeps its own validation path.

## Revision verification

Run `lake build TypesettingTests.Revision` to check the proof against
`Typesetting.game`. The invariant requires a decodable control document and, when
status is 2, the same revision in the published document. The first-load control
initializer establishes it. The verifier generates eighteen source obligations for
the shipping registrations, retaining both load hooks.

Five destination entries share the contract of `Press.output` for targets 0–4.
The proof for `Workflow.work` tracks its captured ticket through the solver and
opens the publication guard on the live control document. The actual finish recipe
is synchronous. A pending match admits the result update, a pending mismatch
requeues, and an inactive request leaves the state alone. The proof of the ready
write uses disjoint storage paths to retain the revision in the published copy.
The arena snapshot, solver, native scheduling, result copy and diagnostic operations
have explicit contracts. The two load hooks, tick hook and nine other public
entries remain the complementary obligations of the pack-level theorem.

Ticket equality identifies a submission generation when fewer than 2,147,483,647
submissions separate capture from publication. The proof relates that arithmetic
to the allocator used in `Workflow.submit` and exhibits two distinct generations
with the same word at exactly one full cycle. The allowed lifetime of an outstanding
job is an environment condition. [Checked revision rules](TypesettingTests/Revision.lean)

## Verification

~~~sh
scripts/gametest
~~~

This checks the locked Java 26.3 server, builds the shipping pack and solver fixtures, and runs both GameTests. It needs JDK 25 and the pinned server jar, normally cached by the adjacent Oria checkout. Set `TYPESETTING_SERVER_JAR` to supply it. `scripts/gametest --solver` runs just the optimality, penalties, shape, font and fallback fixtures. The production test exercises real player triggers, the five publication paths, supersession, malformed input, a blocked sign, an identical reprint and recovery.

### Measuring the worker

Run `scripts/gametest --benchmark` to measure the current pack. Set `TYPESETTING_PACK` to an earlier built ZIP to repeat the same workload against that pack. The driver records submission-to-wall ticks with normal scheduling, then repeats the sequence with one metered resume per tick. It counts executed command lines with `TraceCallbacks.onCommand` and reads the server's `ExecutionContext.commandQuota` before and after each resume. The two counts cover the worker callbacks. The surrounding submission, tick hook and delivery are included in the elapsed ticks. Each case checks the same published NBT in both runs, excluding the new revision number. The script prints the directory containing the SNBT snapshots.

The scan stops once it passes the last reachable group. For a strict plain-text line, a contiguous prefix of too-short endpoints stays too short after dropping the first fragment and its successor's leading glue, provided the measure stays the same or grows. The window resets on a narrower measure or a jump over multiple starts. In the ragged pass, when the wider face exhausts its stretch and has over one half pixel left, both faces have fitness 3. The wider face's charge bounds their weighted cost from below. If that bound already loses or ties, the solver can skip the second face. [Scan and pricing](Typesetting/Solver.lean) · [Arithmetic lemmas](TypesettingTests/Fitness.lean)

For a differential run, save a reference data pack ZIP and run both commands from this directory. Pass the artifact directory printed by the first run to the second. The sweep includes the 20 benchmark jobs and every integer width from 60 through 192 px in all three profiles. The check compares all 419 published documents byte for byte after removing the request revision. The comparison covers boxes, line ranges, adjustments and native styled components.

~~~sh
TYPESETTING_PACK=/path/to/reference.zip scripts/gametest --sweep
scripts/gametest --sweep /path/to/first/artifact/directory
~~~

### Client measurements

The client writes `lorem.json` for all three profiles at both widths under both client font settings. Each row reports its text, the exact content advance in logical pixels and the full frame width. The check strips the trailing frame for the content measurement and retains any internal tracking. It checks native wrapping, the sequence of letters and discretionary suffixes, and the frame width. In the pinned normal profile the final row measures 41 px at both widths. The 114 px book has two pages. [114 px wall](docs/lorem-114.png) · [75 px wall](docs/lorem-75.png) · [Final wall page](docs/lorem-last.png) · [Signed book](docs/lorem-book.png)

In compatible mode both clients use the same line breaks. Unifont can leave larger right margins on Latin text. Choose **统一字体** to optimize the breaks for Unifont alone.

Run the shared launcher once to populate its Loom cache. The client check then saves a receipt and screenshots in a new directory.

~~~sh
python3 scripts/client_proof.py .lake/build/datapack-zips/Typesetting/Typesetting.game.zip .lake/visual-check
python3 scripts/client_proof.py .lake/build/datapack-zips/Typesetting/Typesetting.game.zip .lake/figure-check --figures
~~~

The client installs the built resource ZIP, interacts with the press, opens its controls, clicks the book action and checks the signed book's pages. It compares the real dialog widget's drawn text and pixel widths with the published plan for all three font profiles under both client settings. The `font-cases.json` receipt records visible advance, total frame advance and the actual left coordinate. The fixtures include a natural final line, exact fit, discretionary hyphen, fractional CJK bold advance, opposite stretch and shrink in the two font settings, and a blank line at the maximum measure. Use `--resource-pack PATH` to exercise a particular matching archive. To extend the checked-in font table, edit `scripts/font_corpus.txt` and run `scripts/font_metrics.py` with the pinned client JAR, asset index and asset object directory. Run `python3 scripts/font_metrics.py --help` for its optional measurement audit. Only regeneration requires Pillow.
