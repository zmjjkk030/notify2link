# NotifyLink 安装手册：哪些文件给谁、怎么装

## 0. 一句话分工

- **Android 端（宿主手机）**：读通知，在 `127.0.0.1:8765` 上发数据。
- **iOS 端（iDroid 里）**：连这个端口，把收到的内容发成 iOS 本地通知。

两边是同一台手机上的两个普通 app，互不依赖 root、互不依赖改 iDroid。

## 1. 文件归属总表

| 文件 | 属于 | 用途 | 装不装 |
|---|---|---|---|
| `android/app/src/main/AndroidManifest.xml` | Android | 清单：通知使用权服务、前台服务 | 编译进 APK |
| `android/app/src/main/java/.../NotifyListener.java` | Android | 读通知、过滤组摘要/常驻 | 编译进 APK |
| `android/app/src/main/java/.../BridgeService.java` | Android | 前台服务 + 回环 TCP 服务 | 编译进 APK |
| `android/app/src/main/java/.../MainActivity.java` | Android | 授权入口 + 启停 + 状态 | 编译进 APK |
| `android/app/build.gradle` | Android | 工程配置（SDK 35 / minSdk 26） | 只在编译时 |
| `android/build.gradle`、`settings.gradle`、`gradle.properties` | Android | 工程配置 | 只在编译时 |
| `ios/NotifyLink.m` | iOS | 连接、解析、发本地通知、静音保活、界面 | 编译进 IPA |
| `ios/Info.plist` | iOS | 清单：`UIBackgroundModes: audio`、场景启动 | 编译进 IPA |
| `ios/build.sh` | iOS | 一条命令出 ipa | 只在编译时 |
| `.github/workflows/build-ipa.yml` | iOS | 没 Mac 时用 GitHub Actions 出包 | 只在编译时 |
| `.github/workflows/build-apk.yml` | Android | 没 JDK / Android SDK 时用 Actions 出 APK | 只在编译时 |
| `README.md` | 两边 | 原理与协议说明 | 不装 |

**结论：手机上最终只装两个东西——`app-debug.apk`（Android）和 `NotifyLink.ipa`（iOS）。** 其余都是编译期文件。

## 2. 前置条件

1. 一台 Android 手机，系统 8.0 以上（`minSdk 26`）。
2. iDroid 已装好并且能进桌面（串行没起来时 iOS 侧连上也收不到，因为没有 app 在跑）。
3. 8765 端口没被别的 app 占用（占用时 app 界面会直接显示「错误：绑定 127.0.0.1:8765 失败」）。
4. 电脑上有 `adb`（装 APK、装 IPA、看日志都用它）。
5. 本机**不需要** JDK / Android SDK / Gradle / macOS：两端的包都可以用本仓库的 GitHub Actions 出（见第 8 节）。

## 3. Android 端（宿主）安装

### 3.1 编 APK

**方式一：GitHub Actions（本机什么都没有也能做）**
把仓库推到 GitHub，Actions 里手动跑 `build-apk`，产物在 Artifacts 的 `NotifyLink-apk`。

**方式二：Android Studio**
1. `File → Open`，选仓库里的 **`android/`** 目录；
2. 等 Gradle sync 完成（首次会下 AGP 8.7.3 与 SDK 35）；
3. `Build → Build Bundle(s)/APK(s) → Build APK(s)`；
4. 产物：`android/app/build/outputs/apk/debug/app-debug.apk`。

**方式三：命令行**（需要 JDK 17 + Android SDK 35）
```sh
cd android
gradle assembleDebug          # Gradle 8.9+；工程里不含 wrapper，用系统 gradle 即可
# 或者生成一次 wrapper 后用它：gradle wrapper --gradle-version 8.9 && ./gradlew assembleDebug
```

### 3.2 装到手机

```sh
adb install -r app-debug.apk
```

### 3.3 授「通知使用权」（关键，不给就一条通知都读不到）

两种入口，任选：

