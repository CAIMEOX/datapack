import java.lang.reflect.Field;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.BitSet;
import java.util.List;
import java.util.Locale;

import com.mojang.math.Transformation;
import net.minecraft.commands.CommandSourceStack;
import net.minecraft.commands.Commands;
import net.minecraft.commands.execution.ExecutionContext;
import net.minecraft.core.BlockPos;
import net.minecraft.core.registries.Registries;
import net.minecraft.gametest.framework.GameTestHelper;
import net.minecraft.gametest.framework.TestFunctionLoader;
import net.minecraft.nbt.CompoundTag;
import net.minecraft.network.protocol.game.ServerboundPlayerInputPacket;
import net.minecraft.resources.Identifier;
import net.minecraft.resources.ResourceKey;
import net.minecraft.server.commands.data.EntityDataAccessor;
import net.minecraft.world.entity.Entity;
import net.minecraft.world.entity.player.Input;
import net.minecraft.world.level.GameType;
import net.minecraft.world.level.block.Blocks;
import net.minecraft.world.level.block.state.BlockState;
import net.minecraft.world.phys.Vec3;
import org.joml.Matrix4d;
import org.joml.Quaterniond;
import org.joml.Vector3d;

/** Exercise the public functions and the ZIP's own tick registration on Java 26.3. */
public final class Acceptance {
    static final Field QUOTA;
    static final String TICK = System.getProperty("spider.tick");
    static {
        try {
            QUOTA = ExecutionContext.class.getDeclaredField("commandQuota");
            QUOTA.setAccessible(true);
        } catch (ReflectiveOperationException e) {
            throw new ExceptionInInitializerError(e);
        }
    }

    public static void main(String[] args) throws Exception {
        TestFunctionLoader.registerLoader(registry -> registry.accept(
            ResourceKey.create(Registries.TEST_FUNCTION, Identifier.parse("spider_test:walk")), Acceptance::run));
        net.minecraft.gametest.Main.main(args);
    }

    static CommandSourceStack source;
    static Vec3 origin;
    static void command(GameTestHelper t, String text) {
        t.getLevel().getServer().getCommands().performPrefixedCommand(source, text);
    }

    static int remaining(ExecutionContext<?> context) {
        try {
            return QUOTA.getInt(context);
        } catch (IllegalAccessException e) {
            throw new IllegalStateException(e);
        }
    }

    record Sample(int cost, double millis) {}

    static Sample measure(GameTestHelper t, String name) {
        ExecutionContext<?>[] current = {null};
        int[] start = {0};
        long before = System.nanoTime();
        Commands.executeCommandInContext(source, context -> {
            current[0] = context;
            start[0] = remaining(context);
            command(t, "function " + name);
        });
        double elapsed = (System.nanoTime() - before) / 1e6;
        int left = remaining(current[0]);
        t.assertTrue(left > 0, "quota exhausted in " + name);
        return new Sample(start[0] - left, elapsed);
    }

    static List<Entity> tagged(GameTestHelper t, String name) {
        var result = new ArrayList<Entity>();
        for (var e : t.getLevel().getAllEntities())
            if (e.isAlive() && e.entityTags().contains("spider." + name)) result.add(e);
        return result;
    }

    static CompoundTag snapshot(Entity root) {
        return new EntityDataAccessor(root).getData().getCompound("data").orElseThrow();
    }

    static double value(CompoundTag record, String key) {
        return record.getDouble(key).orElseThrow();
    }

    static Vec3 point(Entity root, CompoundTag record) {
        return root.position().add(value(record,"x"), value(record,"y"), value(record,"z"));
    }

    static Vec3 body(Entity root) {
        return point(root, snapshot(root).getCompoundOrEmpty("body"));
    }

