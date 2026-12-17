import com.google.gson.Gson;
import com.mojang.math.Transformation;
import io.netty.channel.embedded.EmbeddedChannel;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.*;
import net.minecraft.core.BlockPos;
import net.minecraft.core.registries.BuiltInRegistries;
import net.minecraft.gametest.framework.GameTestHelper;
import net.minecraft.nbt.CompoundTag;
import net.minecraft.network.Connection;
import net.minecraft.network.chat.ComponentSerialization;
import net.minecraft.network.protocol.PacketFlow;
import net.minecraft.resources.Identifier;
import net.minecraft.server.level.ServerPlayer;
import net.minecraft.server.commands.data.EntityDataAccessor;
import net.minecraft.server.network.CommonListenerCookie;
import net.minecraft.world.entity.Entity;
import net.minecraft.world.level.GameType;
import net.minecraft.world.level.block.Blocks;
import net.minecraft.world.level.block.state.BlockState;
import net.minecraft.world.phys.Vec3;
import org.joml.Matrix4d;
import org.joml.Vector3d;

final class NeuralCheck {
    record Probe(double[][] commands, double[] clocks) {}
    private final GameTestHelper test;
    private Entity root;
    private final Map<String,List<Pose>> traces = new LinkedHashMap<>();
    record Pose(double[] center, List<double[]> segments, List<Integer> stance, int missing) {}
    NeuralCheck(GameTestHelper test) { this.test = test; }
    private void fn(String name) { Acceptance.measure(test, "spider:" + name); }
    private CompoundTag state() { return Acceptance.snapshot(root); }

    private void compare() throws IOException {
        Probe p = new Gson().fromJson(Files.readString(Path.of(System.getProperty("spider.policy"))), Probe.class);
        var legs = state().getListOrEmpty("legs");
        double error = 0;
        for (int i=0;i<6;i++) {
            var leg = legs.getCompoundOrEmpty(i);
            for (int j=0;j<3;j++) {
                double cmd=Acceptance.value(leg,List.of("cz","cx","cy").get(j));
                error=Math.max(error,Math.abs(cmd-p.commands[i][j]));
            }
            error=Math.max(error,Math.abs(Acceptance.value(leg,"clock")-p.clocks[i]));
        }
        System.out.println("SPIDER_POLICY max error="+error);
        test.assertTrue(error < 0.0003, "first action and oscillator phase differ from Python");
    }

    private double run(String name, int n) {
        Vec3 start=Acceptance.body(root);
        int peak=0;
        var times=new double[n];
        var residuals=new ArrayList<Double>();
        List<Pose> trace=new ArrayList<>();
        traces.put(name,trace);
        int air=0;
        for(int i=0;i<n;i++) {
            var sample=Acceptance.measure(test,Acceptance.TICK);
            test.assertTrue(sample.cost()>400, "walker was not scheduled during " + name + " frame " + i);
            times[i]=sample.millis();
            peak=Math.max(peak,sample.cost());
            var snap=state();
            var body=snap.getCompoundOrEmpty("body");
            if(body.getIntOr("contacts",0)==0) air++;
            var legs=snap.getListOrEmpty("legs");
            var segments=new ArrayList<Matrix4d>();
            var contact=new ArrayList<Integer>();
            int missing=-1;
            for(int j=0;j<legs.size();j++) {
                var leg=legs.getCompoundOrEmpty(j);
                var pose=snap.getListOrEmpty("poses").getCompoundOrEmpty(j);
                Acceptance.checkPose(test,pose,body.getIntOr("bare",0)!=0);
                var err=Acceptance.residual(body,leg,pose,segments);
                if(leg.getIntOr("contact",0)>0) contact.add(j);
                if(leg.getIntOr("disabled",0)==1) {
                    missing=j;
                    test.assertTrue(leg.getIntOr("contact",1)==0,"disabled contact");
                    test.assertTrue(leg.getFloatOr("load",-1)==0 && leg.getFloatOr("ix",-1)==0 &&
                        leg.getFloatOr("iz",-1)==0, "disabled leg applied an impulse");
                } else residuals.add(err.distance());
            }
            if (body.getIntOr("bare",0)==1) {
                Vec3 offset=root.position().subtract(Acceptance.origin);
                Vec3 p=Acceptance.point(root,body).subtract(Acceptance.origin);
                var matrices=segments.stream().map(m -> m.translateLocal(offset.x,offset.y,offset.z)
                    .get(new double[16])).toList();
                trace.add(new Pose(new double[]{p.x,p.y,p.z},matrices,contact,missing));
            }
        }
        var delta=Acceptance.body(root).subtract(start);
        Arrays.sort(times);
        Collections.sort(residuals);
        double p95=residuals.get((int)Math.ceil(residuals.size()*.95)-1);
        System.out.printf(Locale.ROOT,"SPIDER_LEARNED %s n=%d d=(%.5f,%.5f,%.5f) air=%d peak=%d p50=%.2f p95=%.2f residual95=%.5f max=%.5f%n",name,n,
            delta.x,delta.y,delta.z,air,peak,times[n/2],times[(int)Math.ceil(.95*n)-1],
            p95,residuals.getLast());
        test.assertTrue(Double.isFinite(delta.length()),"finite body transform");
        test.assertTrue(p95<.015, "joint chain tracking in " + name);
        if(state().getCompoundOrEmpty("body").getIntOr("bare",0)==1)
            Acceptance.checkBare(test,root,state().getListOrEmpty("legs").size());
        return delta.z;
    }

