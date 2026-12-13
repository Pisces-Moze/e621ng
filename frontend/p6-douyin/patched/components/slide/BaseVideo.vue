<template>
  <div
    class="video-wrapper"
    ref="videoWrapper"
    :class="[positionName, { 'is-dragging': imageDragging, 'has-native-image': oversizeAxis }]"
    @pointerdown="imagePointerDown"
    @pointerup="imagePointerUp"
    @pointercancel="imagePointerUp"
    @wheel="onImageWheel"
  >
    <div v-if="fitHint" class="p6-fit-hint card" role="status">{{ fitHint }}</div>
    <Loading v-if="state.loading" style="position: absolute" />
    <!--    <video :src="item.video + '?v=123'"-->
    <div
      v-if="item.image"
      class="p6-image-scroll"
      :class="['is-' + imageFit, { 'is-native': oversizeAxis, 'is-panorama': oversizeAxis === 'x' }]"
      :data-p6-axis-lock="axisLocked ? oversizeAxis : undefined"
      :data-p6-fit-snapped="fitHeld !== null ? 'true' : undefined"
      :style="imageZoomStyle"
      ref="imageScrollEl"
    >
      <img
        class="p6-image"
        :class="'is-' + imageFit"
        :style="imageTransformStyle"
        :key="currentImage.key"
        :data-p6-scale="imageScale"
        :data-p6-pan="imagePan.x + ',' + imagePan.y"
        :data-p6-image-index="imageIndex"
        ref="imageEl"
        :src="currentImage.src"
        @load="imageLoaded"
        alt=""
        draggable="false"
      />
    </div>
    <video
      v-else
      :poster="poster"
      :src="resolvedMedia(videoSources[0])"
      @loadeddata="mediaLoaded"
      @playing="startWatchTracking"
      ref="videoEl"
      :muted="state.isMuted"
      preload="auto"
      loop
      x5-video-player-type="h5-page"
      :x5-video-player-fullscreen="false"
      :webkit-playsinline="true"
      :x5-playsinline="true"
      :playsinline="true"
      :fullscreen="false"
      :autoplay="isPlay"
    >
      <source
        v-for="(urlItem, index) in videoSources"
        :key="index"
        :src="resolvedMedia(urlItem)"
        :type="urlItem.endsWith('.webm') ? 'video/webm' : undefined"
      />
      <p>您的浏览器不支持 video 标签。</p>
    </video>
    <!-- 大视频的全屏按钮：复用静音按钮的圆形配色，尺寸按右侧图标量级缩到 28×28，
         放在 desc 右边缘与静音按钮之间的空档（300×740）。 -->
    <button
      v-if="!item.image && isLargeVideo"
      type="button"
      aria-label="全屏播放"
      class="music-wrapper"
      data-p6-fullscreen
      style="position: absolute; right: 62rem; bottom: 20rem; z-index: 4; width: 28rem; height: 28rem; border: 0; padding: 0; background: transparent"
      @pointerdown.stop
      @pointerup.stop
      @click.stop="openFullscreen"
    >
      <div class="mute-icon" style="width: 28rem; height: 28rem; right: 0">
        <Icon
          icon="prime:arrow-up-right-and-arrow-down-left-from-center"
          style="font-size: 15px"
        />
      </div>
    </button>
    <Icon icon="fluent:play-28-filled" class="pause-icon" v-if="!item.image && !isPlaying" />
    <div
      v-if="item.image && imageList.length > 1"
      class="p6-segments"
      ref="segmentsEl"
      :data-image-count="imageList.length"
      :data-image-index="imageIndex"
    >
      <button
        v-for="(image, index) in imageList"
        type="button"
        :aria-label="'查看第 ' + (index + 1) + ' 张图片'"
        :aria-current="index === imageIndex ? 'true' : undefined"
        @pointerdown.stop
        @pointerup.stop
        @click.stop="imageIndex = index"
        :key="image.key"
        class="p6-segment"
        :class="{ played: index < imageIndex, current: index === imageIndex }"
        :data-index="index"
      >
        <span class="p6-segment-fill"></span>
      </button>
    </div>
    <NoteOverlay v-if="item.image"
      :endpoint="item.images?.[imageIndex]?.annotations_url || item.urls?.annotations"
      :md5="item.images?.[imageIndex]?.md5 || item.md5"
      :image="imageEl" :active="imageVisible && activated"
      :geometry="imageGeometry"
      @reading="noteReading = $event" />
    <div class="float">
      <template v-if="isLive">
        <div class="living">点击进入直播间</div>
        <ItemDesc :is-live="true" v-model:item="state.localItem" :position="position" />
      </template>
      <template v-else>
        <div :style="{ opacity: state.isMove ? 0 : 1 }" class="normal">
          <template v-if="!state.commentVisible">
            <ItemToolbar v-model:item="state.localItem" />
            <ItemDesc v-model:item="state.localItem" />
          </template>
          <div v-if="isMy" class="comment-status">
            <div class="comment">
              <div class="type-comment">
                <img src="../../assets/img/icon/head-image.jpeg" alt="" class="avatar" />
                <div class="right">
                  <p>
                    <span class="name">zzzzz</span>
                    <span class="time">2020-01-20</span>
                  </p>
                  <p class="text">北京</p>
                </div>
              </div>
              <transition-group name="comment-status" tag="div" class="loveds">
                <div class="type-loved" :key="i" v-for="i in state.test">
                  <img src="../../assets/img/icon/head-image.jpeg" alt="" class="avatar" />
                  <img src="../../assets/img/icon/love.svg" alt="" class="loved" />
                </div>
              </transition-group>
            </div>
          </div>
        </div>
        <div
          v-if="!item.image"
          class="progress"
          :class="progressClass"
          ref="progressEl"
          @click="null"
          @touchstart="touchstart"
          @touchmove="touchmove"
          @touchend="touchend"
        >
          <div class="time" v-if="state.isMove">
            <span class="currentTime">{{ _duration(state.currentTime) }}</span>
            <span class="duration"> / {{ _duration(state.duration) }}</span>
          </div>
          <template v-if="state.duration > 15 || state.isMove || !isPlaying">
            <div class="bg"></div>
            <div class="progress-line" :style="durationStyle"></div>
            <div class="point"></div>
          </template>
        </div>
      </template>
    </div>
  </div>
</template>

<script setup lang="ts">
import { _checkImgUrl, _duration, _stopPropagation } from '@/utils'
import Loading from '../Loading.vue'
import ItemToolbar from './ItemToolbar.vue'
import ItemDesc from './ItemDesc.vue'
import bus, { EVENT_KEY } from '../../utils/bus'
import { SlideItemPlayStatus } from '@/utils/const_var'
import { computed, nextTick, onMounted, onUnmounted, provide, reactive, ref, watch } from 'vue'
import { Icon } from '@iconify/vue'
import { _css } from '@/utils/dom'
import { quality, imageQualityUrl } from '@/p6/quality'
import { OVERSIZE_RATIO, imagePanLimit, zoomThroughFit } from '@/p6/image-fit'
import NoteOverlay from '@/p6/note-overlay.vue'
import { cachedMediaUrl } from '@/p6/prefetch'
import { trackVideo } from '@/p6/watch-video'
import { playerKey, readPlayerState, savePlayerState } from '@/p6/player'

