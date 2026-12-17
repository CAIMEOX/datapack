package dev.caimeo.typesetting;

import com.google.gson.Gson;
import java.nio.file.Files;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.CompletableFuture;
import net.fabricmc.api.ClientModInitializer;
import net.fabricmc.fabric.api.client.event.lifecycle.v1.ClientTickEvents;
import net.minecraft.client.Minecraft;
import net.minecraft.client.Screenshot;
import net.minecraft.client.gui.ActiveTextCollector;
import net.minecraft.client.gui.TextAlignment;
import net.minecraft.client.gui.components.AbstractButton;
import net.minecraft.client.gui.components.FocusableTextWidget;
import net.minecraft.client.gui.components.MultiLineEditBox;
import net.minecraft.client.gui.components.events.ContainerEventHandler;
import net.minecraft.client.gui.components.events.GuiEventListener;
import net.minecraft.client.gui.screens.TitleScreen;
import net.minecraft.client.gui.screens.dialog.DialogScreen;
import net.minecraft.client.gui.screens.inventory.BookViewScreen;
import net.minecraft.client.input.MouseButtonEvent;
import net.minecraft.client.input.MouseButtonInfo;
import net.minecraft.core.registries.Registries;
import net.minecraft.nbt.CompoundTag;
import net.minecraft.nbt.NbtOps;
import net.minecraft.nbt.ListTag;
import net.minecraft.network.chat.Component;
import net.minecraft.network.chat.ComponentSerialization;
import net.minecraft.network.chat.FontDescription;
import net.minecraft.resources.Identifier;
import net.minecraft.util.FormattedCharSequence;
import net.minecraft.world.Difficulty;
import net.minecraft.world.InteractionHand;
import net.minecraft.world.entity.Interaction;
import net.minecraft.world.entity.Display;
import net.minecraft.world.item.Items;
import net.minecraft.world.level.DataPackConfig;
import net.minecraft.world.level.GameType;
import net.minecraft.world.level.LevelSettings;
import net.minecraft.world.level.WorldDataConfiguration;
import net.minecraft.world.level.levelgen.WorldOptions;
import net.minecraft.world.level.levelgen.presets.WorldPresets;
import net.minecraft.world.phys.EntityHitResult;
import org.joml.Matrix3x2f;

/** Exercise the production data pack in an integrated server and measure its output in the client. */
public final class ClientProof implements ClientModInitializer {
    private record Run(List<String> setup, List<String> next, int quantity, int nextQuantity, int measure, int nextMeasure) {}
    private record Widths(String profile, List<Integer> lines) {}
    private record Layout(int revision, int target, int quantity, int measure, List<Widths> profiles) {}
    private static final Identifier STORAGE = Identifier.parse("typesetting:layout");

    private enum Stage { TITLE, JOINING, FONT_CASES, WALL, FRAME_WALL, CAPTURE_WALL, MENU, CAPTURE_MENU, BOOK, DIALOG,
        CAPTURE_DIALOG, EDITOR, FRAME_EDITOR, CAPTURE_EDITOR, EDITED, LOREM, FRAME_LOREM, CAPTURE_LOREM, TURN_WALL, FRAME_LAST, LAST_WALL,
        LOREM_BOOK, FRAME_BOOK, CAPTURE_BOOK, FIGURE, FRAME_FIGURE, CAPTURE_FIGURE, DONE }
    private enum Sample { ENGLISH, NARROW, FRACTION, OPPOSITE_GLUE, BLANK }
    private record FontCase(int profile, boolean force, int width, Sample sample) {}
    private static final FontDescription LINE_END = new FontDescription.Resource(Identifier.parse("typesetting:line_end"));
    private static final FontDescription PROFILE_SPACE = new FontDescription.Resource(Identifier.parse("typesetting:profile_space"));
    private static final FontDescription TRACKING = new FontDescription.Resource(Identifier.parse("typesetting:tracking"));
    private static final FontDescription ART = new FontDescription.Resource(Identifier.parse("typesetting:illustration"));
    private static final FontDescription GAP = new FontDescription.Resource(Identifier.parse("typesetting:gap"));
    private static final List<FontCase> FONT_CASES = List.of(
        new FontCase(0, false, 114, Sample.ENGLISH), new FontCase(1, false, 192, Sample.ENGLISH),
        new FontCase(0, true, 12, Sample.NARROW), new FontCase(0, true, 114, Sample.ENGLISH),
        new FontCase(1, true, 192, Sample.ENGLISH), new FontCase(2, false, 114, Sample.ENGLISH),
        new FontCase(2, true, 114, Sample.ENGLISH), new FontCase(2, false, 25, Sample.FRACTION),
        new FontCase(2, true, 25, Sample.FRACTION), new FontCase(2, false, 15, Sample.OPPOSITE_GLUE),
        new FontCase(2, true, 15, Sample.OPPOSITE_GLUE), new FontCase(2, true, 256, Sample.BLANK));
    private int fontCase;
    private final List<String> fontErrors = new ArrayList<>();
    private record FontResult(FontCase settings, List<DrawnRow> drawn) {}
    private final List<FontResult> fontResults = new ArrayList<>();

    private final List<Layout> layouts = new ArrayList<>();
    private String edited;
    private AbstractButton submitText;
    private record LineProof(String text, float body, float frame) {}
    private record ParagraphProof(int width, int profile, boolean force, List<LineProof> rows) {}
    private final List<ParagraphProof> paragraphs = new ArrayList<>();
    private int plainWidth = 114;
    private int sampleProfile;
    private boolean forcedView;
    private List<String> plainRows;
    private int wallPage;
    private Run run;
    private long deadline;
    private Stage stage = Stage.TITLE;
    private int screenTicks;
    private int lastRevision = -1;
    private CompletableFuture<CompoundTag> published;
    private volatile boolean screenshotSaved;

