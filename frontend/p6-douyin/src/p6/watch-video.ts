import { request } from './api'

type WatchTarget = { url: string; token: string }

export function trackVideo(video: HTMLVideoElement, target: WatchTarget) {
  let visible = false
  let playing = !video.paused
  let lastTime = video.currentTime
  let lastClock = performance.now()
  let milliseconds = 0
  let reported = 0

  const reset = () => {
    lastTime = video.currentTime
    lastClock = performance.now()
  }
  const sample = () => {
    const clock = performance.now()
    const time = video.currentTime
    const elapsed = clock - lastClock
    const delta = time >= lastTime ? time - lastTime : video.loop ? video.duration - lastTime + time : 0
    if (visible && playing && !document.hidden && !video.seeking && video.readyState >= 2 &&
        delta > 0 && delta * 1000 <= (elapsed + 250) * Math.max(video.playbackRate, 1)) {
      milliseconds = Math.min(120000, milliseconds + delta * 1000)
    }
    lastTime = time
    lastClock = clock
  }
  const flush = () => {
    const value = Math.round(milliseconds)
    if (value <= reported) return
    reported = value
    request(target.url, 'POST', { token: target.token, milliseconds: value }, true).catch(() => {
      if (reported === value) reported = 0
    })
  }
  const clearSession = () => {
    flush()
    milliseconds = 0
    reported = 0
  }
  const onVisibility = () => {
    if (document.hidden) clearSession()
    reset()
  }
  const onStop = () => { sample(); playing = false }
  const onStart = () => { reset(); playing = true }
  const onPageHide = () => { sample(); flush() }
  const observer = new IntersectionObserver(([entry]) => {
    const inView = entry.isIntersecting && entry.intersectionRatio >= 0.6
    if (!inView && visible) {
      sample()
      clearSession()
    }
    visible = inView
    reset()
  }, { threshold: [0, 0.6] })
  observer.observe(video)
  const callbacks = {
    timeupdate: sample, playing: onStart, pause: onStop, waiting: onStop,
    seeking: reset, seeked: reset, emptied: onStop,
  }
  for (const [event, callback] of Object.entries(callbacks)) video.addEventListener(event, callback)
  document.addEventListener('visibilitychange', onVisibility)
  window.addEventListener('pagehide', onPageHide)
  return () => {
    onPageHide()
    observer.disconnect()
    for (const [event, callback] of Object.entries(callbacks)) video.removeEventListener(event, callback)
    document.removeEventListener('visibilitychange', onVisibility)
    window.removeEventListener('pagehide', onPageHide)
  }
}
