# 工程检查报告：缺了什么、修了什么、GitHub 出包可行吗

> 日期：2026-12-25　范围：本仓库全部文件

## 1. 原来缺的工程文件（已补）

原来的文件是"扁平摊在根目录"的源码堆，不是能编译的工程树。缺的是：

| 文件 | 状态 | 说明 |
|---|---|---|
| `android/app/src/main/AndroidManifest.xml` | **原来完全没有** | `INSTALL.md` 里列了它，但文件不存在。没有它 APK 根本编不出来：通知使用权服务、前台服务、权限全在它里面声明 |
| `android/build.gradle`（根） | 补 | 原来根目录那个 `build.gradle` 其实是**app 模块**的（有 `namespace`），根脚本要单独声明 AGP 版本 |
| `android/app/build.gradle` | 补 | 加了 `buildTypes`、`lint` 配置 |
| `android/settings.gradle` | 补 | 原文件被压成了 `settings.gradle.zip`（还多了一个 `settings.gradle\settings.gradle` 怪路径），已解出来重写 |
| `android/app/src/main/res/values/strings.xml` | 补 | Manifest 引用 `@string/app_name`，缺资源会编译失败 |
| `android/app/src/main/res/drawable/ic_launcher.xml` | 补 | 桌面图标，纯矢量 |
| `ios/AppIcon/AppIcon60x60@2x.png`、`@3x.png` | 补 | 缺图标在 iDroid 桌面是个白块 |
| `.github/workflows/build-ipa.yml` | 修 | 原来在 `ios/build-ipa.yml`，GitHub 只认 `.github/workflows/`，放在 `ios/` 下永远不会被执行 |
| `.github/workflows/build-apk.yml` | 新增 | 本机没 JDK / Android SDK 时也能出 APK |
| `.gitignore` | 新增 | 避免把 `build/`、`.gradle/` 提交进去 |

目录现在是：`android/`（Gradle 工程）+ `ios/`（脚本直编工程）+ `.github/workflows/` + 两个文档。

## 2. 修掉的三个真 bug

### 2.1 iOS 端"3 秒重连"其实从来没生效

原代码：

```objc
- (void)retry {
  if (_stopped) return;              // ← _stopped 刚被置 YES
  ...
}
```

而调用它的地方是 `[self report:@"断开"]; [self disconnect]; [self retry];`，`disconnect` 里第一行就是 `_stopped = YES`。所以**每次断线，重连函数第一行就 return 了**，表现就是"断开后必须手点连接"，和 README 里写的"3 秒重试一次"完全不符。

改法：把"用户想不想连"（`_wanted`）和"当前连接在不在"（`_open`）拆开，`disconnect` 只负责置 `_wanted = NO`，内部拆连接交给新的 `teardown`，`retry` 看 `_wanted`。另外补了 6 秒连接超时——原来宿主服务没起时会永远停在「连接 …」，转都不转。

### 2.2 Android 14+ 前台服务会直接崩

`targetSdk 35`，Android 14（API 34）起 `startForeground()` **必须带前台服务类型**，否则抛 `MissingForegroundServiceTypeException`、服务起不来。原代码没声明类型也没传类型。

改法：Manifest 里 `android:foregroundServiceType="specialUse"` + `PROPERTY_SPECIAL_USE_FGS_SUBTYPE` + 权限 `FOREGROUND_SERVICE_SPECIAL_USE`；代码里 API 34+ 走三参数 `startForeground(id, notice, FOREGROUND_SERVICE_TYPE_SPECIAL_USE)`。

### 2.3 端口被占用时界面照样显示"运行中"

原来 `running = true` 在起 accept 线程之前就设了，而 `ServerSocket` 是在线程里才 bind 的 —— 端口被占、bind 失败，`accept loop ended` 只进日志，界面依然写「服务：运行中」，用户看到"在跑但 iOS 连不上"。

改法：`onCreate` 里同步 bind，成功才 `running = true`；失败记 `lastError` 并 `stopSelf()`，界面上直接显示「错误：绑定 127.0.0.1:8765 失败（端口被占用？）」。

## 3. 顺带做的优化

| 改动 | 为什么 |
|---|---|
| 补发队列 `RECENT` 改成静态 | 原来在实例上，服务被系统杀掉再起来，缓存就空了；现在 iOS 重连还能补发最近 20 条 |
| 新增 ping 心跳（20 秒） | 没有心跳时，死连接会一直留在 `clients` 里；写失败才发现太晚。iOS 侧同步加了「没有 `pkg` 的行不当通知」的守卫，否则 ping 会弹空横幅 |
| 正文截断 2000 字 | 有些 app 正文几万字，一行 JSON 能把 socket 缓冲和 iOS 内存顶爆 |
| `sbn.isOngoing()` 代替手撸 flag | 前者才是官方判断，顺带覆盖 `FLAG_FOREGROUND_SERVICE` |
| 界面加「加入电池优化白名单」 | README 让用户自己去设置里翻，不如给个按钮 |
| 状态里显示 `lastError` | 见 2.3 |
| `build.sh`：`set -eu` + `codesign --verify --deep --strict` 自检 | workflow 只看脚本退出码；没有 `set -e` 时 `codesign`/`zip` 失败会被吞掉，最后安静上传一个坏包 |
| `build.sh`：`zip` 前 `rm -f` 旧 ipa | 否则往旧包上追加，残留条目 |
| `build.sh`：加 `PkgInfo`、把 `Info.plist`/图标都放在**最后一次签名之前** | 签名会 seal bundle 内容，签完再拷文件必然失效 |
| workflow 加 `overwrite: true` | artifact 不可变，重跑同一个 run 会因同名冲突失败 |

