<script setup lang="tsx">
import { createApp, onBeforeUnmount, onMounted, reactive, ref, render as vueRender, watch } from 'vue'
import {
  getSlideOffset,
  slideInit,
  slideReset,
  slideTouchEnd,
  slideTouchMove,
  slideTouchStart
} from '@/utils/slide'
import { SlideType } from '@/utils/const_var'
import SlideItem from '@/components/slide/SlideItem.vue'
import bus, { EVENT_KEY } from '../../utils/bus'
import Loading from '@/components/Loading.vue'
import { useBaseStore } from '@/store/pinia'
import { _css } from '@/utils/dom'
import { createMediaPrefetcher } from '@/p6/prefetch'
import { quality, qualityUrl } from '@/p6/quality'

const props = defineProps({
  index: {
    type: Number,
    default: () => {
      return -1
    }
  },
  render: {
    type: Function,
    default: () => {
      return null
    }
  },
  list: {
    type: Array,
    default: () => {
      return []
    }
  },
  //页面中同时存在多少个SlideItem
  virtualTotal: {
    type: Number,
    default: () => 5
  },
  name: {
    type: String,
    default: () => ''
  },
  uniqueId: {
    type: String,
    default: () => ''
  },
  loading: {
    type: Boolean,
    default: () => false
  },
  active: {
    type: Boolean,
    default: () => false
  }
})
const emit = defineEmits(['update:index', 'loadMore', 'refresh'])

const appInsMap = new Map()
const itemClassName = 'slide-item'
const slideListEl = ref<HTMLDivElement>(null)
const state = reactive({
  judgeValue: 20,
  type: SlideType.VERTICAL_INFINITE,
  name: props.name,
  localIndex: props.index,
  needCheck: true,
  next: false,
  isDown: false,
  start: { x: 0, y: 0, time: 0 },
  move: { x: 0, y: 0 },
  wrapper: { width: 0, height: 0, childrenLength: 0 }
})
const baseStore = useBaseStore()
const mediaPrefetch = createMediaPrefetcher()
let readyIndex = -1
let readyItem

function preloadUpcoming() {
  if (!props.active || readyIndex !== state.localIndex || readyItem !== props.list[state.localIndex]) return
  const upcoming = props.list.slice(state.localIndex + 1, state.localIndex + 4)
  const previews = upcoming.map((item: any) => item.image ? qualityUrl(item) : item.video?.poster)
  const nextVideo = upcoming.find((item: any) => !item.image)
  void mediaPrefetch.warm(previews, qualityUrl(nextVideo))
  if (props.list.length - state.localIndex <= 4 && !props.loading) emit('loadMore')
}

function mediaReady(event) {
  if (event.uniqueId !== props.uniqueId || event.index !== state.localIndex) return
  readyIndex = state.localIndex
  readyItem = props.list[state.localIndex]
  preloadUpcoming()
}

bus.on('p6-media-ready', mediaReady)
watch(() => props.list.length, preloadUpcoming)
watch(quality, () => {
  readyIndex = -1
  mediaPrefetch.stop()
}, { flush: 'sync' })
watch(() => props.active, active => { if (!active) mediaPrefetch.stop() })
document.addEventListener('visibilitychange', visibilityChanged)
function visibilityChanged() {
  if (document.hidden) mediaPrefetch.stop()
  else preloadUpcoming()
}

watch(
  () => props.list,
  (newVal, oldVal) => {
    // console.log('watch-list', newVal.length, oldVal.length, newVal)
    //新数据长度小于老数据长度，说明是刷新
    if (newVal.length <= oldVal.length) {
      insertContent()
    } else {
      //没数据就直接插入
      if (oldVal.length === 0) {
        insertContent()
      } else {
        // 走到这里，说明是通过接口加载了下一页的数据，
        // 为了在用户快速滑动时，无需频繁等待请求接口加载数据，给用户更好的使用体验
        // 这里额外加载3条数据。所以此刻，html里面有原本的5个加新增的3个，一共8个dom
        // 用户往下滑动时只删除前面多余的dom，等滑动到临界值（virtualTotal/2+1）时，再去执行新增逻辑
        // let lastSlideItem = slideListEl.value.querySelector(`.${itemClassName}:last-child`)
        // let top = _css(lastSlideItem, 'top')
        // let newListStartIndex = Number(lastSlideItem.getAttribute('data-index')) + 1
        // // console.log('newListStartIndex', newListStartIndex)
        // newVal.slice(newListStartIndex, newListStartIndex + 3).map((item, index) => {
        //   let el = getInsEl(item, newListStartIndex + index)
        //   //这里必须要设置个top值，不然会把前面的条目给覆盖掉
        //   //2022-3-27，这里不用计算，直接用已用slide-item最后一条的top值，
        //   //因为有一条情况：当滑动最后一条和二条的时候top值不会继续加。此时新增的数据如果还
        //   // 计算top值的，会和前面的对不上
        //   _css(el, 'top', top)
        //   slideListEl.value.appendChild(el)
        //   state.wrapper.childrenLength++
        // })
      }
    }
  }
)

