# 发布与并发编辑协议（DSH / Codex 共用）

这份目录是 p6+ 前端的**唯一发布通道**。目的只有一个：**两个 AI 同时改代码时，不会互相覆盖、不会把半成品推到线上。**

## 铁律

1. **改代码前先取锁**，改完再放。任何写操作（编辑、构建、部署、重启）都要在锁内。
2. **不要直接 `cp` 到 `public/p6-douyin/`**，也不要直接 `docker restart`。走 `release.sh`。
3. **主线性是唯一真相**：`/workspace/e621ng-upstream-mirror/frontend/p6-douyin/`。
   `/workspace/e621-p6-quality.XPTHID/upstream/` 只是**构建工作区**，可以随时被覆盖。
4. 拿不到锁就**等**，不要强改。锁里有持有者的 agent、pid、开始时间、正在做什么。
5. 发布失败不要手改线上文件救急，先 `status.sh` 看清楚状态。

## 谁在改

```bash
/workspace/e621ng-upstream-mirror/tools/release/status.sh
```

输出示例：

```
== 区域锁 ==
  p6     占用中
         agent=codex
         pid=48120
         since=2026-12-05T16:02:11+08:00
         note=改顶部 tab
  rails  空闲
```

看到 `占用中` 就别动那一区，等它释放。

## 改代码（任选一种）

**A. 用锁把一段命令包起来**（最自由，编辑/构建都行）：

```bash
tools/release/with-lock.sh p6 --note "改底栏" -- bash -lc '
  # 在这里改文件、跑构建、做任何事
  vim frontend/p6-douyin/src/p6/rails.ts
'
```

**B. 只想发布，不想管细节**：

```bash
tools/release/release.sh p6            # 立刻拿锁；拿不到就退出（exit 3），不会覆盖别人
tools/release/release.sh p6 --wait 600 # 最多等 10 分钟再拿
```

`release.sh p6` 做的事：取锁 → 检查主线性与构建工作区是否漂移 → vite 构建 → **原子替换**（先写 `.new` 再 `mv`，不会出现半个文件）→ 校验 sha256 与 HTTP → 记变更日志 → 放锁。

**C. 只改了 Rails 侧（rb / erb）**：

```bash
tools/release/release.sh rails   # 取锁 → docker restart → 等站点 200 → 记录
```

## 漂移检测

有人绕过 `release.sh` 直接改了构建工作区 `.../upstream/src/**`，`release.sh p6` 会**拒绝发布**并列出这些文件（exit 4）：

```
DRIFT src/p6/rails.ts
DRIFT src/components/slide/ItemDesc.vue
```

两条路：把改动收进 `frontend/p6-douyin/`（推荐），或者 `FORCE=1 release.sh p6` 以构建工作区为准、并把它写回主线性。

## 原子性

`feed.js` 有 6 MB。直接 `cp` 进 `public/` 的那一瞬间，正在访问的用户可能读到半个文件（白屏）。所以发布是：

```
install -m 0644 p6-dist/feed.js public/p6-douyin/.feed.js.new
mv -f public/p6-douyin/.feed.js.new public/p6-douyin/feed.js   # 同一文件系统，rename 原子
```

浏览器侧靠 `index.html.erb` 里的 `?v=<mtime>` 失效缓存——每次发布 mtime 变，URL 就变。

## 变更记录

每次成功发布追加到 `tools/release/CHANGELOG.md`：

```
## 2026-12-05T16:20:03+08:00 lead area=p6
- feed.js 6110460B sha256=fbbc93de… | feed.css 1049134B sha256=dce9478e…
- 主线性指纹 9f1c…
```

主线性指纹 = `frontend/p6-douyin` 全量 sha256 的摘要。**指纹变了就说明有人改过源码**，和产物能不能对上可以互相印证。

## exit code

| 码 | 含义 | 该怎么办 |
|---|---|---|
| 0 | 成功 | — |
| 3 | 锁被占用 | 等，或 `--wait` |
| 4 | 主线性漂移 | 收编改动，或 `FORCE=1` |
| 5 | 构建没产出 | 看 vite 报错 |
| 6 | 产物 sha256 不一致 | 磁盘/权限问题 |
| 7 | HTTP 不是 200 | 看 Rails 日志 |
| 8 | 重启后站点不可用 | `docker logs` |
| 9 | verify 不通过 | 重发一次 |

## 还需要补的一件事

主线仓库 `/workspace/e621ng-upstream-mirror` 目前 **git 里一个提交都没有**（所有文件都是 untracked），所以 `git diff` 看不到任何冲突痕迹，锁是唯一的并发防线。

建议打一个基线提交（`upstream-7e346da`），之后谁改了什么 `git status` 一目了然：

```bash
cd /workspace/e621ng-upstream-mirror
git add -A && git commit -m "baseline: e621ng 7e346da + p6+ 模块"
```

没做之前，至少先 `status.sh` 确认锁状态。

## 发布基线与正常主线编辑

漂移校验以 .deploy/release/p6-workspace.sha256 中记录的已核验构建区内容为准。
正常修改主线不会被当作漂移；构建区内的未登记修改、缺失文件和新增文件仍会拦截发布。
首次启用可运行 release.sh checkpoint：只有主线与构建区通过原有校验时才能建立基线。
发布下发主线后自动更新基线；release.sh drift 是只读校验，供 status.sh 使用。
不使用 FORCE 覆盖漂移。主线编辑和基线操作仍需持锁。
