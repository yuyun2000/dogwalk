package com.yunxuanwu.dogwalk.collar;

import java.io.*;
import java.nio.ByteBuffer;
import java.nio.file.*;
import java.util.Locale;

// Offline only. Preserve the original, already filtered coordinates. A missing
// speed is unknown, never evidence of standing still. No owner data is used.
public final class Replay {
    public static void main(String[] args) throws Exception {
        if (args.length != 3) throw new IllegalArgumentException("DWCK IMU private-output-directory");
        byte[] raw = Files.readAllBytes(Paths.get(args[0]));
        ByteBuffer log = Wire.wrap(raw);
        if (raw.length < 42 || log.getInt(0) != 0x4b435744 || log.get(4) != 1 ||
            log.getInt(raw.length - 4) != Wire.crc32(raw, raw.length - 4))
            throw new IOException("Invalid DWCK");
        int sid = log.getInt(8), count = Short.toUnsignedInt(log.getShort(36));
        if (count == 0 || count > Walk.LIMIT || raw.length != 42 + count * 16)
            throw new IOException("Invalid length");
        Path output = Paths.get(args[2]);
        Path source = Paths.get(args[1]);
        if (Files.size(source) == 0 || Files.size(source) % 21 != 0) throw new IOException("Incomplete IMU");
        Walk walk = new Walk(Files.createTempDirectory(output, "replay-").toFile(), sid, log.getInt(12));
        int shake = 0;
        double recovered = 0;
        try (DataInputStream input = new DataInputStream(new BufferedInputStream(Files.newInputStream(source)));
             Walk recording = walk) {
            byte[] row = new byte[21];
            ByteBuffer sample = Wire.wrap(row);
            long remaining = Files.size(source) / 21;
            input.readFully(row);
            for (int i = 0; i < count; i++) {
                int p = 38 + i * 16;
                int second = Short.toUnsignedInt(log.getShort(p));
                if (second != i + 1) throw new IOException("Replay needs continuous 1 Hz bins");
                while (remaining > 0 && sample.getLong(1) < second * 1_000_000_000L) {
                    int kind = sample.get(0);
                    if (kind != 1 && kind != 4) throw new IOException("Unknown sensor");
                    walk.sample(kind, sample.getLong(1), sample.getFloat(9), sample.getFloat(13), sample.getFloat(17));
                    if (--remaining > 0) input.readFully(row);
                }
                float speed = Short.toUnsignedInt(log.getShort(p + 10)) / 100f;
                // 0.4 stored accepted speeds but not their uncertainties. Use the
                // largest permissible error from its acceptance rule, rounded down.
                float error = speed > 0 ? Math.min(1.5f, Math.max(0.35f, speed / 2)) : Float.NaN;
                float accuracy = (log.get(p + 15) & 1) == 0 ? 0 : (log.get(p + 12) & 255) * 0.5f;
                double before = walk.meters;
                walk.tick(second, log.getInt(p + 2) * 1e-7, log.getInt(p + 6) * 1e-7, accuracy, speed, error);
                if (log.get(p + 13) == 4) recovered += walk.meters - before;
                if (walk.activity == 4) shake++;
            }
            if (remaining > 200 || walk.seconds != log.getInt(16) ||
                    Math.abs(sample.getLong(1) / 1e9 - walk.seconds) > 2) throw new IOException("IMU duration mismatch");
        }
        byte[] result = Files.readAllBytes(walk.folder.toPath().resolve("walk.dwck"));
        ByteBuffer replay = Wire.wrap(result);
        // Bit 4 denotes an offline replay. It is never sent as a BLE session.
        result[5] = (byte)(raw[5] | 8 | 16 | 32);
        for (int i = 0; i < count; i++) {
            int p = 38 + i * 16;
            System.arraycopy(raw, p + 2, result, p + 2, 8);
            result[p + 12] = raw[p + 12];
            result[p + 15] = (byte)((result[p + 15] & 0xe8) | (raw[p + 15] & 0x11));
            if ((raw[p + 15] & 16) != 0) result[p + 15] |= 8;
        }
        replay.putInt(result.length - 4, Wire.crc32(result, result.length - 4));
        Files.write(output.resolve("collar-replay-" + Integer.toUnsignedString(sid) + ".dwck"),
            result, StandardOpenOption.CREATE_NEW);
        System.out.printf(Locale.ROOT, "Replay %.2f m, %d peaks, %d shake seconds, %.2f m in old shake bins, stride %.3f%n",
            walk.meters, walk.steps, shake, recovered, walk.stride(0));
    }
}
