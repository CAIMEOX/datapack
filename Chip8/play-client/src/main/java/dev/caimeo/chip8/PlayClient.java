package dev.caimeo.chip8;

import com.google.gson.Gson;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;
import javax.imageio.ImageIO;
import net.fabricmc.api.ClientModInitializer;
import net.fabricmc.fabric.api.client.event.lifecycle.v1.ClientTickEvents;
import net.minecraft.client.Minecraft;
import net.minecraft.client.Screenshot;
import net.minecraft.client.gui.screens.TitleScreen;
import net.minecraft.nbt.CompoundTag;
import net.minecraft.resources.Identifier;
import net.minecraft.server.MinecraftServer;
import net.minecraft.server.level.ServerPlayer;
import net.minecraft.world.Difficulty;
import net.minecraft.world.level.DataPackConfig;
import net.minecraft.world.level.GameType;
import net.minecraft.world.level.LevelSettings;
import net.minecraft.world.level.WorldDataConfiguration;
import net.minecraft.world.level.levelgen.Heightmap;
import net.minecraft.world.level.levelgen.WorldOptions;
import net.minecraft.world.level.levelgen.presets.WorldPresets;

/** Boots an isolated development world. All game logic, input, and rendering belong to the datapack. */
public final class PlayClient implements ClientModInitializer {
    private static final String WORLD = "CHIP-8 Arcade";
    private static final boolean SMOKE = Boolean.getBoolean("chip8.smoke");
    private static final Identifier STATE = Identifier.parse("chip8:state");
    private enum Stage { ARRIVE, PLACE, MENU, SIT, INVADERS, PONG, SECOND_SEAT, FINISHED }
    private Stage stage = Stage.ARRIVE;
    private boolean opened;
    private int age, stageTicks, captures;
    private volatile boolean leftAndFire, fireOnly, pongUp, secondSeat;

    @Override
    public void onInitializeClient() {
        ClientTickEvents.END_CLIENT_TICK.register(this::tick);
    }

    private void openWorld(Minecraft c) {
        opened = true;
        var flows = c.createWorldOpenFlows();
        if (Files.exists(Path.of("saves", WORLD, "level.dat"))) {
            flows.openWorld(WORLD, () -> c.gui.setScreen(new TitleScreen()));
            return;
        }
        var data = new WorldDataConfiguration(
            new DataPackConfig(List.of("vanilla", "file/chip8.zip"), List.of()),
            WorldDataConfiguration.DEFAULT.enabledFeatures());
        var settings = new LevelSettings(WORLD, GameType.ADVENTURE,
            new LevelSettings.DifficultySettings(Difficulty.PEACEFUL, false, false), true, data);
        flows.createFreshLevel(WORLD, settings, new WorldOptions(42, false, false),
            r -> r.lookupOrThrow(net.minecraft.core.registries.Registries.WORLD_PRESET).getOrThrow(WorldPresets.FLAT).value().createWorldDimensions(),
            new TitleScreen());
    }

    private void next(Stage target) {
        stage = target;
        stageTicks = 0;
    }

    private static void command(MinecraftServer server, String text) {
        server.getCommands().performPrefixedCommand(server.createCommandSourceStack().withSuppressedOutput(), text);
    }

    private static CompoundTag cabinet(MinecraftServer server) {
        return server.getCommandStorage().get(STATE).getCompoundOrEmpty("cabinet");
    }

    private void stagePlayer(Minecraft c, MinecraftServer server) {
        var id = c.player.getUUID();
        server.execute(() -> {
            var player = server.getPlayerList().getPlayer(id);
            if (player == null || cabinet(server).getIntOr("placed", 0) != 0) return;
            int surface = server.overworld().getHeight(Heightmap.Types.WORLD_SURFACE, 8, 8);
            command(server, "tp " + id + " 8.5 " + surface + " 8.5 180 0");
            command(server, "fill 2 " + (surface - 1) + " 4 14 " + (surface - 1)
                + " 15 minecraft:polished_deepslate strict");
            command(server, "weather clear");
            command(server, "time set noon");
            if (SMOKE) command(server, "gamerule minecraft:send_command_feedback false");
        });
    }

    private void enterCabinet(Minecraft c, MinecraftServer server) {
        var id = c.player.getUUID();
        server.execute(() -> {
            var player = server.getPlayerList().getPlayer(id);
            if (player == null) return;
            var self = server.createCommandSourceStack().withEntity(player).withLevel(player.level()).withPosition(player.position());
            if (cabinet(server).getIntOr("placed", 0) == 0) {
                server.getCommands().performPrefixedCommand(self, "function chip8:place");
                command(server, "tp " + id + " 8.5 " + player.getY() + " 11.5 180 -2");
            } else {
                server.getCommands().performPrefixedCommand(self, "function chip8:open");
            }
        });
    }

    private static void button(Minecraft c, int code) {
        c.player.connection.sendCommand("trigger chip.action set " + code);
    }

    private void observe(Minecraft c, MinecraftServer server, Stage game) {
        var id = c.player.getUUID();
        server.execute(() -> {
            ServerPlayer player = server.getPlayerList().getPlayer(id);
            if (player == null || player.getVehicle() == null) return;
            var cpu = server.getCommandStorage().get(STATE).getCompoundOrEmpty("cpu");
            if (cpu.getIntOr("fault", -1) != 0) return;
            var keys = cpu.getListOrEmpty("keys");
            var input = player.getLastClientInput();
            if (game == Stage.INVADERS && input.jump() && keys.getIntOr(5, 0) == 1) {
                if (input.left() && keys.getIntOr(4, 0) == 1) leftAndFire = true;
                if (!input.left() && keys.getIntOr(4, 1) == 0) fireOnly = true;
            }
            if (game == Stage.PONG && input.forward() && keys.getIntOr(1, 0) == 1) pongUp = true;
            if (game == Stage.SECOND_SEAT && player.getVehicle().entityTags().contains("chip8.seat2"))
                secondSeat = true;
        });
    }

