# p6+ 变更集清单

生成时间：2026-12-06T13:16:56+08:00
构建产物：`public/p6-douyin/feed.js` / `feed.css`（由 `tools/release/release.sh p6` 发布）

## 前端（`frontend/p6-douyin/`）

```
patched/components/BaseFooter.vue
patched/components/Comment.vue
patched/components/slide/BaseVideo.vue
patched/components/slide/ItemDesc.vue
patched/components/slide/ItemToolbar.vue
patched/components/slide/SlideVerticalInfinite.vue
patched/components/UserPanel.vue
patched/pages/home/components/IndicatorHome.vue
patched/pages/home/index.vue
patched/pages/home/SearchPage.vue
patched/pages/home/slide/Slide0.vue
patched/pages/home/slide/Slide2.vue
patched/pages/home/slide/SlideList.vue
patched/pages/me/Me.vue
patched/pages/message/Message.vue
patched/pages/other/VideoDetail.vue
patched/pages/people/components/People.vue
patched/pages/people/FollowAndFans.vue
src/p6/api.ts
src/p6/App.vue
src/p6/avatar.ts
src/p6/comment.less
src/p6/engagement.ts
src/p6/follow.ts
src/p6/icons.json
src/p6/icons.ts
src/p6/inbox.ts
src/p6/love.ts
src/p6/main.ts
src/p6/nav.ts
src/p6/note-data.ts
src/p6/note-overlay.vue
src/p6/player.ts
src/p6/prefetch.ts
src/p6/quality.ts
src/p6/rails.ts
src/p6/resize-guard.ts
src/p6/share.ts
src/p6/watch-video.ts
```

## Rails

- `app/controllers/p6_controller.rb`
- `app/controllers/p6_inbox_controller.rb`
- `app/controllers/upstream_avatars_controller.rb`
- `app/controllers/recommendations_controller.rb`
- `app/services/p6_author.rb`
- `app/services/recommendation_profile.rb`
- `app/services/upstream_mirror/avatars.rb`
- `app/services/upstream_mirror/shadow_users.rb`
- `app/models/user.rb`
- `app/models/p6_video_view.rb`
- `app/logical/user_avatar_url_cache.rb`
- `app/views/p6/index.html.erb`
- `config/routes.rb`
- `spec/requests/p6_spec.rb`

## 关键约定

- 上游基线：`zyronon/douyin@8cc6172`；除 `patched/` 内文件外，其余上游文件必须逐字节一致
- 构建：`frontend/p6-douyin/build.sh <上游克隆>`（先删 src/p6 再拷贝，带 sentinel 防呆）
- 发布：`tools/release/release.sh p6`（取锁 → 下发 → 构建 → 原子替换 → 校验 → 记账）
- 缓存戳：`index.html.erb` 里 `?v=<mtime>`