    static Entity spawn(GameTestHelper t, String kind, int count) {
        var cost = measure(t, "spider:" + kind);
        var roots = tagged(t,"root");
        t.assertTrue(roots.size() == 1, "one body anchor after " + kind);
        Entity root = roots.getFirst();
        var state = snapshot(root);
        t.assertTrue(state.getListOrEmpty("legs").size() == count, "leg count");
        t.assertTrue(state.getListOrEmpty("poses").size() == count, "pose count");
        boolean bare = kind.equals("spawn_hexapod") || kind.equals("spawn_octopod") ||
            kind.equals("neural/spawn") || kind.equals("neural/octopod");
        t.assertTrue(value(state.getCompoundOrEmpty("body"),"bare") == (bare ? 1 : 0), "rig " + kind);
        t.assertTrue(tagged(t,"part").size() == (bare ? count * 3 : 34 + count * 16), "geometry " + kind);
        if (bare) checkBare(t,root,count);
        t.assertTrue(tagged(t,"seat").size() == 1, "seat");
        System.out.println("SPIDER_SPAWN " + kind + " cost=" + cost.cost + " position=" + body(root).subtract(origin));
        return root;
    }

    static void checkPose(GameTestHelper t, CompoundTag pose, boolean bare) {
        t.assertTrue(Math.hypot(value(pose,"x"),value(pose,"y")) <= .3 * Math.PI + 1e-5, "swing limit");
        t.assertTrue(Math.abs(value(pose,"t")) <= .075 * Math.PI + 1e-5, "twist limit");
        for (String key : List.of("a","b","c")) {
            double angle = value(pose,key) * (!bare && key.equals("a") ? -1 : 1);
            t.assertTrue(angle >= -1e-5 && angle <= .65 * Math.PI + 1e-5, "hinge limit " + key);
        }
        if (bare) t.assertTrue(value(pose,"c") == 0, "only two active hinges");
    }

    static Quaterniond rotation(CompoundTag data, String prefix) {
        return new Quaterniond(value(data,prefix+"x"), value(data,prefix+"y"),
            value(data,prefix+"z"), value(data,prefix+"w"));
    }

    // Reconstruct the solved tip independently of the native float providers.
    record Error(double distance, double reachLimit) {}

    static Error residual(CompoundTag body, CompoundTag leg, CompoundTag pose, List<Matrix4d> segments) {
        boolean bare = value(body,"bare") == 1;
        double s = value(leg,"s");
        var orientation = rotation(body,"q");
        var end = new Vector3d(value(leg,"ax"), value(leg,"ay"), value(leg,"az")).rotate(orientation);
        var requested = new Vector3d(value(leg,"x") - value(body,"x"), value(leg,"y") - value(body,"y"),
            value(leg,"z") - value(body,"z"));
        double reachLimit = Math.max(0, end.distance(requested) - (bare ? 3 : 3.3) * s);
        orientation.mul(rotation(leg,"o"));
        double x = value(pose,"x"), y = value(pose,"y"), swing = Math.hypot(x,y);
        if (swing > 0) orientation.rotateAxis(swing,x/swing,y/swing,0);
        orientation.rotateZ(value(pose,"t"));
        var hinges = bare ? List.of("a","b") : List.of("a","b","c");
        for (int i = 0; i <= hinges.size(); ++i) {
            if (i > 0) orientation.rotateX(value(pose,hinges.get(i - 1)));
            double length = s * (bare || i >= 2 ? 1 : i == 0 ? .5 : .8);
            if (segments != null) {
                double width = (4.5 - 1.5 * i) / 16;
                segments.add(new Matrix4d().translation(value(body,"x"),value(body,"y"),value(body,"z"))
                    .translate(end).rotate(orientation).scale(width,width,length).translate(-.5,-.5,0));
            }
            end.add(new Vector3d(0,0,length).rotate(orientation));
        }
        return new Error(end.distance(requested),reachLimit);
    }

