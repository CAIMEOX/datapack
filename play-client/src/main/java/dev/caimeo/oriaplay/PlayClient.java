package dev.caimeo.oriaplay;

import com.google.gson.Gson;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.file.Files;
import java.util.List;
import java.util.concurrent.CompletableFuture;
import net.fabricmc.api.ClientModInitializer;
import net.fabricmc.fabric.api.client.event.lifecycle.v1.ClientTickEvents;
import net.minecraft.client.Minecraft;
import net.minecraft.client.gui.screens.TitleScreen;
import net.minecraft.core.registries.Registries;
import net.minecraft.network.chat.ClickEvent;
import net.minecraft.network.chat.Component;
import net.minecraft.server.permissions.Permissions;
import net.minecraft.world.Difficulty;
import net.minecraft.world.level.DataPackConfig;
import net.minecraft.world.level.GameType;
import net.minecraft.world.level.LevelSettings;
import net.minecraft.world.level.WorldDataConfiguration;
import net.minecraft.world.level.levelgen.WorldOptions;
import net.minecraft.world.level.levelgen.presets.WorldPresets;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/** Creates the temporary vanilla world and verifies that the staged packs are active. */
public final class PlayClient implements ClientModInitializer {
    private static final Logger LOG = LoggerFactory.getLogger("Oria Play");
    private static final String WORLD = "world";
    private static final String DATA_PACK = "file/example.zip";

    private record Session(String title, List<String> resourcePacks, String startCommand, boolean smoke) {}
    private record WorldStatus(boolean flat, boolean cheats, List<String> datapacks) {}

    private Session session;
    private boolean requested;
    private boolean ready;
    private CompletableFuture<WorldStatus> check;
    private int ticks;

    @Override
    public void onInitializeClient() {
        var directory = Minecraft.getInstance().gameDirectory.toPath();
        try (var reader = Files.newBufferedReader(directory.resolve("session.json"))) {
            session = new Gson().fromJson(reader, Session.class);
        } catch (IOException e) {
            throw new UncheckedIOException("Reading the Oria Play session", e);
        }
        ClientTickEvents.END_CLIENT_TICK.register(this::tick);
    }

    private void open(Minecraft client) {
        var data = new WorldDataConfiguration(
            new DataPackConfig(List.of("vanilla", DATA_PACK), List.of()),
            WorldDataConfiguration.DEFAULT.enabledFeatures());
        var settings = new LevelSettings(session.title(), GameType.CREATIVE,
            new LevelSettings.DifficultySettings(Difficulty.PEACEFUL, false, false), true, data);
        client.createWorldOpenFlows().createFreshLevel(WORLD, settings, new WorldOptions(42L, false, false),
            registries -> registries.lookupOrThrow(Registries.WORLD_PRESET)
                .getOrThrow(WorldPresets.FLAT).value().createWorldDimensions(), new TitleScreen());
    }

    private void tick(Minecraft client) {
        if (!requested && client.gui.screen() instanceof TitleScreen && client.gui.overlay() == null) {
            requested = true;
            open(client);
        }
        if (ready) return;
        if (session.smoke() && ++ticks > 2400) {
            throw new IllegalStateException("Minecraft did not enter the temporary world.");
        }
        if (check != null) {
            if (!check.isDone()) return;
            var status = check.join();
            check = null;
            if (status != null) {
                finishOpening(client, status);
                ready = true;
            }
            return;
        }
        var server = client.getSingleplayerServer();
        if (server == null || client.player == null || client.gui.screen() != null) return;
        var playerId = client.player.getUUID();
        check = server.submit(() -> {
            var player = server.getPlayerList().getPlayer(playerId);
            if (player == null) return null;
            boolean flat = server.getWorldData().isFlatWorld();
            boolean cheats = server.getWorldData().getLevelSettings().allowCommands()
                && player.permissions().hasPermission(Permissions.COMMANDS_GAMEMASTER);
            return new WorldStatus(flat, cheats, List.copyOf(server.getPackRepository().getSelectedIds()));
        });
    }

    private void finishOpening(Minecraft client, WorldStatus status) {
        var resources = client.getResourcePackRepository().getSelectedIds();
        if (!status.flat() || !status.cheats() || !status.datapacks().contains(DATA_PACK)
            || !resources.containsAll(session.resourcePacks())) {
            throw new IllegalStateException("Expected a flat world with cheats and all staged packs. "
                + status + ", resourcepacks=" + resources);
        }
        LOG.info("Temporary superflat world ready. Cheats enabled. Datapacks {}. Resource packs {}.",
            status.datapacks(), resources);
        if (session.startCommand() != null) {
            String command = session.startCommand();
            client.player.sendSystemMessage(Component.literal("To start, run " + command)
                .withStyle(style -> style.withClickEvent(new ClickEvent.SuggestCommand(command))));
        }
        if (session.smoke()) {
            try {
                Files.writeString(client.gameDirectory.toPath().resolve("ready"),
                    "Verified superflat with cheats. Datapacks " + status.datapacks() + ". Resource packs " + resources + ".\n");
            } catch (IOException e) {
                throw new UncheckedIOException("Recording the Oria Play smoke result", e);
            }
            client.stop();
        }
    }
}
