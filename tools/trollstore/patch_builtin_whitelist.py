#!/usr/bin/env python3
"""把引擎里内置扩展的位置白名单放宽到千川扩展。

GeckoViewWebExtension.sys.mjs 的 validateBuiltInLocation() 只认两个位置：
  resource://android/...（Android 的 assets）
  resource://app/extensions/readerview/（iOS 端口上唯一放行的一个）
千川扩展用同一个入口安装就会被拒绝，表现是面板里 GeckoHandlerError 错误 1。

只改那一个比较语句，其它判断（必须以 / 结尾等）保持原样。
"""
import sys

OLD = '      uri.spec === "resource://app/extensions/readerview/";'
NEW = (
    '      uri.spec === "resource://app/extensions/readerview/" ||\n'
    '      uri.spec === "resource://app/extensions/qianchuan/";'
)
MARK = "resource://app/extensions/qianchuan/"


def main() -> int:
    path = sys.argv[1]
    with open(path, encoding="utf-8") as fh:
        text = fh.read()

    if MARK in text:
        print("已经放开过，跳过")
        return 0

    if OLD not in text:
        print("::error::白名单那一行跟预期不一致，引擎版本可能变了，需要重新核对")
        for line in text.splitlines():
            if "extensions/" in line and "uri.spec" in line:
                print("  实际: %s" % line)
        return 1

    with open(path, "w", encoding="utf-8") as fh:
        fh.write(text.replace(OLD, NEW, 1))
    print("已放开: %s" % MARK)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
