<template>
  <div class="p6-shell">
    <OriginalApp />
    <section v-if="profileUrl" class="p6-profile" aria-label="个人主页">
      <header>
        <button @click="closeProfile">‹ 返回</button>
        <a v-if="profile" :href="profile.site">本站资料</a>
      </header>
      <div v-if="profile" class="p6-profile-head">
        <img v-if="profileAvatar" class="p6-avatar" :src="profileAvatar" alt=""
          @load="onAvatarLoad" @error="onAvatarError" style="object-fit:cover" />
        <h1>{{ profile.name }}</h1>
        <p v-if="profile.about">{{ profile.about }}</p>
      </div>
      <nav aria-label="个人主页分类">
        <button :aria-pressed="profileTab === 'works'" @click="selectProfileTab('works')">作品</button>
        <button v-if="profile?.own" :aria-pressed="profileTab === 'saved'" @click="selectProfileTab('saved')">收藏</button>
      </nav>
      <div class="p6-profile-grid">
        <a v-for="work in profileItems" :key="work.id" :href="work.url" :aria-label="'查看作品 ' + work.id">
          <img :src="work.image" alt="" loading="lazy" /><span v-if="work.video" aria-label="视频">▶</span>
        </a>
      </div>
      <p v-if="profileBusy" class="p6-profile-status">加载中…</p>
      <p v-else-if="profile && !profileItems.length" class="p6-profile-status">{{ profileTab === 'saved' ? '暂无收藏' : '暂无可见作品' }}</p>
      <button v-if="profileNext && !profileBusy" class="p6-profile-status" @click="loadProfile(profileNext, true)">查看更多</button>
    </section>
    <div v-if="shareLink" class="p6-share-backdrop" @click.self="closeShare">
      <div class="p6-share">
        <header><h2>转发作品</h2><button @click="closeShare">关闭</button></header>
        <div>
          <input :value="shareLink" readonly aria-label="作品链接" />
          <button @click="copyShare">复制链接</button>
          <button v-if="canShare" @click="nativeShare">系统分享</button>
        </div>
      </div>
    </div>
    <div
      v-show="fullscreen.open"
      class="p6-fullscreen-page"
      :data-p6-fullscreen-page="fullscreen.open ? '' : undefined"
    >
      <video
        ref="fullscreenVideo"
        class="p6-fullscreen-video"
        :poster="fullscreen.poster"
        controls
        playsinline
        preload="none"
        loop
        @loadedmetadata="seekFullscreen"
        @playing="fullscreen.action = ''"
        @error="retryFullscreenSource"
      ></video>
      <button v-if="fullscreen.action" type="button" class="p6-fullscreen-action" @click.stop="retryFullscreenPlayback">
        {{ fullscreen.action }}
      </button>
      <button type="button" class="p6-fullscreen-close" @click.stop="closeFullscreen">
        返回
      </button>
    </div>
    <p v-if="message" class="p6-toast" role="status">{{ message }}</p>
  </div>
</template>

<script setup lang="ts">
import { computed, nextTick, onMounted, onUnmounted, reactive, ref } from 'vue'
import OriginalApp from '@/App.vue'
import bus, { EVENT_KEY } from '@/utils/bus'
import { request } from './api'
import { avatarFor, onAvatarError, onAvatarLoad } from './avatar'
import { savePlayerState } from './player'

const props = defineProps({
  routes: {
    type: Object,
    default: () => ({})
  }
})

const profileUrl = ref('')
const profile = ref<any>(null)
const profileItems = ref<any[]>([])
const profileNext = ref<string | null>(null)
const profileBusy = ref(false)
const profileTab = ref('works')
const shareLink = ref('')
const message = ref('')
// 全屏播放页放在外壳里：信息流因转屏重渲染时不会被卸载。
const fullscreenVideo = ref<HTMLVideoElement>()
const fullscreen = reactive({ open: false, key: '', poster: '', time: 0, muted: true, playing: false, action: '' })
let fullscreenSource = ''
let fullscreenFallbackSource = ''
let fullscreenRequest = 0
let fullscreenPushed = false
let fullscreenFallback = 0
const canShare = typeof navigator !== 'undefined' && typeof navigator.share === 'function'
const profileAvatar = computed(() => {
  const user = profile.value?.user
  const url =
    user?.avatar_168x168?.url_list?.[0] || user?.avatar_300x300?.url_list?.[0] || ''
  if (!url) return avatarFor(profile.value?.name)
  try {
    return new URL(url, location.origin).href
  } catch (error) {
    return avatarFor(profile.value?.name)
  }
})
let profileVersion = 0
let notice: ReturnType<typeof setTimeout> | undefined
let lastVisitKey = ''

