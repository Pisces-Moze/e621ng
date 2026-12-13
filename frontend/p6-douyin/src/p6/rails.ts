import { avatarFor } from './avatar'
import MockAdapter from 'axios-mock-adapter'
import { axiosInstance } from '@/utils/request'
import { quality } from './quality'

type Dict = Record<string, any>

let appRoutes: Dict = {}
let installed = false
let ownUserCache: Dict | null = null

function origin() {
  return window.location.origin
}

function withParams(path: string, params: Dict = {}) {
  const url = new URL(path, origin())
  Object.keys(params).forEach((key) => {
    const value = params[key]
    if (value === undefined || value === null || value === '') return
    url.searchParams.set(key, String(value))
  })
  return url.toString()
}

async function getJSON(path: string, params?: Dict, signal?: AbortSignal) {
  const url = params ? withParams(path, params) : new URL(path, origin()).toString()
  const response = await fetch(url, {
    credentials: 'same-origin',
    cache: 'no-store',
    signal,
    headers: { Accept: 'application/json' }
  })
  const text = await response.text()
  let data: any = null
  try {
    data = text ? JSON.parse(text) : null
  } catch (error) {
    throw new Error('接口返回了非 JSON 数据，可能未登录或会话已过期')
  }
  if (!response.ok) {
    throw new Error(data?.error || data?.message || `请求失败 (${response.status})`)
  }
  return data
}

