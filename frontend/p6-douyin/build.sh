#!/usr/bin/env bash
# 把 p6 层套用到 zyronon/douyin 克隆上，构建并部署到 public/p6-douyin/
# 用法: ./build.sh /tmp/douyin
set -euo pipefail

REF=${1:?用法: ./build.sh <zyronon/douyin 克隆路径>}
HERE=$(cd "$(dirname "$0")" && pwd)
PUB=$(cd "$HERE/../../public/p6-douyin" && pwd)

[ -d "$REF/node_modules" ] || { echo "错误: $REF 下没有 node_modules，先 pnpm install"; exit 1; }

echo "==> 套用 p6 层到 $REF"
# 必须先删目录再拷内容：cp -a src/p6 dest/src/p6 在目标已存在时会嵌套成 src/p6/p6，
# 导致构建悄悄用上旧源码（历史上踩过一次）。
rm -rf "$REF/src/p6"
mkdir -p "$REF/src/p6"
cp -a "$HERE/src/p6/." "$REF/src/p6/"
cp -a "$HERE/patched/components/." "$REF/src/components/"
cp -a "$HERE/patched/pages/." "$REF/src/pages/"
cp -a "$HERE/p6.vite.config.mjs" "$REF/p6.vite.config.mjs"

# 防呆：关键源文件必须到位，否则中止，避免用旧代码构建
for sentinel in "$REF/src/p6/main.ts" "$REF/src/p6/rails.ts" "$REF/src/p6/share.ts"; do
  [ -f "$sentinel" ] || { echo "错误: 套用后缺少 $sentinel"; exit 2; }
done
[ ! -d "$REF/src/p6/p6" ] || { echo "错误: 出现嵌套目录 src/p6/p6"; exit 2; }

echo "==> 构建"
cd "$REF"
node_modules/.bin/vite build --config p6.vite.config.mjs

echo "==> 部署到 $PUB（原子替换）"
install -m 0644 "$REF/p6-dist/feed.js"  "$PUB/.feed.js.new"
install -m 0644 "$REF/p6-dist/feed.css" "$PUB/.feed.css.new"
mv -f "$PUB/.feed.js.new"  "$PUB/feed.js"
mv -f "$PUB/.feed.css.new" "$PUB/feed.css"
ls -l "$PUB/feed.js" "$PUB/feed.css"
sha256sum "$REF/p6-dist/feed.js" "$PUB/feed.js"
sha256sum "$REF/p6-dist/feed.css" "$PUB/feed.css"
