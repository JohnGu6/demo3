#!/usr/bin/env bash
# 把 patches/ 下的补丁打到 engine/firefox 源码树上。
#
# 上游原版（zsh）依赖 git submodule，且打不上时交互式等回车，CI 里跑不了。
# 这里改成：直接 clone 的源码树也能用，三种打法依次兜底，全自动不等人。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="$ROOT/engine/firefox"
PATCH_DIR="$ROOT/patches"

[ -d "$SRC/.git" ] || { echo "::error::engine/firefox 不是 git 仓库（先跑拉源码那一步）"; exit 1; }
[ -d "$PATCH_DIR" ] || { echo "::error::缺少 patches/"; exit 1; }

if [ -n "$(git -C "$SRC" status --porcelain)" ]; then
	echo "::error::源码树里有未提交的改动，先 reset 再打补丁"
	exit 1
fi

total=0
ok=0
failed=0

while IFS= read -r p; do
	[ -n "$p" ] || continue
	total=$((total + 1))
	rel="${p#"$PATCH_DIR"/}"

	if git -C "$SRC" apply --3way --whitespace=nowarn "$p" 2>/dev/null; then
		ok=$((ok + 1))
	elif git -C "$SRC" apply --whitespace=nowarn "$p" 2>/dev/null; then
		ok=$((ok + 1))
	elif (cd "$SRC" && patch -p1 --forward --silent --no-backup-if-mismatch <"$p") >/dev/null 2>&1; then
		ok=$((ok + 1))
	else
		failed=$((failed + 1))
		echo "::error::补丁打不上：$rel"
	fi
done < <(find "$PATCH_DIR" -name '*.patch' | sort)

echo "补丁：共 ${total} 个，成功 ${ok} 个，失败 ${failed} 个"

if [ "$failed" -ne 0 ]; then
	exit 1
fi
