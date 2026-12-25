package com.yunxuanwu.dogwalk.collar;

import java.nio.ByteBuffer;
import java.util.Arrays;
import java.nio.ByteOrder;
import java.util.zip.CRC32;

final class Wire {
    // 00 = remove. 01 = a printable, dialable number, at most 17 bytes including the opcode.
    static String finderNumber(byte[] packet) {
        if (packet == null || packet.length == 0) return null;
        if (packet[0] == 0 && packet.length == 1) return "";
        if (packet[0] != 1 || packet.length < 8 || packet.length > 17) return null;
        String value = new String(packet, 1, packet.length - 1, java.nio.charset.StandardCharsets.US_ASCII);
        return value.matches("[+]?[0-9]{7,15}") ? value : null;
    }
    static ByteBuffer buffer(int n) { return wrap(new byte[n]); }
    static ByteBuffer wrap(byte[] bytes) { return ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN); }
    static int crc16(byte[] bytes, int length) {
        int crc = 0xffff;
        for (int i = 0; i < length; ++i) {
            crc ^= (bytes[i] & 255) << 8;
            for (int j = 0; j < 8; ++j)
                crc = ((crc << 1) ^ ((crc & 0x8000) == 0 ? 0 : 0x1021)) & 0xffff;
        }
        return crc;
    }
    static int crc32(byte[] bytes, int length) {
        CRC32 crc = new CRC32();
        crc.update(bytes, 0, length);
        return (int)crc.getValue();
    }
    static byte[] frame(int type, int id, int seq, int total, byte[] bytes, int offset, int size) {
        ByteBuffer b = buffer(13 + size);
        b.put((byte)type).putInt(id).putShort((short)seq).putShort((short)total)
            .putShort((short)size).put(bytes, offset, size);
        b.putShort((short)crc16(b.array(), b.position()));
        return b.array();
    }
    static byte[] status(int battery, int count, Walk w) {
        ByteBuffer b = buffer(32);
        b.put((byte)1).put((byte)(w == null ? 0 : 1)).put((byte)battery)
            .put((byte)(w == null ? 0 : w.fix ? 2 : 1)).put((byte)0).put((byte)(w == null ? 255 : w.accuracyByte))
            .put((byte)(w == null ? 0 : w.activity)).put((byte)count);
        if (w != null) b.putInt(w.id).putInt(w.seconds).putInt((int)Math.round(w.meters))
            .putInt(w.lat).putInt(w.lon).putShort((short)w.speed).putShort((short)w.sprints);
        return b.array();
    }
    // Bind each command to a single read on this connection. No owner key on the watch channel.
    static byte[] challenge(byte[] key) {
        try {
            byte[] value = Arrays.copyOf(java.security.MessageDigest.getInstance("SHA-256").digest(key), 20);
            byte[] nonce = new byte[12];
            new java.security.SecureRandom().nextBytes(nonce);
            System.arraycopy(nonce, 0, value, 8, nonce.length);
            return value;
        } catch (java.security.GeneralSecurityException e) { throw new IllegalStateException(e); }
    }
    static boolean authorized(byte[] key, byte[] challenge, byte[] packet) {
        if (key == null || challenge == null || (packet.length != 20 && packet.length != 24) ||
            (packet[0] != 2 && packet[0] != 3) || wrap(packet).getInt(1) == 0) return false;
        try {
            javax.crypto.Mac mac = javax.crypto.Mac.getInstance("HmacSHA256");
            mac.init(new javax.crypto.spec.SecretKeySpec(key, "HmacSHA256"));
            mac.update(challenge);
            mac.update(packet, 0, packet.length - 15);
            return java.security.MessageDigest.isEqual(Arrays.copyOf(mac.doFinal(), 15),
                Arrays.copyOfRange(packet, packet.length - 15, packet.length));
        } catch (java.security.GeneralSecurityException e) { return false; }
    }
    static boolean valid(byte[] command) {
        if (command.length == 13 && command[0] == 9) return true;
        int[] lengths = {0,5,17,5,1,9,5};
        return command.length > 0 && command[0] > 0 && command[0] < lengths.length
            && lengths[command[0]] == command.length;
    }
}
