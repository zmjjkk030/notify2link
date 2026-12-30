// SPDX-License-Identifier: GPL-3.0-or-later
package dev.idroid.notifylink;

import android.app.*;
import android.content.*;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.*;
import android.net.Uri;
import android.os.*;
import android.provider.Settings;
import android.service.notification.NotificationListenerService;
import android.view.*;
import android.widget.*;
import java.text.SimpleDateFormat;
import java.util.*;

/** 底部标签栏：状态 / 权限 / 应用 / 日志。状态页用链路图指出卡在哪一段。 */
public final class MainActivity extends Activity {
    private static final long REFRESH_MS = 2000L;
    private static final int BG = 0xFF0F1626, CARD = 0xFF1B2438, NAV = 0xFF121A2B, BLUE = 0xFF2B62E8,
            GREEN = 0xFF2FBF7F, AMBER = 0xFFFFB648, RED = 0xFFFF6B6B, DIM = 0xFF9AA7C0, OFF = 0xFF46536E;

    private final SimpleDateFormat clock = new SimpleDateFormat("HH:mm:ss", Locale.getDefault());
    private final ImageView[] nodeIcon = new ImageView[3], navIcon = new ImageView[4];
    private final TextView[] nodeText = new TextView[3], navText = new TextView[4];
    private final View[] link = new View[2];
    private final ImageView[][] rowIcon = new ImageView[3][2];
    private final TextView[] rowState = new TextView[3];
    private View[] pages;
    private LinearLayout page;
    private LogView logView;
    private ImageView heroIcon;
    private TextView heroTitle, heroSub, recent, permSummary, pairCode;
    private Button toggle;
    private int tab;
    private boolean permsOk = true;
    private volatile boolean blasting;

    private final Runnable refresh = new Runnable() {
        @Override public void run() {
            render();
            page.postDelayed(this, REFRESH_MS);
        }
    };

    @Override protected void onCreate(Bundle state) {
        setTheme(android.R.style.Theme_DeviceDefault_NoActionBar);
        super.onCreate(state);
        LinearLayout root = column();
        root.setBackgroundColor(BG);
        root.setFitsSystemWindows(true);

        // 状态页
        page = padded();
        LinearLayout hero = card(page);
        hero.setGravity(Gravity.CENTER_HORIZONTAL);
        heroIcon = icon(hero, res("ic_bell", android.R.drawable.ic_popup_reminder), 72, 18);
        heroTitle = text(hero, "", 24, Color.WHITE);
        heroSub = text(hero, "", 14, DIM);
        heroTitle.setGravity(Gravity.CENTER);
        heroSub.setGravity(Gravity.CENTER);

        LinearLayout chain = card(page);
        chain.setOrientation(LinearLayout.HORIZONTAL);
        int[] icons = {res("ic_bell", android.R.drawable.ic_popup_reminder), res("ic_bridge", android.R.drawable.ic_popup_sync), res("ic_phone", android.R.drawable.ic_menu_call)};
        for (int i = 0; i < 3; i++) {
            if (i > 0) {
                link[i - 1] = new View(this);
                LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(0, dp(4), 1f);
                lp.topMargin = dp(24);
                chain.addView(link[i - 1], lp);
            }
            LinearLayout node = column();
            node.setGravity(Gravity.CENTER_HORIZONTAL);
            nodeIcon[i] = icon(node, icons[i], 52, 13);
            nodeText[i] = text(node, "", 12, Color.WHITE);
            nodeText[i].setGravity(Gravity.CENTER);
            chain.addView(node, new LinearLayout.LayoutParams(dp(84), -2));
        }

        toggle = button(page, BLUE, res("ic_play", android.R.drawable.ic_media_play), v -> {
            Intent i = new Intent(this, BridgeService.class);
            if (BridgeService.isRunning()) stopService(i);
            else startForegroundService(i);
            refreshNow();
        });
        button(page, CARD, res("ic_send", android.R.drawable.ic_menu_send), v -> {
            AppLog.add(this, "发送测试通知");
            BridgeService.publishTest();
            refreshNow();
        }).setText("发送测试通知");
        button(page, CARD, res("ic_repeat", android.R.drawable.ic_media_ff), v -> blast()).setText("连续测试 60 秒");
        recent = text(card(page), "", 14, DIM);

        // 配对码：iOS 端连接时首行要带这个码
        LinearLayout pair = card(page);
        pair.setOrientation(LinearLayout.HORIZONTAL);
        pair.setGravity(Gravity.CENTER_VERTICAL);
        LinearLayout pairText = column();
        text(pairText, "配对码（在 iDroid / Droidmony 的「通知桥」里填这个）", 13, DIM);
        pairCode = text(pairText, Pairing.token(this), 24, Color.WHITE);
        pairCode.setTypeface(Typeface.MONOSPACE);
        pair.addView(pairText, new LinearLayout.LayoutParams(0, -2, 1f));
        Button copyPair = chip("复制", v -> copyToken());
        Button resetPair = chip("重置", v -> resetToken());
        LinearLayout.LayoutParams rp = new LinearLayout.LayoutParams(-2, -2);
        rp.leftMargin = dp(8);
        pair.addView(copyPair);
        pair.addView(resetPair, rp);

        // 权限页
        LinearLayout perms = padded();
        text(perms, "权限与保活", 22, Color.WHITE);
        permSummary = text(perms, "", 14, DIM);
        permSummary.setPadding(0, dp(4), 0, dp(14));
        row(perms, 0, res("ic_lock", android.R.drawable.ic_lock_lock), "通知使用权", v ->
                open(new Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)));
        row(perms, 1, res("ic_battery", android.R.drawable.ic_lock_idle_charging), "电池优化白名单", v -> openBattery());
        row(perms, 2, res("ic_bell", android.R.drawable.ic_popup_reminder), "常驻通知权限", v ->
                open(new Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                        .putExtra(Settings.EXTRA_APP_PACKAGE, getPackageName())));
        actionRow(perms, res("ic_repeat", android.R.drawable.ic_menu_rotate), "自启动 / 后台管理",
                "点按进入系统自启动设置（不同机型入口不同）", v -> openAutostart());
        text(perms, "国产 ROM 还要允许「后台运行 / 后台弹出界面」，"
                + "并在多任务里锁定本应用和接收端（iDroid / Droidmony），否则后台会被冻结，收不到消息。", 13, DIM);