    record Piece(String block, double[] transform) {
        static Piece read(CompoundTag data) {
            var m=data.read("transformation",Transformation.EXTENDED_CODEC).orElseThrow().getMatrix();
            var block=data.read("block_state",BlockState.CODEC).orElseThrow().getBlock();
            return new Piece(BuiltInRegistries.BLOCK.getKey(block).toString(),new Matrix4d(m).get(new double[16]));
        }
    }
    record Lane(Piece[] parts, int missing, String stats) {}
    record Screen(String round, String curve, Lane best, Lane trial) {}
    record Course(List<Piece> track, List<Screen> frames) {}
    private final List<Piece> track=new ArrayList<>();
    private final List<Screen> frames=new ArrayList<>();

    private void parked(boolean hidden) {
        var board=test.getLevel().getScoreboard();
        var id=board.getObjective("spider.id");
        int checked=0;
        for(var part:Acceptance.tagged(test,"part")) {
            if(board.getPlayerScoreInfo(part,id).value()!=board.getPlayerScoreInfo(root,id).value()) continue;
            test.assertTrue(part.entityTags().contains("spider.parked")==hidden &&
                part.shouldRenderAtSqrDistance(25)!=hidden,"walker visibility during and after training");
            checked++;
        }
        test.assertTrue(checked>0,"full-size model retained");
    }

    private void inspectTrack() {
        parked(true);
        var tiles=new HashSet<BlockPos>();
        for(var part:Acceptance.tagged(test,"track")) {
            var piece=Piece.read(new EntityDataAccessor(part).getData());
            track.add(piece);
            var m=new Matrix4d().set(piece.transform());
            test.assertTrue(part.position().equals(root.position()) && m.isFinite() && m.determinant()>0,
                "anchored track geometry");
            if(!piece.block().contains("deepslate")) continue;
            var top=m.transformPosition(new Vector3d(.5,1,.5));
            var pos=BlockPos.containing(root.position().add(top.x,top.y,top.z));
            test.assertTrue(Math.abs(top.y-.25)<1e-5 && tiles.add(pos),"distinct level tiles");
            test.assertTrue(test.getLevel().getBlockState(pos).isAir() &&
                test.getLevel().getBlockState(pos.below()).is(Blocks.STONE),"track leaves world intact");
        }
        test.assertTrue(tiles.size()==36,"two 3 by 6 lanes");
        System.out.println("SPIDER_TRACK tiles="+tiles.size()+" displays="+track.size());
    }