    // Reference rows from presets.kt. Compare the full transforms, including
    // the half-width offsets that centre each block on its solved segment.
    static void checkBare(GameTestHelper t, Entity root, int count) {
        record Row(double x, double z, double hipZ, double length) {}
        var rows = count == 6
            ? List.of(new Row(1,1.1,.1,1.1),new Row(1.3,-.3,0,1.1),new Row(1.2,-2,-.1,1.6))
            : List.of(new Row(1,1.6,.1,1.1),new Row(1.3,.4,0,1),new Row(1.3,-.9,-.1,1.1),
                new Row(1.1,-2.5,-.2,1.6));
        var state = snapshot(root);
        var body = state.getCompoundOrEmpty("body");
        var expected = new ArrayList<Matrix4d>();
        for (int i = 0; i < count; ++i) {
            var leg = state.getListOrEmpty("legs").getCompoundOrEmpty(i);
            var row = rows.get(i / 2);
            double x = i % 2 == 0 ? row.x() : -row.x();
            var rest = new Quaterniond().rotationYXZ(Math.atan2(x,row.z()-row.hipZ()),Math.toRadians(-20),0);
            t.assertTrue(value(leg,"ax") == 0 && value(leg,"ay") == 0
                && Math.abs(value(leg,"az") - row.hipZ()) < 1e-6 && Math.abs(value(leg,"rx") - x) < 1e-6
                && Math.abs(value(leg,"rz") - row.z()) < 1e-6 && Math.abs(value(leg,"s") - row.length()) < 1e-6
                && Math.abs(Math.abs(rest.dot(rotation(leg,"o"))) - 1) < 1e-6, "leg preset " + i);
            residual(body,leg,state.getListOrEmpty("poses").getCompoundOrEmpty(i),expected);
        }
        var board = t.getLevel().getScoreboard();
        var owner = board.getObjective("spider.id");
        var seen = new BitSet();
        for (var part : tagged(t,"part")) {
            if (board.getPlayerScoreInfo(part,owner).value() != board.getPlayerScoreInfo(root,owner).value()) continue;
            int index = board.getPlayerScoreInfo(part,board.getObjective("spider.part")).value();
            t.assertTrue(index >= 0 && index < expected.size() && !seen.get(index), "unique segment " + index);
            seen.set(index);
            var data = new EntityDataAccessor(part).getData();
            var transform = data.read("transformation",Transformation.EXTENDED_CODEC).orElseThrow();
            t.assertTrue(data.read("block_state",BlockState.CODEC).orElseThrow().getBlock() == Blocks.NETHERITE_BLOCK
                && part.position().equals(root.position())
                && expected.get(index).equals(new Matrix4d(transform.getMatrix()),.004), "netherite segment " + index);
        }
        t.assertTrue(seen.cardinality() == count * 3, "three displays per leg");
    }

