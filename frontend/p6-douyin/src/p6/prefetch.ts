const MAX_FILE = 24 * 1024 * 1024
const MAX_CACHE = 64 * 1024 * 1024
const cache = new Map<string, { url: string; bytes: number }>()
let bytes = 0

export function cachedMediaUrl(source: string): string | undefined {
  try { return cache.get(new URL(source, location.href).href)?.url } catch { return undefined }
}

// This cache lives only in the signed-in page, and reuses the actual downloaded
// bytes even when the authenticated media response carries Cache-Control: no-store.
export function createMediaPrefetcher() {
  let controller: AbortController | undefined
  let signature = ''

  function stop() {
    controller?.abort()
    controller = undefined
    signature = ''
  }

  async function warm(previews: string[], video: string) {
    const sources = [...previews, video]
    const connection = (navigator as any).connection
    if (document.hidden || !navigator.onLine || connection?.saveData || connection?.effectiveType?.endsWith('2g')) return
    const urls = [...new Set(sources.filter(Boolean).flatMap(source => {
      try {
        const url = new URL(source, location.href)
        return url.origin === location.origin ? [url.href] : []
      } catch { return [] }
    }))]
    const nextSignature = urls.join('\n')
    if (signature === nextSignature) return
    stop()
    signature = nextSignature
    const task = new AbortController()
    controller = task
    for (const source of urls) {
      if (task.signal.aborted) return
      if (cache.has(source)) continue
      try {
        const response = await fetch(source, { signal: task.signal, priority: 'low', redirect: 'error' })
        const type = response.headers.get('content-type') || ''
        const limit = type.startsWith('video/') ? 8 * 1024 * 1024 : MAX_FILE
        if (!response.ok || !/^(image|video)\//.test(type) || Number(response.headers.get('content-length')) > limit) {
          await response.body?.cancel()
          continue
        }
        const reader = response.body?.getReader()
        if (!reader) continue
        const chunks: BlobPart[] = []
        let size = 0
        while (!task.signal.aborted) {
          const { done, value } = await reader.read()
          if (done) break
          size += value.byteLength
          if (size > limit) { await reader.cancel(); break }
          chunks.push(value)
        }
        if (task.signal.aborted || !size || size > limit) continue
        const inUse = new Set([...document.querySelectorAll<HTMLImageElement | HTMLVideoElement>('img, video')]
          .flatMap(media => [media.getAttribute('src'), media.currentSrc]))
        while (cache.size && (bytes + size > MAX_CACHE || cache.size >= 32)) {
          const oldest = [...cache.keys()].find(key => !inUse.has(cache.get(key)!.url))
          if (!oldest) break
          const entry = cache.get(oldest)!
          URL.revokeObjectURL(entry.url)
          bytes -= entry.bytes
          cache.delete(oldest)
        }
        if (bytes + size > MAX_CACHE || cache.size >= 32) continue
        cache.set(source, { url: URL.createObjectURL(new Blob(chunks, { type })), bytes: size })
        bytes += size
      } catch {
        // Failed speculation must not interrupt the feed or skip later works.
        if (task.signal.aborted) return
      }
    }
  }

  return { warm, stop }
}
