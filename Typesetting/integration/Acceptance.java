package typesetting.integration;

import com.mojang.authlib.GameProfile;
import io.netty.channel.ChannelFutureListener;
import io.netty.channel.embedded.EmbeddedChannel;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.lang.reflect.Field;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.atomic.AtomicReference;
import net.minecraft.commands.Commands;
import net.minecraft.commands.execution.ExecutionContext;
import net.minecraft.commands.execution.TraceCallbacks;
import net.minecraft.core.BlockPos;
import net.minecraft.core.component.DataComponents;
import net.minecraft.core.registries.Registries;
import net.minecraft.nbt.NbtOps;
import net.minecraft.network.chat.ComponentSerialization;
import net.minecraft.resources.RegistryOps;
import net.minecraft.server.commands.data.EntityDataAccessor;
import net.minecraft.gametest.framework.GameTestHelper;
import net.minecraft.gametest.framework.TestFunctionLoader;
import net.minecraft.nbt.CompoundTag;
import net.minecraft.nbt.StringTag;
import net.minecraft.network.Connection;
import net.minecraft.network.protocol.Packet;
import net.minecraft.network.protocol.PacketFlow;
import net.minecraft.network.protocol.common.ClientboundShowDialogPacket;
import net.minecraft.network.protocol.game.ServerboundPlayerLoadedPacket;
import net.minecraft.resources.Identifier;
import net.minecraft.resources.ResourceKey;
import net.minecraft.server.dialog.NoticeDialog;
import net.minecraft.server.dialog.body.PlainMessage;
import net.minecraft.server.level.ServerPlayer;
import net.minecraft.server.network.CommonListenerCookie;
import net.minecraft.server.network.Filterable;
import net.minecraft.world.InteractionHand;
import net.minecraft.world.entity.Display;
import net.minecraft.world.item.ItemStack;
import net.minecraft.world.item.Items;
import net.minecraft.world.item.component.WritableBookContent;
import net.minecraft.world.level.block.entity.SignBlockEntity;
import net.minecraft.world.level.block.entity.SignTextSlot;
import net.minecraft.world.level.block.Blocks;
import net.minecraft.world.scores.ScoreHolder;

public final class Acceptance {
    public static void main(String[] args) throws Exception {
        TestFunctionLoader.registerLoader(registrar -> {
            registrar.accept(ResourceKey.create(Registries.TEST_FUNCTION, id("typesetting_test:solver")),
                Acceptance::solver);
            registrar.accept(ResourceKey.create(Registries.TEST_FUNCTION, id("typesetting_test:press")),
                Boolean.getBoolean("typesetting.benchmark") ? Acceptance::benchmark : Acceptance::press);
        });
        net.minecraft.gametest.Main.main(args);
    }

    private static Identifier id(String text) {
        return Identifier.parse(text);
    }

    private static void command(GameTestHelper test, ServerPlayer player, String text) {
        var server = test.getLevel().getServer();
        var source = server.createCommandSourceStack().withSuppressedOutput();
        if (player != null) source = source.withEntity(player).withPosition(player.position());
        if (player != null && text.startsWith("trigger ")) source = player.createCommandSourceStack().withSuppressedOutput();
        server.getCommands().performPrefixedCommand(source, text);
    }

    private static CompoundTag storage(GameTestHelper test, String location) {
        return test.getLevel().getServer().getCommandStorage().get(id(location));
    }

    private static CompoundTag layout(GameTestHelper test, String key) {
        return storage(test, "typesetting:layout").getCompoundOrEmpty(key);
    }

    private static int revision(GameTestHelper test) {
        return layout(test, "control").getIntOr("revision", -1);
    }

    private static int status(GameTestHelper test) {
        return layout(test, "control").getIntOr("status", -1);
    }

    private record Sample(String name, int width, int profile, int language, int insetLines, String source) {}

    private static final class Meter implements TraceCallbacks {
        private long quota;
        private long commands;
        private long reads;
        private int slices;

        public void onCommand(int depth, String text) {
            commands++;
            if (text.contains("data get storage typesetting:")) reads++;
        }
        public void onReturn(int depth, String text, int result) {}
        public void onCall(int depth, Identifier function, int size) {}
        public void onError(String message) {}
        public void close() {}
    }

    private static int taskScore(GameTestHelper test, String key) {
        var board = test.getLevel().getScoreboard();
        var score = board.getPlayerScoreInfo(ScoreHolder.forNameOnly("#task." + key), board.getObjective("typesetting.oria"));
        return score == null ? 0 : score.value();
    }

    // Measure a fresh command context for each resume. Clear its next scheduled wake
    // so only this driver advances the metered task, once per server tick.
    private static void resumeMetered(GameTestHelper test, Field quota, Meter meter) {
        var server = test.getLevel().getServer();
        var source = server.createCommandSourceStack().withSuppressedOutput();
        var running = new AtomicReference<ExecutionContext<?>>();
        int[] initial = new int[1];
        try {
            Commands.executeCommandInContext(source, context -> {
                running.set(context);
                context.tracer(meter);
                try {
                    initial[0] = quota.getInt(context);
                } catch (IllegalAccessException e) {
                    throw new AssertionError(e);
                }
                server.getCommands().performPrefixedCommand(source, "function typesetting:zz_oria/task/resume");
            });
            int used = initial[0] - quota.getInt(running.get());
            test.assertTrue(used > 0 && used <= 12000, "Unexpected resume quota " + used);
            if (taskScore(test, "phase") != 0) command(test, null, "schedule clear typesetting:zz_oria/task/resume");
            meter.quota += used;
            meter.slices++;
        } catch (IllegalAccessException e) {
            throw new AssertionError(e);
        }
    }

    private static void benchmark(GameTestHelper test) {
        Field quota;
        try {
            quota = ExecutionContext.class.getDeclaredField("commandQuota");
            quota.setAccessible(true);
        } catch (ReflectiveOperationException e) {
            throw new AssertionError(e);
        }
        var player = join(test, new TestConnection());
        String lorem = storage(test, "typesetting:layout").getStringOr("text", "");
        boolean sweep = Boolean.getBoolean("typesetting.sweep");
        var cases = new ArrayList<>(List.of(
            new Sample("cold114", 114, 0, 2, 0, lorem),
            new Sample("warm75", 75, 0, 2, 0, lorem),
            new Sample("warm114", 114, 0, 2, 0, lorem),
            new Sample("repeat114", 114, 0, 2, 0, lorem),
            new Sample("unhyphenated", 114, 0, 0, 0, lorem),
            new Sample("edited", 75, 0, 2, 0, lorem.replaceFirst("Lorem", "lorem")),
            new Sample("cold75", 75, 0, 2, 0, lorem),
            new Sample("warm192", 192, 0, 2, 0, lorem),
            new Sample("uniform", 114, 1, 2, 0, lorem),
            new Sample("uniform75", 75, 1, 2, 0, lorem),
            new Sample("shared114", 114, 2, 2, 0, lorem),
            new Sample("shared75", 75, 2, 2, 0, lorem),
            new Sample("shaped", 114, 2, 2, 3, lorem),
            new Sample("short", 114, 0, 2, 0, "A short text."),
            // Intervening publications force actual cold starts in both runs.
            new Sample("sharedCold75", 75, 2, 2, 0, lorem),
            new Sample("sharedRepeat75", 75, 2, 2, 0, lorem),
            new Sample("paragraphs", 75, 2, 0, 0, "North-east gate.\n\nMine\u00adcart\nA-B-\nC-D"),
            new Sample("sharedCold114", 114, 2, 2, 0, lorem),
            new Sample("sharedRepeat114", 114, 2, 2, 0, lorem),
            new Sample("mixed", 114, 2, 1, 0, "Hello，世界。 Minecart 123 中文 (test).\n你好！")));
        if (sweep) {
            for (int profile = 0; profile < 3; profile++)
                for (int w = 60; w <= 192; w++)
                    cases.add(new Sample("w" + w + "p" + profile, w, profile, 2, 0, lorem));
        }
        var sequence = test.startSequence();
        sequence.thenExecute(() -> command(test, player, "function typesetting:press"))
            .thenWaitUntil(() -> test.assertTrue(layout(test, "control").getIntOr("delivered", -1) == revision(test),
                "Waiting for the initial edition"));
        var reference = new ArrayList<CompoundTag>();
        var ticks = new ArrayList<Long>();
        for (boolean metered : sweep ? List.of(false) : List.of(false, true)) {
            for (int i = 0; i < cases.size(); i++) {
                int index = i;
                Sample sample = cases.get(i);
                long[] start = new long[1];
                int[] requested = new int[1];
                var meter = new Meter();
                sequence.thenExecute(() -> {
                    inputs(test, 5, 16, sample.profile, sample.width, sample.insetLines == 0 ? 0 : 32, sample.insetLines, 0);
                    command(test, null, "data modify storage typesetting:layout input.hyphenation set value " + sample.language);
                    command(test, null, "data modify storage typesetting:layout text set value " + StringTag.quoteAndEscape(sample.source));
                    command(test, player, "function typesetting:text");
                    start[0] = test.getTick();
                    requested[0] = revision(test);
                    test.assertTrue(status(test) == 1, "Failed to submit " + sample.name);
                    if (metered) {
                        command(test, null, "schedule clear typesetting:work");
                        command(test, null, "function typesetting:work");
                        command(test, null, "schedule clear typesetting:zz_oria/task/resume");
                    }
                }).thenWaitUntil(() -> {
                    if (metered && taskScore(test, "phase") == 1) {
                        resumeMetered(test, quota, meter);
                    }
                    test.assertTrue(layout(test, "control").getIntOr("delivered", -1) == requested[0],
                        "Waiting for " + sample.name);
                }).thenExecute(() -> {
                    var job = ready(test, requested[0]).copy();
                    checkLines(test, job);
                    test.assertTrue(wallContainsLayout(test, player), "Wall mismatch for " + sample.name);
                    job.remove("revision");
                    if (!metered) {
                        if (!sweep) reference.add(job);
                        ticks.add(test.getTick() - start[0]);
                        try {
                            Files.writeString(Path.of(sample.name + ".snbt"), job.toString());
                        } catch (IOException e) {
                            throw new UncheckedIOException(e);
                        }
                    } else {
                        test.assertTrue(reference.get(index).equals(job) && meter.slices == taskScore(test, "slices")
                                && meter.commands > 0 && meter.slices + 2 == ticks.get(index),
                            "Metering changed the output or missed a callback for " + sample.name);
                        System.out.printf("TYPESETTING BENCH %s commands=%d quota=%d ticks=%d slices=%d rows=%d reads=%d%n",
                            sample.name, meter.commands, meter.quota, ticks.get(index), meter.slices,
                            job.getListOrEmpty("lines").size(), meter.reads);
                    }
                });
            }
        }
        if (sweep) sequence.thenExecute(() -> System.out.println("TYPESETTING sweep " + cases.size() + " publications"));
        sequence.thenSucceed();
    }

