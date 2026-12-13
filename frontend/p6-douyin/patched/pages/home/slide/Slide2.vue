<template>
  <SlideItem class="slide-item-class">
    <!-- 最新频道：不再显示直播叠加层、直播标号或「N 个直播」计数。 -->
    <SlideList :active="props.active" uniqueId="live" :api="recommendedVideo" />
  </SlideItem>
</template>

<script setup lang="jsx">
import SlideItem from '@/components/slide/SlideItem.vue'
import SlideList from './SlideList.vue'
import { recommendedVideo } from '@/api/videos'

const props = defineProps({
  active: {
    type: Boolean,
    default: false
  }
})
</script>
