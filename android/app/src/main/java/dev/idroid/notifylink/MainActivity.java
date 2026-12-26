// SPDX-License-Identifier: GPL-3.0-or-later
package dev.idroid.notifylink;

import android.app.Activity;
import android.app.NotificationManager;
import android.content.ActivityNotFoundException;
import android.content.ComponentName;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.PowerManager;
import android.provider.Settings;
import android.service.notification.NotificationListenerService;
import android.text.TextUtils;
import android.view.Gravity;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.TextView;

import java.text.SimpleDateFormat;
import java.util.Date;
import java.util.Locale;

/** 一个页面：授权入口 + 白名单 + 启停 + 状态。 */
public final class MainActivity extends Activity {
    private static final int REQ_POST_NOTIF = 100;

    private volatile boolean blasting;
    private TextView status;
    private Button toggle;

    private final Runnable refresh = new Runnable() {
        @Override public void run() {
            status.setText(statusText());
            toggle.setText(BridgeService.isRunning() ? "停止桥接" : "启动桥接");
            status.postDelayed(this, 1000);
        }
    };

    @Override protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);

        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        int pad = (int) (20 * getResources().getDisplayMetrics().density);
        root.setPadding(pad, pad, pad, pad);
        root.setGravity(Gravity.START);

        TextView title = new TextView(this);
        title.setText("通知桥");
        title.setTextSize(24);
        root.addView(title);

        TextView hint = new TextView(this);
        hint.setText("把本机通知转发到 iDroid 里，端口 " + BridgeService.PORT
                + "，只绑 127.0.0.1。先授权、再启动。");
        hint.setPadding(0, pad / 2, 0, pad);
        root.addView(hint);

        Button grant = new Button(this);
        grant.setText("打开通知使用权");
        grant.setOnClickListener(v -> startActivity(
                new Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)));
        root.addView(grant);

        Button battery = new Button(this);
        battery.setText("加入电池优化白名单");
        battery.setOnClickListener(v -> openBatteryWhitelist());
        root.addView(battery);

        toggle = new Button(this);
        toggle.setOnClickListener(v -> {
            Intent intent = new Intent(this, BridgeService.class);
            if (BridgeService.isRunning()) {
                stopService(intent);
            } else if (Build.VERSION.SDK_INT >= 26) {
                startForegroundService(intent);
            } else {
                startService(intent);
            }
            status.post(refresh);
        });
        root.addView(toggle);

        Button test = new Button(this);
        test.setText("发送测试通知");
        test.setOnClickListener(v -> {
            BridgeService.publishTest();
            status.post(refresh);
        });
        root.addView(test);

        Button blast = new Button(this);
        blast.setText("连续测试 60 秒（每 5 秒一条）");
        blast.setOnClickListener(v -> {
            if (blasting) return;
            blasting = true;
            new Thread(() -> {
                try {
                    for (int i = 0; i < 12; i++) {
                        BridgeService.publishTest();
                        Thread.sleep(5000);
                    }
                } catch (InterruptedException ignored) {
                } finally {
                    blasting = false;
                }
            }, "bridge-selftest").start();
            status.post(refresh);
        });
        root.addView(blast);

        status = new TextView(this);
        status.setPadding(0, pad, 0, 0);
        root.addView(status);

        setContentView(root);
        ensureNotificationPermission();
    }

    // 国产 ROM 不看这个开关，但原生 Android 上不加白名单照样会被 Doze 掐掉。
    private void openBatteryWhitelist() {
        try {
            startActivity(new Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                    Uri.parse("package:" + getPackageName())));
        } catch (ActivityNotFoundException e) {
            startActivity(new Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS));
        }
    }

    // Android 13+ 前台服务通知要 POST_NOTIFICATIONS，不给则常驻通知不显示。
    private void ensureNotificationPermission() {
        if (Build.VERSION.SDK_INT >= 33 &&
                checkSelfPermission("android.permission.POST_NOTIFICATIONS")
                        != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(new String[]{"android.permission.POST_NOTIFICATIONS"}, REQ_POST_NOTIF);
        }
    }

    @Override protected void onResume() {
        super.onResume();
        // 系统有时授权了却没绑定监听器（或之前把它解绑了），回前台时主动请求一次重建。
        if (hasAccess() && !NotifyListener.isConnected()) {
            try {
                NotificationListenerService.requestRebind(new ComponentName(this, NotifyListener.class));
            } catch (Exception ignored) {
            }
        }
        status.post(refresh);
    }

    @Override protected void onPause() {
        super.onPause();
        status.removeCallbacks(refresh);
    }

    private String statusText() {
        StringBuilder sb = new StringBuilder();
        sb.append("服务：").append(BridgeService.isRunning() ? "运行中" : "未运行").append('\n');
        sb.append("通知使用权：").append(hasAccess() ? "已授权" : "未授权").append('\n');
        boolean listening = NotifyListener.isConnected();
        sb.append("通知监听：").append(listening ? "已连接" : "未连接");
        if (!listening && hasAccess()) {
            sb.append("（授权了但系统没绑定：把通知使用权关掉再打开，或重启手机）");
        }
        sb.append('\n');
        sb.append("iOS 客户端：").append(BridgeService.clientCount()).append(" 个\n");
        sb.append("iOS 端地址：127.0.0.1:").append(BridgeService.PORT);
        NotificationManager nm = getSystemService(NotificationManager.class);
        sb.append('\n').append("通知权限：")
                .append(nm != null && nm.areNotificationsEnabled() ? "已允许" : "未允许（前台通知可能不显示）");
        PowerManager pm = getSystemService(PowerManager.class);
        boolean batteryOk = pm != null && pm.isIgnoringBatteryOptimizations(getPackageName());
        sb.append('\n').append("电池白名单：").append(batteryOk ? "已加入" : "未加入（后台容易被冻结，点上面的按钮）");
        String last = BridgeService.lastPublished();
        long at = BridgeService.lastPublishedAt();
        String when = at > 0 ? new SimpleDateFormat("HH:mm:ss", Locale.getDefault()).format(new Date(at)) : "--:--:--";
        sb.append('\n').append("最近发送（").append(when).append("）：")
                .append(last == null ? "（还没抓到任何通知）" : last);
        String error = BridgeService.lastError();
        if (error != null) sb.append('\n').append("错误：").append(error);
        return sb.toString();
    }

    private boolean hasAccess() {
        String flat = Settings.Secure.getString(getContentResolver(), "enabled_notification_listeners");
        if (TextUtils.isEmpty(flat)) return false;
        ComponentName me = new ComponentName(this, NotifyListener.class);
        for (String part : flat.split(":")) {
            ComponentName other = ComponentName.unflattenFromString(part);
            if (other != null && me.equals(other)) return true;
        }
        return false;
    }
}
