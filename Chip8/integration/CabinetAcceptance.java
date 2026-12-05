package chip8.integration;

import static chip8.integration.Acceptance.*;

import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Arrays;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.stream.Collectors;
import net.minecraft.core.BlockPos;
import net.minecraft.gametest.framework.GameTestHelper;
import net.minecraft.nbt.IntTag;
import net.minecraft.nbt.NbtOps;
import net.minecraft.network.chat.ClickEvent;
import net.minecraft.network.chat.ComponentSerialization;
import net.minecraft.network.chat.FontDescription;
import net.minecraft.network.chat.Style;
import net.minecraft.network.protocol.common.ClientboundShowDialogPacket;
import net.minecraft.network.protocol.game.ClientboundSystemChatPacket;
import net.minecraft.network.protocol.game.ServerboundInteractPacket;
import net.minecraft.resources.RegistryOps;
import net.minecraft.server.commands.data.EntityDataAccessor;
import net.minecraft.server.dialog.MultiActionDialog;
import net.minecraft.server.permissions.PermissionSet;
import net.minecraft.world.InteractionHand;
import net.minecraft.world.entity.Entity;
import net.minecraft.world.level.GameType;
import net.minecraft.world.level.gamerules.GameRules;
import net.minecraft.world.phys.Vec3;

final class CabinetAcceptance {
    private static final String MENU = "CHIP-8 Arcade";
    private static final int[] NO_ROW_UPDATES = new int[32];
    private static final int KEY_ENTRY = 0x3cc;
    private static final int KEY_SUCCESS = 0x3ec;

    private static MultiActionDialog dialog(GameTestHelper t, Player p, String title) {
        var views = p.packets().stream().filter(ClientboundShowDialogPacket.class::isInstance)
            .map(ClientboundShowDialogPacket.class::cast).toList();
        equal(t, views.size(), 1, title + " native dialog packets for " +
            p.entity().getGameProfile().name() + " at " + p.entity().position());
        var dialog = (MultiActionDialog) views.getFirst().dialog().value();
        equal(t, dialog.common().title().getString(), title, "native dialog title");
        equal(t, dialog.common().pause(), false, "cabinet dialog leaves the server clock running");
        return dialog;
    }

    private static MultiActionDialog open(GameTestHelper t, Player p) {
        p.packets();
        playerCommand(t, p, "function chip8:open");
        return dialog(t, p, MENU);
    }

    private static void click(GameTestHelper t, Player p, MultiActionDialog dialog, int code) {
        var command = dialog.actions().stream()
            .flatMap(button -> button.action().stream())
            .flatMap(action -> action.createAction(Map.of()).stream())
            .filter(ClickEvent.RunCommand.class::isInstance)
            .map(ClickEvent.RunCommand.class::cast)
            .map(ClickEvent.RunCommand::command)
            .filter(action -> action.equals("trigger chip.action set " + code))
            .findFirst().orElseThrow(() -> t.assertionException("Missing native menu action %s", code));
        boolean[] accepted = {false};
        command(t, p.entity().createCommandSourceStack().withPermission(PermissionSet.NO_PERMISSIONS)
            .withCallback((ok, result) -> accepted[0] = ok), command);
        t.assertTrue(accepted[0], "ordinary player can click " + command);
    }

    private static int choose(GameTestHelper t, Player p, int code) {
        click(t, p, open(t, p), code);
        return tick(t);
    }

    private static void notice(GameTestHelper t, Player p, String message) {
        t.assertTrue(p.packets().stream().filter(ClientboundSystemChatPacket.class::isInstance)
            .map(ClientboundSystemChatPacket.class::cast).anyMatch(packet -> packet.content().getString().contains(message)),
            "player receives status message " + message);
    }

    private static int paused(GameTestHelper t) {
        return word(state(t).getCompoundOrEmpty("cabinet"), "paused");
    }

    private static Entity single(GameTestHelper t, String tag) {
        var entities = tagged(t, tag);
        equal(t, entities.size(), 1, tag + " entity count");
        return entities.getFirst();
    }