defineOptions({
  name: 'BaseVideo'
})

const props = defineProps({
  item: {
    type: Object,
    default: () => {
      return {}
    }
  },
  position: {
    type: Object,
    default: () => {
      return {}
    }
  },
  //用于第一条数据，自动播放，如果都用事件去触发播放，有延迟
  isPlay: {
    type: Boolean,
    default: () => {
      return true
    }
  },
  isMy: {
    type: Boolean,
    default: () => {
      return false
    }
  },
  isLive: {
    type: Boolean,
    default: () => {
      return false
    }
  }
})

const imageEl = ref<HTMLImageElement>()
const activated = ref(props.isPlay)
// 图片作品：多图分段进度条 + 长图按比例分级滚动（只作用于图片分支）。
const IMAGE_DURATION = 5000
const imageScrollEl = ref<HTMLDivElement>()
const segmentsEl = ref<HTMLDivElement>()
const imageIndex = ref(0)
const imageVisible = ref(false)
const noteReading = ref(false)
const imageDragging = ref(false)
// 普通图的 1 倍沿用原布局。超长图的 1 倍使用当前画质资源的像素尺寸。
const imageScale = ref(1)
const decodedImage = ref({ width: 0, height: 0 })
const imageViewport = ref({ width: 0, height: 0 })
const fitHeld = ref<number | null>(null)
const axisLocked = ref(false)
const fitHint = ref('')
let fitHintTimer: ReturnType<typeof setTimeout> | undefined
let wheelZoomTimer: ReturnType<typeof setTimeout> | undefined
let imageResize: ResizeObserver | undefined
const imagePan = reactive({ x: 0, y: 0 })
const imagePointers = new Map<number, { x: number; y: number }>()
const imagePinching = ref(false)
const pinchState = {
  active: false,
  lastDistance: 1,
  anchorLocalX: 0,
  anchorLocalY: 0
}
const panState = {
  active: false,
  pointerId: -1,
  startX: 0,
  startY: 0,
  startPanX: 0,
  startPanY: 0
}
let imageRaf = 0
let imageStartedAt = 0
let imageElapsed = 0
let imageObserver: IntersectionObserver | null = null

const imageList = computed(() => {
  const raw = Array.isArray(props.item.images) ? props.item.images : []
  const list = raw
    .filter((image) => image && Array.isArray(image.url_list) && image.url_list.length)
    .map((image, index) => ({
      key: `${props.position.uniqueId || 'item'}-${props.position.index ?? 0}-${index}`,
      src: resolvedMedia(imageQualityUrl(image)),
      width: Number(image.width) || 0,
      height: Number(image.height) || 0
    }))
  // 后端 images 还没上线时退化成单图，沿用原来的 play_addr。
  if (!list.length && props.item.video?.play_addr?.url_list?.[0]) {
    list.push({
      key: `${props.position.uniqueId || 'item'}-${props.position.index ?? 0}-0`,
      src: resolvedMedia(props.item.video.play_addr.url_list[0]),
      width: Number(props.item.video?.width) || 0,
      height: Number(props.item.video?.height) || 0
    })
  }
  return list
})

// 纵长图、横长图、普通比例三分法，阈值沿用需求里的 1.3。
const HORIZONTAL_IMAGE_RATIO = 1.3
const imageFit = computed(() => {
  const list = imageList.value
  const image = list[imageIndex.value] || list[0]
  const width = Number(image?.width) || 0
  const height = Number(image?.height) || 0
  if (!width || !height) return 'contain'
  if (height / width > 1.3) return 'vertical'
  if (width / height > HORIZONTAL_IMAGE_RATIO) return 'horizontal'
  return 'contain'
})

const currentImage = computed(() => {
  const list = imageList.value
  return list[imageIndex.value] || list[0] || { key: 'empty', src: '', width: 0, height: 0 }
})

const imageSize = computed(() => decodedImage.value.width ? decodedImage.value : currentImage.value)
const oversizeAxis = computed(() => {
  const { width, height } = imageSize.value
  const view = imageViewport.value
  if (!width || !height || !view.width || !view.height) return null
  if (height / width >= OVERSIZE_RATIO && height > view.height) return 'y'
  if (width / height > HORIZONTAL_IMAGE_RATIO) return 'x'
  return null
})

const fullFitScale = computed(() => {
  const { width, height } = imageSize.value
  const view = imageViewport.value
  if (!width || !height || !view.width || !view.height) return 1
  return Math.min(view.width / width, view.height / height)
})
const fitScale = computed(() => oversizeAxis.value === 'x'
  ? imageViewport.value.height / imageSize.value.height
  : imageViewport.value.width / imageSize.value.width)
const imageGeometry = computed(() => [
  imageScale.value, imagePan.x, imagePan.y, imageViewport.value.width, imageViewport.value.height
].join(','))
const imageTransformStyle = computed(() => {
  const native = Boolean(oversizeAxis.value)
  return {
    width: native ? imageSize.value.width + 'px' : undefined,
    height: native ? imageSize.value.height + 'px' : undefined,
    transform: `translate3d(${imagePan.x}px, ${imagePan.y}px, 0)${native ? ' translate(-50%, -50%)' : ''} scale(${imageScale.value})`,
    transformOrigin: 'center center',
    cursor: native || imageScale.value > 1 ? 'grab' : undefined
  }
})

const imageZoomStyle = computed(() =>
  oversizeAxis.value || imageScale.value > 1 || imagePinching.value
    ? { overflow: 'hidden', touchAction: 'none' }
    : {}
)

function panBounds() {
  if (oversizeAxis.value) {
    return {
      x: imagePanLimit(imageSize.value.width, imageViewport.value.width, imageScale.value),
      y: imagePanLimit(imageSize.value.height, imageViewport.value.height, imageScale.value)
    }
  }
  return {
    x: ((imageScale.value - 1) * (imageEl.value?.offsetWidth || 0)) / 2,
    y: ((imageScale.value - 1) * (imageEl.value?.offsetHeight || 0)) / 2
  }
}

function clampImagePan() {
  const max = panBounds()
  const clamp = (value: number, limit: number) => Math.min(limit, Math.max(-limit, value))
  imagePan.x = axisLocked.value && oversizeAxis.value === 'y' ? 0 : clamp(imagePan.x, max.x)
  imagePan.y = axisLocked.value && oversizeAxis.value === 'x' ? 0 : clamp(imagePan.y, max.y)
}

