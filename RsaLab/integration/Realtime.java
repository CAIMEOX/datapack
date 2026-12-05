package rsalab.integration;

import java.math.BigInteger;
import java.util.Locale;
import java.util.concurrent.locks.LockSupport;
import net.minecraft.core.registries.Registries;
import net.minecraft.gametest.framework.*;
import net.minecraft.resources.*;

/** Leaves the generated scheduler intact and paces GameTest's otherwise unbounded
 * tick loop to 20 TPS. This measures elapsed job latency, not just callback CPU time. */
public final class Realtime {
    static long deadline;
    static int ticks;

    public static void main(String[] args) throws Exception {
        TestFunctionLoader.registerLoader(r -> r.accept(
            ResourceKey.create(Registries.TEST_FUNCTION, Identifier.parse("rsa_test:game")), Realtime::run));
        net.minecraft.gametest.Main.main(args);
    }

    static void waitJob(GameTestHelper t, String name, long start, BigInteger expected, Runnable done) {
        // Only the harness waits; datapack work is still dispatched by Minecraft's schedule.
        deadline += 50_000_000L;
        for (long left; (left = deadline - System.nanoTime()) > 0;) LockSupport.parkNanos(left);
        ticks++;
        if (Acceptance.vmStatus(t) == 1) {
            t.runAfterDelay(1, () -> waitJob(t, name, start, expected, done));
            return;
        }
        t.assertTrue(Acceptance.vmStatus(t) == 2 && Acceptance.output(t).getIntOr("status", 0) == 2,
            "scheduled job succeeds: " + name);
        if (expected != null) t.assertTrue(
            Acceptance.decode(Acceptance.output(t).getListOrEmpty("value")).equals(expected),
            "scheduled oracle: " + name);
        Acceptance.clean(t);
        System.out.printf(Locale.ROOT, "RSA_REALTIME stage=%s ticks=%d elapsedSeconds=%.3f%n",
            name, ticks, (System.nanoTime() - start) / 1e9);
        done.run();
    }

    static void job(GameTestHelper t, String name, BigInteger expected, Runnable done) {
        long start = System.nanoTime();
        deadline = start;
        ticks = 0;
        Acceptance.command(t, Acceptance.function(name));
        t.runAfterDelay(1, () -> waitJob(t, name, start, expected, done));
    }

    static void run(GameTestHelper t) {
        Benchmark.configureLimit(t);
        var n = BigInteger.ONE.shiftLeft(256).subtract(BigInteger.valueOf(189));
        var a = BigInteger.valueOf(12345);
        Benchmark.input(t, n, a, BigInteger.valueOf(17), BigInteger.valueOf(65537), 1, BigInteger.ZERO);
        job(t, "montgomery", a.multiply(BigInteger.valueOf(17)).multiply(Acceptance.B.pow(18).modInverse(n)).mod(n), () ->
        job(t, "prepare", Acceptance.B.pow(36).mod(n), () ->
        job(t, "public-power", a.modPow(BigInteger.valueOf(65537), n), () ->
        job(t, "keygen", null, () -> {
            var key = t.getLevel().getServer().getCommandStorage().get(Acceptance.STATE).getCompoundOrEmpty("key");
            var modulus = Acceptance.decode(key.getListOrEmpty("n"));
            var d = Acceptance.decode(key.getListOrEmpty("d"));
            var message = BigInteger.valueOf(123456789);
            var cipher = message.modPow(BigInteger.valueOf(65537), modulus);
            Acceptance.setMessage(t, message);
            job(t, "encrypt", cipher, () -> {
                Acceptance.setMessage(t, cipher);
                job(t, "decrypt", message, () -> {
                    t.assertTrue(cipher.modPow(d, modulus).equals(message), "scheduled roundtrip");
                    t.succeed();
                });
            });
        }))));
    }
}
