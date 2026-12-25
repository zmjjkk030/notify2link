// SPDX-License-Identifier: GPL-3.0-or-later
package dev.idroid.notifylink;

import android.app.Notification;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.os.Bundle;
import android.service.notification.NotificationListenerService;
import android.service.notification.StatusBarNotification;
import android.util.Log;

import org.json.JSONObject;

import java.util.HashMap;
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

    private final Map<String, String> labels = new HashMap<>();

    @Override public void onListenerConnected() {
        Log.i(TAG, "notification listener connected");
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

        try {
            JSONObject o = new JSONObject();
            o.put("id", sbn.getKey() != null ? sbn.getKey() : pkg + "|" + sbn.getId());
            o.put("pkg", pkg);
            o.put("app", label(pkg));
            o.put("title", title);
            o.put("text", body);
            o.put("time", sbn.getPostTime());
            BridgeService.publish(o.toString());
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
