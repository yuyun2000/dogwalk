package com.yunxuanwu.dogwalk.collar;

import android.Manifest;
import android.app.Activity;
import android.content.*;
import android.graphics.Typeface;
import android.os.*;
import android.view.*;
import android.widget.*;
import java.util.*;

// Provision once. The watch has no local recording or radio commands.
public final class MainActivity extends Activity {
    private static final int GREEN = 0xffacffaa, ORANGE = 0xffffbc85, SOFT = 0xffbdd1ca;
    private TextView title, main, detail, status, foot;
    private SharedPreferences phone;
    private String battery = "";
    private long nextBattery;
    private LinearLayout column;
    private final Handler ui = new Handler(Looper.getMainLooper());
    private boolean requesting, started, denied;

    private int dp(int value) { return Math.round(getResources().getDisplayMetrics().density * value); }
    private TextView label(int sp, int color, int height, int width) {
        TextView view = new TextView(this);
        view.setGravity(Gravity.CENTER);
        view.setTextColor(color);
        view.setTypeface(Typeface.create("sans-serif-medium", sp >= 20 ? Typeface.BOLD : Typeface.NORMAL));
        view.setIncludeFontPadding(false);
        view.setMaxLines(1);
        view.setHorizontallyScrolling(false);
        view.setPadding(dp(2), 0, dp(2), 0);
        view.setAutoSizeTextTypeUniformWithConfiguration(9, sp, 1, android.util.TypedValue.COMPLEX_UNIT_SP);
        column.addView(view, dp(width), dp(height));
        return view;
    }
    @Override protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        phone = getSharedPreferences("phone", MODE_PRIVATE);
        column = new LinearLayout(this);
        column.setOrientation(LinearLayout.VERTICAL);
        column.setGravity(Gravity.CENTER);
        column.setBackgroundColor(0xff040c09);
        ImageView paw = new ImageView(this);
        paw.setImageResource(R.drawable.paw);
        column.addView(paw, dp(21), dp(21));
        title = label(12, GREEN, 20, 132);
        main = label(26, 0xfff4fff7, 34, 164);
        main.setFontFeatureSettings("tnum");
        main.setTextDirection(View.TEXT_DIRECTION_LTR);
        detail = label(13, SOFT, 22, 158);
        status = label(12, ORANGE, 21, 140);
        foot = label(11, SOFT, 19, 124);
        setContentView(column);
    }

    private void provision() {
        if (requesting) return;
        SharedPreferences prefs = getSharedPreferences("setup", 0);
        if (!BootReceiver.allowed(this) && !denied) {
            ArrayList<String> permissions = new ArrayList<>();
            if (!BootReceiver.granted(this, Manifest.permission.ACCESS_FINE_LOCATION)) {
                permissions.add(Manifest.permission.ACCESS_COARSE_LOCATION);
                permissions.add(Manifest.permission.ACCESS_FINE_LOCATION);
            }
            if (Build.VERSION.SDK_INT >= 31) {
                permissions.add(Manifest.permission.BLUETOOTH_ADVERTISE);
                permissions.add(Manifest.permission.BLUETOOTH_CONNECT);
            }
            if (Build.VERSION.SDK_INT >= 33) permissions.add(Manifest.permission.POST_NOTIFICATIONS);
            requesting = true;
            requestPermissions(permissions.toArray(new String[0]), 1);
            return;
        }
        if (!BootReceiver.allowed(this)) return;
        if (!BootReceiver.granted(this, Manifest.permission.ACCESS_BACKGROUND_LOCATION)
                && !prefs.getBoolean("askedBackground", false)) {
            prefs.edit().putBoolean("askedBackground", true).apply();
            requesting = true;
            requestPermissions(new String[]{Manifest.permission.ACCESS_BACKGROUND_LOCATION}, 2);
            return;
        }
        if (!started) {
            prefs.edit().putBoolean("ready", true).apply();
            startForegroundService(new Intent(this, CollarService.class).setAction(CollarService.VISIBLE));
            started = true;
        }
    }
    @Override public void onRequestPermissionsResult(int code, String[] names, int[] results) {
        super.onRequestPermissionsResult(code, names, results);
        requesting = false;
        denied = !BootReceiver.allowed(this);
        provision();
    }
    private void render() {
        CollarService.ViewState s = CollarService.screen;
        if (SystemClock.elapsedRealtime() >= nextBattery) {
            int level = getSystemService(BatteryManager.class).getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY);
            battery = level >= 0 && level <= 100 ? " · " + level + "%" : "";
            nextBattery = SystemClock.elapsedRealtime() + 60000;
        }
        String number = phone.getString("finder", "");
        boolean tag = !number.isEmpty();
        String timer = s.elapsed < 3600 ? String.format(Locale.ROOT,"%02d:%02d",s.elapsed/60,s.elapsed%60)
            : String.format(Locale.ROOT,"%d:%02d:%02d",s.elapsed/3600,s.elapsed/60%60,s.elapsed%60);
        String link = s.watchOwned ? "手表独立采集" : "手机已连接".equals(s.link) ? "手机联动采集" : "离线采集";
        title.setText(tag ? "走失请联系主人" : (s.recording ? link : "带狗去 · 项圈") + battery);
        status.setTextColor(ORANGE);
        if (!BootReceiver.allowed(this)) {
            main.setText(tag ? number : "等待授权");
            detail.setText("系统设置 › 应用权限");
            status.setText("精确定位与附近设备");
            foot.setText("授权后自动待命");
        } else if (s.recording) {
            main.setText(tag ? number : timer);
            detail.setText((tag ? timer + " · " : "") + (s.estimated ? "约 " : "") + s.meters+" m · 约 "+s.steps+" 步");
            status.setText(s.gps);
            foot.setText(tag ? link + battery : s.sensors);
        } else {
            String state = s.link.isEmpty() ? "准备中" : s.link;
            boolean attention = !s.message.isEmpty() && !s.message.startsWith("已保存");
            main.setText(tag ? number : state);
            detail.setText(attention ? s.message : tag ? state : s.message.isEmpty() ? "由手机或手表开始遛狗" : s.message);
            status.setText(s.pending > 0 ? "待同步 "+s.pending+" 条" : s.pending < 0 ? "正在准备" : "GPS 与 IMU 休眠");
            if (s.pending == 0) status.setTextColor(SOFT);
            foot.setText((BootReceiver.granted(this, Manifest.permission.ACCESS_BACKGROUND_LOCATION)
                ? "低功耗待机" : "建议始终允许定位") + (tag ? battery : ""));
        }
    }
    private final Runnable refresh = new Runnable() {
        public void run() { render(); ui.postDelayed(this, 1000); }
    };
    @Override protected void onResume() { super.onResume(); provision(); refresh.run(); }
    @Override protected void onPause() { ui.removeCallbacks(refresh); super.onPause(); }
    @Override protected void onStop() { super.onStop(); started = false; }
}
