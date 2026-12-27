import { instantiate } from './features.mjs'

export async function checkFeatures(check) {
  const root = document.createElement('main')
  document.body.append(root)
  const lifetime = new AbortController()
  const badge = document.createElement('template')
  badge.content.append(document.createElement('span'))
  badge.content.firstChild.textContent = 'Badge'
  const modules = { offline: './offline/app.mjs', compute: './worker-entry.mjs' }
  try {
    const api = await instantiate(await fetch('./features.wasm'), {
      root, signal: lifetime.signal, storageNamespace: 'features', modules, templates: { badge },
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
    const editor = document.createElement('div')
    editor.textContent = 'abc'
    const control = document.createElement('input')
    control.value = 'draft'
    root.append(editor, control, document.createElement('section'))
    check(await api.edit_test() && root.children[1] === control, 'hydrate, edit and clone into a shadow root')
    check(await api.detach() && !root.childNodes.length, 'release hydrated root')
    const form = document.createElement('form')
    const input = document.createElement('input')
    input.name = 'query'
    input.defaultValue = 'initial'
    input.value = 'edited'
    form.append(input)
    root.append(form)
    let submitted = false
    form.onsubmit = event => { submitted = !event.defaultPrevented; event.preventDefault() }
    check(await api.form_test() && submitted && input.value === 'initial', 'validation, data, submit and reset')
    check(await api.detach() && await api.history_test(), 'history bytes and page state')
    history.replaceState(null, '', '/')
    const offline = api.watch()
    dispatchEvent(new Event('offline'))
    check(await offline, 'window subscription')
    check(await api.offline_test(), 'registration and cache lifecycle')
  } finally {
    lifetime.abort()
    root.remove()
  }
}