function seekFullscreen() {
  const video = fullscreenVideo.value
  if (!video || !fullscreen.open || !Number.isFinite(video.duration)) return

  const time = Math.min(Math.max(0, fullscreen.time), video.duration)
  if (Math.abs(video.currentTime - time) > 0.2) video.currentTime = time
}

function playFullscreen() {
  const video = fullscreenVideo.value
  if (!video || !fullscreen.open) return

  const request = ++fullscreenRequest
  fullscreen.action = ''
  video.play().catch(error => {
    if (!fullscreen.open || request !== fullscreenRequest || error.name === 'AbortError') return

    if (error.name === 'NotSupportedError' && fullscreenFallbackSource) retryFullscreenSource()
    else fullscreen.action = error.name === 'NotAllowedError' ? '播放' : '重试播放'
  })
}

function retryFullscreenSource() {
  const video = fullscreenVideo.value
  if (!video || !fullscreen.open) return

  if (fullscreenFallbackSource) {
    fullscreenSource = fullscreenFallbackSource
    fullscreenFallbackSource = ''
    video.src = fullscreenSource
    playFullscreen()
  } else {
    fullscreen.action = '重试播放'
  }
}

function retryFullscreenPlayback() {
  const video = fullscreenVideo.value
  if (!video) return
  if (fullscreen.action === '重试播放') {
    video.src = fullscreenSource
    video.load()
  }
  playFullscreen()
}

function openFullscreen(payload: any) {
  const video = fullscreenVideo.value
  if (!video || !payload?.src || fullscreen.open) return
  fullscreen.open = true
  fullscreen.key = String(payload.key || '')
  fullscreen.poster = String(payload.poster || '')
  fullscreen.time = Number(payload.time) || 0
  fullscreen.muted = Boolean(payload.muted)
  fullscreen.playing = Boolean(payload.playing)
  fullscreenSource = String(payload.src)
  fullscreenFallbackSource = String(payload.fallbackSrc || '')
  video.muted = fullscreen.muted
  video.src = fullscreenSource
  // Invoke play from the click, before browsers discard the activation.
  playFullscreen()
  fullscreenPushed = true
  window.addEventListener('popstate', onFullscreenPop)
  try {
    history.pushState({ ...(history.state || {}), p6Fullscreen: true }, '')
  } catch (error) {
    fullscreenPushed = false
  }

}

function onFullscreenPop() {
  if (!fullscreen.open) return
  fullscreenPushed = false
  finishFullscreen()
}

function closeFullscreen() {
  if (!fullscreen.open) return
  if (fullscreenPushed) {
    fullscreenPushed = false
    try {
      history.back()
    } catch (error) {
      finishFullscreen()
      return
    }
    window.clearTimeout(fullscreenFallback)
    fullscreenFallback = window.setTimeout(() => {
      if (fullscreen.open) finishFullscreen()
    }, 300)
    return
  }
  finishFullscreen()
}

function finishFullscreen() {
  if (!fullscreen.open) return
  window.clearTimeout(fullscreenFallback)
  window.removeEventListener('popstate', onFullscreenPop)
  const video = fullscreenVideo.value
  let time = fullscreen.time
  let muted = fullscreen.muted
  let playing = fullscreen.playing
  fullscreen.open = false
  fullscreenRequest++
  if (video) {
    if (video.readyState >= HTMLMediaElement.HAVE_METADATA) {
      time = video.currentTime
      muted = video.muted
      playing = !video.paused
    }
    video.pause()
    video.removeAttribute('src')
    video.load()
  }
  const payload = { key: fullscreen.key, time, muted, playing }
  savePlayerState(fullscreen.key, { time, muted, playing })
  bus.emit('p6-fullscreen-close', payload)
}

function report(error: any) {
  message.value = error?.message || String(error || '操作失败')
  clearTimeout(notice)
  notice = setTimeout(() => {
    message.value = ''
  }, 4200)
}

