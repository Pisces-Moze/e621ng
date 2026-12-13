import bus, { EVENT_KEY } from '@/utils/bus'
import { changeEngagement } from './engagement'

type Dict = Record<string, any>

let currentItem: Dict | null = null

bus.on(EVENT_KEY.CURRENT_ITEM, (item: Dict) => {
  if (item) currentItem = item
})

// 上游 v-love 只在双击时播放爱心动画，从不下发点赞请求。
// 这里包装 mixin 的 love 指令：保留原动画，同时双击（200ms 内第二次 pointerup）
// 调一次真实点赞；连点由 engagement 的 pending 合并在飞请求，不会请求爆炸。
export function installLoveLike(mixin: Dict) {
  const original = mixin?.directives?.love
  if (!original?.mounted) return
  mixin.directives.love = {
    ...original,
    mounted(el: HTMLElement, binding: any) {
      original.mounted(el, binding)
      let lastPointerUp = 0
      el.addEventListener('pointerup', (event: PointerEvent) => {
        if ((window as any).isMoved) return
        // 原生 video 控件/进度条区域不参与双击点赞判定。
        const target = event.target as HTMLElement | null
        if (target?.closest('input[type=range], video')) return
        const now = Date.now()
        if (now - lastPointerUp < 200) {
          lastPointerUp = 0
          if (currentItem) changeEngagement(currentItem, 'like').catch(() => {})
        } else {
          lastPointerUp = now
        }
      })
    }
  }
}