## 4. GitHub Actions 出包：可行，但只解决一半

**能成立的部分（已核实）**

- `macos-15` 可用，是 **arm64 / M1**（3 核 7 GB）。Intel 版叫 `macos-15-intel`。
- 预装 Xcode 16.4（默认，iOS SDK 18.5），另有 Xcode 26.x（iOS SDK 26.x）。
- `xcrun -sdk iphoneos clang` 单文件直编是标准做法，arm64 主机编 arm64 不需要额外交叉编译参数。
- `codesign -f -s -`（ad-hoc）在托管 runner 上**没有任何证书/钥匙串限制**——ad-hoc 本来就不用 identity。
- `upload-artifact` 能传 `.ipa`，无类型限制；默认保留 90 天。
- 成本：**公开仓库免费**；私有仓库 macOS $0.062/分钟，Free 的 $12 额度约 190 次/月。一次构建 1–3 分钟。

**必须知道的限制**

1. **`macos-15` 将在 2027-11-29 退役**，中长期迁 `macos-26`。
2. **它只能证明"产出了一个形式合法的 ad-hoc 签名 IPA"，不能证明 iDroid 会接受这个签名。** iDroid 用 `install-ipa.sh` + adb/root 安装，理论上跳过校验，但没有任何公开资料能确认；这是整条链上唯一无法离线验证的环节，只能实机试。
3. 原来那个 workflow 就算放进 `.github/workflows/` 也跑不出东西：`working-directory: NotifyLink/ios` 要求仓库里真有 `NotifyLink/ios` 这层目录，而实际布局是仓库根下直接 `ios/`。已改。

**更便宜的另一条路**：WSL + [Theos](https://theos.dev/docs/installation-linux) 交叉编译，签名用 `ldid -S`（越狱圈标准做法），可以直接在 `ubuntu-latest` 上跑，单价是 macOS 的 1/10。如果 GitHub 那条路在真机上装不进去，先怀疑签名，换 `ldid` 试。

**不适用**：AltStore / SideStore 要靠 Apple ID 注册 App ID、7 天过期、上限 10 个，与"无账号 + 越狱式环境"的前提相反。

## 5. 仍然无法在这里验证的三件事

1. **`127.0.0.1` 跨系统直通**（整套方案的支点）。`README.md` 引用的 `kernel/bsd_net.cpp:2654`、`tools/fwprep/launchd.go` 不在这个文件夹里，我无法核对。装机前建议先单独验这一步：宿主 `nc -l 8765`，iDroid 里 `nc 127.0.0.1 8765`。
2. **iOS 端没有编译过**。这里没有 macOS、没有 iPhoneOS SDK。本地能做的只有静态检查（括号/`@end` 配平、`sh -n`、plist 解析），全部通过，但**不等于能编过**。
3. **ad-hoc 签名被 iDroid 接受**（见 4.2）。

## 6. 本地验证做了什么

| 检查 | 结果 |
|---|---|
| 3 个 Java 文件用 `javac 17 + android-35/android.jar` 真编译 | **0 error**，只有 1 个预期内的 `Notification.Builder(Context)` 弃用警告 |
| `aapt2 compile` + `aapt2 link`（真跑 Android 资源编译器） | **exit 0**：清单通过 schema 校验、资源引用都能解析、长出 2.8 KB 的 apk |
| `aapt2 dump badging` 回读 | `minSdk 26` / `targetSdk 35` / 5 个权限 / 2 个 service 全在 |
| `aapt2 dump xmltree` 回读 BridgeService | `foregroundServiceType=0x40000000`（正是 `SPECIAL_USE`），`<property>` 也落了盘 |
| `AndroidManifest.xml` / `strings.xml` / `ic_launcher.xml` / `Info.plist` XML 解析 | 全部通过 |
| 两个 workflow 用 `yaml` 解析器解析 | 通过，结构符合预期 |
| `ios/build.sh` 语法 `sh -n` | 通过 |
| `NotifyLink.m` 括号与 `@interface/@implementation/@end` 配平 | 6 interface + 1 protocol + 6 implementation = 13 个 `@end`，配平 |
| 图标像素抽样 | 蓝底 `(43,98,232)`、白卡、双色条，符合设计 |

> 注意：`aapt2` 单独校验时清单要自己补 `package="dev.idroid.notifylink"`。仓库里的清单**故意不写** `package`——AGP 8 用 `namespace` 注入，写了反而报错。这只影响单独跑 aapt2，不影响正常构建。

## 7. 建议的下一步顺序

1. 先验第 5.1 条（loopback 直通）——这一步不通，后面全白搭。
2. 公开仓库 → 手动跑 `build-apk`，装 APK，授权 + 启动 + 白名单。
3. 跑 `build-ipa`，拿 ipa 用 `scripts/install-ipa.sh` 装进 iDroid，看图标能不能出现（这就是第 4.2 条那个未知数的答案）。
4. 两条都通了，再谈回跳（点通知跳到对应 app）和通知合并。
