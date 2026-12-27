import { instantiate } from './features.mjs'

export async function checkFeatures(check) {
  const root = document.createElement('main')
  document.body.append(root)
  const lifetime = new AbortController()
  const modules = { compute: './worker-entry.mjs' }
  try {
    const api = await instantiate(await fetch('./features.wasm'), {
      root, signal: lifetime.signal, storageNamespace: 'features', modules,
    })
    const Recorder = globalThis.MediaRecorder
    try {
      globalThis.MediaRecorder = class {
        static isTypeSupported() { return true }
        mimeType = 'audio/webm'
        start() { this.state = 'recording' }
        stop() {
          this.state = 'inactive'
          this.ondataavailable({ data: new Blob([Uint8Array.of(1, 2)]) })
          this.ondataavailable({ data: new Blob([Uint8Array.of(3)]) })
          this.onstop()
        }
      }
      check(await api.audio_test(), 'scheduled audio and final recording chunks')
    } finally {
      globalThis.MediaRecorder = Recorder
    }
    check(await api.transfer_bytes(), 'transfer detaches sender')
    check(await api.channel_test(), 'broadcast bytes')
    check(await api.locked(), 'exclusive lock')
    check(await api.worker_test(false), 'dedicated Strat worker')
    if (globalThis.SharedWorker) check(await api.worker_test(true), 'shared Strat worker')
  } finally {
    lifetime.abort()
    root.remove()
  }
}
