import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

let cancelled = false
const incoming = new ReadableStream({ cancel() { cancelled = true } })
globalThis.WebTransport = class {
  ready = Promise.resolve()
  closed = new Promise(() => {})
  incomingUnidirectionalStreams = new ReadableStream({
    start(controller) {
      controller.enqueue(incoming)
      controller.close()
    }
  })
  close() {}
}

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
const accepted = await app.accepts_after_a_cancelled_accept()
assert.equal(accepted || cancelled, true, 'the incoming stream is neither accepted nor cancelled')
