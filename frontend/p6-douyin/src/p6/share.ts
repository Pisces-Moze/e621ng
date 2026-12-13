import bus from '@/utils/bus'

type Dict = Record<string, any>

export type ShareResult = 'shared' | 'copied' | 'manual' | 'cancelled' | 'unavailable'

function plain(value: any, max: number) {
  return String(value ?? '')
    .replace(/\s+/g, ' ')
    .trim()
    .slice(0, max)
}

// 分享地址必须是主站作品页：后端 douyin_item.urls.post 就是 catalog_post_path。
export function postShareUrl(item: Dict = {}): string {
  const path = String(item?.urls?.post || '')
  if (!path) return ''
  try {
    return new URL(path, location.origin).href
  } catch (error) {
    return ''
  }
}

function sharePayload(item: Dict = {}) {
  const firstLine = String(item?.desc || '').split('\n')[0]
  const author = item?.author?.nickname ? `@${item.author.nickname}` : ''
  const title = plain(firstLine, 40) || plain(author, 40) || '分享作品'
  return { title, url: postShareUrl(item) }
}

function toast(message: string) {
  bus.emit('p6-error', { message })
}

async function copyText(url: string): Promise<boolean> {
  try {
    if (navigator.clipboard?.writeText) {
      await navigator.clipboard.writeText(url)
      return true
    }
  } catch (error) {
    // 剪贴板不可用时走手动复制
  }
  return false
}

// 分享：优先浏览器原生 share；不支持/失败回退剪贴板；剪贴板也失败时打开现有的
// 手动复制浮层（App.vue 的 p6-share），不静默失败。用户取消（AbortError）静默。
export async function sharePost(item: Dict = {}): Promise<ShareResult> {
  const { title, url } = sharePayload(item)
  if (!url) return 'unavailable'

  if (typeof navigator !== 'undefined' && typeof navigator.share === 'function') {
    try {
      await navigator.share({ title, url })
      return 'shared'
    } catch (error: any) {
      if (error?.name === 'AbortError') return 'cancelled'
      // 其他错误继续降级到复制
    }
  }

  if (await copyText(url)) {
    toast('链接已复制')
    return 'copied'
  }

  bus.emit('p6-share', item)
  return 'manual'
}
