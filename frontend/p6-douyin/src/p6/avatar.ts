const retryDelays = [2000, 5000, 15000, 30000, 60000]
const retries = new WeakMap<HTMLImageElement, { source: string; attempt: number }>()

export function avatarFor(name: string = ''): string {
  const char = Array.from(String(name ?? '').trim())[0]
  if (!char) return ''
  const initial = char.toUpperCase().replace(/[&<>]/g, value => ({
    '&': '&amp;', '<': '&lt;', '>': '&gt;'
  })[value] || '')
  const svg = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">' +
    '<rect width="100" height="100" fill="#303743"/>' +
    '<text x="50" y="50" fill="#fff" font-family="sans-serif" font-weight="600" font-size="52" text-anchor="middle" dominant-baseline="central">' +
    initial + '</text></svg>'
  return 'data:image/svg+xml,' + encodeURIComponent(svg)
}

export function onAvatarLoad(event: Event) {
  const image = event.currentTarget as HTMLImageElement
  image.style.visibility = ''
  retries.delete(image)
}

export function onAvatarError(event: Event) {
  const image = event.currentTarget as HTMLImageElement
  const src = image.getAttribute('src')
  image.style.visibility = 'hidden'
  if (!src) return

  const url = new URL(src, location.href)
  if (url.origin !== location.origin || !/^\/users\/\d+\/avatar-image$/.test(url.pathname)) return
  url.searchParams.delete('avatar_retry')
  const source = url.href
  const history = retries.get(image)
  const attempt = history?.source === source ? history.attempt : 0
  if (attempt >= retryDelays.length) return
  retries.set(image, { source, attempt: attempt + 1 })
  setTimeout(() => {
    if (!image.isConnected || image.getAttribute('src') !== src) return
    url.searchParams.set('avatar_retry', String(attempt + 1))
    image.src = url.href
  }, retryDelays[attempt])
}
