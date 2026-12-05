package chip8.integration;

import com.mojang.authlib.GameProfile;
import io.netty.channel.embedded.EmbeddedChannel;
import java.lang.reflect.Field;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HexFormat;
import java.util.List;
import java.util.Objects;
import java.util.UUID;
import net.minecraft.commands.CommandSourceStack;
import net.minecraft.commands.Commands;
import net.minecraft.commands.execution.ExecutionContext;
import net.minecraft.core.registries.Registries;
import net.minecraft.gametest.framework.GameTestHelper;
import net.minecraft.gametest.framework.TestFunctionLoader;
import net.minecraft.nbt.CompoundTag;
import net.minecraft.nbt.IntTag;
import net.minecraft.nbt.ListTag;
import net.minecraft.network.Connection;
import net.minecraft.network.protocol.PacketFlow;
import net.minecraft.network.protocol.game.ServerboundPlayerInputPacket;
import net.minecraft.network.protocol.game.ServerboundPlayerLoadedPacket;
import net.minecraft.resources.Identifier;
import net.minecraft.resources.ResourceKey;
import net.minecraft.server.level.ServerPlayer;
import net.minecraft.server.network.CommonListenerCookie;
import net.minecraft.server.players.NameAndId;
import net.minecraft.util.ProblemReporter;
import net.minecraft.world.entity.Entity;
import net.minecraft.world.entity.player.Input;
import net.minecraft.world.level.storage.TagValueInput;

/** Runs the generated Minecraft functions on the locked native GameTest server. */
public final class Acceptance {
    static final Identifier STATE = Identifier.parse("chip8:state");
    // Packed independently from Timendus v4.2 result images, row-major and MSB first.
    static final String CORAX_FRAME = "af56ff021190c1c5186f8a5bb5317f2eeffdd11c8c200b4b5ef6ae4ee6d4313b";
    static final String FLAGS_FRAME = "7746645c50811d4123d6fd15c5989932bfc92f1840ca6a52d25a53845f991b98";
    private static final Field QUOTA = quotaField();

    record Player(ServerPlayer entity, EmbeddedChannel channel) {
        List<Object> packets() {
            channel.runPendingTasks();
            // Minecraft defers player connection flushes until the end of a world tick.
            channel.flushOutbound();
            var packets = new ArrayList<Object>();
            Object packet;
            while ((packet = channel.readOutbound()) != null) packets.add(packet);
            return packets;
        }

        void input(boolean w, boolean s, boolean a, boolean d, boolean space) {
            input(w, s, a, d, space, false);
        }

        void input(boolean w, boolean s, boolean a, boolean d, boolean space, boolean sprint) {
            entity.connection.handlePlayerInput(new ServerboundPlayerInputPacket(
                new Input(w, s, a, d, space, false, sprint)));
        }
    }

    static Player join(GameTestHelper test, String name) {
        return join(test, new GameProfile(UUID.randomUUID(), name));
    }

    static Player join(GameTestHelper test, GameProfile profile) {
        var server = test.getLevel().getServer();
        var cookie = CommonListenerCookie.createInitial(profile, false);
        var player = new ServerPlayer(server, test.getLevel(), profile, cookie.clientInformation());
        var data = server.getPlayerList().loadPlayerData(new NameAndId(profile))
            .map(nbt -> TagValueInput.create(ProblemReporter.DISCARDING, server.registryAccess(), nbt));
        data.ifPresent(player::load);
        var connection = new Connection(PacketFlow.SERVERBOUND);
        var channel = new EmbeddedChannel(connection);
        server.getPlayerList().placeNewPlayer(connection, player, cookie);
        // The native login restores a saved vehicle after the player enters the level.
        data.ifPresent(player::loadAndSpawnParentVehicle);
        player.setNoGravity(true);
        player.connection.handleAcceptPlayerLoad(new ServerboundPlayerLoadedPacket());
        return new Player(player, channel);
    }

    static void command(GameTestHelper t, CommandSourceStack source, String command) {
        t.getLevel().getServer().getCommands().performPrefixedCommand(source, command);
    }

    static void server(GameTestHelper t, String command) {
        command(t, t.getLevel().getServer().createCommandSourceStack().withLevel(t.getLevel())
            .withSuppressedOutput(), command);
    }

    static void playerCommand(GameTestHelper t, Player player, String command) {
        command(t, t.getLevel().getServer().createCommandSourceStack().withEntity(player.entity())
            .withLevel(t.getLevel()).withPosition(player.entity().position())
            .withRotation(player.entity().getRotationVector()).withSuppressedOutput(), command);
    }