    private static void solver(GameTestHelper test) {
        command(test, null, "function solver_test:test");
        test.succeedWhen(() -> {
            var checks = storage(test, "solver_test:results").getListOrEmpty("checks");
            test.assertTrue(checks.size() == 9, "Expected nine solver results, found " + checks);
            for (int i = 0; i < checks.size(); i++) {
                test.assertTrue(checks.getIntOr(i, 0) == 1, "Solver fixture " + i + " failed: " + checks);
            }
            System.out.println("TYPESETTING solver " + checks + " after " + test.getTick() + " ticks");
        });
    }

    private static final class TestConnection extends Connection {
        private ClientboundShowDialogPacket dialog;

        private TestConnection() {
            super(PacketFlow.SERVERBOUND);
        }

        @Override
        public void send(Packet<?> packet, ChannelFutureListener listener, boolean flush) {
            if (packet instanceof ClientboundShowDialogPacket show) dialog = show;
            super.send(packet, listener, flush);
        }
    }

    private static ServerPlayer join(GameTestHelper test, TestConnection connection) {
        var level = test.getLevel();
        var server = level.getServer();
        var profile = new GameProfile(UUID.randomUUID(), "PressTester");
        var cookie = CommonListenerCookie.createInitial(profile, false);
        var player = new ServerPlayer(server, level, profile, cookie.clientInformation());
        new EmbeddedChannel(connection);
        server.getPlayerList().placeNewPlayer(connection, player, cookie);
        player.connection.handleAcceptPlayerLoad(new ServerboundPlayerLoadedPacket());
        var origin = test.absolutePos(new BlockPos(0, 2, 0));
        // Keep the platform and both signs inside one loaded test chunk.
        var pos = new BlockPos((origin.getX() & ~15) + 8, origin.getY(), (origin.getZ() & ~15) + 8);
        level.getChunkAt(pos);
        player.setPos(pos.getX() + 0.5, pos.getY(), pos.getZ() + 0.5);
        return player;
    }

    private static void inputs(GameTestHelper test, int manuscript, int quantity,
                               int profile, int width, int inset, int insetLines, int target) {
        command(test, null, "data modify storage typesetting:layout input merge value " +
            "{manuscript:%d,quantity:%d,profile:%d,width:%d,inset:%d,insetLines:%d,target:%d}"
                .formatted(manuscript, quantity, profile, width, inset, insetLines, target));
    }

    private static CompoundTag ready(GameTestHelper test, int expectedRevision) {
        var result = layout(test, "published");
        test.assertTrue(status(test) == 2 && result.getIntOr("revision", -1) == expectedRevision,
            "Expected ready revision " + expectedRevision + ", found " + layout(test, "control"));
        return result;
    }

    private static CompoundTag afterTrigger(GameTestHelper test, int previousRevision) {
        int requested = revision(test);
        test.assertTrue(requested > previousRevision, "Player trigger did not submit another revision");
        return ready(test, requested);
    }

    private static int tracking2(GameTestHelper test, CompoundTag row, boolean forced) {
        var spans = row.getListOrEmpty("extra");
        int total = 0;
        for (int j = 0; j < spans.size(); j++) {
            var span = spans.getCompoundOrEmpty(j);
            if (!span.getStringOr("font", "").equals("typesetting:tracking")) continue;
            var text = span.getStringOr("text", "");
            int code = text.length() == 1 ? text.charAt(0) - 0xe030 : -1;
            String prev = spans.getCompoundOrEmpty(j - 1).getStringOr("text", "");
            String next = spans.getCompoundOrEmpty(j + 1).getStringOr("text", "");
            test.assertTrue(code >= 0 && code <= 8 && code != 4 && j > 0 && !prev.isEmpty() && !next.isEmpty()
                && Character.isLetter(prev.charAt(prev.length() - 1)) && Character.isLetter(next.charAt(0)),
                "Tracking must be a single half-step between letters");
            total += (forced ? code % 3 : code / 3) - 1;
        }
        return total;
    }

    private static List<Integer> checkLines(GameTestHelper test, CompoundTag result) {
        var boxes = result.getListOrEmpty("boxes");
        var lines = result.getListOrEmpty("lines");
        var rendered = result.getListOrEmpty("rendered");
        var profile = result.getIntOr("profile", -1);
        var width = result.getIntOr("width", -1);
        var inset = result.getIntOr("inset", -1);
        var insetLines = result.getIntOr("insetLines", -1);
        test.assertTrue(!lines.isEmpty() && rendered.size() == lines.size(), "Missing line components");
        List<Integer> stops = new ArrayList<>();
        int start = 0;
        for (int i = 0; i < lines.size(); i++) {
            var line = lines.getCompoundOrEmpty(i);
            int stop = line.getIntOr("stop", -1);
            int indent = i < insetLines ? inset : 0;
            int delta = line.getIntOr("delta", Integer.MAX_VALUE);
            test.assertTrue(line.getIntOr("first", -1) == start && start < stop && stop <= boxes.size(),
                "Line " + i + " does not cover the next whole boxes: " + line);
            test.assertTrue(line.getIntOr("indent", -1) == indent && line.getIntOr("width", -1) == width - indent,
                "Line " + i + " has the wrong geometry: " + line);
            int normal = 0, uniform = 0, stretch = 0, shrink = 0;
            for (int j = start; j < stop; j++) {
                var box = boxes.getCompoundOrEmpty(j);
                normal += box.getIntOr("normal2", -1);
                uniform += box.getIntOr("uniform2", -1);
                if (j > start) {
                    normal += box.getIntOr("gap", -1) * 2;
                    uniform += box.getIntOr("gap", -1) * 2;
                    stretch += box.getIntOr("stretch", -1);
                    shrink += box.getIntOr("shrink", -1);
                }
                if (j + 1 < stop) {
                    test.assertTrue(box.getIntOr("penalty", 0) > -10000, "Line spans a forced break");
                }
            }
            if (stop < boxes.size()) {
                var box = boxes.getCompoundOrEmpty(stop - 1);
                test.assertTrue(box.getIntOr("penalty", 0) < 10000, "Line uses a forbidden break");
                normal += box.getIntOr("suffixNormal2", 0);
                uniform += box.getIntOr("suffixUniform2", 0);
            }
            int measured = switch (profile) {
                case 0 -> normal;
                case 1 -> uniform;
                default -> Math.max(normal, uniform);
            };
            int tracking = tracking2(test, rendered.getCompoundOrEmpty(i), profile == 1 || (profile == 2 && uniform > normal));
            test.assertTrue(delta >= -shrink && delta <= stretch && measured + 2 * delta + tracking <= 2 * (width - indent),
                "Line " + i + " exceeds the declared elasticity or width");
            if (result.getIntOr("centered", 0) != 0) {
                test.assertTrue(delta == 0, "Centered line adjusted the natural glue");
            }
            test.assertFalse(rendered.getCompoundOrEmpty(i).getListOrEmpty("extra").isEmpty(),
                "Missing component spans for line " + i);
            stops.add(stop);
            start = stop;
        }
        test.assertTrue(start == boxes.size(), "Last line omits manuscript boxes");
        return stops;
    }

