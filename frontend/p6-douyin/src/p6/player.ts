type PlayerSnapshot = { time: number; muted: boolean; playing: boolean }

const snapshots = new Map<string, PlayerSnapshot>()

export function playerKey(uniqueId: string, index: number | string) {
  return `${uniqueId || ''}:${index ?? ''}`
}

export function savePlayerState(key: string, snapshot: PlayerSnapshot) {
  if (!key) return
  snapshots.set(key, snapshot)
}

export function readPlayerState(key: string): PlayerSnapshot | undefined {
  return snapshots.get(key)
}
