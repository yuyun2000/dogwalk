package com.yunxuanwu.dogwalk.collar;

import android.app.*;
import android.Manifest;
import android.bluetooth.BluetoothAdapter;
import android.provider.Settings;
import android.content.*;
import android.content.pm.ServiceInfo;
import android.hardware.*;
import android.location.*;
import android.os.*;
import java.io.*;
import java.nio.ByteBuffer;
import java.nio.file.Files;
import java.security.SecureRandom;
import java.util.Locale;

public final class CollarService extends Service implements SensorEventListener, LocationListener, CollarRadio.Host {
    static final String VISIBLE = "visible";
    static final class ViewState {
        final boolean recording, estimated, watchOwned;
        final int elapsed, meters, steps, pending;
        final String gps, sensors, link, message;
        ViewState(Walk walk, int pending, String gps, String sensors, String link, String message) {
            recording = walk != null;
            watchOwned = recording && walk.watchOwned;
            estimated = recording && walk.estimated;
            elapsed = recording ? walk.seconds : 0;
            meters = recording ? (int)Math.round(walk.meters) : 0;
            steps = recording ? walk.steps : 0;
            this.pending = pending;
            this.gps = gps;
            this.sensors = sensors;
            this.link = link;
            this.message = message;
        }
    }
    static volatile ViewState screen = new ViewState(null, -1, "", "", "", "");
    private HandlerThread worker;
    private Handler handler;
    private LocationManager locations;
    private SensorManager sensors;
    private PowerManager.WakeLock wake;
    private Walk walk;
    private CollarRadio radio;
    private File root;
    private Location latest;
    private int profile;
    private final float[] matrix = new float[9], angles = new float[3];
    private long orientationTime;
    private void applyProfile(int token) {
        profile = token;
        if (token == 0) return;
        SharedPreferences prefs = getSharedPreferences("gait", MODE_PRIVATE);
        walk.loadStrides(prefs.getFloat("slow"+token, 0.38f), prefs.getFloat("fast"+token, 0.72f));
    }
    private int satellites;
    private boolean monitoring;
    private final GnssStatus.Callback sky = new GnssStatus.Callback() {
        @Override public void onSatelliteStatusChanged(GnssStatus status) {
            satellites = status.getSatelliteCount();
        }
    };
    private long origin, radioClockDelta, lastRate;
    private int accel, gyro, pending;
    private String gps = "", rates = "", link = "", message = "";
    private boolean initialized, closing;
    private volatile boolean locationReady;
    private SharedPreferences active;
    private int boot;
    private int retrySeconds = 5;
    private final BroadcastReceiver bluetoothState = new BroadcastReceiver() {
        @Override public void onReceive(Context ctx, Intent intent) {
            if (!BluetoothAdapter.ACTION_STATE_CHANGED.equals(intent.getAction())) return;
            int state = intent.getIntExtra(BluetoothAdapter.EXTRA_STATE, -1);
            if (state == BluetoothAdapter.STATE_ON) handler.post(reopen);
            if (state == BluetoothAdapter.STATE_OFF) handler.post(() -> {
                handler.removeCallbacks(reopen);
                closeRadio();
                radioState("系统蓝牙关闭");
            });
        }
    };
    private int lastPull;
    private final SecureRandom random = new SecureRandom();

    @Override public IBinder onBind(Intent intent) { return null; }