- app 里点 **「打开通知使用权」**；
- 或手动：设置 → 通知与状态栏 → 通知使用权（部分 ROM 叫「通知读取权限」）→ 找到 **通知桥** → 打开。

### 3.4 给电池白名单（国产 ROM 必做）

设置 → 应用管理 → 通知桥 → 耗电管理 / 自启动 → 允许后台活动、允许自启动。不做的话锁屏几分钟服务就被杀，iOS 端表现为「断开，3 秒后重连」反复刷。

### 3.5 启动桥接

打开 app → 点 **「启动桥接」**。状态应变成：

```
服务：运行中
通知使用权：已授权
iOS 端地址：127.0.0.1:8765
```

状态栏会出现常驻通知「通知桥运行中」，这是前台服务，正常。

## 4. iOS 端（iDroid 内）安装

### 4.1 编 IPA

有 Mac + Xcode：

```sh
cd ios
sh build.sh
# → ios/build/NotifyLink.ipa（同时打印 sha256）
```

- 有 iOS 26/27 SDK 可以 `MIN_IOS=27.0 sh build.sh`，没有就用默认 `16.0`（只用到老 API，跑得起来）。
- 脚本做的事：`xcrun clang -target arm64` 编译 → 拷 `Info.plist` 与图标 → `codesign -f -s -` 签名 → `codesign --verify --deep --strict` 自检 → 拼 `Payload/NotifyLink.app` → `zip` 成 ipa。

没有 Mac：仓库里已经放好 `.github/workflows/build-ipa.yml`，推到 GitHub 后手动跑 `build-ipa`，产物在 Artifacts。**注意它只能保证产出一个形式合法的 ad-hoc 签名 ipa，是否被 iDroid 接受只能实机试**（见 `REVIEW.md` 第 4 节）。

### 4.2 装进 iDroid

在 iDroid 源码仓库根目录：

```sh
scripts/install-ipa.sh <本仓库>/ios/build/NotifyLink.ipa
```

- 需要 `adb` + 手机上的 root `su` 或可调试的 `run-as`（脚本两种都支持）。
- 另一种方式：把 ipa 传到手机，用「分享」发给 iDroid，走它的收件箱（`/private/var/mobile/Media/iDroidInbox`），`idroid-installd` 会装好，主屏幕出现图标。

### 4.3 首次打开

1. 主屏幕点 **「通知桥」**；
2. 系统弹「允许通知」→ **允许**（不允许的话横幅一条都不会有）；
3. 地址保持 `127.0.0.1`、端口 `8765`，**「打开即连接」** 默认开；
4. 若没自动连，点 **「连接」**。

状态应从「连接 127.0.0.1:8765 …」变成 **「已连接」**。连上瞬间，Android 端会把最近 20 条通知补发一遍，iOS 会连着弹一批——这是预期行为。

## 5. 验证

### 5.0 先验 loopback 直通（装包之前就能做，强烈建议）

整条方案只靠一个前提：iDroid 里连 `127.0.0.1:8765` 命中的是宿主上监听 8765 的进程。这一步不通，装完也是白装。不用装任何 app、不需要 root：

```powershell
# 手机开 USB 调试并授权后，在仓库根目录
powershell -ExecutionPolicy Bypass -File tools\loopback-check.ps1
# 或者直接双击 tools\loopback-check.cmd
```

脚本会：在宿主上起一个 nc 监听 → 先用 adb shell 自测探针 → 让你在 iDroid 里用浏览器打开 `http://127.0.0.1:8765/` → 看宿主收没收到请求。

- 宿主日志出现 `RECV GET /` → 直通成立，可以往下装。
- 什么也没收到 → 脚本会告诉你怎么判别"guest 是不是独立网络栈"，以及对应的改法。

### 5.1 发一条测试通知

```sh
adb shell cmd notification post -S bigtext -t "测试标题" tag1 "来自宿主的通知"
```

iOS 侧应立刻弹横幅。没弹就按第 6 节查。

### 5.2 看端口有没有在听

8765 = `0x223D`：

```sh
adb shell cat /proc/net/tcp | grep -i 223D
```

