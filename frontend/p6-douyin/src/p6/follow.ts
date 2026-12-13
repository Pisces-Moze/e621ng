import { reactive } from 'vue'
import { request } from './api'

type Dict = Record<string, any>
const overrides = reactive(new Map<string, boolean>())
const changing = reactive(new Set<string>())
const revisions = new Map<string, number>()

export function authorId(item: Dict = {}) {
  return String(item?.author?.uid ?? item?.user?.uid ?? item?.uid ?? '')
}

export function followState(item: Dict = {}): boolean {
  const uid = authorId(item)
  const author = item.author ?? item.user ?? item
  const original = author.follow_status ?? author.is_follow ?? item.isAttention
  return overrides.get(uid) ?? (original === true || Number(original) === 1)
}

export const followRevision = (uid: string) => revisions.get(uid) ?? 0

export function adoptFollow(uid: string, value: boolean, revision: number) {
  if (uid && !changing.has(uid) && followRevision(uid) === revision) overrides.set(uid, value)
}

export function followBusy(item: Dict) {
  return changing.has(authorId(item))
}

export function followEndpoint(item: Dict = {}): string {
  const candidates = [item?.follow_url, item?.author?.follow_url, item?.user?.follow_url]
  if (candidates.some(value => value === null)) return ''
  return candidates.find(Boolean) || item?.urls?.follow || ''
}

export async function changeFollow(item: Dict, enabled: boolean) {
  const uid = authorId(item)
  const url = followEndpoint(item)
  if (!uid || !url || changing.has(uid)) return

  changing.add(uid)
  revisions.set(uid, followRevision(uid) + 1)
  try {
    const result = await request(url, 'PUT', { enabled })
    overrides.set(uid, result.following === true)
    if (result.following !== enabled) throw new Error('关注状态更新失败，请重试。')
  } finally {
    changing.delete(uid)
    revisions.set(uid, followRevision(uid) + 1)
  }
}