    static CompoundTag state(GameTestHelper t) {
        return t.getLevel().getServer().getCommandStorage().get(STATE);
    }

    static CompoundTag cpu(GameTestHelper t) {
        return state(t).getCompoundOrEmpty("cpu");
    }

    static void replaceCpu(GameTestHelper t, CompoundTag cpu) {
        var state = state(t).copy();
        state.put("cpu", cpu);
        t.getLevel().getServer().getCommandStorage().set(STATE, state);
    }

    static int word(CompoundTag state, String key) {
        return state.getIntOr(key, Integer.MIN_VALUE);
    }

    static byte[] bytes(CompoundTag state, String key, int size) {
        ListTag list = state.getListOrEmpty(key);
        if (list.size() != size) throw new AssertionError(key + " length " + list.size() + " != " + size);
        var bytes = new byte[size];
        for (int i = 0; i < size; i++) {
            int value = list.getIntOr(i, -1);
            if (value < 0 || value > 255) throw new AssertionError(key + "[" + i + "] invalid byte " + value);
            bytes[i] = (byte) value;
        }
        return bytes;
    }

    static ListTag words(int... values) {
        var list = new ListTag();
        for (int value : values) list.add(IntTag.valueOf(value));
        return list;
    }

    static String frameHash(GameTestHelper t) {
        return sha256(bytes(cpu(t), "frame", 256));
    }

    static String sha256(byte[] bytes) {
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(bytes));
        } catch (NoSuchAlgorithmException e) {
            throw new AssertionError(e);
        }
    }

    static void equal(GameTestHelper t, Object actual, Object expected, String context) {
        t.assertTrue(Objects.equals(actual, expected), context + " expected " + expected + ", got " + actual);
    }

    static List<Entity> tagged(GameTestHelper t, String tag) {
        var entities = new ArrayList<Entity>();
        for (var entity : t.getLevel().getAllEntities()) {
            if (!entity.isRemoved() && entity.entityTags().contains(tag)) entities.add(entity);
        }
        return entities;
    }

    static void keys(GameTestHelper t, String context, int... expected) {
        var keys = cpu(t).getListOrEmpty("keys");
        var held = new ArrayList<Integer>();
        for (int key = 0; key < keys.size(); key++) if (keys.getIntOr(key, 0) == 1) held.add(key);
        equal(t, keys.size(), 16, "CHIP-8 key count");
        equal(t, held, Arrays.stream(expected).boxed().toList(), context);
    }

    private static Field quotaField() {
        // The locked server has no public accessor for the native execution counter.
        try {
            var field = ExecutionContext.class.getDeclaredField("commandQuota");
            field.setAccessible(true);
            return field;
        } catch (ReflectiveOperationException e) {
            throw new ExceptionInInitializerError(e);
        }
    }

    private static int remaining(ExecutionContext<?> context) {
        try {
            return QUOTA.getInt(context);
        } catch (IllegalAccessException e) {
            throw new AssertionError(e);
        }
    }

    static int commandCost(GameTestHelper t, CommandSourceStack source, String text) {
        int[] before = {0};
        ExecutionContext<?>[] captured = {null};
        Commands.executeCommandInContext(source, context -> {
            captured[0] = context;
            before[0] = remaining(context);
            command(t, source, text);
        });
        return before[0] - remaining(captured[0]);
    }

    static int tick(GameTestHelper t) {
        var manager = t.getLevel().getServer().getFunctions();
        var source = manager.getGameLoopSender().withLevel(t.getLevel());
        var entries = manager.getTag(Identifier.parse("minecraft:tick"));
        t.assertTrue(entries.stream().anyMatch(entry -> entry.id().getNamespace().equals("chip8")),
            "the shipping pack is registered in the vanilla tick tag");
        int quota = 0;
        for (var entry : entries) {
            quota += commandCost(t, source, "function " + entry.id());
        }
        return quota;
    }

    public static void main(String[] args) throws Exception {
        TestFunctionLoader.registerLoader(registry -> {
            registry.accept(ResourceKey.create(Registries.TEST_FUNCTION, Identifier.parse("chip8_test:cabinet")),
                CabinetAcceptance::run);
            registry.accept(ResourceKey.create(Registries.TEST_FUNCTION, Identifier.parse("chip8_test:vm")),
                VmAcceptance::run);
        });
        net.minecraft.gametest.Main.main(args);
    }
}
