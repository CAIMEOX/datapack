package rsalab.integration;

import java.math.BigInteger;
import java.nio.charset.StandardCharsets;
import java.util.*;
import net.minecraft.gametest.framework.GameTestHelper;
import net.minecraft.nbt.*;
import static rsalab.integration.Acceptance.*;

/** Exercise the public text mailboxes on the native server against the RSA byte specification. */
final class TextAcceptance {
    private static final BigInteger E = BigInteger.valueOf(65537);

    static CompoundTag ciphertext(String text, BigInteger n) {
        byte[] bytes = text.getBytes(StandardCharsets.US_ASCII);
        var blocks = new ListTag();
        for (int i = 0; i < bytes.length; i += 31) {
            var m = new BigInteger(1, bytes, i, Math.min(31, bytes.length - i));
            blocks.add(encode(m.modPow(E, n)));
        }
        var result = new CompoundTag();
        result.putInt("length", bytes.length);
        result.put("blocks", blocks);
        return result;
    }

    static void text(GameTestHelper t, String value) {
        command(t, "data modify storage " + STATE + " input.text set value " + StringTag.valueOf(value));
    }

    static void copyCipher(GameTestHelper t) {
        command(t, "data modify storage " + STATE + " input.ciphertext set from storage " + STATE + " output.ciphertext");
    }

    static void run(GameTestHelper t, BigInteger n, Runnable done) {
        StringBuilder ascii = new StringBuilder();
        for (int c = 0; c < 128; ++c) ascii.append((char)c);
        var cases = new ArrayDeque<>(List.of("HELLO", "", "\0", "\0" + "A".repeat(29) + "\0",
            "a".repeat(31) + "\0", ascii.toString().repeat(2) + "$(input)"));
        roundtrip(t, n, cases, () -> guards(t, n, done));
    }

    private static void roundtrip(GameTestHelper t, BigInteger n, Queue<String> cases, Runnable done) {
        if (cases.isEmpty()) { done.run(); return; }
        var value = cases.remove();
        text(t, value);
        command(t, function("encrypt-text"));
        t.assertTrue(vmStatus(t) == 1, "text encryption starts");
        waitJob(t, () -> {
            t.assertTrue(output(t).getCompoundOrEmpty("ciphertext").equals(ciphertext(value, n)),
                "every ciphertext block matches BigInteger for length " + value.length());
            copyCipher(t);
            command(t, function("decrypt-text"));
            waitJob(t, () -> {
                t.assertTrue(output(t).getString("text").filter(value::equals).isPresent(),
                    "decryption returns the exact StringTag for length " + value.length());
                roundtrip(t, n, cases, done);
            });
        });
    }

    private record Invalid(String entry, String assignment) {}

    private static void guards(GameTestHelper t, BigInteger n, Runnable done) {
        var cases = new ArrayDeque<>(List.of(
            new Invalid("encrypt-text", "input.text set value " + StringTag.valueOf("A".repeat(31) + "中")),
            new Invalid("encrypt-text", "input.text set value 42"),
            new Invalid("encrypt-text", "input set value {}"),
            new Invalid("encrypt-text", "input.text set value []"),
            new Invalid("encrypt-text", "input.text set value {}"),
            new Invalid("encrypt-text", "input.text set value " + StringTag.valueOf("X".repeat(4097))),
            new Invalid("decrypt-text", "input.ciphertext set value {length:0,blocks:0}"),
            new Invalid("decrypt-text", "input.ciphertext set value {length:0.0d,blocks:[]}"),
            new Invalid("decrypt-text", "input.ciphertext set value {length:1,blocks:[]}"),
            new Invalid("decrypt-text", "input.ciphertext set value {length:1,blocks:[[0b," + "0,".repeat(16) + "0]]}"),
            new Invalid("decrypt-text", "input.ciphertext set value {length:1,blocks:[" + encode(n) + "]}"),
            new Invalid("decrypt-text", "input.ciphertext set value {length:1,blocks:[" + encode(BigInteger.valueOf(128).modPow(E,n)) + "]}"),
            new Invalid("decrypt-text", "input.ciphertext set value {length:1,blocks:[" + encode(BigInteger.valueOf(256).modPow(E,n)) + "]}")));
        var old = output(t).copy();
        reject(t, cases, old, done);
    }

    private static void reject(GameTestHelper t, Queue<Invalid> cases, CompoundTag old, Runnable done) {
        if (cases.isEmpty()) {
            System.out.println("RSA_TEXT ASCII 0..127, leading NULs, 0/1/5/31/32/264 bytes, framing and failure publication passed");
            done.run(); return;
        }
        var v = cases.remove();
        command(t, "data modify storage " + STATE + " " + v.assignment);
        command(t, function(v.entry));
        terminal(t, () -> {
            var out = output(t);
            t.assertTrue(out.getIntOr("status",0) == 3, "reject malformed " + v.assignment.substring(0,Math.min(60,v.assignment.length())));
            t.assertTrue(old.get("ciphertext").equals(out.get("ciphertext")) && old.get("text").equals(out.get("text")),
                "failed job preserves both publications");
            reject(t, cases, old, done);
        });
    }
}
