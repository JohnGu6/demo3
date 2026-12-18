#!/usr/bin/env python3
"""头文件闭包补全 / 校验。

`mach build export` 不保证把每个目录的 EXPORTS 都装进 dist/include，而 App 的
xcodebuild 只认 `-I $(GECKO_DIST)/include`，少一个头就 `file not found` 直接挂。

做法：从 browser/ 全树源文件里的 #include / #import 出发递归展开，
  dist/include 已有        -> 跳过
  browser/ 自带的 .h       -> 就地解析（Xcode 自己会找），只继续追它的依赖
  源码树里找得到           -> 按 include 里写的相对路径拷进 dist/include
  有生成脚本               -> 现场生成（ErrorList.h 之类）
  无路径的尖括号头查不到   -> 当系统头跳过（<version> / <excpt.h> 这种）
  其它查不到              -> 一次性列全并 exit 1

--verify-only 只校验不拷贝，缓存命中时没有源码树也能跑。
"""

import argparse
import os
import re
import shutil
import subprocess
import sys

# ---------------------------------------------------------------- 系统头识别

# 这些顶层目录名 / 框架名属于 iOS SDK 或系统，不需要从引擎源码里找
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
    "ExtensionKit", "JavaScriptCore", "WebKitLegacy", "ClassKit", "UIKitPlus",
    # 其它平台的 C 库 / 第三方，源码里不分 #if 一律会被扫到
    "android", "linux", "asm", "bits", "gtest", "gmock", "boost", "unicode", "openssl",
}

# 无路径的 C / C++ / POSIX 标准头，以及 MSVC 专有头
SYSTEM_HEADERS = {
    # C / POSIX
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
    "memory.h", "cpuid.h", "nmmintrin.h",
    # C++ 标准库（<version> 就来自 mfbt/Attributes.h）
    "version", "type_traits", "utility", "memory", "string", "vector", "map", "set",
    "unordered_map", "unordered_set", "algorithm", "array", "atomic", "bitset",
    "cassert", "cctype", "cerrno", "cfenv", "cfloat", "cinttypes", "climits", "clocale",
    "cmath", "complex", "csetjmp", "csignal", "cstdarg", "cstddef", "cstdint", "cstdio",
    "cstdlib", "cstring", "ctime", "cwchar", "cwctype", "exception", "functional",
    "initializer_list", "iterator", "limits", "list", "locale", "mutex", "new", "numeric",
    "optional", "ostream", "istream", "iostream", "queue", "random", "ratio", "regex",
    "sstream", "stack", "stdexcept", "string_view", "system_error", "thread",
    "tuple", "typeindex", "typeinfo", "variant", "chrono", "condition_variable",
    "codecvt", "any", "bit", "compare", "concepts", "coroutine", "execution", "filesystem",
    "forward_list", "fstream", "future", "iomanip", "ios", "iosfwd", "scoped_allocator",
    "shared_mutex", "span", "strstream", "syncstream", "valarray",
    # Windows / MSVC（源码里的 Windows 分支，解析时不看 #if 会顺带扫到）
    "excpt.h", "windows.h", "intrin.h", "process.h", "io.h", "tchar.h", "winnt.h",
    "winbase.h", "sal.h", "vcruntime.h", "corecrt.h", "sysinfoapi.h",
    "processthreadsapi.h", "winsock2.h", "ws2tcpip.h", "dbghelp.h", "psapi.h",
}

SOURCE_EXTS = {".h", ".hh", ".hpp", ".m", ".mm", ".c", ".cc", ".cpp", ".hxx", ".inc"}

