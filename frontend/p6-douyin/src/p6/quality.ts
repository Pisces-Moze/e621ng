import { ref } from 'vue'

export type P6Quality = 'original' | 'sample'

const STORAGE_KEY = 'p6-quality'

function read(): P6Quality {
  try {
    return window.localStorage.getItem(STORAGE_KEY) === 'original' ? 'original' : 'sample'
  } catch (error) {
    return 'sample'
  }
}

// 默认「预览」，选择结果保存在 localStorage，刷新后保持
export const quality = ref<P6Quality>(read())

export function setQuality(value: P6Quality) {
  quality.value = value === 'original' ? 'original' : 'sample'
  try {
    window.localStorage.setItem(STORAGE_KEY, quality.value)
  } catch (error) {
    // localStorage 不可用时只影响持久化
  }
}

// 每张图片在数据层就带自己的 quality.{sample,original}，切画质时直接取对应地址，
// 绝不会回落到视频地址（多图作品的每一张都要独立）。
export function imageQualityUrl(image: any): string {
  return image?.quality?.[quality.value] || image?.url_list?.[0] || ''
}

export function qualityUrl(item: any): string {
  if (item?.image && Array.isArray(item.images)) {
    const first = item.images.map(imageQualityUrl).find(Boolean)
    if (first) return first
  }
  const value = item?.quality?.[quality.value]
  if (value) return value
  return item?.video?.play_addr?.url_list?.[0] || ''
}