    private void photograph(Minecraft c, String file) {
        Screenshot.grab(c.gameDirectory, file, c.gameRenderer.mainRenderTarget(), 1,
            message -> c.execute(() -> captures++));
    }

    /** Measure the default font on the real screen. The unlit cells have a distinct dark green ink.
     * Pong's lit border can exclude its first and last rows from this bounding box. */
    private static double screenAspect(String file) throws IOException {
        Path path = Path.of("screenshots", file);
        if (!Files.exists(path)) return 0;
        var image = ImageIO.read(path.toFile());
        int w = image.getWidth(), h = image.getHeight();
        int[] columns = new int[w], pixels = new int[w];
        int top = h, bottom = -1;
        for (int y = 0; y < h; y++) {
            image.getRGB(0, y, w, 1, pixels, 0, w);
            int count = 0;
            for (int x = 0; x < w; x++) {
                int color = pixels[x];
                int r = (color >> 16) & 255, g = (color >> 8) & 255, b = color & 255;
                if (Math.abs(r - 16) <= 3 && Math.abs(g - 25) <= 3 && Math.abs(b - 16) <= 3) {
                    columns[x]++;
                    count++;
                }
            }
            if (count > w / 8) { top = Math.min(top, y); bottom = y; }
        }
        int left = w, right = -1;
        for (int x = 0; x < w; x++) {
            if (columns[x] > h / 20) { left = Math.min(left, x); right = x; }
        }
        return right < left || bottom < top ? 0 : (right - left + 1.0) / (bottom - top + 1);
    }

    private void finish(Minecraft c) {
        try {
            double p1 = screenAspect("pong-seat1.png"), p2 = screenAspect("pong-seat2.png");
            boolean passed = leftAndFire && fireOnly && pongUp && secondSeat && captures == 4
                && p1 >= 1.65 && p1 <= 2.4 && p2 >= 1.65 && p2 <= 2.4;
            Files.writeString(Path.of("smoke.json"), new Gson().toJson(Map.of(
                "status", passed ? "passed" : "failed", "leftAndFire", leftAndFire,
                "fireOnly", fireOnly, "pongUp", pongUp, "secondSeat", secondSeat,
                "captures", captures, "stage", stage.toString(), "screenAspect", List.of(p1, p2))));
        } catch (Exception e) { throw new IllegalStateException(e); }
        next(Stage.FINISHED);
        c.stop();
    }

    private void tick(Minecraft c) {
        if (!opened && c.gui.screen() instanceof TitleScreen && c.gui.overlay() == null) openWorld(c);
        var server = c.getSingleplayerServer();
        if (server == null || c.player == null || !WORLD.equals(server.getWorldData().getLevelName())) return;
        if (stage == Stage.FINISHED) return;
        if (SMOKE && ++age > 1000) { finish(c); return; }
        stageTicks++;
        switch (stage) {
            case ARRIVE -> {
                if (stageTicks < 25 || c.gui.screen() != null || c.gui.overlay() != null) return;
                c.options.pauseOnLostFocus = false;
                c.getWindow().setTitle("Oria CHIP-8 Arcade");
                stagePlayer(c, server);
                next(Stage.PLACE);
            }
            case PLACE -> {
                if (stageTicks < 25) return;
                enterCabinet(c, server);
                next(SMOKE ? Stage.MENU : Stage.FINISHED);
            }
            case MENU -> {
                if (stageTicks < 15 || c.gui.screen() == null ||
                    !c.gui.screen().getTitle().getString().contains("CHIP-8")) return;
                photograph(c, "cabinet-menu.png");
                button(c, 3);
                next(Stage.SIT);
            }
            case SIT -> {
                if (stageTicks == 10) button(c, 10);
                if (c.player.isPassenger() && c.gui.screen() == null) next(Stage.INVADERS);
            }
            case INVADERS -> {
                c.options.keyJump.setDown(stageTicks >= 25 && stageTicks < 120);
                c.options.keyLeft.setDown(stageTicks >= 45 && stageTicks < 70);
                if (stageTicks % 5 == 0) observe(c, server, stage);
                if (stageTicks == 145) photograph(c, "space-invaders.png");
                if (stageTicks >= 156) { button(c, 2); next(Stage.PONG); }
            }
            case PONG -> {
                c.options.keyUp.setDown(stageTicks >= 25 && stageTicks < 45);
                if (stageTicks % 5 == 0) observe(c, server, stage);
                if (stageTicks == 75) photograph(c, "pong-seat1.png");
                if (stageTicks == 87) button(c, 12);
                if (stageTicks > 87 && !c.player.isPassenger()) next(Stage.SECOND_SEAT);
            }
            case SECOND_SEAT -> {
                if (stageTicks == 10) button(c, 11);
                if (stageTicks % 5 == 0) observe(c, server, stage);
                if (stageTicks == 45) photograph(c, "pong-seat2.png");
                if (stageTicks > 50 && captures == 4) finish(c);
            }
            case FINISHED -> { }
        }
    }
}