function resetImageZoom() {
  clearTimeout(wheelZoomTimer)
  clearTimeout(fitHintTimer)
  wheelZoomTimer = undefined
  imageScale.value = 1
  imagePan.x = 0
  imagePan.y = 0
  fitHeld.value = null
  axisLocked.value = false
  fitHint.value = ''
  pinchState.active = false
  panState.active = false
  imageGesture.active = false
  imagePinching.value = false
  imagePointers.clear()
  imageDragging.value = false
}

function showFitHint(text: string) {
  clearTimeout(fitHintTimer)
  fitHint.value = text
  fitHintTimer = setTimeout(() => { fitHint.value = '' }, 1100)
}

function stepImageZoom(factor: number) {
  if (!oversizeAxis.value) return Math.min(4, Math.max(1, imageScale.value * factor))

  const minScale = Math.min(1, fullFitScale.value)
  const fit = fitScale.value
  if (oversizeAxis.value === 'x' && fit <= minScale) {
    return Math.min(4, Math.max(minScale, imageScale.value * factor))
  }
  const step = zoomThroughFit(imageScale.value, factor, fit, fitHeld.value)
  fitHeld.value = step.held
  if (step.snapped) {
    showFitHint(oversizeAxis.value === 'x' ? '已适应屏幕高度' : '已适应屏幕宽度')
    navigator.vibrate?.(12)
  }
  if (step.held === null && axisLocked.value) {
    axisLocked.value = false
    fitHint.value = ''
  }
  return Math.min(Math.max(4, fit * 1.5), Math.max(minScale, step.scale))
}

function finishImageZoom() {
  if (!oversizeAxis.value || fitHeld.value === null) return

  // Keep partial zoom intent across gestures. Resetting this to zero made repeated
  // small pinches snap back to the same fit scale forever.
  axisLocked.value = true
  clampImagePan()
  showFitHint(oversizeAxis.value === 'x' ? '左右滑动' : '上下滑动')
}

function onImageWheel(event: WheelEvent) {
  const el = imageScrollEl.value
  if (!props.item.image || !el || pinchState.active || event.deltaY === 0) return
  if ((event.target as HTMLElement | null)?.closest('button, .p6-note-body, .toolbar, .item-desc')) return
  event.preventDefault()
  event.stopPropagation()
  const rect = el.getBoundingClientRect()
  const x = event.clientX - rect.left - rect.width / 2
  const y = event.clientY - rect.top - rect.height / 2
  const delta = event.deltaY * (event.deltaMode === 1 ? 16 : event.deltaMode === 2 ? rect.height : 1)
  const scale = stepImageZoom(Math.exp(Math.max(-2, Math.min(2, -delta * 0.0015))))
  const ratio = scale / imageScale.value
  imagePan.x = x - ratio * (x - imagePan.x)
  imagePan.y = y - ratio * (y - imagePan.y)
  imageScale.value = scale
  clampImagePan()
  if (!oversizeAxis.value) return

  clearTimeout(wheelZoomTimer)
  wheelZoomTimer = setTimeout(() => {
    wheelZoomTimer = undefined
    finishImageZoom()
  }, 180)
}

// 视频源同样按当前画质即时解析，不能直接用数据层烘焙好的 play_addr[0]，
// 否则切换画质前就已进列表、之后才渲染的作品会沿用旧画质。
const videoSources = computed(() => {
  const list = Array.isArray(props.item.video?.play_addr?.url_list)
    ? props.item.video.play_addr.url_list
    : []
  const current = props.item.quality?.[quality.value]
  return current ? [current, ...list.filter((url) => url !== current)] : list
})

function currentSegmentFill() {
  return segmentsEl.value?.querySelector<HTMLElement>('.p6-segment.current .p6-segment-fill') || null
}

function resetSegments() {
  const fills = segmentsEl.value?.querySelectorAll<HTMLElement>('.p6-segment-fill')
  fills?.forEach((fill) => {
    if (!fill.parentElement?.classList.contains('played')) fill.style.width = '0%'
  })
}

function imageFrame() {
  imageRaf = requestAnimationFrame(imageFrame)
  const pct = Math.min(1, (performance.now() - imageStartedAt) / IMAGE_DURATION)
  const fill = currentSegmentFill()
  if (fill) {
    fill.style.width = `${(pct * 100).toFixed(2)}%`
    fill.parentElement?.setAttribute('data-fill', (pct * 100).toFixed(1))
  }
  if (pct >= 1 && imageList.value.length > 1) {
    imageElapsed = 0
    imageStartedAt = performance.now()
    imageIndex.value = (imageIndex.value + 1) % imageList.value.length
  }
}

function syncImageTimer() {
  const shouldRun =
    Boolean(props.item.image) && imageList.value.length > 1 && imageVisible.value && !document.hidden && !noteReading.value && !imageDragging.value && !oversizeAxis.value
  if (shouldRun && !imageRaf) {
    imageStartedAt = performance.now() - imageElapsed
    imageRaf = requestAnimationFrame(imageFrame)
  } else if (!shouldRun && imageRaf) {
    cancelAnimationFrame(imageRaf)
    imageRaf = 0
    imageElapsed = Math.min(IMAGE_DURATION, performance.now() - imageStartedAt)
  }
}

// 长图滚到边界才把手势让给外层翻作品，边界内先归图片自己。
const imageGesture = {
  active: false,
  claimed: false,
  mode: '',
  pointerId: -1,
  startX: 0,
  startY: 0,
  startTop: 0,
  startLeft: 0,
  startPanX: 0,
  startPanY: 0,
  dx: 0,
  dy: 0
}

function canScrollY(el: HTMLDivElement, dy: number) {
  const max = el.scrollHeight - el.clientHeight
  if (max <= 1) return false
  return dy < 0 ? el.scrollTop < max - 1 : el.scrollTop > 1
}

function canScrollX(el: HTMLDivElement, dx: number) {
  const max = el.scrollWidth - el.clientWidth
  if (max <= 1) return false
  return dx < 0 ? el.scrollLeft < max - 1 : el.scrollLeft > 1
}

function startPinch() {
  const points = [...imagePointers.values()]
  const el = imageScrollEl.value
  if (points.length < 2 || !el) return
  const rect = el.getBoundingClientRect()
  const centerX = rect.left + rect.width / 2
  const centerY = rect.top + rect.height / 2
  const mid = { x: (points[0].x + points[1].x) / 2, y: (points[0].y + points[1].y) / 2 }
  pinchState.lastDistance = Math.max(1, Math.hypot(points[1].x - points[0].x, points[1].y - points[0].y))
  if (wheelZoomTimer) {
    clearTimeout(wheelZoomTimer)
    wheelZoomTimer = undefined
    finishImageZoom()
  }
  panState.active = false
  pinchState.anchorLocalX = (mid.x - centerX - imagePan.x) / imageScale.value
  pinchState.anchorLocalY = (mid.y - centerY - imagePan.y) / imageScale.value
  pinchState.active = true
  imagePinching.value = true
  imageGesture.active = false
  imageDragging.value = true
}

