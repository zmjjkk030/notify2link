// SPDX-License-Identifier: GPL-3.0-or-later
package dev.idroid.notifylink;

import android.app.Activity;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.content.res.ColorStateList;
import android.graphics.Color;
import android.graphics.drawable.ColorDrawable;
import android.graphics.drawable.Drawable;
import android.graphics.drawable.GradientDrawable;
import android.graphics.drawable.RippleDrawable;
import android.text.Editable;
import android.text.TextWatcher;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.BaseAdapter;
import android.widget.Button;
import android.widget.EditText;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ListView;
import android.widget.Switch;
import android.widget.TextView;

import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Set;

/** 「应用」标签页：搜索 + 开关管理哪些 App 的通知需要转发；首次使用默认全部开启。 */
public final class AppFilterView extends LinearLayout {
    private static final int BG = 0xFF0F1626, CARD = 0xFF1B2438, BORDER = 0xFF2A3650,
            DIM = 0xFF9AA7C0, BLUE = 0xFF3B6FF5, OFF = 0xFF39445C, WHITE = Color.WHITE;

    private static final class Entry {
        String label;
        String pkg;
        ApplicationInfo info;
        Drawable icon;
    }

    private static final class Holder {
        ImageView icon;
        TextView name;
        TextView pkg;
        Switch toggle;
    }

    private final Activity activity;
    private final List<Entry> all = new ArrayList<>();
    private final List<Entry> shown = new ArrayList<>();
    private final Set<String> enabled = new HashSet<>();
    private TextView summary;
    private AppAdapter adapter;

    public AppFilterView(Activity activity) {
        super(activity);
        this.activity = activity;
        setOrientation(VERTICAL);
        setBackgroundColor(BG);
        setPadding(dp(16), dp(12), dp(16), 0);

        // 标题 + 计数
        LinearLayout titleRow = new LinearLayout(activity);
        titleRow.setOrientation(HORIZONTAL);
        titleRow.setGravity(Gravity.CENTER_VERTICAL);
        TextView title = new TextView(activity);
        title.setText("转发哪些应用");
        title.setTextSize(20);
        title.setTextColor(WHITE);
        titleRow.addView(title, new LayoutParams(0, -2, 1f));
        summary = new TextView(activity);
        summary.setTextColor(DIM);
        summary.setTextSize(12);
        titleRow.addView(summary);
        addView(titleRow, new LayoutParams(-1, -2));

        // 搜索框
        EditText search = new EditText(activity);
        search.setHint("搜索应用名或包名");
        search.setSingleLine(true);
        search.setTextColor(WHITE);
        search.setHintTextColor(DIM);
        search.setTextSize(14);
        search.setBackground(round(CARD, 12));
        search.setPadding(dp(12), dp(10), dp(12), dp(10));
        search.setCompoundDrawablesRelativeWithIntrinsicBounds(
                tint(android.R.drawable.ic_menu_search, DIM), null, null, null);
        search.setCompoundDrawablePadding(dp(8));
        search.addTextChangedListener(new TextWatcher() {
            @Override public void beforeTextChanged(CharSequence s, int a, int b, int c) {
            }

            @Override public void onTextChanged(CharSequence s, int a, int b, int c) {
                filter(s == null ? "" : s.toString());
            }

            @Override public void afterTextChanged(Editable s) {
            }
        });
        LayoutParams sp = new LayoutParams(-1, -2);
        sp.topMargin = dp(12);
        addView(search, sp);

        // 快捷按钮
        LinearLayout chips = new LinearLayout(activity);
        chips.setOrientation(HORIZONTAL);
        Button on = chip("全部开启", res("ic_check", android.R.drawable.ic_menu_add), v -> setAll(true));
        Button off = chip("全部关闭", android.R.drawable.ic_menu_close_clear_cancel, v -> setAll(false));
        chips.addView(on);
        LayoutParams op = new LayoutParams(-2, -2);
        op.leftMargin = dp(8);
        chips.addView(off, op);
        LayoutParams cp = new LayoutParams(-1, -2);
        cp.topMargin = dp(10);
        cp.bottomMargin = dp(6);
        addView(chips, cp);

        // 列表
        ListView list = new ListView(activity);
        list.setDivider(new ColorDrawable(BG));
        list.setDividerHeight(dp(8));
        list.setBackgroundColor(BG);
        list.setClipToPadding(false);
        list.setPadding(0, dp(2), 0, dp(12));
        adapter = new AppAdapter();
        list.setAdapter(adapter);

        TextView empty = new TextView(activity);
        empty.setText("没有匹配的应用");
        empty.setTextColor(DIM);
        empty.setTextSize(14);
        empty.setGravity(Gravity.CENTER);
        empty.setVisibility(View.GONE);
        addView(empty, new LayoutParams(-1, 0, 1f));
        list.setEmptyView(empty);
        addView(list, new LayoutParams(-1, 0, 1f));

        loadApps();
        Set<String> saved = AppFilter.enabled(activity);
        if (saved == null) {
            // 从未配置过：默认全部开启。
            for (Entry e : all) enabled.add(e.pkg);
        } else {
            enabled.addAll(saved);
        }
        refreshSummary();
        filter("");
    }

    private void loadApps() {
        PackageManager pm = activity.getPackageManager();
        for (ApplicationInfo info : pm.getInstalledApplications(0)) {
            if (info.packageName.equals(activity.getPackageName())) continue;
            Entry e = new Entry();
            e.pkg = info.packageName;
            e.info = info;
            CharSequence label = info.loadLabel(pm);
            e.label = label == null ? info.packageName : label.toString();
            all.add(e);
        }
        Collections.sort(all, new Comparator<Entry>() {
            @Override public int compare(Entry a, Entry b) {
                return a.label.compareToIgnoreCase(b.label);
            }
        });
    }