    @Override
    public void onInitializeClient() {
        ClientTickEvents.END_CLIENT_TICK.register(this::tick);
    }

    private void open(Minecraft client) {
        var data = new WorldDataConfiguration(
            new DataPackConfig(List.of("vanilla", "file/example.zip"), List.of()),
            WorldDataConfiguration.DEFAULT.enabledFeatures());
        var settings = new LevelSettings("Typesetting acceptance", GameType.CREATIVE,
            new LevelSettings.DifficultySettings(Difficulty.PEACEFUL, false, false), true, data);
        client.createWorldOpenFlows().createFreshLevel("world", settings, new WorldOptions(42L, false, false),
            registries -> registries.lookupOrThrow(Registries.WORLD_PRESET)
                .getOrThrow(WorldPresets.FLAT).value().createWorldDimensions(), new TitleScreen());
    }

    private void commands(Minecraft client, List<String> commands) {
        var server = client.getSingleplayerServer();
        var playerId = client.player.getUUID();
        server.execute(() -> {
            var player = server.getPlayerList().getPlayer(playerId);
            var source = server.createCommandSourceStack().withEntity(player)
                .withPosition(player.position()).withLevel(player.level()).withSuppressedOutput();
            for (var command : commands) server.getCommands().performPrefixedCommand(source, command);
        });
    }

    private CompoundTag poll(Minecraft client) {
        if (published == null) {
            var server = client.getSingleplayerServer();
            published = server.submit(() -> {
                var storage = server.getCommandStorage().get(STORAGE);
                var layout = storage.getCompoundOrEmpty("published");
                int revision = layout.getIntOr("revision", -1);
                var control = storage.getCompoundOrEmpty("control");
                if (Boolean.getBoolean("typesetting.figures") && control.getIntOr("status", 0) >= 3)
                    throw new IllegalStateException("Figure delivery failed " + control);
                return control.getIntOr("delivered", 0) == revision ? layout.copy() : null;
            });
            return null;
        }
        if (!published.isDone()) return null;
        var result = published.join();
        published = null;
        return result;
    }

    private static int expectedAdvance2(ListTag boxes, CompoundTag line, boolean force, boolean shared) {
        int first = line.getInt("first").orElseThrow();
        int stop = line.getInt("stop").orElseThrow();
        String advance = force ? "uniform2" : "normal2";
        String suffix = force ? "suffixUniform2" : "suffixNormal2";
        int halfPixels = 0;
        int stretch = 0, shrink = 0;
        for (int index = first; index < stop; index++) {
            var box = boxes.getCompoundOrEmpty(index);
            halfPixels += box.getInt(advance).orElseThrow();
            if (index > first) {
                halfPixels += 2 * box.getInt("gap").orElseThrow();
                stretch += box.getInt("stretch").orElseThrow();
                shrink += box.getInt("shrink").orElseThrow();
            }
            if (index + 1 == stop && stop < boxes.size()) halfPixels += box.getInt(suffix).orElseThrow();
        }
        int delta = line.getInt("delta").orElseThrow();
        if (shared) {
            int slack = line.getInt("width").orElseThrow() - (halfPixels + 1) / 2;
            boolean terminal = stop == boxes.size() || boxes.getCompoundOrEmpty(stop - 1).getIntOr("paragraphEnd", 0) != 0;
            delta = Math.max(-shrink, Math.min(terminal ? 0 : stretch, slack));
        }
        return halfPixels + 2 * delta;
    }

    private boolean check(Minecraft client, CompoundTag layout, int target, int quantity, int expectedMeasure) {
        if (layout == null || layout.getIntOr("quantity", 0) != quantity || layout.getIntOr("target", -1) != target) return false;
        int revision = layout.getIntOr("revision", -1);
        if (revision <= lastRevision) return false;
        var rendered = layout.getListOrEmpty("rendered");
        if (rendered.isEmpty()) return false;
        int measure = layout.getIntOr("width", 0);
        if (layout.getIntOr("profile", -1) != 2 || measure != expectedMeasure) {
            throw new IllegalStateException("Expected an actual shared-profile layout: " + layout);
        }
        var paragraph = Component.empty();
        var expected = new ArrayList<Component>();
        for (var encoded : rendered) {
            var line = ComponentSerialization.CODEC.parse(NbtOps.INSTANCE, encoded).getOrThrow();
            if (!expected.isEmpty()) paragraph.append("\n");
            paragraph.append(line);
            expected.add(line);
        }
        if (!paragraph.getString().contains(quantity + " 支火把。")) {
            throw new IllegalStateException("Protected quantity missing from rendered text: " + paragraph.getString());
        }
        var planned = layout.getListOrEmpty("lines");
        var boxes = layout.getListOrEmpty("boxes");
        if (planned.size() != expected.size()) throw new IllegalStateException("Mismatched layout and text");
        var profiles = new ArrayList<Widths>();
        for (boolean force : new boolean[]{false, true}) {
            client.options.forceUnicodeFont().set(force);
            var sizes = new ArrayList<Integer>();
            var rows = client.font.split(paragraph, measure);
            if (rows.size() != expected.size()) {
                throw new IllegalStateException("Unexpected row count under Force Uniform " + force + ": " + rows.size());
            }
            for (int index = 0; index < rows.size(); index++) {
                var row = rows.get(index);
                var line = expected.get(index);
                int width = client.font.width(body(row));
                var plan = planned.getCompoundOrEmpty(index);
                int predicted = (1 + expectedAdvance2(boxes, plan, force, target <= 2)) / 2;
                if (client.font.width(row) != client.font.width(line) || width != predicted || width > plan.getIntOr("width", -1)) {
                    throw new IllegalStateException("Unexpected width under Force Uniform " + force
                        + ": measured " + width + ", expected " + predicted + ": " + line);
                }
                var actualText = new StringBuilder();
                row.accept((pos, style, ch) -> { actualText.appendCodePoint(ch); return true; });
                if (!actualText.toString().equals(line.getString())) {
                    throw new IllegalStateException("Client changed the text in row " + index);
                }
                sizes.add(width);
            }
            profiles.add(new Widths(force ? "forced" : "normal", sizes));
        }
        client.options.forceUnicodeFont().set(false);
        layouts.add(new Layout(revision, target, quantity, measure, profiles));
        lastRevision = revision;
        return true;
    }

