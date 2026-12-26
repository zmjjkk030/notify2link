// SPDX-License-Identifier: GPL-3.0-or-later
package dev.idroid.notifylink;

import android.app.Activity;
import android.app.NotificationManager;
import android.content.ActivityNotFoundException;
import android.content.ComponentName;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.graphics.drawable.GradientDrawable;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.PowerManager;
import android.provider.Settings;
import android.service.notification.NotificationListenerService;
import android.view.Gravity;
import android.view.View;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import java.text.SimpleDateFormat;
import java.util.Date;
import java.util.Locale;

/** 状态卡 + 授权清单 + 启停 + 最近一条。只在前台可见时刷新。 */
public final class MainActivity extends Activity {
    private static final long REFRESH_MS = 2000L;
    private static final int BG = 0xFF0F1626, CARD = 0xFF1B2438, BLUE = 0xFF2B62E8,
            GREEN = 0xFF1F8A5B, AMBER = 0xFFFFC266, DIM = 0xFF9AA7C0;

    private final SimpleDateFormat clock = new SimpleDateFormat("HH:mm:ss", Locale.getDefault());
    private LinearLayout root, hero;
    private TextView heroTitle, heroSub, accessRow, batteryRow, noticeRow, filterRow, recent;
    private Button toggle;
    private volatile boolean blasting;

    private final Runnable refresh = new Runnable() {
        @Override public void run() {
            render();
            root.postDelayed(this, REFRESH_MS);
        }
    };

    @Override protected void onCreate(Bundle state) {
        setTheme(android.R.style.Theme_DeviceDefault_NoActionBar);
        super.onCreate(state);

        ScrollView scroll = new ScrollView(this);
        scroll.setBackgroundColor(BG);
        scroll.setFitsSystemWindows(true); // Android 15 默认全面屏，避免被状态栏盖住
        root = column();
        root.setPadding(dp(20), dp(20), dp(20), dp(20));
        scroll.addView(root);

        hero = column();
        hero.setPadding(dp(20), dp(24), dp(20), dp(24));
        heroTitle = label(hero, 28, Color.WHITE);
        heroSub = label(hero, 14, Color.WHITE);
        add(root, hero);

        toggle = button("", BLUE, v -> {
            Intent i = new Intent(this, BridgeService.class);
            if (BridgeService.isRunning()) stopService(i);
            else startForegroundService(i);
            refreshNow();
        });
        add(root, toggle);

        accessRow = row(v -> open(new Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)));
        batteryRow = row(v -> openBattery());
        noticeRow = row(v -> open(new Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                .putExtra(Settings.EXTRA_APP_PACKAGE, getPackageName())));
        filterRow = row(v -> startActivity(new Intent(this, AppFilterActivity.class)));

        recent = label(root, 14, DIM);
        recent.setPadding(0, dp(20), 0, dp(8));

        add(root, button("发送测试通知", CARD, v -> {
            BridgeService.publishTest();
            refreshNow();
        }));
        add(root, button("连续测试 60 秒", CARD, v -> blast()));

