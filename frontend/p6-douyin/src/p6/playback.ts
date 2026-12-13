const playbackSignal = 'p6-playback'
let current: HTMLMediaElement | undefined

export function pausePlayback() {
  current?.pause()
  current = undefined
}

export function installPlaybackGuard() {
  document.addEventListener('play', event => {
    const media = event.target
    if (!(media instanceof HTMLMediaElement)) return
    const fullscreen = document.querySelector('[data-p6-fullscreen-page]')
    if (document.hidden || (fullscreen && !fullscreen.contains(media)) ||
        media.closest('[data-p6-media-active="false"]')) {
      media.pause()
      return
    }
    if (current === media) return
    pausePlayback()
    current = media
    try {
      localStorage.setItem(playbackSignal, String(Date.now()) + ':' + Math.random())
    } catch {
      // Same-page and background-tab guards also work without storage.
    }
  }, true)

  document.addEventListener('visibilitychange', () => {
    if (document.hidden) pausePlayback()
  })
  window.addEventListener('pagehide', pausePlayback)
  window.addEventListener('storage', event => {
    if (event.key === playbackSignal && event.newValue && localStorage.getItem(playbackSignal) === event.newValue) {
      pausePlayback()
    }
  })
}