    private static void checkMixed(GameTestHelper test, CompoundTag result) {
        var text = new StringBuilder();
        boolean bold = false;
        boolean uniform = false;
        for (var row : result.getListOrEmpty("rendered")) {
            for (var span : ((CompoundTag) row).getListOrEmpty("extra")) {
                var style = (CompoundTag) span;
                var run = style.getStringOr("text", "");
                text.append(run);
                bold |= run.equals("守夜人。") && style.getBooleanOr("bold", false);
                uniform |= run.equals("Gate") && style.getStringOr("font", "").equals("minecraft:uniform");
            }
        }
        test.assertTrue(text.toString().contains("128 支火把。") && bold && uniform,
            "Missing live quantity or mixed glyph styles: " + text);
        for (var entry : result.getListOrEmpty("boxes")) {
            var box = (CompoundTag) entry;
            var combined = new StringBuilder();
            for (var span : box.getListOrEmpty("spans")) {
                combined.append(((CompoundTag) span).getStringOr("text", ""));
            }
            if (combined.toString().equals("128 支火把。")) {
                // Half-pixel advances for the digits are 12+12+12 and 6+8+8.
                // Both profiles add 8 for the space and 72 for the four CJK glyphs.
                test.assertTrue(box.getIntOr("normal2", -1) == 116 &&
                    box.getIntOr("uniform2", -1) == 102, "Wrong width for the live quantity: " + box);
                return;
            }
        }
        test.fail("Number and unit were not kept in one indivisible box");
    }

    private static boolean wallContainsLayout(GameTestHelper test, ServerPlayer owner) {
        var published = layout(test, "published");
        var rows = published.getListOrEmpty("rendered");
        var geometry = published.getListOrEmpty("lines");
        var expected = new ArrayList<String>();
        var edition = storage(test, "typesetting:wall").getCompoundOrEmpty("edition");
        int first = 8 * (edition.getIntOr("page", 1) - 1);
        if (first < 0 || first >= rows.size()) return false;
        for (int i = first; i < Math.min(first + 8, rows.size()); i++) {
            var text = new StringBuilder();
            for (var span : rows.getCompoundOrEmpty(i).getListOrEmpty("extra")) {
                text.append(((CompoundTag) span).getStringOr("text", ""));
            }
            expected.add(text.toString());
        }
        for (var entity : test.getLevel().getAllEntities()) {
            if (!(entity instanceof Display.TextDisplay) || !entity.entityTags().contains("typesetting.row")
                || entity.distanceToSqr(owner) >= 64) continue;
            var data = new EntityDataAccessor(entity).getData();
            var text = ComponentSerialization.CODEC.parse(
                RegistryOps.create(NbtOps.INSTANCE, test.getLevel().registryAccess()), data.get("text"))
                .result();
            if (text.isEmpty()) return false;
            var actual = text.get().getString().split("\n", -1);
            if (actual.length != expected.size()) return false;
            for (int i = 0; i < actual.length; i++) {
                String content = expected.get(i);
                if (!actual[i].endsWith(content)) return false;
                int inset = 0;
                for (int j = 0; j < actual[i].length() - content.length(); j++) {
                    int bit = actual[i].charAt(j) - 0xe000;
                    if (bit < 0 || bit > 3) return false;
                    inset += 1 << bit;
                }
                int padding = published.getIntOr("manuscript", -1) >= 6 ? 0
                    : geometry.getCompoundOrEmpty(first + i).getIntOr("indent", -1);
                if (inset != padding) return false;
            }
            return true;
        }
        return false;
    }

    private static boolean signContainsText(GameTestHelper test, boolean hanging) {
        for (var entity : test.getLevel().getAllEntities()) {
            if (!entity.entityTags().contains("typesetting.anchor")) continue;
            var pos = entity.blockPosition().offset(hanging ? 2 : -2, hanging ? 2 : 1, 0);
            if (!(test.getLevel().getBlockEntity(pos) instanceof SignBlockEntity sign)) return false;
            var messages = sign.getText(SignTextSlot.FRONT).getMessages(false);
            var rows = layout(test, "published").getListOrEmpty("rendered");
            if (messages.size() != 4 || rows.isEmpty()) return false;
            for (int i = 0; i < 4; i++) {
                String expected = "";
                if (i == 3 && rows.size() > 4) expected = "See book";
                else if (i < rows.size()) expected = ComponentSerialization.CODEC
                    .parse(NbtOps.INSTANCE, rows.get(i)).getOrThrow().getString();
                if (!messages.get(i).getString().equals(expected)) return false;
            }
            return true;
        }
        return false;
    }

    private static boolean bookContainsQuantity(ServerPlayer player, String quantity) {
        return player.getInventory().contains(stack -> {
            if (!stack.is(Items.WRITTEN_BOOK)) return false;
            var book = stack.get(DataComponents.WRITTEN_BOOK_CONTENT);
            return book != null && book.getPages(false).stream()
                .anyMatch(page -> page.getString().contains(quantity));
        });
    }

    private static void checkCustom(GameTestHelper test, CompoundTag result) {
        test.assertTrue(result.getIntOr("manuscript", -1) == 4 && result.getIntOr("width", -1) == 60,
            "Custom entry did not retain the requested wall geometry");
        test.assertTrue(checkLines(test, result).equals(List.of(1, 2)),
            "Custom forced break must separate two boxes that would fit together");
        var boxes = result.getListOrEmpty("boxes");
        test.assertTrue(boxes.size() == 2, "A staged edit changed the private custom snapshot");
        var first = boxes.getCompoundOrEmpty(0);
        var second = boxes.getCompoundOrEmpty(1);
        test.assertTrue(first.getIntOr("normal2", -1) == 46 && first.getIntOr("uniform2", -1) == 32
            && first.getIntOr("suffixNormal2", -1) == 12 && first.getIntOr("suffixUniform2", -1) == 6
            && second.getIntOr("normal2", -1) == 30 && second.getIntOr("uniform2", -1) == 30,
            "Custom half-pixel advances changed in the snapshot");
        var rendered = result.getListOrEmpty("rendered");
        var firstSpans = rendered.getCompoundOrEmpty(0).getListOrEmpty("extra");
        var secondSpans = rendered.getCompoundOrEmpty(1).getListOrEmpty("extra");
        test.assertTrue(firstSpans.size() == 3 && secondSpans.size() == 2 &&
            firstSpans.getCompoundOrEmpty(2).getStringOr("font", "").equals("typesetting:line_end") &&
            secondSpans.getCompoundOrEmpty(1).getStringOr("font", "").equals("typesetting:line_end") &&
            firstSpans.getCompoundOrEmpty(0).getStringOr("text", "").equals("Mark") &&
            firstSpans.getCompoundOrEmpty(1).getStringOr("text", "").equals("-") &&
            secondSpans.getCompoundOrEmpty(0).getStringOr("text", "").equals("Gate") &&
            secondSpans.getCompoundOrEmpty(0).getStringOr("font", "").equals("minecraft:uniform"),
            "Custom text, suffix or style changed before rendering");
    }