    private static int score(GameTestHelper t, Entity entity, String objective) {
        var board = t.getLevel().getScoreboard();
        return board.getPlayerScoreInfo(entity, board.getObjective(objective)).value();
    }

    private static int[] emissions(GameTestHelper t) {
        var emissions = new int[32];
        Arrays.fill(emissions, -1);
        var rows = tagged(t, "chip8.row");
        equal(t, rows.size(), 32, "all world-space framebuffer rows");
        for (var entity : rows) {
            int row = score(t, entity, "chip.row");
            t.assertTrue(row >= 0 && row < 32 && emissions[row] < 0, "unique in-range display row");
            emissions[row] = score(t, entity, "chip.emit");
        }
        return emissions;
    }

    private static void assertEmissions(GameTestHelper t, int[] before, int[] expected) {
        var after = emissions(t);
        for (int row = 0; row < after.length; row++) {
            equal(t, after[row] - before[row], expected[row], "row " + row + " text publications");
        }
        equal(t, word(cpu(t), "dirtyCount"), 0, "native tick drains dirty rows");
    }

    private static void pixels(GameTestHelper t) {
        pixels(t, 0xb7f58b, 0x101910);
    }

    private static void pixels(GameTestHelper t, int foreground, int background) {
        var frame = bytes(cpu(t), "frame", 256);
        int total = 0;
        Vec3 origin = single(t, "chip8.cabinet").position();
        for (var entity : tagged(t, "chip8.row")) {
            int row = score(t, entity, "chip.row");
            t.assertTrue(entity.position().distanceTo(origin.add(0, 2.51 - 0.05 * row, 0)) < 1e-6,
                "row " + row + " display position and pitch");
            var data = new EntityDataAccessor(entity).getData();
            equal(t, data.getStringOr("billboard", ""), "fixed", "rows remain parallel to the cabinet");
            var scale = data.getCompoundOrEmpty("transformation").getListOrEmpty("scale");
            equal(t, scale.getFloat(0).orElseThrow(), 0.4f, "five-unit glyph advance gives a 0.05-block pitch");
            equal(t, scale.getFloat(1).orElseThrow(), 0.2f, "eight-unit glyph height fills the 0.05-block row pitch");
            var text = ComponentSerialization.CODEC.parse(
                RegistryOps.create(NbtOps.INSTANCE, t.getLevel().registryAccess()), data.get("text")).getOrThrow();
            int[] column = {0};
            text.visit((style, run) -> {
                if (!run.isEmpty()) {
                    var font = (FontDescription.Resource) style.getFont();
                    equal(t, font.id().toString(), "minecraft:uniform", "framebuffer font");
                }
                for (int i = 0; i < run.length(); i++) {
                    int x = column[0]++;
                    t.assertTrue(x < 64, "display row at most 64 pixels");
                    equal(t, run.charAt(i), '█', "display glyph");
                    boolean lit = (frame[row * 8 + x / 8] & (128 >> (x % 8))) != 0;
                    equal(t, style.getColor().getValue(), lit ? foreground : background,
                        "world pixel at " + x + ", " + row);
                }
                return Optional.empty();
            }, Style.EMPTY);
            equal(t, column[0], 64, "display row pixel count");
            total += column[0];
        }
        equal(t, total, 2048, "world pixels");
    }

    private static void placePlayer(Player p, Vec3 position) {
        p.entity().setPos(position);
    }

