# p6+ 短视频前端（p6-douyin）

本目录是 `/p6+` 页面所用前端源码的**唯一权威副本**，已并入主应用。
构建产物 `feed.js` / `feed.css` 部署在 `public/p6-douyin/`，由 `app/views/p6/index.html.erb` 加载。

## 基座

- 参考项目：[`zyronon/douyin`](https://github.com/zyronon/douyin)（GPL-3.0），基线提交 `8cc6172`
- 主线**不整包复制**参考项目，只保留「新增的 p6 层」和「对参考项目的少量改动」，其余按下面的步骤从上游还原。

## 目录

```
frontend/p6-douyin/
├── src/p6/                  # 新增：Rails 专用入口与数据层（上游没有，整目录都是我们的）
│   ├── main.ts              #   入口：原项目初始化 + hash 路由 + startRails()
│   ├── App.vue              #   薄壳：包住原 src/App.vue，挂曝光上报与错误兜底
│   ├── rails.ts             #   数据层：MockAdapter 接管上游 14 个假接口，转调 Rails
│   ├── quality.ts           #   画质设置（原画 / 预览），localStorage key `p6-quality`
│   ├── icons.ts, icons.json #   Iconify 图标本地化（原项目运行时请求 api.iconify.design，被 CSP 拦）
│   ├── api.ts               #   点赞 / 收藏 / 关注 / 浏览 的真实请求
│   └── comment.less
├── patched/                 # 覆盖到上游克隆里的改动文件（按上游路径摆放）
│   ├── components/slide/BaseVideo.vue              # 支持图片作品、webm source type
│   ├── components/slide/ItemDesc.vue               # desc 3 行折叠 + 展开
│   ├── components/slide/ItemToolbar.vue            # 保留原版模板/样式，script 接真实接口
│   ├── components/slide/SlideVerticalInfinite.vue  # 手势修复
│   └── pages/home/...                              # 顶栏 3 个 tab、横向只留 3 页、抽屉画质设置
├── build.sh                 # 一键构建并部署到 public/p6-douyin/
└── p6.vite.config.mjs       # 库模式构建配置（entry src/p6/main.ts，输出 feed.js/feed.css）
```

除此之外的所有文件（`src/pages`、`src/components`、`src/store`、`src/assets/less`、`src/router`……）都必须与上游基线**逐字节一致**——样式一律来自原项目，不允许自创。

## 重建

```bash
# 1) 取上游基线（只需一次）
git clone https://github.com/zyronon/douyin.git /tmp/douyin
cd /tmp/douyin && git checkout 8cc6172 && pnpm install

# 2) 套用 p6 层并构建、部署
/workspace/e621ng-upstream-mirror/frontend/p6-douyin/build.sh /tmp/douyin
```

`build.sh` 会把 `src/p6/`、`patched/`、`p6.vite.config.mjs` 复制进上游克隆，执行
`node_modules/.bin/vite build --config p6.vite.config.mjs`，然后把
`p6-dist/feed.js`、`p6-dist/feed.css` 拷到 `public/p6-douyin/`。

## 媒体预加载

全屏优先使用卡片实际播放的地址。进入时暂停卡片并沿用进度和静音状态，退出时将全屏端的播放状态交还给卡片。

当前图片加载成功或视频获得可播放数据后，按当前画质顺序预取后续 3 件作品和视频封面。
预取使用低优先级请求，将成功下载的媒体保存在当前页面的内存中；滑动时直接复用，避免受保护媒体的 `no-store` 导致重复下载。
切换作品、频道、画质或切到后台会取消过期请求。省流模式和 2G 网络不启动预取；单文件上限 24 MiB，总缓存上限 64 MiB / 32 个文件，超大文件仍按需加载。正在显示的媒体不参与缓存淘汰。

## 特宽图和特长图

宽高比超过 1.3 的横图初始按整张图适配视口，以黑色补齐空白。高宽比达到 2.5 且高度超出视口的纵向长图从当前画质资源的原生尺寸开始。两者均保留画质选项。缩放经过适屏宽度（长图）或适屏高度（宽图）时短暂吸附；松手后仅沿长边滑动，继续缩放即可解锁。多图作品查看这类图片时暂停自动切图，点击顶部进度段可手动切换。

## 后端契约

预加载只下载当前用户已经获得授权的信息流媒体，不调用 visit、评分、收藏或驻留上报接口。
BaseVideo 在真实媒体加载成功后发出 p6-media-ready，SlideVerticalInfinite 接收后才调用
src/p6/prefetch.ts，先预取后 3 件作品的首图或封面，再预取最近的一条小视频。翻页边缘会提前请求下一批信息流数据。
当前图未完成、后台页、省流及 2G 网络不启动预取；切换作品、频道、画质会取消过期窗口。
预取文件上限为图片 24 MiB、视频 8 MiB，内存总量上限为 64 MiB / 32 个文件。后台标签页暂停播放，回到标签页可以点播放继续。同源 p6+ 页面之间由最近开始播放的页面接管。

Rails 侧见 `app/controllers/p6_controller.rb`：

| 端点 | 用途 |
|---|---|
| `GET /p6-feed?channel=recommended\|hot\|latest&refresh=1&view=douyin` | 信息流（`douyin_item` 结构） |
| `GET /p6-feed/:id/comments` | 评论面板 |
| `GET /p6-feed/profiles/:id?tab=works\|liked\|saved\|history` | 个人页作品、喜欢、收藏与近期观看记录 |
| `POST /p6-feed/:id/visit` | 曝光上报 |
| PUT /p6/u/:id/follow | 关注与取消关注使用主站作者订阅 |
| GET /p6-feed/profiles/:id/connections | 本站关注或粉丝，可续页 |
| GET /p6-feed/profiles/:id/recommendations | 按共同词条推荐作者 |
| GET /p6-feed/:id/state | 当前用户的主站关注、点赞和收藏状态，作品卡片显示时刷新 |
| POST /comments/:id/votes.json | 评论点赞、点踩，返回 score 和 our_score |
| `POST /posts/:id/votes.json`、`DELETE /posts/:id/votes.json`、`POST /favorites.json`、`DELETE /favorites/:id.json` | 点赞 / 收藏 |

`douyin_item` 输出的是抖音原始结构（`aweme_id`、`author.avatar_168x168.url_list`、
`video.play_addr.url_list`、`statistics.*`、`quality.{sample,original}` 等），
`src/p6/rails.ts` 负责把它转成上游组件读取的形状；改动字段时两边要一起看。

## 私信、搜索和视频观看

- /p6/inbox 与 /p6/inbox/count 读取主站私信及未读计数，详情仅向私信副本所有者开放。已读与主站同步，写信和回复沿用主站发送流程。
- /p6/search.json 接收 q 和页码，保留主站的标签、排除词条和排序语法，返回可在 p6+ 打开的作品卡。
- /p6-feed/:id/watch 只接收带签名的当前用户视频播放数据，同一用户、作品和日期保留最长有效播放。
- 短播、有效播放及长播定义来自 [KuaiRand](https://github.com/chongminggao/KuaiRand)。P6+ 根据本站实际播放、点赞和收藏调整分数，继续使用现有候选检索和多样性重排。

## 已知限制

- **头像**：公开账号头像按上游用户与作品来源缓存，经本站登录和内容限制检查。确认没有头像时显示昵称首字。仍在查找或下载头像时保留头像位置并重试。
- **webm 播放**：部分上游 webm 经媒体代理重定向到 `static1.e926.net`，被
  `Cross-Origin-Resource-Policy` 拦掉，只能显示封面。修复需要改 e621 的媒体代理/CORP 配置。
- **分享数**：e621 没有对应数据，`statistics.share_count` 恒为 0。
- **构建产物**：`inlineDynamicImports: true` 把所有 chunk 内联成单个 `feed.js`（约 6 MB），
  以便只部署两个文件；若要代码分割，需要同时部署 chunk 目录。


## 译注与作品引用后端契约

GET /p6-feed/:id/annotations 返回本地译注/引用框、作品 ID、MD5、原图坐标、格式化正文和同步状态。
普通作品页与 p6+ 共用本地 Note 记录。每张 images[] 携带 post_id、md5、annotations_url 和独立 quality.{sample,original}。
图注接口使用本地内部作品 ID，图片展示与链接仍使用目录编号；浏览器核验响应作品 ID 和 MD5 后才显示图注。
引用正文由本站 DText 渲染，链接保留当前访问域名。图框按照原图坐标映射到实际绘制区域，适配 contain 留白及长图滚动。
展开译注时暂停多图自动切换；关闭后继续。切换作品/子图时取消旧请求，避免迟到响应串图。
逐作品刷新沿用管理员 notes 流的批量、周期和重试设置，校验上游编号、MD5、上传时间及 note ID 归属。
已持久化图注离线可读；后台同步失败记录原因并延迟重试，不阻塞作品浏览。
