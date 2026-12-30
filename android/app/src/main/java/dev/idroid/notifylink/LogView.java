// SPDX-License-Identifier: GPL-3.0-or-later
package dev.idroid.notifylink;

import android.app.Activity;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.Drawable;
import android.graphics.drawable.GradientDrawable;
import android.view.Gravity;
import android.view.View;
import android.widget.Button;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;

import java.util.List;

/** 「日志」标签页：按时间倒序显示最近的使用日志，支持复制和清空。 */
public final class LogView extends LinearLayout {
    private static final int BG = 0xFF0F1626, CARD = 0xFF1B2438, BORDER = 0xFF2A3650, DIM = 0xFF9AA7C0;

    private final Activity activity;
    private final TextView body;
    private final TextView summary;

    public LogView(Activity activity) {
        super(activity);
        this.activity = activity;
        AppLog.init(activity);
        setOrientation(VERTICAL);
        setBackgroundColor(BG);
        setPadding(dp(16), dp(12), dp(16), dp(12));

        LinearLayout head = new LinearLayout(activity);
        head.setOrientation(HORIZONTAL);
        head.setGravity(Gravity.CENTER_VERTICAL);
        TextView title = new TextView(activity);
        title.setText("使用日志");
        title.setTextSize(20);
        title.setTextColor(Color.WHITE);
        head.addView(title, new LayoutParams(0, -2, 1f));
        summary = new TextView(activity);
        summary.setTextColor(DIM);
        summary.setTextSize(12);
        head.addView(summary);
        addView(head, new LayoutParams(-1, -2));

        LinearLayout tools = new LinearLayout(activity);
        tools.setOrientation(HORIZONTAL);
        tools.setPadding(0, dp(10), 0, dp(10));
        Button copy = chip("复制全部", android.R.drawable.ic_menu_share, v -> copyAll());
        Button clear = chip("清空", android.R.drawable.ic_menu_close_clear_cancel, v -> {
            AppLog.clear(activity);
            refresh();
        });
        tools.addView(copy);
        LayoutParams cp = new LayoutParams(-2, -2);
        cp.leftMargin = dp(8);
        tools.addView(clear, cp);
        addView(tools, new LayoutParams(-1, -2));

        ScrollView scroll = new ScrollView(activity);
        body = new TextView(activity);
        body.setTextColor(0xFFD6DEEC);
        body.setTextSize(12);
        body.setTypeface(Typeface.MONOSPACE);
        body.setLineSpacing(dp(3), 1f);
        body.setPadding(dp(14), dp(14), dp(14), dp(14));
        GradientDrawable bg = new GradientDrawable();
        bg.setColor(CARD);
        bg.setCornerRadius(dp(14));
        bg.setStroke(dp(1), BORDER);
        body.setBackground(bg);
        body.setTextIsSelectable(true);
        scroll.addView(body, new FrameLayout.LayoutParams(-1, -2));
        addView(scroll, new LayoutParams(-1, 0, 1f));

        refresh();
    }

    public void refresh() {
        List<String> lines = AppLog.lines();
        StringBuilder sb = new StringBuilder();
        for (int i = lines.size() - 1; i >= 0; i--) {
            sb.append(lines.get(i)).append('\n');
        }
        String text = lines.isEmpty()
                ? "还没有使用日志。\n启动桥接、连接接收端（iDroid / Droidmony）、转发通知等事件会记录在这里。"
                : sb.toString();
        if (!text.contentEquals(body.getText())) {
            body.setText(text);
        }
        summary.setText("共 " + lines.size() + " 条");
    }

    private void copyAll() {
        List<String> lines = AppLog.lines();
        StringBuilder sb = new StringBuilder();
        for (String l : lines) {
            sb.append(l).append('\n');
        }
        ClipboardManager cm = (ClipboardManager) activity.getSystemService(Context.CLIPBOARD_SERVICE);
        cm.setPrimaryClip(ClipData.newPlainText("NotifyLink 日志", sb.toString()));
        Toast.makeText(activity, "已复制 " + lines.size() + " 条日志", Toast.LENGTH_SHORT).show();
    }

    private Button chip(String text, int iconRes, View.OnClickListener click) {
        Button b = new Button(activity);
        b.setText(text);
        b.setAllCaps(false);
        b.setTextColor(Color.WHITE);
        b.setTextSize(12);
        b.setBackground(round(CARD, 99));
        b.setMinHeight(dp(36));
        b.setMinimumHeight(dp(36));
        b.setMinWidth(0);
        b.setMinimumWidth(0);
        b.setPadding(dp(12), 0, dp(14), 0);
        Drawable d = activity.getResources().getDrawable(iconRes, activity.getTheme()).mutate();
        d.setTint(Color.WHITE);
        b.setCompoundDrawablesRelativeWithIntrinsicBounds(d, null, null, null);
        b.setCompoundDrawablePadding(dp(4));
        b.setOnClickListener(click);
        return b;
    }

    private Drawable round(int color, int radius) {
        GradientDrawable d = new GradientDrawable();
        d.setColor(color);
        d.setCornerRadius(dp(radius));
        return d;
    }

    private int dp(int v) {
        return (int) (v * getResources().getDisplayMetrics().density);
    }
}
