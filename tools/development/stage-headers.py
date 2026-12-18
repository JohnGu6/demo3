#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把 App 编译需要的引擎头从源码树搬进 dist/include，并保证闭包闭合。

为什么需要它
------------
`mach build export` 在免费 runner 上并不保证把每个目录的 EXPORTS 都装进
dist/include。实测：报 "build successful"、产出 2723 个头，但 xpcom/base
整块没有装进去（nsError.h、ErrorList.h 都在名单里，一个都没有），
于是 xcodebuild 编到 WebRequestErrorBridge.mm 就报 'nsError.h' file not found。
手工补一个、再撞下一个、再补一个，一轮一轮地试，是最差的解法。

这里的做法：从 App 源码的实际 #include 出发，递归解析依赖，dist/include
里没有的就按源码树里的真实位置补进去（保留 include 语句里写的相对路径），
直到闭包闭合。补不上的最后一次性全部列出来，不会一个个冒。

两种运行方式
------------
  stage-headers.py                 从源码树补全（需要 engine/firefox）
  stage-headers.py --verify-only   只校验 dist/include 够不够（缓存命中时用，不需要源码树）
"""

from __future__ import annotations

import argparse
import os
import re
import shutil
import subprocess
import sys

# ---------------------------------------------------------------- 系统头识别

# 这些顶层目录名 / 框架名属于 iOS SDK，不需要从引擎源码里找
SYSTEM_PREFIXES = {
    "Foundation", "UIKit", "CoreFoundation", "CoreGraphics", "CoreText", "QuartzCore",
    "AVFoundation", "AVKit", "AudioToolbox", "MediaPlayer", "Security", "SystemConfiguration",
    "MobileCoreServices", "UniformTypeIdentifiers", "os", "objc", "xpc", "libkern", "mach",
    "mach-o", "std", "sys", "netinet", "arpa", "net", "CommonCrypto", "Compression", "Dispatch",
    "Metal", "MetalKit", "WebKit", "SafariServices", "StoreKit", "Network", "CFNetwork",
    "ImageIO", "CoreImage", "CoreMedia", "CoreVideo", "Photos", "PhotosUI", "MapKit", "Contacts",
    "EventKit", "UserNotifications", "Intents", "WidgetKit", "Charts", "CryptoKit",
    "LocalAuthentication", "AuthenticationServices", "LinkPresentation", "QuickLook",
    "QuickLookThumbnailing", "Vision", "NaturalLanguage", "Speech", "CoreLocation", "CoreMotion",
    "CoreBluetooth", "CoreNFC", "CoreHaptics", "CoreML", "Accelerate", "OpenGLES", "GLKit",
    "SceneKit", "SpriteKit", "ARKit", "ReplayKit", "CallKit", "PushKit", "BackgroundTasks",
    "AdSupport", "AppTrackingTransparency", "DeviceCheck", "GameKit", "HealthKit", "HomeKit",
    "Messages", "PassKit", "PDFKit", "PencilKit", "SensorKit", "Social", "SpeechRecognition",
    "SystemExtensions", "ThreadNetwork", "TVServices", "VideoSubscriberAccount", "VisionKit",
    "WatchConnectivity", "WeatherKit", "iAd", "GameController", "CoreSpotlight", "CoreServices",
    "CoreTelephony", "CoreAudio", "CoreMIDI", "ExternalAccessory", "MultipeerConnectivity",
    "NetworkExtension", "NotificationCenter", "CoreData", "FamilyControls", "ManagedSettings",
    "ShazamKit", "SoundAnalysis", "TabularData", "CoreTransferable", "DataDetection",
    "ExtensionKit", "JavaScriptCore", "WebKitLegacy", "ClassKit", "CoreGraphics",
}

# 无路径的 C / POSIX 标准头
SYSTEM_HEADERS = {
    "stdio.h", "stdlib.h", "string.h", "strings.h", "math.h", "stdint.h", "stdbool.h",
    "stddef.h", "stdarg.h", "limits.h", "assert.h", "errno.h", "fcntl.h", "unistd.h",
    "time.h", "signal.h", "spawn.h", "pthread.h", "dlfcn.h", "uuid.h", "malloc.h",
    "alloca.h", "ctype.h", "wchar.h", "inttypes.h", "float.h", "iso646.h", "locale.h",
    "setjmp.h", "tgmath.h", "wctype.h", "complex.h", "fenv.h", "zlib.h", "syslog.h",
    "termios.h", "dirent.h", "libgen.h", "regex.h", "search.h", "glob.h", "fnmatch.h",
    "wordexp.h", "semaphore.h", "sched.h", "pwd.h", "grp.h", "netdb.h", "poll.h",
    "utime.h", "ftw.h", "monetary.h", "nl_types.h", "iconv.h", "langinfo.h", "aio.h",
    "mqueue.h", "paths.h", "vis.h", "xlocale.h", "block.h", "objc.h", "Availability.h",
    "TargetConditionals.h", "osavailability.h", "libkern.h", "mach.h", "crt_externs.h",
}

SOURCE_EXTS = {".h", ".hh", ".hpp", ".m", ".mm", ".c", ".cc", ".cpp", ".hxx", ".inc"}
INCLUDE_RE = re.compile(r'^\s*#\s*(?:include|include_next|import)\s*[<"]([^">]+)[">]')

# 递归上限，防止意外把整个源码树拖进来
MAX_VISIT = 4000

# 生成类头：源码树里没有 .h，但有生成脚本
GENERATORS = {
    "ErrorList.h": ("xpcom/base/ErrorList.py", "error_list_h"),
    "ErrorNamesInternal.h": ("xpcom/base/ErrorList.py", "error_names_internal_h"),
}


def is_system(name: str) -> bool:
    if "/" in name:
        return name.split("/", 1)[0] in SYSTEM_PREFIXES
    return name in SYSTEM_HEADERS


def parse_includes(path: str):
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as fh:
            for line in fh:
                m = INCLUDE_RE.match(line)
                if m:
                    yield m.group(1)
    except OSError:
        return


# ---------------------------------------------------------------- 源码树索引

class SourceIndex:
    def __init__(self, src_root: str):
        self.root = src_root
        self.by_base: dict[str, list[str]] = {}
        for dirpath, dirnames, filenames in os.walk(src_root):
            dirnames[:] = [
                d for d in dirnames
                if not d.startswith(".git") and not d.startswith("obj-")
            ]
            for fn in filenames:
                if os.path.splitext(fn)[1] in SOURCE_EXTS:
                    self.by_base.setdefault(fn, []).append(os.path.join(dirpath, fn))

    def resolve(self, name: str):
        """按 include 里写的名字找源码文件；返回 (路径, 是否唯一) 或 (None, False)。"""
        exact = os.path.join(self.root, name)
        if os.path.isfile(exact):
            return exact, True

        base = os.path.basename(name)
        cands = self.by_base.get(base) or []
        if not cands:
            return None, False
        if len(cands) == 1:
            return cands[0], True

        parts = name.split("/")[:-1]

        def score(p: str):
            rel = os.path.relpath(p, self.root).replace("\\", "/").split("/")
            shared = len(set(parts) & set(rel[:-1]))
            noisy = -1 if any(x in ("testing", "tests", "test", "gtest") for x in rel) else 0
            # shared 越多越优先，噪声目录越少越优先，路径越短越优先
            return (shared, noisy, -len(rel))

        best = max(cands, key=score)
        return best, len(cands) == 1


# ---------------------------------------------------------------- 主流程

def generate(name: str, src_root: str, dist_inc: str) -> bool:
    """用源码树里的生成脚本现做一份头。"""
    spec = GENERATORS.get(name)
    if not spec:
        return False
    script_rel, entry = spec
    script = os.path.join(src_root, script_rel)
    if not os.path.isfile(script):
        return False

    dst = os.path.join(dist_inc, name)
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    code = (
        "import sys, os, importlib.util\n"
        f"spec = importlib.util.spec_from_file_location('gen', {script!r})\n"
        "mod = importlib.util.module_from_spec(spec)\n"
        "spec.loader.exec_module(mod)\n"
        f"getattr(mod, {entry!r})(sys.stdout)\n"
    )
    try:
        with open(dst, "w", encoding="utf-8") as out:
            subprocess.run([sys.executable, "-c", code], stdout=out, check=True,
                           stderr=subprocess.PIPE)
    except (subprocess.CalledProcessError, OSError):
        if os.path.exists(dst):
            os.unlink(dst)
        return False
    return True


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..")))
    ap.add_argument("--verify-only", action="store_true")
    args = ap.parse_args()

    root = os.path.abspath(args.root)
    src_root = os.path.join(root, "engine", "firefox")
    dist_inc = os.path.join(src_root, "obj-aarch64-apple-ios", "dist", "include")
    app_dirs = [os.path.join(root, "browser")]
    # 扫 browser/ 全树：Helper / Extensions / Configuration 这些 target 里的头
    # 也是就地解析的，不能只盯 GeckoView 和 Reynard 两个目录。
    skip_dirs = {"build", "DerivedData"}

    def walk_sources():
        for base in app_dirs:
            for dirpath, dirnames, filenames in os.walk(base):
                dirnames[:] = [
                    d for d in dirnames
                    if not d.startswith(".") and d not in skip_dirs and not d.endswith(".xcodeproj")
                ]
                for fn in filenames:
                    yield dirpath, fn

    if not os.path.isdir(dist_inc):
        print(f"::error::找不到 {dist_inc}")
        return 1
    if not args.verify_only and not os.path.isdir(src_root):
        print(f"::error::找不到源码树 {src_root}")
        return 1

    # ---- 收集种子：App 源码里的全部 include
    seeds: list[tuple[str, str]] = []
    src_files = 0
    for dirpath, fn in walk_sources():
        if os.path.splitext(fn)[1] in SOURCE_EXTS:
            src_files += 1
            for inc in parse_includes(os.path.join(dirpath, fn)):
                seeds.append((inc, os.path.join(dirpath, fn)))

    # 仓库自带的头（browser/ 下的 .h）由 Xcode 就地解析，不需要搬进 dist/include。
    # 但它们的依赖要照常追，否则会漏掉它们引用的引擎头。
    local_map: dict[str, str] = {}
    for dirpath, fn in walk_sources():
        if os.path.splitext(fn)[1] in (".h", ".hh", ".hpp"):
            local_map.setdefault(fn, os.path.join(dirpath, fn))

    index = None if args.verify_only else SourceIndex(src_root)

    present: set[str] = set()
    copied: list[tuple[str, str]] = []
    generated: list[tuple[str, str]] = []
    unresolved: list[tuple[str, str]] = []
    ambiguous: list[tuple[str, str, int]] = []

    seen: set[str] = set()
    queue: list[str] = [name for name, _ in seeds]

    while queue:
        if len(seen) >= MAX_VISIT:
            print(f"::warning::解析超过 {MAX_VISIT} 个头，停止递归")
            break
        name = queue.pop()
        if name in seen or is_system(name):
            continue
        seen.add(name)

        local = local_map.get(os.path.basename(name))
        if local:
            for inc in parse_includes(local):
                if inc not in seen:
                    queue.append(inc)
            continue

        dst = os.path.join(dist_inc, name)
        if os.path.isfile(dst):
            present.add(name)
            for inc in parse_includes(dst):
                if inc not in seen:
                    queue.append(inc)
            continue

        if args.verify_only:
            unresolved.append((name, "dist/include 里没有"))
            continue

        found, unique = index.resolve(name)
        if found:
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            shutil.copyfile(found, dst)
            copied.append((name, os.path.relpath(found, src_root)))
            if not unique:
                ambiguous.append((name, os.path.relpath(found, src_root), len(index.by_base.get(os.path.basename(name), []))))
            for inc in parse_includes(dst):
                if inc not in seen:
                    queue.append(inc)
        elif generate(name, src_root, dist_inc):
            generated.append((name, GENERATORS[name][0]))
            for inc in parse_includes(dst):
                if inc not in seen:
                    queue.append(inc)
        else:
            unresolved.append((name, "源码树里找不到，也没有生成脚本"))

    # ---- 报告
    mode = "校验" if args.verify_only else "补全"
    print("=" * 62)
    print(f"头文件闭包{mode}")
    print(f"  App 源文件           {src_files}")
    print(f"  解析到的头           {len(seen)}")
    print(f"  dist/include 已有    {len(present)}")
    if not args.verify_only:
        print(f"  从源码补入           {len(copied)}")
        for name, where in copied:
            print(f"      {name:<48} <- {where}")
        print(f"  现场生成             {len(generated)}")
        for name, via in generated:
            print(f"      {name:<48} <- {via}")
    print(f"  未解析               {len(unresolved)}")
    for name, why in unresolved:
        print(f"      {name:<48} {why}")

    if ambiguous:
        print("  同名头有多个候选（已按路径相似度选最像的那个）")
        for name, chosen, total in ambiguous:
            print(f"      {name:<48} 选中 {chosen}（共 {total} 个候选）")

    if unresolved:
        print("::error::头文件闭包不完整，xcodebuild 一定编不过；上面列的就是缺的东西")
        return 1

    print("闭包完整，可以编译")
    return 0


if __name__ == "__main__":
    sys.exit(main())
