// SPDX-License-Identifier: GPL-3.0-or-later
package dev.idroid.notifylink;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.Service;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.drawable.BitmapDrawable;
import android.graphics.drawable.Drawable;
import android.os.Build;
import android.os.IBinder;
import android.util.Base64;
import android.util.Log;

import java.io.BufferedReader;
import java.io.BufferedWriter;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStreamReader;
import java.io.OutputStreamWriter;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.text.SimpleDateFormat;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Date;
import java.util.Deque;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CopyOnWriteArraySet;

import org.json.JSONObject;

/**
 * 前台服务 + 127.0.0.1:8765 上的一行一条 JSON。
 *
 * iDroid / Droidmony 的 guest 网络直通宿主 socket（iDroid 的 kernel/bsd_net.cpp:2654 的 connect 就是 host(connect(...))），
 * 所以 iOS / 鸿蒙端连 127.0.0.1:8765 命中的就是这个服务，不需要局域网也不需要 root。
 * 只绑 loopback，不对外暴露。
 */
public final class BridgeService extends Service {
    static final int PORT = 8765;

    private static final String TAG = "NotifyBridge";
    private static final String CHANNEL = "bridge";
    private static final int NOTICE_ID = 1;
    private static final int REPLAY = 20;
    /** 60 秒没数据就发一行 ping（iOS 端读超时须大于 60 秒）：顺手探活，也让对端知道连接还活着。 */
    private static final long HEARTBEAT_MS = 60_000L;

    private static volatile BridgeService instance;
    private static volatile String lastError;

    /**
     * 最近 REPLAY 条，静态持有：服务被系统杀掉再起来，iOS 重连时还能补发，
     * 不依赖服务实例还活着。
     */
    private static final Deque<String> RECENT = new ArrayDeque<>();

    private final Set<Client> clients = new CopyOnWriteArraySet<>();
    private volatile boolean running;
    private volatile ServerSocket server;

    /** 包名 -> 图标 PNG 的 base64；空串表示取不到，避免反复尝试。 */
    private static final Map<String, String> ICON_CACHE = new ConcurrentHashMap<>();