    static void walk(GameTestHelper t, Entity root, String group, int steps) {
        var cost = new int[steps];
        var time = new double[steps];
        var start = body(root);
        int movingMask = 0;
        double unreachable = 0;
        double excess = 0;
        var errors = new ArrayList<Double>();
        int landings = 0;
        var previous = new Vec3[8];
        var lastStep = new int[8];
        int maxWait = 0;
        double maxSlip = 0;
        double maxTilt = 0;
        for (int i = 0; i < steps; ++i) {
            var sample = measure(t, TICK);
            cost[i] = sample.cost;
            time[i] = sample.millis;
            var state = snapshot(root);
            var body = state.getCompoundOrEmpty("body");
            var pos = point(root, body);
            t.assertTrue(Double.isFinite(pos.length()),"finite torso");
            maxTilt = Math.max(maxTilt, Math.abs(value(body, "qx")));
            var legs = state.getListOrEmpty("legs");
            var poses = state.getListOrEmpty("poses");
            int mask = 0;
            for (int j = 0; j < legs.size(); ++j) {
                var leg = legs.getCompoundOrEmpty(j);
                checkPose(t, poses.getCompoundOrEmpty(j),value(body,"bare") == 1);
                var error = residual(body,leg,poses.getCompoundOrEmpty(j),null);
                errors.add(error.distance());
                if (error.distance() > 0.08) System.out.printf(Locale.ROOT,
                    "far %s frame=%d leg=%d gap=%.3f residual=%.3f moving=%d started=%d stopped=%d%n",
                    group,i,j,error.reachLimit(),error.distance(),(int)value(leg,"moving"),
                    (int)value(leg,"started"), (int)value(leg,"stopped"));
                unreachable = Math.max(unreachable,error.reachLimit());
                excess = Math.max(excess,error.distance() - error.reachLimit());
                var foot = point(root, leg);
                if (value(leg,"moving") > 0) {
                    movingMask |= 1 << j;
                    lastStep[j] = i;
                }
                maxWait = Math.max(maxWait, i - lastStep[j]);
                if (value(leg,"contact") > 0) {
                    mask |= 1 << j;
                    if (previous[j] != null) maxSlip = Math.max(maxSlip,previous[j].distanceTo(foot));
                    else if (i > 0) landings++;
                    previous[j] = foot;
                } else previous[j] = null;
            }
            if (i < 4 || i % 10 == 9)
                System.out.printf(Locale.ROOT, "frame %s %d pos=%s support=%02x qx=%.3f cost=%d ms=%.2f%n",
                    group, i, pos.subtract(origin), mask, value(body,"qx"), sample.cost, sample.millis);
        }
        Arrays.sort(cost);
        Arrays.sort(time);
        errors.sort(Double::compare);
        double p95 = errors.get((int)Math.ceil(.95*errors.size())-1);
        System.out.printf(Locale.ROOT,"SPIDER_TIPS %s count=%d p95=%.4f max=%.4f reachGap=%.4f excess=%.4f%n",
            group,errors.size(),p95,errors.getLast(),unreachable,excess);
        t.assertTrue(p95 < .012, "joint chain tracks the foot " + group);
        var change = body(root).subtract(start);
        System.out.printf(Locale.ROOT, "SPIDER_%s frames=%d moved=%s moving=%02x landings=%d maxSlip=%.5f tilt=%.4f " +
            "wait=%d peak=%d p50=%.2f p95=%.2f%n", group,steps,change,movingMask,landings,maxSlip,maxTilt,maxWait,
            cost[steps-1],time[steps/2],time[(int)Math.ceil(.95*steps)-1]);
        t.assertTrue(change.z > steps * .05, "forward travel " + group);
        t.assertTrue(landings >= 4, "feet replant " + group);
        int count = snapshot(root).getListOrEmpty("legs").size();
        t.assertTrue(movingMask == (1 << count) - 1 && maxWait < 30, "all legs step in " + group);
        if (group.equals("CLIMB")) t.assertTrue(maxTilt > .03, "torso pitches uphill");
        else t.assertTrue(maxSlip <= .001, "planted feet stay on the ground while anchors move");
    }

    static void remove(GameTestHelper t) {
        command(t, "function spider:remove");
        for (String tag : List.of("root","part","seat","goal","preview"))
            t.assertTrue(tagged(t,tag).isEmpty(),"clear " + tag);
    }

