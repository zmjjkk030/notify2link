// SPDX-License-Identifier: GPL-3.0-or-later
package dev.idroid.notifylink;

import android.app.Activity;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.graphics.drawable.Drawable;
import android.os.Bundle;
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

/** 选择哪些 App 的通知需要转发；首次使用（没配置过）默认全部转发。 */
public final class AppFilterActivity extends Activity {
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

    private final List<Entry> all = new ArrayList<>();
    private final List<Entry> shown = new ArrayList<>();
    private final Set<String> enabled = new HashSet<>();
    private AppAdapter adapter;

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        setTitle("选择要转发的应用");

        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setFitsSystemWindows(true);
        int pad = dp(12);

        EditText search = new EditText(this);
        search.setHint("搜索应用名");
        search.setSingleLine(true);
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
        root.addView(search);

        LinearLayout tools = new LinearLayout(this);
        tools.setOrientation(LinearLayout.HORIZONTAL);
        Button allBtn = new Button(this);
        allBtn.setText("全选");
        allBtn.setOnClickListener(v -> setAll(true));
        Button noneBtn = new Button(this);
        noneBtn.setText("全不选");
        noneBtn.setOnClickListener(v -> setAll(false));
        Button saveBtn = new Button(this);
        saveBtn.setText("保存");
        saveBtn.setOnClickListener(v -> finish());
        tools.addView(allBtn);
        tools.addView(noneBtn);
        tools.addView(saveBtn);
        root.addView(tools);

        ListView list = new ListView(this);
        list.setDivider(null);
        adapter = new AppAdapter();
        list.setAdapter(adapter);
        root.addView(list, new LinearLayout.LayoutParams(-1, 0, 1f));

        setContentView(root);

        loadApps();
        Set<String> saved = AppFilter.enabled(this);
        if (saved == null) {
            // 从未配置过：默认全部勾选。
            for (Entry e : all) enabled.add(e.pkg);
        } else {
            enabled.addAll(saved);
        }
        filter("");
    }

    private void loadApps() {
        PackageManager pm = getPackageManager();
        for (ApplicationInfo info : pm.getInstalledApplications(0)) {
            if (info.packageName.equals(getPackageName())) continue;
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
        AppFilter.save(this, enabled);
        adapter.notifyDataSetChanged();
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
                LinearLayout row = new LinearLayout(AppFilterActivity.this);
                row.setOrientation(LinearLayout.HORIZONTAL);
                row.setGravity(Gravity.CENTER_VERTICAL);
                row.setPadding(dp(16), dp(8), dp(12), dp(8));

                ImageView icon = new ImageView(AppFilterActivity.this);
                icon.setLayoutParams(new LinearLayout.LayoutParams(dp(40), dp(40)));
                TextView label = new TextView(AppFilterActivity.this);
                label.setTextSize(16);
                LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(0, -2, 1f);
                lp.leftMargin = dp(12);
                label.setLayoutParams(lp);
                CheckBox box = new CheckBox(AppFilterActivity.this);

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
                e.icon = e.info.loadIcon(AppFilterActivity.this.getPackageManager());
            }
            h.icon.setImageDrawable(e.icon);
            h.label.setText(e.label);
            h.box.setOnCheckedChangeListener(null);
            h.box.setChecked(enabled.contains(e.pkg));
            h.box.setOnCheckedChangeListener((buttonView, isChecked) -> {
                if (isChecked) enabled.add(e.pkg);
                else enabled.remove(e.pkg);
                AppFilter.save(AppFilterActivity.this, enabled);
            });
            return convertView;
        }
    }
}
