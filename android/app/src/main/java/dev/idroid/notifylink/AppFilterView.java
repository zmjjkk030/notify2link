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
import android.text.Editable;
import android.text.TextWatcher;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.BaseAdapter;
import android.widget.Button;
import android.widget.CheckBox;
import android.widget.EditText;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ListView;
import android.widget.TextView;

import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Set;

/** 「应用」标签页：搜索 + 勾选哪些 App 的通知需要转发；首次使用默认全部勾选。 */
public final class AppFilterView extends LinearLayout {
    private static final int CARD = 0xFF1B2438, DIM = 0xFF9AA7C0, BG = 0xFF0F1626;

    private static final class Entry {
        String label;
        String pkg;
        ApplicationInfo info;
        Drawable icon;
    }

    private static final class Holder {
        ImageView icon;
        TextView label;
        CheckBox box;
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
        int pad = dp(12);

        EditText search = new EditText(activity);
        search.setHint("搜索应用名");
        search.setSingleLine(true);
        search.setTextColor(Color.WHITE);
        search.setHintTextColor(DIM);
        search.setBackground(round(CARD));
        search.setPadding(pad, pad, pad, pad);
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
        sp.bottomMargin = dp(8);
        addView(search, sp);

        LinearLayout tools = new LinearLayout(activity);
        tools.setOrientation(HORIZONTAL);
        Button allBtn = smallButton("全选", android.R.drawable.ic_menu_add, v -> setAll(true));
        Button noneBtn = smallButton("全不选", android.R.drawable.ic_menu_close_clear_cancel, v -> setAll(false));
        tools.addView(allBtn, new LayoutParams(0, -2, 1f));
        tools.addView(noneBtn, new LayoutParams(0, -2, 1f));
        addView(tools, new LayoutParams(-1, -2));

        summary = new TextView(activity);
        summary.setTextColor(DIM);
        summary.setTextSize(12);
        summary.setPadding(0, dp(4), 0, dp(8));
        addView(summary);

        ListView list = new ListView(activity);
        list.setDivider(new ColorDrawable(BG));
        list.setDividerHeight(dp(6));
        list.setBackgroundColor(BG);
        adapter = new AppAdapter();
        list.setAdapter(adapter);
        addView(list, new LayoutParams(-1, 0, 1f));

        loadApps();
        Set<String> saved = AppFilter.enabled(activity);
        if (saved == null) {
            // 从未配置过：默认全部勾选。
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
        AppLog.add(activity, (on ? "全选" : "取消") + "当前列表的 " + shown.size() + " 个应用");
        refreshSummary();
        adapter.notifyDataSetChanged();
    }

    private void refreshSummary() {
        int count = 0;
        for (Entry e : all) if (enabled.contains(e.pkg)) count++;
        summary.setText("已选 " + count + " / " + all.size() + " 个应用（只转发勾选的）");
    }

    private Drawable round(int color) {
        GradientDrawable d = new GradientDrawable();
        d.setColor(color);
        d.setCornerRadius(dp(12));
        return d;
    }

    private Button smallButton(String text, int iconRes, View.OnClickListener click) {
        Button b = new Button(activity);
        b.setText(text);
        b.setAllCaps(false);
        b.setTextColor(Color.WHITE);
        b.setTextSize(13);
        b.setBackground(round(CARD));
        Drawable d = activity.getResources().getDrawable(iconRes, activity.getTheme()).mutate();
        d.setTint(Color.WHITE);
        b.setCompoundDrawablesWithIntrinsicBounds(d, null, null, null);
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
                row.setBackground(round(CARD));
                row.setPadding(dp(12), dp(10), dp(10), dp(10));

                ImageView icon = new ImageView(activity);
                icon.setLayoutParams(new LayoutParams(dp(40), dp(40)));
                TextView label = new TextView(activity);
                label.setTextSize(15);
                label.setTextColor(Color.WHITE);
                LayoutParams lp = new LayoutParams(0, -2, 1f);
                lp.leftMargin = dp(12);
                label.setLayoutParams(lp);
                CheckBox box = new CheckBox(activity);
                box.setButtonTintList(ColorStateList.valueOf(Color.WHITE));

                row.addView(icon);
                row.addView(label);
                row.addView(box);
                h = new Holder();
                h.icon = icon;
                h.label = label;
                h.box = box;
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
            h.label.setText(e.label);
            h.box.setOnCheckedChangeListener(null);
            h.box.setChecked(enabled.contains(e.pkg));
            h.box.setOnCheckedChangeListener((buttonView, isChecked) -> {
                if (isChecked) {
                    enabled.add(e.pkg);
                    AppLog.add(activity, "允许转发：" + e.label);
                } else {
                    enabled.remove(e.pkg);
                    AppLog.add(activity, "取消转发：" + e.label);
                }
                AppFilter.save(activity, enabled);
                refreshSummary();
            });
            return convertView;
        }
    }
}
