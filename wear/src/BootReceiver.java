package com.yunxuanwu.dogwalk.collar;

import android.Manifest;
import android.content.*;
import android.content.pm.PackageManager;
import android.os.Build;

public final class BootReceiver extends BroadcastReceiver {
    static boolean granted(Context c, String p) {
        return c.checkSelfPermission(p) == PackageManager.PERMISSION_GRANTED;
    }
    static boolean allowed(Context c) {
        return granted(c, Manifest.permission.ACCESS_FINE_LOCATION) && (Build.VERSION.SDK_INT < 31 ||
            (granted(c, Manifest.permission.BLUETOOTH_CONNECT) && granted(c, Manifest.permission.BLUETOOTH_ADVERTISE)));
    }
    @Override public void onReceive(Context context, Intent intent) {
        if (!Intent.ACTION_BOOT_COMPLETED.equals(intent.getAction()) &&
            !Intent.ACTION_MY_PACKAGE_REPLACED.equals(intent.getAction())) return;
        if (!allowed(context) || !context.getSharedPreferences("setup", 0).getBoolean("ready", false)) return;
        try { context.startForegroundService(new Intent(context, CollarService.class)); }
        catch (IllegalStateException | SecurityException e) { /* System restrictions. Retry on next launch. */ }
    }
}
