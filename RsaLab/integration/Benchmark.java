package rsalab.integration;

import java.math.BigInteger;
import java.util.*;
import net.minecraft.commands.Commands;
import net.minecraft.commands.execution.ExecutionContext;
import net.minecraft.core.registries.Registries;
import net.minecraft.gametest.framework.*;
import net.minecraft.resources.*;
import net.minecraft.nbt.*;
import net.minecraft.world.level.gamerules.GameRules;
import net.minecraft.world.scores.ScoreHolder;

/** Measures the exact generated task callback in isolated execution contexts. Scheduled
 * wakeups are cleared between slices; command quota and synchronous callback time are
 * accumulated separately from the estimated 20-TPS completion latency. */
public final class Benchmark {
    record Sample(long quota,long ns) {}
    static final int PACK_BUDGET = 48_000;
    static final String RESUME=Acceptance.NAMESPACE+".task:__oria/task/resume";
    static final java.lang.reflect.Field QUOTA;
    static { try { QUOTA=ExecutionContext.class.getDeclaredField("commandQuota");QUOTA.setAccessible(true); }
      catch(Exception e) { throw new ExceptionInInitializerError(e); } }
    public static void main(String[] args) throws Exception {
        TestFunctionLoader.registerLoader(r->r.accept(
            ResourceKey.create(Registries.TEST_FUNCTION,Identifier.parse("rsa_test:game")),Benchmark::run));
        net.minecraft.gametest.Main.main(args);
    }
    static int remaining(ExecutionContext<?> c) {
        try {return QUOTA.getInt(c);} catch(Exception e) {throw new RuntimeException(e);}
    }
    static Sample measure(GameTestHelper t,String command) {
        ExecutionContext<?>[] observed={null};int[] initial={0};
        long start=System.nanoTime();
        Commands.executeCommandInContext(t.getLevel().getServer().createCommandSourceStack().withSuppressedOutput(),c->{
            observed[0]=c;initial[0]=remaining(c);Acceptance.command(t,command);
        });
        return new Sample(initial[0]-remaining(observed[0]),System.nanoTime()-start);
    }
    static int score(GameTestHelper t,String name) {
        var b=t.getLevel().getScoreboard();
        return b.getPlayerScoreInfo(ScoreHolder.forNameOnly(name),b.getObjective(Acceptance.OBJECTIVE)).value();
    }
    static void input(GameTestHelper t,BigInteger n,BigInteger a,BigInteger b,BigInteger e,int seed,BigInteger m) {
        var root=t.getLevel().getServer().getCommandStorage().get(Acceptance.STATE).copy();
        var v=root.getCompoundOrEmpty("input");
        v.put("modulus",Acceptance.encode(n));v.put("left",Acceptance.encode(a));v.put("right",Acceptance.encode(b));
        v.put("exponent",Acceptance.encode(e));v.put("message",Acceptance.encode(m));v.putInt("seed",seed);
        root.put("input",v);t.getLevel().getServer().getCommandStorage().set(Acceptance.STATE,root);
    }
    static void job(GameTestHelper t,String name,BigInteger expected,boolean report) {
        var start=measure(t,Acceptance.function(name));
        long total=start.quota,ns=start.ns,maxQuota=0,charged=0;
        var times=new ArrayList<Long>();
        int budget=0;
        while(Acceptance.vmStatus(t)==1) {
            Acceptance.command(t,"schedule clear "+RESUME);
            var sample=measure(t,"function "+RESUME);
            budget=Math.min(PACK_BUDGET,score(t,"#task.cap"));
            int credit=score(t,"#task.credit"), left=score(t,"#task.fuel");
            t.assertTrue(0<=left && left<=credit && credit<=budget,"valid admission ledger: "+name);
            t.assertTrue(sample.quota<=budget-left,"actual callback fits charges and protocol reserve: "+name);
            charged+=credit-left;
            total+=sample.quota;ns+=sample.ns;maxQuota=Math.max(maxQuota,sample.quota);
            times.add(sample.ns);
            if(times.size()>200000) throw new AssertionError("task did not finish");
        }
        t.assertTrue(Acceptance.vmStatus(t)==2&&Acceptance.output(t).getIntOr("status",0)==2,"benchmark job succeeds: "+name);
        if(expected!=null) t.assertTrue(Acceptance.decode(Acceptance.output(t).getListOrEmpty("value")).equals(expected),"benchmark oracle: "+name);
        times.sort(Long::compare);
        int slices=times.size();
        long callbacks=total-start.quota;
        if(report) System.out.printf(Locale.ROOT,
            "RSA_COST stage=%s budget=%d quota=%d slices=%d peakQuota=%d charged=%d chargeRatio=%.3f utilization=%.2f%% computeMs=%.3f p95Ms=%.3f p99Ms=%.3f peakSliceMs=%.3f latency20TpsSeconds=%.3f montgomery=%d candidates=%d rounds=%d%n",
            name,budget,total,slices,maxQuota,charged,(double)charged/callbacks,100.0*callbacks/((long)slices*budget),ns/1e6,
            times.get((int)Math.ceil(slices*.95)-1)/1e6,times.get((int)Math.ceil(slices*.99)-1)/1e6,
            times.getLast()/1e6,slices/20.0,
            Acceptance.output(t).getIntOr("multiplications",0),Acceptance.output(t).getIntOr("candidates",0),Acceptance.output(t).getIntOr("rounds",0));
        t.assertTrue(score(t,"#phase")==0&&score(t,"#task.phase")==0,"benchmark releases invocation phase");
    }
    static void configureLimit(GameTestHelper t) {
        String limit=System.getenv("RSA_TEST_COMMAND_LIMIT");
        if(limit!=null) t.getLevel().getGameRules().set(GameRules.MAX_COMMAND_SEQUENCE_LENGTH,
            Integer.parseInt(limit),t.getLevel().getServer());
    }
    static void run(GameTestHelper t) {
        configureLimit(t);
        for(String command : List.of(
                "data modify storage rsa_test:meter x set value 7",
                "return run data get storage rsa_test:meter x",
                "data modify storage rsa_test:meter x set compute default integer {type:'minecraft:score',target:{type:'minecraft:fixed',name:'#task.phase'},score:'"+Acceptance.OBJECTIVE+"'}",
                "data modify storage rsa_test:meter y set from storage rsa_test:meter x",
                "data get storage rsa_test:meter missing"))
            t.assertTrue(measure(t,command).quota==1,"native primitive quota: "+command);
        t.assertTrue(measure(t,"return 7").quota==0 && measure(t,"return fail").quota==0,"return frame operations");
        var random=new Random(42);
        var n=BigInteger.ONE.shiftLeft(256).subtract(BigInteger.valueOf(189));
        var a=new BigInteger(255,random);
        var b=new BigInteger(255,random);
        var e=new BigInteger(256,random);
        input(t,n,a,b,e,1,BigInteger.valueOf(42));
        for(int i=0;i<4;i++)job(t,"montgomery",a.multiply(b).multiply(Acceptance.B.pow(18).modInverse(n)).mod(n),false);
        job(t,"montgomery",a.multiply(b).multiply(Acceptance.B.pow(18).modInverse(n)).mod(n),true);
        job(t,"prepare",Acceptance.B.pow(36).mod(n),true);
        job(t,"public-power",a.modPow(BigInteger.valueOf(65537),n),true);
        job(t,"modpow",a.modPow(e,n),true);
        job(t,"prime",null,true);
        var p=Acceptance.decode(Acceptance.output(t).getListOrEmpty("value"));
        t.assertTrue(p.bitLength()==128&&p.isProbablePrime(100),"standalone generated prime");
        job(t,"keygen",null,true);
        var key=t.getLevel().getServer().getCommandStorage().get(Acceptance.STATE).getCompoundOrEmpty("key");
        var modulus=Acceptance.decode(key.getListOrEmpty("n"));var d=Acceptance.decode(key.getListOrEmpty("d"));
        int textBytes = Integer.parseInt(System.getenv().getOrDefault("RSA_TEST_TEXT_BYTES", "31"));
        if (textBytes < 0 || textBytes > 4096) throw new IllegalArgumentException("RSA_TEST_TEXT_BYTES must be 0..4096");
        var alphabet = "Oria RSA: \"0123456789\" \\ $(x)\0\n";
        var text = alphabet.repeat((textBytes + alphabet.length() - 1) / alphabet.length()).substring(0, textBytes);
        var bytes = text.getBytes(java.nio.charset.StandardCharsets.US_ASCII);
        var msg = new BigInteger(1, bytes, 0, Math.min(31, bytes.length));
        input(t,n,a,b,e,1,msg);
        var ciphertext=msg.modPow(BigInteger.valueOf(65537),modulus);
        job(t,"encrypt",ciphertext,true);
        input(t,n,a,b,e,1,ciphertext);
        job(t,"decrypt",msg,true);
        t.assertTrue(ciphertext.modPow(d,modulus).equals(msg),"host roundtrip");
        TextAcceptance.text(t,text);
        job(t,"encrypt-text",null,true);
        var frame = TextAcceptance.ciphertext(text,modulus);
        t.assertTrue(frame.equals(Acceptance.output(t).get("ciphertext")), "text benchmark matches every host block");
        TextAcceptance.copyCipher(t);
        job(t,"decrypt-text",null,true);
        t.assertTrue(Acceptance.output(t).getString("text").filter(text::equals).isPresent(),"text benchmark roundtrip");
        System.out.println("RSA_TEXT_COST bytes=" + textBytes + " blocks=" + frame.getListOrEmpty("blocks").size());
        t.succeed();
    }
}