    private String label(String tag) {
        var labels=Acceptance.tagged(test,tag);
        test.assertTrue(labels.size()==1,"one " + tag + " label");
        return new EntityDataAccessor(labels.getFirst()).getData()
            .read("text",ComponentSerialization.CODEC).orElseThrow().getString();
    }

    private Lane lane(CompoundTag sim, CompoundTag origin, boolean left) {
        String tag=left?"incumbent":"challenger";
        String text=label(left?"left":"right");
        var body=sim.getCompoundOrEmpty("body");
        var legs=sim.getListOrEmpty("legs");
        int stride=4-body.getIntOr("bare",0);
        var parts=Acceptance.tagged(test,tag);
        var board=test.getLevel().getScoreboard();
        int firstLink=5; // colored core and the four reused robot panels
        var pieces=new Piece[firstLink+stride*legs.size()];
        var feet=new ArrayList<Integer>();
        int missing=-1;
        for(var part:parts) {
            int index=board.getPlayerScoreInfo(part,board.getObjective("spider.part")).value();
            var data=new EntityDataAccessor(part).getData();
            var piece=Piece.read(data);
            var m=new Matrix4d().set(piece.transform());
            test.assertTrue(part.position().equals(root.position()) && pieces[index]==null && m.isFinite() &&
                m.determinant()>0 && m.m31()>0 && m.m31()<2,"live joint " + tag + " " + index + " " + m);
            pieces[index]=piece;
            if(index==0) {
                var center=m.transformPosition(new Vector3d(.5,.5,.5));
                double zoom=.32/Acceptance.value(body,"scale");
                double advance=(Acceptance.value(body,"z")-Acceptance.value(origin,"z"))*zoom;
                test.assertTrue((left ? center.x>.5 : center.x<.5) &&
                    Math.abs(center.y-(.25+zoom*Acceptance.value(body,"y")))<1e-4 &&
                    Math.abs(center.z-(-1+Math.clamp(advance,-.4,3.4)))<1e-4, "horizontal course projection");
            } else if(index<firstLink) {
                test.assertTrue(piece.block().equals(index==3?"minecraft:netherite_block":"minecraft:white_concrete"),
                    "robot shell material");
            } else if((index-firstLink)%stride==stride-1) {
                int i=(index-firstLink)/stride;
                var leg=legs.getCompoundOrEmpty(i);
                boolean off=leg.getIntOr("disabled",0)>0;
                boolean contact=leg.getIntOr("contact",0)>0;
                if(off) missing=i;
                if(contact) {
                    feet.add(i);
                    double y=m.transformPosition(new Vector3d(.5,.5,1)).y;
                    test.assertTrue(Math.abs(y-.25)<.04,"support tip on tile " + i + " y=" + y);
                }
                var expected=off?Blocks.CONCRETE.red():(contact?Blocks.CONCRETE.lime():Blocks.CONCRETE.yellow());
                test.assertTrue(data.read("block_state",BlockState.CODEC).orElseThrow().is(expected),
                    "foot color " + tag + " " + i + " " + data.get("block_state") + " expected " + expected);
            }
        }
        test.assertTrue(parts.size()==pieces.length && feet.size()==body.getIntOr("contacts",-1),"rig and contacts");
        test.assertTrue(text.contains("b/s") && text.contains("Feet "+feet.size()) &&
            !text.contains("f b/s") && !text.contains("\""), "live stats "+text);
        return new Lane(pieces,missing,text);
    }

    private Screen preview(CompoundTag study) {
        // At a trial boundary the candidate's final state is scored in storage.
        // Only unfinished trials are checkpointed back into the marker.
        var trial=test.getLevel().getServer().getCommandStorage().get(Identifier.parse("spider:state"));
        var origin=study.getCompoundOrEmpty("origin");
        return new Screen(label("round"),label("chart"),lane(study.getCompoundOrEmpty("reference"),origin,true),
            lane(trial,origin,false));
    }