watch(
  () => props.index,
  (newVal) => {
    state.localIndex = newVal
    // console.log('watch-index', newVal, oldVal)
    if (!props?.list?.length) return
    // 父组件强行改变指定可见节点，比如合集中跳转到指定集等
    if (
      slideListEl.value &&
      slideListEl.value?.innerHTML &&
      state.localIndex < props?.list?.length
    ) {
      let startIndex = slideListEl.value
        .querySelector(`.${itemClassName}:first-child`)
        .getAttribute('data-index')

      let endIndex = slideListEl.value
        .querySelector(`.${itemClassName}:last-child`)
        .getAttribute('data-index')

      if (
        state.localIndex >= (startIndex as any) * 1 &&
        state.localIndex <= (endIndex as any) * 1
      ) {
        // 在可见范围内

        if (state.isDown) touchEnd({})
        else slideReset({}, slideListEl.value, state)
      } else {
        // 不在可见范围内
        insertContent()
      }
    }
  }
)

/**
 * 滑动
 */
watch(
  () => state.localIndex,
  (newVal, oldVal) => {
    readyIndex = -1
    mediaPrefetch.stop()
    sendPlayback(oldVal, EVENT_KEY.ITEM_STOP)
    if (props.active) {
      bus.emit(EVENT_KEY.CURRENT_ITEM, props.list[newVal])
      sendPlayback(newVal, EVENT_KEY.ITEM_PLAY)
    }
  }
)

function sendPlayback(index: number, type: string) {
  bus.emit(EVENT_KEY.SINGLE_CLICK_BROADCAST, { uniqueId: props.uniqueId, index, type })
}

watch(() => props.active, active => {
  if (active && !props.list.length) return emit('refresh')
  if (active) bus.emit(EVENT_KEY.CURRENT_ITEM, props.list[state.localIndex])
  sendPlayback(state.localIndex, active ? EVENT_KEY.ITEM_PLAY : EVENT_KEY.ITEM_STOP)
}, { immediate: true, flush: 'sync' })

onMounted(() => {
  slideInit(slideListEl.value, state)
  insertContent()
  observer = new ResizeObserver(() => {
    slideInit(slideListEl.value, state)
    insertContent()
  })
  observer.observe(slideListEl.value)
})

let observer
onBeforeUnmount(() => {
  mediaPrefetch.stop()
  bus.off('p6-media-ready', mediaReady)
  document.removeEventListener('visibilitychange', visibilityChanged)
  observer?.disconnect()
  clearSlides()
})

function clearSlides() {
  for (const instance of appInsMap.values()) instance.unmount()
  appInsMap.clear()
}

/**
 * 插入SlideItem
 */
function insertContent() {
  if (!props.list.length) return
  //清空SlideList
  clearSlides()
  slideListEl.value.replaceChildren()
  let half = parseInt((props.virtualTotal / 2).toString()) //虚拟列表的一半
  //因为我们只渲染 props.virtualTotal 条数据到dom中，并且当前index有可能不是0，所以需要计算出起始下标和结束下标
  let start = 0
  if (state.localIndex > half) {
    start = state.localIndex - half
  }
  let end = start + props.virtualTotal
  if (end >= props.list.length) {
    end = props.list.length
    start = end - props.virtualTotal
  }
  if (start < 0) start = 0

  // console.log('start', start, end)
  //插入start到end范围内的数据到dom中
  props.list.slice(start, end).map((item, index) => {
    let el = getInsEl(item, start + index, start + index === state.localIndex)
    slideListEl.value.appendChild(el)
  })

  //设置SlideList的偏移量
  _css(
    slideListEl.value,
    'transform',
    `translate3d(0px,${getSlideOffset(state, slideListEl.value)}px,  0px)`
  )

  //因为index有可能不是0，所以要设置Item的top偏移量
  if (state.localIndex > 2 && props.list.length > 5) {
    let list = slideListEl.value.querySelectorAll(`.${itemClassName}`)
    list.forEach((item) => {
      if (list.length - state.localIndex > 2) {
        _css(item, 'top', (state.localIndex - 2) * state.wrapper.height)
      } else {
        _css(item, 'top', start * state.wrapper.height)
      }
    })
  }
  state.wrapper.childrenLength = slideListEl.value.children.length
  // console.log('list[state.localIndex]',list[state.localIndex])
  bus.emit(EVENT_KEY.CURRENT_ITEM, props.list[state.localIndex])
}

function dislike() {
  // let currentItem = $(slideListEl.value).find(`.${itemClassName}[data-index=${state.localIndex}]`)
  // let replaceItem = getInsEl(item, state.localIndex, true)
  // $(replaceItem).css('top', currentItem.css('top'))
  // currentItem.replaceWith(replaceItem)
}