    private static void pong(GameTestHelper t, Player first, Player second, Player spectator) {
        choose(t, first, 10);
        equal(t, first.entity().getVehicle(), single(t, "chip8.seat1"), "seat 1 ownership");
        equal(t, first.entity().getYRot(), -167f, "seat 1 camera aims at the center");
        choose(t, second, 10);
        equal(t, second.entity().getVehicle(), null, "occupied seat cannot be taken");
        choose(t, spectator, 11);
        equal(t, spectator.entity().getVehicle(), null, "spectator cannot claim the open seat");
        choose(t, second, 11);
        equal(t, second.entity().getVehicle(), single(t, "chip8.seat2"), "seat 2 ownership");
        equal(t, second.entity().getYRot(), 167f, "seat 2 camera aims at the center");
        choose(t, spectator, 4);
        var boot = bytes(cpu(t), "ram", 4096);
        equal(t, (boot[0x200] & 255) * 256 + (boot[0x201] & 255), 0x22fc,
            "a spectator cannot replace the active cartridge");

        spectator.input(true, true, true, true, true);
        tick(t);
        keys(t, "unmounted spectator movement is ignored");
        first.input(true, false, false, false, false);
        second.input(false, true, false, false, false);
        tick(t);
        keys(t, "Pong 2 W for P1 and S for P2", 1, 13);
        tick(t);
        keys(t, "Pong 2 held keys persist without another packet", 1, 13);
        first.input(false, false, false, false, false);
        tick(t);
        keys(t, "Pong 2 P1 release leaves P2 intact", 13);
        first.input(false, true, false, false, false);
        second.input(true, false, false, false, false);
        tick(t);
        keys(t, "Pong 2 S for P1 and W for P2", 4, 12);

        choose(t, first, 14);
        notice(t, first, "CHIP-8 paused");
        equal(t, paused(t), 1, "pause menu action");
        keys(t, "pause clears both pads");
        var saved = cpu(t).copy();
        int[] before = emissions(t);
        int idle = tick(t);
        equal(t, cpu(t), saved, "paused CPU and timers remain unchanged");
        assertEmissions(t, before, NO_ROW_UPDATES);
        choose(t, first, 14);
        notice(t, first, "CHIP-8 resumed");
        equal(t, paused(t), 0, "resume menu action");
        t.assertFalse(cpu(t).equals(saved), "resuming runs the guest");
        System.out.printf("CHIP8_CABINET pong2_pads=independent spectator=isolated paused_idle_quota=%d%n", idle);
    }

    private static void reconnect(GameTestHelper t, Player second, Player guest) {
        var before = cpu(t).copy();
        var originalSeat = single(t, "chip8.seat2").getUUID();
        var profile = second.entity().getGameProfile();
        t.getLevel().getServer().getPlayerList().remove(second.entity());
        equal(t, tagged(t, "chip8.seat2").size(), 0, "vanilla logs out the sole rider and saves the carrier");
        tick(t);
        equal(t, paused(t), 1, "P2 disconnect pauses the current cartridge");
        keys(t, "P2 disconnect clears both pads");
        equal(t, word(cpu(t), "pc"), word(before, "pc"), "P2 disconnect preserves guest PC");
        equal(t, frameHash(t), sha256(bytes(before, "frame", 256)), "P2 disconnect preserves the frame");

        var replacement = single(t, "chip8.seat2");
        t.assertFalse(replacement.getUUID().equals(originalSeat), "replacement seat has a fresh native identity");
        guest.entity().setGameMode(GameType.ADVENTURE);
        guest.input(false, true, false, false, false);
        choose(t, guest, 11);
        equal(t, guest.entity().getVehicle(), replacement, "another player can occupy the replacement seat");
        equal(t, paused(t), 0, "claiming the replacement resumes Pong 2");
        keys(t, "the new occupant controls the Pong 2 pad", 4, 13);

        var returning = join(t, profile);
        var stale = returning.entity().getVehicle();
        t.assertTrue(stale != null, "native login restores the saved carrier");
        equal(t, stale.getUUID(), originalSeat, "returning player initially rides the original saved carrier");
        equal(t, tagged(t, "chip8.seat2").size(), 2, "saved carrier and occupied replacement coexist before cleanup");
        returning.input(true, false, false, false, false);
        tick(t);
        equal(t, returning.entity().getVehicle(), null, "native tick dismounts the stale carrier rider");
        equal(t, single(t, "chip8.seat2"), replacement, "native tick discards the stale seat");
        equal(t, guest.entity().getVehicle(), replacement, "current occupant keeps the replacement seat");
        equal(t, paused(t), 0, "stale carrier cleanup leaves the current game running");
        var boot = bytes(cpu(t), "ram", 4096);
        equal(t, (boot[0x200] & 255) * 256 + (boot[0x201] & 255), 0x22fc, "rejoin preserves the selected Pong 2 ROM");
        keys(t, "a returning rider cannot drive the occupied pad", 4, 13);

        choose(t, returning, 11);
        equal(t, returning.entity().getVehicle(), null, "occupied replacement stays unavailable to its original rider");
        equal(t, guest.entity().getVehicle(), replacement, "seat claim cannot evict the current occupant");
        choose(t, guest, 12);
        equal(t, guest.entity().getVehicle(), null, "guest leaves a vacancy");
        choose(t, returning, 11);
        equal(t, returning.entity().getVehicle(), replacement, "original rider can reclaim the later vacancy");
        guest.entity().setGameMode(GameType.SPECTATOR);
        System.out.println("CHIP8_REJOIN replacement=occupied stale_carrier=discarded vacancy=reclaimed");
    }

