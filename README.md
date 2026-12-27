# NotifyLink · 通知桥

把 **Android 手机上的通知**转发到**同一台手机上 iDroid 里运行的 iOS 应用**，变成 iOS 本地通知（横幅 / 通知中心 / 历史记录）。

> 本项目与 iDroid 官方无关，是第三方开源工具。
> 只在「同一台 Android 手机 + iDroid（guest iOS）」环境工作；普通 iPhone、或 Android + 另一台 iPhone 的组合**不能**使用。

[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)
![Platform](https://img.shields.io/badge/platform-Android%20%2B%20iDroid%20(iOS)-brightgreen)

## 目录

- [这是什么](#这是什么)
- [功能](#功能)
- [工作原理](#工作原理)
- [系统要求](#系统要求)
- [下载](#下载)
- [安装与使用](#安装与使用)
- [应用转发筛选](#应用转发筛选)
- [权限说明](#权限说明)
- [构建](#构建)
- [目录结构](#目录结构)
- [常见问题](#常见问题)
- [安全与隐私](#安全与隐私)
- [贡献与反馈](#贡献与反馈)
- [许可](#许可)

## 这是什么

Android 和 iOS 是两个隔离的系统：iOS 应用没法读取 Android 的系统通知，Android 应用也没法直接调用 iOS 的 `UNUserNotificationCenter`。NotifyLink 把这件事拆成两端，在同一台手机上通过回环 TCP 连起来：

```
┌──────────────── Android 宿主手机 ────────────────┐
│  NotifyLink APK                                  │
│  ├─ NotificationListenerService  读系统通知        │
│  ├─ 应用筛选 / 4 位配对码 / 日志                    │
│  └─ BridgeService  监听 127.0.0.1:8765            │
│                         ▲                        │
│                         │ 回环 TCP（JSON 行）       │
│                         ▼                        │
│  iDroid（guest iOS）                              │
│  └─ NotifyLink.app      本地通知 + 历史消息         │
└──────────────────────────────────────────────────┘
```

不需要局域网、不需要 root、不需要服务器、不需要改 iDroid。

## 功能

### Android 端

- **通知监听**：`NotificationListenerService` 读取系统通知，过滤组摘要、常驻通知和空通知，标题/正文截断到 2000 字。
- **按应用筛选**：列出手机上全部已安装应用，支持搜索、开关、全部开启/全部关闭；默认全部开启，改过之后只转发勾选的应用。
- **桥接服务**：只绑定 `127.0.0.1:8765`，连接后补发最近 20 条通知，空闲时 60 秒心跳。
- **配对认证**：生成 4 位数字配对码（`0000`–`9999`）；iOS 端必须首行带上正确配对码，否则 Android 不发送任何通知数据。
- **底部四个标签**：

  | 标签 | 内容 |
  |---|---|
  | 状态 | 链路图（读取通知 → 桥接服务 → iDroid）、启动/停止、最近发送、配对码（复制/重置）、测试通知 |
  | 权限 | 通知使用权、电池优化白名单、常驻通知权限、自启动/后台管理入口 |
  | 应用 | 全部应用列表 + 搜索 + 开关 |
  | 日志 | 最近 300 条使用日志，可复制、清空，重启后仍在 |

- **国产 ROM 适配**：权限页提供「自启动 / 后台管理」入口，优先跳转荣耀、华为、小米、OPPO/一加/realme、vivo、三星等厂商的启动管理页，找不到时退回应用信息页。

### iOS 端（iDroid guest）

- **底部三个标签**：`连接` / `历史` / `说明`。
- **连接页**：连接状态卡（已连接 / 连接中 / 未连接三种颜色 + 具体原因）、宿主地址/端口/配对码输入、打开即连接、诊断信息（通知权限、保活音频、收到/投递/失败/控制行统计）。
- **本地通知**：
  - 通知从上到下为 **`来源 App · 原标题（昵称/群名）`**（粗体第一行，如 `微信 · 张三`）→ 正文；
  - 来源 App 图标会作为 `UNNotificationAttachment` 缩略图随通知显示；
  - 左侧主 App 图标固定为「通知桥」，iOS 不允许替换；
  - App 在前台时也允许弹横幅。
- **历史消息**：按来源 App 分组，最多 300 条，存在 App 沙盒 `Documents/history.json`，可折叠、可清空；分组显示来源 App 的真实图标。
- **图标按需同步**：iOS 第一次看到某个包名时才向 Android 请求一次图标，Android 转成 96×96 PNG 发一次；iOS 存到 `Documents/icons/<包名>.png`，以后一直复用，不重复传输。
- **后台保活**：`UIBackgroundModes: audio` + 循环播放静音音频；处理音频中断/服务重置。

## 工作原理

### 为什么 127.0.0.1 能通

iDroid 的 guest 网络使用 Android 内核 TCP（`kernel/bsd_net.cpp` 的 `connect_socket()` 直接 `host(connect(...))`），除了极少数特殊地址/端口外，guest 访问 `127.0.0.1:8765` 命中的就是宿主 Android 上监听的 8765。因此：

- Android 端 `BridgeService` 绑定 `127.0.0.1:8765`；
- iOS 端连接 `127.0.0.1:8765` 即可到达 Android；
- 飞行模式也能工作，不产生任何公网流量。

### 通信协议（UTF-8，一行一条 JSON）

**iOS → Android**

| 时机 | 报文 |
|---|---|
| 连接后第一行（必须） | `{"auth":"1234"}` |
| 握手（可选） | `{"hello":1,"client":"NotifyLink/1.0"}` |
| 请求某个 App 的图标 | `{"need_icon":"com.tencent.mm"}` |

**Android → iOS**

| 类型 | 报文 |
|---|---|
| 认证成功/握手 | `{"hello":1,"replay":20}` |
| 心跳 | `{"ping":1766300000000}` |
| 通知 | `{"id":"…","pkg":"com.tencent.mm","app":"微信","title":"张三","text":"在吗","time":1766300000000}` |
| 图标响应 | `{"pkg_icon":"com.tencent.mm","png":"<base64 PNG>"}` |
| 配对码错误 | `{"auth_denied":1}`（随后断开） |

- `id` 去重用，Android 端监听层先按 `通知 key + when + 标题 + 正文` 去重，iOS 端再按 `id + 时间 + 标题 + 正文` 去重；
- 重连时 Android 会补发最近 20 条，iOS 历史不会重复记同一条；
- 认证通过前 Android 不发送任何通知数据，10 秒内不发配对码直接断开。

## 系统要求

| 项目 | 要求 |
|---|---|
| Android | 8.0（API 26）及以上；建议 Android 11+；`targetSdk 35` |
| iDroid | 与 Android 端在**同一台手机**上；建议使用较新版本（0.7.1+ 自带后台运行通知）；不同 ROM/版本行为不同 |
| iOS 端 | 仅限 iDroid guest / 越狱环境；IPA 是 ad-hoc 签名的，**普通 iPhone/iPad 装不了**，也不适合 App Store |
| 构建环境 | Android：JDK 17 + Android SDK 35 + Gradle 8.9；iOS：macOS + Xcode，或 Linux + Theos 工具链（见下方构建） |

> 说明：本项目的「iOS 端」不是正常 iOS 设备上的应用，它依赖 iDroid 提供 guest 网络直通和越狱式环境。这是刻意的设计，不是安装说明里的疏漏。

## 下载

请到仓库右侧的 **[Releases](../../releases/latest)** 下载最新版本：

- `app-debug.apk`：Android 宿主端安装包；
- `NotifyLink.ipa`：iDroid 用的 iOS 安装包；
- `.sha256`：校验文件。

> 如果还没有 Release，可在 Actions 页面下载对应 workflow 最近一次成功构建的 **Artifacts**（`NotifyLink-apk` / `NotifyLink-ipa`）。Artifacts 默认 90 天过期且需要登录 GitHub，仅建议临时使用；正式发布请用 Releases 附件。

## 安装与使用

### 1. 安装 Android 端并授权

1. 安装 APK（APK 为自签侧载包，系统可能提示「未知来源」）。
2. 打开「通知桥」，依次处理「权限」页：
   - **通知使用权**：开启；如果显示已授权但「通知监听：未连接」，把通知使用权关掉再打开或重启手机；
   - **电池优化白名单**：点按加入；国产 ROM 再允许「自启动 / 后台运行 / 后台弹出界面」，并在最近任务里锁定本应用；
   - **常驻通知权限**：允许，确保状态栏能看到「通知桥运行中」；
   - **自启动 / 后台管理**：按机型可直接跳到系统的启动管理页。
3. 回到「状态」页点「启动桥接」。状态链路图应该显示 **读取通知正常 → 桥接服务运行中 → iDroid 等待中**。
4. 复制状态页显示的 **4 位数字配对码**。

### 2. 安装 iOS 端并连接

1. 通过 iDroid 的 IPA 安装方式安装 `NotifyLink.ipa`（这需要在 iDroid 内完成，不是普通 iPhone 安装流程）。
2. 在 iDroid 里打开「通知桥」，允许通知权限。
3. 在「连接」页填写：
   - 宿主地址：`127.0.0.1`（保持默认）；
   - 端口：`8765`（保持默认）；
   - **配对码**：填 Android 端显示的那 4 位数字。
4. 点「连接」，状态卡变绿即可。
5. 回到 Android 通知桥，「状态」页应显示 `iOS 客户端：1 个`；也可以点「发送测试通知」验证。

### 3. 保持后台可用

- Android 端：给「通知桥」加电池白名单、允许自启动/后台运行、最近任务锁定；
- iDroid：同样允许后台运行、电池无限制、最近任务锁定，并保留 iDroid 自己的「iOS 正在运行」常驻通知；
- iOS App 通过静音音频保活，会有一些额外耗电；不用时可在 iOS 端断开连接。

### 4. 验证与排查

- 状态页链路图能快速看出是哪一段出问题：
  - 「读取通知」未授权/未连接 → 通知使用权或系统监听服务问题；
  - 「桥接服务」已停止/出错 → 点「启动桥接」看错误（如 8765 被占用）；
  - 「iDroid」等待中 → iOS 没连上或配对码不对；
  - 全部绿色但仍无通知 → 看 iOS「连接」页诊断信息和 Android「日志」页。
- Android「日志」页记录：服务启停、监听连接/断开、客户端认证成功/失败、转发过哪条通知、图标请求、应用筛选改动等，可复制全部日志用于反馈。

### 5. 配对码与更新

- 配对码由 Android 端生成，**只保存在本机**；换手机/清除应用数据会重新生成。
- Android 权限页旁的配对码卡片可以 **复制 / 重置**；点「重置」会断开现有 iOS 连接，需要把新码填到 iOS。
- Android 端使用固定签名，新版本可以直接覆盖安装（不用卸载）；iOS 端按 iDroid 的方式重新安装 IPA，版本号在「说明」页底部可查。

## 应用转发筛选

- Android「应用」页列出本机全部已安装应用（包括系统应用），支持按应用名/包名搜索。
- 每个应用右侧是开关；关闭后该应用的通知不会转发。
- 首次使用默认全部开启；一旦修改过，保存为白名单——**之后新安装的应用默认不转发**，需要回来手动开启。
- 悬浮窗/后台弹窗等额外权限不在筛选范围内，仍需系统设置允许。

## 权限说明

| 权限 | 用途 |
|---|---|
| `BIND_NOTIFICATION_LISTENER_SERVICE`（通知使用权） | 读取其他应用的通知内容并转发；这是核心权限 |
| `POST_NOTIFICATIONS`（Android 13+） | 显示「通知桥运行中」前台服务常驻通知 |
| `FOREGROUND_SERVICE`、`FOREGROUND_SERVICE_SPECIAL_USE` | 让桥接服务在后台运行（Android 14+ 需要声明类型） |
| `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` | 引导加入电池优化白名单，减少后台被冻结 |
| `INTERNET` | Android 上创建回环 TCP 服务也需要 INTERNET 权限 |
| `QUERY_ALL_PACKAGES` | 在「应用」页列出全部已安装应用并读取应用图标，供筛选和图标同步；仅本地使用，不上传 |
| iOS 通知权限 | 弹出本地通知 |

没有远程服务器、没有遥测、没有账号系统；应用不会主动连接任何公网地址。

## 构建

### GitHub Actions

仓库包含两个 workflow：

- `build-apk`：`ubuntu-latest`，JDK 17，`gradle assembleDebug`，上传 `NotifyLink-apk`；
- `build-ipa`：`macos-26-intel`，Xcode 编译 + ad-hoc 签名，上传 `NotifyLink-ipa`。

触发方式：`workflow_dispatch`，或 push 时改动对应路径（APK：`android/**`；IPA：`ios/**`）。推荐使用 GitHub Actions 的 Artifacts，或把产物放到 Releases。

> macOS runner 存在排队/配额问题：免费公开仓库的 macOS runner 有时会排队很久。如果只想用 Linux，可用仓库里的 `ios/build-ipa-linux.sh` + Theos 工具链（见下）在 ubuntu runner 上构建。

### 本地构建 Android

```sh
cd android
gradle --no-daemon assembleDebug
# 产物：android/app/build/outputs/apk/debug/app-debug.apk
```

需要 JDK 17、Android SDK 35、Gradle 8.9。

### 本地构建 iOS

**macOS + Xcode：**

```sh
cd ios
bash build.sh
# 产物：ios/build/NotifyLink.ipa 与 .sha256
```

**Linux + Theos 工具链（无 Mac）：**

`ios/build-ipa-linux.sh` 需要：

- Theos 的 Linux iOSToolchain（clang + ld64 + ldid），示例安装方式：`$THEOS/toolchain/linux/iphone/bin/clang`；
- `iPhoneOS16.5.sdk`（theos/sdks 发布包），放到 `$THEOS/sdks/`；
- 运行时设置 `THEOS=/path/to/theos`，脚本会自动选版本最高的 SDK，也可用 `IOS_SDK` 指定。

具体依赖获取方式和环境变量见 `ios/build-ipa-linux.sh` 开头的注释。

## 目录结构

```
.
├── android/                               Android 宿主端（Gradle 工程）
│   ├── app/src/main/
│   │   ├── AndroidManifest.xml
│   │   └── java/dev/idroid/notifylink/
│   │       ├── MainActivity.java          状态/权限/应用/日志 四个标签页
│   │       ├── AppFilter.java             应用转发白名单存储
│   │       ├── AppFilterView.java         应用列表界面
│   │       ├── BridgeService.java         127.0.0.1:8765 前台服务 + 配对校验
│   │       ├── NotifyListener.java        通知监听与去重
│   │       ├── Pairing.java               4 位配对码生成/校验
│   │       ├── AppLog.java                使用日志持久化
│   │       └── LogView.java               日志界面
│   └── app/src/main/res/drawable/          矢量图标
├── ios/                                   iOS（iDroid）端
│   ├── NotifyLink.m                       连接/通知/历史/说明 全部 UI 与逻辑
│   ├── Info.plist
│   ├── build.sh                           macOS 构建脚本
│   ├── build-ipa-linux.sh                 Linux + Theos 构建脚本
│   └── AppIcon/                           图标
├── .github/workflows/                     GitHub Actions（build-apk / build-ipa）
├── tools/loopback-check.*                 早期回环连通性检查脚本
├── README.md
├── INSTALL.md / REVIEW.md                 早期开发过程文档（可能已过时，以本 README 为准）
└── LICENSE                                GPL-3.0
```

> 开发过程记录见 [REVIEW.md](REVIEW.md)；其中部分内容（例如构建流程、Actions 方案）已被后续改动更新，以本 README 为准。

## 常见问题

<details>
<summary>收不到通知怎么办？</summary>

按 Android 状态页链路图逐段检查：

1. **通知使用权**是否已开启、状态「通知监听」是否已连接；
2. **桥接服务**是否运行中，是否提示 8765 绑定失败；
3. **iOS 客户端**是否显示 `1 个`；iOS 端是否显示「已连接」；
4. 是否填写了正确的 **4 位配对码**（Android 重置过配对码后必须重新填）；
5. Android 端「日志」页是否有「转发通知 […]」记录；iOS「连接」页诊断区是否收到/投递成功；
6. iOS 通知权限是否允许。

也可以先在 Android 点「发送测试通知」，这条不经过 `NotificationListenerService`，用于单独验证桥接链路。
</details>

<details>
<summary>刚连上能收到，过一会儿就收不到，切回 Android 通知桥再切回 iDroid 才恢复？</summary>

通常是 Android 或 iDroid 被系统冻结。请确保：

- 「通知桥」和 iDroid 都加入电池优化白名单；
- 允许「通知桥」和 iDroid 自启动/后台运行/后台弹出界面，并在最近任务里锁定；
- 保留 iDroid 的「iOS 正在运行」常驻通知，不要划掉；
- 部分厂商 ROM 会冻结整个 App UID（包括前台服务），此时只能保持 iDroid 在前台/分屏使用，或换更宽松的系统设置。iDroid 官方也说明后台投递是 best-effort。

可以点 Android「日志」页的「连续测试 60 秒」，然后切到 iDroid 观察，判断是发送端被冻结、接收端被挂起，还是系统通知监听断开。
</details>

<details>
<summary>为什么 iOS 通知里看不到微信自己的图标？</summary>

iOS 不允许第三方应用在通知的「应用图标位」冒充其他 App：顶部左侧永远是通知桥自己的图标。来源 App 的图标只能通过：

- 通知的 **附件缩略图**（右侧/展开视图，取决于 iOS 版本）；
- App 内 **历史消息** 列表（按来源 App 分组，Android 端按需传一次图标并缓存）。

这是系统限制，不是配置问题。
</details>

<details>
<summary>为什么通知的第一行是「微信 · 张三」而不是两行？</summary>

iOS 通知的样式由系统固定：`title` 一行是粗体，`subtitle` 和 `body` 是常规字重，公开 API 不能给 `subtitle` 单独加粗。为了满足「微信和昵称都要粗体」，代码把来源 App 名和原标题合并到粗体第一行，正文放第二行。若你想恢复成三行（微信粗体、昵称常规、正文），需要接受昵称不是粗体。
</details>

<details>
<summary>iOS 提示「配对码不正确」？</summary>

配对码是 4 位数字，由 Android 端生成并显示在「状态」页。重置过配对码、或 Android 端重新生成过（例如升级/清除数据）之后，旧码立即失效。把 Android 端当前显示的 4 位码重新填到 iOS「连接」页再连接即可。注意：两端都要使用新版本；旧版 iOS 不会发送配对码，会被新 Android 拒绝。
</details>

<details>
<summary>为什么应用列表里有些应用之前看不到？</summary>

Android 11+ 有包可见性限制，需要 `QUERY_ALL_PACKAGES` 才能列出全部已安装应用；项目已声明该权限（仅本地读取，用于筛选和图标）。少数工作资料/分身应用可能被系统隐藏，不会出现在列表里。
</details>

<details>
<summary>后台接收是否保证实时？</summary>

不保证。实时性取决于三件事：Android 是否冻结通知桥、iDroid 是否在后台运行、厂商 ROM 的后台策略。Android 端通过前台服务 + 电池白名单 + 自启动降低被冻结的概率；iDroid v0.7+ 靠自己的前台通知保活；但部分厂商会冻结整个 UID，这时只能保持 iDroid 在前台。消息不会丢：iOS 恢复运行后会从 socket 缓冲/补发队列中收到积压的消息。
</details>

<details>
<summary>端口 8765 被占用 / 绑定失败？</summary>

Android「状态」页会显示具体错误。先停掉占用 8765 的其他应用或重启手机；端口目前固定为 8765，两端地址/端口可在 iOS 连接页修改，但 Android 端默认只监听 `127.0.0.1:8765`。
</details>

<details>
<summary>普通 iPhone 能装 IPA 吗？</summary>

不能。IPA 是 ad-hoc 签名，只适用于 iDroid/越狱这类环境；普通 iPhone 需要 Apple 开发者签名或 AltStore 等方案，和本项目的前提（无账号、同机回环）冲突，不在支持范围内。
</details>

## 安全与隐私

- **只在同一台手机上通信**：Android 只监听 `127.0.0.1:8765`，不监听局域网/公网；iOS 通过 iDroid 的回环直连宿主。
- **配对认证**：iOS 连接后必须先发送 4 位数字配对码，校验通过 Android 才发送通知；认证失败会回 `auth_denied` 并断开。4 位数字码用于防止本机其他应用随意连入和误连，**不是强加密**；不要把它当作对抗根权限/取证级别攻击的安全边界。
- **通知内容仅保存在本机**：Android 日志（`files/notifylink.log`，最近 300 条）和 iOS 历史（`Documents/history.json`、`Documents/icons/`）保存在应用沙盒中；没有云端上传、没有统计 SDK、没有账号。
- **敏感通知**：通知内容可能包含短信验证码等敏感信息。日志只保存标题片段（最多约 40 字），历史保存标题/正文；可在 Android 日志页清空、在 iOS 历史页清空。公用设备/不可信设备请谨慎使用，必要时在「应用」页只保留需要的 App。
- **不建议开放端口**：不要改成 `0.0.0.0` 或把端口暴露到局域网；如需填局域网 IP，请自行承担风险。
- **开源许可**：GPL-3.0；请保留 LICENSE 与版权声明。

## 贡献与反馈

- 通过 GitHub Issues 反馈问题时，请优先附上：
  - Android 版本、手机型号、ROM（如荣耀 MagicOS）；
  - iDroid 版本；
  - Android「日志」页复制出的日志（可在通知桥按「复制全部」）；
  - iOS「连接」页诊断信息截图。
- 提交 PR 前请先跑对应端的构建（`build-apk` / `build-ipa`），并确保不提交 APK/IPA 等构建产物（通过 Releases 分发）。
- 主要代码入口：Android `BridgeService.java`、`NotifyListener.java`、`MainActivity.java`、`AppFilterView.java`、`Pairing.java`；iOS `ios/NotifyLink.m`。

## 许可

本项目使用 [GPL-3.0](LICENSE) 许可证。与 iDroid 官方无关；iDroid 本身的使用、安装、版本差异请参考 iDroid 项目文档。使用本项目的风险由使用者自行承担。
