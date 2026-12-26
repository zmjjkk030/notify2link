// SPDX-License-Identifier: GPL-3.0-or-later
package dev.idroid.notifylink;

import android.content.Context;
import android.content.SharedPreferences;

import java.util.HashSet;
import java.util.Set;

/** 哪些 App 的通知需要转发。从未配置过（没有 key）表示全部放行。 */
final class AppFilter {
    private static final String PREFS = "notifylink";
    private static final String KEY = "enabled_pkgs";

    private AppFilter() {
    }

    private static SharedPreferences prefs(Context c) {
        return c.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
    }

    /** null = 没配置过，全部放行；否则只放行集合里的包名。 */
    static Set<String> enabled(Context c) {
        return prefs(c).getStringSet(KEY, null);
    }

    static boolean isAllowed(Context c, String pkg) {
        Set<String> set = enabled(c);
        return set == null || set.contains(pkg);
    }

    static void save(Context c, Set<String> pkgs) {
        prefs(c).edit().putStringSet(KEY, new HashSet<>(pkgs)).apply();
    }

    /** -1 表示“全部”。 */
    static int enabledCount(Context c) {
        Set<String> set = enabled(c);
        return set == null ? -1 : set.size();
    }
}
