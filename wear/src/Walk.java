package com.yunxuanwu.dogwalk.collar;

import java.io.*;
import java.nio.ByteBuffer;
import java.nio.file.Files;
import java.util.Arrays;
import java.util.Comparator;
import java.util.Locale;

// The append-only journal survives process death. Raw IMU streams never enter BLE packets.
final class Walk implements Closeable {
    static final int LIMIT = 8 * 3600;
    final int id, start;
    final File folder;
    boolean watchOwned;
    final FileOutputStream journal;
    final BufferedOutputStream imu;
    private final ByteBuffer sample = Wire.buffer(21);
    int seconds, lat, lon, speed, activity, sprints, steps;
    double meters;
    boolean fix;
    private final Gait motion = new Gait();
    private int peaks;
    private long lastPeak = -500_000_000L;
    private boolean raised;
    // Cadence is a proxy until a sustained, accurate GNSS segment calibrates it.
    private double gyroEnergy, accelEnergy, gyroX, gyroY, gyroZ;
    private final double[] calibrationMeters = new double[2];
    private final int[] calibrationSteps = new int[2], lastCalibration = {-60, -60};
    private final double[] stride = {0.38, 0.72};
    private int previousPeakSecond = -10, previousPeakCount, lastRun = -10;
    private int lastCadence = -10;
    int intensity;
    private double heading = Double.NaN, courseOffset, north, east;
    private int courseSecond = -100;
    private static final int PROJECTED = 16;
    void orientation(double radians, float bearing, float uncertainty, float speed, float error) {
        heading = radians;
        if (Double.isFinite(radians) && Float.isFinite(bearing) && uncertainty >= 0 && uncertainty <= 18
                && speed >= 1.0 && speed <= 15 && error >= 0 && error <= 0.5) {
            courseOffset = Math.toRadians(bearing) - radians;
            courseSecond = seconds;
        }
    }
    void loadStrides(double slow, double fast) {
        if (slow >= 0.18 && slow <= 0.95) stride[0] = slow;
        if (fast >= 0.32 && fast <= 1.65) stride[1] = fast;
    }
    double stride(int index) { return stride[index]; }
    private int accelSamples, gyroSamples, lastFix = -1;
    private double smoothLat, smoothLon;
    int accuracyByte = 255;
    boolean estimated;
    private static final int ESTIMATE = 8;

    Walk(File root, int id, int start) throws IOException {
        this.id = id;
        this.start = start;
        folder = directory(root, id);
        if (id == 0 || !folder.mkdir()) throw new IOException("会话编号已存在或空间不足");
        journal = new FileOutputStream(new File(folder, "walk.part"));
        try {
            journal.write(Wire.buffer(8).putInt(id).putInt(start).array());
            imu = new BufferedOutputStream(new FileOutputStream(new File(folder, "imu.bin")));
        } catch (IOException e) { journal.close(); throw e; }
    }

    // Reconstruct a monotonic origin only for a persisted, unfinished walk.
    static long recoveredOrigin(long uptime, long oldOrigin, boolean sameBoot, long wallNow, long wallStart) {
        long elapsed = sameBoot ? (uptime - oldOrigin) / 1_000_000L : wallNow - wallStart;
        if (elapsed < 0 || elapsed >= LIMIT * 1000L || (!sameBoot && wallStart <= 0))
            throw new IllegalArgumentException("Expired or invalid walk");
        return sameBoot ? oldOrigin : uptime - elapsed * 1_000_000L;
    }