function beginPan(e: PointerEvent) {
  panState.active = true
  panState.pointerId = e.pointerId
  panState.startX = e.clientX
  panState.startY = e.clientY
  panState.startPanX = imagePan.x
  panState.startPanY = imagePan.y
  imageDragging.value = true
}

function imagePointerDown(e: PointerEvent) {
  if (!props.item.image) return
  // 全屏播放页打开期间不接管外层拖动；video 原生控件/进度条也不接管。
  if (document.querySelector('[data-p6-fullscreen-page]')) return
  if (e.pointerType === 'mouse' && e.button !== 0) return
  const target = e.target as HTMLElement | null
  // 底栏工具栏、描述、进度条上的手势仍归它们自己。
  if (
    target?.closest(
      '.toolbar, .item-desc, .progress, .living, .pause-icon, video, input[type=range], .p6-fs-controls, a, button, input, textarea'
    )
  )
    return
  const el = imageScrollEl.value
  if (!el) return

  imagePointers.set(e.pointerId, { x: e.clientX, y: e.clientY })
  if (oversizeAxis.value && e.currentTarget instanceof HTMLElement) {
    e.currentTarget.setPointerCapture(e.pointerId)
  }
  // 双指：进入捏合，原切图/翻作品手势全部暂停。
  if (imagePointers.size >= 2) {
    startPinch()
    e.stopPropagation()
    return
  }
  // 放大态单指：只平移。
  if (oversizeAxis.value ? axisLocked.value : imageScale.value > 1) {
    beginPan(e)
    e.stopPropagation()
    return
  }
  // scale=1：保持原有长图滚动/切图/翻作品逻辑。
  imageGesture.active = true
  imageGesture.claimed = false
  imageGesture.mode = ''
  imageGesture.pointerId = e.pointerId
  imageGesture.startX = e.clientX
  imageGesture.startY = e.clientY
  imageGesture.startTop = el.scrollTop
  imageGesture.startLeft = el.scrollLeft
  imageGesture.startPanX = imagePan.x
  imageGesture.startPanY = imagePan.y
  imageGesture.dx = 0
  imageGesture.dy = 0
}

function imagePointerMove(e: PointerEvent) {
  if (!props.item.image) return
  if (imagePointers.has(e.pointerId)) {
    imagePointers.set(e.pointerId, { x: e.clientX, y: e.clientY })
  }
  // 双指捏合：以两指中点为锚点缩放，并跟随中点平移。
  if (pinchState.active && imagePointers.size >= 2) {
    const el = imageScrollEl.value
    if (!el) return
    const points = [...imagePointers.values()]
    const dist = Math.max(1, Math.hypot(points[1].x - points[0].x, points[1].y - points[0].y))
    const next = stepImageZoom(dist / pinchState.lastDistance)
    pinchState.lastDistance = dist
    const rect = el.getBoundingClientRect()
    const centerX = rect.left + rect.width / 2
    const centerY = rect.top + rect.height / 2
    const mid = { x: (points[0].x + points[1].x) / 2, y: (points[0].y + points[1].y) / 2 }
    imageScale.value = next
    imagePan.x = mid.x - centerX - next * pinchState.anchorLocalX
    imagePan.y = mid.y - centerY - next * pinchState.anchorLocalY
    clampImagePan()
    e.stopPropagation()
    return
  }
  // 放大态单指平移（含捏合后剩一指，不跳变）。
  if (panState.active && e.pointerId === panState.pointerId && imagePointers.size === 1) {
    if (!oversizeAxis.value && imageScale.value <= 1) {
      panState.active = false
      imageDragging.value = false
      return
    }
    imagePan.x = panState.startPanX + (e.clientX - panState.startX)
    imagePan.y = panState.startPanY + (e.clientY - panState.startY)
    clampImagePan()
    e.stopPropagation()
    return
  }
  if (!imageGesture.active || e.pointerId !== imageGesture.pointerId) return
  const el = imageScrollEl.value
  if (!el) return
  const dx = e.clientX - imageGesture.startX
  const dy = e.clientY - imageGesture.startY
  imageGesture.dx = dx
  imageGesture.dy = dy
  if (!imageGesture.claimed) {
    if (Math.abs(dx) < 6 && Math.abs(dy) < 6) return
    if (oversizeAxis.value) {
      const axis = Math.abs(dx) > Math.abs(dy) ? 'x' : 'y'
      const bounds = panBounds()
      const delta = axis === 'x' ? dx : dy
      if (delta > 0 ? imagePan[axis] >= bounds[axis] - 1 : imagePan[axis] <= -bounds[axis] + 1) return
      imageGesture.mode = 'native'
    } else if (Math.abs(dx) > Math.abs(dy)) {
      if (imageFit.value === 'horizontal' && canScrollX(el, dx)) imageGesture.mode = 'x'
      else if (imageList.value.length > 1) imageGesture.mode = 'swipe'
      else return
    } else if (imageFit.value === 'vertical' && canScrollY(el, dy)) {
      imageGesture.mode = 'y'
    } else {
      return
    }
    imageGesture.claimed = true
    // 拖动期间让工具栏/描述不参与命中，松手不会误触发它们 v-click 的 pointerup。
    imageDragging.value = true
  }
  if (imageGesture.mode === 'swipe') {
    // 横向切图：整个手势都不交给外层垂直翻页。
    e.stopPropagation()
    return
  }
  e.stopPropagation()
  if (imageGesture.mode === 'native') {
    imagePan.x = imageGesture.startPanX + dx
    imagePan.y = imageGesture.startPanY + dy
    clampImagePan()
  } else if (imageGesture.mode === 'y') el.scrollTop = imageGesture.startTop - dy
  else if (imageGesture.mode === 'x') el.scrollLeft = imageGesture.startLeft - dx
}

