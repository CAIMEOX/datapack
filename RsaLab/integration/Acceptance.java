package rsalab.integration;

import java.math.BigInteger;
import java.util.*;
import net.minecraft.core.registries.Registries;
import net.minecraft.gametest.framework.*;
import net.minecraft.nbt.*;
import net.minecraft.resources.*;
import net.minecraft.world.scores.ScoreHolder;

/** Final datapacks are compared with java.math.BigInteger on the pinned native server. */
public final class Acceptance {
    static final BigInteger B = BigInteger.valueOf(32768);
    static final String NAMESPACE = System.getenv().getOrDefault("RSA_TEST_NAMESPACE", "rsa_lab");
    static final Identifier STATE = Identifier.fromNamespaceAndPath(NAMESPACE, "state");
    static final String OBJECTIVE = NAMESPACE + ".oria";
    static String function(String path) { return "function " + NAMESPACE + ":" + path; }
    record Vector(String entry, BigInteger n, BigInteger a, BigInteger b, BigInteger e, BigInteger expected) {}
    static final Queue<Vector> vectors = new ArrayDeque<>();
    static int checked;
    static BigInteger encrypted;
    static BigInteger message;
    public static void main(String[] args) throws Exception {
        TestFunctionLoader.registerLoader(r -> r.accept(
            ResourceKey.create(Registries.TEST_FUNCTION, Identifier.parse("rsa_test:game")), Acceptance::run));
        net.minecraft.gametest.Main.main(args);
    }
    static ListTag encode(BigInteger n) {
        var out = new ListTag();
        for (int i=0;i<18;i++) { out.add(IntTag.valueOf(n.mod(B).intValue())); n=n.divide(B); }
        if (n.signum()!=0) throw new IllegalArgumentException("overflow");
        return out;
    }
    static BigInteger decode(ListTag xs) {
        var out = BigInteger.ZERO;
        for(int i=xs.size()-1;i>=0;i--) out=out.multiply(B).add(BigInteger.valueOf(xs.getIntOr(i,-1)));
        return out;
    }
    static void command(GameTestHelper t,String text) {
        var s=t.getLevel().getServer();
        s.getCommands().performPrefixedCommand(s.createCommandSourceStack().withSuppressedOutput(),text);
    }
    static CompoundTag output(GameTestHelper t) {
        return t.getLevel().getServer().getCommandStorage().get(STATE).getCompoundOrEmpty("output");
    }
    static void waitFor(GameTestHelper t, BigInteger expected) {
        int vm=vmStatus(t);
        if(vm==1) { t.runAfterDelay(1,()->waitFor(t,expected)); return; }
        t.assertTrue(vm==2,"task runtime finishes normally, status="+vm);
        int status=output(t).getIntOr("status",0);
        if(status==1||status==0) { t.runAfterDelay(1,()->waitFor(t,expected)); return; }
        t.assertTrue(status==2,"Montgomery task completes, status="+status);
        t.assertTrue(decode(output(t).getListOrEmpty("value")).equals(expected),"native Montgomery result matches BigInteger");
        checked++;
        next(t);
    }
    static void next(GameTestHelper t) {
        if(vectors.isEmpty()) {
            System.out.println("RSA_ARITH " + checked + " Montgomery/modpow vectors passed");
            keygen(t); return;
        }
        var v=vectors.remove();
        var root=t.getLevel().getServer().getCommandStorage().get(STATE).copy();
        var input=root.getCompoundOrEmpty("input");
        input.put("modulus",encode(v.n));input.put("left",encode(v.a));input.put("right",encode(v.b));
        input.put("exponent",encode(v.e));
        root.put("input",input);t.getLevel().getServer().getCommandStorage().set(STATE,root);
        command(t,function(v.entry));
        t.runAfterDelay(1,()->waitFor(t,v.expected));
    }
    static void waitJob(GameTestHelper t, Runnable finished) {
        int vm=vmStatus(t);
        if(vm==1) { t.runAfterDelay(1,()->waitJob(t,finished)); return; }
        t.assertTrue(vm==2,"task runtime finishes normally, status="+vm);
        int status=output(t).getIntOr("status",0);
        if(status==0||status==1) { t.runAfterDelay(1,()->waitJob(t,finished)); return; }
        t.assertTrue(status==2,"job completes, status="+status);
        finished.run();
    }
    static int vmStatus(GameTestHelper t) {
        var b=t.getLevel().getScoreboard();
        var v=b.getPlayerScoreInfo(ScoreHolder.forNameOnly("#task.status"),b.getObjective(OBJECTIVE));
        return v==null?0:v.value();
    }
    static void keygen(GameTestHelper t) {
        var root=t.getLevel().getServer().getCommandStorage().get(STATE).copy();
        var input=root.getCompoundOrEmpty("input");input.putInt("seed",1);root.put("input",input);
        t.getLevel().getServer().getCommandStorage().set(STATE,root);
        command(t,function("keygen"));
        waitJob(t,()->{
            var key=t.getLevel().getServer().getCommandStorage().get(STATE).getCompoundOrEmpty("key");
            var p=decode(key.getListOrEmpty("p"));var q=decode(key.getListOrEmpty("q"));
            var n=decode(key.getListOrEmpty("n"));var d=decode(key.getListOrEmpty("d"));
            t.assertTrue(p.bitLength()==128&&q.bitLength()==128&&n.bitLength()==256,"keygen sizes");
            t.assertTrue(p.isProbablePrime(100)&&q.isProbablePrime(100)&&!p.equals(q),"host validates generated factors");
            t.assertTrue(p.multiply(q).equals(n),"n=p*q");
            var phi=p.subtract(BigInteger.ONE).multiply(q.subtract(BigInteger.ONE));
            t.assertTrue(d.multiply(BigInteger.valueOf(65537)).mod(phi).equals(BigInteger.ONE),"e*d=1 mod phi");
            System.out.println("RSA_KEYGEN candidates="+output(t).getIntOr("candidates",0)+" rounds="+
                output(t).getIntOr("rounds",0)+" modularMultiplications="+output(t).getIntOr("multiplications",0));
            message=BigInteger.valueOf(123456789);
            setMessage(t,message);command(t,function("encrypt"));
            waitJob(t,()->{
                encrypted=decode(output(t).getListOrEmpty("value"));
                t.assertTrue(encrypted.equals(message.modPow(BigInteger.valueOf(65537),n)),"encryption matches BigInteger");
                setMessage(t,encrypted);command(t,function("decrypt"));
                waitJob(t,()->{
                    var decrypted=decode(output(t).getListOrEmpty("value"));
                    t.assertTrue(decrypted.equals(encrypted.modPow(d,n))&&decrypted.equals(message),"RSA roundtrip");
                    System.out.println("RSA_ROUNDTRIP generated key and encryption/decryption passed");
                    TextAcceptance.run(t,n,()->guards(t));
                });
            });
        });
    }
    static void setMessage(GameTestHelper t,BigInteger message) {
        var root=t.getLevel().getServer().getCommandStorage().get(STATE).copy();
        var input=root.getCompoundOrEmpty("input");input.put("message",encode(message));root.put("input",input);
        t.getLevel().getServer().getCommandStorage().set(STATE,root);
    }
    static void setInput(GameTestHelper t,BigInteger n,BigInteger a,BigInteger b,BigInteger e) {
        var root=t.getLevel().getServer().getCommandStorage().get(STATE).copy();
        var input=root.getCompoundOrEmpty("input");
        input.put("modulus",encode(n));input.put("left",encode(a));input.put("right",encode(b));input.put("exponent",encode(e));
        root.put("input",input);t.getLevel().getServer().getCommandStorage().set(STATE,root);
    }
    static void clean(GameTestHelper t) {
        var runtime=t.getLevel().getServer().getCommandStorage()
            .get(Identifier.fromNamespaceAndPath(NAMESPACE, "runtime")).getCompoundOrEmpty("tasks");
        t.assertFalse(runtime.contains("stack")||runtime.contains("arena"),"task releases temporary stack and arena");
    }
    static void terminal(GameTestHelper t,Runnable done) {
        if(vmStatus(t)==1) {t.runAfterDelay(1,()->terminal(t,done));return;}
        t.assertTrue(vmStatus(t)==2,"application result returns through the task protocol");
        clean(t);done.run();
    }
    static void snapshotStarted(GameTestHelper t,BigInteger expected) {
        if(output(t).getIntOr("status",0)!=1) {t.runAfterDelay(1,()->snapshotStarted(t,expected));return;}
        setInput(t,BigInteger.TWO,BigInteger.ZERO,BigInteger.ZERO,BigInteger.ZERO);
        command(t,function("keygen")); // The active arithmetic job owns the task slot.
        terminal(t,()->{
            t.assertTrue(output(t).getIntOr("status",0)==2&&decode(output(t).getListOrEmpty("value")).equals(expected),
                "input changes and a busy submission do not alter the running snapshot");
            var previous=output(t).getListOrEmpty("value").copy();
            command(t,function("montgomery")); // even modulus
            terminal(t,()->{
                t.assertTrue(output(t).getIntOr("status",0)==3,"even modulus is rejected");
                t.assertTrue(previous.equals(output(t).getListOrEmpty("value")),"failure preserves published result");
                var root=t.getLevel().getServer().getCommandStorage().get(STATE).copy();
                var before=root.getCompoundOrEmpty("key").copy();
                var input=root.getCompoundOrEmpty("input");input.putInt("seed",0);root.put("input",input);
                t.getLevel().getServer().getCommandStorage().set(STATE,root);
                command(t,function("keygen"));
                terminal(t,()->{
                    t.assertTrue(output(t).getIntOr("status",0)==3,"zero seed is rejected");
                    t.assertTrue(before.equals(t.getLevel().getServer().getCommandStorage().get(STATE).getCompoundOrEmpty("key")),
                        "failed keygen preserves the previous complete key");
                    cancellation(t);
                });
            });
        });
    }
    static void cancellation(GameTestHelper t) {
        var n=BigInteger.ONE.shiftLeft(256).subtract(BigInteger.valueOf(189));
        setInput(t,n,BigInteger.valueOf(42),BigInteger.valueOf(17),n.subtract(BigInteger.ONE));
        command(t,function("modpow"));command(t,function("modpow/cancel"));
        t.assertTrue(vmStatus(t)==5,"queued job cancellation succeeds");clean(t);
        command(t,function("montgomery"));
        waitJob(t,()->{
            var expected=BigInteger.valueOf(42*17).multiply(B.pow(18).modInverse(n)).mod(n);
            t.assertTrue(decode(output(t).getListOrEmpty("value")).equals(expected),"resubmission after cancellation");
            clean(t);
            if (!NAMESPACE.equals("rsa_lab")) {
                var store = t.getLevel().getServer().getCommandStorage();
                for (String path : List.of("codec", "scratch", "state"))
                    t.assertTrue(store.get(Identifier.fromNamespaceAndPath("rsa_lab", path)).isEmpty(),
                        "relocated jobs leave the original " + path + " storage untouched");
            }
            System.out.println("RSA_PROTOCOL snapshot, busy submission, failure publication, cancellation and cleanup passed");
            t.succeed();
        });
    }
    static void guards(GameTestHelper t) {
        var n=BigInteger.ONE.shiftLeft(256).subtract(BigInteger.valueOf(189));
        var a=BigInteger.valueOf(12345);var e=BigInteger.ONE.shiftLeft(255).add(BigInteger.ONE);
        setInput(t,n,a,BigInteger.ZERO,e);
        command(t,function("modpow"));
        t.runAfterDelay(1,()->snapshotStarted(t,a.modPow(e,n)));
    }
    static void run(GameTestHelper t) {
        var random = new Random(20261117);
        for(int bits : new int[]{2,31,127,255,256}) {
            var n=BigInteger.ONE.shiftLeft(bits).subtract(BigInteger.ONE);
            for(var a : new BigInteger[]{BigInteger.ZERO,BigInteger.ONE,n.subtract(BigInteger.ONE)}) {
                var b=n.subtract(BigInteger.ONE);
                vectors.add(new Vector("montgomery",n,a,b,BigInteger.ZERO,
                    a.multiply(b).multiply(B.pow(18).modInverse(n)).mod(n)));
            }
        }
        var n=BigInteger.ONE.shiftLeft(256).subtract(BigInteger.valueOf(189));
        for(int i=0;i<6;i++) {
            var a=new BigInteger(256,random).mod(n);var b=new BigInteger(256,random).mod(n);
            vectors.add(new Vector("montgomery",n,a,b,BigInteger.ZERO,
                a.multiply(b).multiply(B.pow(18).modInverse(n)).mod(n)));
        }
        for(var e:new BigInteger[]{BigInteger.ZERO,BigInteger.ONE,BigInteger.TWO,BigInteger.valueOf(65537),new BigInteger(256,random)}) {
            var a=new BigInteger(256,random).mod(n);
            vectors.add(new Vector("modpow",n,a,BigInteger.ZERO,e,a.modPow(e,n)));
        }
        vectors.add(new Vector("public-power",n,n.subtract(BigInteger.ONE),BigInteger.ZERO,BigInteger.valueOf(65537),
            n.subtract(BigInteger.ONE).modPow(BigInteger.valueOf(65537),n)));
        next(t);
    }
}
