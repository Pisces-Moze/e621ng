# e621ng 中文镜像版

本项目基于 [e621ng](https://github.com/e621ng/e621ng)，提供中文界面、上游目录同步、本地媒体存档、个性化推荐、小说专区和 P6+ 信息流。

## 主要功能

| 模块 | 功能 |
| --- | --- |
| 作品与同步 | 在同一目录浏览本站作品和上游作品。按任务同步作品信息、标签、别名、百科、评论、论坛和其他参考资料。已缓存作品可保留本地存档。 |
| 媒体缓存 | 优先读取本地缓存，按配置获取上游缩略图、样本图和原文件。支持多磁盘挂载、优先级、保留空间、媒体复查和失败重试。 |
| 安全与权限 | 访客可浏览公开的安全内容。登录后可访问需认证的作品和功能，使用邀请码可申请关闭安全模式。管理员可撤销授权。 |
| 推荐 | 依据用户对作品的浏览、搜索、收藏及评分等信号排序。小说推荐使用独立标签和阅读进度。 |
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
4. 使用多块磁盘时，先将宿主机目录挂载到应用容器，再在后台设置写入优先级和预留容量。

默认 Compose 配置将上游媒体放入 `mirror_data` 卷。其他部署可通过 `UPSTREAM_MIRROR_STORAGE` 设置路径。备份时同时保存 PostgreSQL、本站上传文件、镜像缓存，以及用于恢复实例的私有配置。在服务器无法直连上游 API 时，可设置 `UPSTREAM_MIRROR_API_PROXY`。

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