    private void train(String command) {
        boolean live=command.endsWith("_live");
        int duration=live?1940:388;
        var old=state().getCompoundOrEmpty("brain").copy();
        fn("neural/"+command);
        if(live) inspectTrack();
        else parked(false);
        var start=Acceptance.body(root);
        int peak=0;
        var time=new ArrayList<Double>();
        int score=Integer.MIN_VALUE;
        for(int i=0;i<duration && state().contains("study");i++) {
            var sample=Acceptance.measure(test,Acceptance.TICK);
            peak=Math.max(peak,sample.cost());
            time.add(sample.millis());
            var snap=state();
            if(snap.contains("study")){
                test.assertTrue(old.equals(snap.getCompoundOrEmpty("brain")), "trial leaked into live brain");
                int best=snap.getCompoundOrEmpty("study").getInt("best").orElseThrow();
                test.assertTrue(best>=score, "incumbent fitness decreased");
                score=best;
                if(live && (i<60 || i/20==20 || i/20==48 || i/20==94)) {
                    var screen=preview(snap.getCompoundOrEmpty("study"));
                    frames.add(screen);
                    if(i==59 || i==960) System.out.println("SPIDER_VIEW "+screen.round()+" "+screen.curve()+
                        " "+screen.best().stats().replace('\n',' ')+" "+screen.trial().stats().replace('\n',' '));
                    if(i==960) test.assertTrue(screen.curve().contains("GAIN") && screen.curve().length()>=23 &&
                        screen.round().contains("23 / 48"), "fitness history " + screen.round() + " " + screen.curve());
                    if(i==39) test.assertTrue(!screen.best().stats().equals(screen.trial().stats().replace("TRIAL","BEST")),
                        "first challenger diverges from incumbent");
                }
            }
        }
        Collections.sort(time);
        var b=state().getCompoundOrEmpty("brain");
        System.out.printf(Locale.ROOT,"SPIDER_ES %s ticks=%d initial=%.5f final=%.5f improved=%d peak=%d p95=%.2f%n",
                command,time.size(),b.getFloatOr("initial",-999),b.getFloatOr("fitness",-999),
                b.getIntOr("accepted",0),peak,time.get((int)Math.ceil(time.size()*.95)-1));
        test.assertTrue(start.equals(Acceptance.body(root)), "trainer moved live spider");
        test.assertTrue(time.size()==duration && !state().contains("study") && b.getIntOr("rounds",0)==48,
            "training duration");
        test.assertTrue(Acceptance.tagged(test,"preview").isEmpty(),"clear trial displays on completion");
        parked(false);
        test.assertTrue(b.getCompoundOrEmpty("w").size()==107 && b.getIntOr("accepted",0)>0 &&
            b.getFloatOr("fitness",0)>b.getFloatOr("initial",0),"genuine improvement");
    }

    private void controls() {
        root=Acceptance.spawn(test,"neural/spawn",6);
        fn("stop");
        test.assertTrue(Math.abs(run("hold",40))<.001, "neutral leg targets move the root");
        fn("forward");
        test.assertTrue(run("resume",32)>1,"forward after stopping");
        var brain=state().getCompoundOrEmpty("brain").copy();
        fn("gallop");
        test.assertTrue(state().getCompoundOrEmpty("body").getIntOr("neural",1)==0,"procedural control");
        fn("neural/enable");
        fn("neural/train");
        for (int i=0;i<12;i++) Acceptance.measure(test,Acceptance.TICK);
        fn("neural/cancel");
        test.assertTrue(brain.equals(state().getCompoundOrEmpty("brain")),"cancel retains weights");
        Acceptance.remove(test);

        root=Acceptance.spawn(test,"neural/spawn",6);
        fn("neural/adapt");
        var start=Acceptance.body(root);
        Acceptance.command(test, "execute positioned ~7 ~ ~ run function spider:neural/spawn");
        var other=Acceptance.tagged(test,"root").stream().filter(e -> e!=root).findFirst().orElseThrow();
        var p=Acceptance.body(other);
        for(int i=0;i<48;i++) Acceptance.measure(test,Acceptance.TICK);
        test.assertTrue(Acceptance.body(other).z > p.z+1 && start.equals(Acceptance.body(root)) &&
            state().getCompoundOrEmpty("study").getIntOr("rounds",0)>0 &&
            !Acceptance.snapshot(other).contains("study"), "independent training and walking");
        fn("remove");
        test.assertTrue(other.isAlive() && !root.isAlive(),"preserve other walker");
        Acceptance.remove(test);
        System.out.println("SPIDER_NEURAL_CONTROLS hold resume cancel switching and interleaving");
    }

