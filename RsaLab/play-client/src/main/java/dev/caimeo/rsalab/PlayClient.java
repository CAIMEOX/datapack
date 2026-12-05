package dev.caimeo.rsalab;

import com.google.gson.GsonBuilder;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;
import java.util.concurrent.TimeUnit;
import net.fabricmc.api.ClientModInitializer;
import net.fabricmc.fabric.api.client.event.lifecycle.v1.ClientTickEvents;
import net.minecraft.ChatFormatting;
import net.minecraft.client.Minecraft;
import net.minecraft.client.Screenshot;
import net.minecraft.client.gui.screens.ChatScreen;
import net.minecraft.client.gui.screens.TitleScreen;
import net.minecraft.client.server.IntegratedServer;
import net.minecraft.core.registries.Registries;
import net.minecraft.network.chat.ClickEvent;
import net.minecraft.network.chat.Component;
import net.minecraft.resources.Identifier;
import net.minecraft.server.MinecraftServer;
import net.minecraft.server.level.ServerPlayer;
import net.minecraft.world.Difficulty;
import net.minecraft.world.level.DataPackConfig;
import net.minecraft.world.level.GameType;
import net.minecraft.world.level.LevelSettings;
import net.minecraft.world.level.WorldDataConfiguration;
import net.minecraft.world.level.levelgen.WorldOptions;
import net.minecraft.world.level.levelgen.presets.WorldPresets;
import net.minecraft.world.scores.ScoreHolder;

/** Local client setup and an optional native datapack roundtrip. */
public final class PlayClient implements ClientModInitializer {
    private static final String WORLD = "RSA Lab";
    private static final Identifier STATE = Identifier.parse("rsa_lab:state");
    private static final String MESSAGE = "Hello from RSA Lab! A two-block message.";
    private enum Stage { KEYGEN, ENCRYPT, DECRYPT }
    private Object serverIdentity;
    private boolean opened, preparing, ready, finished, reusedKey;
    private int ticks, screenshotDelay;
    private Stage stage;
    private long deadline;

    @Override
    public void onInitializeClient() {
        ClientTickEvents.END_CLIENT_TICK.register(this::tick);
    }

    private void tick(Minecraft client) {
        if (screenshotDelay > 0 && --screenshotDelay == 0) {
            Screenshot.grab(client.gameDirectory, "rsa-lab.png", client.gameRenderer.mainRenderTarget(), 1,
                ignored -> client.execute(client::stop));
        }
        if (!opened && client.gui.screen() instanceof TitleScreen && client.gui.overlay() == null) {
            opened = true;
            var flows = client.createWorldOpenFlows();
            if (Files.exists(Path.of("saves", WORLD, "level.dat"))) {
                flows.openWorld(WORLD, () -> client.gui.setScreen(new TitleScreen()));
            } else {
                var data = new WorldDataConfiguration(
                    new DataPackConfig(List.of("vanilla", "file/rsa-lab.zip"), List.of()),
                    WorldDataConfiguration.DEFAULT.enabledFeatures());
                var settings = new LevelSettings(WORLD, GameType.CREATIVE,
                    new LevelSettings.DifficultySettings(Difficulty.PEACEFUL, false, false), true, data);
                flows.createFreshLevel(WORLD, settings, new WorldOptions(42, false, false),
                    registries -> registries.lookupOrThrow(Registries.WORLD_PRESET)
                        .getOrThrow(WorldPresets.FLAT).value().createWorldDimensions(), new TitleScreen());
            }
        }
        var server = client.getSingleplayerServer();
        if (server == null || client.player == null || !server.getWorldData().getLevelName().equals(WORLD)) return;
        if (serverIdentity != server) {
            serverIdentity = server;
            preparing = ready = finished = false;
            stage = null;
            ticks = 0;
        }
        if (++ticks % 20 != 0) return;
        if (!preparing && client.gui.screen() == null && client.gui.overlay() == null) {
            preparing = true;
            var uuid = client.player.getUUID();
            server.execute(() -> prepare(client, server, server.getPlayerList().getPlayer(uuid)));
        } else if (ready && Boolean.getBoolean("rsalab.smoke")) {
            server.execute(() -> smoke(client, server));
        }
    }

