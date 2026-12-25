package com.yunxuanwu.dogwalk.collar;

import java.io.*;
import java.nio.file.*;
import java.util.*;

public class Fixture {
    public static void main(String[] args) throws Exception {
        assert "".equals(Wire.finderNumber(new byte[]{0}));
        assert Wire.finderNumber(new byte[]{0,1}) == null;
        assert Wire.finderNumber(new byte[]{1}) == null;
        for (String candidate : new String[]{"1234567", "+123456789012345", "123", "1234567890123456", "+123456", "1234567\n", "12+45678"}) {
            byte[] raw = ("\1" + candidate).getBytes(java.nio.charset.StandardCharsets.US_ASCII);
            String number = Wire.finderNumber(raw);
            if (candidate.equals("1234567") || candidate.equals("+123456789012345")) assert candidate.equals(number);
            else assert number == null;
        }
        File root = new File(args[0]);
        if (args.length > 1) {
            byte[] challenge = Files.readAllBytes(root.toPath().resolve("challenge"));
            byte[] key = new byte[32];
            byte[] named = Files.readAllBytes(root.toPath().resolve("profile"));
            assert named.length == 24 && Wire.authorized(key, challenge, named);
            named[5] ^= 1;
            assert !Wire.authorized(key, challenge, named);
            for (int op : new int[]{2,3}) {
                byte[] packet = Files.readAllBytes(root.toPath().resolve("watch" + op));
                assert packet[0] == op && Wire.authorized(key, challenge, packet);
                assert !Wire.authorized(key, null, packet);
                assert !Wire.authorized(key, Wire.challenge(key), packet);
                packet[0] ^= 1;
                assert !Wire.authorized(key, challenge, packet);
            }
            System.out.println("Watch OK: Swift START/STOP accepted by Java, stale challenge and altered command rejected");
            return;
        }
        Files.write(root.toPath().resolve("challenge"), Wire.challenge(new byte[32]));
        long boot = Walk.recoveredOrigin(5_000_000_000L, 0, false, 101000, 1000);
        assert (5_000_000_000L - boot) == 100_000_000_000L;
        try { Walk.recoveredOrigin(100,0,false,1000+Walk.LIMIT*1000L,1000); throw new AssertionError(); }
        catch (IllegalArgumentException expected) {}
        try { Walk.recoveredOrigin(100,0,false,500,1000); throw new AssertionError(); }
        catch (IllegalArgumentException expected) {}
        int id = 0xfedcba98;
        assert Wire.crc16("123456789".getBytes(), 9) == 0x29b1;
        assert Wire.crc32("123456789".getBytes(), 9) == 0xcbf43926;
        assert !Wire.valid(new byte[]{2,0});
        assert !Wire.valid(new byte[]{-1});
        assert Wire.valid(new byte[]{4});
        Walk w = new Walk(root,id,1730000000);
        for (int i=1; i<=3; ++i) {
            for (int j=0; j<50; ++j) {
                long t = ((i-1)*50L+j)*20_000_000L;
                w.sample(1,t,0,0,j % 25 == 5 ? 14f : 9.8f);
                w.sample(4,t,1,2,3);
            }
            w.tick(i, 22+i*0.00005, 114, i == 1 ? 99 : 5, 2.5f, 0.2f);
        }
        assert w.steps == 6 && Math.round(w.meters) == 6;
        Files.write(root.toPath().resolve("status"), Wire.status(87,0,w));
        w.tick(4, 30, 120, 5, 1);
        assert !w.fix && w.lat==0 && w.lon==0;
        w.tick(5, 0,0,0,0);
        w.close();
        assert new File(w.folder,"imu.bin").length() == 300*21;
        byte[] raw = Files.readAllBytes(new File(w.folder,"walk.dwck").toPath());
        byte[] list = Walk.pending(root);
        assert list.length == 25;
        Files.write(root.toPath().resolve("list"), Wire.frame(16,0,0,1,list,0,list.length));
        int n = (raw.length+30)/31;
        for (int i=0;i<n;i++) Files.write(root.toPath().resolve("chunk"+i),
            Wire.frame(32,id,i,n,raw,i*31,Math.min(31,raw.length-i*31)));
        Files.write(root.toPath().resolve("ack"), Wire.frame(33,id,0,1,Wire.buffer(5).put((byte)4).putInt(raw.length).array(),0,5));
        new File(w.folder,"synced").createNewFile();
        assert Walk.pending(root).length == 1;
        File recovery = Walk.directory(root,100);
        assert recovery.mkdir();
        byte[] journal = Files.readAllBytes(new File(w.folder,"walk.part").toPath());
        Wire.wrap(journal).putInt(100);
        Files.write(recovery.toPath().resolve("walk.part"),Arrays.copyOf(journal,journal.length-2));
        Walk.finish(recovery);
        assert new File(recovery,"walk.dwck").length() == raw.length - 16;
        File resume = Walk.directory(root,101);
        assert resume.mkdir();
        Wire.wrap(journal).putInt(101);
        Files.write(resume.toPath().resolve("walk.part"), Arrays.copyOf(journal,journal.length-3));
        Files.write(resume.toPath().resolve("imu.bin"), new byte[23]);
        assert new File(resume,"watch").createNewFile();
        try (Walk continued = Walk.resume(root,101)) {
            assert continued.seconds == 4 && continued.steps == 6 && continued.meters == 6;
            continued.sample(4,8_000_000_000L,1,2,3);
            continued.tick(8,0,0,0,0);
        }
        assert (Files.readAllBytes(resume.toPath().resolve("walk.dwck"))[5] & 4) == 4;
        assert new File(resume,"imu.bin").length() == 42;
        assert new File(resume,"walk.dwck").length() == raw.length;
        try { Walk.resume(root,101); throw new AssertionError("Reopened completed session"); }
        catch (IOException expected) {}
        try (Walk mix = new Walk(root,102,1730000000)) {
            for (int i=1; i<=30; ++i) {
                for (int j=0; j<50; ++j) {
                    long t = ((i-1)*50L+j)*20_000_000L;
                    mix.sample(1,t,0,0,i<=20 && j%25==5 ? 14f : 9.81f);
                    mix.sample(4,t,0,0,0);
                }
                boolean locked = i>5 && i<=10 || i>15;
                mix.tick(i, 22+(i>20 ? 0.00005 : 0),114,locked ? 12 : 0,1,0.2f);
                if (i==5) assert mix.estimated && !mix.fix && mix.meters>3 && mix.lat==0;
                if (i==20) assert mix.accuracyByte==24;
            }
            assert Math.abs(mix.meters-17.6)<0.01 : mix.meters;
            assert mix.steps==40 && mix.lat==220000000;
        }
        try (Walk gait = new Walk(root,103,1730000000)) {
            for (int t=1;t<=22;t++) {
                for (int j=0;j<50;j++) {
                    long ns=(t*50L+j)*20_000_000L;
                    gait.sample(1,ns,0,0,j%25==0 ? 14:9.81f);
                    gait.sample(4,ns,0,0,t==22 ? 7 : 0);
                }
                boolean fix = t<=12 || t==15;
                gait.orientation(0,0,fix ? 5 : Float.NaN,1.2f,0.1f);
                gait.tick(t,22+t*0.00001,114,fix?5:0,1.2f,0.1f);
            }
            assert gait.stride(0)>0.38 && gait.stride(1)==0.72;
            assert gait.activity==4 && gait.steps==42;
        }
        try (Walk slow = new Walk(root,104,1730000000)) {
            slow.loadStrides(0.5,0.8);
            for (int i=1;i<=5;i++) {
                slow.sample(1,i*1000000000L,0,0,9.8f);
                slow.sample(1,i*1000000000L+1,0,0,14);
                slow.tick(i,0,0,0,0);
            }
            assert slow.steps==4 && slow.meters==2;
        }
        try (Walk harness = new Walk(root,105,1730000000)) {
            for (int t=1;t<=20;t++) {
                for (int j=0;j<50;j++) {
                    long ns=((t-1)*50L+j)*20_000_000L;
                    harness.sample(1,ns,0,0,j%13==3 ? 17:9.81f);
                    harness.sample(4,ns,j%12<6 ? 6:-6,0,0);
                }
                boolean gps = t%2==0;
                harness.tick(t,22+t*0.000008,114,gps?4:0,0.8f,0.2f);
                if (t==1) assert harness.activity==4;
                else assert harness.activity==1;
            }
            assert harness.steps==76 && harness.stride(0)<0.34 && harness.stride(1)==0.72;
            assert harness.meters > 15 && harness.meters < 23;
            double prior=harness.meters;
            for (int t=21;t<=24;t++) {
                for (int j=0;j<50;j++) {
                    long ns=((t-1)*50L+j)*20_000_000L;
                    harness.sample(1,ns,0,0,j%13==3 ? 17:9.81f);
                    harness.sample(4,ns,j%12<6 ? 7:-7,0,0);
                }
                harness.tick(t,22.00016,114,5,0,0.1f);
                assert harness.activity==4 && harness.meters==prior;
            }
        }
        GaitSimulation.run(root);
        System.out.println("Java OK: harness motion, stop, intermittent calibration, resume, CRC, controls, steps, GNSS rejection, raw samples, ACK, interrupted journal");
    }
}
