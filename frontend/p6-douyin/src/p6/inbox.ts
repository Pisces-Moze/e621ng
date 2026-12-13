import { ref } from 'vue'
import { request } from './api'

export const unread = ref(0)
let pending: Promise<void> | undefined
let revision = 0

export function updateUnread(count: unknown) {
  revision++
  unread.value = Math.max(0, Number(count) || 0)
}

export function refreshUnread() {
  if (document.hidden) return
  if (!pending) {
    const version = revision
    pending = request('/p6/inbox/count').then(data => {
      if (version === revision) updateUnread(data.unread)
    }).catch(() => {}).finally(() => { pending = undefined })
  }
  return pending
}