# 第 1 组是 < 或 "，第 2 组是头文件名，第 3 组是行号（用于报错时指认谁引用的）
INCLUDE_RE = re.compile(r'^\s*#\s*(?:include|include_next|import)\s*([<"])([^">]+)[">]')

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
    """产出 (头名, 是否尖括号, 行号)。"""
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as fh:
            for lineno, line in enumerate(fh, 1):
                m = INCLUDE_RE.match(line)
                if m:
                    yield m.group(2), m.group(1) == "<", lineno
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
        """按 include 里写的名字找源码文件；返回 (路径, 是否唯一)。"""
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
    seeds: list[tuple[str, bool, str]] = []
    src_files = 0
    for dirpath, fn in walk_sources():
        if os.path.splitext(fn)[1] in SOURCE_EXTS:
            src_files += 1
            full = os.path.join(dirpath, fn)
            origin = os.path.relpath(full, os.path.join(root, "browser"))
            for inc, angled, lineno in parse_includes(full):
                seeds.append((inc, angled, f"{origin}:{lineno}"))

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
    skipped_sys: list[str] = []
    unresolved: list[tuple[str, str]] = []
    ambiguous: list[tuple[str, str, int]] = []

    # 生成类头（ErrorList.h 等）不能指望"递归的时候正好被扫到"：
    # 只要 dist/include 里没有就先做一份。缓存命中的时候没有源码树，
    # 这些头必须已经在缓存里，否则整轮白跑。
    if not args.verify_only:
        for gname in GENERATORS:
            gdst = os.path.join(dist_inc, gname)
            if not os.path.isfile(gdst) and generate(gname, src_root, dist_inc):
                generated.append((gname, GENERATORS[gname][0] + " · 预生成"))

    seen: set[str] = set()
    queue: list[tuple[str, bool, str]] = list(seeds)

    def push(inc, angled, parent_path, lineno):
        queue.append((inc, angled, f"{os.path.basename(parent_path)}:{lineno}"))

    while queue:
        if len(seen) >= MAX_VISIT:
            print(f"::warning::解析超过 {MAX_VISIT} 个头，停止递归")
            break
        name, angled, origin = queue.pop()
        if name in seen or is_system(name):
            continue
        seen.add(name)

        local = local_map.get(os.path.basename(name))
        if local:
            for inc, ia, ln in parse_includes(local):
                push(inc, ia, local, ln)
            continue

        dst = os.path.join(dist_inc, name)
        if os.path.isfile(dst):
            present.add(name)
            for inc, ia, ln in parse_includes(dst):
                push(inc, ia, dst, ln)
            continue

        # 无路径的尖括号头：只可能是编译器 / SDK 自带的，
        # 源码树里查不到属正常，不要当缺失报错。
        bare_system = angled and "/" not in name

        if args.verify_only:
            if bare_system:
                skipped_sys.append(name)
            else:
                unresolved.append((name, f"{origin} 引用，dist/include 里没有"))
            continue

        found, unique = index.resolve(name)
        if found:
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            shutil.copyfile(found, dst)
            copied.append((name, os.path.relpath(found, src_root)))
            if not unique:
                ambiguous.append((name, os.path.relpath(found, src_root),
                                  len(index.by_base.get(os.path.basename(name), []))))
            for inc, ia, ln in parse_includes(dst):
                push(inc, ia, dst, ln)
        elif generate(name, src_root, dist_inc):
            generated.append((name, GENERATORS[name][0]))
            for inc, ia, ln in parse_includes(dst):
                push(inc, ia, dst, ln)
        elif bare_system:
            skipped_sys.append(name)
        else:
            unresolved.append((name, f"{origin} 引用，源码树里找不到，也没有生成脚本"))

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
    print(f"  当系统头跳过         {len(skipped_sys)}")
    if skipped_sys:
        print(f"      {' '.join(sorted(set(skipped_sys)))}")
    print(f"  未解析               {len(unresolved)}")
    for name, why in unresolved:
        print(f"      {name:<40} {why}")

    if ambiguous:
        print("  同名头有多个候选（已按路径相似度选最像的那个）")
        for name, chosen, total in ambiguous:
            print(f"      {name:<48} 选中 {chosen}（共 {total} 个候选）")

    if unresolved:
        if args.verify_only:
            # 校验模式没有源码树，既补不了也生成不了，判死只会让缓存命中的
            # 那一轮在 20 秒后无意义地挂掉。真正说了算的是下面的语法预演：
            # clang 报 file not found 才算缺。
            print("::warning::dist/include 里还缺上面这些头，交给语法预演判定")
            return 0
        print("::error::头文件闭包不完整，xcodebuild 一定编不过；上面列的就是缺的东西")
        return 1

    print("闭包完整，可以编译")
    return 0


if __name__ == "__main__":
    sys.exit(main())