    private static int gameControls(GameTestHelper t, Player first) {
        first.input(false, false, true, false, true);
        int peak = choose(t, first, 3);
        keys(t, "Invaders A and space", 4, 5);
        tick(t);
        keys(t, "Invaders keeps A and space held", 4, 5);
        first.input(false, false, false, true, true);
        tick(t);
        keys(t, "Invaders release A, press D, hold space", 5, 6);
        first.input(false, false, false, true, false);
        tick(t);
        keys(t, "Invaders release space, hold D", 6);
        for (int i = 0; i < 100; i++) peak = Math.max(peak, tick(t));

        peak = Math.max(peak, choose(t, first, 4));
        first.input(false, true, true, false, true);
        tick(t);
        keys(t, "Tetris S, A and space", 4, 5, 7);
        first.input(false, false, false, true, false);
        tick(t);
        keys(t, "Tetris D", 6);
        for (int i = 0; i < 40; i++) peak = Math.max(peak, tick(t));

        first.input(false, false, false, false, false);
        tick(t);
        keys(t, "neutral movement packet releases every key");
        return peak;
    }

    private static int redraw(GameTestHelper t) {
        pixels(t);
        int[] before = emissions(t);
        byte[] expected = bytes(cpu(t), "frame", 256);
        expected[0] ^= (byte) 0x80;
        var next = cpu(t).copy();
        next.putInt("pc", 0xf00);
        next.putInt("idx", 0xefe);
        next.put("reg", words(new int[16]));
        var ram = next.getListOrEmpty("ram");
        ram.set(0xefe, IntTag.valueOf(0x80));
        ram.set(0xf00, IntTag.valueOf(0xd0));
        ram.set(0xf01, IntTag.valueOf(0x11));
        ram.set(0xf02, IntTag.valueOf(0x1f));
        ram.set(0xf03, IntTag.valueOf(0x02));
        replaceCpu(t, next);
        int dirtyTick = tick(t);
        equal(t, frameHash(t), sha256(expected), "one guest XOR draw changes one pixel");
        var delta = new int[32];
        delta[0] = 1;
        assertEmissions(t, before, delta);
        pixels(t);

        before = emissions(t);
        int steadyTick = tick(t);
        assertEmissions(t, before, NO_ROW_UPDATES);
        t.assertTrue(steadyTick < dirtyTick, "unchanged framebuffer uses less tick quota than one dirty row");
        System.out.printf("CHIP8_SCREEN pixels=2048 changed_rows=1 idle_rows=0 dirty_tick=%d idle_tick=%d%n",
            dirtyTick, steadyTick);
        return dirtyTick;
    }

    private static void untilPc(GameTestHelper t, int pc, String description) {
        for (int i = 0; i < 60 && word(cpu(t), "pc") != pc; i++) tick(t);
        equal(t, word(cpu(t), "pc"), pc, description);
    }