    private record DrawnRow(String text, float contentAdvance, float frameAdvance, int left) {}

    private static FormattedCharSequence body(FormattedCharSequence row) {
        return sink -> row.accept((i, style, cp) -> LINE_END.equals(style.getFont()) || sink.accept(i, style, cp));
    }

    private static String words(FormattedCharSequence row) {
        var out = new StringBuilder();
        row.accept((i, style, cp) -> {
            var font = style.getFont();
            if (!LINE_END.equals(font) && !PROFILE_SPACE.equals(font) && !TRACKING.equals(font) && (!GAP.equals(font) || cp == ' '))
                out.appendCodePoint(cp);
            return true;
        });
        return out.toString();
    }

    private static String textOf(FormattedCharSequence row) {
        var text = new StringBuilder();
        row.accept((index, style, ch) -> { text.appendCodePoint(ch); return true; });
        return text.toString();
    }

    private static BookViewScreen.BookAccess checkBook(Minecraft client, CompoundTag layout) {
        var inventory = client.player.getInventory();
        var parts = layout.getListOrEmpty("rendered");
        for (int slot = 0; slot < inventory.getContainerSize(); slot++) {
            var stack = inventory.getItem(slot);
            if (!stack.is(Items.WRITTEN_BOOK)) continue;
            var book = BookViewScreen.BookAccess.fromItem(stack);
            if (book.getPageCount() != (parts.size() + 13) / 14) {
                throw new IllegalStateException("Printed book page count disagrees with its layout");
            }
            for (boolean force : List.of(false, true)) {
                client.options.forceUnicodeFont().set(force);
                int cursor = 0;
                for (int page = 0; page < book.getPageCount(); page++) {
                    var rows = client.font.split(book.getPage(page), 114);
                    if (rows.size() != Math.min(14, parts.size() - cursor)) {
                        throw new IllegalStateException("Printed book rewrapped with Force Uniform " + force);
                    }
                    for (var row : rows) {
                        var expected = ComponentSerialization.CODEC.parse(NbtOps.INSTANCE, parts.get(cursor++)).getOrThrow();
                        if (layout.getIntOr("manuscript", 0) >= 6) row.accept((index, style, cp) -> {
                            if ((ART.equals(style.getFont()) || style.getFont() instanceof FontDescription.AtlasSprite)
                                    && !net.minecraft.network.chat.TextColor.WHITE.equals(style.getColor()))
                                throw new IllegalStateException("Illustration inherits black book ink");
                            return true;
                        });
                        if (!textOf(row).equals(textOf(expected.getVisualOrderText())) || client.font.width(row) != client.font.width(expected)) {
                            throw new IllegalStateException("Printed page disagrees with its published row");
                        }
                    }
                }
            }
            client.options.forceUnicodeFont().set(false);
            return book;
        }
        throw new IllegalStateException("No signed book in inventory");
    }

    private static List<DrawnRow> dialogLines(Minecraft client, DialogScreen<?> dialog, int expectedMeasure) {
        var lines = new ArrayList<DrawnRow>();
        var elements = new ArrayDeque<GuiEventListener>(dialog.children());
        while (!elements.isEmpty()) {
            var element = elements.remove();
            if (element instanceof ContainerEventHandler group) elements.addAll(group.children());
            if (!(element instanceof FocusableTextWidget widget)) continue;
            if (widget.getWidth() - 2 * widget.getPadding() != expectedMeasure) {
                throw new IllegalStateException("Unexpected native dialog inner width");
            }
            widget.visitLines(new ActiveTextCollector() {
                private Parameters parameters = new Parameters(new Matrix3x2f());

                public Parameters defaultParameters() { return parameters; }
                public void defaultParameters(Parameters value) { parameters = value; }

                public void accept(TextAlignment alignment, int x, int y,
                                   Parameters parameters, FormattedCharSequence row) {
                    int width = client.font.width(row);
                    int left = alignment.calculateLeft(x, width) - widget.getX() - widget.getPadding();
                    var beforeTail = body(row);
                    if (!textOf(row).startsWith(textOf(beforeTail)))
                        throw new IllegalStateException("Frame padding is interleaved with visible text");
                    lines.add(new DrawnRow(words(row), client.font.getSplitter().stringWidth(beforeTail),
                        client.font.getSplitter().stringWidth(row), left));
                }

                public void acceptScrolling(Component text, int x, int y, int width,
                                            int height, int color, Parameters parameters) {
                    throw new IllegalStateException("Unexpected scrolling label in native dialog");
                }
            });
        }
        return lines;
    }

