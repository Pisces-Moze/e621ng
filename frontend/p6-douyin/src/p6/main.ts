import { createApp } from 'vue'
import { addP6ResizeListener, installResizeGuard } from './resize-guard'
import { installPlaybackGuard, pausePlayback } from './playback'
import { installLoveLike } from './love'
import { createPinia } from 'pinia'
import { createRouter, createWebHashHistory } from 'vue-router'
import VueLazyload from '@jambonn/vue-lazyload'
import App from './App.vue'
import routes from '@/router/routes'
import mixin from '@/utils/mixin'
import { useClick } from '@/utils/hooks/useClick'
import bus, { EVENT_KEY } from '@/utils/bus'
import { useBaseStore } from '@/store/pinia'
import { startRails } from './rails'
import { setP6Routes } from './nav'
import './icons'
import loadImage from '@/assets/img/icon/img-loading.png'
import '@/assets/less/index.less'

const shell = document.getElementById('app')
if (shell) {
  // 必须在挂载上游 App 前执行：拦掉其 resize → location.href 的刷新逻辑。
  installResizeGuard()
  installPlaybackGuard()
  const railsRoutes = JSON.parse(shell.dataset.routes || '{}')
  setP6Routes(railsRoutes)

  window.isMoved = false
  window.isMuted = true
  window.showMutedNotice = true
  HTMLElement.prototype.addEventListener = new Proxy(HTMLElement.prototype.addEventListener, {
    apply(target, ctx, args) {
      const eventName = args[0]
      const listener = args[1]
      if (listener instanceof Function && eventName === 'click') {
        args[1] = new Proxy(listener, {
          apply(target1, ctx1, args1) {
            if (window.isMoved) return
            try {
              return target1.apply(ctx1, args1)
            } catch (e) {
              console.error(`[proxyPlayerEvent][${eventName}]`, listener, e)
            }
          }
        })
      }
      return target.apply(ctx, args)
    }
  })

  const router = createRouter({
    history: createWebHashHistory(),
    routes,
    scrollBehavior(to, from, savedPosition) {
      if (savedPosition) return savedPosition
      return { top: 0 }
    }
  })

  router.beforeEach((to, from) => {
    if (to.path !== from.path) pausePlayback()
    const baseStore = useBaseStore()
    const noAnimation = ['/', '/home', '/me', '/shop', '/message', '/publish', '/home/live', '/test']
    if (noAnimation.indexOf(from.path) !== -1 && noAnimation.indexOf(to.path) !== -1) {
      return true
    }
    const toDepth = routes.findIndex((v: any) => v.path === to.path)
    const fromDepth = routes.findIndex((v: any) => v.path === from.path)
    if (toDepth > fromDepth) {
      if (to.matched && to.matched.length) {
        const toComponentName = (to.matched[0].components?.default as any)?.name
        baseStore.updateExcludeNames({ type: 'remove', value: toComponentName })
      }
    } else {
      if (from.matched && from.matched.length) {
        const fromComponentName = (from.matched[0].components?.default as any)?.name
        baseStore.updateExcludeNames({ type: 'add', value: fromComponentName })
      }
    }
    return true
  })

  const setVh = () => document.documentElement.style.setProperty('--vh', window.innerHeight / 100 + 'px')
  setVh()
  addP6ResizeListener((event) => {
    setVh()
  })

  startRails(railsRoutes)

  const pinia = createPinia()
  const app = createApp(App, { routes: railsRoutes })
  installLoveLike(mixin)
  app.mixin(mixin)
  app.use(VueLazyload, {
    preLoad: 1.3,
    loading: loadImage,
    attempt: 1
  })
  app.use(pinia)
  app.use(router)
  app.mount(shell)
  app.directive('click', useClick())

  setTimeout(() => {
    bus.emit(EVENT_KEY.HIDE_MUTED_NOTICE)
    window.showMutedNotice = false
  }, 2000)
  bus.on(EVENT_KEY.REMOVE_MUTED, () => {
    window.isMuted = false
  })
}