    @SuppressWarnings("removal") // The 26.3 helper joins the simulated rider to the player list.
    static void controls(GameTestHelper t) {
        var spider = spawn(t,"spawn_large",8);
        t.assertTrue(value(snapshot(spider).getCompoundOrEmpty("body"),"scale") == 1.5, "large scale");
        var rider = t.makeMockServerPlayerInLevel();
        rider.setGameMode(GameType.CREATIVE);
        rider.setPos(origin.add(.25, 1, .25));
        rider.setXRot(90);
        var asPlayer = source.withEntity(rider).withPosition(rider.position()).withRotation(rider.getRotationVector());
        var commands = t.getLevel().getServer().getCommands();
        commands.performPrefixedCommand(asPlayer,"function spider:point");
        var points = tagged(t,"goal");
        t.assertTrue(points.size() == 1 && Math.abs(points.getFirst().getY() - origin.y) < .02,
            "point at solid ground");
        commands.performPrefixedCommand(asPlayer,"function spider:ride");
        t.assertTrue(rider.getVehicle() == tagged(t,"seat").getFirst(), "mounted nearest walker");
        rider.setXRot(0);
        rider.setYRot(90);
        rider.connection.handlePlayerInput(new ServerboundPlayerInputPacket(
            new Input(true,false,false,false,false,false,false)));
        for (int i=0; i<10; ++i) measure(t,TICK);
        t.assertTrue(rider.isPassenger() && body(spider).x < origin.x - .1,"rider overrides waypoint");
        command(t,"function spider:grip");
        measure(t,TICK);
        var state = snapshot(spider).getCompoundOrEmpty("body");
        t.assertTrue(value(state,"grip") == 1 && value(state,"mode") == 2,"ground oriented grip");
        command(t,"function spider:release");
        remove(t);
        t.assertTrue(!rider.isPassenger(), "dismount on removal");
        var follower = spawn(t,"spawn",8);
        rider.setPos(origin.add(3,0,-5));
        double before = body(follower).distanceTo(rider.position());
        for (int i=0; i<45; ++i) measure(t,TICK);
        double after = body(follower).distanceTo(rider.position());
        System.out.println("SPIDER_PURSUIT before=" + before + " after=" + after);
        t.assertTrue(after < before - 2, "turn to follow the player");
        remove(t);
        rider.setPos(origin.add(.5, 3, .5));
        rider.setYRot(0);
        rider.setXRot(0);
        command(t,"fill ~-6 ~ ~5 ~6 ~16 ~5 stone");
        for (String preset : List.of("attach","attach_octopod")) {
            commands.performPrefixedCommand(asPlayer.withPosition(rider.position())
                .withRotation(rider.getRotationVector()),"function spider:" + preset);
            var wall = tagged(t,"root").getFirst();
            var wallStart = body(wall);
            t.assertTrue(value(snapshot(wall).getCompoundOrEmpty("body"),"uz") < -.999,"picked wall face");
            command(t,"function spider:forward");
            int wallPeak = 0;
            for (int i=0; i<32; ++i) wallPeak = Math.max(wallPeak, measure(t,TICK).cost);
            var climb = body(wall).subtract(wallStart);
            System.out.println("SPIDER_WALL " + preset + " moved=" + climb + " peak=" + wallPeak);
            t.assertTrue(climb.y > 2 && Math.abs(climb.z) < .5,"wall climb");
            if (preset.equals("attach_octopod")) checkBare(t,wall,8);
            remove(t);
        }
        command(t,"fill ~-6 ~ ~5 ~6 ~16 ~5 air");
        command(t,"fill ~-6 ~7 ~-5 ~6 ~7 ~14 stone");
        rider.setXRot(-90);
        for (String preset : List.of("attach","attach_hexapod")) {
            commands.performPrefixedCommand(asPlayer.withPosition(rider.position())
                .withRotation(rider.getRotationVector()),"function spider:" + preset);
            var inverted = tagged(t,"root").getFirst();
            var top = body(inverted);
            t.assertTrue(value(snapshot(inverted).getCompoundOrEmpty("body"),"uy") < -.999,"picked underside");
            command(t,"function spider:forward");
            int ceilingPeak = 0;
            for (int i=0; i<32; ++i) ceilingPeak = Math.max(ceilingPeak, measure(t,TICK).cost);
            var horizontal = body(inverted).subtract(top);
            System.out.println("SPIDER_CEILING " + preset + " moved=" + horizontal + " peak=" + ceilingPeak);
            t.assertTrue(horizontal.z > 2 && Math.abs(horizontal.y) < .5,"ceiling walk");
            if (preset.equals("attach_hexapod")) checkBare(t,inverted,6);
            remove(t);
        }
        rider.discard();
        System.out.println("SPIDER_CONTROLS point ride grip release");
    }

