# NotifyLink 鸿蒙端（HAP · 用于 Droidmony）

把 **Android 宿主手机上的通知**通过本机回环转发到 **Droidmony 里运行的 HarmonyOS**，在鸿蒙里弹成本地通知。

思路和 [NotifyLink 的 iDroid（iOS）端](../ios/) 完全一样，只是接收端从 `NotifyLink.app`（iOS）换成了 `com.notifylink.harmony`（HAP）。**Android 宿主端直接复用本仓库的 NotifyLink APK**，不需要另装一个宿主 App。

> 状态：**MVP / 待真机验证**。目前是前台原型；后台保活、来源 App 图标、点击跳转等还在后面。请先按下面的“验证清单”在 Droidmony 里跑通最小链路。

## 工作原理

```
┌─────────────── Android 宿主 ───────────────┐
│ NotifyLink APK                             │
│  NotificationListenerService               │
│  BridgeService  监听 127.0.0.1:8765         │
└────────────────────┬───────────────────────┘
                     │ 回环 TCP（同一份 JSON-lines 协议）
┌────────────────────▼───────────────────────┐
│ Droidmony → HarmonyOS 容器                   │
│  com.notifylink.harmony（本 HAP）            │
│   socket → notificationManager.publish      │
│   history.json（最近 200 条）                │
└────────────────────────────────────────────┘
```

### 为什么 127.0.0.1 应该能通

