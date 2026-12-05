package chip8.integration;

import static chip8.integration.Acceptance.*;

import com.google.gson.GsonBuilder;
import com.google.gson.JsonArray;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Arrays;
import java.util.HexFormat;
import java.util.IntSummaryStatistics;
import java.util.List;
import net.minecraft.gametest.framework.GameTestHelper;
import net.minecraft.nbt.IntTag;

final class VmAcceptance {
    private static void diagnostic(GameTestHelper t, String method) {
        server(t, "function chip8:diagnostic/" + method);
    }

    private static void load(GameTestHelper t, int id) {
        server(t, "scoreboard players set #diagnostic chip8.test " + id);
        diagnostic(t, "load");
        equal(t, word(cpu(t), "pc"), 0x200, "cartridge starts at the ROM base");
        equal(t, word(cpu(t), "fault"), 0, "cartridge clears faults");
    }

    private static void sample(GameTestHelper t, int... held) {
        int[] keys = new int[16];
        for (int key : held) keys[key] = 1;
        var next = cpu(t).copy();
        next.put("keys", words(keys));
        replaceCpu(t, next);
        diagnostic(t, "sample");
    }

    private static int[] input(JsonArray changes, int timer) {
        JsonArray current = new JsonArray();
        for (var change : changes) {
            var pair = change.getAsJsonArray();
            if (pair.get(0).getAsInt() > timer) break;
            current = pair.get(1).getAsJsonArray();
        }
        int[] keys = new int[current.size()];
        for (int i = 0; i < keys.length; i++) keys[i] = current.get(i).getAsInt();
        return keys;
    }

    private static void assertState(GameTestHelper t, String name, JsonObject check) {
        var state = cpu(t);
        String context = name + " after " + check.get("step").getAsInt() + " opcodes";
        for (String field : List.of("pc", "idx", "dt", "st")) {
            equal(t, word(state, field), check.get(field).getAsInt(), context + " " + field);
        }
        equal(t, HexFormat.of().formatHex(bytes(state, "reg", 16)), check.get("reg").getAsString(),
            context + " registers");
        var stack = state.getListOrEmpty("stack");
        var expectedStack = check.getAsJsonArray("stack");
        equal(t, stack.size(), expectedStack.size(), context + " stack depth");
        for (int i = 0; i < stack.size(); i++) {
            equal(t, stack.getIntOr(i, -1), expectedStack.get(i).getAsInt(), context + " stack " + i);
        }
        equal(t, frameHash(t), check.get("frame").getAsString(), context + " packed framebuffer");
        equal(t, sha256(Arrays.copyOfRange(bytes(state, "ram", 4096), 0x200, 4096)),
            check.get("ram").getAsString(), context + " game memory");
        equal(t, word(state, "fault"), 0, context + " fault");
    }

    private static JsonObject trace(GameTestHelper t, String name, JsonObject trace) {
        load(t, trace.get("id").getAsInt());
        var checks = trace.getAsJsonArray("checks");
        int length = checks.get(checks.size() - 1).getAsJsonObject().get("step").getAsInt();
        var changes = trace.getAsJsonArray("inputs");
        int period = trace.get("period").getAsInt();
        int checkpoint = 0;
        var source = t.getLevel().getServer().createCommandSourceStack().withLevel(t.getLevel()).withSuppressedOutput();
        var costs = new IntSummaryStatistics[16];
        Arrays.setAll(costs, index -> new IntSummaryStatistics());
        for (int i = 0; i < length; i++) {
            if (i % 16 == 0) {
                sample(t, input(changes, (i / 16) % period));
                diagnostic(t, "clock");
            }
            var state = cpu(t);
            int high = state.getListOrEmpty("ram").getIntOr(word(state, "pc"), -1);
            t.assertTrue(high >= 0 && high <= 255, "guest PC addresses an instruction byte");
            costs[high >> 4].accept(commandCost(t, source, "function chip8:diagnostic/step"));
            var expected = checks.get(checkpoint).getAsJsonObject();
            if (expected.get("step").getAsInt() == i + 1) {
                assertState(t, name, expected);
                checkpoint++;
            }
            if (name.equals("invaders") && i < 2) {
                // 1225 jumps to an odd address. The second fetched opcode is at 0x225.
                equal(t, word(cpu(t), "pc"), i == 0 ? 0x225 : 0x227, "Invaders byte-aligned fetch");
            }
        }
        equal(t, checkpoint, checks.size(), name + " checked every checkpoint");
        var families = new JsonObject();
        var total = new IntSummaryStatistics();
        for (int i = 0; i < costs.length; i++) {
            var cost = costs[i];
            if (cost.getCount() == 0) continue;
            total.combine(cost);
            var row = new JsonObject();
            row.addProperty("instructions", cost.getCount());
            row.addProperty("quota", cost.getSum());
            row.addProperty("peak", cost.getMax());
            families.add(Integer.toHexString(i), row);
        }
        System.out.printf("CHIP8_TRACE %s steps=%d checkpoints=%d quota=%d peak_step=%d packed_sha256=%s%n",
            name, length, checkpoint, total.getSum(), total.getMax(), frameHash(t));
        return families;
    }