    private void checkDialog(Minecraft client, DialogScreen<?> dialog) {
        var layout = layouts.getLast();
        var drawn = dialogLines(client, dialog, layout.measure());
        if (drawn.stream().anyMatch(row -> row.left() != 0 || row.frameAdvance() != layout.measure()))
            throw new IllegalStateException("Mixed dialog frame does not meet both edges: " + drawn);
        var widths = drawn.stream().map(row -> (int) Math.ceil(row.contentAdvance())).toList();
        if (!widths.equals(layout.profiles().getFirst().lines())) {
            throw new IllegalStateException("Unexpected native dialog text widths: " + widths);
        }
    }

    private void requestFontCase(Minecraft client) {
        var c = FONT_CASES.get(fontCase);
        client.gui.setScreen(null);
        client.options.forceUnicodeFont().set(c.force());
        var script = new ArrayList<String>();
        script.add("data modify storage typesetting:layout input merge value {manuscript:0,target:2,width:"
            + c.width() + ",profile:" + c.profile() + "}");
        if (c.sample() == Sample.NARROW) {
            // One box is 12 px in the default bitmap font, 18 in Unifont.
            script.add("data modify storage typesetting:layout custom set value [{spans:[{text:'iiiiii'}],normal2:24,uniform2:36}]");
            script.add("function typesetting:custom");
        } else if (c.sample() == Sample.FRACTION) {
            script.add("data modify storage typesetting:layout custom set value [" +
                "{spans:[{text:'矿',bold:true},{text:'W'}],normal2:31,uniform2:27,penalty:-10000," +
                "suffix:[{text:'-'}],suffixNormal2:12,suffixUniform2:6}," +
                "{spans:[{text:'iii'}],normal2:12,uniform2:18}]");
            script.add("function typesetting:custom");
        } else if (c.sample() == Sample.OPPOSITE_GLUE) {
            script.add("data modify storage typesetting:layout custom set value [" +
                "{spans:[{text:'W'}],normal2:12,uniform2:8,penalty:10000}," +
                "{spans:[{text:'W'}],normal2:12,uniform2:8,gap:4,stretch:3,shrink:2,penalty:-10000}," +
                "{spans:[{text:'i'}],normal2:4,uniform2:6}]");
            script.add("function typesetting:custom");
        } else if (c.sample() == Sample.BLANK) {
            script.add("data modify storage typesetting:layout custom set value [{spans:[{text:''}],normal2:0,uniform2:0}]");
            script.add("function typesetting:custom");
        } else script.add("function typesetting:dialog");
        commands(client, script);
        screenTicks = 0;
    }

    private boolean checkFontCase(Minecraft client) {
        if (!(client.gui.screen() instanceof DialogScreen<?> dialog) || ++screenTicks < 3) return false;
        var layout = poll(client);
        if (layout == null || layout.getIntOr("revision", -1) <= lastRevision) return false;
        var c = FONT_CASES.get(fontCase);
        var planned = layout.getListOrEmpty("lines");
        var boxes = layout.getListOrEmpty("boxes");
        var rendered = layout.getListOrEmpty("rendered");
        var expected = new ArrayList<DrawnRow>();
        boolean uniformMetrics = c.profile() == 1 || (c.profile() == 2 && c.force());
        for (int i = 0; i < rendered.size(); i++) {
            var line = ComponentSerialization.CODEC.parse(NbtOps.INSTANCE, rendered.getCompoundOrEmpty(i)).getOrThrow();
            var advance = expectedAdvance2(boxes, planned.getCompoundOrEmpty(i), uniformMetrics, c.profile() == 2) / 2f;
            expected.add(new DrawnRow(words(line.getVisualOrderText()), advance, c.width(), 0));
        }
        var actual = dialogLines(client, dialog, c.width());
        fontResults.add(new FontResult(c, actual));
        if (expected.isEmpty() || !actual.equals(expected)) {
            fontErrors.add("Dialog reflow " + c + ": planned " + expected + ", drawn " + actual);
        }
        if (c.sample() == Sample.ENGLISH) {
            var text = String.join(" ", actual.stream().map(DrawnRow::text).toList());
            if (!text.equals("Bring a torch and a map to the old mine. Mark the east gate before the next cart arrives.")) {
                fontErrors.add("Ordinary word spaces lost in " + c);
            }
        }
        if (c.sample() == Sample.FRACTION && !actual.stream().map(DrawnRow::text).toList().equals(List.of("矿W-", "iii")))
            fontErrors.add("Missing discretionary suffix or extra row: " + actual);
        if (fontCase == 0 && !actual.stream().map(DrawnRow::contentAdvance).toList().equals(List.of(114f, 114f, 114f, 92f)))
            fontErrors.add("114 px English body lost its justification or natural last line: " + actual);
        if (c.sample() == Sample.OPPOSITE_GLUE && (actual.size() != 2 || actual.getFirst().contentAdvance() != 15 ||
                !actual.getFirst().text().equals("W W")))
            fontErrors.add("A shared word space must shrink to 3 px normally and grow to 7 px in Unifont: " + actual);
        if (fontCase == 0 && fontErrors.isEmpty()) capture(client, "english-114");
        if (fontCase == 1 && fontErrors.isEmpty()) capture(client, "english-192");
        lastRevision = layout.getInt("revision").orElseThrow();
        return true;
    }

