export const OVERSIZE_RATIO = 2.5

const SNAP_RANGE = Math.log(1.035)
const RELEASE_RANGE = Math.log(1.08)

export function zoomThroughFit(scale: number, factor: number, fit: number, held: number | null) {
  if (held !== null) {
    const movement = held + Math.log(factor)
    if (Math.abs(movement) < RELEASE_RANGE) return { scale: fit, held: movement, snapped: false }

    return { scale: fit * Math.exp(movement), held: null, snapped: false }
  }

  const next = scale * factor
  const before = Math.log(scale / fit)
  const after = Math.log(next / fit)
  if (Math.abs(before) > SNAP_RANGE && (Math.abs(after) <= SNAP_RANGE || before * after < 0)) {
    return { scale: fit, held: 0, snapped: true }
  }

  return { scale: next, held: null, snapped: false }
}

export function imagePanLimit(image: number, viewport: number, scale: number) {
  return Math.max(0, (image * scale - viewport) / 2)
}