    private void prepare(Minecraft client, IntegratedServer server, ServerPlayer player) {
        if (player == null) return;
        server.setWorldAllowCommands(true);
        server.getPlayerList().op(player.nameAndId());
        server.getPlayerList().sendPlayerPermissionLevel(player);
        server.getCommands().sendCommands(player);
        player.setGameMode(GameType.CREATIVE);
        if (score(server, "#ready") != 1) {
            finish(client, false, "RSA datapack did not initialize", Map.of());
            return;
        }
        player.sendSystemMessage(Component.literal("RSA Lab · 256-bit teaching RSA. Press T to use these commands.")
            .withStyle(ChatFormatting.GOLD));
        player.sendSystemMessage(Component.literal("Choose 1. Keygen, wait, 2. Edit text, 3. Encrypt, wait, 4. Copy, 5. Decrypt, wait, 6. Read."));
        var toolbar = Component.empty();
        toolbar.append(button("1. Keygen", new ClickEvent.RunCommand("/function rsa_lab:keygen")));
        toolbar.append(button("2. Edit text", new ClickEvent.SuggestCommand("/data modify storage rsa_lab:state input.text set value \"Hello from Minecraft!\"")));
        toolbar.append(button("3. Encrypt", new ClickEvent.RunCommand("/function rsa_lab:encrypt-text")));
        toolbar.append(button("4. Copy", new ClickEvent.RunCommand("/data modify storage rsa_lab:state input.ciphertext set from storage rsa_lab:state output.ciphertext")));
        toolbar.append(button("5. Decrypt", new ClickEvent.RunCommand("/function rsa_lab:decrypt-text")));
        toolbar.append(button("6. Read", new ClickEvent.RunCommand("/data get storage rsa_lab:state output.text")));
        player.sendSystemMessage(toolbar);
        player.sendSystemMessage(Component.literal("Continue when BOTH statuses are 2. Your key is saved with this world."));
        player.sendSystemMessage(Component.empty()
            .append(button("Task status", new ClickEvent.RunCommand("/scoreboard players get #task.status rsa_lab.oria")))
            .append(button("Output status", new ClickEvent.RunCommand("/data get storage rsa_lab:state output.status")))
            .append(button("Ciphertext", new ClickEvent.RunCommand("/data get storage rsa_lab:state output.ciphertext"))));
        client.execute(() -> {
            client.options.pauseOnLostFocus = false;
            client.getWindow().setTitle("RSA Lab · T opens the command toolbar");
            ready = true;
            status("ready", Map.of());
        });
    }

    private static Component button(String label, ClickEvent event) {
        return Component.literal("[" + label + "] ").withStyle(style ->
            style.withColor(ChatFormatting.AQUA).withUnderlined(true).withClickEvent(event));
    }

    private static int score(MinecraftServer server, String holder) {
        var board = server.getScoreboard();
        var objective = board.getObjective("rsa_lab.oria");
        if (objective == null) return 0;
        var info = board.getPlayerScoreInfo(ScoreHolder.forNameOnly(holder), objective);
        return info == null ? 0 : info.value();
    }

    private static void command(MinecraftServer server, String text) {
        server.getCommands().performPrefixedCommand(server.createCommandSourceStack().withSuppressedOutput(), text);
    }

    private void smoke(Minecraft client, MinecraftServer server) {
        if (finished) return;
        var root = server.getCommandStorage().get(STATE);
        var out = root.getCompoundOrEmpty("output");
        if (stage == null) {
            deadline = System.nanoTime() + TimeUnit.MINUTES.toNanos(5);
            if (score(server, "#task.status") == 1) {
                finish(client, false, "An RSA task is already active", Map.of());
                return;
            }
            reusedKey = root.getCompoundOrEmpty("key").getIntOr("ready", 0) == 1;
            if (reusedKey) {
                encrypt(server);
            } else {
                stage = Stage.KEYGEN;
                command(server, "function rsa_lab:keygen");
            }
            return;
        }
        if (System.nanoTime() > deadline) {
            finish(client, false, "Timed out during " + stage, Map.of());
            return;
        }
        int vm = score(server, "#task.status"), application = out.getIntOr("status", 0);
        if (vm == 1) return;
        if (vm != 2 || application != 2) {
            finish(client, false, "RSA task failed during " + stage,
                Map.of("taskStatus", vm, "outputStatus", application));
            return;
        }
        switch (stage) {
            case KEYGEN -> encrypt(server);
            case ENCRYPT -> {
                var frame = out.getCompoundOrEmpty("ciphertext");
                if (frame.getIntOr("length", -1) != MESSAGE.length() || frame.getListOrEmpty("blocks").size() != 2) {
                    finish(client, false, "Unexpected text ciphertext frame", Map.of());
                    return;
                }
                command(server, "data modify storage rsa_lab:state input.ciphertext set from storage rsa_lab:state output.ciphertext");
                stage = Stage.DECRYPT;
                command(server, "function rsa_lab:decrypt-text");
            }
            case DECRYPT -> {
                var text = out.getString("text").orElse("");
                boolean passed = text.equals(MESSAGE);
                for (var player : server.getPlayerList().getPlayers()) {
                    player.sendSystemMessage(Component.literal("RSA text roundtrip: " + text).withStyle(ChatFormatting.GREEN));
                }
                finish(client, passed, "String encryption and decryption",
                    Map.of("text", text, "blocks", 2, "reusedKey", reusedKey,
                        "keyReady", root.getCompoundOrEmpty("key").getIntOr("ready", 0)));
            }
        }
    }

    private void encrypt(MinecraftServer server) {
        stage = Stage.ENCRYPT;
        command(server, "data modify storage rsa_lab:state input.text set value \"" + MESSAGE + "\"");
        command(server, "function rsa_lab:encrypt-text");
    }

    private void finish(Minecraft client, boolean passed, String message, Map<String, Object> details) {
        finished = true;
        client.execute(() -> {
            status(passed ? "passed" : "failed", Map.of("message", message, "details", details));
            if (Boolean.getBoolean("rsalab.smoke")) {
                client.gui.setScreen(new ChatScreen("", false));
                screenshotDelay = 20;
            }
        });
    }

    private static void status(String state, Map<String, Object> snapshot) {
        try {
            Files.writeString(Path.of("play-status.json"), new GsonBuilder().setPrettyPrinting().create().toJson(
                Map.of("status", state, "minecraft", "26.3", "world", WORLD, "snapshot", snapshot)));
        } catch (Exception error) { throw new RuntimeException(error); }
    }
}