    private AbstractButton findBookButton(DialogScreen<?> dialog) {
        var elements = new ArrayDeque<GuiEventListener>(dialog.children());
        var numbers = run.measure() + " px，火把 " + run.quantity() + " 支";
        boolean foundNumbers = false;
        AbstractButton book = null;
        while (!elements.isEmpty()) {
            var element = elements.remove();
            if (element instanceof ContainerEventHandler group) elements.addAll(group.children());
            if (element instanceof FocusableTextWidget widget && widget.getMessage().getString().contains(numbers)) {
                foundNumbers = true;
            }
            if (element instanceof AbstractButton button && button.getMessage().getString().equals("印成书")) {
                book = button;
            }
        }
        if (!foundNumbers) throw new IllegalStateException("The workflow menu did not display " + numbers);
        if (book == null) throw new IllegalStateException("The workflow menu has no book action");
        return book;
    }

    private void capture(Minecraft client, String name) {
        screenshotSaved = false;
        Screenshot.grab(client.gameDirectory, "typesetting-" + name + ".png",
            client.gameRenderer.mainRenderTarget(), 1, message -> screenshotSaved = true);
    }

    private AbstractButton fillForm(DialogScreen<?> dialog) {
        var elements = new ArrayDeque<GuiEventListener>(dialog.children());
        MultiLineEditBox field = null;
        AbstractButton submit = null;
        while (!elements.isEmpty()) {
            var element = elements.remove();
            if (element instanceof ContainerEventHandler group) elements.addAll(group.children());
            if (element instanceof MultiLineEditBox edit) field = edit;
            if (element instanceof AbstractButton button && button.getMessage().getString().equals("提交正文（管理员）"))
                submit = button;
        }
        if (field == null || submit == null) throw new IllegalStateException("Plain text form is missing its controls");
        field.setValue(edited);
        return submit;
    }

    // A single tracking glyph selects a pair of signed half-pixel steps.
    private static int tracking2(FormattedCharSequence row, boolean force) {
        int[] amount = {0};
        row.accept((i, style, cp) -> {
            if (TRACKING.equals(style.getFont())) {
                int code = cp - 0xe030;
                if (code < 0 || code > 8 || code == 4) throw new IllegalStateException("Invalid tracking glyph");
                amount[0] += (force ? code % 3 : code / 3) - 1;
            }
            return true;
        });
        return amount[0];
    }

    private static String expectedWords(ListTag boxes, CompoundTag plan) {
        var text = new StringBuilder();
        int first = plan.getIntOr("first", -1), stop = plan.getIntOr("stop", -1);
        for (int i = first; i < stop; i++) {
            var box = boxes.getCompoundOrEmpty(i);
            if (i > first && box.getIntOr("gap", 0) > 0) text.append(' ');
            for (var span : box.getListOrEmpty("spans")) text.append(((CompoundTag) span).getStringOr("text", ""));
            if (i + 1 == stop && stop < boxes.size())
                for (var span : box.getListOrEmpty("suffix")) text.append(((CompoundTag) span).getStringOr("text", ""));
        }
        return text.toString();
    }

    private boolean checkPlain(Minecraft client, int width, int target, boolean sample) {
        var job = poll(client);
        if (job == null || job.getIntOr("revision", -1) <= lastRevision) return false;
        String source = job.getListOrEmpty("sourcePages").getStringOr(0, "");
        if (job.getIntOr("width", 0) != width || job.getIntOr("target", -1) != target ||
            job.getIntOr("manuscript", 0) != 5 || (sample ? source.split(" ").length != 69 || !source.endsWith("laborum.")
                : !source.equals(edited))) throw new IllegalStateException("Unexpected plain manuscript: " + source);
        var boxes = job.getListOrEmpty("boxes");
        var rows = job.getListOrEmpty("rendered");
        var plans = job.getListOrEmpty("lines");
        if (sample && target == 0) {
            if (job.getIntOr("profile", -1) != sampleProfile)
                throw new IllegalStateException("Unexpected Lorem profile");
            plainRows = rows.stream().map(tag -> ComponentSerialization.CODEC.parse(NbtOps.INSTANCE, tag)
                .getOrThrow().getString()).toList();
            wallPage = 1;
        }
        var profiles = new ArrayList<Widths>();
        for (boolean force : List.of(false, true)) {
            client.options.forceUnicodeFont().set(force);
            var advances = new ArrayList<Integer>();
            var proof = new ArrayList<LineProof>();
            for (int i = 0; i < rows.size(); i++) {
                var component = ComponentSerialization.CODEC.parse(NbtOps.INSTANCE, rows.get(i)).getOrThrow();
                var wrapped = client.font.split(component, width);
                if (wrapped.size() != 1) throw new IllegalStateException("Client wrapped plain row " + i);
                var actual = wrapped.getFirst();
                int profile = job.getIntOr("profile", -1);
                boolean uniform = profile == 1 || (profile == 2 && force);
                var plan = plans.getCompoundOrEmpty(i);
                int predicted2 = expectedAdvance2(boxes, plan, uniform, profile == 2) + tracking2(actual, force);
                float visible = client.font.getSplitter().stringWidth(body(actual));
                float frame = client.font.getSplitter().stringWidth(actual);
                if (2 * visible != predicted2 || visible > width || frame != (target == 0 ? width : visible))
                    throw new IllegalStateException("Plain row " + i + " (" + words(actual) + ") expected "
                        + predicted2 / 2f + ", got " + visible + ", frame " + frame);
                advances.add((int)Math.ceil(visible));
                String content = words(actual);
                if (!expectedWords(boxes, plan).equals(content))
                    throw new IllegalStateException("Tracking changed the text at row " + i + ": " + content);
                proof.add(new LineProof(content, visible, frame));
            }
            if (sample && target == 0) paragraphs.add(new ParagraphProof(width, job.getIntOr("profile", -1), force, proof));
            if (sample && job.getIntOr("profile", -1) == 0) {
                var interior = advances.subList(0, advances.size() - 1);
                long full = interior.stream().filter(w -> w == width).count();
                if (width == 114 ? full != interior.size() : full * 3 < interior.size() * 2)
                    throw new IllegalStateException("Visible right edge regressed: " + advances);
            }
            profiles.add(new Widths(force ? "forced" : "normal", advances));
        }
        client.options.forceUnicodeFont().set(false);
        lastRevision = job.getIntOr("revision", -1);
        layouts.add(new Layout(lastRevision, target, 0, width, profiles));
        if (target == 1) client.gui.setScreen(new BookViewScreen(checkBook(client, job)));
        return true;
    }

