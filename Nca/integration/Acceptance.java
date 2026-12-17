import java.lang.reflect.Field;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.*;
import com.google.gson.Gson;
import com.google.common.graph.GraphBuilder;
import com.google.common.graph.Graphs;
import com.google.common.graph.MutableGraph;
import net.minecraft.commands.*;
import net.minecraft.commands.execution.ExecutionContext;
import net.minecraft.core.BlockPos;
import net.minecraft.core.registries.Registries;
import net.minecraft.gametest.framework.GameTestHelper;
import net.minecraft.gametest.framework.TestFunctionLoader;
import net.minecraft.nbt.CompoundTag;
import net.minecraft.nbt.ListTag;
import net.minecraft.resources.Identifier;
import net.minecraft.resources.ResourceKey;
import net.minecraft.server.commands.data.EntityDataAccessor;
import net.minecraft.world.entity.Entity;
import net.minecraft.world.phys.Vec3;

public final class Acceptance {
    record Training(double loss, double[] raw, double[] weights) {}
    record Frame(int step, double flux, List<Integer> wood) {}
    record Snapshot(int step, float flux, List<Integer> wood, List<Integer> roots,
                    List<Integer> lights, List<Integer> rocks) {}
    record Reference(Training first, List<Frame> plane, List<List<Frame>> cube) {}
    static Reference oracle;
    static final String TICK = System.getProperty("nca.tick");
    static final Field QUOTA;
    static {
        try {
            QUOTA = ExecutionContext.class.getDeclaredField("commandQuota");
            QUOTA.setAccessible(true);
        } catch (ReflectiveOperationException e) {
            throw new ExceptionInInitializerError(e);
        }
    }
    static GameTestHelper test;
    static CommandSourceStack source;
    static int peak;
    static ArrayList<Double> times = new ArrayList<>();

    public static void main(String[] args) throws Exception {
        oracle = new Gson().fromJson(Files.readString(Path.of(System.getProperty("nca.reference"))), Reference.class);
        TestFunctionLoader.registerLoader(registry -> registry.accept(
            ResourceKey.create(Registries.TEST_FUNCTION, Identifier.parse("nca_test:experiment")), Acceptance::run));
        net.minecraft.gametest.Main.main(args);
    }

    static CompoundTag lab() {
        return test.getLevel().getServer().getCommandStorage().get(Identifier.parse("nca:lab"));
    }
    static int quota(ExecutionContext<?> context) {
        try { return QUOTA.getInt(context); }
        catch (IllegalAccessException e) { throw new IllegalStateException(e); }
    }
    static void command(String text) {
        test.getLevel().getServer().getCommands().performPrefixedCommand(source, text);
    }
    static void fn(String name) {
        ExecutionContext<?>[] current = {null};
        int[] start = {0};
        long before = System.nanoTime();
        Commands.executeCommandInContext(source, context -> {
            current[0] = context;
            start[0] = quota(context);
            command("function " + (name.equals("tick") ? TICK : "nca:" + name));
        });
        int left = quota(current[0]);
        test.assertTrue(left > 0, "command quota exhausted in " + name);
        if (name.equals("tick")) {
            peak = Math.max(peak, start[0] - left);
            times.add((System.nanoTime()-before) / 1e6);
        }
    }
    static void ticks(int count) {
        for (int j = 0; j < count; j++) fn("tick");
    }
    static void report(String name) {
        Collections.sort(times);
        System.out.printf(Locale.ROOT, "NCA_COST %s calls=%d peak=%d p50=%.2f p95=%.2f ms%n",
            name, times.size(), peak, times.get(times.size()/2), times.get((int)(times.size()*.95)));
        peak=0; times.clear();
    }
    static int get(String field) { return lab().getInt(field).orElseThrow(); }
    static CompoundTag model() { return lab().getCompound("model").orElseThrow(); }
    static ListTag cells() { return lab().getList("g").orElseThrow(); }
    static List<Integer> occupied(String field) {
        var g = cells();
        var wood = new ArrayList<Integer>();
        for (int i=0; i<g.size(); i++) {
            var c=g.getCompoundOrEmpty(i);
            if (c.getIntOr(field,0)>0) wood.add(i);
        }
        return wood;
    }

    static Snapshot snapshot() {
        var grid = cells();
        var rocks = new ArrayList<Integer>();
        for (int i=0; i<grid.size(); i++)
            if (grid.getCompoundOrEmpty(i).getIntOr("k", -1) == 4) rocks.add(i);
        return new Snapshot(get("time"), lab().getFloat("flux").orElseThrow(), occupied("w"),
                            occupied("r"), occupied("l"), rocks);
    }

