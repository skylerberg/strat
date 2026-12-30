import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

let source
globalThis.EventSource = class extends EventTarget {
  static CLOSED = 2
  readyState = 1
  constructor() {
    super()
    source = this
  }
  set onopen(listener) { this.addEventListener('open', listener) }
  set onerror(listener) { this.addEventListener('error', listener) }
  close() {}
}
globalThis.location = new URL('http://localhost/')

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
const feed = app.Feed.open()
source.dispatchEvent(new MessageEvent('error', { data: 'quota' }))
assert.equal(feed.next(), 'quota')