    private void viewerControls() {
        for(String rig:List.of("octopod","robot")) {
            root=Acceptance.spawn(test,"neural/"+rig,rig.equals("octopod")?8:6);
            fn("leg/1");
            var before=state().copy();
            fn("neural/adapt_live");
            parked(true);
            for(int i=0;i<24;i++) Acceptance.measure(test,Acceptance.TICK);
            var screen=preview(state().getCompoundOrEmpty("study"));
            test.assertTrue(screen.best().missing()==0 && screen.trial().missing()==0,"disabled tip on both lanes");
            // A pre-track save has no track flag. A resumed trial must rebuild only the visual layer.
            int count=Acceptance.tagged(test,"preview").size();
            Acceptance.command(test,"data remove entity @e[tag=spider.root,limit=1] data.study.track");
            Acceptance.measure(test,Acceptance.TICK);
            var resumed=state().getCompoundOrEmpty("study");
            test.assertTrue(resumed.contains("track") && resumed.getIntOr("part",0)==5 &&
                resumed.getIntOr("trial",0)==1 && Acceptance.tagged(test,"preview").size()==count,
                "replace legacy display without resetting the search");
            preview(resumed);
            fn("neural/adapt_live");
            Acceptance.measure(test,Acceptance.TICK);
            preview(state().getCompoundOrEmpty("study"));
            fn("neural/cancel");
            parked(false);
            test.assertTrue(before.equals(state()) && Acceptance.tagged(test,"preview").isEmpty(),
                "restarting then cancelling preserves the live walker");
            Acceptance.remove(test);
        }
        root=Acceptance.spawn(test,"neural/spawn",6);
        fn("neural/train_live");
        int count=Acceptance.tagged(test,"preview").size();
        Acceptance.command(test, "execute positioned ~7 ~ ~ run function spider:neural/spawn");
        Acceptance.command(test, "execute positioned ~7 ~ ~ run function spider:neural/train_live");
        test.assertTrue(Acceptance.tagged(test,"preview").size()==2*count,"two independent live trainers");
        for(int i=0;i<6;i++) Acceptance.measure(test,Acceptance.TICK);
        fn("neural/disable");
        parked(false);
        test.assertTrue(Acceptance.tagged(test,"parked").size()==18,"other walker's model remains hidden");
        test.assertTrue(!state().contains("study") && Acceptance.tagged(test,"preview").size()==count,
            "changing controller clears only its own preview");
        fn("remove");
        Acceptance.remove(test);
        System.out.println("SPIDER_VIEW_CONTROLS disabled tips, restart, cancel, switch, remove and per-owner isolation");
    }

    record Pursuit(Pose spider, double[] player) {}
    private final List<Pursuit> path=new ArrayList<>();

    private void capture(Vec3 target) {
        var snap=state();
        var body=snap.getCompoundOrEmpty("body");
        var segments=new ArrayList<Matrix4d>();
        var contact=new ArrayList<Integer>();
        var legs=snap.getListOrEmpty("legs");
        for(int i=0;i<legs.size();i++) {
            var leg=legs.getCompoundOrEmpty(i);
            Acceptance.residual(body,leg,snap.getListOrEmpty("poses").getCompoundOrEmpty(i),segments);
            if(leg.getIntOr("contact",0)>0) contact.add(i);
        }
        var offset=root.position().subtract(Acceptance.origin);
        var center=Acceptance.point(root,body).subtract(Acceptance.origin);
        var transforms=segments.stream().map(m -> m.translateLocal(offset.x,offset.y,offset.z).get(new double[16])).toList();
        var at=target.subtract(Acceptance.origin);
        path.add(new Pursuit(new Pose(new double[]{center.x,center.y,center.z},transforms,contact,-1), new double[]{at.x,at.z}));
    }

