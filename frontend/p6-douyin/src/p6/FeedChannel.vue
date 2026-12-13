<template>
  <SlideItem style="background: #000">
    <SlideVerticalInfinite
      v-love="uniqueId"
      :id="uniqueId"
      :unique-id="uniqueId"
      name="infinite"
      :active="active"
      :loading="loading"
      v-model:index="index"
      :render="render"
      :list="items"
      @load-more="load(false)"
      @refresh="load(true)"
    />
  </SlideItem>
</template>

<script setup lang="ts">
import { onBeforeUnmount, onMounted, ref, watch } from 'vue'
import SlideItem from '@/components/slide/SlideItem.vue'
import SlideVerticalInfinite from '@/components/slide/SlideVerticalInfinite.vue'
import { slideItemRender } from '@/utils'
import bus, { EVENT_KEY } from '@/utils/bus'
import { fetchHomeFeed } from './rails'

const props = defineProps<{ active: boolean; channel: string; uniqueId: string }>()
const emit = defineEmits<{ 'update:loading': [boolean] }>()
const render = slideItemRender({})
const index = ref(0)
const items = ref<any[]>([])
const loading = ref(false)
let next: string | null = null
let initialized = false
let pending: AbortController | undefined

function cancel() {
  pending?.abort()
  pending = undefined
  loading.value = false
}

async function load(refresh = false) {
  if (!props.active || pending || (!refresh && initialized && !next)) return

  const request = new AbortController()
  pending = request
  loading.value = true
  try {
    const page = await fetchHomeFeed(props.channel, refresh ? null : next, refresh && initialized, request.signal)
    if (pending !== request || !props.active) return
    if (refresh) index.value = 0
    items.value = refresh ? page.items : [...items.value, ...page.items]
    next = page.next
    initialized = true
  } catch (error) {
    if (pending === request && !request.signal.aborted) bus.emit('p6-error', error)
  } finally {
    if (pending === request) {
      pending = undefined
      loading.value = false
    }
  }
}

function selectCurrent(uniqueId: string) {
  if (props.active && uniqueId === props.uniqueId) {
    bus.emit(EVENT_KEY.SINGLE_CLICK_BROADCAST, {
      uniqueId, index: index.value, type: EVENT_KEY.ITEM_TOGGLE
    })
  }
}

function updateItem({ position, item }: any) {
  if (position.uniqueId === props.uniqueId) items.value[position.index] = item
}

watch(loading, value => emit('update:loading', value), { flush: 'sync' })
watch(() => props.active, active => {
  if (!active) cancel()
  else if (!initialized) void load()
}, { flush: 'sync' })

onMounted(() => {
  bus.on(EVENT_KEY.SINGLE_CLICK, selectCurrent)
  bus.on(EVENT_KEY.UPDATE_ITEM, updateItem)
  if (!initialized) void load()
})
onBeforeUnmount(() => {
  cancel()
  bus.off(EVENT_KEY.SINGLE_CLICK, selectCurrent)
  bus.off(EVENT_KEY.UPDATE_ITEM, updateItem)
})
</script>
