import { reactive } from 'vue'
import { request } from './api'
import { adoptFollow, authorId, followRevision } from './follow'

type Item = Record<string, any>
type Interaction = { isLoved: boolean; isCollect: boolean; digg_count: number; collect_count: number }

const confirmed = reactive(new Map<string, Interaction>())
const pending = reactive(new Set<string>())
const reads = new Map<string, Promise<void>>()
const revisions = new Map<string, number>()
const keyFor = (item: Item) => String(item.aweme_id ?? '')
const revisionFor = (key: string) => revisions.get(key) ?? 0
const bump = (key: string) => revisions.set(key, revisionFor(key) + 1)

export function engagement(item: Item): Interaction {
  return confirmed.get(keyFor(item)) ?? {
    isLoved: item.isLoved === true,
    isCollect: item.isCollect === true,
    digg_count: Number(item.statistics?.digg_count) || 0,
    collect_count: Number(item.statistics?.collect_count) || 0,
  }
}

export function engagementBusy(item: Item) {
  return pending.has(keyFor(item))
}

async function read(item: Item) {
  const path = item.urls?.state
  if (!path) return null
  const uid = authorId(item)
  const revision = followRevision(uid)
  const result = await request(path)
  if (result.author_uid === uid) adoptFollow(uid, result.isAttention === true, revision)
  return result as Interaction
}

export function refreshEngagement(item: Item) {
  const key = keyFor(item)
  if (!key || pending.has(key)) return
  if (reads.has(key)) return reads.get(key)

  const revision = revisionFor(key)
  const work = read(item).then(result => {
    if (result && revisionFor(key) === revision && !pending.has(key)) confirmed.set(key, result)
  }).catch(() => {}).finally(() => { reads.delete(key) })
  reads.set(key, work)
  return work
}

export async function changeEngagement(item: Item, action: 'like' | 'save') {
  const key = keyFor(item)
  const urls = item.urls
  if (!key || !urls || pending.has(key)) return
  const previous = engagement(item)
  pending.add(key)
  bump(key)
  try {
    if (action === 'like') {
      if (!urls.vote) return
      if (previous.isLoved) {
        await request(urls.vote, 'DELETE')
        confirmed.set(key, { ...previous, isLoved: false, digg_count: Math.max(0, previous.digg_count - 1) })
      } else {
        const data = await request(urls.vote, 'POST', { score: 1, no_unvote: true })
        confirmed.set(key, { ...previous, isLoved: true, digg_count: data.up ?? previous.digg_count })
      }
    } else {
      if (!urls.favorite || !urls.unfavorite) return
      const data = previous.isCollect
        ? await request(urls.unfavorite, 'DELETE')
        : await request(urls.favorite, 'POST', { post_id: item.aweme_id })
      confirmed.set(key, { ...previous, isCollect: !previous.isCollect, collect_count: data.favorite_count ?? previous.collect_count })
    }
    const actual = await read(item).catch(() => null)
    if (actual) confirmed.set(key, actual)
  } finally {
    bump(key)
    pending.delete(key)
  }
}