    static void instances(GameTestHelper t) {
        var first = spawn(t, "spawn",8);
        // A saved robot created before the legs-only presets has no style field.
        command(t,"data remove entity @e[tag=spider.root,limit=1] data.body.bare");
        command(t,"function spider:forward");
        command(t,"execute positioned ~7 ~ ~ run function spider:spawn_hexapod");
        command(t,"execute positioned ~7 ~ ~ run function spider:forward");
        var second = tagged(t,"root").stream().filter(e -> e != first).findFirst().orElseThrow();
        for (int i=0; i<16; ++i) measure(t,TICK);
        t.assertTrue(body(first).z > origin.z+5 && body(second).z > origin.z+5, "both walkers advance");
        t.assertTrue(value(snapshot(first).getCompoundOrEmpty("body"), "bare") == 0, "restore robot style");
        checkBare(t,second,6);
        command(t,"execute positioned ~7 ~ ~ run function spider:remove");
        t.assertTrue(first.isAlive() && !second.isAlive() && tagged(t,"seat").size() == 1
            && tagged(t,"part").size() == 162,"independent ownership");
        remove(t);
        System.out.println("SPIDER_INSTANCES two walkers with independent rigs and seats");
    }

    static void exercise(GameTestHelper t) {
        command(t, "fill ~-8 ~-1 ~-5 ~8 ~-1 ~65 stone");
        command(t, "fill ~-8 ~ ~-5 ~8 ~6 ~65 air");
        var root = spawn(t,"spawn",8);
        command(t,"function spider:forward");
        walk(t,root,"WALK",48);
        command(t,"function spider:gallop");
        walk(t,root,"GALLOP",58);
        remove(t);
        for (int n : List.of(6,8)) {
            String preset = n == 6 ? "hexapod" : "octopod";
            var bare = spawn(t,"spawn_" + preset,n);
            command(t,"function spider:forward");
            walk(t,bare,preset.toUpperCase(Locale.ROOT),48);
            checkBare(t,bare,n);
            remove(t);
        }
        command(t,"fill ~-7 ~ ~9 ~7 ~ ~12 stone_slab[type=bottom]");
        command(t,"fill ~-7 ~ ~13 ~7 ~ ~34 stone");
        var hex = spawn(t,"spawn_hex",6);
        command(t,"function spider:forward");
        walk(t,hex,"CLIMB",94);
        t.assertTrue(body(hex).y - origin.y > 1.65, "walked onto higher floor");
        command(t,"function spider:leg/1");
        measure(t,TICK);
        var leg = snapshot(hex).getListOrEmpty("legs").getCompoundOrEmpty(0);
        t.assertTrue(value(leg,"disabled") == 1 && value(leg,"contact") == 0,"disabled foot carries no load");
        command(t,"function spider:leg/1");
        command(t,"function spider:stop");
        remove(t);
        command(t,"fill ~-7 ~ ~9 ~7 ~ ~34 air");
        instances(t);
        controls(t);
        command(t,"fill ~-6 ~7 ~-5 ~6 ~7 ~14 air");
        command(t,"execute positioned ~ ~4 ~ run function spider:spawn_large_hex");
        var falling = tagged(t,"root").getFirst();
        command(t,"function spider:stop");
        double start = body(falling).y;
        int peak = 0;
        for (int i=0; i<45; ++i) peak = Math.max(peak,measure(t,TICK).cost());
        double height = body(falling).y;
        t.assertTrue(start - height > 3 && height > origin.y + 1.3,"regained support after a drop");
        System.out.println("SPIDER_DROP height=" + (height-origin.y) + " peak=" + peak);
        command(t,"function spider:forward");
        var position = body(falling);
        t.runAfterDelay(12, () -> {
            double progress = body(falling).z - position.z;
            t.assertTrue(progress > 0.5, "automatic tick tag advances the walker");
            System.out.println("SPIDER_LIVE ticks=12 progress=" + progress);
            remove(t);
            t.succeed();
        });
    }

    static void run(GameTestHelper t) {
        origin = Vec3.atLowerCornerOf(t.absolutePos(new BlockPos(3,6,3)));
        source = t.getLevel().getServer().createCommandSourceStack()
            .withLevel(t.getLevel()).withPosition(origin).withSuppressedOutput();
        if (TICK == null) {
            new TerrainCheck(t).run();
            return;
        }
        command(t,"forceload add ~-16 ~-16 ~24 ~72");
        if (System.getProperty("spider.policy") != null)
            t.runAfterDelay(10, () -> new NeuralCheck(t).exercise());
        else t.runAfterDelay(10, () -> exercise(t));
    }
}