    private static String boxText(CompoundTag box) {
        return box.getListOrEmpty("spans").stream().map(span -> ((CompoundTag)span).getStringOr("text", ""))
            .collect(java.util.stream.Collectors.joining());
    }

    private static boolean hasFrame(CompoundTag job) {
        var rows = job.getListOrEmpty("rendered");
        var spans = rows.getCompoundOrEmpty(rows.size() - 1).getListOrEmpty("extra");
        return spans.getCompoundOrEmpty(spans.size() - 1).getStringOr("font", "").equals("typesetting:line_end");
    }

    private static void checkLorem(GameTestHelper test, CompoundTag job, String source) {
        var boxes = job.getListOrEmpty("boxes");
        var rows = job.getListOrEmpty("lines");
        var original = new StringBuilder();
        for (var entry : boxes) {
            var box = (CompoundTag) entry;
            if (box.getIntOr("gap", 0) != 0) original.append(' ');
            original.append(boxText(box));
        }
        var pages = job.getListOrEmpty("sourcePages");
        String saved = pages.stream().map(tag -> tag.asString().orElseThrow()).collect(java.util.stream.Collectors.joining(" "));
        test.assertTrue(original.toString().equals(source) && source.split(" ").length == 69 && saved.equals(source),
            "Lost text or inserted a permanent hyphen");
        test.assertTrue(boxes.size() > 69 && job.getIntOr("manuscript", -1) == 5, "Missing automatic discretionary breaks");
        checkLines(test, job);
        int width = job.getIntOr("width", 0), full = 0, streak = 0, longest = 0, hyphens = 0;
        double maxGap = 0, gapSum = 0;
        for (int i = 0; i < rows.size() - 1; i++) {
            var row = rows.getCompoundOrEmpty(i);
            int stop = row.getIntOr("stop", -1), first = row.getIntOr("first", -1);
            int body2 = 2 * row.getIntOr("delta", 0) + boxes.getCompoundOrEmpty(stop - 1).getIntOr("suffixNormal2", 0);
            for (int j = first; j < stop; j++) {
                var b = boxes.getCompoundOrEmpty(j);
                body2 += b.getIntOr("normal2", -1) + (j > first ? 2 * b.getIntOr("gap", 0) : 0);
            }
            body2 += tracking2(test, job.getListOrEmpty("rendered").getCompoundOrEmpty(i), false);
            if (boxes.getCompoundOrEmpty(stop - 1).getIntOr("flagged", 0) != 0) {
                hyphens++;
                longest = Math.max(longest, ++streak);
            } else streak = 0;
            double gap = width - body2 / 2.0;
            if (gap == 0) full++;
            maxGap = Math.max(maxGap, gap);
            gapSum += gap;
        }
        int bodyRows = rows.size() - 1;
        System.out.printf("TYPESETTING Lorem %d px: %d boxes, %d rows, %d/%d full, total right gap %.1f px, "
            + "max %.1f px, %d hyphens, longest run %d%n",
            width, boxes.size(), rows.size(), full, bodyRows, gapSum, maxGap, hyphens, longest);
        test.assertTrue(width == 114 ? full == bodyRows : full * 5 >= bodyRows * 4 && gapSum <= 20 && maxGap <= 10,
            "Visible right margin regressed at " + width + " px");
        test.assertTrue(longest <= 2 && hyphens <= 10, "Excessive hyphenation at " + width + " px");
    }

    private static boolean hasArt(CompoundTag job, int row) {
        return job.getListOrEmpty("rendered").getCompoundOrEmpty(row).getListOrEmpty("extra").stream()
            .anyMatch(s -> ((CompoundTag)s).getStringOr("font", "").equals("typesetting:illustration"));
    }

    private static void illustrations(GameTestHelper test, ServerPlayer player,
            net.minecraft.gametest.framework.GameTestSequence sequence) {
        int[] requested = {-1};
        var saved = new AtomicReference<CompoundTag>();
        String line = "{spans:[{text:'A'}]},";
        String copy = "Bring a torch to the mine and mark the east gate before the next cart arrives.";
        for (int mode : List.of(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10)) {
            int target = mode == 4 ? 1 : mode == 5 ? 2 : mode == 6 ? 3 : 0;
            int width = mode == 3 ? 75 : mode == 8 ? 192 : 114;
            String document = switch (mode) {
                case 0 -> "[{image:1,spans:[{text:'" + copy + "'}]}]";
                case 1 -> "[{image:1,side:2,spans:[{text:'" + copy + "'}]}]";
                case 2 -> "[" + line.repeat(7) + "{image:1,side:3,spans:[{text:'Below'}]}]";
                case 3 -> "[{image:2,spans:[{text:'Torch'}]}]";
                case 4 -> "[" + line.repeat(13) + "{image:1,side:2,spans:[{text:'Book'}]}]";
                case 5 -> "[{spans:[{text:'Gate',bold:true},{text:' Mine ',italic:true}," +
                    "{type:'object',object:'atlas',atlas:'minecraft:items',sprite:'minecraft:item/diamond'}]}]";
                case 6 -> "[{spans:[{icon:1},{text:' Gate'}]}]";
                case 7 -> "[{image:1,spans:[{text:'A'}]},{spans:[{text:'B'}]}]";
                case 9 -> "[{spans:[{text:'A',bold:true,italic:true},{text:'B',font:'minecraft:uniform'},{text:'矿',bold:true}]}]";
                case 10 -> "[{spans:[{type:'object',object:'player',player:'OriaPlayer'},{icon:2}]}]";
                default -> "[{image:2,spans:[{text:'" + copy + " " + copy + "'}]}]";
            };
            sequence.thenExecute(() -> {
                inputs(test, 6, 16, 2, width, 0, 0, target);
                command(test, null, "data modify storage typesetting:layout input.hyphenation set value 0");
                command(test, null, "data modify storage typesetting:layout document set value " + document);
                command(test, player, "function typesetting:document");
                requested[0] = revision(test);
                command(test, null, "data modify storage typesetting:layout document set value []");
            }).thenWaitUntil(() -> test.assertTrue(status(test) >= 3 ||
                layout(test, "control").getIntOr("delivered", -1) == requested[0], "Waiting for illustrated page"))
            .thenExecute(() -> {
                test.assertTrue(status(test) == 2, "Image case " + mode + " failed " + layout(test, "control"));
                var job = ready(test, requested[0]);
                var plans = job.getListOrEmpty("lines");
                test.assertTrue(plans.size() == job.getListOrEmpty("rendered").size(), "Physical row count");
                if (mode == 0 || mode == 1 || mode == 8) {
                    int rows = mode == 8 ? 5 : 3, inset = mode == 8 ? 68 : 36;
                    for (int i = 0; i < rows; i++) {
                        var row = plans.getCompoundOrEmpty(i);
                        test.assertTrue(hasArt(job, i) && row.getIntOr("indent", -1) == (mode == 1 ? 0 : inset)
                            && row.getIntOr("width", -1) == width - inset, "Float " + mode + " row " + i + " " + row);
                    }
                    if (plans.size() > rows) test.assertTrue(plans.getCompoundOrEmpty(rows).getIntOr("width", -1) == width,
                        "Width not restored below figure");
                } else if (mode == 2 || mode == 4) {
                    int first = mode == 2 ? 8 : 14;
                    test.assertTrue(!hasArt(job, first - 1) && hasArt(job, first) && hasArt(job, first + 2),
                        "Page split an image");
                    if (mode == 2) test.assertTrue(plans.getCompoundOrEmpty(11).getIntOr("first", -1) == 7,
                        "Block consumed text");
                } else if (mode == 3) {
                    test.assertTrue(plans.size() == 6 && plans.getCompoundOrEmpty(5).getIntOr("width", -1) == 75,
                        "Overwide word should clear a five-row float");
                } else if (mode == 5) {
                    int n = 0, u = 0;
                    for (var t : job.getListOrEmpty("boxes")) {
                        var box = (CompoundTag)t;
                        n += box.getIntOr("normal2", 0) + 2 * box.getIntOr("gap", 0);
                        u += box.getIntOr("uniform2", 0) + 2 * box.getIntOr("gap", 0);
                    }
                    test.assertTrue(n == 124 && u == 96, "Wrong run widths " + n + "/" + u);
                } else if (mode == 6) test.assertTrue(hasArt(job, 0), "Inline image missing on sign");
                else if (mode == 9) {
                    var boxes = job.getListOrEmpty("boxes");
                    test.assertTrue(boxes.size() == 3 && boxes.getCompoundOrEmpty(0).getIntOr("penalty", 0) == 10000
                        && boxes.getCompoundOrEmpty(0).getIntOr("normal2", 0) == 14
                        && boxes.getCompoundOrEmpty(1).getIntOr("normal2", 0) == 8
                        && boxes.getCompoundOrEmpty(2).getIntOr("uniform2", 0) == 19,
                        "Word split or glyph advances changed across style boundaries");
                } else if (mode == 10) {
                    test.assertTrue(job.getListOrEmpty("boxes").getCompoundOrEmpty(0).getIntOr("normal2", 0) == 16,
                        "Player head was not measured");
                } else test.assertTrue(plans.size() == 4 && hasArt(job, 2) && !hasArt(job, 3),
                    "Next paragraph overlapped the last image strip");
                System.out.println("TYPESETTING figure " + mode + " passed " + plans.size() + " rows");
            });
            if (mode == 2) {
                sequence.thenExecute(() -> command(test, player, "trigger type.action set 81"))
                    .thenWaitUntil(() -> test.assertTrue(storage(test, "typesetting:wall").getCompoundOrEmpty("edition")
                        .getIntOr("page", 0) == 2 && wallContainsLayout(test, player), "Illustration after turning page"));
            }
        }
        sequence.thenExecute(() -> {
            command(test, player, "function typesetting:illustrated");
            requested[0] = revision(test);
        }).thenWaitUntil(() -> test.assertTrue(status(test) >= 3 ||
            layout(test, "control").getIntOr("delivered", -1) == requested[0], "Waiting for sample"))
          .thenExecute(() -> {
              var job = ready(test, requested[0]);
              test.assertTrue(hasArt(job, 0), "Sample illustration missing");
              saved.set(job.copy());
          });
        for (String malformed : List.of("{image:99,spans:[]}", "{image:'x',spans:[]}", "{spans:[{icon:'x'}]}", "{side:9,image:1,spans:[]}",
                "{spans:[{text:'A',font:'unknown:missing'}]}", "{spans:[{text:'A',italic:'x'}]}")) {
            sequence.thenExecute(() -> {
                command(test, null, "data modify storage typesetting:layout document set value [" + malformed + "]");
                command(test, player, "function typesetting:document");
            }).thenWaitUntil(() -> test.assertTrue(status(test) != 1, "Waiting for rejected figure"))
              .thenExecute(() -> test.assertTrue(status(test) == 3 && saved.get().equals(layout(test, "published")),
                  "Bad document replaced the publication: " + malformed));
        }
    }