    // Check face connectivity independently from both the flow value and the
    // light's local occupancy. Disconnected pieces can briefly survive a cut.
    static long connected(Snapshot frame, boolean cube) {
        MutableGraph<Integer> graph = GraphBuilder.undirected().build();
        frame.wood.forEach(graph::addNode);
        int[] strides = cube ? new int[]{1,8,72} : new int[]{1,14};
        for (int i : frame.wood)
            for (int d : strides)
                if (graph.nodes().contains(i+d)) graph.putEdge(i,i+d);
        var reached = new HashSet<Integer>();
        for (int root : frame.roots) reached.addAll(Graphs.reachableNodes(graph,root));
        return frame.lights.stream().filter(reached::contains).count();
    }

    static List<Entity> tagged(String tag) {
        var found = new ArrayList<Entity>();
        for (var e : test.getLevel().getAllEntities())
            if (e.isAlive() && e.entityTags().contains("nca." + tag)) found.add(e);
        return found;
    }

    static void checkView() {
        var origin = tagged("anchor").getFirst().blockPosition();
        var actual = new HashMap<BlockPos,String>();
        for (var e : tagged("cell")) {
            var data = new EntityDataAccessor(e).getData();
            var state = data.getStringOr("block_state",data.getCompoundOrEmpty("block_state").getStringOr("id",""));
            var previous = actual.put(e.blockPosition().subtract(origin), state);
            test.assertTrue(previous == null, "duplicate display at " + e.position());
        }
        var expected = new HashMap<BlockPos,String>();
        for (var tile : cells()) {
            var c = (CompoundTag)tile;
            if (c.getIntOr("k",-1)<0) continue;
            var pos = new BlockPos(c.getIntOr("x",-1),c.getIntOr("y",-1),c.getIntOr("z",-1));
            var block = switch (c.getIntOr("k",-1)) {
                case 2 -> "redstone_block";
                case 3 -> "ochre_froglight";
                case 4 -> "polished_deepslate";
                default -> c.getIntOr("w",0)>0 ? "emerald_block" : null;
            };
            if (block != null) expected.put(pos,"minecraft:"+block);
        }
        test.assertTrue(expected.size()==actual.size(), "display count mismatch, expected " + expected.size() +
            ", got " + actual.size() + " at time " + get("time"));
        expected.forEach((p, block) -> test.assertTrue(block.equals(actual.get(p)),
            "display at " + p + " expected " + block + " got " + actual.get(p)));
    }

    static void compareBoard(boolean cube) {
        fn(cube ? "infer3d" : "infer");
        var frozen = model().copy();
        int prev = 0;
        double maxError = 0;
        // Require one consistent PyTorch trajectory for every sampled step.
        // Symmetric 3D detours can select different routes under FP32 reduction.
        var candidates = new ArrayList<>(cube ? oracle.cube : List.of(oracle.plane));
        var canonical = candidates.getFirst();
        for (int i = 0; i < canonical.size(); i++) {
            var frame = canonical.get(i);
            if (prev == 50) fn("wall");
            ticks((frame.step-prev) * (cube ? 4 : 1));
            test.assertTrue(get("time")==frame.step && get("part")==0, "incomplete generation " + frame.step);
            var wood = occupied("w");
            double flux = lab().getFloat("flux").orElseThrow();
            int sample = i;
            candidates.removeIf(ref -> !wood.equals(ref.get(sample).wood) ||
                    !(Math.abs(flux-ref.get(sample).flux) < 0.0002));
            test.assertTrue(!candidates.isEmpty(), "grid or flux diverged from Python at step " + frame.step);
            maxError = Math.max(maxError,Math.abs(flux-frame.flux));
            if (frame.step == 50 || frame.step == 51 || frame.step == 98) checkView();
            prev = frame.step;
        }
        test.assertTrue(frozen.equals(model()), "inference changed the model");
        System.out.println("NCA_MATCH cube=" + cube + " trajectories=" + candidates.size() +
                           " max flux error vs canonical=" + maxError);
        report(cube ? "cube" : "plane");
    }

    static double error(ListTag values, double[] reference) {
        test.assertTrue(values.size()==31 && reference.length==31, "parameter count");
        double max = 0;
        for (int i=0; i<31; i++) max=Math.max(max,Math.abs(values.getFloat(i).orElseThrow()-reference[i]));
        return max;
    }

