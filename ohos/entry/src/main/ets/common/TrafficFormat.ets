export function formatBytes(bytes: number): string {
  const safe = Math.max(0, bytes)
  if (safe < 1024) {
    return `${Math.round(safe)} B`
  }
  const kb = safe / 1024
  if (kb < 1024) {
    return `${kb.toFixed(1)} KB`
  }
  const mb = kb / 1024
  if (mb < 1024) {
    return `${mb.toFixed(1)} MB`
  }
  return `${(mb / 1024).toFixed(2)} GB`
}

export function formatSpeed(bytesPerSecond: number): string {
  return `${formatBytes(bytesPerSecond)}/s`
}
