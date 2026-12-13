#!/usr/bin/env bash
# absorb.sh — 把构建工作区里所有与上游不同的文件收编进主线性 patched/
set -euo pipefail

M=/workspace/e621ng-upstream-mirror
FE=$M/frontend/p6-douyin
U=/workspace/e621-p6-quality.XPTHID/upstream
P=$M/.deploy/douyin-gitee-8cc6172

[ -d "$P" ] || { echo "找不到 pristine 副本 $P" >&2; exit 10; }

echo "== 收编 src/p6 =="
mkdir -p "$FE/src/p6"
cp -a "$U/src/p6/." "$FE/src/p6/"
echo "  ok"

echo "== 清理构建工作区里的 .bak =="
find "$U/src" -name '*.bak.*' -delete 2>/dev/null || true

echo "== 收编被改过的上游文件 =="
cd "$U/src"
n=0
while IFS= read -r rel; do
  case "$rel" in p6/*) continue ;; esac
  if [ ! -f "$P/src/$rel" ] || ! cmp -s "$P/src/$rel" "$U/src/$rel"; then
    mkdir -p "$FE/patched/$(dirname "$rel")"
    cp -a "$U/src/$rel" "$FE/patched/$rel"
    echo "  + src/$rel"
    n=$((n + 1))
  fi
done < <(find . -type f | sed 's|^\./||' | sort)
[ $n = 0 ] && echo "  (无)"

echo
echo "== 当前补丁清单 =="
( cd "$FE/patched" && find . -type f | sed 's|^\./||' | sort | sed 's/^/  /' )
