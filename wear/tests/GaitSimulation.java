package com.yunxuanwu.dogwalk.collar;

import java.io.File;
import java.nio.file.Files;
import java.util.Random;

// Deterministic stress signals, not labeled animal observations. The sensor
// rotates with the harness. Gravity, vertical impacts, lateral sway and noise
// are rotated together, without changing the time of a footfall.
final class GaitSimulation {
    private static void sample(Walk walk, int type, long time, double angle,
                               double x, double y, double z) throws Exception {
        double c = Math.cos(angle), s = Math.sin(angle);
        double a = c*x - s*z, b = c*z + s*x;
        walk.sample(type, time, (float)(c*a - s*y), (float)(s*a + c*y), (float)b);
    }

    static void run(File root) throws Exception {
        for (int trial=0; trial<12; trial++) {
            Random random = new Random(31415 + trial);
            double angle = trial * Math.PI / 6;
            double phase = random.nextDouble();
            Walk walk = new Walk(root, 200+trial, 1730000000);
            double before = 0;
            try (Walk open = walk) {
                for (int t=1; t<=48; t++) {
                    boolean rest = t<=4 || t==23 || t>=46;
                    boolean shake = t>=24 && t<=27;
                    boolean slow = t>=5 && t<=12;
                    boolean harmonic = t>=28 && t<=33;
                    boolean sprint = t>=42 && t<=45;
                    double hz = slow ? 1.9 : harmonic ? 2.55 : 3.2 + (trial%4)*0.15;
                    for (int j=0; j<50; j++) {
                        long ns = ((t-1)*50L+j)*20_000_000L + random.nextInt(300_000);
                        phase += 2*Math.PI*hz*(1 + 0.035*random.nextGaussian())/50;
                        double swing = Math.sin(phase), impact = Math.cos(phase);
                        double z = rest || shake ? 0 : slow ? 4*impact :
                            harmonic ? 4*impact + 9*Math.cos(2*phase) : 10*impact + 2*Math.cos(2*phase);
                        double roll = rest ? 0 : shake ? 10*Math.sin(phase*2) :
                            (slow ? 1 : 4)*swing;
                        double sway = rest || shake ? 0 : 1.8*swing;
                        sample(walk,1,ns,angle,sway,0.3*random.nextGaussian(),9.81+z+0.3*random.nextGaussian());
                        if (t!=36) sample(walk,4,ns,angle,roll,0.04*random.nextGaussian(),sway);
                    }
                    boolean fix = sprint || t==37;
                    walk.tick(t,22,114,fix?5:0,sprint?5:0,0.1f);
                    if (rest || shake || t==37) assert walk.meters==before : t;
                    if (rest) assert walk.activity==0;
                    if (shake) assert walk.activity==4;
                    if (slow || harmonic || t==36 || t==37) assert walk.activity<2 : t;
                    if (t>=15 && t<=22) {
                        assert walk.activity==2 : trial+" at "+t;
                        assert walk.meters-before <= 5*0.38+1e-6;
                    }
                    if (sprint) assert walk.activity==3;
                    before=walk.meters;
                }
            }
            byte[] rows=Files.readAllBytes(new File(walk.folder,"walk.dwck").toPath());
            for (int t=15;t<=22;t++) assert rows[38+(t-1)*16+13]==2;
            assert walk.sprints==1;
        }
        System.out.println("Gait simulation OK: 12 noisy mount/phase cases, rest, walk, run without GPS, stop, shake, harmonic, gyro loss, still fix, sprint");
    }
}