    static Walk resume(File root, int id) throws IOException {
        File folder = directory(root, id);
        if (id == 0 || new File(folder, "walk.dwck").exists()) throw new IOException("Closed walk");
        File part = new File(folder, "walk.part");
        if (part.length() < 8 || part.length() > 8 + LIMIT * 20) throw new IOException("Invalid journal");
        ByteBuffer journal = Wire.wrap(Files.readAllBytes(part.toPath()));
        if (journal.getInt() != id) throw new IOException("Wrong journal");
        int start = journal.getInt();
        try (RandomAccessFile log = new RandomAccessFile(part, "rw");
             RandomAccessFile imu = new RandomAccessFile(new File(folder, "imu.bin"), "rw")) {
            log.setLength(8 + (journal.remaining()/20)*20);
            imu.setLength(imu.length()/21*21);
        }
        return new Walk(folder, id, start, journal);
    }
    private Walk(File folder, int id, int start, ByteBuffer rows) throws IOException {
        this.id = id;
        this.start = start;
        this.folder = folder;
        while (rows.remaining() >= 20) {
            int pos = rows.position();
            seconds = Short.toUnsignedInt(rows.getShort(pos));
            int state = rows.get(pos+13) & 255;
            if (state == 3 && activity != 3) ++sprints;
            activity = state;
            steps += rows.get(pos+14) & 255;
            estimated |= (rows.get(pos+15) & ESTIMATE) != 0;
            rows.position(pos+16);
            meters = rows.getInt();
        }
        journal = new FileOutputStream(new File(folder, "walk.part"), true);
        try {
            imu = new BufferedOutputStream(new FileOutputStream(new File(folder, "imu.bin"), true));
        } catch (IOException e) { journal.close(); throw e; }
    }

    static File directory(File root, int id) {
        return new File(root, String.format(Locale.ROOT, "%08x", id));
    }

    void sample(int type, long nanos, float x, float y, float z) throws IOException {
        if (nanos < 0) return;
        sample.clear();
        sample.put((byte)type).putLong(nanos).putFloat(x).putFloat(y).putFloat(z);
        imu.write(sample.array());
        motion.add(type, nanos, x, y, z);
        if (type == 4) {
            gyroSamples++;
            gyroX += x; gyroY += y; gyroZ += z;
            gyroEnergy += x*x + y*y + z*z;
        }
        if (type != 1) return;
        // Conservative, uncalibrated acceleration peak count; never use human step counters.
        double magnitude = Math.sqrt(x*x + y*y + z*z);
        accelSamples++;
        accelEnergy += (magnitude - 9.81) * (magnitude - 9.81);
        if (magnitude < 10.5) raised = false;
        if (!raised && magnitude > 12.3) {
            raised = true;
            if (nanos - lastPeak >= 160_000_000L) { ++peaks; lastPeak = nanos; }
        }
    }

    void tick(int dt, double latitude, double longitude, float accuracy, float mps) throws IOException {
        tick(dt, latitude, longitude, accuracy, mps, Float.NaN);
    }

