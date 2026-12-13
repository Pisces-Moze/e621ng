<template>
  <div id="Message">
    <div class="no-search">
      <header>
        <template v-if="selected">
          <dy-back mode="light" @click="selected = null" />
          <span class="header-title">{{ selected.name }}</span>
          <a :href="selected.site" class="icon-link" aria-label="在主站打开"><Icon icon="tabler:external-link" /></a>
        </template>
        <template v-else>
          <a href="/dmails/new" class="icon-link" aria-label="写私信"><Icon icon="formkit:add" /></a>
          <span class="header-title">消息</span>
          <button type="button" class="icon-link" aria-label="搜索私信" @click="showSearch = !showSearch"><Icon icon="tabler:search" /></button>
        </template>
      </header>

      <template v-if="selected">
        <div class="mail-body">
          <h2>{{ selected.title }}</h2>
          <time :datetime="selected.date">{{ formatDate(selected.date) }}</time>
          <div class="mail-text" v-html="selected.body"></div>
          <a v-if="selected.reply" :href="selected.reply" class="action">回复</a>
        </div>
      </template>
      <template v-else>
        <form v-if="showSearch" class="mail-search" @submit.prevent="load()">
          <Search v-model="query" placeholder="搜索私信标题或正文" :is-show-right-text="true" @notice="load()" @clear="load()" />
        </form>
        <nav class="folders" aria-label="私信文件夹">
          <button type="button" :aria-pressed="folder === 'received'" @click="switchFolder('received')">收件箱</button>
          <button type="button" :aria-pressed="folder === 'sent'" @click="switchFolder('sent')">已发送</button>
        </nav>
        <div class="scroll">
          <div class="messages">
            <button type="button" v-for="item in messages" :key="item.id" class="message" @click="openMail(item)">
              <div class="avatar">
                <img :src="item.avatar || avatarFor(item.name)" alt="" class="head-image" loading="lazy"
                  @load="onAvatarLoad" @error="onAvatarError" />
              </div>
              <div class="content">
                <div class="left">
                  <div class="name">{{ item.name }}</div>
                  <div class="detail">{{ item.title }}<span class="point"></span><time :datetime="item.date">{{ formatDate(item.date) }}</time></div>
                </div>
                <div class="right">
                  <div v-if="item.unread" class="badge" aria-label="未读">1</div>
                  <dy-back v-else class="arrow" mode="gray" direction="right" />
                </div>
              </div>
            </button>
            <p v-if="error" class="not-more" role="alert">{{ error }}</p>
            <p v-else-if="busy" class="not-more" role="status">正在加载消息…</p>
            <p v-else-if="!messages.length" class="not-more">暂无私信</p>
            <button v-if="next && !busy" type="button" class="not-more action" @click="load(next)">加载更多</button>
          </div>
        </div>
      </template>
      <BaseFooter :init-tab="4" />
    </div>
  </div>
</template>

<script setup lang="ts">
import { onActivated, onMounted, ref } from 'vue'
import { Icon } from '@iconify/vue'
import BaseFooter from '@/components/BaseFooter.vue'
import Search from '@/components/Search.vue'
import { request } from '@/p6/api'
import { updateUnread } from '@/p6/inbox'
import { avatarFor, onAvatarError, onAvatarLoad } from '@/p6/avatar'

defineOptions({ name: 'Message' })
const messages = ref<any[]>([])
const selected = ref<any>(null)
const folder = ref('received')
const query = ref('')
const showSearch = ref(false)
const next = ref('')
const busy = ref(false)
const error = ref('')
let generation = 0

function formatDate(value: string) {
  return new Intl.DateTimeFormat('zh-CN', { month: 'numeric', day: 'numeric', hour: '2-digit', minute: '2-digit' }).format(new Date(value))
}

async function load(cursor = '') {
  const version = ++generation
  busy.value = true
  error.value = ''
  if (!cursor) { messages.value = []; next.value = '' }
  try {
    const url = cursor || '/p6/inbox?' + new URLSearchParams({ folder: folder.value, q: query.value.trim() })
    const result = await request(url)
    if (generation !== version) return
    messages.value = cursor ? [...messages.value, ...result.messages] : result.messages
    next.value = result.next || ''
    updateUnread(result.unread)
  } catch (failure) {
    if (generation === version) error.value = '无法加载私信，请重试。'
  } finally {
    if (generation === version) busy.value = false
  }
}