    private void filter(String q) {
        String query = q == null ? "" : q.trim().toLowerCase(Locale.getDefault());
        shown.clear();
        for (Entry e : all) {
            if (query.isEmpty()
                    || e.label.toLowerCase(Locale.getDefault()).contains(query)
                    || e.pkg.toLowerCase(Locale.ROOT).contains(query)) {
                shown.add(e);
            }
        }
        adapter.notifyDataSetChanged();
    }

    private void setAll(boolean on) {
        for (Entry e : shown) {
            if (on) enabled.add(e.pkg);
            else enabled.remove(e.pkg);
        }
        AppFilter.save(activity, enabled);
        AppLog.add(activity, (on ? "全部开启" : "全部关闭") + "当前列表的 " + shown.size() + " 个应用");
        refreshSummary();
        adapter.notifyDataSetChanged();
    }

    private void setAppEnabled(Entry e, boolean on) {
        if (on) {
            enabled.add(e.pkg);
            AppLog.add(activity, "允许转发：" + e.label);
        } else {
            enabled.remove(e.pkg);
            AppLog.add(activity, "取消转发：" + e.label);
        }
        AppFilter.save(activity, enabled);
        refreshSummary();
    }

    private void refreshSummary() {
        int count = 0;
        for (Entry e : all) if (enabled.contains(e.pkg)) count++;
        summary.setText("已开启 " + count + " / " + all.size());
    }

    private int res(String name, int fallback) {
        int id = activity.getResources().getIdentifier(name, "drawable", activity.getPackageName());
        return id != 0 ? id : fallback;
    }

    private Drawable tint(int resId, int color) {
        Drawable d = activity.getResources().getDrawable(resId, activity.getTheme()).mutate();
        d.setTint(color);
        return d;
    }

    private Drawable round(int color, int radius) {
        GradientDrawable d = new GradientDrawable();
        d.setColor(color);
        d.setCornerRadius(dp(radius));
        return d;
    }

    private Button chip(String text, int iconRes, View.OnClickListener click) {
        Button b = new Button(activity);
        b.setText(text);
        b.setAllCaps(false);
        b.setTextColor(WHITE);
        b.setTextSize(12);
        b.setBackground(round(CARD, 99));
        b.setMinHeight(dp(36));
        b.setMinimumHeight(dp(36));
        b.setMinWidth(0);
        b.setMinimumWidth(0);
        b.setPadding(dp(12), 0, dp(14), 0);
        b.setCompoundDrawablesRelativeWithIntrinsicBounds(tint(iconRes, Color.WHITE), null, null, null);
        b.setCompoundDrawablePadding(dp(4));
        b.setOnClickListener(click);
        return b;
    }

    private int dp(int v) {
        return (int) (v * getResources().getDisplayMetrics().density);
    }

    private final class AppAdapter extends BaseAdapter {
        @Override public int getCount() {
            return shown.size();
        }

        @Override public Object getItem(int position) {
            return shown.get(position);
        }

        @Override public long getItemId(int position) {
            return position;
        }

        @Override public View getView(int position, View convertView, ViewGroup parent) {
            Holder h;
            if (convertView == null) {
                LinearLayout row = new LinearLayout(activity);
                row.setOrientation(HORIZONTAL);
                row.setGravity(Gravity.CENTER_VERTICAL);
                GradientDrawable bg = (GradientDrawable) round(CARD, 14);
                bg.setStroke(dp(1), BORDER);
                row.setBackground(bg);
                row.setForeground(new RippleDrawable(
                        ColorStateList.valueOf(0x22FFFFFF), null, null));
                row.setPadding(dp(12), dp(10), dp(10), dp(10));

                ImageView icon = new ImageView(activity);
                row.addView(icon, new LayoutParams(dp(44), dp(44)));

                LinearLayout mid = new LinearLayout(activity);
                mid.setOrientation(VERTICAL);
                TextView name = new TextView(activity);
                name.setTextSize(16);
                name.setTextColor(WHITE);
                TextView pkg = new TextView(activity);
                pkg.setTextSize(11);
                pkg.setTextColor(DIM);
                pkg.setSingleLine(true);
                mid.addView(name);
                mid.addView(pkg);
                LayoutParams mp = new LayoutParams(0, -2, 1f);
                mp.leftMargin = dp(12);
                row.addView(mid, mp);

                Switch sw = new Switch(activity);
                sw.setShowText(false);
                sw.setThumbTintList(ColorStateList.valueOf(WHITE));
                sw.setTrackTintList(new ColorStateList(
                        new int[][]{{android.R.attr.state_checked}, {}},
                        new int[]{BLUE, OFF}));
                sw.setPadding(0, 0, 0, 0);
                row.addView(sw);

                h = new Holder();
                h.icon = icon;
                h.name = name;
                h.pkg = pkg;
                h.toggle = sw;
                row.setTag(h);
                convertView = row;
            } else {
                h = (Holder) convertView.getTag();
            }

            final Entry e = shown.get(position);
            if (e.icon == null) {
                e.icon = e.info.loadIcon(activity.getPackageManager());
            }
            h.icon.setImageDrawable(e.icon);
            h.name.setText(e.label);
            h.pkg.setText(e.pkg);
            h.toggle.setOnCheckedChangeListener(null);
            h.toggle.setChecked(enabled.contains(e.pkg));
            h.toggle.setOnCheckedChangeListener((buttonView, isChecked) -> setAppEnabled(e, isChecked));
            convertView.setOnClickListener(v -> {
                boolean on = !enabled.contains(e.pkg);
                setAppEnabled(e, on);
                adapter.notifyDataSetChanged();
            });
            return convertView;
        }
    }
}