    private static void untilWaiting(GameTestHelper t, int register) {
        for (int i = 0; i < 400 && word(cpu(t), "waiting") != register; i++) tick(t);
        equal(t, word(cpu(t), "waiting"), register, "guest waits for a keypad press and release");
    }

    private static int register(GameTestHelper t, int index) {
        return cpu(t).getListOrEmpty("reg").getIntOr(index, -1);
    }

    private static void caveExplorer(GameTestHelper t, Player player) {
        choose(t, player, 51);
        choose(t, player, 10);
        player.input(true, true, true, true, true, true);
        tick(t);
        keys(t, "Cave Explorer maps walking, crates and room restart", 4, 5, 6, 7, 8, 9);
        player.input(false, false, false, false, false);
        untilWaiting(t, 0);
        pixels(t, 0xffcc00, 0x996600);

        player.input(true, false, false, false, false);
        tick(t);
        player.input(false, false, false, false, false);
        tick(t);
        untilWaiting(t, 2);
        equal(t, register(t, 11), 4, "Cave Explorer starts on overworld row 4");
        player.input(true, false, false, false, false);
        tick(t);
        player.input(false, false, false, false, false);
        tick(t);
        untilWaiting(t, 2);
        equal(t, register(t, 11), 3, "forward moves through the cave");
        pixels(t, 0xffcc00, 0x996600);
    }

    private static int litLamp(GameTestHelper t) {
        var frame = bytes(cpu(t), "frame", 256);
        int[] keypad = {1, 2, 3, 12, 4, 5, 6, 13, 7, 8, 9, 14, 10, 0, 11, 15};
        for (int cell = 0; cell < keypad.length; cell++) {
            int x = 16 + 8 * (cell % 4) + 3;
            int y = 8 * (cell / 4) + 3;
            if ((frame[y * 8 + x / 8] & (128 >> (x % 8))) != 0) return keypad[cell];
        }
        throw t.assertionException("Mini Lights Out starts with at least one lit lamp");
    }

    private static void miniLightsOut(GameTestHelper t, Player player) {
        choose(t, player, 52);
        choose(t, player, 15);
        var down = dialog(t, player, "Keypad | Key down");
        click(t, player, down, 21);
        tick(t);
        untilWaiting(t, 3);
        click(t, player, down, 49);
        tick(t);
        var up = dialog(t, player, "Keypad | Key up");
        click(t, player, up, 37);
        tick(t);

        int key = litLamp(t);
        String before = frameHash(t);
        click(t, player, up, 15);
        tick(t);
        down = dialog(t, player, "Keypad | Key down");
        click(t, player, down, 16 + key);
        tick(t);
        keys(t, "the hex panel holds a lit lamp's key", key);
        equal(t, frameHash(t), before, "the lamp waits for key release");
        click(t, player, down, 49);
        tick(t);
        up = dialog(t, player, "Keypad | Key up");
        click(t, player, up, 32 + key);
        tick(t);
        untilWaiting(t, 3);
        equal(t, register(t, 13), 1, "Mini Lights Out records one legal move");
        t.assertFalse(before.equals(frameHash(t)), "a legal move changes the lamp grid");
        pixels(t, 0xffcc00, 0x996600);
    }

    private static void addedCartridges(GameTestHelper t, Player player) {
        var names = open(t, player).actions().stream().map(action -> action.button().label().getString()).toList();
        t.assertTrue(names.containsAll(List.of("Cave Explorer", "Mini Lights Out", "Dino Run")),
            "all three built-in games are in the native cabinet menu");

        choose(t, player, 12);
        choose(t, player, 51);
        String blank = frameHash(t);
        var before = emissions(t);
        choose(t, player, 53);
        equal(t, paused(t), 1, "an unseated cabinet keeps the new game paused");
        equal(t, frameHash(t), blank, "paused cartridge selection leaves the framebuffer blank");
        var repaint = new int[32];
        Arrays.fill(repaint, 1);
        assertEmissions(t, before, repaint);
        pixels(t, 0x004020, 0xc7f0d8);

        caveExplorer(t, player);
        miniLightsOut(t, player);
        choose(t, player, 53);
        player.input(false, false, false, false, true);
        boolean jumped = false;
        for (int i = 0; i < 100 && !jumped; i++) {
            tick(t);
            jumped = register(t, 2) == 10 && register(t, 3) < 21
                && register(t, 9) > 0 && register(t, 4) > 0;
        }
        t.assertTrue(jumped, "the jump binding starts Dino Run and lifts the dinosaur off the ground");
        keys(t, "Dino Run maps jump to guest key 5", 5);
        player.input(false, false, false, false, false);
        tick(t);
        pixels(t, 0x004020, 0xc7f0d8);
        choose(t, player, 1);
        pixels(t);
        System.out.println("CHIP8_BUILTINS cave=walk lights=toggle dino=jump palette=all_pixels");
    }

