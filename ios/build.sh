#!/bin/sh
# 在 macOS + Xcode 上出一份 NotifyLink.ipa（arm64，ad-hoc 签名，装进 iDroid 即可）。
#   sh build.sh            → build/NotifyLink.ipa
#   MIN_IOS=27.0 sh build.sh
set -eu
cd "$(dirname "$0")"

MIN_IOS="${MIN_IOS:-16.0}"
OUT=build
APP="$OUT/Payload/NotifyLink.app"

command -v xcrun >/dev/null 2>&1 || {
  echo "需要 macOS + Xcode：找不到 xcrun。没有 Mac 就用 .github/workflows/build-ipa.yml。" >&2
  exit 1
}

echo "Xcode: $(xcodebuild -version 2>/dev/null | head -1)"
echo "iOS SDK: $(xcrun --sdk iphoneos --show-sdk-version)   最低 iOS: $MIN_IOS"

rm -rf "$OUT"
mkdir -p "$APP"

xcrun -sdk iphoneos clang -arch arm64 -miphoneos-version-min="$MIN_IOS" \
  -O2 -fobjc-arc -Wall -Wextra -Wno-unused-parameter \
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

# 先签可执行文件，再签整个 bundle（后者给资源封 CodeResources）。
# 注意：签名之后不能再改 bundle 里的任何文件，否则封印失效、装上去打不开。
codesign --force --sign - --timestamp=none "$APP/NotifyLink"
codesign --force --sign - --timestamp=none "$APP"

codesign --verify --deep --strict "$APP"
echo "签名自检通过"

(cd "$OUT" && rm -f NotifyLink.ipa && zip -qry NotifyLink.ipa Payload)

ls -l "$OUT/NotifyLink.ipa"
shasum -a 256 "$OUT/NotifyLink.ipa" | tee "$OUT/NotifyLink.ipa.sha256"
