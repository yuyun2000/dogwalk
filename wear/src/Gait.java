package com.yunxuanwu.dogwalk.collar;

// Two seconds at the requested 50 Hz. No timers, allocations per sample,
// or assumption about the orientation of a securely mounted watch.
final class Gait {
    private static final int N = 100;
    private final Window accel = new Window(), gyro = new Window();
    private int lastEvidence = -10, consecutive;
    private static final class Window {
        private final double[] raw = new double[N*3], centered = new double[N*3];
        private int next, count;
        private long last = -1;
        void add(long time, float x, float y, float z) {
            long gap = time - last;
            if (last >= 0 && (gap < 15_000_000 || gap > 26_000_000)) count = 0;
            last = time;
            raw[next++] = x;
            raw[next++] = y;
            raw[next++] = z;
            if (next == raw.length) next = 0;
            if (count < N) count++;
        }
        boolean prepare(long now) {
            if (count < N || Math.abs(now - last) > 120_000_000) return false;
            for (int axis=0; axis<3; axis++) {
                double mean = 0;
                for (int i=axis; i<raw.length; i+=3) mean += raw[i];
                mean /= N;
                for (int i=axis; i<raw.length; i+=3)
                    centered[i] = raw[(next+i) % raw.length] - mean;
            }
            return true;
        }
        double correlation(int lag) {
            double cross = 0, a = 0, b = 0;
            for (int i=3*lag; i<centered.length; i++) {
                double x = centered[i], y = centered[i-3*lag];
                cross += x*y;
                a += x*x;
                b += y*y;
            }
            return cross / Math.sqrt(Math.max(1e-9, a*b));
        }
    }

    void add(int type, long time, float x, float y, float z) {
        (type == 1 ? accel : gyro).add(time, x, y, z);
    }

    // A fast step harmonic alone is common in ordinary walking. Compare
    // joint periodicity over fast, slow and higher-frequency alternatives.
    boolean running(int second, double rms, boolean eligible) {
        long now = second * 1_000_000_000L;
        if (!eligible || rms < 4 || !accel.prepare(now) || !gyro.prepare(now)) {
            lastEvidence = -10;
            consecutive = 0;
            return false;
        }
        double fast = 0, other = 0;
        for (int lag=7; lag<=26; lag++) {
            double a = accel.correlation(lag), g = gyro.correlation(lag);
            double score = 0.5 * (a + g);
            if (lag >= 12 && lag <= 16) {
                if (Math.min(a,g) >= 0.16) fast = Math.max(fast, score);
            } else other = Math.max(other, score);
        }
        boolean strong = rms >= 5.5 && fast >= 0.32 && fast > other;
        boolean recent = second - lastEvidence == 1;
        boolean hold = recent && consecutive >= 2 && fast >= 0.24 && fast >= other - 0.04;
        consecutive = strong ? (recent ? consecutive + 1 : 1) : 0;
        if (strong) lastEvidence = second;
        return strong || hold;
    }
}
