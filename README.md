# e621ng 中文镜像版

本项目基于 [e621ng](https://github.com/e621ng/e621ng)，提供中文界面、上游目录同步、本地媒体存档、个性化推荐、小说专区和 P6+ 信息流。

## 主要功能

| 模块 | 功能 |
| --- | --- |
| 作品与同步 | 在同一目录浏览本站作品和上游作品。按任务同步作品信息、标签、别名、百科、评论、论坛和其他参考资料。已缓存作品可保留本地存档。 |
| 媒体缓存 | 优先读取本地缓存，按配置获取上游缩略图、样本图和原文件。支持多磁盘挂载、私有对象存储、动态分配、保留空间、媒体复查和失败重试。 |
| 安全与权限 | 访客可浏览公开的安全内容。登录后可访问需认证的作品和功能，使用邀请码可申请关闭安全模式。管理员可撤销授权。 |
| 推荐 | 图片、视频和 P6+ 共享近期展示记录，使用浏览、搜索、收藏及评分等信号排序。小说推荐使用独立标签和阅读进度。 |
| 小说 | 支持章节管理、草稿自动保存、封面、简介、分级、标签、评论、投票、收藏、排行和人工审核。 |
| P6+ | 登录后可打开短视频式信息流，浏览推荐、热门和最新作品。支持画质切换、媒体预加载、全屏视频和图片缩放。 |
| 管理后台 | 查看同步队列、错误、磁盘与缓存用量，配置同步策略，管理邀请码、公告与小说审核。 |

## 本地启动

准备 Git、Docker 和 Docker Compose。使用支持宿主机架构的镜像。在 Windows 上可在 WSL 中运行下列命令。

```bash
git clone https://github.com/Pisces-Moze/e621ng.git
cd e621ng
cp .env.sample .env
docker compose run --rm e621 /app/bin/setup
docker compose up -d
```

完成后打开 [本地站点](http://localhost:3000)。端口可用 `EXPOSED_SERVER_PORT` 调整。已有数据库升级时，先备份，再运行迁移。`bin/setup` 会加载数据库结构，适用于新建开发实例。

```bash
docker compose run --rm e621 bin/rails db:migrate
docker compose up -d
```

需要演示内容时，可在开发环境运行 `docker compose exec e621 bin/populate`。导入上游数据前请阅读[数据生成与导入说明](db/populate/README.md)。

## 上游同步与缓存

1. 在本机的 `.env` 中设置 `UPSTREAM_MIRROR_USER_AGENT`，填入站点标识和联系信息。
2. 确认 Rails 和 Sidekiq 均在运行，并为两者配置相同的缓存持久目录。
3. 使用管理员账号访问 `/staff/upstream_mirror_settings`，配置要启用的同步任务、频率、批量大小、媒体复查与重试。需要认证的上游资料可在后台配置上游账号。
4. 使用多块磁盘时，先将宿主机目录挂载到应用容器，再在后台设置读写模式和预留容量。旧配置中的优先级自动忽略。

默认 Compose 配置将上游媒体放入 `mirror_data` 卷。其他部署可通过 `UPSTREAM_MIRROR_STORAGE` 设置路径。备份时同时保存 PostgreSQL、本站上传文件、镜像缓存，以及用于恢复实例的私有配置。在服务器无法直连上游 API 时，可设置 `UPSTREAM_MIRROR_API_PROXY`。

### 自动存储分配

在管理后台的「上游同步」中设置缓存盘，每行填写 `保留 GiB | 写入或只读 | 容器绝对路径`。同一文件系统的多个目录共用一份空间预算，取最大的保留量。按可用比例和剩余字节数的平方根加权，逐次选择写入位置。缩略图、头像和样图更倾向于本地磁盘。只读目录仍可读取，已移除的目录会按只读保留。

- 「对象存储」支持一个兼容 S3 的私有桶。填写 HTTPS 服务端点、区域、桶名、访问密钥和本站配额。自建端点需在 Web 和后台进程中设置 `MIRROR_S3_HOSTS`，多个 `主机:端口` 用逗号分隔。请使用独立的桶并关闭公开访问，仅授予 `e621-mirror/v1/*` 的读写权限。保存时会写入校验对象，核对大小及 ETag，再分段读回。
- 腾讯云 COS 自动使用虚拟主机寻址。以广州为例，端点填 `https://cos.ap-guangzhou.myqcloud.com`，存储桶填带 APPID 的完整名称（如 `p621-1251234567`），区域填 `auto` 或 `ap-guangzhou`。也可以粘贴同一桶的默认域名（含 HTTPS 前缀）。访问密钥 ID 和私密密钥分别填写同一对 SecretId 和 SecretKey。子账号需有该前缀下的 PutObject、HeadObject 和 GetObject 权限。其他服务默认沿用路径寻址。
- 密钥加密保存在数据库中，备份时保留应用密钥。暂停写入后仍能读取已存对象。配额统计仅包含本站登记的对象，不含桶内其他内容、版本或服务商计费开销。勿为该前缀设置自动删除策略。
- COS 小文件在应用进程内按桶、对象路径、版本及大小缓存，单件上限 4 MiB，每进程总上限 32 MiB，最长 10 分钟。分段请求可直接读取已缓存的完整文件。首次转存旧原件的回读校验始终直连远端。
- 启用对象存储后，后台缓存或转存原件时直接用已校验的文件生成 850px 的 JPEG 和 WebP 样图，上传到同一存储桶。跳过小图、动画与视频。样图失败单独重试，原件保留。样图缺失时仍可在访问时生成。临时区须留出 2 GiB。
- 管理面板的「850px 样图补齐」默认每分钟为两件已缓存的公开作品补齐样图，扫描完成后每天复查一次。只读本地或对象存储中已有的原件，单件最大 128 MiB。批量设为 0 可暂停历史补齐，不影响新原件生成。
- 云端写入失败时暂停两分钟，允许时用原下载文件回退至本地。对象转存和生成样图使用共享默认目录作为临时区，临时写入至少留出 2 GiB，持久缓存遵守各盘保留值。视频分段读取通过本站原有访问检查。
- 可选的旧原件转存默认关闭。启用后每五分钟检查一次，可用空间低于保留量加 2 GiB 时，分批处理已缓存七天的公开目录原件，每轮最多四件，单件不超过 128 MiB。确认上游身份、文件大小及校验值，并从桶完整读回比对后才释放本地副本。这个过程会产生对象存储请求和流量，不能替代备份。

### 图片和视频推荐

推荐系统从 [X 开源的 Home Mixer](https://github.com/xai-org/x-algorithm/tree/aaa167b3de8a674587c53545a43c90eaad360010/home-mixer/scorers) 移植了加权打分和作者多样性衰减逻辑，并适配了[已浏览及已下发过滤](https://github.com/xai-org/x-algorithm/tree/303c941ad2758d42e51c1224782d25782e9dcdb6/home-mixer/filters)。改写为 Ruby，使用站内画像和行为信号代替 Phoenix 的预测概率，许可见 [Apache 2.0](LICENSE.x-algorithm)。

右下角刷新会重新取候选并做多样性排序。优先避开近 14 天看过的作品及近 48 小时返回过的最多 1200 个编号，同系列按父作品去重。若有其他候选，最高权重标签每 5 个位置最多占 2 个。候选耗尽时允许回补。仅下发不会增加兴趣分，普通翻页和返回仍使用冻结的列表。手动指定排序时保留指定顺序。

### 数据库自动维护

后台每小时读取一次 PostgreSQL 统计，繁忙或已有维护任务时跳过。按变更量选取至多一张表执行统计更新或普通空间回收，设有锁等待和运行超时。表内空间可重复使用，磁盘文件不一定缩小。管理页可查看最近一轮结果或关闭额外维护。原有自动清理继续运行。

## 部署与迁移

- 使用与宿主机匹配的原生容器镜像。`Dockerfile.deploy` 包含迁移后所用的镜像构建定义。选择构建目标时，应同时配置应用启动命令及 Sidekiq 进程。
- 可参考 [Compose 部署覆盖示例](docker-compose.deploy.example.yml) 配置站点域名、密钥和反向代理。示例沿用现有 Compose 实例的应用运行方式。已有实例迁移时，应保留原密钥和数据卷设置。
- 恢复数据库时，先确认 PostgreSQL 的主版本与备份方式兼容。恢复文件后核对权限、持久卷和应用挂载，再运行数据库迁移。
- 迁移完成后核对登录、作品与小说访问、后台同步和媒体读取。上游资源较多时，为 PostgreSQL、OpenSearch 和缓存目录预留足够空间。

## P6+ 前端

源码位于 [frontend/p6-douyin](frontend/p6-douyin/README.md)，构建清单固定了上游基线。已构建的静态资源位于 `public/p6-douyin/`，可随 Rails 应用运行。修改前端后按[构建说明](frontend/p6-douyin/README.md#重建)重新生成静态资源。采用现有区域锁部署的实例按[发布流程](tools/release/README.md)操作。

## 开发与贡献

项目提供 [开发容器配置](.devcontainer)。更新 Ruby 或前端依赖后可执行 `docker compose build`。开发环境的 PostgreSQL 默认映射到本机的 `34517` 端口。

首次运行并行测试或数据库结构变更后，先初始化测试库。

```bash
docker compose run --rm --entrypoint bin/rake rspec parallel:create
docker compose run --rm --entrypoint bin/rake rspec parallel:load_schema
docker compose run --rm --entrypoint bin/rake rspec parallel:seed
docker compose run --rm rspec
docker compose run --rm vitest
docker compose run --rm rubocop
docker compose run --rm eslint
```

可用 `PARALLEL_TEST_PROCESSORS` 调整测试并发数。提交改动时请在标题写明模块，说明改动目标、关联问题和验证情况。大改动可拆分为能独立审阅的提交。

## 许可

主应用遵循[仓库许可证](LICENSE)。P6+ 前端基于 [zyronon/douyin](https://github.com/zyronon/douyin)，其[许可证](frontend/p6-douyin/LICENSE)和对应源码获取方式见[P6+ 前端说明](frontend/p6-douyin/README.md)。

