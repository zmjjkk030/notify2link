// SPDX-License-Identifier: GPL-3.0-or-later
package dev.idroid.notifylink;

import android.app.Activity;
import android.app.NotificationManager;
import android.content.ActivityNotFoundException;
import android.content.ComponentName;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.graphics.drawable.Drawable;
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
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import java.text.SimpleDateFormat;
import java.util.Date;
import java.util.Locale;

/** 底部标签栏：状态 / 权限 / 应用。 */
public final class MainActivity extends Activity {
    private static final long REFRESH_MS = 2000L;
    private static final int BG = 0xFF0F1626, CARD = 0xFF1B2438, NAV = 0xFF121A2B, BLUE = 0xFF2B62E8,
            GREEN = 0xFF1F8A5B, AMBER = 0xFFFFC266, DIM = 0xFF9AA7C0;

    private final SimpleDateFormat clock = new SimpleDateFormat("HH:mm:ss", Locale.getDefault());
    private LinearLayout pageStatus, pagePerms;
    private ScrollView statusScroll, permsScroll;
    private AppFilterView pageApps;
    private LogView logView;
    private View[] pages;
    private ImageView[] navIcons;
    private TextView[] navLabels;
    private LinearLayout hero;
    private TextView heroTitle, heroSub, recent, accessRow, batteryRow, noticeRow;
    private Button toggle;
    private volatile boolean blasting;

    private final Runnable refresh = new Runnable() {
        @Override public void run() {
            render();
            pageStatus.postDelayed(this, REFRESH_MS);
        }
    };

    @Override protected void onCreate(Bundle state) {
        setTheme(android.R.style.Theme_DeviceDefault_NoActionBar);
        super.onCreate(state);

        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setBackgroundColor(BG);
        root.setFitsSystemWindows(true);

        FrameLayout content = new FrameLayout(this);

        // ---- 状态页 ----
        statusScroll = new ScrollView(this);
        pageStatus = column();
        pageStatus.setPadding(dp(20), dp(20), dp(20), dp(20));
        statusScroll.addView(pageStatus);

        hero = column();
        hero.setPadding(dp(20), dp(24), dp(20), dp(24));
        heroTitle = label(hero, 28, Color.WHITE);
        heroSub = label(hero, 14, Color.WHITE);
        add(pageStatus, hero);

        toggle = button("", BLUE, android.R.drawable.ic_media_play, v -> {
            Intent i = new Intent(this, BridgeService.class);
            if (BridgeService.isRunning()) stopService(i);
            else startForegroundService(i);
            refreshNow();
        });
        add(pageStatus, toggle);

        recent = label(pageStatus, 14, DIM);
        recent.setPadding(0, dp(6), 0, dp(14));

        add(pageStatus, button("发送测试通知", CARD, android.R.drawable.ic_menu_send, v -> {
            AppLog.add(this, "发送测试通知");
            BridgeService.publishTest();
            refreshNow();
        }));
        add(pageStatus, button("连续测试 60 秒", CARD, android.R.drawable.ic_media_play, v -> blast()));

        // ---- 权限页 ----
        permsScroll = new ScrollView(this);
        pagePerms = column();
        pagePerms.setPadding(dp(20), dp(20), dp(20), dp(20));
        permsScroll.addView(pagePerms);

        TextView permsTitle = label(pagePerms, 20, Color.WHITE);
        permsTitle.setText("权限与保活");
        permsTitle.setPadding(0, dp(4), 0, dp(14));

        accessRow = row(pagePerms, android.R.drawable.ic_lock_lock, v ->
                open(new Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)));
        batteryRow = row(pagePerms, android.R.drawable.ic_lock_idle_charging, v -> openBattery());
        noticeRow = row(pagePerms, android.R.drawable.ic_popup_reminder, v ->
                open(new Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                        .putExtra(Settings.EXTRA_APP_PACKAGE, getPackageName())));

        TextView hint = label(pagePerms, 13, DIM);
        hint.setText("国产 ROM 还要在系统设置里允许「自启动 / 后台运行 / 后台弹出界面」，"
                + "并在多任务里锁定本应用和 iDroid，否则后台会被冻结，表现为收不到消息。");
        hint.setPadding(0, dp(12), 0, 0);

        // ---- 应用页 ----
        pageApps = new AppFilterView(this);

        // ---- 日志页 ----
        logView = new LogView(this);

        pages = new View[]{statusScroll, permsScroll, pageApps, logView};
        content.addView(statusScroll, new FrameLayout.LayoutParams(-1, -1));
        content.addView(permsScroll, new FrameLayout.LayoutParams(-1, -1));
        content.addView(pageApps, new FrameLayout.LayoutParams(-1, -1));
        content.addView(logView, new FrameLayout.LayoutParams(-1, -1));
        root.addView(content, new LinearLayout.LayoutParams(-1, 0, 1f));