async function loadProfile(url: string, append = false) {
  const version = ++profileVersion
  profileBusy.value = true
  try {
    const data = await request(url)
    if (version !== profileVersion) return
    profile.value = data
    const works = Array.isArray(data.works) ? data.works : []
    profileItems.value = append ? [...profileItems.value, ...works] : works
    profileNext.value = data.next || null
  } catch (error) {
    if (version === profileVersion) report(error)
  } finally {
    if (version === profileVersion) profileBusy.value = false
  }
}

function trackVisit(item: any) {
  if (!item?.urls?.visit || document.hidden) return
  const key = `${item.aweme_id}:${item.proof || ''}`
  if (key === lastVisitKey) return
  lastVisitKey = key
  request(item.urls.visit, 'POST', { recommended: item.proof }, true).catch(() => {})
}

function openProfile(url: string) {
  if (!url) return
  profileUrl.value = url
  profile.value = null
  profileItems.value = []
  profileNext.value = null
  profileTab.value = 'works'
  loadProfile(url)
}

function selectProfileTab(tab: string) {
  if (!profileUrl.value) return
  profileTab.value = tab
  profileNext.value = null
  profileItems.value = []
  const url = new URL(profileUrl.value, location.origin)
  url.searchParams.set('tab', tab)
  loadProfile(url.toString())
}

function closeProfile() {
  if (!profileUrl.value) return
  profileVersion++
  profileUrl.value = ''
  profile.value = null
  profileItems.value = []
  profileNext.value = null
  // 关掉作者页后把 ?profile= 去掉，刷新/浏览器返回都不会再弹出来。
  const url = new URL(location.href)
  if (url.searchParams.has('profile')) {
    url.searchParams.delete('profile')
    history.replaceState(history.state, '', `${url.pathname}${url.search}${url.hash}`)
  }
}

function openShare(item: any) {
  const path = item?.urls?.post
  if (!path) return
  shareLink.value = new URL(path, location.origin).href
  // 手动复制降级：打开浮层后直接选中输入框，用户可 Ctrl+C / 长按复制。
  nextTick(() => {
    const input = document.querySelector<HTMLInputElement>('.p6-share input')
    input?.select()
  })
}

function closeShare() {
  shareLink.value = ''
}

async function nativeShare() {
  try {
    await navigator.share({ title: 'p6+ 作品', url: shareLink.value })
    closeShare()
  } catch (error: any) {
    if (error?.name !== 'AbortError') report(error)
  }
}

async function copyShare() {
  try {
    if (navigator.clipboard?.writeText) {
      await navigator.clipboard.writeText(shareLink.value)
    } else {
      const input = document.querySelector<HTMLInputElement>('.p6-share input')
      input?.select()
      if (!document.execCommand('copy')) throw new Error('无法自动复制，请长按链接复制。')
    }
    report({ message: '链接已复制' })
  } catch (error) {
    report(error)
  }
}

onMounted(() => {
  bus.on('p6-error', report)
  bus.on('p6-profile', openProfile)
  bus.on('p6-share', openShare)
  bus.on('p6-fullscreen-open', openFullscreen)
  bus.on(EVENT_KEY.CURRENT_ITEM, trackVisit)
  if (props.routes.initialProfile) openProfile(props.routes.initialProfile)
})

onUnmounted(() => {
  bus.off('p6-error', report)
  bus.off('p6-profile', openProfile)
  bus.off('p6-share', openShare)
  bus.off('p6-fullscreen-open', openFullscreen)
  bus.off(EVENT_KEY.CURRENT_ITEM, trackVisit)
  window.removeEventListener('popstate', onFullscreenPop)
  clearTimeout(notice)
})
</script>

<style scoped lang="less">
.p6-shell {
  display: contents;
}

.p6-profile {
  position: absolute;
  inset: 0;
  z-index: 12;
  overflow: auto;
  background: #12151b;
  color: #fff;
  font: 15px/1.45 -apple-system, BlinkMacSystemFont, 'PingFang SC', 'Microsoft YaHei', system-ui, sans-serif;
}

.p6-profile header {
  position: sticky;
  top: 0;
  z-index: 1;
  background: #12151b;
  display: flex;
  justify-content: space-between;
  align-items: center;
  min-height: 48px;
  padding: env(safe-area-inset-top) 16px 0;
}

.p6-profile button {
  cursor: pointer;
  color: inherit;
  background: none;
  border: 0;
  font: inherit;
}

