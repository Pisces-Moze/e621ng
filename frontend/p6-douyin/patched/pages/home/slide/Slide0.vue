<template>
  <SlideItem class="slide-item-class">
    <!-- 热点频道：去掉「附近 / 吃喝玩乐」提示与分类卡片，其余布局不变。 -->
    <SlideList :active="props.active" uniqueId="hot" :api="recommendedVideo" />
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
