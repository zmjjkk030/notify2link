// SPDX-License-Identifier: GPL-3.0-or-later
package dev.idroid.notifylink;

import android.content.Context;
import android.content.SharedPreferences;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.Locale;

/** 两端配对码：Android 端生成并展示，iOS 端连接时在首行发送 {"auth":"..."}。 */
final class Pairing {
    private static final String PREFS = "notifylink";
    private static final String KEY = "pair_token";

    private Pairing() {
    }

    /** 没有、或旧版留下的不是 4 位数字，就生成新的 4 位数字码并保存。 */
    static synchronized String token(Context c) {
        SharedPreferences p = c.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
        String t = p.getString(KEY, null);
        if (t == null || !t.matches("\\d{4}")) {
            t = generate();
            p.edit().putString(KEY, t).apply();
        }
        return t;
    }

    static synchronized String regenerate(Context c) {
        String t = generate();
        c.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString(KEY, t).apply();
        return t;
    }

    static boolean check(Context c, String candidate) {
        if (candidate == null) return false;
        String expected = normalize(token(c));
        String got = normalize(candidate);
        return MessageDigest.isEqual(expected.getBytes(StandardCharsets.UTF_8),
                got.getBytes(StandardCharsets.UTF_8));
    }

    private static String normalize(String s) {
        return s == null ? "" : s.trim().toUpperCase(Locale.ROOT);
    }

    private static String generate() {
        SecureRandom rnd = new SecureRandom();
        return String.format(Locale.ROOT, "%04d", rnd.nextInt(10000));
    }
}
