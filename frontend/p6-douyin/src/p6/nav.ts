type Dict = Record<string, any>

let routes: Dict = {}

// main.ts 在挂载前把 #app 的 data-routes 写进来（Rails 提供的真实主站路径）。
export function setP6Routes(value: Dict = {}) {
  routes = value || {}
}

export function p6Route(name: string): string {
  return String(routes?.[name] || '')
}

export function goMainRoute(name: string): boolean {
  const url = p6Route(name)
  if (!url) return false
  window.location.assign(url)
  return true
}
