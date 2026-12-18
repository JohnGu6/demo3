#!/usr/bin/env python3
"""列出目录下所有 Mach-O 文件（含 fat），每行一个路径。给巨魔签名用。"""
import os
import sys

MAGICS = {
    b"\xcf\xfa\xed\xfe",  # 64 位小端
    b"\xce\xfa\xed\xfe",  # 32 位小端
    b"\xca\xfe\xba\xbe",  # fat 大端
    b"\xbe\xba\xfe\xca",  # fat 小端
}


def main() -> int:
    root = sys.argv[1]
    for base, _, names in os.walk(root):
        for name in names:
            path = os.path.join(base, name)
            if os.path.islink(path):
                continue
            try:
                with open(path, "rb") as fh:
                    magic = fh.read(4)
            except OSError:
                continue
            if magic in MAGICS:
                print(path)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