        buildNav(root);
        setContentView(root);
        selectTab(0);

        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission("android.permission.POST_NOTIFICATIONS")
                != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(new String[]{"android.permission.POST_NOTIFICATIONS"}, 100);
        }
    }

    private void buildNav(LinearLayout root) {
        String[] labels = {"状态", "权限", "应用", "日志"};
        int[] icons = {
            android.R.drawable.ic_menu_info_details,
            android.R.drawable.ic_lock_lock,
            android.R.drawable.ic_menu_manage,
            android.R.drawable.ic_menu_recent_history
        };
        LinearLayout nav = new LinearLayout(this);
        nav.setOrientation(LinearLayout.HORIZONTAL);
        nav.setBackgroundColor(NAV);
        navIcons = new ImageView[labels.length];
        navLabels = new TextView[labels.length];
        for (int i = 0; i < labels.length; i++) {
            final int idx = i;
            LinearLayout item = new LinearLayout(this);
            item.setOrientation(LinearLayout.VERTICAL);
            item.setGravity(Gravity.CENTER);
            item.setPadding(0, dp(7), 0, dp(7));
            ImageView iv = new ImageView(this);
            iv.setImageResource(icons[i]);
            item.addView(iv, new LinearLayout.LayoutParams(dp(24), dp(24)));
            TextView tv = new TextView(this);
            tv.setText(labels[i]);
            tv.setTextSize(12);
            tv.setGravity(Gravity.CENTER);
            item.addView(tv);
            item.setOnClickListener(v -> selectTab(idx));
            nav.addView(item, new LinearLayout.LayoutParams(0, -1, 1f));
            navIcons[i] = iv;
            navLabels[i] = tv;
        }
        root.addView(nav, new LinearLayout.LayoutParams(-1, dp(60)));
    }

    private void selectTab(int index) {
        for (int i = 0; i < pages.length; i++) {
            pages[i].setVisibility(i == index ? View.VISIBLE : View.GONE);
        }
        for (int i = 0; i < navIcons.length; i++) {
            int color = i == index ? BLUE : DIM;
            navIcons[i].setColorFilter(color);
            navLabels[i].setTextColor(color);
        }
        if (index == 0) refreshNow();
        if (index == 3 && logView != null) logView.refresh();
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
        else if (!access) { title = "需要通知使用权"; sub = "点“权限”页去授权"; }
        else if (!listening) { title = "监听未连接"; sub = "把通知使用权关掉再打开，或重启手机"; }
        else if (!running) { title = "桥接已停止"; sub = "点“启动桥接”开始转发"; }
        else if (clients == 0) { title = "等待 iDroid 连接"; sub = "127.0.0.1:" + BridgeService.PORT; }
        else { title = "正在转发"; sub = "已连接 " + clients + " 个 iOS 客户端"; color = GREEN; }
        heroTitle.setText(title);
        heroSub.setText(sub);
        hero.setBackground(round(color));
        setButtonIcon(toggle, running ? android.R.drawable.ic_media_pause : android.R.drawable.ic_media_play);
        toggle.setText(running ? "停止桥接" : "启动桥接");

        check(accessRow, "通知使用权", access);
        check(batteryRow, "电池优化白名单", pm.isIgnoringBatteryOptimizations(getPackageName()));
        check(noticeRow, "常驻通知权限", nm.areNotificationsEnabled());

        String last = BridgeService.lastPublished();
        recent.setText(last == null ? "最近发送：还没有收到过通知"
                : "最近发送 " + clock.format(new Date(BridgeService.lastPublishedAt())) + "\n" + last);
        if (logView != null) logView.refresh();
    }

    /** 先移除再投递：保证任何时候只有一个刷新循环。 */
    private void refreshNow() {
        pageStatus.removeCallbacks(refresh);
        pageStatus.post(refresh);
    }

    private void blast() {
        if (blasting) return;
        blasting = true;
        AppLog.add(this, "开始连续测试（每 5 秒一条，共 60 秒）");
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
        pageStatus.removeCallbacks(refresh);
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

    private Drawable tinted(int res, int color) {
        Drawable d = getResources().getDrawable(res, getTheme()).mutate();
        d.setTint(color);
        return d;
    }

    private void setButtonIcon(Button b, int iconRes) {
        b.setCompoundDrawablesWithIntrinsicBounds(tinted(iconRes, Color.WHITE), null, null, null);
        b.setCompoundDrawablePadding(dp(8));
    }

    private Button button(String text, int color, int iconRes, View.OnClickListener click) {
        Button b = new Button(this);
        b.setText(text);
        b.setAllCaps(false);
        b.setSingleLine(false);
        b.setMaxLines(3);
        b.setTextColor(Color.WHITE);
        b.setBackground(round(color));
        b.setMinHeight(dp(52));
        if (iconRes != 0) setButtonIcon(b, iconRes);
        b.setOnClickListener(click);
        return b;
    }

    private TextView row(LinearLayout parent, int iconRes, View.OnClickListener click) {
        Button b = button("", CARD, iconRes, click);
        b.setGravity(Gravity.START | Gravity.CENTER_VERTICAL);
        b.setPadding(dp(16), dp(4), dp(16), dp(4));
        add(parent, b);
        return b;
    }

    private void check(TextView row, String name, boolean ok) {
        row.setText(name + (ok ? "：已开启" : "：未开启，点按设置"));
        row.setTextColor(ok ? Color.WHITE : AMBER);
    }
}
