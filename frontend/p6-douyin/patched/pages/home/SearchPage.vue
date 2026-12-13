<template>
  <div class="Search">
    <form class="header" @submit.prevent="submit">
      <dy-back mode="light" @click="router.back()" class="mr1r" />
      <Search v-model="query" placeholder="按标签搜索图片和视频" :is-show-right-text="true" @notice="submit" />
    </form>
    <div class="content">
      <Posters v-if="items.length" :list="items" />
      <p v-if="error" class="status" role="alert">{{ error }}</p>
      <p v-else-if="busy" class="status" role="status">正在搜索…</p>
      <p v-else-if="searched && !items.length" class="status">没有匹配的作品</p>
      <button v-if="next && !busy" class="more" type="button" @click="load(next)">加载更多</button>
      <a v-if="searched" class="more" :href="mainSearchUrl">在主站查看</a>
    </div>
  </div>
</template>

<script setup lang="ts">
import { computed, onBeforeUnmount, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import Search from '@/components/Search.vue'
import Posters from '@/components/Posters.vue'
import { fetchSearchItems, toDouyinItem } from '@/p6/rails'

const route = useRoute()
const router = useRouter()
const query = ref('')
const searched = ref('')
const mainSearchUrl = computed(() => '/posts?' + new URLSearchParams({ tags: searched.value }).toString())
const items = ref<any[]>([])
const next = ref('')
const error = ref('')
const busy = ref(false)
let version = 0
// 同一时刻只保留一个在跑的搜索：一次搜索要 0.7~1s（新查询更久），
// 连点「搜索」不取消的话请求会堆在 Rails 前面，体感就是越点越慢。
let inFlight: AbortController | null = null

async function load(cursor = '') {
  const id = ++version
  if (inFlight) inFlight.abort()
  const controller = new AbortController()
  inFlight = controller
  const { signal } = controller
  error.value = ''
  busy.value = true
  if (!cursor) { items.value = []; next.value = ''; searched.value = query.value.trim() }
  try {
    if (!searched.value) return
    const data = await fetchSearchItems(cursor || '/p6/search.json?' + new URLSearchParams({ q: searched.value }), signal)
    if (version !== id) return
    const results = data.items.map(toDouyinItem)
    items.value = cursor ? [...items.value, ...results] : results
    next.value = data.next || ''
  } catch (failure) {
    // 被下一次搜索取消的请求既不算错误，也不能改状态。
    if (signal.aborted || version !== id) return
    error.value = '搜索失败，请重试。'
  } finally {
    if (version === id) busy.value = false
  }
}

function submit() {
  const value = query.value.trim()
  // 同一查询还在飞：连点/连按回车直接忽略，等它回来即可（服务端 12s 内也会命中缓存）。
  if (busy.value && value === searched.value) return
  if (route.query.key === value) load()
  else router.replace({ query: { key: value || undefined } })
}

watch(() => route.query.key, key => {
  query.value = typeof key === 'string' ? key : ''
  load()
}, { immediate: true })

onBeforeUnmount(() => {
  version++
  if (inFlight) inFlight.abort()
  inFlight = null
})
</script>
<style scoped lang="less">
@import '../../assets/less/index';

.Search {
  position: fixed;
  left: 0;
  right: 0;
  bottom: 0;
  top: 0;
  overflow: auto;
  color: white;
  font-size: 14rem;

  .type {
    display: flex;
    align-items: center;
    justify-content: center;
    height: 16rem;
    width: 16rem;
    font-size: 12rem;
    margin-left: 5rem;
    border-radius: 2rem;

    &.hot {
      background: var(--primary-btn-color);
    }

    &.new {
      background: rgb(186, 51, 226);
    }
  }

  .header {
    z-index: 4;
    background: var(--main-bg);
    height: 60rem;
    font-size: 14rem;
    padding: 0 var(--page-padding);
    display: flex;
    justify-content: space-between;
    align-items: center;
    border-bottom: 1px solid var(--line-color);
    position: fixed;
    width: 100%;
    box-sizing: border-box;
    top: 0;

    .search-ctn {
      flex: 1;
    }

    .scan {
      transform: scale(2);
      height: 10rem;
      width: 10rem;
    }
  }

  .content { padding-top: 60rem; }
  .status, .more { text-align: center; margin: 16rem auto; color: var(--second-text-color); }
  .more { display: block; background: transparent; border: 0; cursor: pointer; }
}
</style>