function imagePointerUp(e: PointerEvent) {
  imagePointers.delete(e.pointerId)
  // 捏合结束：剩一指时按当前 scale 继续平移，不跳变。
  if (pinchState.active) {
    if (imagePointers.size < 2) {
      pinchState.active = false
      imagePinching.value = false
      if (e.type === 'pointerup') finishImageZoom()
      else if (!axisLocked.value) fitHeld.value = null
      if (!oversizeAxis.value && imageScale.value <= 1.01) {
        imageScale.value = 1
        imagePan.x = 0
        imagePan.y = 0
      }
      const remaining = [...imagePointers.entries()][0]
      if (remaining && (oversizeAxis.value || imageScale.value > 1)) {
        const [id, point] = remaining
        panState.active = true
        panState.pointerId = id
        panState.startX = point.x
        panState.startY = point.y
        panState.startPanX = imagePan.x
        panState.startPanY = imagePan.y
        imageDragging.value = true
      } else {
        imageDragging.value = false
      }
    }
    e.stopPropagation()
    return
  }
  // 放大态单指平移结束。
  if (panState.active && e.pointerId === panState.pointerId) {
    panState.active = false
    imageDragging.value = false
    e.stopPropagation()
    return
  }
  if (!imageGesture.active || e.pointerId !== imageGesture.pointerId) return
  const { claimed, mode, dx } = imageGesture
  const width = imageScrollEl.value?.clientWidth || 390
  imageDragging.value = false
  imageGesture.active = false
  imageGesture.claimed = false
  imageGesture.mode = ''
  imageGesture.pointerId = -1
  if (e.type === 'pointerup' && claimed && mode === 'swipe' && imageList.value.length > 1) {
    const threshold = Math.max(36, width / 6)
    if (dx <= -threshold) switchImage(1)
    else if (dx >= threshold) switchImage(-1)
  }
}

function switchImage(step: number) {
  const count = imageList.value.length
  if (count <= 1) return
  imageIndex.value = (imageIndex.value + step + count) % count
}

function positionImage() {
  const el = imageScrollEl.value
  if (!el) return
  el.scrollTop = 0
  el.scrollLeft = 0
  if (oversizeAxis.value === 'x') {
    // Start panoramic images in a full-frame overview; the unused canvas stays black.
    imageScale.value = Math.min(1, fullFitScale.value)
    imagePan.x = 0
    imagePan.y = 0
  } else if (oversizeAxis.value === 'y') {
    const bounds = panBounds()
    imagePan.x = 0
    imagePan.y = bounds.y
  } else if (imageFit.value === 'horizontal')
    el.scrollLeft = Math.max(0, (el.scrollWidth - el.clientWidth) / 2)
}

function imageLoaded(event: Event) {
  const image = event.currentTarget as HTMLImageElement
  decodedImage.value = { width: image.naturalWidth, height: image.naturalHeight }
  mediaLoaded()
  nextTick(positionImage)
}

function measureImageViewport() {
  const el = imageScrollEl.value
  if (!el) return
  const previousMinimum = Math.min(1, fullFitScale.value)
  const wasShowingFullWidth = oversizeAxis.value === 'x' && imageScale.value === previousMinimum
  imageViewport.value = { width: el.clientWidth, height: el.clientHeight }
  if (oversizeAxis.value === 'x') {
    const minimum = Math.min(1, fullFitScale.value)
    if (fitScale.value <= minimum) {
      fitHeld.value = null
      axisLocked.value = false
    }
    imageScale.value = axisLocked.value
      ? fitScale.value
      : wasShowingFullWidth ? minimum : Math.max(minimum, imageScale.value)
  } else if (axisLocked.value && oversizeAxis.value) {
    imageScale.value = fitScale.value
  }
  clampImagePan()
}

watch(imageIndex, () => {
  resetImageZoom()
  imageElapsed = 0
  imageStartedAt = performance.now()
  nextTick(() => {
    resetSegments()
    positionImage()
  })
})

watch(() => [currentImage.value.key, currentImage.value.src], () => {
  decodedImage.value = { width: 0, height: 0 }
  resetImageZoom()
  nextTick(positionImage)
})
watch([noteReading, imageDragging, oversizeAxis], syncImageTimer)
watch([imageFit, oversizeAxis], () => {
  resetImageZoom()
  nextTick(positionImage)
})
watch(
  () => imageList.value.length > 1,
  () => nextTick(syncImageTimer)
)

onMounted(() => {
  if (!imageScrollEl.value) return
  imageObserver = new IntersectionObserver(
    (entries) => {
      imageVisible.value = entries.some(
        (entry) => entry.isIntersecting && entry.intersectionRatio > 0.6
      )
      syncImageTimer()
    },
    { threshold: [0, 0.6, 1] }
  )
  imageObserver.observe(imageScrollEl.value)
  imageResize = new ResizeObserver(measureImageViewport)
  imageResize.observe(imageScrollEl.value)
  measureImageViewport()
  document.addEventListener('visibilitychange', syncImageTimer)
  // 移动必须在捕获阶段观察：外层 slide-list 的 pointermove 在冒泡阶段之前就要被拦下。
  window.addEventListener('pointermove', imagePointerMove, true)
  nextTick(() => {
    positionImage()
    syncImageTimer()
  })
})

onUnmounted(() => {
  imageObserver?.disconnect()
  imageResize?.disconnect()
  clearTimeout(wheelZoomTimer)
  clearTimeout(fitHintTimer)
  imageObserver = null
  document.removeEventListener('visibilitychange', syncImageTimer)
  window.removeEventListener('pointermove', imagePointerMove, true)
  if (imageRaf) cancelAnimationFrame(imageRaf)
  imageRaf = 0
})

function resolvedMedia(url: string) {
  return cachedMediaUrl(url) || (activated.value ? url : undefined)
}
function mediaLoaded() {
  bus.emit('p6-media-ready', { uniqueId: props.position.uniqueId, index: props.position.index })
}
let disposeWatch: (() => void) | undefined

function startWatchTracking(event: Event) {
  const target = props.item.watch
  if (disposeWatch || !target?.url || !target?.token) return
  disposeWatch = trackVideo(event.currentTarget as HTMLVideoElement, target)
}

watch(() => props.item.aweme_id, () => {
  resetImageZoom()
  disposeWatch?.()
  disposeWatch = undefined
})
onUnmounted(() => disposeWatch?.())

function announceReady() {
  if (props.item.image ? imageEl.value?.complete && imageEl.value?.naturalWidth : videoEl?.readyState >= 2) mediaLoaded()
}
function activateMedia(event) {
  if (event.uniqueId !== props.position.uniqueId || event.index !== props.position.index) return
  if (![EVENT_KEY.ITEM_PLAY, EVENT_KEY.ITEM_TOGGLE].includes(event.type)) return
  activated.value = true
  nextTick(() => {
    if (!props.item.image && event.type === EVENT_KEY.ITEM_PLAY) play()
    announceReady()
  })
}

// 全屏播放页由 App.vue 外壳承载：信息流因转屏重渲染时 overlay 不会被卸载。
// 这里只负责把当前 video 的进度/静音/播放态交给全局页，并在关闭/重挂载时恢复。
const playbackKey = playerKey(props.position.uniqueId, props.position.index)

function playbackSnapshot() {
  return {
    time: Number(videoEl?.currentTime) || 0,
    muted: Boolean(state.isMuted),
    playing: Boolean(videoEl && !videoEl.paused)
  }
}