defineExpose({ dislike })

/**
 * 获取Vue组件渲染之后的dom元素
 * @param item
 * @param index
 * @param play
 */
function getInsEl(item, index, play = false) {
  // console.log('index', cloneDeep(item), index, play)
  let slideVNode = props.render(item, index, play && props.active, props.uniqueId)
  const parent = document.createElement('div')
  //TODO 打包到线上时用这个，这个在开发时任何修改都会刷新页面
  if (import.meta.env.PROD) {
    parent.classList.add('slide-item')
    parent.setAttribute('data-index', index)
    //将Vue组件渲染到一个div上
    vueRender(slideVNode, parent)
    appInsMap.set(index, {
      unmount: () => {
        vueRender(null, parent)
        parent.remove()
      }
    })
    return parent
  } else {
    //创建一个新的Vue实例，并挂载到一个div上
    const app = createApp({
      render() {
        return <SlideItem data-index={index}>{slideVNode}</SlideItem>
      }
    })
    const ins = app.mount(parent)
    appInsMap.set(index, app)
    return ins.$el
  }
}

function fullscreenOverlayOpen() {
  return Boolean(document.querySelector('[data-p6-fullscreen-page]'))
}

// 纵向翻页保留视频区域的滑动（上滑切作品）；仅全屏 overlay 打开时整体禁用。
function touchStart(e) {
  if (fullscreenOverlayOpen()) return
  if (e.target.closest('a, button, input, textarea, .progress')) return
  slideTouchStart(e, slideListEl.value, state)
}

function touchMove(e) {
  if (fullscreenOverlayOpen()) return
  slideTouchMove(e, slideListEl.value, state, canNext)
}

function touchEnd(e) {
  if (fullscreenOverlayOpen()) return
  if (!state.isDown) return
  let isNext = state.move.y < 0
  if (
    state.localIndex === 0 &&
    !isNext &&
    state.move.y > baseStore.homeRefresh + baseStore.judgeValue
  ) {
    emit('refresh')
  }
  slideTouchEnd(e, state, canNext, (isNext) => {
    let half = parseInt((props.virtualTotal / 2).toString()) //虚拟列表的一半
    if (props.list.length > props.virtualTotal) {
      //手指往上滑(即列表展示下一条内容)
      if (isNext) {
        //删除最前面的 `dom` ，然后在最后面添加一个 `dom`
        if (state.localIndex > props.list.length - props.virtualTotal && state.localIndex > half) {
          emit('loadMore')
        }

        // console.log('props.list.length', props.list.length, state.localIndex)
        if (state.localIndex > half && state.localIndex < props.list.length - half) {
          let addItemIndex = state.localIndex + half
          let res = slideListEl.value.querySelector(
            `.${itemClassName}[data-index='${addItemIndex}']`
          )
          if (!res) {
            slideListEl.value.appendChild(getInsEl(props.list[addItemIndex], addItemIndex))
          }

          let index = slideListEl.value
            .querySelector(`.${itemClassName}:first-child`)
            .getAttribute('data-index')
          appInsMap.get(Number(index)).unmount()

          slideListEl.value.querySelectorAll(`.${itemClassName}`).forEach((item) => {
            _css(item, 'top', (state.localIndex - half) * state.wrapper.height)
          })
        }
      } else {
        //删除最后面的 `dom` ，然后在最前面添加一个 `dom`
        if (state.localIndex >= half && state.localIndex < props.list.length - (half + 1)) {
          let addIndex = state.localIndex - half
          if (addIndex >= 0) {
            let res = slideListEl.value.querySelector(`.${itemClassName}[data-index='${addIndex}']`)
            if (!res) {
              slideListEl.value.prepend(getInsEl(props.list[addIndex], addIndex))
            }
          }
          let index = slideListEl.value
            .querySelector(`.${itemClassName}:last-child`)
            .getAttribute('data-index')
          appInsMap.get(Number(index)).unmount()

          slideListEl.value.querySelectorAll(`.${itemClassName}`).forEach((item) => {
            _css(item, 'top', (state.localIndex - half) * state.wrapper.height)
          })
        }
      }
      state.wrapper.childrenLength = slideListEl.value.children.length
    }
  })
  slideReset(e, slideListEl.value, state, emit)
}

function canNext(state, isNext: boolean) {
  return !(
    (state.localIndex === 0 && !isNext) ||
    (state.localIndex === props.list.length - 1 && isNext)
  )
}
</script>

<template>
  <div class="slide slide-infinite">
    <Loading v-if="props.loading && props.list.length === 0" />
    <div
      class="slide-list flex-direction-column"
      ref="slideListEl"
      @pointerdown="touchStart"
      @pointermove="touchMove"
      @pointerup="touchEnd"
      @pointercancel="touchEnd"
    >
      <slot></slot>
    </div>
  </div>
</template>