.p6-profile .p6-avatar {
  width: 36px;
  height: 36px;
  border-radius: 50%;
  background: #324854;
  display: grid;
  place-items: center;
  font-weight: 700;
}

.p6-profile-head {
  padding: 30px 20px 18px;
  background: linear-gradient(#243842, #12151b);
}

.p6-profile-head .p6-avatar {
  width: 64px;
  height: 64px;
  font-size: 25px;
}

.p6-profile-head h1 {
  margin: 12px 0 4px;
  font-size: 24px;
  font-weight: 700;
}

.p6-profile-head p {
  margin: 0;
  white-space: pre-wrap;
  overflow-wrap: anywhere;
  color: #c2c7ce;
}

.p6-profile nav {
  display: flex;
  border-bottom: 1px solid #ffffff22;
}

.p6-profile nav button {
  flex: 1;
  min-height: 46px;
}

.p6-profile nav button[aria-pressed='true'] {
  border-bottom: 2px solid #a6e4dc;
}

.p6-profile-grid {
  display: grid;
  grid-template-columns: repeat(3, minmax(0, 1fr));
  gap: 2px;
}

.p6-profile-grid a {
  position: relative;
  aspect-ratio: 3/4;
  overflow: hidden;
}

.p6-profile-grid img {
  width: 100%;
  height: 100%;
  object-fit: cover;
}

.p6-profile-grid span {
  position: absolute;
  right: 6px;
  top: 4px;
}

.p6-profile-status {
  display: block;
  margin: 18px auto;
  text-align: center;
}

.p6-share-backdrop {
  position: absolute;
  inset: 0;
  z-index: 20;
  background: #0009;
  display: flex;
  align-items: end;
}

.p6-share {
  width: 100%;
  box-sizing: border-box;
  padding: 12px 16px max(18px, env(safe-area-inset-bottom));
  background: #222630;
  border-radius: 16px 16px 0 0;
  color: #fff;
  font: 15px/1.45 -apple-system, BlinkMacSystemFont, 'PingFang SC', 'Microsoft YaHei', system-ui, sans-serif;
}

.p6-share header,
.p6-share > div {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
}

.p6-share input {
  flex: 1;
  min-width: 0;
  background: #292a30;
  color: #fff;
  padding: 8px;
  border: 0;
  font: inherit;
  user-select: text;
}

.p6-toast {
  position: absolute;
  bottom: 75px;
  left: 12px;
  right: 12px;
  text-align: center;
  z-index: 100;
  background: #202025;
  padding: 10px;
  border-radius: 10px;
  color: #fff;
  font: 14px/1.4 -apple-system, BlinkMacSystemFont, 'PingFang SC', 'Microsoft YaHei', system-ui, sans-serif;
}
</style>

<style>
/* p6 对图片作品和静音按钮的少量补充，不改动原项目任何选择器。 */
.p6-image {
  display: block;
  background: #000;
}

/* 原项目只处理竖屏演示视频；真实作品横竖比不限。
   scale-down：超过视口的大视频等比缩小到完整可见（不裁剪），
   小于视口的视频保持原始尺寸（不放大拉伸）。图片分支不受影响。 */
.video-wrapper > video {
  object-fit: scale-down;
}

.p6-mute {
  position: absolute;
  top: 58px;
  right: 12px;
  z-index: 3;
  padding: 8px;
  background: #121218b8;
  border-radius: 12px;
  color: #fff;
  font-size: 12px;
}

.p6-details {
  display: inline-block;
  margin-left: 8px;
  font-size: 12px;
  color: #fff;
  text-decoration: underline;
  opacity: 0.8;
}

/* 全屏播放页：外壳层渲染，转屏/信息流重挂载都不影响。 */
.p6-fullscreen-page {
  position: fixed;
  inset: 0;
  z-index: 9999;
  background: #000;
  display: flex;
  align-items: center;
  justify-content: center;
}

.p6-fullscreen-video {
  width: 100%;
  height: 100%;
  object-fit: contain;
  background: #000;
}

.p6-fullscreen-action,
.p6-fullscreen-close {
  position: absolute;
  z-index: 1;
  padding: 8px 14px;
  border: 0;
  border-radius: 18px;
  background: #121218b8;
  color: #fff;
  font-size: 14px;
}

.p6-fullscreen-close {
  top: max(12px, env(safe-area-inset-top));
  left: 12px;
}
</style>