Droidmony 的文档（[`docs/how-it-works.md`](https://github.com/NarYuki/Droidmony/blob/main/docs/how-it-works.md)）写明：

> Network — `runtime/net.cc`, `app/src/main/java/moe/n4tsu/ash/Net.java`: netlink and interface calls are played by the runtime from what Android reports. **The packets are ordinary sockets of the app.**

`runtime/net.cc` 开头也写着 **“Data goes straight through Android's own sockets.”** 也就是说，鸿蒙 App 的 socket 就是 Droidmony 这个 Android App 的普通 socket；宿主 Android 上任何监听 `127.0.0.1:8765` 的 App（NotifyLink）理论上都能被鸿蒙 App 直接连上，不需要 LAN、不需要 root，也不需要改 Droidmony。

**但必须实测**：Droidmony 的 issue [#10](https://github.com/NarYuki/Droidmony/issues/10) 里，Flutter 的 Dart 网络栈出现过超时/失败，ArkWeb 和系统网络栈正常。本 HAP 用的是 ArkTS 的 `@ohos.net.socket`（native netstack），大概率可用，但在真机跑通前不能保证。若失败，后备方案见“后续计划”。

## 协议

直接复用 NotifyLink Android 端的协议，一行一条 UTF-8 JSON：

| 方向 | 内容 |
|---|---|
| HAP → Android | 首行 `{"auth":"1234"}`（4 位配对码） |
| HAP → Android | `{"hello":1,"client":"NotifyLinkHap/1.0"}` |
| Android → HAP | `{"hello":1,"replay":20}`（认证通过） |
| Android → HAP | 通知：`{"id":"…","pkg":"com.tencent.mm","app":"微信","title":"张三","text":"在吗","time":…}` |
| Android → HAP | `{"ping":…}` 心跳（忽略） |
| HAP → Android | `{"need_icon":"包名"}`（协议支持；当前 HAP 暂未使用） |
| Android → HAP | `{"pkg_icon":"包名","png":"…"}`（协议支持；当前忽略） |
| Android → HAP | `{"auth_denied":1}`（配对码错误） |

认证通过前 Android 不会推送通知；配对码错误时 HAP 会停止自动重连并显示明确错误。

## 已实现（MVP）

- **底部三个标签**：`连接` / `历史` / `说明`，对应图标和选中态高亮；页面切换不会断开当前连接。
- **连接页**：连接状态卡（已连接/连接中/连接失败的颜色与具体原因）、宿主地址/端口/4 位配对码、连接/断开按钮、诊断日志、前台原型提示。
- **历史页**：按来源 App 分组，默认折叠，点分组展开；最多 200 条；可一键清空；重复消息去重。
- 连接：`@ohos.net.socket` TCPSocket，自动重连（每 3 秒；配对码错误时不重连）；连接失败时显示具体错误码与原因。
- 本地通知：`notificationManager.publish()`，通知渠道 `SOCIAL_COMMUNICATION`；标题为 **`来源 App · 原标题`**，正文为通知内容。
- 权限：启动后调用 `notificationManager.addSlot()` 与 `requestEnableNotification(this.context)`，拉起系统通知授权弹窗。
- 历史：文件 `filesDir/history.json`，最多保留 200 条；启动时加载，重连补发时会去重。
- 配置：`filesDir/config.json` 保存上次的 host/port/token。
- 外观：深色背景，窗口/状态栏/导航栏同步为深色；当前版本 1.1.0。

## 当前限制（重要）

1. **后台保活尚未实现。** 现在离开通知桥 App 后，HarmonyOS 可能挂起它，socket 随之停掉；请先保持本 App 在前台测试。后台方案见“后续计划”。
2. **没有来源 App 的真实图标。** 鸿蒙通知左侧主图标是「通知桥」自己的图标；历史列表目前用 App 名首字母色块，不是微信等 App 的图标。Android 端已经支持通过 `need_icon` 发 96×96 PNG，下一步在 HAP 里请求并缓存即可。
3. **通知点击没有跳转。** 还没有给 `NotificationRequest` 绑定 `WantAgent`；点击通知只会进入系统默认行为。后续可绑定“打开通知桥”或做点击回传。
4. **HAP 是未签名的**，由 Droidmony 在安装时签名（`Installer.hap()` 默认行为）；不适合上架 AppGallery。
5. 构建目标为 HarmonyOS SDK **6.1.1(24)**、最低兼容 **6.0.0(20)**；Droidmony 的固件是 HarmonyOS 7，理论上兼容，需真机确认。

## 构建

### GitHub Actions（推荐，无需本地 DevEco）

仓库已添加 `.github/workflows/build-hap.yml`：

1. 推送 `harmony/**` 的改动（或手动触发 `build-hap`）；
2. workflow 使用 `isaced/setup-ohos@v1` 安装 DevEco 命令行工具（hvigorw / ohpm / HarmonyOS SDK）——首次约 2 GB，之后走 Actions 缓存；
3. 执行：
   ```sh
   cd harmony
   ohpm install
   hvigorw assembleHap --mode module -p module=entry@default -p buildMode=debug
   ```
4. 在 Actions 的 Artifacts 下载 `NotifyLink-harmony-hap`。

> 这个 workflow 用第三方 action 下载 DevEco 命令行工具；如果仓库/组织策略不允许第三方 action，可以改用 DevEco Studio 本地构建，或者用 OpenHarmony SDK 自行搭建 hvigor 环境（需要相应调整 build-profile 的 SDK 版本）。

### 本地 DevEco Studio

1. 用 DevEco Studio 打开 `harmony/`；
2. 使用 HarmonyOS SDK API 24（DevEco 6.1.x）；
3. 项目没有配置签名（`signingConfigs: []`），构建会得到未签名 HAP，Droidmony 可以安装；
4. 或者命令行：
   ```sh
   cd harmony
   ohpm install
   hvigorw assembleHap --mode module -p module=entry@default -p buildMode=debug
   # 产物：entry/build/default/outputs/default/entry-default-unsigned.hap
   ```

## 安装与使用

1. **Android 端**：装本仓库的 NotifyLink APK（需要 1.9+，状态页显示 4 位配对码），启动桥接。
2. **Droidmony**：启动 Pura 70 Pro+ 容器 →「应用」→「安装 HAP」→ 选择构建出来的 HAP（未签名，Droidmony 会签名）。
3. 在 HarmonyOS 里打开「通知桥」；允许通知权限。
4. 把 Android 状态页显示的 4 位配对码填进去，点「连接」。
5. Android 状态页显示有客户端连接、HAP 状态变绿后，在 Android 端点「发送测试通知」；HarmonyOS 应弹出通知，历史里出现一条记录。

> 因为当前没有后台保活，测试时请让「通知桥」留在 HarmonyOS 前台。Android 端通知桥也需要电池白名单/后台运行，否则宿主自己会被冻结。

## 验证清单（在 Droidmony 真机上）

- [ ] HAP 能安装并启动；启动时弹出通知权限授权框
- [ ] 状态能从「连接中」变绿；Android「日志」出现客户端配对/连接记录
- [ ] 发送测试通知能在 HarmonyOS 弹通知
- [ ] 微信/QQ 等真实通知能弹；历史里能看到 **App · 昵称** 和正文
- [ ] 把配对码故意写错：HAP 显示“配对码不正确”，不再重连；Android 日志有失败记录
- [ ] 杀掉 Android 通知桥再启动，HAP 能自动重连并补发最近通知
- [ ] 切到后台/锁屏后是否还能收通知（记录现象，用来决定后台方案）

如果“能装、能启动，但 socket 连不上”，请把 HAP 的诊断日志、Android 日志和 Droidmony 的运行日志带上，再决定下一步。

## 后续计划（按优先级）

1. **background keepalive**：HarmonyOS 的长时任务类型里，`dataTransfer` 会在 10 分钟无进度后取消，不适合纯监听；`audioPlayback` 需要 AVPlayer/AVSession 及 `ohos.permission.KEEP_BACKGROUND_RUNNING` + `backgroundModes: ["audioPlayback"]`。可以先做“静音音频 + AVPlayer + AVSession + 长时任务”实验开关；Droidmony 的 sound 已能工作，但要验证后台是否真的不被挂起。API 26 也有新的 `continuousTaskRequest`/用户授权接口，届时再适配。
2. **来源 App 图标**：HAP 收到新包名时发 `{"need_icon":pkg}`，收到 `pkg_icon` 后存 `filesDir/icons/<pkg>.png`，历史里用 `image.createImageSource()` 转 PixelMap 显示；通知正文可用图片内容类型展示缩略图（注意系统 UI 差异）。
3. **历史分组**：按 `pkg` 分组/折叠，与 iOS 端一致。
4. **点击行为**：用 `wantAgent.getWantAgent()` 绑定通知点击；可选把点击回传 Android 以拉起对应 App（这需要 Android 端新增控制消息，属于更后面的功能）。
5. **后台重连/应用重启自动连接**：配置持久化已完成，之后可以在启动时自动连接。
6. **打包发布**：把 HAP 放进 GitHub Releases，和 APK 一起发布；README 里加 HarmonyOS 安装说明。

## 安全

- 和 iOS 端一样，数据只在同一台手机的回环里；不连公网、不需要账号。
- 4 位配对码只是“防误连/防本机其它 App 随便连”的弱认证，**不是加密**；不要在不可信设备上转发敏感通知。
- 历史/配置都在 HAP 的沙盒里；清空历史会写空的 `history.json`。
- HAP 使用 GPL-3.0-or-later；和 Droidmony 官方无关，Droidmony 本身是 AGPL-3.0，二者只是同一台手机上的两个独立应用。
