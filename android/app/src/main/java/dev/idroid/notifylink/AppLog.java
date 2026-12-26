// SPDX-License-Identifier: GPL-3.0-or-later
package dev.idroid.notifylink;

import android.content.Context;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.InputStreamReader;
import java.io.OutputStreamWriter;
import java.io.Writer;
import java.nio.charset.StandardCharsets;
import java.text.SimpleDateFormat;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Date;
import java.util.Deque;
import java.util.List;
import java.util.Locale;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** 使用日志：内存里保留最近 300 条，并异步落到 files/notifylink.log，重启后还在。 */
final class AppLog {
    private static final int LIMIT = 300;
    private static final Object LOCK = new Object();
    private static final Deque<String> LINES = new ArrayDeque<>();
    private static final SimpleDateFormat FMT = new SimpleDateFormat("MM-dd HH:mm:ss", Locale.getDefault());
    private static final ExecutorService IO = Executors.newSingleThreadExecutor();
    private static boolean loaded;
    private static File file;

    private AppLog() {
    }

    static void init(Context ctx) {
        if (ctx == null) return;
        synchronized (LOCK) {
            if (loaded) return;
            loaded = true;
            file = new File(ctx.getApplicationContext().getFilesDir(), "notifylink.log");
            if (!file.exists()) return;
            try (BufferedReader r = new BufferedReader(new InputStreamReader(
                    new FileInputStream(file), StandardCharsets.UTF_8))) {
                String line;
                while ((line = r.readLine()) != null) {
                    if (line.isEmpty()) continue;
                    LINES.addLast(line);
                    while (LINES.size() > LIMIT) LINES.removeFirst();
                }
            } catch (Exception ignored) {
            }
        }
    }

    static void add(Context ctx, String text) {
        if (ctx == null || text == null) return;
        init(ctx);
        synchronized (LOCK) {
            LINES.addLast(FMT.format(new Date()) + "  " + text);
            while (LINES.size() > LIMIT) LINES.removeFirst();
        }
        final Context app = ctx.getApplicationContext();
        IO.execute(() -> save(app));
    }

    private static void save(Context app) {
        synchronized (LOCK) {
            if (file == null) return;
            File tmp = new File(app.getFilesDir(), "notifylink.log.tmp");
            try (Writer w = new OutputStreamWriter(new FileOutputStream(tmp), StandardCharsets.UTF_8)) {
                for (String l : LINES) {
                    w.write(l);
                    w.write('\n');
                }
            } catch (Exception ignored) {
                return;
            }
            if (file.exists()) file.delete();
            tmp.renameTo(file);
        }
    }

    static List<String> lines() {
        synchronized (LOCK) {
            return new ArrayList<>(LINES);
        }
    }

    static void clear(Context ctx) {
        if (ctx == null) return;
        init(ctx);
        synchronized (LOCK) {
            LINES.clear();
            if (file != null && file.exists()) file.delete();
        }
    }
}
