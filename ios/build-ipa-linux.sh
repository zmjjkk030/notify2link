#!/bin/sh
# 在 Linux 上用 Theos 的 iOS 工具链交叉编译出 NotifyLink.ipa（arm64，ldid ad-hoc 签名）。
#   THEOS=/path/to/theos sh build-ipa-linux.sh
#
# 需要的目录结构（Theos 安装器装完就是这个布局）：
#   $THEOS/toolchain/linux/iphone/bin/{clang,ld,...,ldid}
#   $THEOS/sdks/iPhoneOS16.5.sdk
#
# 可用环境变量：
#   THEOS          Theos 根目录，默认 $HOME/theos
#   IOS_TOOLCHAIN  工具链 bin 目录，默认 $THEOS/toolchain/linux/iphone/bin
#   IOS_SDK        SDK 目录，默认 $THEOS/sdks 下版本最高的 iPhoneOS*.sdk
#   MIN_IOS        最低 iOS 版本，默认 16.0
set -eu
cd "$(dirname "$0")"

MIN_IOS="${MIN_IOS:-16.0}"
THEOS="${THEOS:-$HOME/theos}"
OUT=build
APP="$OUT/Payload/NotifyLink.app"
BIN="${IOS_TOOLCHAIN:-$THEOS/toolchain/linux/iphone/bin}"

if [ -n "${IOS_SDK:-}" ]; then
  SDK="$IOS_SDK"
else
  SDK=""
  for d in "$THEOS"/sdks/iPhoneOS*.sdk; do
    [ -d "$d" ] || continue
    SDK="$d"
  done
fi

if [ -z "$SDK" ] || [ ! -d "$SDK" ]; then
  echo "找不到 iOS SDK：$THEOS/sdks/iPhoneOS*.sdk（先装 Theos 的 iPhoneOS SDK）" >&2
  exit 1
fi
if [ ! -x "$BIN/clang" ]; then
  echo "找不到 Theos clang：$BIN/clang（先装 Theos 的 Linux iOS 工具链）" >&2
  exit 1
fi
LDID="$BIN/ldid"
if [ ! -x "$LDID" ]; then
  LDID="$(command -v ldid || true)"
fi
if [ -z "$LDID" ]; then
  echo "找不到 ldid" >&2
  exit 1
fi

# 工具链的 ld64 / ldid 等都在 bin 里，放进 PATH 让 clang 能找到链接器。
PATH="$BIN:$PATH"
export PATH

echo "clang: $("$BIN/clang" --version | head -1)"
echo "iOS SDK: $SDK   最低 iOS: $MIN_IOS"
echo "ldid: $LDID"

rm -rf "$OUT"
mkdir -p "$APP"

# 显式 -target：在 Linux 主机上没有 -arch 的默认 Darwin 语义（与 Theos 的 VERSIONFLAGS 一致）。
"$BIN/clang" -target "arm64-apple-ios$MIN_IOS" \
  -isysroot "$SDK" -O2 -fobjc-arc -Wall -Wextra -Wno-unused-parameter \
  -framework Foundation -framework UIKit -framework UserNotifications -framework AVFoundation \
  -framework QuartzCore \
  NotifyLink.m -o "$APP/NotifyLink"

cp Info.plist "$APP/Info.plist"

# 图标：@2x / @3x 一起拷进去，缺了在桌面就是个白块。
if [ -d AppIcon ]; then
  for png in AppIcon/*.png; do
    [ -e "$png" ] || continue
    cp "$png" "$APP/"
  done
fi

# 老式 app 包里带个 PkgInfo，少数安装器会看它。
printf 'APPL????' > "$APP/PkgInfo"

# ldid -S 是临时签名（ad-hoc），不需要证书。
"$LDID" -S "$APP/NotifyLink"

(cd "$OUT" && rm -f NotifyLink.ipa && zip -qry NotifyLink.ipa Payload)

ls -l "$OUT/NotifyLink.ipa"
sha256sum "$OUT/NotifyLink.ipa" | tee "$OUT/NotifyLink.ipa.sha256"