    private static void waitForKey(GameTestHelper t) {
        load(t, 7);
        final int pc = 0xf00;
        var state = cpu(t).copy();
        var ram = state.getListOrEmpty("ram");
        ram.set(pc, IntTag.valueOf(0xf2));
        ram.set(pc + 1, IntTag.valueOf(0x0a)); // Fx0A, use V2.
        ram.set(pc + 2, IntTag.valueOf(0x63));
        ram.set(pc + 3, IntTag.valueOf(0x42));
        state.putInt("pc", pc);
        state.putInt("dt", 3);
        state.putInt("st", 2);
        replaceCpu(t, state);

        sample(t, 4);
        diagnostic(t, "step");
        sample(t, 4);
        equal(t, word(cpu(t), "pc"), pc, "Fx0A stalls on an existing hold");
        equal(t, word(cpu(t), "waiting"), 2, "Fx0A waits on V2");
        equal(t, word(cpu(t), "waitKey"), -1, "the key held before Fx0A is ignored");
        diagnostic(t, "clock");
        diagnostic(t, "clock");
        equal(t, word(cpu(t), "dt"), 1, "delay timer counts down while waiting");
        equal(t, word(cpu(t), "st"), 0, "sound timer counts down while waiting");

        sample(t);
        sample(t, 6);
        diagnostic(t, "step");
        sample(t, 4, 6);
        equal(t, word(cpu(t), "waitKey"), 6, "Fx0A retains the first fresh press");
        equal(t, word(cpu(t), "pc"), pc, "Fx0A stalls until the captured key is released");
        sample(t, 4);
        equal(t, word(cpu(t), "pc"), pc + 2, "releasing the captured key completes Fx0A");
        equal(t, word(cpu(t), "waiting"), -1, "wait state clears");
        equal(t, word(cpu(t), "waitKey"), -1, "captured key clears");
        equal(t, (int) bytes(cpu(t), "reg", 16)[2], 6, "Fx0A stores the captured key");
        diagnostic(t, "step");
        equal(t, (int) bytes(cpu(t), "reg", 16)[3], 0x42, "execution resumes at the following opcode");
        System.out.println("CHIP8_FX0A fresh_press=6 while_held=4 waited_for_release=true timers=true");
    }

    private static void fault(GameTestHelper t, int pc, int opcode, int index, int expected) {
        load(t, 1);
        var state = cpu(t).copy();
        state.putInt("pc", pc);
        state.putInt("idx", index);
        if (pc < 4095) {
            var ram = state.getListOrEmpty("ram");
            ram.set(pc, IntTag.valueOf(opcode >> 8));
            ram.set(pc + 1, IntTag.valueOf(opcode & 255));
        }
        replaceCpu(t, state);
        diagnostic(t, "step");
        equal(t, word(cpu(t), "fault"), expected, "guest fault code");
        equal(t, word(cpu(t), "pc"), pc, "guest fault retains the offending PC");
        var stopped = cpu(t).copy();
        diagnostic(t, "step");
        equal(t, cpu(t), stopped, "fault prevents subsequent execution");
    }

    static void run(GameTestHelper t) {
        server(t, "scoreboard objectives add chip8.test dummy");
        JsonObject oracle;
        try {
            oracle = JsonParser.parseString(Files.readString(Path.of(System.getProperty("chip8.oracle"))))
                .getAsJsonObject();
        } catch (IOException e) {
            throw new IllegalStateException("Reading the pinned Octo checkpoints", e);
        }
        var profile = new JsonObject();
        for (var entry : oracle.entrySet()) {
            profile.add(entry.getKey(), trace(t, entry.getKey(), entry.getValue().getAsJsonObject()));
            if (entry.getKey().equals("corax")) {
                equal(t, frameHash(t), CORAX_FRAME,
                    "official Corax+ result screen");
            }
            if (entry.getKey().equals("flags")) {
                equal(t, frameHash(t), FLAGS_FRAME,
                    "official Flags result screen");
            }
        }
        waitForKey(t);
        fault(t, 4095, 0, 0, 1);
        fault(t, 512, 0xffff, 0, 2);
        fault(t, 512, 0xf155, 4095, 3);
        fault(t, 512, 0x00ee, 0, 4);
        try {
            Files.writeString(Path.of("opcode-costs.json"), new GsonBuilder().setPrettyPrinting().create().toJson(profile));
        } catch (IOException e) {
            throw new IllegalStateException("Writing per-opcode native command counts", e);
        }
        t.succeed();
    }
}
