// SPDX-License-Identifier: GPL-3.0-or-later
package dev.idroid.notifylink;

import android.app.Notification;
import android.content.ComponentName;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.os.Bundle;
import android.service.notification.NotificationListenerService;
import android.service.notification.StatusBarNotification;
import android.util.Log;

import org.json.JSONObject;

import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * 读宿主通知，拼成一行 JSON 交给 BridgeService。
 *
 * 过滤掉的三类：组摘要（微信"3 条新消息"那种聚合行）、常驻通知（前台服务、播放器）、
 * 正文标题都空的。其余原样转发，标题/正文超长截到 MAX_TEXT。
 */
public final class NotifyListener extends NotificationListenerService {
    private static final String TAG = "NotifyBridge";
    /** 有些 app 的正文能到几万字，截断免得一帧把 socket 缓冲和 iOS 内存顶爆。 */
    private static final int MAX_TEXT = 2000;

    /** 系统是否真的绑定了监听器；「已授权」只代表设置，不代表服务活着。 */
    private static volatile boolean connected;

    private final Map<String, String> labels = new HashMap<>();

    /** 每个通知 key 上次发过的内容，原样重复刷新时不再发送；最多记 100 条。 */
    private final Map<String, String> sent = new LinkedHashMap<String, String>(16, 0.75f, true) {
        @Override protected boolean removeEldestEntry(Map.Entry<String, String> e) {
            return size() > 100;
        }
    };

    static boolean isConnected() {
        return connected;
    }

    @Override public void onListenerConnected() {
        connected = true;
        Log.i(TAG, "notification listener connected");
        AppLog.add(this, "通知监听已连接");
    }

    @Override public void onListenerDisconnected() {
        connected = false;
        Log.i(TAG, "notification listener disconnected");
        AppLog.add(this, "通知监听已断开，请求系统重新绑定");
        // 被系统踢掉后请求重建；没有授权时这个请求会失败，无副作用。
        requestRebind(new ComponentName(this, NotifyListener.class));
    }

    @Override public void onNotificationPosted(StatusBarNotification sbn) {
        if (sbn == null) return;
        Notification n = sbn.getNotification();
        if (n == null) return;

        if ((n.flags & Notification.FLAG_GROUP_SUMMARY) != 0) return;
        if (sbn.isOngoing()) return;                    // 常驻：前台服务、播放器、下载进度

        Bundle extras = n.extras;
        if (extras == null) return;

        String title = limit(text(extras.getCharSequence(Notification.EXTRA_TITLE)));
        String body = limit(text(extras.getCharSequence(Notification.EXTRA_TEXT)));
        if (body.isEmpty()) body = limit(text(extras.getCharSequence(Notification.EXTRA_BIG_TEXT)));
        if (body.isEmpty()) body = limit(text(extras.getCharSequence(Notification.EXTRA_SUMMARY_TEXT)));
        if (title.isEmpty() && body.isEmpty()) return;

        String pkg = sbn.getPackageName();
        if (pkg == null || pkg.equals(getPackageName())) return;
        if (!AppFilter.isAllowed(this, pkg)) return;   // 用户在「选择要转发的应用」里没勾这个包

        String fingerprint = n.when + "\n" + title + "\n" + body;
        if (fingerprint.equals(sent.put(sbn.getKey(), fingerprint))) return;

        try {
            String appName = label(pkg);
            JSONObject o = new JSONObject();
            o.put("id", sbn.getKey() != null ? sbn.getKey() : pkg + "|" + sbn.getId());
            o.put("pkg", pkg);
            o.put("app", appName);
            o.put("title", title);
            o.put("text", body);
            o.put("time", sbn.getPostTime());
            BridgeService.publish(o.toString());
            String what = title.isEmpty() ? body : title;
            if (what.length() > 40) what = what.substring(0, 40) + "…";
            AppLog.add(this, "转发通知 [" + appName + "] " + what);
        } catch (Exception e) {
            Log.w(TAG, "cannot encode notification", e);
        }
    }

    private static String text(CharSequence cs) {
        return cs == null ? "" : cs.toString().trim();
    }

    private static String limit(String s) {
        return s.length() <= MAX_TEXT ? s : s.substring(0, MAX_TEXT) + "…";
    }

    private String label(String pkg) {
        String cached = labels.get(pkg);
        if (cached != null) return cached;
        PackageManager pm = getPackageManager();
        String name = pkg;
        try {
            ApplicationInfo info = pm.getApplicationInfo(pkg, 0);
            CharSequence cs = pm.getApplicationLabel(info);
            if (cs != null && cs.length() > 0) name = cs.toString();
        } catch (PackageManager.NameNotFoundException ignored) {
        }
        labels.put(pkg, name);
        return name;
    }
}
//（注：内容由AI生成）
