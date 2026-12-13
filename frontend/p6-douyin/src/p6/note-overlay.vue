<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { loadWorkNotes, noteImageFrame, type WorkNote } from './note-data'

const props = defineProps<{
  endpoint?: string
  md5?: string
  image?: HTMLImageElement
  active: boolean
  geometry?: string
}>()
const emit = defineEmits<{ reading: [value: boolean] }>()
const layer = ref<HTMLElement>()
const notes = ref<WorkNote[]>([])
const enabled = ref(true)
const selected = ref<number | null>(null)
const size = ref({ width: 1, height: 1 })
const frame = ref({ left: 0, top: 0, width: 0, height: 0 })
const opened = computed(() => notes.value.find(note => note.id === selected.value))
let abort: AbortController | undefined
let timer: ReturnType<typeof setTimeout> | undefined
let resize: ResizeObserver | undefined
let parent: HTMLElement | null = null
let version = 0
let attempts = 0

function measure() {
  const image = props.image
  if (!image || !parent || !size.value.width || !size.value.height) return
  frame.value = noteImageFrame(image.getBoundingClientRect(), parent.getBoundingClientRect(), size.value, getComputedStyle(image).objectFit)
}

function noteStyle(note: WorkNote) {
  return { left: frame.value.left + note.x / size.value.width * frame.value.width + 'px',
    top: frame.value.top + note.y / size.value.height * frame.value.height + 'px',
    width: note.width / size.value.width * frame.value.width + 'px',
    height: note.height / size.value.height * frame.value.height + 'px' }
}

function stop() {
  version++
  abort?.abort()
  clearTimeout(timer)
}

async function load(current: number) {
  if (!props.endpoint || !props.active || document.hidden || current !== version || attempts++ >= 10) return
  try {
    const data = await loadWorkNotes(props.endpoint, props.md5, abort!.signal)
    if (current !== version) return
    notes.value = data.notes
    size.value = { width: data.width, height: data.height }
    if (!notes.value.some(note => note.id === selected.value)) selected.value = null
    await nextTick()
    measure()
    if (data.pending) timer = setTimeout(() => { void load(current) }, 2000)
  } catch { /* An unavailable upstream must not interrupt browsing cached work. */ }
}

function observe() {
  resize?.disconnect()
  parent?.removeEventListener('scroll', measure, true)
  parent = layer.value?.parentElement || null
  if (props.image && props.active && parent) {
    resize = new ResizeObserver(measure)
    resize.observe(props.image)
    resize.observe(parent)
    parent.addEventListener('scroll', measure, true)
    measure()
  }
}

function start() {
  stop()
  attempts = 0
  if (!props.active || document.hidden) return
  abort = new AbortController()
  void load(version)
}
watch(() => [props.endpoint, props.md5], () => {
  notes.value = []
  selected.value = null
  start()
})
watch(() => props.active, active => {
  if (!active) selected.value = null
  observe()
  start()
})
watch(() => props.image, observe)
watch(() => props.geometry, measure, { flush: 'post' })
watch(selected, value => emit('reading', value !== null))
watch(enabled, value => { if (!value) selected.value = null })
onMounted(() => {
  observe()
  start()
  window.addEventListener('resize', measure)
  document.addEventListener('visibilitychange', start)
})
onBeforeUnmount(() => {
  stop()
  resize?.disconnect()
  parent?.removeEventListener('scroll', measure, true)
  window.removeEventListener('resize', measure)
  document.removeEventListener('visibilitychange', start)
  emit('reading', false)
})
</script>

<template>
  <div ref="layer" class="p6-note-layer">
    <template v-if="active && notes.length">
      <button class="p6-note-toggle card" :aria-pressed="enabled" aria-label="显示或隐藏译注" @click.stop="enabled = !enabled" @pointerdown.stop @pointerup.stop>
        译注 {{ notes.length }}
      </button>
      <template v-if="enabled && frame.width">
        <button v-for="(note, index) in notes" :key="note.id" class="p6-note-box" :style="noteStyle(note)"
          :data-note-id="note.upstream_id || note.id" :aria-label="'查看图注 ' + (index + 1)" :aria-expanded="selected === note.id"
          @click.stop="selected = note.id" @pointerdown.stop @pointermove.stop @pointerup.stop>
        </button>
      </template>
      <section v-if="opened" class="p6-note-body card" role="dialog" aria-label="作品译注" @pointerdown.stop @pointermove.stop @pointerup.stop @click.stop>
        <button class="p6-note-close" aria-label="关闭译注" @click="selected = null">×</button>
        <div class="f14" v-html="opened.html"></div>
      </section>
    </template>
  </div>
</template>

<style scoped>
.p6-note-layer { position: absolute; inset: 0; z-index: 4; pointer-events: none; overflow: hidden; }
.p6-note-layer button, .p6-note-body { pointer-events: auto; color: inherit; }
.p6-note-toggle { position: absolute; top: 56rem; left: 10rem; padding: 6rem 10rem; font-size: 12rem; background: var(--color-share-bg); border: 0; }
.p6-note-box { position: absolute; padding: 0; border: 1rem solid currentColor; background: var(--mask-lightgray); cursor: pointer; }
.p6-note-box:focus-visible { outline: 2rem solid var(--primary-btn-color); }
.p6-note-body { position: absolute; left: 10rem; right: 70rem; bottom: 90rem; max-height: 40%; overflow: auto; overscroll-behavior: contain; padding: 14rem; background: var(--color-share-bg); font-size: 14rem; line-height: 1.5; }
.p6-note-close { float: right; margin: -4rem -4rem 4rem 10rem; padding: 4rem 8rem; font-size: 20rem; border: 0; background: transparent; }
.p6-note-body :deep(a) { color: inherit; text-decoration: underline; }
.p6-note-body :deep(p) { margin: 0 0 6rem; }
</style>
