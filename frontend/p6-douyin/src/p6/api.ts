export async function request(url, method = 'GET', data = undefined, keepalive = false) {
  const csrf = document.querySelector('meta[name="csrf-token"]')?.getAttribute('content')
  const response = await fetch(url, {
    method, keepalive,
    headers: { Accept: 'application/json', 'Content-Type': 'application/json', 'X-CSRF-Token': csrf || '' },
    body: data === undefined ? undefined : JSON.stringify(data),
  })
  if (response.status === 204) return {}
  const result = await response.json()
  if (!response.ok) throw new Error(result.error || result.reason || '操作失败，请重试。')
  return result
}
