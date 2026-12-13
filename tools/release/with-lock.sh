#!/usr/bin/env bash
# with-lock.sh <area> [--wait 秒] [--note 说明] -- <命令...>
# 在持有区域锁的情况下执行命令；锁被他人持有时默认立刻失败（exit 3）。
set -euo pipefail

LOCKDIR=/workspace/.locks
mkdir -p "$LOCKDIR"

AREA=${1:?用法: with-lock.sh <area> [--wait 秒] [--note 说明] -- <命令...>}
shift

WAIT=0
NOTE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --wait) WAIT=$2; shift 2 ;;
    --note) NOTE=$2; shift 2 ;;
    --) shift; break ;;
    *) break ;;
  esac
done

[ $# -gt 0 ] || { echo "缺少要执行的命令" >&2; exit 2; }

LOCK="$LOCKDIR/e621-$AREA.lock"
OWNER="$LOCKDIR/e621-$AREA.owner"

exec 9>"$LOCK"
if [ "$WAIT" -gt 0 ]; then
  if ! flock -w "$WAIT" 9; then
    echo "❌ 等待 ${WAIT}s 后仍未拿到 $AREA 的锁" >&2
    cat "$OWNER" 2>/dev/null >&2 || true
    exit 3
  fi
else
  if ! flock -n 9; then
    echo "❌ area=$AREA 正被占用，本次放弃（不覆盖他人改动）" >&2
    echo "---- 当前持有者 ----" >&2
    cat "$OWNER" 2>/dev/null >&2 || echo "(无 owner 记录)" >&2
    echo "---- 稍后重试: $0 $AREA --wait 600 -- <命令> ----" >&2
    exit 3
  fi
fi

cat > "$OWNER" <<EOF
agent=${AGENT:-unknown}
user=$(whoami)
host=$(hostname)
pid=$$
area=$AREA
since=$(date -Is)
note=$NOTE
cmd=$*
EOF

cleanup() { rm -f "$OWNER"; }
trap cleanup EXIT INT TERM

"$@"
