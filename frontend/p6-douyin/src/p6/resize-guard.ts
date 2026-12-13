type AnyListener = EventListenerOrEventListenerObject

// 必须在任何上游模块挂载前执行：原项目 App.vue 在 resize 时会
// `location.href = BASE_URL + '/'`，转屏会直接把 p6 应用跳回首页/
// 全屏 overlay 被卸载。这里在 window 层把 resize 监听拦住，只保留 p6
// 自己的 --vh 更新监听。
const nativeAdd = window.addEventListener.bind(window)
let installed = false

export function addP6ResizeListener(listener: AnyListener, options?: boolean | AddEventListenerOptions) {
  nativeAdd('resize', listener, options)
}

export function installResizeGuard() {
  if (installed) return
  installed = true
  window.addEventListener = function (type: string, listener: AnyListener, options?: boolean | AddEventListenerOptions) {
    // 丢弃上游的 resize → location.href 刷新逻辑；p6 侧用 addP6ResizeListener。
    if (type === 'resize') return
    return nativeAdd(type, listener, options)
  } as typeof window.addEventListener
}