    private static void press(GameTestHelper test) {
        var connection = new TestConnection();
        var player = join(test, connection);
        var wide = new ArrayList<Integer>();
        UUID[] wallId = new UUID[1];
        int[] request = new int[1];
        long[] submitted = new long[1];
        long[] readyAfter = new long[1];
        int[] stable = new int[1];
        int[] superseded = {-1};
        test.onEachTick(() -> test.assertFalse(superseded[0] >= 0 &&
            layout(test, "published").getIntOr("revision", -1) == superseded[0],
            "Superseded job reached published storage"));
        CompoundTag[] beforeInvalid = new CompoundTag[1];
        var sequence = test.startSequence()
            .thenExecute(() -> {
                command(test, player, "function typesetting:press");
                var installed = storage(test, "typesetting:scene").getCompoundOrEmpty("installation");
                test.assertTrue(installed.getIntOr("placed", 0) == 1, "Press installation failed at " + player.position());
                inputs(test, 0, 9, 0, 114, 0, 0, 0);
                command(test, player, "function typesetting:apply");
                request[0] = revision(test);
                submitted[0] = test.getTick();
                test.assertTrue(status(test) == 1, "Wall layout did not enter the cooperative queue");
            })
            .thenWaitUntil(() -> {
                wide.addAll(checkLines(test, ready(test, request[0])));
                readyAfter[0] = test.getTick() - submitted[0];
                test.assertTrue(readyAfter[0] > 0, "Layout did not span server ticks");
            })
            .thenWaitUntil(() -> test.assertTrue(wallContainsLayout(test, player), "Press text display did not match the wide layout"))
            .thenExecute(() -> {
                System.out.println("TYPESETTING wall width 114 ready after " + readyAfter[0] +
                    " ticks, displayed after " + (test.getTick() - submitted[0]) + " ticks");
                for (var entity : test.getLevel().getAllEntities()) {
                    if (entity.entityTags().contains("typesetting.row")) wallId[0] = entity.getUUID();
                }
                test.assertTrue(wallId[0] != null, "Wall identity missing");
                inputs(test, 0, 9, 0, 90, 0, 0, 0);
                command(test, player, "function typesetting:apply");
                request[0] = revision(test);
                submitted[0] = test.getTick();
            })
            .thenWaitUntil(() -> {
                var narrow = checkLines(test, ready(test, request[0]));
                test.assertTrue(!wide.equals(narrow), "Live width change did not alter breakpoints: " + narrow);
                readyAfter[0] = test.getTick() - submitted[0];
                System.out.println("TYPESETTING wall breaks " + wide + " -> " + narrow);
                stable[0] = request[0];
            })
            .thenWaitUntil(() -> test.assertTrue(wallContainsLayout(test, player),
                "Press text display did not change to the narrow layout"))
            .thenExecute(() -> {
                var sameWall = test.getLevel().getEntity(wallId[0]);
                test.assertTrue(sameWall != null && sameWall.entityTags().contains("typesetting.row"),
                    "Wall was destroyed and respawned during reflow");
                System.out.println("TYPESETTING wall width 90 ready after " + readyAfter[0] +
                    " ticks, displayed after " + (test.getTick() - submitted[0]) + " ticks");
                inputs(test, 1, 9, 0, 90, 0, 0, 0);
                command(test, player, "function typesetting:apply");
                request[0] = revision(test);
                test.assertTrue(status(test) == 1 && request[0] > stable[0], "First competing job did not start");
            })
            .thenExecuteAfter(2, () -> {
                test.assertTrue(status(test) == 1, "First competing job finished before the stale-job test");
                superseded[0] = request[0];
                inputs(test, 1, 128, 1, 90, 12, 2, 0);
                command(test, player, "function typesetting:apply");
                test.assertTrue(revision(test) > request[0], "Second job did not supersede the first");
                request[0] = revision(test);
                submitted[0] = test.getTick();
            })
            .thenWaitUntil(() -> {
                int published = layout(test, "published").getIntOr("revision", -1);
                if (published != stable[0] && published != request[0]) {
                    throw new AssertionError("Superseded job published revision " + published);
                }
                var result = ready(test, request[0]);
                test.assertTrue(result.getIntOr("quantity", -1) == 128 &&
                    result.getIntOr("profile", -1) == 1, "Stale snapshot won the request race");
                test.assertTrue(result.getIntOr("inset", -1) == 12 &&
                    result.getIntOr("insetLines", -1) == 2, "Shaped request lost its line geometry");
                checkLines(test, result);
                checkMixed(test, result);
                readyAfter[0] = test.getTick() - submitted[0];
            })
            .thenWaitUntil(() -> test.assertTrue(layout(test, "control").getIntOr("delivered", -1) == request[0],
                "The latest shaped job did not reach the press"))
            .thenExecute(() -> {
                System.out.println("TYPESETTING newest mixed job " + request[0] + " ready after " + readyAfter[0] +
                    " ticks, delivered after " + (test.getTick() - submitted[0]) + " ticks");
                command(test, player, "function typesetting:book");
                request[0] = revision(test);
            })
            .thenWaitUntil(() -> {
                var result = ready(test, request[0]);
                test.assertTrue(result.getIntOr("target", -1) == 1, "Book entry did not select book geometry");
                checkLines(test, result);
            })
            .thenWaitUntil(() -> test.assertTrue(bookContainsQuantity(player, "128"),
                "Book entry did not give the player a native written book with the live quantity"))
            .thenExecute(() -> {
                inputs(test, 2, 128, 2, 90, 0, 0, 0);
                command(test, player, "function typesetting:sign");
                request[0] = revision(test);
            })
            .thenWaitUntil(() -> {
                var result = ready(test, request[0]);
                test.assertTrue(result.getIntOr("target", -1) == 3 && result.getIntOr("width", -1) == 90,
                    "Standing sign entry did not select a 90 px measure");
                test.assertTrue(result.getIntOr("centered", -1) == 1, "Standing sign lost natural centering");
                checkLines(test, result);
            })
            .thenWaitUntil(() -> test.assertTrue(signContainsText(test, false),
                "Standing sign did not receive four native front slots"))
            .thenExecute(() -> {
                command(test, player, "function typesetting:hanging");
                request[0] = revision(test);
            })
            .thenWaitUntil(() -> {
                var result = ready(test, request[0]);
                test.assertTrue(result.getIntOr("target", -1) == 4 && result.getIntOr("width", -1) == 60,
                    "Hanging sign entry did not select a 60 px measure");
                test.assertTrue(result.getIntOr("centered", -1) == 1, "Hanging sign lost natural centering");
                checkLines(test, result);
            })
            .thenWaitUntil(() -> test.assertTrue(signContainsText(test, true),
                "Hanging sign did not receive four native front slots"))
            .thenExecute(() -> {
                connection.dialog = null;
                command(test, player, "function typesetting:dialog");
                request[0] = revision(test);
            })
            .thenWaitUntil(() -> {
                var result = ready(test, request[0]);
                test.assertTrue(result.getIntOr("target", -1) == 2 && result.getIntOr("centered", -1) == 0,
                    "Dialog did not select justified paragraph breaks");
                checkLines(test, result);
            })
            .thenWaitUntil(() -> {
                test.assertTrue(connection.dialog != null && connection.dialog.dialog().value() instanceof NoticeDialog,
                    "Dialog entry did not deliver a native notice to the requesting player");
                var dialog = (NoticeDialog) connection.dialog.dialog().value();
                var body = dialog.common().body();
                int outerWidth = layout(test, "published").getIntOr("width", -1) + 8;
                test.assertTrue(body.size() == 1 && body.getFirst() instanceof PlainMessage text
                    && text.width() == outerWidth && text.contents().getString().contains("Bring"),
                    "Dialog notice did not contain the laid-out text at the expected outer width");
                var delivered = layout(test, "control").getIntOr("delivered", -1);
                test.assertTrue(delivered == request[0], "Dialog receipt did not mark the revision delivered");
                System.out.println("TYPESETTING book, standing sign, hanging sign and dialog jobs delivered");
            })
            .thenExecute(() -> {
                stable[0] = revision(test);
                inputs(test, 0, 9, 0, 114, 0, 0, 0);
                command(test, player, "trigger type.action set 21");
            })
            .thenWaitUntil(() -> {
                var result = afterTrigger(test, stable[0]);
                test.assertTrue(result.getIntOr("manuscript", -1) == 1 &&
                    result.getIntOr("quantity", -1) == 9, "Press action did not select the mixed manuscript");
                checkLines(test, result);
                stable[0] = revision(test);
            })
            .thenExecute(() -> command(test, player, "trigger type.count set 128"))
            .thenWaitUntil(() -> {
                var result = afterTrigger(test, stable[0]);
                test.assertTrue(result.getIntOr("quantity", -1) == 128, "Count trigger did not update the quantity");
                checkLines(test, result);
                checkMixed(test, result);
                stable[0] = revision(test);
            })
            .thenExecute(() -> command(test, player, "trigger type.width set 90"))
            .thenWaitUntil(() -> {
                var result = afterTrigger(test, stable[0]);
                test.assertTrue(result.getIntOr("width", -1) == 90, "Width trigger did not update the measure");
                checkLines(test, result);
                beforeInvalid[0] = result.copy();
                stable[0] = revision(test);
            })
            .thenExecute(() -> command(test, player, "trigger type.width set 1"))
            .thenWaitUntil(() -> {
                var control = layout(test, "control");
                test.assertTrue(revision(test) > stable[0] && status(test) == 3 &&
                    control.getIntOr("failedAt", -1) == 0, "Impossible width did not report the first box");
                test.assertTrue(layout(test, "published").equals(beforeInvalid[0]),
                    "An infeasible layout overwrote the prior publication");
                stable[0] = revision(test);
            })
            .thenExecute(() -> command(test, player, "trigger type.width set 114"))
            .thenWaitUntil(() -> {
                var result = afterTrigger(test, stable[0]);
                test.assertTrue(result.getIntOr("width", -1) == 114 &&
                    result.getIntOr("quantity", -1) == 128, "New valid request did not recover after overflow");
                checkLines(test, result);
            })
            .thenWaitUntil(() -> test.assertTrue(wallContainsLayout(test, player),
                "Recovered layout did not reach the press wall"))
            .thenExecute(() -> {
                System.out.println("TYPESETTING player triggers, overflow preservation and recovery passed");
                inputs(test, 0, 128, 0, 60, 0, 0, 0);
                command(test, null, "data modify storage typesetting:layout custom set value [" +
                    "{spans:[{text:'Mark'}],normal2:46,uniform2:32,penalty:-10000," +
                    "suffix:[{text:'-'}],suffixNormal2:12,suffixUniform2:6}," +
                    "{spans:[{text:'Gate',font:'minecraft:uniform'}],normal2:30,uniform2:30,gap:4}]");
                command(test, player, "function typesetting:custom");
                request[0] = revision(test);
                command(test, null, "data modify storage typesetting:layout custom set value " +
                    "[{spans:[{text:'Staged edit'}],normal2:110,uniform2:78}]");
            })
            .thenWaitUntil(() -> {
                var result = ready(test, request[0]);
                checkCustom(test, result);
                beforeInvalid[0] = result.copy();
            })
            .thenWaitUntil(() -> test.assertTrue(wallContainsLayout(test, player), "Custom lines did not reach the wall"))
            .thenExecute(() -> {
                command(test, null, "data modify storage typesetting:layout custom set value " +
                    "[{spans:[{text:'Missing advance'}],normal2:110}]");
                stable[0] = revision(test);
                command(test, player, "function typesetting:custom");
            })
            .thenWaitUntil(() -> {
                var control = layout(test, "control");
                test.assertTrue(revision(test) > stable[0] && status(test) == 3 &&
                    control.getIntOr("failedAt", -1) == 0,
                    "Missing custom advance did not report a failed revision at the first box");
                test.assertTrue(layout(test, "published").equals(beforeInvalid[0]),
                    "Malformed custom draft overwrote the prior publication");
                System.out.println("TYPESETTING custom spans, forced suffix, draft snapshot and malformed rejection passed");
            });
        var defects = new ArrayList<String>();
        sequence.thenExecuteAfter(2, () -> {
            if (layout(test, "control").getIntOr("delivered", -1) == revision(test)) {
                defects.add("Rejected revision was marked delivered");
            }
        });
        for (var malformed : List.of("{spans:'abc',normal2:14,uniform2:14}",
                "{spans:[{bold:1b}],normal2:14,uniform2:14}",
                "{spans:[{text:42}],normal2:14,uniform2:14}",
                "{spans:[{text:'A\\nB'}],normal2:24,uniform2:16}",
                "{spans:[{text:'A',extra:[{text:'hidden text'}]}],normal2:12,uniform2:8}",
                "{spans:[{text:'A',bold:'yes'}],normal2:12,uniform2:8}",
                "{spans:[{text:'A'}],normal2:12,uniform2:8,suffix:[{text:'-'}]}",
                "{spans:[{text:'A'}],normal2:12,uniform2:8,suffixNormal2:8}",
                "{spans:[{text:'A'}],normal2:12,uniform2:8,suffix:'bad',suffixNormal2:6,suffixUniform2:6}")) {
            sequence.thenExecute(() -> {
                beforeInvalid[0] = layout(test, "published").copy();
                command(test, null, "data modify storage typesetting:layout custom set value [" + malformed + "]");
                command(test, player, "function typesetting:custom");
            }).thenWaitUntil(() -> {
                test.assertTrue(status(test) != 1, "Checking custom spans");
                if (status(test) != 3 || layout(test, "control").getIntOr("failedAt", -1) != 0
                    || !beforeInvalid[0].equals(layout(test, "published"))) {
                    defects.add("Accepted malformed custom box " + malformed);
                }
            });
        }
        var anchor = new BlockPos[1];
        sequence.thenExecute(() -> {
            for (var entity : test.getLevel().getAllEntities()) {
                if (entity.entityTags().contains("typesetting.anchor")) anchor[0] = entity.blockPosition();
            }
            test.assertTrue(anchor[0] != null, "Station anchor missing");
            test.getLevel().setBlockAndUpdate(anchor[0].offset(-2, 1, 0), Blocks.STONE.defaultBlockState());
            inputs(test, 2, 16, 2, 90, 0, 0, 3);
            command(test, player, "function typesetting:sign");
            request[0] = revision(test);
        }).thenWaitUntil(() -> test.assertTrue(status(test) != 1, "Printing to a blocked sign"))
        .thenExecuteAfter(2, () -> {
            if (status(test) != 4 || layout(test, "control").getIntOr("delivered", -1) == request[0]) {
                defects.add("A stone block received a successful sign delivery receipt");
            }
            test.assertTrue(test.getLevel().getBlockState(anchor[0].offset(-2, 1, 0)).is(Blocks.STONE),
                "Printing changed a foreign block");
            test.getLevel().setBlockAndUpdate(anchor[0].offset(-2, 1, 0), Blocks.AIR.defaultBlockState());
        });
        for (int print = 0; print < 2; print++) {
            sequence.thenExecute(() -> {
                command(test, player, "function typesetting:sign");
                request[0] = revision(test);
            }).thenWaitUntil(() -> test.assertTrue(signContainsText(test, false) &&
                layout(test, "control").getIntOr("delivered", -1) == request[0], "Identical sign reprint failed"));
        }
        sequence.thenExecute(() -> {
            beforeInvalid[0] = layout(test, "published").copy();
            stable[0] = revision(test);
            command(test, null, "data modify storage typesetting:layout input.width set value 'ninety'");
            command(test, player, "function typesetting:wall");
        }).thenExecuteAfter(3, () -> {
            if (revision(test) == stable[0] || status(test) != 3 ||
                    !beforeInvalid[0].equals(layout(test, "published"))) defects.add("Malformed draft width lost its rejection");
            command(test, null, "data modify storage typesetting:layout input.width set value 114");
            command(test, null, "function typesetting:book");
            if (status(test) != 4) defects.add("Personal print without a player left a pending delivery");
        }).thenExecute(() -> {
            var home = player.position();
            player.setPos(home.x + 12, home.y, home.z);
            connection.dialog = null;
            command(test, player, "function typesetting:menu");
            if (connection.dialog != null) defects.add("Opened a menu whose buttons are out of reach");
            player.setPos(home.x, home.y, home.z);
        }).thenExecute(() -> test.assertTrue(defects.isEmpty(), String.join(" | ", defects)));

        var reloaded = new AtomicReference<CompletableFuture<Void>>();
        sequence.thenExecute(() -> {
            inputs(test, 1, 312, 2, 114, 12, 4, 0);
            command(test, player, "function typesetting:apply");
            request[0] = revision(test);
        }).thenExecuteAfter(2, () -> {
            test.assertTrue(status(test) == 1, "Reload fixture requires an in-flight request");
            var server = test.getLevel().getServer();
            reloaded.set(server.reloadResources(server.getPackRepository().getSelectedIds()));
        }).thenWaitUntil(() -> {
            test.assertTrue(reloaded.get().isDone(), "Waiting for resource reload");
            reloaded.get().join();
            var result = ready(test, request[0]);
            test.assertTrue(result.getIntOr("quantity", -1) == 312, "Reload lost the submitted snapshot");
            test.assertTrue(layout(test, "control").getIntOr("delivered", -1) == request[0] &&
                wallContainsLayout(test, player), "Reloaded work did not reach the wall");
        }).thenExecute(() -> {
            // Reopen the queued snapshot shape from before dialog line frames were introduced.
            inputs(test, 0, 16, 0, 114, 0, 0, 2);
            command(test, player, "function typesetting:apply");
            request[0] = revision(test);
            command(test, null, "schedule clear typesetting:work");
            command(test, null, "data modify storage typesetting:layout pending.centered set value 1");
            command(test, null, "data modify storage typesetting:layout control.status set value 2");
            connection.dialog = null;
            var server = test.getLevel().getServer();
            reloaded.set(server.reloadResources(server.getPackRepository().getSelectedIds()));
        }).thenWaitUntil(() -> {
            test.assertTrue(reloaded.get().isDone(), "Waiting for dialog policy migration");
            reloaded.get().join();
            var result = ready(test, request[0]);
            test.assertTrue(result.getIntOr("centered", -1) == 0 && connection.dialog != null &&
                layout(test, "control").getIntOr("delivered", -1) == request[0],
                "Reload left an unprinted dialog in the old centered format");
        }).thenExecute(() -> System.out.println("TYPESETTING native reprint, rejection, blocked delivery and reload checks passed"));

        String lorem = storage(test, "typesetting:layout").getStringOr("text", "");
        for (int width : List.of(114, 75)) {
            sequence.thenExecute(() -> {
                inputs(test, 0, 16, 0, width, 0, 0, 0);
                command(test, null, "data modify storage typesetting:layout input.hyphenation set value 2");
                command(test, null, "data modify storage typesetting:layout text set value " + StringTag.quoteAndEscape(lorem));
                command(test, player, "function typesetting:text");
                request[0] = revision(test);
                submitted[0] = test.getTick();
                command(test, null, "data modify storage typesetting:layout text set value 'changed after submit'");
            }).thenWaitUntil(() -> {
                test.assertTrue(layout(test, "control").getIntOr("delivered", -1) == request[0],
                    "Plain text has not printed: " + layout(test, "control"));
            }).thenExecute(() -> {
                var job = ready(test, request[0]);
                checkLorem(test, job, lorem);
                var edition = storage(test, "typesetting:wall").getCompoundOrEmpty("edition");
                test.assertTrue(edition.getIntOr("page", 0) == 1 && edition.getIntOr("pageCount", 0)
                    == (job.getListOrEmpty("lines").size() + 7) / 8 && wallContainsLayout(test, player), "First wall page");
                System.out.println("TYPESETTING Lorem submitted to wall in " + (test.getTick() - submitted[0]) + " ticks");
                command(test, player, "trigger type.action set 81");
            }).thenWaitUntil(() -> test.assertTrue(storage(test, "typesetting:wall").getCompoundOrEmpty("edition")
                .getIntOr("page", 0) == 2 && wallContainsLayout(test, player), "Second wall page"));
            for (int page = 3; page <= (width == 114 ? 3 : 4); page++) {
                final int expected = page;
                sequence.thenExecute(() -> command(test, player, "trigger type.action set 81"))
                    .thenWaitUntil(() -> test.assertTrue(storage(test, "typesetting:wall").getCompoundOrEmpty("edition")
                        .getIntOr("page", 0) == expected && wallContainsLayout(test, player), "Wall page " + expected));
            }
        }
        var edited = List.of(Filterable.passThrough("Café  \"ink\"\\cart\r\n\r\n你好，世界。"),
            new Filterable<>("original", java.util.Optional.of("filtered")));
        sequence.thenExecute(() -> {
            var book = new ItemStack(Items.WRITABLE_BOOK);
            book.set(DataComponents.WRITABLE_BOOK_CONTENT, new WritableBookContent(edited));
            player.setItemInHand(InteractionHand.MAIN_HAND, book);
            inputs(test, 0, 16, 2, 114, 0, 0, 1);
            command(test, player, "trigger type.action set 72");
            stable[0] = revision(test);
        }).thenWaitUntil(() -> {
            var job = afterTrigger(test, stable[0]);
            var src = job.getListOrEmpty("sourcePages");
            test.assertTrue(src.size() == 2 && src.getStringOr(0, "").equals(edited.getFirst().raw())
                && src.getStringOr(1, "").equals("filtered"), "Writable book pages, quotes, or filtered text lost");
            checkLines(test, job);
            var boxes = job.getListOrEmpty("boxes");
            test.assertTrue(boxes.stream().anyMatch(b -> boxText((CompoundTag)b).equals("好，"))
                && boxes.stream().anyMatch(b -> boxText((CompoundTag)b).equals("界。")), "Han and punctuation separated");
            test.assertTrue(boxes.stream().filter(b -> ((CompoundTag)b).getIntOr("paragraphEnd", 0) == 1).count() == 2,
                "CRLF, blank row or continuation across pages changed");
            test.assertTrue(player.getMainHandItem().get(DataComponents.WRITABLE_BOOK_CONTENT).pages().equals(edited),
                "Press modified the submitted book");
        }).thenExecute(() -> command(test, player, "trigger type.action set 80"))
          .thenWaitUntil(() -> test.assertTrue(storage(test, "typesetting:wall").getCompoundOrEmpty("edition")
                .getIntOr("page", 0) == 3, "Printing a book replaced the wall edition"));
        sequence.thenExecute(() -> {
            var book = new ItemStack(Items.WRITABLE_BOOK);
            int split = lorem.indexOf(" Duis");
            book.set(DataComponents.WRITABLE_BOOK_CONTENT, new WritableBookContent(List.of(
                Filterable.passThrough(lorem.substring(0, split)), Filterable.passThrough(lorem.substring(split + 1)))));
            player.setItemInHand(InteractionHand.MAIN_HAND, book);
            inputs(test, 0, 16, 0, 114, 0, 0, 1);
            stable[0] = revision(test);
            command(test, player, "trigger type.action set 92");
        }).thenWaitUntil(() -> afterTrigger(test, stable[0]))
          .thenExecute(() -> checkLorem(test, layout(test, "published"), lorem));
        // Reuse the two-page manuscript. Equal geometry shares the line plan,
        // but only the dialog receives a trailing frame on the last row.
        var bookLayout = new AtomicReference<CompoundTag>();
        sequence.thenWaitUntil(() -> test.assertTrue(layout(test, "control").getIntOr("delivered", -1) == revision(test),
                "Waiting for the two-page manuscript"))
            .thenExecute(() -> {
                bookLayout.set(layout(test, "published").copy());
                connection.dialog = null;
                command(test, player, "function typesetting:dialog");
                request[0] = revision(test);
            }).thenWaitUntil(() -> {
                var job = ready(test, request[0]);
                test.assertTrue(connection.dialog != null && job.getListOrEmpty("lines").equals(bookLayout.get().get("lines")),
                    "Same geometry produced different book and dialog breaks");
                test.assertTrue(hasFrame(job) && !hasFrame(bookLayout.get()), "Reused another target's native components");
            });
        for (int language : List.of(0, 2)) {
            sequence.thenExecute(() -> {
                command(test, null, "data modify storage typesetting:layout input.hyphenation set value " + language);
                command(test, player, "function typesetting:book");
                request[0] = revision(test);
            }).thenWaitUntil(() -> {
                var job = ready(test, request[0]);
                if (language == 0) {
                    test.assertTrue(job.getListOrEmpty("boxes").size() == 69, "Reused the previous hyphenation");
                } else {
                    test.assertTrue(job.getListOrEmpty("boxes").equals(bookLayout.get().get("boxes")) &&
                        job.getListOrEmpty("rendered").equals(bookLayout.get().get("rendered")),
                        "Cached measurements changed the multi-page layout");
                }
            });
        }
        sequence.thenExecute(() -> {
            command(test, null, "data remove storage typesetting:cache metrics");
            command(test, null, "data modify storage typesetting:layout input.hyphenation set value 0");
            command(test, player, "function typesetting:book");
            request[0] = revision(test);
        }).thenWaitUntil(() -> test.assertTrue(ready(test, request[0]).getListOrEmpty("boxes").size() == 69,
            "Missing cached columns did not fall back to fresh measurements"))
        .thenExecute(() -> {
            var server = test.getLevel().getServer();
            reloaded.set(server.reloadResources(server.getPackRepository().getSelectedIds()));
        }).thenWaitUntil(() -> {
            test.assertTrue(reloaded.get().isDone(), "Waiting for cache invalidation");
            reloaded.get().join();
            test.assertFalse(storage(test, "typesetting:cache").contains("revision"), "Cache survived a reload");
        });
        var divisions = List.of(List.of("hyphenation"), List.of("hy", "phen", "ation"), List.of("hy", "phe", "na", "tion"));
        for (int language = 0; language < divisions.size(); language++) {
            final int selected = language;
            sequence.thenExecute(() -> {
                inputs(test, 0, 16, 0, 114, 0, 0, 2);
                command(test, null, "data modify storage typesetting:layout input.hyphenation set value " + selected);
                command(test, null, "data modify storage typesetting:layout text set value 'hyphenation'");
                command(test, player, "function typesetting:text");
                request[0] = revision(test);
            }).thenWaitUntil(() -> {
                var job = ready(test, request[0]);
                var pieces = job.getListOrEmpty("boxes").stream().map(b -> boxText((CompoundTag)b)).toList();
                test.assertTrue(pieces.equals(divisions.get(selected)), "Wrong word breaks for language " + selected + ": " + pieces);
                test.assertTrue(job.getListOrEmpty("lines").size() == 1 &&
                    job.getListOrEmpty("rendered").getCompoundOrEmpty(0).getListOrEmpty("extra").stream()
                       .noneMatch(s -> ((CompoundTag)s).getStringOr("text", "").equals("-")), "Untaken hyphen was printed");
            });
        }
        // A rejected advance must retain the box index. A later unsupported
        // glyph still takes priority and reports its source offset.
        String wideWord = "OK " + "W".repeat(50);
        for (var bad : List.of(wideWord, wideWord + "🙂")) {
            sequence.thenExecute(() -> {
                beforeInvalid[0] = layout(test, "published").copy();
                command(test, null, "data modify storage typesetting:layout input.hyphenation set value 0");
                command(test, null, "data modify storage typesetting:layout text set value " + StringTag.quoteAndEscape(bad));
                command(test, player, "function typesetting:text");
            }).thenWaitUntil(() -> test.assertTrue(status(test) != 1, "Processing an overwide fragment"))
            .thenExecute(() -> {
                var ctl = layout(test, "control");
                boolean glyph = !bad.equals(wideWord);
                test.assertTrue(status(test) == 3 && ctl.getIntOr("problem", -1) == (glyph ? 1 : 0) &&
                    ctl.getIntOr("failedAt", -1) == (glyph ? wideWord.length() : 1) &&
                    beforeInvalid[0].equals(layout(test, "published")), "Overwide fragment diagnostic " + ctl);
            });
        }
        for (var bad : List.of("A🙂", "   ", "x".repeat(4097), "x ".repeat(257))) {
            sequence.thenExecute(() -> {
                beforeInvalid[0] = layout(test, "published").copy();
                command(test, null, "data modify storage typesetting:layout text set value " + StringTag.quoteAndEscape(bad));
                command(test, player, "function typesetting:text");
            }).thenWaitUntil(() -> test.assertTrue(status(test) != 1, "Processing malformed or oversized source"))
            .thenExecute(() -> {
                int expected = bad.startsWith("A") ? 1 : bad.isBlank() ? 3 : bad.length() > 4096 ? 4 : 2;
                var ctl = layout(test, "control");
                test.assertTrue(status(test) == 3 && ctl.getIntOr("problem", -1) == expected &&
                    (!bad.startsWith("A") || ctl.getIntOr("failedAt", -1) == 1) &&
                    (expected != 4 || ctl.getIntOr("failedAt", -1) == 4096) &&
                    beforeInvalid[0].equals(layout(test, "published")), "Plain text diagnostic " + ctl);
            });
        }
        sequence.thenExecute(() -> {
            connection.dialog = null;
            command(test, player, "trigger type.action set 70");
        }).thenWaitUntil(() -> test.assertTrue(connection.dialog != null &&
            connection.dialog.dialog().value() instanceof net.minecraft.server.dialog.MultiActionDialog form &&
            form.common().inputs().size() == 2 && form.actions().size() == 4, "Native plain-text entry form did not open"))
        .thenExecute(() -> {
            var form = (net.minecraft.server.dialog.MultiActionDialog) connection.dialog.dialog().value();
            var language = net.minecraft.server.dialog.action.Action.ValueGetter.of("0");
            var action = form.actions().getLast().action().orElseThrow().createAction(java.util.Map.of("lang", language));
            test.assertTrue(action.orElseThrow() instanceof net.minecraft.network.chat.ClickEvent.RunCommand click &&
                click.command().equals("trigger type.action set 90"), "Book input language did not reach the player trigger");
            System.out.println("TYPESETTING book input, Han, blank rows, English/Latin hyphens, wall paging and rejection passed");
        });
        illustrations(test, player, sequence);
        sequence.thenSucceed();
    }
}