function applyPlaybackSnapshot(snapshot: { time: number; muted: boolean; playing: boolean }) {
  const video = videoEl as any
  if (!video || !snapshot) return
  try {
    if (Math.abs(video.currentTime - snapshot.time) > 0.2) video.currentTime = snapshot.time
  } catch (error) {}
  video.muted = snapshot.muted
  state.isMuted = snapshot.muted
  if (snapshot.playing) play()
  else pause()
}

function openFullscreen() {
  if (!videoEl) return

  const selected = videoSources.value[0]
  const src = videoEl.currentSrc || (selected && resolvedMedia(selected)) || selected
  if (!src) return

  const snapshot = playbackSnapshot()
  videoEl.pause()
  bus.emit('p6-fullscreen-open', {
    key: playbackKey,
    src,
    fallbackSrc: selected && selected !== src ? selected : undefined,
    poster: videoEl.poster,
    ...snapshot
  })
}

function onFullscreenClose(payload: any) {
  if (!payload || payload.key !== playbackKey) return
  nextTick(() =>
    applyPlaybackSnapshot({ time: payload.time, muted: payload.muted, playing: payload.playing })
  )
}

watch(quality, () => { nextTick(announceReady) })
onMounted(() => {
  bus.on(EVENT_KEY.SINGLE_CLICK_BROADCAST, activateMedia)
  bus.on('p6-fullscreen-close', onFullscreenClose)
  const saved = readPlayerState(playbackKey)
  if (saved) {
    nextTick(() => {
      const video = videoEl as any
      if (!video) return
      if (video.readyState >= 1) applyPlaybackSnapshot(saved)
      else video.addEventListener('loadedmetadata', () => applyPlaybackSnapshot(saved), { once: true })
    })
  }
  if (props.item.image && imageEl.value?.complete && imageEl.value?.naturalWidth) mediaLoaded()
})
onUnmounted(() => {
  savePlayerState(playbackKey, playbackSnapshot())
  bus.off(EVENT_KEY.SINGLE_CLICK_BROADCAST, activateMedia)
  bus.off('p6-fullscreen-close', onFullscreenClose)
})

provide(
  'isPlaying',
  computed(() => isPlaying)
)
provide(
  'isMuted',
  computed(() => state.isMuted)
)
provide(
  'position',
  computed(() => props.position)
)
provide(
  'item',
  computed(() => props.item)
)

const videoEl = $ref<HTMLVideoElement>()
const progressEl = $ref<HTMLDivElement>()
let state = reactive({
  loading: false,
  paused: false,
  isMuted: window.isMuted,
  status: props.isPlay ? SlideItemPlayStatus.Play : SlideItemPlayStatus.Pause,
  duration: 0,
  step: 0,
  currentTime: -1,
  playX: 0,
  start: { x: 0 },
  last: { x: 0, time: 0 },
  height: 0,
  width: 0,
  isMove: false,
  ignoreWaiting: false, //忽略waiting事件。因为改变进度会触发waiting事件，烦的一批
  test: [1, 2],
  localItem: props.item,
  progressBarRect: {
    height: 0,
    width: 0
  },
  videoScreenHeight: 0,
  naturalWidth: 0,
  naturalHeight: 0,
  commentVisible: false
})
const poster = $computed(() => {
  const source = props.item.video.poster ?? props.item.video.cover.url_list[0]
  return cachedMediaUrl(source) || _checkImgUrl(source)
})
// 需要按原尺寸完整显示的大视频：任一方向超过视口，才显示「横屏全屏」按钮。
// 竖屏小视频（两个方向都不超过视口）不显示。
const isLargeVideo = computed(() => {
  if (props.item.image) return false
  const width = state.naturalWidth || Number(props.item.video?.width) || 0
  const height = state.naturalHeight || Number(props.item.video?.height) || 0
  if (!width || !height) return false
  const viewportWidth = document.body.clientWidth || window.innerWidth || 0
  const viewportHeight = document.body.clientHeight || window.innerHeight || 0
  return width > viewportWidth || height > viewportHeight
})
const durationStyle = $computed(() => {
  return { width: state.playX + 'px' }
})
const isPlaying = $computed(() => {
  return state.status === SlideItemPlayStatus.Play
})
const positionName = $computed(() => {
  return 'item-' + Object.values(props.position).join('-')
})
const progressClass = $computed(() => {
  if (state.isMove) {
    return 'move'
  } else {
    return isPlaying ? '' : 'stop'
  }
})

// 切换画质时换源，保住播放位置与静音状态
watch(quality, (value) => {
  if (props.item.image) return // Each gallery image has its own quality URLs.
  const url = props.item.quality?.[value]
  if (!url) return
  // 该作品两种画质指向同一个文件时不用重新加载
  if (videoEl && videoEl.currentSrc === url) return
  const lists: any[] = []
  if (props.item.video?.play_addr?.url_list) lists.push(props.item.video.play_addr.url_list)
  lists.forEach((list) => {
    if (Array.isArray(list) && list.length) list[0] = url
  })
  if (!videoEl) return
  const position = videoEl.currentTime
  const wasPlaying = !videoEl.paused
  const wasMuted = videoEl.muted
  videoEl.src = resolvedMedia(url) || ''
  videoEl.muted = wasMuted
  videoEl.load()
  videoEl.addEventListener(
    'loadedmetadata',
    () => {
      videoEl.muted = wasMuted
      try {
        videoEl.currentTime = position
      } catch (error) {
        // 新源长度不足时忽略定位失败
      }
      if (wasPlaying) videoEl.play().catch(() => {})
    },
    { once: true }
  )
})