有 `0A`（LISTEN，地址 `0100007F`）说明 Android 端在听。

### 5.3 看 iOS 端连没连上

Android 端日志：

```sh
adb logcat -s NotifyBridge
# listening on 127.0.0.1:8765
```

iOS 端日志：

```
NotifyLink: notification permission granted=1 error=(null)
```

### 5.4 真实场景

微信来消息 → iOS 横幅标题是联系人、副标题是「微信」、正文是消息内容。同一会话的多条会自动归到一组（按包名做 `threadIdentifier`）。

## 6. 排错

| 现象 | 原因 | 处理 |
|---|---|---|
| iOS 一直「连接 …」，不变「已连接」 | Android 端服务没起、或端口被占 | 6 秒后会自己变成「连接超时，3 秒后重试」；看 Android app 状态是否「运行中」+ 有没有红色错误行；`adb shell cat /proc/net/tcp \| grep 223D`；换个端口（改 `BridgeService.PORT` + iOS 端端口） |
| 连上了但一条通知都不来 | 没授通知使用权 | 设置里确认「通知桥」在通知使用权列表里 |
| 只来一部分 | 被当组成摘要/常驻过滤了 | 这是设计：组摘要（"3 条新消息"聚合行）、前台服务通知不转发 |
| 锁屏一会儿就断 | 国产 ROM 杀了前台服务 | 加电池白名单、允许自启动 |
| iOS 后台收不到、前台正常 | 静音保活被系统掐了（低电量模式会掐） | 关低电量模式；或接受"只在 app 开着时收" |
| 弹了但没声音/没横幅 | iOS 通知权限只给了"通知中心" | 设置 → 通知 → 通知桥 → 横幅样式改为"持续" |
| Android 端日志 `BindException` | 8765 已被占用 | 改端口，或重启手机释放 |

## 7. 和另外两个包的区别（别混）

| 包 | 做什么 | 装几处 |
|---|---|---|
| `NotifyLink/`（本包） | 宿主通知 → iDroid 本地通知 | Android 一个 APK + iOS 一个 IPA |
| `SignalBars-IPA/` | 状态栏画移动信号条 | 只装 iOS 一个 IPA（自己把 dylib 写进 `/var/jb`） |
| `ios-cellular-bars/` | 上一版纯源码方案（tweak + adb 推文件） | 手工放文件，不含 app |

## 8. 用 GitHub Actions 出两个包（本机无工具链）

仓库根目录要**就是**本项目根（`android/`、`ios/`、`.github/` 在同一层）。已经有两条 workflow：

| workflow | runner | 产物 | 触发 |
|---|---|---|---|
| `build-apk` | `ubuntu-latest` | `NotifyLink-apk`（`app-debug.apk`） | 手动 / 改 `android/**` |
| `build-ipa` | `ubuntu-latest` | `NotifyLink-ipa`（`NotifyLink.ipa` + sha256） | 手动 / 改 `ios/**` |

步骤：推到 GitHub → 仓库 **Actions** 页 → 左边选 workflow → **Run workflow** → 跑完在该次运行页面底部 **Artifacts** 下载。

要点：

- **公开仓库免费**；私有仓库按分钟计费。
- `build-apk` 不需要提交 gradle wrapper 二进制，workflow 用 `gradle/actions/setup-gradle` 装 Gradle 8.9。
- `build-ipa` 在 `ubuntu-latest` 上用 Theos 的 Linux iOS 工具链（clang + ld64 + ldid）交叉编译，用 `ios/build-ipa-linux.sh` 打包；不再依赖 macOS runner。
- `build-ipa` 的 ad-hoc 签名（`ldid -S`）**不保证被 iDroid 接受**。如果装不上，优先怀疑签名；本机有 Mac 时仍可用 `ios/build.sh`（`codesign`）对比验证。
- 工具链/SDK 的下载地址在 workflow 里写死了版本；升级时改 `test-210562a` / `master-146e41f` / `iPhoneOS16.5.sdk` 即可。

> （注：部分内容由豆包 AI 生成）