    @Override public void onCreate() {
        super.onCreate();
        worker = new HandlerThread("collar");
        worker.start();
        handler = new Handler(worker.getLooper());
        sensors = getSystemService(SensorManager.class);
        locations = getSystemService(LocationManager.class);
        wake = getSystemService(PowerManager.class).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "DogWalk:walk");
        wake.setReferenceCounted(false);
        root = new File(getFilesDir(), "walks");
        getSystemService(NotificationManager.class).createNotificationChannel(
            new NotificationChannel("walk", "项圈记录", NotificationManager.IMPORTANCE_LOW));
        active = getSharedPreferences("active", MODE_PRIVATE);
        boot = Settings.Global.getInt(getContentResolver(), Settings.Global.BOOT_COUNT, -1);
        IntentFilter filter = new IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED);
        if (Build.VERSION.SDK_INT >= 33) registerReceiver(bluetoothState, filter, RECEIVER_EXPORTED);
        else registerReceiver(bluetoothState, filter);
    }

    private void foreground(boolean visible) {
        PendingIntent intent = PendingIntent.getActivity(this, 0, new Intent(this, MainActivity.class),
            PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
        Notification n = new Notification.Builder(this, "walk").setSmallIcon(R.drawable.paw)
            .setContentTitle("带狗去 · 项圈").setContentText("由手机或 Apple Watch 控制 · 仅记录期间采集定位与运动")
            .setOngoing(true).setContentIntent(intent).build();
        int types = ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE;
        if (visible || locationReady || BootReceiver.granted(this, Manifest.permission.ACCESS_BACKGROUND_LOCATION)) {
            try {
                startForeground(41, n, types | ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION);
                locationReady = true;
                return;
            } catch (SecurityException ignored) { /* Location may be disabled during boot. */ }
        }
        locationReady = false;
        startForeground(41, n, types);
    }

    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        if (!BootReceiver.allowed(this)) { stopSelf(startId); return START_NOT_STICKY; }
        try { foreground(intent != null && VISIBLE.equals(intent.getAction())); }
        catch (SecurityException | IllegalStateException e) { stopSelf(startId); return START_NOT_STICKY; }
        handler.post(() -> {
            if (closing) return;
            if (!initialized) {
                initialized = true;
                root.mkdirs();
                restore();
                for (File folder : Walk.folders(root)) {
                    if (walk != null && folder.equals(walk.folder)) continue;
                    try { Walk.finish(folder); } catch (IOException e) { message = "有记录待恢复"; }
                }
                refresh();
            }
            if (radio == null) reopen.run();
            if (walk != null && locationReady && gps.equals("缺少后台定位")) startGps();
            update();
        });
        return START_STICKY;
    }

    private void closeRadio() {
        if (radio != null) radio.close();
        radio = null; radioClockDelta = 0; lastPull = 0;
    }
    private final Runnable reopen = () -> {
        handler.removeCallbacks(this.reopen);
        if (closing) return;
        closeRadio();
        radioState("蓝牙准备中");
        radio = new CollarRadio(handler, this);
        try { radio.open(this); } catch (RuntimeException e) { radioFailed(); }
    };
    @Override public void radioFailed() {
        closeRadio();
        radioState("蓝牙重连中");
        handler.removeCallbacks(reopen);
        handler.postDelayed(reopen, retrySeconds * 1000L);
        retrySeconds = Math.min(300, retrySeconds * 2);
    }

    private void restore() {
        int id = active.getInt("id", 0);
        if (id == 0) return;
        origin = active.getLong("origin", 0);
        try {
            long uptime = SystemClock.elapsedRealtimeNanos();
            origin = Walk.recoveredOrigin(uptime, origin, boot >= 0 && active.getInt("boot", -1) == boot,
                System.currentTimeMillis(), active.getLong("wallStart", 0));
            walk = Walk.resume(root, id);
            applyProfile(active.getInt("profile", 0));
            if ((uptime - origin) / 1_000_000_000L < walk.seconds ||
                !active.edit().putLong("origin", origin).putInt("boot", boot).commit())
                throw new IOException("Invalid clock");
            collect();
            return;
        } catch (IOException | RuntimeException e) { end("上次采集已中断"); }
        active.edit().clear().commit();
    }
    private int now() { return (int)(System.currentTimeMillis()/1000 + radioClockDelta); }
    private void begin(int id, int start, boolean watch, int token) {
        if (walk != null) return;
        if (id == 0) do { id = random.nextInt(); } while (id == 0);
        try {
            if (root.getUsableSpace() < 48L*1024*1024) throw new IOException();
            walk = new Walk(root, id, start);
            applyProfile(token);
            if (watch) new File(walk.folder, "watch").createNewFile();
            origin = SystemClock.elapsedRealtimeNanos();
            if (!active.edit().putInt("id", id).putInt("profile", token).putLong("wallStart", System.currentTimeMillis()).putLong("origin", origin).putInt("boot", boot).commit()) {
                end("无法保存会话状态"); return;
            }
            collect();
        } catch (IOException e) { end(""); message = "空间不足或编号重复"; }
        catch (RuntimeException e) { end("请检查定位和传感器"); }
    }
    private void collect() {
        walk.watchOwned = new File(walk.folder, "watch").exists();
        latest = null; accel = gyro = 0; rates = "IMU 启动中"; message = "";
        lastRate = SystemClock.elapsedRealtimeNanos();
        wake.acquire((Walk.LIMIT + 60L)*1000);
        for (int type : new int[]{Sensor.TYPE_ACCELEROMETER, Sensor.TYPE_GYROSCOPE}) {
            Sensor sensor = sensors.getDefaultSensor(type);
            if (sensor != null) sensors.registerListener(this, sensor, 20_000, handler);
        }
        orientationTime = 0;
        Sensor rotation = sensors.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR);
        if (rotation != null) sensors.registerListener(this, rotation, 100_000, handler);
        startGps();
        handler.postDelayed(heartbeat, 1000);
    }
    private void startGps() {
        if (!locationReady) { gps = "缺少后台定位"; return; }
        gps = "搜星中";
        satellites = 0;
        try {
            if (locations.getAllProviders().contains(LocationManager.GPS_PROVIDER)) {
                locations.requestLocationUpdates(LocationManager.GPS_PROVIDER, 1000, 0, this, handler.getLooper());
                if (!monitoring) {
                    try { monitoring = locations.registerGnssStatusCallback(handler::post, sky); }
                    catch (SecurityException | UnsupportedOperationException ignored) { }
                }
                if (!locations.isProviderEnabled(LocationManager.GPS_PROVIDER)) gps = "定位未开";
            } else gps = "无 GPS";
        } catch (SecurityException denied) { gps = "缺少后台定位"; }
    }
    private void refresh() {
        try { pending = Walk.pending(root)[0] & 255; }
        catch (IOException e) { message = "读取记录失败"; }
    }
    private void end(String reason) {
        if (walk == null) return;
        active.edit().clear().commit();
        handler.removeCallbacks(heartbeat);
        sensors.unregisterListener(this);
        try { locations.removeUpdates(this); } catch (SecurityException ignored) { }
        if (monitoring) {
            try { locations.unregisterGnssStatusCallback(sky); } catch (SecurityException ignored) { }
            monitoring = false;
        }
        if (wake.isHeld()) wake.release();
        if (profile != 0) getSharedPreferences("gait", MODE_PRIVATE).edit()
            .putFloat("slow"+profile, (float)walk.stride(0)).putFloat("fast"+profile, (float)walk.stride(1)).apply();
        Walk done = walk;
        walk = null;
        try {
            try (Walk finishing = done) {
                if (finishing.seconds == 0) finishing.tick(1, 0, 0, 0, 0);
            }
            message = reason.isEmpty() ? "已保存 · " + done.seconds + " 秒" : reason;
        } catch (IOException e) { message = "写入失败 · 待恢复"; }
        gps = rates = "";
        refresh();
    }
    private void update() {
        screen = new ViewState(walk, pending, gps, rates, link, message);
        if (radio != null) radio.publish(walk == null ? 0 : walk.id, walk == null ? 0 : walk.steps);
    }
    private final Runnable heartbeat = new Runnable() {
        @Override public void run() {
            if (closing) return;
            if (walk != null) {
                long t = SystemClock.elapsedRealtimeNanos();
                int sec = (int)((t-origin)/1_000_000_000L);
                if (sec > walk.seconds) {
                    Location p = latest;
                    latest = null;
                    if (p != null && (t - p.getElapsedRealtimeNanos() > 3_000_000_000L || !p.hasAccuracy())) p = null;
                    try {
                        if (root.getUsableSpace() < 16L*1024*1024) throw new IOException();
                        walk.orientation(orientationTime > 0 && t-orientationTime < 700_000_000L ? angles[0] : Double.NaN,
                            p != null && p.hasBearing() ? p.getBearing() : Float.NaN,
                            p != null && p.hasBearingAccuracy() && p.getAccuracy() <= 10 ? p.getBearingAccuracyDegrees() : Float.NaN,
                            p != null && p.hasSpeed() ? p.getSpeed() : 0,
                            p != null && p.hasSpeedAccuracy() ? p.getSpeedAccuracyMetersPerSecond() : Float.NaN);
                        walk.tick(Math.min(sec, Walk.LIMIT), p == null ? 0 : p.getLatitude(), p == null ? 0 : p.getLongitude(),
                            p == null ? 0 : p.getAccuracy(), p == null || !p.hasSpeed() ? 0 : p.getSpeed(),
                            p != null && p.hasSpeedAccuracy() ? p.getSpeedAccuracyMetersPerSecond() : Float.NaN);
                        if (walk.fix) gps = "定位半径 " + Math.round(p.getAccuracy()) + " m";
                        else if (p != null) gps = "定位不稳 · 按步估距";
                        else if (gps.startsWith("搜星") || gps.startsWith("定位半径") || gps.startsWith("定位不稳"))
                            gps = "搜星 " + satellites + " 颗 · 按步估距";
                        double dt = (t-lastRate)/1e9;
                        String gait = new String[]{"静止", "慢走", "小跑", "冲刺", "剧烈晃动"}[walk.activity];
                        rates = accel == 0 || gyro == 0 ? "运动传感器缺采" : gait+" · 强度 "+walk.intensity+"/7";
                        accel = gyro = 0; lastRate = t;
                        if (sec >= Walk.LIMIT) end("已达 8 小时 · 已保存");
                    } catch (IOException e) { end("存储不足 · 已停止"); }
                }
            }
            update();
            if (walk == null) return;
            long delay = Math.max(10,
                (origin + (walk.seconds + 1L)*1_000_000_000L - SystemClock.elapsedRealtimeNanos()) / 1_000_000L + 1);
            handler.postDelayed(this, delay);
        }
    };
    @Override public void onSensorChanged(SensorEvent e) {
        if (walk == null) return;
        int type = e.sensor.getType();
        if (type == Sensor.TYPE_ROTATION_VECTOR) {
            if (e.accuracy <= SensorManager.SENSOR_STATUS_UNRELIABLE || e.timestamp < origin) {
                orientationTime = 0;
                return;
            }
            SensorManager.getRotationMatrixFromVector(matrix, e.values);
            SensorManager.getOrientation(matrix, angles);
            orientationTime = e.timestamp;
            return;
        }
        if (type == Sensor.TYPE_ACCELEROMETER) accel++; else gyro++;
        try { walk.sample(type, e.timestamp-origin, e.values[0], e.values[1], e.values[2]); }
        catch (IOException error) { end("IMU 写入失败"); update(); }
    }
    @Override public void onAccuracyChanged(Sensor sensor, int accuracy) {}
    @Override public void onLocationChanged(Location p) {
        if (walk != null && p.getElapsedRealtimeNanos() >= origin) latest = p;
    }
    @Override public void onProviderDisabled(String provider) { gps = "定位未开"; latest = null; }
    @Override public void onProviderEnabled(String provider) { gps = "搜星中"; }
    @Override public void radioState(String text) {
        link = text;
        screen = new ViewState(walk, pending, gps, rates, link, message);
    }
    @Override public byte[] status() {
        int battery = getSystemService(BatteryManager.class).getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY);
        return Wire.status(Math.max(0, Math.min(100, battery)), pending, walk);
    }
    // Reject a late START even if STOP reached the service first on another connection.
    private boolean wasStopped(int sid) {
        return getSharedPreferences("stopped", MODE_PRIVATE).contains(Integer.toHexString(sid));
    }
    private void stopSession(int sid) {
        if (walk != null && walk.id == sid) end("");
        if (sid != 0 && !Walk.directory(root, sid).exists() && !wasStopped(sid)) {
            SharedPreferences stops = getSharedPreferences("stopped", MODE_PRIVATE);
            SharedPreferences.Editor edit = stops.edit();
            long now = System.currentTimeMillis();
            for (String key : stops.getAll().keySet()) {
                if (now - stops.getLong(key, now) > 86400000L) edit.remove(key);
            }
            edit.putLong(Integer.toHexString(sid), now).apply();
        }
    }
    @Override public int watchCommand(int op, int sid, int token) {
        if (op == 2 && walk == null && !wasStopped(sid)) begin(sid, now(), true, token);
        if (op == 3) stopSession(sid);
        update();
        return walk == null ? 0 : walk.id;
    }
    @Override public void control(byte[] command) {
        if (!Wire.valid(command)) return;
        ByteBuffer buf = Wire.wrap(command);
        int op = buf.get();
        int id = command.length >= 5 ? buf.getInt() : 0;
        File dir = Walk.directory(root, id);
        File file = new File(dir, "walk.dwck");
        try {
            switch (op) {
                case 1:
                    retrySeconds = 5; lastPull = 0;
                    radioClockDelta = Integer.toUnsignedLong(id) - System.currentTimeMillis()/1000;
                    break;
                case 9:
                case 2:
                    int sid = buf.getInt();
                    if (walk == null && !wasStopped(sid)) begin(sid, id == 0 ? now() : id, false, op == 9 ? buf.getInt() : 0);
                    break;
                case 3:
                    stopSession(id);
                    if (new File(dir, "synced").isFile() || !dir.exists())
                        radio.result(id, 4, (int)file.length());
                    break;
                case 4: radio.stream(0x10, 0, Walk.pending(root), 0); break;
                case 5:
                    if (!file.isFile()) { radio.result(id, 1, 0); break; }
                    int offset = buf.getInt();
                    byte[] raw = Files.readAllBytes(file.toPath());
                    if (offset < 0 || offset > raw.length) { radio.result(id, 2, raw.length); break; }
                    lastPull = id;
                    radio.stream(0x20, id, raw, offset);
                    radio.result(id, 0, raw.length);
                    break;
                case 6:
                    if (id != lastPull || !file.isFile()) { radio.result(id, 1, 0); break; }
                    new File(dir, "synced").createNewFile();
                    refresh();
                    radio.result(id, 4, (int)file.length());
                    break;
                default: return;
            }
        } catch (IOException e) { radio.result(id, 3, 0); }
        update();
    }

    @Override public void onDestroy() {
        unregisterReceiver(bluetoothState);
        handler.post(() -> {
            closing = true;
            closeRadio();
            end("记录已中断");
            update();
            worker.quitSafely();
        });
        super.onDestroy();
    }
}