function escapeXml(value: string) {
  return String(value || '?').replace(/[&<>"']/g, (char) => {
    const map: Dict = { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&apos;' }
    return map[char]
  })
}

function absoluteUrl(value: any) {
  const url = String(value || '').trim()
  if (!url) return ''
  if (/^(https?:|data:|blob:)/i.test(url)) return url
  try {
    return new URL(url, window.location.origin).toString()
  } catch (error) {
    return url
  }
}

const avatarCache = new Map<string, string>()

function firstUrl(value: any): string {
  if (!value) return ''
  if (typeof value === 'string') return value
  if (Array.isArray(value)) return firstUrl(value[0])
  if (Array.isArray(value.url_list)) return firstUrl(value.url_list[0])
  return ''
}

function defaultMusic(author: Dict) {
  return {
    id: '',
    title: '',
    author: author.nickname || '',
    play_url: { url_list: [] },
    cover_thumb: { url_list: [] },
    cover_medium: { url_list: [] }
  }
}

// 统计字段缺失时保留 null，模板用 `!= null` 判断后不渲染数字；
// 绝不用当前作品的点赞数冒充作者总获赞。
function numberOrNull(value: any): number | null {
  if (value === undefined || value === null || value === '') return null
  const count = Number(value)
  return Number.isFinite(count) ? count : null
}

function buildUser(raw: Dict = {}, statistics: Dict = {}) {
  // 作者 uid/id 可能是 `artist-<Tag.id>` 字符串，也可能是数字 user.id；
  // 一律保留原始字符串，不 parseInt、不 Number()。
  const id = raw.uid ?? raw.id ?? ''
  const nickname = raw.nickname || raw.name || '匿名用户'
  const avatar =
    absoluteUrl(
      firstUrl(raw.avatar_168x168) || firstUrl(raw.avatar_300x300) || firstUrl(raw.avatar)
    ) || avatarFor(nickname)
  const followStatus = raw.follow_status ?? (raw.isAttention ? 1 : 0)
  return {
    uid: String(id),
    unique_id: String(raw.unique_id || id || ''),
    short_id: String(raw.short_id || id || ''),
    nickname,
    signature: raw.signature || raw.about || '',
    certification: raw.certification || '',
    avatar_168x168: { url_list: [avatar] },
    avatar_300x300: { url_list: [avatar] },
    cover_url: [{ url_list: [avatar] }],
    white_cover_url: [{ url_list: [avatar] }],
    total_favorited: numberOrNull(raw.total_favorited ?? statistics.total_favorited),
    following_count: numberOrNull(raw.following_count),
    follower_count: numberOrNull(raw.follower_count),
    mplatform_followers_count: numberOrNull(raw.mplatform_followers_count ?? raw.follower_count),
    aweme_count: numberOrNull(raw.aweme_count),
    follow_status: Number(followStatus) || 0,
    is_follow: Boolean(raw.is_follow ?? followStatus),
    // 后端统一作者订阅后由这里给出；null 表示不可订阅，必须原样保留（不要变成空串）。
    follow_url: raw.follow_url === null ? null : raw.follow_url || '',
    user_age: Number(raw.user_age ?? -1),
    gender: raw.gender ?? 0,
    ip_location: raw.ip_location || '',
    province: raw.province || '',
    city: raw.city || '',
    school: raw.school || {},
    card_entries: Array.isArray(raw.card_entries) ? raw.card_entries : [],
    profile: raw.profile || '',
    panel: raw.panel || ''
  }
}

function countFor(value: any) {
  const count = Number(value) || 0
  // 原项目 _formatNumber(0) 会返回空串，真实作品里 0 收藏/0 转发会让整行数字消失，
  // 这里把 0 以字符串形式交给原组件，渲染成 "0"，保持参考项目的四行数字结构。
  return count === 0 ? '0' : count
}

export function toDouyinItem(raw: Dict = {}) {
  const author = buildUser(raw.author || {}, raw.statistics || {})
  // 关注态在条目顶层（isAttention），作者对象持有一份给个人主页与工具栏共用。
  const reportedFollow = raw.author?.follow_status ?? raw.isAttention ?? raw.author?.is_follow
  const attention = reportedFollow === true || Number(reportedFollow) === 1
  author.follow_status = attention ? 1 : 0
  author.is_follow = attention
  const statistics = raw.statistics || {}
  const poster = absoluteUrl(raw.video?.poster || raw.video?.cover?.url_list?.[0] || '')
  const play = absoluteUrl(raw.video?.play_addr?.url_list?.[0] || poster)
  const cover = poster || play || author.avatar_168x168.url_list[0]
  const urls = raw.urls || {}
  const post = urls.post ? new URL(urls.post, origin()).href : ''
  // 画质：原画 file_url / 预览 sample_url，两个 url 列表都保留，组件侧按当前画质挑
  const qualityChoices = {
    sample: absoluteUrl(raw.quality?.sample || play),
    original: absoluteUrl(raw.quality?.original || play)
  }
  const chosen = qualityChoices[quality.value] || play
  const imageList = (Array.isArray(raw.images) ? raw.images : [])
    .map((image: Dict) => {
      const urls = (Array.isArray(image?.url_list) ? image.url_list : [])
        .map((url: any) => absoluteUrl(url))
        .filter(Boolean)
      return {
        ...image,
        quality: {
          sample: absoluteUrl(image.quality?.sample || urls[0]),
          original: absoluteUrl(image.quality?.original || urls[0])
        },
        url_list: urls,
        width: Number(image?.width) || Number(raw.video?.width) || 0,
        height: Number(image?.height) || Number(raw.video?.height) || 0
      }
    })
    .filter((image: Dict) => image.url_list.length)

  return {
    ...raw,
    aweme_id: String(raw.aweme_id ?? ''),
    desc: raw.desc || '',
    create_time: Number(raw.create_time) || Math.floor(Date.now() / 1000),
    duration: Number(raw.duration) || 0,
    image: Boolean(raw.image),
    video: {
      ...(raw.video || {}),
      poster: poster || cover,
      cover: { url_list: cover ? [cover] : [] },
      play_addr: { url_list: chosen ? [chosen] : [] },
      duration: Number(raw.duration) || 0
    },
    quality: qualityChoices,
    music: raw.music || defaultMusic(author),
    images: imageList,
    image_count: imageList.length,
    statistics: {
      digg_count: countFor(statistics.digg_count),
      comment_count: countFor(statistics.comment_count),
      collect_count: countFor(statistics.collect_count),
      share_count: countFor(statistics.share_count)
    },
    status: raw.status || { allow_share: true, is_delete: false },
    author,
    urls,
    // 不在这里再写一次 quality：上面已由 qualityChoices 统一绝对化，
    // 覆盖回 raw.quality 会让切画质拿到未处理的原始 URL。
    proof: raw.proof,
    isAttention: attention,
    isLoved: raw.isLoved === true || Number(raw.isLoved) === 1,
    isCollect: raw.isCollect === true || Number(raw.isCollect) === 1,
    share_url: raw.share_url || post
  }
}

function toComment(raw: Dict = {}) {
  const parsed = Date.parse(raw.date || '')
  // 后端契约给 our_score=-1/0/1；尚未上线时用 liked 推断「赞过」，点踩态未知，
  // 点击后以 vote 响应的 our_score 为准。
  const ourScore = Number(raw.our_score ?? (raw.liked ? 1 : 0)) || 0
  return {
    id: raw.id,
    comment_id: raw.id,
    avatar: absoluteUrl(firstUrl(raw.avatar)) || avatarFor(raw.author || '匿名用户'),
    nickname: raw.author || '匿名用户',
    content: raw.body || raw.content || '',
    html: raw.html || '',
    create_time: Number.isFinite(parsed) ? parsed : Date.now(),
    digg_count: Number(raw.score || 0),
    user_digged: ourScore === 1,
    our_score: ourScore,
    ip_location: raw.ip_location || '',
    sub_comment_count: 0,
    vote: raw.vote || '',
    profile: raw.profile || '',
    own: Boolean(raw.own)
  }
}

function workToItem(work: Dict = {}, author: Dict) {
  // 契约：profile 的每个 work 带完整 item，可直接点开真实媒体并互动。
  // item 缺失时才退回旧的封面占位（绝不把预览封面当成原图/原视频）。
  if (work?.item) {
    return toDouyinItem({
      ...work.item,
      author: work.item.author || author
    })
  }
  const image = absoluteUrl(work.image || '')
  return toDouyinItem({
    aweme_id: String(work.id ?? ''),
    desc: work.video ? `视频 #${work.id}` : `图片 #${work.id}`,
    image: !work.video,
    video: { poster: image, play_addr: { url_list: image ? [image] : [] } },
    author,
    // profile works 里后端已经带 digg_count / comment_count，缺失时按 0 显示。
    statistics: { digg_count: work.digg_count, comment_count: work.comment_count },
    urls: { post: work.url }
  })
}

function feedPath() {
  return appRoutes.feed || '/p6-feed?view=douyin'
}

function profilePanelPath() {
  return appRoutes.profilePanel || ''
}

function profileBase() {
  const path = profilePanelPath().split('?')[0]
  // 作者 id 可能是数字 user.id，也可能是字符串 `artist-<Tag.id>`；
  // 只剥掉最后一段 id，绝不用数字正则判断/丢弃。
  const base = path.replace(/\/[^/]+\/?$/, '')
  return /\/profiles$/.test(base) ? base : '/p6-feed/profiles'
}

function currentUserId() {
  const matched = profilePanelPath().match(/\/profiles\/([^/]+)/)
  return matched ? decodeURIComponent(matched[1]) : ''
}

function commentsBase() {
  return new URL(feedPath(), origin()).pathname.replace(/\/$/, '')
}

function emptyPage() {
  return { total: 0, list: [] as Dict[] }
}

async function feedPage(channel: string, page: number, refresh: boolean) {
  const data = await getJSON(feedPath(), {
    channel,
    page,
    view: 'douyin',
    refresh: refresh ? 1 : undefined
  })
  return {
    items: Array.isArray(data?.items) ? data.items.map((item: Dict) => toDouyinItem(item)) : [],
    next: data?.next || null
  }
}

export async function fetchHomeFeed(channel: string, next: string | null, refresh: boolean, signal: AbortSignal) {
  const data = next
    ? await getJSON(next, undefined, signal)
    : await getJSON(feedPath(), { channel, page: 1, view: 'douyin', refresh: refresh ? 1 : undefined }, signal)
  return {
    items: Array.isArray(data?.items) ? data.items.map((item: Dict) => toDouyinItem(item)) : [],
    next: typeof data?.next === 'string' ? data.next : null
  }
}

async function pagedFeed(channel: string, page: number, pageSize: number) {
  const safePage = Math.max(1, page || 1)
  let result = await feedPage(channel, safePage, safePage === 1)
  if (!result.items.length && safePage > 1) {
    result = await feedPage(channel, 1, true)
  }
  const consumed = (safePage - 1) * pageSize + result.items.length
  return {
    total: result.next ? Math.max(9999, consumed + pageSize) : consumed,
    list: result.items
  }
}

// 搜索：GET /p6/search.json?q=...&page=...，返回 { items, next }。
// 支持 AbortSignal，快速改词/重复提交时直接取消上一个请求，避免多个 700ms~4s 的
// 搜索同时在 Rails 里排队（服务端已加 12s 缓存，重复查询会命中）。
export function fetchSearchItems(path: string, signal?: AbortSignal) {
  return getJSON(path, undefined, signal)
}

// 后端契约：GET /p6-feed/profiles/:id?tab=works|liked|saved
// 返回 { works, next, user }，每个 work 额外带完整 item。
async function profileData(id: string, tab = 'works') {
  return getJSON(`${profileBase()}/${encodeURIComponent(id)}`, { tab })
}

// 作者主页统计/头像/关注按钮读取 user；字段还没上线时返回 null，不伪造 0。
export async function fetchProfileUser(id: string): Promise<Dict | null> {
  if (!id) return null
  try {
    const data = await profileData(id, 'works')
    return data?.user ? buildUser(data.user) : null
  } catch (error) {
    return null
  }
}

// 「你可能感兴趣」：GET /p6-feed/profiles/:id/recommendations -> { authors: [author] }
export async function fetchRecommendations(id: string): Promise<Dict[]> {
  if (!id) return []
  try {
    const data = await getJSON(`${profileBase()}/${encodeURIComponent(id)}/recommendations`)
    return (Array.isArray(data?.authors) ? data.authors : []).map((author: Dict) => buildUser(author))
  } catch (error) {
    return []
  }
}

// 关注/粉丝列表：GET /p6-feed/profiles/:id/connections?tab=following|followers&page=1
// -> { authors: [author], next: URL|null }。id 支持 `artist-*`，原样透传。
// 传入 next URL 时直接按 URL 继续翻页，不做“一次拉完”。
export async function fetchConnections(
  idOrUrl: string,
  tab = 'following',
  page = 1
): Promise<{ authors: Dict[]; next: string | null }> {
  const raw = String(idOrUrl || '')
  if (!raw) return { authors: [], next: null }
  const isUrl = /^https?:|^\//.test(raw) && raw.includes('/connections')
  const url = isUrl
    ? raw
    : withParams(`${profileBase()}/${encodeURIComponent(raw)}/connections`, { tab, page })
  const data = await getJSON(url)
  return {
    authors: (Array.isArray(data?.authors) ? data.authors : []).map((author: Dict) => buildUser(author)),
    next: data?.next || null
  }
}

export function connectionsLink(id: string, tab: string): string {
  return withParams(`${profileBase()}/${encodeURIComponent(id)}/connections`, { tab, page: 1 })
}

async function ownUser() {
  if (ownUserCache) return ownUserCache
  const id = currentUserId()
  let profile: Dict | null = null
  try {
    if (id) profile = await profileData(id)
  } catch (error) {
    profile = null
  }
  // 契约里的 user 带真实头像与统计；没有时退回昵称/简介，统计保持 null。
  ownUserCache = profile?.user
    ? buildUser({
        ...profile.user,
        id: profile.user.id ?? id,
        nickname: profile.user.nickname || profile?.name || '我'
      })
    : buildUser({
        id,
        nickname: profile?.name || '我',
        about: profile?.about || '',
        profile: appRoutes.profile || '',
        panel: profilePanelPath()
      })
  ownUserCache.profile = appRoutes.profile || ''
  ownUserCache.panel = profilePanelPath()
  return ownUserCache
}

// 个人页三个 tab 都走同一个后端接口，只是 tab 参数不同；
// 作品列表用 work.item 还原完整条目，Posters/BaseVideo 可直接打开真实媒体。
// next 是后端给的游标 URL（before 分页），翻页时原样透传。
async function profileTabPage(id: string, tab: string, next = '') {
  const profile = next ? await getJSON(next) : id ? await profileData(id, tab) : null
  const author = profile?.user
    ? buildUser(profile.user)
    : buildUser({ id, nickname: profile?.name || '用户' })
  const list = (profile?.works || []).map((work: Dict) => workToItem(work, author))
  return { list, total: list.length, next: profile?.next || null }
}

export function startRails(routes: Dict = {}) {
  if (installed) return
  installed = true
  appRoutes = routes || {}
  const mock = new MockAdapter(axiosInstance)

  mock.onGet(/video\/historyOther/).reply(async () => {
    return [200, { data: emptyPage(), code: 200, msg: '' }]
  })

  mock.onGet(/video\/comments/).reply(async (config) => {
    const id = String(config.params?.id || '')
    if (!id) return [200, { data: [], code: 200, msg: '' }]
    try {
      const data = await getJSON(`${commentsBase()}/${encodeURIComponent(id)}/comments`)
      return [200, { data: (data?.comments || []).map((item: Dict) => toComment(item)), code: 200, msg: '' }]
    } catch (error) {
      console.warn('p6 comments failed', error)
      return [200, { data: [], code: 200, msg: '' }]
    }
  })

  mock.onGet(/video\/long\/recommended/).reply(async (config) => {
    const page = Math.max(1, Number(config.params?.pageNo) || 1)
    const pageSize = Number(config.params?.pageSize) || 10
    try {
      const data = await pagedFeed('latest', page, pageSize)
      return [200, { data: { total: data.total, list: data.list }, code: 200, msg: '' }]
    } catch (error) {
      return [200, { data: emptyPage(), code: 200, msg: '' }]
    }
  })

  mock.onGet(/video\/recommended/).reply(async (config) => {
    const start = Number(config.params?.start) || 0
    const pageSize = Number(config.params?.pageSize) || 10
    const page = Math.floor(start / pageSize) + 1
    // 顶栏 tab 由 SlideList 按 uniqueId 映射：top hot / 关注 latest / 推荐 recommended。
    const channel = String(config.params?.channel || 'recommended')
    try {
      const data = await pagedFeed(channel, page, pageSize)
      return [200, { data: { total: data.total, list: data.list }, code: 200, msg: '' }]
    } catch (error) {
      return [200, { data: emptyPage(), code: 200, msg: '' }]
    }
  })

  mock.onGet(/video\/private/).reply(async () => {
    return [200, { data: emptyPage(), code: 200, msg: '' }]
  })

  mock.onGet(/video\/like/).reply(async (config) => {
    try {
      const id = String(config.params?.id || currentUserId() || '')
      const data = await profileTabPage(id, 'liked', String(config.params?.next || ''))
      return [
        200,
        {
          data: { pageNo: 1, total: data.total, list: data.list, next: data.next },
          code: 200,
          msg: ''
        }
      ]
    } catch (error) {
      return [200, { data: emptyPage(), code: 200, msg: '' }]
    }
  })

  mock.onGet(/video\/my/).reply(async (config) => {
    try {
      const id = currentUserId()
      const data = await profileTabPage(id, 'works', String(config.params?.next || ''))
      return [
        200,
        {
          data: { pageNo: 1, total: data.total, list: data.list, next: data.next },
          code: 200,
          msg: ''
        }
      ]
    } catch (error) {
      return [200, { data: emptyPage(), code: 200, msg: '' }]
    }
  })

  mock.onGet(/video\/history/).reply(async () => {
    try {
      const data = await profileTabPage(currentUserId(), 'history')
      return [200, { data: { pageNo: 1, total: data.total, list: data.list }, code: 200, msg: '' }]
    } catch (error) {
      return [200, { data: emptyPage(), code: 200, msg: '' }]
    }
  })

  mock.onGet(/user\/collect/).reply(async (config) => {
    try {
      const id = currentUserId()
      const data = await profileTabPage(id, 'saved', String(config.params?.next || ''))
      return [
        200,
        {
          data: {
            video: { total: data.total, list: data.list, next: data.next },
            music: { total: 0, list: [] }
          },
          code: 200,
          msg: ''
        }
      ]
    } catch (error) {
      return [
        200,
        {
          data: { video: { total: 0, list: [] }, music: { total: 0, list: [] } },
          code: 200,
          msg: ''
        }
      ]
    }
  })

  mock.onGet(/user\/video_list/).reply(async (config) => {
    const id = String(config.params?.id || currentUserId() || '')
    if (!id) return [200, { data: [], code: 200, msg: '' }]
    try {
      const data = await profileTabPage(id, 'works')
      return [200, { data: data.list, code: 200, msg: '' }]
    } catch (error) {
      return [200, { data: [], code: 200, msg: '' }]
    }
  })

  mock.onGet(/user\/panel/).reply(async () => {
    const user = await ownUser()
    return [200, { data: user, code: 200, msg: '' }]
  })

  mock.onGet(/user\/friends/).reply(async () => {
    // 同时满足 baseStore.users 的数组遍历和 friends.all 的读取。
    const list: any[] = []
    list.all = list
    return [200, { data: list, code: 200, msg: '' }]
  })

  mock.onGet(/post\/recommended/).reply(async (config) => {
    const page = Math.max(1, Number(config.params?.pageNo) || 1)
    const pageSize = Number(config.params?.pageSize) || 10
    try {
      const data = await pagedFeed('latest', page, pageSize)
      const list = data.list.map((item: Dict) => ({
        id: item.aweme_id,
        note_card: {
          display_title: item.desc,
          cover: { url_default: item.video?.cover?.url_list?.[0] || '' },
          user: {
            nickname: item.author?.nickname || '',
            avatar: item.author?.avatar_168x168?.url_list?.[0] || ''
          },
          interact_info: {
            liked_count: item.statistics?.digg_count || 0,
            collect_count: item.statistics?.collect_count || 0,
            share_count: item.statistics?.share_count || 0
          }
        }
      }))
      return [200, { data: { pageNo: page, total: data.total, list }, code: 200, msg: '' }]
    } catch (error) {
      return [200, { data: emptyPage(), code: 200, msg: '' }]
    }
  })

  mock.onGet(/shop\/recommended/).reply(async () => {
    return [200, { data: { total: 0, list: [] }, code: 200, msg: '' }]
  })

  mock.onGet(/user\/userinfo/).reply(async () => {
    const user = await ownUser()
    return [200, { data: user, code: 200, msg: '' }]
  })

  mock.onAny().reply(404, { code: 404, msg: 'p6: 该接口尚未接入 Rails' })
}