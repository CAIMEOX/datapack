import java.util.Arrays;
import java.util.List;
import java.util.Random;
import net.minecraft.gametest.framework.GameTestHelper;
import net.minecraft.world.level.ClipContext;
import net.minecraft.world.phys.HitResult;
import net.minecraft.world.phys.Vec3;
import net.minecraft.world.phys.shapes.CollisionContext;
import net.minecraft.world.scores.ScoreHolder;

/** Compare signed fixed-point casts to the pinned server's own block collider. */
final class TerrainCheck {
    private static final List<String> RESULTS = List.of("hit", "hx", "hy", "hz", "nx", "ny", "nz");
    private static final List<String> BLOCKS = List.of(
        "stone", "stone_slab[type=bottom]", "stone_slab[type=top]", "stone_slab[type=double]",
        "oak_stairs[facing=north,half=bottom]", "stone_stairs[facing=east,half=top,shape=inner_right]",
        "oak_stairs[facing=south,half=bottom,shape=outer_left]", "oak_fence[north=true,east=true]",
        "cobblestone_wall[up=true,west=low]", "iron_bars[north=true,south=true]", "snow[layers=4]",
        "snow[layers=1]", "oak_trapdoor[open=true,facing=north]", "oak_trapdoor[open=false]",
        "oak_fence_gate[open=true]", "cactus", "red_carpet", "chest", "dirt_path", "cauldron",
        "hopper[facing=north]", "hopper[facing=down]", "composter", "scaffolding", "water", "lava",
        "short_grass", "air");

    private final GameTestHelper test;
    private int checked;

    TerrainCheck(GameTestHelper test) {
        this.test = test;
    }

    private void command(String text) {
        Acceptance.command(test, text);
    }

    private int[] reference(int[] ray) {
        Vec3 from = Acceptance.origin.add(ray[0]/4096., ray[1]/4096., ray[2]/4096.);
        Vec3 to = from.add(ray[3]/4096., ray[4]/4096., ray[5]/4096.);
        var collision = test.getLevel().clip(new ClipContext(from,to,ClipContext.Block.COLLIDER,
            ClipContext.Fluid.NONE,CollisionContext.empty()));
        boolean hit = collision.getType() == HitResult.Type.BLOCK;
        var p = collision.getLocation().subtract(Acceptance.origin).scale(4096);
        var face = collision.getDirection();
        return new int[]{hit ? 1 : 0, (int)Math.round(p.x), (int)Math.round(p.y), (int)Math.round(p.z),
            hit ? face.getStepX() : 0, hit ? face.getStepY() : 0, hit ? face.getStepZ() : 0};
    }

    private int check(int... ray) {
        return expect(ray,reference(ray));
    }

    private int expect(int[] ray, int[] expected) {
        var board = test.getLevel().getScoreboard();
        var objective = board.getObjective("spider.oria");
        for (int i=0; i<ray.length; ++i)
            board.getOrCreatePlayerScore(ScoreHolder.forNameOnly("#g.spider:input:" + i),objective).set(ray[i]);
        var charge = board.getOrCreatePlayerScore(ScoreHolder.forNameOnly("#g.spider:ray/cost:0"),objective);
        charge.set(0);
        var sample = Acceptance.measure(test,"spider:query");
        for (int i=0; i<RESULTS.size(); ++i) {
            String key = RESULTS.get(i);
            var slot = ScoreHolder.forNameOnly("#g.spider:ray/" + key + ":0");
            int observed = board.getPlayerScoreInfo(slot,objective).value();
            int tolerance = i >= 1 && i <= 3 ? 1 : 0;
            if (Math.abs(observed - expected[i]) > tolerance)
                throw new AssertionError(Arrays.toString(ray) + " " + key + "=" + observed + " expected " + expected[i]);
        }
        test.assertTrue(sample.cost() <= charge.get(), "estimated cost covers the measured cast");
        ++checked;
        return sample.cost();
    }

    void run() {
        command("summon marker ~ ~ ~ {Tags:[\"spider.fixture\"]}");
        Acceptance.source = Acceptance.source.withEntity(Acceptance.tagged(test,"fixture").getFirst());
        command("fill ~-4 ~-3 ~-4 ~4 ~4 ~4 air");
        command("fill ~-4 ~-1 ~-4 ~4 ~-1 ~4 stone");
        check(-17,7000,32,0,-16100,0);
        check(1334,15849,-1254,0,-16384,0);
        check(22,13,11,0,-1024,0);
        check(-3500,8100,3200,3200,-10000,-2700);
        check(3234,3412,-2244,0,-100,0);
        // Walking includes exact end contacts and zero-length probes are misses.
        int[] surface = {1,17,0,239,0,1,0};
        expect(new int[]{17,4096,239,0,-4096,0},surface);
        expect(new int[]{17,2,239,0,-4,0},surface);
        expect(new int[]{17,0,239,0,-4,0},surface);
        expect(new int[]{17,24576,239,0,-24576,0},surface);
        expect(new int[]{17,24577,239,0,-24576,0},new int[]{0,17,1,239,0,0,0});
        expect(new int[]{17,0,239,0,0,0},new int[]{0,17,0,239,0,0,0});
        command("setblock ~ ~ ~ stone strict");
        check(-3055,1902,2444,5011,0,0);
        check(7945,1902,2444,-5011,0,0);
        check(1984,5197,1000,0,-4403,0);
        check(2994,2244,5000,0,0,-6000);
        check(2994,2244,-5000,0,0,6000);
        var random = new Random(5173);
        for (String block : BLOCKS) {
            command("setblock ~ ~ ~ " + block + " strict");
            for (int i=0; i<40; ++i) {
                int x = random.nextInt(1,4095);
                int z = random.nextInt(1,4095);
                int y = random.nextInt(7200,12000);
                check(x,y,z,0,-16384,0);
                check(x-2500,y,z+1200,random.nextInt(3000,6500),-14761,random.nextInt(-4100,-1100));
            }
        }
        command("setblock ~ ~ ~ oak_fence strict");
        expect(new int[]{2048,6146,2048,0,-4,0},new int[]{1,2048,6144,2048,0,1,0});
        command("setblock ~ ~ ~ stone_slab[type=top] strict");
        check(1999,1514,1214,0,3000,0);
        check(1999,1514,1214,0,-2500,0);
        command("fill ~-4 ~-3 ~-4 ~4 ~4 ~4 air");
        check(-2286,3823,-2221,0,-16384,0);
        check(-2286,3823,-2221,3937,-10384,2345);
        command("fill ~-4 ~-1 ~-4 ~4 ~-1 ~4 stone");
        command("fill ~ ~ ~-4 ~4 ~ ~4 stone_slab[type=bottom]");
        command("fill ~2 ~ ~-4 ~4 ~ ~4 stone_stairs[facing=north,half=bottom]");
        int total = 0;
        for (int i=0; i<72; ++i)
            total += check(4096*(i%9-4)+2048,6144,4096*((i/9)%7-3)+2048,0,-14189,8192);
        System.out.println("SPIDER_TERRAIN cases=" + checked + " course72=" + total);
        test.succeed();
    }
}