    private void nextProfile(Minecraft client) {
        sampleProfile++;
        plainWidth = 114;
        commands(client, List.of("data modify storage typesetting:layout input merge value {profile:"
            + sampleProfile + ",target:0,width:114}", "trigger type.action set 73"));
        stage = Stage.LOREM;
    }

    private boolean pageOnDisplay(Minecraft client) {
        int first = 8 * (wallPage - 1);
        var expected = plainRows.subList(first, Math.min(first + 8, plainRows.size()));
        for (var entity : client.level.entitiesForRendering()) {
            if (!(entity instanceof Display.TextDisplay display) || display.textRenderState() == null) continue;
            var state = display.textRenderState();
            var actual = client.font.split(state.text(), state.lineWidth()).stream().map(ClientProof::textOf).toList();
            if (actual.equals(expected)) return true;
        }
        return false;
    }

    private record View(String label, int target, int width, boolean force) {}
    private static final List<View> VIEWS = List.of(
        new View("wide", 0, 192, false), new View("narrow", 0, 75, false),
        new View("dialog", 2, 114, false), new View("uniform", 2, 114, true),
        new View("book", 1, 114, false));
    private int view;
    private final List<List<LineProof>> imageProof = new ArrayList<>();

    private void requestView(Minecraft client) {
        View v = VIEWS.get(view);
        client.gui.setScreen(null);
        client.options.forceUnicodeFont().set(v.force);
        var cmds = new ArrayList<String>();
        if (view == 0) cmds.addAll(run.setup());
        if (view == 2) cmds.add("tp @s ~ ~ ~ 0 22");
        cmds.add("data modify storage typesetting:layout input merge value {profile:2,width:" + v.width
            + ",target:" + v.target + ",hyphenation:1}");
        if (view == 0) {
            cmds.add("data modify storage typesetting:layout document set value [{image:2,spans:["
                + "{text:'The Mountain Pass',bold:true,color:'gold'},"
                + "{text:'   Follow the river upstream until you see the old stone bridge. Cross the bridge and look "
                + "for a lantern on your right. The path through the pines leads to the north gate.'}]}]");
            cmds.add("function typesetting:document");
        } else cmds.add("function typesetting:illustrated");
        commands(client, cmds);
        screenTicks = 0;
        stage = Stage.FIGURE;
    }

    // Independently check the native splitter and the positions of strips under
    // both settings, including the short final body row beside a right float.
    private void inspectView(Minecraft client, CompoundTag job) {
        var v = VIEWS.get(view);
        var components = job.getListOrEmpty("rendered").stream()
            .map(tag -> ComponentSerialization.CODEC.parse(NbtOps.INSTANCE, tag).getOrThrow()).toList();
        plainRows = components.stream().map(c -> textOf(c.getVisualOrderText())).toList();
        wallPage = 1;
        for (boolean force : List.of(false, true)) {
            client.options.forceUnicodeFont().set(force);
            var proof = new ArrayList<LineProof>();
            int[] checked = {0};
            for (var c : components) {
                var rows = client.font.split(c, v.width);
                float frame = client.font.getSplitter().stringWidth(c.getVisualOrderText());
                if (rows.size() != 1 || frame != v.width)
                    throw new IllegalStateException("Image frame " + v + " force=" + force + " row=" + proof.size()
                        + " advance=" + frame + " split=" + rows.size() + " " + c);
                var line = rows.getFirst();
                float[] x = {0};
                line.accept((index, style, cp) -> {
                    float advance = client.font.getSplitter().stringWidth(
                        FormattedCharSequence.codepoint(cp, style));
                    if (ART.equals(style.getFont()) && advance >= 32) {
                        float expected = view == 0 || checked[0] < 3 ? 0 :
                            checked[0] < 6 ? v.width - 32 : (v.width - 48) / 2;
                        if (x[0] != expected) throw new IllegalStateException("Strip " + checked[0]
                            + " starts at " + x[0] + ", expected " + expected + " in " + v);
                        checked[0]++;
                    }
                    x[0] += advance;
                    return true;
                });
                proof.add(new LineProof(words(line), client.font.getSplitter().stringWidth(body(line)), frame));
            }
            if (checked[0] != (view == 0 ? 5 : 7)) throw new IllegalStateException("Missing illustration strips " + v);
            imageProof.add(proof);
        }
        client.options.forceUnicodeFont().set(v.force);
        lastRevision = job.getIntOr("revision", -1);
    }

