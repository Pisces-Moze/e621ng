#!/usr/bin/env bash
# status.sh — 谁在改什么、有没有绕过发布通道的改动、产物现状
set -uo pipefail
LOCKDIR=/workspace/.locks
M=/workspace/e621ng-upstream-mirror
PUB=$M/public/p6-douyin
FE=$M/frontend/p6-douyin
U=/workspace/e621-p6-quality.XPTHID/upstream
PRISTINE=$M/.deploy/douyin-gitee-8cc6172
CHANGELOG=$(cd "$(dirname "$0")" && pwd)/CHANGELOG.md

patched_files() {
  ( cd "$FE/patched" && find . -type f | sed 's|^\./||' | sort )
}

echo "== 区域锁 =="
for area in p6 rails; do
  lock="$LOCKDIR/e621-$area.lock"
  if flock -n "$lock" true 2>/dev/null; then
    printf '  %-6s 空闲\n' "$area"
  else
    printf '  %-6s 占用中\n' "$area"
    sed 's/^/         /' "$LOCKDIR/e621-$area.owner" 2>/dev/null || echo "         (无 owner 记录)"
  fi
done

echo
echo "== 产物 =="
ls -l "$PUB" 2>/dev/null | sed 's/^/  /'
sha256sum "$PUB/feed.js" "$PUB/feed.css" 2>/dev/null | sed 's/^/  /'

echo
echo "== 主线性 vs 构建工作区（漂移）=="
if "$(dirname "$0")/release.sh" drift; then
  echo "  无漂移"
fi
if ! diff -rq "$FE/src/p6" "$U/src/p6" >/dev/null 2>&1; then
  echo "  提示：主线 src/p6 存在待下发修改；发布以主线为准"
fi

echo
echo "== 未登记的上游改动（绕过发布通道直接改的）=="
if [ -d "$PRISTINE" ]; then
  unreg=$(cd "$U/src" && find . -type f | sed 's|^\./||' | sort | while IFS= read -r rel; do
    case "$rel" in p6/*|*.bak.*) continue ;; esac
    if [ ! -f "$PRISTINE/src/$rel" ] || ! cmp -s "$PRISTINE/src/$rel" "$U/src/$rel"; then
      [ -f "$FE/patched/$rel" ] || echo "$rel"
    fi
  done)
  if [ -n "$unreg" ]; then
    echo "$unreg" | sed 's/^/  未登记 src\//'
  else
    echo "  无"
  fi
else
  echo "  (找不到 pristine 副本，跳过)"
fi

echo
echo "== 最近发布记录 =="
tail -10 "$CHANGELOG" 2>/dev/null | sed 's/^/  /' || echo "  (还没有记录)"
