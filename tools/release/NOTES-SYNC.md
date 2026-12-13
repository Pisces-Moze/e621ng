# 全局图注与作品引用同步

翻译框、注释框和作品引用框都是 upstream notes，不按作品编号分支。
- notes 流每轮读取最新编号；另以冻结的 updated_at 时间窗口和编号游标抓取旧图注修改，窗口翻完才推进时间水位，不受数字页数上限影响。\n- 同步失效/删除图注的 is_active=false、零尺寸记录，避免旧译注残留。\n- 图注唯一身份为 (upstream_id, post_id)。上游替换媒体时为当前版本保存独立图注，归档文件保留原坐标/正文，不把新图注写进旧文件。\n- 历史导入允许两分钟以内的 note/post 时钟偏差；作品自身的上传时间与 MD5 仍单独校验，跨度更大的旧作品图注拒绝关联。
- 编号游标持续补齐历史；完成后按管理员 notes_rescan 天数重新扫描（缺省一天，0 为停止周期复扫）。
- 待投影记录采用正向游标循环；没有对应本地作品的记录继续保留，作品入库后可再次投影。
- 无效身份/坐标记录不标记已同步，游标继续处理后续记录，避免一条坏数据堵塞全队列。
- 全局校验 note/post 编号、记录原始时间、文件 MD5 与本地文件一致性、图框坐标及 note ID 既有归属。
- 按作品任务会再次请求上游作品，核验 MD5 和上传时间，再更新图注；失败原因和 retry_at 留在 annotations 状态中，Sidekiq 保留重试。
- 历史显示标记独立扫描，无需访问作品页。SKIP LOCKED 避免与目录同步争抢作品锁。
- 已缓存作品的图注保留在本地 Note 中；上游不通不清空本地数据。

管理面板“图注”的每批条数、间隔、复扫周期继续生效。sync_progress.notes 中
cursor/backfill_complete 是上游历史进度；projection_cursor、marker_cursor、audit_cursor
分别是本地投影、标记修复和逐作品校验的循环进度。每个 cycle_at 为上一完整扫描完成时间。
这些游标覆盖整库，示例作品仅用于验收，不是实现范围。

本次清理仅删除用户明确批准的 /workspace/e621ng-docker/data。
操作前确认真实路径、旧 rootless 服务 inactive/disabled、当前 daemon 路径及所有容器挂载。
/workspace/e621ng-system-docker-volumes 和其他项目未删除。