    private void figureTick(Minecraft client) throws java.io.IOException {
        View v = VIEWS.get(view);
        if (stage == Stage.FIGURE) {
            var job = poll(client);
            if (job == null || job.getIntOr("revision", -1) <= lastRevision
                    || job.getIntOr("manuscript", -1) != (view == 0 ? 6 : 7)) return;
            if (v.target == 1 && !client.player.getInventory().contains(stack -> stack.is(Items.WRITTEN_BOOK))) return;
            inspectView(client, job);
            if (v.target == 0) {
                client.gui.hud.getChat().clearMessages(false);
                client.gui.hud.toggle();
            }
            if (v.target == 1) client.gui.setScreen(new BookViewScreen(checkBook(client, job)));
            stage = Stage.FRAME_FIGURE;
        } else if (stage == Stage.FRAME_FIGURE && ++screenTicks >= 10) {
            if (v.target == 0 && !pageOnDisplay(client)) return;
            if (v.target == 2) {
                if (!(client.gui.screen() instanceof DialogScreen<?> dialog)) return;
                var lines = dialogLines(client, dialog, v.width);
                if (lines.size() != plainRows.size() || lines.stream().anyMatch(l -> l.frameAdvance != v.width || l.left != 0))
                    throw new IllegalStateException("Illustrated dialog reflow " + lines);
            }
            capture(client, "figure-" + v.label);
            stage = Stage.CAPTURE_FIGURE;
        } else if (stage == Stage.CAPTURE_FIGURE && screenshotSaved) {
            if (v.target == 0) client.gui.hud.toggle();
            if (++view < VIEWS.size()) requestView(client);
            else {
                Files.writeString(client.gameDirectory.toPath().resolve("receipt.json"), new Gson().toJson(imageProof));
                stage = Stage.DONE;
                client.stop();
            }
        }
    }