    void tick(int dt, double latitude, double longitude, float accuracy, float mps,
              float speedError) throws IOException {
        if (dt <= seconds || dt > LIMIT) return;
        int elapsed = dt - seconds;
        seconds = dt;
        double rms = Math.sqrt(accelEnergy / Math.max(1, accelSamples));
        intensity = accelSamples < 10 ? 0 : Math.min(7, (int)Math.floor(rms / 1.5));
        boolean quiet = accelSamples >= 10 && accelEnergy < accelSamples * 0.30 * 0.30
            && (gyroSamples == 0 || gyroEnergy < gyroSamples * 0.12 * 0.12);
        boolean highRotation = gyroSamples >= 10 && gyroEnergy > gyroSamples * 4.0 * 4.0;
        // Repeated alternating rotation on a moving harness differs from an isolated
        // knock or a sustained spin. Keep raw cadence even after a rejected second.
        double net = gyroX*gyroX + gyroY*gyroY + gyroZ*gyroZ;
        boolean alternating = net < 0.36 * gyroEnergy * gyroSamples;
        boolean cadence = elapsed == 1 && accelSamples >= 20 && peaks >= 2 && peaks <= 5;
        boolean sustained = cadence && dt - lastCadence == 1;
        if (cadence) lastCadence = dt;
        accelSamples = gyroSamples = 0;
        accelEnergy = gyroEnergy = gyroX = gyroY = gyroZ = 0;

        fix = accuracy > 0 && accuracy <= 25 && Math.abs(latitude) <= 90
            && Math.abs(longitude) <= 180 && (latitude != 0 || longitude != 0);
        boolean reliableSpeed = fix && mps >= 0 && mps <= 18 && speedError >= 0
            && speedError <= Math.min(1.5, Math.max(0.35, mps * 0.5));
        boolean walkingSpeed = reliableSpeed && mps >= 0.45 && mps > 1.5 * speedError;
        boolean stopped = reliableSpeed && mps < 0.2 && speedError <= 0.2;
        boolean shaking = highRotation && !(cadence && alternating && rms >= 1.2 &&
            (walkingSpeed || (sustained && !stopped)));
        if (quiet || shaking || stopped) peaks = 0;
        boolean rhythmic = peaks > 0 && previousPeakSecond == dt - 1;
        boolean slowPair = peaks == 1 && rhythmic;
        int lastPeaks = previousPeakCount;
        previousPeakCount = peaks;
        if (peaks > 0) previousPeakSecond = dt;

        boolean moving = !quiet && !shaking && (peaks >= 1 ||
            walkingSpeed ||
            (fix && accuracy <= 8 && mps >= 0.65 && mps <= 18));
        // Never bridge a long gap. Poor fixes are downweighted, not summed as path lengths.
        if (fix && lastFix >= 0 && dt - lastFix <= 6) {
            double dx = (longitude - smoothLon) * Math.cos(Math.toRadians(latitude));
            double d = 111195 * Math.hypot(latitude - smoothLat, dx);
            int gap = dt - lastFix;
            double limit = (reliableSpeed ? Math.max(2, mps + 2) : 8) * gap + accuracy;
            if (d > limit) fix = false;
            else {
                double gain = moving ? Math.min(0.85, 4.5 / accuracy) : 0;
                if (accuracy + 3 < accuracyByte / 2.0) gain = Math.max(0.5, gain);
                smoothLat += gain * (latitude - smoothLat);
                smoothLon += gain * (longitude - smoothLon);
            }
        } else if (fix) {
            smoothLat = latitude;
            smoothLon = longitude;
        }
        if (fix) {
            lastFix = dt;
            north = east = 0;
        }
        lat = fix ? (int)Math.round(smoothLat * 1e7) : 0;
        lon = fix ? (int)Math.round(smoothLon * 1e7) : 0;
        // Legacy readers convert this field back to metres by multiplying by 0.5.
        accuracyByte = fix ? Math.max(1, Math.round(accuracy * 2)) : 255;
        boolean useSpeed = fix && reliableSpeed && moving && mps >= 0.35 && mps > speedError;
        speed = useSpeed ? Math.round(mps * 100) : 0;
        int previous = activity;
        // High peak counts also occur at walking speed. Carry a measured run
        // through brief dropouts only, not every four-peak second.
        if (speed >= 220) lastRun = dt;
        boolean fastStride = speed >= 220 || (!useSpeed && dt - lastRun <= 3
            && peaks >= 4 && lastPeaks >= 3 && rhythmic);
        // IMU evidence changes the label only. Never infer a longer stride,
        // a sprint or a measured speed from the frequency of body motion.
        boolean runPattern = motion.running(dt, rms, sustained && alternating && !shaking
            && !stopped && (!reliableSpeed || mps >= 1.25));
        activity = shaking ? 4 : speed >= 450 ? 3 : fastStride || runPattern ? 2 :
            speed >= 35 || peaks >= 2 || slowPair ? 1 : 0;
        if (activity == 3 && previous != 3) ++sprints;
        int delta = activity == 0 ? 0 : Math.min(255, peaks);
        steps += delta;
        // Each one-second bin has exactly one source. Never extrapolate across process death.
        boolean fallback = !useSpeed && delta > 0;
        double before = meters;
        int gait = fastStride ? 1 : 0;
        if (useSpeed) {
            meters += mps;
            if (elapsed == 1 && accuracy <= 8 && speedError <= 0.8 && delta >= 2 && delta <= 5
                    && mps >= 0.6 && mps <= 7) {
                // Only add matched speed/peak pairs. A single missing speed sample
                // must not discard all prior evidence or add its time to a fix.
                if (dt - lastCalibration[gait] > 30) {
                    calibrationSteps[gait] = 0;
                    calibrationMeters[gait] = 0;
                }
                lastCalibration[gait] = dt;
                calibrationMeters[gait] += mps;
                calibrationSteps[gait] += delta;
                if (calibrationSteps[gait] >= 20) {
                    double observed = calibrationMeters[gait] / calibrationSteps[gait];
                    if (observed >= (fastStride ? 0.32 : 0.18) && observed <= (fastStride ? 1.65 : 0.95))
                        stride[gait] += 0.3 * (observed - stride[gait]);
                    calibrationSteps[gait] = 0;
                    calibrationMeters[gait] = 0;
                }
            }
        } else if (fallback) {
            meters += delta * stride[gait];
            estimated = true;
        }
        peaks = 0;
        // Store temporary estimates only in the journal. A later verified fix must close the gap.
        boolean predict = !fix && elapsed == 1 && fallback && lastFix >= 0 && dt - lastFix <= 5
            && dt - courseSecond <= 10 && Double.isFinite(heading) && Math.abs(smoothLat) < 85;
        int y = lat, x = lon;
        if (predict) {
            north += (meters - before) * Math.cos(heading + courseOffset);
            east += (meters - before) * Math.sin(heading + courseOffset);
            y = (int)Math.round((smoothLat + north / 111195) * 1e7);
            x = (int)Math.round((smoothLon + east / (111195 * Math.cos(Math.toRadians(smoothLat)))) * 1e7);
        }
        heading = Double.NaN;
        ByteBuffer row = Wire.buffer(20);
        row.putShort((short)dt).putInt(y).putInt(x).putShort((short)speed)
            .put((byte)accuracyByte).put((byte)activity).put((byte)delta)
            .put((byte)((fix ? 1 : 0) | (fallback ? ESTIMATE : 0) | (predict ? PROJECTED : 0) | (intensity << 5)))
            .putInt((int)Math.round(meters));
        journal.write(row.array());
        imu.flush();
    }