    static List<Snapshot> playback(boolean cube) {
        fn(cube ? "infer3d" : "infer");
        var frames = new ArrayList<Snapshot>();
        frames.add(snapshot());
        for (int step = 1; step <= 98; step++) {
            if (step==51) fn("wall");
            ticks(cube ? 4 : 1);
            var frame = snapshot();
            frames.add(frame);
            test.assertTrue(frame.step==step && get("part")==0, "incomplete playback");
            if (step==51) test.assertTrue(connected(frame,cube)==0, "barrier must sever the paths");
            if (step==50 || step==98) {
                test.assertTrue(frame.flux>5.5 && connected(frame,cube)==6, "all trained paths reach the root");
                checkView();
            }
        }
        report(cube ? "trained_cube" : "trained");
        return frames;
    }
    static void learning() {
        fn("initial");
        fn("infer");
        ticks(50);
        float initialFlux = lab().getFloat("flux").orElseThrow();
        test.assertTrue(initialFlux < 1, "unexpected untrained throughput");
        report("initial");
        fn("train");
        ticks(1);
        test.assertTrue(occupied("r").equals(List.of(26)) && occupied("l").equals(List.of(0,4,7)), "seeded task");
        test.assertTrue(get("time")==4 && lab().getListOrEmpty("tape").size()==4, "forward tape");
        fn("pause");
        var paused = lab().copy();
        ticks(2);
        test.assertTrue(paused.equals(lab()), "paused training mutated state");
        fn("resume");
        ticks(6);
        test.assertTrue(get("time")==0 && model().getIntOr("updates",0)==1, "one optimizer step");
        test.assertTrue(lab().getListOrEmpty("tape").isEmpty(), "tape survives backward pass");
        var first = oracle.first;
        double loss = model().getFloat("loss").orElseThrow();
        double gradient = error(lab().getListOrEmpty("grad"), first.raw);
        double params = error(model().getListOrEmpty("w"), first.weights);
        System.out.println("NCA_ADAM loss=" + loss + " gradientError=" + gradient + " weightError=" + params);
        test.assertTrue(Math.abs(loss-first.loss)<1e-5 && gradient<1e-5 && params<2e-5, "PyTorch update mismatch");
        var snapshot = model().copy();
        fn("save");
        ticks(7*63);
        test.assertTrue(get("running")==0 && model().getIntOr("updates",0)==64, "training completion");
        test.assertTrue(model().getFloat("loss").orElseThrow() < 0, "objective did not improve");
        System.out.println("NCA_TRAIN final loss=" + model().getFloatOr("loss",0));
        report("train");
        var learned = model().copy();
        var plane = playback(false);
        var cube = playback(true);
        test.assertTrue(learned.equals(model()), "trained model changed during playback");
        System.out.println("NCA_TRANSFER initial=" + initialFlux + " plane=" + plane.get(50).flux +
                           " cube=" + cube.get(50).flux);
        try {
            Files.writeString(Path.of("native.json"), new Gson().toJson(Map.of("plane",plane,"cube",cube)));
        } catch (IOException e) {
            throw new UncheckedIOException(e);
        }
        fn("restore");
        test.assertTrue(snapshot.equals(model()), "checkpoint restore lost optimizer state");
        fn("train_more");
        fn("step");
        ticks(8);
        test.assertTrue(get("running")==0 && model().getIntOr("updates",0)==2, "resumed single update");
        report("resume");
    }

    static void controls() {
        fn("clear_wall"); ticks(1);
        for (String action : List.of("rock","root","light","erase")) {
            command("execute at @e[tag=nca.anchor,limit=1] positioned ~1 ~2 ~ run function nca:" + action);
            ticks(1);
            int expect = switch(action) {case "rock" -> 4; case "root" -> 2; case "light" -> 3; default -> 0;};
            test.assertTrue(cells().getCompoundOrEmpty(29).getIntOr("k",-1)==expect,"brush " + action);
            checkView();
        }
        fn("cut"); fn("step"); ticks(2);
        test.assertTrue(get("running")==0 && get("time")==104, "single frame");
        report("edits");
    }

    static void exercise() {
        compareBoard(false);
        controls();
        compareBoard(true);
        learning();
        fn("stop");
        test.assertTrue(tagged("cell").isEmpty() && tagged("anchor").isEmpty(),"fixture cleanup");
        fn("pretrained");
        fn("infer");
        test.runAfterDelay(5, () -> {
            test.assertTrue(get("time")>0, "automatic tick delivery");
            fn("stop");
            test.assertTrue(tagged("cell").isEmpty() && tagged("anchor").isEmpty(),"automatic cleanup");
            test.succeed();
        });
    }
    static void run(GameTestHelper t) {
        test=t;
        var origin=Vec3.atLowerCornerOf(t.absolutePos(new BlockPos(3,6,3)));
        source=t.getLevel().getServer().createCommandSourceStack()
            .withLevel(t.getLevel()).withPosition(origin).withSuppressedOutput();
        command("forceload add ~-16 ~-16 ~24 ~32");
        t.runAfterDelay(10, Acceptance::exercise);
    }
}
