#!/usr/bin/env bash
# release.sh <p6|rails|verify> [--wait 秒]
# 统一发布入口：取区域锁 → 校验 → 构建 → 原子替换 → 验证 → 写变更记录
set -euo pipefail

SELF_DIR=$(cd "$(dirname "$0")" && pwd)
M=/workspace/e621ng-upstream-mirror
U=/workspace/e621-p6-quality.XPTHID/upstream
FE=$M/frontend/p6-douyin
PUB=$M/public/p6-douyin
CHANGELOG=$SELF_DIR/CHANGELOG.md
BASELINE=$M/.deploy/release/p6-workspace.sha256
CONTAINER=e621ng-upstream-mirror-e621-1
SITE=http://127.0.0.1:3021

AREA=${1:?用法: release.sh <p6|rails|verify> [--wait 秒]}
shift || true
WAITARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --wait) WAITARGS=(--wait "$2"); shift 2 ;;
    *) shift ;;
  esac
done

log() { printf '%s\n' "$*"; }

fingerprint_mainline() {
  find "$FE" -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum | cut -d' ' -f1
}

# 补丁清单从 patched/ 目录递归推导，新增补丁文件自动纳入
patched_files() {
  ( cd "$FE/patched" && find . -type f | sed 's|^\./||' | sort )
}

# 只把「工作区有、主线性没有/不一样」视为漂移（危险方向）
# 主线性多出来的文件不算漂移，发布时会下发到工作区
legacy_drift_report() {
  local drift=0 rel
  while IFS= read -r rel; do
    case "$rel" in *.bak.*) continue ;; esac
    if [ ! -f "$FE/src/p6/$rel" ] || ! cmp -s "$FE/src/p6/$rel" "$U/src/p6/$rel"; then
      echo "  DRIFT src/p6/$rel" >&2
      drift=1
    fi
  done < <( cd "$U/src/p6" 2>/dev/null && find . -type f | sed 's|^\./||' | sort )
  while IFS= read -r rel; do
    if [ ! -f "$FE/patched/$rel" ] || ! cmp -s "$FE/patched/$rel" "$U/src/$rel"; then
      echo "  DRIFT src/$rel" >&2
      drift=1
    fi
  done < <(patched_files)
  return $drift
}


# Mainline edits are expected; unregistered workspace edits are not.
workspace_files() {
  (cd "$U" && find src/p6 -type f ! -name '*.bak.*')
  patched_files | sed 's|^|src/|'
}

record_workspace() {
  mkdir -p "$(dirname "$BASELINE")"
  while IFS= read -r rel; do
    (cd "$U" && sha256sum "$rel")
  done < <(workspace_files | sort -u) > "$BASELINE.new"
  mv -f "$BASELINE.new" "$BASELINE"
}

drift_report() {
  [ -s "$BASELINE" ] || { legacy_drift_report; return $?; }
  local hash rel actual drift=0
  declare -A expected=()
  while read -r hash rel; do
    expected["$rel"]=$hash
    actual=$(sha256sum "$U/$rel" 2>/dev/null | cut -d' ' -f1 || true)
    if [ "$actual" != "$hash" ]; then
      echo "  DRIFT $rel" >&2
      drift=1
    fi
  done < "$BASELINE"
  local pristine_root="$M/.deploy/douyin-gitee-8cc6172"
  while IFS= read -r rel; do
    if [[ ! -v expected["$rel"] ]]; then
      # 新增登记的 patched 文件：若工作区里仍是上游原版（或根本还没有这个文件），
      # 说明只是"还没下发"，apply_mainline 会覆盖它 —— 不算漂移。
      if [ ! -f "$U/$rel" ] || { [ -f "$pristine_root/$rel" ] && cmp -s "$pristine_root/$rel" "$U/$rel"; }; then
        continue
      fi
      echo "  DRIFT $rel (unregistered workspace file)" >&2
      drift=1
    fi
  done < <(workspace_files | sort -u)
  return $drift
}

# 主线性 → 构建工作区（单向下发，主线性是唯一真相）
apply_mainline() {
  local rel
  mkdir -p "$U/src/p6"
  cp -a "$FE/src/p6/." "$U/src/p6/"
  while IFS= read -r rel; do
    mkdir -p "$U/src/$(dirname "$rel")"
    cp -a "$FE/patched/$rel" "$U/src/$rel"
  done < <(patched_files)
}