    @Override public void close() throws IOException {
        try (FileOutputStream out = journal; BufferedOutputStream raw = imu) {
            raw.flush();
            out.getFD().sync();
        }
        finish(folder);
    }

    // Linear endpoint correction is allowed only between two accurate fixes.
    // Bit 4 keeps reconstructed points distinguishable from GPS throughout transfer.
    private static void closeGaps(ByteBuffer data, int count) {
        for (int i = 0; i < count; i++) {
            int p = 8 + i*20;
            if ((data.get(p+15) & PROJECTED) == 0) continue;
            int first = p;
            while (i+1 < count && (data.get(p+35) & PROJECTED) != 0) { i++; p += 20; }
            int a = first-20, b = p+20;
            boolean ok = a >= 8 && i+1 < count && b-a <= 120
                && (data.get(a+15)&1) != 0 && (data.get(b+15)&1) != 0
                && (data.get(a+12)&255) <= 20 && (data.get(b+12)&255) <= 20
                && Short.toUnsignedInt(data.getShort(b)) - Short.toUnsignedInt(data.getShort(a)) == (b-a)/20;
            double dy = 0, dx = 0;
            if (ok) {
                dy = (double)data.getInt(b+2) - data.getInt(p+2);
                dx = (double)data.getInt(b+6) - data.getInt(p+6);
                ok = Math.hypot(dy, dx * Math.cos(Math.toRadians(data.getInt(a+2)*1e-7))) * 0.0111195 <= 6;
            }
            for (int k=first; k<=p; k+=20) {
                double weight = (double)(k-a)/(b-a);
                data.putInt(k+2, ok ? (int)Math.round(data.getInt(k+2)+dy*weight) : 0);
                data.putInt(k+6, ok ? (int)Math.round(data.getInt(k+6)+dx*weight) : 0);
                if (ok) data.put(k+12, (byte)32);
                else data.put(k+15, (byte)(data.get(k+15) & ~PROJECTED));
            }
        }
    }

