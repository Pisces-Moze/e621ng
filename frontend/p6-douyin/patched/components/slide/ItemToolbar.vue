<script setup lang="ts">
import BaseMusic from '../BaseMusic.vue'
import { _formatNumber } from '@/utils'
import bus, { EVENT_KEY } from '@/utils/bus'
import { Icon } from '@iconify/vue'
import { useClick } from '@/utils/hooks/useClick'
import { computed, onMounted, onUnmounted, ref, watch } from 'vue'
import { changeFollow, followBusy, followEndpoint, followState } from '@/p6/follow'
import { changeEngagement, engagement, refreshEngagement, engagementBusy } from '@/p6/engagement'
import { onAvatarError, onAvatarLoad } from '@/p6/avatar'

const props = defineProps({
  isMy: {
    type: Boolean,
    default: () => {
      return false
    }
  },
  item: {
    type: Object,
    default: () => {
      return {}
    }
  }
})

const toolbar = ref<HTMLElement>()
const followed = computed(() => followState(props.item))
const canFollow = computed(() => Boolean(followEndpoint(props.item)))
// 关注成功后先保持 1s 的「+ → ✓」动画，再让 v-if 关闭触发原版 fade 淡出。
const celebrating = ref(false)
const showFollow = computed(() => canFollow.value && (!followed.value || celebrating.value))
const current = computed(() => engagement(props.item))

let visible = false
let observer: IntersectionObserver | undefined
function refresh() {
  if (visible && !document.hidden) void refreshEngagement(props.item)
}
onMounted(() => {
  observer = new IntersectionObserver(([entry]) => {
    visible = entry.isIntersecting
    refresh()
  })
  if (toolbar.value) observer.observe(toolbar.value)
  window.addEventListener('focus', refresh)
  document.addEventListener('visibilitychange', refresh)
})
onUnmounted(() => {
  observer?.disconnect()
  window.removeEventListener('focus', refresh)
  document.removeEventListener('visibilitychange', refresh)
})
watch(() => props.item.aweme_id, refresh)

function report(error) {
  bus.emit('p6-error', error)
}

function loved() {
  changeEngagement(props.item, 'like').catch(report)
}

function collected() {
  changeEngagement(props.item, 'save').catch(report)
}

function attention(e) {
  if (followed.value) return
  const target = e?.currentTarget as HTMLElement | undefined
  target?.classList.add('attention')
  celebrating.value = true
  changeFollow(props.item, true)
    .then(() => {
      // 原版节奏：先播 1s 的 +→✓ 过渡，再关闭 v-if，由 <transition name="fade">
      // 的 0.3s opacity 过渡淡出；失败则回滚并保留按钮。
      setTimeout(() => {
        celebrating.value = false
      }, 1000)
    })
    .catch((error) => {
      celebrating.value = false
      target?.classList.remove('attention')
      report(error)
    })
}

function showComments() {
  bus.emit(EVENT_KEY.OPEN_COMMENTS, props.item.aweme_id)
}

const vClick = useClick()
</script>

<template>
  <div ref="toolbar" class="toolbar mb1r">
    <div class="avatar-ctn mb2r">
      <img
        class="avatar"
        :src="item.author?.avatar_168x168?.url_list?.[0]"
        alt=""
        @load="onAvatarLoad" @error="onAvatarError"
        v-click="() => bus.emit(EVENT_KEY.GO_USERINFO)"
      />
      <transition name="fade">
        <button v-if="showFollow" type="button" @click.stop="attention" class="options"
          :class="{ attention: followed || celebrating }" :aria-label="followed ? '已关注' : '关注'"
          :aria-pressed="followed" :disabled="followed || followBusy(item)">
          <img class="no" src="../../assets/img/icon/add-light.png" alt="" />
          <img class="yes" src="../../assets/img/icon/ok-red.png" alt="" />
        </button>
      </transition>
    </div>
    <div class="love mb2r" v-click="loved" role="button" tabindex="0"
      :aria-label="current.isLoved ? '取消点赞' : '点赞'" :aria-pressed="current.isLoved"
      :aria-disabled="engagementBusy(item)" @keydown.enter.prevent="loved" @keydown.space.prevent="loved">
      <div>
        <img src="../../assets/img/icon/love.svg" class="love-image" v-if="!current.isLoved" />
        <img src="../../assets/img/icon/loved.svg" class="love-image" v-if="current.isLoved" />
      </div>
      <span>{{ _formatNumber(current.digg_count) }}</span>
    </div>
    <div class="message mb2r" v-click="showComments">
      <Icon icon="mage:message-dots-round-fill" class="icon" style="color: white" />
      <span>{{ _formatNumber(item.statistics.comment_count) }}</span>
    </div>
    <!--TODO     -->
    <div class="message mb2r" v-click="collected" role="button" tabindex="0"
      :aria-label="current.isCollect ? '取消收藏' : '收藏'" :aria-pressed="current.isCollect"
      :aria-disabled="engagementBusy(item)" @keydown.enter.prevent="collected" @keydown.space.prevent="collected">
      <Icon
        v-if="current.isCollect"
        icon="ic:round-star"
        class="icon"
        style="color: rgb(252, 179, 3)"
      />
      <Icon v-else icon="ic:round-star" class="icon" style="color: white" />
    </div>
    <div v-if="!props.isMy" class="share mb2r" v-click="() => bus.emit(EVENT_KEY.SHOW_SHARE)">
      <img src="../../assets/img/icon/share-white-full.png" alt="" class="share-image" />
    </div>
    <div v-else class="share mb2r" v-click="() => bus.emit(EVENT_KEY.SHOW_SHARE)">
      <img src="../../assets/img/icon/menu-white.png" alt="" class="share-image" />
    </div>
    <!--    <BaseMusic-->
    <!--        :cover="item.music.cover"-->
    <!--        v-click="$router.push('/home/music')"-->
    <!--    /> -->
    <BaseMusic />
  </div>
</template>

<style scoped lang="less">
.toolbar {
  //width: 40px;
  position: absolute;
  bottom: 0;
  right: 10rem;
  color: #fff;
  display: flex;
  flex-direction: column;
  align-items: center;

  .avatar-ctn {
    position: relative;

    @w: 45rem;

    .avatar {
      width: @w;
      height: @w;
      border: 3rem solid white;
      border-radius: 50%;
    }

    .options {
      border: 0;
      padding: 0;
      position: absolute;
      border-radius: 50%;
      margin: auto;
      left: 0;
      right: 0;
      bottom: -5px;
      background: red;
      //background: black;
      width: 18rem;
      height: 18rem;
      display: flex;
      justify-content: center;
      align-items: center;
      transition: all 1s;

      img {
        position: absolute;
        width: 14rem;
        height: 14rem;
        transition: all 1s;
      }

      .yes {
        opacity: 0;
        transform: rotate(-180deg);
      }

      &.attention {
        background: white;

        .no {
          opacity: 0;
          transform: rotate(180deg);
        }

        .yes {
          opacity: 1;
          transform: rotate(0deg);
        }
      }
    }
  }

  .love,
  .message,
  .share {
    display: flex;
    flex-direction: column;
    justify-content: center;
    align-items: center;

    @width: 35rem;

    img {
      width: @width;
      height: @width;
    }

    span {
      font-size: 12rem;
    }
  }

  .icon {
    font-size: 40rem;
  }

  .loved {
    background: red;
  }
}
</style>