deploy_p6() {
  local before after
  before=$(fingerprint_mainline)
  log "==> 主线性指纹 $before"

  if ! drift_report; then
    log "❌ 构建工作区与主线性不一致（上面列出的文件被绕过 release.sh 直接改过）"
    log "   先把改动收进 frontend/p6-douyin/，或用 AGENT=... $0 p6 --force"
    [ "${FORCE:-0}" = "1" ] || exit 4
    log "   --force：先以构建工作区为准写回主线性"
    "$SELF_DIR/absorb.sh" || true
  fi

  log "==> 主线性下发到构建工作区"
  apply_mainline
  record_workspace

  log "==> 构建"
  cd "$U"
  node_modules/.bin/vite build --config p6.vite.config.mjs 2>&1 | tail -5

  [ -s "$U/p6-dist/feed.js" ] || { log "❌ 构建没有产出 feed.js"; exit 5; }

  log "==> 原子替换到 $PUB"
  install -m 0644 "$PUB/feed.js" "$PUB/.feed.js.orig" 2>/dev/null || true
  install -m 0644 "$PUB/feed.css" "$PUB/.feed.css.orig" 2>/dev/null || true
  install -m 0644 "$U/p6-dist/feed.js" "$PUB/.feed.js.new"
  install -m 0644 "$U/p6-dist/feed.css" "$PUB/.feed.css.new"
  mv -f "$PUB/.feed.js.new" "$PUB/feed.js"
  mv -f "$PUB/.feed.css.new" "$PUB/feed.css"

  log "==> 校验 sha256"
  local a b c d
  a=$(sha256sum "$U/p6-dist/feed.js" | cut -d' ' -f1)
  b=$(sha256sum "$PUB/feed.js" | cut -d' ' -f1)
  c=$(sha256sum "$U/p6-dist/feed.css" | cut -d' ' -f1)
  d=$(sha256sum "$PUB/feed.css" | cut -d' ' -f1)
  [ "$a" = "$b" ] || { log "❌ feed.js 不一致"; exit 6; }
  [ "$c" = "$d" ] || { log "❌ feed.css 不一致"; exit 6; }

  log "==> 校验 HTTP"
  check_p6_http feed.js
  check_p6_http feed.css

  after=$(fingerprint_mainline)
  if [ "$before" != "$after" ]; then
    log "⚠️  构建期间主线性源码被改动过，本次发布的产物可能不一致"
  fi

  append_record "p6" "feed.js $(stat -c%s "$PUB/feed.js")B sha256=$a | feed.css $(stat -c%s "$PUB/feed.css")B sha256=$c"

  log "✅ p6 发布完成"
  log "   feed.js  $(stat -c%s "$PUB/feed.js") B  $a"
  log "   feed.css $(stat -c%s "$PUB/feed.css") B  $c"
}

deploy_rails() {
  log "==> 重启 $CONTAINER"
  docker restart "$CONTAINER" >/dev/null
  for i in $(seq 1 60); do
    sleep 2
    code=$(curl -s -o /dev/null -w '%{http_code}' "$SITE/health" || true)
    [ "$code" = "200" ] && break
  done
  [ "$code" = "200" ] || { log "❌ 重启后站点仍不可用（$code）"; exit 8; }
  if [ "${RELEASE_SIDEKIQ:-0}" = 1 ]; then
    local worker=e621ng-upstream-mirror-sidekiq
    log "==> 重载后台任务 $worker"
    docker restart --time 45 "$worker" >/dev/null
    sleep 5
    [ "$(docker inspect -f '{{.State.Running}}' "$worker")" = true ] || exit 8
  fi
  append_record "rails" "container restart ok, sidekiq=${RELEASE_SIDEKIQ:-0}"
  log "✅ rails 重启完成"
}

check_p6_http() {
  local file=$1 code applied mounted
  code=$(curl -s -o /dev/null -w '%{http_code}' "$SITE/p6-douyin/$file")
  if [ "$code" = "200" ]; then
    log "OK   $file HTTP 200"
  elif [ "$code" = "403" ]; then
    applied=$(sha256sum "$PUB/$file" | cut -d' ' -f1)
    mounted=$(docker exec e621ng-upstream-mirror-nginx-1 sha256sum "/app/public/p6-douyin/$file" | cut -d' ' -f1)
    [ "$applied" = "$mounted" ] || { log "❌ $file does not match nginx mount"; return 7; }
    log "OK   $file HTTP 403 for guests; verified in nginx mount"
  else
    log "❌ $file HTTP $code"
    return 7
  fi
}

verify_all() {
  local ok=1
  for f in feed.js feed.css; do
    p=$(sha256sum "$PUB/$f" | cut -d' ' -f1)
    u=$(sha256sum "$U/p6-dist/$f" 2>/dev/null | cut -d' ' -f1 || true)
    [ "$p" = "$u" ] && log "OK   $f 与 p6-dist 一致" || { log "DIFF $f"; ok=0; }
  done
  for f in feed.js feed.css overrides.css; do
    check_p6_http "$f" || ok=0
  done
  [ $ok = 1 ] || exit 9
}

append_record() {
  local area=$1 detail=$2
  {
    echo "## $(date -Is) ${AGENT:-unknown} area=$area"
    echo "- $detail"
    echo "- 主线性指纹 $(fingerprint_mainline)"
  } >> "$CHANGELOG"
  echo >> "$CHANGELOG"
}

case "$AREA" in
  p6)     exec "$SELF_DIR/with-lock.sh" p6 "${WAITARGS[@]}" --note "release p6" -- "$SELF_DIR/release.sh" __p6 ;;
  rails)  exec "$SELF_DIR/with-lock.sh" rails "${WAITARGS[@]}" --note "release rails" -- "$SELF_DIR/release.sh" __rails ;;
  checkpoint) exec "$SELF_DIR/with-lock.sh" p6 --note "verify workspace baseline" -- "$SELF_DIR/release.sh" __checkpoint ;;
  __checkpoint) drift_report && record_workspace ;;
  drift) drift_report ;;
  verify) verify_all ;;
  __p6)   deploy_p6 ;;
  __rails) deploy_rails ;;
  *) echo "未知区域: $AREA" >&2; exit 2 ;;
esac
