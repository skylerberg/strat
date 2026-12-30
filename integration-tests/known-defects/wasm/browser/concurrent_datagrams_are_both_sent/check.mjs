import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const sent = []
globalThis.WebTransport = class {
  ready = Promise.resolve()
  closed = new Promise(() => {})
  datagrams = {
    maxDatagramSize: 1024,
    writable: new WritableStream({ write(chunk) { sent.push(...chunk) } })
  }
  close() {}
}

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
assert.equal(await app.send_two(), true)
assert.deepEqual(sent.sort(), [1, 2])
