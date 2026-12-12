import com.google.gson.Gson;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import net.minecraft.SharedConstants;
import net.minecraft.core.BlockPos;
import net.minecraft.core.registries.BuiltInRegistries;
import net.minecraft.server.Bootstrap;
import net.minecraft.world.level.EmptyBlockGetter;
import net.minecraft.world.level.block.Block;
import net.minecraft.world.level.block.state.BlockState;
import net.minecraft.world.phys.shapes.BooleanOp;
import net.minecraft.world.phys.shapes.CollisionContext;
import net.minecraft.world.phys.shapes.Shapes;
import net.minecraft.world.phys.shapes.VoxelShape;

/**
 * Development tool for refreshing assets/collision.json from the pinned Java server.
 * Run java -cp "$serverClasspath" scripts/CollisionShapes.java assets/collision.json.
 * The server classpath comprises server-26.3.jar and its unpacked libraries.
 */
public final class CollisionShapes {
    record Box(int x0, int y0, int z0, int x1, int y1, int z1) {}
    record Part(List<List<String>> state, int index) {}
    record Family(List<String> ids, List<Part> parts) {}
    record Face(int index, List<Box> boxes) {}
    record Catalog(List<String> passable, List<Family> families, List<List<Box>> shapes, List<Face> faces) {}

    static VoxelShape shape(BlockState s) {
        var shape = s.getCollisionShape(EmptyBlockGetter.INSTANCE, BlockPos.ZERO, CollisionContext.empty());
        // Position-dependent offsets (e.g. bamboo) have no block-state property.
        return s.hasOffsetFunction() ? shape.move(s.getOffset(BlockPos.ZERO).scale(-1)) : shape;
    }

    static boolean different(VoxelShape a, VoxelShape b) {
        return Shapes.joinIsNotEmpty(a, b, BooleanOp.NOT_SAME);
    }

    static int fixed(double x) {
        return Math.toIntExact(Math.round(4096 * x));
    }

    static List<Box> boxes(VoxelShape shape) {
        return shape.toAabbs().stream().map(b -> new Box(
            fixed(b.minX), fixed(b.minY), fixed(b.minZ),
            fixed(b.maxX), fixed(b.maxY), fixed(b.maxZ))).toList();
    }

    // Project away properties (e.g. waterlogged) that never change the collider.
    static List<Part> profile(Block block, Map<List<Box>, Integer> indices, Map<Integer, List<Box>> faces) {
        var all = block.getStateDefinition().getPossibleStates();
        var keys = block.getStateDefinition().getProperties().stream()
            .filter(p -> all.stream().anyMatch(s -> different(shape(s), shape(s.cycle(p))))).toList();
        var states = new LinkedHashMap<List<List<String>>, Integer>();
        for (var s : all) {
            var values = keys.stream().map(p -> List.of(p.getName(), p.value(s).valueName())).toList();
            int index = states.computeIfAbsent(values, k -> indices.computeIfAbsent(boxes(shape(s)), b -> indices.size()));
            var interaction = boxes(s.getInteractionShape(EmptyBlockGetter.INSTANCE, BlockPos.ZERO));
            var existing = faces.putIfAbsent(index, interaction);
            if (existing != null && !existing.equals(interaction))
                throw new IllegalStateException("Interaction shape depends on more than the collider for " + s);
        }
        return states.entrySet().stream().map(e -> new Part(e.getKey(), e.getValue())).toList();
    }

    public static void main(String[] args) throws Exception {
        SharedConstants.tryDetectVersion();
        Bootstrap.bootStrap();
        var passable = new ArrayList<String>();
        var indices = new LinkedHashMap<List<Box>, Integer>();
        indices.put(List.of(), 0);
        indices.put(boxes(Shapes.block()), 1);
        var groups = new LinkedHashMap<List<Part>, List<String>>();
        var faces = new LinkedHashMap<Integer, List<Box>>();
        for (var block : BuiltInRegistries.BLOCK) {
            var id = BuiltInRegistries.BLOCK.getKey(block).toString();
            var parts = profile(block, indices, faces);
            if (parts.equals(List.of(new Part(List.of(), 0)))) passable.add(id);
            else if (!parts.equals(List.of(new Part(List.of(), 1))))
                groups.computeIfAbsent(parts, k -> new ArrayList<>()).add(id);
        }
        var families = groups.entrySet().stream().map(e -> new Family(e.getValue(), e.getKey())).toList();
        var overrides = faces.entrySet().stream().filter(e -> !e.getValue().isEmpty())
            .map(e -> new Face(e.getKey(), e.getValue())).toList();
        try (var out = Files.newBufferedWriter(Path.of(args[0]))) {
            new Gson().toJson(new Catalog(passable, families, List.copyOf(indices.keySet()), overrides), out);
            out.newLine();
        }
    }
}
