# NotifyLink：把宿主手机的通知搬进 iDroid

## 结论先给

**这件事一个 IPA 做不完，必须两半。** 通知的源头在 Android（宿主手机），iOS 里没有任何 API 能读到别的系统的通知；而 iDroid 的 APK 现在也**不发布**宿主通知——`kernel/hostlink.h` 里那条通道只桥接屏幕、触摸、音频、相机、手柄，没有通知。所以：

- **Android 端**一个几十 KB 的小 APK：`NotificationListenerService` 读通知 → 前台服务在 `127.0.0.1:8765` 上发逐行 JSON。
- **iOS 端**一个 IPA：连 `127.0.0.1:8765`，收到就发 `UNUserNotificationCenter` 本地通知。

两个端都在同一台手机上，不需要同一局域网、不需要 root、不需要改 iDroid。

## 为什么 `127.0.0.1` 是通的（这套方案成立的支点）

iDroid 的 guest 网络是**直通宿主 socket** 的：`kernel/bsd_net.cpp:2654` 的 `connect_socket()` 里就是 `host(connect(fd, …))`，整个 iOS 用的是 Android 内核的 TCP。而同一个文件 `1537-1547` 的注释写得很清楚：

> UDP socket bound to 127.0.0.1 at a port below 1024 is a local datagram socket named … **Other loopback addresses and ports stay the host's.**

也就是说：**iOS 里连 `127.0.0.1:8765`，命中的是宿主 Android 上监听 8765 的那个 socket。** 这条通道天生存在，不用配 IP、不用配 DNS，飞行模式也能用。

## 通知能不能真的弹出来

能，但是**本地通知（local notification）**，不是 APNs 推送——iDroid 里没有 Apple 账号和设备证书，真正的推送不可能。

- `usernotificationsd` 是按需启动的，没在禁用名单里（`tools/fwprep/launchd.go:449` 的注释："usernotificationsd and liveactivitiesd start when a client calls"）。
- 被禁的只有 `com.apple.bulletindistributord`（`tools/fwprep/launchd.go:67`），那是给配对设备分发 bulletin 的，与本机弹横幅无关。

**真正的约束是 iOS 的后台挂起**：app 一退到后台，socket 就断。所以 iOS 端用了静音音频保活（`UIBackgroundModes: audio` + 循环播放 1 秒静音），这是自签应用才敢用的手法，代价是常驻耗电。不想要耗电的话，另一条路是越狱 daemon 常驻（iDroid 的 jailbreak 环境支持），但 daemon 发用户通知要碰 `UNUserNotificationCenter` 之外的私有路径，坑更深，先不做。

## 四步跑通

1. **Android 端装包并授权**
   - `android/` 用 Android Studio 打开、Build APK，装到手机上；
   - 打开 app →「打开通知使用权」→ 勾选「通知桥」；
   - 回 app →「启动桥接」，状态变成「服务运行中，端口 8765」。

2. **iOS 端出包**
   ```sh
   cd ios && sh build.sh        # macOS + Xcode → build/NotifyLink.ipa
   ```
   没 Mac 就把仓库推到 GitHub，用 Actions 的 ubuntu runner（Theos 工具链 + `ldid`，`.github/workflows/build-ipa.yml`）。

3. **装进 iDroid**
   ```sh
   scripts/install-ipa.sh build/NotifyLink.ipa
   ```
   （源码在 iDroid 仓库根目录下跑；或者把 ipa 分享给 iDroid 走收件箱。）

4. **连起来**
   - 打开 iOS 里的「通知桥」，允许通知权限；
   - 地址留默认 `127.0.0.1:8765`，点「连接」，状态变「已连接」；
   - 手机上随便来一条通知，iOS 里就弹横幅。

## 协议（逐行 JSON，UTF-8）

宿主 → iOS：

```json
{"id":"0|com.tencent.mm|1712","pkg":"com.tencent.mm","app":"微信","title":"张三","text":"在吗","time":1766300000000}
```

iOS → 宿主（现在只有握手和心跳，留着以后做回跳/已读）：

```json
{"hello":1,"client":"NotifyLink/1.0"}
```

新客户端连上时，宿主会把最近 20 条补发一遍，避免 app 刚启动前的通知丢掉。

## 目录

| 路径 | 内容 |
|---|---|
| `android/app/src/main/AndroidManifest.xml` | 清单：权限、通知使用权服务、前台服务（含 Android 14+ 的服务类型） |
| `android/app/src/main/java/dev/idroid/notifylink/NotifyListener.java` | 读通知（跳过组摘要、常驻通知、空正文） |
| `android/app/src/main/java/dev/idroid/notifylink/BridgeService.java` | 前台服务 + `127.0.0.1:8765` TCP 服务 + 20 条补发 + 20 秒心跳 |
| `android/app/src/main/java/dev/idroid/notifylink/MainActivity.java` | 授权入口、电池白名单、启停与状态 |
| `ios/NotifyLink.m` | 连接、解析、发本地通知、静音保活、开关界面 |
| `ios/Info.plist` | 清单（`UIBackgroundModes: audio`、场景启动、图标） |
| `ios/AppIcon/` | 桌面图标（`@2x` / `@3x` 两张 PNG） |
| `ios/build.sh` | macOS 上一条命令出 ipa |
| `ios/build-ipa-linux.sh` | Linux 上用 Theos 工具链 + `ldid` 出 ipa |
| `.github/workflows/build-ipa.yml` | 没 Mac 时用 GitHub Actions（ubuntu）出 ipa |
| `.github/workflows/build-apk.yml` | 没 JDK / Android SDK 时用 GitHub Actions 出 APK |
| `REVIEW.md` | 工程检查报告：原来缺什么、修了什么、Actions 可行性 |

## 坑

- **通知图标是「通知桥」自己的**，不是微信的——iOS 不允许第三方 app 冒充别的 app 的图标。来源靠 `subtitle` 显示 app 名。
- **不能在 iOS 里点开跳到微信**：跨系统拉起受 Android 后台启动限制，要做得在 Android 端弹一条可点按的通知，属于下一版。
- **通知风暴**：微信连发十条会来十条。想合并可以按 `pkg` 做 `threadIdentifier`（现在就是这么设的），通知中心会自动归组。
- **断线重连**：iOS 端 3 秒重试一次；Android 端 accept 循环不会因为单个客户端断开而退出。
- **前台服务被杀**：国产 ROM 要手动给「通知桥」加电池白名单，否则锁屏一会儿服务就没了。
- **别把端口暴露出去**：只绑 `127.0.0.1`，不要 `0.0.0.0`。
- **万一某个 ROM 拦了跨应用 loopback**（少见，多见于极严格的企业定制系统）：把 `BridgeService` 里的 `InetAddress.getByName("127.0.0.1")` 换成 `null`（绑 `0.0.0.0`），iOS 端填手机在局域网里的 IP，其余不变。

> （注：部分内容由豆包 AI 生成）