export interface WorkNote {
  id: number
  upstream_id?: number
  post_id: number
  x: number
  y: number
  width: number
  height: number
  body: string
  html: string
}

export async function loadWorkNotes(endpoint: string, md5: string | undefined, signal: AbortSignal) {
  const url = new URL(endpoint, location.href)
  const match = url.pathname.match(/^\/p6-feed\/(\d+)\/annotations$/)
  if (url.origin !== location.origin || !match) throw new Error('图注地址无效')
  const response = await fetch(url.href, { signal, headers: { Accept: 'application/json' }, redirect: 'error' })
  if (!response.ok) throw new Error('图注暂时不可用')
  const data = await response.json()
  if (Number(match[1]) !== data.post_id || (md5 && md5 !== data.md5) || !Array.isArray(data.notes)) {
    throw new Error('图注与当前作品身份不一致')
  }
  data.notes = data.notes.filter((note: WorkNote) => note.post_id === data.post_id &&
    [note.x, note.y, note.width, note.height].every(Number.isFinite) &&
    note.x >= 0 && note.y >= 0 && note.width > 0 && note.height > 0 &&
    note.x + note.width <= data.width && note.y + note.height <= data.height &&
    typeof note.html === 'string')
  return data as { post_id: number; md5: string; width: number; height: number; notes: WorkNote[]; pending: boolean }
}

// A contain image has letterboxing; long scrollable images already have the
// original aspect ratio. Coordinates always originate in original-image pixels.
export function noteImageFrame(image: { left: number; top: number; width: number; height: number },
  parent: { left: number; top: number }, source: { width: number; height: number }, fit: string) {
  const ratio = fit === 'contain' ? Math.min(image.width / source.width, image.height / source.height) :
    fit === 'cover' ? Math.max(image.width / source.width, image.height / source.height) : image.width / source.width
  const width = source.width * ratio
  const height = source.height * ratio
  return { left: image.left - parent.left + (image.width - width) / 2,
    top: image.top - parent.top + (image.height - height) / 2, width, height }
}