        setContentView(scroll);
        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission("android.permission.POST_NOTIFICATIONS")
                != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(new String[]{"android.permission.POST_NOTIFICATIONS"}, 100);
        }
    }

    private void render() {
        boolean running = BridgeService.isRunning();
        boolean access = hasAccess();
        boolean listening = NotifyListener.isConnected();
        NotificationManager nm = getSystemService(NotificationManager.class);
        PowerManager pm = getSystemService(PowerManager.class);
        int clients = BridgeService.clientCount();
        String error = BridgeService.lastError();

        String title, sub;
        int color = CARD;
        if (error != null) { title = "启动失败"; sub = error; }
        else if (!access) { title = "需要通知使用权"; sub = "点下面第一项去授权"; }
        else if (!listening) { title = "监听未连接"; sub = "把通知使用权关掉再打开，或重启手机"; }
        else if (!running) { title = "桥接已停止"; sub = "点“启动桥接”开始转发"; }
        else if (clients == 0) { title = "等待 iDroid 连接"; sub = "127.0.0.1:" + BridgeService.PORT; }
        else { title = "正在转发"; sub = "已连接 " + clients + " 个 iOS 客户端"; color = GREEN; }
        heroTitle.setText(title);
        heroSub.setText(sub);
        hero.setBackground(round(color));
        toggle.setText(running ? "停止桥接" : "启动桥接");

        check(accessRow, "通知使用权", access);
        check(batteryRow, "电池优化白名单", pm.isIgnoringBatteryOptimizations(getPackageName()));
        check(noticeRow, "常驻通知权限", nm.areNotificationsEnabled());
        int allowed = AppFilter.enabledCount(this);
        filterRow.setText(allowed < 0 ? "转发哪些应用：全部（点按选择）"
                                     : "转发哪些应用：" + allowed + " 个（点按选择）");
        filterRow.setTextColor(Color.WHITE);

        String last = BridgeService.lastPublished();
        recent.setText(last == null ? "还没有发送过通知"
                : "最近发送 " + clock.format(new Date(BridgeService.lastPublishedAt())) + "\n" + last);
    }

    /** 先移除再投递：保证任何时候只有一个刷新循环。 */
    private void refreshNow() {
        root.removeCallbacks(refresh);
        root.post(refresh);
    }

    private void blast() {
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
    }

    @Override protected void onResume() {
        super.onResume();
        if (hasAccess() && !NotifyListener.isConnected()) {
            NotificationListenerService.requestRebind(new ComponentName(this, NotifyListener.class));
        }
        refreshNow();
    }

    @Override protected void onPause() {
        super.onPause();
        root.removeCallbacks(refresh);
    }

    private boolean hasAccess() {
        String flat = Settings.Secure.getString(getContentResolver(), "enabled_notification_listeners");
        if (flat == null) return false;
        ComponentName me = new ComponentName(this, NotifyListener.class);
        for (String part : flat.split(":")) {
            if (me.equals(ComponentName.unflattenFromString(part))) return true;
        }
        return false;
    }

    private void open(Intent i) {
        try {
            startActivity(i);
        } catch (ActivityNotFoundException e) {
            startActivity(new Intent(Settings.ACTION_SETTINGS));
        }
    }

    private void openBattery() {
        PowerManager pm = getSystemService(PowerManager.class);
        if (pm.isIgnoringBatteryOptimizations(getPackageName())) {
            open(new Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS));
        } else {
            open(new Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                    Uri.parse("package:" + getPackageName())));
        }
    }

    // ---- 视图小工具 --------------------------------------------------------

    private int dp(int v) {
        return (int) (v * getResources().getDisplayMetrics().density);
    }

    private LinearLayout column() {
        LinearLayout l = new LinearLayout(this);
        l.setOrientation(LinearLayout.VERTICAL);
        return l;
    }

    private GradientDrawable round(int color) {
        GradientDrawable d = new GradientDrawable();
        d.setColor(color);
        d.setCornerRadius(dp(14));
        return d;
    }

    private void add(LinearLayout parent, View child) {
        LinearLayout.LayoutParams p = new LinearLayout.LayoutParams(-1, -2);
        p.bottomMargin = dp(10);
        parent.addView(child, p);
    }

    private TextView label(LinearLayout parent, int sp, int color) {
        TextView t = new TextView(this);
        t.setTextSize(sp);
        t.setTextColor(color);
        parent.addView(t);
        return t;
    }

    private Button button(String text, int color, View.OnClickListener click) {
        Button b = new Button(this);
        b.setText(text);
        b.setAllCaps(false);
        b.setTextColor(Color.WHITE);
        b.setBackground(round(color));
        b.setMinHeight(dp(52));
        b.setOnClickListener(click);
        return b;
    }

    private TextView row(View.OnClickListener click) {
        Button b = button("", CARD, click);
        b.setGravity(Gravity.START | Gravity.CENTER_VERTICAL);
        b.setPadding(dp(16), 0, dp(16), 0);
        add(root, b);
        return b;
    }

    private void check(TextView row, String name, boolean ok) {
        row.setText(name + (ok ? "：已开启" : "：未开启，点按设置"));
        row.setTextColor(ok ? Color.WHITE : AMBER);
    }
}