onMounted(() => {
  // console.log('video', this.localItem.aweme_id)
  // console.log(this.commentVisible)
  state.height = document.body.clientHeight
  state.width = document.body.clientWidth
  if (!videoEl) return
  videoEl.currentTime = 0
  let fun = (e) => {
    state.currentTime = Math.ceil(e.target.currentTime)
    state.playX = (state.currentTime - 1) * state.step
  }
  videoEl.addEventListener('loadedmetadata', () => {
    if (!videoEl) return
    // 真实像素尺寸用于判断是否需要「按原尺寸完整显示」。
    state.naturalWidth = videoEl.videoWidth
    state.naturalHeight = videoEl.videoHeight
    if (!progressEl) return
    state.videoScreenHeight = videoEl.videoHeight / (videoEl.videoWidth / state.width)
    state.duration = videoEl.duration
    state.progressBarRect = progressEl.getBoundingClientRect()
    state.step = state.progressBarRect.width / Math.floor(state.duration)
    videoEl.addEventListener('timeupdate', fun)
  })

  let eventTester = (e, t: string) => {
    videoEl.addEventListener(
      e,
      () => {
        // console.log('eventTester', e, state.item.aweme_id)
        if (e === 'playing') state.loading = false
        if (e === 'waiting') {
          if (!state.paused && !state.ignoreWaiting) {
            state.loading = true
          }
        }
        let s = false
        if (s) {
          console.log(e, t)
        }
      },
      false
    )
  }

  // eventTester("loadstart", '客户端开始请求数据'); //客户端开始请求数据
  // eventTester("abort", '客户端主动终止下载（不是因为错误引起）'); //客户端主动终止下载（不是因为错误引起）
  // eventTester("loadstart", '客户端开始请求数据'); //客户端开始请求数据
  // eventTester("progress", '客户端正在请求数据'); //客户端正在请求数据
  // // eventTester("suspend", '延迟下载'); //延迟下载
  // eventTester("abort", '客户端主动终止下载（不是因为错误引起），'); //客户端主动终止下载（不是因为错误引起），
  // eventTester("error", '请求数据时遇到错误'); //请求数据时遇到错误
  // eventTester("stalled", '网速失速'); //网速失速
  // eventTester("play", 'play()和autoplay开始播放时触发'); //play()和autoplay开始播放时触发
  // eventTester("pause", 'pause()触发'); //pause()触发
  // eventTester("loadedmetadata", '成功获取资源长度'); //成功获取资源长度
  // eventTester("loadeddata"); //
  eventTester('waiting', '等待数据，并非错误') //等待数据，并非错误
  eventTester('playing', '开始回放') //开始回放
  // eventTester("canplay", '/可以播放，但中途可能因为加载而暂停'); //可以播放，但中途可能因为加载而暂停
  // eventTester("canplaythrough", '可以播放，歌曲全部加载完毕'); //可以播放，歌曲全部加载完毕
  // eventTester("seeking", '寻找中'); //寻找中
  // eventTester("seeked", '寻找完毕'); //寻找完毕
  // // eventTester("timeupdate",'播放时间改变'); //播放时间改变
  // eventTester("ended", '播放结束'); //播放结束
  // eventTester("ratechange", '播放速率改变'); //播放速率改变
  // eventTester("durationchange", '资源长度改变'); //资源长度改变
  // eventTester("volumechange", '音量改变'); //音量改变

  // console.log('mounted')
  // bus.off('singleClickBroadcast')
  bus.on(EVENT_KEY.SINGLE_CLICK_BROADCAST, click)
  bus.on(EVENT_KEY.DIALOG_MOVE, onDialogMove)
  bus.on(EVENT_KEY.DIALOG_END, onDialogEnd)
  bus.on(EVENT_KEY.OPEN_COMMENTS, onOpenComments)
  bus.on(EVENT_KEY.CLOSE_COMMENTS, onCloseComments)
  bus.on(EVENT_KEY.OPEN_SUB_TYPE, onOpenSubType)
  bus.on(EVENT_KEY.CLOSE_SUB_TYPE, onCloseSubType)

  bus.on(EVENT_KEY.REMOVE_MUTED, removeMuted)
})

onUnmounted(() => {
  // console.log('unmounted')
  bus.off(EVENT_KEY.SINGLE_CLICK_BROADCAST, click)
  bus.off(EVENT_KEY.DIALOG_MOVE, onDialogMove)
  bus.off(EVENT_KEY.DIALOG_END, onDialogEnd)
  bus.off(EVENT_KEY.OPEN_COMMENTS, onOpenComments)
  bus.off(EVENT_KEY.CLOSE_COMMENTS, onCloseComments)
  bus.off(EVENT_KEY.OPEN_SUB_TYPE, onOpenSubType)
  bus.off(EVENT_KEY.CLOSE_SUB_TYPE, onCloseSubType)
  bus.off(EVENT_KEY.REMOVE_MUTED, removeMuted)
})

function removeMuted() {
  state.isMuted = false
}

function onOpenSubType() {
  state.commentVisible = true
}

function onCloseSubType() {
  state.commentVisible = false
}

function onDialogMove({ tag, e }) {
  if (state.commentVisible && tag === 'comment') {
    _css(videoEl, 'transition-duration', `0ms`)
    _css(videoEl, 'height', `calc(var(--vh, 1vh) * 30 + ${e}px)`)
  }
}

function onDialogEnd({ tag, isClose }) {
  if (state.commentVisible && tag === 'comment') {
    console.log('isClose', isClose)
    _css(videoEl, 'transition-duration', `300ms`)
    if (isClose) {
      state.commentVisible = false
      _css(videoEl, 'height', '100%')
    } else {
      _css(videoEl, 'height', 'calc(var(--vh, 1vh) * 30)')
    }
  }
}

function onOpenComments(id) {
  if (id === props.item.aweme_id) {
    _css(videoEl, 'transition-duration', `300ms`)
    _css(videoEl, 'height', 'calc(var(--vh, 1vh) * 30)')
    state.commentVisible = true
  }
}

function onCloseComments() {
  if (state.commentVisible) {
    _css(videoEl, 'transition-duration', `300ms`)
    _css(videoEl, 'height', '100%')
    state.commentVisible = false
  }
}

function click({ uniqueId, index, type }) {
  if (props.position.uniqueId === uniqueId && props.position.index === index) {
    if (type === EVENT_KEY.ITEM_TOGGLE) {
      if (props.isLive) {
        pause()
        bus.emit(EVENT_KEY.NAV, {
          path: '/home/live',
          query: { id: props.item.aweme_id }
        })
      } else {
        if (state.status === SlideItemPlayStatus.Play) {
          pause()
        } else {
          play()
        }
      }
    }
    if (type === EVENT_KEY.ITEM_STOP) {
      videoEl.currentTime = 0
      state.ignoreWaiting = true
      pause()
      setTimeout(() => (state.ignoreWaiting = false), 300)
    }
    if (type === EVENT_KEY.ITEM_PLAY) {
      videoEl.currentTime = 0
      state.ignoreWaiting = true
      play()
      setTimeout(() => (state.ignoreWaiting = false), 300)
    }
  }
}

function play() {
  state.status = SlideItemPlayStatus.Play
  if (!videoEl) return
  videoEl.volume = 1
  videoEl.play().catch(() => {
    state.status = SlideItemPlayStatus.Pause
  })
}

function pause() {
  state.status = SlideItemPlayStatus.Pause
  if (!videoEl) return
  videoEl.pause()
}

function touchstart(e) {
  _stopPropagation(e)
  state.start.x = e.touches[0].pageX
  state.last.x = state.playX
  state.last.time = state.currentTime
}

function touchmove(e) {
  // console.log('move',e)
  _stopPropagation(e)
  state.isMove = true
  pause()
  let dx = e.touches[0].pageX - state.start.x
  state.playX = state.last.x + dx
  state.currentTime = state.last.time + Math.ceil(Math.ceil(dx) / state.step)
  if (state.currentTime <= 0) state.currentTime = 0
  if (state.currentTime >= state.duration) state.currentTime = state.duration
}

function touchend(e) {
  // console.log('end', e)
  _stopPropagation(e)
  if (isPlaying) return
  setTimeout(() => (state.isMove = false), 1000)
  videoEl.currentTime = state.currentTime
  play()
}
</script>

