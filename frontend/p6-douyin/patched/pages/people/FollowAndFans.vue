<template>
  <div class="FollowAndFans" id="FollowAndFans">
    <BaseHeader backMode="light">
      <template v-slot:center>
        <span class="f14">{{ data.title }}</span>
      </template>
      <template v-slot:right>
        <div>
          <img
            src="../../assets/img/icon/people/add-user.png"
            style="width: 2rem"
            @click="nav('/people/find-acquaintance')"
          />
        </div>
      </template>
    </BaseHeader>
    <div class="content">
      <div class="indicator-wrapper">
        <Indicator
          tabStyleWidth="50%"
          :tabTexts="['关注', '粉丝']"
          v-model:active-index="data.slideIndex"
        >
        </Indicator>
      </div>
      <SlideHorizontal
        v-model:index="data.slideIndex"
        style="height: calc(var(--vh, 1vh) * 100 - 111rem)"
      >
        <SlideItem class="tab1" @scroll="onScroll($event, 0)">
          <Search
            v-model="data.searchKey"
            placeholder="搜索用户备注或名字"
            :is-show-right-text="false"
          />
          <div class="is-search" v-if="data.searchKey">
            <div class="search-result" v-if="data.searchFriends.length">
              <People :key="i" v-for="(item, i) in data.searchFriends" :people="item"></People>
            </div>
            <div class="no-result" v-else>
              <img src="../../assets/img/icon/no-result.png" alt="" />
              <span class="n1">搜索结果为空</span>
              <span class="n2">没有搜索到相关内容</span>
            </div>
          </div>
          <div class="no-search" v-else>
            <div class="title">我的关注</div>
            <People
              :key="i"
              v-for="(item, i) in data.lists.following.items"
              :people="item"
              @click="openAuthor(item)"
            ></People>
            <div class="title" v-if="!data.lists.following.items.length">
              {{ data.lists.following.loading ? '加载中…' : '暂无关注' }}
            </div>
          </div>
        </SlideItem>
        <SlideItem class="tab2" @scroll="onScroll($event, 1)">
          <People
            :key="i"
            v-for="(item, i) in data.lists.followers.items"
            :people="item"
            @click="openAuthor(item)"
          ></People>
          <div class="title" v-if="!data.lists.followers.items.length">
            {{ data.lists.followers.loading ? '加载中…' : '暂无粉丝' }}
          </div>
          <NoMore v-if="!data.lists.followers.next && data.lists.followers.items.length" />
        </SlideItem>
      </SlideHorizontal>
    </div>
  </div>
</template>
<script setup lang="ts">
import People from './components/People.vue'
import Search from '../../components/Search.vue'
import Indicator from '../../components/slide/Indicator.vue'
import SlideHorizontal from '../../components/slide/SlideHorizontal.vue'
import SlideItem from '../../components/slide/SlideItem.vue'
import NoMore from '../../components/NoMore.vue'
import { useBaseStore } from '@/store/pinia'
import { onMounted, reactive, watch } from 'vue'
import { useRoute } from 'vue-router'
import { useNav } from '@/utils/hooks/useNav'
import bus from '@/utils/bus'
import { fetchConnections } from '@/p6/rails'

defineOptions({
  name: 'FollowAndFans'
})

const route = useRoute()
const nav = useNav()
const store = useBaseStore()
const TABS = ['following', 'followers'] as const
type TabKey = (typeof TABS)[number]
type ListState = { items: any[]; next: string | null; loading: boolean }

function emptyList(): ListState {
  return { items: [], next: null, loading: false }
}

const data = reactive({
  searchKey: '',
  slideIndex: 0,
  searchFriends: [] as any[],
  id: '',
  title: '',
  lists: {
    following: emptyList(),
    followers: emptyList()
  } as Record<TabKey, ListState>
})

function tabKey(index: number): TabKey {
  return TABS[index] || 'following'
}

// 只使用后端 author 结构里的头像；缺失/失败时 People 组件回退默认图。
// 绝不把 uploader 的头像或身份套到作者身上。
function toPeople(author: any) {
  return {
    avatar: author?.avatar_168x168?.url_list?.[0] || '',
    name: author?.nickname || '用户',
    account: author?.unique_id || author?.short_id || author?.uid || '',
    uid: String(author?.uid ?? ''),
    profile: author?.profile || '',
    raw: author
  }
}

// 列表项进对应作者/用户页：只使用后端 author.profile，不自己拼 id。
function openAuthor(item: any) {
  if (item?.profile) window.location.assign(item.profile)
}

async function load(tab: TabKey, reset = false) {
  const list = data.lists[tab]
  if (list.loading) return
  if (!reset && list.items.length && !list.next) return
  list.loading = true
  try {
    const next = !reset && list.next ? list.next : ''
    const result = await fetchConnections(next || data.id, tab, 1)
    const items = result.authors.map(toPeople)
    list.items = next ? list.items.concat(items) : items
    list.next = result.next
  } catch (error) {
    bus.emit('p6-error', error)
  } finally {
    list.loading = false
  }
}

function onScroll(event: Event, index: number) {
  const el = event.target as HTMLElement
  if (!el) return
  if (el.scrollHeight - el.scrollTop - el.clientHeight > 120) return
  load(tabKey(index))
}

function filterFriends() {
  const key = data.searchKey
  if (!key) {
    data.searchFriends = []
    return
  }
  data.searchFriends = data.lists[tabKey(data.slideIndex)].items.filter((v) => {
    if (String(v.name).includes(key)) return true
    return String(v.account).includes(key)
  })
}

onMounted(() => {
  data.id = String(route.query.id || store.userinfo.uid || '')
  data.title = String(route.query.name || store.userinfo.nickname || '')
  data.slideIndex = ~~route.query.type
  load(tabKey(data.slideIndex), true)
})

watch(
  () => data.slideIndex,
  (index) => {
    const tab = tabKey(index)
    if (!data.lists[tab].items.length) load(tab)
    filterFriends()
  }
)

watch(
  () => data.searchKey,
  () => filterFriends()
)
</script>

<style scoped lang="less">
@import '../../assets/less/index';

.FollowAndFans {
  position: fixed;
  left: 0;
  right: 0;
  bottom: 0;
  top: 0;
  color: white;
  font-size: 14rem;

  .content {
    padding-top: var(--common-header-height);

    .indicator-wrapper {
      padding: 0 var(--page-padding);
    }

    .search-ctn {
      z-index: 9;
      left: 0;
      background: var(--main-bg);
      position: fixed;
      width: 100vw;
      box-sizing: border-box;
      padding: 10rem var(--page-padding) 0 var(--page-padding);
    }
  }

  .tab1,
  .tab2 {
    overflow: auto;
    padding: 0 var(--page-padding);
    box-sizing: border-box;
  }

  .tab1 {
    .title {
      display: flex;
      align-items: center;
      margin-bottom: 10rem;
      color: var(--second-text-color);
      font-size: 12rem;
    }

    .no-search {
      padding-top: 60rem;
    }

    .is-search {
      padding-top: 50rem;

      .no-result {
        display: flex;
        flex-direction: column;
        align-items: center;

        img {
          margin-top: 150rem;
          height: 150rem;
        }

        .n1 {
          margin-top: 40rem;
          font-size: 16rem;
        }

        .n2 {
          margin-top: 20rem;
          font-size: 12rem;
          color: var(--second-text-color);
        }
      }
    }
  }
}
</style>