    private static int officialScreen(GameTestHelper t, Player first, int menuCode, int lastPc, String sha) {
        int peak = choose(t, first, menuCode);
        for (int i = 0; i < 80 && word(cpu(t), "pc") != lastPc; i++) peak = Math.max(peak, tick(t));
        equal(t, word(cpu(t), "pc"), lastPc, "native diagnostic runs to its final self-loop");
        equal(t, frameHash(t), sha, "native diagnostic matches the official Timendus framebuffer");
        pixels(t);
        return peak;
    }

    private static MultiActionDialog selectKeypadMode(GameTestHelper t, Player player, int mode) {
        choose(t, player, 7);
        for (int i = 0; i < 12; i++) tick(t);
        choose(t, player, 15);
        var down = dialog(t, player, "Keypad | Key down");
        click(t, player, down, 16 + mode);
        tick(t);
        keys(t, "Keypad menu key is held", mode);
        tick(t);
        tick(t);
        click(t, player, down, 49);
        tick(t);
        var up = dialog(t, player, "Keypad | Key up");
        click(t, player, up, 32 + mode);
        tick(t);
        keys(t, "Keypad menu key releases");
        return up;
    }

    private static void keypadFrame(GameTestHelper t, String mode, String stage, JsonObject frames) {
        for (int i = 0; i < 20; i++) tick(t);
        equal(t, frameHash(t), frames.get(stage).getAsString(), "Keypad " + mode + " frame after " + stage);
        pixels(t);
    }

    private static void keypadScreen(GameTestHelper t, Player player, int code, String mode, JsonObject frames) {
        var up = selectKeypadMode(t, player, code);
        keypadFrame(t, mode, "released", frames);
        click(t, player, up, 15);
        tick(t);
        var down = dialog(t, player, "Keypad | Key down");
        click(t, player, down, 22);
        tick(t);
        click(t, player, down, 31);
        tick(t);
        keys(t, "both keypad buttons stay held", 6, 15);
        keypadFrame(t, mode, "bothHeld", frames);
        click(t, player, down, 49);
        tick(t);
        up = dialog(t, player, "Keypad | Key up");
        click(t, player, up, 38);
        tick(t);
        keys(t, "releasing 6 leaves F held", 15);
        keypadFrame(t, mode, "onlyFHeld", frames);
        click(t, player, up, 47);
        tick(t);
        keys(t, "releasing F clears the keypad");
        keypadFrame(t, mode, "released", frames);
        System.out.printf("CHIP8_KEYPAD %s frames=initial,6_and_F,F,released%n", mode);
    }