function switchFolder(value: string) {
  folder.value = value
  load()
}

async function openMail(item: any) {
  if (busy.value) return
  busy.value = true
  error.value = ''
  try {
    const result = await request(item.url)
    selected.value = result
    if (result.read_url) {
      const state = await request(result.read_url, 'PUT')
      item.unread = false
      updateUnread(state.unread)
    }
  } catch (failure) {
    error.value = '无法打开私信，请重试。'
  } finally { busy.value = false }
}

onMounted(() => load())
onActivated(() => { if (generation > 0 && !busy.value && !selected.value) load() })
</script>
<style scoped lang="less">
@import '../../assets/less/index';

#Message {
  position: fixed;
  top: 0;
  bottom: 0;
  left: 0;
  right: 0;
  font-size: 14rem;
  background: var(--color-message);
  color: white;

  .no-search {
    height: calc(var(--vh, 1vh) * 100);
    display: flex;
    flex-direction: column;

    > header {
      padding: 0 20rem;
      display: flex;
      justify-content: space-between;
      align-items: center;
      height: var(--common-header-height);
      box-sizing: border-box;
      position: relative;
      font-size: 24rem;
    }

    .scroll {
      flex: 1;
      padding-top: 10rem;
      padding-bottom: var(--footer-height);
    }

    .messages {
      margin-top: 20rem;

      .message {
        display: flex;
        align-items: center;

        &.top {
          background: #353a4f;
        }

        &:active {
          background: rgb(57, 57, 57);
        }

        .avatar {
          position: relative;

          .head-image {
            margin-left: 20rem;
            margin-right: 15rem;
            @width: 55rem;
            width: @width;
            height: @width;
            border-radius: 50%;
          }

          &.on-line::before {
            content: ' ';
            border: 3rem solid black;
            width: 12rem;
            height: 12rem;
            background: rgb(115, 254, 73);
            border-radius: 50%;
            position: absolute;
            bottom: 0;
            right: 15rem;
          }
        }

        .content {
          flex: 1;
          display: flex;
          justify-content: space-between;
          @padding: 16rem;
          padding: @padding 0 @padding 0;

          .left {
            .name {
              font-size: 16rem;
              color: white;
              display: flex;
              align-items: flex-start;

              .tag {
                margin-left: 5rem;
                font-size: 10rem;
                background: var(--second-btn-color-tran);
                color: var(--second-text-color);
                padding: 2rem 5rem;
                border-radius: 2rem;
              }
            }

            .detail {
              color: var(--second-text-color);
              font-size: 14rem;
              margin-top: 4rem;
              display: flex;
              align-items: center;

              .point {
                display: inline-block;
                margin-left: 8rem;
                margin-right: 8rem;
                border-radius: 50%;
                width: 1.5px;
                height: 1.5px;
                background: var(--second-text-color);
              }

              .sent {
                width: 10rem;
                height: 10rem;
              }
            }
          }

          .right {
            margin-right: 20rem;
            display: flex;
            align-items: center;

            .arrow {
              width: 15rem;
              height: 15rem;
            }

            .camera {
              width: 20rem;
              height: 20rem;
            }

            .not-read {
              margin-right: 5rem;
            }
          }
        }
      }

      .not-more { text-align: center; color: var(--second-text-color); padding: 20rem; }
    }
    .scroll { overflow: auto; }
    .message {
      width: 100%; border: 0; color: inherit; background: transparent; text-align: left;
      .head-image { object-fit: cover; }
      .left { min-width: 0; overflow-wrap: anywhere; }
      time { white-space: nowrap; }
    }
  }
  .header-title { font-size: 16rem; }
  .icon-link, .folders button, .action { background: transparent; border: 0; color: inherit; cursor: pointer; }
  .icon-link { padding: 0; font-size: inherit; display: inline-flex; }
  .mail-search, .folders { padding: 8rem 20rem; }
  .folders { display: flex; gap: 18rem; color: var(--second-text-color); }
  .folders button[aria-pressed=true] { color: white; font-weight: bold; }
  .mail-body { flex: 1; min-height: 0; overflow: auto; padding: 16rem 20rem var(--footer-height); overflow-wrap: anywhere; }
  .mail-body time { color: var(--second-text-color); }
  .mail-text { margin: 18rem 0; }
}
</style>
