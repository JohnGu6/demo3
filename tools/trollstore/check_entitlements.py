#!/usr/bin/env python3
"""校验一个 Mach-O 的代码签名里写了哪些 entitlements，关键项缺失就报错。

对照对象是上游 Reynard TrollStore.tipa 的主程序（com.minh-ton.Reynard）：
platform-application / no-sandbox / get-task-allow 缺一不可。
"""
import plistlib
import struct
import sys

# 三个二进制各自该有什么，跟上游 TrollStore.tipa 里实测的结果一致
ROLES = {
    "main": ["platform-application", "com.apple.private.security.no-sandbox", "get-task-allow"],
    "helper": ["platform-application", "get-task-allow"],
    "jit": ["platform-application", "com.apple.private.security.no-sandbox"],
}
DEFAULT_ROLE = "main"

LC_CODE_SIGNATURE = 0x1D
CSSLOT_ENTITLEMENTS = 5


def read_entitlements(path):
    with open(path, "rb") as fh:
        head = fh.read(0x4000)
        ncmds = struct.unpack("<I", head[16:20])[0]
        offset = 32
        sig = None
        for _ in range(ncmds):
            cmd, size = struct.unpack("<II", head[offset:offset + 8])
            if cmd == LC_CODE_SIGNATURE:
                sig = struct.unpack("<II", head[offset + 8:offset + 16])
            if size <= 0:
                break
            offset += size
        if not sig:
            return None
        fh.seek(sig[0])
        blob = fh.read(sig[1])
    _, _, count = struct.unpack(">III", blob[:12])
    index = 12
    for _ in range(count):
        slot, blobs_off = struct.unpack(">II", blob[index:index + 8])
        index += 8
        _, length = struct.unpack(">II", blob[blobs_off:blobs_off + 8])
        if slot == CSSLOT_ENTITLEMENTS:
            return plistlib.loads(blob[blobs_off + 8:blobs_off + length])
    return None


def main() -> int:
    path = sys.argv[1]
    role = sys.argv[2] if len(sys.argv) > 2 else DEFAULT_ROLE
    if role not in ROLES:
        print("::error::未知角色 %s，可选：%s" % (role, list(ROLES)))
        return 1
    must = ROLES[role]
    ents = read_entitlements(path)
    if ents is None:
        print("::error::%s 没有代码签名或没有 entitlements" % path)
        print("::error::主程序没签上，装到巨魔上就是个普通沙盒 App")
        return 1
    print("[%s] entitlements 共 %d 项：" % (role, len(ents)))
    for key in sorted(ents):
        print("    %s = %s" % (key, ents[key]))
    missing = [k for k in must if k not in ents]
    if missing:
        print("::error::缺关键 entitlement: %s" % missing)
        return 1
    print("[%s] 巨魔签名 OK，该有的 %d 项都在：%s" % (role, len(must), ", ".join(must)))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