    private void tick(Minecraft client) {
        try {
            var directory = client.gameDirectory.toPath();
            if (stage == Stage.TITLE && client.gui.screen() instanceof TitleScreen && client.gui.overlay() == null) {
                deadline = System.nanoTime() + 150_000_000_000L;
                try (var reader = Files.newBufferedReader(directory.resolve("proof.json"))) {
                    run = new Gson().fromJson(reader, Run.class);
                }
                edited = "Café 'A' \"B\" \\$(body)\n你好，世界。\n" + Files.readString(directory.resolve("lorem.txt")).strip();
                client.options.japaneseGlyphVariants().set(false);
                open(client);
                stage = Stage.JOINING;
            }
            if (stage != Stage.TITLE && stage != Stage.DONE && System.nanoTime() > deadline) {
                throw new IllegalStateException("Typesetting acceptance timed out at stage " + stage);
            }
            if (client.getSingleplayerServer() == null || client.player == null) return;
            if (stage == Stage.FIGURE || stage == Stage.FRAME_FIGURE || stage == Stage.CAPTURE_FIGURE) {
                figureTick(client);
                return;
            }
            if (stage == Stage.JOINING && client.gui.screen() == null && client.gui.overlay() == null) {
                if (!client.getResourcePackRepository().getSelectedIds().contains("file/spacing.zip")) {
                    throw new IllegalStateException("The spacing resource pack is inactive");
                }
                if (++screenTicks >= 20) {
                    if (Boolean.getBoolean("typesetting.figures")) requestView(client);
                    else {
                        requestFontCase(client);
                        stage = Stage.FONT_CASES;
                    }
                }
            } else if (stage == Stage.FONT_CASES && checkFontCase(client)) {
                if (++fontCase < FONT_CASES.size()) requestFontCase(client);
                else {
                    if (!fontErrors.isEmpty()) throw new IllegalStateException(String.join("\n", fontErrors));
                    try (var writer = Files.newBufferedWriter(directory.resolve("font-cases.json"))) {
                        new Gson().toJson(fontResults, writer);
                    }
                    client.gui.setScreen(null);
                    client.options.forceUnicodeFont().set(false);
                    commands(client, run.setup());
                    stage = Stage.WALL;
                }
            } else if (stage == Stage.WALL && check(client, poll(client), 0, run.quantity(), run.measure())) {
                client.gui.hud.getChat().clearMessages(false);
                client.gui.hud.toggle();
                screenTicks = 0;
                stage = Stage.FRAME_WALL;
            } else if (stage == Stage.FRAME_WALL && ++screenTicks == 3) {
                capture(client, "wall");
                stage = Stage.CAPTURE_WALL;
            } else if (stage == Stage.CAPTURE_WALL && screenshotSaved) {
                client.gui.hud.toggle();
                screenTicks = 0;
                if (!(client.hitResult instanceof EntityHitResult hit) || !(hit.getEntity() instanceof Interaction)) {
                    throw new IllegalStateException("Camera is not pointing at the press interaction entity");
                }
                client.gameMode.interact(client.player, hit.getEntity(), hit, InteractionHand.MAIN_HAND);
                stage = Stage.MENU;
            } else if (stage == Stage.MENU && client.gui.screen() instanceof DialogScreen<?> dialog
                    && ++screenTicks == 10) {
                findBookButton(dialog);
                capture(client, "menu");
                stage = Stage.CAPTURE_MENU;
            } else if (stage == Stage.CAPTURE_MENU && screenshotSaved
                    && client.gui.screen() instanceof DialogScreen<?> dialog) {
                var button = findBookButton(dialog);
                button.onClick(new MouseButtonEvent(button.getX() + button.getWidth() / 2.0,
                    button.getY() + button.getHeight() / 2.0, new MouseButtonInfo(0, 0)), false);
                stage = Stage.BOOK;
            } else if (stage == Stage.BOOK && client.player.getInventory().contains(stack -> stack.is(Items.WRITTEN_BOOK))) {
                var layout = poll(client);
                if (!check(client, layout, 1, run.quantity(), run.measure())) return;
                checkBook(client, layout);
                commands(client, run.next());
                screenTicks = 0;
                stage = Stage.DIALOG;
            } else if (stage == Stage.DIALOG) {
                if (screenTicks == 0 && check(client, poll(client), 2, run.nextQuantity(), run.nextMeasure())) {
                    screenTicks = 1;
                }
                if (screenTicks > 0 && client.gui.screen() instanceof DialogScreen<?> dialog && ++screenTicks == 10) {
                    checkDialog(client, dialog);
                    capture(client, "dialog");
                    stage = Stage.CAPTURE_DIALOG;
                }
            } else if (stage == Stage.CAPTURE_DIALOG && screenshotSaved) {
                client.gui.setScreen(null);
                commands(client, List.of("clear @s minecraft:written_book",
                    "data modify storage typesetting:layout input merge value {target:0,width:114,profile:2}",
                    "trigger type.action set 70"));
                stage = Stage.EDITOR;
            } else if (stage == Stage.EDITOR && client.gui.screen() instanceof DialogScreen<?> dialog) {
                submitText = fillForm(dialog);
                screenTicks = 0;
                stage = Stage.FRAME_EDITOR;
            } else if (stage == Stage.FRAME_EDITOR && ++screenTicks == 4) {
                capture(client, "plain-editor");
                stage = Stage.CAPTURE_EDITOR;
            } else if (stage == Stage.CAPTURE_EDITOR && screenshotSaved) {
                submitText.onClick(new MouseButtonEvent(submitText.getX() + 2, submitText.getY() + 2,
                    new MouseButtonInfo(0, 0)), false);
                stage = Stage.EDITED;
            } else if (stage == Stage.EDITED && checkPlain(client, 114, 0, false)) {
                commands(client, List.of("data modify storage typesetting:layout input.profile set value 0", "trigger type.action set 73"));
                stage = Stage.LOREM;
            } else if (stage == Stage.LOREM && checkPlain(client, plainWidth, 0, true)) {
                client.gui.hud.getChat().clearMessages(false);
                client.gui.hud.toggle();
                screenTicks = 0;
                stage = Stage.FRAME_LOREM;
            } else if (stage == Stage.FRAME_LOREM && ++screenTicks >= 6 && pageOnDisplay(client)) {
                String view = switch (sampleProfile) {
                    case 0 -> "";
                    case 1 -> "uniform-";
                    default -> forcedView ? "shared-forced-" : "shared-normal-";
                };
                capture(client, "lorem-" + view + plainWidth);
                stage = Stage.CAPTURE_LOREM;
            } else if (stage == Stage.CAPTURE_LOREM && screenshotSaved) {
                if (sampleProfile == 2 && !forcedView) {
                    forcedView = true;
                    client.options.forceUnicodeFont().set(true);
                    screenTicks = 0;
                    stage = Stage.FRAME_LOREM;
                } else if (plainWidth == 114) {
                    forcedView = false;
                    client.options.forceUnicodeFont().set(false);
                    client.gui.hud.toggle();
                    plainWidth = 75;
                    commands(client, List.of("trigger type.width set 75"));
                    stage = Stage.LOREM;
                } else if (sampleProfile == 1) {
                    client.gui.hud.toggle();
                    nextProfile(client);
                } else if (sampleProfile == 2) {
                    try (var writer = Files.newBufferedWriter(directory.resolve("lorem.json"))) {
                        new Gson().toJson(paragraphs, writer);
                    }
                    try (var writer = Files.newBufferedWriter(directory.resolve("receipt.json"))) {
                        new Gson().toJson(layouts, writer);
                    }
                    client.stop();
                    stage = Stage.DONE;
                } else {
                    wallPage++;
                    commands(client, List.of("trigger type.action set 81"));
                    stage = Stage.TURN_WALL;
                }
            } else if (stage == Stage.TURN_WALL && pageOnDisplay(client)) {
                if (8 * wallPage < plainRows.size()) {
                    wallPage++;
                    commands(client, List.of("trigger type.action set 81"));
                } else {
                    if (!paragraphs.getLast().rows().getLast().text().endsWith("laborum."))
                        throw new IllegalStateException("Last word missing");
                    screenTicks = 0;
                    stage = Stage.FRAME_LAST;
                }
            } else if (stage == Stage.FRAME_LAST && ++screenTicks >= 6 && pageOnDisplay(client)) {
                capture(client, "lorem-last");
                stage = Stage.LAST_WALL;
            } else if (stage == Stage.LAST_WALL && screenshotSaved) {
                client.gui.hud.toggle();
                commands(client, List.of("trigger type.action set 11"));
                stage = Stage.LOREM_BOOK;
            } else if (stage == Stage.LOREM_BOOK && client.player.getInventory().contains(stack -> stack.is(Items.WRITTEN_BOOK))
                    && checkPlain(client, 114, 1, true)) {
                screenTicks = 0;
                stage = Stage.FRAME_BOOK;
            } else if (stage == Stage.FRAME_BOOK && ++screenTicks == 4) {
                capture(client, "lorem-book");
                stage = Stage.CAPTURE_BOOK;
            } else if (stage == Stage.CAPTURE_BOOK && screenshotSaved) {
                client.gui.setScreen(null);
                nextProfile(client);
            }
        } catch (Exception error) {
            throw new IllegalStateException(error);
        }
    }
}
