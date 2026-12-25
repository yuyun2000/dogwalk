package com.yunxuanwu.dogwalk.collar;

import android.bluetooth.*;
import android.bluetooth.le.*;
import android.content.Context;
import android.content.SharedPreferences;
import android.os.*;
import java.util.*;
import static android.bluetooth.BluetoothGattCharacteristic.*;

final class CollarRadio extends BluetoothGattServerCallback {
    interface Host {
        void radioState(String text);
        void radioFailed();
        void control(byte[] command);
        int watchCommand(int op, int sid, int token);
        byte[] status();
    }
    static UUID uuid(int n) {
        return UUID.fromString("d06a000" + n + "-4b7a-4d57-9c31-7a6f5e8b0001");
    }
    static final UUID CCC = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb");
    final Handler handler;
    final Host host;
    final BluetoothGattService service = new BluetoothGattService(uuid(1), BluetoothGattService.SERVICE_TYPE_PRIMARY);
    final BluetoothGattCharacteristic ctrl = new BluetoothGattCharacteristic(uuid(2),
        PROPERTY_WRITE | PROPERTY_WRITE_NO_RESPONSE, PERMISSION_WRITE_ENCRYPTED);
    final BluetoothGattCharacteristic status = output(3, true), data = output(4, false), steps = output(6, true);
    private final BluetoothGattCharacteristic grant = new BluetoothGattCharacteristic(uuid(7),
        PROPERTY_READ, PERMISSION_READ_ENCRYPTED);
    private final BluetoothGattCharacteristic remote = new BluetoothGattCharacteristic(uuid(8),
        PROPERTY_READ | PROPERTY_WRITE, PERMISSION_READ_ENCRYPTED | PERMISSION_WRITE_ENCRYPTED);
    private final BluetoothGattCharacteristic gait = new BluetoothGattCharacteristic(uuid(9),
        PROPERTY_READ, PERMISSION_READ_ENCRYPTED);
    private final BluetoothGattCharacteristic finder = new BluetoothGattCharacteristic(
        UUID.fromString("d06a000a-4b7a-4d57-9c31-7a6f5e8b0001"),
        PROPERTY_READ | PROPERTY_WRITE, PERMISSION_READ_ENCRYPTED | PERMISSION_WRITE_ENCRYPTED);
    private boolean isOwner(BluetoothDevice d) {
        return d.equals(peer) && syncedClock && d.getBondState() == BluetoothDevice.BOND_BONDED &&
            d.getAddress().equals(pairing.getString("owner", ""));
    }
    private final Map<BluetoothDevice, byte[]> challenges = new HashMap<>();
    private BluetoothGattServer server;
    private BluetoothLeAdvertiser advertiser;
    private BluetoothDevice peer;
    private BluetoothAdapter adapter;
    private SharedPreferences pairing;
    private final Map<BluetoothDevice, Integer> links = new HashMap<>();
    private boolean syncedClock;
    private int mtu = 23;
    private boolean busy;
    private byte[] liveSteps = new byte[8];
    private final Set<UUID> subscribed = new HashSet<>();
    private final ArrayDeque<Packet> queue = new ArrayDeque<>();
    private final AdvertiseCallback advertising = new AdvertiseCallback() {
        @Override public void onStartSuccess(AdvertiseSettings settings) {
            post(() -> { if (peer == null) host.radioState("等待主人连接"); });
        }
        @Override public void onStartFailure(int code) {
            post(host::radioFailed);
        }
    };
    private static BluetoothGattCharacteristic output(int id, boolean read) {
        BluetoothGattCharacteristic c = new BluetoothGattCharacteristic(uuid(id),
            PROPERTY_NOTIFY | (read ? PROPERTY_READ : 0), read ? PERMISSION_READ_ENCRYPTED : 0);
        c.addDescriptor(new BluetoothGattDescriptor(CCC, PERMISSION_READ_ENCRYPTED | PERMISSION_WRITE_ENCRYPTED));
        return c;
    }
    CollarRadio(Handler handler, Host host) {
        this.handler = handler;
        this.host = host;
    }
    void open(Context ctx) {
        BluetoothManager manager = ctx.getSystemService(BluetoothManager.class);
        pairing = ctx.getSharedPreferences("phone", Context.MODE_PRIVATE);
        adapter = manager.getAdapter();
        if (adapter == null || !adapter.isEnabled()) { host.radioState("请打开系统蓝牙"); return; }
        advertiser = adapter.getBluetoothLeAdvertiser();
        if (advertiser == null) { host.radioFailed(); return; }
        server = manager.openGattServer(ctx, this);
        service.addCharacteristic(ctrl);
        service.addCharacteristic(status);
        service.addCharacteristic(data);
        service.addCharacteristic(steps);
        service.addCharacteristic(grant);
        service.addCharacteristic(remote);
        service.addCharacteristic(gait);
        service.addCharacteristic(finder);
        if (server == null || !server.addService(service)) host.radioFailed();
    }
    void close() {
        try {
            if (advertiser != null) advertiser.stopAdvertising(advertising);
        } catch (RuntimeException ignored) { }
        try {
            if (server != null) server.close();
        } catch (RuntimeException ignored) { }
        server = null;
        links.clear();
        reset();
    }
    private void post(Runnable r) {
        handler.post(() -> {
            if (server == null) return;
            try { r.run(); }
            catch (RuntimeException e) { host.radioFailed(); }
        });
    }
    private void reset() {
        peer = null; busy = false; syncedClock = false; mtu = 23;
        subscribed.clear(); queue.clear();
    }
    @Override public void onServiceAdded(int result, BluetoothGattService s) {
        post(() -> {
            if (result != 0) { host.radioFailed(); return; }
            advertiser.startAdvertising(new AdvertiseSettings.Builder().setConnectable(true)
                .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_LOW_POWER).build(),
                new AdvertiseData.Builder().addServiceUuid(new ParcelUuid(uuid(1))).build(), advertising);
        });
    }
    @Override public void onConnectionStateChange(BluetoothDevice d, int result, int state) {
        post(() -> {
            if (state == BluetoothProfile.STATE_CONNECTED && result == 0) {
                // Wear OS can also have unrelated companion links. Only an encrypted
                // subscription to this service selects a controller.
                links.putIfAbsent(d, 23);
            } else {
                links.remove(d);
                challenges.remove(d);
                if (d.equals(peer)) {
                    reset();
                    host.radioState("等待重新连接");
                }
            }
        });
    }
    @Override public void onMtuChanged(BluetoothDevice d, int size) {
        post(() -> {
            links.put(d, size);
            if (d.equals(peer)) mtu = size;
        });
    }
    private boolean permitted(BluetoothDevice d) {
        if (peer != null) return d.equals(peer);
        String owner = pairing.getString("owner", "");
        if (owner.isEmpty() || owner.equals(d.getAddress())) return true;
        // Forgetting the original bond in system settings allows a replacement phone.
        return adapter.getRemoteDevice(owner).getBondState() == BluetoothDevice.BOND_NONE;
    }
    private void read(BluetoothDevice d, int id, int offset, byte[] bytes) {
        if (!permitted(d) || offset < 0 || offset > bytes.length) {
            server.sendResponse(d, id, BluetoothGatt.GATT_FAILURE, offset, null);
        } else {
            server.sendResponse(d, id, 0, offset, Arrays.copyOfRange(bytes, offset, bytes.length));
        }
    }
    @Override public void onDescriptorReadRequest(BluetoothDevice d, int id, int offset, BluetoothGattDescriptor desc) {
        post(() -> read(d, id, offset, new byte[]{(byte)(subscribed.contains(desc.getCharacteristic().getUuid()) ? 1 : 0), 0}));
    }
    private byte[] watchKey() {
        String owner = pairing.getString("owner", "");
        String value = pairing.getString("watchKey", "");
        if (owner.isEmpty() || value.isEmpty() ||
            adapter.getRemoteDevice(owner).getBondState() != BluetoothDevice.BOND_BONDED) return null;
        return Base64.getDecoder().decode(value);
    }
    private void rememberOwner(BluetoothDevice d) {
        if (d.getBondState() != BluetoothDevice.BOND_BONDED) return;
        if (d.getAddress().equals(pairing.getString("owner", "")) && watchKey() != null) return;
        byte[] key = new byte[32];
        new java.security.SecureRandom().nextBytes(key);
        challenges.clear();
        SharedPreferences.Editor prefs = pairing.edit();
        if (!d.getAddress().equals(pairing.getString("owner", ""))) prefs.remove("finder");
        prefs.putString("owner", d.getAddress())
            .putString("watchKey", Base64.getEncoder().encodeToString(key)).commit();
    }
    @Override public void onCharacteristicReadRequest(BluetoothDevice d, int id, int offset, BluetoothGattCharacteristic c) {
        post(() -> {
            if (c.getUuid().equals(finder.getUuid())) {
                if (isOwner(d)) read(d, id, offset, new byte[]{(byte)(pairing.contains("finder") ? 1 : 0)});
                else server.sendResponse(d, id, BluetoothGatt.GATT_FAILURE, offset, null);
                return;
            }
            if (c.getUuid().equals(remote.getUuid())) {
                byte[] key = watchKey();
                if (key == null || offset != 0) {
                    server.sendResponse(d, id, BluetoothGatt.GATT_FAILURE, offset, null);
                    return;
                }
                byte[] challenge = Wire.challenge(key);
                challenges.put(d, challenge);
                server.sendResponse(d, id, 0, 0, challenge);
            } else if (c.getUuid().equals(grant.getUuid())) {
                if (d.equals(peer) && syncedClock) rememberOwner(d);
                byte[] key = watchKey();
                if (key != null && d.equals(peer) && syncedClock &&
                    d.getAddress().equals(pairing.getString("owner", ""))) read(d, id, offset, key);
                else server.sendResponse(d, id, BluetoothGatt.GATT_FAILURE, offset, null);
            } else if (c.getUuid().equals(gait.getUuid())) read(d,id,offset,new byte[]{1});
            else read(d, id, offset, c.getUuid().equals(status.getUuid()) ? host.status() : liveSteps);
        });
    }
    @Override public void onDescriptorWriteRequest(BluetoothDevice d, int id, BluetoothGattDescriptor desc,
            boolean prepared, boolean response, int offset, byte[] value) {
        post(() -> {
            boolean ok = permitted(d) && !prepared && offset == 0 && CCC.equals(desc.getUuid())
                && value.length == 2 && value[1] == 0 && (value[0] == 0 || value[0] == 1);
            if (ok) {
                if (peer == null && value[0] == 1) {
                    peer = d;
                    mtu = links.getOrDefault(d, 23);
                }
                UUID uuid = desc.getCharacteristic().getUuid();
                if (value[0] == 1) subscribed.add(uuid); else subscribed.remove(uuid);
                if (subscribed.contains(status.getUuid()) && subscribed.contains(data.getUuid()))
                    host.radioState(mtu >= 35 ? "手机已连接" : "MTU 过小");
            }
            if (response) server.sendResponse(d, id, ok ? 0 : BluetoothGatt.GATT_FAILURE, 0, null);
        });
    }
    @Override public void onCharacteristicWriteRequest(BluetoothDevice d, int id, BluetoothGattCharacteristic c,
            boolean prepared, boolean response, int offset, byte[] bytes) {
        post(() -> {
            if (c.getUuid().equals(finder.getUuid())) {
                String number = response && !prepared && offset == 0 && isOwner(d) ? Wire.finderNumber(bytes) : null;
                boolean saved = number != null && (number.isEmpty() ? pairing.edit().remove("finder")
                    : pairing.edit().putString("finder", number)).commit();
                if (response) server.sendResponse(d, id, saved ? 0 : BluetoothGatt.GATT_FAILURE, offset, null);
                return;
            }
            if (c.getUuid().equals(remote.getUuid())) {
                byte[] challenge = challenges.remove(d);
                boolean valid = response && !prepared && offset == 0 && Wire.authorized(watchKey(), challenge, bytes);
                if (valid) {
                    int sid = Wire.wrap(bytes).getInt(1);
                    int current = host.watchCommand(bytes[0], sid, bytes.length == 24 ? Wire.wrap(bytes).getInt(5) : 0);
                    // Success means this SID has reached the requested state, even on retry.
                    valid = bytes[0] == 2 ? current == sid : current != sid;
                }
                if (response) server.sendResponse(d, id, valid ? 0 : BluetoothGatt.GATT_FAILURE, 0, null);
                return;
            }
            boolean ok = d.equals(peer) && !prepared && offset == 0 && c.getUuid().equals(ctrl.getUuid())
                && Wire.valid(bytes) && subscribed.contains(status.getUuid()) && subscribed.contains(data.getUuid())
                && (syncedClock || bytes[0] == 1);
            if (ok && bytes[0] == 1) {
                rememberOwner(d);
                syncedClock = true;
            }
            if (response) server.sendResponse(d, id, ok ? 0 : BluetoothGatt.GATT_FAILURE, 0, null);
            if (ok) host.control(bytes);
        });
    }

    static final class Packet {
        final BluetoothGattCharacteristic target;
        final byte[] value;
        Packet(BluetoothGattCharacteristic target, byte[] value) { this.target = target; this.value = value; }
    }
    void publish(int id, int count) {
        liveSteps = Wire.buffer(8).putInt(id).putInt(count).array();
        if (peer == null || !syncedClock) return;
        queue.removeIf(p -> p.target != data);
        if (subscribed.contains(status.getUuid()) && mtu >= 35) queue.addFirst(new Packet(status, host.status()));
        if (subscribed.contains(steps.getUuid())) queue.add(new Packet(steps, liveSteps));
        pump();
    }
    void stream(int type, int id, byte[] body, int offset) {
        if (peer == null || !subscribed.contains(data.getUuid())) return;
        // A subsequent list request must not evict an ACK for an earlier STOP.
        if (type != 0x21) queue.removeIf(p -> p.target == data && p.value[0] != 0x21);
        int size = Math.min(160, mtu - 16);
        int total = Math.max(1, (body.length - offset + size - 1) / size);
        if (total > 65535) { host.radioState("MTU 过小"); return; }
        for (int i = 0; i < total; i++, offset += size)
            queue.add(new Packet(data, Wire.frame(type, id, i, total, body, offset, Math.min(size, body.length - offset))));
        pump();
    }
    void result(int id, int code, int length) {
        stream(0x21, id, Wire.buffer(5).put((byte)code).putInt(length).array(), 0);
    }
    @SuppressWarnings("deprecation")
    private void pump() {
        if (busy || peer == null || queue.isEmpty()) return;
        Packet p = queue.removeFirst();
        try {
            if (Build.VERSION.SDK_INT >= 33)
                busy = server.notifyCharacteristicChanged(peer, p.target, false, p.value) == BluetoothStatusCodes.SUCCESS;
            else {
                p.target.setValue(p.value);
                busy = server.notifyCharacteristicChanged(peer, p.target, false);
            }
            if (!busy) failed();
        } catch (RuntimeException e) { host.radioFailed(); }
    }
    private void failed() {
        queue.clear();
        host.radioFailed();
    }
    @Override public void onNotificationSent(BluetoothDevice d, int result) {
        post(() -> {
            if (!d.equals(peer)) return;
            busy = false;
            if (result != 0) failed(); else pump();
        });
    }
}
