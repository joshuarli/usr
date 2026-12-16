export function installSignalGuard(label) {
  let interrupted = null
  let forceTimer = null
  const children = new Set()
  const signalChildren = signal => {
    for (const child of children) {
      if (!child.pid) continue
      try {
        process.kill(-child.pid, signal)
      } catch {
        try { process.kill(child.pid, signal) } catch { }
      }
    }
  }
  const handler = signal => {
    if (interrupted) {
      signalChildren('SIGKILL')
      process.removeListener('SIGINT', handler)
      process.removeListener('SIGTERM', handler)
      process.kill(process.pid, signal)
      return
    }
    interrupted = signal
    process.stderr.write(`${label}: ${signal} received, stopping active children\n`)
    signalChildren('SIGTERM')
    forceTimer = setTimeout(() => signalChildren('SIGKILL'), 1500)
    forceTimer.unref()
  }
  process.on('SIGINT', handler)
  process.on('SIGTERM', handler)
  return {
    get interrupted() { return interrupted },
    track(child) {
      children.add(child)
      child.once('close', () => children.delete(child))
    },
    finish() {
      process.removeListener('SIGINT', handler)
      process.removeListener('SIGTERM', handler)
      if (forceTimer) clearTimeout(forceTimer)
      if (interrupted) {
        const signal = interrupted
        process.removeAllListeners(signal)
        process.kill(process.pid, signal)
      }
    },
  }
}