    @SuppressWarnings("removal")
    private void follow() {
        var player=test.makeMockServerPlayerInLevel();
        player.setGameMode(GameType.CREATIVE);
        for (String model : List.of("flat73","evolved","octopod","robot")) {
            String rig=switch(model) {
                case "octopod", "robot" -> model;
                default -> "spawn";
            };
            root=Acceptance.spawn(test,"neural/"+rig,rig.equals("octopod")?8:6);
            if (model.equals("evolved")) fn("neural/restore");
            var old=state().getCompoundOrEmpty("brain").copy();
            fn("follow");
            var start=Acceptance.body(root);
            for (int stage=0;stage<2;stage++) {
                int ticks=rig.equals("spawn")?180:280;
                for(int i=0;i<ticks;i++) {
                    player.setPos(stage==0 ? start.add(0,0,-6) :
                        start.add(-5,0,Math.min(7,i*.08)));
                    Acceptance.measure(test,Acceptance.TICK);
                    if (model.equals("evolved") && i%2==0) capture(player.position());
                }
                var p=Acceptance.body(root);
                var body=state().getCompoundOrEmpty("body");
                double gap=p.subtract(player.position()).horizontalDistance();
                double speed=Math.hypot(Acceptance.value(body,"vx"),Acceptance.value(body,"vz"));
                System.out.printf(Locale.ROOT,"SPIDER_FOLLOW %s stage=%d gap=%.4f speed=%.5f yaw=%.3f p=%s%n",
                    model,stage,gap,speed,Acceptance.value(body,"yaw"),p.subtract(start));
                test.assertTrue(body.getIntOr("neural",0)==1 && old.equals(state().getCompoundOrEmpty("brain")),
                    "following must keep " + model);
                test.assertTrue(gap>1 && gap<3.1 && speed<.001 && body.getIntOr("seeking",1)==0,
                    "approach and settle near player");
            }
            Acceptance.remove(test);
        }
        root=Acceptance.spawn(test,"neural/spawn",6);
        var p=Acceptance.body(root);
        player.setPos(p.add(6,0,5));
        fn("neural/frictionless");
        fn("follow");
        for(int i=0;i<40;i++) Acceptance.measure(test,Acceptance.TICK);
        test.assertTrue(Acceptance.body(root).subtract(p).horizontalDistance()<1e-5 &&
            Math.abs(Acceptance.value(state().getCompoundOrEmpty("body"),"yaw"))<1e-5, "no follow force without friction");
        player.discard();
        // makeMockServerPlayerInLevel overrides gameMode() to always return CREATIVE.
        var watcher=(ServerPlayer)test.makeMockServerPlayer(GameType.SPECTATOR);
        var connection=new Connection(PacketFlow.SERVERBOUND);
        new EmbeddedChannel(connection);
        var players=test.getLevel().getServer().getPlayerList();
        players.placeNewPlayer(connection,watcher,CommonListenerCookie.createInitial(watcher.getGameProfile(),false));
        watcher.setPos(p.add(6,0,5));
        fn("neural/dry");
        for(int i=0;i<24;i++) Acceptance.measure(test,Acceptance.TICK);
        test.assertTrue(watcher.isSpectator() && state().getCompoundOrEmpty("body").getIntOr("seeking",1)==0, "ignore spectator");
        players.remove(watcher);
        Acceptance.remove(test);
    }

