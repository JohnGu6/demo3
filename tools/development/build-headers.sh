#!/usr/bin/env bash
# 只生成 dist/include，不编译引擎。
#
# 引擎二进制（XUL + dylib + 资源树）由上游 0.25.1 发布包提供，这里只做：
#   configure -> mach build export -> 补全头文件闭包
#
# 三个必须堵的坑：
#   1. bootstrap 要开。Firefox 162 在 iOS 上强制 lld，Apple clang 不认 -fuse-ld=lld，
#      configure 会报 "Failed to find an adequate linker"。bootstrap 装的 Mozilla clang 自带 lld。
#   2. bootstrap 的 SDK 下载要关。它会去 Apple CDN 取 MacOSX27.2.sdk / iPhoneOS18.4.sdk，
#      runner 上下不下来（sha512 对不上）直接判死。关掉后走 Xcode 自带的。
#   3. Firefox 162 写死要求 macOS SDK >= 27.2 / iOS SDK >= 18.4，把下限改到 13.0。
#      我们只生成头，SDK 版本高低不影响头的内容。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
FF="$ROOT/engine/firefox"
TARGET="aarch64-apple-ios"

cd "$ROOT"

[ -d "$FF" ] || { echo "::error::缺少源码树 engine/firefox"; exit 1; }

echo "=== 环境"
xcodebuild -version || true
echo "macOS SDK: $(xcrun --sdk macosx --show-sdk-version 2>/dev/null || echo unknown)"
echo "iOS SDK:   $(xcrun --sdk iphoneos --show-sdk-version 2>/dev/null || echo unknown)"
echo "clang:     $(clang --version | head -1)"

echo "=== 放开 SDK 版本下限（只影响 configure 的门槛判断）"
python3 - "$FF/build/moz.configure/toolchain.configure" <<'PY'
import re
import sys

path = sys.argv[1]
src = open(path).read()
for name in ("mac_sdk_min_version", "ios_sdk_min_version"):
    pattern = re.compile(r'(def %s\(\):\s*\n\s*return )"[^"]+"' % name)
    new, count = pattern.subn(r'\1"13.0"', src, count=1)
    if count == 0:
        print("WARN: 没找到 %s，源码结构可能变了" % name)
    else:
        print("patched %s -> 13.0" % name)
        src = new
open(path, "w").write(src)
PY

echo "=== 关掉两个 SDK 的 bootstrap 下载（保留 clang 的 bootstrap，我们需要它自带的 lld）"
python3 - "$FF/build/moz.configure/toolchain.configure" <<'PY'
import sys

path = sys.argv[1]
src = open(path).read()
pairs = [
    ('when=depends("--with-macos-sdk")(lambda x: not x),', "when=False,"),
    ('when=depends("--with-ios-sdk")(lambda x: not x)', "when=False"),
]
for old, new in pairs:
    if old in src:
        src = src.replace(old, new, 1)
        print("patched:", old)
    else:
        print("WARN: 没找到 %r" % old)
open(path, "w").write(src)
PY

if [ -f "$FF/.mozconfig" ]; then
	mv "$FF/.mozconfig" "$FF/.mozconfig.bak"
fi

# 和上游发布二进制同一套配置
{
	echo "ac_add_options --enable-application=mobile/ios"
	echo "ac_add_options --target=$TARGET"
	echo "ac_add_options --enable-ios-target=13.0"
	echo "ac_add_options --enable-optimize"
	echo "ac_add_options --enable-release"
	echo "ac_add_options --enable-rust-simd"
	echo "ac_add_options --enable-lto"
	echo "ac_add_options --disable-debug"
	echo "ac_add_options --disable-tests"
	echo "ac_add_options --enable-bootstrap"
	echo "mk_add_options AUTOCLOBBER=1"
} >"$FF/.mozconfig"

if ! rustup target list | grep -q "^$TARGET (installed)"; then
	rustup target add "$TARGET"
fi

cd "$FF"

echo "=== configure"
if ! ./mach configure; then
	echo "::error::configure 失败，下面是 mozconfig.log 尾部"
	tail -60 "obj-$TARGET/mozconfig.log" 2>/dev/null || true
	exit 1
fi

echo "=== build export（只生成头文件，不编 C++）"
if ! ./mach build export; then
	echo "::error::build export 失败"
	exit 1
fi

rm -f "$FF/.mozconfig"
if [ -f "$FF/.mozconfig.bak" ]; then
	mv "$FF/.mozconfig.bak" "$FF/.mozconfig"
fi

cd "$ROOT"

DIST="$FF/obj-$TARGET/dist"
if [ ! -d "$DIST/include" ]; then
	echo "::error::没生成 dist/include"
	exit 1
fi
echo "export 产出：$(find "$DIST/include" -type f | wc -l | tr -d ' ') 个文件，$(du -sh "$DIST/include" | cut -f1)"

echo "=== 补全头文件闭包"
# export 不保证把每个目录的 EXPORTS 都装进去（实测 xpcom/base 整块缺失），
# 这里从 App 源码的实际 include 出发递归补齐，补不上就当场失败。
python3 "$ROOT/tools/development/stage-headers.py" --root "$ROOT"

echo "=== 完成"