    private static void keypad(GameTestHelper t, Player first) {
        JsonObject oracle;
        try {
            oracle = JsonParser.parseString(Files.readString(Path.of(System.getProperty("chip8.keypadOracle"))))
                .getAsJsonObject();
        } catch (IOException error) {
            throw new IllegalStateException("Reading the pinned Octo keypad frames", error);
        }
        keypadScreen(t, first, 1, "Ex9E", oracle.getAsJsonObject("down"));
        keypadScreen(t, first, 2, "ExA1", oracle.getAsJsonObject("up"));

        var up = selectKeypadMode(t, first, 3);
        untilPc(t, KEY_ENTRY, "Timendus Keypad enters the GETKEY test");
        tick(t);
        tick(t);
        equal(t, word(cpu(t), "dt"), 0, "Timendus delay timer elapses during Fx0A");
        click(t, first, up, 15);
        tick(t);
        var down = dialog(t, first, "Keypad | Key down");
        click(t, first, down, 26);
        tick(t);
        tick(t);
        keys(t, "Keypad A stays down across ticks", 10);
        equal(t, word(cpu(t), "pc"), KEY_ENTRY, "Timendus GETKEY blocks through a held tap");
        equal(t, word(cpu(t), "waitKey"), 10, "Timendus captures key A");
        click(t, first, down, 49);
        tick(t);
        up = dialog(t, first, "Keypad | Key up");
        click(t, first, up, 42);
        tick(t);
        untilPc(t, KEY_SUCCESS, "Timendus GETKEY reaches its all-good screen");
        pixels(t);
        System.out.printf("CHIP8_KEYPAD success_pc=0x%x displayed_sha256=%s%n", KEY_SUCCESS, frameHash(t));
    }

    private static void fault(GameTestHelper t, Player first) {
        choose(t, first, 1);
        first.packets();
        var next = cpu(t).copy();
        var ram = next.getListOrEmpty("ram");
        ram.set(0xf00, IntTag.valueOf(0xff));
        ram.set(0xf01, IntTag.valueOf(0xff));
        next.putInt("pc", 0xf00);
        replaceCpu(t, next);
        tick(t);
        equal(t, word(cpu(t), "fault"), 2, "illegal opcode is a guest fault");
        equal(t, paused(t), 1, "cabinet stops on a guest fault");
        notice(t, first, "CHIP-8 stopped on a guest fault");
        var stopped = cpu(t).copy();
        tick(t);
        equal(t, cpu(t), stopped, "normal ticks retain the fault state");
        t.assertFalse(first.packets().stream().filter(ClientboundSystemChatPacket.class::isInstance)
            .map(ClientboundSystemChatPacket.class::cast).anyMatch(packet -> packet.content().getString().contains("guest fault")),
            "guest fault notice is emitted once");
        choose(t, first, 13);
        equal(t, word(cpu(t), "fault"), 0, "reset clears the visible fault");
        equal(t, paused(t), 0, "reset resumes the seated player");
    }

    private static void reload(GameTestHelper t, Player first) {
        var server = t.getLevel().getServer();
        var stable = cpu(t).copy();
        int pc = 0xf00;
        stable.putInt("pc", pc);
        var ram = stable.getListOrEmpty("ram");
        ram.set(pc, IntTag.valueOf(0x1f));
        ram.set(pc + 1, IntTag.valueOf(0));
        replaceCpu(t, stable);
        first.input(true, false, false, false, false);
        tick(t);
        keys(t, "player holds a pad key before reload", 1);
        var view = frameHash(t);
        var rows = tagged(t, "chip8.row");
        var rowIds = rows.stream().map(Entity::getUUID).collect(Collectors.toSet());
        var future = server.reloadResources(server.getPackRepository().getSelectedIds());
        t.startSequence().thenWaitUntil(() -> {
            t.assertTrue(future.isDone() && paused(t) == 1, "native reload must run the load tag and pause");
            future.join();
        }).thenExecute(() -> {
            equal(t, first.entity().getVehicle(), null, "reload dismounts the physical player");
            keys(t, "reload forgets the held input");
            equal(t, word(cpu(t), "pc"), pc, "reload preserves guest PC");
            equal(t, frameHash(t), view, "reload preserves the displayed frame");
            equal(t, tagged(t, "chip8.row").stream().map(Entity::getUUID).collect(Collectors.toSet()),
                rowIds, "intact rows survive reload");
            rows.getFirst().discard();
            equal(t, tagged(t, "chip8.row").size(), 31, "one display row was lost");
            playerCommand(t, first, "function chip8:repair");
            equal(t, word(cpu(t), "pc"), pc, "repair preserves guest PC");
            equal(t, frameHash(t), view, "repair preserves guest frame");
            pixels(t);
            var marker = single(t, "chip8.cabinet");
            var original = marker.position();
            marker.discard();
            playerCommand(t, first, "function chip8:repair");
            equal(t, single(t, "chip8.cabinet").position(), original, "repair restores the persisted anchor");
            equal(t, frameHash(t), view, "anchor repair preserves guest frame");
            pixels(t);
            playerCommand(t, first, "function chip8:remove");
            equal(t, tagged(t, "chip8.part").size(), 0, "remove clears the entire cabinet");
            playerCommand(t, first, "function chip8:place");
            single(t, "chip8.cabinet");
            single(t, "chip8.control");
            equal(t, paused(t), 1, "replacement cabinet starts paused");
            equal(t, word(cpu(t), "pc"), 0x200, "replacement cabinet starts from a reset cartridge");
            pixels(t);
            System.out.println("CHIP8_LIFECYCLE disconnect=paused reload=preserved removed_cabinet=rebuilt");
        }).thenSucceed();
    }