    /** 把 App 图标缩成 96x96 PNG 转 base64，只在客户端明确索要时调用。 */
    private String iconBase64(String pkg) {
        if (pkg == null || pkg.isEmpty()) return null;
        String cached = ICON_CACHE.get(pkg);
        if (cached != null) return cached.isEmpty() ? null : cached;

        String result = "";
        try {
            Drawable d = getPackageManager().getApplicationIcon(pkg);
            Bitmap bmp;
            if (d instanceof BitmapDrawable && ((BitmapDrawable) d).getBitmap() != null) {
                bmp = Bitmap.createScaledBitmap(((BitmapDrawable) d).getBitmap(), 96, 96, true);
            } else {
                bmp = Bitmap.createBitmap(96, 96, Bitmap.Config.ARGB_8888);
                Canvas canvas = new Canvas(bmp);
                d.setBounds(0, 0, 96, 96);
                d.draw(canvas);
            }
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            bmp.compress(Bitmap.CompressFormat.PNG, 100, out);
            result = Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP);
        } catch (Exception e) {
            result = "";
        }
        ICON_CACHE.put(pkg, result);
        return result.isEmpty() ? null : result;
    }

    static boolean isRunning() {
        BridgeService s = instance;
        return s != null && s.running;
    }

    /** 当前连着的客户端数量，界面拿来判断「到底有没有人连上来」。 */
    static int clientCount() {
        BridgeService s = instance;
        return s == null ? 0 : s.clients.size();
    }

    /** 界面上的「发送测试通知」：不经过 NotificationListener，直接走 socket。 */
    static void publishTest() {
        try {
            JSONObject o = new JSONObject();
            o.put("id", "test-" + System.currentTimeMillis());
            o.put("pkg", "dev.idroid.test");
            o.put("app", "测试");
            o.put("title", "测试通知");
            o.put("text", "来自宿主 " + new SimpleDateFormat("HH:mm:ss", Locale.getDefault())
                    .format(new Date()));
            o.put("time", System.currentTimeMillis());
            publish(o.toString());
        } catch (Exception ignored) {
        }
    }

    /** 最近一条交给 socket 的内容，界面直接显示，用来确认「监听器到底有没有抓到通知」。 */
    static String lastPublished() {
        return lastPublished;
    }

    /** 最近一次 publish 的时间戳；界面定时刷新它，就能看出后台时发送线程有没有被冻结。 */
    static long lastPublishedAt() {
        return lastPublishedAt;
    }

    private static volatile String lastPublished;
    private static volatile long lastPublishedAt;

    /** 绑定失败之类的错误，给界面显示用。 */
    static String lastError() {
        return lastError;
    }

    /** 通知监听器把一行 JSON 交过来；服务没起来也先记着，起来后补发。 */
    static void publish(String line) {
        lastPublishedAt = System.currentTimeMillis();
        lastPublished = line.length() > 80 ? line.substring(0, 80) + "…" : line;
        synchronized (RECENT) {
            while (RECENT.size() >= REPLAY) RECENT.removeFirst();
            RECENT.addLast(line);
        }
        BridgeService s = instance;
        if (s != null) s.broadcast(line);
    }

    private static List<String> snapshot() {
        synchronized (RECENT) {
            return new ArrayList<>(RECENT);
        }
    }

    @Override public void onCreate() {
        super.onCreate();
        instance = this;
        startForegroundNotice();
        try {
            ServerSocket ss = new ServerSocket();
            ss.setReuseAddress(true);
            ss.bind(new InetSocketAddress(InetAddress.getByName("127.0.0.1"), PORT), 4);
            server = ss;
            lastError = null;
            running = true;
            Thread accept = new Thread(this::acceptLoop, "bridge-accept");
            accept.setDaemon(true);
            accept.start();
            Log.i(TAG, "listening on 127.0.0.1:" + PORT);
            AppLog.add(this, "桥接服务启动，监听 127.0.0.1:" + PORT);
        } catch (IOException e) {
            lastError = "绑定 127.0.0.1:" + PORT + " 失败（端口被占用？）：" + e.getMessage();
            running = false;
            Log.w(TAG, "cannot bind 127.0.0.1:" + PORT, e);
            AppLog.add(this, lastError);
            stopSelf();
        }
    }

    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        return START_STICKY;
    }

    @Override public IBinder onBind(Intent intent) {
        return null;
    }

    @Override public void onDestroy() {
        if (running) AppLog.add(this, "桥接服务停止");
        running = false;
        for (Client c : clients) c.close();
        clients.clear();
        try {
            if (server != null) server.close();
        } catch (IOException ignored) {
        }
        server = null;
        instance = null;
        super.onDestroy();
    }

    // ---- 服务端 ------------------------------------------------------------

    private void acceptLoop() {
        ServerSocket ss = server;
        while (running && ss != null) {
            Socket socket;
            try {
                socket = ss.accept();
            } catch (IOException e) {
                if (running) Log.w(TAG, "accept ended", e);
                break;
            }
            try {
                socket.setTcpNoDelay(true);
            } catch (IOException ignored) {
            }
            Client client = new Client(socket);
            clients.add(client);
            AppLog.add(this, "客户端已连接，等待配对码校验（当前 " + clients.size() + " 个）");
            Thread reader = new Thread(client::readClient, "bridge-client-read");
            reader.setDaemon(true);
            reader.start();
        }
    }

    /** 重置配对码后断开所有已连接的客户端，让它们用新码重新配对。 */
    static void disconnectClients() {
        BridgeService s = instance;
        if (s == null) return;
        for (Client c : new ArrayList<>(s.clients)) c.close();
    }

    private void broadcast(String line) {
        for (Client c : clients) c.offer(line);
    }

    private final class Client implements Runnable {
        private final Socket socket;
        private final Deque<String> queue = new ArrayDeque<>();
        private boolean closed;

        Client(Socket socket) {
            this.socket = socket;
        }

        synchronized void offer(String line) {
            if (closed) return;
            if (queue.size() >= 200) queue.removeFirst();  // 客户端跟不上就丢最老的
            queue.addLast(line);
            notifyAll();
        }

        @Override public void run() {
            long lastWrite = System.currentTimeMillis();
            try (BufferedWriter out = new BufferedWriter(new OutputStreamWriter(
                    socket.getOutputStream(), StandardCharsets.UTF_8))) {
                while (running) {
                    String line = null;
                    synchronized (this) {
                        long deadline = lastWrite + HEARTBEAT_MS;
                        while (queue.isEmpty() && !closed && running) {
                            long waitMs = deadline - System.currentTimeMillis();
                            if (waitMs <= 0) break;
                            wait(waitMs);
                        }
                        if (closed || !running) return;
                        if (!queue.isEmpty()) line = queue.removeFirst();
                    }
                    if (line == null) line = "{\"ping\":" + System.currentTimeMillis() + "}";
                    out.write(line);
                    out.write('\n');
                    out.flush();
                    lastWrite = System.currentTimeMillis();
                }
            } catch (Exception ignored) {
                // 客户端断开是常态
            } finally {
                close();
            }
        }

        /** 读 iOS 发来的内容：首行必须是 {"auth":"配对码"}，校验通过后才开始推送通知。 */
        void readClient() {
            try (BufferedReader in = new BufferedReader(new InputStreamReader(
                    socket.getInputStream(), StandardCharsets.UTF_8))) {
                socket.setSoTimeout(10000);
                String first = in.readLine();
                String token = null;
                try {
                    if (first != null) token = new JSONObject(first).optString("auth", null);
                } catch (Exception ignored) {
                }
                if (!Pairing.check(BridgeService.this, token)) {
                    try {
                        socket.getOutputStream().write(
                                "{\"auth_denied\":1}\n".getBytes(StandardCharsets.UTF_8));
                        socket.getOutputStream().flush();
                    } catch (Exception ignored) {
                    }
                    AppLog.add(BridgeService.this, "客户端配对码校验失败，已断开");
                    close();
                    return;
                }
                socket.setSoTimeout(0);
                AppLog.add(BridgeService.this, "客户端配对校验通过");

                // 校验通过后才把连接交给写线程，开始发 hello/补发/实时通知。
                offer("{\"hello\":1,\"replay\":" + REPLAY + "}");
                for (String line : snapshot()) offer(line);
                Thread writer = new Thread(this, "bridge-client");
                writer.setDaemon(true);
                writer.start();

                String line;
                while ((line = in.readLine()) != null) {
                    try {
                        JSONObject o = new JSONObject(line);
                        String pkg = o.optString("need_icon", "");
                        if (!pkg.isEmpty()) {
                            String png = iconBase64(pkg);
                            if (png != null) {
                                JSONObject r = new JSONObject();
                                r.put("pkg_icon", pkg);
                                r.put("png", png);
                                offer(r.toString());
                                AppLog.add(BridgeService.this, "向客户端发送应用图标：" + pkg);
                            }
                        }
                    } catch (Exception ignored) {
                    }
                }
            } catch (Exception ignored) {
            } finally {
                close();
            }
        }

        void close() {
            boolean first;
            synchronized (this) {
                first = !closed;
                closed = true;
                notifyAll();
            }
            clients.remove(this);
            try {
                socket.close();
            } catch (IOException ignored) {
            }
            if (first) AppLog.add(BridgeService.this, "客户端断开（当前 " + clients.size() + " 个）");
        }
    }

    // ---- 前台通知 ----------------------------------------------------------

    private void startForegroundNotice() {
        NotificationManager nm = getSystemService(NotificationManager.class);
        if (Build.VERSION.SDK_INT >= 26) {
            nm.createNotificationChannel(new NotificationChannel(CHANNEL, "通知桥",
                    NotificationManager.IMPORTANCE_LOW));
        }
        Notification.Builder builder = Build.VERSION.SDK_INT >= 26
                ? new Notification.Builder(this, CHANNEL)
                : new Notification.Builder(this);
        Notification notice = builder
                .setContentTitle("通知桥运行中")
                .setContentText("宿主通知会转发到 iDroid / Droidmony，端口 " + PORT)
                .setSmallIcon(android.R.drawable.stat_notify_chat)
                .setOngoing(true)
                .setShowWhen(false)
                .setCategory(Notification.CATEGORY_SERVICE)
                .build();
        // targetSdk 34+ 必须带类型，否则 startForeground 抛 MissingForegroundServiceTypeException
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(NOTICE_ID, notice, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE);
        } else {
            startForeground(NOTICE_ID, notice);
        }
    }
}