<style scoped lang="less">
.video-wrapper {
  position: relative;
  font-size: 14rem;
  width: 100%;
  height: 100%;
  text-align: center;

  video {
    max-width: 100%;
    height: 100%;
    transition:
      height,
      margin-top 0.3s;
    //background: black;
    /*position: absolute;*/
  }

  .float {
    position: absolute;
    left: 0;
    top: 0;
    height: 100%;
    width: 100%;

    .normal {
      position: absolute;
      bottom: 0;
      width: 100%;
      transition: all 0.3s;

      .comment-status {
        display: flex;
        align-items: center;

        .comment {
          .type-comment {
            display: flex;
            background: rgb(130, 21, 44);
            border-radius: 50px;
            padding: 3px;
            margin-bottom: 20px;

            .avatar {
              width: 36px;
              height: 36px;
              border-radius: 50%;
            }

            .right {
              margin: 0 10px;
              color: var(--second-text-color);

              .name {
                margin-right: 10px;
              }

              .text {
                color: white;
              }
            }
          }

          .loveds {
          }

          .type-loved {
            width: 40px;
            height: 40px;
            position: relative;
            margin-bottom: 20px;
            animation: test 1s;
            animation-delay: 0.5s;

            .avatar {
              width: 36px;
              height: 36px;
              border-radius: 50%;
            }

            .loved {
              position: absolute;
              bottom: 0;
              left: 20px;
              width: 10px;
              height: 10px;
              background: red;
              padding: 3px;
              border-radius: 50%;
              border: 2px solid white;
            }
          }

          @keyframes test {
            from {
              display: block;
              transform: translate3d(0, 0, 0);
            }
            to {
              display: none;
              transform: translate3d(0, -60px, 0);
            }
          }
        }
      }
    }

    .progress {
      z-index: 10;
      @w: 90%;
      position: absolute;
      bottom: -1rem;
      height: 10rem;
      left: calc((100% - @w) / 2);
      width: @w;
      display: flex;
      align-items: flex-end;
      margin-bottom: 2rem;

      .time {
        position: absolute;
        z-index: 9;
        font-size: 24px;
        bottom: 50px;
        left: 0;
        right: 0;
        color: white;
        text-align: center;

        .duration {
          color: darkgray;
        }
      }

      @radius: 10rem;

      @h: 2rem;
      @tr: height 0.3s;

      .bg {
        transition: @tr;
        position: absolute;
        width: 100%;
        height: @h;
        background: #4f4f4f;
        border-radius: @radius;
      }

      @p: 50px;

      .progress-line {
        transition: @tr;
        height: calc(@h + 0.5rem);
        width: @p;
        border-radius: @radius 0 0 @radius;
        background: #777777;
        z-index: 1;
      }

      .point {
        transition: all 0.2s;
        width: @h+2;
        height: @h+2;
        border-radius: 50%;
        background: gray;
        z-index: 2;
        transform: translate(-1rem, 1rem);
      }
    }

    & .move {
      @h: 10rem;

      .bg {
        height: @h;
        background: var(--active-main-bg);
      }

      .progress-line {
        height: @h;
        background: var(--second-text-color);
      }

      .point {
        width: @h+2;
        height: @h+2;
        background: white;
      }
    }

    & .stop {
      @h: 4rem;

      .bg {
        height: @h;
      }

      .progress-line {
        height: @h;
        background: white;
      }

      .point {
        width: @h+2;
        height: @h+2;
        background: white;
      }
    }
  }
}

.living {
  position: absolute;
  left: 50%;
  font-size: 18rem;
  border-radius: 50rem;
  border: 1px solid #e0e0e0;
  padding: 15rem 20rem;
  line-height: 1;
  color: white;
  top: 70%;
  transform: translate(-50%, -50%);
}

/* 图片作品：长图按比例分级。纵图滚纵向、横图滚横向、普通比例 contain 居中。 */
.p6-image-scroll {
  position: absolute;
  left: 0;
  top: 0;
  width: 100%;
  height: 100%;
  display: flex;
  align-items: center;
  justify-content: center;
  overflow: hidden;
  scrollbar-width: none;
  -ms-overflow-style: none;

  &::-webkit-scrollbar {
    display: none;
    width: 0;
    height: 0;
  }

  &.is-vertical {
    overflow-y: auto;
    align-items: safe center;
  }

  &.is-horizontal {
    overflow-x: auto;
    justify-content: flex-start;
  }
}

.video-wrapper.has-native-image {
  touch-action: none;
}

.p6-image-scroll.is-panorama {
  background: #000;
}

.p6-image-scroll.is-native {
  overflow: hidden;
  touch-action: none;

  .p6-image {
    position: absolute;
    top: 50%;
    left: 50%;
    max-width: none;
    max-height: none;
    object-fit: fill;
  }
}

.p6-fit-hint {
  position: absolute;
  top: calc(var(--home-header-height) + 14rem);
  left: 50%;
  z-index: 5;
  transform: translateX(-50%);
  padding: 4rem 10rem;
  font-size: 12rem;
  color: var(--second-text-color);
  background: var(--color-share-bg);
  pointer-events: none;
  white-space: nowrap;
}

.p6-image {
  &.is-vertical {
    width: 100%;
    height: auto;
    max-width: none;
    max-height: none;
  }

  &.is-horizontal {
    width: auto;
    height: 100%;
    max-width: none;
    max-height: none;
  }

  &.is-contain {
    width: auto;
    height: auto;
    max-width: 100%;
    max-height: 100%;
    object-fit: contain;
  }
}

/* 图片手势进行中：工具栏/描述/进度条不参与命中，避免松手时误触发它们的 v-click。
   这些节点属于子组件，必须用 :deep 才能命中。 */
.video-wrapper.is-dragging {
  :deep(.float .toolbar),
  :deep(.float .item-desc),
  :deep(.float .progress),
  :deep(.float .living) {
    pointer-events: none;
  }
}

/* 多图作品的分段进度条：顶栏下方，左右 12px，尺寸沿用项目里的进度条。 */
.p6-segments {
  position: absolute;
  top: calc(var(--home-header-height) + 4rem);
  left: 12rem;
  right: 12rem;
  z-index: 3;
  display: flex;
  gap: 2rem;
  pointer-events: none;

  .p6-segment {
    flex: 1;
    height: 3rem;
    padding: 0;
    border: 0;
    border-radius: 10rem;
    position: relative;
    pointer-events: auto;
    cursor: pointer;

    
    background: rgba(255, 255, 255, 0.35);
    overflow: hidden;

    .p6-segment-fill {
      display: block;
      width: 0;
      height: 100%;
      background: white;
      border-radius: inherit;
    }

    &.played .p6-segment-fill {
      width: 100%;
    }
  }
}

</style>