    static void run(GameTestHelper t) {
        var first = join(t, "ChipPlayerOne");
        var second = join(t, "ChipPlayerTwo");
        var spectator = join(t, "ChipSpectator");
        spectator.entity().setGameMode(GameType.SPECTATOR);
        var room = t.absolutePos(new BlockPos(0, 1, 0));
        // The runner randomizes the room origin. Keep the whole cabinet in its loaded chunk.
        var anchor = new Vec3((room.getX() & ~15) + 8.5, room.getY(), (room.getZ() & ~15) + 8.5);
        placePlayer(first, anchor);
        placePlayer(second, anchor.add(1, 0, 1));
        placePlayer(spectator, anchor.add(-1, 0, 1));
        first.packets();
        playerCommand(t, first, "function chip8:place");
        dialog(t, first, MENU);
        var interaction = single(t, "chip8.control");
        t.assertTrue(single(t, "chip8.seat1").position().distanceTo(anchor.add(-0.61, 0.70, 2.6)) < 1e-6,
            "seat 1 placement is raised beside the screen center");
        t.assertTrue(single(t, "chip8.seat2").position().distanceTo(anchor.add(0.61, 0.70, 2.6)) < 1e-6,
            "seat 2 placement is raised beside the screen center");
        placePlayer(first, anchor.add(0, 0, 1));
        first.entity().connection.handleInteract(new ServerboundInteractPacket(
            interaction.getId(), InteractionHand.MAIN_HAND, new Vec3(0, 0.5, 0), false));

        // This wait is driven by normal server ticks, including advancement consumption.
        t.runAfterDelay(2, () -> {
            var panel = dialog(t, first, MENU);
            click(t, first, panel, 2);
            t.runAfterDelay(2, () -> {
                equal(t, paused(t), 1, "Pong 2 waits for a seated player");
                equal(t, word(cpu(t), "pc"), 0x200, "menu-selected game starts unexecuted");
                var boot = bytes(cpu(t), "ram", 4096);
                equal(t, (boot[0x200] & 255) * 256 + (boot[0x201] & 255), 0x22fc, "the Pong 2 selection loads its ROM");
                pixels(t);
                pong(t, first, second, spectator);
                reconnect(t, second, spectator);
                int peak = Math.max(gameControls(t, first), redraw(t));
                peak = Math.max(peak, officialScreen(t, first, 5, 0x49c,
                    CORAX_FRAME));
                peak = Math.max(peak, officialScreen(t, first, 6, 0x542,
                    FLAGS_FRAME));
                int limit = t.getLevel().getServer().getGameRules().get(GameRules.MAX_COMMAND_SEQUENCE_LENGTH);
                t.assertTrue(peak > 0 && peak < limit, "shipping tick remains within native quota");
                System.out.printf("CHIP8_TICK measured_peak=%d native_limit=%d%n", peak, limit);
                keypad(t, first);
                addedCartridges(t, first);
                fault(t, first);
                reload(t, first);
            });
        });
    }
}