    void exercise() {
        try {
            Acceptance.origin=Acceptance.origin.add(0,0,-9);
            Acceptance.source=Acceptance.source.withPosition(Acceptance.origin);
            Acceptance.command(test,"fill ~-9 ~-1 ~-5 ~9 ~-1 ~50 stone");
            Acceptance.command(test,"fill ~-9 ~ ~-5 ~9 ~6 ~50 air");
            root=Acceptance.spawn(test,"neural/spawn",6);
            run("first",1);
            compare();
            test.assertTrue(run("flat",99)>9, "pretrained progress");
            Acceptance.remove(test);

            root=Acceptance.spawn(test,"neural/spawn",6);
            run("before",40);
            fn("leg/1");
            var injured=state().getCompoundOrEmpty("body").copy();
            double frozen=run("damaged",70);
            Acceptance.remove(test);
            root=Acceptance.spawn(test,"neural/spawn",6);
            run("beforeAdapt",40);
            fn("leg/1");
            test.assertTrue(injured.equals(state().getCompoundOrEmpty("body")), "paired initial pose");
            train("adapt");
            test.assertTrue(run("adapted",70)>frozen,"adaptation on the same damaged stance");
            Acceptance.remove(test);
            root=Acceptance.spawn(test,"neural/spawn",6);
            fn("neural/frictionless");
            var p=Acceptance.body(root);
            run("smooth",60);
            var shift=Acceptance.body(root).subtract(p);
            test.assertTrue(Math.hypot(shift.x,shift.z)<1e-5,"frictionless propulsion");
            Acceptance.remove(test);
            root=Acceptance.spawn(test,"neural/spawn",6);
            fn("neural/initial");
            double cold=run("random",100);
            Acceptance.remove(test);
            root=Acceptance.spawn(test,"neural/spawn",6);
            train("train");
            test.assertTrue(run("trained",100)>cold+4, "transferred in-game learning");
            var evolved=state().getCompoundOrEmpty("brain").copy();
            fn("neural/save");
            Acceptance.remove(test);
            root=Acceptance.spawn(test,"neural/spawn",6);
            fn("follow");
            train("train_live");
            test.assertTrue(evolved.equals(state().getCompoundOrEmpty("brain")), "live and fast checkpoints match exactly");
            test.assertTrue(state().getCompoundOrEmpty("body").getIntOr("control",0)==1,"retain follow after training");
            Files.writeString(Path.of("preview.json"),new Gson().toJson(new Course(track,frames)));
            Acceptance.remove(test);
            root=Acceptance.spawn(test,"neural/octopod",8);
            test.assertTrue(run("eight",64)>2, "octopod");
            fn("neural/restore");
            test.assertTrue(evolved.equals(state().getCompoundOrEmpty("brain")), "checkpoint restore");
            Acceptance.remove(test);
            root=Acceptance.spawn(test,"neural/robot",6);
            test.assertTrue(run("robot",64)>4, "robot");
            Acceptance.remove(test);
            controls();
            viewerControls();
            follow();
            Files.writeString(Path.of("pursuit.json"),new Gson().toJson(path));
            Acceptance.command(test,"fill ~-8 ~ ~9 ~8 ~ ~12 stone_slab[type=bottom]");
            Acceptance.command(test,"fill ~-8 ~ ~13 ~8 ~ ~36 stone");
            root=Acceptance.spawn(test,"neural/spawn",6);
            var base=Acceptance.body(root);
            test.assertTrue(run("ledge",120)>10 && Acceptance.body(root).y-base.y>.65, "slab and ledge");
            Acceptance.remove(test);
            Files.writeString(Path.of("learned.json"), new Gson().toJson(traces));
            root=Acceptance.spawn(test,"neural/spawn",6);
            fn("neural/train");
            test.runAfterDelay(5, () -> {
                test.assertTrue(state().getCompoundOrEmpty("study").contains("parent"),"automatic training ticks");
                fn("neural/cancel");
                test.assertTrue(!state().contains("study"), "cancel");
                Acceptance.remove(test);
                test.succeed();
            });
        } catch(IOException e) {throw new UncheckedIOException(e);}
    }
}
