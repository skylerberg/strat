import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { setFlagsFromString } from 'node:v8'
import { runInNewContext } from 'node:vm'

setFlagsFromString('--expose-gc')
const collect = runInNewContext('gc')
const first = 2000, last = 22000
let opened = 0, before, after
function measure() {
  collect()
  return process.memoryUsage().heapUsed
}
globalThis.WebTransport = class {
  ready = Promise.resolve()
  closed = new Promise(() => {})
  async createUnidirectionalStream() {
    opened++
    if (opened === first) before = measure()
    if (opened === last) after = measure()
    return new WritableStream()
  }
  close() {}
}

const program = process.argv[2]
const { instantiate } = await import(program.replace(/\.wasm$/, '.mjs'))
const app = await instantiate(readFileSync(program))
await app.abort_senders(last)
assert.equal(opened, last)
assert.ok(after - before < 1048576, `${last - first} aborted senders retain ${after - before} bytes`)