    // The display can show a provisional gait. Confirm IMU-only runs in the
    // completed file using adjacent seconds, never across a pause or restart.
    private static void confirmRuns(ByteBuffer rows, int count) {
        for (int i=0; i<count; i++) {
            int p = 8 + i*20;
            if (rows.get(p+13) != 2 || rows.getShort(p+10) >= 220) continue;
            int time = Short.toUnsignedInt(rows.getShort(p));
            boolean before = i > 0 && rows.get(p-7) == 2 && rows.getShort(p-20) == time-1;
            boolean after = i+1 < count && rows.get(p+33) == 2 && rows.getShort(p+20) == time+1;
            if (!before && !after) rows.put(p+13, (byte)1);
        }
    }

    static void finish(File folder) throws IOException {
        File file = new File(folder, "walk.part");
        if (!file.isFile() || new File(folder, "walk.dwck").exists()) return;
        if (file.length() < 28 || file.length() > 8 + LIMIT * 20) return;
        ByteBuffer src = Wire.wrap(Files.readAllBytes(file.toPath()));
        int id = src.getInt(), start = src.getInt(), n = src.remaining() / 20;
        closeGaps(src, n);
        confirmRuns(src, n);
        ByteBuffer dst = Wire.buffer(42 + 16*n);
        dst.position(38);
        int[] times = new int[4];
        int elapsed = 0, meters = 0, maxSpeed = 0, sprint = 0, prev = 0;
        boolean gps = false;
        for (int i=0; i<n; i++) {
            int pos = src.position();
            int dt = Short.toUnsignedInt(src.getShort(pos));
            int state = src.get(pos+13) & 255;
            if (dt <= elapsed || state > 4) throw new IOException("记录损坏");
            // Never stretch the first movement after a process interruption across the gap.
            if (state < 4) times[state]++;
            elapsed = dt;
            if (state == 3 && prev != 3) ++sprint;
            prev = state;
            maxSpeed = Math.max(maxSpeed, Short.toUnsignedInt(src.getShort(pos+10)));
            gps |= (src.get(pos+15) & 1) != 0;
            dst.put(src.array(), pos, 16);
            src.position(pos+16);
            meters = src.getInt();
        }
        dst.position(0);
        dst.putInt(0x4b435744).put((byte)1).put((byte)(32 | 8 | (gps ? 2 : 0) | (new File(folder, "watch").exists() ? 4 : 0))).putShort((short)0)
            .putInt(id).putInt(start).putInt(elapsed).putInt(meters);
        for (int t : times) dst.putShort((short)t);
        dst.putShort((short)sprint).putShort((short)maxSpeed).putShort((short)n);
        dst.putInt(dst.capacity()-4, Wire.crc32(dst.array(), dst.capacity()-4));
        File tmp = new File(folder, "walk.tmp");
        try (FileOutputStream out = new FileOutputStream(tmp)) {
            out.write(dst.array());
            out.getFD().sync();
        }
        if (!tmp.renameTo(new File(folder, "walk.dwck"))) throw new IOException("保存失败");
    }

    static File[] folders(File root) {
        File[] files = root.listFiles(f -> f.isDirectory() && f.getName().matches("[0-9a-f]{8}"));
        if (files == null) return new File[0];
        Arrays.sort(files, Comparator.comparingLong(File::lastModified));
        return files;
    }

    // Only outstanding sessions are listed. ACK marks them, keeping raw data for local export.
    static byte[] pending(File root) throws IOException {
        ByteBuffer b = Wire.buffer(1 + 24 * 255);
        b.position(1);
        for (File folder : folders(root)) {
            File file = new File(folder, "walk.dwck");
            if (!file.isFile() || new File(folder, "synced").exists()) continue;
            byte[] h = new byte[38];
            try (DataInputStream input = new DataInputStream(new FileInputStream(file))) {
                input.readFully(h);
            }
            b.put(h, 8, 16).put(h, 36, 2).put(h, 32, 4).put(h[5]).put((byte)0);
            if (!b.hasRemaining()) break;
        }
        b.put(0, (byte)((b.position()-1)/24));
        return Arrays.copyOf(b.array(), b.position());
    }
}