        logView = new LogView(this);
        pages = new View[]{scroll(page), scroll(perms), new AppFilterView(this), logView};
        FrameLayout content = new FrameLayout(this);
        for (View p : pages) content.addView(p, new FrameLayout.LayoutParams(-1, -1));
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
        String[] names = {"状态", "权限", "应用", "日志"};
        int[] icons = {res("ic_home", android.R.drawable.ic_menu_view), res("ic_lock", android.R.drawable.ic_lock_lock), res("ic_apps", android.R.drawable.ic_menu_manage), res("ic_log", android.R.drawable.ic_menu_recent_history)};
        LinearLayout nav = new LinearLayout(this);
        nav.setBackgroundColor(NAV);
        for (int i = 0; i < 4; i++) {
            final int idx = i;
            LinearLayout item = column();
            item.setGravity(Gravity.CENTER);
            item.setPadding(0, dp(6), 0, dp(6));
            navIcon[i] = new ImageView(this);
            navIcon[i].setImageResource(icons[i]);
            item.addView(navIcon[i], new LinearLayout.LayoutParams(dp(23), dp(23)));
            navText[i] = text(item, names[i], 11, DIM);
            navText[i].setGravity(Gravity.CENTER);
            item.setOnClickListener(v -> selectTab(idx));
            nav.addView(item, new LinearLayout.LayoutParams(0, dp(56), 1f));
        }
        View divider = new View(this);
        divider.setBackgroundColor(0xFF1E2A42);
        root.addView(divider, new LinearLayout.LayoutParams(-1, Math.max(1, dp(1))));
        root.addView(nav);
    }

    private void selectTab(int index) {
        tab = index;
        for (int i = 0; i < 4; i++) pages[i].setVisibility(i == index ? View.VISIBLE : View.GONE);
        paintNav();
        if (index == 3) logView.refresh();
        refreshNow();
    }

    /** 缺权限时，权限标签变黄并带感叹号。 */
    private void paintNav() {
        for (int i = 0; i < 4; i++) {
            boolean alert = i == 1 && !permsOk;
            int c = alert ? AMBER : i == tab ? 0xFF7FA2FF : DIM;
            navIcon[i].setColorFilter(c);
            navText[i].setTextColor(c);
        }
        navText[1].setText(permsOk ? "权限" : "权限 !");
    }

    private void render() {
        boolean running = BridgeService.isRunning();
        boolean access = hasAccess();
        boolean listening = access && NotifyListener.isConnected();
        int clients = BridgeService.clientCount();
        String error = BridgeService.lastError();

        String title, sub;
        int color = AMBER, glyph = res("ic_warn", android.R.drawable.ic_dialog_alert);
        if (error != null) { title = "启动失败"; sub = error; color = RED; }
        else if (!access) { title = "需要通知使用权"; sub = "到“权限”页开启"; }
        else if (!listening) { title = "监听未连接"; sub = "关掉通知使用权再打开，或重启手机"; }
        else if (!running) { title = "桥接已停止"; sub = "点“启动桥接”开始转发"; color = OFF; glyph = res("ic_stop", android.R.drawable.ic_media_pause); }
        else if (clients == 0) { title = "等待接收端连接"; sub = "在 iDroid 或 Droidmony 里打开通知桥，地址 127.0.0.1:" + BridgeService.PORT; glyph = res("ic_phone", android.R.drawable.ic_menu_call); }
        else { title = "正在转发"; sub = "已连接 " + clients + " 个客户端"; color = GREEN; glyph = res("ic_check", android.R.drawable.star_on); }
        heroIcon.setImageResource(glyph);
        heroIcon.setBackground(round(color, 36));
        heroTitle.setText(title);
        heroSub.setText(sub);

        node(0, "读取通知\n", listening ? "正常" : access ? "未连接" : "未授权", listening ? GREEN : AMBER);
        node(1, "桥接服务\n", error != null ? "出错" : running ? "运行中" : "已停止",
                error != null ? RED : running ? GREEN : OFF);
        node(2, "接收端\n", !running ? "未启动" : clients > 0 ? "已连接" : "等待中",
                !running ? OFF : clients > 0 ? GREEN : AMBER);
        link[0].setBackgroundColor(listening && running ? GREEN : OFF);
        link[1].setBackgroundColor(running && clients > 0 ? GREEN : OFF);

        toggle.setText(running ? "停止桥接" : "启动桥接");
        toggle.setBackground(round(running ? OFF : BLUE, 14));
        setIcon(toggle, running ? res("ic_stop", android.R.drawable.ic_media_pause) : res("ic_play", android.R.drawable.ic_media_play));

        boolean[] ok = {access,
                getSystemService(PowerManager.class).isIgnoringBatteryOptimizations(getPackageName()),
                getSystemService(NotificationManager.class).areNotificationsEnabled()};
        int done = 0;
        for (int i = 0; i < 3; i++) {
            if (ok[i]) done++;
            rowState[i].setText(ok[i] ? "已开启" : "未开启，点按设置");
            rowState[i].setTextColor(ok[i] ? GREEN : AMBER);
            rowIcon[i][0].setBackground(round(ok[i] ? BLUE : OFF, 12));
            rowIcon[i][1].setImageResource(ok[i] ? res("ic_check", android.R.drawable.star_on) : res("ic_warn", android.R.drawable.ic_dialog_alert));
            rowIcon[i][1].setColorFilter(ok[i] ? GREEN : AMBER);
        }
        permSummary.setText("已开启 " + done + " / 3 项");
        permsOk = done == 3;
        paintNav();

        String last = BridgeService.lastPublished();
        recent.setText(last == null ? "最近发送：还没有收到过通知"
                : "最近发送 " + clock.format(new Date(BridgeService.lastPublishedAt())) + "\n" + last);
        if (tab == 3) logView.refresh();
    }

    private void node(int i, String name, String state, int color) {
        nodeText[i].setText(name + state);
        nodeIcon[i].setBackground(round(color, 26));
    }

    private void refreshNow() {
        page.removeCallbacks(refresh);
        page.post(refresh);
    }

    private void copyToken() {
        if (pairCode == null) return;
        ClipboardManager cm = (ClipboardManager) getSystemService(CLIPBOARD_SERVICE);
        cm.setPrimaryClip(ClipData.newPlainText("NotifyLink 配对码", pairCode.getText().toString()));
        Toast.makeText(this, "已复制配对码", Toast.LENGTH_SHORT).show();
    }

    private void resetToken() {
        String t = Pairing.regenerate(this);
        if (pairCode != null) pairCode.setText(t);
        AppLog.add(this, "配对码已重置，已断开现有客户端连接");
        BridgeService.disconnectClients();
        refreshNow();
        Toast.makeText(this, "新配对码：" + t, Toast.LENGTH_LONG).show();
    }

    private Button chip(String text, View.OnClickListener click) {
        Button b = new Button(this);
        b.setText(text);
        b.setAllCaps(false);
        b.setTextColor(Color.WHITE);
        b.setTextSize(12);
        b.setBackground(round(0xFF2A3650, 99));
        b.setMinHeight(dp(36));
        b.setMinimumHeight(dp(36));
        b.setMinWidth(0);
        b.setMinimumWidth(0);
        b.setPadding(dp(12), 0, dp(12), 0);
        b.setOnClickListener(click);
        return b;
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
        page.removeCallbacks(refresh);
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
        open(pm.isIgnoringBatteryOptimizations(getPackageName())
                ? new Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
                : new Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                        Uri.parse("package:" + getPackageName())));
    }

    /**
     * 优先用 res/drawable 里的自绘 ic_*；没有就退回系统内置图标。
     * 这样即使 GitHub 上只更新了 MainActivity.java、没上传图标资源，也能编译通过。
     */
    private int res(String name, int fallback) {
        int id = getResources().getIdentifier(name, "drawable", getPackageName());
        return id != 0 ? id : fallback;
    }

    // ---- 视图小工具 ----
    private int dp(int v) {
        return (int) (v * getResources().getDisplayMetrics().density);
    }

    private LinearLayout column() {
        LinearLayout l = new LinearLayout(this);
        l.setOrientation(LinearLayout.VERTICAL);
        return l;
    }

    private LinearLayout padded() {
        LinearLayout l = column();
        l.setPadding(dp(16), dp(16), dp(16), dp(16));
        return l;
    }

    private ScrollView scroll(View child) {
        ScrollView s = new ScrollView(this);
        s.addView(child);
        return s;
    }

    private GradientDrawable round(int color, int radius) {
        GradientDrawable d = new GradientDrawable();
        d.setColor(color);
        d.setCornerRadius(dp(radius));
        return d;
    }

    private void add(LinearLayout parent, View child) {
        LinearLayout.LayoutParams p = new LinearLayout.LayoutParams(-1, -2);
        p.bottomMargin = dp(10);
        parent.addView(child, p);
    }

    private LinearLayout card(LinearLayout parent) {
        LinearLayout c = padded();
        GradientDrawable bg = round(CARD, 16);
        bg.setStroke(dp(1), 0xFF2A3650);
        c.setBackground(bg);
        add(parent, c);
        return c;
    }

    private TextView text(LinearLayout parent, String s, int sp, int color) {
        TextView t = new TextView(this);
        t.setText(s);
        t.setTextSize(sp);
        t.setTextColor(color);
        parent.addView(t);
        return t;
    }

    private ImageView icon(LinearLayout parent, int res, int size, int pad) {
        ImageView v = new ImageView(this);
        v.setImageResource(res);
        v.setPadding(dp(pad), dp(pad), dp(pad), dp(pad));
        LinearLayout.LayoutParams p = new LinearLayout.LayoutParams(dp(size), dp(size));
        p.bottomMargin = dp(8);
        parent.addView(v, p);
        return v;
    }

    private void setIcon(Button b, int res) {
        Drawable d = getDrawable(res).mutate();
        d.setTint(Color.WHITE);
        b.setCompoundDrawablesRelativeWithIntrinsicBounds(d, null, null, null);
    }

    private Button button(LinearLayout parent, int color, int res, View.OnClickListener click) {
        Button b = new Button(this);
        b.setAllCaps(false);
        b.setTextSize(16);
        b.setTextColor(Color.WHITE);
        b.setBackground(round(color, 14));
        b.setMinHeight(dp(52));
        b.setPadding(dp(20), 0, dp(20), 0);
        b.setCompoundDrawablePadding(dp(8));
        setIcon(b, res);
        b.setOnClickListener(click);
        add(parent, b);
        return b;
    }

    /** 权限行：左侧功能图标，中间名称和状态，右侧对勾或警告。图标不加底部边距，避免整行看起来歪。 */
    private void row(LinearLayout parent, int i, int res, String name, View.OnClickListener click) {
        LinearLayout r = card(parent);
        r.setOrientation(LinearLayout.HORIZONTAL);
        r.setGravity(Gravity.CENTER_VERTICAL);
        r.setPadding(dp(14), dp(12), dp(14), dp(12));
        r.setOnClickListener(click);
        r.setFocusable(true);
        rowIcon[i][0] = plainIcon(res, 44, 10);
        r.addView(rowIcon[i][0]);
        LinearLayout mid = column();
        TextView title = text(mid, name, 16, Color.WHITE);
        title.setSingleLine(true);
        rowState[i] = text(mid, "", 13, DIM);
        LinearLayout.LayoutParams p = new LinearLayout.LayoutParams(0, -2, 1f);
        p.leftMargin = dp(14);
        r.addView(mid, p);
        rowIcon[i][1] = plainIcon(res("ic_check", android.R.drawable.star_on), 28, 2);
        r.addView(rowIcon[i][1]);
    }

    /** 不带底部边距的图标，供横向的行内使用。 */
    private ImageView plainIcon(int res, int size, int pad) {
        ImageView v = new ImageView(this);
        v.setImageResource(res);
        v.setPadding(dp(pad), dp(pad), dp(pad), dp(pad));
        v.setLayoutParams(new LinearLayout.LayoutParams(dp(size), dp(size)));
        return v;
    }

    private void actionRow(LinearLayout parent, int res, String title, String sub, View.OnClickListener click) {
        LinearLayout r = card(parent);
        r.setOrientation(LinearLayout.HORIZONTAL);
        r.setGravity(Gravity.CENTER_VERTICAL);
        r.setPadding(dp(14), dp(12), dp(14), dp(12));
        r.setOnClickListener(click);
        r.setFocusable(true);
        r.addView(plainIcon(res, 44, 10));
        LinearLayout mid = column();
        TextView t = text(mid, title, 16, Color.WHITE);
        t.setSingleLine(true);
        text(mid, sub, 12, DIM);
        LinearLayout.LayoutParams p = new LinearLayout.LayoutParams(0, -2, 1f);
        p.leftMargin = dp(14);
        r.addView(mid, p);
        TextView arrow = text(r, "›", 22, DIM);
        arrow.setGravity(Gravity.CENTER);
    }

    /** 各厂商自启动/启动管理页入口不同，按常见组件依次尝试，找不到就退回应用信息页。 */
    private void openAutostart() {
        String[][] candidates = {
            {"com.hihonor.systemmanager", "com.hihonor.systemmanager.appcontrol.activity.StartupAppControlActivity"},
            {"com.hihonor.systemmanager", "com.huawei.systemmanager.appcontrol.activity.StartupAppControlActivity"},
            {"com.huawei.systemmanager", "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity"},
            {"com.huawei.systemmanager", "com.huawei.systemmanager.optimize.bootstart.BootStartActivity"},
            {"com.miui.securitycenter", "com.miui.permcenter.autostart.AutoStartManagementActivity"},
            {"com.coloros.safecenter", "com.coloros.safecenter.startup.StaringUpActivity"},
            {"com.oplus.safecenter", "com.oplus.safecenter.startup.StaringUpActivity"},
            {"com.vivo.permissionmanager", "com.vivo.permissionmanager.activity.BgStartUpManagerActivity"},
            {"com.iqoo.secure", "com.iqoo.secure.ui.phoneoptimize.AddWhiteListActivity"},
            {"com.samsung.android.lool", "com.samsung.android.sm.ui.battery.BatteryActivity"},
        };
        PackageManager pm = getPackageManager();
        for (String[] c : candidates) {
            Intent i = new Intent();
            i.setComponent(new ComponentName(c[0], c[1]));
            if (pm.resolveActivity(i, 0) != null) {
                try {
                    startActivity(i);
                    return;
                } catch (Exception ignored) {
                }
            }
        }
        open(new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.parse("package:" + getPackageName())));
        Toast.makeText(this, "未找到自启动设置页，请在应用信息里手动允许自启动/后台运行",
                Toast.LENGTH_LONG).show();
    }
}
